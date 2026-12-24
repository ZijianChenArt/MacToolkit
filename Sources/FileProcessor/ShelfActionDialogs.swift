import AppKit
import SwiftUI

@MainActor
final class ShelfDialogPresenter {
    static let shared = ShelfDialogPresenter()
    private var activeWindow: NSWindow?
    private var closeObserver: NSObjectProtocol?
    private var onCloseCallback: (() -> Void)?

    private init() {}

    func present<V: View>(title: String, size: NSSize, onClose: (() -> Void)? = nil, @ViewBuilder content: () -> V) {
        dismiss()
        onCloseCallback = onClose
        let host = NSHostingController(rootView: content())
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.title = title
        panel.titlebarAppearsTransparent = true
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.contentViewController = host
        panel.center()
        panel.isReleasedWhenClosed = false
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: panel,
            queue: .main
        ) { [weak self, weak panel] _ in
            MainActor.assumeIsolated {
                guard let panel else { return }
                self?.handleClosed(panel)
            }
        }
        activeWindow = panel
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    func dismiss() {
        if let closeObserver {
            NotificationCenter.default.removeObserver(closeObserver)
            self.closeObserver = nil
        }
        let win = activeWindow
        activeWindow = nil
        let cb = onCloseCallback
        onCloseCallback = nil
        win?.close()
        cb?()
    }

    private func handleClosed(_ window: NSWindow) {
        guard activeWindow === window else { return }
        if let closeObserver {
            NotificationCenter.default.removeObserver(closeObserver)
            self.closeObserver = nil
        }
        activeWindow = nil
        let cb = onCloseCallback
        onCloseCallback = nil
        cb?()
    }
}

struct ImageConvertDialogView: View {
    let count: Int
    let onConfirm: (ImageConvertOptions) -> Void
    let onCancel: () -> Void

    @State private var format: ImageOutputFormat = .jpeg
    @State private var quality: Double = 0.82
    @State private var limitWidth: Bool = false
    @State private var maxWidthText: String = "1920"

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("转换与压缩（\(count) 张图片）")
                .font(.system(size: 15, weight: .semibold))

            HStack {
                Text("目标格式")
                Spacer()
                Picker("目标格式", selection: $format) {
                    ForEach(ImageOutputFormat.allCases) { item in
                        Text(item.displayName).tag(item)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 210)
            }

            if format.supportsQuality {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("压缩质量")
                        Spacer()
                        Text("\(Int(quality * 100))%")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(Color.detailLabel)
                    }
                    Slider(value: $quality, in: 0.2...1.0, step: 0.02)
                }
            }

            if format == .webp && !ImageProcessor.supportsNativeWebPEncode && MediaProcessor.resolveFFmpegPath() == nil {
                Text("导出 WebP 需安装 ffmpeg，当前未检测到；建议改选 HEIC / JPG / PNG。")
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Toggle("限制最大宽度（px）", isOn: $limitWidth)
                Spacer()
                TextField("1920", text: $maxWidthText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 84)
                    .disabled(!limitWidth)
            }

            Text("结果将保存至缓存目录，不修改原文件。")
                .font(.system(size: 11))
                .foregroundStyle(Color.detailLabel)

            HStack {
                Spacer()
                Button("取消") { onCancel() }
                Button("开始处理") {
                    let parsed = Int(maxWidthText.trimmingCharacters(in: .whitespaces))
                    let maxW = (limitWidth && (parsed ?? 0) > 0) ? parsed : nil
                    onConfirm(ImageConvertOptions(format: format, quality: quality, maxWidth: maxW))
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 340)
        .toolkitGlass(radius: 16)
    }
}

struct BatchRenameDialogView: View {
    let count: Int
    let onConfirm: (BatchRenameOptions) -> Void
    let onCancel: () -> Void

    @State private var prefix = ""
    @State private var suffix = ""
    @State private var findText = ""
    @State private var replaceText = ""
    @State private var useNumbering = false
    @State private var startNumber = 1

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("批量重命名（\(count) 项）")
                .font(.system(size: 15, weight: .semibold))

            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Text("前缀").foregroundStyle(Color.detailLabel)
                    TextField("可选", text: $prefix).textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("后缀").foregroundStyle(Color.detailLabel)
                    TextField("可选", text: $suffix).textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("查找").foregroundStyle(Color.detailLabel)
                    TextField("要替换的文字", text: $findText).textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("替换为").foregroundStyle(Color.detailLabel)
                    TextField("替换结果", text: $replaceText).textFieldStyle(.roundedBorder)
                }
            }

            HStack {
                Toggle("追加序号重排", isOn: $useNumbering)
                Spacer()
                if useNumbering {
                    Stepper("起始：\(startNumber)", value: $startNumber, in: 0...999)
                }
            }

            Text("重命名副本将输出到暂存缓存，不覆盖原文件。")
                .font(.system(size: 11))
                .foregroundStyle(Color.detailLabel)

            HStack {
                Spacer()
                Button("取消") { onCancel() }
                Button("生成副本") {
                    onConfirm(BatchRenameOptions(
                        prefix: prefix,
                        suffix: suffix,
                        findText: findText,
                        replaceText: replaceText,
                        useSequentialNumber: useNumbering,
                        startNumber: startNumber
                    ))
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 350)
        .toolkitGlass(radius: 16)
    }
}

struct AudioExtractDialogView: View {
    let onConfirm: (AudioOutputFormat) -> Void
    let onCancel: () -> Void
    @State private var format: AudioOutputFormat = .mp3

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("提取音频格式")
                .font(.system(size: 15, weight: .semibold))
            Picker("格式", selection: $format) {
                ForEach(AudioOutputFormat.allCases) { item in
                    Text(item.displayName).tag(item)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            HStack {
                Spacer()
                Button("取消") { onCancel() }
                Button("提取") { onConfirm(format) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 280)
        .toolkitGlass(radius: 16)
    }
}

struct LANShareDialogView: View {
    @ObservedObject var server: LANShareServer
    let onClose: () -> Void
    @State private var copied = false

    var body: some View {
        VStack(spacing: 12) {
            Text("局域网扫码传手机")
                .font(.system(size: 15, weight: .semibold))
            Text(server.fileName)
                .font(.system(size: 12))
                .foregroundStyle(Color.detailLabel)
                .lineLimit(1)
                .truncationMode(.middle)

            if let error = server.errorMessage {
                Text(error)
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
                    .multilineTextAlignment(.center)
                    .padding(.vertical, 12)
            } else if let qr = server.qrImage, let url = server.shareURL {
                Image(nsImage: qr)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 196, height: 196)
                    .padding(10)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
                Text(url)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Color.detailLabel)
                    .textSelection(.enabled)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                Text("请确保手机与本机在同一 Wi-Fi 下。关闭窗口后自动停止服务。")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.detailLabel)
                    .multilineTextAlignment(.center)
            } else {
                ProgressView("正在启动局域网服务…")
                    .padding(.vertical, 24)
            }

            HStack {
                if let url = server.shareURL {
                    Button(copied ? "已复制链接" : "复制链接") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(url, forType: .string)
                        copied = true
                    }
                }
                Spacer()
                Button("关闭并释放端口") { onClose() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(18)
        .frame(width: 310)
        .toolkitGlass(radius: 16)
    }
}
