import Foundation
import Testing
@testable import HarnessCore

private func makeTempVaultLayout() throws -> VaultLayout {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("HarnessNotes-reg-\(UUID().uuidString)", isDirectory: true)
    let layout = VaultLayout(rootURL: root)
    try layout.ensureDirectoriesExist()
    return layout
}

private func seedEntries(_ ingestion: IngestionActor, count: Int) async throws {
    for i in 1...count {
        _ = try await ingestion.ingest(content: "历史随记正文 item-\(i)-unique")
    }
}

private final class PendingPublishBox: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [(UInt64, CloudEmbeddingConsent?, String, ModelRouterConfig)] = []
    var count: Int { lock.lock(); defer { lock.unlock() }; return items.count }
    func append(_ item: (UInt64, CloudEmbeddingConsent?, String, ModelRouterConfig)) {
        lock.lock(); defer { lock.unlock() }
        items.append(item)
    }
}

private final class SeqBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: UInt64 = 0
    func next() -> UInt64 {
        lock.lock(); defer { lock.unlock() }
        value &+= 1
        return value
    }
}

private final class FlagBox: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    var value: Bool { lock.lock(); defer { lock.unlock() }; return flag }
    func set() { lock.lock(); flag = true; lock.unlock() }
}

// MARK: - 1. 向量任务绑定：旧远程 Provider 必须停在 1

@Test("发完第一条后撤销/切本机/换Vault/换远程地址，旧 Provider 调用数均停在 1")
func embeddingTaskBindingStopsOldRemoteProviderAtOne() async throws {
    let layout = try makeTempVaultLayout()
    defer { try? FileManager.default.removeItem(at: layout.rootURL) }
    let rawStore = try RawStreamStore(layout: layout)
    let db = try DatabaseManager(databaseURL: layout.databaseFileURL)
    let ingestion = IngestionActor(rawStore: rawStore, database: db)
    try await seedEntries(ingestion, count: 5)

    var remoteAMut = ModelRouterConfig()
    remoteAMut.embeddingBackend = .openAI
    remoteAMut.openAIBaseURL = "https://api.openai.com/v1"
    remoteAMut.openAIEmbeddingModel = "text-embedding-3-small"
    let remoteA = remoteAMut
    let vaultPath = layout.rootURL.path
    let consentA = CloudEmbeddingConsent(
        destinationFingerprint: CloudEmbeddingSendGate.destination(for: remoteA).fingerprint,
        vaultPath: vaultPath,
        allowQueryEmbed: false,
        allowNewEntryIndexing: true,
        allowHistoryBackfill: true
    )

    // 路径大小写保留：/v1/Embeddings vs /v1/embeddings 必须视为不同目的地
    var casePath = remoteA
    casePath.openAIBaseURL = "https://api.openai.com/v1/Embeddings"
    #expect(
        CloudEmbeddingSendGate.destination(for: remoteA).fingerprint
            != CloudEmbeddingSendGate.destination(for: casePath).fingerprint
    )

    enum Invalidate: String, CaseIterable {
        case revoke
        case switchLocal
        case switchVault
        case authorizeOtherRemote
    }

    for mode in Invalidate.allCases {
        try await ingestion.clearAllVectors()
        let recorder = RecordingEmbeddingProvider(modelName: remoteA.activeEmbeddingModelKey)
        let authority = LiveEmbeddingSendAuthority()
        authority.publish(consent: consentA, vaultPath: vaultPath, config: remoteA)
        guard let binding = authority.beginTask(kind: .historyBackfill) else {
            Issue.record("未能开始补建任务 mode=\(mode.rawValue)")
            continue
        }
        // 与 App prepareEmbeddingSend + backfillEmbeddingsSilently 相同的绑定入口
        let gated = GatedEmbeddingProvider(inner: recorder, binding: binding, authority: authority)
        let finished = try await ingestion.backfillMissingEmbeddings(
            provider: gated,
            modelKey: remoteA.activeEmbeddingModelKey,
            shouldSendNext: { authority.allows(binding) },
            onProgress: { done, _ in
                guard done == 1 else { return }
                switch mode {
                case .revoke:
                    // 应用撤销入口：同步失效
                    _ = CloudEmbeddingConsentControl.revoke(authority: authority, seq: authority.lastSeq &+ 1)
                case .switchLocal:
                    var local = remoteA
                    local.embeddingBackend = .appleOnDevice
                    authority.publish(consent: nil, vaultPath: vaultPath, config: local)
                case .switchVault:
                    authority.publish(
                        consent: consentA,
                        vaultPath: vaultPath + "-other",
                        config: remoteA
                    )
                case .authorizeOtherRemote:
                    var other = remoteA
                    other.openAIBaseURL = "https://example.invalid/v1"
                    let consentB = CloudEmbeddingConsent(
                        destinationFingerprint: CloudEmbeddingSendGate.destination(for: other).fingerprint,
                        vaultPath: vaultPath,
                        allowHistoryBackfill: true
                    )
                    authority.publish(consent: consentB, vaultPath: vaultPath, config: other)
                }
            }
        )
        #expect(finished == 1, "mode=\(mode.rawValue)")
        #expect(await recorder.requestCount == 1, "mode=\(mode.rawValue)")
        // 旧绑定在失效后不可再发送；新本机免授权 / 新远程授权也不能放行该 binding
        #expect(authority.allows(binding) == false, "mode=\(mode.rawValue)")
    }
}

@Test("本机免授权与新远程授权都不能放行旧远程绑定")
func newLocalOrOtherRemoteAuthCannotResumeOldBinding() async throws {
    let authority = LiveEmbeddingSendAuthority()
    var remote = ModelRouterConfig()
    remote.embeddingBackend = .openAI
    remote.openAIBaseURL = "https://api.openai.com/v1"
    let vault = "/tmp/vault-a"
    let consent = CloudEmbeddingConsent(
        destinationFingerprint: CloudEmbeddingSendGate.destination(for: remote).fingerprint,
        vaultPath: vault,
        allowHistoryBackfill: true
    )
    authority.publish(consent: consent, vaultPath: vault, config: remote)
    let binding = try #require(authority.beginTask(kind: .historyBackfill))

    var local = remote
    local.embeddingBackend = .appleOnDevice
    authority.publish(consent: nil, vaultPath: vault, config: local)
    #expect(!CloudEmbeddingSendGate.requiresExplicitConsent(config: local))
    #expect(!authority.allows(binding))

    authority.publish(consent: consent, vaultPath: vault, config: remote)
    let binding2 = try #require(authority.beginTask(kind: .historyBackfill))
    var other = remote
    other.openAIBaseURL = "https://other.example/v1"
    let otherConsent = CloudEmbeddingConsent(
        destinationFingerprint: CloudEmbeddingSendGate.destination(for: other).fingerprint,
        vaultPath: vault,
        allowHistoryBackfill: true
    )
    authority.publish(consent: otherConsent, vaultPath: vault, config: other)
    #expect(authority.allows(binding2) == false)
}

