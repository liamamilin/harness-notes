import AppKit
import Foundation
import HarnessCore
import Observation

extension AppState {
    // MARK: - 浏览器标签页导航

    func selectTab(_ id: UUID, recordHistory: Bool = true) {
        guard tabs.contains(where: { $0.id == id }) else { return }
        if activeTabID != id {
            ambientRecallTask?.cancel()
            ambientRelatedNotes = []
            isInlineGhostCompletionActive = false
            isAmbientRelatedPopoverOpen = false
            ambientRecallClaimedCurrentPause = false
        }
        activeTabID = id
        if recordHistory {
            if historyCursor < tabHistory.count - 1 {
                tabHistory = Array(tabHistory.prefix(historyCursor + 1))
            }
            if tabHistory.last != id {
                tabHistory.append(id)
                historyCursor = tabHistory.count - 1
            }
        }
        persistWorkspaceTabs()
    }

    /// 每次点击 `+` 或 `⌘T` 均开启一张全新的独立写作纸张
    func openNewStreamTab() {
        let tab = BrowserTab(kind: .write, title: "写作")
        tabs.append(tab)
        draftsByTabID[tab.id] = ""
        selectTab(tab.id)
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
        if let existing = tabs.first(where: { $0.kind == .rawArchive }) {
            selectTab(existing.id)
            return
        }
        let tab = BrowserTab(kind: .rawArchive, title: "随记")
        tabs.append(tab)
        selectTab(tab.id)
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
            await capture(content: formatted.markdown, source: .clipper)
            showToast(formatted.isStructuredWebClip ? "已将网页摘录存入随记" : "已将剪贴板内容存入随记")
        }
    }

    func openAnchorTab(_ anchor: AnchorDocument) {
        if let existing = tabs.first(where: { $0.kind == .anchor(anchor.id) }) {
            selectTab(existing.id)
            return
        }
        let tab = BrowserTab(kind: .anchor(anchor.id), title: anchor.title)
        tabs.append(tab)
        selectTab(tab.id)
    }

    func openDynamicViewTab(_ view: ViewIntent) {
        if let existing = tabs.first(where: { $0.kind == .dynamicView(view.id) }) {
            selectTab(existing.id)
            return
        }
        let tab = BrowserTab(kind: .dynamicView(view.id), title: view.query)
        tabs.append(tab)
        selectTab(tab.id)
    }

    func openPolicyTab() {
        if let existing = tabs.first(where: { $0.kind == .policy }) {
            selectTab(existing.id)
            return
        }
        let tab = BrowserTab(kind: .policy, title: "AI 偏好")
        tabs.append(tab)
        selectTab(tab.id)
    }

    func openBookmarksManagerTab() {
        if let existing = tabs.first(where: { $0.kind == .bookmarksManager }) {
            selectTab(existing.id)
            return
        }
        let tab = BrowserTab(kind: .bookmarksManager, title: "书签管理")
        tabs.append(tab)
        selectTab(tab.id)
    }

    func openGardeningHubTab(focusingTopicID: UUID? = nil) {
        if let topicID = focusingTopicID {
            focusedTopicClusterID = topicID
            focusedTopicClusterNonce &+= 1
        }
        if let existing = tabs.first(where: { $0.kind == .gardeningHub }) {
            selectTab(existing.id)
            return
        }
        let tab = BrowserTab(kind: .gardeningHub, title: "AI 整理")
        tabs.append(tab)
        selectTab(tab.id)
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
        let standardized = url.standardizedFileURL
        guard standardized.isFileURL else { return }
        let path = standardized.path
        do {
            let content = try String(contentsOf: standardized, encoding: .utf8)
            externalFileContents[path] = content
            if let existing = tabs.first(where: { $0.kind == .externalFile(path) }) {
                selectTab(existing.id)
                return
            }
            let title = standardized.lastPathComponent
            let tab = BrowserTab(kind: .externalFile(path), title: title)
            tabs.append(tab)
            selectTab(tab.id)
        } catch {
            lastErrorMessage = "无法打开外部文件「\(standardized.lastPathComponent)」：\(error.localizedDescription)"
        }
    }

    @discardableResult
    func saveExternalFile(path: String, content: String, isAutoSave: Bool = false) -> Bool {
        let url = URL(fileURLWithPath: path)
        do {
            try content.write(to: url, atomically: true, encoding: .utf8)
            externalFileContents[path] = content
            if dirtyExternalDrafts[path] == content {
                dirtyExternalDrafts.removeValue(forKey: path)
            }
            if !isAutoSave {
                showToast("已保存到原文件：\(url.lastPathComponent)")
            }
            return true
        } catch {
            dirtyExternalDrafts[path] = content
            lastErrorMessage = "保存外部文件失败：\(error.localizedDescription)"
            return false
        }
    }

    func noteExternalDraft(path: String, content: String) {
        if externalFileContents[path] == content {
            dirtyExternalDrafts.removeValue(forKey: path)
        } else {
            dirtyExternalDrafts[path] = content
        }
    }

    func pendingExternalDraft(path: String) -> String? {
        dirtyExternalDrafts[path]
    }

    func noteAnchorDraft(anchorID: UUID, content: String) {
        if anchorContents[anchorID] == content {
            dirtyAnchorDrafts.removeValue(forKey: anchorID)
        } else {
            dirtyAnchorDrafts[anchorID] = content
        }
    }

    func pendingAnchorDraft(anchorID: UUID) -> String? {
        dirtyAnchorDrafts[anchorID]
    }

    /// 退出前调用：等笔记和外部文件写完，再结束进程。
    func flushAllDirtyDocuments() async {
        flushDraftsAndTabsImmediately()
        let anchors = dirtyAnchorDrafts
        for (id, content) in anchors {
            _ = await saveAnchorEdit(anchorID: id, newContent: content, isAutoSave: true)
        }
        let files = dirtyExternalDrafts
        for (path, content) in files {
            _ = saveExternalFile(path: path, content: content, isAutoSave: true)
        }
    }

    func reloadExternalFile(path: String) {
        let url = URL(fileURLWithPath: path)
        do {
            let content = try String(contentsOf: url, encoding: .utf8)
            externalFileContents[path] = content
            dirtyExternalDrafts.removeValue(forKey: path)
            showToast("已从磁盘重新加载 \(url.lastPathComponent)")
        } catch {
            lastErrorMessage = "重新加载失败：\(error.localizedDescription)"
        }
    }

    func revealExternalFileInFinder(path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    func closeTab(_ id: UUID) {
        guard tabs.count > 1, let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        let removedTab = tabs.remove(at: idx)
        let removedDraft = draftsByTabID.removeValue(forKey: id)
        recentlyClosedTabs.append((tab: removedTab, draft: removedDraft))
        if recentlyClosedTabs.count > 10 {
            recentlyClosedTabs.removeFirst(recentlyClosedTabs.count - 10)
        }
        referencedTabIDs.remove(id)
        scheduleDraftAutoSave()
        if activeTabID == id {
            let nextIdx = max(0, idx - 1)
            selectTab(tabs[nextIdx].id, recordHistory: false)
        } else {
            persistWorkspaceTabs()
        }
    }

    var canReopenClosedTab: Bool {
        !recentlyClosedTabs.isEmpty
    }

    func reopenLastClosedTab() {
        guard let last = recentlyClosedTabs.popLast() else { return }
        if let existing = tabs.first(where: { $0.kind == last.tab.kind && last.tab.kind != .write }) {
            selectTab(existing.id)
            return
        }
        tabs.append(last.tab)
        if let draft = last.draft, !draft.isEmpty {
            draftsByTabID[last.tab.id] = draft
            scheduleDraftAutoSave()
        }
        selectTab(last.tab.id)
    }

    func closeOtherTabs(keeping id: UUID) {
        guard tabs.count > 1, let target = tabs.first(where: { $0.id == id }) else { return }
        for tab in tabs where tab.id != id {
            let draft = draftsByTabID.removeValue(forKey: tab.id)
            recentlyClosedTabs.append((tab: tab, draft: draft))
            referencedTabIDs.remove(tab.id)
        }
        if recentlyClosedTabs.count > 10 {
            recentlyClosedTabs.removeFirst(recentlyClosedTabs.count - 10)
        }
        tabs = [target]
        scheduleDraftAutoSave()
        selectTab(target.id, recordHistory: false)
    }

    /// Chrome 级 `⌘1`–`⌘9` 快捷切标签（`⌘9` 固定切至最后一个标签）
    func selectTabAtShortcutIndex(_ oneBasedIndex: Int) {
        guard !tabs.isEmpty else { return }
        if oneBasedIndex == 9 {
            if let last = tabs.last { selectTab(last.id) }
            return
        }
        let idx = oneBasedIndex - 1
        if tabs.indices.contains(idx) {
            selectTab(tabs[idx].id)
        }
    }

    func goBack() {
        guard canGoBack else { return }
        historyCursor -= 1
        let target = tabHistory[historyCursor]
        if tabs.contains(where: { $0.id == target }) {
            selectTab(target, recordHistory: false)
        }
    }

    func goForward() {
        guard canGoForward else { return }
        historyCursor += 1
        let target = tabHistory[historyCursor]
        if tabs.contains(where: { $0.id == target }) {
            selectTab(target, recordHistory: false)
        }
    }

    // MARK: - 悬浮命令栏 (⌘K)

    func toggleCommandPalette() {
        showCommandPalette.toggle()
        if showCommandPalette {
            commandPaletteQuery = ""
            commandPaletteHits = []
        }
    }

    func updateCommandPaletteQuery(_ query: String) async {
        commandPaletteQuery = query
        commandPaletteSearchTask?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let ingestion else {
            commandPaletteHits = []
            return
        }
        let embedder = routerConfig.makeEmbeddingProvider()
        let embeddingModelKey = routerConfig.activeEmbeddingModelKey
        commandPaletteSearchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, let self else { return }
            let hits = (try? await ingestion.hybridSearch(
                query: trimmed,
                embeddingProvider: embedder,
                embeddingModelKey: embeddingModelKey,
                limit: 8
            )) ?? []
            guard !Task.isCancelled else { return }
            let currentTrimmed = self.commandPaletteQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            if currentTrimmed == trimmed {
                self.commandPaletteHits = hits
            }
        }
    }
}
