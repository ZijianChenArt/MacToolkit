import AppKit
import SwiftUI
import UniformTypeIdentifiers

private enum PinCommand {
    static let copy = "复制图片"
    static let markup = "做标注"
    static let finishMarkup = "完成标注"
    static let cancelMarkup = "取消本次标注"
    static let save = "另存为…"
    static let share = "隔空投送…"
    static let reset = "重置大小与透明度"
    static let close = "关闭贴图"
}

@MainActor
private final class PinOverlayModel: ObservableObject {
    @Published var showsControls = false
    private var controlsTimeout: Timer?

    func pointerInside(_ inside: Bool) {
        // A finger can be on the image while the mouse is elsewhere.
        guard controlsTimeout == nil else { return }
        showsControls = inside
    }

    func revealControls() {
        guard !isMarking else { return }
        controlsTimeout?.invalidate()
        showsControls = true
        let timer = Timer(timeInterval: 3, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.hideControls() }
        }
        controlsTimeout = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func extendControlsIfNeeded() {
        if controlsTimeout != nil { revealControls() }
    }

    func hideControls() {
        controlsTimeout?.invalidate()
        controlsTimeout = nil
        showsControls = false
    }

    @Published var editingRect: CGRect?
    var isMarking: Bool { editingRect != nil }
    @Published var shelfEnabled = true
    @Published var foldHint = FileProcessAction.collectPins.title
    @Published var hudText: String? = nil
    @Published var hudSymbol: String? = nil
    @Published var windowSize: NSSize = .zero

    var onClose: (() -> Void)?
    var onCopy: (() -> Void)?
    var onMarkup: (() -> Void)?
    var onDone: (() -> Void)?
    var onCancel: (() -> Void)?
    var onSave: (() -> Void)?
    var onFold: (() -> Void)?
    var onAirDrop: (() -> Void)?
    var onReset: (() -> Void)?
    lazy var airDrop = NSSharingService(named: .sendViaAirDrop)
}

// The SwiftUI controls and the AppKit drag surface must agree on the hit areas.
@MainActor
private struct PinOverlayLayout {
    // The existing bottom row makes room for ink choices in the same pin.
    static let diameter: CGFloat = 28
    static let choice: CGFloat = 24
    static let groupPadding: CGFloat = 4
    static let gap: CGFloat = 6
    static let groupGap: CGFloat = 14
    static let editInset: CGFloat = 8
    // Reserve a transparent strip for choices. The tools and photo stay
    // stationary when switching pickers, including at the bottom of a screen.
    static let pickerHeight = diameter + gap
    static let editHeight = diameter + 2 * editInset + pickerHeight
    // Copy | color, width | undo, redo | cancel, done.
    static let editWidth = 7 * diameter + 3 * gap + 3 * groupGap
    static let colorCenter = (diameter - editWidth) / 2 + diameter + groupGap

    let size: NSSize
    var spacing: CGFloat { size.width < 170 ? 4 : Self.gap }
    var compact: Bool { size.width < 136 || (size.height < 96 && size.width < 250) }
    private var buttonCount: CGFloat { compact ? 2 : 5 }

    private var minDim: CGFloat { min(size.width, size.height) }
    var inset: CGFloat { min(10, max(5, (minDim * 0.12).rounded())) }
    var topButtonSize: CGFloat { minDim < 80 ? 22 : 26 }
    var fitsFold: Bool { size.width >= 2 * (inset + topButtonSize) + 8 && size.height >= topButtonSize + 2 * inset }
    var fitsToolbar: Bool {
        guard size.width >= 66, size.height >= buttonSize + inset * 2 else { return false }
        // Wide, short captures can fit the row between the two corner buttons.
        return toolbarRect.minX >= inset + topButtonSize + 4 || toolbarRect.maxY + 4 <= size.height - inset - topButtonSize
    }

    func cornerRect(leading: Bool) -> NSRect {
        let x = leading ? inset : size.width - inset - topButtonSize
        return NSRect(x: x, y: size.height - inset - topButtonSize, width: topButtonSize, height: topButtonSize)
            .insetBy(dx: -2, dy: -2)
    }

    var buttonSize: CGFloat {
        let available = size.width - 2 * inset - (buttonCount - 1) * spacing
        return min(Self.diameter, floor(available / buttonCount))
    }

    var toolbarRect: NSRect {
        let width = buttonCount * buttonSize + (buttonCount - 1) * spacing
        return NSRect(x: (size.width - width) / 2, y: inset, width: width, height: buttonSize)
    }
}

