import Foundation
import Testing
@testable import HarnessCore

// P0 工作区状态机回归（对应 docs/05_QA_TEST_CHECKLIST.md 的 T4-03/T4-06、T8-05、T8-01、T6-02/T6-03）

// MARK: - 测试夹具

private struct TestTab: WorkspaceTabItem {
    enum Kind: Hashable, Sendable {
        case write
        case anchor(UUID)
        case externalFile(String)
        case rawArchive
    }

    let id: UUID
    let kind: Kind

    init(_ kind: Kind, id: UUID = UUID()) {
        self.id = id
        self.kind = kind
    }

    var allowsDuplicateKind: Bool { kind == .write }
}

private func makeTabState(home: TestTab = TestTab(.write)) -> WorkspaceTabState<TestTab> {
    WorkspaceTabState(tabs: [home], activeTabID: home.id, history: [home.id], historyCursor: 0)
}

private func makeTempDirectory(_ label: String) throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("WorkspaceRegression-\(label)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

// MARK: - T4-03 / T4-06 标签页导航与关闭恢复

@Test("T4-03 重复打开同一锚点/外部文件复用已有标签，写作纸张每次新建")
func tabOpenReusesExistingKinds() {
    var state = makeTabState()
    let anchorA = UUID()

    let first = state.open(TestTab(.anchor(anchorA)))
    let external = state.open(TestTab(.externalFile("/tmp/a.md")))
    _ = state.open(TestTab(.anchor(UUID())))
    #expect(state.tabs.count == 4)

    let again = state.open(TestTab(.anchor(anchorA)))
    #expect(again == first)
    #expect(state.activeTabID == first)
    let externalAgain = state.open(TestTab(.externalFile("/tmp/a.md")))
    #expect(externalAgain == external)
    #expect(state.tabs.count == 4)

    let w1 = state.open(TestTab(.write))
    let w2 = state.open(TestTab(.write))
    #expect(w1 != w2)
    #expect(state.tabs.count == 6)
    #expect(state.activeTabID == w2)
}

@Test("T4-03 ⌘1/⌘2/⌘9 快捷切换与前进后退历史")
func tabShortcutsAndHistory() {
    let home = TestTab(.write)
    var state = makeTabState(home: home)
    let a = state.open(TestTab(.anchor(UUID())))
    let b = state.open(TestTab(.rawArchive))

    #expect(state.tabID(atShortcutIndex: 1) == home.id)
    #expect(state.tabID(atShortcutIndex: 2) == a)
    #expect(state.tabID(atShortcutIndex: 9) == b)
    #expect(state.tabID(atShortcutIndex: 5) == nil)

    let back1 = state.goBack()
    #expect(back1)
    #expect(state.activeTabID == a)
    let back2 = state.goBack()
    #expect(back2)
    #expect(state.activeTabID == home.id)
    #expect(!state.canGoBack)
    let forward = state.goForward()
    #expect(forward)
    #expect(state.activeTabID == a)

    // 后退后打开新标签会截断前进分支
    let c = state.open(TestTab(.anchor(UUID())))
    #expect(state.history == [home.id, a, c])
    #expect(!state.canGoForward)
}

@Test("前进和后退会跳过已关闭的历史标签")
func tabHistorySkipsClosedTabs() {
    let home = TestTab(.write)
    var state = makeTabState(home: home)
    let closed = state.open(TestTab(.anchor(UUID())))
    let destination = state.open(TestTab(.rawArchive))
    let didClose = state.close(closed, draft: nil)
    #expect(didClose)

    let didGoBack = state.goBack()
    #expect(didGoBack)
    #expect(state.activeTabID == home.id)
    #expect(!state.canGoBack)
    let didGoForward = state.goForward()
    #expect(didGoForward)
    #expect(state.activeTabID == destination)
    #expect(!state.canGoForward)
}

@Test("T4-03 ⌘W 关闭当前标签激活左侧邻居，⌘⇧T 按 LIFO 原样恢复（含草稿）")
func tabCloseAndReopenLIFO() throws {
    let home = TestTab(.write)
    var state = makeTabState(home: home)
    let a = state.open(TestTab(.anchor(UUID())))
    let draftTab = TestTab(.write)
    _ = state.open(draftTab)
    let c = state.open(TestTab(.rawArchive))

    let closedC = state.close(c, draft: nil)
    #expect(closedC)
    #expect(state.activeTabID == draftTab.id)
    let closedDraft = state.close(draftTab.id, draft: "未保存的草稿")
    #expect(closedDraft)
    #expect(state.activeTabID == a)
    #expect(state.tabs.map(\.id) == [home.id, a])

    let firstReopen = state.reopenLastClosed()
    guard case .restored(let restoredDraftTab) = try #require(firstReopen) else {
        Issue.record("应原样恢复最近关闭的写作标签")
        return
    }
    #expect(restoredDraftTab.tab == draftTab)
    #expect(restoredDraftTab.draft == "未保存的草稿")
    #expect(state.activeTabID == draftTab.id)

    let secondReopen = state.reopenLastClosed()
    guard case .restored(let restoredRaw) = try #require(secondReopen) else {
        Issue.record("应恢复第二个关闭的标签")
        return
    }
    #expect(restoredRaw.tab.id == c)
    #expect(state.activeTabID == c)
    #expect(!state.canReopenClosedTab)
}

