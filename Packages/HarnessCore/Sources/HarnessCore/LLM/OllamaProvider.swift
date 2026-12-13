import Foundation

/// 纯 Swift URLSession 流式接入本地 Ollama 服务（默认 http://127.0.0.1:11434）
public struct OllamaProvider: FIMCompletionProvider, EmbeddingProvider, Sendable {
    public let baseURL: URL
    public let providerName: String = "Ollama (Local)"
    public let modelName: String

    public init(baseURLString: String = "http://127.0.0.1:11434", embeddingModel: String = "nomic-embed-text") {
        self.baseURL = URL(string: baseURLString) ?? URL(string: "http://127.0.0.1:11434")!
        self.modelName = embeddingModel
    }

    public func checkHealth() async -> Bool {
        let url = baseURL.appendingPathComponent("api/tags")
        var request = URLRequest(url: url)
        request.timeoutInterval = 3
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            return (response as? HTTPURLResponse)?.statusCode == 200
        } catch {
            return false
        }
    }

    public func listModels() async throws -> [LLMModelInfo] {
        let url = baseURL.appendingPathComponent("api/tags")
        var request = URLRequest(url: url)
        request.timeoutInterval = 5

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw LLMProviderError.connectionFailed(error.localizedDescription)
        }

        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw LLMProviderError.httpError(statusCode: http.statusCode, body: body)
        }

        let decoded = try JSONDecoder().decode(OllamaTagsResponse.self, from: data)
        return decoded.models.map {
            LLMModelInfo(
                name: $0.name,
                sizeBytes: $0.size,
                parameterSize: $0.details?.parameterSize
            )
        }
    }

    public func streamChat(
        messages: [LLMMessage],
        options: LLMRequestOptions
    ) -> AsyncThrowingStream<String, Error> {
        let endpoint = baseURL.appendingPathComponent("api/chat")
        let payload = OllamaChatRequest(
            model: options.model,
            messages: messages.map { OllamaChatMessage(role: $0.role.rawValue, content: $0.content) },
            stream: true,
            think: options.disableThinking ? false : nil,
            options: OllamaChatOptions(temperature: options.temperature, numPredict: options.maxTokens)
        )

        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var request = URLRequest(url: endpoint)
                    request.httpMethod = "POST"
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.httpBody = try JSONEncoder().encode(payload)
                    request.timeoutInterval = 180

                    let (bytes, response) = try await URLSession.shared.bytes(for: request)
                    if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                        var body = ""
                        for try await line in bytes.lines {
                            body.append(line)
                        }
                        throw LLMProviderError.httpError(statusCode: http.statusCode, body: body)
                    }

                    let decoder = JSONDecoder()
                    for try await line in bytes.lines {
                        if Task.isCancelled { break }
                        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { continue }
                        let chunk = try decoder.decode(OllamaChatStreamChunk.self, from: data)
                        if let content = chunk.message?.content, !content.isEmpty {
                            continuation.yield(content)
                        }
                        if chunk.done == true {
                            break
                        }
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch let error as LLMProviderError {
                    continuation.finish(throwing: error)
                } catch {
                    continuation.finish(throwing: LLMProviderError.connectionFailed(error.localizedDescription))
                }
            }

            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    /// 原生 Ollama `/api/generate` FIM 补全接口：直传 prefix + suffix 并显式关闭 think，首字更快、省去聊天提示词开销
    public func streamFillInMiddle(
        prefix: String,
        suffix: String,
        systemHint: String?,
        options: LLMRequestOptions
    ) -> AsyncThrowingStream<String, Error> {
        let endpoint = baseURL.appendingPathComponent("api/generate")
        let payload = OllamaGenerateRequest(
            model: options.model,
            prompt: prefix,
            suffix: suffix.isEmpty ? nil : suffix,
            system: systemHint,
            stream: true,
            think: false,
            options: OllamaChatOptions(temperature: options.temperature, numPredict: options.maxTokens)
        )

        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var request = URLRequest(url: endpoint)
                    request.httpMethod = "POST"
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.httpBody = try JSONEncoder().encode(payload)
                    request.timeoutInterval = 30

                    let (bytes, response) = try await URLSession.shared.bytes(for: request)
                    if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                        var body = ""
                        for try await line in bytes.lines {
                            body.append(line)
                        }
                        throw LLMProviderError.httpError(statusCode: http.statusCode, body: body)
                    }

                    let decoder = JSONDecoder()
                    for try await line in bytes.lines {
                        if Task.isCancelled { break }
                        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { continue }
                        let chunk = try decoder.decode(OllamaGenerateStreamChunk.self, from: data)
                        if let text = chunk.response, !text.isEmpty {
                            continuation.yield(text)
                        }
                        if chunk.done == true { break }
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch let error as LLMProviderError {
                    continuation.finish(throwing: error)
                } catch {
                    continuation.finish(throwing: LLMProviderError.connectionFailed(error.localizedDescription))
                }
            }

            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    public func embed(text: String) async throws -> [Float] {
        // 优先尝试新版 Ollama /api/embed，失败则自动兼容旧版 /api/embeddings
        let modernEndpoint = baseURL.appendingPathComponent("api/embed")
        var modernReq = URLRequest(url: modernEndpoint)
        modernReq.httpMethod = "POST"
        modernReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        modernReq.httpBody = try JSONEncoder().encode(OllamaModernEmbedRequest(model: modelName, input: text))
        modernReq.timeoutInterval = 30

        if let (data, resp) = try? await URLSession.shared.data(for: modernReq),
           (resp as? HTTPURLResponse)?.statusCode == 200,
           let decoded = try? JSONDecoder().decode(OllamaModernEmbedResponse.self, from: data),
           let first = decoded.embeddings.first,
           !first.isEmpty {
            return first
        }

        let endpoint = baseURL.appendingPathComponent("api/embeddings")
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(OllamaEmbeddingRequest(model: modelName, prompt: text))
        request.timeoutInterval = 30

        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw LLMProviderError.httpError(statusCode: http.statusCode, body: body)
        }
        let decoded = try JSONDecoder().decode(OllamaEmbeddingResponse.self, from: data)
        return decoded.embedding
    }
}

