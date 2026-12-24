import AppKit
import SwiftUI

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
    @Published var shelfEnabled = true
    @Published var screenPinEnabled = true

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
            return item.matches(query: needle)
        }
    }

    func moveSelection(delta: Int, count: Int) {
        guard count > 0 else { selectedIndex = 0; return }
        selectedIndex = ((selectedIndex + delta) % count + count) % count
    }
}

struct NotchClipboardView: View {
    @ObservedObject var manager: ClipboardManager
    @ObservedObject var state: ClipboardPopupState
    @ObservedObject var chromeModel: NotchChromeModel
    let listHeight: CGFloat
    let onDismiss: () -> Void
    @FocusState private var searchFocused: Bool
    @State private var clearHovering = false
    @Namespace private var filterNS

    var body: some View {
        let filtered = state.filtered(from: manager.items)
        VStack(spacing: 10) {
            // Search capsule and filter pills use native macOS 26 Liquid Glass.
            HStack(alignment: .center, spacing: 10) {
                HStack(alignment: .center, spacing: 7) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.primary.opacity(0.78))
                    TextField("搜索剪贴板…", text: $state.query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                        .foregroundStyle(Color.primary)
                        .focused($searchFocused)
                    if !state.query.isEmpty {
                        Button {
                            state.query = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12.5))
                                .foregroundStyle(Color.primary.opacity(clearHovering ? 0.96 : 0.70))
                                .frame(width: 20, height: 20)
                                .contentShape(Circle())
                                .animation(.easeOut(duration: 0.12), value: clearHovering)
                        }
                        .buttonStyle(.plain)
                        .notchTooltip("清除搜索", preferAbove: true)
                        .accessibilityLabel("清除搜索")
                        .alwaysHover { clearHovering = $0 }
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 30)
                .frostedControlGlass(in: Capsule())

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
                        .font(.system(size: 22))
                        .foregroundStyle(Color.primary.opacity(0.88))
                    Text(manager.items.isEmpty ? "暂无剪贴板记录" : "没有匹配项")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.primary.opacity(0.95))
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 16)
                .frostedCardGlass(in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .frame(maxWidth: .infinity)
                .frame(height: listHeight)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 6) {
                            ForEach(Array(filtered.enumerated()), id: \.element.id) { idx, item in
                                ClipboardRowView(
                                    item: item,
                                    store: manager.store,
                                    selected: idx == state.selectedIndex,
                                    shelfEnabled: state.shelfEnabled,
                                    screenPinEnabled: state.screenPinEnabled,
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
                        .padding(.horizontal, 2)
                    }
                    .frame(height: listHeight)
                    .onChange(of: state.selectedIndex) { _, newVal in
                        if newVal >= 0, newVal < filtered.count {
                            withAnimation(.easeOut(duration: 0.12)) {
                                proxy.scrollTo(filtered[newVal].id, anchor: .center)
                            }
                        }
                    }
                }
            }

            VStack(spacing: 8) {
                HStack(alignment: .center) {
                    Text("↩ 粘贴  ·  ⇧↩ 纯文本  ·  Esc 收起")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.primary.opacity(0.92))
                        .padding(.horizontal, 10)
                        .frame(height: 24)
                        .frostedCardGlass(in: Capsule())
                    Spacer()
                    if chromeModel.aiQuotaEnabled && !chromeModel.aiQuotaSnapshots.isEmpty {
                        NotchInlineAIQuotaCapsule(
                            snapshots: chromeModel.aiQuotaSnapshots,
                            lowThreshold: chromeModel.aiQuotaLowThreshold,
                            isActive: chromeModel.activeDrawer == .aiQuota
                        ) {
                            chromeModel.onToggleAIQuotaDrawer?()
                        }
                    }
                }
                .frame(height: 30)

                if chromeModel.activeDrawer == .aiQuota && chromeModel.aiQuotaEnabled && !chromeModel.aiQuotaSnapshots.isEmpty {
                    VStack(spacing: 7) {
                        Rectangle()
                            .fill(Color.primary.opacity(0.11))
                            .frame(height: 0.5)
                            .padding(.horizontal, 6)

                        NotchAIQuotaDrawerView(model: chromeModel)
                    }
                    .transition(.opacity)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear {
            DispatchQueue.main.async { searchFocused = true }
        }
        .onChange(of: state.focusTrigger) { _, _ in
            DispatchQueue.main.async { searchFocused = true }
        }
        .onChange(of: state.query) { _, _ in
            state.selectedIndex = 0
        }
        .onChange(of: filtered.count) { _, newCount in
            if newCount == 0 {
                state.selectedIndex = 0
            } else if state.selectedIndex >= newCount {
                state.selectedIndex = newCount - 1
            }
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
                .foregroundStyle(selected ? Color.primary : (hovering ? Color.primary : Color.primary.opacity(0.76)))
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(Color.primary.opacity(selected ? (hovering ? 0.30 : 0.22) : (hovering ? 0.18 : 0)), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.primary.opacity(selected ? 0.45 : (hovering ? 0.32 : 0)), lineWidth: 0.75))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .frostedControlGlass(in: Capsule(), tint: selected ? .white.opacity(0.28) : nil)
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
                .foregroundStyle(Color.primary.opacity(hovering ? 1.0 : 0.92))
                .frame(width: 26, height: 26)
                .background(
                    (destructive ? (hovering ? Color.red.opacity(0.42) : Color.primary.opacity(0.12)) : Color.primary.opacity(hovering ? 0.24 : 0.12)),
                    in: Circle()
                )
                .overlay(
                    Circle().strokeBorder(
                        (destructive ? (hovering ? Color.red.opacity(0.58) : Color.primary.opacity(0.20)) : Color.primary.opacity(hovering ? 0.38 : 0.20)),
                        lineWidth: 0.75
                    )
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .notchTooltip(help, preferAbove: true)
        .alwaysHover { hovering = $0 }
        .animation(.easeOut(duration: hovering ? 0.04 : 0.08), value: hovering)
    }
}

