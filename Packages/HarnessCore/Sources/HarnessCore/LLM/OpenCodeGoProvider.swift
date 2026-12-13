import Foundation

/// OpenCode Go API Key 自动解析器（绝不在日志或报错中输出密钥明文）
public enum OpenCodeGoKeyResolver {
    public static let defaultEnvFilePaths: [String] = {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["\(home)/.opencode/.env"]
    }()

    public static func resolve(explicitKey: String? = nil, customEnvFile: String? = nil) -> String {
        if let explicit = explicitKey?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            return explicit
        }
        let env = ProcessInfo.processInfo.environment
        if let fromEnv = env["OPENCODE_API_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines), !fromEnv.isEmpty {
            return fromEnv
        }

        var candidates: [String] = []
        if let custom = customEnvFile?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            candidates.append((custom as NSString).expandingTildeInPath)
        }
        if let envPath = env["OPENCODE_ENV_FILE"]?.trimmingCharacters(in: .whitespacesAndNewlines), !envPath.isEmpty {
            candidates.append((envPath as NSString).expandingTildeInPath)
        }
        candidates.append(contentsOf: defaultEnvFilePaths)

        var seen: Set<String> = []
        for path in candidates where seen.insert(path).inserted {
            if let found = readEnvValue(named: "OPENCODE_API_KEY", fromFile: path), !found.isEmpty {
                return found
            }
        }
        return ""
    }

    public static func keySourceDescription(keychainKey: String? = nil) -> String {
        if let k = keychainKey?.trimmingCharacters(in: .whitespacesAndNewlines), !k.isEmpty {
            return "已保存至 macOS Keychain"
        }
        let env = ProcessInfo.processInfo.environment
        if let fromEnv = env["OPENCODE_API_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines), !fromEnv.isEmpty {
            return "已读取环境变量 OPENCODE_API_KEY"
        }
        if let path = env["OPENCODE_ENV_FILE"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           let key = readEnvValue(named: "OPENCODE_API_KEY", fromFile: (path as NSString).expandingTildeInPath),
           !key.isEmpty {
            return "已读取 OPENCODE_ENV_FILE 指定的 .env"
        }
        for path in defaultEnvFilePaths {
            if let found = readEnvValue(named: "OPENCODE_API_KEY", fromFile: path), !found.isEmpty {
                let shortName = URL(fileURLWithPath: path).deletingLastPathComponent().lastPathComponent
                return "已自动读取本机 .env（\(shortName)）"
            }
        }
        return "未配置密钥"
    }

    static func readEnvValue(named varName: String, fromFile path: String) -> String? {
        guard FileManager.default.isReadableFile(atPath: path),
              let content = try? String(contentsOfFile: path, encoding: .utf8) else {
            return nil
        }
        for rawLine in content.components(separatedBy: .newlines) {
            var line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("export ") {
                line = String(line.dropFirst(7)).trimmingCharacters(in: .whitespaces)
            }
            guard let eqIdx = line.firstIndex(of: "=") else { continue }
            let key = line[..<eqIdx].trimmingCharacters(in: .whitespaces)
            guard key == varName else { continue }
            var val = line[line.index(after: eqIdx)...].trimmingCharacters(in: .whitespaces)
            if val.count >= 2, (val.hasPrefix("\"") && val.hasSuffix("\"")) || (val.hasPrefix("'") && val.hasSuffix("'")) {
                val = String(val.dropFirst().dropLast())
            }
            return val
        }
        return nil
    }
}

/// OpenCode Go 原生流式 Provider
/// - 端点：https://opencode.ai/zen/go/v1（OpenAI Chat Completions 兼容）
/// - 自动附带必需请求头：x-opencode-session (ses_*) 与 User-Agent
/// - 支持 `auto-free` 自动从 GET /models 探测实时免费模型并按推荐优先级排序与自动容灾切换
public struct OpenCodeGoProvider: LLMProvider, Sendable {
    public static let defaultBaseURL = "https://opencode.ai/zen/go/v1"
    public static let zenBaseURL = "https://opencode.ai/zen/v1"
    public static let autoFreeModel = "auto-free"
    public static let defaultUserAgent = "HarnessNotes-OpenCodeGo/1.0"

    public let providerName = "OpenCode Go"
    public let baseURL: URL
    public let apiKey: String
    public let userAgent: String
    public let sessionID: String

    public init(
        baseURLString: String = OpenCodeGoProvider.defaultBaseURL,
        apiKey: String? = nil,
        sessionID: String? = nil,
        userAgent: String = OpenCodeGoProvider.defaultUserAgent
    ) {
        let trimmed = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = trimmed.isEmpty ? Self.defaultBaseURL : trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        self.baseURL = URL(string: normalized) ?? URL(string: Self.defaultBaseURL)!
        self.apiKey = OpenCodeGoKeyResolver.resolve(explicitKey: apiKey)
        self.userAgent = userAgent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Self.defaultUserAgent : userAgent
        self.sessionID = Self.normalizeSessionID(sessionID)
    }

