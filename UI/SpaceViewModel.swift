import Foundation

/// UP 主空间页的数据与操作：视图层只负责渲染与转发交互，不再直接请求接口。
@MainActor
final class SpaceViewModel: ObservableObject {
    let mid: Int
    /// 用于 toast 与「是否自己的空间」判断，由视图注入。
    weak var app: AppState?

    init(mid: Int) {
        self.mid = mid
    }

    // MARK: - 主页（投稿）

    @Published var info: SpaceInfoData?
    /// 账号已注销：用户信息接口返回 -404，但历史投稿仍可浏览。
    @Published var isAccountDeleted = false
    /// 粉丝数 / 关注数（来自关系统计接口）。
    @Published var relation: RelationStatData?
    /// 与当前 UP 主的关注关系（是否已关注、所在分组）。
    @Published var relationDetail: RelationDetail?
    @Published var followTags: [FollowingTag] = []
    @Published var videos: [VideoCard] = []
    @Published var page = 1
    @Published var total = 0
    @Published var isLoading = false
    @Published var isLoadingMore = false
    @Published var errorMessage: String?

    // MARK: - 动态

    @Published var dynamics: [DynamicItem] = []
    @Published var dynamicOffset: String?
    @Published var hasMoreDynamics = true
    @Published var isLoadingDynamics = false
    @Published var isLoadingMoreDynamics = false
    @Published var dynamicError: String?

    // MARK: - 合集和系列

    @Published var collections: [SpaceCollection] = []
    @Published var collectionPage = 1
    @Published var collectionTotal = 0
    @Published var isLoadingCollections = false
    @Published var isLoadingMoreCollections = false
    @Published var collectionError: String?

    // MARK: - 派生状态

    var hasMore: Bool { videos.count < total }
    /// 展示用昵称：已注销账号的身份信息拿不到，统一显示「账号已注销」。
    var displayName: String {
        info?.name ?? (isAccountDeleted ? "账号已注销" : "UP主")
    }
    var fansCount: Int { relation?.follower ?? info?.fans ?? 0 }
    var followingCount: Int { relation?.following ?? info?.attention ?? 0 }
    var isFollowing: Bool { relationDetail?.isFollowing ?? false }
    var isBlocked: Bool { relationDetail?.isBlocked ?? false }

