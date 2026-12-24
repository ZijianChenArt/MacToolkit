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
final class ShelfCanvas: ShelfDropView {
    override var isFlipped: Bool { true }
    weak var owner: ShelfController?
    var neck: CGFloat = 100
    var floating = false
    var cameraHeight: CGFloat = 0
    var compactExtension: CGFloat = 0
    var compactRight: CGFloat = 0
    weak var compactCaption: NSView?

    private let glassClip = ShelfFlippedView()
    private let glass = NSGlassEffectView()
    private let lens = ShelfFlippedView()
    private let shoulders = CAShapeLayer()
    private let cameraCore = CAGradientLayer()
    private let shade = CAGradientLayer()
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

    let chromeModel = NotchChromeModel()
    private var headerHost: NSHostingView<AnyView>?
    private var headerBuiltCompact: Bool?
    private let filesBodyView = ShelfFlippedView()
    private var actionBarHost: NSHostingView<AnyView>?
    private let emptyView = ShelfFlippedView()
    private let dropHintView = ShelfFlippedView()
    private var clipboardHost: NSHostingView<AnyView>?
    private var clipboardHostSize: NSSize = .zero
    private let pageSize = ShelfLayout.pageSize

    var activeTab: ShelfTab = .files
    var clipboardManager: ClipboardManager? {
        didSet {
            guard clipboardManager !== oldValue else { return }
            clipboardSub?.cancel()
            clipboardSub = clipboardManager?.$items
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    guard let self, self.activeTab == .clipboard else { return }
                    self.syncChromeModel(animated: true)
                }
        }
    }
    let clipboardState = ClipboardPopupState()
    var clipboardEnabled = true
    var screenPinEnabled = true
    var screenPinHotkeyText = "⇧ ⌘ 2"
    var clipboardHotkeyText = "⇧ ⌘ V"
    var onTabChange: ((ShelfTab) -> Void)?
    var onRequestScreenshot: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        layer?.masksToBounds = true

        // Wrap glass in a continuous rounded clip container so macOS 27's ambient
        // key-window shadow never clips as a sharp gray rectangle against bright backdrops.
        glassClip.wantsLayer = true
        glassClip.layer?.cornerCurve = .continuous
        glassClip.layer?.masksToBounds = true
        addSubview(glassClip)

        // Pure native .regular Liquid Glass emerging seamlessly from the physical notch.
        glass.style = .regular
        glass.tintColor = nil
        if #available(macOS 27.0, *) { glass.effectIsInteractive = true }
        glassClip.addSubview(glass)
        lens.wantsLayer = true
        lens.layer?.masksToBounds = true
        lens.layer?.cornerCurve = .continuous
        glass.contentView = lens
        shade.startPoint = CGPoint(x: 0.5, y: 0)
        shade.endPoint = CGPoint(x: 0.5, y: 1)
        lens.layer?.addSublayer(shade)

        // Extend the opaque sensor housing into the material. Only the two
        // outer, concave corners need a separate solid fill.
        cameraCore.type = .radial
        cameraCore.startPoint = CGPoint(x: 0.5, y: 0)
        cameraCore.endPoint = CGPoint(x: 1, y: 1)
        cameraCore.colors = [1.0, 0.95, 0.50, 0.0].map { NSColor.black.withAlphaComponent($0).cgColor }
        cameraCore.locations = [0, 0.48, 0.72, 1.0]
        lens.layer?.addSublayer(cameraCore)
        shoulders.fillColor = NSColor.black.cgColor
        shoulders.zPosition = 2
        layer?.addSublayer(shoulders)
        content.wantsLayer = true
        content.layer?.masksToBounds = false
        lens.addSubview(content)

        for body in [filesBodyView, emptyView, dropHintView] {
            body.wantsLayer = true
            body.layer?.masksToBounds = false
            body.isHidden = true
            content.addSubview(body)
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
            self.owner?.processor.perform(action: action, urls: self.targetURLsForProcessing())
        }
        chromeModel.onCopyResult = { [weak self] in
            self?.owner?.processor.copyLastResult()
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
        self.retrieving = retrieving
        morphing = false
        morphCompletion = nil
        settledPanelHeight = bounds.height
        animate(to: 1, completion: nil)
    }

    func retract(completion: @escaping () -> Void) {
        ShelfTooltipPanel.shared.hide()
        if morphing {
            morphing = false
            morphCompletion = nil
            settledPanelHeight = currentRenderedHeight > 0 ? currentRenderedHeight + 7 : bounds.height
        }
        animate(to: 0, completion: completion)
    }

    private func ensureDisplayLink() {
        if link == nil {
            let display = displayLink(target: self, selector: #selector(tick))
            display.add(to: .main, forMode: .common)
            link = display
        }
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
        let opening = retrieving ? 0.415 : 0.48
        let remaining = target == 1 ? 1 - pose.depth : pose.depth
        duration = reduceMotion ? 0.105 : (target == 1 ? opening : 0.245) * (0.48 + 0.52 * remaining)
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

    // Damped harmonic spring (ζ = 0.86, ω = 11.5) normalized so f(0)=0, f(1)=1 with subtle Liquid Glass settle.
    private func springCurve(_ t: CGFloat) -> CGFloat {
        let u = Double(min(1, max(0, t)))
        if u <= 0 { return 0 }
        if u >= 1 { return 1 }
        if reduceMotion { return smooth(CGFloat(u)) }
        let zeta = 0.86
        let omega = 11.5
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
            return Pose(breadth: from.breadth * (1 - smooth((t - 0.06) / 0.94)),
                        depth: from.depth * (1 - smooth(t / 0.94)),
                        bounce: from.bounce * (1 - smooth(t / 0.42)),
                        reveal: from.reveal * (1 - smooth(t / 0.60)))
        }
        func extend(_ x: CGFloat) -> CGFloat {
            let u = min(1, max(0, x))
            return 1 - pow(1 - u, 3) * (1 + (retrieving ? 0.85 : 2.45) * u)
        }
        let side = extend(t / (retrieving ? 0.25 : 0.52))
        let down = extend((t - (retrieving ? 0 : 0.035)) / (retrieving ? 0.32 : 0.65))
        let appear = retrieving ? smooth(t / 0.21) : smooth((t - 0.19) / 0.34)
        let rise: CGFloat = retrieving ? 0.25 : 0.50
        let peak: CGFloat = retrieving ? 0.46 : 0.68
        let response = smooth((t - rise) / (peak - rise)) * (1 - smooth((t - peak) / (1 - peak)))
        return Pose(breadth: from.breadth + (1 - from.breadth) * side,
                    depth: from.depth + (1 - from.depth) * down,
                    bounce: from.bounce * (1 - smooth(t / 0.55)) + response * (1 - from.depth),
                    reveal: from.reveal + (1 - from.reveal) * appear)
    }

    private var contentArea: NSRect {
        if !dropActive { return bounds }
        return NSRect(x: 0, y: cameraHeight, width: bounds.width, height: max(0, bounds.height - cameraHeight))
    }

    // Each outer shoulder grows with the notch. The glass extends offscreen above both
    // shoulders, so there is no top edge, second panel or horizontal stroke under the camera.
    private func updateShoulders(_ rect: CGRect, reach: CGFloat) {
        let path = CGMutablePath()
        for direction: CGFloat in [-1, 1] {
            let side = rect.midX + direction * rect.width / 2
            let overlap = side - direction
            path.move(to: CGPoint(x: side + direction * reach, y: 0))
            path.addCurve(to: CGPoint(x: side, y: reach),
                          control1: CGPoint(x: side + direction * reach * 0.38, y: 0),
                          control2: CGPoint(x: side, y: reach * 0.38))
            path.addLine(to: CGPoint(x: overlap, y: reach))
            path.addLine(to: CGPoint(x: overlap, y: 0))
            path.closeSubpath()
        }
        shoulders.frame = bounds
        shoulders.path = path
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
        let finalWidth = bounds.width - (floating ? 10 : 20)
        let right = compactRight * (1 - breadth)
        let width = neck + (finalWidth - neck) * breadth + 3.2 * spring + right
        let initial: CGFloat = floating ? (compactExtension > 0 ? compactExtension : 32) : cameraHeight + compactExtension
        let height: CGFloat
        if morphing {
            let t = CGFloat((CACurrentMediaTime() - morphStart) / morphDuration)
            let eased = springCurve(t)
            let totalH = morphFromHeight + (morphToHeight - morphFromHeight) * eased
            height = max(1, totalH - 7)
        } else {
            let targetTotal = settledPanelHeight ?? bounds.height
            height = max(1, initial + (targetTotal - 7 - initial) * depth + 4.2 * spring)
        }
        currentRenderedHeight = height
        let r = floating ? min(26, height / 2) : min(14 + 12 * depth, height / 2)
        let extra: CGFloat = floating ? 0 : 60
        let rect = NSRect(x: (bounds.width - width + right) / 2, y: -extra, width: width, height: height + extra)
        currentGlassRect = NSRect(x: rect.minX, y: 0, width: width, height: height)
        glassClip.frame = rect
        glassClip.layer?.cornerRadius = r
        glass.frame = glassClip.bounds
        glass.cornerRadius = r
        lens.frame = glass.bounds
        lens.layer?.cornerRadius = r
        shade.frame = CGRect(x: 0, y: extra, width: width, height: height)
        // Match the idle external capsule at both ends. Grow the material
        // and its gradient with the lens, independent of the file hit areas.
        let material = floating && !opaqueBackdrop ? smooth(depth) : 1
        let idle = ShelfLayout.compactGlassOpacity
        glassClip.alphaValue = idle + (1 - idle) * material
        shade.opacity = Float(material)
        if let caption = compactCaption {
            caption.setFrameOrigin(NSPoint(x: (bounds.width - caption.frame.width) / 2, y: 0))
            caption.alphaValue = compactExtension > 0 ? 1 - smooth(depth / 0.46) : 0
        }
        shoulders.isHidden = floating
        cameraCore.isHidden = floating
        if !floating {
            let reach = min(rect.minX, 6 + 4 * breadth)
            updateShoulders(rect, reach: reach)
            let radiusX = max(neck * 1.15, width * 0.55)
            let radiusY = cameraHeight * 1.9 + compactExtension * (1 - breadth)
            cameraCore.frame = CGRect(x: width / 2 - radiusX, y: extra, width: radiusX * 2, height: radiusY)
            // Keep black above the camera and fade swiftly into clear .regular Liquid Glass.
            let solid = min(0.95, (cameraHeight + 1) / height)
            shade.locations = [0, NSNumber(value: solid), NSNumber(value: solid + 0.08 * (1 - solid)),
                               NSNumber(value: solid + 0.22 * (1 - solid)), 1.0]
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
        clipboardHostSize = .zero
        headerHost?.removeFromSuperview()
        headerHost = nil
        headerBuiltCompact = nil
        files.removeAll()
    }

    func discardStaleContent(for current: [ShelfFile]) {
        if !files.isEmpty && !files.elementsEqual(current, by: { $0.id == $1.id }) { releaseContent() }
    }

    private func applyShadePalette() {
        if floating { shade.locations = [0, 1] }
        let alpha: [CGFloat] = floating ? [0.0, 0.0] : [1.0, 0.96, 0.36, 0.0, 0.0]
        shade.colors = alpha.map { value in
            opaqueBackdrop ? NSColor(white: 0.17 * (1 - value), alpha: 1).cgColor
                           : NSColor.black.withAlphaComponent(value).cgColor
        }
    }

    private func bodyView(for tab: ShelfTab) -> NSView? {
        switch tab {
        case .clipboard: return clipboardHost
        case .files: return files.isEmpty ? emptyView : filesBodyView
        }
    }

    private var edgeInset: CGFloat { (floating ? 5 : 10) + 14 }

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
        headerHost = host
        headerBuiltCompact = compact
    }

    private func ensureDropHint() {
        if dropHintView.subviews.isEmpty {
            let symbol = NSImageView()
            symbol.image = NSImage(systemSymbolName: "tray.and.arrow.down.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 27, weight: .medium))
            symbol.imageScaling = .scaleProportionallyDown
            symbol.contentTintColor = .white
            symbol.tag = 1
            dropHintView.addSubview(symbol)

            let prompt = NSTextField(labelWithString: "松开即可暂存")
            prompt.alignment = .center
            prompt.font = .systemFont(ofSize: 15, weight: .semibold)
            prompt.textColor = .white
            prompt.tag = 2
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.70)
            shadow.shadowBlurRadius = 2.5
            shadow.shadowOffset = NSSize(width: 0, height: -0.5)
            prompt.shadow = shadow
            symbol.shadow = shadow
            dropHintView.addSubview(prompt)
        }
        dropHintView.frame = contentArea
        let mid = (contentArea.height - 7) / 2
        dropHintView.viewWithTag(1)?.frame = NSRect(x: bounds.midX - 21, y: mid - 32, width: 42, height: 33)
        dropHintView.viewWithTag(2)?.frame = NSRect(x: 16, y: mid + 9, width: bounds.width - 32, height: 22)
    }

    private func ensureEmptyView(compact: Bool, windowHeight: CGFloat) {
        if emptyView.subviews.isEmpty {
            let symbol = NSImageView()
            symbol.image = NSImage(systemSymbolName: "tray.and.arrow.down.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 21, weight: .medium))
            symbol.imageScaling = .scaleProportionallyDown
            symbol.contentTintColor = NSColor.white.withAlphaComponent(0.92)
            symbol.tag = 1
            emptyView.addSubview(symbol)

            let prompt = NSTextField(labelWithString: "将文件拖到这里暂存与处理")
            prompt.alignment = .center
            prompt.font = .systemFont(ofSize: 13, weight: .medium)
            prompt.textColor = NSColor.white.withAlphaComponent(0.92)
            prompt.tag = 2
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.75)
            shadow.shadowBlurRadius = 2.5
            shadow.shadowOffset = NSSize(width: 0, height: -0.5)
            prompt.shadow = shadow
            symbol.shadow = shadow
            emptyView.addSubview(prompt)
        }
        let headerBottom: CGFloat = compact ? cameraHeight + 4 : 38
        emptyView.frame = NSRect(x: 0, y: headerBottom, width: bounds.width, height: max(60, windowHeight - headerBottom))
        let mid = (emptyView.bounds.height - 10) / 2
        emptyView.viewWithTag(1)?.frame = NSRect(x: bounds.midX - 16, y: mid - 24, width: 32, height: 26)
        emptyView.viewWithTag(2)?.frame = NSRect(x: 16, y: mid + 7, width: bounds.width - 32, height: 20)
    }

    private func ensureClipboardHost(compact: Bool, windowHeight: CGFloat) {
        guard let clipboardManager else { return }
        let topY: CGFloat = compact ? cameraHeight + 12 : 44
        let bottomPad: CGFloat = 14
        let sidePad: CGFloat = edgeInset
        let targetSize = NSSize(width: bounds.width - sidePad * 2, height: max(120, windowHeight - topY - bottomPad))
        if let existing = clipboardHost {
            existing.frame = NSRect(x: sidePad, y: topY, width: targetSize.width, height: targetSize.height)
            clipboardHostSize = targetSize
            return
        }
        let view = NotchClipboardView(
            manager: clipboardManager,
            state: clipboardState,
            onDismiss: { [weak self] in self?.closeShelf() }
        )
        let host = FirstMouseHostingView(rootView: AnyView(view))
        host.wantsLayer = true
        host.layer?.masksToBounds = false
        host.frame = NSRect(x: sidePad, y: topY, width: targetSize.width, height: targetSize.height)
        content.addSubview(host)
        clipboardHost = host
        clipboardHostSize = targetSize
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
            let sideMargin: CGFloat = paged ? 40 : 23
            let pitch: CGFloat = (bounds.width - sideMargin * 2) / CGFloat(pageSize)
            let left = (bounds.width - CGFloat(visible.count) * pitch) / 2
            let tileY: CGFloat = compact ? 10 : 8

            if paged {
                let prevBtn = ShelfPillButton(
                    symbol: "chevron.left",
                    style: .headerGhost,
                    hint: "上一页（\(page + 1)/\(totalPages)）",
                    tooltipAbove: true
                ) { [weak self] in
                    guard let self, self.page > 0 else { return }
                    self.page -= 1
                    self.ensureFilesBody(compact: compact, windowHeight: self.settledPanelHeight ?? self.bounds.height)
                }
                prevBtn.isEnabled = page > 0
                prevBtn.frame = NSRect(x: 12, y: tileY + 22, width: 24, height: 32)
                filesBodyView.addSubview(prevBtn)

                let nextBtn = ShelfPillButton(
                    symbol: "chevron.right",
                    style: .headerGhost,
                    hint: "下一页（\(page + 1)/\(totalPages)）",
                    tooltipAbove: true
                ) { [weak self] in
                    guard let self, (self.page + 1) * self.pageSize < self.files.count else { return }
                    self.page += 1
                    self.ensureFilesBody(compact: compact, windowHeight: self.settledPanelHeight ?? self.bounds.height)
                }
                nextBtn.isEnabled = (page + 1) * pageSize < files.count
                nextBtn.frame = NSRect(x: bounds.width - 36, y: tileY + 22, width: 24, height: 32)
                filesBodyView.addSubview(nextBtn)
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

        let barY: CGFloat = (compact ? 10 : 8) + 84
        let barFrame = NSRect(x: edgeInset, y: barY, width: bounds.width - edgeInset * 2, height: 38)
        if let existingBar = actionBarHost {
            existingBar.frame = barFrame
            if existingBar.superview !== filesBodyView {
                filesBodyView.addSubview(existingBar)
            }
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
        if dropped {
            page = 0
            selected.removeAll()
            lastClicked = nil
            activeTab = .files
        }
        if activeTab == .clipboard && !clipboardEnabled {
            activeTab = .files
        }
        selected.formIntersection(Set(files.map(\.id)))
        page = min(page, max(0, (files.count - 1) / pageSize))
        opaqueBackdrop = opaque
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
            ensureDropHint()
            dropHintView.alphaValue = 1
            dropHintView.isHidden = false
        } else {
            dropHintView.isHidden = true
            ensureHeader(compact: compact)
            let winH = settledPanelHeight ?? bounds.height
            if activeTab == .clipboard {
                filesBodyView.isHidden = true
                emptyView.isHidden = true
                ensureClipboardHost(compact: compact, windowHeight: winH)
                clipboardHost?.alphaValue = 1
                clipboardHost?.isHidden = false
            } else if files.isEmpty {
                filesBodyView.isHidden = true
                clipboardHost?.isHidden = true
                ensureEmptyView(compact: compact, windowHeight: winH)
                emptyView.alphaValue = 1
                emptyView.isHidden = false
            } else {
                emptyView.isHidden = true
                clipboardHost?.isHidden = true
                ensureFilesBody(compact: compact, windowHeight: winH)
                filesBodyView.alphaValue = 1
                filesBodyView.isHidden = false
            }
            syncChromeModel(animated: false)
        }
        if quickDrop { tick() } else { render() }
    }

    func switchTabAnimated(to tab: ShelfTab, files incomingFiles: [ShelfFile], targetWindowHeight: CGFloat, completion: @escaping () -> Void) {
        ShelfTooltipPanel.shared.hide()
        let outgoingView = bodyView(for: activeTab)
        let compact = !floating && !dropActive
        dropActive = false
        activeTab = tab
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

        // Trigger official macOS 26 Liquid Glass metaball fusion on header pills (tabs & 清空).
        syncChromeModel(animated: true)

        // Start 120Hz spring morph from current visible glass height to targetWindowHeight.
        let startTotal = currentRenderedHeight > 0 ? currentRenderedHeight + 7 : bounds.height
        morphFromHeight = startTotal
        morphToHeight = targetWindowHeight
        morphStart = CACurrentMediaTime()
        morphDuration = reduceMotion ? 0.11 : 0.38
        morphing = true
        morphCompletion = completion
        ensureDisplayLink()

        // Crossfade + subtle vertical slide inside the lens clip.
        if let out = outgoingView, out !== incomingView, !out.isHidden {
            let outOrigin = out.frame.origin
            if reduceMotion {
                out.isHidden = true
                out.alphaValue = 1
            } else {
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.10
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    out.animator().alphaValue = 0
                    out.animator().setFrameOrigin(NSPoint(x: outOrigin.x, y: outOrigin.y - 6))
                }, completionHandler: { [weak self, weak out] in
                    MainActor.assumeIsolated {
                        guard let self, let out else { return }
                        if self.bodyView(for: self.activeTab) !== out {
                            out.isHidden = true
                        }
                        out.setFrameOrigin(outOrigin)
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
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak incoming] in
                    guard let incoming, !incoming.isHidden else { return }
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
        if activeTab == .files && !files.isEmpty {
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
        let maxPrimary = 3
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

        let apply = { [self] in
            chromeModel.activeTab = activeTab
            chromeModel.fileCount = files.count
            chromeModel.selectedCount = selected.count
            chromeModel.clipboardEnabled = clipboardEnabled
            chromeModel.screenPinEnabled = screenPinEnabled
            chromeModel.screenPinHotkey = screenPinHotkeyText
            chromeModel.clipboardHotkey = clipboardHotkeyText
            chromeModel.showClear = showClear
            chromeModel.clearHint = clearHint
            chromeModel.primaryActions = primary
            chromeModel.overflowActions = overflow
            chromeModel.statusMessage = msg
            chromeModel.statusProgress = prog
            chromeModel.statusIsError = isErr
            chromeModel.canCopyResult = canCopy
        }

        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            withAnimation(.spring(duration: 0.36, bounce: 0.18)) {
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
    private let selection = CALayer()
    weak var shelf: ShelfCanvas?
    private weak var controller: ShelfController?
    private let image = NSImageView(frame: NSRect(x: 19, y: 5, width: 48, height: 48))
    private let closeButton = CircularCloseButton(hint: "移出暂存区，保留原文件", tooltipAbove: false, idleAlpha: 0.40)
    private var tileHovering = false
    private var tileSelected = false
    private var down: NSEvent?
    private var thumbnail: QLThumbnailGenerator.Request?
    override var isFlipped: Bool { true }

    private var mediaTask: Task<Void, Never>?

    private static func icon(for url: URL) -> NSImage {
        let type: UTType = url.hasDirectoryPath ? .folder : (UTType(filenameExtension: url.pathExtension) ?? .data)
        let icon = NSWorkspace.shared.icon(for: type).copy() as! NSImage
        // Let IconServices render a large representation before scaling down.
        icon.size = NSSize(width: 128, height: 128)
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
        super.init(frame: NSRect(x: 0, y: 0, width: 86, height: 80))
        wantsLayer = true
        selection.frame = CGRect(x: 12, y: 0, width: 62, height: 58)
        selection.cornerRadius = 11
        selection.cornerCurve = .continuous
        selection.borderWidth = 0.75
        selection.isHidden = true
        layer?.addSublayer(selection)
        let url = displayedURL
        setAccessibilityLabel(url.lastPathComponent)
        image.imageScaling = .scaleProportionallyUpOrDown
        image.image = Self.icon(for: url)
        addSubview(image)
        let label = NSTextField(labelWithString: url.lastPathComponent)
        label.alignment = .center
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.textColor = .white
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.85)
        shadow.shadowBlurRadius = 2.5
        shadow.shadowOffset = NSSize(width: 0, height: -0.5)
        label.shadow = shadow
        label.frame = NSRect(x: 2, y: 60, width: 82, height: 16)
        label.lineBreakMode = .byTruncatingMiddle
        addSubview(label)
        closeButton.frame = NSRect(x: 68, y: 0, width: CircularCloseButton.diameter, height: CircularCloseButton.diameter)
        closeButton.actionHandler = { [weak self] in self?.removeFile() }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited], owner: self))
        addSubview(closeButton)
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
                guard let self, self.thumbnail != nil, let img else { return }
                self.image.image = img
                self.thumbnail = nil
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
    private func updateTileHighlight(animated: Bool) {
        CATransaction.begin()
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            CATransaction.setAnimationDuration(0.12)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        } else {
            CATransaction.setDisableActions(true)
        }
        if tileSelected {
            selection.isHidden = false
            selection.backgroundColor = NSColor.white.withAlphaComponent(0.26).cgColor
            selection.borderColor = NSColor.white.withAlphaComponent(0.46).cgColor
        } else if tileHovering {
            selection.isHidden = false
            selection.backgroundColor = NSColor.white.withAlphaComponent(0.14).cgColor
            selection.borderColor = NSColor.white.withAlphaComponent(0.24).cgColor
        } else {
            selection.isHidden = true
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
                             event.locationInWindow.y - down.locationInWindow.y) >= 3,
              let values = shelf?.export(file.id), !values.isEmpty else { return }
        self.down = nil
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
    @objc private func copyTileFile() { FileProcessorCache.copyToPasteboard([displayedURL]) }
    @objc private func revealTileInFinder() { NSWorkspace.shared.activateFileViewerSelecting([displayedURL]) }
}