private struct PinOverlayView: View {
    @ObservedObject var model: PinOverlayModel
    @ObservedObject var canvas: PinMarkupCanvas
    @ObservedObject private var appearance = GlassAppearance.shared
    @Namespace private var brushGlass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let layout = PinOverlayLayout(size: model.windowSize)
        let topButtonSize = layout.topButtonSize
        let marking = model.isMarking
        let rows = marking ? PinMarkupCanvas.Picker.allCases.map {
            PinBrushRow($0, active: canvas.picker, windowWidth: model.windowSize.width)
        } : []
        let showToolbar = marking || (model.showsControls && layout.fitsToolbar)
        let size = marking ? PinOverlayLayout.diameter : layout.buttonSize
        ZStack(alignment: .bottom) {
            if !marking {
                HStack(alignment: .center, spacing: 0) {
                    if model.shelfEnabled && layout.fitsFold {
                        PinGlassCircleButton(
                            glyph: .collect, size: topButtonSize,
                            helpText: model.foldHint, tooltipAbove: false
                        ) { model.onFold?() }
                    }
                    Spacer(minLength: 8)
                    PinGlassCircleButton(
                        glyph: .close, size: topButtonSize,
                        destructive: true, helpText: PinCommand.close + " · Esc", tooltipAbove: false
                    ) { model.onClose?() }
                }
                .opacity(model.showsControls ? 1 : 0)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: model.showsControls)
                .frame(maxHeight: .infinity, alignment: .top)
            }
            if showToolbar {
                GlassEffectContainer(spacing: 3) {
                    HStack(spacing: marking ? PinOverlayLayout.groupGap : layout.spacing) {
                        PinGlassCircleButton(glyph: .copy, size: size, helpText: PinCommand.copy + " · ⌘C") {
                            model.onCopy?()
                        }
                        if marking {
                            PinBrushControls(canvas: canvas, glass: brushGlass)
                            HStack(spacing: PinOverlayLayout.gap) {
                                PinGlassCircleButton(glyph: .undo, size: size, helpText: "撤销 · ⌘Z", action: canvas.undoStroke)
                                    .disabled(!canvas.canUndo)
                                PinGlassCircleButton(glyph: .redo, size: size, helpText: "重做 · ⇧⌘Z", action: canvas.redoStroke)
                                    .disabled(!canvas.canRedo)
                            }
                            HStack(spacing: PinOverlayLayout.gap) {
                                PinGlassCircleButton(glyph: .close, size: size, glassTint: Color(nsColor: .systemRed),
                                                     helpText: PinCommand.cancelMarkup + " · Esc") {
                                    model.onCancel?()
                                }
                                PinGlassCircleButton(glyph: .done, size: size, glassTint: Color(nsColor: .systemBlue),
                                                     helpText: PinCommand.finishMarkup) {
                                    model.onDone?()
                                }
                            }
                        } else {
                            PinGlassCircleButton(glyph: .markup, size: size, helpText: PinCommand.markup) {
                                model.onMarkup?()
                            }
                            if !layout.compact {
                                PinGlassCircleButton(glyph: .save, size: size, helpText: PinCommand.save + " · ⌘S") {
                                    model.onSave?()
                                }
                                PinGlassCircleButton(glyph: .airDrop, size: size, helpText: PinCommand.share) {
                                    model.onAirDrop?()
                                }
                                PinGlassCircleButton(glyph: .reset, size: size, helpText: PinCommand.reset + " · ⌘0") {
                                    model.onReset?()
                                }
                            }
                        }
                    }
                    .padding(.bottom, marking ? PinOverlayLayout.pickerHeight : 0)
                    .frame(maxWidth: marking ? .infinity : nil)
                    .background(alignment: .bottom) {
                        // Start with the same bounds as the button. Inserting a wide
                        // capsule at its full size can make it materialize in place.
                        ForEach(rows, id: \.picker) { row in
                            Color.clear
                                .frame(width: row.glassWidth, height: size)
                                .glassEffect(appearance.symbolGlass(), in: Capsule())
                                .glassEffectID(row.picker, in: brushGlass)
                                .glassEffectTransition(reduceMotion ? .identity : .matchedGeometry)
                                .offset(row.glassOffset)
                                .allowsHitTesting(false)
                        }
                    }
                }
                .overlay(alignment: .bottom) {
                    // Glass and mask move together. The option buttons stay at
                    // their final coordinates even if clicked during the spring.
                    ForEach(rows, id: \.picker) { row in
                        PinBrushOptions(canvas: canvas, row: row)
                    }
                }
                .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: canvas.picker)
                .animation(reduceMotion ? nil : .smooth(duration: 0.18), value: marking)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .padding(marking ? PinOverlayLayout.editInset : layout.inset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        // Feedback never displaces either of the two corner controls.
        .overlay {
            if let text = model.hudText {
                HStack(spacing: 5) {
                    if let sym = model.hudSymbol {
                        Image(systemName: sym).font(.system(size: topButtonSize < 24 ? 10 : 11, weight: .semibold))
                    }
                    Text(text).font(.system(size: topButtonSize < 24 ? 10.5 : 11.5, weight: .semibold).monospacedDigit())
                        .lineLimit(1).minimumScaleFactor(0.85)
                }
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.38), radius: 0.75, y: 0.5)
                .padding(.horizontal, 10)
                .frame(height: topButtonSize)
                .glassEffect(appearance.symbolGlass(), in: Capsule())
                .offset(y: marking ? -PinOverlayLayout.editHeight / 2 : 0)
                .allowsHitTesting(false)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94)))
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: showToolbar)
        .environment(\.colorScheme, .dark)
    }
}