// MARK: - Ollama Wire DTOs

private struct OllamaTagsResponse: Decodable {
    let models: [OllamaTagModel]
}

private struct OllamaTagModel: Decodable {
    let name: String
    let size: Int64?
    let details: Details?

    struct Details: Decodable {
        let parameterSize: String?

        enum CodingKeys: String, CodingKey {
            case parameterSize = "parameter_size"
        }
    }
}

private struct OllamaChatRequest: Encodable {
    let model: String
    let messages: [OllamaChatMessage]
    let stream: Bool
    let think: Bool?
    let options: OllamaChatOptions
}

private struct OllamaChatMessage: Codable {
    let role: String
    let content: String
}

private struct OllamaChatOptions: Encodable {
    let temperature: Double
    let numPredict: Int?

    enum CodingKeys: String, CodingKey {
        case temperature
        case numPredict = "num_predict"
    }
}

private struct OllamaGenerateRequest: Encodable {
    let model: String
    let prompt: String
    let suffix: String?
    let system: String?
    let stream: Bool
    let think: Bool
    let options: OllamaChatOptions
}

private struct OllamaGenerateStreamChunk: Decodable {
    let response: String?
    let done: Bool?
}

private struct OllamaChatStreamChunk: Decodable {
    let message: OllamaChatMessage?
    let done: Bool?
}

private struct OllamaModernEmbedRequest: Encodable {
    let model: String
    let input: String
}

private struct OllamaModernEmbedResponse: Decodable {
    let embeddings: [[Float]]
}

private struct OllamaEmbeddingRequest: Encodable {
    let model: String
    let prompt: String
}

private struct OllamaEmbeddingResponse: Decodable {
    let embedding: [Float]
}
