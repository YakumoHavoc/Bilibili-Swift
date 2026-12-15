import SwiftUI

struct MineView: View {
    @EnvironmentObject private var app: AppState
    let initialTab: MineTab

    @State private var tab: MineTab
    @State private var historyItems: [HistoryCard] = []
    @State private var watchLater: [VideoCard] = []
    @State private var historyCursor: HistoryCursor?
    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var errorMessage: String?

    init(initialTab: MineTab) {
        self.initialTab = initialTab
        _tab = State(initialValue: initialTab)
    }

    var body: some View {
        Group {
            if !BiliClient.shared.isLoggedIn {
                LoginPromptView(title: "登录后查看历史记录、收藏和稍后再看") {
                    app.showLogin = true
                }
                .background(Palette.bg)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        PageHeader(title: "我的", subtitle: app.user?.name ?? "") {
                            PlainIconButton(systemName: "arrow.clockwise", action: {
                                Task { await refreshCurrentTab() }
                            }, help: "刷新")
                        }
                        .padding(.bottom, 2)

                        HStack(spacing: 6) {
                            ForEach(MineTab.allCases) { item in
                                PillTabButton(title: item.title, selected: tab == item) {
                                    tab = item
                                }
                            }
                        }
                        .padding(.bottom, 6)

                        content
                    }
                    .padding(Metrics.contentPadding)
                }
                .background(Palette.bg)
            }
        }
        .task(id: tab) { await loadTab(tab) }
        .onChange(of: app.user?.mid) { _, _ in
            if BiliClient.shared.isLoggedIn {
                Task { await refreshCurrentTab() }
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if isLoading {
            LoadingStateView()
        } else if let errorMessage {
            ErrorStateView(message: errorMessage) { Task { await refreshCurrentTab() } }
        } else {
            switch tab {
            case .history:
                historyContent
            case .watchLater:
                watchLaterContent
            }
        }
    }

    // MARK: - 历史

    @ViewBuilder
    private var historyContent: some View {
        if historyItems.isEmpty {
            emptyText("暂无观看历史")
        } else {
            // 与首页一致的网格布局。
            VideoGrid(videos: historyItems.map(historyCard),
                      openUp: { mid in app.navigate(.space(mid)) },
                      onOpen: { video in app.play(video: video) })
            if isLoadingMore {
                ProgressView().controlSize(.small).padding(18)
            } else if historyCursor != nil {
                Color.clear.frame(height: 2).onAppear { Task { await loadMoreHistory() } }
            }
        }
    }

    private func historyCard(_ item: HistoryCard) -> VideoCard {
        VideoCard(id: item.bvid ?? "av\(item.id)",
                  bvid: item.bvid,
                  cid: item.cid,
                  title: item.title,
                  cover: item.cover,
                  duration: item.duration,
                  upName: item.upName,
                  upMid: item.upMid,
                  views: 0,
                  pubdate: item.viewAt,
                  watchProgress: item.progress)
    }

    // MARK: - 稍后再看

    @ViewBuilder
    private var watchLaterContent: some View {
        if watchLater.isEmpty {
            emptyText("暂无稍后再看的视频")
        } else {
            VideoGrid(videos: watchLater,
                      openUp: { mid in app.navigate(.space(mid)) },
                      onOpen: { video in app.play(video: video) })
        }
    }

    private func emptyText(_ text: String) -> some View {
        Text(text)
            .font(.ui(13))
            .foregroundStyle(Palette.text3)
            .frame(maxWidth: .infinity)
            .padding(60)
    }

    // MARK: - 加载

    private func loadTab(_ target: MineTab) async {
        guard BiliClient.shared.isLoggedIn else { return }
        switch target {
        case .history:
            if historyItems.isEmpty { await loadHistory(reset: true) }
        case .watchLater:
            // 每次进入都重新拉取，保证刚添加的视频能出现在列表里。
            await loadWatchLater()
        }
    }

    private func refreshCurrentTab() async {
        switch tab {
        case .history: await loadHistory(reset: true)
        case .watchLater: await loadWatchLater()
        }
    }

    private func loadHistory(reset: Bool) async {
        isLoading = reset
        errorMessage = nil
        if reset {
            historyItems = []
            historyCursor = nil
        }
        do {
            let data = try await BiliAPI.history()
            let mapped = (data.list ?? []).compactMap { item -> HistoryCard? in
                guard let history = item.history, let bvid = history.bvid else { return nil }
                return HistoryCard(id: bvid,
                                   bvid: bvid,
                                   cid: history.cid,
                                   title: item.title ?? item.long_title ?? "",
                                   cover: ImageURL.fix(item.cover),
                                   upName: item.author_name ?? "",
                                   upMid: item.author_mid,
                                   progress: item.progress ?? 0,
                                   duration: item.duration ?? 0,
                                   viewAt: item.view_at ?? 0)
            }
            historyItems = mapped
            historyCursor = data.cursor
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func loadMoreHistory() async {
        guard !isLoadingMore, let cursor = historyCursor else { return }
        isLoadingMore = true
        do {
            let data = try await BiliAPI.history(max: cursor.max, viewAt: cursor.view_at)
            let mapped = (data.list ?? []).compactMap { item -> HistoryCard? in
                guard let history = item.history, let bvid = history.bvid else { return nil }
                return HistoryCard(id: bvid,
                                   bvid: bvid,
                                   cid: history.cid,
                                   title: item.title ?? item.long_title ?? "",
                                   cover: ImageURL.fix(item.cover),
                                   upName: item.author_name ?? "",
                                   upMid: item.author_mid,
                                   progress: item.progress ?? 0,
                                   duration: item.duration ?? 0,
                                   viewAt: item.view_at ?? 0)
            }
            historyItems += mapped
            historyCursor = data.cursor
            if mapped.isEmpty { historyCursor = nil }
        } catch {
            historyCursor = nil
        }
        isLoadingMore = false
    }

    private func loadWatchLater() async {
        isLoading = true
        errorMessage = nil
        do {
            let data = try await BiliAPI.watchLater()
            watchLater = (data.list ?? []).map { item in
                VideoCard(id: item.bvid ?? "av\(item.aid ?? 0)",
                          bvid: item.bvid,
                          aid: item.aid,
                          cid: item.cid,
                          title: item.title ?? "",
                          cover: ImageURL.fix(item.pic),
                          duration: item.duration ?? 0,
                          upName: item.owner?.name ?? "",
                          upFace: ImageURL.fix(item.owner?.face),
                          upMid: item.owner?.mid,
                          views: item.stat?.view ?? 0,
                          danmaku: item.stat?.danmaku ?? 0,
                          pubdate: item.add_at ?? 0)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }
}
