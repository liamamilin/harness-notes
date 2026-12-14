import Foundation
import SQLite3
import Testing
@testable import HarnessCore

@Test("附件只解析允许目录中的现有文件")
func assetResolverKeepsFilesInsideRoot() throws {
    let layout = try makeTempVaultLayout()
    let other = try makeTempVaultLayout()
    defer {
        try? FileManager.default.removeItem(at: layout.rootURL)
        try? FileManager.default.removeItem(at: other.rootURL)
    }
    let fileManager = FileManager.default
    let local = layout.rawAssetsDirectoryURL.appendingPathComponent("local.png")
    let external = other.rootURL.appendingPathComponent("external.png")
    let alias = layout.rawAssetsDirectoryURL.appendingPathComponent("alias.png")
    try Data([1]).write(to: local)
    try Data([2]).write(to: external)
    try fileManager.createSymbolicLink(at: alias, withDestinationURL: external)

    let store = try AssetStore(layout: layout)
    #expect(store.resolveURL(for: "raw/assets/local.png")?.lastPathComponent == "local.png")
    #expect(store.resolveURL(for: "raw/assets/missing.png") == nil)
    #expect(store.resolveURL(for: external.path) == nil)
    #expect(store.resolveURL(for: "raw/assets/alias.png") == nil)
}

@Test("重复随记保留较新的版本，主索引和全文搜索使用同一版本")
func duplicateRawEntriesKeepNewestVersion() async throws {
    let layout = try makeTempVaultLayout()
    defer { try? FileManager.default.removeItem(at: layout.rootURL) }
    let store = try RawStreamStore(layout: layout)
    let id = UUID()
    let older = RawEntry(id: id, createdAt: Date(timeIntervalSince1970: 1000), content: "superseded")
    let newer = RawEntry(id: id, createdAt: Date(timeIntervalSince1970: 2000), content: "current")
    try await store.append(newer)
    try await store.append(older)

    #expect(try await store.readAll() == [newer])
    #expect(try await store.read(ids: [id]) == [newer])

    let database = try DatabaseManager()
    try await database.index(entry: older)
    try await database.upsertVector(entryID: id, model: "test", vector: [1, 0])
    try await database.rebuildIndex(from: [older, newer])
    #expect(try await database.countEntries() == 1)
    #expect(try await database.search(query: "superseded").isEmpty)
    #expect(try await database.search(query: "current").map(\.entry) == [newer])
    #expect(try await database.entriesMissingEmbedding(forModel: "test") == [newer])
}

@Test("并行创建保留所有笔记，已接受的旧版建议不能再拒绝")
func concurrentAnchorStoresPreserveManifest() async throws {
    let layout = try makeTempVaultLayout()
    defer { try? FileManager.default.removeItem(at: layout.rootURL) }
    let first = try AnchorStore(layout: layout)
    let second = try AnchorStore(layout: layout)
    try await withThrowingTaskGroup(of: Void.self) { group in
        for index in 0..<16 {
            let store = index.isMultiple(of: 2) ? first : second
            group.addTask {
                try await store.createAnchor(title: "Note \(index)", markdown: "# Note \(index)")
            }
        }
        try await group.waitForAll()
    }
    let anchors = try await first.listAnchors()
    #expect(anchors.count == 16)
    let anchor = try #require(anchors.first)
    let accepted = ChangeProposal(targetAnchorID: anchor.id, sourceRawEntryIDs: [], rationale: "",
                                  diffPatch: "", status: .accepted)
    try await first.submitProposal(accepted)
    await #expect(throws: AnchorStoreError.self) {
        try await second.rejectProposal(id: accepted.id)
    }
    #expect(try await first.listProposals().first?.status == .accepted)
}

@Test("长文前缀延展命中，重复字符不会误命中精确缓存")
func completionCacheMatchesLongPrefixExtension() async {
    let cache = InlineCompletionCache()
    let prefix = String(repeating: "a", count: 350)
    await cache.store(completion: "ab", prefix: prefix, suffix: "", styleID: "test", model: "test", memoryEnabled: false)
    #expect(await cache.lookup(prefix: prefix, suffix: "", styleID: "test", model: "test", memoryEnabled: false) == "ab")
    #expect(await cache.lookup(prefix: prefix + "a", suffix: "", styleID: "test", model: "test", memoryEnabled: false) == "b")
    #expect(await cache.lookup(prefix: prefix.dropLast() + "xa", suffix: "", styleID: "test", model: "test", memoryEnabled: false) == nil)
}

@Test("全文搜索的后备查询把百分号和下划线视为字面字符")
func keywordSearchTreatsPunctuationLiterally() async throws {
    let database = try DatabaseManager()
    let ordinary = RawEntry(content: "ordinary text")
    let punctuated = RawEntry(content: "50% and snake_case")
    for entry in [ordinary, punctuated] {
        try await database.index(entry: entry)
    }
    #expect(try await database.search(query: "%").map(\.entry.id) == [punctuated.id])
    #expect(try await database.search(query: "_").map(\.entry.id) == [punctuated.id])
}

@Test("偏好保存保留多行、转义字符和显式空规则")
func policyRoundTripsMultilineAndEmptyRules() {
    let policy = UserPolicy(clusteringRules: [], styleRules: ["第一行\r\n第二行", #"字面 \n 和 "引号""#], reviewCadence: "daily")
    #expect(PolicyStore.parseYAML(PolicyStore.serializeYAML(policy)) == policy)
    #expect(PolicyStore.parseYAML("style_rules:\n").styleRules.isEmpty)
    #expect(PolicyStore.parseYAML("review_cadence: daily").styleRules == UserPolicy().styleRules)
}

@Test("复制富文本保留代码标点并清理无效链接")
func richHTMLKeepsCodeAndLimitsLinkSchemes() {
    let markdown = #"**`a *b* <br>`** [示例](https://example.com/?a=1&b=2) [旧地址](ftp://example.com)"#
    let html = MarkdownInlinePatcher.markdownToRichHTML(markdown)
    #expect(html.contains("<strong><code"))
    #expect(html.contains("a *b* &lt;br&gt;</code></strong>"))
    #expect(html.contains(#"href="https://example.com/?a=1&amp;b=2""#))
    #expect(html.contains("旧地址"))
    #expect(!html.contains("ftp://"))
}

struct MockLLMProvider: LLMProvider {
    let providerName = "Mock"
    let responseChunks: [String]
    var failAfterChunks = false

    func listModels() async throws -> [LLMModelInfo] {
        [LLMModelInfo(name: "mock-model")]
    }

    func checkHealth() async -> Bool { true }

    func streamChat(
        messages: [LLMMessage],
        options: LLMRequestOptions
    ) -> AsyncThrowingStream<String, Error> {
        let chunks = responseChunks
        return AsyncThrowingStream { continuation in
            for chunk in chunks {
                continuation.yield(chunk)
            }
            if failAfterChunks {
                continuation.finish(throwing: URLError(.notConnectedToInternet))
            } else {
                continuation.finish()
            }
        }
    }
}

@Test("离线时间线保留来源编号，调整中断时原视图和偏好历史不变")
func offlineViewSourcesStayAttachedAndFailedSteeringPreservesView() async throws {
    let layout = try makeTempVaultLayout()
    defer { try? FileManager.default.removeItem(at: layout.rootURL) }
    let rawStore = try RawStreamStore(layout: layout)
    let database = try DatabaseManager(databaseURL: layout.databaseFileURL)
    let policy = try PolicyStore(layout: layout)
    let anchors = try AnchorStore(layout: layout)
    let compiler = ViewCompilerActor(database: database, policyStore: policy, anchorStore: anchors)
    let old = RawEntry(createdAt: Date(timeIntervalSince1970: 1000), content: "冰川 第一次观测")
    let recent = RawEntry(createdAt: Date(timeIntervalSince1970: 2000), content: "冰川 第二次观测")
    try await rawStore.append(old)
    try await rawStore.append(recent)
    try await database.rebuildIndex(from: [recent, old])
    let unavailable = MockLLMProvider(responseChunks: ["未完成"], failAfterChunks: true)

    let fallback = try await compiler.compileView(query: "冰川", layoutHint: .timeline, provider: unavailable, model: "test") { _ in }
    #expect(fallback.usedOfflineFallback == true)
    for entry in [old, recent] {
        let index = try #require(fallback.citedRawIDs.firstIndex(of: entry.id))
        #expect(fallback.generatedMarkdown.contains("`[#\(index + 1)]`\n\(entry.content)"))
    }
    #expect(try await anchors.listSavedViews().first?.usedOfflineFallback == true)
    await #expect(throws: URLError.self) {
        try await compiler.steerView(existing: fallback, feedback: "缩写", recalledEntries: [recent, old], provider: unavailable, model: "test") { _ in }
    }
    #expect(try await anchors.listSavedViews().first?.generatedMarkdown == fallback.generatedMarkdown)
    #expect(try await policy.loadSteeringHistory().isEmpty)
}

private func makeTempVaultLayout() throws -> VaultLayout {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("HarnessCoreTests-\(UUID().uuidString)", isDirectory: true)
    let layout = VaultLayout(rootURL: dir)
    try layout.ensureDirectoriesExist()
    return layout
}

@Test("迁移旧 Vault 后用当前目录读写，保留笔记标识与历史")
func relocatedVaultKeepsAnchorReadsAndWritesLocal() async throws {
    let parent = try makeTempVaultLayout().rootURL
    let fm = FileManager.default
    defer { try? fm.removeItem(at: parent) }
    let original = VaultLayout(rootURL: parent.appendingPathComponent("original"))
    let copy = VaultLayout(rootURL: parent.appendingPathComponent("copy"))
    let store = try AnchorStore(layout: original)
    let doc = try await store.createAnchor(title: "测试", markdown: "原始正文", sourceRawEntryID: UUID())
    let legacyEncoder = JSONEncoder()
    legacyEncoder.dateEncodingStrategy = .iso8601
    try legacyEncoder.encode([doc]).write(to: original.anchorsManifestURL)
    try fm.copyItem(at: original.rootURL, to: copy.rootURL)

    let reopened = try AnchorStore(layout: copy)
    let copied = try #require(try await reopened.listAnchors().first)
    #expect(copied.id == doc.id)
    #expect(copied.sourceRawEntryID == doc.sourceRawEntryID)
    #expect(try await reopened.readContent(of: copied) == "原始正文")
    _ = try await reopened.saveUserEdit(anchorID: copied.id, newContent: "仅更新副本")
    #expect(try await store.readContent(of: doc) == "原始正文")
    let manifest = try String(contentsOf: copy.anchorsManifestURL, encoding: .utf8)
    #expect(!manifest.contains("original"))

    try fm.moveItem(at: original.rootURL, to: parent.appendingPathComponent("unavailable"))
    let reloaded = try AnchorStore(layout: copy)
    #expect(try await reloaded.readContent(of: copied) == "仅更新副本")
    let snapshot = try #require(try await reloaded.listSnapshots(anchorID: copied.id).first)
    _ = try await reloaded.restoreSnapshot(anchorID: copied.id, snapshotID: snapshot.id)
    #expect(try await reloaded.readContent(of: copied) == "原始正文")
}

@Test("接受建议后状态文件暂不可写，重启和重试不会重复追加")
func approvalCanBeRecoveredAfterProposalWriteFailure() async throws {
    let layout = try makeTempVaultLayout()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: layout.rootURL) }
    let store = try AnchorStore(layout: layout)
    let anchor = try await store.createAnchor(title: "审阅", markdown: "旧正文")
    let hunk = DiffHunk(proposedText: "新增段落", rationale: "测试")
    let proposed = ChangeProposal(targetAnchorID: anchor.id, sourceRawEntryIDs: [], rationale: "测试", diffPatch: "", hunks: [hunk])
    try await store.submitProposal(proposed)

    let compiled = layout.compiledDirectoryURL.path
    try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: compiled)
    defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: compiled) }
    _ = try await store.acceptHunk(proposalID: proposed.id, hunkID: hunk.id)
    let reopened = try AnchorStore(layout: layout)
    #expect(try await reopened.listProposals().first?.status == .accepted)
    _ = try await reopened.acceptHunk(proposalID: proposed.id, hunkID: hunk.id)
    #expect(try await reopened.readContent(of: anchor).components(separatedBy: "新增段落").count == 2)

    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: compiled)
    #expect(try await reopened.listProposals().first?.status == .accepted)
    #expect(try fm.contentsOfDirectory(atPath: layout.anchorsHistoryDirectoryURL.path).count == 1)
    let snapshot = try #require(try await reopened.listSnapshots(anchorID: anchor.id).first)
    _ = try await reopened.restoreSnapshot(anchorID: anchor.id, snapshotID: snapshot.id)
    #expect(try await reopened.readContent(of: anchor) == "旧正文")
}

