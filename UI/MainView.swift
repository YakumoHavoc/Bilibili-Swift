import SwiftUI

struct MainView: View {
    @EnvironmentObject private var app: AppState
    @StateObject private var searchPanel = SearchPanelModel()
    /// 自动隐藏模式下，鼠标移到窗口左侧时临时弹出侧边栏。
    @State private var sidebarRevealed = false
    @State private var sidebarHideTask: Task<Void, Never>?

    var body: some View {
        ZStack(alignment: .leading) {
            HStack(spacing: 0) {
                if app.sidebarPinned {
                    SidebarView()
                }
                VStack(spacing: 0) {
                    TopBarView()
                        .environmentObject(searchPanel)
                    Divider().overlay(Palette.line)
                    content
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Palette.bg)
                }
            }
            .background(Palette.bg)

            if let toast = app.toast {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.ui(13))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 9)
                        .background(Color.black.opacity(0.78))
                        .clipShape(Capsule())
                        .padding(.bottom, 32)
                }
                .transition(.opacity.combined(with: .move(edge: .bottom)))
                .allowsHitTesting(false)
            }

            if !app.sidebarPinned {
                // 左侧边缘触发区：鼠标移入即弹出侧边栏。
                Color.clear
                    .frame(width: 10)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        if inside { revealSidebar() }
                    }
                    .zIndex(10)

                if sidebarRevealed {
                    SidebarView()
                        .shadow(color: .black.opacity(0.28), radius: 16, x: 4, y: 0)
                        .transition(.move(edge: .leading))
                        .onHover { inside in
                            if inside {
                                sidebarHideTask?.cancel()
                            } else {
                                scheduleSidebarHide()
                            }
                        }
                        .zIndex(20)
                }
            }
        }
        .onChange(of: app.sidebarPinned) { _, pinned in
            sidebarHideTask?.cancel()
            sidebarHideTask = nil
            withAnimation(.easeOut(duration: 0.18)) {
                sidebarRevealed = false
            }
        }
        // 搜索下拉面板渲染在窗口最上层，避免被下方页面内容遮挡。
        // 面板之外的点击由 SearchClickMonitor 处理：收起面板并取消搜索框聚焦。
        .overlay(alignment: .topLeading) {
            if searchPanel.visible {
                SearchPanelView(model: searchPanel)
                    .environmentObject(app)
                    .offset(x: searchPanel.anchor.minX, y: searchPanel.anchor.maxY + 6)
            }
        }
        .coordinateSpace(name: "root")
        .preferredColorScheme(app.themeMode.colorScheme)
        .background(MainWindowBinder())
        .sheet(isPresented: $app.showLogin) {
            LoginSheet()
                .environmentObject(app)
        }
        .onAppear {
            app.bootstrap()
        }
    }

    private func revealSidebar() {
        sidebarHideTask?.cancel()
        if !sidebarRevealed {
            withAnimation(.easeOut(duration: 0.18)) {
                sidebarRevealed = true
            }
        }
    }

    private func scheduleSidebarHide() {
        sidebarHideTask?.cancel()
        sidebarHideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 260_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.18)) {
                sidebarRevealed = false
            }
        }
    }



    @ViewBuilder
    private var content: some View {
        ZStack {
            // 首页常驻在视图树里，切到其他模块时只隐藏不再重建，
            // 返回首页时保留原有推荐列表与滚动位置，不会重新请求刷新。
            HomeView()
                .opacity(app.page == .home ? 1 : 0)
                .allowsHitTesting(app.page == .home)
            if app.page != .home {
                pageContent
            }
        }
    }

    @ViewBuilder
    private var pageContent: some View {
        switch app.page {
        case .home:
            EmptyView()
        case .popular:
            PopularView()
        case .ranking:
            RankingView()
        case .live:
            LiveView()
        case .bangumi:
            BangumiView()
        case .cinema:
            CinemaView()
        case .dynamic:
            DynamicView()
        case .messages:
            MessagesView()
        case .favorites:
            FavoritesView()
        case .downloads:
            DownloadsView()
        case .recordings:
            RecordingsView()
        case .mine(let tab):
            MineView(initialTab: tab)
        case .settings:
            SettingsView()
        case .search(let keyword):
            SearchView(keyword: keyword)
        case .space(let mid):
            // 用 id 绑定 mid：从一个 UP 的空间跳到另一个 UP 的空间时，
            // 强制重建 SpaceView，避免复用旧的 @StateObject（否则会继续显示上一个空间）。
            SpaceView(mid: mid)
                .id(mid)
        }
    }
}
