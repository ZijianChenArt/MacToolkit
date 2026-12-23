import AppKit
import QuartzCore
import QuickLookThumbnailing
import UniformTypeIdentifiers
import ImageIO
import AVFoundation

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

    private var files: [ShelfFile] = []
    private var page = 0
    private var selected = Set<UUID>()
    private var lastClicked: UUID?
    private var tiles: [ShelfTile] = []
    private weak var summary: NSTextField?
    private weak var selectControl: NSButton?
    private let pageSize = ShelfLayout.pageSize

    override init(frame: NSRect) {
        super.init(frame: frame)
        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        layer?.masksToBounds = true

        // Keep one untinted surface. AppKit controls its clarity and refraction
        // as the shelf enters and leaves the key-window state.
        glass.style = .clear
        if #available(macOS 27.0, *) { glass.effectIsInteractive = true }
        addSubview(glass)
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
        cameraCore.colors = [1.0, 1, 0.87, 0.36, 0.05, 0].map { NSColor.black.withAlphaComponent($0).cgColor }
        cameraCore.locations = [0, 0.53, 0.59, 0.73, 0.91, 1]
        lens.layer?.addSublayer(cameraCore)
        shoulders.fillColor = NSColor.black.cgColor
        shoulders.zPosition = 2
        layer?.addSublayer(shoulders)
        content.wantsLayer = true
        content.layer?.shadowColor = NSColor.black.cgColor
        content.layer?.shadowOpacity = 0.55
        content.layer?.shadowRadius = 2.3
        content.layer?.shadowOffset = CGSize(width: 0, height: -0.5)
        lens.addSubview(content)
        addTrackingArea(NSTrackingArea(rect: .zero,
            options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited, .enabledDuringMouseDrag],
            owner: self, userInfo: nil))
        setAccessibilityLabel("文件暂存区")
    }

    required init?(coder: NSCoder) { nil }

    func stopAnimation() {
        link?.invalidate()
        link = nil
        animationCompletion = nil
        destination = 0
        progress = 0
        pose = Pose()
    }

    func expand(retrieving: Bool = false) {
        self.retrieving = retrieving
        animate(to: 1, completion: nil)
    }

    func retract(completion: @escaping () -> Void) {
        animate(to: 0, completion: completion)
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
        if link == nil {
            let display = displayLink(target: self, selector: #selector(tick))
            display.add(to: .main, forMode: .common)
            link = display
        }
        render()
    }

    @objc private func tick() {
        let elapsed = (CACurrentMediaTime() - start) / duration
        phase = min(elapsed, 1)
        progress = origin + (destination - origin) * phase
        render()
        if elapsed >= 1 { finish() }
    }

    private func finish() {
        link?.invalidate()
        link = nil
        if destination == 1 { window?.invalidateShadow() }
        let callback = animationCompletion
        animationCompletion = nil
        callback?()
    }

    private func smooth(_ x: CGFloat) -> CGFloat {
        let t = min(1, max(0, x))
        return t * t * (3 - 2 * t)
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
        if !dropActive && !files.isEmpty { return bounds }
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
        pose = surface(at: phase)
        let breadth = pose.breadth, depth = pose.depth
        let spring = pose.bounce
        let finalWidth = bounds.width - (floating ? 10 : 20)
        let right = compactRight * (1 - breadth)
        let width = neck + (finalWidth - neck) * breadth + 3.2 * spring + right
        let initial: CGFloat = floating ? (compactExtension > 0 ? compactExtension : 32) : cameraHeight + compactExtension
        let height = max(1, initial + (bounds.height - 7 - initial) * depth + 4.2 * spring)
        let r = floating ? min(32, height / 2) : min(13 + 16 * depth, height / 2)
        let extra: CGFloat = floating ? 0 : 60
        let rect = NSRect(x: (bounds.width - width + right) / 2, y: -extra, width: width, height: height + extra)
        glass.frame = rect
        glass.cornerRadius = r
        lens.frame = glass.bounds
        lens.layer?.cornerRadius = r
        shade.frame = CGRect(x: 0, y: extra, width: width, height: height)
        // Match the idle external capsule at both ends. Grow the material
        // and its gradient with the lens, independent of the file hit areas.
        let material = floating && !opaqueBackdrop ? smooth(depth) : 1
        let idle = ShelfLayout.compactGlassOpacity
        glass.alphaValue = idle + (1 - idle) * material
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
            let radiusX = max(neck * 1.42, width * 0.79)
            let radiusY = cameraHeight * 2.6 + compactExtension * (1 - breadth)
            cameraCore.frame = CGRect(x: width / 2 - radiusX, y: extra, width: radiusX * 2, height: radiusY)
            // Keep black above the camera. The gradient ends before the lower edge.
            let solid = min(0.97, (cameraHeight + 2) / height)
            shade.locations = [0, NSNumber(value: solid), NSNumber(value: solid + 0.12 * (1 - solid)),
                               NSNumber(value: solid + 0.35 * (1 - solid)), NSNumber(value: solid + 0.77 * (1 - solid))]
        }
        let showingFiles = !dropActive && !files.isEmpty
        let reveal = pose.reveal
        content.alphaValue = reveal
        // Keep the file row fixed to the screen while the glass opens around it.
        // The lens clips both material overlays and controls to the same shape.
        content.frame = contentArea.offsetBy(dx: -rect.minX, dy: extra - (showingFiles ? 0 : 6 * (1 - reveal)))
        alphaValue = reduceMotion ? progress : (!floating || destination == 1 || compactExtension > 0 ? 1 : min(1, progress * 8))
    }

    func releaseContent() {
        for tile in tiles { tile.cancelThumbnail() }
        tiles.removeAll()
        content.subviews.forEach { $0.removeFromSuperview() }
        files.removeAll()
    }

    func discardStaleContent(for current: [ShelfFile]) {
        if !files.isEmpty && !files.elementsEqual(current, by: { $0.id == $1.id }) { releaseContent() }
    }

    func present(files incomingFiles: [ShelfFile], incoming: Bool, dropped: Bool = false, reusePage: Bool = false) {
        let opaque = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        // Keep at most one rendered page per screen. Reuse it on hover and
        // reversal, but rebuild after a rename, page change, new drop or removal.
        let previews = UserDefaults.standard.object(forKey: "shelf.mediaPreviews") as? Bool ?? true
        let dock = UserDefaults.standard.bool(forKey: "shelf.dockPreviews")
        if dock == dockPreviews, previews == mediaPreviews, reusePage, !incoming, !dropped, !dropActive, !tiles.isEmpty, opaque == opaqueBackdrop,
           files.elementsEqual(incomingFiles, by: { $0.id == $1.id }),
           tiles.allSatisfy({ $0.displayedURL == $0.file.displayURL }) {
            refreshSelection()
            render()
            return
        }
        releaseContent()
        dropActive = incoming
        files = incomingFiles
        if dropped {
            page = 0
            selected.removeAll()
            lastClicked = nil
        }
        selected.formIntersection(Set(files.map(\.id)))
        page = min(page, max(0, (files.count - 1) / pageSize))
        content.frame = contentArea
        opaqueBackdrop = opaque
        mediaPreviews = previews
        dockPreviews = dock
        // The controls live inside glass. Make their background opaque for
        // Reduce Transparency instead of hiding the entire view hierarchy.
        if floating { shade.locations = [0, 0.12, 0.35, 0.77] }
        let alpha: [CGFloat] = floating ? [0.67, 0.49, 0.28, 0] : [1, 0.95, 0.72, 0.42, 0]
        shade.colors = alpha.map { value in
            opaque ? NSColor(white: 0.17 * (1 - value), alpha: 1).cgColor
                   : NSColor.black.withAlphaComponent(value).cgColor
        }
        // On a quick release, keep the current geometry and finish at the
        // file-view pace. Start the clock before requesting any thumbnails.
        let quickDrop = dropped && link != nil && destination == 1 && pose.depth < 0.98
        if quickDrop {
            retrieving = true
            animate(to: 1, completion: nil)
        }
        if incoming || files.isEmpty { presentEmpty() } else { presentFiles() }
        if quickDrop { tick() } else { render() }
    }

    private func presentEmpty() {
        let mid = (contentArea.height - 7) / 2
        let symbol = NSImageView(frame: NSRect(x: bounds.midX - 21, y: mid - 32, width: 42, height: 33))
        symbol.image = NSImage(systemSymbolName: "tray.and.arrow.down.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 27, weight: .medium))
        symbol.imageScaling = .scaleProportionallyDown
        symbol.contentTintColor = .white
        content.addSubview(symbol)
        let title = dropActive ? "松开即可暂存" : "将文件拖到这里"
        let prompt = label(title, 15, .semibold, 1,
                           NSRect(x: 16, y: mid + 9, width: bounds.width - 32, height: 22))
        // Keep the prompt legible on pale wallpaper without darkening the whole panel.
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.70)
        shadow.shadowBlurRadius = 2.5
        shadow.shadowOffset = NSSize(width: 0, height: -0.5)
        prompt.shadow = shadow
        symbol.shadow = shadow
        if !dropActive {
            button("chevron.up", "收起", x: bounds.width - 51, action: #selector(closeAction))
        }
    }

    private var notchHeader: Bool { !floating && !dropActive && !files.isEmpty }
    private var headerY: CGFloat { notchHeader ? (cameraHeight / 2).rounded() : 22 }

    private func presentFiles() {
        let compact = notchHeader
        let paged = files.count > pageSize
        let leftEnd = compact ? floor((bounds.width - neck) / 2) - 5 : bounds.midX - 57
        // Paging replaces the title on the left wing, leaving the camera clear.
        if !compact || !paged {
            label("文件暂存", 14, .semibold, 1, NSRect(x: compact ? 23 : 29, y: headerY - 10,
                  width: 63, height: 20), alignment: .left)
        }
        let countX: CGFloat = compact ? (paged ? 97 : 86) : 94
        let text = label("", 12, .medium, 0.92, NSRect(x: countX, y: headerY - 8,
                         width: leftEnd - countX, height: 18), alignment: .left)
        text.lineBreakMode = .byTruncatingTail
        summary = text
        if paged {
            let offset: CGFloat = compact ? 15 : bounds.midX - 54
            let span: CGFloat = compact ? 26 : 56
            button("chevron.left", "上一页", x: offset, action: #selector(previousPage)).isEnabled = page > 0
            label("\(page + 1)/\((files.count + pageSize - 1) / pageSize)", 11, .medium, 0.90,
                  NSRect(x: offset + 26, y: headerY - 8, width: span, height: 17))
            button("chevron.right", "下一页", x: offset + 26 + span, action: #selector(nextPage)).isEnabled = (page + 1) * pageSize < files.count
        }
        if files.count > 1 {
            selectControl = textButton("全选", hint:"选择所有页的文件", x:bounds.width - (compact ? 136 : 166),
                                       width:compact ? 54 : 68, action:#selector(selectAllFiles))
        }
        textButton("清空", hint:"清空暂存区，保留原文件", x:bounds.width - (compact ? 82 : 98),
                   width:compact ? 38 : 46, action:#selector(clearAction))
        button("chevron.up", "收起", x: bounds.width - (compact ? 44 : 51), action: #selector(closeAction))

        let visible = files.dropFirst(page * pageSize).prefix(pageSize)
        let pitch: CGFloat = (bounds.width - 46) / CGFloat(pageSize)
        let left = (bounds.width - CGFloat(visible.count) * pitch) / 2
        for (index, file) in visible.enumerated() {
            let tile = ShelfTile(file: file, shelf: self)
            let center = left + (CGFloat(index) + 0.5) * pitch
            tile.setFrameOrigin(NSPoint(x:(center - tile.frame.width / 2).rounded(), y: compact ? cameraHeight + 5 : 41))
            content.addSubview(tile)
            tiles.append(tile)
        }
        refreshSelection()
    }

    @discardableResult
    private func textButton(_ title:String, hint:String, x:CGFloat, width:CGFloat, action: Selector) -> NSButton {
        let control = NSButton(title:title, target:self, action:action)
        control.frame = NSRect(x:x, y:headerY - 13, width:width, height:26)
        control.toolTip = hint
        control.isBordered = false
        control.font = .systemFont(ofSize:12, weight:.medium)
        control.contentTintColor = .white
        content.addSubview(control)
        return control
    }

    @discardableResult
    private func label(_ text: String, _ size: CGFloat, _ weight: NSFont.Weight, _ alpha: CGFloat,
                       _ frame: NSRect, alignment: NSTextAlignment = .center) -> NSTextField {
        let view = NSTextField(labelWithString: text)
        view.frame = frame
        view.alignment = alignment
        view.textColor = NSColor.white.withAlphaComponent(alpha)
        view.font = NSFont.systemFont(ofSize: size, weight: weight)
        content.addSubview(view)
        return view
    }

    @discardableResult
    private func button(_ symbol: String, _ hint: String, x: CGFloat, action: Selector) -> NSButton {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: hint)!
        let control = NSButton(image: image, target: self, action: action)
        control.frame = NSRect(x: x, y: headerY - 13, width: 26, height: 26)
        control.toolTip = hint
        control.isBordered = false
        control.contentTintColor = NSColor.white.withAlphaComponent(0.8)
        content.addSubview(control)
        return control
    }

    @objc private func clearAction() { owner?.remove(Set(files.map(\.id))) }
    @objc private func closeAction() { closeShelf() }
    @objc private func previousPage() { page -= 1; present(files: files, incoming: false) }
    @objc private func nextPage() { page += 1; present(files: files, incoming: false) }
    @objc private func selectAllFiles() {
        selected = selected.count == files.count ? [] : Set(files.map(\.id))
        refreshSelection()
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

    private func refreshSelection() {
        for tile in tiles { tile.highlight(selected.contains(tile.file.id)) }
        selectControl?.title = selected.count == files.count ? "取消全选" : "全选"
        summary?.textColor = NSColor.white.withAlphaComponent(0.92)
        summary?.toolTip = nil
        summary?.stringValue = notchHeader && selected.count > 1 ? "已选\(selected.count)" : selected.count > 1 ? "已选 \(selected.count) 项" : "\(files.count) 项"
    }

    fileprivate func export(_ id: UUID) -> [(UUID, URL)] {
        let ids: Set<UUID> = selected.contains(id) ? selected : [id]
        let values: [(UUID, URL)] = files.compactMap { file in
            guard ids.contains(file.id), let url = file.resolved,
                  file.fromDock || ShelfFile.usesPathOnly(url) || FileManager.default.fileExists(atPath: url.path) else { return nil }
            return (file.id, url)
        }
        guard values.count == ids.count else {
            summary?.stringValue = "原文件不可用"
            summary?.textColor = .systemYellow
            summary?.toolTip = "请检查原文件位置或连接磁盘"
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
    private let closeButton = NSButton()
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
        selection.frame = CGRect(x: 14, y: 0, width: 58, height: 58)
        selection.cornerRadius = 10
        selection.cornerCurve = .continuous
        selection.backgroundColor = NSColor(white: 0.54, alpha: 0.55).cgColor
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
        closeButton.frame = NSRect(x: 70, y: 0, width: 16, height: 20)
        closeButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "移除")
        closeButton.image = closeButton.image?.withSymbolConfiguration(.init(pointSize: 10, weight: .medium))
        closeButton.isBordered = false
        closeButton.alphaValue = 0.58
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited], owner: self))
        closeButton.contentTintColor = .white
        closeButton.toolTip = "移出暂存区，保留原文件"
        closeButton.target = self
        closeButton.action = #selector(removeFile)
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
            DispatchQueue.main.async {
                guard let self, self.thumbnail != nil, let item else { return }
                self.image.image = item.nsImage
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
    override func mouseEntered(with event: NSEvent) { closeButton.alphaValue = 1 }
    override func mouseExited(with event: NSEvent) { closeButton.alphaValue = 0.58 }
    func highlight(_ selected: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        selection.isHidden = !selected
        CATransaction.commit()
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
}