@Test("应用撤销入口同步失效：暂停后台发布后调用数仍为 1；再授权仅新任务可发送")
func appRevokeEntrySyncInvalidatesEvenWhenPublishPaused() async throws {
    let layout = try makeTempVaultLayout()
    defer { try? FileManager.default.removeItem(at: layout.rootURL) }
    let rawStore = try RawStreamStore(layout: layout)
    let db = try DatabaseManager(databaseURL: layout.databaseFileURL)
    let ingestion = IngestionActor(rawStore: rawStore, database: db)
    try await seedEntries(ingestion, count: 4)

    var remoteMut = ModelRouterConfig()
    remoteMut.embeddingBackend = .openAI
    remoteMut.openAIBaseURL = "https://api.openai.com/v1"
    remoteMut.openAIEmbeddingModel = "text-embedding-3-small"
    let remote = remoteMut
    let vaultPath = layout.rootURL.path
    let consent = CloudEmbeddingConsent(
        destinationFingerprint: CloudEmbeddingSendGate.destination(for: remote).fingerprint,
        vaultPath: vaultPath,
        allowHistoryBackfill: true
    )

    let authority = LiveEmbeddingSendAuthority()
    let seqBox = SeqBox()

    // 模拟 App 授权
    _ = CloudEmbeddingConsentControl.authorize(
        authority: authority,
        seq: seqBox.next(),
        consent: consent,
        vaultPath: vaultPath,
        config: remote
    )
    let oldBinding = try #require(authority.beginTask(kind: .historyBackfill))
    let recorder = RecordingEmbeddingProvider(modelName: remote.activeEmbeddingModelKey)
    let gated = GatedEmbeddingProvider(inner: recorder, binding: oldBinding, authority: authority)

    // 暂停「后台状态发布」队列（对应 AppState.embeddingAuthorityPublishSuspended）
    let pendingBox = PendingPublishBox()
    let publishSuspended = true

    /// 与 AppState.revokeCloudEmbeddingConsent 相同顺序
    let appRevoke: @Sendable () -> Int = {
        let seq = seqBox.next()
        _ = CloudEmbeddingConsentControl.revoke(authority: authority, seq: seq)
        // 后台 sync 入队但不发布
        let syncSeq = seqBox.next()
        if publishSuspended {
            pendingBox.append((syncSeq, nil, vaultPath, remote))
        }
        return pendingBox.count
    }

    let finished = try await ingestion.backfillMissingEmbeddings(
        provider: gated,
        modelKey: remote.activeEmbeddingModelKey,
        shouldSendNext: { authority.allows(oldBinding) },
        onProgress: { done, _ in
            guard done == 1 else { return }
            let pendingCount = appRevoke()
            // 撤销已返回；后台 pending 尚未 flush
            #expect(pendingCount > 0)
        }
    )
    #expect(finished == 1)
    #expect(await recorder.requestCount == 1)
    #expect(!authority.allows(oldBinding))
    #expect(pendingBox.count > 0)

    // 迟到的旧更新不得恢复已撤销授权
    #expect(
        authority.publish(
            seq: 1,
            consent: consent,
            vaultPath: vaultPath,
            config: remote
        ) == false
    )
    #expect(authority.beginTask(kind: .historyBackfill) == nil)

    // 重新授权后仅新任务可发送；旧任务仍失效
    _ = CloudEmbeddingConsentControl.authorize(
        authority: authority,
        seq: seqBox.next(),
        consent: consent,
        vaultPath: vaultPath,
        config: remote
    )
    #expect(!authority.allows(oldBinding))
    let newBinding = try #require(authority.beginTask(kind: .historyBackfill))
    #expect(authority.allows(newBinding))
    let gatedNew = GatedEmbeddingProvider(inner: recorder, binding: newBinding, authority: authority)
    _ = try await gatedNew.embed(text: "合成文本-重新授权后")
    #expect(await recorder.requestCount == 2)

    // 迟到撤销不得盖住已授予的新授权
    #expect(CloudEmbeddingConsentControl.revoke(authority: authority, seq: 2) == false)
    #expect(authority.allows(newBinding))
}

// MARK: - 2. Markdown 导入：同名、围栏、锚点

