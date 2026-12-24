import SwiftUI

struct AIProviderIconView: View {
    let provider: AIProviderID
    let size: CGFloat
    var color: Color = .white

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

    // OpenAI / Codex interlocking hexagonal knot.
    private var codexKnot: some View {
        Canvas { ctx, sz in
            let s = min(sz.width, sz.height)
            let cx = sz.width / 2
            let cy = sz.height / 2
            let stroke = max(1.0, s * 0.092)
            let petalW = s * 0.34
            let petalH = s * 0.44
            let offsetX = s * 0.085
            let offsetY = -s * 0.165
            let corner = petalW * 0.48
            let petalRect = CGRect(x: offsetX - petalW / 2, y: offsetY - petalH / 2, width: petalW, height: petalH)
            let petalPath = Path(roundedRect: petalRect, cornerRadius: corner)

            for i in 0..<6 {
                var sub = ctx
                sub.translateBy(x: cx, y: cy)
                sub.rotate(by: .degrees(Double(i) * 60.0))
                sub.stroke(petalPath, with: .color(color), lineWidth: stroke)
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

    // Antigravity stylized curved delta arch prism.
    private var antigravityArch: some View {
        Canvas { ctx, sz in
            let s = min(sz.width, sz.height)
            let ox = (sz.width - s) / 2
            let oy = (sz.height - s) / 2

            var arch = Path()
            arch.move(to: CGPoint(x: ox + s * 0.16, y: oy + s * 0.85))
            arch.addCurve(
                to: CGPoint(x: ox + s * 0.50, y: oy + s * 0.14),
                control1: CGPoint(x: ox + s * 0.25, y: oy + s * 0.48),
                control2: CGPoint(x: ox + s * 0.39, y: oy + s * 0.14)
            )
            arch.addCurve(
                to: CGPoint(x: ox + s * 0.84, y: oy + s * 0.85),
                control1: CGPoint(x: ox + s * 0.61, y: oy + s * 0.14),
                control2: CGPoint(x: ox + s * 0.75, y: oy + s * 0.48)
            )
            ctx.stroke(
                arch,
                with: .color(color),
                style: StrokeStyle(lineWidth: max(1.35, s * 0.155), lineCap: .round, lineJoin: .round)
            )

            var inner = Path()
            inner.move(to: CGPoint(x: ox + s * 0.27, y: oy + s * 0.64))
            inner.addQuadCurve(
                to: CGPoint(x: ox + s * 0.73, y: oy + s * 0.64),
                control: CGPoint(x: ox + s * 0.50, y: oy + s * 0.53)
            )
            ctx.stroke(
                inner,
                with: .color(color),
                style: StrokeStyle(lineWidth: max(1.0, s * 0.095), lineCap: .round)
            )
        }
    }

    // Google Gemini 4-point concave diamond star.
    private var geminiSparkle: some View {
        Path { p in
            let w = size
            let h = size
            let mid = CGPoint(x: w * 0.50, y: h * 0.50)
            p.move(to: CGPoint(x: w * 0.50, y: h * 0.04))
            p.addQuadCurve(to: CGPoint(x: w * 0.96, y: h * 0.50), control: mid)
            p.addQuadCurve(to: CGPoint(x: w * 0.50, y: h * 0.96), control: mid)
            p.addQuadCurve(to: CGPoint(x: w * 0.04, y: h * 0.50), control: mid)
            p.addQuadCurve(to: CGPoint(x: w * 0.50, y: h * 0.04), control: mid)
            p.closeSubpath()
        }
        .fill(color)
    }
}
