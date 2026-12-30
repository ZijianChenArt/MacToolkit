import AppKit
import MetalKit
import OSLog
import ScreenCaptureKit

/// Desktop gestures only. Lock playback never starts a capture.
/// ScreenCaptureKit callbacks run on a serial queue, never on the HID queue.
private final class DuoFrames: NSObject, SCStreamOutput, SCStreamDelegate {
    private let lock = NSLock()
    private var renderer: DuoRenderer?
    let failed: (DuoFrames) -> Void
    init(_ renderer: DuoRenderer, failed: @escaping (DuoFrames) -> Void) {
        self.renderer = renderer
        self.failed = failed
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, buffer.isValid,
              let info = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false)
                  as? [[SCStreamFrameInfo: Any]],
              let status = info.first?[.status] as? Int, status == SCFrameStatus.complete.rawValue,
              let image = buffer.imageBuffer else { return }
        lock.lock()
        renderer?.submit(frame: image)
        lock.unlock()
    }

    func detach() {
        lock.lock()
        renderer = nil
        lock.unlock()
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { [self] in failed(self) }
    }
}

@MainActor
final class DuoSession {
    enum Source {
        case desktop
        case lockScreen
    }

    enum EndReason: String {
        case clear, interrupted, unlocked, unavailable, visibilityTimeout
    }

