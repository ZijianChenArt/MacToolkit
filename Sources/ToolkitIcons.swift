import AppKit
import SwiftUI

@MainActor
enum ToolkitIcons {
    private static var cache: [String: NSImage] = [:]

    static func image(for pane: Pane, size: CGFloat, inset: CGFloat = 0) -> NSImage {
        let key = "\(pane.rawValue)_\(Int(size * 10))_\(Int(inset * 10))"
        if let cached = cache[key] { return cached }

        let scaleFactor = 2
        let px = max(16, Int(ceil(size)) * scaleFactor)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else {
            return NSImage(systemSymbolName: pane.symbol, accessibilityDescription: pane.title) ?? NSImage()
        }

        NSGraphicsContext.saveGraphicsState()
        let nsCtx = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current = nsCtx
        if let cg = nsCtx?.cgContext {
            let canvas = CGFloat(px)
            let s = canvas / 100.0
            let artInset = (inset / max(1, size)) * 100.0

            // Flip to intuitive top-down 100x100 artboard coordinates.
            cg.translateBy(x: 0, y: canvas)
            cg.scaleBy(x: s, y: -s)

            let box = CGRect(
                x: artInset,
                y: artInset,
                width: 100.0 - artInset * 2.0,
                height: 100.0 - artInset * 2.0
            )
            let radius = box.width * 0.28
            let squircle = CGPath(roundedRect: box, cornerWidth: radius, cornerHeight: radius, transform: nil)

            // 1. Rich top-to-bottom macOS 27 squircle gradient.
            let (topHex, bottomHex) = palette(for: pane)
            cg.saveGState()
            cg.addPath(squircle)
            cg.clip()
            let cs = srgbSpace
            if let grad = CGGradient(
                colorsSpace: cs,
                colors: [cgColor(topHex), cgColor(bottomHex)] as CFArray,
                locations: [0.0, 1.0]
            ) {
                cg.drawLinearGradient(
                    grad,
                    start: CGPoint(x: box.midX, y: box.minY),
                    end: CGPoint(x: box.midX, y: box.maxY),
                    options: []
                )
            }
            cg.restoreGState()

            // 2. Subtle specular inner glass rim along the perimeter.
            let rimWidth = max(1.8, (max(0.75, canvas * 0.022)) / s)
            let rimBox = box.insetBy(dx: rimWidth * 0.5, dy: rimWidth * 0.5)
            let rimRadius = max(2, radius - rimWidth * 0.5)
            let rimPath = CGPath(roundedRect: rimBox, cornerWidth: rimRadius, cornerHeight: rimRadius, transform: nil)
            cg.saveGState()
            cg.addPath(rimPath)
            cg.setLineWidth(rimWidth)
            cg.replacePathWithStrokedPath()
            cg.clip()
            if let rimGrad = CGGradient(
                colorsSpace: cs,
                colors: [
                    NSColor.white.withAlphaComponent(0.44).cgColor,
                    NSColor.white.withAlphaComponent(0.08).cgColor
                ] as CFArray,
                locations: [0.0, 1.0]
            ) {
                cg.drawLinearGradient(
                    rimGrad,
                    start: CGPoint(x: box.midX, y: box.minY),
                    end: CGPoint(x: box.midX, y: box.maxY),
                    options: []
                )
            }
            cg.restoreGState()

            // 3. Draw crisp custom white glyph inside an isolated transparency layer so
            //    .destinationOut cutouts never punch through the colored squircle.
            let glyphScale = box.width / 100.0
            cg.saveGState()
            cg.translateBy(x: box.minX, y: box.minY)
            cg.scaleBy(x: glyphScale, y: glyphScale)
            cg.beginTransparencyLayer(auxiliaryInfo: nil)
            cg.setShouldAntialias(true)
            cg.setAllowsAntialiasing(true)
            drawGlyph(for: pane, in: cg)
            cg.endTransparencyLayer()
            cg.restoreGState()
        }
        NSGraphicsContext.restoreGraphicsState()

        rep.size = NSSize(width: size, height: size)
        let img = NSImage(size: NSSize(width: size, height: size))
        img.addRepresentation(rep)
        img.isTemplate = false
        cache[key] = img
        return img
    }

