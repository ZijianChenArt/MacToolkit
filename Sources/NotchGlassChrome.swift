import AppKit
import SwiftUI

@MainActor
final class NotchChromeModel: ObservableObject {
    @Published var activeTab: ShelfTab = .files
    @Published var groupTitle: String?
    @Published var loosePins = false
    var onBack: (() -> Void)?
    var onCollect: (() -> Void)?
    @Published var fileCount: Int = 0
    @Published var selectedCount: Int = 0
    @Published var filesEnabled: Bool = true
    @Published var clipboardEnabled: Bool = true
    @Published var aiQuotaEnabled: Bool = true
    @Published var aiQuotaSnapshots: [AIQuotaSnapshot] = []
    @Published var aiQuotaLowThreshold: Int = 15
    @Published var aiQuotaLastUpdated: String = ""
    @Published var aiQuotaRefreshing: Bool = false
    @Published var screenPinEnabled: Bool = true
    @Published var showClear: Bool = false
    @Published var clearHint: String = ""
    @Published var screenPinHotkey: String = "⇧ ⌘ 2"
    @Published var clipboardHotkey: String = "⇧ ⌘ V"
    @Published var fileActions: [FileProcessAction] = []
    @Published var primaryActionLimit = 4
    @Published var activeDrawer: NotchDrawerMode? = nil
    @Published var currentFileExtension: String = ""
    @Published var ffmpegAvailable: Bool = true
    @Published var imgCompressPreset: ImageCompressPreset = .balanced
    @Published var imgCompressMaxWidth: ImageMaxWidthPreset = .original
    @Published var imgCompressStripEXIF: Bool = true
    @Published var videoCompressPreset: VideoCompressPreset = .standard
    @Published var videoCompressMute: Bool = false
    @Published var isProcessing = false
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
    var onConvertImageFormat: ((ImageFormatTarget) -> Void)?
    var onCompressImages: ((ImageCompressPreset, ImageMaxWidthPreset, Bool) -> Void)?
    var onConvertVideoFormat: ((VideoFormatTarget) -> Void)?
    var onCompressVideo: ((VideoCompressPreset, Bool) -> Void)?
    var onConvertAudioFormat: ((AudioOutputFormat) -> Void)?
    var onCreateArchive: ((ArchiveFormat) -> Void)?
    var onCloseDrawer: (() -> Void)?
    var onToggleAIQuotaDrawer: (() -> Void)?
    var onRefreshAIQuota: (() -> Void)?
    var onOpenAIQuotaSettings: (() -> Void)?

    var filesTabTitle: String {
        if fileCount == 0 { return "暂存盘" }
        if fileCount > 1 && selectedCount > 0 { return "已选 \(selectedCount)" }
        return "暂存盘 \(fileCount)"
    }

    var compactCountText: String {
        (fileCount > 1 && selectedCount > 0) ? "已选 \(selectedCount) 项" : "\(fileCount) 项"
    }
}

struct NotchHeaderGlassView: View {
    @ObservedObject var model: NotchChromeModel
    let compact: Bool
    var horizontalPadding: CGFloat = 24

