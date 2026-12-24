import AppKit
import SwiftUI

@MainActor
final class GlassAppearance: ObservableObject {
    static let shared = GlassAppearance()
    static let defaultsKey = "ui.liquidGlassFrost"

    enum Level: Int, CaseIterable {
        case crystal, clear, balanced, soft, frosted

        var title: String { ["极透", "清透", "均衡", "柔雾", "磨砂"][rawValue] }
        var outerClear: Bool { self == .crystal || self == .clear }
        var innerClear: Bool { outerClear || self == .balanced }
        var tintOpacity: Double { [0, 0.05, 0.09, 0.17, 0.26][rawValue] }
        var normalized: Double { Double(rawValue) / Double(Self.allCases.count - 1) }

        init(saved: Double) {
            let value = saved.isFinite ? min(1, max(0, saved)) : 0.5
            self = Self(rawValue: Int((value * Double(Self.allCases.count - 1)).rounded())) ?? .balanced
        }
    }

    @Published var level: Level {
        didSet {
            guard level != oldValue else { return }
            // Keep the previous 0...1 preference compatible with older builds.
            UserDefaults.standard.set(level.normalized, forKey: Self.defaultsKey)
        }
    }

    init() {
        level = Level(saved: UserDefaults.standard.object(forKey: Self.defaultsKey) as? Double ?? 0.5)
    }

    var innerFrost: Double { level.normalized * 0.62 }

    var outerNSGlassStyle: NSGlassEffectView.Style {
        level.outerClear ? .clear : .regular
    }

    var outerNSGlassTint: NSColor? {
        level.tintOpacity == 0 ? nil : NSColor(white: 0.14, alpha: level.tintOpacity)
    }

    func outerPanelGlass() -> Glass {
        let glass: Glass = level.outerClear ? .clear : .regular
        return level.tintOpacity == 0 ? glass : glass.tint(Color(white: 0.14).opacity(level.tintOpacity))
    }

    var nsGlassStyle: NSGlassEffectView.Style {
        level.innerClear ? .clear : .regular
    }

    func controlGlass(tint: Color? = nil, interactive: Bool = true) -> Glass {
        var g: Glass = level.innerClear ? .clear : .regular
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

    func nsCardTint(light: Bool = false, selected: Bool = false, hovering: Bool = false) -> NSColor? {
        let base = 0.16 + CGFloat(innerFrost) * 0.30
        let alpha = selected ? max(0.12, base - 0.06) : (hovering ? max(0.14, base - 0.03) : base)
        return NSColor(white: light ? 0.98 : 0.10, alpha: alpha)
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

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if isCard {
            // Pure hardware-composited smoked translucent surface (zero per-card CABackdropLayer).
            // The outer ShelfCanvas NSGlassEffectView already provides live Liquid Glass refraction.
            let base = 0.25 + glass.innerFrost * 0.32
            let alpha = reduceTransparency ? 0.96 : (selected ? max(0.18, base - 0.07) : (hovering ? max(0.21, base - 0.03) : base))
            content
                .background {
                    ZStack {
                        shape.fill(Color(white: scheme == .light ? 0.97 : 0.13).opacity(alpha))
                        if !reduceTransparency {
                            shape.fill(
                                LinearGradient(
                                    colors: [Color.white.opacity(0.08), Color.clear],
                                    startPoint: .top,
                                    endPoint: .center
                                )
                            )
                        }
                    }
                }
        } else if reduceTransparency {
            content
                .background {
                    shape.fill(tint ?? Color(white: scheme == .light ? 0.94 : 0.20))
                }
        } else {
            // Single native .glassEffect pass with lightweight smoked backing (no stacked materials).
            content
                .background {
                    shape.fill((scheme == .light ? Color.white : Color.black).opacity(0.15 + glass.innerFrost * 0.28))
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
