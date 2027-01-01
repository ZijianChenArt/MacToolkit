import AppKit
import SwiftUI
import Combine
import ServiceManagement

enum Pane: Int, CaseIterable, Identifiable {
    case home, scroll, shelf, keys, pin, clipboard, aiQuota, permissions, duo, voiceOrb
    var id: Int { rawValue }
    var title: String { ["通用", "滚动方向", "暂存盘", "按键映射", "截图贴图", "剪贴板历史", "AI 额度", "权限管理", "开合动效", "语音小球"][rawValue] }
    var symbol: String { ["slider.horizontal.3", "computermouse.fill", "tray.and.arrow.down.fill", "keyboard.fill", "camera.viewfinder", "doc.on.clipboard.fill", "gauge.with.dots.needle.67percent", "lock.shield.fill", "laptopcomputer", "waveform.circle.fill"][rawValue] }
    var hue: Color { [.blue, .blue, .teal, .indigo, .orange, .purple, .mint, .blue, .cyan, .pink][rawValue] }
    static var modules: [Pane] { [.shelf, .pin, .clipboard, .voiceOrb, .aiQuota, .scroll, .keys, .duo] }
    var pref: String { ["general", "scroll.enabled", "shelf.enabled", "keys.enabled", "pin.enabled", "clipboard.enabled", "aiQuota.enabled", "permissions", "duo.enabled", "voiceOrb.enabled"][rawValue] }
}

