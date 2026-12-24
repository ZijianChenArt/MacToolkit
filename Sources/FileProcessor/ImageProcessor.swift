import AppKit
import CoreImage
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import Vision

enum ImageOutputFormat: String, CaseIterable, Identifiable {
    case jpeg = "jpg"
    case png = "png"
    case webp = "webp"
    case heic = "heic"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .jpeg: return "JPG"
        case .png: return "PNG"
        case .webp: return "WebP"
        case .heic: return "HEIC"
        }
    }

    var utTypeIdentifier: CFString {
        switch self {
        case .jpeg: return UTType.jpeg.identifier as CFString
        case .png: return UTType.png.identifier as CFString
        case .webp: return (UTType("org.webmproject.webp")?.identifier ?? "org.webmproject.webp") as CFString
        case .heic: return UTType.heic.identifier as CFString
        }
    }

    var supportsQuality: Bool {
        self != .png
    }
}

enum ImageFormatTarget: String, CaseIterable, Identifiable {
    case jpeg = "jpg"
    case png = "png"
    case webp = "webp"
    case heic = "heic"
    case pdf = "pdf"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .jpeg: return "JPG"
        case .png: return "PNG"
        case .webp: return "WebP"
        case .heic: return "HEIC"
        case .pdf: return "PDF"
        }
    }

    var imageOutputFormat: ImageOutputFormat? {
        switch self {
        case .jpeg: return .jpeg
        case .png: return .png
        case .webp: return .webp
        case .heic: return .heic
        case .pdf: return nil
        }
    }

    func matchesExtension(_ ext: String) -> Bool {
        let lower = ext.lowercased()
        switch self {
        case .jpeg: return lower == "jpg" || lower == "jpeg"
        case .png: return lower == "png"
        case .webp: return lower == "webp"
        case .heic: return lower == "heic" || lower == "heif"
        case .pdf: return false
        }
    }
}

enum ImageCompressPreset: String, CaseIterable, Identifiable {
    case light
    case balanced
    case extreme

    var id: String { rawValue }

    var title: String {
        switch self {
        case .light: return "轻度 85%"
        case .balanced: return "均衡 70%"
        case .extreme: return "极限 50%"
        }
    }

    var quality: Double {
        switch self {
        case .light: return 0.85
        case .balanced: return 0.70
        case .extreme: return 0.50
        }
    }
}

enum ImageMaxWidthPreset: Int, CaseIterable, Identifiable {
    case original = 0
    case w1920 = 1920
    case w1280 = 1280

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .original: return "原尺寸"
        case .w1920: return "1920px"
        case .w1280: return "1280px"
        }
    }

    var pixels: Int? {
        self == .original ? nil : rawValue
    }
}

struct ImageConvertOptions {
    var format: ImageOutputFormat = .jpeg
    var quality: Double = 0.82
    var maxWidth: Int? = nil
    var stripMetadata: Bool = false
}

enum ImageProcessor {
    private static let ciContext = CIContext()
    private static let maxStitchDimension = 65_535
    private static let maxStitchPixels: Int64 = 120_000_000

    nonisolated static var supportsNativeWebPEncode: Bool {
        (CGImageDestinationCopyTypeIdentifiers() as? [String])?.contains("org.webmproject.webp") == true
    }

    nonisolated static func convertAndCompress(urls: [URL], options: ImageConvertOptions) async throws -> [URL] {
        var outputs: [URL] = []
        for url in urls {
            try Task.checkCancellation()
            let out = try await convertSingle(url: url, options: options)
            outputs.append(out)
        }
        return outputs
    }

    nonisolated static func compressImages(
        urls: [URL],
        preset: ImageCompressPreset,
        maxWidth: ImageMaxWidthPreset,
        stripEXIF: Bool
    ) async throws -> [URL] {
        var outputs: [URL] = []
        for url in urls {
            try Task.checkCancellation()
            let ext = url.pathExtension.lowercased()
            let targetFormat: ImageOutputFormat
            switch ext {
            case "heic", "heif":
                targetFormat = .heic
            case "webp":
                targetFormat = (supportsNativeWebPEncode || MediaProcessor.resolveFFmpegPath() != nil) ? .webp : .jpeg
            case "png":
                // Lossless PNG ignores quality compression; use JPEG when opaque so size actually drops.
                let hasAlpha = imageHasAlpha(at: url)
                if hasAlpha {
                    targetFormat = (supportsNativeWebPEncode || MediaProcessor.resolveFFmpegPath() != nil) ? .webp : .png
                } else {
                    targetFormat = .jpeg
                }
            default:
                targetFormat = .jpeg
            }
            let opts = ImageConvertOptions(
                format: targetFormat,
                quality: preset.quality,
                maxWidth: maxWidth.pixels,
                stripMetadata: stripEXIF
            )
            let out = try await convertSingle(url: url, options: opts, suffixOverride: "_compressed")
            outputs.append(out)
        }
        return outputs
    }

