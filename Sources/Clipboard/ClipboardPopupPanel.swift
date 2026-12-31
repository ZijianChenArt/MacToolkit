import AppKit
import Combine
import CoreImage.CIFilterBuiltins
import SwiftUI

enum ClipboardFilterTab: String, CaseIterable, Identifiable {
    case all = "全部"
    case text = "文本"
    case image = "图片"
    case file = "文件"
    case pinned = "置顶"
    var id: String { rawValue }
}

// Panel position supplies most of the ramp. Each card adds a small local
// change, so adjacent cards pick up almost where the preceding one ended.
struct ClipboardRowShade {
    let white: CGFloat
    let opacity: CGFloat

    init(at position: CGFloat, hovering: Bool, bottom: Bool = false) {
        let t = 0.93 * min(1, max(0, position)) + (bottom ? 0.07 : 0)
        opacity = 0.68 - 0.44 * t
        let contribution = 0.125 + 0.105 * t + (hovering ? 0.025 : 0)
        white = min(1, contribution / opacity)
    }

    var color: Color { Color(white: white).opacity(opacity) }
}

struct InformationCardFill: View {
    static let space = "clipboardInformationArea"
    static let listSpace = "clipboardListArea"
    var lastRow = false
    var hovering = false

    var body: some View {
        GeometryReader { area in
            // The scroll viewport and the fixed quota drawer belong to the
            // same coordinate space. A standalone drawer uses its own bounds.
            let panel = area.bounds(of: .named(Self.space)) ?? area.frame(in: .local)
            let height = max(1, panel.height)
            let top = -panel.minY / height
            let list = area.bounds(of: .named(Self.listSpace))
            let overlap = list.map { area.size.height - $0.maxY - ClipboardEdges.BottomFade.gap } ?? 0
            let bottom = (area.size.height - panel.minY) / height
            let last = ClipboardRowShade(at: bottom, hovering: hovering, bottom: true).color
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(LinearGradient(colors: [
                    ClipboardRowShade(at: top, hovering: hovering).color, last
                ], startPoint: .top, endPoint: .bottom))

            // Keep the whole gap at its normal size. Under the footer, blend it
            // into the card fill before the viewport applies its single fade.
            if list != nil, overlap > -ClipboardEdges.rowSpacing {
                let depth = lastRow ? max(0, ClipboardEdges.BottomFade.standard.height - overlap)
                                    : ClipboardEdges.rowSpacing
                let fill = last.opacity(ClipboardEdges.BottomFade.gapBlend(overlap: overlap))
                LinearGradient(stops: [
                    .init(color: .clear, location: 0), .init(color: fill, location: 0.06),
                    .init(color: fill, location: 0.94), .init(color: .clear, location: 1)
                ], startPoint: .leading, endPoint: .trailing)
                    .frame(height: depth)
                    .offset(y: area.size.height)
            }
        }
        .allowsHitTesting(false)
    }
}

// Keep lazy rows alive while they pass behind the fixed controls. The
// transition belongs to the scroll viewport, independent of row layout.
struct ClipboardEdges: Equatable {
    static let footer = ShelfLayout.clipboardGap + ShelfLayout.mainControl + ShelfLayout.verticalInset
    // See docs/clipboard-edges.md. Only the panel rims reach zero opacity.
    // Toolbar positions tune legibility but do not terminate the scroll mask.
    static let searchReach = ShelfLayout.mainControl + ShelfLayout.clipboardGap

    static func topInset(cameraHeight: CGFloat) -> CGFloat {
        ShelfLayout.headerHeight(cameraHeight: cameraHeight)
            + ShelfLayout.bodyTop(cameraHeight: cameraHeight) + searchReach
    }

    static let topStops: [(position: CGFloat, opacity: CGFloat)] = [
        (0, 0), (0.30, 0.025), (0.55, 0.055), (0.78, 0.14),
        (0.88, 0.32), (0.94, 0.72), (1, 1)
    ]

    struct BottomFade {
        // Measure from the top of the shortcuts / quota row, not the list inset.
        static let leadIn: CGFloat = 6
        static let gap = ShelfLayout.clipboardGap - leadIn
        static let standard = BottomFade(extra: 0)
        static let withQuota = BottomFade(extra: ShelfLayout.drawerExtra(.aiQuota))
        let inset: CGFloat
        let height: CGFloat
        let stops: [(y: CGFloat, opacity: CGFloat)]