@Test("导入链接按路径绑 ID；与已有笔记同名不跳错；四反引号围栏与标题锚点保留")
func markdownImportUsesStableIDsAndPreservesFencesAndAnchors() async throws {
    let layout = try makeTempVaultLayout()
    defer { try? FileManager.default.removeItem(at: layout.rootURL) }

    let fm = FileManager.default
    let anchorStore = try AnchorStore(layout: layout)
    let existing = try await anchorStore.createAnchor(
        title: "Shared",
        markdown: "# Shared\n\n已有笔记正文 before-edit",
        isLocked: true
    )

    let sourceRoot = fm.temporaryDirectory.appendingPathComponent("md-imp-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: sourceRoot, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: sourceRoot) }

    let imported = """
    # Shared

    链到同伴 [peer](./Peer.md)
    带锚点 [sec](./Peer.md#heading)

    ````md
    示例里有 ```三反引号``` 不应被改写 [x](./Peer.md)
    ````
    """
    let peer = """
    # Peer

    目标正文 unique-peer-body
    """
    let importedURL = sourceRoot.appendingPathComponent("Shared.md")
    let peerURL = sourceRoot.appendingPathComponent("Peer.md")
    try imported.write(to: importedURL, atomically: true, encoding: .utf8)
    try peer.write(to: peerURL, atomically: true, encoding: .utf8)

    let rawStore = try RawStreamStore(layout: layout)
    let db = try DatabaseManager(databaseURL: layout.databaseFileURL)
    let ingestion = IngestionActor(rawStore: rawStore, database: db)
    let bookmarkStore = try BookmarkStore(layout: layout)
    let assetStore = try AssetStore(layout: layout)

    let report = try await MarkdownTransfer.importURLs(
        [sourceRoot],
        mode: .asAnchors,
        ingestion: ingestion,
        anchorStore: anchorStore,
        bookmarkStore: bookmarkStore,
        assetStore: assetStore
    )
    #expect(report.importedCount == 2)
    #expect(report.unresolvedReferences.contains { $0.reason.contains("标题锚点") })

    let peerNote = try #require(report.importedNotes.first { $0.title == "Peer" })
    let sharedImported = try #require(report.importedNotes.first { $0.title == "Shared" && $0.id != existing.id })
    let sharedBody = try await anchorStore.readContent(
        of: try #require((try await anchorStore.listAnchors()).first { $0.id == sharedImported.id })
    )

    #expect(sharedBody.contains("id:\(peerNote.id.uuidString)"))
    #expect(sharedBody.contains("./Peer.md#heading"))
    #expect(sharedBody.contains("示例里有 ```三反引号``` 不应被改写 [x](./Peer.md)"))
    #expect(!sharedBody.contains("[[Peer|"))

    // 随后编辑已有同名笔记，ID 链接仍指向导入的 Peer，而不是已有 Shared
    try ExternalMarkdownFile.write(
        "# Shared\n\n已有笔记正文 after-edit",
        to: URL(fileURLWithPath: existing.filePath)
    )
    let idTarget = WikiLinkParser.targetAnchorID(from: "id:\(peerNote.id.uuidString)|peer")
    #expect(idTarget == peerNote.id)
    let titleHits = (try await anchorStore.listAnchors()).filter {
        $0.title.caseInsensitiveCompare("Shared") == .orderedSame
    }
    #expect(titleHits.count == 2)
    #expect(WikiLinkParser.isTitleAmbiguous("Shared", among: titleHits.map(\.title)))
}

@Test("四反引号围栏内的三反引号不会提前结束代码块")
func fourBacktickFenceContainsTripleBackticks() {
    let md = """
    前文

    ````md
    内含 ```code``` 示例
    ````

    后文 [ok](./a.md)
    """
    let parts = MarkdownTransfer.splitOutsideFencedCode(md)
    #expect(parts.contains(where: { $0.isFence && $0.text.contains("```code```") }))
    #expect(parts.contains(where: { !$0.isFence && $0.text.contains("[ok](./a.md)") }))
    #expect(parts.filter { !$0.isFence }.allSatisfy { !$0.text.contains("```code```") })
}

@Test("围栏内 ```swift 示例行不得结束围栏；围栏外链接仍可改写")
func fenceDoesNotCloseOnInfoStringLine() {
    let md = """
    前文

    ```
    示例行：```swift
    let x = 1
    ```

    后文 [peer](./Peer.md)
    """
    let parts = MarkdownTransfer.splitOutsideFencedCode(md)
    #expect(parts.contains(where: { $0.isFence && $0.text.contains("```swift") }))
    #expect(parts.contains(where: { !$0.isFence && $0.text.contains("[peer](./Peer.md)") }))
    // 结束围栏后仅水平空白：带 info 的行不是结束符
    #expect(!MarkdownTransfer.splitOutsideFencedCode("```\n```swift\ncode\n```\n").contains(where: {
        $0.isFence && $0.text.split(separator: "\n").count == 2
    }))
}

@Test("来路可按稳定 ID 反查；重命名目标后仍归在实际笔记")
func provenanceFindsIDLinksAfterRename() async throws {
    let targetID = UUID()
    let oldTitle = "ImportTarget"
    let newTitle = "RenamedTarget"
    let linker = """
    见 [[id:\(targetID.uuidString)|\(oldTitle)]] 与旧式 [[\(oldTitle)]]
    """
    #expect(
        WikiLinkParser.firstMatchingLine(
            in: linker,
            targetingAnchorID: targetID,
            targetingTitle: newTitle
        ) != nil
    )
    // 仅标题已改名：ID 链接仍命中；纯标题链接不再命中新标题
    let idOnly = "只链 [[id:\(targetID.uuidString)|\(oldTitle)]]"
    #expect(
        WikiLinkParser.firstMatchingLine(
            in: idOnly,
            targetingAnchorID: targetID,
            targetingTitle: newTitle
        )?.contains("id:") == true
    )
    #expect(
        WikiLinkParser.firstMatchingLine(
            in: "旧标题 [[\(oldTitle)]]",
            targetingAnchorID: targetID,
            targetingTitle: newTitle
        ) == nil
    )
    // 兼容：无 ID 时仍可按标题
    #expect(
        WikiLinkParser.firstMatchingLine(
            in: "[[\(oldTitle)|别名]]",
            targetingAnchorID: nil,
            targetingTitle: oldTitle
        ) != nil
    )
}

@Test("导入后改同名旧笔记、重命名导入目标，来路仍归实际目标")
func importProvenanceStaysOnRealTargetAfterEditAndRename() async throws {
    let layout = try makeTempVaultLayout()
    defer { try? FileManager.default.removeItem(at: layout.rootURL) }

    let fm = FileManager.default
    let anchorStore = try AnchorStore(layout: layout)
    let existing = try await anchorStore.createAnchor(
        title: "Shared",
        markdown: "# Shared\n\nbefore",
        isLocked: true
    )

    let sourceRoot = fm.temporaryDirectory.appendingPathComponent("md-prov-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: sourceRoot, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: sourceRoot) }

    try """
    # Linker

    指向 [Shared](./Shared.md)
    """.write(to: sourceRoot.appendingPathComponent("Linker.md"), atomically: true, encoding: .utf8)
    try """
    # Shared

    导入的 Shared 正文
    """.write(to: sourceRoot.appendingPathComponent("Shared.md"), atomically: true, encoding: .utf8)

    let rawStore = try RawStreamStore(layout: layout)
    let db = try DatabaseManager(databaseURL: layout.databaseFileURL)
    let ingestion = IngestionActor(rawStore: rawStore, database: db)
    let bookmarkStore = try BookmarkStore(layout: layout)
    let assetStore = try AssetStore(layout: layout)

    let report = try await MarkdownTransfer.importURLs(
        [sourceRoot],
        mode: .asAnchors,
        ingestion: ingestion,
        anchorStore: anchorStore,
        bookmarkStore: bookmarkStore,
        assetStore: assetStore
    )
    let importedShared = try #require(report.importedNotes.first { $0.title == "Shared" && $0.id != existing.id })
    let linker = try #require(report.importedNotes.first { $0.title == "Linker" })
    let linkerBody = try await anchorStore.readContent(
        of: try #require((try await anchorStore.listAnchors()).first { $0.id == linker.id })
    )
    #expect(linkerBody.contains("id:\(importedShared.id.uuidString)"))

    // 修改同名旧笔记
    try ExternalMarkdownFile.write("# Shared\n\nafter-edit", to: URL(fileURLWithPath: existing.filePath))
    #expect(
        WikiLinkParser.firstMatchingLine(
            in: linkerBody,
            targetingAnchorID: importedShared.id,
            targetingTitle: "Shared"
        ) != nil
    )
    #expect(
        WikiLinkParser.firstMatchingLine(
            in: linkerBody,
            targetingAnchorID: existing.id,
            targetingTitle: "Shared"
        ) == nil
    )

    // 重命名导入目标标题后，ID 来路仍归该笔记
    let renamed = try await anchorStore.renameAnchor(anchorID: importedShared.id, newTitle: "SharedRenamed")
    #expect(renamed.title == "SharedRenamed")
    #expect(
        WikiLinkParser.firstMatchingLine(
            in: linkerBody,
            targetingAnchorID: importedShared.id,
            targetingTitle: "SharedRenamed"
        ) != nil
    )
}

