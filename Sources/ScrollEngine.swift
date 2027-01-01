import AppKit
import ApplicationServices
import Combine
import IOKit

// Only vertical scroll-wheel events enter this filter. It never posts a new
// event, writes system preferences, or retains the events it handles.
@MainActor
final class ScrollEngine: ObservableObject {
    @Published private(set) var status = "已关闭滚动控制"
    var isRunning: Bool { tap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false }

    private var enabled = false
    private var mouseNatural = false
    private var trackpadNatural = true
    private var tap: CFMachPort?
    private var worker: WheelWorker?
    private var applications: NSKeyValueObservation?
    private var mos: MosPreferences?
    private var logitechPIDs = Set<Int64>()
    private var cachedSystemNatural = true
    private var swipeDirObserver: NSObjectProtocol?

    private func observeSystemDirection() {
        guard swipeDirObserver == nil else { return }
        swipeDirObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("AppleSwipeScrollDirection"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateSystemNatural()
            }
        }
    }

    func configure(enabled: Bool, mouseNatural: Bool, trackpadNatural: Bool) {
        self.mouseNatural = mouseNatural
        self.trackpadNatural = trackpadNatural
        guard enabled else { stop(); return }
        self.enabled = true
        observeSystemDirection()
        if applications == nil {
            // KVO also covers menu-bar-only apps, without polling for processes.
            applications = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
                DispatchQueue.main.async { [weak self] in self?.applicationsChanged() }
            }
        }
        refresh()
    }

    private func applicationsChanged() {
        guard enabled else { return }
        let wasOpen = mos != nil
        updateCompanions()
        if wasOpen != (mos != nil) { reconcile() }
    }

    private func updateCompanions() {
        var hasMos = false
        var drivers = Set<Int64>()
        for app in NSWorkspace.shared.runningApplications where !app.isTerminated {
            switch app.bundleIdentifier {
            case MosPreferences.bundleID:
                hasMos = true
            case "com.logi.cp-dev-mgr", "com.logitech.manager.daemon":
                if app.processIdentifier > 0 { drivers.insert(Int64(app.processIdentifier)) }
            default:
                continue
            }
        }
        if logitechPIDs != drivers {
            logitechPIDs = drivers
            worker?.configure(wheelSettings)
        }
        if !hasMos {
            mos = nil
        } else if mos == nil {
            mos = MosPreferences { [weak self] in self?.refresh() }
        }
    }

    private var wheelSettings: WheelWorker.Settings {
        .init(mouse: mouseNatural, trackpad: trackpadNatural,
              system: cachedSystemNatural, logitechPIDs: logitechPIDs)
    }

    private func updateSystemNatural() {
        cachedSystemNatural = (UserDefaults.standard.object(forKey: "com.apple.swipescrolldirection") as? Bool) ?? true
        worker?.configure(wheelSettings)
    }

    func refresh() {
        guard enabled else { return }
        // Pick up changes made while the app was asleep, even if it missed the notification.
        updateSystemNatural()
        updateCompanions()
        reconcile()
    }

    private func updateStatus(_ message: String) {
        if status != message { status = message }
    }

    private func reconcile() {
        if let mos, mos.reversing {
            detach()
            updateStatus(mos.preferencesKnown
                ? "Mos 正在反转滚轮。退出 Mos 或关闭它的纵向反转后自动接管。"
                : "无法确认 Mos 的滚动设置。退出 Mos 后自动接管。")
            return
        }
        guard AXIsProcessTrusted() || CGPreflightPostEventAccess() else {
            detach()
            updateStatus("需要辅助功能权限才能调整滚动方向")
            return
        }
        if !isRunning {
            detach()
            guard attach() else {
                updateStatus("未能启用滚动控制，请检查辅助功能权限后重试")
                return
            }
        }
        updateStatus("已接管鼠标和触控板的纵向滚动")
    }

    func stop() {
        enabled = false
        if let swipeDirObserver {
            DistributedNotificationCenter.default().removeObserver(swipeDirObserver)
            self.swipeDirObserver = nil
        }
        applications = nil
        mos = nil
        logitechPIDs.removeAll()
        detach()
        updateStatus("已关闭滚动控制")
    }

    private func attach() -> Bool {
        let worker = WheelWorker(settings: wheelSettings) { [weak self] worker, reason in
            guard let self, self.worker === worker else { return }
            if reason == .tapDisabledByTimeout {
                self.refresh()
            } else {
                self.detach()
                self.updateStatus("系统已暂停滚动控制，请检查权限后重新开启")
            }
        }
        let eventMask = CGEventMask(1) << CGEventType.scrollWheel.rawValue
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: eventMask, callback: WheelWorker.callback,
            userInfo: Unmanaged.passUnretained(worker).toOpaque()
        ) else { return false }
        guard let runLoopSource = CFMachPortCreateRunLoopSource(nil, port, 0) else {
            CFMachPortInvalidate(port)
            return false
        }
        tap = port
        self.worker = worker
        worker.start(runLoopSource)
        CGEvent.tapEnable(tap: port, enable: true)
        if !isRunning { detach(); return false }
        return true
    }

    private func detach() {
        if let tap { CFMachPortInvalidate(tap) }
        worker?.stop()
        worker = nil
        tap = nil
    }

    isolated deinit {
        if let swipeDirObserver {
            DistributedNotificationCenter.default().removeObserver(swipeDirObserver)
            self.swipeDirObserver = nil
        }
        detach()
    }

    nonisolated fileprivate static func shouldFlip(_ kind: WheelKind, system: Bool, mouse: Bool, trackpad: Bool) -> Bool {
        switch kind {
        case .mouse: return system != mouse
        case .trackpad: return system != trackpad
        case .unknown: return false
        }
    }
}

