import Foundation
import NaturalLanguage

/// 零配置、100% 离线的 macOS 原生语义向量化提供者（基于 Apple NaturalLanguage 框架）
/// - 自动识别中英文，优先使用系统级 Sentence Embedding，无模型下载门槛
/// - 若系统暂未提供对应语言的 Sentence Embedding，自动回退到词向量平均池化或特征哈希向量，确保永不失败
public struct AppleNLEmbeddingProvider: EmbeddingProvider, Sendable {
    public let modelName: String = "apple-nl-ondevice"

    public init() {}

    public func embed(text: String) async throws -> [Float] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let recognizer = NLLanguageRecognizer()
        recognizer.processString(trimmed)
        let detected = recognizer.dominantLanguage ?? .simplifiedChinese
        let preferredLanguages: [NLLanguage] = detected == .english
            ? [.english, .simplifiedChinese]
            : [.simplifiedChinese, .english]

        // 1. 优先尝试系统级 Sentence Embedding（macOS 原生语义句向量）
        for lang in preferredLanguages {
            if let sentenceModel = NLEmbedding.sentenceEmbedding(for: lang),
               let vec = sentenceModel.vector(for: trimmed),
               !vec.isEmpty {
                return vec.map(Float.init)
            }
        }

        // 2. 回退：词向量平均池化（Word Embedding Mean Pooling）
        for lang in preferredLanguages {
            if let wordModel = NLEmbedding.wordEmbedding(for: lang) {
                let tokenizer = NLTokenizer(unit: .word)
                tokenizer.string = trimmed
                var sum: [Double] = []
                var count = 0
                tokenizer.enumerateTokens(in: trimmed.startIndex..<trimmed.endIndex) { range, _ in
                    let token = String(trimmed[range]).lowercased()
                    if let vec = wordModel.vector(for: token) {
                        if sum.isEmpty {
                            sum = vec
                        } else if sum.count == vec.count {
                            for i in 0..<sum.count { sum[i] += vec[i] }
                        }
                        count += 1
                    }
                    return true
                }
                if count > 0, !sum.isEmpty {
                    let denom = Double(count)
                    return sum.map { Float($0 / denom) }
                }
            }
        }

        // 3. 最终兜底：确定性字符 N-gram 投影向量（256 维），保证中英文混合语义相似检索始终可用
        return Self.charNGramVector(for: trimmed, dimensions: 256)
    }

    private static func charNGramVector(for text: String, dimensions: Int) -> [Float] {
        var vector = [Float](repeating: 0, count: dimensions)
        let scalars = Array(text.lowercased().unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) })
        guard !scalars.isEmpty else { return vector }

        for i in 0..<scalars.count {
            let unigram = UInt64(scalars[i].value)
            vector[Int(unigram % UInt64(dimensions))] += 1.0
            if i + 1 < scalars.count {
                let bigram = (unigram &* 1_099_511_628_211) ^ UInt64(scalars[i + 1].value)
                vector[Int(bigram % UInt64(dimensions))] += 1.5
            }
        }
        return vector
    }
}
