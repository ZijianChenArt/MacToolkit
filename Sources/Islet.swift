import AppKit
import SwiftUI
import Combine
import ServiceManagement

enum Pane: Int, CaseIterable, Identifiable {
    case home, scroll, shelf, keys
    var id: Int { rawValue }
    var title: String { ["通用", "滚动方向", "刘海暂存", "按键映射"][rawValue] }
    var symbol: String { ["slider.horizontal.3", "computermouse.fill", "tray.and.arrow.down.fill", "keyboard.fill"][rawValue] }
    var hue: Color { [.blue, .blue, .teal, .indigo][rawValue] }
    static var modules: [Pane] { [.scroll, .shelf, .keys] }
    var pref: String { ["general", "scroll.enabled", "shelf.enabled", "keys.enabled"][rawValue] }
}

@MainActor
final class IsletModel: ObservableObject {
    let scroll = ScrollEngine()
    let keys = KeyEngine()
    let shelf = ShelfController()
    let updates = ToolkitUpdates()
    var busyForUpdate: Bool { shelf.count > 0 || keys.busyForUpdate }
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
    init() {
        defaults.register(defaults: ["mouse.natural": false, "pad.natural": true,
            Pane.scroll.pref: true, Pane.shelf.pref: true, Pane.keys.pref: true])
        mouseNatural = defaults.bool(forKey: "mouse.natural")
        padNatural = defaults.bool(forKey: "pad.natural")
        modules = Set(Pane.modules.filter { self.defaults.bool(forKey: $0.pref) })
        for publisher in [scroll.objectWillChange, keys.objectWillChange, shelf.objectWillChange, updates.objectWillChange] {
            publisher.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &subscriptions)
        }
        checkAccess()
        readLogin()
    }
    func begin() {
        live = true
        if !defaults.bool(forKey: "login.initialized") {
            defaults.set(true, forKey: "login.initialized")
            if !login && !approval { changeLogin(true) }
        }
        watching = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
            DispatchQueue.main.async { self?.checkLegacy() }
        }
        legacy = legacyRunning()
        for item in Pane.modules { apply(item) }
    }
    func stop() {
        live = false
        watching = nil
        shelf.stop()
        keys.stop()
        scroll.stop()
    }
    func checkAccess() {
        canPost = CGPreflightPostEventAccess()
        canListen = CGPreflightListenEventAccess()
        if canPost && (canListen || keys.isRunning) { guidance = "" }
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
        readLogin()
    }
    func apply(_ item: Pane) {
        guard live else { return }
        let enabled = modules.contains(item)
        switch item {
        case .scroll: scroll.configure(enabled: enabled, mouseNatural: mouseNatural, trackpadNatural: padNatural)
        case .keys: keys.setEnabled(enabled && !legacy)
        case .shelf: shelf.setEnabled(enabled)
        case .home: break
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
        case .home: return ""
        }
    }
    var needsPost: Bool { !canPost && (!modules.isDisjoint(with: [.scroll,.keys])) }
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
        login = value == .enabled
        approval = value == .requiresApproval
        if approval { loginHint = "等待系统允许登录项" }
        else if login { loginHint = "" }
    }
    func changeLogin(_ on: Bool) {
        loginHint = ""
        do {
            if on { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } catch { loginHint = error.localizedDescription }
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
        model = IsletModel()
        model.previewAction = { [weak self] in self?.model.shelf.preview() }
        model.editRule = { [weak self] rule in
            guard let self, let window = self.settings else { return }
            KeyRulesView.presentEditor(for: rule, engine: self.model.keys, in: window)
        }
        if testing { inspect(); return }
        let first = !UserDefaults.standard.bool(forKey: "launched")
        configureMenu()
        model.begin()
        model.updates.start(model)
        if first || args.contains("--settings") {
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
        // The menu bar and app use the same single, monochrome silhouette.
        guard let url = Bundle.main.url(forResource: "Case", withExtension: "svg"),
              let icon = NSImage(contentsOf: url) else {
            return NSImage(systemSymbolName:"briefcase.fill", accessibilityDescription:"Mac 工具集") ?? NSImage()
        }
        icon.size = NSSize(width:24, height:24)
        icon.isTemplate = true
        return icon
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let sections = NSMenu()
        for pane in Pane.modules {
            let toggle = menu.addItem(withTitle: pane.title, action: #selector(toggleModule(_:)), keyEquivalent: "")
            toggle.target = self
            toggle.tag = pane.rawValue
            toggle.state = model.modules.contains(pane) ? .on : .off
            toggle.toolTip = model.status(pane)
            if toggle.state == .on && !model.running(pane) {
                toggle.subtitle = model.status(pane, short: true)
            }

            let section = sections.addItem(withTitle: pane.title + "…", action: #selector(openSection(_:)), keyEquivalent: "")
            section.target = self
            section.tag = pane.rawValue
        }
        menu.addItem(.separator())
        if model.modules.contains(.shelf) {
            let count = model.shelf.count
            let title = count == 0 ? "展开暂存区" : "展开暂存区（\(count) 项）"
            menu.addItem(withTitle: title, action: #selector(showShelf), keyEquivalent: "").target = self
        }
        menu.addItem(withTitle: "功能设置", action: nil, keyEquivalent: "").submenu = sections
        if model.updates.availableVersion != nil {
            menu.addItem(withTitle: "有新版本…", action: #selector(openGeneral), keyEquivalent: "").target = self
        }
        menu.addItem(withTitle: "设置…", action: #selector(openGeneral), keyEquivalent: ",").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出 Mac 工具集", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q").target = NSApp
    }

    @objc private func toggleModule(_ sender: NSMenuItem) {
        guard let pane = Pane(rawValue: sender.tag) else { return }
        model.toggle(pane).wrappedValue.toggle()
    }

    @objc private func openSection(_ sender: NSMenuItem) {
        if let pane = Pane(rawValue: sender.tag) { open(pane) }
    }

    @objc private func showShelf() { model.shelf.preview() }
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
            host.sizingOptions = []
            host.safeAreaRegions = []
            let window = NSWindow(contentRect: NSRect(x:0, y:0, width:740, height:630),
                styleMask:[.titled, .closable, .miniaturizable, .fullSizeContentView, .resizable],
                backing: .buffered, defer:false)
            window.title = "Mac 工具集"
            window.titleVisibility = .hidden
            let toolbar = NSToolbar(identifier:"IsletToolbar")
            toolbar.displayMode = .iconOnly
            toolbar.delegate = self
            window.toolbarStyle = .unified
            window.toolbar = toolbar
            window.titlebarSeparatorStyle = .none
            window.titlebarAppearsTransparent = true
            window.isOpaque = false
            window.backgroundColor = .clear
            window.isMovableByWindowBackground = false
            window.isReleasedWhenClosed = false
            window.contentViewController = host
            window.setContentSize(NSSize(width:740, height:630))
            window.minSize = NSSize(width:724,height:495)
            window.center()
            if !testing {
                window.setFrameAutosaveName("IsletSettings")
                if window.frame.size == NSSize(width:740,height:625) {
                    var frame = window.frame
                    frame.origin.y -= 5
                    frame.size.height = 630
                    window.setFrame(frame,display:false)
                }
            }
            window.initialFirstResponder = host.view
            window.delegate = self
            settings = window
        }
        NSApp.activate(ignoringOtherApps: true)
        settings?.makeKeyAndOrderFront(nil)
        settings?.makeFirstResponder(nil)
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
            DispatchQueue.main.asyncAfter(deadline:.now()+Double(i)*1.25+0.4) { [self] in
                model.navigate(pane)
                DispatchQueue.main.asyncAfter(deadline:.now()+0.67) {
                    print("VIEW",i,window.windowNumber)
                    fflush(stdout)
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+5.6) { NSApp.terminate(nil) }
    }
}

@main
struct IsletMain {
    @MainActor static func main() {
        let args = CommandLine.arguments
        if args.contains("--self-test") {
            let checks = [("scroll", ScrollEngine.selfTest()), ("keys", KeyEngine.selfTest()), ("shelf", ShelfController.selfTest())]
            checks.forEach { print($0.0, $0.1 ? "PASS" : "FAILED") }
            exit(checks.allSatisfy { $0.1 } ? 0 : 1)
        }
        if args.contains("--status") {
            let m = IsletModel()
            print("login",m.login,"approval",m.approval,"post",m.canPost,"listen",m.canListen,"rules",m.keys.rules.count)
            return
        }
        let app = NSApplication.shared
        if !args.contains("--inspect-ui"), let id = Bundle.main.bundleIdentifier,
           let prior = NSRunningApplication.runningApplications(withBundleIdentifier:id)
                .first(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }) {
            NSWorkspace.shared.openApplication(at: prior.bundleURL ?? Bundle.main.bundleURL, configuration: .init())
            return
        }
        app.setActivationPolicy(.accessory)
        let delegate = IsletApp()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

extension IsletApp: NSToolbarDelegate {
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.init("inset"), .init("history"), .flexibleSpace]
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }
    func toolbar(_ toolbar:NSToolbar, itemForItemIdentifier id:NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag:Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier:id)
        item.isBordered = false
        item.autovalidates = false
        item.isNavigational = true
        if id.rawValue == "inset" {
            let spacer = NSView(frame:NSRect(x:0,y:0,width:148,height:20))
            spacer.widthAnchor.constraint(equalToConstant:148).isActive = true
            item.view = spacer
        } else if id.rawValue == "history" {
            let v = NSHostingView(rootView:ToolbarNavigation(m:model))
            item.view = v
        } else { return nil }
        return item
    }
}