    @Namespace private var leftNS
    @Namespace private var rightNS

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            if let group = model.groupTitle, model.activeTab == .files {
                HStack(spacing: 6) {
                    NotchHeaderIconPill(part: .back, column: 0, symbol: "chevron.left", helpText: "返回暂存盘（Esc）") { model.onBack?() }
                        .clipboardPart(.header(0))
                    Text(group).font(.system(size: 13.5, weight: .semibold))
                        .lineLimit(1).truncationMode(.middle).frame(maxWidth: compact ? 82 : 180, alignment: .leading)
                        .clipboardPart(.headerTitle(1))
                    Text(model.compactCountText).font(.system(size: 11.5, weight: .medium))
                        .fixedSize().clipboardPart(.headerTitle(1))
                }
            } else if model.filesEnabled && model.clipboardEnabled {
                TrayGlassGroup(parts: [.files, .clipboard]) {
                    HStack(spacing: 8) {
                        NotchHeaderTabPill(
                            column: 0, title: model.filesTabTitle,
                            symbol: "tray.fill",
                            selected: model.activeTab == .files,
                            helpText: "文件暂存与批量处理"
                        ) {
                            guard model.activeTab != .files else { return }
                            model.onSelectTab?(.files)
                        }
                        .glassEffectID("tabFiles", in: leftNS)
                        .clipboardPart(.header(0), sharedLabel: true)

                        NotchHeaderTabPill(
                            column: 1, title: "剪贴板",
                            symbol: "doc.on.clipboard",
                            selected: model.activeTab == .clipboard,
                            helpText: "剪贴板历史（快捷键 \(model.clipboardHotkey)）"
                        ) {
                            guard model.activeTab != .clipboard else { return }
                            model.onSelectTab?(.clipboard)
                        }
                        .glassEffectID("tabClip", in: leftNS)
                        .clipboardPart(.header(1), sharedLabel: true)
                    }
                }
            } else if model.filesEnabled {
                HStack(spacing: 6) {
                    Text("文件暂存")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Color.primary)
                        .clipboardPart(.headerTitle(0))
                    if model.fileCount > 0 {
                        Text(model.compactCountText)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Color.primary.opacity(0.86))
                            .clipboardPart(.headerTitle(1))
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
            } else if model.clipboardEnabled {
                HStack(spacing: 6) {
                    Image(systemName: "doc.on.clipboard")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.primary.opacity(0.92))
                        .clipboardPart(.headerSymbol(0))
                    Text("剪贴板历史")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.primary)
                        .clipboardPart(.headerTitle(0))
                }
                .frame(height: ShelfLayout.compactControl)
                .fixedSize(horizontal: true, vertical: false)
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "gauge.with.dots.needle.67percent")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.primary.opacity(0.92))
                    Text("AI 额度")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.primary)
                }
                .frame(height: ShelfLayout.compactControl)
                .fixedSize(horizontal: true, vertical: false)
            }

            Spacer(minLength: 16)

            TrayGlassGroup(parts: TrayPart.headerTools) {
                HStack(spacing: 8) {
                    if model.loosePins && model.screenPinEnabled && model.filesEnabled && model.activeTab == .files {
                        NotchHeaderIconPill(part: .collect, column: 1, symbol: FileProcessAction.collectPins.symbol, helpText: FileProcessAction.collectPins.title + " · 未分组贴图") {
                            model.onCollect?()
                        }
                        .clipboardPart(.header(1))
                    }
                    if model.screenPinEnabled {
                        NotchHeaderIconPill(
                            part: .capture, column: 2, symbol: "camera.viewfinder",
                            helpText: "截图并悬浮贴图（\(model.screenPinHotkey)）"
                        ) {
                            model.onScreenshot?()
                        }
                        .glassEffectID("snap", in: rightNS)
                        .clipboardPart(.header(2))
                    }

                    if model.showClear {
                        NotchHeaderClearPill(
                            helpText: model.clearHint
                        ) {
                            model.onClear?()
                        }
                        .glassEffectID("clear", in: rightNS)
                        .glassEffectTransition(.matchedGeometry)
                        .clipboardPart(.header(3), sharedLabel: true)
                    }

                    NotchHeaderIconPill(
                        part: .close, column: 4, symbol: "chevron.up",
                        helpText: "收起面板（Esc）"
                    ) {
                        model.onClose?()
                    }
                    .glassEffectID("close", in: rightNS)
                    .clipboardPart(.header(4))
                }
            }
        }
        .padding(.horizontal, horizontalPadding)
        .frame(maxWidth: .infinity)
        .frame(height: ShelfLayout.headerControlsHeight)
        .environment(\.clipboardToolbar, model.activeTab == .clipboard)
    }
}

private struct NotchHeaderTabPill: View {
    let column: Int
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
                    .clipboardDetail(.headerSymbol(column))
                Text(title)
                    .font(.system(size: 12, weight: selected ? .semibold : .medium))
                    .clipboardDetail(.headerTitle(column))
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 10)
            .frame(height: ShelfLayout.compactControl)
            .modifier(GlassChoiceLabel(
                selected: selected, hovering: hovering,
                labelColor: Color.primary.opacity(selected ? 1 : (hovering ? 0.98 : 0.76)),
                fillOpacity: selected ? (hovering ? 0.28 : 0.20) : (hovering ? 0.18 : 0),
                borderOpacity: selected ? (hovering ? 0.48 : 0.36) : (hovering ? 0.32 : 0)
            ))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .frostedControlGlass(in: Capsule(), part: column == 0 ? .files : .clipboard, tint: selected ? .white.opacity(0.28) : nil)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .notchTooltip(helpText, preferAbove: false) { hovering = $0 }
        .animation(GlassAppearance.shared.reduceMotion ? nil : .easeOut(duration: hovering ? 0.04 : 0.08), value: hovering)
    }
}

struct NotchPageCircleButton: View {
    let symbol: String
    let enabled: Bool
    let helpText: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            CircleButtonSymbol(name: symbol, diameter: ShelfLayout.pagerSide, pointSize: 12)
                .foregroundStyle(Color.primary.opacity(enabled ? (hovering ? 1.0 : 0.90) : 0.32))
                .background(Color.primary.opacity(enabled && hovering ? 0.22 : 0), in: Circle())
                .overlay(Circle().strokeBorder(Color.primary.opacity(enabled && hovering ? 0.36 : 0), lineWidth: 0.75))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .disabled(!enabled)
        .frostedControlGlass(in: Circle(), part: .page)
        .accessibilityLabel(helpText)
        .notchTooltip(helpText, preferAbove: true) { hovering = $0 }
        .animation(GlassAppearance.shared.reduceMotion ? nil : .easeOut(duration: hovering ? 0.04 : 0.08), value: hovering)
    }
}

private struct NotchHeaderIconPill: View {
    let part: TrayPart
    let column: Int
    let symbol: String
    let helpText: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            CircleButtonSymbol(name: symbol, diameter: ShelfLayout.compactControl, pointSize: 11.5)
                .foregroundStyle(Color.primary.opacity(hovering ? 1.0 : 0.90))
                .clipboardDetail(.headerSymbol(column))
                .background(Color.primary.opacity(hovering ? 0.22 : 0), in: Circle())
                .overlay(Circle().strokeBorder(Color.primary.opacity(hovering ? 0.36 : 0), lineWidth: 0.75))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .frostedControlGlass(in: Circle(), part: part)
        .accessibilityLabel(helpText)
        .notchTooltip(helpText, preferAbove: false) { hovering = $0 }
        .animation(GlassAppearance.shared.reduceMotion ? nil : .easeOut(duration: hovering ? 0.04 : 0.08), value: hovering)
    }
}

