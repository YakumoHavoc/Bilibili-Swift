import Foundation

/// 动态评论列表的数据与分页逻辑：独立弹窗与动态详情页内嵌共用。
@MainActor
final class DynamicCommentListViewModel: ObservableObject {
    let commentType: Int
    let commentID: String
    let refererID: String

    @Published var replies: [Reply] = []
    @Published var page = 1
    @Published var hasMore = true
    @Published var isLoading = true
    @Published var isLoadingMore = false
    @Published var errorMessage: String?
    /// 已展开的根评论 rpid。
    @Published var expandedThreads: Set<Int> = []
    /// 根评论 rpid → 该评论下的回复列表。
    @Published var replyThreads: [Int: [Reply]] = [:]
    /// 正在加载回复的根评论。
    @Published var loadingThreads: Set<Int> = []
    /// 已加载到第几页回复。
    private var replyPage: [Int: Int] = [:]
    /// 仍有更多回复可加载的根评论。
    private var replyHasMore: Set<Int> = []

    init(commentType: Int, commentID: String, refererID: String) {
        self.commentType = commentType
        self.commentID = commentID
        self.refererID = refererID
    }

    /// 加载评论；首次加载成功时返回评论总数，由调用方写回外部的 `total` 绑定。
    @discardableResult
    func load(reset: Bool) async -> Int? {
        if reset {
            isLoading = true
            errorMessage = nil
            page = 1
            hasMore = true
        } else {
            guard hasMore, !isLoadingMore else { return nil }
            isLoadingMore = true
        }

        var totalCount: Int?
        do {
            let data = try await BiliAPI.dynamicReplies(oid: commentID,
                                                        commentType: commentType,
                                                        refererID: refererID,
                                                        page: page)
            let incoming = data.replies ?? []
            if reset {
                replies = incoming
                totalCount = data.page?.count ?? incoming.count
                page = 2
            } else {
                replies += incoming
                page += 1
            }
            hasMore = incoming.count >= 20
        } catch {
            if reset {
                replies = []
                errorMessage = error.localizedDescription
            } else {
                hasMore = false
            }
        }

        isLoading = false
        isLoadingMore = false
        return totalCount
    }

    // MARK: - 楼中楼回复

    func toggleThread(root: Int) async {
        if expandedThreads.contains(root) {
            expandedThreads.remove(root)
        } else {
            expandedThreads.insert(root)
            if replyThreads[root] == nil {
                await loadReplies(root: root, reset: true)
            }
        }
    }

    func hasMoreReplies(_ root: Int) -> Bool {
        replyHasMore.contains(root)
    }

    func loadReplies(root: Int, reset: Bool) async {
        guard !loadingThreads.contains(root) else { return }
        loadingThreads.insert(root)
        defer { loadingThreads.remove(root) }
        let nextPage = reset ? 1 : (replyPage[root] ?? 1) + 1
        do {
            let data = try await BiliAPI.replyReplies(oid: commentID,
                                                      commentType: commentType,
                                                      root: root,
                                                      refererID: refererID,
                                                      page: nextPage)
            let incoming = data.replies ?? []
            if reset {
                replyThreads[root] = incoming
            } else {
                replyThreads[root, default: []] += incoming
            }
            replyPage[root] = nextPage
            if incoming.count >= 20 {
                replyHasMore.insert(root)
            } else {
                replyHasMore.remove(root)
            }
        } catch {
            if reset { replyThreads[root] = [] }
            replyHasMore.remove(root)
        }
    }

    func loadMoreReplies(root: Int) async {
        await loadReplies(root: root, reset: false)
    }
}