        init(extra: CGFloat) {
            inset = footer + extra
            height = inset - Self.gap
            // Ease in gently, then taper through the controls. Only the last
            // stop reaches zero, even while the quota drawer is moving.
            stops = [(0, 1), (2, 0.994), (4, 0.976), (6, 0.943),
                     (10, 0.84), (14, 0.70), (18, 0.545), (22, 0.39),
                     (26, 0.245), (30, 0.13), (34, 0.06), (38, 0.028),
                     ((38 + height) / 2, 0.012), (height, 0)]
        }

        static func gapBlend(overlap: CGFloat) -> CGFloat {
            let t = min(1, max(0, (overlap + rowSpacing) / rowSpacing))
            return t * t * (3 - 2 * t)
        }

        static func visibleExtra(panelHeight: CGFloat, cameraHeight: CGFloat) -> CGFloat {
            let closedHeight = ShelfLayout.clipboardFooterY(cameraHeight: cameraHeight)
                + ShelfLayout.mainControl + ShelfLayout.verticalInset
            return min(ShelfLayout.drawerExtra(.aiQuota), max(0, panelHeight - closedHeight))
        }
    }
    static let upperTransition: CGFloat = 176
    static let lowerTransition: CGFloat = 156
    // Include the gap beside the cards in both the filter and its fade.
    static let scrollerWidth = ShelfLayout.clipboardScrollerGutter - 3

    static let rowSpacing: CGFloat = 6

    // Share this inset with the stack, so the first card starts exactly at zero blur.
    static let rowInset: CGFloat = 2
    static func firstRowTop(topInset: CGFloat) -> CGFloat {
        topInset + rowInset
    }

    let upper: CGRect
    let lower: CGRect

    init(viewport: CGSize, insets: NSEdgeInsets, above: CGFloat, below: CGFloat) {
        let available = max(0, viewport.height - insets.top - insets.bottom)
        let depth = min(42, available * 0.45)
        let width = max(0, viewport.width - Self.scrollerWidth)
        // Retract the effect beyond the first/last row at rest. Its inner
        // edge moves continuously until the list has travelled 23 points.
        func shift(_ distance: CGFloat) -> CGFloat {
            (depth + 4) * (1 - min(1, max(0, distance / 23)))
        }
        // Keep the top of the filter at the rim as content scrolls underneath.
        let overlap = min(depth, 18) * min(1, max(0, above / 23))
        upper = CGRect(x: 0, y: 0, width: width,
                       height: Self.firstRowTop(topInset: insets.top) + overlap)
        lower = CGRect(x: 0, y: viewport.height - insets.bottom - depth + shift(below),
                       width: width, height: insets.bottom + depth)
    }
}

private struct ClipboardScrollProbe: NSViewRepresentable {
    let blur: Bool
    let chromeModel: NotchChromeModel

    // AppKit samples the live content behind these views. Keep the center
    // and the native scroller out of the filters' rasterization bounds.
    final class Edge: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        // Keep the two steady drawer geometries plus the end-of-list states.
        // The cache contains only immutable filter inputs, never clipboard pixels.
        private struct Field {
            let viewport: CGRect
            let inner, span: CGFloat
            let filter: CIFilter
        }
        private var fields = [Field]()
        private let feather = CAGradientLayer()

