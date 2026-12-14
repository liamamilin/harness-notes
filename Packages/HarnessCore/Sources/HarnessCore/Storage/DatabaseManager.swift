import Accelerate
import Foundation
import GRDB

/// 在 `databaseWillCommit` 暂停，使 COMMIT 完成前仍持有外层授权锁（供反向时序回归）。
private final class VectorPreCommitHoldObserver: TransactionObserver {
    let gate: VectorWriteGate

    init(gate: VectorWriteGate) {
        self.gate = gate
    }

    func observes(eventsOfKind eventKind: DatabaseEventKind) -> Bool {
        switch eventKind.tableName {
        case "entry_vectors", "entry_embeddings_meta": return true
        default: return false
        }
    }

    func databaseDidChange(with event: DatabaseEvent) {}

    func databaseWillCommit() throws {
        gate.waitWhilePaused()
    }

    func databaseDidCommit(_ db: Database) {}

    func databaseDidRollback(_ db: Database) {}
}

/// GRDB + FTS5 + 本地单文件向量索引（Accelerate vDSP SIMD 余弦近邻 + RRF 混合融合）
/// 注意：index.sqlite 是可随时基于 `raw/` 重建的衍生索引，不是唯一真相源。
public actor DatabaseManager {
    private let dbQueue: DatabaseQueue
    /// 测试钩子：进入写队列后、取得授权锁前暂停（模拟排队期间先撤销）。
    nonisolated(unsafe) public var vectorWriteGate: VectorWriteGate?
    /// 测试钩子：显式事务 COMMIT 前暂停（此时仍持有授权锁，撤销需等待）。
    nonisolated(unsafe) public var vectorCommitGate: VectorWriteGate?

    public init(databaseURL: URL) throws {
        var config = Configuration()
        config.foreignKeysEnabled = true
        self.dbQueue = try DatabaseQueue(path: databaseURL.path, configuration: config)
        try Self.runMigrations(on: dbQueue)
    }

    /// 本地索引无法打开时，可用内存索引继续访问原始随记。
    public static func openSearchIndex(at url: URL) throws -> (database: DatabaseManager, isTemporary: Bool) {
        do {
            return (try DatabaseManager(databaseURL: url), false)
        } catch {
            return (try DatabaseManager(inMemory: true), true)
        }
    }

    /// 内存数据库构造器
    public init(inMemory: Bool = true) throws {
        self.dbQueue = try DatabaseQueue()
        try Self.runMigrations(on: dbQueue)
    }

    private static func runMigrations(on dbQueue: DatabaseQueue) throws {
        var migrator = DatabaseMigrator()

        migrator.registerMigration("v1_raw_entries_and_fts5") { db in
            try db.create(table: "raw_entries", ifNotExists: true) { t in
                t.column("id", .text).primaryKey()
                t.column("created_at", .double).notNull().indexed()
                t.column("content", .text).notNull()
                t.column("source", .text).notNull()
                t.column("metadata_json", .text).notNull().defaults(to: "{}")
            }

            try db.create(virtualTable: "raw_entries_fts", ifNotExists: true, using: FTS5()) { t in
                t.tokenizer = .unicode61()
                t.column("entry_id").notIndexed()
                t.column("content")
                t.column("source")
            }

            try db.create(table: "entry_embeddings_meta", ifNotExists: true) { t in
                t.column("entry_id", .text).primaryKey()
                t.column("model", .text).notNull()
                t.column("dimensions", .integer).notNull()
                t.column("updated_at", .double).notNull()
            }
        }

        migrator.registerMigration("v2_local_vector_store") { db in
            try db.create(table: "entry_vectors", ifNotExists: true) { t in
                t.column("entry_id", .text).primaryKey()
                t.column("model", .text).notNull().indexed()
                t.column("dimensions", .integer).notNull()
                t.column("vector_blob", .blob).notNull()
                t.column("l2_norm", .double).notNull()
                t.column("updated_at", .double).notNull()
            }
        }

        try migrator.migrate(dbQueue)
    }

    // MARK: - Raw Entry Indexing

    public func index(entry: RawEntry) throws {
        let metadataJSON = Self.encodeMetadata(entry.metadata)
        try dbQueue.write { db in
            let exists = try Bool.fetchOne(
                db,
                sql: "SELECT EXISTS(SELECT 1 FROM raw_entries WHERE id = ?)",
                arguments: [entry.id.uuidString]
            ) ?? false

            if !exists {
                try db.execute(
                    sql: """
                    INSERT INTO raw_entries (id, created_at, content, source, metadata_json)
                    VALUES (?, ?, ?, ?, ?)
                    """,
                    arguments: [
                        entry.id.uuidString,
                        entry.createdAt.timeIntervalSince1970,
                        entry.content,
                        entry.source.rawValue,
                        metadataJSON
                    ]
                )
                try db.execute(
                    sql: """
                    INSERT INTO raw_entries_fts (entry_id, content, source)
                    VALUES (?, ?, ?)
                    """,
                    arguments: [entry.id.uuidString, entry.content, entry.source.rawValue]
                )
            }
        }
    }

    /// 基于原始流全量同步/重建 FTS5 索引（保留仍有效的向量，避免无谓重算）
    public func rebuildIndex(from entries: [RawEntry]) throws {
        try dbQueue.write { db in
            let embeddedRows = try Row.fetchAll(db, sql: """
                SELECT r.id, r.content
                FROM raw_entries r
                JOIN entry_vectors v ON v.entry_id = r.id
                """)
            let embeddedContent: [String: String] = Dictionary(uniqueKeysWithValues: embeddedRows.map {
                ($0["id"], $0["content"])
            })
            try db.execute(sql: "DELETE FROM raw_entries_fts")
            try db.execute(sql: "DELETE FROM raw_entries")
            for entry in RawStreamStore.uniqueEntries(entries) {
                let id = entry.id.uuidString
                if let oldContent = embeddedContent[id], !oldContent.utf8.elementsEqual(entry.content.utf8) {
                    try db.execute(sql: "DELETE FROM entry_vectors WHERE entry_id = ?", arguments: [id])
                    try db.execute(sql: "DELETE FROM entry_embeddings_meta WHERE entry_id = ?", arguments: [id])
                }
                let metadataJSON = Self.encodeMetadata(entry.metadata)
                try db.execute(
                    sql: """
                    INSERT INTO raw_entries (id, created_at, content, source, metadata_json)
                    VALUES (?, ?, ?, ?, ?)
                    """,
                    arguments: [
                        id,
                        entry.createdAt.timeIntervalSince1970,
                        entry.content,
                        entry.source.rawValue,
                        metadataJSON
                    ]
                )
                try db.execute(
                    sql: """
                    INSERT INTO raw_entries_fts (entry_id, content, source)
                    VALUES (?, ?, ?)
                    """,
                    arguments: [id, entry.content, entry.source.rawValue]
                )
            }
        }
    }

    // MARK: - Vector Storage (Single-File SQLite + Accelerate vDSP)

    /// 写入两张向量表。先 `writeWithoutTransaction` 进入写队列（锁外等待），再在
    /// `commitPermit.perform` 内开显式事务：两表 SQL 与 COMMIT 均在授权锁释放前完成。
    /// 无提交许可的本机写入使用同一事务形态。返回是否实际落库。
    @discardableResult
    public func upsertVector(
        entryID: UUID,
        model: String,
        vector: [Float],
        commitPermit: EmbeddingCommitPermit? = nil
    ) throws -> Bool {
        guard !vector.isEmpty else { return false }
        let norm = Self.l2Norm(vector)
        guard norm > 0 else { return false }
        let blob = Self.packFloats(vector)
        let now = Date().timeIntervalSince1970
        let queueGate = vectorWriteGate
        let commitGate = vectorCommitGate
        let entryKey = entryID.uuidString
        let dimensions = vector.count

        return try dbQueue.writeWithoutTransaction { db in
            // 已进入写队列；队列等待在授权锁外。
            queueGate?.waitWhilePaused()

            // COMMIT 前可暂停；暂停时仍处于 perform 持锁区间。
            let preCommitObserver = commitGate.map { VectorPreCommitHoldObserver(gate: $0) }
            if let preCommitObserver {
                db.add(transactionObserver: preCommitObserver, extent: .nextTransaction)
            }

            let runExplicitTransaction: () throws -> Void = {
                try db.inTransaction {
                    try db.execute(
                        sql: """
                        INSERT OR REPLACE INTO entry_vectors (entry_id, model, dimensions, vector_blob, l2_norm, updated_at)
                        VALUES (?, ?, ?, ?, ?, ?)
                        """,
                        arguments: [entryKey, model, dimensions, blob, norm, now]
                    )
                    try db.execute(
                        sql: """
                        INSERT OR REPLACE INTO entry_embeddings_meta (entry_id, model, dimensions, updated_at)
                        VALUES (?, ?, ?, ?)
                        """,
                        arguments: [entryKey, model, dimensions, now]
                    )
                    return .commit
                }
            }

            if let commitPermit {
                // 授权锁覆盖：核对 + 两表 SQL + COMMIT
                return try commitPermit.perform(runExplicitTransaction)
            }
            try runExplicitTransaction()
            return true
        }
    }

    public func clearVectors() throws {
        try dbQueue.write { db in
            try db.execute(sql: "DELETE FROM entry_vectors")
            try db.execute(sql: "DELETE FROM entry_embeddings_meta")
        }
    }

    /// 查出当前尚未被指定模型向量化的原始记录（换模型时自动全量重算）
    public func entriesMissingEmbedding(forModel model: String, limit: Int = 200) throws -> [RawEntry] {
        try dbQueue.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                SELECT r.id, r.created_at, r.content, r.source, r.metadata_json
                FROM raw_entries r
                LEFT JOIN entry_vectors v ON v.entry_id = r.id AND v.model = ?
                WHERE v.entry_id IS NULL
                ORDER BY r.created_at DESC
                LIMIT ?
                """,
                arguments: [model, limit]
            )
            return rows.compactMap(Self.decodeRow)
        }
    }

    public func countEmbeddedEntries(forModel model: String) throws -> Int {
        try dbQueue.read { db in
            try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM entry_vectors WHERE model = ?",
                arguments: [model]
            ) ?? 0
        }
    }

    public func countEmbeddingMetaEntries(forModel model: String) throws -> Int {
        try dbQueue.read { db in
            try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM entry_embeddings_meta WHERE model = ?",
                arguments: [model]
            ) ?? 0
        }
    }

    /// 纯本地语义向量近邻检索（Accelerate vDSP_dotpr SIMD 加速，万级条目亚毫秒响应）
    public func semanticSearch(
        queryVector: [Float],
        model: String,
        limit: Int = 20,
        minSimilarity: Double = 0.18
    ) throws -> [SearchHit] {
        let qNorm = Self.l2Norm(queryVector)
        guard !queryVector.isEmpty, qNorm > 0 else { return [] }
        let dims = queryVector.count

        return try dbQueue.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                SELECT r.id, r.created_at, r.content, r.source, r.metadata_json,
                       v.vector_blob, v.l2_norm
                FROM entry_vectors v
                JOIN raw_entries r ON r.id = v.entry_id
                WHERE v.model = ? AND v.dimensions = ?
                """,
                arguments: [model, dims]
            )

            var scored: [(RawEntry, Double)] = []
            scored.reserveCapacity(rows.count)

            for row in rows {
                guard let entry = Self.decodeRow(row),
                      let blob: Data = row["vector_blob"],
                      let norm: Double = row["l2_norm"],
                      norm > 0 else {
                    continue
                }
                let sim = Self.cosineSimilarity(query: queryVector, queryNorm: qNorm, blob: blob, blobNorm: norm)
                if sim >= minSimilarity {
                    scored.append((entry, sim))
                }
            }

            scored.sort { $0.1 > $1.1 }
            return scored.prefix(limit).map { entry, sim in
                SearchHit(entry: entry, snippet: entry.content, score: sim, matchKind: .semantic)
            }
        }
    }

    // MARK: - Keyword & Hybrid RRF Search

    /// 关键词全文检索（FTS5 优先 + 中文子串 LIKE 自动回退）
    public func search(query: String, limit: Int = 25) throws -> [SearchHit] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return try fetchRecent(limit: limit).map {
                SearchHit(entry: $0, snippet: $0.content, score: 0, matchKind: .keyword)
            }
        }

        let tokens = trimmed
            .components(separatedBy: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
            .filter { !$0.isEmpty }

        return try dbQueue.read { db in
            var hits: [SearchHit] = []
            var seenIDs = Set<UUID>()

            if !tokens.isEmpty {
                let ftsQuery = tokens.map { "\"\($0.replacingOccurrences(of: "\"", with: ""))\"*" }.joined(separator: " OR ")
                let sql = """
                SELECT r.id, r.created_at, r.content, r.source, r.metadata_json,
                       snippet(raw_entries_fts, 1, '【', '】', '…', 24) AS snip,
                       bm25(raw_entries_fts) AS rank
                FROM raw_entries_fts
                JOIN raw_entries r ON r.id = raw_entries_fts.entry_id
                WHERE raw_entries_fts MATCH ?
                ORDER BY rank ASC, r.created_at DESC
                LIMIT ?
                """
                if let rows = try? Row.fetchAll(db, sql: sql, arguments: [ftsQuery, limit]) {
                    for row in rows {
                        if let entry = Self.decodeRow(row), seenIDs.insert(entry.id).inserted {
                            let snippet: String = row["snip"] ?? entry.content
                            let score: Double = row["rank"] ?? 0
                            hits.append(SearchHit(entry: entry, snippet: snippet, score: score, matchKind: .keyword))
                        }
                    }
                }
            }

            if hits.count < limit {
                let likeTerms = tokens.isEmpty ? [trimmed] : tokens
                let conditions = likeTerms.map { _ in "content LIKE ? ESCAPE '!'" }.joined(separator: " OR ")
                let args: [any DatabaseValueConvertible] = likeTerms.map { term in
                    let escaped = term
                        .replacingOccurrences(of: "!", with: "!!")
                        .replacingOccurrences(of: "%", with: "!%")
                        .replacingOccurrences(of: "_", with: "!_")
                    return "%\(escaped)%"
                } + [limit]
                let sql = """
                SELECT id, created_at, content, source, metadata_json
                FROM raw_entries
                WHERE \(conditions)
                ORDER BY created_at DESC
                LIMIT ?
                """
                let rows = try Row.fetchAll(db, sql: sql, arguments: StatementArguments(args))
                for row in rows {
                    if let entry = Self.decodeRow(row), seenIDs.insert(entry.id).inserted {
                        hits.append(SearchHit(entry: entry, snippet: entry.content, score: 1.0, matchKind: .keyword))
                        if hits.count >= limit { break }
                    }
                }
            }

            return hits
        }
    }

    /// 混合检索：FTS5 关键词召回 + 本地向量语义召回，使用 RRF（Reciprocal Rank Fusion）融合排序
    public func hybridSearch(
        query: String,
        queryVector: [Float]?,
        embeddingModel: String?,
        limit: Int = 25
    ) throws -> [SearchHit] {
        let keywordHits = try search(query: query, limit: limit * 2)

        guard let queryVector, !queryVector.isEmpty, let embeddingModel else {
            return Array(keywordHits.prefix(limit))
        }

        let semanticHits = try semanticSearch(
            queryVector: queryVector,
            model: embeddingModel,
            limit: limit * 2
        )

        if semanticHits.isEmpty {
            return Array(keywordHits.prefix(limit))
        }

        let rrfK = 60.0
        var scoresByID: [UUID: Double] = [:]
        var entryByID: [UUID: RawEntry] = [:]
        var snippetByID: [UUID: String] = [:]
        var inKeyword = Set<UUID>()
        var inSemantic = Set<UUID>()

        for (rank, hit) in keywordHits.enumerated() {
            let id = hit.entry.id
            scoresByID[id, default: 0] += 1.0 / (rrfK + Double(rank + 1))
            entryByID[id] = hit.entry
            snippetByID[id] = hit.snippet
            inKeyword.insert(id)
        }

        for (rank, hit) in semanticHits.enumerated() {
            let id = hit.entry.id
            // 给予语义召回略高权重（1.15），强化“按意思找笔记”的体验
            scoresByID[id, default: 0] += 1.15 / (rrfK + Double(rank + 1))
            entryByID[id] = hit.entry
            if snippetByID[id] == nil {
                snippetByID[id] = hit.snippet
            }
            inSemantic.insert(id)
        }

        let merged = scoresByID.sorted { lhs, rhs in
            if lhs.value == rhs.value {
                let d1 = entryByID[lhs.key]?.createdAt ?? .distantPast
                let d2 = entryByID[rhs.key]?.createdAt ?? .distantPast
                return d1 > d2
            }
            return lhs.value > rhs.value
        }

        return merged.prefix(limit).compactMap { id, score in
            guard let entry = entryByID[id] else { return nil }
            let kind: SearchMatchKind
            if inKeyword.contains(id) && inSemantic.contains(id) {
                kind = .hybrid
            } else if inSemantic.contains(id) {
                kind = .semantic
            } else {
                kind = .keyword
            }
            return SearchHit(
                entry: entry,
                snippet: snippetByID[id] ?? entry.content,
                score: score,
                matchKind: kind
            )
        }
    }

    public func fetchRecent(limit: Int = 50) throws -> [RawEntry] {
        try dbQueue.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                SELECT id, created_at, content, source, metadata_json
                FROM raw_entries
                ORDER BY created_at DESC
                LIMIT ?
                """,
                arguments: [limit]
            )
            return rows.compactMap(Self.decodeRow)
        }
    }

    public func countEntries() throws -> Int {
        try dbQueue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM raw_entries") ?? 0
        }
    }

    // MARK: - Vector Math Helpers (Accelerate vDSP)

    private static func packFloats(_ floats: [Float]) -> Data {
        floats.withUnsafeBufferPointer { buffer in
            Data(buffer: buffer)
        }
    }

    private static func l2Norm(_ vector: [Float]) -> Double {
        var sumSq: Float = 0
        vDSP_svesq(vector, 1, &sumSq, vDSP_Length(vector.count))
        return sqrt(Double(sumSq))
    }

    private static func cosineSimilarity(
        query: [Float],
        queryNorm: Double,
        blob: Data,
        blobNorm: Double
    ) -> Double {
        let count = query.count
        guard blob.count == count * MemoryLayout<Float>.size else { return 0 }
        var dot: Float = 0
        blob.withUnsafeBytes { rawBuf in
            let ptr = rawBuf.bindMemory(to: Float.self)
            if let base = ptr.baseAddress {
                vDSP_dotpr(query, 1, base, 1, &dot, vDSP_Length(count))
            }
        }
        return Double(dot) / (queryNorm * blobNorm)
    }

    // MARK: - Row Helpers

    private static func encodeMetadata(_ metadata: [String: String]) -> String {
        guard !metadata.isEmpty,
              let data = try? JSONEncoder().encode(metadata),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }

    private static func decodeRow(_ row: Row) -> RawEntry? {
        guard let idStr: String = row["id"],
              let id = UUID(uuidString: idStr),
              let timestamp: Double = row["created_at"],
              let content: String = row["content"],
              let sourceRaw: String = row["source"] else {
            return nil
        }
        let source = EntrySource(rawValue: sourceRaw) ?? .quickCapture
        let metadataJSON: String = row["metadata_json"] ?? "{}"
        let metadata = (try? JSONDecoder().decode([String: String].self, from: Data(metadataJSON.utf8))) ?? [:]
        return RawEntry(
            id: id,
            createdAt: Date(timeIntervalSince1970: timestamp),
            content: content,
            source: source,
            metadata: metadata
        )
    }
}
