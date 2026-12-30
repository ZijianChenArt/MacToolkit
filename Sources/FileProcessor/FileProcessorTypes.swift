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
        case .ffmpegNotFound: return "未检测到 ffmpeg。可在「设置 → 暂存盘」中指定路径，或通过 Homebrew 安装：brew install ffmpeg"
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

enum NotchDrawerMode: Equatable {
    case imageFormat
    case imageCompress
    case videoFormat
    case videoCompress
    case audioFormat
    case archiveFormat
    case aiQuota

    var height: CGFloat {
        switch self {
        case .imageFormat, .videoFormat, .audioFormat, .archiveFormat, .videoCompress: return 32
        case .imageCompress: return 28 + 7 + 28
        case .aiQuota: return 56 + 7 + 24 // cards, gap, footer
        }
    }

    var action: FileProcessAction? {
        switch self {
        case .imageFormat, .videoFormat, .audioFormat: return .convertFormat
        case .imageCompress, .videoCompress: return .compressSize
        case .archiveFormat: return .cleanZip
        case .aiQuota: return nil
        }
    }
}

enum FileProcessAction: String, CaseIterable, Identifiable {
    case makeGroup, addToGroup, showPins, collectPins
    case convertFormat
    case compressSize
    case cleanZip
    case pinImage
    case splitPDFToImages
    case mergePDF
    case removeBackground

    var id: String { rawValue }

    var title: String {
        switch self {
        case .makeGroup: return "组成素材组"
        case .addToGroup: return "加入素材组"
        case .showPins: return "展开贴图"
        case .collectPins: return "收到暂存盘"
        case .convertFormat: return "转换格式"
        case .compressSize: return "压缩大小"
        case .cleanZip: return "打包压缩"
        case .pinImage: return "悬浮贴图"
        case .splitPDFToImages: return "转为图片"
        case .mergePDF: return "合并 PDF"
        case .removeBackground: return "一键抠图"
        }
    }

    var symbol: String {
        switch self {
        case .makeGroup, .addToGroup: return "square.stack.3d.up"
        case .showPins: return "rectangle.on.rectangle.angled"
        case .collectPins: return "tray.and.arrow.down"
        case .convertFormat: return "arrow.triangle.2.circlepath"
        case .compressSize: return "arrow.down.right.and.arrow.up.left"
        case .cleanZip: return "archivebox"
        case .pinImage: return "pip.enter"
        case .splitPDFToImages: return "photo.stack"
        case .mergePDF: return "doc.on.doc"
        case .removeBackground: return "person.crop.rectangle"
        }
    }