        func place(_ rect: CGRect, atTop: Bool) {
            guard let superview else { return }
            isHidden = rect.isEmpty
            guard !rect.isEmpty else { return }
            frame = rect
            wantsLayer = true
            layer?.masksToBounds = true

            // A background filter takes its mask in the scroll view's
            // coordinate space. Core Image computes the per-pixel radius.
            let inner = atTop ? rect.maxY : rect.minY + 5
            let span = atTop ? -min(ClipboardEdges.upperTransition, rect.height * 1.45)
                             : max(ClipboardEdges.lowerTransition, rect.height - 5)
            let viewport = superview.bounds
            if let index = fields.firstIndex(where: {
                $0.viewport == viewport && $0.inner == inner && $0.span == span
            }) {
                if index != 0 {
                    let field = fields.remove(at: index)
                    fields.insert(field, at: 0)
                    backgroundFilters = [field.filter]
                }
            } else {
                let gradient = CIFilter.smoothLinearGradient()
                gradient.point0 = CGPoint(x: 0, y: inner)
                gradient.point1 = CGPoint(x: 0, y: inner + span)
                gradient.color0 = .black
                gradient.color1 = .white
                let blur = CIFilter.maskedVariableBlur()
                blur.mask = gradient.outputImage?.cropped(to: viewport)
                blur.radius = 11
                if fields.count == 4 { fields.removeLast() }
                fields.insert(Field(viewport: viewport, inner: inner, span: span, filter: blur), at: 0)
                backgroundFilters = [blur]
            }

            // Feather the zero-radius margin at the native pixel boundary.
            let margin = min(1, 16 / rect.height)
            if layer?.mask !== feather {
                feather.colors = [NSColor.white.cgColor, NSColor.white.withAlphaComponent(0).cgColor]
                layer?.mask = feather
            }
            feather.frame = bounds
            feather.startPoint = CGPoint(x: 0.5, y: atTop ? 1 - margin : margin)
            feather.endPoint = CGPoint(x: 0.5, y: atTop ? 1 : 0)
        }
    }

    final class Probe: NSView {
        var blur = false {
            didSet { if oldValue != blur { detach(); attach() } }
        }
        private var edges: (upper: Edge, lower: Edge)?
        private weak var scroll: NSScrollView?
        private var previousY: CGFloat?
        private var hoverTimer: Timer?
        private var lastEdges: ClipboardEdges?
        private var lastViewport = CGRect.null
        private var drawerObservation: AnyCancellable?
        private var beforeCollapse: CGRect?

        func observeDrawer(_ chrome: NotchChromeModel) {
            // SwiftUI removes the safe area before shrinking its scroll view.
            // Near the last row that intermediate geometry clamps the origin.
            drawerObservation = chrome.$activeDrawer.removeDuplicates().dropFirst().sink { [weak self] drawer in
                guard let self else { return }
                beforeCollapse = nil
                guard drawer != .aiQuota, let scroll, scroll.contentInsets.bottom > ClipboardEdges.footer else { return }
                beforeCollapse = scroll.contentView.bounds
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil {
                detach()
            } else {
                attach()
            }
        }

        func detach() {
            NotificationCenter.default.removeObserver(self)
            hoverTimer?.invalidate()
            hoverTimer = nil
            lastEdges = nil
            previousY = nil
            beforeCollapse = nil
            if let scroll { AlwaysHoverTracker.shared.setScrolling(false, in: scroll) }
            edges?.upper.removeFromSuperview()
            edges?.lower.removeFromSuperview()
            edges = nil
            scroll = nil
        }

        func attach() {
            guard let host = enclosingScrollView, window != nil else { return }
            if scroll !== host {
                detach()
                scroll = host
                let center = NotificationCenter.default
                center.addObserver(self, selector: #selector(update), name: NSView.boundsDidChangeNotification,
                                   object: host.contentView)
                guard blur else { update(); return }
                let upper = Edge(), lower = Edge()
                edges = (upper, lower)
                for edge in [upper, lower] {
                    host.addSubview(edge, positioned: .above, relativeTo: host.contentView)
                    edge.setAccessibilityElement(false)
                }
                center.addObserver(self, selector: #selector(update), name: NSView.frameDidChangeNotification,
                                   object: host.contentView)
                if let document = host.documentView {
                    center.addObserver(self, selector: #selector(update), name: NSView.frameDidChangeNotification,
                                       object: document)
                }
            }
            update()
        }

        // Suspend hit testing for row actions during momentum and keyboard
        // jumps. Hover settling must never gate the viewport's live filters.
        private func deferHover(in scroll: NSScrollView) {
            let delay = 0.085
            if let hoverTimer {
                hoverTimer.fireDate = Date(timeIntervalSinceNow: delay)
                return
            }
            AlwaysHoverTracker.shared.setScrolling(true, in: scroll)
            let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let scroll = self.scroll else { return }
                    self.hoverTimer = nil
                    AlwaysHoverTracker.shared.setScrolling(false, in: scroll)
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            hoverTimer = timer
        }

        @objc private func update() {
            guard let scroll else { return }
            let clip = scroll.contentView
            if let saved = beforeCollapse, clip.bounds.height < saved.height {
                beforeCollapse = nil
                let origin = clip.constrainBoundsRect(CGRect(origin: saved.origin, size: clip.bounds.size)).origin
                if origin != clip.bounds.origin { clip.scroll(to: origin) }
            }
            let y = clip.bounds.minY
            if let previousY, previousY != y { deferHover(in: scroll) }
            previousY = y
            guard let (upper, lower) = edges else { return }

            // Rows move behind stationary AppKit filters. Only a resize or
            // crossing an end of the list changes the blur field itself.
            let insets = scroll.contentInsets
            let viewport = scroll.bounds
            let edges = ClipboardEdges(viewport: viewport.size, insets: insets,
                                       above: y + insets.top,
                                       below: clip.documentRect.maxY - clip.bounds.maxY + insets.bottom)
            guard edges != lastEdges || viewport != lastViewport else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if edges.upper != lastEdges?.upper || viewport != lastViewport {
                upper.place(edges.upper, atTop: true)
            }
            if edges.lower != lastEdges?.lower || viewport != lastViewport {
                lower.place(edges.lower, atTop: false)
            }
            CATransaction.commit()
            lastEdges = edges
            lastViewport = viewport
        }
    }

    func makeNSView(context: Context) -> Probe {
        let view = Probe()
        view.observeDrawer(chromeModel)
        return view
    }
    func updateNSView(_ view: Probe, context: Context) { view.blur = blur; view.attach() }
    static func dismantleNSView(_ view: Probe, coordinator: ()) { view.detach() }
}

