@MainActor
private final class ShelfChecks {
    var total = 0, failed = 0
    var context = "both"
    func check(_ condition: Bool, _ label: String) {
        total += 1
        if !condition { failed += 1 }
        print(condition ? "PASS" : "FAIL", "[\(context)]", label)
        fflush(stdout)
    }
}

@MainActor
private func pauseMS(_ delay: UInt64) async {
    try? await Task.sleep(nanoseconds: delay * 1_000_000)
}

private extension NSRect {
    var midpoint: NSPoint { NSPoint(x: midX, y: midY) }
}

private extension NSView {
    var qaChildren: [NSView] { subviews.flatMap { [$0] + $0.qaChildren } }
}

private extension ShelfCapsule {
    var qaSolidCapsule: Bool {
        glassView == nil && !surface.isHidden && surface.frame == bounds &&
        surface.layer?.backgroundColor == NSColor.black.cgColor &&
        surface.layer?.cornerRadius == bounds.height / 2 && surface.layer?.borderWidth == 0
    }
}

private extension ShelfBadge {
    var qaSolidCapsule: Bool { capsule.qaSolidCapsule }
}

private extension ShelfDisplay {
    var qaName: String { anchor.hasNotch ? "notch" : "external" }
    // Use the original hardware-relative sizes as the baseline so changing a production
    // constant cannot silently change the expected hit area or the visible capsule.
    func qaZones(_ c: ShelfChecks) {
        c.context = qaName + " zones"
        let a = anchor
        let anotherDisplayAbove = NSScreen.screens.contains { other in
            other !== screen && abs(other.frame.minY - screen.frame.maxY) < 1 &&
                other.frame.minX < screen.frame.maxX && other.frame.maxX > screen.frame.minX
        }
        let edge = screen.frame.maxY + (anotherDisplayAbove ? 0 : 4)
        let notchWidth = (screen.auxiliaryTopRightArea?.minX ?? 0) - (screen.auxiliaryTopLeftArea?.maxX ?? 0)
        if !a.hasNotch {
            let measured = screen.frame.maxY - screen.visibleFrame.maxY
            let barHeight = measured > 0 ? max(24, measured) : 38
            let centerY = screen.frame.maxY - barHeight / 2
            c.check(badge.frame.height == 24 &&
                    abs(badge.frame.midY - centerY) <= 0.5 / screen.backingScaleFactor,
                    "external capsule aligns with the menu bar center")
        }
        let oldWidth: CGFloat = a.hasNotch ? max(196, notchWidth + 54) : 192
        let oldBottom = a.top - (a.hasNotch ? 48 : 56)
        let badgeWidth: CGFloat = a.hasNotch ? notchWidth : 100
        let expectedBadge = NSRect(x: a.center - badgeWidth / 2, y: a.hasNotch ? a.top : a.top - 24,
                                   width: badgeWidth + (a.hasNotch ? 40 : 0), height: a.hasNotch ? a.cameraHeight : 24)
        func matches(_ frame: NSRect, _ expected: NSRect) -> Bool {
            abs(frame.minX - expected.minX) < 0.51 && abs(frame.minY - expected.minY) < 0.51
                && abs(frame.maxX - expected.maxX) < 0.51 && abs(frame.maxY - expected.maxY) < 0.51
        }
        let trigger = NSRect(x: a.center - oldWidth / 2 - 32, y: oldBottom - (a.hasNotch ? 48 : 72),
                             width: oldWidth + 64, height: edge - oldBottom + (a.hasNotch ? 48 : 72))
        let hover = NSRect(x: expectedBadge.minX - 40, y: a.top - 68,
                           width: expectedBadge.width + 80, height: edge - a.top + 68)
        print("ZONES", qaName, "trigger", a.trigger, "hover", a.hover, "badge", badge.frame)
        c.check(matches(a.trigger, trigger), "drag region gains 32pt each side and catches fast diagonal arrivals")
        c.check(matches(a.hover, hover), "hover region extends 40pt either side and 68pt below top inset")
        c.check(a.approach.contains(a.hover) && a.approach.minY == a.hover.minY - 42,
                "42pt approach margin without changing the visible badge")
        for gap: CGFloat in [7, 12, 25, 40] {
            let point = NSPoint(x: a.center, y: a.badge.minY - gap)
            for dt in [0.001, 0.008, 0.016, 0.05] {
                let from = NSPoint(x: point.x, y: point.y - max(1, 200 * dt))
                c.check(a.arrival(at: point, from: from, elapsed: dt) == .ignore, "slow rise gap=\(gap) dt=\(dt)")
            }
            c.check(a.arrival(at: point, from: nil, elapsed: 0) == .ignore, "rest outside narrow strip")
        }
        let closePoint = NSPoint(x: a.center, y: a.badge.minY - 6)
        c.check(a.arrival(at: closePoint, from: NSPoint(x: closePoint.x, y: closePoint.y - 1), elapsed: 0.02) == .open, "slow rise at 6pt")
        let approachPoint = NSPoint(x: a.badge.midX, y: a.hover.minY - 25)
        for sign: CGFloat in [-1, 1] {
            let diagonal = NSPoint(x: approachPoint.x + sign * 12, y: approachPoint.y - 18)
            c.check(a.arrival(at: approachPoint, from: diagonal, elapsed: 0.016) == .open,
                    "diagonal approach from side \(sign) starts early")
            let lateral = NSPoint(x: a.badge.midX + sign * 21, y: a.badge.midY - 2)
            c.check(a.arrival(at: a.badge.midpoint, from: lateral, elapsed: 0.016) == .settle,
                    "nearly horizontal movement waits for intent")
        }
        c.check(a.arrival(at: approachPoint, from: NSPoint(x: approachPoint.x, y: approachPoint.y - 1),
                          elapsed: 0.05) == .ignore, "slow movement outside inner region does not trigger")
        c.check(a.arrival(at: approachPoint, from: a.badge.midpoint, elapsed: 0.016) == .ignore,
                "retreating in outer margin does not open")
        c.check(a.arrival(at: approachPoint, from: qaOutside, elapsed: 0.5) == .ignore,
                "stale trajectory is not reused")
        let idleBadge = a.hasNotch
            ? NSRect(x: expectedBadge.minX, y: expectedBadge.minY, width: notchWidth, height: a.cameraHeight)
            : expectedBadge
        c.check(matches(a.badge, expectedBadge) && matches(badge.frame, idleBadge),
                "right counter flush with notch or centered external badge")
    }
    var qaEdge: NSPoint {
        anchor.hasNotch ? NSPoint(x: anchor.center, y: anchor.top + anchor.cameraHeight / 2)
                        : anchor.badge.midpoint
    }
    var qaOutside: NSPoint { screen.frame.midpoint }
    var qaBadge: NSPoint {
        if anchor.hasNotch { return NSPoint(x:badgeBodyFrame.maxX - 22,y:badgeBodyFrame.midY) }
        let visible = anchor.hover.intersection(badge.frame).intersection(
            NSRect(x: screen.frame.minX, y: screen.frame.minY, width: screen.frame.width,
                   height: screen.frame.height - anchor.cameraHeight))
        return visible.isEmpty ? anchor.hover.midpoint : visible.midpoint
    }
    var qaVisibleTiles: [ShelfTile] {
        canvas.qaChildren.compactMap { $0 as? ShelfTile }.filter {
            !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
        }.sorted {
            $0.convert($0.bounds, to: canvas).minX < $1.convert($1.bounds, to: canvas).minX
        }
    }
    var qaCenters: [NSPoint] {
        qaVisibleTiles.map { panel.convertPoint(toScreen: $0.convert($0.bounds.midpoint, to: nil)) }
    }
    func qaFixedCenters(_ reference: [NSPoint]) -> Bool {
        let current = qaCenters
        return current.count == 5 && reference.count == current.count && zip(current, reference).allSatisfy {
            abs($0.x - $1.x) <= 0.5 && abs($0.y - $1.y) <= 0.5
        }
    }
    var qaOpen: Bool { panel.isVisible && !closing && !incoming }
    var qaIdle: Bool { !target.isVisible && !panel.isVisible && badge.isVisible == !anchor.hasNotch }
    func qaClick(_ view: NSView, flags: NSEvent.ModifierFlags = []) {
        let point = view.convert(view.bounds.midpoint, to: nil)
        ShelfTestInput.mouseLocation = panel.convertPoint(toScreen: point)
        for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
            if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags,
               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
               context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) {
                NSApp.postEvent(event, atStart: false)
            }
        }
    }
    func qaTracking(_ type: NSEvent.EventType, view: NSView) {
        guard let window = view.window,
              let event = NSEvent.enterExitEvent(with: type,
                  location: window.convertPoint(fromScreen: ShelfTestInput.mouseLocation), modifierFlags: [],
                  timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                  context: nil, eventNumber: 0, trackingNumber: 0, userData: nil) else { return }
        if type == .mouseEntered { view.mouseEntered(with: event) }
        else { view.mouseExited(with: event) }
    }
}