    public static func normalizeSessionID(_ raw: String?) -> String {
        let trimmed = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return "ses_\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())"
        }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-"))
        let sanitized = String(trimmed.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
        return sanitized.hasPrefix("ses_") ? sanitized : "ses_\(sanitized)"
    }

    /// 判断模型 ID 是否为免费对话模型（排除 embedding 模型）
    public static func isFreeModel(_ modelID: String) -> Bool {
        let leaf = modelID
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(separator: "/")
            .last
            .map(String.init) ?? ""
        guard !leaf.isEmpty, !leaf.contains("embed"), !leaf.hasPrefix("bge-") else {
            return false
        }
        return leaf == "big-pickle" || leaf.hasSuffix("-free") || leaf.hasSuffix(":free") || leaf.contains("-free-")
    }

    /// 按推荐优先级排序免费对话模型（纯文本优先，优先 deepseek / mimo / glm / qwen / hy4 / iceman / minimax / longcat）
    public static func sortFreeModels(_ ids: [String]) -> [String] {
        let prefixes = ["deepseek", "mimo", "glm", "qwen", "hy4", "iceman", "minimax", "longcat"]
        func priority(_ id: String) -> (Int, Int, String) {
            let leaf = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().split(separator: "/").last.map(String.init) ?? ""
            let vlPenalty = (leaf.contains("-vl-") || leaf.hasSuffix("-vl") || leaf.contains("vision")) ? 1 : 0
            let rank = prefixes.firstIndex(where: { leaf.contains($0) }) ?? 99
            return (vlPenalty, rank, leaf)
        }
        return Array(Set(ids)).sorted { lhs, rhs in
            let p1 = priority(lhs)
            let p2 = priority(rhs)
            if p1.0 != p2.0 { return p1.0 < p2.0 }
            if p1.1 != p2.1 { return p1.1 < p2.1 }
            return p1.2 < p2.2
        }
    }

    private var shouldIncludeSessionHeader: Bool {
        baseURL.absoluteString.lowercased().contains("/zen/go")
    }

    private func applyHeaders(to request: inout URLRequest, sessionOverride: String? = nil, includeJSONContentType: Bool) {
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if includeJSONContentType {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        if shouldIncludeSessionHeader {
            let sid = sessionOverride.map(Self.normalizeSessionID) ?? sessionID
            request.setValue(sid, forHTTPHeaderField: "x-opencode-session")
        }
    }

    // MARK: - Health & Model Discovery

    public func checkHealth() async -> Bool {
        guard !apiKey.isEmpty else { return false }
        let url = baseURL.appendingPathComponent("models")
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 10
        applyHeaders(to: &req, sessionOverride: "models", includeJSONContentType: false)
        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            return (resp as? HTTPURLResponse)?.statusCode == 200
        } catch {
            return false
        }
    }

