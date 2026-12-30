import AppKit

// Space placement based on SkyLightWindow by Lakr Aream (MIT).
// Adapted from Foldglass. See Resources/Duo-LICENSE.txt.
@MainActor final class DuoLockSpace {
    private typealias Connection = @convention(c) () -> Int32
    private typealias Create = @convention(c) (Int32, Int32, Int32) -> Int32
    private typealias Level = @convention(c) (Int32, Int32, Int32) -> Int32
    private typealias Show = @convention(c) (Int32, CFArray) -> Void
    private typealias Move = @convention(c) (Int32, Int32, CFArray, Int32) -> Void
    private typealias Destroy = @convention(c) (Int32, Int32) -> Void

    private let handle: UnsafeMutableRawPointer
    private let connection: Int32
    private let space: Int32
    private let move: Move
    private let destroy: Destroy

    init?() {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight", RTLD_NOW) else {
            return nil
        }
        var initialized = false
        defer { if !initialized { dlclose(handle) } }
        func symbol<T>(_ name: String, as type: T.Type) -> T? {
            guard let pointer = dlsym(handle, name) else { return nil }
            return unsafeBitCast(pointer, to: T.self)
        }
        guard let getConnection = symbol("SLSMainConnectionID", as: Connection.self) else { return nil }
        guard let create = symbol("SLSSpaceCreate", as: Create.self) else { return nil }
        guard let setLevel = symbol("SLSSpaceSetAbsoluteLevel", as: Level.self) else { return nil }
        guard let show = symbol("SLSShowSpaces", as: Show.self) else { return nil }
        guard let move = symbol("SLSSpaceAddWindowsAndRemoveFromSpaces", as: Move.self) else { return nil }
        guard let destroy = symbol("SLSSpaceDestroy", as: Destroy.self) else { return nil }
        let connection = getConnection()
        guard connection != 0 else { return nil }
        let space = create(connection, 1, 0)
        guard space != 0 else { return nil }
        // Notification Center's lock-screen space level sits above the lock surface.
        let result = setLevel(connection, space, 400)
        guard result == 0 else {
            destroy(connection, space)
            return nil
        }
        show(connection, [space] as CFArray)
        self.handle = handle
        self.connection = connection
        self.space = space
        self.move = move
        self.destroy = destroy
        initialized = true
    }

    func attach(_ window: DuoLockPanel) {
        move(connection, space, [window.windowNumber] as CFArray, 7)
    }

    deinit { destroy(connection, space); dlclose(handle) }
}

@MainActor final class DuoLockPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// WindowServer blurs the actual moving background. This mask contains only
/// alpha values, never pixels from the desktop, wallpaper or login window.
@MainActor final class DuoLockFrost: NSVisualEffectView {
    private var lastAmount = -1
    private let gradient = CALayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        blendingMode = .behindWindow
        material = .underWindowBackground
        appearance = NSAppearance(named: .darkAqua)
        state = .active
        isHidden = true
    }

    required init?(coder: NSCoder) { nil }

    func update(tilt: Double, blur: Double) {
        let amount = Int((sin(tilt) * blur * 1024).rounded())
        guard amount != lastAmount else { return }
        lastAmount = amount
        guard amount > 0, !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
              let mask = Self.mask(strength: Double(amount) / 1024) else {
            isHidden = true
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = bounds
        gradient.contents = mask
        layer?.mask = gradient
        CATransaction.commit()
        isHidden = false
    }

    // Sample a smooth low-resolution field, then let the compositor scale it.
    // Keep the hinge, clock and authentication controls unobstructed. Match
    // the apertures in DuoShader.lockFragment, with y measured from the top.
    static func mask(strength: Double) -> CGImage? {
        let width = 160, height = 100
        func smooth(_ a: Double, _ b: Double, _ x: Double) -> Double {
            let t = min(1, max(0, (x - a) / (b - a)))
            return t * t * (3 - 2 * t)
        }
        let sides = (0..<width).map { x in
            smooth(0.14, 0.34, abs((Double(x) + 0.5) / Double(width) - 0.5))
        }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for row in 0..<height {
            let y = (Double(row) + 0.5) / Double(height)
            let middle = smooth(0.29, 0.49, y) * (1 - smooth(0.53, 0.70, y))
            let gap = strength * (1 - y)
            let opacity = 0.96 * (1 - exp(-6.5 * gap)) * smooth(0, 0.12, strength)
            for x in 0..<width {
                let coverage = middle + (1 - middle) * sides[x]
                pixels[(row * width + x) * 4 + 3] = UInt8(255 * opacity * coverage)
            }
        }
        guard let data = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
