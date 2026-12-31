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

    /// 历史记录搜索。
    @State private var historyKeyword = ""
    @State private var searchResults: [HistoryCard] = []
    @State private var searchPage = 1
    @State private var searchHasMore = false
    @State private var isSearching = false
    @State private var isLoadingMoreSearch = false
    @State private var searchError: String?
    @State private var searchTask: Task<Void, Never>?

    private var trimmedHistoryKeyword: String {
        historyKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isSearchActive: Bool {
        !trimmedHistoryKeyword.isEmpty
    }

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

                        if tab == .history {
                            historySearchBar
                        }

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
        .onChange(of: historyKeyword) { _, newValue in
            scheduleHistorySearch(for: newValue)
        }
        .onDisappear {
            searchTask?.cancel()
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

    private var historySearchBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.ui(11))
                .foregroundStyle(Palette.text3)
            TextField("搜索历史记录", text: $historyKeyword)
                .textFieldStyle(.plain)
                .font(.ui(12))
                .foregroundStyle(Palette.text1)
            if !historyKeyword.isEmpty {
                Button {
                    historyKeyword = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.ui(11))
                        .foregroundStyle(Palette.text3.opacity(0.7))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .frame(maxWidth: 420)
        .background(Palette.bgRegular)
        .clipShape(Capsule())
        .padding(.bottom, 4)
    }

    @ViewBuilder
    private var historyContent: some View {
        if isSearchActive {
            historySearchContent
        } else if historyItems.isEmpty {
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

    @ViewBuilder
    private var historySearchContent: some View {
        if isSearching && searchResults.isEmpty {
            LoadingStateView()
        } else if let searchError, searchResults.isEmpty {
            ErrorStateView(message: searchError) {
                Task { await performHistorySearch(keyword: trimmedHistoryKeyword, page: 1, reset: true) }
            }
        } else if searchResults.isEmpty {
            emptyText("未找到相关的历史记录")
        } else {
            VideoGrid(videos: searchResults.map(historyCard),
                      openUp: { mid in app.navigate(.space(mid)) },
                      onOpen: { video in app.play(video: video) })
            if isLoadingMoreSearch {
                ProgressView().controlSize(.small).padding(18)
            } else if searchHasMore {
                Color.clear.frame(height: 2).onAppear {
                    Task { await performHistorySearch(keyword: trimmedHistoryKeyword, page: searchPage + 1, reset: false) }
                }
            }
        }
    }

    private func scheduleHistorySearch(for value: String) {
        searchTask?.cancel()
        let keyword = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if keyword.isEmpty {
            searchTask = nil
            searchResults = []
            searchPage = 1
            searchHasMore = false
            searchError = nil
            isSearching = false
            isLoadingMoreSearch = false
            return
        }
        searchTask = Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            await performHistorySearch(keyword: keyword, page: 1, reset: true)
        }
    }

    private func performHistorySearch(keyword: String, page: Int, reset: Bool) async {
        if reset {
            isSearching = true
            searchError = nil
            searchResults = []
        } else {
            guard !isLoadingMoreSearch, searchHasMore else { return }
            isLoadingMoreSearch = true
        }
        do {
            let data = try await BiliAPI.searchHistory(keyword: keyword, page: page)
            guard keyword == trimmedHistoryKeyword else {
                if reset { isSearching = false } else { isLoadingMoreSearch = false }
                return
            }
            let mapped = Self.mapHistory(data.list)
            if reset {
                searchResults = mapped
            } else {
                let known = Set(searchResults.map(\.id))
                searchResults += mapped.filter { !known.contains($0.id) }
            }
            searchPage = page
            searchHasMore = data.has_more ?? false
            searchError = nil
        } catch {
            guard keyword == trimmedHistoryKeyword else {
                if reset { isSearching = false } else { isLoadingMoreSearch = false }
                return
            }
            if reset {
                searchError = error.localizedDescription
                searchResults = []
                searchHasMore = false
            } else {
                searchHasMore = false
            }
        }
        if reset {
            isSearching = false
        } else {
            isLoadingMoreSearch = false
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
                  watchProgress: item.progress,
                  historyTime: item.viewAt)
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
        case .history:
            if isSearchActive {
                await performHistorySearch(keyword: trimmedHistoryKeyword, page: 1, reset: true)
            } else {
                await loadHistory(reset: true)
            }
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
            historyItems = Self.mapHistory(data.list)
            historyCursor = data.cursor
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    /// 历史里混有直播记录（bvid 为空）与重复条目，直接丢给网格会出现空白卡片。
    private static func mapHistory(_ list: [HistoryItem]?) -> [HistoryCard] {
        var seen = Set<String>()
        return (list ?? []).compactMap { item -> HistoryCard? in
            guard let history = item.history,
                  let bvid = history.bvid, !bvid.isEmpty else { return nil }
            let title = item.title ?? item.long_title ?? ""
            guard !title.isEmpty, seen.insert(bvid).inserted else { return nil }
            return HistoryCard(id: bvid,
                               bvid: bvid,
                               cid: history.cid,
                               title: title,
                               cover: ImageURL.fix(item.cover),
                               upName: item.author_name ?? "",
                               upMid: item.author_mid,
                               progress: item.progress ?? 0,
                               duration: item.duration ?? 0,
                               viewAt: item.view_at ?? 0)
        }
    }

    private func loadMoreHistory() async {
        guard !isLoadingMore, let cursor = historyCursor else { return }
        isLoadingMore = true
        do {
            let data = try await BiliAPI.history(max: cursor.max, viewAt: cursor.view_at)
            let known = Set(historyItems.map(\.id))
            let mapped = Self.mapHistory(data.list).filter { !known.contains($0.id) }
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
