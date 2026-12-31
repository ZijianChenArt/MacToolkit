import AppKit
import Combine
import SwiftUI

// The low tier never asks SwiftUI to lay out cards in response to a scroll.
// Keep a bounded band of native rows on either side of the visible clip.
struct FlatClipboardList: NSViewRepresentable {
    let manager: ClipboardManager
    let state: ClipboardPopupState
    let matches: ClipboardPopupState.Matches
    let selection: UUID?
    let overGlass: Bool
    let glassLevel: GlassAppearance.Level
    let bottom: ClipboardEdges.BottomFade

    func makeNSView(context: Context) -> FlatHistoryScroll { FlatHistoryScroll() }
    func updateNSView(_ scroll: FlatHistoryScroll, context: Context) {
        scroll.update(self)
    }

    static func dismantleNSView(_ scroll: FlatHistoryScroll, coordinator: ()) {
        scroll.reset()
    }
}

@MainActor
final class FlatHistoryScroll: NSScrollView {
    private final class Document: NSView {
        override var isFlipped: Bool { true }
    }

    // A solid tray only needs two narrow strips. Over glass the same
    // fade must reveal the material instead of painting a black seam.
    private final class EdgeFade: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func makeBackingLayer() -> CALayer { CAGradientLayer() }

        init() {
            super.init(frame: .zero)
            wantsLayer = true
            guard let gradient = layer as? CAGradientLayer else { return }
            gradient.startPoint = CGPoint(x: 0.5, y: 1)
            gradient.endPoint = CGPoint(x: 0.5, y: 0)
            gradient.colors = [0.98, 0.36, 0].map { NSColor.black.withAlphaComponent($0).cgColor }
        }

        required init?(coder: NSCoder) { nil }

        func setBottom(_ fade: ClipboardEdges.BottomFade) {
            guard let gradient = layer as? CAGradientLayer else { return }
            gradient.colors = fade.stops.map { NSColor.black.withAlphaComponent(1 - $0.opacity).cgColor }
            gradient.locations = fade.stops.map { NSNumber(value: Double($0.y / fade.height)) }
        }