// MARK: - 3. ⌘K 查询代次

@Test("改词后旧结果立即失效；A→B→A 后迟到的 B 不得写入或激活")
func commandPaletteEpochGuardsMatchAppActivationLogic() {
    var generation: UInt64 = 0
    var hitsEpoch: CommandPaletteQueryEpoch?
    var activated: String?

    func bump(_ query: String) -> CommandPaletteQueryEpoch {
        generation &+= 1
        hitsEpoch = nil
        return CommandPaletteQueryEpoch(generation: generation, query: query)
    }

    func commitHits(_ produced: CommandPaletteQueryEpoch, label: String, current: CommandPaletteQueryEpoch) {
        if CommandPaletteAsyncGate.commitAsyncHitsIfCurrent(producedFor: produced, current: current) {
            hitsEpoch = produced
            activated = nil
            _ = label
        }
    }

    func activate(label: String, current: CommandPaletteQueryEpoch) -> Bool {
        guard CommandPaletteAsyncGate.canActivate(entryEpoch: hitsEpoch, currentEpoch: current) else {
            return false
        }
        activated = label
        return true
    }

    // A 查询已有结果
    let epochA1 = bump("alpha")
    commitHits(epochA1, label: "A1", current: epochA1)
    #expect(hitsEpoch == epochA1)
    #expect(activate(label: "A1", current: epochA1))

    // 改成 B 后立即回车：旧 A 结果不可激活
    let epochB = bump("beta")
    #expect(!activate(label: "A1", current: epochB))
    #expect(activated != "A1" || hitsEpoch == nil)

    // A→B→A：迟到的 B 结果不得写入当前 A
    let producedB = epochB
    let epochA2 = bump("alpha")
    #expect(!CommandPaletteAsyncGate.commitAsyncHitsIfCurrent(producedFor: producedB, current: epochA2))
    commitHits(producedB, label: "B-late", current: epochA2)
    #expect(hitsEpoch != producedB)

    let epochA2Hits = epochA2
    commitHits(epochA2Hits, label: "A2", current: epochA2)
    #expect(activate(label: "A2", current: epochA2))
    #expect(activated == "A2")
}

@Test("受保护笔记正文命中仍带查询代次")
func commandPaletteAnchorHitsCarryEpoch() {
    let a = AnchorDocument(title: "研究", filePath: "a.md")
    let epoch = CommandPaletteQueryEpoch(generation: 3, query: "zxqtoken")
    let hits = CommandPaletteAnchorSearch.match(
        anchors: [a],
        contents: [a.id: "正文 zxqtoken 在此"],
        query: "zxqtoken",
        queryEpoch: epoch
    )
    #expect(hits.count == 1)
    #expect(hits[0].queryEpoch == epoch)
    #expect(CommandPaletteAsyncGate.canActivate(
        entryEpoch: hits[0].queryEpoch,
        currentEpoch: epoch
    ))
    #expect(!CommandPaletteAsyncGate.canActivate(
        entryEpoch: hits[0].queryEpoch,
        currentEpoch: CommandPaletteQueryEpoch(generation: 4, query: "zxqtoken")
    ))
}

@Test("⌘K 随记：保留 A 的旧行回调，B 到达后执行 A 不得打开")
func commandPaletteStaleRawHitCallbackRejectedAfterB() {
    let entryA = RawEntry(content: "随记-A-unique")
    let entryB = RawEntry(content: "随记-B-unique")
    var generation: UInt64 = 0
    var currentHits: [CommandPaletteRawHit] = []
    var currentEpoch = CommandPaletteQueryEpoch(generation: 0, query: "")
    var opened: UUID?

    func setQuery(_ q: String) {
        generation &+= 1
        currentEpoch = CommandPaletteQueryEpoch(generation: generation, query: q)
        currentHits = [] // 输入变化同步使旧条目失效
    }

    func commit(_ hits: [SearchHit], for epoch: CommandPaletteQueryEpoch) {
        guard CommandPaletteAsyncGate.commitAsyncHitsIfCurrent(
            producedFor: epoch,
            current: currentEpoch
        ) else { return }
        currentHits = CommandPaletteRawHit.wrap(hits, queryEpoch: epoch)
    }

    /// 与 AppState.activateCommandPaletteRawHit 相同闸门
    func activate(_ hit: CommandPaletteRawHit) -> Bool {
        let ids = Set(currentHits.map(\.entryID))
        guard CommandPaletteRawHit.canActivate(
            entry: hit,
            currentEpoch: currentEpoch,
            currentEntryIDs: ids
        ) else { return false }
        opened = hit.entryID
        return true
    }

    setQuery("alpha")
    let epochA = currentEpoch
    let hitA = SearchHit(entry: entryA, snippet: "A", score: 1, matchKind: .keyword)
    commit([hitA], for: epochA)
    let staleCallbackA = currentHits[0]

    setQuery("beta")
    #expect(!activate(staleCallbackA))
    #expect(opened == nil)

    let epochB = currentEpoch
    let hitB = SearchHit(entry: entryB, snippet: "B", score: 1, matchKind: .keyword)
    commit([hitB], for: epochB)
    #expect(currentHits.count == 1)
    #expect(currentHits[0].entryID == entryB.id)

    // 保留的 A 行回调在 B 到达后执行：不得打开 A
    #expect(!activate(staleCallbackA))
    #expect(opened == nil)

    let currentB = currentHits[0]
    #expect(activate(currentB))
    #expect(opened == entryB.id)
}

// MARK: - 4. 准备快照：跨 await 目的地切换

