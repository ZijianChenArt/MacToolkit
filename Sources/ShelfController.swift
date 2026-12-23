import AppKit
import Combine

// Entries live only for the current session. A Finder drop does not transfer ownership.
struct ShelfFile: Identifiable {
    let id = UUID()
    let url: URL
    let reference: NSURL?
    // Keep the original drop URL in protected locations. Avoid file references,
    // existence probes and Quick Look requests that can touch the parent folder.
    static func isCloudLocation(_ url: URL) -> Bool {
        let path = url.standardized.path.lowercased()
        let library = NSHomeDirectory().lowercased() + "/library/"
        return ["mobile documents", "cloudstorage"].contains {
            path == library + $0 || path.hasPrefix(library + $0 + "/")
        }
    }
    static func usesPathOnly(_ url: URL) -> Bool {
        let path = url.standardized.path.lowercased()
        let home = NSHomeDirectory().lowercased()
        return isCloudLocation(url) || path == "/volumes" || path.hasPrefix("/volumes/") ||
            ["desktop", "documents", "downloads"].contains {
                let root = home + "/" + $0
                return path == root || path.hasPrefix(root + "/")
            }
    }
    // Owned only by a live shelf entry. Do not cache by path after removal.
    final class Preview {
        var frame: CGImage?
    }
    let preview = Preview()
    let fromDock: Bool
    init(_ url: URL, fromDock: Bool = false) {
        self.fromDock = fromDock
        self.url = url
        reference = (fromDock || Self.usesPathOnly(url)) ? nil : (url as NSURL).fileReferenceURL() as NSURL?
    }
    var resolved: URL? {
        if let reference { return reference.filePathURL }
        return url
    }
    var displayURL: URL { resolved ?? url }
}

struct ShelfList {
    private(set) var files: [ShelfFile] = []
    mutating func add(_ urls: [URL], fromDock: Bool = false, supplied: [URL: CGImage] = [:]) {
        // Keep each new batch together at the front, including on a previously full page.
        var seen = Set<URL>()
        let added = urls.compactMap { url -> ShelfFile? in
            guard url.isFileURL, seen.insert(url.standardizedFileURL).inserted else { return nil }
            let file = ShelfFile(url, fromDock: fromDock)
            if fromDock {
                file.preview.frame = supplied[url] ?? files.first(where: { $0.url == url })?.preview.frame
            }
            return file
        }
        files = added + files.filter { !seen.contains($0.displayURL.standardizedFileURL) }
    }
    mutating func remove(_ ids: Set<UUID>) {
        files.removeAll { ids.contains($0.id) }
    }
    mutating func finish(_ ids: Set<UUID>, operation: NSDragOperation) {
        // A session also ends on Escape and rejected drops, in which case its mask is empty.
        guard !operation.isEmpty, !operation.contains(.delete) else { return }
        remove(ids)
    }
}

enum ShelfLayout {
    static let compactGlassOpacity: CGFloat = 0.40
    static let panelWidth: CGFloat = 496
    static let contentHeight: CGFloat = 144
    static let previewHeight: CGFloat = 108
    static let badgeHeight: CGFloat = 24
    static let countWing: CGFloat = 40
    static let topGap: CGFloat = 4
    static let sidePause: TimeInterval = 0.055
    static let pageSize = 5
}

struct ShelfAnchor {
    let center: CGFloat
    let top: CGFloat
    let neck: CGFloat
    let cameraHeight: CGFloat
    let panelTop: CGFloat
    let trigger: NSRect
    let badge: NSRect
    let hasNotch: Bool
    let hover: NSRect
    let approach: NSRect

    @MainActor init(_ screen: NSScreen) {
        let left = screen.auxiliaryTopLeftArea
        let right = screen.auxiliaryTopRightArea
        let width = (right?.minX ?? 0) - (left?.maxX ?? 0)
        let notch = left != nil && right != nil && width > 0 && width < 400 && screen.safeAreaInsets.top > 0
        hasNotch = notch
        let x = notch ? ((left?.maxX ?? 0) + width / 2) : screen.frame.midX
        center = x.rounded()
        cameraHeight = notch ? ceil(screen.safeAreaInsets.top) : 0
        panelTop = screen.frame.maxY - (notch ? 0 : ShelfLayout.topGap)
        top = panelTop - cameraHeight
        neck = notch ? width : 122

        // The count occupies only the right side, never a row below the camera.
        // External displays keep a separate, centered capsule.
        badge = notch
            ? NSRect(x: center - width / 2, y: top, width: width + ShelfLayout.countWing, height: cameraHeight)
            : NSRect(x: center - 50, y: top - ShelfLayout.badgeHeight, width: 100, height: ShelfLayout.badgeHeight)
        // These two regions only observe movement. The outer one is for a pointer
        // already travelling toward the badge, never for a stationary pointer.
        let hoverBottom = top - 68
        hover = NSRect(x: badge.minX - 40, y: hoverBottom, width: badge.width + 80,
                       height: screen.frame.maxY - hoverBottom)
        approach = NSRect(x: hover.minX - 24, y: hover.minY - 42,
                          width: hover.width + 48, height: hover.height + 42)
        let zoneWidth = notch ? max(260, neck + 118) : 256
        let bottom = top - (notch ? 96 : 128)
        // Allow a fast file drag to land against the screen edge, including the gap.
        trigger = NSRect(x: center - zoneWidth / 2, y: bottom,
                         width: zoneWidth, height: screen.frame.maxY - bottom)
    }
    func frame(height: CGFloat) -> NSRect {
        // Reserve space on both sides of wider camera housings.
        let width = hasNotch ? max(ShelfLayout.panelWidth, ceil(neck / 2) * 2 + 284) : ShelfLayout.panelWidth
        return NSRect(x: center - width / 2, y: top - height,
                      width: width, height: height + cameraHeight)
    }

