import AppKit
import QuartzCore
import SwiftUI

@MainActor
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class ActiveAlwaysHoverNSView: NSView {
    var onHoverChange: ((Bool) -> Void)?
    private var trackingAreaRef: NSTrackingArea?
    private var isHovering = false

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingAreaRef {
            removeTrackingArea(trackingAreaRef)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved, .enabledDuringMouseDrag],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area

        if let window {
            let local = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            let inside = window.isVisible && bounds.contains(local)
            if inside != isHovering {
                setHovering(inside)
            }
        }
    }

    override func mouseEntered(with event: NSEvent) {
        setHovering(true)
    }

    override func mouseMoved(with event: NSEvent) {
        if !isHovering {
            setHovering(true)
        }
    }

    override func mouseExited(with event: NSEvent) {
        setHovering(false)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil && isHovering {
            setHovering(false)
        }
        super.viewWillMove(toWindow: newWindow)
    }

    private func setHovering(_ next: Bool) {
        guard isHovering != next else { return }
        isHovering = next
        onHoverChange?(next)
    }
}

private struct ActiveAlwaysHoverRepresentable: NSViewRepresentable {
    let onView: ((NSView) -> Void)?
    let onHover: (Bool) -> Void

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
        if let onView {
            DispatchQueue.main.async { [weak nsView] in
                if let nsView { onView(nsView) }
            }
        }
    }
}

private struct AlwaysHoverModifier: ViewModifier {
    let onHover: (Bool) -> Void

    func body(content: Content) -> some View {
        content
            .background {
                ActiveAlwaysHoverRepresentable(onView: nil, onHover: onHover)
            }
    }
}

private struct NotchTooltipModifier: ViewModifier {
    let text: String
    let preferAbove: Bool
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
                    onHover: { hovering in
                        guard let anchorView else { return }
                        if hovering {
                            ShelfTooltipPanel.shared.scheduleShow(text, anchorView: anchorView, preferAbove: preferAbove, delay: 0.16)
                        } else {
                            ShelfTooltipPanel.shared.hide(for: anchorView)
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

    func notchTooltip(_ text: String, preferAbove: Bool = false) -> some View {
        modifier(NotchTooltipModifier(text: text, preferAbove: preferAbove))
    }
}

@MainActor
final class ShelfTooltipPanel {
    static let shared = ShelfTooltipPanel()

    private let panel: NSPanel
    private let container: NSView
    private let glassView: NSGlassEffectView?
    private let label: NSTextField
    private var showWork: DispatchWorkItem?
    private weak var currentAnchor: NSView?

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

        if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            glassView = nil
            container.layer?.backgroundColor = NSColor(calibratedWhite: 0.14, alpha: 1).cgColor
            container.layer?.borderWidth = 1
            container.layer?.borderColor = NSColor.white.withAlphaComponent(0.24).cgColor
            container.addSubview(label)
        } else {
            let glass = NSGlassEffectView()
            glass.style = .regular
            glass.cornerRadius = 9
            glass.tintColor = NSColor(calibratedWhite: 0.08, alpha: 0.24)
            let inner = NSView()
            inner.addSubview(label)
            glass.contentView = inner
            container.addSubview(glass)
            glassView = glass
        }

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
    }