private struct NotchHeaderClearPill: View {
    @ObservedObject private var glass = GlassAppearance.shared
    @Environment(\.colorScheme) private var scheme
    let helpText: String
    let action: () -> Void
    @State private var hovering = false

    private var labelColor: Color {
        if scheme == .light {
            return Color(red: glass.level == .clear ? 0.36 : 0.45, green: 0.02, blue: 0.02)
        }
        if hovering { return .white }
        return glass.level == .clear ? Color(red: 1, green: 0.88, blue: 0.86)
                                     : Color(red: 1, green: 0.68, blue: 0.66)
    }

    private var fillColor: Color {
        let darkGlass = glass.level == .clear && scheme == .dark
        let red = darkGlass ? Color(red: 0.58, green: 0.04, blue: 0.04) : .red
        return red.opacity(hovering ? 0.48 : 0.14)
    }

    var body: some View {
        Button(action: action) {
            Text("清空")
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(labelColor)
                .clipboardDetail(.headerTitle(3))
                .padding(.horizontal, 10)
                .frame(height: ShelfLayout.compactControl)
                .background(fillColor, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.red.opacity(hovering ? 0.64 : 0.28), lineWidth: 0.75))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .frostedControlGlass(in: Capsule(), part: .clear)
        .accessibilityLabel(helpText)
        .notchTooltip(helpText, preferAbove: false) { hovering = $0 }
        .animation(GlassAppearance.shared.reduceMotion ? nil : .easeOut(duration: hovering ? 0.04 : 0.08), value: hovering)
    }
}

// Match the two footer controls without nesting two native glass surfaces.
// Only the actionable capsules respond to pointer movement and presses.
struct NotchFooterGlass: ViewModifier {
    var part: TrayPart = .shortcuts
    var active = false
    var hint = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @ObservedObject private var appearance = GlassAppearance.shared

    var feedbackTint: Color?
    var feedback = false

    func body(content: Content) -> some View {
        if hint || part == .refresh || part == .settings || feedback {
            content
                .background {
                    TraySurface(enabled: appearance.enabled(part) && !reduceTransparency) {
                        TrayButtonFace(shape: Capsule())
                    } optical: {
                        Capsule().fill(.black.opacity(0.22))
                            .glassEffect(appearance.controlGlass(tint: feedbackTint, interactive: !hint && !feedback),
                                         in: Capsule())
                            .overlay(Capsule().strokeBorder(TrayButtonFace<Capsule>.rim, lineWidth: 0.65))
                    }
                }
                .environment(\.colorScheme, .dark)
        } else {
            content.frostedControlGlass(in: Capsule(), part: part, tint: active ? .white.opacity(0.22) : nil)
        }
    }
}

struct NotchActionBarGlassView: View {
    let underNotch: Bool
    // Keep the hosting surface stable. The outer lens clips the unused drawer space.
    static let hostHeight: CGFloat = ShelfLayout.actionRowHeight + ShelfLayout.drawerExtra(.aiQuota)
    @ObservedObject var model: NotchChromeModel

    var body: some View {
        // The result replaces the quota capsule and leaves room for both image actions.
        let limit = model.statusMessage == nil ? model.primaryActionLimit : 2
        let primary = model.fileActions.prefix(limit)
        let overflow = model.fileActions.dropFirst(limit)
        let hasQuota = model.aiQuotaEnabled && !model.aiQuotaSnapshots.isEmpty
        // Keep independent glass surfaces on both displays. Swapping the contents
        // of a shared glass container can leave visible pills unclickable.
        VStack(spacing: ShelfLayout.dividerGap - ShelfLayout.actionInset) {
            HStack(alignment: .center, spacing: 8) {
                if !primary.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(Array(primary.enumerated()), id: \.element.id) { index, action in
                            NotchGlassActionPill(
                                action: action,
                                column: index,
                                underNotch: underNotch,
                                isActive: model.activeDrawer?.action == action,
                                horizontalPadding: hasQuota ? 10 : 12
                            ) {
                                model.onPerformAction?(action)
                            }
                            .clipboardPart(.fileTool(index), sharedLabel: true)
                        }

                        if !overflow.isEmpty {
                            NotchOverflowMenuPill(actions: Array(overflow)) { action in
                                model.onPerformAction?(action)
                            }
                            .clipboardPart(.fileTool(primary.count))
                        }
                    }
                    .disabled(model.isProcessing)
                }

                if let message = model.statusMessage {
                    NotchStatusGlassBar(
                        message: message,
                        progress: model.statusProgress,
                        isError: model.statusIsError,
                        canCopy: model.canCopyResult,
                        onCopy: { model.onCopyResult?() }
                    )
                    .clipboardPart(.hint, sharedLabel: true)
                } else if hasQuota {
                    Spacer(minLength: 8)
                    NotchInlineAIQuotaCapsule(
                        snapshots: model.aiQuotaSnapshots,
                        lowThreshold: model.aiQuotaLowThreshold,
                        isActive: model.activeDrawer == .aiQuota
                    ) {
                        model.onToggleAIQuotaDrawer?()
                    }
                    .clipboardPart(.quota, sharedLabel: true)
                }
            }
            // Keep conversion and compression under the pointer when feedback expires.
            .frame(maxWidth: .infinity, alignment: primary.first == .convertFormat ? .leading : .center)
            .frame(height: ShelfLayout.actionRowHeight)