// Only this small opacity mask observes the drawer animation. The scroll
// viewport keeps its full reserved height until contraction finishes.
private struct ClipboardBottomMask: View {
    @Environment(\.trayMotion) private var motion
    let reserved: ClipboardEdges.BottomFade

    var body: some View {
        let extra = motion?.clipboardDrawerExtra ?? (reserved.inset - ClipboardEdges.footer)
        let fade = extra <= 0 ? ClipboardEdges.BottomFade.standard
            : extra >= reserved.inset - ClipboardEdges.footer ? reserved : .init(extra: extra)
        LinearGradient(stops: fade.stops.map {
            .init(color: .white.opacity($0.opacity), location: $0.y / fade.height)
        }, startPoint: .top, endPoint: .bottom)
        .frame(height: fade.height)
        .frame(height: reserved.height, alignment: .top)
        .transaction { $0.animation = nil }
    }
}

private struct ClipboardScrollEdges: ViewModifier {
    let top: CGFloat
    // Extend the viewport under the footer to the glass edge on both displays.
    // Matching the content inset keeps the last row above the controls.
    let bottom: ClipboardEdges.BottomFade

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .top, spacing: 0) {
                Color.clear.frame(height: top).allowsHitTesting(false)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Color.clear.frame(height: bottom.inset).allowsHitTesting(false)
            }
            .scrollEdgeEffectHidden(true, for: .vertical)
            .mask {
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        LinearGradient(stops: ClipboardEdges.topStops.map {
                            .init(color: .white.opacity($0.opacity), location: $0.position)
                        }, startPoint: .top, endPoint: .bottom)
                        .frame(height: ClipboardEdges.firstRowTop(topInset: top))
                        Color.white
                        ClipboardBottomMask(reserved: bottom)
                    }
                    Color.black.frame(width: ClipboardEdges.scrollerWidth)
                }
            }
            .padding(.top, -top)
            .padding(.bottom, -bottom.inset)
    }
}

@MainActor
final class ClipboardPopupState: ObservableObject {
    let motion = ClipboardMotion()
    @Published var query = "" {
        didSet { if oldValue != query { cachedManager = nil; selectedID = nil } }
    }
    @Published var filter: ClipboardFilterTab = .all {
        didSet { if oldValue != filter { selectedID = nil } }
    }
    @Published var selectedID: UUID?
    @Published var focusTrigger = 0
    var defersSearchFocus = false
    @Published var shelfEnabled = true
    @Published var screenPinEnabled = true

    // Store only indices. Removed text and images must not live on in a hidden panel.
    private weak var cachedManager: ClipboardManager?
    private var cachedRevision: UInt64 = 0
    private var cachedFilter: ClipboardFilterTab = .all
    private var matchingIndices: [Int] = []

    struct Matches: RandomAccessCollection {
        let items: [ClipboardItem]
        let offsets: [Int]?
        var startIndex: Int { 0 }
        var endIndex: Int { offsets?.count ?? items.count }
        subscript(index: Int) -> ClipboardItem { items[offsets?[index] ?? index] }
    }

    func filtered(from manager: ClipboardManager) -> Matches {
        let items = manager.items
        if query.isEmpty && filter == .all { return Matches(items: items, offsets: nil) }
        if cachedManager === manager, cachedRevision == manager.itemsRevision,
           cachedFilter == filter {
            return Matches(items: items, offsets: matchingIndices)
        }
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        cachedManager = manager
        cachedRevision = manager.itemsRevision
        cachedFilter = filter
        matchingIndices = items.indices.filter { index in
            let item = items[index]
            switch filter {
            case .all: break
            case .text: if item.kind != .text { return false }
            case .image: if item.kind != .image { return false }
            case .file: if item.kind != .file { return false }
            case .pinned: if !item.isPinned { return false }
            }
            if needle.isEmpty { return true }
            return item.matches(query: needle)
        }
        return Matches(items: items, offsets: matchingIndices)
    }

