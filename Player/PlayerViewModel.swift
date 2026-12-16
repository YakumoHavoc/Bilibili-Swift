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
    private var keyHintTask: Task<Void, Never>?
    /// 直播流中断后的重连续播任务，避免重复触发。
    private var liveReconnectTask: Task<Void, Never>?
    @Published var pages: [VideoPage] = []
    @Published var currentPageIndex = 0
    @Published var isLoadingComments = false
    @Published var isBuffering = false
    @Published var liveDanmakuStatus: LiveDanmakuStatus = .connecting
    @Published var liveFrameReady = false
    /// 直播「仅播放声音」：关闭视频渲染与视频轨，只保留音频。
    @Published var isAudioOnly = false
    private var qualityBeforeAudioOnly: Int?
    /// 直播间支持的杜比全景声清晰度；不支持时为 nil。
    @Published var liveDolbyQN: Int?
    /// 当前直播流是否真的在使用杜比音轨。
    @Published var isDolbyAudio = false
    /// 进入仅声音模式时使用的最低画质，切回标准音质时恢复。
    private var audioOnlyStandardQuality: Int?
    /// 直播中的房间号；录制回放时为 nil。
    @Published var liveRoomID: Int?
    /// 接口返回的真实房间号，用作醒目留言本地缓存的键（短号与真实号统一）。
    private var liveCacheRoomID: Int?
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
    private var snapshotOutput: AVPlayerItemVideoOutput?
    private static let snapshotContext = CIContext(options: nil)

    private var cid: Int?
    private var aid: Int?
    private var bvid: String?
    private var episodeID: Int?
    private var referer = "https://www.bilibili.com/"
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    /// 播放期间阻止屏幕息屏与系统待机。
    private var sleepActivity: NSObjectProtocol?
    private var timeControlObservation: NSKeyValueObservation?
    private var failedObserver: NSObjectProtocol?
    private var suppressSeekUpdate = false
    /// 当前播放项使用的 DASH 资源加载器，需与播放项同生命周期持有。
    private var dashLoaders: [DashResourceLoader] = []
    private var liveDanmaku: LiveDanmakuClient?
    private var liveDanmakuSeq = 0
    private var nextLiveLane = 0
    private var liveStart = Date()
    private var currentLiveURL: URL?
    private var replayDanmaku: [RecordedDanmaku] = []
    private var replayCursor = 0
    private var replaySeq = 0
    /// 回放时按播放进度投放的醒目留言，以及对应的游标。
    private var replaySuperChats: [RecordedSuperChat] = []
    private var replaySuperChatCursor = 0
    /// 每次开播自增；旧的开播流程（预滚回调）据此失效，避免切歌后误播。
    private var playGeneration = 0
    /// 定时上报观看进度到账号历史记录。
    private var historyTask: Task<Void, Never>?
    /// 直播出现长时间缓冲时记录起点，用于换节点重连。
    private var stallSince: Date?
    private var lastLiveNodeSwitch: Date?

    init(mode: PlaybackMode, title: String, quality: Int, cover: String = "") {
        self.mode = mode
        self.title = title
        self.selectedQuality = quality
        self.cover = cover
        let savedVolume = UserDefaults.standard.object(forKey: "player.volume") as? Double ?? 1
        self.volume = savedVolume
        player.automaticallyWaitsToMinimizeStalling = true
        player.volume = Float(savedVolume)

        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 1.0 / 60.0, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            // 观察者固定在主队列回调，用 assumeIsolated 明确隔离域，避免并发告警。
            MainActor.assumeIsolated {
                guard let self else { return }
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

    private func loadVideo(identifier: String) async throws {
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

    private func loadEpisode(epID: Int) async throws {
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

    private func startAuxiliaryLoading(cid: Int?) {
        Task { [weak self] in
            guard let self else { return }
            if let cid {
                await self.loadDanmaku(cid: cid)
            }
            await self.loadComments()
        }
    }

    private func loadLive(roomID: Int) async throws {
        isLive = true
        isRecordingPlayback = false
        liveReconnectTask?.cancel()
        liveReconnectTask = nil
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
            let info = try await BiliAPI.livePlayInfo(roomID: roomID, qn: selectedQuality)
            // 补齐仍在展示期内的醒目留言；更早的 SC 服务端不再返回，无法回溯。
            // 必须用接口返回的真实房间号：短号在 SC 历史接口里查不到数据。
            liveCacheRoomID = info.room_id ?? roomID
            Task { [weak self] in
                await self?.loadSuperChatHistory(roomID: info.room_id ?? roomID)
            }
            updateLiveQualities(from: info)
            liveDolbyQN = BiliAPI.liveDolbyQuality(from: info)
            // 同一房间有多个 CDN 节点，节点间速度差异很大；先探测再交给播放器，
            // 避免落到慢节点上长时间黑屏。
            let candidates = BiliAPI.liveStreamCandidates(from: info)
            guard let url = await pickLiveStreamURL(candidates) else {
                throw BiliError.decoding("该直播间暂时无法播放")
            }
            currentLiveURL = url
            let item = AVPlayerItem(asset: AVURLAsset(url: url, options: assetOptions()))
            // 直播分段为 4 秒，缓冲过小会一直卡在首帧；保持自动防卡顿并缓冲 2 秒。
            item.preferredForwardBufferDuration = 2
            player.automaticallyWaitsToMinimizeStalling = true
            setCurrentItem(item)
            // 直播不要等 readyToPlay 再播：AVPlayer 在 rate 为 0 时不会主动拉流，
            // 白白黑屏几秒且流量很低。直接 play()，由播放器自己缓冲到首帧。
            player.play()
            liveFrameReady = false
            isPlaying = true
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

    /// 拉取主播信息，供播放界面展示头像与跳转主页。
    private func loadLiveAnchor(roomID: Int) async {
        guard let anchor = try? await BiliAPI.liveAnchor(roomID: roomID) else { return }
        upName = anchor.name
        upFace = anchor.face
        upMid = anchor.mid
    }

    private func updateLiveQualities(from data: LivePlayInfoData) {        let list = BiliAPI.liveQualities(from: data).map { QualityOption(id: $0.id, title: $0.title) }
        if !list.isEmpty {
            qualities = list
        }
        if let current = BiliAPI.liveCurrentQuality(from: data),
           list.contains(where: { $0.id == current }) {
            selectedQuality = current
        }
    }

    /// 切换直播清晰度：重新请求对应画质的播放地址并替换当前流。
    private func selectLiveQuality(_ quality: Int) async {
        guard let roomID = liveRoomID, quality != selectedQuality else { return }
        do {
            let info = try await BiliAPI.livePlayInfo(roomID: roomID, qn: quality)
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
    private func applyVideoTrack(enabled: Bool) {
        guard let item = player.currentItem else { return }
        for track in item.tracks where track.assetTrack?.mediaType == .video {
            track.isEnabled = enabled
        }
    }

    // MARK: - 直播录制

    /// 直播卡顿兜底：长时间停在「缓冲中」说明当前节点带宽不足，换一条更快的节点重连。
    private func handleLiveStatusChange() {
        guard isLive, isPlaying, liveReconnectTask == nil else {
            stallSince = nil
            return
        }
        if player.timeControlStatus == .waitingToPlayAtSpecifiedRate {
            guard stallSince == nil else { return }
            stallSince = Date()
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                await self?.recoverStalledLive()
            }
        } else {
            stallSince = nil
        }
    }

    private func recoverStalledLive() async {
        guard isLive, isPlaying, !liveEnded, liveReconnectTask == nil, let roomID = liveRoomID,
              let since = stallSince,
              Date().timeIntervalSince(since) >= 4,
              player.timeControlStatus == .waitingToPlayAtSpecifiedRate else { return }
        stallSince = nil
        // 换节点会短暂重新缓冲，短时间内不重复触发。
        if let last = lastLiveNodeSwitch, Date().timeIntervalSince(last) < 15 { return }
        lastLiveNodeSwitch = Date()

        // 先留存当前画面，万一新节点也拉不到流，至少不会只剩黑屏。
        if let frame = captureLiveFrame() { liveEndFrame = frame }

        do {
            let info = try await BiliAPI.livePlayInfo(roomID: roomID, qn: selectedQuality)
            let candidates = BiliAPI.liveStreamCandidates(from: info)
                .filter { $0.url != currentLiveURL?.absoluteString }
            guard let url = await pickLiveStreamURL(candidates) else { return }
            currentLiveURL = url
            let item = AVPlayerItem(asset: AVURLAsset(url: url, options: assetOptions()))
            item.preferredForwardBufferDuration = 2
            setCurrentItem(item)
            if isAudioOnly { applyVideoTrack(enabled: false) }
            player.play()
        } catch {
            // 重连失败保持原状，等下一次缓冲超时再试。
        }
    }

    // MARK: - 直播录制

    func toggleRecording() async {
        if LiveRecorder.shared.isRecording(owner: recordingOwner) {
            await LiveRecorder.shared.stop(owner: recordingOwner)
            return
        }
        guard let roomID = liveRoomID, let url = currentLiveURL else { return }
        LiveRecorder.shared.start(owner: recordingOwner,
                                  roomID: roomID,
                                  title: title,
                                  playlistURL: url,
                                  qn: selectedQuality)
        // 录制开始前本场已有的醒目留言也一并记入，时间点取录制开始。
        LiveRecorder.shared.seedSuperChats(owner: recordingOwner,
                                           roomID: roomID,
                                           messages: liveSuperChats)
    }

    // MARK: - 录制回放

    private func loadRecording(_ recording: LiveRecording) async throws {
        isLive = false
        isRecordingPlayback = true
        liveRoomID = nil
        title = recording.title
        duration = recording.duration
        setCurrentTime(0)
        danmakuItems = []
        liveMessages = []
        liveSuperChats = []
        replayDanmaku = []
        replayCursor = 0
        replaySeq = 0
        replaySuperChats = LiveRecorder.superChats(for: recording)
        replaySuperChatCursor = 0
        referer = "https://live.bilibili.com/\(recording.roomID)"
        liveDanmakuStatus = .connected

        replayDanmaku = LiveRecorder.danmaku(for: recording).sorted { $0.t < $1.t }
        if !replayDanmaku.isEmpty {
            let items = replayDanmaku.map { entry in
                DanmakuItem(time: entry.t,
                            mode: entry.mode ?? 1,
                            color: entry.color,
                            text: entry.text,
                            fontSize: entry.fontSize ?? 25)
            }
            danmakuItems = Self.assignLanes(items)
        }

        guard FileManager.default.fileExists(atPath: recording.mediaURL.path) else {
            throw BiliError.decoding("录制文件已不存在")
        }
        let asset = AVURLAsset(url: recording.mediaURL)
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 2
        setCurrentItem(item)
        if let length = try? await asset.load(.duration),
           length.seconds.isFinite, length.seconds > 0 {
            duration = length.seconds
        }
        player.defaultRate = Float(playbackRate)
        startPlayback()
        isPlaying = true
    }

    /// 回放时按播放进度把录制下来的弹幕重新投放到聊天面板。
    private func syncReplayDanmaku() {
        // 拖动进度条回退后，清空列表并从头补发。
        if replayCursor > 0, replayDanmaku[replayCursor - 1].t > currentTime + 0.8 {
            replayCursor = 0
            liveMessages = []
        }
        while replayCursor < replayDanmaku.count,
              replayDanmaku[replayCursor].t <= currentTime {
            let entry = replayDanmaku[replayCursor]
            let seq = replaySeq
            replaySeq += 1
            let color = NSColor(srgbRed: CGFloat((entry.color >> 16) & 0xFF) / 255,
                                green: CGFloat((entry.color >> 8) & 0xFF) / 255,
                                blue: CGFloat(entry.color & 0xFF) / 255,
                                alpha: 1)
            liveMessages.append(LiveDanmakuMessage(id: seq,
                                                   nickname: entry.nickname,
                                                   text: entry.text,
                                                   color: color))
            replayCursor += 1
        }
        if liveMessages.count > 200 {
            liveMessages.removeFirst(liveMessages.count - 200)
        }

        // 醒目留言与弹幕一样随进度投放；进度回退时清空并重新补发。
        if replaySuperChatCursor > 0,
           replaySuperChats[replaySuperChatCursor - 1].t > currentTime + 0.8 {
            replaySuperChatCursor = 0
            liveSuperChats = []
        }
        while replaySuperChatCursor < replaySuperChats.count,
              replaySuperChats[replaySuperChatCursor].t <= currentTime {
            let entry = replaySuperChats[replaySuperChatCursor]
            liveSuperChats.append(LiveSuperChat(id: -(replaySuperChatCursor + 1),
                                                nickname: entry.nickname,
                                                face: entry.face,
                                                price: entry.price,
                                                background: entry.background,
                                                foreground: entry.foreground,
                                                text: entry.text,
                                                duration: entry.duration,
                                                ts: Int(entry.t * 1000)))
            replaySuperChatCursor += 1
        }
        if liveSuperChats.count > 200 {
            liveSuperChats.removeFirst(liveSuperChats.count - 200)
        }
    }

    /// 并行探测候选 HLS 节点，取最先响应的地址；探测超时则退回首选地址。
    /// ts 封装已在直播场景验证过，优先在 ts 节点中择优，没有 ts 时再退回 fmp4。
    private func pickLiveStreamURL(_ candidates: [LiveStreamCandidate]) async -> URL? {
        let preferred = candidates.filter { $0.format == "ts" }
        let pool = preferred.isEmpty ? candidates : preferred
        let urls = pool.compactMap { URL(string: $0.url) }
        guard let first = urls.first else { return nil }
        guard urls.count > 1 else { return first }

        let referer = self.referer
        return await withCheckedContinuation { continuation in
            let lock = NSLock()
            var finished = false
            var best: (url: URL, speed: Double)?
            var pending = urls.count

            func finish(_ url: URL?) {
                lock.lock()
                if finished {
                    lock.unlock()
                    return
                }
                finished = true
                lock.unlock()
                continuation.resume(returning: url)
            }

            func record(_ url: URL, speed: Double) {
                lock.lock()
                if best == nil || speed > best!.speed {
                    best = (url, speed)
                }
                pending -= 1
                let allDone = pending == 0
                // 已达原画所需带宽就不再等其它节点，尽早开播。
                let fastEnough = speed >= 1_000_000
                let chosen = best?.url
                lock.unlock()
                if allDone || fastEnough { finish(chosen ?? first) }
            }

            for url in urls {
                Task.detached {
                    let speed = await Self.liveNodeSpeed(url: url, referer: referer)
                    record(url, speed: speed ?? 0)
                }
            }

            // 超时未测完时用当前最快的节点，避免进入直播间等待过久。
            Task.detached {
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                lock.lock()
                let chosen = best?.url ?? first
                lock.unlock()
                finish(chosen)
            }
        }
    }

    /// 节点测速：读取 playlist 后试拉首个分段的 256KB，用耗时估算吞吐。
    /// 只探测连通性容易选中「能连但很慢」的节点，高码率画质会因此频繁卡顿。
    private nonisolated static func liveNodeSpeed(url: URL, referer: String) async -> Double? {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 3
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: config)

        func authorize(_ request: inout URLRequest) {
            request.timeoutInterval = 3
            request.setValue(referer, forHTTPHeaderField: "Referer")
            request.setValue(BiliClient.userAgent, forHTTPHeaderField: "User-Agent")
            request.setValue("https://live.bilibili.com", forHTTPHeaderField: "Origin")
        }

        var playlistRequest = URLRequest(url: url)
        authorize(&playlistRequest)
        guard let (data, response) = try? await session.data(for: playlistRequest),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let text = String(data: data, encoding: .utf8) else { return nil }

        let segmentLine = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !$0.hasPrefix("#") }
        guard let line = segmentLine,
              let segment = URL(string: line, relativeTo: url) else { return 0.001 }

        var segmentRequest = URLRequest(url: segment)
        authorize(&segmentRequest)
        let start = Date()
        var bytes = 0
        do {
            let (stream, response) = try await session.bytes(for: segmentRequest)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode) else { return nil }
            // CDN 会忽略 Range 直接返回整段，只读到 256KB 就断开，够判断速度又不拖延开播。
            for try await _ in stream {
                bytes += 1
                if bytes >= 262_144 { break }
            }
        } catch {
            guard bytes > 0 else { return nil }
        }
        let elapsed = max(0.05, Date().timeIntervalSince(start))
        return Double(bytes) / elapsed
    }

    // MARK: - 播放地址

    private func refreshPlayURL() async throws {
        guard let cid else { throw BiliError.decoding("缺少视频 cid") }

        // 1) DASH 才能提供 1080P 以上清晰度，以及杜比全景声 / Hi-Res 无损音轨。
        //    同时用它补全画质菜单（单文件 MP4 接口只返回 1080P 及以下）。
        //    MP4 请求与 DASH 并行，需要快速起播时不再多等一轮网络。
        async let mp4Request = fetchMP4PlayURL(cid: cid)
        let dashData = try? await requestPlayURL(cid: cid, fnval: 4048)
        if let dashData {
            updateQualities(from: dashData)
        }

        let hasHighQualityAudio = (dashData?.dash?.flac?.audio != nil)
            || !((dashData?.dash?.dolby?.audio ?? []).isEmpty)
        let wantsHighQuality = selectedQuality > 80

        // 2) 普通清晰度且没有高音质音轨时，优先单文件 MP4 快速起播：
        //    DASH 的 mcdn 主地址 AVFoundation 直接判为不支持，备用 CDN 读 moov 较慢。
        if !wantsHighQuality, !hasHighQualityAudio,
           let mp4 = await mp4Request,
           let raw = mp4.durl?.first?.url, let url = URL(string: raw) {
            audioQualityTitle = ""
            let item = AVPlayerItem(asset: AVURLAsset(url: url, options: assetOptions()))
            retainDashLoaders([])
            replaceItem(item, duration: nil)
            return
        }

        // 3) 高清晰度 / 高音质走 DASH 合成播放。
        let data: PlayURLData
        if let dashData {
            data = dashData
        } else {
            data = try await requestPlayURL(cid: cid, fnval: 4048)
            updateQualities(from: data)
        }
        try await applyPlayURL(data)
    }

    /// 单文件 MP4 地址（1080P 及以下快速起播用），失败不抛错。
    private func fetchMP4PlayURL(cid: Int) async -> PlayURLData? {
        try? await requestPlayURL(cid: cid, fnval: 1)
    }

    private func requestPlayURL(cid: Int, fnval: Int) async throws -> PlayURLData {
        if let bvid {
            return try await BiliAPI.playURL(bvid: bvid, cid: cid,
                                             quality: selectedQuality, fnval: fnval)
        }
        if let episodeID {
            return try await BiliAPI.bangumiPlayURL(epID: episodeID, cid: cid,
                                                    quality: selectedQuality, fnval: fnval)
        }
        throw BiliError.decoding("缺少视频信息")
    }

    private func updateQualities(from data: PlayURLData) {
        var seen = Set<Int>()
        let list = zip(data.accept_quality ?? [], data.accept_description ?? [])
            .compactMap { pair -> QualityOption? in
                guard seen.insert(pair.0).inserted else { return nil }
                return QualityOption(id: pair.0, title: pair.1)
            }
            .sorted { $0.id > $1.id }
        if !list.isEmpty {
            qualities = list
        }
        if let quality = data.quality, (data.accept_quality ?? []).contains(quality) {
            selectedQuality = quality
        }
    }

    private func applyPlayURL(_ data: PlayURLData) async throws {
        if let dash = data.dash {
            let headers = [
                "Referer": referer,
                "User-Agent": BiliClient.userAgent,
                "Origin": "https://www.bilibili.com"
            ]
            guard let selection = await makeDashLoader(videos: videoCandidates(dash),
                                                       audios: audioCandidates(dash),
                                                       headers: headers) else {
                throw BiliError.decoding("该视频暂不支持播放（编码不兼容）")
            }
            audioQualityTitle = Self.audioQualityName(selection.audioID)
            guard let asset = selection.loader.makeAsset() else {
                throw BiliError.decoding("该视频暂不支持播放（编码不兼容）")
            }
            let item = AVPlayerItem(asset: asset)
            retainDashLoaders([selection.loader])
            replaceItem(item, duration: dash.duration.map { Double($0) })
        } else if let durl = data.durl?.first?.url, let url = URL(string: durl) {
            audioQualityTitle = ""
            let asset = AVURLAsset(url: url, options: assetOptions())
            let item = AVPlayerItem(asset: asset)
            let length = try await asset.load(.duration)
            retainDashLoaders([])
            replaceItem(item, duration: length.seconds)
        } else {
            throw BiliError.decoding("未获取到可播放的视频流")
        }
    }

    /// 选中并在 CDN 上验证过的 DASH 组合。
    private struct DashSelection {
        let loader: DashResourceLoader
        let audioID: Int?
    }

    private static func audioQualityName(_ id: Int?) -> String {
        switch id ?? 0 {
        case 30251: return "Hi-Res 无损"
        case 30250: return "杜比全景声"
        default: return ""
        }
    }

    /// 依次尝试音视频轨的各个 CDN 地址，取第一个能读到索引的组合。
    /// 音轨不可用时退化为纯视频播放，不影响画面。
    private func makeDashLoader(videos: [DashTrack], audios: [DashTrack],
                                headers: [String: String]) async -> DashSelection? {
        var audioURL: URL?
        var audioID: Int?
        for track in audios.prefix(3) {
            guard let raw = track.url, let url = URL(string: raw) else { continue }
            if await DashResourceLoader.hasIndex(url, headers: headers) {
                audioURL = url
                audioID = track.id
                break
            }
        }

        var tried = 0
        for track in videos {
            var candidates: [String] = []
            if let url = track.url, !url.isEmpty { candidates.append(url) }
            candidates.append(contentsOf: track.backups)
            for value in candidates where tried < 4 {
                guard let url = URL(string: value) else { continue }
                tried += 1
                let loader = DashResourceLoader(videoURL: url, audioURL: audioURL, headers: headers)
                if await loader.prepare() {
                    return DashSelection(loader: loader, audioID: audioID)
                }
                loader.invalidate()
            }
        }
        return nil
    }

    /// 保活当前播放项使用的 DASH 转发器，其余立即释放。
    private func retainDashLoaders(_ loaders: [DashResourceLoader?]) {
        let next = loaders.compactMap { $0 }
        let keep = Set(next.map { ObjectIdentifier($0) })
        dashLoaders.filter { !keep.contains(ObjectIdentifier($0)) }.forEach { $0.invalidate() }
        dashLoaders = next
    }

    /// 同步播放进度到独立时钟，供弹幕层与进度条观察。
    private func setCurrentTime(_ value: Double) {
        currentTime = value
        clock.time = value
    }

    private func replaceItem(_ item: AVPlayerItem, duration: Double?) {
        // 点播缓冲 10 秒：足以覆盖高码率分片下载耗时，又不会拖慢起播。
        item.preferredForwardBufferDuration = 10
        setCurrentItem(item)
        if let duration, duration.isFinite, duration > 0 {
            self.duration = duration
        } else {
            // 时长异步加载：不要在时间回调里同步读 AVPlayerItem.duration，
            // 该属性会在主线程等待资源加载线程，容易触发优先级反转。
            Task { [weak self] in
                guard let self,
                      let loaded = try? await item.asset.load(.duration),
                      loaded.seconds.isFinite, loaded.seconds > 0,
                      self.player.currentItem === item else { return }
                self.duration = loaded.seconds
            }
        }
        player.defaultRate = Float(playbackRate)
        startPlayback()
        isPlaying = true
    }

    /// 预滚后再开播：让音频渲染器与视频一起就绪，避免「画面先出、声音晚几秒」。
    /// 预滚要求 AVPlayer 已进入 readyToPlay（否则会抛异常），最多等 3 秒；
    /// 预滚完成或 1.2 秒超时都会开播，不无限拖慢首帧。
    private func startPlayback() {
        playGeneration += 1
        let generation = playGeneration
        let player = self.player
        // 确保没有残留的静音/零音量状态。
        player.isMuted = false
        player.volume = Float(volume)

        Task { [weak self] in
            for _ in 0..<60 {
                guard let self, self.playGeneration == generation else { return }
                if player.status == .readyToPlay { break }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            guard let self, self.playGeneration == generation else { return }

            guard player.status == .readyToPlay else {
                // 长时间未就绪：直接开播，交给播放器自己的缓冲/错误流程处理。
                player.play()
                return
            }

            // 此刻状态已就绪且在同一主线程内立即调用，避免状态竞态。
            player.preroll(atRate: 1) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.playGeneration == generation else { return }
                    player.play()
                }
            }

            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard self.playGeneration == generation else { return }
            player.play()
        }
    }

    /// 优先当前所选清晰度，AVC 优先（兼容性最好），同级按码率从高到低。
    private func videoCandidates(_ dash: DashData) -> [DashTrack] {
        let videos = dash.video ?? []
        func rank(_ codecid: Int?) -> Int {
            switch codecid ?? 7 {
            case 7, 0: return 0
            case 12: return 1
            case 13: return 2
            default: return 3
            }
        }
        let matched = videos.filter { ($0.id ?? 0) == selectedQuality }
        let lower = videos.filter { ($0.id ?? 0) < selectedQuality }
        let bestLowerID = lower.map { $0.id ?? 0 }.max()
        let nearest = bestLowerID.map { id in lower.filter { ($0.id ?? 0) == id } } ?? []

        func ordered(_ list: [DashTrack]) -> [DashTrack] {
            list.sorted { lhs, rhs in
                let lr = rank(lhs.codecid), rr = rank(rhs.codecid)
                if lr != rr { return lr < rr }
                if (lhs.id ?? 0) != (rhs.id ?? 0) { return (lhs.id ?? 0) > (rhs.id ?? 0) }
                return (lhs.bandwidth ?? 0) > (rhs.bandwidth ?? 0)
            }
        }

        let used = Set(matched.map { $0.id ?? 0 } + nearest.map { $0.id ?? 0 })
        let rest = videos.filter { !used.contains($0.id ?? 0) }
        return ordered(matched) + ordered(nearest) + ordered(rest)
    }

    /// 音轨优先级：Hi-Res 无损 > 杜比全景声 > 普通 AAC（按码率从高到低）。
    private func audioCandidates(_ dash: DashData) -> [DashTrack] {
        var tracks: [DashTrack] = []
        if let flac = dash.flac, let track = flac.audio, flac.display != false {
            tracks.append(track)
        }
        tracks.append(contentsOf: dash.dolby?.audio ?? [])
        let plain = (dash.audio ?? []).filter { track in
            // 杜比/Hi-Res 音轨已在 dash.audio 中时避免重复。
            guard let id = track.id else { return true }
            return id != 30250 && id != 30251
        }.sorted { ($0.bandwidth ?? 0) > ($1.bandwidth ?? 0) }
        tracks.append(contentsOf: plain)
        return tracks
    }

    private func assetOptions() -> [String: Any] {
        ["AVURLAssetHTTPHeaderFieldsKey": [
            "Referer": referer,
            "User-Agent": BiliClient.userAgent,
            "Origin": "https://www.bilibili.com"
        ]]
    }

    /// 当前播放分 P 的下载信息。
    var downloadSource: DownloadSource? {
        guard let cid else { return nil }
        return DownloadSource(bvid: bvid, episodeID: episodeID, cid: cid, referer: referer)
    }

    /// 直播与录制回放都使用聊天面板展示弹幕。
    var showsLiveChat: Bool {
        isLive || isRecordingPlayback
    }

    // MARK: - 控制

    /// 仅在播放器真正处于播放状态时阻止屏幕息屏与系统待机。
    /// 暂停、播放结束、直播断流或加载失败后立即恢复，避免窗口还开着却无法待机。
    private func updateSleepAssertion() {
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
        liveReconnectTask?.cancel()
        liveReconnectTask = nil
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
    private func startHistoryReporting() {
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

    private func reportHistory() async {
        guard episodeID == nil, let aid, let cid, currentTime > 1 else { return }
        await BiliAPI.reportVideoHistory(aid: aid, cid: cid, progress: currentTime)
    }

    /// 暂停/关闭时补报一次，避免刚看几秒就退出丢失记录。
    private func reportHistoryBeforeStopping() {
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
        UserDefaults.standard.set(next, forKey: "player.volume")
        showKeyHint("音量 \(Int((next * 100).rounded()))%")
    }

    private func showKeyHint(_ text: String) {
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
    private func handleLiveStreamInterruption() {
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
    private func handleLiveEnded() {
        guard !liveEnded else { return }
        liveEnded = true
        isPlaying = false
        if let frame = captureLiveFrame() { liveEndFrame = frame }
    }

    private func captureLiveFrame() -> NSImage? {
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
    private func setCurrentItem(_ item: AVPlayerItem) {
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

    private func saveSnapshot(_ buffer: CVPixelBuffer) -> URL? {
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
    private static func snapshotDirectory(for title: String) -> URL {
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

    private func loadRelation() async {
        guard let bvid, BiliClient.shared.isLoggedIn else { return }
        guard let relation = try? await BiliAPI.videoRelation(bvid: bvid), self.bvid == bvid else { return }
        isLiked = relation.like ?? false
        isFavorited = relation.favorite ?? false
        coinsGiven = relation.coin ?? 0
    }

    /// 相关视频推荐，加载失败时保持为空。
    private func loadRelated() async {
        guard let bvid else { return }
        relatedVideos = []
        isLoadingRelated = true
        defer { isLoadingRelated = false }
        guard let list = try? await BiliAPI.relatedVideos(bvid: bvid), self.bvid == bvid else { return }
        relatedVideos = list
    }

    /// 视频章节（分段），没有章节时保持为空。
    private func loadChapters() async {
        guard let aid, let cid else { return }
        let list = (try? await BiliAPI.videoChapters(aid: aid, cid: cid)) ?? []
        guard self.cid == cid else { return }
        chapters = list
    }

    /// 当前播放视频的 aid 与标识，供播放页的推荐反馈使用。
    var currentAid: Int? { aid }
    var currentVideoID: String { bvid ?? aid.map { "av\($0)" } ?? "" }

    func toggleLike() async {
        guard let aid else { return }
        let target = !isLiked
        guard let code = try? await BiliAPI.likeVideo(aid: aid, like: target), code == 0 else { return }
        isLiked = target
        likeCount = max(0, likeCount + (target ? 1 : -1))
    }

    func addCoin() async {
        guard let aid, coinsGiven < 2 else { return }
        guard let code = try? await BiliAPI.addCoin(aid: aid), code == 0 else { return }
        coinsGiven += 1
        coinCount += 1
    }

    /// 打开收藏弹窗时加载收藏夹列表，并回显当前视频已在哪些收藏夹中。
    func loadFavoriteFolders(userMid: Int?) async {
        guard let userMid else { return }
        favoriteFoldersLoading = true
        defer { favoriteFoldersLoading = false }
        let folders = (try? await BiliAPI.favoriteFolders(mid: userMid))?.list ?? []
        favoriteFolders = folders
        guard let aid else {
            favoritedFolderIDs = []
            return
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
    }

    /// 勾选 / 取消勾选某个收藏夹：勾选即收藏到该收藏夹，取消勾选即从该收藏夹移除。
    func toggleFavoriteFolder(_ folderID: Int) async {
        guard let aid else { return }
        let add = !favoritedFolderIDs.contains(folderID)
        guard let code = try? await BiliAPI.favoriteVideo(aid: aid, folderID: folderID, add: add),
              code == 0 else { return }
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
    }

    // MARK: - 弹幕与评论

    private func loadDanmaku(cid: Int) async {
        guard let items = try? await BiliClient.shared.fetchDanmaku(cid: cid) else { return }
        danmakuItems = Self.assignLanes(items)
    }

    // MARK: - 直播弹幕

    private func connectLiveDanmaku(roomID: Int) {
        liveDanmaku?.disconnect()
        liveDanmakuStatus = .connecting
        let client = LiveDanmakuClient()
        client.onDanmaku = { [weak self] item, nickname in
            self?.appendLiveDanmaku(item, nickname: nickname)
        }
        client.onSuperChat = { [weak self] message in
            self?.appendSuperChat(message)
        }
        client.onState = { [weak self] state in
            self?.liveDanmakuStatus = state
        }
        client.connect(roomID: roomID)
        liveDanmaku = client
    }

    private func appendLiveDanmaku(_ incoming: DanmakuItem, nickname: String) {
        let item = DanmakuItem(time: currentTime,
                               mode: incoming.mode,
                               color: incoming.color,
                               text: incoming.text,
                               fontSize: incoming.fontSize)
        let color = NSColor(srgbRed: CGFloat((incoming.color >> 16) & 0xFF) / 255,
                            green: CGFloat((incoming.color >> 8) & 0xFF) / 255,
                            blue: CGFloat(incoming.color & 0xFF) / 255,
                            alpha: 1)
        let seq = liveDanmakuSeq
        danmakuItems.append(DanmakuLaneItem(id: seq,
                                            item: item,
                                            lane: nextLiveLane % 7,
                                            color: color))
        liveMessages.append(LiveDanmakuMessage(id: seq,
                                               nickname: nickname,
                                               text: item.text,
                                               color: color))
        liveDanmakuSeq += 1
        nextLiveLane += 1

        if let roomID = liveRoomID {
            LiveRecorder.shared.recordDanmaku(owner: recordingOwner,
                                              roomID: roomID,
                                              nickname: nickname,
                                              text: item.text,
                                              color: incoming.color,
                                              mode: incoming.mode,
                                              fontSize: incoming.fontSize)
        }

        // 只保留仍在屏幕上的弹幕，避免长时间直播累积占内存。
        danmakuItems.removeAll { currentTime - $0.item.time > 13 }
        if danmakuItems.count > 300 {
            danmakuItems.removeFirst(danmakuItems.count - 300)
        }
        if liveMessages.count > 200 {
            liveMessages.removeFirst(liveMessages.count - 200)
        }
    }

    /// 醒目留言按 id 去重，只保留最近 200 条，长时间直播也不会无限累积。
    private func appendSuperChat(_ message: LiveSuperChat) {
        guard !liveSuperChats.contains(where: { $0.id == message.id }) else { return }
        liveSuperChats.append(message)
        liveSuperChats.sort { $0.ts < $1.ts }
        if liveSuperChats.count > 200 {
            liveSuperChats.removeFirst(liveSuperChats.count - 200)
        }
        // 正在录制时把醒目留言一并写入时间轴，回放时按进度重现。
        if let roomID = liveRoomID {
            LiveRecorder.shared.recordSuperChat(owner: recordingOwner, roomID: roomID, message: message)
        }
        // 同时写入本地缓存：服务端过期后仍能看到客户端收到过的留言。
        if let cacheID = liveCacheRoomID ?? liveRoomID {
            SuperChatStore.shared.merge(roomID: cacheID, [message])
        }
    }

    /// 删除选中的醒目留言，并同步清理本地缓存。
    func removeSuperChats(_ ids: Set<Int>) {
        guard !ids.isEmpty else { return }
        liveSuperChats.removeAll { ids.contains($0.id) }
        if let cacheID = liveCacheRoomID ?? liveRoomID {
            SuperChatStore.shared.remove(roomID: cacheID, ids: ids)
        }
    }

    /// 先用本地缓存铺满，再补上服务端仍在展示期内的留言。
    private func loadSuperChatHistory(roomID: Int) async {
        mergeSuperChats(SuperChatStore.shared.messages(roomID: roomID))
        guard let history = try? await BiliAPI.liveSuperChatHistory(roomID: roomID),
              !history.isEmpty else { return }
        mergeSuperChats(history)
        SuperChatStore.shared.merge(roomID: roomID, history)
    }

    private func mergeSuperChats(_ messages: [LiveSuperChat]) {
        guard !messages.isEmpty else { return }
        var known = Set(liveSuperChats.map(\.id))
        var merged = liveSuperChats
        for item in messages where known.insert(item.id).inserted {
            merged.append(item)
        }
        merged.sort { $0.ts < $1.ts }
        if merged.count > 200 {
            merged.removeFirst(merged.count - 200)
        }
        liveSuperChats = merged
    }

    /// 历史弹幕只有内容与昵称，没有颜色信息，统一按白色（浅色背景下会自动转深色）。
    private func loadLiveHistory(roomID: Int) async {
        guard let history = try? await BiliAPI.liveHistoryDanmaku(roomID: roomID),
              !history.isEmpty else { return }

        var messages: [LiveDanmakuMessage] = []
        messages.reserveCapacity(history.count)
        for entry in history where !entry.text.isEmpty {
            let seq = liveDanmakuSeq
            liveDanmakuSeq += 1
            messages.append(LiveDanmakuMessage(id: seq,
                                               nickname: entry.nickname,
                                               text: entry.text,
                                               color: .white))
        }
        // 历史弹幕插在实时弹幕之前；期间可能已有实时弹幕到达。
        liveMessages.insert(contentsOf: messages, at: 0)
        if liveMessages.count > 200 {
            liveMessages.removeFirst(liveMessages.count - 200)
        }
    }

    private static func assignLanes(_ items: [DanmakuItem]) -> [DanmakuLaneItem] {
        let sorted = items
            .filter { !$0.text.isEmpty }
            .sorted { $0.time < $1.time }
            .prefix(6000)
        var scrollFree = [Double](repeating: 0, count: 7)
        var topFree = [Double](repeating: 0, count: 3)
        var bottomFree = [Double](repeating: 0, count: 3)
        var result: [DanmakuLaneItem] = []
        result.reserveCapacity(sorted.count)

        for (index, item) in sorted.enumerated() {
            var lane = 0
            switch item.mode {
            case 5:
                lane = topFree.firstIndex(where: { $0 <= item.time }) ?? 0
                topFree[lane] = item.time + 4.5
            case 4:
                lane = bottomFree.firstIndex(where: { $0 <= item.time }) ?? 0
                bottomFree[lane] = item.time + 4.5
            default:
                lane = scrollFree.firstIndex(where: { $0 <= item.time }) ?? (index % scrollFree.count)
                let stay = min(12.0, 7.0 + Double(item.text.count) * 0.12)
                scrollFree[lane] = item.time + stay
            }
            let color = NSColor(srgbRed: CGFloat((item.color >> 16) & 0xFF) / 255,
                                green: CGFloat((item.color >> 8) & 0xFF) / 255,
                                blue: CGFloat(item.color & 0xFF) / 255,
                                alpha: 1)
            result.append(DanmakuLaneItem(id: index, item: item, lane: lane, color: color))
        }
        return result
    }

    private func loadComments() async {
        guard let aid else { return }
        isLoadingComments = true
        defer { isLoadingComments = false }
        guard let data = try? await BiliAPI.replies(aid: aid, sort: commentSort) else { return }
        comments = data.replies ?? []
        repliesCount = data.page?.count ?? 0
        await resolveUpLocation(comments: data.replies ?? [], pinned: data.upper?.top)
    }

    /// 切换评论排序并重新加载。
    func setCommentSort(_ sort: Int) async {
        guard commentSort != sort else { return }
        commentSort = sort
        await loadComments()
    }

    /// UP 主的 IP 属地：优先取本人（含置顶）评论的属地，没有再退回空间页的所在地。
    private func resolveUpLocation(comments: [Reply], pinned: Reply?) async {
        guard let upMid else { return }
        let candidates = [pinned].compactMap { $0 } + comments
        if let location = candidates.first(where: { $0.member?.mid == String(upMid) })?.location {
            upLocation = location
            return
        }
        if let place = await BiliAPI.spacePlace(mid: upMid) {
            upLocation = "所在地：\(place)"
        }
    }

    // MARK: - 评论互动

    /// 当前登录账号的 mid，用于判断评论是否由自己发布。
    var myMid: Int {
        Int(BiliClient.shared.cookieValue("DedeUserID") ?? "") ?? 0
    }

    func isMine(_ reply: Reply) -> Bool {
        guard myMid > 0, let mid = Int(reply.member?.mid ?? "") else { return false }
        return mid == myMid
    }

    /// 列表里是否已经有自己刚发布的那条评论。
    private func hasComment(_ message: String) -> Bool {
        comments.contains { isMine($0) && $0.content?.message == message }
    }

    /// 发表评论。返回错误提示，nil 表示成功。
    func postComment(_ text: String) async -> String? {
        guard let aid else { return "当前内容不支持评论" }
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return "评论内容不能为空" }
        isPostingComment = true
        defer { isPostingComment = false }
        do {
            let code = try await BiliAPI.addReply(aid: aid, message: message)
            guard code == 0 else { return Self.commentError(code) }
            // 发布成功后按时间排序，保证自己的评论能立刻出现在列表顶部。
            commentSort = 0
            await loadComments()
            // 服务端索引有延迟，短时间内重试直到自己的评论出现。
            var attempts = 0
            while !hasComment(message), attempts < 3 {
                try? await Task.sleep(nanoseconds: 700_000_000)
                await loadComments()
                attempts += 1
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// 回复某条评论（可以是对楼中楼里某条回复的回复）。返回错误提示，nil 表示成功。
    func reply(to target: Reply, text: String) async -> String? {
        guard let aid, let targetRpid = target.rpid else { return "当前内容不支持回复" }
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return "回复内容不能为空" }
        // 顶层评论的 root 为 0，此时根评论就是它自己。
        let root = target.root.flatMap { $0 > 0 ? $0 : nil } ?? targetRpid
        isPostingComment = true
        defer { isPostingComment = false }
        do {
            let code = try await BiliAPI.addReply(aid: aid, message: message,
                                                  root: root, parent: targetRpid)
            guard code == 0 else { return Self.commentError(code) }
            await loadReplies(root: root)
            // 服务端索引有延迟，短时间内重试直到自己的回复出现。
            var attempts = 0
            while !(replyThreads[root]?.contains { isMine($0) && $0.content?.message == message } ?? false),
                  attempts < 3 {
                try? await Task.sleep(nanoseconds: 700_000_000)
                await loadReplies(root: root)
                attempts += 1
            }
            if let index = comments.firstIndex(where: { $0.rpid == root }) {
                comments[index].rcount = (comments[index].rcount ?? 0) + 1
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// 点赞 / 取消点赞。先本地更新，失败时回滚。返回错误提示，nil 表示成功。
    func toggleLike(_ reply: Reply) async -> String? {
        guard let aid, let rpid = reply.rpid else { return nil }
        let wasLiked = reply.isLiked
        applyLike(rpid: rpid, liked: !wasLiked)
        do {
            let code = try await BiliAPI.likeReply(aid: aid, rpid: rpid, liked: wasLiked)
            guard code == 0 else {
                applyLike(rpid: rpid, liked: wasLiked)
                return Self.commentError(code)
            }
            return nil
        } catch {
            applyLike(rpid: rpid, liked: wasLiked)
            return error.localizedDescription
        }
    }

    private func applyLike(rpid: Int, liked: Bool) {
        for index in comments.indices where comments[index].rpid == rpid {
            let before = comments[index].isLiked
            comments[index].action = liked ? 1 : 0
            guard before != liked else { continue }
            comments[index].like = max(0, (comments[index].like ?? 0) + (liked ? 1 : -1))
        }
        for root in replyThreads.keys {
            guard var list = replyThreads[root],
                  let index = list.firstIndex(where: { $0.rpid == rpid }) else { continue }
            let before = list[index].isLiked
            list[index].action = liked ? 1 : 0
            if before != liked {
                list[index].like = max(0, (list[index].like ?? 0) + (liked ? 1 : -1))
            }
            replyThreads[root] = list
        }
    }

    /// 拉取某条评论下的回复（楼中楼）。
    func loadReplies(root: Int) async {
        guard let aid, !loadingThreads.contains(root) else { return }
        loadingThreads.insert(root)
        defer { loadingThreads.remove(root) }
        guard let data = try? await BiliAPI.replyReplies(aid: aid, root: root) else { return }
        replyThreads[root] = data.replies ?? []
    }

    /// 删除自己的评论或回复。`root` 为所属根评论（顶层评论传 nil）。返回错误提示，nil 表示成功。
    func delete(_ reply: Reply, root: Int?) async -> String? {
        guard let aid, let rpid = reply.rpid else { return "无法删除该评论" }
        do {
            let code = try await BiliAPI.deleteReply(aid: aid, rpid: rpid)
            guard code == 0 else { return Self.commentError(code) }
            if let root, root != rpid {
                replyThreads[root]?.removeAll { $0.rpid == rpid }
                if let index = comments.firstIndex(where: { $0.rpid == root }) {
                    comments[index].rcount = max(0, (comments[index].rcount ?? 1) - 1)
                }
            } else {
                comments.removeAll { $0.rpid == rpid }
                replyThreads[rpid] = nil
            }
            repliesCount = max(0, repliesCount - 1)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private static func commentError(_ code: Int) -> String {
        switch code {
        case -101: return "请先登录后再操作"
        case -111, -412: return "触发了风控校验，请稍后再试"
        case -400: return "请求参数有误"
        case 12002: return "评论内容过短"
        case 12009: return "该内容已关闭评论区"
        case 12051: return "操作太频繁，请稍后再试"
        case 12061: return "评论被系统拦截，请修改后重试"
        case 12064: return "不能只发送标点符号"
        default: return "操作失败（\(code)）"
        }
    }

    // MARK: - 直播间互动

    /// 发送直播弹幕。返回错误提示，nil 表示成功。
    func sendLiveDanmaku(_ text: String) async -> String? {
        guard let roomID = liveRoomID else { return "当前不在直播间" }
        guard BiliClient.shared.isLoggedIn else { return "请先登录后再发送弹幕" }
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return "弹幕内容不能为空" }
        guard message.count <= 20 else { return "弹幕最多 20 个字" }
        isSendingDanmaku = true
        defer { isSendingDanmaku = false }
        do {
            let code = try await BiliAPI.sendLiveDanmaku(roomID: roomID, message: message)
            guard code == 0 else { return Self.liveError(code) }
            return nil
        } catch {
            return error.localizedDescription
        }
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

    private static func liveError(_ code: Int) -> String {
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
