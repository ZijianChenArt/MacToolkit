import AppKit
import QuartzCore
import SwiftUI

@MainActor
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
private protocol PointerHoverTarget: AnyObject {
    var hoverTrackingView: NSView { get }
    var isTrackedHovering: Bool { get }
    func setTrackedHovering(_ hovering: Bool)
}

@MainActor
final class AlwaysHoverTracker {
    static let shared = AlwaysHoverTracker()

    private struct WeakTarget {
        weak var value: (any PointerHoverTarget)?
    }

    private var targets: [WeakTarget] = []
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var isSyncing = false
    private var syncScheduled = false
    private let scrolling = NSHashTable<NSScrollView>.weakObjects()

    // A stationary pointer must not build controls and tooltips on every
    // passing row. Keep tracking other views and re-hit-test after momentum.
    func setScrolling(_ moving: Bool, in scroll: NSScrollView) {
        guard moving != scrolling.contains(scroll) else { return }
        if moving { scrolling.add(scroll) } else { scrolling.remove(scroll) }
        scheduleSync()
    }

    fileprivate func register(_ target: any PointerHoverTarget) {
        prune()
        if !targets.contains(where: { $0.value === target }) {
            targets.append(WeakTarget(value: target))
        }
        refreshMonitorState()
    }

    fileprivate func unregister(_ target: any PointerHoverTarget) {
        targets.removeAll { $0.value == nil || $0.value === target }
        refreshMonitorState()
    }

    func refreshMonitorState() {
        prune()
        let hasVisible = targets.contains { box in
            guard let w = box.value?.hoverTrackingView.window else { return false }
            return w.isVisible && w.alphaValue > 0.01
        }
        if hasVisible {
            ensureMonitors()
        } else {
            stopMonitors()
        }
    }

    func scheduleSync() {
        guard !syncScheduled else { return }
        syncScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.syncScheduled = false
            self.syncNow()
        }
    }

    func syncNow(at screenPoint: NSPoint = NSEvent.mouseLocation) {
        if isSyncing {
            scheduleSync()
            return
        }
        prune()
        guard !targets.isEmpty else {
            stopMonitors()
            return
        }
        isSyncing = true
        defer { isSyncing = false }

        var toExit: [any PointerHoverTarget] = []
        var toEnter: [any PointerHoverTarget] = []

        var hasVisible = false
        var topWindowNumber: Int?
        // Suppress hover only over moving rows. The footer and quota
        // controls remain interactive above the extended fade.
        let movingWindow = scrolling.count == 0 ? nil : scrolling.allObjects.first { scroll in
            guard let list = scroll as? FlatHistoryScroll, let window = scroll.window,
                  window.isVisible, !scroll.isHiddenOrHasHiddenAncestor else { return false }
            let point = list.contentView.convert(window.convertPoint(fromScreen: screenPoint), from: nil)
            return list.listBounds.contains(point) && list.contentView.visibleRect.contains(point)
        }?.window
        for box in targets {
            guard let target = box.value else { continue }
            let view = target.hoverTrackingView
            if let movingWindow, view.window === movingWindow {
                hasVisible = true
                if target.isTrackedHovering { toExit.append(target) }
                continue
            }
            guard let window = view.window, window.isVisible, window.alphaValue > 0.01 else {
                if target.isTrackedHovering { toExit.append(target) }
                continue
            }
            hasVisible = true
            // Avoid a WindowServer round trip for every pointer move outside our panels.
            guard window.frame.contains(screenPoint) else {
                if target.isTrackedHovering { toExit.append(target) }
                continue
            }
            if scrolling.count > 0, let scroll = view.enclosingScrollView, scrolling.contains(scroll) {
                if target.isTrackedHovering { toExit.append(target) }
                continue
            }
            let inside = Self.isPointer(screenPoint, inside: view, topWindowNumber: &topWindowNumber)
            if !inside && target.isTrackedHovering {
                toExit.append(target)
            } else if inside && !target.isTrackedHovering {
                toEnter.append(target)
            }
        }
        if !hasVisible {
            stopMonitors()
        }

        // Process exits before enters so adjacent button highlights & tooltips never race.
        for target in toExit {
            target.setTrackedHovering(false)
        }
        for target in toEnter {
            target.setTrackedHovering(true)
        }
    }

    static func isPointer(_ screenPoint: NSPoint, inside view: NSView, topWindowNumber: Int? = nil) -> Bool {
        var cachedNumber = topWindowNumber
        return isPointer(screenPoint, inside: view, topWindowNumber: &cachedNumber)
    }

    private static func isPointer(_ screenPoint: NSPoint, inside view: NSView, topWindowNumber: inout Int?) -> Bool {
        guard let window = view.window,
              window.isVisible,
              window.alphaValue > 0.01,
              !window.ignoresMouseEvents,
              window.frame.contains(screenPoint),
              !view.isHiddenOrHasHiddenAncestor else {
            return false
        }
        let local = view.convert(window.convertPoint(fromScreen: screenPoint), from: nil)
        guard view.bounds.contains(local), view.visibleRect.contains(local) else { return false }
        var ancestor: NSView? = view
        while let current = ancestor {
            if current.alphaValue <= 0.01 { return false }
            ancestor = current.superview
        }
        // Only a geometrically viable hit needs a WindowServer round trip.
        if topWindowNumber == nil {
            topWindowNumber = NSWindow.windowNumber(at: screenPoint, belowWindowWithWindowNumber: 0)
        }
        return topWindowNumber == window.windowNumber
    }

    private func prune() {
        targets.removeAll { $0.value == nil }
    }

    private func ensureMonitors() {
        guard globalMonitor == nil && localMonitor == nil else { return }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.scheduleSync()
            }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            MainActor.assumeIsolated {
                self?.scheduleSync()
            }
            return event
        }
    }

    private func stopMonitors() {
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
    }
}

