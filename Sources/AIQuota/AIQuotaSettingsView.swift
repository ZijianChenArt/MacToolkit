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
        case .antigravity: return URL(string: "https://antigravity.google")!
        case .gemini:      return URL(string: "https://github.com/google-gemini/gemini-cli")!
        }
    }

    var guideButtonTitle: String {
        switch self {
        case .codex:       return "打开 Codex 用量页 ↗"
        case .claude:      return "打开 Claude 用量页 ↗"
        case .antigravity: return "打开 Antigravity 官网 ↗"
        case .gemini:      return "打开 Gemini CLI 文档 ↗"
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
        case .antigravity:
            return [
                "新电脑无需手动改 PATH，直接点击下方「一键安装 agy CLI」。",
                "安装后会自动复用 Antigravity App 登录态，实时读取 Gemini 与 Claude/GPT 额度。"
            ]
        case .gemini:
            return [
                "此项监控 Gemini CLI / Code Assist 配额（不是 gemini.google.com 网页版）。",
                "点击下方按钮打开终端安装并完成一次 Google OAuth 登录，随后自动同步。"
            ]
        }
    }
}

struct AIQuotaSettingsView: View {
    @ObservedObject var m: IsletModel
    @ObservedObject private var quota: AIQuotaManager
    @State private var configuringProvider: AIProviderID?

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
                Text("15% 及以下").tag(15)
                Text("20% 及以下").tag(20)
                Text("30% 及以下").tag(30)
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
                    onConfigure: { configuringProvider = provider },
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
                .disabled(!enabled || quota.isRefreshing || quota.enabledProviders.isEmpty)
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .foregroundStyle(.primary)

                SettingsHelpButton(
                    title: "AI 额度胶囊说明",
                    items: [
                        "AI 额度胶囊显示在暂存盘与剪贴板刘海面板的右下角；无已连接平台时自动隐藏。",
                        "Antigravity 通过官方 agy CLI（agy usage --json）实时读取，0 token 消耗；新电脑可在「配置…」中一键安装并共享 App 登录态。",
                        "Codex 自动读取 ~/.codex/auth.json；Claude 自动读取 ~/.claude/.credentials.json（也可粘贴会话凭证）。",
                        "Gemini 读取 Gemini CLI 登录态（~/.gemini/oauth_creds.json）；可在「配置…」中一键打开终端完成安装与登录。"
                    ]
                )
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 6)
        }
        .sheet(item: $configuringProvider) { provider in
            AIQuotaConfigSheet(provider: provider, quota: quota)
        }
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
            if [snap.primaryWindow, snap.secondaryWindow].contains(where: { window in
                guard let window else { return false }
                return AIQuotaLevel.classify(fraction: window.remainingFraction, lowThresholdPercent: quota.lowThresholdPercent) == .low
            }) {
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

        HStack(spacing: 10) {
            AIProviderBadgeView(
                provider: provider,
                size: 24,
                cornerRadius: 6.5,
                dimmed: !(moduleEnabled && isOn)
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
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(statusText)
            }

            Spacer(minLength: 8)

            if snap.state == .connected, let primary = snap.primaryWindow, let secondary = snap.secondaryWindow {
                VStack(spacing: 3) {
                    settingsMiniBarRow(window: primary, dark: dark, barOpacity: 1.0)
                    settingsMiniBarRow(window: secondary, dark: dark, barOpacity: 0.80)
                }
                .opacity((moduleEnabled && isOn) ? 1.0 : 0.5)
            } else if snap.state == .connected, let f = snap.displayFraction, let pct = snap.displayPercent {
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
                .accessibilityLabel("配置 \(provider.displayName)")
                .disabled(!moduleEnabled)

            Toggle("", isOn: Binding(get: { isOn }, set: onToggle))
                .systemSwitch()
                .accessibilityLabel("启用 \(provider.displayName) 额度")
                .disabled(!moduleEnabled)
        }
        .padding(.vertical, 3)
    }

    private func settingsMiniBarRow(window: AIQuotaWindow, dark: Bool, barOpacity: Double) -> some View {
        let f = min(1.0, max(0.0, window.remainingFraction))
        let level = AIQuotaLevel.classify(fraction: f, lowThresholdPercent: lowThresholdPercent)
        return HStack(spacing: 5) {
            Text(window.shortTag)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(minWidth: 16, maxWidth: 34, alignment: .leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(dark ? 0.16 : 0.10))
                    Capsule()
                        .fill(level == .low ? Color(red: 1.0, green: 0.38, blue: 0.34) : provider.barTint(darkSurface: dark).opacity(barOpacity))
                        .frame(width: max(3, geo.size.width * f))
                }
            }
            .frame(width: 48, height: 4)
            Text("\(window.remainingPercent)%")
                .font(.system(size: 10.5, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(level == .low ? Color(red: 1.0, green: 0.38, blue: 0.34) : .secondary)
                .frame(width: 30, alignment: .trailing)
        }
    }
}

