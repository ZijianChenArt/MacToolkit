import AppKit
import IOKit
import SwiftUI

@MainActor
final class GlassAppearance: ObservableObject {
    static let shared = GlassAppearance()
    static let defaultsKey = "ui.liquidGlassFrost"
    static let qualityKey = "shelf.effectQuality"
    static let edgeBlurKey = "shelf.qualityEdgeBlur"
    static let lowTrayGlassKey = "shelf.lowTrayGlass"

    enum Quality: String, CaseIterable {
        // Keep the on-disk identifiers used by existing installations.
        case low, high

        // Use the product family, not the processor, display or fan count.
        // On recent Macs the hardware identifier alone omits the family.
        static func recommended(productName: String?, model: String?) -> Self {
            if let productName {
                if productName.hasPrefix("MacBook Air") { return .low }
                if productName.hasPrefix("MacBook Pro") { return .high }
            }
            guard let model else { return .high }
            if model.hasPrefix("MacBookAir") { return .low }
            // Apple silicon fallback when the product name is unavailable.
            // https://support.apple.com/102869
            switch model {
            case "Mac14,2", "Mac14,15", "Mac15,12", "Mac15,13",
                 "Mac16,12", "Mac16,13", "Mac17,3", "Mac17,4": return .low
            default: return .high
            }
        }

        static let machineDefault: Self = {
            func property(_ path: String, _ key: String) -> String? {
                let entry = IORegistryEntryFromPath(kIOMainPortDefault, path)
                guard entry != 0 else { return nil }
                defer { IOObjectRelease(entry) }
                let value = IORegistryEntryCreateCFProperty(entry, key as CFString, nil, 0)?.takeRetainedValue()
                if let data = value as? Data {
                    return String(decoding: data.prefix { $0 != 0 }, as: UTF8.self)
                }
                return value as? String
            }
            return recommended(productName: property("IODeviceTree:/product", "product-name"),
                               model: property("IODeviceTree:/", "model"))
        }()

        var title: String {
            switch self {
            case .low: "性能档"
            case .high: "质量档"
            }
        }

        var detail: String {
            switch self {
            case .low: "保留位移、缩放和渐显，列表边缘渐隐。"
            case .high: "保留液态玻璃，图标和文字错开出现，逐渐变清晰。"
            }
        }
    }

    @Published var quality: Quality {
        didSet {
            guard oldValue != quality else { return }
            // Record the legacy edge preference before switching tiers.
            UserDefaults.standard.set(qualityEdgeBlur, forKey: Self.edgeBlurKey)
            UserDefaults.standard.set(lowTrayGlass, forKey: Self.lowTrayGlassKey)
            UserDefaults.standard.set(quality.rawValue, forKey: Self.qualityKey)
        }
    }
    @Published var qualityEdgeBlur: Bool {
        didSet {
            guard qualityEdgeBlur != oldValue else { return }
            UserDefaults.standard.set(qualityEdgeBlur, forKey: Self.edgeBlurKey)
        }
    }
    var usesEdgeBlur: Bool { quality == .high && qualityEdgeBlur }
    @Published var lowTrayGlass: Bool {
        didSet {
            if oldValue != lowTrayGlass { UserDefaults.standard.set(lowTrayGlass, forKey: Self.lowTrayGlassKey) }
        }
    }
    var lightweight: Bool { quality == .low }
    var usesButtonGlass: Bool { !lightweight || lowTrayGlass }
    var flatButtons: Bool { !usesButtonGlass || NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency }
    var usesLowTrayGlass: Bool {
        lightweight && lowTrayGlass && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    }
    var flatControls: Bool { lightweight || NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency }
    var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    enum Level: CaseIterable {
        case clear, regular

        var title: String { self == .clear ? "清透玻璃" : "常规玻璃" }
        var savedValue: Double { self == .clear ? 0 : 1 }

        init(saved: Double) {
            // Keep the old preference key. The first two of the five stops
            // used clear glass, the other three used regular glass.
            self = saved.isFinite && saved < 0.375 ? .clear : .regular
        }
    }

    @Published var level: Level {
        didSet {
            guard level != oldValue else { return }
            UserDefaults.standard.set(level.savedValue, forKey: Self.defaultsKey)
        }
    }

