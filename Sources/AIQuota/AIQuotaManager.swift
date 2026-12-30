import AppKit
import Foundation
import SwiftUI
import Combine

@MainActor
final class AIQuotaManager: ObservableObject {
    // Notify once per state transition. Every objectWillChange also refreshes
    // the shelf badges and the currently visible canvas on the next main turn.
    private(set) var snapshots: [AIProviderID: AIQuotaSnapshot] = [:]
    var isRefreshing: Bool { !refreshTasks.isEmpty }
    private(set) var lastRefreshedAt: Date?
    private(set) var enabledProviders: Set<AIProviderID> = Set(AIProviderID.allCases)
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
    // Read by the shelf only when deciding which drawer to open next.
    var drawerPinnedOpen: Bool {
        didSet {
            guard drawerPinnedOpen != oldValue else { return }
            defaults.set(drawerPinnedOpen, forKey: "aiQuota.drawerPinnedOpen")
        }
    }

    var onOpenSettings: (() -> Void)?
    var onVisibilityChange: (() -> Void)?

    private let defaults = UserDefaults.standard
    private var moduleEnabled = false
    private var pollTimer: Timer?
    private var wakeObserver: NSObjectProtocol?
    private var refreshTasks: [AIProviderID: Task<Void, Never>] = [:]
    private var refreshingAll = false
    private var pendingResults: [AIProviderID: AIQuotaSnapshot] = [:]
    private var publishTask: Task<Void, Never>?

