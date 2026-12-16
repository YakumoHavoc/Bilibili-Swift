import Foundation

// MARK: - 通用

struct BiliResponse<Data: Decodable>: Decodable {
    let code: Int
    let message: String?
    let data: Data?
}

struct Owner: Decodable, Hashable {
    let mid: Int?
    let name: String?
    let face: String?
}

struct Stat: Decodable {
    let view: Int?
    let danmaku: Int?
    let like: Int?
    let reply: Int?
    let favorite: Int?
    let coin: Int?
    let share: Int?
}

/// 当前账号对某视频的互动状态。
struct VideoRelationData: Decodable {
    let like: Bool?
    /// 已投币数量。
    let coin: Int?
    let favorite: Bool?
}

struct VideoPage: Decodable, Identifiable, Hashable {
    let cid: Int?
    let page: Int?
    let part: String?
    let duration: Int?
    var id: Int { cid ?? page ?? 0 }
}

// MARK: - 用户

struct UserProfile: Equatable {
    var mid: Int
    var name: String
    var face: String
    var level: Int
    var isVIP: Bool
    var signature: String
}

struct NavData: Decodable {
    let isLogin: Bool?
    let uname: String?
    let face: String?
    let mid: Int?
    let vipStatus: Int?
    let signature: String?
    let level_info: LevelInfo?
}

struct LevelInfo: Decodable {
    let current_level: Int?
}

/// 按昵称搜索用户（用于把消息里没有 mid 的 @名字 解析成用户空间）。
struct UserSearchData: Decodable {
    let result: [UserSearchItem]?
}

struct UserSearchItem: Decodable {
    let mid: Int?
    let uname: String?
}
