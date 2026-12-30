import SwiftUI
import AppKit
import UniformTypeIdentifiers

extension PlayerView {

    var commentsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("评论")
                    .font(.ui(15, weight: .semibold))
                    .foregroundStyle(Palette.text1)
                Text(Fmt.count(viewModel.repliesCount))
                    .font(.ui(11))
                    .foregroundStyle(Palette.text3)
                if viewModel.isLoadingComments {
                    ProgressView().controlSize(.mini)
                }
                Spacer()
                sortChip("最热", sort: 2)
                sortChip("最新", sort: 0)
            }

            if BiliClient.shared.isLoggedIn {
                commentComposer
            }

            if viewModel.comments.isEmpty {
                Text(viewModel.isLoadingComments ? "正在加载评论…" : "暂无评论")
                    .font(.ui(12))
                    .foregroundStyle(Palette.text3)
                    .padding(.vertical, 16)
            } else {
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(viewModel.comments) { reply in
                        commentRow(reply, root: reply.rpid, isChild: false)
                    }
                }
            }
        }
    }

    /// 评论输入框：登录后可直接发表评论。
    var commentComposer: some View {
        HStack(alignment: .top, spacing: 8) {
            AvatarView(url: ImageURL.thumb(app.user?.face, width: 64, height: 64), size: 28)
            VStack(alignment: .leading, spacing: 6) {
                TextField("发一条友善的评论", text: $commentDraft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.ui(12))
                    .foregroundStyle(Palette.text1)
                    .lineLimit(1...4)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Palette.bgThin)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                HStack(spacing: 8) {
                    Spacer()
                    Button {
                        submitComment()
                    } label: {
                        Text(viewModel.isPostingComment ? "发布中…" : "发布")
                            .font(.ui(12, weight: .medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 5)
                            .background(canSubmitComment ? Palette.pink : Palette.text3.opacity(0.4))
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSubmitComment)
                }
            }
        }
    }

    var canSubmitComment: Bool {
        !viewModel.isPostingComment
            && !commentDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 评论排序切换按钮。
    func sortChip(_ title: String, sort: Int) -> some View {
        Button {
            Task { await viewModel.setCommentSort(sort) }
        } label: {
            Text(title)
                .font(.ui(11, weight: viewModel.commentSort == sort ? .semibold : .regular))
                .foregroundStyle(viewModel.commentSort == sort ? Palette.text1 : Palette.text3)
        }
        .buttonStyle(.plain)
    }

    /// 评论区点击头像 / 昵称进入该用户主页（成员 mid 在接口里是字符串）。
    func openUserSpace(_ mid: String?) {
        guard let mid, let value = Int(mid), value > 0 else { return }
        app.navigate(.space(value))
    }

    /// 该评论是否为当前视频 UP 主本人发送。
    func isUpComment(_ reply: Reply) -> Bool {
        guard let upMid = viewModel.upMid,
              let midString = reply.member?.mid,
              let mid = Int(midString) else { return false }
        return mid == upMid
    }

    /// 单条评论 / 回复。`isChild` 为真时是楼中楼里的一层。
    /// 楼中楼会递归渲染自身，用 AnyView 打断不透明返回类型的递归推导。
    func commentRow(_ reply: Reply, root: Int?, isChild: Bool) -> AnyView {
        AnyView(HStack(alignment: .top, spacing: 10) {
            AvatarView(url: ImageURL.thumb(reply.member?.avatar, width: 64, height: 64),
                       size: isChild ? 22 : 30)
                .contentShape(Circle())
                .onTapGesture { openUserSpace(reply.member?.mid) }
                .help("进入该用户主页")
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(reply.member?.uname ?? "")
                        .font(.ui(12, weight: .medium))
                        .foregroundStyle(Palette.text2)
                        .contentShape(Rectangle())
                        .onTapGesture { openUserSpace(reply.member?.mid) }
                        .help("进入该用户主页")
                    if isUpComment(reply) {
                        Text("UP")
                            .font(.ui(9, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Palette.pink)
                            .clipShape(RoundedRectangle(cornerRadius: 3))
                    }
                    Text(Fmt.relativeDate(reply.ctime ?? 0))
                        .font(.ui(10))
                        .foregroundStyle(Palette.text3)
                    if let location = reply.location {
                        Text(location)
                            .font(.ui(10))
                            .foregroundStyle(Palette.text3)
                    }
                    if !isChild, viewModel.isMine(reply) {
                        Text("我")
                            .font(.ui(9, weight: .semibold))
                            .foregroundStyle(Palette.pink)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Palette.pink.opacity(0.12))
                            .clipShape(RoundedRectangle(cornerRadius: 3))
                    }
                }
                CommentMessageText(message: reply.content?.message ?? "",
                                   emotes: reply.content?.emote ?? [:],
                                   fontSize: 12,
                                   atUsers: reply.content?.atUsers ?? [:],
                                   onOpenUser: { mid in
                                       app.navigate(.space(mid))
                                   },
                                   onSaveEmote: { token, url in
                                       saveImage(url, suggestedName: ImageSaver.emoteFileName(token))
                                   })

                if let pictures = reply.content?.pictures, !pictures.isEmpty {
                    let urls = pictures.compactMap { ImageURL.fix($0.img_src) }.filter { !$0.isEmpty }
                    if !urls.isEmpty {
                        LazyVGrid(columns: Array(repeating: GridItem(.fixed(92), spacing: 6),
                                                 count: min(3, urls.count)),
                                  alignment: .leading,
                                  spacing: 6) {
                            ForEach(Array(urls.enumerated()), id: \.offset) { index, url in
                                RemoteImage(url: ImageURL.thumb(url, width: 240, height: 240))
                                    .frame(width: 92, height: 92)
                                    .clipShape(RoundedRectangle(cornerRadius: 5))
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        imageViewer = ImageViewerPayload(images: urls, index: index)
                                    }
                                    .contextMenu {
                                        Button("查看大图") {
                                            imageViewer = ImageViewerPayload(images: urls, index: index)
                                        }
                                        Button("存储图片…") {
                                            saveImage(url, suggestedName: ImageSaver.fileName(for: url))
                                        }
                                    }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }

                HStack(spacing: 14) {
                    Button {
                        Task {
                            if let error = await viewModel.toggleLike(reply) {
                                app.showToast(error)
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: reply.isLiked ? "hand.thumbsup.fill" : "hand.thumbsup")
                            Text((reply.like ?? 0) > 0 ? Fmt.count(reply.like ?? 0) : "赞")
                        }
                        .font(.ui(10))
                        .foregroundStyle(reply.isLiked ? Palette.pink : Palette.text3)
                    }
                    .buttonStyle(.plain)

                    Button {
                        replyTargetID = reply.rpid
                        replyDraft = ""
                    } label: {
                        Text("回复")
                            .font(.ui(10))
                            .foregroundStyle(Palette.text3)
                    }
                    .buttonStyle(.plain)

                    if viewModel.isMine(reply) {
                        Button {
                            deleteComment(reply, root: root)
                        } label: {
                            Text("删除")
                                .font(.ui(10))
                                .foregroundStyle(Palette.text3)
                        }
                        .buttonStyle(.plain)
                    }

                    if !isChild, let count = reply.rcount, count > 0, let rootID = reply.rpid {
                        Button {
                            toggleThread(rootID)
                        } label: {
                            HStack(spacing: 3) {
                                Text("\(count) 条回复")
                                Image(systemName: expandedThreads.contains(rootID) ? "chevron.up" : "chevron.down")
                            }
                            .font(.ui(10))
                            .foregroundStyle(Palette.text3)
                        }
                        .buttonStyle(.plain)
                    }
                }

                if replyTargetID == reply.rpid {
                    replyComposer(for: reply)
                }

                if !isChild, let rootID = reply.rpid, expandedThreads.contains(rootID) {
                    threadReplies(rootID)
                }
            }
            Spacer(minLength: 0)
        })
    }

    /// 另存评论图片 / 表情：先下载原图，再弹出保存面板让用户选择存储位置。
    func saveImage(_ urlString: String, suggestedName: String) {
        Task {
            switch await ImageSaver.save(urlString: urlString, suggestedName: suggestedName) {
            case .saved:
                app.showToast("已保存")
            case .failed:
                app.showToast("图片保存失败")
            case .cancelled:
                break
            }
        }
    }

    /// 楼中楼里的内联回复输入框。
    func replyComposer(for reply: Reply) -> some View {
        HStack(spacing: 6) {
            TextField("回复 @\(reply.member?.uname ?? "")", text: $replyDraft)
                .textFieldStyle(.plain)
                .font(.ui(11))
                .foregroundStyle(Palette.text1)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(Palette.bgThin)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .onSubmit { submitReply(to: reply) }
            Button {
                submitReply(to: reply)
            } label: {
                Text(viewModel.isPostingComment ? "发送中…" : "发送")
                    .font(.ui(11, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(replyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? Palette.text3.opacity(0.4) : Palette.pink)
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(viewModel.isPostingComment
                      || replyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button {
                replyTargetID = nil
                replyDraft = ""
            } label: {
                Text("取消")
                    .font(.ui(11))
                    .foregroundStyle(Palette.text3)
            }
            .buttonStyle(.plain)
        }
        .padding(.top, 2)
    }

    /// 展开后的回复列表。
    func threadReplies(_ root: Int) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if viewModel.loadingThreads.contains(root) {
                ProgressView().controlSize(.mini)
            }
            ForEach(viewModel.replyThreads[root] ?? []) { child in
                commentRow(child, root: root, isChild: true)
            }
        }
        .padding(.leading, 6)
        .padding(.top, 2)
    }

    func submitComment() {
        let text = commentDraft
        Task {
            if let error = await viewModel.postComment(text) {
                app.showToast(error)
            } else {
                commentDraft = ""
                app.showToast("评论已发布")
            }
        }
    }

    func submitReply(to reply: Reply) {
        let text = replyDraft
        Task {
            if let error = await viewModel.reply(to: reply, text: text) {
                app.showToast(error)
            } else {
                replyDraft = ""
                replyTargetID = nil
                if let root = reply.root.flatMap({ $0 > 0 ? $0 : nil }) ?? reply.rpid {
                    expandedThreads.insert(root)
                }
                app.showToast("回复已发布")
            }
        }
    }

    func toggleThread(_ root: Int) {
        if expandedThreads.contains(root) {
            expandedThreads.remove(root)
        } else {
            expandedThreads.insert(root)
            Task { await viewModel.loadReplies(root: root) }
        }
    }

    func deleteComment(_ reply: Reply, root: Int?) {
        Task {
            if let error = await viewModel.delete(reply, root: root) {
                app.showToast(error)
            } else {
                app.showToast("已删除")
            }
        }
    }

}
