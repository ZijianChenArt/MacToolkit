import AppKit
import Combine
import Foundation

struct CaptureDragTracker {
    private var armed: Bool
    private var wasDown: Bool
    private var activeStart: NSPoint?
    private(set) var completedStart: NSPoint?
    private(set) var completedEnd: NSPoint?
    private(set) var didDrag = false
    private(set) var lastKnownPoint: NSPoint

    init(initialPoint: NSPoint, initiallyDown: Bool) {
        self.lastKnownPoint = initialPoint
        self.armed = !initiallyDown
        self.wasDown = initiallyDown
    }

    mutating func sample(point: NSPoint, isDown: Bool) {
        lastKnownPoint = point
        if !armed {
            if !isDown {
                armed = true
                wasDown = false
            }
            return
        }
        if isDown && !wasDown {
            activeStart = point
            completedStart = point
            completedEnd = point
            didDrag = false
        } else if isDown && wasDown {
            if activeStart == nil {
                activeStart = point
                completedStart = point
            }
            completedEnd = point
            if let s = activeStart, hypot(point.x - s.x, point.y - s.y) >= 4 {
                didDrag = true
            }
        } else if !isDown && wasDown {
            completedEnd = point
            if let s = activeStart, hypot(point.x - s.x, point.y - s.y) >= 4 {
                didDrag = true
            }
            activeStart = nil
        }
        wasDown = isDown
    }
}

@MainActor
final class ScreenPinManager: ObservableObject {
    static let hotkeyID: UInt32 = 1001
    static let hotkeyDefaultsKey = "screenpin.hotkey"
    static let pinAfterKey = "screenpin.after.pin"
    static let copyAfterKey = "screenpin.after.copy"
    static let shelfAfterKey = "screenpin.after.shelf"

    @Published private(set) var activeCount = 0
    @Published private(set) var isCapturing = false
    @Published private(set) var hotkeyRegistered = true
    @Published var hotkey: HotkeySpec {
        didSet {
            hotkey.save(forKey: Self.hotkeyDefaultsKey)
            if enabled { registerHotkey() }
        }
    }
    @Published var pinAfterCapture: Bool {
        didSet { UserDefaults.standard.set(pinAfterCapture, forKey: Self.pinAfterKey) }
    }
    @Published var copyToClipboardAfterCapture: Bool {
        didSet { UserDefaults.standard.set(copyToClipboardAfterCapture, forKey: Self.copyAfterKey) }
    }
    @Published var sendToShelfAfterCapture: Bool {
        didSet { UserDefaults.standard.set(sendToShelfAfterCapture, forKey: Self.shelfAfterKey) }
    }

    var onSendToShelf: (([URL], _ showShelf: Bool) -> Void)?

