import Foundation

/// 本地缓存直播醒目留言（SC）。
///
/// 服务端只返回仍在展示期内的留言，过期后无法再拉取，
/// 因此把客户端见过的 SC 按房间缓存在本地，下次进入同一房间仍能查看。
@MainActor
final class SuperChatStore {
    static let shared = SuperChatStore()

    private static let key = "live.superChatCache.v1"
    /// 每个房间最多保留的条数，与界面展示上限保持一致。
    private static let limit = 200

    private var rooms: [String: [LiveSuperChat]] = [:]
    private var saveTask: Task<Void, Never>?

    private init() {
        load()
    }

    func messages(roomID: Int) -> [LiveSuperChat] {
        rooms[String(roomID)] ?? []
    }

    /// 合并新收到的留言：按 id 去重、按时间排序并截断到上限。
    func merge(roomID: Int, _ messages: [LiveSuperChat]) {
        guard !messages.isEmpty else { return }
        let key = String(roomID)
        var list = rooms[key] ?? []
        var known = Set(list.map(\.id))
        for message in messages where known.insert(message.id).inserted {
            list.append(message)
        }
        list.sort { $0.ts < $1.ts }
        if list.count > Self.limit {
            list.removeFirst(list.count - Self.limit)
        }
        rooms[key] = list
        scheduleSave()
    }

    func remove(roomID: Int, ids: Set<Int>) {
        guard !ids.isEmpty, var list = rooms[String(roomID)] else { return }
        let key = String(roomID)
        list.removeAll { ids.contains($0.id) }
        if list.isEmpty {
            rooms.removeValue(forKey: key)
        } else {
            rooms[key] = list
        }
        scheduleSave()
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled, let self else { return }
            self.saveNow()
        }
    }

    private func saveNow() {
        guard let data = try? JSONEncoder().encode(rooms) else { return }
        UserDefaults.standard.set(data, forKey: Self.key)
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: Self.key),
              let decoded = try? JSONDecoder().decode([String: [LiveSuperChat]].self, from: data) else {
            return
        }
        rooms = decoded
    }
}