    func scheduleShow(_ text: String, anchorView: NSView, preferAbove: Bool = false, delay: TimeInterval = 0.16) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            hide()
            return
        }
        showWork?.cancel()
        currentAnchor = anchorView
        let work = DispatchWorkItem { [weak self, weak anchorView] in
            guard let self, let anchorView, let win = anchorView.window, win.isVisible,
                  self.currentAnchor === anchorView else { return }
            self.present(trimmed, relativeTo: anchorView, preferAbove: preferAbove)
        }
        showWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func hide(for anchorView: NSView? = nil) {
        if let anchorView, currentAnchor !== anchorView {
            return
        }
        showWork?.cancel()
        showWork = nil
        currentAnchor = nil
        if panel.isVisible {
            panel.orderOut(nil)
        }
    }

    private func present(_ text: String, relativeTo view: NSView, preferAbove: Bool) {
        guard let window = view.window else { return }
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
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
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

enum ShelfButtonStyle: Equatable {
    case frostedAction
    case headerTab(selected: Bool)
    case headerGhost
    case headerDestructive
}

@MainActor
final class ShelfPillButton: NSView {
    override var isFlipped: Bool { true }

    var style: ShelfButtonStyle {
        didSet { updateAppearance() }
    }
    var title: String {
        didSet {
            label.stringValue = title
            setAccessibilityLabel(title.isEmpty ? hint : title)
            needsLayout = true
        }
    }
    var symbol: String? {
        didSet {
            updateIcon()
            needsLayout = true
        }
    }
    var hint: String {
        didSet {
            toolTip = nil
            if title.isEmpty { setAccessibilityLabel(hint) }
        }
    }
    var tooltipAbove = false
    var isEnabled = true {
        didSet {
            updateAppearance()
            window?.invalidateCursorRects(for: self)
        }
    }
    var actionHandler: (() -> Void)?
    var buttonTag = 0

    private let bgLayer = CALayer()
    private let iconView = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private var hovering = false
    private var pressed = false

    init(
        title: String = "",
        symbol: String? = nil,
        style: ShelfButtonStyle,
        hint: String = "",
        tooltipAbove: Bool = false,
        tag: Int = 0,
        action: (() -> Void)? = nil
    ) {
        self.title = title
        self.symbol = symbol
        self.style = style
        self.hint = hint
        self.tooltipAbove = tooltipAbove
        self.buttonTag = tag
        self.actionHandler = action

        super.init(frame: .zero)
        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = false

        bgLayer.cornerCurve = .continuous
        layer?.addSublayer(bgLayer)
        addSubview(iconView)
        addSubview(label)

        iconView.imageScaling = .scaleProportionallyDown

        label.stringValue = title
        label.alignment = .center
        label.usesSingleLineMode = true
        label.maximumNumberOfLines = 1
        label.lineBreakMode = .byClipping

        if case .frostedAction = style {
            let glyphShadow = NSShadow()
            glyphShadow.shadowColor = NSColor.black.withAlphaComponent(0.45)
            glyphShadow.shadowBlurRadius = 1.5
            glyphShadow.shadowOffset = NSSize(width: 0, height: -0.5)
            label.shadow = glyphShadow
            iconView.shadow = glyphShadow
        }

        updateIcon()
        updateAppearance()

        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
            owner: self,
            userInfo: nil
        ))

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title.isEmpty ? hint : title)
    }

    required init?(coder: NSCoder) { nil }

    private func updateIcon() {
        guard let symbol, !symbol.isEmpty else {
            iconView.image = nil
            iconView.isHidden = true
            return
        }
        let pointSize: CGFloat
        let weight: NSFont.Weight
        switch style {
        case .frostedAction:
            pointSize = 10.5
            weight = .medium
        case .headerTab:
            pointSize = 10.5
            weight = .semibold
        case .headerGhost, .headerDestructive:
            pointSize = 11.5
            weight = .medium
        }
        iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title.isEmpty ? hint : title)?
            .withSymbolConfiguration(.init(pointSize: pointSize, weight: weight))
        iconView.isHidden = iconView.image == nil
    }

    private func measuredLabelSize(font: NSFont) -> NSSize {
        label.font = font
        label.stringValue = title
        if let cell = label.cell {
            return cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: 10_000, height: 100))
        }
        return label.intrinsicContentSize
    }

    func fittingWidth(maxWidth: CGFloat = 180) -> CGFloat {
        let hasIcon = iconView.image != nil
        let hasTitle = !title.isEmpty
        let padX: CGFloat
        let iconW: CGFloat
        let gap: CGFloat
        switch style {
        case .frostedAction:
            padX = hasTitle ? 12 : 9
            iconW = hasIcon ? 14 : 0
            gap = (hasIcon && hasTitle) ? 5 : 0
        case .headerTab:
            padX = 10
            iconW = hasIcon ? 13 : 0
            gap = (hasIcon && hasTitle) ? 4.5 : 0
        case .headerGhost, .headerDestructive:
            padX = hasTitle ? 9 : 7
            iconW = hasIcon ? 14 : 0
            gap = (hasIcon && hasTitle) ? 4 : 0
        }
        var textW: CGFloat = 0
        if hasTitle {
            let font: NSFont
            switch style {
            case .frostedAction: font = .systemFont(ofSize: 12, weight: .semibold)
            case .headerTab(let selected): font = .systemFont(ofSize: 12, weight: selected ? .semibold : .medium)
            case .headerGhost, .headerDestructive: font = .systemFont(ofSize: 12, weight: .medium)
            }
            textW = ceil(measuredLabelSize(font: font).width) + 2
        }
        return min(maxWidth, max(28, ceil(padX * 2 + iconW + gap + textW)))
    }

    override func layout() {
        super.layout()
        let radius = bounds.height / 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bgLayer.frame = bounds
        bgLayer.cornerRadius = radius
        CATransaction.commit()

        let hasIcon = iconView.image != nil
        let hasTitle = !title.isEmpty
        let iconW: CGFloat = hasIcon ? (style == .frostedAction ? 14 : 13) : 0
        let iconH: CGFloat = hasIcon ? 14 : 0
        let gap: CGFloat = (hasIcon && hasTitle) ? (style == .frostedAction ? 5 : 4.5) : 0

        if hasTitle {
            let font = label.font ?? .systemFont(ofSize: 12, weight: .medium)
            let natural = measuredLabelSize(font: font)
            let textW = min(max(0, bounds.width - 4 - iconW - gap), ceil(natural.width) + 2)
            let textH = ceil(natural.height)
            let contentW = iconW + gap + textW
            let startX = ((bounds.width - contentW) / 2).rounded()
            if hasIcon {
                iconView.frame = NSRect(x: startX, y: ((bounds.height - iconH) / 2).rounded(), width: iconW, height: iconH)
            }
            label.isHidden = false
            label.frame = NSRect(
                x: startX + iconW + gap,
                y: ((bounds.height - textH) / 2).rounded() - 0.5,
                width: textW,
                height: textH
            )
        } else {
            label.isHidden = true
            if hasIcon {
                iconView.frame = NSRect(
                    x: ((bounds.width - iconW) / 2).rounded(),
                    y: ((bounds.height - iconH) / 2).rounded(),
                    width: iconW,
                    height: iconH
                )
            }
        }
    }

    private func updateAppearance(animated: Bool = false) {
        let opaque = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let bg: NSColor
        let border: NSColor
        let borderWidth: CGFloat
        let fg: NSColor
        let font: NSFont

        switch style {
        case .frostedAction:
            font = .systemFont(ofSize: 12, weight: .semibold)
            if opaque {
                borderWidth = hovering || pressed ? 0.9 : 0.75
                if !isEnabled {
                    bg = NSColor(calibratedWhite: 0.16, alpha: 1)
                    border = NSColor.white.withAlphaComponent(0.14)
                    fg = NSColor.white.withAlphaComponent(0.42)
                } else if pressed {
                    bg = NSColor(calibratedWhite: 0.34, alpha: 1)
                    border = NSColor.white.withAlphaComponent(0.60)
                    fg = .white
                } else if hovering {
                    bg = NSColor(calibratedWhite: 0.27, alpha: 1)
                    border = NSColor.white.withAlphaComponent(0.50)
                    fg = .white
                } else {
                    bg = NSColor(calibratedWhite: 0.20, alpha: 1)
                    border = NSColor.white.withAlphaComponent(0.30)
                    fg = NSColor.white.withAlphaComponent(0.98)
                }
            } else if !isEnabled {
                bg = NSColor.white.withAlphaComponent(0.06)
                border = NSColor.white.withAlphaComponent(0.12)
                borderWidth = 0.75
                fg = NSColor.white.withAlphaComponent(0.42)
            } else if pressed {
                bg = NSColor.white.withAlphaComponent(0.34)
                border = NSColor.white.withAlphaComponent(0.60)
                borderWidth = 0.9
                fg = .white
            } else if hovering {
                bg = NSColor.white.withAlphaComponent(0.26)
                border = NSColor.white.withAlphaComponent(0.50)
                borderWidth = 0.9
                fg = .white
            } else {
                bg = NSColor.white.withAlphaComponent(0.14)
                border = NSColor.white.withAlphaComponent(0.28)
                borderWidth = 0.75
                fg = NSColor.white.withAlphaComponent(0.98)
            }

        case .headerTab(let selected):
            font = .systemFont(ofSize: 12, weight: selected ? .semibold : .medium)
            if selected {
                if opaque {
                    bg = NSColor(calibratedWhite: pressed ? 0.34 : (hovering ? 0.29 : 0.24), alpha: 1)
                } else {
                    bg = NSColor.white.withAlphaComponent(pressed ? 0.36 : (hovering ? 0.30 : 0.24))
                }
                border = NSColor.white.withAlphaComponent(pressed ? 0.62 : (hovering ? 0.56 : 0.42))
                borderWidth = (pressed || hovering) ? 0.9 : 0.75
                fg = .white
            } else {
                if opaque {
                    bg = NSColor(calibratedWhite: pressed ? 0.26 : (hovering ? 0.21 : 0.13), alpha: 1)
                } else {
                    bg = NSColor.white.withAlphaComponent(pressed ? 0.26 : (hovering ? 0.20 : 0.09))
                }
                border = NSColor.white.withAlphaComponent(pressed ? 0.46 : (hovering ? 0.38 : 0.18))
                borderWidth = (pressed || hovering) ? 0.85 : 0.75
                fg = NSColor.white.withAlphaComponent((pressed || hovering) ? 1.0 : 0.86)
            }

        case .headerGhost:
            font = .systemFont(ofSize: 12, weight: .medium)
            if !isEnabled {
                bg = NSColor.white.withAlphaComponent(0.04)
                border = NSColor.white.withAlphaComponent(0.08)
                borderWidth = 0.5
                fg = NSColor.white.withAlphaComponent(0.32)
            } else if pressed {
                bg = opaque ? NSColor(calibratedWhite: 0.32, alpha: 1) : NSColor.white.withAlphaComponent(0.32)
                border = NSColor.white.withAlphaComponent(0.52)
                borderWidth = 0.9
                fg = .white
            } else if hovering {
                bg = opaque ? NSColor(calibratedWhite: 0.24, alpha: 1) : NSColor.white.withAlphaComponent(0.23)
                border = NSColor.white.withAlphaComponent(0.42)
                borderWidth = 0.85
                fg = .white
            } else {
                bg = opaque ? NSColor(calibratedWhite: 0.14, alpha: 1) : NSColor.white.withAlphaComponent(0.10)
                border = NSColor.white.withAlphaComponent(0.20)
                borderWidth = 0.75
                fg = NSColor.white.withAlphaComponent(0.90)
            }

        case .headerDestructive:
            font = .systemFont(ofSize: 12, weight: .medium)
            if !isEnabled {
                bg = NSColor.white.withAlphaComponent(0.04)
                border = NSColor.white.withAlphaComponent(0.08)
                borderWidth = 0.5
                fg = NSColor.white.withAlphaComponent(0.32)
            } else if pressed {
                bg = NSColor.systemRed.withAlphaComponent(0.52)
                border = NSColor.systemRed.withAlphaComponent(0.85)
                borderWidth = 0.9
                fg = .white
            } else if hovering {
                bg = NSColor.systemRed.withAlphaComponent(0.36)
                border = NSColor.systemRed.withAlphaComponent(0.78)
                borderWidth = 0.85
                fg = .white
            } else {
                bg = opaque ? NSColor(calibratedWhite: 0.14, alpha: 1) : NSColor.white.withAlphaComponent(0.10)
                border = NSColor.white.withAlphaComponent(0.20)
                borderWidth = 0.75
                fg = NSColor.white.withAlphaComponent(0.92)
            }
        }

        CATransaction.begin()
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            CATransaction.setAnimationDuration(0.12)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        } else {
            CATransaction.setDisableActions(true)
        }
        bgLayer.backgroundColor = bg.cgColor
        bgLayer.borderColor = border.cgColor
        bgLayer.borderWidth = borderWidth
        CATransaction.commit()

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let scale: CGFloat = (pressed && isEnabled) ? 0.97 : 1.0
        if let layer {
            layer.sublayerTransform = scale == 1.0
                ? CATransform3DIdentity
                : CATransform3DMakeTranslation(bounds.midX * (1 - scale), bounds.midY * (1 - scale), 0)
            if scale != 1.0 {
                layer.sublayerTransform = CATransform3DScale(layer.sublayerTransform, scale, scale, 1)
            }
        }
        CATransaction.commit()

        label.font = font
        label.textColor = fg
        iconView.contentTintColor = fg
    }

    override func resetCursorRects() {
        if isEnabled {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        updateAppearance(animated: true)
        if !hint.isEmpty {
            ShelfTooltipPanel.shared.scheduleShow(hint, anchorView: self, preferAbove: tooltipAbove)
        }
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        pressed = false
        updateAppearance(animated: true)
        ShelfTooltipPanel.shared.hide()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        pressed = true
        updateAppearance()
        ShelfTooltipPanel.shared.hide()
    }

    override func mouseUp(with event: NSEvent) {
        let wasPressed = pressed
        pressed = false
        updateAppearance()
        guard wasPressed, isEnabled else { return }
        let loc = convert(event.locationInWindow, from: nil)
        if bounds.contains(loc) {
            actionHandler?()
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            hovering = false
            pressed = false
            ShelfTooltipPanel.shared.hide()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        actionHandler?()
        return true
    }
}

@MainActor
final class CircularCloseButton: NSView {
    static let diameter: CGFloat = 18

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

    private let bgLayer = CALayer()
    private let iconView = NSImageView()
    private var hovering = false
    private var parentHovering = false
    private var pressed = false

    init(hint: String = "", tooltipAbove: Bool = false, idleAlpha: CGFloat = 0.72, action: (() -> Void)? = nil) {
        self.hint = hint
        self.tooltipAbove = tooltipAbove
        self.idleAlpha = idleAlpha
        self.actionHandler = action

        super.init(frame: NSRect(x: 0, y: 0, width: Self.diameter, height: Self.diameter))
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.42
        layer?.shadowRadius = 2.0
        layer?.shadowOffset = CGSize(width: 0, height: -0.5)

        bgLayer.borderWidth = 1
        layer?.addSublayer(bgLayer)

        iconView.imageScaling = .scaleProportionallyDown
        iconView.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: hint.isEmpty ? "关闭" : hint)?
            .withSymbolConfiguration(.init(pointSize: 8.5, weight: .bold))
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

    func setParentHovering(_ hovering: Bool) {
        parentHovering = hovering
        updateAppearance()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bgLayer.frame = bounds
        bgLayer.cornerRadius = min(bounds.width, bounds.height) / 2
        CATransaction.commit()

        let size = max(8, min(bounds.width, bounds.height) * 0.56)
        iconView.frame = NSRect(
            x: ((bounds.width - size) / 2).rounded(),
            y: ((bounds.height - size) / 2).rounded(),
            width: size,
            height: size
        )
    }

    private func updateAppearance() {
        let opaque = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let bg: NSColor
        if pressed {
            bg = NSColor(calibratedWhite: 0.02, alpha: 1.0)
        } else if hovering {
            bg = NSColor(calibratedWhite: 0.06, alpha: opaque ? 1.0 : 0.94)
        } else {
            bg = NSColor(calibratedWhite: 0.10, alpha: opaque ? 1.0 : 0.78)
        }
        let border = NSColor.white.withAlphaComponent((hovering || pressed) ? 0.78 : 0.38)
        let fg = (hovering || pressed) ? NSColor.white : NSColor.white.withAlphaComponent(0.94)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bgLayer.backgroundColor = bg.cgColor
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
        alphaValue = (hovering || parentHovering || pressed) ? 1.0 : idleAlpha
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        updateAppearance()
        if !hint.isEmpty {
            ShelfTooltipPanel.shared.scheduleShow(hint, anchorView: self, preferAbove: tooltipAbove)
        }
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        pressed = false
        updateAppearance()
        ShelfTooltipPanel.shared.hide()
    }

    override func mouseDown(with event: NSEvent) {
        pressed = true
        updateAppearance()
        ShelfTooltipPanel.shared.hide()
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
            hovering = false
            pressed = false
            ShelfTooltipPanel.shared.hide()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func accessibilityPerformPress() -> Bool {
        actionHandler?()
        return true
    }
}