    enum Arrival { case open, settle, ignore }

    // Only the visible target and a narrow strip below it accept a pause.
    // The larger hover rectangle still keeps an already open panel alive.
    func acceptsPause(at point: NSPoint) -> Bool {
        point.x >= badge.minX && point.x < badge.maxX &&
        point.y >= badge.minY - 6 && point.y < approach.maxY
    }

    func arrival(at point: NSPoint, from previous: NSPoint?, elapsed: TimeInterval) -> Arrival {
        guard approach.contains(point) else { return .ignore }
        let close = acceptsPause(at: point)
        guard let previous, elapsed >= 0, elapsed < 0.16 else {
            if badge.contains(point) { return .open }
            return close ? .settle : .ignore
        }
        let dx = point.x - previous.x
        let dy = point.y - previous.y
        guard dy > 0, dy * 2 >= abs(dx) else { return close ? .settle : .ignore }
        if close { return .open }

        // Limit the effect of one-pixel jitter at high mouse polling rates.
        // Only upward speed buys extra reach, smoothly from 450 to 1100 pt/s.
        let speed = dy / max(elapsed, 0.008)
        let reach = min(1, (speed - 450) / 650)
        guard reach > 0 else { return .ignore }
        let distance = max(0, badge.minY - point.y)
        guard distance <= 6 + reach * (badge.minY - approach.minY - 6) else { return .ignore }
        let landingX = point.x + dx * distance / dy
        return abs(landingX - badge.midX) <= badge.width / 2 + 12 * reach ? .open : .ignore
    }
}

@MainActor
final class ShelfController: NSObject, ObservableObject {
    @Published private(set) var count = 0
    private var list = ShelfList()
    private var enabled = false
    private var monitors: [Any] = []
    private var hoverMonitors: [Any] = []
    private weak var hoverDisplay: ShelfDisplay?
    private var hoverWork: DispatchWorkItem?
    private var lastMotion: (point: NSPoint, time: TimeInterval)?
    private var displays: [ShelfDisplay] = []
    private weak var active: ShelfDisplay?
    private var dismissWork: DispatchWorkItem?
    private var dragGeneration = 0
    private var closeAfterPreview = false
    private var pointerLocation: () -> NSPoint = { NSEvent.mouseLocation }
    private var keyboardIdle: () -> TimeInterval = {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
    }
    private var exporting = Set<UUID>()
    private var dropWatch: Timer?
    private var detectionRetry: Timer?
    private var receivingSequence: Int?
    private var preparingDrop = false
    private var armed = false
    private var dragChange = 0
    private var dragOriginWindow: Int?
    private var dockDrag = false
    private let dragBoard = NSPasteboard(name: .drag)

