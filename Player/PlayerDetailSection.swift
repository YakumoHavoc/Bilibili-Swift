import SwiftUI
import AppKit
import UniformTypeIdentifiers

extension PlayerView {

    // MARK: - 详情

    var detailPanel: some View {
        ScrollViewReader { scrollProxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(viewModel.title)
                    .font(.ui(20, weight: .semibold))
                    .foregroundStyle(Palette.text1)
                    .textSelection(.enabled)

                HStack(spacing: 16) {
                    Label("\(Fmt.count(viewModel.views)) 播放", systemImage: "play.rectangle")
                    Label("\(Fmt.count(viewModel.danmakuCount)) 弹幕", systemImage: "text.bubble")
                    if viewModel.pubdate > 0 {
                        Label(Fmt.fullDate(viewModel.pubdate), systemImage: "calendar")
                    }
                }
                .font(.ui(11))
                .foregroundStyle(Palette.text3)

                if viewModel.isChargeExclusive, !viewModel.isLive {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "bolt.fill")
                            .font(.ui(13, weight: .semibold))
                            .foregroundStyle(Palette.gold)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(viewModel.chargeTitle.isEmpty ? "该视频为充电专属视频" : viewModel.chargeTitle)
                                .font(.ui(12, weight: .semibold))
                                .foregroundStyle(Palette.text1)
                            if !viewModel.chargeSubTitle.isEmpty {
                                Text(viewModel.chargeSubTitle)
                                    .font(.ui(11))
                                    .foregroundStyle(Palette.text2)
                            } else if viewModel.isChargeUnlocked {
                                Text("已解锁，可完整观看")
                                    .font(.ui(11))
                                    .foregroundStyle(Palette.text2)
                            }
                        }
                        Spacer(minLength: 8)
                        Button {
                            openInBrowser()
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "bolt.fill")
                                    .font(.ui(10, weight: .bold))
                                Text("充电专属")
                                    .font(.ui(10, weight: .semibold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Palette.gold)
                            .clipShape(RoundedRectangle(cornerRadius: 5))
                        }
                        .buttonStyle(.plain)
                        .help("在浏览器中打开视频页面")
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Palette.gold.opacity(0.1))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }

                if !viewModel.isLive {
                    HStack(spacing: 10) {
                        AvatarView(url: ImageURL.thumb(viewModel.upFace, width: 96, height: 96), size: 38)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(viewModel.upName.isEmpty ? "哔哩哔哩" : viewModel.upName)
                                .font(.ui(13, weight: .medium))
                                .foregroundStyle(Palette.text1)
                            if let mid = viewModel.upMid {
                                Text(verbatim: "UID \(mid)")
                                    .font(.ui(11))
                                    .foregroundStyle(Palette.text3)
                            }
                            if !viewModel.upLocation.isEmpty {
                                Text(viewModel.upLocation)
                                    .font(.ui(11))
                                    .foregroundStyle(Palette.text3)
                            }
                        }
                        Spacer()
                        if let mid = viewModel.upMid {
                            Button {
                                app.navigate(.space(mid))
                            } label: {
                                Text("UP 主空间")
                                    .font(.ui(12))
                                    .foregroundStyle(Palette.pink)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 6)
                                    .background(Palette.pink.opacity(0.1))
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if viewModel.pages.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(Array(viewModel.pages.enumerated()), id: \.element.id) { index, page in
                                Button {
                                    Task { await viewModel.playPage(index: index) }
                                } label: {
                                    Text("P\(index + 1) \(page.part ?? "")")
                                        .font(.ui(11))
                                        .foregroundStyle(index == viewModel.currentPageIndex ? Palette.pink : Palette.text2)
                                        .lineLimit(1)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(index == viewModel.currentPageIndex ? Palette.pink.opacity(0.12) : Palette.bgThin)
                                        .clipShape(RoundedRectangle(cornerRadius: 5))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                if !viewModel.seasonEpisodes.isEmpty {
                    seasonSection
                } else if !viewModel.isLive, !viewModel.isRecordingPlayback {
                    videoActionsRow
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Palette.bgThin)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }

                if !viewModel.desc.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(viewModel.desc)
                            .font(.ui(12))
                            .foregroundStyle(Palette.text2)
                            .lineSpacing(3)
                            .lineLimit(showFullDescription ? nil : 4)
                            .textSelection(.enabled)
                        Button(showFullDescription ? "收起" : "展开更多") {
                            showFullDescription.toggle()
                        }
                        .font(.ui(11))
                        .buttonStyle(.plain)
                        .foregroundStyle(Palette.text3)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Palette.bgThin)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }

                if viewModel.isLive {
                    HStack(spacing: 8) {
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .foregroundStyle(Palette.pink)
                        Text("正在直播中，弹幕与评论请在网页端查看")
                            .font(.ui(12))
                            .foregroundStyle(Palette.text2)
                    }
                    .padding(12)
                    .background(Palette.bgThin)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                } else {
                    Divider().overlay(Palette.line)
                    commentsSection
                }
            }
            .padding(24)
            .id("detailTop")
            .background(ScrollOffsetObserver { offset in
                // 只关心收起播放区所需的距离；超过后不再更新，避免滚动评论时无谓地重绘整个页面。
                let clamped = min(offset, Self.collapseDistance)
                if abs(clamped - detailScrollOffset) >= 1 {
                    detailScrollOffset = clamped
                }
            })
        }
        .onChange(of: scrollToTopToken) { _, _ in
            withAnimation(.easeInOut(duration: 0.28)) {
                scrollProxy.scrollTo("detailTop", anchor: .top)
            }
        }
        }
        .background(Palette.bg)
    }

    /// 用默认浏览器打开当前视频页面。
    func openInBrowser() {
        let id = viewModel.bvid ?? viewModel.aid.map { "av\($0)" } ?? ""
        guard !id.isEmpty, let url = URL(string: "https://www.bilibili.com/video/\(id)") else { return }
        NSWorkspace.shared.open(url)
    }

    /// 当前视频在合集中的位置（从 1 开始），不在合集内为 0。
    var currentSeasonIndex: Int {
        guard let aid = viewModel.currentSeasonAid,
              let index = viewModel.seasonEpisodes.firstIndex(where: { $0.aid == aid }) else { return 0 }
        return index + 1
    }

    /// 合集：左侧视频信息与互动按钮，右侧合集内视频列表。
    var seasonSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(viewModel.seasonTitle.isEmpty ? "合集" : viewModel.seasonTitle)
                    .font(.ui(14, weight: .semibold))
                    .foregroundStyle(Palette.text1)
                    .lineLimit(1)
                Text("(\(currentSeasonIndex)/\(viewModel.seasonEpisodes.count))")
                    .font(.ui(11))
                    .foregroundStyle(Palette.text3)
                Spacer()
                if viewModel.seasonViews > 0 {
                    Label("\(Fmt.count(viewModel.seasonViews)) 播放", systemImage: "play.rectangle")
                        .font(.ui(10))
                        .foregroundStyle(Palette.text3)
                }
            }

            HStack(alignment: .top, spacing: 14) {
                seasonInfoPane
                    .frame(maxWidth: .infinity, alignment: .leading)

                Rectangle()
                    .fill(Palette.line)
                    .frame(width: 1)
                    .frame(maxHeight: 250)

                seasonListPane
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(12)
        .background(Palette.bgThin)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    /// 左半：封面、标题、UP 主、数据与互动按钮。
    var seasonInfoPane: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                RemoteImage(url: viewModel.cover)
                    .frame(width: 120, height: 72)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 5) {
                    Text(viewModel.title)
                        .font(.ui(12, weight: .medium))
                        .foregroundStyle(Palette.text1)
                        .lineLimit(2)
                    Text(viewModel.upName)
                        .font(.ui(11))
                        .foregroundStyle(Palette.text3)
                    HStack(spacing: 10) {
                        statLabel("play.rectangle", Fmt.count(viewModel.views))
                        statLabel("text.bubble", Fmt.count(viewModel.danmakuCount))
                        statLabel("hand.thumbsup", Fmt.count(viewModel.likeCount))
                    }
                }
            }

            videoActionsRow
        }
    }

    /// 点赞 / 投币 / 收藏 / 转发，合集与非合集视频通用。
    /// 窗口较窄时退回只显示图标的紧凑样式，避免文字被压成竖排。
    var videoActionsRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
            actionButton(icon: viewModel.isLiked ? "hand.thumbsup.fill" : "hand.thumbsup",
                         count: viewModel.likeCount,
                         active: viewModel.isLiked) {
                guard requireLogin() else { return }
                Task {
                    if let error = await viewModel.toggleLike() { app.showToast(error) }
                }
            }
            actionButton(icon: "bitcoinsign.circle",
                         count: viewModel.coinCount,
                         active: viewModel.coinsGiven > 0) {
                guard requireLogin() else { return }
                Task {
                    if let error = await viewModel.addCoin() { app.showToast(error) }
                }
            }
            actionButton(icon: viewModel.isFavorited ? "star.fill" : "star",
                         count: viewModel.favoriteCount,
                         active: viewModel.isFavorited) {
                guard requireLogin() else { return }
                showFavoritePicker = true
            }
            .popover(isPresented: $showFavoritePicker, arrowEdge: .top) {
                FavoriteFolderPicker(viewModel: viewModel, isPresented: $showFavoritePicker)
                    .environmentObject(app)
            }
            ShareLink(item: viewModel.shareText) {
                HStack(spacing: 4) {
                    Image(systemName: "arrowshape.turn.up.right")
                        .font(.ui(12, weight: .medium))
                    Text("转发")
                        .font(.ui(11))
                        .lineLimit(1)
                        .fixedSize()
                }
                .foregroundStyle(Palette.text2)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Palette.bg)
                .clipShape(Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("转发给朋友")

            feedbackMenu {
                HStack(spacing: 4) {
                    Image(systemName: "ellipsis")
                        .font(.ui(12, weight: .medium))
                    Text("更多")
                        .font(.ui(11))
                        .lineLimit(1)
                        .fixedSize()
                }
                .foregroundStyle(Palette.text2)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Palette.bg)
                .clipShape(Capsule())
                .contentShape(Capsule())
            }
            }
            .fixedSize(horizontal: true, vertical: false)

            HStack(spacing: 8) {
                compactActionButton(icon: viewModel.isLiked ? "hand.thumbsup.fill" : "hand.thumbsup",
                                    active: viewModel.isLiked) {
                    guard requireLogin() else { return }
                    Task {
                        if let error = await viewModel.toggleLike() { app.showToast(error) }
                    }
                }
                compactActionButton(icon: "bitcoinsign.circle", active: viewModel.coinsGiven > 0) {
                    guard requireLogin() else { return }
                    Task {
                        if let error = await viewModel.addCoin() { app.showToast(error) }
                    }
                }
                compactActionButton(icon: viewModel.isFavorited ? "star.fill" : "star",
                                    active: viewModel.isFavorited) {
                    guard requireLogin() else { return }
                    showFavoritePicker = true
                }
                .popover(isPresented: $showFavoritePicker, arrowEdge: .top) {
                    FavoriteFolderPicker(viewModel: viewModel, isPresented: $showFavoritePicker)
                        .environmentObject(app)
                }
                ShareLink(item: viewModel.shareText) {
                    compactIcon("arrowshape.turn.up.right", active: false)
                }
                .buttonStyle(.plain)
                .help("转发给朋友")

                feedbackMenu {
                    compactIcon("ellipsis", active: false)
                }
            }
        }
    }

    /// 「内容不感兴趣 / 不想看此 UP 主」反馈菜单。
    func feedbackMenu<Label: View>(@ViewBuilder label: () -> Label) -> some View {
        Menu {
            Button("内容不感兴趣") { reportFeedback(upOnly: false) }
            Button("不想看此 UP 主") { reportFeedback(upOnly: true) }
        } label: {
            label()
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("减少类似内容的推荐")
    }

    func reportFeedback(upOnly: Bool) {
        guard requireLogin() else { return }
        guard let aid = viewModel.currentAid else {
            app.showToast("无法获取该视频信息")
            return
        }
        Task {
            await app.reportDislike(aid: aid,
                                    upMid: viewModel.upMid,
                                    videoID: viewModel.currentVideoID,
                                    upOnly: upOnly)
        }
    }

    func compactActionButton(icon: String, active: Bool,
                                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            compactIcon(icon, active: active)
        }
        .buttonStyle(.plain)
    }

    func compactIcon(_ icon: String, active: Bool) -> some View {
        Image(systemName: icon)
            .font(.ui(12, weight: .medium))
            .foregroundStyle(active ? Palette.pink : Palette.text2)
            .frame(width: 32, height: 26)
            .background(active ? Palette.pink.opacity(0.12) : Palette.bg)
            .clipShape(Capsule())
            .contentShape(Capsule())
    }

    /// 右半：合集内视频列表。
    var seasonListPane: some View {
        ScrollView {
            VStack(spacing: 2) {
                ForEach(Array(viewModel.seasonEpisodes.enumerated()), id: \.offset) { index, episode in
                    seasonRow(episode, index: index)
                }
            }
        }
        .frame(maxHeight: 250)
    }

    func statLabel(_ icon: String, _ text: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: icon)
                .font(.ui(9))
            Text(text)
                .font(.ui(10))
        }
        .foregroundStyle(Palette.text3)
    }

    func actionButton(icon: String, count: Int?, active: Bool,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.ui(12, weight: .medium))
                if let count {
                    Text(Fmt.count(count))
                        .font(.ui(11))
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .foregroundStyle(active ? Palette.pink : Palette.text2)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(active ? Palette.pink.opacity(0.12) : Palette.bg)
            .clipShape(Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    func requireLogin() -> Bool {
        guard BiliClient.shared.isLoggedIn else {
            app.showLogin = true
            return false
        }
        return true
    }

    func seasonRow(_ episode: UgcEpisode, index: Int) -> some View {
        let isCurrent = episode.aid == viewModel.currentSeasonAid
        return Button {
            Task { await viewModel.playSeasonEpisode(episode) }
        } label: {
            HStack(spacing: 8) {
                if isCurrent {
                    Image(systemName: "waveform")
                        .font(.ui(10))
                        .foregroundStyle(Palette.pink)
                }
                Text(episode.title ?? episode.arc?.title ?? "第 \(index + 1) 集")
                    .font(.ui(12, weight: isCurrent ? .medium : .regular))
                    .foregroundStyle(isCurrent ? Palette.pink : Palette.text2)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(Fmt.duration(episode.arc?.duration ?? episode.page?.duration ?? 0))
                    .font(.ui(11))
                    .foregroundStyle(Palette.text3)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isCurrent ? Palette.pink.opacity(0.1) : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

}
