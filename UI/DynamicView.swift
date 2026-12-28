import SwiftUI
import AppKit

enum DynamicFilter: String, CaseIterable, Identifiable {
    case all
    case video
    case pgc
    case article

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "全部"
        case .video: return "视频投稿"
        case .pgc: return "追番追剧"
        case .article: return "专栏"
        }
    }
}

struct DynamicView: View {
    @EnvironmentObject private var app: AppState
    /// 数据与操作都在 ViewModel 里，视图只做渲染与转发。
    @StateObject private var vm = DynamicViewModel()

    // 仅视图自身的交互状态
    @State private var commentTarget: DynamicItem?
    @State private var imageViewer: ImageViewerPayload?
    @State private var forwardTarget: DynamicDetailTarget?
    /// 关注头像横滑区域的位置与翻页索引。
    @State private var avatarMetrics = AvatarScrollMetrics()
    @State private var avatarAnchor = 0

    // 数据状态的同名投影，渲染代码保持原样。
    private var filter: DynamicFilter {
        get { vm.filter }
        nonmutating set { vm.filter = newValue }
    }
    private var selectedAuthor: FollowingUser? {
        get { vm.selectedAuthor }
        nonmutating set { vm.selectedAuthor = newValue }
    }
    private var items: [DynamicItem] { vm.items }
    private var offset: String? { vm.offset }
    private var isLoading: Bool { vm.isLoading }
    private var isLoadingMore: Bool { vm.isLoadingMore }
    private var errorMessage: String? { vm.errorMessage }
    private var hasMore: Bool { vm.hasMore }
    private var followings: [FollowingUser] { vm.followings }
    private var allFollowings: [FollowingUser] { vm.allFollowings }
    private var lives: [FollowingLiveRoom] { vm.lives }
    private var updatedMids: Set<Int> { vm.updatedMids }
    private var updateAuthors: [FollowingUser] { vm.updateAuthors }

    var body: some View {
        Group {
            if !BiliClient.shared.isLoggedIn {
                LoginPromptView(title: "登录后即可查看关注的 UP 主动态") {
                    app.showLogin = true
                }
                .background(Palette.bg)
            } else {
                HStack(spacing: 0) {
                    if !lives.isEmpty {
                        liveSidebar
                        Rectangle()
                            .fill(Palette.line)
                            .frame(width: 1)
                    }
                    feedArea
                }
            }
        }
        .background(Palette.bg)
        .sheet(item: $commentTarget) { item in
            DynamicCommentsSheet(dynamic: item)
        }
        .sheet(item: $imageViewer) { payload in
            ImageViewerSheet(payload: payload)
        }
        .sheet(item: $forwardTarget) { target in
            DynamicDetailSheet(target: target)
        }
        .task {
            guard BiliClient.shared.isLoggedIn else { return }
            vm.app = app
            await loadSidebar()
            if items.isEmpty { await reload() }
        }
        .onChange(of: app.user?.mid) { _, _ in
            guard BiliClient.shared.isLoggedIn else { return }
            Task {
                await loadSidebar()
                await reload()
            }
        }
        .onChange(of: app.refreshToken) { _, _ in
            guard BiliClient.shared.isLoggedIn else { return }
            Task {
                await loadSidebar()
                await reload()
            }
        }
    }

    // MARK: - 左侧：正在直播