            if let drawer = model.activeDrawer, !model.isProcessing || drawer == .aiQuota {
                NotchInlineDrawerContent(model: model, drawer: drawer)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

struct NotchInlineDrawerContent: View {
    @Environment(\.trayMotion) private var motion
    @ObservedObject var model: NotchChromeModel
    let drawer: NotchDrawerMode

    var body: some View {
        VStack(spacing: ShelfLayout.drawerPadding) {
            Rectangle()
                .fill(Color.primary.opacity(0.11))
                .frame(height: ShelfLayout.dividerHeight)
                .padding(.horizontal, 6)
            // The quota cards and controls already follow their own cues.
            if drawer == .aiQuota {
                controls
            } else {
                controls.clipboardPart(.quota, sharedLabel: true)
            }
        }
        .environment(\.trayMotion, motion?.drawer ?? motion)
        .transition(drawer == .aiQuota ? .opacity : .opacity.combined(with: .offset(y: -5)))
    }

    @ViewBuilder private var controls: some View {
        switch drawer {
        case .imageFormat:
            TrayGlassGroup {
                HStack(spacing: 7) {
                    ForEach(ImageFormatTarget.allCases) { target in
                        let isCurrent = !model.currentFileExtension.isEmpty && target.matchesExtension(model.currentFileExtension)
                        NotchDrawerOptionPill(
                            title: target.displayName,
                            selected: false,
                            helpText: isCurrent ? "重新导出为 \(target.displayName) 副本" : "转换为 \(target.displayName)"
                        ) {
                            model.onConvertImageFormat?(target)
                        }
                    }
                }
            }
            .frame(height: 32)

        case .imageCompress:
            VStack(spacing: 7) {
                TrayGlassGroup {
                    HStack(spacing: 6) {
                        ForEach(ImageCompressPreset.allCases) { preset in
                            NotchDrawerOptionPill(
                                title: preset.title,
                                selected: model.imgCompressPreset == preset,
                                helpText: "设置压缩画质为 \(preset.title)"
                            ) {
                                model.imgCompressPreset = preset
                            }
                        }

                        Rectangle()
                            .fill(Color.primary.opacity(0.14))
                            .frame(width: 0.75, height: 14)
                            .padding(.horizontal, 2)

                        NotchDrawerTogglePill(
                            title: "去 EXIF",
                            isOn: model.imgCompressStripEXIF,
                            helpText: "同步移除拍摄位置与设备元数据"
                        ) {
                            model.imgCompressStripEXIF.toggle()
                        }
                    }
                }
                .frame(height: 28)

                TrayGlassGroup {
                    HStack(spacing: 6) {
                        ForEach(ImageMaxWidthPreset.allCases) { widthPreset in
                            NotchDrawerOptionPill(
                                title: widthPreset.title,
                                selected: model.imgCompressMaxWidth == widthPreset,
                                helpText: widthPreset == .original ? "保持原始像素尺寸" : "限制最长宽不超过 \(widthPreset.title)"
                            ) {
                                model.imgCompressMaxWidth = widthPreset
                            }
                        }

                        Rectangle()
                            .fill(Color.primary.opacity(0.16))
                            .frame(width: 0.75, height: 14)
                            .padding(.horizontal, 2)

                        NotchDrawerPrimaryPill(title: "开始压缩") {
                            model.onCompressImages?(
                                model.imgCompressPreset,
                                model.imgCompressMaxWidth,
                                model.imgCompressStripEXIF
                            )
                        }
                    }
                }
                .frame(height: 28)
            }
            .padding(.horizontal, 4)

        case .videoFormat:
            if !model.ffmpegAvailable {
                NotchFFmpegMissingHint()
            } else {
                TrayGlassGroup {
                    HStack(spacing: 7) {
                        ForEach(VideoFormatTarget.allCases) { target in
                            NotchDrawerOptionPill(
                                title: target.displayName,
                                selected: false,
                                helpText: target == .mp4 ? "兼容的 H.264 / HEVC 视频直接封装为 MP4，其他视频转为 H.264" : (target == .gif ? "转为循环 GIF 动图" : "提取为 \(target.displayName) 音频")
                            ) {
                                model.onConvertVideoFormat?(target)
                            }
                        }
                    }
                }
                .frame(height: 32)
            }

        case .videoCompress:
            if !model.ffmpegAvailable {
                NotchFFmpegMissingHint()
            } else {
                TrayGlassGroup {
                    HStack(spacing: 6) {
                        ForEach(VideoCompressPreset.allCases) { preset in
                            NotchDrawerOptionPill(
                                title: preset.title,
                                selected: model.videoCompressPreset == preset,
                                helpText: preset == .standard ? "优先使用 H.264，保留分辨率" : "优先使用 HEVC，缩小分辨率和体积"
                            ) {
                                model.videoCompressPreset = preset
                            }
                        }

                        NotchDrawerTogglePill(
                            title: "静音",
                            isOn: model.videoCompressMute,
                            helpText: "压缩时移除视频音轨"
                        ) {
                            model.videoCompressMute.toggle()
                        }

                        Rectangle()
                            .fill(Color.primary.opacity(0.16))
                            .frame(width: 0.75, height: 14)
                            .padding(.horizontal, 2)

                        NotchDrawerPrimaryPill(title: "开始压缩") {
                            model.onCompressVideo?(model.videoCompressPreset, model.videoCompressMute)
                        }
                    }
                }
                .padding(.horizontal, 2)
                .frame(height: 32)
            }

        case .audioFormat:
            if !model.ffmpegAvailable {
                NotchFFmpegMissingHint()
            } else {
                TrayGlassGroup {
                    HStack(spacing: 8) {
                        ForEach(AudioOutputFormat.allCases) { format in
                            let isCurrent = model.currentFileExtension == format.rawValue
                            NotchDrawerOptionPill(
                                title: format.displayName,
                                selected: false,
                                helpText: isCurrent ? "重新导出为 \(format.displayName) 副本" : "转换为 \(format.displayName)"
                            ) {
                                model.onConvertAudioFormat?(format)
                            }
                        }
                    }
                }
                .frame(height: 32)
            }

        case .archiveFormat:
            TrayGlassGroup {
                HStack(spacing: 7) {
                    ForEach(ArchiveFormat.allCases) { format in
                        NotchDrawerOptionPill(
                            title: format.displayName,
                            selected: false,
                            helpText: format.hint
                        ) {
                            model.onCreateArchive?(format)
                        }
                    }
                }
            }
            .frame(height: 32)

        case .aiQuota:
            NotchAIQuotaDrawerView(model: model)
        }
    }
}

// Only the card backing changes material. Quota labels remain in place.
private struct QuotaCardSurface: ViewModifier {
    let part: TrayPart
    @ObservedObject private var appearance = GlassAppearance.shared
    @Environment(\.accessibilityReduceTransparency) private var opaque

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        content.background {
            TraySurface(enabled: appearance.enabled(part) && !opaque) {
                if opaque { shape.fill(Color(white: 0.25)) }
                else { InformationCardFill() }
            } optical: {
                Color.clear.glassEffect(appearance.material, in: shape)
            }
        }
    }
}

private struct QuotaPillSurface: ViewModifier {
    let part: TrayPart
    @ObservedObject private var appearance = GlassAppearance.shared
    @Environment(\.accessibilityReduceTransparency) private var opaque
    var active = false
    var hovering = false