    private static func palette(for pane: Pane) -> (UInt32, UInt32) {
        switch pane {
        case .permissions: return (0x369BFF, 0x1755D4)
        case .home:      return (0x969AA2, 0x787C84)
        case .shelf:     return (0x34CCE0, 0x129CB6)
        case .pin:       return (0xFFA32A, 0xEE6E0E)
        case .clipboard: return (0xBE58F8, 0x8C2EDB)
        case .scroll:    return (0x2C8FFF, 0x0066E6)
        case .keys:      return (0x6D6AF8, 0x4942DC)
        case .aiQuota:   return (0x22C58B, 0x0D9468)
        case .duo:       return (0x51BCFF, 0x3058CC)
        case .display:   return (0x41BBFD, 0x135AE8)
        case .voiceOrb:  return (0xFF5D8F, 0xE0245E)
        }
    }

    private static let srgbSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    private static func cgColor(_ hex: UInt32, alpha: CGFloat = 1.0) -> CGColor {
        let r = CGFloat((hex >> 16) & 0xFF) / 255.0
        let g = CGFloat((hex >> 8) & 0xFF) / 255.0
        let b = CGFloat(hex & 0xFF) / 255.0
        return CGColor(colorSpace: srgbSpace, components: [r, g, b, alpha]) ?? NSColor(calibratedRed: r, green: g, blue: b, alpha: alpha).cgColor
    }

    private static func drawGlyph(for pane: Pane, in cg: CGContext) {
        let white = NSColor.white.cgColor
        cg.setFillColor(white)
        cg.setStrokeColor(white)
        switch pane {
        case .permissions:
            cg.translateBy(x: 0, y: 100)
            cg.scaleBy(x: 1, y: -1)
            cg.setLineWidth(7)
            cg.setLineJoin(.round)
            cg.move(to: CGPoint(x: 50, y: 83))
            cg.addLine(to: CGPoint(x: 76, y: 72))
            cg.addLine(to: CGPoint(x: 76, y: 52))
            cg.addQuadCurve(to: CGPoint(x: 50, y: 17), control: CGPoint(x: 76, y: 30))
            cg.addQuadCurve(to: CGPoint(x: 24, y: 52), control: CGPoint(x: 24, y: 30))
            cg.addLine(to: CGPoint(x: 24, y: 72))
            cg.closePath()
            cg.strokePath()
            cg.setLineCap(.round)
            cg.move(to: CGPoint(x: 39, y: 51))
            cg.addLine(to: CGPoint(x: 47, y: 43))
            cg.addLine(to: CGPoint(x: 62, y: 60))
            cg.strokePath()
        case .home:      drawGeneralGear(in: cg)
        case .shelf:     drawShelfTray(in: cg)
        case .pin:       drawPinViewfinder(in: cg)
        case .clipboard: drawClipboard(in: cg)
        case .scroll:    drawAppleMouse(in: cg)
        case .keys:      drawKeyboard(in: cg)
        case .aiQuota:   drawQuotaGauge(in: cg)
        case .duo:
            cg.setLineWidth(6)
            cg.setLineJoin(.round)
            cg.setLineCap(.round)
            cg.addPath(CGPath(roundedRect: CGRect(x: 22, y: 27, width: 56, height: 39),
                              cornerWidth: 5, cornerHeight: 5, transform: nil))
            cg.strokePath()
            cg.move(to: CGPoint(x: 15, y: 72))
            cg.addLine(to: CGPoint(x: 85, y: 72))
            cg.strokePath()
            for (i, width) in [24, 31, 38].enumerated() {
                cg.setStrokeColor(NSColor.white.withAlphaComponent(0.35 + CGFloat(i) * 0.29).cgColor)
                cg.setLineWidth(3.5)
                cg.move(to: CGPoint(x: 50 - width / 2, y: 38 + 8*i))
                cg.addLine(to: CGPoint(x: 50 + width / 2, y: 38 + 8*i))
                cg.strokePath()
            }
        case .display:
            cg.setLineWidth(6)
            cg.setLineCap(.round)
            cg.addPath(CGPath(roundedRect: CGRect(x: 16, y: 22, width: 68, height: 45), cornerWidth: 6, cornerHeight: 6, transform: nil))
            cg.strokePath()
            cg.move(to: CGPoint(x: 50, y: 67))
            cg.addLine(to: CGPoint(x: 50, y: 79))
            cg.move(to: CGPoint(x: 35, y: 79))
            cg.addLine(to: CGPoint(x: 65, y: 79))
            cg.strokePath()
        case .voiceOrb:
            drawVoiceMic(in: cg)
        }
    }

