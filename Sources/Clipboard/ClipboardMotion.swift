import SwiftUI

enum TrayEntrance {
    // Nested opacity multiplies. Let labels and their enclosing surfaces
    // start together, with the moving tray mask deciding what is visible.
    // Each part still settles at its own original end, with zero final slope.
    static func textFade(_ phase: CGFloat, end: CGFloat) -> CGFloat {
        let t = min(1, max(0, phase / end))
        return t * (2 - t)
    }

    static func fade(_ phase: CGFloat, start: CGFloat, duration: CGFloat) -> CGFloat {
        let first = max(0.06, start - 0.0675)
        let end = start + duration
        if phase >= end { return 1 }
        if phase <= first { return 0 }
        let t = (phase - first) / (end - first)
        return t * t * (3 - 2 * t)
    }

    // Keep the settling travel in points. Once the spring has 16% left,
    // only the short reference movement remains. The extra distance of a
    // wider tray or a lower row eases to zero with a matching slope there.
    static func remaining(_ fraction: CGFloat, distance: CGFloat, reference: CGFloat) -> CGFloat {
        guard distance > reference else { return fraction * distance }
        let extra = max(0, (abs(fraction) - 0.16) / 0.84)
        let travel = (distance - reference) * extra * extra * (2 - extra)
        return fraction * reference + (fraction < 0 ? -travel : travel)
    }
}

// Only these modifiers observe the display-link updates. The clipboard store,
// filtering, selection, and scroll position do not participate in the animation.
@MainActor
final class ClipboardMotion: ObservableObject {
    struct Offsets: Equatable {
        var search: CGFloat = 0
        var rows: CGFloat = 0
        var footer: CGFloat = 0
        var searchOpacity: CGFloat = 1
        var rowsOpacity: CGFloat = 1
        var footerOpacity: CGFloat = 1
        var phase: CGFloat = 1
        var weight: CGFloat = 0
        var retreat: CGFloat = 0
        var lightweight = false

        // Spend the opening gaps on taller backings. The upper edge follows
        // the existing rise, while the lower edge catches up a little later
        // on each visible row. A reversal releases the stretch with weight.
        func cardStretch(_ index: Int) -> CGFloat {
            guard weight > 0, (0..<4).contains(index) else { return 0 }
            let row = CGFloat(index)
            let remaining = min(1, max(0, (0.51 + 0.025 * row - phase) / 0.23))
            return (3 + 7 * row) * weight * remaining * remaining * (3 - 2 * remaining)
        }
    }

    @Published private(set) var offsets = Offsets()

    func update(_ next: Offsets) {
        if offsets != next { offsets = next }
    }
}

// Offsets are sampled from the shelf display link. A view that is inserted
// mid-flight joins the current frame without starting a separate animation.
enum ClipboardPart {
    case header(Int), headerSymbol(Int), headerTitle(Int)
    case field, magnifier, query, clear, filter(Int), filterTitle(Int)
    case card(Int), thumbnail(Int), pin(Int), title(Int), source(Int), time(Int)
    case fileTile(Int), fileTool(Int)
    case action(Int, Int), hint, shortcut(Int, text: Bool = true), quota, quotaValue(Int, Int)
    case quotaCard(Int, standalone: Bool), quotaControls(standalone: Bool)

    struct Sample: Equatable {
        var y: CGFloat = 0
        var opacity: CGFloat = 1
        var scale: CGFloat = 1
        var blur: CGFloat = 0

        // A label already inherits the focus of its enclosing surface.
        // Skip the extra offscreen pass at the faint ends of its own fade.
        var visibleBlur: CGFloat { opacity > 0.20 && blur >= 0.75 ? blur : 0 }

        // A defocused label has less contrast. Fade it in over the same
        // interval when there is no blur pass, including on reversal.
        var withoutBlur: Sample {
            guard blur > 0 else { return self }
            return Sample(y: y, opacity: opacity / (1 + 0.30 * blur), scale: scale)
        }
    }

