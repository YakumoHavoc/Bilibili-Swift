import Foundation
import CryptoKit

@MainActor
enum BiliAPI {
    // MARK: - 首页 / 热门 / 排行

    /// 首页推荐流
    static func recommend(freshIndex: Int, pageSize: Int = 12) async throws -> [VideoCard] {
        // 参数与网页端首页保持一致，并且必须带 wbi 签名：
        // 缺签名时服务端只会返回未登录的公共推荐，与网页端个性化内容差异很大。
        let data: FeedListData = try await BiliClient.shared.get(
            "https://api.bilibili.com/x/web-interface/wbi/index/top/feed/rcmd",
            params: [
                "web_location": "1430650",
                "y_num": "5",
                "fresh_type": "4",
                "feed_version": "V8",
                "fresh_idx": String(freshIndex),
                "fresh_idx_inc": "1",
                "homepage_ver": "1",
                "ps": String(pageSize),
                "last_y_num": "5",
                "screen": "1920-1080"
            ],
            referer: "https://www.bilibili.com/",
            signed: true
        )
        let items = data.items ?? []
        var seen = Set<String>()
        return items.compactMap { item -> VideoCard? in
            // 推荐流里混有直播、广告、专栏等非视频内容，直接映射会生成没有封面、
            // 没有标题的空卡片（表现为空白格子 / 黑块），这里只保留普通视频。
            guard item.goto == nil || item.goto == "av" else { return nil }
            guard item.bvid?.isEmpty == false || item.aid != nil else { return nil }
            guard item.title?.isEmpty == false else { return nil }
            let card = VideoCard(dto: item)
            // 没有封面的条目在深色主题下就是一块黑块，直接丢弃。
            guard !card.cover.isEmpty else { return nil }
            // 部分条目缺少 bvid 时会退化成相同的 id，ForEach 重复 id 会导致渲染异常。
            guard seen.insert(card.id).inserted else { return nil }
            return card
        }
    }

    /// 热门列表
    static func popular(page: Int) async throws -> [VideoCard] {
        let data: PopularListData = try await BiliClient.shared.get(
            "https://api.bilibili.com/x/web-interface/popular",
            params: ["ps": "20", "pn": String(page)]
        )
        return (data.list ?? []).map { VideoCard(dto: $0) }
    }

    /// 排行榜
    static func ranking(rid: Int) async throws -> [VideoCard] {
        let data: RankingListData = try await BiliClient.shared.get(
            "https://api.bilibili.com/x/web-interface/ranking/v2",
            params: ["rid": String(rid), "type": "all"]
        )
        return (data.list ?? []).map { VideoCard(dto: $0) }
    }

    // MARK: - 直播

    static func liveAreas() async throws -> [LiveParentArea] {
        let data: [LiveParentArea] = try await BiliClient.shared.get(
            "https://api.live.bilibili.com/room/v1/Area/getList",
            referer: "https://live.bilibili.com/"
        )
        return data
    }

    static func liveRooms(parentAreaID: Int, areaID: Int = 0, page: Int = 1) async throws -> [LiveRoom] {
        let data: LiveRoomListData = try await BiliClient.shared.get(
            "https://api.live.bilibili.com/room/v3/area/getRoomList",
            params: [
                "platform": "web",
                "parent_area_id": String(parentAreaID),
                "area_id": String(areaID),
                "sort_type": "online",
                "page": String(page),
                "page_size": "30"
            ],
            referer: "https://live.bilibili.com/"
        )
        return (data.list ?? []).map { LiveRoom(dto: $0) }
    }

    /// 直播间主播信息（昵称、头像、uid），用于播放界面显示头像并跳转主页。
    static func liveAnchor(roomID: Int) async throws -> LiveAnchor {
        struct Response: Decodable {
            struct Info: Decodable { let uid: Int?; let uname: String?; let face: String? }
            struct Payload: Decodable { let info: Info? }
            let data: Payload?
        }
        let raw = try await BiliClient.shared.getRaw(
            "https://api.live.bilibili.com/live_user/v1/UserInfo/get_anchor_in_room",
            params: ["roomid": String(roomID)],
            referer: "https://live.bilibili.com/\(roomID)"
        )
        let decoded = try JSONDecoder().decode(Response.self, from: raw)
        guard let info = decoded.data?.info else {
            throw BiliError.decoding("无法获取主播信息")
        }
        return LiveAnchor(mid: info.uid,
                          name: info.uname ?? "",
                          face: ImageURL.fix(info.face))
    }

    static func livePlayInfo(roomID: Int, qn: Int = 10000) async throws -> LivePlayInfoData {        try await BiliClient.shared.get(
            "https://api.live.bilibili.com/xlive/web-room/v2/index/getRoomPlayInfo",
            params: [
                "room_id": String(roomID),
                "protocol": "0,1",
                "format": "0,1,2",
                "codec": "0,1",
                "qn": String(qn),
                "platform": "web",
                // 与网页端一致；不带该参数时部分直播间不会返回杜比音轨。
                "dolby": "5"
            ],
            referer: "https://live.bilibili.com/\(roomID)"
        )
    }

    /// 直播间可选的清晰度：接口画质描述与 AVC/HLS 流实际支持画质的交集。
    static func liveQualities(from data: LivePlayInfoData) -> [LiveQuality] {
        guard let playurl = data.playurl_info?.playurl else { return [] }
        var supported = Set<Int>()
        for stream in playurl.stream ?? [] where stream.protocol_name == "http_hls" {
            for format in stream.format ?? [] {
                for codec in format.codec ?? [] where codec.codec_name == "avc" || codec.codec_name == nil {
                    if let current = codec.current_qn { supported.insert(current) }
                    for qn in codec.accept_qn ?? [] { supported.insert(qn) }
                }
            }
        }
        guard !supported.isEmpty else { return [] }

        let descs = playurl.g_qn_desc ?? []
        let list = descs.compactMap { desc -> LiveQuality? in
            guard let qn = desc.qn, supported.contains(qn) else { return nil }
            return LiveQuality(id: qn, title: desc.desc ?? liveQualityTitle(qn))
        }
        if !list.isEmpty {
            return list.sorted { $0.id > $1.id }
        }
        return supported.sorted(by: >).map { LiveQuality(id: $0, title: liveQualityTitle($0)) }
    }