@Test("审批在写正文前因快照失败，外部编辑后仍可重试")
func approvalCanBeRetriedAfterSnapshotWriteFailure() async throws {
    let layout = try makeTempVaultLayout()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: layout.rootURL) }
    let store = try AnchorStore(layout: layout)
    let anchor = try await store.createAnchor(title: "待审阅", markdown: "旧正文")
    let hunk = DiffHunk(proposedText: "新增段落", rationale: "测试")
    let proposal = ChangeProposal(targetAnchorID: anchor.id, sourceRawEntryIDs: [], rationale: "测试", diffPatch: "", hunks: [hunk])
    try await store.submitProposal(proposal)

    let snapshot = layout.anchorsHistoryDirectoryURL.appendingPathComponent("\(anchor.id.uuidString).json")
    try fm.createDirectory(at: snapshot, withIntermediateDirectories: true)
    await #expect(throws: CocoaError.self) {
        try await store.acceptHunk(proposalID: proposal.id, hunkID: hunk.id)
    }
    let journal = layout.anchorsHistoryDirectoryURL.appendingPathComponent(".approval-\(proposal.id.uuidString).json")
    #expect(!fm.fileExists(atPath: journal.path))
    #expect(try await store.readContent(of: anchor) == "旧正文")

    try fm.removeItem(at: snapshot)
    try ExternalMarkdownFile.write("外部编辑的正文", to: URL(fileURLWithPath: anchor.filePath))
    let reopened = try AnchorStore(layout: layout)
    let (_, accepted) = try await reopened.acceptHunk(proposalID: proposal.id, hunkID: hunk.id)
    #expect(accepted.status == .accepted)
    #expect(try await reopened.readContent(of: anchor) == "外部编辑的正文\n\n新增段落\n")
}

@Test("已删除的书签分组不会让收藏或子分组写入顶层")
func missingBookmarkFolderRejectsWrites() async throws {
    let layout = try makeTempVaultLayout()
    defer { try? FileManager.default.removeItem(at: layout.rootURL) }
    let store = try BookmarkStore(layout: layout)
    let (folder, _) = try await store.createFolder(name: "保留分组")
    let (deleted, _) = try await store.createFolder(name: "待删除分组")
    let target = BookmarkEntry.Target.anchor(UUID())
    try await store.upsertEntry(title: "原书签", target: target, folderID: folder.id)
    try await store.deleteFolder(id: deleted.id)

    await #expect(throws: BookmarkStoreError.folderNotFound) {
        try await store.upsertEntry(title: "错误移动", target: target, folderID: deleted.id)
    }
    await #expect(throws: BookmarkStoreError.folderNotFound) {
        try await store.createFolder(name: "错误创建", parentID: deleted.id)
    }
    let snapshot = try await store.load()
    #expect(snapshot.folders.map(\.id) == [folder.id])
    #expect(snapshot.entries.map(\.title) == ["原书签"])
    #expect(snapshot.entries.first?.folderID == folder.id)
}

@Test("MCP 和应用分别提交建议时，保留双方所有待审条目")
func separateAnchorStoresPreserveConcurrentSubmissions() async throws {
    let layout = try makeTempVaultLayout()
    defer { try? FileManager.default.removeItem(at: layout.rootURL) }
    let app = try AnchorStore(layout: layout)
    let client = try AnchorStore(layout: layout)
    let doc = try await app.createAnchor(title: "并发", markdown: "正文")
    try await withThrowingTaskGroup(of: Void.self) { group in
        for index in 0..<12 {
            let store = index.isMultiple(of: 2) ? app : client
            group.addTask {
                _ = try await store.submitProposal(ChangeProposal(
                    targetAnchorID: doc.id, sourceRawEntryIDs: [], rationale: "建议 \(index)",
                    diffPatch: "", proposedAddition: "附加正文 \(index)"
                ))
            }
        }
        try await group.waitForAll()
    }
    #expect(try await app.listProposals().count == 12)
    #expect(try await app.readContent(of: doc) == "正文")
}

@Test("RawStreamStore 严格 Append-Only 写入并按月分片读取")
func rawStreamAppendAndRead() async throws {
    let layout = try makeTempVaultLayout()
    defer { try? FileManager.default.removeItem(at: layout.rootURL) }

    let store = try RawStreamStore(layout: layout)
    let e1 = RawEntry(content: "第一条碎片：Event Sourcing 保证原始记录不可变", source: .quickCapture)
    let e2 = RawEntry(content: "第二条摘录：Swift 6 Actor 隔离并发", source: .clipper)

    let fileURL = try await store.append(e1)
    _ = try await store.append(e2)

    #expect(FileManager.default.fileExists(atPath: fileURL.path))
    let all = try await store.readAll()
    #expect(all.count == 2)

    let cited = try await store.read(ids: [e1.id])
    #expect(cited.count == 1)
    #expect(cited.first?.content == e1.content)
}

@Test("随记写入跨存储实例串行追加，旧的截断记录不会遮住后续随记")
func rawStreamAppendSurvivesAnInterruptedLine() async throws {
    let layout = try makeTempVaultLayout()
    defer { try? FileManager.default.removeItem(at: layout.rootURL) }
    let first = try RawStreamStore(layout: layout)
    let second = try RawStreamStore(layout: layout)
    let initial = RawEntry(content: "已有随记")
    let month = try await first.append(initial)
    let handle = try FileHandle(forWritingTo: month)
    try handle.seekToEnd()
    try handle.write(contentsOf: Data([0x7B, 0xE7]))
    try handle.close()
    let originalBytes = try Data(contentsOf: month)

    let added = try await withThrowingTaskGroup(of: UUID.self) { group in
        for number in 0..<12 {
            let writer = number.isMultiple(of: 2) ? first : second
            group.addTask {
                let entry = RawEntry(createdAt: initial.createdAt, content: "追加 \(number)")
                try await writer.append(entry)
                return entry.id
            }
        }
        var ids: Set<UUID> = [initial.id]
        for try await id in group { ids.insert(id) }
        return ids
    }
    #expect(try Data(contentsOf: month).starts(with: originalBytes))
    #expect(Set(try await first.readAll().map(\.id)) == added)
}

@Test("磁盘索引无法打开时，用临时索引重建并检索随记")
func indexOpenFailureUsesTemporaryIndex() async throws {
    let layout = try makeTempVaultLayout()
    defer { try? FileManager.default.removeItem(at: layout.rootURL) }
    try FileManager.default.createDirectory(at: layout.databaseFileURL, withIntermediateDirectories: false)
    let raw = try RawStreamStore(layout: layout)
    let note = RawEntry(content: "磁盘索引故障时保留原文")
    try await raw.append(note)
    let index = try DatabaseManager.openSearchIndex(at: layout.databaseFileURL)
    #expect(index.isTemporary)
    let ingestion = IngestionActor(rawStore: raw, database: index.database)
    try await ingestion.warmIndex()
    #expect(try await ingestion.search(query: "保留原文").first?.entry.id == note.id)
}

@Test("随记完成落盘而索引失败时仍可按原文查找，修复索引后无重复")
func ingestionReturnsSavedEntryWhenIndexingFails() async throws {
    let layout = try makeTempVaultLayout()
    defer { try? FileManager.default.removeItem(at: layout.rootURL) }
    let raw = try RawStreamStore(layout: layout)
    let database = try DatabaseManager(databaseURL: layout.databaseFileURL)
    let ingestion = IngestionActor(rawStore: raw, database: database)
    var connection: OpaquePointer?
    try #require(sqlite3_open(layout.databaseFileURL.path, &connection) == SQLITE_OK)
    defer { sqlite3_close(connection) }
    let failIndex = "CREATE TRIGGER fail_index BEFORE INSERT ON raw_entries BEGIN SELECT RAISE(FAIL, 'test write failure'); END"
    try #require(sqlite3_exec(connection, failIndex, nil, nil, nil) == SQLITE_OK)

    let entry = try await ingestion.ingest(content: "先保存原文，再更新索引")
    #expect(await ingestion.indexNeedsRebuild)
    #expect(try await ingestion.search(query: "保存原文").map(\.entry.id) == [entry.id])
    #expect(try await raw.readAll().map(\.id) == [entry.id])

    try #require(sqlite3_exec(connection, "DROP TRIGGER fail_index", nil, nil, nil) == SQLITE_OK)
    _ = try await ingestion.syncIndexFromRawStream()
    #expect(await !ingestion.indexNeedsRebuild)
    #expect(try await ingestion.search(query: "保存原文").map(\.entry.id) == [entry.id])
}