    // Times are fractions of the opening. Distances are local to the parent:
    // a title rises inside a rising card, independently of the list viewport.
    private struct Timing {
        let start, distance, fade, frequency, softness, shrink: CGFloat
        init(_ start: CGFloat, _ distance: CGFloat, _ fade: CGFloat = 0.20,
             _ frequency: CGFloat = 8.7, blur: CGFloat = 0, shrink: CGFloat = 0.085) {
            self.start = start
            self.distance = distance
            self.fade = fade
            self.frequency = frequency
            self.softness = blur
            self.shrink = shrink
        }
    }

    private func timing(lightweight: Bool) -> Timing {
        // Only four rows fit on screen. Never extend the transition in
        // proportion to the number of items in clipboard history.
        func row(_ i: Int) -> CGFloat { min(CGFloat(i), 4) }
        func start(_ i: Int) -> CGFloat { (lightweight ? 0.162 : 0.176) + 0.046 * row(i) }
        func header(_ i: Int) -> CGFloat { 0.068 + 0.030 * CGFloat(i) }
        func filter(_ i: Int) -> CGFloat { 0.158 + 0.027 * CGFloat(i) }
        switch self {
        // The outer controls have further to travel and a later crest.
        // Keep the left tabs moving while the trailing controls enter.
        case .header(let i):
            let x = CGFloat(i)
            return Timing(header(i), 10 + 5.5 * x, 0.22, 8.2 - 0.25 * x, blur: 1.7)
        case .headerSymbol(let i): return Timing(header(i) + 0.012, 4 + 0.7 * CGFloat(i), 0.16, 8.3, blur: 0.7)
        case .headerTitle(let i):  return Timing(header(i) + 0.026, 5 + 0.8 * CGFloat(i), 0.17, 7.9, blur: 0.8)
        case .field:               return Timing(0.122, 5, 0.21, blur: 1.5)
        case .magnifier:           return Timing(0.137, 5, 0.16, 10, blur: 0.7)
        case .query:               return Timing(0.158, 7, 0.18, 9, blur: 1)
        case .clear:               return Timing(0.180, 8, 0.16, 9.4, blur: 1)
        case .filter(let i):
            let x = CGFloat(i)
            return Timing(filter(i), 8 + 5 * x, 0.18, 8.8 - 0.27 * x, blur: 1.65)
        case .filterTitle(let i):  return Timing(filter(i) + 0.016, 5 + 0.6 * CGFloat(i), 0.16, 8.2, blur: 1)
        // Tiles share the card clock, with a shallower horizontal cascade.
        case .fileTile(let i):     return Timing(start(i), 7 + 5 * row(i), lightweight ? 0.15 : 0.17, 8.3, blur: 1.85)
        case .fileTool(let i):     return Timing(0.335 + 0.028 * row(i), 5 + row(i), 0.18, 8.5, blur: 1.5)
        case .card(let i):         return Timing(start(i), 7 + 20 * row(i), lightweight ? 0.15 : 0.17, 8.3, blur: 1.85)
        // Small labels share the card rise. Keep the title and preview close
        // to the source's pace, with less travel toward the timestamp.
        case .thumbnail(let i):    return Timing(start(i) + 0.024, 11, lightweight ? 0.16 : 0.20, 8.9, blur: 1.1, shrink: 0.055)
        case .pin(let i):          return Timing(start(i) + 0.041, 11, 0.18, 9.2, blur: 1.0)
        case .title(let i):        return Timing(start(i) + (lightweight ? 0.038 : 0.054), 10.5, lightweight ? 0.158 : 0.185, 8.5, blur: 1.25, shrink: 0.046)
        case .source(let i):       return Timing(start(i) + (lightweight ? 0.096 : 0.082), 12, 0.21, 8.5, blur: 1.4)
        case .time(let i):         return Timing(start(i) + (lightweight ? 0.138 : 0.105), 8.5, 0.22, 8, blur: 1.5, shrink: 0.035)
        case .action(let i, let column):
            return Timing(start(i) + 0.116 + 0.023 * CGFloat(column), 13 + CGFloat(column), 0.19, 8.8, blur: 1)
        case .hint:                return Timing(0.335, 5, 0.18, 8.5, blur: 1.5)
        case .shortcut(let i, _):  return Timing(0.365 + 0.028 * CGFloat(i), 6, 0.20, 8, blur: 1)
        case .quota:               return Timing(0.438, 12, 0.19, 8, blur: 1.5)
        case .quotaValue(let provider, let column):
            let order = CGFloat(min(provider, 3) * 3 + column)
            return Timing(0.468 + order * 0.020, 8, 0.17, 8.5, blur: 0.9)
        case .quotaCard(let index, let standalone):
            // In a restored drawer the capsule leads. A standalone quota
            // window has no list or capsule to wait for.
            let order = CGFloat(min(index, 3))
            return Timing((standalone ? 0.17 : 0.47) + order * 0.026,
                          (standalone ? 12 : 6) + order, 0.20, 8.5, blur: 1.15)
        case .quotaControls(let standalone):
            return Timing(standalone ? 0.29 : 0.56, standalone ? 12 : 5, 0.19, 8.5, blur: 1)
        }
    }