// A session tap is synchronous: making the event wait for AppKit layout
// stalls scrolling in the receiving application too. Each tap owns one
// sleeping run loop and its own device cache. Only settings and shutdown
// cross threads, never an event or an AppKit view.
private final class WheelWorker: @unchecked Sendable {
    // Define the C callback outside ScrollEngine's main-actor context.
    static let callback: CGEventTapCallBack = { _, type, event, info in
        if let info {
            let worker = Unmanaged<WheelWorker>.fromOpaque(info).takeUnretainedValue()
            autoreleasepool { worker.filter(type, event) }
        }
        return Unmanaged.passUnretained(event)
    }

    struct Settings: Sendable {
        let mouse, trackpad, system: Bool
        let logitechPIDs: Set<Int64>
    }

    private let lock = NSLock()
    private var settings: Settings?
    private var loop: CFRunLoop?
    private let disabled: @MainActor @Sendable (WheelWorker, CGEventType) -> Void
    private var resolver = WheelResolver() // accessed only on the tap thread

    init(settings: Settings, disabled: @escaping @MainActor @Sendable (WheelWorker, CGEventType) -> Void) {
        self.settings = settings
        self.disabled = disabled
    }

    func configure(_ newValue: Settings) {
        lock.withLock { settings = newValue }
    }

    func start(_ source: CFRunLoopSource) {
        // The thread retains the unowned tap context until its final callback
        // returns. A rapid stop before startup must leave no run loop behind.
        let thread = Thread { [self] in
            let current = CFRunLoopGetCurrent()!
            let active = lock.withLock {
                guard settings != nil else { return false }
                loop = current
                return true
            }
            guard active else { return }
            CFRunLoopAddSource(current, source, .defaultMode)
            CFRunLoopRun()
            CFRunLoopRemoveSource(current, source, .defaultMode)
            lock.withLock { loop = nil }
        }
        thread.name = "MacToolkit.Scroll"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func stop() {
        let current = lock.withLock {
            settings = nil
            return loop
        }
        if let current {
            // Queue the stop even when the thread is about to enter run().
            CFRunLoopPerformBlock(current, CFRunLoopMode.defaultMode.rawValue) {
                CFRunLoopStop(CFRunLoopGetCurrent())
            }
            CFRunLoopWakeUp(current)
        }
    }

    func filter(_ type: CGEventType, _ event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            DispatchQueue.main.async { [self] in disabled(self, type) }
            return
        }
        guard type == .scrollWheel, let options = lock.withLock({ settings }) else { return }
        let motion = VerticalMotion(event)
        guard !motion.isZero else { return }
        let pid = event.getIntegerValueField(.eventSourceUnixProcessID)
        let origin = resolver.resolve(event, pid: pid, fromLogitech: options.logitechPIDs.contains(pid))
        guard origin.kind != .unknown else { return }
        // Only a hardware event describes what macOS did to that wheel.
        // A synthetic event may report false even with natural scrolling on.
        let applied = origin.natural(eventFlag: NSEvent(cgEvent: event)?.isDirectionInvertedFromDevice,
                                     system: options.system)
        guard let applied else { return }
        if ScrollEngine.shouldFlip(origin.kind, system: applied,
                                   mouse: options.mouse, trackpad: options.trackpad) {
            motion.reverse(in: event)
        }
    }
}

