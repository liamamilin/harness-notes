import Foundation

/// A. IngestionActor（无摩擦摄入）
/// 1. 0 延迟 Append-Only 写入 raw/YYYY-MM.jsonl
/// 2. 立即写入 index.sqlite 的 FTS5 全文表
/// 3. 轻量级元数据提取（标签/字数），绝不打扰用户写作
public actor IngestionActor {
    private let rawStore: RawStreamStore
    private let database: DatabaseManager

    public init(rawStore: RawStreamStore, database: DatabaseManager) {
        self.rawStore = rawStore
        self.database = database
    }

    /// 0 延迟落盘原始流 + FTS5 索引；若传入 EmbeddingProvider，则在后台异步写入本地向量，绝不阻塞写入
    @discardableResult
    public func ingest(
        content: String,
        source: EntrySource = .quickCapture,
        extraMetadata: [String: String] = [:],
        embeddingProvider: (any EmbeddingProvider)? = nil,
        embeddingModelKey: String? = nil
    ) async throws -> RawEntry {
        let cleaned = content.trimmingCharacters(in: .whitespacesAndNewlines)
        var metadata = extraMetadata
        metadata["charCount"] = "\(cleaned.count)"

        let tags = Self.extractInlineTags(from: cleaned)
        if !tags.isEmpty {
            metadata["tags"] = tags.joined(separator: ",")
        }

        let entry = RawEntry(
            content: cleaned,
            source: source,
            metadata: metadata
        )

        // 铁律：先落盘不可变原始流，再写入可重建索引
        _ = try await rawStore.append(entry)
        try await database.index(entry: entry)

        if let embeddingProvider {
            let modelKey = embeddingModelKey ?? embeddingProvider.modelName
            let db = database
            Task.detached(priority: .utility) {
                if let vec = try? await embeddingProvider.embed(text: entry.content), !vec.isEmpty {
                    try? await db.upsertVector(entryID: entry.id, model: modelKey, vector: vec)
                }
            }
        }

        return entry
    }

    /// 启动同步或一键重编索引：以 raw/ 为唯一真相源重建 SQLite FTS5
    public func syncIndexFromRawStream() async throws -> [RawEntry] {
        let entries = try await rawStore.readAll(newestFirst: true)
        try await database.rebuildIndex(from: entries)
        return entries
    }

    /// 后台补全尚未向量化的原始记录（换 Embedding 模型时自动增量/全量补齐）
    @discardableResult
    public func backfillMissingEmbeddings(
        provider: any EmbeddingProvider,
        modelKey: String? = nil,
        onProgress: (@Sendable (Int, Int) async -> Void)? = nil
    ) async throws -> Int {
        let resolvedKey = modelKey ?? provider.modelName
        let missing = try await database.entriesMissingEmbedding(forModel: resolvedKey, limit: 1000)
        let total = missing.count
        var done = 0
        for entry in missing {
            if Task.isCancelled { break }
            if let vector = try? await provider.embed(text: entry.content), !vector.isEmpty {
                try await database.upsertVector(entryID: entry.id, model: resolvedKey, vector: vector)
                done += 1
            }
            if let onProgress {
                await onProgress(done, total)
            }
        }
        return done
    }

    public func embeddedCount(forModelKey key: String) async throws -> Int {
        try await database.countEmbeddedEntries(forModel: key)
    }

    public func clearAllVectors() async throws {
        try await database.clearVectors()
    }

    public func search(query: String, limit: Int = 30) async throws -> [SearchHit] {
        try await database.search(query: query, limit: limit)
    }

    /// 混合检索：FTS5 关键词 + 本地向量余弦相似度 RRF 融合
    public func hybridSearch(
        query: String,
        embeddingProvider: (any EmbeddingProvider)?,
        embeddingModelKey: String?,
        limit: Int = 30
    ) async throws -> [SearchHit] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return try await recentEntries(limit: limit).map {
                SearchHit(entry: $0, snippet: $0.content, score: 0, matchKind: .keyword)
            }
        }
        var queryVec: [Float]? = nil
        if let embeddingProvider {
            queryVec = try? await embeddingProvider.embed(text: trimmed)
        }
        return try await database.hybridSearch(
            query: trimmed,
            queryVector: queryVec,
            embeddingModel: embeddingModelKey ?? embeddingProvider?.modelName,
            limit: limit
        )
    }

    public func recentEntries(limit: Int = 100) async throws -> [RawEntry] {
        try await database.fetchRecent(limit: limit)
    }

    private static func extractInlineTags(from text: String) -> [String] {
        let pattern = #"#([\p{L}\p{N}_\-/]+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        let matches = regex.matches(in: text, range: range)
        var seen = Set<String>()
        var tags: [String] = []
        for match in matches {
            if let r = Range(match.range(at: 1), in: text) {
                let tag = String(text[r])
                if seen.insert(tag).inserted {
                    tags.append(tag)
                }
            }
        }
        return tags
    }
}
