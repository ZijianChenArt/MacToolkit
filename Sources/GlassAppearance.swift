import AppKit
import SwiftUI

@MainActor
final class GlassAppearance: ObservableObject {
    static let shared = GlassAppearance()
    static let defaultsKey = "ui.liquidGlassFrost"
    static let edgeBlurKey = "shelf.materials.edgeBlur"
    private static let materialsKey = "shelf.materials.glass"
    @Published private(set) var trayMaterials: Set<String> {
        didSet { UserDefaults.standard.set(trayMaterials.sorted(), forKey: Self.materialsKey) }
    }

    func enabled(_ part: TrayPart) -> Bool {
        trayMaterials.contains(part.id) && !flatControls
    }

    func setGlass(_ value: Bool, for part: TrayPart) {
        if value { trayMaterials.insert(part.id) } else { trayMaterials.remove(part.id) }
    }

    func setTrayMaterials(_ ids: Set<String>) {
        trayMaterials = ids
        qualityEdgeBlur = false
    }

    @Published var qualityEdgeBlur: Bool {
        didSet {
            guard qualityEdgeBlur != oldValue else { return }
            UserDefaults.standard.set(qualityEdgeBlur, forKey: Self.edgeBlurKey)
        }
    }
    var usesEdgeBlur: Bool { qualityEdgeBlur }
    var flatControls: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency }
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
        trayMaterials = Set(UserDefaults.standard.stringArray(forKey: Self.materialsKey) ?? [TrayPart.plate.id])
            .intersection(TrayPart.allIDs)
        qualityEdgeBlur = UserDefaults.standard.bool(forKey: Self.edgeBlurKey)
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

// Shared by the toolbar, row actions, keyboard hint and quota controls.
// The stroke is inset so a change of material never affects the hit area.
struct TrayButtonFace<S: InsettableShape>: View {
    let shape: S
    var tint: Color?
    @Environment(\.accessibilityReduceTransparency) private var opaque

    static var rim: LinearGradient {
        LinearGradient(colors: [.white.opacity(0.27), .white.opacity(0.06), .white.opacity(0.52)],
                       startPoint: .top, endPoint: .bottom)
    }

    var body: some View {
        shape.fill(opaque ? Color(white: 0.15) : .black.opacity(0.25))
            .overlay { if let tint { shape.fill(tint.opacity(0.55)) } }
            .overlay(shape.strokeBorder(Self.rim, lineWidth: 0.65))
            .allowsHitTesting(false)
    }
}

struct FrostedGlassSurface<S: InsettableShape>: ViewModifier {
    @ObservedObject private var glass = GlassAppearance.shared
    let shape: S
    let part: TrayPart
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
        if isCard && !glass.enabled(part) {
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
        } else {
            let backing = scheme == .light ? Color.white : Color.black
            let strength = clipboardToolbar || glass.level == .clear ? 0.46 : 0.24
            content.background {
                TraySurface(enabled: glass.enabled(part) && !reduceTransparency) {
                    TrayButtonFace(shape: shape, tint: tint)
                } optical: {
                    shape.fill(backing.opacity(needsContrast ? 0.82 : strength))
                        .overlay {
                            if glass.level == .clear {
                                shape.strokeBorder(Color.primary.opacity(scheme == .light ? 0.16 : 0.26), lineWidth: 0.75)
                            }
                        }
                        .glassEffect(glass.controlGlass(tint: tint, interactive: interactive), in: shape)
                }
            }
        }
    }
}

struct TrayGlassGroup<Content: View>: View {
    @ObservedObject private var glass = GlassAppearance.shared
    var parts: [TrayPart] = TrayPart.drawer
    @ViewBuilder var content: () -> Content

    var body: some View {
        if !parts.contains(where: { glass.enabled($0) }) {
            content()
        } else {
            GlassEffectContainer(spacing: 0) { content() }
        }
    }
}

private struct IsClearGlassPanelKey: EnvironmentKey { static let defaultValue = false }
private struct GlassNeedsContrastKey: EnvironmentKey { static let defaultValue = false }
private struct ClipboardToolbarKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    var isClearGlassPanel: Bool {
        get { self[IsClearGlassPanelKey.self] }
        set { self[IsClearGlassPanelKey.self] = newValue }
    }
    var glassNeedsContrast: Bool {
        get { self[GlassNeedsContrastKey.self] }
        set { self[GlassNeedsContrastKey.self] = newValue }
    }
    var clipboardToolbar: Bool {
        get { self[ClipboardToolbarKey.self] }
        set { self[ClipboardToolbarKey.self] = newValue }
    }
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
        part: TrayPart,
        tint: Color? = nil,
        interactive: Bool = true
    ) -> some View {
        modifier(FrostedGlassSurface(
            shape: shape,
            part: part,
            isCard: false,
            tint: tint,
            interactive: interactive,
            selected: false,
            hovering: false
        ))
    }

    func frostedCardGlass<S: InsettableShape>(
        in shape: S,
        part: TrayPart,
        selected: Bool = false,
        hovering: Bool = false,
        interactive: Bool = false
    ) -> some View {
        modifier(FrostedGlassSurface(
            shape: shape,
            part: part,
            isCard: true,
            tint: nil,
            interactive: interactive,
            selected: selected,
            hovering: hovering
        ))
    }
}
