import AppKit
import ImageIO

actor ImageLoader {
    static let shared = ImageLoader()

    private let cache = NSCache<NSString, NSImage>()
    private var inFlight: [String: Task<NSImage?, Never>] = [:]
    /// 同时进行的下载 / 解码数量上限，避免首页大量封面同时请求和转码拖慢整机。
    /// 解码在后台且已降采样，8 路并发不会卡主线程，首屏出图更快。
    private var activeLoads = 0
    private let maxConcurrentLoads = 8
    private var waiters: [CheckedContinuation<Void, Never>] = []
    /// 下载失败 URL 的负缓存：滚动列表反复经过坏图时不重复请求。
    private var failedUntil: [String: Date] = [:]
    private let failureCooldown: TimeInterval = 60

    init() {
        cache.countLimit = 500
        cache.totalCostLimit = 128 * 1024 * 1024
    }

    func load(_ urlString: String) async -> NSImage? {
        guard !urlString.isEmpty, let url = URL(string: urlString) else { return nil }
        let key = urlString as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        if let until = failedUntil[urlString], until > Date() {
            return nil
        }
        if let task = inFlight[urlString] {
            return await task.value
        }
        let task = Task<NSImage?, Never> {
            await self.acquireSlot()
            let image = await Self.fetchImage(url)
            self.releaseSlot()
            return image
        }
        inFlight[urlString] = task
        let image = await task.value
        inFlight[urlString] = nil
        if let image {
            // 用像素占用估算成本，避免 tiffRepresentation 的额外编码开销。
            let cost = Int(image.size.width * image.size.height * 4)
            cache.setObject(image, forKey: key, cost: cost)
        } else {
            failedUntil[urlString] = Date().addingTimeInterval(failureCooldown)
            // 顺带清理过期的负缓存条目，避免字典无限增长。
            if failedUntil.count > 200 {
                let now = Date()
                failedUntil = failedUntil.filter { $0.value > now }
            }
        }
        return image
    }

    func clear() {
        cache.removeAllObjects()
        inFlight.removeAll()
        failedUntil.removeAll()
    }

    // MARK: - 并发控制

    private func acquireSlot() async {
        if activeLoads < maxConcurrentLoads {
            activeLoads += 1
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
        // 名额由 releaseSlot 直接转交，此处不再自增，避免恢复与自增之间被其它请求抢占导致超限。
    }

    private func releaseSlot() {
        if !waiters.isEmpty {
            // 直接把名额交给下一个等待者，activeLoads 保持不变。
            waiters.removeFirst().resume()
            return
        }
        activeLoads = max(0, activeLoads - 1)
    }

    // MARK: - 下载与解码

    private nonisolated static func fetchImage(_ url: URL) async -> NSImage? {
        var request = URLRequest(url: url)
        request.setValue(BiliClient.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else {
            return nil
        }
        return makeImage(from: data)
    }

    /// 在后台线程完成解码并降采样为位图。
    /// 直接缓存 NSImage(data:) 会拖到主线程绘制时才解码，多张封面同时出现时会卡住界面。
    private nonisolated static func makeImage(from data: Data) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1200,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return NSImage(cgImage: cgImage,
                       size: NSSize(width: cgImage.width, height: cgImage.height))
    }
}
