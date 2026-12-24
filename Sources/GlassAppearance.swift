import AppKit
import SwiftUI

@MainActor
final class GlassAppearance: ObservableObject {
    static let shared = GlassAppearance()
    static let defaultsKey = "ui.liquidGlassFrost"

    @Published var frost: Double {
        didSet {
            let clamped = min(1.0, max(0.0, frost))
            if clamped != frost {
                frost = clamped
                return
            }
            UserDefaults.standard.set(clamped, forKey: Self.defaultsKey)
        }
    }

    init() {
        let raw = UserDefaults.standard.object(forKey: Self.defaultsKey) as? Double ?? 0.5
        self.frost = min(1.0, max(0.0, raw))
    }

    /// Inner components always render one step lighter / more translucent than the outer panel.
    var innerFrost: Double {
        frost * 0.62
    }

    var usesClearStyle: Bool {
        innerFrost < 0.36
    }

    var outerNSGlassStyle: NSGlassEffectView.Style {
        frost < 0.35 ? .clear : .regular
    }

    var outerNSGlassTint: NSColor? {
        if frost < 0.01 { return nil }
        if frost < 0.35 {
            return NSColor(white: 0.14, alpha: CGFloat(frost / 0.35) * 0.08)
        }
        return NSColor(white: 0.14, alpha: 0.04 + CGFloat((frost - 0.35) / 0.65) * 0.22)
    }

    func outerPanelGlass() -> Glass {
        var g: Glass = frost < 0.35 ? .clear : .regular
        let alpha: Double
        if frost < 0.01 {
            alpha = 0
        } else if frost < 0.35 {
            alpha = (frost / 0.35) * 0.08
        } else {
            alpha = 0.04 + ((frost - 0.35) / 0.65) * 0.22
        }
        if alpha > 0.005 {
            g = g.tint(Color(white: 0.14).opacity(alpha))
        }
        return g
    }

    var nsGlassStyle: NSGlassEffectView.Style {
        innerFrost < 0.36 ? .clear : .regular
    }

    var subtleFrostTintAlpha: Double {
        innerFrost > 0.02 ? innerFrost * 0.10 : 0.0
    }

    var buttonBlurOpacity: Double {
        guard frost > 0.15 else { return 0.0 }
        return min(1.0, ((frost - 0.15) / 0.85) * 0.78)
    }

    var cardBlurOpacity: Double {
        guard frost > 0.15 else { return 0.0 }
        return min(1.0, ((frost - 0.15) / 0.85) * 0.92)
    }

    var usesThickMaterial: Bool {
        frost >= 0.65
    }

    func controlGlass(tint: Color? = nil, interactive: Bool = true) -> Glass {
        var g: Glass = innerFrost < 0.36 ? .clear : .regular
        if let tint {
            g = g.tint(tint)
        } else if innerFrost > 0.02 {
            g = g.tint(.black.opacity(innerFrost * 0.10))
        }
        if interactive {
            g = g.interactive()
        }
        return g
    }

    func cardGlass(selected: Bool = false, hovering: Bool = false, interactive: Bool = false) -> Glass {
        var g: Glass = innerFrost < 0.36 ? .clear : .regular
        let alpha = selected ? innerFrost * 0.065 : (hovering ? innerFrost * 0.082 : innerFrost * 0.10)
        if alpha > 0.005 {
            g = g.tint(.black.opacity(alpha))
        }
        if interactive {
            g = g.interactive()
        }
        return g
    }

    var nsFrostMaterial: NSVisualEffectView.Material {
        frost >= 0.62 ? .popover : .hudWindow
    }

    var nsFrostAlpha: CGFloat {
        CGFloat(cardBlurOpacity)
    }

    func nsCardTint(selected: Bool = false, hovering: Bool = false) -> NSColor? {
        let base = 0.16 + CGFloat(innerFrost) * 0.30
        let alpha = selected ? max(0.12, base - 0.06) : (hovering ? max(0.14, base - 0.03) : base)
        return NSColor(white: 0.10, alpha: alpha)
    }
}

struct FrostedGlassSurface<S: InsettableShape>: ViewModifier {
    @ObservedObject private var glass = GlassAppearance.shared
    let shape: S
    let isCard: Bool
    let tint: Color?
    let interactive: Bool
    let selected: Bool
    let hovering: Bool

    func body(content: Content) -> some View {
        if isCard {
            // Pure hardware-composited smoked translucent surface (zero per-card CABackdropLayer).
            // The outer ShelfCanvas NSGlassEffectView already provides live Liquid Glass refraction.
            let base = 0.25 + glass.innerFrost * 0.32
            let alpha = selected ? max(0.18, base - 0.07) : (hovering ? max(0.21, base - 0.03) : base)
            content
                .background {
                    ZStack {
                        shape.fill(Color(white: 0.13).opacity(alpha))
                        shape.fill(
                            LinearGradient(
                                colors: [Color.white.opacity(0.08), Color.clear],
                                startPoint: .top,
                                endPoint: .center
                            )
                        )
                    }
                }
        } else {
            // Single native .glassEffect pass with lightweight smoked backing (no stacked materials).
            content
                .background {
                    shape.fill(Color.black.opacity(0.15 + glass.innerFrost * 0.28))
                }
                .glassEffect(
                    glass.controlGlass(tint: tint, interactive: interactive),
                    in: shape
                )
        }
    }
}

extension View {
    func frostedControlGlass<S: InsettableShape>(
        in shape: S,
        tint: Color? = nil,
        interactive: Bool = true
    ) -> some View {
        modifier(FrostedGlassSurface(
            shape: shape,
            isCard: false,
            tint: tint,
            interactive: interactive,
            selected: false,
            hovering: false
        ))
    }

    func frostedCardGlass<S: InsettableShape>(
        in shape: S,
        selected: Bool = false,
        hovering: Bool = false,
        interactive: Bool = false
    ) -> some View {
        modifier(FrostedGlassSurface(
            shape: shape,
            isCard: true,
            tint: nil,
            interactive: interactive,
            selected: selected,
            hovering: hovering
        ))
    }
}
