import Foundation
import SwiftUI
import Combine

@MainActor
final class AIQuotaManager: ObservableObject {
    @Published private(set) var snapshots: [AIProviderID: AIQuotaSnapshot] = [:]
    @Published private(set) var isRefreshing = false
    @Published private(set) var lastRefreshedAt: Date?
    @Published private(set) var enabledProviders: Set<AIProviderID> = Set(AIProviderID.allCases)
    @Published var onlyShowConnected: Bool {
        didSet {
            defaults.set(onlyShowConnected, forKey: "aiQuota.onlyShowConnected")
            onVisibilityChange?()
        }
    }
    @Published var refreshIntervalMinutes: Int {
        didSet {
            defaults.set(refreshIntervalMinutes, forKey: "aiQuota.refreshMinutes")
            rescheduleTimer()
        }
    }
    @Published var lowThresholdPercent: Int {
        didSet {
            defaults.set(lowThresholdPercent, forKey: "aiQuota.lowThreshold")
            onVisibilityChange?()
        }
    }

    var onOpenSettings: (() -> Void)?
    var onVisibilityChange: (() -> Void)?

    private let defaults = UserDefaults.standard
    private var moduleEnabled = false
    private var pollTimer: Timer?
    private var refreshTask: Task<Void, Never>?
    private var refreshToken = UUID()

    init() {
        defaults.register(defaults: [
            "aiQuota.onlyShowConnected": true,
            "aiQuota.refreshMinutes": 5,
            "aiQuota.lowThreshold": 15
        ])
        onlyShowConnected = defaults.bool(forKey: "aiQuota.onlyShowConnected")
        refreshIntervalMinutes = max(1, defaults.integer(forKey: "aiQuota.refreshMinutes"))
        lowThresholdPercent = max(5, min(50, defaults.integer(forKey: "aiQuota.lowThreshold")))

        if let saved = defaults.array(forKey: "aiQuota.enabledProviders") as? [String] {
            enabledProviders = Set(saved.compactMap(AIProviderID.init(rawValue:)))
        } else {
            enabledProviders = Set(AIProviderID.allCases)
        }
    }

    func setEnabled(_ enabled: Bool) {
        guard moduleEnabled != enabled else { return }
        moduleEnabled = enabled
        if enabled {
            refreshNow()
            rescheduleTimer()
        } else {
            stop()
        }
        onVisibilityChange?()
    }

    func stop() {
        moduleEnabled = false
        pollTimer?.invalidate()
        pollTimer = nil
        refreshToken = UUID()
        refreshTask?.cancel()
        refreshTask = nil
        isRefreshing = false
    }

    func isProviderEnabled(_ provider: AIProviderID) -> Bool {
        enabledProviders.contains(provider)
    }

    func setProviderEnabled(_ provider: AIProviderID, enabled: Bool) {
        if enabled {
            enabledProviders.insert(provider)
        } else {
            enabledProviders.remove(provider)
        }
        defaults.set(enabledProviders.map(\.rawValue), forKey: "aiQuota.enabledProviders")
        onVisibilityChange?()
        if enabled && moduleEnabled {
            refreshNow()
        }
    }

    func snapshot(for provider: AIProviderID) -> AIQuotaSnapshot {
        snapshots[provider] ?? .notDetected(provider)
    }

    /// Snapshots actually rendered in the compact menu bar capsule.
    var visibleSnapshots: [AIQuotaSnapshot] {
        guard moduleEnabled else { return [] }
        return AIProviderID.allCases.compactMap { provider in
            guard enabledProviders.contains(provider) else { return nil }
            let snap = snapshot(for: provider)
            if onlyShowConnected {
                // Only show platforms that actually have a live percentage when auto-hiding.
                return snap.state.hasLivePercentage && snap.displayFraction != nil ? snap : nil
            }
            return snap.state.isVisibleCandidate ? snap : nil
        }
    }

    var connectedCount: Int {
        AIProviderID.allCases.filter { enabledProviders.contains($0) && snapshot(for: $0).state.hasLivePercentage }.count
    }