    func body(content: Content) -> some View {
        let tint: Color? = active ? .white.opacity(0.20) : (hovering ? .white.opacity(0.16) : nil)
        content
            .background {
                TraySurface(enabled: !opaque && appearance.enabled(part)) {
                    TrayButtonFace(shape: Capsule(), tint: tint)
                } optical: {
                    Capsule().fill(.black.opacity(0.22))
                        .glassEffect(appearance.controlGlass(tint: tint, interactive: true), in: Capsule())
                        .overlay(Capsule().strokeBorder(TrayButtonFace<Capsule>.rim, lineWidth: 0.65))
                }
            }
            .environment(\.colorScheme, .dark)
    }
}

struct NotchAIQuotaOnlyView: View {
    @ObservedObject var model: NotchChromeModel

    var body: some View {
        Group {
            if model.aiQuotaSnapshots.isEmpty {
                VStack(spacing: 8) {
                    Text("暂无已连接的 AI 平台")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Color.primary.opacity(0.90))
                    Button {
                        model.onOpenAIQuotaSettings?()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "gearshape")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text("前往设置")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .foregroundStyle(Color.primary.opacity(0.94))
                        .padding(.horizontal, 12)
                        .frame(height: ShelfLayout.compactControl)
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .modifier(NotchFooterGlass(part: .settings))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.vertical, 10)
                .padding(.horizontal, 16)
                .modifier(QuotaCardSurface(part: .quotaEmpty))
                .clipboardPart(.quotaCard(0, standalone: true))
            } else {
                NotchAIQuotaDrawerView(model: model, standalone: true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.colorScheme, .dark)
    }
}

private struct NotchAIQuotaDrawerView: View {
    @ObservedObject private var appearance = GlassAppearance.shared
    @ObservedObject var model: NotchChromeModel
    var standalone = false