    func reset() {
        info = nil
        isAccountDeleted = false
        relation = nil
        relationDetail = nil
        followTags = []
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

    // MARK: - 加载

    func reload() async {
        isLoading = true
        errorMessage = nil
        isAccountDeleted = false

        // 空间信息与投稿列表分开请求：已注销账号的信息接口会返回 -404，
        // 但历史投稿列表仍可访问，不能因为信息接口失败就整页报错。
        async let infoTask = BiliAPI.spaceInfo(mid: mid)
        async let videoTask = BiliAPI.spaceVideos(mid: mid, page: 1)

        let loadedInfo = try? await infoTask
        info = loadedInfo

        do {
            let data = try await videoTask
            videos = (data.list?.vlist ?? []).map { map($0, name: loadedInfo?.name ?? "") }
            total = data.page?.count ?? videos.count
            page = 2
            if loadedInfo == nil { isAccountDeleted = true }
        } catch {
            if loadedInfo == nil {
                isAccountDeleted = true
                errorMessage = "账号已注销，未找到可查看的投稿"
            } else {
                errorMessage = error.localizedDescription
            }
        }

        // 粉丝数 / 关注数来自独立的关系统计接口，失败时保留 0。
        relation = try? await BiliAPI.relationStat(mid: mid)

        // 关注状态只在自己的空间以外查询，未登录时接口会报错，忽略即可。
        if mid != app?.user?.mid {
            relationDetail = try? await BiliAPI.relationDetail(mid: mid)
        }

        // 合集数量只用于页签计数，失败不影响主页内容。
        let collectionData = try? await BiliAPI.spaceCollections(mid: mid, page: 1)
        if let lists = collectionData?.items_lists {
            collections = (lists.seasons_list ?? []) + (lists.series_list ?? [])
            collectionTotal = lists.page?.total ?? collections.count
            collectionPage = 2
        }
        isLoading = false
    }

    func loadMore() async {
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

    func loadDynamicsIfNeeded() async {
        guard dynamics.isEmpty, !isLoadingDynamics else { return }
        await loadDynamics()
    }

    func loadDynamics() async {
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

    func loadMoreDynamics() async {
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

    func loadCollectionsIfNeeded() async {
        guard collections.isEmpty, !isLoadingCollections else { return }
        await loadCollections()
    }

    func loadCollections() async {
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

    func loadMoreCollections() async {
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

    func map(_ dto: SpaceVideoDTO, name: String) -> VideoCard {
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
                  pubdate: dto.created ?? 0,
                  isCharge: dto.is_charging_arc == true
                      || dto.elec_arc_type == 1
                      || !(dto.elec_arc_badge ?? "").isEmpty
                      || dto.is_pay == 1)
    }

    // MARK: - 关注 / 拉黑 / 分组

    enum FollowOutcome {
        case needLogin
        case openTags
        case none
    }

    /// 关注按钮点击：未关注时关注并提示接着选分组，已关注时直接打开分组面板。
    func follow() async -> FollowOutcome {
        guard BiliClient.shared.isLoggedIn else { return .needLogin }
        guard !isFollowing else { return .openTags }
        do {
            let code = try await BiliAPI.modifyRelation(mid: mid, follow: true)
            guard code == 0 else {
                app?.showToast("关注失败（\(code)）")
                return .none
            }
            relationDetail = try? await BiliAPI.relationDetail(mid: mid)
            relation = try? await BiliAPI.relationStat(mid: mid)
            app?.showToast("已关注")
            // 关注成功后直接弹出分组面板，便于马上归类。
            return .openTags
        } catch {
            app?.showToast("关注失败：\(error.localizedDescription)")
            return .none
        }
    }

    /// 拉黑 / 取消拉黑。
    func toggleBlock() async -> Bool {
        guard BiliClient.shared.isLoggedIn else { return false }
        let blocking = !isBlocked
        do {
            let code = try await BiliAPI.blockUser(mid: mid, block: blocking)
            guard code == 0 else {
                app?.showToast("操作失败（\(code)）")
                return true
            }
            relationDetail = try? await BiliAPI.relationDetail(mid: mid)
            app?.showToast(blocking ? "已拉黑" : "已取消拉黑")
        } catch {
            app?.showToast("操作失败：\(error.localizedDescription)")
        }
        return true
    }

    func loadFollowTags() async {
        if followTags.isEmpty {
            followTags = (try? await BiliAPI.followingTags()) ?? []
        }
        if relationDetail == nil {
            relationDetail = try? await BiliAPI.relationDetail(mid: mid)
        }
    }

    /// 保存多个关注分组：selected 为空时归回默认（全部关注）分组，其余情况可同时属于多个分组。
    func saveTagSelection(_ selected: Set<Int>) async {
        guard app != nil else { return }
        // 以服务端最新分组为准，避免用过期状态当「原分组」导致参数错误。
        let latest = try? await BiliAPI.relationDetail(mid: mid)
        let before = latest?.tagIDs ?? relationDetail?.tagIDs ?? [-10]
        let currentCustom = Set(before.filter { $0 != 0 && $0 != -10 })
        if currentCustom == selected {
            relationDetail = latest ?? relationDetail
            return
        }
        let after = selected.isEmpty ? [-10] : selected.sorted()
        do {
            let code = try await BiliAPI.moveUsersToTags(fids: [mid],
                                                        beforeTagids: before,
                                                        afterTagids: after)
            guard code == 0 else {
                app?.showToast("分组设置失败（\(code)）")
                return
            }
            relationDetail = try? await BiliAPI.relationDetail(mid: mid)
            followTags = (try? await BiliAPI.followingTags()) ?? followTags
            app?.showToast(selected.isEmpty ? "已归入全部关注" : "分组设置成功")
        } catch {
            app?.showToast("分组设置失败：\(error.localizedDescription)")
        }
    }

    func unfollow() async {
        guard app != nil else { return }
        do {
            let code = try await BiliAPI.modifyRelation(mid: mid, follow: false)
            guard code == 0 else {
                app?.showToast("取消关注失败（\(code)）")
                return
            }
            relationDetail = try? await BiliAPI.relationDetail(mid: mid)
            relation = try? await BiliAPI.relationStat(mid: mid)
            app?.showToast("已取消关注")
        } catch {
            app?.showToast("取消关注失败：\(error.localizedDescription)")
        }
    }
}
