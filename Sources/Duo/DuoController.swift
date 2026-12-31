import AppKit
import Combine
import QuartzCore

@MainActor
final class DuoController: NSObject, ObservableObject {
    @Published private(set) var hasSensor = false
    @Published private(set) var hasScreen = false
    @Published private(set) var previewing = false
    @Published private(set) var error = ""
    @Published var lockOpening = UserDefaults.standard.object(forKey: "duo.lockOpening") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(lockOpening, forKey: "duo.lockOpening")
            if enabled && locked { reset() }
        }
    }
    @Published var threshold = DuoMotion.defaultAngle {
        didSet {
            UserDefaults.standard.set(threshold, forKey: "duo.threshold")
            if oldValue != threshold { refreshPose() }
        }
    }
    @Published var blur = DuoMotion.defaultBlur {
        didSet {
            UserDefaults.standard.set(blur, forKey: "duo.blur")
            if oldValue != blur { refreshPose() }
        }
    }

    private var enabled = false
    private var permission = false
    private var asleep = false
    private var locked = false
    private var inactive = false
    private var observations = Set<AnyCancellable>()
    private var hinge: DuoHinge?
    private var lidObserver: DuoLidObserver?
    @Published private(set) var lidOnly = false
    private var cycle = DuoCycle.ready
    private var rest = 0.0
    private var target = 0.0
    private var session: DuoSession?
    private var link: CADisplayLink?
    private var motion: DuoMotion?
    private var opening = false
    private var began = 0.0
    private var retry: Task<Void, Never>?
    private var lockTimeout: Task<Void, Never>?
    private var deferToUnlock = false
    private var suspended: Bool { asleep || locked || inactive }
    /// nil while another user owns the console or before the first login.
    private static var consoleLock: Bool? {
        guard let info = CGSessionCopyCurrentDictionary() as? [String: Any],
              info[kCGSessionOnConsoleKey as String] as? Bool == true,
              info[kCGSessionLoginDoneKey as String] as? Bool == true else { return nil }
        return info["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    override init() {
        super.init()
        let defaults = UserDefaults.standard
        if let value = defaults.object(forKey: "duo.threshold") as? Double, (45...110).contains(value) {
            threshold = value
        }
        if let value = defaults.object(forKey: "duo.blur") as? Double, (0.1...1).contains(value) {
            blur = value
        }
    }

    func start(enabled: Bool, permission: Bool) {
        locked = Self.consoleLock == true
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification,
                     NSWorkspace.screensDidWakeNotification, NSWorkspace.didWakeNotification,
                     NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            workspace.publisher(for: name).receive(on: RunLoop.main).sink { [weak self] _ in
                guard let self else { return }
                switch name {
                case NSWorkspace.sessionDidResignActiveNotification:
                    self.inactive = Self.consoleLock == nil
                case NSWorkspace.sessionDidBecomeActiveNotification: self.inactive = false
                case NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification: self.asleep = true
                default: self.asleep = false
                }
                self.reset(waking: !self.asleep && !self.inactive)
            }.store(in: &observations)
        }
        for state in [true, false] {
            let name = Notification.Name(state ? "com.apple.screenIsLocked" : "com.apple.screenIsUnlocked")
            DistributedNotificationCenter.default().publisher(for: name).receive(on: RunLoop.main).sink { [weak self] _ in
                guard let self else { return }
                self.locked = state
                if !state && self.session?.isLockScreen == true { self.finish(reason: .unlocked) }
                self.reset(waking: !state)
            }.store(in: &observations)
        }
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in self?.reset() }.store(in: &observations)
        workspace.publisher(for: NSWorkspace.activeSpaceDidChangeNotification)
            .sink { [weak self] _ in
                // Unlock can restore the Space just after the wake notification.
                guard let self else { return }
                if self.motion?.holding == true && self.session?.isLockScreen == false {
                    self.finish()
                    self.refreshPose()
                    return
                }
                guard !self.opening || self.previewing else { return }
                self.finish()
            }.store(in: &observations)
        self.enabled = enabled
        self.permission = permission
        reset()
    }

    func configure(enabled: Bool, permission: Bool) {
        guard enabled != self.enabled || permission != self.permission ||
                (enabled && permission && hinge == nil && !lidOnly && !suspended) else { return }
        self.enabled = enabled
        self.permission = permission
        reset()
    }

    func stop() {
        observations.removeAll()
        enabled = false
        reset()
    }

    private func lidChanged(closed: Bool) {
        if closed {
            // Ignore high-angle samples queued by the old HID connection
            // between the physical close notification and system sleep.
            hinge = nil
            hasSensor = false
            cycle = .closed
            deferToUnlock = false
            finish()
        } else if cycle == .closed && !asleep && !inactive {
            reset(waking: true)
        }
    }

    private func reset(attempt: Int = 0, waking: Bool = false) {
        retry?.cancel()
        retry = nil
        let lidClosed = enabled && permission && DuoHinge.lidClosed
        if enabled && permission {
            if lidObserver == nil {
                lidObserver = DuoLidObserver { [weak self] in self?.lidChanged(closed: $0) }
            }
            if lidClosed { cycle = .closed }
        } else {
            lidObserver = nil
            lidOnly = false
            if !enabled || cycle == .closed { cycle = .ready }
        }
        let screen = DuoSession.builtIn
        let console = Self.consoleLock
        if console == true { inactive = false }
        let onLock = locked || console == true
        if !onLock { deferToUnlock = false }
        // The Mac and its display can report waking separately. Don't rewind
        // or interrupt an in-flight reveal on an unchanged screen.
        if enabled, permission, !asleep, !inactive, console != nil, opening, !previewing, (hinge != nil || lidOnly), cycle != .closed,
           let screen, let session, session.matches(screen), session.isLockScreen == onLock,
           !onLock || lockOpening { return }
        if opening && !previewing && motion == nil && enabled && permission && session?.isLockScreen == false {
            cycle = .closed
        }
        finish()
        hinge = nil
        error = ""
        hasSensor = false
        hasScreen = screen != nil
        guard enabled, permission, !asleep, !inactive else { return }
        guard !onLock || (cycle == .closed && lockOpening && !deferToUnlock) else { return }
        guard !lidClosed, console != nil, hasScreen, let hinge = DuoHinge() else {
            // The display, login session and sensor may lag the wake event.
            let delays = cycle == .closed ? [40, 80, 160, 320, 640] : [1000]
            if !lidOnly && attempt < delays.count && (hasScreen || cycle == .closed) && (!lidClosed || waking) {
                retry = Task { [weak self] in
                    do { try await Task.sleep(for: .milliseconds(delays[attempt])) } catch { return }
                    self?.reset(attempt: attempt + 1, waking: waking)
                }
            } else if !lidClosed, hasScreen, console != nil, lidObserver != nil {
                // With no angle reports, only a confirmed lid cycle may trigger a reveal.
                lidOnly = true
                if cycle == .closed && !onLock {
                    cycle = .ready
                    target = threshold + DuoCycle.openMargin
                    begin(preview: false, opening: true)
                }
            }
            return
        }
        lidOnly = false
        DuoRenderer.prepare()
        self.hinge = hinge
        hasSensor = true
        rest = hinge.initial
        target = rest
        // A fast open may already have reached its final angle at registration.
        receive(rest)
        if !onLock && session == nil && cycle == .ready && rest < threshold {
            begin(preview: false)
        }
        guard self.hinge === hinge else { return }
        hinge.start(waking: (waking || onLock) && rest < threshold) { [weak self, weak hinge] angle in
            guard let self, let hinge, hinge === self.hinge else { return }
            guard let angle else {
                self.hinge = nil
                self.reset()
                return
            }
            self.receive(angle)
        }
    }

    func receive(_ angle: Double) {
        target = angle
        if angle <= DuoCycle.closedAngle && !previewing {
            // An angle sample can precede the power event. Keep listening in
            // case the lid is immediately raised without putting the Mac to sleep.
            cycle = .closed
            finish()
            return
        }
        if session != nil {
            if link == nil, let motion, angle >= threshold || abs(angle - motion.angle) >= DuoMotion.resumeDelta {
                refreshPose()
            }
            return
        }
        if cycle == .closed {
            guard angle >= DuoCycle.closedAngle + 2, !asleep, !inactive, DuoSession.builtIn != nil,
                  let console = Self.consoleLock else { return }
            cycle = .ready
            if locked || console {
                guard lockOpening && !deferToUnlock else { cycle = .closed; return }
                beginLockedOpening()
            } else {
                begin(preview: false, opening: true)
            }
        } else if DuoMotion.shouldStart(from: rest, to: angle, threshold: threshold) {
            begin(preview: false)
        } else if abs(rest - angle) >= 2 {
            rest = angle
        }
    }

    private func refreshPose() {
        guard enabled, permission, !previewing, !asleep, !inactive, cycle == .ready, link == nil else { return }
        guard let session else {
            if !locked && hinge != nil && target < threshold { begin(preview: false) }
            return
        }
        guard motion?.holding == true, let screen = DuoSession.builtIn, session.matches(screen),
              session.isLockScreen || (!locked && Self.consoleLock == false) else {
            finish()
            return
        }
        began = CACurrentMediaTime()
        motion?.resume(now: began)
        session.resume(at: target)
        startDisplayLink(on: screen)
    }

    func preview(opening: Bool = false) {
        if previewing { finish(); return }
        finish()
        begin(preview: true, opening: opening)
    }

    private func begin(preview: Bool, opening: Bool = false) {
        guard enabled, !suspended, Self.consoleLock == false, permission, CGPreflightScreenCaptureAccess(),
              let screen = DuoSession.builtIn else { return }
        guard let next = DuoSession(screen: screen, source: .desktop) else {
            error = "无法启动 Metal 渲染"
            return
        }
        start(next, screen: screen, preview: preview, opening: opening)
    }

    private func beginLockedOpening() {
        guard enabled, permission, !asleep, !inactive, let screen = DuoSession.builtIn else { return }
        guard let next = DuoSession(screen: screen, source: .lockScreen) else {
            waitForUnlock()
            return
        }
        start(next, screen: screen, preview: false, opening: true)
        armLockTimeout(for: next)
    }

    // Bound the wait for the first visible frame only. A half-open lid can
    // stay in the same position indefinitely after that frame appears.
    private func armLockTimeout(for next: DuoSession) {
        lockTimeout?.cancel()
        lockTimeout = Task { [weak self, weak next] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            guard let self, let next, self.session === next, next.revealStart == nil else { return }
            self.waitForUnlock(reason: .visibilityTimeout)
        }
    }

    private func waitForUnlock(reason: DuoSession.EndReason = .unavailable) {
        deferToUnlock = true
        cycle = .closed
        finish(reason: reason)
        hinge = nil
        hasSensor = false
    }

    private func start(_ next: DuoSession, screen: NSScreen, preview: Bool, opening: Bool) {
        session = next
        self.opening = opening
        error = ""
        previewing = preview
        next.onError = { [weak self, weak next] in
            guard let self, let next, next === self.session else { return }
            if next.isLockScreen { self.waitForUnlock(); return }
            self.error = "无法读取内建屏画面，请检查录屏权限"
            self.finish()
        }
        began = CACurrentMediaTime()
        if !preview && !opening {
            motion = DuoMotion(angle: rest, now: began)
        }
        next.start()
        startDisplayLink(on: screen)
    }

    private func startDisplayLink(on screen: NSScreen) {
        let display = screen.displayLink(target: self, selector: #selector(tick))
        link = display
        let fps = Float(max(30, screen.maximumFramesPerSecond))
        display.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: fps, preferred: fps)
        display.add(to: .main, forMode: .common)
    }

    @objc private func tick() {
        guard link != nil, let session else { return }
        let now = CACurrentMediaTime()
        // Ordinary movements continue tracking during capture startup.
        let waitForFrame = opening || previewing
        if !session.isLockScreen && !session.renderer.hasFrame {
            if now - began > (waitForFrame || target < threshold ? 1.5 : 0.55) {
                error = "内建屏画面暂时不可用"
                finish()
                return
            }
            if waitForFrame { return }
        }
        let openAngle = threshold + DuoCycle.openMargin
        if motion == nil {
            if session.isLockScreen {
                guard let reveal = session.startVisibleReveal(target: target, threshold: threshold, blur: blur, now: now)
                    else { return }
                motion = reveal
                lockTimeout?.cancel()
                lockTimeout = nil
            } else {
                motion = opening ? .opening(to: previewing ? openAngle : target, threshold: threshold, now: now)
                                 : DuoMotion(angle: openAngle, now: now)
            }
            began = now
        }
        guard var current = motion else { return }
        var angle = target
        if previewing {
            angle = opening ? openAngle : DuoMotion.preview(at: now - began, threshold: threshold)
        }
        current.step(angle, threshold: threshold, now: now, preview: previewing && !opening)
        if current.ended {
            finish(reason: .clear)
            return
        }
        if session.isLockScreen { session.logFollowIfNeeded(now: now, target: target, tilt: current.tilt) }
        session.draw(current, blur: blur)
        motion = current
        if !previewing, current.holding, session.canHold(current, now: now) {
            link?.invalidate()
            link = nil
            session.hold(at: current.angle)
        }
    }

    private func finish(reason: DuoSession.EndReason = .interrupted) {
        lockTimeout?.cancel()
        lockTimeout = nil
        if session?.isLockScreen == true {
            hinge = nil
            hasSensor = false
        }
        link?.invalidate()
        link = nil
        session?.stop(reason: reason, target: target)
        session = nil
        motion = nil
        opening = false
        rest = target
        if previewing { previewing = false }
    }
}
