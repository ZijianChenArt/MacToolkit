
import ScreenCaptureKit

// When requested, capture only windows belonging to this fixture process.
@MainActor
@discardableResult
private func qaPicture(_ window: NSWindow, _ label: String) async throws -> NSBitmapImageRep? {
    guard let out = ProcessInfo.processInfo.environment["GROUP_QA_OUT"] else { return nil }
    let content = try await SCShareableContent.currentProcess
    guard let win = content.windows.first(where:{ $0.windowID == window.windowNumber }) else { return nil }
    let filter = SCContentFilter(desktopIndependentWindow:win)
    let cfg = SCStreamConfiguration()
    let scale: CGFloat = window.frame.width > 800 ? 0.55 : window.backingScaleFactor
    cfg.width = Int(window.frame.width * scale)
    cfg.height = Int(window.frame.height * scale)
    cfg.showsCursor = false
    cfg.ignoreShadowsSingleWindow = true
    let cg = try await SCScreenshotManager.captureImage(contentFilter: filter,configuration: cfg)
    let bitmap = NSBitmapImageRep(cgImage: cg)
    try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out).appendingPathComponent(label+".png"))
    return bitmap
}

// Inspect the actual white symbol pixels inside the glass rims, not the hit
// frames. The fixture backgrounds have at least one dark colour channel.
@MainActor
private func qaPinGlyphs(_ image: NSBitmapImageRep, scale: CGFloat, checks: ShelfChecks) {
    let w = CGFloat(image.pixelsWide)/scale, h = CGFloat(image.pixelsHigh)/scale
    let labels = ["collect", "close", "copy", "markup", "save", "AirDrop", "reset"]
    let centers = [CGPoint(x:23,y:23), CGPoint(x:w-23,y:23)] +
        (0..<5).map { CGPoint(x:w/2+(CGFloat($0)-2)*34, y:h-24) }
    var bottom = [CGFloat]()
    for (i,center) in centers.enumerated() {
        let x0 = center.x*scale, y0 = center.y*scale, radius = (i<2 ? 11.0 : 12.0)*scale
        var ink = CGRect.null
        for y in Int(y0-radius)...Int(y0+radius) {
            for x in Int(x0-radius)...Int(x0+radius) {
                guard hypot(CGFloat(x)+0.5-x0,CGFloat(y)+0.5-y0) < radius,
                      let color = image.colorAt(x:x,y:y)?.usingColorSpace(.sRGB),
                      min(color.redComponent,color.greenComponent,color.blueComponent) > 0.56 else { continue }
                ink = ink.union(CGRect(x:x,y:y,width:1,height:1))
            }
        }
        let edge = max(ink.width,ink.height)/scale
        let delta = max(abs(ink.midX-x0),abs(ink.midY-y0))/scale
        print("ICON",labels[i], "scale",scale, "edge",edge, "offset",delta)
        let range: ClosedRange<CGFloat> = i == 1 ? 9...12 : 12...15
        checks.check(!ink.isNull && range.contains(edge) && delta <= (scale >= 2 ? 0.75 : 1.25),
                     "visible \(labels[i]) symbol size and centre")
        if i >= 2 { bottom.append(edge) }
    }
    checks.check((bottom.max() ?? 0) - (bottom.min() ?? 0) <= (scale >= 2 ? 1 : 2), "toolbar glyph sizes agree")
}

private extension ShelfTile {
    var qaGroupControl: NSView? { pinButton }

    func qaGroupMotion(_ checks: ShelfChecks) {
        guard let pinButton, let groupCount else { checks.check(false, "missing group actions"); return }
        let pose = ClipboardMotion.Offsets(phase: 0.35, weight: 1)
        applyMotion(pose, column: 0, minimumY: nil)
        let left = pinButton.layer!, right = closeButton.layer!
        checks.check(left.opacity / Float(pinButton.alphaValue) > right.opacity / Float(closeButton.alphaValue) &&
                     left.affineTransform().ty < right.affineTransform().ty &&
                     groupCount.layer!.affineTransform() != caption.layer!.affineTransform(),
                     "group buttons rise left to right and count moves separately from the title")
        applyMotion(.init(), column: 0, minimumY: nil)
        checks.check([pinButton as NSView, closeButton, groupCount].allSatisfy {
            $0.layer!.affineTransform().isIdentity && $0.contentFilters.isEmpty
        }, "group button and count layers settle completely")
    }
}
private extension ShelfCanvas {
    var qaIncomingGroups: [ShelfTile] { groupTargets }
    var qaActions: [FileProcessAction] { chromeModel.fileActions }