        func reveal(over distance: CGFloat) {
            let opacity = min(1, max(0, distance / max(1, bounds.height)))
            if alphaValue != opacity { alphaValue = opacity }
        }
    }

    private let upperFade = EdgeFade()
    private let lowerFade = EdgeFade()
    private let topFadeHeight: CGFloat = 18
    private let glassFade = CAGradientLayer()
    private let document = Document()
    private let pitch: CGFloat = 58
    private var input: FlatClipboardList?
    private var revision: UInt64?
    private var query = ""
    private var filter = ClipboardFilterTab.all
    private var shelfEnabled = false
    private var pinEnabled = false
    private var rows: [Int: HistoryRow] = [:]
    private var motionSubscription: AnyCancellable?
    private var motion = ClipboardMotion.Offsets()
    private var cachedRange = 0..<0
    private var cachedWidth: CGFloat = 0
    private var hoverTimer: Timer?
    private weak var hovered: HistoryRow?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        drawsBackground = false
        borderType = .noBorder
        automaticallyAdjustsContentInsets = false
        hasVerticalScroller = true
        hasHorizontalScroller = false
        autohidesScrollers = true
        scrollerStyle = .overlay
        document.wantsLayer = true
        documentView = document
        glassFade.startPoint = CGPoint(x: 0.5, y: 0)
        glassFade.endPoint = CGPoint(x: 0.5, y: 1)
        addSubview(upperFade, positioned: .above, relativeTo: contentView)
        addSubview(lowerFade, positioned: .above, relativeTo: contentView)
        document.addTrackingArea(NSTrackingArea(rect: .zero,
            options: [.activeAlways, .inVisibleRect, .mouseMoved, .mouseEnteredAndExited],
            owner: self, userInfo: nil))
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled),
            name: NSView.boundsDidChangeNotification, object: contentView)
    }

    required init?(coder: NSCoder) { nil }

    func reset() {
        motionSubscription = nil
        motion = .init()
        AlwaysHoverTracker.shared.setScrolling(false, in: self)
        input = nil
        hoverTimer?.invalidate()
        hoverTimer = nil
        hovered = nil
        rows.values.forEach { $0.recycle(); $0.removeFromSuperview() }
        rows.removeAll()
        cachedRange = 0..<0
    }

    func update(_ next: FlatClipboardList) {
        if input?.state !== next.state {
            motionSubscription = next.state.motion.$offsets.sink { [weak self] offsets in
                guard let self else { return }
                self.motion = offsets
                self.updateRowMotion()
            }
        }
        let changeFade = input?.overGlass != next.overGlass
        let changeGlass = changeFade || input?.glassLevel != next.glassLevel
        let changeBottom = input?.bottom.inset != next.bottom.inset
        let newFilter = query != next.state.query || filter != next.state.filter
        let reload = input?.manager !== next.manager || revision != next.manager.itemsRevision ||
            newFilter || pinEnabled != next.state.screenPinEnabled || shelfEnabled != next.state.shelfEnabled
        let selectionChanged = next.selection != input?.selection
        input = next
        if changeBottom {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            lowerFade.setBottom(next.bottom)
            glassFade.colors = ([0.02, 0.64, 1] + next.bottom.stops.map(\.opacity)).map {
                NSColor.black.withAlphaComponent($0).cgColor
            }
            glassFade.locations = nil
            // Grow the inset before growing the viewport. On collapse,
            // shrink it after layout so AppKit never clamps the last row
            // to a temporarily taller list.
            if next.bottom.inset > contentInsets.bottom { contentInsets.bottom = next.bottom.inset }
            needsLayout = true
            CATransaction.commit()
        }
        if changeFade {
            upperFade.isHidden = next.overGlass
            lowerFade.isHidden = next.overGlass
            if next.overGlass { contentView.wantsLayer = true }
            contentView.layer?.mask = next.overGlass ? glassFade : nil
        }
        query = next.state.query
        filter = next.state.filter
        revision = next.manager.itemsRevision
        shelfEnabled = next.state.shelfEnabled
        pinEnabled = next.state.screenPinEnabled
        if reload {
            cachedRange = 0..<0
            resizeDocument()
            if newFilter { contentView.scroll(to: .zero) }
            fill(force: true)
        } else if changeFade {
            for row in rows.values { row.overGlass = next.overGlass }
            fill()
        }
        if changeGlass {
            for row in rows.values { row.refreshButtons() }
        }
        if selectionChanged {
            if let id = next.selection, let i = next.matches.firstIndex(where: { $0.id == id }) {
                let target = NSRect(x: 0, y: CGFloat(i) * pitch, width: 1, height: pitch)
                document.scrollToVisible(target)
            }
            for row in rows.values { row.selected = row.id == next.selection }
        }
    }

    override func layout() {
        super.layout()
        if let input, input.bottom.inset < contentInsets.bottom { contentInsets.bottom = input.bottom.inset }
        resizeDocument()
        let viewport = contentView.frame
        let width = max(0, viewport.width - ShelfLayout.clipboardScrollerGutter)
        upperFade.frame = NSRect(x: viewport.minX, y: isFlipped ? viewport.minY : viewport.maxY - topFadeHeight,
                                 width: width, height: topFadeHeight)
        let bottom = input?.bottom.height ?? 0
        lowerFade.frame = NSRect(x: viewport.minX, y: isFlipped ? viewport.maxY - bottom : viewport.minY,
                                 width: width, height: bottom)
        fill()
    }

    // Only this part of the scroll view can accept clicks or hover.
    var listBounds: NSRect {
        var rect = contentView.bounds
        rect.size.height = max(0, rect.height - contentInsets.bottom)
        return rect
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard listBounds.contains(contentView.convert(point, from: superview)) else { return nil }
        return super.hitTest(point)
    }

    private func resizeDocument() {
        guard let input else { return }
        let size = NSSize(width: contentSize.width, height: max(listBounds.height, CGFloat(input.matches.count) * pitch))
        if size != document.frame.size { document.setFrameSize(size) }
    }

    @objc private func scrolled() {
        guard input != nil else { return }
        fill()
        if let timer = hoverTimer {
            timer.fireDate = Date(timeIntervalSinceNow: 0.085)
        } else {
            AlwaysHoverTracker.shared.setScrolling(true, in: self)
            setHover(nil)
            let timer = Timer(timeInterval: 0.085, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.hoverTimer = nil
                    AlwaysHoverTracker.shared.setScrolling(false, in: self)
                    if let window = self.window { self.track(window.mouseLocationOutsideOfEventStream) }
                }
            }
            hoverTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    private func fill(force: Bool = false) {
        guard let input, listBounds.height > 0 else { return }
        let clip = contentView.bounds
        // The color ramp stays fixed in the visible list, even when a
        // partial scroll doesn't need to refill the row pool.
        defer {
            if input.overGlass {
                // Include the toolbar above the viewport and the drawer below.
                var list = clip
                list.origin.y -= ClipboardEdges.searchReach
                list.size.height += ClipboardEdges.searchReach - ShelfLayout.verticalInset
                for index in visibleSlots(in: clip) { rows[index]?.shade(in: list) }
            }
        }
        if input.overGlass {
            // Only the upper ramp retracts at rest. The last stop always
            // coincides with the lower edge, including during rubber-banding.
            let extra = max(0, topFadeHeight - max(0, clip.minY))
            var frame = clip
            frame.origin.y -= extra
            frame.size.height += extra
            if glassFade.frame != frame || glassFade.locations == nil {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                if glassFade.bounds.size != frame.size || glassFade.locations == nil {
                    let top = topFadeHeight / frame.height
                    let stops = input.bottom.stops.map {
                        1 - (input.bottom.height - $0.y) / frame.height
                    }
                    glassFade.locations = ([0, top / 2, top] + stops).map { NSNumber(value: Double($0)) }
                }
                glassFade.frame = frame
                CATransaction.commit()
            }
        } else {
            upperFade.reveal(over: clip.minY)
        }
        let width = max(0, clip.width - ShelfLayout.clipboardScrollerGutter)
        // A fixed band prevents subview churn as partial rows enter and leave.
        let count = min(input.matches.count, Int(ceil(clip.height / pitch)) + 13)
        let start = min(input.matches.count - count, max(0, Int(floor(clip.minY / pitch)) - 6))
        let range = start..<(start + count)
        guard force || cachedRange != range || cachedWidth != width else { return }
        let oldWidth = cachedWidth
        cachedWidth = width
        cachedRange = range
        var pool: [HistoryRow] = []
        for key in rows.keys where !range.contains(key) {
            if let row = rows.removeValue(forKey: key) {
                if hovered === row { setHover(nil) }
                pool.append(row)
            }
        }
        for i in range {
            let existing = rows[i]
            guard force || existing == nil || oldWidth != width else { continue }
            let row = existing ?? pool.popLast() ?? HistoryRow()
            if row.superview == nil { document.addSubview(row) }
            rows[i] = row
            row.frame = NSRect(x: 0, y: CGFloat(i) * pitch + 3, width: width, height: pitch - 6)
            if existing == nil || force {
                row.configure(input.matches[i], in: input)
            }
        }
        for row in pool { row.recycle(); row.removeFromSuperview() }
        if motion != .init() { updateRowMotion() }
    }

    private func visibleSlots(in clip: NSRect) -> Range<Int> {
        let first = max(0, Int(floor(clip.minY / pitch)))
        return first..<max(first, Int(ceil(clip.maxY / pitch)))
    }

    // Animate only the visible slots. Reused rows must never inherit a
    // previous item's opacity, even if the user scrolls during the reveal.
    private func updateRowMotion() {
        let slots = visibleSlots(in: contentView.bounds)
        for (index, row) in rows {
            if slots.contains(index) {
                row.animateParts(motion, index: index - slots.lowerBound)
            } else if row.moving {
                row.animateParts(.init(), index: 0)
            }
        }
    }

    private func setHover(_ row: HistoryRow?) {
        guard hovered !== row else { return }
        hovered?.hovered = false
        hovered = row
        row?.hovered = true
    }

    private func track(_ location: NSPoint) {
        guard hoverTimer == nil else { return }
        let point = document.convert(location, from: nil)
        let row = rows[Int(floor(point.y / pitch))]
        setHover(listBounds.contains(point) && row?.frame.contains(point) == true ? row : nil)
    }

    override func mouseMoved(with event: NSEvent) { track(event.locationInWindow) }
    override func mouseEntered(with event: NSEvent) { track(event.locationInWindow) }
    override func mouseExited(with event: NSEvent) { setHover(nil) }
}

