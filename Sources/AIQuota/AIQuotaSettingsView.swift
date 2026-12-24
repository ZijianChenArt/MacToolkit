import AppKit
import SwiftUI

extension AIProviderID {
    var badgeColor: Color {
        switch self {
        case .codex:       return Color(white: 0.18) // Monochrome black/charcoal matching OpenAI / ChatGPT
        case .claude:      return Color(red: 0.85, green: 0.47, blue: 0.34) // #D97757 Anthropic Claude terracotta-orange
        case .antigravity: return Color(red: 0.39, green: 0.40, blue: 0.95) // #6366F1 Antigravity indigo-violet
        case .gemini:      return Color(red: 0.26, green: 0.52, blue: 0.96) // #4285F4 Google Gemini blue
        }
    }

    func barTint(darkSurface: Bool) -> Color {
        switch self {
        case .codex: return darkSurface ? Color.white.opacity(0.92) : Color.primary.opacity(0.78)
        default:     return badgeColor
        }
    }

    var guideURL: URL {
        switch self {
        case .codex:       return URL(string: "https://chatgpt.com/codex/settings/usage")!
        case .claude:      return URL(string: "https://claude.ai/settings/usage")!
        case .gemini:      return URL(string: "https://aistudio.google.com/apikey")!
        case .antigravity: return URL(string: "https://antigravity.google")!
        }
    }

    var guideButtonTitle: String {
        switch self {
        case .codex:       return "打开 Codex 用量页 ↗"
        case .claude:      return "打开 Claude 用量页 ↗"
        case .gemini:      return "打开 Google AI Studio ↗"
        case .antigravity: return "打开 Antigravity 官网 ↗"
        }
    }

    var guideSteps: [String] {
        switch self {
        case .codex:
            return [
                "点击下方按钮在浏览器打开并登录 ChatGPT / Codex。",
                "如本机已登录 Codex 桌面端，通常无需手动粘贴；如需刷新，可复制会话 Token 或 Cookie 后回到此处粘贴。"
            ]
        case .claude:
            return [
                "点击下方按钮在浏览器打开并登录 Claude 用量页。",
                "按 ⌘⌥I 打开开发者工具 → Network，任意请求中复制 Cookie 或会话 Token，回到此处点击「从剪贴板粘贴」。"
            ]
        case .gemini:
            return [
                "点击下方按钮打开 Google AI Studio，点击「Create API key」并复制密钥。",
                "回到此处点击「从剪贴板粘贴」即可安全保存至 macOS 钥匙串。"
            ]
        case .antigravity:
            return [
                "Antigravity 在桌面端运行时会自动探测运行状态，官方目前暂未公开第三方额度接口。",
                "如遇无法读取，可打开官网确认版本与登录状态；如有私有代理端点可在下方「高级」中填写。"
            ]
        }
    }
}

struct AIQuotaSettingsView: View {
    @ObservedObject var m: IsletModel
    @ObservedObject private var quota: AIQuotaManager
    @State private var configuringProvider: AIProviderID?
    @State private var endpointInput = ""
    @State private var credentialInput = ""

    init(m: IsletModel) {
        self.m = m
        self._quota = ObservedObject(wrappedValue: m.aiQuota)
    }

