import Foundation

public enum ProviderKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case openCodeGo
    case ollama
    case openAI
    case anthropic
    case gemini
    case openAICompatible

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .openCodeGo: return "OpenCode Go（推荐 · 免费模型）"
        case .ollama: return "Ollama（本地）"
        case .openAI: return "OpenAI"
        case .anthropic: return "Anthropic Claude"
        case .gemini: return "Google Gemini"
        case .openAICompatible: return "OpenAI 兼容接口"
        }
    }

    public var keychainAccount: String {
        "provider.\(rawValue).apikey"
    }

    public var defaultBaseURL: String {
        switch self {
        case .openCodeGo: return OpenCodeGoProvider.defaultBaseURL
        case .ollama: return "http://127.0.0.1:11434"
        case .openAI: return "https://api.openai.com/v1"
        case .anthropic: return "https://api.anthropic.com/v1"
        case .gemini: return "https://generativelanguage.googleapis.com/v1beta"
        case .openAICompatible: return "https://api.deepseek.com/v1"
        }
    }

    public var defaultModel: String {
        switch self {
        case .openCodeGo: return OpenCodeGoProvider.autoFreeModel
        case .ollama: return "qwen3.5:9b-mlx"
        case .openAI: return "gpt-4.1"
        case .anthropic: return "claude-sonnet-4-5-20250929"
        case .gemini: return "gemini-2.5-flash"
        case .openAICompatible: return DeepSeekKeyResolver.resolveModel()
        }
    }
}

public enum EmbeddingBackend: String, Codable, CaseIterable, Identifiable, Sendable {
    case appleOnDevice
    case ollama
    case openAI
    case gemini

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .appleOnDevice: return "macOS 原生离线语义（零配置）"
        case .ollama: return "本地 Ollama Embedding"
        case .openAI: return "OpenAI Embedding"
        case .gemini: return "Gemini Embedding"
        }
    }

    /// 粗判是否可能把内容发往本机以外（Ollama 还需结合服务地址判断）。
    public var maySendContentOffDevice: Bool {
        switch self {
        case .appleOnDevice: return false
        case .ollama, .openAI, .gemini: return true
        }
    }
}

public struct ModelRouteTarget: Codable, Equatable, Sendable {
    public var provider: ProviderKind
    public var model: String

    public init(provider: ProviderKind, model: String) {
        self.provider = provider
        self.model = model
    }
}

/// Fast / Reasoning / Embedding 三轨路由配置
public struct ModelRouterConfig: Codable, Equatable, Sendable {
    public var openCodeGoBaseURL: String
    public var ollamaBaseURL: String
    public var openAIBaseURL: String
    public var anthropicBaseURL: String
    public var geminiBaseURL: String
    public var compatibleBaseURL: String

    /// 深度推理轨（动态视图编译 / Steering Diff / 锚点行内 Diff 安全阀 / 页内深度协作）
    public var reasoningRoute: ModelRouteTarget
    /// 轻量快速轨（后台轻量提取 / 摘要预处理）
    public var fastRoute: ModelRouteTarget

    /// 本地/云端向量化配置（与对话模型解耦）
    public var embeddingBackend: EmbeddingBackend
    public var ollamaEmbeddingModel: String
    public var openAIEmbeddingModel: String
    public var geminiEmbeddingModel: String

    public init(
        openCodeGoBaseURL: String = OpenCodeGoProvider.defaultBaseURL,
        ollamaBaseURL: String = "http://127.0.0.1:11434",
        openAIBaseURL: String = "https://api.openai.com/v1",
        anthropicBaseURL: String = "https://api.anthropic.com/v1",
        geminiBaseURL: String = "https://generativelanguage.googleapis.com/v1beta",
        compatibleBaseURL: String = "https://api.deepseek.com/v1",
        reasoningRoute: ModelRouteTarget = ModelRouteTarget(provider: .openCodeGo, model: OpenCodeGoProvider.autoFreeModel),
        fastRoute: ModelRouteTarget = ModelRouteTarget(provider: .openCodeGo, model: OpenCodeGoProvider.autoFreeModel),
        embeddingBackend: EmbeddingBackend = .appleOnDevice,
        ollamaEmbeddingModel: String = "nomic-embed-text",
        openAIEmbeddingModel: String = "text-embedding-3-small",
        geminiEmbeddingModel: String = "text-embedding-004"
    ) {
        self.openCodeGoBaseURL = openCodeGoBaseURL
        self.ollamaBaseURL = ollamaBaseURL
        self.openAIBaseURL = openAIBaseURL
        self.anthropicBaseURL = anthropicBaseURL
        self.geminiBaseURL = geminiBaseURL
        self.compatibleBaseURL = compatibleBaseURL
        self.reasoningRoute = reasoningRoute
        self.fastRoute = fastRoute
        self.embeddingBackend = embeddingBackend
        self.ollamaEmbeddingModel = ollamaEmbeddingModel
        self.openAIEmbeddingModel = openAIEmbeddingModel
        self.geminiEmbeddingModel = geminiEmbeddingModel
    }