    var body: some View {
        VStack(spacing: 7) {
            HStack(spacing: 7) {
                ForEach(Array(model.aiQuotaSnapshots.enumerated()), id: \.element.id) { index, snap in
                    NotchAIQuotaMiniCard(snap: snap, lowThreshold: model.aiQuotaLowThreshold)
                        .clipboardPart(.quotaCard(index, standalone: standalone))
                }
            }
            .frame(height: NotchDrawerMode.aiQuota.height - 7 - 24)
            HStack(alignment: .center, spacing: 8) {
                if !model.aiQuotaLastUpdated.isEmpty {
                    Text(model.aiQuotaLastUpdated)
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.92))
                        .shadow(color: .black.opacity(0.9), radius: 1.5, y: 0.5)
                        .monospacedDigit()
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                        .frame(height: ShelfLayout.inlineControl)
                        .background {
                            TraySurface(enabled: appearance.enabled(.timestamp)) { Color.clear } optical: {
                                Color.clear.glassEffect(appearance.material, in: Capsule())
                            }
                        }
                }
                Spacer()
                Button {
                    model.onRefreshAIQuota?()
                } label: {
                    HStack(spacing: 3.5) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text(model.aiQuotaRefreshing ? "刷新中…" : "刷新")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(Color.primary.opacity(model.aiQuotaRefreshing ? 0.52 : 0.92))
                    .padding(.horizontal, 9)
                    .frame(height: ShelfLayout.inlineControl)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(model.aiQuotaRefreshing)
                .modifier(NotchFooterGlass(part: .refresh))

                Button {
                    model.onOpenAIQuotaSettings?()
                } label: {
                    HStack(spacing: 3.5) {
                        Image(systemName: "gearshape")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text("设置")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(Color.primary.opacity(0.92))
                    .padding(.horizontal, 9)
                    .frame(height: ShelfLayout.inlineControl)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .modifier(NotchFooterGlass(part: .settings))
            }
            .frame(height: 24)
            .clipboardPart(.quotaControls(standalone: standalone))
        }
        .frame(height: NotchDrawerMode.aiQuota.height)
        .environment(\.colorScheme, .dark)
    }
}

private extension ColorScheme {
    var lowQuotaColor: Color {
        self == .dark ? Color(red: 1, green: 0.65, blue: 0.61) : Color(red: 0.56, green: 0.03, blue: 0.03)
    }
}

struct NotchInlineAIQuotaCapsule: View {
    @Environment(\.colorScheme) private var scheme
    let snapshots: [AIQuotaSnapshot]
    let lowThreshold: Int
    let isActive: Bool
    let action: () -> Void
    @State private var hovering = false

    // Reserve for 100% even when a live update currently shows fewer digits.
    static func reservedWidth(for snapshots: [AIQuotaSnapshot]) -> CGFloat {
        guard !snapshots.isEmpty else { return 0 }
        let separators = CGFloat(snapshots.count - 1) * 14.5
        return 20 + separators + snapshots.reduce(CGFloat.zero) { width, snap in
            width + 18 + (snap.primaryWindow != nil && snap.secondaryWindow != nil ? 60 : 28)
        }
    }

    private var tooltipSummary: String {
        let lines = snapshots.map { "\($0.provider.displayName)：\($0.summaryLine)" }
        return (lines + ["点击\(isActive ? "收起" : "展开")详情"]).joined(separator: "\n")
    }

    @ViewBuilder
    private func value<Content: View>(_ provider: Int, _ column: Int, @ViewBuilder content: () -> Content) -> some View {
        content().clipboardDetail(.quotaValue(provider, column))
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                ForEach(Array(snapshots.enumerated()), id: \.element.id) { idx, snap in
                    if idx > 0 {
                        Rectangle()
                            .fill(Color.primary.opacity(0.16))
                            .frame(width: 0.5, height: 12)
                    }
                    HStack(spacing: 4) {
                        value(idx, 0) {
                            AIProviderBadgeView(provider: snap.provider, size: 14, cornerRadius: 4)
                        }
                        if let primary = snap.primaryWindow, let secondary = snap.secondaryWindow {
                            HStack(spacing: 4) {
                                value(idx, 1) {
                                    capsuleMetric(window: primary, provider: snap.provider, barWidth: 20, barOpacity: 1.0, textOpacity: 0.96)
                                }
                                value(idx, 2) {
                                    capsuleMetric(window: secondary, provider: snap.provider, barWidth: 20, barOpacity: 0.78, textOpacity: 0.84)
                                }
                            }
                        } else if let win = snap.primaryWindow ?? snap.secondaryWindow {
                            value(idx, 1) {
                                capsuleMetric(window: win, provider: snap.provider, barWidth: 24, barOpacity: 1.0, textOpacity: 0.96)
                            }
                        } else {
                            Capsule()
                                .fill(Color.primary.opacity(0.20))
                                .frame(width: 22, height: 3)
                        }
                    }
                    .fixedSize()
                }
            }
            .padding(.horizontal, 10)
            .frame(height: ShelfLayout.mainControl)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .modifier(QuotaPillSurface(part: .quota, active: isActive, hovering: hovering))
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .accessibilityLabel(isActive ? "收起 AI 额度" : "展开 AI 额度")
        .accessibilityValue(snapshots.map { "\($0.provider.displayName) \($0.summaryLine)" }.joined(separator: "，"))
        .notchTooltip(tooltipSummary, preferAbove: true) { hovering = $0 }
        .animation(GlassAppearance.shared.reduceMotion ? nil : .easeOut(duration: hovering ? 0.04 : 0.08), value: hovering)
    }