@Test("IngestionActor 与 GRDB FTS5 支持中英文全文检索与全量重建")
func ingestionAndFTS5Search() async throws {
    let layout = try makeTempVaultLayout()
    defer { try? FileManager.default.removeItem(at: layout.rootURL) }

    let rawStore = try RawStreamStore(layout: layout)
    let db = try DatabaseManager(databaseURL: layout.databaseFileURL)
    let ingestion = IngestionActor(rawStore: rawStore, database: db)

    _ = try await ingestion.ingest(content: "用本地 Ollama 跑轻量级摘要提取 #Ollama #本地化")
    _ = try await ingestion.ingest(content: "锚点区文档锁定后 AI 只能发起 PR Diff 建议 #架构")

    let ollamaHits = try await ingestion.search(query: "Ollama")
    #expect(ollamaHits.count == 1)
    #expect(ollamaHits.first?.entry.metadata["tags"]?.contains("Ollama") == true)

    let cnHits = try await ingestion.search(query: "锚点区")
    #expect(cnHits.count == 1)

    // 模拟删除索引后从 raw/ 全量重建
    let rebuilt = try await ingestion.syncIndexFromRawStream()
    #expect(rebuilt.count == 2)
    let count = try await db.countEntries()
    #expect(count == 2)
}

@Test("AnchorStore 强制拦截后台 Agent 直接覆写锁定文档，仅允许 PR 审批合并")
func anchorZoneLockIsolation() async throws {
    let layout = try makeTempVaultLayout()
    defer { try? FileManager.default.removeItem(at: layout.rootURL) }

    let anchorStore = try AnchorStore(layout: layout)
    let doc = try await anchorStore.createAnchor(
        title: "系统架构原则",
        markdown: "# 系统架构原则\n\n初始内容。",
        isLocked: true
    )

    // 后台 Agent 直接写入必须被拒绝
    do {
        try await anchorStore.agentWrite(anchorID: doc.id, newContent: "恶意覆盖")
        Issue.record("锁定锚点文档不应允许 agentWrite 成功")
    } catch let error as AnchorStoreError {
        if case .anchorLockedForAgentWrite = error {
            // 符合预期
        } else {
            Issue.record("错误类型不匹配：\(error)")
        }
    }

    // 提交 ChangeProposal 并经用户 Accept 合并
    let proposal = ChangeProposal(
        targetAnchorID: doc.id,
        sourceRawEntryIDs: [],
        rationale: "补充本地模型策略",
        diffPatch: "+## 本地模型策略\n+优先使用 Ollama。",
        proposedAddition: "## 本地模型策略\n优先使用 Ollama。"
    )
    _ = try await anchorStore.submitProposal(proposal)
    let (updated, accepted) = try await anchorStore.acceptProposal(id: proposal.id)
    #expect(accepted.status == .accepted)

    let content = try await anchorStore.readContent(of: updated)
    #expect(content.contains("优先使用 Ollama"))
}

@Test("PolicyStore YAML 持久化与 ViewCompilerActor 流式编译及纠偏")
func policyAndViewCompilerFlow() async throws {
    let layout = try makeTempVaultLayout()
    defer { try? FileManager.default.removeItem(at: layout.rootURL) }

    let rawStore = try RawStreamStore(layout: layout)
    let db = try DatabaseManager(databaseURL: layout.databaseFileURL)
    let policyStore = try PolicyStore(layout: layout)
    let anchorStore = try AnchorStore(layout: layout)
    let ingestion = IngestionActor(rawStore: rawStore, database: db)
    let compiler = ViewCompilerActor(database: db, policyStore: policyStore, anchorStore: anchorStore)

    var policy = try await policyStore.loadPolicy()
    policy.styleRules.append("结论先行，每条不超过两句话")
    try await policyStore.savePolicy(policy)
    let reloaded = try await policyStore.loadPolicy()
    #expect(reloaded.styleRules.contains("结论先行，每条不超过两句话"))

    let entry = try await ingestion.ingest(content: "HarnessNotes 的核心是声明式管理而非手动建目录。")
    let mock = MockLLMProvider(responseChunks: ["# 动态视图\n", "- 核心是声明式管理 `[#1]`"])

    let compiled = try await compiler.compileView(
        query: "梳理 HarnessNotes 核心思想",
        layoutHint: .outline,
        provider: mock,
        model: "mock-model"
    ) { _ in }

    #expect(compiled.generatedMarkdown.contains("声明式管理"))
    #expect(compiled.citedRawIDs.contains(entry.id))

    let steerMock = MockLLMProvider(responseChunks: ["# 纠偏后视图\n", "- 拆分为哲学与工程两维度 `[#1]`"])
    let (steered, diff) = try await compiler.steerView(
        existing: compiled,
        feedback: "拆分为哲学与工程两个维度",
        recalledEntries: [entry],
        provider: steerMock,
        model: "mock-model"
    ) { _ in }

    #expect(steered.generatedMarkdown.contains("哲学与工程"))
    #expect(diff.userFeedback == "拆分为哲学与工程两个维度")
    let history = try await policyStore.loadSteeringHistory()
    #expect(history.count == 1)
}

@Test("Nimbalyst 风格行内 DiffHunk 支持逐块替换接受与单独拒绝")
func nimbalystHunkLevelAcceptAndReject() async throws {
    let layout = try makeTempVaultLayout()
    defer { try? FileManager.default.removeItem(at: layout.rootURL) }

    let anchorStore = try AnchorStore(layout: layout)
    let doc = try await anchorStore.createAnchor(
        title: "架构原则",
        markdown: "# 架构原则\n\n旧描述：等待完善。\n\n## 第二节\n保持不变。",
        isLocked: true
    )

    let replaceHunk = DiffHunk(
        originalText: "旧描述：等待完善。",
        proposedText: "新描述：采用 Nimbalyst 行内 Diff 安全阀。",
        rationale: "精确替换旧句子"
    )
    let rejectHunk = DiffHunk(
        originalText: "",
        proposedText: "## 不需要的第三节",
        rationale: "测试被拒绝的新增块"
    )

    let proposal = ChangeProposal(
        targetAnchorID: doc.id,
        sourceRawEntryIDs: [],
        rationale: "双块行内审查测试",
        diffPatch: "",
        hunks: [replaceHunk, rejectHunk]
    )
    _ = try await anchorStore.submitProposal(proposal)

    // 先接受第 1 块替换
    let (updatedDoc, afterAccept) = try await anchorStore.acceptHunk(proposalID: proposal.id, hunkID: replaceHunk.id)
    #expect(afterAccept.status == .pending)
    #expect(afterAccept.pendingHunkCount == 1)

    // 再拒绝第 2 块新增
    let afterReject = try await anchorStore.rejectHunk(proposalID: proposal.id, hunkID: rejectHunk.id)
    #expect(afterReject.status == .accepted)
    #expect(afterReject.pendingHunkCount == 0)

    let finalContent = try await anchorStore.readContent(of: updatedDoc)
    #expect(finalContent.contains("新描述：采用 Nimbalyst 行内 Diff 安全阀。"))
    #expect(!finalContent.contains("旧描述：等待完善。"))
    #expect(!finalContent.contains("不需要的第三节"))
}

@Test("HunkMatcher 多行唯一命中才替换，对不上或重复时拒绝合并")
func hunkMatcherRejectsAmbiguousQuotes() async throws {
    let layout = try makeTempVaultLayout()
    defer { try? FileManager.default.removeItem(at: layout.rootURL) }

    let anchorStore = try AnchorStore(layout: layout)
    let original = "# 标题\n\n第一段保持。\n第二段也保持。\n\n重复句子。\n\n重复句子。"
    let doc = try await anchorStore.createAnchor(title: "匹配测试", markdown: original, isLocked: true)

    #expect(HunkMatcher.placement(originalText: "第一段保持。\n第二段也保持。", in: original) == .replace(startLine: 2))
    #expect(HunkMatcher.placement(originalText: "", in: original) == .append)
    #expect(HunkMatcher.placement(originalText: "不存在的句子", in: original) == .unmatched)
    #expect(HunkMatcher.placement(originalText: "重复句子。", in: original) == .unmatched)

    let missing = DiffHunk(originalText: "不存在的句子", proposedText: "不该出现", rationale: "测拒绝")
    let duplicate = DiffHunk(originalText: "重复句子。", proposedText: "只该改一处", rationale: "测重复")
    let proposal = ChangeProposal(
        targetAnchorID: doc.id,
        sourceRawEntryIDs: [],
        rationale: "拒绝合并",
        diffPatch: "",
        hunks: [missing, duplicate]
    )
    _ = try await anchorStore.submitProposal(proposal)

    do {
        _ = try await anchorStore.acceptHunk(proposalID: proposal.id, hunkID: missing.id)
        Issue.record("对不上的引用不应合并")
    } catch let error as AnchorStoreError {
        if case .hunkOriginalNotUnique = error {
        } else {
            Issue.record("错误类型不匹配：\(error)")
        }
    }

    let multiline = DiffHunk(
        originalText: "第一段保持。\n第二段也保持。",
        proposedText: "两段已合并改写。",
        rationale: "多行替换"
    )
    let replaceProposal = ChangeProposal(
        targetAnchorID: doc.id,
        sourceRawEntryIDs: [],
        rationale: "多行",
        diffPatch: "",
        hunks: [multiline]
    )
    _ = try await anchorStore.submitProposal(replaceProposal)
    _ = try await anchorStore.acceptHunk(proposalID: replaceProposal.id, hunkID: multiline.id)

    let content = try await anchorStore.readContent(of: doc)
    #expect(content.contains("两段已合并改写。"))
    #expect(!content.contains("不该出现"))
    #expect(!content.contains("只该改一处"))
    #expect(content.contains("重复句子。"))
}