    // 1:1 macOS System Settings precision gear: 18 rounded teeth, inner ring cutout, 3 radial spokes, hub.
    private static func drawGeneralGear(in cg: CGContext) {
        let cx: CGFloat = 50, cy: CGFloat = 50
        let teeth = 18
        let rOuter: CGFloat = 32.5
        let rBase: CGFloat = 26.8
        let rInner: CGFloat = 20.8
        let rHub: CGFloat = 6.2
        let rHole: CGFloat = 2.8

        // Outer toothed body
        let step = (2.0 * CGFloat.pi) / CGFloat(teeth)
        let toothHalf = step * 0.23
        let rootHalf = step * 0.27
        let gearPath = CGMutablePath()
        for i in 0..<teeth {
            let a = CGFloat(i) * step - CGFloat.pi / 2.0
            let p0 = CGPoint(x: cx + cos(a - rootHalf) * rBase, y: cy + sin(a - rootHalf) * rBase)
            let p1 = CGPoint(x: cx + cos(a - toothHalf) * rOuter, y: cy + sin(a - toothHalf) * rOuter)
            let p2 = CGPoint(x: cx + cos(a + toothHalf) * rOuter, y: cy + sin(a + toothHalf) * rOuter)
            let p3 = CGPoint(x: cx + cos(a + rootHalf) * rBase, y: cy + sin(a + rootHalf) * rBase)
            if i == 0 {
                gearPath.move(to: p0)
            } else {
                gearPath.addLine(to: p0)
            }
            gearPath.addLine(to: p1)
            gearPath.addLine(to: p2)
            gearPath.addLine(to: p3)
        }
        gearPath.closeSubpath()
        cg.saveGState()
        cg.addPath(gearPath)
        cg.fillPath()
        // Soften tooth tips subtly with a matching stroke
        cg.addPath(gearPath)
        cg.setLineJoin(.round)
        cg.setLineWidth(1.4)
        cg.strokePath()
        cg.restoreGState()

        // Inner circular cutout
        cg.saveGState()
        cg.setBlendMode(.destinationOut)
        cg.fillEllipse(in: CGRect(x: cx - rInner, y: cy - rInner, width: rInner * 2, height: rInner * 2))
        cg.restoreGState()

        // 3 radial spokes at -90°, 30°, 150°
        cg.saveGState()
        cg.setLineWidth(3.8)
        cg.setLineCap(.round)
        for deg in [-90.0, 30.0, 150.0] {
            let rad = CGFloat(deg) * .pi / 180.0
            cg.move(to: CGPoint(x: cx + cos(rad) * (rHub - 1.0), y: cy + sin(rad) * (rHub - 1.0)))
            cg.addLine(to: CGPoint(x: cx + cos(rad) * (rInner + 2.0), y: cy + sin(rad) * (rInner + 2.0)))
            cg.strokePath()
        }
        cg.restoreGState()

        // Central hub + hole cutout
        cg.fillEllipse(in: CGRect(x: cx - rHub, y: cy - rHub, width: rHub * 2, height: rHub * 2))
        cg.saveGState()
        cg.setBlendMode(.destinationOut)
        cg.fillEllipse(in: CGRect(x: cx - rHole, y: cy - rHole, width: rHole * 2, height: rHole * 2))
        cg.restoreGState()
    }

