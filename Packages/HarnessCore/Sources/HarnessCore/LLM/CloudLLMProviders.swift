import Foundation

// MARK: - 0. DeepSeek API Key 自动解析器（绝不在日志或报错中输出密钥明文）

public enum DeepSeekKeyResolver {
    public static let defaultEnvFilePaths: [String] = {
        var paths: [String] = []
        let sourceFileURL = URL(fileURLWithPath: #filePath)
        let repoRootURL = sourceFileURL
            .deletingLastPathComponent() // LLM
            .deletingLastPathComponent() // HarnessCore
            .deletingLastPathComponent() // Sources
            .deletingLastPathComponent() // HarnessCore
            .deletingLastPathComponent() // Packages
            .deletingLastPathComponent() // harness-notes
        paths.append(repoRootURL.appendingPathComponent(".env").path)

        let cwd = FileManager.default.currentDirectoryPath
        if !cwd.isEmpty && cwd != "/" {
            paths.append((cwd as NSString).appendingPathComponent(".env"))
        }

        let home = FileManager.default.homeDirectoryForCurrentUser.path
        paths.append("\(home)/.harness-notes/.env")
        paths.append("\(home)/.env")
        return paths
    }()

    public static func resolve(explicitKey: String? = nil, customEnvFile: String? = nil) -> String {
        if let explicit = explicitKey?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            return explicit
        }
        let env = ProcessInfo.processInfo.environment
        if let fromEnv = env["DEEPSEEK_API_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines), !fromEnv.isEmpty {
            return fromEnv
        }

        var candidates: [String] = []
        if let custom = customEnvFile?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            candidates.append((custom as NSString).expandingTildeInPath)
        }
        if let envPath = env["DEEPSEEK_ENV_FILE"]?.trimmingCharacters(in: .whitespacesAndNewlines), !envPath.isEmpty {
            candidates.append((envPath as NSString).expandingTildeInPath)
        }
        candidates.append(contentsOf: defaultEnvFilePaths)

        var seen: Set<String> = []
        for path in candidates where seen.insert(path).inserted {
            if let found = OpenCodeGoKeyResolver.readEnvValue(named: "DEEPSEEK_API_KEY", fromFile: path), !found.isEmpty {
                return found
            }
        }
        return ""
    }

    public static func resolveModel(default defaultModel: String = "deepseek-chat", customEnvFile: String? = nil) -> String {
        let env = ProcessInfo.processInfo.environment
        if let fromEnv = env["DEEPSEEK_MODEL"]?.trimmingCharacters(in: .whitespacesAndNewlines), !fromEnv.isEmpty {
            return fromEnv
        }
        var candidates: [String] = []
        if let custom = customEnvFile?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            candidates.append((custom as NSString).expandingTildeInPath)
        }
        if let envPath = env["DEEPSEEK_ENV_FILE"]?.trimmingCharacters(in: .whitespacesAndNewlines), !envPath.isEmpty {
            candidates.append((envPath as NSString).expandingTildeInPath)
        }
        candidates.append(contentsOf: defaultEnvFilePaths)

        var seen: Set<String> = []
        for path in candidates where seen.insert(path).inserted {
            if let found = OpenCodeGoKeyResolver.readEnvValue(named: "DEEPSEEK_MODEL", fromFile: path), !found.isEmpty {
                return found
            }
        }
        return defaultModel
    }

    public static func keySourceDescription(keychainKey: String? = nil) -> String {
        if let k = keychainKey?.trimmingCharacters(in: .whitespacesAndNewlines), !k.isEmpty {
            return "已保存至 macOS Keychain"
        }
        let env = ProcessInfo.processInfo.environment
        if let fromEnv = env["DEEPSEEK_API_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines), !fromEnv.isEmpty {
            return "已读取环境变量 DEEPSEEK_API_KEY"
        }
        for path in defaultEnvFilePaths {
            if let found = OpenCodeGoKeyResolver.readEnvValue(named: "DEEPSEEK_API_KEY", fromFile: path), !found.isEmpty {
                let shortName = URL(fileURLWithPath: path).deletingLastPathComponent().lastPathComponent
                return "已自动读取 .env（\(shortName)）"
            }
        }
        return "未配置密钥（请在项目根目录 .env 填入 DEEPSEEK_API_KEY）"
    }
}

