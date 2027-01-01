import AppKit
import Combine
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

// Finder drops remain references. Only explicitly pinned groups survive a session.
struct ShelfFile: Identifiable {
    let id: UUID
    let group: ShelfGroup?
    var leaves: [Self] { group?.members ?? [self] }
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
    init(_ url: URL, fromDock: Bool = false, id: UUID = UUID(), pathOnly: Bool = false) {
        self.id = id
        group = nil
        self.fromDock = fromDock
        self.url = url
        reference = (pathOnly || fromDock || Self.usesPathOnly(url)) ? nil : (url as NSURL).fileReferenceURL() as NSURL?
    }
    init(group: ShelfGroup) {
        id = group.id
        self.group = group
        fromDock = false
        reference = nil
        // A virtual container has no filesystem representation. Only its leaves can be exported.
        url = URL(string: "shelf-group://" + id.uuidString + "/")!
    }
    var resolved: URL? {
        if group != nil { return nil }
        if let reference { return reference.filePathURL }
        return url
    }
    var displayURL: URL { resolved ?? url }
}

struct ShelfList {
    var files: [ShelfFile] = []
    var openID: UUID?
    var current: ShelfGroup? { openID.flatMap { id in files.first { $0.id == id }?.group } }
    var shown: [ShelfFile] { current?.members ?? files }
    var groups: [ShelfGroup] { files.compactMap(\.group) }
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
        files = added + files.filter { $0.group != nil || !seen.contains($0.displayURL.standardizedFileURL) }
        putSavedFirst()
    }
    mutating func putSavedFirst() {
        guard files.contains(where: { $0.group?.saved == true }) else { return }
        files = files.filter { $0.group?.saved == true } + files.filter { $0.group?.saved != true }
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

enum TopBarIdleDisplay: String, CaseIterable, Identifiable {
    case clipboard
    case shelf
    case aiQuota

    var id: String { rawValue }

    var title: String {
        switch self {
        case .clipboard: return "剪贴板"
        case .shelf:     return "暂存盘"
        case .aiQuota:   return "AI 额度"
        }
    }
}

enum ShelfLayout {
    static let panelWidth: CGFloat = 568
    static let bottomTrim = shadowPadBottom - shadowExtraBottom
    // Measure from the visible glass edge to a control. The shadow and
    // the extra space inside the action host are outside this measurement.
    static let verticalInset: CGFloat = 10
    static let bodyGap: CGFloat = 11
    static let cardSide: CGFloat = 86
    static let cardTop: CGFloat = 5
    static let pagerSide: CGFloat = 28
    // Heights refer to visible controls. The action host adds space for its glass.
    static let compactControl: CGFloat = 26
    static let headerControlsHeight = compactControl + 2 * verticalInset
    static let mainControl: CGFloat = 30
    static let inlineControl: CGFloat = 22
    static let floatingHeader: CGFloat = 36
    static let actionInset = (actionRowHeight - mainControl) / 2

    static func headerHeight(cameraHeight: CGFloat) -> CGFloat {
        cameraHeight > 0 ? cameraHeight : floatingHeader
    }
    static func bodyTop(cameraHeight: CGFloat) -> CGFloat {
        let header = headerHeight(cameraHeight: cameraHeight)
        return max(cardTop, verticalInset + compactControl + bodyGap - header)
    }
    static func actionRowY(cameraHeight: CGFloat) -> CGFloat {
        bodyTop(cameraHeight: cameraHeight) + cardSide + bodyGap - actionInset
    }
    // The quota capsule and file actions share one footer. A prompt with
    // neither ends at the same bottom padding as an occupied row.
    static func filesHeight(cameraHeight: CGFloat, empty: Bool = false, quota: Bool = false) -> CGFloat {
        let header = cameraHeight > 0 ? 0 : floatingHeader
        let lastEdge = empty && !quota ? bodyTop(cameraHeight: cameraHeight) + cardSide
            : actionRowY(cameraHeight: cameraHeight) + actionRowHeight - actionInset
        return header + lastEdge + verticalInset + bottomTrim
    }

    static func glassInset(floating: Bool) -> CGFloat { floating ? 19 : 28 }
    static func edgeInset(floating: Bool) -> CGFloat { glassInset(floating: floating) + 14 }

    static func tilePitch(width: CGFloat, floating: Bool, paged: Bool) -> CGFloat {
        let inset = edgeInset(floating: floating) + (paged ? pagerSide + 6 : 0)
        return (width - 2 * inset - cardSide) / CGFloat(pageSize - 1)
    }
    // Preserve the list viewport when changing both outer margins.
    static let clipboardHeight: CGFloat = 326 + 2 * verticalInset
    static let notchClipboardHeight: CGFloat = 300 + 2 * verticalInset
    static func clipboardFooterY(cameraHeight: CGFloat) -> CGFloat {
        let baseHeight = cameraHeight > 0 ? notchClipboardHeight + cameraHeight : clipboardHeight
        return baseHeight - bottomTrim - verticalInset - mainControl
    }
    static let shadowPadBottom: CGFloat = 28
    static let shadowExtraBottom: CGFloat = shadowPadBottom - 7
    static let shadowExtraSide: CGFloat = 14
    static let badgeHeight: CGFloat = 24
    static let countWing: CGFloat = 40

    // Keep platform positions stable. A file count adds one slot at the outer edge.
    static func rightWingWidth(quotaCount: Int, hasFiles: Bool) -> CGFloat {
        guard quotaCount > 0 else { return hasFiles ? countWing : 0 }
        let slots = quotaCount + (hasFiles ? 1 : 0)
        return 14 + NotchQuotaStrip.width(for: slots)
    }

    static let activityWing: CGFloat = 40
    // Match the system capsule in each screen's menu bar. Auto-hide can
    // remove the visible inset, so fall back to the 38 pt reference bar.
    static func externalTopGap(menuBarHeight: CGFloat, scale: CGFloat) -> CGFloat {
        let bar = menuBarHeight > 0 ? menuBarHeight : 38
        let gap = max(0, (bar - badgeHeight) / 2)
        return (gap * scale).rounded() / scale
    }

    static let sidePause: TimeInterval = 0.055
    static let idleNotchDwell: TimeInterval = 0.14
    static let pageSize = 5
    static let actionRowHeight: CGFloat = 36
    static let clipboardGap: CGFloat = 10
    // Center the native overlay thumb in the 14 pt glass margin.
    static let clipboardScrollerGutter: CGFloat = 13
    static let dividerGap: CGFloat = 8
    static let drawerPadding: CGFloat = 7
    static let dividerHeight: CGFloat = 0.5

    static func drawerExtra(_ drawer: NotchDrawerMode) -> CGFloat {
        ceil(dividerGap + dividerHeight + drawerPadding + drawer.height)
    }
}

struct ShelfAnchor {
    let center: CGFloat
    let top: CGFloat
    let neck: CGFloat
    let cameraHeight: CGFloat
    let panelTop: CGFloat
    private let centeredTrigger: NSRect
    var trigger: NSRect {
        guard isDynamicIsland, !badgeHitRect.isEmpty else { return centeredTrigger }
        return centeredTrigger.union(badgeHitRect.insetBy(dx: -12, dy: 0))
    }
    private(set) var badge: NSRect
    private(set) var badgeHitRect: NSRect
    let hasNotch: Bool
    let isDynamicIsland: Bool
    let cutoutWidth: CGFloat
    let cutoutHeight: CGFloat
    let satellitePillHeight: CGFloat
    let satelliteTopGap: CGFloat
    let screenMaxY: CGFloat
    let topOverhang: CGFloat
    private(set) var hover: NSRect
    private(set) var approach: NSRect
    private(set) var idleHoverRect: NSRect

    @MainActor init(_ screen: NSScreen) {
        let left = screen.auxiliaryTopLeftArea
        let right = screen.auxiliaryTopRightArea
        let width = (right?.minX ?? 0) - (left?.maxX ?? 0)
        let hardwareCutout = left != nil && right != nil && width > 0 && width < 400 && screen.safeAreaInsets.top > 0
        let dynamicIsland = DynamicIslandCoordinator.shared.resolvedIsDynamicIsland(
            for: screen,
            hasHardwareCutout: hardwareCutout,
            cutoutWidth: width
        )
        let notch = hardwareCutout && !dynamicIsland
        hasNotch = notch
        isDynamicIsland = dynamicIsland

        let resolvedCutoutWidth: CGFloat = hardwareCutout ? width : (dynamicIsland ? 70 : 0)
        let resolvedCutoutHeight: CGFloat = hardwareCutout ? ceil(screen.safeAreaInsets.top) : (dynamicIsland ? 48 : 0)
        cutoutWidth = resolvedCutoutWidth
        cutoutHeight = resolvedCutoutHeight
        let island = DynamicIslandCoordinator.shared
        satellitePillHeight = dynamicIsland ? min(island.pillHeight, max(20, resolvedCutoutHeight - 4)) : ShelfLayout.badgeHeight
        satelliteTopGap = dynamicIsland ? min(island.pillTopGap, max(2, resolvedCutoutHeight - satellitePillHeight)) : 0
        screenMaxY = screen.frame.maxY

        let x = hardwareCutout ? ((left?.maxX ?? 0) + width / 2) : screen.frame.midX
        center = x.rounded()
        cameraHeight = notch ? ceil(screen.safeAreaInsets.top) : 0
        let gap: CGFloat
        if notch {
            gap = 0
        } else if dynamicIsland {
            // Keep the system island and our badge visible above the detached surface.
            gap = max(satelliteTopGap + satellitePillHeight, resolvedCutoutHeight,
                      screen.frame.maxY - screen.visibleFrame.maxY) + 6
        } else {
            gap = ShelfLayout.externalTopGap(
                menuBarHeight: screen.frame.maxY - screen.visibleFrame.maxY,
                scale: screen.backingScaleFactor
            )
        }
        panelTop = screen.frame.maxY - gap
        top = panelTop - cameraHeight
        neck = (notch || dynamicIsland) ? resolvedCutoutWidth : 122

        // NSEvent.mouseLocation.y can equal screen.frame.maxY at the very top edge,
        // so pure hit-test rects extend slightly past maxY (NSRect.contains is half-open).
        let hasScreenAbove = NSScreen.screens.contains { other in
            other !== screen
                && abs(other.frame.minY - screen.frame.maxY) < 1
                && other.frame.minX < screen.frame.maxX
                && other.frame.maxX > screen.frame.minX
        }
        let overhang: CGFloat = hasScreenAbove ? 0 : 4
        topOverhang = overhang
        let topEdge = screen.frame.maxY + overhang

        // The count occupies only the right side, never a row below the camera.
        // External displays keep a separate, centered capsule.
        if notch {
            badge = NSRect(x: center - width / 2, y: top, width: width + ShelfLayout.countWing, height: cameraHeight)
            badgeHitRect = NSRect(x: badge.minX, y: badge.minY, width: badge.width, height: badge.height + overhang)
        } else if dynamicIsland {
            let pillY = screen.frame.maxY - satelliteTopGap - satellitePillHeight
            badge = NSRect(
                x: (center + resolvedCutoutWidth / 2 + island.pillHorizontalGap).rounded(),
                y: pillY,
                width: satellitePillHeight,
                height: satellitePillHeight
            )
            badgeHitRect = NSRect(x: badge.minX, y: badge.minY, width: badge.width, height: badge.height + satelliteTopGap + overhang)
        } else {
            badge = NSRect(x: center - 50, y: top - ShelfLayout.badgeHeight, width: 100, height: ShelfLayout.badgeHeight)
            badgeHitRect = NSRect(x: badge.minX, y: badge.minY, width: badge.width, height: badge.height + overhang)
        }
        // These two regions only observe movement. The outer one is for a pointer
        // already travelling toward the badge, never for a stationary pointer.
        let hoverBottom = (dynamicIsland ? badge.minY : top) - 68
        let hoverSeed = dynamicIsland ? badgeHitRect : badge
        hover = NSRect(x: hoverSeed.minX - 40, y: hoverBottom, width: hoverSeed.width + 80,
                       height: topEdge - hoverBottom)
        let approachBottom = hover.minY - 42
        approach = NSRect(x: hover.minX - 24, y: approachBottom,
                          width: hover.width + 48, height: topEdge - approachBottom)
        if notch {
            idleHoverRect = NSRect(x: center - neck / 2 - 14, y: top - 4, width: neck + 28, height: cameraHeight + 8)
        } else if dynamicIsland {
            idleHoverRect = badgeHitRect
        } else {
            idleHoverRect = badge.union(NSRect(x: center - 80, y: screen.frame.maxY - 10, width: 160, height: 14))
        }
        let zoneWidth = notch ? max(260, neck + 118) : 256
        let bottom = top - (notch ? 96 : 128)
        // Allow a fast file drag to land against the screen edge, including the gap.
        centeredTrigger = NSRect(x: center - zoneWidth / 2, y: bottom,
                         width: zoneWidth, height: topEdge - bottom)
    }

    @MainActor mutating func updateSatelliteLayout(
        systemState: SystemIslandState,
        policy: DynamicIslandConflictPolicy,
        satelliteWidth: CGFloat
    ) {
        guard isDynamicIsland else { return }
        let coord = DynamicIslandCoordinator.shared
        let gap = coord.pillHorizontalGap
        let pillH = satellitePillHeight
        let topGap = satelliteTopGap
        let pillY = screenMaxY - topGap - pillH

        let idleEdge = center + cutoutWidth / 2
        let edge: CGFloat
        switch systemState {
        case .idle: edge = idleEdge
        case .compactActivity(let rightEdge) where policy == .shiftRight:
            edge = max(idleEdge, rightEdge)
        case .compactActivity, .expanded:
            badge = .zero
            badgeHitRect = .zero
            idleHoverRect = .zero
            hover = .zero
            approach = .zero
            return
        }
        placeSatellite(NSRect(x: (edge + gap).rounded(), y: pillY, width: max(pillH, satelliteWidth), height: pillH))
    }

    // Hit testing follows the window, never the future destination of a slide.
    mutating func placeSatellite(_ frame: NSRect) {
        badge = frame
        let topEdge = screenMaxY + topOverhang
        badgeHitRect = NSRect(x: badge.minX, y: badge.minY, width: badge.width, height: topEdge - badge.minY)
        idleHoverRect = badgeHitRect
        let hoverBottom = badge.minY - 56
        hover = NSRect(x: badge.minX - 32, y: hoverBottom, width: badge.width + 64, height: topEdge - hoverBottom)
        let approachBottom = hover.minY - 36
        approach = NSRect(x: hover.minX - 20, y: approachBottom, width: hover.width + 40, height: topEdge - approachBottom)
    }

    // Extend the hover target to the last icon without changing the drag region.
    mutating func setRightWing(_ width: CGFloat) {
        guard hasNotch else { return }
        let extra = neck + max(ShelfLayout.countWing, width) - badge.width
        badge.size.width += extra
        badgeHitRect.size.width += extra
        hover.size.width += extra
        approach.size.width += extra
        idleHoverRect.size.width = neck + 14 + max(14, width)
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
        if isDynamicIsland {
            guard !idleHoverRect.isEmpty else { return false }
            return point.x >= idleHoverRect.minX && point.x < idleHoverRect.maxX &&
                point.y >= idleHoverRect.minY - 6 && point.y < approach.maxY
        }
        return point.x >= badge.minX && point.x < badge.maxX &&
        point.y >= badge.minY - 6 && point.y < approach.maxY
    }

    func arrival(at point: NSPoint, from previous: NSPoint?, elapsed: TimeInterval) -> Arrival {
        guard approach.contains(point) else { return .ignore }
        let close = acceptsPause(at: point)
        if isDynamicIsland && !close && point.y >= badge.minY { return .ignore }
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
    @Published var idleDisplay: TopBarIdleDisplay {
        didSet {
            guard idleDisplay != oldValue else { return }
            UserDefaults.standard.set(idleDisplay.rawValue, forKey: Self.idleDisplayKey)
            if enabled { refreshBadges() }
        }
    }
    @Published var showAIQuotaInNotch: Bool {
        didSet {
            guard showAIQuotaInNotch != oldValue else { return }
            UserDefaults.standard.set(showAIQuotaInNotch, forKey: Self.showAIQuotaInNotchKey)
            if enabled { refreshBadges() }
        }
    }
    @Published var notchQuotaMode: NotchQuotaMode {
        didSet {
            guard notchQuotaMode != oldValue else { return }
            UserDefaults.standard.set(notchQuotaMode.rawValue, forKey: Self.notchQuotaModeKey)
            if enabled { refreshBadges() }
        }
    }
    private static let notchQuotaModeKey = "shelf.notchQuotaMode"
    private static let idleDisplayKey = "shelf.idleDisplay"
    private static let showAIQuotaInNotchKey = "shelf.showAIQuotaInNotch"

    let processor = FileProcessorCoordinator()
    var clipboardManager: ClipboardManager?
    var aiQuotaManager: AIQuotaManager? {
        didSet {
            guard aiQuotaManager !== oldValue else { return }
            aiQuotaSub?.cancel()
            aiQuotaSub = aiQuotaManager?.objectWillChange
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    guard let self, self.enabled else { return }
                    self.refreshBadges()
                }
        }
    }
    var onRequestScreenshot: (() -> Void)?
    var onOpenAIQuotaSettings: (() -> Void)?
    private var filesEnabled = true
    private var clipboardEnabled = true
    private var aiQuotaEnabled = true
    private var screenPinEnabled = true
    private var screenPinHotkeyText = "⇧ ⌘ 2"
    private var clipboardHotkeyText = "⇧ ⌘ V"
    private var processorSub: AnyCancellable?
    private var processorRefreshPending = false
    private var lanSub: AnyCancellable?
    private var aiQuotaSub: AnyCancellable?
    private var lastActivity: ShelfActivity = .none
    private var pinnedOpen = false
    private var touchOpened = false
    private var touchDismissPanel: ShelfDismissPanel?
    private var touchMonitors: [Any] = []
    private var list = ShelfList()
    weak var pinManager: ScreenPinManager?
    private var library: ShelfGroupLibrary?
    var currentGroup: ShelfGroup? { list.current }
    var materialGroups: [ShelfGroup] { list.groups }
    var transientCount: Int { list.files.filter { $0.group?.saved != true }.count }
    private var localDropTarget: UUID?
    private var exportIsReusable = false
    private var loadingGroups = Set<UUID>()
    private var enabled = false

    var currentActivity: ShelfActivity {
        if processor.isBusy { return .processing(processor.progress) }
        if LANShareServer.shared.isActive { return .lanShare }
        return .none
    }

    override init() {
        let savedMode = UserDefaults.standard.string(forKey: Self.idleDisplayKey)
            .flatMap(TopBarIdleDisplay.init(rawValue:)) ?? .clipboard
        self.idleDisplay = savedMode
        self.notchQuotaMode = UserDefaults.standard.string(forKey: Self.notchQuotaModeKey)
            .flatMap(NotchQuotaMode.init(rawValue:)) ?? .combined
        self.showAIQuotaInNotch = UserDefaults.standard.bool(forKey: Self.showAIQuotaInNotchKey)
        super.init()
        processor.onOutputsReady = { [weak self] outputs in
            self?.addFiles(outputs, showShelf: true)
            self?.active?.canvas.selectOutputs(outputs)
        }
        processorSub = processor.objectWillChange.sink { [weak self] _ in
            guard let self, !self.processorRefreshPending else { return }
            self.processorRefreshPending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.processorRefreshPending = false
                self.active?.canvas.refreshProcessorBar()
                self.syncActivityBadges()
            }
        }
        lanSub = LANShareServer.shared.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async {
                self?.syncActivityBadges()
            }
        }
        DynamicIslandCoordinator.shared.onConfigurationChanged = { [weak self] in
            guard let self, self.enabled else { return }
            self.configureDisplays()
        }
        DynamicIslandCoordinator.shared.onStateChanged = { [weak self] in
            guard let self, self.enabled else { return }
            self.pollDynamicIslandStates(forceRefresh: true)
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
        if !filesEnabled && (armed || detectionRetry != nil) { endTargets() }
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
        refreshActiveLayout()
    }

    func refreshActiveLayout() {
        guard let active, !active.closing else { return }
        let targetHeight = active.targetHeight(files: list.shown, incoming: active.incoming, tab: active.canvas.activeTab, drawer: active.canvas.activeDrawer)
        let targetFrame = active.anchor.frame(height: targetHeight)
        let currentHeight = active.anchor.logicalHeight(forWindowHeight: active.panel.frame.height)
        let maxHeight = max(currentHeight, targetHeight)
        let workingFrame = active.anchor.frame(height: maxHeight)
        if active.incoming && active.target.isVisible {
            // Keep the original receiver and all prior landing points until release.
            active.setTargetFrame(active.target.frame.union(workingFrame))
        }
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
    fileprivate weak var active: ShelfDisplay?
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
    // Direct drags can outlive the source's touch stream without ever holding a mouse button.
    private var touchDragUntil: TimeInterval?
    private var probeUntil: TimeInterval = 0
    private var dynamicIslandTimer: Timer?
    private let islandOutput = IslandOutputMonitor()
    private var volumeHUDUntil: CFTimeInterval = 0
    private var volumeKeys: Any?

    private func stopIslandMonitoring() {
        dynamicIslandTimer?.invalidate()
        dynamicIslandTimer = nil
        islandOutput.stop()
        if let volumeKeys { NSEvent.removeMonitor(volumeKeys) }
        volumeKeys = nil
        volumeHUDUntil = 0
    }

    private func anticipateVolumeHUD() {
        guard enabled, DynamicIslandCoordinator.shared.simulatedState == .live else { return }
        volumeHUDUntil = CACurrentMediaTime() + 1.65
        for display in displays where display.anchor.isDynamicIsland {
            let next = display.systemIslandState.reservingVolumeHUD(center: display.anchor.center,
                                                                   width: display.anchor.cutoutWidth)
            // A volume key is an estimate, not a measurement of the final edge.
            // Repeated key events must not restart the settling interval.
            if display.pendingEdge == nil { receiveIslandState(next, on: display) }
        }
    }

    private func receiveIslandState(_ state: SystemIslandState, on display: ShelfDisplay) {
        let current = display.systemIslandState
        if state == current && display.pendingEdge == nil { return }
        if state != .expanded, current != .expanded, display.badge.isVisible,
           DynamicIslandCoordinator.shared.conflictPolicy == .shiftRight,
           !GlassAppearance.shared.reduceMotion {
            let now = CACurrentMediaTime()
            var pending = display.pendingEdge ?? PendingIslandEdge(state, at: now)
            if !pending.isReady(state, at: now) {
                display.pendingEdge = pending
                // Only accelerate the existing background probe during a change.
                // Never issue an accessibility query from the display link.
                if let timer = dynamicIslandTimer, timer.fireDate.timeIntervalSinceNow > 0.06 {
                    timer.fireDate = Date(timeIntervalSinceNow: 0.06)
                }
                return
            }
        }
        display.pendingEdge = nil
        if current != state {
            display.systemIslandState = state
            refreshBadges()
        }
    }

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
        if #available(macOS 27, *),
           let observer = NSEvent.addGlobalMonitorForEvents(matching: .directTouch, handler: { [weak self] event in
               guard let self, self.canReceiveFiles else { return }
               let contacts = event.touches(matching: .any, in: nil)
               // Some global events omit contacts. Only inspect phases, never the
               // other app's local coordinates or the position of the mouse.
               let touching = contacts.contains { !$0.phase.intersection(.touching).isEmpty }
               // A cancellation can also mean AppKit took over the gesture.
               // Leave the bounded probe running through that handoff.
               self.observeTouchDrag(ended: !touching && contacts.contains { $0.phase == .ended })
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
        target.canvas.clipboardState.selectedID = nil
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
        if display.canvas.activeTab == tab, display.canvas.activeDrawer == preservedDrawer,
           !display.incoming, !display.closing {
            if focusClipboard || tab == .clipboard { display.panel.focusForInteraction() }
            return
        }
        let targetHeight = display.targetHeight(files: list.shown, incoming: false, tab: tab, drawer: preservedDrawer)
        let targetFrame = display.anchor.frame(height: targetHeight)
        let currentHeight = display.anchor.logicalHeight(forWindowHeight: display.panel.frame.height)
        let maxHeight = max(currentHeight, targetHeight)
        let workingFrame = display.anchor.frame(height: maxHeight)
        // Expand transparent window instantly (non-blocking, top edge pinned to notch)
        // so CADisplayLink can spring-morph the Liquid Glass at 120Hz.
        if display.panel.frame != workingFrame {
            display.panel.setFrame(workingFrame, display: false, animate: false)
        }
        display.canvas.switchTabAnimated(to: tab, files: list.shown, drawer: preservedDrawer, targetWindowHeight: targetFrame.height) { [weak display] in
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
        let targetHeight = display.targetHeight(files: list.shown, incoming: false, tab: display.canvas.activeTab, drawer: drawer)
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
        stopIslandMonitoring()
        list.openID = nil
        localDropTarget = nil
        dragOriginWindow = nil
        endTargets()
        stopHover()
        stopOutsideTouches()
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
        startDynamicIslandMonitoringIfNeeded()
        if enabled { startHover() }
        for display in displays where display.anchor.isDynamicIsland && clipboardEnabled {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self, weak display] in
                guard let self, let display, self.enabled, self.clipboardEnabled, self.active == nil,
                      !self.armed, !display.panel.isVisible, self.count == 0 else { return }
                let drawer: NotchDrawerMode? = self.shouldRestoreAIQuotaDrawer ? .aiQuota : nil
                display.canvas.activeDrawer = drawer
                let h = display.targetHeight(files: [], incoming: false, tab: .clipboard, drawer: drawer)
                let frame = display.anchor.frame(height: h)
                display.panel.setFrame(frame, display: false)
                display.canvas.activeTab = .clipboard
                display.canvas.prepareClipboardLayout(windowHeight: frame.height)
            }
        }
    }

    private func startDynamicIslandMonitoringIfNeeded() {
        stopIslandMonitoring()
        guard enabled, displays.contains(where: { $0.anchor.isDynamicIsland }) else { return }
        islandOutput.start { [weak self] in self?.anticipateVolumeHUD() }
        // Volume keys also show the HUD at minimum/maximum without a level change.
        volumeKeys = NSEvent.addGlobalMonitorForEvents(matching: .systemDefined) { [weak self] event in
            guard event.subtype.rawValue == 8, [0, 1, 7].contains((event.data1 >> 16) & 0xffff),
                  (event.data1 >> 8) & 0xff == 0x0a else { return }
            MainActor.assumeIsolated { self?.anticipateVolumeHUD() }
        }
        pollDynamicIslandStates(forceRefresh: true)
        let timer = Timer(timeInterval: 0.40, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.pollDynamicIslandStates()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        dynamicIslandTimer = timer
    }

    private func pollDynamicIslandStates(forceRefresh: Bool = false) {
        guard enabled else { return }
        let coordinator = DynamicIslandCoordinator.shared
        var changed = false
        for display in displays where display.anchor.isDynamicIsland {
            if coordinator.simulatedState == .live {
                guard !display.probingIsland else { continue }
                display.probingIsland = true
                let anchor = display.anchor
                let screenTop = (NSScreen.screens.first?.frame.maxY ?? display.screen.frame.maxY) - display.screen.frame.maxY
                let width = display.screen.frame.width
                let center = anchor.center, cutout = anchor.cutoutWidth, height = anchor.cutoutHeight
                Task { @MainActor [weak self, weak display] in
                    let observed = await Task.detached(priority: .utility) {
                        DynamicIslandCoordinator.liveState(screenTop: screenTop, screenWidth: width,
                            center: center, width: cutout, height: height)
                    }.value
                    guard let display else { return }
                    display.probingIsland = false
                    guard let self, self.enabled, coordinator.simulatedState == .live,
                          self.displays.contains(where: { $0 === display }) else { return }
                    // Recheck on delivery so a probe started before a volume
                    // key cannot put the badge back underneath the HUD.
                    let state = CACurrentMediaTime() < self.volumeHUDUntil
                        ? observed.reservingVolumeHUD(center: center, width: cutout) : observed
                    coordinator.recordLive(state)
                    self.receiveIslandState(state, on: display)
                }
                continue
            }
            display.pendingEdge = nil
            let next = coordinator.detectSystemState(
                for: display.screen,
                idleCenterX: display.anchor.center,
                idleWidth: display.anchor.cutoutWidth,
                cutoutHeight: display.anchor.cutoutHeight
            )
            if display.systemIslandState != next {
                display.systemIslandState = next
                changed = true
            }
        }
        if changed || forceRefresh {
            refreshBadges()
        }
    }

    private func observe(_ event: NSEvent) {
        guard enabled, exporting.isEmpty else { return }
        switch event.type {
        case .leftMouseDown, .rightMouseDown:
            clearHover()
            lastMotion = nil
            stopDetectionRetry()
            if armed { endTargets() }
            touchDragUntil = nil
            dragOriginWindow = event.type == .leftMouseDown ? event.windowNumber : nil
            if let active {
                guard event.window !== active.panel, event.window !== active.badge else { return }
                let loc = event.window?.convertPoint(toScreen: event.locationInWindow) ?? event.locationInWindow
                let isPopupClick = (event.window?.level.rawValue ?? 0) >= NSWindow.Level.popUpMenu.rawValue
                let winUnderPointer = NSWindow.windowNumber(at: loc, belowWindowWithWindowNumber: 0)
                let isUnderPopup = NSApp.windows.contains { $0.windowNumber == winUnderPointer && $0.level.rawValue >= NSWindow.Level.popUpMenu.rawValue }
                if !isPopupClick && !isUnderPopup && !active.contains(loc) {
                    collapse()
                }
            }
        case .leftMouseDragged:
            guard filesEnabled else { return }
            if event.subtype == .touch && NSEvent.pressedMouseButtons & 1 == 0 {
                observeTouchDrag(ended: false)
            }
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
            if !touchDragging { probeFileDrag() }
        case .leftMouseUp:
            dragOriginWindow = nil
            stopDetectionRetry()
            dragChange = dragBoard.changeCount
            if touchDragging { observeTouchDrag(ended: true) }
            else if armed { disarmAfterMouseUp() }
        default: break
        }
    }

    private func observeTouchDrag(ended: Bool) {
        guard enabled, filesEnabled, exporting.isEmpty else { return }
        if ended {
            guard touchDragUntil != nil else { return }
            stopDetectionRetry()
            if armed {
                // AppKit may deliver prepare/perform after the contact has ended.
                let grace = receivingSequence == nil ? 0.25 : 1.5
                touchDragUntil = ProcessInfo.processInfo.systemUptime + grace
            } else {
                touchDragUntil = nil
            }
            return
        }
        if armed && touchDragUntil == nil { return }
        touchDragUntil = ProcessInfo.processInfo.systemUptime + 4
        if !armed { probeFileDrag() }
    }

    private func probeFileDrag() {
        // A long press can publish file types after the last touch event.
        // Poll only during this brief handoff, never while idle.
        probeUntil = ProcessInfo.processInfo.systemUptime + (touchDragging ? 1.5 : 0.5)
        if !touchDragging || detectionRetry == nil { detectFileDrag() }
        guard !armed, detectionRetry == nil else { return }
        let retry = Timer(timeInterval: 0.04, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                guard self.enabled, self.filesEnabled, self.exporting.isEmpty,
                      self.touchDragUntil != nil || NSEvent.pressedMouseButtons & 1 != 0,
                      ProcessInfo.processInfo.systemUptime < self.probeUntil else {
                    self.stopDetectionRetry()
                    self.touchDragUntil = nil
                    return
                }
                self.detectFileDrag()
            }
        }
        RunLoop.main.add(retry, forMode: .common)
        detectionRetry = retry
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
        guard enabled, filesEnabled, !armed, exporting.isEmpty else { return }
        let change = dragBoard.changeCount
        guard change != dragChange, dragBoard.types?.contains(.fileURL) == true else { return }
        dragChange = change
        armDropTargets()
    }

    private func armDropTargets(fromDock: Bool = false) {
        removeDismissPanel()
        dockDrag = fromDock
        stopDetectionRetry()
        dragGeneration &+= 1
        armed = true
        clearHover()
        displays.forEach { $0.arm() }
        // Some source apps swallow mouse-up. Only run this failsafe during a live file drag.
        let timer = Timer(timeInterval: 0.22, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                if let until = self.touchDragUntil {
                    if !self.preparingDrop && ProcessInfo.processInfo.systemUptime >= until {
                        self.endTargets()
                    }
                } else if NSEvent.pressedMouseButtons & 1 == 0 {
                    timer.invalidate()
                    self.disarmAfterMouseUp()
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        dropWatch = timer
    }

    fileprivate var canReceiveFiles: Bool { enabled && filesEnabled && exporting.isEmpty }
    fileprivate var touchDragging: Bool { touchDragUntil != nil }

    // A private dragging pasteboard may never appear on NSPasteboard.Name.drag.
    // The badge can still receive AppKit's real drag directly.
    fileprivate func enteredBadge() {
        guard !armed else { return }
        if NSEvent.pressedMouseButtons & 1 == 0 {
            touchDragUntil = ProcessInfo.processInfo.systemUptime + 4
        }
        armDropTargets()
    }

    fileprivate func updateTouchDrag() {
        if touchDragging {
            touchDragUntil = ProcessInfo.processInfo.systemUptime + 4
        }
    }

    fileprivate func receiving(_ sequence: Int, preparing: Bool = false) {
        receivingSequence = sequence
        updateTouchDrag()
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
                  !self.touchDragging, NSEvent.pressedMouseButtons & 1 == 0 else { return }
            if grace < 1, self.receivingSequence != nil { self.disarmAfterMouseUp(); return }
            self.endTargets()
        }
    }

    private func endTargets() {
        stopDetectionRetry()
        touchDragUntil = nil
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
        if wasArmed {
            refreshBadges()
            for display in displays where display.anchor.isDynamicIsland && display.anchor.hover.contains(pointerLocation()) {
                display.awaitExit = true
            }
        }
    }

    fileprivate var idleModule: Pane {
        switch idleDisplay {
        case .clipboard:
            if clipboardEnabled { return .clipboard }
        case .shelf:
            if filesEnabled { return .shelf }
        case .aiQuota:
            if aiQuotaEnabled { return .aiQuota }
        }
        return clipboardEnabled ? .clipboard : (filesEnabled ? .shelf : .aiQuota)
    }

    private var emptyDestination: Pane {
        clipboardEnabled ? .clipboard : (filesEnabled ? .shelf : .aiQuota)
    }

    fileprivate func openFromBadge(_ display: ShelfDisplay, requestFocus: Bool) {
        guard !armed, !display.incoming, exporting.isEmpty else { return }
        var destination = emptyDestination
        if filesEnabled && count > 0 {
            destination = .shelf
        }
        let openClipboard = destination == .clipboard || (!filesEnabled && clipboardEnabled)
        display.canvas.activeTab = openClipboard ? .clipboard : .files
        if destination == .clipboard {
            let state = display.canvas.clipboardState
            if !state.query.isEmpty { state.query = "" }
            if state.filter != .all { state.filter = .all }
            if state.selectedID != nil { state.selectedID = nil }
            display.canvas.clipboardState.focusTrigger &+= 1
        }
        show(display, incoming: false, requestFocus: requestFocus, quotaDrawer: destination == .aiQuota)
    }

    private func refreshBadges(restoring restored: ShelfDisplay? = nil) {
        if count != list.files.count { count = list.files.count }
        let activity = currentActivity
        lastActivity = activity
        let shouldMonitorHover = enabled && (count > 0 || activity != .none || filesEnabled || clipboardEnabled || aiQuotaEnabled)
        if shouldMonitorHover { startHover() } else { stopHover() }
        let showRightCount = count > 0
        let showLeftActivity = activity != .none
        let folder = count == 1 && list.files.first?.group == nil && list.files.first?.url.hasDirectoryPath == true
        let groups = list.groups.count
        let mode = idleModule
        let liveQuotaSnaps = aiQuotaEnabled ? (aiQuotaManager?.visibleSnapshots ?? []) : []
        let quotaSnaps = (DynamicIslandCoordinator.shared.injectDemoQuota && liveQuotaSnaps.count < 2)
            ? DynamicIslandCoordinator.demoQuotaSnapshots()
            : liveQuotaSnaps
        let lowThreshold = aiQuotaManager?.lowThresholdPercent ?? 15
        let showNotchQuota = mode == .aiQuota
        let externalQuotaSnaps = (count == 0 && activity == .none && mode == .aiQuota) ? quotaSnaps : []
        let externalWidth = Self.externalCapsuleWidth(count: count, activity: activity, quotaCount: externalQuotaSnaps.count)
        let islandPolicy = DynamicIslandCoordinator.shared.conflictPolicy

        for display in displays {
            if display.anchor.isDynamicIsland {
                let state = display.systemIslandState
                let shouldShowSatellite: Bool
                switch state {
                case .idle:
                    shouldShowSatellite = enabled && (filesEnabled || clipboardEnabled || aiQuotaEnabled)
                case .compactActivity:
                    shouldShowSatellite = enabled && islandPolicy == .shiftRight && (filesEnabled || clipboardEnabled || aiQuotaEnabled)
                case .expanded:
                    shouldShowSatellite = false
                }
                let satelliteQuota = (!quotaSnaps.isEmpty && (mode == .aiQuota || DynamicIslandCoordinator.shared.injectDemoQuota))
                    ? Array(quotaSnaps.prefix(2))
                    : []
                let satWidth = Self.satellitePillWidth(
                    height: display.anchor.satellitePillHeight,
                    quotaCount: satelliteQuota.count,
                    hasFiles: showRightCount,
                    hasActivity: showLeftActivity
                )
                display.updateSatelliteGeometry(
                    state: state,
                    policy: islandPolicy,
                    satelliteWidth: satWidth,
                    animated: shouldShowSatellite && display.badge.isVisible
                )
                display.badgeView.update(
                    count,
                    folder: folder,
                    groups: groups,
                    activity: activity,
                    idleModule: mode,
                    emptyDestination: emptyDestination,
                    notchQuota: satelliteQuota,
                    notchMode: notchQuotaMode,
                    externalQuota: [],
                    lowThreshold: lowThreshold
                )
                if !display.panel.isVisible { display.canvas.discardStaleContent(for: list.shown) }
                if display.badgeUnderlay && !armed && enabled { continue }
                if shouldShowSatellite {
                    if display === restored || !display.badge.isVisible {
                        display.awaitExit = !display.canReverseClose && display.anchor.hover.contains(pointerLocation())
                        display.canReverseClose = false
                        if display === restored {
                            display.badge.alphaValue = 1
                            display.badge.orderFrontRegardless()
                        } else if !display.badge.isVisible {
                            display.badge.alphaValue = 0
                            display.badge.orderFrontRegardless()
                            NSAnimationContext.runAnimationGroup { ctx in
                                ctx.duration = 0.20
                                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                                display.badge.animator().alphaValue = 1
                            }
                        }
                    }
                } else if display.badge.isVisible {
                    display.badge.orderOut(nil)
                }
                continue
            }

            let idleEntry = !display.anchor.hasNotch && (filesEnabled || clipboardEnabled || aiQuotaEnabled)
            let notchQuota = display.anchor.hasNotch && showNotchQuota ? quotaSnaps : []
            let leftWing: CGFloat = showLeftActivity ? ShelfLayout.activityWing : 0
            let rightWing = ShelfLayout.rightWingWidth(quotaCount: notchQuota.count, hasFiles: showRightCount)
            display.updateBadgeGeometry(leftWing: leftWing, rightWing: rightWing, externalWidth: externalWidth)
            display.badgeView.update(
                count,
                folder: folder,
                groups: groups,
                activity: activity,
                idleModule: mode,
                emptyDestination: emptyDestination,
                notchQuota: notchQuota,
                notchMode: notchQuotaMode,
                externalQuota: externalQuotaSnaps,
                lowThreshold: lowThreshold
            )
            display.caption?.update(
                count,
                folder: folder,
                groups: groups,
                activity: activity,
                idleModule: mode,
                notchQuota: notchQuota,
                notchMode: notchQuotaMode,
                externalQuota: externalQuotaSnaps,
                lowThreshold: lowThreshold
            )
            if !display.panel.isVisible { display.canvas.discardStaleContent(for: list.shown) }
            if display.badgeUnderlay && !armed && enabled { continue }
            if enabled && (showRightCount || showLeftActivity || idleEntry || !notchQuota.isEmpty) && !armed && display !== active && !display.closing {
                // The external badge can be visible under the retracting panel.
                // Reevaluate hover even when it doesn't need to be ordered in.
                if display === restored || !display.badge.isVisible {
                    display.awaitExit = !display.canReverseClose && display.anchor.hover.contains(pointerLocation())
                    display.canReverseClose = false
                    if !display.badge.isVisible { display.badge.orderFrontRegardless() }
                }
            } else {
                display.badge.orderOut(nil)
            }
        }
    }

    private static func satellitePillWidth(
        height: CGFloat,
        quotaCount: Int,
        hasFiles: Bool,
        hasActivity: Bool
    ) -> CGFloat {
        let slots = quotaCount + (hasFiles ? 1 : 0) + (hasActivity && quotaCount == 0 && !hasFiles ? 1 : 0)
        guard slots > 1 else { return height }
        let ringSize = min(28, max(22, height - 10))
        let spacing: CGFloat = 6
        return max(height, CGFloat(slots) * ringSize + CGFloat(slots - 1) * spacing + 14)
    }

    private static func externalCapsuleWidth(count: Int, activity: ShelfActivity, quotaCount: Int) -> CGFloat {
        if activity != .none { return 128 }
        if count == 0 && quotaCount > 0 {
            let shown = min(quotaCount, 3)
            return max(100, CGFloat(shown) * 52 + CGFloat(max(0, shown - 1)) * 8 + 20)
        }
        return 100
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
        if let outside = touchDismissPanel,
           hypot(point.x - outside.initialPointer.x, point.y - outside.initialPointer.y) > 1 {
            removeDismissPanel()
        }
        if let active { trackPointer(active) }
        guard !armed, exporting.isEmpty else { return }
        let previous = lastMotion
        lastMotion = (point, time)
        for display in displays where display.awaitExit && !display.anchor.hover.contains(point) && !display.anchor.idleHoverRect.contains(point) {
            display.awaitExit = false
        }

        // Active items or background status: fast arrival retrieval.
        if count > 0 || (currentActivity != .none && !clipboardEnabled) {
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
            $0 !== active && !$0.awaitExit && ($0.anchor.idleHoverRect.contains(point) || ($0.badge.isVisible && $0.badgeBodyFrame.contains(point)))
        }) else {
            clearHover()
            return
        }
        guard hoverDisplay !== idleTarget, NSEvent.pressedMouseButtons == 0 else { return }
        clearHover()
        hoverDisplay = idleTarget
        scheduleIdleDwell(for: idleTarget, delay: ShelfLayout.idleNotchDwell, canRetry: true)
        // Use the existing dwell, without delaying its deadline or doing any
        // work at launch. Skip a pointer that has already left either target.
        if clipboardEnabled {
            DispatchQueue.main.async { [weak self, weak idleTarget] in
                guard let self, let idleTarget, self.hoverDisplay === idleTarget,
                      self.count == 0, !self.armed, self.clipboardEnabled else { return }
                let height = idleTarget.targetHeight(files: [], incoming: false, tab: .clipboard)
                idleTarget.canvas.prepareClipboardLayout(windowHeight: idleTarget.anchor.frame(height: height).height)
            }
        }
    }

    private func scheduleIdleDwell(for idleTarget: ShelfDisplay, delay: TimeInterval, canRetry: Bool) {
        let task = DispatchWorkItem { [weak self, weak idleTarget] in
            guard let self, let idleTarget, self.hoverDisplay === idleTarget else { return }
            let loc = self.pointerLocation()
            let insideIdle = idleTarget.anchor.idleHoverRect.contains(loc) || (idleTarget.badge.isVisible && idleTarget.badgeBodyFrame.contains(loc))
            guard !self.armed, self.exporting.isEmpty, !idleTarget.awaitExit,
                  insideIdle,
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
            let focus = !(NSApp.keyWindow?.firstResponder is NSTextView)
            self.openFromBadge(idleTarget, requestFocus: focus)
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

    fileprivate func show(_ display: ShelfDisplay, incoming: Bool, dropped: Bool = false, requestFocus: Bool = false, quotaDrawer: Bool = false) {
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
        observeOutsideTouches()
        display.open(files: list.shown, incoming: incoming, allowDrop: filesEnabled, dropped: dropped, requestFocus: requestFocus, quotaDrawer: quotaDrawer)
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
        stopOutsideTouches()
        active = nil
        current.canReverseClose = automatic && !current.incoming && count > 0
        current.awaitExit = !automatic
        list.openID = nil
        current.close { [weak self, weak current] in
            guard let self else { return }
            if self.enabled { self.refreshBadges(restoring: current) }
            else { self.disposeDisplays() }
        }
    }

    // Direct contacts do not move the mouse. Route by destination window,
    // and only watch for new contacts while the shelf is on screen.
    private func observeOutsideTouches() {
        guard #available(macOS 27, *), touchMonitors.isEmpty else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(touchDeactivated),
            name: NSApplication.didResignActiveNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(touchAppChanged(_:)),
            name: NSWorkspace.didActivateApplicationNotification, object: nil)
        if let token = NSEvent.addLocalMonitorForEvents(matching: .directTouch, handler: { [weak self] event in
            if let window = event.window, !event.touches(matching: .began, in: nil).isEmpty {
                self?.dismissForOutsideTouch(in: window)
            }
            return event
        }) { touchMonitors.append(token) }
        if let token = NSEvent.addGlobalMonitorForEvents(matching: .directTouch, handler: { [weak self] event in
            // Global events belong to another process. Never use its window
            // coordinates or the location of a parked mouse to classify them.
            let contacts = event.touches(matching: .any, in: nil)
            guard contacts.isEmpty || contacts.contains(where: { $0.phase == .began }) else { return }
            self?.dismissForOutsideTouch(in: nil)
        }) { touchMonitors.append(token) }
    }

    @objc private func touchDeactivated() {
        if touchOpened { dismissForOutsideTouch(in: nil) }
    }

    @objc private func touchAppChanged(_ notification: Notification) {
        guard touchOpened,
              let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              app == NSWorkspace.shared.frontmostApplication else { return }
        dismissForOutsideTouch(in: nil)
    }

    private func stopOutsideTouches() {
        NotificationCenter.default.removeObserver(self, name: NSApplication.didResignActiveNotification, object: nil)
        NSWorkspace.shared.notificationCenter.removeObserver(self, name: NSWorkspace.didActivateApplicationNotification, object: nil)
        touchOpened = false
        removeDismissPanel()
        touchMonitors.forEach { NSEvent.removeMonitor($0) }
        touchMonitors.removeAll()
    }

    private func dismissForOutsideTouch(in window: NSWindow?) {
        guard let active, !active.incoming, !armed, !preparingDrop, exporting.isEmpty,
              window !== active.panel, window !== active.badge,
              window?.parent !== active.panel, active.panel.attachedSheet == nil,
              (window?.level.rawValue ?? 0) < NSWindow.Level.popUpMenu.rawValue else { return }
        clearHover()
        collapse()
    }

    // A nonactivating panel can lose key status without receiving a copy of
    // the contact (for example, when switching apps). Let AppKit settle first.
    fileprivate func touchPanelResigned(_ display: ShelfDisplay) {
        guard touchOpened, display === active else { return }
        DispatchQueue.main.async { [weak self, weak display] in
            guard let self, let display, self.touchOpened, display === self.active,
                  !display.panel.isKeyWindow, NSApp.modalWindow == nil else { return }
            self.dismissForOutsideTouch(in: NSApp.keyWindow)
        }
    }

    fileprivate func keepOpenForTouch(_ display: ShelfDisplay) {
        guard display === active, !display.incoming else { return }
        cancelDismiss()
        pinnedOpen = true
        touchOpened = true
        guard #available(macOS 27, *), touchDismissPanel == nil,
              display.panel.isVisible, !armed, exporting.isEmpty, !preparingDrop else { return }
        // A touch in the already-frontmost browser doesn't necessarily reach
        // an event monitor or change key status. Receive the first tap locally.
        let outside = ShelfDismissPanel(screen: display.screen)
        outside.onDismiss = { [weak self, weak display] in
            guard let self, let display, self.active === display else { return }
            self.dismissForOutsideTouch(in: nil)
        }
        touchDismissPanel = outside
        outside.order(.below, relativeTo: display.panel.windowNumber)
    }

    private func removeDismissPanel() {
        touchDismissPanel?.ignoresMouseEvents = true
        touchDismissPanel?.orderOut(nil)
        touchDismissPanel = nil
    }

    // A drag-window exit can be stale by the time the files appear.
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
        if !display.incoming, !armed, currentGroup != nil, display.canvas.activeTab == .files {
            browse(nil)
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
        let fromTouch = touchDragging
        let target = sender.flatMap { display.canvas.dropGroup(at: $0) }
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
            self.list.openID = nil
            if let target, self.owns(target) {
                var batch = ShelfList()
                batch.add(urls, fromDock: fromDock, supplied: supplied)
                if !self.appendMembers(batch.files, to: target) {
                    self.list.add(urls, fromDock: fromDock, supplied: supplied)
                }
            } else {
                self.list.add(urls, fromDock: fromDock, supplied: supplied)
            }
            if self.dragGeneration == generation, let display, self.enabled {
                self.show(display, incoming: false, dropped: true)
                if let id = target?.id ?? self.list.files.first(where: { $0.group == nil })?.id {
                    display.canvas.revealPage(containing: id)
                }
                self.endTargets()
                if fromTouch { self.keepOpenForTouch(display) }
                else { self.trackPointer(display) }
            }
            self.refreshBadges()
        }
        return true
    }

    func addFiles(_ urls: [URL], showShelf: Bool = true) {
        guard !urls.isEmpty else { return }
        if showShelf { list.openID = nil }
        list.add(urls, fromDock: false)
        refreshBadges()
        if showShelf && enabled {
            if displays.isEmpty { configureDisplays() }
            let target = active ?? displays.first { $0.screen.frame.contains(NSEvent.mouseLocation) } ?? displays.first
            if let target {
                show(target, incoming: false, dropped: true, requestFocus: false)
                if let id = list.files.first(where: { $0.group == nil })?.id {
                    target.canvas.revealPage(containing: id)
                }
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
                active.canvas.updateBackgroundFiles(list.shown)
                return
            }
            let targetHeight = active.targetHeight(files: list.shown, incoming: false, tab: .files, drawer: active.canvas.activeDrawer)
            let targetFrame = active.anchor.frame(height: targetHeight)
            if active.panel.frame != targetFrame {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                active.panel.setFrame(targetFrame, display: false, animate: false)
                CATransaction.commit()
            }
            active.canvas.present(files: list.shown, incoming: false, reusePage: true)
        }
    }

    func remove(_ ids: Set<UUID>) {
        guard exporting.isEmpty else { return }
        if let currentGroup {
            extract(ids, from: currentGroup)
            return
        }
        let eligible = ids.subtracting(list.groups.filter(\.saved).map(\.id))
        for group in list.groups where eligible.contains(group.id) {
            pinManager?.unbind(group.id)
        }
        list.remove(eligible)
        updateList()
    }

    private func updateList() {
        refreshBadges()
        if count == 0 {
            if active?.canvas.activeTab == .clipboard { return }
            collapse()
        } else {
            active?.canvas.present(files: list.shown, incoming: false, reusePage: true)
        }
    }

    func beginExport(_ ids: Set<UUID>) -> Bool {
        guard enabled, !ids.isEmpty, exporting.isEmpty else { return false }
        cancelDismiss()
        closeAfterPreview = false
        removeDismissPanel()
        exporting = ids
        localDropTarget = nil
        exportIsReusable = currentGroup != nil || materialGroups.contains { ids.contains($0.id) }
        return true
    }

    func endExport(_ operation: NSDragOperation) {
        let ids = exporting
        exporting.removeAll()
        dragChange = dragBoard.changeCount
        if let target = localDropTarget, operation.contains(.copy),
           let group = materialGroups.first(where: { $0.id == target }) {
            localDropTarget = nil
            merge(ids, into: group)
        } else if !exportIsReusable {
            list.finish(ids, operation: operation)
        }
        localDropTarget = nil
        exportIsReusable = false
        updateList()
        if let display = active { trackPointer(display) }
    }

    static func selfTest() -> Bool {
        let estimate = SystemIslandState.compactActivity(rightEdge: 980)
        let actual = SystemIslandState.compactActivity(rightEdge: 1017)
        var edgeFilter = PendingIslandEdge(estimate, at: 0)
        guard !edgeFilter.isReady(estimate, at: 0.3),
              !edgeFilter.isReady(actual, at: 0.40),
              !edgeFilter.isReady(actual, at: 0.48),
              edgeFilter.isReady(actual, at: 0.55) else { return false }
        var changing = PendingIslandEdge(estimate, at: 0)
        guard !changing.isReady(actual, at: 0.41), !changing.isReady(estimate, at: 0.52),
              changing.isReady(actual, at: 0.66) else { return false }
        for hz: Double in [60, 120] {
            var slide = SatelliteMotion(x: 0, destination: 86)
            for destination: CGFloat in [86, 112, 0] {
                slide.destination = destination
                let start = slide.x
                var settled = false
                for _ in 0..<Int(hz * 0.65) {
                    let before = slide.x
                    settled = slide.advance(by: 1 / hz)
                    guard (slide.x - before) * (destination - slide.x) >= 0,
                          abs(slide.x - before) < abs(destination - start) * 0.2 else { return false }
                    if settled { break }
                }
                guard settled, slide.x == destination else { return false }
            }
            slide.destination = 86
            guard !slide.advance(by: 0.2), slide.x > 0, slide.x < 30 else { return false }
            let turningPoint = slide.x
            slide.destination = 0
            guard !slide.advance(by: 1 / hz), slide.x > turningPoint else { return false }
            for _ in 0..<Int(hz * 0.65) { _ = slide.advance(by: 1 / hz) }
            guard slide.x == 0 else { return false }
        }
        // Keep the two terminal stops on the outer rims. See docs/clipboard-edges.md.
        // The space between cards keeps its width as its contrast fades away.
        guard ClipboardEdges.rowSpacing == 6,
              ClipboardEdges.BottomFade.gapBlend(overlap: -ClipboardEdges.rowSpacing) == 0,
              ClipboardEdges.BottomFade.gapBlend(overlap: -ClipboardEdges.rowSpacing / 2) == 0.5,
              ClipboardEdges.BottomFade.gapBlend(overlap: 0) == 1
        else { return false }
        let upper = ClipboardEdges.topStops
        guard upper.first?.position == 0, upper.first?.opacity == 0,
              upper.last?.position == 1, upper.last?.opacity == 1,
              zip(upper, upper.dropFirst()).allSatisfy({ $0.position < $1.position && $0.opacity < $1.opacity })
        else { return false }
        for camera: CGFloat in [0, 32, 38] {
            let top = ClipboardEdges.topInset(cameraHeight: camera)
            let firstCard = ShelfLayout.headerHeight(cameraHeight: camera) + ShelfLayout.bodyTop(cameraHeight: camera)
                + ShelfLayout.mainControl + ShelfLayout.clipboardGap + ClipboardEdges.rowInset
            guard ClipboardEdges.firstRowTop(topInset: top) == firstCard else { return false }
            let base = (camera > 0 ? ShelfLayout.notchClipboardHeight + camera : ShelfLayout.clipboardHeight)
                - ShelfLayout.bottomTrim
            let start = ShelfLayout.clipboardFooterY(cameraHeight: camera) - ClipboardEdges.BottomFade.leadIn
            for fraction: CGFloat in [0, 0.25, 0.5, 1, 0.75, 0.25, 0] {
                let edge = base + fraction * ShelfLayout.drawerExtra(.aiQuota)
                let extra = ClipboardEdges.BottomFade.visibleExtra(panelHeight: edge, cameraHeight: camera)
                let fade = ClipboardEdges.BottomFade(extra: extra)
                let shadeStart = ShelfBackdrop.fadeStart(height: edge, clipboardExtra: extra) * edge
                guard abs(shadeStart - (base - ShelfBackdrop.fadeDepth)) < 0.001,
                      fade.stops.first?.y == 0, fade.stops.first?.opacity == 1,
                      fade.stops.last?.opacity == 0, fade.stops.last?.y == edge - start,
                      fade.stops.contains(where: { $0.y == ClipboardEdges.BottomFade.leadIn && $0.opacity >= 0.9 }),
                      zip(fade.stops, fade.stops.dropFirst()).allSatisfy({ a, b in
                          // Reject a rapid opacity cliff just above the shortcuts.
                          a.y < b.y && a.opacity > b.opacity && a.opacity - b.opacity <= 0.04 * (b.y - a.y)
                      })
                else { return false }
            }
        }
        let points = ShelfBackdrop.panelLocations
        let tint = ShelfBackdrop.panelColors
        for height: CGFloat in [38, 142, 184, 339, 442] {
            let start = ShelfBackdrop.fadeStart(height: height)
            guard start >= 0.5, abs(height * (1 - start) - min(height / 2, ShelfBackdrop.fadeDepth)) < 0.001 else { return false }
        }
        let clipboardTint = ShelfBackdrop.clipboardColors
        guard clipboardTint.count == points.count, clipboardTint.first?.alpha == 1, clipboardTint.last?.alpha == 0,
              zip(clipboardTint, clipboardTint.dropFirst()).allSatisfy({ $0.alpha > $1.alpha }),
              zip(points, clipboardTint).contains(where: { $0.doubleValue >= 0.9 && $1.alpha > 0.06 }),
              tint.count == points.count, tint.first?.alpha == 1, tint.last?.alpha == 0,
              zip(tint, tint.dropFirst()).allSatisfy({ $0.alpha >= $1.alpha }),
              points.first == 0, points.last == 1,
              zip(points, points.dropFirst()).allSatisfy({ $0.doubleValue < $1.doubleValue }),
              (ShelfLayout.headerControlsHeight - ShelfLayout.compactControl) / 2 == ShelfLayout.verticalInset
        else { return false }
        for cameraHeight: CGFloat in [0, 32, 38] {
            let compact = cameraHeight > 0
            let width: CGFloat = compact ? 656 : 596
            let inset = ShelfLayout.edgeInset(floating: !compact)
            for paged in [false, true] {
                let pitch = ShelfLayout.tilePitch(width: width, floating: !compact, paged: paged)
                let outer = (width - CGFloat(ShelfLayout.pageSize - 1) * pitch - ShelfLayout.cardSide) / 2
                guard pitch >= ShelfLayout.cardSide + 8,
                      outer == inset + (paged ? ShelfLayout.pagerSide + 6 : 0) else { return false }
            }
            let top = ShelfLayout.bodyTop(cameraHeight: cameraHeight)
            let row = ShelfLayout.actionRowY(cameraHeight: cameraHeight)
            let bottom = ShelfLayout.filesHeight(cameraHeight: cameraHeight)
                - (compact ? 0 : ShelfLayout.floatingHeader) - ShelfLayout.bottomTrim
            let full = ShelfLayout.filesHeight(cameraHeight: cameraHeight)
            guard full == ShelfLayout.filesHeight(cameraHeight: cameraHeight, empty: true, quota: true),
                  full - ShelfLayout.filesHeight(cameraHeight: cameraHeight, empty: true) == ShelfLayout.mainControl + ShelfLayout.bodyGap,
                  top + ShelfLayout.headerHeight(cameraHeight: cameraHeight) ==
                    ShelfLayout.verticalInset + ShelfLayout.compactControl + ShelfLayout.bodyGap,
                  row + ShelfLayout.actionInset - top - ShelfLayout.cardSide == ShelfLayout.bodyGap,
                  bottom - (row + ShelfLayout.actionRowHeight - ShelfLayout.actionInset) == ShelfLayout.verticalInset else { return false }
        }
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
            let centerPoint = NSPoint(x: anchor.center, y: screen.frame.maxY)
            if anchor.isDynamicIsland {
                var probe = anchor
                probe.updateSatelliteLayout(systemState: .idle, policy: .shiftRight, satelliteWidth: 76)
                guard !probe.idleHoverRect.contains(centerPoint), !probe.acceptsPause(at: centerPoint) else { return false }
                let resting = probe.badge
                let cameraRight = anchor.center + anchor.cutoutWidth / 2
                let gap = DynamicIslandCoordinator.shared.pillHorizontalGap
                guard resting.minX == (cameraRight + gap).rounded(), resting.minX > cameraRight,
                      resting.width == 76, probe.badgeHitRect.minX == resting.minX else { return false }
                let edge = cameraRight + 86
                probe.updateSatelliteLayout(systemState: .compactActivity(rightEdge: edge), policy: .shiftRight, satelliteWidth: 76)
                guard probe.trigger.contains(probe.badge), probe.badge.minY >= probe.panelTop + 6, probe.badge == resting.offsetBy(dx: 86, dy: 0),
                      probe.idleHoverRect.contains(NSPoint(x: probe.badge.midX, y: probe.badge.midY)) else { return false }
                probe.updateSatelliteLayout(systemState: .idle, policy: .shiftRight, satelliteWidth: 76)
                guard probe.badge == resting else { return false }
                probe.updateSatelliteLayout(systemState: .compactActivity(rightEdge: edge), policy: .hide, satelliteWidth: 76)
                guard probe.badge.isEmpty else { return false }
                probe.updateSatelliteLayout(systemState: .expanded, policy: .shiftRight, satelliteWidth: 76)
                guard probe.badge.isEmpty, probe.idleHoverRect.isEmpty else { return false }
            }
            let topEdge = NSPoint(x: anchor.isDynamicIsland ? anchor.badge.midX : anchor.center, y: screen.frame.maxY)
            if !anchor.hasNotch && !anchor.idleHoverRect.contains(NSPoint(x: anchor.badge.midX, y: anchor.badge.midY)) { return false }
            guard anchor.idleHoverRect.contains(topEdge),
                  anchor.hover.contains(topEdge),
                  anchor.approach.contains(topEdge),
                  anchor.trigger.contains(topEdge),
                  anchor.acceptsPause(at: topEdge) else {
                return false
            }
        }
        guard ShelfLayout.badgeHeight == 24,
              ShelfLayout.externalTopGap(menuBarHeight: 38, scale: 2) == 7,
              ShelfLayout.externalTopGap(menuBarHeight: 32, scale: 1) == 4,
              ShelfLayout.rightWingWidth(quotaCount: 0, hasFiles: true) == ShelfLayout.countWing,
              ShelfLayout.rightWingWidth(quotaCount: 2, hasFiles: false) == 68,
              ShelfLayout.rightWingWidth(quotaCount: 4, hasFiles: true) == 158 else { return false }
        return true
    }
}

