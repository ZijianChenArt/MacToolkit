import AppKit
import Combine
import QuartzCore
import CoreImage.CIFilterBuiltins
@preconcurrency import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers
import ImageIO
import AVFoundation

enum ShelfTab: Equatable {
    case files
    case clipboard
}

// The small black badge and the opening glass share the same top tangents.
// Only the glass needs an extra vertical skirt to hide its native rim.
@MainActor
final class ShelfNotchCorners: NSView {
    static let restingReach: CGFloat = 10
    private let shape = CAShapeLayer()
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        shape.fillColor = NSColor.black.cgColor
        layer?.addSublayer(shape)
        isHidden = true
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { nil }

    func place(around body: NSRect, reach: CGFloat, opacity: CGFloat = 1) {
        isHidden = reach <= 0 || opacity <= 0.001
        guard !isHidden else { return }
        let next = NSRect(x: body.minX - reach, y: body.minY, width: body.width + 2 * reach, height: reach)
        alphaValue = opacity
        guard frame != next else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        frame = next
        shape.frame = bounds
        shape.contentsScale = window?.backingScaleFactor ?? 2
        shape.path = Self.outline(totalWidth: bounds.width, extra: 0, reach: reach, fadeSpan: 0, overlap: 0.5)
        CATransaction.commit()
    }

    static func outline(totalWidth: CGFloat, extra: CGFloat, reach: CGFloat,
                        fadeSpan: CGFloat, overlap: CGFloat) -> CGPath {
        let endY = extra + reach + fadeSpan
        let path = CGMutablePath()
        // Left outward concave fillet + vertical fade skirt over glassClip's top rim strip.
        path.move(to: CGPoint(x: 0, y: extra))
        path.addCurve(to: CGPoint(x: reach, y: extra + reach),
                      control1: CGPoint(x: reach * 0.55, y: extra),
                      control2: CGPoint(x: reach, y: extra + reach * 0.45))
        path.addLine(to: CGPoint(x: reach, y: endY))
        path.addLine(to: CGPoint(x: reach + overlap, y: endY))
        path.addLine(to: CGPoint(x: reach + overlap, y: extra))
        path.closeSubpath()
        // Right outward concave fillet + vertical fade skirt over glassClip's top rim strip.
        path.move(to: CGPoint(x: totalWidth - reach, y: endY))
        path.addLine(to: CGPoint(x: totalWidth - reach, y: extra + reach))
        path.addCurve(to: CGPoint(x: totalWidth, y: extra),
                      control1: CGPoint(x: totalWidth - reach, y: extra + reach * 0.45),
                      control2: CGPoint(x: totalWidth - reach * 0.55, y: extra))
        path.addLine(to: CGPoint(x: totalWidth - reach - overlap, y: extra))
        path.addLine(to: CGPoint(x: totalWidth - reach - overlap, y: endY))
        path.closeSubpath()
        return path
    }
}

@MainActor
private final class ShelfFlippedView: NSView {
    override var isFlipped: Bool { true }
}

@MainActor
private final class ShelfFilesBodyView: NSView {
    override var isFlipped: Bool { true }
    weak var shelf: ShelfCanvas?
    private let marqueeLayer = CALayer()
    private var marqueeOrigin: NSPoint?
    private var marqueeBaseSelection = Set<UUID>()
    private var marqueeCommand = false
    private var marqueeActive = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        marqueeLayer.cornerRadius = 4
        marqueeLayer.cornerCurve = .continuous
        marqueeLayer.borderWidth = 1
        marqueeLayer.zPosition = 20
        marqueeLayer.isHidden = true
        layer?.addSublayer(marqueeLayer)
    }

    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func cancelMarquee() {
        marqueeOrigin = nil
        marqueeActive = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        marqueeLayer.isHidden = true
        CATransaction.commit()
    }

    override func mouseDown(with event: NSEvent) {
        guard let shelf else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard point.y <= shelf.marqueeMaxY else {
            cancelMarquee()
            return
        }
        marqueeOrigin = point
        marqueeCommand = event.modifierFlags.contains(.command)
        let additive = marqueeCommand || event.modifierFlags.contains(.shift)
        marqueeBaseSelection = additive ? shelf.selectedIDs : []
        marqueeActive = false
        if !additive {
            shelf.setSelection([])
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let origin = marqueeOrigin, let shelf else { return }
        let raw = convert(event.locationInWindow, from: nil)
        let clamped = NSPoint(
            x: min(max(0, raw.x), bounds.width),
            y: min(max(0, raw.y), shelf.marqueeMaxY)
        )
        if !marqueeActive && hypot(clamped.x - origin.x, clamped.y - origin.y) < 3 {
            return
        }
        marqueeActive = true
        let rect = NSRect(
            x: min(origin.x, clamped.x),
            y: min(origin.y, clamped.y),
            width: abs(clamped.x - origin.x),
            height: abs(clamped.y - origin.y)
        )
        let accent = NSColor.controlAccentColor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        marqueeLayer.frame = rect
        marqueeLayer.backgroundColor = accent.withAlphaComponent(0.16).cgColor
        marqueeLayer.borderColor = accent.withAlphaComponent(0.75).cgColor
        marqueeLayer.isHidden = false
        if marqueeLayer.superlayer !== layer {
            layer?.addSublayer(marqueeLayer)
        }
        CATransaction.commit()
        shelf.updateMarqueeSelection(in: rect, base: marqueeBaseSelection, toggle: marqueeCommand)
    }

    override func mouseUp(with event: NSEvent) {
        cancelMarquee()
    }
}

@MainActor
private class ShelfPassthroughView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The whole shelf accepts a drop. Draw the hint directly on its glass and
/// reveal the boundary only while a file is being dragged over the shelf.
@MainActor
private final class ShelfDropHint: ShelfPassthroughView {
    let symbol = NSImageView()
    let label = NSTextField(labelWithString: "")
    let outline = CAShapeLayer()
    let shade = CAGradientLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        shade.type = .radial
        shade.startPoint = CGPoint(x: 0.5, y: 0.5)
        shade.endPoint = CGPoint(x: 1, y: 1)
        shade.locations = [0, 0.38, 0.57, 0.82, 1]
        layer?.addSublayer(shade)
        outline.fillColor = nil
        outline.lineWidth = 1
        outline.lineDashPattern = [5, 5]
        outline.lineCap = .round
        layer?.addSublayer(outline)

        symbol.image = NSImage(systemSymbolName: "tray.and.arrow.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 22, weight: .regular))
        symbol.imageScaling = .scaleProportionallyDown
        symbol.wantsLayer = true
        label.wantsLayer = true
        addSubview(symbol)
        label.alignment = .center
        label.font = .systemFont(ofSize: 13, weight: .medium)
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(incoming: Bool, opaque: Bool) {
        let ink = NSColor.white
        let backing = NSColor.black
        let opacity: CGFloat = 0.30
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Bias the falloff toward the wider caption below the symbol.
        shade.frame = bounds.offsetBy(dx: 0, dy: 5)
        shade.isHidden = opaque
        let center = backing.withAlphaComponent(opacity).cgColor
        let edge = backing.withAlphaComponent(0).cgColor
        shade.colors = [center, center, backing.withAlphaComponent(opacity * 0.84).cgColor,
                        backing.withAlphaComponent(opacity * 0.20).cgColor, edge]
        outline.isHidden = !incoming
        outline.strokeColor = ink.withAlphaComponent(0.6).cgColor
        outline.path = CGPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                              cornerWidth: 14, cornerHeight: 14, transform: nil)
        symbol.contentTintColor = ink
        label.textColor = ink
        label.stringValue = incoming ? "松开即可暂存" : "将文件拖放到这里暂存与处理"
        symbol.frame = NSRect(x: bounds.midX - 16, y: bounds.midY - 26, width: 32, height: 26)
        label.frame = NSRect(x: 0, y: bounds.midY + 6, width: bounds.width, height: 20)
        CATransaction.commit()
    }
}

// A narrow reflection and a soft halo follow the lower two corners.
// Keep their compositing area small and leave the black camera housing clear.
@MainActor
private final class NotchRimLight {
    let layer = CALayer()
    private let falloff = CAGradientLayer()
    private let halo = CAGradientLayer()
    private let highlight = CAGradientLayer()
    private let haloMask = CAShapeLayer()
    private let highlightMask = CAShapeLayer()

    init() {
        layer.opacity = 0
        falloff.startPoint = CGPoint(x: 0.5, y: 0)
        falloff.endPoint = CGPoint(x: 0.5, y: 1)
        falloff.colors = [0.0, 0.06, 0.25, 0.58, 0.89, 1].map { NSColor.white.withAlphaComponent($0).cgColor }
        falloff.locations = [0, 0.24, 0.47, 0.70, 0.88, 1]
        layer.mask = falloff

        for (gradient, mask) in [(halo, haloMask), (highlight, highlightMask)] {
            gradient.startPoint = CGPoint(x: 0, y: 0.5)
            gradient.endPoint = CGPoint(x: 1, y: 0.5)
            gradient.locations = [0, 0.075, 0.12, 0.255, 0.49, 0.61, 0.805, 0.92, 1]
            mask.fillColor = nil
            mask.strokeColor = NSColor.white.cgColor
            gradient.mask = mask
            layer.addSublayer(gradient)
        }
        highlightMask.lineWidth = 1
        haloMask.lineWidth = 3.5
        haloMask.shadowColor = NSColor.white.cgColor
        haloMask.shadowOpacity = 0.94
        haloMask.shadowOffset = .zero
        haloMask.shadowRadius = 4.5
    }

    // Clear already has a bright specular line when the panel is key.
    // Regular needs a little more reflected light, especially in the middle.
    // Only the separate lower highlight changes, never the glass itself.
    func setMaterial(_ style: NSGlassEffectView.Style) {
        let peaks: [CGFloat] = style == .clear
            ? [0.31, 0.68, 0.74, 0.50, 0.22, 0.28, 0.62, 0.80, 0.47]
            : [0.46, 0.83, 0.94, 0.74, 0.54, 0.57, 0.80, 0.99, 0.65]
        highlight.colors = peaks.map { NSColor.white.withAlphaComponent($0).cgColor }
        halo.colors = peaks.map { NSColor.white.withAlphaComponent($0 * 0.31).cgColor }
    }

    func layout(in lens: CGRect, visibleHeight: CGFloat, radius: CGFloat, scale: CGFloat) {
        let height = min(visibleHeight, radius + 26)
        layer.frame = CGRect(x: lens.minX, y: lens.maxY - height, width: lens.width, height: height)
        layer.contentsScale = scale
        falloff.frame = layer.bounds
        // Draw the same continuous contour as the lens, in strip coordinates.
        let outline = lens.offsetBy(dx: -layer.frame.minX, dy: -layer.frame.minY)
        for (gradient, mask, inset) in [(halo, haloMask, CGFloat(0.8)), (highlight, highlightMask, CGFloat(0.85))] {
            gradient.contentsScale = scale
            gradient.frame = layer.bounds
            mask.frame = layer.bounds
            mask.contentsScale = scale
            let r = max(0, radius - inset)
            mask.path = CGPath(roundedRect: outline.insetBy(dx: inset, dy: inset), cornerWidth: r, cornerHeight: r, transform: nil)
        }
    }
}

@MainActor
final class ShelfCanvas: ShelfDropView {
    override var isFlipped: Bool { true }
    weak var owner: ShelfController?
    var neck: CGFloat = 100
    var floating = false {
        didSet {
            guard floating != oldValue else { return }
            // Each display is configured once, before presenting any controls.
            // The external capsule keeps the native glass content hierarchy.
            notchBlackout.layer?.maskedCorners = floating
                ? [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
                : [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
            placeLens()
        }
    }
    var cameraHeight: CGFloat = 0
    var compactExtension: CGFloat = 0
    var compactLeft: CGFloat = 0
    var compactRight: CGFloat = 0
    weak var notchCaption: ShelfCapsule?

    private let shoulderClip = ShelfPassthroughView()
    private let shoulderInner = ShelfFlippedView()
    private let shoulderFadeWrap = ShelfFlippedView()
    private let shoulderVerticalFade = CAGradientLayer()
    private let shoulderFeather = CAGradientLayer()
    private let shoulderMask = CAShapeLayer()
    private let shoulderGlass = NSGlassEffectView()
    private let shoulderLens = ShelfFlippedView()
    private let shoulderShade = CAGradientLayer()
    private let panelShade = CAGradientLayer()
    private let shoulderPanelShade = CAGradientLayer()
    private let shoulderCameraCore = CAGradientLayer()
    private let panelShadowLayer = CAShapeLayer()
    private let glassClip = ShelfFlippedView()
    private let glassRimCutout = CAShapeLayer()
    private let flatMask: CALayer = {
        let mask = CALayer()
        mask.backgroundColor = NSColor.black.cgColor
        mask.cornerCurve = .continuous
        return mask
    }()
    private let glass = NSGlassEffectView()
    private let lens = ShelfFlippedView()
    private let cameraCore = CAGradientLayer()
    private let edgeShade = ShelfPassthroughView()
    private let edgeFalloff = CAGradientLayer()
    private let cameraVeil = CALayer()
    private let motionViewport = ShelfFlippedView()
    private let contentFalloff = CAGradientLayer()
    private let shade = CAGradientLayer()
    private let notchBlackout = ShelfPassthroughView()
    private let notchFeather = CAGradientLayer()
    private let notchBand = CAGradientLayer()
    private let notchCorners = ShelfNotchCorners(frame: .zero)
    private let notchRim = NotchRimLight()
    private let glassRimHighlight = CAGradientLayer()
    private let glassRimHighlightMask = CAShapeLayer()
    private let glassRimThickness = CAGradientLayer()
    private let glassRimThicknessMask = CAShapeLayer()
    private let content = ShelfFlippedView()

    private var link: CADisplayLink?
    private var start: CFTimeInterval = 0
    private var duration: CFTimeInterval = 0
    private var closeDelay: CFTimeInterval = 0
    private var progress: CGFloat = 0
    private struct Pose {
        var breadth: CGFloat = 0
        var depth: CGFloat = 0
        var reveal: CGFloat = 0
        var travel: CGFloat = 0
        var lift: CGFloat = 0
        var clipboard = ClipboardMotion.Offsets()
    }
    private var pose = Pose()
    private var initialPose = Pose()
    private var scheduledPlate: CGRect?
    private var phase: CGFloat = 0
    private var origin: CGFloat = 0
    private var destination: CGFloat = 0
    private var animationCompletion: (() -> Void)?
    private var reduceMotion = false
    private var smoothOpening = false
    private var opaqueBackdrop = false
    fileprivate private(set) var mediaPreviews = true
    fileprivate private(set) var dockPreviews = false
    private var dropActive = false

    // 120Hz spring height-morph state for smooth tab/content transitions (no blocking NSWindow.setFrame).
    private var morphing = false
    private var morphStart: CFTimeInterval = 0
    private var morphDuration: CFTimeInterval = 0.36
    private var morphFromHeight: CGFloat = 0
    private var morphToHeight: CGFloat = 0
    private var settledPanelHeight: CGFloat?
    private var currentRenderedHeight: CGFloat = 0
    private var morphCompletion: (() -> Void)?
    private var currentGlassRect: NSRect = .zero
    // Keep the rim cutout inside the fully covered shoulder. Starting the
    // gradient on the cutout itself exposes a bright column on both sides.
    private enum ShoulderJoin {
        static let trim: CGFloat = 3
        static let solid = trim + 1.5
        static let overlap = solid + 3
    }
    private struct ShoulderGeom: Equatable {
        var scale: CGFloat
        var bodyMinX: CGFloat
        var width: CGFloat
        var height: CGFloat
        var reach: CGFloat
        var sHeight: CGFloat
    }
    private struct RimKey: Equatable {
        var scale: CGFloat
        var width: CGFloat
        var height: CGFloat
        var r: CGFloat
    }
    private var lastShoulderGeom: ShoulderGeom?
    private var lastRimKey: RimKey?
    private struct FlatPlate: Equatable {
        let viewport: NSRect
        let rect: NSRect
        let scale: CGFloat
        let depth: CGFloat
    }
    private var lastFlatPlate: FlatPlate?

    private var files: [ShelfFile] = []
    private var page = 0
    private var selected = Set<UUID>()
    private var lastClicked: UUID?
    private var tiles: [ShelfTile] = []
    private var filesBuiltIDs: [UUID] = []
    private var filesBuiltPage: Int = -1
    private var filesBuiltPreviews = true
    private var filesBuiltDock = false
    private var filesBuiltCompact = false
    private var clipboardSub: AnyCancellable?
    private var aiQuotaSub: AnyCancellable?
    private var glassSub: AnyCancellable?
    private var qualitySub: AnyCancellable?
    private var lightweight = GlassAppearance.shared.lightweight
    private var lowTrayGlass = GlassAppearance.shared.usesLowTrayGlass

    let chromeModel = NotchChromeModel()
    private var headerHost: NSHostingView<AnyView>?
    private var headerBuiltCompact: Bool?
    private let filesBodyView = ShelfFilesBodyView()
    private var actionBarHost: NSHostingView<AnyView>?
    private let emptyView = ShelfFlippedView()
    private let dropHint = ShelfDropHint(frame: .zero)
    private var groupTargets: [ShelfTile] = []
    private var clipboardHost: NSHostingView<AnyView>?
    private var aiQuotaOnlyHost: NSHostingView<AnyView>?
    // Use the glass display link for both bodies. A reversal picks up the
    // actual opacity of each view without delayed callbacks or layout offsets.
    private struct TabFade {
        let outgoing: NSView?
        let incoming: NSView
        let fromAlpha: CGFloat
        let toAlpha: CGFloat
    }
    private var tabFade: TabFade?

    private func advanceTabFade(_ fraction: CGFloat) {
        guard let fade = tabFade else { return }
        let t = smooth(fraction)
        fade.incoming.alphaValue = fade.toAlpha + (1 - fade.toAlpha) * t
        if fraction >= 1 {
            fade.outgoing?.isHidden = true
            fade.outgoing?.alphaValue = 1
            tabFade = nil
        } else {
            fade.outgoing?.alphaValue = fade.fromAlpha * (1 - t)
        }
    }

    private var cachedFFmpegAvailable: Bool?
    private let pageSize = ShelfLayout.pageSize

    var isAIQuotaOnlyMode: Bool { !filesEnabled && !clipboardEnabled && aiQuotaEnabled }

    var activeTab: ShelfTab = .files
    var activeDrawer: NotchDrawerMode? = nil
    var clipboardManager: ClipboardManager? {
        didSet {
            guard clipboardManager !== oldValue else { return }
            clipboardSub?.cancel()
            clipboardSub = clipboardManager?.$items
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    guard let self, self.window?.isVisible == true, self.activeTab == .clipboard else { return }
                    self.syncChromeModel(animated: true)
                }
        }
    }
    var aiQuotaManager: AIQuotaManager? {
        didSet {
            guard aiQuotaManager !== oldValue else { return }
            aiQuotaSub?.cancel()
            aiQuotaSub = aiQuotaManager?.objectWillChange
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    guard let self, self.window?.isVisible == true else { return }
                    let visible = self.hasVisibleQuota
                    let needsResize = self.activeTab == .files && (self.files.isEmpty || self.dropActive)
                        && !self.isAIQuotaOnlyMode && self.promptShowsQuota != visible
                    let lostDrawer = self.activeDrawer == .aiQuota && !visible
                    if lostDrawer { self.activeDrawer = nil }
                    if needsResize || lostDrawer { self.owner?.refreshActiveLayout() }
                    self.syncChromeModel(animated: true)
                }
        }
    }
    private var promptShowsQuota = false
    var hasVisibleQuota: Bool {
        aiQuotaEnabled && !(aiQuotaManager?.visibleSnapshots.isEmpty ?? true)
    }
    let clipboardState = ClipboardPopupState()
    var filesEnabled = true
    var clipboardEnabled = true
    var aiQuotaEnabled = true
    var screenPinEnabled = true
    var screenPinHotkeyText = "⇧ ⌘ 2"
    var clipboardHotkeyText = "⇧ ⌘ V"
    var onTabChange: ((ShelfTab) -> Void)?
    var onDrawerChange: ((NotchDrawerMode?) -> Void)?
    var onRequestScreenshot: (() -> Void)?
    var onOpenAIQuotaSettings: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        layer?.masksToBounds = true

