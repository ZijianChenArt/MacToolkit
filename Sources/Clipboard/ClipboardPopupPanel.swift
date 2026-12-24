import AppKit
import SwiftUI

@MainActor
final class ClipboardPopupPanel: NSPanel {
    private let manager: ClipboardManager
    private let state = ClipboardPopupState()
    private var clickOutsideMonitor: Any?
    private var localClickMonitor: Any?
    private var keyMonitor: Any?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(manager: ClipboardManager) {
        self.manager = manager
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 470),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = false

        let root = ClipboardPopupView(manager: manager, state: state, onDismiss: { [weak self] in
            self?.dismiss()
        })
        let host = NSHostingController(rootView: root)
        contentViewController = host
    }

    func present(position: ClipboardPopupPosition) {
        state.query = ""
        state.filter = .all
        state.selectedIndex = 0
        state.focusTrigger &+= 1

        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let size = frame.size
        if let vis = screen?.visibleFrame {
            let origin: NSPoint
            switch position {
            case .nearCursor:
                let mouse = NSEvent.mouseLocation
                let x = min(max(vis.minX + 12, mouse.x - size.width / 2), vis.maxX - size.width - 12)
                let y = min(max(vis.minY + 12, mouse.y - size.height + 24), vis.maxY - size.height - 12)
                origin = NSPoint(x: x.rounded(), y: y.rounded())
            case .screenCenter:
                origin = NSPoint(
                    x: (vis.midX - size.width / 2).rounded(),
                    y: (vis.midY - size.height / 2).rounded()
                )
            }
            setFrameOrigin(origin)
        }

        orderFrontRegardless()
        makeKey()
        installMonitors()
    }

    func dismiss() {
        removeMonitors()
        orderOut(nil)
    }

    override func cancelOperation(_ sender: Any?) {
        dismiss()
    }

    private func installMonitors() {
        removeMonitors()
        clickOutsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, self.isVisible else { return }
            if !self.frame.contains(NSEvent.mouseLocation) {
                self.dismiss()
            }
        }
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, self.isVisible else { return event }
            if event.window !== self && event.window?.level != .popUpMenu {
                self.dismiss()
            }
            return event
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isVisible, self.isKeyWindow else { return event }
            switch event.keyCode {
            case 53: // Esc
                self.dismiss()
                return nil
            case 125: // Down
                self.state.moveSelection(delta: 1, count: self.filteredCount())
                return nil
            case 126: // Up
                self.state.moveSelection(delta: -1, count: self.filteredCount())
                return nil
            case 36, 76: // Return / Enter
                let plain = event.modifierFlags.contains(.shift)
                self.pasteSelected(plainTextOnly: plain)
                return nil
            default:
                return event
            }
        }
    }

    private func removeMonitors() {
        if let clickOutsideMonitor { NSEvent.removeMonitor(clickOutsideMonitor) }
        if let localClickMonitor { NSEvent.removeMonitor(localClickMonitor) }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        clickOutsideMonitor = nil
        localClickMonitor = nil
        keyMonitor = nil
    }

    private func filteredItems() -> [ClipboardItem] {
        state.filtered(from: manager.items)
    }

    private func filteredCount() -> Int {
        filteredItems().count
    }

    private func pasteSelected(plainTextOnly: Bool) {
        let list = filteredItems()
        guard !list.isEmpty else { return }
        let idx = min(max(0, state.selectedIndex), list.count - 1)
        manager.pasteItem(list[idx], plainTextOnly: plainTextOnly)
    }
}

enum ClipboardFilterTab: String, CaseIterable, Identifiable {
    case all = "全部"
    case text = "文本"
    case image = "图片"
    case file = "文件"
    case pinned = "置顶"
    var id: String { rawValue }
}

@MainActor
final class ClipboardPopupState: ObservableObject {
    @Published var query = ""
    @Published var filter: ClipboardFilterTab = .all
    @Published var selectedIndex = 0
    @Published var focusTrigger = 0

    func filtered(from items: [ClipboardItem]) -> [ClipboardItem] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return items.filter { item in
            switch filter {
            case .all: break
            case .text: if item.kind != .text { return false }
            case .image: if item.kind != .image { return false }
            case .file: if item.kind != .file { return false }
            case .pinned: if !item.isPinned { return false }
            }
            if needle.isEmpty { return true }
            return item.searchableText.localizedCaseInsensitiveContains(needle)
        }
    }

    func moveSelection(delta: Int, count: Int) {
        guard count > 0 else { selectedIndex = 0; return }
        selectedIndex = (selectedIndex + delta + count) % count
    }
}

private struct ClipboardPopupView: View {
    @ObservedObject var manager: ClipboardManager
    @ObservedObject var state: ClipboardPopupState
    let onDismiss: () -> Void
    @FocusState private var searchFocused: Bool