    private func capsuleMetric(window: AIQuotaWindow, provider: AIProviderID, barWidth: CGFloat, barOpacity: Double, textOpacity: Double) -> some View {
        let clampedFrac = min(1.0, max(0.0, window.remainingFraction))
        let level = AIQuotaLevel.classify(fraction: clampedFrac, lowThresholdPercent: lowThreshold)
        let isLow = level == .low
        return VStack(alignment: .center, spacing: 2) {
            Text("\(window.remainingPercent)%")
                .font(.system(size: 9, weight: .bold))
                .monospacedDigit()
                .lineLimit(1)
                .foregroundStyle(isLow ? scheme.lowQuotaColor : Color.primary.opacity(textOpacity))
                .shadow(color: .black.opacity(isLow ? 0.45 : 0.30), radius: 0.8, y: 0.4)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.20))
                    .frame(width: barWidth, height: 3)
                Capsule()
                    .fill(isLow ? scheme.lowQuotaColor : provider.barTint(darkSurface: scheme == .dark).opacity(barOpacity))
                    .frame(width: max(3, barWidth * clampedFrac), height: 3)
            }
        }
        .fixedSize()
    }
}

private struct NotchAIQuotaMiniCard: View {
    @Environment(\.colorScheme) private var scheme
    let snap: AIQuotaSnapshot
    let lowThreshold: Int

    var body: some View {
        let isDual = snap.primaryWindow != nil && snap.secondaryWindow != nil

        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                AIProviderBadgeView(provider: snap.provider, size: 16, cornerRadius: 4.5)
                Text(snap.provider.displayName)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)
                Spacer(minLength: 2)
            }
            .frame(height: 16)

            if let first = snap.primaryWindow ?? snap.secondaryWindow {
                HStack(alignment: .top, spacing: 8) {
                    quotaColumn(window: first, dual: isDual, barOpacity: 1)
                    if isDual, let second = snap.secondaryWindow {
                        quotaColumn(window: second, dual: true, barOpacity: 0.80)
                    }
                }
            } else {
                Text(snap.summaryLine)
                    .font(.system(size: 9.5))
                    .foregroundStyle(Color.primary.opacity(0.72))
                    .lineLimit(1)
                    .frame(height: 21, alignment: .bottomLeading)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .modifier(QuotaCardSurface(part: .provider(snap.provider)))
        .notchTooltip("\(snap.provider.displayName)：\(snap.summaryLine)", preferAbove: true)
    }

    private func quotaColumn(window: AIQuotaWindow, dual: Bool, barOpacity: Double) -> some View {
        let f = min(1.0, max(0.0, window.remainingFraction))
        let level = AIQuotaLevel.classify(fraction: f, lowThresholdPercent: lowThreshold)
        let isLow = level == .low
        let pctColor = isLow ? scheme.lowQuotaColor : Color.primary

        return VStack(alignment: .leading, spacing: 4) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.18))
                    Capsule()
                        .fill(isLow ? scheme.lowQuotaColor : snap.provider.barTint(darkSurface: scheme == .dark).opacity(barOpacity))
                        .frame(width: max(3, geo.size.width * f))
                }
            }
            .frame(height: 4)

            HStack(alignment: .firstTextBaseline, spacing: 4) {
                let value = Text("\(window.remainingPercent)%")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(pctColor)
                if dual || window.period != nil {
                    // Fit value and tag as one line even with four providers and "100% Flash".
                    let tag = Text(window.shortTag).fontWeight(.medium)
                    Text("\(value) \(tag)")
                        .allowsTightening(true)
                        .minimumScaleFactor(0.85)
                        .layoutPriority(1)
                } else {
                    value.fixedSize()
                }
                if let countdown = dual ? window.shortCountdown : window.formattedCountdown {
                    ViewThatFits(in: .horizontal) {
                        Text("· \(countdown)").fixedSize()
                        Color.clear.frame(width: 0, height: 0)
                    }
                    .foregroundStyle(Color.white.opacity(0.78))
                }
            }
            .font(.system(size: 9.5))
            .monospacedDigit()
            .lineLimit(1)
            .frame(height: 13, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct NotchFFmpegMissingHint: View {
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.orange)
            Text("未检测到 ffmpeg，可运行 brew install ffmpeg 或在设置中指定路径")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Color.primary.opacity(0.86))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, 12)
        .frame(height: 28)
        .frostedControlGlass(in: Capsule(), part: .warning, tint: .orange.opacity(0.20), interactive: false)
        .frame(height: NotchDrawerMode.videoFormat.height)
    }
}

private struct NotchDrawerOptionPill: View {
    let title: String
    let selected: Bool
    let helpText: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 10)
                .frame(height: ShelfLayout.compactControl)
                .modifier(GlassChoiceLabel(
                    selected: selected, hovering: hovering,
                    labelColor: Color.primary.opacity((selected || hovering) ? 1 : 0.84),
                    fillOpacity: hovering ? (selected ? 0.16 : 0.20) : (selected ? 0.10 : 0),
                    borderOpacity: selected ? 0.42 : (hovering ? 0.34 : 0)
                ))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .frostedControlGlass(in: Capsule(), part: .option, tint: selected ? .white.opacity(0.22) : nil)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(helpText)
        .notchTooltip(helpText, preferAbove: true) { hovering = $0 }
        .animation(GlassAppearance.shared.reduceMotion ? nil : .easeOut(duration: hovering ? 0.04 : 0.08), value: hovering)
    }
}