    private enum CodingKeys: String, CodingKey {
        case openCodeGoBaseURL, ollamaBaseURL, openAIBaseURL, anthropicBaseURL, geminiBaseURL, compatibleBaseURL
        case reasoningRoute, fastRoute
        case embeddingBackend, ollamaEmbeddingModel, openAIEmbeddingModel, geminiEmbeddingModel
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.openCodeGoBaseURL = (try? c.decode(String.self, forKey: .openCodeGoBaseURL)) ?? OpenCodeGoProvider.defaultBaseURL
        self.ollamaBaseURL = (try? c.decode(String.self, forKey: .ollamaBaseURL)) ?? "http://127.0.0.1:11434"
        self.openAIBaseURL = (try? c.decode(String.self, forKey: .openAIBaseURL)) ?? "https://api.openai.com/v1"
        self.anthropicBaseURL = (try? c.decode(String.self, forKey: .anthropicBaseURL)) ?? "https://api.anthropic.com/v1"
        self.geminiBaseURL = (try? c.decode(String.self, forKey: .geminiBaseURL)) ?? "https://generativelanguage.googleapis.com/v1beta"
        self.compatibleBaseURL = (try? c.decode(String.self, forKey: .compatibleBaseURL)) ?? "https://api.deepseek.com/v1"
        self.reasoningRoute = (try? c.decode(ModelRouteTarget.self, forKey: .reasoningRoute))
            ?? ModelRouteTarget(provider: .openCodeGo, model: OpenCodeGoProvider.autoFreeModel)
        self.fastRoute = (try? c.decode(ModelRouteTarget.self, forKey: .fastRoute))
            ?? ModelRouteTarget(provider: .openCodeGo, model: OpenCodeGoProvider.autoFreeModel)
        self.embeddingBackend = (try? c.decode(EmbeddingBackend.self, forKey: .embeddingBackend)) ?? .appleOnDevice
        self.ollamaEmbeddingModel = (try? c.decode(String.self, forKey: .ollamaEmbeddingModel)) ?? "nomic-embed-text"
        self.openAIEmbeddingModel = (try? c.decode(String.self, forKey: .openAIEmbeddingModel)) ?? "text-embedding-3-small"
        self.geminiEmbeddingModel = (try? c.decode(String.self, forKey: .geminiEmbeddingModel)) ?? "text-embedding-004"
    }

    public func baseURL(for provider: ProviderKind) -> String {
        switch provider {
        case .openCodeGo: openCodeGoBaseURL
        case .ollama: ollamaBaseURL
        case .openAI: openAIBaseURL
        case .anthropic: anthropicBaseURL
        case .gemini: geminiBaseURL
        case .openAICompatible: compatibleBaseURL
        }
    }

    public func makeLLMProvider(for route: ModelRouteTarget) -> any LLMProvider {
        let baseURL = baseURL(for: route.provider)
        switch route.provider {
        case .openCodeGo:
            let key = KeychainStore.load(account: ProviderKind.openCodeGo.keychainAccount)
            return OpenCodeGoProvider(baseURLString: baseURL, apiKey: key)
        case .ollama:
            return OllamaProvider(baseURLString: baseURL, embeddingModel: ollamaEmbeddingModel)
        case .openAI:
            let key = KeychainStore.load(account: ProviderKind.openAI.keychainAccount) ?? ""
            return OpenAICompatibleProvider(providerName: "OpenAI", baseURLString: baseURL, apiKey: key, embeddingModel: openAIEmbeddingModel)
        case .anthropic:
            let key = KeychainStore.load(account: ProviderKind.anthropic.keychainAccount) ?? ""
            return AnthropicProvider(baseURLString: baseURL, apiKey: key)
        case .gemini:
            let key = KeychainStore.load(account: ProviderKind.gemini.keychainAccount) ?? ""
            return GeminiProvider(baseURLString: baseURL, apiKey: key, embeddingModel: geminiEmbeddingModel)
        case .openAICompatible:
            let keychainKey = KeychainStore.load(account: ProviderKind.openAICompatible.keychainAccount)
            let resolvedKey = compatibleBaseURL.lowercased().contains("deepseek")
                ? DeepSeekKeyResolver.resolve(explicitKey: keychainKey)
                : (keychainKey ?? "")
            let name = compatibleBaseURL.lowercased().contains("deepseek") ? "DeepSeek" : "OpenAI 兼容"
            return OpenAICompatibleProvider(providerName: name, baseURLString: baseURL, apiKey: resolvedKey, embeddingModel: openAIEmbeddingModel)
        }
    }

    public func makeEmbeddingProvider() -> any EmbeddingProvider {
        switch embeddingBackend {
        case .appleOnDevice:
            return AppleNLEmbeddingProvider()
        case .ollama:
            return OllamaProvider(baseURLString: ollamaBaseURL, embeddingModel: ollamaEmbeddingModel)
        case .openAI:
            let key = KeychainStore.load(account: ProviderKind.openAI.keychainAccount) ?? ""
            return OpenAICompatibleProvider(providerName: "OpenAI", baseURLString: openAIBaseURL, apiKey: key, embeddingModel: openAIEmbeddingModel)
        case .gemini:
            let key = KeychainStore.load(account: ProviderKind.gemini.keychainAccount) ?? ""
            return GeminiProvider(baseURLString: geminiBaseURL, apiKey: key, embeddingModel: geminiEmbeddingModel)
        }
    }

    public var activeEmbeddingModelKey: String {
        switch embeddingBackend {
        case .appleOnDevice: return "apple-nl-ondevice"
        case .ollama: return "ollama:\(ollamaEmbeddingModel)"
        case .openAI: return "openai:\(openAIEmbeddingModel)"
        case .gemini: return "gemini:\(geminiEmbeddingModel)"
        }
    }
}