private final class HistoryRow: NSView {
    private var motion = ClipboardMotion.Offsets()
    private var slot = 0
    var moving: Bool { motion != .init() }

    func animateParts(_ offsets: ClipboardMotion.Offsets, index: Int) {
        guard moving || offsets != .init() else { return }
        motion = offsets
        slot = index
        // The card gates all its children. Keep the clock for hover and
        // reversal, but leave their layers alone until the card is visible.
        var card = ClipboardPart.card(index).sample(offsets)
        card.y += offsets.rows
        card.opacity *= offsets.rowsOpacity
        applyFlatSample(card, glass: true)
        guard card.opacity > 0 else { return }
        thumbnail.applyFlatSample(ClipboardPart.thumbnail(index).sample(offsets))
        if !pin.isHidden { pin.applyFlatSample(ClipboardPart.pin(index).sample(offsets)) }
        title.applyFlatSample(ClipboardPart.title(index).sample(offsets))
        if !source.isHidden { source.applyFlatSample(ClipboardPart.source(index).sample(offsets)) }
        timestamp.applyFlatSample(ClipboardPart.time(index).sample(offsets))
        for (column, button) in buttons.enumerated() where !button.isHidden {
            button.applyFlatSample(ClipboardPart.action(index, column).sample(offsets))
        }
    }
    private enum Command: Int { case paste, path, pinImage, collect, pin, delete }
    private struct Action {
        let command: Command
        let title: String
        let symbol: String
    }

