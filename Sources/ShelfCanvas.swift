import AppKit
import Combine
import QuartzCore
@preconcurrency import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers
import ImageIO
import AVFoundation

enum ShelfTab: Equatable {
    case files
    case clipboard
}

@MainActor
private final class ShelfFlippedView: NSView {
    override var isFlipped: Bool { true }
}

@MainActor
private final class ShelfPassthroughView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
final class ShelfCanvas: ShelfDropView {
    override var isFlipped: Bool { true }
    weak var owner: ShelfController?
    var neck: CGFloat = 100
    var floating = false
    var cameraHeight: CGFloat = 0
    var compactExtension: CGFloat = 0
    var compactRight: CGFloat = 0
    weak var compactCaption: NSView?

    private let shoulderClip = ShelfPassthroughView()
    private let shoulderInner = ShelfFlippedView()
    private let shoulderFadeWrap = ShelfFlippedView()
    private let shoulderVerticalFade = CAGradientLayer()
    private let shoulderFeather = CAGradientLayer()
    private let shoulderMask = CAShapeLayer()
    private let shoulderGlass = NSGlassEffectView()
    private let shoulderLens = ShelfFlippedView()
    private let shoulderShade = CAGradientLayer()
    private let shoulderCameraCore = CAGradientLayer()
    private let panelShadowLayer = CAShapeLayer()
    private let glassClip = ShelfFlippedView()
    private let glassRimCutout = CAShapeLayer()
    private let glass = NSGlassEffectView()
    private let lens = ShelfFlippedView()
    private let cameraCore = CAGradientLayer()
    private let shade = CAGradientLayer()
    private let glassRimHighlight = CAGradientLayer()
    private let glassRimHighlightMask = CAShapeLayer()
    private let glassRimThickness = CAGradientLayer()
    private let glassRimThicknessMask = CAShapeLayer()
    private let content = ShelfFlippedView()

    private var link: CADisplayLink?
    private var start: CFTimeInterval = 0
    private var duration: CFTimeInterval = 0
    private var progress: CGFloat = 0
    private struct Pose {
        var breadth: CGFloat = 0
        var depth: CGFloat = 0
        var bounce: CGFloat = 0
        var reveal: CGFloat = 0
    }
    private var pose = Pose()
    private var initialPose = Pose()
    private var phase: CGFloat = 0
    private var origin: CGFloat = 0
    private var destination: CGFloat = 0
    private var animationCompletion: (() -> Void)?
    private var reduceMotion = false
    private var opaqueBackdrop = false
    private var backdropTask: Task<Void, Never>?
    fileprivate var lightMaterial = false