@MainActor
final class ActiveAlwaysHoverNSView: NSView, PointerHoverTarget {
    var onHoverChange: ((NSView, Bool) -> Void)?
    private var trackingAreaRef: NSTrackingArea?
    private var isHovering = false

    fileprivate var hoverTrackingView: NSView { self }
    fileprivate var isTrackedHovering: Bool { isHovering }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        // AppKit keeps an inVisibleRect tracking area in sync as the clip
        // view moves. Replacing it here creates extra exit/enter pairs.
        defer { AlwaysHoverTracker.shared.scheduleSync() }
        guard trackingAreaRef == nil else { return }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited, .enabledDuringMouseDrag],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        AlwaysHoverTracker.shared.refreshMonitorState()
        AlwaysHoverTracker.shared.syncNow()
    }

    override func mouseExited(with event: NSEvent) {
        AlwaysHoverTracker.shared.syncNow()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            AlwaysHoverTracker.shared.unregister(self)
            if isHovering {
                isHovering = false
                DispatchQueue.main.async { [weak self] in
                    guard let self, !self.isHovering else { return }
                    self.onHoverChange?(self, false)
                }
            }
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            AlwaysHoverTracker.shared.register(self)
            AlwaysHoverTracker.shared.scheduleSync()
        }
    }

    fileprivate func setTrackedHovering(_ next: Bool) {
        guard isHovering != next else { return }
        isHovering = next
        onHoverChange?(self, next)
    }
}

private struct ActiveAlwaysHoverRepresentable: NSViewRepresentable {
    let onView: ((NSView) -> Void)?
    let onHover: (NSView, Bool) -> Void

    func makeNSView(context: Context) -> ActiveAlwaysHoverNSView {
        let view = ActiveAlwaysHoverNSView()
        view.onHoverChange = onHover
        if let onView {
            DispatchQueue.main.async { [weak view] in
                if let view { onView(view) }
            }
        }
        return view
    }

    func updateNSView(_ nsView: ActiveAlwaysHoverNSView, context: Context) {
        nsView.onHoverChange = onHover
    }
}

private struct AlwaysHoverModifier: ViewModifier {
    let onHover: (Bool) -> Void