    static var builtIn: NSScreen? {
        NSScreen.screens.first { screen in
            guard let id = displayID(screen) else { return false }
            return CGDisplayIsBuiltin(id) != 0 && CGDisplayIsActive(id) != 0 &&
                CGDisplayIsAsleep(id) == 0 && CGDisplayIsInMirrorSet(id) == 0
        }
    }
    private static func displayID(_ screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    private let display: CGDirectDisplayID
    private let size: CGSize
    private let window: NSPanel
    private let view: MTKView
    private var lockSpace: DuoLockSpace?
    private var frost: DuoLockFrost?
    let isLockScreen: Bool
    let renderer: DuoRenderer
    private var startTask: Task<Void, Never>?
    private var stream: SCStream?
    private var frames: DuoFrames?
    private var finished = false
    private var firstFrame: CFTimeInterval?
    private static let wakeLog = Logger(subsystem: "local.chen.mactoolkit", category: "DuoWake")
    private var visibleSince: CFTimeInterval?
    private var presentedAt: CFTimeInterval = 0
    private(set) var revealStart: CFTimeInterval?
    private(set) var presentedFrames = 0
    private var loggedFollow = false
    private var waitingPose: DuoMotion?
    var onError: (() -> Void)?

    func matches(_ screen: NSScreen) -> Bool {
        Self.displayID(screen) == display && window.frame == screen.frame &&
            (screen.frame.width * screen.backingScaleFactor).rounded() == size.width
    }

    init?(screen: NSScreen, source: Source) {
        isLockScreen = source == .lockScreen
        guard let id = Self.displayID(screen), let renderer = DuoRenderer(lockScreen: isLockScreen) else { return nil }
        display = id
        self.renderer = renderer
        let scale = screen.backingScaleFactor
        size = CGSize(width: (screen.frame.width * scale).rounded(), height: (screen.frame.height * scale).rounded())
        let mm = CGDisplayScreenSize(id).width
        renderer.pixelsPerMillimetre = mm > 0 ? size.width / mm : 10
        renderer.cornerRadius = screen.safeAreaInsets.top > 0 ? 2.2 * renderer.pixelsPerMillimetre : 0

        view = MTKView(frame: CGRect(origin: .zero, size: screen.frame.size), device: renderer.device)
        view.isPaused = true
        view.enableSetNeedsDisplay = false
        view.framebufferOnly = true
        view.presentsWithTransaction = true
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColorMake(0, 0, 0, 0)
        view.delegate = renderer
        if let layer = view.layer as? CAMetalLayer {
            layer.isOpaque = false
            layer.colorspace = CGColorSpace(name: CGColorSpace.displayP3)
        }
        switch source {
        case .desktop:
            window = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
            window.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 6)
        case .lockScreen:
            guard let space = DuoLockSpace() else { return nil }
            lockSpace = space
            let panel = DuoLockPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                                     backing: .buffered, defer: false)
            panel.canBecomeVisibleWithoutLogin = true
            panel.level = .screenSaver
            window = panel
        }
        window.animationBehavior = .none
        window.isReleasedWhenClosed = false
        if isLockScreen {
            let root = NSView(frame: view.frame)
            root.wantsLayer = true
            let frost = DuoLockFrost(frame: root.bounds)
            root.addSubview(frost)
            root.addSubview(view)
            self.frost = frost
            window.contentView = root
        } else {
            window.contentView = view
        }
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.hidesOnDeactivate = false
        window.ignoresMouseEvents = true
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        window.setFrame(screen.frame, display: false)
    }

    func start() {
        if isLockScreen {
            renderer.onPresented = { [weak self] time in
                guard let self, !self.finished else { return }
                self.presentedAt = max(self.presentedAt, time)
                if let start = self.revealStart, time >= start { self.presentedFrames += 1 }
            }
            return
        }
        let id = CGWindowID(window.windowNumber)
        let queue = DispatchQueue(label: "local.chen.mactoolkit.duo.frames", qos: .userInteractive)
        let output = DuoFrames(renderer) { [weak self] source in
            guard let self, !self.finished, self.frames === source else { return }
            self.onError?()
        }
        frames = output
        startTask = Task { [weak self, display, size] in
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                try Task.checkCancellation()
                // Never substitute the main display, and never feed the overlay back into itself.
                guard let screen = content.displays.first(where: { $0.displayID == display }),
                      let overlay = content.windows.first(where: { $0.windowID == id }) else {
                    throw CocoaError(.featureUnsupported)
                }
                let filter = SCContentFilter(display: screen, excludingWindows: [overlay])
                let config = SCStreamConfiguration()
                config.width = Int(size.width)
                config.height = Int(size.height)
                config.pixelFormat = kCVPixelFormatType_32BGRA
                config.colorSpaceName = CGColorSpace.displayP3
                config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
                config.queueDepth = 3
                config.showsCursor = false
                config.capturesAudio = false
                let stream = SCStream(filter: filter, configuration: config, delegate: output)
                try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: queue)
                try await stream.startCapture()
                guard let self, !Task.isCancelled, !self.finished, self.frames === output else {
                    try? await stream.stopCapture()
                    return
                }
                self.stream = stream
            } catch {
                guard let self, !Task.isCancelled, !self.finished, self.frames === output else { return }
                self.onError?()
            }
        }
    }

    /// Ordering a window is asynchronous. Keep the same folded frame on
    /// screen until a presentation lands in an uninterrupted visible interval.
    func startVisibleReveal(target: Double, threshold: Double, blur: Double, now: CFTimeInterval) -> DuoMotion? {
        if waitingPose == nil {
            var pose = DuoMotion.opening(to: target, threshold: threshold, now: now, lockScreen: true)
            pose.step(target, threshold: threshold, now: now, preview: false)
            waitingPose = pose
        }
        guard let pose = waitingPose else { return nil }
        if !window.isVisible {
            draw(pose, blur: blur)
            return nil
        }
        guard window.occlusionState.contains(.visible), CGDisplayIsAsleep(display) == 0 else {
            visibleSince = nil
            return nil
        }
        // AppKit can briefly report visible during the initial ordering pass.
        // Require a new Metal presentation after the window settles.
        if visibleSince == nil { visibleSince = now }
        guard let visibleSince, presentedAt >= visibleSince + 0.05 else {
            draw(pose, blur: blur)
            return nil
        }
        revealStart = now
        waitingPose = nil
        let waitMS = Int((now - (firstFrame ?? now)) * 1000)
        let confirmedMS = Int((now - visibleSince) * 1000)
        Self.wakeLog.notice("start window=\(self.window.windowNumber, privacy: .public) wait_ms=\(waitMS, privacy: .public) visible_ms=\(confirmedMS, privacy: .public) angle=\(Int(target.rounded()), privacy: .public) threshold=\(Int(threshold), privacy: .public)")
        return .opening(to: pose.angle, threshold: threshold, now: now, lockScreen: true)
    }

    func draw(_ motion: DuoMotion, blur: Double) {
        guard isLockScreen || renderer.hasFrame, motion.opacity > 0.001 else {
            if window.isVisible { window.orderOut(nil) }
            return
        }
        let tilt = motion.tilt * .pi / 180
        renderer.params = DuoRenderParams(tilt: tilt, blur: blur)
        frost?.update(tilt: tilt, blur: blur)
        view.draw()
        // Avoid a pop if the first stream frame arrived mid-fold.
        let now = CACurrentMediaTime()
        if firstFrame == nil { firstFrame = now }
        let fade = min(1, (now - (firstFrame ?? now)) / 0.05 + 0.15)
        window.alphaValue = motion.opacity * fade
        if !window.isVisible && renderer.framesDrawn > 0 {
            window.orderFrontRegardless()
            if let panel = window as? DuoLockPanel {
                lockSpace?.attach(panel)
                Self.wakeLog.notice("ordered window=\(panel.windowNumber, privacy: .public) frost=\(self.frost?.isHidden == false, privacy: .public)")
            }
        }
    }

    func logFollowIfNeeded(now: CFTimeInterval, target: Double, tilt: Double) {
        guard !loggedFollow, let revealStart, now - revealStart >= DuoMotion.lockRevealDuration else { return }
        loggedFollow = true
        Self.wakeLog.notice("follow window=\(self.window.windowNumber, privacy: .public) angle=\(Int(target.rounded()), privacy: .public) tilt=\(Int(tilt.rounded()), privacy: .public)")
    }

    /// A slow first capture must reach full opacity before parking the panel.
    func canHold(_ motion: DuoMotion, now: CFTimeInterval) -> Bool {
        if isLockScreen { return revealStart != nil }
        guard renderer.hasFrame else { return false }
        if motion.opacity <= 0.001 { return true }
        guard let firstFrame else { return false }
        return renderer.framesDrawn > 0 && now - firstFrame >= 0.05
    }

    func hold(at angle: Double) {
        if isLockScreen {
            Self.wakeLog.notice("hold window=\(self.window.windowNumber, privacy: .public) angle=\(Int(angle.rounded()), privacy: .public)")
        } else {
            stopCapture()
        }
    }

    func resume(at angle: Double) {
        if isLockScreen {
            Self.wakeLog.notice("resume window=\(self.window.windowNumber, privacy: .public) angle=\(Int(angle.rounded()), privacy: .public)")
        } else {
            start()
        }
    }

    func stop(reason: EndReason, target: Double) {
        finished = true
        renderer.onPresented = nil
        if isLockScreen {
            let duration = revealStart.map { Int((CACurrentMediaTime() - $0) * 1000) } ?? 0
            Self.wakeLog.notice("stop window=\(self.window.windowNumber, privacy: .public) elapsed_ms=\(duration, privacy: .public) presented=\(self.presentedFrames, privacy: .public) reason=\(reason.rawValue, privacy: .public) angle=\(Int(target.rounded()), privacy: .public)")
        }
        stopCapture()
        window.orderOut(nil)
        view.delegate = nil
        view.releaseDrawables()
        window.contentView = nil
        window.close()
        frost = nil
        lockSpace = nil
    }

    private func stopCapture() {
        startTask?.cancel()
        startTask = nil
        frames?.detach()
        renderer.discardPendingFrame()
        if let stream {
            self.stream = nil
            Task { [frames] in
                if let frames { try? stream.removeStreamOutput(frames, type: .screen) }
                try? await stream.stopCapture()
            }
        }
        frames = nil
    }
}