private extension ShelfController {
    func qaPin(_ root: URL, _ c: ShelfChecks) throws {
        c.context = "pinned image"
        func sample(_ width: Int, _ color: CGColor) -> Data? {
            guard let ctx = CGContext(data: nil, width: width, height: 12, bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            ctx.setFillColor(color)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: 12))
            guard let image = ctx.makeImage() else { return nil }
            return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        }
        guard let red = sample(12, NSColor.red.cgColor), let blue = sample(23, NSColor.blue.cgColor),
              let image = NSImage(data: red) else { c.check(false, "synthetic PNG creation"); return }
        let file = root.appendingPathComponent("pinned.png")
        try red.write(to: file, options: .atomic)
        let pin = PinWindow(image: image, sourceURL: file, originalPNG: red)
        let board = NSPasteboard.withUniqueName()
        defer {
            board.releaseGlobally()
            pin.dismissPin()
        }
        c.check(pin.unchangedURL == file, "unmodified source can be reused when folding")
        try blue.write(to: file, options: .atomic)
        pin.copyImage(to: board)
        c.check(board.data(forType: .png) == red, "replacing source does not change copied pixels")
        c.check(pin.unchangedURL == nil, "replaced file is not forwarded for sharing")
        pin.setShelfEnabled(false)
        let right = NSEvent.mouseEvent(with:.rightMouseDown,location:.zero,modifierFlags:[],timestamp:0,
                                       windowNumber:pin.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1)!
        let menu = pin.contentView?.menu(for:right)
        c.check(menu != nil && menu?.item(withTitle:"收到暂存盘") == nil, "disabled shelf has no collect command")
    }

    func qaHistoryAndCache(_ root: URL, _ c: ShelfChecks) {
        c.context = "isolated data"
        let store = ClipboardStore(baseDirectory: root.appendingPathComponent("mock-clipboard"))
        let records = (0..<20).map { index in
            ClipboardItem(id: UUID(), kind: .text, text: "记录 \(index)", sourceAppName: "Test",
                          timestamp: Date(timeIntervalSince1970: Double(100 - index)), isPinned: false)
        }
        store.saveIndex(records)
        let manager = ClipboardManager(store: store)
        let state = ClipboardPopupState()
        state.query = " 记录 1 "
        let initial = state.filtered(from: manager)
        c.check(initial.count == 11 && initial.first?.id == records[1].id, "trimmed search")
        state.moveSelection(delta: 1, in: initial)
        let id = records[10].id
        c.check(state.selectedID == id, "arrow selects matching record")
        manager.togglePin(id)
        let reordered = state.filtered(from: manager)
        c.check(reordered.first?.id == id && state.selectedItem(in: reordered)?.id == id,
                "same-size reorder invalidates the index cache and preserves the selected record")
        manager.deleteItem(id)
        c.check(state.selectedItem(in: state.filtered(from: manager)) == nil,
                "Return cannot paste the row replacing a deleted selection")
        state.filter = .pinned
        c.check(state.filtered(from: manager).isEmpty, "filter change invalidates cached results")
        state.query = ""
        state.filter = .all
        state.moveSelection(delta: -1, in: state.filtered(from: manager))
        c.check(state.selectedID == manager.items.last?.id, "up wraps to the last result")
        store.flush()
        clipboardManager = manager

        let dir = root.appendingPathComponent("mock-cache")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let file = dir.appendingPathComponent("capture.png")
            let cutoff = Date().addingTimeInterval(-120)
            try Data([1, 2, 3]).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: cutoff.addingTimeInterval(-1)], ofItemAtPath: file.path)
            FileProcessorCache.cleanup(olderThan: cutoff, in: dir)
            c.check(FileManager.default.fileExists(atPath: file.path), "new copy with old timestamp survives cleanup")
            FileProcessorCache.cleanup(olderThan: .distantFuture, in: dir)
            c.check(!FileManager.default.fileExists(atPath: file.path), "eligible cache entry removed")
        } catch { c.check(false, "cache fixture: \(error)") }
        processor.cacheInUse = { true }
        c.check(!processor.canCleanCache, "active cache cannot be cleared")
        processor.cacheInUse = { false }
        c.check(processor.canCleanCache, "idle cache can be cleared")
    }

    func qaMove(_ point: NSPoint) {
        ShelfTestInput.mouseLocation = point
        hoverMoved(point)
    }

    func qaArm() {
        armed = true
        dragGeneration += 1
        clearHover()
        displays.forEach { $0.arm() }
    }

    // Exercise the visible edge tiles while the glass is still moving. Route local
    // events only to the actual hit views. Stop at export() before AppKit would
    // create a system dragging session and publish anything to another application.
    func qaEarlyInteraction(_ d: ShelfDisplay, centers: [NSPoint], multi: Bool, since start: CFTimeInterval, _ c: ShelfChecks) {
        let phase = multi ? "reopening" : "quick release"
        let tiles = d.qaVisibleTiles
        let ids = list.files.prefix(5).map(\.id)
        print("INTERACTION", d.qaName, phase, "ms since", multi ? "hover" : "release",
              Int(((CACurrentMediaTime() - start) * 1000).rounded()), "animating", d.canvas.qaAnimating)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            c.check(d.canvas.qaAnimating, "\(phase) interaction precedes animation completion")
        }
        c.check(d.canvas.qaMotionDuration(20 * 1001.0 / 30_000), "file opening matches clipboard duration")
        c.check(d.qaFixedCenters(centers), "\(phase) all file positions stable within half a point")
        let points = centers.map { d.panel.convertPoint(fromScreen: $0) }
        c.check(tiles.allSatisfy { ($0.layer?.opacity ?? 0) > 0 }, "all five backings visible during early interaction")
        let reachable = d.qaOpen && !d.panel.ignoresMouseEvents && !d.target.isVisible
            && d.canvas.qaContentAlpha > 0 && points.count == 5 && tiles.count == 5 && tiles.map(\.file.id) == ids
            && zip(tiles, points).allSatisfy { tile, point in
                let hit = d.canvas.hitTest(d.canvas.superview?.convert(point, from: nil) ?? point)
                return hit === tile
            }
        c.check(reachable, "\(phase) all five file centers receive hits before settling")
        guard reachable, let first = tiles.first, let last = tiles.last else { return }
        func click(_ index: Int, flags: NSEvent.ModifierFlags = []) -> Bool {
            func event(_ type: NSEvent.EventType) -> NSEvent? {
                NSEvent.mouseEvent(with: type, location: points[index], modifierFlags: flags,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: d.panel.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)
            }
            guard let down = event(.leftMouseDown), let up = event(.leftMouseUp) else { return false }
            tiles[index].mouseDown(with: down)
            tiles[index].mouseUp(with: up)
            return true
        }
        c.check(click(0) && d.canvas.qaSelected == [first.file.id], "\(phase) first click selects")
        c.check(click(0, flags: .command) && d.canvas.qaSelected.isEmpty, "\(phase) command-click deselects")
        let expected: Set<UUID> = multi ? [first.file.id, last.file.id] : [last.file.id]
        if multi {
            c.check(click(0) && click(4, flags: .command) && d.canvas.qaSelected == expected,
                    "reopening permits command-selection across both ends")
        }
        let before = list.files.map(\.id)
        let payload = d.canvas.export(last.file.id)
        c.check(payload.map { $0.0 } == before.filter(expected.contains) && exporting == expected,
                "\(phase) prepares \(expected.count) file(s) for drag without waiting for the bounce")
        if !exporting.isEmpty { endExport([]) }
        c.check(exporting.isEmpty && list.files.map(\.id) == before && d.qaOpen,
                "\(phase) cancelled drag preserves the entire list")
    }

    // Simulate the same event ordering as a Finder handoff. The source uses an isolated
    // pasteboard. No Finder windows, physical pointer events or user files are involved.
    func qaDrop(_ x: TestDrag, into d: ShelfDisplay, files: [URL], checks: ShelfChecks) async -> Bool {
        guard let receiver = d.target.contentView as? ShelfDropView else {
            checks.check(false, "has receiving view")
            return false
        }
        checks.check(x.load(files), "write private URL pasteboard")
        ShelfTestInput.mouseLocation = d.qaEdge
        qaArm()
        x.position(at: d.target, screenPoint: d.qaEdge)
        checks.check(receiver.draggingEntered(x) == .copy, "incoming file drag")
        await pauseMS(485)
        receiver.draggingExited(x)
        disarmAfterMouseUp()
        let accepted = receiver.prepareForDragOperation(x) && receiver.performDragOperation(x)
        checks.check(accepted, "target accepts file URLs")
        guard accepted else { return false }
        d.qaTracking(.mouseExited, view: d.canvas)
        receiver.draggingExited(x)
        _ = receiver.draggingUpdated(x)
        _ = receiver.draggingEntered(x)
        await pauseMS(75)
        endTargets()
        return true
    }

    // Enter through one of the newly added lower corners. Drive the destination before
    // the opening animation has finished, with and without a delayed AppKit delivery.
    func qaRelease(_ d: ShelfDisplay, _ x: TestDrag, _ urls: [URL], delayed: Bool, _ c: ShelfChecks) async {
        c.context = d.qaName + (delayed ? " delayed release" : " instant release")
        guard let receiver = d.target.contentView as? ShelfDropView else {
            c.check(false, "receiver is installed")
            return
        }
        let zone = d.anchor.trigger
        let landing = NSPoint(x: delayed ? zone.minX + 2 : zone.maxX - 2, y: zone.minY + 2)
        ShelfTestInput.mouseLocation = landing
        c.check(x.load(urls), "seven file URLs on one drag pasteboard")
        qaArm()
        let original = d.target
        let windowID = original.windowNumber
        x.position(at: original, screenPoint: landing)
        c.check(original.isVisible && original.frame.contains(landing), "new corner covered before entry")
        c.check(receiver.draggingEntered(x) == .copy, "first entry accepts a batch")
        func stillReceiving() -> Bool {
            d.target === original && original.windowNumber == windowID && receiver.window === original
                && original.isVisible && !original.ignoresMouseEvents && d.panel.isVisible
                && original.frame.contains(d.panel.frame) && original.frame.contains(landing)
                && d.panel.ignoresMouseEvents && d.incoming
        }
        c.check(stillReceiving(), "same receiving window covers panel, animation ignores mouse")
        c.check(d.panel.isKeyWindow && !original.isKeyWindow && !d.badge.isKeyWindow,
                "file drag focuses the glass without replacing the receiver")
        // The window may have expanded since draggingEntered, so refresh local coordinates.
        x.position(at: original, screenPoint: landing)
        disarmAfterMouseUp()
        if delayed {
            await pauseMS(165)
            c.check(armed && stillReceiving(), "mouse-up keeps receiver alive beyond 90ms before prepare")
        }
        let prepared = receiver.prepareForDragOperation(x)
        c.check(prepared, "prepare accepts first release")
        if delayed {
            await pauseMS(105)
            c.check(armed && stillReceiving(), "receiver remains live between prepare and perform")
        }
        let previewFrame = d.panel.frame
        let released = CACurrentMediaTime()
        let accepted = prepared && receiver.performDragOperation(x)
        c.check(accepted, "perform accepts seven files on first release")
        if accepted {
            // The receiver snapshots URLs synchronously. AppKit must finish
            // the drop before the main queue commits the new panel geometry.
            c.check(d.panel.frame == previewFrame, "receiver keeps its frame until the drop returns")
            c.check(!receiver.performDragOperation(x), "duplicate perform in same sequence rejected")
            await pauseMS(75)
            d.canvas.layoutSubtreeIfNeeded()
            let ids = list.files.map(\.id)
            c.check(count == urls.count && list.files.map(\.url) == urls, "all seven URLs committed in order")
            c.check(d.panel.frame.maxY == previewFrame.maxY && d.panel.frame.width == previewFrame.width &&
                    d.panel.frame.height - previewFrame.height == ShelfLayout.mainControl + ShelfLayout.bodyGap,
                    "drop adds only the footer below the existing row when quota is hidden")
            let earlyCenters = d.qaCenters
            print("DROP75", d.qaName, "delayed", delayed, "visible", d.canvas.qaContentAlpha > 0,
                  "elapsed_ms", Int(1000 * (CACurrentMediaTime() - released)))
            await d.canvas.qaAwaitReveal()
            c.check(d.canvas.qaContentAlpha > 0 && d.qaVisibleTiles.contains { ($0.layer?.opacity ?? 0) > 0 }
                    && CACurrentMediaTime() - released < 0.30,
                    "file row visible within capture limit plus reveal budget")
            c.check(d.qaVisibleTiles.map(\.file.url) == Array(urls.prefix(5)), "first five tiles installed after commit")
            c.check(active === d && d.qaOpen && !d.panel.ignoresMouseEvents && !original.isVisible,
                    "interactive file panel replaces drag target after delivery")
            receiver.draggingExited(x)
            let update = receiver.draggingUpdated(x)
            let enter = receiver.draggingEntered(x)
            c.check(update.isEmpty && enter.isEmpty, "late update and enter of completed sequence ignored")
            if !delayed {
                await pauseMS(30)
                qaEarlyInteraction(d, centers: earlyCenters, multi: false, since: released, c)
            }
            await pauseMS(410)
            c.check(d.qaVisibleTiles.map(\.file.url) == Array(urls.prefix(5)) && d.canvas.qaContentAlpha == 1,
                    "five file icons fully shown after expansion")
            if !delayed {
                c.check(d.qaFixedCenters(earlyCenters), "75ms file centers match settled screen coordinates")
            }
            c.check(d.canvas.qaShoulderJoin(), "shoulders cover both glass cuts or leave external glass intact")
            let settledCenters = d.qaCenters
            let settledTiles = d.qaVisibleTiles.map(ObjectIdentifier.init)
            c.check(active === d && d.qaOpen && list.files.map(\.id) == ids,
                    "stale exit and cleanup leave committed references intact")
            qaMove(d.qaOutside)
            await pauseMS(775)
            c.check(active == nil && d.badge.isVisible && !d.panel.isVisible, "can leave after first drop")
            c.check(!d.panel.isKeyWindow && !d.panel.canBecomeKey, "focus released when panel was dismissed")
            if !d.anchor.hasNotch {
                c.check(d.badgeView.qaSolidCapsule && d.badge.alphaValue == 1 && d.badgeView.alphaValue == 1 &&
                        !d.badge.isKeyWindow && !d.badge.canBecomeKey,
                        "compact file count rests on opaque black without key focus")
                c.check(d.badgeView.qaChildren.contains {
                    guard let field = $0 as? NSTextField else { return false }
                    return field.alphaValue == 1 && !field.isHiddenOrHasHiddenAncestor && field.stringValue.contains("7")
                }, "compact count stays visible at full opacity")
            }
            let hover = d.anchor.hover
            let far = NSPoint(x: delayed ? hover.minX + 2 : hover.maxX - 2, y: hover.minY + 2)
            qaMove(far)
            await pauseMS(110)
            c.check(active == nil && hoverWork == nil, "pausing at old hover corner does not open")
            let outer = NSPoint(x: d.anchor.badge.midX, y: d.anchor.badge.minY - 4)
            let hovered = CACurrentMediaTime()
            qaMove(outer)
            if !delayed {
                // A lateral approach opens only after the ambiguity timeout.
                let dwell = hoverWork == nil ? 0 : UInt64(ShelfLayout.sidePause * 1000)
                await pauseMS(dwell + 105)
                await d.canvas.qaAwaitReveal()
                await pauseMS(45)
                qaEarlyInteraction(d, centers: settledCenters, multi: true, since: hovered, c)
                await pauseMS(425)
                c.check(d.qaFixedCenters(settledCenters), "reopened file centers unchanged through rebound")
            } else {
                await pauseMS(395)
            }
            c.check(!d.badge.frame.contains(outer) && active === d && d.qaOpen,
                    "strip just below visible badge opens shelf")
            if !d.panel.isKeyWindow {
                print("FOCUS", d.qaName, "app active", NSApp.isActive, "key window", NSApp.keyWindow?.windowNumber ?? -1)
            }
            c.check(d.panel.isKeyWindow, "hover focuses the reopened shelf without a click")
            c.check(d.qaVisibleTiles.map(ObjectIdentifier.init) == settledTiles,
                    "reopening the same file page reuses its five original tiles")
            qaMove(d.qaOutside)
            await pauseMS(775)
            c.check(active == nil && !d.panel.isVisible && d.badge.isVisible, "leaving expanded hover region retracts")
        }
        if armed { endTargets() }
        remove(Set(list.files.map(\.id)))
        if active != nil { collapse() }
        if displays.contains(where: { $0.closing }) { await pauseMS(365) }
        c.check(count == 0 && displays.allSatisfy(\.qaIdle), "ready for a fresh drag")
        c.check(displays.allSatisfy { !$0.canvas.qaChildren.contains(where: { $0 is ShelfTile }) },
                "empty shelf discards cached tiles on both displays")
    }

    func qaBatch(_ d: ShelfDisplay, _ x: TestDrag, _ urls: [URL], _ c: ShelfChecks) async {
        c.context = d.qaName + " batch"
        ShelfTestInput.mouseLocation = d.qaOutside
        list.add(Array(urls.dropFirst(2)))
        refreshBadges()
        guard await qaDrop(x, into: d, files: Array(urls.prefix(2)), checks: c) else {
            remove(Set(list.files.map(\.id)))
            return
        }
        d.canvas.layoutSubtreeIfNeeded()
        let tiles = d.qaVisibleTiles
        c.check(count == urls.count && tiles.first?.file.url == urls.first && tiles.dropFirst().first?.file.url == urls[1],
                "new files first, previous page already full")
        c.check(tiles.count == 5, "five file icons on first page, measured \(tiles.count)")
        let statusFields = d.canvas.qaChildren.compactMap { $0 as? NSTextField }.filter {
            !$0.isHiddenOrHasHiddenAncestor && !$0.stringValue.isEmpty
        }
        let bottomOfTiles = tiles.map { $0.convert($0.bounds, to: d.canvas).maxY }.max() ?? 0
        c.check(!statusFields.contains { $0.convert($0.bounds, to: d.canvas).midY > bottomOfTiles }
                && !statusFields.contains { $0.stringValue == "松开即可暂存" },
                "files visible immediately, no permanent footer below row")
        print("LAYOUT", d.qaName, "panel", d.panel.frame, "items", tiles.count,
              "content-height", d.canvas.bounds.height - d.anchor.cameraHeight)
        c.check(d.panel.frame.width > 3 * (d.canvas.bounds.height - d.anchor.cameraHeight - 21),
                "panel is wide and shallow")
        await pauseMS(2100)
        c.check(active === d && d.qaOpen && dismissWork == nil, "open at camera or capsule for 2.1s after stale exit events")
        let rects = d.qaVisibleTiles.map { $0.convert($0.bounds, to: d.canvas) }
        c.check(!rects.isEmpty && rects.allSatisfy { d.canvas.bounds.contains($0) && $0.minY >= d.anchor.cameraHeight }
                && zip(rects, rects.dropFirst()).allSatisfy { $0.maxX <= $1.minX && abs($0.midY - $1.midY) < 1 },
                "icons fit a single row below the camera")
        // performClick alone would miss a glass view intercepting the first mouse down.
        func reachable(_ view: NSView) -> Bool {
            let center = view.convert(view.bounds.midpoint, to: d.canvas.superview)
            guard let hit = d.canvas.hitTest(center) else { return false }
            return hit === view || hit.isDescendant(of: view)
        }
        let glass = d.canvas.qaGlass
        let appearance = GlassAppearance.shared
        let opaque = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        c.check(glass?.style == (opaque ? .regular : appearance.nsGlassStyle) &&
                (opaque || glass?.tintColor == nil) &&
                glass?.alphaValue == 1 && glass?.isHiddenOrHasHiddenAncestor == false,
                "native glass uses current settings and is visible")
        c.check(d.canvas.qaGlassContent.map { root in tiles.allSatisfy { $0.isDescendant(of: root) } } == true,
                "file row belongs to the full-opacity content of the glass panel")
        c.check(!d.panel.canBecomeMain && !d.panel.ignoresMouseEvents && !d.badge.canBecomeKey && !d.target.canBecomeKey,
                "only the visible glass can accept focus and receive clicks")
        c.check(tiles.count == 5 && tiles.allSatisfy(reachable), "all five file centers accept clicks")
        let removeButtons = tiles.flatMap { $0.qaChildren.compactMap { $0 as? CircularCloseButton } }
        c.check(removeButtons.count == 5 && removeButtons.allSatisfy(reachable), "each remove button accepts clicks")
        let pagers = d.canvas.qaPagers
        c.check(pagers.count == 2 && pagers.allSatisfy(reachable), "both SwiftUI page controls receive hits")
        c.check(d.canvas.qaHeaderVisible && d.canvas.chromeModel.showClear && d.canvas.chromeModel.onClose != nil,
                "header visible with clear and close actions")
        d.canvas.selectAllFiles()
        if let first = tiles.first {
            let all = d.canvas.export(first.file.id)
            c.check(all.count == urls.count && d.canvas.qaSelected.count == urls.count, "command-A selects all pages")
            endExport([])
            d.canvas.setSelection([])
            c.check(count == urls.count && d.qaVisibleTiles.count == 5, "cancel keeps all files after multi-selection")
        }
        if let next = pagers.last {
            d.qaClick(next)
            await pauseMS(100)
            c.check(d.qaVisibleTiles.map(\.file.url) == Array(urls.dropFirst(5)), "page two contains remaining files")
            if let prev = d.canvas.qaPagers.first { d.qaClick(prev) }
            await pauseMS(100)
            c.check(d.qaVisibleTiles.map(\.file.url) == Array(urls.prefix(5)), "return to first page")
        }
        let originalCenters = d.qaCenters
        // Reverse twice inside one 270ms transition. A stale callback must not
        // hide the current view or leave the display link running.
        for tab: ShelfTab in [.clipboard, .files, .clipboard, .files] {
            switchTab(tab, on: d)
            await pauseMS(50)
            c.check(d.canvas.qaTabOpacity > 0.95, "no blank frame during rapid switch to \(tab)")
        }
        await pauseMS(400)
        c.check(d.canvas.qaFilesSettled && d.qaFixedCenters(originalCenters),
                "only files shown and animation stopped after rapid reversal")
        c.check(d.canvas.qaPanelPlate, "tab reversal retains one dark gradient on both displays")
        qaMove(d.panel.frame.midpoint)
        qaMove(d.qaOutside)
        await pauseMS(150)
        c.check(active === d && dismissWork != nil, "still open 150ms after exit")
        qaMove(d.panel.frame.midpoint)
        await pauseMS(410)
        c.check(active === d && d.qaOpen && dismissWork == nil, "return inside cancels pending close")
        qaMove(d.qaOutside)
        await pauseMS(125)
        ShelfTestInput.mouseLocation = d.qaEdge
        await pauseMS(350)
        c.check(active === d && d.qaOpen && dismissWork == nil, "position rechecked after missed enter event")
        qaMove(d.qaOutside)
        await pauseMS(185)
        c.check(active === d && d.qaOpen, "still open before the 240ms dismissal delay")
        await pauseMS(250)
        c.check(active == nil && (d.closing || !d.panel.isVisible), "outside 435ms, retracting or already retracted")
        await pauseMS(340)
        c.check(!d.panel.isVisible && d.badge.isVisible, "outside 775ms, badge visible")
        ShelfTestInput.mouseLocation = d.anchor.badge.midpoint
        _ = d.badgeView.accessibilityPerformPress()
        await pauseMS(205)
        c.check(d.panel.isKeyWindow, "direct badge press focuses the shelf")
        d.panel.cancelOperation(nil)
        await pauseMS(400)
        c.check(!d.panel.isKeyWindow && !d.panel.isVisible, "cancel closes the focused panel")
        c.check(!d.panel.isVisible && count == urls.count, "manual close inside preserves files")
        _ = d.badgeView.accessibilityPerformPress()
        await pauseMS(230)
        remove(Set(list.files.map(\.id)))
        await pauseMS(390)
        c.check(count == 0 && displays.allSatisfy(\.qaIdle) && !hoverMonitors.isEmpty,
                "clear restores the idle hub and retains hover detection")
    }

    func qaSingle(_ d: ShelfDisplay, other: ShelfDisplay, _ x: TestDrag, file: URL, _ c: ShelfChecks) async {
        c.context = d.qaName + " single"
        guard await qaDrop(x, into: d, files: [file], checks: c), let item = list.files.first else { return }
        c.check(d.qaVisibleTiles.map(\.file.url) == [file], "single visible item")
        qaMove(d.qaOutside)
        await pauseMS(780)
        c.check(count == 1 && displays.allSatisfy { $0.badge.isVisible && !$0.panel.isVisible },
                "one item shows a collapsed badge on each display")
        c.check(!d.anchor.hover.isEmpty && d.anchor.hover.contains(d.qaBadge)
                && d.badge.frame.contains(d.qaBadge), "visible badge intersects hover target")
        c.check(abs(d.badge.frame.midX - d.anchor.center - (d.anchor.hasNotch ? 20 : 0)) <= 1, "counter is right of camera or centered without camera")
        if d.anchor.hasNotch {
            let margin = d.badgeView.cornerInset
            let edge = NSPoint(x: 1, y: d.badgeView.bounds.midY)
            let curve = ShelfNotchCorners.outline(totalWidth: d.badge.frame.width, extra: 0, reach: margin,
                                                  fadeSpan: 0, overlap: 0.5)
            let sides = [margin / 2, d.badge.frame.width - margin / 2]
            c.check(margin > 0 && sides.allSatisfy { x in
                curve.contains(CGPoint(x: x, y: 0.5)) && !curve.contains(CGPoint(x: x, y: margin * 0.9))
            }, "compact notch has two outward top curves")
            c.check(d.badgeBodyFrame.width == d.anchor.neck + ShelfLayout.countWing &&
                    d.badgeView.hitTest(edge) == nil && d.badgeView.hitTest(d.badgeView.bounds.midpoint) != nil,
                    "curves add no extra button area or shift the counter")
        } else {
            c.check(d.badgeView.cornerInset == 0 && d.badgeBodyFrame == d.badge.frame, "external capsule has no notch extensions")
        }
        let a = d.anchor
        let start = NSPoint(x: a.hover.minX - 60, y: d.qaBadge.y)
        let end = NSPoint(x: a.hover.maxX + 60, y: d.qaBadge.y)
        qaMove(start)
        qaMove(d.qaBadge)
        c.check(hoverWork != nil && active == nil, "side entry does not open while crossing")
        qaMove(end)
        await pauseMS(105)
        c.check(active == nil && !d.panel.isVisible && hoverWork == nil, "crossing cancels pending open")
        let outside = NSPoint(x: a.center, y: a.approach.minY - 20)
        let early = NSPoint(x: a.center, y: a.hover.minY - 21)
        keyboardIdle = { 0.1 }
        qaMove(outside)
        qaMove(early)
        c.check(active === d && d.qaOpen && hoverWork == nil && !a.hover.contains(early),
                "upward motion opens synchronously before entering the inner region")
        await pauseMS(250)
        c.check(active === d && d.qaOpen && d.qaVisibleTiles.first?.file.id == item.id,
                "same single file visible after approach")
        c.check(!d.panel.isKeyWindow, "recent typing prevents automatic focus")
        keyboardIdle = { 2 }
        qaMove(d.qaOutside)
        await pauseMS(412)
        c.check(active == nil && d.closing && d.canReverseClose, "automatically retracting")
        qaMove(outside)
        qaMove(d.qaBadge)
        c.check(active === d && d.qaOpen, "reversing during retraction instantly reopens")
        c.check(d.panel.isKeyWindow, "return after typing focuses without clicking")
        await pauseMS(320)
        c.check(active === d && d.qaOpen && d.qaVisibleTiles.first?.file.id == item.id,
                "old close completion cannot hide the reopened panel")
        d.canvas.closeShelf()
        await pauseMS(310)
        qaMove(d.qaBadge)
        await pauseMS(95)
        c.check(active == nil && d.awaitExit, "an explicit close does not reopen under a stationary pointer")
        qaMove(end)
        qaMove(d.qaBadge)
        await pauseMS(100)
        c.check(active === d && d.qaOpen, "stopping over the badge after sideways motion still works")
        qaMove(d.qaOutside)
        await pauseMS(195)
        qaMove(other.qaBadge)
        await pauseMS(590)
        c.check(active === other && other.qaOpen, "new shelf survives the other screen closing")
        qaMove(d.qaBadge)
        await pauseMS(570)
        c.check(active === d && d.qaOpen, "direct return to the first screen")
        let outbound = d.canvas.export(item.id)
        c.check(outbound.map { $0.0 } == [item.id], "single outbound URL prepared")
        endExport([])
        c.check(count == 1 && list.files.first?.id == item.id, "cancelled outbound drag keeps item")
        qaMove(d.qaOutside)
        await pauseMS(770)
        c.check(!d.panel.isVisible && d.badge.isVisible, "cancelled drag can retract")
        qaMove(other.qaBadge)
        await pauseMS(385)
        c.check(active === other && other.qaVisibleTiles.first?.file.id == item.id, "retrieve same item on other display")
        let transferred = other.canvas.export(item.id)
        c.check(transferred.first?.0 == item.id, "handoff from second display")
        endExport(.copy)
        await pauseMS(365)
        c.check(count == 0 && displays.allSatisfy(\.qaIdle), "accepted handoff removes only the shelf reference")
    }

    func qaCross(_ a: ShelfDisplay, _ b: ShelfDisplay, _ x: TestDrag, file: URL, _ c: ShelfChecks) async {
        c.context = "cross-display"
        guard let source = a.target.contentView as? ShelfDropView,
              let destination = b.target.contentView as? ShelfDropView else {
            c.check(false, "both receiving views present")
            return
        }
        c.check(x.load([file]), "load single file")
        ShelfTestInput.mouseLocation = a.qaEdge
        x.position(at: a.target, screenPoint: a.qaEdge)
        qaArm()
        x.draggingSourceOperationMask = []
        c.check(source.draggingEntered(x).isEmpty && !source.prepareForDragOperation(x), "unsupported operation rejected")
        x.draggingSourceOperationMask = [.copy, .move, .generic]
        _ = source.draggingEntered(x)
        await pauseMS(180)
        source.draggingExited(x)
        ShelfTestInput.mouseLocation = b.qaEdge
        x.position(at: b.target, screenPoint: b.qaEdge)
        _ = destination.draggingEntered(x)
        await pauseMS(430)
        c.check(!a.panel.isVisible && a.target.isVisible && active === b && b.incoming && b.panel.isVisible,
                "drag moves between screens and restores the first target")
        b.panel.cancelOperation(nil)
        c.check(active == nil && b.target.isVisible && b.target.frame.contains(b.panel.frame),
                "Escape dismisses glass and shields the release point")
        c.check(destination.draggingUpdated(x).isEmpty && !destination.prepareForDragOperation(x)
                && !destination.performDragOperation(x) && source.draggingEntered(x).isEmpty,
                "Escape rejects a late drop on either display")
        destination.draggingExited(x)
        ShelfTestInput.mouseLocation = b.qaOutside
        endTargets()
        await pauseMS(385)
        c.check(active == nil && count == 0 && displays.allSatisfy(\.qaIdle), "cancel across screens returns to empty state")
    }

    func qaQuotaRings(_ d: ShelfDisplay, _ c: ShelfChecks) {
        let providers = AIProviderID.allCases.map(AIQuotaSnapshot.notDetected)
        let cameraRight = d.anchor.center + d.anchor.neck / 2
        let dragArea = d.anchor.trigger
        defer { refreshBadges() }
        for n in [2, 4, 3, 1, 0] {
            let snapshots = Array(providers.prefix(n))
            for (count, activity) in [(0, ShelfActivity.none), (7, .processing(0.5))] {
                c.context = "right rings=\(n) files=\(count)"
                let left: CGFloat = activity == .none ? 0 : ShelfLayout.activityWing
                let right = ShelfLayout.rightWingWidth(quotaCount: n, hasFiles: count > 0)
                d.updateBadgeGeometry(leftWing: left, rightWing: right, externalWidth: 100)
                d.badgeView.update(count, folder: false, activity: activity, notchQuota: snapshots)
                let strips = d.badgeView.qaChildren.compactMap { $0 as? NSHostingView<NotchQuotaStrip> }.filter { !$0.isHidden }
                c.check(strips.count == (n == 0 ? 0 : 1) && (strips.first?.rootView.snapshots ?? []) == snapshots,
                        "one strip keeps all providers in order, and hides when empty")
                c.check(d.anchor.trigger == dragArea && d.badgeBodyFrame.maxX == cameraRight + right,
                        "badge grows to the right without changing file drop bounds")
                guard let strip = strips.first else { continue }
                if let caption = d.caption {
                    caption.update(count, activity: activity, notchQuota: snapshots)
                    let stripHost = caption.qaChildren.compactMap { $0 as? NSHostingView<NotchQuotaStrip> }.first
                    let stationary = strip.frame
                    caption.setNotchExpansion(0.25)
                    let moving = stripHost?.rootView.expansion == 0.25 && strip.rootView.expansion == 0
                    caption.setNotchExpansion(1)
                    caption.setNotchExpansion(0)
                    c.check(moving && stripHost?.rootView == strip.rootView && stationary == strip.frame,
                            "moving indicators match the resting strip without resizing its hit area")
                }
                let rect = d.badge.convertToScreen(strip.convert(strip.bounds, to: nil))
                c.check(rect.minX == cameraRight + 5 && rect.width == NotchQuotaStrip.width(for: n) &&
                        rect.maxX <= d.badgeBodyFrame.maxX - (count > 0 ? 34 : 0),
                        "rings stay right of the camera and clear of the count")
                let edge = NSPoint(x: d.badgeBodyFrame.maxX - 1, y: d.badgeBodyFrame.midY)
                c.check(d.anchor.idleHoverRect.contains(edge) && d.anchor.acceptsPause(at: edge) &&
                        d.anchor.arrival(at: edge, from: nil, elapsed: 0) == .open,
                        "rightmost item responds to hover")
            }
        }
    }

    func qaEmptyHover(_ notch: ShelfDisplay, _ external: ShelfDisplay, _ c: ShelfChecks) async {
        c.context = "empty shelf"
        c.check(count == 0 && idleModule == .aiQuota, "AI quota selected for the external capsule")
        let canvas = notch.canvas
        let state = canvas.clipboardState
        let focus = state.focusTrigger
        let tab = canvas.activeTab
        qaMove(notch.qaOutside)
        qaMove(notch.qaEdge)
        await pauseMS(35)
        c.check(canvas.qaHasClipboardLayout && !canvas.qaAnimating && canvas.activeTab == tab &&
                !notch.panel.isVisible && !notch.panel.isKeyWindow && state.focusTrigger == focus,
                "first clipboard layout during dwell does not open, switch tabs or acquire focus")
        await pauseMS(665)
        c.check(active === notch && canvas.activeTab == .clipboard && state.focusTrigger > focus,
                "idle notch opens clipboard even when the external capsule shows AI quota")
        c.check(notch.panel.isKeyWindow, "idle notch gives keyboard focus to the clipboard glass")
        c.check(canvas.qaMotionDuration(20 * 1001.0 / 30_000), "full clipboard opening takes 667 ms with motion enabled")
        c.check(canvas.qaPanelPlate, "clipboard keeps native glass, dark center and translucent lower rim")
        if let scroll = canvas.qaChildren.compactMap({ $0 as? NSScrollView }).first(where: { !$0.isHiddenOrHasHiddenAncestor }),
           let bar = scroll.verticalScroller, let manager = clipboardManager {
            scroll.flashScrollers()
            await pauseMS(155)
            let thumb = bar.convert(bar.rect(for: .knob), to: canvas)
            let cardEdge = canvas.bounds.width - ShelfLayout.edgeInset(floating: false)
            let glassEdge = canvas.bounds.width - ShelfLayout.glassInset(floating: false)
            let viewport = scroll.contentView.convert(scroll.contentView.bounds, to: canvas)
            c.check(thumb.width > 0 && thumb.minX > min(cardEdge, viewport.maxX) && thumb.maxX < glassEdge,
                    "native scroll thumb sits between clipboard rows and glass edge")
            state.selectedID = manager.items.first?.id
            for (key, character) in [(UInt16(126), "\u{f700}"), (UInt16(125), "\u{f701}")] {
                let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: notch.panel.windowNumber,
                    context: nil, characters: character, charactersIgnoringModifiers: character,
                    isARepeat: false, keyCode: key)
                c.check(event.map { canvas.handleClipboardKeyEvent($0) } == true, "clipboard handles arrow \(key)")
                await pauseMS(430)
                let last = key == 126
                let atEdge = last ? scroll.contentView.bounds.maxY >= scroll.contentView.documentRect.maxY - 1
                                  : scroll.contentView.bounds.minY < 1
                c.check(atEdge && state.selectedID == (last ? manager.items.last?.id : manager.items.first?.id),
                        "arrow \(key) scrolls to the wrapped selection")
            }
        } else {
            c.check(false, "clipboard scroll view is visible")
        }
        collapse(automatic: true)
        c.check(canvas.qaMotionDuration(9 * 1001.0 / 30_000), "full clipboard closing takes 300 ms with motion enabled")
        await pauseMS(400)
        qaMove(external.qaOutside)
        qaMove(external.qaEdge)
        await pauseMS(650)
        c.check(active === external && external.canvas.activeTab == .clipboard,
                "empty external AI capsule opens clipboard on hover")
        c.check(external.canvas.qaPanelPlate, "external clipboard opens dark without waiting for capture")
        c.check(external.canvas.qaMotionDuration(20 * 1001.0 / 30_000), "external clipboard opening matches the notch")
        // Test closing from the fully expanded endpoint. A reversal has
        // a shorter duration determined by the distance left to travel.
        let deadline = CACurrentMediaTime() + 0.65
        while external.canvas.qaAnimating && CACurrentMediaTime() < deadline { await pauseMS(8) }
        c.check(!external.canvas.qaAnimating, "external clipboard settles before the full close")
        let badgeFrame = external.badge.frame
        c.check(!external.badge.isVisible && !external.badgeUnderlay && external.caption == nil,
                "only the expanded surface is present at full size")
        collapse(automatic: true)
        c.check(external.canvas.qaMotionDuration(9 * 1001.0 / 30_000), "external clipboard closing matches the notch")
        c.check(external.closing && external.badgeUnderlay && external.badge.isVisible &&
                external.badge.ignoresMouseEvents && external.badge.frame == badgeFrame,
                "return exposes the stationary non-key capsule before the panel leaves")
        await pauseMS(400)
        c.check(external.qaIdle && !external.badgeUnderlay && !external.badge.ignoresMouseEvents &&
                external.badge.frame == badgeFrame && !external.badge.isKeyWindow,
                "the same capsule is ready for a click without being re-created")
        c.check(external.badgeView.qaSolidCapsule && external.badge.alphaValue == 1 && external.badgeView.alphaValue == 1,
                "resting external capsule is opaque black without a second glass surface")
        let externalFocus = external.canvas.clipboardState.focusTrigger
        c.check(external.badgeView.accessibilityLabel() == "展开" + Pane.clipboard.title,
                "external badge announces the actual destination")
        _ = external.badgeView.accessibilityPerformPress()
        await pauseMS(420)
        c.check(active === external && external.canvas.activeTab == .clipboard &&
                external.canvas.clipboardState.focusTrigger > externalFocus && external.panel.isKeyWindow,
                "direct external badge press focuses clipboard with an empty shelf")
        switchTab(.files, on: external)
        await pauseMS(420)
        c.check(external.canvas.activeTab == .files && external.canvas.qaPanelPlate,
                "explicit external shelf switch keeps the same gradient and no color monitor")
        collapse(automatic: true)
        await pauseMS(400)
        clipboardEnabled = false
        canvas.clipboardEnabled = false
        qaMove(notch.qaOutside)
        qaMove(notch.qaEdge)
        await pauseMS(650)
        c.check(active === notch && canvas.activeTab == .files, "disabled clipboard falls back to files")
        collapse(automatic: true)
        await pauseMS(400)
        external.canvas.clipboardEnabled = false
        _ = external.badgeView.accessibilityPerformPress()
        c.check(active === external && external.canvas.activeTab == .files,
                "external badge also respects the disabled clipboard")
        collapse(automatic: true)
        await pauseMS(400)
        external.canvas.clipboardEnabled = true
        clipboardEnabled = true
        canvas.clipboardEnabled = true
    }

    func qaProcessing(_ root: URL, _ c: ShelfChecks) async throws {
        guard FileProcessorCache.processedDirectory.resolvingSymlinksInPath().path.hasPrefix(root.path + "/"),
              let ctx = CGContext(data: nil, width: 400, height: 300, bitsPerComponent: 8, bytesPerRow: 1600,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels = ctx.data?.assumingMemoryBound(to: UInt32.self) else {
            c.check(false, "isolated image fixture and cache")
            return
        }
        for i in 0..<(400 * 300) { pixels[i] = (UInt32(i) &* 0x11022a13) | 0xff000000 }
        let png = root.appendingPathComponent("sample.png")
        let note = root.appendingPathComponent("other.txt")
        guard let image = ctx.makeImage(),
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            c.check(false, "synthetic PNG creation")
            return
        }
        try data.write(to: png)
        try Data("other".utf8).write(to: note)
        pointerLocation = { ShelfTestInput.mouseLocation }
        enabled = true
        configureDisplays()
        c.check(!displays.isEmpty, "display available")
        for d in displays {
            c.context = d.qaName + " reprocessing"
            ShelfTestInput.mouseLocation = d.qaEdge
            addFiles([png, note])
            await pauseMS(800)
            guard let tile = d.qaVisibleTiles.first else { c.check(false, "image tile"); return }
            c.check(d.canvas.qaSelected.isEmpty, "ordinary drop keeps default selection")
            d.qaClick(tile)
            await pauseMS(300)

            // Send local mouse events through the real SwiftUI buttons. Invoking
            // model callbacks alone misses dead controls after a glass transition.
            let initial = d.canvas.qaProcessingButtons(height: ShelfLayout.mainControl).prefix(2)
                .map { $0.convert($0.bounds, to: d.canvas).midX }
            func openDrawer(_ drawer: NotchDrawerMode) async -> Bool {
                let buttons = d.canvas.qaProcessingButtons(height: ShelfLayout.mainControl)
                let centers = buttons.prefix(2).map { $0.convert($0.bounds, to: d.canvas).midX }
                c.check(centers.count == 2 && centers == initial, "convert and compress stay in place")
                let index = drawer == .imageFormat ? 0 : 1
                if buttons.indices.contains(index) { d.qaClick(buttons[index]) }
                await pauseMS(320)
                let opened = d.canvas.activeDrawer == drawer
                c.check(opened, "\(drawer) opens on click")
                return opened
            }
            var saved = [png: data]
            // A lighter re-encode of the extreme JPG should be skipped without losing the selection.
            let steps: [(NotchDrawerMode, Int, String?)] = [
                (.imageFormat, 0, "jpg"), (.imageFormat, 0, "jpg"),
                (.imageCompress, 1, "jpg"), (.imageCompress, 2, "jpg"),
                (.imageCompress, 0, nil), (.imageFormat, 1, "png")
            ]
            for (drawer, option, ext) in steps {
                guard await openDrawer(drawer) else { return }
                let options = d.canvas.qaProcessingButtons(height: ShelfLayout.compactControl)
                guard options.count == (drawer == .imageFormat ? 5 : 8) else {
                    c.check(false, "drawer buttons visible")
                    return
                }
                let before = count
                let previous = d.canvas.qaSelected
                d.qaClick(options[option])
                if drawer == .imageCompress {
                    await pauseMS(90)
                    d.qaClick(options[7]) // Start compression
                }
                for _ in 0..<200 {
                    await pauseMS(25)
                    if !processor.isBusy && (count > before || processor.isError || (ext == nil && processor.lastProcessedURLs.isEmpty)) { break }
                }
                await pauseMS(230)
                guard let ext else {
                    c.check(count == before && d.canvas.qaSelected == previous && processor.lastProcessedURLs.isEmpty &&
                            processor.statusMessage?.contains("未变小") == true, "skip larger copy, retain the input for retry")
                    continue
                }
                guard count == before + 1, let result = list.files.first,
                      processor.lastProcessedURLs == [result.url], d.canvas.qaSelected == [result.id],
                      result.url.pathExtension == ext,
                      CGImageSourceCreateWithURL(result.url as CFURL, nil) != nil else {
                    c.check(false, "\(drawer) single new \(ext) selected, status \(processor.statusMessage ?? "-")")
                    return
                }
                saved[result.url] = try Data(contentsOf: result.url)
                c.check(d.canvas.chromeModel.canCopyResult && d.canvas.chromeModel.statusMessage != nil,
                        "\(drawer) latest \(ext) selected and copy available during feedback")
            }
            await pauseMS(3600)
            c.check(d.canvas.chromeModel.statusMessage == nil, "completion message timed out")
            guard await openDrawer(.imageCompress) else { return }
            let tiles = d.qaVisibleTiles
            guard tiles.count >= 2 else { c.check(false, "previous results visible"); return }
            let earlier = tiles[1]
            d.qaClick(earlier)
            await pauseMS(150)
            c.check(d.canvas.qaSelected == [earlier.file.id], "earlier JPG remains selectable")
            d.qaClick(tiles[0], flags: .command)
            await pauseMS(150)
            guard await openDrawer(.imageFormat) else { return }
            guard let jpg = d.canvas.qaProcessingButtons(height: ShelfLayout.compactControl).first else {
                c.check(false, "batch format options")
                return
            }
            let oldCount = count
            d.qaClick(jpg)
            for _ in 0..<200 {
                await pauseMS(25)
                if count > oldCount || processor.isError { break }
            }
            c.check(count == oldCount + 2 && d.canvas.qaSelected == Set(list.files.prefix(2).map(\.id)),
                    "only the new batch is selected for the next action")
            c.check(saved.count == 6 && saved.allSatisfy { (try? Data(contentsOf: $0.key)) == $0.value },
                    "original and every intermediate file unchanged")
            remove(Set(list.files.map(\.id)))
            await pauseMS(450)
        }
    }

    func qaTouchDrop(_ temp: URL, _ c: ShelfChecks) async throws {
        precondition(dragBoard.name != .drag)
        c.context = "touch drop"
        let file = temp.appendingPathComponent("touch.txt")
        try Data("touch".utf8).write(to: file)
        let x = TestDrag()
        defer { dragBoard.releaseGlobally(); x.draggingPasteboard.releaseGlobally() }
        // Compare identical island states, independent of other apps' live status.
        let island = DynamicIslandCoordinator.shared
        let original = island.simulatedState
        island.simulatedState = .idle
        defer { island.simulatedState = original }
        enabled = true
        configureDisplays()
        guard let d = displays.first, let receiver = d.target.contentView as? ShelfDropView else {
            c.check(false,"missing screen or receiver"); return
        }
        print("DISPLAY", d.screen.frame, "island", d.anchor.isDynamicIsland, "trigger", d.anchor.trigger)
        let normal = d.anchor.trigger
        let hover = d.anchor.hover
        ShelfTestInput.mouseLocation = d.qaOutside
        dragBoard.clearContents()
        dragBoard.setString("not a file", forType: .string)
        observeTouchDrag(ended: false)
        await pauseMS(100)
        c.check(!armed && !d.target.isVisible && active == nil, "ordinary contact never intercepts input")
        observeTouchDrag(ended: true)
        c.check(detectionRetry == nil && !touchDragging, "lift stops probing")
        observeTouchDrag(ended: false)
        await pauseMS(540)
        dragBoard.clearContents()
        c.check(dragBoard.writeObjects([file as NSURL]), "publish delayed file URL")
        await pauseMS(140)
        c.check(armed && d.target.isVisible && !d.panel.isVisible, "arm without mouse or premature tray")
        await pauseMS(630)
        c.check(armed && touchDragging && d.target.isVisible, "no mouse-up timeout while moving to top")
        c.check(x.load([file]), "separate dragging pasteboard")
        let zone = d.target.frame
        print("TOUCH ZONE", zone, "hover", hover, "current", d.anchor.hover)
        let left = NSPoint(x: zone.minX + 2, y: zone.minY + 2)
        let right = NSPoint(x: zone.maxX - 2, y: zone.minY + 2)
        c.check(zone.minX == max(d.screen.frame.minX, normal.minX - 96) &&
                zone.maxX == min(d.screen.frame.maxX, normal.maxX + 96) &&
                zone.minY == max(d.screen.frame.minY, normal.minY - 48) && zone.maxY == normal.maxY,
                "touch extends sideways and down, preserving the top edge")
        c.check(!normal.contains(left) && !normal.contains(right) &&
                [left,right].allSatisfy { receiver.bounds.contains(d.target.convertPoint(fromScreen:$0)) },
                "both new lower corners land inside the actual receiving view")
        c.check(d.anchor.trigger == normal && d.anchor.hover == hover, "hover and pointer zones unchanged")
        if d.anchor.isDynamicIsland {
            let width = d.anchor.badge.width
            d.updateSatelliteGeometry(state: .compactActivity(rightEdge: d.anchor.center + 155),
                                      policy: .shiftRight, satelliteWidth: width, animated: false)
            c.check(d.target.frame.maxX == min(d.screen.frame.maxX, d.anchor.trigger.maxX + 96) &&
                    d.target.frame.minY == zone.minY, "shifted island keeps touch margins")
            d.updateSatelliteGeometry(state: .idle, policy: .shiftRight, satelliteWidth: width, animated: false)
            c.check(d.target.frame == zone, "touch zone restored after island returns")
        }
        x.position(at: d.target, screenPoint: left)
        c.check(receiver.draggingEntered(x) == .copy && d.incoming && d.panel.isVisible, "file opens tray on entry")
        c.check(d.target.frame.contains(zone), "expanded receiver retains touch margins")
        x.position(at: d.target, screenPoint: right)
        c.check(receiver.draggingUpdated(x) == .copy, "drag across to opposite new corner")
        c.check(receiver.wantsPeriodicDraggingUpdates(), "receive stationary drag updates")
        observeTouchDrag(ended: true)
        await pauseMS(160)
        c.check(receiver.prepareForDragOperation(x) && receiver.performDragOperation(x), "lift before delayed drop")
        receiver.draggingEnded(x)
        await pauseMS(420)
        c.check(count == 1 && active === d && !d.incoming && !armed && !d.target.isVisible,
                "one file retained despite parked pointer")
        c.check(pinnedOpen && touchOpened, "touch result stays open")
        collapse()
        remove(Set(list.files.map(\.id)))
        await pauseMS(480)
        observeTouchDrag(ended: false)
        c.check(!armed, "old file pasteboard not reused")
        observeTouchDrag(ended: true)
        c.check(d.badgeView.registeredDraggedTypes.contains(.fileURL), "native capsule drop target")
        x.draggingPasteboard.clearContents()
        x.draggingPasteboard.setString("text",forType:.string)
        c.check(d.badgeView.draggingEntered(x).isEmpty && !armed, "reject non-files on capsule")
        c.check(x.load([file]), "private session")
        x.position(at:d.badge,screenPoint:d.qaBadge)
        filesEnabled = false
        observeTouchDrag(ended: false)
        c.check(d.badgeView.draggingEntered(x).isEmpty && detectionRetry == nil && !armed, "disabled shelf")
        filesEnabled = true
        c.check(d.badgeView.draggingEntered(x) == .copy && d.panel.isVisible && d.incoming && armed,
                "private file session opens directly at capsule")
        d.badgeView.draggingExited(x)
        x.position(at:d.target,screenPoint:d.qaEdge)
        c.check(receiver.draggingEntered(x) == .copy && d.target.frame.contains(d.panel.frame),
                "transfer from capsule to expanded receiver")
        receiver.draggingEnded(x)
        await pauseMS(430)
        c.check(!armed && !d.target.isVisible && active == nil && count == 0, "cancel without a mouse-up")
        dragBoard.clearContents()
        dragBoard.writeObjects([file as NSURL])
        observeTouchDrag(ended: false)
        observeTouchDrag(ended: true)
        await pauseMS(560)
        c.check(!armed && !d.target.isVisible && !touchDragging, "lift away from tray removes target")
        dragBoard.clearContents()
        dragBoard.writeObjects([file as NSURL])
        observeTouchDrag(ended: false)
        touchDragUntil = ProcessInfo.processInfo.systemUptime - 1
        await pauseMS(350)
        c.check(!armed && !d.target.isVisible, "lost touch stream expires without blocking clicks")
        dragBoard.clearContents()
        dragBoard.writeObjects([file as NSURL])
        probeFileDrag()
        c.check(armed && !touchDragging && d.target.isVisible, "mouse file drag still arms immediately")
        c.check(d.target.frame == d.anchor.trigger && !d.target.frame.contains(left),
                "mouse receiver returns to original bounds")
        disarmAfterMouseUp()
        await pauseMS(360)
        c.check(!armed && !d.target.isVisible, "mouse-up still removes the target")
        c.check((try? Data(contentsOf: file)) == Data("touch".utf8), "original file unchanged")
    }

    func qaRun(_ c: ShelfChecks) async throws {
        let temp = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true).resolvingSymlinksInPath()
        if CommandLine.arguments.contains("--touch-drop") { return try await qaTouchDrop(temp, c) }
        if CommandLine.arguments.contains("--processing") { return try await qaProcessing(temp, c) }
        if CommandLine.arguments.contains("--groups") { return try await qaGroups(temp, c) }
        if CommandLine.arguments.contains("--markup") { return try await qaMarkup(temp, c) }
        let files = (1...7).map { temp.appendingPathComponent("测试 \($0).txt") }
        let data = files.map { Data($0.lastPathComponent.utf8) }
        for (file, bytes) in zip(files, data) { try bytes.write(to: file, options: .withoutOverwriting) }
        let x = TestDrag()
        defer { x.draggingPasteboard.releaseGlobally() }
        pointerLocation = { ShelfTestInput.mouseLocation }
        try qaPin(temp, c)
        qaHistoryAndCache(temp, c)
        ShelfCanvas.qaPrompts(c)
        ShelfCanvas.qaNotchMotion(c)
        c.context = "both"
        enabled = true
        configureDisplays()
        c.check(Self.selfTest(), "ShelfController.selfTest")
        let fixture = files[0]
        let frame = CGContext(data: nil, width: 96, height: 96, bitsPerComponent: 8, bytesPerRow: 384,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
        var cache = ShelfList()
        cache.add([fixture], fromDock: true, supplied: [fixture: frame])
        c.check(cache.files.first?.preview.frame === frame, "Dock uses supplied pixels")
        cache.add([fixture], fromDock: true)
        c.check(cache.files.first?.preview.frame === frame, "Dock reuses live preview")
        cache.remove(Set(cache.files.map(\.id)))
        cache.add([fixture], fromDock: true)
        c.check(cache.files.first?.preview.frame == nil, "no preview retained after removal")
        for d in displays {
            print("DISPLAY", d.qaName, d.screen.frame, "camera", d.anchor.cameraHeight, "badge", d.anchor.badge)
        }
        guard let notch = displays.first(where: { $0.anchor.hasNotch }),
              let ext = displays.first(where: { !$0.anchor.hasNotch }) else {
            c.check(false, "requires a notched display and an external display")
            return
        }
        c.check(true, "two native display types available")
        c.check(ShelfLayout.mainControl == 30 && ShelfLayout.pagerSide == 28 &&
                ShelfLayout.compactControl == 26 && ShelfLayout.inlineControl == 22,
                "main, pager, secondary and inline button heights")
        c.check(ShelfLayout.bodyGap == 11 && ShelfLayout.cardSide == 86 &&
                ShelfNotchCorners.restingReach == 10, "card spacing and notch corners")
        c.check([0, 25, 28, 32, 38].map { ShelfLayout.externalTopGap(menuBarHeight: $0, scale: 2) }
                == [7, 0.5, 2, 4, 7], "auto-hidden and visible bars use pixel-aligned gaps")
        c.check((0...4).map { ShelfLayout.rightWingWidth(quotaCount: $0, hasFiles: false) } == [0, 38, 68, 98, 128],
                "right wing grows for every visible provider")
        c.check((0...4).map { ShelfLayout.rightWingWidth(quotaCount: $0, hasFiles: true) } == [40, 68, 98, 128, 158],
                "file count follows the right-hand quota rings")
        keyboardIdle = { 2 }
        c.check(displays.allSatisfy(\.qaIdle) && !hoverMonitors.isEmpty, "idle external hub and notch hover available on launch")
        for display in [notch, ext] {
            let height = display.targetHeight(files: [], incoming: false, tab: .files)
            c.check(height == display.targetHeight(files: [], incoming: true, tab: .files) &&
                    height + ShelfLayout.mainControl + ShelfLayout.bodyGap ==
                        display.targetHeight(files: [ShelfFile(fixture)], incoming: false, tab: .files),
                    "no empty footer before or during a drop")
            let camera = display.anchor.cameraHeight
            let topInset = (ShelfLayout.headerControlsHeight - ShelfLayout.compactControl) / 2
            let fileEdge = ShelfLayout.headerHeight(cameraHeight: camera) +
                ShelfLayout.actionRowY(cameraHeight: camera) + ShelfLayout.actionInset + ShelfLayout.mainControl
            let fileBottom = ShelfLayout.filesHeight(cameraHeight: camera) + camera - ShelfLayout.bottomTrim
            let clipboardBottom = display.targetHeight(files: [], incoming: false, tab: .clipboard) + camera - ShelfLayout.bottomTrim
            c.check(topInset == 8 && fileBottom - fileEdge == topInset &&
                    clipboardBottom - ShelfLayout.clipboardFooterY(cameraHeight: camera) - ShelfLayout.mainControl == topInset,
                    "both tabs measure the same top and bottom inset from visible controls")
            c.check(ShelfLayout.filesHeight(cameraHeight: camera, empty: true, quota: true) ==
                    ShelfLayout.filesHeight(cameraHeight: camera), "quota and actions share one footer")
            display.qaZones(c)
            await qaRelease(display, x, files, delayed: false, c)
            await qaRelease(display, x, files, delayed: true, c)
            await qaBatch(display, x, files, c)
            await qaSingle(display, other: display === notch ? ext : notch, x, file: files[0], c)
        }
        await qaCross(ext, notch, x, file: files[0], c)
        await qaEmptyHover(notch, ext, c)
        qaQuotaRings(notch, c)
        c.context = "both"
        let unchanged = try files.map { try Data(contentsOf: $0) }
        c.check(unchanged == data, "all seven original files unchanged")
    }
}

