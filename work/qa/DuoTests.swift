extension DuoController {
    var state: (Bool, Bool, Int, Double) {
        (session != nil, link != nil, session?.renderer.framesDrawn ?? -1, motion?.tilt ?? -1)
    }
    func runTest() {
        func wait(_ t: Double) {
            let deadline = Date(timeIntervalSinceNow: t)
            while Date() < deadline {
                if let event = NSApp.nextEvent(matching: .any, until: deadline, inMode: .default, dequeue: true) {
                    NSApp.sendEvent(event)
                }
            }
        }
        func check(_ condition: Bool, _ label: String) {
            print(condition ? "PASS" : "FAIL", label, state, error)
            fflush(stdout)
            if !condition {
                stop()
                exit(2)
            }
        }
        start(enabled: true, permission: CGPreflightScreenCaptureAccess())
        wait(0.4)
        check(hasSensor && hasScreen, "hardware")
        check(lidObserver != nil, "power manager lid subscription")
        rest = 103
        let original = rest
        check(session == nil && link == nil, "idle")
        receive(original - 1)
        check(session == nil && link == nil, "one degree")
        let start = CACurrentMediaTime()
        preview()
        weak let weakRenderer = session?.renderer
        var first = 0.0
        var last = 0.0
        var count = 0
        var peak = 0.0
        var visible = false
        while previewing && CACurrentMediaTime() - start < 5 {
            wait(0.005)
            let t = CACurrentMediaTime() - start
            if state.2 > count {
                if count == 0 { first = t }
                count = state.2
                last = t
            }
            if let s = session, s.showing { visible = true }
            peak = max(peak, state.3)
        }
        print(
            "preview first draw", first, "seconds, frames", count, "fps over motion",
            Double(count - 1) / max(0.0001, last - first), "tilt", peak)
        check(visible && count > 50 && peak > 58 && session == nil && link == nil && error == "", "preview")
        wait(0.35)
        check(weakRenderer == nil, "released Metal textures")
        let t = CACurrentMediaTime()
        for i in 0...28 {
            receive(94 - Double(i) * 2.5)
            wait(0.016)
            if i % 7 == 0 { print("closing", CACurrentMediaTime() - t, state) }
        }
        check(state.3 > 40 && state.2 > 5, "closing")
        for i in 0...12 {
            receive(24 + Double(i) * 3)
            wait(0.016)
        }
        wait(0.12)
        check(state.3 < 36 && state.3 > 25, "reversal")
        check(threshold == 90 && DuoMotion.defaultAngle == 90, "default threshold")
        func expectHold(_ angle: Double, _ label: String) {
            let deadline = CACurrentMediaTime() + 2.0
            while link != nil && CACurrentMediaTime() < deadline { wait(0.02) }
            check(motion?.holding == true && link == nil && session?.captureStopped == true &&
                  session?.showing == true && hinge != nil && lockTimeout == nil &&
                  abs(state.3 - (threshold - angle)) < 0.001, label)
        }
        func continueTo(_ angle: Double, _ label: String) {
            weak let previous = session
            let oldTilt = state.3
            let oldCount = state.2
            receive(angle)
            check(previous != nil && session === previous && link != nil && state.3 == oldTilt, label)
            wait(0.11)
            check(state.2 > oldCount && (angle > threshold - oldTilt ? state.3 < oldTilt : state.3 > oldTilt),
                  "same pose continues in requested direction")
            expectHold(angle, "park again at \(angle)°")
        }
        receive(45)
        expectHold(45, "desktop stops at 45° while closing")
        weak let held = session
        let parkedFrames = state.2
        for i in 0..<10 {
            receive(i % 2 == 0 ? 45.1 : 44.9)
            wait(0.1)
        }
        check(state.2 == parkedFrames && state.3 == 45 && link == nil, "no idle frames or movement from sensor noise")
        continueTo(25, "continue closing after a pause")
        continueTo(45, "reverse toward open")
        continueTo(65, "continue opening after a pause")
        continueTo(45, "reverse toward closed")
        continueTo(89, "retain faint blur below 90°")
        receive(90)
        wait(0.55)
        check(session == nil && held == nil && link == nil && motion == nil, "clear at exactly 90°")
        receive(89)
        expectHold(89, "cross threshold again by one degree")
        receive(1)
        check(cycle == .closed && session == nil && link == nil, "full closure releases a parked desktop")
        receive(14)
        expectHold(14, "slow desktop opening holds near the hinge")
        continueTo(45, "opening from full closure reaches 45°")
        continueTo(30, "reverse opening after a pause")
        continueTo(45, "go back to 45°")
        continueTo(70, "continue opening after another stop")
        receive(103)
        wait(0.52)
        check(session == nil && link == nil && cycle == .ready, "open above threshold clears")
        preview(opening: true)
        wait(1.3)
        check(!previewing && !opening && session == nil, "open preview finishes")
        lidChanged(closed: true)
        check(cycle == .closed && session == nil && hinge == nil, "closure retires old hinge samples")
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
        wait(0.08)
        locked = true
        lidChanged(closed: false)
        check(session == nil && link == nil && hinge == nil, "no rendering or polling before screen wake")
        DuoSession.covered = true
        workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        wait(0.08)
        check(opening && session?.liveFrostOnly == true, "locked wake has native frost without any captured texture")
        weak let lockedSession = session
        receive(112)
        workspace.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
        wait(0.16)
        check(session != nil && session === lockedSession && state.2 > 0 && session?.showing == true,
              "lock panel renders and survives duplicate wake")
        wait(0.13)
        check(motion == nil && session?.revealStart == nil && session?.showing == true, "covered time does not consume lock animation")
        DuoSession.covered = false
        session?.applyTestVisibility(1)
        let visibleDeadline = CACurrentMediaTime() + 1
        while motion == nil && session != nil && CACurrentMediaTime() < visibleDeadline { wait(0.005) }
        check(motion != nil && state.3 > 48 && session?.revealStart != nil, "first confirmed lock frame starts folded")
        let visibleStart = session?.revealStart ?? 0
        wait(0.66)
        check((session?.presentedFrames ?? 0) > 5 && state.3 > 3, "rapid open still rendering near its end")
        while session != nil && CACurrentMediaTime() - visibleStart < 1.15 { wait(0.005) }
        let duration = CACurrentMediaTime() - visibleStart
        print("fast lock reveal seconds", duration)
        check((0.79...0.92).contains(duration), "fast lock reveal lasts about 0.8 seconds after visibility")
        check(lockedSession == nil && link == nil && hinge == nil && lockTimeout == nil && cycle == .ready,
              "lock reveal releases resources while still locked")
        locked = false
        reset(waking: true)
        wait(0.1)
        check(hinge != nil && session == nil && link == nil, "unlock does not replay the lock reveal")
        locked = true
        reset()
        check(hinge == nil && session == nil, "ordinary lock does not start an animation")
        workspace.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        wait(0.06)
        workspace.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        wait(0.08)
        check(hinge == nil && session == nil && link == nil, "locked display wake without lid close stays idle")
        lidChanged(closed: true)
        lidChanged(closed: false)
        receive(45)
        expectHold(45, "locked opening holds at 45°")
        let lockedFrames = state.2
        wait(2.2)
        check(session?.liveFrostOnly == true && state.3 == 45 && state.2 == lockedFrames && link == nil,
              "idle lock pose survives old release and watchdog with no rendering")
        continueTo(65, "continue opening on lock screen")
        continueTo(45, "reverse toward closed on lock screen")
        continueTo(28, "continue closing on lock screen")
        continueTo(45, "reverse toward open on lock screen")
        receive(90)
        wait(0.52)
        check(session == nil && link == nil && hinge == nil && lockTimeout == nil, "release lock panel at 90°")
        lidChanged(closed: true)
        lidChanged(closed: false)
        wait(0.15)
        check(session?.liveFrostOnly == true && state.2 > 0, "next full closure rearms lock opening")
        locked = false
        reset(waking: true)
        check(session == nil && link == nil && lockTimeout == nil && hasSensor, "unlock removes active lock panel immediately")

        locked = true
        reset()
        lidChanged(closed: true)
        lidChanged(closed: false)
        session?.onError?()
        check(deferToUnlock && cycle == .closed && session == nil && hinge == nil, "lock failure defers with no capture")
        reset(waking: true)
        check(session == nil && hinge == nil, "no loop on lock failure")
        lockOpening = false
        check(cycle == .closed && session == nil && hinge == nil && link == nil, "locked wake retains only closure")
        locked = false
        reset(waking: true)
        check(opening && motion == nil && session != nil, "unlock starts without a second hinge sample")
        locked = true
        reset()
        check(cycle == .closed && session == nil && link == nil, "lock before the first frame preserves the opening")
        locked = false
        reset(waking: true)
        receive(112)
        weak let active = session
        workspace.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
        workspace.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        let deadline = CACurrentMediaTime() + 2
        var lastTilt = 85.0
        var firstTilt: Double?
        var openFrames = 0
        while opening && CACurrentMediaTime() < deadline {
            wait(0.005)
            if let motion, let session {
                if firstTilt == nil { firstTilt = motion.tilt }
                if session !== active || motion.tilt > lastTilt { check(false, "opening restarted or reversed") }
                lastTilt = motion.tilt
                openFrames = session.renderer.framesDrawn
            }
        }
        print("wake reveal", firstTilt ?? -1, "to", lastTilt, "frames", openFrames)
        check((firstTilt ?? 0) > 48 && lastTilt < 4 && openFrames > 5 && error.isEmpty,
              "unlocked wake unfolds once without an initial closing phase")
        wait(0.2)
        check(active == nil && cycle == .ready && session == nil && link == nil, "wake releases capture")
        lidChanged(closed: false)
        reset(waking: true)
        check(!opening && session == nil && link == nil, "duplicate unlock does not repeat the opening")
        lockOpening = true
        lidChanged(closed: true)
        configure(enabled: false, permission: true)
        check(session == nil && link == nil && hinge == nil && lidObserver == nil && cycle == .ready, "disable")
        configure(enabled: true, permission: true)
        preview()
        finish()
        wait(0.4)
        check(session == nil && link == nil && !previewing && error == "", "immediate cancellation")
        preview()
        wait(0.4)
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
        wait(0.2)
        check(session == nil && link == nil && !previewing, "display teardown")
        preview()
        wait(0.38)
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        wait(0.15)
        check(session == nil && link == nil && hinge == nil && !previewing, "sleep clears capture")
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        wait(0.3)
        check(hasSensor && hinge != nil && session == nil, "wake restores sensor only")
        for _ in 0..<12 {
            configure(enabled: false, permission: true)
            configure(enabled: true, permission: true)
        }
        wait(0.3)
        check(hasSensor && session == nil, "rapid enable")
        configure(enabled: true, permission: false)
        preview()
        check(session == nil && link == nil && hinge == nil, "no permission")
        stop()
        wait(0.5)
        check(!NSApp.windows.contains(where: { $0.isVisible }), "no leftover panels")
    }
}
private func clearTestFrame(_ pass: MTLRenderPassDescriptor, _ buffer: MTLCommandBuffer) {
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
    buffer.makeRenderCommandEncoder(descriptor: pass)!.endEncoding()
}
extension DuoSession {
    static var covered = false
    func applyTestVisibility(_ fade: CGFloat) {
        window.alphaValue = isLockScreen && !Self.covered ? 1 : 0
    }
    var captureStopped: Bool { stream == nil && frames == nil && startTask == nil }
    var liveFrostOnly: Bool {
        isLockScreen && lockSpace != nil && stream == nil && frames == nil && !renderer.hasFrame &&
            frost?.blendingMode == .behindWindow && frost?.superview === view.superview &&
            window.ignoresMouseEvents && !window.canBecomeKey && !window.canBecomeMain
    }
    var showing: Bool { window.isVisible && window.ignoresMouseEvents && !window.isKeyWindow }
}
@main struct Live {
    // Synthetic input for the desktop pass. The lock pass takes no texture.
    @MainActor static func lockMask() -> Bool {
        guard let mask = DuoLockFrost.mask(strength: 0.6),
              let data = mask.dataProvider?.data, let pixels = CFDataGetBytePtr(data) else { return false }
        func frost(_ x: Int, _ y: Int) -> UInt8 { pixels[y * mask.bytesPerRow + x * 4 + 3] }
        guard frost(80, 15) == 0, frost(80, 84) == 0, frost(80, 50) > 160,
              frost(7, 7) > frost(7, 50), frost(7, 50) > frost(7, 90), frost(7, 99) < 10 else { return false }
        var input: CVPixelBuffer?
        let attrs: [CFString: Any] = [kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:]]
        guard CVPixelBufferCreate(nil, 160, 100, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &input)
                == kCVReturnSuccess, let input, let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else { return false }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
                                                                   width: 160, height: 100, mipmapped: false)
        descriptor.usage = .renderTarget
        descriptor.storageMode = .shared
        guard let result = device.makeTexture(descriptor: descriptor) else { return false }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = result
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        for lock in [true, false] {
            guard let renderer = DuoRenderer(lockScreen: lock), let command = queue.makeCommandBuffer() else { return false }
            renderer.pixelsPerMillimetre = 0.5
            renderer.submit(frame: input)
            guard renderer.hasFrame == !lock else { return false }
            renderer.params = DuoRenderParams(tilt: 0.6)
            renderer.encode(into: pass, commandBuffer: command)
            command.commit()
            command.waitUntilCompleted()
            guard command.status == .completed else { return false }
            func alpha(_ x: Int, _ y: Int) -> UInt8 {
                var pixel: UInt32 = 0
                result.getBytes(&pixel, bytesPerRow: 4, from: MTLRegionMake2D(x, y, 1, 1), mipmapLevel: 0)
                return UInt8(pixel >> 24)
            }
            guard alpha(80, 15) == (lock ? 0 : 255), alpha(80, 84) == (lock ? 0 : 255),
                  alpha(5, 20) > 0, alpha(80, 50) > 0 else { return false }
            if lock && !(alpha(5, 20) < 255 && alpha(5, 20) > alpha(5, 95)) { return false }
        }
        return true
    }

    // A white source isolates the projected rim from actual desktop content.
    // At the old hard cut a single row could jump from black to half white.
    static func edgeProfile() -> Bool {
        let w = 640, h = 414
        var buffer: CVPixelBuffer?
        let attrs: [CFString: Any] = [kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:]]
        guard CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &buffer)
                == kCVReturnSuccess, let buffer, let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else { return false }
        guard CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else { return false }
        memset(CVPixelBufferGetBaseAddress(buffer), 255, CVPixelBufferGetBytesPerRow(buffer) * h)
        CVPixelBufferUnlockBaseAddress(buffer, [])
        let target = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        target.usage = .renderTarget
        target.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: target) else { return false }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        for locked in [false, true] {
            guard let renderer = DuoRenderer(lockScreen: locked) else { return false }
            renderer.pixelsPerMillimetre = Double(w) / 310
            renderer.cornerRadius = 2.2 * renderer.pixelsPerMillimetre
            if !locked { renderer.submit(frame: buffer) }
            for blur in [0.1, 0.65, 1.0] {
                for tilt in [2.0, 4, 8, 12, 18, 24, 33, 45, 60, 78, 85] {
                    guard let command = queue.makeCommandBuffer() else { return false }
                    renderer.params = DuoRenderParams(tilt: tilt * .pi / 180, blur: blur)
                    renderer.encode(into: pass, commandBuffer: command)
                    command.commit()
                    command.waitUntilCompleted()
                    guard command.status == .completed else { return false }
                    texture.getBytes(&pixels, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
                    func light(_ x: Int, _ y: Int) -> Int {
                        let i = 4 * (w * y + x)
                        return locked ? 255 - Int(pixels[i+3]) : Int(pixels[i])
                    }
                    let x = locked ? w / 8 : w / 2
                    let top = (1..<h).map { abs(light(x, $0) - light(x, $0 - 1)) }.max()!
                    let side = (1..<w / 6).map { abs(light($0, h / 2) - light($0 - 1, h / 2)) }.max()!
                    guard top <= 10, side <= 10, light(x, h - 1) >= 240,
                          tilt > 12 || light(x, 0) > 20 else {
                        print("FAIL rim", locked, blur, tilt, top, side, light(x, 0), light(x, h - 1))
                        return false
                    }
                }
            }
        }
        return true
    }

    @MainActor static func main() {
        guard DuoMotion.selfTest(), lockMask(), edgeProfile() else { exit(1) }
        print("PASS soft desktop and lock edges at 11 angles and 3 blur strengths")
        print("PASS clock and sign-in area transparent only on the lock surface")
        print("PASS native blur mask fades toward hinge and lock shader rejects desktop textures")
        print("PASS bidirectional hold, resume and clear at 30, 60 and 120 fps")
        print("Duo motion and Metal pipeline PASS")
        guard CommandLine.arguments.contains("--run") else { return }
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        application.finishLaunching()
        DuoController().runTest()
    }
}