@Test("准备期间 A→B 且 B 未授权：调用数为 0；授权 B 后仅新任务可调用 B")
func prepareSnapshotRejectsMidSwitchThenAllowsFreshB() async throws {
    var configAMut = ModelRouterConfig()
    configAMut.embeddingBackend = .openAI
    configAMut.openAIBaseURL = "https://remote-a.example/v1"
    configAMut.openAIEmbeddingModel = "text-embedding-3-small"
    let configA = configAMut

    var configBMut = configA
    configBMut.openAIBaseURL = "https://remote-b.example/v1"
    let configB = configBMut

    let vault = "/tmp/vault-prepare-snap"
    let consentA = CloudEmbeddingConsent(
        destinationFingerprint: CloudEmbeddingSendGate.destination(for: configA).fingerprint,
        vaultPath: vault,
        allowHistoryBackfill: true
    )
    let authority = LiveEmbeddingSendAuthority()
    let recorderB = RecordingEmbeddingProvider(modelName: configB.activeEmbeddingModelKey)

    let snapshotA = EmbeddingPrepareSnapshot(
        vaultPath: vault,
        config: configA,
        consent: consentA,
        kind: .historyBackfill
    )

    // 可控挂起点：publish A 后、beginTask 前切到未授权的 B
    let preparedA = await EmbeddingSendPreparation.prepare(
        snapshot: snapshotA,
        authority: authority,
        publishSeq: 1,
        inner: RecordingEmbeddingProvider(modelName: configA.activeEmbeddingModelKey),
        afterPublish: {
            _ = authority.publish(
                seq: 2,
                consent: nil,
                vaultPath: vault,
                config: configB
            )
        }
    )
    #expect(preparedA == nil)
    #expect(await recorderB.requestCount == 0)

    // 较早排队的 publish(seq:1) 不得覆盖较新状态
    let rejected = authority.publish(
        seq: 1,
        consent: consentA,
        vaultPath: vault,
        config: configA
    )
    #expect(rejected == false)
    #expect(authority.matches(snapshotA) == false)

    // 授权 B 后，仅用 B 快照新建的任务可调用
    let consentB = CloudEmbeddingConsent(
        destinationFingerprint: CloudEmbeddingSendGate.destination(for: configB).fingerprint,
        vaultPath: vault,
        allowHistoryBackfill: true
    )
    let snapshotB = EmbeddingPrepareSnapshot(
        vaultPath: vault,
        config: configB,
        consent: consentB,
        kind: .historyBackfill
    )
    let preparedB = try #require(
        await EmbeddingSendPreparation.prepare(
            snapshot: snapshotB,
            authority: authority,
            publishSeq: 3,
            inner: recorderB
        )
    )
    #expect(preparedB.modelKey == snapshotB.modelKey)
    #expect(preparedB.binding.destinationFingerprint == snapshotB.destinationFingerprint)

    let vec = try await preparedB.provider.embed(text: "合成文本-仅供测试")
    #expect(!vec.isEmpty)
    #expect(await recorderB.requestCount == 1)

    // 旧 A 快照仍不可复活
    let resurrect = await EmbeddingSendPreparation.prepare(
        snapshot: snapshotA,
        authority: authority,
        publishSeq: 2,
        inner: RecordingEmbeddingProvider(modelName: configA.activeEmbeddingModelKey)
    )
    #expect(resurrect == nil)
}

@Test("Provider 与 modelKey 成对：切到模型 B 后 B 索引无 A 向量；有效写 A、失效停止")
func preparedProviderModelKeyPairWritesOnlyMatchingIndex() async throws {
    let layout = try makeTempVaultLayout()
    defer { try? FileManager.default.removeItem(at: layout.rootURL) }
    let rawStore = try RawStreamStore(layout: layout)
    let db = try DatabaseManager(databaseURL: layout.databaseFileURL)
    let ingestion = IngestionActor(rawStore: rawStore, database: db)
    try await seedEntries(ingestion, count: 3)

    var configAMut = ModelRouterConfig()
    configAMut.embeddingBackend = .openAI
    configAMut.openAIBaseURL = "https://api.openai.com/v1"
    configAMut.openAIEmbeddingModel = "synthetic-model-A"
    let configA = configAMut

    var configBMut = configA
    configBMut.openAIEmbeddingModel = "synthetic-model-B"
    let configB = configBMut

    let vaultPath = layout.rootURL.path
    let consentA = CloudEmbeddingConsent(
        destinationFingerprint: CloudEmbeddingSendGate.destination(for: configA).fingerprint,
        vaultPath: vaultPath,
        allowHistoryBackfill: true
    )
    let authority = LiveEmbeddingSendAuthority()
    let recorderA = RecordingEmbeddingProvider(modelName: configA.activeEmbeddingModelKey)

    let preparedA = try #require(
        await EmbeddingSendPreparation.prepare(
            snapshot: EmbeddingPrepareSnapshot(
                vaultPath: vaultPath,
                config: configA,
                consent: consentA,
                kind: .historyBackfill
            ),
            authority: authority,
            publishSeq: 1,
            inner: recorderA
        )
    )
    #expect(preparedA.modelKey == configA.activeEmbeddingModelKey)

    // 准备完成后切到模型 B：旧任务失效，不得写入 B 索引
    let consentB = CloudEmbeddingConsent(
        destinationFingerprint: CloudEmbeddingSendGate.destination(for: configB).fingerprint,
        vaultPath: vaultPath,
        allowHistoryBackfill: true
    )
    authority.publish(seq: 2, consent: consentB, vaultPath: vaultPath, config: configB)
    #expect(!authority.allows(preparedA.binding))

    let stopped = try await ingestion.backfillMissingEmbeddings(
        provider: preparedA.provider,
        modelKey: preparedA.modelKey,
        shouldSendNext: { authority.allows(preparedA.binding) }
    )
    #expect(stopped == 0)
    #expect(await recorderA.requestCount == 0)
    #expect(try await ingestion.embeddedCount(forModelKey: configB.activeEmbeddingModelKey) == 0)
    #expect(try await ingestion.embeddedCount(forModelKey: configA.activeEmbeddingModelKey) == 0)

    // 仍有效的任务写入 A 的索引
    authority.publish(seq: 3, consent: consentA, vaultPath: vaultPath, config: configA)
    let preparedValid = try #require(
        await EmbeddingSendPreparation.prepare(
            snapshot: EmbeddingPrepareSnapshot(
                vaultPath: vaultPath,
                config: configA,
                consent: consentA,
                kind: .historyBackfill
            ),
            authority: authority,
            publishSeq: 4,
            inner: recorderA
        )
    )
    let written = try await ingestion.backfillMissingEmbeddings(
        provider: preparedValid.provider,
        modelKey: preparedValid.modelKey,
        shouldSendNext: { authority.allows(preparedValid.binding) },
        onProgress: { done, _ in
            guard done == 1 else { return }
            // 失效后停止后续写入
            _ = CloudEmbeddingConsentControl.revoke(authority: authority, seq: 5)
        }
    )
    #expect(written == 1)
    #expect(try await ingestion.embeddedCount(forModelKey: preparedValid.modelKey) == 1)
    #expect(try await ingestion.embeddedCount(forModelKey: configB.activeEmbeddingModelKey) == 0)
    #expect(!authority.allows(preparedValid.binding))
}