        let coreColors = [1.0, 1.0, 0.95, 0.62, 0.28, 0.08, 0.0].map { NSColor.black.withAlphaComponent($0).cgColor }
        let coreLocations: [NSNumber] = [0.0, 0.48, 0.60, 0.74, 0.86, 0.94, 1.0]

        // Subtle soft drop shadow behind the clear Liquid Glass body so the sheet visibly
        // floats over pure #FFFFFF white webpages instead of dissolving into the background.
        panelShadowLayer.fillColor = NSColor.clear.cgColor
        panelShadowLayer.shadowColor = NSColor.black.cgColor
        panelShadowLayer.shadowOpacity = 0.15
        panelShadowLayer.shadowRadius = 15.0
        panelShadowLayer.shadowOffset = CGSize(width: 0, height: 5)
        layer?.addSublayer(panelShadowLayer)

        // Leave the native glass unmasked except when rounding into a capsule.
        glassClip.wantsLayer = true
        glassClip.layer?.cornerCurve = .continuous
        glassClip.layer?.masksToBounds = false
        glassClip.layer?.mask = nil
        addSubview(glassClip)

        if #available(macOS 27.0, *) { glass.effectIsInteractive = true }
        glassClip.addSubview(glass)
        lens.wantsLayer = true
        lens.layer?.masksToBounds = true
        lens.layer?.cornerCurve = .continuous
        // Keep the optical layer at its native opacity. Camera shading and
        // the lower reflection are composited above it, independently of focus.
        glassClip.addSubview(lens)
        shade.startPoint = CGPoint(x: 0.5, y: 0)
        shade.endPoint = CGPoint(x: 0.5, y: 1)
        lens.layer?.addSublayer(shade)

        // Match the plate and its top shoulder extension across all tabs.
        ShelfBackdrop.configure(panelShade)
        ShelfBackdrop.configure(shoulderPanelShade)
        lens.layer?.addSublayer(panelShade)

        // Extend the opaque sensor housing into the material radially.
        cameraCore.type = .radial
        cameraCore.startPoint = CGPoint(x: 0.5, y: 0.0)
        cameraCore.endPoint = CGPoint(x: 1.0, y: 1.0)
        cameraCore.colors = coreColors
        cameraCore.locations = coreLocations
        lens.layer?.addSublayer(cameraCore)

        // Subtle Liquid Glass side/bottom highlight & thickness bevel fading smoothly
        // to zero alpha across the dark top bezel region (y = 0..18%).
        glassRimThickness.startPoint = CGPoint(x: 0.5, y: 0.0)
        glassRimThickness.endPoint = CGPoint(x: 0.5, y: 1.0)
        glassRimThickness.locations = [0.0, 0.18, 0.42, 1.0]
        glassRimThicknessMask.fillColor = nil
        glassRimThicknessMask.strokeColor = NSColor.white.cgColor
        glassRimThicknessMask.lineWidth = 0.75
        glassRimThickness.mask = glassRimThicknessMask
        lens.layer?.addSublayer(glassRimThickness)

        glassRimHighlight.startPoint = CGPoint(x: 0.5, y: 0.0)
        glassRimHighlight.endPoint = CGPoint(x: 0.5, y: 1.0)
        glassRimHighlight.colors = [0.0, 0.0, 0.22, 0.26].map { NSColor.white.withAlphaComponent($0).cgColor }
        glassRimHighlight.locations = [0.0, 0.35, 0.68, 1.0]
        glassRimHighlightMask.fillColor = nil
        glassRimHighlightMask.strokeColor = NSColor.white.cgColor
        glassRimHighlightMask.lineWidth = 1.0
        glassRimHighlight.mask = glassRimHighlightMask
        lens.layer?.addSublayer(glassRimHighlight)
        lens.layer?.addSublayer(notchRim.layer)

        content.wantsLayer = true
        content.layer?.masksToBounds = false
        // A mask on content itself would inherit its rising, scaled sublayers.
        // Leave the viewport in lens coordinates so the fade tracks the rim.
        motionViewport.wantsLayer = true
        motionViewport.addSubview(content)
        lens.addSubview(motionViewport)

        // A separate sibling stays pinned to the physical edge while
        // the title, buttons and list bounce underneath it.
        edgeShade.wantsLayer = true
        edgeShade.layer?.backgroundColor = NSColor.black.cgColor
        edgeFalloff.colors = [1.0, 1.0, 0.86, 0.42, 0.08, 0].map { NSColor.black.withAlphaComponent($0).cgColor }
        edgeFalloff.locations = [0, 0.11, 0.28, 0.53, 0.80, 1]
        edgeShade.layer?.mask = edgeFalloff
        edgeShade.isHidden = true
        lens.addSubview(edgeShade)

        // Shadow only, so the camera silhouette has no hard outline.
        cameraVeil.zPosition = 1
        cameraVeil.shadowColor = NSColor.black.cgColor
        cameraVeil.shadowOffset = .zero
        cameraVeil.shadowRadius = 3.5
        cameraVeil.shadowOpacity = 1
        cameraVeil.opacity = 0
        lens.layer?.addSublayer(cameraVeil)

        contentFalloff.colors = [1.0, 0.92, 0.5, 0.08, 0.0, 0.0].map { NSColor.white.withAlphaComponent($0).cgColor }
        contentFalloff.locations = [0.0, 0.19, 0.46, 0.73, 0.91, 1.0]

        // Outward concave glass shoulders placed ABOVE glassClip inside y=0..reach with an
        // oversized rim-free glass pane and horizontal inner feather so the vertical rim line
        // disappears cleanly at the top-left and top-right corners while lower edges stay native.
        shoulderClip.wantsLayer = true
        shoulderClip.layer?.masksToBounds = true
        shoulderClip.layer?.mask = shoulderMask
        shoulderInner.wantsLayer = true
        shoulderInner.layer?.masksToBounds = false
        shoulderFeather.startPoint = CGPoint(x: 0.0, y: 0.5)
        shoulderFeather.endPoint = CGPoint(x: 1.0, y: 0.5)
        shoulderFeather.colors = [1.0, 1.0, 0.0, 0.0, 1.0, 1.0].map { NSColor.white.withAlphaComponent($0).cgColor }
        shoulderInner.layer?.mask = shoulderFeather
        shoulderFadeWrap.wantsLayer = true
        shoulderFadeWrap.layer?.masksToBounds = false
        shoulderVerticalFade.startPoint = CGPoint(x: 0.5, y: 0.0)
        shoulderVerticalFade.endPoint = CGPoint(x: 0.5, y: 1.0)
        shoulderVerticalFade.colors = [1.0, 1.0, 0.72, 0.28, 0.0].map { NSColor.white.withAlphaComponent($0).cgColor }
        shoulderFadeWrap.layer?.mask = shoulderVerticalFade
        shoulderLens.wantsLayer = true
        shoulderLens.layer?.masksToBounds = true
        shoulderGlass.contentView = shoulderLens
        shoulderShade.startPoint = CGPoint(x: 0.5, y: 0)
        shoulderShade.endPoint = CGPoint(x: 0.5, y: 1)
        shoulderLens.layer?.addSublayer(shoulderShade)
        shoulderLens.layer?.addSublayer(shoulderPanelShade)
        shoulderCameraCore.type = .radial
        shoulderCameraCore.startPoint = CGPoint(x: 0.5, y: 0.0)
        shoulderCameraCore.endPoint = CGPoint(x: 1.0, y: 1.0)
        shoulderCameraCore.colors = coreColors
        shoulderCameraCore.locations = coreLocations
        shoulderLens.layer?.addSublayer(shoulderCameraCore)
        shoulderFadeWrap.addSubview(shoulderGlass)
        shoulderInner.addSubview(shoulderFadeWrap)
        shoulderClip.addSubview(shoulderInner)
        shoulderClip.isHidden = true
        addSubview(shoulderClip)

        // The resting silhouette softens into a radial falloff around the camera.
        // This is a separate layer so the native glass itself stays unfiltered.
        notchBlackout.wantsLayer = true
        notchBlackout.layer?.backgroundColor = ShelfBackdrop.capsuleColor
        notchBlackout.layer?.cornerCurve = .continuous
        notchBlackout.layer?.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        notchFeather.type = .radial
        notchFeather.startPoint = CGPoint(x: 0.5, y: 0)
        notchFeather.colors = [1.0, 1.0, 0.84, 0.45, 0.10, 0.0].map { NSColor.black.withAlphaComponent($0).cgColor }
        notchFeather.locations = [0, 0.38, 0.53, 0.69, 0.87, 1]
        notchBand.startPoint = CGPoint(x: 0.5, y: 0)
        notchBand.endPoint = CGPoint(x: 0.5, y: 1)
        notchBand.colors = [1.0, 0.9, 0.48, 0.12, 0.0].map { NSColor.black.withAlphaComponent($0).cgColor }
        notchBand.locations = [0, 0.22, 0.5, 0.78, 1]
        notchFeather.addSublayer(notchBand)
        notchBlackout.layer?.mask = notchFeather
        notchBlackout.alphaValue = 0
        notchBlackout.isHidden = true
        addSubview(notchBlackout)
        addSubview(notchCorners)

        filesBodyView.shelf = self
        for body in [filesBodyView, emptyView] as [NSView] {
            body.wantsLayer = true
            body.layer?.masksToBounds = false
            body.isHidden = true
            content.addSubview(body)
        }

