import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
private final class PinOverlayModel: ObservableObject {
    @Published var isHovering = false
    @Published var hudText: String? = nil
    @Published var hudSymbol: String? = nil
    @Published var windowSize: NSSize = .zero

    var onClose: (() -> Void)?
    var onCopy: (() -> Void)?
    var onSave: (() -> Void)?
    var onSendToShelf: (() -> Void)?
    var onReset: (() -> Void)?
}

private struct PinOverlayView: View {
    @ObservedObject var model: PinOverlayModel

    private var minDim: CGFloat {
        min(model.windowSize.width, model.windowSize.height)
    }

    private var inset: CGFloat {
        min(10, max(5, (minDim * 0.12).rounded()))
    }

    private var topButtonSize: CGFloat {
        minDim < 80 ? 22 : 26
    }

    private var showToolbar: Bool {
        model.isHovering && model.windowSize.width >= 168 && model.windowSize.height >= 96
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 8) {
                if let text = model.hudText {
                    HStack(alignment: .center, spacing: 5) {
                        if let sym = model.hudSymbol {
                            Image(systemName: sym)
                                .font(.system(size: topButtonSize < 24 ? 10 : 11, weight: .semibold))
                        }
                        Text(text)
                            .font(.system(size: topButtonSize < 24 ? 10.5 : 11.5, weight: .semibold).monospacedDigit())
                            .lineLimit(1)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .frame(height: topButtonSize)
                    .glassEffect(.regular, in: Capsule())
                    .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .leading)))
                }

                Spacer(minLength: 8)

                PinGlassCircleButton(
                    symbol: "xmark",
                    size: topButtonSize,
                    iconSize: topButtonSize < 24 ? 9.5 : 11,
                    destructive: true,
                    helpText: "关闭贴图 · Esc",
                    tooltipAbove: false
                ) {
                    model.onClose?()
                }
                .opacity(model.isHovering ? 1 : 0)
                .scaleEffect(model.isHovering ? 1 : 0.88)
                .animation(.easeOut(duration: 0.14), value: model.isHovering)
            }

            Spacer(minLength: 0)

            if showToolbar {
                GlassEffectContainer(spacing: 0) {
                    HStack(alignment: .center, spacing: 6) {
                        PinGlassCircleButton(symbol: "doc.on.doc", size: 28, iconSize: 12, helpText: "复制图片 · ⌘C", tooltipAbove: true, opticalOffset: CGSize(width: 0, height: -0.25)) {
                            model.onCopy?()
                        }
                        PinGlassCircleButton(symbol: "square.and.arrow.down", size: 28, iconSize: 12, helpText: "下载保存 · ⌘S", tooltipAbove: true, opticalOffset: CGSize(width: 0, height: -0.5)) {
                            model.onSave?()
                        }
                        PinGlassCircleButton(symbol: "tray.and.arrow.down", size: 28, iconSize: 12, helpText: "发送到暂存盘", tooltipAbove: true) {
                            model.onSendToShelf?()
                        }
                        PinGlassCircleButton(symbol: "arrow.counterclockwise", size: 28, iconSize: 11.5, helpText: "重置大小/透明度 · ⌘0", tooltipAbove: true, opticalOffset: CGSize(width: 0, height: -0.5)) {
                            model.onReset?()
                        }
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .padding(inset)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.easeOut(duration: 0.14), value: showToolbar)
        .environment(\.colorScheme, .dark)
    }
}

private struct PinGlassCircleButton: View {
    let symbol: String
    let size: CGFloat
    let iconSize: CGFloat
    var destructive: Bool = false
    let helpText: String
    var tooltipAbove: Bool = true
    var opticalOffset: CGSize = .zero
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(.white.opacity(hovering ? 1.0 : 0.92))
                .offset(opticalOffset)
                .frame(width: size, height: size)
                .background((destructive ? Color.red : Color.white).opacity(hovering ? (destructive ? 0.42 : 0.24) : 0), in: Circle())
                .overlay(Circle().strokeBorder((destructive ? Color.red : Color.white).opacity(hovering ? (destructive ? 0.54 : 0.38) : 0), lineWidth: 0.75))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: Circle())
        .notchTooltip(helpText, preferAbove: tooltipAbove)
        .alwaysHover { hovering = $0 }
        .animation(.easeOut(duration: hovering ? 0.04 : 0.08), value: hovering)
    }
}

