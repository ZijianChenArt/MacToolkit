
import SwiftUI

// Appended to a temporary copy of ClipboardStore.swift by run-shelf.sh.
private extension ClipboardPreviewLoader {
    nonisolated func hold(until gate: DispatchSemaphore) {
        queue.async {
            precondition(!Thread.isMainThread)
            precondition(gate.wait(timeout: .now() + 12) == .success, "stalled while waiting for UI")
        }
    }
}

private extension ClipboardStore {
    func holdThumbnails(until gate: DispatchSemaphore) { thumbnails.hold(until: gate) }
}

@main @MainActor
private enum ClipboardScrollTests {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do { try await run() }
            catch { print("FAIL", error); exit(1) }
            exit(0)
        }
        app.run()
    }

    static func scrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        for child in view.subviews {
            if let scroll = scrollView(in: child) { return scroll }
        }
        return nil
    }

    static func run() async throws {
        precondition(ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] == CommandLine.arguments[1])
        typealias Tier = GlassAppearance.Quality
        let initial = GlassAppearance.shared
        precondition(initial.quality == Tier.machineDefault && !initial.usesEdgeBlur && initial.usesButtonGlass)
        precondition(UserDefaults.standard.object(forKey: GlassAppearance.qualityKey) == nil)
        for model in ["MacBookAir10,1", "Mac14,2", "Mac14,15", "Mac15,12", "Mac15,13",
                      "Mac16,12", "Mac16,13", "Mac17,3", "Mac17,4"] {
            precondition(Tier.recommended(productName: nil, model: model) == .low)
        }
        for model in ["MacBookPro17,1", "Mac14,7", "Mac15,3", "Mac16,1", "Mac17,2", "Mac17,6"] {
            precondition(Tier.recommended(productName: nil, model: model) == .high)
        }
        precondition(Tier.recommended(productName: "MacBook Air (13-inch)", model: "Mac99,1") == .low)
        precondition(Tier.recommended(productName: "MacBook Pro (14-inch)", model: "Mac99,2") == .high)
        precondition(Tier.recommended(productName: nil, model: nil) == .high)
        print("PASS MacBook Air defaults to performance, Pro to quality, local default", initial.quality.title)
        precondition(GlassAppearance.Quality.allCases.map(\.title) == ["性能档", "质量档"])
        let defaults = UserDefaults.standard
        for saved in ["medium", "high", "low"] {
            defaults.set(saved, forKey: GlassAppearance.qualityKey)
            defaults.removeObject(forKey: GlassAppearance.edgeBlurKey)
            let restored = GlassAppearance()
            precondition(restored.lightweight == (saved == "low") && restored.usesEdgeBlur == (saved == "high"))
            precondition(defaults.string(forKey: GlassAppearance.qualityKey) == saved)
            restored.quality = .low
            precondition(!restored.usesEdgeBlur)
            let reopened = GlassAppearance()
            reopened.quality = .high
            precondition(reopened.usesEdgeBlur == (saved != "medium"))
        }
        defaults.removeObject(forKey: GlassAppearance.qualityKey)
        defaults.removeObject(forKey: GlassAppearance.edgeBlurKey)
        defaults.removeObject(forKey: GlassAppearance.lowTrayGlassKey)
        // Choose the test tier only after resetting the migration fixtures.
        // Otherwise clearing the stored choice reverts an Air to performance.
        initial.quality = .high
        initial.lowTrayGlass = false
        precondition(GlassAppearance().quality == .high)
        print("PASS two tray tiers preserve all three legacy modes and remember edge blur independently")
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let store = ClipboardStore(baseDirectory: root)
        let file = root.appendingPathComponent("sample.txt")
        try Data("fixture".utf8).write(to: file)
        let source = NSImage(size: NSSize(width: 1200, height: 600), flipped: false) { rect in
            NSColor.systemTeal.setFill()
            rect.fill()
            return true
        }
        let png = NSBitmapImageRep(data: source.tiffRepresentation!)!.representation(using: .png, properties: [:])!
        let records: [ClipboardItem] = (0..<100).map { index in
            let id = UUID()
            let time = Date(timeIntervalSince1970: Double(500 - index))
            if index % 2 == 0 {
                let saved = store.saveImageData(png, isPNG: true, id: id)!
                return ClipboardItem(id: id, kind: .image, imageFilename: saved.imageFile,
                                     thumbnailFilename: saved.thumbFile, timestamp: time, isPinned: false)
            }
            if index % 10 == 1 {
                // Deleting the first image below moves this file to the top.
                return ClipboardItem(id: id, kind: .file, filePaths: [file.path],
                                     sourceAppName: index == 1 ? "访达" : nil, timestamp: time, isPinned: false)
            }
            return ClipboardItem(id: id, kind: .text, text: "sample \(index)", timestamp: time, isPinned: false)
        }
        try FileManager.default.removeItem(at: store.thumbnailsDirectory.appendingPathComponent(records[4].thumbnailFilename!))
        try Data("bad".utf8).write(to: store.thumbnailsDirectory.appendingPathComponent(records[6].thumbnailFilename!))
        store.saveIndex(records)
        let manager = ClipboardManager(store: store)
        let state = ClipboardPopupState()
        let panel = NSPanel(contentRect: NSRect(x: 60, y: 60, width: 590, height: 290),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.ignoresMouseEvents = true
        panel.alphaValue = 0.02
        panel.hasShadow = false
        defer { panel.orderOut(nil); store.flush() }

        let chrome = NotchChromeModel()
        func show(headerReach: CGFloat = ClipboardEdges.topInset(cameraHeight: 0)) async throws -> NSScrollView {
            panel.contentView = FirstMouseHostingView(rootView: NotchClipboardView(
                manager: manager, state: state, chromeModel: chrome, listHeight: 200, headerReach: headerReach, onDismiss: {}))
            panel.orderFrontRegardless()
            try await Task.sleep(for: .milliseconds(300))
            let scroll = scrollView(in: panel.contentView!)!
            let insets = scroll.contentInsets
            let footer = ShelfLayout.clipboardGap + ShelfLayout.mainControl + ShelfLayout.verticalInset
            precondition(insets.bottom == footer, "fade must reach the bottom of the glass")
            precondition(abs(scroll.bounds.height - insets.top - insets.bottom - 200) < 1,
                         "extending the fade must not shorten the list")
            return scroll
        }
        func checkFadeOnly(in scroll: NSScrollView) {
            precondition(scroll.contentFilters.isEmpty && scroll.contentView.contentFilters.isEmpty)
            for view in [scroll] + scroll.subviews {
                precondition(!view.backgroundFilters.contains { $0.name == "CIMaskedVariableBlur" },
                             "clipboard should fade without scrolling blur on both displays")
            }
        }
        let gate = DispatchSemaphore(value: 0)
        store.holdThumbnails(until: gate)
        let first = try await show()
        precondition(store.cachedPreview(for: records[0].id) == nil)
        precondition(store.cachedPreview(for: records[1].id) != nil, "icon waited for image queue")
        let start = first.contentView.bounds.minY
        checkFadeOnly(in: first)
        state.motion.update(.init(phase: 0.3, weight: 1))
        for _ in 0..<20 {
            let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                wheel1: -64, wheel2: 0, wheel3: 0)!
            first.scrollWheel(with: NSEvent(cgEvent: event)!)
            try await Task.sleep(for: .milliseconds(18))
            checkFadeOnly(in: first)
        }
        state.motion.update(.init())
        try await Task.sleep(for: .milliseconds(160))
        checkFadeOnly(in: first)
        state.motion.update(.init(retreat: 0.25))
        try await Task.sleep(for: .milliseconds(45))
        checkFadeOnly(in: first)
        state.motion.update(.init())
        print("PASS floating clipboard has no edge blur during motion, scroll or idle")
        let travel = first.contentView.bounds.minY - start
        precondition(travel > 400, "wheel events did not move the list")
        let floatingClip = first.contentView
        let endY = floatingClip.documentRect.maxY + first.contentInsets.bottom - floatingClip.bounds.height
        floatingClip.scroll(to: NSPoint(x: 0, y: endY))
        first.reflectScrolledClipView(floatingClip)
        try await Task.sleep(for: .milliseconds(160))
        precondition(abs(floatingClip.bounds.maxY - floatingClip.documentRect.maxY - first.contentInsets.bottom) < 2,
                     "last floating row should clear the footer")
        checkFadeOnly(in: first)
        print("PASS floating fade reaches glass bottom and last row clears footer")
        state.query = "sample 93"
        try await Task.sleep(for: .milliseconds(160))
        precondition(state.selectedID == records[93].id)
        manager.deleteItem(records[0].id)
        store.flush()
        panel.orderOut(nil)
        panel.contentView = nil
        gate.signal()
        print("PASS blocked decoder, wheel travel \(travel) pt, file icon, search, delete, dismiss")

        state.query = ""
        let reach = ClipboardEdges.topInset(cameraHeight: 38)
        let scroll = try await show(headerReach: reach)
        let clip = scroll.contentView
        let top = scroll.contentInsets.top, bottom = scroll.contentInsets.bottom
        precondition(top == reach && bottom == ClipboardEdges.footer)
        checkFadeOnly(in: scroll)
        let startOrigin = clip.bounds.origin
        func jump(_ dy: CGFloat) {
            clip.scroll(to: .init(x: startOrigin.x, y: startOrigin.y + dy))
            scroll.reflectScrolledClipView(clip)
            checkFadeOnly(in: scroll)
        }
        state.motion.update(.init(phase: 0.3, weight: 1))
        checkFadeOnly(in: scroll)
        jump(24)
        try await Task.sleep(for: .milliseconds(45))
        jump(48)
        state.motion.update(.init())
        try await Task.sleep(for: .milliseconds(48))
        checkFadeOnly(in: scroll)
        try await Task.sleep(for: .milliseconds(60))
        checkFadeOnly(in: scroll)
        state.motion.update(.init(retreat: 0.25))
        jump(0)
        try await Task.sleep(for: .milliseconds(160))
        checkFadeOnly(in: scroll)
        state.motion.update(.init())
        checkFadeOnly(in: scroll)
        print("PASS notch clipboard has no edge blur during motion, scroll or idle")
        // Reverse before hover resumes and check that no delayed effect appears.
        for remaining: CGFloat in [30, 19, 11, 5, 0, 5, 11, 19, 30] {
            let end = clip.documentRect.maxY + bottom - clip.bounds.height
            jump(end - remaining - startOrigin.y)
            try await Task.sleep(for: .milliseconds(16))
            checkFadeOnly(in: scroll)
        }
        jump(0)
        var worst: TimeInterval = 0
        for pass in 0..<6 {
            for step in 0...60 {
                let t = ProcessInfo.processInfo.systemUptime
                let fraction = CGFloat(pass.isMultiple(of: 2) ? step : 60 - step) / 60
                clip.scroll(to: NSPoint(x: 0, y: (clip.documentRect.height + top + bottom - clip.bounds.height) * fraction - top))
                scroll.reflectScrolledClipView(clip)
                try await Task.sleep(for: .milliseconds(16))
                checkFadeOnly(in: scroll)
                worst = max(worst, ProcessInfo.processInfo.systemUptime - t)
            }
            let atEnd = pass.isMultiple(of: 2)
            precondition(atEnd ? clip.bounds.maxY >= clip.documentRect.maxY + bottom - 2 : clip.bounds.minY <= -top + 2)
        }
        try await Task.sleep(for: .milliseconds(180))
        checkFadeOnly(in: scroll)
        print("PASS notch fade reaches glass bottom and last row clears footer")
        let loaded = records.filter { $0.kind == .image && store.cachedPreview(for: $0.id) != nil }
        print("6 passes, \(loaded.count) image previews, longest UI step \(Int(worst * 1000)) ms")
        precondition(worst < 0.5 && loaded.count >= 40)
        precondition(store.cachedPreview(for: records[0].id) == nil)
        for index in [2, 4, 6] {
            let image = await manager.preview(for: records[index])
            precondition(image?.width == 128 && image?.height == 64 && image?.bitsPerPixel == 32)
        }
        let original = try Data(contentsOf: store.imageURL(for: records[4])!)
        precondition(original == png)
        let appearance = GlassAppearance.shared
        let savedLevel = appearance.level
        func setTier(_ value: GlassAppearance.Quality, blur: Bool? = nil) async throws -> NSScrollView {
            if let blur { appearance.qualityEdgeBlur = blur }
            appearance.quality = value
            try await Task.sleep(for: .milliseconds(240))
            precondition(GlassAppearance().quality == value && appearance.level == savedLevel)
            precondition(GlassAppearance().qualityEdgeBlur == appearance.qualityEdgeBlur)
            return scrollView(in: panel.contentView!)!
        }
        func verifyHigh(_ view: NSScrollView) {
            let count = view.subviews.flatMap(\.backgroundFilters).filter { $0.name == "CIMaskedVariableBlur" }.count
            precondition(count == (NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency ? 0 : 2))
        }
        let high = try await setTier(.high, blur: true)
        verifyHigh(high)
        high.contentView.scroll(to: .init(x: 0, y: 220))
        high.reflectScrolledClipView(high.contentView)
        verifyHigh(high)
        chrome.aiQuotaSnapshots = [.notDetected(.codex)]
        let standard = ClipboardEdges.BottomFade.standard, expanded = ClipboardEdges.BottomFade.withQuota
        precondition(standard.height == bottom - ShelfLayout.clipboardGap + 6)
        precondition(expanded.height == standard.height + ShelfLayout.drawerExtra(.aiQuota))
        for fade in [standard, expanded] {
            precondition(fade.stops.last?.y == fade.height && fade.stops.last?.opacity == 0)
            precondition(fade.stops.dropLast().allSatisfy { $0.opacity > 0 })
        }
        func drawer(_ open: Bool, in list: NSScrollView) async throws {
            let y = list.contentView.bounds.minY
            withAnimation(.easeOut(duration: 0.19)) { chrome.activeDrawer = open ? .aiQuota : nil }
            try await Task.sleep(for: .milliseconds(320))
            let fade = open ? expanded : standard
            precondition(scrollView(in: panel.contentView!) === list)
            precondition(list.contentInsets.bottom == fade.inset)
            precondition(abs(list.bounds.height - list.contentInsets.top - fade.inset - 200) < 1)
            precondition(abs(list.contentView.bounds.minY - y) < 1, "quota toggle moved the clipboard")
        }
        try await drawer(true, in: high)
        verifyHigh(high)
        try await drawer(false, in: high)
        high.contentView.scroll(to: .init(x: 0, y: high.contentView.documentRect.maxY + bottom - high.bounds.height))
        high.reflectScrolledClipView(high.contentView)
        try await Task.sleep(for: .milliseconds(180))
        try await drawer(true, in: high)
        try await drawer(false, in: high)
        let faded = try await setTier(.high, blur: false)
        checkFadeOnly(in: faded)
        precondition(faded === high && faded.contentView.bounds.minY > 0)
        // Just short of the bottom AppKit can't rely on its end-of-document anchor.
        faded.contentView.scroll(to: .init(x: 0, y: faded.contentView.documentRect.maxY + bottom - faded.bounds.height - 6))
        faded.reflectScrolledClipView(faded.contentView)
        try await Task.sleep(for: .milliseconds(150))
        try await drawer(true, in: faded)
        try await drawer(false, in: faded)
        print("PASS changing edge blur preserves the quality list and its scroll position")
        verifyHigh(try await setTier(.high, blur: true))
        let flat = try await setTier(.low)
        precondition(!appearance.usesEdgeBlur && appearance.qualityEdgeBlur)
        precondition(flat is FlatHistoryScroll && appearance.flatControls)
        precondition(appearance.reduceMotion == NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        checkFadeOnly(in: flat)
        precondition(flat.contentInsets.bottom == bottom && flat.contentView.bounds.height == 200 + bottom)
        let footerPoint = flat.convert(NSPoint(x: 100, y: 220), to: flat.superview)
        precondition(flat.hitTest(footerPoint) == nil, "fading records must never intercept footer clicks")
        precondition(flat.verticalScroller!.frame.height <= 200)
        let doc = flat.documentView!
        precondition(doc.frame.height > 5000 && (4...20).contains(doc.subviews.count))
        state.selectedID = manager.items[0].id
        try await Task.sleep(for: .milliseconds(165))
        flat.contentView.scroll(to: .zero)
        flat.reflectScrolledClipView(flat.contentView)
        let animated = doc.subviews.sorted { $0.frame.minY < $1.frame.minY }
        let frames = animated.map(\.frame)
        state.motion.update(.init(rows: 10, rowsOpacity: 0.9, phase: 0.30, weight: 1, lightweight: true))
        let firstCard = animated[0].layer!, nextCard = animated[1].layer!
        precondition(firstCard.opacity > nextCard.opacity && nextCard.opacity > 0 && firstCard.opacity < 1)
        precondition(firstCard.affineTransform().ty != nextCard.affineTransform().ty)
        precondition(animated.map(\.frame) == frames && animated.allSatisfy { $0.contentFilters.isEmpty })
        let labels = animated[0].subviews.compactMap { $0 as? NSTextField }
        precondition(labels.count == 3 && labels[1].stringValue == "访达" && labels[2].stringValue.hasPrefix(" · "))
        precondition(labels[0].layer!.opacity > labels[1].layer!.opacity &&
                     labels[1].layer!.opacity > labels[2].layer!.opacity)
        let noSource = animated[1].subviews.compactMap { $0 as? NSTextField }
        precondition(noSource[1].isHidden && !noSource[2].stringValue.contains(" · ") &&
                     noSource[2].frame.minX == labels[1].frame.minX && labels[2].frame.minX > labels[1].frame.minX)
        print("PASS title, source and time fade in separately and missing sources leave no gap")
        let action = animated[0].subviews.compactMap { $0 as? CircularCloseButton }.first!
        let hiddenPin = animated[0].subviews.first { $0 is NSImageView && $0.isHidden }!
        precondition(!action.isHidden && action.layer!.opacity < 1)
        state.selectedID = manager.items[1].id
        try await Task.sleep(for: .milliseconds(165))
        let entering = ClipboardMotion.Offsets(phase: 0.39, weight: 1, lightweight: true)
        state.motion.update(entering)
        precondition(action.isHidden && action.layer!.affineTransform().isIdentity &&
                     hiddenPin.layer!.affineTransform().isIdentity)
        state.selectedID = manager.items[0].id
        try await Task.sleep(for: .milliseconds(165))
        let opacity = ClipboardPart.action(0, 0).sample(entering).withoutBlur.opacity
        precondition(!action.isHidden && abs(CGFloat(action.layer!.opacity) - opacity) < 0.001)
        let titlePose = labels[0].layer!.affineTransform()
        state.motion.update(.init(retreat: 0.60))
        precondition(firstCard.opacity == 0 && labels[0].layer!.affineTransform() == titlePose)
        state.motion.update(entering)
        precondition(firstCard.opacity > 0 && abs(CGFloat(action.layer!.opacity) - opacity) < 0.001)
        print("PASS hidden controls pause, rejoin mid-entry and reverse without a stale pose")
        state.motion.update(.init(retreat: 0.23))
        precondition(firstCard.opacity < 1 && firstCard.affineTransform().d < 1)
        flat.contentView.scroll(to: .init(x: 0, y: 750))
        flat.reflectScrolledClipView(flat.contentView)
        state.motion.update(.init())
        precondition(doc.subviews.allSatisfy { $0.layer!.opacity == 1 && $0.layer!.affineTransform().isIdentity })
        precondition(doc.subviews.flatMap(\.subviews).allSatisfy {
            $0.isHidden || ($0.layer!.opacity == 1 && $0.layer!.affineTransform().isIdentity)
        })
        print("PASS native cards stagger without blur and reset when recycled during a reversal")
        let fades = flat.subviews.filter { $0.layer is CAGradientLayer }.sorted {
            flat.isFlipped ? $0.frame.minY < $1.frame.minY : $0.frame.maxY > $1.frame.maxY
        }
        precondition(fades.count == 2 && fades.allSatisfy {
            $0.hitTest(.zero) == nil && $0.frame.width == flat.contentView.frame.width - ShelfLayout.clipboardScrollerGutter
        })
        precondition(fades[1].frame.height == standard.height && fades[1].frame.maxY == flat.contentView.frame.maxY)
        for (y, upper) in [(0.0, 0.0), (9, 0.5), (72, 1)] {
            flat.contentView.scroll(to: .init(x: 0, y: y))
            flat.reflectScrolledClipView(flat.contentView)
            precondition(fades[0].alphaValue == upper && fades[1].alphaValue == 1)
        }
        let pool = Set(doc.subviews.map(ObjectIdentifier.init))
        state.selectedID = records.last!.id
        try await Task.sleep(for: .milliseconds(165))
        precondition(abs(flat.contentView.bounds.maxY - doc.frame.maxY - bottom) < 2)
        precondition(fades[0].alphaValue == 1 && fades[1].alphaValue == 1)
        let position = flat.contentView.bounds
        appearance.lowTrayGlass = true
        try await Task.sleep(for: .milliseconds(180))
        precondition(GlassAppearance().lowTrayGlass && appearance.level == savedLevel)
        precondition(scrollView(in: panel.contentView!) === flat && flat.contentView.bounds == position)
        checkFadeOnly(in: flat)
        if appearance.usesLowTrayGlass {
            precondition(fades.allSatisfy(\.isHidden) && flat.contentView.layer?.mask is CAGradientLayer)
            precondition(flat.contentView.layer!.mask!.frame.minY == position.minY)
            func verifyRamp(_ fade: ClipboardEdges.BottomFade) {
                let mask = flat.contentView.layer!.mask as! CAGradientLayer
                let end = flat.contentView.bounds.maxY
                let colors = mask.colors as! [CGColor]
                precondition(mask.frame.maxY == end && colors.last?.alpha == 0)
                for (i, stop) in fade.stops.enumerated() {
                    let index = colors.count - fade.stops.count + i
                    let y = mask.frame.minY + mask.locations![index].doubleValue * mask.frame.height
                    precondition(abs(y - (end - fade.height + stop.y)) < 0.001)
                    precondition(abs(colors[index].alpha - stop.opacity) < 0.001)
                }
            }
            for y in [0, 9, 37, position.minY - 12, position.minY] {
                flat.contentView.scroll(to: .init(x: 0, y: y))
                flat.reflectScrolledClipView(flat.contentView)
                verifyRamp(standard)
            }
            try await drawer(true, in: flat)
            verifyRamp(expanded)
            try await drawer(false, in: flat)
            verifyRamp(standard)
            print("PASS both tiers keep the fade anchored to the glass with the quota drawer open or closed")
            func verifyColors() -> [CGFloat] {
                let clip = flat.contentView.bounds
                let visible = doc.subviews.filter { $0.frame.intersects(clip) }.sorted { $0.frame.minY < $1.frame.minY }
                precondition(visible.count > 1)
                return visible.map { row in
                    guard let layer = row.layer as? CAGradientLayer,
                          let colors = layer.colors as? [CGColor], colors.count == 2 else {
                        preconditionFailure("expected a gradient on the existing row layer")
                    }
                    precondition(layer.backgroundColor == nil && layer.borderWidth == 0)
                    for (color, y) in zip(colors, [row.frame.minY, row.frame.maxY]) {
                        let expected = ClipboardRowShade(at: (y - clip.minY) / (clip.height - bottom), hovering: false)
                        precondition(abs(color.alpha - expected.opacity) < 0.002, "shade must follow the viewport")
                    }
                    precondition(colors[0].alpha > colors[1].alpha)
                    return colors[0].alpha
                }
            }
            let restingColors = verifyColors()
            flat.contentView.scroll(to: position.offsetBy(dx: 0, dy: -9).origin)
            flat.reflectScrolledClipView(flat.contentView)
            precondition(verifyColors() != restingColors)
            flat.contentView.scroll(to: position.origin)
            flat.reflectScrolledClipView(flat.contentView)
            precondition(verifyColors() == restingColors)
            print("PASS glass rows share the full tier gradient and track partial scrolls")
        }
        appearance.lowTrayGlass = false
        try await Task.sleep(for: .milliseconds(180))
        precondition(flat.contentView.layer?.mask == nil && flat.contentView.bounds == position)
        precondition(doc.subviews.allSatisfy { ($0.layer as? CAGradientLayer)?.colors == nil })
        precondition(fades.allSatisfy { !$0.isHidden })
        print("PASS tray material switch keeps the native list, selection and scroll position without blur")
        precondition(Set(doc.subviews.map(ObjectIdentifier.init)) == pool, "low tier should recycle native rows")
        state.filter = .image
        try await Task.sleep(for: .milliseconds(165))
        precondition(flat.contentView.bounds.minY == 0)
        let row = doc.subviews.min(by: { $0.frame.minY < $1.frame.minY })!
        let actions = row.subviews.compactMap { $0 as? CircularCloseButton }.filter { !$0.isHidden }
            .sorted { $0.frame.minX < $1.frame.minX }
        precondition(actions.count == 4 && row.bounds.height == 52)
        for button in actions {
            let frame = button.frame
            precondition(frame.size == NSSize(width: 30, height: 30) && frame.midY == row.bounds.midY)
            for x in [frame.minX + 2, frame.midX, frame.maxX - 2] {
                let point = row.convert(NSPoint(x: x, y: frame.midY), to: row.superview)
                precondition(row.hitTest(point) === button, "the enlarged area should trigger the action, never paste")
            }
        }
        precondition(zip(actions, actions.dropFirst()).allSatisfy { $1.frame.minX - $0.frame.maxX == 6 })
        precondition(row.subviews.compactMap { $0 as? NSTextField }.allSatisfy {
            $0.isHidden || $0.frame.maxX <= actions[0].frame.minX - 6
        })
        print("PASS all four clipboard actions have 30 pt targets, clear of text and adjacent buttons")
        appearance.lowTrayGlass = true
        if appearance.usesLowTrayGlass {
            for level in [GlassAppearance.Level.clear, .regular, savedLevel] {
                appearance.level = level
                try await Task.sleep(for: .milliseconds(160))
                precondition(actions.allSatisfy { button in
                    button.superview === row && !button.isHidden && button.subviews.contains {
                        guard let glass = $0 as? NSGlassEffectView else { return false }
                        return !glass.isHidden && glass.style == appearance.nsGlassStyle && glass.frame == button.bounds
                    }
                })
            }
        }
        appearance.lowTrayGlass = false
        try await Task.sleep(for: .milliseconds(160))
        precondition(actions.allSatisfy { button in
            !button.subviews.contains { $0 is NSGlassEffectView && !$0.isHidden }
        })
        print("PASS visible action buttons follow both glass materials and the performance tier switch")
        let menu = row.menu(for: NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)!
        precondition(menu.item(withTitle: FileProcessAction.pinImage.title) != nil &&
                     menu.item(withTitle: FileProcessAction.collectPins.title) != nil &&
                     menu.item(withTitle: "粘贴路径") != nil)
        state.filter = .all
        state.query = "sample 93"
        try await Task.sleep(for: .milliseconds(165))
        precondition(state.selectedID == records[93].id && doc.subviews.count == 1)
        precondition(fades[0].alphaValue == 0 && flat.contentView.bounds.height - bottom == doc.frame.height)
        print("PASS short results fit above the footer with no extra scrolling")
        state.query = ""
        verifyHigh(try await setTier(.high))
        checkFadeOnly(in: try await setTier(.high, blur: false))
        print("PASS low tier reuses rows, jumps to selection, filters, retains menu actions and restores glass")
        manager.clearAll()
        store.flush()
        precondition(records.allSatisfy { store.cachedPreview(for: $0.id) == nil })
        print("PASS scroll, JPEG previews, missing/corrupt thumbnail fallback, original PNG, cache eviction")
    }
}
