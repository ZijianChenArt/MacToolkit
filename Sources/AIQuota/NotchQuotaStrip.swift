import SwiftUI

// Read the same travel as the contour. Reversing the shelf retraces the
// current pose, without starting timers or changing any measured value.
struct NotchIndicatorMotion {
    static let end: CGFloat = 0.51
    let opacity: CGFloat
    let scale: CGFloat
    let blur: CGFloat
    let y: CGFloat

    init(expansion: CGFloat, order: Int) {
        // The leading indicator returns first, followed by each platform.
        let start = max(0, 0.12 - CGFloat(order) * 0.022)
        let t = min(1, max(0, (expansion - start) / 0.39))
        let u = t * t * (3 - 2 * t)
        opacity = 1 - u
        scale = 1 - 0.32 * u
        blur = 2.3 * u
        y = 6 * u - 12 * u * (1 - u)
    }
}

private struct NotchIndicator: ViewModifier {
    let motion: NotchIndicatorMotion
    func body(content: Content) -> some View {
        content.scaleEffect(motion.scale)
            .blur(radius: motion.blur)
            .offset(y: motion.y)
            .opacity(motion.opacity)
    }
}

/// Collapsed notch, to the right of the camera. The external display keeps its numeric strip.
struct NotchQuotaStrip: View, Equatable {
    static let diameter: CGFloat = 24
    static let spacing: CGFloat = 6

    static func width(for count: Int) -> CGFloat {
        guard count > 0 else { return 0 }
        return CGFloat(count) * diameter + CGFloat(count - 1) * spacing
    }

    let snapshots: [AIQuotaSnapshot]
    let mode: NotchQuotaMode
    let lowThreshold: Int
    let height: CGFloat
    var expansion: CGFloat = 0

    var body: some View {
        let maxRing: CGFloat = height >= 34 ? 28 : Self.diameter
        let side = min(maxRing, max(0, height - (height >= 34 ? 10 : 4)))
        HStack(spacing: Self.spacing) {
            ForEach(snapshots.enumerated(), id: \.element.id) { index, snapshot in
                let gauge = snapshot.notchGauge(mode: mode)
                let order = 1 + 2 * index
                ZStack {
                    NotchQuotaRing(gauge: gauge, lowThreshold: lowThreshold)
                        .modifier(NotchIndicator(motion: .init(expansion: expansion, order: order + 1)))
                    AIProviderBadgeView(provider: snapshot.provider, size: side * 0.565, dimmed: gauge == .unavailable)
                        .modifier(NotchIndicator(motion: .init(expansion: expansion, order: order)))
                }
                .frame(width: side, height: side)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(snapshot.provider.displayName)
                .accessibilityValue(snapshot.summaryLine)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct NotchQuotaRing: View {
    let gauge: NotchQuotaGauge
    let lowThreshold: Int

    // Leave drawing room for the exhausted marker outside the ring's stroke.
    private let margin: CGFloat = 2

    var body: some View {
        Canvas { context, size in
            let side = min(size.width, size.height) - 2 * margin
            guard side > 0 else { return }
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let width = side * 0.075
            let radius = (side - width) / 2
            let circle = Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius,
                                                width: 2 * radius, height: 2 * radius))
            let style = StrokeStyle(lineWidth: width, lineCap: .round)
            let rail = Color(red: 0.255, green: 0.255, blue: 0.278)
            let low = Color(red: 1, green: 0.40, blue: 0.365)
            let normal = Color(white: 0.95)

            func arc(_ start: Double, _ sweep: Double) -> Path {
                if abs(sweep) == 360 { return circle }
                var path = Path()
                path.addArc(center: center, radius: radius, startAngle: .degrees(start),
                            endAngle: .degrees(start + sweep), clockwise: sweep < 0)
                return path
            }

            func exhausted(at degrees: Double) {
                let angle = degrees * .pi / 180
                let p = CGPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
                let half = width * 0.78
                var mark = Path()
                for sign: CGFloat in [-1, 1] {
                    mark.move(to: CGPoint(x: p.x - half, y: p.y + sign * half))
                    mark.addLine(to: CGPoint(x: p.x + half, y: p.y - sign * half))
                }
                context.stroke(mark, with: .color(.black), style: StrokeStyle(lineWidth: 2 * width, lineCap: .round))
                context.stroke(mark, with: .color(low), style: StrokeStyle(lineWidth: width * 0.72, lineCap: .round))
            }

            func draw(_ window: AIQuotaWindow, from start: Double, sweep: Double) {
                let fraction = min(1, max(0, window.remainingFraction))
                context.stroke(arc(start, sweep), with: .color(rail), style: style)
                guard fraction > 0 else {
                    exhausted(at: abs(sweep) == 360 ? start : start + sweep / 2)
                    return
                }
                let isLow = AIQuotaLevel.classify(fraction: fraction, lowThresholdPercent: lowThreshold) == .low
                // Account for round end caps. Keep a dot visible for a nonzero remainder.
                let caps = 2 * asin(width / (2 * radius)) * 180 / .pi
                let length = abs(sweep) + (abs(sweep) == 360 ? 0 : caps)
                let amount = fraction == 1 ? abs(sweep) : max(0.1, length * fraction - caps)
                let progress = arc(start, sweep < 0 ? -amount : amount)
                context.stroke(progress, with: .color(isLow ? low : normal), style: style)
            }

            switch gauge {
            case .unavailable:
                let dots = StrokeStyle(lineWidth: width, lineCap: .round, dash: [width * 0.42, width * 2.5])
                context.stroke(circle, with: .color(rail), style: dots)
            case .single(let window):
                draw(window, from: -90, sweep: 360)
            case .selected(let window):
                // For a chosen period of a pair the gap identifies top vs bottom.
                draw(window, from: window.period == .weekly ? 102 : -78, sweep: 336)
            case .combined(let fiveHour, let weekly):
                // The two tracks run left to right with independent 0–100% scales.
                draw(fiveHour, from: -140, sweep: 100)
                draw(weekly, from: 190, sweep: -200)
            }
        }
        .padding(-margin)
    }
}
