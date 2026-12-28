import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct PlayerView: View {
    @EnvironmentObject var app: AppState
    @ObservedObject var viewModel: PlayerViewModel
    @ObservedObject var recorder = LiveRecorder.shared

    @State var isHovering = false
    @State var showFullDescription = false
    @State var downloadNotice: String?
    /// 视频播放时是否隐藏下方详情，仅保留播放区域。
    @State var isDetailHidden = false
    /// 详情区当前滚动距离，用于收起播放区域。
    @State var detailScrollOffset: CGFloat = 0
    /// 点「返回顶部」时自增，触发详情区回到顶部。
    @State var scrollToTopToken = 0
    /// 评论 / 回复输入框内容。
    @State var commentDraft = ""
    /// 正在回复的评论 rpid，nil 表示未展开回复框。
    @State var replyTargetID: Int?
    @State var replyDraft = ""
    /// 已展开楼中楼的根评论 rpid。
    @State var expandedThreads: Set<Int> = []
    /// 直播弹幕输入框。
    @State var danmakuDraft = ""
    /// 评论图片 / 表情的原图查看。
    @State var imageViewer: ImageViewerPayload?
    /// 正在展开查看内容的醒目留言 id，nil 表示全部收起只显示头像。
    @State var expandedSuperChatID: Int?
    /// 醒目留言的删除管理模式与已选中的 id。
    @State var superChatManaging = false
    @State var selectedSuperChatIDs: Set<Int> = []
    /// 播放区完全收起后，右下角悬浮小窗的中心与尺寸（可手动拖动、缩放）。
    @State var miniPlayerCenter: CGPoint?
    @State var miniPlayerSize = CGSize(width: 320, height: 180)
    @State var miniCenterAtDragStart: CGPoint?
    @State var miniSizeAtDragStart: CGSize?
    /// 收藏夹选择弹窗是否展开。
    @State var showFavoritePicker = false

    /// 滚过这段距离后播放区域完全收起。
    static let collapseDistance: CGFloat = 360

    var controlsVisible: Bool {
        // 仅声音模式改用播放区下方的常驻控制栏，画面内不再叠加控制层。
        if viewModel.isLive, viewModel.isAudioOnly { return false }
        return isHovering || !viewModel.isPlaying || viewModel.isLoading
    }

    /// 仅声音模式下常驻控制栏的高度。
    static let audioBarHeight: CGFloat = 42

    /// 直播弹幕侧栏宽度（右侧显示时）。
    static let chatPanelWidth: CGFloat = 320
    /// 相关推荐侧栏宽度。
    static let relatedPaneWidth: CGFloat = 300

    var body: some View {
        GeometryReader { proxy in
            let chatOnRight = viewModel.showsLiveChat && viewModel.liveChatPlacement == .right
            let chatHidden = viewModel.showsLiveChat && viewModel.liveChatPlacement == .hidden
            // 右侧显示、隐藏弹幕或隐藏详情时，画面区域铺满窗口，不留下方占位。
            let hidesDetail = !viewModel.showsLiveChat && isDetailHidden
            let fillsHeight = chatOnRight || chatHidden || hidesDetail
            // 相关推荐贯穿窗口右侧（从播放区顶端一直到底部），隐藏详情时一并隐藏。
            let showRelated = !fillsHeight && showsRelatedPane(proxy.size.width)
            let columnWidth = chatOnRight
                ? proxy.size.width
                : proxy.size.width - (showRelated ? Self.relatedPaneWidth + 1 : 0)
            let chatWidth = chatOnRight ? Self.chatPanelWidth : columnWidth
            let videoWidth = chatOnRight
                ? max(320, proxy.size.width - Self.chatPanelWidth)
                : columnWidth
            let baseHeight = fillsHeight
                ? proxy.size.height
                : min(videoWidth * 9.0 / 16.0, max(280, proxy.size.height * 0.66))
            // 向下滚动查看评论时，播放区域按滚动距离逐渐收起直至完全隐藏。
            // 仅声音模式：控制栏常驻在播放区与弹幕区之间，不遮挡画面。
            let audioBarVisible = viewModel.isLive && viewModel.isAudioOnly && !viewModel.isRecordingPlayback
            let collapse = fillsHeight || viewModel.showsLiveChat
                ? 0
                : min(1, max(0, detailScrollOffset / Self.collapseDistance))
            let playerHeight = baseHeight * (1 - collapse)
                - (audioBarVisible && fillsHeight ? Self.audioBarHeight : 0)
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    if chatOnRight {
                        HStack(spacing: 0) {
                            VStack(spacing: 0) {
                                playerArea(collapse: collapse)
                                    .frame(width: videoWidth, height: playerHeight)
                                if audioBarVisible {
                                    audioOnlyControlBar
                                        .frame(width: videoWidth, height: Self.audioBarHeight)
                                }
                            }
                            Rectangle()
                                .fill(Palette.line)
                                .frame(width: 1)
                            liveChatPanel(width: chatWidth)
                                .frame(width: chatWidth)
                        }
                        .frame(width: columnWidth,
                               height: playerHeight + (audioBarVisible ? Self.audioBarHeight : 0))
                    } else {
                        playerArea(collapse: collapse)
                            .frame(width: columnWidth, height: playerHeight)
                            .clipped()
                        if audioBarVisible {
                            audioOnlyControlBar
                                .frame(width: columnWidth, height: Self.audioBarHeight)
                                .clipped()
                        }
                        if viewModel.showsLiveChat {
                            if viewModel.liveChatPlacement == .bottom {
                                liveChatPanel(width: chatWidth)
                            }
                        } else if !isDetailHidden {
                            detailPanel
                        }
                    }
                }
                .frame(width: columnWidth)

                if showRelated {
                    Rectangle()
                        .fill(Palette.line)
                        .frame(width: 1)
                    relatedPane
                        .frame(width: Self.relatedPaneWidth)
                }
            }
            .overlay {
                if collapse >= 1 {
                    miniPlayer(in: proxy.size)
                }
            }
        }
        .background(Palette.bg)
        .preferredColorScheme(app.themeMode.colorScheme)
        .sheet(item: $imageViewer) { payload in
            ImageViewerSheet(payload: payload)
        }
        .task { await viewModel.load() }
        .onChange(of: viewModel.title) { _, _ in
            // 切换视频/合集内其他视频后回到顶部，恢复播放区域。
            scrollToTopToken += 1
        }
        .onDisappear { viewModel.stop() }
        .overlay(alignment: .bottom) {
            if let toast = app.toast {
                Text(toast)
                    .font(.ui(13))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 9)
                    .background(Color.black.opacity(0.78))
                    .clipShape(Capsule())
                    .padding(.bottom, 32)
                    .allowsHitTesting(false)
            }
        }
    }

    // MARK: - 播放区

    func playerArea(collapse: CGFloat) -> some View {
        ZStack {
            Color.black

            // 直播间起播需要拉流与解码，先用封面占位，避免这几秒纯黑屏。
            if viewModel.isLive, !viewModel.isAudioOnly,
               !viewModel.liveFrameReady, !viewModel.cover.isEmpty {
                RemoteImage(url: viewModel.cover, contentMode: .fill)
                    .overlay(Color.black.opacity(0.5))
                    .blur(radius: 3)
                    .clipped()
                    .allowsHitTesting(false)
            }

            // 仅声音时保留播放图层（隐藏），避免移除图层导致鼠标悬停跟踪失效、控制栏无法唤出。
            // 详情区滚到最底、悬浮小窗接管播放时移除主画面图层，避免同一个 AVPlayer 同时挂载两个图层抖动。
            if collapse < 1 {
                VideoSurface(player: viewModel.player)
                    .opacity(viewModel.isLive && viewModel.isAudioOnly ? 0 : 1)
            } else {
                Color.black
            }

            if viewModel.isLive, viewModel.isAudioOnly {
                audioOnlyPlaceholder
            }

            // 直播结束/断流时保留最后一帧静态画面，而不是留下纯黑窗口。
            if viewModel.isLive, viewModel.liveEnded {
                Group {
                    if let frame = viewModel.liveEndFrame {
                        Image(nsImage: frame)
                            .resizable()
                            .scaledToFit()
                    } else if !viewModel.cover.isEmpty {
                        RemoteImage(url: viewModel.cover, contentMode: .fit)
                    } else {
                        Color.black
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black)
                .overlay(Color.black.opacity(0.35))
                .overlay {
                    VStack(spacing: 8) {
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .font(.ui(24, weight: .medium))
                            .foregroundStyle(.white.opacity(0.9))
                        Text("直播已结束")
                            .font(.ui(13, weight: .medium))
                            .foregroundStyle(.white)
                    }
                }
                .allowsHitTesting(false)
            }

            if app.danmakuEnabled, !viewModel.danmakuItems.isEmpty,
               !(viewModel.isLive && viewModel.isAudioOnly) {
                DanmakuLayer(items: viewModel.danmakuItems,
                             clock: viewModel.clock,
                             opacity: app.danmakuOpacity,
                             fontSize: app.danmakuFontSize)
            }

            // 滚动收起时，画面底部做磨砂淡出，与下方详情区的交界不再生硬。
            boundaryFade
                .opacity(min(1, Double(collapse) * 4))
                .allowsHitTesting(false)

            if viewModel.isLoading
                || (viewModel.isLive && !viewModel.isAudioOnly && !viewModel.liveFrameReady
                    && !viewModel.liveEnded && viewModel.errorMessage == nil) {
                VStack(spacing: 10) {
                    ProgressView().controlSize(.large).tint(.white)
                    Text(viewModel.isLive ? "正在加载直播画面…" : "加载视频中…")
                        .font(.ui(12))
                        .foregroundStyle(.white.opacity(0.7))
                }
            } else if let error = viewModel.errorMessage {
                VStack(spacing: 14) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.ui(34))
                        .foregroundStyle(Palette.pink)
                    Text(error)
                        .font(.ui(13))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                    Button {
                        Task { await viewModel.retry() }
                    } label: {
                        Text("重试")
                            .font(.ui(12, weight: .medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 22)
                            .padding(.vertical, 7)
                            .background(Palette.pink)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .padding(30)
            }

            controlOverlay
                .opacity(controlsVisible ? 1 : 0)
                .animation(.easeInOut(duration: 0.2), value: controlsVisible)
                .allowsHitTesting(controlsVisible)

            // 方向键操作提示：快进/快退时间、音量百分比。
            if let hint = viewModel.keyHint {
                Text(hint)
                    .font(.ui(13, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(Color.black.opacity(0.66))
                    .clipShape(Capsule())
                    .allowsHitTesting(false)
            }

            if let downloadNotice {
                VStack {
                    Text(downloadNotice)
                        .font(.ui(12))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.black.opacity(0.75))
                        .clipShape(Capsule())
                        .padding(.top, 16)
                    Spacer()
                }
                .allowsHitTesting(false)
            }
        }
        .contentShape(Rectangle())
        // 用连续悬停而不是 onHover：切换仅声音时画面内容变化会让 onHover 收不到重新进入事件，
        // 导致控制栏一直隐藏、点不到。连续悬停只要鼠标在区域内移动就会重新显示。
        .onContinuousHover { phase in
            switch phase {
            case .active:
                isHovering = true
            case .ended:
                isHovering = false
            }
        }
        .onTapGesture(count: 2) {
            NSApp.keyWindow?.toggleFullScreen(nil)
        }
    }

    /// 播放区底部的磨砂渐变，让画面与下方详情区之间平滑过渡。
    var boundaryFade: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            ZStack(alignment: .bottom) {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .mask(
                        LinearGradient(colors: [.black, .clear],
                                       startPoint: .bottom, endPoint: .top)
                    )
                LinearGradient(colors: [Palette.bg, .clear],
                               startPoint: .bottom, endPoint: .top)
                    .frame(height: 26)
            }
            .frame(height: 56)
        }
    }

    /// 直播「仅播放声音」时的占位画面：只保留封面与提示，不渲染视频。
    var audioOnlyPlaceholder: some View {
        ZStack {
            Color.black
            if !viewModel.cover.isEmpty {
                RemoteImage(url: viewModel.cover, contentMode: .fill)
                    .overlay(Color.black.opacity(0.68))
                    .blur(radius: 12)
                    .clipped()
            }
            VStack(spacing: 10) {
                Image(systemName: "waveform")
                    .font(.ui(38, weight: .light))
                    .foregroundStyle(.white.opacity(0.9))
                Text("仅播放声音")
                    .font(.ui(14, weight: .medium))
                    .foregroundStyle(.white)
                Text("画面已关闭，可在控制栏切回视频模式")
                    .font(.ui(11))
                    .foregroundStyle(.white.opacity(0.6))
            }
        }
        .allowsHitTesting(false)
    }

    /// 仅声音模式下常驻的控制栏：放在播放区与弹幕区之间，不占用画面，随时可操作。
    var audioOnlyControlBar: some View {
        controls
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black.opacity(0.9))
            .overlay(alignment: .top) {
                Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
            }
            .overlay(alignment: .bottom) {
                Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
            }
    }

    // MARK: - 悬浮小窗（播放区完全收起时）

    /// 向上滚动到播放区完全消失后，在右下角继续播放视频：可拖动移动、拖右下角缩放。
    func miniPlayer(in container: CGSize) -> some View {
        let size = clampedMiniSize(miniPlayerSize, in: container)
        let center = clampedMiniCenter(miniPlayerCenter ?? defaultMiniCenter(size: size, in: container),
                                       size: size,
                                       in: container)
        return ZStack {
            Color.black
            VideoSurface(player: viewModel.player)
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(alignment: .top) {
            miniTitleBar
        }
        .overlay(alignment: .bottomTrailing) {
            miniResizeHandle(size: size, container: container)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.white.opacity(0.16), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
        .contentShape(Rectangle())
        .gesture(
            // 用全局坐标系：小窗自身会跟随拖动移动，若用默认的局部坐标系，
            // 位移参考点会跟着窗口一起移动，导致窗口持续抖动。
            DragGesture(coordinateSpace: .global)
                .onChanged { value in
                    if miniCenterAtDragStart == nil { miniCenterAtDragStart = center }
                    let start = miniCenterAtDragStart ?? center
                    miniPlayerCenter = clampedMiniCenter(
                        CGPoint(x: start.x + value.translation.width,
                                y: start.y + value.translation.height),
                        size: size,
                        in: container)
                }
                .onEnded { _ in miniCenterAtDragStart = nil }
        )
        .position(center)
    }

    var miniTitleBar: some View {
        HStack(spacing: 6) {
            Text(viewModel.title)
                .font(.ui(11, weight: .medium))
                .foregroundStyle(.white)
                .lineLimit(1)
            Spacer(minLength: 0)
            Button {
                scrollToTopToken += 1
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.ui(10, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 20)
                    .background(Color.white.opacity(0.18))
                    .clipShape(RoundedRectangle(cornerRadius: 5))
            }
            .buttonStyle(.plain)
            .help("恢复播放窗口")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            LinearGradient(colors: [Color.black.opacity(0.62), .clear],
                           startPoint: .top, endPoint: .bottom)
        )
    }

    /// 右下角缩放柄：拖动时保持 16:9。
    ///
    /// 右上角已有「恢复播放窗口」按钮，图标相同会让人误以为有两个返回键，
    /// 因此这里不再画图标，只保留一小块不可见的拖动热区。
    func miniResizeHandle(size: CGSize, container: CGSize) -> some View {
        Color.clear
            .frame(width: 22, height: 22)
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(coordinateSpace: .global)
                    .onChanged { value in
                        if miniSizeAtDragStart == nil { miniSizeAtDragStart = size }
                        let start = miniSizeAtDragStart ?? size
                        let maxWidth = max(220, min(container.width * 0.55, 640))
                        let width = min(max(start.width + value.translation.width, 220), maxWidth)
                        miniPlayerSize = CGSize(width: width, height: (width * 9 / 16).rounded())
                    }
                    .onEnded { _ in miniSizeAtDragStart = nil }
            )
            .padding(2)
    }

    func clampedMiniSize(_ size: CGSize, in container: CGSize) -> CGSize {
        let maxWidth = max(220, min(container.width * 0.55, 640))
        let width = min(max(size.width, 220), maxWidth)
        return CGSize(width: width, height: (width * 9 / 16).rounded())
    }

    func defaultMiniCenter(size: CGSize, in container: CGSize) -> CGPoint {
        CGPoint(x: container.width - size.width / 2 - 20,
                y: container.height - size.height / 2 - 20)
    }

    func clampedMiniCenter(_ center: CGPoint, size: CGSize, in container: CGSize) -> CGPoint {
        let margin: CGFloat = 8
        let minX = size.width / 2 + margin
        let maxX = max(minX, container.width - size.width / 2 - margin)
        let minY = size.height / 2 + margin
        let maxY = max(minY, container.height - size.height / 2 - margin)
        return CGPoint(x: min(max(center.x, minX), maxX),
                       y: min(max(center.y, minY), maxY))
    }

    var controlOverlay: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.black.opacity(0.65), .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: 64)
                .overlay(alignment: .topLeading) {
                    HStack(spacing: 8) {
                        if viewModel.isLive {
                            HStack(spacing: 4) {
                                Circle().fill(Palette.pink).frame(width: 6, height: 6)
                                Text("直播中")
                                    .font(.ui(11, weight: .medium))
                                    .foregroundStyle(.white)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.black.opacity(0.4))
                            .clipShape(Capsule())

                            // 主播小头像：点击进入主播主页。
                            if let mid = viewModel.upMid {
                                Button {
                                    app.navigate(.space(mid))
                                } label: {
                                    AvatarView(url: ImageURL.thumb(viewModel.upFace, width: 80, height: 80),
                                               size: 22)
                                        .overlay {
                                            Circle().stroke(Color.white.opacity(0.75), lineWidth: 1)
                                        }
                                }
                                .buttonStyle(.plain)
                                .help(viewModel.upName.isEmpty ? "进入主播主页" : "进入 \(viewModel.upName) 的主页")
                            }

                            if viewModel.isAudioOnly {
                                HStack(spacing: 4) {
                                    Image(systemName: "speaker.wave.2.fill")
                                        .font(.ui(9, weight: .medium))
                                    Text("仅声音")
                                        .font(.ui(11, weight: .medium))
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.black.opacity(0.4))
                                .clipShape(Capsule())
                            }
                        }
                        // 直播不显示标题：标题较长时会挤占画面顶部空间。
                        if !viewModel.isLive {
                            Text(viewModel.title)
                                .font(.ui(13, weight: .medium))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 12)
                }

            Spacer()

            LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .top, endPoint: .bottom)
                .frame(height: 92)
                .overlay(alignment: .bottom) {
                    controls
                        .padding(.horizontal, 16)
                        .padding(.bottom, 10)
                }
        }
    }

    var controls: some View {
        HStack(spacing: 12) {
            // 仅声音模式下画面被占位图替换，主播头像在此栏常驻。
            if viewModel.isLive, viewModel.isAudioOnly, let mid = viewModel.upMid {
                Button {
                    app.navigate(.space(mid))
                } label: {
                    AvatarView(url: ImageURL.thumb(viewModel.upFace, width: 80, height: 80), size: 24)
                }
                .buttonStyle(.plain)
                .help(viewModel.upName.isEmpty ? "进入主播主页" : "进入 \(viewModel.upName) 的主页")
            }

            Button {
                viewModel.togglePlay()
            } label: {
                Image(systemName: viewModel.isPlaying ? "pause.fill" : "play.fill")
                    .font(.ui(16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)

            if !viewModel.showsLiveChat {
                PlaybackProgressControls(viewModel: viewModel, clock: viewModel.clock)

                if !viewModel.chapters.isEmpty {
                    chapterMenu
                }
            } else {
                Text(viewModel.isRecordingPlayback ? "录制回放" : "直播画面")
                    .font(.ui(11))
                    .foregroundStyle(.white.opacity(0.8))
                Spacer()
            }

            Button {
                app.danmakuEnabled.toggle()
            } label: {
                Image(systemName: app.danmakuEnabled ? "text.bubble.fill" : "text.bubble")
                    .font(.ui(14, weight: .medium))
                    .foregroundStyle(app.danmakuEnabled ? Palette.pink : .white.opacity(0.8))
            }
            .buttonStyle(.plain)
            .help("弹幕开关")

            Button {
                Task {
                    if let url = await viewModel.captureSnapshot() {
                        app.showToast("截图已保存：\(url.lastPathComponent)")
                    } else {
                        app.showToast("截图失败，请稍后重试")
                    }
                }
            } label: {
                Image(systemName: "camera")
                    .font(.ui(14, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
            }
            .buttonStyle(.plain)
            .help("截图（保存到 下载/哔哩哔哩/截图/视频名称）")

            if viewModel.showsLiveChat {
                Menu {
                    ForEach(LiveChatPlacement.allCases) { placement in
                        Button {
                            viewModel.liveChatPlacement = placement
                        } label: {
                            if placement == viewModel.liveChatPlacement {
                                Label(placement.title, systemImage: "checkmark")
                            } else {
                                Label(placement.title, systemImage: placement.icon)
                            }
                        }
                    }
                } label: {
                    Image(systemName: "rectangle.rightthird.inset.filled")
                        .font(.ui(14, weight: .medium))
                        .foregroundStyle(.white.opacity(0.85))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("弹幕列表位置")
            }

            if viewModel.isLive {
                Button {
                    viewModel.toggleAudioOnly()
                } label: {
                    Image(systemName: viewModel.isAudioOnly ? "speaker.wave.2.fill" : "speaker.wave.2")
                        .font(.ui(14, weight: .medium))
                        .foregroundStyle(viewModel.isAudioOnly ? Palette.pink : .white.opacity(0.85))
                }
                .buttonStyle(.plain)
                .help(viewModel.isAudioOnly ? "恢复视频画面" : "仅播放声音")

                // 仅声音模式下，直播间支持杜比时提供音质选择。
                if viewModel.isAudioOnly, viewModel.liveDolbyQN != nil {
                    Menu {
                        Button {
                            viewModel.selectLiveAudioQuality(dolby: false)
                        } label: {
                            if viewModel.isDolbyAudio {
                                Label("标准音质", systemImage: "checkmark")
                            } else {
                                Text("标准音质")
                            }
                        }
                        Button {
                            viewModel.selectLiveAudioQuality(dolby: true)
                        } label: {
                            if viewModel.isDolbyAudio {
                                Label("杜比全景声", systemImage: "checkmark")
                            } else {
                                Text("杜比全景声")
                            }
                        }
                    } label: {
                        Text(viewModel.isDolbyAudio ? "杜比" : "音质")
                            .font(.ui(12, weight: .medium))
                            .foregroundStyle(viewModel.isDolbyAudio ? Palette.pink : .white.opacity(0.9))
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("直播音质")
                }

                let recording = recorder.isRecording(owner: viewModel.recordingOwner)
                Button {
                    Task { await viewModel.toggleRecording() }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: recording ? "stop.circle.fill" : "record.circle")
                            .font(.ui(15, weight: .medium))
                        if recording {
                            Text(Fmt.duration(Int(recorder.elapsed(for: viewModel.recordingOwner))))
                                .font(.ui(11, weight: .medium))
                                .monospacedDigit()
                        }
                    }
                    .foregroundStyle(recording ? Palette.pink : .white.opacity(0.85))
                }
                .buttonStyle(.plain)
                .help(recording ? "停止录制" : "录制直播")

                qualityMenu {
                    Text(qualityTitle)
                        .font(.ui(12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                }
            } else if !viewModel.isRecordingPlayback {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) { isDetailHidden.toggle() }
                } label: {
                    Image(systemName: isDetailHidden
                          ? "rectangle.inset.filled"
                          : "rectangle.bottomthird.inset.filled")
                        .font(.ui(14))
                        .foregroundStyle(.white.opacity(0.85))
                }
                .buttonStyle(.plain)
                .help(isDetailHidden ? "显示详情" : "隐藏详情，仅显示播放区域")

                speedMenu {
                    Image(systemName: "gauge.with.dots.needle.67percent")
                        .font(.ui(14))
                        .foregroundStyle(.white.opacity(0.85))
                }

                qualityMenu {
                    Text(qualityTitle)
                        .font(.ui(12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                }

                if !viewModel.audioQualityTitle.isEmpty {
                    Text(viewModel.audioQualityTitle)
                        .font(.ui(10, weight: .medium))
                        .foregroundStyle(Palette.pink)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Palette.pink.opacity(0.16))
                        .clipShape(Capsule())
                }

                downloadMenu {
                    Image(systemName: "arrow.down.circle")
                        .font(.ui(14))
                        .foregroundStyle(.white.opacity(0.85))
                }
            }

            Button {
                NSApp.keyWindow?.toggleFullScreen(nil)
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.ui(13))
                    .foregroundStyle(.white.opacity(0.85))
            }
            .buttonStyle(.plain)
            .help("全屏")
        }
    }

    var qualityTitle: String {
        viewModel.qualities.first(where: { $0.id == viewModel.selectedQuality })?.title ?? "清晰度"
    }

    func speedMenu<Label: View>(@ViewBuilder label: () -> Label) -> some View {
        Menu {
            ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { rate in
                Button {
                    viewModel.setRate(rate)
                } label: {
                    Text(rate == 1 ? "1.0x 倍速" : "\(rate)x 倍速")
                }
            }
        } label: {
            label()
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    /// 章节（分段）菜单：列出 UP 主划分的时间点，点击跳转。
    var chapterMenu: some View {
        Menu {
            ForEach(viewModel.chapters) { chapter in
                Button {
                    viewModel.seek(to: chapter.start)
                } label: {
                    Text("\(Fmt.duration(Int(chapter.start)))  \(chapter.title)")
                }
            }
        } label: {
            Text("章节 · \(viewModel.currentChapter?.title ?? "选择")")
                .font(.ui(11, weight: .medium))
                .foregroundStyle(.white.opacity(0.9))
                .lineLimit(1)
                .fixedSize()
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("视频章节")
    }

    func qualityMenu<Label: View>(@ViewBuilder label: () -> Label) -> some View {
        Menu {
            if viewModel.qualities.isEmpty {
                Text("暂无可用清晰度")
            } else {
                ForEach(viewModel.qualities) { quality in
                    Button {
                        Task { await viewModel.selectQuality(quality.id) }
                    } label: {
                        Text(quality.title)
                    }
                }
            }
        } label: {
            label()
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    // MARK: - 下载

    var downloadQualities: [QualityOption] {
        viewModel.qualities.isEmpty
            ? [QualityOption(id: viewModel.selectedQuality, title: qualityTitle)]
            : viewModel.qualities
    }

    func downloadMenu<Label: View>(@ViewBuilder label: () -> Label) -> some View {
        Menu {
            ForEach(downloadQualities) { quality in
                Button {
                    startDownload(quality)
                } label: {
                    Text(quality.title)
                }
            }
            Divider()
            Button {
                startDownload(nil, audioOnly: true)
            } label: {
                Text("仅下载音频（M4A）")
            }
        } label: {
            label()
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("下载视频 / 音频")
    }

    func startDownload(_ quality: QualityOption?, audioOnly: Bool = false) {
        guard let source = viewModel.downloadSource else {
            showDownloadNotice("暂无可下载的视频信息")
            return
        }
        let qualityID = quality?.id ?? viewModel.selectedQuality
        let displayTitle = quality?.title ?? qualityTitle
        DownloadManager.shared.start(source: source,
                                     quality: qualityID,
                                     qualityTitle: displayTitle,
                                     title: viewModel.title,
                                     audioOnly: audioOnly)
        showDownloadNotice(audioOnly ? "已开始下载音频" : "已开始下载：\(displayTitle)")
    }

    func showDownloadNotice(_ text: String) {
        downloadNotice = text
        Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if downloadNotice == text { downloadNotice = nil }
        }
    }



}

/// 播放页右侧的相关推荐行。
struct RelatedVideoRow: View {
    let video: VideoCard
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 8) {
                RemoteImage(url: ImageURL.thumb(video.cover))
                    .frame(width: 104, height: 65)
                    .clipShape(RoundedRectangle(cornerRadius: 5))

                VStack(alignment: .leading, spacing: 3) {
                    Text(video.title)
                        .font(.ui(12))
                        .foregroundStyle(Palette.text1)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Text(video.upName.isEmpty ? "UP主" : video.upName)
                        .font(.ui(10))
                        .foregroundStyle(Palette.text3)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Text("\(Fmt.count(video.views)) 播放")
                        Text(Fmt.duration(video.duration))
                    }
                    .font(.ui(10))
                    .foregroundStyle(Palette.text3)
                }
                .frame(height: 65, alignment: .top)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(hovering ? Palette.hover : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// 播放进度条与时间显示：单独观察播放时钟，避免每 30ms 的进度更新带动整个播放页（含评论列表）重绘。
struct PlaybackProgressControls: View {
    @ObservedObject var viewModel: PlayerViewModel
    @ObservedObject var clock: PlaybackClock

    @State private var isSeeking = false
    @State private var sliderValue: Double = 0

    var body: some View {
        HStack(spacing: 12) {
            Text(Fmt.duration(Int(clock.time)))
                .font(.ui(11, weight: .medium))
                .foregroundStyle(.white.opacity(0.9))
                .monospacedDigit()

            Slider(value: Binding(get: {
                isSeeking ? sliderValue : min(clock.time, max(viewModel.duration, 1))
            }, set: { sliderValue = $0 }), in: 0...max(viewModel.duration, 1)) { editing in
                isSeeking = editing
                if !editing {
                    viewModel.seek(to: sliderValue)
                }
            }
            .tint(Palette.pink)
            .controlSize(.small)
            .overlay { chapterMarks }

            Text(Fmt.duration(Int(viewModel.duration)))
                .font(.ui(11, weight: .medium))
                .foregroundStyle(.white.opacity(0.9))
                .monospacedDigit()
        }
    }

    /// 进度条上的章节分隔标记。
    private var chapterMarks: some View {
        GeometryReader { proxy in
            let total = max(viewModel.duration, 1)
            ForEach(viewModel.chapters) { chapter in
                Rectangle()
                    .fill(.white.opacity(0.9))
                    .frame(width: 1.5, height: 5)
                    .position(x: proxy.size.width * min(1, max(0, chapter.start / total)),
                              y: proxy.size.height / 2)
            }
        }
        .allowsHitTesting(false)
    }
}

/// 监听所在 NSScrollView 的滚动距离。
/// macOS 的 ScrollView 由 NSScrollView 支撑，滚动只改变 clipView 的 bounds，
/// 内容视图的 GeometryReader 不会收到更新，因此直接观察底层滚动视图。
struct ScrollOffsetObserver: NSViewRepresentable {
    let onChange: (CGFloat) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        context.coordinator.onChange = onChange
        DispatchQueue.main.async { context.coordinator.attach(to: view) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.onChange = onChange
        DispatchQueue.main.async { context.coordinator.attach(to: nsView) }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onChange: onChange)
    }

    final class Coordinator {
        var onChange: (CGFloat) -> Void
        private weak var scrollView: NSScrollView?
        private var observer: NSObjectProtocol?

        init(onChange: @escaping (CGFloat) -> Void) {
            self.onChange = onChange
        }

        /// SwiftUI 插入视图层级有延迟，需要重试才能找到外层滚动视图。
        func attach(to view: NSView, retries: Int = 40) {
            guard scrollView == nil else { return }
            var superview = view.superview
            while let current = superview {
                if let found = current as? NSScrollView {
                    scrollView = found
                    let clipView = found.contentView
                    clipView.postsBoundsChangedNotifications = true
                    observer = NotificationCenter.default.addObserver(
                        forName: NSView.boundsDidChangeNotification,
                        object: clipView,
                        queue: .main
                    ) { [weak self] _ in
                        guard let self, let scrollView = self.scrollView else { return }
                        self.onChange(max(0, scrollView.contentView.bounds.origin.y))
                    }
                    return
                }
                superview = current.superview
            }
            guard retries > 0 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self, weak view] in
                guard let self, let view else { return }
                self.attach(to: view, retries: retries - 1)
            }
        }

        deinit {
            if let observer {
                NotificationCenter.default.removeObserver(observer)
            }
        }
    }
}

/// 收藏夹选择弹窗：勾选即收藏到对应收藏夹，取消勾选即从该收藏夹移除。
struct FavoriteFolderPicker: View {
    @EnvironmentObject private var app: AppState
    @ObservedObject var viewModel: PlayerViewModel
    @Binding var isPresented: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text("收藏到")
                    .font(.ui(13, weight: .semibold))
                    .foregroundStyle(Palette.text1)
                if viewModel.favoriteFoldersLoading {
                    ProgressView().controlSize(.mini)
                }
                Spacer(minLength: 4)
                if !viewModel.favoritedFolderIDs.isEmpty {
                    Text("已选 \(viewModel.favoritedFolderIDs.count) 个")
                        .font(.ui(11))
                        .foregroundStyle(Palette.text3)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider().overlay(Palette.line)

            if viewModel.favoriteFolders.isEmpty {
                Text(viewModel.favoriteFoldersLoading ? "正在加载收藏夹…" : "还没有创建收藏夹，请先在网页端创建")
                    .font(.ui(12))
                    .foregroundStyle(Palette.text3)
                    .padding(14)
            } else {
                // SwiftUI 弹窗按内容的理想尺寸展示，ScrollView 单独用 maxHeight 会被压扁，
                // 这里按行数算出固定高度（超过 8 行才滚动）。
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(viewModel.favoriteFolders) { folder in
                            row(folder)
                        }
                    }
                }
                .frame(height: listHeight)
            }

            Divider().overlay(Palette.line)

            HStack {
                Spacer()
                Button("完成") { isPresented = false }
                    .buttonStyle(.plain)
                    .font(.ui(12, weight: .medium))
                    .foregroundStyle(Palette.pink)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
        }
        .frame(width: 300)
        .task {
            if let error = await viewModel.loadFavoriteFolders(userMid: app.user?.mid) {
                app.showToast(error)
            }
        }
    }

    /// 列表高度按收藏夹数量计算，最多显示 8 行。
    private var listHeight: CGFloat {
        let rows = min(max(viewModel.favoriteFolders.count, 1), 8)
        return CGFloat(rows) * 34
    }

    private func row(_ folder: FavoriteFolder) -> some View {
        let checked = viewModel.favoritedFolderIDs.contains(folder.id)
        return Button {
            Task {
                if let error = await viewModel.toggleFavoriteFolder(folder.id) {
                    app.showToast(error)
                }
            }
        } label: {
            HStack(spacing: 9) {
                Image(systemName: checked ? "checkmark.square.fill" : "square")
                    .font(.ui(13))
                    .foregroundStyle(checked ? Palette.pink : Palette.text3)
                Text(folder.displayName)
                    .font(.ui(12))
                    .foregroundStyle(Palette.text1)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text("\(folder.media_count ?? 0)")
                    .font(.ui(11))
                    .foregroundStyle(Palette.text3)
            }
            .padding(.horizontal, 14)
            .frame(height: 34)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(checked ? "点击从该收藏夹移除" : "点击收藏到该收藏夹")
    }
}