    /// 服务端实际下发的清晰度（请求的画质不可用时会自动降级）。
    static func liveCurrentQuality(from data: LivePlayInfoData) -> Int? {
        for stream in data.playurl_info?.playurl?.stream ?? [] where stream.protocol_name == "http_hls" {
            for format in stream.format ?? [] {
                for codec in format.codec ?? [] where codec.codec_name == "avc" || codec.codec_name == nil {
                    if let current = codec.current_qn { return current }
                }
            }
        }
        return nil
    }

    /// 直播间支持的杜比全景声清晰度；不支持时为 nil。
    static func liveDolbyQuality(from data: LivePlayInfoData) -> Int? {
        guard let qn = data.playurl_info?.playurl?.dolby_qn, qn > 0 else { return nil }
        return qn
    }

    /// 直播流实际下发的音频编码，例如 mp4a.40.2（AAC）、ec-3（杜比数字+）。
    static func liveAudioCodecs(from data: LivePlayInfoData) -> [String] {
        var result: [String] = []
        for stream in data.playurl_info?.playurl?.stream ?? [] where stream.protocol_name == "http_hls" {
            for format in stream.format ?? [] {
                for codec in format.codec ?? [] {
                    guard let base = codec.audio_codecs?.base, !base.isEmpty else { continue }
                    if !result.contains(base) { result.append(base) }
                }
            }
        }
        return result
    }

    private static func liveQualityTitle(_ qn: Int) -> String {
        switch qn {
        case 30000: return "杜比"
        case 20000: return "4K"
        case 15000: return "2K"
        case 10000: return "原画"
        case 400: return "蓝光"
        case 250: return "超清"
        case 150: return "高清"
        case 80: return "流畅"
        default: return "\(qn)"
        }
    }

    /// 直播间最近的历史弹幕，用于进入房间时先铺满弹幕列表。
    static func liveHistoryDanmaku(roomID: Int, limit: Int = 20) async throws -> [LiveHistoryDanmaku] {
        let data: LiveHistoryDanmakuData = try await BiliClient.shared.get(
            "https://api.live.bilibili.com/xlive/web-room/v1/dM/gethistory",
            params: ["roomid": String(roomID)],
            referer: "https://live.bilibili.com/\(roomID)"
        )
        let items = (data.room ?? []) + (data.admin ?? [])
        return Array(items.suffix(limit))
    }

    /// 直播间仍在展示期内的醒目留言（Super Chat），进入房间时用来铺满 SC 区域。
    ///
    /// 服务端只返回尚未过期的留言，整场历史 SC 无法回溯。
    static func liveSuperChatHistory(roomID: Int) async throws -> [LiveSuperChat] {
        let data: LiveSuperChatHistoryData = try await BiliClient.shared.get(
            "https://api.live.bilibili.com/av/v1/SuperChat/getMessageList",
            params: ["room_id": String(roomID)],
            referer: "https://live.bilibili.com/\(roomID)"
        )
        return (data.list ?? []).compactMap { dto in
            guard let id = dto.id, id != 0, let text = dto.message, !text.isEmpty else { return nil }
            return LiveSuperChat(
                id: id,
                nickname: dto.user_info?.uname ?? "",
                face: dto.user_info?.face ?? "",
                price: dto.price ?? 0,
                background: dto.background_color ?? "#3A6B9B",
                foreground: dto.font_color ?? "",
                text: text,
                duration: dto.time ?? 60,
                ts: dto.ts ?? dto.start_time ?? 0
            )
        }
    }

    /// 直播流候选地址（按优先级排序）。
    ///
    /// 同一房间会返回多个 CDN 节点，且不同节点速度差异可能达十几秒，
    /// 因此这里把所有可用节点都交给上层做延迟探测，而不是只取第一个。
    /// AVFoundation 不支持 FLV，只保留 HLS（ts 优先，其次 fmp4）。
    static func liveStreamCandidates(from data: LivePlayInfoData) -> [LiveStreamCandidate] {
        guard let streams = data.playurl_info?.playurl?.stream else { return [] }

        func formatRank(_ name: String?) -> Int {
            switch name {
            case "ts": return 0
            case "fmp4": return 1
            default: return 2
            }
        }

        var result: [LiveStreamCandidate] = []
        for stream in streams where stream.protocol_name == "http_hls" {
            let formats = (stream.format ?? []).sorted {
                formatRank($0.format_name) < formatRank($1.format_name)
            }
            for format in formats {
                // 只保留 AVC：HEVC 在直播场景更容易出现兼容问题。
                guard let codec = format.codec?.first(where: { $0.codec_name == "avc" || $0.codec_name == nil }),
                      let base = codec.base_url else { continue }
                let name = format.format_name ?? "ts"
                for info in codec.url_info ?? [] {
                    let url: String
                    if base.hasPrefix("http") {
                        url = base + (info.extra ?? "")
                    } else if let host = info.host {
                        url = host + base + (info.extra ?? "")
                    } else {
                        continue
                    }
                    if !result.contains(where: { $0.url == url }) {
                        result.append(LiveStreamCandidate(url: url, format: name))
                    }
                }
            }
        }
        return result
    }

    // MARK: - 番剧 / 影视

    static func bangumi(seasonType: Int, type: Int = 1, area: String = "all",
                        year: String = "all", sort: Int = 0, page: Int = 1) async throws -> BangumiIndexData {
        try await BiliClient.shared.get(
            "https://api.bilibili.com/pgc/season/index/result",
            params: [
                "season_type": String(seasonType),
                "st": "1",
                "sort": String(sort),
                "page": String(page),
                "pagesize": "24",
                "type": String(type),
                "area": area,
                "year": year
            ],
            referer: "https://www.bilibili.com/"
        )
    }

