import AppKit
import SwiftUI

extension AIProviderID {
    fileprivate var appIdentifier: String {
        switch self {
        case .codex: "com.openai.codex"
        case .claude: "com.anthropic.claudefordesktop"
        case .antigravity: "com.google.antigravity"
        case .gemini: "com.google.GeminiMacOS"
        }
    }
}

@MainActor
private enum ProviderArtwork {
    // Resolve once, without launching the provider or making network requests.
    static let icons: [AIProviderID: NSImage] = {
        var result: [AIProviderID: NSImage] = [:]
        for id in AIProviderID.allCases {
            let workspace = NSWorkspace.shared
            var url = workspace.urlForApplication(withBundleIdentifier: id.appIdentifier)
            if id == .codex {
                // The unified ChatGPT app also uses com.openai.codex.
                if let app = url, Bundle(url: app)?.object(forInfoDictionaryKey: "CFBundleName") as? String != "ChatGPT" {
                    url = nil
                }
                url = url ?? workspace.urlForApplication(withBundleIdentifier: "com.openai.chat")
            }
            if let url {
                result[id] = workspace.icon(forFile: url.path)
            }
        }
        return result
    }()
}

struct AIProviderBadgeView: View {
    let provider: AIProviderID
    let size: CGFloat
    var cornerRadius: CGFloat? = nil
    var dimmed: Bool = false

    var body: some View {
        Group {
            if let icon = ProviderArtwork.icons[provider] {
                // Native app artwork already includes a mask, shadow and safe margins.
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: size * 1.16, height: size * 1.16)
            } else {
                Text(provider.shortCode)
                    .font(.system(size: size * 0.50, weight: .bold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(width: size, height: size)
                    .background(.primary.opacity(0.12), in: RoundedRectangle(cornerRadius: cornerRadius ?? size * 0.27))
            }
        }
        .frame(width: size, height: size)
        .saturation(dimmed ? 0 : 1)
        .opacity(dimmed ? 0.60 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(provider.displayName)
    }
}