@main
private enum ShelfQARunner {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let center = NotificationCenter.default
        let observers = [NSApplication.didResignActiveNotification, NSWindow.didBecomeKeyNotification,
                         NSWindow.didResignKeyNotification].map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { note in
                print("FOCUS", name.rawValue, (note.object as? NSWindow)?.windowNumber ?? -1)
            }
        }
        defer { for token in observers { center.removeObserver(token) } }
        let checks = ShelfChecks()
        let levels = GlassAppearance.Level.allCases
        let legacy = [0, 0.25, 0.5, 0.75, 1].map { GlassAppearance.Level(saved: $0) }
        checks.check(legacy == [.clear, .clear, .regular, .regular, .regular],
                     "legacy settings preserve the original outer material")
        checks.check(levels == [.clear, .regular] && levels.allSatisfy { GlassAppearance.Level(saved: $0.savedValue) == $0 },
                     "both system glass selections round-trip")
        if CommandLine.arguments.contains("--shared-tray") {
            ShelfCanvas.qaSharedTray(checks)
            print("RESULT total=\(checks.total) failed=\(checks.failed)")
            exit(checks.failed == 0 ? 0 : 1)
        }
        let controller = ShelfController()
        Task { @MainActor in
            do { try await controller.qaRun(checks) }
            catch { checks.check(false, "unexpected I/O failure: \(error)") }
            controller.stop()
            print("RESULT total=\(checks.total) failed=\(checks.failed)")
            fflush(stdout)
            exit(checks.failed == 0 ? 0 : 1)
        }
        app.run()
    }
}