    // MARK: - 搜索

    /// 搜索联想词：输入框聚焦后边打字边给出的候选。
    static func searchSuggestions(term: String) async throws -> [String] {
        // 该接口返回的是 result.tag，与通用 data 包装不同，因此直接取原始数据解析。
        struct SuggestResponse: Decodable {
            struct Result: Decodable { let tag: [Tag]? }
            struct Tag: Decodable { let value: String? }
            let result: Result?
        }
        let raw = try await BiliClient.shared.getRaw(
            "https://s.search.bilibili.com/main/suggest",
            params: ["term": term, "main_ver": "v1", "highlight": ""],
            referer: "https://search.bilibili.com/"
        )
        let decoded = try JSONDecoder().decode(SuggestResponse.self, from: raw)
        return (decoded.result?.tag ?? []).compactMap(\.value).filter { !$0.isEmpty }
    }

    /// 全站热搜词。
    static func hotSearchWords() async throws -> [String] {
        let data: HotSearchData = try await BiliClient.shared.get(
            "https://api.bilibili.com/x/web-interface/search/square",
            params: ["limit": "10"]
        )
        return (data.trending?.list ?? []).compactMap { $0.show_name ?? $0.keyword }
    }

    static func searchVideos(keyword: String, page: Int = 1, sort: String = "totalrank") async throws -> SearchData {
        let data: SearchData = try await BiliClient.shared.get(
            "https://api.bilibili.com/x/web-interface/wbi/search/type",
            params: [
                "search_type": "video",
                "keyword": keyword,
                "page": String(page),
                "page_size": "20",
                "order": sort,
                "duration": "0",
                "tids": "0"
            ],
            referer: "https://search.bilibili.com/",
            signed: true
        )
        guard data.result != nil else {
            throw BiliError.api(code: -352, message: "搜索请求过于频繁，请稍后再试")
        }
        return data
    }

    static func searchUsers(keyword: String, page: Int = 1) async throws -> SearchUserData {
        let data: SearchUserData = try await BiliClient.shared.get(
            "https://api.bilibili.com/x/web-interface/wbi/search/type",
            params: [
                "search_type": "bili_user",
                "keyword": keyword,
                "page": String(page),
                "page_size": "20"
            ],
            referer: "https://search.bilibili.com/",
            signed: true
        )
        guard data.result != nil else {
            throw BiliError.api(code: -352, message: "搜索请求过于频繁，请稍后再试")
        }
        return data
    }

    // MARK: - 视频详情 / 播放地址

    static func videoDetail(identifier: String) async throws -> VideoDetailData {
        let isBVID = identifier.lowercased().hasPrefix("bv")
        let params = isBVID ? ["bvid": identifier] : ["aid": identifier.lowercased().replacingOccurrences(of: "av", with: "")]
        return try await BiliClient.shared.get(
            "https://api.bilibili.com/x/web-interface/view",
            params: params,
            referer: "https://www.bilibili.com/video/\(identifier)"
        )
    }

    /// 轻量探测视频是否为充电专属：列表接口没有该字段时用于卡片兜底标记。
    static func videoChargeFlag(bvid: String, cid: Int?) async throws -> Bool {
        if let cid, cid > 0 {
            let data: ChargeProbeData = try await BiliClient.shared.get(
                "https://api.bilibili.com/x/player/v2",
                params: ["bvid": bvid, "cid": String(cid)],
                referer: "https://www.bilibili.com/video/\(bvid)/"
            )
            return data.is_upower_exclusive == true
        }
        let data: ChargeProbeData = try await BiliClient.shared.get(
            "https://api.bilibili.com/x/web-interface/view",
            params: ["bvid": bvid],
            referer: "https://www.bilibili.com/video/\(bvid)/"
        )
        return data.is_upower_exclusive == true
    }

    /// 播放器信息：章节分段与充电专属视频提示。
    static func videoPlayerInfo(aid: Int, cid: Int) async throws -> PlayerInfoData {
        try await BiliClient.shared.get(
            "https://api.bilibili.com/x/player/wbi/v2",
            params: ["aid": String(aid), "cid": String(cid)],
            referer: "https://www.bilibili.com/video/av\(aid)",
            signed: true
        )
    }

    /// 视频章节（分段）：UP 主在稿件里划分的时间点，来自播放器信息接口。
    static func videoChapters(aid: Int, cid: Int) async throws -> [VideoChapter] {
        let data = try await videoPlayerInfo(aid: aid, cid: cid)
        return (data.view_points ?? [])
            .compactMap { point in
                guard let start = point.from else { return nil }
                let title = (point.content ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty else { return nil }
                return VideoChapter(id: Int(start), start: start, end: point.to ?? start, title: title)
            }
            .sorted { $0.start < $1.start }
    }

    static func playURL(bvid: String, cid: Int, quality: Int = 80, fnval: Int = 4048) async throws -> PlayURLData {
        try await BiliClient.shared.get(
            "https://api.bilibili.com/x/player/playurl",
            params: [
                "bvid": bvid,
                "cid": String(cid),
                "qn": String(quality),
                "fnval": String(fnval),
                "fnver": "0",
                "fourk": fnval == 4048 ? "1" : "0"
            ],
            referer: "https://www.bilibili.com/video/\(bvid)"
        )
    }

    // MARK: - 番剧详情 / 播放

    static func seasonInfo(epID: Int) async throws -> SeasonInfoData {
        guard let url = URL(string: "https://api.bilibili.com/pgc/view/web/season?ep_id=\(epID)") else {
            throw BiliError.invalidURL
        }
        var request = BiliClient.shared.makeRequest(url: url, referer: "https://www.bilibili.com/bangumi/play/ep\(epID)")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, _) = try await BiliClient.shared.session.data(for: request)
        let wrapper = try JSONDecoder().decode(PGCResponse<SeasonInfoData>.self, from: data)
        guard let payload = wrapper.result else {
            throw BiliError.api(code: wrapper.code, message: wrapper.message ?? "")
        }
        return payload
    }

