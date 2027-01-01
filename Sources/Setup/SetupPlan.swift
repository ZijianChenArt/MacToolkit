import AppKit

/// Keep a durable distinction between an upgrade (many original defaults
/// were never written to disk) and an interrupted clean first launch.
enum SetupPreferences {
    static let finishedKey = "setup.completed.v1"
    static let oldDefaults: Set<Pane> = [.shelf, .pin, .clipboard, .keys, .scroll, .voiceOrb, .aiQuota, .display]

    @discardableResult
    static func prepare(_ defaults: UserDefaults, domain: String) -> Bool {
        let prior = defaults.persistentDomain(forName: domain) ?? [:]
        if let completed = prior[finishedKey] as? Bool { return !completed }
        let upgrade = prior["launched"] != nil || prior["login.initialized"] != nil ||
            Pane.modules.contains { prior[$0.pref] != nil }
        for pane in Pane.modules where prior[pane.pref] == nil {
            defaults.set(upgrade && oldDefaults.contains(pane), forKey: pane.pref)
        }
        if prior["SUEnableAutomaticChecks"] == nil { defaults.set(upgrade, forKey: "SUEnableAutomaticChecks") }
        if !upgrade {
            defaults.set(false, forKey: "SUAutomaticallyUpdate")
            defaults.set([String](), forKey: "aiQuota.enabledProviders")
        }
        defaults.set(upgrade, forKey: finishedKey)
        return !upgrade
    }

    static func complete(_ defaults: UserDefaults) {
        defaults.set(true, forKey: finishedKey)
        defaults.set(true, forKey: "launched")
    }

    static func selfTest() -> Bool {
        let domain = "local.chen.mactoolkit.setup-test." + UUID().uuidString
        guard let prefs = UserDefaults(suiteName: domain) else { return false }
        defer { prefs.removePersistentDomain(forName: domain) }
        func enabled() -> Set<Pane> { Set(Pane.modules.filter { prefs.bool(forKey: $0.pref) }) }
        guard prepare(prefs, domain: domain), enabled().isEmpty,
              !prefs.bool(forKey: "SUEnableAutomaticChecks"), !prefs.bool(forKey: "SUAutomaticallyUpdate"),
              prefs.stringArray(forKey: "aiQuota.enabledProviders") == [],
              prepare(prefs, domain: domain) else { return false }
        complete(prefs)
        guard !prepare(prefs, domain: domain), enabled().isEmpty else { return false }
        prefs.removePersistentDomain(forName: domain)
        prefs.set(true, forKey: "launched")
        prefs.set(false, forKey: Pane.voiceOrb.pref)
        prefs.set(true, forKey: Pane.duo.pref)
        prefs.set(false, forKey: "SUEnableAutomaticChecks")
        guard !prepare(prefs, domain: domain), enabled() == oldDefaults.subtracting([.voiceOrb]).union([.duo]),
              !prefs.bool(forKey: "SUEnableAutomaticChecks") else { return false }
        prefs.set(false, forKey: Pane.display.pref)
        let covered = SetupStep.allCases.flatMap(\.panes)
        return !prepare(prefs, domain: domain) && !enabled().contains(.display) &&
            covered.count == Pane.modules.count && Set(covered) == Set(Pane.modules)
    }
}

enum SetupStep: Int, CaseIterable {
    case welcome, tools, input, devices, background, review
    var panes: [Pane] {
        switch self {
        case .tools: return [.shelf, .pin, .clipboard]
        case .input: return [.voiceOrb, .keys]
        case .devices: return [.scroll, .display, .duo]
        case .background: return [.aiQuota]
        default: return []
        }
    }
    var title: String {
        switch self {
        case .welcome: return "欢迎使用 Mac 工具集"
        case .tools: return "文件与剪贴板"
        case .input: return "语音与快捷键"
        case .devices: return "输入与显示"
        case .background: return "额度与后台服务"
        case .review: return "确认你的选择"
        }
    }
    var symbol: String {
        switch self {
        case .tools: return "tray.full.fill"
        case .input: return "waveform"
        case .devices: return "desktopcomputer"
        case .background: return "gauge.with.dots.needle.50percent"
        case .review: return "checkmark.circle.fill"
        case .welcome: return "briefcase.fill"
        }
    }
}