@Test("T4-03 关闭非当前标签不改变激活标签与历史")
func tabCloseInactiveKeepsSelection() {
    let home = TestTab(.write)
    var state = makeTabState(home: home)
    let a = state.open(TestTab(.anchor(UUID())))
    let historyBefore = state.history

    let closedHome = state.close(home.id, draft: "home 草稿")
    #expect(closedHome)
    #expect(state.activeTabID == a)
    #expect(state.history == historyBefore)
}

@Test("T4-03 「关闭其他标签页」只留目标，⌘⇧T 可逐个找回")
func tabCloseOthersThenReopenOneByOne() throws {
    let home = TestTab(.write)
    var state = makeTabState(home: home)
    let a = state.open(TestTab(.anchor(UUID())))
    let b = state.open(TestTab(.externalFile("/tmp/b.md")))
    let c = state.open(TestTab(.rawArchive))
    let drafts: [UUID: String] = [home.id: "首页草稿"]

    let closedOthers = state.closeOthers(keeping: a, draftFor: { drafts[$0] })
    let closed = try #require(closedOthers)
    #expect(closed.map(\.id) == [home.id, b, c])
    #expect(state.tabs.map(\.id) == [a])
    #expect(state.activeTabID == a)

    var reopenedOrder: [UUID] = []
    var reopenedHomeDraft: String?
    while let outcome = state.reopenLastClosed() {
        guard case .restored(let record) = outcome else {
            Issue.record("关闭其他后不应出现复用已有标签")
            continue
        }
        reopenedOrder.append(record.tab.id)
        if record.tab.id == home.id { reopenedHomeDraft = record.draft }
    }
    #expect(reopenedOrder == [c, b, home.id])
    #expect(reopenedHomeDraft == "首页草稿")
    #expect(Set(state.tabs.map(\.id)) == [home.id, a, b, c])
}

@Test("T4-06 只剩 1 个标签时关闭/关闭其他被拒绝，标签栏不会被掏空")
func tabLastTabGuard() {
    let home = TestTab(.write)
    var state = makeTabState(home: home)

    let closedLast = state.close(home.id, draft: nil)
    #expect(!closedLast)
    let closedOthers = state.closeOthers(keeping: home.id, draftFor: { _ in nil })
    #expect(closedOthers == nil)
    #expect(state.tabs.map(\.id) == [home.id])
    #expect(state.activeTabID == home.id)
    #expect(!state.canReopenClosedTab)
    let reopened = state.reopenLastClosed()
    #expect(reopened == nil)

    // 关闭不存在的标签同样被拒绝
    _ = state.open(TestTab(.rawArchive))
    let closedUnknown = state.close(UUID(), draft: nil)
    #expect(!closedUnknown)
    #expect(state.tabs.count == 2)
}

@Test("T4-06 恢复的锚点标签已重新打开时复用现有标签，不产生重复")
func tabReopenFocusesExistingKind() throws {
    var state = makeTabState()
    let anchorID = UUID()
    let original = state.open(TestTab(.anchor(anchorID)))
    let closedOriginal = state.close(original, draft: nil)
    #expect(closedOriginal)
    let reopenedManually = state.open(TestTab(.anchor(anchorID)))

    let reopenOutcome = state.reopenLastClosed()
    let outcome = try #require(reopenOutcome)
    #expect(outcome == .focusedExisting(reopenedManually))
    #expect(state.tabs.filter { $0.kind == .anchor(anchorID) }.count == 1)
}