    func setEnabled(_ enabled: Bool) {
        guard enabled != self.enabled || (!enabled && !displays.isEmpty) else { return }
        guard enabled else { stop(); return }
        self.enabled = true
        configureDisplays()
        NotificationCenter.default.addObserver(self, selector: #selector(configureDisplays),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(configureDisplays),
            name: NSWorkspace.didWakeNotification, object: nil)
        dragChange = dragBoard.changeCount
        let mask: NSEvent.EventTypeMask = [.leftMouseDragged, .leftMouseUp, .leftMouseDown, .rightMouseDown]
        if let observer = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
            self?.observe(event)
        }) { monitors.append(observer) }
        if let observer = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            self?.observe(event)
            return event
        }) { monitors.append(observer) }
    }

    func preview() {
        if displays.isEmpty { configureDisplays() }
        let target = displays.first { $0.screen.frame.contains(NSEvent.mouseLocation) } ?? displays.first
        guard let target else { return }
        show(target, incoming: false, requestFocus: true)
        closeAfterPreview = true
        dismiss(after: 4)
    }

    func stop() {
        enabled = false
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors.removeAll()
        disposeDisplays()
    }

    private func disposeDisplays() {
        dragOriginWindow = nil
        endTargets()
        stopHover()
        exporting.removeAll()
        dismissWork?.cancel()
        dismissWork = nil
        active = nil
        closeAfterPreview = false
        displays.forEach { $0.dispose() }
        displays.removeAll()
    }

    @objc private func configureDisplays() {
        disposeDisplays()
        displays = NSScreen.screens.map { ShelfDisplay(screen: $0, owner: self) }
        refreshBadges()
    }

    private func observe(_ event: NSEvent) {
        guard enabled, exporting.isEmpty else { return }
        switch event.type {
        case .leftMouseDown, .rightMouseDown:
            clearHover()
            lastMotion = nil
            stopDetectionRetry()
            if armed { endTargets() }
            dragOriginWindow = event.type == .leftMouseDown ? event.windowNumber : nil
            if let active, !active.contains(pointerLocation()) { collapse() }
        case .leftMouseDragged:
            guard !armed else { return }
            // Dock stacks use a per-drag pasteboard, leaving .drag unchanged.
            // Check the source window once, only after a drag has actually begun.
            // The destination still validates the real pasteboard and file URLs.
            if let origin = dragOriginWindow {
                dragOriginWindow = nil
                if Self.isDockWindow(origin > 0 ? origin : event.windowNumber) {
                    armDropTargets(fromDock: true)
                    return
                }
            }
            detectFileDrag()
            // A source can publish the drag types after the last motion event.
            // Recheck briefly while the button is down, never while idle.
            guard !armed, detectionRetry == nil else { return }
            let deadline = ProcessInfo.processInfo.systemUptime + 0.5
            let retry = Timer(timeInterval: 0.04, repeats: true) { [weak self] timer in
                MainActor.assumeIsolated {
                    guard let self, NSEvent.pressedMouseButtons & 1 != 0,
                          ProcessInfo.processInfo.systemUptime < deadline else {
                        timer.invalidate()
                        self?.detectionRetry = nil
                        return
                    }
                    self.detectFileDrag()
                }
            }
            RunLoop.main.add(retry, forMode: .common)
            detectionRetry = retry
        case .leftMouseUp:
            dragOriginWindow = nil
            stopDetectionRetry()
            dragChange = dragBoard.changeCount
            if armed { disarmAfterMouseUp() }
        default: break
        }
    }

    private func stopDetectionRetry() {
        detectionRetry?.invalidate()
        detectionRetry = nil
    }

    private static func isDockWindow(_ number: Int) -> Bool {
        guard number > 0, let id = CGWindowID(exactly: number),
              let windows = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]],
              let pid = windows.first?[kCGWindowOwnerPID as String] as? pid_t else { return false }
        return NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.apple.dock"
    }

    private func detectFileDrag() {
        guard enabled, !armed, exporting.isEmpty else { return }
        let change = dragBoard.changeCount
        guard change != dragChange, dragBoard.types?.contains(.fileURL) == true else { return }
        dragChange = change
        armDropTargets()
    }

    private func armDropTargets(fromDock: Bool = false) {
        dockDrag = fromDock
        stopDetectionRetry()
        dragGeneration &+= 1
        armed = true
        clearHover()
        displays.forEach { $0.arm() }
        // Some source apps swallow mouse-up. Only run this failsafe during a live file drag.
        let timer = Timer(timeInterval: 0.22, repeats: true) { [weak self] timer in
            guard NSEvent.pressedMouseButtons & 1 == 0 else { return }
            timer.invalidate()
            MainActor.assumeIsolated { self?.disarmAfterMouseUp() }
        }
        RunLoop.main.add(timer, forMode: .common)
        dropWatch = timer
    }

    fileprivate func receiving(_ sequence: Int, preparing: Bool = false) {
        receivingSequence = sequence
        if preparing { preparingDrop = true }
    }

    fileprivate func dragEnded(_ sequence: Int) {
        guard receivingSequence == sequence else { return }
        let generation = dragGeneration
        DispatchQueue.main.async { [weak self] in
            guard let self, self.dragGeneration == generation,
                  self.receivingSequence == sequence else { return }
            self.endTargets()
        }
    }

    private func disarmAfterMouseUp() {
        // Mouse-up can reach the monitor well before AppKit delivers prepare/perform.
        // An entered drag ends via the destination callbacks. This is only a fallback
        // for a cancelled drag or a source that never calls back.
        let generation = dragGeneration
        let grace = receivingSequence == nil ? 0.25 : 1.5
        DispatchQueue.main.asyncAfter(deadline: .now() + grace) { [weak self] in
            guard let self, self.dragGeneration == generation, !self.preparingDrop,
                  NSEvent.pressedMouseButtons & 1 == 0 else { return }
            if grace < 1, self.receivingSequence != nil { self.disarmAfterMouseUp(); return }
            self.endTargets()
        }
    }

    private func endTargets() {
        stopDetectionRetry()
        dragGeneration &+= 1
        receivingSequence = nil
        preparingDrop = false
        dockDrag = false
        let wasArmed = armed
        armed = false
        dropWatch?.invalidate()
        dropWatch = nil
        for display in displays { display.disarm() }
        if active?.incoming == true { collapse() }
        if wasArmed { refreshBadges() }
    }

    private func refreshBadges() {
        if count != list.files.count { count = list.files.count }
        if enabled && count > 0 { startHover() } else { stopHover() }
        for display in displays {
            let folder = count == 1 && list.files.first?.url.hasDirectoryPath == true
            display.badgeView.update(count, folder: folder)
            display.caption?.update(count, folder: folder)
            if !display.panel.isVisible { display.canvas.discardStaleContent(for: list.files) }
            if enabled && count > 0 && !armed && display !== active && !display.closing {
                if !display.badge.isVisible {
                    display.awaitExit = !display.canReverseClose && display.anchor.hover.contains(pointerLocation())
                    display.canReverseClose = false
                    display.badge.orderFrontRegardless()
                }
            } else {
                display.badge.orderOut(nil)
            }
        }
    }

    // A transparent window across the notch would swallow clicks on the menu bar or the
    // frontmost document. Observe movement only while an item can actually be retrieved.
    private func startHover() {
        guard hoverMonitors.isEmpty else { return }
        if let token = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved, handler: { [weak self] event in
            self?.hoverMoved(NSEvent.mouseLocation, time: event.timestamp)
        }) { hoverMonitors.append(token) }
        if let token = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved, handler: { [weak self] event in
            let location = event.locationInWindow
            self?.hoverMoved(event.window?.convertPoint(toScreen: location) ?? location, time: event.timestamp)
            return event
        }) { hoverMonitors.append(token) }
    }

    private func clearHover() {
        hoverWork?.cancel()
        hoverWork = nil
        hoverDisplay = nil
    }

    private func stopHover() {
        clearHover()
        lastMotion = nil
        hoverMonitors.forEach { NSEvent.removeMonitor($0) }
        hoverMonitors.removeAll()
    }

    private func hoverMoved(_ point: NSPoint, time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        if let active { trackPointer(active) }
        guard !armed, exporting.isEmpty, count > 0 else { return }
        let previous = lastMotion
        lastMotion = (point, time)
        for display in displays where display.awaitExit && !display.anchor.hover.contains(point) {
            display.awaitExit = false
        }
        guard let next = displays.first(where: {
            $0 !== active && $0.anchor.approach.contains(point) && $0.canRetrieve
        }) else { clearHover(); return }
        let movement = next.anchor.arrival(at: point, from: previous?.point, elapsed: time - (previous?.time ?? time))
        if movement == .settle && next === hoverDisplay && previous?.point == point { return }
        clearHover()
        guard movement != .ignore, NSEvent.pressedMouseButtons == 0 else { return }
        if movement == .open {
            revealFiles(next)
            return
        }
        // Only ambiguous, lateral motion needs a short pause. A new upward
        // movement bypasses this work item immediately.
        hoverDisplay = next
        let task = DispatchWorkItem { [weak self, weak next] in
            guard let self, let next, self.hoverDisplay === next else { return }
            self.clearHover()
            guard next.canRetrieve, !self.armed, self.exporting.isEmpty,
                  next.anchor.acceptsPause(at: self.pointerLocation()), NSEvent.pressedMouseButtons == 0 else { return }
            self.revealFiles(next)
        }
        hoverWork = task
        DispatchQueue.main.asyncAfter(deadline: .now() + ShelfLayout.sidePause, execute: task)
    }

    private func revealFiles(_ display: ShelfDisplay) {
        // Ask once on intentional entry, never on mouse movement within the
        // panel. Leave active typing and the settings field editor alone.
        let focus = keyboardIdle() >= 0.5 && !(NSApp.keyWindow?.firstResponder is NSTextView)
        show(display, incoming: false, requestFocus: focus)
        trackPointer(display)
    }

    fileprivate func show(_ display: ShelfDisplay, incoming: Bool, dropped: Bool = false, requestFocus: Bool = false) {
        guard exporting.isEmpty, displays.contains(where: { $0 === display }) else { return }
        clearHover()
        if active !== display { collapse() }
        cancelDismiss()
        closeAfterPreview = false
        active = display
        display.open(files: list.files, incoming: incoming, allowDrop: enabled, dropped: dropped, requestFocus: requestFocus)
    }

    private func cancelDismiss() {
        dismissWork?.cancel()
        dismissWork = nil
    }

    private func dismiss(after seconds: TimeInterval) {
        guard let display = active else { return }
        cancelDismiss()
        let item = DispatchWorkItem { [weak self, weak display] in
            guard let self, let display, display === self.active else { return }
            self.dismissWork = nil
            self.closeAfterPreview = false
            guard !display.contains(self.pointerLocation()) else { return }
            self.collapse(automatic: true)
        }
        dismissWork = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    fileprivate func collapse(automatic: Bool = false) {
        guard let current = active, exporting.isEmpty else { return }
        cancelDismiss()
        // A dwell on the other screen can overlap this display's delayed close.
        // Let its pending hover finish even if the pointer has stopped moving.
        if hoverDisplay === current { clearHover() }
        closeAfterPreview = false
        active = nil
        current.canReverseClose = automatic && !current.incoming && count > 0
        current.close { [weak self] in
            guard let self else { return }
            if self.enabled { self.refreshBadges() }
            else { self.disposeDisplays() }
        }
    }

    // AppKit may deliver an exit from the old drag window after the files have appeared.
    // The current screen position, not that stale event's direction, owns dismissal.
    fileprivate func trackPointer(_ display: ShelfDisplay) {
        guard display === active, !display.incoming, exporting.isEmpty, !closeAfterPreview else { return }
        if display.contains(pointerLocation()) { cancelDismiss() }
        else if dismissWork == nil { dismiss(after: 0.35) }
    }

    fileprivate func leaveDrop(_ display: ShelfDisplay) {
        guard display === active, display.incoming else { return }
        dismiss(after: 0.35)
    }

    fileprivate func cancelPanel(_ display: ShelfDisplay) {
        guard display === active, exporting.isEmpty, !preparingDrop else { return }
        if display.incoming, let sequence = receivingSequence {
            // A key nonactivating panel may receive Escape instead of Finder.
            // Reject this sequence everywhere, retaining the transparent target
            // until mouse-up so a release can't land on the window underneath.
            for screen in displays {
                screen.completedDrag = sequence
                screen.cue?.isHidden = true
            }
        } else if armed { return }
        collapse()
    }

    fileprivate func accept(_ urls: [URL], from display: ShelfDisplay, sender: NSDraggingInfo? = nil) -> Bool {
        guard enabled, !urls.isEmpty, exporting.isEmpty, displays.contains(where: { $0 === display }) else { return false }
        // Snapshot file URLs before returning to the source. Resolving references, fetching
        // icons and changing windows can wait until AppKit has the result of the drop.
        let generation = dragGeneration
        let fromDock = dockDrag
        var supplied = [URL: CGImage]()
        if fromDock, let sender {
            // Retain only actual image pixels. Opaque drag-session surfaces expire
            // on release and must never be used as file access credentials.
            sender.enumerateDraggingItems(options: [], for: nil, classes: [NSURL.self],
                searchOptions: [.urlReadingFileURLsOnly: true]) { item, _, _ in
                guard let url = item.item as? URL,
                      let icon = item.imageComponents?.first(where: { $0.key == .icon }),
                      let contents = icon.contents else { return }
                let frame: CGImage?
                if let image = contents as? NSImage {
                    frame = image.representations.compactMap { ($0 as? NSBitmapImageRep)?.cgImage }.max { $0.width < $1.width }
                } else if CFGetTypeID(contents as CFTypeRef) == CGImage.typeID {
                    frame = (contents as! CGImage)
                } else { return }
                if let frame, (48...512).contains(max(frame.width, frame.height)) { supplied[url] = frame }
            }
        }
        DispatchQueue.main.async { [weak self, weak display] in
            guard let self else { return }
            self.list.add(urls, fromDock: fromDock, supplied: supplied)
            if self.dragGeneration == generation, let display, self.enabled {
                self.show(display, incoming: false, dropped: true)
                self.endTargets()
                self.trackPointer(display)
            }
            self.refreshBadges()
        }
        return true
    }

    func remove(_ ids: Set<UUID>) {
        guard exporting.isEmpty else { return }
        list.remove(ids)
        updateList()
    }

    private func updateList() {
        refreshBadges()
        if count == 0 { collapse() }
        else { active?.canvas.present(files: list.files, incoming: false, reusePage: true) }
    }

    func beginExport(_ ids: Set<UUID>) -> Bool {
        guard enabled, !ids.isEmpty, exporting.isEmpty else { return false }
        cancelDismiss()
        closeAfterPreview = false
        exporting = ids
        return true
    }

    func endExport(_ operation: NSDragOperation) {
        let ids = exporting
        exporting.removeAll()
        dragChange = dragBoard.changeCount
        list.finish(ids, operation: operation)
        updateList()
        if let display = active { trackPointer(display) }
    }

    static func selfTest() -> Bool {
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        for name in ["Desktop", "Documents", "Downloads", "Library/Mobile Documents/com~apple~CloudDocs/Desktop"] {
            let item = home.appending(path: name + "/example.txt", directoryHint: .notDirectory)
            guard ShelfFile.usesPathOnly(item) else { return false }
        }
        guard !ShelfFile.usesPathOnly(home.appending(path: "Desktop-other/example.txt", directoryHint: .notDirectory)) else { return false }
        for folder in ["Library/Mobile Documents/com~apple~CloudDocs/Art", "Library/CloudStorage/Example"] {
            let cloud = home.appending(path: folder + "/test.png", directoryHint: .notDirectory)
            guard ShelfFile.isCloudLocation(cloud), ShelfFile(cloud).reference == nil else { return false }
        }
        var items = ShelfList()
        let first = URL(fileURLWithPath: "/tmp/shelf-one")
        let second = URL(fileURLWithPath: "/tmp/shelf-two")
        items.add([first], fromDock: true)
        guard items.files.first?.fromDock == true, items.files.first?.reference == nil else { return false }
        items.add([first, second, first, URL(string: "https://example.com")!])
        guard items.files.count == 2, !items.files[0].fromDock else { return false }
        let id = items.files[0].id
        items.finish([id], operation: [])
        guard items.files.count == 2 else { return false }
        items.finish([id], operation: .copy)
        guard items.files.map(\.url) == [second] else { return false }
        items.add([first])
        items.finish(Set(items.files.map(\.id)), operation: .move)
        return items.files.isEmpty
    }
}