    private static let timeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        return df
    }()

    isolated deinit {
        pollTimer?.invalidate()
        pollTimer = nil
        refreshTasks.values.forEach { $0.cancel() }
        publishTask?.cancel()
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
        guard enabled else { stop(); return }
        moduleEnabled = true
        observeWake()
        refreshNow()
        rescheduleTimer()
    }

    func stop() {
        guard moduleEnabled else { return }
        objectWillChange.send()
        moduleEnabled = false
        pollTimer?.invalidate()
        pollTimer = nil
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
        refreshTasks.values.forEach { $0.cancel() }
        refreshTasks.removeAll()
        refreshingAll = false
        pendingResults.removeAll()
        publishTask?.cancel()
        publishTask = nil
        snapshots.removeAll()
        lastRefreshedAt = nil
        onVisibilityChange?()
    }

    private func observeWake() {
        guard wakeObserver == nil else { return }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshNow()
            }
        }
    }

    func isProviderEnabled(_ provider: AIProviderID) -> Bool {
        enabledProviders.contains(provider)
    }

    func setProviderEnabled(_ provider: AIProviderID, enabled: Bool) {
        guard enabledProviders.contains(provider) != enabled else { return }
        objectWillChange.send()
        if enabled {
            enabledProviders.insert(provider)
            if moduleEnabled { startRefresh(for: provider) }
        } else {
            enabledProviders.remove(provider)
            refreshTasks.removeValue(forKey: provider)?.cancel()
            pendingResults[provider] = nil
            snapshots[provider] = nil
            if !isRefreshing { applyPendingResults() }
            if enabledProviders.isEmpty { lastRefreshedAt = nil }
        }
        if enabledProviders.isEmpty || pollTimer == nil { rescheduleTimer() }
        defaults.set(enabledProviders.map(\.rawValue), forKey: "aiQuota.enabledProviders")
        onVisibilityChange?()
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
        guard !enabledProviders.isEmpty else { return "未启用任何平台" }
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

    func refreshNow() {
        guard moduleEnabled, !enabledProviders.isEmpty, !refreshingAll else { return }
        // A one-platform configuration refresh must not skip the next scheduled poll.
        let targets = enabledProviders.subtracting(refreshTasks.keys).subtracting(pendingResults.keys)
        guard !targets.isEmpty else { return }
        if !isRefreshing { objectWillChange.send() }
        refreshingAll = true
        for provider in targets { startRefresh(for: provider) }
    }

    func refreshAfterConfiguration(for provider: AIProviderID) {
        guard moduleEnabled, enabledProviders.contains(provider) else { return }
        objectWillChange.send()
        startRefresh(for: provider)
    }

    private func startRefresh(for provider: AIProviderID) {
        refreshTasks[provider]?.cancel()
        pendingResults[provider] = nil
        refreshTasks[provider] = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let result: AIQuotaSnapshot
            switch provider {
            case .codex:       result = await AIQuotaProviders.fetchCodex()
            case .claude:      result = await AIQuotaProviders.fetchClaude()
            case .antigravity: result = await AIQuotaProviders.fetchAntigravity()
            case .gemini:      result = await AIQuotaProviders.fetchGemini()
            }
            // A replaced request may still return after its successor.
            guard let self, !Task.isCancelled else { return }
            self.receive(result)
        }
    }

    private func receive(_ result: AIQuotaSnapshot) {
        let isLast = refreshTasks.count == 1
        if isLast { objectWillChange.send() }
        refreshTasks[result.provider] = nil
        pendingResults[result.provider] = result
        if isLast {
            applyPendingResults()
            onVisibilityChange?()
        } else if publishTask == nil {
            // Combine near-simultaneous responses without waiting for a slow CLI.
            publishTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, !Task.isCancelled else { return }
                self.publishTask = nil
                guard !self.pendingResults.isEmpty else { return }
                self.objectWillChange.send()
                self.applyPendingResults()
                self.onVisibilityChange?()
            }
        }
    }

    private func applyPendingResults() {
        if !isRefreshing { refreshingAll = false }
        publishTask?.cancel()
        publishTask = nil
        guard !pendingResults.isEmpty else { return }
        snapshots.merge(pendingResults) { _, new in new }
        pendingResults.removeAll()
        lastRefreshedAt = Date()
    }

    private func rescheduleTimer() {
        pollTimer?.invalidate()
        pollTimer = nil
        guard moduleEnabled, !enabledProviders.isEmpty else { return }
        let interval = TimeInterval(max(1, refreshIntervalMinutes)) * 60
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

        let weeklyOnly = AIQuotaProviders.parseCodexUsage([
            "rate_limit": ["primary_window": ["limit_window_seconds": 604_800, "used_percent": 47]],
            "credits": ["balance": 0]
        ])
        let swapped = AIQuotaProviders.parseCodexUsage(["rate_limit": [
            "primary_window": ["limit_window_seconds": 604_800, "used_percent": 47],
            "secondary_window": ["limit_window_seconds": 18_000, "used_percent": 0]
        ]])
        guard case .single(let week) = weeklyOnly.notchGauge(mode: .combined),
              week.period == .weekly, week.remainingPercent == 53,
              weeklyOnly.notchGauge(mode: .fiveHour) == .single(week),
              case .combined(let short, let long) = swapped.notchGauge(mode: .combined),
              short.remainingPercent == 100, long == week,
              swapped.notchGauge(mode: .weekly) == .selected(long),
              swapped.notchGauge(mode: .fiveHour) == .selected(short),
              case .combined = codex.notchGauge(mode: .combined),
              case .combined = ag.notchGauge(mode: .combined),
              case .single = gemini.notchGauge(mode: .combined),
              AIQuotaSnapshot.notDetected(.codex).notchGauge(mode: .combined) == .unavailable else {
            return false
        }

        // Verify Claude payload parsing
        let claudePayload: [String: Any] = [
            "five_hour": ["utilization": 88.0],
            "seven_day": ["utilization": 66.0]
        ]
        let claude = AIQuotaProviders.parseClaudeUsage(claudePayload)
        guard claude.state.hasLivePercentage,
              case .combined = claude.notchGauge(mode: .combined),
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

        // NSNumber bridges JSON booleans to 0/1. Neither type confusion nor
        // an unrepresentable reset date should produce an active quota.
        let boolValue = NSNumber(value: true)
        guard !AIQuotaProviders.parseClaudeUsage(["five_hour": ["utilization": boolValue]]).state.hasLivePercentage,
              AIQuotaProviders.parseGeminiQuota(["buckets": [["remainingFraction": boolValue]]]) == nil,
              AIQuotaProviders.parseDate(1e100) == nil else { return false }

        let boundary = AIQuotaProviders.parseCodexUsage(["rate_limit": ["primary_window": ["used_percent": 85]]])
        let weekly = AIQuotaProviders.parseClaudeUsage(["seven_day": ["utilization": 85.5]])
        guard let remaining = boundary.displayFraction,
              AIQuotaLevel.classify(fraction: remaining, lowThresholdPercent: 15) == .low,
              case .single(let onlyWeek) = weekly.notchGauge(mode: .combined),
              onlyWeek.period == .weekly,
              weekly.displayPercent == 15, weekly.summaryLine.contains("周") else { return false }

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