    var statusSummary: String {
        let count = connectedCount
        if count > 0 {
            let parts = visibleSnapshots.compactMap { snap -> String? in
                guard let pct = snap.displayPercent else { return nil }
                return "\(snap.provider.shortCode) \(pct)%"
            }
            return parts.isEmpty ? "已连接 \(count) 个平台" : parts.joined(separator: " · ")
        }
        let detected = AIProviderID.allCases.filter { enabledProviders.contains($0) && snapshot(for: $0).state.isVisibleCandidate }.count
        return detected > 0 ? "已探测 \(detected) 个平台" : "未检测到活跃平台"
    }

    var lastUpdatedLabel: String {
        guard let lastRefreshedAt else { return "尚未同步" }
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        return "更新于 \(df.string(from: lastRefreshedAt))"
    }

    func refreshNow(force: Bool = false) {
        guard moduleEnabled else { return }
        if isRefreshing && !force { return }
        refreshTask?.cancel()
        let token = UUID()
        refreshToken = token
        isRefreshing = true
        refreshTask = Task { [weak self] in
            defer {
                Task { @MainActor [weak self] in
                    guard let self, self.refreshToken == token else { return }
                    self.isRefreshing = false
                    self.refreshTask = nil
                }
            }
            async let codexTask = AIQuotaProviders.fetchCodex()
            async let claudeTask = AIQuotaProviders.fetchClaude()
            async let agTask = AIQuotaProviders.fetchAntigravity()
            async let geminiTask = AIQuotaProviders.fetchGemini()

            let ag = await agTask
            let gemini = await geminiTask
            let codex = await codexTask
            let claude = await claudeTask

            guard !Task.isCancelled, let self, self.refreshToken == token else { return }
            self.snapshots = [
                .codex: codex,
                .claude: claude,
                .antigravity: ag,
                .gemini: gemini
            ]
            self.lastRefreshedAt = Date()
            self.isRefreshing = false
            self.onVisibilityChange?()
        }
    }

    func saveCredential(_ value: String, for provider: AIProviderID) {
        AIQuotaProviders.saveStoredCredential(value, for: provider)
        refreshNow(force: true)
    }

    func clearCredential(for provider: AIProviderID) {
        AIQuotaProviders.deleteStoredCredential(for: provider)
        refreshNow(force: true)
    }

    private func rescheduleTimer() {
        pollTimer?.invalidate()
        pollTimer = nil
        guard moduleEnabled else { return }
        let interval = TimeInterval(max(60, refreshIntervalMinutes * 60))
        pollTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshNow()
            }
        }
    }

    static func selfTest() -> Bool {
        // Verify Antigravity payload parsing
        let agPayload: [String: Any] = [
            "userStatus": [
                "planStatus": ["planInfo": ["planName": "Pro"]],
                "cascadeModelConfigData": [
                    "clientModelConfigs": [
                        ["label": "Gemini 3 Pro", "quotaInfo": ["remainingFraction": 0.86]],
                        ["label": "Claude Sonnet", "quotaInfo": ["remainingFraction": 0.54]]
                    ]
                ]
            ]
        ]
        guard let ag = AIQuotaProviders.parseAntigravityStatus(agPayload),
              ag.state.hasLivePercentage,
              ag.displayPercent == 86,
              ag.secondaryWindow?.remainingPercent == 54 else {
            return false
        }

        // Verify Codex payload parsing
        let codexPayload: [String: Any] = [
            "plan_type": "plus",
            "rate_limit": [
                "primary_window": ["used_percent": 22.0],
                "secondary_window": ["used_percent": 38.0]
            ]
        ]
        let codex = AIQuotaProviders.parseCodexUsage(codexPayload)
        guard codex.state.hasLivePercentage,
              codex.displayPercent == 78,
              codex.secondaryWindow?.remainingPercent == 62 else {
            return false
        }

        // Verify Claude payload parsing
        let claudePayload: [String: Any] = [
            "five_hour": ["utilization": 88.0],
            "seven_day": ["utilization": 66.0]
        ]
        let claude = AIQuotaProviders.parseClaudeUsage(claudePayload)
        guard claude.state.hasLivePercentage,
              claude.displayPercent == 12,
              claude.secondaryWindow?.remainingPercent == 34 else {
            return false
        }

        return true
    }
}
