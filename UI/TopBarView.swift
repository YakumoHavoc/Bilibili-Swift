import SwiftUI
import AppKit

struct TopBarView: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var searchPanel: SearchPanelModel
    @State private var query = ""
    /// 联想词请求与面板收起都做了延迟，避免连续输入或点击面板时状态抖动。
    @State private var suggestTask: Task<Void, Never>?
    @State private var hidePanelTask: Task<Void, Never>?
    /// 搜索框外部点击监视器，随顶栏生命周期持有。
    @State private var clickMonitor: SearchClickMonitor?

    private var showsBack: Bool {
        switch app.page {
        case .search, .space: return true
        default: return false
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            if showsBack {
                PlainIconButton(systemName: "chevron.left", action: { app.goBack() }, help: "返回")
            }

            HStack(spacing: 6) {
                Text("bili")
                    .font(.ui(11, weight: .heavy))
                    .foregroundStyle(.white)
                    .frame(width: 26, height: 22)
                    .background(
                        LinearGradient(colors: [Palette.pink, Color(hex: 0xF25C8A)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                Text("哔哩哔哩")
                    .font(.ui(13, weight: .semibold))
                    .foregroundStyle(Palette.text1)
            }
            .padding(.leading, 6)
            .frame(height: Metrics.topBarHeight)
            .background(WindowDragArea())

            searchField

            Spacer(minLength: 8)
                .background(WindowDragArea())

            PlainIconButton(systemName: "sidebar.left",
                            action: { app.sidebarPinned.toggle() },
                            help: app.sidebarPinned ? "切换为自动隐藏侧边栏" : "切换为常驻显示侧边栏")
            PlainIconButton(systemName: themeIcon, action: cycleTheme, help: "切换主题")
            PlainIconButton(systemName: "envelope", action: { app.navigate(.messages) }, help: "消息")

            if let user = app.user {
                // 与左下角一致的小圆形头像：Menu 的 label 会按图片原始尺寸渲染，
                // 无法保持圆形，因此改用 Button + 右键菜单。
                Button {
                    app.navigate(.space(user.mid))
                } label: {
                    AvatarView(url: ImageURL.thumb(user.face, width: 80, height: 80), size: 28)
                }
                .buttonStyle(.plain)
                .help(user.name)
                .contextMenu {
                    Button("个人空间") { app.navigate(.space(user.mid)) }
                    Button("我的收藏") { app.navigate(.favorites) }
                    Button("历史记录") { app.navigate(.mine(.history)) }
                    Divider()
                    Button("退出登录") { app.logout() }
                }
            } else {
                Button {
                    app.showLogin = true
                } label: {
                    Text("登录")
                        .font(.ui(12, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 6)
                        .background(Palette.pink)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .frame(height: Metrics.topBarHeight)
        .background(Palette.bg)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Palette.line).frame(height: 1)
        }
        .onAppear {
            syncQuery()
            clearInitialFocus()
            setupClickMonitor()
        }
        .onDisappear {
            clickMonitor?.stop()
            clickMonitor = nil
        }
        .onChange(of: app.page) { _, _ in
            syncQuery()
            searchPanel.visible = false
        }
        .onChange(of: app.refreshToken) { _, _ in
            if case .search(let keyword) = app.page {
                app.navigate(.search(keyword), pushBack: false)
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 7) {
            Button(action: submitSearch) {
                Image(systemName: "magnifyingglass")
                    .font(.ui(12))
                    .foregroundStyle(Palette.text3)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("搜索")
            SearchTextField(text: $query,
                            placeholder: "搜索视频、UP主",
                            monitor: clickMonitor,
                            onClick: { openSearchPanel() },
                            onSubmit: { submitSearch() })
                .frame(height: 18)
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.ui(11))
                        .foregroundStyle(Palette.text3)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .frame(width: 320, height: 30)
        .background(Palette.bgRegular)
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear {
                        // 以主界面根视图坐标（窗口内容左上角）为准，面板据此定位到搜索框正下方。
                        searchPanel.anchor = geo.frame(in: .named("root"))
                    }
                    .onChange(of: geo.frame(in: .named("root"))) { _, rect in
                        searchPanel.anchor = rect
                    }
            }
        )
        .clipShape(Capsule())
        .contentShape(Capsule())
        // 点击胶囊留白区域时也弹出面板。
        .onTapGesture { openSearchPanel() }
        .overlay {
            Capsule().stroke(searchPanel.visible ? Palette.pink.opacity(0.6) : Color.clear, lineWidth: 1)
        }
        .onChange(of: query) { _, _ in
            scheduleSuggest()
        }
    }

    private func openSearchPanel() {
        hidePanelTask?.cancel()
        searchPanel.visible = true
        searchPanel.query = query
        searchPanel.history = SearchHistoryStore.items
        if searchPanel.hotWords.isEmpty {
            Task { searchPanel.hotWords = (try? await BiliAPI.hotSearchWords()) ?? [] }
        }
        if !query.isEmpty { scheduleSuggest() }
    }

    /// 输入框失焦后稍等再收起面板，避免点击面板里的候选项时面板先消失。
    private func scheduleHideSearchPanel() {
        hidePanelTask?.cancel()
        hidePanelTask = Task {
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled else { return }
            searchPanel.visible = false
            searchPanel.suggestions = []
        }
    }

    /// 输入联想做 250ms 防抖，连续输入时只请求最后一次。
    private func scheduleSuggest() {
        suggestTask?.cancel()
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        searchPanel.query = query
        guard !term.isEmpty else {
            searchPanel.suggestions = []
            return
        }
        suggestTask = Task {
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            let result = (try? await BiliAPI.searchSuggestions(term: term)) ?? []
            guard !Task.isCancelled,
                  query.trimmingCharacters(in: .whitespacesAndNewlines) == term else { return }
            searchPanel.suggestions = result
            searchPanel.visible = true
        }
    }

    private func submitSearch() {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        SearchHistoryStore.add(trimmed)
        searchPanel.history = SearchHistoryStore.items
        searchPanel.visible = false
        searchPanel.suggestions = []
        NSApp.keyWindow?.makeFirstResponder(nil)
        app.search(trimmed)
    }

    private var themeIcon: String {
        switch app.themeMode {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max.fill"
        case .dark: return "moon.fill"
        }
    }

    private func cycleTheme() {
        switch app.themeMode {
        case .system: app.themeMode = .light
        case .light: app.themeMode = .dark
        case .dark: app.themeMode = .system
        }
    }

    private func syncQuery() {
        if case .search(let keyword) = app.page {
            query = keyword
        } else if case .space = app.page {
            // 保留上一次搜索词
        } else {
            query = ""
        }
    }

    /// macOS 打开窗口时会自动聚焦第一个输入框，导致启动后搜索框光标闪烁。
    /// 延迟一小段时间后主动清除焦点，避免与系统的自动聚焦抢时序。
    private func clearInitialFocus() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            guard let window = NSApp.keyWindow ?? NSApp.windows.first(where: { $0.isVisible }) else { return }
            window.makeFirstResponder(nil)
        }
    }

    /// 监听主窗口的鼠标点击：点在搜索框与面板之外时取消焦点并收起面板。
    /// 监视器实例随顶栏持有，避免全局单例的可变闭包状态被任意改写。
    private func setupClickMonitor() {
        let monitor = clickMonitor ?? SearchClickMonitor()
        clickMonitor = monitor
        let model = searchPanel
        monitor.insideRect = { [weak model] in
            guard let model else { return .zero }
            let anchor = model.anchor
            guard anchor.width > 0 else { return .zero }
            // 搜索框本身 + 面板区域（面板紧贴搜索框下方，宽 320、最高 400）。
            // 面板不可见时不占位，否则搜索框下方一大片区域点击会没收起面板。
            let field = anchor.insetBy(dx: -4, dy: -4)
            guard model.visible else { return field }
            let panel = CGRect(x: anchor.minX, y: anchor.maxY,
                               width: 320, height: 406)
            return field.union(panel)
        }
        monitor.onOutsideClick = { [weak model, weak monitor] in
            guard let model else { return }
            monitor?.window?.makeFirstResponder(nil)
            model.visible = false
            model.suggestions = []
        }
        monitor.start()
    }
}

/// 搜索下拉面板的状态。
///
/// 面板需要浮在页面内容之上，若挂在顶栏内部会被内容区遮挡（顶栏高度只有一行），
/// 因此把数据放在这里，由主窗口在最上层渲染。
@MainActor
final class SearchPanelModel: ObservableObject {
    @Published var query = ""
    @Published var suggestions: [String] = []
    @Published var hotWords: [String] = []
    @Published var history: [String] = []
    @Published var visible = false
    /// 搜索框在窗口坐标系中的位置，面板据此定位。
    @Published var anchor: CGRect = .zero
}

/// 搜索框下拉面板：空关键词时显示搜索历史与热搜，输入后显示联想词。
struct SearchPanelView: View {
    @ObservedObject var model: SearchPanelModel
    @EnvironmentObject private var app: AppState

    private var isEmptyQuery: Bool {
        model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if isEmptyQuery {
                    historySection
                    hotSection
                } else {
                    ForEach(Array(model.suggestions.enumerated()), id: \.offset) { _, word in
                        Button {
                            select(word)
                        } label: {
                            highlightedText(word)
                                .font(.ui(12))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.vertical, 6)
        }
        .frame(width: 320, alignment: .leading)
        .frame(maxHeight: 400, alignment: .top)
        .background(Palette.bgThin)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10).stroke(Palette.line, lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
    }

    @ViewBuilder
    private var historySection: some View {
        if !model.history.isEmpty {
            HStack(spacing: 6) {
                Text("搜索历史")
                    .font(.ui(11, weight: .semibold))
                    .foregroundStyle(Palette.text3)
                Spacer()
                Button {
                    SearchHistoryStore.clear()
                    model.history = []
                } label: {
                    Image(systemName: "trash")
                        .font(.ui(10))
                        .foregroundStyle(Palette.text3)
                }
                .buttonStyle(.plain)
                .help("清空搜索历史")
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 6)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(model.history, id: \.self) { word in
                        Button {
                            select(word)
                        } label: {
                            Text(word)
                                .font(.ui(11))
                                .foregroundStyle(Palette.text2)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Palette.bgRegular)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
            }
        }
    }

    @ViewBuilder
    private var hotSection: some View {
        if !model.hotWords.isEmpty {
            Text("bilibili 热搜")
                .font(.ui(11, weight: .semibold))
                .foregroundStyle(Palette.text3)
                .padding(.horizontal, 12)
                .padding(.top, 12)
                .padding(.bottom, 4)
            ForEach(Array(model.hotWords.enumerated()), id: \.offset) { index, word in
                Button {
                    select(word)
                } label: {
                    HStack(spacing: 8) {
                        Text("\(index + 1)")
                            .font(.ui(11, weight: .semibold))
                            .foregroundStyle(index < 3 ? Palette.pink : Palette.text3)
                            .frame(width: 16, alignment: .leading)
                        Text(word)
                            .font(.ui(12))
                            .foregroundStyle(Palette.text1)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// 联想词高亮已输入的部分，与输入框里的关键词对齐。
    private func highlightedText(_ word: String) -> Text {
        let term = model.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty,
              word.lowercased().hasPrefix(term.lowercased()) else {
            return Text(word).foregroundColor(Palette.text1)
        }
        let prefix = String(word.prefix(term.count))
        let rest = String(word.dropFirst(term.count))
        return Text(prefix).foregroundColor(Palette.pink)
            + Text(rest).foregroundColor(Palette.text1)
    }

    private func select(_ keyword: String) {
        SearchHistoryStore.add(keyword)
        model.history = SearchHistoryStore.items
        model.visible = false
        model.suggestions = []
        app.search(keyword)
    }
}

/// 点击搜索框以外区域时取消聚焦并收起面板。
///
/// macOS 上点击非输入控件不会让文本字段自动失焦，光标会一直闪烁，
/// 面板也会一直挂着，因此用本地事件监视器统一处理。
/// 实例由 TopBarView 持有，随顶栏生命周期创建与释放，不再使用全局单例。
@MainActor
final class SearchClickMonitor {
    weak var window: NSWindow?
    /// 搜索框与面板所在的区域（主界面根坐标），区域内点击不处理。
    var insideRect: () -> CGRect = { .zero }
    var onOutsideClick: (() -> Void)?

    private var monitor: Any?

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let self, let window = self.window,
                  event.window === window,
                  let content = window.contentView else { return event }
            // NSWindow 坐标原点在左下角，SwiftUI 根坐标原点在左上角，需翻转 y。
            let point = CGPoint(x: event.locationInWindow.x,
                                y: content.bounds.height - event.locationInWindow.y)
            if !self.insideRect().contains(point) {
                self.onOutsideClick?()
            }
            return event
        }
    }

    func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
    }
}

/// 搜索输入框：SwiftUI 的 TextField 会把点击事件吃掉，已聚焦时再次点击收不到，
/// 导致面板无法每次点击都弹出。这里用 AppKit 文本字段，在 mouseDown 里通知外层。
struct SearchTextField: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String
    /// 点击监视器：输入框挂载到窗口时登记窗口引用。
    var monitor: SearchClickMonitor?
    var onClick: () -> Void
    var onSubmit: () -> Void

    func makeNSView(context: Context) -> ClickableTextField {
        let field = ClickableTextField()
        field.monitor = monitor
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 12)
        field.textColor = NSColor(Palette.text1)
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [
                .foregroundColor: NSColor(Palette.text3),
                .font: NSFont.systemFont(ofSize: 12)
            ])
        field.lineBreakMode = .byTruncatingTail
        field.cell?.usesSingleLineMode = true
        field.delegate = context.coordinator
        field.onClick = onClick
        field.stringValue = text
        return field
    }

    func updateNSView(_ nsView: ClickableTextField, context: Context) {
        context.coordinator.parent = self
        nsView.onClick = onClick
        nsView.monitor = monitor
        // 监视器实例在 onAppear 才创建，这里补登窗口引用，避免时序空隙。
        if let window = nsView.window {
            monitor?.window = window
        }
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
        nsView.textColor = NSColor(Palette.text1)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: SearchTextField

        init(_ parent: SearchTextField) {
            self.parent = parent
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            if selector == #selector(NSResponder.insertNewline(_:)) {
                parent.onSubmit()
                return true
            }
            return false
        }
    }
}

/// 每次鼠标按下都回调，用于重复弹出搜索面板。
final class ClickableTextField: NSTextField {
    var onClick: (() -> Void)?
    weak var monitor: SearchClickMonitor?

    override func mouseDown(with event: NSEvent) {
        onClick?()
        super.mouseDown(with: event)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // 记录主窗口，供点击监视器判断点击是否发生在搜索框内。
        // 视图被移出窗口时会回调 nil，此时保留上一次的窗口，避免监视器失效。
        if let window {
            monitor?.window = window
        }
    }
}

/// 本地搜索历史，最近搜索排在最前，最多保留 10 条。
enum SearchHistoryStore {    private static let key = "search.history"
    private static let limit = 10

    static var items: [String] {
        UserDefaults.standard.stringArray(forKey: key) ?? []
    }

    static func add(_ keyword: String) {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var list = items.filter { $0 != trimmed }
        list.insert(trimmed, at: 0)
        UserDefaults.standard.set(Array(list.prefix(limit)), forKey: key)
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: key)
    }
}
