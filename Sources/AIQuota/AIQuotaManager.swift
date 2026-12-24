import AppKit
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
    @Published var drawerPinnedOpen: Bool {
        didSet {
            defaults.set(drawerPinnedOpen, forKey: "aiQuota.drawerPinnedOpen")
        }
    }

    var onOpenSettings: (() -> Void)?
    var onVisibilityChange: (() -> Void)?

    private let defaults = UserDefaults.standard
    private var moduleEnabled = false
    private var pollTimer: Timer?
    private var wakeObserver: NSObjectProtocol?
    private var refreshTask: Task<Void, Never>?
    private var refreshToken = UUID()

    private static let timeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        return df
    }()

    isolated deinit {
        pollTimer?.invalidate()
        pollTimer = nil
        refreshTask?.cancel()
        refreshTask = nil
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
    }

    init() {
        defaults.register(defaults: [
            "aiQuota.onlyShowConnected": true,
            "aiQuota.refreshMinutes": 5,
            "aiQuota.lowThreshold": 15,
            "aiQuota.drawerPinnedOpen": false
        ])
        onlyShowConnected = defaults.bool(forKey: "aiQuota.onlyShowConnected")
        refreshIntervalMinutes = max(1, defaults.integer(forKey: "aiQuota.refreshMinutes"))
        lowThresholdPercent = max(5, min(50, defaults.integer(forKey: "aiQuota.lowThreshold")))
        drawerPinnedOpen = defaults.bool(forKey: "aiQuota.drawerPinnedOpen")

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
            observeWake()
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
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
        refreshToken = UUID()
        refreshTask?.cancel()
        refreshTask = nil
        isRefreshing = false
    }

    private func observeWake() {
        guard wakeObserver == nil else { return }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshNow(force: true)
            }
        }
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
            refreshNow(force: true)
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
        return "更新于 \(Self.timeFormatter.string(from: lastRefreshedAt))"
    }

    func refreshNow(force: Bool = false) {
        guard moduleEnabled else { return }
        if isRefreshing && !force { return }
        let targets = enabledProviders
        if targets.isEmpty {
            snapshots = [:]
            lastRefreshedAt = Date()
            onVisibilityChange?()
            return
        }
        refreshTask?.cancel()
        let token = UUID()
        refreshToken = token
        isRefreshing = true
        refreshTask = Task { [weak self] in
            var results: [AIProviderID: AIQuotaSnapshot] = [:]
            await withTaskGroup(of: AIQuotaSnapshot.self) { group in
                for provider in targets {
                    group.addTask {
                        switch provider {
                        case .codex:       return await AIQuotaProviders.fetchCodex()
                        case .claude:      return await AIQuotaProviders.fetchClaude()
                        case .antigravity: return await AIQuotaProviders.fetchAntigravity()
                        case .gemini:      return await AIQuotaProviders.fetchGemini()
                        }
                    }
                }
                for await snap in group {
                    results[snap.provider] = snap
                }
            }

            guard let self, self.refreshToken == token else { return }
            self.isRefreshing = false
            self.refreshTask = nil
            guard !Task.isCancelled else { return }
            self.snapshots = results
            self.lastRefreshedAt = Date()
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
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshNow()
            }
        }
        timer.tolerance = interval * 0.1
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    static func selfTest() -> Bool {
        // Verify credential sanitization
        guard AIQuotaProviders.sanitizeCredential("Bearer \"abc\"") == "abc" else {
            return false
        }

        // Verify real `agy usage --json` schema parsing (disabled bucket ignored)
        let agJSON = #"""
        {
          "status": "SUCCESS",
          "command": {
            "name": "usage",
            "data": {
              "groups": [
                {
                  "name": "Gemini Models",
                  "buckets": [
                    {"id": "gemini-weekly", "window": "weekly", "remaining_fraction": 0.237, "reset_time": "2026-12-29T07:11:45Z"},
                    {"id": "gemini-5h", "window": "5h", "remaining_fraction": 0.625, "reset_time": "2026-12-24T10:55:55Z"}
                  ]
                },
                {
                  "name": "Claude and GPT models",
                  "buckets": [
                    {"id": "3p-weekly", "window": "weekly", "remaining_fraction": 0.0, "reset_time": "2026-12-24T15:03:53Z"},
                    {"id": "3p-5h", "window": "5h", "disabled": true, "remaining_fraction": 1.0}
                  ]
                }
              ]
            }
          }
        }
        """#.data(using: .utf8)!
        guard let ag = AIQuotaProviders.parseAntigravityCLIUsage(agJSON),
              ag.state.hasLivePercentage,
              ag.displayPercent == 63,
              ag.primaryWindow?.label == "5 小时",
              ag.secondaryWindow?.remainingPercent == 24,
              ag.secondaryWindow?.label == "本周",
              ag.summaryLine.contains("5h 63%"),
              ag.summaryLine.contains("周 24%") else {
            return false
        }

        // Verify Gemini CLI retrieveUserQuota bucket schema parsing
        let geminiPayload: [String: Any] = [
            "buckets": [
                ["modelId": "gemini-2.5-pro", "remainingFraction": 0.72, "resetTime": "2026-12-25T00:00:00Z"],
                ["modelId": "gemini-2.5-flash", "remainingFraction": 0.91, "resetTime": "2026-12-25T00:00:00Z"]
            ]
        ]
        guard let gemini = AIQuotaProviders.parseGeminiQuota(geminiPayload),
              gemini.state.hasLivePercentage,
              gemini.displayPercent == 72,
              gemini.secondaryWindow?.remainingPercent == 91 else {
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

        // Verify Flash-only Gemini fallback selects Flash (not raw modelId mislabeled as "5h")
        let flashOnly: [String: Any] = [
            "buckets": [
                ["modelId": "gemini-2.5-flash", "remainingFraction": 0.55, "resetTime": "2026-12-25T00:00:00Z"]
            ]
        ]
        guard let flashSnap = AIQuotaProviders.parseGeminiQuota(flashOnly),
              flashSnap.primaryWindow?.label == "Flash",
              flashSnap.primaryWindow?.shortTag == "Flash",
              flashSnap.displayPercent == 55 else {
            return false
        }

        // Verify empty Codex / Claude payloads do not falsely report .connected
        guard !AIQuotaProviders.parseCodexUsage([:]).state.hasLivePercentage,
              !AIQuotaProviders.parseClaudeUsage([:]).state.hasLivePercentage else {
            return false
        }

        // Verify case-insensitive prefix & newline sanitization and notDetected Equatable stability
        guard AIQuotaProviders.sanitizeCredential("COOKIE: \"a=1; b=2\"\r\n") == "a=1; b=2",
              AIQuotaProviders.sanitizeCredential("AUTHORIZATION: Bearer tok_123\n") == "tok_123",
              AIQuotaSnapshot.notDetected(.codex) == AIQuotaSnapshot.notDetected(.codex),
              !AIQuotaProviders.isValidEndpoint("file://127.0.0.1/etc/passwd"),
              AIQuotaProviders.isValidEndpoint("https://example.com/usage"),
              AIQuotaProviders.isValidEndpoint("http://127.0.0.1:8080/usage") else {
            return false
        }

        return true
    }
}
