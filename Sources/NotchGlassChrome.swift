import AppKit
import SwiftUI

@MainActor
final class NotchChromeModel: ObservableObject {
    @Published var activeTab: ShelfTab = .files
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
    @Published var primaryActions: [FileProcessAction] = []
    @Published var overflowActions: [FileProcessAction] = []
    @Published var activeDrawer: NotchDrawerMode? = nil
    @Published var currentFileExtension: String = ""
    @Published var ffmpegAvailable: Bool = true
    @Published var imgCompressPreset: ImageCompressPreset = .balanced
    @Published var imgCompressMaxWidth: ImageMaxWidthPreset = .original
    @Published var imgCompressStripEXIF: Bool = true
    @Published var videoCompressPreset: VideoCompressPreset = .standard
    @Published var videoCompressMute: Bool = false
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
            if model.filesEnabled && model.clipboardEnabled {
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
            } else if model.filesEnabled {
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
            } else if model.clipboardEnabled {
                HStack(spacing: 6) {
                    Image(systemName: "doc.on.clipboard")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                    Text("剪贴板历史")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .frame(height: 26)
                .fixedSize(horizontal: true, vertical: false)
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "gauge.with.dots.needle.67percent")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                    Text("AI 额度")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .frame(height: 26)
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
                        helpText: "收起面板（Esc）",
                        opticalOffset: CGSize(width: 0, height: -0.5)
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
            .foregroundStyle(.white.opacity(selected ? 1.0 : (hovering ? 0.98 : 0.76)))
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(Color.white.opacity(selected ? (hovering ? 0.28 : 0.20) : (hovering ? 0.18 : 0)), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(selected ? (hovering ? 0.48 : 0.36) : (hovering ? 0.32 : 0)), lineWidth: 0.75))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .frostedControlGlass(in: Capsule(), tint: selected ? .white.opacity(0.28) : nil)
        .notchTooltip(helpText, preferAbove: false)
        .alwaysHover { hovering = $0 }
        .animation(.easeOut(duration: hovering ? 0.04 : 0.08), value: hovering)
    }
}

struct NotchPageCircleButton: View {
    let symbol: String
    let enabled: Bool
    let helpText: String
    var opticalOffsetX: CGFloat = 0
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(enabled ? (hovering ? 1.0 : 0.90) : 0.32))
                .offset(x: opticalOffsetX)
                .frame(width: 28, height: 28)
                .background(Color.white.opacity(enabled && hovering ? 0.22 : 0), in: Circle())
                .overlay(Circle().strokeBorder(Color.white.opacity(enabled && hovering ? 0.36 : 0), lineWidth: 0.75))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .frostedControlGlass(in: Circle())
        .notchTooltip(helpText, preferAbove: true)
        .alwaysHover { hovering = $0 }
        .animation(.easeOut(duration: hovering ? 0.04 : 0.08), value: hovering)
    }
}

private struct NotchHeaderIconPill: View {
    let symbol: String
    let helpText: String
    var opticalOffset: CGSize = .zero
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.white.opacity(hovering ? 1.0 : 0.90))
                .offset(opticalOffset)
                .frame(width: 26, height: 26)
                .background(Color.white.opacity(hovering ? 0.22 : 0), in: Circle())
                .overlay(Circle().strokeBorder(Color.white.opacity(hovering ? 0.36 : 0), lineWidth: 0.75))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .frostedControlGlass(in: Circle())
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
                .foregroundStyle(hovering ? .white : Color(red: 1.0, green: 0.68, blue: 0.66))
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(Color.red.opacity(hovering ? 0.48 : 0.14), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.red.opacity(hovering ? 0.64 : 0.28), lineWidth: 0.75))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .frostedControlGlass(in: Capsule())
        .notchTooltip(helpText, preferAbove: false)
        .alwaysHover { hovering = $0 }
        .animation(.easeOut(duration: hovering ? 0.04 : 0.08), value: hovering)
    }
}

struct NotchActionBarGlassView: View {
    @ObservedObject var model: NotchChromeModel
    @Namespace private var barNS

    private var hasQuota: Bool {
        model.aiQuotaEnabled && !model.aiQuotaSnapshots.isEmpty
    }

