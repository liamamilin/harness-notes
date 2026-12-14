import AppKit
import Foundation
import HarnessCore
import Observation
import SwiftUI

extension AppState {
    // MARK: - 浏览器标签页导航

    var workspaceTabState: WorkspaceTabState<BrowserTab> {
        WorkspaceTabState(
            tabs: tabs,
            activeTabID: activeTabID,
            history: tabHistory,
            historyCursor: historyCursor,
            recentlyClosed: recentlyClosedTabs
        )
    }

    /// 以 `WorkspaceTabState` 执行一次标签状态迁移并写回各可观察属性；激活标签变化时重置写作期轻提示状态
    @discardableResult
    func mutateTabState<Result>(_ body: (inout WorkspaceTabState<BrowserTab>) -> Result) -> Result {
        var state = workspaceTabState
        let result = body(&state)
        if state.activeTabID != activeTabID {
            ambientRecallTask?.cancel()
            ambientRelatedNotes = []
            isInlineGhostCompletionActive = false
            isAmbientRelatedPopoverOpen = false
            ambientRecallClaimedCurrentPause = false
        }
        if state.tabs != tabs { tabs = state.tabs }
        if state.activeTabID != activeTabID { activeTabID = state.activeTabID }
        if state.history != tabHistory { tabHistory = state.history }
        if state.historyCursor != historyCursor { historyCursor = state.historyCursor }
        if state.recentlyClosed != recentlyClosedTabs { recentlyClosedTabs = state.recentlyClosed }
        return result
    }

    func selectTab(_ id: UUID, recordHistory: Bool = true) {
        guard mutateTabState({ $0.select(id, recordHistory: recordHistory) }) else { return }
        persistWorkspaceTabs()
    }

    /// 打开标签：锚点、外部文件、随记等同类标签已存在时复用并激活，写作纸张每次新建
    func openOrReuseTab(_ tab: BrowserTab) {
        mutateTabState { $0.open(tab) }
        persistWorkspaceTabs()
    }

    /// 每次点击 `+` 或 `⌘T` 均开启一张全新的独立写作纸张
    func openNewStreamTab() {
        let tab = BrowserTab(kind: .write, title: "写作")
        draftsByTabID[tab.id] = ""
        openOrReuseTab(tab)
    }

    func openRawArchiveTab(focusingEntryID: UUID? = nil, entry: RawEntry? = nil) {
        let targetID = entry?.id ?? focusingEntryID
        if let targetID {
            if isSearching || !searchQuery.isEmpty {
                searchQuery = ""
                searchHits = []
                isSearching = false
            }
            if let entry, !entries.contains(where: { $0.id == entry.id }) {
                pinnedHistoricalRawEntry = entry
            } else if entries.contains(where: { $0.id == targetID }) {
                pinnedHistoricalRawEntry = nil
            }
            focusedRawEntryID = targetID
            focusedRawEntryNonce &+= 1
        }
        openOrReuseTab(BrowserTab(kind: .rawArchive, title: "随记"))
    }

    /// 统一剪贴板存入随记入口（主菜单与菜单栏共用）：
    /// 若剪贴板附带 Safari/浏览器 URL，则按固定形状（标题、链接、日期、引用原文）落盘。
    func captureClipboardToRawStream() {
        let pb = NSPasteboard.general
        let plainText = pb.string(forType: .string)

        var extractedURL: String? = pb.string(forType: .URL)
            ?? pb.string(forType: NSPasteboard.PasteboardType("public.url"))
        var extractedTitle: String? = pb.string(forType: NSPasteboard.PasteboardType("public.url-name"))

        // Safari / WebKit 复制网页链接或选区时常写入 WebURLsWithTitlesPboardType = [[urls], [titles]]
        if let list = pb.propertyList(forType: NSPasteboard.PasteboardType("WebURLsWithTitlesPboardType")) as? [[String]] {
            if extractedURL == nil, let firstURL = list.first?.first, !firstURL.isEmpty {
                extractedURL = firstURL
            }
            if (extractedTitle == nil || extractedTitle?.isEmpty == true),
               list.count >= 2,
               let firstTitle = list[1].first,
               !firstTitle.isEmpty {
                extractedTitle = firstTitle
            }
        }

        // Chrome / Arc / Edge 划选文字复制时通常写入 org.chromium.source-url
        if extractedURL == nil,
           let chromiumURL = pb.string(forType: NSPasteboard.PasteboardType("org.chromium.source-url")),
           !chromiumURL.isEmpty {
            extractedURL = chromiumURL
        }

        // Safari 划选文字复制时通常把页面地址写入 com.apple.webarchive 的 WebMainResource.WebResourceURL
        if (extractedURL == nil || extractedTitle == nil),
           let archiveData = pb.data(forType: NSPasteboard.PasteboardType("com.apple.webarchive")) {
            let meta = ClipboardClippingFormatter.extractMetadataFromWebArchive(archiveData)
            if extractedURL == nil { extractedURL = meta.url }
            if extractedTitle == nil { extractedTitle = meta.title }
        }

        // 兜底：从 public.html 片段提取 SourceURL / og:url / canonical 与标题
        if (extractedURL == nil || extractedTitle == nil),
           let html = pb.string(forType: .html) {
            let meta = ClipboardClippingFormatter.extractMetadataFromHTML(html)
            if extractedURL == nil { extractedURL = meta.url }
            if extractedTitle == nil { extractedTitle = meta.title }
        }

        guard let formatted = ClipboardClippingFormatter.format(
            text: plainText,
            url: extractedURL,
            title: extractedTitle
        ) else {
            showToast("剪贴板中暂无可存入的文本")
            return
        }

        Task {
            guard await capture(content: formatted.markdown, source: .clipper) else { return }
            showToast(formatted.isStructuredWebClip ? "已将网页摘录存入随记" : "已将剪贴板内容存入随记")
        }
    }

