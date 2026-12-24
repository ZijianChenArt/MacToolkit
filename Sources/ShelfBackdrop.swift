import AppKit
import ScreenCaptureKit

/// Sample a narrow strip behind the body, away from the black menu bar and
/// the moving lower edge. The same strip is used with the drawer open or closed.
enum ShelfBackdrop {
    static func useLightMaterial(brightness: Double, wasLight: Bool) -> Bool {
        brightness > (wasLight ? 0.48 : 0.60)
    }

    @MainActor
    static func brightness(behind window: NSWindow, topInset: CGFloat) async throws -> Double? {
        guard CGPreflightScreenCaptureAccess(), let screen = window.screen,
              let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        else { return nil }
        let frame = window.frame
        let strip = CGRect(x: frame.minX + 42, y: frame.maxY - topInset - 36,
                           width: frame.width - 84, height: 32).intersection(screen.frame)
        guard !strip.isEmpty else { return nil }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard !Task.isCancelled,
              let display = content.displays.first(where: { $0.displayID == id }),
              let panel = content.windows.first(where: { $0.windowID == window.windowNumber }) else { return nil }
        let filter = SCContentFilter(display: display, excludingWindows: [panel])
        let config = SCStreamConfiguration()
        config.sourceRect = CGRect(x: strip.minX - screen.frame.minX, y: screen.frame.maxY - strip.maxY,
                                   width: strip.width, height: strip.height)
        config.width = 32
        config.height = 4
        config.scalesToFit = true
        config.preservesAspectRatio = false
        config.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        guard let context = CGContext(data: nil, width: 32, height: 4, bitsPerComponent: 8,
                                      bytesPerRow: 128, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixel = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: 32, height: 4))
        var sum = 0.0
        var alpha = 0.0
        for i in stride(from: 0, to: 32 * 4 * 4, by: 4) {
            sum += 0.2126 * Double(pixel[i]) + 0.7152 * Double(pixel[i+1]) + 0.0722 * Double(pixel[i+2])
            alpha += Double(pixel[i+3])
        }
        return alpha > 0 ? sum / alpha : nil
    }
}
