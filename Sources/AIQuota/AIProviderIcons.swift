import SwiftUI

struct AIProviderBadgeView: View {
    let provider: AIProviderID
    let size: CGFloat
    var cornerRadius: CGFloat? = nil
    var dimmed: Bool = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        let radius = cornerRadius ?? (size * 0.27)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let iconSize = size * (provider == .claude ? 0.68 : 0.78)

        if dimmed {
            AIProviderIconView(provider: provider, size: iconSize, color: .secondary)
                .frame(width: size, height: size)
                .background(Color.primary.opacity(dark ? 0.10 : 0.08), in: shape)
        } else {
            switch provider {
            case .codex:
                AIProviderIconView(provider: .codex, size: iconSize, color: Color(white: 0.09))
                    .frame(width: size, height: size)
                    .background(Color.white.opacity(0.98), in: shape)
                    .overlay(shape.strokeBorder(Color.black.opacity(0.12), lineWidth: 0.5))
            case .gemini:
                AIProviderIconView(provider: .gemini, size: iconSize, color: .white, multicolor: true)
                    .frame(width: size, height: size)
                    .background(Color.white.opacity(0.98), in: shape)
                    .overlay(shape.strokeBorder(Color.black.opacity(0.12), lineWidth: 0.5))
            case .antigravity:
                AIProviderIconView(provider: .antigravity, size: iconSize, color: .white, multicolor: true)
                    .frame(width: size, height: size)
                    .background(Color.white.opacity(0.98), in: shape)
                    .overlay(shape.strokeBorder(Color.black.opacity(0.12), lineWidth: 0.5))
            case .claude:
                AIProviderIconView(provider: .claude, size: iconSize, color: .white)
                    .frame(width: size, height: size)
                    .background(provider.badgeColor.gradient, in: shape)
            }
        }
    }
}

struct AIProviderIconView: View {
    let provider: AIProviderID
    let size: CGFloat
    var color: Color = .white
    var multicolor: Bool = false

    var body: some View {
        switch provider {
        case .codex:
            codexKnot
                .frame(width: size, height: size)
        case .claude:
            claudeSunburst
                .frame(width: size, height: size)
        case .antigravity:
            antigravityArch
                .frame(width: size, height: size)
        case .gemini:
            geminiSparkle
                .frame(width: size, height: size)
        }
    }

    // OpenAI / ChatGPT exact 6-fold open-hex interlocking blossom (zero inward crossings).
    private var codexKnot: some View {
        Canvas { ctx, sz in
            let s = min(sz.width, sz.height)
            let cx = sz.width / 2
            let cy = sz.height / 2
            let stroke = max(0.88, s * 0.064)
            // Exact collinear ribbon: rLobe == a so every lobe's outer wall aligns seamlessly
            // with the opposite side of the clean empty central hexagon.
            let a = s * 0.162               // inner hex apothem == lobe radius
            let yHex = a / 1.7320508        // inner hex vertex y = a / sqrt(3)
            let yc = -s * 0.258             // lobe arc center y (outer radius ≈ 0.42s)
            let k = a * 0.55228475          // cubic Bezier 90-degree arc handle

            var strand = Path()
            strand.move(to: CGPoint(x: a, y: yHex))
            strand.addLine(to: CGPoint(x: a, y: yc))
            strand.addCurve(
                to: CGPoint(x: 0, y: yc - a),
                control1: CGPoint(x: a, y: yc - k),
                control2: CGPoint(x: k, y: yc - a)
            )
            strand.addCurve(
                to: CGPoint(x: -a, y: yc),
                control1: CGPoint(x: -k, y: yc - a),
                control2: CGPoint(x: -a, y: yc - k)
            )
            strand.addLine(to: CGPoint(x: -a, y: -yHex))

            let style = StrokeStyle(lineWidth: stroke, lineCap: .round, lineJoin: .round)
            for i in 0..<6 {
                var sub = ctx
                sub.translateBy(x: cx, y: cy)
                sub.rotate(by: .degrees(Double(i) * 60.0))
                sub.stroke(strand, with: .color(color), style: style)
            }
        }
    }

    // Anthropic Claude 12-ray sunburst.
    private var claudeSunburst: some View {
        Canvas { ctx, sz in
            let s = min(sz.width, sz.height)
            let cx = sz.width / 2
            let cy = sz.height / 2
            let rayWidth = max(1.0, s * 0.105)

            for i in 0..<12 {
                let angle = Double(i) * (Double.pi / 6.0) + (i % 2 == 0 ? 0.0 : 0.04)
                let outerR = s * (i % 2 == 0 ? 0.45 : 0.36)
                let innerR = s * 0.10
                var ray = Path()
                ray.move(to: CGPoint(x: cx + CGFloat(cos(angle)) * innerR, y: cy + CGFloat(sin(angle)) * innerR))
                ray.addLine(to: CGPoint(x: cx + CGFloat(cos(angle)) * outerR, y: cy + CGFloat(sin(angle)) * outerR))
                ctx.stroke(ray, with: .color(color), style: StrokeStyle(lineWidth: rayWidth, lineCap: .round))
            }

            let hubR = s * 0.125
            ctx.fill(
                Path(ellipseIn: CGRect(x: cx - hubR, y: cy - hubR, width: hubR * 2, height: hubR * 2)),
                with: .color(color)
            )
        }
    }