    private func monitorBackdrop() {
        backdropTask?.cancel()
        backdropTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, let window = self.window, window.isVisible else { return }
                let brightness = self.opaqueBackdrop ? nil : try? await ShelfBackdrop.brightness(
                    behind: window, topInset: max(68, self.cameraHeight + 44))
                guard !Task.isCancelled else { return }
                let light = brightness.map {
                    ShelfBackdrop.useLightMaterial(brightness: $0, wasLight: self.lightMaterial)
                } ?? false
                self.setLightMaterial(light && !self.opaqueBackdrop)
                try? await Task.sleep(for: .milliseconds(800))
            }
        }
    }

    private func setLightMaterial(_ light: Bool) {
        guard lightMaterial != light || appearance == nil else { return }
        lightMaterial = light
        appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        applyGlassAppearance()
    }
    fileprivate private(set) var mediaPreviews = true
    fileprivate private(set) var dockPreviews = false
    private var dropActive = false
    private var retrieving = false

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
    private struct ShoulderGeom: Equatable {
        var bodyMinX: CGFloat
        var width: CGFloat
        var height: CGFloat
        var reach: CGFloat
        var sHeight: CGFloat
    }
    private struct RimKey: Equatable {
        var width: CGFloat
        var height: CGFloat
        var r: CGFloat
    }
    private var lastShoulderGeom: ShoulderGeom?
    private var lastRimKey: RimKey?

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

    let chromeModel = NotchChromeModel()
    private var headerHost: NSHostingView<AnyView>?
    private var headerBuiltCompact: Bool?
    private let filesBodyView = ShelfFlippedView()
    private var actionBarHost: NSHostingView<AnyView>?
    private let emptyView = ShelfFlippedView()
    private let dropHintView = ShelfFlippedView()
    private var clipboardHost: NSHostingView<AnyView>?
    private var aiQuotaOnlyHost: NSHostingView<AnyView>?
    private var tabTransitionGeneration: Int = 0
    private var cachedFFmpegAvailable: Bool?
    private var lastHasQuotaEmptyState: Bool?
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
                    let hasQuotaNow = self.aiQuotaEnabled && !(self.aiQuotaManager?.visibleSnapshots.isEmpty ?? true)
                    if self.activeTab == .files && self.files.isEmpty && self.lastHasQuotaEmptyState != hasQuotaNow {
                        self.lastHasQuotaEmptyState = hasQuotaNow
                        self.ensureEmptyView(compact: self.notchHeader, windowHeight: self.settledPanelHeight ?? self.bounds.height)
                    }
                    self.syncChromeModel(animated: true)
                }
        }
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

        // Keep glassClip unmasked so macOS 27's native Liquid Glass renders its real
        // optical lensing refraction, perimeter highlights, and soft shadows untouched.
        glassClip.wantsLayer = true
        glassClip.layer?.cornerCurve = .continuous
        glassClip.layer?.masksToBounds = false
        glassClip.layer?.mask = nil
        addSubview(glassClip)

        // Master Liquid Glass outer frame controlled by the Settings slider;
        // inner controls and cards derive a lighter proportional frost (0.62×).
        let glassAppearance = GlassAppearance.shared
        glass.style = glassAppearance.outerNSGlassStyle
        glass.tintColor = glassAppearance.outerNSGlassTint
        if #available(macOS 27.0, *) { glass.effectIsInteractive = true }
        glassClip.addSubview(glass)
        lens.wantsLayer = true
        lens.layer?.masksToBounds = true
        lens.layer?.cornerCurve = .continuous
        glass.contentView = lens
        shade.startPoint = CGPoint(x: 0.5, y: 0)
        shade.endPoint = CGPoint(x: 0.5, y: 1)
        lens.layer?.addSublayer(shade)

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
        glassRimThickness.colors = [0.0, 0.0, 0.14, 0.16].map { NSColor.black.withAlphaComponent($0).cgColor }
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

        content.wantsLayer = true
        content.layer?.masksToBounds = false
        lens.addSubview(content)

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
        shoulderGlass.style = glassAppearance.outerNSGlassStyle
        shoulderGlass.tintColor = glassAppearance.outerNSGlassTint
        shoulderLens.wantsLayer = true
        shoulderLens.layer?.masksToBounds = true
        shoulderGlass.contentView = shoulderLens
        shoulderShade.startPoint = CGPoint(x: 0.5, y: 0)
        shoulderShade.endPoint = CGPoint(x: 0.5, y: 1)
        shoulderLens.layer?.addSublayer(shoulderShade)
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

        for body in [filesBodyView, emptyView, dropHintView] {
            body.wantsLayer = true
            body.layer?.masksToBounds = false
            body.isHidden = true
            content.addSubview(body)
        }

        glassSub = GlassAppearance.shared.$level
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.applyGlassAppearance()
            }

        wireChromeCallbacks()

        addTrackingArea(NSTrackingArea(rect: .zero,
            options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited, .enabledDuringMouseDrag],
            owner: self, userInfo: nil))
        setAccessibilityLabel("文件暂存区")
    }

    private func wireChromeCallbacks() {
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
            guard let self, let first = self.targetURLsForProcessing().first else { return }
            self.onDrawerChange?(self.pinnedAIQuotaFallback)
            self.owner?.processor.convertVideo(url: first, to: target)
        }
        chromeModel.onCompressVideo = { [weak self] preset, mute in
            guard let self, let first = self.targetURLsForProcessing().first else { return }
            self.onDrawerChange?(self.pinnedAIQuotaFallback)
            self.owner?.processor.compressVideo(url: first, preset: preset, mute: mute)
        }
        chromeModel.onConvertAudioFormat = { [weak self] format in
            guard let self, let first = self.targetURLsForProcessing().first else { return }
            self.onDrawerChange?(self.pinnedAIQuotaFallback)
            self.owner?.processor.convertAudio(url: first, to: format)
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
        return super.hitTest(point)
    }

    func stopAnimation() {
        backdropTask?.cancel()
        backdropTask = nil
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
    }

    func expand(retrieving: Bool = false) {
        monitorBackdrop()
        self.retrieving = retrieving
        morphing = false
        morphCompletion = nil
        settledPanelHeight = bounds.height
        animate(to: 1, completion: nil)
    }

    func retract(completion: @escaping () -> Void) {
        backdropTask?.cancel()
        backdropTask = nil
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
        destination = 1
        progress = 1
        phase = 1
        pose = Pose(breadth: 1, depth: 1, bounce: 0, reveal: 1)
        animationCompletion = nil
    }

    // A display link exists only while the surface is transitioning. All other updates
    // come from the drag session, mouse events and thumbnail completions.
    private func animate(to target: CGFloat, completion: (() -> Void)?) {
        animationCompletion = completion
        origin = progress
        initialPose = pose
        phase = 0
        destination = target
        reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        start = CACurrentMediaTime()
        let opening = retrieving ? 0.27 : 0.31
        let remaining = target == 1 ? 1 - pose.depth : pose.depth
        duration = reduceMotion ? 0.095 : (target == 1 ? opening : 0.185) * (0.52 + 0.48 * remaining)
        if origin == target {
            phase = 1
            render()
            finish()
            return
        }
        ensureDisplayLink()
        render()
    }

    @objc private func tick() {
        let now = CACurrentMediaTime()
        if morphing {
            let elapsed = (now - morphStart) / morphDuration
            if elapsed >= 1 {
                morphing = false
                settledPanelHeight = morphToHeight
                render()
                let cb = morphCompletion
                morphCompletion = nil
                if link != nil && animationCompletion == nil {
                    link?.invalidate()
                    link = nil
                }
                cb?()
            } else {
                render()
            }
            return
        }
        let elapsed = (now - start) / duration
        phase = min(elapsed, 1)
        progress = origin + (destination - origin) * phase
        render()
        if elapsed >= 1 { finish() }
    }

    private func finish() {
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

    private func easeOutCubic(_ x: CGFloat) -> CGFloat {
        let u = min(1, max(0, x))
        return 1 - pow(1 - u, 3)
    }

    // Lively native macOS damped harmonic spring (ζ = 0.84, ω = 15.0) normalized so f(0)=0, f(1)=1.
    private func springCurve(_ t: CGFloat) -> CGFloat {
        let u = Double(min(1, max(0, t)))
        if u <= 0 { return 0 }
        if u >= 1 { return 1 }
        if reduceMotion { return smooth(CGFloat(u)) }
        let zeta = 0.84
        let omega = 15.0
        let wd = omega * sqrt(1 - zeta * zeta)
        func raw(_ x: Double) -> Double {
            1.0 - exp(-zeta * omega * x) * (cos(wd * x) + (zeta / sqrt(1 - zeta * zeta)) * sin(wd * x))
        }
        let norm = raw(1.0)
        return CGFloat(raw(u) / norm)
    }

    // One moving lens. Its shoulders lead its depth, and the highlight settles
    // around an already stationary file row. A reversal starts from the actual
    // rendered dimensions, including any remaining overshoot.
    private func surface(at t: CGFloat) -> Pose {
        if reduceMotion { return Pose(breadth: 1, depth: 1, reveal: 1) }
        let from = initialPose
        if destination == 0 {
            return Pose(breadth: from.breadth * (1 - easeOutCubic((t - 0.04) / 0.96)),
                        depth: from.depth * (1 - easeOutCubic(t / 0.96)),
                        bounce: from.bounce * (1 - easeOutCubic(t / 0.35)),
                        reveal: from.reveal * (1 - easeOutCubic(t / 0.46)))
        }
        let side = springCurve(min(1, t / (retrieving ? 0.72 : 0.82)))
        let down = springCurve(min(1, max(0, (t - 0.025) / (retrieving ? 0.78 : 0.92))))
        let appear = easeOutCubic((t - (retrieving ? 0.04 : 0.08)) / 0.32)
        let response = smooth((t - 0.18) / 0.24) * (1 - smooth((t - 0.42) / 0.34))
        return Pose(breadth: from.breadth + (1 - from.breadth) * side,
                    depth: from.depth + (1 - from.depth) * down,
                    bounce: from.bounce * (1 - smooth(t / 0.40)) + response * (1 - from.depth) * 0.65,
                    reveal: from.reveal + (1 - from.reveal) * appear)
    }

    private var contentArea: NSRect {
        if !dropActive { return bounds }
        return NSRect(x: 0, y: cameraHeight, width: bounds.width, height: max(0, bounds.height - cameraHeight))
    }

    private func updateGlassRimCutout(width: CGFloat, height: CGFloat, extra: CGFloat, reach: CGFloat) {
        let trim: CGFloat = 3.0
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
        let overlap: CGFloat = 5.5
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
        shoulderMask.frame = CGRect(x: 0, y: 0, width: totalWidth, height: endY)
        shoulderMask.path = path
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
        let spring = morphing ? 0.0 : pose.bounce
        let finalWidth = bounds.width - (floating ? 38 : 56)
        let right = compactRight * (1 - breadth)
        let width = neck + (finalWidth - neck) * breadth + 3.2 * spring + right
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
            let scale = window?.backingScaleFactor ?? 2
            height = max(1, ((totalH - ShelfLayout.shadowPadBottom) * scale).rounded() / scale)
        } else {
            let targetTotal = settledPanelHeight ?? bounds.height
            height = max(1, initial + (targetTotal - ShelfLayout.shadowPadBottom - initial) * depth + 4.2 * spring)
        }
        currentRenderedHeight = height
        let r = floating ? min(26, height / 2) : min(14 + 12 * depth, height / 2)
        let extra: CGFloat = floating ? 0 : 60
        let bodyMinX = (bounds.width - width + right) / 2
        let rect = NSRect(x: bodyMinX, y: -extra, width: width, height: height + extra)
        currentGlassRect = NSRect(x: bodyMinX, y: 0, width: width, height: height)
        glassClip.frame = rect
        glassClip.layer?.cornerRadius = r
        panelShadowLayer.frame = rect
        let rimKey = RimKey(width: width, height: height + extra, r: r)
        glass.frame = glassClip.bounds
        glass.cornerRadius = r
        lens.frame = glass.bounds
        lens.layer?.cornerRadius = r
        shade.frame = CGRect(x: 0, y: extra, width: width, height: height)
        if lastRimKey != rimKey {
            lastRimKey = rimKey
            panelShadowLayer.shadowPath = CGPath(roundedRect: CGRect(origin: .zero, size: rect.size),
                                                 cornerWidth: r, cornerHeight: r, transform: nil)
            // Span rim layers across full lens.bounds so top rounded corners remain offscreen (-60pt),
            // preventing any faint inward top-corner arc above the header controls.
            let rimBounds = lens.bounds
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
        // Match the idle external capsule at both ends. Grow the material
        // and its gradient with the lens, independent of the file hit areas.
        let material = floating && !opaqueBackdrop ? smooth(depth) : 1
        let idle = ShelfLayout.compactGlassOpacity
        glassClip.alphaValue = idle + (1 - idle) * material
        panelShadowLayer.opacity = Float(glassClip.alphaValue)
        shade.opacity = Float(material)
        let rimAlpha: Float = opaqueBackdrop ? 0 : Float(glassClip.alphaValue)
        glassRimThickness.opacity = rimAlpha
        glassRimHighlight.opacity = rimAlpha
        if let caption = compactCaption {
            caption.setFrameOrigin(NSPoint(x: (bounds.width - caption.frame.width) / 2, y: 0))
            caption.alphaValue = compactExtension > 0 ? 1 - smooth(depth / 0.46) : 0
        }
        shoulderClip.isHidden = floating
        cameraCore.isHidden = floating
        if floating {
            glassClip.layer?.mask = nil
        } else {
            let radiusX = max(neck * 1.95, width * 0.74)
            let radiusY = min(height * 0.94, max(cameraHeight * 3.85, height * 0.50)) + compactExtension * (1 - breadth)
            cameraCore.frame = CGRect(x: width / 2 - radiusX, y: extra, width: radiusX * 2, height: radiusY)
            // Smooth black top bezel fading down into clear Liquid Glass, paired with radial dome.
            let topBand = min(0.44, (cameraHeight * 1.02) / max(1, height))
            shade.locations = [0, NSNumber(value: topBand * 0.45), NSNumber(value: topBand),
                               NSNumber(value: topBand * 1.45), 1.0]

            let reach = min(max(0, bodyMinX), 10 + 4 * breadth)
            let rimFadeSpan = min(110, max(0, height - reach - r))
            let sHeight = extra + reach + rimFadeSpan
            let sGeom = ShoulderGeom(bodyMinX: bodyMinX, width: width, height: height, reach: reach, sHeight: sHeight)
            shoulderClip.alphaValue = glassClip.alphaValue
            if lastShoulderGeom != sGeom {
                lastShoulderGeom = sGeom
                updateGlassRimCutout(width: width, height: height, extra: extra, reach: reach)
                glassClip.layer?.mask = glassRimCutout
                let sRect = NSRect(x: bodyMinX - reach, y: -extra, width: width + reach * 2, height: sHeight)
                shoulderClip.frame = sRect
                shoulderInner.frame = shoulderClip.bounds
                shoulderFeather.frame = shoulderInner.bounds
                let w = max(1, sRect.width)
                let l1 = min(0.45, (reach + 3.0) / w)
                let l2 = min(0.49, (reach + 5.5) / w)
                let r2 = max(0.51, (w - reach - 5.5) / w)
                let r1 = max(0.55, (w - reach - 3.0) / w)
                shoulderFeather.locations = [0.0, NSNumber(value: l1), NSNumber(value: l2),
                                             NSNumber(value: r2), NSNumber(value: r1), 1.0]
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
                shoulderShade.locations = shade.locations
                shoulderShade.opacity = shade.opacity
                shoulderCameraCore.frame = CGRect(x: 24 + sRect.width / 2 - radiusX, y: extra + 24, width: radiusX * 2, height: radiusY)
                updateShoulderMask(totalWidth: sRect.width, extra: extra, reach: reach, fadeSpan: rimFadeSpan)
            }
        }
        let showingHeader = !dropActive
        let reveal = morphing ? 1.0 : pose.reveal
        content.alphaValue = reveal
        // Keep the panel content fixed to the screen while the glass opens around it.
        // The lens clips both material overlays and controls to the same shape.
        content.frame = contentArea.offsetBy(dx: -rect.minX, dy: extra - (showingHeader ? 0 : 6 * (1 - reveal)))
        alphaValue = reduceMotion ? (morphing ? 1 : progress) : (!floating || destination == 1 || compactExtension > 0 || morphing ? 1 : min(1, progress * 8))
    }

    func settleAfterTrim() {
        settledPanelHeight = bounds.height
        render()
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
        ShelfTooltipPanel.shared.hide()
        clearTiles()
        actionBarHost?.removeFromSuperview()
        actionBarHost = nil
        filesBodyView.subviews.forEach { $0.removeFromSuperview() }
        filesBodyView.isHidden = true
        emptyView.subviews.forEach { $0.removeFromSuperview() }
        emptyView.isHidden = true
        dropHintView.subviews.forEach { $0.removeFromSuperview() }
        dropHintView.isHidden = true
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
        glass.style = opaqueBackdrop ? .regular : appearance.outerNSGlassStyle
        glass.tintColor = opaqueBackdrop ? NSColor(white: 0.17, alpha: 1) : appearance.outerNSGlassTint
        shoulderShade.colors = shade.colors
        shoulderGlass.style = opaqueBackdrop ? .regular : appearance.outerNSGlassStyle
        shoulderGlass.tintColor = opaqueBackdrop ? NSColor(white: 0.17, alpha: 1) : appearance.outerNSGlassTint
    }

    private func applyGlassAppearance() {
        let appearance = GlassAppearance.shared
        if !opaqueBackdrop {
            glass.style = appearance.outerNSGlassStyle
            glass.tintColor = appearance.outerNSGlassTint
            shoulderGlass.style = appearance.outerNSGlassStyle
            shoulderGlass.tintColor = appearance.outerNSGlassTint
        }
        for view in [dropHintView, emptyView] {
            stylePrompt(view.subviews.first as? NSGlassEffectView)
        }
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

    private var edgeInset: CGFloat { (floating ? 19 : 24) + 14 }

    private func ensureHeader(compact: Bool) {
        let headerH: CGFloat = compact ? cameraHeight : 36
        if let existing = headerHost, headerBuiltCompact == compact {
            existing.frame = NSRect(x: 0, y: 0, width: bounds.width, height: headerH)
            existing.isHidden = false
            return
        }
        headerHost?.removeFromSuperview()
        let host = FirstMouseHostingView(rootView: AnyView(
            NotchHeaderGlassView(model: chromeModel, cameraHeight: cameraHeight, compact: compact, horizontalPadding: edgeInset)
        ))
        host.wantsLayer = true
        host.layer?.masksToBounds = false
        host.frame = NSRect(x: 0, y: 0, width: bounds.width, height: headerH)
        content.addSubview(host)
        host.appearance = compact ? NSAppearance(named: .darkAqua) : nil
        headerHost = host
        headerBuiltCompact = compact
    }

    private func stylePrompt(_ pill: NSGlassEffectView?) {
        guard let pill else { return }
        let light = lightMaterial && !opaqueBackdrop
        let ink: NSColor = light ? .black : .white
        pill.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        pill.style = GlassAppearance.shared.nsGlassStyle
        pill.tintColor = GlassAppearance.shared.nsCardTint(light: light)
        // Keep the prompt readable over the dark notch gradient and when
        // Reduce Transparency is on. Refresh cached views on each change.
        pill.contentView?.layer?.backgroundColor = (light ? NSColor.white : .black)
            .withAlphaComponent(opaqueBackdrop ? 0.85 : 0.20).cgColor
        for view in pill.contentView?.subviews ?? [] {
            (view as? NSTextField)?.textColor = ink
            (view as? NSImageView)?.contentTintColor = ink
        }
    }

    private func ensureDropHint() {
        if dropHintView.subviews.isEmpty {
            let pill = NSGlassEffectView()
            pill.cornerRadius = 18

            let inner = ShelfFlippedView()
            inner.wantsLayer = true
            inner.layer?.cornerRadius = 18
            inner.layer?.cornerCurve = .continuous
            inner.layer?.masksToBounds = true
            let symbol = NSImageView()
            symbol.image = NSImage(systemSymbolName: "tray.and.arrow.down.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 22, weight: .medium))
            symbol.imageScaling = .scaleProportionallyDown
            symbol.contentTintColor = .labelColor
            symbol.frame = NSRect(x: 84, y: 10, width: 32, height: 24)
            inner.addSubview(symbol)

            let prompt = NSTextField(labelWithString: "松开即可暂存")
            prompt.alignment = .center
            prompt.font = .systemFont(ofSize: 14, weight: .semibold)
            prompt.textColor = .labelColor
            prompt.frame = NSRect(x: 10, y: 38, width: 180, height: 20)
            inner.addSubview(prompt)

            pill.contentView = inner
            dropHintView.addSubview(pill)
        }
        dropHintView.frame = NSRect(origin: .zero, size: contentArea.size)
        let pillW: CGFloat = 200
        let pillH: CGFloat = 68
        let pill = dropHintView.subviews.first as? NSGlassEffectView
        stylePrompt(pill)
        pill?.frame = NSRect(x: ((contentArea.width - pillW) / 2).rounded(), y: ((contentArea.height - ShelfLayout.shadowPadBottom - pillH) / 2).rounded(), width: pillW, height: pillH)
        pill?.contentView?.frame = NSRect(x: 0, y: 0, width: pillW, height: pillH)
    }

    private func ensureEmptyView(compact: Bool, windowHeight: CGFloat) {
        if emptyView.subviews.isEmpty {
            let pill = NSGlassEffectView()
            pill.cornerRadius = 16

            let inner = ShelfFlippedView()
            inner.wantsLayer = true
            inner.layer?.cornerRadius = 16
            inner.layer?.cornerCurve = .continuous
            inner.layer?.masksToBounds = true
            let symbol = NSImageView()
            symbol.image = NSImage(systemSymbolName: "tray.and.arrow.down.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 18, weight: .medium))
            symbol.imageScaling = .scaleProportionallyDown
            symbol.contentTintColor = NSColor.labelColor.withAlphaComponent(0.95)
            symbol.frame = NSRect(x: 99, y: 10, width: 26, height: 22)
            inner.addSubview(symbol)

            let prompt = NSTextField(labelWithString: "将文件拖到这里暂存与处理")
            prompt.alignment = .center
            prompt.font = .systemFont(ofSize: 12.5, weight: .medium)
            prompt.textColor = NSColor.labelColor.withAlphaComponent(0.95)
            prompt.frame = NSRect(x: 10, y: 34, width: 204, height: 18)
            inner.addSubview(prompt)

            pill.contentView = inner
            emptyView.addSubview(pill)
        }
        let headerBottom: CGFloat = compact ? cameraHeight + 4 : 38
        let hasQuota = aiQuotaEnabled && !(aiQuotaManager?.visibleSnapshots.isEmpty ?? true)
        lastHasQuotaEmptyState = hasQuota
        let baseEmptyWindowH: CGFloat = (compact ? (ShelfLayout.notchEmptyHeight + cameraHeight) : ShelfLayout.emptyHeight) + (hasQuota ? 24 : 0)
        let baseEmptyBodyH: CGFloat = max(60, baseEmptyWindowH - headerBottom)
        emptyView.frame = NSRect(x: 0, y: headerBottom, width: bounds.width, height: max(baseEmptyBodyH, windowHeight - ShelfLayout.shadowExtraBottom - headerBottom))
        let bottomReserved: CGFloat = hasQuota ? 44 : 0
        let pillW: CGFloat = 224
        let pillH: CGFloat = 56
        let pill = emptyView.subviews.first as? NSGlassEffectView
        stylePrompt(pill)
        pill?.frame = NSRect(
            x: ((bounds.width - pillW) / 2).rounded(),
            y: max(4, ((baseEmptyBodyH - bottomReserved - 4 - pillH) / 2).rounded()),
            width: pillW,
            height: pillH
        )
        pill?.contentView?.frame = NSRect(x: 0, y: 0, width: pillW, height: pillH)
        if hasQuota {
            let barH: CGFloat = NotchActionBarGlassView.hostHeight
            let barFrame = NSRect(x: edgeInset, y: baseEmptyBodyH - 46, width: bounds.width - edgeInset * 2, height: barH)
            if let existingBar = actionBarHost {
                existingBar.frame = barFrame
                if existingBar.superview !== emptyView {
                    emptyView.addSubview(existingBar)
                }
                existingBar.isHidden = false
            } else {
                let host = FirstMouseHostingView(rootView: AnyView(NotchActionBarGlassView(model: chromeModel)))
                host.wantsLayer = true
                host.layer?.masksToBounds = false
                host.frame = barFrame
                emptyView.addSubview(host)
                actionBarHost = host
            }
        } else if actionBarHost?.superview === emptyView {
            actionBarHost?.isHidden = true
        }
    }

    private func ensureAIQuotaOnlyHost(compact: Bool, windowHeight: CGFloat) {
        let topY: CGFloat = compact ? cameraHeight + 10 : 44
        let bottomPad: CGFloat = 14
        let sidePad: CGFloat = edgeInset
        let targetH = max(84, windowHeight - ShelfLayout.shadowExtraBottom - topY - bottomPad)
        let targetFrame = NSRect(x: sidePad, y: topY, width: bounds.width - sidePad * 2, height: targetH)
        if let existing = aiQuotaOnlyHost {
            existing.frame = targetFrame
            return
        }
        let host = FirstMouseHostingView(rootView: AnyView(NotchAIQuotaOnlyView(model: chromeModel)))
        host.wantsLayer = true
        host.layer?.masksToBounds = false
        host.frame = targetFrame
        content.addSubview(host)
        aiQuotaOnlyHost = host
    }

    private func ensureClipboardHost(compact: Bool, windowHeight: CGFloat) {
        guard let clipboardManager else { return }
        let topY: CGFloat = compact ? cameraHeight + 12 : 44
        let bottomPad: CGFloat = 14
        let sidePad: CGFloat = edgeInset
        let baseWinH = compact ? (ShelfLayout.notchClipboardHeight + cameraHeight) : ShelfLayout.clipboardHeight
        let baseHostH = baseWinH - topY - bottomPad
        let listHeight = max(120, baseHostH - 80)
        let targetSize = NSSize(width: bounds.width - sidePad * 2, height: max(baseHostH, windowHeight - ShelfLayout.shadowExtraBottom - topY - bottomPad))
        if let existing = clipboardHost {
            existing.frame = NSRect(x: sidePad, y: topY, width: targetSize.width, height: targetSize.height)
            return
        }
        let view = NotchClipboardView(
            manager: clipboardManager,
            state: clipboardState,
            chromeModel: chromeModel,
            listHeight: listHeight,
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
        let headerBottom: CGFloat = compact ? cameraHeight : 36
        filesBodyView.frame = NSRect(x: 0, y: headerBottom, width: bounds.width, height: max(80, windowHeight - headerBottom))

        let ids = files.map(\.id)
        let canReuseTiles = !tiles.isEmpty
            && filesBuiltIDs == ids
            && filesBuiltPage == page
            && filesBuiltPreviews == mediaPreviews
            && filesBuiltDock == dockPreviews
            && filesBuiltCompact == compact
            && tiles.allSatisfy({ $0.displayedURL == $0.file.displayURL })

        if !canReuseTiles {
            clearTiles()
            filesBodyView.subviews.forEach { if $0 !== actionBarHost { $0.removeFromSuperview() } }

            let paged = files.count > pageSize
            let totalPages = (files.count + pageSize - 1) / pageSize
            let visible = files.dropFirst(page * pageSize).prefix(pageSize)
            let sideMargin: CGFloat = paged ? 58 : 37
            let pitch: CGFloat = (bounds.width - sideMargin * 2) / CGFloat(pageSize)
            let left = (bounds.width - CGFloat(visible.count) * pitch) / 2
            let tileY: CGFloat = compact ? 2 : 0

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
                ))
                prevHost.wantsLayer = true
                prevHost.layer?.masksToBounds = false
                prevHost.frame = NSRect(x: 26, y: tileY + 34, width: 28, height: 28)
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
                ))
                nextHost.wantsLayer = true
                nextHost.layer?.masksToBounds = false
                nextHost.frame = NSRect(x: bounds.width - 54, y: tileY + 34, width: 28, height: 28)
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

        let barY = ShelfLayout.actionRowY(compact: compact)
        let barFrame = NSRect(x: edgeInset, y: barY, width: bounds.width - edgeInset * 2, height: NotchActionBarGlassView.hostHeight)
        if let existingBar = actionBarHost {
            existingBar.frame = barFrame
            if existingBar.superview !== filesBodyView {
                filesBodyView.addSubview(existingBar)
            }
            existingBar.isHidden = false
        } else {
            let host = FirstMouseHostingView(rootView: AnyView(NotchActionBarGlassView(model: chromeModel)))
            host.wantsLayer = true
            host.layer?.masksToBounds = false
            host.frame = barFrame
            filesBodyView.addSubview(host)
            actionBarHost = host
        }
        refreshSelection()
        refreshProcessorBar()
    }

    func present(files incomingFiles: [ShelfFile], incoming: Bool, dropped: Bool = false, reusePage: Bool = false) {
        let opaque = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let previews = UserDefaults.standard.object(forKey: "shelf.mediaPreviews") as? Bool ?? true
        let dock = UserDefaults.standard.bool(forKey: "shelf.dockPreviews")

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
        if opaque || appearance == nil || !CGPreflightScreenCaptureAccess() {
            setLightMaterial(false)
        }
        mediaPreviews = previews
        dockPreviews = dock
        if !morphing {
            settledPanelHeight = bounds.height
        }
        content.frame = contentArea
        applyShadePalette()

        let quickDrop = dropped && link != nil && destination == 1 && pose.depth < 0.98
        if quickDrop {
            retrieving = true
            animate(to: 1, completion: nil)
        }

        let compact = notchHeader
        if incoming {
            headerHost?.isHidden = true
            filesBodyView.isHidden = true
            emptyView.isHidden = true
            clipboardHost?.isHidden = true
            aiQuotaOnlyHost?.isHidden = true
            ensureDropHint()
            dropHintView.alphaValue = 1
            dropHintView.isHidden = false
        } else {
            dropHintView.isHidden = true
            ensureHeader(compact: compact)
            let winH = settledPanelHeight ?? bounds.height
            if isAIQuotaOnlyMode {
                filesBodyView.isHidden = true
                emptyView.isHidden = true
                clipboardHost?.isHidden = true
                ensureAIQuotaOnlyHost(compact: compact, windowHeight: winH)
                aiQuotaOnlyHost?.alphaValue = 1
                aiQuotaOnlyHost?.isHidden = false
            } else if activeTab == .clipboard {
                filesBodyView.isHidden = true
                emptyView.isHidden = true
                aiQuotaOnlyHost?.isHidden = true
                ensureClipboardHost(compact: compact, windowHeight: winH)
                clipboardHost?.alphaValue = 1
                clipboardHost?.isHidden = false
            } else if files.isEmpty {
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
        }
        if quickDrop { tick() } else { render() }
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
        tabTransitionGeneration &+= 1
        let gen = tabTransitionGeneration
        let outgoingView = (aiQuotaOnlyHost != nil && aiQuotaOnlyHost?.isHidden == false) ? aiQuotaOnlyHost : bodyView(for: activeTab)
        let compact = !floating && !dropActive
        dropActive = false
        activeTab = tab
        activeDrawer = drawer
        files = incomingFiles
        selected.formIntersection(Set(files.map(\.id)))
        page = min(page, max(0, (files.count - 1) / pageSize))
        reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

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
        ensureDisplayLink()

        // Crossfade + subtle vertical slide inside the lens clip.
        if let out = outgoingView, out !== incomingView, !out.isHidden {
            let outY: CGFloat = compact ? (out === clipboardHost ? cameraHeight + 12 : (out === emptyView ? cameraHeight + 4 : (out === aiQuotaOnlyHost ? cameraHeight + 10 : cameraHeight))) : (out === filesBodyView ? 36 : (out === emptyView ? 38 : 44))
            let canonicalOutOrigin = NSPoint(x: out.frame.origin.x, y: outY)
            if reduceMotion {
                out.isHidden = true
                out.alphaValue = 1
                out.setFrameOrigin(canonicalOutOrigin)
            } else {
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.10
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    out.animator().alphaValue = 0
                    out.animator().setFrameOrigin(NSPoint(x: canonicalOutOrigin.x, y: canonicalOutOrigin.y - 6))
                }, completionHandler: { [weak self, weak out] in
                    MainActor.assumeIsolated {
                        guard let self, let out, self.tabTransitionGeneration == gen else { return }
                        if self.bodyView(for: self.activeTab) !== out {
                            out.isHidden = true
                        }
                        out.setFrameOrigin(canonicalOutOrigin)
                        out.alphaValue = 1
                    }
                })
            }
        }

        if let incoming = incomingView {
            let finalOrigin = incoming.frame.origin
            incoming.isHidden = false
            if reduceMotion {
                incoming.alphaValue = 1
                incoming.setFrameOrigin(finalOrigin)
            } else {
                incoming.alphaValue = 0
                incoming.setFrameOrigin(NSPoint(x: finalOrigin.x, y: finalOrigin.y + 8))
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self, weak incoming] in
                    guard let self, let incoming, self.tabTransitionGeneration == gen, !incoming.isHidden else { return }
                    NSAnimationContext.runAnimationGroup { ctx in
                        ctx.duration = 0.22
                        ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                        incoming.animator().alphaValue = 1
                        incoming.animator().setFrameOrigin(finalOrigin)
                    }
                }
            }
        }

        render()
    }

    func refreshLayoutForModuleChange(targetWindowHeight: CGFloat, completion: @escaping () -> Void) {
        ShelfTooltipPanel.shared.hide()
        tabTransitionGeneration &+= 1
        let compact = !floating && !dropActive
        let startTotal = currentRenderedHeight > 0 ? currentRenderedHeight + ShelfLayout.shadowPadBottom : bounds.height
        let collapsing = targetWindowHeight < startTotal
        reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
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
        } else if files.isEmpty {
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
        ensureDisplayLink()
        render()
    }

    func morphDrawerAnimated(to drawer: NotchDrawerMode?, targetWindowHeight: CGFloat, completion: @escaping () -> Void) {
        ShelfTooltipPanel.shared.hide()
        cachedFFmpegAvailable = nil
        let compact = !floating && !dropActive
        let startTotal = currentRenderedHeight > 0 ? currentRenderedHeight + ShelfLayout.shadowPadBottom : bounds.height
        let collapsing = targetWindowHeight < startTotal
        activeDrawer = drawer
        reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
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
        ensureDisplayLink()
        render()
    }

    func handleClipboardKeyEvent(_ event: NSEvent) -> Bool {
        guard activeTab == .clipboard, let clipboardManager else { return false }
        let list = clipboardState.filtered(from: clipboardManager.items)
        switch event.keyCode {
        case 53: // Esc
            closeShelf()
            return true
        case 125: // Down
            clipboardState.moveSelection(delta: 1, count: list.count)
            return true
        case 126: // Up
            clipboardState.moveSelection(delta: -1, count: list.count)
            return true
        case 36, 76: // Return / Enter
            guard !list.isEmpty else { return true }
            let idx = min(max(0, clipboardState.selectedIndex), list.count - 1)
            let plain = event.modifierFlags.contains(.shift)
            clipboardManager.pasteItem(list[idx], plainTextOnly: plain)
            return true
        default:
            return false
        }
    }

    private var notchHeader: Bool { !floating && !dropActive }

    func syncChromeModel(animated: Bool) {
        let showClear: Bool
        let clearHint: String
        if isAIQuotaOnlyMode {
            showClear = false
            clearHint = ""
        } else if activeTab == .files && filesEnabled && !files.isEmpty {
            showClear = true
            clearHint = "清空暂存区列表（不会删除磁盘原文件）"
        } else if activeTab == .clipboard, let cm = clipboardManager, cm.items.contains(where: { !$0.isPinned }) {
            showClear = true
            clearHint = "清空未置顶的剪贴板记录"
        } else {
            showClear = false
            clearHint = ""
        }

        let urls = targetURLsForProcessing()
        let actions = FileTypeDetector.actions(for: urls)
        let quotaSnaps = aiQuotaEnabled ? (aiQuotaManager?.visibleSnapshots ?? []) : []
        let maxPrimary = quotaSnaps.isEmpty ? 4 : 3
        let primary: [FileProcessAction]
        let overflow: [FileProcessAction]
        if actions.count <= maxPrimary {
            primary = actions
            overflow = []
        } else {
            primary = Array(actions.prefix(maxPrimary))
            overflow = Array(actions.dropFirst(maxPrimary))
        }

        let processor = owner?.processor
        let msg = processor?.statusMessage
        let prog = processor?.progress
        let isErr = processor?.isError ?? false
        let canCopy = (processor != nil && !processor!.isBusy && !processor!.isError && !processor!.lastProcessedURLs.isEmpty)
        let singleExt = urls.count == 1 ? urls[0].pathExtension.lowercased() : ""
        let hasFFmpeg: Bool
        if let cachedFFmpegAvailable {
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
            if chromeModel.primaryActions != primary { chromeModel.primaryActions = primary }
            if chromeModel.overflowActions != overflow { chromeModel.overflowActions = overflow }
            if chromeModel.activeDrawer != activeDrawer { chromeModel.activeDrawer = activeDrawer }
            if chromeModel.currentFileExtension != singleExt { chromeModel.currentFileExtension = singleExt }
            if chromeModel.ffmpegAvailable != hasFFmpeg { chromeModel.ffmpegAvailable = hasFFmpeg }
            if chromeModel.statusMessage != msg { chromeModel.statusMessage = msg }
            if chromeModel.statusProgress != prog { chromeModel.statusProgress = prog }
            if chromeModel.statusIsError != isErr { chromeModel.statusIsError = isErr }
            if chromeModel.canCopyResult != canCopy { chromeModel.canCopyResult = canCopy }
        }

        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let anim: Animation = activeDrawer == nil ? .easeOut(duration: 0.19) : .spring(duration: 0.26, bounce: 0.14)
            withAnimation(anim) {
                apply()
            }
        } else {
            apply()
        }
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
        let chosen = selected.isEmpty ? files : files.filter { selected.contains($0.id) }
        return chosen.map(\.displayURL)
    }

    private func refreshSelection() {
        for tile in tiles { tile.highlight(selected.contains(tile.file.id)) }
        syncChromeModel(animated: true)
    }

    func refreshProcessorBar() {
        syncChromeModel(animated: true)
    }

    fileprivate func export(_ id: UUID) -> [(UUID, URL)] {
        let ids: Set<UUID> = selected.contains(id) ? selected : [id]
        let values: [(UUID, URL)] = files.compactMap { file in
            guard ids.contains(file.id), let url = file.resolved,
                  file.fromDock || ShelfFile.usesPathOnly(url) || FileManager.default.fileExists(atPath: url.path) else { return nil }
            return (file.id, url)
        }
        guard values.count == ids.count else {
            return []
        }
        guard owner?.beginExport(ids) == true else { return [] }
        return values
    }
}

