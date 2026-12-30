import Foundation
import SwiftUI

enum AIProviderID: String, CaseIterable, Identifiable, Codable {
    case codex
    case claude
    case antigravity
    case gemini

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .codex:       return "Codex"
        case .claude:      return "Claude"
        case .antigravity: return "Antigravity"
        case .gemini:      return "Gemini"
        }
    }

    var shortCode: String {
        switch self {
        case .codex:       return "Cx"
        case .claude:      return "Cl"
        case .antigravity: return "AG"
        case .gemini:      return "Gm"
        }
    }

    var symbol: String {
        switch self {
        case .codex:       return "terminal.fill"
        case .claude:      return "asterisk"
        case .antigravity: return "sparkle.magnifyingglass"
        case .gemini:      return "sparkles"
        }
    }

    var connectionHint: String {
        switch self {
        case .codex:       return "自动探测本机 Codex 登录态（~/.codex/auth.json）"
        case .claude:      return "自动探测 Claude Code 登录态或粘贴会话凭证"
        case .antigravity: return "通过官方 agy CLI 自动读取实时额度（共享 Antigravity App 登录态）"
        case .gemini:      return "Gemini CLI 登录文件 ~/.gemini/oauth_creds.json"
        }
    }
}

enum AIQuotaConnectionState: Equatable {
    case notDetected
    case detectedOffline(detail: String)
    case connected
    case needsAuth(detail: String)
    case error(detail: String)

    var isVisibleCandidate: Bool {
        switch self {
        case .connected, .detectedOffline, .needsAuth: return true
        case .notDetected, .error: return false
        }
    }

    var hasLivePercentage: Bool {
        if case .connected = self { return true }
        return false
    }
}

enum NotchQuotaMode: String, CaseIterable {
    case combined, fiveHour, weekly

    var title: String {
        switch self {
        case .combined: "合并显示"
        case .fiveHour: "仅 5 小时"
        case .weekly: "仅本周"
        }
    }
}

enum NotchQuotaGauge: Equatable {
    case unavailable
    case single(AIQuotaWindow)
    case selected(AIQuotaWindow)
    case combined(fiveHour: AIQuotaWindow, weekly: AIQuotaWindow)
}

struct AIQuotaWindow: Equatable {
    enum Period: String {
        case fiveHour = "5 小时"
        case weekly = "本周"
    }

    let label: String
    /// Remaining percentage in range 0.0 ... 1.0
    let remainingFraction: Double
    let resetDate: Date?
    // Model buckets (e.g. Pro and Flash) are not time windows.
    var period: Period? = nil

    var remainingPercent: Int {
        // Recover a half-percent boundary lost when dividing by 100 (e.g. 14.5).
        Int((min(1.0, max(0.0, remainingFraction)) * 100.0).nextUp.rounded())
    }

    var shortTag: String {
        let lower = label.lowercased()
        if label.contains("5 小时") || lower.contains("5h") { return "5h" }
        if label.contains("周") || lower.contains("week") { return "周" }
        return label
    }

    var shortCountdown: String? {
        guard let resetDate else { return nil }
        let interval = resetDate.timeIntervalSinceNow
        guard interval > 0 else { return "即将" }
        guard let totalMinutes = Int(exactly: (interval / 60).rounded(.down)) else { return nil }
        if totalMinutes < 60 {
            return "\(max(1, totalMinutes))m"
        }
        let hours = totalMinutes / 60
        let mins = totalMinutes % 60
        if hours < 24 {
            return mins > 0 ? "\(hours)h\(mins)m" : "\(hours)h"
        }
        let days = hours / 24
        let remHours = hours % 24
        return remHours > 0 ? "\(days)天\(remHours)h" : "\(days)天"
    }

    var formattedCountdown: String? {
        guard let text = shortCountdown else { return nil }
        return text == "即将" ? "即将重置" : "\(text) 后重置"
    }
}

struct AIQuotaSnapshot: Identifiable, Equatable {
    let provider: AIProviderID
    let state: AIQuotaConnectionState
    let planName: String?
    let primaryWindow: AIQuotaWindow?
    let secondaryWindow: AIQuotaWindow?
    let updatedAt: Date
    let statusDetail: String?

    var id: AIProviderID { provider }

    /// Primary remaining fraction shown in the compact menu bar capsule.
    var displayFraction: Double? {
        if let primary = primaryWindow { return min(1.0, max(0.0, primary.remainingFraction)) }
        if let secondary = secondaryWindow { return min(1.0, max(0.0, secondary.remainingFraction)) }
        return nil
    }

    var displayPercent: Int? {
        (primaryWindow ?? secondaryWindow)?.remainingPercent
    }

    func notchGauge(mode: NotchQuotaMode) -> NotchQuotaGauge {
        guard state.hasLivePercentage, let first = primaryWindow ?? secondaryWindow else {
            return .unavailable
        }
        // A single limit owns the whole ring, irrespective of the preferred mode.
        guard let a = primaryWindow, let b = secondaryWindow,
              let aPeriod = a.period, let bPeriod = b.period, aPeriod != bPeriod else {
            return .single(first)
        }
        let fiveHour = aPeriod == .fiveHour ? a : b
        let weekly = aPeriod == .weekly ? a : b
        switch mode {
        case .combined: return .combined(fiveHour: fiveHour, weekly: weekly)
        case .fiveHour: return .selected(fiveHour)
        case .weekly: return .selected(weekly)
        }
    }

    var summaryLine: String {
        switch state {
        case .connected:
            if let primary = primaryWindow, let secondary = secondaryWindow {
                let fmt: (AIQuotaWindow) -> String = { w in
                    let cd = w.shortCountdown.map { " (\($0))" } ?? ""
                    return "\(w.shortTag) \(w.remainingPercent)%\(cd)"
                }
                return "\(fmt(primary)) · \(fmt(secondary))"
            }
            var parts: [String] = []
            if let window = primaryWindow ?? secondaryWindow {
                parts.append("\(window.shortTag) 剩 \(window.remainingPercent)%")
            }
            if let cd = primaryWindow?.formattedCountdown ?? secondaryWindow?.formattedCountdown {
                parts.append(cd)
            }
            if parts.isEmpty, let statusDetail { return statusDetail }
            return parts.joined(separator: " · ")
        case .detectedOffline(let detail):
            return detail
        case .needsAuth(let detail):
            return detail
        case .error(let detail):
            return detail
        case .notDetected:
            return "未检测到"
        }
    }

    static func notDetected(_ provider: AIProviderID) -> AIQuotaSnapshot {
        AIQuotaSnapshot(
            provider: provider,
            state: .notDetected,
            planName: nil,
            primaryWindow: nil,
            secondaryWindow: nil,
            updatedAt: .distantPast,
            statusDetail: "未检测到本机登录"
        )
    }
}

enum AIQuotaLevel {
    case normal
    case warning
    case low

    static func classify(fraction: Double, lowThresholdPercent: Int) -> AIQuotaLevel {
        if fraction <= Double(lowThresholdPercent) / 100 { return .low }
        if fraction <= Double(min(50, max(lowThresholdPercent + 15, 30))) / 100 { return .warning }
        return .normal
    }

    func barColor(darkBar: Bool) -> Color {
        switch self {
        case .normal:  return darkBar ? Color.white.opacity(0.92) : Color.black.opacity(0.84)
        case .warning: return Color(red: 0.96, green: 0.72, blue: 0.22)
        case .low:     return Color(red: 1.00, green: 0.38, blue: 0.34)
        }
    }
}