/// A shared template for the button and menu. The service provides a colour
/// app icon; its bitmap and blue tile do not scale like the other line symbols.
private struct PinAirDrop: Shape {
    func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        let stroke = side * 0.068
        let center = CGPoint(x: rect.midX, y: rect.midY)
        var rings = Path()
        for radius: CGFloat in [0.127, 0.294, 0.461] {
            let d = radius * side / 2.0.squareRoot()
            rings.move(to: CGPoint(x: center.x - d, y: center.y + d))
            rings.addArc(center: center, radius: side * radius, startAngle: .degrees(135),
                         endAngle: .degrees(405), clockwise: false)
        }
        var result = rings.strokedPath(StrokeStyle(lineWidth: stroke, lineCap: .round))
        let tip = CGPoint(x: center.x, y: center.y + 0.09 * side)
        let left = CGPoint(x: center.x - 0.24 * side, y: center.y + 0.453 * side)
        let right = CGPoint(x: center.x + 0.24 * side, y: left.y)
        result.move(to: tip)
        result.addArc(tangent1End: left, tangent2End: right, radius: 0.045 * side)
        result.addArc(tangent1End: right, tangent2End: tip, radius: 0.045 * side)
        result.closeSubpath()
        return result
    }

    static let menuIcon: NSImage = {
        let icon = NSImage(size: NSSize(width: 16, height: 16), flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.setFillColor(NSColor.black.cgColor)
            context.addPath(PinAirDrop().path(in: rect.insetBy(dx: 1, dy: 1)).cgPath)
            context.fillPath()
            return true
        }
        icon.isTemplate = true
        return icon
    }()
}

private enum PinGlyph {
    case collect, close, copy, markup, save, airDrop, reset, undo, redo, done
    case color(NSColor), width(CGFloat)

    // SF Symbols have different ink bounds at equal point sizes. Use a common
    // visible size and correct the optical centre without moving the hit area.
    @ViewBuilder func icon(diameter: CGFloat) -> some View {
        let side = min(14, diameter * 0.52)
        switch self {
        case .collect: symbol(FileProcessAction.collectPins.symbol, side * 0.85, dy: -0.75)
        case .close: symbol("xmark", side)
        case .copy: symbol("doc.on.doc", side * 0.79)
        case .markup: symbol("pencil", side * 1.18)
        case .color(let ink):
            Circle().fill(Color(nsColor: ink))
                .overlay(Circle().strokeBorder(.white.opacity(0.45), lineWidth: 0.75))
                .frame(width: side + 1, height: side + 1)
        case .width(let width):
            Capsule().frame(width: side + 2, height: width)
        case .undo: symbol("arrow.uturn.backward", side * 0.88)
        case .redo: symbol("arrow.uturn.forward", side * 0.88)
        case .done: symbol("checkmark", side * 0.9, weight: .semibold)
        case .save: symbol("square.and.arrow.down", side * 0.92, dy: -1)
        case .airDrop: PinAirDrop().frame(width: side, height: side)
        case .reset: symbol("arrow.counterclockwise", side * 0.92, weight: .semibold, dx: -0.25, dy: -0.25)
        }
    }

    private func symbol(_ name: String, _ points: CGFloat, weight: Font.Weight = .medium,
                        dx: CGFloat = 0, dy: CGFloat = 0) -> some View {
        Image(systemName: name)
            .symbolRenderingMode(.monochrome)
            .font(.system(size: points, weight: weight))
            .offset(x: dx, y: dy)
    }
}

