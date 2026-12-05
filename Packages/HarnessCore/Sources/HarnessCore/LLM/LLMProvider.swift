import Foundation

public struct LLMMessage: Codable, Hashable, Sendable {
    public enum Role: String, Codable, Sendable {
        case system
        case user
        case assistant
    }

    public let role: Role
    public let content: String

    public init(role: Role, content: String) {
        self.role = role
        self.content = content
    }
}

public struct LLMRequestOptions: Sendable {
    public var model: String
    public var temperature: Double
    public var maxTokens: Int?
    /// 显式关闭推理/思考模式（如 DeepSeek `reasoning_effort: "none"`），用于低延迟行内补全
    public var disableThinking: Bool

    public init(
        model: String,
        temperature: Double = 0.3,
        maxTokens: Int? = nil,
        disableThinking: Bool = false
    ) {
        self.model = model
        self.temperature = temperature
        self.maxTokens = maxTokens
        self.disableThinking = disableThinking
    }
}

public struct LLMModelInfo: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let sizeBytes: Int64?
    public let parameterSize: String?

    public init(name: String, sizeBytes: Int64? = nil, parameterSize: String? = nil) {
        self.id = name
        self.name = name
        self.sizeBytes = sizeBytes
        self.parameterSize = parameterSize
    }
}

public enum LLMProviderError: Error, LocalizedError, Sendable {
    case invalidEndpoint(String)
    case connectionFailed(String)
    case httpError(statusCode: Int, body: String)
    case decodingFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint(let url):
            return "无效的模型服务地址：\(url)"
        case .connectionFailed(let detail):
            return "无法连接到模型服务（请确认 Ollama 已启动）：\(detail)"
        case .httpError(let code, let body):
            return "模型服务返回 HTTP \(code)：\(body)"
        case .decodingFailed(let detail):
            return "解析模型响应失败：\(detail)"
        }
    }
}

/// 统一 LLM 协议：支持本地 Ollama，并可无缝扩展 OpenAI / Anthropic / Gemini / MLX Swift
public protocol LLMProvider: Sendable {
    var providerName: String { get }

    func listModels() async throws -> [LLMModelInfo]
    func checkHealth() async -> Bool
    func streamChat(
        messages: [LLMMessage],
        options: LLMRequestOptions
    ) -> AsyncThrowingStream<String, Error>
}

/// 支持原生 Fill-in-the-Middle（补全专用接口，无多余聊天提示词开销）的 Provider 协议
public protocol FIMCompletionProvider: LLMProvider {
    func streamFillInMiddle(
        prefix: String,
        suffix: String,
        systemHint: String?,
        options: LLMRequestOptions
    ) -> AsyncThrowingStream<String, Error>
}

/// 预留 Phase 2 向量化协议（与对话模型解耦）
public protocol EmbeddingProvider: Sendable {
    var modelName: String { get }
    func embed(text: String) async throws -> [Float]
}
