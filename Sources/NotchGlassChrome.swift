import AppKit
import SwiftUI

@MainActor
final class NotchChromeModel: ObservableObject {
    @Published var activeTab: ShelfTab = .files
    @Published var fileCount: Int = 0
    @Published var selectedCount: Int = 0
    @Published var clipboardEnabled: Bool = true
    @Published var screenPinEnabled: Bool = true
    @Published var showClear: Bool = false
    @Published var clearHint: String = ""
    @Published var screenPinHotkey: String = "⇧ ⌘ 2"
    @Published var clipboardHotkey: String = "⇧ ⌘ V"
    @Published var primaryActions: [FileProcessAction] = []
    @Published var overflowActions: [FileProcessAction] = []
    @Published var statusMessage: String? = nil
    @Published var statusProgress: Double? = nil
    @Published var statusIsError: Bool = false
    @Published var canCopyResult: Bool = false

    var onSelectTab: ((ShelfTab) -> Void)?
    var onClear: (() -> Void)?
    var onClose: (() -> Void)?
    var onScreenshot: (() -> Void)?
    var onPerformAction: ((FileProcessAction) -> Void)?
    var onCopyResult: (() -> Void)?

    var filesTabTitle: String {
        if fileCount == 0 { return "暂存盘" }
        if selectedCount > 1 { return "已选 \(selectedCount)" }
        return "暂存盘 \(fileCount)"
    }

    var compactCountText: String {
        selectedCount > 1 ? "已选 \(selectedCount) 项" : "\(fileCount) 项"
    }
}

struct NotchHeaderGlassView: View {
    @ObservedObject var model: NotchChromeModel
    let cameraHeight: CGFloat
    let compact: Bool
    var horizontalPadding: CGFloat = 24

    @Namespace private var leftNS
    @Namespace private var rightNS

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            if model.clipboardEnabled {
                GlassEffectContainer(spacing: 0) {
                    HStack(spacing: 8) {
                        NotchHeaderTabPill(
                            title: model.filesTabTitle,
                            symbol: "tray.fill",
                            selected: model.activeTab == .files,
                            helpText: "文件暂存与批量处理"
                        ) {
                            guard model.activeTab != .files else { return }
                            model.onSelectTab?(.files)
                        }
                        .glassEffectID("tabFiles", in: leftNS)

                        NotchHeaderTabPill(
                            title: "剪贴板",
                            symbol: "doc.on.clipboard",
                            selected: model.activeTab == .clipboard,
                            helpText: "剪贴板历史（快捷键 \(model.clipboardHotkey)）"
                        ) {
                            guard model.activeTab != .clipboard else { return }
                            model.onSelectTab?(.clipboard)
                        }
                        .glassEffectID("tabClip", in: leftNS)
                    }
                }
            } else {
                HStack(spacing: 6) {
                    Text("文件暂存")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.white)
                    if model.fileCount > 0 {
                        Text(model.compactCountText)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.86))
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
            }

            Spacer(minLength: 16)

            GlassEffectContainer(spacing: 0) {
                HStack(spacing: 8) {
                    if model.screenPinEnabled {
                        NotchHeaderIconPill(
                            symbol: "camera.viewfinder",
                            helpText: "截图并悬浮贴图（\(model.screenPinHotkey)）"
                        ) {
                            model.onScreenshot?()
                        }
                        .glassEffectID("snap", in: rightNS)
                    }

                    if model.showClear {
                        NotchHeaderClearPill(
                            helpText: model.clearHint
                        ) {
                            model.onClear?()
                        }
                        .glassEffectID("clear", in: rightNS)
                        .glassEffectTransition(.matchedGeometry)
                    }

                    NotchHeaderIconPill(
                        symbol: "chevron.up",
                        helpText: "收起面板（Esc）"
                    ) {
                        model.onClose?()
                    }
                    .glassEffectID("close", in: rightNS)
                }
            }
        }
        .padding(.horizontal, horizontalPadding)
        .frame(maxWidth: .infinity)
        .frame(height: compact ? cameraHeight : 36)
        .environment(\.colorScheme, .dark)
    }
}

private struct NotchHeaderTabPill: View {
    let title: String
    let symbol: String
    let selected: Bool
    let helpText: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .semibold))
                Text(title)
                    .font(.system(size: 12, weight: selected ? .semibold : .medium))
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(.white.opacity((selected || hovering) ? 1.0 : 0.84))
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(Color.white.opacity(hovering ? (selected ? 0.14 : 0.22) : 0), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(hovering ? (selected ? 0.34 : 0.36) : 0), lineWidth: 0.75))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glassEffect(
            selected ? .regular.tint(.white.opacity(0.22)).interactive() : .regular.interactive(),
            in: Capsule()
        )
        .notchTooltip(helpText, preferAbove: false)
        .alwaysHover { hovering = $0 }
        .animation(.easeOut(duration: hovering ? 0.04 : 0.08), value: hovering)
    }
}