// MARK: - Material groups
extension ShelfController {
    var keepExport: Bool { exportIsReusable }
    var canAddExport: Bool { !exporting.isEmpty && !exportIsReusable && currentGroup == nil }
    var groupTaskActive: Bool { !loadingGroups.isEmpty || pinManager?.animatingGroup == true }
    var hasLoosePins: Bool { (pinManager?.looseCount ?? 0) > 0 }
    func owns(_ group: ShelfGroup) -> Bool { list.groups.contains { $0 === group } }
    func isOnDesktop(_ group: ShelfGroup) -> Bool { pinManager?.hasPins(group.id) == true }
    func routeLocalDrop(to group: ShelfGroup) -> Bool {
        guard canAddExport, owns(group) else { return false }
        localDropTarget = group.id
        return true
    }

    func connectGroups(to manager: ScreenPinManager, directory: URL) {
        pinManager = manager
        manager.groupShelf = self
        let store = ShelfGroupLibrary(directory: directory)
        do {
            let loaded = try store.read()
            library = store
            list.files.insert(contentsOf: loaded.map(ShelfFile.init(group:)), at: 0)
            count = list.files.count
        } catch {
            // A broken index must never be overwritten with a partial session.
            library = nil
            NSLog("素材组读取失败，已保留原索引：%@", error.localizedDescription)
        }
    }