@MainActor
final class IsletModel: ObservableObject {
    let duo = DuoController()
    let scroll = ScrollEngine()
    let keys = KeyEngine()
    let shelf = ShelfController()
    let screenPin = ScreenPinManager()
    let clipboard: ClipboardManager
    private let diagnosticStorage: URL?
    let aiQuota = AIQuotaManager()
    let voiceOrb = VoiceOrbManager()
    let updates = ToolkitUpdates()
    var busyForUpdate: Bool {
        shelf.transientCount > 0 || shelf.groupTaskActive || shelf.processor.isBusy || screenPin.isCapturing || screenPin.activeCount > 0 || LANShareServer.shared.isActive || keys.busyForUpdate
    }
    private let defaults = UserDefaults.standard
    private var watching: NSKeyValueObservation?
    @Published var pane: Pane = .home
    @Published private(set) var past: [Pane] = []
    @Published private(set) var future: [Pane] = []
    func navigate(_ page: Pane) {
        guard page != pane else { return }
        past = Array((past + [pane]).suffix(32))
        future.removeAll()
        pane = page
    }
    func goBack() {
        if let prev = past.popLast() { future.append(pane); pane = prev }
    }
    func goForward() {
        if let next = future.popLast() { past.append(pane); pane = next }
    }
    @Published private(set) var modules: Set<Pane> = []
    @Published private(set) var mouseNatural = false
    @Published private(set) var padNatural = true
    @Published private(set) var legacy = false
    @Published private(set) var canPost = false
    @Published private(set) var canListen = false
    @Published private(set) var canCapture = false
    @Published private(set) var pasteAccess: NSPasteboard.AccessBehavior = .default
    @Published private(set) var login = false
    @Published private(set) var loginHint = ""
    @Published private(set) var approval = false
    @Published var guidance = ""
    var previewAction: () -> Void = {}
    var editRule: (KeyRule?) -> Void = { _ in }
    private var live = false
    private var subscriptions = Set<AnyCancellable>()
    static let legacyID = "local.codex.right-option-relay"
    var accessName: String {
        if #available(macOS 27.3, *) { return "系统与 App 保护覆盖" }
        return "辅助功能"
    }
    init(diagnostics: Bool = false) {
        let temporary = diagnostics ? FileManager.default.temporaryDirectory
            .appendingPathComponent("MacToolkit-probe-" + UUID().uuidString, isDirectory: true) : nil
        diagnosticStorage = temporary
        clipboard = ClipboardManager(store: ClipboardStore(baseDirectory: temporary))
        defaults.register(defaults: ["mouse.natural": false, "pad.natural": true,
            Pane.scroll.pref: true, Pane.shelf.pref: true, Pane.keys.pref: true,
            Pane.pin.pref: true, Pane.clipboard.pref: true, Pane.aiQuota.pref: true,
            Pane.voiceOrb.pref: true])
        mouseNatural = defaults.bool(forKey: "mouse.natural")
        padNatural = defaults.bool(forKey: "pad.natural")
        modules = Set(Pane.modules.filter { self.defaults.bool(forKey: $0.pref) })
        // Settings show busy state, not individual transcode frames or status text.
        shelf.processor.$isBusy.removeDuplicates().dropFirst().sink { [weak self] _ in
            self?.objectWillChange.send()
        }.store(in: &subscriptions)
        shelf.processor.$isCleaningCache.removeDuplicates().dropFirst().sink { [weak self] _ in
            self?.objectWillChange.send()
        }.store(in: &subscriptions)
        for publisher in [duo.objectWillChange, scroll.objectWillChange, keys.objectWillChange, shelf.objectWillChange,
                          LANShareServer.shared.objectWillChange,
                          screenPin.objectWillChange, clipboard.objectWillChange, aiQuota.objectWillChange,
                          voiceOrb.objectWillChange, updates.objectWillChange] {
            publisher.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &subscriptions)
        }
        screenPin.$hotkey.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.syncShelfModuleFlags() }
        }.store(in: &subscriptions)
        clipboard.$hotkey.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.syncShelfModuleFlags() }
        }.store(in: &subscriptions)
        wireModules()
        checkAccess()
        readLogin()
    }
    private func wireModules() {
        shelf.processor.cacheInUse = { [weak self] in
            guard let self else { return true }
            return self.shelf.transientCount > 0 || self.shelf.groupTaskActive || self.screenPin.activeCount > 0 ||
                self.screenPin.isCapturing || LANShareServer.shared.isActive
        }
        shelf.clipboardManager = clipboard
        shelf.aiQuotaManager = aiQuota
        shelf.onOpenAIQuotaSettings = { [weak self] in
            self?.aiQuota.onOpenSettings?()
        }
        shelf.onRequestScreenshot = { [weak self] in
            self?.screenPin.startInteractiveCapture()
        }
        shelf.processor.onPinImage = { [weak self] url in
            self?.screenPin.pinFile(url)
        }
        clipboard.onPinImage = { [weak self] image, _ in
            // A clipboard asset can be evicted while a pin or shelf export is still open.
            self?.screenPin.pinImage(image)
        }
        clipboard.onCollectToShelf = { [weak self] urls in
            self?.shelf.addFiles(urls, showShelf: true)
        }
        clipboard.onToggleNotchClipboard = { [weak self] in
            self?.shelf.toggleClipboardTab()
        }
        clipboard.onShowNotchClipboard = { [weak self] in
            self?.shelf.showClipboardTab()
        }
        clipboard.onHideNotchClipboard = { [weak self] in
            self?.shelf.hideClipboardTab()
        }
    }
    private func syncShelfModuleFlags() {
        screenPin.shelfEnabled = modules.contains(.shelf)
        shelf.setModuleFlags(
            filesEnabled: modules.contains(.shelf),
            clipboardEnabled: modules.contains(.clipboard),
            aiQuotaEnabled: modules.contains(.aiQuota),
            screenPinEnabled: modules.contains(.pin),
            screenPinHotkey: screenPin.hotkey.displayString,
            clipboardHotkey: clipboard.hotkey.displayString
        )
    }
    func begin() {
        live = true
        let base = diagnosticStorage ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        shelf.connectGroups(to: screenPin, directory: base.appendingPathComponent("MacToolkit/MaterialGroups", isDirectory: true))
        shelf.processor.startCacheMaintenance()
        if !defaults.bool(forKey: "login.initialized") {
            if login || approval {
                defaults.set(true, forKey: "login.initialized")
            } else {
                changeLogin(true)
            }
        }
        watching = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.checkLegacy()
            }
        }
        legacy = legacyRunning()
        syncShelfModuleFlags()
        // One shelf sync suffices at startup. No flags or hotkeys change between modules.
        screenPin.setEnabled(modules.contains(.pin))
        clipboard.setEnabled(modules.contains(.clipboard))
        aiQuota.setEnabled(modules.contains(.aiQuota))
        voiceOrb.setEnabled(modules.contains(.voiceOrb))
        shelf.setEnabled(!modules.isDisjoint(with: [.shelf, .clipboard, .aiQuota]))
        duo.start(enabled: modules.contains(.duo), permission: canCapture)
        apply(.scroll)
        apply(.keys)
    }
    func stop() {
        if let diagnosticStorage {
            clipboard.store.flush()
            try? FileManager.default.removeItem(at: diagnosticStorage)
        }
        guard live else { return }
        live = false
        watching = nil
        duo.stop()
        shelf.snapshotGroupLayouts()
        shelf.processor.stop()
        shelf.stop()
        screenPin.stop()
        shelf.cleanUpGroupsOnQuit()
        clipboard.stop()
        aiQuota.stop()
        voiceOrb.stop()
        GlobalHotkeyCenter.shared.unregisterAll()
        keys.stop()
        scroll.stop()
    }
    func checkAccess() {
        let post = AXIsProcessTrusted() || CGPreflightPostEventAccess()
        let listen = CGPreflightListenEventAccess()
        let capture = CGPreflightScreenCaptureAccess()
        let paste = NSPasteboard.general.accessBehavior
        if canPost != post { canPost = post }
        if canListen != listen { canListen = listen }
        if canCapture != capture { canCapture = capture }
        if pasteAccess != paste { pasteAccess = paste }
        if !guidance.isEmpty && !needsPost && !needsListen { guidance = "" }
    }
    private func legacyRunning() -> Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: Self.legacyID).contains { !$0.isTerminated }
    }
    private func checkLegacy() {
        guard live else { return }
        let now = legacyRunning()
        if now != legacy { legacy = now; apply(.keys) }
    }
    func refresh() {
        guard live else { return }
        checkLegacy()
        scroll.refresh()
        if !legacy { keys.refresh() }
        checkAccess()
        duo.configure(enabled: modules.contains(.duo), permission: canCapture)
        voiceOrb.refresh()
        readLogin()
    }
    func apply(_ item: Pane) {
        guard live else { return }
        let enabled = modules.contains(item)
        switch item {
        case .duo: duo.configure(enabled: enabled, permission: canCapture)
        case .scroll: scroll.configure(enabled: enabled, mouseNatural: mouseNatural, trackpadNatural: padNatural)
        case .keys: keys.setEnabled(enabled && !legacy)
        case .shelf:
            syncShelfModuleFlags()
            shelf.setEnabled(modules.contains(.shelf) || modules.contains(.clipboard) || modules.contains(.aiQuota))
        case .pin:
            screenPin.setEnabled(enabled)
            syncShelfModuleFlags()
        case .clipboard:
            clipboard.setEnabled(enabled)
            syncShelfModuleFlags()
            shelf.setEnabled(modules.contains(.shelf) || modules.contains(.clipboard) || modules.contains(.aiQuota))
        case .aiQuota:
            aiQuota.setEnabled(enabled)
            syncShelfModuleFlags()
            shelf.setEnabled(modules.contains(.shelf) || modules.contains(.clipboard) || modules.contains(.aiQuota))
        case .voiceOrb:
            voiceOrb.setEnabled(enabled)
        case .home, .permissions: break
        }
    }
    func toggle(_ pane: Pane) -> Binding<Bool> {
        Binding(get: { self.modules.contains(pane) }, set: { value in
            if value { self.modules.insert(pane) } else { self.modules.remove(pane) }
            self.defaults.set(value, forKey: pane.pref)
            self.apply(pane)
        })
    }
    func direction(mouse: Bool) -> Binding<Bool> {
        Binding(get: { mouse ? self.mouseNatural : self.padNatural }, set: { value in
            if mouse { self.mouseNatural = value } else { self.padNatural = value }
            self.defaults.set(value, forKey: mouse ? "mouse.natural" : "pad.natural")
            self.apply(.scroll)
        })
    }
    func running(_ pane: Pane) -> Bool {
        guard modules.contains(pane) else { return false }
        switch pane {
        case .scroll: return scroll.isRunning
        case .keys: return keys.isRunning && !legacy
        case .shelf: return true
        case .pin: return screenPin.hotkeyRegistered
        case .clipboard: return clipboard.hotkeyRegistered
        case .duo: return canCapture && (duo.hasSensor || duo.lidOnly) && duo.hasScreen && duo.error.isEmpty
        case .aiQuota: return true
        case .voiceOrb: return canPost && voiceOrb.config != nil
        default: return false
        }
    }
    func status(_ pane: Pane, short: Bool = false) -> String {
        guard modules.contains(pane) else { return "已关闭" }
        switch pane {
        case .scroll:
            if short && scroll.status.contains("Mos") { return "等待 Mos 停止反转" }
            if short && scroll.isRunning { return "已开启" }
            if !canPost && !scroll.isRunning && !scroll.status.contains("Mos") { return "等待系统授权" }
            return scroll.status
        case .keys:
            if legacy { return short ? "等待旧版退出" : "「右 Option 转发」仍在运行，退出旧版后自动接管。" }
            if !canPost && !keys.isRunning { return "等待系统授权" }
            return keys.status
        case .shelf: return shelf.count == 0 ? "已开启" : "已暂存 \(shelf.count) 项"
        case .pin:
            if !screenPin.hotkeyRegistered {
                return short ? "快捷键冲突" : "快捷键 \(screenPin.hotkey.displayString) 注册失败，请更换其他组合"
            }
            if short { return screenPin.activeCount == 0 ? "已开启" : "\(screenPin.activeCount) 张贴图" }
            return screenPin.activeCount == 0 ? "快捷键 \(screenPin.hotkey.displayString) 截图贴图" : "当前悬浮 \(screenPin.activeCount) 张贴图"
        case .clipboard:
            if !clipboard.hotkeyRegistered {
                return short ? "快捷键冲突" : "快捷键 \(clipboard.hotkey.displayString) 注册失败，请更换其他组合"
            }
            if short { return clipboard.items.isEmpty ? "已开启" : "\(clipboard.items.count) 条记录" }
            return "快捷键 \(clipboard.hotkey.displayString) 呼出，已记录 \(clipboard.items.count) 条"
        case .duo:
            if !canCapture { return "等待录屏权限" }
            if !duo.hasScreen { return "等待内建屏" }
            if !duo.error.isEmpty { return short ? "暂时不可用" : duo.error }
            if duo.lidOnly { return "兼容模式：仅在开盖解锁后播放" }
            if !duo.hasSensor { return "未检测到转轴传感器" }
            return "已开启"
        case .aiQuota:
            return aiQuota.statusSummary
        case .voiceOrb:
            return voiceOrb.statusText
        case .home, .permissions: return ""
        }
    }
    var needsPost: Bool {
        !canPost && (modules.contains(.scroll) || modules.contains(.clipboard) || modules.contains(.voiceOrb) ||
            (modules.contains(.keys) && !legacy && keys.rules.contains(where: \.enabled)))
    }
    var needsListen: Bool { modules.contains(.keys) && canPost && !legacy && !canListen && keys.status.contains("输入监控") }

    func authorize(input: Bool) {
        let allowed = input ? CGRequestListenEventAccess() : CGRequestPostEventAccess()
        if !allowed {
            let anchor = input ? "Privacy_ListenEvent" : "Privacy_Accessibility"
            guidance = "请允许「Mac 工具集」。如果系统提示重新打开，请退出后再启动。"
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
                NSWorkspace.shared.open(url)
            }
        }
        refresh()
    }
    func readLogin() {
        let value = SMAppService.mainApp.status
        let changed = login != (value == .enabled) || approval != (value == .requiresApproval)
        if login != (value == .enabled) { login = value == .enabled }
        if approval != (value == .requiresApproval) { approval = value == .requiresApproval }
        if approval && loginHint.isEmpty { loginHint = "请在系统设置的「登录项与扩展」中允许 Mac 工具集。" }
        else if !approval && changed { loginHint = "" }
    }
    func changeLogin(_ on: Bool) {
        loginHint = ""
        do {
            if on { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            defaults.set(true, forKey: "login.initialized")
        } catch {
            readLogin()
            if approval || login == on {
                defaults.set(true, forKey: "login.initialized")
            } else {
                let action = on ? "开启" : "关闭"
                loginHint = "无法\(action)登录项。请从「应用程序」打开 Mac 工具集，并检查系统设置中的「登录项与扩展」。"
                NSLog("Login item change failed: %@", error as NSError)
            }
            return
        }
        readLogin()
    }
}

