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

    // JSON booleans also bridge to NSNumber. Treat them as missing data.
    private static func number(_ value: Any?) -> Double? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
              n.doubleValue.isFinite else { return nil }
        return n.doubleValue
    }

    static func parseDate(_ value: Any?) -> Date? {
        if let num = number(value) {
            let seconds = num > 10_000_000_000 ? num / 1000.0 : num
            guard seconds > 0, seconds < Date.distantFuture.timeIntervalSince1970 else { return nil }
            return Date(timeIntervalSince1970: seconds)
        }
        guard let str = value as? String, !str.isEmpty else { return nil }
        if let d = try? Date(str, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) { return d }
        return try? Date(str, strategy: .iso8601)
    }

    // MARK: - Keychain storage for optional local session keys

    // Read and write each provider's endpoint and credential as a pair. Keep
    // synchronous Keychain calls off the UI and Swift's cooperative task pool.
    private static let configQueues = Dictionary(uniqueKeysWithValues: AIProviderID.allCases.map {
        ($0, DispatchQueue(label: "local.chen.mactoolkit.aiquota.config.\($0.rawValue)", qos: .userInitiated))
    })

    private static func withConfiguration<T>(for provider: AIProviderID, _ block: @escaping () -> T) async -> T {
        await withCheckedContinuation { continuation in
            configQueues[provider]!.async { continuation.resume(returning: block()) }
        }
    }

    private static func readConfiguration(for provider: AIProviderID) async -> (endpoint: URL?, credential: String?)? {
        await withConfiguration(for: provider) {
            let endpoint = usageEndpoint(for: provider)
            if provider == .gemini && endpoint == nil { return (nil, nil) }
            var query = credentialQuery(for: provider)
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: AnyObject?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            if status == errSecItemNotFound { return (endpoint, nil) }
            guard status == errSecSuccess, let data = result as? Data,
                  let str = String(data: data, encoding: .utf8), !str.isEmpty else {
                // Never substitute a local login at a custom endpoint on access failure.
                return endpoint == nil ? (nil, nil) : nil
            }
            return (endpoint, str)
        }
    }

    private static func credentialUnavailable(_ provider: AIProviderID) -> AIQuotaSnapshot {
        AIQuotaSnapshot(
            provider: provider, state: .needsAuth(detail: "无法读取钥匙串，请检查访问权限后重试"),
            planName: nil, primaryWindow: nil, secondaryWindow: nil, updatedAt: Date(), statusDetail: nil
        )
    }

    static func sanitizeCredential(_ raw: String) -> String {
        func stripQuotes(_ str: String) -> String {
            var v = str.replacingOccurrences(of: "\r", with: "")
                .replacingOccurrences(of: "\n", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if v.count >= 2 && ((v.hasPrefix("\"") && v.hasSuffix("\"")) || (v.hasPrefix("'") && v.hasSuffix("'"))) {
                v.removeFirst()
                v.removeLast()
                v = v.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return v
        }
        var s = stripQuotes(raw)
        var changed = true
        while changed {
            changed = false
            let lower = s.lowercased()
            for prefix in ["cookie:", "authorization:", "bearer "] {
                if lower.hasPrefix(prefix) {
                    s = String(s.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                    changed = true
                }
            }
        }
        return stripQuotes(s)
    }

    private static func looksLikeCookie(_ value: String) -> Bool {
        value.contains("=") && (
            value.contains(";") ||
            value.hasPrefix("__Secure-") ||
            value.hasPrefix("sessionKey") ||
            value.hasPrefix("oai-")
        )
    }

    private static func credentialQuery(for provider: AIProviderID) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "local.chen.mactoolkit.aiquota",
            kSecAttrAccount as String: provider.rawValue
        ]
    }

    static func saveStoredCredential(_ value: String, for provider: AIProviderID) -> Bool {
        let data = Data(sanitizeCredential(value).utf8)
        guard !data.isEmpty else { return false }
        var query = credentialQuery(for: provider)
        let changes = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
        guard status == errSecItemNotFound else { return status == errSecSuccess }
        query[kSecValueData as String] = data
        query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }

    static func deleteStoredCredential(for provider: AIProviderID) -> Bool {
        let status = SecItemDelete(credentialQuery(for: provider) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    static func hasStoredCredential(for provider: AIProviderID) -> Bool {
        SecItemCopyMatching(credentialQuery(for: provider) as CFDictionary, nil) == errSecSuccess
    }

    // MARK: - Optional custom endpoint (configured by user in Settings if desired)

    static func isValidEndpoint(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased(), !host.isEmpty else {
            return false
        }
        if scheme == "https" { return true }
        return scheme == "http" && (host == "127.0.0.1" || host == "localhost")
    }

    static func updateConfiguration(for provider: AIProviderID, endpoint: String, credential: String, clear: Bool) async -> String? {
        guard provider != .antigravity else { return nil }
        return await withConfiguration(for: provider) {
            let key = "aiQuota.endpoint.\(provider.rawValue)"
            if clear {
                guard deleteStoredCredential(for: provider) else { return "无法清除钥匙串凭证，配置未更改。" }
                UserDefaults.standard.removeObject(forKey: key)
                return nil
            }
            let address = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
            guard address.isEmpty || isValidEndpoint(address) else { return "请检查接口地址。" }
            if !credential.isEmpty {
                guard !sanitizeCredential(credential).isEmpty else { return "请输入有效凭证，或将输入框留空。" }
                guard saveStoredCredential(credential, for: provider) else { return "无法保存到钥匙串，请检查访问权限后重试。" }
            } else if provider == .gemini, !address.isEmpty, !hasStoredCredential(for: provider) {
                return "使用 Gemini 自定义接口时，请填写该接口的凭证。"
            }
            if address.isEmpty {
                UserDefaults.standard.removeObject(forKey: key)
            } else {
                UserDefaults.standard.set(address, forKey: key)
            }
            return nil
        }
    }

    private static func usageEndpoint(for provider: AIProviderID) -> URL? {
        let key = "aiQuota.endpoint.\(provider.rawValue)"
        guard let raw = UserDefaults.standard.string(forKey: key)?.trimmingCharacters(in: .whitespacesAndNewlines),
              isValidEndpoint(raw),
              let url = URL(string: raw) else {
            return nil
        }
        return url
    }

    // MARK: - Codex

    static func fetchCodex() async -> AIQuotaSnapshot {
        let defaultURL = URL(string: "https://chatgpt.com/backend-api/wham/usage")!
        let authURL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".codex/auth.json")

        guard let config = await readConfiguration(for: .codex) else { return credentialUnavailable(.codex) }
        guard !Task.isCancelled else { return .notDetected(.codex) }
        let url = config.endpoint ?? defaultURL
        if let stored = config.credential {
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
        guard let (customURL, storedCredential) = await readConfiguration(for: .claude) else {
            return credentialUnavailable(.claude)
        }
        guard !Task.isCancelled else { return .notDetected(.claude) }
        if let url = customURL, let storedCredential {
            let isCookie = looksLikeCookie(storedCredential)
            return await fetchJSONUsage(
                for: .claude,
                url: url,
                bearer: isCookie ? nil : storedCredential,
                cookie: isCookie ? storedCredential : nil
            )
        }

        if let storedCredential, !storedCredential.isEmpty, !looksLikeCookie(storedCredential) {
            let defaultClaudeURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!
            return await fetchJSONUsage(
                for: .claude,
                url: defaultClaudeURL,
                bearer: storedCredential,
                cookie: nil,
                extraHeader: ("anthropic-beta", "oauth-2025-04-20")
            )
        }

        let credURL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".claude/.credentials.json")
        var oauthToken: String?
        if let data = try? Data(contentsOf: credURL),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let oauth = json["claudeAiOauth"] as? [String: Any],
           let token = oauth["accessToken"] as? String, !token.isEmpty {
            oauthToken = token
        }

        if let url = customURL, let oauthToken {
            return await fetchJSONUsage(for: .claude, url: url, bearer: oauthToken, cookie: nil)
        }

        if let oauthToken, !oauthToken.isEmpty {
            let defaultClaudeURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!
            return await fetchJSONUsage(
                for: .claude,
                url: defaultClaudeURL,
                bearer: oauthToken,
                cookie: nil,
                extraHeader: ("anthropic-beta", "oauth-2025-04-20")
            )
        }

        if let storedCredential, !storedCredential.isEmpty {
            return AIQuotaSnapshot(
                provider: .claude,
                state: .detectedOffline(detail: "已保存 Claude 凭证（请在「高级」填入 usage 接口地址）"),
                planName: nil, primaryWindow: nil, secondaryWindow: nil,
                updatedAt: Date(), statusDetail: nil
            )
        }

        let claudeDir = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".claude")
        if FileManager.default.fileExists(atPath: claudeDir.path) {
            return AIQuotaSnapshot(
                provider: .claude,
                state: .detectedOffline(detail: "已检测到 Claude Code（未登录或无凭证）"),
                planName: nil, primaryWindow: nil, secondaryWindow: nil,
                updatedAt: Date(), statusDetail: nil
            )
        }
        return .notDetected(.claude)
    }

    // MARK: - Portable CLI discovery & deadlock-free runner

    static func resolveBinary(_ name: String) -> String? {
        let fm = FileManager.default
        let home = NSHomeDirectory()
        let candidates = [
            "\(home)/.local/bin/\(name)",
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)",
            "\(home)/.npm-global/bin/\(name)"
        ]
        return candidates.first { path in
            var isDir: ObjCBool = false
            return fm.fileExists(atPath: path, isDirectory: &isDir) && !isDir.boolValue && fm.isExecutableFile(atPath: path)
        }
    }

    /// All process state and pipe reads run on one queue. A descendant can keep
    /// stdout open after the command exits, so never wait for EOF at termination.
    private final class CommandBox: @unchecked Sendable {
        typealias Output = (status: Int32, stdout: Data)
        let queue = DispatchQueue(label: "local.chen.mactoolkit.aiquota.cmd", qos: .utility)
        private let process = Process()
        private var source: DispatchSourceRead?
        private var timeoutItem: DispatchWorkItem?
        private var continuation: CheckedContinuation<Output?, Never>?
        private var cancelled = false
        private var stdout = Data()
        private static let maxBytes = 1_048_576

        func start(_ path: String, args: [String], timeout: TimeInterval, continuation: CheckedContinuation<Output?, Never>) {
            guard !cancelled else { continuation.resume(returning: nil); return }
            self.continuation = continuation
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = args
            process.standardInput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            var env = ProcessInfo.processInfo.environment
            let home = NSHomeDirectory()
            let extraPath = "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:\(home)/.npm-global/bin"
            env["PATH"] = env["PATH"].map { "\(extraPath):\($0)" } ?? extraPath
            process.environment = env

            let pipe = Pipe()
            process.standardOutput = pipe
            let reader = pipe.fileHandleForReading
            let fd = reader.fileDescriptor
            let flags = fcntl(fd, F_GETFL)
            guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) >= 0 else {
                finish(nil)
                return
            }
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            self.source = source
            source.setEventHandler { [weak self] in self?.drain() }
            source.setCancelHandler { try? reader.close() }
            source.resume()

            process.terminationHandler = { [weak self] proc in
                self?.queue.async { [weak self] in
                    guard let self, self.continuation != nil else { return }
                    self.drain()
                    self.finish((proc.terminationStatus, self.stdout))
                }
            }
            do {
                try process.run()
            } catch {
                finish(nil)
                return
            }
            let deadline = DispatchWorkItem { [weak self] in self?.cancel() }
            timeoutItem = deadline
            queue.asyncAfter(deadline: .now() + timeout, execute: deadline)
        }

        private func drain() {
            guard let source else { return }
            var buffer = [UInt8](repeating: 0, count: 16_384)
            // Bound each turn so a continuous writer cannot starve cancellation.
            for _ in 0..<64 {
                let count = read(Int32(source.handle), &buffer, buffer.count)
                if count < 0 && errno == EINTR { continue }
                if count < 0 && errno == EAGAIN { return }
                guard count > 0 else {
                    source.cancel()
                    self.source = nil
                    return
                }
                stdout.append(contentsOf: buffer.prefix(min(count, Self.maxBytes - stdout.count)))
            }
        }

        func cancel() {
            cancelled = true
            guard continuation != nil else { return }
            if process.isRunning {
                let pid = process.processIdentifier
                if pid > 0 {
                    kill(getpgid(pid) == pid ? -pid : pid, SIGTERM)
                    queue.asyncAfter(deadline: .now() + 1) { [process] in
                        guard process.isRunning else { return }
                        kill(getpgid(pid) == pid ? -pid : pid, SIGKILL)
                    }
                }
            }
            finish(nil)
        }

        private func finish(_ result: Output?) {
            timeoutItem?.cancel()
            timeoutItem = nil
            source?.cancel()
            source = nil
            continuation?.resume(returning: result)
            continuation = nil
        }
    }

    private static func runLocalCommand(_ launchPath: String, args: [String], timeout: TimeInterval = 8.0) async -> (status: Int32, stdout: Data)? {
        var isDir: ObjCBool = false
        guard !Task.isCancelled, FileManager.default.fileExists(atPath: launchPath, isDirectory: &isDir),
              !isDir.boolValue, FileManager.default.isExecutableFile(atPath: launchPath) else { return nil }
        let box = CommandBox()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                box.queue.async {
                    box.start(launchPath, args: args, timeout: timeout, continuation: continuation)
                }
            }
        } onCancel: {
            box.queue.async { box.cancel() }
        }
    }

    static func installAntigravityCLI() async -> (ok: Bool, detail: String) {
        let res = await runLocalCommand(
            "/bin/bash",
            args: ["-c", "curl -fsSL https://antigravity.google/cli/install.sh | bash"],
            timeout: 60.0
        )
        if let res, res.status == 0, resolveBinary("agy") != nil {
            return (true, "agy CLI 安装成功，已可读取实时额度")
        }
        return (false, "安装失败，请检查网络或点击下方复制命令在终端执行")
    }

    static func triggerAntigravityLogin() async -> Bool {
        guard let agy = resolveBinary("agy") else { return false }
        let res = await runLocalCommand(agy, args: ["login"], timeout: 120.0)
        return res?.status == 0
    }

    // MARK: - Antigravity (official `agy usage --json`, shares Antigravity App login)

    static func fetchAntigravity() async -> AIQuotaSnapshot {
        if let agyPath = resolveBinary("agy") {
            let res = await runLocalCommand(agyPath, args: ["usage", "--json"], timeout: 10.0)
            if let res, res.status == 0, let snap = parseAntigravityCLIUsage(res.stdout) {
                return snap
            }
            if res == nil {
                return AIQuotaSnapshot(
                    provider: .antigravity,
                    state: .detectedOffline(detail: "agy CLI 执行失败或已取消"),
                    planName: nil, primaryWindow: nil, secondaryWindow: nil,
                    updatedAt: Date(), statusDetail: nil
                )
            }
            return AIQuotaSnapshot(
                provider: .antigravity,
                state: .needsAuth(detail: "Antigravity 未登录或额度暂不可用（点击「配置…」检查）"),
                planName: nil, primaryWindow: nil, secondaryWindow: nil,
                updatedAt: Date(), statusDetail: nil
            )
        }

        let appInstalled = FileManager.default.fileExists(atPath: "/Applications/Antigravity.app")
        let isRunning = await MainActor.run {
            NSWorkspace.shared.runningApplications.contains { app in
                let bid = (app.bundleIdentifier ?? "").lowercased()
                let name = (app.localizedName ?? "").lowercased()
                return bid.contains("antigravity") || name.contains("antigravity")
            }
        }
        if appInstalled || isRunning {
            return AIQuotaSnapshot(
                provider: .antigravity,
                state: .needsAuth(detail: "需安装 agy CLI（点击「配置…」一键安装）"),
                planName: nil, primaryWindow: nil, secondaryWindow: nil,
                updatedAt: Date(), statusDetail: nil
            )
        }
        return .notDetected(.antigravity)
    }

    static func parseAntigravityCLIUsage(_ data: Data) -> AIQuotaSnapshot? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (obj["status"] as? String) == "SUCCESS",
              let cmd = obj["command"] as? [String: Any],
              let cmdData = cmd["data"] as? [String: Any],
              let groups = cmdData["groups"] as? [[String: Any]] else {
            return nil
        }

        func pickBindingWindow(from buckets: [[String: Any]], groupPrefix: String) -> AIQuotaWindow? {
            var best: AIQuotaWindow?
            var bestIs5h = false
            for b in buckets {
                if (b["disabled"] as? Bool) == true { continue }
                guard let frac = number(b["remaining_fraction"]) else { continue }
                let clamped = max(0.0, min(1.0, frac))
                let winType = (b["window"] as? String) ?? ""
                let is5h = winType == "5h"
                let shortWin = is5h ? "5h" : (winType == "weekly" ? "本周" : (winType.isEmpty ? "配额" : winType))
                let win = AIQuotaWindow(
                    label: "\(groupPrefix) \(shortWin)",
                    remainingFraction: clamped,
                    resetDate: parseDate(b["reset_time"])
                )
                if let current = best {
                    if clamped < current.remainingFraction || (clamped == current.remainingFraction && is5h && !bestIs5h) {
                        best = win
                        bestIs5h = is5h
                    }
                } else {
                    best = win
                    bestIs5h = is5h
                }
            }
            return best
        }

        var gemini5h: AIQuotaWindow?
        var geminiWeekly: AIQuotaWindow?
        var fallbackOther: AIQuotaWindow?

        for group in groups {
            let name = (group["name"] as? String) ?? ""
            let buckets = (group["buckets"] as? [[String: Any]]) ?? []
            if name.localizedCaseInsensitiveContains("gemini") {
                for b in buckets {
                    if (b["disabled"] as? Bool) == true { continue }
                    guard let frac = number(b["remaining_fraction"]) else { continue }
                    let clamped = max(0.0, min(1.0, frac))
                    let winType = (b["window"] as? String) ?? ""
                    let reset = parseDate(b["reset_time"])
                    if winType == "5h" {
                        let win = AIQuotaWindow(label: "5 小时", remainingFraction: clamped, resetDate: reset, period: .fiveHour)
                        if gemini5h == nil || clamped < gemini5h!.remainingFraction {
                            gemini5h = win
                        }
                    } else if winType == "weekly" {
                        let win = AIQuotaWindow(label: "本周", remainingFraction: clamped, resetDate: reset, period: .weekly)
                        if geminiWeekly == nil || clamped < geminiWeekly!.remainingFraction {
                            geminiWeekly = win
                        }
                    }
                }
            } else {
                let prefix = name.isEmpty ? "其他" : (name.localizedCaseInsensitiveContains("claude") ? "Claude/GPT" : name)
                if let w = pickBindingWindow(from: buckets, groupPrefix: prefix) {
                    if fallbackOther == nil || w.remainingFraction < fallbackOther!.remainingFraction {
                        fallbackOther = w
                    }
                }
            }
        }

        var detailParts: [String] = []
        if let g5 = gemini5h { detailParts.append("5h \(g5.remainingPercent)%") }
        if let gw = geminiWeekly { detailParts.append("周 \(gw.remainingPercent)%") }

        let primary = gemini5h ?? geminiWeekly ?? fallbackOther
        let secondary: AIQuotaWindow? = (gemini5h != nil ? geminiWeekly : nil) ?? ((gemini5h == nil && geminiWeekly == nil) ? nil : fallbackOther)
        guard let primary else { return nil }
        return AIQuotaSnapshot(
            provider: .antigravity,
            state: .connected,
            planName: nil,
            primaryWindow: primary,
            secondaryWindow: secondary,
            updatedAt: Date(),
            statusDetail: detailParts.isEmpty ? nil : detailParts.joined(separator: " · ")
        )
    }

    // MARK: - Gemini CLI (`~/.gemini/oauth_creds.json` -> `retrieveUserQuota`)

    static func fetchGemini() async -> AIQuotaSnapshot {
        guard let config = await readConfiguration(for: .gemini) else { return credentialUnavailable(.gemini) }
        guard !Task.isCancelled else { return .notDetected(.gemini) }
        if let customURL = config.endpoint {
            guard let stored = config.credential else {
                return AIQuotaSnapshot(
                    provider: .gemini, state: .needsAuth(detail: "请在「配置…」中填写自定义接口凭证"),
                    planName: nil, primaryWindow: nil, secondaryWindow: nil, updatedAt: Date(), statusDetail: nil
                )
            }
            let isCookie = looksLikeCookie(stored)
            return await fetchJSONUsage(
                for: .gemini,
                url: customURL,
                bearer: isCookie ? nil : stored,
                cookie: isCookie ? stored : nil
            )
        }

        let oauthURL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".gemini/oauth_creds.json")
        if let data = try? Data(contentsOf: oauthURL),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let accessToken = json["access_token"] as? String, !accessToken.isEmpty {
            guard let url = URL(string: "https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuota") else {
                return .notDetected(.gemini)
            }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = "{}".data(using: .utf8)

            do {
                let (respData, resp) = try await session.data(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if code == 401 || code == 403 {
                    return AIQuotaSnapshot(
                        provider: .gemini,
                        state: .needsAuth(detail: "Gemini CLI 登录已过期（运行 gemini 刷新）"),
                        planName: nil, primaryWindow: nil, secondaryWindow: nil,
                        updatedAt: Date(), statusDetail: nil
                    )
                }
                guard code == 200 else {
                    return AIQuotaSnapshot(
                        provider: .gemini,
                        state: .detectedOffline(detail: "Gemini CLI 接口返回 HTTP \(code)"),
                        planName: nil, primaryWindow: nil, secondaryWindow: nil,
                        updatedAt: Date(), statusDetail: nil
                    )
                }
                guard let obj = try? JSONSerialization.jsonObject(with: respData) as? [String: Any],
                      let snap = parseGeminiQuota(obj) else {
                    return AIQuotaSnapshot(
                        provider: .gemini,
                        state: .detectedOffline(detail: "Gemini CLI 数据格式异常"),
                        planName: nil, primaryWindow: nil, secondaryWindow: nil,
                        updatedAt: Date(), statusDetail: nil
                    )
                }
                return snap
            } catch let err as URLError where err.code == .timedOut {
                return AIQuotaSnapshot(
                    provider: .gemini,
                    state: .detectedOffline(detail: "网络超时"),
                    planName: nil, primaryWindow: nil, secondaryWindow: nil,
                    updatedAt: Date(), statusDetail: nil
                )
            } catch {
                return AIQuotaSnapshot(
                    provider: .gemini,
                    state: .detectedOffline(detail: "网络不可用"),
                    planName: nil, primaryWindow: nil, secondaryWindow: nil,
                    updatedAt: Date(), statusDetail: nil
                )
            }
        }

        if resolveBinary("gemini") != nil {
            return AIQuotaSnapshot(
                provider: .gemini,
                state: .needsAuth(detail: "已安装 Gemini CLI（点击「配置…」完成登录）"),
                planName: nil, primaryWindow: nil, secondaryWindow: nil,
                updatedAt: Date(), statusDetail: nil
            )
        }
        return .notDetected(.gemini)
    }

    static func parseGeminiQuota(_ obj: [String: Any]) -> AIQuotaSnapshot? {
        guard let buckets = obj["buckets"] as? [[String: Any]], !buckets.isEmpty else {
            return nil
        }

        var proMin: AIQuotaWindow?
        var flashMin: AIQuotaWindow?
        var anyMin: AIQuotaWindow?

        for b in buckets {
            guard let frac = number(b["remainingFraction"]) else {
                continue
            }
            let clamped = max(0.0, min(1.0, frac))
            let modelId = ((b["modelId"] as? String) ?? "").lowercased()
            let reset = parseDate(b["resetTime"])
            if modelId.contains("pro") {
                let win = AIQuotaWindow(label: "Pro", remainingFraction: clamped, resetDate: reset)
                if proMin == nil || clamped < proMin!.remainingFraction { proMin = win }
            } else if modelId.contains("flash") {
                let win = AIQuotaWindow(label: "Flash", remainingFraction: clamped, resetDate: reset)
                if flashMin == nil || clamped < flashMin!.remainingFraction { flashMin = win }
            }
            let overall = AIQuotaWindow(label: modelId.isEmpty ? "Gemini" : modelId, remainingFraction: clamped, resetDate: reset)
            if anyMin == nil || clamped < anyMin!.remainingFraction { anyMin = overall }
        }

        let primary = proMin ?? flashMin ?? anyMin
        let secondary: AIQuotaWindow? = (proMin != nil && flashMin != nil) ? flashMin : nil
        guard let primary else { return nil }
        return AIQuotaSnapshot(
            provider: .gemini,
            state: .connected,
            planName: "CLI",
            primaryWindow: primary,
            secondaryWindow: secondary,
            updatedAt: Date(),
            statusDetail: nil
        )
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
            guard code == 200 else {
                return AIQuotaSnapshot(
                    provider: provider,
                    state: .detectedOffline(detail: "\(provider.displayName) 接口返回 HTTP \(code)"),
                    planName: nil, primaryWindow: nil, secondaryWindow: nil,
                    updatedAt: Date(), statusDetail: nil
                )
            }
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return AIQuotaSnapshot(
                    provider: provider,
                    state: .detectedOffline(detail: "\(provider.displayName) 数据格式异常"),
                    planName: nil, primaryWindow: nil, secondaryWindow: nil,
                    updatedAt: Date(), statusDetail: nil
                )
            }
            switch provider {
            case .codex:
                return parseCodexUsage(obj)
            case .claude:
                return parseClaudeUsage(obj)
            case .gemini:
                return parseGeminiQuota(obj) ?? AIQuotaSnapshot(
                    provider: .gemini,
                    state: .detectedOffline(detail: "Gemini 数据格式异常"),
                    planName: nil, primaryWindow: nil, secondaryWindow: nil,
                    updatedAt: Date(), statusDetail: nil
                )
            case .antigravity:
                return AIQuotaSnapshot(
                    provider: .antigravity,
                    state: .detectedOffline(detail: "Antigravity 暂不支持自定义 JSON 接口"),
                    planName: nil, primaryWindow: nil, secondaryWindow: nil,
                    updatedAt: Date(), statusDetail: nil
                )
            }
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
        // Weekly-only plans can put the seven-day window in the primary slot.
        // Keep positional defaults only for older responses without a duration.
        func window(_ key: String, fallback: AIQuotaWindow.Period) -> AIQuotaWindow? {
            guard let data = rateLimit?[key] as? [String: Any] else { return nil }
            let period: AIQuotaWindow.Period?
            switch number(data["limit_window_seconds"]) {
            case 18_000: period = .fiveHour
            case 604_800: period = .weekly
            case nil: period = fallback
            default: period = nil
            }
            return parseUsedPercentWindow(data, key: "used_percent", resetKey: "reset_at", period: period)
        }
        let primary = window("primary_window", fallback: .fiveHour)
        let secondary = window("secondary_window", fallback: .weekly)
        let hasData = primary != nil || secondary != nil
        return AIQuotaSnapshot(
            provider: .codex,
            state: hasData ? .connected : .detectedOffline(detail: "接口未返回有效额度数据"),
            planName: plan,
            primaryWindow: primary,
            secondaryWindow: secondary,
            updatedAt: Date(),
            statusDetail: nil
        )
    }

    static func parseClaudeUsage(_ obj: [String: Any]) -> AIQuotaSnapshot {
        let fiveHour = parseUsedPercentWindow(obj["five_hour"] as? [String: Any], key: "utilization", resetKey: "resets_at", period: .fiveHour)
        let sevenDay = parseUsedPercentWindow(obj["seven_day"] as? [String: Any], key: "utilization", resetKey: "resets_at", period: .weekly)
        let hasData = fiveHour != nil || sevenDay != nil
        return AIQuotaSnapshot(
            provider: .claude,
            state: hasData ? .connected : .detectedOffline(detail: "接口未返回有效额度数据"),
            planName: nil,
            primaryWindow: fiveHour,
            secondaryWindow: sevenDay,
            updatedAt: Date(),
            statusDetail: nil
        )
    }

    private static func parseUsedPercentWindow(_ dict: [String: Any]?, key: String, resetKey: String, period: AIQuotaWindow.Period?) -> AIQuotaWindow? {
        guard let dict,
              let usedPct = number(dict[key]) else {
            return nil
        }
        let remaining = max(0.0, min(1.0, (100.0 - usedPct) / 100.0))
        return AIQuotaWindow(label: period?.rawValue ?? "额度", remainingFraction: remaining,
                             resetDate: parseDate(dict[resetKey]), period: period)
    }
}
