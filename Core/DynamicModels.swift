import Foundation

// MARK: - 动态

struct DynamicFeedData: Decodable {
    let items: [DynamicItem]?
    let has_more: Bool?
    let offset: String?
}

struct DynamicItem: Decodable, Identifiable {
    let id_str: String
    let type: String?
    let basic: DynamicBasic?
    let modules: DynamicModules?
    let orig: DynamicOrig?
    var id: String { id_str }
}

/// 动态的评论定位信息：评论接口必须用这里的 type/oid，而不是动态 id。
struct DynamicBasic: Decodable {
    let comment_type: Int?
    let comment_id_str: String?

    private enum CodingKeys: String, CodingKey {
        case comment_type, comment_id_str
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let value = try? container.decodeIfPresent(Int.self, forKey: .comment_type) {
            comment_type = value
        } else if let text = try? container.decodeIfPresent(String.self, forKey: .comment_type) {
            comment_type = Int(text)
        } else {
            comment_type = nil
        }

        if let text = try? container.decodeIfPresent(String.self, forKey: .comment_id_str) {
            comment_id_str = text
        } else if let value = try? container.decodeIfPresent(Int.self, forKey: .comment_id_str) {
            comment_id_str = String(value)
        } else {
            comment_id_str = nil
        }
    }
}

/// 转发动态的原动态（只解析一层，避免结构体递归）。
struct DynamicOrig: Decodable {
    let id_str: String?
    let type: String?
    let basic: DynamicBasic?
    let modules: DynamicModules?
}

struct DynamicModules: Decodable {
    let module_author: DynamicAuthor?
    let module_dynamic: DynamicContent?
    let module_stat: DynamicStat?
}

struct DynamicAuthor: Decodable {
    let mid: Int?
    let name: String?
    let face: String?
    let pub_time: String?
    let pub_ts: Int?

    private enum CodingKeys: String, CodingKey {
        case mid, name, face, pub_time, pub_ts
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        mid = (try? container.decodeIfPresent(Int.self, forKey: .mid))
            ?? Int((try? container.decodeIfPresent(String.self, forKey: .mid)) ?? "")
        name = try? container.decodeIfPresent(String.self, forKey: .name)
        face = try? container.decodeIfPresent(String.self, forKey: .face)
        pub_time = try? container.decodeIfPresent(String.self, forKey: .pub_time)
        if let value = try? container.decodeIfPresent(Int.self, forKey: .pub_ts) {
            pub_ts = value
        } else if let text = try? container.decodeIfPresent(String.self, forKey: .pub_ts) {
            pub_ts = Int(text)
        } else {
            pub_ts = nil
        }
    }
}

struct DynamicContent: Decodable {
    let desc: DynamicDesc?
    let major: DynamicMajor?
}

struct DynamicDesc: Decodable {
    let text: String?
    /// 富文本节点：表情、@用户等都以节点形式给出，纯 text 里只有占位符。
    let rich_text_nodes: [DynamicRichNode]?

    /// 富文本里的表情占位符（如 "[胡桃Usa收藏集_拱拱]"）→ 表情图片。
    var emoteMap: [String: ReplyEmote] {
        var result: [String: ReplyEmote] = [:]
        for node in rich_text_nodes ?? [] {
            guard node.type == "RICH_TEXT_NODE_TYPE_EMOJI",
                  let token = node.emoji?.text ?? node.text,
                  let url = node.emoji?.icon_url ?? node.emoji?.gif_url,
                  !url.isEmpty else { continue }
            var emote = ReplyEmote(url: url)
            // 动态接口用 type == "3" 标记付费/收藏集表情。
            emote.isPaid = node.emoji?.type == "3"
            result[token] = emote
        }
        return result
    }

    /// 富文本里的 @用户：带 @ 的文本 → mid。
    var atUsers: [String: Int] {
        var result: [String: Int] = [:]
        for node in rich_text_nodes ?? [] {
            guard node.type == "RICH_TEXT_NODE_TYPE_AT",
                  let text = node.text,
                  let rid = node.rid,
                  let mid = Int(rid), mid > 0 else { continue }
            result[text] = mid
        }
        return result
    }
}

