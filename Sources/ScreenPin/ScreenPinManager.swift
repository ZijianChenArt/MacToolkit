import AppKit
import Combine
import Foundation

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

    var onSendToShelf: (([URL]) -> Void)?

    private final class CaptureProcessHolder: @unchecked Sendable {
        let lock = NSLock()
        var process: Process?
        func set(_ proc: Process?) {
            lock.lock()
            process = proc
            lock.unlock()
        }
        func terminate() {
            lock.lock()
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

    func setEnabled(_ on: Bool) {
        enabled = on
        if on {
            registerHotkey()
        } else {
            hotkeyRegistered = true
            GlobalHotkeyCenter.shared.unregister(id: Self.hotkeyID)
            closeAllPins()
        }
    }

    func stop() {
        enabled = false
        captureHolder.terminate()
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

        // Track drag start/end during interactive capture so the pinned window stays in place.
        var dragStart: NSPoint?
        var dragEnd: NSPoint = NSEvent.mouseLocation
        var didDrag = false
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
        var monitors: [Any] = []
        let recordEvent: @MainActor (NSEvent) -> Void = { event in
            let pt = NSEvent.mouseLocation
            switch event.type {
            case .leftMouseDown:
                dragStart = pt
                dragEnd = pt
                didDrag = false
            case .leftMouseDragged:
                if dragStart == nil { dragStart = pt }
                dragEnd = pt
                if let s = dragStart, hypot(pt.x - s.x, pt.y - s.y) >= 4 {
                    didDrag = true
                }
            case .leftMouseUp:
                dragEnd = pt
                if let s = dragStart, hypot(pt.x - s.x, pt.y - s.y) >= 4 {
                    didDrag = true
                }
            default:
                break
            }
        }
        if let g = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { event in
            MainActor.assumeIsolated { recordEvent(event) }
        }) { monitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { event in
            MainActor.assumeIsolated { recordEvent(event) }
            return event
        }) { monitors.append(l) }

        Task { [weak self] in
            let exists = await Task.detached(priority: .userInitiated) { () -> Bool in
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                process.arguments = ["-i", "-x", tempURL.path]
                holder.set(process)
                defer { holder.set(nil) }
                do {
                    try process.run()
                    process.waitUntilExit()
                } catch {
                    return false
                }
                return FileManager.default.fileExists(atPath: tempURL.path)
            }.value

            for m in monitors { NSEvent.removeMonitor(m) }
            monitors.removeAll()

            guard let self else { return }
            self.isCapturing = false
            guard exists, let image = NSImage(contentsOf: tempURL) else { return }

            let pixelSize = PinWindow.bestPixelSize(of: image)
            let refPoint = dragEnd
            let targetScreen = NSScreen.screens.first { $0.frame.contains(refPoint) } ?? NSScreen.main
            let origin: NSPoint?
            if let screen = targetScreen {
                if didDrag, let start = dragStart {
                    origin = Self.computeInPlaceOrigin(
                        dragStart: start,
                        dragEnd: dragEnd,
                        didDrag: true,
                        pixelSize: pixelSize,
                        screenScale: screen.backingScaleFactor,
                        screenFrame: screen.frame,
                        visibleFrame: screen.visibleFrame
                    )
                } else {
                    let fitted = PinWindow.fittedSize(
                        forPixelSize: pixelSize,
                        screenScale: screen.backingScaleFactor,
                        visibleFrame: screen.visibleFrame
                    )
                    origin = Self.windowCaptureOrigin(at: dragEnd, imageSize: fitted, screen: screen)
                }
            } else {
                origin = nil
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
                self.onSendToShelf?([tempURL])
            }
            if shouldPin {
                self.pinImage(image, sourceURL: tempURL, origin: origin)
            } else if self.copyToClipboardAfterCapture {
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
        for info in list {
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let bounds = info[kCGWindowBounds as String] as? [String: CGFloat],
                  let bx = bounds["X"], let by = bounds["Y"],
                  let bw = bounds["Width"], let bh = bounds["Height"],
                  bw >= 32, bh >= 32 else { continue }
            let cgRect = CGRect(x: bx, y: by, width: bw, height: bh)
            guard cgRect.contains(cgPoint) else { continue }
            let appKitRect = NSRect(x: bx, y: primaryMaxY - by - bh, width: bw, height: bh)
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

    func pinImage(_ image: NSImage, sourceURL: URL? = nil, origin: NSPoint? = nil) {
        let win = PinWindow(image: image, sourceURL: sourceURL, origin: origin)
        win.onClosePin = { [weak self] id in
            self?.windows.removeValue(forKey: id)
            self?.activeCount = self?.windows.count ?? 0
        }
        win.onSendToShelf = { [weak self] img, existingURL in
            if let existingURL, FileManager.default.fileExists(atPath: existingURL.path) {
                self?.onSendToShelf?([existingURL])
                return
            }
            if let saved = Self.persistTempImage(img) {
                self?.onSendToShelf?([saved])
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
            win.orderOut(nil)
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
              CircularCloseButton.diameter == 18 else { return false }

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

        return true
    }
}
