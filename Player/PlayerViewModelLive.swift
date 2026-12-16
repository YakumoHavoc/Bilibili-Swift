import Foundation
import AVFoundation
import AppKit
import CoreImage

extension PlayerViewModel {

    // MARK: - 直播弹幕

    func connectLiveDanmaku(roomID: Int) {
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

    func appendLiveDanmaku(_ incoming: DanmakuItem, nickname: String) {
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
    func appendSuperChat(_ message: LiveSuperChat) {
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
    func loadSuperChatHistory(roomID: Int) async {
        mergeSuperChats(SuperChatStore.shared.messages(roomID: roomID))
        guard let history = try? await BiliAPI.liveSuperChatHistory(roomID: roomID),
              !history.isEmpty else { return }
        mergeSuperChats(history)
        SuperChatStore.shared.merge(roomID: roomID, history)
    }

    func mergeSuperChats(_ messages: [LiveSuperChat]) {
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
    func loadLiveHistory(roomID: Int) async {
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

    static func assignLanes(_ items: [DanmakuItem]) -> [DanmakuLaneItem] {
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

    func loadComments() async {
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
    func resolveUpLocation(comments: [Reply], pinned: Reply?) async {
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
}