    private final class CaptureProcessHolder: @unchecked Sendable {
        let lock = NSLock()
        var process: Process?
        var cancelled = false
        func reset() {
            lock.lock()
            cancelled = false
            process = nil
            lock.unlock()
        }
        func setIfNotCancelled(_ proc: Process) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if cancelled { return false }
            process = proc
            return true
        }
        func clear() {
            lock.lock()
            process = nil
            lock.unlock()
        }
        func terminate() {
            lock.lock()
            cancelled = true
            let proc = process
            lock.unlock()
            if let proc, proc.isRunning {
                proc.terminate()
            }
        }
    }

    private var enabled = false
    private var windows: [UUID: PinWindow] = [:]
    private let captureHolder = CaptureProcessHolder()
    private var activePollTimer: Timer?
    private var activeMonitors: [Any] = []

    init() {
        let defaults = UserDefaults.standard
        defaults.register(defaults: [
            Self.pinAfterKey: true,
            Self.copyAfterKey: false,
            Self.shelfAfterKey: false
        ])
        self.hotkey = HotkeySpec.load(forKey: Self.hotkeyDefaultsKey, fallback: .defaultScreenshot)
        self.pinAfterCapture = defaults.bool(forKey: Self.pinAfterKey)
        self.copyToClipboardAfterCapture = defaults.bool(forKey: Self.copyAfterKey)
        self.sendToShelfAfterCapture = defaults.bool(forKey: Self.shelfAfterKey)
    }

    private func cleanupCaptureMonitors() {
        activePollTimer?.invalidate()
        activePollTimer = nil
        for m in activeMonitors { NSEvent.removeMonitor(m) }
        activeMonitors.removeAll()
    }

    func setEnabled(_ on: Bool) {
        enabled = on
        if on {
            registerHotkey()
        } else {
            captureHolder.terminate()
            cleanupCaptureMonitors()
            hotkeyRegistered = true
            GlobalHotkeyCenter.shared.unregister(id: Self.hotkeyID)
            closeAllPins()
        }
    }

    func stop() {
        enabled = false
        captureHolder.terminate()
        cleanupCaptureMonitors()
        hotkeyRegistered = true
        GlobalHotkeyCenter.shared.unregister(id: Self.hotkeyID)
        closeAllPins()
    }

    private func registerHotkey() {
        hotkeyRegistered = GlobalHotkeyCenter.shared.register(id: Self.hotkeyID, spec: hotkey) { [weak self] in
            self?.startInteractiveCapture()
        }
    }

    func startInteractiveCapture() {
        guard !isCapturing else { return }
        isCapturing = true
        let tempURL = FileProcessorCache.uniqueURL(
            baseName: "Screenshot_\(Int(Date().timeIntervalSince1970))",
            ext: "png"
        )
        let holder = captureHolder
        holder.reset()

        // Track drag start/end during interactive capture via 60Hz HID button/location polling
        // because WindowServer's `screencapture -i` overlay swallows global NSEvent mouse monitors.
        let isLeftButtonDown: @MainActor @Sendable () -> Bool = {
            ((NSEvent.pressedMouseButtons & 1) != 0) || CGEventSource.buttonState(.hidSystemState, button: .left)
        }
        var tracker = CaptureDragTracker(initialPoint: NSEvent.mouseLocation, initiallyDown: isLeftButtonDown())
        let pollTimer = Timer(timeInterval: 0.016, repeats: true) { _ in
            MainActor.assumeIsolated {
                tracker.sample(point: NSEvent.mouseLocation, isDown: isLeftButtonDown())
            }
        }
        pollTimer.tolerance = 0.004
        RunLoop.main.add(pollTimer, forMode: .common)
        activePollTimer = pollTimer

        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
        var monitors: [Any] = []
        let recordEvent: @MainActor (NSEvent) -> Void = { event in
            let down: Bool
            switch event.type {
            case .leftMouseDown, .leftMouseDragged: down = true
            case .leftMouseUp: down = false
            default: down = isLeftButtonDown()
            }
            tracker.sample(point: NSEvent.mouseLocation, isDown: down)
        }
        if let g = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { event in
            MainActor.assumeIsolated { recordEvent(event) }
        }) { monitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { event in
            MainActor.assumeIsolated { recordEvent(event) }
            return event
        }) { monitors.append(l) }
        activeMonitors = monitors

        Task { [weak self] in
            let exists = await Task.detached(priority: .userInitiated) { () -> Bool in
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                process.arguments = ["-i", "-x", tempURL.path]
                guard holder.setIfNotCancelled(process) else { return false }
                defer { holder.clear() }
                do {
                    try process.run()
                    process.waitUntilExit()
                } catch {
                    return false
                }
                return FileManager.default.fileExists(atPath: tempURL.path)
            }.value

            tracker.sample(point: NSEvent.mouseLocation, isDown: isLeftButtonDown())
            self?.cleanupCaptureMonitors()

            guard let self else { return }
            self.isCapturing = false
            guard self.enabled else {
                try? FileManager.default.removeItem(at: tempURL)
                return
            }
            guard exists, let image = NSImage(contentsOf: tempURL) else { return }

            let pixelSize = PinWindow.bestPixelSize(of: image)
            let origin: NSPoint?
            let resolvedScreen: NSScreen?
            if tracker.didDrag, let start = tracker.completedStart {
                let end = tracker.completedEnd ?? tracker.lastKnownPoint
                let mid = NSPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
                resolvedScreen = NSScreen.screens.first { $0.frame.contains(mid) }
                    ?? NSScreen.screens.first { $0.frame.insetBy(dx: -2, dy: -2).contains(end) }
                    ?? NSScreen.main
                if let screen = resolvedScreen {
                    origin = Self.computeInPlaceOrigin(
                        dragStart: start,
                        dragEnd: end,
                        didDrag: true,
                        pixelSize: pixelSize,
                        screenScale: screen.backingScaleFactor,
                        screenFrame: screen.frame,
                        visibleFrame: screen.visibleFrame
                    )
                } else {
                    origin = nil
                }
            } else {
                let clickPoint = tracker.completedEnd ?? tracker.lastKnownPoint
                resolvedScreen = NSScreen.screens.first { $0.frame.contains(clickPoint) } ?? NSScreen.main
                if let screen = resolvedScreen {
                    let fitted = PinWindow.fittedSize(
                        forPixelSize: pixelSize,
                        screenScale: screen.backingScaleFactor,
                        visibleFrame: screen.visibleFrame
                    )
                    origin = Self.windowCaptureOrigin(at: clickPoint, imageSize: fitted, screen: screen)
                } else {
                    origin = nil
                }
            }

            let shouldPin = self.pinAfterCapture || (!self.copyToClipboardAfterCapture && !self.sendToShelfAfterCapture)
            if self.copyToClipboardAfterCapture {
                let pb = NSPasteboard.general
                pb.clearContents()
                if let pngData = try? Data(contentsOf: tempURL) {
                    let item = NSPasteboardItem()
                    item.setData(pngData, forType: .png)
                    pb.writeObjects([item])
                } else {
                    pb.writeObjects([image])
                }
            }
            if self.sendToShelfAfterCapture {
                self.onSendToShelf?([tempURL], !shouldPin)
            }
            if shouldPin {
                self.pinImage(image, sourceURL: tempURL, origin: origin, screen: resolvedScreen)
            } else if self.copyToClipboardAfterCapture && !self.sendToShelfAfterCapture {
                try? FileManager.default.removeItem(at: tempURL)
            }
        }
    }

    static func computeInPlaceOrigin(
        dragStart: NSPoint,
        dragEnd: NSPoint,
        didDrag: Bool,
        pixelSize: NSSize,
        screenScale: CGFloat,
        screenFrame: NSRect,
        visibleFrame: NSRect
    ) -> NSPoint {
        let scale = max(1.0, screenScale)
        let initialSize = PinWindow.fittedSize(forPixelSize: pixelSize, screenScale: scale, visibleFrame: visibleFrame)
        let rawW = max(1, pixelSize.width / scale)
        let rawH = max(1, pixelSize.height / scale)
        let baseX: CGFloat
        let baseY: CGFloat
        if didDrag {
            let dx = dragEnd.x - dragStart.x
            let dy = dragEnd.y - dragStart.y
            let rawX = (dx >= 0) ? (dragEnd.x - rawW) : dragEnd.x
            let rawY = (dy <= 0) ? dragEnd.y : (dragEnd.y - rawH)
            baseX = rawX + (rawW - initialSize.width) / 2
            baseY = rawY + (rawH - initialSize.height) / 2
        } else {
            baseX = dragEnd.x - initialSize.width / 2
            baseY = dragEnd.y - initialSize.height / 2
        }
        let clampedX = min(max(screenFrame.minX, baseX), max(screenFrame.minX, screenFrame.maxX - initialSize.width))
        let clampedY = min(max(screenFrame.minY, baseY), max(screenFrame.minY, screenFrame.maxY - initialSize.height))
        return NSPoint(x: clampedX.rounded(), y: clampedY.rounded())
    }

    private static func windowCaptureOrigin(at point: NSPoint, imageSize: NSSize, screen: NSScreen) -> NSPoint? {
        guard let primaryMaxY = NSScreen.screens.first?.frame.maxY,
              let list = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        let cgPoint = CGPoint(x: point.x, y: primaryMaxY - point.y)
        let ownPID = ProcessInfo.processInfo.processIdentifier
        for info in list {
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  (info[kCGWindowOwnerPID as String] as? pid_t) != ownPID,
                  (info[kCGWindowAlpha as String] as? Double ?? 1.0) > 0,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let cgRect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  cgRect.width >= 32, cgRect.height >= 32 else { continue }
            guard cgRect.contains(cgPoint) else { continue }
            let appKitRect = NSRect(x: cgRect.origin.x, y: primaryMaxY - cgRect.origin.y - cgRect.height, width: cgRect.width, height: cgRect.height)
            let rawX = appKitRect.midX - imageSize.width / 2
            let rawY = appKitRect.midY - imageSize.height / 2
            let clampedX = min(max(screen.frame.minX, rawX), max(screen.frame.minX, screen.frame.maxX - imageSize.width))
            let clampedY = min(max(screen.frame.minY, rawY), max(screen.frame.minY, screen.frame.maxY - imageSize.height))
            return NSPoint(x: clampedX.rounded(), y: clampedY.rounded())
        }
        return nil
    }

    func pinFile(_ url: URL) {
        guard let image = NSImage(contentsOf: url) else { return }
        pinImage(image, sourceURL: url)
    }

    func pinImage(_ image: NSImage, sourceURL: URL? = nil, origin: NSPoint? = nil, screen: NSScreen? = nil) {
        let win = PinWindow(image: image, sourceURL: sourceURL, origin: origin, screen: screen)
        win.onClosePin = { [weak self] id in
            self?.windows.removeValue(forKey: id)
            self?.activeCount = self?.windows.count ?? 0
        }
        win.onSendToShelf = { [weak self] img, existingURL in
            if let existingURL, FileManager.default.fileExists(atPath: existingURL.path) {
                self?.onSendToShelf?([existingURL], true)
                return
            }
            if let saved = Self.persistTempImage(img) {
                self?.onSendToShelf?([saved], true)
            }
        }
        windows[win.pinID] = win
        activeCount = windows.count
        win.orderFrontRegardless()
    }

    func closeAllPins() {
        let current = Array(windows.values)
        windows.removeAll()
        activeCount = 0
        ShelfTooltipPanel.shared.hide()
        for win in current {
            win.onClosePin = nil
            win.dismissPin()
        }
    }

    private static func persistTempImage(_ image: NSImage) -> URL? {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return nil }
        let out = FileProcessorCache.uniqueURL(baseName: "Pin_\(Int(Date().timeIntervalSince1970))", ext: "png")
        do {
            try png.write(to: out)
            return out
        } catch {
            return nil
        }
    }

    static func selfTest() -> Bool {
        let spec = HotkeySpec.defaultScreenshot
        guard let data = try? JSONEncoder().encode(spec),
              let decoded = try? JSONDecoder().decode(HotkeySpec.self, from: data),
              decoded == spec,
              decoded.displayString == "⇧ ⌘ 2" else {
            return false
        }
        // Wide thin banner aspect-ratio preservation: 1000x80 at 2x -> 500x40 (not stretched to 500x80)
        let vis = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let fitted = PinWindow.fittedSize(forPixelSize: NSSize(width: 1000, height: 80), screenScale: 2.0, visibleFrame: vis)
        guard fitted == NSSize(width: 500, height: 40) else { return false }

        // Minimum zoom preserves aspect ratio strictly
        let scaled = PinWindow.scaledSize(baseSize: fitted, scaleFactor: 0.05)
        let ratio = scaled.size.width / max(1, scaled.size.height)
        guard abs(ratio - (500.0 / 40.0)) < 0.5 else { return false }

        // Upper clamp (4.0x) and unified close circle diameter
        let maxed = PinWindow.scaledSize(baseSize: fitted, scaleFactor: 9.0)
        guard maxed.clampedScale == 4.0,
              maxed.size == NSSize(width: 2000, height: 160),
              CircularCloseButton.diameter == 20 else { return false }

        // Multiplicative zoom keeps lower bound clamped cleanly and preserves ratio
        let pinchedDown = PinWindow.scaledSize(baseSize: fitted, scaleFactor: 1.0 * 0.1)
        let minExpected = max(0.2, 48.0 / max(1, max(fitted.width, fitted.height)))
        guard abs(pinchedDown.clampedScale - minExpected) < 0.0001 else { return false }
        let downRatio = pinchedDown.size.width / max(1, pinchedDown.size.height)
        guard abs(downRatio - (500.0 / 40.0)) < 0.5 else { return false }

        // In-place pinning origin matches captured rect for all 4 drag directions
        let screenRect = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let capPx = NSSize(width: 600, height: 400) // 300x200 at 2x
        let pDR = computeInPlaceOrigin(dragStart: NSPoint(x: 100, y: 500), dragEnd: NSPoint(x: 400, y: 300),
                                       didDrag: true, pixelSize: capPx, screenScale: 2.0, screenFrame: screenRect, visibleFrame: screenRect)
        let pUR = computeInPlaceOrigin(dragStart: NSPoint(x: 100, y: 300), dragEnd: NSPoint(x: 400, y: 500),
                                       didDrag: true, pixelSize: capPx, screenScale: 2.0, screenFrame: screenRect, visibleFrame: screenRect)
        let pDL = computeInPlaceOrigin(dragStart: NSPoint(x: 400, y: 500), dragEnd: NSPoint(x: 100, y: 300),
                                       didDrag: true, pixelSize: capPx, screenScale: 2.0, screenFrame: screenRect, visibleFrame: screenRect)
        let pUL = computeInPlaceOrigin(dragStart: NSPoint(x: 400, y: 300), dragEnd: NSPoint(x: 100, y: 500),
                                       didDrag: true, pixelSize: capPx, screenScale: 2.0, screenFrame: screenRect, visibleFrame: screenRect)
        let expected = NSPoint(x: 100, y: 300)
        guard pDR == expected, pUR == expected, pDL == expected, pUL == expected else { return false }

        // CaptureDragTracker ignores initial held button (from trigger click), tracks drag, and freezes on release
        var tracker = CaptureDragTracker(initialPoint: NSPoint(x: 50, y: 50), initiallyDown: true)
        tracker.sample(point: NSPoint(x: 60, y: 60), isDown: true) // ignored (still held)
        guard !tracker.didDrag, tracker.completedStart == nil else { return false }
        tracker.sample(point: NSPoint(x: 100, y: 100), isDown: false) // arms tracker
        tracker.sample(point: NSPoint(x: 200, y: 700), isDown: true)  // drag start
        tracker.sample(point: NSPoint(x: 350, y: 550), isDown: true)  // dragging
        tracker.sample(point: NSPoint(x: 500, y: 400), isDown: false) // release
        tracker.sample(point: NSPoint(x: 900, y: 900), isDown: false) // post-release drift must not move pin
        guard tracker.didDrag,
              tracker.completedStart == NSPoint(x: 200, y: 700),
              tracker.completedEnd == NSPoint(x: 500, y: 400) else { return false }
        let draggedOrigin = computeInPlaceOrigin(
            dragStart: tracker.completedStart!,
            dragEnd: tracker.completedEnd!,
            didDrag: true,
            pixelSize: NSSize(width: 600, height: 600),
            screenScale: 2.0,
            screenFrame: screenRect,
            visibleFrame: screenRect
        )
        guard draggedOrigin == NSPoint(x: 200, y: 400) else { return false }

        // Single-click window capture freezes click point with didDrag == false
        var clickTracker = CaptureDragTracker(initialPoint: NSPoint(x: 10, y: 10), initiallyDown: false)
        clickTracker.sample(point: NSPoint(x: 640, y: 420), isDown: true)
        clickTracker.sample(point: NSPoint(x: 641, y: 420), isDown: false)
        clickTracker.sample(point: NSPoint(x: 1200, y: 800), isDown: false)
        guard !clickTracker.didDrag,
              clickTracker.completedEnd == NSPoint(x: 641, y: 420) else { return false }

        return true
    }
}
