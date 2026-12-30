import Foundation
import AVFoundation
import AppKit
import CoreImage

enum PlaybackMode: Equatable {
    case video(identifier: String)
    case episode(epID: Int)
    case live(roomID: Int)
    case recording(LiveRecording)
}

struct QualityOption: Identifiable, Hashable {
    let id: Int
    let title: String
}

/// 直播弹幕列表的显示位置。
enum LiveChatPlacement: String, CaseIterable, Identifiable {
    case bottom
    case right
    case hidden

    var id: String { rawValue }

    var title: String {
        switch self {
        case .bottom: return "下方显示"
        case .right: return "右侧显示"
        case .hidden: return "隐藏"
        }
    }

    var icon: String {
        switch self {
        case .bottom: return "rectangle.split.1x2"
        case .right: return "rectangle.split.2x1"
        case .hidden: return "eye.slash"
        }
    }

    private static let key = "liveChatPlacement"

    static var saved: LiveChatPlacement {
        UserDefaults.standard.string(forKey: key).flatMap(LiveChatPlacement.init(rawValue:)) ?? .bottom
    }

    static func save(_ placement: LiveChatPlacement) {
        UserDefaults.standard.set(placement.rawValue, forKey: key)
    }
}

struct DanmakuLaneItem: Identifiable {
    let id: Int
    let item: DanmakuItem
    let lane: Int
    let color: NSColor
}

struct LiveDanmakuMessage: Identifiable {
    let id: Int
    let nickname: String
    let text: String
    let color: NSColor
}

/// 独立的播放时钟：只有弹幕层与进度条观察它。
/// 播放时每 1/60 秒变化一次，与屏幕刷新同步，弹幕移动才足够顺滑；放在 PlayerViewModel 上会让整个播放页反复重绘。
@MainActor
final class PlaybackClock: ObservableObject {
    @Published var time: Double = 0
}

@MainActor
final class PlayerViewModel: ObservableObject {
    @Published var title: String
    @Published var upName = ""
    @Published var upFace = ""
    @Published var upMid: Int?
    @Published var cover = ""
    @Published var desc = ""
    @Published var views = 0
    @Published var danmakuCount = 0
    @Published var pubdate = 0
    @Published var isLoading = true
    @Published var errorMessage: String?
    @Published var isPlaying = false {
        didSet {
            if isPlaying != oldValue { updateSleepAssertion() }
        }
    }
    @Published var isLive = false
    /// 当前播放进度。刻意不用 @Published：每 30ms 一次的变化会触发整个播放页重绘。
    /// 需要跟随进度的界面（弹幕层、进度条）改为观察 `clock`。
    var currentTime: Double = 0 {
        didSet {
            if isRecordingPlayback { syncReplayDanmaku() }
        }
    }
    let clock = PlaybackClock()
    @Published var duration: Double = 0
    @Published var qualities: [QualityOption] = []
    @Published var selectedQuality: Int
    /// 当前音轨的音质说明（Hi-Res 无损 / 杜比全景声）。
    @Published var audioQualityTitle = ""
    /// UP 主的 IP 属地：优先取本人评论，其次空间页的所在地。
    @Published var upLocation = ""
    /// 视频所属合集的标题、播放量与视频列表。
    @Published var seasonTitle = ""
    @Published var seasonViews = 0
    @Published var seasonEpisodes: [UgcEpisode] = []
    /// 当前播放视频在合集内的 aid，用于高亮。
    @Published var currentSeasonAid: Int?
    /// 番剧的全部剧集，用于播放页右侧选集。
    @Published var bangumiEpisodes: [EpisodeDTO] = []
    /// 当前播放的剧集 ep id，用于选集高亮。
    @Published var currentEpisodeID: Int?
    /// 播放页右侧的相关视频推荐。
    @Published var relatedVideos: [VideoCard] = []
    @Published var isLoadingRelated = false