@Test("⌘K Binding 同步输入 A→B→A：第一次 A 旧回调拒绝，第二次 A 可打开")
func commandPaletteSyncInputABARejectsStaleFirstA() {
    var session = CommandPaletteInputSession()
    let entryFirst = RawEntry(content: "随记-first-A")
    let entrySecond = RawEntry(content: "随记-second-A")

    // 第一次 A：结果到达并保留行回调
    let epochA1 = session.applyInput("alpha")
    #expect(session.rawHits.isEmpty)
    let committedA1 = session.commitRawHits(
        [SearchHit(entry: entryFirst, snippet: "A1", score: 1, matchKind: .keyword)],
        producedFor: epochA1
    )
    #expect(committedA1)
    let staleFirstA = session.rawHits[0]

    // 异步检索开始前连续 A→B→A（同步失效）
    _ = session.applyInput("beta")
    #expect(!session.canActivate(staleFirstA))
    let epochA2 = session.applyInput("alpha")
    #expect(session.rawHits.isEmpty)
    #expect(!session.canActivate(staleFirstA))

    // 第二次 A 的当前结果到达后应能打开
    let committedA2 = session.commitRawHits(
        [SearchHit(entry: entrySecond, snippet: "A2", score: 1, matchKind: .keyword)],
        producedFor: epochA2
    )
    #expect(committedA2)
    #expect(!session.canActivate(staleFirstA))
    #expect(session.canActivate(session.rawHits[0]))
    #expect(session.rawHits[0].entryID == entrySecond.id)
}

// MARK: - 5. ingest 迟到响应不得写入本地向量索引