// MARK: - 1. OpenAI & OpenAI-Compatible Provider (OpenAI / DeepSeek / OpenRouter / Groq / vLLM)

public struct OpenAICompatibleProvider: FIMCompletionProvider, EmbeddingProvider, Sendable {
    public let providerName: String
    public let baseURL: URL
    public let apiKey: String
    public let modelName: String

    public init(
        providerName: String = "OpenAI",
        baseURLString: String = "https://api.openai.com/v1",
        apiKey: String,
        embeddingModel: String = "text-embedding-3-small"
    ) {
        self.providerName = providerName
        self.baseURL = URL(string: baseURLString) ?? URL(string: "https://api.openai.com/v1")!
        self.apiKey = apiKey
        self.modelName = embeddingModel
    }

    /// 推导专用 FIM / Completion 端点：DeepSeek 官方 FIM 位于 `https://api.deepseek.com/beta/completions`
    public var fimCompletionsEndpoint: URL {
        if let host = baseURL.host?.lowercased(), host.contains("deepseek.com") {
            let scheme = baseURL.scheme ?? "https"
            return URL(string: "\(scheme)://\(host)/beta/completions") ?? baseURL.appendingPathComponent("completions")
        }
        return baseURL.appendingPathComponent("completions")
    }

    public func checkHealth() async -> Bool {
        guard !apiKey.isEmpty else { return false }
        let url = baseURL.appendingPathComponent("models")
        var req = URLRequest(url: url)
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 6
        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            return (resp as? HTTPURLResponse)?.statusCode == 200
        } catch {
            return false
        }
    }

    public func listModels() async throws -> [LLMModelInfo] {
        guard !apiKey.isEmpty else {
            throw LLMProviderError.connectionFailed("未配置 \(providerName) API Key")
        }
        let url = baseURL.appendingPathComponent("models")
        var req = URLRequest(url: url)
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 10
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
            throw LLMProviderError.httpError(statusCode: http.statusCode, body: String(data: data, encoding: .utf8) ?? "")
        }
        let decoded = try JSONDecoder().decode(OpenAIModelsResponse.self, from: data)
        return decoded.data.map { LLMModelInfo(name: $0.id) }.sorted { $0.name < $1.name }
    }

    public func streamChat(
        messages: [LLMMessage],
        options: LLMRequestOptions
    ) -> AsyncThrowingStream<String, Error> {
        let endpoint = baseURL.appendingPathComponent("chat/completions")
        let key = apiKey
        let isDeepSeek = baseURL.host?.lowercased().contains("deepseek.com") == true
        let body = OpenAIChatRequest(
            model: options.model,
            messages: messages.map { OpenAIChatMessage(role: $0.role.rawValue, content: $0.content) },
            temperature: options.temperature,
            maxTokens: options.maxTokens,
            reasoningEffort: (isDeepSeek && options.disableThinking) ? "none" : nil,
            stream: true
        )

        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard !key.isEmpty else {
                        throw LLMProviderError.connectionFailed("未配置 \(providerName) API Key")
                    }
                    var req = URLRequest(url: endpoint)
                    req.httpMethod = "POST"
                    req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
                    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    req.httpBody = try JSONEncoder().encode(body)
                    req.timeoutInterval = 180

                    let (bytes, response) = try await URLSession.shared.bytes(for: req)
                    if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                        var errBody = ""
                        for try await line in bytes.lines { errBody.append(line) }
                        throw LLMProviderError.httpError(statusCode: http.statusCode, body: errBody)
                    }

                    let decoder = JSONDecoder()
                    for try await rawLine in bytes.lines {
                        if Task.isCancelled { break }
                        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard line.hasPrefix("data:") else { continue }
                        let payload = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                        if payload == "[DONE]" { break }
                        guard let data = payload.data(using: .utf8),
                              let chunk = try? decoder.decode(OpenAIStreamChunk.self, from: data),
                              let delta = chunk.choices.first?.delta.content,
                              !delta.isEmpty else { continue }
                        continuation.yield(delta)
                    }
                    continuation.finish()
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

    /// 原生专用 FIM / Completion 流式接口（DeepSeek 走 `/beta/completions`，零聊天提示词开销、非思考模式、低延迟）
    public func streamFillInMiddle(
        prefix: String,
        suffix: String,
        systemHint: String?,
        options: LLMRequestOptions
    ) -> AsyncThrowingStream<String, Error> {
        let endpoint = fimCompletionsEndpoint
        let key = apiKey
        let body = OpenAIFIMCompletionRequest(
            model: options.model,
            prompt: prefix,
            suffix: suffix.isEmpty ? nil : suffix,
            temperature: options.temperature,
            maxTokens: options.maxTokens,
            stream: true
        )

        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard !key.isEmpty else {
                        throw LLMProviderError.connectionFailed("未配置 \(providerName) API Key（请在项目根目录 .env 填入 DEEPSEEK_API_KEY）")
                    }
                    var req = URLRequest(url: endpoint)
                    req.httpMethod = "POST"
                    req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
                    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    req.httpBody = try JSONEncoder().encode(body)
                    req.timeoutInterval = 20

                    let (bytes, response) = try await URLSession.shared.bytes(for: req)
                    if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                        var errBody = ""
                        for try await line in bytes.lines { errBody.append(line) }
                        throw LLMProviderError.httpError(statusCode: http.statusCode, body: errBody)
                    }

                    let decoder = JSONDecoder()
                    for try await rawLine in bytes.lines {
                        if Task.isCancelled { break }
                        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard line.hasPrefix("data:") else { continue }
                        let payload = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                        if payload == "[DONE]" { break }
                        guard let data = payload.data(using: .utf8),
                              let chunk = try? decoder.decode(OpenAICompletionStreamChunk.self, from: data),
                              let text = chunk.choices.first?.text,
                              !text.isEmpty else { continue }
                        continuation.yield(text)
                    }
                    continuation.finish()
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

    public func embed(text: String) async throws -> [Float] {
        guard !apiKey.isEmpty else {
            throw LLMProviderError.connectionFailed("未配置 \(providerName) API Key")
        }
        let endpoint = baseURL.appendingPathComponent("embeddings")
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(OpenAIEmbeddingRequest(model: modelName, input: text))
        req.timeoutInterval = 30

        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
            throw LLMProviderError.httpError(statusCode: http.statusCode, body: String(data: data, encoding: .utf8) ?? "")
        }
        let decoded = try JSONDecoder().decode(OpenAIEmbeddingResponse.self, from: data)
        return decoded.data.first?.embedding ?? []
    }
}