@Test("Anchor 重命名、首行标题自动同步、删除清理及动态视图 ID 去重")
func anchorLifecycleAndViewDeduplication() async throws {
    let layout = try makeTempVaultLayout()
    defer { try? FileManager.default.removeItem(at: layout.rootURL) }

    let anchorStore = try AnchorStore(layout: layout)
    let doc = try await anchorStore.createAnchor(
        title: "新锚点 1",
        markdown: "# 新锚点 1\n\n正文内容。",
        isLocked: true
    )

    // 修改首行 `# 标题` 自动同步到元数据
    let synced = try await anchorStore.saveUserEdit(
        anchorID: doc.id,
        newContent: "# 个人知识库设计哲学\n\n正文内容。"
    )
    #expect(synced.title == "个人知识库设计哲学")

    // 显式重命名并同步首行
    let renamed = try await anchorStore.renameAnchor(anchorID: doc.id, newTitle: "Harness 设计宪法")
    #expect(renamed.title == "Harness 设计宪法")
    let updatedMD = try await anchorStore.readContent(of: renamed)
    #expect(updatedMD.hasPrefix("# Harness 设计宪法"))

    // 关联 PR 在删除锚点时一并清理
    let p = ChangeProposal(
        targetAnchorID: doc.id,
        sourceRawEntryIDs: [],
        rationale: "测试",
        diffPatch: "",
        proposedAddition: "新增"
    )
    _ = try await anchorStore.submitProposal(p)
    try await anchorStore.deleteAnchor(anchorID: doc.id)
    #expect(try await anchorStore.listAnchors().isEmpty)
    #expect(try await anchorStore.listProposals().isEmpty)

    // 动态视图指定固定 ID 多次重编不产生重复项
    let db = try DatabaseManager(databaseURL: layout.databaseFileURL)
    let policyStore = try PolicyStore(layout: layout)
    let compiler = ViewCompilerActor(database: db, policyStore: policyStore, anchorStore: anchorStore)
    let fixedID = UUID()
    let mock = MockLLMProvider(responseChunks: ["# 视图 v1"])
    _ = try await compiler.compileView(id: fixedID, query: "测试去重", layoutHint: .outline, provider: mock, model: "mock") { _ in }
    _ = try await compiler.compileView(id: fixedID, query: "测试去重", layoutHint: .timeline, provider: mock, model: "mock") { _ in }
    let views = try await anchorStore.listSavedViews()
    #expect(views.count == 1)
    #expect(views.first?.id == fixedID)
}

@Test("DraftStore 草稿防丢持久化与 AssetStore 附件落盘")
func draftAndAssetPersistence() async throws {
    let layout = try makeTempVaultLayout()
    defer { try? FileManager.default.removeItem(at: layout.rootURL) }

    let draftStore = try DraftStore(layout: layout)
    let d1 = SavedDraft(content: "尚未提交的灵感草稿")
    let empty = SavedDraft(content: "   \n  ")
    try await draftStore.saveDrafts([d1, empty])

    let loaded = try await draftStore.loadDrafts()
    #expect(loaded.count == 1)
    #expect(loaded.first?.content == "尚未提交的灵感草稿")
    try JSONEncoder().encode([d1]).write(to: layout.draftsFileURL, options: .atomic)
    #expect(try await draftStore.loadDrafts() == [d1])

    let assetStore = try AssetStore(layout: layout)
    let sampleBytes = Data([0x89, 0x50, 0x4E, 0x47])
    let relPath = try await assetStore.saveAsset(data: sampleBytes, fileExtension: "png")
    #expect(relPath.hasPrefix("raw/assets/"))
    let absURL = try #require(assetStore.resolveURL(for: relPath))
    #expect(FileManager.default.fileExists(atPath: absURL.path))
}

@Test("BookmarkStore 支持书签分组创建/重命名/排序/删除及文档收藏归类")
func bookmarkFolderAndEntryManagement() async throws {
    let layout = try makeTempVaultLayout()
    defer { try? FileManager.default.removeItem(at: layout.rootURL) }

    let store = try BookmarkStore(layout: layout)
    let (projectFolder, _) = try await store.createFolder(name: "项目")
    let (llmFolder, _) = try await store.createFolder(name: "大模型")

    let anchorID = UUID()
    let afterAdd = try await store.upsertEntry(
        title: "核心架构宪法",
        target: .anchor(anchorID),
        folderID: projectFolder.id
    )
    #expect(afterAdd.folders.count == 2)
    #expect(afterAdd.entries.count == 1)
    #expect(afterAdd.entries.first?.folderID == projectFolder.id)

    // 移动书签到「大模型」分组并重命名分组
    let moved = try await store.upsertEntry(
        title: "架构与模型",
        target: .anchor(anchorID),
        folderID: llmFolder.id
    )
    #expect(moved.entries.count == 1)
    #expect(moved.entries.first?.folderID == llmFolder.id)
    #expect(moved.entries.first?.title == "架构与模型")

    let renamed = try await store.renameFolder(id: llmFolder.id, newName: "AI 研究")
    #expect(renamed.folders.first { $0.id == llmFolder.id }?.name == "AI 研究")

    // 删除分组时把书签安全释放到书签栏顶层
    let afterDelete = try await store.deleteFolder(id: llmFolder.id, keepEntriesAtTopLevel: true)
    #expect(afterDelete.folders.count == 1)
    #expect(afterDelete.entries.count == 1)
    #expect(afterDelete.entries.first?.folderID == nil)
}

struct MockSemanticEmbeddingProvider: EmbeddingProvider {
    let modelName = "mock-embed-v1"

    func embed(text: String) async throws -> [Float] {
        // 模拟概念空间：维 0 = 认知/整理负担，维 1 = 本地模型/隐私，维 2 = 饮食/生活
        var v: [Float] = [0.05, 0.05, 0.05]
        if text.contains("图书管理员") || text.contains("整理") || text.contains("心智") || text.contains("目录") {
            v[0] = 1.0
        }
        if text.contains("Ollama") || text.contains("本地") || text.contains("隐私") || text.contains("模型") {
            v[1] = 1.0
        }
        if text.contains("咖啡") || text.contains("午饭") {
            v[2] = 1.0
        }
        return v
    }
}

@Test("本地向量存储与 Hybrid RRF 检索能在无字面重合时按语义准确召回")
func hybridSemanticSearchAndExternalCacheLayout() async throws {
    let layout = try makeTempVaultLayout()
    defer { try? FileManager.default.removeItem(at: layout.rootURL) }

    // 验证同步友好模式下 SQLite 落在外部缓存目录，不污染 Vault
    let syncLayout = VaultLayout(rootURL: layout.rootURL, useExternalCacheIndex: true)
    #expect(!syncLayout.databaseFileURL.path.hasPrefix(layout.rootURL.path))

    let rawStore = try RawStreamStore(layout: layout)
    let db = try DatabaseManager(databaseURL: layout.databaseFileURL)
    let ingestion = IngestionActor(rawStore: rawStore, database: db)
    let embedder = MockSemanticEmbeddingProvider()

    let e1 = try await ingestion.ingest(content: "传统笔记软件把人变成图书管理员，每天疲于建文件夹。")
    _ = try await ingestion.ingest(content: "下午喝了一杯手冲美式咖啡。")

    let embeddedCount = try await ingestion.backfillMissingEmbeddings(provider: embedder)
    #expect(embeddedCount == 2)

    // 查询“整理心智负担”：与原文“图书管理员”无完全相同词，靠语义向量应排第一！
    let hits = try await ingestion.hybridSearch(
        query: "整理心智负担",
        embeddingProvider: embedder,
        embeddingModelKey: embedder.modelName,
        limit: 5
    )
    #expect(hits.first?.entry.id == e1.id)
    #expect(hits.first?.matchKind == .semantic || hits.first?.matchKind == .hybrid)

    // 验证 AppleNLEmbeddingProvider 离线零配置向量化可用
    let appleEmbedder = AppleNLEmbeddingProvider()
    let vec = try await appleEmbedder.embed(text: "HarnessNotes 个人认知操作系统")
    #expect(!vec.isEmpty)
}

@Test("GardeningActor 完成流沙区聚类、苏格拉底冲突探测、锁定锚点自动 PR 且全量重编不伤原始流与书签")
func gardeningReconciliationAndSafeRebuild() async throws {
    let layout = try makeTempVaultLayout()
    defer { try? FileManager.default.removeItem(at: layout.rootURL) }

    let rawStore = try RawStreamStore(layout: layout)
    let db = try DatabaseManager(databaseURL: layout.databaseFileURL)
    let policyStore = try PolicyStore(layout: layout)
    let anchorStore = try AnchorStore(layout: layout)
    let bookmarkStore = try BookmarkStore(layout: layout)
    let ingestion = IngestionActor(rawStore: rawStore, database: db)
    let gardening = try GardeningActor(
        layout: layout,
        rawStore: rawStore,
        database: db,
        policyStore: policyStore,
        anchorStore: anchorStore
    )

    _ = try await ingestion.ingest(content: "HarnessNotes 必须本地优先，所有核心架构文档都应该锁定保护 #架构")
    _ = try await ingestion.ingest(content: "但有时我也希望在手机上随时翻看这些架构笔记，本地优先和多端便利之间怎么平衡？ #架构 #同步")

    let anchor = try await anchorStore.createAnchor(
        title: "HarnessNotes 架构设计",
        markdown: "# HarnessNotes 架构设计\n\n初始架构草案。",
        isLocked: true
    )
    let (_, _) = try await bookmarkStore.createFolder(name: "核心项目")

    let mockLLM = MockLLMProvider(responseChunks: [
        """
        [{"title":"本地优先与同步权衡","summary":"本地主权与多端便捷访问的张力","entry_indices":[1,2],"keywords":["架构","同步"]}]
        """
    ])

    let report = try await gardening.runReconciliationCycle(
        trigger: "test",
        provider: mockLLM,
        model: "mock-model"
    )
    #expect(report.processedEntryCount == 2)
    #expect(report.topicsGenerated >= 1)
    #expect(report.proposalsGenerated == 1)

    // 锚点原文绝不能被后台园艺直接修改！
    let unchangedAnchorText = try await anchorStore.readContent(of: anchor)
    #expect(unchangedAnchorText == "# HarnessNotes 架构设计\n\n初始架构草案。")

    // 应已生成待审 ChangeProposal
    let proposals = try await anchorStore.listProposals()
    #expect(proposals.count == 1)
    #expect(proposals.first?.pendingHunkCount == 1)

    // 验证一键全量重编 compiled/ 绝不损伤 raw/ 与 policy/bookmarks.json
    let rebuildReport = try await gardening.rebuildCompiledKnowledge(provider: mockLLM, model: "mock-model")
    #expect(rebuildReport.trigger == "rebuild")
    #expect(try await rawStore.readAll().count == 2)
    #expect(try await bookmarkStore.load().folders.count == 1)
}

