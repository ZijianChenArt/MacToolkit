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
    private var ownsCache = false
    private var activeTask: Task<Void, Never>?
    private var activeTaskID: UInt64 = 0

    var cacheInUse: () -> Bool = { false }
    @Published private(set) var isCleaningCache = false
    var canCleanCache: Bool { !isBusy && !isCleaningCache && !cacheInUse() }

    // Only the running app owns cache maintenance. UI probes and test controllers
    // must never purge the running app's files or keep a scheduled timer alive.
    func startCacheMaintenance() {
        guard cleanupTimer == nil else { return }
        ownsCache = true
        cleanCache(expiredOnly: true)
        let timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                self.cleanCache(expiredOnly: true)
            }
        }
        timer.tolerance = 120
        cleanupTimer = timer
    }

    func pauseCacheMaintenance() {
        cleanupTimer?.invalidate()
        cleanupTimer = nil
    }

    func cleanCache(expiredOnly: Bool, completion: (() -> Void)? = nil) {
        guard canCleanCache else { return }
        let cutoff = Date().addingTimeInterval(expiredOnly ? -FileProcessorCache.maxAgeSeconds : 0)
        isCleaningCache = true
        if !expiredOnly {
            lastProcessedURLs = []
            clearStatusWork?.cancel()
            statusMessage = nil
        }
        Task { [weak self] in
            await Task.detached(priority: .utility) {
                FileProcessorCache.cleanup(olderThan: cutoff)
            }.value
            self?.isCleaningCache = false
            completion?()
        }
    }

    func stop() {
        activeTaskID &+= 1
        activeTask?.cancel()
        activeTask = nil
        isBusy = false
        progress = nil
        pauseCacheMaintenance()
        clearStatusWork?.cancel()
        clearStatusWork = nil
        LANShareServer.shared.stop()
        if ownsCache { FileProcessorCache.cleanupOnExit(); ownsCache = false }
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
        if isBusy {
            showTransientStatus("正在处理上一个任务，请稍候", error: true)
            return
        }

        switch action {
        case .removeBackground:
            guard let first = urls.first else { return }
            runTask(label: "正在本地抠图…", inputs: [first]) {
                [try await ImageProcessor.removeBackground(url: first)]
            }

        case .mergePDF:
            runTask(label: "正在合并 PDF…", inputs: urls) {
                [try await PDFProcessor.mergePDFs(urls: urls)]
            }

        case .splitPDFToImages:
            guard let first = urls.first else { return }
            runTask(label: "正在转为图片…", inputs: [first]) {
                try await PDFProcessor.splitPDFToImages(url: first)
            }

        case .cleanZip:
            runTask(label: "正在打包 ZIP…", inputs: urls, showSizeDelta: true) {
                [try await GeneralFileProcessor.cleanZip(urls: urls)]
            }

        case .convertFormat, .compressSize, .pinImage, .makeGroup, .addToGroup, .showPins, .collectPins:
            break
        }
    }

    func convertImages(urls: [URL], to target: ImageFormatTarget) {
        guard !urls.isEmpty else { return }
        if isBusy {
            showTransientStatus("正在处理上一个任务，请稍候", error: true)
            return
        }
        if target == .pdf {
            runTask(label: "正在转为 PDF…", inputs: urls) {
                [try await ImageProcessor.mergeImagesToPDF(urls: urls)]
            }
            return
        }
        guard let outputFormat = target.imageOutputFormat else { return }
        let options = ImageConvertOptions(format: outputFormat, quality: 0.90, maxWidth: nil, stripMetadata: false)
        runTask(label: "正在转为 \(target.displayName)…", inputs: urls, showSizeDelta: true) {
            try await ImageProcessor.convertAndCompress(urls: urls, options: options)
        }
    }

    func compressImages(urls: [URL], preset: ImageCompressPreset, maxWidth: ImageMaxWidthPreset, stripEXIF: Bool) {
        guard !urls.isEmpty else { return }
        if isBusy {
            showTransientStatus("正在处理上一个任务，请稍候", error: true)
            return
        }
        runTask(label: "正在压缩图片…", inputs: urls, showSizeDelta: true, skipLarger: true) {
            try await ImageProcessor.compressImages(urls: urls, preset: preset, maxWidth: maxWidth, stripEXIF: stripEXIF)
        }
    }

    func convertVideos(urls: [URL], to target: VideoFormatTarget) {
        guard !urls.isEmpty else { return }
        if isBusy {
            showTransientStatus("正在处理上一个任务，请稍候", error: true)
            return
        }
        switch target {
        case .mp4:
            runMediaBatchTask(label: "正在转为 MP4…", inputs: urls, showSizeDelta: true) { url, report in
                try await MediaProcessor.convertToMP4(url: url, progress: report)
            }
        case .gif:
            runMediaBatchTask(label: "正在转为 GIF…", inputs: urls, showSizeDelta: true) { url, report in
                try await MediaProcessor.videoToGIF(url: url, progress: report)
            }
        case .mp3:
            runMediaBatchTask(label: "正在提取 MP3…", inputs: urls, showSizeDelta: false) { url, report in
                try await MediaProcessor.extractAudio(url: url, format: .mp3, progress: report)
            }
        case .wav:
            runMediaBatchTask(label: "正在提取 WAV…", inputs: urls, showSizeDelta: false) { url, report in
                try await MediaProcessor.extractAudio(url: url, format: .wav, progress: report)
            }
        }
    }

    func compressVideos(urls: [URL], preset: VideoCompressPreset, mute: Bool) {
        guard !urls.isEmpty else { return }
        if isBusy {
            showTransientStatus("正在处理上一个任务，请稍候", error: true)
            return
        }
        runMediaBatchTask(label: "正在压缩视频…", inputs: urls, showSizeDelta: true) { url, report in
            try await MediaProcessor.compressVideo(url: url, preset: preset, mute: mute, progress: report)
        }
    }

    func convertAudios(urls: [URL], to format: AudioOutputFormat) {
        guard !urls.isEmpty else { return }
        if isBusy {
            showTransientStatus("正在处理上一个任务，请稍候", error: true)
            return
        }
        runMediaBatchTask(label: "正在转为 \(format.displayName)…", inputs: urls, showSizeDelta: false) { url, report in
            try await MediaProcessor.extractAudio(url: url, format: format, progress: report)
        }
    }

    func createArchive(urls: [URL], format: ArchiveFormat) {
        guard !urls.isEmpty else { return }
        if isBusy {
            showTransientStatus("正在处理上一个任务，请稍候", error: true)
            return
        }
        runTask(label: "正在打包 \(format.displayName)…", inputs: urls, showSizeDelta: true) {
            [try await GeneralFileProcessor.createArchive(urls: urls, format: format)]
        }
    }

    private func runTask(
        label: String,
        inputs: [URL],
        showSizeDelta: Bool = false,
        skipLarger: Bool = false,
        work: @escaping @Sendable () async throws -> [URL],
        onSuccess: (([URL]) -> Void)? = nil
    ) {
        clearStatusWork?.cancel()
        activeTaskID &+= 1
        let taskID = activeTaskID
        isBusy = true
        isError = false
        progress = nil
        statusMessage = label
        activeTask = Task { [weak self] in
            do {
                let outputs = try await work()
                guard let self, self.activeTaskID == taskID, !Task.isCancelled else {
                    FileProcessorCache.discardOutputs(outputs)
                    return
                }
                self.activeTask = nil
                self.isBusy = false
                self.progress = nil
                self.lastProcessedURLs = outputs
                if !outputs.isEmpty { self.onOutputsReady?(outputs) }
                let summary: String
                if skipLarger && outputs.isEmpty {
                    summary = "图片未变小，可换档或调整尺寸重试"
                } else if skipLarger && outputs.count < inputs.count {
                    summary = "压缩完成 \(outputs.count) 项，跳过 \(inputs.count - outputs.count) 项未变小的图片"
                } else if showSizeDelta, let delta = await Self.formatByteDeltaAsync(inputs: inputs, outputs: outputs) {
                    summary = "完成 · \(delta)"
                } else {
                    summary = "处理完成（\(outputs.count) 项）"
                }
                guard self.activeTaskID == taskID else { return }
                self.showTransientStatus(summary, error: false)
                onSuccess?(outputs)
            } catch is CancellationError {
                guard let self, self.activeTaskID == taskID else { return }
                self.activeTask = nil
                self.isBusy = false
                self.progress = nil
                self.statusMessage = nil
                self.isError = false
            } catch {
                guard let self, self.activeTaskID == taskID else { return }
                self.activeTask = nil
                self.isBusy = false
                self.progress = nil
                self.showTransientStatus(error.localizedDescription, error: true, duration: 5.5)
            }
        }
    }

    private func runMediaBatchTask(
        label: String,
        inputs: [URL],
        showSizeDelta: Bool = false,
        work: @escaping @Sendable (URL, @escaping @Sendable (Double) -> Void) async throws -> URL
    ) {
        guard !inputs.isEmpty else { return }
        clearStatusWork?.cancel()
        activeTaskID &+= 1
        let taskID = activeTaskID
        isBusy = true
        isError = false
        progress = 0.0
        statusMessage = label
        final class ProgressGate: @unchecked Sendable {
            private let lock = NSLock()
            private var lastPct = -1
            func shouldReport(_ pct: Int) -> Bool {
                lock.lock()
                defer { lock.unlock() }
                if pct <= lastPct { return false }
                lastPct = pct
                return true
            }
        }
        let gate = ProgressGate()
        let total = inputs.count
        activeTask = Task { [weak self] in
            var outputs: [URL] = []
            do {
                for (index, input) in inputs.enumerated() {
                    try Task.checkCancellation()
                    let onProgress: @Sendable (Double) -> Void = { [weak self] value in
                        guard value.isFinite else { return }
                        let combined = (Double(index) + min(1.0, max(0.0, value))) / Double(total)
                        let pct = Int((combined * 100).rounded())
                        guard gate.shouldReport(pct) else { return }
                        Task { @MainActor in
                            guard let self, self.activeTaskID == taskID, self.isBusy else { return }
                            guard combined >= (self.progress ?? 0) else { return }
                            self.progress = combined
                            if total > 1 {
                                self.statusMessage = "\(label) (\(index + 1)/\(total)) \(pct)%"
                            } else {
                                self.statusMessage = "\(label) \(pct)%"
                            }
                        }
                    }
                    let output = try await work(input, onProgress)
                    outputs.append(output)
                }
                try Task.checkCancellation()
                guard let self, self.activeTaskID == taskID else {
                    FileProcessorCache.discardOutputs(outputs)
                    return
                }
                self.activeTask = nil
                self.isBusy = false
                self.progress = nil
                self.lastProcessedURLs = outputs
                if !outputs.isEmpty { self.onOutputsReady?(outputs) }
                let summary: String
                if showSizeDelta, let delta = await Self.formatByteDeltaAsync(inputs: inputs, outputs: outputs) {
                    summary = "完成 · \(delta)"
                } else if outputs.count == 1, let first = outputs.first {
                    summary = "完成：\(first.lastPathComponent)"
                } else {
                    summary = "处理完成（\(outputs.count) 项）"
                }
                guard self.activeTaskID == taskID else { return }
                self.showTransientStatus(summary, error: false)
            } catch is CancellationError {
                FileProcessorCache.discardOutputs(outputs)
                guard let self, self.activeTaskID == taskID else { return }
                self.activeTask = nil
                self.isBusy = false
                self.progress = nil
                self.statusMessage = nil
                self.isError = false
            } catch {
                FileProcessorCache.discardOutputs(outputs)
                guard let self, self.activeTaskID == taskID else { return }
                self.activeTask = nil
                self.isBusy = false
                self.progress = nil
                self.showTransientStatus(error.localizedDescription, error: true, duration: 6.0)
            }
        }
    }

    nonisolated private static func totalFileBytes(_ urls: [URL]) -> Int64? {
        var total: Int64 = 0
        for url in urls {
            if url.hasDirectoryPath { return nil }
            guard !ShelfFile.usesPathOnly(url) else { continue }
            total += Int64(CodecTools.bytes(url))
        }
        return total
    }

    nonisolated private static func formatByteDeltaAsync(inputs: [URL], outputs: [URL]) async -> String? {
        await Task.detached(priority: .utility) {
            guard let before = totalFileBytes(inputs),
                  let after = totalFileBytes(outputs),
                  before > 0, after > 0 else { return nil }
            let bStr = ByteCountFormatter.string(fromByteCount: before, countStyle: .file)
            let aStr = ByteCountFormatter.string(fromByteCount: after, countStyle: .file)
            return "\(bStr) → \(aStr)"
        }.value
    }

    func showTransientStatus(_ message: String, error: Bool, duration: TimeInterval = 3.5) {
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
        let mov = URL(fileURLWithPath: "/tmp/clip2.mov")
        let mp3 = URL(fileURLWithPath: "/tmp/song.mp3")
        let wav = URL(fileURLWithPath: "/tmp/song2.wav")
        let txt = URL(fileURLWithPath: "/tmp/note.txt")
        let cloudImg = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Mobile Documents/com~apple~CloudDocs/test.png")

        guard FileTypeDetector.category(for: [png]) == .singleImage,
              FileTypeDetector.category(for: [cloudImg]) == .singleImage,
              FileTypeDetector.category(for: [png, jpg]) == .multiImage,
              FileTypeDetector.category(for: [pdf1]) == .singlePDF,
              FileTypeDetector.category(for: [pdf1, pdf2]) == .multiPDF,
              FileTypeDetector.category(for: [mp4]) == .video,
              FileTypeDetector.category(for: [mp4, mov]) == .video,
              FileTypeDetector.category(for: [mp3]) == .audio,
              FileTypeDetector.category(for: [mp3, wav]) == .audio,
              FileTypeDetector.category(for: [txt]) == .general else {
            return false
        }
        let allSamples: [[URL]] = [[png], [png, jpg], [pdf1], [pdf1, pdf2], [mp4], [mp4, mov], [mp3], [mp3, wav], [txt]]
        guard allSamples.allSatisfy({ FileTypeDetector.actions(for: $0).contains(.cleanZip) }),
              FileTypeDetector.actions(for: [png]) == [.convertFormat, .compressSize, .pinImage, .cleanZip],
              FileTypeDetector.actions(for: [png, jpg]) == [.convertFormat, .compressSize, .cleanZip],
              FileTypeDetector.actions(for: [pdf1]) == [.splitPDFToImages, .cleanZip],
              FileTypeDetector.actions(for: [pdf1, pdf2]) == [.mergePDF, .cleanZip],
              FileTypeDetector.actions(for: [mp4]) == [.convertFormat, .compressSize, .cleanZip],
              FileTypeDetector.actions(for: [mp4, mov]) == [.convertFormat, .compressSize, .cleanZip],
              FileTypeDetector.actions(for: [mp3]) == [.convertFormat, .cleanZip],
              FileTypeDetector.actions(for: [mp3, wav]) == [.convertFormat, .cleanZip],
              FileTypeDetector.actions(for: [txt]) == [.cleanZip],
              FileTypeDetector.drawerMode(for: .convertFormat, urls: [png]) == .imageFormat,
              FileTypeDetector.drawerMode(for: .compressSize, urls: [png]) == .imageCompress,
              FileTypeDetector.drawerMode(for: .convertFormat, urls: [mp4]) == .videoFormat,
              FileTypeDetector.drawerMode(for: .compressSize, urls: [mp4, mov]) == .videoCompress,
              FileTypeDetector.drawerMode(for: .convertFormat, urls: [mp3, wav]) == .audioFormat,
              FileTypeDetector.drawerMode(for: .cleanZip, urls: [png]) == .archiveFormat,
              FileTypeDetector.drawerMode(for: .cleanZip, urls: [txt]) == .archiveFormat,
              FileTypeDetector.drawerMode(for: .pinImage, urls: [png]) == nil else {
            return false
        }

        // 3. Timestamp parsing & QR generation
        guard PDFProcessor.renderSizeSelfTest(), MediaProcessor.progressParserSelfTest(),
              MediaProcessor.parseTimestamp(after: "time=", in: "frame=12 time=00:01:23.50 bitrate=100k") == 83.5,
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

            // Write synthetic GPS metadata into outJPG, verify stripMetadata: false preserves it, and stripEXIFSync removes it.
            let gpsJPG = tempDir.appendingPathComponent("with_gps.jpg")
            guard let imgSrc = CGImageSourceCreateWithURL(outJPG as CFURL, nil),
                  let baseCG = CGImageSourceCreateImageAtIndex(imgSrc, 0, nil),
                  let gpsDest = CGImageDestinationCreateWithURL(gpsJPG as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
                return false
            }
            let gpsDict: [CFString: Any] = [
                kCGImagePropertyGPSLatitude: 31.2304,
                kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 121.4737,
                kCGImagePropertyGPSLongitudeRef: "E"
            ]
            CGImageDestinationAddImage(gpsDest, baseCG, [kCGImagePropertyGPSDictionary: gpsDict] as CFDictionary)
            guard CGImageDestinationFinalize(gpsDest) else { return false }

            let preservedJPG = tempDir.appendingPathComponent("preserved.jpg")
            _ = try ImageProcessor.convertSingleSync(url: gpsJPG, options: ImageConvertOptions(format: .jpeg, quality: 0.9, stripMetadata: false), outputURL: preservedJPG)
            guard let presSrc = CGImageSourceCreateWithURL(preservedJPG as CFURL, nil),
                  let presProps = CGImageSourceCopyPropertiesAtIndex(presSrc, 0, nil) as? [CFString: Any],
                  presProps[kCGImagePropertyGPSDictionary] != nil else {
                return false
            }

            // Strip EXIF on JPG with GPS, PNG, and HEIC
            let stripped = try ImageProcessor.stripEXIFSync(urls: [gpsJPG, srcA, outHEIC], outputDirectory: tempDir)
            guard stripped.count == 3,
                  stripped.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) else {
                return false
            }
            if let metaJPG = CGImageSourceCreateWithURL(stripped[0] as CFURL, nil),
               let props = CGImageSourceCopyPropertiesAtIndex(metaJPG, 0, nil) as? [CFString: Any],
               props[kCGImagePropertyGPSDictionary] != nil {
                return false
            }

            // Transparent PNG -> JPEG must composite onto white (not black)
            let clearPNG = tempDir.appendingPathComponent("clear.png")
            let cs = CGColorSpaceCreateDeviceRGB()
            guard let clearCtx = CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                  let clearCG = clearCtx.makeImage(),
                  let clearDest = CGImageDestinationCreateWithURL(clearPNG as CFURL, UTType.png.identifier as CFString, 1, nil) else {
                return false
            }
            CGImageDestinationAddImage(clearDest, clearCG, nil)
            guard CGImageDestinationFinalize(clearDest) else { return false }
            let flattenedJPG = tempDir.appendingPathComponent("flattened.jpg")
            _ = try ImageProcessor.convertSingleSync(url: clearPNG, options: ImageConvertOptions(format: .jpeg, quality: 0.95), outputURL: flattenedJPG)
            guard let flatSrc = CGImageSourceCreateWithURL(flattenedJPG as CFURL, nil),
                  let flatCG = CGImageSourceCreateImageAtIndex(flatSrc, 0, nil),
                  let checkCtx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                  let ptr = checkCtx.data?.assumingMemoryBound(to: UInt8.self) else {
                return false
            }
            checkCtx.draw(flatCG, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            guard ptr[0] > 240 && ptr[1] > 240 && ptr[2] > 240 else { return false }

            // UTF-8 byte budget truncation for CJK filenames
            let longCJK = String(repeating: "测试", count: 80)
            guard FileProcessorCache.sanitizeBaseName(longCJK).utf8.count <= 180 else { return false }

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
