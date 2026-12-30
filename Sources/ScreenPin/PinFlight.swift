import AppKit
import QuartzCore

// Composite only the image planes for the duration of the flight. Moving the
// original panels would relayout every SwiftUI toolbar on every display tick.
@MainActor
final class PinFlight {
    private final class Plane: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
        override func constrainFrameRect(_ rect: NSRect, to screen: NSScreen?) -> NSRect { rect }
    }

    private var panels: [Plane] = []
    private var completion: (() -> Void)?
    private var deadline: DispatchWorkItem?
    var running: Bool { completion != nil }

    func finish() {
        deadline?.cancel()
        deadline = nil
        let done = completion
        completion = nil
        done?()
        panels.forEach { $0.orderOut(nil); $0.contentView = nil }
        panels.removeAll()
    }

    // t=0 is the real desktop pose, t=1 is the camera / external capsule.
    // The horizontal component settles first so the last part travels upwards.
    static func sample(_ t: CGFloat, from p: CGPoint, to q: CGPoint, width: CGFloat) -> (CGPoint, CGFloat, Float) {
        let u = t * t * (3 - 2 * t)
        let x = u * (1 + 0.64 * (1 - u))
        let y = u * (0.74 + 0.26 * u)
        let minScale = min(0.28, 14 / max(1, width))
        let size = 1 - (1 - minScale) * u
        return (CGPoint(x: p.x+(q.x-p.x)*x, y: p.y+(q.y-p.y)*y), size, Float(min(1, (1-u)*12)))
    }

    func play(_ windows: [PinWindow], folding: Bool, completion done: @escaping () -> Void) {
        finish()
        guard !windows.isEmpty else { done(); return }
        let reduced = GlassAppearance.shared.reduceMotion
        let duration: Double = reduced ? 0.12 : (folding ? 0.44 : 0.51)
        let spread: Double = reduced ? 0 : min(0.135, Double(windows.count-1) * 0.046)
        var motions = [(CALayer, CAAnimationGroup, Double)]()
        var hosts = [UInt32: CALayer]()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, win) in windows.enumerated() {
            if folding { win.endMarkup() }
            guard let screen = win.screen ?? NSScreen.screens.first(where: { $0.frame.contains(win.frame.origin) }) ?? NSScreen.main else { continue }
            let display = screen.materialDisplayID
            if hosts[display] == nil {
                let panel = Plane(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
                panel.level = .statusBar
                panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
                panel.isOpaque = false
                panel.backgroundColor = .clear
                panel.ignoresMouseEvents = true
                panel.hasShadow = false
                panel.hidesOnDeactivate = false
                panel.animationBehavior = .none
                panel.isReleasedWhenClosed = false
                let view = NSView(frame: CGRect(origin: .zero, size: screen.frame.size))
                let layer = CALayer()
                layer.isGeometryFlipped = false
                view.layer = layer
                view.wantsLayer = true
                panel.contentView = view
                panel.setFrame(screen.frame, display: false)
                panels.append(panel)
                hosts[display] = layer
            }
            let anchor = ShelfAnchor(screen)
            let home = CGPoint(x: win.frame.midX - screen.frame.minX, y: win.frame.midY - screen.frame.minY)
            let end = CGPoint(x: anchor.center - screen.frame.minX,
                              y: anchor.panelTop - screen.frame.minY - (anchor.hasNotch ? anchor.cameraHeight/2 : ShelfLayout.badgeHeight/2))
            let sprite = CALayer()
            sprite.contents = win.exportSnapshot()?.image.layerContents(forContentsScale: screen.backingScaleFactor)
            sprite.contentsGravity = .resizeAspect
            sprite.contentsScale = screen.backingScaleFactor
            sprite.bounds = CGRect(origin: .zero, size: win.frame.size)
            sprite.cornerRadius = min(14, max(6, min(win.frame.width, win.frame.height)*0.16))
            sprite.cornerCurve = .continuous
            sprite.masksToBounds = true
            sprite.borderWidth = 0.75
            sprite.borderColor = NSColor.white.withAlphaComponent(0.27).cgColor
            sprite.position = home
            sprite.opacity = folding ? 0 : Float(win.alphaValue)
            hosts[display]?.addSublayer(sprite)
            let path = CAKeyframeAnimation(keyPath: "position")
            let scale = CAKeyframeAnimation(keyPath: "transform.scale")
            let alpha = CAKeyframeAnimation(keyPath: "opacity")
            let poses = (0...60).map { step -> (CGPoint, CGFloat, Float) in
                let t = CGFloat(folding ? step : 60-step)/60
                if reduced { return (home, 1, Float(1-t)) }
                return Self.sample(t, from: home, to: end, width: max(win.frame.width, win.frame.height))
            }
            path.values = poses.map { NSValue(point: $0.0) }
            scale.values = poses.map { $0.1 }
            alpha.values = poses.map { $0.2 * Float(win.alphaValue) }
            for a in [path, scale, alpha] { a.duration = duration }
            let motion = CAAnimationGroup()
            motion.animations = [path, scale, alpha]
            motion.duration = duration
            let index = folding ? i : windows.count-1-i
            motion.fillMode = .backwards
            motions.append((sprite, motion, spread * Double(index)/Double(max(1, windows.count-1))))
        }
        // Waiting until all images have their backing stores keeps the first
        // image from jumping ahead when a later one takes longer to decode.
        let time = CACurrentMediaTime()
        for (sprite, motion, offset) in motions {
            motion.beginTime = time + offset
            sprite.add(motion, forKey: "materialFlight")
        }
        panels.forEach { $0.orderFrontRegardless() }
        if folding { windows.forEach { $0.orderOut(nil) } }
        CATransaction.commit()
        completion = done
        let work = DispatchWorkItem { [weak self] in self?.finish() }
        deadline = work
        DispatchQueue.main.asyncAfter(deadline: .now()+duration+spread, execute: work)
    }
}
