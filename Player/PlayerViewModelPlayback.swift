import Foundation
import AVFoundation
import AppKit
import CoreImage

extension PlayerViewModel {

    // MARK: - 播放地址

    func refreshPlayURL() async throws {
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
            // 长视频（例如充电专属完整版）的单文件 MP4 索引体积很大，AVPlayer 可能长时间无法就绪，
            // 超时仍未起播时自动回退到 DASH 分片播放。
            if let dashData {
                scheduleMP4Fallback(item: item, dash: dashData)
            }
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
    func fetchMP4PlayURL(cid: Int) async -> PlayURLData? {
        try? await requestPlayURL(cid: cid, fnval: 1)
    }

    /// MP4 快达到时限仍未就绪时改用 DASH 播放，避免一直停在加载中。
    func scheduleMP4Fallback(item: AVPlayerItem, dash: PlayURLData) {
        mp4FallbackTask?.cancel()
        mp4FallbackTask = Task { [weak self] in
            for _ in 0..<8 {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard !Task.isCancelled, let self,
                      self.player.currentItem === item else { return }
                if item.status == .readyToPlay {
                    self.mp4FallbackTask = nil
                    return
                }
                if item.status == .failed { break }
            }
            guard !Task.isCancelled, let self,
                  self.player.currentItem === item else { return }
            self.mp4FallbackTask = nil
            try? await self.applyPlayURL(dash)
        }
    }

    func requestPlayURL(cid: Int, fnval: Int) async throws -> PlayURLData {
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

    func updateQualities(from data: PlayURLData) {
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

    func applyPlayURL(_ data: PlayURLData) async throws {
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
    struct DashSelection {
        let loader: DashResourceLoader
        let audioID: Int?
    }

    static func audioQualityName(_ id: Int?) -> String {
        switch id ?? 0 {
        case 30251: return "Hi-Res 无损"
        case 30250: return "杜比全景声"
        default: return ""
        }
    }

    /// 依次尝试音视频轨的各个 CDN 地址，取第一个能读到索引的组合。
    /// 音轨不可用时退化为纯视频播放，不影响画面。
    func makeDashLoader(videos: [DashTrack], audios: [DashTrack],
                                headers: [String: String]) async -> DashSelection? {
        var audioURL: URL?
        var audioID: Int?
        var audioTried = 0
        for track in audios.prefix(3) {
            var candidates: [String] = []
            if let url = track.url, !url.isEmpty { candidates.append(url) }
            candidates.append(contentsOf: track.backups)
            for value in candidates where audioTried < 6 {
                guard let url = URL(string: value) else { continue }
                audioTried += 1
                if await DashResourceLoader.hasIndex(url, headers: headers) {
                    audioURL = url
                    audioID = track.id
                    break
                }
            }
            if audioURL != nil { break }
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
    func retainDashLoaders(_ loaders: [DashResourceLoader?]) {
        let next = loaders.compactMap { $0 }
        let keep = Set(next.map { ObjectIdentifier($0) })
        dashLoaders.filter { !keep.contains(ObjectIdentifier($0)) }.forEach { $0.invalidate() }
        dashLoaders = next
    }

    /// 同步播放进度到独立时钟，供弹幕层与进度条观察。
    func setCurrentTime(_ value: Double) {
        currentTime = value
        clock.time = value
    }

    func replaceItem(_ item: AVPlayerItem, duration: Double?) {
        mp4FallbackTask?.cancel()
        mp4FallbackTask = nil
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
    func startPlayback() {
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
    func videoCandidates(_ dash: DashData) -> [DashTrack] {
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
    func audioCandidates(_ dash: DashData) -> [DashTrack] {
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

    func assetOptions() -> [String: Any] {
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

}