private struct NotchDrawerTogglePill: View {
    let title: String
    let isOn: Bool
    let helpText: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(isOn ? Color.primary : Color.primary.opacity(0.62))
                Text(title)
                    .font(.system(size: 11.5, weight: isOn ? .semibold : .medium))
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 9)
            .frame(height: ShelfLayout.compactControl)
            .modifier(GlassChoiceLabel(
                selected: isOn, hovering: hovering,
                labelColor: Color.primary.opacity((isOn || hovering) ? 1 : 0.78),
                fillOpacity: hovering ? 0.20 : (isOn ? 0.08 : 0),
                borderOpacity: isOn ? 0.36 : (hovering ? 0.30 : 0)
            ))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .frostedControlGlass(in: Capsule(), part: .toggle, tint: isOn ? .white.opacity(0.18) : nil)
        .accessibilityLabel(title)
        .accessibilityValue(isOn ? "已开启" : "已关闭")
        .accessibilityHint(helpText)
        .notchTooltip(helpText, preferAbove: true) { hovering = $0 }
        .animation(GlassAppearance.shared.reduceMotion ? nil : .easeOut(duration: hovering ? 0.04 : 0.08), value: hovering)
    }
}

private struct NotchDrawerPrimaryPill: View {
    let title: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .frame(height: ShelfLayout.compactControl)
                .background {
                    Capsule().fill(Color.accentColor)
                        .overlay(Capsule().fill(.black.opacity(hovering ? 0.32 : 0.22)))
                }
                .overlay(Capsule().strokeBorder(Color.primary.opacity(hovering ? 0.52 : 0.34), lineWidth: 0.75))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .frostedControlGlass(in: Capsule(), part: .primary, tint: Color.accentColor.opacity(0.65))
        .alwaysHover { hovering = $0 }
        .animation(GlassAppearance.shared.reduceMotion ? nil : .easeOut(duration: hovering ? 0.04 : 0.08), value: hovering)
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
            CircleButtonSymbol(name: "ellipsis", diameter: ShelfLayout.mainControl, pointSize: 12)
                .foregroundStyle(Color.primary)
                .background(Color.primary.opacity(hovering ? 0.22 : 0), in: Circle())
                .overlay(Circle().strokeBorder(Color.primary.opacity(hovering ? 0.36 : 0), lineWidth: 0.75))
                .contentShape(Circle())
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .frame(width: ShelfLayout.mainControl, height: ShelfLayout.mainControl)
        .fixedSize()
        .modifier(NotchFooterGlass(part: .more))
        .accessibilityLabel("更多操作")
        .notchTooltip("更多操作", preferAbove: true) { hovering = $0 }
        .animation(GlassAppearance.shared.reduceMotion ? nil : .easeOut(duration: hovering ? 0.04 : 0.08), value: hovering)
    }
}

private struct NotchGlassActionPill: View {
    let action: FileProcessAction
    let column: Int
    let underNotch: Bool
    var isActive: Bool = false
    var horizontalPadding: CGFloat = 12
    let onTap: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 4.5) {
                Image(systemName: action.symbol)
                    .font(.system(size: 11, weight: .medium))
                    .clipboardDetail(.shortcut(column, text: false))
                Text(action.title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
                    .clipboardDetail(.shortcut(column + 1))
            }
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, horizontalPadding)
            .frame(height: ShelfLayout.mainControl)
            .modifier(GlassChoiceLabel(
                selected: isActive, hovering: hovering,
                fillOpacity: hovering ? 0.22 : (isActive ? 0.14 : 0),
                borderOpacity: underNotch ? 0 : (isActive ? 0.44 : (hovering ? 0.36 : 0))
            ))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .modifier(NotchFooterGlass(part: .action(action), active: isActive))
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .accessibilityHint(action.hint)
        .notchTooltip(action.hint, preferAbove: true) { hovering = $0 }
        .animation(GlassAppearance.shared.reduceMotion ? nil : .easeOut(duration: hovering ? 0.04 : 0.08), value: hovering)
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
                        .animation(GlassAppearance.shared.reduceMotion ? nil : .easeOut(duration: 0.16), value: clamped)
                        .clipboardDetail(.shortcut(0, text: false))
                }

                HStack(spacing: 8) {
                    if isError {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Color.orange)
                    }
                    Text(message)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(message)
                        .clipboardDetail(.shortcut(1))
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
                            .foregroundStyle(Color.primary)
                            .padding(.horizontal, 9)
                            .frame(height: ShelfLayout.inlineControl)
                            .background(Color.primary.opacity(copyHovering ? 0.30 : 0.16), in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.primary.opacity(copyHovering ? 0.38 : 0), lineWidth: 0.75))
                        }
                        .buttonStyle(.plain)
                        .clipboardDetail(.shortcut(2))
                        .alwaysHover { copyHovering = $0 }
                        .animation(GlassAppearance.shared.reduceMotion ? nil : .easeOut(duration: copyHovering ? 0.04 : 0.08), value: copyHovering)
                        .notchTooltip("将处理后的文件复制到剪贴板", preferAbove: true)
                    }
                }
                .padding(.horizontal, canCopy ? 10 : 14)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(height: ShelfLayout.mainControl)
        .background(isError ? Color.orange.opacity(0.26) : .clear, in: Capsule())
        .overlay(Capsule().strokeBorder(isError ? Color.orange.opacity(0.55) : .clear, lineWidth: 0.75))
        .clipShape(Capsule())
        .modifier(NotchFooterGlass(part: .feedback, feedbackTint: isError ? .orange.opacity(0.45) : nil, feedback: true))
    }
}