// Mos stores the global switch and per-axis switch independently. KVO sees
// writes by another process, unlike UserDefaults.didChangeNotification.
private final class MosPreferences: NSObject {
    static let bundleID = "com.caldis.Mos"
    private let prefs = UserDefaults(suiteName: bundleID)
    private let keys = ["reverse", "reverseVertical"]
    private let onChange: @MainActor @Sendable () -> Void
    var preferencesKnown: Bool { keys.allSatisfy { prefs?.object(forKey: $0) is Bool } }
    var reversing: Bool {
        // Assume a conflict if Mos runs but its preferences cannot be read.
        Self.conflict(global: prefs?.object(forKey: keys[0]) as? Bool,
                      vertical: prefs?.object(forKey: keys[1]) as? Bool)
    }
    static func conflict(global: Bool?, vertical: Bool?) -> Bool {
        global != false && vertical != false
    }
    init(onChange: @escaping @MainActor @Sendable () -> Void) {
        self.onChange = onChange
        super.init()
        for key in keys { prefs?.addObserver(self, forKeyPath: key, options: [], context: nil) }
    }
    override func observeValue(forKeyPath keyPath: String?, of object: Any?,
                               change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        DispatchQueue.main.async(execute: onChange)
    }
    deinit { for key in keys { prefs?.removeObserver(self, forKeyPath: key) } }
}

private enum WheelKind { case mouse, trackpad, unknown }

private struct WheelOrigin {
    enum Source { case hardware, logitech, inferred }
    let kind: WheelKind
    let source: Source

    func natural(eventFlag: @autoclosure () -> Bool?, system: @autoclosure () -> Bool?) -> Bool? {
        switch source {
        case .hardware: return eventFlag() ?? system()
        // Options+ on this Mac uses STANDARD. A software-generated event
        // without an HID source has no dependable physical direction bit.
        // Never open the driver's settings database or alter its preferences.
        case .logitech: return false
        case .inferred: return system() ?? eventFlag()
        }
    }
}

private struct WheelResolver {
    // The HID sender bridge is optional and is not public SDK API. Never
    // require it for startup. The fallback works with regular wheel mice
    // and multi-touch scroll phases without classifying all pixel input alike.
    private typealias CopyHID = @convention(c) (CGEvent) -> Unmanaged<CFTypeRef>?
    private typealias Sender = @convention(c) (CFTypeRef) -> UInt64
    private static let copyHID = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGEventCopyIOHIDEvent")
        .map { unsafeBitCast($0, to: CopyHID.self) }
    private static let sender = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "IOHIDEventGetSenderID")
        .map { unsafeBitCast($0, to: Sender.self) }
    // Only cache the type of each connected HID service, never user input.
    private var devices: [UInt64: (kind: WheelKind, retry: TimeInterval)] = [:]
    mutating func clear() { devices.removeAll() }

    private mutating func classify(_ id: UInt64) -> WheelKind {
        if let known = devices[id], known.kind != .unknown || known.retry > CACurrentMediaTime() {
            return known.kind
        }
        // A Bluetooth service can be absent briefly during reconnect.
        let type = Self.lookup(id)
        if devices.count >= 64 { clear() }
        devices[id] = (type, CACurrentMediaTime() + 1)
        return type
    }

    mutating func resolve(_ event: CGEvent, pid: Int64, fromLogitech: Bool) -> WheelOrigin {
        var hardware = false
        if let copy = Self.copyHID, let sender = Self.sender,
           let hid = copy(event)?.takeRetainedValue() {
            let id = sender(hid)
            if id != 0 {
                hardware = true
                let kind = classify(id)
                if kind != .unknown { return WheelOrigin(kind: kind, source: .hardware) }
            }
        }
        if fromLogitech { return WheelOrigin(kind: .mouse, source: .logitech) }
        // Ignore other apps' synthesized scroll events. In particular, avoid
        // applying the trackpad preference to simulated smooth mouse scrolling.
        guard pid <= 0 else { return WheelOrigin(kind: .unknown, source: .inferred) }
        let inferred = Self.fallback(continuous: event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0,
                             phase: event.getIntegerValueField(.scrollWheelEventScrollPhase),
                             momentum: event.getIntegerValueField(.scrollWheelEventMomentumPhase))
        return WheelOrigin(kind: inferred, source: hardware ? .hardware : .inferred)
    }

    static func lookup(_ id: UInt64) -> WheelKind {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(id))
        guard service != IO_OBJECT_NULL else { return .unknown }
        defer { IOObjectRelease(service) }
        func read(_ key: String) -> String? {
            IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? String
        }
        switch read("HIDScrollAccelerationType") {
        case "HIDTrackpadScrollAcceleration": return .trackpad
        case "HIDMouseScrollAcceleration": return .mouse
        default:
            if IOObjectConformsTo(service, "AppleMultitouchTrackpadHIDEventDriver") != 0 { return .trackpad }
            switch read("HIDPointerAccelerationType") {
            case "HIDTrackpadAcceleration": return .trackpad
            case "HIDMouseAcceleration": return .mouse
            default: return .unknown
            }
        }
    }

    static func fallback(continuous: Bool, phase: Int64, momentum: Int64) -> WheelKind {
        if phase != 0 || momentum != 0 { return .trackpad }
        return continuous ? .unknown : .mouse
    }
}

