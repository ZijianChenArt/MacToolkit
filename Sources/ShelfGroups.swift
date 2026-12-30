import AppKit
import UniformTypeIdentifiers

// Only the shelf owns groups. Members remain ordinary files, so the clipboard,
// file processors and drag pasteboard never receive a virtual folder.
final class ShelfGroup {
    let id: UUID
    var name: String
    var members: [ShelfFile] { didSet { revision &+= 1 } }
    var saved: Bool { didSet { revision &+= 1 } }
    var poses: [UUID: PinPose]
    var revision = 0
    var images: [ShelfFile] { members.filter(\.canFloat) }

    init(id: UUID = UUID(), name: String, members: [ShelfFile], saved: Bool = false, poses: [UUID: PinPose] = [:]) {
        self.id = id
        self.name = name
        self.members = members
        self.saved = saved
        self.poses = poses
    }

    static func distinct(_ files: [ShelfFile]) -> [ShelfFile] {
        var seen = Set<URL>()
        return files.filter { $0.group == nil && seen.insert($0.displayURL.standardizedFileURL).inserted }
    }
}

extension ShelfFile {
    // Never probe the parent of a Dock/cloud drop to decide which buttons to show.
    var canFloat: Bool {
        let u = displayURL
        guard group == nil, !u.hasDirectoryPath else { return false }
        return UTType(filenameExtension: u.pathExtension)?.conforms(to: .image) == true
    }
}

// The stored frame is global in AppKit points. Only remap if the display changes.
struct PinPose: Codable {
    let frame: CGRect
    let display: UInt32
    let screenFrame: CGRect
    let opacity: CGFloat
    let order: Int

    @MainActor init(window: PinWindow, order: Int) {
        frame = window.pinnedFrame
        let screen = window.screen ?? NSScreen.main
        display = screen?.materialDisplayID ?? 0
        screenFrame = screen?.frame ?? frame
        opacity = window.alphaValue
        self.order = order
    }

    func adjusted(to bounds: CGRect) -> CGRect {
        guard screenFrame.width > 0, screenFrame.height > 0, frame.width > 0, frame.height > 0 else { return .zero }
        if screenFrame == bounds && frame.intersects(bounds) { return frame }
        let scale = min(1, bounds.width / frame.width, bounds.height / frame.height)
        let w = (frame.width * scale).rounded(), h = (frame.height * scale).rounded()
        let x = bounds.minX + (frame.midX - screenFrame.minX) / screenFrame.width * bounds.width - w/2
        let y = bounds.minY + (frame.midY - screenFrame.minY) / screenFrame.height * bounds.height - h/2
        return CGRect(x: min(max(x.rounded(), bounds.minX), bounds.maxX - w),
                      y: min(max(y.rounded(), bounds.minY), bounds.maxY - h), width: w, height: h)
    }
}

extension NSScreen {
    var materialDisplayID: UInt32 { (deviceDescription[.init("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0 }
}

// Only explicit pins survive relaunch. Capture/clipboard/codec output belongs to
// the app cache, which is purged at quit. Preserve those bytes before committing.
final class ShelfGroupLibrary {
    let directory: URL
    init(directory: URL) { self.directory = directory }
    // A removed member may still be a loose file, or a live pin. Retire only
    // copies we know we created, after the session's last successful save.
    private var retired = Set<URL>()
    private var committed = Set<URL>()
    private var index: URL { directory.appendingPathComponent("Groups.json") }
    private var media: URL { directory.appendingPathComponent("Media", isDirectory: true) }
    private struct Entry: Codable {
        let id: UUID
        let url: URL
        let dock: Bool
        let pose: PinPose?
    }
    private struct Record: Codable {
        let id: UUID
        let name: String
        let members: [Entry]
    }

    func read() throws -> [ShelfGroup] {
        guard FileManager.default.fileExists(atPath: index.path) else { return [] }
        let records = try JSONDecoder().decode([Record].self, from: Data(contentsOf: index))
        var ids = Set<UUID>()
        let groups = try records.map { record in
            guard ids.insert(record.id).inserted, !record.members.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
            var poses = [UUID: PinPose]()
            let files = try record.members.map { entry -> ShelfFile in
                guard entry.url.isFileURL, ids.insert(entry.id).inserted else { throw CocoaError(.fileReadCorruptFile) }
                poses[entry.id] = entry.pose
                return ShelfFile(entry.url, fromDock: entry.dock, id: entry.id, pathOnly: true)
            }
            return ShelfGroup(id: record.id, name: record.name, members: files, saved: true, poses: poses)
        }
        committed = Set(records.flatMap { $0.members.map(\.url) })
        return groups
    }

    func cleanUpOnQuit() {
        let fm = FileManager.default
        guard (try? media.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false else { return }
        for url in retired.subtracting(committed) {
            let folder = url.deletingLastPathComponent()
            guard UUID(uuidString: folder.lastPathComponent) != nil,
                  folder.deletingLastPathComponent().standardizedFileURL == media.standardizedFileURL,
                  (try? folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
                  (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            try? fm.removeItem(at: url)
            _ = rmdir(folder.path) // only if empty
        }
        retired.removeAll()
    }

    func write(_ groups: [ShelfGroup]) throws {
        let fm = FileManager.default
        let saved = groups.filter(\.saved)
        guard !saved.isEmpty || fm.fileExists(atPath: index.path) else { return }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let cache = FileProcessorCache.processedDirectory.standardizedFileURL.path + "/"
        var copies = [UUID: URL]()
        let records = try saved.map { group -> Record in
            let entries = try group.members.map { file -> Entry in
                var url = file.displayURL
                if url.standardizedFileURL.path.hasPrefix(cache) {
                    let folder = media.appendingPathComponent(file.id.uuidString, isDirectory: true)
                    let copy = folder.appendingPathComponent(url.lastPathComponent)
                    if !fm.fileExists(atPath: copy.path) {
                        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                        let temp = folder.appendingPathComponent(".copy-" + UUID().uuidString)
                        defer { try? fm.removeItem(at: temp) }
                        try fm.copyItem(at: url, to: temp)
                        try fm.moveItem(at: temp, to: copy)
                    }
                    url = copy
                    copies[file.id] = copy
                }
                return Entry(id: file.id, url: url, dock: file.fromDock, pose: group.poses[file.id])
            }
            return Record(id: group.id, name: group.name, members: entries)
        }
        try JSONEncoder().encode(records).write(to: index, options: .atomic)
        let next = Set(records.flatMap { $0.members.map(\.url) })
        retired.formUnion(committed.subtracting(next).filter { $0.path.hasPrefix(media.path + "/") })
        committed = next
        // Use durable paths immediately, even when the user clears the cache
        // without restarting. Keep IDs so poses and visible pins remain bound.
        for group in saved where group.members.contains(where: { copies[$0.id] != nil }) {
            group.members = group.members.map { file in
                guard let url = copies[file.id] else { return file }
                return ShelfFile(url, fromDock: file.fromDock, id: file.id, pathOnly: true)
            }
        }
    }
}