    func moveSelection(delta: Int, in list: Matches) {
        guard !list.isEmpty else { selectedID = nil; return }
        let index = selectedID.flatMap { id in list.firstIndex { $0.id == id } } ?? 0
        selectedID = list[(index + delta + list.count) % list.count].id
    }

    // Reordering, a late image capture or pinning must not redirect Return to
    // another record. A removed selection requires a fresh confirmation.
    func selectedItem(in list: Matches) -> ClipboardItem? {
        guard let id = selectedID else { return list.first }
        return list.first { $0.id == id }
    }

}

private struct IslandListEdge: ViewModifier {
    let enabled: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if enabled {
            // A native soft scroll edge can still paint a row beneath the shortcuts.
            content.mask {
                VStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: 10)
                }
            }
        } else {
            content
        }
    }
}

struct NotchClipboardView: View {
    @ObservedObject var manager: ClipboardManager
    @ObservedObject var state: ClipboardPopupState
    @ObservedObject var chromeModel: NotchChromeModel
    @Environment(\.trayMotion) private var materialMotion
    let listHeight: CGFloat
    let headerReach: CGFloat
    let onDismiss: () -> Void
    @FocusState private var searchFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var appearance = GlassAppearance.shared
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var clearHovering = false
    @Namespace private var filterNS

