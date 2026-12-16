import Foundation

// MARK: - 关系与关注列表

struct FollowingsData: Decodable {
    let list: [FollowingDTO]?
    let total: Int?
}

struct FollowingDTO: Decodable {
    let mid: Int?
    let uname: String?
    let face: String?
}

struct FollowingUser: Identifiable, Hashable {
    var id: Int
    var name: String
    var face: String
}

/// 用户关系统计，粉丝数与关注数以此为准（空间资料接口本身不带这两个值）。
struct RelationStatData: Decodable {
    let mid: Int?
    let following: Int?
    let follower: Int?
}

/// 与某个用户的关系详情：关注状态与所在分组。
struct RelationDetail: Decodable {
    let mid: Int?
    /// 0 未关注、2 已关注、6 互相关注、128 已拉黑。
    let attribute: Int?
    /// 所在的关注分组 tagid（默认分组为 -10）。
    let tag: [Int]?

    var isFollowing: Bool { attribute == 2 || attribute == 6 }
    var isBlocked: Bool { attribute == 128 }
    /// 所在分组，接口未给出时按默认分组处理。
    var tagIDs: [Int] { tag?.isEmpty == false ? (tag ?? []) : [-10] }
}

/// 关注分组（tagid 0 为特别关注，-10 为默认分组）。
struct FollowingTag: Decodable, Identifiable, Hashable {
    let tagid: Int?
    let name: String?
    let count: Int?

    var id: Int { tagid ?? 0 }
    /// 特别关注由接口单独维护，不参与普通分组分配。
    var isSpecial: Bool { id == 0 }
    var isDefault: Bool { id == -10 }
    var displayName: String {
        if let name, !name.isEmpty { return name }
        return isDefault ? "默认分组" : "未命名分组"
    }
}