    /// 视频章节（分段），为空时播放页不显示章节菜单。
    @Published var chapters: [VideoChapter] = []
    /// 充电专属视频标记与提示文案。
    @Published var isChargeExclusive = false
    @Published var isChargeUnlocked = false
    @Published var chargeTitle = ""
    @Published var chargeSubTitle = ""
    /// 互动数据与当前账号的互动状态。
    @Published var likeCount = 0
    @Published var coinCount = 0
    @Published var favoriteCount = 0
    @Published var isLiked = false
    @Published var isFavorited = false
    @Published var coinsGiven = 0
    /// 收藏夹列表，以及当前视频已收藏到的收藏夹（用于收藏弹窗回显勾选）。
    @Published var favoriteFolders: [FavoriteFolder] = []
    @Published var favoritedFolderIDs: Set<Int> = []
    @Published var favoriteFoldersLoading = false
    @Published var playbackRate: Double = 1
    @Published var danmakuItems: [DanmakuLaneItem] = []
    @Published var liveMessages: [LiveDanmakuMessage] = []
    /// 直播醒目留言：独立于普通弹幕，长期保留在弹幕面板顶部。
    @Published var liveSuperChats: [LiveSuperChat] = []
    @Published var comments: [Reply] = []
    @Published var repliesCount = 0
    /// 评论排序：2 按热度、0 按时间。
    @Published var commentSort = 2
    /// 楼中楼：根评论 rpid → 该评论下的回复列表。
    @Published var replyThreads: [Int: [Reply]] = [:]
    /// 正在加载回复的根评论。
    @Published var loadingThreads: Set<Int> = []
    /// 正在发布评论 / 回复。
    @Published var isPostingComment = false
    /// 当前账号的粉丝勋章与已佩戴勋章。
    @Published var liveMedals: [LiveMedal] = []
    @Published var wornMedalID: Int?
    @Published var isSendingDanmaku = false
    /// 方向键控制的软件音量（0～1），不影响系统音量。
    @Published var volume: Double = 1
    /// 方向键操作后的短暂提示（快进时间 / 音量）。
    @Published var keyHint: String?
    /// 直播已结束或断流：保留最后一帧并显示提示，避免窗口直接变黑。
    @Published var liveEnded = false
    @Published var liveEndFrame: NSImage?
    var keyHintTask: Task<Void, Never>?
    /// 直播流中断后的重连续播任务，避免重复触发。
    var liveReconnectTask: Task<Void, Never>?
    /// 开播后后台进行的节点测速任务（用于首帧迟迟不出时换源）。
    var liveStartupProbe: Task<Void, Never>?
    @Published var pages: [VideoPage] = []
    @Published var currentPageIndex = 0
    @Published var isLoadingComments = false
    @Published var isBuffering = false
    @Published var liveDanmakuStatus: LiveDanmakuStatus = .connecting
    @Published var liveFrameReady = false
    /// 直播「仅播放声音」：关闭视频渲染与视频轨，只保留音频。
    @Published var isAudioOnly = false
    var qualityBeforeAudioOnly: Int?
    /// 直播间支持的杜比全景声清晰度；不支持时为 nil。
    @Published var liveDolbyQN: Int?
    /// 当前直播流是否真的在使用杜比音轨。
    @Published var isDolbyAudio = false
    /// 进入仅声音模式时使用的最低画质，切回标准音质时恢复。
    var audioOnlyStandardQuality: Int?
    /// 直播中的房间号；录制回放时为 nil。
    @Published var liveRoomID: Int?
    /// 接口返回的真实房间号，用作醒目留言本地缓存的键（短号与真实号统一）。
    var liveCacheRoomID: Int?
    /// 正在播放本地录制的直播回放。
    @Published var isRecordingPlayback = false
    /// 直播弹幕列表的显示位置，记忆上次选择。
    @Published var liveChatPlacement: LiveChatPlacement = LiveChatPlacement.saved {
        didSet { LiveChatPlacement.save(liveChatPlacement) }
    }

    let player = AVPlayer()
    let mode: PlaybackMode
    /// 当前窗口是否在播放番剧（PGC），用于把右侧相关推荐替换为选集。
    var isBangumi: Bool {
        if case .episode = mode { return true }
        return false
    }
    /// 每个播放窗口独立的录制标识，多个直播窗口可各自录制互不影响。
    let recordingOwner = UUID()

    /// 截图用：读取当前播放项的已解码帧（视频与直播都适用）。
    var snapshotOutput: AVPlayerItemVideoOutput?
    static let snapshotContext = CIContext(options: nil)

    var cid: Int?
    var aid: Int?
    var bvid: String?
    var episodeID: Int?
    var referer = "https://www.bilibili.com/"
    var timeObserver: Any?
    var endObserver: NSObjectProtocol?
    /// 播放期间阻止屏幕息屏与系统待机。
    var sleepActivity: NSObjectProtocol?
    var timeControlObservation: NSKeyValueObservation?
    var failedObserver: NSObjectProtocol?
    var suppressSeekUpdate = false
    /// 当前播放项使用的 DASH 资源加载器，需与播放项同生命周期持有。
    var dashLoaders: [DashResourceLoader] = []
    var liveDanmaku: LiveDanmakuClient?
    var liveDanmakuSeq = 0
    var nextLiveLane = 0
    var liveStart = Date()
    var currentLiveURL: URL?
    var replayDanmaku: [RecordedDanmaku] = []
    var replayCursor = 0
    var replaySeq = 0
    /// 回放时按播放进度投放的醒目留言，以及对应的游标。
    var replaySuperChats: [RecordedSuperChat] = []
    var replaySuperChatCursor = 0
    /// 每次开播自增；旧的开播流程（预滚回调）据此失效，避免切歌后误播。
    var playGeneration = 0
    /// MP4 起播超时后回退 DASH 的任务。
    var mp4FallbackTask: Task<Void, Never>?
    /// 直播切清晰度的代际计数，丢弃过期响应。
    var qualityGeneration = 0
    /// 定时上报观看进度到账号历史记录。
    var historyTask: Task<Void, Never>?
    /// 直播出现长时间缓冲时记录起点，用于换节点重连。
    var stallSince: Date?
    var lastLiveNodeSwitch: Date?