    func openAnchorTab(_ anchor: AnchorDocument) {
        openOrReuseTab(BrowserTab(kind: .anchor(anchor.id), title: anchor.title))
    }

    func openDynamicViewTab(_ view: ViewIntent) {
        openOrReuseTab(BrowserTab(kind: .dynamicView(view.id), title: view.query))
    }

    func openPolicyTab() {
        openOrReuseTab(BrowserTab(kind: .policy, title: "AI 偏好"))
    }

    func openBookmarksManagerTab() {
        openOrReuseTab(BrowserTab(kind: .bookmarksManager, title: "书签管理"))
    }

    func openGardeningHubTab(focusingTopicID: UUID? = nil) {
        if let topicID = focusingTopicID {
            focusedTopicClusterID = topicID
            focusedTopicClusterNonce &+= 1
        }
        openOrReuseTab(BrowserTab(kind: .gardeningHub, title: "AI 整理"))
    }

    // MARK: - 原位打开外部 Markdown 文件（不复制进 Vault，直接读写原路径）

    func openExternalMarkdownFileWithPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = "原位打开"
        panel.message = "直接原位打开本地 Markdown 文件编辑并保存回原路径（不会复制进 Vault）"
        if panel.runModal() == .OK {
            for url in panel.urls {
                openExternalMarkdownFile(at: url)
            }
        }
    }

    func openExternalMarkdownFile(at url: URL) {
        guard let standardized = ExternalMarkdownFile.canonicalFileURL(for: url) else { return }
        let path = standardized.path
        do {
            if externalDraftLedger.pendingDraft(for: path) == nil {
                externalFileContents[path] = try ExternalMarkdownFile.read(at: standardized)
            }
            openOrReuseTab(BrowserTab(kind: .externalFile(path), title: standardized.lastPathComponent))
        } catch {
            lastErrorMessage = "无法打开外部文件「\(standardized.lastPathComponent)」：\(error.localizedDescription)"
        }
    }

    @discardableResult
    func saveExternalFile(path: String, content: String, isAutoSave: Bool = false) -> Bool {
        let url = URL(fileURLWithPath: path)
        do {
            guard let baseline = externalFileContents[path] else { throw MarkdownWriteConflict() }
            try ExternalMarkdownFile.write(content, to: url, replacing: baseline)
            externalFileContents[path] = content
            externalDraftLedger.clearDraft(for: path, ifMatching: content)
            externalConflicts.remove(path)
            if !isAutoSave {
                showToast("已保存到原文件：\(url.lastPathComponent)")
            }
            return true
        } catch is MarkdownWriteConflict {
            externalDraftLedger.markDirty(content, for: path)
            externalConflicts.insert(path)
            return false
        } catch {
            externalDraftLedger.markDirty(content, for: path)
            lastErrorMessage = "保存外部文件失败：\(error.localizedDescription)"
            return false
        }
    }

    func noteExternalDraft(path: String, content: String) {
        externalDraftLedger.noteDraft(content, for: path, persisted: externalFileContents[path])
    }

    func pendingExternalDraft(path: String) -> String? {
        externalDraftLedger.pendingDraft(for: path)
    }

    func noteAnchorDraft(anchorID: UUID, content: String) {
        anchorSaveLedger.noteDraft(content, for: anchorID, persisted: anchorContents[anchorID])
    }

    func pendingAnchorDraft(anchorID: UUID) -> String? {
        anchorSaveLedger.pendingDraft(for: anchorID)
    }

    /// 退出前调用：等笔记和外部文件写完，再结束进程。
    func flushAllDirtyDocuments() async -> Bool {
        guard await flushDraftsAndTabsImmediately(showError: true) else { return false }
        let anchorDrafts = anchorSaveLedger.pendingDrafts
        for (id, content) in anchorDrafts {
            _ = await saveAnchorEdit(anchorID: id, newContent: content, isAutoSave: true)
        }
        let files = externalDraftLedger.pendingDrafts
        for (path, content) in files {
            _ = saveExternalFile(path: path, content: content, isAutoSave: true)
        }
        if let failed = anchorSaveLedger.pendingDrafts.keys.first,
           let anchor = anchors.first(where: { $0.id == failed }) {
            openAnchorTab(anchor)
            return false
        }
        if let failed = externalDraftLedger.pendingDrafts.keys.first {
            openExternalMarkdownFile(at: URL(fileURLWithPath: failed))
            return false
        }
        return anchorSaveLedger.pendingDrafts.isEmpty
    }

    @discardableResult
    func reloadExternalFile(path: String, afterExport: Bool = false) -> Bool {
        let url = URL(fileURLWithPath: path)
        if externalDraftLedger.pendingDraft(for: path) != nil && !afterExport {
            let confirmation = NSAlert()
            confirmation.messageText = "载入磁盘版本？"
            confirmation.informativeText = "这会丢弃当前尚未保存的草稿。"
            confirmation.addButton(withTitle: "保留草稿")
            confirmation.addButton(withTitle: "载入磁盘版本")
            guard confirmation.runModal() == .alertSecondButtonReturn else { return false }
        }
        do {
            let content = try ExternalMarkdownFile.read(at: url)
            externalFileContents[path] = content
            externalDraftLedger.discardDraft(for: path)
            externalConflicts.remove(path)
            showToast("已从磁盘重新加载 \(url.lastPathComponent)")
            return true
        } catch {
            lastErrorMessage = "重新加载失败：\(error.localizedDescription)"
            return false
        }
    }

    func exportConflictDraft(_ content: String, original: URL) -> Bool {
        let panel = NSSavePanel()
        panel.directoryURL = original.deletingLastPathComponent()
        panel.nameFieldStringValue = original.deletingPathExtension().lastPathComponent + "-草稿.md"
        panel.prompt = "另存草稿"
        guard panel.runModal() == .OK, let destination = panel.url else { return false }
        guard destination.resolvingSymlinksInPath() != original.resolvingSymlinksInPath() else {
            lastErrorMessage = "请选择另一个文件名，以保留磁盘上的版本。"
            return false
        }
        do {
            try ExternalMarkdownFile.write(content, to: destination)
            showToast("已另存草稿：\(destination.lastPathComponent)")
            return true
        } catch {
            lastErrorMessage = "另存草稿失败：\(error.localizedDescription)"
            return false
        }
    }

    func revealExternalFileInFinder(path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    func closeTab(_ id: UUID) {
        let removedDraft = draftsByTabID[id]
        guard mutateTabState({ $0.close(id, draft: removedDraft) }) else { return }
        draftsByTabID.removeValue(forKey: id)
        referencedTabIDs.remove(id)
        scheduleDraftAutoSave()
        persistWorkspaceTabs()
    }

    var canReopenClosedTab: Bool {
        !recentlyClosedTabs.isEmpty
    }

    func reopenLastClosedTab() {
        guard let outcome = mutateTabState({ $0.reopenLastClosed() }) else { return }
        if case .restored(let record) = outcome, let draft = record.draft, !draft.isEmpty {
            draftsByTabID[record.tab.id] = draft
            scheduleDraftAutoSave()
        }
        persistWorkspaceTabs()
    }

    func closeOtherTabs(keeping id: UUID) {
        let drafts = draftsByTabID
        guard let closed = mutateTabState({ $0.closeOthers(keeping: id, draftFor: { drafts[$0] }) }) else { return }
        for tab in closed {
            draftsByTabID.removeValue(forKey: tab.id)
            referencedTabIDs.remove(tab.id)
        }
        scheduleDraftAutoSave()
        persistWorkspaceTabs()
    }

    /// Chrome 级 `⌘1`–`⌘9` 快捷切标签（`⌘9` 固定切至最后一个标签）
    func selectTabAtShortcutIndex(_ oneBasedIndex: Int) {
        if let id = workspaceTabState.tabID(atShortcutIndex: oneBasedIndex) {
            selectTab(id)
        }
    }

    func goBack() {
        if mutateTabState({ $0.goBack() }) {
            persistWorkspaceTabs()
        }
    }

    func goForward() {
        if mutateTabState({ $0.goForward() }) {
            persistWorkspaceTabs()
        }
    }

    // MARK: - 悬浮命令栏 (⌘K)

    var commandPaletteCurrentEpoch: CommandPaletteQueryEpoch {
        CommandPaletteQueryEpoch(generation: commandPaletteQueryGeneration, query: commandPaletteQuery)
    }

    var commandPaletteRawHitsSelectable: Bool {
        CommandPaletteAsyncGate.canActivate(
            entryEpoch: commandPaletteHitsEpoch,
            currentEpoch: commandPaletteCurrentEpoch
        )
    }

    func toggleCommandPalette() {
        if showCommandPalette {
            showCommandPalette = false
            return
        }
        let window = NSApp.keyWindow
        commandPalettePreviousResponder = window?.firstResponder as? NSView
        commandPaletteOriginTab = activeTabID
        window?.makeFirstResponder(nil)
        commandPaletteQuery = ""
        commandPaletteQueryGeneration &+= 1
        commandPaletteHits = []
        commandPaletteHitsEpoch = nil
        commandPaletteAnchorHits = []
        commandPaletteIsSearching = false
        showCommandPalette = true
    }

    func restoreFocusAfterCommandPalette() {
        defer {
            commandPaletteOriginTab = nil
            commandPalettePreviousResponder = nil
        }
        guard commandPaletteOriginTab == activeTabID,
              let window = NSApp.keyWindow, let previous = commandPalettePreviousResponder,
              previous.window === window else { return }
        window.makeFirstResponder(previous)
    }

    /// TextField Binding setter 入口：同一次更新写入查询、抬升代次并清空旧结果；仅检索进异步任务。
    func applyCommandPaletteQuery(_ query: String) {
        // 回车提交可能会再次写入相同文本。保留当前结果，供回车动作打开。
        guard query != commandPaletteQuery else { return }
        commandPaletteSearchTask?.cancel()
        commandPaletteQuery = query
        commandPaletteQueryGeneration &+= 1
        commandPaletteHits = []
        commandPaletteHitsEpoch = nil
        commandPaletteAnchorHits = []
        commandPaletteIsSearching = false

        let epoch = commandPaletteCurrentEpoch
        let trimmed = epoch.query
        guard !trimmed.isEmpty else { return }

        commandPaletteAnchorHits = CommandPaletteAnchorSearch.match(
            anchors: anchors,
            contents: anchorContents,
            query: trimmed,
            queryEpoch: epoch
        )

        guard let ingestion else { return }

        // 普通 ⌘K 只走本机关键词；异步检索不得再抬升代次
        commandPaletteIsSearching = true
        let generation = epoch.generation
        commandPaletteSearchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, let self else { return }
            let hits = (try? await ingestion.hybridSearch(
                query: trimmed,
                embeddingProvider: nil,
                embeddingModelKey: nil,
                limit: 8
            )) ?? []
            guard !Task.isCancelled else { return }
            let produced = CommandPaletteQueryEpoch(generation: generation, query: trimmed)
            let current = self.commandPaletteCurrentEpoch
            if CommandPaletteAsyncGate.commitAsyncHitsIfCurrent(producedFor: produced, current: current) {
                self.commandPaletteHits = CommandPaletteRawHit.wrap(hits, queryEpoch: produced)
                self.commandPaletteHitsEpoch = produced
                self.commandPaletteIsSearching = false
            }
        }
    }

    /// 兼容旧异步入口：转发到同步 Binding 入口。
    func updateCommandPaletteQuery(_ query: String) async {
        applyCommandPaletteQuery(query)
    }

    var commandPaletteQueryBinding: Binding<String> {
        Binding(
            get: { self.commandPaletteQuery },
            set: { self.applyCommandPaletteQuery($0) }
        )
    }

    @discardableResult
    func activateCommandPaletteAnchor(hit: CommandPaletteAnchorHit) -> Bool {
        let current = commandPaletteCurrentEpoch
        guard CommandPaletteAsyncGate.canActivate(entryEpoch: hit.queryEpoch, currentEpoch: current) else {
            return false
        }
        guard let doc = anchors.first(where: { $0.id == hit.documentID }) else { return false }
        showCommandPalette = false
        openAnchorTab(doc)
        return true
    }

    /// 应用实际的随记激活入口：核对该条目自身的代次与 ID 是否仍属于当前结果。
    @discardableResult
    func activateCommandPaletteRawHit(_ hit: CommandPaletteRawHit) -> Bool {
        let current = commandPaletteCurrentEpoch
        let currentIDs = Set(commandPaletteHits.map(\.entryID))
        guard CommandPaletteRawHit.canActivate(
            entry: hit,
            currentEpoch: current,
            currentEntryIDs: currentIDs
        ) else {
            return false
        }
        showCommandPalette = false
        openRawArchiveTab(focusingEntryID: hit.entryID, entry: hit.entry)
        return true
    }
}
