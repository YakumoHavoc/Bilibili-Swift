import Foundation

/// 合集 / 系列详情弹窗的数据与加载逻辑：视图层只负责渲染与转发交互。
@MainActor
final class SpaceCollectionViewModel: ObservableObject {
    let mid: Int
    let collection: SpaceCollection
    let upName: String

    @Published var videos: [VideoCard] = []
    @Published var page = 1
    @Published var total = 0
    @Published var isLoading = true
    @Published var isLoadingMore = false
    @Published var errorMessage: String?

    var hasMore: Bool { videos.count < total }

    init(mid: Int, collection: SpaceCollection, upName: String) {
        self.mid = mid
        self.collection = collection
        self.upName = upName
    }

    func load(reset: Bool) async {
        if reset {
            isLoading = true
            errorMessage = nil
            page = 1
            videos = []
        } else {
            guard !isLoadingMore, hasMore else { return }
            isLoadingMore = true
        }

        do {
            let data: SpaceArchiveData
            if let seasonID = collection.meta?.season_id {
                data = try await BiliAPI.spaceSeasonArchives(mid: mid,
                                                             seasonID: seasonID,
                                                             page: page)
            } else if let seriesID = collection.meta?.series_id {
                data = try await BiliAPI.spaceSeriesArchives(mid: mid,
                                                            seriesID: seriesID,
                                                            page: page)
            } else {
                total = 0
                isLoading = false
                isLoadingMore = false
                return
            }

            let incoming = (data.archives ?? []).map { video($0) }
            if reset {
                videos = incoming
                total = data.page?.total ?? incoming.count
                page = 2
            } else {
                videos += incoming
                total = data.page?.total ?? total
                page += 1
            }
        } catch {
            if reset {
                errorMessage = error.localizedDescription
            } else {
                total = videos.count
            }
        }

        isLoading = false
        isLoadingMore = false
    }

    private func video(_ dto: SpaceArchiveDTO) -> VideoCard {
        VideoCard(id: dto.bvid ?? "av\(dto.aid ?? 0)",
                  bvid: dto.bvid,
                  aid: dto.aid,
                  title: dto.title ?? "",
                  cover: ImageURL.fix(dto.pic),
                  duration: dto.duration ?? 0,
                  upName: upName,
                  upMid: mid,
                  views: dto.stat?.view ?? 0,
                  danmaku: dto.stat?.danmaku ?? 0,
                  pubdate: dto.pubdate ?? 0,
                  isCharge: dto.is_charging_arc == true || dto.elec_arc_type == 1)
    }
}