    private var liveSidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text("正在直播")
                    .font(.ui(13, weight: .semibold))
                    .foregroundStyle(Palette.text1)
                Text("\(lives.count)")
                    .font(.ui(12, weight: .semibold))
                    .foregroundStyle(Palette.pink)
                Spacer()
                Button {
                    app.navigate(.live)
                } label: {
                    HStack(spacing: 2) {
                        Text("更多关注")
                        Image(systemName: "chevron.right")
                    }
                    .font(.ui(11))
                    .foregroundStyle(Palette.text3)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.top, 18)
            .padding(.bottom, 10)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(lives) { room in
                        Button {
                            PlayerWindowController.shared.openLive(room: room.asLiveRoom, app: app)
                        } label: {
                            HStack(alignment: .top, spacing: 10) {
                                ZStack(alignment: .bottomLeading) {
                                    RemoteImage(url: ImageURL.thumb(room.cover, width: 112, height: 112))
                                        .frame(width: 56, height: 56)
                                        .clipShape(RoundedRectangle(cornerRadius: 4))
                                    Text("直播中")
                                        .font(.ui(9, weight: .medium))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(Palette.pink)
                                        .clipShape(RoundedRectangle(cornerRadius: 3))
                                        .offset(x: 3, y: -3)
                                }
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(room.name)
                                        .font(.ui(12, weight: .medium))
                                        .foregroundStyle(Palette.text2)
                                        .lineLimit(1)
                                    Text(room.title)
                                        .font(.ui(11))
                                        .foregroundStyle(Palette.text3)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                    Text("\(Fmt.count(room.online)) 人气")
                                        .font(.ui(10))
                                        .foregroundStyle(Palette.text3)
                                }
                                Spacer(minLength: 0)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 18)
            }
        }
        .frame(width: 228)
    }

    // MARK: - 右侧动态流

    private var feedArea: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                avatarRow
                if let author = selectedAuthor {
                    authorHeader(author)
                } else {
                    tabs
                }

                Rectangle()
                    .fill(Palette.line)
                    .frame(height: 1)

                if isLoading && items.isEmpty {
                    LoadingStateView()
                } else if let errorMessage, items.isEmpty {
                    ErrorStateView(message: errorMessage) { Task { await reload() } }
                } else {
                    ForEach(items) { item in
                        DynamicCardView(item: item) { bvid, title in
                            app.play(video: VideoCard(id: bvid, bvid: bvid, title: title,
                                                      cover: "", duration: 0))
                        } onOpenSpace: { mid in
                            app.navigate(.space(mid))
                        } onOpenComments: {
                            commentTarget = item
                        } onOpenImages: { urls, index in
                            imageViewer = ImageViewerPayload(images: urls, index: index)
                        } onOpenForward: { item in
                            forwardTarget = DynamicDetailTarget(item: item)
                        } onOpenLive: { room in
                            PlayerWindowController.shared.openLive(room: room, app: app)
                        }

                        Rectangle()
                            .fill(Palette.line)
                            .frame(height: 1)
                    }

                    if isLoadingMore {
                        ProgressView()
                            .controlSize(.small)
                            .padding(18)
                            .frame(maxWidth: .infinity)
                    } else if hasMore {
                        Color.clear
                            .frame(height: 2)
                            .onAppear { Task { await loadMore() } }
                    } else {
                        Text("没有更多动态了")
                            .font(.ui(12))
                            .foregroundStyle(Palette.text3)
                            .frame(maxWidth: .infinity)
                            .padding(20)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
        }
    }

    private var avatarRow: some View {
        ScrollViewReader { proxy in
            avatarStrip()
                .overlay(alignment: .leading) {
                    if avatarCanScrollLeft {
                        scrollArrow(direction: -1, edge: .leading, proxy: proxy)
                    }
                }
                .overlay(alignment: .trailing) {
                    if avatarCanScrollRight {
                        scrollArrow(direction: 1, edge: .trailing, proxy: proxy)
                    }
                }
        }
    }

    /// 横向头像栏，并为每个头像设置 id 以便按钮翻页定位。
    private func avatarStrip() -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 14) {
                Button {
                    let wasAuthor = selectedAuthor != nil
                    selectedAuthor = nil
                    if filter != .all {
                        filter = .all
                        Task { await reload() }
                    } else if wasAuthor {
                        Task { await reload() }
                    }
                } label: {
                    VStack(spacing: 6) {
                        ZStack {
                            Circle().fill(Palette.blue.opacity(0.12))
                            Image(systemName: "circle.hexagongrid.fill")
                                .font(.ui(19, weight: .medium))
                                .foregroundStyle(Palette.blue)
                        }
                        .frame(width: 44, height: 44)

                        Text("全部动态")
                            .font(.ui(11))
                            .foregroundStyle(Palette.blue)
                            .lineLimit(1)
                            .frame(width: 64)
                            .frame(minHeight: 30, alignment: .top)
                    }
                    .frame(width: 64)
                }
                .buttonStyle(.plain)
                .help("回到全部动态")
                .id(0)

                ForEach(Array(followings.enumerated()), id: \.element.id) { index, user in
                    Button {
                        selectAuthor(user)
                    } label: {
                        VStack(spacing: 6) {
                            AvatarView(url: ImageURL.thumb(user.face, width: 96, height: 96), size: 44)
                                .overlay(alignment: .bottomTrailing) {
                                    if updatedMids.contains(user.id) {
                                        Circle()
                                            .fill(Palette.blue)
                                            .frame(width: 11, height: 11)
                                            .overlay(Circle().stroke(Palette.bg, lineWidth: 2))
                                            .offset(x: 1, y: -1)
                                    }
                                }

                            Text(user.name)
                                .font(.ui(11))
                                .foregroundStyle(Palette.text2)
                                .multilineTextAlignment(.center)
                                .lineLimit(2)
                                .frame(width: 64)
                                .frame(minHeight: 30, alignment: .top)
                        }
                        .frame(width: 64)
                    }
                    .buttonStyle(.plain)
                    .help(updatedMids.contains(user.id) ? "\(user.name) 有新动态" : user.name)
                    .id(index + 1)
                }
            }
            .padding(.vertical, 14)
            .padding(.horizontal, 2)
        }
        .modifier(AvatarScrollMetricsModifier(metrics: $avatarMetrics))
    }

    /// 头像栏左右翻页按钮，点击一次翻动约 4 个头像。
    private func scrollArrow(direction: CGFloat, edge: HorizontalEdge,
                             proxy: ScrollViewProxy) -> some View {
        Button {
            let currentIndex = avatarMetrics.offset > 0
                ? Int((avatarMetrics.offset / avatarItemWidth).rounded())
                : avatarAnchor
            let target = min(max(0, currentIndex + Int(direction) * 4), followings.count)
            avatarAnchor = target
            withAnimation(.easeInOut(duration: 0.22)) {
                proxy.scrollTo(target, anchor: .leading)
            }
        } label: {
            Image(systemName: direction < 0 ? "chevron.left" : "chevron.right")
                .font(.ui(11, weight: .semibold))
                .foregroundStyle(Palette.text2)
                .frame(width: 26, height: 26)
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().stroke(Palette.line, lineWidth: 0.8))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(direction < 0 ? "向左查看已关注的 UP 主" : "查看更多 UP 主的更新")
        .background(alignment: edge == .leading ? .leading : .trailing) {
            LinearGradient(colors: [Palette.bg, Palette.bg.opacity(0)],
                           startPoint: edge == .leading ? .leading : .trailing,
                           endPoint: edge == .leading ? .trailing : .leading)
                .frame(width: 52)
                .allowsHitTesting(false)
        }
    }

    /// 头像宽度 64 加间距 14，用于把横向偏移换算成索引。
    private var avatarItemWidth: CGFloat { 78 }

    private var avatarCanScrollLeft: Bool {
        // 留出少量容差：起点处的 2pt 内边距不应让左箭头常驻。
        if #available(macOS 15.0, *) { return avatarMetrics.offset > 8 }
        return avatarAnchor > 0
    }

    private var avatarCanScrollRight: Bool {
        if #available(macOS 15.0, *) { return avatarMetrics.offset < avatarMetrics.maxOffset - 8 }
        return avatarAnchor < followings.count
    }

    private func authorHeader(_ author: FollowingUser) -> some View {
        HStack(spacing: 8) {
            Button {
                selectedAuthor = nil
                Task { await reload() }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "chevron.left")
                    Text("全部动态")
                }
                .font(.ui(13))
                .foregroundStyle(Palette.text3)
            }
            .buttonStyle(.plain)
            .help("返回全部动态")

            AvatarView(url: ImageURL.thumb(author.face, width: 64, height: 64), size: 22)

            Text(author.name)
                .font(.ui(14, weight: .semibold))
                .foregroundStyle(Palette.text1)
                .lineLimit(1)

            Spacer()
        }
        .padding(.bottom, 10)
    }

    private var tabs: some View {
        HStack(spacing: 26) {
            ForEach(DynamicFilter.allCases) { tab in
                Button {
                    guard tab != filter else { return }
                    filter = tab
                    Task { await reload() }
                } label: {
                    VStack(spacing: 6) {
                        Text(tab.title)
                            .font(.ui(14, weight: tab == filter ? .semibold : .regular))
                            .foregroundStyle(tab == filter ? Palette.text1 : Palette.text3)
                        Rectangle()
                            .fill(tab == filter ? Palette.pink : Color.clear)
                            .frame(width: 22, height: 2)
                    }
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .padding(.bottom, 6)
    }

    // MARK: - 数据

    private func loadSidebar() async { await vm.loadSidebar() }
    private func reload() async { await vm.reload() }
    private func loadMore() async { await vm.loadMore() }
    private func selectAuthor(_ user: FollowingUser) { vm.selectAuthor(user) }
}

// MARK: - 动态卡片

struct DynamicImageItem {
    let url: String
    let width: Int?
    let height: Int?
}

struct DynamicCardView: View {
    let item: DynamicItem
    let onOpenVideo: (String, String) -> Void
    let onOpenSpace: (Int) -> Void
    let onOpenComments: () -> Void
    /// 打开大图：传入整个图片列表与起始下标，由页面级 sheet 展示原图。
    let onOpenImages: ([String], Int) -> Void
    /// 打开转发原动态的详情。
    let onOpenForward: (DynamicItem) -> Void
    /// 打开直播推荐动态对应的直播间。
    let onOpenLive: (LiveRoom) -> Void

    @State private var expanded = false

    private var author: DynamicAuthor? { item.modules?.module_author }
    private var content: DynamicContent? { item.modules?.module_dynamic }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Button {
                if let mid = author?.mid { onOpenSpace(mid) }
            } label: {
                AvatarView(url: ImageURL.thumb(author?.face, width: 96, height: 96), size: 40)
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 9) {
                header

                if let body = dynamicBody(from: content) {
                    descText(body)
                }

                if !images(for: content).isEmpty {
                    DynamicImageGallery(images: images(for: content)) { urls, index in
                        onOpenImages(urls, index)
                    }
                }
                if let archive = content?.major?.archive {
                    archiveCard(archive)
                }
                if let article = content?.major?.article {
                    articleCard(article)
                }
                if let pgc = content?.major?.pgc {
                    pgcCard(pgc)
                }
                if let live = content?.major?.live_rcmd?.playInfo {
                    liveCard(live)
                }
                DynamicVoteSection(content: content)
                if let blocked = content?.major?.blocked {
                    blockedCard(blocked)
                }

                if let orig = item.orig {
                    forwardCard(orig)
                }

                footer
            }
        }
        .padding(.vertical, 18)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text(author?.name ?? "未知用户")
                .font(.ui(13, weight: .medium))
                .foregroundStyle(Palette.text2)
            Text(author?.pub_time ?? Fmt.relativeDate(author?.pub_ts ?? 0))
                .font(.ui(11))
                .foregroundStyle(Palette.text3)
            Spacer()
            Menu {
                if item.orig != nil {
                    Button("查看原动态详情") { onOpenForward(item) }
                }
                Button("查看评论", action: onOpenComments)
                Button("在浏览器打开") {
                    if let url = URL(string: "https://t.bilibili.com/\(item.id_str)") {
                        NSWorkspace.shared.open(url)
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.ui(12))
                    .foregroundStyle(Palette.text3)
                    .frame(width: 22, height: 18)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
    }

    private func descText(_ body: DynamicBody) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            CommentMessageText(message: body.text,
                               emotes: body.emotes,
                               fontSize: 13,
                               paidScale: 2,
                               atUsers: body.atUsers,
                               onOpenUser: onOpenSpace)
                .lineLimit(expanded ? nil : 6)

            if body.text.count > 120 {
                Button(expanded ? "收起" : "展开") { expanded.toggle() }
                    .font(.ui(12))
                    .foregroundStyle(Palette.text3)
                    .buttonStyle(.plain)
            }
        }
    }

    private func images(for content: DynamicContent?) -> [DynamicImageItem] {
        dynamicImages(from: content)
    }

    @ViewBuilder
    private func archiveCard(_ archive: DynamicArchive) -> some View {
        Button {
            if let bvid = archive.bvid {
                onOpenVideo(bvid, archive.title ?? "")
            }
        } label: {
            HStack(spacing: 10) {
                RemoteImage(url: ImageURL.thumb(archive.cover, width: 320, height: 200))
                    .frame(width: 132, height: 82)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 6) {
                    Text(archive.title ?? "")
                        .font(.ui(13, weight: .medium))
                        .foregroundStyle(Palette.text1)
                        .lineLimit(2)
                    if let play = archive.stat?.play {
                        Text("\(play) 播放")
                            .font(.ui(11))
                            .foregroundStyle(Palette.text3)
                    }
                }
                Spacer()
            }
            .padding(8)
            .background(Palette.bgThin)
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .frame(maxWidth: 560, alignment: .leading)
    }

    @ViewBuilder
    private func articleCard(_ article: DynamicArticle) -> some View {
        Button {
            openWeb(article.jump_url)
        } label: {
            HStack(spacing: 10) {
                RemoteImage(url: ImageURL.thumb(article.covers?.first, width: 320, height: 200))
                    .frame(width: 132, height: 82)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 6) {
                    Text(article.title ?? "")
                        .font(.ui(13, weight: .medium))
                        .foregroundStyle(Palette.text1)
                        .lineLimit(2)
                    if let desc = article.desc, !desc.isEmpty {
                        Text(desc)
                            .font(.ui(11))
                            .foregroundStyle(Palette.text3)
                            .lineLimit(2)
                    }
                }
                Spacer()
            }
            .padding(8)
            .background(Palette.bgThin)
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .frame(maxWidth: 560, alignment: .leading)
    }

    @ViewBuilder
    private func pgcCard(_ pgc: DynamicPGC) -> some View {
        Button {
            openWeb(pgc.jump_url)
        } label: {
            HStack(spacing: 10) {
                RemoteImage(url: ImageURL.thumb(pgc.cover, width: 320, height: 200))
                    .frame(width: 132, height: 82)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 6) {
                    Text(pgc.title ?? "")
                        .font(.ui(13, weight: .medium))
                        .foregroundStyle(Palette.text1)
                        .lineLimit(2)
                    Text("番剧")
                        .font(.ui(11))
                        .foregroundStyle(Palette.text3)
                }
                Spacer()
            }
            .padding(8)
            .background(Palette.bgThin)
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .frame(maxWidth: 560, alignment: .leading)
    }

    @ViewBuilder
    private func liveCard(_ info: LiveRcmdPlayInfo) -> some View {
        let isLiving = (info.live_status ?? 0) == 1
        let area = [info.parent_area_name, info.area_name]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")

        Button {
            guard let roomID = info.room_id, roomID > 0 else { return }
            onOpenLive(info.asLiveRoom)
        } label: {
            HStack(spacing: 10) {
                ZStack(alignment: .bottomLeading) {
                    RemoteImage(url: ImageURL.thumb(info.cover, width: 320, height: 200))
                        .frame(width: 132, height: 82)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                    Text(isLiving ? "直播中" : "未开播")
                        .font(.ui(9, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(isLiving ? Palette.pink : Palette.text3)
                        .clipShape(RoundedRectangle(cornerRadius: 3))
                        .offset(x: 4, y: -4)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(info.title ?? "")
                        .font(.ui(13, weight: .medium))
                        .foregroundStyle(Palette.text1)
                        .lineLimit(2)
                    if !area.isEmpty {
                        Text(area)
                            .font(.ui(11))
                            .foregroundStyle(Palette.text3)
                    }
                    Text("\(Fmt.count(info.online ?? 0)) 人气")
                        .font(.ui(11))
                        .foregroundStyle(Palette.text3)
                }
                Spacer()
            }
            .padding(8)
            .background(Palette.bgThin)
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .frame(maxWidth: 560, alignment: .leading)
        .help("进入直播间")
    }

    @ViewBuilder
    private func blockedCard(_ blocked: DynamicBlocked) -> some View {
        Button {
            openWeb(blocked.button?.jump_url)
        } label: {
            HStack(spacing: 10) {
                RemoteImage(url: ImageURL.thumb(blocked.icon?.img_day, width: 120, height: 120))
                    .frame(width: 44, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 5) {
                    Text(blocked.title ?? "充电专属动态")
                        .font(.ui(13, weight: .medium))
                        .foregroundStyle(Palette.text1)
                    if let hint = blocked.hint_message, !hint.isEmpty {
                        Text(hint)
                            .font(.ui(11))
                            .foregroundStyle(Palette.text3)
                            .lineLimit(2)
                    }
                }
                Spacer()
                if let title = blocked.button?.text, !title.isEmpty {
                    Text(title)
                        .font(.ui(11, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Palette.pink)
                        .clipShape(Capsule())
                }
            }
            .padding(8)
            .background(Palette.bgThin)
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .frame(maxWidth: 560, alignment: .leading)
        .help("前往充电解锁")
    }

    @ViewBuilder
    private func forwardCard(_ orig: DynamicOrig) -> some View {
        let origAuthor = orig.modules?.module_author
        let origContent = orig.modules?.module_dynamic

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                AvatarView(url: ImageURL.thumb(origAuthor?.face, width: 64, height: 64), size: 18)
                Text(origAuthor?.name ?? "")
                    .font(.ui(12, weight: .medium))
                    .foregroundStyle(Palette.text2)
                Text(origAuthor?.pub_time ?? "")
                    .font(.ui(10))
                    .foregroundStyle(Palette.text3)
                Spacer()
            }

            if let body = dynamicBody(from: origContent) {
                CommentMessageText(message: body.text,
                                   emotes: body.emotes,
                                   fontSize: 12,
                                   color: Palette.text2,
                                   paidScale: 2,
                                   atUsers: body.atUsers,
                                   onOpenUser: onOpenSpace)
                    .lineLimit(expanded ? nil : 6)
            }

            if !images(for: origContent).isEmpty {
                DynamicImageGallery(images: images(for: origContent)) { urls, index in
                    onOpenImages(urls, index)
                }
            }
            if let archive = origContent?.major?.archive {
                archiveCard(archive)
            }
            if let article = origContent?.major?.article {
                articleCard(article)
            }
            if let pgc = origContent?.major?.pgc {
                pgcCard(pgc)
            }
            DynamicVoteSection(content: origContent)
        }
        .padding(10)
        .frame(maxWidth: 560, alignment: .leading)
        .background(Palette.bgThin)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .onTapGesture {
            onOpenForward(item)
        }
        .help("查看原动态详情")
    }

    private var footer: some View {
        HStack(spacing: 42) {
            HStack(spacing: 5) {
                Image(systemName: "arrowshape.turn.up.right")
                Text(item.modules?.module_stat?.forward?.count.map(Fmt.count) ?? "")
            }
            HStack(spacing: 5) {
                Image(systemName: "bubble.right")
                Text(item.modules?.module_stat?.comment?.count.map(Fmt.count) ?? "")
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: onOpenComments)
            .help("查看评论")
            Spacer()
            HStack(spacing: 5) {
                Image(systemName: "hand.thumbsup")
                Text(item.modules?.module_stat?.like?.count.map(Fmt.count) ?? "")
            }
        }
        .font(.ui(11))
        .foregroundStyle(Palette.text3)
        .padding(.top, 2)
    }

    private func openWeb(_ raw: String?) {
        guard let raw else { return }
        let fixed = ImageURL.fix(raw)
        guard !fixed.isEmpty, let url = URL(string: fixed) else { return }
        NSWorkspace.shared.open(url)
    }
}

// MARK: - 投票动态卡片

/// 统一入口：兼容旧版 `major.vote` 与新版 OPUS 富文本投票节点。
struct DynamicVoteSection: View {
    let content: DynamicContent?

    var body: some View {
        if let vote = content?.major?.vote {
            DynamicVoteCard(vote: vote)
        } else if let voteID = content?.major?.opus?.summary?.voteID ?? content?.desc?.voteID {
            DynamicVoteLoaderCard(voteID: voteID)
        }
    }
}

/// 新版投票节点只带 vote_id，进入视图后再请求 `/x/vote/vote_info` 获取选项与票数。
struct DynamicVoteLoaderCard: View {
    let voteID: Int
    @State private var vote: DynamicVote?
    @State private var isLoading = true

    var body: some View {
        Group {
            if let vote {
                DynamicVoteCard(vote: vote)
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "checklist")
                        .font(.ui(11, weight: .semibold))
                        .foregroundStyle(Palette.pink)
                    Text("投票")
                        .font(.ui(11, weight: .medium))
                        .foregroundStyle(Palette.pink)
                    Spacer()
                    if isLoading {
                        ProgressView().controlSize(.mini)
                    } else {
                        Text("投票加载失败")
                            .font(.ui(10))
                            .foregroundStyle(Palette.text3)
                    }
                }
                .padding(10)
                .frame(maxWidth: 560, alignment: .leading)
                .background(Palette.bgThin)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
        }
        .task(id: voteID) {
            isLoading = true
            vote = try? await BiliAPI.voteInfo(voteID: voteID)
            isLoading = false
        }
    }
}

struct DynamicVoteCard: View {
    let vote: DynamicVote

    private var totalCount: Int {
        if let join = vote.join_num, join > 0 { return join }
        return (vote.options ?? []).reduce(0) { $0 + ($1.cnt ?? 0) }
    }

    private var isEnded: Bool {
        if let end = vote.end_time, end > 0, end < Int(Date().timeIntervalSince1970) { return true }
        return vote.status == 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Image(systemName: "checklist")
                    .font(.ui(11, weight: .semibold))
                    .foregroundStyle(Palette.pink)
                Text("投票")
                    .font(.ui(11, weight: .medium))
                    .foregroundStyle(Palette.pink)
                Spacer()
                Text(isEnded ? "已结束" : "进行中")
                    .font(.ui(10, weight: .medium))
                    .foregroundStyle(isEnded ? Palette.text3 : Palette.pink)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background((isEnded ? Palette.text3 : Palette.pink).opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 4))
            }

            if let title = vote.title, !title.isEmpty {
                Text(title)
                    .font(.ui(13, weight: .semibold))
                    .foregroundStyle(Palette.text1)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let desc = vote.desc, !desc.isEmpty, desc != vote.title {
                Text(desc)
                    .font(.ui(11))
                    .foregroundStyle(Palette.text3)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let options = vote.options, !options.isEmpty {
                VStack(spacing: 6) {
                    ForEach(options) { option in
                        optionRow(option)
                    }
                }
            }

            HStack(spacing: 6) {
                Text("\(Fmt.count(totalCount)) 人参与")
                if let choice = vote.choice_cnt, choice > 0 {
                    Text("· 最多选 \(choice) 项")
                }
                Spacer()
                if let end = vote.end_time, end > 0 {
                    Text(isEnded ? "投票已截止" : "截止 \(Self.deadlineText(end))")
                }
            }
            .font(.ui(10))
            .foregroundStyle(Palette.text3)
        }
        .padding(10)
        .frame(maxWidth: 560, alignment: .leading)
        .background(Palette.bgThin)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .stroke(Palette.line, lineWidth: 1)
        }
    }

    private func optionRow(_ option: DynamicVoteOption) -> some View {
        let count = option.cnt ?? 0
        let share = option.share ?? (totalCount > 0 ? Double(count) / Double(totalCount) : 0)
        let fraction = min(max(share <= 1 ? share : share / 100, 0), 1)
        let percent = Int((fraction * 100).rounded())
        let chosen = vote.my_choice?.contains(option.id) ?? false
        return ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 6)
                .fill(Palette.bg)
            GeometryReader { geo in
                RoundedRectangle(cornerRadius: 6)
                    .fill(Palette.pink.opacity(0.16))
                    .frame(width: geo.size.width * CGFloat(fraction))
            }
            HStack(spacing: 8) {
                if chosen {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.ui(11))
                        .foregroundStyle(Palette.pink)
                }
                Text(option.desc ?? "选项 \(option.id + 1)")
                    .font(.ui(12))
                    .foregroundStyle(Palette.text1)
                    .lineLimit(2)
                Spacer(minLength: 6)
                Text("\(count) 票 · \(percent)%")
                    .font(.ui(10))
                    .foregroundStyle(Palette.text3)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
        }
        .frame(minHeight: 34)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private static func deadlineText(_ timestamp: Int) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(timestamp))
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = Calendar.current.isDateInToday(date) ? "HH:mm" : "MM-dd HH:mm"
        return formatter.string(from: date)
    }
}