@Test("ingest：Provider 内暂停后撤销，调用数为 1、新增向量为 0，原文可关键词检索")
func ingestDiscardsStaleEmbeddingAfterRevokeWhileHeld() async throws {
    let layout = try makeTempVaultLayout()
    defer { try? FileManager.default.removeItem(at: layout.rootURL) }
    let rawStore = try RawStreamStore(layout: layout)
    let db = try DatabaseManager(databaseURL: layout.databaseFileURL)
    let ingestion = IngestionActor(rawStore: rawStore, database: db)

    var configMut = ModelRouterConfig()
    configMut.embeddingBackend = .openAI
    configMut.openAIBaseURL = "https://api.openai.com/v1"
    configMut.openAIEmbeddingModel = "synthetic-hold-A"
    let config = configMut
    let vaultPath = layout.rootURL.path
    let consent = CloudEmbeddingConsent(
        destinationFingerprint: CloudEmbeddingSendGate.destination(for: config).fingerprint,
        vaultPath: vaultPath,
        allowNewEntryIndexing: true
    )
    let authority = LiveEmbeddingSendAuthority()
    let recorder = RecordingEmbeddingProvider(modelName: config.activeEmbeddingModelKey)
    await recorder.setHoldResponsesAfterRequest(true)

    let prepared = try #require(
        await EmbeddingSendPreparation.prepare(
            snapshot: EmbeddingPrepareSnapshot(
                vaultPath: vaultPath,
                config: config,
                consent: consent,
                kind: .newEntryIndexing
            ),
            authority: authority,
            publishSeq: 1,
            inner: recorder
        )
    )

    let unique = "迟到响应撤销验收-\(UUID().uuidString.prefix(8))"
    let permit = EmbeddingCommitPermit(authority: authority, binding: prepared.binding)
    let ingestTask = Task {
        try await ingestion.ingest(
            content: unique,
            embeddingProvider: prepared.provider,
            embeddingModelKey: prepared.modelKey,
            commitPermit: permit,
            waitForEmbedding: true
        )
    }

    // 等到请求进入 Provider
    for _ in 0..<100 {
        if await recorder.requestCount >= 1 { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(await recorder.requestCount == 1)

    _ = CloudEmbeddingConsentControl.revoke(authority: authority, seq: 2)
    #expect(!authority.allows(prepared.binding))

    await recorder.releaseHeldResponses()
    let entry = try await ingestTask.value

    #expect(await recorder.requestCount == 1)
    #expect(try await ingestion.embeddedCount(forModelKey: prepared.modelKey) == 0)
    let hits = try await ingestion.search(query: unique, limit: 5)
    #expect(hits.contains(where: { $0.entry.id == entry.id }))
}

@Test("ingest：旧响应返回前切模型并新授权，新旧索引新增均为 0；新任务可写")
func ingestStaleResponseWritesNeitherIndexAfterModelSwitch() async throws {
    let layout = try makeTempVaultLayout()
    defer { try? FileManager.default.removeItem(at: layout.rootURL) }
    let rawStore = try RawStreamStore(layout: layout)
    let db = try DatabaseManager(databaseURL: layout.databaseFileURL)
    let ingestion = IngestionActor(rawStore: rawStore, database: db)

    var configAMut = ModelRouterConfig()
    configAMut.embeddingBackend = .openAI
    configAMut.openAIBaseURL = "https://api.openai.com/v1"
    configAMut.openAIEmbeddingModel = "synthetic-stale-A"
    let configA = configAMut

    var configBMut = configA
    configBMut.openAIEmbeddingModel = "synthetic-stale-B"
    let configB = configBMut

    let vaultPath = layout.rootURL.path
    let consentA = CloudEmbeddingConsent(
        destinationFingerprint: CloudEmbeddingSendGate.destination(for: configA).fingerprint,
        vaultPath: vaultPath,
        allowNewEntryIndexing: true
    )
    let authority = LiveEmbeddingSendAuthority()
    let recorderA = RecordingEmbeddingProvider(modelName: configA.activeEmbeddingModelKey)
    await recorderA.setHoldResponsesAfterRequest(true)

    let preparedA = try #require(
        await EmbeddingSendPreparation.prepare(
            snapshot: EmbeddingPrepareSnapshot(
                vaultPath: vaultPath,
                config: configA,
                consent: consentA,
                kind: .newEntryIndexing
            ),
            authority: authority,
            publishSeq: 1,
            inner: recorderA
        )
    )

    let unique = "切模型迟到响应-\(UUID().uuidString.prefix(8))"
    let permitA = EmbeddingCommitPermit(authority: authority, binding: preparedA.binding)
    let ingestTask = Task {
        try await ingestion.ingest(
            content: unique,
            embeddingProvider: preparedA.provider,
            embeddingModelKey: preparedA.modelKey,
            commitPermit: permitA,
            waitForEmbedding: true
        )
    }

    for _ in 0..<100 {
        if await recorderA.requestCount >= 1 { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(await recorderA.requestCount == 1)

    // 切换模型并完成新授权（旧绑定失效）
    let consentB = CloudEmbeddingConsent(
        destinationFingerprint: CloudEmbeddingSendGate.destination(for: configB).fingerprint,
        vaultPath: vaultPath,
        allowNewEntryIndexing: true
    )
    _ = CloudEmbeddingConsentControl.authorize(
        authority: authority,
        seq: 2,
        consent: consentB,
        vaultPath: vaultPath,
        config: configB
    )
    #expect(!authority.allows(preparedA.binding))

    await recorderA.releaseHeldResponses()
    _ = try await ingestTask.value

    #expect(try await ingestion.embeddedCount(forModelKey: configA.activeEmbeddingModelKey) == 0)
    #expect(try await ingestion.embeddedCount(forModelKey: configB.activeEmbeddingModelKey) == 0)

    // 新任务正常写入 B 索引
    let recorderB = RecordingEmbeddingProvider(modelName: configB.activeEmbeddingModelKey)
    let preparedB = try #require(
        await EmbeddingSendPreparation.prepare(
            snapshot: EmbeddingPrepareSnapshot(
                vaultPath: vaultPath,
                config: configB,
                consent: consentB,
                kind: .newEntryIndexing
            ),
            authority: authority,
            publishSeq: 3,
            inner: recorderB
        )
    )
    _ = try await ingestion.ingest(
        content: "新任务写入-\(UUID().uuidString.prefix(8))",
        embeddingProvider: preparedB.provider,
        embeddingModelKey: preparedB.modelKey,
        commitPermit: EmbeddingCommitPermit(authority: authority, binding: preparedB.binding),
        waitForEmbedding: true
    )
    #expect(try await ingestion.embeddedCount(forModelKey: configB.activeEmbeddingModelKey) == 1)
    #expect(try await ingestion.embeddedCount(forModelKey: configA.activeEmbeddingModelKey) == 0)
}

@Test("ingest：绑定保持有效时仅写入原快照指定的模型索引")
func ingestValidBindingWritesOnlySnapshotModelIndex() async throws {
    let layout = try makeTempVaultLayout()
    defer { try? FileManager.default.removeItem(at: layout.rootURL) }
    let rawStore = try RawStreamStore(layout: layout)
    let db = try DatabaseManager(databaseURL: layout.databaseFileURL)
    let ingestion = IngestionActor(rawStore: rawStore, database: db)

    var configMut = ModelRouterConfig()
    configMut.embeddingBackend = .openAI
    configMut.openAIBaseURL = "https://api.openai.com/v1"
    configMut.openAIEmbeddingModel = "synthetic-valid-A"
    let config = configMut
    let otherKey = "openai:synthetic-other"
    let vaultPath = layout.rootURL.path
    let consent = CloudEmbeddingConsent(
        destinationFingerprint: CloudEmbeddingSendGate.destination(for: config).fingerprint,
        vaultPath: vaultPath,
        allowNewEntryIndexing: true
    )
    let authority = LiveEmbeddingSendAuthority()
    let recorder = RecordingEmbeddingProvider(modelName: config.activeEmbeddingModelKey)

    let prepared = try #require(
        await EmbeddingSendPreparation.prepare(
            snapshot: EmbeddingPrepareSnapshot(
                vaultPath: vaultPath,
                config: config,
                consent: consent,
                kind: .newEntryIndexing
            ),
            authority: authority,
            publishSeq: 1,
            inner: recorder
        )
    )

    let unique = "有效绑定写入-\(UUID().uuidString.prefix(8))"
    _ = try await ingestion.ingest(
        content: unique,
        embeddingProvider: prepared.provider,
        embeddingModelKey: prepared.modelKey,
        commitPermit: EmbeddingCommitPermit(authority: authority, binding: prepared.binding),
        waitForEmbedding: true
    )

    #expect(await recorder.requestCount == 1)
    #expect(try await ingestion.embeddedCount(forModelKey: prepared.modelKey) == 1)
    #expect(try await ingestion.embeddedCount(forModelKey: otherKey) == 0)
    let hits = try await ingestion.search(query: unique, limit: 5)
    #expect(!hits.isEmpty)
}

// MARK: - 6. 写队列排队期间撤销：最终校验在 upsertVector 事务内

@Test("写队列：响应已返回并排队时撤销，两张向量表新增均为 0，原文可检索")
func vectorWriteQueueRevokeBeforeCommitWritesNeitherTable() async throws {
    let layout = try makeTempVaultLayout()
    defer { try? FileManager.default.removeItem(at: layout.rootURL) }
    let rawStore = try RawStreamStore(layout: layout)
    let db = try DatabaseManager(databaseURL: layout.databaseFileURL)
    let ingestion = IngestionActor(rawStore: rawStore, database: db)

    var configMut = ModelRouterConfig()
    configMut.embeddingBackend = .openAI
    configMut.openAIBaseURL = "https://api.openai.com/v1"
    configMut.openAIEmbeddingModel = "synthetic-queue-A"
    let config = configMut
    let vaultPath = layout.rootURL.path
    let consent = CloudEmbeddingConsent(
        destinationFingerprint: CloudEmbeddingSendGate.destination(for: config).fingerprint,
        vaultPath: vaultPath,
        allowNewEntryIndexing: true
    )
    let authority = LiveEmbeddingSendAuthority()
    let recorder = RecordingEmbeddingProvider(modelName: config.activeEmbeddingModelKey)

    let prepared = try #require(
        await EmbeddingSendPreparation.prepare(
            snapshot: EmbeddingPrepareSnapshot(
                vaultPath: vaultPath,
                config: config,
                consent: consent,
                kind: .newEntryIndexing
            ),
            authority: authority,
            publishSeq: 1,
            inner: recorder
        )
    )
    let permit = EmbeddingCommitPermit(authority: authority, binding: prepared.binding)

    // 合成响应先返回；暂停数据库写入以占据写队列
    let gate = VectorWriteGate()
    gate.pause()
    db.vectorWriteGate = gate

    let unique = "写队列撤销-\(UUID().uuidString.prefix(8))"
    let ingestTask = Task {
        try await ingestion.ingest(
            content: unique,
            embeddingProvider: prepared.provider,
            embeddingModelKey: prepared.modelKey,
            commitPermit: permit,
            waitForEmbedding: true
        )
    }

    for _ in 0..<200 {
        if gate.isWaiting { break }
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(gate.isWaiting)
    #expect(await recorder.requestCount == 1)

    // 排队期间撤销，再释放写队列
    _ = CloudEmbeddingConsentControl.revoke(authority: authority, seq: 2)
    #expect(!permit.isAllowed())
    gate.resume()

    let entry = try await ingestTask.value
    #expect(try await ingestion.embeddedCount(forModelKey: prepared.modelKey) == 0)
    #expect(try await ingestion.embeddingMetaCount(forModelKey: prepared.modelKey) == 0)
    let hits = try await ingestion.search(query: unique, limit: 5)
    #expect(hits.contains(where: { $0.entry.id == entry.id }))
}