private struct PinGlassCircleButton: View {
    @ObservedObject private var appearance = GlassAppearance.shared
    let glyph: PinGlyph
    let size: CGFloat
    var destructive: Bool = false
    var glassTint: Color? = nil
    var selected = false
    let helpText: String
    var tooltipAbove: Bool = true
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        let highlight = destructive ? Color.red : Color.white
        Button(action: action) {
            glyph.icon(diameter: size)
                .frame(width: size, height: size)
                .foregroundStyle(.white.opacity(enabled ? 1 : 0.46))
                .shadow(color: .black.opacity(enabled ? 0.38 : 0.16), radius: 0.75, y: 0.5)
                .background {
                    if glassTint == nil {
                        Circle().fill(highlight.opacity(hovering ? (destructive ? 0.42 : 0.10) : (selected ? 0.08 : 0)))
                    }
                }
                .overlay(Circle().strokeBorder(highlight.opacity(selected ? 0.76 : (hovering ? (destructive ? 0.54 : 0.38) : 0)), lineWidth: 0.75))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassEffect(appearance.symbolGlass(tint: glassTint?.opacity(0.76), interactive: enabled), in: Circle())
        .accessibilityLabel(helpText)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .notchTooltip(helpText, preferAbove: tooltipAbove) { hovering = enabled && $0 }
        .animation(appearance.reduceMotion ? nil : .easeOut(duration: hovering ? 0.04 : 0.08), value: hovering)
    }
}

private struct PinBrushControls: View {
    @ObservedObject var canvas: PinMarkupCanvas
    let glass: Namespace.ID
    private let size = PinOverlayLayout.diameter

    var body: some View {
        HStack(spacing: PinOverlayLayout.gap) {
            let color = PinMarkupCanvas.colors[canvas.colorIndex]
            let width = PinMarkupCanvas.widths[canvas.widthIndex]
            PinGlassCircleButton(glyph: .color(color.ink), size: size, selected: canvas.picker == .color,
                                 helpText: "画笔颜色 · \(color.name)") {
                canvas.picker = canvas.picker == .color ? nil : .color
            }
            .glassEffectID("color", in: glass)
            PinGlassCircleButton(glyph: .width(width), size: size, selected: canvas.picker == .width,
                                 helpText: "画笔粗细 · \(Int(width)) 点") {
                canvas.picker = canvas.picker == .width ? nil : .width
            }
            .glassEffectID("width", in: glass)
        }
    }
}

@MainActor
private struct PinBrushRow {
    let picker: PinMarkupCanvas.Picker
    let count: Int
    let width: CGFloat
    let center: CGFloat
    let isOpen: Bool
    let glassWidth: CGFloat
    let glassOffset: CGSize

    init(_ picker: PinMarkupCanvas.Picker, active: PinMarkupCanvas.Picker?, windowWidth: CGFloat) {
        self.picker = picker
        count = picker == .color ? PinMarkupCanvas.colors.count : PinMarkupCanvas.widths.count
        width = CGFloat(count) * PinOverlayLayout.choice + 2 * PinOverlayLayout.groupPadding
        let step = PinOverlayLayout.diameter + PinOverlayLayout.gap
        let button = PinOverlayLayout.colorCenter + (picker == .color ? 0 : step)
        let room = max(0, (windowWidth - width) / 2 - PinOverlayLayout.editInset)
        center = max(button, -room)
        isOpen = active == picker
        glassWidth = isOpen ? width : PinOverlayLayout.diameter
        glassOffset = isOpen ? CGSize(width: center, height: 0)
                             : CGSize(width: button, height: -PinOverlayLayout.pickerHeight)
    }
}

private struct PinBrushOptions: View {
    let canvas: PinMarkupCanvas
    let row: PinBrushRow

    var body: some View {
        ZStack {
            if row.isOpen {
                choices.transition(.blurReplace)
            }
        }
        .frame(width: row.width, height: PinOverlayLayout.diameter)
        .mask {
            Capsule()
                .frame(width: row.glassWidth, height: PinOverlayLayout.diameter)
                .offset(row.glassOffset)
                .offset(x: -row.center)
        }
        .offset(x: row.center)
        .allowsHitTesting(row.isOpen)
    }

    private var choices: some View {
        HStack(spacing: 0) {
            ForEach(0..<row.count, id: \.self) { i in
                if row.picker == .color {
                    let color = PinMarkupCanvas.colors[i]
                    PinBrushChoice(title: color.name, selected: canvas.colorIndex == i,
                                   diameter: 15, color: Color(nsColor: color.ink)) {
                        canvas.colorIndex = i
                        canvas.picker = nil
                    }
                } else {
                    let width = PinMarkupCanvas.widths[i]
                    PinBrushChoice(title: "画笔粗细 \(Int(width)) 点", selected: canvas.widthIndex == i,
                                   diameter: width, color: nil) {
                        canvas.widthIndex = i
                        canvas.picker = nil
                    }
                }
            }
        }
        .padding(.horizontal, PinOverlayLayout.groupPadding)
    }
}