    // Symmetrical rounded open-top drop tray with crisp U-lip cutout and centered drop arrow.
    private static func drawShelfTray(in cg: CGContext) {
        // Tray body (x: 20...80, y: 48...73, r: 7)
        let trayRect = CGRect(x: 20, y: 48, width: 60, height: 25)
        let trayPath = CGPath(roundedRect: trayRect, cornerWidth: 7, cornerHeight: 7, transform: nil)
        cg.addPath(trayPath)
        cg.fillPath()

        // Angled upper side walls forming the open bin
        cg.saveGState()
        cg.setLineWidth(5.4)
        cg.setLineCap(.round)
        cg.setLineJoin(.round)
        cg.move(to: CGPoint(x: 26, y: 35))
        cg.addLine(to: CGPoint(x: 22.7, y: 52.5))
        cg.strokePath()
        cg.move(to: CGPoint(x: 74, y: 35))
        cg.addLine(to: CGPoint(x: 77.3, y: 52.5))
        cg.strokePath()
        cg.restoreGState()

        // Concave top-center U-lip cutout (x: 37...63, y: 46...58.5)
        cg.saveGState()
        cg.setBlendMode(.destinationOut)
        let lipRect = CGRect(x: 37, y: 41.5, width: 26, height: 17)
        let lipPath = CGPath(roundedRect: lipRect, cornerWidth: 7.5, cornerHeight: 7.5, transform: nil)
        cg.addPath(lipPath)
        cg.fillPath()
        cg.restoreGState()

        // Centered downward drop arrow (with subtle outline gap above tray cutout)
        cg.saveGState()
        cg.setBlendMode(.destinationOut)
        cg.setLineWidth(10.0)
        cg.setLineCap(.round)
        cg.setLineJoin(.round)
        cg.move(to: CGPoint(x: 50, y: 23))
        cg.addLine(to: CGPoint(x: 50, y: 49.5))
        cg.strokePath()
        cg.move(to: CGPoint(x: 39, y: 39.5))
        cg.addLine(to: CGPoint(x: 50, y: 50.5))
        cg.addLine(to: CGPoint(x: 61, y: 39.5))
        cg.strokePath()
        cg.restoreGState()

        cg.saveGState()
        cg.setLineWidth(5.4)
        cg.setLineCap(.round)
        cg.setLineJoin(.round)
        cg.move(to: CGPoint(x: 50, y: 23))
        cg.addLine(to: CGPoint(x: 50, y: 49.5))
        cg.strokePath()
        cg.move(to: CGPoint(x: 39, y: 39.5))
        cg.addLine(to: CGPoint(x: 50, y: 50.5))
        cg.addLine(to: CGPoint(x: 61, y: 39.5))
        cg.strokePath()
        cg.restoreGState()
    }

