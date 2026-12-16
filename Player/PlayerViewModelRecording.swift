import Foundation
import AVFoundation
import AppKit
import CoreImage

extension PlayerViewModel {

    // MARK: - 直播录制

    /// 直播卡顿兜底：长时间停在「缓冲中」说明当前节点带宽不足，换一条更快的节点重连。
    func handleLiveStatusChange() {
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

    func recoverStalledLive() async {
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

    func loadRecording(_ recording: LiveRecording) async throws {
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
    func syncReplayDanmaku() {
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

    /// 候选地址：ts 封装已在直播场景验证过，优先在 ts 节点中择优，没有 ts 时再退回 fmp4。
    func liveStreamURLs(_ candidates: [LiveStreamCandidate]) -> [URL] {
        let preferred = candidates.filter { $0.format == "ts" }
        let pool = preferred.isEmpty ? candidates : preferred
        return pool.compactMap { URL(string: $0.url) }
    }

    /// 并行探测候选 HLS 节点，取最快的地址；探测超时则退回首选地址。
    func pickLiveStreamURL(_ candidates: [LiveStreamCandidate]) async -> URL? {
        await pickLiveStreamURLDetail(candidates)?.url
    }

    /// 与 `pickLiveStreamURL` 相同，但同时返回测得的带宽（字节/秒），供换源判断。
    func pickLiveStreamURLDetail(_ candidates: [LiveStreamCandidate]) async -> (url: URL, speed: Double)? {
        let urls = liveStreamURLs(candidates)
        guard let first = urls.first else { return nil }
        guard urls.count > 1 else { return (first, 0) }

        let referer = self.referer
        return await withCheckedContinuation { continuation in
            let lock = NSLock()
            var finished = false
            var best: (url: URL, speed: Double)?
            var pending = urls.count

            func finish(_ choice: (url: URL, speed: Double)?) {
                lock.lock()
                if finished {
                    lock.unlock()
                    return
                }
                finished = true
                lock.unlock()
                continuation.resume(returning: choice)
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
                let chosen = best
                lock.unlock()
                if allDone || fastEnough { finish(chosen ?? (first, 0)) }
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
                let chosen = lock.withLock { best ?? (first, 0) }
                finish(chosen)
            }
        }
    }

    /// 节点测速：读取 playlist 后试拉首个分段的 256KB，用耗时估算吞吐。
    /// 只探测连通性容易选中「能连但很慢」的节点，高码率画质会因此频繁卡顿。
    nonisolated static func liveNodeSpeed(url: URL, referer: String) async -> Double? {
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

}
