import Foundation

// MARK: - UP 主空间

struct SpaceInfoData: Decodable {
    let mid: Int?
    let name: String?
    let face: String?
    let sign: String?
    let fans: Int?
    let attention: Int?
    let level: Int?
}

/// 粉丝 / 关注列表的通用返回（粉丝接口用 count，关注接口用 total）。
struct SpaceUserListData: Decodable {
    let list: [SpaceUserDTO]?
    let count: Int?
    let total: Int?
}

struct SpaceUserDTO: Decodable {
    let mid: Int?
    let uname: String?
    let face: String?
    let sign: String?
}

struct SpaceUser: Identifiable, Hashable {
    var id: Int
    var name: String
    var face: String
    var sign: String
}

/// App 端空间接口的返回，只用到个人资料里的所在地。
struct AppSpaceData: Decodable {
    let card: AppSpaceCard?
}

struct AppSpaceCard: Decodable {
    let place: String?
}

struct SpaceVideoData: Decodable {
    let list: SpaceVideoList?
    let page: SpacePage?
}

struct SpaceVideoList: Decodable {
    let vlist: [SpaceVideoDTO]?
}

struct SpacePage: Decodable {
    let pn: Int?
    let ps: Int?
    let count: Int?
}

struct SpaceVideoDTO: Decodable {
    let aid: Int?
    let bvid: String?
    let title: String?
    let pic: String?
    let length: String?
    let play: Int?
    let comment: Int?
    let created: Int?
    let author: String?
    let mid: Int?
    /// 充电专属视频标记。
    let is_charging_arc: Bool?
    let elec_arc_type: Int?
    let elec_arc_badge: String?
    let is_pay: Int?
}

// MARK: - UP 主合集 / 系列

struct SpaceCollectionData: Decodable {
    let items_lists: SpaceCollectionLists?
}

struct SpaceCollectionLists: Decodable {
    let page: SpaceCollectionPage?
    let seasons_list: [SpaceCollection]?
    let series_list: [SpaceCollection]?
}

struct SpaceCollectionPage: Decodable {
    let total: Int?
}

/// 合集（season）与系列（series）结构一致，只是 id 字段名不同。
struct SpaceCollection: Decodable, Identifiable {
    let meta: SpaceCollectionMeta?

    var id: String {
        if let season = meta?.season_id { return "season-\(season)" }
        if let series = meta?.series_id { return "series-\(series)" }
        return UUID().uuidString
    }

    var isSeason: Bool { meta?.season_id != nil }
    var title: String { meta?.name ?? "未命名合集" }
    var cover: String { ImageURL.fix(meta?.cover) }
    var count: Int { meta?.total ?? 0 }
}

struct SpaceCollectionMeta: Decodable {
    let name: String?
    let cover: String?
    let total: Int?
    let season_id: Int?
    let series_id: Int?
    let description: String?
}

struct SpaceArchiveData: Decodable {
    let archives: [SpaceArchiveDTO]?
    let page: SpaceArchivePage?
}

struct SpaceArchivePage: Decodable {
    let total: Int?
}

struct SpaceArchiveDTO: Decodable {
    let aid: Int?
    let bvid: String?
    let title: String?
    let pic: String?
    let duration: Int?
    let pubdate: Int?
    let stat: SpaceArchiveStat?
    let is_charging_arc: Bool?
    let elec_arc_type: Int?
}

struct SpaceArchiveStat: Decodable {
    let view: Int?
    let danmaku: Int?
}