private struct VerticalMotion {
    let line: Int64
    let fixed, raw, accelerated: Double
    let pixel: Int64
    init(_ e: CGEvent) {
        line = e.getIntegerValueField(.scrollWheelEventDeltaAxis1)
        fixed = e.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
        pixel = e.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)
        raw = e.getDoubleValueField(.scrollWheelEventRawDeltaAxis1)
        accelerated = e.getDoubleValueField(.scrollWheelEventAcceleratedDeltaAxis1)
    }
    var isZero: Bool { line == 0 && fixed == 0 && pixel == 0 && raw == 0 && accelerated == 0 }
    func reverse(in e: CGEvent) {
        // Core Graphics can recompute the pixel and fixed values when setting
        // line delta. Restore both from the original snapshot afterwards.
        e.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: 0 &- line)
        e.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: -fixed)
        e.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: 0 &- pixel)
        e.setDoubleValueField(.scrollWheelEventRawDeltaAxis1, value: -raw)
        e.setDoubleValueField(.scrollWheelEventAcceleratedDeltaAxis1, value: -accelerated)
    }
}

extension ScrollEngine {
    // In-memory CGEvents only. No tap, permission prompt, hardware, or posting.
    static func selfTest() -> Bool {
        let physical = WheelOrigin(kind: .mouse, source: .hardware)
        let driver = WheelOrigin(kind: .mouse, source: .logitech)
        let inferred = WheelOrigin(kind: .trackpad, source: .inferred)
        guard physical.natural(eventFlag: false, system: true) == false,
              physical.natural(eventFlag: true, system: false) == true,
              physical.natural(eventFlag: nil, system: true) == true,
              driver.natural(eventFlag: false, system: true) == false,
              inferred.natural(eventFlag: false, system: true) == true else { return false }
        for system in [true, false] {
            for mouse in [true, false] {
                for pad in [true, false] {
                    for kind in [WheelKind.mouse, .trackpad, .unknown] {
                        let flip = shouldFlip(kind, system: system, mouse: mouse, trackpad: pad)
                        let target = kind == .mouse ? mouse : (kind == .trackpad ? pad : system)
                        guard (flip ? !system : system) == target else { return false }
                    }
                }
            }
        }
        guard MosPreferences.conflict(global: true, vertical: true),
              !MosPreferences.conflict(global: false, vertical: true),
              !MosPreferences.conflict(global: true, vertical: false),
              WheelResolver.fallback(continuous: true, phase: 1, momentum: 0) == .trackpad,
              WheelResolver.fallback(continuous: true, phase: 0, momentum: 2) == .trackpad,
              WheelResolver.fallback(continuous: false, phase: 0, momentum: 0) == .mouse,
              WheelResolver.fallback(continuous: true, phase: 0, momentum: 0) == .unknown
        else { return false }
        for unit in [CGScrollEventUnit.pixel, .line] {
            guard let horizontal = CGEvent(scrollWheelEvent2Source: nil, units: unit,
                                           wheelCount: 2, wheel1: 0, wheel2: 9, wheel3: 0),
                  VerticalMotion(horizontal).isZero else { return false }
            guard let e = CGEvent(scrollWheelEvent2Source: nil, units: unit,
                                  wheelCount: 2, wheel1: -13, wheel2: 9, wheel3: 0) else { return false }
            e.setIntegerValueField(.scrollWheelEventMomentumPhase, value: 2)
            e.setDoubleValueField(.scrollWheelEventRawDeltaAxis1, value: -9.125)
            e.setDoubleValueField(.scrollWheelEventAcceleratedDeltaAxis1, value: -11.25)
            let xFields: [CGEventField] = [.scrollWheelEventDeltaAxis2, .scrollWheelEventPointDeltaAxis2,
                                          .scrollWheelEventFixedPtDeltaAxis2, .scrollWheelEventRawDeltaAxis2,
                                          .scrollWheelEventAcceleratedDeltaAxis2]
            let x = xFields.map { e.getDoubleValueField($0) }
            let a = VerticalMotion(e)
            a.reverse(in: e)
            let b = VerticalMotion(e)
            guard !a.isZero, b.pixel == -a.pixel, b.line == -a.line, b.fixed == -a.fixed,
                  b.raw == -a.raw, b.accelerated == -a.accelerated,
                  x == xFields.map({ e.getDoubleValueField($0) }),
                  e.getIntegerValueField(.scrollWheelEventMomentumPhase) == 2 else { return false }
        }
        return true
    }
}