private struct ClipboardRowView: View {
    let item: ClipboardItem
    let store: ClipboardStore
    let selected: Bool
    let shelfEnabled: Bool
    let screenPinEnabled: Bool
    let onPaste: (Bool) -> Void
    let onTogglePin: () -> Void
    let onPinImage: () -> Void
    let onSendToShelf: () -> Void
    let onDelete: () -> Void

    @State private var hovering = false

    var body: some View {
        let rowShape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return HStack(alignment: .center, spacing: 12) {
            thumbnailView
                .frame(width: 36, height: 36)

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .center, spacing: 5) {
                    if item.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.orange)
                    }
                    Text(item.primaryTitle)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(Color.primary.opacity(0.98))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Text([item.sourceAppName, Self.relativeTime(item.timestamp)].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.primary.opacity(0.80))
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if hovering || selected {
                GlassEffectContainer(spacing: 0) {
                    HStack(alignment: .center, spacing: 6) {
                        if screenPinEnabled && item.kind == .image {
                            NotchRowIconButton(symbol: "pip.enter", help: "悬浮贴图", action: onPinImage)
                        }
                        if shelfEnabled {
                            NotchRowIconButton(symbol: "tray.and.arrow.down", help: "发送到暂存盘", action: onSendToShelf)
                        }
                        NotchRowIconButton(
                            symbol: item.isPinned ? "pin.slash" : "pin",
                            help: item.isPinned ? "取消置顶" : "置顶",
                            action: onTogglePin
                        )
                        NotchRowIconButton(symbol: "trash", help: "删除记录", destructive: true, action: onDelete)
                    }
                }
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background(rowFillColor, in: rowShape)
        .frostedCardGlass(in: rowShape, selected: selected, hovering: hovering)
        .overlay(
            rowShape.strokeBorder(rowStrokeColor, lineWidth: selected ? 1.0 : 0.75)
        )
        .contentShape(rowShape)
        .alwaysHover { isHovering in
            withAnimation(.easeOut(duration: isHovering ? 0.04 : 0.08)) {
                hovering = isHovering
            }
        }
        .onDisappear { hovering = false }
        .contextMenu { rowContextMenu }
    }

    private var rowFillColor: Color {
        if selected { return Color.primary.opacity(0.10) }
        if hovering { return Color.primary.opacity(0.06) }
        return .clear
    }

    private var rowStrokeColor: Color {
        if selected { return Color.primary.opacity(0.48) }
        if hovering { return Color.primary.opacity(0.24) }
        return Color.primary.opacity(0.12)
    }

    @ViewBuilder
    private var rowContextMenu: some View {
        Button("粘贴") { onPaste(false) }
        if item.kind == .image || item.kind == .file {
            Button("粘贴路径") { onPaste(true) }
        }
        Divider()
        if screenPinEnabled && item.kind == .image {
            Button("悬浮贴图") { onPinImage() }
        }
        if shelfEnabled {
            Button("发送到暂存盘") { onSendToShelf() }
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
            .font(.system(size: 15))
            .foregroundStyle(Color.primary.opacity(0.84))
            .frame(width: size, height: size)
            .background(Color.primary.opacity(0.11), in: RoundedRectangle(cornerRadius: corner, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.16), lineWidth: 0.75)
            )
    }

    private static func relativeTime(_ date: Date) -> String {
        let diff = Int(Date().timeIntervalSince(date))
        if diff < 60 { return "刚刚" }
        if diff < 3600 { return "\(diff / 60) 分钟前" }
        if diff < 86400 { return "\(diff / 3600) 小时前" }
        return "\(diff / 86400) 天前"
    }
}