    @discardableResult
    private func commitLibrary() -> Bool {
        do {
            guard let library else { throw CocoaError(.fileReadCorruptFile) }
            try library.write(list.groups)
            return true
        } catch {
            if !processor.isBusy { processor.showTransientStatus("素材组保存失败，原文件已保留", error: true) }
            return false
        }
    }

    func pinsChanged() {
        guard let active, !active.closing, !active.incoming else { return }
        active.canvas.refreshPinActions()
    }

    private func reloadGroups(reset: Bool = true) {
        refreshBadges()
        guard let active, !active.closing, !active.incoming else { return }
        if active.canvas.activeTab != .files {
            active.canvas.updateBackgroundFiles(list.shown)
        } else if reset {
            show(active, incoming: false, dropped: true)
        } else {
            updateList()
        }
    }
    func browse(_ group: ShelfGroup?) {
        guard exporting.isEmpty, !armed, group.map(owns) ?? true else { return }
        list.openID = group?.id
        reloadGroups()
    }

    private func nextGroupName() -> String {
        let used = Set(list.groups.map(\.name))
        var n = 1
        while used.contains(n == 1 ? "项目素材" : "项目素材 \(n)") { n += 1 }
        return n == 1 ? "项目素材" : "项目素材 \(n)"
    }
    @discardableResult
    func makeGroup(_ ids: Set<UUID>) -> ShelfGroup? {
        guard currentGroup == nil, exporting.isEmpty else { return nil }
        let chosen = list.files.filter { ids.contains($0.id) }
        guard chosen.count >= 2, chosen.allSatisfy({ $0.group == nil }) else { return nil }
        let group = ShelfGroup(name: nextGroupName(), members: chosen)
        list.remove(ids)
        list.files.insert(ShelfFile(group: group), at: 0)
        pinManager?.bindLoosePins(to: group)
        list.putSavedFirst()
        reloadGroups()
        active?.canvas.revealGroup(group.id)
        return group
    }
    private func appendMembers(_ files: [ShelfFile], to group: ShelfGroup) -> Bool {
        let original = group.members
        group.members = ShelfGroup.distinct(original + files)
        if group.saved && !commitLibrary() { group.members = original; return false }
        pinManager?.bindLoosePins(to: group)
        return true
    }
    func merge(_ ids: Set<UUID>, into group: ShelfGroup) {
        guard currentGroup == nil, owns(group), exporting.isEmpty else { return }
        let chosen = list.files.filter { $0.group == nil && ids.contains($0.id) }
        guard !chosen.isEmpty, appendMembers(chosen, to: group) else { return }
        list.remove(Set(chosen.map(\.id)))
        reloadGroups()
        active?.canvas.revealGroup(group.id)
    }