    func body(content: Content) -> some View {
        content
            .background {
                ActiveAlwaysHoverRepresentable(onView: nil, onHover: { _, hovering in
                    onHover(hovering)
                })
            }
    }
}

private struct NotchTooltipModifier: ViewModifier {
    let text: String
    let preferAbove: Bool
    let onHover: ((Bool) -> Void)?
    @State private var anchorView: NSView?

    func body(content: Content) -> some View {
        content
            .background {
                ActiveAlwaysHoverRepresentable(
                    onView: { view in
                        if anchorView !== view {
                            anchorView = view
                        }
                    },
                    onHover: { view, hovering in
                        onHover?(hovering)
                        if hovering {
                            ShelfTooltipPanel.shared.scheduleShow(text, anchorView: view, preferAbove: preferAbove, delay: 0.16)
                        } else {
                            ShelfTooltipPanel.shared.hide(for: view)
                        }
                    }
                )
            }
            .onDisappear {
                if let anchorView {
                    ShelfTooltipPanel.shared.hide(for: anchorView)
                }
            }
    }
}

extension View {
    func alwaysHover(_ onChange: @escaping (Bool) -> Void) -> some View {
        modifier(AlwaysHoverModifier(onHover: onChange))
    }

    // Tooltip and highlight share the same bounds and tracking area.
    func notchTooltip(_ text: String, preferAbove: Bool = false, onHover: ((Bool) -> Void)? = nil) -> some View {
        modifier(NotchTooltipModifier(text: text, preferAbove: preferAbove, onHover: onHover))
    }
}

@MainActor
final class ShelfTooltipPanel {
    static let shared = ShelfTooltipPanel()

    private let panel: NSPanel
    private let container: NSView
    private var glassView: NSGlassEffectView?
    private let innerContainer = NSView()
    private let label: NSTextField
    private var showWork: DispatchWorkItem?
    private weak var currentAnchor: NSView?
    private var lastVisibleUptime: TimeInterval = 0
    private var accessibilityObserver: NSObjectProtocol?
    private var showingFlat = false