private struct NotchHeaderIconPill: View {
    let symbol: String
    let helpText: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.white.opacity(hovering ? 1.0 : 0.90))
                .frame(width: 28, height: 26)
                .background(Color.white.opacity(hovering ? 0.22 : 0), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(hovering ? 0.36 : 0), lineWidth: 0.75))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: Capsule())
        .notchTooltip(helpText, preferAbove: false)
        .alwaysHover { hovering = $0 }
        .animation(.easeOut(duration: hovering ? 0.04 : 0.08), value: hovering)
    }
}

private struct NotchHeaderClearPill: View {
    let helpText: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text("清空")
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(.white.opacity(hovering ? 1.0 : 0.94))
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(Color.red.opacity(hovering ? 0.38 : 0), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.red.opacity(hovering ? 0.50 : 0), lineWidth: 0.75))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: Capsule())
        .notchTooltip(helpText, preferAbove: false)
        .alwaysHover { hovering = $0 }
        .animation(.easeOut(duration: hovering ? 0.04 : 0.08), value: hovering)
    }
}

struct NotchActionBarGlassView: View {
    @ObservedObject var model: NotchChromeModel
    @Namespace private var barNS

    var body: some View {
        GlassEffectContainer(spacing: 0) {
            if let message = model.statusMessage {
                NotchStatusGlassBar(
                    message: message,
                    progress: model.statusProgress,
                    isError: model.statusIsError,
                    canCopy: model.canCopyResult,
                    onCopy: { model.onCopyResult?() }
                )
                .glassEffectID("statusBar", in: barNS)
                .glassEffectTransition(.matchedGeometry)
            } else if !model.primaryActions.isEmpty {
                HStack(spacing: 8) {
                    ForEach(model.primaryActions) { action in
                        NotchGlassActionPill(action: action) {
                            model.onPerformAction?(action)
                        }
                        .glassEffectID(action.id, in: barNS)
                        .glassEffectTransition(.matchedGeometry)
                    }

                    if !model.overflowActions.isEmpty {
                        NotchOverflowMenuPill(actions: model.overflowActions) { action in
                            model.onPerformAction?(action)
                        }
                        .glassEffectID("overflow", in: barNS)
                        .glassEffectTransition(.matchedGeometry)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 38)
        .environment(\.colorScheme, .dark)
    }
}

private struct NotchOverflowMenuPill: View {
    let actions: [FileProcessAction]
    let onPerform: (FileProcessAction) -> Void
    @State private var hovering = false

    var body: some View {
        Menu {
            ForEach(actions) { action in
                Button {
                    onPerform(action)
                } label: {
                    Label(action.title, systemImage: action.symbol)
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 30)
                .background(Color.white.opacity(hovering ? 0.22 : 0), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(hovering ? 0.36 : 0), lineWidth: 0.75))
                .contentShape(Capsule())
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .glassEffect(.regular.interactive(), in: Capsule())
        .notchTooltip("更多操作", preferAbove: true)
        .alwaysHover { hovering = $0 }
        .animation(.easeOut(duration: hovering ? 0.04 : 0.08), value: hovering)
    }
}

private struct NotchGlassActionPill: View {
    let action: FileProcessAction
    let onTap: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 5) {
                Image(systemName: action.symbol)
                    .font(.system(size: 11.5, weight: .medium))
                Text(action.title)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background(Color.white.opacity(hovering ? 0.22 : 0), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(hovering ? 0.36 : 0), lineWidth: 0.75))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: Capsule())
        .notchTooltip(action.hint, preferAbove: true)
        .alwaysHover { hovering = $0 }
        .animation(.easeOut(duration: hovering ? 0.04 : 0.08), value: hovering)
    }
}

private struct NotchStatusGlassBar: View {
    let message: String
    let progress: Double?
    let isError: Bool
    let canCopy: Bool
    let onCopy: () -> Void
    @State private var copyHovering = false

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                if let progress {
                    let clamped = min(1.0, max(0.0, progress))
                    Capsule()
                        .fill(Color.accentColor.opacity(0.42))
                        .frame(width: max(18, geo.size.width * clamped))
                        .animation(.easeOut(duration: 0.16), value: clamped)
                }

                HStack(spacing: 8) {
                    Text(message)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    if canCopy {
                        Button(action: onCopy) {
                            HStack(spacing: 4) {
                                Image(systemName: "doc.on.doc")
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text("复制结果")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .lineLimit(1)
                            }
                            .fixedSize(horizontal: true, vertical: false)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 9)
                            .frame(height: 22)
                            .background(Color.white.opacity(copyHovering ? 0.30 : 0.16), in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.white.opacity(copyHovering ? 0.38 : 0), lineWidth: 0.75))
                        }
                        .buttonStyle(.plain)
                        .alwaysHover { copyHovering = $0 }
                        .animation(.easeOut(duration: copyHovering ? 0.04 : 0.08), value: copyHovering)
                        .notchTooltip("将处理后的文件复制到剪贴板", preferAbove: true)
                    }
                }
                .padding(.horizontal, canCopy ? 10 : 14)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(height: 30)
        .clipShape(Capsule())
        .glassEffect(
            isError ? .regular.tint(.orange.opacity(0.32)) : .regular,
            in: Capsule()
        )
    }
}