private struct PinBrushChoice: View {
    let title: String
    let selected: Bool
    let diameter: CGFloat
    let color: Color?
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Group {
                if let color {
                    Circle().fill(color)
                        .overlay(Circle().strokeBorder(.white.opacity(0.32), lineWidth: 0.5))
                        .frame(width: diameter, height: diameter)
                } else {
                    Capsule().fill(.white).frame(width: 14, height: diameter)
                }
            }
            .frame(width: 21, height: 21)
            .background(.white.opacity(hovering ? 0.22 : 0), in: Circle())
            .overlay(Circle().strokeBorder(.white.opacity(selected ? 1 : 0), lineWidth: 1.5))
            .shadow(color: .black.opacity(0.38), radius: 0.75, y: 0.5)
            .frame(width: PinOverlayLayout.choice, height: PinOverlayLayout.diameter)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .notchTooltip(title, preferAbove: true) { hovering = $0 }
        .animation(GlassAppearance.shared.reduceMotion ? nil : .easeOut(duration: 0.08), value: hovering)
    }
}

@MainActor
final class PinWindow: NSPanel, NSSharingServiceDelegate {
    let pinID = UUID()
    let pinnedImage: NSImage
    let sourceURL: URL?
    let originalPNG: Data?
    private let sourceVersion: SourceVersion?

    // Reuse a file for sharing only while it is still the pinned version.
    // Renames and in-place edits can both leave a different image at the same path.
    struct SourceVersion: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let seconds: Int
        let nanoseconds: Int

