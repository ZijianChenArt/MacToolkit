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
    private let thumbnailCache = NSCache<NSString, NSImage>()
    private let iconCache = NSCache<NSString, NSImage>()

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

        self.thumbnailCache.countLimit = 200
        self.iconCache.countLimit = 200

        try? fm.createDirectory(at: self.imagesDirectory, withIntermediateDirectories: true)
        try? fm.createDirectory(at: self.thumbnailsDirectory, withIntermediateDirectories: true)
    }

    func loadIndex() -> [ClipboardItem] {
        guard let data = try? Data(contentsOf: indexURL),
              let items = try? JSONDecoder().decode([ClipboardItem].self, from: data) else {
            return []
        }
        return items
    }

    func saveIndex(_ items: [ClipboardItem]) {
        guard let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }

    func saveIndexAsync(_ items: [ClipboardItem]) {
        let snapshot = items
        let targetURL = indexURL
        ioQueue.async {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? data.write(to: targetURL, options: .atomic)
        }
    }

    func flush() {
        ioQueue.sync {}
    }

    nonisolated static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    nonisolated func saveImageData(_ rawData: Data, isPNG: Bool, id: UUID) -> (imageFile: String, thumbFile: String, width: Int, height: Int)? {
        let imageName = "\(id.uuidString).png"
        let thumbName = "\(id.uuidString).jpg"
        let imageURL = imagesDirectory.appendingPathComponent(imageName)
        let thumbURL = thumbnailsDirectory.appendingPathComponent(thumbName)

        guard let source = CGImageSourceCreateWithData(rawData as CFData, nil) else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        var width = (props?[kCGImagePropertyPixelWidth] as? Int) ?? 0
        var height = (props?[kCGImagePropertyPixelHeight] as? Int) ?? 0

        if isPNG {
            do {
                try rawData.write(to: imageURL, options: .atomic)
            } catch {
                return nil
            }
        } else {
            guard let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil),
                  let dest = CGImageDestinationCreateWithURL(imageURL as CFURL, UTType.png.identifier as CFString, 1, nil) else {
                return nil
            }
            width = cgImage.width
            height = cgImage.height
            CGImageDestinationAddImage(dest, cgImage, nil)
            guard CGImageDestinationFinalize(dest) else { return nil }
        }

        if let thumbCG = CGImageSourceCreateThumbnailAtIndex(source, 0, [
               kCGImageSourceCreateThumbnailFromImageAlways: true,
               kCGImageSourceCreateThumbnailWithTransform: true,
               kCGImageSourceThumbnailMaxPixelSize: 200
           ] as CFDictionary),
           let dest = CGImageDestinationCreateWithURL(thumbURL as CFURL, UTType.jpeg.identifier as CFString, 1, nil) {
            CGImageDestinationAddImage(dest, thumbCG, [kCGImageDestinationLossyCompressionQuality: 0.78] as CFDictionary)
            CGImageDestinationFinalize(dest)
        }

        return (imageName, thumbName, width, height)
    }

    func saveImage(_ image: NSImage, id: UUID) -> (imageFile: String, thumbFile: String, width: Int, height: Int)? {
        guard let tiff = image.tiffRepresentation else { return nil }
        return saveImageData(tiff, isPNG: false, id: id)
    }

    func cachedThumbnail(for item: ClipboardItem) -> NSImage? {
        let key = item.id.uuidString as NSString
        if let cached = thumbnailCache.object(forKey: key) {
            return cached
        }
        guard let url = thumbnailURL(for: item), let image = NSImage(contentsOf: url) else {
            return nil
        }
        thumbnailCache.setObject(image, forKey: key)
        return image
    }

    func cachedFileIcon(forPath path: String) -> NSImage {
        let key = path as NSString
        if let cached = iconCache.object(forKey: key) {
            return cached
        }
        let icon = NSWorkspace.shared.icon(forFile: path)
        iconCache.setObject(icon, forKey: key)
        return icon
    }

    func imageURL(for item: ClipboardItem) -> URL? {
        guard let name = item.imageFilename else { return nil }
        let url = imagesDirectory.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func thumbnailURL(for item: ClipboardItem) -> URL? {
        if let name = item.thumbnailFilename {
            let url = thumbnailsDirectory.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return imageURL(for: item)
    }

    func deleteAssets(for item: ClipboardItem) {
        thumbnailCache.removeObject(forKey: item.id.uuidString as NSString)
        let fm = FileManager.default
        if let name = item.imageFilename {
            try? fm.removeItem(at: imagesDirectory.appendingPathComponent(name))
        }
        if let name = item.thumbnailFilename {
            try? fm.removeItem(at: thumbnailsDirectory.appendingPathComponent(name))
        }
    }

    func pruneOrphanedAssets(keeping items: [ClipboardItem]) {
        thumbnailCache.removeAllObjects()
        iconCache.removeAllObjects()
        let fm = FileManager.default
        let keepImages = Set(items.compactMap(\.imageFilename))
        let keepThumbs = Set(items.compactMap(\.thumbnailFilename))
        if let files = try? fm.contentsOfDirectory(at: imagesDirectory, includingPropertiesForKeys: nil) {
            for file in files where !keepImages.contains(file.lastPathComponent) {
                try? fm.removeItem(at: file)
            }
        }
        if let files = try? fm.contentsOfDirectory(at: thumbnailsDirectory, includingPropertiesForKeys: nil) {
            for file in files where !keepThumbs.contains(file.lastPathComponent) {
                try? fm.removeItem(at: file)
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

    func formattedStorageSizeAsync() async -> String {
        let store = self
        return await Task.detached(priority: .utility) {
            store.formattedStorageSize()
        }.value
    }
}