@MainActor
final class PinWindow: NSPanel {
    let pinID = UUID()
    let pinnedImage: NSImage
    let sourceURL: URL?
    let baseSize: NSSize
    private var scaleFactor: CGFloat = 1.0
    private var anchorCenter: NSPoint = .zero
    private var hudWork: DispatchWorkItem?
    private let overlayModel = PinOverlayModel()

    var onClosePin: ((UUID) -> Void)?
    var onSendToShelf: ((NSImage, URL?) -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(image: NSImage, sourceURL: URL? = nil, origin: NSPoint? = nil, screen explicitScreen: NSScreen? = nil) {
        self.pinnedImage = image
        self.sourceURL = sourceURL

        let screen: NSScreen?
        if let explicitScreen {
            screen = explicitScreen
        } else if let origin {
            screen = NSScreen.screens.first { $0.frame.contains(origin) }
                ?? NSScreen.screens.first { $0.frame.insetBy(dx: -4, dy: -4).contains(origin) }
                ?? NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
                ?? NSScreen.main
        } else {
            screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        }
        let visFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let pixelSize = Self.bestPixelSize(of: image)
        let initialSize = Self.fittedSize(
            forPixelSize: pixelSize,
            screenScale: screen?.backingScaleFactor ?? 2.0,
            visibleFrame: visFrame
        )
        self.baseSize = initialSize

        let pos: NSPoint
        if let origin {
            let bounds = screen?.frame ?? visFrame
            let x = min(max(bounds.minX, origin.x), max(bounds.minX, bounds.maxX - initialSize.width))
            let y = min(max(bounds.minY, origin.y), max(bounds.minY, bounds.maxY - initialSize.height))
            pos = NSPoint(x: x.rounded(), y: y.rounded())
        } else if let vis = screen?.visibleFrame {
            let mouse = NSEvent.mouseLocation
            let x = min(max(vis.minX + 16, mouse.x - initialSize.width / 2), max(vis.minX + 16, vis.maxX - initialSize.width - 16))
            let y = min(max(vis.minY + 16, mouse.y - initialSize.height / 2), max(vis.minY + 16, vis.maxY - initialSize.height - 16))
            pos = NSPoint(x: x.rounded(), y: y.rounded())
        } else {
            pos = NSPoint(x: 200, y: 200)
        }

        super.init(
            contentRect: NSRect(origin: pos, size: initialSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isMovableByWindowBackground = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = true

        anchorCenter = NSPoint(x: frame.midX, y: frame.midY)
        overlayModel.windowSize = initialSize

        overlayModel.onClose = { [weak self] in self?.dismissPin() }
        overlayModel.onCopy = { [weak self] in self?.copyImage() }
        overlayModel.onSave = { [weak self] in self?.saveImageAs() }
        overlayModel.onSendToShelf = { [weak self] in self?.sendToShelf() }
        overlayModel.onReset = { [weak self] in self?.resetTransform() }

        let content = PinContentView(frame: NSRect(origin: .zero, size: initialSize), image: image, overlayModel: overlayModel)
        content.ownerWindow = self
        content.autoresizingMask = [.width, .height]
        contentView = content
    }

    static func bestPixelSize(of image: NSImage) -> NSSize {
        if let rep = image.representations
            .filter({ $0.pixelsWide > 0 && $0.pixelsHigh > 0 })
            .max(by: { $0.pixelsWide * $0.pixelsHigh < $1.pixelsWide * $1.pixelsHigh }) {
            return NSSize(width: rep.pixelsWide, height: rep.pixelsHigh)
        }
        return image.size
    }

    static func fittedSize(forPixelSize pixelSize: NSSize, screenScale: CGFloat, visibleFrame: NSRect) -> NSSize {
        let divisor = max(1.0, screenScale)
        let rawW = max(1, pixelSize.width / divisor)
        let rawH = max(1, pixelSize.height / divisor)
        let maxW = max(64, visibleFrame.width * 0.90)
        let maxH = max(64, visibleFrame.height * 0.90)
        let fitRatio = min(1.0, min(maxW / rawW, maxH / rawH))
        var w = rawW * fitRatio
        var h = rawH * fitRatio
        let largest = max(w, h)
        if largest < 64 {
            let upRatio = 64 / max(1, largest)
            w *= upRatio
            h *= upRatio
        }
        if min(w, h) < 24 {
            let minScale = min(maxW / max(1, w), maxH / max(1, h), 24 / max(1, min(w, h)))
            if minScale > 1 {
                w *= minScale
                h *= minScale
            }
        }
        return NSSize(width: max(1, w.rounded()), height: max(1, h.rounded()))
    }

    static func scaledSize(baseSize: NSSize, scaleFactor: CGFloat) -> (size: NSSize, clampedScale: CGFloat) {
        let minScale = max(0.2, 48.0 / max(1, max(baseSize.width, baseSize.height)))
        let clamped = min(4.0, max(minScale, scaleFactor))
        let w = max(1, (baseSize.width * clamped).rounded())
        let h = max(1, (baseSize.height * clamped).rounded())
        return (NSSize(width: w, height: h), clamped)
    }

    func syncAnchorCenter() {
        anchorCenter = NSPoint(x: frame.midX, y: frame.midY)
    }

    func showHUD(_ text: String, symbol: String? = nil) {
        hudWork?.cancel()
        if overlayModel.hudText == nil {
            withAnimation(.easeOut(duration: 0.14)) {
                overlayModel.hudSymbol = symbol
                overlayModel.hudText = text
            }
        } else {
            overlayModel.hudSymbol = symbol
            overlayModel.hudText = text
        }
        let task = DispatchWorkItem { [weak self] in
            withAnimation(.easeOut(duration: 0.16)) {
                self?.overlayModel.hudText = nil
                self?.overlayModel.hudSymbol = nil
            }
        }
        hudWork = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1, execute: task)
    }

    func setHoveringForPreview(_ hovering: Bool) {
        withAnimation(.easeOut(duration: 0.14)) {
            overlayModel.isHovering = hovering
        }
    }

    private func applyScale(_ targetScale: CGFloat) {
        let scaled = Self.scaledSize(baseSize: baseSize, scaleFactor: targetScale)
        guard scaled.clampedScale != scaleFactor || scaled.size != frame.size else { return }
        scaleFactor = scaled.clampedScale
        let newW = scaled.size.width
        let newH = scaled.size.height
        let newOrigin = NSPoint(
            x: (anchorCenter.x - newW / 2).rounded(),
            y: (anchorCenter.y - newH / 2).rounded()
        )
        setFrame(NSRect(origin: newOrigin, size: scaled.size), display: true)
        showHUD("\(Int((scaleFactor * 100).rounded()))%", symbol: "magnifyingglass")
    }

    func handleScroll(_ event: NSEvent) {
        if event.hasPreciseScrollingDeltas && !event.momentumPhase.isEmpty { return }
        let delta = event.scrollingDeltaY
        guard abs(delta) > 0.01 else { return }
        let step: CGFloat = event.hasPreciseScrollingDeltas ? delta * 0.004 : delta * 0.06

        if event.modifierFlags.contains(.option) {
            let nextAlpha = min(1.0, max(0.15, alphaValue + step))
            guard abs(nextAlpha - alphaValue) > 0.001 else { return }
            alphaValue = nextAlpha
            showHUD("透明度 \(Int((nextAlpha * 100).rounded()))%", symbol: "circle.lefthalf.filled")
        } else {
            let factor = max(0.5, min(1.5, 1.0 + step))
            applyScale(scaleFactor * factor)
        }
    }

    func handleMagnify(_ event: NSEvent) {
        let delta = event.magnification
        guard abs(delta) > 0.0005 else { return }
        let factor = max(0.5, min(1.5, 1.0 + delta))
        applyScale(scaleFactor * factor)
    }

    func resetTransform() {
        scaleFactor = 1.0
        alphaValue = 1.0
        let newOrigin = NSPoint(
            x: (anchorCenter.x - baseSize.width / 2).rounded(),
            y: (anchorCenter.y - baseSize.height / 2).rounded()
        )
        setFrame(NSRect(origin: newOrigin, size: baseSize), display: true)
        showHUD("100%", symbol: "magnifyingglass")
    }

    func copyImage() {
        let pb = NSPasteboard.general
        pb.clearContents()
        if let srcURL = sourceURL,
           srcURL.pathExtension.lowercased() == "png",
           let pngData = try? Data(contentsOf: srcURL) {
            let item = NSPasteboardItem()
            item.setData(pngData, forType: .png)
            pb.writeObjects([item])
        } else {
            pb.writeObjects([pinnedImage])
        }
        showHUD("已复制图片", symbol: "checkmark.circle.fill")
    }

    func saveImageAs() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        let baseName = sourceURL?.deletingPathExtension().lastPathComponent
            ?? "截图贴图_\(Int(Date().timeIntervalSince1970))"
        panel.nameFieldStringValue = "\(baseName).png"
        panel.level = .modalPanel
        NSApp.activate(ignoringOtherApps: true)
        let tiffSnapshot = pinnedImage.tiffRepresentation
        let srcURL = sourceURL
        panel.begin { [weak self] response in
            guard response == .OK, let destURL = panel.url else { return }
            Task.detached(priority: .userInitiated) {
                let savedOK: Bool
                if let srcURL,
                   srcURL.pathExtension.lowercased() == "png",
                   FileManager.default.fileExists(atPath: srcURL.path) {
                    if srcURL.standardizedFileURL == destURL.standardizedFileURL {
                        savedOK = true
                    } else if let data = try? Data(contentsOf: srcURL) {
                        savedOK = (try? data.write(to: destURL, options: .atomic)) != nil
                    } else {
                        savedOK = false
                    }
                } else if let tiff = tiffSnapshot,
                          let rep = NSBitmapImageRep(data: tiff),
                          let png = rep.representation(using: .png, properties: [:]) {
                    savedOK = (try? png.write(to: destURL, options: .atomic)) != nil
                } else {
                    savedOK = false
                }
                await MainActor.run {
                    if savedOK {
                        self?.showHUD("已保存", symbol: "checkmark.circle.fill")
                    } else {
                        self?.showHUD("保存失败", symbol: "exclamationmark.triangle.fill")
                    }
                }
            }
        }
    }

    func sendToShelf() {
        onSendToShelf?(pinnedImage, sourceURL)
        showHUD("已发送到暂存盘", symbol: "tray.and.arrow.down.fill")
    }

    func dismissPin() {
        hudWork?.cancel()
        hudWork = nil
        (contentView as? PinContentView)?.cancelDrag()
        ShelfTooltipPanel.shared.hide()
        orderOut(nil)
        onClosePin?(pinID)
    }

    override func cancelOperation(_ sender: Any?) {
        dismissPin()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard isKeyWindow,
              event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
              let key = event.charactersIgnoringModifiers?.lowercased() else {
            return super.performKeyEquivalent(with: event)
        }
        switch key {
        case "c":
            copyImage()
            return true
        case "s":
            saveImageAs()
            return true
        case "0":
            resetTransform()
            return true
        default:
            return super.performKeyEquivalent(with: event)
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Esc
            dismissPin()
            return
        }
        super.keyDown(with: event)
    }
}

@MainActor
private final class PinContentView: NSView {
    weak var ownerWindow: PinWindow?
    private let overlayModel: PinOverlayModel
    private let imageView = NSImageView()
    private let outerBorder = CALayer()
    private let innerBorder = CALayer()
    private let overlayHost: FirstMouseHostingView<PinOverlayView>
    private var dragStartMouseLocation: NSPoint?
    private var dragStartWindowOrigin: NSPoint?
    private var didDrag = false

