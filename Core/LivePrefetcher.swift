import Foundation

/// 直播开播前的预取。
///
/// 实测直播间首次进入慢的主因是 CDN 冷启动：DNS + TLS + 边缘节点回源合计约 1.5 秒，
/// 第二次访问同一节点只要 0.2 秒。因此在用户悬停卡片时就先请求播放信息、
/// 并拉一次播放列表预热，点进直播间后首帧明显更快。
@MainActor
final class LivePrefetcher {
    static let shared = LivePrefetcher()

    private struct Cached {
        let info: LivePlayInfoData
        let date: Date
    }

    private var cache: [Int: Cached] = [:]
    private var warming: Set<Int> = []

    /// 播放信息缓存有效期：直播流的地址带签名且会过期，不能长期复用。
    private let ttl: TimeInterval = 60

    /// 进入直播间时优先取预取结果，省掉一次接口往返。
    /// 只对默认最高画质生效：缓存是按默认画质请求的。
    func cachedInfo(roomID: Int, quality: Int) -> LivePlayInfoData? {
        guard quality == 10000, let item = cache[roomID],
              Date().timeIntervalSince(item.date) < ttl else { return nil }
        return item.info
    }

    /// 悬停卡片时调用：请求播放信息并预热首个 CDN 节点。
    func prefetch(roomID: Int) {
        guard roomID > 0, cache[roomID] == nil, !warming.contains(roomID) else { return }
        warming.insert(roomID)
        Task {
            defer { warming.remove(roomID) }
            guard let info = try? await BiliAPI.livePlayInfo(roomID: roomID) else { return }
            cache[roomID] = Cached(info: info, date: Date())
            let candidates = BiliAPI.liveStreamCandidates(from: info)
            let target = (candidates.first { $0.format == "ts" } ?? candidates.first)
                .flatMap { URL(string: $0.url) }
            guard let target else { return }
            // 拉一次播放列表即可完成 DNS / TLS 与边缘节点预热，内容直接丢弃。
            var request = URLRequest(url: target)
            request.timeoutInterval = 5
            request.setValue("https://live.bilibili.com/\(roomID)", forHTTPHeaderField: "Referer")
            request.setValue(BiliClient.userAgent, forHTTPHeaderField: "User-Agent")
            _ = try? await URLSession.shared.data(for: request)
        }
    }
}