@MainActor
private final class ShelfPanel: NSPanel {
    private var permitsFocus = false
    override var canBecomeKey: Bool { permitsFocus }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    init(frame: NSRect, view: NSView) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isMovable = false
        becomesKeyOnlyIfNeeded = true
        animationBehavior = .none
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)
        collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .transient, .ignoresCycle]
        contentView = view
        setFrame(frame, display: false)
    }

    // Keep the drag receiver above the glass. makeKeyAndOrderFront would
    // reorder the two panels and can break a drop already in progress.
    func focusForInteraction() {
        guard isVisible, contentView is ShelfCanvas, !isKeyWindow,
              NSApp.modalWindow == nil,
              !NSApp.windows.contains(where: { $0.attachedSheet != nil }) else { return }
        permitsFocus = true
        makeKey()
        permitsFocus = isKeyWindow
    }

    override func resignKey() {
        super.resignKey()
        permitsFocus = false
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 53, isKeyWindow, contentView is ShelfCanvas {
            cancelOperation(nil)
            return
        }
        if event.type == .leftMouseDown && !ignoresMouseEvents { focusForInteraction() }
        super.sendEvent(event)
    }

    override func cancelOperation(_ sender: Any?) {
        guard let display = (contentView as? ShelfCanvas)?.display else {
            super.cancelOperation(sender)
            return
        }
        display.owner?.cancelPanel(display)
    }
}

