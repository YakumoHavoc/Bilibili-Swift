import AppKit
import AVFoundation
import SwiftUI

// MARK: - 预览地址

/// 封面悬停预览的播放地址缓存：同一视频 / 直播间只解析一次。
@MainActor
final class CoverPreviewStore {
    static let shared = CoverPreviewStore()

    private var cache: [String: URL] = [:]

    /// 视频预览：取最低画质（360P 以下）的直链，优先 mp4，便于快速起播。
    func videoURL(for video: VideoCard) async -> URL? {
        guard let bvid = video.bvid else { return nil }
        let key = "v:\(bvid)"
        if let url = cache[key] { return url }

        var cid = video.cid
        if cid == nil,
           let detail = try? await BiliAPI.videoDetail(identifier: bvid) {
            cid = detail.pages?.first?.cid ?? detail.cid
        }
        guard let cid else { return nil }

        var data = try? await BiliAPI.playURL(bvid: bvid,
                                             cid: cid,
                                             quality: 16,
                                             fnval: 1)
        if data?.durl?.first?.url == nil, (data?.dash?.video ?? []).isEmpty {
            // 少数视频不支持 mp4 直链，退回 DASH 再取最低码率轨道。
            data = try? await BiliAPI.playURL(bvid: bvid,
                                              cid: cid,
                                              quality: 16,
                                              fnval: 16)
        }
        guard let data else { return nil }
        // fnval=1 时优先拿到 durl 单文件；退化时取码率最低的 DASH 视频轨。
        let raw = data.durl?.first?.url
            ?? data.dash?.video?.min { ($0.bandwidth ?? 0) < ($1.bandwidth ?? 0) }?.url
        guard let raw, let url = URL(string: raw) else { return nil }
        cache[key] = url
        return url
    }

    /// 直播预览：取最低清晰度的 HLS 地址。
    func liveURL(roomID: Int) async -> URL? {
        let key = "l:\(roomID)"
        if let url = cache[key] { return url }
        guard let info = try? await BiliAPI.livePlayInfo(roomID: roomID, qn: 150) else { return nil }
        let candidates = BiliAPI.liveStreamCandidates(from: info)
        let raw = candidates.first(where: { $0.format == "ts" })?.url ?? candidates.first?.url
        guard let raw, let url = URL(string: raw) else { return nil }
        cache[key] = url
        return url
    }
}

// MARK: - 悬停预览修饰器

/// 鼠标在封面停留 2 秒后在封面上播放静音预览；退出时立即停止并释放播放器。
private struct CoverPreviewModifier: ViewModifier {
    enum Source {
        case video(VideoCard)
        case live(LiveRoom)
    }

    let source: Source

    @State private var hovering = false
    @State private var showPreview = false
    @State private var player: AVPlayer?
    @State private var hoverTask: Task<Void, Never>?
    @State private var loadTask: Task<Void, Never>?

    private var isLive: Bool {
        if case .live = source { return true }
        return false
    }

    private var referer: String {
        switch source {
        case .video(let video):
            if let bvid = video.bvid { return "https://www.bilibili.com/video/\(bvid)" }
            return "https://www.bilibili.com/"
        case .live(let room):
            return "https://live.bilibili.com/\(room.id)"
        }
    }

    private var duration: Double {
        if case .video(let video) = source {
            return Double(max(0, video.duration))
        }
        return 0
    }

    func body(content: Content) -> some View {
        content
            .overlay {
                if showPreview, let player {
                    CoverPreviewSurface(player: player,
                                        isLive: isLive,
                                        duration: duration)
                }
            }
            .onHover(perform: handleHover)
            .onDisappear(perform: teardown)
    }

    private func handleHover(_ inside: Bool) {
        hovering = inside
        hoverTask?.cancel()
        if inside {
            guard !showPreview, player == nil else { return }
            hoverTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard !Task.isCancelled, hovering, !showPreview else { return }
                startPreview()
            }
        } else {
            teardown()
        }
    }

    private func startPreview() {
        showPreview = true
        loadTask?.cancel()
        loadTask = Task { @MainActor in
            let url: URL?
            switch source {
            case .video(let video):
                url = await CoverPreviewStore.shared.videoURL(for: video)
            case .live(let room):
                url = await CoverPreviewStore.shared.liveURL(roomID: room.id)
            }
            guard !Task.isCancelled, hovering, let url else {
                if !hovering { teardown() }
                showPreview = false
                return
            }

            let asset = AVURLAsset(url: url, options: [
                "AVURLAssetHTTPHeaderFieldsKey": [
                    "Referer": referer,
                    "User-Agent": BiliClient.userAgent,
                    "Origin": "https://www.bilibili.com"
                ]
            ])
            let item = AVPlayerItem(asset: asset)
            let previewPlayer = AVPlayer(playerItem: item)
            previewPlayer.isMuted = true
            previewPlayer.volume = 0
            previewPlayer.actionAtItemEnd = .pause
            player = previewPlayer
            previewPlayer.play()
        }
    }

    private func teardown() {
        hoverTask?.cancel()
        hoverTask = nil
        loadTask?.cancel()
        loadTask = nil
        showPreview = false
        player?.pause()
        player = nil
    }
}

extension View {
    /// 视频封面悬停静音预览。
    func coverPreview(video: VideoCard) -> some View {
        modifier(CoverPreviewModifier(source: .video(video)))
    }

    /// 直播封面悬停静音预览。
    func coverPreview(live room: LiveRoom) -> some View {
        modifier(CoverPreviewModifier(source: .live(room)))
    }
}

// MARK: - 预览画面

private struct CoverPreviewSurface: View {
    let player: AVPlayer
    let isLive: Bool
    let duration: Double

    @State private var progress: Double = 0

    var body: some View {
        ZStack {
            PreviewPlayerLayerView(player: player)
                .allowsHitTesting(false)

            if !isLive {
                progressArea
            }
        }
        .background(Color.black)
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { note in
            // 视频预览循环播放，直播不处理。
            guard !isLive,
                  let item = note.object as? AVPlayerItem,
                  item === player.currentItem else { return }
            player.seek(to: .zero)
            player.play()
        }
        .onDisappear {
            player.pause()
        }
    }

    /// 底部进度条：鼠标移到上方时按位置跳转预览进度。
    private var progressArea: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.35))
                        .frame(height: 3)
                    Capsule()
                        .fill(Palette.pink)
                        .frame(width: max(0, min(1, progress)) * max(0, geo.size.width - 16),
                               height: 3)
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 7)
                .frame(height: 26, alignment: .bottom)
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    guard case .active(let point) = phase else { return }
                    let width = max(1, geo.size.width - 16)
                    let ratio = max(0, min(1, (point.x - 8) / width))
                    progress = ratio
                    seek(to: ratio)
                }
            }
        }
    }

    private func seek(to ratio: Double) {
        guard duration > 0 else { return }
        let time = CMTime(seconds: ratio * duration, preferredTimescale: 600)
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
        if player.rate == 0 {
            player.play()
        }
    }
}

/// 用 AVPlayerLayer 显示预览画面，避免 SwiftUI VideoPlayer 带来额外控制层。
private struct PreviewPlayerLayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> PreviewLayerContainerView {
        let view = PreviewLayerContainerView()
        view.playerLayer.player = player
        return view
    }

    func updateNSView(_ nsView: PreviewLayerContainerView, context: Context) {
        nsView.playerLayer.player = player
    }
}

private final class PreviewLayerContainerView: NSView {
    let playerLayer = AVPlayerLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        playerLayer.videoGravity = .resizeAspectFill
        layer = playerLayer
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
    }
}