    private init() {
        label = NSTextField(labelWithString: "")
        label.font = .systemFont(ofSize: 11.5, weight: .medium)
        label.textColor = .white
        label.alignment = .center
        let textShadow = NSShadow()
        textShadow.shadowColor = NSColor.black.withAlphaComponent(0.42)
        textShadow.shadowBlurRadius = 1.5
        textShadow.shadowOffset = NSSize(width: 0, height: -0.5)
        label.shadow = textShadow

        container = NSView()
        container.appearance = NSAppearance(named: .darkAqua)
        container.wantsLayer = true
        container.layer?.cornerRadius = 9
        container.layer?.cornerCurve = .continuous
        container.layer?.masksToBounds = true

        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 120, height: 26),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 4)
        panel.collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.contentView = container

        applyBackdropStyle()
        accessibilityObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyBackdropStyle() }
        }
    }

    private func applyBackdropStyle() {
        let opaque = !GlassAppearance.shared.enabled(.tooltip)
        showingFlat = opaque
        label.shadow?.shadowBlurRadius = 1.5
        if opaque {
            glassView?.removeFromSuperview()
            glassView = nil
            label.removeFromSuperview()
            container.addSubview(label)
            container.layer?.backgroundColor = NSColor(calibratedWhite: 0.14, alpha: 1).cgColor
            container.layer?.borderWidth = 1
            container.layer?.borderColor = NSColor.white.withAlphaComponent(0.24).cgColor
        } else {
            container.layer?.backgroundColor = nil
            container.layer?.borderWidth = 0
            container.layer?.borderColor = nil
            if glassView == nil {
                let glass = NSGlassEffectView()
                glass.cornerRadius = 9
                label.removeFromSuperview()
                innerContainer.addSubview(label)
                glass.contentView = innerContainer
                container.addSubview(glass)
                glassView = glass
            }
            glassView?.style = GlassAppearance.shared.nsGlassStyle
            glassView?.tintColor = GlassAppearance.shared.symbolBackdrop
            glassView?.frame = container.bounds
            glassView?.contentView?.frame = container.bounds
        }
    }

    func scheduleShow(_ text: String, anchorView: NSView, preferAbove: Bool = false, delay: TimeInterval = 0.16) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            hide()
            return
        }
        showWork?.cancel()
        let recentlyVisible = panel.isVisible || (ProcessInfo.processInfo.systemUptime - lastVisibleUptime) < 0.30
        if panel.isVisible, currentAnchor !== anchorView {
            lastVisibleUptime = ProcessInfo.processInfo.systemUptime
            panel.orderOut(nil)
        }
        currentAnchor = anchorView
        let effectiveDelay = recentlyVisible ? min(delay, 0.08) : delay
        let work = DispatchWorkItem { [weak self, weak anchorView] in
            guard let self, let anchorView, let win = anchorView.window, win.isVisible,
                  self.currentAnchor === anchorView,
                  AlwaysHoverTracker.isPointer(NSEvent.mouseLocation, inside: anchorView) else {
                self?.hide(for: anchorView)
                return
            }
            self.present(trimmed, relativeTo: anchorView, preferAbove: preferAbove)
        }
        showWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + effectiveDelay, execute: work)
    }

    func hide(for anchorView: NSView? = nil) {
        if let anchorView, currentAnchor !== anchorView {
            return
        }
        showWork?.cancel()
        showWork = nil
        currentAnchor = nil
        if panel.isVisible {
            lastVisibleUptime = ProcessInfo.processInfo.systemUptime
            panel.orderOut(nil)
        }
    }

    private func present(_ text: String, relativeTo view: NSView, preferAbove: Bool) {
        let appearance = GlassAppearance.shared
        if showingFlat == appearance.enabled(.tooltip) || (!showingFlat && glassView?.style != appearance.nsGlassStyle) {
            applyBackdropStyle()
        }
        guard let window = view.window,
              AlwaysHoverTracker.isPointer(NSEvent.mouseLocation, inside: view) else {
            hide(for: view)
            return
        }
        label.stringValue = text
        label.sizeToFit()
        let padX: CGFloat = 10
        let padY: CGFloat = 5
        let width = ceil(label.frame.width) + padX * 2
        let height = ceil(label.frame.height) + padY * 2
        label.frame = NSRect(x: padX, y: padY, width: ceil(label.frame.width), height: ceil(label.frame.height))
        container.frame = NSRect(x: 0, y: 0, width: width, height: height)
        if let glassView {
            glassView.frame = container.bounds
            glassView.contentView?.frame = container.bounds
        }

        let rectInWindow = view.convert(view.bounds, to: nil)
        let screenRect = window.convertToScreen(rectInWindow)
        let screen = NSScreen.screens.first { $0.frame.intersects(screenRect) } ?? NSScreen.main
        let vis = screen?.visibleFrame ?? NSScreen.screens.first?.frame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)

        var x = screenRect.midX - width / 2
        x = min(max(vis.minX + 8, x), vis.maxX - width - 8)

        let gap: CGFloat = 7
        var y = preferAbove ? (screenRect.maxY + gap) : (screenRect.minY - height - gap)
        if !preferAbove && y < vis.minY + 8 {
            y = screenRect.maxY + gap
        } else if preferAbove && y + height > vis.maxY - 4 {
            y = screenRect.minY - height - gap
        }

        panel.setFrame(NSRect(x: x.rounded(), y: y.rounded(), width: width, height: height), display: true)
        let reduceMotion = GlassAppearance.shared.reduceMotion
        if reduceMotion {
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        } else {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.11
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
            }
        }
    }
}

@MainActor
final class CircularCloseButton: NSView, PointerHoverTarget {
    static let diameter: CGFloat = 20
    enum Size { case tile, clipboard }
    private let size: Size
    fileprivate var hoverTrackingView: NSView { self }
    fileprivate var isTrackedHovering: Bool { hovering }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    var hint: String {
        didSet {
            toolTip = nil
            setAccessibilityLabel(hint.isEmpty ? "关闭" : hint)
        }
    }
    var tooltipAbove: Bool
    var idleAlpha: CGFloat {
        didSet { updateAppearance() }
    }
    var actionHandler: (() -> Void)?