    private weak var manager: ClipboardManager?
    private weak var state: ClipboardPopupState?
    private let title = NSTextField(labelWithString: "")
    private let source = NSTextField(labelWithString: "")
    private let timestamp = NSTextField(labelWithString: "")
    private static let metadataFont = NSFont.systemFont(ofSize: 11.5)
    private var sourceAdvance: CGFloat = 0
    private var timeWidth: CGFloat = 0
    private let thumbnail = NSImageView()
    private let marker = NSView()
    private let pin = NSImageView()
    private var task: Task<Void, Never>?
    private var actions: [Action] = []
    private var buttons: [CircularCloseButton] = []
    private static let placeholders = ["photo", "doc", "doc.text"].reduce(into: [String: NSImage]()) {
        $0[$1] = NSImage(systemSymbolName: $1, accessibilityDescription: nil)
    }
    private var hasPath = false
    private(set) var id: UUID?
    var overGlass = false {
        didSet { if overGlass != oldValue { updateSurface() } }
    }
    var selected = false { didSet { if oldValue != selected { style() } } }
    var hovered = false { didSet { if oldValue != hovered { style() } } }
    override var isFlipped: Bool { true }
    override func makeBackingLayer() -> CALayer {
        let surface = CAGradientLayer()
        surface.startPoint = CGPoint(x: 0.5, y: 0)
        surface.endPoint = CGPoint(x: 0.5, y: 1)
        return surface
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        let tap = ShelfTap(target: self, action: #selector(tapRow))
        tap.onContact = { [weak self] in self?.touchedID = self?.id }
        ShelfTouch.install(tap, on: self)
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.cornerCurve = .continuous
        thumbnail.wantsLayer = true
        thumbnail.layer?.masksToBounds = true
        thumbnail.layer?.cornerRadius = 8
        thumbnail.layer?.backgroundColor = NSColor(white: 0.24, alpha: 1).cgColor
        thumbnail.contentTintColor = .white
        addSubview(thumbnail)
        title.font = .systemFont(ofSize: 13.5, weight: .medium)
        title.textColor = .white
        for label in [source, timestamp] {
            label.font = Self.metadataFont
            label.textColor = NSColor(white: 0.84, alpha: 1)
        }
        for label in [title, source, timestamp] {
            label.wantsLayer = true
            label.lineBreakMode = .byTruncatingTail
            label.maximumNumberOfLines = 1
            addSubview(label)
        }
        marker.wantsLayer = true
        marker.layer?.backgroundColor = NSColor.white.cgColor
        marker.layer?.cornerRadius = 1
        addSubview(marker)
        pin.image = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: "已置顶")?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
        pin.contentTintColor = .systemOrange
        pin.wantsLayer = true
        addSubview(pin)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }
    required init?(coder: NSCoder) { nil }

    func recycle() {
        task?.cancel()
        task = nil
        id = nil
        thumbnail.image = nil
        title.stringValue = ""
        source.stringValue = ""
        timestamp.stringValue = ""
    }

