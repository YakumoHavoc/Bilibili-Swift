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
}
