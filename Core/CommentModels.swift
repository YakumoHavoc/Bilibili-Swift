import Foundation

// MARK: - 评论

struct ReplyData: Decodable {
    let page: ReplyPage?
    let replies: [Reply]?
    /// UP 主置顶评论的包装（`top` 才是评论本身），用于取 UP 主的 IP 属地。
    let upper: ReplyUpper?
}

struct ReplyUpper: Decodable {
    let top: Reply?
}

struct ReplyPage: Decodable {
    let count: Int?
    let acount: Int?
}

struct Reply: Decodable, Identifiable {
    let rpid: Int?
    let member: ReplyMember?
    let content: ReplyContent?
    var like: Int?
    let ctime: Int?
    let reply_control: ReplyControl?
    /// 楼中楼的根评论 rpid（顶层评论为 0）。
    let root: Int?
    /// 被回复评论的 rpid。
    let parent: Int?
    /// 该评论下的回复数量。
    var rcount: Int?
    /// 当前账号的点赞状态：1 已点赞、0 未点赞。
    var action: Int?
    var id: Int { rpid ?? 0 }

    var isLiked: Bool { (action ?? 0) == 1 }

    /// 评论者的 IP 属地（登录后由接口返回，形如「IP属地：浙江」）。
    var location: String? {
        guard let location = reply_control?.location, !location.isEmpty else { return nil }
        return location
    }
}

struct ReplyControl: Decodable {
    let location: String?
}

struct ReplyMember: Decodable {
    /// 接口返回的是字符串。
    let mid: String?
    let uname: String?
    let avatar: String?
}

struct ReplyContent: Decodable {
    let message: String?
    /// 表情字典：key 为占位符（如 "[doge]"），value 为图片地址。
    let emote: [String: ReplyEmote]?
    /// 评论里附带的图片。
    let pictures: [ReplyPicture]?
    /// 正文里实际 @ 到的用户，用于把 @名字 标蓝并可点击跳转。
    let members: [ReplyContentMember]?

    /// 带 @ 前缀的用户名 → mid。
    var atUsers: [String: Int] {
        var result: [String: Int] = [:]
        for member in members ?? [] {
            guard let name = member.uname, !name.isEmpty,
                  let mid = Int(member.mid ?? ""), mid > 0 else { continue }
            result["@\(name)"] = mid
        }
        return result
    }
}

struct ReplyContentMember: Decodable {
    let mid: String?
    let uname: String?

    private enum CodingKeys: String, CodingKey {
        case mid, uname
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let value = try? container.decodeIfPresent(String.self, forKey: .mid) {
            mid = value
        } else if let number = try? container.decodeIfPresent(Int.self, forKey: .mid) {
            mid = String(number)
        } else {
            mid = nil
        }
        uname = try? container.decodeIfPresent(String.self, forKey: .uname)
    }
}

struct ReplyEmote: Decodable {
    let url: String?
    let gif_url: String?
    let webp_url: String?
    /// 3 表示付费/收藏集表情。
    let type: Int?
    /// 是否付费表情（动态富文本节点直接标记，评论按 type 判断）。
    var isPaid = false

    init(url: String?) {
        self.url = url
        self.gif_url = nil
        self.webp_url = nil
        self.type = nil
    }

    private enum CodingKeys: String, CodingKey {
        case url, gif_url, webp_url, type
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        url = try? container.decodeIfPresent(String.self, forKey: .url)
        gif_url = try? container.decodeIfPresent(String.self, forKey: .gif_url)
        webp_url = try? container.decodeIfPresent(String.self, forKey: .webp_url)
        if let value = try? container.decodeIfPresent(Int.self, forKey: .type) {
            type = value
        } else if let text = try? container.decodeIfPresent(String.self, forKey: .type) {
            type = Int(text)
        } else {
            type = nil
        }
        isPaid = type == 3
    }
}

/// 表情面板：用于把文本里的 [表情名] 映射到图片地址（私信等不返回 emote 字典的场景）。
struct EmotePanelData: Decodable {
    let packages: [EmotePackage]?
}

struct EmotePackage: Decodable {
    /// 1=普通表情包，3=付费表情包（装扮/表情包）。
    let type: Int?
    let emote: [EmoteItem]?
}

/// 表情的图片地址与是否需要放大展示（付费表情按 4 倍尺寸显示）。
struct EmoteInfo {
    let url: String
    let isPaid: Bool
}

struct EmoteItem: Decodable {
    let text: String?
    let url: String?
}

struct ReplyPicture: Decodable {
    let img_src: String?
}