// MARK: - 动态配图

/// 动态配图：单图等比缩小到 320 以内，多图 112pt 网格，点击查看原图。
struct DynamicImageGallery: View {
    let images: [DynamicImageItem]
    let onOpen: ([String], Int) -> Void

    var body: some View {
        let urls = images.map(\.url)
        if images.count == 1, let image = images.first {
            // 单图整体等比缩放到 320×320 以内，避免长图被放大裁切。
            let size = singleImageSize(image)
            RemoteImage(url: ImageURL.thumb(image.url, width: 720, height: 720),
                        contentMode: .fit)
                .frame(width: size.width, height: size.height)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
                .onTapGesture { onOpen(urls, 0) }
                .contextMenu {
                    Button("存储图片…") {
                        Task { _ = await ImageSaver.save(urlString: image.url,
                                                         suggestedName: ImageSaver.fileName(for: image.url)) }
                    }
                }
                .help("查看原图")
        } else {
            let columns = Array(repeating: GridItem(.fixed(112), spacing: 6),
                                count: min(3, max(1, images.count)))
            LazyVGrid(columns: columns, alignment: .leading, spacing: 6) {
                ForEach(Array(images.prefix(9).enumerated()), id: \.offset) { index, image in
                    RemoteImage(url: ImageURL.thumb(image.url, width: 320, height: 320))
                        .frame(width: 112, height: 112)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                        .onTapGesture { onOpen(urls, index) }
                        .contextMenu {
                            Button("存储图片…") {
                                Task { _ = await ImageSaver.save(urlString: image.url,
                                                                 suggestedName: ImageSaver.fileName(for: image.url)) }
                            }
                        }
                        .help("查看原图")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func singleImageSize(_ image: DynamicImageItem) -> CGSize {
        let maxSide: CGFloat = 320
        guard let width = image.width, let height = image.height,
              width > 0, height > 0 else {
            return CGSize(width: maxSide, height: maxSide * 10 / 16)
        }
        let ratio = CGFloat(width) / CGFloat(height)
        if ratio >= 1 {
            return CGSize(width: maxSide, height: maxSide / ratio)
        } else {
            return CGSize(width: maxSide * ratio, height: maxSide)
        }
    }
}

/// 动态正文：文本 + 表情 + @用户，统一从富文本节点里取，保证收藏集表情能显示。
struct DynamicBody {
    let text: String
    let emotes: [String: ReplyEmote]
    let atUsers: [String: Int]
}

private func dynamicBody(from content: DynamicContent?) -> DynamicBody? {
    if let desc = content?.desc, let text = desc.text, !text.isEmpty {
        return DynamicBody(text: text, emotes: desc.emoteMap, atUsers: desc.atUsers)
    }
    if let summary = content?.major?.opus?.summary {
        // 投票动态的富文本里带有投票节点，标题由下方投票卡片展示；
        // 去掉投票节点与“我发起了一个投票”前缀，避免标题重复显示两遍。
        if summary.voteID != nil {
            let others = (summary.rich_text_nodes ?? []).filter { node in
                guard node.type != "RICH_TEXT_NODE_TYPE_VOTE" else { return false }
                let trimmed = (node.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                return !trimmed.isEmpty && trimmed != "我发起了一个投票"
            }
            let text = others.compactMap(\.text).joined()
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return DynamicBody(text: text, emotes: summary.emoteMap, atUsers: summary.atUsers)
        }
        if let text = summary.text, !text.isEmpty {
            return DynamicBody(text: text, emotes: summary.emoteMap, atUsers: summary.atUsers)
        }
    }
    return nil
}

private func dynamicImages(from content: DynamicContent?) -> [DynamicImageItem] {
    if let pics = content?.major?.opus?.pics, !pics.isEmpty {
        return pics.compactMap { pic in
            guard let url = pic.url, !url.isEmpty else { return nil }
            return DynamicImageItem(url: url, width: pic.width, height: pic.height)
        }
    }
    if let items = content?.major?.draw?.items, !items.isEmpty {
        return items.compactMap { item in
            guard let src = item.src, !src.isEmpty else { return nil }
            return DynamicImageItem(url: src, width: item.width, height: item.height)
        }
    }
    return []
}

// MARK: - 动态详情

struct DynamicDetailTarget: Identifiable {
    let id = UUID()
    let author: DynamicAuthor?
    let content: DynamicContent?
    let commentType: Int
    let commentID: String
    let refererID: String

    init(item: DynamicItem) {
        author = item.orig?.modules?.module_author
        content = item.orig?.modules?.module_dynamic
        // 转发的评论挂在转发动态本身（type=17，oid 为长 id）；
        // 原动态的 basic 常见为 0/空，直接拿来请求会得到「请求错误」。
        let type = item.basic?.comment_type ?? 0
        let oid = item.basic?.comment_id_str ?? ""
        if type > 0, !oid.isEmpty {
            commentType = type
            commentID = oid
        } else if let orig = item.orig,
                  let origType = orig.basic?.comment_type, origType > 0,
                  let origID = orig.basic?.comment_id_str, !origID.isEmpty {
            commentType = origType
            commentID = origID
        } else {
            commentType = 17
            commentID = item.id_str
        }
        refererID = item.id_str
    }
}

/// 转发详情：原动态完整正文 + 配图 + 该转发动态的评论。
struct DynamicDetailSheet: View {
    let target: DynamicDetailTarget

    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var viewer: ImageViewerPayload?
    @State private var total = 0

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("动态详情")
                    .font(.ui(15, weight: .semibold))
                    .foregroundStyle(Palette.text1)
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.ui(12, weight: .medium))
                        .foregroundStyle(Palette.text3)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)

            Rectangle()
                .fill(Palette.line)
                .frame(height: 1)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    authorRow

                    if let body = dynamicBody(from: target.content) {
                        CommentMessageText(message: body.text,
                                           emotes: body.emotes,
                                           fontSize: 14,
                                           paidScale: 2,
                                           atUsers: body.atUsers,
                                           onOpenUser: openUser)
                    }

                    let images = dynamicImages(from: target.content)
                    if !images.isEmpty {
                        DynamicImageGallery(images: images) { urls, index in
                            viewer = ImageViewerPayload(images: urls, index: index)
                        }
                    }

                    DynamicVoteSection(content: target.content)

                    Rectangle()
                        .fill(Palette.line)
                        .frame(height: 1)

                    HStack(spacing: 6) {
                        Text("评论")
                            .font(.ui(14, weight: .semibold))
                            .foregroundStyle(Palette.text1)
                        if total > 0 {
                            Text(Fmt.count(total))
                                .font(.ui(12))
                                .foregroundStyle(Palette.text3)
                        }
                    }

                    DynamicCommentList(commentType: target.commentType,
                                       commentID: target.commentID,
                                       refererID: target.refererID,
                                       note: nil,
                                       total: $total,
                                       embedded: true)
                }
                .padding(20)
            }
        }
        .frame(width: 620, height: 760)
        .background(Palette.bg)
        .sheet(item: $viewer) { payload in
            ImageViewerSheet(payload: payload)
        }
    }

    private func openUser(_ mid: Int) {
        dismiss()
        app.navigate(.space(mid))
    }

    private var authorRow: some View {
        HStack(spacing: 10) {
            AvatarView(url: ImageURL.thumb(target.author?.face, width: 96, height: 96), size: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text(target.author?.name ?? "未知用户")
                    .font(.ui(13, weight: .medium))
                    .foregroundStyle(Palette.text2)
                Text(target.author?.pub_time ?? Fmt.relativeDate(target.author?.pub_ts ?? 0))
                    .font(.ui(11))
                    .foregroundStyle(Palette.text3)
            }
            Spacer(minLength: 0)
        }
    }
}