    private func shortcuts(includeEscape: Bool) -> some View {
        HStack(spacing: 0) {
            Text("↩ 粘贴").clipboardDetail(.shortcut(0))
            Text("  ·  ⇧↩ 纯文本").clipboardDetail(.shortcut(1))
            if includeEscape {
                Text("  ·  Esc 收起").clipboardDetail(.shortcut(2))
            }
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }

    var body: some View {
        let filtered = state.filtered(from: manager)
        let selection = state.selectedID ?? filtered.first?.id
        let showQuota = chromeModel.activeDrawer == .aiQuota && chromeModel.aiQuotaEnabled && !chromeModel.aiQuotaSnapshots.isEmpty
        let liveBlur = appearance.usesEdgeBlur && !reduceTransparency
        // Keep the viewport stable while the bottom mask follows the rim.
        let reserveDrawer = showQuota || materialMotion?.reserveClipboardDrawer == true
        let bottom: ClipboardEdges.BottomFade = reserveDrawer ? .withQuota : .standard
        VStack(spacing: ShelfLayout.clipboardGap) {
            // Search capsule and filter pills use native macOS 26 Liquid Glass.
            HStack(alignment: .center, spacing: 10) {
                HStack(alignment: .center, spacing: 7) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.primary.opacity(0.78))
                        .clipboardPart(.magnifier)
                    TextField("搜索剪贴板…", text: $state.query,
                              prompt: Text("搜索剪贴板…").foregroundColor(.primary.opacity(0.92)))
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                        .foregroundStyle(Color.primary)
                        .focused($searchFocused)
                        .clipboardPart(.query)
                    if !state.query.isEmpty {
                        Button {
                            state.query = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12.5))
                                .foregroundStyle(Color.primary.opacity(clearHovering ? 0.96 : 0.70))
                                .frame(width: 20, height: 20)
                                .contentShape(Circle())
                                .animation(GlassAppearance.shared.reduceMotion ? nil : .easeOut(duration: 0.12), value: clearHovering)
                        }
                        .buttonStyle(.plain)
                        .notchTooltip("清除搜索", preferAbove: true) { clearHovering = $0 }
                        .accessibilityLabel("清除搜索")
                        .clipboardPart(.clear)
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: ShelfLayout.mainControl)
                .frostedControlGlass(in: Capsule(), part: .search)
                .compositingGroup()
                .clipboardPart(.field)

                TrayGlassGroup(parts: TrayPart.filters) {
                    HStack(alignment: .center, spacing: 6) {
                        ForEach(ClipboardFilterTab.allCases.enumerated(), id: \.element.id) { column, tab in
                            NotchFilterPill(
                                column: column, tab: tab,
                                selected: state.filter == tab
                            ) {
                                guard state.filter != tab else { return }
                                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                                    state.filter = tab
                                }
                            }
                            .glassEffectID(tab.rawValue, in: filterNS)
                            .clipboardPart(.filter(column), sharedLabel: true)
                        }
                    }
                }
                .fixedSize()
            }
            .padding(.trailing, ShelfLayout.clipboardScrollerGutter)
            .environment(\.clipboardToolbar, true)
            .modifier(ClipboardEntrance(motion: state.motion, offset: \.search, opacity: \.searchOpacity))
            .zIndex(1)

            // Open crystal list without horizontal divider rules; vertical spacing sets rhythm.
            if filtered.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "doc.on.clipboard")
                        .font(.system(size: 22))
                        .foregroundStyle(Color.primary.opacity(0.88))
                        .clipboardPart(.thumbnail(0))
                    Text(manager.items.isEmpty ? "暂无剪贴板记录" : "没有匹配项")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.primary.opacity(0.95))
                        .clipboardPart(.title(0))
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 16)
                .frostedCardGlass(in: RoundedRectangle(cornerRadius: 16, style: .continuous), part: .empty)
                .clipboardPart(.card(0))
                .frame(maxWidth: .infinity)
                .frame(height: listHeight)
                .padding(.trailing, ShelfLayout.clipboardScrollerGutter)
                .modifier(ClipboardEntrance(motion: state.motion, offset: \.rows, opacity: \.rowsOpacity))
            } else {
                ScrollViewReader { proxy in
                    GeometryReader { area in
                        ScrollView {
                            LazyVStack(spacing: ClipboardEdges.rowSpacing) {
                                ForEach(filtered.enumerated(), id: \.element.id) { index, item in
                                    ClipboardRowView(
                                        index: index, item: item, lastRow: index == filtered.count - 1,
                                        manager: manager,
                                        selected: item.id == selection,
                                        shelfEnabled: state.shelfEnabled,
                                        screenPinEnabled: state.screenPinEnabled,
                                        onPaste: { plain in
                                            state.selectedID = item.id
                                            manager.pasteItem(item, plainTextOnly: plain)
                                        },
                                        onTogglePin: { manager.togglePin(item.id) },
                                        onPinImage: { manager.pinClipboardImage(item) },
                                        onCollectToShelf: { manager.collectClipboardItem(item) },
                                        onDelete: { manager.deleteItem(item.id) }
                                    )
                                    .clipboardPart(.card(index))
                                    .id(item.id)
                                }
                            }
                            .background {
                                ClipboardScrollProbe(blur: liveBlur, chromeModel: chromeModel)
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                            }
                            .padding(.vertical, ClipboardEdges.rowInset)
                            // Overlay scrollers use the glass margin. An always-visible
                            // scroller already narrows the viewport, so only reserve a gap.
                            .frame(maxWidth: max(0, area.size.width - ShelfLayout.clipboardScrollerGutter))
                            .padding(.trailing, 3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .modifier(ClipboardScrollEdges(top: headerReach, bottom: bottom))
                        .contentShape(.interaction, Rectangle())
                        .animation(nil, value: showQuota)
                        .onChange(of: selection) { _, newVal in
                            if let newVal {
                                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) {
                                    proxy.scrollTo(newVal, anchor: .center)
                                }
                            }
                        }
                    }
                    .frame(height: listHeight)
                }
                .coordinateSpace(name: InformationCardFill.listSpace)
                .modifier(ClipboardEntrance(motion: state.motion, offset: \.rows, opacity: \.rowsOpacity))
            }

            VStack(spacing: ShelfLayout.dividerGap) {
                HStack(alignment: .center) {
                    ViewThatFits(in: .horizontal) {
                        shortcuts(includeEscape: true)
                        shortcuts(includeEscape: false)
                    }
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.primary.opacity(0.92))
                        .padding(.horizontal, 10)
                        .frame(height: ShelfLayout.mainControl)
                        .modifier(NotchFooterGlass(part: .shortcuts))
                        .clipboardPart(.hint, sharedLabel: true)
                    Spacer()
                    if chromeModel.aiQuotaEnabled && !chromeModel.aiQuotaSnapshots.isEmpty {
                        NotchInlineAIQuotaCapsule(
                            snapshots: chromeModel.aiQuotaSnapshots,
                            lowThreshold: chromeModel.aiQuotaLowThreshold,
                            isActive: chromeModel.activeDrawer == .aiQuota
                        ) {
                            chromeModel.onToggleAIQuotaDrawer?()
                        }
                        .clipboardPart(.quota, sharedLabel: true)
                    }
                }
                .frame(height: ShelfLayout.mainControl)

                if showQuota {
                    NotchInlineDrawerContent(model: chromeModel, drawer: .aiQuota)
                }
            }
            .padding(.trailing, ShelfLayout.clipboardScrollerGutter)
            .modifier(ClipboardEntrance(motion: state.motion, offset: \.footer, opacity: \.footerOpacity))
        }
        .environment(\.colorScheme, .dark)
        .coordinateSpace(name: InformationCardFill.space)
        .environmentObject(state.motion)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear {
            searchFocused = false
        }
        .onChange(of: state.focusTrigger) { _, _ in
            searchFocused = false
        }
        .onChange(of: selection, initial: true) { _, current in
            if state.selectedID == nil, let current { state.selectedID = current }
        }
        .onChange(of: manager.itemsRevision, initial: true) { _, _ in
            if state.selectedID != nil && state.selectedItem(in: filtered) == nil {
                state.selectedID = filtered.first?.id
            }
        }
    }
}