    // Google Antigravity crossbar-free filled organic inverted-U ribbon arch with 4-color shading.
    private var antigravityArch: some View {
        Canvas { ctx, sz in
            let s = min(sz.width, sz.height)
            guard s > 0 else { return }
            let ox = (sz.width - s) / 2
            let oy = (sz.height - s) / 2
            func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: ox + s * x, y: oy + s * y) }

            var arch = Path()
            arch.move(to: pt(0.13, 0.86))
            // Left outer slope up to thick rounded dome peak.
            arch.addCurve(to: pt(0.50, 0.12), control1: pt(0.24, 0.70), control2: pt(0.32, 0.12))
            // Right outer slope down to flared right foot.
            arch.addCurve(to: pt(0.87, 0.86), control1: pt(0.68, 0.12), control2: pt(0.76, 0.70))
            // Soft rounded right toe tip.
            arch.addQuadCurve(to: pt(0.80, 0.87), control: pt(0.86, 0.90))
            // Inner right curve up to arch ceiling (generous dome thickness).
            arch.addCurve(to: pt(0.50, 0.58), control1: pt(0.70, 0.75), control2: pt(0.62, 0.58))
            // Inner left curve down to soft rounded left toe tip.
            arch.addCurve(to: pt(0.20, 0.87), control1: pt(0.38, 0.58), control2: pt(0.30, 0.75))
            arch.addQuadCurve(to: pt(0.13, 0.86), control: pt(0.14, 0.90))
            arch.closeSubpath()

            if multicolor {
                ctx.clip(to: arch)
                // Base Google Blue fills both lower legs cleanly.
                ctx.fill(arch, with: .color(Color(red: 0.26, green: 0.52, blue: 0.96)))

                let fullPath = Path(CGRect(x: ox, y: oy, width: s, height: s))
                // Green upper-left glow.
                ctx.fill(
                    fullPath,
                    with: .radialGradient(
                        Gradient(colors: [
                            Color(red: 0.20, green: 0.66, blue: 0.33),
                            Color(red: 0.20, green: 0.66, blue: 0.33).opacity(0.0)
                        ]),
                        center: pt(0.26, 0.38),
                        startRadius: 0,
                        endRadius: s * 0.42
                    )
                )
                // Yellow top dome glow.
                ctx.fill(
                    fullPath,
                    with: .radialGradient(
                        Gradient(colors: [
                            Color(red: 0.98, green: 0.74, blue: 0.02),
                            Color(red: 0.98, green: 0.74, blue: 0.02).opacity(0.0)
                        ]),
                        center: pt(0.45, 0.16),
                        startRadius: 0,
                        endRadius: s * 0.36
                    )
                )
                // Red / coral upper-right peak glow.
                ctx.fill(
                    fullPath,
                    with: .radialGradient(
                        Gradient(colors: [
                            Color(red: 0.92, green: 0.26, blue: 0.21),
                            Color(red: 0.92, green: 0.26, blue: 0.21).opacity(0.0)
                        ]),
                        center: pt(0.60, 0.22),
                        startRadius: 0,
                        endRadius: s * 0.34
                    )
                )
            } else {
                ctx.fill(arch, with: .color(color))
            }
        }
    }

    // Google Gemini 4-point concave diamond star with 4-color shading.
    private var geminiSparkle: some View {
        Canvas { ctx, sz in
            let s = min(sz.width, sz.height)
            guard s > 0 else { return }
            let ox = (sz.width - s) / 2
            let oy = (sz.height - s) / 2
            func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: ox + s * x, y: oy + s * y) }

            var star = Path()
            star.move(to: pt(0.50, 0.05))
            star.addQuadCurve(to: pt(0.95, 0.50), control: pt(0.555, 0.445))
            star.addQuadCurve(to: pt(0.50, 0.95), control: pt(0.555, 0.555))
            star.addQuadCurve(to: pt(0.05, 0.50), control: pt(0.445, 0.555))
            star.addQuadCurve(to: pt(0.50, 0.05), control: pt(0.445, 0.445))
            star.closeSubpath()

            if multicolor {
                ctx.clip(to: star)
                // Base Google Blue fills right tip and core.
                ctx.fill(star, with: .color(Color(red: 0.26, green: 0.52, blue: 0.96)))

                let fullPath = Path(CGRect(x: ox, y: oy, width: s, height: s))
                // Red top tip glow.
                ctx.fill(
                    fullPath,
                    with: .radialGradient(
                        Gradient(colors: [
                            Color(red: 0.92, green: 0.26, blue: 0.21),
                            Color(red: 0.92, green: 0.26, blue: 0.21).opacity(0.0)
                        ]),
                        center: pt(0.50, 0.08),
                        startRadius: 0,
                        endRadius: s * 0.52
                    )
                )
                // Yellow left tip glow.
                ctx.fill(
                    fullPath,
                    with: .radialGradient(
                        Gradient(colors: [
                            Color(red: 0.98, green: 0.74, blue: 0.02),
                            Color(red: 0.98, green: 0.74, blue: 0.02).opacity(0.0)
                        ]),
                        center: pt(0.08, 0.50),
                        startRadius: 0,
                        endRadius: s * 0.54
                    )
                )
                // Green bottom-left tip glow.
                ctx.fill(
                    fullPath,
                    with: .radialGradient(
                        Gradient(colors: [
                            Color(red: 0.20, green: 0.66, blue: 0.33),
                            Color(red: 0.20, green: 0.66, blue: 0.33).opacity(0.0)
                        ]),
                        center: pt(0.46, 0.92),
                        startRadius: 0,
                        endRadius: s * 0.50
                    )
                )
            } else {
                ctx.fill(star, with: .color(color))
            }
        }
    }
}