@Test("T4-06 已关闭栈最多保留 10 条，丢弃最早的记录")
func tabClosedStackCapacity() {
    let home = TestTab(.write)
    var state = makeTabState(home: home)
    var closedIDs: [UUID] = []
    for _ in 0..<12 {
        let id = state.open(TestTab(.write))
        let didClose = state.close(id, draft: nil)
        #expect(didClose)
        closedIDs.append(id)
    }
    #expect(state.recentlyClosed.count == WorkspaceTabState<TestTab>.closedTabCapacity)
    #expect(state.recentlyClosed.map(\.tab.id) == Array(closedIDs.suffix(10)))
}

// MARK: - T8-05 跨文档切换防串写

/// 复刻 AnchorReviewView 的保存时序：输入后 600ms 防抖保存、切走时取消防抖并立即冲刷，
/// 落盘统一经 `DocumentSaveLedger` 票据（目标文档 ID + 内容快照）写入真实 AnchorStore。
@MainActor
private final class SimulatedAnchorEditor {
    let store: AnchorStore
    var ledger = DocumentSaveLedger<UUID>()
    var persisted: [UUID: String]
    var activeDocumentID: UUID
    var editorText: String
    private var debounceTask: Task<Void, Never>?
    private(set) var inFlightSaves: [Task<Void, Never>] = []
    private(set) var writeLog: [(documentID: UUID, content: String)] = []

    init(store: AnchorStore, persisted: [UUID: String], active: UUID) {
        self.store = store
        self.persisted = persisted
        self.activeDocumentID = active
        self.editorText = persisted[active] ?? ""
    }

    func type(_ text: String, debounce: Duration) {
        editorText = text
        let documentID = activeDocumentID
        ledger.noteDraft(text, for: documentID, persisted: persisted[documentID])
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: debounce)
            guard !Task.isCancelled, let self else { return }
            self.save(documentID: documentID, content: text)
        }
    }

    func switchTo(_ documentID: UUID) {
        debounceTask?.cancel()
        let leaving = activeDocumentID
        if editorText != persisted[leaving] {
            save(documentID: leaving, content: editorText)
        }
        activeDocumentID = documentID
        editorText = ledger.pendingDraft(for: documentID) ?? persisted[documentID] ?? ""
    }

    func save(documentID: UUID, content: String) {
        let ticket = ledger.beginSave(content, for: documentID)
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.store.saveUserEdit(anchorID: ticket.documentID, newContent: ticket.content, recordSnapshot: false)
                self.writeLog.append((ticket.documentID, ticket.content))
                if self.ledger.completeSave(ticket) {
                    self.persisted[ticket.documentID] = ticket.content
                }
            } catch {
                self.ledger.markDirty(ticket.content, for: ticket.documentID)
            }
        }
        inFlightSaves.append(task)
    }

    func drain() async {
        try? await Task.sleep(for: .milliseconds(150))
        for task in inFlightSaves { await task.value }
    }
}

private func makeTwoAnchorVault() async throws -> (VaultLayout, AnchorStore, AnchorDocument, AnchorDocument) {
    let root = try makeTempDirectory("vault")
    let layout = VaultLayout(rootURL: root)
    try layout.ensureDirectoriesExist()
    let store = try AnchorStore(layout: layout)
    let a = try await store.createAnchor(title: "笔记 A", markdown: "# 笔记 A\n\nA 的原文")
    let b = try await store.createAnchor(title: "笔记 B", markdown: "# 笔记 B\n\nB 的原文")
    return (layout, store, a, b)
}

