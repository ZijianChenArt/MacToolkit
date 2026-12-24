import AppKit
import Combine
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

@MainActor
final class FileProcessorCoordinator: ObservableObject {
    @Published private(set) var isBusy = false
    @Published private(set) var progress: Double? = nil
    @Published private(set) var statusMessage: String? = nil
    @Published private(set) var isError = false
    @Published private(set) var lastProcessedURLs: [URL] = []

    var onOutputsReady: (([URL]) -> Void)?
    var onPinImage: ((URL) -> Void)?
    private var clearStatusWork: DispatchWorkItem?
    private var cleanupTimer: Timer?
    private var activeTask: Task<Void, Never>?

    init() {
        FileProcessorCache.cleanupExpired()
        cleanupTimer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in
            FileProcessorCache.cleanupExpired()
        }
    }

    func stop() {
        activeTask?.cancel()
        activeTask = nil
        cleanupTimer?.invalidate()
        cleanupTimer = nil
        clearStatusWork?.cancel()
        clearStatusWork = nil
        LANShareServer.shared.stop()
        FileProcessorCache.cleanupOnExit()
    }

    func copyLastResult() {
        guard !lastProcessedURLs.isEmpty else { return }
        FileProcessorCache.copyToPasteboard(lastProcessedURLs)
        showTransientStatus("已复制到剪贴板", error: false)
    }

    func perform(action: FileProcessAction, urls: [URL]) {
        guard !urls.isEmpty else { return }
        if action == .pinImage {
            if let first = urls.first {
                onPinImage?(first)
            }
            return
        }
        if action == .lanQRShare {
            startLANShare(urls: urls)
            return
        }
        if isBusy {
            showTransientStatus("正在处理上一个任务，请稍候", error: true)
            return
        }

        switch action {
        case .convertCompress:
            ShelfDialogPresenter.shared.present(title: "转换与压缩", size: NSSize(width: 340, height: 260)) {
                ImageConvertDialogView(count: urls.count) { [weak self] options in
                    ShelfDialogPresenter.shared.dismiss()
                    self?.runTask(label: "正在转换图片…") {
                        try await ImageProcessor.convertAndCompress(urls: urls, options: options)
                    }
                } onCancel: {
                    ShelfDialogPresenter.shared.dismiss()
                }
            }

        case .stripEXIF:
            runTask(label: "正在抹除 EXIF 元数据…") {
                try await ImageProcessor.stripEXIF(urls: urls)
            }

        case .removeBackground:
            guard let first = urls.first else { return }
            runTask(label: "正在本地抠图…") {
                [try await ImageProcessor.removeBackground(url: first)]
            }

        case .imagesToPDF:
            runTask(label: "正在合并图片为 PDF…") {
                [try await ImageProcessor.mergeImagesToPDF(urls: urls)]
            }

        case .stitchVertical:
            runTask(label: "正在纵向拼接长图…") {
                [try await ImageProcessor.stitchVertically(urls: urls)]
            }

        case .mergePDF:
            runTask(label: "正在合并 PDF…") {
                [try await PDFProcessor.mergePDFs(urls: urls)]
            }

        case .splitPDFToImages:
            guard let first = urls.first else { return }
            runTask(label: "正在拆分 PDF 页面…") {
                try await PDFProcessor.splitPDFToImages(url: first)
            }

        case .compressVideo:
            guard let first = urls.first else { return }
            runMediaTask(label: "正在硬件压缩视频…") { report in
                try await MediaProcessor.compressVideo(url: first, progress: report)
            }

        case .videoToGIF:
            guard let first = urls.first else { return }
            runMediaTask(label: "正在转换 GIF…") { report in
                try await MediaProcessor.videoToGIF(url: first, progress: report)
            }

        case .extractAudio:
            guard let first = urls.first else { return }
            ShelfDialogPresenter.shared.present(title: "提取音频", size: NSSize(width: 280, height: 150)) {
                AudioExtractDialogView { [weak self] format in
                    ShelfDialogPresenter.shared.dismiss()
                    self?.runMediaTask(label: "正在提取 \(format.displayName) 音频…") { report in
                        try await MediaProcessor.extractAudio(url: first, format: format, progress: report)
                    }
                } onCancel: {
                    ShelfDialogPresenter.shared.dismiss()
                }
            }

        case .muteVideo:
            guard let first = urls.first else { return }
            runMediaTask(label: "正在去除视频声音…") { report in
                try await MediaProcessor.muteVideo(url: first, progress: report)
            }

        case .cleanZip:
            runTask(label: "正在干净打包 ZIP…") {
                [try await GeneralFileProcessor.cleanZip(urls: urls)]
            }

        case .batchRename:
            ShelfDialogPresenter.shared.present(title: "批量重命名", size: NSSize(width: 350, height: 290)) {
                BatchRenameDialogView(count: urls.count) { [weak self] options in
                    ShelfDialogPresenter.shared.dismiss()
                    self?.runTask(label: "正在生成重命名副本…") {
                        try await GeneralFileProcessor.batchRename(urls: urls, options: options)
                    }
                } onCancel: {
                    ShelfDialogPresenter.shared.dismiss()
                }
            }

        case .pinImage, .lanQRShare:
            break
        }
    }

    private func startLANShare(urls: [URL]) {
        if urls.count == 1, let first = urls.first, !first.hasDirectoryPath {
            presentLANShareWindow(serving: first)
            return
        }
        if isBusy {
            showTransientStatus("正在处理上一个任务，请稍候", error: true)
            return
        }
        runTask(label: "正在打包以供扫码传输…") {
            let zip = try await GeneralFileProcessor.cleanZip(urls: urls)
            return [zip]
        } onSuccess: { [weak self] outputs in
            if let zip = outputs.first {
                self?.presentLANShareWindow(serving: zip)
            }
        }
    }

    private func presentLANShareWindow(serving fileURL: URL) {
        LANShareServer.shared.start(serving: fileURL)
        ShelfDialogPresenter.shared.present(
            title: "局域网扫码传手机",
            size: NSSize(width: 310, height: 390),
            onClose: {
                LANShareServer.shared.stop()
            }
        ) {
            LANShareDialogView(server: LANShareServer.shared) {
                ShelfDialogPresenter.shared.dismiss()
            }
        }
    }

    private func runTask(
        label: String,
        work: @escaping @Sendable () async throws -> [URL],
        onSuccess: (([URL]) -> Void)? = nil
    ) {
        clearStatusWork?.cancel()
        isBusy = true
        isError = false
        progress = nil
        statusMessage = label
        activeTask = Task { [weak self] in
            do {
                let outputs = try await work()
                guard let self else { return }
                self.activeTask = nil
                self.isBusy = false
                self.progress = nil
                self.lastProcessedURLs = outputs
                self.onOutputsReady?(outputs)
                self.showTransientStatus("处理完成（\(outputs.count) 项）", error: false)
                onSuccess?(outputs)
            } catch is CancellationError {
                guard let self else { return }
                self.activeTask = nil
                self.isBusy = false
                self.progress = nil
                self.statusMessage = nil
                self.isError = false
            } catch {
                guard let self else { return }
                self.activeTask = nil
                self.isBusy = false
                self.progress = nil
                self.showTransientStatus(error.localizedDescription, error: true, duration: 5.5)
            }
        }
    }

    private func runMediaTask(
        label: String,
        work: @escaping @Sendable (@escaping @Sendable (Double) -> Void) async throws -> URL
    ) {
        clearStatusWork?.cancel()
        isBusy = true
        isError = false
        progress = 0.0
        statusMessage = label
        let onProgress: @Sendable (Double) -> Void = { [weak self] value in
            Task { @MainActor in
                guard let self, self.isBusy else { return }
                self.progress = value
                let pct = Int((value * 100).rounded())
                self.statusMessage = "\(label) \(pct)%"
            }
        }
        activeTask = Task { [weak self] in
            do {
                let output = try await work(onProgress)
                guard let self else { return }
                self.activeTask = nil
                self.isBusy = false
                self.progress = nil
                self.lastProcessedURLs = [output]
                self.onOutputsReady?([output])
                self.showTransientStatus("处理完成：\(output.lastPathComponent)", error: false)
            } catch is CancellationError {
                guard let self else { return }
                self.activeTask = nil
                self.isBusy = false
                self.progress = nil
                self.statusMessage = nil
                self.isError = false
            } catch {
                guard let self else { return }
                self.activeTask = nil
                self.isBusy = false
                self.progress = nil
                self.showTransientStatus(error.localizedDescription, error: true, duration: 6.0)
            }
        }
    }

    private func showTransientStatus(_ message: String, error: Bool, duration: TimeInterval = 3.5) {
        clearStatusWork?.cancel()
        statusMessage = message
        isError = error
        let item = DispatchWorkItem { [weak self] in
            self?.statusMessage = nil
            self?.isError = false
        }
        clearStatusWork = item
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: item)
    }

    static func selfTest() -> Bool {
        // 1. Cache path isolation & filename sanitization
        guard FileProcessorCache.processedDirectory.path.hasSuffix("MacToolkit/Processed") else { return false }
        let dirty = "..hidden/name:with\r\nlines" + String(repeating: "a", count: 250)
        let clean = FileProcessorCache.sanitizeBaseName(dirty)
        guard !clean.hasPrefix("."), !clean.contains("/"), !clean.contains(":"),
              !clean.contains("\r"), !clean.contains("\n"), clean.count <= 180,
              FileProcessorCache.sanitizeBaseName("...") == "file" else {
            return false
        }

        // 2. Type detection & action routing (including cloud paths)
        let png = URL(fileURLWithPath: "/tmp/sample.png")
        let jpg = URL(fileURLWithPath: "/tmp/sample.jpg")
        let pdf1 = URL(fileURLWithPath: "/tmp/a.pdf")
        let pdf2 = URL(fileURLWithPath: "/tmp/b.pdf")
        let mp4 = URL(fileURLWithPath: "/tmp/clip.mp4")
        let txt = URL(fileURLWithPath: "/tmp/note.txt")
        let cloudImg = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Mobile Documents/com~apple~CloudDocs/test.png")

        guard FileTypeDetector.category(for: [png]) == .singleImage,
              FileTypeDetector.category(for: [cloudImg]) == .singleImage,
              FileTypeDetector.category(for: [png, jpg]) == .multiImage,
              FileTypeDetector.category(for: [pdf1]) == .singlePDF,
              FileTypeDetector.category(for: [pdf1, pdf2]) == .multiPDF,
              FileTypeDetector.category(for: [mp4]) == .video,
              FileTypeDetector.category(for: [txt]) == .general else {
            return false
        }
        guard FileTypeDetector.actions(for: [png]).contains(.removeBackground),
              FileTypeDetector.actions(for: [png]).contains(.pinImage),
              FileTypeDetector.actions(for: [png, jpg]).contains(.stitchVertical),
              FileTypeDetector.actions(for: [png, jpg]).contains(.lanQRShare),
              FileTypeDetector.actions(for: [pdf1, pdf2]).contains(.mergePDF),
              FileTypeDetector.actions(for: [mp4]).contains(.compressVideo) else {
            return false
        }

        // 3. Timestamp parsing & QR generation
        guard MediaProcessor.parseTimestamp(after: "time=", in: "frame=12 time=00:01:23.50 bitrate=100k") == 83.5,
              MediaProcessor.parseTimestamp(after: "Duration: ", in: "  Duration: 00:02:00.00, start: 0.0") == 120.0,
              LANShareServer.generateQRCode(for: "lan-share-test-payload") != nil else {
            return false
        }

        // 4. LAN HTTP request parser & Content-Disposition sanitization
        guard let getReq = LANShareServer.parseHTTPRequestLine(Data("GET /hello%20world.png?dl=1 HTTP/1.1\r\nHost: x\r\n\r\n".utf8)),
              getReq.method == "GET", getReq.path == "/hello%20world.png",
              let headReq = LANShareServer.parseHTTPRequestLine(Data("HEAD / HTTP/1.1\r\n\r\n".utf8)),
              headReq.method == "HEAD", headReq.path == "/",
              let favReq = LANShareServer.parseHTTPRequestLine(Data("GET /favicon.ico HTTP/1.1\r\n\r\n".utf8)),
              favReq.path == "/favicon.ico" else {
            return false
        }
        let cd = LANShareServer.contentDispositionHeader(for: "中文\"test\r\n.png")
        guard !cd.contains("\r"), !cd.contains("\n"), cd.contains("filename*=UTF-8''") else {
            return false
        }

        // 5. Synthetic Image & PDF round-trip tests in temp directory
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mactoolkit_fp_test_\(UUID().uuidString)", isDirectory: true)
        guard (try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)) != nil else {
            return false
        }
        defer { try? FileManager.default.removeItem(at: tempDir) }

        func makeSyntheticPNG(url: URL, width: Int, height: Int, color: NSColor) -> Bool {
            guard let ctx = CGContext(
                data: nil, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            ctx.setFillColor(color.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            guard let cg = ctx.makeImage(),
                  let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
                return false
            }
            CGImageDestinationAddImage(dest, cg, nil)
            return CGImageDestinationFinalize(dest)
        }

        func imagePixelSize(at url: URL) -> (Int, Int)? {
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
                  let w = props[kCGImagePropertyPixelWidth] as? Int,
                  let h = props[kCGImagePropertyPixelHeight] as? Int else {
                return nil
            }
            return (w, h)
        }

        let srcA = tempDir.appendingPathComponent("a.png")
        let srcB = tempDir.appendingPathComponent("b.png")
        guard makeSyntheticPNG(url: srcA, width: 100, height: 60, color: .red),
              makeSyntheticPNG(url: srcB, width: 100, height: 60, color: .blue) else {
            return false
        }

        // Convert PNG -> JPG & HEIC
        let outJPG = tempDir.appendingPathComponent("out.jpg")
        let outHEIC = tempDir.appendingPathComponent("out.heic")
        do {
            _ = try ImageProcessor.convertSingleSync(url: srcA, options: ImageConvertOptions(format: .jpeg, quality: 0.85), outputURL: outJPG)
            _ = try ImageProcessor.convertSingleSync(url: srcA, options: ImageConvertOptions(format: .heic, quality: 0.85), outputURL: outHEIC)
            guard let jpgSize = imagePixelSize(at: outJPG), jpgSize == (100, 60),
                  let heicSize = imagePixelSize(at: outHEIC), heicSize == (100, 60) else {
                return false
            }

            // Strip EXIF on JPG, PNG, and HEIC
            let stripped = try ImageProcessor.stripEXIFSync(urls: [outJPG, srcA, outHEIC], outputDirectory: tempDir)
            guard stripped.count == 3,
                  stripped.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) else {
                return false
            }
            if let metaJPG = CGImageSourceCreateWithURL(stripped[0] as CFURL, nil),
               let props = CGImageSourceCopyPropertiesAtIndex(metaJPG, 0, nil) as? [CFString: Any],
               props[kCGImagePropertyGPSDictionary] != nil {
                return false
            }

            // Vertical stitch 2x (100x60) -> (100x120)
            let stitchedURL = tempDir.appendingPathComponent("stitched.png")
            _ = try ImageProcessor.stitchVerticallySync(urls: [srcA, srcB], outputURL: stitchedURL)
            guard let stitchedSize = imagePixelSize(at: stitchedURL), stitchedSize == (100, 120) else {
                return false
            }

            // Rotated PDF page (200x100 rotated 90° at scale 2.0 -> 200x400)
            let pdfURL = tempDir.appendingPathComponent("rotated.pdf")
            let doc = PDFDocument()
            let nsImg = NSImage(size: NSSize(width: 200, height: 100), flipped: false) { rect in
                NSColor.red.setFill()
                rect.fill()
                return true
            }
            guard let page = PDFPage(image: nsImg) else { return false }
            page.rotation = 90
            doc.insert(page, at: 0)
            guard doc.write(to: pdfURL) else { return false }
            let splitPages = try PDFProcessor.splitPDFToImagesSync(url: pdfURL, scale: 2.0, outputDirectory: tempDir)
            guard splitPages.count == 1, let pageSize = imagePixelSize(at: splitPages[0]), pageSize == (200, 400) else {
                return false
            }
        } catch {
            return false
        }

        return true
    }
}