    // Exercise both geometries on one machine, without faking a system cutout
    // or depending on an external monitor. Sample the actual shared renderer.
    static func qaSharedTray(_ checks: ShelfChecks) {
        precondition(Bundle.main.bundleIdentifier?.hasPrefix("local.chen.mactoolkit.qa.") == true)
        let appearance = GlassAppearance.shared
        let saved = appearance.trayMaterials
        defer { appearance.setGlass(saved.contains(TrayPart.plate.id), for: .plate) }
        for glass in [false, true] {
            appearance.setGlass(glass, for: .plate)
            let enabled = appearance.enabled(.plate)
            for camera: CGFloat in [0, 32, 38] {
                let island = camera == 0
                for count in [0, 2, 3] {
                    checks.context = "camera=\(camera) quota=\(count) glass=\(enabled)"
                    let canvas = ShelfCanvas()
                    canvas.dynamicIsland = island
                    canvas.floating = island
                    canvas.cameraHeight = camera
                    canvas.neck = island ? 76 : 208
                    canvas.compactRight = island ? 0 : ShelfLayout.rightWingWidth(quotaCount: count, hasFiles: false)
                    canvas.compactExtension = island ? 38 : 0
                    canvas.activeTab = .clipboard
                    let height = island ? ShelfLayout.clipboardHeight : ShelfLayout.notchClipboardHeight
                    canvas.frame = NSRect(x: 0, y: 0, width: island ? 632 : 692,
                                          height: height + camera + ShelfLayout.shadowExtraBottom)
                    canvas.ensureHeader(compact: !island)
                    canvas.refreshTrayMaterial()
                    canvas.animate(to: 1, completion: nil)
                    canvas.link?.invalidate()
                    canvas.link = nil
                    let start = canvas.currentGlassRect
                    var stable = true, clear = true, revealed = false
                    var last: CGFloat = 0
                    for i in 0...120 {
                        canvas.phase = CGFloat(i) / 120
                        canvas.render()
                        let rect = canvas.currentGlassRect
                        stable = stable && canvas.motionViewport.frame == canvas.glassClip.bounds &&
                            canvas.lens.frame == canvas.glassClip.bounds && rect.width > 0 &&
                            canvas.glassClip.alphaValue == 1 && canvas.content.contentFilters.isEmpty
                        if canvas.pose.depth < 1 { clear = clear && canvas.plate.isHidden }
                        if !canvas.plate.isHidden {
                            clear = clear && enabled && canvas.plate.alphaValue == 1 &&
                                canvas.plateHost.frame == canvas.glassClip.bounds
                            revealed = revealed || canvas.plateExposure > 0
                        }
                        clear = clear && canvas.plateExposure >= last
                        last = canvas.plateExposure
                    }
                    checks.check(stable && canvas.currentGlassRect.width > start.width, "shared clip and unfiltered motion")
                    checks.check(clear && revealed == enabled && canvas.qaPanelPlate, "bottom reveal and shared gradient")
                    let base = canvas.currentGlassRect.height
                    let extra = ShelfLayout.drawerExtra(.aiQuota)
                    canvas.settledPanelHeight = canvas.bounds.height + extra
                    canvas.render()
                    let expanded = canvas.currentGlassRect.height
                    checks.check(abs(expanded - base - extra) < 1 && (!enabled ||
                        abs(canvas.plateShade.startPoint.y * expanded - (base - ShelfBackdrop.fadeDepth)) < 2),
                        "quota extends the fade without moving its start")
                    canvas.settledPanelHeight = nil
                    canvas.render()
                    canvas.progress = 1
                    canvas.animate(to: 0, completion: nil)
                    canvas.link?.invalidate()
                    canvas.link = nil
                    var covered = true
                    for i in 0...60 {
                        canvas.phase = CGFloat(i) / 60
                        canvas.render()
                        if canvas.pose.travel < 0.9999 { covered = covered && canvas.plate.isHidden }
                    }
                    checks.check(covered && canvas.currentGlassRect == start, "solid return to original geometry")
                    canvas.stopAnimation()
                }
            }
        }
    }
}