@Test("T8-05 在 A 输入后立即切到 B 再切回 A：B 原文完好，A 新字保留")
@MainActor
func crossDocumentSwitchNeverOverwritesOtherDocument() async throws {
    let (layout, store, a, b) = try await makeTwoAnchorVault()
    defer { try? FileManager.default.removeItem(at: layout.rootURL) }
    let originalA = try await store.readContent(of: a)
    let originalB = try await store.readContent(of: b)

    let editor = SimulatedAnchorEditor(store: store, persisted: [a.id: originalA, b.id: originalB], active: a.id)
    let editedA = originalA + "\n\n刚写下的新段落"
    editor.type(editedA, debounce: .milliseconds(60))

    editor.switchTo(b.id)
    #expect(editor.editorText == originalB)
    editor.switchTo(a.id)
    #expect(editor.editorText == editedA)

    await editor.drain()

    let anchors = try await store.listAnchors()
    let diskA = try await store.readContent(of: try #require(anchors.first { $0.id == a.id }))
    let diskB = try await store.readContent(of: try #require(anchors.first { $0.id == b.id }))
    #expect(diskB == originalB)
    #expect(diskA == editedA)
    #expect(editor.writeLog.allSatisfy { $0.documentID == a.id })
    #expect(editor.ledger.pendingDraft(for: a.id) == nil)
    #expect(editor.ledger.pendingDraft(for: b.id) == nil)
}

@Test("T8-05 防抖保存在切换后触发：按发起时的文档 ID 与内容快照落盘，不读取切换后的编辑器")
@MainActor
func debouncedSaveUsesTicketSnapshotAfterSwitch() async throws {
    let (layout, store, a, b) = try await makeTwoAnchorVault()
    defer { try? FileManager.default.removeItem(at: layout.rootURL) }
    let originalA = try await store.readContent(of: a)
    let originalB = try await store.readContent(of: b)

    let editor = SimulatedAnchorEditor(store: store, persisted: [a.id: originalA, b.id: originalB], active: a.id)
    let editedA = originalA + "\n\nA 的新内容"
    // 视图被复用、切走时未能取消防抖的最坏情况：防抖任务在 B 已激活后才触发
    editor.editorText = editedA
    editor.ledger.noteDraft(editedA, for: a.id, persisted: originalA)
    let lateTicket = editor.ledger.beginSave(editedA, for: a.id)
    editor.activeDocumentID = b.id
    editor.editorText = originalB + "（B 编辑器中的文字）"

    _ = try await store.saveUserEdit(anchorID: lateTicket.documentID, newContent: lateTicket.content, recordSnapshot: false)
    let lateIsLatest = editor.ledger.completeSave(lateTicket)
    #expect(lateIsLatest)

    let anchors = try await store.listAnchors()
    #expect(try await store.readContent(of: try #require(anchors.first { $0.id == b.id })) == originalB)
    #expect(try await store.readContent(of: try #require(anchors.first { $0.id == a.id })) == editedA)
}

@Test("T8-05 同一文档保存乱序完成：旧代次不会把内存内容回滚成旧版本")
func staleSaveCompletionIsRejected() {
    var ledger = DocumentSaveLedger<UUID>()
    let doc = UUID()
    var persisted = "v0"

    ledger.noteDraft("v1", for: doc, persisted: persisted)
    let t1 = ledger.beginSave("v1", for: doc)
    ledger.noteDraft("v2", for: doc, persisted: persisted)
    let t2 = ledger.beginSave("v2", for: doc)

    if ledger.completeSave(t2) { persisted = t2.content }
    if ledger.completeSave(t1) { persisted = t1.content }

    #expect(persisted == "v2")
    #expect(!ledger.isLatest(t1))
    #expect(ledger.pendingDraft(for: doc) == nil)
}

@Test("T8-05 保存期间继续输入的新草稿不会被旧保存清除，其他文档代次互不影响")
func draftTypedDuringSaveSurvives() {
    var ledger = DocumentSaveLedger<String>()
    ledger.noteDraft("A1", for: "a", persisted: "A0")
    let ta = ledger.beginSave("A1", for: "a")
    ledger.noteDraft("A2", for: "a", persisted: "A0")
    let tb = ledger.beginSave("B1", for: "b")

    let aIsLatest = ledger.completeSave(ta)
    #expect(aIsLatest)
    #expect(ledger.pendingDraft(for: "a") == "A2")
    let bIsLatest = ledger.completeSave(tb)
    #expect(bIsLatest)
    #expect(ta.documentID == "a" && tb.documentID == "b")

    ledger.noteDraft("A0", for: "a", persisted: "A0")
    #expect(ledger.pendingDraft(for: "a") == nil)
}

// MARK: - T8-01 外部 .md 原位读写

@Test("T8-01 外部 .md 直接写回原路径，Vault/anchors 不产生副本")
func externalMarkdownWritesInPlace() throws {
    let root = try makeTempDirectory("external")
    defer { try? FileManager.default.removeItem(at: root) }
    let layout = VaultLayout(rootURL: root.appendingPathComponent("Vault", isDirectory: true))
    try layout.ensureDirectoriesExist()
    let outside = root.appendingPathComponent("Projects", isDirectory: true)
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
    let fileURL = outside.appendingPathComponent("readme.md")
    try "# 原始标题\n\n外部原文".write(to: fileURL, atomically: true, encoding: .utf8)

    let anchorsBefore = try FileManager.default.contentsOfDirectory(atPath: layout.anchorsDirectoryURL.path)

    let opened = try #require(ExternalMarkdownFile.canonicalFileURL(for: fileURL))
    #expect(try ExternalMarkdownFile.read(at: opened) == "# 原始标题\n\n外部原文")
    let edited = "# 原始标题\n\n外部原文\n\n原位追加的一行"
    try ExternalMarkdownFile.write(edited, to: opened)

    #expect(try String(contentsOf: fileURL, encoding: .utf8) == edited)
    #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path) == ["readme.md"])
    #expect(try FileManager.default.contentsOfDirectory(atPath: layout.anchorsDirectoryURL.path) == anchorsBefore)
}

@Test("T8-01 路径规范化：.. 片段被折叠，非 file URL 被拒绝")
func externalMarkdownCanonicalURL() throws {
    let url = URL(fileURLWithPath: "/tmp/notes/../notes/a.md")
    #expect(ExternalMarkdownFile.canonicalFileURL(for: url)?.path == "/tmp/notes/a.md")
    #expect(ExternalMarkdownFile.canonicalFileURL(for: try #require(URL(string: "https://example.com/a.md"))) == nil)
}

@Test("条件保存保留外部编辑，重新读取后可正常写回")
func externalMarkdownDoesNotOverwriteNewerDiskContent() throws {
    let root = try makeTempDirectory("conflict")
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appendingPathComponent("conflict.md")
    try ExternalMarkdownFile.write("开始", to: url)
    let opened = try ExternalMarkdownFile.read(at: url)
    try ExternalMarkdownFile.write("外部改动", to: url)
    #expect(throws: MarkdownWriteConflict.self) {
        try ExternalMarkdownFile.write("我的草稿", to: url, replacing: opened)
    }
    #expect(try ExternalMarkdownFile.read(at: url) == "外部改动")
    try ExternalMarkdownFile.write("外部改动\n我的草稿", to: url, replacing: "外部改动")
    #expect(try ExternalMarkdownFile.read(at: url) == "外部改动\n我的草稿")
}

@Test("笔记保存检测到磁盘改动时保留外部版本及历史")
func anchorSaveDoesNotOverwriteNewerDiskContent() async throws {
    let root = try makeTempDirectory("anchor-conflict")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try AnchorStore(layout: VaultLayout(rootURL: root))
    let note = try await store.createAnchor(title: "测试", markdown: "初始正文")
    try ExternalMarkdownFile.write("外部编辑", to: URL(fileURLWithPath: note.filePath))
    await #expect(throws: MarkdownWriteConflict.self) {
        try await store.saveUserEdit(anchorID: note.id, newContent: "草稿", expectedContent: "初始正文")
    }
    #expect(try await store.readContent(of: note) == "外部编辑")
    #expect(try await store.listSnapshots(anchorID: note.id).isEmpty)
}

