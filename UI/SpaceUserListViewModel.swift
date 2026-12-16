import Foundation

/// 粉丝 / 关注列表窗口的数据与操作：视图层只负责渲染与转发交互。
@MainActor
final class SpaceUserListViewModel: ObservableObject {
    let mid: Int
    /// 用于 toast 与「是否自己的账号」判断，由视图注入。
    weak var app: AppState?
    /// 当前列表类型（粉丝 / 关注），由窗口的 kind 绑定同步。
    var kind: SpaceUserListKind = .following

    @Published var users: [SpaceUser] = []
    @Published var total = 0
    @Published var page = 1
    @Published var isLoading = false
    @Published var isLoadingMore = false
    @Published var hasMore = true
    @Published var errorMessage: String?

    /// 关注分组（仅自己的关注列表加载）。
    @Published var tags: [FollowingTag] = []
    /// 全部关注的分组人数，切换分组后仍能在左侧显示。
    @Published var allTotal = 0
    /// 当前选中的关注分组，nil 表示「全部关注」。
    @Published var selectedTagID: Int?

    /// 管理模式：批量取关 / 批量分配分组。
    @Published var managing = false
    @Published var selectedIDs: Set<Int> = []
    @Published var isSubmitting = false

    init(mid: Int) {
        self.mid = mid
    }

    /// 只有自己账号的关注列表才允许管理（别人的关注列表不能改）。
    var canManage: Bool {
        kind == .following && BiliClient.shared.isLoggedIn && mid == app?.user?.mid
    }

    // MARK: - 切换列表类型 / 分组

    /// 粉丝 / 关注切换时清掉上一份列表的筛选与管理状态。
    func resetForKindChange() {
        managing = false
        selectedIDs = []
        selectedTagID = nil
        tags = []
        allTotal = 0
    }

    /// 点击左侧分组：清空已选并按该分组重新加载。
    func selectTag(_ tagID: Int?) async {
        guard selectedTagID != tagID else { return }
        selectedTagID = tagID
        selectedIDs = []
        await load(reset: true)
    }

    // MARK: - 分组管理

    /// 进入 / 退出管理模式；进入时刷新分组列表供分配使用。
    func toggleManaging() {
        managing.toggle()
        selectedIDs = []
        guard managing else { return }
        Task { await refreshTags() }
    }

    /// 加载关注分组（仅自己的关注列表需要）。
    func loadTags() async {
        guard canManage, tags.isEmpty else { return }
        tags = (try? await BiliAPI.followingTags()) ?? []
    }

    private func refreshTags() async {
        tags = (try? await BiliAPI.followingTags()) ?? tags
    }

    // MARK: - 加载

    func load(reset: Bool) async {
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

        // 记录本次请求对应的筛选条件，返回时若已切换则丢弃过期结果。
        let requestKind = kind
        let requestTag = selectedTagID
        let requestPage = page

        do {
            let data: SpaceUserListData
            switch requestKind {
            case .fans:
                data = try await BiliAPI.spaceFans(mid: mid, page: requestPage)
            case .following:
                if let tagID = requestTag {
                    // 关注列表接口不支持按分组过滤，分组成员单独走分组接口。
                    data = try await BiliAPI.followingsInTag(mid: mid,
                                                             tagID: tagID,
                                                             page: requestPage)
                } else {
                    data = try await BiliAPI.spaceFollowings(mid: mid, page: requestPage)
                }
            }

            guard requestKind == kind, requestTag == selectedTagID, requestPage == page else {
                return
            }

            let incoming = (data.list ?? []).compactMap { dto -> SpaceUser? in
                guard let id = dto.mid else { return nil }
                return SpaceUser(id: id,
                                 name: dto.uname ?? "",
                                 face: dto.face ?? "",
                                 sign: dto.sign ?? "")
            }
            // 分组接口不返回总数，用分组导航里的人数补上，避免只显示当前页条数。
            let tagCount = requestTag.flatMap { id in
                tags.first(where: { $0.id == id })?.count
            }
            let reportedTotal = data.count ?? data.total ?? tagCount

            if reset {
                users = incoming
                total = reportedTotal ?? incoming.count
                page = 2
            } else {
                users += incoming
                total = reportedTotal ?? total
                page += 1
            }
            // 「全部关注」的人数用于左侧分组导航，切换分组后不会被覆盖。
            if requestTag == nil {
                allTotal = total
            }
            // 接口未返回总数时，本页满 30 条才认为还有下一页。
            if let count = reportedTotal {
                hasMore = users.count < count
            } else {
                hasMore = incoming.count >= 30
            }
        } catch {
            // 已切换筛选条件时丢弃过期请求的错误，避免覆盖新列表的状态。
            guard requestKind == kind, requestTag == selectedTagID, requestPage == page else {
                return
            }
            if reset {
                errorMessage = message(for: error, kind: requestKind)
            } else {
                hasMore = false
            }
        }

        isLoading = false
        isLoadingMore = false
    }

    // MARK: - 批量操作

    /// 批量取消关注：逐个调用取关接口，只把成功的从列表移除，失败的提示用户。
    func batchUnfollow() async {
        let targets = Array(selectedIDs)
        guard !targets.isEmpty, !isSubmitting else { return }
        isSubmitting = true
        var succeededIDs: Set<Int> = []
        for id in targets {
            if let code = try? await BiliAPI.modifyRelation(mid: id, follow: false), code == 0 {
                succeededIDs.insert(id)
            }
        }
        let succeeded = succeededIDs.count
        let failed = targets.count - succeeded
        users.removeAll { succeededIDs.contains($0.id) }
        total = max(0, total - succeeded)
        allTotal = max(0, allTotal - succeeded)
        selectedIDs = failed > 0 ? selectedIDs.subtracting(succeededIDs) : []
        isSubmitting = false
        // 分组人数随取关变化，重新拉一次分组列表。
        await refreshTags()
        app?.showToast(failed > 0
                       ? "已取消关注 \(succeeded) 位 UP 主，\(failed) 位失败"
                       : "已取消关注 \(succeeded) 位 UP 主")
    }

    /// 批量分配分组：先查出每人当前所在分组，再按「原分组 → 目标分组」批量移动。
    /// 直接传一堆无关分组 id 会被服务端判为参数错误（-400），已经在该分组的人也会失败。
    func batchMove(to tag: FollowingTag) async {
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
        // 分组人数变化，刷新左侧导航的计数；当前正按分组筛选时列表内容也会变化，需要重新拉取。
        await refreshTags()
        await load(reset: true)

        let moved = targets.count - skipped - failed
        if failed > 0 {
            app?.showToast("\(failed) 位 UP 主分组设置失败")
        } else if skipped > 0, moved == 0 {
            app?.showToast("选中的 UP 主已在「\(tag.displayName)」中")
        } else {
            app?.showToast("已把 \(moved) 位 UP 主移动到「\(tag.displayName)」")
        }
    }

    // MARK: - 错误提示

    private func message(for error: Error, kind: SpaceUserListKind) -> String {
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