private extension ShelfCanvas {
    static func qaNotchMotion(_ checks: ShelfChecks) {
        checks.context = "notch motion"
        let reach = ShelfLayout.verticalInset + ShelfLayout.compactControl + ShelfLayout.bodyGap +
            ShelfLayout.mainControl + ShelfLayout.clipboardGap
        for camera: CGFloat in [0, 32, 38] {
            let inset = ClipboardEdges.topInset(cameraHeight: camera)
            checks.check(ClipboardEdges.firstRowTop(topInset: inset) == reach + ClipboardEdges.rowInset,
                         "the top fade spans the entire header and search area")
        }
        let upperStops = ClipboardEdges.topStops
        checks.check(upperStops.first?.position == 0 && upperStops.first?.opacity == 0 &&
                     upperStops.dropFirst().allSatisfy { $0.opacity > 0 } && upperStops.last?.opacity == 1,
                     "rows disappear only at the upper rim")
        let footer = ShelfLayout.clipboardGap + ShelfLayout.mainControl + ShelfLayout.verticalInset
        for fade in [ClipboardEdges.BottomFade.standard, .withQuota] {
            checks.check(ClipboardEdges.footer == footer &&
                         fade.height == fade.inset - ShelfLayout.clipboardGap + 6 &&
                         fade.stops.first?.opacity == 1 && fade.stops.last?.y == fade.height &&
                         fade.stops.last?.opacity == 0 && fade.stops.dropLast().allSatisfy { $0.opacity > 0 },
                         "both lists reach zero only at the glass edge without moving the last row")
        }
        checks.check(ClipboardEdges.scrollerWidth == ShelfLayout.clipboardScrollerGutter - 3,
                     "leave the native scroller outside the fade")
        let canvas = ShelfCanvas()
        canvas.frame = NSRect(x: 0, y: 0, width: 656, height: 375)
        canvas.cameraHeight = 38
        canvas.neck = 208
        canvas.compactRight = 68
        canvas.activeTab = .clipboard
        canvas.ensureHeader(compact: true)
        canvas.floating = false
        canvas.destination = 1
        func sample(_ t: CGFloat) {
            canvas.phase = t
            canvas.render()
        }
        var matrix: CATransform3D { canvas.content.layer!.sublayerTransform }
        // Defocus only the individual controls during transitions.
        func focus(_ part: ClipboardPart) -> CGFloat {
            part.sample(canvas.clipboardState.motion.offsets).blur
        }
        var radius: CGFloat { focus(.header(0)) }
        let rim = canvas.notchRim.layer
        var reset: Bool {
            canvas.motionViewport.layer?.mask == nil && canvas.cameraVeil.opacity == 0 &&
            canvas.content.contentFilters.isEmpty && CATransform3DIsIdentity(matrix) &&
            canvas.edgeShade.isHidden && canvas.headerHost?.contentFilters.isEmpty != false &&
            canvas.clipboardState.motion.offsets == .init()
        }
        func reverse(to target: CGFloat) {
            let rect = canvas.currentGlassRect
            let transform = matrix
            let reflection = rim.opacity
            let veil = canvas.cameraVeil.opacity
            let offsets = canvas.clipboardState.motion.offsets
            let glass = canvas.glassClip.alphaValue
            let blur = radius
            canvas.initialPose = canvas.pose
            canvas.destination = target
            sample(0)
            checks.check(rect == canvas.currentGlassRect && CATransform3DEqualToTransform(matrix, transform) &&
                         offsets == canvas.clipboardState.motion.offsets && canvas.glassClip.alphaValue == glass &&
                         radius == blur, "reversal retains geometry, focus and individual offsets")
            checks.check(rim.opacity == reflection && canvas.cameraVeil.opacity == veil,
                         "reversal retains reflection and cutout shading")
        }
        sample(0)
        let resting = canvas.currentGlassRect
        checks.check(resting == NSRect(x: 224, y: 0, width: 276, height: 38) &&
                     canvas.glassClip.alphaValue == 0 && canvas.notchBlackout.alphaValue == 1,
                     "collapsed silhouette matches camera and right rings")
        sample(0.05)
        checks.check(canvas.currentGlassRect.width > resting.width && canvas.currentGlassRect.height > resting.height &&
                     canvas.glassClip.alphaValue == 0 && canvas.content.alphaValue > 0 &&
                     canvas.notchFeather.type == .radial, "black gradient spreads before glass or controls")
        checks.check(rim.opacity == 0 && canvas.motionViewport.layer?.mask === canvas.contentFalloff &&
                     canvas.lens.layer?.masksToBounds == true && canvas.lens.layer!.cornerRadius > 0,
                     "the rounded contour clips the first text frames before the rim appears")
        // Measure the actual pose, including relative view offsets, at
        // sampled times from the 29.97 Hz message card.
        for (frame, travel) in [(2, 0.236), (4, 0.615), (7, 0.976), (10, 1.061), (16, 1.010)] {
            sample(CGFloat(frame) / 20)
            checks.check(abs(canvas.pose.travel - travel) < 0.008 && canvas.pose.depth == canvas.pose.breadth,
                         "opening geometry at frame \(frame)")
        }
        sample(0.125)
        checks.check(rim.opacity > 0 && rim.opacity < 1 && rim.opacity == canvas.glassRimHighlight.opacity,
                     "reflection follows the emerging material")
        checks.check(canvas.content.alphaValue > 0 && canvas.glassClip.alphaValue > 0 &&
                     canvas.glassClip.alphaValue < 1 && !canvas.notchBlackout.isHidden,
                     "glass fades through black before the first tab becomes legible")
        sample(0.14)
        let enteringBlur = radius
        let offsets = canvas.clipboardState.motion.offsets
        checks.check(enteringBlur > 2.6 && canvas.plate.contentFilters.isEmpty && canvas.content.contentFilters.isEmpty &&
                     canvas.content.alphaValue > 0 && canvas.glassClip.alphaValue == 1,
                     "only the controls defocus with the lens fully visible")
        checks.check(matrix.m11 == matrix.m22 && matrix.m11 < 1 && matrix.m42 > 0 &&
                     offsets.footer > offsets.rows && offsets.rows > offsets.search && offsets.search > 0,
                     "uniform scale and staggered upward entry")
        sample(0.15)
        let lead = canvas.pose.clipboard
        let firstBacking = canvas.content.alphaValue * lead.rowsOpacity * ClipboardPart.card(0).sample(lead).opacity
        checks.check((2.55...2.70).contains(radius) && (0.29...0.31).contains(canvas.content.alphaValue)
                     && (0.11...0.14).contains(firstBacking) && lead.footerOpacity > 0 &&
                     firstBacking * ClipboardPart.title(0).sample(lead).opacity > 0.06 &&
                     canvas.currentGlassRect.width < canvas.bounds.width * 0.8,
                     "first title is emerging before the tray reaches full width")
        sample(0.25)
        let intro = canvas.pose.clipboard
        let titleAlpha = canvas.content.alphaValue * intro.rowsOpacity *
            ClipboardPart.card(0).sample(intro).opacity * ClipboardPart.title(0).sample(intro).opacity
        checks.check((1.15...1.40).contains(radius) && (0.4...0.72).contains(canvas.content.alphaValue) &&
                     intro.searchOpacity > intro.rowsOpacity * ClipboardPart.card(0).sample(intro).opacity &&
                     (0.36...0.47).contains(titleAlpha),
                     "quarter time title is visible and trails search")
        for low in [false, true] {
            func pose(_ part: ClipboardPart, _ t: CGFloat) -> ClipboardPart.Sample {
                let value = part.sample(.init(phase: t, weight: 1, lightweight: low))
                return low ? value.withoutBlur : value
            }
            let labels: [(ClipboardPart, CGFloat, CGFloat)] = [
                (.query, 0.158, 0.338),
                (.title(0), low ? 0.200 : 0.230, low ? 0.358 : 0.415),
                (.source(0), 0.258, 0.468),
                (.time(0), low ? 0.300 : 0.281, low ? 0.520 : 0.501),
                (.shortcut(0), 0.365, 0.565),
                (.quotaValue(0, 1), 0.488, 0.658),
                // On the lightweight path the extra glass focus interval
                // contributes to the final opacity through withoutBlur.
                (.quotaCard(0, standalone: true), 0.170, low ? 0.470 : 0.370),
                (.quotaControls(standalone: false), 0.560, low ? 0.850 : 0.750)
            ]
            for (part, start, end) in labels {
                let faint = pose(part, 0.01)
                checks.check(pose(part, 0).opacity == 0 &&
                             faint.opacity > 0 && faint.opacity < 0.10 &&
                             faint.y == pose(part, start - 0.12).y &&
                             pose(part, end - 0.005).opacity < 1 && pose(part, end + 0.001).opacity == 1 &&
                             (pose(part, start + 0.06).blur == 0) == low && pose(part, 1) == .init(),
                             "earlier fade preserves movement, full opacity and settling for \(part), low=\(low)")
            }
            let iconStart: CGFloat = low ? 0.186 : 0.200
            checks.check(pose(.thumbnail(0), iconStart - 0.068).opacity == 0 &&
                         pose(.thumbnail(0), iconStart - 0.03).opacity > 0 &&
                         pose(.thumbnail(0), low ? 0.347 : 0.401).opacity == 1 &&
                         pose(.shortcut(0, text: false), 0.29).opacity == 0 &&
                         pose(.quotaValue(0, 0), 0.40).opacity == 0,
                         "icons keep the original lead while labels fade earlier")
            for part in [ClipboardPart.header(0), .filter(1), .fileTool(0), .hint, .quota] {
                var advanced = false, preserved = true
                for tick in 0...80 {
                    let state = ClipboardMotion.Offsets(phase: CGFloat(tick) / 80, weight: 1, lightweight: low)
                    let old = part.sample(state), shared = part.sample(state, sharedLabel: true)
                    advanced = advanced || shared.opacity > old.opacity
                    preserved = preserved && shared.y == old.y && shared.scale == old.scale && shared.blur == old.blur &&
                        shared.opacity >= old.opacity && (shared.opacity == 1) == (old.opacity == 1)
                }
                checks.check(preserved && advanced, "both tiers inherit the earlier control fade for \(part)")
            }
            let preview = pose(.thumbnail(0), 0), heading = pose(.title(0), 0)
            let source = pose(.source(0), 0), minutes = pose(.time(0), 0)
            checks.check(source.y == 12 && preview.y <= source.y && heading.y <= preview.y &&
                         minutes.y < heading.y && minutes.scale > heading.scale && heading.scale > source.scale,
                         "titles and thumbnails stay close to the source travel, timestamps move least")
        }
        sample(0.36)
        checks.check(radius < enteringBlur && canvas.pose.lift < 0 && canvas.pose.clipboard.rows > 0,
                     "title settles before rows without squeezing the text")
        sample(0.40)
        let text = canvas.pose.clipboard
        checks.check(radius == 0 && canvas.content.alphaValue > 0.99 && text.searchOpacity > 0.90 &&
                     text.rowsOpacity == 1 && ClipboardPart.card(2).sample(text).opacity < 1 &&
                     text.footerOpacity < text.rowsOpacity,
                     "40% clear title, rows and footer still entering")
        // The common viewport carries the cards. Its children must still
        // separate in flight, including two labels in a single metadata line.
        sample(0.30)
        let rising = canvas.pose.clipboard
        let cards = (0...3).map { ClipboardPart.card($0).sample(rising) }
        checks.check(cards[0].opacity > cards[1].opacity && cards[1].opacity > cards[2].opacity &&
                     cards[2].opacity > cards[3].opacity && cards[1].y - cards[0].y > 14 &&
                     cards[2].y - cards[1].y > 14, "30% row gaps widen as each card starts independently")
        let extensionAtEntry = (0...3).map { rising.cardStretch($0) }
        checks.check(extensionAtEntry[0] > 0 && zip(extensionAtEntry, extensionAtEntry.dropFirst()).allSatisfy { $1 > $0 + 4 }
                     && cards.allSatisfy { $0.scale == 1 } && rising.cardStretch(4) == 0,
                     "lower cards are taller at 30% without stretching glyphs or the offscreen history")
        sample(0.52)
        let folding = canvas.pose.clipboard
        checks.check(folding.cardStretch(0) == 0 && folding.cardStretch(2) > 0 &&
                     folding.cardStretch(3) > folding.cardStretch(2) && folding.cardStretch(3) < extensionAtEntry[3],
                     "upper and lower card edges settle in sequence")
        checks.check((0...3).allSatisfy {
            ClipboardMotion.Offsets(phase: 0.60, weight: 1).cardStretch($0) == 0 &&
            ClipboardMotion.Offsets(phase: 0.30, weight: 0.5).cardStretch($0) == extensionAtEntry[$0] / 2 &&
            ClipboardMotion.Offsets(retreat: 0.2).cardStretch($0) == 0
        }, "a reversal releases the current stretch and a settled close never restarts it")
        let tabs = (0...4).map { ClipboardPart.header($0).sample(rising) }
        let filters = (0...4).map { ClipboardPart.filter($0).sample(rising) }
        checks.check(tabs[4].y > tabs[0].y + 9 && filters[4].y > filters[0].y + 10 &&
                     tabs[4].blur > tabs[0].blur && filters[4].blur > filters[0].blur,
                     "30% trailing capsules rise later and are softer than leading ones")
        checks.check([tabs[4], filters[4], ClipboardPart.field.sample(rising), cards[0], cards[1]]
                     .allSatisfy { $0.opacity > 0 && $0.blur > 0.45 } &&
                     cards[1].blur > cards[0].blur, "30% visible surfaces defocus with their contents")
        sample(0.50)
        let floating = canvas.pose.clipboard
        checks.check(ClipboardPart.header(4).sample(floating).y < -0.45 &&
                     ClipboardPart.filter(4).sample(floating).y < -0.45 &&
                     ClipboardPart.hint.sample(floating).blur > 0 &&
                     ClipboardPart.quota.sample(floating).blur > 0, "trailing controls rebound as both footer surfaces arrive")
        let surfaces: [ClipboardPart] = [.header(4), .field, .filter(4), .card(0), .hint, .quota]
        checks.check(surfaces.allSatisfy { $0.sample(.init()) == .init() &&
                     $0.sample(.init(phase: 1, weight: 1)) == .init() &&
                     $0.sample(.init(retreat: 0.22)).blur > 0 },
                     "control surfaces soften on exit and reset at rest")
        let icon = NotchIndicatorMotion(expansion: 0.24, order: 1)
        let gauge = NotchIndicatorMotion(expansion: 0.24, order: 2)
        let nextIcon = NotchIndicatorMotion(expansion: 0.24, order: 3)
        checks.check(icon.opacity > gauge.opacity && gauge.opacity > nextIcon.opacity &&
                     icon.scale > gauge.scale && gauge.blur > icon.blur && icon.y < gauge.y,
                     "quota marks and providers return separately on the same contour clock")
        checks.check((0...9).allSatisfy { order in
            let start = NotchIndicatorMotion(expansion: 0, order: order)
            let end = NotchIndicatorMotion(expansion: 1, order: order)
            return start.opacity == 1 && start.scale == 1 && start.blur == 0 && start.y == 0 && end.opacity == 0
        }, "no residual blur or shrink when the stationary badge takes over")
        let values: [ClipboardPart] = [.quota, .quotaValue(0, 0), .quotaValue(0, 1),
                                       .quotaValue(0, 2), .quotaValue(1, 0)]
        let risingQuota = values.enumerated().map { index, part in
            part.sample(.init(phase: 0.55, weight: 1), sharedLabel: index == 0).opacity
        }
        let exitingQuota = values.map { $0.sample(.init(retreat: 0.16)).opacity }
        checks.check(risingQuota[0] > risingQuota[2] && risingQuota[2] > risingQuota[3] &&
                     risingQuota[3] > risingQuota[1] && risingQuota[1] > risingQuota[4] &&
                     zip(exitingQuota, exitingQuota.dropFirst()).allSatisfy { $0 > $1 },
                     "quota labels lead the icons on entry and keep their exit order")
        func ordered(_ parts: [ClipboardPart], at phase: CGFloat) -> Bool {
            sample(phase)
            let opacities = parts.map { $0.sample(canvas.pose.clipboard).opacity }
            return zip(opacities, opacities.dropFirst()).allSatisfy { $0 > $1 }
        }
        checks.check(ordered((0...4).map(ClipboardPart.header), at: 0.20) &&
                     ordered((0...4).map(ClipboardPart.filter), at: 0.30) &&
                     ordered([.query, .magnifier, .clear], at: 0.22), "controls retain their cascade while the query leads its icons")
        checks.check(ordered([.card(0), .title(0), .source(0), .time(0)], at: 0.25) &&
                     ordered([.thumbnail(0), .pin(0)], at: 0.35) &&
                     ordered((0...3).map { .action(0, $0) }, at: 0.41) &&
                     ordered([.shortcut(0), .shortcut(1), .shortcut(2), .quota], at: 0.49) &&
                     ordered([.quotaValue(0, 1), .quotaValue(0, 2), .quotaValue(0, 0), .quotaValue(1, 0)], at: 0.55),
                     "card labels and shortcuts retain staggered fades")
        sample(0.40)
        let row = canvas.pose.clipboard
        let title = ClipboardPart.title(0).sample(row)
        let time = ClipboardPart.time(0).sample(row)
        checks.check(title.y > 0 && time.y > title.y && time.blur > title.blur && time.scale < title.scale,
                     "metadata rises later and stays soft after the title comes into focus")
        var covered = true, pinned = true, clearSearch = true, aligned = true
        var separated = true
        let parts: [ClipboardPart] = [.thumbnail(0), .title(0), .source(0), .time(0), .title(1), .title(2)]
        var crests = Array(repeating: CGFloat.zero, count: parts.count)
        var peaks = Array(repeating: 0, count: parts.count)
        for tick in 1..<80 {
            sample(CGFloat(tick) / 80)
            let pixels = canvas.currentGlassRect.height * 2
            aligned = aligned && pixels == pixels.rounded()
            guard canvas.content.alphaValue > 0 else { continue }
            let top = (ShelfLayout.headerControlsHeight - ShelfLayout.compactControl * matrix.m22) * 0.5 + canvas.pose.lift
            let baseline = canvas.cameraHeight + ShelfLayout.bodyTop(cameraHeight: canvas.cameraHeight)
            let searchTop = (baseline + canvas.pose.clipboard.search) * matrix.m22 + matrix.m42
            clearSearch = clearSearch && searchTop >= canvas.cameraHeight + 1
            let state = canvas.pose.clipboard
            for i in 0...4 {
                let control = ClipboardPart.header(i).sample(state)
                let label = ClipboardPart.headerTitle(i).sample(state)
                covered = covered && top + control.y * matrix.m22 > 1.4 &&
                    top + (control.y + label.y + 4) * matrix.m22 > 3 && canvas.edgeShade.isHidden
                clearSearch = clearSearch && searchTop + ClipboardPart.filter(i).sample(state).y * matrix.m22 > canvas.cameraHeight
            }
            for i in 0..<4 {
                let extra = (state.cardStretch(i) + state.cardStretch(i + 1)) / 2
                let gap = 6 + ClipboardPart.card(i + 1).sample(state).y - ClipboardPart.card(i).sample(state).y
                separated = separated && gap - extra > 1
            }
            for (i, part) in parts.enumerated() {
                let y = part.sample(state).y
                if y < crests[i] { crests[i] = y; peaks[i] = tick }
            }
            if canvas.cameraVeil.opacity > 0 {
                pinned = pinned && canvas.cameraVeil.frame.midX + canvas.currentGlassRect.minX == canvas.bounds.midX &&
                    canvas.cameraVeil.frame.height == canvas.cameraHeight
            }
        }
        checks.check(aligned, "the flipped lens stays on Retina pixels throughout the spring")
        checks.check(covered, "top controls and text rebound without touching the edge or fading out")
        checks.check(separated && crests.allSatisfy { $0 < -0.4 } &&
                     peaks[0] < peaks[1] && peaks[1] < peaks[2] && peaks[2] < peaks[3] &&
                     peaks[1] < peaks[4] && peaks[4] < peaks[5], "independent crests across and down without overlapping rows")
        checks.check(clearSearch, "rebounding search field and filters stay below the physical camera")
        checks.check(pinned, "camera occlusion stays centered despite the right quota wing")
        sample(0.50)
        let crest = canvas.currentGlassRect
        let controlTop = (ShelfLayout.headerControlsHeight - ShelfLayout.compactControl * matrix.m22) * 0.5 + canvas.pose.lift
        checks.check(controlTop > 2 && controlTop < 5 && canvas.edgeShade.isHidden &&
                     canvas.headerHost?.contentFilters.isEmpty == true, "header rebounds in clear space")
        reverse(to: 0)
        sample(0.18)
        reverse(to: 1)
        sample(1)
        canvas.initialPose = Pose()
        sample(0.70)
        checks.check(canvas.pose.clipboard.rows < 0 && canvas.pose.clipboard.footer < 0,
                     "list and footer pass their resting lines")
        sample(1)
        let expanded = canvas.currentGlassRect
        checks.check(rim.opacity == 1 && rim.frame.maxY == canvas.lens.bounds.maxY &&
                     rim.frame.minY > canvas.lens.bounds.midY && rim.mask is CAGradientLayer,
                     "only the bottom arc carries the extra reflection")
        let shine = rim.sublayers?.last as? CAGradientLayer
        let colors = (shine?.colors as? [CGColor]) ?? []
        checks.check(colors.count == 9 && colors[2].alpha > colors[4].alpha && colors[7].alpha > colors[4].alpha,
                     "two highlights with a restrained center")
        checks.check(canvas.qaPanelPlate, "the notch fades the black plate to a clear lower rim")
        canvas.opaqueBackdrop = true
        sample(1)
        checks.check(rim.opacity == 0, "no glass highlight on the opaque fallback")
        canvas.opaqueBackdrop = false
        sample(1)
        checks.check(crest.width > expanded.width && crest.height > expanded.height &&
                     crest.width < expanded.width * 1.04 && crest.height < canvas.bounds.height,
                     "small elastic overshoot stays inside the window")
        checks.check(canvas.glassClip.alphaValue == 1 && canvas.content.alphaValue == 1 &&
                     canvas.notchBlackout.isHidden && reset, "no transform, blur or overlay at rest")
        reverse(to: 0)
        for (frame, travel) in [(1, 0.867), (2, 0.633), (3, 0.423), (6, 0.083), (8, 0.010)] {
            sample(CGFloat(frame) / 9)
            checks.check(abs(canvas.pose.travel - travel) < 0.008, "closing geometry at frame \(frame)")
        }
        // One ninth of the way through closing, the time and buttons
        // already recede, while the thumbnail still holds its own pose.
        sample(1.0 / 9)
        let firstExit = canvas.pose.clipboard
        let stamp = ClipboardPart.time(0).sample(firstExit)
        let subject = ClipboardPart.title(0).sample(firstExit)
        checks.check(stamp.y > 0 && subject.y < 0 && stamp.blur > subject.blur &&
                     stamp.scale < subject.scale && ClipboardPart.thumbnail(0).sample(firstExit) == .init(),
                     "title and time diverge before thumbnail contraction")
        checks.check(ClipboardPart.action(0, 3).sample(firstExit).blur > ClipboardPart.action(0, 0).sample(firstExit).blur &&
                     ClipboardPart.filterTitle(4).sample(firstExit).scale < ClipboardPart.filterTitle(0).sample(firstExit).scale,
                     "rightmost controls soften and shrink before the left controls")
        sample(2.0 / 9)
        let exitFrame = canvas.pose.clipboard
        let thumbnail = ClipboardPart.thumbnail(0).sample(exitFrame)
        let detail = ClipboardPart.source(0).sample(exitFrame)
        checks.check(thumbnail.scale < 1 && thumbnail.scale > detail.scale && thumbnail.opacity > detail.opacity &&
                     thumbnail.blur < detail.blur && focus(.source(0)) > 2 && focus(.card(0)) > 1.4,
                     "secondary line recedes while the thumbnail still resolves")
        let upper = ClipboardPart.card(0).sample(exitFrame)
        let lower = ClipboardPart.card(2).sample(exitFrame)
        checks.check(lower.y > upper.y + 10 && lower.opacity < upper.opacity && lower.scale < upper.scale &&
                     ClipboardPart.shortcut(2).sample(exitFrame).opacity < detail.opacity,
                     "lower cards lag the lens and the footer leaves first")
        sample(3.0 / 9)
        checks.check(canvas.cameraCore.frame.height > canvas.currentGlassRect.height && canvas.cameraVeil.shadowRadius > 10 &&
                     focus(.headerTitle(2)) > 2.5 && canvas.plate.contentFilters.isEmpty && canvas.content.contentFilters.isEmpty &&
                     ClipboardPart.header(1).sample(canvas.pose.clipboard).opacity == 0,
                     "black returns behind the entries while rim remains in focus")
        sample(0.23)
        checks.check(canvas.cameraVeil.opacity == 1 && canvas.motionViewport.layer?.mask === canvas.contentFalloff &&
                     canvas.contentFalloff.frame.height == canvas.currentGlassRect.height &&
                     CATransform3DIsIdentity(canvas.motionViewport.layer!.sublayerTransform),
                     "lower fade stays on the glass while the list shrinks into the camera")
        let early = canvas.currentGlassRect
        let blur = focus(.header(3))
        let left = CGPoint(x: 55, y: 108).applying(CATransform3DGetAffineTransform(matrix))
        let right = CGPoint(x: 601, y: 108).applying(CATransform3DGetAffineTransform(matrix))
        checks.check(ClipboardPart.time(1).sample(canvas.pose.clipboard).opacity <
                     ClipboardPart.title(0).sample(canvas.pose.clipboard).opacity,
                     "lower metadata recedes before the first title")
        checks.check(early.width < expanded.width * 0.87 && early.height < expanded.height &&
                     canvas.content.alphaValue > 0.5 && blur > 0 && canvas.glassClip.alphaValue == 1,
                     "glass and content contract together while text defocuses")
        checks.check(left.x > 55 && right.x < 601 && left.y < 108 && right.y == left.y &&
                     matrix.m11 == matrix.m22, "left and right move up toward the sensor uniformly")
        sample(0.42)
        checks.check(rim.opacity > 0 && rim.opacity < 1, "reflection fades out on retraction")
        checks.check(focus(.header(3)) > blur && canvas.glassClip.alphaValue < 1 && canvas.content.alphaValue > 0,
                     "content gets softer as the lower edge darkens")
        reverse(to: 1)
        sample(0.20)
        reverse(to: 0)
        sample(0.76)
        checks.check(rim.opacity == 0 && reset, "no lingering reflection or edge mask at handoff")
        checks.check(canvas.glassClip.alphaValue == 0 && canvas.shoulderClip.isHidden &&
                     canvas.content.alphaValue == 0 && radius == 0 && canvas.currentGlassRect.width > resting.width,
                     "only black silhouette remains near the badge")
        sample(1)
        checks.check(canvas.currentGlassRect == resting && reset, "ends at exactly the resting silhouette")
        canvas.initialPose = canvas.pose
        canvas.destination = 1
        sample(0.29)
        reverse(to: 0)
        sample(0.2)
        reverse(to: 1)
        sample(1)
        checks.check(reset && canvas.currentGlassRect == expanded, "interrupted entry clears all effects")
        canvas.activeTab = .files
        canvas.files = [ShelfFile(URL(fileURLWithPath: "/tmp/qa-notch-button"), fromDock: true)]
        canvas.initialPose = Pose()
        canvas.ensureFilesBody(compact: true, windowHeight: canvas.bounds.height)
        canvas.filesBodyView.isHidden = false
        let tile = canvas.tiles[0]
        sample(0.15)
        checks.check(canvas.content.contentFilters.isEmpty && radius > 0, "file header focuses per control")
        sample(0.30)
        let fileOffsets = canvas.clipboardState.motion.offsets
        let fileFrames = canvas.currentGlassRect
        let fileTransform = matrix
        checks.check(tile.contentFilters.first?.name == "CIGaussianBlur" &&
                     tile.layer!.affineTransform().ty > 0 && tile.layer!.opacity < 1 &&
                     tile.subviews.filter { !$0.contentFilters.isEmpty }.count >= 2,
                     "tile backing and its contents defocus independently")
        let firstTile = ClipboardPart.fileTile(0).sample(fileOffsets)
        let lastTile = ClipboardPart.fileTile(4).sample(fileOffsets)
        checks.check(firstTile.opacity > lastTile.opacity && firstTile.y < lastTile.y &&
                     ClipboardPart.thumbnail(0).sample(fileOffsets).opacity < ClipboardPart.title(0).sample(fileOffsets).opacity,
                     "files cascade left to right and captions lead icons")
        canvas.activeTab = .clipboard
        sample(0.30)
        checks.check(canvas.currentGlassRect == fileFrames && CATransform3DEqualToTransform(matrix, fileTransform)
                     && canvas.clipboardState.motion.offsets == fileOffsets, "files and clipboard share timing and pose")
        canvas.activeTab = .files
        var buttonsClear = true
        for tick in 32...56 {
            sample(CGFloat(tick) / 80)
            let y = canvas.cameraHeight + ShelfLayout.bodyTop(cameraHeight: canvas.cameraHeight) - ShelfLayout.cardTop
            let removeY = ClipboardPart.action(0, 0).sample(canvas.clipboardState.motion.offsets).y
            let visualY = y + tile.layer!.affineTransform().ty + min(0, removeY)
            buttonsClear = buttonsClear && visualY * matrix.m22 + matrix.m42 >= canvas.cameraHeight - 0.001
        }
        checks.check(buttonsClear, "file remove controls stay below the camera at the crest")
        sample(1)
        checks.check(tile.contentFilters.isEmpty && tile.layer!.affineTransform().isIdentity && tile.layer!.opacity == 1 &&
                     tile.subviews.allSatisfy { $0.contentFilters.isEmpty && $0.layer?.affineTransform().isIdentity != false },
                     "file layers fully reset when open")
        canvas.initialPose = canvas.pose
        canvas.destination = 0
        sample(0.22)
        let closing = canvas.clipboardState.motion.offsets
        checks.check(tile.layer!.opacity < 1 && !tile.contentFilters.isEmpty &&
                     ClipboardPart.fileTile(4).sample(closing).opacity < ClipboardPart.fileTile(0).sample(closing).opacity &&
                     ClipboardPart.title(0).sample(closing).opacity < ClipboardPart.thumbnail(0).sample(closing).opacity &&
                     ClipboardPart.fileTool(1).sample(closing).opacity < ClipboardPart.fileTool(0).sample(closing).opacity,
                     "file tiles, names and controls retreat independently")
        reverse(to: 1)
        sample(1)
        checks.check(reset && tile.contentFilters.isEmpty && tile.layer!.affineTransform().isIdentity,
                     "file reversal clears transient effects")
        canvas.files = []
        canvas.activeTab = .clipboard
        canvas.reduceMotion = true
        canvas.progress = 0.5
        sample(0.5)
        checks.check(canvas.currentGlassRect == expanded && canvas.alphaValue == 0.5 &&
                     canvas.notchBlackout.isHidden && reset, "reduce motion keeps the simple crossfade")
        canvas.reduceMotion = false
        canvas.floating = true
        canvas.cameraHeight = 0
        canvas.initialPose = Pose()
        canvas.activeTab = .files
        canvas.ensureEmptyView(compact: false, windowHeight: canvas.bounds.height)
        canvas.filesBodyView.isHidden = true
        canvas.emptyView.isHidden = false
        sample(0.32)
        checks.check(canvas.content.contentFilters.isEmpty && canvas.dropHint.symbol.layer!.opacity <
                     canvas.dropHint.label.layer!.opacity && !canvas.dropHint.contentFilters.isEmpty,
                     "empty external file shelf staggers the symbol and prompt")
        let emptyRect = canvas.currentGlassRect
        let emptyMotion = canvas.clipboardState.motion.offsets
        canvas.activeTab = .clipboard
        sample(0.32)
        checks.check(canvas.currentGlassRect == emptyRect && canvas.clipboardState.motion.offsets == emptyMotion,
                     "empty external shelf matches clipboard spring and offsets")
        canvas.activeTab = .clipboard
        sample(0.14)
        checks.check(!canvas.notchBlackout.isHidden && canvas.cameraVeil.opacity == 0 &&
                     canvas.content.contentFilters.isEmpty && matrix.m11 < 1 && radius > 0,
                     "external clipboard scales and focuses without a camera mask")
        sample(0.3)
        let outer = canvas.clipboardState.motion.offsets
        checks.check(outer.weight == 1 && outer.rows > outer.search &&
                     ClipboardPart.card(0).sample(outer).opacity > ClipboardPart.card(1).sample(outer).opacity &&
                     focus(.card(0)) > 0 && canvas.content.contentFilters.isEmpty,
                     "external clipboard has the same staggered motion and local blur")
        checks.check(rim.opacity == 0, "external tray has no notch reflection")
        canvas.destination = 1
        sample(0)
        checks.check(canvas.qaNoPanelPlate, "no gradient on the collapsed external capsule")
        let buttonSpan = canvas.bounds.width - 2 * ShelfLayout.edgeInset(floating: true)
        let fitsCapsule = (1...60).allSatisfy { tick in
            sample(CGFloat(tick) / 120)
            return matrix.m11 == matrix.m22 && buttonSpan * matrix.m11 <= canvas.currentGlassRect.width - 27
        }
        checks.check(fitsCapsule, "early labels keep both ends of the floating toolbar inside the moving silhouette")
        sample(0)
        sample(1)
        checks.check(canvas.qaPanelPlate, "external glass shares the notch list gradient")
        canvas.compactExtension = ShelfLayout.badgeHeight
        canvas.neck = 132
        canvas.compactRight = 0
        canvas.initialPose = canvas.pose
        canvas.destination = 0
        var alpha: [CGFloat] = []
        var black: [CGFloat] = []
        var anchored = true
        for step in 0...24 {
            sample(CGFloat(step) / 24)
            alpha.append(canvas.alphaValue)
            black.append(canvas.notchBlackout.isHidden ? 0 : canvas.notchBlackout.alphaValue)
            anchored = anchored && canvas.motionViewport.frame == canvas.glassClip.bounds &&
                canvas.glassClip.alphaValue == 1 && canvas.lens.frame == canvas.glassClip.bounds
        }
        checks.check(alpha.allSatisfy { $0 == 1 }, "solid capsule never fades during contraction")
        checks.check(canvas.currentGlassRect.size == CGSize(width: 132, height: ShelfLayout.badgeHeight) &&
                     canvas.glassClip.isHidden, "no bare active glass at compact size")
        checks.check(anchored, "content follows the outline without fading the glass")
        checks.check(canvas.glassClip.layer?.masksToBounds == true && canvas.glassRimHighlight.opacity == 0 &&
                     canvas.glassRimThickness.opacity == 0, "compact glass has no painted outline")
        checks.check(black.first == 0 && black.suffix(6).allSatisfy { $0 == 1 } &&
                     zip(black, black.dropFirst()).allSatisfy { $1 >= $0 && $1 - $0 < 0.25 },
                     "external background reaches solid black before the last quarter of the close")
        checks.check(canvas.glassClip.isHidden && canvas.notchBlackout.layer?.mask == nil &&
                     canvas.notchBlackout.layer?.backgroundColor == NSColor.black.cgColor &&
                     canvas.notchBlackout.frame == canvas.currentGlassRect &&
                     canvas.notchBlackout.layer?.cornerRadius == ShelfLayout.badgeHeight / 2,
                     "the final moving silhouette matches the resting capsule without active glass")
        sample(0.55)
        let turningFrame = canvas.glassClip.frame
        let turningBlack = canvas.notchBlackout.alphaValue
        canvas.destination = 1
        canvas.initialPose = canvas.pose
        sample(0)
        checks.check(canvas.glassClip.frame == turningFrame,
                     "reversing a close preserves the visible rim")
        checks.check(!canvas.glassClip.isHidden && turningBlack > 0 && turningBlack < 1 &&
                     canvas.notchBlackout.alphaValue == turningBlack, "turning mid-close keeps the black tint")
        sample(1)
        checks.check(!canvas.glassClip.isHidden && canvas.notchBlackout.isHidden &&
                     canvas.glassClip.layer?.masksToBounds == true && canvas.plateHost.frame == canvas.glassClip.bounds,
                     "expanded external tray restores the full native glass")
        canvas.opaqueBackdrop = true
        sample(1)
        checks.check(canvas.qaNoPanelPlate, "reduce transparency bypasses the translucent gradient")

        canvas.duration = 0.300
        canvas.phase = 0.20
        canvas.destination = 0
        let interval = 1.0 / 120
        let normal = canvas.animationElapsed(0.060 + interval, interval: interval)
        let delayed = canvas.animationElapsed(0.135, interval: interval)
        canvas.phase = delayed / canvas.duration
        let resumed = canvas.animationElapsed(0.135 + interval, interval: interval)
        checks.check(normal == 0.060 + interval && abs(delayed - 0.080) < 0.0001 &&
                     abs(resumed - delayed - interval) < 0.0001,
                     "a missed 75 ms on the external close advances 20 ms and resumes at the display rate")
        checks.check(canvas.animationElapsed(0.376, interval: interval) >= canvas.duration,
                     "external close delay stays bounded under repeated stalls")
        canvas.reduceMotion = true
        checks.check(canvas.animationElapsed(0.075, interval: interval) == 0.075,
                     "reduced motion crossfade follows elapsed time")
    }