    init() {
        let saved = UserDefaults.standard.string(forKey: Self.qualityKey)
        let initial = saved == "medium" ? Quality.high : saved.flatMap(Quality.init(rawValue:)) ?? .machineDefault
        quality = initial
        // Existing choices, including the former medium tier, take precedence.
        // Leave automatic defaults unwritten until the user makes a selection.
        qualityEdgeBlur = UserDefaults.standard.object(forKey: Self.edgeBlurKey) as? Bool
            ?? (saved == Quality.high.rawValue || saved == Quality.low.rawValue)
        lowTrayGlass = UserDefaults.standard.object(forKey: Self.lowTrayGlassKey) as? Bool
            ?? (saved == nil && initial == .low)
        level = Level(saved: UserDefaults.standard.object(forKey: Self.defaultsKey) as? Double ?? 0.5)
    }

    // macOS controls the optical appearance of both materials.
    var nsGlassStyle: NSGlassEffectView.Style { level == .clear ? .clear : .regular }
    var material: Glass { level == .clear ? .clear : .regular }

    // Floating white symbols can sit directly over white pixels. Tint the
    // material itself so refraction still tracks the content underneath.
    var symbolBackdrop: NSColor {
        NSColor.black.withAlphaComponent(level == .clear ? 0.40 : 0.18)
    }

    func symbolGlass(tint: Color? = nil, interactive: Bool = false) -> Glass {
        controlGlass(tint: tint ?? Color(nsColor: symbolBackdrop), interactive: interactive)
    }

    func controlGlass(tint: Color? = nil, interactive: Bool = true) -> Glass {
        let surface = tint.map { material.tint($0) } ?? material
        return surface.interactive(interactive)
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
    @Environment(\.glassNeedsContrast) private var needsContrast
    @Environment(\.clipboardToolbar) private var clipboardToolbar

    func body(content: Content) -> some View {
        surface(content)
            .environment(\.isClearGlassPanel, glass.level == .clear)
    }

    @ViewBuilder
    private func surface(_ content: Content) -> some View {
        if glass.lightweight && (isCard || !glass.usesButtonGlass) {
            let fill = selected || hovering ? 0.28 : (isCard ? 0.16 : 0.20)
            content.background(shape.fill(Color(white: scheme == .light ? 1 - fill : fill)))
        } else if isCard {
            // Pure hardware-composited smoked translucent surface (zero per-card CABackdropLayer).
            // The outer ShelfCanvas NSGlassEffectView already provides live Liquid Glass refraction.
            let base = 0.30
            let normal = selected ? max(0.18, base - 0.07) : (hovering ? max(0.21, base - 0.03) : base)
            let protected = scheme == .light ? 0.61 : 0.76
            let alpha = reduceTransparency ? 0.96 : (needsContrast ? protected : normal)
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
            let backing = scheme == .light ? Color.white : Color.black
            // Regular panel glass can lift a dark desktop to mid-gray above a light list.
            let strength = clipboardToolbar || glass.level == .clear ? 0.46 : 0.24
            content
                .background {
                    shape.fill(backing.opacity(needsContrast ? 0.82 : strength))
                }
                .overlay {
                    if glass.level == .clear {
                        shape.strokeBorder(Color.primary.opacity(scheme == .light ? 0.16 : 0.26), lineWidth: 0.75)
                            .allowsHitTesting(false)
                    }
                }
                .glassEffect(
                    glass.controlGlass(tint: tint, interactive: interactive),
                    in: shape
                )
        }
    }
}

struct TrayGlassGroup<Content: View>: View {
    @ObservedObject private var glass = GlassAppearance.shared
    @ViewBuilder var content: () -> Content

    var body: some View {
        if !glass.usesButtonGlass {
            content()
        } else {
            GlassEffectContainer(spacing: 0) { content() }
        }
    }
}

extension EnvironmentValues {
    @Entry var isClearGlassPanel = false
    @Entry var glassNeedsContrast = false
    @Entry var clipboardToolbar = false
}

// Keep the selected label and its fill together so both invert on a clear
// panel. Hover changes the fill without changing which option looks selected.
struct GlassChoiceLabel: ViewModifier {
    let selected: Bool
    let hovering: Bool
    var labelColor: Color = .primary
    let fillOpacity: Double
    let borderOpacity: Double

    @Environment(\.isClearGlassPanel) private var clearPanel
    @Environment(\.clipboardToolbar) private var clipboardToolbar
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let enhanced = (clearPanel || clipboardToolbar) && enabled
        let inverse: ColorScheme = scheme == .light ? .dark : .light
        let activeFill = selected ? (hovering ? 0.96 : 0.84) : (hovering ? 0.10 : 0)
        content
            .foregroundStyle(enhanced ? Color.primary : labelColor)
            .environment(\.colorScheme, enhanced && selected ? inverse : scheme)
            .background(Color.primary.opacity(enhanced ? activeFill : fillOpacity), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(borderOpacity), lineWidth: 0.75))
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