    func extract(_ ids: Set<UUID>, from group: ShelfGroup) {
        guard owns(group), exporting.isEmpty else { return }
        let original = group.members
        let removed = original.filter { ids.contains($0.id) }
        guard !removed.isEmpty else { return }
        let before = list.files
        group.members.removeAll { ids.contains($0.id) }
        if group.members.isEmpty { list.remove([group.id]) }
        if group.saved && !commitLibrary() {
            list.files = before
            group.members = original
            return
        }
        pinManager?.unbind(group.id, members: ids)
        for id in ids { group.poses[id] = nil }
        let urls = Set(removed.map { $0.displayURL.standardizedFileURL })
        list.files.removeAll { $0.group == nil && urls.contains($0.displayURL.standardizedFileURL) }
        list.files.insert(contentsOf: removed, at: 0)
        list.putSavedFirst()
        if group.members.isEmpty { list.openID = nil }
        reloadGroups(reset: group.members.isEmpty)
    }
    func toggleSaved(_ group: ShelfGroup) {
        guard owns(group), exporting.isEmpty else { return }
        snapshot(group)
        group.saved.toggle()
        guard commitLibrary() else { group.saved.toggle(); return }
        list.putSavedFirst()
        reloadGroups()
        active?.canvas.revealGroup(group.id)
    }
    func rename(_ group: ShelfGroup, to name: String) {
        let value = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        guard !value.isEmpty, owns(group), group.name != value else { return }
        let original = group.name
        group.name = value
        if group.saved && !commitLibrary() { group.name = original }
        group.revision += 1
        reloadGroups(reset: false)
    }
    func promptRename(_ group: ShelfGroup) {
        guard owns(group) else { return }
        collapse()
        let alert = NSAlert()
        alert.messageText = "重命名素材组"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 232, height: 24))
        field.stringValue = group.name
        alert.accessoryView = field
        alert.addButton(withTitle: "确定")
        alert.addButton(withTitle: "取消")
        alert.window.initialFirstResponder = field
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn { rename(group, to: field.stringValue) }
        showFilesTab()
    }

    func remember(_ win: PinWindow) {
        guard let group = list.groups.first(where: { $0.id == win.groupID }), let member = win.memberID else { return }
        group.poses[member] = PinPose(window: win, order: group.poses[member]?.order ?? 0)
        if group.saved { commitLibrary() }
    }
    private func snapshot(_ group: ShelfGroup) {
        guard let manager = pinManager else { return }
        for (i,w) in manager.members(of: group.id).enumerated() {
            if let id = w.memberID { group.poses[id] = PinPose(window: w, order: i) }
        }
    }
    func snapshotGroupLayouts() {
        for group in materialGroups { snapshot(group) }
        if materialGroups.contains(where: \.saved) { commitLibrary() }
    }
    func cleanUpGroupsOnQuit() { library?.cleanUpOnQuit() }
    func collectPins(from window: PinWindow? = nil) {
        guard enabled, filesEnabled, exporting.isEmpty, !armed, let manager = pinManager else { return }
        if let id = window?.groupID, let group = materialGroups.first(where: { $0.id == id }) {
            togglePins(group)
            return
        }
        let pins = manager.freePins
        guard !pins.isEmpty else { return }
        manager.finishFlight()
        var files = [ShelfFile](), poses = [UUID: PinPose](), seen = Set<URL>()
        for (i,w) in pins.enumerated() {
            var url = w.unchangedURL
            if let candidate = url, seen.contains(candidate.standardizedFileURL) { url = nil }
            guard let url = url ?? w.persistTempImage() else {
                (window ?? w).showHUD("收起失败，贴图已保留", symbol: "exclamationmark.triangle")
                return
            }
            seen.insert(url.standardizedFileURL)
            let file = ShelfFile(url)
            files.append(file)
            poses[file.id] = PinPose(window: w, order: i)
        }
        let group = ShelfGroup(name: nextGroupName(), members: files, poses: poses)
        list.files.removeAll { $0.group == nil && seen.contains($0.displayURL.standardizedFileURL) }
        list.files.insert(ShelfFile(group: group), at: 0)
        list.putSavedFirst()
        collapse()
        refreshBadges()
        manager.collect(pins)
    }
    func togglePins(_ group: ShelfGroup) {
        guard enabled, filesEnabled, screenPinEnabled, owns(group), !armed, exporting.isEmpty,
              !loadingGroups.contains(group.id), let manager = pinManager else { return }
        manager.finishFlight()
        let pins = manager.members(of: group.id)
        if !pins.isEmpty {
            // If the source has been replaced or removed while a pin was up,
            // retain the actual on-screen pixels, never overwrite the source.
            let before = group.members
            var replacements = [UUID: ShelfFile]()
            for pin in pins where pin.unchangedURL == nil {
                guard let id = pin.memberID,
                      let url = pin.persistTempImage() else {
                    pin.showHUD("收起失败，贴图已保留", symbol: "exclamationmark.triangle")
                    return
                }
                replacements[id] = ShelfFile(url, id: id)
            }
            if !replacements.isEmpty { group.members = before.map { replacements[$0.id] ?? $0 } }
            snapshot(group)
            if group.saved && !commitLibrary() {
                group.members = before
                pins.first?.showHUD("保存失败，贴图已保留", symbol: "exclamationmark.triangle")
                return
            }
            collapse()
            manager.collect(pins)
        } else if !group.images.isEmpty, let screen = active?.screen ?? NSScreen.screens.first(where: { $0.frame.contains(pointerLocation()) }) ?? NSScreen.main {
            loadingGroups.insert(group.id)
            collapse()
            manager.restore(group, on: screen) { [weak self] missing in
                guard let self else { return }
                self.loadingGroups.remove(group.id)
                if missing > 0 && self.owns(group) && !self.processor.isBusy {
                    self.processor.showTransientStatus("\(missing) 张图片无法读取，已保留在组内", error: true)
                    if self.active == nil && !self.armed { self.preview() }
                }
            }
        }
    }
}

