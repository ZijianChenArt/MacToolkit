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
    static let popupPositionKey = "clipboard.popupPosition"

    @Published private(set) var items: [ClipboardItem] = []
    @Published private(set) var hotkeyRegistered = true
    @Published var hotkey: HotkeySpec {
        didSet {
            hotkey.save(forKey: Self.hotkeyDefaultsKey)
            if enabled { registerHotkey() }
        }
    }
    @Published var maxItems: Int {
        didSet {
            UserDefaults.standard.set(maxItems, forKey: Self.maxItemsKey)
            enforceLimit()
            store.saveIndexAsync(items)
        }
    }
    @Published var popupPosition: ClipboardPopupPosition {
        didSet { UserDefaults.standard.set(popupPosition.rawValue, forKey: Self.popupPositionKey) }
    }

    var onPinImage: ((NSImage, URL?) -> Void)?
    var onSendToShelf: (([URL]) -> Void)?
    var onToggleNotchClipboard: (() -> Bool)?
    var onShowNotchClipboard: (() -> Bool)?
    var onHideNotchClipboard: (() -> Void)?

    let store: ClipboardStore
    private var enabled = false
    private var pollTimer: Timer?
    private var lastChangeCount: Int
    private var skipChangeCount: Int?
    private var popupPanel: ClipboardPopupPanel?

    init(store: ClipboardStore = ClipboardStore()) {
        self.store = store
        let defaults = UserDefaults.standard
        defaults.register(defaults: [
            Self.maxItemsKey: 100,
            Self.popupPositionKey: ClipboardPopupPosition.nearCursor.rawValue
        ])
        self.hotkey = HotkeySpec.load(forKey: Self.hotkeyDefaultsKey, fallback: .defaultClipboard)
        self.maxItems = max(10, defaults.integer(forKey: Self.maxItemsKey))
        let posRaw = defaults.string(forKey: Self.popupPositionKey) ?? ClipboardPopupPosition.nearCursor.rawValue
        self.popupPosition = ClipboardPopupPosition(rawValue: posRaw) ?? .nearCursor
        self.lastChangeCount = NSPasteboard.general.changeCount
        self.items = store.loadIndex()
    }

    func setEnabled(_ on: Bool) {
        enabled = on
        if on {
            lastChangeCount = NSPasteboard.general.changeCount
            startPolling()
            registerHotkey()
        } else {
            stopPolling()
            hotkeyRegistered = true
            GlobalHotkeyCenter.shared.unregister(id: Self.hotkeyID)
            hidePopup()
        }
    }

    func stop() {
        enabled = false
        stopPolling()
        hotkeyRegistered = true
        GlobalHotkeyCenter.shared.unregister(id: Self.hotkeyID)
        hidePopup()
        store.flush()
    }

    private func registerHotkey() {
        hotkeyRegistered = GlobalHotkeyCenter.shared.register(id: Self.hotkeyID, spec: hotkey) { [weak self] in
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
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    private func checkPasteboard() {
        let pb = NSPasteboard.general
        let current = pb.changeCount
        guard current != lastChangeCount else { return }
        lastChangeCount = current
        if skipChangeCount == current {
            skipChangeCount = nil
            return
        }
        guard !ClipboardPrivacyFilter.shouldIgnore(pb) else { return }

        let frontApp = NSWorkspace.shared.frontmostApplication
        let appName = frontApp?.localizedName
        let bundleID = frontApp?.bundleIdentifier

        // 1. File URLs
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            let paths = urls.filter(\.isFileURL).map(\.path)
            if !paths.isEmpty {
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
            if let rawData {
                let storeRef = self.store
                Task { @MainActor [weak self] in
                    let hash = await Task.detached(priority: .userInitiated) {
                        ClipboardStore.sha256Hex(rawData)
                    }.value
                    guard let self else { return }
                    if let idx = self.items.firstIndex(where: { $0.kind == .image && $0.contentHash == hash }) {
                        var existing = self.items.remove(at: idx)
                        existing.timestamp = Date()
                        existing.sourceAppName = appName ?? existing.sourceAppName
                        self.items.insert(existing, at: 0)
                        self.sortAndPersist()
                        return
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
                        timestamp: Date(),
                        isPinned: false
                    )
                    self.insertItem(item)
                }
                return
            }
        }

        // 3. Text
        if let text = plainText, !text.isEmpty {
            insertOrPromoteText(text: text, appName: appName, bundleID: bundleID)
        }
    }

    private func insertOrPromoteText(text: String, appName: String?, bundleID: String?) {
        if let idx = items.firstIndex(where: { $0.kind == .text && $0.text == text }) {
            var existing = items.remove(at: idx)
            existing.timestamp = Date()
            existing.sourceAppName = appName ?? existing.sourceAppName
            items.insert(existing, at: 0)
            sortAndPersist()
            return
        }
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
            var existing = items.remove(at: idx)
            existing.timestamp = Date()
            items.insert(existing, at: 0)
            sortAndPersist()
            return
        }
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

    private func insertItem(_ item: ClipboardItem) {
        items.insert(item, at: 0)
        enforceLimit()
        sortAndPersist()
    }

    private func enforceLimit() {
        let pinned = items.filter(\.isPinned)
        var unpinned = items.filter { !$0.isPinned }.sorted { $0.timestamp > $1.timestamp }
        let allowedUnpinned = max(1, maxItems - pinned.count)
        if unpinned.count > allowedUnpinned {
            let dropped = unpinned.suffix(from: allowedUnpinned)
            for item in dropped {
                store.deleteAssets(for: item)
            }
            unpinned = Array(unpinned.prefix(allowedUnpinned))
        }
        items = pinned + unpinned
    }

    private func sortAndPersist() {
        items.sort { lhs, rhs in
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
            return lhs.timestamp > rhs.timestamp
        }
        store.saveIndexAsync(items)
    }

    func togglePin(_ id: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].isPinned.toggle()
        sortAndPersist()
    }

    func deleteItem(_ id: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        let removed = items.remove(at: idx)
        store.deleteAssets(for: removed)
        store.saveIndexAsync(items)
    }

    func clearUnpinned() {
        let toDelete = items.filter { !$0.isPinned }
        for item in toDelete { store.deleteAssets(for: item) }
        items.removeAll { !$0.isPinned }
        store.saveIndexAsync(items)
    }

    func clearAll() {
        for item in items { store.deleteAssets(for: item) }
        items.removeAll()
        store.saveIndexAsync(items)
        store.pruneOrphanedAssets(keeping: [])
    }

    func togglePopup() {
        if onToggleNotchClipboard?() == true { return }
        if let popupPanel, popupPanel.isVisible {
            hidePopup()
        } else {
            showPopup()
        }
    }

    func showPopup() {
        if onShowNotchClipboard?() == true { return }
        if popupPanel == nil {
            popupPanel = ClipboardPopupPanel(manager: self)
        }
        popupPanel?.present(position: popupPosition)
    }

    func hidePopup() {
        popupPanel?.dismiss()
        onHideNotchClipboard?()
    }

    func pasteItem(_ item: ClipboardItem, plainTextOnly: Bool = false) {
        let pb = NSPasteboard.general
        pb.clearContents()

        switch item.kind {
        case .text:
            if let text = item.text {
                pb.setString(text, forType: .string)
            }
        case .image:
            if plainTextOnly, let url = store.imageURL(for: item) {
                pb.setString(url.path, forType: .string)
            } else if let url = store.imageURL(for: item), let img = NSImage(contentsOf: url) {
                pb.writeObjects([img])
            }
        case .file:
            if plainTextOnly {
                pb.setString((item.filePaths ?? []).joined(separator: "\n"), forType: .string)
            } else {
                let urls = item.fileURLs
                pb.writeObjects(urls as [NSURL])
            }
        }

        skipChangeCount = pb.changeCount
        lastChangeCount = pb.changeCount
        hidePopup()

        guard CGPreflightPostEventAccess() else { return }
        Self.schedulePaste(attempts: 8)
    }

    private static func schedulePaste(attempts: Int) {
        let delay: TimeInterval = attempts == 8 ? 0.06 : 0.04
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            let flags = CGEventSource.flagsState(.hidSystemState)
            let blockingMods: CGEventFlags = [.maskShift, .maskAlternate, .maskControl]
            if !flags.intersection(blockingMods).isEmpty && attempts > 0 {
                schedulePaste(attempts: attempts - 1)
                return
            }
            simulateCommandV()
        }
    }

    func pinClipboardImage(_ item: ClipboardItem) {
        guard item.kind == .image,
              let url = store.imageURL(for: item),
              let image = NSImage(contentsOf: url) else { return }
        hidePopup()
        onPinImage?(image, url)
    }

    func sendClipboardItemToShelf(_ item: ClipboardItem) {
        switch item.kind {
        case .image:
            if let url = store.imageURL(for: item) {
                hidePopup()
                onSendToShelf?([url])
            }
        case .file:
            let existing = item.fileURLs.filter { FileManager.default.fileExists(atPath: $0.path) }
            if !existing.isEmpty {
                hidePopup()
                onSendToShelf?(existing)
            }
        case .text:
            if let text = item.text {
                let out = FileProcessorCache.uniqueURL(baseName: "剪贴板文本_\(Int(Date().timeIntervalSince1970))", ext: "txt")
                if (try? text.write(to: out, atomically: true, encoding: .utf8)) != nil {
                    hidePopup()
                    onSendToShelf?([out])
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

        // Test sha256Hex + saveImageData + cachedThumbnail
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
        guard store.cachedThumbnail(for: imgItem) != nil else { return false }
        return true
    }
}
