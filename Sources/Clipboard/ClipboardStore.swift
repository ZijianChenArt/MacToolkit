import AppKit
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

final class ClipboardStore: @unchecked Sendable {
    let baseDirectory: URL
    let imagesDirectory: URL
    let thumbnailsDirectory: URL
    let indexURL: URL
    private let ioQueue = DispatchQueue(label: "local.chen.mactoolkit.clipboard.io", qos: .utility)
    private let previewCache = NSCache<NSUUID, CGImage>()
    private let thumbnails = ClipboardPreviewLoader("thumbnails")
    private let icons = ClipboardPreviewLoader("icons")

    init(baseDirectory: URL? = nil) {
        let fm = FileManager.default
        if let baseDirectory {
            self.baseDirectory = baseDirectory
        } else {
            let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
            self.baseDirectory = appSupport.appendingPathComponent("MacToolkit/Clipboard", isDirectory: true)
        }
        self.imagesDirectory = self.baseDirectory.appendingPathComponent("images", isDirectory: true)
        self.thumbnailsDirectory = self.baseDirectory.appendingPathComponent("thumbs", isDirectory: true)
        self.indexURL = self.baseDirectory.appendingPathComponent("index.json")

        previewCache.countLimit = 200
        previewCache.totalCostLimit = 25 * 1024 * 1024

        try? fm.createDirectory(at: self.imagesDirectory, withIntermediateDirectories: true)
        try? fm.createDirectory(at: self.thumbnailsDirectory, withIntermediateDirectories: true)
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: self.baseDirectory.path)
    }

    func loadIndex(pruneOrphans: Bool = false) -> [ClipboardItem] {
        guard let data = try? Data(contentsOf: indexURL) else { return [] }
        do {
            let loaded = try JSONDecoder().decode([ClipboardItem].self, from: data)
            if pruneOrphans {
                ioQueue.async { [self] in
                    // An unreadable prior index may still be the only reference to these images.
                    guard let names = try? FileManager.default.contentsOfDirectory(atPath: baseDirectory.path),
                          !names.contains(where: { $0.hasPrefix("index.corrupt.") }) else { return }
                    pruneOrphanedAssets(keeping: loaded)
                }
            }
            return loaded
        } catch {
            let backup = baseDirectory.appendingPathComponent("index.corrupt.\(UUID().uuidString).json")
            try? FileManager.default.moveItem(at: indexURL, to: backup)
            return []
        }
    }

    private struct PendingIndex {
        var items: [ClipboardItem]
        var discardedImages: [ClipboardItem] = []
        var clearAll = false
    }
    private let pendingLock = NSLock()
    private var pendingIndex: PendingIndex?

    func saveIndex(_ items: [ClipboardItem]) {
        saveIndexAsync(items)
        flush()
    }

    func saveIndexAsync(_ items: [ClipboardItem], discarding removed: [ClipboardItem] = [], clearAll: Bool = false) {
        let discardedImages = removed.filter { $0.kind == .image }
        for item in removed where item.kind != .text { previewCache.removeObject(forKey: item.id as NSUUID) }
        if clearAll {
            previewCache.removeAllObjects()
        }
        // Keep only the newest waiting snapshot while the disk queue is busy.
        // Scheduling under the lock ensures flush() observes every accepted write.
        pendingLock.withLock {
            if pendingIndex == nil {
                pendingIndex = PendingIndex(items: items)
                ioQueue.async { [self] in writePendingIndex() }
            } else {
                pendingIndex?.items = items
            }
            pendingIndex?.discardedImages.append(contentsOf: discardedImages)
            if clearAll { pendingIndex?.clearAll = true }
        }
    }

    private func writePendingIndex() {
        let request = pendingLock.withLock {
            defer { pendingIndex = nil }
            return pendingIndex
        }
        guard let request, let data = try? JSONEncoder().encode(request.items) else { return }
        do {
            try data.write(to: indexURL, options: .atomic)
        } catch {
            // The previous on-disk index still needs its assets.
            return
        }
        if request.clearAll {
            pruneOrphanedAssets(keeping: request.items)
        } else {
            for item in request.discardedImages { removeAssets(for: item) }
        }
    }

    func flush() {
        ioQueue.sync {}
    }

    nonisolated static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    nonisolated func saveImageData(_ rawData: Data, isPNG: Bool, id: UUID) -> (imageFile: String, thumbFile: String?, width: Int, height: Int)? {
        // Serialize with startup cleanup and clear-all, never racing a new capture against an old index.
        ioQueue.sync { writeImageData(rawData, isPNG: isPNG, id: id) }
    }

    private func writeImageData(_ rawData: Data, isPNG: Bool, id: UUID) -> (imageFile: String, thumbFile: String?, width: Int, height: Int)? {
        let imageName = "\(id.uuidString).png"
        let thumbName = "\(id.uuidString).jpg"
        let imageURL = imagesDirectory.appendingPathComponent(imageName)
        let thumbURL = thumbnailsDirectory.appendingPathComponent(thumbName)

        guard let source = CGImageSourceCreateWithData(rawData as CFData, nil) else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        var width = (props?[kCGImagePropertyPixelWidth] as? Int) ?? 0
        var height = (props?[kCGImagePropertyPixelHeight] as? Int) ?? 0

        if isPNG {
            guard width > 0, height > 0 else { return nil }
            do {
                try rawData.write(to: imageURL, options: .atomic)
            } catch {
                return nil
            }
        } else {
            guard let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil),
                  cgImage.width > 0, cgImage.height > 0,
                  let dest = CGImageDestinationCreateWithURL(imageURL as CFURL, UTType.png.identifier as CFString, 1, nil) else {
                return nil
            }
            width = cgImage.width
            height = cgImage.height
            CGImageDestinationAddImage(dest, cgImage, nil)
            guard CGImageDestinationFinalize(dest) else { return nil }
        }

        var savedThumbName: String? = nil
        if let thumbCG = CGImageSourceCreateThumbnailAtIndex(source, 0, [
               kCGImageSourceCreateThumbnailFromImageAlways: true,
               kCGImageSourceCreateThumbnailWithTransform: true,
               kCGImageSourceThumbnailMaxPixelSize: 200
           ] as CFDictionary),
           let dest = CGImageDestinationCreateWithURL(thumbURL as CFURL, UTType.jpeg.identifier as CFString, 1, nil) {
            CGImageDestinationAddImage(dest, thumbCG, [kCGImageDestinationLossyCompressionQuality: 0.78] as CFDictionary)
            if CGImageDestinationFinalize(dest) {
                savedThumbName = thumbName
            }
        }

        return (imageName, savedThumbName, width, height)
    }

    func saveImage(_ image: NSImage, id: UUID) -> (imageFile: String, thumbFile: String?, width: Int, height: Int)? {
        guard let tiff = image.tiffRepresentation else { return nil }
        return saveImageData(tiff, isPNG: false, id: id)
    }

    func cachedPreview(for id: UUID) -> CGImage? {
        previewCache.object(forKey: id as NSUUID)
    }

    func cachePreview(_ image: CGImage, for id: UUID) {
        previewCache.setObject(image, forKey: id as NSUUID, cost: image.bytesPerRow * image.height)
    }

    func loadPreview(for item: ClipboardItem) async -> CGImage? {
        switch item.kind {
        case .image:
            let thumbnail = assetURL(item.thumbnailFilename, in: thumbnailsDirectory)
            let original = assetURL(item.imageFilename, in: imagesDirectory)
            return await thumbnails.thumbnail(thumbnail, fallback: original)
        case .file:
            guard let path = item.filePaths?.first else { return nil }
            return await icons.icon(forPath: path)
        case .text:
            return nil
        }
    }

    private func assetURL(_ name: String?, in directory: URL) -> URL? {
        guard let name, !name.isEmpty, name != ".", name != "..", !name.contains("/") else { return nil }
        return directory.appendingPathComponent(name, isDirectory: false)
    }

    func imageURL(for item: ClipboardItem) -> URL? {
        guard let url = assetURL(item.imageFilename, in: imagesDirectory) else { return nil }
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func deleteAssets(for item: ClipboardItem) {
        previewCache.removeObject(forKey: item.id as NSUUID)
        ioQueue.async { [self] in removeAssets(for: item) }
    }

    private func removeAssets(for item: ClipboardItem) {
        if let url = assetURL(item.imageFilename, in: imagesDirectory) {
            try? FileManager.default.removeItem(at: url)
        }
        if let url = assetURL(item.thumbnailFilename, in: thumbnailsDirectory) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func pruneOrphanedAssets(keeping items: [ClipboardItem]) {
        let keepImages = Set(items.compactMap(\.imageFilename))
        let keepThumbs = Set(items.compactMap(\.thumbnailFilename))
        for (directory, keeping) in [(imagesDirectory, keepImages), (thumbnailsDirectory, keepThumbs)] {
            guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { continue }
            for file in files where !keeping.contains(file.lastPathComponent) {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    func formattedStorageSizeAsync() async -> String {
        await withCheckedContinuation { cont in
            ioQueue.async { [self] in
                cont.resume(returning: self.formattedStorageSize())
            }
        }
    }

    func storageSizeBytes() -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: baseDirectory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]
        ) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            if let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
               values.isRegularFile == true,
               let size = values.fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    func formattedStorageSize() -> String {
        let bytes = storageSizeBytes()
        if bytes == 0 { return "0 KB" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

// Keep a slow decoder or an unavailable file volume off both the main thread
// and the history writer. Each queue runs one request at a time, skipping
// cancelled SwiftUI row tasks before doing any I/O.
actor ClipboardPreviewLoader {
    private let queue: DispatchSerialQueue
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    init(_ name: String) {
        queue = DispatchSerialQueue(label: "local.chen.mactoolkit.clipboard.\(name)", qos: .userInitiated)
    }

    func thumbnail(_ url: URL?, fallback: URL?) -> CGImage? {
        guard !Task.isCancelled else { return nil }
        if let url, let image = Self.decode(url) { return image }
        guard !Task.isCancelled, let fallback else { return nil }
        return Self.decode(fallback)
    }

    func icon(forPath path: String) -> CGImage? {
        guard !Task.isCancelled else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: path)
        var rect = CGRect(x: 0, y: 0, width: 96, height: 96)
        guard let image = icon.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
        return Self.bitmap(image)
    }

    static func decode(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: 128
              ] as CFDictionary) else { return nil }
        return bitmap(image)
    }

    // Do not let an ImageIO-backed provider reach Core Animation. Otherwise
    // committing a frame can wait on SwiftUI's background JPEG preparation.
    private static func bitmap(_ image: CGImage) -> CGImage? {
        let scale = min(1, 128.0 / Double(max(image.width, image.height)))
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}