@MainActor
private final class ShelfDisplay {
    let screen: NSScreen
    let anchor: ShelfAnchor
    let panel: ShelfPanel
    let target: ShelfPanel
    let badge: ShelfPanel
    let badgeView: ShelfBadge
    let cue: ShelfCapsule?
    let caption: ShelfCapsule?
    let canvas = ShelfCanvas()
    weak var owner: ShelfController?
    var incoming = false
    var closing = false
    var awaitExit = false
    var canReverseClose = false
    var canRetrieve: Bool { !awaitExit && (badge.isVisible || (closing && canReverseClose)) }
    var completedDrag: Int?

    func contains(_ point: NSPoint) -> Bool {
        panel.frame.contains(point) || anchor.hover.contains(point) ||
        anchor.badge.contains(point) || anchor.trigger.contains(point)
    }

    init(screen: NSScreen, owner: ShelfController) {
        self.screen = screen
        self.owner = owner
        let a = ShelfAnchor(screen)
        anchor = a
        let receiver = ShelfDropView()
        badgeView = ShelfBadge(anchor: a)
        caption = a.hasNotch ? nil : ShelfCapsule(frame: NSRect(origin: .zero, size: a.badge.size),
                                                  hint: false, captionOnly: true)
        if a.hasNotch { cue = nil } else {
            let pill = ShelfCapsule(frame: NSRect(x: (a.trigger.width - a.neck) / 2,
                y: a.panelTop - a.trigger.minY - 32, width: a.neck, height: 32), hint: true)
            receiver.addSubview(pill)
            cue = pill
        }
        target = ShelfPanel(frame: a.trigger, view: receiver)
        // Keep AppKit's original drag destination above the animation for the entire drop.
        target.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 3)
        target.backgroundColor = NSColor.black.withAlphaComponent(0.01)
        badge = ShelfPanel(frame: a.badge, view: badgeView)
        badge.acceptsMouseMovedEvents = true
        panel = ShelfPanel(frame: a.frame(height: ShelfLayout.contentHeight), view: canvas)
        // Let AppKit follow the visible glass silhouette, never the drop target.
        panel.hasShadow = true
        panel.acceptsMouseMovedEvents = true
        receiver.display = self
        canvas.display = self
        canvas.owner = owner
        canvas.neck = a.neck
        canvas.floating = !a.hasNotch
        canvas.cameraHeight = a.cameraHeight
        if let caption {
            caption.alphaValue = 0
            canvas.addSubview(caption)
            canvas.compactCaption = caption
        }
        badgeView.activate = { [weak self] in
            guard let self, self.badge.isVisible else { return }
            self.owner?.show(self, incoming: false, requestFocus: true)
        }
    }

    func arm() {
        completedDrag = nil
        badge.orderOut(nil)
        setTargetFrame(panel.isVisible && !closing ? anchor.trigger.union(panel.frame) : anchor.trigger)
        cue?.isHidden = panel.isVisible
        cue?.alphaValue = 1
        target.orderFrontRegardless()
        guard let cue, !cue.isHidden, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        cue.alphaValue = 0.1
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            cue.animator().alphaValue = 1
        }
    }

    private func setTargetFrame(_ frame: NSRect) {
        if target.frame != frame { target.setFrame(frame, display: false) }
        cue?.setFrameOrigin(NSPoint(x: (frame.width - anchor.neck) / 2,
                                    y: anchor.panelTop - frame.minY - 32))
    }

    func disarm() {
        target.orderOut(nil)
        setTargetFrame(anchor.trigger)
    }

    func open(files: [ShelfFile], incoming: Bool, allowDrop: Bool, dropped: Bool, requestFocus: Bool = false) {
        let expanded = panel.isVisible && !closing
        if expanded && self.incoming == incoming && !dropped {
            if requestFocus { panel.focusForInteraction() }
            return
        }
        self.incoming = incoming
        let retrieving = !incoming && !files.isEmpty && !dropped
        canReverseClose = false
        closing = false
        cue?.isHidden = true
        if !expanded {
            canvas.compactExtension = retrieving && !anchor.hasNotch ? ShelfLayout.badgeHeight : 0
            canvas.compactRight = retrieving && anchor.hasNotch ? ShelfLayout.countWing : 0
            canvas.neck = anchor.hasNotch || incoming ? anchor.neck : anchor.badge.width
        }
        let frame = anchor.frame(height: anchor.hasNotch || (!incoming && files.isEmpty) ? ShelfLayout.previewHeight : ShelfLayout.contentHeight)
        let routed = incoming && target.isVisible
        if routed { setTargetFrame(anchor.trigger.union(frame)) }
        panel.ignoresMouseEvents = routed
        if !allowDrop || routed { canvas.unregisterDraggedTypes() }
        else if canvas.registeredDraggedTypes.isEmpty { canvas.registerForDraggedTypes([.fileURL]) }
        panel.setFrame(frame, display: false)
        canvas.present(files: files, incoming: incoming, dropped: dropped, reusePage: retrieving)
        // Complete the key transition at compact size, before the first
        // expansion tick. Never put the glass on top of the drag receiver.
        panel.orderFrontRegardless()
        if incoming || requestFocus { panel.focusForInteraction() }
        badge.orderOut(nil)
        if !expanded { canvas.expand(retrieving: retrieving) }
    }

    func close(completion: @escaping () -> Void) {
        incoming = false
        closing = true
        if target.isVisible && completedDrag == nil { setTargetFrame(anchor.trigger) }
        let returningToBadge = !target.isVisible && (owner?.count ?? 0) > 0
        canvas.compactExtension = returningToBadge && !anchor.hasNotch ? ShelfLayout.badgeHeight : 0
        canvas.compactRight = returningToBadge && anchor.hasNotch ? ShelfLayout.countWing : 0
        if !anchor.hasNotch { canvas.neck = target.isVisible ? anchor.neck : anchor.badge.width }
        panel.ignoresMouseEvents = true
        canvas.retract { [weak self] in
            guard let self else { return }
            self.panel.orderOut(nil)
            self.cue?.isHidden = self.target.isVisible && self.completedDrag != nil
            // refreshBadges discards the page when its file IDs change.
            if !returningToBadge { self.canvas.releaseContent() }
            self.closing = false
            completion()
        }
    }

    func dispose() {
        canvas.stopAnimation()
        canvas.releaseContent()
        [panel, target, badge].forEach { $0.orderOut(nil) }
    }
}

