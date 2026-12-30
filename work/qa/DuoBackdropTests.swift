import AppKit
import MetalKit
import ScreenCaptureKit

/// Opt-in, unlocked desktop only. Measure the actual compositor output over
/// our small striped window. No image is written to disk.
private final class DuoTestStripes: NSView {
    var blue = false
    override func draw(_ dirtyRect: NSRect) {
        for x in stride(from: 0, to: Int(bounds.width), by: 4) {
            let green: CGFloat = x % 8 == 0 ? 0.1 : 0.82
            NSColor(srgbRed: blue ? 0.15 : 0.92, green: green, blue: blue ? 0.92 : 0.15, alpha: 1).setFill()
            NSRect(x: CGFloat(x), y: 0, width: 4, height: bounds.height).fill()
        }
    }
}

@main private struct DuoBackdropTest {
    private struct Sample {
        let contrast: Int
        let redMinusBlue: Int
    }

    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        Task {
            do {
                guard try await run() else { print("FAIL backdrop, window visibility or test prerequisites"); exit(1) }
                print("PASS live background, gradient, release, clock and login apertures")
                exit(0)
            } catch {
                print("FAIL", error)
                exit(1)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { exit(2) }
        app.run()
    }

    @MainActor private static func run() async throws -> Bool {
        guard CGPreflightScreenCaptureAccess(), !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
              let first = NSScreen.screens.first, let screen = NSScreen.screens.first(where: { s in
                  guard let id = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32 else { return false }
                  return CGDisplayIsBuiltin(id) != 0 && CGDisplayIsAsleep(id) == 0 && CGDisplayIsInMirrorSet(id) == 0
              }), let renderer = DuoRenderer(lockScreen: true) else { return false }
        let box = NSRect(x: screen.frame.maxX - 352, y: screen.frame.maxY - 285, width: 320, height: 200)
        let rect = CGRect(x: box.minX, y: first.frame.maxY - box.maxY, width: 320, height: 200)
        let background = NSPanel(contentRect: box, styleMask: [.nonactivatingPanel, .borderless],
                                 backing: .buffered, defer: false)
        let window = DuoLockPanel(contentRect: box, styleMask: [.nonactivatingPanel, .borderless],
                                  backing: .buffered, defer: false)
        for panel in [background, window] {
            panel.ignoresMouseEvents = true
            panel.hasShadow = false
            panel.hidesOnDeactivate = false
        }
        background.level = .floating
        let stripes = DuoTestStripes(frame: NSRect(origin: .zero, size: box.size))
        background.contentView = stripes
        background.orderFrontRegardless()
        window.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        window.isOpaque = false
        window.backgroundColor = .clear
        let root = NSView(frame: stripes.bounds)
        root.wantsLayer = true
        let frost = DuoLockFrost(frame: root.bounds)
        root.addSubview(frost)
        let front = MTKView(frame: root.bounds, device: renderer.device)
        front.isPaused = true
        front.layer?.isOpaque = false
        front.clearColor = MTLClearColorMake(0, 0, 0, 0)
        front.delegate = renderer
        root.addSubview(front)
        window.contentView = root
        window.orderFrontRegardless()
        defer { window.orderOut(nil); background.orderOut(nil) }

        // Separate the background material from the projected shadow. The last
        // sample runs both passes to catch darkening over either protected area.
        for (index, tilt) in [0.0, 0.85, 0.85, 0.15, 0.60].enumerated() {
            stripes.blue = index >= 2
            stripes.needsDisplay = true
            frost.update(tilt: tilt, blur: 0.65)
            renderer.params.tilt = index == 4 ? tilt : 0
            front.draw()
            try await Task.sleep(for: .milliseconds(180))
            let session = CGSessionCopyCurrentDictionary() as? [String: Any]
            guard session?[kCGSessionOnConsoleKey as String] as? Bool == true,
                  session?["CGSSessionScreenIsLocked"] as? Bool != true,
                  background.occlusionState.contains(.visible), background.frame == box else { return false }
            let image = try await SCScreenshotManager.captureImage(in: rect)
            guard let ctx = CGContext(data: nil, width: 320, height: 200, bitsPerComponent: 8,
                                      bytesPerRow: 320 * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                  let bytes = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return false }
            ctx.draw(image, in: CGRect(origin: .zero, size: box.size))
            func sample(_ x: Int, _ y: Int) -> Sample {
                let offsets = (x - 12..<x + 12).map { (320 * y + $0) * 4 }
                let greens = offsets.map { Int(bytes[$0 + 1]) }
                let color = offsets.reduce(0) { $0 + Int(bytes[$1]) - Int(bytes[$1 + 2]) } / offsets.count
                return Sample(contrast: greens.max()! - greens.min()!, redMinusBlue: color)
            }
            let top = sample(32, 32), middle = sample(32, 104), hinge = sample(32, 187)
            let clock = sample(160, 28), login = sample(160, 161)
            print(index, "top/middle/hinge", top.contrast, middle.contrast, hinge.contrast,
                  "clock/login", clock.contrast, login.contrast, "red-blue", top.redMinusBlue)
            guard clock.contrast > 152, login.contrast > 152 else { return false }
            switch index {
            case 0: guard top.contrast > 152 else { return false }
            case 1, 2:
                guard top.contrast < middle.contrast, middle.contrast < hinge.contrast,
                      top.contrast < 82, hinge.contrast > 110,
                      (index == 1 ? top.redMinusBlue : -top.redMinusBlue) > 24 else { return false }
            case 3: guard top.contrast > 85, hinge.contrast > 150 else { return false }
            default: guard top.contrast < 42, hinge.contrast > 110 else { return false }
            }
        }
        return true
    }
}
