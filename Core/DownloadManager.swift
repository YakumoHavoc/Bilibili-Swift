import Foundation
@preconcurrency import AVFoundation
import CoreMedia
import AppKit

/// 下载来源：普通视频或番剧剧集。cid 为当前正在播放的分 P。
struct DownloadSource {
    let bvid: String?
    let episodeID: Int?
    let cid: Int
    let referer: String
}

struct DownloadTaskItem: Identifiable {
    enum State: Equatable {
        case preparing
        case downloading
        case merging
        case finished
        case failed
    }

    let id: UUID
    let title: String
    let qualityTitle: String
    let createdAt: Date
    var danmakuCount: Int = 0
    var state: State = .preparing
    var progress: Double = 0
    var fileURL: URL?
    var error: String?

    var isActive: Bool {
        state == .preparing || state == .downloading || state == .merging
    }

    var stateText: String {
        switch state {
        case .preparing: return "准备中"
        case .downloading: return "下载中 \(Int(progress * 100))%"
        case .merging: return "合并中"
        case .finished: return "已完成"
        case .failed: return "失败"
        }
    }
}

/// 每个视频/直播单独一个文件夹，meta.json 记录来源与文件列表，
/// 重新启动或迁移到其他设备后可直接扫描恢复下载页内容。
struct DownloadMeta: Codable {
    let id: UUID
    let title: String
    let qualityTitle: String
    let createdAt: Date
    let duration: Double
    let danmakuCount: Int
    let mediaFile: String
    let danmakuFile: String
    let bvid: String?
    let cid: Int?
    let episodeID: Int?
}

/// 视频下载：拉取 DASH 音视频流（与 bilibili-helper 一致），下载后合成为 MP4，并保存弹幕。
@MainActor
final class DownloadManager: ObservableObject {
    static let shared = DownloadManager()

    @Published private(set) var tasks: [DownloadTaskItem] = []

    /// 正在执行的任务句柄，用于取消当前网络请求。
    private var downloads: [UUID: FileDownloader] = [:]
    private var runners: [UUID: Task<Void, Never>] = [:]
    private var cancelled: Set<UUID> = []

    private init() {
        loadDownloads()
    }

    // MARK: - 对外接口

    func start(source: DownloadSource, quality: Int, qualityTitle: String, title: String, audioOnly: Bool = false) {
        let displayQuality = audioOnly ? "仅音频" : qualityTitle
        let item = DownloadTaskItem(id: UUID(), title: title, qualityTitle: displayQuality, createdAt: Date())
        tasks.insert(item, at: 0)
        let runner = Task { [weak self] in
            guard let self else { return }
            await self.run(id: item.id, source: source, quality: quality,
                           qualityTitle: displayQuality, title: title, audioOnly: audioOnly)
        }
        runners[item.id] = runner
    }

    func cancel(_ id: UUID) {
        cancelled.insert(id)
        runners[id]?.cancel()
        runners[id] = nil
        downloads[id]?.cancel()
        downloads[id] = nil
        tasks.removeAll { $0.id == id }
    }

    func clearFinished() {
        tasks.removeAll { $0.state == .finished || $0.state == .failed }
    }