@Test("写队列对照：授权持续有效时两张表各写入一条，模型键与快照一致")
func vectorWriteQueueValidPermitWritesBothTablesWithSnapshotModel() async throws {
    let layout = try makeTempVaultLayout()
    defer { try? FileManager.default.removeItem(at: layout.rootURL) }
    let rawStore = try RawStreamStore(layout: layout)
    let db = try DatabaseManager(databaseURL: layout.databaseFileURL)
    let ingestion = IngestionActor(rawStore: rawStore, database: db)

    var configMut = ModelRouterConfig()
    configMut.embeddingBackend = .openAI
    configMut.openAIBaseURL = "https://api.openai.com/v1"
    configMut.openAIEmbeddingModel = "synthetic-queue-ok"
    let config = configMut
    let vaultPath = layout.rootURL.path
    let consent = CloudEmbeddingConsent(
        destinationFingerprint: CloudEmbeddingSendGate.destination(for: config).fingerprint,
        vaultPath: vaultPath,
        allowNewEntryIndexing: true
    )
    let authority = LiveEmbeddingSendAuthority()
    let recorder = RecordingEmbeddingProvider(modelName: config.activeEmbeddingModelKey)

    let prepared = try #require(
        await EmbeddingSendPreparation.prepare(
            snapshot: EmbeddingPrepareSnapshot(
                vaultPath: vaultPath,
                config: config,
                consent: consent,
                kind: .newEntryIndexing
            ),
            authority: authority,
            publishSeq: 1,
            inner: recorder
        )
    )

    let unique = "写队列对照-\(UUID().uuidString.prefix(8))"
    _ = try await ingestion.ingest(
        content: unique,
        embeddingProvider: prepared.provider,
        embeddingModelKey: prepared.modelKey,
        commitPermit: EmbeddingCommitPermit(authority: authority, binding: prepared.binding),
        waitForEmbedding: true
    )

    #expect(prepared.modelKey == config.activeEmbeddingModelKey)
    #expect(try await ingestion.embeddedCount(forModelKey: prepared.modelKey) == 1)
    #expect(try await ingestion.embeddingMetaCount(forModelKey: prepared.modelKey) == 1)
    let hits = try await ingestion.search(query: unique, limit: 5)
    #expect(!hits.isEmpty)
}

@Test("反向时序：COMMIT 前暂停时撤销不返回；放行后两表各一条，随后撤销完成")
func vectorCommitHoldsAuthLockUntilCommitThenRevokeCompletes() async throws {
    let layout = try makeTempVaultLayout()
    defer { try? FileManager.default.removeItem(at: layout.rootURL) }
    let rawStore = try RawStreamStore(layout: layout)
    let db = try DatabaseManager(databaseURL: layout.databaseFileURL)
    let ingestion = IngestionActor(rawStore: rawStore, database: db)

    var configMut = ModelRouterConfig()
    configMut.embeddingBackend = .openAI
    configMut.openAIBaseURL = "https://api.openai.com/v1"
    configMut.openAIEmbeddingModel = "synthetic-commit-hold"
    let config = configMut
    let vaultPath = layout.rootURL.path
    let consent = CloudEmbeddingConsent(
        destinationFingerprint: CloudEmbeddingSendGate.destination(for: config).fingerprint,
        vaultPath: vaultPath,
        allowNewEntryIndexing: true
    )
    let authority = LiveEmbeddingSendAuthority()
    let recorder = RecordingEmbeddingProvider(modelName: config.activeEmbeddingModelKey)

    let prepared = try #require(
        await EmbeddingSendPreparation.prepare(
            snapshot: EmbeddingPrepareSnapshot(
                vaultPath: vaultPath,
                config: config,
                consent: consent,
                kind: .newEntryIndexing
            ),
            authority: authority,
            publishSeq: 1,
            inner: recorder
        )
    )
    let permit = EmbeddingCommitPermit(authority: authority, binding: prepared.binding)

    // 事务观察器在 COMMIT 前暂停；此时仍持有授权锁
    let commitGate = VectorWriteGate()
    commitGate.pause()
    db.vectorCommitGate = commitGate

    let unique = "COMMIT前撤销等待-\(UUID().uuidString.prefix(8))"
    let ingestTask = Task {
        try await ingestion.ingest(
            content: unique,
            embeddingProvider: prepared.provider,
            embeddingModelKey: prepared.modelKey,
            commitPermit: permit,
            waitForEmbedding: true
        )
    }

    for _ in 0..<200 {
        if commitGate.isWaiting { break }
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(commitGate.isWaiting)

    let revokeFinished = FlagBox()
    let revokeTask = Task.detached {
        _ = CloudEmbeddingConsentControl.revoke(authority: authority, seq: 2)
        revokeFinished.set()
    }

    // 提交放行前，撤销不得返回（阻塞在授权锁上；不可在此调用 allows，以免与写路径死锁）
    try await Task.sleep(for: .milliseconds(80))
    #expect(!revokeFinished.value)

    commitGate.resume()
    let entry = try await ingestTask.value

    // 写入先完成：两表各一条
    #expect(try await ingestion.embeddedCount(forModelKey: prepared.modelKey) == 1)
    #expect(try await ingestion.embeddingMetaCount(forModelKey: prepared.modelKey) == 1)
    let hits = try await ingestion.search(query: unique, limit: 5)
    #expect(hits.contains(where: { $0.entry.id == entry.id }))

    await revokeTask.value
    #expect(revokeFinished.value)
    #expect(!permit.isAllowed())
}