    func configure(_ item: ClipboardItem, in input: FlatClipboardList) {
        let reload = id != item.id
        if reload {
            task?.cancel()
            task = nil
        }
        manager = input.manager
        state = input.state
        overGlass = input.overGlass
        id = item.id
        hasPath = item.kind != .text
        let name = item.primaryTitle
        if !item.isPinned && !pin.isHidden && moving { pin.applyFlatSample(.init()) }
        pin.isHidden = !item.isPinned
        title.stringValue = name
        // Measure only when the row changes. Reserve space for the time even
        // when a long application name needs truncating.
        let appName = item.sourceAppName ?? ""
        let time = (appName.isEmpty ? "" : " · ") + item.relativeTime
        if source.stringValue != appName || timestamp.stringValue != time {
            source.stringValue = appName
            source.isHidden = appName.isEmpty
            timestamp.stringValue = time
            sourceAdvance = ceil((appName as NSString).size(withAttributes: [.font: Self.metadataFont]).width)
            timeWidth = ceil(timestamp.intrinsicContentSize.width)
        }
        setAccessibilityLabel("粘贴，" + name)
        if reload, let image = input.manager.cachedPreview(for: item.id) {
            showPreview(image)
        } else if reload {
            let symbol = item.kind == .image ? "photo" : (item.kind == .file ? "doc" : "doc.text")
            thumbnail.imageScaling = .scaleProportionallyDown
            thumbnail.image = Self.placeholders[symbol]
            if item.kind != .text {
                task = Task { [weak self, weak manager = input.manager] in
                    guard let image = await manager?.preview(for: item), !Task.isCancelled,
                          let self, self.id == item.id else { return }
                    self.showPreview(image)
                }
            }
        }
        actions.removeAll(keepingCapacity: true)
        if input.state.screenPinEnabled && item.kind == .image {
            let pin = FileProcessAction.pinImage
            actions.append(Action(command: .pinImage, title: pin.title, symbol: pin.symbol))
        }
        if input.state.shelfEnabled {
            let collect = FileProcessAction.collectPins
            actions.append(Action(command: .collect, title: collect.title, symbol: collect.symbol))
        }
        actions.append(Action(command: .pin, title: item.isPinned ? "取消置顶" : "置顶", symbol: item.isPinned ? "pin.slash" : "pin"))
        actions.append(Action(command: .delete, title: "删除记录", symbol: "trash"))
        let active = item.id == input.selection
        if selected != active { selected = active } else { style() }
    }

    private func showPreview(_ image: CGImage) {
        thumbnail.imageScaling = .scaleProportionallyUpOrDown
        thumbnail.image = NSImage(cgImage: image, size: .zero)
    }

    // Reuse the backing layer and a bounded palette. Scrolling only changes
    // the two stops on visible cards, never the labels or thumbnail views.
    private static let steps = 256
    private static func palette(hovering: Bool, bottom: Bool) -> [CGColor] {
        (0...steps).map { index in
            let shade = ClipboardRowShade(at: CGFloat(index) / CGFloat(steps), hovering: hovering, bottom: bottom)
            return CGColor(srgbRed: shade.white, green: shade.white, blue: shade.white, alpha: shade.opacity)
        }
    }
    private static let idleColors = (palette(hovering: false, bottom: false), palette(hovering: false, bottom: true))
    private static let hoverColors = (palette(hovering: true, bottom: false), palette(hovering: true, bottom: true))
    private var topStop = 0
    private var bottomStop = 0

    func shade(in clip: NSRect) {
        func stop(_ y: CGFloat) -> Int {
            Int((min(1, max(0, (y - clip.minY) / clip.height)) * CGFloat(Self.steps)).rounded())
        }
        let top = stop(frame.minY), bottom = stop(frame.maxY)
        guard top != topStop || bottom != bottomStop else { return }
        topStop = top
        bottomStop = bottom
        updateSurface()
    }

    private func updateSurface() {
        guard let surface = layer as? CAGradientLayer else { return }
        if overGlass {
            let palette = hovered ? Self.hoverColors : Self.idleColors
            if surface.backgroundColor != nil { surface.backgroundColor = nil }
            surface.colors = [palette.0[topStop], palette.1[bottomStop]]
        } else {
            surface.colors = nil
            surface.backgroundColor = NSColor(white: hovered ? 0.22 : 0.15, alpha: 1).cgColor
        }
    }

