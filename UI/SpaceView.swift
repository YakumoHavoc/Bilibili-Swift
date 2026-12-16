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

    @State private var tab: SpaceTab = .home

    // 主页（投稿）
    @State private var info: SpaceInfoData?
    /// 粉丝数 / 关注数（来自关系统计接口）。
    @State private var relation: RelationStatData?
    /// 与当前 UP 主的关注关系（是否已关注、所在分组）。
    @State private var relationDetail: RelationDetail?
    @State private var followTags: [FollowingTag] = []
    @State private var showFollowTags = false
    @State private var videos: [VideoCard] = []
    @State private var page = 1
    @State private var total = 0
    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var errorMessage: String?

    // 动态
    @State private var dynamics: [DynamicItem] = []
    @State private var dynamicOffset: String?
    @State private var hasMoreDynamics = true
    @State private var isLoadingDynamics = false
    @State private var isLoadingMoreDynamics = false
    @State private var dynamicError: String?
    @State private var commentTarget: DynamicItem?
    @State private var imageViewer: ImageViewerPayload?
    @State private var forwardTarget: DynamicDetailTarget?

    // 合集和系列
    @State private var collections: [SpaceCollection] = []
    @State private var collectionPage = 1
    @State private var collectionTotal = 0
    @State private var isLoadingCollections = false
    @State private var isLoadingMoreCollections = false
    @State private var collectionError: String?
    @State private var collectionTarget: SpaceCollection?

    private var hasMore: Bool { videos.count < total }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                if let info {
                    header(info)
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
                                 upName: info?.name ?? "")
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

    private var fansCount: Int { relation?.follower ?? info?.fans ?? 0 }
    private var followingCount: Int { relation?.following ?? info?.attention ?? 0 }

    private var isFollowing: Bool { relationDetail?.isFollowing ?? false }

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

    private func handleFollowTap() {
        guard BiliClient.shared.isLoggedIn else {
            app.showLogin = true
            return
        }
        guard !isFollowing else {
            showFollowTags = true
            return
        }
        Task {
            do {
                let code = try await BiliAPI.modifyRelation(mid: mid, follow: true)
                guard code == 0 else {
                    app.showToast("关注失败（\(code)）")
                    return
                }
                relationDetail = try? await BiliAPI.relationDetail(mid: mid)
                relation = try? await BiliAPI.relationStat(mid: mid)
                app.showToast("已关注")
                // 关注成功后直接弹出分组面板，便于马上归类。
                showFollowTags = true
            } catch {
                app.showToast("关注失败：\(error.localizedDescription)")
            }
        }
    }

    /// 关注分组面板：单选分组，另有取消关注入口。
    private var followTagPanel: some View {
        let selectable = followTags.filter { !$0.isSpecial }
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
            }

            Divider().overlay(Palette.line)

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
        }
        .frame(width: 220)
        .task { await loadFollowTags() }
    }

    private func followTagRow(_ tag: FollowingTag) -> some View {
        let checked = (relationDetail?.tagIDs ?? [-10]).contains(tag.id)
        return Button {
            guard !checked else { return }
            Task { await moveToTag(tag) }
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

    private func loadFollowTags() async {
        if followTags.isEmpty {
            followTags = (try? await BiliAPI.followingTags()) ?? []
        }
        if relationDetail == nil {
            relationDetail = try? await BiliAPI.relationDetail(mid: mid)
        }
    }

    private func moveToTag(_ tag: FollowingTag) async {
        // 以服务端最新分组为准，避免用过期状态当「原分组」导致参数错误。
        let latest = try? await BiliAPI.relationDetail(mid: mid)
        let before = latest?.tagIDs ?? relationDetail?.tagIDs ?? [-10]
        do {
            let code = try await BiliAPI.moveUsersToTags(fids: [mid],
                                                        beforeTagids: before,
                                                        afterTagids: [tag.id])
            guard code == 0 else {
                app.showToast("分组设置失败（\(code)）")
                return
            }
            relationDetail = try? await BiliAPI.relationDetail(mid: mid)
            followTags = (try? await BiliAPI.followingTags()) ?? followTags
            app.showToast("已移动到「\(tag.displayName)」")
        } catch {
            app.showToast("分组设置失败：\(error.localizedDescription)")
        }
    }

    private func unfollowUser() async {
        do {
            let code = try await BiliAPI.modifyRelation(mid: mid, follow: false)
            guard code == 0 else {
                app.showToast("取消关注失败（\(code)）")
                return
            }
            relationDetail = try? await BiliAPI.relationDetail(mid: mid)
            relation = try? await BiliAPI.relationStat(mid: mid)
            app.showToast("已取消关注")
        } catch {
            app.showToast("取消关注失败：\(error.localizedDescription)")
        }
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
                                             upName: info?.name ?? "",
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
        info = nil
        relation = nil
        relationDetail = nil
        followTags = []
        showFollowTags = false
        videos = []
        total = 0
        page = 1
        errorMessage = nil
        dynamics = []
        dynamicOffset = nil
        hasMoreDynamics = true
        dynamicError = nil
        collections = []
        collectionPage = 1
        collectionTotal = 0
        collectionError = nil
    }

    private func reload() async {
        isLoading = true
        errorMessage = nil
        do {
            async let infoTask = BiliAPI.spaceInfo(mid: mid)
            async let videoTask = BiliAPI.spaceVideos(mid: mid, page: 1)
            info = try await infoTask
            let data = try await videoTask
            videos = (data.list?.vlist ?? []).map { map($0, name: info?.name ?? "") }
            total = data.page?.count ?? videos.count
            page = 2

            // 粉丝数 / 关注数来自独立的关系统计接口，失败时保留 0。
            relation = try? await BiliAPI.relationStat(mid: mid)

            // 关注状态只在自己的空间以外查询，未登录时接口会报错，忽略即可。
            if mid != app.user?.mid {
                relationDetail = try? await BiliAPI.relationDetail(mid: mid)
            }

            // 合集数量只用于页签计数，失败不影响主页内容。
            let collectionData = try? await BiliAPI.spaceCollections(mid: mid, page: 1)
            if let lists = collectionData?.items_lists {
                collections = (lists.seasons_list ?? []) + (lists.series_list ?? [])
                collectionTotal = lists.page?.total ?? collections.count
                collectionPage = 2
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func loadMore() async {
        guard !isLoading, !isLoadingMore, hasMore else { return }
        isLoadingMore = true
        do {
            let data = try await BiliAPI.spaceVideos(mid: mid, page: page)
            videos += (data.list?.vlist ?? []).map { map($0, name: info?.name ?? "") }
            total = data.page?.count ?? total
            page += 1
        } catch {
            total = videos.count
        }
        isLoadingMore = false
    }

    private func loadDynamicsIfNeeded() async {
        guard dynamics.isEmpty, !isLoadingDynamics else { return }
        await loadDynamics()
    }

    private func loadDynamics() async {
        guard !isLoadingDynamics else { return }
        isLoadingDynamics = true
        dynamicError = nil
        do {
            let data = try await BiliAPI.spaceDynamics(mid: mid)
            dynamics = data.items ?? []
            dynamicOffset = data.offset
            hasMoreDynamics = data.has_more ?? false
        } catch {
            dynamicError = error.localizedDescription
        }
        isLoadingDynamics = false
    }

    private func loadMoreDynamics() async {
        guard !isLoadingMoreDynamics, hasMoreDynamics, let offset = dynamicOffset else { return }
        isLoadingMoreDynamics = true
        do {
            let data = try await BiliAPI.spaceDynamics(mid: mid, offset: offset)
            dynamics += data.items ?? []
            dynamicOffset = data.offset
            hasMoreDynamics = data.has_more ?? false
        } catch {
            hasMoreDynamics = false
        }
        isLoadingMoreDynamics = false
    }

    private func loadCollectionsIfNeeded() async {
        guard collections.isEmpty, !isLoadingCollections else { return }
        await loadCollections()
    }

    private func loadCollections() async {
        guard !isLoadingCollections else { return }
        isLoadingCollections = true
        collectionError = nil
        do {
            let data = try await BiliAPI.spaceCollections(mid: mid, page: 1)
            let lists = data.items_lists
            collections = (lists?.seasons_list ?? []) + (lists?.series_list ?? [])
            collectionTotal = lists?.page?.total ?? collections.count
            collectionPage = 2
        } catch {
            collectionError = error.localizedDescription
        }
        isLoadingCollections = false
    }

    private func loadMoreCollections() async {
        guard !isLoadingMoreCollections, collections.count < collectionTotal else { return }
        isLoadingMoreCollections = true
        do {
            let data = try await BiliAPI.spaceCollections(mid: mid, page: collectionPage)
            let lists = data.items_lists
            collections += (lists?.seasons_list ?? []) + (lists?.series_list ?? [])
            collectionTotal = lists?.page?.total ?? collectionTotal
            collectionPage += 1
        } catch {
            collectionTotal = collections.count
        }
        isLoadingMoreCollections = false
    }

    private func map(_ dto: SpaceVideoDTO, name: String) -> VideoCard {
        VideoCard(id: dto.bvid ?? "av\(dto.aid ?? 0)",
                  bvid: dto.bvid,
                  aid: dto.aid,
                  title: dto.title ?? "",
                  cover: ImageURL.fix(dto.pic),
                  duration: Fmt.durationString(dto.length),
                  upName: dto.author ?? name,
                  upMid: dto.mid ?? mid,
                  views: dto.play ?? 0,
                  danmaku: dto.comment ?? 0,
                  pubdate: dto.created ?? 0)
    }
}

// MARK: - 合集 / 系列详情

/// 合集或系列内的视频列表，以弹窗形式展示。
struct SpaceCollectionSheet: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss

    let mid: Int
    let collection: SpaceCollection
    let upName: String

    @State private var videos: [VideoCard] = []
    @State private var page = 1
    @State private var total = 0
    @State private var isLoading = true
    @State private var isLoadingMore = false
    @State private var errorMessage: String?

    private var hasMore: Bool { videos.count < total }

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
                    ErrorStateView(message: errorMessage) { Task { await load(reset: true) } }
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
                                .onAppear { Task { await load(reset: false) } }
                        }
                    }
                    .padding(20)
                }
            }
        }
        .frame(width: 780, height: 660)
        .background(Palette.bg)
        .task { await load(reset: true) }
    }

    private func load(reset: Bool) async {
        if reset {
            isLoading = true
            errorMessage = nil
            page = 1
            videos = []
        } else {
            guard !isLoadingMore, hasMore else { return }
            isLoadingMore = true
        }

        do {
            let data: SpaceArchiveData
            if let seasonID = collection.meta?.season_id {
                data = try await BiliAPI.spaceSeasonArchives(mid: mid,
                                                             seasonID: seasonID,
                                                             page: page)
            } else if let seriesID = collection.meta?.series_id {
                data = try await BiliAPI.spaceSeriesArchives(mid: mid,
                                                            seriesID: seriesID,
                                                            page: page)
            } else {
                total = 0
                isLoading = false
                isLoadingMore = false
                return
            }

            let incoming = (data.archives ?? []).map { video($0) }
            if reset {
                videos = incoming
                total = data.page?.total ?? incoming.count
                page = 2
            } else {
                videos += incoming
                total = data.page?.total ?? total
                page += 1
            }
        } catch {
            if reset {
                errorMessage = error.localizedDescription
            } else {
                total = videos.count
            }
        }

        isLoading = false
        isLoadingMore = false
    }

    private func video(_ dto: SpaceArchiveDTO) -> VideoCard {
        VideoCard(id: dto.bvid ?? "av\(dto.aid ?? 0)",
                  bvid: dto.bvid,
                  aid: dto.aid,
                  title: dto.title ?? "",
                  cover: ImageURL.fix(dto.pic),
                  duration: dto.duration ?? 0,
                  upName: upName,
                  upMid: mid,
                  views: dto.stat?.view ?? 0,
                  danmaku: dto.stat?.danmaku ?? 0,
                  pubdate: dto.pubdate ?? 0)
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

    @State private var users: [SpaceUser] = []
    @State private var total = 0
    @State private var page = 1
    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var hasMore = true
    @State private var errorMessage: String?
    /// 列表搜索关键词，仅过滤已加载的用户。
    @State private var keyword = ""

    /// 管理模式：批量取关 / 批量分配分组。
    @State private var managing = false
    @State private var selectedIDs: Set<Int> = []
    @State private var tags: [FollowingTag] = []
    @State private var showTagPicker = false
    @State private var isSubmitting = false
    /// 当前选中的关注分组，nil 表示「全部关注」。
    @State private var selectedTagID: Int?
    /// 全部关注的分组人数，切换分组后仍能在左侧显示。
    @State private var allTotal = 0

    /// 只有自己账号的关注列表才允许管理（别人的关注列表不能改）。
    private var canManage: Bool {
        kind == .following && BiliClient.shared.isLoggedIn && mid == app.user?.mid
    }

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
                        managing.toggle()
                        selectedIDs = []
                        if managing { Task { tags = (try? await BiliAPI.followingTags()) ?? [] } }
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
            await loadTags()
            await load(reset: true)
        }
        // 粉丝 / 关注之间切换：清掉上一份列表的筛选与管理状态后重新加载。
        .onChange(of: kind) { _, _ in
            managing = false
            selectedIDs = []
            keyword = ""
            selectedTagID = nil
            tags = []
            allTotal = 0
            Task {
                await loadTags()
                await load(reset: true)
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
            guard selectedTagID != tagID else { return }
            selectedTagID = tagID
            selectedIDs = []
            Task { await load(reset: true) }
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
                        selectedIDs.removeAll()
                    } else {
                        selectedIDs.formUnion(filteredUsers.map(\.id))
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
                    Task { await batchUnfollow() }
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
                                Task { await batchMove(to: tag) }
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

    /// 加载关注分组（仅自己的关注列表需要）。
    private func loadTags() async {
        guard canManage, tags.isEmpty else { return }
        tags = (try? await BiliAPI.followingTags()) ?? []
    }

    /// 批量取消关注：逐个调用取关接口，成功后从列表移除。
    private func batchUnfollow() async {
        let targets = Array(selectedIDs)
        guard !targets.isEmpty, !isSubmitting else { return }
        isSubmitting = true
        var succeeded = 0
        for id in targets {
            if let code = try? await BiliAPI.modifyRelation(mid: id, follow: false), code == 0 {
                succeeded += 1
            }
        }
        users.removeAll { selectedIDs.contains($0.id) }
        total = max(0, total - succeeded)
        allTotal = max(0, allTotal - succeeded)
        selectedIDs = []
        isSubmitting = false
        // 分组人数随取关变化，重新拉一次分组列表。
        tags = (try? await BiliAPI.followingTags()) ?? tags
        app.showToast("已取消关注 \(succeeded) 位 UP 主")
    }

    /// 批量分配分组：先查出每人当前所在分组，再按「原分组 → 目标分组」批量移动。
    /// 直接传一堆无关分组 id 会被服务端判为参数错误（-400），已经在该分组的人也会失败。
    private func batchMove(to tag: FollowingTag) async {
        let targets = Array(selectedIDs)
        guard !targets.isEmpty, !isSubmitting else { return }
        isSubmitting = true

        var currentTags: [Int: [Int]] = [:]
        await withTaskGroup(of: (Int, [Int]).self) { group in
            for id in targets {
                group.addTask {
                    let before = (try? await BiliAPI.relationDetail(mid: id))?.tagIDs ?? [-10]
                    return (id, before)
                }
            }
            for await (id, before) in group {
                currentTags[id] = before
            }
        }

        // 按原分组归类，已在目标分组的人跳过。
        var batches: [String: [Int]] = [:]
        var skipped = 0
        for id in targets {
            let before = currentTags[id] ?? [-10]
            guard !before.contains(tag.id) else {
                skipped += 1
                continue
            }
            let key = before.sorted().map(String.init).joined(separator: ",")
            batches[key, default: []].append(id)
        }

        var failed = 0
        for (key, ids) in batches {
            let before = key.split(separator: ",").compactMap { Int($0) }
            let code = try? await BiliAPI.moveUsersToTags(fids: ids,
                                                         beforeTagids: before,
                                                         afterTagids: [tag.id])
            if code != 0 { failed += ids.count }
        }

        isSubmitting = false
        selectedIDs = []
        // 分组人数变化，刷新左侧导航的计数。
        tags = (try? await BiliAPI.followingTags()) ?? tags

        let moved = targets.count - skipped - failed
        if failed > 0 {
            app.showToast("\(failed) 位 UP 主分组设置失败")
        } else if skipped > 0, moved == 0 {
            app.showToast("选中的 UP 主已在「\(tag.displayName)」中")
        } else {
            app.showToast("已把 \(moved) 位 UP 主移动到「\(tag.displayName)」")
        }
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
                    Task { await load(reset: true) }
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
                        Task { await load(reset: false) }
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
                        .onAppear { Task { await load(reset: false) } }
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
                    selectedIDs.remove(user.id)
                } else {
                    selectedIDs.insert(user.id)
                }
            } else {
                // 在主窗口打开该 UP 的空间，列表窗口保持不动，方便继续查看其他人。
                app.navigate(.space(user.id))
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

    private func load(reset: Bool) async {
        if reset {
            isLoading = true
            errorMessage = nil
            page = 1
            users = []
            hasMore = true
            selectedIDs = []
        } else {
            guard !isLoadingMore, hasMore else { return }
            isLoadingMore = true
        }

        do {
            let data: SpaceUserListData
            switch kind {
            case .fans:
                data = try await BiliAPI.spaceFans(mid: mid, page: page)
            case .following:
                data = try await BiliAPI.spaceFollowings(mid: mid, page: page, tagID: selectedTagID)
            }
            let incoming = (data.list ?? []).compactMap { dto -> SpaceUser? in
                guard let id = dto.mid else { return nil }
                return SpaceUser(id: id,
                                 name: dto.uname ?? "",
                                 face: dto.face ?? "",
                                 sign: dto.sign ?? "")
            }
            if reset {
                users = incoming
                total = data.count ?? data.total ?? incoming.count
                page = 2
            } else {
                users += incoming
                total = data.count ?? data.total ?? total
                page += 1
            }
            // 「全部关注」的人数用于左侧分组导航，切换分组后不会被覆盖。
            if selectedTagID == nil {
                allTotal = total
            }
            // 接口未返回总数时，本页满 30 条才认为还有下一页。
            if let count = data.count ?? data.total {
                hasMore = users.count < count
            } else {
                hasMore = incoming.count >= 30
            }
        } catch {
            if reset {
                errorMessage = message(for: error)
            } else {
                hasMore = false
            }
        }

        isLoading = false
        isLoadingMore = false
    }

    private func message(for error: Error) -> String {
        let text = error.localizedDescription
        if text.contains("412") || text.contains("风控") || text.contains("-352") {
            return "接口触发风控，请稍后重试"
        }
        if text.contains("-101") || text.contains("未登录") {
            return "登录后才能查看列表"
        }
        if kind == .following {
            return "无法获取关注列表，对方可能已设置隐私"
        }
        return "加载失败：\(text)"
    }
}