    private var filtered: [ClipboardItem] {
        state.filtered(from: manager.items)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.detailLabel)
                TextField("搜索剪贴板历史…", text: $state.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .focused($searchFocused)
                if !state.query.isEmpty {
                    Button {
                        state.query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(Color.detailLabel)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            HStack(spacing: 6) {
                ForEach(ClipboardFilterTab.allCases) { tab in
                    Button {
                        state.filter = tab
                        state.selectedIndex = 0
                    } label: {
                        Text(tab.rawValue)
                            .font(.system(size: 11, weight: state.filter == tab ? .semibold : .regular))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(
                                state.filter == tab
                                    ? Color.accentColor.opacity(0.22)
                                    : Color.primary.opacity(0.06),
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                Text("\(filtered.count) 条")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.detailLabel)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)

            Divider()

            if filtered.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "doc.on.clipboard")
                        .font(.system(size: 24))
                        .foregroundStyle(Color.detailLabel)
                    Text(manager.items.isEmpty ? "暂无剪贴板记录" : "没有匹配项")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.detailLabel)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(Array(filtered.enumerated()), id: \.element.id) { idx, item in
                                ClipboardRowView(
                                    item: item,
                                    store: manager.store,
                                    selected: idx == state.selectedIndex,
                                    onPaste: { plain in manager.pasteItem(item, plainTextOnly: plain) },
                                    onTogglePin: { manager.togglePin(item.id) },
                                    onPinImage: { manager.pinClipboardImage(item) },
                                    onSendToShelf: { manager.sendClipboardItemToShelf(item) },
                                    onDelete: { manager.deleteItem(item.id) }
                                )
                                .id(item.id)
                                .onTapGesture {
                                    state.selectedIndex = idx
                                    manager.pasteItem(item, plainTextOnly: false)
                                }
                            }
                        }
                        .padding(8)
                    }
                    .onChange(of: state.selectedIndex) { _, newVal in
                        if newVal >= 0, newVal < filtered.count {
                            withAnimation(.easeOut(duration: 0.12)) {
                                proxy.scrollTo(filtered[newVal].id, anchor: .center)
                            }
                        }
                    }
                }
            }

            Divider()
            HStack {
                Text("↩ 粘贴  ·  ⇧↩ 纯文本粘贴  ·  Esc 关闭")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.detailLabel)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
        }
        .frame(width: 440, height: 470)
        .toolkitGlass(radius: 16, fillOpacity: 0.86)
        .onAppear {
            DispatchQueue.main.async { searchFocused = true }
        }
        .onChange(of: state.focusTrigger) { _, _ in
            DispatchQueue.main.async { searchFocused = true }
        }
        .onChange(of: state.query) { _, _ in
            state.selectedIndex = 0
        }
    }
}

struct NotchClipboardView: View {
    @ObservedObject var manager: ClipboardManager
    @ObservedObject var state: ClipboardPopupState
    let onDismiss: () -> Void
    @FocusState private var searchFocused: Bool
    @State private var clearHovering = false
    @Namespace private var filterNS

    private var filtered: [ClipboardItem] {
        state.filtered(from: manager.items)
    }

    var body: some View {
        VStack(spacing: 10) {
            // Search capsule and filter pills use native macOS 26 Liquid Glass.
            HStack(alignment: .center, spacing: 10) {
                HStack(alignment: .center, spacing: 7) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.78))
                    TextField("搜索剪贴板…", text: $state.query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                        .foregroundStyle(.white)
                        .focused($searchFocused)
                    if !state.query.isEmpty {
                        Button {
                            state.query = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12.5))
                                .foregroundStyle(Color.white.opacity(clearHovering ? 0.96 : 0.70))
                                .animation(.easeOut(duration: 0.12), value: clearHovering)
                        }
                        .buttonStyle(.plain)
                        .onHover { clearHovering = $0 }
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 30)
                .glassEffect(.regular.interactive(), in: Capsule())

