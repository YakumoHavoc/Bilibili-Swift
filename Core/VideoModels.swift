import Foundation

// MARK: - 列表视频（推荐 / 热门 / 排行）

struct FeedVideoDTO: Decodable {
    let id: Int?
    let aid: Int?
    let bvid: String?
    let cid: Int?
    let pic: String?
    let title: String?
    let duration: Int?
    let pubdate: Int?
    let owner: Owner?
    let stat: Stat?
    let goto: String?
    /// 不同列表接口对充电专属视频的标记字段不完全一致，统一在映射时判断。
    let is_upower_exclusive: Bool?
    let is_charging_arc: Bool?
    let is_charge_video: Int?
}

struct FeedListData: Decodable {
    let items: [FeedVideoDTO]?

    enum CodingKeys: String, CodingKey {
        case items = "item"
    }
}

struct PopularListData: Decodable {
    let list: [FeedVideoDTO]?
}

struct RankingListData: Decodable {
    let list: [FeedVideoDTO]?
}

struct VideoCard: Identifiable, Hashable {
    var id: String
    var bvid: String?
    var aid: Int?
    var cid: Int?
    var title: String
    var cover: String
    var duration: Int
    var upName: String
    var upFace: String
    var upMid: Int?
    var views: Int
    var danmaku: Int
    var pubdate: Int
    var badge: String?
    /// 观看进度（秒），仅历史记录等场景使用，用于在封面上画进度条。
    var watchProgress: Int
    /// 充电专属视频（充电档位专属 / 单片充电）。
    var isCharge: Bool
    /// 历史记录场景下的观看时间戳，大于 0 时卡片展示观看时间而不是播放次数。
    var historyTime: Int

    init(id: String, bvid: String? = nil, aid: Int? = nil, cid: Int? = nil,
         title: String, cover: String, duration: Int = 0, upName: String = "",
         upFace: String = "", upMid: Int? = nil, views: Int = 0, danmaku: Int = 0,
         pubdate: Int = 0, badge: String? = nil, watchProgress: Int = 0,
         isCharge: Bool = false, historyTime: Int = 0) {
        self.id = id
        self.bvid = bvid
        self.aid = aid
        self.cid = cid
        self.title = title
        self.cover = cover
        self.duration = duration
        self.upName = upName
        self.upFace = upFace
        self.upMid = upMid
        self.views = views
        self.danmaku = danmaku
        self.pubdate = pubdate
        self.badge = badge
        self.watchProgress = watchProgress
        self.isCharge = isCharge
        self.historyTime = historyTime
    }

    init(dto: FeedVideoDTO) {
        let bvid = dto.bvid
        let aid = dto.aid ?? dto.id
        self.init(id: bvid ?? "av\(aid ?? 0)",
                  bvid: bvid,
                  aid: aid,
                  cid: dto.cid,
                  title: dto.title ?? "无标题",
                  cover: ImageURL.fix(dto.pic),
                  duration: dto.duration ?? 0,
                  upName: dto.owner?.name ?? "",
                  upFace: ImageURL.fix(dto.owner?.face),
                  upMid: dto.owner?.mid,
                  views: dto.stat?.view ?? 0,
                  danmaku: dto.stat?.danmaku ?? 0,
                  pubdate: dto.pubdate ?? 0,
                  isCharge: dto.is_upower_exclusive == true
                      || dto.is_charging_arc == true
                      || dto.is_charge_video == 1)
    }

    var watchURL: String {
        if let bvid { return "https://www.bilibili.com/video/\(bvid)" }
        return "https://www.bilibili.com/video/av\(aid ?? 0)"
    }
}

// MARK: - 搜索

struct SearchData: Decodable {
    let result: [SearchVideoDTO]?
    let numPages: Int?
    let page: Int?
}

struct SearchVideoDTO: Decodable {
    let bvid: String?
    let aid: Int?
    let title: String?
    let author: String?
    let pic: String?
    let duration: String?
    let play: Int?
    let video_review: Int?
    let pubdate: Int?
    let mid: Int?
    let upic: String?
    let typename: String?
    let is_charge_video: Int?
    let is_pay: Int?
    let badgepay: Bool?
}

struct SearchUserData: Decodable {
    let result: [SearchUserDTO]?
    let numPages: Int?
    let page: Int?
}

struct SearchUserDTO: Decodable {
    let mid: Int?
    let uname: String?
    let usign: String?
    let upic: String?
    let fans: Int?
    let videos: Int?
    let level: Int?
    let official_verify: OfficialVerify?
}

struct OfficialVerify: Decodable {
    let type: Int?
    let desc: String?
}

// MARK: - 视频详情

struct VideoDetailData: Decodable {
    let bvid: String?
    let aid: Int?
    let cid: Int?
    let pic: String?
    let title: String?
    let desc: String?
    let duration: Int?
    let pubdate: Int?
    let owner: Owner?
    let stat: Stat?
    let pages: [VideoPage]?
    /// 视频所属的合集（UP 主自行组织），没有合集时为空。
    let ugc_season: UgcSeason?
    /// 充电专属视频标记，以及当前账号是否已解锁可完整播放。
    let is_upower_exclusive: Bool?
    let is_upower_play: Bool?
}