    // Symmetrical screenshot viewfinder corners + centered camera body with crisp lens cutout.
    private static func drawPinViewfinder(in cg: CGContext) {
        let minC: CGFloat = 21.5, maxC: CGFloat = 78.5
        let arm: CGFloat = 14.0
        let cr: CGFloat = 7.0

        cg.saveGState()
        cg.setLineWidth(5.0)
        cg.setLineCap(.round)
        cg.setLineJoin(.round)

        // Top-left
        cg.move(to: CGPoint(x: minC, y: minC + arm))
        cg.addArc(tangent1End: CGPoint(x: minC, y: minC), tangent2End: CGPoint(x: minC + arm, y: minC), radius: cr)
        cg.addLine(to: CGPoint(x: minC + arm, y: minC))
        cg.strokePath()

        // Top-right
        cg.move(to: CGPoint(x: maxC - arm, y: minC))
        cg.addArc(tangent1End: CGPoint(x: maxC, y: minC), tangent2End: CGPoint(x: maxC, y: minC + arm), radius: cr)
        cg.addLine(to: CGPoint(x: maxC, y: minC + arm))
        cg.strokePath()

        // Bottom-right
        cg.move(to: CGPoint(x: maxC, y: maxC - arm))
        cg.addArc(tangent1End: CGPoint(x: maxC, y: maxC), tangent2End: CGPoint(x: maxC - arm, y: maxC), radius: cr)
        cg.addLine(to: CGPoint(x: maxC - arm, y: maxC))
        cg.strokePath()

        // Bottom-left
        cg.move(to: CGPoint(x: minC + arm, y: maxC))
        cg.addArc(tangent1End: CGPoint(x: minC, y: maxC), tangent2End: CGPoint(x: minC, y: maxC - arm), radius: cr)
        cg.addLine(to: CGPoint(x: minC, y: maxC - arm))
        cg.strokePath()
        cg.restoreGState()

        // Camera body (x: 32...68, y: 38...65, r: 6)
        let bodyRect = CGRect(x: 32, y: 38.5, width: 36, height: 26.5)
        let bodyPath = CGPath(roundedRect: bodyRect, cornerWidth: 6.0, cornerHeight: 6.0, transform: nil)
        cg.addPath(bodyPath)
        cg.fillPath()

        // Trapezoid viewfinder bump (x: 42...58, y: 33.5...39.5)
        let bump = CGMutablePath()
        bump.move(to: CGPoint(x: 40.5, y: 39.5))
        bump.addLine(to: CGPoint(x: 43.2, y: 33.8))
        bump.addQuadCurve(to: CGPoint(x: 45.6, y: 32.8), control: CGPoint(x: 43.8, y: 32.8))
        bump.addLine(to: CGPoint(x: 54.4, y: 32.8))
        bump.addQuadCurve(to: CGPoint(x: 56.8, y: 33.8), control: CGPoint(x: 56.2, y: 32.8))
        bump.addLine(to: CGPoint(x: 59.5, y: 39.5))
        bump.closeSubpath()
        cg.addPath(bump)
        cg.fillPath()

        // Lens ring cutout + white lens core + small indicator dot
        cg.saveGState()
        cg.setBlendMode(.destinationOut)
        cg.fillEllipse(in: CGRect(x: 50 - 8.4, y: 51.75 - 8.4, width: 16.8, height: 16.8))
        cg.fillEllipse(in: CGRect(x: 61.0 - 1.8, y: 44.0 - 1.8, width: 3.6, height: 3.6))
        cg.restoreGState()

        cg.fillEllipse(in: CGRect(x: 50 - 4.6, y: 51.75 - 4.6, width: 9.2, height: 9.2))
    }