    var hint: String {
        switch self {
        case .makeGroup: return "组成素材组，保留原文件位置"
        case .addToGroup: return "将所选文件加入素材组"
        case .showPins: return "展开贴图，其他文件留在组内"
        case .collectPins: return "收到暂存盘，记住每张贴图的位置"
        case .convertFormat: return "展开格式选项，一键转换目标格式"
        case .compressSize: return "展开压缩选项，减小文件体积"
        case .cleanZip: return "展开压缩包格式，支持 ZIP / 7Z / TAR.GZ / TAR.XZ"
        case .pinImage: return "将图片置顶悬浮在所有桌面与全屏上方"
        case .splitPDFToImages: return "将 PDF 每一页导出为高清 PNG 图片"
        case .mergePDF: return "按顺序合并多份 PDF 文档"
        case .removeBackground: return "本地 AI 自动抠出主体并导出透明 PNG"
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
        guard !url.hasDirectoryPath else { return false }
        let type = utType(for: url)
        if type.conforms(to: .movie) || type.conforms(to: .video) || type.conforms(to: .mpeg4Movie) {
            return true
        }
        let videoExts: Set<String> = ["mp4", "mov", "m4v", "mkv", "avi", "webm", "flv", "wmv", "ts", "mts"]
        return videoExts.contains(url.pathExtension.lowercased())
    }

    static func isAudio(_ url: URL) -> Bool {
        guard !url.hasDirectoryPath, !isVideo(url) else { return false }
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
        if urls.allSatisfy(isVideo) { return .video }
        if urls.allSatisfy(isAudio) { return .audio }
        return .general
    }

    static func actions(for urls: [URL]) -> [FileProcessAction] {
        guard !urls.isEmpty else { return [] }
        switch category(for: urls) {
        case .singleImage:
            return [.convertFormat, .compressSize, .pinImage, .cleanZip]
        case .multiImage:
            return [.convertFormat, .compressSize, .cleanZip]
        case .singlePDF:
            return [.splitPDFToImages, .cleanZip]
        case .multiPDF:
            return [.mergePDF, .cleanZip]
        case .video:
            return [.convertFormat, .compressSize, .cleanZip]
        case .audio:
            return [.convertFormat, .cleanZip]
        case .general:
            return [.cleanZip]
        }
    }

    static func drawerMode(for action: FileProcessAction, urls: [URL]) -> NotchDrawerMode? {
        guard !urls.isEmpty else { return nil }
        if action == .cleanZip {
            return .archiveFormat
        }
        switch (action, category(for: urls)) {
        case (.convertFormat, .singleImage), (.convertFormat, .multiImage):
            return .imageFormat
        case (.compressSize, .singleImage), (.compressSize, .multiImage):
            return .imageCompress
        case (.convertFormat, .video):
            return .videoFormat
        case (.compressSize, .video):
            return .videoCompress
        case (.convertFormat, .audio):
            return .audioFormat
        default:
            return nil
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

    private static let uniqueURLLock = NSLock()

    static func sanitizeBaseName(_ baseName: String) -> String {
        var sanitized = baseName.unicodeScalars.map { scalar -> String in
            if scalar.value < 0x20 || scalar.value == 0x7F || scalar == "/" || scalar == ":" {
                return "_"
            }
            return String(scalar)
        }.joined()
        while sanitized.hasPrefix(".") {
            sanitized.removeFirst()
        }
        let maxUTF8Bytes = 180
        var used = 0
        var truncated = ""
        for scalar in sanitized.unicodeScalars {
            let cost = scalar.utf8.count
            if used + cost > maxUTF8Bytes { break }
            truncated.unicodeScalars.append(scalar)
            used += cost
        }
        return truncated.isEmpty ? "file" : truncated
    }

    static func uniqueURL(baseName: String, ext: String, subdirectory: String? = nil) -> URL {
        uniqueURLLock.lock()
        defer { uniqueURLLock.unlock() }
        let fm = FileManager.default
        var root = processedDirectory
        if let subdirectory, !subdirectory.isEmpty {
            let parts = subdirectory.split(separator: "/").compactMap { part -> String? in
                let s = String(part)
                guard s != "." && s != ".." && !s.isEmpty else { return nil }
                return sanitizeBaseName(s)
            }
            for part in parts {
                root = root.appendingPathComponent(part, isDirectory: true)
            }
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
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]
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

    static func discardOutputs(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let root = processedDirectory.standardizedFileURL.path + "/"
        for url in urls where url.isFileURL && url.standardizedFileURL.path.hasPrefix(root) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    static func cleanup(olderThan cutoff: Date, in directory: URL = processedDirectory) {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .creationDateKey, .attributeModificationDateKey]
        guard let items = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys)) else { return }
        for item in items {
            // A capture or conversion may have started after cleanup was queued.
            // A copy may inherit both modification and creation dates. Its last
            // metadata change also has to predate the cleanup request.
            guard let values = try? item.resourceValues(forKeys: keys),
                  let modified = values.contentModificationDate, modified < cutoff,
                  let created = values.creationDate, created < cutoff,
                  let changed = values.attributeModificationDate, changed < cutoff else { continue }
            try? fm.removeItem(at: item)
        }
    }

    static func cleanupOnExit() {
        cleanup(olderThan: .distantFuture)
    }
}