    // Native glass follows the lens width. It can contract in height,
    // but a second width scale would detach the rim from the backing.
    var isGlass: Bool {
        switch self {
        case .header, .field, .filter, .card, .fileTile, .fileTool, .hint, .quota, .quotaCard, .quotaControls: return true
        default: return false
        }
    }

    private var revealsText: Bool {
        switch self {
        case .field, .card, .fileTile, .quotaCard, .quotaControls,
             .headerTitle, .query, .filterTitle, .title, .source, .time: return true
        case .shortcut(_, let text): return text
        case .quotaValue(_, let column): return column > 0
        default: return false
        }
    }

    // Time is measured on the closing clock, not the spring that changes
    // the lens bounds. Lower rows trail the moving edge. Inside each card,
    // secondary text softens first and the thumbnail remains visible longer.
    private struct Exit {
        let start, duration, travel, shrink, blur: CGFloat
        init(_ start: CGFloat, _ duration: CGFloat, _ travel: CGFloat,
             _ shrink: CGFloat = 0, _ blur: CGFloat = 0) {
            self.start = max(0, start)
            self.duration = duration
            self.travel = travel
            self.shrink = shrink
            self.blur = blur
        }

        func sample(at phase: CGFloat) -> Sample {
            guard phase > start else { return Sample() }
            func ease(_ value: CGFloat) -> CGFloat {
                let u = min(1, max(0, value))
                return u * u * (3 - 2 * u)
            }
            let t = (phase - start) / duration
            return Sample(y: travel * ease(t),
                          opacity: 1 - ease((t - 0.32) / 0.86),
                          scale: 1 - shrink * ease((t - 0.06) / 0.92),
                          blur: blur * ease(t / 0.82))
        }
    }