    // Symmetrical layered clipboard with top clip separated by a crisp cutout gap + 3 text lines.
    private static func drawClipboard(in cg: CGContext) {
        // Board (x: 27...73, y: 24...79, r: 7.5)
        let board = CGPath(roundedRect: CGRect(x: 27, y: 24.5, width: 46, height: 54.5), cornerWidth: 7.5, cornerHeight: 7.5, transform: nil)
        cg.addPath(board)
        cg.fillPath()

        // Crisp cutout halo around the top clip so the clip pops cleanly
        cg.saveGState()
        cg.setBlendMode(.destinationOut)
        let clipHalo = CGPath(roundedRect: CGRect(x: 35.4, y: 15.9, width: 29.2, height: 16.2), cornerWidth: 6.8, cornerHeight: 6.8, transform: nil)
        cg.addPath(clipHalo)
        cg.fillPath()
        cg.restoreGState()

        // Top rounded clip pill (x: 38...62, y: 18.5...29.5, r: 4.5)
        let clip = CGPath(roundedRect: CGRect(x: 38, y: 18.5, width: 24, height: 11.0), cornerWidth: 4.5, cornerHeight: 4.5, transform: nil)
        cg.addPath(clip)
        cg.fillPath()

        // 3 rounded horizontal line cutouts
        cg.saveGState()
        cg.setBlendMode(.destinationOut)
        let lines: [(CGFloat, CGFloat)] = [
            (43.5, 27.0),
            (54.5, 27.0),
            (65.5, 18.0)
        ]
        for (y, w) in lines {
            let linePath = CGPath(roundedRect: CGRect(x: 36.5, y: y - 2.1, width: w, height: 4.2), cornerWidth: 2.1, cornerHeight: 2.1, transform: nil)
            cg.addPath(linePath)
            cg.fillPath()
        }
        cg.restoreGState()
    }

    // Symmetrical Apple Mouse capsule with crisp cutout seam, upper crease, and pill wheel.
    private static func drawAppleMouse(in cg: CGContext) {
        let body = CGPath(roundedRect: CGRect(x: 32, y: 20, width: 36, height: 60), cornerWidth: 18, cornerHeight: 18, transform: nil)
        cg.addPath(body)
        cg.fillPath()

        cg.saveGState()
        cg.setBlendMode(.destinationOut)
        // Vertical top seam
        cg.fill(CGRect(x: 50 - 1.3, y: 19, width: 2.6, height: 26.5))
        // Horizontal upper crease
        cg.fill(CGRect(x: 31, y: 45 - 1.2, width: 38, height: 2.4))
        // Centered pill scroll wheel (slightly wider than seam so it reads crisply at 20pt)
        let wheelHalo = CGPath(roundedRect: CGRect(x: 46.8, y: 27.2, width: 6.4, height: 12.6), cornerWidth: 3.2, cornerHeight: 3.2, transform: nil)
        cg.addPath(wheelHalo)
        cg.fillPath()
        cg.restoreGState()
    }

    // Symmetrical Mac keyboard with 3 crisp cutout keycap rows.
    private static func drawKeyboard(in cg: CGContext) {
        let chassis = CGPath(roundedRect: CGRect(x: 19, y: 29, width: 62, height: 42), cornerWidth: 7.5, cornerHeight: 7.5, transform: nil)
        cg.addPath(chassis)
        cg.fillPath()

        cg.saveGState()
        cg.setBlendMode(.destinationOut)

        let keyH: CGFloat = 6.5
        let keyR: CGFloat = 2.0
        let leftX: CGFloat = 25.0
        let totalW: CGFloat = 50.0
        let gap: CGFloat = 2.8
        let count = 6
        let keyW = (totalW - gap * CGFloat(count - 1)) / CGFloat(count)

        // Row 1 & Row 2: 6 evenly spaced keys each
        for rowY in [CGFloat(36.0), CGFloat(46.75)] {
            for i in 0..<count {
                let x = leftX + CGFloat(i) * (keyW + gap)
                let keyPath = CGPath(roundedRect: CGRect(x: x, y: rowY, width: keyW, height: keyH), cornerWidth: keyR, cornerHeight: keyR, transform: nil)
                cg.addPath(keyPath)
                cg.fillPath()
            }
        }

        // Row 3: left modifier, centered spacebar, right modifier
        let r3Y: CGFloat = 57.5
        let r3Keys: [(CGFloat, CGFloat)] = [
            (25.0, 9.8),
            (38.0, 24.0),
            (65.2, 9.8)
        ]
        for (x, w) in r3Keys {
            let keyPath = CGPath(roundedRect: CGRect(x: x, y: r3Y, width: w, height: keyH), cornerWidth: keyR, cornerHeight: keyR, transform: nil)
            cg.addPath(keyPath)
            cg.fillPath()
        }

        cg.restoreGState()
    }