@Test("Milestone 4：编辑后再接受、原文段落精准替换、版本历史快照回滚与 Markdown 批量导入")
func milestone4HistoryEditAcceptSurgicalReplaceAndImport() async throws {
    let layout = try makeTempVaultLayout()
    defer { try? FileManager.default.removeItem(at: layout.rootURL) }

    let rawStore = try RawStreamStore(layout: layout)
    let db = try DatabaseManager(databaseURL: layout.databaseFileURL)
    let policyStore = try PolicyStore(layout: layout)
    let anchorStore = try AnchorStore(layout: layout)
    let bookmarkStore = try BookmarkStore(layout: layout)
    let ingestion = IngestionActor(rawStore: rawStore, database: db)
    let compiler = ViewCompilerActor(database: db, policyStore: policyStore, anchorStore: anchorStore)

    // 1. 精准段落替换提案
    let doc = try await anchorStore.createAnchor(
        title: "产品原则",
        markdown: "# 产品原则\n\n原始句子：先堆满功能再说。\n\n保留尾段。",
        isLocked: true
    )

    let replaceMock = MockLLMProvider(responseChunks: [
        """
        {"mode":"replace","original_quote":"原始句子：先堆满功能再说。","proposed_text":"核心原则：克制做减法，让写作回归纯粹。","rationale":"更贴合极简理念"}
        """
    ])

    let proposal = try await compiler.proposeAnchorInlineEdit(
        anchor: doc,
        currentMarkdown: try await anchorStore.readContent(of: doc),
        instruction: "把第一句改成极简克制风格",
        provider: replaceMock,
        model: "mock"
    )
    #expect(proposal.hunks.count == 1)
    #expect(proposal.hunks[0].isReplacement == true)
    #expect(proposal.hunks[0].originalText == "原始句子：先堆满功能再说。")

    // 2. 编辑后再接受（Edit & Accept）并验证自动生成 File History 快照
    let (afterEditAccept, _) = try await anchorStore.acceptHunk(
        proposalID: proposal.id,
        hunkID: proposal.hunks[0].id,
        editedProposedText: "核心原则：少即是多，让写作回归纯粹。"
    )
    let updatedText = try await anchorStore.readContent(of: afterEditAccept)
    #expect(updatedText.contains("少即是多"))
    #expect(!updatedText.contains("先堆满功能"))

    let snapshots = try await anchorStore.listSnapshots(anchorID: doc.id)
    #expect(snapshots.count == 1)
    #expect(snapshots[0].content.contains("先堆满功能再说"))

    // 3. 恢复历史快照（无损回滚）
    let (_, restoredContent) = try await anchorStore.restoreSnapshot(anchorID: doc.id, snapshotID: snapshots[0].id)
    #expect(restoredContent.contains("先堆满功能再说"))
    #expect((try await anchorStore.listSnapshots(anchorID: doc.id)).count == 2)

    // 4. Markdown 文件夹批量导入（去除 YAML frontmatter 并自动创建书签分组）
    let importDir = layout.rootURL.appendingPathComponent("external_obsidian_pack", isDirectory: true)
    try FileManager.default.createDirectory(at: importDir, withIntermediateDirectories: true)
    let sampleMD = """
    ---
    tags: [pkm]
    ---
    # 导入测试笔记

    这是从外部迁移过来的正文。
    """
    try sampleMD.write(to: importDir.appendingPathComponent("note1.md"), atomically: true, encoding: .utf8)

    let report = try await MarkdownTransfer.importURLs(
        [importDir],
        mode: .asAnchors,
        ingestion: ingestion,
        anchorStore: anchorStore,
        bookmarkStore: bookmarkStore
    )
    #expect(report.importedCount == 1)
    #expect(report.createdFolderName == "external_obsidian_pack")
    #expect((try await bookmarkStore.load().folders).contains { $0.name == "external_obsidian_pack" })
}

@Test("OpenCodeGoProvider 免费模型识别、优先级排序、会话 ID 规范化与 .env 解析")
func openCodeGoFreeModelDiscoveryAndEnvParsing() throws {
    #expect(OpenCodeGoProvider.isFreeModel("big-pickle"))
    #expect(OpenCodeGoProvider.isFreeModel("minimax-m2.5-free"))
    #expect(OpenCodeGoProvider.isFreeModel("opencode/glm-4.5:free"))
    #expect(!OpenCodeGoProvider.isFreeModel("deepseek-v4.1-flash"))
    #expect(!OpenCodeGoProvider.isFreeModel("bge-m3-free"))
    #expect(!OpenCodeGoProvider.isFreeModel("text-embedding-free"))

    let sorted = OpenCodeGoProvider.sortFreeModels([
        "minimax-vl-free",
        "minimax-m2.5-free",
        "qwen3-free",
        "deepseek-chat-free",
        "big-pickle"
    ])
    #expect(sorted.first == "deepseek-chat-free")
    #expect(sorted.last == "minimax-vl-free")

    #expect(OpenCodeGoProvider.normalizeSessionID("abc-123") == "ses_abc-123")
    #expect(OpenCodeGoProvider.normalizeSessionID("ses_keep_me") == "ses_keep_me")
    #expect(OpenCodeGoProvider.normalizeSessionID(nil).hasPrefix("ses_"))

    // .env 文件解析
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("opencode-env-\(UUID().uuidString).env")
    defer { try? FileManager.default.removeItem(at: tmp) }
    try """
    # comment
    export OPENCODE_API_KEY="sk-test-demo-key"
    """.write(to: tmp, atomically: true, encoding: .utf8)
    #expect(OpenCodeGoKeyResolver.resolve(explicitKey: nil, customEnvFile: tmp.path) != "")

    // 旧版路由 JSON（无 openCodeGoBaseURL 字段）应能向后兼容解码
    let legacyJSON = """
    {"ollamaBaseURL":"http://127.0.0.1:11434","openAIBaseURL":"https://api.openai.com/v1","anthropicBaseURL":"https://api.anthropic.com/v1","geminiBaseURL":"https://generativelanguage.googleapis.com/v1beta","compatibleBaseURL":"https://api.deepseek.com/v1","reasoningRoute":{"provider":"ollama","model":"qwen3.5:9b-mlx"},"fastRoute":{"provider":"ollama","model":"qwen3.5:2b"},"embeddingBackend":"appleOnDevice","ollamaEmbeddingModel":"nomic-embed-text","openAIEmbeddingModel":"text-embedding-3-small","geminiEmbeddingModel":"text-embedding-004"}
    """
    let decoded = try JSONDecoder().decode(ModelRouterConfig.self, from: Data(legacyJSON.utf8))
    #expect(decoded.openCodeGoBaseURL == OpenCodeGoProvider.defaultBaseURL)
    #expect(decoded.reasoningRoute.provider == .ollama)
}

private final class ScriptedMultiTurnLLMProvider: LLMProvider, @unchecked Sendable {
    let providerName = "ScriptedMock"
    private let turns: [String]
    private var cursor = 0
    private(set) var requests: [[LLMMessage]] = []

    init(turns: [String]) {
        self.turns = turns
    }

    func listModels() async throws -> [LLMModelInfo] { [LLMModelInfo(name: "scripted")] }
    func checkHealth() async -> Bool { true }

    func streamChat(messages: [LLMMessage], options: LLMRequestOptions) -> AsyncThrowingStream<String, Error> {
        requests.append(messages)
        let reply = cursor < turns.count ? turns[cursor] : "完成。"
        cursor += 1
        return AsyncThrowingStream { continuation in
            continuation.yield(reply)
            continuation.finish()
        }
    }
}

@Test("AgentHarnessEngine 支持多步工具调用串联、标签剥离与实时轨迹回调")
func agentHarnessMultiStepToolLoop() async throws {
    let rawCalls = """
    <tool_call>{"name": "open_raw_entry", "arguments": {"index": 1, "mode": "promote_to_anchor"}}</tool_call>
    <tool_call>{"name": "bookmark_document", "arguments": {"title": "Language 学习", "folder": "思考与研究"}}</tool_call>
    """
    let parsed = AgentHarnessEngine.parseToolCalls(from: rawCalls)
    #expect(parsed.count == 2)
    #expect(parsed[0].name == "open_raw_entry")
    #expect(parsed[0].int("index") == 1)
    #expect(parsed[0].string("mode") == "promote_to_anchor")
    #expect(parsed[1].name == "bookmark_document")
    #expect(parsed[1].string("folder") == "思考与研究")

    let provider = ScriptedMultiTurnLLMProvider(turns: [
        rawCalls,
        "已将「Language 学习」转为受保护笔记并收藏到「思考与研究」。"
    ])
    let snapshot = HarnessWorkspaceSnapshot(
        activeTabDescription: "纯净写作页",
        recentEntries: [
            HarnessWorkspaceSnapshot.RawSummary(index: 1, id: UUID(), timestamp: "2026-12-05 17:42", snippet: "# Language 学习")
        ],
        bookmarkFolders: ["核心项目", "思考与研究"]
    )

    let engine = AgentHarnessEngine(maxSteps: 4)
    let result = try await engine.runTurn(
        userPrompt: "把刚才写的 Language 学习转成笔记并收藏到思考与研究",
        workspaceSnapshot: snapshot,
        recalledEntries: [],
        conversationHistory: [],
        provider: provider,
        model: "scripted",
        executeTool: { call in
            AgentToolExecutionResult(toolName: call.name, ok: true, summary: "执行成功:\(call.name)", output: "ok")
        }
    )

    #expect(result.toolTraces.count == 2)
    #expect(result.toolTraces[0].toolName == "open_raw_entry")
    #expect(result.toolTraces[1].toolName == "bookmark_document")
    #expect(result.finalAnswer.contains("思考与研究"))
    #expect(!result.finalAnswer.contains("<tool_call>"))
}

@Test("仅对话模式仅传手动引用，忽略工具调用和自动召回")
func agentHarnessManualContextBoundary() async throws {
    let provider = ScriptedMultiTurnLLMProvider(turns: [
        #"<tool_call>{"name":"read_anchor","arguments":{}}</tool_call>"#
    ])
    let snapshot = HarnessWorkspaceSnapshot(
        activeTabDescription: "PRIVATE_PAGE",
        currentDraftPreview: "PRIVATE_DRAFT",
        openTabs: [.init(title: "PRIVATE_TAB", kindLabel: "写作", isActive: true)],
        recentEntries: [.init(index: 1, id: UUID(), timestamp: "now", snippet: "PRIVATE_RECENT")],
        bookmarkFolders: ["PRIVATE_FOLDER"],
        referencedContexts: [("PUBLIC_TITLE", "PUBLIC_REFERENCE")],
        policySummary: "PRIVATE_POLICY"
    )
    let result = try await AgentHarnessEngine().runTurn(
        userPrompt: "PUBLIC_PROMPT",
        workspaceSnapshot: snapshot,
        recalledEntries: [RawEntry(content: "PRIVATE_RECALL")],
        conversationHistory: [.init(role: .user, content: "PUBLIC_HISTORY")],
        provider: provider,
        model: "scripted",
        allowTools: false,
        executeTool: { call in
            Issue.record("Unexpected tool call: \(call.name)")
            return AgentToolExecutionResult(toolName: call.name, ok: false, summary: "", output: "")
        }
    )
    let payload = provider.requests.flatMap { $0 }.map(\.content).joined(separator: "\n")
    #expect(provider.requests.count == 1)
    #expect(payload.contains("PUBLIC_REFERENCE"))
    #expect(payload.contains("PUBLIC_HISTORY"))
    #expect(payload.contains("PUBLIC_PROMPT"))
    #expect(!payload.contains("PRIVATE_"))
    #expect(result.citedEntries.isEmpty)
    #expect(result.toolTraces.isEmpty)
}