@MainActor
private final class ShelfDismissPanel: NSPanel {
    let initialPointer = NSEvent.mouseLocation
    var onDismiss: (() -> Void)?
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    init(screen: NSScreen) {
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        isOpaque = false
        // Fully clear windows are skipped by WindowServer hit testing.
        backgroundColor = NSColor.black.withAlphaComponent(1.0 / 255)
        hasShadow = false
        isReleasedWhenClosed = false
        isMovable = false
        hidesOnDeactivate = false
        acceptsMouseMovedEvents = true
        animationBehavior = .none
        collectionBehavior = [.fullScreenAuxiliary, .transient, .ignoresCycle]
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        setAccessibilityElement(false)
        setFrame(screen.frame, display: false)
        if let view = contentView {
            view.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(dismissTap)))
        }
    }

    @objc private func dismissTap() { onDismiss?() }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .directTouch, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel:
            dismissTap()
        default:
            super.sendEvent(event)
        }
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
        if let display = (contentView as? ShelfCanvas)?.display {
            display.owner?.touchPanelResigned(display)
        }
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, isKeyWindow, let canvas = contentView as? ShelfCanvas {
            let isComposing = (firstResponder as? NSTextView)?.hasMarkedText() == true
            if !isComposing {
                if canvas.activeTab == .clipboard, canvas.handleClipboardKeyEvent(event) {
                    return
                }
                if canvas.activeTab == .clipboard { canvas.focusSearchForTyping() }
                if canvas.activeTab == .files,
                   event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                   event.charactersIgnoringModifiers?.lowercased() == "a" {
                    canvas.selectAllFiles()
                    return
                }
                if event.keyCode == 53 {
                    cancelOperation(nil)
                    return
                }
            }
        }
        if !ignoresMouseEvents {
            if event.type == .directTouch, let display = (contentView as? ShelfCanvas)?.display,
               !event.touches(matching: .began, in: nil).isEmpty {
                display.owner?.keepOpenForTouch(display)
                focusForInteraction()
            } else if event.type == .leftMouseDown {
                focusForInteraction()
            }
        }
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