// MARK: - 2. Anthropic Claude Native Provider (/v1/messages SSE)

public struct AnthropicProvider: LLMProvider, Sendable {
    public let providerName: String = "Anthropic Claude"
    public let baseURL: URL
    public let apiKey: String

    public init(baseURLString: String = "https://api.anthropic.com/v1", apiKey: String) {
        self.baseURL = URL(string: baseURLString) ?? URL(string: "https://api.anthropic.com/v1")!
        self.apiKey = apiKey
    }

    public func checkHealth() async -> Bool {
        !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public func listModels() async throws -> [LLMModelInfo] {
        [
            LLMModelInfo(name: "claude-sonnet-4-5-20250929"),
            LLMModelInfo(name: "claude-3-7-sonnet-latest"),
            LLMModelInfo(name: "claude-3-5-haiku-latest")
        ]
    }

    public func streamChat(
        messages: [LLMMessage],
        options: LLMRequestOptions
    ) -> AsyncThrowingStream<String, Error> {
        let endpoint = baseURL.appendingPathComponent("messages")
        let key = apiKey
        let systemPrompt = messages.filter { $0.role == .system }.map(\.content).joined(separator: "\n\n")
        let dialog = messages
            .filter { $0.role != .system }
            .map { AnthropicMessage(role: $0.role == .assistant ? "assistant" : "user", content: $0.content) }
        let payload = AnthropicRequest(
            model: options.model,
            maxTokens: 4096,
            system: systemPrompt.isEmpty ? nil : systemPrompt,
            messages: dialog,
            temperature: options.temperature,
            stream: true
        )

        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard !key.isEmpty else {
                        throw LLMProviderError.connectionFailed("未配置 Anthropic API Key")
                    }
                    var req = URLRequest(url: endpoint)
                    req.httpMethod = "POST"
                    req.setValue(key, forHTTPHeaderField: "x-api-key")
                    req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
                    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    req.httpBody = try JSONEncoder().encode(payload)
                    req.timeoutInterval = 180

                    let (bytes, response) = try await URLSession.shared.bytes(for: req)
                    if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                        var errBody = ""
                        for try await line in bytes.lines { errBody.append(line) }
                        throw LLMProviderError.httpError(statusCode: http.statusCode, body: errBody)
                    }

                    let decoder = JSONDecoder()
                    for try await rawLine in bytes.lines {
                        if Task.isCancelled { break }
                        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard line.hasPrefix("data:") else { continue }
                        let jsonStr = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                        guard let data = jsonStr.data(using: .utf8),
                              let event = try? decoder.decode(AnthropicStreamEvent.self, from: data) else { continue }
                        if event.type == "content_block_delta", let text = event.delta?.text, !text.isEmpty {
                            continuation.yield(text)
                        } else if event.type == "message_stop" {
                            break
                        }
                    }
                    continuation.finish()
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
}

// MARK: - 3. Google Gemini Native Provider (streamGenerateContent SSE + embedContent)

public struct GeminiProvider: LLMProvider, EmbeddingProvider, Sendable {
    public let providerName: String = "Google Gemini"
    public let baseURL: URL
    public let apiKey: String
    public let modelName: String

