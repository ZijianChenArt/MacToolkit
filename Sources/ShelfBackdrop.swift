import AppKit

/// Both displays use black over native glass, independent of the desktop.
@MainActor
enum ShelfBackdrop {
    // The last part of the animation and the resting badge use identical
    // opaque black, independent of window focus and the desktop.
    static let capsuleColor = NSColor.black.cgColor
    static let capsuleGlassOutset: CGFloat = 3

    private static let top: [(position: CGFloat, alpha: CGFloat)] = [
        (0, 0.72), (0.04, 0.88), (0.11, 0.99)
    ]
    // On the clipboard the original lens showed through from 40% down,
    // with no black overlay on the lower rim. Keep the title band dark.
    private static let fade: [(position: CGFloat, alpha: CGFloat)] = [
        (0.40, 0.938), (0.54, 0.917), (0.64, 0.873), (0.73, 0.78),
        (0.80, 0.67), (0.88, 0.42), (0.95, 0.14), (1, 0)
    ]

    static func locations(height: CGFloat, notchPlate: Bool = false) -> [NSNumber] {
        // A short file shelf needs more contrast behind its filenames.
        // Interpolate continuously as the user switches between the two tabs.
        let t = min(1, max(0, (height - 180) / 155))
        let span = (82.0 / 180.0) * (1 - t) + 0.60 * t
        var header = top.map { NSNumber(value: Double($0.position)) }
        // The lightweight notch omits the separate camera shade. Keep the
        // same black behind the header and search field on the shared plate.
        if notchPlate { header[2] = 0.25 }
        return header +
            fade.map { NSNumber(value: Double(1 - (1 - $0.position) * span / 0.60)) }
    }

    static func configure(_ layer: CAGradientLayer) {
        layer.startPoint = CGPoint(x: 0.5, y: 0)
        layer.endPoint = CGPoint(x: 0.5, y: 1)
        layer.colors = expandedColors
    }

    // The drag hint retains its own translucent glass treatment.
    private static let expandedColors = (top + fade).map { NSColor.black.withAlphaComponent($0.alpha).cgColor }
    // The lightweight tray omits the extra camera and shoulder glass layers.
    static let notchPlateColors = Array(repeating: capsuleColor, count: top.count) + Array(expandedColors.dropFirst(top.count))
    private static let compactAlphas: [CGFloat] = [0.53, 0.59, 0.64, 0.71, 0.69, 0.67, 0.64, 0.62, 0.56, 0.48, 0.42]

    static func externalColors(expansion: CGFloat) -> [CGColor] {
        if expansion >= 1 { return expandedColors }
        return zip(compactAlphas, expandedColors).map { start, end in
            NSColor.black.withAlphaComponent(start + (end.alpha - start) * expansion).cgColor
        }
    }

    static func configureCapsule(_ layer: CAGradientLayer, height: CGFloat) {
        layer.startPoint = CGPoint(x: 0.5, y: 1)
        layer.endPoint = CGPoint(x: 0.5, y: 0)
        layer.locations = locations(height: height)
        layer.colors = externalColors(expansion: 0)
    }
}
