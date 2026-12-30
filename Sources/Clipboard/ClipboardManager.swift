import AppKit
import Carbon
import Combine
import CoreGraphics
import Foundation

@MainActor
final class ClipboardManager: ObservableObject {
    static let hotkeyID: UInt32 = 1002
    static let hotkeyDefaultsKey = "clipboard.hotkey"
    static let maxItemsKey = "clipboard.maxItems"

    private(set) var itemsRevision: UInt64 = 0
    @Published private(set) var items: [ClipboardItem] = [] {
        didSet { itemsRevision &+= 1 }
    }
    @Published private(set) var hotkeyRegistered = true
    @Published var hotkey: HotkeySpec {
        didSet {
            hotkey.save(forKey: Self.hotkeyDefaultsKey)
            if enabled { registerHotkey() }
        }
    }
    @Published var maxItems: Int {
        didSet {
            guard oldValue != maxItems else { return }
            UserDefaults.standard.set(maxItems, forKey: Self.maxItemsKey)
            enforceLimit()
        }
    }
    var isPinnedLimitReached: Bool {
        // Pinned records always precede the rest, including on a restored index.
        maxItems > 0 && items.count >= maxItems && items[maxItems - 1].isPinned
    }
    var onPinImage: ((NSImage, URL?) -> Void)?
    var onCollectToShelf: (([URL]) -> Void)?
    var onToggleNotchClipboard: (() -> Void)?
    var onShowNotchClipboard: (() -> Void)?
    var onHideNotchClipboard: (() -> Void)?

    let store: ClipboardStore
    private var enabled = false
    private var pollTimer: Timer?
    private var lastChangeCount = 0 // Snapshot the real count only when polling is enabled.
    private var generation: UInt64 = 0
    private var inFlightImageHashes = Set<String>()
    private var pasteWorkItem: DispatchWorkItem?
    private static let maxImageBytes = 50 * 1024 * 1024
    private static let maxTextChars = 2_000_000

    convenience init(store: ClipboardStore = ClipboardStore()) {
        let defaults = UserDefaults.standard
        defaults.register(defaults: [Self.maxItemsKey: 100])
        self.init(store: store,
                  hotkey: HotkeySpec.load(forKey: Self.hotkeyDefaultsKey, fallback: .defaultClipboard),
                  maxItems: max(10, defaults.integer(forKey: Self.maxItemsKey)))
    }

    private init(store: ClipboardStore, hotkey: HotkeySpec, maxItems: Int) {
        self.store = store
        self.hotkey = hotkey
        self.maxItems = maxItems
        let loaded = store.loadIndex(pruneOrphans: true)
        self.items = loaded.sorted(by: Self.precedes)
    }

    isolated deinit {
        pollTimer?.invalidate()
        pollTimer = nil
        pasteWorkItem?.cancel()
        pasteWorkItem = nil
    }

    func setEnabled(_ on: Bool) {
        enabled = on
        if on {
            lastChangeCount = NSPasteboard.general.changeCount
            startPolling()
            registerHotkey()
        } else {
            invalidateImageCaptures()
            pasteWorkItem?.cancel()
            pasteWorkItem = nil
            stopPolling()
            hotkeyRegistered = true
            GlobalHotkeyCenter.shared.unregister(id: Self.hotkeyID)
            hidePopup()
        }
    }

    func stop() {
        enabled = false
        invalidateImageCaptures()
        pasteWorkItem?.cancel()
        pasteWorkItem = nil
        stopPolling()
        hotkeyRegistered = true
        GlobalHotkeyCenter.shared.unregister(id: Self.hotkeyID)
        hidePopup()
        store.flush()
    }

    private func registerHotkey() {
        hotkeyRegistered = GlobalHotkeyCenter.shared.register(id: Self.hotkeyID, spec: hotkey, onRestore: { [weak self] restored in
            if let self, self.hotkeyRegistered != restored { self.hotkeyRegistered = restored }
        }) { [weak self] in
            self?.togglePopup()
        }
    }

    private func startPolling() {
        guard pollTimer == nil else { return }
        let timer = Timer(timeInterval: 0.4, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.checkPasteboard()
            }
        }
        timer.tolerance = 0.15
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    private func invalidateImageCaptures() {
        generation &+= 1
        inFlightImageHashes.removeAll()
    }