@MainActor
private extension ShelfController {
    func qaGroups(_ root: URL, _ c: ShelfChecks) async throws {
        c.context = "materials"
        guard FileProcessorCache.processedDirectory.resolvingSymlinksInPath().path.hasPrefix(root.path + "/"),
              let ctx = CGContext(data: nil,width: 360,height: 240,bitsPerComponent: 8,bytesPerRow: 1440,
                                  space: CGColorSpaceCreateDeviceRGB(),bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            c.check(false, "isolated temporary home")
            return
        }
        if Bundle.main.bundleIdentifier?.hasPrefix("local.chen.mactoolkit.qa.") == true {
            ShelfCanvas.qaSharedTray(c)
        }
        let manager = ScreenPinManager()
        manager.shelfEnabled = true
        let directory = root.appendingPathComponent("MaterialGroups")
        connectGroups(to: manager, directory: directory)
        pointerLocation = { ShelfTestInput.mouseLocation }
        enabled = true
        configureDisplays()
        guard let d = displays.first(where: { $0.anchor.hasNotch }) ?? displays.first else { c.check(false,"screen"); return }
        ShelfTestInput.mouseLocation = d.qaEdge
        defer { manager.closeAllPins(); collapse() }
        let colors: [NSColor] = [.systemOrange,.systemBlue,.systemGreen]
        var poses = [String: (CGRect,CGFloat)]()
        var urls = [URL]()
        for (i,color) in colors.enumerated() {
            ctx.setFillColor(color.cgColor)
            ctx.fill(CGRect(x: 0,y: 0,width: 360,height: 240))
            let data = NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png,properties: [:])!
            let url = i != 2 ? root.appendingPathComponent("样例\(i).png") : FileProcessorCache.uniqueURL(baseName:"缓存样例",ext:"png")
            try data.write(to: url)
            urls.append(url)
            let screen = displays[i % displays.count].screen
            let w = manager.pinImage(NSImage(data: data)!,sourceURL: url,originalPNG: data,screen: screen)
            let rect = CGRect(x: screen.frame.minX + 150 + CGFloat(i*232), y: screen.frame.minY + 112 + CGFloat(i*105),
                              width: CGFloat(240+i*30),height: CGFloat(160+i*20))
            w.positionForGroup(rect,opacity: 1-0.2*Double(i))
            poses[url.lastPathComponent] = (w.frame,w.alphaValue)
        }
        let note = root.appendingPathComponent("笔记.txt"), pdf = root.appendingPathComponent("画册.pdf")
        try Data("abc".utf8).write(to: note)
        try Data("xyz".utf8).write(to: pdf)
        let folder = root.appendingPathComponent("参考资料",isDirectory:true)
        try FileManager.default.createDirectory(at: folder,withIntermediateDirectories:true)
        func flightLayers() -> [CALayer] {
            NSApp.windows.filter { $0.isVisible && $0.ignoresMouseEvents && $0.level == .statusBar }
                .flatMap { $0.contentView?.layer?.sublayers ?? [] }.filter { $0.animation(forKey:"materialFlight") != nil }
        }
        c.check(manager.freePins.count == 3 && hasLoosePins,"3 ungrouped panes")
        func rightMenu(_ pin: PinWindow) -> NSMenu? {
            let event = NSEvent.mouseEvent(with:.rightMouseDown,location:pin.frame.midpoint,modifierFlags:[],
                                           timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:pin.windowNumber,
                                           context:nil,eventNumber:0,clickCount:1,pressure:1)!
            return pin.contentView?.menu(for:event)
        }
        if ProcessInfo.processInfo.environment["GROUP_QA_OUT"] != nil {
            for (i,display) in displays.enumerated() {
                guard let w = manager.freePins.first(where: { $0.screen === display.screen }) else { continue }
                w.setHoveringForPreview(true)
                await pauseMS(260)
                guard let picture = try await qaPicture(w,"pin-display-\(i)") else {
                    c.check(false,"capture fixture on \(display.qaName)")
                    continue
                }
                qaPinGlyphs(picture, scale: w.backingScaleFactor, checks: c)
                c.check(rightMenu(w)?.item(withTitle:"隔空投送…")?.image?.isTemplate == true,
                        "AirDrop uses a monochrome menu template on \(display.qaName)")
                w.setHoveringForPreview(false)
            }
        }
        func clickFold(_ pin: PinWindow, snapshot: String) async throws {
            pin.setHoveringForPreview(true)
            await pauseMS(250)
            try await qaPicture(pin,snapshot)
            let commands = rightMenu(pin)?.items.filter { !$0.isSeparatorItem }.map(\.title)
            c.check(commands == ["收到暂存盘","复制图片","做标注","另存为…","隔空投送…","重置大小与透明度","关闭贴图"],
                    "one collect command, distinct close, matching labels \(snapshot)")
            let fold = CGPoint(x: 22,y:pin.frame.height-22)
            for type in [NSEvent.EventType.leftMouseDown,.leftMouseUp] {
                let click = NSEvent.mouseEvent(with: type,location:fold,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                                              windowNumber:pin.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1)!
                NSApp.postEvent(click,atStart:false)
            }
            await pauseMS(80)
        }
        let pin = manager.freePins.first!
        func checkFlight(_ count: Int, _ label: String) {
            c.check(groupTaskActive && flightLayers().count == count, label)
        }
        try await clickFold(pin,snapshot:"on-pin")
        c.check(!pin.isVisible, "top left button folds loose pins")
        c.check(manager.activeCount == 0 && count == 1,"fold once to one shelf tile")
        checkFlight(3, "fold three images")
        if let plane = NSApp.windows.first(where: { $0.isVisible && $0.level == .statusBar && $0.ignoresMouseEvents && $0.screen === d.screen }) {
            await pauseMS(105)
            try await qaPicture(plane,"folding")
        }
        await pauseMS(720)
        c.check(!groupTaskActive && flightLayers().isEmpty, "no animation window left behind")
        guard let group = materialGroups.first else { c.check(false,"group");return }
        c.check(group.members.count == 3 && group.poses.count == 3 && group.images.count == 3, "one pose per image")
        c.check(Set(group.poses.values.map(\.display)).count == min(displays.count,3),"screen remembered")
        let x = TestDrag()
        defer { x.draggingPasteboard.releaseGlobally() }
        if let receiver = d.target.contentView as? ShelfDropView {
            c.check(x.load([note,folder,urls[0]]),"private drop")
            qaArm()
            x.position(at:d.target,screenPoint:d.qaEdge)
            c.check(receiver.draggingEntered(x) == .copy,"enter drop area")
            await pauseMS(680)
            try await qaPicture(d.panel,"drop")
            c.check(d.canvas.dropGroup(at:x) == nil,"ordinary center drop stays separate")
            if let tile = d.canvas.qaIncomingGroups.first {
                let point = d.panel.convertPoint(toScreen: tile.convert(tile.bounds.midpoint,to:nil))
                ShelfTestInput.mouseLocation = point
                x.position(at:d.target,screenPoint:point)
                _ = receiver.draggingUpdated(x)
                c.check(d.canvas.dropGroup(at:x) === group,"hover over specific stack")
                c.check(receiver.prepareForDragOperation(x) && receiver.performDragOperation(x),"drop onto group")
            } else { c.check(false, "incoming group target") }
            await pauseMS(660)
            endTargets()
        }
        c.check(count == 1 && group.members.count == 5 && group.images.count == 3,"mix folder, text and images, ignore duplicate")
        ShelfTestInput.mouseLocation = d.qaEdge
        show(d,incoming:false,dropped:true)
        await pauseMS(720)
        c.check(d.canvas.qaGlass?.isHidden == !GlassAppearance.shared.enabled(.plate),
                "settled material shelf uses only the requested background")
        try await qaPicture(d.panel,"group")
        d.qaVisibleTiles.first?.qaGroupMotion(c)
        if let button = d.qaVisibleTiles.first?.qaGroupControl {
            c.check(!button.isHidden, "one click pin control")
            d.qaClick(button)
        } else { c.check(false,"missing thumbnail control");return }
        await pauseMS(110)
        checkFlight(3, "real button launches only images")
        if let plane = NSApp.windows.first(where: { $0.isVisible && $0.level == .statusBar && $0.ignoresMouseEvents && $0.screen === d.screen }) {
            await pauseMS(175)
            try await qaPicture(plane,"expanding")
        }
        await pauseMS(830)
        let wins = manager.members(of:group.id)
        c.check(wins.count == 3 && wins.allSatisfy(\.isVisible) && !groupTaskActive,"reveal 3 interactive panels")
        for w in wins {
            let v = poses[w.unchangedURL?.lastPathComponent ?? ""]
            c.check(v?.0 == w.frame && abs((v?.1 ?? -2)-w.alphaValue) < 0.01, "restored frame and opacity \(w.frame)")
        }
        wins.first?.onFold?()
        await pauseMS(680)
        c.check(manager.activeCount == 0 && materialGroups.count == 1,"fold again without duplicate")
        ShelfTestInput.mouseLocation = d.qaEdge
        addFiles([pdf])
        await pauseMS(700)
        if let loose = list.files.first(where: { $0.group == nil }) {
            let drag = d.canvas.export(loose.id)
            c.check(drag.count == 1 && routeLocalDrop(to:group),"move one tile inside tray")
            endExport([])
            c.check(count == 2 && group.members.count == 5,"cancel leaves both intact")
            _ = d.canvas.export(loose.id)
            _ = routeLocalDrop(to:group)
            endExport(.copy)
            c.check(count == 1 && group.members.count == 6, "commit adds PDF")
        } else { c.check(false, "extra loose tile") }
        await pauseMS(480)
        let export = d.canvas.export(group.id)
        c.check(export.count == 6 && keepExport && !canAddExport,"group exports six real files without nesting")
        endExport(.copy)
        c.check(count == 1, "export keeps group")
        if let tile = d.qaVisibleTiles.first { d.qaClick(tile) }
        await pauseMS(460)
        c.check(currentGroup === group && list.shown.count == 6 && d.canvas.qaActions.contains(.showPins),"single click browses group")
        try await qaPicture(d.panel,"browse")
        if let member = d.qaVisibleTiles.first {
            c.check(d.canvas.export(member.file.id).count == 1 && keepExport,"single member drag")
            endExport(.copy)
        }
        d.panel.cancelOperation(nil)
        await pauseMS(500)
        c.check(currentGroup == nil && group.members.count == 6 && active === d,"Escape returns to shelf")
        rename(group,to:"测试项目")
        toggleSaved(group)
        let store = ShelfGroupLibrary(directory:directory)
        try FileManager.default.removeItem(at:urls[2])
        let saved = try store.read()
        c.check(saved.count == 1 && saved.first?.name == "测试项目" && saved.first?.poses.count == 3,"saved layout survives reload")
        c.check(saved.first?.members.allSatisfy { FileManager.default.fileExists(atPath:$0.displayURL.path) } == true,"cache protected after quit")
        let durable = group.images.first { $0.displayURL.resolvingSymlinksInPath().path.hasPrefix(directory.resolvingSymlinksInPath().path + "/") }?.displayURL
        c.check(durable != nil && group.images.allSatisfy { FileManager.default.fileExists(atPath: $0.displayURL.path) }, "live files after cache cleanup")
        togglePins(group)
        togglePins(group)
        await pauseMS(800)
        let second = manager.members(of: group.id)
        c.check(second.count == 3 && second.allSatisfy { w in
            guard let url = w.unchangedURL else { return false }
            return w.originalPNG == (try? Data(contentsOf:url))
        }, "repeated open coalesces and retains original PNG bytes")
        if let w = second.first(where: { $0.unchangedURL?.resolvingSymlinksInPath().path == urls[1].resolvingSymlinksInPath().path }) {
            let frame = w.frame.offsetBy(dx: 21,dy: 15)
            w.positionForGroup(frame,opacity:0.55)
            let replacement = Data("external edit".utf8)
            try replacement.write(to:urls[1],options:.atomic)
            togglePins(group)
            await pauseMS(690)
            let preserved = try store.read().first
            let member = preserved?.images.first { $0.id == w.memberID }
            c.check((try? Data(contentsOf:urls[1])) == replacement && member.flatMap { try? Data(contentsOf:$0.displayURL) } == w.originalPNG,
                    "preserve edits and visible pixels independently")
            c.check(preserved?.poses[w.memberID!]?.frame == frame && abs((preserved?.poses[w.memberID!]?.opacity ?? 1)-0.55)<0.01,"update existing placement")
        } else { c.check(false,"original URL visible") }
        ShelfTestInput.mouseLocation = d.qaEdge
        addFiles([note,pdf])
        await pauseMS(730)
        let looseTiles = d.qaVisibleTiles.filter { $0.file.group == nil }
        if looseTiles.count == 2 {
            d.qaClick(looseTiles[0])
            await pauseMS(110)
            d.qaClick(looseTiles[1],flags:.command)
            await pauseMS(350)
            let actions = d.canvas.qaActions
            try await qaPicture(d.panel,"multiselect")
            let buttons = d.canvas.qaProcessingButtons(height:ShelfLayout.mainControl)
            if let i = actions.firstIndex(of:.makeGroup),buttons.indices.contains(i) { d.qaClick(buttons[i]) }
            await pauseMS(550)
        }
        c.check(materialGroups.count == 2 && count == 2 && list.files.first?.group === group,"multiselect group and pinned order")
        if let plain = materialGroups.last, plain !== group {
            c.check(plain.images.isEmpty && d.qaVisibleTiles.first(where: {$0.file.group === plain})?.qaGroupControl == nil,
                    "no pin controls for ordinary documents")
            extract(Set(plain.members.map(\.id)), from:plain)
            c.check(count == 3 && materialGroups.count == 1, "dissolve returns original tiles")
        }
        remove(Set(list.files.map(\.id)))
        c.check(count == 1 && group.saved && owns(group), "clear protects pinned groups")
        toggleSaved(group)
        let unsaved = try store.read()
        c.check(unsaved.isEmpty && !group.saved && owns(group),"unpin keeps current tray")
        remove([group.id])
        c.check(count == 0 && [urls[0],urls[1],note,pdf,folder].allSatisfy { FileManager.default.fileExists(atPath:$0.path) },
                "clear never removes originals")
        cleanUpGroupsOnQuit()
        c.check(durable.map { !FileManager.default.fileExists(atPath:$0.path) } == true,"retired copies cleaned at quit")
        let bytes = try Data(contentsOf:urls[0])
        let img = NSImage(data:bytes)!
        let loose = manager.pinImage(img,sourceURL:urls[0],originalPNG:bytes,screen:d.screen)
        loose.positionForGroup(CGRect(x:d.screen.frame.minX+40,y:d.screen.frame.minY+60,width:260,height:172))
        let original = loose.frame
        try await clickFold(loose,snapshot:"single")
        c.check(!loose.isVisible && manager.activeCount == 0, "single image leaves desktop")
        checkFlight(1, "fold one image")
        await pauseMS(660)
        guard let solo = materialGroups.first else { c.check(false,"single folded image"); return }
        c.check(solo.members.count == 1 && count == 1 && solo.poses.values.first?.frame == original,
                "one item, original placement, no extra copy")
        togglePins(solo)
        await pauseMS(760)
        guard let restored = manager.members(of:solo.id).first else { c.check(false,"single restored"); return }
        c.check(restored.frame == original && restored.isVisible, "single image expands to original frame")
        ShelfTestInput.mouseLocation = d.qaEdge
        show(d,incoming:false,dropped:true)
        await pauseMS(735)
        c.check(d.canvas.qaActions.first?.title == "收到暂存盘","group action uses same collect title")
        try await qaPicture(d.panel,"single-active")
        if let menu = rightMenu(restored), let index = menu.items.firstIndex(where:{ $0.title == "收到暂存盘" }) {
            menu.performActionForItem(at:index)
        }
        await pauseMS(650)
        c.check(manager.activeCount == 0 && count == 1 && materialGroups.first === solo && !restored.isVisible,
                "right click collects back to same card")
        show(d,incoming:false,dropped:true)
        await pauseMS(725)
        c.check(d.canvas.qaActions.first?.title == "展开贴图","collapsed group offers expand")
        try await qaPicture(d.panel,"single-folded")
        remove([solo.id])
        let independent = manager.pinImage(img,sourceURL:urls[0],originalPNG:bytes,screen:d.screen)
        independent.positionForGroup(original)
        ShelfTestInput.mouseLocation = d.qaEdge
        let images = (1...3).map { root.appendingPathComponent("参考图\($0).png") }
        for file in images { try bytes.write(to:file) }
        addFiles(images)
        await pauseMS(700)
        d.canvas.selectAllFiles()
        await pauseMS(310)
        let buttons = d.canvas.qaProcessingButtons(height:ShelfLayout.mainControl)
        c.check(Array(d.canvas.qaActions.prefix(3)) == [.convertFormat,.compressSize,.makeGroup] && buttons.count >= 3,
                "image batch keeps original first two processing buttons")
        if buttons.count > 2 { d.qaClick(buttons[2]) }
        await pauseMS(400)
        guard let batch = materialGroups.first else { c.check(false, "group from multiple PNGs");return }
        c.check(batch.poses.isEmpty && batch.members.count == 3,"images group in place")
        togglePins(batch)
        await pauseMS(820)
        let batchPins = manager.members(of:batch.id)
        c.check(batchPins.count == 3 && batchPins.allSatisfy { w in
            d.screen.visibleFrame.contains(w.frame) && batchPins.allSatisfy { $0 === w || !w.frame.intersects($0.frame) }
        }, "first unfold fits 3 distinct slots")
        if let w = batchPins.first { try await clickFold(w,snapshot:"member") }
        await pauseMS(750)
        c.check(manager.freePins.count == 1 && independent.isVisible && manager.activeCount == 1 && batch.poses.count == 3,
                "group button leaves independent pins on desktop")
        togglePins(batch)
        manager.closeAllPins()
        await pauseMS(720)
        c.check(!groupTaskActive && manager.activeCount == 0 && flightLayers().isEmpty,"cancel loading never resurrects closed pins")
        remove([batch.id])
        let many = (0..<6).map { n -> ShelfGroup in
            let g = ShelfGroup(name:"项目 \(n)",members:[ShelfFile(note)],saved:true)
            list.files.append(ShelfFile(group:g))
            return g
        }
        addFiles([pdf])
        await pauseMS(740)
        c.check(d.qaVisibleTiles.contains { $0.file.url == pdf } && d.canvas.qaSelected.isEmpty, "newest loose file visible after many pinned groups")
        collapse()
        await pauseMS(550)
        _ = x.load([pdf])
        qaArm()
        x.position(at:d.target,screenPoint:d.qaEdge)
        if let receiver = d.target.contentView as? ShelfDropView {
            _ = receiver.draggingEntered(x)
            await pauseMS(680)
            try await qaPicture(d.panel,"drop-four")
            let targets = d.canvas.qaIncomingGroups
            c.check(targets.count == 4 && d.canvas.dropGroup(at:x) == nil,"crowded shelf protects centre drop")
            let sorted = targets.sorted { $0.frame.minX < $1.frame.minX }
            c.check(sorted.map(\.file.id) == many.prefix(4).map(\.id), "drop cards preserve shelf order")
            for target in targets {
                let point = d.panel.convertPoint(toScreen:target.convert(target.bounds.midpoint,to:nil))
                ShelfTestInput.mouseLocation = point
                x.position(at:d.target,screenPoint:point)
                c.check(d.canvas.dropGroup(at:x) === target.file.group,"explicit drop goes to \(target.file.group!.name)")
                ShelfTestInput.mouseLocation = d.qaEdge
                c.check(d.canvas.dropGroup(at:x) == nil, "stale group position cannot hijack centre drop")
            }
            x.position(at:d.target,screenPoint:d.qaEdge)
            c.check(d.canvas.dropGroup(at:x) == nil, "fresh centre coordinate always keeps ordinary drop")
            receiver.draggingExited(x)
            endTargets()
        }
        list.remove(Set(many.map(\.id)))
        remove(Set(list.files.map(\.id)))
    }
}