@Test("T8-01 外部文件不存在时读取抛出明确错误")
func externalMarkdownMissingFileThrows() throws {
    let root = try makeTempDirectory("missing")
    defer { try? FileManager.default.removeItem(at: root) }
    let missing = root.appendingPathComponent("gone.md")

    #expect {
        _ = try ExternalMarkdownFile.read(at: missing)
    } throws: { error in
        (error as? CocoaError)?.code == .fileReadNoSuchFile
    }
}

@Test("T8-01 目录只读时保存抛出明确错误且原文件不被破坏")
func externalMarkdownReadOnlyDirectoryThrows() throws {
    let root = try makeTempDirectory("readonly")
    let fileURL = root.appendingPathComponent("locked.md")
    try "原文".write(to: fileURL, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: root.path)
    defer {
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
        try? FileManager.default.removeItem(at: root)
    }

    #expect(throws: (any Error).self) {
        try ExternalMarkdownFile.write("新内容", to: fileURL)
    }
    #expect(try String(contentsOf: fileURL, encoding: .utf8) == "原文")
}

// MARK: - T6-02 / T6-03 AI 流式请求防重入与切会话隔离

/// 复刻 AppState.sendSidePanelMessage 的闸门用法：流式 chunk、错误与结束回调都先校验令牌。
@MainActor
private final class SimulatedChatPanel {
    struct Message: Equatable {
        let id: UUID
        let isUser: Bool
        var text: String
    }

    struct InFlight {
        let token: StreamingRequestGate.Token
        let assistantID: UUID
    }

