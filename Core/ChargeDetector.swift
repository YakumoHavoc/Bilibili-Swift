import Foundation

/// 充电专属视频标记探测：列表接口未返回标记时，按 bvid 懒加载并缓存结果。
@MainActor
final class ChargeDetector {
    static let shared = ChargeDetector()

    private var cache: [String: Bool] = [:]
    private var inFlight: [String: Task<Bool, Never>] = [:]
    private var active = 0
    private let maxConcurrent = 4
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func isCharge(bvid: String, cid: Int?) async -> Bool {
        if let cached = cache[bvid] { return cached }
        if let task = inFlight[bvid] { return await task.value }

        let task = Task<Bool, Never> { [weak self] in
            guard let self else { return false }
            await self.acquire()
            let flagged = (try? await BiliAPI.videoChargeFlag(bvid: bvid, cid: cid)) ?? false
            self.release()
            return flagged
        }
        inFlight[bvid] = task
        let result = await task.value
        inFlight[bvid] = nil
        cache[bvid] = result
        return result
    }

    private func acquire() async {
        if active < maxConcurrent {
            active += 1
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    /// 有空闲等待者时直接转交名额，避免瞬时超出并发上限。
    private func release() {
        if waiters.isEmpty {
            active -= 1
        } else {
            waiters.removeFirst().resume()
        }
    }
}