@MainActor
private final class ShelfTile: NSView, NSDraggingSource {
    let file: ShelfFile
    let displayedURL: URL
    private let tileGlass = NSGlassEffectView()
    private let selection = CALayer()
    weak var shelf: ShelfCanvas?
    private weak var controller: ShelfController?
    private let image = NSImageView(frame: .zero)
    private let closeButton = CircularCloseButton(hint: "移出暂存区，保留原文件", tooltipAbove: false, idleAlpha: 0.55)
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

    init(file: ShelfFile, shelf: ShelfCanvas) {
        self.file = file
        displayedURL = file.displayURL
        self.shelf = shelf
        controller = shelf.owner
        let side: CGFloat = 86
        let cardRect = NSRect(x: 4, y: 5, width: side, height: side)
        super.init(frame: NSRect(x: 0, y: 0, width: side + 8, height: cardRect.maxY + 1))
        wantsLayer = true
        layer?.masksToBounds = false
        let appearance = GlassAppearance.shared
        tileGlass.frame = cardRect
        tileGlass.style = appearance.nsGlassStyle
        tileGlass.cornerRadius = 14
        tileGlass.tintColor = appearance.nsCardTint(light: shelf.lightMaterial)
        tileGlass.isHidden = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        addSubview(tileGlass)

        selection.frame = cardRect
        selection.cornerRadius = 14
        selection.cornerCurve = .continuous
        selection.borderWidth = 0.75
        selection.isHidden = false
        layer?.addSublayer(selection)
        let url = displayedURL
        setAccessibilityLabel(url.lastPathComponent)
        image.imageScaling = .scaleProportionallyUpOrDown
        image.image = Self.icon(for: url)
        image.frame = NSRect(x: cardRect.minX + 4, y: cardRect.minY + 3, width: side - 8, height: side - 24)
        addSubview(image)
        let label = NSTextField(labelWithString: url.lastPathComponent)
        label.alignment = .center
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.textColor = .labelColor
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.textBackgroundColor.withAlphaComponent(0.55)
        shadow.shadowBlurRadius = 2.0
        shadow.shadowOffset = NSSize(width: 0, height: -0.5)
        label.shadow = shadow
        label.frame = NSRect(x: image.frame.minX, y: image.frame.maxY + 1, width: image.frame.width, height: 16)
        label.lineBreakMode = .byTruncatingMiddle
        addSubview(label)
        closeButton.frame = NSRect(x: bounds.width - CircularCloseButton.diameter, y: 0, width: CircularCloseButton.diameter, height: CircularCloseButton.diameter)
        closeButton.layer?.zPosition = 4
        closeButton.actionHandler = { [weak self] in self?.removeFile() }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited], owner: self))
        addSubview(closeButton)
        updateTileHighlight(animated: false)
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
    func cancelThumbnail() {
        mediaTask?.cancel()
        mediaTask = nil
        if let thumbnail { QLThumbnailGenerator.shared.cancel(thumbnail) }
        thumbnail = nil
    }
    func refreshGlassAppearance() {
        updateTileHighlight(animated: false)
    }
    private func updateTileHighlight(animated: Bool) {
        let opaque = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let appearance = GlassAppearance.shared
        tileGlass.isHidden = opaque
        tileGlass.style = appearance.nsGlassStyle
        CATransaction.begin()
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            CATransaction.setAnimationDuration(0.12)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        } else {
            CATransaction.setDisableActions(true)
        }
        selection.isHidden = false
        let light = shelf?.lightMaterial == true
        let ink: NSColor = light ? .black : .white
        if tileSelected {
            selection.backgroundColor = (opaque ? NSColor(white: 0.28, alpha: 1) : ink.withAlphaComponent(0.16)).cgColor
            selection.borderColor = ink.withAlphaComponent(0.58).cgColor
            selection.borderWidth = 1.0
            tileGlass.tintColor = appearance.nsCardTint(light: light, selected: true)
        } else if tileHovering {
            selection.backgroundColor = (opaque ? NSColor(white: 0.22, alpha: 1) : ink.withAlphaComponent(0.08)).cgColor
            selection.borderColor = ink.withAlphaComponent(0.34).cgColor
            selection.borderWidth = 0.75
            tileGlass.tintColor = appearance.nsCardTint(light: light, hovering: true)
        } else {
            selection.backgroundColor = (opaque ? NSColor(white: 0.16, alpha: 1) : NSColor.clear).cgColor
            selection.borderColor = ink.withAlphaComponent(0.16).cgColor
            selection.borderWidth = 0.75
            tileGlass.tintColor = appearance.nsCardTint(light: light)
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
    @objc private func removeFile() { controller?.remove([file.id]) }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let view = super.hitTest(point) else { return nil }
        if view === closeButton || view.isDescendant(of: closeButton) { return view }
        return self
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        down = event
        shelf?.select(file.id, flags: event.modifierFlags)
    }
    override func mouseUp(with event: NSEvent) {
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
            let icon = id == file.id ? image.image : Self.icon(for: url)
            item.setDraggingFrame(NSRect(x: center.x - 24, y: center.y - 24, width: 48, height: 48),
                                  contents: icon)
            return item
        }
        let session = beginDraggingSession(with: items, event: down, source: self)
        session.draggingFormation = .stack
        session.animatesToStartingPositionsOnCancelOrFail = true
    }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy, .move, .link, .generic] : []
    }
    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { false }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        controller?.endExport(operation)
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        if FileTypeDetector.isImage(displayedURL) {
            let pinItem = NSMenuItem(title: "悬浮贴图", action: #selector(pinTileImage), keyEquivalent: "")
            pinItem.target = self
            menu.addItem(pinItem)
            let cutoutItem = NSMenuItem(title: "一键抠图", action: #selector(removeTileBackground), keyEquivalent: "")
            cutoutItem.target = self
            menu.addItem(cutoutItem)
            menu.addItem(.separator())
        }
        let copyItem = NSMenuItem(title: "复制文件", action: #selector(copyTileFile), keyEquivalent: "")
        copyItem.target = self
        menu.addItem(copyItem)
        let revealItem = NSMenuItem(title: "在访达中显示", action: #selector(revealTileInFinder), keyEquivalent: "")
        revealItem.target = self
        menu.addItem(revealItem)
        menu.addItem(.separator())
        let removeItem = NSMenuItem(title: "移出暂存区", action: #selector(removeFile), keyEquivalent: "")
        removeItem.target = self
        menu.addItem(removeItem)
        return menu
    }
    @objc private func pinTileImage() { controller?.processor.perform(action: .pinImage, urls: [displayedURL]) }
    @objc private func removeTileBackground() { controller?.processor.perform(action: .removeBackground, urls: [displayedURL]) }
    @objc private func copyTileFile() { FileProcessorCache.copyToPasteboard([displayedURL]) }
    @objc private func revealTileInFinder() { NSWorkspace.shared.activateFileViewerSelecting([displayedURL]) }
}
