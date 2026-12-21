import SwiftUI
import AppKit
import UniformTypeIdentifiers

extension PlayerView {

    // MARK: - 直播弹幕列表

    func liveChatPanel(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("弹幕")
                    .font(.ui(13, weight: .semibold))
                    .foregroundStyle(Palette.text1)
                Text("\(viewModel.liveMessages.count)")
                    .font(.ui(11))
                    .foregroundStyle(Palette.text3)
                Spacer()
                HStack(spacing: 5) {
                    Circle()
                        .fill(danmakuStatusColor)
                        .frame(width: 6, height: 6)
                    Text(danmakuStatusLabel)
                        .font(.ui(11))
                        .foregroundStyle(Palette.text3)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)

            Rectangle()
                .fill(Palette.line)
                .frame(height: 1)

            // 醒目留言区域常驻显示，即使本场还没有也能看到入口。
            superChatSection(width: width)
            Rectangle()
                .fill(Palette.line)
                .frame(height: 1)

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 7) {
                        if viewModel.liveMessages.isEmpty {
                            Text(danmakuStatusHint)
                                .font(.ui(12))
                                .foregroundStyle(Palette.text3)
                                .padding(.top, 8)
                        } else {
                            ForEach(viewModel.liveMessages) { message in
                                liveMessageText(message)
                                    .font(.ui(12))
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .id(message.id)
                            }
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                }
                // 直播弹幕文字支持选中复制（拖动选择后 ⌘C）。
                .textSelection(.enabled)
                .onChange(of: viewModel.liveMessages.last?.id) { _, id in
                    guard let id else { return }
                    withAnimation(.easeOut(duration: 0.15)) {
                        proxy.scrollTo(id, anchor: .bottom)
                    }
                }
            }

