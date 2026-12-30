import AppKit
import Combine

// Keep paths in the source bitmap's coordinate system. Zoom, window opacity
// and the display backing scale never become part of the exported image.
@MainActor
final class PinMarkupCanvas: NSView, ObservableObject {
    static let colors: [(name: String, ink: NSColor)] = [
        ("红色", NSColor(srgbRed: 1, green: 0.23, blue: 0.19, alpha: 1)),
        ("橙色", NSColor(srgbRed: 1, green: 0.58, blue: 0.04, alpha: 1)),
        ("黄色", NSColor(srgbRed: 1, green: 0.84, blue: 0.04, alpha: 1)),
        ("绿色", NSColor(srgbRed: 0.19, green: 0.82, blue: 0.35, alpha: 1)),
        ("蓝色", NSColor(srgbRed: 0.04, green: 0.52, blue: 1, alpha: 1)),
        ("紫色", NSColor(srgbRed: 0.75, green: 0.35, blue: 1, alpha: 1)),
        ("白色", .white), ("黑色", .black)
    ]
    static let widths: [CGFloat] = [2, 4, 7, 11]

    enum Picker: CaseIterable { case color, width }
    @Published var picker: Picker?
    @Published var colorIndex = 0
    @Published var widthIndex = 1
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false

    private final class Stroke {
        let path = CGMutablePath()
        let color: CGColor
        let width: CGFloat
        var last: CGPoint

        init(at point: CGPoint, color: CGColor, width: CGFloat) {
            self.color = color
            self.width = width
            last = point
            path.move(to: point)
        }

        func append(_ point: CGPoint) {
            let mid = CGPoint(x: (last.x + point.x) / 2, y: (last.y + point.y) / 2)
            path.addQuadCurve(to: mid, control: last)
            last = point
        }

        func draw(in context: CGContext) {
            if path.isEmpty || path.boundingBox.size == .zero {
                context.setFillColor(color)
                context.fillEllipse(in: CGRect(origin: last, size: .zero).insetBy(dx: -width/2, dy: -width/2))
            } else {
                context.setStrokeColor(color)
                context.setLineWidth(width)
                context.addPath(path)
                context.addLine(to: last)
                context.strokePath()
            }
        }
    }

    private let source: NSImage
    private let pixels: CGSize
    private var strokes: [Stroke] = []
    private var undone: [Stroke] = []
    // Finished strokes are immutable. Keep the two history stacks as they
    // were on entry even if a new stroke invalidates the old redo branch.
    private var checkpoint: (strokes: [Stroke], undone: [Stroke], color: Int, width: Int)?
    private var current: Stroke?
    private var cached: (image: NSImage, png: Data)?
    var hasInk: Bool { !strokes.isEmpty || current != nil }

    init(image: NSImage) {
        source = image
        pixels = PinWindow.bestPixelSize(of: image)
        super.init(frame: .zero)
        autoresizingMask = [.width, .height]
        isHidden = true
    }

    required init?(coder: NSCoder) { nil }

    func beginEditing() {
        checkpoint = (strokes, undone, colorIndex, widthIndex)
    }

    func endEditing(cancelled: Bool) {
        picker = nil
        if cancelled, let checkpoint {
            current = nil
            strokes = checkpoint.strokes
            undone = checkpoint.undone
            colorIndex = checkpoint.color
            widthIndex = checkpoint.width
            changed()
        } else {
            finishStroke()
        }
        checkpoint = nil
    }

    private var imageRect: CGRect {
        let factor = min(bounds.width / max(1, source.size.width), bounds.height / max(1, source.size.height))
        let w = source.size.width * factor, h = source.size.height * factor
        return CGRect(x: bounds.midX - w/2, y: bounds.midY - h/2, width: w, height: h)
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func menu(for event: NSEvent) -> NSMenu? { window?.contentView?.menu(for: event) }

    private func pixelPoint(_ event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        let rect = imageRect
        return CGPoint(x: (point.x - rect.minX) * pixels.width / rect.width,
                       y: (point.y - rect.minY) * pixels.height / rect.height)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKeyAndOrderFront(nil)
        if picker != nil { picker = nil }
        guard !imageRect.isEmpty, imageRect.contains(convert(event.locationInWindow, from: nil)) else { return }
        finishStroke()
        current = Stroke(at: pixelPoint(event), color: Self.colors[colorIndex].ink.cgColor,
                         width: Self.widths[widthIndex] * pixels.width / imageRect.width)
        undone.removeAll()
        changed()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let current else { return }
        let point = pixelPoint(event)
        guard point != current.last else { return }
        // Only invalidate the tail of a live curve, even on a full-screen pin.
        let rect = imageRect
        let start = current.path.currentPoint, last = current.last
        let minX = min(start.x, last.x, point.x), minY = min(start.y, last.y, point.y)
        let box = CGRect(x: minX, y: minY, width: max(start.x, last.x, point.x) - minX,
                         height: max(start.y, last.y, point.y) - minY)
        let scale = CGAffineTransform(translationX: rect.minX, y: rect.minY)
            .scaledBy(x: rect.width / pixels.width, y: rect.height / pixels.height)
        current.append(point)
        cached = nil
        setNeedsDisplay(box.insetBy(dx: -current.width, dy: -current.width).applying(scale).insetBy(dx: -2, dy: -2))
    }

    override func mouseUp(with event: NSEvent) {
        mouseDragged(with: event)
        finishStroke()
    }

    private func finishStroke() {
        guard let current else { return }
        strokes.append(current)
        self.current = nil
    }

    func undoStroke() {
        if picker != nil { picker = nil }
        finishStroke()
        guard let stroke = strokes.popLast() else { return }
        undone.append(stroke)
        changed()
    }

    func redoStroke() {
        if picker != nil { picker = nil }
        guard let stroke = undone.popLast() else { return }
        strokes.append(stroke)
        changed()
    }

    private func changed() {
        cached = nil
        canUndo = hasInk
        canRedo = !undone.isEmpty
        needsDisplay = true
    }

    private func drawInk(in context: CGContext) {
        context.setLineCap(.round)
        context.setLineJoin(.round)
        for stroke in strokes { stroke.draw(in: context) }
        current?.draw(in: context)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard hasInk, let context = NSGraphicsContext.current?.cgContext else { return }
        let rect = imageRect
        context.saveGState()
        context.clip(to: rect)
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: rect.width / pixels.width, y: rect.height / pixels.height)
        drawInk(in: context)
        context.restoreGState()
    }

    // Render once per edit, only when a copy, save, share or fold needs pixels.
    func rendered() -> (image: NSImage, png: Data)? {
        if let cached { return cached }
        let space = (source.representations.first as? NSBitmapImageRep)?.colorSpace.cgColorSpace
        let rgb = space?.model == .rgb && space?.supportsOutput == true ? space : CGColorSpace(name: CGColorSpace.sRGB)
        guard let rgb, let context = CGContext(data: nil, width: Int(pixels.width), height: Int(pixels.height),
                bitsPerComponent: 8, bytesPerRow: 0, space: rgb,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        source.draw(in: CGRect(origin: .zero, size: pixels), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        drawInk(in: context)
        guard let result = context.makeImage() else { return nil }
        let rep = NSBitmapImageRep(cgImage: result)
        rep.size = source.size
        guard let data = rep.representation(using: .png, properties: [:]) else { return nil }
        let image = NSImage(size: source.size)
        image.addRepresentation(rep)
        cached = (image, data)
        return cached
    }
}