                GlassEffectContainer(spacing: 0) {
                    HStack(alignment: .center, spacing: 6) {
                        ForEach(ClipboardFilterTab.allCases) { tab in
                            NotchFilterPill(
                                title: tab.rawValue,
                                selected: state.filter == tab
                            ) {
                                withAnimation(.spring(duration: 0.34, bounce: 0.18)) {
                                    state.filter = tab
                                    state.selectedIndex = 0
                                }
                            }
                            .glassEffectID(tab.rawValue, in: filterNS)
                        }
                    }
                }
                .fixedSize()
            }

            // Open crystal list without horizontal divider rules; vertical spacing sets rhythm.
            if filtered.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "doc.on.clipboard")
                        .font(.system(size: 24))
                        .foregroundStyle(Color.white.opacity(0.65))
                    Text(manager.items.isEmpty ? "暂无剪贴板记录" : "没有匹配项")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.82))
                        .shadow(color: .black.opacity(0.42), radius: 1.5, y: 0.5)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 5) {
                            ForEach(Array(filtered.enumerated()), id: \.element.id) { idx, item in
                                ClipboardRowView(
                                    item: item,
                                    store: manager.store,
                                    selected: idx == state.selectedIndex,
                                    compactDark: true,
                                    onPaste: { plain in manager.pasteItem(item, plainTextOnly: plain) },
                                    onTogglePin: { manager.togglePin(item.id) },
                                    onPinImage: { manager.pinClipboardImage(item) },
                                    onSendToShelf: { manager.sendClipboardItemToShelf(item) },
                                    onDelete: { manager.deleteItem(item.id) }
                                )
                                .id(item.id)
                                .onTapGesture {
                                    state.selectedIndex = idx
                                    manager.pasteItem(item, plainTextOnly: false)
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .onChange(of: state.selectedIndex) { _, newVal in
                        if newVal >= 0, newVal < filtered.count {
                            withAnimation(.easeOut(duration: 0.12)) {
                                proxy.scrollTo(filtered[newVal].id, anchor: .center)
                            }
                        }
                    }
                }
            }

            HStack(alignment: .center) {
                Text("↩ 粘贴  ·  ⇧↩ 纯文本  ·  Esc 收起")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.84))
                    .shadow(color: .black.opacity(0.45), radius: 1.5, y: 0.5)
                Spacer()
                Text("\(filtered.count) 条")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.78))
                    .shadow(color: .black.opacity(0.45), radius: 1.5, y: 0.5)
            }
        }
        .environment(\.colorScheme, .dark)
        .onAppear {
            DispatchQueue.main.async { searchFocused = true }
        }
        .onChange(of: state.focusTrigger) { _, _ in
            DispatchQueue.main.async { searchFocused = true }
        }
        .onChange(of: state.query) { _, _ in
            state.selectedIndex = 0
        }
    }
}

private struct NotchFilterPill: View {
    let title: String
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: selected ? .semibold : .medium))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle((selected || hovering) ? .white : Color.white.opacity(0.88))
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(Color.white.opacity(hovering ? (selected ? 0.14 : 0.22) : 0), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(hovering ? (selected ? 0.34 : 0.36) : 0), lineWidth: 0.75))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glassEffect(
            selected ? .regular.tint(.white.opacity(0.22)).interactive() : .regular.interactive(),
            in: Capsule()
        )
        .alwaysHover { hovering = $0 }
        .animation(.easeOut(duration: hovering ? 0.04 : 0.08), value: hovering)
    }
}

private struct NotchRowIconButton: View {
    let symbol: String
    let help: String
    var destructive: Bool = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Color.white.opacity(hovering ? 1.0 : 0.92))
                .frame(width: 26, height: 26)
                .background((destructive ? Color.red : Color.white).opacity(hovering ? (destructive ? 0.40 : 0.22) : 0), in: Circle())
                .overlay(Circle().strokeBorder((destructive ? Color.red : Color.white).opacity(hovering ? (destructive ? 0.52 : 0.36) : 0), lineWidth: 0.75))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: Circle())
        .notchTooltip(help, preferAbove: true)
        .alwaysHover { hovering = $0 }
        .animation(.easeOut(duration: hovering ? 0.04 : 0.08), value: hovering)
    }
}

private struct ClipboardRowView: View {
    let item: ClipboardItem
    let store: ClipboardStore
    let selected: Bool
    var compactDark: Bool = false
    let onPaste: (Bool) -> Void
    let onTogglePin: () -> Void
    let onPinImage: () -> Void
    let onSendToShelf: () -> Void
    let onDelete: () -> Void

    @State private var hovering = false