    /// 重新扫描下载目录下的文件夹，恢复下载页内容（启动或打开下载页时调用）。
    /// 每个视频/直播一个文件夹，因此把整个目录复制到其他设备也能直接识别。
    func loadDownloads() {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: downloadDirectory,
                                                        includingPropertiesForKeys: [.isDirectoryKey]) else { return }
        var merged: [UUID: DownloadTaskItem] = [:]
        for folder in entries {
            let isDirectory = (try? folder.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            guard isDirectory else { continue }
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("meta.json")),
                  let meta = try? JSONDecoder().decode(DownloadMeta.self, from: data) else { continue }
            let media = folder.appendingPathComponent(meta.mediaFile)
            guard fm.fileExists(atPath: media.path) else { continue }
            var item = DownloadTaskItem(id: meta.id, title: meta.title,
                                        qualityTitle: meta.qualityTitle, createdAt: meta.createdAt)
            item.state = .finished
            item.progress = 1
            item.fileURL = media
            item.danmakuCount = meta.danmakuCount
            merged[item.id] = item
        }
        for item in tasks where item.isActive {
            merged[item.id] = item
        }
        tasks = merged.values.sorted { $0.createdAt > $1.createdAt }
    }

    func reveal(_ id: UUID) {
        guard let url = tasks.first(where: { $0.id == id })?.fileURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func revealDownloadsFolder() {
        NSWorkspace.shared.open(downloadDirectory)
    }

    // MARK: - 流程

    private func run(id: UUID, source: DownloadSource, quality: Int,
                     qualityTitle: String, title: String, audioOnly: Bool) async {
        defer {
            downloads[id] = nil
            runners[id] = nil
            cancelled.remove(id)
        }
        do {
            let data = try await requestPlayURL(source: source, quality: quality)
            if audioOnly {
                guard let dash = data.dash, pickAudioTrack(dash) != nil else {
                    throw BiliError.decoding("该视频暂不支持下载音频")
                }
                try await downloadAudioOnly(id: id, dash: dash, title: title,
                                            qualityTitle: qualityTitle, source: source)
                return
            }
            if let dash = data.dash, !(dash.video ?? []).isEmpty {
                do {
                    try await downloadDASH(id: id, dash: dash, quality: quality,
                                           title: title, qualityTitle: qualityTitle, source: source)
                    return
                } catch {
                    // 用户取消或 DASH 合成失败时不再走单文件兜底。
                    guard !cancelled.contains(id), !Task.isCancelled else { return }
                }
            }
            let muxed = try await requestPlayURL(source: source, quality: quality, fnval: 1)
            guard let urlString = muxed.durl?.first?.url else {
                throw BiliError.decoding("未获取到可下载的视频流")
            }
            try await downloadMuxed(id: id, urlString: urlString, title: title,
                                    qualityTitle: qualityTitle, source: source)
        } catch {
            guard !cancelled.contains(id), !Task.isCancelled,
                  var item = tasks.first(where: { $0.id == id }) else { return }
            item.state = .failed
            item.error = error.localizedDescription
            update(item)
        }
    }

    private func requestPlayURL(source: DownloadSource, quality: Int, fnval: Int = 4048) async throws -> PlayURLData {
        if let bvid = source.bvid {
            return try await BiliAPI.playURL(bvid: bvid, cid: source.cid, quality: quality, fnval: fnval)
        }
        if let episodeID = source.episodeID {
            return try await BiliAPI.bangumiPlayURL(epID: episodeID, cid: source.cid, quality: quality, fnval: fnval)
        }
        throw BiliError.decoding("缺少视频信息")
    }

    /// DASH：分别下载视频轨与音频轨，再合成 MP4。
    private func downloadDASH(id: UUID, dash: DashData, quality: Int, title: String,
                              qualityTitle: String, source: DownloadSource) async throws {
        guard let videoTrack = pickVideoTrack(dash, quality: quality) else {
            throw BiliError.decoding("未找到可下载的视频轨")
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("bili-download-\(id.uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        updateState(id, .downloading, progress: 0)

        let videoFile = tempDir.appendingPathComponent("video.mp4")
        let audioTrack = pickAudioTrack(dash)
        let hasAudio = audioTrack != nil

        try await downloadTrack(videoTrack, to: videoFile, id: id,
                                range: 0...(hasAudio ? 0.85 : 1.0))

        var audioFile: URL?
        if let audioTrack {
            let url = tempDir.appendingPathComponent("audio.mp4")
            try await downloadTrack(audioTrack, to: url, id: id, range: 0.85...1.0)
            audioFile = url
        }

        updateState(id, .merging, progress: 1.0)

        let folder = packageDirectory(titled: title)
        let output = folder.appendingPathComponent("video.mp4")
        try await MP4Remuxer.merge(video: videoFile, audio: audioFile, to: output)
        await finalize(id: id, folder: folder, mediaFile: "video.mp4",
                       source: source, title: title, qualityTitle: qualityTitle)
    }

    /// 仅下载音频：只拉取最佳 AAC 音轨并封装为 M4A，不下载视频轨。
    private func downloadAudioOnly(id: UUID, dash: DashData, title: String,
                                   qualityTitle: String, source: DownloadSource) async throws {
        guard let audioTrack = pickAudioTrack(dash) else {
            throw BiliError.decoding("未获取到可下载的音频流")
        }
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("bili-download-\(id.uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        updateState(id, .downloading, progress: 0)
        let audioFile = tempDir.appendingPathComponent("audio.m4a")
        try await downloadTrack(audioTrack, to: audioFile, id: id, range: 0...1.0)

        updateState(id, .merging, progress: 1.0)
        let folder = packageDirectory(titled: title)
        let output = folder.appendingPathComponent("audio.m4a")
        try await MP4Remuxer.mergeAudio(audio: audioFile, to: output, title: title)
        await finalize(id: id, folder: folder, mediaFile: "audio.m4a",
                       source: source, title: title, qualityTitle: qualityTitle,
                       fetchDanmaku: false)
    }

    private func downloadMuxed(id: UUID, urlString: String, title: String,
                               qualityTitle: String, source: DownloadSource) async throws {
        updateState(id, .downloading, progress: 0)
        let folder = packageDirectory(titled: title)
        let output = folder.appendingPathComponent("video.mp4")
        let downloader = FileDownloader(destination: output) { [weak self] progress in
            Task { @MainActor in
                self?.updateProgress(id, value: progress)
            }
        }
        downloads[id] = downloader
        try await downloader.download(from: urlString)
        await finalize(id: id, folder: folder, mediaFile: "video.mp4",
                       source: source, title: title, qualityTitle: qualityTitle)
    }

    /// 下载完成后保存弹幕与元数据，并标记任务完成。
    private func finalize(id: UUID, folder: URL, mediaFile: String,
                          source: DownloadSource, title: String, qualityTitle: String,
                          fetchDanmaku: Bool = true) async {
        let mediaURL = folder.appendingPathComponent(mediaFile)
        let createdAt = tasks.first(where: { $0.id == id })?.createdAt ?? Date()

        // 弹幕下载失败不影响视频本身，记录 0 条即可；仅音频下载不需要弹幕。
        let records: [RecordedDanmaku]
        if fetchDanmaku {
            let danmaku = (try? await BiliClient.shared.fetchDanmaku(cid: source.cid)) ?? []
            records = danmaku.map { item in
                RecordedDanmaku(t: item.time,
                                nickname: "",
                                text: item.text,
                                color: item.color,
                                mode: item.mode,
                                fontSize: item.fontSize)
            }
        } else {
            records = []
        }
        if let data = try? JSONEncoder().encode(records) {
            try? data.write(to: folder.appendingPathComponent("danmaku.json"))
        }

        var duration: Double = 0
        if let length = try? await AVURLAsset(url: mediaURL).load(.duration),
           length.seconds.isFinite, length.seconds > 0 {
            duration = length.seconds
        }

        let meta = DownloadMeta(id: id,
                                title: title,
                                qualityTitle: qualityTitle,
                                createdAt: createdAt,
                                duration: duration,
                                danmakuCount: records.count,
                                mediaFile: mediaFile,
                                danmakuFile: "danmaku.json",
                                bvid: source.bvid,
                                cid: source.cid,
                                episodeID: source.episodeID)
        if let data = try? JSONEncoder().encode(meta) {
            try? data.write(to: folder.appendingPathComponent("meta.json"))
        }
        finish(id, fileURL: mediaURL, danmakuCount: records.count)
    }

    private func downloadTrack(_ track: DashTrack, to destination: URL, id: UUID,
                               range: ClosedRange<Double>) async throws {
        var candidates: [String] = []
        if let url = track.url, !url.isEmpty { candidates.append(url) }
        candidates.append(contentsOf: track.backups)

        var lastError: Error?
        for candidate in candidates {
            guard !cancelled.contains(id), !Task.isCancelled else { throw CancellationError() }
            let downloader = FileDownloader(destination: destination) { [weak self] progress in
                let value = range.lowerBound + (range.upperBound - range.lowerBound) * progress
                Task { @MainActor in
                    self?.updateProgress(id, value: value)
                }
            }
            downloads[id] = downloader
            do {
                try await downloader.download(from: candidate)
                return
            } catch {
                if cancelled.contains(id) || Task.isCancelled { throw CancellationError() }
                lastError = error
            }
        }
        throw lastError ?? BiliError.network("下载失败")
    }

    // MARK: - 轨道选择

    /// 取当前清晰度下兼容性最好的 AVC 轨（同等清晰度优先 H.264）。
    private func pickVideoTrack(_ dash: DashData, quality: Int) -> DashTrack? {
        let videos = dash.video ?? []
        guard !videos.isEmpty else { return nil }

        let targetID = videos.map { $0.id ?? 0 }.filter { $0 > 0 && $0 <= quality }.max()
            ?? videos.map { $0.id ?? 0 }.max() ?? 0
        let sameQuality = videos.filter { ($0.id ?? 0) == targetID }
        return sameQuality.first(where: { $0.codecid == 7 })
            ?? sameQuality.max(by: { ($0.bandwidth ?? 0) < ($1.bandwidth ?? 0) })
            ?? videos.first
    }

    /// 只选 AAC 音轨（FLAC/杜比无法写入 MP4），优先码率最高的一档。
    private func pickAudioTrack(_ dash: DashData) -> DashTrack? {
        let audios = dash.audio ?? []
        let aac = audios.filter { track in
            let id = track.id ?? 0
            return id == 30216 || id == 30232 || id == 30280
        }
        let pool = aac.isEmpty ? audios.filter({ ($0.id ?? 0) != 30250 && ($0.id ?? 0) != 30251 }) : aac
        return pool.max { ($0.bandwidth ?? 0) < ($1.bandwidth ?? 0) }
    }

    // MARK: - 状态与文件

    private func updateState(_ id: UUID, _ state: DownloadTaskItem.State, progress: Double) {
        guard var item = tasks.first(where: { $0.id == id }) else { return }
        item.state = state
        item.progress = progress
        update(item)
    }

    private func updateProgress(_ id: UUID, value: Double) {
        guard var item = tasks.first(where: { $0.id == id }), item.state == .downloading else { return }
        item.progress = min(1, max(item.progress, value))
        update(item)
    }

    private func finish(_ id: UUID, fileURL: URL, danmakuCount: Int = 0) {
        guard var item = tasks.first(where: { $0.id == id }) else { return }
        item.state = .finished
        item.progress = 1
        item.fileURL = fileURL
        item.danmakuCount = danmakuCount
        update(item)
    }

    private func update(_ item: DownloadTaskItem) {
        guard let index = tasks.firstIndex(where: { $0.id == item.id }) else { return }
        tasks[index] = item
    }

    private var downloadDirectory: URL {
        let base = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        let dir = base.appendingPathComponent("哔哩哔哩", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static let stampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter
    }()

    /// 每个视频单独一个下载文件夹，内部保存 media、danmaku.json 与 meta.json。
    private func packageDirectory(titled title: String) -> URL {
        var name = title
            .components(separatedBy: CharacterSet(charactersIn: "/\\:?*\"<>|\n\r\t"))
            .joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { name = "视频" }
        if name.count > 60 { name = String(name.prefix(60)) }
        let stamp = Self.stampFormatter.string(from: Date())

        var url = downloadDirectory.appendingPathComponent("\(name)_\(stamp)", isDirectory: true)
        var index = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = downloadDirectory.appendingPathComponent("\(name)_\(stamp)_\(index)", isDirectory: true)
            index += 1
        }
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

// MARK: - 单文件下载

/// 带进度的下载器：URLSession 下载临时文件后移动到目标地址。
final class FileDownloader: NSObject {
    private let destination: URL
    private let onProgress: (Double) -> Void

    private var continuation: CheckedContinuation<Void, Error>?
    private var session: URLSession?
    private var task: URLSessionTask?
    private var completed = false
    private let lock = NSLock()

    init(destination: URL, onProgress: @escaping (Double) -> Void) {
        self.destination = destination
        self.onProgress = onProgress
        super.init()
    }

    func download(from urlString: String) async throws {
        guard let url = URL(string: urlString) else { throw BiliError.invalidURL }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            lock.lock()
            self.continuation = continuation
            lock.unlock()

            var request = URLRequest(url: url)
            request.timeoutInterval = 30
            request.setValue(BiliClient.userAgent, forHTTPHeaderField: "User-Agent")
            request.setValue("https://www.bilibili.com", forHTTPHeaderField: "Referer")
            request.setValue("https://www.bilibili.com", forHTTPHeaderField: "Origin")

            let config = URLSessionConfiguration.default
            config.httpCookieStorage = HTTPCookieStorage.shared
            config.httpShouldSetCookies = true
            config.timeoutIntervalForRequest = 30
            config.timeoutIntervalForResource = 3_600
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
            self.session = session

            let task = session.downloadTask(with: request)
            self.task = task
            task.resume()
        }
    }

    func cancel() {
        task?.cancel()
    }

    private func complete(_ result: Result<Void, Error>) {
        lock.lock()
        guard !completed, let continuation else {
            lock.unlock()
            return
        }
        completed = true
        self.continuation = nil
        lock.unlock()

        session?.finishTasksAndInvalidate()
        switch result {
        case .success: continuation.resume()
        case .failure(let error): continuation.resume(throwing: error)
        }
    }
}

extension FileDownloader: URLSessionDownloadDelegate {
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        onProgress(min(1, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse,
           !(200..<300).contains(http.statusCode) {
            complete(.failure(BiliError.http(http.statusCode)))
            return
        }
        do {
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.moveItem(at: location, to: destination)
            complete(.success(()))
        } catch {
            complete(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        complete(.failure(error))
    }
}

// MARK: - MP4 合成

/// 直接把 DASH 的 H.264/HEVC + AAC 编码样本重新封装成 MP4，不重新编码。
enum MP4Remuxer {
    private struct TrackInfo {
        let asset: AVURLAsset
        let track: AVAssetTrack
        let hint: CMFormatDescription?
    }

    static func merge(video videoURL: URL, audio audioURL: URL?, to outputURL: URL) async throws {
        let videoAsset = AVURLAsset(url: videoURL)
        guard let videoTrack = try await videoAsset.loadTracks(withMediaType: .video).first else {
            throw BiliError.decoding("视频轨读取失败")
        }
        let videoHint = try? await videoTrack.load(.formatDescriptions).first
        let video = TrackInfo(asset: videoAsset, track: videoTrack, hint: videoHint)

        var audio: TrackInfo?
        if let audioURL {
            let asset = AVURLAsset(url: audioURL)
            if let track = try? await asset.loadTracks(withMediaType: .audio).first {
                audio = TrackInfo(asset: asset, track: track,
                                  hint: try? await track.load(.formatDescriptions).first)
            }
        }
        try await run(video: video, audio: audio, to: outputURL, fileType: .mp4)
    }

    /// 仅音频封装为 M4A，并写入视频标题作为音频文件元数据。
    static func mergeAudio(audio audioURL: URL, to outputURL: URL, title: String) async throws {
        let asset = AVURLAsset(url: audioURL)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw BiliError.decoding("音频轨读取失败")
        }
        let info = TrackInfo(asset: asset, track: track,
                             hint: try? await track.load(.formatDescriptions).first)
        try await run(video: nil, audio: info, to: outputURL, fileType: .m4a, title: title)
    }

    private static func run(video: TrackInfo?, audio: TrackInfo?,
                            to outputURL: URL, fileType: AVFileType,
                            title: String? = nil) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try remux(video: video, audio: audio, to: outputURL,
                              fileType: fileType, title: title)
                    continuation.resume()
                } catch {
                    try? FileManager.default.removeItem(at: outputURL)
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func remux(video: TrackInfo?, audio: TrackInfo?,
                              to outputURL: URL, fileType: AVFileType,
                              title: String?) throws {
        guard video != nil || audio != nil else {
            throw BiliError.decoding("缺少可合成的音视频轨")
        }
        let writer = try AVAssetWriter(outputURL: outputURL, fileType: fileType)
        if let title, !title.isEmpty {
            let item = AVMutableMetadataItem()
            item.identifier = .iTunesMetadataSongName
            item.extendedLanguageTag = "und"
            item.value = title as NSString
            writer.metadata = [item]
        }

        struct Prepared {
            let reader: AVAssetReader
            let output: AVAssetReaderTrackOutput
            let input: AVAssetWriterInput
            let label: String
        }
        var prepared: [Prepared] = []

        if let video {
            let reader = try AVAssetReader(asset: video.asset)
            let output = AVAssetReaderTrackOutput(track: video.track, outputSettings: nil)
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else {
                throw BiliError.decoding("无法读取视频轨")
            }
            reader.add(output)
            // MP4 直接封装必须提供格式提示，否则 AVAssetWriterInput 会抛异常。
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: nil,
                                           sourceFormatHint: video.hint)
            input.expectsMediaDataInRealTime = false
            guard writer.canAdd(input) else {
                throw BiliError.decoding("无法写入视频轨")
            }
            writer.add(input)
            prepared.append(Prepared(reader: reader, output: output, input: input, label: "视频"))
        }

        if let audio {
            let reader = try AVAssetReader(asset: audio.asset)
            let output = AVAssetReaderTrackOutput(track: audio.track, outputSettings: nil)
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else {
                throw BiliError.decoding("无法读取音频轨")
            }
            reader.add(output)
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil,
                                           sourceFormatHint: audio.hint)
            input.expectsMediaDataInRealTime = false
            guard writer.canAdd(input) else {
                throw BiliError.decoding("无法写入音频轨")
            }
            writer.add(input)
            prepared.append(Prepared(reader: reader, output: output, input: input, label: "音频"))
        }

        guard writer.startWriting() else {
            throw writer.error ?? BiliError.decoding("无法创建输出文件")
        }
        writer.startSession(atSourceTime: .zero)

        var pumps: [TrackPump] = []
        for item in prepared {
            guard item.reader.startReading() else {
                let error = item.reader.error ?? BiliError.decoding("读取\(item.label)数据失败")
                pumps.forEach { $0.cancel() }
                item.reader.cancelReading()
                writer.cancelWriting()
                throw error
            }
            pumps.append(TrackPump(reader: item.reader,
                                   output: item.output,
                                   input: item.input,
                                   label: item.label))
        }

        // 事件驱动的 requestMediaDataWhenReady 写法：不再轮询 isReadyForMoreMediaData，
        // 避免长视频/大文件时写入端缓冲未就绪导致一直卡在合并阶段。
        let state = CompletionState(pending: pumps.count)
        let done = DispatchSemaphore(value: 0)
        for pump in pumps {
            pump.start { error in
                if state.complete(error: error) {
                    done.signal()
                }
            }
        }
        done.wait()

        if let error = state.error {
            pumps.forEach { $0.cancel() }
            writer.cancelWriting()
            throw error
        }

        let semaphore = DispatchSemaphore(value: 0)
        writer.finishWriting { semaphore.signal() }
        semaphore.wait()

        guard writer.status == .completed else {
            throw writer.error ?? BiliError.decoding("视频合成失败")
        }
    }

    /// 单轨读写任务：由 AVAssetWriterInput 在数据就绪时回调驱动，读完后标记输入完成。
    private final class TrackPump: @unchecked Sendable {
        private let reader: AVAssetReader
        private let output: AVAssetReaderTrackOutput
        private let input: AVAssetWriterInput
        private let label: String
        private let queue: DispatchQueue
        private let lock = NSLock()
        private var finished = false

        init(reader: AVAssetReader, output: AVAssetReaderTrackOutput,
             input: AVAssetWriterInput, label: String) {
            self.reader = reader
            self.output = output
            self.input = input
            self.label = label
            self.queue = DispatchQueue(label: "bili.remux.\(label)", qos: .userInitiated)
        }

        func start(completion: @escaping (Error?) -> Void) {
            input.requestMediaDataWhenReady(on: queue) { [weak self] in
                guard let self else { return }
                while self.input.isReadyForMoreMediaData {
                    if self.isFinished { return }
                    guard let sample = self.output.copyNextSampleBuffer() else {
                        self.finish(error: nil, completion: completion)
                        return
                    }
                    if !self.input.append(sample) {
                        let error = self.reader.error ?? BiliError.decoding("写入\(self.label)数据失败")
                        self.finish(error: error, completion: completion)
                        return
                    }
                }
            }
        }

        private func finish(error: Error?, completion: @escaping (Error?) -> Void) {
            lock.lock()
            guard !finished else {
                lock.unlock()
                return
            }
            finished = true
            lock.unlock()
            input.markAsFinished()
            completion(error)
        }

        private var isFinished: Bool {
            lock.lock()
            defer { lock.unlock() }
            return finished
        }

        func cancel() {
            queue.sync {
                lock.lock()
                let already = finished
                if !already { finished = true }
                lock.unlock()
                guard !already else { return }
                reader.cancelReading()
                input.markAsFinished()
            }
        }
    }

    /// 多轨任务的完成状态：任意一轨失败或全部成功时唤醒等待线程。
    private final class CompletionState: @unchecked Sendable {
        private let lock = NSLock()
        private var pending: Int
        private var failure: Error?

        init(pending: Int) {
            self.pending = pending
        }

        /// 返回 true 表示任务已结束（全部完成或出现失败）。
        func complete(error: Error?) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if failure != nil { return false }
            if let error {
                failure = error
                return true
            }
            pending -= 1
            return pending == 0
        }

        var error: Error? {
            lock.lock()
            defer { lock.unlock() }
            return failure
        }
    }
}
