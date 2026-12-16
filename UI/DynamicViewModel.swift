import Foundation

/// 动态页的数据与操作：视图层只负责渲染与转发交互，不再直接请求接口。
@MainActor
final class DynamicViewModel: ObservableObject {
    /// 用于读取当前账号 mid，由视图注入。
    weak var app: AppState?

    private static let seenBaselineKey = "dynamic.seenByMid.v2"

    // MARK: - 状态

    @Published var filter: DynamicFilter = .all
    @Published var items: [DynamicItem] = []
    @Published var offset: String?
    @Published var isLoading = false
    @Published var isLoadingMore = false
    @Published var errorMessage: String?
    @Published var hasMore = true
    @Published var followings: [FollowingUser] = []
    @Published var allFollowings: [FollowingUser] = []
    @Published var lives: [FollowingLiveRoom] = []
    @Published var updatedMids: Set<Int> = []
    /// 有新动态但不在关注首页里的 UP 主，用于补全头像行。
    @Published var updateAuthors: [FollowingUser] = []
    @Published var selectedAuthor: FollowingUser?

    // MARK: - 加载

    func loadSidebar() async {
        if let mid = app?.user?.mid,
           let data = try? await BiliAPI.followings(mid: mid) {
            allFollowings = (data.list ?? []).compactMap { dto in
                guard let mid = dto.mid else { return nil }
                return FollowingUser(id: mid, name: dto.uname ?? "", face: ImageURL.fix(dto.face))
            }
            applyFollowingsOrder()
        }
        if let data = try? await BiliAPI.followingLiveFeed() {
            lives = (data.list ?? []).map { FollowingLiveRoom(dto: $0) }
        }
    }

    func reload() async {
        if let author = selectedAuthor {
            await loadAuthor(author)
            return
        }
        isLoading = true
        errorMessage = nil
        offset = nil
        hasMore = true
        do {
            let data = try await BiliAPI.dynamicFeed(type: filter.rawValue)
            items = data.items ?? []
            offset = data.offset
            hasMore = data.has_more ?? false
            // 未读标记基于「全部动态」计算，切换分类时保留原标记。
            if filter == .all { detectUpdates() }
        } catch {
            items = []
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    func loadMore() async {
        guard !isLoading, !isLoadingMore, hasMore, let offset else { return }
        isLoadingMore = true
        do {
            if let author = selectedAuthor {
                let data = try await BiliAPI.spaceDynamics(mid: author.id, offset: offset)
                guard selectedAuthor?.id == author.id else {
                    isLoadingMore = false
                    return
                }
                items += data.items ?? []
                self.offset = data.offset
                hasMore = data.has_more ?? false
            } else {
                let data = try await BiliAPI.dynamicFeed(type: filter.rawValue, offset: offset)
                items += data.items ?? []
                self.offset = data.offset
                hasMore = data.has_more ?? false
            }
        } catch {
            hasMore = false
        }
        isLoadingMore = false
    }

    func loadAuthor(_ user: FollowingUser) async {
        isLoading = true
        errorMessage = nil
        offset = nil
        hasMore = true
        items = []
        do {
            let data = try await BiliAPI.spaceDynamics(mid: user.id)
            guard selectedAuthor?.id == user.id else { return }
            items = data.items ?? []
            offset = data.offset
            hasMore = data.has_more ?? false
            // 已进入该 UP 的动态列表，把基线推进到最新一条。
            markSeen(mid: user.id)
        } catch {
            guard selectedAuthor?.id == user.id else { return }
            items = []
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    /// 在当前动态页内切换到某个 UP 主的动态，并清除其未读标记。
    func selectAuthor(_ user: FollowingUser) {
        guard selectedAuthor?.id != user.id else { return }
        markSeen(mid: user.id)
        updatedMids.remove(user.id)
        applyFollowingsOrder()
        selectedAuthor = user
        Task { await loadAuthor(user) }
    }

    // MARK: - 未读基线

    /// 对比上次点开该 UP 时记录的最新动态时间，找出有新动态的 UP 主。
    /// 这里只读取基线，真正推进基线在点开该 UP 头像查看其动态时。
    func detectUpdates() {
        let stored = seenMap()
        var latest: [String: Int] = [:]

        for item in items {
            guard let mid = item.modules?.module_author?.mid,
                  let ts = item.modules?.module_author?.pub_ts else { continue }
            latest[String(mid)] = max(latest[String(mid)] ?? 0, ts)
        }

        // 没有基线（从未点开过该 UP）时也视为有更新，直到点开其头像查看动态。
        var updated: Set<Int> = []
        for (midKey, ts) in latest {
            guard let mid = Int(midKey) else { continue }
            if let seen = stored[midKey] {
                if ts > seen { updated.insert(mid) }
            } else {
                updated.insert(mid)
            }
        }
        updatedMids = updated

        // 关注列表只加载了首页（30 个），动态流里的 UP 往往不在其中，
        // 这里用动态作者补全头像行，保证有更新的 UP 一定能显示出来并带标记。
        var seenAuthors = Set<Int>()
        updateAuthors = items.compactMap { item -> FollowingUser? in
            guard let author = item.modules?.module_author,
                  let mid = author.mid, updated.contains(mid),
                  seenAuthors.insert(mid).inserted else { return nil }
            return FollowingUser(id: mid,
                                 name: author.name ?? "UP主",
                                 face: ImageURL.fix(author.face))
        }
        applyFollowingsOrder()
    }

    private func seenMap() -> [String: Int] {
        let raw = UserDefaults.standard.dictionary(forKey: Self.seenBaselineKey) as? [String: NSNumber] ?? [:]
        return raw.mapValues { $0.intValue }
    }

    /// 把当前 feed 中各 UP 的最新动态时间写入基线，作为“已看过”的位置。
    /// 传入 mid 时只推进该 UP 主，用于点击头像的场景。
    func markSeen(mid: Int? = nil) {
        var stored = seenMap()
        for item in items {
            guard let itemMid = item.modules?.module_author?.mid,
                  let ts = item.modules?.module_author?.pub_ts else { continue }
            if let mid, itemMid != mid { continue }
            let key = String(itemMid)
            stored[key] = max(stored[key] ?? 0, ts)
        }
        UserDefaults.standard.set(stored, forKey: Self.seenBaselineKey)
    }

    /// 有新动态的 UP 主排到前面，其余保持关注列表原顺序。
    func applyFollowingsOrder() {
        let updatedIds = Set(updateAuthors.map(\.id))
        followings = updateAuthors + allFollowings.filter { !updatedIds.contains($0.id) }
    }
}