            if !viewModel.isRecordingPlayback, BiliClient.shared.isLoggedIn {
                Rectangle()
                    .fill(Palette.line)
                    .frame(height: 1)
                danmakuComposer
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Palette.bg)
    }

    /// 醒目留言区域：默认只显示发送者头像，点击头像展开该条留言，节省空间。
    func superChatSection(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "bolt.fill")
                    .font(.ui(10, weight: .semibold))
                    .foregroundStyle(Palette.pink)
                Text("醒目留言")
                    .font(.ui(12, weight: .semibold))
                    .foregroundStyle(Palette.text1)
                Text("\(viewModel.liveSuperChats.count)")
                    .font(.ui(11))
                    .foregroundStyle(Palette.text3)
                Spacer()
                if !viewModel.liveSuperChats.isEmpty {
                    superChatManageButtons
                }
            }

            if viewModel.liveSuperChats.isEmpty {
                Text("暂无醒目留言（服务端只返回仍在展示期内的留言）")
                    .font(.ui(11))
                    .foregroundStyle(Palette.text3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                // 宽度直接取面板宽度（左右各 14 内边距），避免用自身测量值导致窗口缩小时不重排。
                superChatAvatarGrid(width: width - 28)

                if !superChatManaging,
                   let message = viewModel.liveSuperChats.first(where: { $0.id == expandedSuperChatID }) {
                    expandedSuperChatCard(message)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    /// 醒目留言头像按面板宽度自动换行；超过 3 行时在区域内纵向滚动，避免挤占弹幕列表。
    func superChatAvatarGrid(width: CGFloat) -> some View {
        let spacing: CGFloat = 8
        let itemSize: CGFloat = 30
        let maxRows = 3
        let available = max(width, itemSize)
        let columns = max(1, Int((available + spacing) / (itemSize + spacing)))
        let rows = (viewModel.liveSuperChats.count + columns - 1) / columns
        let grid = LazyVGrid(columns: Array(repeating: GridItem(.fixed(itemSize),
                                                              spacing: spacing,
                                                              alignment: .leading),
                                            count: columns),
                             alignment: .leading,
                             spacing: spacing) {
            ForEach(viewModel.liveSuperChats.reversed()) { message in
                superChatAvatar(message)
            }
        }

        return Group {
            if rows > maxRows {
                ScrollView(.vertical, showsIndicators: true) {
                    grid.padding(.vertical, 2)
                }
                .frame(height: CGFloat(maxRows) * itemSize + CGFloat(maxRows - 1) * spacing + 4)
            } else {
                grid.padding(.vertical, 2)
            }
        }
    }

    /// 管理醒目留言：进入多选、全选/取消全选、删除选中项。
    @ViewBuilder
    var superChatManageButtons: some View {
        if superChatManaging {
            Button(selectedSuperChatIDs.count == viewModel.liveSuperChats.count ? "取消全选" : "全选") {
                if selectedSuperChatIDs.count == viewModel.liveSuperChats.count {
                    selectedSuperChatIDs = []
                } else {
                    selectedSuperChatIDs = Set(viewModel.liveSuperChats.map(\.id))
                }
            }
            .buttonStyle(.plain)
            .font(.ui(11))
            .foregroundStyle(Palette.text2)

            Button("删除") {
                viewModel.removeSuperChats(selectedSuperChatIDs)
                selectedSuperChatIDs = []
                expandedSuperChatID = nil
                if viewModel.liveSuperChats.isEmpty { superChatManaging = false }
            }
            .buttonStyle(.plain)
            .font(.ui(11, weight: .medium))
            .foregroundStyle(selectedSuperChatIDs.isEmpty ? Palette.text3 : Palette.pink)
            .disabled(selectedSuperChatIDs.isEmpty)

            Button("完成") {
                superChatManaging = false
                selectedSuperChatIDs = []
            }
            .buttonStyle(.plain)
            .font(.ui(11))
            .foregroundStyle(Palette.text2)
        } else {
            Button("管理") {
                superChatManaging = true
                expandedSuperChatID = nil
            }
            .buttonStyle(.plain)
            .font(.ui(11))
            .foregroundStyle(Palette.text2)
        }
    }

    /// 只显示发送者头像；普通模式下点击展开内容，管理模式下点击切换选中。
    func superChatAvatar(_ message: LiveSuperChat) -> some View {
        let expanded = expandedSuperChatID == message.id
        let selected = selectedSuperChatIDs.contains(message.id)
        return Button {
            if superChatManaging {
                if selected {
                    selectedSuperChatIDs.remove(message.id)
                } else {
                    selectedSuperChatIDs.insert(message.id)
                }
            } else {
                expandedSuperChatID = expanded ? nil : message.id
            }
        } label: {
            RemoteImage(url: ImageURL.fix(message.face), contentMode: .fill)
                .frame(width: 30, height: 30)
                .clipShape(Circle())
                .overlay {
                    Circle()
                        .stroke(superChatManaging
                                    ? (selected ? Palette.pink : Color.white.opacity(0.22))
                                    : (expanded ? Palette.pink : Color.white.opacity(0.22)),
                                lineWidth: (superChatManaging ? selected : expanded) ? 2 : 1)
                }
                .overlay(alignment: .bottomTrailing) {
                    if superChatManaging {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .font(.ui(11))
                            .foregroundStyle(selected ? Palette.pink : .white.opacity(0.75))
                            .background(Circle().fill(Color.black.opacity(0.55)))
                    }
                }
                .opacity(superChatManaging && !selected ? 0.5 : 1)
                .scaleEffect(!superChatManaging && expanded ? 1.08 : 1)
        }
        .buttonStyle(.plain)
        .help(superChatManaging
              ? (selected ? "取消选择" : "选择该醒目留言")
              : "\(message.nickname) ¥\(message.price)，点击查看内容")
    }

    /// 展开后的留言内容，文字颜色按背景亮度选择，保证可读。
    func expandedSuperChatCard(_ message: LiveSuperChat) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(message.nickname)
                    .font(.ui(11, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 4)
                let time = Fmt.chatTime(message.ts)
                if !time.isEmpty {
                    Text(time)
                        .font(.ui(10))
                        .lineLimit(1)
                        .opacity(0.85)
                }
                Text("¥\(message.price)")
                    .font(.ui(11, weight: .bold))
            }
            Text(message.text)
                .font(.ui(12))
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
                .textSelection(.enabled)
        }
        .foregroundStyle(superChatTextColor(message))
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(superChatColor(message.background, fallback: 0x2A60B2))
        .clipShape(RoundedRectangle(cornerRadius: 7))
    }

    /// 接口给的配色是 #RRGGBB，解析失败时退回默认值。
    func superChatColor(_ raw: String, fallback: UInt32) -> Color {
        Color(hex: superChatHex(raw) ?? fallback)
    }

    /// 文字色按背景亮度决定：浅色背景用深色字，深色背景用白色字。
    ///
    /// 接口返回的文字色多数是浅青色，直接画在浅色卡片上几乎看不清，
    /// 因此这里不再采用，统一按背景亮度推导，保证对比度。
    func superChatTextColor(_ message: LiveSuperChat) -> Color {
        guard let bg = superChatHex(message.background) else { return .white }
        let r = Double((bg >> 16) & 0xFF)
        let g = Double((bg >> 8) & 0xFF)
        let b = Double(bg & 0xFF)
        let luminance = (0.299 * r + 0.587 * g + 0.114 * b) / 255
        return luminance > 0.6 ? Color(hex: 0x1F2329) : .white
    }

    func superChatHex(_ raw: String) -> UInt32? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6 else { return nil }
        return UInt32(text, radix: 16)
    }

    /// 直播弹幕输入区，右侧可切换佩戴的粉丝勋章。
    var danmakuComposer: some View {
        HStack(spacing: 8) {
            TextField("发送弹幕…", text: $danmakuDraft)
                .textFieldStyle(.plain)
                .font(.ui(12))
                .foregroundStyle(Palette.text1)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Palette.bgThin)
                .clipShape(Capsule())
                .onSubmit { submitDanmaku() }

            medalButton

            Button {
                submitDanmaku()
            } label: {
                Text(viewModel.isSendingDanmaku ? "发送中" : "发送")
                    .font(.ui(11, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(canSendDanmaku ? Palette.pink : Palette.text3.opacity(0.4))
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!canSendDanmaku)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    var canSendDanmaku: Bool {
        !viewModel.isSendingDanmaku
            && !danmakuDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 粉丝勋章切换菜单：点击即佩戴，也可摘下。
    var medalButton: some View {
        Menu {
            if viewModel.liveMedals.isEmpty {
                Text("暂无粉丝勋章")
            } else {
                ForEach(viewModel.liveMedals) { medal in
                    Button {
                        wearMedal(medal.id)
                    } label: {
                        Text("\(viewModel.wornMedalID == medal.id ? "✓ " : "")\(medal.medal_name ?? "勋章") Lv\(medal.level ?? 0)")
                    }
                }
                Divider()
                Button("摘下勋章") { wearMedal(0) }
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "medal")
                Text(wornMedalTitle)
            }
            .font(.ui(11))
            .foregroundStyle(viewModel.wornMedalID == nil ? Palette.text3 : Palette.pink)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(Palette.bgThin)
            .clipShape(Capsule())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    var wornMedalTitle: String {
        guard let id = viewModel.wornMedalID else { return "勋章" }
        return viewModel.liveMedals.first { $0.id == id }?.medal_name ?? "勋章"
    }

    func submitDanmaku() {
        let text = danmakuDraft
        guard canSendDanmaku else { return }
        Task {
            if let error = await viewModel.sendLiveDanmaku(text) {
                app.showToast(error)
            } else {
                danmakuDraft = ""
            }
        }
    }

    func wearMedal(_ medalID: Int) {
        Task {
            if let error = await viewModel.wearLiveMedal(medalID) {
                app.showToast(error)
            } else if medalID == 0 {
                app.showToast("已摘下粉丝勋章")
            } else {
                app.showToast("已佩戴粉丝勋章")
            }
        }
    }

    var danmakuStatusColor: Color {
        if viewModel.isRecordingPlayback { return Palette.pink }
        switch viewModel.liveDanmakuStatus {
        case .connecting: return Palette.text3
        case .connected: return Palette.pink
        case .failed: return .orange
        case .closed: return Palette.text3
        }
    }

    var danmakuStatusLabel: String {
        if viewModel.isRecordingPlayback { return "弹幕回放" }
        switch viewModel.liveDanmakuStatus {
        case .connecting: return "连接中"
        case .connected: return "已连接"
        case .failed: return "连接失败"
        case .closed: return "已断开"
        }
    }

    var danmakuStatusHint: String {
        if viewModel.isRecordingPlayback { return "录制弹幕会随播放进度同步显示" }
        switch viewModel.liveDanmakuStatus {
        case .connecting: return "正在连接弹幕…"
        case .connected: return "已连接弹幕服务器，等待新弹幕…"
        case .failed(let reason): return "弹幕连接失败：\(reason)"
        case .closed: return "弹幕已断开"
        }
    }

    /// 昵称 + 完整弹幕内容；昵称用弱化色，正文沿用弹幕颜色。
    func liveMessageText(_ message: LiveDanmakuMessage) -> Text {
        let content = Text(message.text).foregroundStyle(readableColor(message.color))
        guard !message.nickname.isEmpty else { return content }
        return Text("\(message.nickname)：").foregroundStyle(Palette.text3) + content
    }

    /// 弹幕白色文字在浅色背景上不可读，亮色时改用正文色。
    func readableColor(_ color: NSColor) -> Color {
        guard let rgb = color.usingColorSpace(.sRGB) else { return Palette.text1 }
        let luminance = 0.3 * rgb.redComponent + 0.59 * rgb.greenComponent + 0.11 * rgb.blueComponent
        return luminance > 0.85 ? Palette.text1 : Color(nsColor: color)
    }
}