    private var glassView: NSGlassEffectView?
    private let bgLayer = CALayer()
    private let rim = CAGradientLayer()
    private let rimMask = CAShapeLayer()
    private let iconView = NSImageView()
    private var destructive = true
    private var hovering = false
    private var parentHovering = false
    private var parentSelected = false
    private var pressed = false

    var glassActive = false
    private let part: TrayPart
    init(hint: String = "", tooltipAbove: Bool = false, idleAlpha: CGFloat = 0.55,
         size: Size = .tile, part: TrayPart = .removeFile, action: (() -> Void)? = nil) {
        self.hint = hint
        self.part = part
        self.size = size
        self.tooltipAbove = tooltipAbove
        self.idleAlpha = idleAlpha
        self.actionHandler = action

        let diameter = size == .clipboard ? ClipboardActionLayout.diameter : Self.diameter
        super.init(frame: NSRect(x: 0, y: 0, width: diameter, height: diameter))
        ShelfTouch.install(ShelfTap(target: self, action: #selector(tapControl)), on: self)
        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.38
        layer?.shadowRadius = 3.5
        layer?.shadowOffset = CGSize(width: 0, height: -1)

        layer?.addSublayer(bgLayer)
        rim.colors = [0.27, 0.06, 0.52].map { NSColor.white.withAlphaComponent($0).cgColor }
        rimMask.fillColor = nil
        rimMask.strokeColor = NSColor.white.cgColor
        rimMask.lineWidth = 0.65
        rim.mask = rimMask
        bgLayer.addSublayer(rim)

        iconView.imageScaling = .scaleProportionallyDown
        let symbolShadow = NSShadow()
        symbolShadow.shadowColor = NSColor.black.withAlphaComponent(0.38)
        symbolShadow.shadowBlurRadius = 0.75
        symbolShadow.shadowOffset = NSSize(width: 0, height: -0.5)
        iconView.shadow = symbolShadow
        iconView.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: hint.isEmpty ? "关闭" : hint)?
            .withSymbolConfiguration(.init(pointSize: 9.5, weight: .bold))
        addSubview(iconView)

        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
            owner: self,
            userInfo: nil
        ))

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(hint.isEmpty ? "关闭" : hint)
        updateAppearance()
    }

    required init?(coder: NSCoder) { nil }

    func setSymbol(_ symbol: String, destructive: Bool = false) {
        self.destructive = destructive
        iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: hint)?
            .withSymbolConfiguration(size == .clipboard
                ? .init(pointSize: ClipboardActionLayout.symbolSize, weight: .medium)
                : .init(pointSize: 10, weight: .bold))
    }

    func setParentHovering(_ hovering: Bool) {
        parentHovering = hovering
        updateAppearance(animated: true)
    }

    func setParentSelected(_ selected: Bool) {
        parentSelected = selected
        updateAppearance(animated: true)
    }

    override func layout() {
        super.layout()
        let radius = min(bounds.width, bounds.height) / 2
        if let glassView {
            glassView.frame = bounds
            glassView.cornerRadius = radius
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bgLayer.frame = bounds
        bgLayer.cornerRadius = radius
        rim.frame = bounds
        rimMask.frame = bounds
        rimMask.path = CGPath(ellipseIn: bounds.insetBy(dx: 0.325, dy: 0.325), transform: nil)
        layer?.shadowPath = CGPath(ellipseIn: bounds, transform: nil)
        CATransaction.commit()

        let size: CGFloat = self.size == .clipboard ? 18 : 10
        iconView.frame = NSRect(
            x: ((bounds.width - size) / 2).rounded(),
            y: ((bounds.height - size) / 2).rounded(),
            width: size,
            height: size
        )
    }

    func updateGlassOpacity(_ amount: CGFloat) { glassView?.alphaValue = amount }

    func updateAppearance(animated: Bool = false) {
        let glassAppearance = GlassAppearance.shared
        let opaque = !glassActive || !glassAppearance.enabled(part)
        layer?.shadowOpacity = 0.38
        if !opaque, glassView == nil {
            let glass = NSGlassEffectView(frame: bounds)
            glass.cornerRadius = bounds.width / 2
            glass.isHidden = true
            addSubview(glass, positioned: .below, relativeTo: iconView)
            glassView = glass
        }
        if let glassView, !opaque, glassView.style != glassAppearance.nsGlassStyle {
            glassView.style = glassAppearance.nsGlassStyle
        }
        if let glassView, !opaque, glassView.tintColor != glassAppearance.symbolBackdrop {
            glassView.tintColor = glassAppearance.symbolBackdrop
        }
        glassView?.isHidden = opaque
        let bg: NSColor
        if pressed {
            bg = destructive ? .systemRed : .controlAccentColor
        } else if hovering {
            bg = (destructive ? NSColor.systemRed : .controlAccentColor).withAlphaComponent(0.86)
        } else {
            bg = glassAppearance.flatControls ? NSColor(white: 0.15, alpha: 1) :
                (opaque ? NSColor.black.withAlphaComponent(0.25) : .clear)
        }
        let border = NSColor.white.withAlphaComponent((hovering || pressed) ? 0.65 : 0.36)
        let fg = (hovering || pressed) ? NSColor.white : NSColor.white.withAlphaComponent(0.94)
        let targetAlpha: CGFloat = (hovering || parentHovering || parentSelected || pressed) ? 1.0 : idleAlpha

        let applyAnimations = animated && !GlassAppearance.shared.reduceMotion
        CATransaction.begin()
        if applyAnimations {
            CATransaction.setAnimationDuration(0.12)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        } else {
            CATransaction.setDisableActions(true)
        }
        bgLayer.backgroundColor = bg.cgColor
        rim.isHidden = !opaque
        bgLayer.borderWidth = opaque ? 0 : 0.75
        bgLayer.borderColor = border.cgColor
        let scale: CGFloat = pressed ? 0.92 : 1.0
        if let layer {
            if scale == 1.0 {
                layer.sublayerTransform = CATransform3DIdentity
            } else {
                var transform = CATransform3DMakeTranslation(bounds.midX * (1 - scale), bounds.midY * (1 - scale), 0)
                transform = CATransform3DScale(transform, scale, scale, 1)
                layer.sublayerTransform = transform
            }
        }
        CATransaction.commit()

        iconView.contentTintColor = fg
        if applyAnimations {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.12
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                animator().alphaValue = targetAlpha
            }
        } else {
            alphaValue = targetAlpha
        }
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    fileprivate func setTrackedHovering(_ next: Bool) {
        guard hovering != next else { return }
        hovering = next
        if !next { pressed = false }
        updateAppearance(animated: true)
        if next {
            if !hint.isEmpty {
                ShelfTooltipPanel.shared.scheduleShow(hint, anchorView: self, preferAbove: tooltipAbove)
            }
        } else {
            ShelfTooltipPanel.shared.hide(for: self)
        }
    }

    override func mouseEntered(with event: NSEvent) {
        AlwaysHoverTracker.shared.syncNow()
    }

    override func mouseExited(with event: NSEvent) {
        AlwaysHoverTracker.shared.syncNow()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    @objc private func tapControl() {
        ShelfTooltipPanel.shared.hide(for: self)
        actionHandler?()
    }

    override func mouseDown(with event: NSEvent) {
        pressed = true
        updateAppearance()
        ShelfTooltipPanel.shared.hide(for: self)
    }

    override func mouseUp(with event: NSEvent) {
        let wasPressed = pressed
        pressed = false
        updateAppearance()
        guard wasPressed else { return }
        let loc = convert(event.locationInWindow, from: nil)
        if bounds.contains(loc) {
            actionHandler?()
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            AlwaysHoverTracker.shared.unregister(self)
            hovering = false
            pressed = false
            ShelfTooltipPanel.shared.hide(for: self)
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            AlwaysHoverTracker.shared.register(self)
        }
    }

    override func accessibilityPerformPress() -> Bool {
        actionHandler?()
        return true
    }
}