        init?(_ url: URL) {
            var info = stat()
            guard url.isFileURL, stat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            seconds = info.st_ctimespec.tv_sec
            nanoseconds = info.st_ctimespec.tv_nsec
        }
    }
    var unchangedURL: URL? {
        guard !canvas.hasInk, let url = sourceURL, let sourceVersion, SourceVersion(url) == sourceVersion else { return nil }
        return url
    }
    fileprivate let canvas: PinMarkupCanvas
    private var restingFrame: CGRect?
    var pinnedFrame: CGRect { restingFrame ?? frame }
    let baseSize: NSSize
    private var scaleFactor: CGFloat = 1.0
    private var anchorCenter: NSPoint = .zero
    private var hudWork: DispatchWorkItem?
    private let overlayModel = PinOverlayModel()

    var onClosePin: ((UUID) -> Void)?
    var groupID: UUID?
    var memberID: UUID?
    var onFold: (() -> Void)? {
        didSet { overlayModel.onFold = onFold }
    }
    func updateFoldHint(_ text: String) {
        if overlayModel.foldHint != text { overlayModel.foldHint = text }
    }

    func positionForGroup(_ rect: CGRect, opacity: CGFloat = 1) {
        guard rect.width > 0, rect.height > 0 else { return }
        endMarkup()
        scaleFactor = rect.width / max(1, baseSize.width)
        alphaValue = min(1, max(0.15, opacity))
        setFrame(rect, display: false)
        syncAnchorCenter()
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(image: NSImage, sourceURL: URL? = nil, originalPNG: Data? = nil, origin: NSPoint? = nil, screen explicitScreen: NSScreen? = nil) {
        self.canvas = PinMarkupCanvas(image: image)
        self.pinnedImage = image
        self.sourceURL = sourceURL
        self.originalPNG = originalPNG
        self.sourceVersion = sourceURL.flatMap(SourceVersion.init)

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
        overlayModel.onMarkup = { [weak self] in self?.beginMarkup() }
        overlayModel.onDone = { [weak self] in self?.endMarkup() }
        overlayModel.onCancel = { [weak self] in self?.endMarkup(cancelled: true) }
        overlayModel.onSave = { [weak self] in self?.saveImageAs() }
        overlayModel.onAirDrop = { [weak self] in self?.sendViaAirDrop() }
        overlayModel.onReset = { [weak self] in self?.resetTransform() }

        let content = PinContentView(frame: NSRect(origin: .zero, size: initialSize), image: image, canvas: canvas, overlayModel: overlayModel)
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
            withAnimation(GlassAppearance.shared.reduceMotion ? nil : .easeOut(duration: 0.14)) {
                overlayModel.hudSymbol = symbol
                overlayModel.hudText = text
            }
        } else {
            overlayModel.hudSymbol = symbol
            overlayModel.hudText = text
        }
        let task = DispatchWorkItem { [weak self] in
            withAnimation(GlassAppearance.shared.reduceMotion ? nil : .easeOut(duration: 0.16)) {
                self?.overlayModel.hudText = nil
                self?.overlayModel.hudSymbol = nil
            }
        }
        hudWork = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1, execute: task)
    }

    func setHoveringForPreview(_ hovering: Bool) {
        withAnimation(GlassAppearance.shared.reduceMotion ? nil : .easeOut(duration: 0.14)) {
            overlayModel.showsControls = hovering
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
        guard !overlayModel.isMarking else { return }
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
        guard !overlayModel.isMarking else { return }
        let delta = event.magnification
        guard abs(delta) > 0.0005 else { return }
        let factor = max(0.5, min(1.5, 1.0 + delta))
        applyScale(scaleFactor * factor)
    }

    func resetTransform() {
        endMarkup()
        scaleFactor = 1.0
        alphaValue = 1.0
        let newOrigin = NSPoint(
            x: (anchorCenter.x - baseSize.width / 2).rounded(),
            y: (anchorCenter.y - baseSize.height / 2).rounded()
        )
        setFrame(NSRect(origin: newOrigin, size: baseSize), display: true)
        showHUD("100%", symbol: "magnifyingglass")
    }

    fileprivate func beginMarkup() {
        guard !overlayModel.isMarking, let area = (screen ?? NSScreen.main)?.visibleFrame else { return }
        ShelfTooltipPanel.shared.hide()
        (contentView as? PinContentView)?.cancelDrag()
        overlayModel.hideControls()
        restingFrame = frame
        canvas.beginEditing()

        // Extend this pin's transparent bounds below the photo. Keep the same
        // toolbar and key window, with no controls obstructing the drawing.
        let row = PinOverlayLayout.editHeight
        let scale = min(1, area.width / frame.width, (area.height - row) / frame.height)
        let photo = NSSize(width: max(1, floor(frame.width * scale)), height: max(1, floor(frame.height * scale)))
        let width = max(photo.width, PinOverlayLayout.editWidth + 2 * PinOverlayLayout.editInset)
        let height = photo.height + row
        let x = min(max(area.minX, (frame.midX - width / 2).rounded()), area.maxX - width)
        let y = min(max(area.minY, (frame.midY - photo.height / 2 - row).rounded()), floor(area.maxY - height))
        let dx = min(max(0, frame.minX - x), width - photo.width)
        overlayModel.editingRect = CGRect(origin: CGPoint(x: dx, y: row), size: photo)
        canvas.isHidden = false
        contentView?.needsLayout = true
        setFrame(CGRect(x: x, y: y, width: width, height: height), display: true)
        makeKeyAndOrderFront(nil)
        if let contentView { invalidateCursorRects(for: contentView) }
    }

    func endMarkup(cancelled: Bool = false) {
        guard let restingFrame else { return }
        canvas.endEditing(cancelled: cancelled)
        canvas.isHidden = !canvas.hasInk
        overlayModel.editingRect = nil
        self.restingFrame = nil
        ShelfTooltipPanel.shared.hide()
        contentView?.needsLayout = true
        setFrame(restingFrame, display: true)
        if let contentView { invalidateCursorRects(for: contentView) }
    }

    // Never fall back to the source file if compositing the user's ink failed.
    func exportSnapshot() -> (image: NSImage, png: Data?)? {
        guard canvas.hasInk else { return (pinnedImage, originalPNG) }
        guard let snapshot = canvas.rendered() else {
            showHUD("标注合成失败", symbol: "exclamationmark.triangle.fill")
            return nil
        }
        return (snapshot.image, snapshot.png)
    }

    func persistTempImage() -> URL? {
        guard let snapshot = exportSnapshot() else { return nil }
        return ScreenPinManager.persistTempImage(snapshot.image, originalPNG: snapshot.png)
    }

    func copyImage(to pb: NSPasteboard = .general) {
        if canvas.picker != nil { canvas.picker = nil }
        guard let snapshot = exportSnapshot() else { return }
        let copied: Bool
        if let pngData = snapshot.png {
            let item = NSPasteboardItem()
            guard item.setData(pngData, forType: .png) else {
                showHUD("复制失败", symbol: "exclamationmark.triangle.fill")
                return
            }
            pb.clearContents()
            copied = pb.writeObjects([item])
        } else {
            pb.clearContents()
            copied = pb.writeObjects([snapshot.image])
        }
        showHUD(copied ? "已复制图片" : "复制失败", symbol: copied ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
    }

    func saveImageAs() {
        guard let (image, png) = exportSnapshot() else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        let baseName = sourceURL?.deletingPathExtension().lastPathComponent
            ?? "截图贴图_\(Int(Date().timeIntervalSince1970))"
        panel.nameFieldStringValue = baseName + (canvas.hasInk ? "_标注.png" : ".png")
        panel.level = .modalPanel
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { [weak self] response in
            guard response == .OK, let destURL = panel.url else { return }
            // Don't materialize a full TIFF when cancelling or saving an existing PNG.
            let tiffSnapshot = png == nil ? image.tiffRepresentation : nil
            Task.detached(priority: .userInitiated) {
                let savedOK: Bool
                if let png {
                    savedOK = (try? png.write(to: destURL, options: .atomic)) != nil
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

    func setShelfEnabled(_ enabled: Bool) {
        if overlayModel.shelfEnabled != enabled { overlayModel.shelfEnabled = enabled }
    }

    func sendViaAirDrop() {
        ShelfTooltipPanel.shared.hide()
        guard let service = overlayModel.airDrop else {
            showHUD("隔空投送不可用", symbol: "exclamationmark.triangle.fill")
            return
        }
        // Preserve the original screenshot. A clipboard pin may outlive its source file.
        let items: [Any]
        if let url = unchangedURL,
           FileManager.default.isReadableFile(atPath: url.path),
           service.canPerform(withItems: [url]) {
            items = [url]
        } else if let snapshot = exportSnapshot(), service.canPerform(withItems: [snapshot.image]) {
            items = [snapshot.image]
        } else {
            showHUD("无法投送图片", symbol: "exclamationmark.triangle.fill")
            return
        }
        service.delegate = self
        NSApp.activate()
        makeKey()
        service.perform(withItems: items)
    }

    func sharingService(_ sharingService: NSSharingService, didFailToShareItems items: [Any], error: Error) {
        guard (error as? CocoaError)?.code != .userCancelled else { return }
        showHUD("隔空投送失败", symbol: "exclamationmark.triangle.fill")
    }

    override func sendEvent(_ event: NSEvent) {
        // Keep controls alive through a second interaction with a child button.
        if event.type == .leftMouseDown {
            overlayModel.extendControlsIfNeeded()
        } else if #available(macOS 27, *), event.type == .directTouch, event.touches(matching: .began, in: nil).isEmpty == false {
            overlayModel.extendControlsIfNeeded()
        }
        super.sendEvent(event)
    }

    func dismissPin() {
        overlayModel.hideControls()
        endMarkup()
        hudWork?.cancel()
        hudWork = nil
        (contentView as? PinContentView)?.cancelDrag()
        ShelfTooltipPanel.shared.hide()
        orderOut(nil)
        onClosePin?(pinID)
    }

    override func cancelOperation(_ sender: Any?) {
        if canvas.picker != nil { canvas.picker = nil }
        else if overlayModel.isMarking { endMarkup(cancelled: true) }
        else { dismissPin() }
    }

    override func resignKey() {
        super.resignKey()
        if canvas.picker != nil { canvas.picker = nil }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if isKeyWindow, overlayModel.isMarking, event.charactersIgnoringModifiers?.lowercased() == "z",
           modifiers == .command || modifiers == [.command, .shift] {
            if modifiers.contains(.shift) { canvas.redoStroke() } else { canvas.undoStroke() }
            return true
        }
        guard isKeyWindow,
              modifiers == .command,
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
            cancelOperation(nil)
            return
        }
        super.keyDown(with: event)
    }
}

@MainActor
private final class PinContentView: NSView {
    weak var ownerWindow: PinWindow?
    private let overlayModel: PinOverlayModel
    private let picture = NSView()
    private let imageView = NSImageView()
    private let outerBorder = CALayer()
    private let innerBorder = CALayer()
    private let overlayHost: FirstMouseHostingView<PinOverlayView>
    private var dragStartMouseLocation: NSPoint?
    private var dragStartWindowOrigin: NSPoint?
    private var didDrag = false

    override var mouseDownCanMoveWindow: Bool { false }

    init(frame: NSRect, image: NSImage, canvas: PinMarkupCanvas, overlayModel: PinOverlayModel) {
        self.overlayModel = overlayModel
        self.overlayHost = FirstMouseHostingView(rootView: PinOverlayView(model: overlayModel, canvas: canvas))
        super.init(frame: frame)
        wantsLayer = true
        picture.frame = bounds
        picture.wantsLayer = true
        picture.layer?.cornerCurve = .continuous
        picture.layer?.masksToBounds = true
        addSubview(picture)

        imageView.frame = picture.bounds
        imageView.autoresizingMask = [.width, .height]
        imageView.image = image
        imageView.imageScaling = .scaleProportionallyUpOrDown
        picture.addSubview(imageView)
        canvas.frame = picture.bounds
        picture.addSubview(canvas)

        outerBorder.cornerCurve = .continuous
        outerBorder.borderWidth = 0.75
        outerBorder.borderColor = NSColor.black.withAlphaComponent(0.22).cgColor
        picture.layer?.addSublayer(outerBorder)

        innerBorder.cornerCurve = .continuous
        innerBorder.borderWidth = 0.75
        innerBorder.borderColor = NSColor.white.withAlphaComponent(0.24).cgColor
        picture.layer?.addSublayer(innerBorder)

        overlayHost.frame = bounds
        overlayHost.autoresizingMask = [.width, .height]
        overlayHost.wantsLayer = true
        overlayHost.layer?.masksToBounds = false
        addSubview(overlayHost)
        // ShelfTouch accepts direct taps on the photo only, leaving the
        // toolbar, markup canvas and ordinary trackpad events untouched.
        ShelfTouch.install(ShelfTap(target: self, action: #selector(tappedPhoto)), on: self)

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
        picture.frame = overlayModel.editingRect ?? bounds
        let minDim = min(picture.bounds.width, picture.bounds.height)
        let corner = min(14, max(6, (minDim * 0.16).rounded()))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.layer?.cornerRadius = corner
        outerBorder.cornerRadius = corner
        outerBorder.frame = picture.bounds
        innerBorder.cornerRadius = max(0, corner - 1)
        innerBorder.frame = picture.bounds.insetBy(dx: 0.75, dy: 0.75)
        CATransaction.commit()
        if overlayModel.windowSize != bounds.size {
            let newSize = bounds.size
            DispatchQueue.main.async { [weak self] in
                guard let self, self.bounds.size == newSize, self.overlayModel.windowSize != newSize else { return }
                self.overlayModel.windowSize = newSize
            }
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        if let rect = overlayModel.editingRect {
            if rect.contains(local) { return ownerWindow?.canvas }
            if local.y < PinOverlayLayout.pickerHeight && ownerWindow?.canvas.picker == nil { return nil }
            return local.y < PinOverlayLayout.editHeight ? overlayHost.hitTest(local) : nil
        }
        if overlayModel.showsControls {
            let layout = PinOverlayLayout(size: bounds.size)
            let fold = overlayModel.shelfEnabled && layout.fitsFold && layout.cornerRect(leading: true).contains(local)
            if fold || layout.cornerRect(leading: false).contains(local),
               let hit = overlayHost.hitTest(local) { return hit }
            if layout.fitsToolbar, layout.toolbarRect.insetBy(dx: -2, dy: -2).contains(local),
               let hit = overlayHost.hitTest(local) {
                return hit
            }
        }
        return self
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if let rect = overlayModel.editingRect { addCursorRect(rect, cursor: .crosshair) }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    @objc private func tappedPhoto() {
        overlayModel.revealControls()
    }

    override func mouseEntered(with event: NSEvent) {
        overlayModel.pointerInside(true)
    }

    override func mouseExited(with event: NSEvent) {
        overlayModel.pointerInside(false)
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
        let tapped = dragStartMouseLocation != nil && !didDrag && event.clickCount == 1
        cancelDrag()
        if tapped { overlayModel.revealControls() }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            cancelDrag()
            overlayModel.hideControls()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        if overlayModel.shelfEnabled {
            let item = menu.addItem(withTitle: FileProcessAction.collectPins.title, action: #selector(foldGroup), keyEquivalent: "")
            item.target = self
            item.toolTip = overlayModel.foldHint
            menu.addItem(.separator())
        }
        let copyItem = NSMenuItem(title: PinCommand.copy, action: #selector(copyAction), keyEquivalent: "c")
        copyItem.target = self
        menu.addItem(copyItem)

        let markItem = menu.addItem(withTitle: overlayModel.isMarking ? PinCommand.finishMarkup : PinCommand.markup,
                                    action: #selector(markupAction), keyEquivalent: "")
        markItem.target = self
        markItem.image = NSImage(systemSymbolName: overlayModel.isMarking ? "checkmark" : "pencil", accessibilityDescription: nil)

        if overlayModel.isMarking {
            let cancel = menu.addItem(withTitle: PinCommand.cancelMarkup, action: #selector(cancelMarkupAction), keyEquivalent: "")
            cancel.target = self
            cancel.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)
        }

        let saveItem = NSMenuItem(title: PinCommand.save, action: #selector(saveAction), keyEquivalent: "s")
        saveItem.target = self
        menu.addItem(saveItem)

        let airDropItem = NSMenuItem(title: PinCommand.share, action: #selector(airDropAction), keyEquivalent: "")
        airDropItem.target = self
        airDropItem.image = PinAirDrop.menuIcon
        menu.addItem(airDropItem)

        menu.addItem(.separator())

        let resetItem = NSMenuItem(title: PinCommand.reset, action: #selector(resetAction), keyEquivalent: "0")
        resetItem.target = self
        menu.addItem(resetItem)

        let closeItem = NSMenuItem(title: PinCommand.close, action: #selector(closeAction), keyEquivalent: "")
        closeItem.target = self
        menu.addItem(closeItem)

        return menu
    }

    @objc private func copyAction() { ownerWindow?.copyImage() }
    @objc private func markupAction() {
        if overlayModel.isMarking { ownerWindow?.endMarkup() } else { ownerWindow?.beginMarkup() }
    }
    @objc private func cancelMarkupAction() { ownerWindow?.endMarkup(cancelled: true) }
    @objc private func saveAction() { ownerWindow?.saveImageAs() }
    @objc private func foldGroup() { ownerWindow?.onFold?() }
    @objc private func airDropAction() { ownerWindow?.sendViaAirDrop() }
    @objc private func resetAction() { ownerWindow?.resetTransform() }
    @objc private func closeAction() { ownerWindow?.dismissPin() }
}