// Ignore transient widths during the system spring. Bound the wait even if
// the activity keeps changing, and let a cancelled transition settle in place.
private struct PendingIslandEdge {
    private let started: CFTimeInterval
    private var changed: CFTimeInterval
    private var last: SystemIslandState

    init(_ state: SystemIslandState, at time: CFTimeInterval) {
        started = time
        changed = time
        last = state
    }

    mutating func isReady(_ state: SystemIslandState, at time: CFTimeInterval) -> Bool {
        if state != last {
            last = state
            changed = time
        }
        let age = time - started
        return age >= 0.65 || (age >= (state == .idle ? 0.14 : 0.42) && time - changed >= 0.14)
    }
}

// Exact critically damped translation. A new system edge changes only the
// destination, preserving subpixel position and velocity across notifications.
private struct SatelliteMotion {
    var x: CGFloat
    var destination: CGFloat
    private(set) var velocity: CGFloat = 0

    mutating func advance(by elapsed: TimeInterval) -> Bool {
        let dt = CGFloat(min(1.0 / 30, max(0, elapsed)))
        let rate: CGFloat = 18
        let offset = x - destination
        let slope = velocity + rate * offset
        let decay = exp(-rate * dt)
        x = destination + (offset + slope * dt) * decay
        velocity = (velocity - rate * slope * dt) * decay
        guard abs(x - destination) < 0.10, abs(velocity) < 2 else { return false }
        x = destination
        velocity = 0
        return true
    }
}

@MainActor
private final class ShelfDisplay: NSObject {
    private var satelliteMotion = SatelliteMotion(x: 0, destination: 0)
    private var satelliteLink: CADisplayLink?
    private var lastSatelliteTick: CFTimeInterval = 0
    let screen: NSScreen
    private(set) var anchor: ShelfAnchor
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
    var currentLeftWing: CGFloat = 0
    var currentRightWing: CGFloat = 0
    var probingIsland = false
    var pendingEdge: PendingIslandEdge?
    var systemIslandState: SystemIslandState = .idle
    var canRetrieve: Bool { !awaitExit && (closing ? canReverseClose : badge.isVisible) }
    private(set) var badgeUnderlay = false
    var completedDrag: Int?

    // The extra space for the fillets must not widen the hover target.
    var badgeBodyFrame: NSRect {
        anchor.isDynamicIsland ? anchor.badge : badge.frame.insetBy(dx: badgeView.cornerInset, dy: 0)
    }

    func contains(_ point: NSPoint) -> Bool {
        let topOverhang: CGFloat = anchor.idleHoverRect.maxY > screen.frame.maxY ? 4 : 0
        let inPanel = point.x >= panel.frame.minX && point.x <= panel.frame.maxX &&
                      point.y >= panel.frame.minY && point.y <= panel.frame.maxY + topOverhang
        let liveBadge = badgeBodyFrame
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
        // The external capsule itself remains below the moving glass. Only
        // the notch needs a second copy to animate its two wings separately.
        caption = a.hasNotch ? ShelfCapsule(
            frame: NSRect(origin: .zero, size: a.badge.size),
            hint: false, attached: true, captionOnly: true
        ) : nil
        if a.hasNotch || a.isDynamicIsland { cue = nil } else {
            let pill = ShelfCapsule(frame: NSRect(x: (a.trigger.width - a.neck) / 2,
                y: a.panelTop - a.trigger.minY - 32, width: a.neck, height: 32), hint: true)
            receiver.addSubview(pill)
            cue = pill
        }
        target = ShelfPanel(frame: a.trigger, view: receiver)
        // Keep AppKit's original drag destination above the animation for the entire drop.
        target.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + (a.isDynamicIsland ? 4 : 3))
        target.backgroundColor = NSColor.black.withAlphaComponent(0.01)
        badge = ShelfPanel(frame: a.badge, view: badgeView)
        badge.acceptsMouseMovedEvents = true
        if a.isDynamicIsland {
            badge.hasShadow = false
            badge.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 3)
        }

        panel = ShelfPanel(frame: a.frame(height: ShelfLayout.filesHeight(cameraHeight: a.cameraHeight)), view: canvas)
        // Native NSGlassEffectView(style: .regular) renders its own optical shadow.
        panel.hasShadow = false
        panel.acceptsMouseMovedEvents = true
        super.init()
        receiver.display = self
        badgeView.display = self
        canvas.display = self
        canvas.owner = owner
        canvas.neck = a.neck
        canvas.floating = !a.hasNotch
        canvas.dynamicIsland = a.isDynamicIsland
        canvas.cameraHeight = a.cameraHeight
        if let caption {
            caption.alphaValue = 0
            canvas.addSubview(caption)
            canvas.notchCaption = caption
        }
        badgeView.activate = { [weak self] touch in
            guard let self, self.badge.isVisible, !self.badgeUnderlay, let owner = self.owner else { return }
            if self.anchor.isDynamicIsland && owner.active === self {
                owner.collapse()
            } else {
                owner.openFromBadge(self, requestFocus: true)
                if touch { owner.keepOpenForTouch(self) }
            }
        }
    }

    // Keep the real caption stationary while the tray changes shape.
    func setBadgeUnderlay(_ visible: Bool) {
        guard visible != badgeUnderlay else { return }
        badgeUnderlay = visible
        badge.ignoresMouseEvents = visible
        let animateCaption = visible && !GlassAppearance.shared.reduceMotion
        badgeView.setCaptionOnly(animateCaption && closing && !anchor.isDynamicIsland)
        if visible {
            badgeView.alphaValue = animateCaption && closing ? 0 : 1
            badge.order(animateCaption ? .above : .below, relativeTo: panel.windowNumber)
        } else if !closing {
            badge.orderOut(nil)
        }
        if !visible { badgeView.alphaValue = 1 }
    }

    // Only enlarge the file receiver during a touch drag. Hover and tap
    // hit-testing continue to use the original anchor, including while sliding.
    private var dropTrigger: NSRect {
        let base = anchor.trigger
        guard owner?.touchDragging == true else { return base }
        let left = max(screen.frame.minX, base.minX - 96)
        let right = min(screen.frame.maxX, base.maxX + 96)
        let bottom = max(screen.frame.minY, base.minY - 48)
        return NSRect(x: left, y: bottom, width: right - left, height: base.maxY - bottom)
    }

    private func fitDropTarget() {
        let zone = dropTrigger
        setTargetFrame(panel.isVisible && !closing ? zone.union(panel.frame) : zone)
    }

    func arm() {
        setBadgeUnderlay(false)
        completedDrag = nil
        // The island is the visual origin of the drop. Keep it in place
        // beneath the transparent receiver instead of swapping in a second cue.
        if !anchor.isDynamicIsland { badge.orderOut(nil) }
        fitDropTarget()
        cue?.isHidden = panel.isVisible
        cue?.alphaValue = 1
        target.orderFrontRegardless()
        guard let cue, !cue.isHidden, !GlassAppearance.shared.reduceMotion else { return }
        cue.alphaValue = 0.1
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            cue.animator().alphaValue = 1
        }
    }

    fileprivate func setTargetFrame(_ frame: NSRect) {
        if target.frame != frame { target.setFrame(frame, display: false) }
        cue?.setFrameOrigin(NSPoint(x: (frame.width - anchor.neck) / 2,
                                    y: anchor.panelTop - frame.minY - 32))
    }

    func disarm() {
        target.orderOut(nil)
        setTargetFrame(anchor.trigger)
    }

    func targetHeight(files: [ShelfFile], incoming: Bool, tab: ShelfTab, drawer: NotchDrawerMode? = nil) -> CGFloat {
        let hasQuota = canvas.hasVisibleQuota
        let base = ShelfLayout.filesHeight(cameraHeight: anchor.cameraHeight, empty: incoming || files.isEmpty, quota: hasQuota)
        if incoming { return base }
        let filesOn = owner?.filesEnabledFlag ?? true
        let clipOn = owner?.clipboardEnabledFlag ?? true
        let quotaOn = owner?.aiQuotaEnabledFlag ?? true
        if !filesOn && !clipOn && quotaOn {
            return (anchor.hasNotch ? 0 : ShelfLayout.floatingHeader) + ShelfLayout.bodyTop(cameraHeight: anchor.cameraHeight) + ShelfLayout.verticalInset + NotchDrawerMode.aiQuota.height + ShelfLayout.bottomTrim
        }
        let quotaExtra = drawer == .aiQuota && hasQuota ? ShelfLayout.drawerExtra(.aiQuota) : 0
        if tab == .clipboard {
            return (anchor.hasNotch ? ShelfLayout.notchClipboardHeight : ShelfLayout.clipboardHeight) + quotaExtra
        }
        guard !files.isEmpty, let drawer, drawer != .aiQuota else { return base + quotaExtra }
        return base + ShelfLayout.drawerExtra(drawer)
    }

    func updateSatelliteGeometry(
        state: SystemIslandState,
        policy: DynamicIslandConflictPolicy,
        satelliteWidth: CGFloat,
        animated: Bool
    ) {
        guard anchor.isDynamicIsland else { return }
        var layout = anchor
        layout.updateSatelliteLayout(systemState: state, policy: policy, satelliteWidth: satelliteWidth)
        var frame = layout.badge
        guard !frame.isEmpty else {
            stopSatelliteMotion()
            anchor = layout
            syncSatelliteTarget()
            return
        }

        let current = anchor.badge
        if animated && !current.isEmpty && !GlassAppearance.shared.reduceMotion &&
            (satelliteLink != nil || current.minX != frame.minX) {
            if satelliteLink == nil {
                satelliteMotion = SatelliteMotion(x: current.minX, destination: frame.minX)
                let link = screen.displayLink(target: self, selector: #selector(slideSatellite(_:)))
                let hz = Float(screen.maximumFramesPerSecond)
                if hz > 60 {
                    link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: hz, preferred: hz)
                }
                lastSatelliteTick = CACurrentMediaTime()
                link.add(to: .main, forMode: .common)
                satelliteLink = link
            } else {
                satelliteMotion.destination = frame.minX
            }
            // Temporarily cover the travel distance with a clear host. Move
            // only the live capsule layer, including fractions of a point.
            let path = badge.frame.union(frame).union(current)
            frame.origin.x = current.minX
            placeSatellite(frame, in: path)
        } else {
            stopSatelliteMotion()
            placeSatellite(frame, in: frame)
        }
    }

    private func placeSatellite(_ frame: NSRect, in host: NSRect) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if badge.frame != host { badge.setFrame(host, display: false) }
        badgeView.positionSatellite(width: frame.width, offset: frame.minX - host.minX)
        CATransaction.commit()
        anchor.placeSatellite(frame)
        syncSatelliteTarget()
        if panel.isVisible { syncIslandOrigin() }
    }

    @objc private func slideSatellite(_ link: CADisplayLink) {
        guard link === satelliteLink else { return }
        let time = link.targetTimestamp
        let finished = satelliteMotion.advance(by: time - lastSatelliteTick)
        lastSatelliteTick = time
        let finish = finished || !badge.isVisible || GlassAppearance.shared.reduceMotion
        var frame = anchor.badge
        frame.origin.x = finish ? satelliteMotion.destination : satelliteMotion.x
        if finish { stopSatelliteMotion() }
        placeSatellite(frame, in: finish ? frame : badge.frame)
    }

    private func stopSatelliteMotion() {
        satelliteLink?.invalidate()
        satelliteLink = nil
    }

    private func syncSatelliteTarget() {
        if target.isVisible && completedDrag == nil {
            fitDropTarget()
        }
    }

    func updateBadgeGeometry(leftWing: CGFloat, rightWing: CGFloat, externalWidth: CGFloat) {
        currentLeftWing = anchor.hasNotch ? leftWing : 0
        currentRightWing = anchor.hasNotch ? rightWing : 0
        anchor.setRightWing(currentRightWing)
        if anchor.hasNotch {
            let frame = NSRect(
                x: anchor.center - anchor.neck / 2 - leftWing,
                y: anchor.top,
                width: anchor.neck + leftWing + rightWing,
                height: anchor.cameraHeight
            )
            let inset = leftWing + rightWing > 0 ? ShelfNotchCorners.restingReach : 0
            let windowFrame = frame.insetBy(dx: -inset, dy: 0)
            if badge.frame != windowFrame { badge.setFrame(windowFrame, display: false) }
            badgeView.frame = NSRect(origin: .zero, size: windowFrame.size)
            badgeView.layoutCapsule(inset: inset)
            if let caption, caption.frame.size != frame.size {
                caption.frame = NSRect(origin: caption.frame.origin, size: frame.size)
            }
        } else {
            let frame = NSRect(
                x: anchor.center - externalWidth / 2,
                y: anchor.top - ShelfLayout.badgeHeight,
                width: externalWidth,
                height: ShelfLayout.badgeHeight
            )
            if badge.frame != frame { badge.setFrame(frame, display: true) }
            badgeView.frame = NSRect(origin: .zero, size: frame.size)
            if let caption, caption.frame.size != frame.size {
                caption.frame = NSRect(origin: caption.frame.origin, size: frame.size)
            }
        }
    }

    private func syncIslandOrigin() {
        let rect = anchor.badge
        canvas.compactExtension = rect.isEmpty ? anchor.satellitePillHeight : rect.height
        canvas.neck = rect.isEmpty ? anchor.cutoutWidth : rect.width
        canvas.islandOffset = rect.isEmpty ? 0 : rect.midX - anchor.center
    }

    func open(files: [ShelfFile], incoming: Bool, allowDrop: Bool, dropped: Bool, requestFocus: Bool = false, quotaDrawer: Bool = false) {
        let expanded = panel.isVisible && !closing
        let reversing = panel.isVisible && closing && !incoming
        if expanded && self.incoming == incoming && !dropped {
            if requestFocus { panel.focusForInteraction() }
            return
        }
        let routedFromDrag = self.incoming && anchor.isDynamicIsland
        self.incoming = incoming
        let retrieving = !incoming && !files.isEmpty && !dropped && canvas.activeTab == .files
        canReverseClose = false
        closing = false
        cue?.isHidden = true
        if !expanded {
            if anchor.isDynamicIsland {
                if !reversing { syncIslandOrigin() }
            } else {
                canvas.compactExtension = !incoming && !anchor.hasNotch && (badge.isVisible || reversing) ? ShelfLayout.badgeHeight : 0
                // The resting badge is still hidden when the user reverses a close.
                // Retain its asymmetric wings until the current motion finishes.
                if !reversing {
                    let fromNotchBadge = !incoming && anchor.hasNotch && badge.isVisible
                    canvas.compactLeft = fromNotchBadge ? currentLeftWing : 0
                    canvas.compactRight = fromNotchBadge ? currentRightWing : 0
                }
                canvas.neck = anchor.hasNotch || incoming ? anchor.neck : max(anchor.badge.width, badge.frame.width)
            }
        }
        if !canvas.filesEnabled && canvas.clipboardEnabled {
            canvas.activeTab = .clipboard
        } else if canvas.filesEnabled && !canvas.clipboardEnabled {
            canvas.activeTab = .files
        }
        if incoming || (dropped && routedFromDrag) {
            canvas.activeDrawer = nil
        } else if quotaDrawer {
            canvas.activeDrawer = .aiQuota
        } else if dropped || !expanded {
            canvas.activeDrawer = (owner?.shouldRestoreAIQuotaDrawer ?? false) ? .aiQuota : nil
        } else if canvas.activeDrawer != .aiQuota {
            canvas.activeDrawer = (owner?.shouldRestoreAIQuotaDrawer ?? false) ? .aiQuota : nil
        }
        let height = targetHeight(files: files, incoming: incoming, tab: canvas.activeTab, drawer: canvas.activeDrawer)
        let frame = anchor.frame(height: height)
        let routed = incoming && target.isVisible
        if routed { setTargetFrame(dropTrigger.union(frame)) }
        panel.ignoresMouseEvents = routed
        if !allowDrop || routed { canvas.unregisterDraggedTypes() }
        else if canvas.registeredDraggedTypes.isEmpty { canvas.registerForDraggedTypes([.fileURL]) }
        if panel.frame != frame { panel.setFrame(frame, display: false) }
        canvas.present(files: files, incoming: incoming, dropped: dropped, reusePage: retrieving)
        if !expanded && !reversing { canvas.prepareSearchFocus(incoming: incoming) }
        // Complete the key transition at compact size, before the first
        // expansion tick. Never put the glass on top of the drag receiver.
        panel.orderFrontRegardless()
        AlwaysHoverTracker.shared.refreshMonitorState()
        if incoming || requestFocus { panel.focusForInteraction() }
        if anchor.isDynamicIsland {
            badge.ignoresMouseEvents = false
        } else if !expanded && canvas.compactExtension > 0 {
            setBadgeUnderlay(true)
        } else {
            setBadgeUnderlay(false)
            badge.orderOut(nil)
        }
        if !expanded { canvas.expand() }
    }

    func close(completion: @escaping () -> Void) {
        ShelfTooltipPanel.shared.hide()
        incoming = false
        closing = true
        if target.isVisible && completedDrag == nil { setTargetFrame(dropTrigger) }
        let hasNotchWings = currentLeftWing > 0 || currentRightWing > 0
        let returningToBadge = !target.isVisible && ((owner?.count ?? 0) > 0 || hasNotchWings)
        if anchor.isDynamicIsland {
            syncIslandOrigin()
        } else {
            canvas.compactExtension = !target.isVisible && !anchor.hasNotch ? ShelfLayout.badgeHeight : 0
            canvas.compactLeft = returningToBadge && anchor.hasNotch ? currentLeftWing : 0
            canvas.compactRight = returningToBadge && anchor.hasNotch ? currentRightWing : 0
            if !anchor.hasNotch { canvas.neck = target.isVisible ? anchor.neck : max(anchor.badge.width, badge.frame.width) }
        }
        panel.ignoresMouseEvents = true
        setBadgeUnderlay(canvas.compactExtension > 0 && !anchor.isDynamicIsland)
        canvas.retract { [weak self] in
            guard let self else { return }
            ShelfTooltipPanel.shared.hide()
            self.cue?.isHidden = self.target.isVisible && self.completedDrag != nil
            // Restore the compact hit target before removing the moving panel.
            // On external displays the real capsule is already in place.
            self.setBadgeUnderlay(false)
            self.closing = false
            completion()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.panel.orderOut(nil)
            CATransaction.commit()
            AlwaysHoverTracker.shared.refreshMonitorState()
            // refreshBadges discards the page when its file IDs change.
            if !returningToBadge {
                self.canvas.releaseContent(keepClipboard: self.anchor.isDynamicIsland && self.canvas.clipboardEnabled)
            }
        }
    }

    func dispose() {
        stopSatelliteMotion()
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
        guard sender.draggingSource == nil, let display, let owner = display.owner, owner.canReceiveFiles,
              display.completedDrag != sender.draggingSequenceNumber,
              sender.draggingPasteboard.types?.contains(.fileURL) == true else { return [] }
        let op = allowed(sender)
        if !op.isEmpty {
            if self === display.badgeView { owner.enteredBadge() }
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
    override func wantsPeriodicDraggingUpdates() -> Bool { display?.owner?.touchDragging == true }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard sender.draggingSource == nil, let display, let owner = display.owner, owner.canReceiveFiles,
              display.completedDrag != sender.draggingSequenceNumber else { return [] }
        guard sender.draggingPasteboard.types?.contains(.fileURL) == true else { return [] }
        let op = allowed(sender)
        if !op.isEmpty {
            owner.updateTouchDrag()
            if !display.incoming { owner.show(display, incoming: true) }
            _ = display.canvas.dropGroup(at: sender)
        }
        return op
    }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard sender.draggingSource == nil, let display, let owner = display.owner, owner.canReceiveFiles,
              display.completedDrag != sender.draggingSequenceNumber, !allowed(sender).isEmpty else { return false }
        owner.receiving(sender.draggingSequenceNumber, preparing: true)
        return true
    }
    override func draggingExited(_ sender: NSDraggingInfo?) {
        guard let display else { return }
        if self === display.badgeView && display.target.isVisible { return }
        display.owner?.leaveDrop(display)
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard sender.draggingSource == nil, let display, let owner = display.owner, owner.canReceiveFiles,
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
    // Reserve the path to the badge once. Animate inside that space so
    // the window server never has to move the panel on every display tick.
    func positionIslandPanel(remaining: CGFloat) -> CGFloat {
        guard let display else { return 0 }
        let anchor = display.anchor
        let panel = display.panel
        let lift = max(0, anchor.badge.maxY - anchor.panelTop)
        let inset = remaining > 0 && lift > 0 ? lift : 0
        let top = anchor.panelTop + inset
        if abs(panel.frame.maxY - top) > 0.01 {
            var frame = panel.frame
            frame.size.height = top - frame.minY
            panel.setFrame(frame, display: false)
        }
        layer?.sublayerTransform = CATransform3DMakeTranslation(0, inset * (1 - remaining), 0)
        return inset
    }

    func blendCompactBadge(_ coverage: CGFloat, solid: Bool) {
        guard let display, display.badgeUnderlay else { return }
        // Restore the black background while the matching solid tray is
        // still behind it, several frames before the panel is ordered out.
        if !display.anchor.isDynamicIsland { display.badgeView.setCaptionOnly(!solid) }
        // Fade the caption in the same transaction as the tray. Changing
        // NSWindow opacity here can block on the window server every frame.
        display.badgeView.alphaValue = 1 - coverage
    }
    func didCoverCompactBadge() { display?.setBadgeUnderlay(false) }
}