    static func bangumiPlayURL(epID: Int, cid: Int, quality: Int = 80, fnval: Int = 4048) async throws -> PlayURLData {
        guard let url = URL(string: "https://api.bilibili.com/pgc/player/web/playurl") else {
            throw BiliError.invalidURL
        }
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "ep_id", value: String(epID)),
            URLQueryItem(name: "cid", value: String(cid)),
            URLQueryItem(name: "qn", value: String(quality)),
            URLQueryItem(name: "fnval", value: String(fnval)),
            URLQueryItem(name: "fnver", value: "0"),
            URLQueryItem(name: "fourk", value: fnval == 4048 ? "1" : "0")
        ]
        guard let finalURL = components?.url else { throw BiliError.invalidURL }
        var request = BiliClient.shared.makeRequest(url: finalURL, referer: "https://www.bilibili.com/bangumi/play/ep\(epID)")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, _) = try await BiliClient.shared.session.data(for: request)
        let wrapper = try JSONDecoder().decode(PGCResponse<PlayURLData>.self, from: data)
        guard let payload = wrapper.result else {
            throw BiliError.api(code: wrapper.code, message: wrapper.message ?? "")
        }
        return payload
    }

    // MARK: - 用户

    static func fetchNav() async -> NavData? {
        guard let url = URL(string: "https://api.bilibili.com/x/web-interface/nav") else { return nil }
        let request = BiliClient.shared.makeRequest(url: url, referer: BiliClient.webReferer)
        guard let (data, _) = try? await BiliClient.shared.session.data(for: request),
              let wrapper = try? JSONDecoder().decode(BiliResponse<NavData>.self, from: data),
              let payload = wrapper.data,
              payload.isLogin == true else {
            return nil
        }
        BiliClient.shared.persistCookies()
        return payload
    }

    // MARK: - 我的

    static func history(max: Int? = nil, viewAt: Int? = nil) async throws -> HistoryData {
        var params = ["ps": "30", "business": ""]
        if let max { params["max"] = String(max) }
        if let viewAt { params["view_at"] = String(viewAt) }
        return try await BiliClient.shared.get(
            "https://api.bilibili.com/x/web-interface/history/cursor",
            params: params,
            referer: "https://www.bilibili.com/account/history"
        )
    }

    /// 搜索历史记录（视频投稿）。
    static func searchHistory(keyword: String, page: Int = 1) async throws -> HistorySearchData {
        try await BiliClient.shared.get(
            "https://api.bilibili.com/x/web-interface/history/search",
            params: [
                "keyword": keyword,
                "business": "archive",
                "pn": String(page),
                "ps": "20"
            ],
            referer: "https://www.bilibili.com/account/history"
        )
    }

    // MARK: - 视频互动（点赞 / 投币 / 收藏）

    static func videoRelation(bvid: String) async throws -> VideoRelationData {
        try await BiliClient.shared.get(
            "https://api.bilibili.com/x/web-interface/archive/relation",
            params: ["bvid": bvid],
            referer: "https://www.bilibili.com/video/\(bvid)/"
        )
    }

    static func likeVideo(aid: Int, like: Bool) async throws -> Int {
        try await BiliClient.shared.postForm(
            "https://api.bilibili.com/x/web-interface/archive/like",
            params: ["aid": String(aid), "like": like ? "1" : "2"],
            referer: "https://www.bilibili.com/"
        )
    }

    static func addCoin(aid: Int) async throws -> Int {
        try await BiliClient.shared.postForm(
            "https://api.bilibili.com/x/web-interface/coin/add",
            params: ["aid": String(aid), "multiply": "1", "select_like": "0"],
            referer: "https://www.bilibili.com/"
        )
    }

    static func favoriteVideo(aid: Int, folderID: Int, add: Bool) async throws -> Int {
        var params = ["rid": String(aid), "type": "2"]
        params[add ? "add_media_ids" : "del_media_ids"] = String(folderID)
        return try await BiliClient.shared.postForm(
            "https://api.bilibili.com/x/v3/fav/resource/deal",
            params: params,
            referer: "https://www.bilibili.com/"
        )
    }

    // MARK: - 推荐反馈

    /// 相关视频推荐（最多 40 条）。
    static func relatedVideos(bvid: String) async throws -> [VideoCard] {
        let items: [FeedVideoDTO] = try await BiliClient.shared.get(
            "https://api.bilibili.com/x/web-interface/archive/related",
            params: ["bvid": bvid],
            referer: "https://www.bilibili.com/video/\(bvid)/"
        )
        return items.map(VideoCard.init(dto:))
    }

    /// 推荐反馈：reasonID 1 为「内容不感兴趣」，4 为「不想看此 UP 主」。
    /// 该接口由 WBI 签名保护，故需要 signed。
    static func feedbackDislike(aid: Int, upMid: Int, reasonID: Int) async throws -> Int {
        try await BiliClient.shared.postForm(
            "https://api.bilibili.com/x/web-interface/feedback/dislike",
            params: [
                "app_id": "100",
                "platform": "5",
                "from_spmid": "",
                "spmid": "333.1007.0.0",
                "feedback_page": "1",
                "goto": "av",
                "id": String(aid),
                "mid": String(upMid),
                "track_id": "",
                "reason_id": String(reasonID)
            ],
            referer: "https://www.bilibili.com/",
            signed: true
        )
    }

    static func favoriteFolders(mid: Int) async throws -> FavoriteFolderData {
        try await BiliClient.shared.get(
            "https://api.bilibili.com/x/v3/fav/folder/created/list-all",
            params: ["up_mid": String(mid), "web_location": "333.1387"],
            referer: "https://www.bilibili.com/account/favlist"
        )
    }

    /// 查询某个收藏夹里的全部内容 id，用于回显视频已收藏在哪些收藏夹。
    /// 接口未返回可用数据时返回空集合，不影响收藏夹列表展示。
    static func favoriteFolderMediaIDs(mediaID: Int) async throws -> Set<Int> {
        let raw = try await BiliClient.shared.getRaw(
            "https://api.bilibili.com/x/v3/fav/resource/ids",
            params: ["media_id": String(mediaID), "platform": "web"],
            referer: "https://www.bilibili.com/account/favlist"
        )
        guard let json = try JSONSerialization.jsonObject(with: raw) as? [String: Any],
              (json["code"] as? Int) == 0 else { return [] }
        var ids = Set<Int>()
        if let list = json["data"] as? [Int] {
            ids.formUnion(list)
        } else if let items = json["data"] as? [[String: Any]] {
            for item in items {
                if let id = item["id"] as? Int {
                    ids.insert(id)
                } else if let aid = item["aid"] as? Int {
                    ids.insert(aid)
                }
            }
        }
        return ids
    }

    static func favoriteList(mediaID: Int, page: Int = 1) async throws -> FavoriteListData {
        try await BiliClient.shared.get(
            "https://api.bilibili.com/x/v3/fav/resource/list",
            params: [
                "media_id": String(mediaID),
                "pn": String(page),
                "ps": "20",
                "keyword": "",
                "order": "mtime",
                "type": "0",
                "tid": "0",
                "platform": "web"
            ],
            referer: "https://www.bilibili.com/account/favlist"
        )
    }

    static func watchLater() async throws -> ToViewData {
        try await BiliClient.shared.get(
            "https://api.bilibili.com/x/v2/history/toview/web",
            referer: "https://www.bilibili.com/watchlater/"
        )
    }

    /// 把视频加入稍后再看，返回接口 code（0 为成功）。
    static func addWatchLater(aid: Int) async throws -> Int {
        try await BiliClient.shared.postForm(
            "https://api.bilibili.com/x/v2/history/toview/add",
            params: ["aid": String(aid)],
            referer: "https://www.bilibili.com/watchlater/"
        )
    }

    /// UP 主空间页展示的所在地（个人资料里自行填写）。
    ///
    /// 网页接口不返回该字段，只能走 App 端的空间接口（需要 appkey 签名）。
    static func spacePlace(mid: Int) async -> String? {
        let appKey = "1d8b6e7d45233436"
        let appSecret = "560c52ccd288fed045859ed18bffd973"
        var fields = [
            "vmid": String(mid),
            "appkey": appKey,
            "ts": String(Int(Date().timeIntervalSince1970)),
            "mobi_app": "android",
            "platform": "android",
            "build": "7000000"
        ]
        let query = fields.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: "&")
        let digest = Insecure.MD5.hash(data: Data((query + appSecret).utf8))
        fields["sign"] = digest.map { String(format: "%02x", $0) }.joined()
        let body = fields.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: "&")
        let data: AppSpaceData? = try? await BiliClient.shared.get(
            "https://app.bilibili.com/x/v2/space?" + body,
            referer: "https://space.bilibili.com/\(mid)"
        )
        guard let place = data?.card?.place?.trimmingCharacters(in: .whitespaces), !place.isEmpty else {
            return nil
        }
        return place
    }

    // MARK: - 动态

    static func dynamicFeed(type: String = "all", offset: String? = nil) async throws -> DynamicFeedData {
        var params = [
            "type": type,
            "timezone_offset": "-480",
            "platform": "web",
            "features": "itemOpusStyle,listOnlyfans,opusBigCover,onlyfansVote,decorationCard,onlyfansAssetsV2,ugcDelete,onlyfansQaCard"
        ]
        if let offset { params["offset"] = offset }
        return try await BiliClient.shared.get(
            "https://api.bilibili.com/x/polymer/web-dynamic/v1/feed/all",
            params: params,
            referer: "https://t.bilibili.com/"
        )
    }

    /// 指定 UP 主的动态流（用于在动态页内直接查看某个 UP 主的动态）。
    static func spaceDynamics(mid: Int, offset: String? = nil) async throws -> DynamicFeedData {
        var params = [
            "host_mid": String(mid),
            "timezone_offset": "-480",
            "platform": "web",
            "features": "itemOpusStyle,listOnlyfans,opusBigCover,onlyfansVote,decorationCard,onlyfansAssetsV2,ugcDelete,onlyfansQaCard"
        ]
        if let offset { params["offset"] = offset }
        return try await BiliClient.shared.get(
            "https://api.bilibili.com/x/polymer/web-dynamic/v1/feed/space",
            params: params,
            referer: "https://space.bilibili.com/\(mid)/dynamic"
        )
    }

    static func followings(mid: Int, page: Int = 1, pageSize: Int = 30) async throws -> FollowingsData {
        try await BiliClient.shared.get(
            "https://api.bilibili.com/x/relation/followings",
            params: [
                "vmid": String(mid),
                "pn": String(page),
                "ps": String(pageSize),
                "order": "attention"
            ],
            referer: "https://space.bilibili.com/"
        )
    }

    /// 关注的主播当前正在直播的列表（接口每页最多 20 条，需要配合 page 翻页）
    static func followingLiveFeed(page: Int = 1) async throws -> LiveFeedData {
        try await BiliClient.shared.get(
            "https://api.live.bilibili.com/relation/v1/feed/feed_list",
            params: ["page": String(page)],
            referer: "https://live.bilibili.com/"
        )
    }

    /// 全部正在直播的已关注主播：逐页拉取，直到某页为空。
    static func allFollowingLiveRooms() async throws -> [FollowingLiveRoom] {
        var result: [FollowingLiveRoom] = []
        var seen = Set<Int>()
        var page = 1
        while page <= 20 {
            let data = try await followingLiveFeed(page: page)
            let items = (data.list ?? []).map { FollowingLiveRoom(dto: $0) }
            let unique = items.filter { $0.id != 0 && seen.insert($0.id).inserted }
            result.append(contentsOf: unique)
            if items.isEmpty || unique.isEmpty { break }
            page += 1
        }
        return result
    }

    // MARK: - UP 主空间

    static func spaceInfo(mid: Int) async throws -> SpaceInfoData {
        try await BiliClient.shared.get(
            "https://api.bilibili.com/x/space/wbi/acc/info",
            params: ["mid": String(mid), "platform": "web"],
            referer: "https://space.bilibili.com/\(mid)",
            signed: true
        )
    }

    /// 粉丝数 / 关注数，公开接口，无需登录。
    static func relationStat(mid: Int) async throws -> RelationStatData {
        try await BiliClient.shared.get(
            "https://api.bilibili.com/x/relation/stat",
            params: ["vmid": String(mid)],
            referer: "https://space.bilibili.com/\(mid)"
        )
    }

    // MARK: - 关注 / 分组

    /// 与某个用户的关系：是否已关注、在哪个关注分组。
    static func relationDetail(mid: Int) async throws -> RelationDetail {
        try await BiliClient.shared.get(
            "https://api.bilibili.com/x/relation",
            params: ["fid": String(mid)],
            referer: "https://space.bilibili.com/\(mid)"
        )
    }

    /// 关注 / 取关某个用户。
    static func modifyRelation(mid: Int, follow: Bool) async throws -> Int {
        try await BiliClient.shared.postForm(
            "https://api.bilibili.com/x/relation/modify",
            params: ["fid": String(mid), "act": follow ? "1" : "2", "re_src": "11"],
            referer: "https://space.bilibili.com/\(mid)"
        )
    }

    /// 拉黑 / 取消拉黑：`x/relation/modify` 的 act 5 为拉黑、6 为取消拉黑。
    static func blockUser(mid: Int, block: Bool) async throws -> Int {
        try await BiliClient.shared.postForm(
            "https://api.bilibili.com/x/relation/modify",
            params: ["fid": String(mid), "act": block ? "5" : "6", "re_src": "11"],
            referer: "https://space.bilibili.com/\(mid)"
        )
    }

    /// 关注分组列表（含特别关注与默认分组）。
    static func followingTags() async throws -> [FollowingTag] {
        try await BiliClient.shared.get(
            "https://api.bilibili.com/x/relation/tags",
            referer: "https://space.bilibili.com/"
        )
    }

    /// 批量把用户移动到指定分组：`beforeTagids` 为原分组、`afterTagids` 为目标分组，多个用逗号分隔。
    /// `re_src` 是该接口的必填来源标识，缺少时服务端会返回 -400。
    static func moveUsersToTags(fids: [Int], beforeTagids: [Int], afterTagids: [Int]) async throws -> Int {
        try await BiliClient.shared.postForm(
            "https://api.bilibili.com/x/relation/tags/moveUsers",
            params: [
                "fids": fids.map(String.init).joined(separator: ","),
                "beforeTagids": beforeTagids.map(String.init).joined(separator: ","),
                "afterTagids": afterTagids.map(String.init).joined(separator: ","),
                "re_src": "11"
            ],
            referer: "https://space.bilibili.com/"
        )
    }

    /// 粉丝列表（需要登录，接口有风控，需 wbi 签名）。
    static func spaceFans(mid: Int, page: Int = 1, pageSize: Int = 30) async throws -> SpaceUserListData {
        try await BiliClient.shared.get(
            "https://api.bilibili.com/x/relation/fans",
            params: [
                "vmid": String(mid),
                "pn": String(page),
                "ps": String(pageSize),
                "order": "desc"
            ],
            referer: "https://space.bilibili.com/\(mid)/fans/fans",
            signed: true
        )
    }

    /// 关注列表（需要登录，对方未公开时接口会报错）。
    /// 注意：该接口不支持按分组过滤（传入 `tagid` 会被忽略，始终返回全部关注），
    /// 分组内成员请使用 `followingsInTag`。
    static func spaceFollowings(mid: Int, page: Int = 1, pageSize: Int = 30) async throws -> SpaceUserListData {
        try await BiliClient.shared.get(
            "https://api.bilibili.com/x/relation/followings",
            params: [
                "vmid": String(mid),
                "pn": String(page),
                "ps": String(pageSize),
                "order": "attention"
            ],
            referer: "https://space.bilibili.com/\(mid)/fans/follow",
            signed: true
        )
    }

    /// 某个关注分组内的成员列表。
    /// 接口与其他列表接口不同：`data` 直接是用户数组，没有分页总数。
    static func followingsInTag(mid: Int, tagID: Int,
                                page: Int = 1, pageSize: Int = 30) async throws -> SpaceUserListData {
        let list: [SpaceUserDTO] = try await BiliClient.shared.get(
            "https://api.bilibili.com/x/relation/tag",
            params: [
                "mid": String(mid),
                "tagid": String(tagID),
                "pn": String(page),
                "ps": String(pageSize)
            ],
            referer: "https://space.bilibili.com/\(mid)/fans/follow",
            signed: true
        )
        return SpaceUserListData(list: list, count: nil, total: nil)
    }

    static func spaceVideos(mid: Int, page: Int = 1) async throws -> SpaceVideoData {
        try await BiliClient.shared.get(
            "https://api.bilibili.com/x/space/wbi/arc/search",
            params: [
                "mid": String(mid),
                "ps": "30",
                "pn": String(page),
                "order": "pubdate",
                "platform": "web",
                "web_location": "1550101"
            ],
            referer: "https://space.bilibili.com/\(mid)/video",
            signed: true
        )
    }

    /// UP 主的合集与系列列表（两者混在同一分页里返回）。
    static func spaceCollections(mid: Int, page: Int = 1) async throws -> SpaceCollectionData {
        try await BiliClient.shared.get(
            "https://api.bilibili.com/x/polymer/web-space/seasons_series_list",
            params: [
                "mid": String(mid),
                "page_num": String(page),
                "page_size": "20"
            ],
            referer: "https://space.bilibili.com/\(mid)/seasons"
        )
    }

    /// 合集内的视频列表。
    static func spaceSeasonArchives(mid: Int, seasonID: Int, page: Int = 1) async throws -> SpaceArchiveData {
        try await BiliClient.shared.get(
            "https://api.bilibili.com/x/polymer/web-space/seasons_archives_list",
            params: [
                "mid": String(mid),
                "season_id": String(seasonID),
                "page_num": String(page),
                "page_size": "30"
            ],
            referer: "https://space.bilibili.com/\(mid)/seasons"
        )
    }

    /// 系列内的视频列表（系列仍使用旧接口）。
    static func spaceSeriesArchives(mid: Int, seriesID: Int, page: Int = 1) async throws -> SpaceArchiveData {
        try await BiliClient.shared.get(
            "https://api.bilibili.com/x/series/archives",
            params: [
                "mid": String(mid),
                "series_id": String(seriesID),
                "pn": String(page),
                "ps": "30"
            ],
            referer: "https://space.bilibili.com/\(mid)/seasons"
        )
    }

    /// 按昵称查用户 mid：仅接受昵称完全一致的结果，避免跳到同名的其他人。
    static func userMid(named name: String) async -> Int? {
        guard let data = try? await BiliClient.shared.get(
            "https://api.bilibili.com/x/web-interface/wbi/search/type",
            params: ["search_type": "bili_user", "keyword": name, "page": "1"],
            referer: "https://search.bilibili.com/",
            as: UserSearchData.self
        ) else { return nil }
        let target = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return data.result?.first { $0.uname == target }?.mid
    }

    // MARK: - 评论

    static func replies(aid: Int, page: Int = 1, sort: Int = 2) async throws -> ReplyData {
        try await BiliClient.shared.get(
            "https://api.bilibili.com/x/v2/reply",
            params: [
                "type": "1",
                "oid": String(aid),
                "sort": String(sort),
                "ps": "20",
                "pn": String(page)
            ],
            referer: "https://www.bilibili.com/video/av\(aid)"
        )
    }

    /// 动态评论。
    ///
    /// 评论接口的 `oid` 不是动态 id：必须使用 feed 里 `basic.comment_id_str`
    /// 与 `basic.comment_type`（视频=1、图文=11、转发=17 等），否则会返回 -404。
    static func dynamicReplies(oid: String, commentType: Int,
                               refererID: String, page: Int = 1) async throws -> ReplyData {
        try await BiliClient.shared.get(
            "https://api.bilibili.com/x/v2/reply",
            params: [
                "type": String(commentType),
                "oid": oid,
                "sort": "2",
                "ps": "20",
                "pn": String(page)
            ],
            referer: "https://t.bilibili.com/\(refererID)"
        )
    }

    /// 发表评论；回复他人时传 `root`（根评论 rpid）与 `parent`（被回复的 rpid）。
    static func addReply(aid: Int, message: String,
                         root: Int? = nil, parent: Int? = nil) async throws -> Int {
        var params: [String: String] = [
            "oid": String(aid),
            "type": "1",
            "message": message,
            "plat": "1",
            "ordering": "heat"
        ]
        if let root { params["root"] = String(root) }
        if let parent { params["parent"] = String(parent) }
        return try await BiliClient.shared.postForm(
            "https://api.bilibili.com/x/v2/reply/add",
            params: params,
            referer: "https://www.bilibili.com/video/av\(aid)"
        )
    }

    /// 点赞 / 取消点赞评论。
    static func likeReply(aid: Int, rpid: Int, liked: Bool) async throws -> Int {
        try await BiliClient.shared.postForm(
            "https://api.bilibili.com/x/v2/reply/action",
            params: [
                "oid": String(aid),
                "type": "1",
                "rpid": String(rpid),
                // 传当前状态：已赞时 action=0 取消点赞，未赞时 action=1 点赞。
                "action": liked ? "0" : "1"
            ],
            referer: "https://www.bilibili.com/video/av\(aid)"
        )
    }

    /// 获取投票动态的投票信息（新版 OPUS 富文本投票节点只给 vote_id，需要再查详情）。
    static func voteInfo(voteID: Int) async throws -> DynamicVote? {
        let data: VoteInfoData = try await BiliClient.shared.get(
            "https://api.bilibili.com/x/vote/vote_info",
            params: ["vote_id": String(voteID)],
            referer: "https://www.bilibili.com/h5/vote?vote_id=\(voteID)"
        )
        return data.vote_info
    }

    /// 某条评论下的回复（楼中楼）。
    static func replyReplies(aid: Int, root: Int, page: Int = 1) async throws -> ReplyData {
        try await BiliClient.shared.get(
            "https://api.bilibili.com/x/v2/reply/reply",
            params: [
                "oid": String(aid),
                "type": "1",
                "root": String(root),
                "ps": "20",
                "pn": String(page)
            ],
            referer: "https://www.bilibili.com/video/av\(aid)"
        )
    }

    /// 动态等非视频内容的评论回复（楼中楼），oid 与 type 必须和主评论接口一致。
    static func replyReplies(oid: String, commentType: Int, root: Int,
                             refererID: String, page: Int = 1) async throws -> ReplyData {
        try await BiliClient.shared.get(
            "https://api.bilibili.com/x/v2/reply/reply",
            params: [
                "oid": oid,
                "type": String(commentType),
                "root": String(root),
                "ps": "20",
                "pn": String(page)
            ],
            referer: "https://t.bilibili.com/\(refererID)"
        )
    }

    /// 删除自己的评论或回复。
    static func deleteReply(aid: Int, rpid: Int) async throws -> Int {
        try await BiliClient.shared.postForm(
            "https://api.bilibili.com/x/v2/reply/del",
            params: [
                "oid": String(aid),
                "type": "1",
                "rpid": String(rpid)
            ],
            referer: "https://www.bilibili.com/video/av\(aid)"
        )
    }

    // MARK: - 直播间互动

    /// 发送直播弹幕。成功与否由返回的 code 判断（0 为成功）。
    static func sendLiveDanmaku(roomID: Int, message: String) async throws -> Int {
        let csrf = BiliClient.shared.cookieValue("bili_jct") ?? ""
        return try await BiliClient.shared.postForm(
            "https://api.live.bilibili.com/msg/send",
            params: [
                "bubble": "0",
                "msg": message,
                "color": "16777215",
                "mode": "1",
                "fontsize": "25",
                "rnd": String(Int(Date().timeIntervalSince1970)),
                "roomid": String(roomID),
                "csrf_token": csrf,
                "reply_mid": "0",
                "statistics": "{\"appId\":100,\"platform\":5}"
            ],
            referer: "https://live.bilibili.com/\(roomID)"
        )
    }

    /// 当前账号的粉丝勋章墙。
    static func liveMedals() async throws -> [LiveMedal] {
        let mid = BiliClient.shared.cookieValue("DedeUserID") ?? ""
        let data: LiveMedalWallData = try await BiliClient.shared.get(
            "https://api.live.bilibili.com/xlive/web-ucenter/user/MedalWall",
            params: ["target_id": mid, "web_location": "333.1387"],
            referer: "https://live.bilibili.com/"
        )
        return (data.list ?? []).compactMap { $0.medal_info }
    }

    /// 佩戴 / 摘下粉丝勋章（`medalID` 传 0 表示摘下）。
    static func wearLiveMedal(medalID: Int) async throws -> Int {
        try await BiliClient.shared.postForm(
            "https://api.live.bilibili.com/xlive/web-room/v1/fansMedal/wear",
            params: ["medal_id": String(medalID)],
            referer: "https://live.bilibili.com/"
        )
    }

    // MARK: - 观看历史

    /// 上报视频观看进度，写入账号的历史记录（登录后生效）。
    static func reportVideoHistory(aid: Int, cid: Int, progress: Double) async {
        _ = try? await BiliClient.shared.postForm(
            "https://api.bilibili.com/x/v2/history/report",
            params: [
                "aid": String(aid),
                "cid": String(cid),
                "progress": String(max(0, Int(progress))),
                "platform": "android"
            ],
            referer: "https://www.bilibili.com/video/av\(aid)"
        )
    }

    /// 上报进入直播间，写入直播观看记录（登录后生效）。
    static func reportLiveEntry(roomID: Int) async {
        _ = try? await BiliClient.shared.postForm(
            "https://api.live.bilibili.com/room/v1/Room/room_entry_action",
            params: [
                "room_id": String(roomID),
                "platform": "web"
            ],
            referer: "https://live.bilibili.com/\(roomID)"
        )
    }

    // MARK: - 消息中心

    static func replyMessages() async throws -> [MsgFeedReplyItem] {
        let data: MsgFeedList<MsgFeedReplyItem> = try await BiliClient.shared.get(
            "https://api.bilibili.com/x/msgfeed/reply",
            params: ["platform": "web", "build": "0", "mobi_app": "web"],
            referer: "https://message.bilibili.com/"
        )
        return data.items ?? []
    }

    static func atMessages() async throws -> [MsgFeedAtItem] {
        let data: MsgFeedList<MsgFeedAtItem> = try await BiliClient.shared.get(
            "https://api.bilibili.com/x/msgfeed/at",
            params: ["platform": "web", "build": "0", "mobi_app": "web"],
            referer: "https://message.bilibili.com/"
        )
        return data.items ?? []
    }

    static func likeMessages() async throws -> [MsgFeedLikeItem] {
        let data: MsgLikeFeedData = try await BiliClient.shared.get(
            "https://api.bilibili.com/x/msgfeed/like",
            params: ["platform": "web", "build": "0", "mobi_app": "web"],
            referer: "https://message.bilibili.com/"
        )
        return data.total?.items ?? []
    }

    /// 私信会话列表。
    static func messageSessions() async throws -> [MsgSession] {
        let data: MsgSessionData = try await BiliClient.shared.get(
            "https://api.vc.bilibili.com/session_svr/v1/session_svr/get_sessions",
            params: ["session_type": "1", "group_id": "0", "build": "0", "mobi_app": "web"],
            referer: "https://message.bilibili.com/"
        )
        return data.session_list ?? []
    }

    /// 批量获取用户名片（昵称、头像），用于会话列表。
    static func userCards(uids: [Int]) async throws -> [MsgUserCard] {
        guard !uids.isEmpty else { return [] }
        let list: [MsgUserCard] = try await BiliClient.shared.get(
            "https://api.vc.bilibili.com/account/v1/user/cards",
            params: ["uids": uids.map(String.init).joined(separator: ",")],
            referer: "https://message.bilibili.com/"
        )
        return list
    }

    /// 某个会话的消息记录。
    static func conversationMessages(talkerID: Int) async throws -> [MsgConversationMessage] {
        let data: MsgMessagesData = try await BiliClient.shared.get(
            "https://api.vc.bilibili.com/svr_sync/v1/svr_sync/fetch_session_msgs",
            params: ["talker_id": String(talkerID), "session_type": "1", "size": "30"],
            referer: "https://message.bilibili.com/"
        )
        return data.messages ?? []
    }

    /// 表情面板：返回 [表情名] → 图片地址与是否付费表情。
    static func emotePanel() async throws -> [String: EmoteInfo] {
        let data: EmotePanelData = try await BiliClient.shared.get(
            "https://api.bilibili.com/x/emote/user/panel/web",
            params: ["business": "reply"],
            referer: "https://www.bilibili.com/"
        )
        var map: [String: EmoteInfo] = [:]
        for package in data.packages ?? [] {
            let isPaid = (package.type ?? 0) == 3
            for emote in package.emote ?? [] {
                guard let text = emote.text, !text.isEmpty, let url = emote.url, !url.isEmpty else { continue }
                // 付费表情的 text 自带方括号，普通表情则不带，统一成 [表情名] 形式。
                let key = text.hasPrefix("[") ? text : "[\(text)]"
                map[key] = EmoteInfo(url: url, isPaid: isPaid)
            }
        }
        return map
    }
}
