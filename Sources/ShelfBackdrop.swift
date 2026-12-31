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
    // Preserve the native optical edges and leave the lower rim unshaded.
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

    // The tray grows upwards from a fixed optical edge. A taller list or
    // drawer adds solid black area instead of stretching the glass band.
    static let fadeDepth: CGFloat = 80
    private static let panelStops: [(position: Double, alpha: CGFloat)] = [
        (0, 1), (0.20, 0.98), (0.38, 0.94), (0.53, 0.90), (0.66, 0.82),
        (0.80, 0.55), (0.91, 0.22), (0.97, 0.05), (1, 0)
    ]
    static let panelLocations = panelStops.map { NSNumber(value: $0.position) }
    static let panelColors = panelStops.map { NSColor.black.withAlphaComponent($0.alpha).cgColor }

    static func fadeStart(height: CGFloat) -> CGFloat {
        1 - min(0.5, fadeDepth / max(1, height))
    }

    static func configure(_ layer: CAGradientLayer) {
        layer.locations = panelLocations
        layer.colors = panelColors
        layer.startPoint = CGPoint(x: 0.5, y: 0.5)
        layer.endPoint = CGPoint(x: 0.5, y: 1)
    }

    // The drag hint retains its own translucent glass treatment.
    private static let expandedColors = (top + fade).map { NSColor.black.withAlphaComponent($0.alpha).cgColor }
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