    var body: some View {
        let enabled = m.modules.contains(.aiQuota)

        Section {
            Toggle(isOn: m.toggle(.aiQuota)) {
                Text("启用 AI 额度胶囊")
                Text(enabled ? quota.statusSummary : "已关闭，不在刘海面板右下角显示")
            }
        }

        Section {
            Toggle(isOn: $quota.onlyShowConnected) {
                Text("仅显示已连接平台")
                Text("未检测到或未获取额度的平台自动隐藏")
            }
            Picker("刷新频率", selection: $quota.refreshIntervalMinutes) {
                Text("每 1 分钟").tag(1)
                Text("每 5 分钟").tag(5)
                Text("每 15 分钟").tag(15)
                Text("每 30 分钟").tag(30)
            }
            Picker("低额度警告阈值", selection: $quota.lowThresholdPercent) {
                Text("低于 15%").tag(15)
                Text("低于 20%").tag(20)
                Text("低于 30%").tag(30)
            }
        }
        .disabled(!enabled)

        Section {
            ForEach(AIProviderID.allCases) { provider in
                let snap = quota.snapshot(for: provider)
                let isOn = quota.isProviderEnabled(provider)
                AIQuotaSettingsProviderRow(
                    provider: provider,
                    snap: snap,
                    isOn: isOn,
                    moduleEnabled: enabled,
                    lowThresholdPercent: quota.lowThresholdPercent,
                    statusText: statusText(for: snap),
                    statusColor: statusColor(for: snap),
                    onConfigure: { openConfig(for: provider) },
                    onToggle: { quota.setProviderEnabled(provider, enabled: $0) }
                )
            }
        } header: {
            Text("平台")
        } footer: {
            HStack(spacing: 8) {
                Text(quota.lastUpdatedLabel)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer()
                Button(quota.isRefreshing ? "刷新中…" : "立即刷新") {
                    quota.refreshNow()
                }
                .disabled(!enabled || quota.isRefreshing)
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .foregroundStyle(.primary)

                SettingsHelpButton(
                    title: "AI 额度胶囊说明",
                    items: [
                        "AI 额度胶囊显示在暂存盘与剪贴板刘海面板的右下角；无已连接平台时自动隐藏。",
                        "Antigravity 与 Gemini 为彼此独立的平台，均在各自运行或配置后独立探测。",
                        "Codex / Claude 会优先探测本机登录目录；如需读取云端额度，可在「配置…」中填入自己的接口与会话凭证（安全保存在系统钥匙串）。",
                        "所有凭证仅保存在本机钥匙串，不上传至任何第三方服务器。"
                    ]
                )
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 6)
        }
        .sheet(item: $configuringProvider) { provider in
            AIQuotaConfigSheet(
                provider: provider,
                endpoint: $endpointInput,
                credential: $credentialInput,
                hasSavedCredential: AIQuotaProviders.hasStoredCredential(for: provider),
                onSave: {
                    UserDefaults.standard.set(
                        endpointInput.trimmingCharacters(in: .whitespacesAndNewlines),
                        forKey: "aiQuota.endpoint.\(provider.rawValue)"
                    )
                    let trimmedCred = credentialInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmedCred.isEmpty {
                        quota.saveCredential(trimmedCred, for: provider)
                    } else {
                        quota.refreshNow(force: true)
                    }
                    configuringProvider = nil
                },
                onClear: {
                    UserDefaults.standard.removeObject(forKey: "aiQuota.endpoint.\(provider.rawValue)")
                    quota.clearCredential(for: provider)
                    configuringProvider = nil
                },
                onCancel: {
                    configuringProvider = nil
                }
            )
        }
    }

    private func openConfig(for provider: AIProviderID) {
        endpointInput = UserDefaults.standard.string(forKey: "aiQuota.endpoint.\(provider.rawValue)") ?? ""
        credentialInput = ""
        configuringProvider = provider
    }

    private func statusText(for snap: AIQuotaSnapshot) -> String {
        switch snap.state {
        case .connected:
            return snap.summaryLine
        case .detectedOffline(let detail), .needsAuth(let detail), .error(let detail):
            return detail
        case .notDetected:
            return snap.provider.connectionHint
        }
    }

    private func statusColor(for snap: AIQuotaSnapshot) -> Color {
        switch snap.state {
        case .connected:
            if let f = snap.displayFraction, f * 100 <= Double(quota.lowThresholdPercent) {
                return Color(red: 1.0, green: 0.38, blue: 0.34)
            }
            return .secondary
        case .needsAuth, .error:
            return .orange
        case .detectedOffline, .notDetected:
            return .secondary
        }
    }
}

private struct AIQuotaSettingsProviderRow: View {
    let provider: AIProviderID
    let snap: AIQuotaSnapshot
    let isOn: Bool
    let moduleEnabled: Bool
    let lowThresholdPercent: Int
    let statusText: String
    let statusColor: Color
    let onConfigure: () -> Void
    let onToggle: (Bool) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        let activeTint = (moduleEnabled && isOn) ? provider.badgeColor : Color.secondary

        HStack(spacing: 10) {
            AIProviderIconView(provider: provider, size: 14.5, color: (moduleEnabled && isOn) ? .white : .secondary)
                .frame(width: 24, height: 24)
                .background(
                    (moduleEnabled && isOn)
                        ? AnyShapeStyle(activeTint.gradient)
                        : AnyShapeStyle(Color.primary.opacity(dark ? 0.10 : 0.08)),
                    in: RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                )

            VStack(alignment: .leading, spacing: 2.5) {
                HStack(spacing: 6) {
                    Text(provider.displayName)
                        .font(.system(size: 13, weight: .medium))
                    if let plan = snap.planName, !plan.isEmpty {
                        Text(plan)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                    }
                }
                Text(statusText)
                    .font(.system(size: 11.5))
                    .foregroundStyle(statusColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 8)

            if snap.state == .connected, let f = snap.displayFraction, let pct = snap.displayPercent {
                let level = AIQuotaLevel.classify(fraction: f, lowThresholdPercent: lowThresholdPercent)
                HStack(spacing: 6) {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color.primary.opacity(dark ? 0.16 : 0.10))
                            Capsule()
                                .fill(level == .low ? Color(red: 1.0, green: 0.38, blue: 0.34) : provider.barTint(darkSurface: dark))
                                .frame(width: max(3, geo.size.width * min(1.0, max(0.0, f))))
                        }
                    }
                    .frame(width: 56, height: 4.5)

                    Text("\(pct)%")
                        .font(.system(size: 11.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(level == .low ? Color(red: 1.0, green: 0.38, blue: 0.34) : .secondary)
                        .frame(width: 34, alignment: .trailing)
                }
                .opacity((moduleEnabled && isOn) ? 1.0 : 0.5)
            }

            Button("配置…", action: onConfigure)
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .frame(width: 62, alignment: .trailing)
                .disabled(!moduleEnabled)

            Toggle("", isOn: Binding(get: { isOn }, set: onToggle))
                .systemSwitch()
                .disabled(!moduleEnabled)
        }
        .padding(.vertical, 3)
    }
}