    override var mouseDownCanMoveWindow: Bool { false }

    init(frame: NSRect, image: NSImage, overlayModel: PinOverlayModel) {
        self.overlayModel = overlayModel
        self.overlayHost = FirstMouseHostingView(rootView: PinOverlayView(model: overlayModel))
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true

        imageView.frame = bounds
        imageView.autoresizingMask = [.width, .height]
        imageView.image = image
        imageView.imageScaling = .scaleProportionallyUpOrDown
        addSubview(imageView)

        outerBorder.cornerCurve = .continuous
        outerBorder.borderWidth = 0.75
        outerBorder.borderColor = NSColor.black.withAlphaComponent(0.22).cgColor
        layer?.addSublayer(outerBorder)

        innerBorder.cornerCurve = .continuous
        innerBorder.borderWidth = 0.75
        innerBorder.borderColor = NSColor.white.withAlphaComponent(0.24).cgColor
        layer?.addSublayer(innerBorder)

        overlayHost.frame = bounds
        overlayHost.autoresizingMask = [.width, .height]
        overlayHost.wantsLayer = true
        overlayHost.layer?.masksToBounds = false
        addSubview(overlayHost)

        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
            owner: self,
            userInfo: nil
        ))
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        let minDim = min(bounds.width, bounds.height)
        let corner = min(14, max(6, (minDim * 0.16).rounded()))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.cornerRadius = corner
        outerBorder.cornerRadius = corner
        outerBorder.frame = bounds
        innerBorder.cornerRadius = max(0, corner - 1)
        innerBorder.frame = bounds.insetBy(dx: 0.75, dy: 0.75)
        CATransaction.commit()
        if overlayModel.windowSize != bounds.size {
            let newSize = bounds.size
            DispatchQueue.main.async { [weak self] in
                guard let self, self.overlayModel.windowSize != newSize else { return }
                self.overlayModel.windowSize = newSize
            }
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard bounds.contains(convert(point, from: superview)) else { return nil }
        let local = convert(point, from: superview)
        if overlayModel.isHovering {
            let minDim = min(bounds.width, bounds.height)
            let inset = min(10, max(5, (minDim * 0.12).rounded()))
            let btnSize: CGFloat = minDim < 80 ? 22 : 26
            // Top-right close button (non-flipped NSView: top is bounds.maxY).
            let closeRect = NSRect(
                x: bounds.width - inset - btnSize - 2,
                y: bounds.height - inset - btnSize - 2,
                width: btnSize + 4,
                height: btnSize + 4
            )
            if closeRect.contains(local), let hit = overlayHost.hitTest(local) {
                return hit
            }
            // Bottom-center 4-button Liquid Glass toolbar.
            if bounds.width >= 168 && bounds.height >= 96 {
                let toolbarW: CGFloat = 140
                let toolbarH: CGFloat = 32
                let toolbarRect = NSRect(
                    x: (bounds.width - toolbarW) / 2,
                    y: inset - 2,
                    width: toolbarW,
                    height: toolbarH
                )
                if toolbarRect.contains(local), let hit = overlayHost.hitTest(local) {
                    return hit
                }
            }
        }
        return self
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseEntered(with event: NSEvent) {
        withAnimation(.easeOut(duration: 0.14)) {
            overlayModel.isHovering = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        withAnimation(.easeOut(duration: 0.14)) {
            overlayModel.isHovering = false
        }
    }

    override func scrollWheel(with event: NSEvent) {
        ownerWindow?.handleScroll(event)
    }

    override func magnify(with event: NSEvent) {
        ownerWindow?.handleMagnify(event)
    }

    func cancelDrag() {
        if didDrag { NSCursor.pop() }
        dragStartMouseLocation = nil
        dragStartWindowOrigin = nil
        didDrag = false
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        if event.clickCount == 2 {
            cancelDrag()
            ownerWindow?.dismissPin()
            return
        }
        dragStartMouseLocation = NSEvent.mouseLocation
        dragStartWindowOrigin = window?.frame.origin
        didDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let startMouse = dragStartMouseLocation,
              let startOrigin = dragStartWindowOrigin,
              let window else { return }
        let current = NSEvent.mouseLocation
        let dx = current.x - startMouse.x
        let dy = current.y - startMouse.y
        if !didDrag && hypot(dx, dy) >= 1.5 {
            didDrag = true
            NSCursor.closedHand.push()
        }
        if didDrag {
            window.setFrameOrigin(NSPoint(
                x: (startOrigin.x + dx).rounded(),
                y: (startOrigin.y + dy).rounded()
            ))
            ownerWindow?.syncAnchorCenter()
        }
    }

    override func mouseUp(with event: NSEvent) {
        if didDrag { NSCursor.pop() }
        dragStartMouseLocation = nil
        dragStartWindowOrigin = nil
        didDrag = false
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil && didDrag {
            NSCursor.pop()
            dragStartMouseLocation = nil
            dragStartWindowOrigin = nil
            didDrag = false
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        let copyItem = NSMenuItem(title: "复制图片", action: #selector(copyAction), keyEquivalent: "c")
        copyItem.target = self
        menu.addItem(copyItem)

        let saveItem = NSMenuItem(title: "另存为…", action: #selector(saveAction), keyEquivalent: "s")
        saveItem.target = self
        menu.addItem(saveItem)

        let shelfItem = NSMenuItem(title: "发送到暂存盘", action: #selector(shelfAction), keyEquivalent: "")
        shelfItem.target = self
        menu.addItem(shelfItem)

        menu.addItem(.separator())

        let resetItem = NSMenuItem(title: "重置大小与透明度", action: #selector(resetAction), keyEquivalent: "0")
        resetItem.target = self
        menu.addItem(resetItem)

        let closeItem = NSMenuItem(title: "关闭贴图", action: #selector(closeAction), keyEquivalent: "")
        closeItem.target = self
        menu.addItem(closeItem)

        return menu
    }

    @objc private func copyAction() { ownerWindow?.copyImage() }
    @objc private func saveAction() { ownerWindow?.saveImageAs() }
    @objc private func shelfAction() { ownerWindow?.sendToShelf() }
    @objc private func resetAction() { ownerWindow?.resetTransform() }
    @objc private func closeAction() { ownerWindow?.dismissPin() }
}