struct AIQuotaConfigSheet: View {
    let provider: AIProviderID
    let quota: AIQuotaManager
    @Environment(\.dismiss) private var dismiss
    @State private var endpoint = ""
    @State private var credential = ""
    @State private var hasSavedCredential = false
    @State private var hadEndpoint = false
    @State private var loading = true
    @State private var saving = false
    @State private var saveError: String?
    @State private var showAdvanced = false
    @State private var pasteFeedback: String?
    @State private var pasteSucceeded = false
    @State private var cliInstalled = false
    @State private var cliPathDisplay: String?
    @State private var geminiCredExists = false
    @State private var cliBusy = false
    @State private var cliStatusMessage: String?
    @State private var cliStatusOK = false
    @State private var cliTask: Task<Void, Never>?
    @State private var feedbackTask: Task<Void, Never>?
    @Environment(\.colorScheme) private var scheme

    private var subtitleText: String {
        switch provider {
        case .antigravity: return "官方 agy CLI 实时读取（0 token 消耗），适合新电脑一键配置。"
        case .gemini:      return "读取 Gemini CLI / Code Assist 独立配额（非网页聊天版）。"
        case .codex, .claude: return "按两步完成授权，凭证仅保存在本机 macOS 钥匙串。"
        }
    }

    var body: some View {
        let dark = scheme == .dark

        VStack(alignment: .leading, spacing: 16) {
            // Header
            HStack(spacing: 11) {
                AIProviderBadgeView(provider: provider, size: 28, cornerRadius: 7.5)
                VStack(alignment: .leading, spacing: 2) {
                    Text("连接 \(provider.displayName)")
                        .font(.system(size: 15, weight: .semibold))
                    Text(subtitleText)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            }

            Group {
                if provider == .antigravity {
                    antigravitySetupCard(dark: dark)
                } else if provider == .gemini {
                    geminiSetupCard(dark: dark)
                } else {
                    browserCredentialSetup(dark: dark)
                }
            }
            .disabled(loading || saving)

            if provider != .antigravity {
                DisclosureGroup("高级：自定义接口地址", isExpanded: $showAdvanced) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(provider == .gemini
                             ? "仅使用为该接口保存的凭证。留空地址可恢复 Gemini CLI。"
                             : "仅填写可信地址。请求将携带保存的凭证，未配置时会使用本机登录凭证。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        TextField("https://…", text: $endpoint)
                            .textFieldStyle(.roundedBorder)
                        if endpointInvalid {
                            Text("请使用 HTTPS，或本机的 http://127.0.0.1 或 http://localhost。")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.orange)
                        }
                        if provider == .gemini && !trimmedEndpoint.isEmpty {
                            SecureField(hasSavedCredential ? "接口凭证（留空保持不变）" : "请输入该接口的凭证", text: $credential)
                                .textFieldStyle(.roundedBorder)
                        }
                    }
                    .padding(.top, 6)
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .disabled(loading || saving)
            }

            if let saveError {
                Text(saveError)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            // Footer
            HStack(spacing: 8) {
                if hasSavedCredential || hadEndpoint {
                    Button("清除", role: .destructive) { save(clear: true) }
                        .buttonStyle(.bordered)
                        .foregroundStyle(.red)
                        .disabled(loading || saving || cliBusy)
                }
                Spacer()
                Button("取消", role: .cancel) { dismiss() }
                    .buttonStyle(.bordered)
                    .disabled(saving)
                Button(saveTitle) { save(clear: false) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(loading || saving || cliBusy || endpointInvalid)
            }
            .controlSize(.regular)
        }
        .padding(20)
        .frame(width: 450)
        .interactiveDismissDisabled(saving)
        .task {
            if provider != .antigravity {
                endpoint = UserDefaults.standard.string(forKey: "aiQuota.endpoint.\(provider.rawValue)") ?? ""
                hadEndpoint = !endpoint.isEmpty
                showAdvanced = hadEndpoint
            }
            await loadConfiguration()
        }
        .onDisappear {
            cliTask?.cancel()
            cliTask = nil
            feedbackTask?.cancel()
            feedbackTask = nil
            credential = ""
        }
    }

    private var trimmedEndpoint: String { endpoint.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var endpointInvalid: Bool { !trimmedEndpoint.isEmpty && !AIQuotaProviders.isValidEndpoint(trimmedEndpoint) }
    private var saveTitle: String {
        if saving { return "保存中…" }
        if !quota.isProviderEnabled(provider) { return provider == .antigravity ? "关闭" : "保存" }
        return provider == .antigravity || (provider == .gemini && trimmedEndpoint.isEmpty) ? "刷新并关闭" : "保存并刷新"
    }

    private func save(clear: Bool) {
        guard !saving, !loading, !cliBusy, clear || !endpointInvalid else { return }
        saving = true
        saveError = nil
        let value = provider == .gemini && trimmedEndpoint.isEmpty ? "" : credential
        Task {
            let error = await AIQuotaProviders.updateConfiguration(
                for: provider, endpoint: trimmedEndpoint, credential: value, clear: clear
            )
            saving = false
            if let error {
                saveError = error
                return
            }
            quota.refreshAfterConfiguration(for: provider)
            dismiss()
        }
    }

    private func loadConfiguration() async {
        let provider = provider
        let (saved, path, hasLogin) = await Task.detached(priority: .userInitiated) {
            let saved = provider != .antigravity && AIQuotaProviders.hasStoredCredential(for: provider)
            let path: String?
            switch provider {
            case .antigravity: path = AIQuotaProviders.resolveBinary("agy")
            case .gemini: path = AIQuotaProviders.resolveBinary("gemini")
            default: path = nil
            }
            let hasLogin = provider == .gemini && FileManager.default.fileExists(
                atPath: NSHomeDirectory() + "/.gemini/oauth_creds.json"
            )
            return (saved, path, hasLogin)
        }.value
        guard !Task.isCancelled else { return }
        hasSavedCredential = saved
        cliInstalled = path != nil
        cliPathDisplay = path.map { ($0 as NSString).abbreviatingWithTildeInPath }
        geminiCredExists = hasLogin
        loading = false
    }

    private func antigravitySetupCard(dark: Bool) -> some View {
        let installCmd = "curl -fsSL https://antigravity.google/cli/install.sh | bash"
        return VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 7) {
                Image(systemName: cliInstalled ? "checkmark.circle.fill" : "arrow.down.circle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(cliInstalled ? Color.green : provider.badgeColor)
                Text(loading ? "正在检查 agy CLI…" : (cliInstalled ? "已检测到 agy CLI（\(cliPathDisplay ?? "agy")）" : "未安装 agy CLI"))
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
            }

            VStack(alignment: .leading, spacing: 4) {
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

            HStack(spacing: 8) {
                if !cliInstalled {
                    Button {
                        cliTask?.cancel()
                        cliBusy = true
                        cliStatusMessage = "正在安装 agy CLI…"
                        cliTask = Task {
                            let res = await AIQuotaProviders.installAntigravityCLI()
                            guard !Task.isCancelled else { return }
                            await loadConfiguration()
                            guard !Task.isCancelled else { return }
                            cliBusy = false
                            cliStatusOK = res.ok
                            cliStatusMessage = res.detail
                        }
                    } label: {
                        HStack(spacing: 5) {
                            if cliBusy {
                                ProgressView().controlSize(.small)
                            }
                            Text(cliBusy ? "安装中…" : "一键安装 agy CLI")
                                .font(.system(size: 12, weight: .medium))
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(provider.badgeColor)
                    .disabled(cliBusy)
                } else {
                    Button {
                        cliTask?.cancel()
                        cliBusy = true
                        cliStatusMessage = "正在打开浏览器授权…"
                        cliTask = Task {
                            let ok = await AIQuotaProviders.triggerAntigravityLogin()
                            guard !Task.isCancelled else { return }
                            await MainActor.run {
                                cliBusy = false
                                cliStatusOK = ok
                                cliStatusMessage = ok ? "授权完成，点击「刷新并关闭」即可同步" : "未完成授权，或可直接复用桌面 App 登录态"
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            if cliBusy {
                                ProgressView().controlSize(.small)
                            }
                            Text(cliBusy ? "等待授权…" : "一键登录 / 重新授权")
                                .font(.system(size: 12, weight: .medium))
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(provider.badgeColor)
                    .disabled(cliBusy)
                }

                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(installCmd, forType: .string)
                    cliStatusOK = true
                    cliStatusMessage = "已复制安装命令"
                } label: {
                    Label("复制命令", systemImage: "doc.on.doc")
                        .font(.system(size: 12))
                }
                .buttonStyle(.bordered)
            }
            .controlSize(.regular)

            if let msg = cliStatusMessage {
                Text(msg)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(cliStatusOK ? Color.green : Color.orange)
            }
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
    }

    private func geminiSetupCard(dark: Bool) -> some View {
        let setupCmd = "command -v gemini >/dev/null || npm install -g @google/gemini-cli; gemini"
        return VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 7) {
                Image(systemName: geminiCredExists ? "checkmark.circle.fill" : "terminal.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(geminiCredExists ? Color.green : provider.badgeColor)
                Text(loading ? "正在检查 Gemini CLI…" : (geminiCredExists ? "已检测到 Gemini CLI 登录文件" : (cliInstalled ? "已安装 Gemini CLI，待完成登录" : "未安装 Gemini CLI")))
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
            }

            VStack(alignment: .leading, spacing: 4) {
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

            HStack(spacing: 8) {
                Button {
                    cliTask?.cancel()
                    cliBusy = true
                    cliTask = Task {
                        let executed = await openTerminalWithCommand(setupCmd)
                        guard !Task.isCancelled else { return }
                        await MainActor.run {
                            cliBusy = false
                            cliStatusOK = true
                            cliStatusMessage = executed
                                ? "已在终端打开，完成 Google 登录后点击「刷新并关闭」"
                                : "已复制命令并打开终端，请按 ⌘V 粘贴运行完成登录"
                        }
                    }
                } label: {
                    Text(cliBusy ? "正在打开终端…" : "在终端一键安装并登录")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.borderedProminent)
                .tint(provider.badgeColor)
                .disabled(cliBusy)

                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(setupCmd, forType: .string)
                    cliStatusOK = true
                    cliStatusMessage = "已复制命令"
                } label: {
                    Label("复制命令", systemImage: "doc.on.doc")
                        .font(.system(size: 12))
                }
                .buttonStyle(.bordered)
            }
            .controlSize(.regular)

            if let msg = cliStatusMessage {
                Text(msg)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(cliStatusOK ? Color.green : Color.orange)
            }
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
    }

    private func browserCredentialSetup(dark: Bool) -> some View {
        VStack(alignment: .leading, spacing: 14) {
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
        }
    }

    private func openTerminalWithCommand(_ cmd: String) async -> Bool {
        let escaped = cmd
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = "tell application \"Terminal\"\nactivate\ndo script \"\(escaped)\"\nend tell"
        let ran = await Task.detached(priority: .userInitiated) { () -> Bool in
            guard let apple = NSAppleScript(source: script) else { return false }
            var err: NSDictionary?
            apple.executeAndReturnError(&err)
            return err == nil
        }.value
        guard !Task.isCancelled else { return false }
        if ran { return true }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(cmd, forType: .string)
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"))
        return false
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
        feedbackTask?.cancel()
        feedbackTask = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeInOut(duration: 0.2)) {
                    pasteFeedback = nil
                }
            }
        }
    }
}