extension Pane {
    var introduction: String {
        switch self {
        case .shelf: return "把文件拖到屏幕顶部，暂存、分组或批量处理。"
        case .pin: return "截取选区，贴在桌面上对照或标注。"
        case .clipboard: return "在本机保存复制过的文字、图片和文件，随时找回。"
        case .voiceOrb: return "在输入框旁显示话筒，点击即可触发听写快捷键。"
        case .keys: return "将键盘或外设的按键映射为另一个快捷键。"
        case .scroll: return "分别设置鼠标滚轮和触控板的上下滚动方向。"
        case .display: return "连接 TCL 32X3A 时调节机身亮度、色温和软件音量。"
        case .duo: return "跟随 MacBook 开合播放过渡动画，需要录屏权限。"
        case .aiQuota: return "使用本机已有的登录信息，定期查询所选平台的剩余额度。"
        default: return ""
        }
    }
}

/// No preference writes, background services or permissions while browsing.
struct SetupPlan {
    var modules: Set<Pane>
    var screenshot: HotkeySpec
    var clipboard: HotkeySpec
    var voice: VoiceOrbShortcutConfig?
    var providers: Set<AIProviderID>
    var login: Bool
    var automatic: Bool
    @MainActor init(_ model: IsletModel) {
        modules = model.modules
        screenshot = model.screenPin.hotkey
        clipboard = model.clipboard.hotkey
        voice = model.voiceOrb.config
        providers = model.aiQuota.enabledProviders
        login = model.login || model.approval
        automatic = model.updates.automatic
    }
    var conflict: Bool {
        modules.isSuperset(of: [.pin, .clipboard]) && screenshot == clipboard
    }
    func issue(_ step: SetupStep) -> String? {
        if step == .tools && conflict { return "请给截图和剪贴板分配不同的快捷键。" }
        if step == .input && modules.contains(.voiceOrb) && voice == nil { return "请选择或录入正在使用的听写快捷键。" }
        if step == .background && modules.contains(.aiQuota) && providers.isEmpty { return "请选择至少一个平台，或关闭 AI 额度。" }
        return nil
    }

    @MainActor func commit(to model: IsletModel) {
        guard SetupStep.allCases.allSatisfy({ issue($0) == nil }) else { return }
        let changed = model.modules.symmetricDifference(modules)
        for pane in changed where !modules.contains(pane) { model.toggle(pane).wrappedValue = false }
        if modules.contains(.voiceOrb), model.voiceOrb.config != voice { model.voiceOrb.config = voice }
        if modules.contains(.aiQuota) {
            for provider in AIProviderID.allCases {
                model.aiQuota.setProviderEnabled(provider, enabled: providers.contains(provider))
            }
        }
        let updatePin = modules.contains(.pin) && screenshot != model.screenPin.hotkey
        let updateClip = modules.contains(.clipboard) && clipboard != model.clipboard.hotkey
        if updatePin || updateClip {
            GlobalHotkeyCenter.shared.suspendAll()
            if updatePin { GlobalHotkeyCenter.shared.unregister(id: ScreenPinManager.hotkeyID) }
            if updateClip { GlobalHotkeyCenter.shared.unregister(id: ClipboardManager.hotkeyID) }
            if updatePin { model.screenPin.hotkey = screenshot }
            if updateClip { model.clipboard.hotkey = clipboard }
            GlobalHotkeyCenter.shared.resumeAll()
        }
        for pane in Pane.modules where changed.contains(pane) && modules.contains(pane) {
            model.toggle(pane).wrappedValue = true
        }
        if login != (model.login || model.approval) { model.changeLogin(login) }
        if automatic != model.updates.automatic { model.updates.setAutomatic(automatic) }
    }
}