private struct CompactAIQuotaStripView: View {
    let snapshots: [AIQuotaSnapshot]
    let lowThreshold: Int
    let iconSize: CGFloat
    let barWidth: CGFloat
    let spacing: CGFloat

    var body: some View {
        HStack(spacing: spacing) {
            ForEach(snapshots) { snap in
                let fraction = snap.displayFraction ?? 0
                let clamped = min(1.0, max(0.0, fraction))
                let level = AIQuotaLevel.classify(fraction: clamped, lowThresholdPercent: lowThreshold)
                let isLow = level == .low
                HStack(spacing: 3.5) {
                    AIProviderBadgeView(provider: snap.provider, size: iconSize, cornerRadius: 3.5)
                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(snap.displayPercent.map { "\($0)%" } ?? "--")
                            .font(.system(size: 9, weight: .bold))
                            .monospacedDigit()
                            .lineLimit(1)
                            .foregroundStyle(isLow ? Color(red: 1.0, green: 0.36, blue: 0.32) : .white)
                            .shadow(color: .black.opacity(0.55), radius: 0.8, y: 0.4)
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color.white.opacity(0.22))
                                .frame(width: barWidth, height: 2.5)
                            Capsule()
                                .fill(isLow ? Color(red: 1.0, green: 0.38, blue: 0.34) : snap.provider.barTint(darkSurface: true))
                                .frame(width: max(2.5, barWidth * clamped), height: 2.5)
                        }
                    }
                }
                .fixedSize()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }
}

@MainActor
final class ShelfCapsule: NSView {
    private let label = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    private let ringView = NSView()
    private let activityRingView = NSView()
    private let progressTrackLayer = CAShapeLayer()
    private let progressArcLayer = CAShapeLayer()
    private let activityIcon = NSImageView()
    private var notchExpansion: CGFloat = 0
    private var rightQuotaHost: NSHostingView<NotchQuotaStrip>?
    private var externalQuotaHost: NSHostingView<CompactAIQuotaStripView>?
    private var lastExternalQuota: [AIQuotaSnapshot] = []
    private var lastLowThreshold: Int = 15
    private let hint: Bool
    private let attached: Bool
    private let satellite: Bool
    private let surface = NSView()
    private var glassView: NSGlassEffectView?
    private var badgeGlass: NSGlassEffectView?
    private let capsuleShade = CAGradientLayer()
    private var glassSub: AnyCancellable?
    private var spinning = false
    private var lastLayoutWidth: CGFloat = 0
    private var lastSymbolName: String = ""