    public init(
        baseURLString: String = "https://generativelanguage.googleapis.com/v1beta",
        apiKey: String,
        embeddingModel: String = "text-embedding-004"
    ) {
        self.baseURL = URL(string: baseURLString) ?? URL(string: "https://generativelanguage.googleapis.com/v1beta")!
        self.apiKey = apiKey
        self.modelName = embeddingModel
    }

    public func checkHealth() async -> Bool {
        guard !apiKey.isEmpty else { return false }
        var comps = URLComponents(url: baseURL.appendingPathComponent("models"), resolvingAgainstBaseURL: false)
        comps?.queryItems = [URLQueryItem(name: "key", value: apiKey)]
        guard let url = comps?.url else { return false }
        var req = URLRequest(url: url)
        req.timeoutInterval = 6
        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            return (resp as? HTTPURLResponse)?.statusCode == 200
        } catch {
            return false
        }
    }

    public func listModels() async throws -> [LLMModelInfo] {
        [
            LLMModelInfo(name: "gemini-2.5-pro"),
            LLMModelInfo(name: "gemini-2.5-flash"),
            LLMModelInfo(name: "gemini-2.0-flash")
        ]
    }

    public func streamChat(
        messages: [LLMMessage],
        options: LLMRequestOptions
    ) -> AsyncThrowingStream<String, Error> {
        let key = apiKey
        let systemPrompt = messages.filter { $0.role == .system }.map(\.content).joined(separator: "\n\n")
        let contents = messages.filter { $0.role != .system }.map { msg in
            GeminiContent(
                role: msg.role == .assistant ? "model" : "user",
                parts: [GeminiPart(text: msg.content)]
            )
        }
        let body = GeminiGenerateRequest(
            systemInstruction: systemPrompt.isEmpty ? nil : GeminiContent(role: nil, parts: [GeminiPart(text: systemPrompt)]),
            contents: contents,
            generationConfig: GeminiGenerationConfig(temperature: options.temperature)
        )

        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard !key.isEmpty else {
                        throw LLMProviderError.connectionFailed("未配置 Gemini API Key")
                    }
                    let path = "models/\(options.model):streamGenerateContent"
                    var comps = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)
                    comps?.queryItems = [
                        URLQueryItem(name: "alt", value: "sse"),
                        URLQueryItem(name: "key", value: key)
                    ]
                    guard let endpoint = comps?.url else {
                        throw LLMProviderError.invalidEndpoint(path)
                    }
                    var req = URLRequest(url: endpoint)
                    req.httpMethod = "POST"
                    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    req.httpBody = try JSONEncoder().encode(body)
                    req.timeoutInterval = 180