    private func checkPasteboard() {
        let pb = NSPasteboard.general
        let current = pb.changeCount
        guard current != lastChangeCount else { return }
        lastChangeCount = current
        guard !ClipboardPrivacyFilter.shouldIgnore(pb) else { return }

        let frontApp = NSWorkspace.shared.frontmostApplication
        let appName = frontApp?.localizedName
        let bundleID = frontApp?.bundleIdentifier

        // 1. File URLs
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            let paths = urls.filter(\.isFileURL).map(\.path)
            if !paths.isEmpty {
                guard pb.changeCount == current else { return }
                insertOrPromoteFile(paths: paths, appName: appName, bundleID: bundleID)
                return
            }
        }

        // 2. Image (when no plain text or image-primary paste)
        let hasImageType = pb.types?.contains(where: { $0 == .tiff || $0 == .png }) == true
        let plainText = pb.string(forType: .string)
        if hasImageType && (plainText == nil || plainText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true) {
            let rawData: Data?
            let isPNG: Bool
            if let png = pb.data(forType: .png) {
                rawData = png
                isPNG = true
            } else if let tiff = pb.data(forType: .tiff) {
                rawData = tiff
                isPNG = false
            } else {
                rawData = nil
                isPNG = false
            }
            if let rawData, rawData.count <= Self.maxImageBytes, pb.changeCount == current {
                let storeRef = self.store
                let capturedAt = Date()
                let expectedGen = self.generation
                Task { @MainActor [weak self] in
                    let hash = await Task.detached(priority: .userInitiated) {
                        ClipboardStore.sha256Hex(rawData)
                    }.value
                    guard let self, self.enabled, self.generation == expectedGen else { return }
                    if let idx = self.items.firstIndex(where: { $0.kind == .image && $0.contentHash == hash }) {
                        self.promote(idx, at: capturedAt, appName: appName, bundleID: bundleID)
                        return
                    }
                    guard !self.isPinnedLimitReached, self.inFlightImageHashes.insert(hash).inserted else { return }
                    defer {
                        if self.generation == expectedGen { self.inFlightImageHashes.remove(hash) }
                    }
                    let id = UUID()
                    let savedResult = await Task.detached(priority: .userInitiated) {
                        storeRef.saveImageData(rawData, isPNG: isPNG, id: id)
                    }.value
                    guard let saved = savedResult else { return }
                    let item = ClipboardItem(
                        id: id,
                        kind: .image,
                        text: nil,
                        imageFilename: saved.imageFile,
                        thumbnailFilename: saved.thumbFile,
                        imagePixelWidth: saved.width,
                        imagePixelHeight: saved.height,
                        contentHash: hash,
                        filePaths: nil,
                        sourceAppName: appName,
                        sourceBundleID: bundleID,
                        timestamp: capturedAt,
                        isPinned: false
                    )
                    guard self.enabled, self.generation == expectedGen else {
                        self.store.deleteAssets(for: item)
                        return
                    }
                    self.insertItem(item)
                }
                return
            }
        }