struct AIQuotaConfigSheet: View {
    let provider: AIProviderID
    @Binding var endpoint: String
    @Binding var credential: String
    let hasSavedCredential: Bool
    let onSave: () -> Void
    let onClear: () -> Void
    let onCancel: () -> Void

    @State private var showAdvanced = false
    @State private var pasteFeedback: String?
    @State private var pasteSucceeded = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark

        VStack(alignment: .leading, spacing: 16) {
            // Header
            HStack(spacing: 11) {
                AIProviderIconView(provider: provider, size: 17, color: .white)
                    .frame(width: 28, height: 28)
                    .background(provider.badgeColor.gradient, in: RoundedRectangle(cornerRadius: 7.5, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text("连接 \(provider.displayName)")
                        .font(.system(size: 15, weight: .semibold))
                    Text("按两步完成授权，凭证仅保存在本机 macOS 钥匙串。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            }

            // Step 1: Guided webpage jump
            VStack(alignment: .leading, spacing: 10) {
                Text("第 1 步 · 前往官方页面获取凭证")
                    .font(.system(size: 12, weight: .semibold))

                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(provider.guideSteps.enumerated()), id: \.offset) { idx, step in
                        HStack(alignment: .top, spacing: 6) {
                            Text("\(idx + 1).")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                                .frame(width: 14, alignment: .leading)
                            Text(step)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }

                Button {
                    NSWorkspace.shared.open(provider.guideURL)
                } label: {
                    Text(provider.guideButtonTitle)
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.borderedProminent)
                .tint(provider.badgeColor)
                .controlSize(.regular)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Color.primary.opacity(dark ? 0.055 : 0.035),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(dark ? 0.10 : 0.08), lineWidth: 0.5)
            )

            // Step 2: Paste credential with one-click clipboard button
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text(hasSavedCredential ? "第 2 步 · 粘贴新凭证（留空保持不变）" : "第 2 步 · 粘贴凭证")
                        .font(.system(size: 12, weight: .semibold))
                    Spacer()
                    if let feedback = pasteFeedback {
                        Label(feedback, systemImage: pasteSucceeded ? "checkmark.circle.fill" : "exclamationmark.circle")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(pasteSucceeded ? Color.green : Color.orange)
                            .transition(.opacity)
                    }
                }

                HStack(spacing: 8) {
                    SecureField("自动清理 Bearer / Cookie 前缀与引号", text: $credential)
                        .textFieldStyle(.roundedBorder)

                    Button {
                        pasteFromClipboard()
                    } label: {
                        Label("从剪贴板粘贴", systemImage: "doc.on.clipboard")
                            .font(.system(size: 12))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                }
            }

            // Collapsed advanced endpoint
            DisclosureGroup("高级：自定义接口地址", isExpanded: $showAdvanced) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("仅在使用自建代理或私有端点时需要填写（需 HTTPS 或 127.0.0.1）。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    TextField("https://…", text: $endpoint)
                        .textFieldStyle(.roundedBorder)
                }
                .padding(.top, 6)
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.secondary)

            Divider()

            // Footer
            HStack(spacing: 8) {
                if hasSavedCredential || !endpoint.isEmpty {
                    Button("清除", role: .destructive, action: onClear)
                        .buttonStyle(.bordered)
                        .foregroundStyle(.red)
                }
                Spacer()
                Button("取消", role: .cancel, action: onCancel)
                    .buttonStyle(.bordered)
                Button("保存并刷新", action: onSave)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
            .controlSize(.regular)
        }
        .padding(20)
        .frame(width: 440)
        .onAppear {
            if !endpoint.isEmpty {
                showAdvanced = true
            }
        }
    }

    private func pasteFromClipboard() {
        guard let raw = NSPasteboard.general.string(forType: .string) else {
            withAnimation(.easeInOut(duration: 0.15)) {
                pasteSucceeded = false
                pasteFeedback = "剪贴板为空"
            }
            scheduleFeedbackReset()
            return
        }
        let cleaned = AIQuotaProviders.sanitizeCredential(raw)
        if cleaned.isEmpty {
            withAnimation(.easeInOut(duration: 0.15)) {
                pasteSucceeded = false
                pasteFeedback = "未检测到文本"
            }
        } else {
            credential = cleaned
            withAnimation(.easeInOut(duration: 0.15)) {
                pasteSucceeded = true
                pasteFeedback = "已粘贴"
            }
        }
        scheduleFeedbackReset()
    }

    private func scheduleFeedbackReset() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            withAnimation(.easeInOut(duration: 0.2)) {
                pasteFeedback = nil
            }
        }
    }
}
