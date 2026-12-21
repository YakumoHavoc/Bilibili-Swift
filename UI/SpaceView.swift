import SwiftUI
import AppKit

/// UP 主空间的三个页签。
private enum SpaceTab: String, CaseIterable, Identifiable {
    case home
    case dynamic
    case collection

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: return "主页"
        case .dynamic: return "动态"
        case .collection: return "合集和系列"
        }
    }
}

struct SpaceView: View {
    @EnvironmentObject private var app: AppState
    let mid: Int
    /// 数据与操作都在 ViewModel 里，视图只做渲染与转发。
    @StateObject private var vm: SpaceViewModel

    init(mid: Int) {
        self.mid = mid
        _vm = StateObject(wrappedValue: SpaceViewModel(mid: mid))
    }

    // 仅视图自身的交互状态
    @State private var tab: SpaceTab = .home
    @State private var showFollowTags = false
    /// 关注分组面板中本地勾选的分组（支持多选）。
    @State private var selectedFollowTagIDs: Set<Int> = []
    @State private var commentTarget: DynamicItem?
    @State private var imageViewer: ImageViewerPayload?
    @State private var forwardTarget: DynamicDetailTarget?
    @State private var collectionTarget: SpaceCollection?

    // 数据状态的同名只读投影，渲染代码保持原样。
    private var info: SpaceInfoData? { vm.info }
    private var relation: RelationStatData? { vm.relation }
    private var relationDetail: RelationDetail? { vm.relationDetail }
    private var followTags: [FollowingTag] { vm.followTags }
    private var videos: [VideoCard] { vm.videos }
    private var total: Int { vm.total }
    private var isLoading: Bool { vm.isLoading }
    private var isLoadingMore: Bool { vm.isLoadingMore }
    private var errorMessage: String? { vm.errorMessage }
    private var dynamics: [DynamicItem] { vm.dynamics }
    private var hasMoreDynamics: Bool { vm.hasMoreDynamics }
    private var isLoadingDynamics: Bool { vm.isLoadingDynamics }
    private var isLoadingMoreDynamics: Bool { vm.isLoadingMoreDynamics }
    private var dynamicError: String? { vm.dynamicError }
    private var collections: [SpaceCollection] { vm.collections }
    private var collectionTotal: Int { vm.collectionTotal }
    private var isLoadingCollections: Bool { vm.isLoadingCollections }
    private var isLoadingMoreCollections: Bool { vm.isLoadingMoreCollections }
    private var collectionError: String? { vm.collectionError }
    private var hasMore: Bool { vm.hasMore }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                if let info {
                    header(info)
                } else if vm.isAccountDeleted {
                    deletedHeader
                }

                tabBar

