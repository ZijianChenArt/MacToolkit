import AppKit
import Combine
import CoreImage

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

enum ShelfActivity: Equatable {
    case none
    case processing(Double?)
    case lanShare
}

enum ShelfLayout {
    static let compactGlassOpacity: CGFloat = 0.40
    static let panelWidth: CGFloat = 568
    static let contentHeight: CGFloat = 178
    static let notchContentHeight: CGFloat = 152
    static let emptyHeight: CGFloat = 128
    static let notchEmptyHeight: CGFloat = 110
    static let clipboardHeight: CGFloat = 342
    static let notchClipboardHeight: CGFloat = 316
    static let shadowPadBottom: CGFloat = 28
    static let shadowExtraBottom: CGFloat = shadowPadBottom - 7
    static let shadowExtraSide: CGFloat = 14
    static let previewHeight: CGFloat = 108
    static let badgeHeight: CGFloat = 24
    static let countWing: CGFloat = 40
    static let activityWing: CGFloat = 40
    static let topGap: CGFloat = 4
    static let sidePause: TimeInterval = 0.055
    static let idleNotchDwell: TimeInterval = 0.14
    static let pageSize = 5
    static let actionRowHeight: CGFloat = 36
    static let dividerGap: CGFloat = 8
    static let drawerPadding: CGFloat = 7
    static let dividerHeight: CGFloat = 0.5

    static func actionRowY(compact: Bool) -> CGFloat { compact ? 94 : 92 }

    static func fileDrawerHeight(_ drawer: NotchDrawerMode, compact: Bool) -> CGFloat {
        let header: CGFloat = compact ? 0 : 36 // Camera height is added by ShelfAnchor.frame.
        let dividerBottom = header + actionRowY(compact: compact) + actionRowHeight + dividerGap + dividerHeight
        return ceil(dividerBottom + 2 * drawerPadding + drawer.height + (shadowPadBottom - shadowExtraBottom))
    }
}

struct ShelfAnchor {
    let center: CGFloat
    let top: CGFloat
    let neck: CGFloat
    let cameraHeight: CGFloat
    let panelTop: CGFloat
    let trigger: NSRect
    let badge: NSRect
    let badgeHitRect: NSRect
    let hasNotch: Bool
    let hover: NSRect
    let approach: NSRect
    let idleHoverRect: NSRect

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

        // NSEvent.mouseLocation.y can equal screen.frame.maxY at the very top edge,
        // so pure hit-test rects extend slightly past maxY (NSRect.contains is half-open).
        let hasScreenAbove = NSScreen.screens.contains { other in
            other !== screen
                && abs(other.frame.minY - screen.frame.maxY) < 1
                && other.frame.minX < screen.frame.maxX
                && other.frame.maxX > screen.frame.minX
        }
        let topOverhang: CGFloat = hasScreenAbove ? 0 : 4
        let topEdge = screen.frame.maxY + topOverhang

