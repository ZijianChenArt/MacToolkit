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
        case .gemini:      return "通过 Gemini CLI（~/.gemini/oauth_creds.json）读取额度"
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

struct AIQuotaWindow: Equatable {
    let label: String
    /// Remaining percentage in range 0.0 ... 1.0
    let remainingFraction: Double
    let resetDate: Date?

    var remainingPercent: Int {
        Int((min(1.0, max(0.0, remainingFraction)) * 100.0).rounded())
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
        let totalMinutes = Int(interval / 60)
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
        guard let resetDate else { return nil }
        let interval = resetDate.timeIntervalSinceNow
        guard interval > 0 else { return "即将重置" }
        let totalMinutes = Int(interval / 60)
        if totalMinutes < 60 {
            return "\(max(1, totalMinutes))m 后重置"
        }
        let hours = totalMinutes / 60
        let mins = totalMinutes % 60
        if hours < 24 {
            return mins > 0 ? "\(hours)h\(mins)m 后重置" : "\(hours)h 后重置"
        }
        let days = hours / 24
        let remHours = hours % 24
        return remHours > 0 ? "\(days)天\(remHours)h 后重置" : "\(days)天 后重置"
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
        guard let f = displayFraction else { return nil }
        return Int((f * 100.0).rounded())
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
            if let pct = displayPercent {
                parts.append("剩 \(pct)%")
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
        let pct = fraction * 100.0
        if pct <= Double(lowThresholdPercent) { return .low }
        if pct <= Double(min(50, max(lowThresholdPercent + 15, 30))) { return .warning }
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