    private var exit: Exit {
        func row(_ i: Int) -> CGFloat { CGFloat(min(4, i)) }
        func delay(_ i: Int) -> CGFloat { 0.084 - 0.019 * row(i) }
        func column(_ i: Int) -> CGFloat { 0.018 * CGFloat(i) }
        switch self {
        case .header(1):
            // The inner tab reaches the camera before the outer controls.
            return Exit(0.035, 0.18, 2, 0.12, 2.3)
        case .header(let i):       return Exit(0.15 - column(i), 0.36, 2, 0.12, 2.3)
        case .headerSymbol(let i): return Exit(0.14 - column(i), 0.35, 1, 0.17, 2.7)
        case .headerTitle(let i):  return Exit(0.11 - column(i), 0.33, 2, 0.15, 3)
        case .field:               return Exit(0.105, 0.32, 4, 0.13, 2.4)
        case .magnifier:           return Exit(0.105, 0.33, 3, 0.23, 3.1)
        case .query:               return Exit(0.085, 0.37, 4, 0.18, 3.4)
        case .clear:               return Exit(0.060, 0.29, 3, 0.25, 3.2)
        case .filter(let i):       return Exit(0.09 - column(i), 0.31, 5, 0.16, 2.4)
        case .filterTitle(let i):  return Exit(0.08 - column(i), 0.28, 3, 0.23, 3.4)
        case .fileTile(let i):     return Exit(delay(i) * 0.60, 0.38 - 0.02 * row(i), 18 + 2 * row(i), 0.16, 2.6)
        case .fileTool(let i):     return Exit(0.06 - 0.012 * row(i), 0.26, 7, 0.15, 2.5)
        case .card(let i):         return Exit(delay(i) * 0.60, 0.38 - 0.044 * row(i), 18 + 11 * row(i), 0.16 + 0.036 * row(i), 2.6)
        case .thumbnail(let i):    return Exit(delay(i) + 0.04, 0.37, 6, 0.18, 3.6)
        case .pin(let i):          return Exit(delay(i) + 0.023, 0.32, 4, 0.26, 3.2)
        case .title(let i):        return Exit(delay(i), 0.335, -4, 0.19, 3.6)
        case .source(let i):       return Exit(delay(i) - 0.02, 0.26, 3, 0.24, 4)
        case .time(let i):         return Exit(delay(i) - 0.027, 0.24, 5, 0.26, 4.3)
        case .action(let i, let j):
            return Exit(delay(i) - 0.014 * CGFloat(j), 0.245, 5, 0.33, 4.2)
        case .hint:                return Exit(0.03, 0.26, 7, 0.15, 2.5)
        case .shortcut(let i, _):  return Exit(0.04 - column(i), 0.21, 8, 0.26, 4)
        case .quota:               return Exit(0.035, 0.25, 9, 0.19, 2.5)
        case .quotaValue(let provider, let column):
            let order = CGFloat(min(provider, 3) * 3 + column)
            return Exit(0.065 - 0.009 * order, 0.18, 5, 0.30, 3.6)
        case .quotaCard(let index, _):
            return Exit(0.045 - column(index), 0.22, 6, 0.12, 2.2)
        case .quotaControls:       return Exit(0, 0.19, 5, 0.10, 2)
        }
    }

    func sample(_ offsets: ClipboardMotion.Offsets, sharedLabel: Bool = false) -> Sample {
        let weight = offsets.weight
        let retreat = offsets.retreat
        guard weight > 0 || retreat > 0 else { return Sample() }
        let closing = retreat > 0 ? exit.sample(at: retreat) : Sample()
        guard weight > 0 else { return closing }
        let p = timing(lightweight: offsets.lightweight)
        let elapsed = max(0, offsets.phase - p.start)
        let u = min(1, elapsed / (1 - p.start))
        // A label inherits the button fade on both tiers. Only quality
        // adds a second, independent label animation inside the button.
        let text = revealsText || sharedLabel
        let fade = text
            ? TrayEntrance.textFade(offsets.phase, end: p.start + p.fade)
            : TrayEntrance.fade(offsets.phase, start: p.start, duration: p.fade)
        // A damped spring with zero initial velocity. Taper the small
        // residual to zero before the display link hands off to scrolling.
        let w = p.frequency
        let spring = exp(-6.45 * u) * (cos(w * u) + (6.45 / w) * sin(w * u)) * (1 - u * u)
        let dy = offsets.lightweight
            ? TrayEntrance.remaining(spring, distance: p.distance, reference: 12)
            : p.distance * spring
        // Leave room above the tab strip for the shared panel rebound,
        // and below the camera for the controls in the search row.
        let limit: CGFloat
        switch self {
        case .header: limit = 0.95
        case .filter: limit = 1.85
        default: limit = 3
        }
        let rise = dy < 0 ? limit * tanh(dy / limit) : dy
        // Only opacity starts earlier. Preserve the focus curve (also used
        // for contrast in the lightweight tier) and the longer glass tail.
        let focus = isGlass || text
            ? TrayEntrance.fade(offsets.phase, start: p.start, duration: p.fade + (isGlass ? 0.10 : 0))
            : fade
        let defocus = 1 - focus
        var center = weight * rise + closing.y
        if case .card(let index) = self {
            center += offsets.cardStretch(index) * closing.scale / 2
        }
        return Sample(y: center,
                      opacity: (1 - weight * (1 - fade)) * closing.opacity,
                      scale: isGlass ? closing.scale : (1 - weight * spring * p.shrink) * closing.scale,
                      blur: p.softness * weight * defocus * 1.85 + closing.blur)
    }
}

