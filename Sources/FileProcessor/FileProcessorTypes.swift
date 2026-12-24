import AppKit
import Foundation
import UniformTypeIdentifiers

enum FileProcessError: LocalizedError {
    case unsupportedInput(String)
    case imageLoadFailed(String)
    case imageExportFailed(String)
    case requiresMacOS14
    case visionFailed(String)
    case pdfFailed(String)
    case ffmpegNotFound
    case processFailed(String)
    case networkUnavailable(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedInput(let msg): return msg
        case .imageLoadFailed(let msg): return "无法读取图片：\(msg)"
        case .imageExportFailed(let msg): return "图片导出失败：\(msg)"
        case .requiresMacOS14: return "一键抠图需要 macOS 14.0 或更高版本。"
        case .visionFailed(let msg): return "抠图失败：\(msg)"
        case .pdfFailed(let msg): return "PDF 处理失败：\(msg)"
        case .ffmpegNotFound: return "未检测到 ffmpeg。可在「设置 → 刘海暂存」中指定路径，或通过 Homebrew 安装：brew install ffmpeg"
        case .processFailed(let msg): return msg
        case .networkUnavailable(let msg): return msg
        }
    }
}

enum FileProcessCategory: Equatable {
    case singleImage
    case multiImage
    case singlePDF
    case multiPDF
    case video
    case audio
    case general
}

enum FileProcessAction: String, CaseIterable, Identifiable {
    case convertCompress
    case stripEXIF
    case removeBackground
    case pinImage
    case imagesToPDF
    case stitchVertical
    case mergePDF
    case splitPDFToImages
    case compressVideo
    case videoToGIF
    case extractAudio
    case muteVideo
    case cleanZip
    case batchRename
    case lanQRShare

    var id: String { rawValue }

    var title: String {
        switch self {
        case .convertCompress: return "转换压缩"
        case .stripEXIF: return "抹除EXIF"
        case .removeBackground: return "一键抠图"
        case .pinImage: return "悬浮贴图"
        case .imagesToPDF: return "合并PDF"
        case .stitchVertical: return "拼长图"
        case .mergePDF: return "合并PDF"
        case .splitPDFToImages: return "拆分为图"
        case .compressVideo: return "压缩视频"
        case .videoToGIF: return "转 GIF"
        case .extractAudio: return "提取音频"
        case .muteVideo: return "去除声音"
        case .cleanZip: return "干净ZIP"
        case .batchRename: return "批量重命名"
        case .lanQRShare: return "扫码传手机"
        }
    }

    var symbol: String {
        switch self {
        case .convertCompress: return "slider.horizontal.3"
        case .stripEXIF: return "eye.slash"
        case .removeBackground: return "person.crop.rectangle"
        case .pinImage: return "pin.fill"
        case .imagesToPDF: return "doc.richtext"
        case .stitchVertical: return "rectangle.split.1x2"
        case .mergePDF: return "doc.on.doc"
        case .splitPDFToImages: return "photo.stack"
        case .compressVideo: return "film"
        case .videoToGIF: return "sparkles.rectangle.stack"
        case .extractAudio: return "waveform"
        case .muteVideo: return "speaker.slash"
        case .cleanZip: return "archivebox"
        case .batchRename: return "pencil.line"
        case .lanQRShare: return "qrcode"
        }
    }

    var hint: String {
        switch self {
        case .convertCompress: return "转换图片格式、调节质量或限制最大宽度"
        case .stripEXIF: return "清除拍摄位置、设备等隐私元数据"
        case .removeBackground: return "本地 AI 自动抠出主体并导出透明 PNG"
        case .pinImage: return "将图片置顶悬浮在所有桌面与全屏上方"
        case .imagesToPDF: return "按顺序将所选图片合并为一份 PDF"
        case .stitchVertical: return "将多张图片纵向拼接成长图"
        case .mergePDF: return "按顺序合并多份 PDF 文档"
        case .splitPDFToImages: return "将 PDF 每一页导出为高清 PNG 图片"
        case .compressVideo: return "使用硬件加速压缩视频体积"
        case .videoToGIF: return "将视频转换为高清循环 GIF 动图"
        case .extractAudio: return "提取视频或音频轨道为 MP3 / WAV"
        case .muteVideo: return "无损移除视频音轨"
        case .cleanZip: return "打包为不含 .DS_Store 与 __MACOSX 的干净 ZIP"
        case .batchRename: return "批量添加前缀、后缀、替换文字或序号重排"
        case .lanQRShare: return "生成局域网二维码，手机扫码直接下载"
        }
    }
}

enum FileTypeDetector {
    static func utType(for url: URL) -> UTType {
        if url.hasDirectoryPath { return .folder }
        let ext = url.pathExtension.lowercased()
        if !ext.isEmpty {
            if let type = UTType(filenameExtension: ext), !type.isDynamic {
                return type
            }
            switch ext {
            case "png": return .png
            case "jpg", "jpeg": return .jpeg
            case "heic", "heif": return .heic
            case "webp": return .webP
            case "gif": return .gif
            case "tif", "tiff": return .tiff
            case "bmp": return .bmp
            case "icns": return .icns
            case "svg": return .svg
            case "pdf": return .pdf
            case "mp4", "m4v": return .mpeg4Movie
            case "mov": return .quickTimeMovie
            case "avi": return .avi
            case "mp3": return .mp3
            case "wav": return .wav
            case "m4a", "aac": return .mpeg4Audio
            case "aiff", "aif": return .aiff
            case "zip": return .zip
            case "txt", "md": return .plainText
            default: return UTType(filenameExtension: ext) ?? .data
            }
        }
        if !ShelfFile.usesPathOnly(url),
           let vals = try? url.resourceValues(forKeys: [.contentTypeKey]),
           let type = vals.contentType, !type.isDynamic {
            return type
        }
        return .data
    }

