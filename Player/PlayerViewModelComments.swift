import Foundation
import AVFoundation
import AppKit
import CoreImage

extension PlayerViewModel {

    // MARK: - 弹幕与评论

    func loadDanmaku(cid: Int) async {
        guard let items = try? await BiliClient.shared.fetchDanmaku(cid: cid) else { return }
        danmakuItems = Self.assignLanes(items)
    }

    // MARK: - 评论互动

    /// 当前登录账号的 mid，用于判断评论是否由自己发布。
    var myMid: Int {
        Int(BiliClient.shared.cookieValue("DedeUserID") ?? "") ?? 0
    }

    func isMine(_ reply: Reply) -> Bool {
        guard myMid > 0, let mid = Int(reply.member?.mid ?? "") else { return false }
        return mid == myMid
    }

    /// 列表里是否已经有自己刚发布的那条评论。
    func hasComment(_ message: String) -> Bool {
        comments.contains { isMine($0) && $0.content?.message == message }
    }

    /// 发表评论。返回错误提示，nil 表示成功。
    func postComment(_ text: String) async -> String? {
        guard let aid else { return "当前内容不支持评论" }
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return "评论内容不能为空" }
        isPostingComment = true
        defer { isPostingComment = false }
        do {
            let code = try await BiliAPI.addReply(aid: aid, message: message)
            guard code == 0 else { return Self.commentError(code) }
            // 发布成功后按时间排序，保证自己的评论能立刻出现在列表顶部。
            commentSort = 0
            await loadComments()
            // 服务端索引有延迟，短时间内重试直到自己的评论出现。
            var attempts = 0
            while !hasComment(message), attempts < 3 {
                try? await Task.sleep(nanoseconds: 700_000_000)
                await loadComments()
                attempts += 1
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// 回复某条评论（可以是对楼中楼里某条回复的回复）。返回错误提示，nil 表示成功。
    func reply(to target: Reply, text: String) async -> String? {
        guard let aid, let targetRpid = target.rpid else { return "当前内容不支持回复" }
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return "回复内容不能为空" }
        // 顶层评论的 root 为 0，此时根评论就是它自己。
        let root = target.root.flatMap { $0 > 0 ? $0 : nil } ?? targetRpid
        isPostingComment = true
        defer { isPostingComment = false }
        do {
            let code = try await BiliAPI.addReply(aid: aid, message: message,
                                                  root: root, parent: targetRpid)
            guard code == 0 else { return Self.commentError(code) }
            await loadReplies(root: root)
            // 服务端索引有延迟，短时间内重试直到自己的回复出现。
            var attempts = 0
            while !(replyThreads[root]?.contains { isMine($0) && $0.content?.message == message } ?? false),
                  attempts < 3 {
                try? await Task.sleep(nanoseconds: 700_000_000)
                await loadReplies(root: root)
                attempts += 1
            }
            if let index = comments.firstIndex(where: { $0.rpid == root }) {
                comments[index].rcount = (comments[index].rcount ?? 0) + 1
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// 点赞 / 取消点赞。先本地更新，失败时回滚。返回错误提示，nil 表示成功。
    func toggleLike(_ reply: Reply) async -> String? {
        guard let aid, let rpid = reply.rpid else { return nil }
        let wasLiked = reply.isLiked
        applyLike(rpid: rpid, liked: !wasLiked)
        do {
            let code = try await BiliAPI.likeReply(aid: aid, rpid: rpid, liked: wasLiked)
            guard code == 0 else {
                applyLike(rpid: rpid, liked: wasLiked)
                return Self.commentError(code)
            }
            return nil
        } catch {
            applyLike(rpid: rpid, liked: wasLiked)
            return error.localizedDescription
        }
    }

    func applyLike(rpid: Int, liked: Bool) {
        for index in comments.indices where comments[index].rpid == rpid {
            let before = comments[index].isLiked
            comments[index].action = liked ? 1 : 0
            guard before != liked else { continue }
            comments[index].like = max(0, (comments[index].like ?? 0) + (liked ? 1 : -1))
        }
        for root in replyThreads.keys {
            guard var list = replyThreads[root],
                  let index = list.firstIndex(where: { $0.rpid == rpid }) else { continue }
            let before = list[index].isLiked
            list[index].action = liked ? 1 : 0
            if before != liked {
                list[index].like = max(0, (list[index].like ?? 0) + (liked ? 1 : -1))
            }
            replyThreads[root] = list
        }
    }

    /// 拉取某条评论下的回复（楼中楼）。
    func loadReplies(root: Int) async {
        guard let aid, !loadingThreads.contains(root) else { return }
        loadingThreads.insert(root)
        defer { loadingThreads.remove(root) }
        guard let data = try? await BiliAPI.replyReplies(aid: aid, root: root) else { return }
        replyThreads[root] = data.replies ?? []
    }

    /// 删除自己的评论或回复。`root` 为所属根评论（顶层评论传 nil）。返回错误提示，nil 表示成功。
    func delete(_ reply: Reply, root: Int?) async -> String? {
        guard let aid, let rpid = reply.rpid else { return "无法删除该评论" }
        do {
            let code = try await BiliAPI.deleteReply(aid: aid, rpid: rpid)
            guard code == 0 else { return Self.commentError(code) }
            if let root, root != rpid {
                replyThreads[root]?.removeAll { $0.rpid == rpid }
                if let index = comments.firstIndex(where: { $0.rpid == root }) {
                    comments[index].rcount = max(0, (comments[index].rcount ?? 1) - 1)
                }
            } else {
                comments.removeAll { $0.rpid == rpid }
                replyThreads[rpid] = nil
            }
            repliesCount = max(0, repliesCount - 1)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    static func commentError(_ code: Int) -> String {
        switch code {
        case -101: return "请先登录后再操作"
        case -111, -412: return "触发了风控校验，请稍后再试"
        case -400: return "请求参数有误"
        case 12002: return "评论内容过短"
        case 12009: return "该内容已关闭评论区"
        case 12051: return "操作太频繁，请稍后再试"
        case 12061: return "评论被系统拦截，请修改后重试"
        case 12064: return "不能只发送标点符号"
        default: return "操作失败（\(code)）"
        }
    }

}