@Test("直接修改只由本轮明确命令授权")
func anchorChatEditIntentRequiresExplicitCommand() {
    #expect(AnchorChatEditIntent.recognize("你直接帮我调整修改啊") == .direct)
    #expect(AnchorChatEditIntent.recognize("请直接把第一段改为更清晰的文字") == .direct)
    #expect(AnchorChatEditIntent.recognize("把《语言笔记》直接改写") == .direct)
    #expect(AnchorChatEditIntent.recognize("给这篇笔记生成行内修改建议") == .review)
    #expect(AnchorChatEditIntent.recognize("我取消了保护") == nil)
    #expect(AnchorChatEditIntent.recognize("请不要直接改") == nil)
    #expect(AnchorChatEditIntent.recognize("直接改第一段，不要实际写入") == nil)
    #expect(AnchorChatEditIntent.recognize("直接改可以吗？") == nil)
    #expect(AnchorChatEditIntent.recognize("「直接改」是什么意思？") == nil)
    #expect(AnchorChatEditIntent.recognize("好，那就直接修改《语言笔记》") == .direct)
    #expect(AnchorChatEditIntent.namedTargets(in: "直接修改《语言笔记》，用《语法资料》作参考") == ["语言笔记"])
    #expect(AnchorChatEditIntent.namedTargets(in: "直接修改第一段里有关《语法资料》的例子").isEmpty)
    #expect(AnchorChatEditIntent.namedTargets(in: "直接修改《语言笔记》和《语法资料》") == ["语言笔记", "语法资料"])
}

@Test("AI 直改验证唯一的原文、保护状态与保存前快照")
func directAnchorEditUsesCheckedStorage() async throws {
    let layout = try makeTempVaultLayout()
    defer { try? FileManager.default.removeItem(at: layout.rootURL) }
    let store = try AnchorStore(layout: layout)
    let database = try DatabaseManager(databaseURL: layout.databaseFileURL)
    let compiler = ViewCompilerActor(database: database, policyStore: try PolicyStore(layout: layout), anchorStore: store)
    let original = "# 笔记\n\n要替换的句子。\n\n保留尾段。\n"
    let anchor = try await store.createAnchor(title: "笔记", markdown: original, isLocked: false)
    let updated = try #require(await compiler.prepareDirectAnchorEdit(
        anchor: anchor, currentMarkdown: original, instruction: "直接修改第一句",
        provider: MockLLMProvider(responseChunks: [#"{"mode":"replace","original_quote":"要替换的句子。","proposed_text":"新句子。"}"#]),
        model: "mock"
    ))
    #expect(updated == "# 笔记\n\n新句子。\n\n保留尾段。\n")
    #expect(try await store.readContent(of: anchor) == original)
    _ = try await store.setLocked(anchorID: anchor.id, isLocked: true)
    await #expect(throws: AnchorStoreError.self) {
        try await store.agentWrite(anchorID: anchor.id, newContent: updated, expectedContent: original)
    }
    _ = try await store.setLocked(anchorID: anchor.id, isLocked: false)
    _ = try await store.agentWrite(anchorID: anchor.id, newContent: updated, expectedContent: original)
    #expect(try await store.readContent(of: anchor) == updated)
    #expect(try await store.listSnapshots(anchorID: anchor.id).map(\.content) == [original])
    #expect(try await store.listProposals().isEmpty)
    await #expect(throws: MarkdownWriteConflict.self) {
        try await store.agentWrite(anchorID: anchor.id, newContent: "覆盖", expectedContent: original)
    }
    #expect(try await store.readContent(of: anchor) == updated)
    #expect(HunkMatcher.applying(originalText: "aa", proposedText: "b", paragraphIndex: nil, to: "aaa") == nil)
}

@Test("没有提案执行回执时隐藏模型编造的成功提示")
func unconfirmedNoteEditIsNotReportedAsCompleted() async throws {
    let provider = ScriptedMultiTurnLLMProvider(turns: [
        "修改建议已经生成并打开在审阅页了。"
    ])
    let result = try await AgentHarnessEngine().runTurn(
        userPrompt: "你整理一下大纲", workspaceSnapshot: .init(activeTabDescription: "笔记"),
        recalledEntries: [], conversationHistory: [], provider: provider, model: "scripted",
        executeTool: { call in
            Issue.record("Unexpected tool call: \(call.name)")
            return AgentToolExecutionResult(toolName: call.name, ok: false, summary: "", output: "")
        }
    )
    #expect(result.toolTraces.isEmpty)
    #expect(result.finalAnswer.contains("本轮没有执行"))
    #expect(!result.finalAnswer.contains("已经生成"))
}

@Test("同一速记提交跨存储实例重试只追加一条")
func rawStreamAppendOnceAcrossInstances() async throws {
    let layout = try makeTempVaultLayout()
    defer { try? FileManager.default.removeItem(at: layout.rootURL) }
    let first = try RawStreamStore(layout: layout)
    let second = try RawStreamStore(layout: layout)
    let entry = RawEntry(content: "一条待提交的速记", source: .voice)
    async let firstResult = first.appendOnce(entry)
    async let secondResult = second.appendOnce(entry)
    let (a, b) = try await (firstResult, secondResult)

    #expect(a.id == entry.id)
    #expect(b.id == entry.id)
    let readFromDisk = try await second.readAll()
    #expect(readFromDisk.map(\.id) == [entry.id])
    #expect(readFromDisk.first?.source == .voice)
}

@Test("InlineCompletionEngine 幽灵字清洗、前文去重、逐句切分与补全风格持久化")
func inlineCompletionEngineAndStylePersistence() async throws {
    let layout = try makeTempVaultLayout()
    defer { try? FileManager.default.removeItem(at: layout.rootURL) }

    // 1. PolicyStore 补全风格加载与自定义保存
    let policyStore = try PolicyStore(layout: layout)
    var settings = try await policyStore.loadCompletionSettings()
    #expect(settings.styles.count == 5)
    #expect(settings.activeStyle.id == "cognitive_expand")

    let custom = CompletionStyleProfile(
        id: "tech_blog",
        name: "技术博客",
        summary: "短句+类比",
        systemInstruction: "用工程类比续写一句",
        maxCharacters: 50,
        temperature: 0.3,
        useVaultMemory: true
    )
    settings.styles.append(custom)
    settings.activeStyleID = custom.id
    try await policyStore.saveCompletionSettings(settings)

    let reloaded = try await policyStore.loadCompletionSettings()
    #expect(reloaded.activeStyle.id == "tech_blog")
    #expect(reloaded.styles.count == 6)

    // 2. 前文重叠剥离、引号/引导词清洗与边界多余空格清理
    let sanitized = InlineCompletionEngine.sanitizeCompletion(
        "续写：「每天坚持 15 分钟跟读效果最好，而且能快速培养语感。」",
        prefix: "语言学习的关键是每天坚持 15 分钟",
        maxChars: 40
    )
    #expect(sanitized == "跟读效果最好，而且能快速培养语感。")
    #expect(InlineCompletionEngine.sanitizeCompletion("  and complements.", prefix: "verbs, time ", maxChars: 60) == "and complements.")
    #expect(InlineCompletionEngine.sanitizeCompletion(" , which matters.", prefix: "verbs, time", maxChars: 60) == ", which matters.")

    // 3. ⌘→ 逐句接受切分
    let step1 = InlineCompletionEngine.nextClauseChunk(in: "跟读效果最好，而且能快速培养语感。")
    #expect(step1.accepted == "跟读效果最好，")
    #expect(step1.remaining == "而且能快速培养语感。")

    let step2 = InlineCompletionEngine.nextClauseChunk(in: step1.remaining)
    #expect(step2.accepted == "而且能快速培养语感。")
    #expect(step2.remaining.isEmpty)

    // 4. 完整流式补全调用
    let mock = MockLLMProvider(responseChunks: ["，并且把核心概念记成 [[Studying Language]]。"])
    let engine = InlineCompletionEngine()
    let out = try await engine.complete(
        request: InlineCompletionRequest(
            prefixText: "每天坚持跟读",
            style: custom,
            knownAnchorTitles: ["Studying Language"]
        ),
        provider: mock,
        model: "mock"
    )
    #expect(out == "，并且把核心概念记成 [[Studying Language]]。")
}

@Test("InlineCompletionEngine 中英文语言识别与英文补全提示词")
func inlineCompletionLanguageDetectionAndEnglishPrompt() async throws {
    #expect(InlineCompletionEngine.detectLanguage(of: "Predicates are not equal to verbs, It contain verbs, adress, time") == .english)
    #expect(InlineCompletionEngine.detectLanguage(of: "语言学习的关键是每天坚持跟读") == .chinese)
    // 中文文档里光标位于英文句尾 -> 按英文续写
    #expect(InlineCompletionEngine.detectLanguage(of: "## 笔记\n\nA sentence is a group of words that expresses a complete thought and always") == .english)

    final class CapturingProvider: LLMProvider, @unchecked Sendable {
        let providerName = "Capture"
        nonisolated(unsafe) var lastSystem = ""
        func listModels() async throws -> [LLMModelInfo] { [] }
        func checkHealth() async -> Bool { true }
        func streamChat(messages: [LLMMessage], options: LLMRequestOptions) -> AsyncThrowingStream<String, Error> {
            lastSystem = messages.first?.content ?? ""
            return AsyncThrowingStream { c in
                c.yield(", place and so on.")
                c.finish()
            }
        }
    }
    let provider = CapturingProvider()
    let out = try await InlineCompletionEngine().complete(
        request: InlineCompletionRequest(
            prefixText: "Predicates are not equal to verbs, It contain verbs, adress, time",
            style: CompletionStyleProfile.builtInPresets[0]
        ),
        provider: provider,
        model: "mock"
    )
    #expect(out == ", place and so on.")
    #expect(provider.lastSystem.contains("matching the language before <CURSOR>"))
    #expect(!provider.lastSystem.contains("规则"))
}

