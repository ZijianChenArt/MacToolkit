import AppKit
import CoreGraphics
import IOKit.hid
import SwiftUI

@MainActor
final class KeyEngine: ObservableObject {
    @Published private(set) var rules: [KeyRule]
    @Published var status = "已关闭"
    @Published private(set) var isRunning = false
    private static let preferencesKey = "keyboard.rules.v1"
    private static let marker: Int64 = 0x4D4143524C593031
    private static let finalMarker = marker + 1
    private var enabled = false
    @Published private var recording = false
    var busyForUpdate: Bool { recording || output != nil || !clicks.isEmpty }
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var filtering = false
    private lazy var router = KeyRouting(rules: rules)
    private var devices: IOHIDManager?
    private var systemObservers: [NSObjectProtocol] = []
    private lazy var eventSource = CGEventSource(stateID: .privateState)
    private var output: (id: UUID, hold: Bool, release: [CGEvent])?
    private var releaseTask: DispatchWorkItem?
    private var clickTask: DispatchWorkItem?
    private var clicks: [KeyRule] = []
    private var pendingConfirmation = false

    init() {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: Self.preferencesKey),
           let stored = try? JSONDecoder().decode([KeyRule].self, from: data) {
            rules = stored
        } else {
            let legacy = defaults.persistentDomain(forName: "local.codex.right-option-relay") ?? [:]
            rules = [.legacy(legacy)]
        }
    }

    func save(_ rule: KeyRule) {
        guard !rules.contains(where: { $0.id != rule.id && $0.trigger.overlaps(rule.trigger) }) else { return }
        if let i = rules.firstIndex(where: { $0.id == rule.id }) {
            rules[i] = rule
        } else {
            rules.append(rule)
        }
        persist()
    }

    func remove(_ id: UUID) {
        rules.removeAll { $0.id == id }
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(rules) {
            UserDefaults.standard.set(data, forKey: Self.preferencesKey)
        }
        reset()
        refresh()
    }

    func setRecording(_ value: Bool) {
        recording = value
        reset()
        if enabled {
            if value { status = "录入期间暂停转发" }
            else { refresh() }
        }
    }

    func setEnabled(_ enabled: Bool) {
        self.enabled = enabled
        if enabled, UserDefaults.standard.data(forKey: Self.preferencesKey) == nil,
           let data = try? JSONEncoder().encode(rules) {
            UserDefaults.standard.set(data, forKey: Self.preferencesKey)
        }
        refresh()
    }

    private var idleStatus: String {
        guard isRunning else { return enabled ? "等待启动" : "已关闭" }
        if !filtering { return "仅监听，原快捷键也会传给当前应用" }
        return "已启用 \(rules.count(where: \.enabled)) 条规则"
    }

    func refresh() {
        guard enabled else { stop(); return }
        guard rules.contains(where: \.enabled) else {
            uninstall()
            status = "请添加或开启一条映射规则"
            return
        }
        guard CGPreflightPostEventAccess() else {
            uninstall()
            status = "需要允许发送按键"
            return
        }
        if let tap, CGEvent.tapIsEnabled(tap: tap), filtering {
            if !recording && output == nil {
                let message = idleStatus
                if status != message { status = message }
            }
            observeRemoval()
            return
        }
        uninstall()
        filtering = install(.defaultTap)
        guard filtering || (CGPreflightListenEventAccess() && install(.listenOnly)) else {
            status = "监听未启动，请检查输入监控权限"
            return
        }
        isRunning = true
        status = recording ? "录入期间暂停转发" : idleStatus
        observeRemoval()
        let center = NSWorkspace.shared.notificationCenter
        for notice in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification,
                       NSWorkspace.screensDidSleepNotification] {
            systemObservers.append(center.addObserver(forName: notice, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reset() }
            })
        }
    }

    // Subscribe to removal only, without opening devices or reading their input.
    private func observeRemoval() {
        if !rules.contains(where: { $0.enabled && $0.mode == .hold }) {
            stopObservingRemoval()
            return
        }
        guard devices == nil else { return }
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, 0)
        IOHIDManagerSetDeviceMatching(manager, nil)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { context, _, _, _ in
            guard let context else { return }
            let engine = Unmanaged<KeyEngine>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated {
                if engine.output?.hold == true {
                    engine.reset()
                    engine.status = "设备已断开，已释放按键"
                }
            }
        }, Unmanaged.passUnretained(self).toOpaque())
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        devices = manager
    }

    private func stopObservingRemoval() {
        if let devices {
            IOHIDManagerUnscheduleFromRunLoop(devices, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
            IOHIDManagerRegisterDeviceRemovalCallback(devices, nil, nil)
        }
        devices = nil
    }

    isolated deinit {
        uninstall()
    }

    private func install(_ option: CGEventTapOptions) -> Bool {
        let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        let mask = types.reduce(CGEventMask(0)) { $0 | CGEventMask(1) << $1.rawValue }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                          options: option, eventsOfInterest: mask, callback: { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            let engine = Unmanaged<KeyEngine>.fromOpaque(context).takeUnretainedValue()
            let consumed = MainActor.assumeIsolated { engine.receive(type, event) }
            return consumed ? nil : Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        guard let runSource = CFMachPortCreateRunLoopSource(nil, port, 0) else {
            CFMachPortInvalidate(port)
            return false
        }
        tap = port
        source = runSource
        CFRunLoopAddSource(CFRunLoopGetMain(), runSource, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        guard CGEvent.tapIsEnabled(tap: port) else {
            uninstall()
            return false
        }
        return true
    }

    func stop() {
        enabled = false
        uninstall()
        if status != "已关闭" { status = "已关闭" }
    }

    private func uninstall() {
        reset()
        stopObservingRemoval()
        for observer in systemObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        systemObservers.removeAll()
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        source = nil
        tap = nil
        filtering = false
        if isRunning { isRunning = false }
    }

    private func reset() {
        clickTask?.cancel()
        clickTask = nil
        clicks.removeAll()
        release()
        pendingConfirmation = false
        router = KeyRouting(rules: rules)
    }

    private static var dragging: Bool {
        CGEventSource.buttonState(.combinedSessionState, button: .left) ||
            CGEventSource.buttonState(.combinedSessionState, button: .right)
    }

    private func receive(_ type: CGEventType, _ event: CGEvent) -> Bool {
        guard isRunning else { return false }
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            guard let current = tap else { return false }
            let isTimeout = type == .tapDisabledByTimeout
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isRunning, self.tap === current else { return }
                if isTimeout {
                    // A key-up may have been lost while the tap was disabled.
                    self.reset()
                    CGEvent.tapEnable(tap: current, enable: true)
                    if !CGEvent.tapIsEnabled(tap: current) {
                        self.refresh()
                    }
                } else {
                    self.uninstall()
                    self.status = "系统中断了监听，请重新开启"
                }
            }
            return false
        }
        let marker = event.getIntegerValueField(.eventSourceUserData)
        if marker == Self.marker { pendingConfirmation = true; return false }
        if marker == Self.finalMarker {
            if pendingConfirmation && output == nil && !recording {
                status = filtering ? "系统已收到按键" : idleStatus
            }
            pendingConfirmation = false
            return false
        }
        guard !recording else { return false }
        let input = RelayInput(event)
        let result = router.read(input, dragging: Self.dragging)
        for action in result.actions {
            switch action {
            case .click(let rule):
                if clicks.count < 16 {
                    clicks.append(rule)
                    scheduleClick(after: rule.trigger.key == nil || input.modifiersCleared ? 0.025 : 0.18)
                }
            case .hold(let rule):
                if output?.hold != true {
                    release()
                    send(rule)
                }
            case .release(let id):
                if output?.id == id { release() }
            case .ambiguous:
                status = "无法区分左右键，请给外设另设组合"
            }
        }
        if type == .flagsChanged && input.modifiersCleared, !clicks.isEmpty {
            clickTask?.cancel()
            clickTask = nil
            scheduleClick(after: 0.025)
        }
        return filtering && result.consume
    }

    private func scheduleClick(after delay: TimeInterval, attempts: Int = 10) {
        guard clickTask == nil, !clicks.isEmpty else { return }
        let task = DispatchWorkItem { [weak self] in
            guard let self, self.isRunning, !self.recording, !self.clicks.isEmpty else { return }
            self.clickTask = nil
            if Self.dragging || self.output?.hold == true {
                self.clicks.removeAll()
                return
            }
            if self.output != nil {
                self.scheduleClick(after: 0.025, attempts: attempts)
                return
            }
            if CGEventSource.flagsState(.hidSystemState).rawValue & RelayModifier.sharedFlags != 0 {
                if attempts > 0 {
                    self.scheduleClick(after: 0.08, attempts: attempts - 1)
                } else {
                    self.clicks.removeAll()
                    self.status = "修饰键仍按住，已跳过本次转发"
                }
                return
            }
            let next = self.clicks.removeFirst()
            self.send(next)
            self.scheduleClick(after: 0.115)
        }
        clickTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: task)
    }

    private func send(_ rule: KeyRule) {
        guard CGPreflightPostEventAccess() else {
            DispatchQueue.main.async { [weak self] in self?.refresh() }
            return
        }
        let sequence = rule.command.outputSequence()
        let downs = sequence.press.compactMap { $0.makeEvent(source: eventSource, marker: Self.marker) }
        let ups = sequence.release.enumerated().compactMap { index, event in
            event.makeEvent(source: eventSource, marker: index == sequence.release.count - 1 ? Self.finalMarker : Self.marker)
        }
        guard !downs.isEmpty, !ups.isEmpty, downs.count == sequence.press.count, ups.count == sequence.release.count else {
            status = "无法生成发送键，请重新录入"
            return
        }
        let held = rule.mode == .hold
        output = (rule.id, held, ups)
        for event in downs { event.post(tap: .cghidEventTap) }
        status = held ? "正在按住 \(rule.command.display)" : "已发送 \(rule.command.display)"
        let task = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if held {
                self.reset()
                self.status = "未收到松开信号，已自动释放"
            } else {
                self.release()
            }
        }
        releaseTask = task
        // Safety net for software buttons which never send their release.
        DispatchQueue.main.asyncAfter(deadline: .now() + (held ? 300 : 0.09), execute: task)
    }

    private func release() {
        releaseTask?.cancel()
        releaseTask = nil
        guard let old = output else { return }
        output = nil
        for event in old.release { event.post(tap: .cghidEventTap) }
        if old.hold { status = idleStatus }
    }

    static func selfTest() -> Bool {
        let trigger = RelayShortcut(modifiers: [.leftControl, .leftShift, .leftCommand])
        guard let data = try? JSONEncoder().encode(trigger) else { return false }
        let old = KeyRule.legacy(["relay.trigger.v2": data])
        return old.trigger == trigger && old.command == .command && old.mode == .click &&
            ShortcutRecording.selfTest() && KeyRouting.selfTest() && GlobalHotkeyCenter.selfTest()
    }
}