    init(mode: PlaybackMode, title: String, quality: Int, cover: String = "") {
        self.mode = mode
        self.title = title
        self.selectedQuality = quality
        self.cover = cover
        // 每个播放窗口使用独立音量，新建窗口始终从 100% 开始，不读取全局持久化音量。
        self.volume = 1
        player.automaticallyWaitsToMinimizeStalling = true
        player.volume = 1

        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 1.0 / 60.0, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            // 观察者固定在主队列回调，用 assumeIsolated 明确隔离域，避免并发告警。
            MainActor.assumeIsolated {
                guard let self else { return }
                // 暂停时不刷新时钟：避免时间回调尾帧或卡顿缓冲阶段造成弹幕/画面抖动。
                guard self.isPlaying else { return }
                if self.isLive {
                    self.setCurrentTime(Date().timeIntervalSince(self.liveStart))
                    if !self.liveFrameReady, time.seconds.isFinite, time.seconds > 0.05 {
                        self.liveFrameReady = true
                    }
                } else {
                    let seconds = time.seconds
                    if seconds.isFinite, !self.suppressSeekUpdate {
                        self.setCurrentTime(seconds)
                    }
                }
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated {
                guard let self else { return }
                // 多窗口时只处理当前播放项自己的结束通知。
                if let item = notification.object as? AVPlayerItem,
                   item !== self.player.currentItem { return }
                if self.isLive {
                    // 直播 HLS 播放列表播完或 CDN 分片过期时也会走到这里，
                    // 先尝试重新拉流续播，房间确实下播才提示直播结束。
                    self.handleLiveStreamInterruption()
                } else {
                    self.isPlaying = false
                }
            }
        }

        failedObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let item = notification.object as? AVPlayerItem,
                   item !== self.player.currentItem { return }
                if self.isLive {
                    self.handleLiveStreamInterruption()
                } else {
                    self.isPlaying = false
                }
            }
        }

        // 播放器真正停止（暂停、播放结束、直播断流且不再播放）时立即释放待机阻止。
        timeControlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.updateSleepAssertion()
                self?.handleLiveStatusChange()
            }
        }
    }

    deinit {
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        if let failedObserver {
            NotificationCenter.default.removeObserver(failedObserver)
        }
    }

    // MARK: - 加载

    func load() async {
        isLoading = true
        errorMessage = nil
        upLocation = ""
        chapters = []
        isChargeExclusive = false
        isChargeUnlocked = false
        chargeTitle = ""
        chargeSubTitle = ""

        do {
            switch mode {
            case .video(let identifier):
                try await loadVideo(identifier: identifier)
            case .episode(let epID):
                try await loadEpisode(epID: epID)
            case .live(let roomID):
                try await loadLive(roomID: roomID)
            case .recording(let recording):
                try await loadRecording(recording)
            }
            isLoading = false
            // 视频/番剧播放时定时把进度写入账号历史记录。
            if !isLive, !isRecordingPlayback {
                startHistoryReporting()
            }
        } catch {
            errorMessage = error.localizedDescription
            isLoading = false
        }
    }

    func retry() async {
        player.pause()
        isPlaying = false
        await load()
    }

    func loadVideo(identifier: String) async throws {
        let detail = try await BiliAPI.videoDetail(identifier: identifier)
        bvid = detail.bvid
        aid = detail.aid
        cid = detail.cid
        title = detail.title ?? title
        cover = ImageURL.fix(detail.pic)
        desc = detail.desc ?? ""
        upName = detail.owner?.name ?? ""
        upFace = ImageURL.fix(detail.owner?.face)
        upMid = detail.owner?.mid
        views = detail.stat?.view ?? 0
        danmakuCount = detail.stat?.danmaku ?? 0
        likeCount = detail.stat?.like ?? 0
        coinCount = detail.stat?.coin ?? 0
        favoriteCount = detail.stat?.favorite ?? 0
        isLiked = false
        isFavorited = false
        coinsGiven = 0
        favoriteFolders = []
        favoritedFolderIDs = []
        pubdate = detail.pubdate ?? 0
        pages = detail.pages ?? []
        currentPageIndex = 0
        isChargeExclusive = detail.is_upower_exclusive == true
        isChargeUnlocked = detail.is_upower_play == true
        referer = "https://www.bilibili.com/video/\(detail.bvid ?? identifier)/"

        // 合集信息：用于在播放页列出同合集的其他视频。
        if let season = detail.ugc_season {
            seasonTitle = season.title ?? ""
            seasonViews = season.stat?.view ?? 0
            seasonEpisodes = season.sections?.flatMap { $0.episodes ?? [] } ?? []
            currentSeasonAid = detail.aid
        } else {
            seasonTitle = ""
            seasonViews = 0
            seasonEpisodes = []
            currentSeasonAid = nil
        }

        // 弹幕与评论不阻塞播放，后台并行加载。
        startAuxiliaryLoading(cid: cid)
        Task { @MainActor [weak self] in await self?.loadRelation() }
        Task { @MainActor [weak self] in await self?.loadRelated() }
        Task { @MainActor [weak self] in await self?.loadChapters() }

        try await refreshPlayURL()
    }

    func loadEpisode(epID: Int) async throws {
        let season = try await BiliAPI.seasonInfo(epID: epID)
        let episodes = season.episodes ?? []
        guard let episode = episodes.first(where: { $0.ep_id == epID }) ?? episodes.first else {
            throw BiliError.decoding("未找到该剧集信息")
        }
        bangumiEpisodes = episodes
        episodeID = episode.ep_id ?? epID
        currentEpisodeID = episodeID
        bvid = episode.bvid
        aid = episode.aid
        cid = episode.cid
        upName = season.title ?? season.season_title ?? ""
        title = episode.long_title?.isEmpty == false ? "\(season.title ?? "") · \(episode.long_title ?? "")" : (season.title ?? title)
        cover = ImageURL.fix(episode.cover ?? season.cover)
        desc = season.evaluate ?? ""
        views = season.stat?.views ?? 0
        danmakuCount = season.stat?.danmakus ?? 0
        pubdate = episode.pub_time ?? 0
        referer = "https://www.bilibili.com/bangumi/play/ep\(episode.ep_id ?? epID)/"
        // 换集后互动数据属于上一集，先重置避免显示错乱。
        likeCount = 0
        coinCount = 0
        favoriteCount = 0
        isLiked = false
        isFavorited = false
        coinsGiven = 0
        favoriteFolders = []
        favoritedFolderIDs = []

        startAuxiliaryLoading(cid: cid)

        try await refreshPlayURL()
    }

    /// 切换到同一部番剧的其他剧集（在当前播放窗口内）。
    func playEpisode(_ episode: EpisodeDTO) async {
        guard let target = episode.ep_id, target != episodeID else { return }
        setCurrentTime(0)
        danmakuItems = []
        comments = []
        isLoading = true
        do {
            try await loadEpisode(epID: target)
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    func startAuxiliaryLoading(cid: Int?) {
        Task { [weak self] in
            guard let self else { return }
            if let cid {
                await self.loadDanmaku(cid: cid)
            }
            await self.loadComments()
        }
    }

    func loadLive(roomID: Int) async throws {
        isLive = true
        isRecordingPlayback = false
        liveReconnectTask?.cancel()
        liveReconnectTask = nil
        liveStartupProbe?.cancel()
        liveStartupProbe = nil
        // 作废上一个直播间尚未返回的切清晰度请求。
        qualityGeneration += 1
        liveRoomID = roomID
        liveCacheRoomID = nil
        upMid = nil
        upName = ""
        upFace = ""
        liveStart = Date()
        setCurrentTime(0)
        danmakuItems = []
        liveMessages = []
        liveSuperChats = []
        liveFrameReady = false
        liveEnded = false
        isAudioOnly = false
        qualityBeforeAudioOnly = nil
        liveDolbyQN = nil
        isDolbyAudio = false
        audioOnlyStandardQuality = nil
        liveEndFrame = nil
        referer = "https://live.bilibili.com/\(roomID)"
        connectLiveDanmaku(roomID: roomID)
        // 拉取历史弹幕，先铺满弹幕列表，避免进入房间后空白等待。
        Task { [weak self] in await self?.loadLiveHistory(roomID: roomID) }

        do {
            // 悬停卡片时已预取过播放信息就直接复用，省掉一次接口往返。
            let info: LivePlayInfoData
            if let cached = LivePrefetcher.shared.cachedInfo(roomID: roomID, quality: selectedQuality) {
                info = cached
            } else {
                info = try await BiliAPI.livePlayInfo(roomID: roomID, qn: selectedQuality)
            }
            // 补齐仍在展示期内的醒目留言；更早的 SC 服务端不再返回，无法回溯。
            // 必须用接口返回的真实房间号：短号在 SC 历史接口里查不到数据。
            liveCacheRoomID = info.room_id ?? roomID
            Task { [weak self] in
                await self?.loadSuperChatHistory(roomID: info.room_id ?? roomID)
            }
            updateLiveQualities(from: info)
            liveDolbyQN = BiliAPI.liveDolbyQuality(from: info)
            // 先用接口给出的首个节点直接开播，与网页端一致：测速放到后台，
            // 首帧还没出来且探测到明显更快的节点时再无缝换源，省去开播前的等待。
            let candidates = BiliAPI.liveStreamCandidates(from: info)
            guard let firstURL = liveStreamURLs(candidates).first else {
                throw BiliError.decoding("该直播间暂时无法播放")
            }
            playLiveStream(url: firstURL)
            liveStartupProbe?.cancel()
            liveStartupProbe = Task { [weak self] in
                await self?.upgradeLiveStreamIfNeeded(candidates: candidates, current: firstURL)
            }
            // 进入直播间后上报一次，写入直播观看记录（登录后生效）。
            Task { await BiliAPI.reportLiveEntry(roomID: roomID) }
            // 拉取粉丝勋章列表，供发送弹幕时切换佩戴。
            Task { [weak self] in await self?.loadLiveMedals() }
            // 主播头像与昵称：播放界面显示小头像，点击可进入主播主页。
            Task { [weak self] in await self?.loadLiveAnchor(roomID: info.room_id ?? roomID) }
        } catch {
            stop()
            throw error
        }
    }

    /// 立即用给定地址开播：创建播放项并开始缓冲，不等待任何测速。
    func playLiveStream(url: URL) {
        currentLiveURL = url
        let item = AVPlayerItem(asset: AVURLAsset(url: url, options: assetOptions()))
        // 直播分段为 4 秒，缓冲过小会一直卡在首帧；保持自动防卡顿并缓冲 2 秒。
        item.preferredForwardBufferDuration = 2
        player.automaticallyWaitsToMinimizeStalling = true
        setCurrentItem(item)
        // 确保切换播放项后音频输出没有被静音或归零。
        player.isMuted = false
        player.volume = Float(volume)
        // 直播不要等 readyToPlay 再播：AVPlayer 在 rate 为 0 时不会主动拉流，
        // 白白黑屏几秒且流量很低。直接 play()，由播放器自己缓冲到首帧。
        player.play()
        liveFrameReady = false
        isPlaying = true
    }

    /// 开播后后台测速：首帧尚未出画且存在明显更快的节点时换源。
    func upgradeLiveStreamIfNeeded(candidates: [LiveStreamCandidate], current: URL) async {
        // 先给当前节点一点时间出首帧：测速会占用带宽，抢跑反而拖慢开播。
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        guard !Task.isCancelled, !liveFrameReady, isPlaying else { return }
        guard let choice = await pickLiveStreamURLDetail(candidates) else { return }
        // 只换到带宽足够的节点，且首帧已经出来或用户已暂停时不再打断播放。
        guard choice.url != current,
              choice.speed >= 1_000_000,
              !liveFrameReady,
              !Task.isCancelled,
              isLive,
              isPlaying,
              !liveEnded else { return }
        playLiveStream(url: choice.url)
    }

    /// 拉取主播信息，供播放界面展示头像与跳转主页。
    func loadLiveAnchor(roomID: Int) async {
        guard let anchor = try? await BiliAPI.liveAnchor(roomID: roomID) else { return }
        upName = anchor.name
        upFace = anchor.face
        upMid = anchor.mid
    }

    func updateLiveQualities(from data: LivePlayInfoData) {
        let list = BiliAPI.liveQualities(from: data).map { QualityOption(id: $0.id, title: $0.title) }
        if !list.isEmpty {
            qualities = list
        }
        if let current = BiliAPI.liveCurrentQuality(from: data),
           list.contains(where: { $0.id == current }) {
            selectedQuality = current
        }
    }

    /// 切换直播清晰度：重新请求对应画质的播放地址并替换当前流。
    /// 连点清晰度时旧响应可能后到，用 generation 丢弃过期结果，避免错切流。
    func selectLiveQuality(_ quality: Int) async {
        guard isLive, let roomID = liveRoomID, quality != selectedQuality else { return }
        qualityGeneration += 1
        let generation = qualityGeneration
        do {
            let info = try await BiliAPI.livePlayInfo(roomID: roomID, qn: quality)
            guard generation == qualityGeneration, liveRoomID == roomID else { return }
            updateLiveQualities(from: info)
            liveDolbyQN = BiliAPI.liveDolbyQuality(from: info)
            // 以实际下发的音轨为准：部分 CDN 即使请求杜比也会回落到 AAC。
            let audioCodecs = BiliAPI.liveAudioCodecs(from: info)
            let hasDolbyCodec = audioCodecs.contains { $0.hasPrefix("ec-3") || $0.hasPrefix("ac-3") }
            isDolbyAudio = hasDolbyCodec || (liveDolbyQN != nil && quality == liveDolbyQN)
            let candidates = BiliAPI.liveStreamCandidates(from: info)
            guard let url = await pickLiveStreamURL(candidates) else {
                throw BiliError.decoding("该画质暂时不可用")
            }
            guard generation == qualityGeneration, liveRoomID == roomID else { return }
            currentLiveURL = url
            let item = AVPlayerItem(asset: AVURLAsset(url: url, options: assetOptions()))
            item.preferredForwardBufferDuration = 2
            setCurrentItem(item)
            // 切画质同样立即开播，避免黑屏等待。
            player.play()
            liveFrameReady = false
            liveEnded = false
            liveEndFrame = nil
            isPlaying = true
            if isAudioOnly { applyVideoTrack(enabled: false) }
        } catch {
            // 请求已过期（已切房间 / 停止 / 连点其它清晰度）时不要覆盖当前提示。
            guard generation == qualityGeneration, liveRoomID == roomID else { return }
            errorMessage = error.localizedDescription
        }
    }

    /// 切换直播「仅播放声音 / 完整画面」。
    func toggleAudioOnly() {
        guard isLive else { return }
        isAudioOnly.toggle()
        if isAudioOnly {
            qualityBeforeAudioOnly = selectedQuality
            isDolbyAudio = false
            // 关闭视频轨，停止视频解码；画面本身也不再挂载。
            applyVideoTrack(enabled: false)
            // 顺手切到最低画质，进一步降低流量；记下来供切回标准音质时恢复。
            let lowest = qualities.min(by: { $0.id < $1.id })?.id
            audioOnlyStandardQuality = lowest
            if let lowest, lowest != selectedQuality {
                Task { await selectLiveQuality(lowest) }
            }
        } else {
            applyVideoTrack(enabled: true)
            audioOnlyStandardQuality = nil
            if let restore = qualityBeforeAudioOnly, restore != selectedQuality {
                Task { await selectLiveQuality(restore) }
            } else if let restore = qualityBeforeAudioOnly {
                isDolbyAudio = (restore == liveDolbyQN)
            }
            qualityBeforeAudioOnly = nil
            // 恢复画面后重新等待首帧，避免短暂黑屏。
            liveFrameReady = false
        }
    }

    /// 仅声音模式下切换音质：标准（最低画质，更省流量）或杜比全景声。
    /// 仅在直播间支持杜比时可用。
    func selectLiveAudioQuality(dolby: Bool) {
        guard isLive, let dolbyQN = liveDolbyQN else { return }
        if dolby {
            guard selectedQuality != dolbyQN else { return }
            Task { await selectLiveQuality(dolbyQN) }
        } else {
            guard let target = audioOnlyStandardQuality ?? qualities.min(by: { $0.id < $1.id })?.id,
                  target != selectedQuality else { return }
            audioOnlyStandardQuality = target
            Task { await selectLiveQuality(target) }
        }
    }

    /// 开启 / 关闭当前播放项的视频轨。直播是音视频混合 HLS，无法只拉音频，
    /// 这里至少停止视频解码与渲染，把资源占用降到最低。
    func applyVideoTrack(enabled: Bool) {
        guard let item = player.currentItem else { return }
        for track in item.tracks where track.assetTrack?.mediaType == .video {
            track.isEnabled = enabled
        }
    }

    // MARK: - 控制

    /// 仅在播放器真正处于播放状态时阻止屏幕息屏与系统待机。
    /// 暂停、播放结束、直播断流或加载失败后立即恢复，避免窗口还开着却无法待机。
    func updateSleepAssertion() {
        let shouldPreventSleep = isPlaying && player.timeControlStatus == .playing
        if shouldPreventSleep {
            guard sleepActivity == nil else { return }
            sleepActivity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .idleDisplaySleepDisabled],
                reason: "正在播放视频/直播"
            )
        } else if let current = sleepActivity {
            ProcessInfo.processInfo.endActivity(current)
            sleepActivity = nil
        }
    }

    func togglePlay() {
        if player.rate == 0 {
            player.isMuted = false
            player.volume = Float(volume)
            player.play()
            player.rate = Float(playbackRate)
            isPlaying = true
        } else {
            // 取消尚未执行的预滚开播，避免暂停后又被自动拉起。
            playGeneration += 1
            player.pause()
            isPlaying = false
        }
    }

    func stop() {
        playGeneration += 1
        qualityGeneration += 1
        liveReconnectTask?.cancel()
        liveReconnectTask = nil
        liveStartupProbe?.cancel()
        liveStartupProbe = nil
        reportHistoryBeforeStopping()
        historyTask?.cancel()
        historyTask = nil
        liveDanmaku?.disconnect()
        liveDanmaku = nil
        if isLive, LiveRecorder.shared.isRecording(owner: recordingOwner) {
            Task { await LiveRecorder.shared.stop(owner: recordingOwner) }
        }
        player.pause()
        player.replaceCurrentItem(with: nil)
        retainDashLoaders([])
        isPlaying = false
    }

    // MARK: - 历史记录上报

    /// 每 15 秒把观看进度上报给账号，视频会出现在历史记录中。
    func startHistoryReporting() {
        guard historyTask == nil else { return }
        historyTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                guard let self, !Task.isCancelled else { return }
                guard self.isPlaying, !self.isLive else { continue }
                await self.reportHistory()
            }
        }
    }

    func reportHistory() async {
        guard episodeID == nil, let aid, let cid, currentTime > 1 else { return }
        await BiliAPI.reportVideoHistory(aid: aid, cid: cid, progress: currentTime)
    }

    /// 暂停/关闭时补报一次，避免刚看几秒就退出丢失记录。
    func reportHistoryBeforeStopping() {
        guard episodeID == nil, let aid, let cid else { return }
        let progress = currentTime
        guard progress > 1 else { return }
        Task { await BiliAPI.reportVideoHistory(aid: aid, cid: cid, progress: progress) }
    }

    /// 方向键左右快退/快进；直播与未知时长时不可拖动，返回 false 表示未消费该按键。
    @discardableResult
    func skip(by seconds: Double) -> Bool {
        guard !isLive, duration > 0, !isRecordingPlayback else { return false }
        let target = min(max(0, currentTime + seconds), max(0, duration - 0.2))
        seek(to: target)
        showKeyHint("\(seconds > 0 ? "快进" : "快退") \(Int(abs(seconds))) 秒 · \(Fmt.duration(Int(target)))")
        return true
    }

    /// 方向键上下调节软件音量（每次 10%）。
    func adjustVolume(by delta: Double) {
        let next = min(1, max(0, volume + delta))
        volume = next
        player.volume = Float(next)
        showKeyHint("音量 \(Int((next * 100).rounded()))%")
    }

    func showKeyHint(_ text: String) {
        keyHint = text
        keyHintTask?.cancel()
        keyHintTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled else { return }
            self?.keyHint = nil
        }
    }

    /// 直播流意外中断（播放列表播完、CDN 分片过期、断流）时先重新拉流续播。
    /// 只有确认房间已经下播（live_status == 0 或多次拉流都失败）才提示直播结束。
    func handleLiveStreamInterruption() {
        guard isLive, !liveEnded, let roomID = liveRoomID, liveReconnectTask == nil else { return }
        liveReconnectTask = Task { [weak self] in
            guard let self else { return }
            var reconnected = false
            for attempt in 0..<3 {
                if attempt > 0 {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                }
                if Task.isCancelled { break }
                do {
                    let info = try await BiliAPI.livePlayInfo(roomID: roomID, qn: self.selectedQuality)
                    // 房间已下播，不再重试。
                    if info.live_status == 0 { break }
                    let candidates = BiliAPI.liveStreamCandidates(from: info)
                    guard let url = await self.pickLiveStreamURL(candidates) else { continue }
                    if Task.isCancelled { break }
                    self.currentLiveURL = url
                    let item = AVPlayerItem(asset: AVURLAsset(url: url, options: self.assetOptions()))
                    item.preferredForwardBufferDuration = 2
                    self.setCurrentItem(item)
                    self.liveEnded = false
                    self.liveFrameReady = false
                    self.isPlaying = true
                    if self.isAudioOnly { self.applyVideoTrack(enabled: false) }
                    self.player.play()
                    reconnected = true
                    break
                } catch {
                    continue
                }
            }
            if !reconnected, !Task.isCancelled {
                self.handleLiveEnded()
            }
            self.liveReconnectTask = nil
        }
    }

    /// 直播结束/断流：抓住最后一帧作为静态画面，避免窗口变成纯黑。
    func handleLiveEnded() {
        guard !liveEnded else { return }
        liveEnded = true
        isPlaying = false
        if let frame = captureLiveFrame() { liveEndFrame = frame }
    }

    func captureLiveFrame() -> NSImage? {
        guard let output = snapshotOutput,
              let buffer = output.copyPixelBuffer(forItemTime: player.currentTime(),
                                                 itemTimeForDisplay: nil) else { return nil }
        let ciImage = CIImage(cvPixelBuffer: buffer)
        guard let cgImage = Self.snapshotContext.createCGImage(ciImage, from: ciImage.extent) else { return nil }
        return NSImage(cgImage: cgImage,
                       size: NSSize(width: cgImage.width, height: cgImage.height))
    }

    func seek(to seconds: Double) {
        let time = CMTime(seconds: max(0, seconds), preferredTimescale: 1000)
        setCurrentTime(seconds)
        suppressSeekUpdate = true
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                self?.suppressSeekUpdate = false
            }
        }
    }

    /// 当前播放位置所属的章节。
    var currentChapter: VideoChapter? {
        chapters.last { $0.start <= currentTime }
    }

    // MARK: - 截图

    /// 替换播放项，并挂上用于截图的视频输出。
    func setCurrentItem(_ item: AVPlayerItem) {
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)
        ])
        item.add(output)
        snapshotOutput = output
        player.replaceCurrentItem(with: item)
    }

    /// 截取当前画面，保存到「图片/哔哩哔哩截图」，返回文件地址（失败返回 nil）。
    func captureSnapshot() async -> URL? {
        // 刚起播或刚切换清晰度时可能还没有解码帧，短暂重试几次。
        for _ in 0..<8 {
            if let output = snapshotOutput,
               let buffer = output.copyPixelBuffer(forItemTime: player.currentTime(),
                                                   itemTimeForDisplay: nil),
               let url = saveSnapshot(buffer) {
                return url
            }
            try? await Task.sleep(nanoseconds: 120_000_000)
        }
        return nil
    }

    func saveSnapshot(_ buffer: CVPixelBuffer) -> URL? {
        let ciImage = CIImage(cvPixelBuffer: buffer)
        guard let cgImage = Self.snapshotContext.createCGImage(ciImage, from: ciImage.extent) else {
            return nil
        }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard let data = rep.representation(using: .png, properties: [:]) else { return nil }
        let directory = Self.snapshotDirectory(for: title)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        let url = directory.appendingPathComponent("截图_\(formatter.string(from: Date())).png")
        do {
            try data.write(to: url)
            return url
        } catch {
            return nil
        }
    }

    /// 截图目录：下载/哔哩哔哩/截图/<视频或直播名称>，同一下载目录便于统一查看。
    static func snapshotDirectory(for title: String) -> URL {
        let base = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        var name = title
            .components(separatedBy: CharacterSet(charactersIn: "/\\:?*\"<>|\n\r\t"))
            .joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { name = "未命名" }
        if name.count > 60 { name = String(name.prefix(60)) }
        return base
            .appendingPathComponent("哔哩哔哩", isDirectory: true)
            .appendingPathComponent("截图", isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
    }

    func setRate(_ rate: Double) {
        playbackRate = rate
        player.defaultRate = Float(rate)
        if isPlaying {
            player.rate = Float(rate)
        }
    }

    func selectQuality(_ quality: Int) async {
        if isLive {
            await selectLiveQuality(quality)
            return
        }
        guard quality != selectedQuality, !isRecordingPlayback else { return }
        let resumeTime = player.currentTime().seconds
        let wasPlaying = isPlaying
        selectedQuality = quality
        do {
            try await refreshPlayURL()
            if resumeTime.isFinite, resumeTime > 0 {
                await player.seek(to: CMTime(seconds: resumeTime, preferredTimescale: 1000))
            }
            if wasPlaying {
                player.play()
                player.rate = Float(playbackRate)
                isPlaying = true
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func playPage(index: Int) async {
        guard pages.indices.contains(index), let pageCID = pages[index].cid else { return }
        currentPageIndex = index
        cid = pageCID
        setCurrentTime(0)
        danmakuItems = []
        do {
            try await refreshPlayURL()
            await loadDanmaku(cid: pageCID)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// 切换到同合集中的其他视频。
    func playSeasonEpisode(_ episode: UgcEpisode) async {
        guard let target = episode.bvid, target != bvid else { return }
        setCurrentTime(0)
        danmakuItems = []
        isLoading = true
        do {
            try await loadVideo(identifier: target)
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    // MARK: - 互动（点赞 / 不喜欢 / 投币 / 收藏）

    /// 转发给朋友的文本：视频标题 + 地址。
    var shareText: String {
        let link = bvid.map { "https://www.bilibili.com/video/\($0)" } ?? ""
        return link.isEmpty ? title : "【\(title)】 \(link)"
    }

    func loadRelation() async {
        guard let bvid, BiliClient.shared.isLoggedIn else { return }
        guard let relation = try? await BiliAPI.videoRelation(bvid: bvid), self.bvid == bvid else { return }
        isLiked = relation.like ?? false
        isFavorited = relation.favorite ?? false
        coinsGiven = relation.coin ?? 0
    }

    /// 相关视频推荐，加载失败时保持为空。
    func loadRelated() async {
        guard let bvid else { return }
        relatedVideos = []
        isLoadingRelated = true
        defer { isLoadingRelated = false }
        guard let list = try? await BiliAPI.relatedVideos(bvid: bvid), self.bvid == bvid else { return }
        relatedVideos = list
    }

    /// 视频章节（分段）与充电专属视频的详细提示，没有章节时保持为空。
    func loadChapters() async {
        guard let aid, let cid else { return }
        let info = try? await BiliAPI.videoPlayerInfo(aid: aid, cid: cid)
        guard self.cid == cid else { return }
        chapters = (info?.view_points ?? [])
            .compactMap { point in
                guard let start = point.from else { return nil }
                let title = (point.content ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty else { return nil }
                return VideoChapter(id: Int(start), start: start, end: point.to ?? start, title: title)
            }
            .sorted { $0.start < $1.start }

        if let info, info.is_upower_exclusive == true {
            isChargeExclusive = true
            if let play = info.is_upower_play { isChargeUnlocked = play }
            if let level = info.elec_high_level {
                chargeTitle = level.title ?? ""
                chargeSubTitle = level.sub_title ?? ""
            }
        }
    }

    /// 当前播放视频的 aid 与标识，供播放页的推荐反馈使用。
    var currentAid: Int? { aid }
    var currentVideoID: String { bvid ?? aid.map { "av\($0)" } ?? "" }

    /// 点赞 / 取消点赞。失败时返回提示文案，由界面 toast 展示，不再静默吞掉。
    func toggleLike() async -> String? {
        guard let aid else { return nil }
        let target = !isLiked
        do {
            let code = try await BiliAPI.likeVideo(aid: aid, like: target)
            guard code == 0 else { return "点赞失败（\(code)）" }
            isLiked = target
            likeCount = max(0, likeCount + (target ? 1 : -1))
            return nil
        } catch {
            return "点赞失败：\(error.localizedDescription)"
        }
    }

    /// 投币。失败时返回提示文案。
    func addCoin() async -> String? {
        guard let aid, coinsGiven < 2 else { return nil }
        do {
            let code = try await BiliAPI.addCoin(aid: aid)
            guard code == 0 else { return "投币失败（\(code)）" }
            coinsGiven += 1
            coinCount += 1
            return nil
        } catch {
            return "投币失败：\(error.localizedDescription)"
        }
    }

    /// 打开收藏弹窗时加载收藏夹列表，并回显当前视频已在哪些收藏夹中。
    /// 列表请求失败时返回提示文案，避免弹窗里显示成「没有收藏夹」误导用户。
    func loadFavoriteFolders(userMid: Int?) async -> String? {
        guard let userMid else { return nil }
        favoriteFoldersLoading = true
        defer { favoriteFoldersLoading = false }
        let folders: [FavoriteFolder]
        do {
            folders = (try await BiliAPI.favoriteFolders(mid: userMid)).list ?? []
        } catch {
            favoriteFolders = []
            return "收藏夹列表加载失败：\(error.localizedDescription)"
        }
        favoriteFolders = folders
        guard let aid else {
            favoritedFolderIDs = []
            return nil
        }
        // 逐个收藏夹查询内容 id：接口没有直接给出「该视频属于哪些收藏夹」，
        // 只能按收藏夹反查。收藏夹数量有限，并发请求一次拉完。
        var collected = Set<Int>()
        await withTaskGroup(of: (Int, Set<Int>).self) { group in
            for folder in folders {
                group.addTask {
                    let ids = (try? await BiliAPI.favoriteFolderMediaIDs(mediaID: folder.id)) ?? []
                    return (folder.id, ids)
                }
            }
            for await (folderID, ids) in group where ids.contains(aid) {
                collected.insert(folderID)
            }
        }
        favoritedFolderIDs = collected
        return nil
    }

    /// 勾选 / 取消勾选某个收藏夹：勾选即收藏到该收藏夹，取消勾选即从该收藏夹移除。
    /// 失败时返回提示文案，避免勾选框看起来生效了实际没收藏上。
    func toggleFavoriteFolder(_ folderID: Int) async -> String? {
        guard let aid else { return nil }
        let add = !favoritedFolderIDs.contains(folderID)
        do {
            let code = try await BiliAPI.favoriteVideo(aid: aid, folderID: folderID, add: add)
            guard code == 0 else { return "收藏失败（\(code)）" }
        } catch {
            return "收藏失败：\(error.localizedDescription)"
        }
        if add {
            favoritedFolderIDs.insert(folderID)
        } else {
            favoritedFolderIDs.remove(folderID)
        }
        let wasFavorited = isFavorited
        isFavorited = !favoritedFolderIDs.isEmpty
        // 收藏数按收藏该视频的人数统计，加入第二个收藏夹不会重复计数。
        if wasFavorited != isFavorited {
            favoriteCount = max(0, favoriteCount + (isFavorited ? 1 : -1))
        }
        return nil
    }


    /// 加载当前账号的粉丝勋章（用于发送弹幕时切换佩戴）。
    func loadLiveMedals() async {
        guard BiliClient.shared.isLoggedIn else { return }
        guard let medals = try? await BiliAPI.liveMedals() else { return }
        liveMedals = medals
        // 用勋章墙里的佩戴状态初始化，避免显示成未佩戴。
        wornMedalID = medals.first { ($0.wearing_status ?? 0) == 1 }?.id
    }

    /// 佩戴 / 摘下粉丝勋章，`medalID` 为 0 表示摘下。返回错误提示，nil 表示成功。
    func wearLiveMedal(_ medalID: Int) async -> String? {
        do {
            let code = try await BiliAPI.wearLiveMedal(medalID: medalID)
            guard code == 0 else { return Self.liveError(code) }
            wornMedalID = medalID == 0 ? nil : medalID
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    static func liveError(_ code: Int) -> String {
        switch code {
        case -101: return "请先登录后再操作"
        case -111, -412: return "触发了风控校验，请稍后再试"
        case -400: return "请求参数有误"
        case 1003212: return "弹幕内容过长"
        case 10030: return "该直播间已关闭弹幕"
        case 10031: return "发送太频繁，请稍后再试"
        default: return "操作失败（\(code)）"
        }
    }
}