private struct NotchFilterPill: View {
    let column: Int
    let tab: ClipboardFilterTab
    private var title: String { tab.rawValue }
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: selected ? .semibold : .medium))
                .clipboardDetail(.filterTitle(column))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 10)
                .frame(height: ShelfLayout.mainControl)
                .modifier(GlassChoiceLabel(
                    selected: selected, hovering: hovering,
                    labelColor: (selected || hovering) ? Color.primary : Color.primary.opacity(0.76),
                    fillOpacity: selected ? (hovering ? 0.30 : 0.22) : (hovering ? 0.18 : 0),
                    borderOpacity: selected ? 0.45 : (hovering ? 0.32 : 0)
                ))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .frostedControlGlass(in: Capsule(), part: .filter(tab), tint: selected ? .white.opacity(0.28) : nil)
        .alwaysHover { hovering = $0 }
        .animation(GlassAppearance.shared.reduceMotion ? nil : .easeOut(duration: hovering ? 0.04 : 0.08), value: hovering)
    }
}

enum ClipboardActionLayout {
    static let diameter = ShelfLayout.mainControl
    static let symbolSize: CGFloat = 14
    static let gap: CGFloat = 6
}

private struct NotchRowIconButton: View {
    let part: TrayPart
    let symbol: String
    let help: String
    var destructive: Bool = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(role: destructive ? .destructive : nil, action: action) {
            CircleButtonSymbol(name: symbol, diameter: ClipboardActionLayout.diameter, pointSize: ClipboardActionLayout.symbolSize)
                .foregroundStyle(hovering ? Color.white : Color.primary.opacity(0.94))
                .shadow(color: .black.opacity(0.38), radius: 0.75, y: 0.5)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .frostedControlGlass(in: Circle(), part: part, tint: hovering ? (destructive ? .red : .accentColor) : nil)
        .fixedSize()
        .accessibilityLabel(help)
        .notchTooltip(help, preferAbove: true) { hovering = $0 }
        .animation(GlassAppearance.shared.reduceMotion ? nil : .easeOut(duration: hovering ? 0.04 : 0.08), value: hovering)
    }
}

private struct ClipboardRowView: View {
    let index: Int
    let item: ClipboardItem
    let lastRow: Bool
    let manager: ClipboardManager
    let selected: Bool
    let shelfEnabled: Bool
    let screenPinEnabled: Bool
    let onPaste: (Bool) -> Void
    let onTogglePin: () -> Void
    let onPinImage: () -> Void
    let onCollectToShelf: () -> Void
    let onDelete: () -> Void

    @State private var hovering = false
    @State private var preview: CGImage?

    var body: some View {
        let rowShape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let title = item.primaryTitle
        return HStack(alignment: .center, spacing: 12) {
            Button { onPaste(false) } label: {
                HStack(alignment: .center, spacing: 12) {
                    thumbnailView
                        .frame(width: 36, height: 36)
                        .clipboardPart(.thumbnail(index))

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .center, spacing: 5) {
                            if item.isPinned {
                                Image(systemName: "pin.fill")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.orange)
                                    .clipboardPart(.pin(index))
                            }
                            Text(title)
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundStyle(Color.primary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .clipboardPart(.title(index))
                        }
                        HStack(spacing: 0) {
                            if let source = item.sourceAppName {
                                Text(source).clipboardPart(.source(index))
                            }
                            Text((item.sourceAppName == nil ? "" : " · ") + item.relativeTime)
                                .layoutPriority(1)
                                .clipboardPart(.time(index))
                        }
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.primary.opacity(0.90))
                        .lineLimit(1)
                    }

                    Spacer(minLength: 8)
                }
                // Keep the same group padding, but let the compositor reuse text
                // layers instead of redrawing a row-sized bitmap on every tick.
                .padding(.vertical, 18).padding(.horizontal, 8)
                .compositingGroup()
                .padding(.horizontal, -8).padding(.vertical, -18)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("粘贴，\(title)")
            .accessibilityAddTraits(selected ? .isSelected : [])