// MARK: - 视频章节（view_points）

struct ViewPoint: Decodable {
    let from: Double?
    let to: Double?
    let content: String?
}

/// 播放器信息接口：章节与充电专属视频提示。
struct PlayerInfoData: Decodable {
    let view_points: [ViewPoint]?
    let is_upower_exclusive: Bool?
    let is_upower_play: Bool?
    let elec_high_level: ElecHighLevel?
}

struct ElecHighLevel: Decodable {
    let title: String?
    let sub_title: String?
    let button_text: String?
    let jump_url: String?
}

/// 充电专属视频探测接口的最小响应体。
struct ChargeProbeData: Decodable {
    let is_upower_exclusive: Bool?
}

/// 供播放页使用的章节模型。
struct VideoChapter: Identifiable, Hashable {
    let id: Int
    let start: Double
    let end: Double
    let title: String
}

// MARK: - 合集（ugc_season）

struct UgcSeason: Decodable {
    let id: Int?
    let title: String?
    let cover: String?
    let intro: String?
    let ep_count: Int?
    let stat: UgcSeasonStat?
    let sections: [UgcSection]?
}

struct UgcSeasonStat: Decodable {
    let view: Int?
}

struct UgcSection: Decodable {
    let id: Int?
    let title: String?
    let episodes: [UgcEpisode]?
}

struct UgcEpisode: Decodable, Identifiable {
    let id: Int?
    let aid: Int?
    let bvid: String?
    let cid: Int?
    let title: String?
    let arc: UgcEpisodeArc?
    let page: VideoPage?
}

struct UgcEpisodeArc: Decodable {
    let title: String?
    let pic: String?
    let duration: Int?
}

// MARK: - 播放地址

struct PlayURLData: Decodable {
    let quality: Int?
    let accept_quality: [Int]?
    let accept_description: [String]?
    let dash: DashData?
    let durl: [DurlItem]?
    let timelength: Int?
}

struct DashData: Decodable {
    let duration: Int?
    let video: [DashTrack]?
    let audio: [DashTrack]?
    /// 杜比全景声音轨（qn 30250）。
    let dolby: DashDolby?
    /// Hi-Res 无损音轨（qn 30251）。
    let flac: DashFlac?
}

struct DashDolby: Decodable {
    let type: Int?
    let audio: [DashTrack]?
}

struct DashFlac: Decodable {
    let display: Bool?
    let audio: DashTrack?
}

struct DashTrack: Decodable {
    let id: Int?
    let baseUrl: String?
    let base_url: String?
    let backupUrl: [String]?
    let backup_url: [String]?
    let bandwidth: Int?
    let codecid: Int?
    let codecs: String?
    let width: Int?
    let height: Int?
    let frameRate: String?

    var url: String? { baseUrl ?? base_url }
    var backups: [String] { backupUrl ?? backup_url ?? [] }
}

struct DurlItem: Decodable {
    let order: Int?
    let length: Int?
    let size: Int?
    let url: String?
    let backup_url: [String]?
}

// MARK: - 番剧 / 影视

struct BangumiIndexData: Decodable {
    let has_next: Int?
    let list: [BangumiItemDTO]?
}

struct BangumiItemDTO: Decodable {
    let season_id: Int?
    let media_id: Int?
    let title: String?
    let cover: String?
    let index_show: String?
    let score: String?
    let badge: String?
    let link: String?
    let subTitle: String?
    let season_type_name: String?
    let first_ep: BangumiEpisode?
}

struct BangumiEpisode: Decodable {
    let ep_id: Int?
    let cover: String?
}

struct BangumiItem: Identifiable, Hashable {
    var id: Int
    var title: String
    var cover: String
    var indexShow: String
    var score: String
    var badge: String
    var subtitle: String
    var link: String
    var epID: Int?

    init(dto: BangumiItemDTO) {
        self.id = dto.season_id ?? dto.media_id ?? 0
        self.title = dto.title ?? "无标题"
        self.cover = ImageURL.fix(dto.cover)
        self.indexShow = dto.index_show ?? ""
        self.score = dto.score ?? ""
        self.badge = dto.badge ?? ""
        self.subtitle = dto.subTitle ?? ""
        self.link = dto.link ?? ""
        self.epID = dto.first_ep?.ep_id
    }
}

// MARK: - 番剧详情 / PGC

struct PGCResponse<Result: Decodable>: Decodable {
    let code: Int
    let message: String?
    let result: Result?
}

struct SeasonInfoData: Decodable {
    let season_id: Int?
    let season_title: String?
    let title: String?
    let cover: String?
    let evaluate: String?
    let episodes: [EpisodeDTO]?
    let stat: PGCStat?
}

struct EpisodeDTO: Decodable {
    let ep_id: Int?
    let id: Int?
    let aid: Int?
    let bvid: String?
    let cid: Int?
    let title: String?
    let long_title: String?
    let cover: String?
    let duration: Int?
    let pub_time: Int?
}

struct PGCStat: Decodable {
    let views: Int?
    let danmakus: Int?
    let likes: Int?
}

// MARK: - 弹幕

struct DanmakuItem {
    let time: Double
    let mode: Int
    let color: Int
    let text: String
    let fontSize: Double
}