struct DynamicRichNode: Decodable {
    let type: String?
    let text: String?
    /// @用户时为用户 mid（接口返回字符串）。
    let rid: String?
    let emoji: DynamicEmoji?

    private enum CodingKeys: String, CodingKey {
        case type, text, rid, emoji
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try? container.decodeIfPresent(String.self, forKey: .type)
        text = try? container.decodeIfPresent(String.self, forKey: .text)
        if let value = try? container.decodeIfPresent(String.self, forKey: .rid) {
            rid = value
        } else if let number = try? container.decodeIfPresent(Int.self, forKey: .rid) {
            rid = String(number)
        } else {
            rid = nil
        }
        emoji = try? container.decodeIfPresent(DynamicEmoji.self, forKey: .emoji)
    }
}

struct DynamicEmoji: Decodable {
    /// "3" 表示付费/收藏集表情。
    let type: String?
    let size: Int?
    let package_id: String?
    let text: String?
    let icon_url: String?
    let gif_url: String?
    let webp_url: String?
}

struct DynamicMajor: Decodable {
    let type: String?
    let archive: DynamicArchive?
    let draw: DynamicDraw?
    let article: DynamicArticle?
    let pgc: DynamicPGC?
    let opus: DynamicOpus?
    let live_rcmd: DynamicLiveRcmd?
    /// 充电专属等被折叠的动态，内容以提示卡片的形式给出。
    let blocked: DynamicBlocked?
}

/// 充电专属动态的折叠提示：标题、解锁提示与充电按钮。
struct DynamicBlocked: Decodable {
    let blocked_type: Int?
    let title: String?
    let hint_message: String?
    let button: DynamicBlockedButton?
    let icon: DynamicBlockedImage?
    let bg_img: DynamicBlockedImage?
}

struct DynamicBlockedButton: Decodable {
    let text: String?
    let jump_url: String?
}

struct DynamicBlockedImage: Decodable {
    let img_day: String?
    let img_dark: String?
}

/// 直播推荐动态：`content` 是一段 JSON 字符串，需要二次解析。
struct DynamicLiveRcmd: Decodable {
    let content: String?
    let reserve_type: Int?

    var playInfo: LiveRcmdPlayInfo? {
        guard let content, let data = content.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(LiveRcmdContent.self, from: data).live_play_info
    }
}

struct LiveRcmdContent: Decodable {
    let live_play_info: LiveRcmdPlayInfo?
}

struct LiveRcmdPlayInfo: Decodable {
    let room_id: Int?
    let uid: Int?
    let live_status: Int?
    let title: String?
    let cover: String?
    let online: Int?
    let area_name: String?
    let parent_area_name: String?
    let uname: String?
    let face: String?

    var asLiveRoom: LiveRoom {
        LiveRoom(dto: LiveRoomDTO(roomid: room_id, uid: uid, title: title, uname: uname,
                                  online: online, cover: cover, user_cover: nil,
                                  system_cover: nil, keyframe: nil, face: face,
                                  area_name: area_name, parent_name: parent_area_name))
    }
}

/// 新版图文动态（OPUS），正文与图片都在这里。
struct DynamicOpus: Decodable {
    let title: String?
    let summary: DynamicDesc?
    let pics: [DynamicOpusPic]?
    let jump_url: String?
}

struct DynamicOpusPic: Decodable {
    let url: String?
    let width: Int?
    let height: Int?
}

struct DynamicArticle: Decodable {
    let title: String?
    let desc: String?
    let covers: [String]?
    let jump_url: String?
    let label: String?
}

struct DynamicPGC: Decodable {
    let title: String?
    let cover: String?
    let jump_url: String?
    let epid: String?
}

struct DynamicArchive: Decodable {
    let bvid: String?
    let title: String?
    let cover: String?
    let desc: String?
    let stat: DynamicArchiveStat?
}

struct DynamicArchiveStat: Decodable {
    let play: String?
    let danmaku: String?
}

struct DynamicDraw: Decodable {
    let items: [DynamicDrawItem]?
}

struct DynamicDrawItem: Decodable {
    let src: String?
    let width: Int?
    let height: Int?
}

struct DynamicStat: Decodable {
    let comment: DynamicCount?
    let like: DynamicCount?
    let forward: DynamicCount?
}

struct DynamicCount: Decodable {
    let count: Int?
}
