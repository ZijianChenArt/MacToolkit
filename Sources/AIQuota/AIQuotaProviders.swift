import AppKit
import Foundation
import Security

enum AIQuotaProviders {
    private static let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 6
        cfg.timeoutIntervalForResource = 8
        cfg.httpCookieAcceptPolicy = .never
        cfg.urlCache = nil
        return URLSession(configuration: cfg)
    }()

    static func parseDate(_ value: Any?) -> Date? {
        if let num = value as? Double {
            return num > 10_000_000_000 ? Date(timeIntervalSince1970: num / 1000.0) : Date(timeIntervalSince1970: num)
        }
        if let num = value as? Int {
            let d = Double(num)
            return d > 10_000_000_000 ? Date(timeIntervalSince1970: d / 1000.0) : Date(timeIntervalSince1970: d)
        }
        guard let str = value as? String, !str.isEmpty else { return nil }
        let frac = ISO8601DateFormatter()
        frac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = frac.date(from: str) { return d }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: str)
    }

    // MARK: - Keychain storage for optional local session keys

    static func loadStoredCredential(for provider: AIProviderID) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "local.chen.mactoolkit.aiquota",
            kSecAttrAccount as String: provider.rawValue,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let str = String(data: data, encoding: .utf8),
              !str.isEmpty else {
            return nil
        }
        return str
    }

    static func sanitizeCredential(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.count >= 2 && ((s.hasPrefix("\"") && s.hasSuffix("\"")) || (s.hasPrefix("'") && s.hasSuffix("'"))) {
            s.removeFirst()
            s.removeLast()
            s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        for prefix in ["Cookie:", "cookie:", "Authorization:", "authorization:"] {
            if s.hasPrefix(prefix) {
                s = String(s.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        if s.lowercased().hasPrefix("bearer ") {
            s = String(s.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return s
    }

    private static func looksLikeCookie(_ value: String) -> Bool {
        value.contains("=") && (
            value.contains(";") ||
            value.hasPrefix("__Secure-") ||
            value.hasPrefix("sessionKey") ||
            value.hasPrefix("oai-")
        )
    }

    static func saveStoredCredential(_ value: String, for provider: AIProviderID) {
        deleteStoredCredential(for: provider)
        let cleaned = sanitizeCredential(value)
        guard let data = cleaned.data(using: .utf8), !data.isEmpty else { return }
        let attrs: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "local.chen.mactoolkit.aiquota",
            kSecAttrAccount as String: provider.rawValue,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlocked
        ]
        SecItemAdd(attrs as CFDictionary, nil)
    }

    static func deleteStoredCredential(for provider: AIProviderID) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "local.chen.mactoolkit.aiquota",
            kSecAttrAccount as String: provider.rawValue
        ]
        SecItemDelete(query as CFDictionary)
    }

    static func hasStoredCredential(for provider: AIProviderID) -> Bool {
        loadStoredCredential(for: provider) != nil
    }

    // MARK: - Optional custom endpoint (configured by user in Settings if desired)

    static func usageEndpoint(for provider: AIProviderID) -> URL? {
        let key = "aiQuota.endpoint.\(provider.rawValue)"
        guard let raw = UserDefaults.standard.string(forKey: key)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              let url = URL(string: raw),
              url.scheme == "https" || url.host == "127.0.0.1" else {
            return nil
        }
        return url
    }

    // MARK: - Codex

    static func fetchCodex() async -> AIQuotaSnapshot {
        let defaultURL = URL(string: "https://chatgpt.com/backend-api/wham/usage")!
        let authURL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".codex/auth.json")

        if let stored = loadStoredCredential(for: .codex), !stored.isEmpty {
            let url = usageEndpoint(for: .codex) ?? defaultURL
            let isCookie = looksLikeCookie(stored)
            return await fetchJSONUsage(
                for: .codex,
                url: url,
                bearer: isCookie ? nil : stored,
                cookie: isCookie ? stored : nil,
                userAgent: "codex-cli"
            )
        }

        guard FileManager.default.fileExists(atPath: authURL.path) else {
            return .notDetected(.codex)
        }

        guard let data = try? Data(contentsOf: authURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return AIQuotaSnapshot(
                provider: .codex,
                state: .detectedOffline(detail: "已检测到 Codex（读取凭证失败）"),
                planName: nil, primaryWindow: nil, secondaryWindow: nil,
                updatedAt: Date(), statusDetail: nil
            )
        }

        let tokens = json["tokens"] as? [String: Any]
        let accessToken = (tokens?["access_token"] as? String) ?? (json["OPENAI_API_KEY"] as? String)
        let accountId = tokens?["account_id"] as? String

        guard let token = accessToken, !token.isEmpty else {
            return AIQuotaSnapshot(
                provider: .codex,
                state: .needsAuth(detail: "请在 Codex 重新登录"),
                planName: nil, primaryWindow: nil, secondaryWindow: nil,
                updatedAt: Date(), statusDetail: nil
            )
        }

        let url = usageEndpoint(for: .codex) ?? defaultURL
        return await fetchJSONUsage(
            for: .codex,
            url: url,
            bearer: token,
            cookie: nil,
            extraHeader: accountId.map { ("ChatGPT-Account-Id", $0) },
            userAgent: "codex-cli"
        )
    }

    // MARK: - Claude

    static func fetchClaude() async -> AIQuotaSnapshot {
        let credURL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".claude/.credentials.json")
        var oauthToken: String?
        if let data = try? Data(contentsOf: credURL),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let oauth = json["claudeAiOauth"] as? [String: Any],
           let token = oauth["accessToken"] as? String, !token.isEmpty {
            oauthToken = token
        }

        let storedCookie = loadStoredCredential(for: .claude)

        if let url = usageEndpoint(for: .claude), (oauthToken != nil || storedCookie != nil) {
            return await fetchJSONUsage(for: .claude, url: url, bearer: oauthToken, cookie: storedCookie)
        }

        let claudeDir = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".claude")
        if oauthToken != nil || storedCookie != nil {
            return AIQuotaSnapshot(
                provider: .claude,
                state: .detectedOffline(detail: "已检测到本机 Claude 登录"),
                planName: nil, primaryWindow: nil, secondaryWindow: nil,
                updatedAt: Date(), statusDetail: nil
            )
        }
        if FileManager.default.fileExists(atPath: claudeDir.path) {
            return AIQuotaSnapshot(
                provider: .claude,
                state: .detectedOffline(detail: "已检测到 Claude Code"),
                planName: nil, primaryWindow: nil, secondaryWindow: nil,
                updatedAt: Date(), statusDetail: nil
            )
        }
        return .notDetected(.claude)
    }

    // MARK: - Antigravity (zero-config local 127.0.0.1 language server probe)

    static func fetchAntigravity() async -> AIQuotaSnapshot {
        if let live = await probeAntigravityLocalServer() {
            return live
        }

        let isRunning = await MainActor.run {
            NSWorkspace.shared.runningApplications.contains { app in
                let bid = (app.bundleIdentifier ?? "").lowercased()
                let name = (app.localizedName ?? "").lowercased()
                return bid.contains("antigravity") || name.contains("antigravity")
            }
        }

        if isRunning {
            return AIQuotaSnapshot(
                provider: .antigravity,
                state: .detectedOffline(detail: "Antigravity 运行中（官方暂未公开额度接口）"),
                planName: nil, primaryWindow: nil, secondaryWindow: nil,
                updatedAt: Date(), statusDetail: nil
            )
        }

        let brainURL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".gemini/antigravity/brain")
        if FileManager.default.fileExists(atPath: brainURL.path) {
            return AIQuotaSnapshot(
                provider: .antigravity,
                state: .detectedOffline(detail: "Antigravity 未运行"),
                planName: nil, primaryWindow: nil, secondaryWindow: nil,
                updatedAt: Date(), statusDetail: nil
            )
        }

        return .notDetected(.antigravity)
    }

    private static func probeAntigravityLocalServer() async -> AIQuotaSnapshot? {
        guard let cmdOutput = runLocalCommand("/usr/bin/pgrep", args: ["-fl", "language_server"]),
              let matchLine = cmdOutput.split(separator: "\n").first(where: {
                  $0.localizedCaseInsensitiveContains("antigravity")
              }) else {
            return nil
        }

        let line = String(matchLine)
        let pid = line.trimmingCharacters(in: .whitespaces).split(separator: " ").first.map(String.init) ?? ""
        guard !pid.isEmpty, let csrf = extractFlagValue(from: line, flag: "--csrf_token"), !csrf.isEmpty else {
            return nil
        }

        guard let lsofOutput = runLocalCommand("/usr/sbin/lsof", args: ["-nP", "-a", "-p", pid, "-iTCP", "-sTCP:LISTEN"]) else {
            return nil
        }

        for port in extractListeningPorts(from: lsofOutput) {
            if let snapshot = await queryAntigravityPort(port: port, csrfToken: csrf) {
                return snapshot
            }
        }
        return nil
    }

    private static func queryAntigravityPort(port: Int, csrfToken: String) async -> AIQuotaSnapshot? {
        for scheme in ["http", "https"] {
            var comps = URLComponents()
            comps.scheme = scheme
            comps.host = "127.0.0.1"
            comps.port = port
            comps.path = "/exa.language_server_pb.LanguageServerService/GetUserStatus"
            guard let url = comps.url else { continue }

            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 2.0
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
            req.setValue(csrfToken, forHTTPHeaderField: "X-Codeium-Csrf-Token")
            req.httpBody = #"{"metadata":{"ideName":"antigravity","extensionName":"antigravity","locale":"en"}}"#.data(using: .utf8)

            let localSession = scheme == "https" ? makeLoopbackSession() : session
            do {
                let (data, resp) = try await localSession.data(for: req)
                guard (resp as? HTTPURLResponse)?.statusCode == 200,
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let parsed = parseAntigravityStatus(obj) else {
                    continue
                }
                return parsed
            } catch {
                continue
            }
        }
        return nil
    }

    static func parseAntigravityStatus(_ obj: [String: Any]) -> AIQuotaSnapshot? {
        let userStatus = obj["userStatus"] as? [String: Any] ?? obj
        let cascade = userStatus["cascadeModelConfigData"] as? [String: Any]
        guard let configs = cascade?["clientModelConfigs"] as? [[String: Any]], !configs.isEmpty else {
            return nil
        }

        var geminiMin: AIQuotaWindow?
        var otherMin: AIQuotaWindow?

        for cfg in configs {
            let label = (cfg["label"] as? String) ?? ""
            guard let quota = cfg["quotaInfo"] as? [String: Any],
                  let frac = (quota["remainingFraction"] as? Double) ?? (quota["remainingFraction"] as? Int).map(Double.init) else {
                continue
            }
            let reset = parseDate(quota["resetTime"])
            let clamped = max(0.0, min(1.0, frac))
            let win = AIQuotaWindow(
                label: label.localizedCaseInsensitiveContains("gemini") ? "Gemini" : "Claude / GPT",
                remainingFraction: clamped,
                resetDate: reset
            )
            if label.localizedCaseInsensitiveContains("gemini") {
                if geminiMin == nil || clamped < geminiMin!.remainingFraction {
                    geminiMin = win
                }
            } else {
                if otherMin == nil || clamped < otherMin!.remainingFraction {
                    otherMin = win
                }
            }
        }

        guard geminiMin != nil || otherMin != nil else { return nil }
        let plan = (userStatus["planStatus"] as? [String: Any])?["planInfo"] as? [String: Any]
        let planName = plan?["planName"] as? String
        return AIQuotaSnapshot(
            provider: .antigravity,
            state: .connected,
            planName: planName,
            primaryWindow: geminiMin ?? otherMin,
            secondaryWindow: geminiMin != nil ? otherMin : nil,
            updatedAt: Date(),
            statusDetail: nil
        )
    }

    // MARK: - Gemini (independent from Antigravity)

    static func fetchGemini() async -> AIQuotaSnapshot {
        if let url = usageEndpoint(for: .gemini),
           let stored = loadStoredCredential(for: .gemini), !stored.isEmpty {
            let isCookie = looksLikeCookie(stored)
            return await fetchJSONUsage(
                for: .gemini,
                url: url,
                bearer: isCookie ? nil : stored,
                cookie: isCookie ? stored : nil
            )
        }

        let oauthURL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".gemini/oauth_creds.json")
        let appRunning = await MainActor.run {
            NSWorkspace.shared.runningApplications.contains { app in
                let bid = (app.bundleIdentifier ?? "").lowercased()
                let name = (app.localizedName ?? "").lowercased()
                return bid.contains("gemini") || name == "gemini"
            }
        }

        if appRunning || FileManager.default.fileExists(atPath: oauthURL.path) || hasStoredCredential(for: .gemini) {
            return AIQuotaSnapshot(
                provider: .gemini,
                state: .detectedOffline(detail: "已检测到 Gemini（Google 暂未公开独立额度接口）"),
                planName: nil, primaryWindow: nil, secondaryWindow: nil,
                updatedAt: Date(), statusDetail: nil
            )
        }

        return .notDetected(.gemini)
    }

    // MARK: - Generic JSON usage fetch & parser

    private static func fetchJSONUsage(
        for provider: AIProviderID,
        url: URL,
        bearer: String?,
        cookie: String?,
        extraHeader: (String, String)? = nil,
        userAgent: String? = nil
    ) async -> AIQuotaSnapshot {
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let userAgent, !userAgent.isEmpty {
            req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        }
        if let bearer = bearer.map(sanitizeCredential), !bearer.isEmpty {
            req.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        }
        if let cookie = cookie.map(sanitizeCredential), !cookie.isEmpty {
            req.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        if let extraHeader {
            req.setValue(extraHeader.1, forHTTPHeaderField: extraHeader.0)
        }

        do {
            let (data, resp) = try await session.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 401 || code == 403 {
                return AIQuotaSnapshot(
                    provider: provider,
                    state: .needsAuth(detail: "\(provider.displayName) 登录已过期（HTTP \(code)）"),
                    planName: nil, primaryWindow: nil, secondaryWindow: nil,
                    updatedAt: Date(), statusDetail: nil
                )
            }
            guard code == 200,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return AIQuotaSnapshot(
                    provider: provider,
                    state: .detectedOffline(detail: "\(provider.displayName) 已登录（接口返回 HTTP \(code)）"),
                    planName: nil, primaryWindow: nil, secondaryWindow: nil,
                    updatedAt: Date(), statusDetail: nil
                )
            }
            return provider == .codex ? parseCodexUsage(obj) : parseClaudeUsage(obj)
        } catch let err as URLError where err.code == .timedOut {
            return AIQuotaSnapshot(
                provider: provider,
                state: .detectedOffline(detail: "网络超时"),
                planName: nil, primaryWindow: nil, secondaryWindow: nil,
                updatedAt: Date(), statusDetail: nil
            )
        } catch {
            return AIQuotaSnapshot(
                provider: provider,
                state: .detectedOffline(detail: "网络不可用"),
                planName: nil, primaryWindow: nil, secondaryWindow: nil,
                updatedAt: Date(), statusDetail: nil
            )
        }
    }

    static func parseCodexUsage(_ obj: [String: Any]) -> AIQuotaSnapshot {
        let plan = (obj["plan_type"] as? String)?.capitalized
        let rateLimit = obj["rate_limit"] as? [String: Any]
        let primary = parseUsedPercentWindow(rateLimit?["primary_window"] as? [String: Any], key: "used_percent", resetKey: "reset_at", label: "5 小时")
        let secondary = parseUsedPercentWindow(rateLimit?["secondary_window"] as? [String: Any], key: "used_percent", resetKey: "reset_at", label: "本周")
        return AIQuotaSnapshot(
            provider: .codex,
            state: .connected,
            planName: plan,
            primaryWindow: primary,
            secondaryWindow: secondary,
            updatedAt: Date(),
            statusDetail: primary == nil && secondary == nil ? "已连接" : nil
        )
    }

    static func parseClaudeUsage(_ obj: [String: Any]) -> AIQuotaSnapshot {
        let fiveHour = parseUsedPercentWindow(obj["five_hour"] as? [String: Any], key: "utilization", resetKey: "resets_at", label: "5 小时")
        let sevenDay = parseUsedPercentWindow(obj["seven_day"] as? [String: Any], key: "utilization", resetKey: "resets_at", label: "本周")
        return AIQuotaSnapshot(
            provider: .claude,
            state: .connected,
            planName: nil,
            primaryWindow: fiveHour,
            secondaryWindow: sevenDay,
            updatedAt: Date(),
            statusDetail: fiveHour == nil && sevenDay == nil ? "已连接" : nil
        )
    }

    private static func parseUsedPercentWindow(_ dict: [String: Any]?, key: String, resetKey: String, label: String) -> AIQuotaWindow? {
        guard let dict,
              let usedPct = (dict[key] as? Double) ?? (dict[key] as? Int).map(Double.init) else {
            return nil
        }
        let remaining = max(0.0, min(1.0, 1.0 - (usedPct / 100.0)))
        return AIQuotaWindow(label: label, remainingFraction: remaining, resetDate: parseDate(dict[resetKey]))
    }

    // MARK: - Subprocess helpers

    private static func runLocalCommand(_ launchPath: String, args: [String], timeout: TimeInterval = 2.5) -> String? {
        guard FileManager.default.isExecutableFile(atPath: launchPath) else { return nil }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: launchPath)
        proc.arguments = args
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
        } catch {
            return nil
        }

        let killItem = DispatchWorkItem {
            if proc.isRunning { proc.terminate() }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: killItem)
        defer { killItem.cancel() }

        // Drain stdout before waitUntilExit() to prevent 64 KB pipe buffer deadlocks.
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func extractFlagValue(from line: String, flag: String) -> String? {
        let parts = line.split(separator: " ").map(String.init)
        for (i, part) in parts.enumerated() {
            if part == flag, i + 1 < parts.count {
                return parts[i + 1]
            }
            if part.hasPrefix(flag + "=") {
                return String(part.dropFirst(flag.count + 1))
            }
        }
        return nil
    }

    private static func extractListeningPorts(from lsofOutput: String) -> [Int] {
        var ports: [Int] = []
        for line in lsofOutput.split(separator: "\n") {
            let s = String(line)
            guard s.contains("LISTEN"), let colonIdx = s.lastIndex(of: ":") else { continue }
            let tail = s[s.index(after: colonIdx)...]
            let digits = tail.prefix(while: { $0.isNumber })
            if let p = Int(digits), (1024...65535).contains(p), !ports.contains(p) {
                ports.append(p)
            }
        }
        return ports
    }

    private static func makeLoopbackSession() -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 2.0
        cfg.timeoutIntervalForResource = 2.5
        return URLSession(configuration: cfg, delegate: LoopbackTrustDelegate(), delegateQueue: nil)
    }
}

private final class LoopbackTrustDelegate: NSObject, URLSessionDelegate {
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if challenge.protectionSpace.host == "127.0.0.1",
           let trust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }
}