@MainActor
class ShelfDropView: NSView {
    fileprivate weak var display: ShelfDisplay?
    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { nil }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard sender.draggingSource == nil, let display, let owner = display.owner,
              display.completedDrag != sender.draggingSequenceNumber,
              sender.draggingPasteboard.types?.contains(.fileURL) == true else { return [] }
        let op = allowed(sender)
        if !op.isEmpty {
            owner.receiving(sender.draggingSequenceNumber)
            owner.show(display, incoming: true)
        }
        return op
    }
    private func allowed(_ sender: NSDraggingInfo) -> NSDragOperation {
        let mask = sender.draggingSourceOperationMask
        if mask.contains(.copy) { return .copy }
        if mask.contains(.link) { return .link }
        if mask.contains(.generic) { return .generic }
        return []
    }
    override func wantsPeriodicDraggingUpdates() -> Bool { false }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard sender.draggingSource == nil, let display, let owner = display.owner,
              display.completedDrag != sender.draggingSequenceNumber else { return [] }
        let op = allowed(sender)
        if !op.isEmpty && !display.incoming { owner.show(display, incoming: true) }
        return op
    }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard sender.draggingSource == nil, let display, let owner = display.owner,
              display.completedDrag != sender.draggingSequenceNumber, !allowed(sender).isEmpty else { return false }
        owner.receiving(sender.draggingSequenceNumber, preparing: true)
        return true
    }
    override func draggingExited(_ sender: NSDraggingInfo?) {
        if let display { display.owner?.leaveDrop(display) }
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard sender.draggingSource == nil, let display, let owner = display.owner,
              display.completedDrag != sender.draggingSequenceNumber, !allowed(sender).isEmpty else { return false }
        let board = sender.draggingPasteboard
        let urls = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) ?? [])
            .compactMap { $0 as? URL }.filter(\.isFileURL)
        var files = urls
        if let items = board.pasteboardItems, items.count > urls.count {
            // A heterogeneous provider may omit items from the typed result.
            let raw = items.compactMap { item -> URL? in
                guard let value = item.string(forType: .fileURL), let url = URL(string: value),
                      url.isFileURL else { return nil }
                return url
            }
            files = raw + urls
        }
        let accepted = owner.accept(files, from: display, sender: sender)
        if accepted { display.completedDrag = sender.draggingSequenceNumber }
        else { owner.dragEnded(sender.draggingSequenceNumber) }
        return accepted
    }
    override func draggingEnded(_ sender: NSDraggingInfo) {
        display?.owner?.dragEnded(sender.draggingSequenceNumber)
    }
    override func mouseEntered(with event: NSEvent) {
        if let display { display.owner?.trackPointer(display) }
    }
    override func mouseExited(with event: NSEvent) {
        if let display { display.owner?.trackPointer(display) }
    }
    func closeShelf() { display?.owner?.collapse() }
}