@Test("InlineCompletionCache 前缀延展命中、FIM 专用接口分发、词中判断与记忆开关默认关闭")
func inlineCompletionCacheFIMAndMemorySwitch() async throws {
    // 1. 记忆向量检索开关默认关闭且向后兼容旧版 JSON
    #expect(CompletionSettings.default.enableVaultMemorySearch == false)
    let legacyJSON = #"{"isAutoEnabled":true,"debounceMilliseconds":700,"activeStyleID":"concise_continue","styles":[]}"#
    let decoded = try JSONDecoder().decode(CompletionSettings.self, from: Data(legacyJSON.utf8))
    #expect(decoded.enableVaultMemorySearch == false)
    #expect(decoded.debounceMilliseconds == 700)

    // 2. 光标紧后方词中判断
    #expect(InlineCompletionEngine.isWordContinuationScalar("a") == true)
    #expect(InlineCompletionEngine.isWordContinuationScalar("字") == true)
    #expect(InlineCompletionEngine.isWordContinuationScalar("_") == true)
    #expect(InlineCompletionEngine.isWordContinuationScalar(" ") == false)
    #expect(InlineCompletionEngine.isWordContinuationScalar("\n") == false)
    #expect(InlineCompletionEngine.isWordContinuationScalar(",") == false)

    // 3. 缓存精确命中 + 前缀延展命中 + 风格隔离
    let cache = InlineCompletionCache(maxEntries: 8, ttlSeconds: 300)
    await cache.store(
        completion: ", place and so on.",
        prefix: "It contains verbs, time",
        suffix: "",
        styleID: "concise_continue",
        model: "test-model",
        memoryEnabled: false
    )
    let exact = await cache.lookup(
        prefix: "It contains verbs, time",
        suffix: "",
        styleID: "concise_continue",
        model: "test-model",
        memoryEnabled: false
    )
    #expect(exact == ", place and so on.")

    let extended = await cache.lookup(
        prefix: "It contains verbs, time, place",
        suffix: "",
        styleID: "concise_continue",
        model: "test-model",
        memoryEnabled: false
    )
    #expect(extended == " and so on.")

    let wrongStyle = await cache.lookup(
        prefix: "It contains verbs, time",
        suffix: "",
        styleID: "structured_expand",
        model: "test-model",
        memoryEnabled: false
    )
    #expect(wrongStyle == nil)

    // 4. 补全管线默认开启 disableThinking 并透传用户自定义 maxOutputTokens（0 = nil 不限制）
    final class OptionsCapturingProvider: LLMProvider, @unchecked Sendable {
        let providerName = "OptionsCapture"
        nonisolated(unsafe) var lastOptions: LLMRequestOptions?
        func listModels() async throws -> [LLMModelInfo] { [] }
        func checkHealth() async -> Bool { true }
        func streamChat(messages: [LLMMessage], options: LLMRequestOptions) -> AsyncThrowingStream<String, Error> {
            lastOptions = options
            return AsyncThrowingStream { c in
                c.yield(" and expresses a complete thought.")
                c.finish()
            }
        }
    }

    let capture = OptionsCapturingProvider()
    let outUnlimited = try await InlineCompletionEngine().complete(
        request: InlineCompletionRequest(
            prefixText: "A sentence always has a subject",
            style: CompletionStyleProfile.builtInPresets[0],
            maxPromptTokens: 2048,
            maxOutputTokens: 0
        ),
        provider: capture,
        model: "test-model"
    )
    #expect(capture.lastOptions?.disableThinking == true)
    #expect(capture.lastOptions?.maxTokens == nil)
    #expect(outUnlimited == " and expresses a complete thought.")

    _ = try await InlineCompletionEngine().complete(
        request: InlineCompletionRequest(
            prefixText: "A sentence always has a subject",
            style: CompletionStyleProfile.builtInPresets[0],
            maxPromptTokens: 2048,
            maxOutputTokens: 96
        ),
        provider: capture,
        model: "test-model"
    )
    #expect(capture.lastOptions?.maxTokens == 96)

    // 5. 三态触发模式延迟与旧版 isAutoEnabled 兼容
    #expect(CompletionSettings(triggerMode: .auto, debounceMilliseconds: 300).effectiveAutoDelayMilliseconds == 300)
    #expect(CompletionSettings(triggerMode: .pause, pauseMilliseconds: 900).effectiveAutoDelayMilliseconds == 900)
    #expect(CompletionSettings(triggerMode: .manual).effectiveAutoDelayMilliseconds == nil)
}

@Test("BookmarkStore 多级文件夹嵌套、防循环保护、拖拽重排与安全删除提升")
func bookmarkStoreNestedFoldersAndDragReorder() async throws {
    let layout = try makeTempVaultLayout()
    defer { try? FileManager.default.removeItem(at: layout.rootURL) }

    let store = try BookmarkStore(layout: layout)

    // 1. 创建顶层分组与嵌套子分组
    let (lang, _) = try await store.createFolder(name: "语言学习")
    let (projects, _) = try await store.createFolder(name: "核心项目")
    let (grammar, _) = try await store.createFolder(name: "语法", parentID: lang.id)
    let (sentence, _) = try await store.createFolder(name: "句型结构", parentID: grammar.id)

    #expect(grammar.parentID == lang.id)
    #expect(sentence.parentID == grammar.id)

    // 2. 防循环保护：不能把「语言学习」拖入自身的子/孙分组「语法」或「句型结构」
    let afterCycleAttempt = try await store.moveFolder(id: lang.id, toParentID: sentence.id)
    #expect(afterCycleAttempt.folders.first(where: { $0.id == lang.id })?.parentID == nil)

    // 3. 合法嵌套：把「核心项目」拖入「语言学习」再提升回顶层
    let nested = try await store.moveFolder(id: projects.id, toParentID: lang.id)
    #expect(nested.folders.first(where: { $0.id == projects.id })?.parentID == lang.id)

    let promoted = try await store.moveFolder(id: projects.id, toParentID: nil)
    #expect(promoted.folders.first(where: { $0.id == projects.id })?.parentID == nil)

    // 4. 拖拽排序分组：将「核心项目」排到「语言学习」之前
    let reorderedFolders = try await store.reorderFolder(id: projects.id, beforeFolderID: lang.id)
    let topIDs = reorderedFolders.folders.filter { $0.parentID == nil }.map(\.id)
    #expect(topIDs == [projects.id, lang.id])

    // 5. 书签条目拖拽排序与跨组移动
    let a1 = UUID()
    let a2 = UUID()
    _ = try await store.upsertEntry(title: "Sentence", target: .anchor(a1), folderID: grammar.id)
    let withTwo = try await store.upsertEntry(title: "Predicate", target: .anchor(a2), folderID: grammar.id)
    let e1 = try #require(withTwo.entries.first { $0.title == "Sentence" })
    let e2 = try #require(withTwo.entries.first { $0.title == "Predicate" })

    let reorderedEntries = try await store.reorderEntry(id: e2.id, beforeEntryID: e1.id)
    let grammarTitles = reorderedEntries.entries.filter { $0.folderID == grammar.id }.map(\.title)
    #expect(grammarTitles == ["Predicate", "Sentence"])

    // 6. 安全删除中间分组「语法」：子分组「句型结构」与书签应无损提升到父分组「语言学习」
    let afterDelete = try await store.deleteFolder(id: grammar.id, keepEntriesAtTopLevel: true)
    #expect(!afterDelete.folders.contains { $0.id == grammar.id })
    #expect(afterDelete.folders.first(where: { $0.id == sentence.id })?.parentID == lang.id)
    #expect(afterDelete.entries.filter { $0.folderID == lang.id }.count == 2)
}