        // Prepare both materials and the lower reflection before the first frame.
        applyShadePalette()
        glassSub = GlassAppearance.shared.$level
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.applyGlassAppearance()
            }

        placeLens()
        qualitySub = GlassAppearance.shared.$quality
            .combineLatest(GlassAppearance.shared.$lowTrayGlass)
            .dropFirst()
            .map { _ in () }
            .merge(with: NSWorkspace.shared.notificationCenter
                .publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification).map { _ in () })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshTrayMaterial() }

        wireChromeCallbacks()

        addTrackingArea(NSTrackingArea(rect: .zero,
            options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited, .enabledDuringMouseDrag],
            owner: self, userInfo: nil))
        setAccessibilityLabel("暂存盘")
    }

    private func wireChromeCallbacks() {
        chromeModel.onBack = { [weak self] in self?.owner?.browse(nil) }
        chromeModel.onCollect = { [weak self] in self?.owner?.collectPins() }
        chromeModel.onSelectTab = { [weak self] tab in
            guard let self, self.activeTab != tab else { return }
            self.onTabChange?(tab)
        }
        chromeModel.onClear = { [weak self] in
            guard let self else { return }
            if self.activeTab == .files {
                self.owner?.remove(Set(self.files.map(\.id)))
            } else {
                self.clipboardManager?.clearUnpinned()
            }
        }
        chromeModel.onClose = { [weak self] in
            self?.closeShelf()
        }
        chromeModel.onScreenshot = { [weak self] in
            guard let self else { return }
            ShelfTooltipPanel.shared.hide()
            self.closeShelf()
            self.onRequestScreenshot?()
        }
        chromeModel.onPerformAction = { [weak self] action in
            guard let self else { return }
            if self.materialAction(action) { return }
            let urls = self.targetURLsForProcessing()
            let fallback: NotchDrawerMode? = self.pinnedAIQuotaFallback
            if let mode = FileTypeDetector.drawerMode(for: action, urls: urls) {
                let next: NotchDrawerMode? = (self.activeDrawer == mode) ? fallback : mode
                self.onDrawerChange?(next)
                return
            }
            if let active = self.activeDrawer, active != .aiQuota {
                self.onDrawerChange?(fallback)
            }
            self.owner?.processor.perform(action: action, urls: urls)
        }
        chromeModel.onCopyResult = { [weak self] in
            self?.owner?.processor.copyLastResult()
        }
        chromeModel.onConvertImageFormat = { [weak self] target in
            guard let self else { return }
            let urls = self.targetURLsForProcessing()
            self.onDrawerChange?(self.pinnedAIQuotaFallback)
            self.owner?.processor.convertImages(urls: urls, to: target)
        }
        chromeModel.onCompressImages = { [weak self] preset, maxWidth, stripEXIF in
            guard let self else { return }
            let urls = self.targetURLsForProcessing()
            self.onDrawerChange?(self.pinnedAIQuotaFallback)
            self.owner?.processor.compressImages(urls: urls, preset: preset, maxWidth: maxWidth, stripEXIF: stripEXIF)
        }
        chromeModel.onConvertVideoFormat = { [weak self] target in
            guard let self else { return }
            let urls = self.targetURLsForProcessing()
            guard !urls.isEmpty else { return }
            self.onDrawerChange?(self.pinnedAIQuotaFallback)
            self.owner?.processor.convertVideos(urls: urls, to: target)
        }
        chromeModel.onCompressVideo = { [weak self] preset, mute in
            guard let self else { return }
            let urls = self.targetURLsForProcessing()
            guard !urls.isEmpty else { return }
            self.onDrawerChange?(self.pinnedAIQuotaFallback)
            self.owner?.processor.compressVideos(urls: urls, preset: preset, mute: mute)
        }
        chromeModel.onConvertAudioFormat = { [weak self] format in
            guard let self else { return }
            let urls = self.targetURLsForProcessing()
            guard !urls.isEmpty else { return }
            self.onDrawerChange?(self.pinnedAIQuotaFallback)
            self.owner?.processor.convertAudios(urls: urls, to: format)
        }
        chromeModel.onCreateArchive = { [weak self] format in
            guard let self else { return }
            let urls = self.targetURLsForProcessing()
            self.onDrawerChange?(self.pinnedAIQuotaFallback)
            self.owner?.processor.createArchive(urls: urls, format: format)
        }
        chromeModel.onCloseDrawer = { [weak self] in
            guard let self else { return }
            if self.activeDrawer == .aiQuota {
                self.onDrawerChange?(nil)
            } else {
                self.onDrawerChange?(self.pinnedAIQuotaFallback)
            }
        }
        chromeModel.onToggleAIQuotaDrawer = { [weak self] in
            guard let self else { return }
            let next: NotchDrawerMode? = (self.activeDrawer == .aiQuota) ? nil : .aiQuota
            self.onDrawerChange?(next)
        }
        chromeModel.onRefreshAIQuota = { [weak self] in
            self?.aiQuotaManager?.refreshNow()
        }
        chromeModel.onOpenAIQuotaSettings = { [weak self] in
            guard let self else { return }
            self.closeShelf()
            self.onOpenAIQuotaSettings?()
        }
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = superview?.convert(point, to: self) ?? point
        if !currentGlassRect.isEmpty && !currentGlassRect.contains(local) {
            return nil
        }
        let hit = super.hitTest(point)
        // The fading view can still be above the new tab in AppKit's hit order.
        // Never deliver a paste, file removal or other action to that old tab.
        if let hit, let outgoing = tabFade?.outgoing, hit === outgoing || hit.isDescendant(of: outgoing) {
            return self
        }
        return hit
    }

    // Keep the same hosts, scroll position and first responder when swapping materials.
    private func placeLens() {
        endOpeningPlate()
        if floating && !lightweight {
            if glass.contentView !== lens { glass.contentView = lens }
        } else if lens.superview !== glassClip {
            glass.contentView = nil
            glassClip.addSubview(lens)
        }
        glass.isHidden = lightweight
        glass.alphaValue = 1
        shoulderGlass.isHidden = lightweight
        panelShade.colors = lowTrayGlass && !floating ? ShelfBackdrop.notchPlateColors : ShelfBackdrop.externalColors(expansion: 1)
        lens.layer?.backgroundColor = lightweight ? NSColor.black.cgColor : nil
        lens.layer?.mask = lightweight ? flatMask : nil
        lens.layer?.masksToBounds = !lightweight
        // These layers stay off for the entire lightweight transition. In
        // particular, don't unhide and hide the notch shoulders each tick.
        if lightweight {
            lens.layer?.cornerRadius = 0
            glassClip.layer?.cornerRadius = 0
            glassClip.layer?.masksToBounds = false
            glassClip.layer?.mask = nil
            glassClip.alphaValue = 1
            glassClip.isHidden = false
            shoulderClip.isHidden = true
            cameraCore.isHidden = true
            notchBlackout.isHidden = true
            panelShade.opacity = lowTrayGlass ? 1 : 0
            shoulderPanelShade.opacity = 0
            panelShadowLayer.opacity = 0
            shade.opacity = 0
            glassRimThickness.opacity = 0
            glassRimHighlight.opacity = 0
            notchRim.layer.opacity = 0
            clearMotionEdges()
        }
        lastFlatPlate = nil
        lastShoulderGeom = nil
        lastRimKey = nil
    }

    private func refreshTrayMaterial() {
        let appearance = GlassAppearance.shared
        guard lightweight != appearance.lightweight || lowTrayGlass != appearance.usesLowTrayGlass ||
                opaqueBackdrop != appearance.flatControls else { return }
        lightweight = appearance.lightweight
        lowTrayGlass = appearance.usesLowTrayGlass
        reduceMotion = appearance.reduceMotion
        opaqueBackdrop = appearance.flatControls
        placeLens()
        applyGlassAppearance()
        // A material change must not finish or restart the current transition.
        if window?.isVisible == true { render() }
    }

    func stopAnimation() {
        endOpeningPlate()
        releaseSearchFocus(request: false)
        advanceTabFade(1)
        ShelfTooltipPanel.shared.hide()
        link?.invalidate()
        link = nil
        animationCompletion = nil
        morphCompletion = nil
        morphing = false
        settledPanelHeight = nil
        destination = 0
        progress = 0
        pose = Pose()
        updateFileMotion(.init())
        clearMotionEdges()
        clipboardState.motion.update(.init())
        content.layer?.sublayerTransform = CATransform3DIdentity
    }

    func expand() {
        morphing = false
        morphCompletion = nil
        settledPanelHeight = bounds.height
        animate(to: 1, completion: nil)
    }

    func retract(completion: @escaping () -> Void) {
        advanceTabFade(1)
        filesBodyView.cancelMarquee()
        ShelfTooltipPanel.shared.hide()
        if morphing {
            morphing = false
            morphCompletion = nil
            settledPanelHeight = currentRenderedHeight > 0 ? currentRenderedHeight + ShelfLayout.shadowPadBottom : bounds.height
        }
        animate(to: 0, completion: completion)
    }

    @MainActor
    private final class DisplayLinkProxy: NSObject {
        weak var owner: ShelfCanvas?
        init(owner: ShelfCanvas) { self.owner = owner }
        @objc func step() { owner?.tick() }
    }

    private func ensureDisplayLink() {
        if link == nil {
            let proxy = DisplayLinkProxy(owner: self)
            let display = displayLink(target: proxy, selector: #selector(DisplayLinkProxy.step))
            display.add(to: .main, forMode: .common)
            link = display
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            stopAnimation()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    private func finalizeExpandBeforeMorph() {
        endOpeningPlate()
        releaseSearchFocus(request: true)
        destination = 1
        progress = 1
        phase = 1
        pose = Pose(breadth: 1, depth: 1, reveal: 1, travel: 1)
        animationCompletion = nil
    }

    // On a fresh opening the contour is known up front. Give the compositor
    // the spring once, so it can advance even while AppKit lays out rows.
    // Reversals and resizes keep using the live pose for their starting point.
    private static let openDamping = 0.672
    private static let openFrequency = 8.36
    private func queueOpeningPlate() {
        guard smoothOpening, !reduceMotion, initialPose.travel == 0, window?.isVisible == true else { return }
        let first = flatMask.frame
        let margin = ShelfLayout.glassInset(floating: floating)
        let last = CGRect(x: margin, y: 0, width: bounds.width - 2 * margin,
                          height: bounds.height - ShelfLayout.shadowPadBottom - glassClip.frame.minY)
        var boxes = [NSValue](), centers = [NSValue](), radii = [NSNumber](), transforms = [NSValue]()
        let peak = Double.pi / (Self.openFrequency * sqrt(1 - Self.openDamping * Self.openDamping))
        let n = Int(ceil(duration * peak * 144))
        for i in 0...n {
            let sample = surface(at: peak * Double(i) / Double(n))
            let depth = sample.depth
            let height = first.height + depth * (last.height - first.height)
            let width = first.width + depth * (last.width - first.width)
            let x = first.midX + depth * (last.midX - first.midX)
            transforms.append(NSValue(caTransform3D: motionTransform(sample, width: width, center: x)))
            boxes.append(NSValue(rect: CGRect(x: 0, y: 0, width: width, height: height)))
            centers.append(NSValue(point: CGPoint(x: x, y: height * 0.5)))
            radii.append(NSNumber(value: Double(trayRadius(height: height + glassClip.frame.minY, depth: depth))))
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        scheduledPlate = last
        if lowTrayGlass {
            lens.layer?.mask = nil
            glassClip.layer?.mask = flatMask
            glass.frame = last
            glass.cornerRadius = trayRadius(height: last.height + glassClip.frame.minY, depth: 1)
            // A single mask clips both the glass and its gradient. Resizing
            // either one per callback would leave a bright band on late frames.
            let height = last.height + glassClip.frame.minY
            panelShade.frame = CGRect(x: 0, y: -glassClip.frame.minY, width: bounds.width, height: height)
            panelShade.locations = ShelfBackdrop.locations(height: height, notchPlate: !floating)
            // The compositor drives the clip between callbacks. Keep the rim
            // on the glass it belongs to so a late tick cannot draw a second
            // outline inside the moving edge.
            notchRim.layout(in: last, visibleHeight: height, radius: glass.cornerRadius,
                            scale: window?.backingScaleFactor ?? 2)
        }
        func track(_ key: String, _ values: [Any]) -> CAKeyframeAnimation {
            let animation = CAKeyframeAnimation(keyPath: key)
            animation.values = values
            animation.duration = duration * peak
            return animation
        }
        let contour = CAAnimationGroup()
        contour.animations = [track("position", centers), track("bounds", boxes), track("cornerRadius", radii)]
        contour.duration = duration * peak
        contour.fillMode = .forwards
        contour.isRemovedOnCompletion = false
        flatMask.add(contour, forKey: "opening")
        // Animate the visual scale without rerasterizing AppKit's text and
        // thumbnail backing layers on each change of the model transform.
        content.layer?.add(track("sublayerTransform", transforms), forKey: "opening")
        CATransaction.commit()
        CATransaction.flush()
    }

    private func endOpeningPlate() {
        guard scheduledPlate != nil else { return }
        scheduledPlate = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        flatMask.removeAnimation(forKey: "opening")
        content.layer?.removeAnimation(forKey: "opening")
        if glassClip.layer?.mask === flatMask {
            glassClip.layer?.mask = nil
            lens.layer?.mask = flatMask
            glass.frame = flatMask.frame
            glass.cornerRadius = flatMask.cornerRadius
            lastFlatPlate = nil
            lastRimKey = nil
        }
        CATransaction.commit()
    }

    private func animate(to target: CGFloat, completion: (() -> Void)?) {
        endOpeningPlate()
        animationCompletion = completion
        origin = progress
        initialPose = pose
        phase = 0
        closeDelay = 0
        destination = target
        reduceMotion = GlassAppearance.shared.reduceMotion
        smoothOpening = lightweight && target == 1
        // Both tiers settle in 20 reference frames (29.97 Hz). Stagger
        // individual elements within that clock, never after it.
        let notchInterval = 1001.0 / 30_000
        let opening = 20 * notchInterval
        let closing = 9 * notchInterval
        let remaining = abs(target - pose.travel)
        duration = reduceMotion ? 0.095 : (target == 1 ? opening : closing) * (0.52 + 0.48 * remaining)
        if origin == target {
            progress = target
            phase = 1
            render()
            finish()
            return
        }
        render()
        if origin == 0 && target == 1 {
            // A shortcut can bypass the pointer dwell. Resolve the initial
            // SwiftUI layout before advancing the animation clock.
            if activeTab == .clipboard { clipboardHost?.layoutSubtreeIfNeeded() }
            else { actionBarHost?.layoutSubtreeIfNeeded() }
            headerHost?.layoutSubtreeIfNeeded()
            // Submit the resting frame before starting the clock. This is
            // only needed at first presentation, never on a mid-flight turn.
            window?.displayIfNeeded()
            CATransaction.flush()
        }
        queueOpeningPlate()
        start = CACurrentMediaTime()
        ensureDisplayLink()
    }

    private func beginMorph() {
        ensureDisplayLink()
        render()
    }

    private func finishMorph() {
        advanceTabFade(1)
        morphing = false
        settledPanelHeight = morphToHeight
        render()
        let completion = morphCompletion
        morphCompletion = nil
        if animationCompletion == nil {
            link?.invalidate()
            link = nil
        }
        completion?()
    }

    @objc private func tick() {
        let now = CACurrentMediaTime()
        if morphing {
            let elapsed = (now - morphStart) / morphDuration
            advanceTabFade(elapsed / 0.72)
            if elapsed >= 1 {
                finishMorph()
            } else {
                render()
            }
            return
        }
        // The first commit can miss a refresh while AppKit creates the
        // window. Never spend a quarter of the entrance on an unseen frame.
        if phase == 0 && !reduceMotion,
           origin == 0 && destination == 1, let interval = link?.duration, interval > 0 {
            start = max(start, now - interval)
        }
        // Sample both tiers for the same presentation deadline. Sampling
        // the quality tier at callback time puts it a refresh behind.
        var time = now - start
        if destination == 1, !reduceMotion, let link, link.duration > 0, link.targetTimestamp > start {
            let presentation = link.targetTimestamp - start
            // The pre-scheduled plate limits jumps after a delayed frame.
            // Live glass can miss consecutive ticks and must catch up.
            time = smoothOpening ? min(presentation, phase * duration + 1.25 * link.duration)
                                 : max(time, presentation)
        }
        let elapsed = animationElapsed(time, interval: link?.duration ?? 0) / duration
        phase = min(elapsed, 1)
        progress = origin + (destination - origin) * phase
        render()
        if elapsed >= 1 { finish() }
    }

    private func animationElapsed(_ elapsed: CFTimeInterval, interval: CFTimeInterval) -> CFTimeInterval {
        guard floating, compactExtension > 0, destination == 0, !reduceMotion else { return elapsed }
        // Don't jump across the fast part of the spring after a missed
        // refresh. Limit the total extension so a busy display still settles.
        let maxStep = max(0.020, min(1.0 / 30, 1.5 * interval))
        let next = phase * duration + maxStep
        closeDelay = min(duration / 4, max(closeDelay, elapsed - next))
        return elapsed - closeDelay
    }

    private func finish() {
        endOpeningPlate()
        releaseSearchFocus(request: destination == 1)
        if !morphing {
            link?.invalidate()
            link = nil
        }
        let callback = animationCompletion
        animationCompletion = nil
        callback?()
    }

    private func smooth(_ x: CGFloat) -> CGFloat {
        let t = min(1, max(0, x))
        return t * t * (3 - 2 * t)
    }

    // Normalized damped spring, with exact endpoints for the window handoff.
    private func springCurve(_ t: CGFloat, zeta: Double = 0.84, omega: Double = 15, stopAtPeak: Bool = false) -> CGFloat {
        let u = Double(min(1, max(0, t)))
        if u <= 0 { return 0 }
        if u >= 1 { return 1 }
        if reduceMotion { return smooth(CGFloat(u)) }
        let wd = omega * sqrt(1 - zeta * zeta)
        func raw(_ x: Double) -> Double {
            1.0 - exp(-zeta * omega * x) * (cos(wd * x) + (zeta / sqrt(1 - zeta * zeta)) * sin(wd * x))
        }
        let end = stopAtPeak ? min(1, Double.pi / wd) : 1
        if u >= end { return 1 }
        let norm = raw(end)
        return CGFloat(raw(u) / norm)
    }

    // Width and height track the same measured displacement. The content
    // contracts around the camera, independent of the number of quota rings.
    private func notchScale(_ travel: CGFloat) -> CGFloat {
        0.34 + 0.66 * travel
    }

    // The silhouette, header and content groups share one reversible timeline
    // on both screens, including drag previews and populated file shelves.
    private func surface(at t: CGFloat) -> Pose {
        if reduceMotion { return Pose(breadth: 1, depth: 1, reveal: 1, travel: 1) }
        let from = initialPose
        let entering = destination == 1
        let fresh = entering && from.travel == 0
        if !fresh && t == 0 { return from }
        if t >= 1 { return Pose(breadth: destination, depth: destination, reveal: destination, travel: destination) }
        // Stop at the exact size of the resting tray. A clipped spring
        // would hit full width abruptly and then shrink a second time.
        var step = entering ? springCurve(t, zeta: Self.openDamping, omega: Self.openFrequency, stopAtPeak: smoothOpening)
                            : springCurve(t, zeta: 0.968, omega: 5.59)
        if fresh && smoothOpening {
            // A badge can be asymmetric. Use the farther edge so at 200 ms
            // only about 8 pt remain on either screen.
            let halfWidth = bounds.width / 2 - ShelfLayout.glassInset(floating: floating)
            let reach = max(1, halfWidth - neck / 2 - min(compactLeft, compactRight))
            step = 1 - TrayEntrance.remaining(1 - step, distance: reach, reference: 52) / reach
        }
        let travel = from.travel + (destination - from.travel) * step
        var next = Pose(breadth: travel, depth: travel, travel: travel)
        // Focus is timed separately from the contour. At the first full
        // width the title is already sharp, but the list is still arriving.
        let visibility: CGFloat
        if fresh {
            visibility = smooth(t / 0.415)
        } else {
            visibility = entering ? TrayEntrance.fade(t, start: 0.075, duration: 0.34) : smooth(t / 0.68)
        }
        next.reveal = from.reveal + (destination - from.reveal) * visibility
        // When reversing, continue from each group's visible position and
        // opacity. Never replay a delayed entrance on a partially open panel.
        if !fresh {
            let residual = 1 - step
            next.lift = from.lift * residual
            let last = from.clipboard
            let fade = entering ? 1 - visibility : 1
            next.clipboard = .init(search: last.search * residual,
                                   rows: last.rows * residual,
                                   footer: last.footer * residual,
                                   searchOpacity: 1 - (1 - last.searchOpacity) * fade,
                                   rowsOpacity: 1 - (1 - last.rowsOpacity) * fade,
                                   footerOpacity: 1 - (1 - last.footerOpacity) * fade,
                                   phase: last.phase,
                                   weight: last.weight * max(0, residual),
                                   retreat: last.retreat * max(0, residual),
                                   lightweight: last.lightweight)
            if !entering {
                next.clipboard.retreat = last.retreat + (1 - last.retreat) * t
            }
            if next.reveal == 0 { next.clipboard = .init() }
            return next
        }
        func rise(_ distance: CGFloat, delay: CGFloat, damping: Double, frequency: Double) -> CGFloat {
            let local = (t - delay) / (1 - delay)
            let remaining = 1 - springCurve(local, zeta: damping, omega: frequency)
            return smoothOpening
                ? TrayEntrance.remaining(remaining, distance: distance, reference: 20)
                : distance * remaining
        }
        // Keep a little rebound in the header without driving the central
        // search controls or file targets into the physical camera.
        let gap = ShelfLayout.bodyTop(cameraHeight: cameraHeight)
        let scale = notchScale(travel)
        func easeAtEdge(_ displacement: CGFloat, room: CGFloat) -> CGFloat {
            guard displacement < 0 else { return displacement }
            return room > 0 ? room * tanh(displacement / room) : 0
        }
        // Budget the rebound from the *scaled* top inset, leaving room
        // for the independent button spring and a clear screen margin.
        let inset = (ShelfLayout.headerControlsHeight - ShelfLayout.compactControl * scale) / 2
        let header = rise(60, delay: 0.08, damping: 0.685, frequency: 10.5)
        next.lift = easeAtEdge(header, room: inset - 2.6)
        // The common transform already includes the title's rise. Convert
        // the remaining screen displacement back to local SwiftUI points.
        let search = easeAtEdge(rise(70, delay: 0.125, damping: 0.51, frequency: 8.1), room: gap - 3)
        // The earlier fade exposes more of the list's initial movement.
        // Reduce its shared travel before adding the individual row offsets.
        let rows = rise(72, delay: 0.145, damping: 0.62, frequency: 7.45)
        let footer = rise(110, delay: 0.25, damping: 0.60, frequency: 6.8)
        next.clipboard = .init(search: (search - next.lift) / scale,
                               rows: (rows - next.lift) / scale,
                               footer: (footer - next.lift) / scale,
                               searchOpacity: TrayEntrance.textFade(t, end: 0.43),
                               rowsOpacity: TrayEntrance.textFade(t, end: smoothOpening ? 0.342 : 0.387),
                               footerOpacity: TrayEntrance.textFade(t, end: 0.66),
                               phase: t, weight: 1, lightweight: smoothOpening)
        return next
    }

    private func updateGlassRimCutout(width: CGFloat, height: CGFloat, extra: CGFloat, reach: CGFloat) {
        let trim = ShoulderJoin.trim
        let joinY = extra + reach
        let bevel: CGFloat = min(2.5, reach * 0.4)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: trim, y: 0))
        path.addLine(to: CGPoint(x: width - trim, y: 0))
        path.addLine(to: CGPoint(x: width - trim, y: joinY - bevel))
        path.addLine(to: CGPoint(x: width, y: joinY))
        path.addLine(to: CGPoint(x: width, y: height + extra))
        path.addLine(to: CGPoint(x: 0, y: height + extra))
        path.addLine(to: CGPoint(x: 0, y: joinY))
        path.addLine(to: CGPoint(x: trim, y: joinY - bevel))
        path.closeSubpath()
        glassRimCutout.frame = CGRect(x: 0, y: 0, width: width, height: height + extra)
        glassRimCutout.path = path
    }

    private func updateShoulderMask(totalWidth: CGFloat, extra: CGFloat, reach: CGFloat, fadeSpan: CGFloat) {
        shoulderMask.frame = CGRect(x: 0, y: 0, width: totalWidth, height: extra + reach + fadeSpan)
        shoulderMask.path = ShelfNotchCorners.outline(totalWidth: totalWidth, extra: extra, reach: reach,
                                                     fadeSpan: fadeSpan, overlap: ShoulderJoin.overlap)
    }

    private func setEdgeFade(_ amount: CGFloat, frame: CGRect) {
        guard !lightweight, amount > 0 else {
            if !edgeShade.isHidden {
                edgeShade.isHidden = true
                headerHost?.contentFilters = []
            }
            return
        }
        edgeShade.frame = frame
        edgeFalloff.frame = edgeShade.bounds
        edgeShade.isHidden = false
        edgeShade.alphaValue = amount
        // At the crest only the controls crossing the bezel soften again.
        let blur = CIFilter.gaussianBlur()
        blur.radius = Float(0.56 * amount)
        headerHost?.contentFilters = [blur]
    }

    private func clearMotionEdges() {
        setEdgeFade(0, frame: .zero)
        cameraVeil.opacity = 0
        if motionViewport.layer?.mask === contentFalloff { motionViewport.layer?.mask = nil }
    }

    private func updateMotionEdges(extra: CGFloat, factor: CGFloat) {
        let rect = currentGlassRect
        // Reach solid black before a rising pill can touch the first screen pixel.
        let top = (ShelfLayout.headerControlsHeight - ShelfLayout.compactControl * factor) / 2 + pose.lift
        let clearance: CGFloat = 1.5
        let edge = floating ? 0 : smooth((clearance - top) / max(1, clearance - 1))
        setEdgeFade(edge, frame: CGRect(x: 0, y: extra, width: rect.width, height: min(cameraHeight * 0.48, 18)))

        // The lens shifts with the asymmetric wings. Keep the hardware cutout
        // in screen coordinates, including when a transition is reversed.
        let contraction = smooth((1 - pose.travel) / 0.22)
        cameraVeil.opacity = floating ? 0 : Float(contraction)
        if cameraVeil.opacity > 0 {
            let frame = CGRect(x: bounds.midX - rect.minX - neck / 2, y: extra, width: neck, height: cameraHeight)
            // Feather further into the shrinking button strip as it nears
            // the camera. Keep the occlusion itself locked to the hardware.
            let feather = smooth(pose.clipboard.retreat / 0.24)
            let softness = 3.5 + 10 * feather
            if cameraVeil.bounds.size != frame.size || cameraVeil.shadowRadius != softness {
                cameraVeil.shadowRadius = softness
                let outline = CGRect(origin: .zero, size: frame.size)
                    .insetBy(dx: -9 - 33 * feather, dy: -7 - 8 * feather)
                cameraVeil.shadowPath = CGPath(roundedRect: outline, cornerWidth: 18, cornerHeight: 18, transform: nil)
            }
            cameraVeil.frame = frame
        }

        // Only the moving controls fade. The lower reflection and native
        // lens remain sharp. The list has a separate stationary fade.
        let span = min(rect.height, 10 + 18 * max(contraction, smooth(abs(pose.clipboard.footer) / 24)))
        contentFalloff.frame = CGRect(x: 0, y: extra, width: rect.width, height: rect.height)
        contentFalloff.startPoint = CGPoint(x: 0.5, y: 1 - span / rect.height)
        contentFalloff.endPoint = CGPoint(x: 0.5, y: 1)
        if motionViewport.layer?.mask !== contentFalloff { motionViewport.layer?.mask = contentFalloff }
    }

    // The glass is a sibling behind the fixed list, never a parent of its rows.
    // Use the current depth in both directions, including a mid-close reversal.
    private func renderLowTrayGlass(depth: CGFloat, extra: CGFloat, height: CGFloat, rimKey: RimKey) {
        let amount = smooth((depth - 0.40) / 0.54)
        // Remove the bottom reflection and shadow before the black capsule
        // takes over, including when the user reverses mid-transition.
        notchRim.layer.opacity = Float(0.52 * smooth((depth - 0.68) / 0.32))
        panelShadowLayer.opacity = Float(smooth((depth - 0.56) / 0.44))
        let hidden = amount == 0
        if glass.isHidden != hidden || glass.alphaValue != amount {
            glass.isHidden = hidden
            lens.layer?.backgroundColor = NSColor.black.withAlphaComponent(1 - amount).cgColor
            glass.alphaValue = amount
        }
        guard amount > 0 else { return }
        if scheduledPlate == nil {
            glass.frame = flatMask.frame
            glass.cornerRadius = flatMask.cornerRadius
        }
        panelShadowLayer.frame = flatMask.frame.offsetBy(dx: 0, dy: -extra)
        if lastRimKey != rimKey || notchRim.layer.frame.minX != flatMask.frame.minX {
            lastRimKey = rimKey
            let radius = flatMask.cornerRadius
            panelShadowLayer.shadowPath = CGPath(roundedRect: panelShadowLayer.bounds, cornerWidth: radius,
                                                 cornerHeight: radius, transform: nil)
            if scheduledPlate == nil {
                notchRim.layout(in: flatMask.frame, visibleHeight: height, radius: radius, scale: rimKey.scale)
            }
        }
        guard scheduledPlate == nil else { return }
        if panelShade.frame.height != height || panelShade.locations == nil {
            panelShade.locations = ShelfBackdrop.locations(height: height, notchPlate: !floating)
        }
        panelShade.frame = CGRect(x: 0, y: extra, width: bounds.width, height: height)
    }

    private func motionTransform(_ pose: Pose, width: CGFloat, center: CGFloat) -> CATransform3D {
        // On a narrow capsule the old camera-based minimum scale made
        // both ends of the toolbar reach the rounded clip before it opened.
        let padding = edgeInset - ShelfLayout.glassInset(floating: floating)
        let maxScale = max(0, width - 2 * padding) / max(1, bounds.width - 2 * edgeInset)
        let proposed = notchScale(pose.travel)
        let factor = floating || lightweight ? min(proposed, maxScale) : proposed
        let dx = center - bounds.midX * factor
        // The search field and file buttons scale below the camera.
        // Shrinking about the header centre sends them through the bezel.
        let rise = ShelfLayout.headerControlsHeight * 0.5 * (1 - factor) + pose.lift
        let dy = floating ? rise : max(rise, cameraHeight * (1 - factor))
        return CATransform3DMakeAffineTransform(
            CGAffineTransform(a: factor, b: 0, c: 0, d: factor, tx: dx, ty: dy))
    }

    private func trayRadius(height: CGFloat, depth: CGFloat) -> CGFloat {
        let roundness = max(0, 4 * depth * (1 - depth))
        return min(height / 2, 13 + 13 * depth + 22 * roundness)
    }

    private func render() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if !morphing {
            pose = surface(at: phase)
        }
        let breadth = morphing ? 1.0 : pose.breadth
        let depth = morphing ? 1.0 : pose.depth
        let finalWidth = bounds.width - 2 * ShelfLayout.glassInset(floating: floating)
        let left = compactLeft * (1 - breadth)
        let right = compactRight * (1 - breadth)
        let proposedWidth = neck + (finalWidth - neck) * breadth + left + right
        let proposedX = (bounds.width - proposedWidth + (right - left)) / 2
        let scale = window?.backingScaleFactor ?? 2
        func aligned(_ point: CGFloat) -> CGFloat { (point * scale).rounded() / scale }
        let bodyMinX = floating ? proposedX : aligned(proposedX)
        let width = floating ? proposedWidth : aligned(proposedX + proposedWidth) - bodyMinX
        let initial: CGFloat = floating ? (compactExtension > 0 ? compactExtension : 32) : cameraHeight + compactExtension
        let height: CGFloat
        if morphing {
            let t = CGFloat((CACurrentMediaTime() - morphStart) / morphDuration)
            let eased: CGFloat
            if morphToHeight < morphFromHeight {
                // Zero-overshoot ease-out on collapse to avoid downward bounce-back.
                let u = min(1, max(0, t))
                eased = 1 - pow(1 - u, 3)
            } else {
                eased = springCurve(t)
            }
            let totalH = morphFromHeight + (morphToHeight - morphFromHeight) * eased
            // AppKit aligns the glass content view to backing pixels. Match it so
            // the flipped content origin stays still throughout the height change.
            height = max(1, aligned(totalH - ShelfLayout.shadowPadBottom))
        } else {
            let targetTotal = settledPanelHeight ?? bounds.height
            let proposed = initial + (targetTotal - ShelfLayout.shadowPadBottom - initial) * depth
            // Match AppKit's backing-pixel height. A fractional flipped lens
            // can otherwise expose the desktop along the first screen row.
            height = max(1, floating ? proposed : aligned(min(proposed, targetTotal - 4)))
        }
        currentRenderedHeight = height
        // The lower corners round out during the transition. Keep both end
        // radii and the separate concave top shoulders exactly as before.
        let r = trayRadius(height: height, depth: depth)
        let extra: CGFloat = floating ? 0 : 60
        let rect = NSRect(x: bodyMinX, y: -extra, width: width, height: height + extra)
        currentGlassRect = NSRect(x: bodyMinX, y: 0, width: width, height: height)
        let overlapsBadge = floating && compactExtension > 0
        // NSGlassEffectView draws a rim independently of our highlight layers.
        // Ease that rim past the clip, keeping the controls in panel coordinates.
        let coverage = overlapsBadge ? smooth((cbrt(max(0, depth)) - 0.10) / 0.72) : 1
        let outset = lightweight ? 0 : ShelfBackdrop.capsuleGlassOutset * (1 - coverage)
        // Keep the native rows at a stable size and origin during a flat
        // transition. Only the rounded mask and the content transform move.
        let viewport = lightweight
            ? NSRect(x: 0, y: -extra, width: bounds.width, height: bounds.height + extra)
            : rect
        if let plate = scheduledPlate, morphing || depth >= 1 || plate.width != finalWidth ||
            plate.height != (settledPanelHeight ?? bounds.height) - ShelfLayout.shadowPadBottom + extra {
            endOpeningPlate()
        }
        if glassClip.frame != viewport { glassClip.frame = viewport }
        let rimKey = RimKey(scale: scale, width: width, height: height + extra, r: r)
        if lightweight {
            // The silhouette settles before the last cards do. The content,
            // badge handoff and hit testing below keep their own clocks.
            let plate = FlatPlate(viewport: viewport, rect: rect, scale: scale, depth: depth)
            if lastFlatPlate != plate {
                lastFlatPlate = plate
                if lens.frame != glassClip.bounds { lens.frame = glassClip.bounds }
                flatMask.frame = rect.offsetBy(dx: 0, dy: extra)
                flatMask.cornerRadius = r
                if lowTrayGlass { renderLowTrayGlass(depth: depth, extra: extra, height: height, rimKey: rimKey) }
                notchCorners.place(around: currentGlassRect, reach: floating ? 0 : min(bodyMinX, ShelfNotchCorners.restingReach))
            }
        } else {
            glassClip.layer?.cornerRadius = r
            glassClip.layer?.masksToBounds = outset > 0
            panelShadowLayer.frame = rect
            glass.frame = glassClip.bounds.insetBy(dx: -outset, dy: -outset)
            glass.cornerRadius = r + outset
            lens.frame = glass.bounds
            lens.layer?.cornerRadius = glass.cornerRadius
            shade.frame = CGRect(x: 0, y: extra, width: width, height: height)
            panelShade.frame = floating ? lens.bounds : shade.frame
            if floating && !opaqueBackdrop {
                // Only a file drag returns to the translucent drop hint. Keep
                // the tray dark on its way to the black resting capsule.
                panelShade.colors = ShelfBackdrop.externalColors(expansion: overlapsBadge ? 1 : smooth(depth / 0.77))
            }
            panelShade.opacity = opaqueBackdrop ? 0 : (floating && !overlapsBadge ? Float(smooth(depth / 0.45)) : 1)
            shoulderPanelShade.opacity = floating ? 0 : panelShade.opacity
        }
        if !lightweight && lastRimKey != rimKey {
            if lastRimKey?.height != rimKey.height {
                let locations = ShelfBackdrop.locations(height: height)
                panelShade.locations = locations
                shoulderPanelShade.locations = locations
            }
            lastRimKey = rimKey
            panelShadowLayer.shadowPath = CGPath(roundedRect: CGRect(origin: .zero, size: rect.size),
                                                 cornerWidth: r, cornerHeight: r, transform: nil)
            // Span rim layers across full lens.bounds so top rounded corners remain offscreen (-60pt),
            // preventing any faint inward top-corner arc above the header controls.
            let rimBounds = lens.bounds
            if !floating {
                notchRim.layout(in: rimBounds, visibleHeight: height, radius: r, scale: scale)
            }
            let totalH = max(1, height + extra)
            let fadeStart = min(0.85, (extra + max(28, height * 0.30)) / totalH)
            let fadeMid = min(0.96, (extra + max(72, height * 0.65)) / totalH)
            glassRimThickness.frame = rimBounds
            glassRimThickness.locations = [0.0, NSNumber(value: fadeStart), NSNumber(value: fadeMid), 1.0]
            glassRimThicknessMask.frame = rimBounds
            glassRimThicknessMask.path = CGPath(roundedRect: rimBounds.insetBy(dx: 0.375, dy: 0.375),
                                                cornerWidth: max(0, r - 0.375), cornerHeight: max(0, r - 0.375), transform: nil)
            glassRimHighlight.frame = rimBounds
            glassRimHighlight.locations = [0.0, NSNumber(value: fadeStart), NSNumber(value: fadeMid), 1.0]
            glassRimHighlightMask.frame = rimBounds
            glassRimHighlightMask.path = CGPath(roundedRect: rimBounds.insetBy(dx: 1.0, dy: 1.0),
                                                cornerWidth: max(0, r - 1.0), cornerHeight: max(0, r - 1.0), transform: nil)
        }
        let travel = morphing ? 1 : pose.travel
        let material = smooth((travel - 0.075) / 0.28)
        if !lightweight {
            let chromeFade = Float(smooth((travel - 0.21) / 0.55))
            panelShadowLayer.opacity = chromeFade
            shade.opacity = floating ? 0 : 1
            let rimAlpha: Float = opaqueBackdrop ? 0 : chromeFade
            glassRimThickness.opacity = rimAlpha
            glassRimHighlight.opacity = rimAlpha
            notchRim.layer.opacity = floating ? 0 : rimAlpha
            glassClip.alphaValue = floating ? 1 : material
            shoulderClip.isHidden = floating || material <= 0.001
            cameraCore.isHidden = floating
        }
        // Finish the external transition on a solid silhouette before the
        // window loses focus. The caption sits above it in the badge window.
        let blackout: CGFloat
        if overlapsBadge {
            blackout = 1 - smooth((depth - 0.08) / 0.46)
        } else if floating {
            blackout = opaqueBackdrop ? 0 : 0.67 * (1 - smooth(depth / 0.45))
        } else {
            blackout = 1 - smooth((travel - 0.075) / 0.39)
        }
        let solidCapsule = overlapsBadge && blackout == 1
        if !lightweight {
            glassClip.isHidden = solidCapsule
            notchBlackout.isHidden = blackout <= 0.001
        }
        if !notchBlackout.isHidden {
            notchBlackout.frame = currentGlassRect
            notchBlackout.layer?.cornerRadius = r
            if overlapsBadge {
                notchBlackout.layer?.mask = nil
            } else {
                if notchBlackout.layer?.mask !== notchFeather { notchBlackout.layer?.mask = notchFeather }
                notchFeather.frame = notchBlackout.bounds
                // Spread sideways from the sensor; cap the vertical reach on tall lists.
                let falloff = min(1, 0.28 + 1.6 * cameraHeight / max(1, height))
                notchFeather.endPoint = CGPoint(x: 1.09, y: falloff)
                // Keep the black shoulders attached to the top edge as the center softens.
                notchBand.frame = CGRect(x: 0, y: 0, width: width,
                                         height: cameraHeight + (height - cameraHeight) * 0.23)
                notchFeather.backgroundColor = NSColor.black.withAlphaComponent(1 - smooth((travel - 0.025) / 0.54)).cgColor
            }
            notchBlackout.alphaValue = blackout
        }
        let hasNotchBadge = !floating && (compactLeft > 0 || compactRight > 0)
        if let nCaption = notchCaption {
            nCaption.isHidden = !hasNotchBadge
            if hasNotchBadge {
                nCaption.setFrameOrigin(NSPoint(x: ((bounds.width - neck) / 2 - compactLeft).rounded(), y: 0))
                nCaption.setNotchExpansion(travel)
                nCaption.alphaValue = travel < NotchIndicatorMotion.end ? 1 : 0
            }
        }
        let shoulderFade = material
        if !lightweight && floating {
            notchCorners.isHidden = true
            glassClip.layer?.mask = nil
        } else if !lightweight {
            // Open the outer shoulders slightly without uncovering the camera.
            let wings = CGFloat(panelShade.opacity) * depth
            let radiusX = max(neck * (1.95 - 0.42 * wings), width * (0.74 - 0.19 * wings))
            // Extend black behind the lagging rows before the lens closes.
            // Keep the lower highlight independent of this radial falloff.
            let darkening = smooth((pose.clipboard.retreat - 0.10) / 0.31)
            let dome = min(height * 0.94, max(cameraHeight * 3.85, height * 0.50))
            let radiusY = dome * (1 + 0.68 * darkening) + compactExtension * (1 - breadth)
            cameraCore.frame = CGRect(x: width / 2 - radiusX, y: extra, width: radiusX * 2, height: radiusY)
            // Smooth black top bezel fading down into clear Liquid Glass, paired with radial dome.
            let topBand = min(0.44, (cameraHeight * 1.02) / max(1, height))
            shade.locations = [0, NSNumber(value: topBand * 0.45), NSNumber(value: topBand),
                               NSNumber(value: topBand * 1.45), 1.0]

            let extent = ShelfNotchCorners.restingReach + 4 * breadth
            let reach = min(max(0, bodyMinX), aligned(extent * (hasNotchBadge ? 1 : shoulderFade)))
            notchCorners.place(around: currentGlassRect, reach: hasNotchBadge ? reach : 0,
                               opacity: 1 - shoulderFade)
            let rimFadeSpan = min(110, max(0, height - reach - r))
            let sHeight = extra + reach + rimFadeSpan
            let sGeom = ShoulderGeom(scale: scale, bodyMinX: bodyMinX, width: width, height: height, reach: reach, sHeight: sHeight)
            shoulderClip.alphaValue = shoulderFade
            if lastShoulderGeom != sGeom {
                if lastShoulderGeom?.scale != scale {
                    glassRimCutout.contentsScale = scale
                    shoulderMask.contentsScale = scale
                    shoulderFeather.contentsScale = scale
                }
                lastShoulderGeom = sGeom
                updateGlassRimCutout(width: width, height: height, extra: extra, reach: reach)
                glassClip.layer?.mask = glassRimCutout
                let sRect = NSRect(x: bodyMinX - reach, y: -extra, width: width + reach * 2, height: sHeight)
                shoulderClip.frame = sRect
                shoulderInner.frame = shoulderClip.bounds
                shoulderFeather.frame = shoulderInner.bounds
                let w = max(1, sRect.width)
                let solid = min(0.45, (reach + ShoulderJoin.solid) / w)
                let fade = min(0.49, (reach + ShoulderJoin.overlap) / w)
                shoulderFeather.locations = [0, NSNumber(value: solid), NSNumber(value: fade),
                                             NSNumber(value: 1 - fade), NSNumber(value: 1 - solid), 1]
                shoulderFadeWrap.frame = shoulderInner.bounds
                shoulderVerticalFade.frame = shoulderFadeWrap.bounds
                let holdY = min(sHeight, extra + reach + min(18, rimFadeSpan * 0.28))
                let t1 = holdY / max(1, sHeight)
                let t2 = min(1.0, (holdY + (sHeight - holdY) * 0.35) / max(1, sHeight))
                let t3 = min(1.0, (holdY + (sHeight - holdY) * 0.72) / max(1, sHeight))
                shoulderVerticalFade.locations = [0.0, NSNumber(value: t1), NSNumber(value: t2), NSNumber(value: t3), 1.0]
                shoulderGlass.frame = shoulderFadeWrap.bounds.insetBy(dx: -24, dy: -24)
                shoulderLens.frame = shoulderGlass.bounds
                shoulderShade.frame = CGRect(x: 24, y: extra + 24, width: sRect.width, height: height)
                shoulderPanelShade.frame = shoulderShade.frame
                shoulderShade.locations = shade.locations
                shoulderShade.opacity = shade.opacity
                updateShoulderMask(totalWidth: sRect.width, extra: extra, reach: reach, fadeSpan: rimFadeSpan)
            }
            // The camera falloff also changes during a tab fade at constant size.
            shoulderCameraCore.frame = cameraCore.frame.offsetBy(dx: 24 + reach, dy: 24)
        }
        let reveal = morphing ? 1.0 : pose.reveal
        content.alphaValue = reveal
        let motionFrame = glassClip.bounds.offsetBy(dx: outset, dy: outset)
        if motionViewport.frame != motionFrame { motionViewport.frame = motionFrame }
        let contentFrame = bounds.offsetBy(dx: -viewport.minX, dy: extra)
        if content.frame != contentFrame { content.frame = contentFrame }
        if !floating, let headerHost {
            // Anchor the tabs to the screen, not the changing centre of the
            // tray. Wait until both wings can fit their full-size controls.
            // The same clearance drives the fade on a mid-flight reversal.
            if headerHost.frame.origin != contentFrame.origin {
                headerHost.setFrameOrigin(contentFrame.origin)
            }
            let room = edgeInset - max(currentGlassRect.minX, bounds.width - currentGlassRect.maxX)
            let margin = edgeInset - ShelfLayout.glassInset(floating: false)
            headerHost.alphaValue = reveal * smooth((room - 1) / (margin - 1))
        }
        let moving = reveal > 0 && !reduceMotion && !morphing && phase < 1
        if !moving && !lightweight { clearMotionEdges() }
        // Seed the first pose, then skip offscreen blur work only while
        // the entire opening stack is below the lens or fully occluded.
        let occluded = !lightweight && destination == 1 && initialPose.travel == 0 &&
            !morphing && phase > 0 && (glassClip.alphaValue == 0 || height < pose.lift)
        if !occluded {
            clipboardState.motion.update(pose.clipboard)
            updateFileMotion(pose.clipboard)
        }
        // Keep pointer geometry in layout coordinates while the visual layers move.
        if moving {
            if scheduledPlate == nil {
                let transform = motionTransform(pose, width: width, center: currentGlassRect.midX)
                if !lightweight { updateMotionEdges(extra: extra, factor: transform.m11) }
                content.layer?.sublayerTransform = transform
            }
        } else {
            content.layer?.sublayerTransform = CATransform3DIdentity
        }
        if overlapsBadge {
            // Drive both directions from the current depth. Once the badge
            // fully covers the tray, draw its antialiased corners only once.
            let blend = reduceMotion ? (morphing ? 1 : progress) : coverage
            let sharing = !reduceMotion && blendCompactBadge(blend, solid: solidCapsule)
            alphaValue = sharing && blend > 0 ? 1 : blend
            if destination == 1 && blend == 1 && (!lightweight || phase == 1) {
                if lightweight && sharing {
                    // The badge is transparent and ignores clicks. Ordering its
                    // window out can wait for the compositor, so let the last
                    // frame commit first. A reversal needs the window back.
                    CATransaction.setCompletionBlock { [weak self] in
                        DispatchQueue.main.async { [weak self] in
                            guard let self, self.destination == 1, self.phase == 1 else { return }
                            self.didCoverCompactBadge()
                        }
                    }
                } else {
                    didCoverCompactBadge()
                }
            }
        } else if reduceMotion {
            alphaValue = morphing ? 1 : progress
        } else {
            alphaValue = !floating || destination == 1 || morphing ? 1 : min(1, progress * 8)
        }
    }

    func settleAfterTrim() {
        settledPanelHeight = bounds.height
        render()
    }

    private var fileMotionActive = false

    private func updateFileMotion(_ offsets: ClipboardMotion.Offsets) {
        let moving = activeTab == .files && !isAIQuotaOnlyMode && offsets != .init()
        guard moving || fileMotionActive else { return }
        fileMotionActive = moving
        // Reset cached views on cancellation, tab changes and both endpoints.
        let state = moving ? offsets : .init()
        if !moving || !emptyView.isHidden {
            dropHint.applyEntrance(state, column: 0)
            dropHint.symbol.applyPart(.thumbnail(0), state)
            dropHint.label.applyPart(.title(0), state)
        }
        if !moving || !filesBodyView.isHidden {
            let scale = notchScale(pose.travel)
            let header = ShelfLayout.headerHeight(cameraHeight: cameraHeight)
            let origin = header * scale + ShelfLayout.headerControlsHeight * 0.5 * (1 - scale) + pose.lift
            for (column, tile) in tiles.enumerated() {
                let floor = (cameraHeight - origin) / scale - tile.frame.minY
                tile.applyMotion(state, column: column, minimumY: moving && !floating ? floor : nil)
            }
        }
    }

    private func clearTiles() {
        for tile in tiles {
            tile.cancelThumbnail()
            tile.removeFromSuperview()
        }
        tiles.removeAll()
        filesBuiltIDs.removeAll()
        filesBuiltPage = -1
    }

    func releaseContent() {
        filesBodyView.cancelMarquee()
        ShelfTooltipPanel.shared.hide()
        clearGroupTargets()
        clearTiles()
        actionBarHost?.removeFromSuperview()
        actionBarHost = nil
        filesBodyView.subviews.forEach { $0.removeFromSuperview() }
        filesBodyView.isHidden = true
        emptyView.subviews.forEach { $0.removeFromSuperview() }
        emptyView.isHidden = true
        clipboardHost?.removeFromSuperview()
        clipboardHost = nil
        aiQuotaOnlyHost?.removeFromSuperview()
        aiQuotaOnlyHost = nil
        headerHost?.removeFromSuperview()
        headerHost = nil
        headerBuiltCompact = nil
        files.removeAll()
    }

    func updateBackgroundFiles(_ current: [ShelfFile]) {
        files = current
        chromeModel.fileCount = current.count
    }

    func discardStaleContent(for current: [ShelfFile]) {
        if !files.isEmpty && !files.elementsEqual(current, by: { $0.id == $1.id }) { releaseContent() }
    }

    private func applyShadePalette() {
        if floating { shade.locations = [0, 1] }
        let alpha: [CGFloat]
        if floating {
            alpha = [0.0, 0.0]
        } else if opaqueBackdrop {
            alpha = [1.0, 0.96, 0.24, 0.0, 0.0]
        } else {
            alpha = [0.76, 0.36, 0.08, 0.0, 0.0]
        }
        shade.colors = alpha.map { value in
            opaqueBackdrop ? NSColor(white: 0.17 * (1 - value), alpha: 1).cgColor
                           : NSColor.black.withAlphaComponent(value).cgColor
        }
        let appearance = GlassAppearance.shared
        // Don't darken the native highlight at the foot of the notch.
        let edge: [CGFloat] = [0, 0, 0.14, floating ? 0.16 : 0.10]
        glassRimThickness.colors = edge.map { NSColor.black.withAlphaComponent($0).cgColor }
        if !floating || lowTrayGlass { notchRim.setMaterial(appearance.nsGlassStyle) }
        let opaqueGlass = opaqueBackdrop && !lowTrayGlass
        glass.style = opaqueGlass ? .regular : appearance.nsGlassStyle
        glass.tintColor = opaqueGlass ? NSColor(white: 0.17, alpha: 1) : nil
        shoulderShade.colors = shade.colors
        shoulderGlass.style = opaqueBackdrop ? .regular : appearance.nsGlassStyle
        shoulderGlass.tintColor = opaqueBackdrop ? NSColor(white: 0.17, alpha: 1) : nil
    }

    private func applyGlassAppearance() {
        applyShadePalette()
        stylePrompt()
        for tile in tiles {
            tile.refreshGlassAppearance()
        }
    }

    private func bodyView(for tab: ShelfTab) -> NSView? {
        if isAIQuotaOnlyMode { return aiQuotaOnlyHost }
        switch tab {
        case .clipboard: return clipboardHost
        case .files: return files.isEmpty ? emptyView : filesBodyView
        }
    }

    private var edgeInset: CGFloat { ShelfLayout.edgeInset(floating: floating) }

    private func ensureHeader(compact: Bool) {
        let headerH = ShelfLayout.headerControlsHeight
        let origin = compact ? content.frame.origin : .zero
        let rect = NSRect(origin: origin, size: NSSize(width: bounds.width, height: headerH))
        if let existing = headerHost, headerBuiltCompact == compact {
            existing.frame = rect
            existing.isHidden = false
            return
        }
        headerHost?.removeFromSuperview()
        let host = FirstMouseHostingView(rootView: AnyView(
            NotchHeaderGlassView(model: chromeModel, compact: compact, horizontalPadding: edgeInset)
                .environmentObject(clipboardState.motion)
        ))
        host.wantsLayer = true
        host.layer?.masksToBounds = false
        host.frame = rect
        // Only a physical notch needs two fixed wings. The external header
        // stays inside the scaling group so it can follow a narrow capsule.
        (compact ? motionViewport : content).addSubview(host)
        host.appearance = appearance
        headerHost = host
        headerBuiltCompact = compact
    }

    private func stylePrompt() {
        guard dropHint.superview != nil else { return }
        dropHint.update(incoming: dropActive, opaque: opaqueBackdrop)
    }

    private func ensureEmptyView(compact: Bool, windowHeight: CGFloat) {
        let header = compact ? cameraHeight : ShelfLayout.floatingHeader
        emptyView.frame = NSRect(x: 0, y: header, width: bounds.width,
                                 height: max(0, windowHeight - ShelfLayout.shadowPadBottom - header))
        if dropHint.superview == nil { emptyView.addSubview(dropHint) }
        dropHint.frame = NSRect(x: edgeInset, y: ShelfLayout.bodyTop(cameraHeight: cameraHeight),
                                width: bounds.width - 2 * edgeInset, height: ShelfLayout.cardSide)
        clearGroupTargets()
        if dropActive, let groups = owner?.materialGroups, !groups.isEmpty {
            // A quick throw at the centre always means temporary storage. Only
            // the clearly drawn cards to either side are explicit destinations.
            let ordered = owner?.currentGroup.map { open in [open] + groups.filter { $0 !== open } } ?? groups
            let recent = Array(ordered.prefix(4))
            let stride = ShelfLayout.cardSide + 6
            let y = dropHint.frame.minY - ShelfLayout.cardTop
            let leftCount = (recent.count+1)/2
            let inset = stride * CGFloat(leftCount)
            dropHint.frame = dropHint.frame.insetBy(dx: inset, dy: 0)
            for (i, group) in recent.enumerated() {
                let tile = ShelfTile(file: ShelfFile(group: group), shelf: self, dropOnly: true)
                let left = i < leftCount
                let x = edgeInset + CGFloat(left ? i : recent.count - i - 1)*stride - 4
                tile.setFrameOrigin(NSPoint(x: left ? x : bounds.width-x-tile.frame.width, y: y))
                emptyView.addSubview(tile)
                groupTargets.append(tile)
            }
        }
        stylePrompt()
        promptShowsQuota = hasVisibleQuota
        if promptShowsQuota {
            ensureActionBar(in: emptyView)
        } else if actionBarHost?.superview === emptyView {
            actionBarHost?.isHidden = true
        }
    }

    private func clearGroupTargets() {
        groupTargets.forEach { $0.cancelThumbnail(); $0.removeFromSuperview() }
        groupTargets.removeAll()
    }

    func dropGroup(at sender: NSDraggingInfo) -> ShelfGroup? {
        guard dropActive, !groupTargets.isEmpty, let panel = window, progress > 0.65,
              let destination = sender.draggingDestinationWindow else { return nil }
        // The drop receiver expands around the pointer. The last drag event
        // may still carry coordinates relative to its earlier, smaller frame.
        // Never file a quick centre drop into a group under that stale point.
        let event = destination.convertPoint(toScreen: sender.draggingLocation)
        let p = emptyView.convert(panel.convertPoint(fromScreen: event), from: nil)
        let cursor = emptyView.convert(panel.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
        var found: ShelfGroup?
        for tile in groupTargets {
            let card = tile.cardFrameInSuperview
            let hit = card.contains(p) && card.contains(cursor)
            if hit { found = tile.file.group }
            tile.highlight(hit)
        }
        return found
    }

    private func ensureActionBar(in body: NSView) {
        let barY = ShelfLayout.actionRowY(cameraHeight: cameraHeight)
        let barFrame = NSRect(x: edgeInset, y: barY, width: bounds.width - edgeInset * 2, height: NotchActionBarGlassView.hostHeight)
        if let existingBar = actionBarHost {
            existingBar.frame = barFrame
            if existingBar.superview !== body {
                body.addSubview(existingBar)
            }
            existingBar.isHidden = false
        } else {
            let host = FirstMouseHostingView(rootView: AnyView(
                NotchActionBarGlassView(underNotch: !floating, model: chromeModel)
                    .modifier(ClipboardEntrance(motion: clipboardState.motion, offset: \.footer, opacity: \.footerOpacity))
                    .environmentObject(clipboardState.motion)
            ))
            host.wantsLayer = true
            host.layer?.masksToBounds = false
            host.frame = barFrame
            body.addSubview(host)
            host.appearance = appearance
            actionBarHost = host
        }
    }

    private func ensureAIQuotaOnlyHost(compact: Bool, windowHeight: CGFloat) {
        let topY: CGFloat = (compact ? cameraHeight : ShelfLayout.floatingHeader) + ShelfLayout.bodyTop(cameraHeight: cameraHeight)
        let bottomPad = ShelfLayout.verticalInset
        let sidePad: CGFloat = edgeInset
        let targetH = max(84, windowHeight - ShelfLayout.shadowPadBottom - topY - bottomPad)
        let targetFrame = NSRect(x: sidePad, y: topY, width: bounds.width - sidePad * 2, height: targetH)
        if let existing = aiQuotaOnlyHost {
            existing.frame = targetFrame
            return
        }
        let host = FirstMouseHostingView(rootView: AnyView(
            NotchAIQuotaOnlyView(model: chromeModel)
                .environmentObject(clipboardState.motion)
        ))
        host.wantsLayer = true
        host.layer?.masksToBounds = false
        host.frame = targetFrame
        content.addSubview(host)
        aiQuotaOnlyHost = host
    }

    // Prepare only the first hidden layout, without presenting a window,
    // changing its tab or acquiring keyboard focus.
    func prepareClipboardLayout(windowHeight: CGFloat) {
        guard window?.isVisible == false, clipboardEnabled,
              clipboardManager != nil, clipboardHost == nil else { return }
        clipboardState.defersSearchFocus = lightweight
        ensureHeader(compact: !floating)
        ensureClipboardHost(compact: !floating, windowHeight: windowHeight)
        headerHost?.layoutSubtreeIfNeeded()
        clipboardHost?.layoutSubtreeIfNeeded()
    }

    private func ensureClipboardHost(compact: Bool, windowHeight: CGFloat) {
        guard let clipboardManager else { return }
        let topY: CGFloat = (compact ? cameraHeight : ShelfLayout.floatingHeader) + ShelfLayout.bodyTop(cameraHeight: cameraHeight)
        let bottomPad = ShelfLayout.verticalInset
        let sidePad: CGFloat = edgeInset
        let baseHostH = ShelfLayout.clipboardFooterY(cameraHeight: cameraHeight) + ShelfLayout.mainControl - topY
        let listHeight = max(120, baseHostH - 2 * (ShelfLayout.mainControl + ShelfLayout.clipboardGap))
        // Include the scrollbar in the hosting view's hit area as well as its visible bounds.
        let targetSize = NSSize(width: bounds.width - sidePad * 2 + ShelfLayout.clipboardScrollerGutter,
                                height: max(baseHostH, windowHeight - ShelfLayout.shadowPadBottom - topY - bottomPad))
        if let existing = clipboardHost {
            existing.frame = NSRect(x: sidePad, y: topY, width: targetSize.width, height: targetSize.height)
            return
        }
        let view = NotchClipboardView(
            manager: clipboardManager,
            state: clipboardState,
            chromeModel: chromeModel,
            listHeight: listHeight,
            headerReach: compact ? topY + ShelfLayout.mainControl + ShelfLayout.clipboardGap : 0,
            onDismiss: { [weak self] in self?.closeShelf() }
        )
        let host = FirstMouseHostingView(rootView: AnyView(view))
        host.wantsLayer = true
        host.layer?.masksToBounds = false
        host.frame = NSRect(x: sidePad, y: topY, width: targetSize.width, height: targetSize.height)
        content.addSubview(host)
        clipboardHost = host
    }

    private func ensureFilesBody(compact: Bool, windowHeight: CGFloat) {
        let headerBottom: CGFloat = compact ? cameraHeight : ShelfLayout.floatingHeader
        filesBodyView.frame = NSRect(x: 0, y: headerBottom, width: bounds.width, height: max(80, windowHeight - headerBottom))

        let ids = files.map(\.id)
        let canReuseTiles = !tiles.isEmpty
            && filesBuiltIDs == ids
            && filesBuiltPage == page
            && filesBuiltPreviews == mediaPreviews
            && filesBuiltDock == dockPreviews
            && filesBuiltCompact == compact
            && tiles.allSatisfy({ $0.displayedURL == $0.file.displayURL && $0.groupRevision == $0.file.group?.revision })

        if !canReuseTiles {
            clearTiles()
            filesBodyView.subviews.forEach { if $0 !== actionBarHost { $0.removeFromSuperview() } }

            let paged = files.count > pageSize
            let totalPages = (files.count + pageSize - 1) / pageSize
            let visible = files.dropFirst(page * pageSize).prefix(pageSize)
            let pitch = ShelfLayout.tilePitch(width: bounds.width, floating: floating, paged: paged)
            let left = (bounds.width - CGFloat(visible.count) * pitch) / 2
            let tileY = ShelfLayout.bodyTop(cameraHeight: cameraHeight) - ShelfLayout.cardTop
            let pager = ShelfLayout.pagerSide
            let pagerY = ShelfLayout.bodyTop(cameraHeight: cameraHeight) + (ShelfLayout.cardSide - pager) / 2

            if paged {
                let currentPage = page
                let prevHost = FirstMouseHostingView(rootView: AnyView(
                    NotchPageCircleButton(
                        symbol: "chevron.left",
                        enabled: currentPage > 0,
                        helpText: "上一页（\(currentPage + 1)/\(totalPages)）"
                    ) { [weak self] in
                        guard let self, self.page > 0 else { return }
                        self.page -= 1
                        self.ensureFilesBody(compact: compact, windowHeight: self.settledPanelHeight ?? self.bounds.height)
                    }
                    .clipboardPart(.filter(0))
                    .modifier(ClipboardEntrance(motion: clipboardState.motion, offset: \.rows, opacity: \.rowsOpacity))
                    .environmentObject(clipboardState.motion)
                ))
                prevHost.wantsLayer = true
                prevHost.layer?.masksToBounds = false
                prevHost.frame = NSRect(x: edgeInset, y: pagerY, width: pager, height: pager)
                filesBodyView.addSubview(prevHost)

                let nextHost = FirstMouseHostingView(rootView: AnyView(
                    NotchPageCircleButton(
                        symbol: "chevron.right",
                        enabled: (currentPage + 1) * pageSize < files.count,
                        helpText: "下一页（\(currentPage + 1)/\(totalPages)）"
                    ) { [weak self] in
                        guard let self, (self.page + 1) * self.pageSize < self.files.count else { return }
                        self.page += 1
                        self.ensureFilesBody(compact: compact, windowHeight: self.settledPanelHeight ?? self.bounds.height)
                    }
                    .clipboardPart(.filter(4))
                    .modifier(ClipboardEntrance(motion: clipboardState.motion, offset: \.rows, opacity: \.rowsOpacity))
                    .environmentObject(clipboardState.motion)
                ))
                nextHost.wantsLayer = true
                nextHost.layer?.masksToBounds = false
                nextHost.frame = NSRect(x: bounds.width - edgeInset - pager, y: pagerY, width: pager, height: pager)
                filesBodyView.addSubview(nextHost)
            }

            for (index, file) in visible.enumerated() {
                let tile = ShelfTile(file: file, shelf: self)
                let center = left + (CGFloat(index) + 0.5) * pitch
                tile.setFrameOrigin(NSPoint(x: (center - tile.frame.width / 2).rounded(), y: tileY))
                filesBodyView.addSubview(tile)
                tiles.append(tile)
            }
            filesBuiltIDs = ids
            filesBuiltPage = page
            filesBuiltPreviews = mediaPreviews
            filesBuiltDock = dockPreviews
            filesBuiltCompact = compact
        }

        ensureActionBar(in: filesBodyView)
        refreshSelection()
    }

    func present(files incomingFiles: [ShelfFile], incoming: Bool, dropped: Bool = false, reusePage: Bool = false) {
        advanceTabFade(1)
        if !incoming { clearGroupTargets() }
        let opaque = GlassAppearance.shared.flatControls
        let previews = UserDefaults.standard.object(forKey: "shelf.mediaPreviews") as? Bool ?? true
        let dock = UserDefaults.standard.bool(forKey: "shelf.dockPreviews")

        // A settled preview without a footer grows below the fixed file row.
        let growFooter = dropped && dropActive && link == nil && progress == 1 &&
            (settledPanelHeight ?? bounds.height) < bounds.height
        dropActive = incoming
        files = incomingFiles
        if dropped || incoming {
            cachedFFmpegAvailable = nil
            if morphing {
                morphing = false
                morphCompletion = nil
                settledPanelHeight = bounds.height
                if animationCompletion == nil {
                    link?.invalidate()
                    link = nil
                }
            }
        }
        if incoming {
            activeDrawer = nil
        } else if dropped && activeDrawer != .aiQuota {
            activeDrawer = nil
        }
        if dropped {
            page = 0
            selected.removeAll()
            lastClicked = nil
            activeTab = .files
        }
        if activeTab == .clipboard && !clipboardEnabled {
            activeTab = .files
        } else if activeTab == .files && !filesEnabled && clipboardEnabled {
            activeTab = .clipboard
        }
        selected.formIntersection(Set(files.map(\.id)))
        if let drawer = activeDrawer, let drawerAction = drawer.action {
            let urls = targetURLsForProcessing()
            if FileTypeDetector.drawerMode(for: drawerAction, urls: urls) != drawer {
                activeDrawer = pinnedAIQuotaFallback
            }
        }
        page = min(page, max(0, (files.count - 1) / pageSize))
        opaqueBackdrop = opaque
        mediaPreviews = previews
        dockPreviews = dock
        if !morphing {
            settledPanelHeight = bounds.height
        }
        content.frame = bounds
        applyShadePalette()

        // A release during expansion replaces the prompt on the running clock.
        // Keep both the panel and its contents continuous across the handoff.
        let continueDrop = dropped && link != nil && destination == 1 && !reduceMotion

        let compact = !floating
        ensureHeader(compact: compact)
        let winH = settledPanelHeight ?? bounds.height
        if !incoming && isAIQuotaOnlyMode {
            filesBodyView.isHidden = true
            emptyView.isHidden = true
            clipboardHost?.isHidden = true
            ensureAIQuotaOnlyHost(compact: compact, windowHeight: winH)
            aiQuotaOnlyHost?.alphaValue = 1
            aiQuotaOnlyHost?.isHidden = false
        } else if !incoming && activeTab == .clipboard {
            filesBodyView.isHidden = true
            emptyView.isHidden = true
            aiQuotaOnlyHost?.isHidden = true
            ensureClipboardHost(compact: compact, windowHeight: winH)
            clipboardHost?.alphaValue = 1
            clipboardHost?.isHidden = false
        } else if incoming || files.isEmpty {
            filesBodyView.isHidden = true
            clipboardHost?.isHidden = true
            aiQuotaOnlyHost?.isHidden = true
            ensureEmptyView(compact: compact, windowHeight: winH)
            emptyView.alphaValue = 1
            emptyView.isHidden = false
        } else {
            emptyView.isHidden = true
            clipboardHost?.isHidden = true
            aiQuotaOnlyHost?.isHidden = true
            ensureFilesBody(compact: compact, windowHeight: winH)
            filesBodyView.alphaValue = 1
            filesBodyView.isHidden = false
        }
        syncChromeModel(animated: false)
        if growFooter {
            let startTotal = currentRenderedHeight + ShelfLayout.shadowPadBottom
            finalizeExpandBeforeMorph()
            morphFromHeight = startTotal
            morphToHeight = bounds.height
            morphStart = CACurrentMediaTime()
            morphDuration = reduceMotion ? 0.095 : 0.22
            morphing = true
            morphCompletion = nil
            ensureDisplayLink()
        }
        if continueDrop { tick() } else { render() }
    }

    private var pinnedAIQuotaFallback: NotchDrawerMode? {
        guard aiQuotaEnabled,
              (aiQuotaManager?.drawerPinnedOpen ?? false),
              !(aiQuotaManager?.visibleSnapshots.isEmpty ?? true) else {
            return nil
        }
        return .aiQuota
    }

    func switchTabAnimated(to tab: ShelfTab, files incomingFiles: [ShelfFile], drawer: NotchDrawerMode? = nil, targetWindowHeight: CGFloat, completion: @escaping () -> Void) {
        ShelfTooltipPanel.shared.hide()
        let outgoingView = (aiQuotaOnlyHost != nil && aiQuotaOnlyHost?.isHidden == false) ? aiQuotaOnlyHost : bodyView(for: activeTab)
        let compact = !floating
        dropActive = false
        activeTab = tab
        activeDrawer = drawer
        files = incomingFiles
        selected.formIntersection(Set(files.map(\.id)))
        page = min(page, max(0, (files.count - 1) / pageSize))
        reduceMotion = GlassAppearance.shared.reduceMotion

        // Prepare persistent header & target body without destroying cached tiles or NSHostingView.
        ensureHeader(compact: compact)
        let incomingView: NSView?
        if tab == .clipboard {
            ensureClipboardHost(compact: compact, windowHeight: targetWindowHeight)
            incomingView = clipboardHost
        } else if files.isEmpty {
            ensureEmptyView(compact: compact, windowHeight: targetWindowHeight)
            incomingView = emptyView
        } else {
            ensureFilesBody(compact: compact, windowHeight: targetWindowHeight)
            incomingView = filesBodyView
        }

        // Explicitly hide all non-active body views so stale hosts (e.g. aiQuotaOnlyHost) never linger.
        let candidates: [NSView?] = [filesBodyView, emptyView, clipboardHost, aiQuotaOnlyHost]
        for view in candidates {
            if let view, view !== incomingView && view !== outgoingView {
                view.isHidden = true
            }
        }

        // Trigger official macOS 26 Liquid Glass metaball fusion on header pills (tabs & 清空).
        syncChromeModel(animated: true)

        // Start 120Hz spring morph from current visible glass height to targetWindowHeight.
        finalizeExpandBeforeMorph()
        let startTotal = currentRenderedHeight > 0 ? currentRenderedHeight + ShelfLayout.shadowPadBottom : bounds.height
        morphFromHeight = startTotal
        morphToHeight = targetWindowHeight
        morphStart = CACurrentMediaTime()
        morphDuration = reduceMotion ? 0.095 : 0.27
        morphing = true
        morphCompletion = completion

        if let incoming = incomingView, outgoingView !== incoming {
            let oldAlpha = outgoingView?.alphaValue ?? 0
            let newAlpha = tabFade?.outgoing === incoming ? incoming.alphaValue : 0
            tabFade = TabFade(outgoing: outgoingView, incoming: incoming,
                              fromAlpha: oldAlpha, toAlpha: newAlpha)
            incoming.isHidden = false
            advanceTabFade(reduceMotion ? 1 : 0)
        } else {
            advanceTabFade(1)
            incomingView?.isHidden = false
            incomingView?.alphaValue = 1
        }

        beginMorph()
    }

    func refreshLayoutForModuleChange(targetWindowHeight: CGFloat, completion: @escaping () -> Void) {
        ShelfTooltipPanel.shared.hide()
        advanceTabFade(1)
        let compact = !floating
        let startTotal = currentRenderedHeight > 0 ? currentRenderedHeight + ShelfLayout.shadowPadBottom : bounds.height
        let collapsing = targetWindowHeight < startTotal
        reduceMotion = GlassAppearance.shared.reduceMotion
        let hostH = max(startTotal, targetWindowHeight)
        ensureHeader(compact: compact)
        if isAIQuotaOnlyMode {
            filesBodyView.isHidden = true
            emptyView.isHidden = true
            clipboardHost?.isHidden = true
            ensureAIQuotaOnlyHost(compact: compact, windowHeight: hostH)
            aiQuotaOnlyHost?.alphaValue = 1
            aiQuotaOnlyHost?.isHidden = false
        } else if activeTab == .clipboard {
            filesBodyView.isHidden = true
            emptyView.isHidden = true
            aiQuotaOnlyHost?.isHidden = true
            ensureClipboardHost(compact: compact, windowHeight: hostH)
            clipboardHost?.alphaValue = 1
            clipboardHost?.isHidden = false
        } else if dropActive || files.isEmpty {
            filesBodyView.isHidden = true
            clipboardHost?.isHidden = true
            aiQuotaOnlyHost?.isHidden = true
            ensureEmptyView(compact: compact, windowHeight: hostH)
            emptyView.alphaValue = 1
            emptyView.isHidden = false
        } else {
            emptyView.isHidden = true
            clipboardHost?.isHidden = true
            aiQuotaOnlyHost?.isHidden = true
            ensureFilesBody(compact: compact, windowHeight: hostH)
            filesBodyView.alphaValue = 1
            filesBodyView.isHidden = false
        }
        syncChromeModel(animated: true)

        finalizeExpandBeforeMorph()
        morphFromHeight = startTotal
        morphToHeight = targetWindowHeight
        morphStart = CACurrentMediaTime()
        morphDuration = reduceMotion ? 0.095 : (collapsing ? 0.19 : 0.26)
        morphing = true
        morphCompletion = completion
        beginMorph()
    }

    func morphDrawerAnimated(to drawer: NotchDrawerMode?, targetWindowHeight: CGFloat, completion: @escaping () -> Void) {
        ShelfTooltipPanel.shared.hide()
        advanceTabFade(1)
        cachedFFmpegAvailable = nil
        let compact = !floating
        let startTotal = currentRenderedHeight > 0 ? currentRenderedHeight + ShelfLayout.shadowPadBottom : bounds.height
        let collapsing = targetWindowHeight < startTotal
        activeDrawer = drawer
        reduceMotion = GlassAppearance.shared.reduceMotion
        let hostH = max(startTotal, targetWindowHeight)
        if activeTab == .clipboard {
            ensureClipboardHost(compact: compact, windowHeight: hostH)
        } else if files.isEmpty {
            ensureEmptyView(compact: compact, windowHeight: hostH)
        } else {
            ensureFilesBody(compact: compact, windowHeight: hostH)
        }
        syncChromeModel(animated: true)

        finalizeExpandBeforeMorph()
        morphFromHeight = startTotal
        morphToHeight = targetWindowHeight
        morphStart = CACurrentMediaTime()
        morphDuration = reduceMotion ? 0.095 : (collapsing ? 0.19 : 0.26)
        morphing = true
        morphCompletion = completion
        beginMorph()
    }

    // Keep keyboard navigation available immediately. Starting the field
    // editor and input method can block the main thread during the spring.
    override var acceptsFirstResponder: Bool { clipboardState.defersSearchFocus }

    func prepareSearchFocus(incoming: Bool) {
        clipboardState.defersSearchFocus = lightweight && !incoming && activeTab == .clipboard
        guard clipboardState.defersSearchFocus, let window else { return }
        window.initialFirstResponder = self
        window.makeFirstResponder(self)
    }

    private func releaseSearchFocus(request: Bool) {
        guard clipboardState.defersSearchFocus else { return }
        clipboardState.defersSearchFocus = false
        if window?.initialFirstResponder === self { window?.initialFirstResponder = nil }
        if request && activeTab == .clipboard && window?.firstResponder === self {
            clipboardState.focusTrigger &+= 1
        }
    }

    func focusSearchForTyping() {
        guard clipboardState.defersSearchFocus, window?.firstResponder === self, let clipboardHost else { return }
        // Hand the original key event to AppKit so that dead keys and
        // marked text go through the normal input method, even on frame one.
        func editor(in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.isEditable { return field }
            for child in view.subviews {
                if let match = editor(in: child) { return match }
            }
            return nil
        }
        if let field = editor(in: clipboardHost), window?.makeFirstResponder(field) == true {
            releaseSearchFocus(request: false)
        }
    }

    func handleClipboardKeyEvent(_ event: NSEvent) -> Bool {
        guard activeTab == .clipboard, let clipboardManager else { return false }
        switch event.keyCode {
        case 53: // Esc
            closeShelf()
            return true
        case 125: // Down
            clipboardState.moveSelection(delta: 1, in: clipboardState.filtered(from: clipboardManager))
            return true
        case 126: // Up
            clipboardState.moveSelection(delta: -1, in: clipboardState.filtered(from: clipboardManager))
            return true
        case 36, 76: // Return / Enter
            let list = clipboardState.filtered(from: clipboardManager)
            guard let item = clipboardState.selectedItem(in: list) else {
                clipboardState.selectedID = list.first?.id
                return true
            }
            let plain = event.modifierFlags.contains(.shift)
            clipboardManager.pasteItem(item, plainTextOnly: plain)
            return true
        default:
            return false
        }
    }

    func syncChromeModel(animated: Bool) {
        let showClear: Bool
        let clearHint: String
        if isAIQuotaOnlyMode {
            showClear = false
            clearHint = ""
        } else if activeTab == .files && filesEnabled && owner?.currentGroup == nil && files.contains(where: { $0.group?.saved != true }) {
            showClear = true
            clearHint = "清空未置顶的暂存内容，保留原文件"
        } else if activeTab == .clipboard, let cm = clipboardManager, cm.items.contains(where: { !$0.isPinned }) {
            showClear = true
            clearHint = "清空未置顶的剪贴板记录"
        } else {
            showClear = false
            clearHint = ""
        }

        let urls = dropActive ? [] : targetURLsForProcessing()
        var actions = FileTypeDetector.actions(for: urls).filter { $0 != .pinImage || screenPinEnabled }
        if !dropActive && activeTab == .files {
            let chosen = files.filter { selected.contains($0.id) }
            let groups = chosen.compactMap(\.group)
            if let group = actionGroup, screenPinEnabled, !group.images.isEmpty,
               owner?.currentGroup == nil || selected.isEmpty {
                actions.removeAll { $0 == .pinImage }
                actions.insert(owner?.isOnDesktop(group) == true ? .collectPins : .showPins, at: 0)
            } else if owner?.currentGroup == nil && chosen.count > 1 {
                if groups.isEmpty { actions.insert(.makeGroup, at: min(2, actions.count)) }
                if groups.count == 1 { actions.insert(.addToGroup, at: 0) }
            }
        }
        let quotaSnaps = aiQuotaEnabled ? (aiQuotaManager?.visibleSnapshots ?? []) : []
        // Keep the entire row inside the glass, including the overflow button.
        let quotaWidth = NotchInlineAIQuotaCapsule.reservedWidth(for: quotaSnaps)
        let available = bounds.width - 2 * edgeInset - quotaWidth - 16
        var maxPrimary = min(actions.count, quotaSnaps.isEmpty ? 4 : 3)
        while maxPrimary > 1 && !quotaSnaps.isEmpty {
            let required = CGFloat(maxPrimary) * (88 + 6) - 6 + (actions.count > maxPrimary ? 36 : 0)
            if required <= available { break }
            maxPrimary -= 1
        }
        let singleExt = urls.count == 1 ? urls[0].pathExtension.lowercased() : ""
        let hasFFmpeg: Bool
        if urls.isEmpty {
            hasFFmpeg = false
        } else if let cachedFFmpegAvailable {
            hasFFmpeg = cachedFFmpegAvailable
        } else {
            let resolved = MediaProcessor.resolveFFmpegPath() != nil
            cachedFFmpegAvailable = resolved
            hasFFmpeg = resolved
        }

        let quotaLow = aiQuotaManager?.lowThresholdPercent ?? 15
        let quotaUpdated = aiQuotaManager?.lastUpdatedLabel ?? ""
        let quotaRefreshing = aiQuotaManager?.isRefreshing ?? false

        let apply = { [self] in
            if chromeModel.activeTab != activeTab { chromeModel.activeTab = activeTab }
            let title = dropActive ? nil : owner?.currentGroup?.name
            if chromeModel.groupTitle != title { chromeModel.groupTitle = title }
            let loose = !dropActive && title == nil && owner?.hasLoosePins == true
            if chromeModel.loosePins != loose { chromeModel.loosePins = loose }
            if chromeModel.fileCount != files.count { chromeModel.fileCount = files.count }
            if chromeModel.selectedCount != selected.count { chromeModel.selectedCount = selected.count }
            if chromeModel.filesEnabled != filesEnabled { chromeModel.filesEnabled = filesEnabled }
            if chromeModel.clipboardEnabled != clipboardEnabled { chromeModel.clipboardEnabled = clipboardEnabled }
            if chromeModel.aiQuotaEnabled != aiQuotaEnabled { chromeModel.aiQuotaEnabled = aiQuotaEnabled }
            if chromeModel.aiQuotaSnapshots != quotaSnaps { chromeModel.aiQuotaSnapshots = quotaSnaps }
            if chromeModel.aiQuotaLowThreshold != quotaLow { chromeModel.aiQuotaLowThreshold = quotaLow }
            if chromeModel.aiQuotaLastUpdated != quotaUpdated { chromeModel.aiQuotaLastUpdated = quotaUpdated }
            if chromeModel.aiQuotaRefreshing != quotaRefreshing { chromeModel.aiQuotaRefreshing = quotaRefreshing }
            if chromeModel.screenPinEnabled != screenPinEnabled { chromeModel.screenPinEnabled = screenPinEnabled }
            if chromeModel.screenPinHotkey != screenPinHotkeyText { chromeModel.screenPinHotkey = screenPinHotkeyText }
            if chromeModel.clipboardHotkey != clipboardHotkeyText { chromeModel.clipboardHotkey = clipboardHotkeyText }
            if clipboardState.shelfEnabled != filesEnabled { clipboardState.shelfEnabled = filesEnabled }
            if clipboardState.screenPinEnabled != screenPinEnabled { clipboardState.screenPinEnabled = screenPinEnabled }
            if chromeModel.showClear != showClear { chromeModel.showClear = showClear }
            if chromeModel.clearHint != clearHint { chromeModel.clearHint = clearHint }
            if chromeModel.fileActions != actions { chromeModel.fileActions = actions }
            if chromeModel.primaryActionLimit != maxPrimary { chromeModel.primaryActionLimit = maxPrimary }
            if chromeModel.activeDrawer != activeDrawer { chromeModel.activeDrawer = activeDrawer }
            if chromeModel.currentFileExtension != singleExt { chromeModel.currentFileExtension = singleExt }
            if chromeModel.ffmpegAvailable != hasFFmpeg { chromeModel.ffmpegAvailable = hasFFmpeg }
            refreshProcessorBar()
        }

        if animated && !GlassAppearance.shared.reduceMotion {
            let anim: Animation = activeDrawer == nil ? .easeOut(duration: 0.19) : .spring(duration: 0.26, bounce: 0.14)
            withAnimation(anim) {
                apply()
            }
        } else {
            apply()
        }
    }

    fileprivate var selectedIDs: Set<UUID> { selected }
    private var actionGroup: ShelfGroup? {
        if let group = owner?.currentGroup { return group }
        let chosen = selected.isEmpty ? files : files.filter { selected.contains($0.id) }
        return chosen.count == 1 ? chosen.first?.group : nil
    }
    private func materialAction(_ action: FileProcessAction) -> Bool {
        switch action {
        case .makeGroup: owner?.makeGroup(selected)
        case .addToGroup:
            if let group = files.first(where: { selected.contains($0.id) && $0.group != nil })?.group {
                owner?.merge(selected, into: group)
            }
        case .showPins, .collectPins:
            if let group = actionGroup { owner?.togglePins(group) }
        case .pinImage:
            guard let group = owner?.currentGroup,
                  let file = files.first(where: { selected.contains($0.id) }) else { return false }
            owner?.pinManager?.pinFile(file.displayURL, group: group, member: file.id)
        default: return false
        }
        return true
    }
    func refreshPinActions() {
        tiles.forEach { $0.syncPinButton() }
        syncChromeModel(animated: false)
    }
    func revealGroup(_ id: UUID) {
        revealPage(containing: id)
        setSelection([id])
    }
    func revealPage(containing id: UUID) {
        guard let index = files.firstIndex(where: { $0.id == id }) else { return }
        if page != index / pageSize {
            page = index / pageSize
            ensureFilesBody(compact: !floating, windowHeight: settledPanelHeight ?? bounds.height)
        }
    }
    fileprivate var marqueeMaxY: CGFloat { ShelfLayout.actionRowY(cameraHeight: cameraHeight) }

    fileprivate func setSelection(_ next: Set<UUID>) {
        guard selected != next else { return }
        selected = next
        if next.isEmpty { lastClicked = nil }
        if let drawer = activeDrawer,
           let drawerAction = drawer.action,
           FileTypeDetector.drawerMode(for: drawerAction, urls: targetURLsForProcessing()) != drawer {
            onDrawerChange?(pinnedAIQuotaFallback)
        }
        refreshSelection()
    }

    fileprivate func updateMarqueeSelection(in rect: NSRect, base: Set<UUID>, toggle: Bool) {
        let hits = Set(tiles.compactMap { tile in
            tile.cardFrameInSuperview.intersects(rect) ? tile.file.id : nil
        })
        let next = toggle ? base.symmetricDifference(hits) : base.union(hits)
        setSelection(next)
    }

    func selectAllFiles() {
        guard activeTab == .files, !files.isEmpty else { return }
        setSelection(Set(files.map(\.id)))
    }

    // Only a processor delivery should target the new batch automatically.
    // Keep normal drops and the explicit no-selection "process all" behavior.
    func selectOutputs(_ outputs: [URL]) {
        let urls = Set(outputs)
        let results = files.filter { urls.contains($0.url) }
        guard let first = results.first else { return }
        revealPage(containing: first.id)
        lastClicked = first.id
        setSelection(Set(results.map(\.id)))
    }

    fileprivate func thumbnailImage(for id: UUID) -> NSImage? {
        tiles.first(where: { $0.file.id == id })?.previewImage
    }

    fileprivate func contextTargetIDs(for id: UUID) -> Set<UUID> {
        selected.contains(id) && selected.count > 1 ? selected : [id]
    }

    fileprivate func contextTargetURLs(for id: UUID) -> [URL] {
        let ids = contextTargetIDs(for: id)
        return ShelfGroup.distinct(files.filter { ids.contains($0.id) }.flatMap(\.leaves)).map(\.displayURL)
    }

    fileprivate func select(_ id: UUID, flags: NSEvent.ModifierFlags, mouseUp: Bool = false) {
        if flags.contains(.command) {
            if !mouseUp {
                if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
                lastClicked = id
            }
        } else if flags.contains(.shift), let from = files.firstIndex(where: { $0.id == lastClicked }),
                  let to = files.firstIndex(where: { $0.id == id }) {
            selected = Set(files[min(from, to)...max(from, to)].map(\.id))
        } else if mouseUp || !selected.contains(id) {
            selected = [id]
            lastClicked = id
        }
        if let drawer = activeDrawer,
           let drawerAction = drawer.action,
           FileTypeDetector.drawerMode(for: drawerAction, urls: targetURLsForProcessing()) != drawer {
            onDrawerChange?(pinnedAIQuotaFallback)
        }
        refreshSelection()
    }

    private func targetURLsForProcessing() -> [URL] {
        let chosen = selected.isEmpty ? (files.count == 1 ? files : files.filter { $0.group == nil }) : files.filter { selected.contains($0.id) }
        if !chosen.contains(where: { $0.group != nil }) { return chosen.map(\.displayURL) }
        return ShelfGroup.distinct(chosen.flatMap(\.leaves)).map(\.displayURL)
    }

    private func refreshSelection() {
        for tile in tiles {
            tile.highlight(selected.contains(tile.file.id))
            tile.syncPinButton()
        }
        syncChromeModel(animated: true)
    }

    // Media progress changes frequently. It does not affect file selection, type
    // detection or quota layout. Only animate when entering or leaving status mode.
    func refreshProcessorBar() {
        let processor = owner?.processor
        let message = processor?.statusMessage
        let progress = processor?.progress
        let busy = processor?.isBusy ?? false
        let isError = processor?.isError ?? false
        let canCopy = processor.map { !$0.isBusy && !$0.isError && !$0.lastProcessedURLs.isEmpty } ?? false
        let transition = (chromeModel.statusMessage == nil) != (message == nil)
        let update = { [self] in
            if chromeModel.statusMessage != message { chromeModel.statusMessage = message }
            if chromeModel.statusProgress != progress { chromeModel.statusProgress = progress }
            if chromeModel.isProcessing != busy { chromeModel.isProcessing = busy }
            if chromeModel.statusIsError != isError { chromeModel.statusIsError = isError }
            if chromeModel.canCopyResult != canCopy { chromeModel.canCopyResult = canCopy }
        }
        if transition && !GlassAppearance.shared.reduceMotion {
            withAnimation(.easeOut(duration: 0.16), update)
        } else {
            update()
        }
    }

    fileprivate func export(_ id: UUID) -> [(UUID, URL)] {
        let ids: Set<UUID> = selected.contains(id) ? selected : [id]
        let leaves = ShelfGroup.distinct(files.filter { ids.contains($0.id) }.flatMap(\.leaves))
        let values: [(UUID, URL)] = leaves.compactMap { file in
            guard let url = file.resolved,
                  file.fromDock || ShelfFile.usesPathOnly(url) || FileManager.default.fileExists(atPath: url.path) else { return nil }
            return (file.id, url)
        }
        guard !leaves.isEmpty, values.count == leaves.count else {
            return []
        }
        guard owner?.beginExport(ids) == true else { return [] }
        return values
    }
}

// File hit testing, drag images and selection use AppKit frames. Animate only
// the backing layers, with the same samples as the SwiftUI clipboard parts.
@MainActor
extension NSView {
    func applyEntrance(_ offsets: ClipboardMotion.Offsets, column: Int, minimumY: CGFloat? = nil) {
        var sample = ClipboardPart.fileTile(column).sample(offsets)
        sample.y += offsets.rows
        sample.opacity *= offsets.rowsOpacity
        if let minimumY { sample.y = max(minimumY, sample.y) }
        applySample(sample, glass: true)
    }

    func applyPart(_ part: ClipboardPart, _ offsets: ClipboardMotion.Offsets) {
        applySample(part.sample(offsets))
    }

    // Native clipboard rows never carry a blur filter. Avoid asking AppKit
    // for each view's filter list on every refresh.
    func applyFlatSample(_ sample: ClipboardPart.Sample, glass: Bool = false) {
        if sample.opacity == 0 {
            if let layer, layer.opacity != 0 { layer.opacity = 0 }
            return
        }
        applyTransform(sample.withoutBlur, glass: glass)
    }

    private func applyTransform(_ sample: ClipboardPart.Sample, glass: Bool) {
        guard let layer else { return }
        let opacity = Float(alphaValue * sample.opacity)
        if layer.opacity != opacity { layer.opacity = opacity }
        let sx = glass ? 1 : sample.scale
        let sy = sample.scale
        let tx = (0.5 - layer.anchorPoint.x) * bounds.width * (1 - sx)
        let ty = (0.5 - layer.anchorPoint.y) * bounds.height * (1 - sy) + sample.y
        layer.setAffineTransform(CGAffineTransform(a: sx, b: 0, c: 0, d: sy, tx: tx, ty: ty))
    }

    func applySample(_ original: ClipboardPart.Sample, glass: Bool = false) {
        let sample = GlassAppearance.shared.lightweight ? original.withoutBlur : original
        applyTransform(sample, glass: glass)
        if sample.visibleBlur > 0 {
            let blur = CIFilter.gaussianBlur()
            blur.radius = Float(sample.visibleBlur)
            contentFilters = [blur]
        } else if !contentFilters.isEmpty {
            contentFilters = []
        }
    }
}

@MainActor
private final class ShelfTile: NSView, NSDraggingSource {
    let file: ShelfFile
    let displayedURL: URL
    private let tileGlass = NSGlassEffectView()
    private let caption = NSTextField(labelWithString: "")
    private let captionShade = CAGradientLayer()
    private let selection = CALayer()
    weak var shelf: ShelfCanvas?
    private weak var controller: ShelfController?
    private let image = NSImageView(frame: .zero)
    private let closeButton = CircularCloseButton(hint: "移出暂存盘，保留原文件", tooltipAbove: false, idleAlpha: 0.84)
    private var pinButton: CircularCloseButton?
    private var groupCount: NSTextField?
    let groupRevision: Int?
    private let dropOnly: Bool
    private var tileHovering = false
    private var tileSelected = false
    private var down: NSEvent?
    private var thumbnail: QLThumbnailGenerator.Request?
    override var isFlipped: Bool { true }

    private var mediaTask: Task<Void, Never>?

    private static var iconCache: [UTType: NSImage] = [:]

    private static func icon(for url: URL) -> NSImage {
        let type: UTType = url.hasDirectoryPath ? .folder : (UTType(filenameExtension: url.pathExtension) ?? .data)
        if let cached = iconCache[type] { return cached }
        let icon = NSWorkspace.shared.icon(for: type).copy() as! NSImage
        // Let IconServices render a large representation before scaling down.
        icon.size = NSSize(width: 128, height: 128)
        iconCache[type] = icon
        return icon
    }

    // Work from the URL received in the drop. Do not enumerate its parent or
    // send a protected location to a separate Quick Look preview service.
    nonisolated private static func preview(_ url: URL, movie: Bool) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        if movie {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 192, height: 192)
            let time = CMTime(value: 1, timescale: 3)
            if let frame = try? await generator.image(at: time) { return frame.image }
            guard !Task.isCancelled else { return nil }
            return try? await generator.image(at: .zero).image
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 192
        ] as CFDictionary)
    }

    init(file: ShelfFile, shelf: ShelfCanvas, dropOnly: Bool = false) {
        self.file = file
        self.dropOnly = dropOnly
        groupRevision = file.group?.revision
        displayedURL = file.displayURL
        self.shelf = shelf
        controller = shelf.owner
        let side = ShelfLayout.cardSide
        let cardRect = NSRect(x: 4, y: ShelfLayout.cardTop, width: side, height: side)
        super.init(frame: NSRect(x: 0, y: 0, width: side + 8, height: cardRect.maxY + 1))
        wantsLayer = true
        layer?.masksToBounds = false
        let appearance = GlassAppearance.shared
        tileGlass.frame = cardRect
        tileGlass.style = appearance.nsGlassStyle
        tileGlass.cornerRadius = 14
        tileGlass.isHidden = GlassAppearance.shared.flatControls
        addSubview(tileGlass)

        selection.frame = cardRect
        selection.cornerRadius = 14
        selection.cornerCurve = .continuous
        selection.borderWidth = 0.75
        selection.isHidden = false
        layer?.addSublayer(selection)
        let url = displayedURL
        setAccessibilityLabel(url.lastPathComponent)
        image.wantsLayer = true
        caption.wantsLayer = true
        image.imageScaling = .scaleProportionallyUpOrDown
        if file.group == nil { image.image = Self.icon(for: url) }
        image.frame = NSRect(x: cardRect.minX + 4, y: cardRect.minY + 3, width: side - 8, height: side - 24)
        addSubview(image)
        captionShade.frame = cardRect
        captionShade.cornerRadius = tileGlass.cornerRadius
        captionShade.cornerCurve = .continuous
        captionShade.startPoint = CGPoint(x: 0.5, y: 0)
        captionShade.endPoint = CGPoint(x: 0.5, y: 1)
        captionShade.locations = [0.65, 0.81]
        layer?.insertSublayer(captionShade, below: selection)
        let label = caption
        label.stringValue = url.lastPathComponent
        label.alignment = .center
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.frame = NSRect(x: image.frame.minX, y: image.frame.maxY + 1, width: image.frame.width, height: 16)
        label.lineBreakMode = .byTruncatingMiddle
        addSubview(label)
        closeButton.frame = NSRect(x: bounds.width - CircularCloseButton.diameter, y: 0, width: CircularCloseButton.diameter, height: CircularCloseButton.diameter)
        closeButton.layer?.zPosition = 4
        closeButton.actionHandler = { [weak self] in self?.removeFile() }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited], owner: self))
        addSubview(closeButton)
        updateTileHighlight(animated: false)
        if let group = file.group {
            setupGroup(group, shelf: shelf)
            return
        }
        if shelf.owner?.currentGroup != nil { closeButton.hint = "移出素材组" }
        // A cloud provider may prompt even for a thumbnail or file reference.
        if ShelfFile.isCloudLocation(url) {
            if shelf.mediaPreviews, let frame = file.preview.frame { image.image = NSImage(cgImage: frame, size: .zero) }
            return
        }
        if !url.hasDirectoryPath, let type = UTType(filenameExtension: url.pathExtension),
           type.conforms(to: .image) || type.conforms(to: .movie) {
            guard shelf.mediaPreviews else { return }
            if file.fromDock && !shelf.dockPreviews {
                if let frame = file.preview.frame { image.image = NSImage(cgImage: frame, size: .zero) }
                return
            }
            if let frame = file.preview.frame {
                image.image = NSImage(cgImage: frame, size: .zero)
                return
            }
            let movie = type.conforms(to: .movie)
            mediaTask = Task { [weak self] in
                guard let frame = await Self.preview(url, movie: movie), !Task.isCancelled else { return }
                self?.file.preview.frame = frame
                self?.image.image = NSImage(cgImage: frame, size: .zero)
            }
            return
        }
        guard !file.fromDock, !ShelfFile.usesPathOnly(url) else { return }
        let request = QLThumbnailGenerator.Request(fileAt: url, size: image.frame.size, scale: 2, representationTypes: .thumbnail)
        thumbnail = request
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] item, _ in
            let img = item?.nsImage
            Task { @MainActor [weak self] in
                guard let self, self.thumbnail != nil else { return }
                self.thumbnail = nil
                if let img { self.image.image = img }
            }
        }
    }
    required init?(coder: NSCoder) { nil }
    private func setupGroup(_ group: ShelfGroup, shelf: ShelfCanvas) {
        let images = group.images
        let count = group.members.count
        setAccessibilityLabel("\(group.name)，\(count) 项，\(images.count) 张图片")
        caption.stringValue = group.name
        closeButton.isHidden = dropOnly
        closeButton.hint = group.saved ? "取消置顶" : "置顶保留，退出后仍可使用"
        closeButton.setSymbol(group.saved ? "pin.fill" : "pin")
        closeButton.actionHandler = { [weak self] in self?.saveGroup() }
        if !dropOnly { registerForDraggedTypes([.fileURL]) }
        image.image = NSWorkspace.shared.icon(for: .folder)
        let covers = Array(images.prefix(3))
        if !covers.isEmpty {
            image.image = nil
            var loads = [(ShelfFile, NSImageView)]()
            for i in covers.indices.reversed() {
                let member = covers[i]
                let view = NSImageView(frame: NSRect(x: 8 + CGFloat(i)*4, y: 11 - CGFloat(i)*4, width: 55, height: 44))
                view.wantsLayer = true
                view.layer?.masksToBounds = true
                view.layer?.cornerRadius = 5
                view.layer?.backgroundColor = NSColor(calibratedWhite: 0.17 + 0.18*CGFloat(i), alpha: 1).cgColor
                view.layer?.borderColor = NSColor.white.withAlphaComponent(0.7).cgColor
                view.layer?.borderWidth = 0.7
                view.imageScaling = .scaleProportionallyUpOrDown
                view.image = Self.icon(for: member.displayURL)
                image.addSubview(view)
                guard shelf.mediaPreviews else { continue }
                if let frame = member.preview.frame {
                    view.image = NSImage(cgImage: frame, size: .zero)
                } else if !ShelfFile.isCloudLocation(member.displayURL), !member.fromDock || shelf.dockPreviews {
                    loads.append((member, view))
                }
            }
            if !loads.isEmpty {
                mediaTask = Task {
                    for (member, view) in loads.reversed() {
                        guard !Task.isCancelled else { return }
                        if let frame = await Self.preview(member.displayURL, movie: false), !Task.isCancelled {
                            member.preview.frame = frame
                            view.image = NSImage(cgImage: frame, size: .zero)
                        }
                    }
                }
            }
        }
        let number = NSTextField(labelWithString: String(count))
        number.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
        number.textColor = .white
        number.alignment = .center
        number.wantsLayer = true
        number.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.82).cgColor
        number.layer?.cornerRadius = 8
        let w = min(62, max(18, number.intrinsicContentSize.width + 8))
        number.frame = NSRect(x: 82-w, y: 50, width: w, height: 16)
        groupCount = number
        addSubview(number)
        if !images.isEmpty && !dropOnly {
            let button = CircularCloseButton(tooltipAbove: false, idleAlpha: 0.96)
            button.layer?.zPosition = 4
            button.actionHandler = { [weak self] in self?.toggleGroup() }
            pinButton = button
            addSubview(button)
            syncPinButton()
        }
    }

    func syncPinButton() {
        guard let button = pinButton, let group = file.group else { return }
        button.isHidden = shelf?.screenPinEnabled != true
        let visible = controller?.isOnDesktop(group) == true
        let action: FileProcessAction = visible ? .collectPins : .showPins
        button.hint = action.title
        button.setSymbol(action.symbol)
    }
    func cancelThumbnail() {
        mediaTask?.cancel()
        mediaTask = nil
        if let thumbnail { QLThumbnailGenerator.shared.cancel(thumbnail) }
        thumbnail = nil
    }
    func refreshGlassAppearance() {
        closeButton.updateAppearance()
        pinButton?.updateAppearance()
        updateTileHighlight(animated: false)
    }
    var previewImage: NSImage? { image.image }
    var cardFrameInSuperview: NSRect {
        tileGlass.frame.offsetBy(dx: frame.origin.x, dy: frame.origin.y)
    }

    func applyMotion(_ offsets: ClipboardMotion.Offsets, column: Int, minimumY: CGFloat?) {
        // Group cards have two corner controls. Stagger them left to right
        // and keep the higher of the two springs below the camera.
        let first = ClipboardPart.action(column, 0).sample(offsets)
        let last = pinButton?.isHidden == false ? ClipboardPart.action(column, 1).sample(offsets) : first
        let limit = minimumY.map { $0 - min(0, first.y, last.y) }
        applyEntrance(offsets, column: column, minimumY: limit)
        image.applyPart(.thumbnail(column), offsets)
        caption.applyPart(.title(column), offsets)
        groupCount?.applyPart(.time(column), offsets)
        pinButton?.applySample(first)
        closeButton.applySample(last)
    }

    private func updateTileHighlight(animated: Bool) {
        let opaque = GlassAppearance.shared.flatControls
        let appearance = GlassAppearance.shared
        tileGlass.isHidden = opaque
        tileGlass.style = appearance.nsGlassStyle
        CATransaction.begin()
        if animated && !GlassAppearance.shared.reduceMotion {
            CATransaction.setAnimationDuration(0.12)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        } else {
            CATransaction.setDisableActions(true)
        }
        selection.isHidden = false
        let ink = NSColor.white
        caption.textColor = ink
        captionShade.colors = [NSColor.black.withAlphaComponent(0).cgColor,
                               NSColor.black.withAlphaComponent(0.24).cgColor]
        if tileSelected {
            let accent = NSColor.controlAccentColor
            selection.backgroundColor = (opaque ? accent.withAlphaComponent(0.32) : accent.withAlphaComponent(0.16)).cgColor
            selection.borderColor = accent.withAlphaComponent(0.88).cgColor
            selection.borderWidth = 1.75
        } else if tileHovering {
            selection.backgroundColor = (opaque ? NSColor(white: 0.22, alpha: 1) : ink.withAlphaComponent(0.08)).cgColor
            selection.borderColor = ink.withAlphaComponent(0.34).cgColor
            selection.borderWidth = 0.75
        } else {
            selection.backgroundColor = (opaque ? NSColor(white: 0.16, alpha: 1) : NSColor.clear).cgColor
            selection.borderColor = ink.withAlphaComponent(0.16).cgColor
            selection.borderWidth = 0.75
        }
        CATransaction.commit()
    }
    override func mouseEntered(with event: NSEvent) {
        tileHovering = true
        updateTileHighlight(animated: true)
        closeButton.setParentHovering(true)
    }
    override func mouseExited(with event: NSEvent) {
        tileHovering = false
        updateTileHighlight(animated: true)
        closeButton.setParentHovering(false)
    }
    func highlight(_ selected: Bool) {
        tileSelected = selected
        closeButton.setParentSelected(selected)
        updateTileHighlight(animated: false)
    }
    @objc private func removeFile() {
        if let group = file.group { controller?.extract(Set(group.members.map(\.id)), from: group) }
        else { controller?.remove([file.id]) }
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let view = super.hitTest(point) else { return nil }
        if view === closeButton || view.isDescendant(of: closeButton) { return view }
        if let pinButton, view === pinButton || view.isDescendant(of: pinButton) { return view }
        return self
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        down = event
        shelf?.select(file.id, flags: event.modifierFlags)
    }
    override func mouseUp(with event: NSEvent) {
        if let group = file.group, let down, down.modifierFlags.intersection([.command, .shift]).isEmpty,
           bounds.contains(convert(event.locationInWindow, from: nil)) {
            self.down = nil
            controller?.browse(group)
            return
        }
        if let down { shelf?.select(file.id, flags: down.modifierFlags, mouseUp: true) }
        down = nil
    }
    override func mouseDragged(with event: NSEvent) {
        guard let down, hypot(event.locationInWindow.x - down.locationInWindow.x,
                             event.locationInWindow.y - down.locationInWindow.y) >= 3 else { return }
        self.down = nil
        guard let values = shelf?.export(file.id), !values.isEmpty else { return }
        let center = convert(event.locationInWindow, from: nil)
        let items = values.map { id, url -> NSDraggingItem in
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            let icon = (id == file.id ? image.image : shelf?.thumbnailImage(for: id)) ?? Self.icon(for: url)
            item.setDraggingFrame(NSRect(x: center.x - 24, y: center.y - 24, width: 48, height: 48),
                                  contents: icon)
            return item
        }
        let session = beginDraggingSession(with: items, event: down, source: self)
        session.draggingFormation = .stack
        session.animatesToStartingPositionsOnCancelOrFail = true
    }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        if context == .withinApplication { return controller?.canAddExport == true ? .copy : [] }
        return controller?.keepExport == true ? .copy : [.copy, .move, .link, .generic]
    }
    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { false }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        controller?.endExport(operation)
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !dropOnly, file.group != nil, sender.draggingSource is ShelfTile, controller?.canAddExport == true else { return [] }
        highlight(true)
        return .copy
    }
    override func draggingExited(_ sender: NSDraggingInfo?) {
        highlight(shelf?.selectedIDs.contains(file.id) == true)
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let group = file.group, sender.draggingSource is ShelfTile else { return false }
        return controller?.routeLocalDrop(to: group) == true
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        let targetIDs = shelf?.contextTargetIDs(for: file.id) ?? [file.id]
        let multi = targetIDs.count > 1
        if let group = file.group, !multi {
            menu.addItem(withTitle: "打开素材组", action: #selector(openGroup), keyEquivalent: "").target = self
            if let pinButton, !pinButton.isHidden {
                menu.addItem(withTitle: pinButton.hint, action: #selector(toggleGroup), keyEquivalent: "").target = self
            }
            menu.addItem(withTitle: group.saved ? "取消置顶" : "置顶保留", action: #selector(saveGroup), keyEquivalent: "").target = self
            menu.addItem(withTitle: "重命名素材组…", action: #selector(renameGroup), keyEquivalent: "").target = self
            menu.addItem(.separator())
        } else if controller?.currentGroup == nil, let controller {
            let targets = controller.materialGroups.filter { targetIDs.contains($0.id) }
            if multi && targets.isEmpty {
                menu.addItem(withTitle: FileProcessAction.makeGroup.title, action: #selector(createGroup), keyEquivalent: "").target = self
            }
            if targets.count <= 1 && (multi || targets.isEmpty) {
                let groups = targets.isEmpty ? controller.materialGroups : targets
                if !groups.isEmpty {
                    let sub = NSMenu()
                    for g in groups {
                        let entry = sub.addItem(withTitle: g.name, action: #selector(joinGroup(_:)), keyEquivalent: "")
                        entry.target = self
                        entry.representedObject = g
                    }
                    menu.addItem(withTitle: FileProcessAction.addToGroup.title, action: nil, keyEquivalent: "").submenu = sub
                }
            }
        }
        if file.group == nil && !multi && FileTypeDetector.isImage(displayedURL) {
            if shelf?.screenPinEnabled == true {
                let pinItem = NSMenuItem(title: FileProcessAction.pinImage.title, action: #selector(pinTileImage), keyEquivalent: "")
                pinItem.target = self
                menu.addItem(pinItem)
            }
            let cutoutItem = NSMenuItem(title: FileProcessAction.removeBackground.title, action: #selector(removeTileBackground), keyEquivalent: "")
            cutoutItem.target = self
            menu.addItem(cutoutItem)
            menu.addItem(.separator())
        }
        let copyItem = NSMenuItem(title: file.group != nil && !multi ? "复制组内文件" : (multi ? "复制选中项目" : "复制文件"), action: #selector(copyTileFile), keyEquivalent: "")
        copyItem.target = self
        menu.addItem(copyItem)
        let revealItem = NSMenuItem(title: "在访达中显示", action: #selector(revealTileInFinder), keyEquivalent: "")
        revealItem.target = self
        menu.addItem(revealItem)
        menu.addItem(.separator())
        if !multi, file.group != nil {
            menu.addItem(withTitle: "解散素材组", action: #selector(removeFile), keyEquivalent: "").target = self
            return menu
        }
        let removeItem = NSMenuItem(title: controller?.currentGroup == nil ? (multi ? "移出未置顶的选中项目" : "移出暂存盘") : "移出素材组", action: #selector(removeSelectedFiles), keyEquivalent: "")
        removeItem.target = self
        menu.addItem(removeItem)
        return menu
    }
    @objc private func openGroup() { controller?.browse(file.group) }
    @objc private func toggleGroup() { if let group = file.group { controller?.togglePins(group) } }
    @objc private func saveGroup() { if let group = file.group { controller?.toggleSaved(group) } }
    @objc private func renameGroup() { if let group = file.group { controller?.promptRename(group) } }
    @objc private func createGroup() { controller?.makeGroup(shelf?.contextTargetIDs(for: file.id) ?? []) }
    @objc private func joinGroup(_ item: NSMenuItem) {
        guard let group = item.representedObject as? ShelfGroup else { return }
        controller?.merge(shelf?.contextTargetIDs(for: file.id) ?? [file.id], into: group)
    }
    @objc private func pinTileImage() {
        if let group = controller?.currentGroup {
            controller?.pinManager?.pinFile(displayedURL, group: group, member: file.id)
        } else { controller?.processor.perform(action: .pinImage, urls: [displayedURL]) }
    }
    @objc private func removeTileBackground() { controller?.processor.perform(action: .removeBackground, urls: [displayedURL]) }
    @objc private func copyTileFile() {
        let urls = shelf?.contextTargetURLs(for: file.id) ?? [displayedURL]
        FileProcessorCache.copyToPasteboard(urls)
    }
    @objc private func revealTileInFinder() {
        let urls = shelf?.contextTargetURLs(for: file.id) ?? [displayedURL]
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }
    @objc private func removeSelectedFiles() {
        let ids = shelf?.contextTargetIDs(for: file.id) ?? [file.id]
        controller?.remove(ids)
    }
}