    var body: some View {
        HStack(alignment: .center, spacing: compactDark ? 12 : 10) {
            thumbnailView
                .frame(width: 36, height: 36)

            VStack(alignment: .leading, spacing: compactDark ? 4 : 3) {
                HStack(alignment: .center, spacing: 5) {
                    if item.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.orange)
                    }
                    Text(item.primaryTitle)
                        .font(.system(size: compactDark ? 13.5 : 12.5, weight: .medium))
                        .foregroundStyle(compactDark ? Color.white.opacity(0.98) : .primary)
                        .shadow(color: compactDark ? .black.opacity(0.48) : .clear, radius: 1.5, y: 0.5)
                        .lineLimit(compactDark ? 1 : 2)
                        .truncationMode(.tail)
                }
                Text([item.sourceAppName, Self.relativeTime(item.timestamp)].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: compactDark ? 11.5 : 10.5))
                    .foregroundStyle(compactDark ? Color.white.opacity(0.76) : Color.detailLabel)
                    .shadow(color: compactDark ? .black.opacity(0.38) : .clear, radius: 1.2, y: 0.5)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if hovering || selected {
                if compactDark {
                    GlassEffectContainer(spacing: 0) {
                        HStack(alignment: .center, spacing: 6) {
                            if item.kind == .image {
                                NotchRowIconButton(symbol: "pin", help: "悬浮贴图", action: onPinImage)
                            }
                            NotchRowIconButton(
                                symbol: item.isPinned ? "pin.slash" : "pin.circle",
                                help: item.isPinned ? "取消置顶" : "置顶",
                                action: onTogglePin
                            )
                            NotchRowIconButton(symbol: "trash", help: "删除记录", destructive: true, action: onDelete)
                        }
                    }
                } else {
                    HStack(alignment: .center, spacing: 4) {
                        if item.kind == .image {
                            rowIconButton("pin", help: "悬浮贴图", action: onPinImage)
                        }
                        if item.kind == .image || item.kind == .file {
                            rowIconButton("tray.and.arrow.down", help: "发送到暂存盘", action: onSendToShelf)
                        }
                        rowIconButton(item.isPinned ? "pin.slash" : "pin.circle", help: item.isPinned ? "取消置顶" : "置顶", action: onTogglePin)
                    }
                }
            }
        }
        .padding(.horizontal, compactDark ? 10 : 8)
        .padding(.vertical, compactDark ? 8 : 6)
        .background(
            selected
                ? (compactDark ? Color.white.opacity(0.20) : Color.accentColor.opacity(0.20))
                : (hovering ? (compactDark ? Color.white.opacity(0.14) : Color.primary.opacity(0.06)) : Color.clear),
            in: RoundedRectangle(cornerRadius: compactDark ? 10 : 8, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: compactDark ? 10 : 8, style: .continuous)
                .strokeBorder(
                    compactDark && selected
                        ? Color.white.opacity(0.40)
                        : (compactDark && hovering ? Color.white.opacity(0.22) : Color.clear),
                    lineWidth: 0.75
                )
        )
        .contentShape(Rectangle())
        .alwaysHover { isHovering in
            withAnimation(.easeOut(duration: isHovering ? 0.04 : 0.08)) {
                hovering = isHovering
            }
        }
        .contextMenu {
            Button("粘贴") { onPaste(false) }
            if item.kind == .text {
                Button("纯文本粘贴") { onPaste(true) }
            }
            Divider()
            if item.kind == .image {
                Button("悬浮贴图") { onPinImage() }
            }
            Button("发送到暂存盘") { onSendToShelf() }
            Divider()
            Button(item.isPinned ? "取消置顶" : "置顶") { onTogglePin() }
            Button("删除", role: .destructive) { onDelete() }
        }
    }

    @ViewBuilder
    private var thumbnailView: some View {
        let box: CGFloat = 36
        let corner: CGFloat = compactDark ? 8 : 6
        switch item.kind {
        case .image:
            if let nsImg = store.cachedThumbnail(for: item) {
                Image(nsImage: nsImg)
                    .resizable()
                    .scaledToFill()
                    .frame(width: box, height: box)
                    .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
            } else {
                iconBadge("photo", size: box, corner: corner)
            }
        case .file:
            if let first = item.fileURLs.first {
                Image(nsImage: store.cachedFileIcon(forPath: first.path))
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
            .font(.system(size: compactDark ? 15 : 16))
            .foregroundStyle(compactDark ? Color.white.opacity(0.84) : Color.detailLabel)
            .frame(width: size, height: size)
            .background(
                compactDark ? Color.white.opacity(0.11) : Color.primary.opacity(0.06),
                in: RoundedRectangle(cornerRadius: corner, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .strokeBorder(compactDark ? Color.white.opacity(0.16) : Color.clear, lineWidth: 0.75)
            )
    }

    private func rowIconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: compactDark ? 11.5 : 11, weight: .medium))
                .foregroundStyle(compactDark ? Color.white.opacity(0.95) : .primary)
                .frame(width: compactDark ? 26 : 22, height: compactDark ? 26 : 22)
                .background(
                    compactDark ? Color.white.opacity(0.16) : Color.primary.opacity(0.08),
                    in: Circle()
                )
                .overlay(
                    Circle().strokeBorder(compactDark ? Color.white.opacity(0.24) : Color.clear, lineWidth: 0.5)
                )
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private static func relativeTime(_ date: Date) -> String {
        let diff = Int(Date().timeIntervalSince(date))
        if diff < 60 { return "刚刚" }
        if diff < 3600 { return "\(diff / 60) 分钟前" }
        if diff < 86400 { return "\(diff / 3600) 小时前" }
        return "\(diff / 86400) 天前"
    }
}
