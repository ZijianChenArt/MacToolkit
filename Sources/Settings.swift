import AppKit
import SwiftUI
import ServiceManagement

extension Color {
    // Keep small labels readable even when the window isn't key.
    static var detailLabel: Color { .secondary.mix(with: .primary, by: 0.5) }
}

extension View {
    func systemSwitch() -> some View {
        labelsHidden().toggleStyle(.switch).fixedSize()
    }
}

struct SettingsHelpButton: View {
    let title: String
    let items: [String]
    @State private var showing = false
    @State private var hovering = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button {
            showing.toggle()
        } label: {
            Image(systemName: "questionmark")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.primary.opacity(hovering ? 0.92 : 0.72))
                .frame(width: 22, height: 22)
                .background(
                    scheme == .dark
                        ? Color.white.opacity(hovering ? 0.15 : 0.09)
                        : Color(nsColor: .controlBackgroundColor),
                    in: Circle()
                )
                .overlay(
                    Circle()
                        .strokeBorder(Color.primary.opacity(hovering ? 0.24 : 0.14), lineWidth: 0.75)
                )
                .shadow(color: .black.opacity(scheme == .dark ? 0.22 : 0.08), radius: 0.5, y: 0.5)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.10), value: hovering)
        .accessibilityLabel("说明")
        .help("查看使用说明")
        .popover(isPresented: $showing, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 8) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(items, id: \.self) { line in
                        HStack(alignment: .top, spacing: 6) {
                            Text("•").foregroundStyle(.secondary)
                            Text(line)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .padding(14)
            .frame(width: 280, alignment: .leading)
        }
    }
}

private struct IconMark: View {
    var size: CGFloat
    var body: some View {
        Image(nsImage: Bundle.main.image(forResource: "AppIcon") ?? NSApp.applicationIconImage)
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

private struct SidebarWidthEnforcer: NSViewRepresentable {
    let width: CGFloat

    final class EnforcerView: NSView {
        var width: CGFloat = 231
        private weak var focusedWindow: NSWindow?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
            DispatchQueue.main.async { [weak self] in
                self?.apply()
            }
        }

        private weak var cachedSplitView: NSSplitView?
        private var lastAppliedWidth: CGFloat = 0

        func apply() {
            guard let window, let root = window.contentView else { return }
            let splitView: NSSplitView
            if let cachedSplitView, cachedSplitView.window === window {
                splitView = cachedSplitView
            } else if let found = Self.findSplitView(in: root) {
                cachedSplitView = found
                splitView = found
            } else {
                return
            }
            if let svc = splitView.delegate as? NSSplitViewController, svc.splitViewItems.count >= 2 {
                let sidebar = svc.splitViewItems[0]
                if abs(lastAppliedWidth - width) > 0.5 {
                    sidebar.minimumThickness = width
                    sidebar.maximumThickness = width
                    sidebar.canCollapse = false
                    lastAppliedWidth = width
                }
                let current = sidebar.viewController.view.frame.width
                if abs(current - width) > 0.5 {
                    splitView.setPosition(width, ofDividerAt: 0)
                    splitView.layoutSubtreeIfNeeded()
                }
                if focusedWindow !== window {
                    focusedWindow = window
                    DispatchQueue.main.async { [weak window, weak sidebar] in
                        guard let window, let sidebar else { return }
                        if window.firstResponder == nil || window.firstResponder === window,
                           let table = Self.findTableView(in: sidebar.viewController.view) {
                            window.makeFirstResponder(table)
                        }
                    }
                }
            } else {
                splitView.setPosition(width, ofDividerAt: 0)
                splitView.layoutSubtreeIfNeeded()
            }
        }

        private static func findSplitView(in view: NSView) -> NSSplitView? {
            if let sv = view as? NSSplitView { return sv }
            for sub in view.subviews {
                if let sv = findSplitView(in: sub) { return sv }
            }
            return nil
        }

        private static func findTableView(in view: NSView) -> NSTableView? {
            if let tv = view as? NSTableView { return tv }
            for sub in view.subviews {
                if let tv = findTableView(in: sub) { return tv }
            }
            return nil
        }
    }

    func makeNSView(context: Context) -> EnforcerView {
        let view = EnforcerView()
        view.width = width
        return view
    }

    func updateNSView(_ nsView: EnforcerView, context: Context) {
        nsView.width = width
        nsView.apply()
    }
}

struct SettingsRoot: View {
    @ObservedObject var m: IsletModel
    @State private var query = ""
    @State private var trayExpanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("toolbox.hiddenShortcuts") private var hiddenShortcuts = 0
    @State private var ffmpegPathInput = MediaProcessor.customFFmpegPath
    @State private var detectedFFmpegPath: String? = nil
    @State private var cacheSizeLabel = "计算中…"
    @State private var clipboardSizeLabel = "计算中…"
    @State private var confirmClearAllClipboard = false
    @AppStorage("shelf.dockPreviews") private var dockPreviews = false
    @AppStorage("shelf.mediaPreviews") private var mediaPreviews = true

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.3.0"
    }

