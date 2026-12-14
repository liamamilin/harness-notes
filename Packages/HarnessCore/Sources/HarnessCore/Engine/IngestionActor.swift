import Foundation

/// A. IngestionActor（无摩擦摄入）
/// 1. 0 延迟 Append-Only 写入 raw/YYYY-MM.jsonl
/// 2. 立即写入 index.sqlite 的 FTS5 全文表
/// 3. 轻量级元数据提取（标签/字数），绝不打扰用户写作
public actor IngestionActor {
    private let rawStore: RawStreamStore
    private let database: DatabaseManager
    public private(set) var indexNeedsRebuild = false

    public init(rawStore: RawStreamStore, database: DatabaseManager) {
        self.rawStore = rawStore
        self.database = database
    }

    /// 0 延迟落盘原始流 + FTS5 索引；若传入 EmbeddingProvider，则在后台异步写入本地向量，绝不阻塞写入。
    /// `commitPermit` 提前跳过失效任务；最终校验在 `DatabaseManager.upsertVector` 写事务内完成。
    @discardableResult
    public func ingest(
        content: String,
        source: EntrySource = .quickCapture,
        extraMetadata: [String: String] = [:],
        embeddingProvider: (any EmbeddingProvider)? = nil,
        embeddingModelKey: String? = nil,
        commitPermit: EmbeddingCommitPermit? = nil,
        waitForEmbedding: Bool = false
    ) async throws -> RawEntry {
        try await ingest(
            RawEntry(content: content, source: source, metadata: extraMetadata),
            embeddingProvider: embeddingProvider,
            embeddingModelKey: embeddingModelKey,
            commitPermit: commitPermit,
            waitForEmbedding: waitForEmbedding
        )
    }

    @discardableResult
    public func ingest(
        _ draft: RawEntry,
        deduplicateByID: Bool = false,
        embeddingProvider: (any EmbeddingProvider)? = nil,
        embeddingModelKey: String? = nil,
        commitPermit: EmbeddingCommitPermit? = nil,
        waitForEmbedding: Bool = false
    ) async throws -> RawEntry {
        let cleaned = draft.content.trimmingCharacters(in: .whitespacesAndNewlines)
        var metadata = draft.metadata
        metadata["charCount"] = "\(cleaned.count)"

        let tags = Self.extractInlineTags(from: cleaned)
        if !tags.isEmpty {
            metadata["tags"] = tags.joined(separator: ",")
        }

        let candidate = RawEntry(
            id: draft.id,
            createdAt: draft.createdAt,
            content: cleaned,
            source: draft.source,
            metadata: metadata
        )

        // 铁律：先落盘不可变原始流，再写入可重建索引
        let entry: RawEntry
        if deduplicateByID {
            entry = try await rawStore.appendOnce(candidate)
        } else {
            _ = try await rawStore.append(candidate)
            entry = candidate
        }
        do {
            try await database.index(entry: entry)
        } catch {
            indexNeedsRebuild = true
            return entry
        }

        if let embeddingProvider {
            let modelKey = embeddingModelKey ?? embeddingProvider.modelName
            let permit = commitPermit
            let db = database
            let work = Task.detached(priority: .utility) {
                guard let vec = try? await embeddingProvider.embed(text: entry.content), !vec.isEmpty else {
                    return
                }
                // 提前跳过已失效任务；最终校验在 DatabaseManager 写事务内完成
                if let permit, !permit.isAllowed() { return }
                _ = try? await db.upsertVector(
                    entryID: entry.id,
                    model: modelKey,
                    vector: vec,
                    commitPermit: permit
                )
            }
            if waitForEmbedding {
                await work.value
            }
        }

        return entry
    }

    /// 启动同步或一键重编索引：以 raw/ 为唯一真相源重建 SQLite FTS5
    public func syncIndexFromRawStream() async throws -> [RawEntry] {
        let entries = try await rawStore.readAll(newestFirst: true)
        try await rebuildIndex(from: entries)
        return entries
    }

    /// 外部入口只在缓存与原始流有差异时尝试重建，索引失败仍可查原始流。
    public func warmIndex() async throws {
        let entries = try await rawStore.readAll()
        if (try? await database.countEntries()) != entries.count {
            try? await rebuildIndex(from: entries)
        }
    }

    private func rebuildIndex(from entries: [RawEntry]) async throws {
        do {
            try await database.rebuildIndex(from: entries)
            indexNeedsRebuild = false
        } catch {
            indexNeedsRebuild = true
            throw error
        }
    }

    /// 后台补全尚未向量化的原始记录（换 Embedding 模型时自动增量/全量补齐）。
    /// `shouldSendNext` 在每条发送前复核；返回 false 时立即停止，不再发送下一条。
    /// 仅在数据库确认实际写入后增加完成计数；最终绑定校验在 `upsertVector` 写事务内。
    @discardableResult
    public func backfillMissingEmbeddings(
        provider: any EmbeddingProvider,
        modelKey: String? = nil,
        shouldSendNext: (@Sendable () async -> Bool)? = nil,
        commitPermit: EmbeddingCommitPermit? = nil,
        onProgress: (@Sendable (Int, Int) async -> Void)? = nil
    ) async throws -> Int {
        let resolvedKey = modelKey ?? provider.modelName
        let missing = try await database.entriesMissingEmbedding(forModel: resolvedKey, limit: 1000)
        let total = missing.count
        var done = 0
        for entry in missing {
            if Task.isCancelled { break }
            if let shouldSendNext, !(await shouldSendNext()) { break }
            do {
                let vector = try await provider.embed(text: entry.content)
                guard !vector.isEmpty else { continue }
                if let shouldSendNext, !(await shouldSendNext()) { break }
                let wrote = try await database.upsertVector(
                    entryID: entry.id,
                    model: resolvedKey,
                    vector: vector,
                    commitPermit: commitPermit
                )
                if wrote { done += 1 }
            } catch {
                // 授权失效或网络错误：停止后续发送，避免在撤销后继续出站
                if let shouldSendNext, !(await shouldSendNext()) { break }
                continue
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

    public func embeddingMetaCount(forModelKey key: String) async throws -> Int {
        try await database.countEmbeddingMetaEntries(forModel: key)
    }

    public func clearAllVectors() async throws {
        try await database.clearVectors()
    }

    public func search(query: String, limit: Int = 30) async throws -> [SearchHit] {
        if !indexNeedsRebuild, let hits = try? await database.search(query: query, limit: limit) { return hits }
        return try await rawKeywordSearch(query: query, limit: limit)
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
        if indexNeedsRebuild { return try await rawKeywordSearch(query: trimmed, limit: limit) }
        var queryVec: [Float]? = nil
        if let embeddingProvider {
            queryVec = try? await embeddingProvider.embed(text: trimmed)
        }
        if let hits = try? await database.hybridSearch(
            query: trimmed,
            queryVector: queryVec,
            embeddingModel: embeddingModelKey ?? embeddingProvider?.modelName,
            limit: limit
        ) { return hits }
        return try await rawKeywordSearch(query: trimmed, limit: limit)
    }

    public func recentEntries(limit: Int = 100) async throws -> [RawEntry] {
        if !indexNeedsRebuild, let indexed = try? await database.fetchRecent(limit: limit) { return indexed }
        return Array(try await rawStore.readAll().prefix(max(0, limit)))
    }

    private func rawKeywordSearch(query: String, limit: Int) async throws -> [SearchHit] {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        let entries = try await rawStore.readAll()
        return entries.lazy.filter { entry in
            terms.allSatisfy { entry.content.localizedCaseInsensitiveContains($0) }
        }.prefix(max(0, limit)).map { entry in
            SearchHit(entry: entry, snippet: String(entry.content.prefix(180)))
        }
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