        // 3. Text
        if let text = plainText, !text.isEmpty, pb.changeCount == current, Self.fitsTextLimit(text) {
            insertOrPromoteText(text: text, appName: appName, bundleID: bundleID)
        }
    }

    private static func fitsTextLimit(_ text: String) -> Bool {
        // A character uses at least one byte. Only walk graphemes if the byte count is inconclusive.
        text.utf8.count <= maxTextChars ||
            text.index(text.startIndex, offsetBy: maxTextChars + 1, limitedBy: text.endIndex) == nil
    }

    private func insertOrPromoteText(text: String, appName: String?, bundleID: String?) {
        if let idx = items.firstIndex(where: { $0.kind == .text && $0.text == text }) {
            promote(idx, at: Date(), appName: appName, bundleID: bundleID)
            return
        }
        guard !isPinnedLimitReached else { return }
        let item = ClipboardItem(
            id: UUID(),
            kind: .text,
            text: text,
            imageFilename: nil,
            thumbnailFilename: nil,
            imagePixelWidth: nil,
            imagePixelHeight: nil,
            filePaths: nil,
            sourceAppName: appName,
            sourceBundleID: bundleID,
            timestamp: Date(),
            isPinned: false
        )
        insertItem(item)
    }

    private func insertOrPromoteFile(paths: [String], appName: String?, bundleID: String?) {
        if let idx = items.firstIndex(where: { $0.kind == .file && $0.filePaths == paths }) {
            promote(idx, at: Date(), appName: appName, bundleID: bundleID)
            return
        }
        guard !isPinnedLimitReached else { return }
        let item = ClipboardItem(
            id: UUID(),
            kind: .file,
            text: nil,
            imageFilename: nil,
            thumbnailFilename: nil,
            imagePixelWidth: nil,
            imagePixelHeight: nil,
            filePaths: paths,
            sourceAppName: appName,
            sourceBundleID: bundleID,
            timestamp: Date(),
            isPinned: false
        )
        insertItem(item)
    }

    nonisolated private static func precedes(_ lhs: ClipboardItem, _ rhs: ClipboardItem) -> Bool {
        if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
        return lhs.timestamp > rhs.timestamp
    }

    private func promote(_ index: Int, at date: Date, appName: String?, bundleID: String?) {
        var item = items[index]
        guard item.timestamp <= date else { return } // A slower image hash can finish out of order.
        item.timestamp = date
        item.sourceAppName = appName ?? item.sourceAppName
        item.sourceBundleID = bundleID ?? item.sourceBundleID
        insertItem(item, replacing: index)
    }

    private func insertItem(_ item: ClipboardItem, replacing index: Int? = nil) {
        // Keep the published list consistent throughout a copy, re-pin or async image completion.
        var next = items
        if let index { next.remove(at: index) }
        let position = next.firstIndex { !Self.precedes($0, item) } ?? next.endIndex
        next.insert(item, at: position)
        if index == nil {
            trimAndPublish(next)
        } else {
            // Unpinning a legacy over-limit record should not itself delete the record.
            items = next
            store.saveIndexAsync(next)
        }
    }

    private func enforceLimit() {
        guard items.count > maxItems else { return }
        trimAndPublish(items)
    }

    private func trimAndPublish(_ sorted: [ClipboardItem]) {
        var next = sorted
        var dropped: [ClipboardItem] = []
        if sorted.count > maxItems {
            let firstUnpinned = sorted.firstIndex { !$0.isPinned } ?? sorted.endIndex
            let limit = max(firstUnpinned, maxItems)
            dropped = Array(sorted[limit...])
            next.removeSubrange(limit...)
        }
        items = next
        store.saveIndexAsync(next, discarding: dropped)
    }

    func togglePin(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        var item = items[index]
        item.isPinned.toggle()
        insertItem(item, replacing: index)
    }

    func deleteItem(_ id: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        let removed = items.remove(at: idx)
        store.saveIndexAsync(items, discarding: [removed])
    }

    func clearUnpinned() {
        invalidateImageCaptures()
        guard let first = items.firstIndex(where: { !$0.isPinned }) else { return }
        let discarded = Array(items[first...])
        items.removeSubrange(first...)
        store.saveIndexAsync(items, discarding: discarded)
    }

    func clearAll() {
        invalidateImageCaptures()
        items.removeAll()
        store.saveIndexAsync(items, clearAll: true)
    }

    func togglePopup() {
        onToggleNotchClipboard?()
    }

    func showPopup() {
        onShowNotchClipboard?()
    }

    func hidePopup() {
        onHideNotchClipboard?()
    }

    func cachedPreview(for id: UUID) -> CGImage? {
        store.cachedPreview(for: id)
    }

    func preview(for item: ClipboardItem) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        if let image = cachedPreview(for: item.id) { return image }
        // A delete, history trim or clear may have happened while decoding.
        guard let image = await store.loadPreview(for: item), !Task.isCancelled,
              items.contains(where: { $0.id == item.id }) else { return nil }
        store.cachePreview(image, for: item.id)
        return image
    }

    func pasteItem(_ item: ClipboardItem, plainTextOnly: Bool = false) {
        pasteWorkItem?.cancel()
        pasteWorkItem = nil
        let pb = NSPasteboard.general
        var wrote = false

        switch item.kind {
        case .text:
            if let text = item.text {
                pb.clearContents()
                wrote = pb.setString(text, forType: .string)
            }
        case .image:
            if plainTextOnly, let url = store.imageURL(for: item) {
                pb.clearContents()
                wrote = pb.setString(url.path, forType: .string)
            } else if let url = store.imageURL(for: item), let pngData = try? Data(contentsOf: url) {
                let pbItem = NSPasteboardItem()
                guard pbItem.setData(pngData, forType: .png) else { return }
                pb.clearContents()
                wrote = pb.writeObjects([pbItem])
            }
        case .file:
            if plainTextOnly {
                let paths = (item.filePaths ?? []).joined(separator: "\n")
                if !paths.isEmpty {
                    pb.clearContents()
                    wrote = pb.setString(paths, forType: .string)
                }
            } else {
                let urls = item.fileURLs
                if !urls.isEmpty {
                    pb.clearContents()
                    wrote = pb.writeObjects(urls as [NSURL])
                }
            }
        }

        guard wrote else { return }
        lastChangeCount = pb.changeCount
        hidePopup()

        guard CGPreflightPostEventAccess(),
              let target = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return }
        schedulePaste(attempts: 8, expectedChangeCount: lastChangeCount, target: target)
    }

    private func schedulePaste(attempts: Int, expectedChangeCount: Int, target: pid_t) {
        let delay: TimeInterval = attempts == 8 ? 0.06 : 0.04
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pasteWorkItem = nil
            guard NSPasteboard.general.changeCount == expectedChangeCount,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == target else { return }
            let flags = CGEventSource.flagsState(.hidSystemState)
            let blockingMods: CGEventFlags = [.maskShift, .maskAlternate, .maskControl]
            // The nonactivating shelf can still own keyboard focus during its closing animation.
            if NSApp.keyWindow?.contentView is ShelfCanvas || !flags.intersection(blockingMods).isEmpty {
                if attempts > 0 {
                    self.schedulePaste(attempts: attempts - 1, expectedChangeCount: expectedChangeCount, target: target)
                }
                return
            }
            Self.simulateCommandV()
        }
        pasteWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func pinClipboardImage(_ item: ClipboardItem) {
        guard item.kind == .image,
              let url = store.imageURL(for: item),
              let image = NSImage(contentsOf: url) else { return }
        hidePopup()
        onPinImage?(image, url)
    }

    func collectClipboardItem(_ item: ClipboardItem) {
        switch item.kind {
        case .image:
            if let url = store.imageURL(for: item) {
                let out = FileProcessorCache.uniqueURL(baseName: "剪贴板图片_\(Int(Date().timeIntervalSince1970))", ext: "png")
                if (try? FileManager.default.copyItem(at: url, to: out)) != nil {
                    hidePopup()
                    onCollectToShelf?([out])
                }
            }
        case .file:
            let existing = item.fileURLs.filter { FileManager.default.fileExists(atPath: $0.path) }
            if !existing.isEmpty {
                hidePopup()
                onCollectToShelf?(existing)
            }
        case .text:
            if let text = item.text {
                let out = FileProcessorCache.uniqueURL(baseName: "剪贴板文本_\(Int(Date().timeIntervalSince1970))", ext: "txt")
                if (try? text.write(to: out, atomically: true, encoding: .utf8)) != nil {
                    hidePopup()
                    onCollectToShelf?([out])
                }
            }
        }
    }

    private static func simulateCommandV() {
        let source = CGEventSource(stateID: .privateState)
        let vKey = CGKeyCode(kVK_ANSI_V)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: vKey, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: vKey, keyDown: false) else {
            return
        }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    static func selfTest() -> Bool {
        guard ClipboardPrivacyFilter.shouldIgnore(typeNames: ["public.utf8-plain-text", "org.nspasteboard.ConcealedType"]),
              ClipboardPrivacyFilter.shouldIgnore(typeNames: ["org.nspasteboard.TransientType"]),
              ClipboardPrivacyFilter.shouldIgnore(typeNames: ["org.nspasteboard.AutoGeneratedType"]),
              !ClipboardPrivacyFilter.shouldIgnore(typeNames: ["public.utf8-plain-text"]) else {
            return false
        }
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("mactoolkit_cb_test_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let store = ClipboardStore(baseDirectory: tempDir)
        let sample = ClipboardItem(
            id: UUID(), kind: .text, text: "Hello MacToolkit",
            imageFilename: nil, thumbnailFilename: nil,
            imagePixelWidth: nil, imagePixelHeight: nil,
            filePaths: nil, sourceAppName: "Notes", sourceBundleID: "com.apple.Notes",
            timestamp: Date(), isPinned: true
        )
        store.saveIndexAsync([sample])
        store.flush()
        let loaded = store.loadIndex()
        guard loaded.count == 1, loaded[0].text == "Hello MacToolkit", loaded[0].isPinned else {
            return false
        }

        // Exercise the JPEG-to-bitmap path used by scrolling rows.
        let img = NSImage(size: NSSize(width: 64, height: 32), flipped: false) { rect in
            NSColor.systemTeal.setFill()
            rect.fill()
            return true
        }
        guard let tiff = img.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let pngData = rep.representation(using: .png, properties: [:]) else {
            return false
        }
        let h1 = ClipboardStore.sha256Hex(pngData)
        let h2 = ClipboardStore.sha256Hex(pngData)
        guard h1.count == 64, h1 == h2 else { return false }

        let imgID = UUID()
        guard let saved = store.saveImageData(pngData, isPNG: true, id: imgID),
              saved.width > 0, saved.height > 0 else {
            return false
        }
        let imgItem = ClipboardItem(
            id: imgID, kind: .image, text: nil,
            imageFilename: saved.imageFile, thumbnailFilename: saved.thumbFile,
            imagePixelWidth: saved.width, imagePixelHeight: saved.height,
            contentHash: h1,
            filePaths: nil, sourceAppName: "Test", sourceBundleID: "local.test",
            timestamp: Date(), isPinned: false
        )
        guard let thumb = saved.thumbFile,
              let preview = ClipboardPreviewLoader.decode(store.thumbnailsDirectory.appendingPathComponent(thumb)),
              preview.width == 64, preview.height == 32, preview.bitsPerPixel == 32 else { return false }
        store.cachePreview(preview, for: imgID)
        guard store.cachedPreview(for: imgID) === preview else { return false }
        guard ClipboardPrivacyFilter.shouldIgnore(typeNames: ["com.agilebits.onepassword"]),
              ClipboardPrivacyFilter.shouldIgnore(typeNames: ["org.nspasteboard.ConcealedType"]),
              imgItem.matches(query: "64x32"),
              sample.matches(query: "hello") else {
            return false
        }

        // Exercise the real history mutations without touching system preferences or the pasteboard.
        store.saveIndex([imgItem, sample])
        let manager = ClipboardManager(store: store, hotkey: .defaultClipboard, maxItems: 2)
        defer { store.flush() }
        guard manager.items.map(\.id) == [sample.id, imgItem.id] else { return false }
        let revision = manager.itemsRevision
        manager.insertOrPromoteFile(paths: ["/tmp/样本.TXT"], appName: nil, bundleID: nil)
        guard manager.itemsRevision == revision + 1, manager.items.count == 2,
              let file = manager.items.last, file.matches(query: "样本.txt") else { return false }
        manager.togglePin(file.id)
        manager.insertOrPromoteText(text: "full", appName: nil, bundleID: nil)
        store.flush()
        guard manager.isPinnedLimitReached, manager.items.count == 2,
              store.imageURL(for: imgItem) == nil, store.cachedPreview(for: imgID) == nil,
              store.loadIndex().map(\.id) == manager.items.map(\.id) else { return false }

        manager.togglePin(file.id)
        manager.insertOrPromoteText(text: "new", appName: nil, bundleID: nil)
        let previous = manager.items.last?.id
        manager.insertOrPromoteText(text: "new", appName: "Test", bundleID: nil)
        guard manager.items.last?.id == previous, manager.items.last?.sourceAppName == "Test" else { return false }
        let beforeClear = manager.generation
        manager.clearUnpinned()
        store.flush()
        guard manager.generation != beforeClear, store.loadIndex().map(\.id) == [sample.id] else { return false }

        // A failed decode must not turn a recoverable history into a permanent image deletion.
        let fixture = store.imagesDirectory.appendingPathComponent(saved.imageFile)
        do {
            try pngData.write(to: fixture)
            try Data("[".utf8).write(to: store.indexURL)
        } catch { return false }
        guard store.loadIndex(pruneOrphans: true).isEmpty else { return false }
        store.saveIndex([sample])
        _ = store.loadIndex(pruneOrphans: true)
        store.flush()
        guard store.imageURL(for: imgItem) != nil else { return false }
        manager.clearAll()
        store.flush()
        return store.imageURL(for: imgItem) == nil && store.loadIndex().isEmpty
    }
}