@Test("MCPServerEngine 完整支持 JSON-RPC 协议、知识检索、随记追加与受保护笔记安全阀提案")
func mcpServerProtocolAndSafetyValve() async throws {
    let layout = try makeTempVaultLayout()
    defer { try? FileManager.default.removeItem(at: layout.rootURL) }

    let anchorStore = try AnchorStore(layout: layout)
    let locked = try await anchorStore.createAnchor(
        title: "MCP 测试笔记",
        markdown: "# MCP 测试笔记\n\n原始受保护正文。",
        isLocked: true
    )

    let server = try MCPServerEngine(layout: layout)

    func call(_ req: [String: Any]) async throws -> [String: Any] {
        let data = try JSONSerialization.data(withJSONObject: req)
        let respData = try #require(await server.handleJSONRPCData(data))
        return try #require(try JSONSerialization.jsonObject(with: respData) as? [String: Any])
    }

    // 1. initialize & tools/list
    let initResp = try await call(["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": [:]])
    let initResult = try #require(initResp["result"] as? [String: Any])
    #expect(initResult["protocolVersion"] as? String == "2024-11-05")

    let listResp = try await call(["jsonrpc": "2.0", "id": 2, "method": "tools/list"])
    let tools = try #require((listResp["result"] as? [String: Any])?["tools"] as? [[String: Any]])
    #expect(tools.count == 6)

    // 2. capture_raw_entry & search_knowledge
    let capResp = try await call([
        "jsonrpc": "2.0",
        "id": 3,
        "method": "tools/call",
        "params": [
            "name": "capture_raw_entry",
            "arguments": ["content": "MCP 协议让外部编码代理可以安全访问本地知识库", "tags": ["MCP", "架构"]]
        ]
    ])
    let capText = (((capResp["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
    #expect(capText.contains("source: mcp"))

    let searchResp = try await call([
        "jsonrpc": "2.0",
        "id": 4,
        "method": "tools/call",
        "params": [
            "name": "search_knowledge",
            "arguments": ["query": "MCP", "limit": 5]
        ]
    ])
    let searchText = (((searchResp["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
    #expect(searchText.contains("MCP 测试笔记"))
    #expect(searchText.contains("安全访问本地知识库"))

    // 3. propose_anchor_edit 严守安全阀：提交提案但绝不覆写锁定笔记原文
    let propResp = try await call([
        "jsonrpc": "2.0",
        "id": 5,
        "method": "tools/call",
        "params": [
            "name": "propose_anchor_edit",
            "arguments": [
                "anchor_id": locked.id.uuidString,
                "original_quote": "原始受保护正文。",
                "proposed_text": "经过外部 Agent 润色的建议正文。",
                "rationale": "表达更清晰"
            ]
        ]
    ])
    let propText = (((propResp["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
    #expect(propText.contains("mode: replace"))
    #expect(try await anchorStore.readContent(of: locked) == "# MCP 测试笔记\n\n原始受保护正文。")
    #expect(try await anchorStore.listProposals().count == 1)

    // 4. resources/list & resources/read
    let resList = try await call(["jsonrpc": "2.0", "id": 6, "method": "resources/list"])
    let resources = try #require((resList["result"] as? [String: Any])?["resources"] as? [[String: Any]])
    #expect(resources.contains { ($0["uri"] as? String) == "harness://policy/constitution" })
    #expect(resources.contains { ($0["uri"] as? String) == "harness://anchors/\(locked.id.uuidString)" })

    let resRead = try await call([
        "jsonrpc": "2.0",
        "id": 7,
        "method": "resources/read",
        "params": ["uri": "harness://anchors/\(locked.id.uuidString)"]
    ])
    let contents = try #require((resRead["result"] as? [String: Any])?["contents"] as? [[String: Any]])
    #expect((contents.first?["text"] as? String)?.contains("原始受保护正文") == true)
}

@Test("MarkdownInlinePatcher：表内多复选框切换、单元格精准编辑、行增删与格式转换")
func markdownInlinePatcherCoreBehavior() {
    let md = """
    # 验收单

    | 编号 | 状态 | 实际现象 |
    | :--- | :--- | :--- |
    | T1-01 | `[ ]通过 [ ]失败 [ ]阻塞` | |
    | T1-02 | `[ ]通过 [x]失败` | 启动稍慢 |
    """

    // 1. 切换 T1-01 状态列第 0 个复选框（通过），绝不误伤第 1/2 个或其他行
    let toggled1 = MarkdownInlinePatcher.toggleTableCellCheckbox(in: md, lineIndex: 4, columnIndex: 1, occurrenceIndex: 0)
    let lines1 = toggled1.components(separatedBy: "\n")
    #expect(lines1[4] == "| T1-01 | `[x]通过 [ ]失败 [ ]阻塞` | |")
    #expect(lines1[5] == "| T1-02 | `[ ]通过 [x]失败` | 启动稍慢 |")

    // 2. 切换 T1-01 状态列第 2 个复选框（阻塞）
    let toggled2 = MarkdownInlinePatcher.toggleTableCellCheckbox(in: toggled1, lineIndex: 4, columnIndex: 1, occurrenceIndex: 2)
    #expect(toggled2.components(separatedBy: "\n")[4] == "| T1-01 | `[x]通过 [ ]失败 [x]阻塞` | |")

    // 3. 精准更新 T1-01 的「实际现象」单元格（含管道符与换行自动安全转义）
    let editedCell = MarkdownInlinePatcher.updateTableCell(
        in: toggled2,
        lineIndex: 4,
        columnIndex: 2,
        newValue: "启动极快\nA | B 均正常"
    )
    #expect(editedCell.components(separatedBy: "\n")[4] == "| T1-01 | `[x]通过 [ ]失败 [x]阻塞` | 启动极快<br>A \\| B 均正常 |")

    // 4. 表行追加与删除
    let appended = MarkdownInlinePatcher.appendTableRow(in: editedCell, afterLineIndex: 5, columnCount: 3)
    #expect(appended.components(separatedBy: "\n").count == 7)
    #expect(appended.components(separatedBy: "\n")[6] == "| | | |")
    let deleted = MarkdownInlinePatcher.deleteLine(in: appended, lineIndex: 6)
    #expect(deleted == editedCell)

    // 5. HTML 粘贴转干净 Markdown
    let html = "<h2>标题</h2><p>包含 <strong>粗体</strong> 与 <a href=\"https://example.com\">链接</a></p><ul><li>条目一</li></ul>"
    let convertedMD = MarkdownInlinePatcher.htmlToMarkdown(html)
    #expect(convertedMD.contains("## 标题"))
    #expect(convertedMD.contains("**粗体**"))
    #expect(convertedMD.contains("[链接](https://example.com)"))
    #expect(convertedMD.contains("- 条目一"))

    // 6. Visual 空文档起写 + 回车插入空行
    #expect(MarkdownInlinePatcher.updateLine(in: "", lineIndex: 0, newLine: "# 标题") == "# 标题")
    let withBlank = MarkdownInlinePatcher.insertLineAfter(in: "# 标题", lineIndex: 0, newLine: "")
    #expect(withBlank == "# 标题\n")
    let withPara = MarkdownInlinePatcher.insertLineAfter(in: "# 标题\n正文", lineIndex: 0, newLine: "新段")
    #expect(withPara == "# 标题\n新段\n正文")

    // 7. Markdown 导出富文本 HTML（含表格边框与加粗）
    let richHTML = MarkdownInlinePatcher.markdownToRichHTML(editedCell)
    #expect(richHTML.contains("<table"))
    #expect(richHTML.contains("T1-01"))
    #expect(richHTML.contains("<br>"))
}

@Test("TextAuthorshipTracker：AI/粘贴区间追踪、人类插字自动拆分归化与外部 diff 标注")
func textAuthorshipTrackerCoreBehavior() {
    var tracker = TextAuthorshipTracker()

    // 1. 人类先打 5 个字 "Hello"，不产生非本人区间
    tracker.recordEdit(location: 0, replacedLength: 0, replacementLength: 5, source: .human)
    #expect(tracker.isEmpty)

    // 2. AI 幽灵字在末尾续写 6 个字 " world"
    tracker.recordEdit(location: 5, replacedLength: 0, replacementLength: 6, source: .ai)
    #expect(tracker.spans == [AuthorshipSpan(location: 5, length: 6, source: .ai)])

    // 3. 人类在 AI 区间中间（offset 8）插入 3 个字 "big"，AI 区间应自动拆成左右两段，新插的字归化为 human
    tracker.recordEdit(location: 8, replacedLength: 0, replacementLength: 3, source: .human)
    #expect(tracker.spans == [
        AuthorshipSpan(location: 5, length: 3, source: .ai),
        AuthorshipSpan(location: 11, length: 3, source: .ai)
    ])

    // 4. 在文末（offset 14）粘贴 4 个字
    tracker.recordEdit(location: 14, replacedLength: 0, replacementLength: 4, source: .pasted)
    #expect(tracker.summary() == (aiChars: 6, pastedChars: 4))

    // 5. 外部 diff（模拟 update_current_draft 追加内容）精准标为 .ai
    let oldText = "第一段文字。"
    let newText = "第一段文字。\n\nAI 续写的第二段。"
    var diffTracker = TextAuthorshipTracker()
    diffTracker.applyDiff(oldText: oldText, newText: newText, source: .ai)
    #expect(diffTracker.spans.count == 1)
    #expect(diffTracker.spans[0].source == .ai)
    #expect(diffTracker.spans[0].location == (oldText as NSString).length)

    // 6. 一键归为本人
    diffTracker.clearAll()
    #expect(diffTracker.isEmpty)
}

@Test("ClipboardClippingFormatter：有 URL 时输出固定形状摘录，纯文本保持原样")
func testClipboardClippingFormatter() {
    var comps = DateComponents()
    comps.year = 2026
    comps.month = 12
    comps.day = 6
    let fixedDate = Calendar(identifier: .gregorian).date(from: comps)!

    // 1. 网页选区 + URL + 标题 -> 固定形状（标题、链接、日期、引用原文）
    let rich = ClipboardClippingFormatter.format(
        text: "第一句摘录。\n第二句摘录。",
        url: "https://example.com/posts/writing",
        title: "关于写作手感",
        date: fixedDate
    )
    #expect(rich?.isStructuredWebClip == true)
    #expect(rich?.markdown == """
    ### 关于写作手感
    链接：[https://example.com/posts/writing](https://example.com/posts/writing)
    日期：2026-12-06

    > 第一句摘录。
    > 第二句摘录。
    """)

    // 2. 只有 URL（无标题、无摘录正文）-> 用域名作标题，不附加空引用块
    let urlOnly = ClipboardClippingFormatter.format(
        text: "https://www.apple.com/macos",
        url: nil,
        title: nil,
        date: fixedDate
    )
    #expect(urlOnly?.isStructuredWebClip == true)
    #expect(urlOnly?.markdown == """
    ### apple.com
    链接：[https://www.apple.com/macos](https://www.apple.com/macos)
    日期：2026-12-06
    """)

    // 3. 纯文本无 URL -> 原样保留
    let plain = ClipboardClippingFormatter.format(
        text: "  今天下午需要复盘产品节奏。 ",
        url: nil,
        title: nil,
        date: fixedDate
    )
    #expect(plain?.isStructuredWebClip == false)
    #expect(plain?.markdown == "今天下午需要复盘产品节奏。")

    // 4. 从 Safari WebArchive plist 中提取页面 URL 与 <title>
    let htmlPayload = "<html><head><title>WebArchive 标题</title></head><body><p>正文</p></body></html>".data(using: .utf8)!
    let archivePlist: [String: Any] = [
        "WebMainResource": [
            "WebResourceURL": "https://safari.example.com/article",
            "WebResourceData": htmlPayload
        ]
    ]
    let archiveData = try! PropertyListSerialization.data(fromPropertyList: archivePlist, format: .binary, options: 0)
    let archiveMeta = ClipboardClippingFormatter.extractMetadataFromWebArchive(archiveData)
    #expect(archiveMeta.url == "https://safari.example.com/article")
    #expect(archiveMeta.title == "WebArchive 标题")

    // 5. 从 HTML 片段中提取 og:url 与 og:title，并正确解码 HTML 实体
    let htmlSnippet = """
    <meta property="og:url" content="https://blog.example.com/notes?a=1&amp;b=2">
    <meta property="og:title" content="Swift &amp; SwiftUI &#39;手感&#x27; &mdash; 指南">
    <p>划选的一段话</p>
    """
    let htmlMeta = ClipboardClippingFormatter.extractMetadataFromHTML(htmlSnippet)
    #expect(htmlMeta.url == "https://blog.example.com/notes?a=1&b=2")
    #expect(htmlMeta.title == "Swift & SwiftUI '手感' — 指南")
}

@Test("WikiLinkParser：识别 [[标题|别名]] 与 [[标题#小节]] 并准确匹配反向链接")
func testWikiLinkParser() {
    #expect(WikiLinkParser.targetTitle(from: "产品节奏") == "产品节奏")
    #expect(WikiLinkParser.targetTitle(from: "产品节奏|今年节奏") == "产品节奏")
    #expect(WikiLinkParser.targetTitle(from: "产品节奏#第三季度") == "产品节奏")
    #expect(WikiLinkParser.targetTitle(from: " 产品节奏 # 第三季度 | Q3 计划 ") == "产品节奏")

    let doc = """
    这里提到 [[产品节奏|今年计划]] 和 [[设计原则#极简]]。
    """
    let targets = WikiLinkParser.extractTargetTitles(in: doc)
    #expect(targets == ["产品节奏", "设计原则"])

    let hitLine = WikiLinkParser.firstMatchingLine(in: doc, targetingTitle: "设计原则")
    #expect(hitLine == "这里提到 [[产品节奏|今年计划]] 和 [[设计原则#极简]]。")
    #expect(WikiLinkParser.firstMatchingLine(in: doc, targetingTitle: "不存在的标题") == nil)
}