    // Minimalist rounded progress gauge matching macOS 27 squircle glyph weight.
    private static func drawQuotaGauge(in cg: CGContext) {
        let cx: CGFloat = 50, cy: CGFloat = 54
        let radius: CGFloat = 24.5
        let startA = CGFloat.pi * 0.80
        let endA = CGFloat.pi * 0.20

        cg.saveGState()
        cg.setLineWidth(7.2)
        cg.setLineCap(.round)
        cg.setAlpha(0.36)
        cg.addArc(center: CGPoint(x: cx, y: cy), radius: radius, startAngle: startA, endAngle: endA, clockwise: false)
        cg.strokePath()
        cg.restoreGState()

        cg.saveGState()
        cg.setLineWidth(7.2)
        cg.setLineCap(.round)
        let valueEnd = CGFloat.pi * 1.62
        cg.addArc(center: CGPoint(x: cx, y: cy), radius: radius, startAngle: startA, endAngle: valueEnd, clockwise: false)
        cg.strokePath()
        cg.restoreGState()

        cg.saveGState()
        cg.setLineWidth(5.4)
        cg.setLineCap(.round)
        cg.move(to: CGPoint(x: cx, y: cy))
        cg.addLine(to: CGPoint(x: cx + 10.5, y: cy - 11.5))
        cg.strokePath()
        cg.restoreGState()

        cg.fillEllipse(in: CGRect(x: cx - 5.2, y: cy - 5.2, width: 10.4, height: 10.4))
    }

    // Symmetrical microphone capsule + U-cradle + base stand for Voice Orb.
    private static func drawVoiceMic(in cg: CGContext) {
        let capsule = CGPath(roundedRect: CGRect(x: 40, y: 20, width: 20, height: 36), cornerWidth: 10, cornerHeight: 10, transform: nil)
        cg.addPath(capsule)
        cg.fillPath()

        cg.saveGState()
        cg.setLineWidth(5.8)
        cg.setLineCap(.round)
        cg.addArc(center: CGPoint(x: 50, y: 46), radius: 18, startAngle: 0, endAngle: .pi, clockwise: false)
        cg.strokePath()
        cg.move(to: CGPoint(x: 50, y: 64))
        cg.addLine(to: CGPoint(x: 50, y: 77))
        cg.strokePath()
        cg.move(to: CGPoint(x: 37, y: 77))
        cg.addLine(to: CGPoint(x: 63, y: 77))
        cg.strokePath()
        cg.restoreGState()
    }
}

struct ToolkitIconView: View {
    let pane: Pane
    var size: CGFloat = 22

    var body: some View {
        Image(nsImage: ToolkitIcons.image(for: pane, size: size))
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .shadow(color: pane.hue.opacity(0.18), radius: max(1, size * 0.07), y: max(0.5, size * 0.04))
            .shadow(color: .black.opacity(0.08), radius: max(0.5, size * 0.04), y: max(0.5, size * 0.02))
            .accessibilityHidden(true)
    }
}

/// Keep the hit area fixed while correcting visual weight at small symbol sizes.
struct CircleButtonSymbol: View {
    let name: String
    let diameter: CGFloat
    let pointSize: CGFloat

    private var opticalOffset: CGSize {
        switch name {
        case "square.and.arrow.down", "arrow.counterclockwise", "tray.and.arrow.down":
            CGSize(width: 0, height: -0.5)
        default: .zero
        }
    }

    var body: some View {
        Image(systemName: name)
            .symbolRenderingMode(.monochrome)
            .font(.system(size: pointSize, weight: .medium))
            .offset(opticalOffset)
            .frame(width: diameter, height: diameter, alignment: .center)
    }
}