                    let (bytes, response) = try await URLSession.shared.bytes(for: req)
                    if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                        var errBody = ""
                        for try await line in bytes.lines { errBody.append(line) }
                        throw LLMProviderError.httpError(statusCode: http.statusCode, body: errBody)
                    }

                    let decoder = JSONDecoder()
                    for try await rawLine in bytes.lines {
                        if Task.isCancelled { break }
                        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard line.hasPrefix("data:") else { continue }
                        let jsonStr = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                        guard let data = jsonStr.data(using: .utf8),
                              let chunk = try? decoder.decode(GeminiStreamResponse.self, from: data),
                              let text = chunk.candidates?.first?.content?.parts?.first?.text,
                              !text.isEmpty else { continue }
                        continuation.yield(text)
                    }
                    continuation.finish()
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

    public func embed(text: String) async throws -> [Float] {
        guard !apiKey.isEmpty else {
            throw LLMProviderError.connectionFailed("未配置 Gemini API Key")
        }
        let path = "models/\(modelName):embedContent"
        var comps = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        comps?.queryItems = [URLQueryItem(name: "key", value: apiKey)]
        guard let endpoint = comps?.url else {
            throw LLMProviderError.invalidEndpoint(path)
        }
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(
            GeminiEmbedRequest(content: GeminiContent(role: nil, parts: [GeminiPart(text: text)]))
        )
        req.timeoutInterval = 30

        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
            throw LLMProviderError.httpError(statusCode: http.statusCode, body: String(data: data, encoding: .utf8) ?? "")
        }
        let decoded = try JSONDecoder().decode(GeminiEmbedResponse.self, from: data)
        return decoded.embedding.values
    }
}

// MARK: - Wire DTOs

private struct OpenAIModelsResponse: Decodable {
    let data: [Item]
    struct Item: Decodable { let id: String }
}

private struct OpenAIChatRequest: Encodable {
    let model: String
    let messages: [OpenAIChatMessage]
    let temperature: Double
    let maxTokens: Int?
    let reasoningEffort: String?
    let stream: Bool

    enum CodingKeys: String, CodingKey {
        case model, messages, temperature, stream
        case maxTokens = "max_tokens"
        case reasoningEffort = "reasoning_effort"
    }
}

private struct OpenAIChatMessage: Encodable {
    let role: String
    let content: String
}

private struct OpenAIStreamChunk: Decodable {
    let choices: [Choice]
    struct Choice: Decodable {
        let delta: Delta
        struct Delta: Decodable { let content: String? }
    }
}

private struct OpenAIFIMCompletionRequest: Encodable {
    let model: String
    let prompt: String
    let suffix: String?
    let temperature: Double
    let maxTokens: Int?
    let stream: Bool

    enum CodingKeys: String, CodingKey {
        case model, prompt, suffix, temperature, stream
        case maxTokens = "max_tokens"
    }
}

private struct OpenAICompletionStreamChunk: Decodable {
    let choices: [Choice]
    struct Choice: Decodable {
        let text: String?
    }
}

private struct OpenAIEmbeddingRequest: Encodable {
    let model: String
    let input: String
}

private struct OpenAIEmbeddingResponse: Decodable {
    let data: [Item]
    struct Item: Decodable { let embedding: [Float] }
}

private struct AnthropicRequest: Encodable {
    let model: String
    let maxTokens: Int
    let system: String?
    let messages: [AnthropicMessage]
    let temperature: Double
    let stream: Bool

    enum CodingKeys: String, CodingKey {
        case model
        case maxTokens = "max_tokens"
        case system
        case messages
        case temperature
        case stream
    }
}

private struct AnthropicMessage: Encodable {
    let role: String
    let content: String
}

private struct AnthropicStreamEvent: Decodable {
    let type: String
    let delta: Delta?
    struct Delta: Decodable { let text: String? }
}

private struct GeminiGenerateRequest: Encodable {
    let systemInstruction: GeminiContent?
    let contents: [GeminiContent]
    let generationConfig: GeminiGenerationConfig

    enum CodingKeys: String, CodingKey {
        case systemInstruction = "system_instruction"
        case contents
        case generationConfig
    }
}

private struct GeminiContent: Codable {
    let role: String?
    let parts: [GeminiPart]?
}

private struct GeminiPart: Codable {
    let text: String?
}

private struct GeminiGenerationConfig: Encodable {
    let temperature: Double
}

private struct GeminiStreamResponse: Decodable {
    let candidates: [Candidate]?
    struct Candidate: Decodable { let content: GeminiContent? }
}

private struct GeminiEmbedRequest: Encodable {
    let content: GeminiContent
}

private struct GeminiEmbedResponse: Decodable {
    let embedding: Values
    struct Values: Decodable { let values: [Float] }
}
