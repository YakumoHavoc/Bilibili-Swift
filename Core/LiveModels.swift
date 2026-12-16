import Foundation

// MARK: - 直播

struct LiveAreaResponse: Decodable {
    let data: [LiveParentArea]?
}

struct LiveParentArea: Decodable, Identifiable, Hashable {
    let id: Int
    let name: String
    let list: [LiveArea]?
}

struct LiveArea: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
    let parent_id: String?
    var intID: Int { Int(id) ?? 0 }
}

struct LiveRoomListData: Decodable {
    let count: Int?
    let list: [LiveRoomDTO]?
}

struct LiveRoomDTO: Decodable {
    let roomid: Int?
    let uid: Int?
    let title: String?
    let uname: String?
    let online: Int?
    let cover: String?
    let user_cover: String?
    let system_cover: String?
    let keyframe: String?
    let face: String?
    let area_name: String?
    let parent_name: String?
}

struct LiveRoom: Identifiable, Hashable {
    let id: Int
    let uid: Int?
    let title: String
    let uname: String
    let online: Int
    let cover: String
    let face: String
    let areaName: String
    let parentName: String

    init(dto: LiveRoomDTO) {
        self.id = dto.roomid ?? 0
        self.uid = dto.uid
        self.title = dto.title ?? ""
        self.uname = dto.uname ?? ""
        self.online = dto.online ?? 0
        self.cover = ImageURL.fix(dto.cover ?? dto.user_cover ?? dto.system_cover ?? dto.keyframe)
        self.face = ImageURL.fix(dto.face)
        self.areaName = dto.area_name ?? ""
        self.parentName = dto.parent_name ?? ""
    }
}

struct LivePlayInfoData: Decodable {
    let room_id: Int?
    let live_status: Int?
    let playurl_info: LivePlayURLInfo?
}

/// 直播间主播信息，仅保留跳转主页与展示头像所需字段。
struct LiveAnchor {
    let mid: Int?
    let name: String
    let face: String
}

/// 全站热搜。
struct HotSearchData: Decodable {
    let trending: HotSearchTrending?
}

struct HotSearchTrending: Decodable {
    let list: [HotSearchWord]?
}

struct HotSearchWord: Decodable {
    let keyword: String?
    let show_name: String?
    let heat_score: Int?
}

struct LiveHistoryDanmakuData: Decodable {
    let room: [LiveHistoryDanmaku]?
    let admin: [LiveHistoryDanmaku]?
}

struct LiveHistoryDanmaku: Decodable {
    let text: String
    let nickname: String
    let uid: Int?
}

/// 粉丝勋章墙：每项外层是包裹，`medal_info` 才是勋章本身。
struct LiveMedalWallData: Decodable {
    let list: [LiveMedalItem]?
}

struct LiveMedalItem: Decodable {
    let medal_info: LiveMedal?
}

struct LiveMedal: Decodable, Identifiable {
    let medal_id: Int?
    let medal_name: String?
    let level: Int?
    let target_id: Int?
    let target_name: String?
    /// 是否正在佩戴：1 佩戴中、0 未佩戴。
    let wearing_status: Int?
    var id: Int { medal_id ?? 0 }
}

struct LivePlayURLInfo: Decodable {
    let playurl: LivePlayURL?
}

struct LivePlayURL: Decodable {
    let stream: [LiveStream]?
    /// 接口给出的画质描述（杜比/4K/原画等），需与流实际支持的画质取交集。
    let g_qn_desc: [LiveQNDesc]?
    /// 直播间支持杜比全景声时给出的清晰度（通常为 30000），不支持时为空。
    let dolby_qn: Int?
}

struct LiveQNDesc: Decodable {
    let qn: Int?
    let desc: String?
}

struct LiveStream: Decodable {
    let protocol_name: String?
    let format: [LiveFormat]?
}

struct LiveFormat: Decodable {
    let format_name: String?
    let codec: [LiveCodec]?
}

struct LiveCodec: Decodable {
    let codec_name: String?
    let base_url: String?
    let url_info: [LiveURLInfo]?
    let accept_qn: [Int]?
    let current_qn: Int?
    /// 该清晰度实际下发的音轨编码，接口返回的是单个对象，例如 {"base":"mp4a.40.2"}。
    let audio_codecs: LiveAudioCodec?
}

struct LiveAudioCodec: Decodable {
    let base: String?
    let ext: [String]?
}

struct LiveURLInfo: Decodable {
    let host: String?
    let extra: String?
}

/// 直播 HLS 候选地址。
struct LiveStreamCandidate {
    let url: String
    /// "ts" 或 "fmp4"，用于优先选择兼容性更好的封装格式。
    let format: String
}

/// 直播可选清晰度。
struct LiveQuality: Identifiable, Hashable {
    let id: Int
    let title: String
}

struct LiveFeedData: Decodable {
    let list: [LiveFeedDTO]?
}

struct LiveFeedDTO: Decodable {
    let roomid: Int?
    let uid: Int?
    let uname: String?
    let face: String?
    let title: String?
    let cover: String?
    let online: Int?
}

struct FollowingLiveRoom: Identifiable, Hashable {
    var id: Int
    var uid: Int?
    var name: String
    var title: String
    var face: String
    var cover: String
    var online: Int

    init(dto: LiveFeedDTO) {
        self.id = dto.roomid ?? 0
        self.uid = dto.uid
        self.name = dto.uname ?? ""
        self.title = dto.title ?? ""
        self.face = ImageURL.fix(dto.face)
        self.cover = ImageURL.fix(dto.cover ?? dto.face)
        self.online = dto.online ?? 0
    }

    var asLiveRoom: LiveRoom {
        LiveRoom(dto: LiveRoomDTO(roomid: id, uid: uid, title: title, uname: name,
                                  online: online, cover: cover, user_cover: nil,
                                  system_cover: nil, keyframe: nil, face: face,
                                  area_name: nil, parent_name: nil))
    }
}