@MainActor
final class IsletApp: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    var model: IsletModel!
    private var statusItem: NSStatusItem?
    private var settings: NSWindow?
    private var testing = false
    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        testing = args.contains("--inspect-ui")
        if !testing { migratePreferences() }
        model = IsletModel(diagnostics: testing)
        model.previewAction = { [weak self] in self?.model.shelf.preview() }
        model.aiQuota.onOpenSettings = { [weak self] in self?.open(.aiQuota) }
        model.voiceOrb.onRequestSettings = { [weak self] in self?.open(.voiceOrb) }
        model.editRule = { [weak self] rule in
            guard let self, let window = self.settings else { return }
            KeyRulesView.presentEditor(for: rule, engine: self.model.keys, in: window)
        }
        if testing { inspect(); return }
        let first = !UserDefaults.standard.bool(forKey: "launched")
        configureMenu()
        model.begin()
        model.updates.start(model)
        if args.contains("--simulate-dynamic-island") {
            let coordinator = DynamicIslandCoordinator.shared
            coordinator.cutoutMode = .dynamicIsland
            coordinator.injectDemoQuota = true
            coordinator.simulatedState = .live
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                coordinator.showSimulationHUD {
                    self?.model.shelf.showClipboardTab()
                }
            }
        } else if model.missingPermissions > 0 || args.contains("--permissions") {
            UserDefaults.standard.set(true, forKey: "launched")
            open(.permissions)
        } else if args.contains("--voice-orb") {
            open(.voiceOrb)
        } else if args.contains("--shelf-settings") {
            open(.shelf)
        } else if first || args.contains("--settings") {
            UserDefaults.standard.set(true, forKey: "launched")
            open(.home)
        }
    }
    // Copy only this utility's preferences, once. Login items and privacy consent
    // belong to macOS and are deliberately excluded.
    private func migratePreferences() {
        let prefs = UserDefaults.standard
        guard !prefs.bool(forKey:"migrated.fromIslet") else { return }
        if let prior = prefs.persistentDomain(forName:"local.chen.islet") {
            for key in ["mouse.natural", "pad.natural", "scroll.enabled", "shelf.enabled",
                        "keys.enabled", "keyboard.rules.v1", "NSWindow Frame IsletSettings"] {
                if let value = prior[key], prefs.object(forKey:key) == nil { prefs.set(value,forKey:key) }
            }
        }
        prefs.set(true,forKey:"migrated.fromIslet")
    }
    private func configureMenu() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem = item
        if let button = item.button {
            button.image = Self.toolboxTemplate()
            button.setAccessibilityLabel("Mac 工具集")
            button.toolTip = "Mac 工具集"
        }
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
    }
    private static func toolboxTemplate() -> NSImage {
        guard let url = Bundle.main.url(forResource: "Case", withExtension: "svg"),
              let source = NSImage(contentsOf: url) else {
            return NSImage(systemSymbolName: "briefcase.fill", accessibilityDescription: "Mac 工具集") ?? NSImage()
        }
        let targetSize = NSSize(width: 19, height: 18)
        // Case.svg 的可见图形占画布约 66% × 60%，居中绘制约 15.6 × 14.1 点。
        let side: CGFloat = 23.70375
        let cropped = NSImage(size: targetSize, flipped: false) { bounds in
            source.draw(
                in: NSRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2,
                           width: side, height: side),
                from: .zero,
                operation: .sourceOver,
                fraction: 1.0
            )
            return true
        }
        cropped.isTemplate = true
        return cropped
    }
    private static var menuBadgeCache: [String: NSImage] = [:]

    private static func renderCroppedSymbol(symbol: String, tint: NSColor) -> (cgImage: CGImage, normDX: CGFloat, normDY: CGFloat)? {
        guard let sym = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 64, weight: .semibold)) else {
            return nil
        }
        let sw = max(1, Int(ceil(sym.size.width * 2)))
        let sh = max(1, Int(ceil(sym.size.height * 2)))
        guard let symRep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: sw, pixelsHigh: sh,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else {
            return nil
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: symRep)
        let symRect = NSRect(x: 0, y: 0, width: sw, height: sh)
        sym.draw(in: symRect)
        tint.set()
        symRect.fill(using: .sourceAtop)
        NSGraphicsContext.restoreGraphicsState()

        var minX = sw, maxX = -1, minY = sh, maxY = -1
        var sumA: Double = 0, sumX: Double = 0, sumY: Double = 0
        if let basePtr = symRep.bitmapData {
            let bpr = symRep.bytesPerRow
            let spp = symRep.samplesPerPixel
            for y in 0..<sh {
                let row = basePtr + y * bpr
                for x in 0..<sw {
                    let a = Double(row[x * spp + 3]) / 255.0
                    if a > 0.08 {
                        if x < minX { minX = x }; if x > maxX { maxX = x }
                        if y < minY { minY = y }; if y > maxY { maxY = y }
                        sumA += a
                        sumX += a * (Double(x) + 0.5)
                        sumY += a * (Double(y) + 0.5)
                    }
                }
            }
        }
        guard let srcCG = symRep.cgImage, minX <= maxX, minY <= maxY, sumA > 0 else {
            return nil
        }
        let inkW = maxX - minX + 1
        let inkH = maxY - minY + 1
        guard let croppedCG = srcCG.cropping(to: CGRect(x: minX, y: minY, width: inkW, height: inkH)) else {
            return nil
        }
        let centroidX = CGFloat(sumX / sumA) - CGFloat(minX)
        let centroidY = CGFloat(sumY / sumA) - CGFloat(minY)
        let normDX = CGFloat(inkW) / 2.0 - centroidX
        let normDY = centroidY - CGFloat(inkH) / 2.0
        return (croppedCG, normDX, normDY)
    }

    static func menuTemplateIcon(symbol: String) -> NSImage {
        let key = "tpl_\(symbol)"
        if let cached = menuBadgeCache[key] { return cached }
        let px = 44
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else {
            return NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage()
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        if let rendered = renderCroppedSymbol(symbol: symbol, tint: .black) {
            let inkW = CGFloat(rendered.cgImage.width)
            let inkH = CGFloat(rendered.cgImage.height)
            let maxDim: CGFloat = 29.0
            let scale = min(maxDim / max(1, inkW), maxDim / max(1, inkH))
            let drawW = inkW * scale
            let drawH = inkH * scale
            let optX = max(-1.2, min(1.2, rendered.normDX * scale * 0.25))
            let optY = max(-1.2, min(1.2, rendered.normDY * scale * 0.25))
            let drawRect = NSRect(
                x: (CGFloat(px) - drawW) / 2.0 + optX,
                y: (CGFloat(px) - drawH) / 2.0 + optY,
                width: drawW,
                height: drawH
            )
            NSGraphicsContext.current?.cgContext.interpolationQuality = .high
            NSGraphicsContext.current?.cgContext.draw(rendered.cgImage, in: drawRect)
        }
        NSGraphicsContext.restoreGraphicsState()
        rep.size = NSSize(width: 22, height: 22)
        let image = NSImage(size: NSSize(width: 22, height: 22))
        image.addRepresentation(rep)
        image.isTemplate = true
        menuBadgeCache[key] = image
        return image
    }

    private static func menuSectionHeader(_ title: String) -> NSMenuItem {
        NSMenuItem.sectionHeader(title: title)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.minimumWidth = 264

        func markIconVisible(_ item: NSMenuItem) {
            if #available(macOS 27.0, *), item.responds(to: Selector(("setPreferredImageVisibility:"))) {
                item.setValue(1, forKey: "preferredImageVisibility")
            }
        }

        // Section 1: Direct-launch tools (no toggle switches).
        menu.addItem(Self.menuSectionHeader("常用工具"))

        let shelfEnabled = model.modules.contains(.shelf)
        let shelfCount = model.shelf.count
        let shelfItem = menu.addItem(withTitle: "暂存盘", action: #selector(openShelfFeature), keyEquivalent: "")
        shelfItem.target = self
        shelfItem.image = ToolkitIcons.menuBadgeImage(for: .shelf)
        markIconVisible(shelfItem)
        shelfItem.subtitle = shelfEnabled
            ? (shelfCount == 0 ? "展开文件暂存与批量处理" : "已暂存 \(shelfCount) 项 · 点击展开")
            : "未启用 · 点击前往设置"

        let pinEnabled = model.modules.contains(.pin)
        let pinItem = menu.addItem(withTitle: "截图贴图", action: #selector(openScreenPinFeature), keyEquivalent: "")
        pinItem.target = self
        pinItem.image = ToolkitIcons.menuBadgeImage(for: .pin)
        markIconVisible(pinItem)
        pinItem.subtitle = pinEnabled
            ? "区域或窗口截图悬浮 · \(model.screenPin.hotkey.displayString)"
            : "未启用 · 点击前往设置"

        let clipEnabled = model.modules.contains(.clipboard)
        let clipItem = menu.addItem(withTitle: "剪贴板历史", action: #selector(openClipboardFeature), keyEquivalent: "")
        clipItem.target = self
        clipItem.image = ToolkitIcons.menuBadgeImage(for: .clipboard)
        markIconVisible(clipItem)
        clipItem.subtitle = clipEnabled
            ? "共 \(model.clipboard.items.count) 条记录 · \(model.clipboard.hotkey.displayString)"
            : "未启用 · 点击前往设置"

        let quotaEnabled = model.modules.contains(.aiQuota)
        let quotaItem = menu.addItem(withTitle: "AI 额度", action: #selector(openSection(_:)), keyEquivalent: "")
        quotaItem.target = self
        quotaItem.tag = Pane.aiQuota.rawValue
        quotaItem.image = ToolkitIcons.menuBadgeImage(for: .aiQuota)
        markIconVisible(quotaItem)
        quotaItem.subtitle = quotaEnabled ? model.aiQuota.statusSummary : "未启用 · 点击前往设置"

        // Section 2: Quick access to background helper panes.
        menu.addItem(.separator())
        menu.addItem(Self.menuSectionHeader("辅助增强"))

        let scrollItem = menu.addItem(withTitle: "滚动方向", action: #selector(openSection(_:)), keyEquivalent: "")
        scrollItem.target = self
        scrollItem.tag = Pane.scroll.rawValue
        scrollItem.image = ToolkitIcons.menuBadgeImage(for: .scroll)
        markIconVisible(scrollItem)
        scrollItem.subtitle = model.status(.scroll, short: true)

        let keysItem = menu.addItem(withTitle: "按键映射", action: #selector(openSection(_:)), keyEquivalent: "")
        keysItem.target = self
        keysItem.tag = Pane.keys.rawValue
        keysItem.image = ToolkitIcons.menuBadgeImage(for: .keys)
        markIconVisible(keysItem)
        keysItem.subtitle = model.status(.keys, short: true)

        let duoItem = menu.addItem(withTitle: Pane.duo.title, action: #selector(openSection(_:)), keyEquivalent: "")
        duoItem.target = self
        duoItem.tag = Pane.duo.rawValue
        duoItem.image = ToolkitIcons.menuBadgeImage(for: .duo)
        markIconVisible(duoItem)
        duoItem.subtitle = model.status(.duo, short: true)

        let voiceItem = menu.addItem(withTitle: Pane.voiceOrb.title, action: #selector(openSection(_:)), keyEquivalent: "")
        voiceItem.target = self
        voiceItem.tag = Pane.voiceOrb.rawValue
        voiceItem.image = ToolkitIcons.menuBadgeImage(for: .voiceOrb)
        markIconVisible(voiceItem)
        voiceItem.subtitle = model.status(.voiceOrb, short: true)

        // Section 3: Updates, Settings, Quit.
        menu.addItem(.separator())
        if let ver = model.updates.availableVersion {
            let updateItem = menu.addItem(withTitle: "有新版本可用…", action: #selector(openGeneral), keyEquivalent: "")
            updateItem.target = self
            updateItem.image = Self.menuTemplateIcon(symbol: "arrow.down.circle.fill")
            markIconVisible(updateItem)
            updateItem.subtitle = "版本 \(ver)"
        }
        let permissions = menu.addItem(withTitle: "权限管理…", action: #selector(openSection(_:)), keyEquivalent: "")
        permissions.target = self
        permissions.tag = Pane.permissions.rawValue
        permissions.image = Self.menuTemplateIcon(symbol: "lock.shield")
        markIconVisible(permissions)
        let missing = model.missingPermissions
        if missing > 0 { permissions.subtitle = "有 \(missing) 项待处理" }
        let settingsItem = menu.addItem(withTitle: "设置…", action: #selector(openGeneral), keyEquivalent: ",")
        settingsItem.target = self
        settingsItem.image = Self.menuTemplateIcon(symbol: "gearshape")
        markIconVisible(settingsItem)

        menu.addItem(.separator())
        let quitItem = menu.addItem(withTitle: "退出 Mac 工具集", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quitItem.target = NSApp
        quitItem.image = Self.menuTemplateIcon(symbol: "power")
        markIconVisible(quitItem)
    }

    @objc private func openShelfFeature() {
        guard model.modules.contains(.shelf) else { open(.shelf); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.model.shelf.showFilesTab()
        }
    }

    @objc private func openScreenPinFeature() {
        guard model.modules.contains(.pin) else { open(.pin); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            self?.model.screenPin.startInteractiveCapture()
        }
    }

    @objc private func openClipboardFeature() {
        guard model.modules.contains(.clipboard) else { open(.clipboard); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.model.clipboard.showPopup()
        }
    }

    @objc private func openSection(_ sender: NSMenuItem) {
        if let pane = Pane(rawValue: sender.tag) { open(pane) }
    }

    @objc private func openGeneral() { open(.home) }

    func open(_ section: Pane) {
        if let sheet = settings?.attachedSheet {
            NSApp.activate(ignoringOtherApps: true)
            sheet.makeKeyAndOrderFront(nil)
            return
        }
        model.navigate(section)
        if settings == nil {
            let host = NSHostingController(rootView: SettingsRoot(m: model))
            // Keep the SwiftUI minimum active when the host installs its toolbar and restores the frame.
            host.sizingOptions = [.minSize]
            host.safeAreaRegions = []
            let window = ToolkitSettingsWindow(contentRect: NSRect(x:0, y:0, width:740, height:670),
                styleMask:[.titled, .closable, .miniaturizable, .fullSizeContentView, .resizable],
                backing: .buffered, defer:false)
            window.title = ""
            window.toolbarStyle = .unified
            window.titlebarSeparatorStyle = .none
            window.titlebarAppearsTransparent = true
            window.isOpaque = true
            window.backgroundColor = .windowBackgroundColor
            window.isMovableByWindowBackground = false
            window.isReleasedWhenClosed = false
            window.contentViewController = host
            window.setContentSize(NSSize(width:740, height:670))
            window.center()
            if !testing {
                window.setFrameAutosaveName("IsletSettings")
                if window.frame.size == NSSize(width:740,height:625) {
                    var frame = window.frame
                    frame.origin.y -= 45
                    frame.size.height = 670
                    window.setFrame(frame,display:false)
                }
            }
            window.initialFirstResponder = host.view
            window.delegate = self
            settings = window
        }
        NSApp.activate(ignoringOtherApps: true)
        settings?.makeKeyAndOrderFront(nil)
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if model != nil { open(model.pane) }
        return true
    }
    func windowDidBecomeKey(_ note: Notification) {
        guard !testing, let w=note.object as? NSWindow, w === settings else { return }
        model.refresh()
    }
    func windowWillClose(_ note: Notification) {
        guard let w = note.object as? NSWindow, w === settings else { return }
        settings = nil
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ notification: Notification) {
        model?.stop()
        if let item = statusItem { NSStatusBar.system.removeStatusItem(item) }
    }
    private func inspect() {
        open(.home)
        guard let window = settings else { return }
        if CommandLine.arguments.contains("--dark") { window.appearance = NSAppearance(named:.darkAqua) }
        else { window.appearance = NSAppearance(named:.aqua) }
        #if ISLET_INSPECT
        if CommandLine.arguments.contains("--compare") {
            model.navigate(.scroll)
            if CommandLine.arguments.contains("--general") { model.goBack() }
            if let other = NSRunningApplication.runningApplications(withBundleIdentifier:"com.apple.systempreferences").first,
               let list = CGWindowListCopyWindowInfo(.optionOnScreenOnly,kCGNullWindowID) as? [[String:Any]],
               let match = list.first(where:{ $0[kCGWindowOwnerPID as String] as? Int32 == other.processIdentifier && $0[kCGWindowLayer as String] as? Int == 0 }),
               let pos = match[kCGWindowBounds as String] as? [String:CGFloat],
               let x=pos["X"],let y=pos["Y"],let w=pos["Width"],let screen=NSScreen.screens.first {
                let dest = CGRect(x:x+w+14+window.frame.width <= screen.visibleFrame.maxX ? x+w+14 : x-window.frame.width-14,y:screen.frame.maxY-y-window.frame.height,width:window.frame.width,height:window.frame.height)
                if NSScreen.screens.contains(where:{$0.visibleFrame.contains(dest)}) { window.setFrame(dest,display:true) }
            }
            DispatchQueue.main.asyncAfter(deadline:.now()+0.7) {
                print("COMPARE",window.windowNumber,window.frame,window.contentLayoutRect)
                for i in [NSWindow.ButtonType.closeButton,.miniaturizeButton,.zoomButton] {
                    if let b = window.standardWindowButton(i) {print("control",b.convert(b.bounds,to:nil))}
                }
                for item in window.toolbar?.items ?? [] { if let v = item.view {print("toolbar", item.itemIdentifier, v.convert(v.bounds,to:nil))} }
                fflush(stdout)
            }
            DispatchQueue.main.asyncAfter(deadline:.now()+3.5) {
                if let sys=NSRunningApplication.runningApplications(withBundleIdentifier:"com.apple.systempreferences").first {
                    NSApp.yieldActivation(to:sys)
                    sys.activate(options:[])
                } else {
                    NSApp.hide(nil)
                    NSApp.unhideWithoutActivation()
                }
            }
            DispatchQueue.main.asyncAfter(deadline:.now()+7.0) { NSApp.terminate(nil) }
            return
        }
        #endif
        for (i,pane) in Pane.allCases.enumerated() {
            DispatchQueue.main.asyncAfter(deadline:.now()+Double(i)*1.5+0.4) { [self] in
                model.navigate(pane)
                DispatchQueue.main.asyncAfter(deadline:.now()+0.55) {
                    print("VIEW",i,window.windowNumber)
                    fflush(stdout)
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+Double(Pane.allCases.count)*1.5+0.8) { NSApp.terminate(nil) }
    }
}

@main
struct IsletMain {
    @MainActor static func main() {
        let args = CommandLine.arguments
        if args.contains("--self-test") {
            let checks = [
                ("scroll", ScrollEngine.selfTest()),
                ("keys", KeyEngine.selfTest()),
                ("shelf", ShelfController.selfTest()),
                ("fileProcessor", FileProcessorCoordinator.selfTest()),
                ("screenPin", ScreenPinManager.selfTest()),
                ("clipboard", ClipboardManager.selfTest()),
                ("aiQuota", AIQuotaManager.selfTest()),
                ("duo", DuoMotion.selfTest()),
                ("dynamicIsland", DynamicIslandCoordinator.selfTest()),
                ("voiceOrb", VoiceOrbManager.selfTest())
            ]
            checks.forEach { print($0.0, $0.1 ? "PASS" : "FAILED") }
            exit(checks.allSatisfy { $0.1 } ? 0 : 1)
        }
        if args.contains("--duo-status") {
            _ = NSApplication.shared
            let enabled = UserDefaults.standard.bool(forKey: Pane.duo.pref)
            print("duo", enabled, "capture", CGPreflightScreenCaptureAccess(),
                  "display", DuoSession.builtIn != nil, "sensor", DuoHinge() != nil)
            return
        }
        if args.contains("--status") {
            let m = IsletModel(diagnostics: true)
            defer { m.stop() }
            print("login",m.login,"approval",m.approval,"post",m.canPost,"listen",m.canListen,"rules",m.keys.rules.count)
            return
        }
        let app = NSApplication.shared
        if !args.contains("--inspect-ui"), let id = Bundle.main.bundleIdentifier,
           let prior = NSRunningApplication.runningApplications(withBundleIdentifier:id)
                .first(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }) {
            let sem = DispatchSemaphore(value: 0)
            NSWorkspace.shared.openApplication(at: prior.bundleURL ?? Bundle.main.bundleURL, configuration: .init()) { _, _ in
                sem.signal()
            }
            _ = sem.wait(timeout: .now() + 1.0)
            return
        }
        app.setActivationPolicy(.accessory)
        let delegate = IsletApp()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

private final class ToolkitSettingsWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function]) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "w", attachedSheet == nil {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