    init(frame: NSRect, hint: Bool, attached: Bool = false, captionOnly: Bool = false, satellite: Bool = false) {
        self.hint = hint
        self.attached = attached
        self.satellite = satellite
        super.init(frame: frame)
        appearance = NSAppearance(named: .darkAqua)
        surface.frame = bounds
        surface.autoresizingMask = [.width, .height]
        surface.wantsLayer = true
        surface.layer?.cornerCurve = .continuous
        glassSub = GlassAppearance.shared.$level
            .combineLatest(GlassAppearance.shared.$trayMaterials)
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.updateBadgeGlass()
                if self.attached || self.satellite {
                    self.applyNotchMotion()
                    self.updateSpin()
                } else {
                    self.applyGlassStyle()
                    self.updateCaptionShadow()
                }
            }
        if attached || satellite {
            // The moving canvas supplies its own black gradient behind the icons.
            if !captionOnly { surface.layer?.backgroundColor = NSColor.black.cgColor }
            if satellite {
                surface.layer?.cornerRadius = bounds.height / 2
                surface.layer?.borderWidth = 0
                surface.layer?.borderColor = nil
            } else {
                surface.layer?.cornerRadius = 13
                surface.layer?.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
            }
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

            if satellite {
                icon.image = NSImage(systemSymbolName: "doc.on.clipboard.fill", accessibilityDescription: "剪贴板")?
                    .withSymbolConfiguration(.init(pointSize: 15, weight: .semibold))
                icon.contentTintColor = .white
                icon.imageScaling = .scaleProportionallyDown
                icon.isHidden = true
                surface.addSubview(icon)
            }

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
            updateBadgeGlass()
            update(1)
            return
        } else if hint {
            let glass = NSGlassEffectView(frame: bounds)
            glass.autoresizingMask = [.width, .height]
            glass.cornerRadius = bounds.height / 2
            if #available(macOS 27.0, *), glass.responds(to: Selector(("setEffectIsInteractive:"))) {
                glass.setValue(true, forKey: "effectIsInteractive")
            }
            glass.contentView = surface
            surface.layer?.cornerRadius = glass.cornerRadius
            surface.layer?.borderWidth = 1
            ShelfBackdrop.configureCapsule(capsuleShade, height: bounds.height)
            capsuleShade.cornerCurve = .continuous
            surface.layer?.addSublayer(capsuleShade)
            glassView = glass
            addSubview(glass)
            applyGlassStyle()
        } else {
            surface.layer?.backgroundColor = ShelfBackdrop.capsuleColor
            surface.layer?.cornerRadius = bounds.height / 2
            surface.isHidden = captionOnly
            addSubview(surface)
            updateBadgeGlass()
        }
        icon.image = NSImage(systemSymbolName: hint ? "tray.and.arrow.down.fill" : "tray.fill",
                             accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: hint ? 14 : 12, weight: .medium))
        icon.contentTintColor = .white
        updateCaptionShadow()
        addSubview(icon)
        label.font = hint ? .systemFont(ofSize: 13, weight: .medium) : .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        label.textColor = .white
        label.alignment = .center
        addSubview(label)
        update(1)
    }

    private func updateCaptionShadow() {
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.8)
        shadow.shadowBlurRadius = 2
        shadow.shadowOffset = .zero
        icon.shadow = shadow
        label.shadow = shadow
    }

    // Called on the moving caption only. The stationary badge, its hit
    // region and the external display are independent of this transition.
    func setNotchExpansion(_ travel: CGFloat) {
        let value = min(NotchIndicatorMotion.end, max(0, travel))
        guard value != notchExpansion else { return }
        notchExpansion = value
        applyNotchMotion()
    }

    private func applyNotchMotion() {
        if let host = rightQuotaHost, !host.isHidden, host.rootView.expansion != notchExpansion {
            host.rootView.expansion = notchExpansion
        }
        for (index, view) in [activityRingView, ringView].enumerated() where !view.isHidden {
            let motion = NotchIndicatorMotion(expansion: notchExpansion, order: index)
            view.alphaValue = motion.opacity
            // Transform the caption, leaving the progress arc's own
            // rotation and strokeEnd intact while a job is running.
            if let layer = view.layer {
                let x = (0.5 - layer.anchorPoint.x) * layer.bounds.width * (1 - motion.scale)
                let y = (0.5 - layer.anchorPoint.y) * layer.bounds.height * (1 - motion.scale)
                layer.setAffineTransform(CGAffineTransform(a: motion.scale, b: 0, c: 0, d: motion.scale,
                                                           tx: x, ty: y - motion.y))
            }
            if motion.opacity > 0 && motion.blur > 0 {
                let filter = CIFilter.gaussianBlur()
                filter.radius = Float(motion.blur)
                view.contentFilters = [filter]
            } else {
                view.contentFilters = []
            }
        }
    }

    func update(
        _ count: Int,
        folder: Bool = false,
        groups: Int = 0,
        activity: ShelfActivity = .none,
        idleModule: Pane = .shelf,
        notchQuota: [AIQuotaSnapshot] = [],
        notchMode: NotchQuotaMode = .combined,
        externalQuota: [AIQuotaSnapshot] = [],
        lowThreshold: Int = 15
    ) {
        if satellite {
            surface.layer?.cornerRadius = bounds.height / 2
            let size = min(22, bounds.height - 4)

            if !notchQuota.isEmpty {
                icon.isHidden = true
                activityRingView.isHidden = true
                stopSpin()
                let ringSide: CGFloat = bounds.height >= 34 ? min(28, max(0, bounds.height - 10)) : NotchQuotaStrip.diameter
                let stripWidth = CGFloat(notchQuota.count) * ringSide + CGFloat(max(0, notchQuota.count - 1)) * NotchQuotaStrip.spacing
                let strip = NotchQuotaStrip(
                    snapshots: notchQuota,
                    mode: notchMode,
                    lowThreshold: lowThreshold,
                    height: bounds.height,
                    expansion: 0
                )
                if let host = rightQuotaHost {
                    if host.rootView != strip { host.rootView = strip }
                } else {
                    let host = NSHostingView(rootView: strip)
                    surface.addSubview(host)
                    rightQuotaHost = host
                }
                let totalContentW = stripWidth + (count > 0 ? (NotchQuotaStrip.spacing + size) : 0)
                let startX = ((bounds.width - totalContentW) / 2).rounded()
                rightQuotaHost?.frame = NSRect(x: startX, y: 0, width: stripWidth, height: bounds.height)
                rightQuotaHost?.isHidden = false

                ringView.isHidden = count == 0
                if count > 0 {
                    ringView.frame = NSRect(
                        x: startX + stripWidth + NotchQuotaStrip.spacing,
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
                        label.frame = NSRect(x: -2, y: (ringView.bounds.height - height) / 2, width: ringView.bounds.width + 4, height: height)
                    }
                }
                return
            }

            rightQuotaHost?.isHidden = true
            if count > 0 {
                icon.isHidden = true
                activityRingView.isHidden = true
                stopSpin()
                ringView.isHidden = false
                ringView.frame = NSRect(x: (bounds.width - size) / 2, y: (bounds.height - size) / 2, width: size, height: size)
                let quantity = count < 100 ? String(count) : "99+"
                if label.stringValue != quantity {
                    label.stringValue = quantity
                    let fontSize: CGFloat = count < 10 ? 13 : (count < 100 ? 11 : 9)
                    label.font = .monospacedDigitSystemFont(ofSize: fontSize, weight: .semibold)
                    let height = label.intrinsicContentSize.height
                    label.frame = NSRect(x: -2, y: (ringView.bounds.height - height) / 2, width: ringView.bounds.width + 4, height: height)
                }
            } else if activity != .none {
                icon.isHidden = true
                ringView.isHidden = true
                activityRingView.isHidden = false
                activityRingView.frame = NSRect(x: (bounds.width - size) / 2, y: (bounds.height - size) / 2, width: size, height: size)
                applySatelliteActivity(activity)
            } else {
                ringView.isHidden = true
                activityRingView.isHidden = true
                stopSpin()
                icon.isHidden = false
                let iconSide: CGFloat = 16
                icon.frame = NSRect(x: (bounds.width - iconSide) / 2, y: (bounds.height - iconSide) / 2, width: iconSide, height: iconSide)
            }
            return
        }

        if attached {
            let size = min(22, bounds.height - 4)
            ringView.isHidden = count == 0
            if count > 0 {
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

            activityRingView.isHidden = activity == .none
            if activity != .none {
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

            if notchExpansion > 0 { applyNotchMotion() }
            guard !notchQuota.isEmpty else {
                rightQuotaHost?.isHidden = true
                return
            }
            let strip = NotchQuotaStrip(snapshots: notchQuota, mode: notchMode,
                                        lowThreshold: lowThreshold, height: bounds.height, expansion: notchExpansion)
            if let host = rightQuotaHost {
                if host.rootView != strip { host.rootView = strip }
            } else {
                let host = NSHostingView(rootView: strip)
                surface.addSubview(host)
                rightQuotaHost = host
            }
            let rightWing = ShelfLayout.rightWingWidth(quotaCount: notchQuota.count, hasFiles: count > 0)
            rightQuotaHost?.frame = NSRect(x: bounds.width - rightWing + 5, y: 0,
                                         width: NotchQuotaStrip.width(for: notchQuota.count), height: bounds.height)
            rightQuotaHost?.isHidden = false
            return
        }

        let shownExternalQuota = (!hint && count == 0 && activity == .none && idleModule == .aiQuota) ? Array(externalQuota.prefix(3)) : []
        if !shownExternalQuota.isEmpty {
            icon.isHidden = true
            label.isHidden = true
            let host: NSHostingView<CompactAIQuotaStripView>
            if let existing = externalQuotaHost {
                host = existing
            } else {
                host = NSHostingView(rootView: CompactAIQuotaStripView(snapshots: shownExternalQuota, lowThreshold: lowThreshold, iconSize: 13, barWidth: 20, spacing: 8))
                addSubview(host)
                externalQuotaHost = host
            }
            if lastExternalQuota != shownExternalQuota || lastLowThreshold != lowThreshold {
                host.rootView = CompactAIQuotaStripView(snapshots: shownExternalQuota, lowThreshold: lowThreshold, iconSize: 13, barWidth: 20, spacing: 8)
                lastExternalQuota = shownExternalQuota
                lastLowThreshold = lowThreshold
            }
            host.frame = bounds.insetBy(dx: 8, dy: 0)
            host.isHidden = false
            return
        }

        externalQuotaHost?.isHidden = true
        icon.isHidden = false
        label.isHidden = false

        let quantity = count < 100 ? String(count) : "99+"
        let symbolName: String
        let newText: String
        if hint {
            symbolName = "tray.and.arrow.down.fill"
            newText = FileProcessAction.collectPins.title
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
                    symbolName = groups == count ? "square.stack.3d.up.fill" : "tray.fill"
                    newText = folder ? "1 个文件夹" : quantity + (groups == 0 ? " 个文件" : (groups == count ? " 个素材组" : " 项"))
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
            icon.frame = NSRect(x: x.rounded(), y: (bounds.height - 16) / 2, width: w, height: 16)
            label.setFrameOrigin(NSPoint(x: (x + w + gap).rounded(), y: (midY - label.frame.height / 2).rounded()))
        }
    }

    private func applySatelliteActivity(_ activity: ShelfActivity) {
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
    }

    private func startSpin() {
        spinning = true
        updateSpin()
    }

    private func updateSpin() {
        guard spinning else {
            progressArcLayer.removeAnimation(forKey: "spin")
            return
        }
        guard progressArcLayer.animation(forKey: "spin") == nil else { return }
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

    func setCaptionOnly(_ enabled: Bool) {
        guard !attached, !hint, surface.isHidden != enabled else { return }
        surface.isHidden = enabled
        badgeGlass?.isHidden = enabled
    }

    private func updateBadgeGlass() {
        guard !hint, !attached || satellite else { return }
        let appearance = GlassAppearance.shared
        if appearance.enabled(.badge) {
            if badgeGlass == nil {
                let glass = NSGlassEffectView(frame: bounds)
                glass.cornerRadius = bounds.height / 2
                addSubview(glass, positioned: .below, relativeTo: surface)
                badgeGlass = glass
            }
            badgeGlass?.style = appearance.nsGlassStyle
            badgeGlass?.tintColor = appearance.symbolBackdrop
            badgeGlass?.isHidden = surface.isHidden
            surface.layer?.backgroundColor = nil
        } else {
            badgeGlass?.removeFromSuperview()
            badgeGlass = nil
            surface.layer?.backgroundColor = ShelfBackdrop.capsuleColor
        }
    }

    private func applyGlassStyle() {
        guard let glassView else { return }
        let appearance = GlassAppearance.shared
        if !appearance.enabled(.drag) {
            if glassView.contentView === surface {
                glassView.contentView = nil
                addSubview(surface)
            }
            glassView.isHidden = true
            capsuleShade.isHidden = true
            surface.layer?.backgroundColor = NSColor.black.cgColor
            surface.layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor
            return
        }
        capsuleShade.isHidden = false
        surface.layer?.borderColor = NSColor.white.withAlphaComponent(0.14).cgColor
        if glassView.contentView !== surface { glassView.contentView = surface }
        glassView.isHidden = false
        glassView.style = appearance.nsGlassStyle
        surface.layer?.backgroundColor = nil
    }

    override func layout() {
        super.layout()
        badgeGlass?.frame = bounds
        badgeGlass?.cornerRadius = bounds.height / 2
        if let glassView {
            glassView.frame = bounds
            glassView.cornerRadius = bounds.height / 2
            surface.frame = glassView.bounds
            surface.layer?.cornerRadius = glassView.cornerRadius
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            capsuleShade.frame = surface.bounds
            capsuleShade.cornerRadius = glassView.cornerRadius
            CATransaction.commit()
        } else {
            surface.frame = bounds
            if !attached || satellite { surface.layer?.cornerRadius = bounds.height / 2 }
            if satellite {
                let iconSide: CGFloat = min(20, max(16, (bounds.height * 0.52).rounded()))
                if !icon.isHidden {
                    icon.frame = NSRect(x: (bounds.width - iconSide) / 2, y: (bounds.height - iconSide) / 2, width: iconSide, height: iconSide)
                }
                if let host = rightQuotaHost, !host.isHidden {
                    let ringSide: CGFloat = bounds.height >= 34 ? min(28, max(0, bounds.height - 10)) : NotchQuotaStrip.diameter
                    let count = host.rootView.snapshots.count
                    let stripW = CGFloat(count) * ringSide + CGFloat(max(0, count - 1)) * NotchQuotaStrip.spacing
                    let size = min(22, bounds.height - 4)
                    let totalW = stripW + (!ringView.isHidden ? (NotchQuotaStrip.spacing + size) : 0)
                    let startX = ((bounds.width - totalW) / 2).rounded()
                    host.frame = NSRect(x: startX, y: 0, width: stripW, height: bounds.height)
                    if !ringView.isHidden {
                        ringView.frame = NSRect(x: startX + stripW + NotchQuotaStrip.spacing, y: (bounds.height - size) / 2, width: size, height: size)
                    }
                } else if !ringView.isHidden {
                    let size = min(22, bounds.height - 4)
                    ringView.frame = NSRect(x: (bounds.width - size) / 2, y: (bounds.height - size) / 2, width: size, height: size)
                } else if !activityRingView.isHidden {
                    let size = min(22, bounds.height - 4)
                    activityRingView.frame = NSRect(x: (bounds.width - size) / 2, y: (bounds.height - size) / 2, width: size, height: size)
                }
            }
        }
    }

    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
private final class ShelfBadge: ShelfDropView {
    var activate: ((Bool) -> Void)?
    private let capsule: ShelfCapsule
    private var satelliteWidth: CGFloat?
    private var satelliteOffset: CGFloat = 0

    private var capsuleFrame: NSRect {
        var rect = bounds.insetBy(dx: cornerInset, dy: 0)
        if let satelliteWidth { rect.size.width = satelliteWidth }
        return rect
    }

    func positionSatellite(width: CGFloat, offset: CGFloat) {
        if satelliteWidth != width {
            satelliteWidth = width
            capsule.frame = capsuleFrame
        }
        guard satelliteOffset != offset else { return }
        satelliteOffset = offset
        layer?.sublayerTransform = CATransform3DMakeTranslation(offset, 0, 0)
    }
    private var corners: ShelfNotchCorners?
    private(set) var cornerInset: CGFloat = 0
    override var isFlipped: Bool { true }

    func setCaptionOnly(_ enabled: Bool) { capsule.setCaptionOnly(enabled) }

    func layoutCapsule(inset: CGFloat) {
        cornerInset = inset
        capsule.frame = bounds.insetBy(dx: inset, dy: 0)
        corners?.place(around: capsule.frame, reach: inset)
    }

    override func layout() {
        super.layout()
        capsule.frame = capsuleFrame
        corners?.place(around: capsule.frame, reach: cornerInset)
    }

    init(anchor: ShelfAnchor) {
        let frame = NSRect(origin: .zero, size: anchor.badge.size)
        capsule = ShelfCapsule(frame: frame, hint: false, attached: anchor.hasNotch, satellite: anchor.isDynamicIsland)
        capsule.autoresizingMask = anchor.isDynamicIsland ? [.height] : [.width, .height]
        super.init(frame: frame)
        if anchor.isDynamicIsland {
            wantsLayer = true
            capsule.wantsLayer = true
        }
        if anchor.hasNotch {
            let corners = ShelfNotchCorners(frame: .zero)
            self.corners = corners
            addSubview(corners)
        }
        addSubview(capsule)
        ShelfTouch.install(ShelfTap(target: self, action: #selector(tapped)), on: self)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }
    required init?(coder: NSCoder) { nil }
    func update(
        _ count: Int,
        folder: Bool,
        groups: Int = 0,
        activity: ShelfActivity = .none,
        idleModule: Pane = .shelf,
        emptyDestination: Pane = .shelf,
        notchQuota: [AIQuotaSnapshot] = [],
        notchMode: NotchQuotaMode = .combined,
        externalQuota: [AIQuotaSnapshot] = [],
        lowThreshold: Int = 15
    ) {
        capsule.frame = capsuleFrame
        capsule.update(
            count,
            folder: folder,
            groups: groups,
            activity: activity,
            idleModule: idleModule,
            notchQuota: notchQuota,
            notchMode: notchMode,
            externalQuota: externalQuota,
            lowThreshold: lowThreshold
        )
        setAccessibilityValue(notchQuota.isEmpty ? nil : notchQuota.map { "\($0.provider.displayName) \($0.summaryLine)" }.joined(separator: "，"))
        if activity != .none && count > 0 {
            setAccessibilityLabel("展开暂存盘，后台任务进行中")
        } else if count == 0 {
            setAccessibilityLabel("展开" + emptyDestination.title)
        } else {
            setAccessibilityLabel("展开暂存盘，共 \(count) 项")
        }
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        capsule.frame.offsetBy(dx: satelliteOffset, dy: 0).contains(point) ? self : nil
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    @objc private func tapped() { activate?(true) }
    override func mouseDown(with event: NSEvent) {
        // Some touch taps arrive as primary clicks, with the cursor still
        // parked elsewhere on the screen.
        let remote = window.map { !$0.frame.insetBy(dx: -2, dy: -2).contains(NSEvent.mouseLocation) } ?? false
        activate?(event.subtype == .touch || remote)
    }
    override func accessibilityPerformPress() -> Bool { activate?(true); return true }
}
