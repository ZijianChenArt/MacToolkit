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
            guard num > 0 && num.isFinite else { return nil }
            return num > 10_000_000_000 ? Date(timeIntervalSince1970: num / 1000.0) : Date(timeIntervalSince1970: num)
        }
        if let num = value as? Int {
            guard num > 0 else { return nil }
            let d = Double(num)
            return d > 10_000_000_000 ? Date(timeIntervalSince1970: d / 1000.0) : Date(timeIntervalSince1970: d)
        }
        guard let str = value as? String, !str.isEmpty else { return nil }
        if let d = try? Date(str, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) { return d }
        return try? Date(str, strategy: .iso8601)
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
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "local.chen.mactoolkit.aiquota",
            kSecAttrAccount as String: provider.rawValue,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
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

    static func usageEndpoint(for provider: AIProviderID) -> URL? {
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

        let storedCredential = loadStoredCredential(for: .claude)

        if let url = usageEndpoint(for: .claude), (oauthToken != nil || storedCredential != nil) {
            if let storedCredential, !storedCredential.isEmpty {
                let isCookie = looksLikeCookie(storedCredential)
                return await fetchJSONUsage(
                    for: .claude,
                    url: url,
                    bearer: isCookie ? oauthToken : storedCredential,
                    cookie: isCookie ? storedCredential : nil
                )
            }
            return await fetchJSONUsage(for: .claude, url: url, bearer: oauthToken, cookie: nil)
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

    private final class CommandBox: @unchecked Sendable {
        let lock = NSLock()
        var proc: Process?
        var cancelled = false
        var finished = false
        var stdout = Data()
        var stdoutHandle: FileHandle?
        var timeoutItem: DispatchWorkItem?
        var killItem: DispatchWorkItem?
        var continuation: CheckedContinuation<(status: Int32, stdout: Data)?, Never>?
        static let maxBytes = 1_048_576

        func terminateProcess() {
            lock.lock()
            cancelled = true
            let p = proc
            lock.unlock()
            guard let p, p.isRunning else { return }
            let pid = p.processIdentifier
            if pid > 0 { kill(-pid, SIGTERM) }
            p.terminate()
            let ki = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.lock.lock()
                let stillRunning = (self.proc?.isRunning == true) && !self.finished
                self.lock.unlock()
                if stillRunning, pid > 0 {
                    kill(-pid, SIGKILL)
                    kill(pid, SIGKILL)
                }
            }
            lock.lock()
            killItem?.cancel()
            killItem = ki
            lock.unlock()
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.0, execute: ki)
        }

        func finish(_ result: (status: Int32, stdout: Data)?) {
            lock.lock()
            guard !finished else { lock.unlock(); return }
            finished = true
            let handle = stdoutHandle
            stdoutHandle = nil
            let ti = timeoutItem
            timeoutItem = nil
            let ki = killItem
            killItem = nil
            let cont = continuation
            continuation = nil
            proc = nil
            lock.unlock()
            ti?.cancel()
            ki?.cancel()
            handle?.readabilityHandler = nil
            try? handle?.close()
            cont?.resume(returning: result)
        }
    }

    private static let commandQueue = DispatchQueue(label: "local.chen.mactoolkit.aiquota.cmd", qos: .utility, attributes: .concurrent)

    private static func runLocalCommand(_ launchPath: String, args: [String], timeout: TimeInterval = 8.0) async -> (status: Int32, stdout: Data)? {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: launchPath, isDirectory: &isDir),
              !isDir.boolValue,
              FileManager.default.isExecutableFile(atPath: launchPath) else {
            return nil
        }

        let box = CommandBox()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                box.lock.lock()
                if box.cancelled {
                    box.lock.unlock()
                    cont.resume(returning: nil)
                    return
                }
                box.continuation = cont
                box.lock.unlock()

                commandQueue.async {
                    let proc = Process()
                    proc.executableURL = URL(fileURLWithPath: launchPath)
                    proc.arguments = args
                    let pipe = Pipe()
                    proc.standardInput = FileHandle.nullDevice
                    proc.standardOutput = pipe
                    proc.standardError = FileHandle.nullDevice
                    var env = ProcessInfo.processInfo.environment
                    let home = NSHomeDirectory()
                    let extraPath = "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:\(home)/.npm-global/bin"
                    env["PATH"] = env["PATH"].map { "\(extraPath):\($0)" } ?? extraPath
                    proc.environment = env

                    let readHandle = pipe.fileHandleForReading
                    box.lock.lock()
                    box.stdoutHandle = readHandle
                    box.proc = proc
                    let alreadyCancelled = box.cancelled
                    box.lock.unlock()

                    if alreadyCancelled {
                        try? pipe.fileHandleForWriting.close()
                        box.finish(nil)
                        return
                    }

                    readHandle.readabilityHandler = { h in
                        let chunk = h.availableData
                        guard !chunk.isEmpty else {
                            h.readabilityHandler = nil
                            return
                        }
                        box.lock.lock()
                        if box.stdout.count < CommandBox.maxBytes {
                            let remaining = CommandBox.maxBytes - box.stdout.count
                            box.stdout.append(chunk.prefix(remaining))
                        }
                        box.lock.unlock()
                    }

                    proc.terminationHandler = { finishedProc in
                        readHandle.readabilityHandler = nil
                        let tail = (try? readHandle.readToEnd()) ?? Data()
                        box.lock.lock()
                        if !tail.isEmpty && box.stdout.count < CommandBox.maxBytes {
                            let remaining = CommandBox.maxBytes - box.stdout.count
                            box.stdout.append(tail.prefix(remaining))
                        }
                        let output = box.stdout
                        box.lock.unlock()
                        box.finish((finishedProc.terminationStatus, output))
                    }

                    let ti = DispatchWorkItem { box.terminateProcess() }
                    box.lock.lock()
                    box.timeoutItem = ti
                    box.lock.unlock()
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: ti)

                    do {
                        try proc.run()
                        try? pipe.fileHandleForWriting.close()
                        let pid = proc.processIdentifier
                        if pid > 0 { _ = setpgid(pid, pid) }
                    } catch {
                        try? pipe.fileHandleForWriting.close()
                        box.finish(nil)
                    }
                }
            }
        } onCancel: {
            box.terminateProcess()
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
                guard let frac = (b["remaining_fraction"] as? Double) ?? (b["remaining_fraction"] as? Int).map(Double.init) else { continue }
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
                    guard let frac = (b["remaining_fraction"] as? Double) ?? (b["remaining_fraction"] as? Int).map(Double.init) else { continue }
                    let clamped = max(0.0, min(1.0, frac))
                    let winType = (b["window"] as? String) ?? ""
                    let reset = parseDate(b["reset_time"])
                    if winType == "5h" {
                        let win = AIQuotaWindow(label: "5 小时", remainingFraction: clamped, resetDate: reset)
                        if gemini5h == nil || clamped < gemini5h!.remainingFraction {
                            gemini5h = win
                        }
                    } else if winType == "weekly" {
                        let win = AIQuotaWindow(label: "本周", remainingFraction: clamped, resetDate: reset)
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
        if let customURL = usageEndpoint(for: .gemini),
           let stored = loadStoredCredential(for: .gemini), !stored.isEmpty {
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
            guard let frac = (b["remainingFraction"] as? Double) ?? (b["remainingFraction"] as? Int).map(Double.init) else {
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
                    state: .detectedOffline(detail: "\(provider.displayName) 已登录（接口返回 HTTP \(code)）"),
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
        let primary = parseUsedPercentWindow(rateLimit?["primary_window"] as? [String: Any], key: "used_percent", resetKey: "reset_at", label: "5 小时")
        let secondary = parseUsedPercentWindow(rateLimit?["secondary_window"] as? [String: Any], key: "used_percent", resetKey: "reset_at", label: "本周")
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
        let fiveHour = parseUsedPercentWindow(obj["five_hour"] as? [String: Any], key: "utilization", resetKey: "resets_at", label: "5 小时")
        let sevenDay = parseUsedPercentWindow(obj["seven_day"] as? [String: Any], key: "utilization", resetKey: "resets_at", label: "本周")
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

    private static func parseUsedPercentWindow(_ dict: [String: Any]?, key: String, resetKey: String, label: String) -> AIQuotaWindow? {
        guard let dict,
              let usedPct = (dict[key] as? Double) ?? (dict[key] as? Int).map(Double.init) else {
            return nil
        }
        let remaining = max(0.0, min(1.0, 1.0 - (usedPct / 100.0)))
        return AIQuotaWindow(label: label, remainingFraction: remaining, resetDate: parseDate(dict[resetKey]))
    }
}