        // The count occupies only the right side, never a row below the camera.
        // External displays keep a separate, centered capsule.
        badge = notch
            ? NSRect(x: center - width / 2, y: top, width: width + ShelfLayout.countWing, height: cameraHeight)
            : NSRect(x: center - 50, y: top - ShelfLayout.badgeHeight, width: 100, height: ShelfLayout.badgeHeight)
        badgeHitRect = NSRect(x: badge.minX, y: badge.minY, width: badge.width, height: badge.height + topOverhang)
        // These two regions only observe movement. The outer one is for a pointer
        // already travelling toward the badge, never for a stationary pointer.
        let hoverBottom = top - 68
        hover = NSRect(x: badge.minX - 40, y: hoverBottom, width: badge.width + 80,
                       height: topEdge - hoverBottom)
        let approachBottom = hover.minY - 42
        approach = NSRect(x: hover.minX - 24, y: approachBottom,
                          width: hover.width + 48, height: topEdge - approachBottom)
        idleHoverRect = notch
            ? NSRect(x: center - neck / 2 - 14, y: top - 4, width: neck + 28, height: cameraHeight + 8)
            : badge.union(NSRect(x: center - 80, y: screen.frame.maxY - 10, width: 160, height: 14))
        let zoneWidth = notch ? max(260, neck + 118) : 256
        let bottom = top - (notch ? 96 : 128)
        // Allow a fast file drag to land against the screen edge, including the gap.
        trigger = NSRect(x: center - zoneWidth / 2, y: bottom,
                         width: zoneWidth, height: topEdge - bottom)
    }
    func frame(height: CGFloat) -> NSRect {
        // Reserve generous space on both sides of the camera housing for tabs and actions,
        // plus transparent margin so the soft outer shadow never clips against the window edge.
        let width = (hasNotch ? max(628, ceil(neck / 2) * 2 + 420) : ShelfLayout.panelWidth) + ShelfLayout.shadowExtraSide * 2
        let extraB = ShelfLayout.shadowExtraBottom
        return NSRect(x: center - width / 2, y: top - height - extraB,
                      width: width, height: height + cameraHeight + extraB)
    }

    func logicalHeight(forWindowHeight h: CGFloat) -> CGFloat {
        max(0, h - cameraHeight - ShelfLayout.shadowExtraBottom)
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
            if badgeHitRect.contains(point) { return .open }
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
    let processor = FileProcessorCoordinator()
    var clipboardManager: ClipboardManager?
    var aiQuotaManager: AIQuotaManager?
    var onRequestScreenshot: (() -> Void)?
    var onOpenAIQuotaSettings: (() -> Void)?
    private var filesEnabled = true
    private var clipboardEnabled = true
    private var aiQuotaEnabled = true
    private var screenPinEnabled = true
    private var screenPinHotkeyText = "⇧ ⌘ 2"
    private var clipboardHotkeyText = "⇧ ⌘ V"
    private var processorSub: AnyCancellable?
    private var lanSub: AnyCancellable?
    private var lastActivity: ShelfActivity = .none
    private var pinnedOpen = false
    private var list = ShelfList()
    private var enabled = false

    var currentActivity: ShelfActivity {
        if processor.isBusy { return .processing(processor.progress) }
        if LANShareServer.shared.isActive { return .lanShare }
        return .none
    }

    override init() {
        super.init()
        processor.onOutputsReady = { [weak self] outputs in
            self?.addFiles(outputs, showShelf: true)
        }
        processorSub = processor.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.active?.canvas.refreshProcessorBar()
                self.syncActivityBadges()
            }
        }
        lanSub = LANShareServer.shared.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async {
                self?.syncActivityBadges()
            }
        }
    }

    func setModuleFlags(filesEnabled: Bool, clipboardEnabled: Bool, aiQuotaEnabled: Bool, screenPinEnabled: Bool, screenPinHotkey: String, clipboardHotkey: String) {
        self.filesEnabled = filesEnabled
        self.clipboardEnabled = clipboardEnabled
        self.aiQuotaEnabled = aiQuotaEnabled
        self.screenPinEnabled = screenPinEnabled
        self.screenPinHotkeyText = screenPinHotkey
        self.clipboardHotkeyText = clipboardHotkey
        for display in displays {
            display.canvas.clipboardManager = clipboardManager
            display.canvas.aiQuotaManager = aiQuotaManager
            display.canvas.onOpenAIQuotaSettings = onOpenAIQuotaSettings
            display.canvas.filesEnabled = filesEnabled
            display.canvas.clipboardEnabled = clipboardEnabled
            display.canvas.aiQuotaEnabled = aiQuotaEnabled
            display.canvas.clipboardState.shelfEnabled = filesEnabled
            display.canvas.clipboardState.screenPinEnabled = screenPinEnabled
            display.canvas.screenPinEnabled = screenPinEnabled
            display.canvas.screenPinHotkeyText = screenPinHotkey
            display.canvas.clipboardHotkeyText = clipboardHotkey
        }
        if !filesEnabled && armed {
            endTargets()
        }
        if enabled { refreshBadges() }
        guard let active else { return }
        if !filesEnabled && !clipboardEnabled && !aiQuotaEnabled {
            collapse()
            return
        }
        if !aiQuotaEnabled && active.canvas.activeDrawer == .aiQuota {
            active.canvas.activeDrawer = nil
        }
        if !filesEnabled && active.canvas.activeTab == .files && clipboardEnabled {
            switchTab(.clipboard, on: active, focusClipboard: true)
            return
        }
        if !clipboardEnabled && active.canvas.activeTab == .clipboard && filesEnabled {
            switchTab(.files, on: active, focusClipboard: false)
            return
        }
        let targetHeight = active.targetHeight(files: list.files, incoming: false, tab: active.canvas.activeTab, drawer: active.canvas.activeDrawer)
        let targetFrame = active.anchor.frame(height: targetHeight)
        let currentHeight = active.anchor.logicalHeight(forWindowHeight: active.panel.frame.height)
        let maxHeight = max(currentHeight, targetHeight)
        let workingFrame = active.anchor.frame(height: maxHeight)
        if active.panel.frame != workingFrame {
            active.panel.setFrame(workingFrame, display: false, animate: false)
        }
        active.canvas.refreshLayoutForModuleChange(targetWindowHeight: targetFrame.height) { [weak active] in
            guard let active, active.panel.isVisible, !active.closing else { return }
            if active.panel.frame != targetFrame {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                defer { CATransaction.commit() }
                active.panel.setFrame(targetFrame, display: false, animate: false)
                active.canvas.settleAfterTrim()
            }
        }
    }

    private func syncActivityBadges() {
        let now = currentActivity
        guard now != lastActivity else { return }
        lastActivity = now
        refreshBadges()
    }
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
        startHover()
    }

    func preview() {
        if displays.isEmpty { configureDisplays() }
        let target = displays.first { $0.screen.frame.contains(NSEvent.mouseLocation) } ?? displays.first
        guard let target else { return }
        target.canvas.activeTab = .files
        show(target, incoming: false, requestFocus: true)
        closeAfterPreview = true
        dismiss(after: 4)
    }

    func toggleClipboardTab() {
        if let active, active.canvas.activeTab == .clipboard {
            collapse()
            return
        }
        showClipboardTab()
    }

    func showClipboardTab() {
        guard enabled, clipboardEnabled else { return }
        if displays.isEmpty { configureDisplays() }
        let target = active ?? displays.first { $0.screen.frame.contains(pointerLocation()) } ?? displays.first
        guard let target else { return }
        if active === target {
            switchTab(.clipboard, on: target, focusClipboard: true)
            pinnedOpen = !target.contains(pointerLocation())
            cancelDismiss()
            return
        }
        target.canvas.activeTab = .clipboard
        target.canvas.clipboardState.query = ""
        target.canvas.clipboardState.filter = .all
        target.canvas.clipboardState.selectedIndex = 0
        target.canvas.clipboardState.focusTrigger &+= 1
        show(target, incoming: false, requestFocus: true)
        pinnedOpen = !target.contains(pointerLocation())
        cancelDismiss()
    }

    func showFilesTab() {
        guard enabled, filesEnabled else { return }
        if displays.isEmpty { configureDisplays() }
        let target = active ?? displays.first { $0.screen.frame.contains(pointerLocation()) } ?? displays.first
        guard let target else { return }
        if active === target {
            switchTab(.files, on: target, focusClipboard: false)
            pinnedOpen = !target.contains(pointerLocation())
            cancelDismiss()
            return
        }
        target.canvas.activeTab = .files
        show(target, incoming: false, requestFocus: true)
        pinnedOpen = !target.contains(pointerLocation())
        cancelDismiss()
    }

    func hideClipboardTab() {
        if let active, active.canvas.activeTab == .clipboard {
            collapse()
        }
    }

    fileprivate var filesEnabledFlag: Bool { filesEnabled }
    fileprivate var clipboardEnabledFlag: Bool { clipboardEnabled }
    fileprivate var aiQuotaEnabledFlag: Bool { aiQuotaEnabled }

    func openShelfWithAIQuotaDrawer() {
        guard enabled, aiQuotaEnabled else { return }
        if displays.isEmpty { configureDisplays() }
        let aiQuotaOnly = !filesEnabled && !clipboardEnabled
        if let active, (aiQuotaOnly || active.canvas.activeDrawer == .aiQuota) {
            collapse()
            return
        }
        let target = active ?? displays.first { $0.screen.frame.contains(pointerLocation()) } ?? displays.first
        guard let target else { return }
        if active === target {
            if aiQuotaOnly {
                collapse()
                return
            }
            if target.canvas.activeTab != .files && filesEnabled {
                aiQuotaManager?.drawerPinnedOpen = true
                switchTab(.files, on: target, focusClipboard: false, drawerOverride: .aiQuota)
            } else {
                setDrawer(.aiQuota, on: target)
            }
            pinnedOpen = !target.contains(pointerLocation())
            cancelDismiss()
            return
        }
        aiQuotaManager?.drawerPinnedOpen = true
        target.canvas.activeTab = (filesEnabled || !clipboardEnabled) ? .files : .clipboard
        target.canvas.activeDrawer = .aiQuota
        show(target, incoming: false, requestFocus: true)
        pinnedOpen = !target.contains(pointerLocation())
        cancelDismiss()
    }

    fileprivate var shouldRestoreAIQuotaDrawer: Bool {
        aiQuotaEnabled && (aiQuotaManager?.drawerPinnedOpen ?? false) && !(aiQuotaManager?.visibleSnapshots.isEmpty ?? true)
    }

    fileprivate func switchTab(_ tab: ShelfTab, on display: ShelfDisplay, focusClipboard: Bool = false, drawerOverride: NotchDrawerMode? = nil) {
        guard displays.contains(where: { $0 === display }) else { return }
        if tab == .clipboard {
            display.canvas.clipboardState.focusTrigger &+= 1
        }
        let preservedDrawer: NotchDrawerMode? = drawerOverride ?? (shouldRestoreAIQuotaDrawer ? .aiQuota : nil)
        let targetHeight = display.targetHeight(files: list.files, incoming: false, tab: tab, drawer: preservedDrawer)
        let targetFrame = display.anchor.frame(height: targetHeight)
        let currentHeight = display.anchor.logicalHeight(forWindowHeight: display.panel.frame.height)
        let maxHeight = max(currentHeight, targetHeight)
        let workingFrame = display.anchor.frame(height: maxHeight)
        // Expand transparent window instantly (non-blocking, top edge pinned to notch)
        // so CADisplayLink can spring-morph the Liquid Glass at 120Hz.
        if display.panel.frame != workingFrame {
            display.panel.setFrame(workingFrame, display: false, animate: false)
        }
        display.canvas.switchTabAnimated(to: tab, files: list.files, drawer: preservedDrawer, targetWindowHeight: targetFrame.height) { [weak display] in
            guard let display, display.panel.isVisible, !display.closing, display.canvas.activeTab == tab else { return }
            if display.panel.frame != targetFrame {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                defer { CATransaction.commit() }
                display.panel.setFrame(targetFrame, display: false, animate: false)
                display.canvas.settleAfterTrim()
            }
        }
        if focusClipboard || tab == .clipboard {
            display.panel.focusForInteraction()
        }
    }

    fileprivate func setDrawer(_ drawer: NotchDrawerMode?, on display: ShelfDisplay) {
        guard displays.contains(where: { $0 === display }), display === active, !display.closing else { return }
        guard display.canvas.activeDrawer != drawer else { return }
        if drawer == .aiQuota {
            aiQuotaManager?.drawerPinnedOpen = true
        } else if drawer == nil && display.canvas.activeDrawer == .aiQuota {
            aiQuotaManager?.drawerPinnedOpen = false
        }
        if let drawer, drawer != .aiQuota {
            cancelDismiss()
            display.panel.focusForInteraction()
        } else if drawer == .aiQuota {
            cancelDismiss()
            display.panel.focusForInteraction()
        }
        let targetHeight = display.targetHeight(files: list.files, incoming: false, tab: display.canvas.activeTab, drawer: drawer)
        let targetFrame = display.anchor.frame(height: targetHeight)
        let currentHeight = display.anchor.logicalHeight(forWindowHeight: display.panel.frame.height)
        let maxHeight = max(currentHeight, targetHeight)
        let workingFrame = display.anchor.frame(height: maxHeight)
        if display.panel.frame != workingFrame {
            display.panel.setFrame(workingFrame, display: false, animate: false)
        }
        display.canvas.morphDrawerAnimated(to: drawer, targetWindowHeight: targetFrame.height) { [weak display] in
            guard let display, display.panel.isVisible, !display.closing, display.canvas.activeDrawer == drawer else { return }
            if display.panel.frame != targetFrame {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                defer { CATransaction.commit() }
                display.panel.setFrame(targetFrame, display: false, animate: false)
                display.canvas.settleAfterTrim()
            }
        }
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
        displays = NSScreen.screens.map { screen in
            let d = ShelfDisplay(screen: screen, owner: self)
            d.canvas.clipboardManager = clipboardManager
            d.canvas.aiQuotaManager = aiQuotaManager
            d.canvas.onOpenAIQuotaSettings = onOpenAIQuotaSettings
            d.canvas.filesEnabled = filesEnabled
            d.canvas.clipboardEnabled = clipboardEnabled
            d.canvas.aiQuotaEnabled = aiQuotaEnabled
            d.canvas.clipboardState.shelfEnabled = filesEnabled
            d.canvas.clipboardState.screenPinEnabled = screenPinEnabled
            d.canvas.screenPinEnabled = screenPinEnabled
            d.canvas.screenPinHotkeyText = screenPinHotkeyText
            d.canvas.clipboardHotkeyText = clipboardHotkeyText
            d.canvas.onTabChange = { [weak self, weak d] tab in
                guard let self, let d else { return }
                self.switchTab(tab, on: d, focusClipboard: tab == .clipboard)
            }
            d.canvas.onDrawerChange = { [weak self, weak d] drawer in
                guard let self, let d else { return }
                self.setDrawer(drawer, on: d)
            }
            d.canvas.onRequestScreenshot = { [weak self] in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                    self?.onRequestScreenshot?()
                }
            }
            return d
        }
        refreshBadges()
        if enabled { startHover() }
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
            if let active {
                let loc = pointerLocation()
                let isPopupClick = (event.window?.level.rawValue ?? 0) >= NSWindow.Level.popUpMenu.rawValue
                let winUnderPointer = NSWindow.windowNumber(at: loc, belowWindowWithWindowNumber: 0)
                let isUnderPopup = NSApp.windows.contains { $0.windowNumber == winUnderPointer && $0.level.rawValue >= NSWindow.Level.popUpMenu.rawValue }
                if !isPopupClick && !isUnderPopup && !active.contains(loc) {
                    collapse()
                }
            }
        case .leftMouseDragged:
            guard filesEnabled, !armed else { return }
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

    private var idleModule: Pane {
        clipboardEnabled ? .clipboard : (filesEnabled ? .shelf : .aiQuota)
    }

    private func refreshBadges() {
        if count != list.files.count { count = list.files.count }
        let activity = currentActivity
        lastActivity = activity
        let shouldMonitorHover = enabled && (count > 0 || activity != .none || filesEnabled || clipboardEnabled || aiQuotaEnabled)
        if shouldMonitorHover { startHover() } else { stopHover() }
        let showRight = count > 0
        let showLeft = activity != .none
        let folder = count == 1 && list.files.first?.url.hasDirectoryPath == true
        for display in displays {
            let idleEntry = !display.anchor.hasNotch && (filesEnabled || clipboardEnabled || aiQuotaEnabled)
            display.updateBadgeGeometry(showLeft: showLeft, showRight: showRight)
            display.badgeView.update(count, folder: folder, activity: activity, showLeft: showLeft, showRight: showRight, idleModule: idleModule)
            display.caption?.update(count, folder: folder, activity: activity, showLeft: showLeft, showRight: showRight, idleModule: idleModule)
            if !display.panel.isVisible { display.canvas.discardStaleContent(for: list.files) }
            if enabled && (showRight || showLeft || idleEntry) && !armed && display !== active && !display.closing {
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
        guard !armed, exporting.isEmpty else { return }
        let previous = lastMotion
        lastMotion = (point, time)
        for display in displays where display.awaitExit && !display.anchor.hover.contains(point) && !display.anchor.idleHoverRect.contains(point) {
            display.awaitExit = false
        }

        // Active items or background status: fast arrival retrieval.
        if count > 0 || currentActivity != .none {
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
            return
        }

        // Idle notch hub: dwell on the notch / top-center edge for ~0.2s to open tabs.
        guard filesEnabled || clipboardEnabled || aiQuotaEnabled else {
            clearHover()
            return
        }
        guard let idleTarget = displays.first(where: {
            $0 !== active && !$0.awaitExit && $0.anchor.idleHoverRect.contains(point)
        }) else {
            clearHover()
            return
        }
        guard hoverDisplay !== idleTarget, NSEvent.pressedMouseButtons == 0 else { return }
        clearHover()
        hoverDisplay = idleTarget
        scheduleIdleDwell(for: idleTarget, delay: ShelfLayout.idleNotchDwell, canRetry: true)
    }

    private func scheduleIdleDwell(for idleTarget: ShelfDisplay, delay: TimeInterval, canRetry: Bool) {
        let task = DispatchWorkItem { [weak self, weak idleTarget] in
            guard let self, let idleTarget, self.hoverDisplay === idleTarget else { return }
            guard !self.armed, self.exporting.isEmpty, !idleTarget.awaitExit,
                  idleTarget.anchor.idleHoverRect.contains(self.pointerLocation()),
                  NSEvent.pressedMouseButtons == 0,
                  NSApp.modalWindow == nil,
                  !NSApp.windows.contains(where: { $0.attachedSheet != nil }) else {
                self.clearHover()
                return
            }
            let idle = self.keyboardIdle()
            if idle < 0.25 {
                if canRetry {
                    self.scheduleIdleDwell(for: idleTarget, delay: max(0.08, 0.28 - idle), canRetry: false)
                } else {
                    self.clearHover()
                }
                return
            }
            self.clearHover()
            idleTarget.canvas.activeTab = (self.clipboardEnabled || !self.filesEnabled) ? .clipboard : .files
            if idleTarget.canvas.activeTab == .clipboard {
                idleTarget.canvas.clipboardState.focusTrigger &+= 1
            }
            let focus = !(NSApp.keyWindow?.firstResponder is NSTextView)
            self.show(idleTarget, incoming: false, requestFocus: focus)
            self.trackPointer(idleTarget)
        }
        hoverWork = task
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: task)
    }

    private func revealFiles(_ display: ShelfDisplay) {
        // Ask once on intentional entry, never on mouse movement within the
        // panel. Leave active typing and the settings field editor alone.
        let focus = keyboardIdle() >= 0.5 && !(NSApp.keyWindow?.firstResponder is NSTextView)
        display.canvas.activeTab = (filesEnabled && count > 0) ? .files : (clipboardEnabled ? .clipboard : .files)
        show(display, incoming: false, requestFocus: focus)
        trackPointer(display)
    }

    fileprivate func show(_ display: ShelfDisplay, incoming: Bool, dropped: Bool = false, requestFocus: Bool = false) {
        guard exporting.isEmpty, displays.contains(where: { $0 === display }) else { return }
        clearHover()
        if active !== display { collapse() }
        cancelDismiss()
        closeAfterPreview = false
        pinnedOpen = false
        if incoming || dropped {
            display.canvas.activeTab = .files
        }
        active = display
        display.open(files: list.files, incoming: incoming, allowDrop: filesEnabled, dropped: dropped, requestFocus: requestFocus)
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
        ShelfTooltipPanel.shared.hide()
        guard let current = active, exporting.isEmpty else { return }
        if current.canvas.activeDrawer != .aiQuota {
            current.canvas.activeDrawer = nil
        }
        cancelDismiss()
        if hoverDisplay === current { clearHover() }
        closeAfterPreview = false
        pinnedOpen = false
        active = nil
        current.canReverseClose = automatic && !current.incoming && count > 0
        current.awaitExit = !automatic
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
        if let d = display.canvas.activeDrawer, d != .aiQuota {
            cancelDismiss()
            return
        }
        if display.contains(pointerLocation()) {
            pinnedOpen = false
            cancelDismiss()
        } else if !pinnedOpen && dismissWork == nil {
            dismiss(after: 0.24)
        }
    }

    fileprivate func leaveDrop(_ display: ShelfDisplay) {
        guard display === active, display.incoming else { return }
        dismiss(after: 0.24)
    }

    fileprivate func cancelPanel(_ display: ShelfDisplay) {
        guard display === active, exporting.isEmpty, !preparingDrop else { return }
        if let d = display.canvas.activeDrawer, d != .aiQuota {
            let fallback: NotchDrawerMode? = shouldRestoreAIQuotaDrawer ? .aiQuota : nil
            setDrawer(fallback, on: display)
            return
        }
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

    func addFiles(_ urls: [URL], showShelf: Bool = true) {
        guard !urls.isEmpty else { return }
        list.add(urls, fromDock: false)
        refreshBadges()
        if showShelf && enabled {
            if displays.isEmpty { configureDisplays() }
            let target = active ?? displays.first { $0.screen.frame.contains(NSEvent.mouseLocation) } ?? displays.first
            if let target {
                show(target, incoming: false, dropped: true, requestFocus: false)
                if target.contains(pointerLocation()) {
                    cancelDismiss()
                } else {
                    dismiss(after: 3.5)
                }
            }
        } else if let active, !active.closing, !active.incoming {
            // A pinned capture may arrive while the clipboard is still visible.
            // Keep its tab, search and drawer intact and update only the file count.
            if active.canvas.activeTab != .files || active.canvas.isAIQuotaOnlyMode {
                active.canvas.updateBackgroundFiles(list.files)
                return
            }
            let targetHeight = active.targetHeight(files: list.files, incoming: false, tab: .files, drawer: active.canvas.activeDrawer)
            let targetFrame = active.anchor.frame(height: targetHeight)
            if active.panel.frame != targetFrame {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                active.panel.setFrame(targetFrame, display: false, animate: false)
                CATransaction.commit()
            }
            active.canvas.present(files: list.files, incoming: false, reusePage: true)
        }
    }

    func remove(_ ids: Set<UUID>) {
        guard exporting.isEmpty else { return }
        list.remove(ids)
        updateList()
    }

    private func updateList() {
        refreshBadges()
        if count == 0 {
            if active?.canvas.activeTab == .clipboard { return }
            collapse()
        } else {
            active?.canvas.present(files: list.files, incoming: false, reusePage: true)
        }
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
        guard ShelfBackdrop.useLightMaterial(brightness: 1, wasLight: false),
              !ShelfBackdrop.useLightMaterial(brightness: 0, wasLight: true),
              ShelfBackdrop.useLightMaterial(brightness: 0.54, wasLight: true),
              !ShelfBackdrop.useLightMaterial(brightness: 0.54, wasLight: false) else { return false }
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
        guard items.files.isEmpty else { return false }
        for screen in NSScreen.screens {
            let anchor = ShelfAnchor(screen)
            let topEdge = NSPoint(x: anchor.center, y: screen.frame.maxY)
            if !anchor.hasNotch && !anchor.idleHoverRect.contains(NSPoint(x: anchor.badge.midX, y: anchor.badge.midY)) { return false }
            guard anchor.idleHoverRect.contains(topEdge),
                  anchor.hover.contains(topEdge),
                  anchor.approach.contains(topEdge),
                  anchor.trigger.contains(topEdge),
                  anchor.acceptsPause(at: topEdge) else {
                return false
            }
        }
        return true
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
        if event.type == .keyDown, isKeyWindow, let canvas = contentView as? ShelfCanvas {
            let isComposing = (firstResponder as? NSTextView)?.hasMarkedText() == true
            if !isComposing {
                if canvas.activeTab == .clipboard, canvas.handleClipboardKeyEvent(event) {
                    return
                }
                if event.keyCode == 53 {
                    cancelOperation(nil)
                    return
                }
            }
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
        let topOverhang: CGFloat = anchor.idleHoverRect.maxY > screen.frame.maxY ? 4 : 0
        let inPanel = point.x >= panel.frame.minX && point.x <= panel.frame.maxX &&
                      point.y >= panel.frame.minY && point.y <= panel.frame.maxY + topOverhang
        let liveBadge = badge.frame
        let inLiveBadge = point.x >= liveBadge.minX && point.x <= liveBadge.maxX &&
                          point.y >= liveBadge.minY - 6 && point.y <= liveBadge.maxY + topOverhang
        return inPanel || inLiveBadge || anchor.hover.contains(point) ||
               anchor.badgeHitRect.contains(point) || anchor.trigger.contains(point)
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
        // Native NSGlassEffectView(style: .regular) renders its own optical shadow.
        panel.hasShadow = false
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
            self.canvas.activeTab = self.canvas.clipboardEnabled && (self.owner?.count ?? 0) == 0 ? .clipboard : .files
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

    func targetHeight(files: [ShelfFile], incoming: Bool, tab: ShelfTab, drawer: NotchDrawerMode? = nil) -> CGFloat {
        if incoming { return ShelfLayout.previewHeight }
        let filesOn = owner?.filesEnabledFlag ?? true
        let clipOn = owner?.clipboardEnabledFlag ?? true
        let quotaOn = owner?.aiQuotaEnabledFlag ?? true
        if !filesOn && !clipOn && quotaOn {
            return anchor.hasNotch ? 114 : 138
        }
        if tab == .clipboard {
            let base = anchor.hasNotch ? ShelfLayout.notchClipboardHeight : ShelfLayout.clipboardHeight
            let extra: CGFloat = (drawer == .aiQuota && quotaOn) ? (NotchDrawerMode.aiQuota.height + 8) : 0
            return base + extra
        }
        if files.isEmpty {
            let hasQuota = quotaOn && (owner?.aiQuotaManager.map { !$0.visibleSnapshots.isEmpty } ?? false)
            let base = anchor.hasNotch ? ShelfLayout.notchEmptyHeight : ShelfLayout.emptyHeight
            let extra = ((drawer == .aiQuota && quotaOn) ? NotchDrawerMode.aiQuota.height + 8 : 0) + (hasQuota ? 24 : 0)
            return base + extra
        }
        let base = anchor.hasNotch ? ShelfLayout.notchContentHeight : ShelfLayout.contentHeight
        guard let drawer else { return base }
        if drawer != .aiQuota {
            return ShelfLayout.fileDrawerHeight(drawer, compact: anchor.hasNotch)
        }
        let hasQuota = quotaOn && (owner?.aiQuotaManager.map { !$0.visibleSnapshots.isEmpty } ?? false)
        return base + (hasQuota ? drawer.height + 8 : 0)
    }

    func updateBadgeGeometry(showLeft: Bool, showRight: Bool) {
        if anchor.hasNotch {
            let leftExtra = showLeft ? ShelfLayout.activityWing : 0
            let rightExtra = showRight ? ShelfLayout.countWing : 0
            let frame = NSRect(
                x: anchor.center - anchor.neck / 2 - leftExtra,
                y: anchor.top,
                width: anchor.neck + leftExtra + rightExtra,
                height: anchor.cameraHeight
            )
            if badge.frame != frame { badge.setFrame(frame, display: true) }
            badgeView.frame = NSRect(origin: .zero, size: frame.size)
        } else {
            let width: CGFloat = showLeft ? 128 : 100
            let frame = NSRect(
                x: anchor.center - width / 2,
                y: anchor.top - ShelfLayout.badgeHeight,
                width: width,
                height: ShelfLayout.badgeHeight
            )
            if badge.frame != frame { badge.setFrame(frame, display: true) }
            badgeView.frame = NSRect(origin: .zero, size: frame.size)
        }
    }

    func open(files: [ShelfFile], incoming: Bool, allowDrop: Bool, dropped: Bool, requestFocus: Bool = false) {
        let expanded = panel.isVisible && !closing
        if expanded && self.incoming == incoming && !dropped {
            if requestFocus { panel.focusForInteraction() }
            return
        }
        self.incoming = incoming
        let retrieving = !incoming && !files.isEmpty && !dropped && canvas.activeTab == .files
        canReverseClose = false
        closing = false
        cue?.isHidden = true
        if !expanded {
            canvas.compactExtension = !incoming && !anchor.hasNotch && badge.isVisible ? ShelfLayout.badgeHeight : 0
            canvas.compactRight = retrieving && anchor.hasNotch ? ShelfLayout.countWing : 0
            canvas.neck = anchor.hasNotch || incoming ? anchor.neck : anchor.badge.width
        }
        if !canvas.filesEnabled && canvas.clipboardEnabled {
            canvas.activeTab = .clipboard
        } else if canvas.filesEnabled && !canvas.clipboardEnabled {
            canvas.activeTab = .files
        }
        if incoming {
            canvas.activeDrawer = nil
        } else if dropped {
            canvas.activeDrawer = (owner?.shouldRestoreAIQuotaDrawer ?? false) ? .aiQuota : nil
        } else if canvas.activeDrawer != .aiQuota {
            canvas.activeDrawer = (owner?.shouldRestoreAIQuotaDrawer ?? false) ? .aiQuota : nil
        } else if let owner, !owner.shouldRestoreAIQuotaDrawer && !expanded {
            canvas.activeDrawer = nil
        }
        let height = targetHeight(files: files, incoming: incoming, tab: canvas.activeTab, drawer: canvas.activeDrawer)
        let frame = anchor.frame(height: height)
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
        AlwaysHoverTracker.shared.refreshMonitorState()
        if incoming || requestFocus { panel.focusForInteraction() }
        badge.orderOut(nil)
        if !expanded { canvas.expand(retrieving: retrieving) }
    }

    func close(completion: @escaping () -> Void) {
        ShelfTooltipPanel.shared.hide()
        incoming = false
        closing = true
        if target.isVisible && completedDrag == nil { setTargetFrame(anchor.trigger) }
        let returningToBadge = !target.isVisible && (owner?.count ?? 0) > 0
        canvas.compactExtension = !target.isVisible && !anchor.hasNotch ? ShelfLayout.badgeHeight : 0
        canvas.compactRight = returningToBadge && anchor.hasNotch ? ShelfLayout.countWing : 0
        if !anchor.hasNotch { canvas.neck = target.isVisible ? anchor.neck : anchor.badge.width }
        panel.ignoresMouseEvents = true
        canvas.retract { [weak self] in
            guard let self else { return }
            ShelfTooltipPanel.shared.hide()
            self.panel.orderOut(nil)
            AlwaysHoverTracker.shared.refreshMonitorState()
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
                if !ShelfFile.usesPathOnly(url), let resolved = (url as NSURL).filePathURL {
                    return resolved
                }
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
    private let ringView = NSView()
    private let activityRingView = NSView()
    private let progressTrackLayer = CAShapeLayer()
    private let progressArcLayer = CAShapeLayer()
    private let activityIcon = NSImageView()
    private let hint: Bool
    private let attached: Bool
    private let surface = NSView()
    private var spinning = false
    private var lastLayoutWidth: CGFloat = 0
    private var lastSymbolName: String = ""

    init(frame: NSRect, hint: Bool, attached: Bool = false, captionOnly: Bool = false) {
        self.hint = hint
        self.attached = attached
        super.init(frame: frame)
        appearance = NSAppearance(named: .darkAqua)
        surface.frame = bounds
        surface.autoresizingMask = [.width, .height]
        surface.wantsLayer = true
        surface.layer?.cornerCurve = .continuous
        if attached {
            surface.layer?.backgroundColor = NSColor.black.cgColor
            surface.layer?.cornerRadius = 13
            surface.layer?.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
            addSubview(surface)

            let size = min(22, bounds.height - 4)
            ringView.frame = NSRect(x: bounds.width - ShelfLayout.countWing / 2 - 2 - size / 2, y: (bounds.height - size) / 2, width: size, height: size)
            ringView.wantsLayer = true
            ringView.layer?.cornerRadius = size / 2
            ringView.layer?.borderWidth = 1
            ringView.layer?.borderColor = NSColor.white.withAlphaComponent(0.58).cgColor
            ringView.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.10).cgColor
            surface.addSubview(ringView)
            label.textColor = .white
            label.alignment = .center
            ringView.addSubview(label)

            activityRingView.frame = NSRect(x: ShelfLayout.activityWing / 2 - size / 2 + 2, y: (bounds.height - size) / 2, width: size, height: size)
            activityRingView.wantsLayer = true
            activityRingView.isHidden = true
            let circleRect = activityRingView.bounds.insetBy(dx: 2.5, dy: 2.5)
            let circlePath = CGPath(ellipseIn: circleRect, transform: nil)
            progressTrackLayer.frame = activityRingView.bounds
            progressTrackLayer.path = circlePath
            progressTrackLayer.fillColor = nil
            progressTrackLayer.strokeColor = NSColor.white.withAlphaComponent(0.24).cgColor
            progressTrackLayer.lineWidth = 2.0
            activityRingView.layer?.addSublayer(progressTrackLayer)

            progressArcLayer.frame = activityRingView.bounds
            progressArcLayer.path = circlePath
            progressArcLayer.fillColor = nil
            progressArcLayer.strokeColor = NSColor.systemCyan.cgColor
            progressArcLayer.lineWidth = 2.2
            progressArcLayer.lineCap = .round
            progressArcLayer.strokeStart = 0
            progressArcLayer.strokeEnd = 0.25
            activityRingView.layer?.addSublayer(progressArcLayer)

            activityIcon.frame = activityRingView.bounds.insetBy(dx: 3, dy: 3)
            activityIcon.image = NSImage(systemSymbolName: "antenna.radiowaves.left.and.right", accessibilityDescription: "局域网传输")?
                .withSymbolConfiguration(.init(pointSize: 10.5, weight: .semibold))
            activityIcon.contentTintColor = .systemCyan
            activityIcon.imageScaling = .scaleProportionallyDown
            activityIcon.isHidden = true
            activityRingView.addSubview(activityIcon)

            surface.addSubview(activityRingView)
            update(1)
            return
        } else if !captionOnly {
            let glass = NSGlassEffectView(frame: bounds)
            glass.autoresizingMask = [.width, .height]
            glass.cornerRadius = bounds.height / 2
            glass.style = .clear
            surface.layer?.cornerRadius = glass.cornerRadius
            if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
                surface.layer?.backgroundColor = NSColor(white: 0.16, alpha: 1).cgColor
            } else {
                glass.alphaValue = ShelfLayout.compactGlassOpacity
            }
            addSubview(glass)
        }
        addSubview(surface)
        icon.image = NSImage(systemSymbolName: hint ? "tray.and.arrow.down.fill" : "tray.fill",
                             accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: hint ? 14 : 12, weight: .medium))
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

    func update(_ count: Int, folder: Bool = false, activity: ShelfActivity = .none, showLeft: Bool = false, showRight: Bool = true, idleModule: Pane = .shelf) {
        if attached {
            let size = min(22, bounds.height - 4)
            ringView.isHidden = !showRight
            if showRight {
                ringView.frame = NSRect(
                    x: bounds.width - ShelfLayout.countWing / 2 - 2 - size / 2,
                    y: (bounds.height - size) / 2,
                    width: size,
                    height: size
                )
                let quantity = count < 100 ? String(count) : "99+"
                if label.stringValue != quantity {
                    label.stringValue = quantity
                    let fontSize: CGFloat = count < 10 ? 13 : (count < 100 ? 11 : 9)
                    label.font = .monospacedDigitSystemFont(ofSize: fontSize, weight: .semibold)
                    let height = label.intrinsicContentSize.height
                    label.frame = NSRect(x: -2, y: (ringView.bounds.height - height) / 2,
                                         width: ringView.bounds.width + 4, height: height)
                }
            }

            activityRingView.isHidden = !showLeft
            if showLeft {
                activityRingView.frame = NSRect(
                    x: ShelfLayout.activityWing / 2 - size / 2 + 2,
                    y: (bounds.height - size) / 2,
                    width: size,
                    height: size
                )
                switch activity {
                case .none:
                    stopSpin()
                case .processing(let progress):
                    activityIcon.isHidden = true
                    progressTrackLayer.isHidden = false
                    progressArcLayer.isHidden = false
                    if let progress {
                        stopSpin()
                        CATransaction.begin()
                        CATransaction.setDisableActions(true)
                        progressArcLayer.strokeEnd = min(1, max(0.08, CGFloat(progress)))
                        CATransaction.commit()
                    } else {
                        CATransaction.begin()
                        CATransaction.setDisableActions(true)
                        progressArcLayer.strokeEnd = 0.28
                        CATransaction.commit()
                        startSpin()
                    }
                case .lanShare:
                    stopSpin()
                    progressTrackLayer.isHidden = true
                    progressArcLayer.isHidden = true
                    activityIcon.isHidden = false
                }
            } else {
                stopSpin()
            }
            return
        }

        let quantity = count < 100 ? String(count) : "99+"
        let symbolName: String
        let newText: String
        if hint {
            symbolName = "tray.and.arrow.down.fill"
            newText = "放入暂存区"
        } else {
            switch activity {
            case .processing(let p):
                symbolName = "arrow.triangle.2.circlepath"
                newText = p.map { "处理中 \(Int(($0 * 100).rounded()))%" } ?? "正在处理…"
            case .lanShare:
                symbolName = "antenna.radiowaves.left.and.right"
                newText = "局域网传输中"
            case .none:
                if count == 0 {
                    symbolName = idleModule == .shelf ? "tray.fill" : idleModule.symbol
                    newText = idleModule == .clipboard ? "剪贴板" : idleModule.title
                } else {
                    symbolName = "tray.fill"
                    newText = folder ? "1 个文件夹" : quantity + " 个文件"
                }
            }
        }
        if lastSymbolName != symbolName {
            lastSymbolName = symbolName
            icon.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: hint ? 14 : 12, weight: .medium))
        }
        icon.contentTintColor = activity == .none ? .white : .systemCyan
        if label.stringValue != newText || lastLayoutWidth != bounds.width {
            lastLayoutWidth = bounds.width
            label.stringValue = newText
            label.sizeToFit()
            let w: CGFloat = hint ? 18 : 16
            let gap: CGFloat = 5
            let midY = bounds.midY
            let x = (bounds.width - w - gap - label.frame.width) / 2
            icon.frame = NSRect(x: x.rounded(), y: ((bounds.height - 16) / 2 + 0.5).rounded(), width: w, height: 16)
            label.setFrameOrigin(NSPoint(x: (x + w + gap).rounded(), y: (midY - label.frame.height / 2).rounded()))
        }
    }

    private func startSpin() {
        guard !spinning else { return }
        spinning = true
        let anim = CABasicAnimation(keyPath: "transform.rotation.z")
        anim.fromValue = 0
        anim.toValue = CGFloat.pi * 2
        anim.duration = 1.0
        anim.repeatCount = .infinity
        progressArcLayer.add(anim, forKey: "spin")
    }

    private func stopSpin() {
        guard spinning else { return }
        spinning = false
        progressArcLayer.removeAnimation(forKey: "spin")
    }

    override func layout() {
        super.layout()
        surface.frame = bounds
    }

    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
private final class ShelfBadge: NSView {
    var activate: (() -> Void)?
    private let capsule: ShelfCapsule
    init(anchor: ShelfAnchor) {
        let frame = NSRect(origin: .zero, size: anchor.badge.size)
        capsule = ShelfCapsule(frame: frame, hint: false, attached: anchor.hasNotch)
        capsule.autoresizingMask = [.width, .height]
        super.init(frame: frame)
        addSubview(capsule)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }
    required init?(coder: NSCoder) { nil }
    func update(_ count: Int, folder: Bool, activity: ShelfActivity = .none, showLeft: Bool = false, showRight: Bool = true, idleModule: Pane = .shelf) {
        capsule.frame = bounds
        capsule.update(count, folder: folder, activity: activity, showLeft: showLeft, showRight: showRight, idleModule: idleModule)
        if activity != .none {
            setAccessibilityLabel("展开暂存区，后台任务进行中")
        } else if count == 0 {
            setAccessibilityLabel("展开" + idleModule.title)
        } else {
            setAccessibilityLabel("展开暂存区，共 \(count) 项")
        }
    }
    override func hitTest(_ point: NSPoint) -> NSView? { bounds.contains(point) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { activate?() }
    override func accessibilityPerformPress() -> Bool { activate?(); return true }
}