    nonisolated private static func imageHasAlpha(at url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return false
        }
        return (props[kCGImagePropertyHasAlpha] as? Bool) == true
    }

    nonisolated static func convertSingleSync(url: URL, options: ImageConvertOptions, outputURL: URL? = nil) throws -> URL {
        guard let cgImage = loadNormalizedCGImage(from: url, maxWidth: options.maxWidth) else {
            throw FileProcessError.imageLoadFailed(url.lastPathComponent)
        }
        let outURL: URL
        if let outputURL {
            outURL = outputURL
        } else {
            let stem = url.deletingPathExtension().lastPathComponent
            let suffix = options.maxWidth.map { "_w\($0)" } ?? "_converted"
            outURL = FileProcessorCache.uniqueURL(baseName: stem + suffix, ext: options.format.rawValue)
        }
        try writeCGImage(cgImage, to: outURL, format: options.format, quality: options.quality, stripMetadata: options.stripMetadata)
        return outURL
    }

    nonisolated private static func convertSingle(
        url: URL,
        options: ImageConvertOptions,
        suffixOverride: String? = nil
    ) async throws -> URL {
        let stem = url.deletingPathExtension().lastPathComponent
        let suffix = suffixOverride ?? options.maxWidth.map { "_w\($0)" } ?? "_converted"
        let outURL = FileProcessorCache.uniqueURL(baseName: stem + suffix, ext: options.format.rawValue)

        if options.format == .webp && !supportsNativeWebPEncode {
            guard MediaProcessor.resolveFFmpegPath() != nil else {
                throw FileProcessError.imageExportFailed("macOS 系统未内置 WebP 编码器，导出 WebP 需安装 ffmpeg（brew install ffmpeg），或改选 HEIC / JPG / PNG。")
            }
            let tempPNG = FileProcessorCache.uniqueURL(baseName: ".tmp_\(UUID().uuidString)", ext: "png")
            defer { try? FileManager.default.removeItem(at: tempPNG) }
            try autoreleasepool {
                guard let cgImage = loadNormalizedCGImage(from: url, maxWidth: options.maxWidth) else {
                    throw FileProcessError.imageLoadFailed(url.lastPathComponent)
                }
                try writeCGImage(cgImage, to: tempPNG, format: .png, quality: 1.0, stripMetadata: options.stripMetadata)
            }
            try await MediaProcessor.encodeWebP(from: tempPNG, to: outURL, quality: options.quality)
            return outURL
        }

        return try autoreleasepool {
            try convertSingleSync(url: url, options: options, outputURL: outURL)
        }
    }

    nonisolated static func stripEXIFSync(urls: [URL], outputDirectory: URL? = nil) throws -> [URL] {
        var outputs: [URL] = []
        for url in urls {
            try Task.checkCancellation()
            let out = try autoreleasepool { () -> URL in
                guard let cgImage = loadNormalizedCGImage(from: url, maxWidth: nil) else {
                    throw FileProcessError.imageLoadFailed(url.lastPathComponent)
                }
                let ext = url.pathExtension.lowercased()
                let format: ImageOutputFormat
                switch ext {
                case "png": format = .png
                case "heic", "heif": format = .heic
                case "webp": format = supportsNativeWebPEncode ? .webp : .png
                default: format = .jpeg
                }
                let stem = url.deletingPathExtension().lastPathComponent
                let outURL: URL
                if let outputDirectory {
                    outURL = outputDirectory.appendingPathComponent("\(FileProcessorCache.sanitizeBaseName(stem))_noexif.\(format.rawValue)")
                } else {
                    outURL = FileProcessorCache.uniqueURL(baseName: stem + "_noexif", ext: format.rawValue)
                }
                try writeCGImage(cgImage, to: outURL, format: format, quality: 0.92, stripMetadata: true)
                return outURL
            }
            outputs.append(out)
        }
        return outputs
    }

    nonisolated static func stripEXIF(urls: [URL]) async throws -> [URL] {
        var outputs: [URL] = []
        for url in urls {
            try Task.checkCancellation()
            let ext = url.pathExtension.lowercased()
            if ext == "webp" && !supportsNativeWebPEncode && MediaProcessor.resolveFFmpegPath() != nil {
                let stem = url.deletingPathExtension().lastPathComponent
                let outURL = FileProcessorCache.uniqueURL(baseName: stem + "_noexif", ext: "webp")
                let tempPNG = FileProcessorCache.uniqueURL(baseName: ".tmp_\(UUID().uuidString)", ext: "png")
                defer { try? FileManager.default.removeItem(at: tempPNG) }
                try autoreleasepool {
                    guard let cgImage = loadNormalizedCGImage(from: url, maxWidth: nil) else {
                        throw FileProcessError.imageLoadFailed(url.lastPathComponent)
                    }
                    try writeCGImage(cgImage, to: tempPNG, format: .png, quality: 1.0, stripMetadata: true)
                }
                try await MediaProcessor.encodeWebP(from: tempPNG, to: outURL, quality: 0.92)
                outputs.append(outURL)
            } else {
                let single = try stripEXIFSync(urls: [url])
                outputs.append(contentsOf: single)
            }
        }
        return outputs
    }

    nonisolated static func removeBackground(url: URL) async throws -> URL {
        guard #available(macOS 14.0, *) else {
            throw FileProcessError.requiresMacOS14
        }
        guard let cgImage = loadNormalizedCGImage(from: url, maxWidth: nil) else {
            throw FileProcessError.imageLoadFailed(url.lastPathComponent)
        }
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            throw FileProcessError.visionFailed(error.localizedDescription)
        }
        guard let observation = request.results?.first else {
            throw FileProcessError.visionFailed("未检测到明显主体。")
        }
        let maskBuffer: CVPixelBuffer
        do {
            maskBuffer = try observation.generateScaledMaskForImage(
                forInstances: observation.allInstances,
                from: handler
            )
        } catch {
            throw FileProcessError.visionFailed(error.localizedDescription)
        }

        let inputCI = CIImage(cgImage: cgImage)
        let maskCI = CIImage(cvPixelBuffer: maskBuffer)
        guard let blend = CIFilter(name: "CIBlendWithMask") else {
            throw FileProcessError.visionFailed("无法创建透明遮罩滤镜。")
        }
        blend.setValue(inputCI, forKey: kCIInputImageKey)
        blend.setValue(CIImage.empty(), forKey: kCIInputBackgroundImageKey)
        blend.setValue(maskCI, forKey: kCIInputMaskImageKey)

        guard let outputCI = blend.outputImage else {
            throw FileProcessError.visionFailed("抠图结果生成失败。")
        }
        guard let rendered = ciContext.createCGImage(outputCI, from: inputCI.extent) else {
            throw FileProcessError.visionFailed("无法渲染透明 PNG。")
        }

        let stem = url.deletingPathExtension().lastPathComponent
        let outURL = FileProcessorCache.uniqueURL(baseName: stem + "_cutout", ext: "png")
        try writeCGImage(rendered, to: outURL, format: .png, quality: 1.0, stripMetadata: true)
        return outURL
    }

    nonisolated static func mergeImagesToPDF(urls: [URL]) async throws -> URL {
        let document = PDFDocument()
        for url in urls {
            try Task.checkCancellation()
            try autoreleasepool {
                guard let cgImage = loadNormalizedCGImage(from: url, maxWidth: nil) else {
                    throw FileProcessError.imageLoadFailed(url.lastPathComponent)
                }
                let nsImage = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
                guard let page = PDFPage(image: nsImage) else {
                    throw FileProcessError.pdfFailed("无法将 \(url.lastPathComponent) 转为 PDF 页面。")
                }
                document.insert(page, at: document.pageCount)
            }
        }
        guard document.pageCount > 0 else {
            throw FileProcessError.unsupportedInput("没有可合并的图片。")
        }
        let outURL = FileProcessorCache.uniqueURL(baseName: "合并图片_\(urls.count)张", ext: "pdf")
        guard document.write(to: outURL) else {
            throw FileProcessError.pdfFailed("写入 PDF 文件失败。")
        }
        return outURL
    }

    nonisolated static func stitchVertically(urls: [URL]) async throws -> URL {
        try stitchVerticallySync(urls: urls)
    }

    nonisolated static func stitchVerticallySync(urls: [URL], outputURL: URL? = nil) throws -> URL {
        guard !urls.isEmpty else {
            throw FileProcessError.unsupportedInput("没有可拼接的图片。")
        }

        // Pass 1: read oriented dimensions from metadata only (no full bitmap decode).
        var orientedSizes: [(width: Int, height: Int)] = []
        orientedSizes.reserveCapacity(urls.count)
        for url in urls {
            try Task.checkCancellation()
            guard let size = imageOrientedSize(at: url), size.width > 0, size.height > 0 else {
                throw FileProcessError.imageLoadFailed(url.lastPathComponent)
            }
            orientedSizes.append(size)
        }

        let targetWidth = orientedSizes.map(\.width).max() ?? 0
        let scaledHeights: [Int] = orientedSizes.map { size in
            let scale = Double(targetWidth) / Double(max(1, size.width))
            return max(1, Int((Double(size.height) * scale).rounded()))
        }
        let totalHeight = scaledHeights.reduce(0, +)
        guard totalHeight > 0, targetWidth > 0 else {
            throw FileProcessError.imageExportFailed("拼接尺寸无效。")
        }
        guard targetWidth <= maxStitchDimension,
              totalHeight <= maxStitchDimension,
              Int64(targetWidth) * Int64(totalHeight) <= maxStitchPixels else {
            throw FileProcessError.imageExportFailed("拼接结果尺寸过大，请减少图片数量或先缩小宽度。")
        }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: targetWidth,
            height: totalHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw FileProcessError.imageExportFailed("无法创建拼图画布。")
        }
        ctx.interpolationQuality = .high
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: targetWidth, height: totalHeight))

        // Pass 2: decode and draw one image at a time inside autoreleasepool.
        var currentTop = totalHeight
        for (idx, url) in urls.enumerated() {
            try Task.checkCancellation()
            let h = scaledHeights[idx]
            currentTop -= h
            try autoreleasepool {
                guard let img = loadNormalizedCGImage(from: url, maxWidth: nil) else {
                    throw FileProcessError.imageLoadFailed(url.lastPathComponent)
                }
                ctx.draw(img, in: CGRect(x: 0, y: currentTop, width: targetWidth, height: h))
            }
        }

        guard let stitched = ctx.makeImage() else {
            throw FileProcessError.imageExportFailed("无法导出拼图结果。")
        }
        let outURL = outputURL ?? FileProcessorCache.uniqueURL(baseName: "纵向长图_\(urls.count)张", ext: "png")
        try writeCGImage(stitched, to: outURL, format: .png, quality: 1.0, stripMetadata: true)
        return outURL
    }

    nonisolated private static func imageOrientedSize(at url: URL) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let rawW = props[kCGImagePropertyPixelWidth] as? Int,
              let rawH = props[kCGImagePropertyPixelHeight] as? Int,
              rawW > 0, rawH > 0 else {
            guard let fallback = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
            return (fallback.width, fallback.height)
        }
        let orientation = (props[kCGImagePropertyOrientation] as? Int) ?? 1
        let rotated = (5...8).contains(orientation)
        return rotated ? (rawH, rawW) : (rawW, rawH)
    }

    nonisolated private static func loadNormalizedCGImage(from url: URL, maxWidth: Int?) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let rawW = (props?[kCGImagePropertyPixelWidth] as? Int) ?? 0
        let rawH = (props?[kCGImagePropertyPixelHeight] as? Int) ?? 0
        guard rawW > 0, rawH > 0 else {
            return CGImageSourceCreateImageAtIndex(source, 0, nil)
        }
        let orientation = (props?[kCGImagePropertyOrientation] as? Int) ?? 1
        let rotated = (5...8).contains(orientation)
        let orientedW = rotated ? rawH : rawW
        let orientedH = rotated ? rawW : rawH

        var options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        if let maxWidth, maxWidth > 0, orientedW > maxWidth {
            let scale = Double(maxWidth) / Double(orientedW)
            let maxSide = max(maxWidth, Int((Double(orientedH) * scale).rounded()))
            options[kCGImageSourceThumbnailMaxPixelSize] = maxSide
        } else {
            options[kCGImageSourceThumbnailMaxPixelSize] = max(rawW, rawH)
        }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            ?? CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    nonisolated private static func writeCGImage(
        _ image: CGImage,
        to url: URL,
        format: ImageOutputFormat,
        quality: Double,
        stripMetadata: Bool = false
    ) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, format.utTypeIdentifier, 1, nil) else {
            throw FileProcessError.imageExportFailed("当前系统不支持导出 \(format.displayName) 格式。")
        }
        var props: [CFString: Any] = [:]
        if format.supportsQuality {
            props[kCGImageDestinationLossyCompressionQuality] = min(1.0, max(0.05, quality))
        }
        // NOTE: Do NOT pass kCFNull for Exif/TIFF dictionaries to CGImageDestinationAddImage;
        // on macOS ImageIO it causes CGImageDestinationFinalize to return false for PNG and HEIC.
        // Because callers pass a freshly decoded CGImage (no source properties), all source
        // EXIF/GPS/IPTC/TIFF metadata are already excluded.
        _ = stripMetadata
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw FileProcessError.imageExportFailed("写入 \(url.lastPathComponent) 失败。")
        }
    }
}