    var body: some View {
        VStack(spacing: 8) {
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
                } else if !model.primaryActions.isEmpty || hasQuota {
                    HStack(alignment: .center, spacing: 8) {
                        if !model.primaryActions.isEmpty {
                            HStack(spacing: 6) {
                                ForEach(model.primaryActions) { action in
                                    NotchGlassActionPill(
                                        action: action,
                                        isActive: model.activeDrawer?.action == action,
                                        horizontalPadding: hasQuota ? 10 : 12
                                    ) {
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

                        if hasQuota {
                            Spacer(minLength: 8)
                            NotchInlineAIQuotaCapsule(
                                snapshots: model.aiQuotaSnapshots,
                                lowThreshold: model.aiQuotaLowThreshold,
                                isActive: model.activeDrawer == .aiQuota
                            ) {
                                model.onToggleAIQuotaDrawer?()
                            }
                            .glassEffectID("aiQuotaInline", in: barNS)
                            .glassEffectTransition(.matchedGeometry)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 36)

            if let drawer = model.activeDrawer, (model.statusMessage == nil || drawer == .aiQuota) {
                VStack(spacing: 7) {
                    Rectangle()
                        .fill(Color.white.opacity(0.11))
                        .frame(height: 0.5)
                        .padding(.horizontal, 6)

                    NotchInlineDrawerContent(model: model, drawer: drawer)
                }
                .transition(.opacity.combined(with: .offset(y: -5)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.colorScheme, .dark)
    }
}

private struct NotchInlineDrawerContent: View {
    @ObservedObject var model: NotchChromeModel
    let drawer: NotchDrawerMode

    var body: some View {
        switch drawer {
        case .imageFormat:
            GlassEffectContainer(spacing: 0) {
                HStack(spacing: 7) {
                    ForEach(ImageFormatTarget.allCases) { target in
                        let isCurrent = !model.currentFileExtension.isEmpty && target.matchesExtension(model.currentFileExtension)
                        NotchDrawerOptionPill(
                            title: target.displayName,
                            selected: false,
                            disabled: isCurrent,
                            helpText: isCurrent ? "当前已是 \(target.displayName) 格式" : "转换为 \(target.displayName)"
                        ) {
                            model.onConvertImageFormat?(target)
                        }
                    }
                }
            }
            .frame(height: 32)

        case .imageCompress:
            VStack(spacing: 7) {
                GlassEffectContainer(spacing: 0) {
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
                            .fill(Color.white.opacity(0.14))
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

                GlassEffectContainer(spacing: 0) {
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
                            .fill(Color.white.opacity(0.16))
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
                GlassEffectContainer(spacing: 0) {
                    HStack(spacing: 7) {
                        ForEach(VideoFormatTarget.allCases) { target in
                            NotchDrawerOptionPill(
                                title: target.displayName,
                                selected: false,
                                helpText: target == .mp4 ? "转为 H.264 MP4" : (target == .gif ? "转为循环 GIF 动图" : "提取为 \(target.displayName) 音频")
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
                GlassEffectContainer(spacing: 0) {
                    HStack(spacing: 6) {
                        ForEach(VideoCompressPreset.allCases) { preset in
                            NotchDrawerOptionPill(
                                title: preset.title,
                                selected: model.videoCompressPreset == preset,
                                helpText: "硬件加速压缩（\(preset.title)）"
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
                            .fill(Color.white.opacity(0.16))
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
                GlassEffectContainer(spacing: 0) {
                    HStack(spacing: 8) {
                        ForEach(AudioOutputFormat.allCases) { format in
                            let isCurrent = model.currentFileExtension == format.rawValue
                            NotchDrawerOptionPill(
                                title: format.displayName,
                                selected: false,
                                disabled: isCurrent,
                                helpText: isCurrent ? "当前已是 \(format.displayName) 格式" : "转换为 \(format.displayName)"
                            ) {
                                model.onConvertAudioFormat?(format)
                            }
                        }
                    }
                }
                .frame(height: 32)
            }

        case .archiveFormat:
            GlassEffectContainer(spacing: 0) {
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

struct NotchAIQuotaOnlyView: View {
    @ObservedObject var model: NotchChromeModel

    var body: some View {
        Group {
            if model.aiQuotaSnapshots.isEmpty {
                VStack(spacing: 8) {
                    Text("暂无已连接的 AI 平台")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.90))
                    Button {
                        model.onOpenAIQuotaSettings?()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "gearshape")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text("前往设置")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .foregroundStyle(.white.opacity(0.94))
                        .padding(.horizontal, 12)
                        .frame(height: 26)
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .frostedControlGlass(in: Capsule())
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.vertical, 10)
                .padding(.horizontal, 16)
                .frostedCardGlass(in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            } else {
                NotchAIQuotaDrawerView(model: model)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.colorScheme, .dark)
    }
}

struct NotchAIQuotaDrawerView: View {
    @ObservedObject var model: NotchChromeModel

    var body: some View {
        VStack(spacing: 7) {
            HStack(spacing: 7) {
                ForEach(model.aiQuotaSnapshots) { snap in
                    NotchAIQuotaMiniCard(snap: snap, lowThreshold: model.aiQuotaLowThreshold)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .center, spacing: 8) {
                if !model.aiQuotaLastUpdated.isEmpty {
                    Text(model.aiQuotaLastUpdated)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.90))
                        .monospacedDigit()
                        .padding(.horizontal, 9)
                        .frame(height: 22)
                        .frostedCardGlass(in: Capsule())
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
                    .foregroundStyle(.white.opacity(model.aiQuotaRefreshing ? 0.52 : 0.92))
                    .padding(.horizontal, 9)
                    .frame(height: 22)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(model.aiQuotaRefreshing)
                .frostedControlGlass(in: Capsule())

                Button {
                    model.onOpenAIQuotaSettings?()
                } label: {
                    HStack(spacing: 3.5) {
                        Image(systemName: "gearshape")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text("设置")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(.white.opacity(0.92))
                    .padding(.horizontal, 9)
                    .frame(height: 22)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .frostedControlGlass(in: Capsule())
            }
            .padding(.horizontal, 2)
            .frame(height: 24)
        }
    }
}

struct NotchInlineAIQuotaCapsule: View {
    let snapshots: [AIQuotaSnapshot]
    let lowThreshold: Int
    let isActive: Bool
    let action: () -> Void
    @State private var hovering = false

    private var tooltipSummary: String {
        let lines = snapshots.map { "\($0.provider.displayName)：\($0.summaryLine)" }
        return (lines + ["点击\(isActive ? "收起" : "展开")详情"]).joined(separator: "\n")
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                ForEach(Array(snapshots.enumerated()), id: \.element.id) { idx, snap in
                    if idx > 0 {
                        Rectangle()
                            .fill(Color.white.opacity(0.16))
                            .frame(width: 0.5, height: 12)
                    }
                    HStack(spacing: 4) {
                        AIProviderBadgeView(provider: snap.provider, size: 14, cornerRadius: 4)
                        if let primary = snap.primaryWindow, let secondary = snap.secondaryWindow {
                            HStack(spacing: 4) {
                                capsuleMetric(window: primary, provider: snap.provider, barWidth: 20, barOpacity: 1.0, textOpacity: 0.96)
                                capsuleMetric(window: secondary, provider: snap.provider, barWidth: 20, barOpacity: 0.78, textOpacity: 0.84)
                            }
                        } else if let win = snap.primaryWindow ?? snap.secondaryWindow {
                            capsuleMetric(window: win, provider: snap.provider, barWidth: 24, barOpacity: 1.0, textOpacity: 0.96)
                        } else {
                            Capsule()
                                .fill(Color.white.opacity(0.20))
                                .frame(width: 22, height: 3)
                        }
                    }
                    .fixedSize()
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(Color.white.opacity(hovering ? 0.18 : (isActive ? 0.14 : 0)), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(isActive ? 0.44 : (hovering ? 0.34 : 0.14)), lineWidth: 0.75))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .frostedControlGlass(in: Capsule(), tint: isActive ? .white.opacity(0.22) : nil)
        .notchTooltip(tooltipSummary, preferAbove: true)
        .alwaysHover { hovering = $0 }
        .animation(.easeOut(duration: hovering ? 0.04 : 0.08), value: hovering)
    }

    private func capsuleMetric(window: AIQuotaWindow, provider: AIProviderID, barWidth: CGFloat, barOpacity: Double, textOpacity: Double) -> some View {
        let clampedFrac = min(1.0, max(0.0, window.remainingFraction))
        let level = AIQuotaLevel.classify(fraction: clampedFrac, lowThresholdPercent: lowThreshold)
        let isLow = level == .low
        return VStack(alignment: .leading, spacing: 2) {
            Text("\(window.remainingPercent)%")
                .font(.system(size: 9, weight: .bold))
                .monospacedDigit()
                .lineLimit(1)
                .foregroundStyle(isLow ? Color(red: 1.0, green: 0.34, blue: 0.30) : Color.white.opacity(textOpacity))
                .shadow(color: .black.opacity(isLow ? 0.45 : 0.30), radius: 0.8, y: 0.4)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.20))
                    .frame(width: barWidth, height: 3)
                Capsule()
                    .fill(isLow ? Color(red: 1.0, green: 0.38, blue: 0.34) : provider.barTint(darkSurface: true).opacity(barOpacity))
                    .frame(width: max(3, barWidth * clampedFrac), height: 3)
            }
        }
        .fixedSize()
    }
}

private struct NotchAIQuotaMiniCard: View {
    let snap: AIQuotaSnapshot
    let lowThreshold: Int

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let isDual = snap.primaryWindow != nil && snap.secondaryWindow != nil

        VStack(alignment: .leading, spacing: 5) {
            if let primary = snap.primaryWindow, let secondary = snap.secondaryWindow {
                HStack(spacing: 5) {
                    AIProviderBadgeView(provider: snap.provider, size: 16, cornerRadius: 4.5)
                    Text(snap.provider.displayName)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Spacer(minLength: 2)
                }
                .frame(height: 16)

                HStack(alignment: .top, spacing: 8) {
                    dualSplitColumn(window: primary, barOpacity: 1.0)
                    dualSplitColumn(window: secondary, barOpacity: 0.80)
                }
            } else {
                let f = snap.displayFraction
                let pct = snap.displayPercent
                let level = f.map { AIQuotaLevel.classify(fraction: $0, lowThresholdPercent: lowThreshold) } ?? .normal

                HStack(spacing: 5) {
                    AIProviderBadgeView(provider: snap.provider, size: 16, cornerRadius: 4.5)
                    Text(snap.provider.displayName)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    if let pct {
                        Text("\(pct)%")
                            .font(.system(size: 11, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(
                                level == .low
                                    ? Color(red: 1.0, green: 0.34, blue: 0.30)
                                    : .white
                            )
                            .shadow(color: .black.opacity(level == .low ? 0.45 : 0.25), radius: 1.0, y: 0.5)
                    }
                }
                .frame(height: 16)

                if let f {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.16))
                            Capsule()
                                .fill(level == .low ? Color(red: 1.0, green: 0.38, blue: 0.34) : snap.provider.barTint(darkSurface: true))
                                .frame(width: max(3, geo.size.width * min(1.0, max(0.0, f))))
                        }
                    }
                    .frame(height: 4)
                }

                let primaryReset = snap.primaryWindow?.formattedCountdown ?? snap.secondaryWindow?.formattedCountdown
                Text(primaryReset ?? snap.summaryLine)
                    .font(.system(size: 9.5))
                    .monospacedDigit()
                    .foregroundStyle(Color.white.opacity(0.72))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(height: 12, alignment: .leading)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay(shape.strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75))
        .frostedCardGlass(in: shape)
        .notchTooltip(isDual ? "\(snap.provider.displayName)：\(snap.summaryLine)" : "", preferAbove: true)
    }

    private func dualSplitColumn(window: AIQuotaWindow, barOpacity: Double) -> some View {
        let f = min(1.0, max(0.0, window.remainingFraction))
        let level = AIQuotaLevel.classify(fraction: f, lowThresholdPercent: lowThreshold)
        let isLow = level == .low
        let pctColor = isLow ? Color(red: 1.0, green: 0.34, blue: 0.30) : Color.white

        return VStack(alignment: .leading, spacing: 5) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.16))
                    Capsule()
                        .fill(isLow ? Color(red: 1.0, green: 0.38, blue: 0.34) : snap.provider.barTint(darkSurface: true).opacity(barOpacity))
                        .frame(width: max(3, geo.size.width * f))
                }
            }
            .frame(height: 4)

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 3) {
                    Text(window.shortTag)
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.70))
                    Text("\(window.remainingPercent)%")
                        .font(.system(size: 9.5, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(pctColor)
                    if let cd = window.shortCountdown {
                        Text("· \(cd)")
                            .font(.system(size: 9))
                            .monospacedDigit()
                            .foregroundStyle(Color.white.opacity(0.66))
                    }
                }
                .fixedSize()

                HStack(spacing: 3) {
                    Text(window.shortTag)
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.70))
                    Text("\(window.remainingPercent)%")
                        .font(.system(size: 9.5, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(pctColor)
                }
                .fixedSize()
            }
            .frame(height: 12, alignment: .leading)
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
                .foregroundStyle(.white.opacity(0.86))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, 12)
        .frame(height: 28)
        .frostedControlGlass(in: Capsule(), tint: .orange.opacity(0.20), interactive: false)
    }
}

private struct NotchDrawerOptionPill: View {
    let title: String
    let selected: Bool
    var disabled: Bool = false
    let helpText: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(.white.opacity(disabled ? 0.48 : ((selected || hovering) ? 1.0 : 0.84)))
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(
                    Color.white.opacity(disabled ? 0 : (hovering ? (selected ? 0.16 : 0.20) : (selected ? 0.10 : 0))),
                    in: Capsule()
                )
                .overlay(
                    Capsule().strokeBorder(
                        Color.white.opacity(disabled ? 0 : (selected ? 0.42 : (hovering ? 0.34 : 0))),
                        lineWidth: 0.75
                    )
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .frostedControlGlass(in: Capsule(), tint: selected ? .white.opacity(0.22) : nil)
        .notchTooltip(helpText, preferAbove: true)
        .alwaysHover { hovering = $0 }
        .animation(.easeOut(duration: hovering ? 0.04 : 0.08), value: hovering)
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
                    .foregroundStyle(isOn ? Color.white : Color.white.opacity(0.62))
                Text(title)
                    .font(.system(size: 11.5, weight: isOn ? .semibold : .medium))
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(.white.opacity((isOn || hovering) ? 1.0 : 0.78))
            .padding(.horizontal, 9)
            .frame(height: 26)
            .background(Color.white.opacity(hovering ? 0.20 : (isOn ? 0.08 : 0)), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(isOn ? 0.36 : (hovering ? 0.30 : 0)), lineWidth: 0.75))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .frostedControlGlass(in: Capsule(), tint: isOn ? .white.opacity(0.18) : nil)
        .notchTooltip(helpText, preferAbove: true)
        .alwaysHover { hovering = $0 }
        .animation(.easeOut(duration: hovering ? 0.04 : 0.08), value: hovering)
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
                .frame(height: 26)
                .background(Color.accentColor.opacity(hovering ? 0.92 : 0.80), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(hovering ? 0.52 : 0.34), lineWidth: 0.75))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .frostedControlGlass(in: Capsule(), tint: Color.accentColor.opacity(0.65))
        .alwaysHover { hovering = $0 }
        .animation(.easeOut(duration: hovering ? 0.04 : 0.08), value: hovering)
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
        .frostedControlGlass(in: Capsule())
        .notchTooltip("更多操作", preferAbove: true)
        .alwaysHover { hovering = $0 }
        .animation(.easeOut(duration: hovering ? 0.04 : 0.08), value: hovering)
    }
}

private struct NotchGlassActionPill: View {
    let action: FileProcessAction
    var isActive: Bool = false
    var horizontalPadding: CGFloat = 12
    let onTap: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 4.5) {
                Image(systemName: action.symbol)
                    .font(.system(size: 11, weight: .medium))
                Text(action.title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(.white)
            .padding(.horizontal, horizontalPadding)
            .frame(height: 30)
            .background(Color.white.opacity(hovering ? 0.22 : (isActive ? 0.14 : 0)), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(isActive ? 0.44 : (hovering ? 0.36 : 0)), lineWidth: 0.75))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .frostedControlGlass(in: Capsule(), tint: isActive ? .white.opacity(0.24) : nil)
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
                    if isError {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Color.orange)
                    }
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
        .background(isError ? Color.orange.opacity(0.26) : .clear, in: Capsule())
        .overlay(Capsule().strokeBorder(isError ? Color.orange.opacity(0.55) : .clear, lineWidth: 0.75))
        .clipShape(Capsule())
        .frostedControlGlass(in: Capsule(), tint: isError ? .orange.opacity(0.45) : nil, interactive: false)
    }
}