            if hovering || selected {
                HStack(alignment: .center, spacing: ClipboardActionLayout.gap) {
                    if screenPinEnabled && item.kind == .image {
                        NotchRowIconButton(part: .pinImage, symbol: FileProcessAction.pinImage.symbol, help: FileProcessAction.pinImage.title, action: onPinImage)
                            .clipboardPart(.action(index, 0))
                    }
                    if shelfEnabled {
                        NotchRowIconButton(part: .add, symbol: FileProcessAction.collectPins.symbol, help: FileProcessAction.collectPins.title, action: onCollectToShelf)
                            .clipboardPart(.action(index, 1))
                    }
                    NotchRowIconButton(
                        part: .pin, symbol: item.isPinned ? "pin.slash" : "pin",
                        help: item.isPinned ? "取消置顶" : "置顶",
                        action: onTogglePin
                    )
                    .clipboardPart(.action(index, 2))
                    NotchRowIconButton(part: .delete, symbol: "trash", help: "删除记录", destructive: true, action: onDelete)
                        .clipboardPart(.action(index, 3))
                }
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background {
            TraySurface(enabled: glass.enabled(.row) && !reduceTransparency) {
                if reduceTransparency {
                    rowShape.fill(Color(white: scheme == .light ? 0.95 : 0.25))
                } else {
                    InformationCardFill(lastRow: lastRow, hovering: hovering)
                }
            } optical: {
                Color.clear.glassEffect(glass.material, in: rowShape)
            }
            .modifier(ClipboardCardBacking(index: index))
        }
        .environment(\.isClearGlassPanel, glass.level == .clear)
        .overlay {
            if selected && !reduceTransparency {
                // Mark the keyboard target without framing the whole row.
                Capsule().fill(Color.primary.opacity(0.65))
                    .frame(width: 2, height: 18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .allowsHitTesting(false)
            } else if reduceTransparency && (selected || hovering) {
                rowShape.strokeBorder(Color.primary.opacity(selected ? 0.44 : 0.23), lineWidth: selected ? 1 : 0.75)
                    .modifier(ClipboardCardBacking(index: index))
                    .allowsHitTesting(false)
            }
        }
        .task(id: item.id) {
            guard item.kind != .text, preview == nil else { return }
            let image = await manager.preview(for: item)
            if !Task.isCancelled { preview = image }
        }
        .contentShape(rowShape)
        .alwaysHover { isHovering in
            withAnimation(.easeOut(duration: isHovering ? 0.04 : 0.08)) {
                hovering = isHovering
            }
        }
        .onDisappear {
            if hovering { hovering = false }
            if preview != nil { preview = nil }
        }
        .contextMenu { rowContextMenu }
    }

    @ObservedObject private var glass = GlassAppearance.shared
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder
    private var rowContextMenu: some View {
        Button("粘贴") { onPaste(false) }
        if item.kind == .image || item.kind == .file {
            Button("粘贴路径") { onPaste(true) }
        }
        Divider()
        if screenPinEnabled && item.kind == .image {
            Button(FileProcessAction.pinImage.title) { onPinImage() }
        }
        if shelfEnabled {
            Button(FileProcessAction.collectPins.title) { onCollectToShelf() }
        }
        Divider()
        Button(item.isPinned ? "取消置顶" : "置顶") { onTogglePin() }
        Button("删除", role: .destructive) { onDelete() }
    }

    @ViewBuilder
    private var thumbnailView: some View {
        let box: CGFloat = 36
        let corner: CGFloat = 8
        switch item.kind {
        case .image:
            if let preview {
                Image(decorative: preview, scale: 1)
                    .resizable()
                    .scaledToFill()
                    .frame(width: box, height: box)
                    .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
            } else {
                iconBadge("photo", size: box, corner: corner)
            }
        case .file:
            if let preview {
                Image(decorative: preview, scale: 1)
                    .resizable()
                    .scaledToFit()
                    .frame(width: box - 2, height: box - 2)
            } else {
                iconBadge("doc", size: box, corner: corner)
            }
        case .text:
            iconBadge("doc.text", size: box, corner: corner)
        }
    }

    private func iconBadge(_ symbol: String, size: CGFloat = 36, corner: CGFloat = 8) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 15))
            .foregroundStyle(Color.primary.opacity(0.84))
            .frame(width: size, height: size)
            .background(Color.primary.opacity(0.11), in: RoundedRectangle(cornerRadius: corner, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.16), lineWidth: 0.75)
            )
    }
}

extension ClipboardItem {
    var relativeTime: String {
        let diff = Int(Date().timeIntervalSince(timestamp))
        if diff < 60 { return "刚刚" }
        if diff < 3600 { return "\(diff / 60) 分钟前" }
        if diff < 86400 { return "\(diff / 3600) 小时前" }
        return "\(diff / 86400) 天前"
    }
}