    static func isImage(_ url: URL) -> Bool {
        guard !url.hasDirectoryPath else { return false }
        let type = utType(for: url)
        if type.conforms(to: .pdf) { return false }
        if type.conforms(to: .image) { return true }
        let imageExts: Set<String> = ["png", "jpg", "jpeg", "heic", "heif", "webp", "gif", "tif", "tiff", "bmp", "icns", "avif"]
        return imageExts.contains(url.pathExtension.lowercased())
    }

    static func isPDF(_ url: URL) -> Bool {
        guard !url.hasDirectoryPath else { return false }
        if utType(for: url).conforms(to: .pdf) { return true }
        return url.pathExtension.lowercased() == "pdf"
    }

    static func isVideo(_ url: URL) -> Bool {
        let type = utType(for: url)
        if type.conforms(to: .movie) || type.conforms(to: .video) || type.conforms(to: .mpeg4Movie) {
            return true
        }
        let videoExts: Set<String> = ["mp4", "mov", "m4v", "mkv", "avi", "webm", "flv", "wmv", "ts", "mts"]
        return videoExts.contains(url.pathExtension.lowercased())
    }

    static func isAudio(_ url: URL) -> Bool {
        guard !isVideo(url) else { return false }
        let type = utType(for: url)
        if type.conforms(to: .audio) { return true }
        let audioExts: Set<String> = ["mp3", "wav", "m4a", "aac", "flac", "ogg", "aiff", "opus"]
        return audioExts.contains(url.pathExtension.lowercased())
    }

    static func category(for urls: [URL]) -> FileProcessCategory {
        guard !urls.isEmpty else { return .general }
        if urls.count == 1, let first = urls.first {
            if isImage(first) { return .singleImage }
            if isPDF(first) { return .singlePDF }
            if isVideo(first) { return .video }
            if isAudio(first) { return .audio }
            return .general
        }
        if urls.allSatisfy(isImage) { return .multiImage }
        if urls.allSatisfy(isPDF) { return .multiPDF }
        return .general
    }

    static func actions(for urls: [URL]) -> [FileProcessAction] {
        guard !urls.isEmpty else { return [] }
        switch category(for: urls) {
        case .singleImage:
            return [.convertCompress, .removeBackground, .pinImage, .stripEXIF, .lanQRShare]
        case .multiImage:
            return [.imagesToPDF, .stitchVertical, .convertCompress, .stripEXIF, .cleanZip, .batchRename, .lanQRShare]
        case .singlePDF:
            return [.splitPDFToImages, .cleanZip, .lanQRShare]
        case .multiPDF:
            return [.mergePDF, .cleanZip, .batchRename, .lanQRShare]
        case .video:
            return [.compressVideo, .videoToGIF, .extractAudio, .muteVideo, .lanQRShare]
        case .audio:
            return [.extractAudio, .cleanZip, .lanQRShare]
        case .general:
            if urls.count > 1 {
                return [.cleanZip, .batchRename, .lanQRShare]
            }
            return [.cleanZip, .lanQRShare]
        }
    }
}

enum FileProcessorCache {
    static let maxAgeSeconds: TimeInterval = 24 * 60 * 60

    static var processedDirectory: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Caches", isDirectory: true)
        let dir = base.appendingPathComponent("MacToolkit/Processed", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func sanitizeBaseName(_ baseName: String) -> String {
        var sanitized = baseName
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .replacingOccurrences(of: "\r", with: "_")
            .replacingOccurrences(of: "\n", with: "_")
        while sanitized.hasPrefix(".") {
            sanitized.removeFirst()
        }
        sanitized = String(sanitized.prefix(180))
        return sanitized.isEmpty ? "file" : sanitized
    }

    static func uniqueURL(baseName: String, ext: String, subdirectory: String? = nil) -> URL {
        let fm = FileManager.default
        var root = processedDirectory
        if let subdirectory, !subdirectory.isEmpty {
            root = root.appendingPathComponent(subdirectory, isDirectory: true)
            try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        }
        let sanitized = sanitizeBaseName(baseName)
        let suffix = ext.isEmpty ? "" : ".\(ext)"
        var candidate = root.appendingPathComponent(sanitized + suffix)
        var counter = 1
        while fm.fileExists(atPath: candidate.path) {
            candidate = root.appendingPathComponent("\(sanitized)_\(counter)\(suffix)")
            counter += 1
        }
        return candidate
    }

    static func copyToPasteboard(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects(urls as [NSURL])
    }

    static func cacheSizeBytes() -> Int64 {
        let fm = FileManager.default
        let dir = processedDirectory
        guard let enumerator = fm.enumerator(
            at: dir,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
               values.isRegularFile == true,
               let size = values.fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    static func formattedCacheSize() -> String {
        let bytes = cacheSizeBytes()
        if bytes == 0 { return "0 KB" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    static func cleanupExpired() {
        let fm = FileManager.default
        let dir = processedDirectory
        let cutoff = Date().addingTimeInterval(-maxAgeSeconds)
        guard let items = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: []
        ) else { return }
        for item in items {
            if let values = try? item.resourceValues(forKeys: [.contentModificationDateKey]),
               let modified = values.contentModificationDate,
               modified < cutoff {
                try? fm.removeItem(at: item)
            }
        }
    }

    static func cleanupAll() {
        let fm = FileManager.default
        let dir = processedDirectory
        guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
        for item in items {
            try? fm.removeItem(at: item)
        }
    }

    static func cleanupOnExit() {
        cleanupAll()
    }
}