    public func listModels() async throws -> [LLMModelInfo] {
        guard !apiKey.isEmpty else {
            throw LLMProviderError.connectionFailed("未找到 OPENCODE_API_KEY（可在设置中填入或配置本机 .env）")
        }
        let url = baseURL.appendingPathComponent("models")
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 15
        applyHeaders(to: &req, sessionOverride: "models", includeJSONContentType: false)

        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
            let msg = Self.extractErrorMessage(from: data)
            throw LLMProviderError.httpError(statusCode: http.statusCode, body: msg)
        }
        let decoded = try JSONDecoder().decode(OpenCodeModelsEnvelope.self, from: data)
        let ids = decoded.data.map(\.id).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let freeSorted = Self.sortFreeModels(ids.filter { Self.isFreeModel($0) })
        let paidSorted = Array(Set(ids.filter { !Self.isFreeModel($0) })).sorted()
        let ordered = freeSorted + paidSorted
        return ordered.map { LLMModelInfo(name: $0) }
    }

    public func discoverFreeModels() async throws -> [String] {
        let all = try await listModels()
        return Self.sortFreeModels(all.map(\.name).filter { Self.isFreeModel($0) })
    }

    // MARK: - Streaming Chat with Auto-Free & Smart Fallback

    public func streamChat(
        messages: [LLMMessage],
        options: LLMRequestOptions
    ) -> AsyncThrowingStream<String, Error> {
        let providerCopy = self
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard !providerCopy.apiKey.isEmpty else {
                        throw LLMProviderError.connectionFailed("未找到 OPENCODE_API_KEY（可在「设置 → 模型」中配置，或放入本机 .env）")
                    }

                    let requested = options.model.trimmingCharacters(in: .whitespacesAndNewlines)
                    let candidates = try await providerCopy.resolveCandidateModels(requested: requested)
                    guard !candidates.isEmpty else {
                        throw LLMProviderError.connectionFailed("OpenCode Go 当前没有可用的免费模型，请稍后刷新模型列表")
                    }

                    var skipPaid = false
                    var skipFree = false
                    var lastError: Error = LLMProviderError.connectionFailed("OpenCode Go 所有候选模型均失败")

                    for candidate in candidates {
                        if Task.isCancelled { break }
                        let isFree = Self.isFreeModel(candidate)
                        if skipPaid && !isFree { continue }
                        if skipFree && isFree { continue }

                        var attempt = 0
                        let maxRetries = 2

                        while attempt <= maxRetries {
                            if Task.isCancelled { break }
                            var emittedAny = false
                            do {
                                let timeoutSeconds: TimeInterval = options.disableThinking ? 30 : 180
                                try await providerCopy.streamSingleModel(
                                    model: candidate,
                                    messages: messages,
                                    temperature: options.temperature,
                                    maxTokens: options.maxTokens,
                                    timeoutInterval: timeoutSeconds,
                                    onDelta: { piece in
                                        emittedAny = true
                                        continuation.yield(piece)
                                    }
                                )
                                if emittedAny {
                                    continuation.finish()
                                    return
                                }
                                lastError = LLMProviderError.connectionFailed("[\(candidate)] 模型未输出可见正文（可能仅输出思考过程）")
                                attempt = maxRetries + 1
                            } catch let httpErr as OpenCodeHTTPFailure {
                                lastError = LLMProviderError.httpError(statusCode: httpErr.statusCode, body: "[\(candidate)] \(httpErr.message)")
                                switch httpErr.kind {
                                case .authFailed:
                                    let hint = httpErr.statusCode == 403 ? "（403 通常表示 OpenCode Go 订阅未生效）" : ""
                                    throw LLMProviderError.httpError(statusCode: httpErr.statusCode, body: "\(httpErr.message)\(hint)")
                                case .badRequest:
                                    throw lastError
                                case .goUsageLimit:
                                    skipPaid = true
                                    attempt = maxRetries + 1
                                case .freeUsageLimit:
                                    skipFree = true
                                    attempt = maxRetries + 1
                                case .quotaLimit, .modelUnusable:
                                    attempt = maxRetries + 1
                                case .transient:
                                    if !emittedAny && attempt < maxRetries {
                                        attempt += 1
                                        let delayMs = Int(min(6000.0, pow(1.5, Double(attempt)) * 1000.0))
                                        try? await Task.sleep(for: .milliseconds(delayMs))
                                        continue
                                    }
                                    if emittedAny { throw lastError }
                                    attempt = maxRetries + 1
                                case .other:
                                    if emittedAny { throw lastError }
                                    attempt = maxRetries + 1
                                }
                            } catch is CancellationError {
                                continuation.finish()
                                return
                            } catch {
                                lastError = LLMProviderError.connectionFailed("[\(candidate)] \(error.localizedDescription)")
                                if !emittedAny && attempt < maxRetries {
                                    attempt += 1
                                    try? await Task.sleep(for: .milliseconds(1200 * attempt))
                                    continue
                                }
                                if emittedAny { throw lastError }
                                attempt = maxRetries + 1
                            }
                        }
                    }

                    continuation.finish(throwing: lastError)
                } catch is CancellationError {
                    continuation.finish()
                } catch let err as LLMProviderError {
                    continuation.finish(throwing: err)
                } catch {
                    continuation.finish(throwing: LLMProviderError.connectionFailed(error.localizedDescription))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func resolveCandidateModels(requested: String) async throws -> [String] {
        let lower = requested.lowercased()
        if lower.isEmpty || lower == Self.autoFreeModel {
            return try await discoverFreeModels()
        }
        // 指定某个免费模型时：优先它，同时把其余实时免费模型作为自动容灾列表
        if Self.isFreeModel(requested) {
            let discovered = (try? await discoverFreeModels()) ?? []
            var chain = [requested]
            for id in discovered where !chain.contains(id) {
                chain.append(id)
            }
            return chain
        }
        // 指定订阅/付费模型时：优先它，遇限额自动兜底到免费模型
        let discovered = (try? await discoverFreeModels()) ?? []
        var chain = [requested]
        for id in discovered where !chain.contains(id) {
            chain.append(id)
        }
        return chain
    }

    private func streamSingleModel(
        model: String,
        messages: [LLMMessage],
        temperature: Double,
        maxTokens: Int?,
        timeoutInterval: TimeInterval = 180,
        onDelta: @escaping (String) -> Void
    ) async throws {
        let endpoint = baseURL.appendingPathComponent("chat/completions")
        let payload = OpenCodeChatRequest(
            model: model,
            messages: messages.map { OpenCodeChatMessage(role: $0.role.rawValue, content: $0.content) },
            temperature: temperature,
            maxTokens: maxTokens,
            stream: true
        )

        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.timeoutInterval = timeoutInterval
        applyHeaders(to: &req, includeJSONContentType: true)
        req.httpBody = try JSONEncoder().encode(payload)

        let (bytes, response) = try await URLSession.shared.bytes(for: req)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            var rawBody = ""
            for try await line in bytes.lines {
                rawBody.append(line)
            }
            let bodyData = Data(rawBody.utf8)
            let kind = Self.classifyHTTPError(statusCode: http.statusCode, body: rawBody)
            let message = Self.extractErrorMessage(from: bodyData)
            throw OpenCodeHTTPFailure(statusCode: http.statusCode, kind: kind, message: message.isEmpty ? "HTTP \(http.statusCode)" : message)
        }

        let decoder = JSONDecoder()
        for try await rawLine in bytes.lines {
            if Task.isCancelled { break }
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("data:") else { continue }
            let dataStr = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            if dataStr == "[DONE]" { break }
            guard let data = dataStr.data(using: .utf8),
                  let chunk = try? decoder.decode(OpenCodeStreamChunk.self, from: data),
                  let delta = chunk.choices.first?.delta.content,
                  !delta.isEmpty else { continue }
            onDelta(delta)
        }
    }

    // MARK: - Error Classification

    enum ErrorKind: Sendable {
        case authFailed
        case freeUsageLimit
        case goUsageLimit
        case quotaLimit
        case modelUnusable
        case badRequest
        case transient
        case other
    }

    private struct OpenCodeHTTPFailure: Error {
        let statusCode: Int
        let kind: ErrorKind
        let message: String
    }

    static func classifyHTTPError(statusCode: Int, body: String) -> ErrorKind {
        let lower = body.lowercased()
        if statusCode == 401 || statusCode == 403 {
            return .authFailed
        }
        if statusCode == 402 || statusCode == 429 {
            if lower.contains("freeusagelimiterror") || lower.contains("free usage limit") {
                return .freeUsageLimit
            }
            if lower.contains("gousagelimiterror") || lower.contains("go usage limit") {
                return .goUsageLimit
            }
        }
        if statusCode == 402 {
            return .quotaLimit
        }
        if statusCode == 429 {
            let quotaWords = ["usage limit", "quota", "insufficient", "credit", "weekly limit", "daily limit", "monthly limit"]
            if quotaWords.contains(where: { lower.contains($0) }) {
                return .quotaLimit
            }
            return .transient
        }
        if statusCode == 404 || statusCode == 410 {
            return .modelUnusable
        }
        if statusCode == 400 || statusCode == 422 {
            let unusableWords = ["deprecated", "model_not_found", "model not found", "unknown model", "invalid model", "not available", "does not exist", "not supported model", "decommissioned"]
            if unusableWords.contains(where: { lower.contains($0) }) {
                return .modelUnusable
            }
            return .badRequest
        }
        if [408, 409, 500, 502, 503, 504].contains(statusCode) {
            return .transient
        }
        return .other
    }

    static func extractErrorMessage(from data: Data) -> String {
        guard !data.isEmpty else { return "" }
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let err = json["error"] as? [String: Any] {
                let errType = (err["type"] as? String ?? err["code"] as? String ?? "").trimmingCharacters(in: .whitespaces)
                let errMsg = (err["message"] as? String ?? "").trimmingCharacters(in: .whitespaces)
                if !errType.isEmpty && !errMsg.isEmpty { return "\(errType): \(errMsg)" }
                if !errMsg.isEmpty { return errMsg }
            }
            if let msg = json["message"] as? String, !msg.isEmpty {
                return msg.trimmingCharacters(in: .whitespaces)
            }
        }
        return String((String(data: data, encoding: .utf8) ?? "").prefix(260))
    }
}

// MARK: - Wire DTOs

private struct OpenCodeModelsEnvelope: Decodable {
    struct Entry: Decodable {
        let id: String
    }
    let data: [Entry]
}

private struct OpenCodeChatRequest: Encodable {
    let model: String
    let messages: [OpenCodeChatMessage]
    let temperature: Double
    let maxTokens: Int?
    let stream: Bool

    enum CodingKeys: String, CodingKey {
        case model, messages, temperature, stream
        case maxTokens = "max_tokens"
    }
}

private struct OpenCodeChatMessage: Encodable {
    let role: String
    let content: String
}

private struct OpenCodeStreamChunk: Decodable {
    struct Choice: Decodable {
        struct Delta: Decodable {
            let content: String?
        }
        let delta: Delta
    }
    let choices: [Choice]
}