    func refreshButtons() {
        for button in buttons { button.updateAppearance() }
    }

    private func style() {
        updateSurface()
        marker.isHidden = !selected
        setAccessibilitySelected(selected)
        let count = selected || hovered ? actions.count : 0
        while buttons.count < count {
            let button = CircularCloseButton(tooltipAbove: true, idleAlpha: 1, size: .clipboard)
            addSubview(button)
            buttons.append(button)
        }
        for (i, button) in buttons.enumerated() {
            // A reused button can disappear and reappear between display
            // ticks. Clear it on hide and join the current pose on reveal.
            if moving {
                if i < count {
                    button.applyFlatSample(ClipboardPart.action(slot, i).sample(motion))
                } else if !button.isHidden {
                    button.applyFlatSample(.init())
                }
            }
            button.isHidden = i >= count
            guard i < count else { continue }
            let action = actions[i], targetID = id
            button.hint = action.title
            button.setSymbol(action.symbol, destructive: action.command == .delete)
            button.actionHandler = { [weak self] in self?.perform(action.command, id: targetID) }
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        marker.frame = NSRect(x: 0, y: 17, width: 2, height: 18)
        thumbnail.frame = NSRect(x: 11, y: 8, width: 36, height: 36)
        var edge = bounds.width - 11
        for button in buttons.reversed() where !button.isHidden {
            edge -= button.frame.width
            button.setFrameOrigin(NSPoint(x: edge, y: (bounds.height - button.frame.height) / 2))
            edge -= ClipboardActionLayout.gap
        }
        let w = max(0, edge - 59)
        pin.frame = NSRect(x: 59, y: 9, width: 12, height: 14)
        let inset: CGFloat = pin.isHidden ? 0 : 16
        title.frame = NSRect(x: 59 + inset, y: 7, width: max(0, w - inset), height: 19)
        let advance = min(sourceAdvance, max(0, w - timeWidth))
        source.frame = NSRect(x: 59, y: 29, width: min(w, advance + 4), height: 16)
        timestamp.frame = NSRect(x: 59 + advance, y: 29, width: w - advance, height: 16)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let view = super.hitTest(point) else { return nil }
        return buttons.first { !$0.isHidden && (view === $0 || view.isDescendant(of: $0)) } ?? self
    }
    private var touchedID: UUID?
    @objc private func tapRow() {
        defer { touchedID = nil }
        if let touchedID, touchedID == id { perform(.paste, id: touchedID) }
    }
    private var pressedID: UUID?
    override func mouseDown(with event: NSEvent) { pressedID = id }
    override func mouseUp(with event: NSEvent) {
        defer { pressedID = nil }
        if pressedID == id && bounds.contains(convert(event.locationInWindow, from: nil)) {
            perform(.paste, id: pressedID)
        }
    }

    override func accessibilityPerformPress() -> Bool { perform(.paste, id: id); return true }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        func add(_ title: String, _ command: Command) {
            let entry = menu.addItem(withTitle: title, action: #selector(choose(_:)), keyEquivalent: "")
            entry.tag = command.rawValue
            entry.representedObject = id
            entry.target = self
        }
        add("粘贴", .paste)
        if hasPath { add("粘贴路径", .path) }
        menu.addItem(.separator())
        for action in actions {
            if action.command == .pin, actions.count > 2 { menu.addItem(.separator()) }
            add(action.command == .delete ? "删除" : action.title, action.command)
        }
        return menu
    }

    @objc private func choose(_ entry: NSMenuItem) {
        if let command = Command(rawValue: entry.tag) { perform(command, id: entry.representedObject as? UUID) }
    }

    private func perform(_ command: Command, id target: UUID?) {
        guard let target, let manager, let item = manager.items.first(where: { $0.id == target }) else { return }
        switch command {
        case .paste, .path:
            state?.selectedID = item.id
            manager.pasteItem(item, plainTextOnly: command == .path)
        case .pinImage: manager.pinClipboardImage(item)
        case .collect: manager.collectClipboardItem(item)
        case .pin: manager.togglePin(item.id)
        case .delete: manager.deleteItem(item.id)
        }
    }
}