// MARK: - 动态评论

struct DynamicCommentsSheet: View {
    let dynamic: DynamicItem

    @Environment(\.dismiss) private var dismiss
    @State private var total = 0

    /// 评论接口的 type/oid 来自 feed 的 `basic`，不能直接用动态 id。
    private var commentType: Int { dynamic.basic?.comment_type ?? 17 }
    private var commentID: String { dynamic.basic?.comment_id_str ?? dynamic.id_str }
    private var author: String { dynamic.modules?.module_author?.name ?? "" }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("评论")
                    .font(.ui(15, weight: .semibold))
                    .foregroundStyle(Palette.text1)
                if total > 0 {
                    Text(Fmt.count(total))
                        .font(.ui(12))
                        .foregroundStyle(Palette.text3)
                }
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.ui(12, weight: .medium))
                        .foregroundStyle(Palette.text3)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)

            Rectangle()
                .fill(Palette.line)
                .frame(height: 1)

            DynamicCommentList(commentType: commentType,
                               commentID: commentID,
                               refererID: dynamic.id_str,
                               note: author.isEmpty ? nil : "来自 \(author) 的动态",
                               total: $total,
                               embedded: false)
        }
        .frame(width: 560, height: 640)
        .background(Palette.bg)
    }
}

/// 评论列表：既可用于独立弹窗，也可嵌在动态详情页里。
struct DynamicCommentList: View {
    let commentType: Int
    let commentID: String
    let refererID: String
    let note: String?
    @Binding var total: Int
    /// true 表示不自带滚动容器，由外层 ScrollView 滚动。
    let embedded: Bool

    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    /// 数据加载在 ViewModel 里，视图只做渲染与转发。
    @StateObject private var vm: DynamicCommentListViewModel
    @State private var viewer: ImageViewerPayload?

