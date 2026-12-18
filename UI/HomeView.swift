import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var app: AppState

    @State private var videos: [VideoCard] = []
    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var errorMessage: String?
    @State private var freshIndex = 1
    @State private var canLoadMore = true
    /// 刷新后重建滚动视图：既回到顶部，又让 LazyVStack 重新渲染可见内容。
    @State private var listGeneration = 0

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                PageHeader(title: "推荐", subtitle: "为你精选的优质内容")
                    .padding(.bottom, 16)

                if isLoading && videos.isEmpty {
                    LoadingStateView()
                } else if let errorMessage, videos.isEmpty {
                    ErrorStateView(message: errorMessage) {
                        Task { await reload() }
                    }
                } else {
                    VideoGrid(videos: videos, openUp: { mid in
                        app.navigate(.space(mid))
                    }, onOpen: { video in
                        app.play(video: video)
                    })

                    if isLoadingMore {
                        ProgressView()
                            .controlSize(.small)
                            .frame(maxWidth: .infinity)
                            .padding(20)
                    } else if canLoadMore {
                        Color.clear
                            .frame(height: 2)
                            .onAppear {
                                Task { await loadMore() }
                            }
                    } else {
                        Text("已经到底啦 ~")
                            .font(.ui(12))
                            .foregroundStyle(Palette.text3)
                            .frame(maxWidth: .infinity)
                            .padding(24)
                    }
                }
            }
            .padding(Metrics.contentPadding)
        }
        .id(listGeneration)
        .background(Palette.bg)
        // 刷新按钮固定在右上角：列表滚动时始终可见。
        .overlay(alignment: .topTrailing) {
            PlainIconButton(systemName: "arrow.clockwise", action: {
                Task { await reload() }
            }, help: "刷新推荐")
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8))
            .padding(.trailing, Metrics.contentPadding)
            .padding(.top, Metrics.contentPadding)
        }
        .task(id: listGeneration) {
            if videos.isEmpty { await reload() }
        }
        .onChange(of: app.refreshToken) { _, _ in
            Task { await reload() }
        }
    }

    private func reload() async {
        isLoading = true
        errorMessage = nil
        freshIndex = 1
        do {
            let items = try await BiliAPI.recommend(freshIndex: 1)
            videos = items
            freshIndex = 2
            canLoadMore = !items.isEmpty
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
        // 刷新后回到顶部：重建滚动视图，避免停在旧偏移上出现空白或首屏内容不渲染。
        listGeneration += 1
    }

    private func loadMore() async {
        guard !isLoading, !isLoadingMore, canLoadMore else { return }
        isLoadingMore = true
        do {
            let known = Set(videos.map(\.id))
            var incoming: [VideoCard] = []
            // 服务端分页偶发返回重复内容：最多顺延 3 页直到拿到新视频，
            // 避免列表没有增长时哨兵反复触发、连续发请求把主线程拖住。
            for _ in 0..<3 where incoming.isEmpty {
                let items = try await BiliAPI.recommend(freshIndex: freshIndex)
                freshIndex += 1
                guard !items.isEmpty else {
                    canLoadMore = false
                    break
                }
                incoming = items.filter { !known.contains($0.id) }
            }
            videos += incoming
            if incoming.isEmpty {
                canLoadMore = false
            }
        } catch {
            canLoadMore = false
        }
        isLoadingMore = false
    }
}
