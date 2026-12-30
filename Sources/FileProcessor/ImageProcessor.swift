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
    private static let maxStitchDimension = 65_535
    private static let maxStitchPixels: Int64 = 120_000_000

    // Reuse a single ImageIO source for frame count, alpha, orientation,
    // retained metadata and decoding. A PNG used to be opened up to four times.
    private struct InputImage {
        let url: URL
        let source: CGImageSource
        let properties: [CFString: Any]?

        init(_ url: URL) throws {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
                throw FileProcessError.imageLoadFailed(url.lastPathComponent)
            }
            self.url = url
            self.source = source
            self.properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        }
    }

    nonisolated static let supportsNativeWebPEncode: Bool = {
        (CGImageDestinationCopyTypeIdentifiers() as? [String])?.contains("org.webmproject.webp") == true
    }()

    nonisolated static func convertAndCompress(urls: [URL], options: ImageConvertOptions) async throws -> [URL] {
        var outputs: [URL] = []
        do {
            for url in urls {
                try Task.checkCancellation()
                let out = try await convertSingle(input: InputImage(url), options: options)
                outputs.append(out)
            }
            try Task.checkCancellation()
            return outputs
        } catch {
            for out in outputs { try? FileManager.default.removeItem(at: out) }
            throw error
        }
    }

    nonisolated static func compressImages(
        urls: [URL],
        preset: ImageCompressPreset,
        maxWidth: ImageMaxWidthPreset,
        stripEXIF: Bool
    ) async throws -> [URL] {
        let canEncodeWebP = supportsNativeWebPEncode || CodecTools.webPAvailable
        var outputs: [URL] = []
        do {
            for url in urls {
                try Task.checkCancellation()
                let ext = url.pathExtension.lowercased()
                let input = try InputImage(url)
                if ["gif", "webp", "png", "tif", "tiff"].contains(ext), CGImageSourceGetCount(input.source) > 1 {
                    throw FileProcessError.unsupportedInput("多帧图片不能按静态图压缩，以免丢失动画或页面。")
                }
                let targetFormat: ImageOutputFormat
                switch ext {
                case "heic", "heif":
                    targetFormat = .heic
                case "webp":
                    targetFormat = canEncodeWebP ? .webp : .png
                case "png":
                    if input.properties?[kCGImagePropertyHasAlpha] as? Bool == true {
                        targetFormat = canEncodeWebP ? .webp : .png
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
                let out = try await convertSingle(input: input, options: opts, suffixOverride: "_compressed")
                if maxWidth == .original {
                    let originalBytes = CodecTools.bytes(url)
                    if originalBytes > 0, CodecTools.bytes(out) >= originalBytes {
                        try? FileManager.default.removeItem(at: out)
                        continue
                    }
                }
                outputs.append(out)
            }
            try Task.checkCancellation()
            return outputs
        } catch {
            for out in outputs { try? FileManager.default.removeItem(at: out) }
            throw error
        }
    }

    nonisolated static func convertSingleSync(url: URL, options: ImageConvertOptions, outputURL: URL? = nil) throws -> URL {
        try convertSingleSync(input: InputImage(url), options: options, outputURL: outputURL)
    }

    private static func convertSingleSync(input: InputImage, options: ImageConvertOptions, outputURL: URL?) throws -> URL {
        let url = input.url
        guard let cgImage = loadNormalizedCGImage(from: input, maxWidth: options.maxWidth) else {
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
        try writeCGImage(
            cgImage,
            to: outURL,
            format: options.format,
            quality: options.quality,
            stripMetadata: options.stripMetadata,
            sourceProperties: input.properties,
            resized: options.maxWidth != nil
        )
        return outURL
    }

    nonisolated private static func convertSingle(
        input: InputImage,
        options: ImageConvertOptions,
        suffixOverride: String? = nil
    ) async throws -> URL {
        let url = input.url
        let stem = url.deletingPathExtension().lastPathComponent
        let suffix = suffixOverride ?? options.maxWidth.map { "_w\($0)" } ?? "_converted"
        let outURL = FileProcessorCache.uniqueURL(baseName: stem + suffix, ext: options.format.rawValue)

        if options.format == .webp && !supportsNativeWebPEncode {
            guard CodecTools.webPAvailable else {
                throw FileProcessError.imageExportFailed("macOS 系统未内置 WebP 编码器，导出 WebP 需安装 libwebp（brew install webp），或改选 HEIC / JPG / PNG。")
            }
            let tempPNG = FileProcessorCache.uniqueURL(baseName: ".tmp_\(UUID().uuidString)", ext: "png")
            defer { try? FileManager.default.removeItem(at: tempPNG) }
            do {
                try autoreleasepool {
                    guard let cgImage = loadNormalizedCGImage(from: input, maxWidth: options.maxWidth) else {
                        throw FileProcessError.imageLoadFailed(url.lastPathComponent)
                    }
                    try writeCGImage(cgImage, to: tempPNG, format: .png, quality: 1.0, stripMetadata: options.stripMetadata)
                }
                try await MediaProcessor.encodeWebP(from: tempPNG, to: outURL, quality: options.quality)
                return outURL
            } catch {
                try? FileManager.default.removeItem(at: outURL)
                throw error
            }
        }

        do {
            let result = try autoreleasepool {
                try convertSingleSync(input: input, options: options, outputURL: outURL)
            }
            try Task.checkCancellation()
            try await CodecTools.optimize(result, format: options.format)
            return result
        } catch {
            try? FileManager.default.removeItem(at: outURL)
            throw error
        }
    }

    nonisolated static func stripEXIFSync(urls: [URL], outputDirectory: URL? = nil) throws -> [URL] {
        var outputs: [URL] = []
        do {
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
                        let base = "\(FileProcessorCache.sanitizeBaseName(stem))_noexif"
                        var candidate = outputDirectory.appendingPathComponent("\(base).\(format.rawValue)")
                        var counter = 1
                        while FileManager.default.fileExists(atPath: candidate.path) {
                            candidate = outputDirectory.appendingPathComponent("\(base)_\(counter).\(format.rawValue)")
                            counter += 1
                        }
                        outURL = candidate
                    } else {
                        outURL = FileProcessorCache.uniqueURL(baseName: stem + "_noexif", ext: format.rawValue)
                    }
                    try writeCGImage(cgImage, to: outURL, format: format, quality: 0.92, stripMetadata: true)
                    return outURL
                }
                outputs.append(out)
            }
            return outputs
        } catch {
            for out in outputs { try? FileManager.default.removeItem(at: out) }
            throw error
        }
    }

    nonisolated static func stripEXIF(urls: [URL]) async throws -> [URL] {
        var outputs: [URL] = []
        do {
            for url in urls {
                try Task.checkCancellation()
                if url.pathExtension.lowercased() == "webp", !supportsNativeWebPEncode, CodecTools.webPAvailable {
                    let options = ImageConvertOptions(format: .webp, quality: 0.92, stripMetadata: true)
                    let output = try await convertSingle(input: InputImage(url), options: options, suffixOverride: "_noexif")
                    outputs.append(output)
                } else {
                    outputs.append(contentsOf: try stripEXIFSync(urls: [url]))
                }
            }
            try Task.checkCancellation()
            return outputs
        } catch {
            for output in outputs { try? FileManager.default.removeItem(at: output) }
            throw error
        }
    }

    nonisolated static func removeBackground(url: URL) async throws -> URL {
        try Task.checkCancellation()
        let stem = url.deletingPathExtension().lastPathComponent
        let outURL = FileProcessorCache.uniqueURL(baseName: stem + "_cutout", ext: "png")
        do {
            try autoreleasepool {
                guard let cgImage = loadNormalizedCGImage(from: url, maxWidth: nil) else {
                    throw FileProcessError.imageLoadFailed(url.lastPathComponent)
                }
                try Task.checkCancellation()
                let request = VNGenerateForegroundInstanceMaskRequest()
                let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
                do {
                    try handler.perform([request])
                } catch {
                    throw FileProcessError.visionFailed(error.localizedDescription)
                }
                try Task.checkCancellation()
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
                let localContext = CIContext(options: [.cacheIntermediates: false])
                guard let rendered = localContext.createCGImage(outputCI, from: inputCI.extent) else {
                    throw FileProcessError.visionFailed("无法渲染透明 PNG。")
                }
                try Task.checkCancellation()
                try writeCGImage(rendered, to: outURL, format: .png, quality: 1.0, stripMetadata: true)
            }
            return outURL
        } catch {
            try? FileManager.default.removeItem(at: outURL)
            throw error
        }
    }

    nonisolated static func mergeImagesToPDF(urls: [URL]) async throws -> URL {
        guard !urls.isEmpty else {
            throw FileProcessError.unsupportedInput("没有可合并的图片。")
        }
        let outURL = FileProcessorCache.uniqueURL(baseName: "合并图片_\(urls.count)张", ext: "pdf")
        guard let pdfContext = CGContext(outURL as CFURL, mediaBox: nil, nil) else {
            throw FileProcessError.pdfFailed("创建 PDF 输出文件失败。")
        }
        var complete = false
        defer {
            pdfContext.closePDF()
            if !complete { try? FileManager.default.removeItem(at: outURL) }
        }
        for url in urls {
            try Task.checkCancellation()
            let input = try InputImage(url)
            // TIFF frames represent document pages. Keep a single poster for
            // animated images and other formats with auxiliary representations.
            let isTIFF = CGImageSourceGetType(input.source) as String? == UTType.tiff.identifier
            let count = isTIFF ? CGImageSourceGetCount(input.source) : 1
            guard count > 0 else { throw FileProcessError.imageLoadFailed(url.lastPathComponent) }
            for index in 0..<count {
                try Task.checkCancellation()
                try autoreleasepool {
                    defer { if count > 1 { CGImageSourceRemoveCacheAtIndex(input.source, index) } }
                    guard let cgImage = loadNormalizedCGImage(from: input, maxWidth: nil, index: index) else {
                        throw FileProcessError.imageLoadFailed("\(url.lastPathComponent) 第 \(index + 1) 页")
                    }
                    var mediaBox = CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height)
                    pdfContext.beginPDFPage([kCGPDFContextMediaBox as String: Data(bytes: &mediaBox, count: MemoryLayout<CGRect>.size)] as CFDictionary)
                    pdfContext.draw(cgImage, in: mediaBox)
                    pdfContext.endPDFPage()
                }
            }
        }
        try Task.checkCancellation()
        complete = true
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
        guard let input = try? InputImage(url) else { return nil }
        return loadNormalizedCGImage(from: input, maxWidth: maxWidth)
    }

    private static func loadNormalizedCGImage(from input: InputImage, maxWidth: Int?, index: Int = 0) -> CGImage? {
        let source = input.source
        let props = index == 0 ? input.properties : CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let rawW = (props?[kCGImagePropertyPixelWidth] as? Int) ?? 0
        let rawH = (props?[kCGImagePropertyPixelHeight] as? Int) ?? 0
        guard rawW > 0, rawH > 0 else {
            return CGImageSourceCreateImageAtIndex(source, index, nil)
        }
        let orientation = (props?[kCGImagePropertyOrientation] as? Int) ?? 1
        let rotated = (5...8).contains(orientation)
        let orientedW = rotated ? rawH : rawW
        let orientedH = rotated ? rawW : rawH

        if orientation == 1 && (maxWidth == nil || maxWidth! <= 0 || orientedW <= maxWidth!) {
            if let direct = CGImageSourceCreateImageAtIndex(source, index, nil) {
                return direct
            }
        }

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
        return CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary)
            ?? CGImageSourceCreateImageAtIndex(source, index, nil)
    }

    nonisolated private static func flattenOntoWhite(_ image: CGImage) -> CGImage {
        let alpha = image.alphaInfo
        guard alpha != .none && alpha != .noneSkipFirst && alpha != .noneSkipLast else {
            return image
        }
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: image.width,
            height: image.height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            return image
        }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return ctx.makeImage() ?? image
    }

    nonisolated private static func writeCGImage(
        _ image: CGImage,
        to url: URL,
        format: ImageOutputFormat,
        quality: Double,
        stripMetadata: Bool = false,
        sourceProperties: [CFString: Any]? = nil,
        resized: Bool = false
    ) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, format.utTypeIdentifier, 1, nil) else {
            throw FileProcessError.imageExportFailed("当前系统不支持导出 \(format.displayName) 格式。")
        }
        var props: [CFString: Any] = [:]
        if !stripMetadata, let sourceProperties {
            props = sourceProperties
            props[kCGImagePropertyOrientation] = 1
            if var tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                tiff[kCGImagePropertyTIFFOrientation] = 1
                props[kCGImagePropertyTIFFDictionary] = tiff
            }
            if resized {
                props.removeValue(forKey: kCGImagePropertyPixelWidth)
                props.removeValue(forKey: kCGImagePropertyPixelHeight)
                if var exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] {
                    exif.removeValue(forKey: kCGImagePropertyExifPixelXDimension)
                    exif.removeValue(forKey: kCGImagePropertyExifPixelYDimension)
                    props[kCGImagePropertyExifDictionary] = exif
                }
            }
        }
        if format.supportsQuality {
            props[kCGImageDestinationLossyCompressionQuality] = min(1.0, max(0.05, quality))
        }
        let finalImage = (format == .jpeg) ? flattenOntoWhite(image) : image
        CGImageDestinationAddImage(dest, finalImage, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw FileProcessError.imageExportFailed("写入 \(url.lastPathComponent) 失败。")
        }
    }
}