    var filtered: [Pane] {
        let terms = [
            "设置向导 引导 欢迎 功能 开关 登录 启动 后台 权限 自动 更新 版本 通用 菜单栏 工具箱 快捷工具 常用工具 液态玻璃 清透玻璃 常规玻璃 滚动边缘模糊 透明 外观 Liquid Glass 外接 屏幕 刘海 顶部 胶囊 默认显示 AI 额度 暂存盘 剪贴板 动效 托盘效果 托盘材质测试 仅底板",
            "鼠标 滚轮 自然 传统 反转 滑动 触控板 方向",
            "刘海 灵动岛 暂存 文件 处理 抠图 压缩 PDF ffmpeg 缓存 外接 屏幕 扩展 拖放 预览 背景 亮暗 录屏 权限 自适应",
            "快捷键 映射 语音 转发 外设 Option 按住 单击 键盘",
            "截图 贴图 悬浮 置顶 Pin 缩放 透明度 快捷键 隔空投送 AirDrop",
            "剪贴板 历史 搜索 置顶 纯文本 粘贴 隐私 快捷键 缓存",
            "AI 额度 Codex Claude Gemini Antigravity 反重力 胶囊 进度",
            "权限管理 辅助功能 系统与 App 保护覆盖 录屏 输入监控 剪贴板 局域网 自动化 文件与文件夹 登录项",
            "Duo 开盖 合盖 开合 转轴 角度 折叠 屏幕 模糊 动效 MacBook",
            "语音 小球 悬浮 语音转文字 听写 光标 竖线 液态玻璃 快捷键 麦克风",
            "显示器 外接 屏幕 亮度 对比度 音量 声音 静音 TCL 32X3A DDC 色温 暖色 冷色 色彩 RGB 增益 自定义 白平衡"
        ]
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return ([.home, .permissions] + Pane.modules).filter {
            needle.isEmpty || ($0.title + " " + terms[$0.rawValue]).localizedCaseInsensitiveContains(needle)
        }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: Binding<Pane?>(
                get: { m.pane },
                set: { if let p = $0 { m.navigate(p) } }
            )) {
                if query.isEmpty {
                    Section {
                        HStack(spacing: 10) {
                            IconMark(size: 40)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Mac 工具集")
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .lineLimit(1)
                                Text("版本 \(appVersion)")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
                let matches = Set(filtered)
                ForEach(Pane.groups.indices, id: \.self) { index in
                    let items = Pane.groups[index].filter { matches.contains($0) }
                    if !items.isEmpty {
                        Section {
                            ForEach(items) { item in
                                sidebarRow(item, badge: item == .permissions ? m.missingPermissions : 0)
                            }
                        }
                    }
                }
                if filtered.isEmpty {
                    Text("没有匹配的设置")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 231, ideal: 231, max: 231)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            Form {
                let pane = m.pane
                let isTool = Pane.modules.contains(pane)
                if isTool {
                    Section {
                        Toggle(isOn: m.toggle(pane)) {
                            Text(pane == .display ? "自动启用显示器控制" : "启用\(pane.title)")
                            Text(pane.introduction)
                        }
                    }
                }
                if !isTool || m.modules.contains(pane) {
                    switch m.pane {
                    case .home: home
                    case .permissions: PermissionSettings(m: m)
                    case .scroll: scrolling
                    case .shelf: shelf
                    case .keys: mapping
                    case .pin: screenPinView
                    case .clipboard: clipboardView
                    case .aiQuota: AIQuotaSettingsView(m: m)
                    case .duo: DuoSettings(m: m, duo: m.duo)
                    case .voiceOrb: VoiceOrbSettingsView(m: m)
                    case .display: DisplaySettings(m: m)
                    }
                } else if pane == .clipboard && !m.clipboard.items.isEmpty {
                    clipboardView
                }
            }
            .formStyle(.grouped)
            .id(m.pane)
            .navigationTitle(m.pane.title)
            .toolbar {
                ToolbarItemGroup(placement: .navigation) {
                    Button { m.goBack() } label: {
                        Image(systemName: "chevron.left")
                    }
                    .disabled(m.past.isEmpty)
                    .accessibilityLabel("后退")
                    .help("后退")
                    .keyboardShortcut("[")

                    Button { m.goForward() } label: {
                        Image(systemName: "chevron.right")
                    }
                    .disabled(m.future.isEmpty)
                    .accessibilityLabel("前进")
                    .help("前进")
                    .keyboardShortcut("]")
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .background(SidebarWidthEnforcer(width: 231))
        .searchable(text: $query, placement: .sidebar, prompt: "搜索")
        .frame(minWidth: 724, minHeight: 550)
        .background {
            Button("") { NSApp.terminate(nil) }
                .keyboardShortcut("q", modifiers: .command)
                .hidden()
        }
    }

    private func sidebarRow(_ pane: Pane, badge: Int = 0) -> some View {
        HStack(spacing: 9) {
            ToolkitIconView(pane: pane, size: 22)
            Text(pane.title)
                .lineLimit(1)
            if m.modules.contains(pane) {
                Spacer()
                enabledMark
            }
        }
        .badge(badge)
        .tag(pane)
    }

    private var enabledMark: some View {
        Circle().fill(.green).frame(width: 7, height: 7)
            .overlay(Circle().strokeBorder(.primary.opacity(0.12), lineWidth: 0.5))
            .accessibilityLabel("已开启")
            .help("已开启")
    }

    private static let permissionFixSteps: [String] = [
        "打开「系统设置 → 隐私与安全性」，进入对应权限（辅助功能 / 输入监控 / 录屏与系统录音）。",
        "选中旧的「Mac 工具集」，点击左下角「−」移除，再点击「+」重新添加本应用并打开开关。",
        "完成后退出并重新打开 Mac 工具集即可生效。"
    ]

    private var needsPermission: Bool {
        m.needsPost || m.needsListen
    }

    // MARK: - Pane 0: 通用
    @ViewBuilder var home: some View {
        Section {
            LabeledContent {
                Button("设置向导") { m.showSetup() }
            } label: {
                HStack(spacing: 7) {
                    if !m.modules.isEmpty { enabledMark }
                    Text("已开启 \(m.modules.count) 项功能，共 \(Pane.modules.count) 项")
                }
            }
            if m.approval {
                LabeledContent {
                    Button("登录项设置…") { SMAppService.openSystemSettingsLoginItems() }
                } label: {
                    Text("登录时启动")
                    if !m.loginHint.isEmpty { Text(m.loginHint) }
                }
            } else {
                Toggle(isOn: Binding(get: { m.login }, set: { m.changeLogin($0) })) {
                    Text("登录时启动")
                    if !m.loginHint.isEmpty { Text(m.loginHint) }
                }
            }
        }
        Section {
            LabeledContent {
                Menu("选择工具") {
                    ForEach(Pane.shortcuts) { pane in
                        let bit = 1 << pane.rawValue
                        Toggle(pane.title, isOn: Binding(
                            get: { hiddenShortcuts & bit == 0 },
                            set: { selected in
                                if selected { hiddenShortcuts &= ~bit } else { hiddenShortcuts |= bit }
                            }))
                    }
                }.fixedSize()
            } label: {
                Text("菜单栏快捷工具")
                Text("仅显示已开启的工具")
            }
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                    trayExpanded.toggle()
                }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(trayExpanded ? 90 : 0))
                        .accessibilityHidden(true)
                    Text("顶部托盘与外观")
                    Spacer()
                }
                .frame(minHeight: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(trayExpanded ? "已展开" : "已收起")
        }
        // Native grouped form rows preserve label alignment, separators and spacing.
        // Putting the rows inside a DisclosureGroup compresses them into one cell.
        if trayExpanded {
            Section {
                Picker("收起时显示", selection: Binding(
                    get: { m.shelf.idleDisplay },
                    set: { m.shelf.idleDisplay = $0 }
                )) {
                    ForEach(TopBarIdleDisplay.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                if m.shelf.idleDisplay == .aiQuota {
                    Picker("圆环显示周期", selection: Binding(
                        get: { m.shelf.notchQuotaMode },
                        set: { m.shelf.notchQuotaMode = $0 }
                    )) {
                        ForEach(NotchQuotaMode.allCases, id: \.self) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                }
                DynamicIslandSettingsRows()
            }
            Section {
                TrayAppearanceSettings()
            }
        }
        Section {
            LabeledContent {
                Button(m.updates.availableVersion == nil ? "检查更新…" : "查看更新…") {
                    m.updates.check()
                }
                .disabled(!m.updates.canCheck || m.busyForUpdate)
            } label: {
                Text("软件更新")
                Text(updateMessage)
            }
            Toggle("自动检查更新", isOn: Binding(get: { m.updates.automatic }, set: { m.updates.setAutomatic($0) }))
            if m.updates.automatic && m.updates.allowsAutomaticInstall {
                Toggle("自动下载并安装更新", isOn: Binding(
                    get: { m.updates.automaticInstall },
                    set: { m.updates.setAutomaticInstall($0) }
                ))
            }
        }
    }

    private var updateMessage: String {
        if m.shelf.count > 0 { return "请先取出暂存文件后再检查更新" }
        if m.shelf.processor.isBusy { return "正在处理文件，完成后即可更新" }
        if m.screenPin.isCapturing { return "正在截图，完成后即可更新" }
        if m.screenPin.activeCount > 0 { return "请先保存并关闭贴图后再检查更新" }
        if LANShareServer.shared.isActive { return "局域网传输进行中" }
        if m.display.playback != nil || m.display.starting { return "停止显示器软件音量后即可更新" }
        if m.keys.busyForUpdate { return "完成按键操作后即可更新" }
        if let version = m.updates.availableVersion { return "新版本 \(version) 已可用" }
        return "当前版本 \(appVersion)"
    }

    @ViewBuilder private func accessSection<Extra: View>(showHelpButton: Bool, listen: Bool? = nil, @ViewBuilder extraFooter: () -> Extra) -> some View {
        let isListen = listen ?? !m.needsPost
        Section {
            LabeledContent {
                HStack(spacing: 8) {
                    Button("刷新") { m.refresh() }
                    Button("前往设置…") { m.authorize(input: isListen) }
                    if showHelpButton {
                        SettingsHelpButton(title: "更新后权限处理步骤", items: Self.permissionFixSteps)
                    }
                }
            } label: {
                Text(isListen ? "需要输入监控权限" : "需要\(m.accessName)权限")
                Text(m.guidance.isEmpty ? "在「隐私与安全性 → \(isListen ? "输入监控" : m.accessName)」中允许 Mac 工具集" : m.guidance)
            }
        } footer: {
            extraFooter()
        }
    }

    private func footerActionBar<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 8) {
            Spacer()
            content()
        }
        .buttonStyle(.bordered)
        .controlSize(.regular)
        .foregroundStyle(.primary)
        .frame(maxWidth: .infinity)
        .padding(.top, 6)
    }

    // MARK: - Pane 1: 暂存盘
    @ViewBuilder var shelf: some View {
        Section {
            LabeledContent {
                Button("权限管理…") { m.navigate(.permissions) }
            } label: {
                Text("背景明暗自适应")
                Text(m.canCapture ? "已获录屏权限" : "未获录屏权限，使用深色白字")
            }
        }

        Section {
            Toggle("图片和视频缩略图", isOn: $mediaPreviews)
            Toggle(isOn: $dockPreviews) {
                Text("读取 Dock 原件")
                Text("可能需要文件夹访问权限")
            }
            .disabled(!mediaPreviews)
        }

        Section {
            DisclosureGroup("文件处理与缓存") {
                LabeledContent {
                    HStack(spacing: 6) {
                        TextField("", text: $ffmpegPathInput, prompt: Text("自动检测"))
                            .accessibilityLabel("FFmpeg 可执行文件路径")
                            .textFieldStyle(.roundedBorder)
                            .multilineTextAlignment(.leading)
                            .frame(width: 148)
                            .onChange(of: ffmpegPathInput) { _, value in
                                MediaProcessor.customFFmpegPath = value
                            }
                            .task(id: ffmpegPathInput) {
                                // Editing a network path must not probe it on every keystroke.
                                try? await Task.sleep(for: .milliseconds(180))
                                guard !Task.isCancelled else { return }
                                let path = await Task.detached(priority: .utility) {
                                    MediaProcessor.resolveFFmpegPath()
                                }.value
                                if !Task.isCancelled { detectedFFmpegPath = path }
                            }
                        Button("选择…") {
                            let panel = NSOpenPanel()
                            panel.canChooseFiles = true
                            panel.canChooseDirectories = false
                            panel.begin { response in
                                guard response == .OK, let url = panel.url else { return }
                                Task { @MainActor in
                                    ffmpegPathInput = url.path
                                }
                            }
                        }
                    }
                } label: {
                    Text("FFmpeg 路径")
                    Text(detectedFFmpegPath.map { "已检测：\($0)" } ?? "未检测到，用于视频压缩与转 GIF")
                }
                LabeledContent {
                    Button(m.shelf.processor.isCleaningCache ? "清理中…" : "清理缓存") {
                        m.shelf.processor.cleanCache(expiredOnly: false) {
                            Task {
                                cacheSizeLabel = await Task.detached(priority: .utility) {
                                    FileProcessorCache.formattedCacheSize()
                                }.value
                            }
                        }
                    }
                    .disabled(!m.shelf.processor.canCleanCache)
                } label: {
                    Text("处理缓存")
                    Text(m.shelf.processor.canCleanCache || m.shelf.processor.isCleaningCache
                         ? "当前占用：\(cacheSizeLabel)" : "暂存、贴图或处理任务结束后可清理")
                }
            }
        } footer: {
            footerActionBar {
                Button("打开暂存盘") { m.previewAction() }
                    .disabled(!m.modules.contains(.shelf))
                SettingsHelpButton(
                    title: "暂存盘使用说明",
                    items: [
                        "内建显示屏：将文件拖到刘海处展开，收起时圆圈显示数量，悬停即可重新展开。",
                        "外接显示屏：拖动文件时屏幕顶部中央出现悬浮胶囊，靠近即可展开。",
                        "按住 ⌘ 多选文件，再点「组成素材组」。把文件拖到组卡片上就能追加。",
                        "点组卡片查看文件，左上角可选「展开贴图」或「收到暂存盘」，右上角可选「置顶保留」。",
                        "普通文件拖出成功后移出暂存盘。整组或组内文件拖出后仍保留在组内。",
                        "退出时清理未置顶的暂存内容和缓存。置顶组保留原文件引用，并保存组内截图和处理结果的副本。"
                    ]
                )
            }
        }
        .task {
            ffmpegPathInput = MediaProcessor.customFFmpegPath
            cacheSizeLabel = await Task.detached(priority: .utility) {
                FileProcessorCache.formattedCacheSize()
            }.value
        }
    }

    // MARK: - Pane 2: 截图贴图
    @ViewBuilder var screenPinView: some View {
        Section {
            LabeledContent {
                HotkeyRecorderButton(
                    spec: Binding(get: { m.screenPin.hotkey }, set: { m.screenPin.hotkey = $0 }),
                    defaultSpec: .defaultScreenshot
                )
            } label: {
                Text("截图快捷键")
                if m.modules.contains(.pin) && !m.screenPin.hotkeyRegistered {
                    Text("快捷键与系统或其他功能冲突，请重新录制")
                        .foregroundStyle(.orange)
                }
            }
            Toggle("截图后悬浮贴图", isOn: Binding(
                get: { m.screenPin.pinAfterCapture },
                set: { m.screenPin.pinAfterCapture = $0 }
            ))
            Toggle("截图后复制到剪贴板", isOn: Binding(
                get: { m.screenPin.copyToClipboardAfterCapture },
                set: { m.screenPin.copyToClipboardAfterCapture = $0 }
            ))
            if !m.screenPin.pinAfterCapture && !m.screenPin.copyToClipboardAfterCapture {
                Text("两个选项均关闭时，截图会临时悬浮，方便另存。")
                    .font(.callout).foregroundStyle(.secondary)
            }
        } footer: {
            footerActionBar {
                if m.screenPin.activeCount > 0 {
                    Button("关闭全部贴图（\(m.screenPin.activeCount)）") { m.screenPin.closeAllPins() }
                }
                Button("立即截图") { m.screenPin.startInteractiveCapture() }
                    .disabled(!m.modules.contains(.pin) || m.screenPin.isCapturing)
                SettingsHelpButton(
                    title: "贴图操作说明",
                    items: [
                        "点贴图左上角或右键选择「收到暂存盘」。未分组的贴图一起收，已分组的贴图只收本组。",
                        "在暂存盘点「展开贴图」，图片会回到上次的位置、大小和透明度。",
                        "点底栏的画笔「做标注」。点色点或线条，在下方选颜色或粗细。点「复制」或按 ⌘C 复制标注图。",
                        "⌘Z 撤销一笔，⇧⌘Z 重做。点 ✓ 保留标注，点 × 取消本次修改。Esc 先收起选项，再按可取消标注。",
                        "底栏还可复制图片、另存为、隔空投送或重置大小与透明度。小贴图可通过右键菜单操作。",
                        "拖动贴图可移动位置，滚轮或双指缩放可调整大小。",
                        "按住 Option 滚动滚轮可调节贴图透明度。",
                        "退出标注后，点右上角关闭按钮、双击贴图或按 Esc 即可关闭。",
                        "更新后若截图再次弹出录屏授权，请在「隐私与安全性 → 录屏与系统录音」中先点「−」移除旧条目再重新添加。"
                    ]
                )
            }
        }
    }

    // MARK: - Pane 3: 剪贴板历史
    @ViewBuilder var clipboardView: some View {
        let showAccess = m.modules.contains(.clipboard) && !m.canPost

        Section {
            if m.modules.contains(.clipboard) {
                LabeledContent {
                    HotkeyRecorderButton(
                        spec: Binding(get: { m.clipboard.hotkey }, set: { m.clipboard.hotkey = $0 }),
                        defaultSpec: .defaultClipboard
                    )
                } label: {
                    Text("呼出快捷键")
                    if m.modules.contains(.clipboard) && !m.clipboard.hotkeyRegistered {
                        Text("快捷键与系统或其他功能冲突，请重新录制")
                            .foregroundStyle(.orange)
                    }
                }
                Picker("最大保留条数", selection: Binding(
                    get: { m.clipboard.maxItems },
                    set: { m.clipboard.maxItems = $0 }
                )) {
                    ForEach([50, 100, 200, 500], id: \.self) { count in
                        Text("\(count) 条").tag(count)
                    }
                }
            }
            LabeledContent {
                HStack(spacing: 8) {
                    Button("清空非置顶", role: .destructive) {
                        m.clipboard.clearUnpinned()
                        Task {
                            clipboardSizeLabel = await m.clipboard.store.formattedStorageSizeAsync()
                        }
                    }
                    .disabled(m.clipboard.items.last?.isPinned != false)
                    Button("清空全部…", role: .destructive) {
                        confirmClearAllClipboard = true
                    }
                    .disabled(m.clipboard.items.isEmpty)
                }
            } label: {
                Text("历史存储")
                if m.clipboard.isPinnedLimitReached {
                    Text("置顶已占满保留条数，请取消部分置顶或提高上限").foregroundStyle(.orange)
                } else {
                    Text("已记录 \(m.clipboard.items.count) 条 · \(clipboardSizeLabel)")
                }
            }
        } footer: {
            if !showAccess && m.modules.contains(.clipboard) {
                clipboardFooterBar
            }
        }
        .alert("清空全部剪贴板历史？", isPresented: $confirmClearAllClipboard) {
            Button("取消", role: .cancel) {}
            Button("清空全部", role: .destructive) {
                m.clipboard.clearAll()
                Task {
                    clipboardSizeLabel = await m.clipboard.store.formattedStorageSizeAsync()
                }
            }
        } message: {
            Text("将删除全部 \(m.clipboard.items.count) 条记录（包含置顶项），此操作不可撤销。")
        }
        .task {
            clipboardSizeLabel = await m.clipboard.store.formattedStorageSizeAsync()
        }

        if showAccess {
            accessSection(showHelpButton: false, listen: false) {
                clipboardFooterBar
            }
        }
    }

    private var clipboardFooterBar: some View {
        footerActionBar {
            Button("打开剪贴板历史") { m.clipboard.showPopup() }
                .disabled(!m.modules.contains(.clipboard))
            SettingsHelpButton(
                title: "剪贴板历史说明",
                items: [
                    "超出保留上限时自动淘汰最早的未置顶记录，置顶项不受影响。",
                    "自动忽略密码管理器（ConcealedType）及临时/自动生成内容。",
                    "回车自动粘贴需要「\(m.accessName)」权限；未授权时仍会写回剪贴板。"
                ]
            )
        }
    }

    // MARK: - Pane 4: 滚动方向
    @ViewBuilder var scrolling: some View {
        let showAccess = m.modules.contains(.scroll) && !m.canPost

        Section {
            Picker(selection: m.direction(mouse: true)) {
                Text("传统滚动").tag(false)
                Text("自然滚动").tag(true)
            } label: {
                Text("鼠标滚轮")
                Text(m.mouseNatural ? "内容随滚轮移动" : "向上推滚轮向上滚动")
            }
            Picker(selection: m.direction(mouse: false)) {
                Text("传统滚动").tag(false)
                Text("自然滚动").tag(true)
            } label: {
                Text("触控板")
                Text(m.padNatural ? "内容随手指移动" : "内容随手指反向移动")
            }
        } footer: {
            if !showAccess {
                Text("仅调整垂直滚动方向，横向滚动与手势沿用系统设置。")
            }
        }

        if showAccess {
            accessSection(showHelpButton: true, listen: false) {
                Text("仅调整垂直滚动方向，横向滚动与手势沿用系统设置。")
            }
        }
    }

    // MARK: - Pane 5: 按键映射
    @ViewBuilder var mapping: some View {
        let showAccess = m.modules.contains(.keys) && needsPermission

        if showAccess {
            KeyRulesView(engine: m.keys, edit: m.editRule, showFooterHelp: false)
            accessSection(showHelpButton: false) {
                keysFooterBar
            }
        } else {
            KeyRulesView(engine: m.keys, edit: m.editRule, showFooterHelp: true)
        }
    }

    private var keysFooterBar: some View {
        footerActionBar {
            SettingsHelpButton(
                title: "按键映射说明",
                items: [
                    "实体键盘区分左右修饰键；外设未提供左右信息时按组合键匹配。",
                    "若要触发不同动作，请给外设分配不同的快捷键。",
                    "添加或编辑规则期间会暂时暂停转发，方便直接录入外设按键。"
                ]
            )
        }
    }
}

private struct DynamicIslandSettingsRows: View {
    @ObservedObject private var coordinator = DynamicIslandCoordinator.shared

    var body: some View {
        if DynamicIslandCoordinator.isHardwareDynamicIslandMac || coordinator.cutoutMode == .dynamicIsland {
            Picker("系统使用灵动岛时", selection: $coordinator.conflictPolicy) {
                ForEach(DynamicIslandConflictPolicy.allCases) { policy in
                    Text(policy.title).tag(policy)
                }
            }
        }
    }
}

private struct TrayAppearanceSettings: View {
    @ObservedObject private var glass = GlassAppearance.shared
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        Toggle(isOn: $glass.qualityEdgeBlur) {
            Text("滚动边缘模糊")
            Text(reduceTransparency ? "系统已开启「减少透明度」，列表边缘仅渐隐。" : "滚动时模糊剪贴板列表的上下边缘。")
        }
        .disabled(reduceTransparency)
        LiquidGlassSettingsRow()
        TrayMaterialTests()
    }
}

private struct LiquidGlassSettingsRow: View {
    @ObservedObject private var glass = GlassAppearance.shared

    var body: some View {
        HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 5) {
                Text("液态玻璃材质")
                Text("用于托盘、贴图和标注。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Picker("液态玻璃材质", selection: $glass.level) {
                    ForEach(GlassAppearance.Level.allCases, id: \.self) { level in
                        Text(level.title).tag(level)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
                .padding(.top, 8)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            previewCard
                .accessibilityHidden(true)
        }
        .padding(.vertical, 9)
    }

    private var previewCard: some View {
        let cardShape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return ZStack {
            // Vibrant high-contrast scene inspired by macOS System Settings Liquid Glass preview.
            VStack(spacing: 0) {
                ZStack(alignment: .bottomLeading) {
                    LinearGradient(
                        colors: [
                            Color(red: 0.24, green: 0.56, blue: 0.90),
                            Color(red: 0.54, green: 0.77, blue: 0.96),
                            Color(red: 0.85, green: 0.92, blue: 0.98)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )

                    // Warm architectural sweep on the right side
                    Ellipse()
                        .fill(
                            LinearGradient(
                                colors: [Color(red: 0.96, green: 0.94, blue: 0.88), Color(red: 0.74, green: 0.80, blue: 0.84)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(width: 210, height: 118)
                        .offset(x: 138, y: 12)
                    Ellipse()
                        .fill(Color(red: 0.20, green: 0.36, blue: 0.56).opacity(0.62))
                        .frame(width: 196, height: 102)
                        .offset(x: 152, y: 20)
                    Ellipse()
                        .fill(Color(red: 0.93, green: 0.92, blue: 0.86))
                        .frame(width: 178, height: 84)
                        .offset(x: 162, y: 30)

                    // Lush foliage hills on the left side
                    Ellipse()
                        .fill(
                            LinearGradient(
                                colors: [Color(red: 0.22, green: 0.44, blue: 0.16), Color(red: 0.10, green: 0.24, blue: 0.08)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(width: 210, height: 76)
                        .offset(x: -44, y: 32)
                    Ellipse()
                        .fill(
                            LinearGradient(
                                colors: [Color(red: 0.36, green: 0.56, blue: 0.18), Color(red: 0.16, green: 0.32, blue: 0.10)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(width: 168, height: 60)
                        .offset(x: 34, y: 30)
                }
                .frame(height: 108)
                .clipped()

                ZStack(alignment: .leading) {
                    Color(red: 0.92, green: 0.91, blue: 0.89)
                    Text("欢迎使用 Mac 工具集")
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(Color.black.opacity(0.84))
                        .padding(.horizontal, 12)
                }
                .frame(height: 28)
            }

            // Live Liquid Glass buttons & card mirroring the real Notch UI
            VStack(spacing: 10) {
                HStack(spacing: 6) {
                    HStack(spacing: 4) {
                        Image(systemName: "tray.fill")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text("暂存盘")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .padding(.horizontal, 9)
                    .frame(height: 24)
                    .modifier(GlassChoiceLabel(
                        selected: true, hovering: false, labelColor: .white,
                        fillOpacity: 0.14, borderOpacity: 0.32
                    ))
                    .frostedControlGlass(in: Capsule(), part: .files, interactive: false)

                    Image(systemName: "camera.viewfinder")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.92))
                        .frame(width: 24, height: 24)
                        .frostedControlGlass(in: Circle(), part: .capture, interactive: false)

                    HStack(spacing: 4) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.80))
                        Text("搜索…")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.white.opacity(0.76))
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .frostedControlGlass(in: Capsule(), part: .search, interactive: false)
                }
                .padding(.horizontal, 10)
                .padding(.top, 10)

                Spacer(minLength: 0)

                // Mini text card floating cleanly over the foliage/sky scene above the bottom title bar
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(LinearGradient(colors: [.blue, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 26, height: 26)
                        .overlay(
                            Image(systemName: "photo")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.white.opacity(0.92))
                        )
                    VStack(alignment: .leading, spacing: 1.5) {
                        Text("图片 (1920 × 1080)")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.98))
                            .lineLimit(1)
                        Text("Mac 工具集 · 刚刚")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.white.opacity(0.80))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Color.white.opacity(0.16), lineWidth: 0.75))
                .frostedCardGlass(in: RoundedRectangle(cornerRadius: 11, style: .continuous), part: .row)
                .padding(.horizontal, 10)
                .padding(.bottom, 10)
            }
            .background {
                let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
                if glass.enabled(.plate) {
                    Color.clear.glassEffect(glass.material, in: shape)
                } else {
                    shape.fill(.black)
                }
            }
            .padding(.horizontal, 6)
            .padding(.top, 6)
            .padding(.bottom, 34)
            .environment(\.colorScheme, .dark)
        }
        .frame(minWidth: 232, maxWidth: 280, minHeight: 136, maxHeight: 136)
        .layoutPriority(-1)
        .clipShape(cardShape)
        .overlay(cardShape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
    }
}
