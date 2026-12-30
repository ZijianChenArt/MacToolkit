
let qaPinPasteboard = NSPasteboard.withUniqueName()

@MainActor
private extension ShelfController {
    func qaMarkup(_ root: URL, _ c: ShelfChecks) async throws {
        guard FileProcessorCache.processedDirectory.resolvingSymlinksInPath().path.hasPrefix(root.path + "/"),
              Bundle.main.bundleIdentifier?.hasPrefix("local.chen.mactoolkit.qa.") == true else {
            c.check(false, "isolated test home")
            return
        }
        defer { qaPinPasteboard.releaseGlobally() }
        let appearance = GlassAppearance.shared
        let originalLevel = appearance.level
        defer { appearance.level = originalLevel }
        appearance.level = .clear
        func event(_ window: NSWindow, _ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, clicks: Int = 1) {
            let e = NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: y), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: clicks, pressure: type == .leftMouseUp ? 0 : 1)!
            NSApp.postEvent(e, atStart: false)
        }
        func click(_ window: NSWindow, _ x: CGFloat, _ y: CGFloat) async {
            event(window, .leftMouseDown, x, y)
            event(window, .leftMouseUp, x, y)
            await pauseMS(80)
        }
        // Main row from left to right: copy, color, width, undo, redo, cancel, done.
        let centers: [CGFloat] = [-114, -72, -38, 4, 38, 80, 114]
        func tool(_ pin: PinWindow, _ column: Int) async {
            await click(pin, pin.frame.width/2 + centers[column], 56)
            await pauseMS(75)
        }

        func key(_ pin: PinWindow, _ chars: String, _ flags: NSEvent.ModifierFlags, code: UInt16) {
            // Screen capture or an app switch can change focus between synthetic events.
            if !pin.isKeyWindow { pin.makeKey() }
            let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: pin.windowNumber,
                context: nil, characters: chars, charactersIgnoringModifiers: chars,
                isARepeat: false, keyCode: code)!
            if code == 53 { pin.keyDown(with: e) }
            else { c.check(pin.performKeyEquivalent(with: e), "key \(chars) accepted by the active pin") }
        }
        let ctx = CGContext(data: nil, width: 960, height: 480, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(gray: 0.24, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 960, height: 480))
        ctx.setFillColor(CGColor(gray: 0.95, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 416, width: 960, height: 64))
        ctx.clear(CGRect(x: 0, y: 0, width: 64, height: 64))
        let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
        rep.size = NSSize(width: 480, height: 240)
        let png = rep.representation(using: .png, properties: [:])!
        let url = root.appendingPathComponent("source.png")
        try png.write(to: url)

        let manager = ScreenPinManager()
        connectGroups(to: manager, directory: root.appendingPathComponent("Groups"))
        enabled = true
        defer { manager.closeAllPins() }
        for (index, screen) in NSScreen.screens.enumerated() {
            c.context = "markup display \(index)"
            let origin = CGPoint(x: screen.visibleFrame.minX + 80,
                                 y: screen.visibleFrame.minY + (index == 0 ? 180 : 4))
            let pin = manager.pinImage(NSImage(data: png)!, sourceURL: url, originalPNG: png, origin: origin, screen: screen)
            pin.positionForGroup(CGRect(origin: origin, size: rep.size))
            pin.setHoveringForPreview(true)
            await pauseMS(280)
            try await qaPicture(pin, "before-\(index)")
            await click(pin, 206, 24)
            await pauseMS(170)
            guard let canvas = pin.contentView?.qaChildren.compactMap({ $0 as? PinMarkupCanvas }).first,
                  !canvas.isHidden else {
                c.check(false, "bottom pencil opens the editor")
                continue
            }
            let drawingFrame = canvas.convert(canvas.bounds, to: nil)
            let editFrame = pin.frame
            print("MARKUP", pin.frame, drawingFrame, "key", pin.isKeyWindow)
            c.check(pin.childWindows?.isEmpty != false && screen.visibleFrame.contains(pin.frame) &&
                    drawingFrame.minY == 78 && drawingFrame.size == rep.size && pin.pinnedFrame.origin == origin,
                    "one window with its toolbar outside the picture and on the same display")
            if let tools = try await qaPicture(pin, "tools-\(index)") {
                // Sample the glass rims at the horizontal centreline. Measure
                // actual rendered spacing independently of the layout code.
                let scale = pin.backingScaleFactor
                let y = tools.pixelsHigh - Int(56 * scale)
                var spans: [ClosedRange<Int>] = []
                for x in 0..<tools.pixelsWide where (tools.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.2 {
                    if let last = spans.last, last.upperBound + 1 == x {
                        spans[spans.count - 1] = last.lowerBound...x
                    } else { spans.append(x...x) }
                }
                let positions = spans.map { CGFloat($0.lowerBound + $0.upperBound + 1) / (2 * scale) - editFrame.width / 2 }
                c.check(positions.count == centers.count && zip(positions, centers).allSatisfy { abs($0 - $1) <= 1 },
                        "four tool groups, 14 pt between groups and 6 pt within each pair: \(positions)")
                // Probe all four quadrants outside the white symbols.
                for column in [5, 6] {
                    let center = editFrame.width / 2 + centers[column]
                    let points = [(9, 4), (-9, -4), (4, -9), (-4, 9)]
                    let colored = points.allSatisfy { dx, dy in
                        guard let pixel = tools.colorAt(x: Int((center + CGFloat(dx)) * scale),
                                                        y: y + Int(CGFloat(dy) * scale))?.usingColorSpace(.sRGB) else { return false }
                        let delta = pixel.redComponent - pixel.blueComponent
                        return column == 5 ? delta > 0.25 : delta < -0.25
                    }
                    c.check(colored, column == 5 ? "red glass across Cancel" : "blue glass across Done")
                }
            }
            c.check(canvas.picker == nil, "no choices on entry")
            // Reverse the glass animation while it is still expanding. The
            // toolbar, drawing and target coordinates must not move with it.
            await click(pin, 168, 56)
            await click(pin, 168, 56)
            c.check(canvas.picker == nil && pin.frame == editFrame, "early reverse closes at the color button")
            await click(pin, 202, 56)
            await click(pin, 168, 56)
            c.check(canvas.picker == .color && canvas.convert(canvas.bounds, to: nil) == drawingFrame,
                    "switching tools mid-animation keeps the picture still")
            await click(pin, 168, 56)
            await pauseMS(300)
            await tool(pin, 1)
            c.check(canvas.picker == .color, "color opens below main row")
            try await qaPicture(pin, "colors-opening-\(index)")
            await pauseMS(220)
            try await qaPicture(pin, "colors-\(index)")
            appearance.level = .regular
            await pauseMS(250)
            try await qaPicture(pin, "regular-\(index)")
            appearance.level = .clear
            await pauseMS(250)
            try await qaPicture(pin, "clear-again-\(index)")
            c.check(canvas.picker == .color && pin.frame == editFrame && canvas.convert(canvas.bounds, to: nil) == drawingFrame,
                    "switching glass with an open palette keeps the selection, toolbar and picture in place")
            await tool(pin, 2)
            c.check(canvas.picker == .width && pin.frame == editFrame, "width replaces color without moving the image")
            await pauseMS(220)
            try await qaPicture(pin, "widths-\(index)")
            await tool(pin, 2)
            c.check(canvas.picker == nil, "second click on the same tool collapses its options")
            await pauseMS(220)
            c.check(pin.contentView?.hitTest(CGPoint(x: 202, y: 22)) == nil,
                    "closed palette leaves no hit target below the toolbar")
            await tool(pin, 1)
            key(pin, "\u{1b}", [], code: 53)
            c.check(canvas.picker == nil && pin.frame == editFrame, "first Escape dismisses choices only")
            await tool(pin, 2)
            event(pin, .leftMouseDown, 75, 238)
            event(pin, .leftMouseDragged, 130, 238)
            event(pin, .leftMouseUp, 380, 238)
            await pauseMS(70)
            c.check(canvas.canUndo && pin.unchangedURL == nil, "drawing invalidates the original URL")
            c.check(canvas.picker == nil, "drawing closes choices and keeps the first stroke")
            await tool(pin, 1)
            await click(pin, 84 + 4*24, 22)
            c.check(canvas.picker == nil && canvas.colorIndex == 4, "color closes after selection")
            await tool(pin, 2)
            await click(pin, 166 + 3*24, 22)
            c.check(canvas.picker == nil && canvas.widthIndex == 3, "width closes after selection")
            c.check(canvas.colorIndex == 4 && canvas.widthIndex == 3, "blue and thick selected by actual controls")
            event(pin, .leftMouseDown, 75, 133, clicks: 2)
            event(pin, .leftMouseDragged, 130, 133)
            event(pin, .leftMouseUp, 380, 133)
            await click(pin, 425, 170)
            c.check(pin.frame == editFrame && pin.isVisible, "rapid marks never move or close the pin")
            await pauseMS(150)
            try await qaPicture(pin, "marked-\(index)")
            qaPinPasteboard.clearContents()
            await tool(pin, 0)
            guard let bytes = qaPinPasteboard.data(forType: .png), let bitmap = NSBitmapImageRep(data: bytes) else {
                c.check(false, "editor copy button writes PNG")
                continue
            }
            c.check(bitmap.pixelsWide == 960 && bitmap.pixelsHigh == 480 && bitmap.size == rep.size,
                    "copy retains pixels and point size")
            func pixel(_ x: Int, _ y: Int) -> NSColor {
                bitmap.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
            }
            let red = pixel(420,160), blue = pixel(420,370)
            c.check(red.redComponent > 0.9 && red.blueComponent < 0.25 && blue.blueComponent > 0.9 &&
                    blue.redComponent < 0.2 && pixel(850,296).blueComponent > 0.9, "red and blue lines plus single-dot stroke")
            let redWidth = (125...195).filter { pixel(420,$0).redComponent > 0.9 }.count
            let blueWidth = (335...405).filter { pixel(420,$0).blueComponent > 0.9 }.count
            c.check(redWidth == 8 && blueWidth == 22, "independent brush widths \(redWidth) / \(blueWidth)")
            c.check(pixel(25,450).alphaComponent == 0 && pixel(25,25).redComponent > 0.9,
                    "no vertical flip, rounded corners, toolbar, or lost alpha")
            await tool(pin, 3)
            c.check(canvas.canRedo && pin.exportSnapshot()?.png != bytes, "undo removes the dot")
            await tool(pin, 4)
            c.check(!canvas.canRedo && pin.exportSnapshot()?.png == bytes, "redo restores the dot")
            for _ in 0..<3 { key(pin, "z", .command, code: 6) }
            c.check(!canvas.hasInk && pin.unchangedURL == url && pin.exportSnapshot()?.png == png,
                    "undo to pristine PNG restores exact bytes")
            await pauseMS(100)
            if let undone = try await qaPicture(pin, "undo-\(index)") {
                let sample = undone.colorAt(x: undone.pixelsWide/5, y: Int(80 * pin.backingScaleFactor))
                c.check((sample?.usingColorSpace(.sRGB)?.redComponent ?? 1) < 0.6, "undo clears the live overlay")
            }
            for _ in 0..<3 { key(pin, "Z", [.command, .shift], code: 6) }
            qaPinPasteboard.clearContents()
            key(pin, "c", .command, code: 8)
            c.check(qaPinPasteboard.data(forType: .png) == bytes, "command-C copies the marked image while editing")
            await tool(pin, 6)
            c.check(pin.frame == CGRect(origin: origin, size: rep.size) && pin.isVisible && !canvas.isHidden, "Done retains the ink on the pin")
            pin.positionForGroup(CGRect(origin: origin, size: CGSize(width: 240, height: 120)), opacity: 0.42)
            pin.setHoveringForPreview(true)
            await pauseMS(280)
            qaPinPasteboard.clearContents()
            await click(pin, 52, 24)
            c.check(qaPinPasteboard.data(forType: .png) == bytes, "normal copy after resizing and fading")
            let file = pin.persistTempImage()
            c.check(file.flatMap { try? Data(contentsOf: $0) } == bytes && (try? Data(contentsOf: url)) == png,
                    "shelf export uses a marked copy and keeps source intact")
            pin.positionForGroup(CGRect(origin: origin, size: CGSize(width: 112, height: 84)))
            pin.setHoveringForPreview(true)
            await pauseMS(260)
            await click(pin, 72, 24)
            c.check(pin.frame.width == 272 && pin.frame.height == pin.pinnedFrame.height + 78, "compact pin offers markup")
            c.check(canvas.canUndo && canvas.widthIndex == 3 && canvas.colorIndex == 4, "reopening keeps brush and history")
            await pauseMS(180)
            await tool(pin, 3)
            await tool(pin, 1)
            await click(pin, 24, 22)
            c.check(canvas.colorIndex == 0 && canvas.picker == nil, "first color fits a narrow pin")
            let center = canvas.convert(canvas.bounds.midpoint, to: nil)
            await click(pin, center.x, center.y)
            c.check(pin.exportSnapshot()?.png != bytes, "session replaces some prior ink")
            await tool(pin, 5)
            c.check(pin.isVisible && pin.frame.width == 112 && pin.exportSnapshot()?.png == bytes &&
                    canvas.colorIndex == 4 && !canvas.canRedo, "X restores previous drawing, selection and undo stacks")
            pin.setHoveringForPreview(true)
            await pauseMS(260)
            await click(pin, 72, 24)
            await pauseMS(180)
            await tool(pin, 3)
            let edited = pin.exportSnapshot()?.png
            await tool(pin, 6)
            c.check(edited != bytes && pin.exportSnapshot()?.png == edited && canvas.canRedo, "checkmark commits changes")
            pin.setHoveringForPreview(true)
            await pauseMS(260)
            await click(pin, 72, 24)
            await pauseMS(180)
            await click(pin, center.x, center.y)
            c.check(!canvas.canRedo, "new stroke branches off the prior redo stack")
            key(pin, "\u{1b}", [], code: 53)
            c.check(pin.isVisible && pin.frame.width == 112 && pin.exportSnapshot()?.png == edited && canvas.canRedo,
                    "Escape cancels edits and restores redo history")
            let small = CGRect(origin: origin, size: CGSize(width: 74, height: 37))
            pin.positionForGroup(small)
            let right = NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: pin.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            if let menu = pin.contentView?.menu(for: right), let item = menu.item(withTitle: "做标注") {
                menu.performActionForItem(at: menu.index(of: item))
            }
            await pauseMS(100)
            c.check(pin.frame.width == 272 && pin.frame.height == pin.pinnedFrame.height + 78, "tiny pin opens markup by context menu")
            await pauseMS(150)
            await tool(pin, 4)
            c.check(pin.exportSnapshot()?.png == bytes, "redo history is usable after cancel")
            pin.dismissPin()
            c.check(manager.activeCount == 0 && !pin.isVisible && pin.frame == small,
                    "closing a pin tears down its editor")

            let bannerImage = NSImage(cgImage: ctx.makeImage()!.cropping(to: CGRect(x: 0, y: 80, width: 960, height: 80))!,
                                      size: NSSize(width: 480, height: 40))
            let strip = manager.pinImage(bannerImage, origin: origin, screen: screen)
            strip.positionForGroup(CGRect(origin: origin, size: bannerImage.size))
            strip.setHoveringForPreview(true)
            await pauseMS(250)
            try await qaPicture(strip, "banner-\(index)")
            await click(strip, 206, 19)
            await pauseMS(200)
            c.check(strip.frame.height == 118, "wide thin capture has a working bottom pencil")
            event(strip, .leftMouseDown, 8, 98)
            event(strip, .leftMouseUp, 460, 98)
            await pauseMS(80)
            let first = strip.exportSnapshot()?.png
            c.check(first != nil, "clipboard-style image without PNG backing can be marked")
            strip.onFold?()
            manager.finishFlight()
            guard let group = materialGroups.first else { c.check(false, "collected marked pin"); continue }
            c.check(group.poses.values.first?.frame == CGRect(origin: origin, size: bannerImage.size) &&
                    group.images.first.flatMap { try? Data(contentsOf: $0.displayURL) } == first,
                    "fold during markup saves pixels and original frame without tools")
            togglePins(group)
            await pauseMS(780)
            guard let restored = manager.members(of: group.id).first else { c.check(false, "restore marked pin"); continue }
            c.check(restored.originalPNG == first && restored.frame == strip.frame, "reopening shelf group retains ink and placement")
            restored.setHoveringForPreview(true)
            await pauseMS(250)
            await click(restored, 206, 19)
            await pauseMS(200)
            await click(restored, 200, 108)
            let second = restored.exportSnapshot()?.png
            togglePins(group)
            manager.finishFlight()
            c.check(second != nil && second != first && group.images.first.flatMap { try? Data(contentsOf: $0.displayURL) } == second,
                    "a grouped pin keeps new ink after another fold")
            remove([group.id])

            let palette = manager.pinImage(NSImage(data: png)!, originalPNG: png, origin: origin, screen: screen)
            palette.positionForGroup(CGRect(origin: origin, size: rep.size))
            palette.setHoveringForPreview(true)
            await pauseMS(260)
            await click(palette, 206, 24)
            await pauseMS(180)
            guard let brush = palette.contentView?.qaChildren.compactMap({ $0 as? PinMarkupCanvas }).first else {
                c.check(false, "missing palette canvas")
                continue
            }
            for i in 0..<8 {
                // Tap before the 250 ms glass transition finishes. Checking
                // before drawing distinguishes a missed hit from export errors.
                await tool(palette, 1)
                let colorWasOpen = brush.picker == .color
                await click(palette, 84 + CGFloat(i)*24, 22)
                c.check(colorWasOpen && brush.picker == nil && brush.colorIndex == i,
                        "early color \(i) tap, open \(colorWasOpen), got \(brush.colorIndex)")
                await tool(palette, 2)
                let widthWasOpen = brush.picker == .width
                await click(palette, 166 + CGFloat(i % 4)*24, 22)
                c.check(widthWasOpen && brush.picker == nil && brush.widthIndex == i % 4,
                        "early width \(i % 4) tap, open \(widthWasOpen), got \(brush.widthIndex)")
                let x = CGFloat(65 + 50*i)
                event(palette, .leftMouseDown, x - 10, 144)
                for t in stride(from: 1, through: 99, by: 2) {
                    let u = CGFloat(t)/100
                    event(palette, .leftMouseDragged, x - 10*cos(.pi*u), 144 + 100*u)
                }
                event(palette, .leftMouseUp, x + 10, 244)
                await pauseMS(60)
            }
            try await qaPicture(palette, "palette-\(index)")
            if let data = palette.exportSnapshot()?.png, let out = NSBitmapImageRep(data: data),
               let cg = out.cgImage,
               let rgb = CGContext(data: nil, width: 960, height: 480, bitsPerComponent: 8, bytesPerRow: 0,
                                   space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                // Compare decoded sRGB pixels directly. NSBitmapImageRep.colorAt
                // can introduce an extra conversion through the display profile.
                rgb.draw(cg, in: CGRect(x: 0, y: 0, width: 960, height: 480))
                let row = rgb.data!.advanced(by: 248 * rgb.bytesPerRow).assumingMemoryBound(to: UInt8.self)
                for i in 0..<8 {
                    let ink = PinMarkupCanvas.colors[i].ink.usingColorSpace(.sRGB)!
                    let expected = [ink.redComponent, ink.greenComponent, ink.blueComponent]
                    let x = 130 + 100*i
                    func matches(_ column: Int) -> Bool {
                        expected.indices.allSatisfy { abs(CGFloat(row[4*column + $0]) / 255 - expected[$0]) < 0.01 }
                    }
                    c.check(matches(x), "ink \(i) matches the selected color")
                    let lineWidth = ((x-20)...(x+20)).filter(matches).count
                    let expectedWidth = Int(PinMarkupCanvas.widths[i % 4] * 2)
                    c.check(abs(lineWidth - expectedWidth) <= 2, "stroke \(i) width \(lineWidth) near \(expectedWidth) pixels")
                }
            } else { c.check(false, "palette export") }
            let clipboardCount = qaPinPasteboard.changeCount
            await tool(palette, 1)
            await pauseMS(220)
            try await qaPicture(palette, "palette-colors-\(index)")
            await tool(palette, 2)
            await pauseMS(220)
            try await qaPicture(palette, "palette-widths-\(index)")
            await tool(palette, 5)
            c.check(palette.isVisible && palette.frame.size == rep.size && palette.exportSnapshot()?.png == png &&
                    qaPinPasteboard.changeCount == clipboardCount, "cancel with options open restores pristine image and leaves pasteboard alone")
            palette.dismissPin()
        }
    }
}
