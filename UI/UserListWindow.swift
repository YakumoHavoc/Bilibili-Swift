import SwiftUI
import AppKit

/// 关注 / 粉丝列表的独立窗口。
///
/// 放在独立窗口里而不是弹窗：点击列表中的 UP 主时只让主窗口跳转，
/// 列表窗口保持打开，可以接着看其他人，也不会挡住主窗口的操作。
@MainActor
final class UserListWindowController: NSObject, NSWindowDelegate {
    static let shared = UserListWindowController()

    private weak var window: NSWindow?
    private var currentMid: Int?

    func open(mid: Int, upName: String, kind: SpaceUserListKind, app: AppState) {
        // 同一个人的列表只保留一个窗口，重复点击时直接复用（页签保留在窗口里切换）。
        if let window, currentMid == mid {
            window.makeKeyAndOrderFront(nil)
            return
        }
        window?.close()

        let root = UserListWindowContent(mid: mid,
                                         upName: upName,
                                         initialKind: kind,
                                         onClose: { [weak self] in self?.window?.close() })
            .environmentObject(app)
        let hosting = NSHostingView(rootView: root)

        let newWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 620),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        newWindow.title = upName.isEmpty ? "粉丝 / 关注" : "\(upName) 的粉丝与关注"
        newWindow.minSize = NSSize(width: 760, height: 480)
        newWindow.isReleasedWhenClosed = false
        newWindow.contentView = hosting
        newWindow.delegate = self
        newWindow.center()

        window = newWindow
        currentMid = mid
        newWindow.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === window else { return }
        window = nil
        currentMid = nil
        // 关闭后释放 SwiftUI 内容树，避免列表与头像常驻内存。
        closing.contentView = nil
    }
}

/// 窗口内容：粉丝 / 关注在同一窗口内切换。
private struct UserListWindowContent: View {
    let mid: Int
    let upName: String
    let initialKind: SpaceUserListKind
    let onClose: () -> Void

    @State private var kind: SpaceUserListKind

    init(mid: Int, upName: String, initialKind: SpaceUserListKind,
         onClose: @escaping () -> Void) {
        self.mid = mid
        self.upName = upName
        self.initialKind = initialKind
        self.onClose = onClose
        _kind = State(initialValue: initialKind)
    }

    var body: some View {
        SpaceUserListSheet(mid: mid,
                           upName: upName,
                           kind: $kind,
                           onClose: onClose)
            .frame(minWidth: 760, minHeight: 480)
    }
}