@MainActor
private final class ShelfCapsule: NSView {
    private let label = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    private let hint: Bool
    private let attached: Bool
    private let surface = NSView()
    init(frame: NSRect, hint: Bool, attached: Bool = false, captionOnly: Bool = false) {
        self.hint = hint
        self.attached = attached
        super.init(frame: frame)
        appearance = NSAppearance(named: .darkAqua)
        surface.frame = bounds
        surface.wantsLayer = true
        surface.layer?.cornerCurve = .continuous
        if attached {
            surface.layer?.backgroundColor = NSColor.black.cgColor
            surface.layer?.cornerRadius = 13
            surface.layer?.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
            addSubview(surface)
            let size = min(22, bounds.height - 4)
            let centerX = bounds.width - ShelfLayout.countWing / 2 - 2
            let ring = NSView(frame: NSRect(x: centerX - size/2, y: (bounds.height - size)/2, width: size, height: size))
            ring.wantsLayer = true
            ring.layer?.cornerRadius = size / 2
            ring.layer?.borderWidth = 1
            ring.layer?.borderColor = NSColor.white.withAlphaComponent(0.58).cgColor
            ring.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.10).cgColor
            surface.addSubview(ring)
            label.textColor = .white
            label.alignment = .center
            ring.addSubview(label)
            update(1)
            return
        } else if !captionOnly {
            let glass = NSGlassEffectView(frame: bounds)
            glass.cornerRadius = bounds.height / 2
            glass.style = .clear
            surface.layer?.cornerRadius = glass.cornerRadius
            if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
                surface.layer?.backgroundColor = NSColor(white: 0.16, alpha: 1).cgColor
            } else {
                // Blend the inactive material with the live desktop. Keep the
                // glyphs at full contrast and leave the typing window key.
                glass.alphaValue = ShelfLayout.compactGlassOpacity
            }
            addSubview(glass)
        }
        addSubview(surface)
        icon.image = NSImage(systemSymbolName: hint ? "tray.and.arrow.down.fill" : "tray.fill",
                             accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: hint ? 14 : 12, weight:.medium))
        icon.contentTintColor = .white
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.8)
        shadow.shadowBlurRadius = 2
        shadow.shadowOffset = .zero
        icon.shadow = shadow
        label.shadow = shadow
        surface.addSubview(icon)
        label.font = hint ? .systemFont(ofSize: 13, weight: .medium) : .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        label.textColor = .white
        label.alignment = .center
        surface.addSubview(label)
        update(1)
    }
    func update(_ count: Int, folder: Bool = false) {
        let quantity = count < 100 ? String(count) : "99+"
        if attached, let ring = label.superview {
            guard label.stringValue != quantity else { return }
            label.stringValue = quantity
            let size: CGFloat = count < 10 ? 13 : (count < 100 ? 11 : 9)
            label.font = .monospacedDigitSystemFont(ofSize: size, weight: .semibold)
            let height = label.intrinsicContentSize.height
            label.frame = NSRect(x: -2, y: (ring.bounds.height - height) / 2,
                                 width: ring.bounds.width + 4, height: height)
            return
        }
        let newText = hint ? "放入暂存区" : (folder ? "1 个文件夹" : quantity + " 个文件")
        if label.stringValue == newText { return }
        label.stringValue = newText
        label.sizeToFit()
        let w: CGFloat = hint ? 18 : 16
        let gap: CGFloat = 5
        let midY = bounds.midY
        let x = (bounds.width - w - gap - label.frame.width) / 2
        icon.frame = NSRect(x:x.rounded(),y:midY - 8,width:w,height:16)
        label.setFrameOrigin(NSPoint(x:(x+w+gap).rounded(),y:(midY-label.frame.height/2).rounded()))
    }
    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
private final class ShelfBadge: NSView {
    var activate: (() -> Void)?
    private let capsule: ShelfCapsule
    init(anchor: ShelfAnchor) {
        let frame = NSRect(origin:.zero, size:anchor.badge.size)
        capsule = ShelfCapsule(frame:frame, hint:false, attached:anchor.hasNotch)
        super.init(frame:frame)
        addSubview(capsule)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }
    required init?(coder: NSCoder) { nil }
    func update(_ count: Int, folder: Bool) {
        capsule.update(count, folder: folder)
        setAccessibilityLabel("展开暂存区，共 \(count) 项")
    }
    override func hitTest(_ point: NSPoint) -> NSView? { bounds.contains(point) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { activate?() }
    override func accessibilityPerformPress() -> Bool { activate?(); return true }
}