    init(commentType: Int, commentID: String, refererID: String,
         note: String?, total: Binding<Int>, embedded: Bool) {
        self.commentType = commentType
        self.commentID = commentID
        self.refererID = refererID
        self.note = note
        self._total = total
        self.embedded = embedded
        _vm = StateObject(wrappedValue: DynamicCommentListViewModel(commentType: commentType,
                                                                    commentID: commentID,
                                                                    refererID: refererID))
    }

    private var replies: [Reply] { vm.replies }
    private var hasMore: Bool { vm.hasMore }
    private var isLoading: Bool { vm.isLoading }
    private var isLoadingMore: Bool { vm.isLoadingMore }
    private var errorMessage: String? { vm.errorMessage }

    var body: some View {
        Group {
            if embedded {
                content
            } else {
                ScrollView { content }
            }
        }
        .sheet(item: $viewer) { payload in
            ImageViewerSheet(payload: payload)
        }
        .task { await reload() }
    }

    /// 首次加载 / 重试：成功后把评论总数同步给外层。
    private func reload() async {
        if let count = await vm.load(reset: true) {
            total = count
        }
    }

    @ViewBuilder
    private var content: some View {
        if isLoading && replies.isEmpty {
            VStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在加载评论…")
                    .font(.ui(12))
                    .foregroundStyle(Palette.text3)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 40)
        } else if let errorMessage, replies.isEmpty {
            VStack(spacing: 10) {
                Text(errorMessage)
                    .font(.ui(12))
                    .foregroundStyle(Palette.text3)
                Button("重试") { Task { await reload() } }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 40)
        } else if replies.isEmpty {
            Text("暂无评论")
                .font(.ui(12))
                .foregroundStyle(Palette.text3)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 40)
        } else {
            LazyVStack(alignment: .leading, spacing: 18) {
                if let note {
                    Text(note)
                        .font(.ui(11))
                        .foregroundStyle(Palette.text3)
                }
                ForEach(replies) { reply in
                    replyRow(reply)
                }
                if isLoadingMore {
                    ProgressView().controlSize(.mini)
                        .frame(maxWidth: .infinity)
                } else if hasMore {
                    Color.clear
                        .frame(height: 2)
                        .onAppear { Task { await vm.load(reset: false) } }
                } else {
                    Text("没有更多评论了")
                        .font(.ui(11))
                        .foregroundStyle(Palette.text3)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(embedded ? 0 : 20)
        }
    }

    private func replyRow(_ reply: Reply, isChild: Bool = false) -> AnyView {
        AnyView(HStack(alignment: .top, spacing: 10) {
            AvatarView(url: ImageURL.thumb(reply.member?.avatar, width: 64, height: 64),
                       size: isChild ? 24 : 32)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(reply.member?.uname ?? "匿名用户")
                        .font(.ui(12, weight: .medium))
                        .foregroundStyle(Palette.text2)
                    Text(Fmt.relativeDate(reply.ctime ?? 0))
                        .font(.ui(11))
                        .foregroundStyle(Palette.text3)
                    if let location = reply.location {
                        Text(location)
                            .font(.ui(11))
                            .foregroundStyle(Palette.text3)
                    }
                }
                if let content = reply.content {
                    CommentMessageText(message: content.message ?? "",
                                       emotes: content.emote ?? [:],
                                       paidScale: 2,
                                       atUsers: content.atUsers,
                                       onOpenUser: { mid in
                                           dismiss()
                                           app.navigate(.space(mid))
                                       })

                    if let pictures = content.pictures, !pictures.isEmpty {
                        let urls = pictures.compactMap { ImageURL.fix($0.img_src) }
                        LazyVGrid(columns: Array(repeating: GridItem(.fixed(92), spacing: 6),
                                                 count: min(3, max(1, urls.count))),
                                  alignment: .leading,
                                  spacing: 6) {
                            ForEach(Array(urls.enumerated()), id: \.offset) { index, url in
                                RemoteImage(url: ImageURL.thumb(url, width: 240, height: 240))
                                    .frame(width: 92, height: 92)
                                    .clipShape(RoundedRectangle(cornerRadius: 5))
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        viewer = ImageViewerPayload(images: urls, index: index)
                                    }
                                    .contextMenu {
                                        Button("存储图片…") {
                                            Task { _ = await ImageSaver.save(urlString: url,
                                                                             suggestedName: ImageSaver.fileName(for: url)) }
                                        }
                                    }
                                    .help("查看原图")
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                HStack(spacing: 12) {
                    if let like = reply.like, like > 0 {
                        HStack(spacing: 4) {
                            Image(systemName: "hand.thumbsup")
                            Text(Fmt.count(like))
                        }
                        .font(.ui(10))
                        .foregroundStyle(Palette.text3)
                    }
                    if !isChild, let count = reply.rcount, count > 0, let rootID = reply.rpid {
                        Button {
                            Task { await vm.toggleThread(root: rootID) }
                        } label: {
                            HStack(spacing: 3) {
                                Text("\(count) 条回复")
                                Image(systemName: vm.expandedThreads.contains(rootID)
                                      ? "chevron.up" : "chevron.down")
                            }
                            .font(.ui(10))
                            .foregroundStyle(Palette.text3)
                        }
                        .buttonStyle(.plain)
                    }
                }
                if !isChild, let rootID = reply.rpid, vm.expandedThreads.contains(rootID) {
                    threadReplies(rootID)
                }
            }
            Spacer(minLength: 0)
        })
    }

    /// 展开后的回复列表。
    @ViewBuilder
    private func threadReplies(_ root: Int) -> some View {
        let list = vm.replyThreads[root] ?? []
        VStack(alignment: .leading, spacing: 12) {
            if vm.loadingThreads.contains(root) && list.isEmpty {
                ProgressView().controlSize(.mini)
            }
            ForEach(list) { child in
                replyRow(child, isChild: true)
            }
            if vm.hasMoreReplies(root) {
                if vm.loadingThreads.contains(root) {
                    ProgressView().controlSize(.mini)
                } else {
                    Button {
                        Task { await vm.loadMoreReplies(root: root) }
                    } label: {
                        Text("加载更多回复")
                            .font(.ui(10))
                            .foregroundStyle(Palette.text3)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.leading, 4)
        .padding(.top, 2)
    }
}

// MARK: - 评论正文（支持 [表情] 与配图）

struct CommentMessageText: View {
    let message: String
    let emotes: [String: ReplyEmote]
    var fontSize: CGFloat = 13
    var color: Color = Palette.text1
    /// 付费表情的放大倍数：普通列表 1 倍，动态/动态评论 2 倍，消息详情 4 倍。
    var paidScale: CGFloat = 1
    /// 正文里 @ 到的用户：带 @ 的用户名 → mid。
    var atUsers: [String: Int] = [:]
    /// 点击 @用户 的回调（有 mid 时）。
    var onOpenUser: ((Int) -> Void)?
    /// 只有名字没有 mid 时的兜底（如私信正文）。
    var onOpenUserName: ((String) -> Void)?
    /// 右键另存表情：参数为表情占位符与图片地址。
    var onSaveEmote: ((String, String) -> Void)?

    @State private var images: [String: NSImage] = [:]
    /// 原始尺寸表情，用于复制时不损失清晰度。
    @State private var rawImages: [String: NSImage] = [:]
    @State private var emoteURLs: [String: String] = [:]

    private static let atDelimiters = Set<Character>(
        " \t\n\r@[]，。！？、；：,.!?;:）)】」》…"
    )

    var body: some View {
        text
            .font(.ui(fontSize))
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .environment(\.openURL, OpenURLAction { url in
                guard url.scheme == "bili" else { return .systemAction }
                if url.host == "space", let mid = Int(url.lastPathComponent) {
                    onOpenUser?(mid)
                    return .handled
                }
                if url.host == "user",
                   let name = url.pathComponents.last?.removingPercentEncoding,
                   !name.isEmpty {
                    onOpenUserName?(name)
                    return .handled
                }
                return .handled
            })
            .task(id: message) { await loadEmotes() }
            // 文本开启选择后系统会接管右键菜单，这里用透明 NSView 覆盖层接管右键，
            // 保证表情的「复制 / 存储」入口始终可用（左键仍然透传给文本）。
            .overlay {
                RightClickMenuOverlay { menuEntries }
            }
    }

    /// 右键菜单项：复制文字 + 每个表情的复制/另存。
    private var menuEntries: [EmoteMenuEntry] {
        var items = [EmoteMenuEntry(title: "复制文字") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(message, forType: .string)
        }]
        for token in emoteURLs.keys.sorted() {
            items.append(EmoteMenuEntry(title: "复制表情 \(token)") { copyEmote(token) })
            items.append(EmoteMenuEntry(title: "存储表情 \(token)…") { saveEmote(token) })
        }
        return items
    }

    /// 把 [表情名] 替换成等比缩放的图片，@用户 渲染成可点击的蓝色文本，其余原样拼接。
    private var text: Text {
        guard !images.isEmpty || hasAtMentions else {
            return Text(message).foregroundColor(color)
        }

        var result = Text(verbatim: "")
        var buffer = ""
        var index = message.startIndex

        func flush() {
            guard !buffer.isEmpty else { return }
            var attr = AttributedString(buffer)
            attr.foregroundColor = color
            result = result + Text(attr)
            buffer = ""
        }

        while index < message.endIndex {
            if message[index] == "[",
               let close = message[index...].firstIndex(of: "]") {
                let token = String(message[index...close])
                if let image = images[token] {
                    flush()
                    result = result + Text(Image(nsImage: image)).baselineOffset(-2)
                    index = message.index(after: close)
                    continue
                }
            }

            if message[index] == "@", let hit = atMatch(at: index) {
                flush()
                result = result + Text(atText(hit.text, mid: hit.mid))
                index = hit.end
                continue
            }

            buffer.append(message[index])
            index = message.index(after: index)
        }
        flush()
        return result
    }

    /// 是否存在需要处理的 @用户。
    private var hasAtMentions: Bool {
        !atUsers.isEmpty || onOpenUserName != nil
    }

    /// 带 @ 的用户名，按长度倒序，避免短名字抢先匹配长名字的前缀。
    private var sortedAtKeys: [String] {
        atUsers.keys.sorted { $0.count > $1.count }
    }

    private func atMatch(at index: String.Index) -> (text: String, mid: Int?, end: String.Index)? {
        let remainder = message[index...]
        if onOpenUser != nil {
            for key in sortedAtKeys where remainder.hasPrefix(key) {
                let end = message.index(index, offsetBy: key.count)
                return (key, atUsers[key], end)
            }
        }

        // 接口没给出 mid 时，按 @名字 切出昵称交给上层去搜索。
        guard onOpenUserName != nil else { return nil }
        var end = message.index(after: index)
        while end < message.endIndex, !Self.atDelimiters.contains(message[end]) {
            end = message.index(after: end)
        }
        let name = String(message[message.index(after: index)..<end])
        guard !name.isEmpty else { return nil }
        return ("@" + name, nil, end)
    }

    private func atText(_ text: String, mid: Int?) -> AttributedString {
        var attr = AttributedString(text)
        attr.foregroundColor = Palette.blue
        if let mid {
            attr.link = URL(string: "bili://space/\(mid)")
        } else {
            var components = URLComponents()
            components.scheme = "bili"
            components.host = "user"
            components.path = "/" + String(text.dropFirst())
            attr.link = components.url
        }
        return attr
    }

    /// 文本里出现的表情占位符（如 [doge]）。
    private var tokens: [String] {
        guard message.contains("[") else { return [] }
        var found: [String] = []
        var index = message.startIndex
        while index < message.endIndex {
            if message[index] == "[",
               let close = message[index...].firstIndex(of: "]") {
                found.append(String(message[index...close]))
                index = message.index(after: close)
            } else {
                index = message.index(after: index)
            }
        }
        return found
    }

    private func loadEmotes() async {
        let found = Array(Set(tokens))
        guard !found.isEmpty else {
            images = [:]
            rawImages = [:]
            emoteURLs = [:]
            return
        }
        var loaded: [String: NSImage] = [:]
        var originals: [String: NSImage] = [:]
        var urls: [String: String] = [:]
        for token in found {
            // 评论接口自带表情字典，私信等场景回退到全局表情面板。
            let apiEmote = emotes[token]
            let info = await EmoteStore.shared.info(for: token)
            let raw = apiEmote?.url ?? info?.url
            let url = ImageURL.fix(raw)
            guard !url.isEmpty, let image = await ImageLoader.shared.load(url) else { continue }
            // 付费表情按上下文放大：动态/动态评论 2 倍，消息详情 4 倍，其余保持普通尺寸。
            let isPaid = apiEmote?.isPaid == true || (info?.isPaid ?? false)
            let side: CGFloat = isPaid ? 18 * max(paidScale, 1) : 18
            originals[token] = image
            loaded[token] = Self.scaled(image, height: side)
            urls[token] = url
        }
        images = loaded
        rawImages = originals
        emoteURLs = urls
    }

    /// 复制表情图片到剪贴板（使用原始尺寸）。
    private func copyEmote(_ token: String) {
        guard let image = rawImages[token] else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([image])
    }

    /// 另存表情：外部传了回调就走回调，否则弹系统保存面板。
    private func saveEmote(_ token: String) {
        guard let url = emoteURLs[token] else { return }
        if let onSaveEmote {
            onSaveEmote(token, url)
            return
        }
        Task {
            _ = await ImageSaver.save(urlString: url,
                                      suggestedName: ImageSaver.emoteFileName(token))
        }
    }

    /// 按高度缩放并保持原始宽高比：收藏集表情常为横图，压成正方形会变形。
    private static func scaled(_ image: NSImage, height: CGFloat) -> NSImage {
        let source = image.size
        guard source.width > 1, source.height > 1 else {
            let size = NSSize(width: height, height: height)
            let resized = NSImage(size: size)
            resized.lockFocus()
            image.draw(in: NSRect(origin: .zero, size: size))
            resized.unlockFocus()
            return resized
        }
        let ratio = source.width / source.height
        // 限制最大宽度，避免超宽表情撑破排版。
        let width = max(height, min(height * ratio, height * 3))
        let size = NSSize(width: width.rounded(), height: height)
        let resized = NSImage(size: size)
        resized.lockFocus()
        image.draw(in: NSRect(origin: .zero, size: size))
        resized.unlockFocus()
        return resized
    }
}

// MARK: - 右键菜单覆盖层

/// 单个右键菜单项。
struct EmoteMenuEntry {
    let title: String
    let action: () -> Void
}

/// 透明覆盖层：只接管右键（或 Control+左键），其余鼠标事件全部透传给文本，
/// 这样即使文本开启了选择，也能稳定弹出表情复制/另存菜单。
private struct RightClickMenuOverlay: NSViewRepresentable {
    let entries: () -> [EmoteMenuEntry]

    func makeNSView(context: Context) -> RightClickMenuHostView {
        let view = RightClickMenuHostView()
        view.entries = entries
        return view
    }

    func updateNSView(_ nsView: RightClickMenuHostView, context: Context) {
        nsView.entries = entries
    }
}

final class RightClickMenuHostView: NSView {
    var entries: (() -> [EmoteMenuEntry])?
    private var actions: [() -> Void] = []

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let event = NSApp.currentEvent else { return nil }
        if event.type == .rightMouseDown || event.type == .rightMouseUp {
            return self
        }
        if event.type == .leftMouseDown, event.modifierFlags.contains(.control) {
            return self
        }
        return nil
    }

    override func rightMouseDown(with event: NSEvent) {
        presentMenu(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        guard event.modifierFlags.contains(.control) else {
            super.mouseDown(with: event)
            return
        }
        presentMenu(with: event)
    }

    private func presentMenu(with event: NSEvent) {
        guard let items = entries?(), !items.isEmpty else { return }
        actions = items.map(\.action)
        let menu = NSMenu()
        for (index, entry) in items.enumerated() {
            let item = NSMenuItem(title: entry.title,
                                  action: #selector(performItem(_:)),
                                  keyEquivalent: "")
            item.target = self
            item.tag = index
            menu.addItem(item)
        }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    @objc private func performItem(_ sender: NSMenuItem) {
        guard sender.tag >= 0, sender.tag < actions.count else { return }
        actions[sender.tag]()
    }
}

struct ImageViewerPayload: Identifiable {
    let id = UUID()
    let images: [String]
    let index: Int
}

struct ImageViewerSheet: View {
    let images: [String]
    @State private var index: Int
    @State private var image: NSImage?
    /// 滚轮缩放倍数与拖动偏移（仅在放大后可拖动）。
    @State private var zoom: CGFloat = 1
    @State private var pan: CGSize = .zero
    @Environment(\.dismiss) private var dismiss

    init(payload: ImageViewerPayload) {
        images = payload.images
        _index = State(initialValue: min(max(payload.index, 0),
                                        max(0, payload.images.count - 1)))
    }

    var body: some View {
        ZStack {
            Color.black

            GeometryReader { proxy in
                ZStack {
                    if let image {
                        Image(nsImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .scaleEffect(zoom)
                            .offset(pan)
                            .padding(16)
                    } else {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay {
                    ImageViewerInteractionCatcher(
                        onScroll: { delta, point in
                            applyZoom(delta: delta, at: point, size: proxy.size)
                        },
                        onDrag: { translation in
                            guard zoom > 1 else { return }
                            pan.width += translation.width
                            pan.height += translation.height
                        },
                        onReset: resetZoom,
                        onPrevious: showPrevious,
                        onNext: showNext,
                        onClose: { dismiss() },
                        onSave: saveCurrent)
                }
            }

            VStack {
                HStack {
                    Text(images.isEmpty ? "" : "\(index + 1) / \(images.count)")
                        .font(.ui(12))
                        .foregroundStyle(.white.opacity(0.85))
                    Spacer()
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.ui(12, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 28, height: 28)
                            .background(Color.white.opacity(0.14))
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                }
                .padding(14)

                Spacer()

                if images.count > 1 {
                    HStack(spacing: 18) {
                        Button {
                            index = max(0, index - 1)
                        } label: {
                            chevron("chevron.left")
                        }
                        .buttonStyle(.plain)
                        .disabled(index == 0)
                        .keyboardShortcut(.leftArrow, modifiers: [])

                        Button {
                            index = min(images.count - 1, index + 1)
                        } label: {
                            chevron("chevron.right")
                        }
                        .buttonStyle(.plain)
                        .disabled(index >= images.count - 1)
                        .keyboardShortcut(.rightArrow, modifiers: [])
                    }
                    .padding(.bottom, 18)
                }
            }
        }
        .frame(width: 960, height: 720)
        .background(Color.black)
        .task(id: index) {
            image = nil
            resetZoom()
            guard images.indices.contains(index) else { return }
            image = await ImageLoader.shared.load(ImageURL.fix(images[index]))
        }
    }

    private func resetZoom() {
        zoom = 1
        pan = .zero
    }

    private func showPrevious() {
        guard index > 0 else { return }
        index -= 1
    }

    private func showNext() {
        guard index < images.count - 1 else { return }
        index += 1
    }

    /// 以鼠标位置为中心缩放：保持指针下的画面内容不动。
    private func applyZoom(delta: CGFloat, at point: CGPoint, size: CGSize) {
        let old = zoom
        let next = min(max(old * (1 + delta), 1), 8)
        guard abs(next - old) > 0.0001 else { return }
        guard next > 1.0001 else {
            resetZoom()
            return
        }
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let cursor = CGSize(width: point.x - center.x, height: point.y - center.y)
        let ratio = (next - old) / old
        pan.width -= (cursor.width - pan.width) * ratio
        pan.height -= (cursor.height - pan.height) * ratio
        zoom = next
    }

    private func saveCurrent() {
        guard images.indices.contains(index) else { return }
        let url = images[index]
        Task {
            _ = await ImageSaver.save(urlString: url,
                                      suggestedName: ImageSaver.fileName(for: url))
        }
    }

    private func chevron(_ name: String) -> some View {
        Image(systemName: name)
            .font(.ui(15, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 34, height: 34)
            .background(Color.white.opacity(0.14))
            .clipShape(Circle())
    }
}

/// 图片查看器的手势层：滚轮缩放、按住拖动、方向键切换、ESC 关闭，右键提供存储。
private struct ImageViewerInteractionCatcher: NSViewRepresentable {
    var onScroll: (CGFloat, CGPoint) -> Void
    var onDrag: (CGSize) -> Void
    var onReset: () -> Void
    var onPrevious: () -> Void
    var onNext: () -> Void
    var onClose: () -> Void
    var onSave: () -> Void

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        apply(to: view)
        return view
    }

    func updateNSView(_ nsView: CatcherView, context: Context) {
        apply(to: nsView)
    }

    private func apply(to view: CatcherView) {
        view.onScroll = onScroll
        view.onDrag = onDrag
        view.onReset = onReset
        view.onPrevious = onPrevious
        view.onNext = onNext
        view.onClose = onClose
        view.onSave = onSave
    }

    final class CatcherView: NSView {
        var onScroll: ((CGFloat, CGPoint) -> Void)?
        var onDrag: ((CGSize) -> Void)?
        var onReset: (() -> Void)?
        var onPrevious: (() -> Void)?
        var onNext: (() -> Void)?
        var onClose: (() -> Void)?
        var onSave: (() -> Void)?

        private var lastPoint: CGPoint?

        /// 与 SwiftUI 一致使用左上角为原点。
        override var isFlipped: Bool { true }
        override var acceptsFirstResponder: Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window else { return }
                window.makeFirstResponder(self)
            }
        }

        override func scrollWheel(with event: NSEvent) {
            // 触控板给的是精确增量，鼠标滚轮每格只有 ±1，需要不同系数。
            let delta = event.hasPreciseScrollingDeltas
                ? event.scrollingDeltaY * 0.01
                : event.scrollingDeltaY * 0.08
            onScroll?(delta, convert(event.locationInWindow, from: nil))
        }

        override func mouseDown(with event: NSEvent) {
            window?.makeFirstResponder(self)
            lastPoint = convert(event.locationInWindow, from: nil)
            if event.clickCount == 2 { onReset?() }
        }

        override func mouseDragged(with event: NSEvent) {
            guard let last = lastPoint else { return }
            let point = convert(event.locationInWindow, from: nil)
            onDrag?(CGSize(width: point.x - last.x, height: point.y - last.y))
            lastPoint = point
        }

        override func mouseUp(with event: NSEvent) {
            lastPoint = nil
        }

        override func keyDown(with event: NSEvent) {
            switch event.keyCode {
            case 123:
                onPrevious?()
            case 124:
                onNext?()
            case 53:
                onClose?()
            default:
                super.keyDown(with: event)
            }
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            let menu = NSMenu()
            let item = NSMenuItem(title: "存储图片…", action: #selector(saveImage), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
            return menu
        }

        @objc private func saveImage() {
            onSave?()
        }
    }
}

// MARK: - 关注头像横滑

/// 头像栏横向滚动的偏移量，用于决定左右按钮是否显示。
struct AvatarScrollMetrics: Equatable {
    var offset: CGFloat = 0
    var maxOffset: CGFloat = 0
}

/// 读取头像栏的横向滚动几何信息，用来判断还能否继续左右翻页。
struct AvatarScrollMetricsModifier: ViewModifier {
    @Binding var metrics: AvatarScrollMetrics

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.onScrollGeometryChange(for: AvatarScrollMetrics.self) { geometry in
                AvatarScrollMetrics(
                    offset: geometry.contentOffset.x,
                    maxOffset: max(0, geometry.contentSize.width - geometry.containerSize.width)
                )
            } action: { _, newValue in
                metrics = newValue
            }
        } else {
            content
        }
    }
}