                switch tab {
                case .home:
                    homeContent
                case .dynamic:
                    dynamicContent
                case .collection:
                    collectionContent
                }
            }
            .padding(Metrics.contentPadding)
        }
        .background(Palette.bg)
        .task(id: mid) {
            vm.app = app
            reset()
            await reload()
        }
        .onChange(of: app.refreshToken) { _, _ in Task { await reload() } }
        .sheet(item: $commentTarget) { item in
            DynamicCommentsSheet(dynamic: item)
        }
        .sheet(item: $imageViewer) { payload in
            ImageViewerSheet(payload: payload)
        }
        .sheet(item: $forwardTarget) { target in
            DynamicDetailSheet(target: target)
        }
        .sheet(item: $collectionTarget) { collection in
            SpaceCollectionSheet(mid: mid,
                                 collection: collection,
                                 upName: vm.displayName)
        }
    }

    // MARK: - 头部与页签

    private func header(_ info: SpaceInfoData) -> some View {
        HStack(alignment: .center, spacing: 18) {
            AvatarView(url: ImageURL.thumb(info.face, width: 200, height: 200), size: 84)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(info.name ?? "UP主")
                        .font(.ui(20, weight: .semibold))
                        .foregroundStyle(Palette.text1)
                    Text("Lv\(info.level ?? 0)")
                        .font(.ui(10))
                        .foregroundStyle(Palette.pink)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Palette.pink.opacity(0.12))
                        .clipShape(RoundedRectangle(cornerRadius: 3))
                }
                Text(info.sign ?? "")
                    .font(.ui(12))
                    .foregroundStyle(Palette.text2)
                    .lineLimit(2)
                HStack(spacing: 16) {
                    countButton("粉丝", value: fansCount) {
                        openUserList(kind: .fans)
                    }
                    Text("\(Fmt.count(total)) 投稿")
                        .font(.ui(11))
                        .foregroundStyle(Palette.text3)
                    countButton("关注", value: followingCount) {
                        openUserList(kind: .following)
                    }
                }
            }
            Spacer()
            if mid != app.user?.mid {
                followButton
                blockButton
            }
            if let url = URL(string: "https://space.bilibili.com/\(mid)") {
                Button {
                    NSWorkspace.shared.open(url)
                } label: {
                    Text("在浏览器打开")
                        .font(.ui(12))
                        .foregroundStyle(Palette.text2)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Palette.bgRegular)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(18)
        .background(Palette.bgThin)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var fansCount: Int { vm.fansCount }
    private var followingCount: Int { vm.followingCount }
    private var isFollowing: Bool { vm.isFollowing }
    private var isBlocked: Bool { vm.isBlocked }

    /// 已注销账号的头部：拿不到头像、昵称、签名等资料，只提示账号状态并保留投稿入口。
    private var deletedHeader: some View {
        HStack(alignment: .center, spacing: 18) {
            Image(systemName: "person.crop.circle.badge.xmark")
                .font(.ui(52, weight: .light))
                .foregroundStyle(Palette.text3.opacity(0.7))
                .frame(width: 84, height: 84)
            VStack(alignment: .leading, spacing: 8) {
                Text("账号已注销")
                    .font(.ui(20, weight: .semibold))
                    .foregroundStyle(Palette.text1)
                Text("该账号已注销，以下为其历史投稿视频")
                    .font(.ui(12))
                    .foregroundStyle(Palette.text2)
                Text("\(Fmt.count(total)) 投稿")
                    .font(.ui(11))
                    .foregroundStyle(Palette.text3)
            }
            Spacer()
            if let url = URL(string: "https://space.bilibili.com/\(mid)") {
                Button {
                    NSWorkspace.shared.open(url)
                } label: {
                    Text("在浏览器打开")
                        .font(.ui(12))
                        .foregroundStyle(Palette.text2)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Palette.bgRegular)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(18)
        .background(Palette.bgThin)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - 关注与分组

    private var followButton: some View {
        Button(action: handleFollowTap) {
            HStack(spacing: 4) {
                Image(systemName: isFollowing ? "checkmark" : "plus")
                    .font(.ui(10, weight: .bold))
                Text(isFollowing ? "已关注" : "关注")
                    .font(.ui(12, weight: .medium))
            }
            .foregroundStyle(isFollowing ? Palette.text2 : Color.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(isFollowing ? Palette.bgRegular : Palette.pink)
            .clipShape(Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(isFollowing ? "设置关注分组或取消关注" : "关注该 UP 主")
        .popover(isPresented: $showFollowTags, arrowEdge: .top) {
            followTagPanel
        }
    }

    /// 拉黑 / 取消拉黑按钮。
    private var blockButton: some View {
        Button(action: handleBlockTap) {
            Text(isBlocked ? "已拉黑" : "拉黑")
                .font(.ui(12, weight: .medium))
                .foregroundStyle(isBlocked ? Palette.text3 : Palette.text2)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Palette.bgRegular)
                .clipShape(Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(isBlocked ? "取消拉黑" : "拉黑后不再看到该用户的内容")
    }

    private func handleBlockTap() {
        Task {
            let done = await vm.toggleBlock()
            if !done {
                app.showLogin = true
            }
        }
    }

    private func handleFollowTap() {
        Task {
            switch await vm.follow() {
            case .needLogin:
                app.showLogin = true
            case .openTags:
                showFollowTags = true
            case .none:
                break
            }
        }
    }

    /// 关注分组面板：支持多选分组，未勾选任何分组时默认归入全部关注；另有取消关注入口。
    private var followTagPanel: some View {
        // 特别关注由接口单独维护，默认分组用「全部关注」表示，均不作为可勾选分组。
        let selectable = followTags.filter { !$0.isSpecial && !$0.isDefault }
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text("设置分组")
                    .font(.ui(13, weight: .semibold))
                    .foregroundStyle(Palette.text1)
                Spacer(minLength: 4)
                Text(info?.name ?? "")
                    .font(.ui(11))
                    .foregroundStyle(Palette.text3)
                    .lineLimit(1)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider().overlay(Palette.line)

            if selectable.isEmpty {
                Text("暂无分组")
                    .font(.ui(12))
                    .foregroundStyle(Palette.text3)
                    .padding(14)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(selectable) { tag in
                            followTagRow(tag)
                        }
                    }
                }
                .frame(height: CGFloat(min(selectable.count, 8)) * 32)
                Text("可同时选择多个分组，不勾选则归入全部关注")
                    .font(.ui(10))
                    .foregroundStyle(Palette.text3)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
            }

            Divider().overlay(Palette.line)

            HStack(spacing: 0) {
                Button {
                    showFollowTags = false
                    Task { await unfollowUser() }
                } label: {
                    Text("取消关注")
                        .font(.ui(12))
                        .foregroundStyle(Palette.text3)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Rectangle()
                    .fill(Palette.line)
                    .frame(width: 1, height: 18)

                Button {
                    showFollowTags = false
                    let selected = selectedFollowTagIDs
                    Task { await vm.saveTagSelection(selected) }
                } label: {
                    Text("保存")
                        .font(.ui(12, weight: .medium))
                        .foregroundStyle(Palette.pink)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .frame(width: 240)
        .task {
            syncSelectedFollowTags()
            await loadFollowTags()
            syncSelectedFollowTags()
        }
    }

    private func followTagRow(_ tag: FollowingTag) -> some View {
        let checked = selectedFollowTagIDs.contains(tag.id)
        return Button {
            if checked {
                selectedFollowTagIDs.remove(tag.id)
            } else {
                selectedFollowTagIDs.insert(tag.id)
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                    .font(.ui(12))
                    .foregroundStyle(checked ? Palette.pink : Palette.text3)
                Text(tag.displayName)
                    .font(.ui(12))
                    .foregroundStyle(Palette.text1)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text("\(tag.count ?? 0)")
                    .font(.ui(10))
                    .foregroundStyle(Palette.text3)
            }
            .padding(.horizontal, 14)
            .frame(height: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func syncSelectedFollowTags() {
        let valid = Set(followTags.filter { !$0.isSpecial && !$0.isDefault }.map(\.id))
        let current = Set((relationDetail?.tagIDs ?? []).filter { $0 != 0 && $0 != -10 })
        selectedFollowTagIDs = current.intersection(valid)
    }

    private func loadFollowTags() async {
        await vm.loadFollowTags()
    }

    private func unfollowUser() async {
        await vm.unfollow()
    }

    /// 粉丝 / 关注数，点击在独立窗口查看对应列表。
    private func countButton(_ title: String, value: Int, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Text(Fmt.count(value))
                    .foregroundStyle(Palette.blue)
                Text(title)
                    .foregroundStyle(Palette.text3)
            }
            .font(.ui(11))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("查看\(title)列表")
    }

    /// 粉丝 / 关注列表在独立窗口打开，点击其中的人不会关闭列表。
    private func openUserList(kind: SpaceUserListKind) {
        UserListWindowController.shared.open(mid: mid,
                                             upName: vm.displayName,
                                             kind: kind,
                                             app: app)
    }

    private var tabBar: some View {
        HStack(spacing: 26) {
            tabButton(.home)
            tabButton(.dynamic)
            tabButton(.collection, count: collectionTotal)
            Spacer()
        }
    }

    private func tabButton(_ target: SpaceTab, count: Int? = nil) -> some View {
        let selected = tab == target
        return Button {
            guard tab != target else { return }
            tab = target
            if target == .dynamic { Task { await loadDynamicsIfNeeded() } }
            if target == .collection { Task { await loadCollectionsIfNeeded() } }
        } label: {
            VStack(spacing: 8) {
                HStack(spacing: 4) {
                    Image(systemName: icon(for: target))
                        .font(.ui(11, weight: .semibold))
                    Text(target.title)
                        .font(.ui(14, weight: selected ? .semibold : .regular))
                    if let count, count > 0 {
                        Text(Fmt.count(count))
                            .font(.ui(11))
                    }
                }
                .foregroundStyle(selected ? Palette.blue : Palette.text2)
                Rectangle()
                    .fill(selected ? Palette.blue : Color.clear)
                    .frame(height: 2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func icon(for tab: SpaceTab) -> String {
        switch tab {
        case .home: return "house"
        case .dynamic: return "bubble.left.and.bubble.right"
        case .collection: return "rectangle.stack"
        }
    }

    // MARK: - 主页

    @ViewBuilder
    private var homeContent: some View {
        if isLoading && videos.isEmpty {
            LoadingStateView()
        } else if let errorMessage, videos.isEmpty {
            ErrorStateView(message: errorMessage) { Task { await reload() } }
        } else if videos.isEmpty {
            Text("TA 还没有投稿视频")
                .font(.ui(12))
                .foregroundStyle(Palette.text3)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 40)
        } else {
            Text("TA 的投稿")
                .font(.ui(16, weight: .semibold))
                .foregroundStyle(Palette.text1)

            VideoGrid(videos: videos, onOpen: { video in
                app.play(video: video)
            })

            if isLoadingMore {
                ProgressView().controlSize(.small).padding(18)
            } else if hasMore {
                Color.clear.frame(height: 2).onAppear { Task { await loadMore() } }
            }
        }
    }

    // MARK: - 动态

    @ViewBuilder
    private var dynamicContent: some View {
        if isLoadingDynamics && dynamics.isEmpty {
            LoadingStateView()
        } else if let dynamicError, dynamics.isEmpty {
            ErrorStateView(message: dynamicError) { Task { await loadDynamics() } }
        } else if dynamics.isEmpty {
            Text("TA 还没有发布过动态")
                .font(.ui(12))
                .foregroundStyle(Palette.text3)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 40)
        } else {
            ForEach(dynamics) { item in
                DynamicCardView(item: item) { bvid, title in
                    app.play(video: VideoCard(id: bvid, bvid: bvid, title: title,
                                              cover: "", duration: 0))
                } onOpenSpace: { userMid in
                    guard userMid != mid else { return }
                    app.navigate(.space(userMid))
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

            if isLoadingMoreDynamics {
                ProgressView().controlSize(.small).padding(18)
                    .frame(maxWidth: .infinity)
            } else if hasMoreDynamics {
                Color.clear
                    .frame(height: 2)
                    .onAppear { Task { await loadMoreDynamics() } }
            } else {
                Text("没有更多动态了")
                    .font(.ui(12))
                    .foregroundStyle(Palette.text3)
                    .frame(maxWidth: .infinity)
                    .padding(20)
            }
        }
    }

    // MARK: - 合集和系列

    @ViewBuilder
    private var collectionContent: some View {
        if isLoadingCollections && collections.isEmpty {
            LoadingStateView()
        } else if let collectionError, collections.isEmpty {
            ErrorStateView(message: collectionError) { Task { await loadCollections() } }
        } else if collections.isEmpty {
            Text("TA 还没有创建合集或系列")
                .font(.ui(12))
                .foregroundStyle(Palette.text3)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 40)
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220, maximum: 360),
                                         spacing: 18, alignment: .top)],
                      spacing: 22) {
                ForEach(collections) { collection in
                    collectionCard(collection)
                }
            }

            if isLoadingMoreCollections {
                ProgressView().controlSize(.small).padding(18)
                    .frame(maxWidth: .infinity)
            } else if collections.count < collectionTotal {
                Color.clear
                    .frame(height: 2)
                    .onAppear { Task { await loadMoreCollections() } }
            }
        }
    }

    private func collectionCard(_ collection: SpaceCollection) -> some View {
        Button {
            collectionTarget = collection
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                Color.clear
                    .aspectRatio(16.0 / 10.0, contentMode: .fit)
                    .overlay {
                        RemoteImage(url: ImageURL.thumb(collection.cover))
                            .overlay(alignment: .topLeading) {
                                Text(collection.isSeason ? "合集" : "系列")
                                    .font(.ui(9, weight: .medium))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Palette.blue.opacity(0.9))
                                    .clipShape(RoundedRectangle(cornerRadius: 3))
                                    .padding(6)
                            }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: Metrics.cardRadius))

                Text(collection.title)
                    .font(.ui(14, weight: .medium))
                    .foregroundStyle(Palette.text1)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)

                Text("\(collection.count) 个视频")
                    .font(.ui(11))
                    .foregroundStyle(Palette.text3)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("查看合集")
    }

    // MARK: - 数据

    private func reset() {
        tab = .home
        showFollowTags = false
        vm.reset()
    }

    private func reload() async { await vm.reload() }
    private func loadMore() async { await vm.loadMore() }
    private func loadDynamicsIfNeeded() async { await vm.loadDynamicsIfNeeded() }
    private func loadDynamics() async { await vm.loadDynamics() }
    private func loadMoreDynamics() async { await vm.loadMoreDynamics() }
    private func loadCollectionsIfNeeded() async { await vm.loadCollectionsIfNeeded() }
    private func loadCollections() async { await vm.loadCollections() }
    private func loadMoreCollections() async { await vm.loadMoreCollections() }
}

// MARK: - 合集 / 系列详情

/// 合集或系列内的视频列表，以弹窗形式展示。
struct SpaceCollectionSheet: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss

    let mid: Int
    let collection: SpaceCollection
    let upName: String

    /// 数据加载在 ViewModel 里，视图只做渲染与转发。
    @StateObject private var vm: SpaceCollectionViewModel

    init(mid: Int, collection: SpaceCollection, upName: String) {
        self.mid = mid
        self.collection = collection
        self.upName = upName
        _vm = StateObject(wrappedValue: SpaceCollectionViewModel(mid: mid,
                                                                collection: collection,
                                                                upName: upName))
    }

    private var videos: [VideoCard] { vm.videos }
    private var total: Int { vm.total }
    private var isLoading: Bool { vm.isLoading }
    private var isLoadingMore: Bool { vm.isLoadingMore }
    private var errorMessage: String? { vm.errorMessage }
    private var hasMore: Bool { vm.hasMore }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(collection.title)
                    .font(.ui(15, weight: .semibold))
                    .foregroundStyle(Palette.text1)
                    .lineLimit(1)
                Text("\(Fmt.count(total)) 个视频")
                    .font(.ui(11))
                    .foregroundStyle(Palette.text3)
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
                if isLoading && videos.isEmpty {
                    LoadingStateView()
                        .padding(.vertical, 60)
                } else if let errorMessage, videos.isEmpty {
                    ErrorStateView(message: errorMessage) { Task { await vm.load(reset: true) } }
                        .padding(.vertical, 40)
                } else if videos.isEmpty {
                    Text("该合集还没有视频")
                        .font(.ui(12))
                        .foregroundStyle(Palette.text3)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 40)
                } else {
                    VStack(spacing: 14) {
                        VideoGrid(videos: videos, onOpen: { video in
                            app.play(video: video)
                        })

                        if isLoadingMore {
                            ProgressView().controlSize(.small).padding(14)
                        } else if hasMore {
                            Color.clear
                                .frame(height: 2)
                                .onAppear { Task { await vm.load(reset: false) } }
                        }
                    }
                    .padding(20)
                }
            }
        }
        .frame(width: 780, height: 660)
        .background(Palette.bg)
        .task { await vm.load(reset: true) }
    }
}

// MARK: - 粉丝 / 关注列表

enum SpaceUserListKind: Equatable {
    case fans
    case following

    var title: String {
        switch self {
        case .fans: return "粉丝"
        case .following: return "关注"
        }
    }
}

struct SpaceUserListSheet: View {
    @EnvironmentObject private var app: AppState

    let mid: Int
    let upName: String
    /// 由窗口容器持有，切换「粉丝 / 关注」时改变这里。
    @Binding var kind: SpaceUserListKind
    /// 关闭按钮的回调：列表在独立窗口里展示，由窗口控制器负责关窗。
    let onClose: () -> Void

    /// 数据与操作都在 ViewModel 里，视图只做渲染与转发。
    @StateObject private var vm: SpaceUserListViewModel
    /// 列表搜索关键词，仅过滤已加载的用户。
    @State private var keyword = ""
    @State private var showTagPicker = false

    init(mid: Int, upName: String, kind: Binding<SpaceUserListKind>,
         onClose: @escaping () -> Void) {
        self.mid = mid
        self.upName = upName
        self._kind = kind
        self.onClose = onClose
        _vm = StateObject(wrappedValue: SpaceUserListViewModel(mid: mid))
    }

    // 数据状态的同名只读投影，渲染代码保持原样。
    private var users: [SpaceUser] { vm.users }
    private var total: Int { vm.total }
    private var isLoading: Bool { vm.isLoading }
    private var isLoadingMore: Bool { vm.isLoadingMore }
    private var hasMore: Bool { vm.hasMore }
    private var errorMessage: String? { vm.errorMessage }
    private var managing: Bool { vm.managing }
    private var selectedIDs: Set<Int> { vm.selectedIDs }
    private var tags: [FollowingTag] { vm.tags }
    private var isSubmitting: Bool { vm.isSubmitting }
    private var selectedTagID: Int? { vm.selectedTagID }
    private var allTotal: Int { vm.allTotal }
    private var canManage: Bool { vm.canManage }

    private var allSelected: Bool {
        !filteredUsers.isEmpty && filteredUsers.allSatisfy { selectedIDs.contains($0.id) }
    }

    /// 按昵称或签名过滤当前已加载的用户。
    private var filteredUsers: [SpaceUser] {
        let query = keyword.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return users }
        return users.filter {
            $0.name.localizedCaseInsensitiveContains(query)
                || $0.sign.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                // 粉丝 / 关注在同一窗口内切换。
                HStack(spacing: 16) {
                    headerTab(.fans)
                    headerTab(.following)
                }
                if !upName.isEmpty {
                    Text("· \(upName)")
                        .font(.ui(12))
                        .foregroundStyle(Palette.text3)
                        .lineLimit(1)
                }
                Spacer()
                if total > 0 {
                    Text("共 \(Fmt.count(total)) 人")
                        .font(.ui(11))
                        .foregroundStyle(Palette.text3)
                }
                if canManage {
                    Button {
                        vm.toggleManaging()
                    } label: {
                        Text(managing ? "完成" : "管理")
                            .font(.ui(12, weight: .medium))
                            .foregroundStyle(Palette.pink)
                            .padding(.horizontal, 8)
                            .frame(height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(managing ? "退出管理模式" : "批量取消关注或分配分组")
                }
                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.ui(12, weight: .semibold))
                        .foregroundStyle(Palette.text3)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 20)
            .frame(height: 56)

            Rectangle()
                .fill(Palette.line)
                .frame(height: 1)

            HStack(spacing: 0) {
                // 自己的关注列表才显示分组导航（分组属于当前账号）。
                if canManage {
                    groupSidebar
                }
                VStack(spacing: 0) {
                    searchBar
                    content
                    if managing {
                        manageBar
                    }
                }
            }
        }
        .background(Palette.bg)
        .task {
            vm.app = app
            vm.kind = kind
            await vm.loadTags()
            await vm.load(reset: true)
        }
        // 粉丝 / 关注之间切换：清掉上一份列表的筛选与管理状态后重新加载。
        .onChange(of: kind) { _, newKind in
            vm.kind = newKind
            vm.resetForKindChange()
            keyword = ""
            Task {
                await vm.loadTags()
                await vm.load(reset: true)
            }
        }
    }

    /// 头部「粉丝 / 关注」切换标签。
    private func headerTab(_ target: SpaceUserListKind) -> some View {
        let selected = kind == target
        return Button {
            guard kind != target else { return }
            kind = target
        } label: {
            Text(target.title)
                .font(.ui(selected ? 15 : 14, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? Palette.text1 : Palette.text3)
                .padding(.bottom, 5)
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .fill(selected ? Palette.pink : Color.clear)
                        .frame(height: 2)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("查看\(target.title)列表")
    }

    /// 左侧分组列表：全部关注 + 各关注分组，点击只看该分组。
    private var groupSidebar: some View {
        ScrollView {
            VStack(spacing: 2) {
                groupRow(title: "全部关注", count: allTotal, icon: "person.2", tagID: nil)
                ForEach(tags) { tag in
                    groupRow(title: tag.displayName,
                             count: tag.count ?? 0,
                             icon: tag.isSpecial ? "star" : "person.crop.circle",
                             tagID: tag.id)
                }
            }
            .padding(10)
        }
        .frame(width: 180)
        .background(Palette.bgThin)
        .overlay(alignment: .trailing) {
            Rectangle().fill(Palette.line).frame(width: 1)
        }
    }

    private func groupRow(title: String, count: Int, icon: String, tagID: Int?) -> some View {
        let selected = selectedTagID == tagID
        return Button {
            Task { await vm.selectTag(tagID) }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.ui(13))
                    .frame(width: 18)
                Text(title)
                    .font(.ui(12, weight: selected ? .medium : .regular))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(Fmt.count(count))
                    .font(.ui(11))
            }
            .foregroundStyle(selected ? Color.white : Palette.text2)
            .padding(.horizontal, 10)
            .frame(height: 38)
            .background(selected ? Palette.blue : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
    }

    /// 管理模式底部操作栏：全选、分配分组、取消关注。
    private var manageBar: some View {
        let selectable = tags.filter { !$0.isSpecial }
        return VStack(spacing: 0) {
            Rectangle()
                .fill(Palette.line)
                .frame(height: 1)
            HStack(spacing: 10) {
                Button(allSelected ? "取消全选" : "全选") {
                    if allSelected {
                        vm.selectedIDs.removeAll()
                    } else {
                        vm.selectedIDs.formUnion(filteredUsers.map(\.id))
                    }
                }
                .buttonStyle(.plain)
                .font(.ui(12))
                .foregroundStyle(Palette.blue)

                Text("已选 \(selectedIDs.count) 人")
                    .font(.ui(11))
                    .foregroundStyle(Palette.text3)

                Spacer()

                if isSubmitting {
                    ProgressView().controlSize(.small)
                }

                Button {
                    showTagPicker = true
                } label: {
                    Text("分配分组")
                        .font(.ui(12))
                        .foregroundStyle(selectedIDs.isEmpty ? Palette.text3 : Palette.text1)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(Palette.bgRegular)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(selectedIDs.isEmpty || isSubmitting)
                .popover(isPresented: $showTagPicker, arrowEdge: .bottom) {
                    tagPicker(selectable)
                }

                Button {
                    Task { await vm.batchUnfollow() }
                } label: {
                    Text("取消关注")
                        .font(.ui(12))
                        .foregroundStyle(selectedIDs.isEmpty ? Palette.text3 : .white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(selectedIDs.isEmpty ? Palette.bgRegular : Palette.pink)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(selectedIDs.isEmpty || isSubmitting)
            }
            .padding(.horizontal, 20)
            .frame(height: 52)
        }
    }

    private func tagPicker(_ selectable: [FollowingTag]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("移动到分组")
                .font(.ui(13, weight: .semibold))
                .foregroundStyle(Palette.text1)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

            Divider().overlay(Palette.line)

            if selectable.isEmpty {
                Text("暂无分组")
                    .font(.ui(12))
                    .foregroundStyle(Palette.text3)
                    .padding(14)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(selectable) { tag in
                            Button {
                                showTagPicker = false
                                Task { await vm.batchMove(to: tag) }
                            } label: {
                                HStack(spacing: 8) {
                                    Text(tag.displayName)
                                        .font(.ui(12))
                                        .foregroundStyle(Palette.text1)
                                        .lineLimit(1)
                                    Spacer(minLength: 6)
                                    Text("\(tag.count ?? 0)")
                                        .font(.ui(10))
                                        .foregroundStyle(Palette.text3)
                                }
                                .padding(.horizontal, 14)
                                .frame(height: 32)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(height: CGFloat(min(selectable.count, 8)) * 32)
            }
        }
        .frame(width: 200)
    }

    @ViewBuilder
    private var content: some View {
        if isLoading && users.isEmpty {
            LoadingStateView()
                .frame(maxHeight: .infinity)
        } else if let errorMessage, users.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "person.crop.circle.badge.exclamationmark")
                    .font(.ui(32, weight: .light))
                    .foregroundStyle(Palette.text3.opacity(0.7))
                Text(errorMessage)
                    .font(.ui(12))
                    .foregroundStyle(Palette.text3)
                    .multilineTextAlignment(.center)
                Button("重试") {
                    Task { await vm.load(reset: true) }
                }
                .buttonStyle(.borderless)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if users.isEmpty {
            Text("暂无\(kind.title)")
                .font(.ui(12))
                .foregroundStyle(Palette.text3)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if filteredUsers.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.ui(28, weight: .light))
                    .foregroundStyle(Palette.text3.opacity(0.7))
                Text("已加载的 \(users.count) 位用户中没有匹配结果")
                    .font(.ui(12))
                    .foregroundStyle(Palette.text3)
                if hasMore {
                    Button("继续加载更多") {
                        Task { await vm.load(reset: false) }
                    }
                    .font(.ui(12))
                    .buttonStyle(.borderless)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVGrid(columns: gridColumns, spacing: 4) {
                    ForEach(filteredUsers) { user in
                        userCell(user)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)

                if isLoadingMore {
                    ProgressView().controlSize(.small).padding(16)
                } else if hasMore {
                    Color.clear
                        .frame(height: 2)
                        .onAppear { Task { await vm.load(reset: false) } }
                } else if !keyword.isEmpty {
                    Text("以上为全部 \(users.count) 位用户的搜索结果")
                        .font(.ui(11))
                        .foregroundStyle(Palette.text3)
                        .padding(.vertical, 14)
                }
            }
        }
    }

    /// 三列网格，一屏能看到更多用户。
    private var gridColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(minimum: 0), spacing: 14, alignment: .topLeading),
              count: 3)
    }

    private var searchBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.ui(11))
                .foregroundStyle(Palette.text3)
            TextField("搜索\(kind.title)昵称", text: $keyword)
                .textFieldStyle(.plain)
                .font(.ui(12))
                .foregroundStyle(Palette.text1)
            if !keyword.isEmpty {
                Button {
                    keyword = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.ui(11))
                        .foregroundStyle(Palette.text3.opacity(0.7))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(Palette.bgRegular)
        .clipShape(Capsule())
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
    }

    /// 网格单元：头像 + 昵称 + 简介 + 关注标识，一屏可显示更多用户。
    private func userCell(_ user: SpaceUser) -> some View {
        let checked = selectedIDs.contains(user.id)
        return Button {
            if managing {
                if checked {
                    vm.selectedIDs.remove(user.id)
                } else {
                    vm.selectedIDs.insert(user.id)
                }
            } else {
                // 在主窗口打开该 UP 的空间，列表窗口保持不动，方便继续查看其他人。
                app.navigate(.space(user.id))
                // 列表窗口是独立窗口，跳转后把主窗口提到最前，否则跳转结果会被挡住。
                AppDelegate.shared?.bringMainWindowToFront()
            }
        } label: {
            HStack(alignment: .top, spacing: 10) {
                AvatarView(url: ImageURL.thumb(user.face, width: 160, height: 160), size: 54)
                    .overlay(alignment: .topLeading) {
                        if managing {
                            Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                                .font(.ui(15))
                                .foregroundStyle(checked ? Palette.pink : Color.white)
                                .background(Circle().fill(Color.black.opacity(0.5)).frame(width: 16, height: 16))
                                .offset(x: -3, y: -3)
                        }
                    }
                VStack(alignment: .leading, spacing: 5) {
                    Text(user.name)
                        .font(.ui(12, weight: .medium))
                        .foregroundStyle(Palette.text1)
                        .lineLimit(1)
                    Text(user.sign.isEmpty ? "这个人没有填简介啊~~" : user.sign)
                        .font(.ui(10))
                        .foregroundStyle(Palette.text3)
                        .lineLimit(1)
                    if kind == .following {
                        Text("已关注")
                            .font(.ui(10))
                            .foregroundStyle(Palette.text3)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Palette.bgRegular)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(8)
            .background(checked ? Palette.pink.opacity(0.08) : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(managing ? "点击选中 / 取消选中" : user.name)
    }
}