// These labels already sit inside a moving control. Keep the lightweight
// branch independent of the display clock, even when switching tiers live.
private struct ClipboardDetailModifier: ViewModifier {
    @ObservedObject private var appearance = GlassAppearance.shared
    let part: ClipboardPart

    func body(content: Content) -> some View {
        if appearance.lightweight {
            content
        } else {
            content.modifier(ClipboardPartModifier(part: part))
        }
    }
}

private struct ClipboardPartModifier: ViewModifier {
    @EnvironmentObject var motion: ClipboardMotion
    let part: ClipboardPart
    var sharedLabel = false
    func body(content: Content) -> some View {
        let sample = part.sample(motion.offsets, sharedLabel: sharedLabel)
        if GlassAppearance.shared.lightweight {
            content.scaleEffect(x: part.isGlass ? 1 : sample.scale, y: sample.scale)
                .offset(y: sample.y)
                .opacity(sample.withoutBlur.opacity)
        } else {
            // Only the inner elements scale horizontally.
            content.scaleEffect(x: part.isGlass ? 1 : sample.scale, y: sample.scale)
                .blur(radius: sample.visibleBlur)
                .offset(y: sample.y)
                .opacity(sample.opacity)
        }
    }
}

// Expand just the backing and its stroke. The stack keeps its original
// row heights, and labels and thumbnails keep their aspect ratios.
struct ClipboardCardBacking: ViewModifier {
    @EnvironmentObject private var motion: ClipboardMotion
    let index: Int

    func body(content: Content) -> some View {
        content.padding(.vertical, -motion.offsets.cardStretch(index) / 2)
    }
}

// A GlassEffectContainer composites its own reflection above the labels.
// Defocus that final pass too, using the clock of a representative control.
private struct ClipboardGlassFocus: ViewModifier {
    @EnvironmentObject var motion: ClipboardMotion
    let part: ClipboardPart
    func body(content: Content) -> some View {
        if GlassAppearance.shared.lightweight {
            content
        } else {
            content.compositingGroup()
                .blur(radius: part.sample(motion.offsets).visibleBlur)
        }
    }
}

extension View {
    func clipboardGlassFocus(_ part: ClipboardPart) -> some View {
        modifier(ClipboardGlassFocus(part: part))
    }

    func clipboardPart(_ part: ClipboardPart, sharedLabel: Bool = false) -> some View {
        modifier(ClipboardPartModifier(part: part, sharedLabel: sharedLabel))
    }

    func clipboardDetail(_ part: ClipboardPart) -> some View {
        modifier(ClipboardDetailModifier(part: part))
    }
}

struct ClipboardEntrance: ViewModifier {
    @ObservedObject var motion: ClipboardMotion
    let offset: KeyPath<ClipboardMotion.Offsets, CGFloat>
    let opacity: KeyPath<ClipboardMotion.Offsets, CGFloat>

    func body(content: Content) -> some View {
        content.offset(y: motion.offsets[keyPath: offset])
            .opacity(motion.offsets[keyPath: opacity])
    }
}
