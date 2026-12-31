import AppKit
import Combine
import Foundation
import Darwin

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

    var shelfEnabled = true {
        didSet {
            if oldValue != shelfEnabled { windows.values.forEach { $0.setShelfEnabled(shelfEnabled) } }
        }
    }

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
        var isCancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return cancelled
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
    weak var groupShelf: ShelfController?
    private let flight = PinFlight()
    var animatingGroup: Bool { flight.running }
    var freePins: [PinWindow] { members(of: nil) }
    func members(of id: UUID?) -> [PinWindow] {
        let pins = windows.values.filter { $0.groupID == id }
        guard pins.count > 1 else { return Array(pins) }
        // Nonactivating panels can be omitted from NSApp.orderedWindows.
        let front = NSWindow.windowNumbers(options: [.allSpaces]) ?? []
        let ranks = Dictionary(uniqueKeysWithValues: front.enumerated().map { ($1.intValue, $0) })
        return pins.sorted { (ranks[$0.windowNumber] ?? Int.max) > (ranks[$1.windowNumber] ?? Int.max) }
    }
    func hasPins(_ id: UUID?) -> Bool { windows.values.contains { $0.groupID == id } }
    var looseCount: Int { windows.values.filter { $0.groupID == nil }.count }
    func bindLoosePins(to group: ShelfGroup) {
        guard looseCount > 0 else { return }
        let bound = Set(members(of: group.id).compactMap(\.memberID))
        var available = group.images.filter { !bound.contains($0.id) }
        for pin in freePins {
            guard let url = pin.unchangedURL,
                  let index = available.firstIndex(where: { $0.displayURL.standardizedFileURL == url.standardizedFileURL }) else { continue }
            pin.groupID = group.id
            pin.memberID = available.remove(at: index).id
        }
        syncGroups()
    }
    func unbind(_ id: UUID, members: Set<UUID>? = nil) {
        for win in windows.values where win.groupID == id {
            if let members, let member = win.memberID, !members.contains(member) { continue }
            win.groupID = nil
            win.memberID = nil
        }
        syncGroups()
    }
    func syncGroups() {
        let counts = Dictionary(grouping: windows.values, by: \.groupID).mapValues(\.count)
        for w in windows.values {
            let count = counts[w.groupID] ?? 1
            let scope = w.groupID == nil ? "\(count) 张未分组贴图" : "本组 \(count) 张贴图"
            w.updateFoldHint(FileProcessAction.collectPins.title + (count > 1 ? " · " + scope : ""))
        }
        groupShelf?.pinsChanged()
    }
    private var fileLoadGeneration: UInt64 = 0
    private let captureHolder = CaptureProcessHolder()
    private var activePollTimer: Timer?
    private var activeMonitors: [Any] = []

    init() {
        let defaults = UserDefaults.standard
        defaults.register(defaults: [
            Self.pinAfterKey: true,
            Self.copyAfterKey: false
        ])
        self.hotkey = HotkeySpec.load(forKey: Self.hotkeyDefaultsKey, fallback: .defaultScreenshot)
        self.pinAfterCapture = defaults.bool(forKey: Self.pinAfterKey)
        self.copyToClipboardAfterCapture = defaults.bool(forKey: Self.copyAfterKey)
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
        hotkeyRegistered = GlobalHotkeyCenter.shared.register(id: Self.hotkeyID, spec: hotkey, onRestore: { [weak self] restored in
            if let self, self.hotkeyRegistered != restored { self.hotkeyRegistered = restored }
        }) { [weak self] in
            self?.startInteractiveCapture()
        }
    }

    func startInteractiveCapture() {
        guard enabled, !isCapturing else { return }
        isCapturing = true
        let tempURL = FileProcessorCache.uniqueURL(
            baseName: "Screenshot_\(Int(Date().timeIntervalSince1970))",
            ext: "png"
        )
        let holder = captureHolder
        holder.reset()

        // Fallback for captures without selection metadata. The system overlay
        // can consume mouse events, and direct touch need not move the pointer.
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
            let capture = await Task.detached(priority: .userInitiated) { () -> Data? in
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                process.arguments = ["-i", "-x", "-t", "png", tempURL.path]
                guard holder.setIfNotCancelled(process) else { return nil }
                defer { holder.clear() }
                do {
                    try process.run()
                    // Disabling capture can race the interval before Process.run returns.
                    if holder.isCancelled, process.isRunning { process.terminate() }
                    process.waitUntilExit()
                } catch {
                    return nil
                }
                guard process.terminationStatus == 0, !holder.isCancelled else { return nil }
                return try? Data(contentsOf: tempURL)
            }.value

            tracker.sample(point: NSEvent.mouseLocation, isDown: isLeftButtonDown())
            self?.cleanupCaptureMonitors()

            guard let self else { return }
            self.isCapturing = false
            guard self.enabled, !holder.isCancelled else {
                try? FileManager.default.removeItem(at: tempURL)
                return
            }
            guard let capture, let image = NSImage(data: capture) else {
                try? FileManager.default.removeItem(at: tempURL)
                return
            }

            let pixelSize = PinWindow.bestPixelSize(of: image)
            let origin: NSPoint?
            let resolvedScreen: NSScreen?
            if let selection = Self.selectionPlacement(at: tempURL, pixelSize: pixelSize) {
                resolvedScreen = selection.screen
                origin = selection.origin
            } else if tracker.didDrag, let start = tracker.completedStart {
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

            var copied = false
            if self.copyToClipboardAfterCapture {
                let pb = NSPasteboard.general
                let item = NSPasteboardItem()
                if item.setData(capture, forType: .png) {
                    pb.clearContents()
                    copied = pb.writeObjects([item])
                }
            }
            // Keep the capture accessible when both post-capture options are off.
            if self.pinAfterCapture || !copied {
                self.pinImage(image, sourceURL: tempURL, originalPNG: capture, origin: origin, screen: resolvedScreen)
            } else {
                try? FileManager.default.removeItem(at: tempURL)
            }
        }
    }

    // Read the completed screenshot directly: Spotlight may not have indexed
    // it yet. Only selection captures have a crop that excludes window shadows.
    private static func captureAttribute(_ key: String, at url: URL) -> Any? {
        var bytes = [UInt8](repeating: 0, count: 1024)
        let count = bytes.withUnsafeMutableBytes {
            getxattr(url.path, "com.apple.metadata:" + key, $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW)
        }
        guard count > 0 else { return nil }
        return try? PropertyListSerialization.propertyList(from: Data(bytes.prefix(count)), format: nil)
    }

    static func selectionRect(_ values: [NSNumber], primaryTop: CGFloat) -> NSRect? {
        guard values.count == 4, values.allSatisfy({ $0.doubleValue.isFinite }) else { return nil }
        let width = values[2].doubleValue, height = values[3].doubleValue
        guard width > 0, height > 0 else { return nil }
        // The screenshot uses points from the primary screen's top left.
        return NSRect(x: values[0].doubleValue, y: primaryTop - values[1].doubleValue - height,
                      width: width, height: height)
    }

    private static func selectionPlacement(at url: URL, pixelSize: NSSize) -> (screen: NSScreen, origin: NSPoint)? {
        let screens = NSScreen.screens
        guard let top = screens.first?.frame.maxY,
              captureAttribute("kMDItemScreenCaptureType", at: url) as? String == "selection",
              let values = captureAttribute("kMDItemScreenCaptureGlobalRect", at: url) as? [NSNumber],
              let rect = selectionRect(values, primaryTop: top) else { return nil }
        func overlap(_ screen: NSScreen) -> CGFloat {
            let area = screen.frame.intersection(rect)
            return area.isNull ? 0 : area.width * area.height
        }
        guard let screen = screens.max(by: { overlap($0) < overlap($1) }), overlap(screen) > 0 else { return nil }
        let fitted = PinWindow.fittedSize(forPixelSize: pixelSize, screenScale: screen.backingScaleFactor,
                                          visibleFrame: screen.visibleFrame)
        // Keep the centre fixed even when the pin is resized to fit the screen.
        return (screen, NSPoint(x: rect.midX - fitted.width / 2, y: rect.midY - fitted.height / 2))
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

    func pinFile(_ url: URL, group: ShelfGroup? = nil, member: UUID? = nil) {
        guard enabled else { return }
        if let group, let member, let existing = windows.values.first(where: { $0.groupID == group.id && $0.memberID == member }) {
            existing.orderFrontRegardless()
            return
        }
        let generation = fileLoadGeneration
        Task { [weak self] in
            let (version, bytes) = await Task.detached(priority: .userInitiated) {
                let version = PinWindow.SourceVersion(url)
                return (version, try? Data(contentsOf: url))
            }.value
            guard let self, self.enabled, generation == self.fileLoadGeneration,
                  let data = bytes, let image = NSImage(data: data) else { return }
            let isPNG = data.starts(with: Self.pngSignature)
            let unchanged = version != nil && version == PinWindow.SourceVersion(url)
            let live = group.flatMap { self.groupShelf?.owns($0) == true && $0.members.contains(where: { $0.id == member }) ? $0 : nil }
            if let live, self.windows.values.contains(where: { $0.groupID == live.id && $0.memberID == member }) { return }
            self.pinImage(image, sourceURL: unchanged ? url : nil, originalPNG: isPNG ? data : nil,
                          group: live?.id, member: live == nil ? nil : member)
        }
    }

    @discardableResult
    func pinImage(_ image: NSImage, sourceURL: URL? = nil, originalPNG: Data? = nil, origin: NSPoint? = nil, screen: NSScreen? = nil,
                  group: UUID? = nil, member: UUID? = nil, deferred: Bool = false) -> PinWindow {
        let win = PinWindow(image: image, sourceURL: sourceURL, originalPNG: originalPNG, origin: origin, screen: screen)
        win.groupID = group
        win.memberID = member
        win.onFold = { [weak self, weak win] in
            guard let self, let win, self.shelfEnabled, self.windows[win.pinID] === win else { return }
            self.groupShelf?.collectPins(from: win)
        }
        win.onClosePin = { [weak self] id in
            guard let self else { return }
            if let w = self.windows[id] { self.groupShelf?.remember(w) }
            self.windows.removeValue(forKey: id)
            self.activeCount = self.windows.count
            self.syncGroups()
        }
        win.setShelfEnabled(shelfEnabled)
        windows[win.pinID] = win
        if !deferred {
            activeCount = windows.count
            win.orderFrontRegardless()
            syncGroups()
        }
        return win
    }

    func closeAllPins() {
        fileLoadGeneration &+= 1
        flight.finish()
        groupShelf?.snapshotGroupLayouts()
        let current = Array(windows.values)
        windows.removeAll()
        activeCount = 0
        ShelfTooltipPanel.shared.hide()
        for win in current {
            win.onClosePin = nil
            win.dismissPin()
        }
        syncGroups()
    }

    func finishFlight() { flight.finish() }

    func collect(_ pins: [PinWindow]) {
        ShelfTooltipPanel.shared.hide()
        flight.play(pins, folding: true) {}
        for win in pins {
            win.onClosePin = nil
            win.dismissPin()
            windows.removeValue(forKey: win.pinID)
        }
        activeCount = windows.count
        syncGroups()
    }

    nonisolated private static let pngSignature: [UInt8] = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]

    func restore(_ group: ShelfGroup, on screen: NSScreen, complete: @escaping (Int) -> Void) {
        let generation = fileLoadGeneration
        let images = group.images.sorted { (group.poses[$0.id]?.order ?? .max) < (group.poses[$1.id]?.order ?? .max) }
        let files = images.map { ($0.id, $0.displayURL) }
        let revision = group.revision
        Task { [weak self] in
            let loaded = await Task.detached(priority: .userInitiated) {
                files.compactMap { id, url -> (UUID, URL, PinWindow.SourceVersion?, NSImage, Data?)? in
                    let version = PinWindow.SourceVersion(url)
                    guard let data = try? Data(contentsOf: url), let image = NSImage(data: data),
                          image.isValid, image.size.width > 0, image.size.height > 0 else { return nil }
                    return (id, url, version, image, data.starts(with: Self.pngSignature) ? data : nil)
                }
            }.value
            guard let self, generation == self.fileLoadGeneration, self.shelfEnabled,
                  self.groupShelf?.owns(group) == true, group.revision == revision,
                  !self.hasPins(group.id) else { complete(-1); return }
            let fallback = NSScreen.screens.first(where: { $0 === screen }) ?? NSScreen.main ?? screen
            let area = fallback.visibleFrame.insetBy(dx: 28, dy: 40)
            let columns = max(1, Int(ceil(sqrt(Double(loaded.count)))))
            let rows = max(1, (loaded.count+columns-1)/columns)
            let cell = CGSize(width: area.width/CGFloat(columns), height: area.height/CGFloat(rows))
            var real = [PinWindow]()
            for (i, item) in loaded.enumerated() {
                let (id,url,version,image,png) = item
                let pose = group.poses[id]
                let target = NSScreen.screens.first { $0.materialDisplayID == pose?.display } ?? fallback
                let unchanged = version != nil && version == PinWindow.SourceVersion(url)
                let win = self.pinImage(image, sourceURL: unchanged ? url : nil, originalPNG: png,
                                        screen: target, group: group.id, member: id, deferred: true)
                if let pose, !pose.adjusted(to: target.frame).isEmpty {
                    win.positionForGroup(pose.adjusted(to: target.frame), opacity: pose.opacity)
                } else {
                    let factor = min(1, min(490, cell.width*0.88)/win.baseSize.width, min(355, cell.height*0.88)/win.baseSize.height)
                    let w = max(1, (win.baseSize.width*factor).rounded()), h = max(1, (win.baseSize.height*factor).rounded())
                    let x = area.minX + cell.width*(CGFloat(i%columns)+0.5)
                    let y = area.maxY - cell.height*(CGFloat(i/columns)+0.5)
                    win.positionForGroup(CGRect(x: (x-w/2).rounded(), y: (y-h/2).rounded(), width: w, height: h))
                }
                real.append(win)
            }
            self.activeCount = self.windows.count
            self.flight.play(real, folding: false) { [weak self] in
                for window in real where self?.windows[window.pinID] === window { window.orderFrontRegardless() }
            }
            self.syncGroups()
            complete(files.count - real.count)
        }
    }

    static func persistTempImage(_ image: NSImage, originalPNG: Data? = nil) -> URL? {
        guard let png = originalPNG ?? image.tiffRepresentation.flatMap({ NSBitmapImageRep(data: $0) })?
            .representation(using: .png, properties: [:]) else { return nil }
        let out = FileProcessorCache.uniqueURL(baseName: "Pin_\(Int(Date().timeIntervalSince1970))", ext: "png")
        do {
            try png.write(to: out, options: .atomic)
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

        // System selection coordinates are in points, including on Retina and
        // on displays above, below or to the left of the primary display.
        guard selectionRect([100, 400, 300, 200], primaryTop: 900) == NSRect(x: 100, y: 300, width: 300, height: 200),
              selectionRect([-420, -280, 300, 200], primaryTop: 900)?.origin == NSPoint(x: -420, y: 980),
              selectionRect([100, 1100, 300, 200], primaryTop: 900)?.origin == NSPoint(x: 100, y: -400),
              selectionRect([1, 2, 0, 4], primaryTop: 900) == nil,
              selectionRect([1, 2], primaryTop: 900) == nil else { return false }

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