    static func qaPrompts(_ checks: ShelfChecks) {
        checks.context = "adaptive black gradient"
        for height: CGFloat in [1, 24, 139, 180, 181, 220, 275, 335, 347, 474] {
            let stops = ShelfBackdrop.locations(height: height).map { $0.doubleValue }
            checks.check(stops.first == 0 && stops.last == 1 &&
                         zip(stops, stops.dropFirst()).allSatisfy { $0 < $1 },
                         "gradient runs top to bottom at height \(height)")
        }
        let short = ShelfBackdrop.locations(height: 180)
        let tall = ShelfBackdrop.locations(height: 335)
        checks.check(short.prefix(3) == tall.prefix(3) &&
                     abs((1 - short[3].doubleValue) * 180 - 82) < 0.01 &&
                     zip(tall.suffix(8), [0.40, 0.54, 0.64, 0.73, 0.80, 0.88, 0.95, 1.0]).allSatisfy { abs($0.doubleValue - $1) < 0.0001 },
                     "short and tall panels share their top but adapt the bottom fade")
        for floating in [false, true] {
            let canvas = ShelfCanvas()
            canvas.floating = floating
            canvas.cameraHeight = floating ? 0 : 38
            canvas.frame = NSRect(x: 0, y: 0, width: floating ? 596 : 656, height: 179)
            canvas.ensureHeader(compact: !floating)
            for opaque in [false, true] {
                let parent = NSView(frame: canvas.frame)
                parent.addSubview(canvas)
                for theme in [NSAppearance.Name.aqua, .darkAqua, .accessibilityHighContrastAqua] {
                    parent.appearance = NSAppearance(named: theme)
                    canvas.opaqueBackdrop = opaque
                    canvas.applyShadePalette()
                    canvas.destination = 1
                    canvas.phase = 1
                    canvas.render()
                    checks.context = "prompt floating=\(floating) opaque=\(opaque) theme=\(theme)"
                    checks.check(canvas.appearance?.name == .darkAqua &&
                                 canvas.headerHost?.appearance?.name == .darkAqua && canvas.qaPanelPlate,
                                 "panel and header stay dark in all parent appearances")
                    for incoming in [false, true] {
                        canvas.dropActive = incoming
                        canvas.ensureEmptyView(compact: !floating, windowHeight: canvas.bounds.height)
                        let hint = canvas.dropHint
                        let text = hint.label
                        let ink: NSColor = .white
                        let shades = hint.shade.colors as? [CGColor] ?? []
                        let shadeOK = opaque ? hint.shade.isHidden :
                            !hint.shade.isHidden && hint.shade.frame.contains(text.frame) && hint.shade.type == .radial &&
                            shades.count == 5 && shades[0].alpha >= 0.2 &&
                            shades[1].alpha > shades[2].alpha && shades.last?.alpha == 0
                        checks.check(shadeOK && text.textColor == ink && hint.symbol.contentTintColor == ink &&
                                     text.fittingSize.width <= text.bounds.width &&
                                     text.frame.midX == hint.bounds.midX && hint.symbol.frame.midX == text.frame.midX,
                                     incoming ? "drop prompt palette and fit" : "empty prompt palette and fit")
                        checks.check(hint.superview === canvas.emptyView && hint.hitTest(.zero) == nil &&
                                     !canvas.emptyView.subviews.contains { $0 is NSGlassEffectView } &&
                                     hint.frame.minX == canvas.edgeInset &&
                                     hint.frame.maxX == canvas.emptyView.bounds.width - canvas.edgeInset &&
                                     hint.outline.isHidden == !incoming && hint.outline.lineDashPattern != nil,
                                     "full width drop hint shares shelf glass and only outlines incoming files")
                        let row = ShelfLayout.bodyTop(cameraHeight: canvas.cameraHeight)
                        let button = ShelfLayout.actionRowY(cameraHeight: canvas.cameraHeight) + ShelfLayout.actionInset
                        checks.check(text.stringValue == (incoming ? "松开即可暂存" : "将文件拖放到这里暂存与处理") &&
                                     hint.frame.height == ShelfLayout.cardSide && hint.frame.minY == row &&
                                     button - row - ShelfLayout.cardSide == ShelfLayout.bodyGap && canvas.actionBarHost == nil,
                                     "prompt aligns with cards and action row")
                    }
                }
            }
            canvas.opaqueBackdrop = false
            canvas.ensureActionBar(in: canvas.emptyView)
            checks.check(canvas.actionBarHost?.appearance?.name == .darkAqua &&
                         canvas.headerHost?.appearance?.name == .darkAqua,
                         "fixed dark header and actions")
        }
    }
    func qaShoulderJoin() -> Bool {
        if floating { return shoulderClip.isHidden && glassClip.layer?.mask == nil }
        guard let geom = lastShoulderGeom, let stops = shoulderFeather.locations, stops.count == 6,
              let mask = glassRimCutout.path, glassClip.layer?.mask === glassRimCutout else { return false }
        let width = shoulderFeather.bounds.width
        let hold = CGFloat(stops[1].doubleValue) * width - geom.reach
        let end = CGFloat(stops[2].doubleValue) * width - geom.reach
        return hold >= ShoulderJoin.trim + 1 / geom.scale && end > hold &&
            abs(CGFloat(stops[4].doubleValue + stops[1].doubleValue) - 1) < 0.001 &&
            mask.contains(CGPoint(x: hold, y: 1)) && mask.contains(CGPoint(x: geom.width - hold, y: 1))
    }
    var qaGlass: NSGlassEffectView? { plate }
    func qaProcessingButtons(height: CGFloat) -> [NSView] {
        guard let host = actionBarHost else { return [] }
        return host.qaChildren.filter {
            $0 is ActiveAlwaysHoverNSView && $0.bounds.height == height && !$0.isHiddenOrHasHiddenAncestor
        }.sorted {
            let a = $0.convert($0.bounds, to: host), b = $1.convert($1.bounds, to: host)
            return a.midY == b.midY ? a.midX < b.midX : a.midY < b.midY
        }
    }
    var qaPagers: [NSView] {
        filesBodyView.subviews.filter { $0 is FirstMouseHostingView<AnyView> && $0 !== actionBarHost }
            .sorted { $0.frame.minX < $1.frame.minX }
    }
    var qaGlassContent: NSView? {
        guard lens.superview === glassClip, plate.superview === plateHost, plateHost.superview === glassClip,
              lens.alphaValue == 1, lens.frame == glassClip.bounds, glassClip.subviews.last === lens else { return nil }
        return lens
    }
    var qaNoPanelPlate: Bool { plate.isHidden || glassClip.isHidden }
    var qaPanelPlate: Bool {
        if !GlassAppearance.shared.enabled(.plate) { return qaNoPanelPlate }
        guard qaGlassContent != nil, !plate.isHidden, plate.alphaValue == 1,
              plate.style == GlassAppearance.shared.nsGlassStyle, plate.tintColor == nil,
              !plateShade.isHidden, plateShade.frame == shade.frame,
              plateShade.locations == ShelfBackdrop.panelLocations,
              let colors = plateShade.colors as? [CGColor],
              colors.count == ShelfBackdrop.panelLocations.count,
              colors.first?.alpha == 1, colors.last?.alpha == 0 else { return false }
        return colors.dropLast().allSatisfy { color in
            guard let rgb = NSColor(cgColor: color)?.usingColorSpace(.sRGB) else { return false }
            return max(rgb.redComponent, rgb.greenComponent, rgb.blueComponent) < 0.001 && color.alpha > 0
        } && zip(colors, colors.dropFirst()).allSatisfy { $0.alpha >= $1.alpha }
    }
    var qaHeaderVisible: Bool { headerHost?.isHiddenOrHasHiddenAncestor == false }
    var qaTabOpacity: CGFloat {
        [filesBodyView as NSView?, clipboardHost].compactMap { $0 }.filter { !$0.isHidden }.reduce(0) { $0 + $1.alphaValue }
    }
    var qaFilesSettled: Bool {
        activeTab == .files && !filesBodyView.isHidden && filesBodyView.alphaValue == 1 &&
            clipboardHost?.isHidden == true && !qaAnimating && !morphing
    }
    func qaAwaitReveal() async {
        let deadline = CACurrentMediaTime() + 0.20
        // Opacity now starts while outer tiles are still clipped. Probe
        // their hit targets once the moving contour contains every center.
        while CACurrentMediaTime() < deadline {
            if content.alphaValue > 0 && tiles.allSatisfy({ tile in
                (tile.layer?.opacity ?? 0) > 0 &&
                currentGlassRect.contains(tile.convert(tile.bounds.midpoint, to: self))
            }) { break }
            await pauseMS(5)
        }
    }
    var qaHasClipboardLayout: Bool { clipboardHost != nil && headerHost != nil }
    var qaContentAlpha: CGFloat { content.alphaValue }
    func qaMotionDuration(_ expected: CFTimeInterval) -> Bool {
        abs(duration - (reduceMotion ? 0.095 : expected)) < 0.001
    }

    var qaAnimating: Bool { link != nil }
    var qaSelected: Set<UUID> { selected }
}
