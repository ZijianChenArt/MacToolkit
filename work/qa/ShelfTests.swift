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

private extension ShelfDisplay {
    var qaName: String { anchor.hasNotch ? "notch" : "external" }
    // Use the original hardware-relative sizes as the baseline so changing a production
    // constant cannot silently change the expected hit area or the visible capsule.
    func qaZones(_ c: ShelfChecks) {
        c.context = qaName + " zones"
        let a = anchor, edge = screen.frame.maxY
        let notchWidth = (screen.auxiliaryTopRightArea?.minX ?? 0) - (screen.auxiliaryTopLeftArea?.maxX ?? 0)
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
        c.check(matches(a.badge, expectedBadge) && matches(badge.frame, expectedBadge),
                "right counter flush with notch or centered external badge")
    }
    var qaEdge: NSPoint {
        anchor.hasNotch ? NSPoint(x: anchor.center, y: anchor.top + anchor.cameraHeight / 2)
                        : anchor.badge.midpoint
    }
    var qaOutside: NSPoint { screen.frame.midpoint }
    var qaBadge: NSPoint {
        if anchor.hasNotch { return NSPoint(x:badge.frame.maxX - 22,y:badge.frame.midY) }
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
    var qaIdle: Bool { !target.isVisible && !panel.isVisible && !badge.isVisible }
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
        c.check(d.qaFixedCenters(centers), "\(phase) all file positions stable within half a point")
        let points = centers.map { d.panel.convertPoint(fromScreen: $0) }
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
        let released = CACurrentMediaTime()
        let accepted = prepared && receiver.performDragOperation(x)
        c.check(accepted, "perform accepts seven files on first release")
        if accepted {
            c.check(!receiver.performDragOperation(x), "duplicate perform in same sequence rejected")
            await pauseMS(75)
            d.canvas.layoutSubtreeIfNeeded()
            let ids = list.files.map(\.id)
            c.check(count == urls.count && list.files.map(\.url) == urls, "all seven URLs committed in order")
            c.check(d.canvas.qaContentAlpha > 0, "file row already appearing at 75ms")
            c.check(d.qaVisibleTiles.map(\.file.url) == Array(urls.prefix(5)), "first five tiles installed after commit")
            c.check(active === d && d.qaOpen && !d.panel.ignoresMouseEvents && !original.isVisible,
                    "interactive file panel replaces drag target after delivery")
            receiver.draggingExited(x)
            let update = receiver.draggingUpdated(x)
            let enter = receiver.draggingEntered(x)
            c.check(update.isEmpty && enter.isEmpty, "late update and enter of completed sequence ignored")
            let earlyCenters = d.qaCenters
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
            let settledCenters = d.qaCenters
            let settledTiles = d.qaVisibleTiles.map(ObjectIdentifier.init)
            c.check(active === d && d.qaOpen && list.files.map(\.id) == ids,
                    "stale exit and cleanup leave committed references intact")
            qaMove(d.qaOutside)
            await pauseMS(775)
            c.check(active == nil && d.badge.isVisible && !d.panel.isVisible, "can leave after first drop")
            c.check(!d.panel.isKeyWindow && !d.panel.canBecomeKey, "focus released when panel was dismissed")
            if !d.anchor.hasNotch, !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
                let effect = d.badgeView.qaChildren.compactMap { $0 as? NSGlassEffectView }.first
                c.check(effect?.style == .clear && effect?.alphaValue == ShelfLayout.compactGlassOpacity
                        && !d.badge.isKeyWindow && !d.badge.canBecomeKey,
                        "compact material blends with desktop without key focus")
                c.check(d.badgeView.qaChildren.contains { $0 is NSTextField && $0.alphaValue == 1
                    && !($0.isDescendant(of: effect ?? d.badgeView)) }, "compact count stays at full contrast")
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
                qaEarlyInteraction(d, centers: settledCenters, multi: true, since: hovered, c)
                await pauseMS(425)
                c.check(d.qaFixedCenters(settledCenters), "reopened file centers unchanged through rebound")
            } else {
                await pauseMS(395)
            }
            c.check(!d.badge.frame.contains(outer) && active === d && d.qaOpen,
                    "strip just below visible badge opens shelf")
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
        c.check(d.panel.frame.width > 3 * (d.canvas.bounds.height - d.anchor.cameraHeight),
                "panel is wide and shallow")
        await pauseMS(2100)
        c.check(active === d && d.qaOpen && dismissWork == nil, "open at camera or capsule for 2.1s after stale exit events")
        let rects = d.qaVisibleTiles.map { $0.convert($0.bounds, to: d.canvas) }
        c.check(!rects.isEmpty && rects.allSatisfy { d.canvas.bounds.contains($0) && $0.minY >= d.anchor.cameraHeight }
                && zip(rects, rects.dropFirst()).allSatisfy { $0.maxX <= $1.minX && abs($0.midY - $1.midY) < 1 },
                "icons fit a single row below the camera")
        let info = d.canvas.qaChildren.compactMap { $0 as? NSButton }
        // performClick alone would miss a glass view intercepting the first mouse down.
        func reachable(_ view: NSView) -> Bool {
            let center = view.convert(view.bounds.midpoint, to: d.canvas.superview)
            guard let hit = d.canvas.hitTest(center) else { return false }
            return hit === view || hit.isDescendant(of: view)
        }
        let glass = d.canvas.subviews.compactMap { $0 as? NSGlassEffectView }.first
        c.check(glass?.style == .clear && glass?.alphaValue == 1 && glass?.tintColor == nil
                && glass?.isHidden == false, "native glass visible at full strength without tint")
        c.check(glass?.contentView.map { root in tiles.allSatisfy { $0.isDescendant(of: root) } } == true,
                "file row belongs to the glass content view")
        c.check(!d.panel.canBecomeMain && !d.panel.ignoresMouseEvents && !d.badge.canBecomeKey && !d.target.canBecomeKey,
                "only the visible glass can accept focus and receive clicks")
        c.check(tiles.count == 5 && tiles.allSatisfy(reachable), "all five file centers accept clicks")
        let removeButtons = info.filter { $0.toolTip == "移出暂存区，保留原文件" }
        c.check(removeButtons.count == 5 && removeButtons.allSatisfy(reachable), "each remove button accepts clicks")
        let actions = info.filter { ["全选", "清空"].contains($0.title) || ["下一页", "收起"].contains($0.toolTip ?? "") }
        c.check(actions.count == 4 && actions.allSatisfy(reachable), "header controls accept clicks")
        if let select = info.first(where: { $0.title == "全选" }) {
            select.performClick(nil)
            let all = d.canvas.export(d.qaVisibleTiles[0].file.id)
            c.check(all.count == urls.count && select.title == "取消全选", "top action selects all pages")
            endExport([])
            d.canvas.qaChildren.compactMap { $0 as? NSButton }.first(where: { $0.title == "取消全选" })?.performClick(nil)
            c.check(count == urls.count && d.qaVisibleTiles.count == 5, "cancel keeps all files after multi-selection")
        } else { c.check(false,"top selection control exists") }
        let currentButtons = d.canvas.qaChildren.compactMap { $0 as? NSButton }
        if let button = currentButtons.first(where: { $0.toolTip == "下一页" }) {
            button.performClick(nil)
            c.check(d.qaVisibleTiles.map(\.file.url) == Array(urls.dropFirst(5)), "page two contains remaining files")
            d.canvas.qaChildren.compactMap { $0 as? NSButton }.first(where: { $0.toolTip == "上一页" })?.performClick(nil)
            c.check(d.qaVisibleTiles.map(\.file.url) == Array(urls.prefix(5)), "return to first page")
        }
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
        await pauseMS(260)
        c.check(active === d && d.qaOpen, "outside 260ms, not closing yet")
        await pauseMS(175)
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
        c.check(count == 0 && displays.allSatisfy(\.qaIdle) && hoverMonitors.isEmpty,
                "clear leaves no visible window or hover listener")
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

    func qaRun(_ c: ShelfChecks) async throws {
        let temp = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true).resolvingSymlinksInPath()
        let files = (1...7).map { temp.appendingPathComponent("测试 \($0).txt") }
        let data = files.map { Data($0.lastPathComponent.utf8) }
        for (file, bytes) in zip(files, data) { try bytes.write(to: file, options: .withoutOverwriting) }
        let x = TestDrag()
        defer { x.draggingPasteboard.releaseGlobally() }
        pointerLocation = { ShelfTestInput.mouseLocation }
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
        keyboardIdle = { 2 }
        c.check(displays.allSatisfy(\.qaIdle) && hoverMonitors.isEmpty, "empty on launch")
        for display in [notch, ext] {
            display.qaZones(c)
            await qaRelease(display, x, files, delayed: false, c)
            await qaRelease(display, x, files, delayed: true, c)
            await qaBatch(display, x, files, c)
            await qaSingle(display, other: display === notch ? ext : notch, x, file: files[0], c)
        }
        await qaCross(ext, notch, x, file: files[0], c)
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
        let checks = ShelfChecks()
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
    var qaContentAlpha: CGFloat { content.alphaValue }
    var qaAnimating: Bool { link != nil }
    var qaSelected: Set<UUID> { selected }
}