    var sessionID = UUID()
    var messages: [Message] = []
    var isBusy = false
    var gate = StreamingRequestGate()

    func send(_ prompt: String) -> InFlight? {
        guard !isBusy, let token = gate.begin() else { return nil }
        messages.append(Message(id: UUID(), isUser: true, text: prompt))
        let assistantID = UUID()
        messages.append(Message(id: assistantID, isUser: false, text: ""))
        isBusy = true
        return InFlight(token: token, assistantID: assistantID)
    }

    func deliver(_ chunk: String, for request: InFlight) {
        guard gate.isCurrent(request.token),
              let idx = messages.firstIndex(where: { $0.id == request.assistantID }) else { return }
        messages[idx].text.append(chunk)
    }

    func fail(_ reason: String, for request: InFlight) {
        if gate.isCurrent(request.token),
           let idx = messages.firstIndex(where: { $0.id == request.assistantID }) {
            messages[idx].text = "执行失败：\(reason)"
        }
        finish(request)
    }

    func finish(_ request: InFlight) {
        if gate.finish(request.token) {
            isBusy = false
        }
    }

    func stop() {
        gate.invalidate()
        isBusy = false
        if let last = messages.indices.last, !messages[last].isUser,
           messages[last].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            messages[last].text = "（已停止生成）"
        }
    }

    func startNewSession() {
        stop()
        sessionID = UUID()
        messages = []
    }
}

@Test("T6-03 连按两次 ↩：第二次发送被拒绝，不产生并发双流")
func streamingGateRejectsDoubleSubmit() throws {
    var gate = StreamingRequestGate()
    let begun = gate.begin()
    let first = try #require(begun)
    let second = gate.begin()
    #expect(second == nil)
    #expect(gate.isBusy)
    let released = gate.finish(first)
    #expect(released)
    #expect(!gate.isBusy)
    let third = gate.begin()
    #expect(third != nil)
}

@Test("T6-02 流式中途停止：保留已吐出文字，迟到 chunk 与错误被静默丢弃")
@MainActor
func streamingStopDropsLateChunks() throws {
    let panel = SimulatedChatPanel()
    let request = try #require(panel.send("帮我总结"))
    #expect(panel.send("重复发送") == nil)

    panel.deliver("第一段", for: request)
    panel.stop()
    panel.deliver("停止后迟到的字", for: request)
    panel.fail("请求已取消", for: request)

    #expect(panel.messages.count == 2)
    #expect(panel.messages[1].text == "第一段")
    #expect(!panel.isBusy)
}

@Test("T6-02 尚未吐字即停止显示（已停止生成），重试可立即发起新请求")
@MainActor
func streamingStopBeforeFirstChunk() throws {
    let panel = SimulatedChatPanel()
    let request = try #require(panel.send("问题"))
    panel.stop()
    #expect(panel.messages.last?.text == "（已停止生成）")

    let retry = try #require(panel.send("问题"))
    panel.deliver("旧请求的迟到回答", for: request)
    panel.deliver("新回答", for: retry)
    #expect(panel.messages.last?.text == "新回答")
}

@Test("T6-03 点 + 新对话：旧请求的迟到 chunk/错误不串写进新会话")
@MainActor
func streamingNewSessionIsolation() throws {
    let panel = SimulatedChatPanel()
    let oldRequest = try #require(panel.send("旧会话问题"))
    panel.deliver("旧回答片段", for: oldRequest)
    let oldSession = panel.sessionID

    panel.startNewSession()
    #expect(panel.sessionID != oldSession)
    #expect(panel.messages.isEmpty)

    let newRequest = try #require(panel.send("新会话问题"))
    panel.deliver("旧回答迟到片段", for: oldRequest)
    panel.fail("旧请求网络错误", for: oldRequest)
    panel.deliver("新回答", for: newRequest)

    #expect(panel.messages.map(\.text) == ["新会话问题", "新回答"])
    #expect(panel.isBusy)
}

@Test("T6-03 旧请求在新请求进行中结束：不得释放新请求的忙碌态（防止双流）")
@MainActor
func staleFinishDoesNotReleaseNewRequest() throws {
    let panel = SimulatedChatPanel()
    let oldRequest = try #require(panel.send("第一问"))
    panel.stop()
    let newRequest = try #require(panel.send("第二问"))

    panel.finish(oldRequest)
    #expect(panel.isBusy)
    #expect(panel.send("第三问") == nil)

    panel.finish(newRequest)
    #expect(!panel.isBusy)
}
