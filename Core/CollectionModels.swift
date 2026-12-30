import Foundation

// MARK: - 收藏 / 历史 / 稍后再看

struct FavoriteFolderData: Decodable {
    let count: Int?
    let list: [FavoriteFolder]?
}

struct FavoriteFolder: Decodable, Identifiable, Hashable {
    let id: Int
    let fid: Int?
    let mid: Int?
    /// 收藏夹列表接口返回 title，部分接口返回 name，两者兼容。
    let title: String?
    let name: String?
    let media_count: Int?

    var displayName: String {
        title ?? name ?? "未命名收藏夹"
    }
}

struct FavoriteListData: Decodable {
    let info: FavoriteFolder?
    let medias: [FavoriteMedia]?
    let has_more: Bool?
}

struct FavoriteMedia: Decodable, Identifiable {
    let id: Int
    let bvid: String?
    let title: String?
    let cover: String?
    let duration: Int?
    let upper: Owner?
    let cnt_info: FavoriteCount?
    let attr: Int?
}

struct FavoriteCount: Decodable {
    let play: Int?
    let danmaku: Int?
    let collect: Int?
}

struct FavoriteCard: Identifiable, Hashable {
    var id: Int
    var bvid: String?
    var title: String
    var cover: String
    var duration: Int
    var upName: String
    var upFace: String
    var upMid: Int?
    var views: Int
    var invalid: Bool
}

struct HistoryData: Decodable {
    let cursor: HistoryCursor?
    let list: [HistoryItem]?
}

struct HistorySearchData: Decodable {
    let has_more: Bool?
    let page: HistorySearchPage?
    let list: [HistoryItem]?
}

struct HistorySearchPage: Decodable {
    let pn: Int?
    let total: Int?
}

struct HistoryCursor: Decodable {
    let max: Int?
    let view_at: Int?
    let business: String?
}

struct HistoryItem: Decodable {
    let title: String?
    let long_title: String?
    let cover: String?
    let author_name: String?
    let author_mid: Int?
    let view_at: Int?
    let progress: Int?
    let duration: Int?
    let videos: Int?
    let badge: String?
    let history: HistoryRecord?
}

struct HistoryRecord: Decodable {
    let oid: Int?
    let bvid: String?
    let cid: Int?
    let page: Int?
    let part: String?
}

struct HistoryCard: Identifiable, Hashable {
    var id: String
    var bvid: String?
    var cid: Int?
    var title: String
    var cover: String
    var upName: String
    var upMid: Int?
    var progress: Int
    var duration: Int
    var viewAt: Int
}

struct ToViewData: Decodable {
    let count: Int?
    let list: [ToViewItem]?
}

struct ToViewItem: Decodable {
    let aid: Int?
    let bvid: String?
    let cid: Int?
    let title: String?
    let pic: String?
    let duration: Int?
    let owner: Owner?
    let stat: Stat?
    let progress: Int?
    let add_at: Int?
}
