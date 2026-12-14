import AppKit
import Foundation
import HarnessCore
import Observation

extension AppState {
    // MARK: - Bootstrap & Vault

    func bootstrapVault() async {
        let layout = VaultLayout(
            rootURL: URL(fileURLWithPath: vaultPath, isDirectory: true),
            useExternalCacheIndex: useExternalCacheIndex
        )
        if vaultLayout.rootURL != layout.rootURL {
            startNewChatSession()
            chatSessions = []
            QuickCaptureController.shared.closeForVaultSwitch()
        }
        self.vaultLayout = layout
        do {
            try layout.ensureDirectoriesExist()
            let rawStore = try RawStreamStore(layout: layout)
            let index = try DatabaseManager.openSearchIndex(at: layout.databaseFileURL)
            let db = index.database
            let policyStore = try PolicyStore(layout: layout)
            let anchorStore = try AnchorStore(layout: layout)
            let bookmarkStore = try BookmarkStore(layout: layout)
            let draftStore = try DraftStore(layout: layout)
            let assetStore = try AssetStore(layout: layout)
            let ingestion = IngestionActor(rawStore: rawStore, database: db)
            let compiler = ViewCompilerActor(database: db, policyStore: policyStore, anchorStore: anchorStore)
            let gardening = try GardeningActor(
                layout: layout,
                rawStore: rawStore,
                database: db,
                policyStore: policyStore,
                anchorStore: anchorStore
            )

            self.rawStore = rawStore
            self.database = db
            self.policyStore = policyStore
            self.anchorStore = anchorStore
            self.bookmarkStore = bookmarkStore
            self.draftStore = draftStore
            self.assetStore = assetStore
            self.ingestion = ingestion
            self.viewCompiler = compiler
            self.gardeningActor = gardening

            self.isSearchIndexTemporary = index.isTemporary
            if let indexedEntries = try? await ingestion.syncIndexFromRawStream() {
                self.entries = indexedEntries
            } else {
                self.entries = try await rawStore.readAll()
            }
            self.searchIndexNeedsRebuild = await ingestion.indexNeedsRebuild
            self.policy = try await policyStore.loadPolicy()
            var loadedCompletion = (try? await policyStore.loadCompletionSettings()) ?? .default
            // 一次性迁移：仅「记忆关联」风格默认带入历史随记，其余内置风格不再每次触发都检索并注入记忆（直接省 token 与延迟）
            if !UserDefaults.standard.bool(forKey: "HarnessNotes.completionDefaults.v2") {
                for idx in loadedCompletion.styles.indices where loadedCompletion.styles[idx].isBuiltIn {
                    loadedCompletion.styles[idx].useVaultMemory = loadedCompletion.styles[idx].id == "memory_weave"
                }
                UserDefaults.standard.set(true, forKey: "HarnessNotes.completionDefaults.v2")
                try? await policyStore.saveCompletionSettings(loadedCompletion)
            }
            // 一次性迁移：应用低延迟与省 Token 补全默认参数（防抖 300ms、最大输入 1024 tokens、最大输出 64 tokens）
            if !UserDefaults.standard.bool(forKey: "HarnessNotes.completionTokenDelayOpt.v3") {
                loadedCompletion.debounceMilliseconds = 300
                loadedCompletion.maxPromptTokens = 1024
                loadedCompletion.maxOutputTokens = 64
                UserDefaults.standard.set(true, forKey: "HarnessNotes.completionTokenDelayOpt.v3")
                try? await policyStore.saveCompletionSettings(loadedCompletion)
            }
            // 一次性迁移：升级内置补全风格为高认知增量 Prompt（保留用户自定义风格），默认切至「认知拓宽」
            if !UserDefaults.standard.bool(forKey: "HarnessNotes.completionCognitivePrompt.v4") {
                let customStyles = loadedCompletion.styles.filter { !$0.isBuiltIn }
                loadedCompletion.styles = CompletionStyleProfile.builtInPresets + customStyles
                if loadedCompletion.activeStyleID == "concise_continue" || !loadedCompletion.styles.contains(where: { $0.id == loadedCompletion.activeStyleID }) {
                    loadedCompletion.activeStyleID = "cognitive_expand"
                }
                UserDefaults.standard.set(loadedCompletion.activeStyleID, forKey: "HarnessNotes.completionActiveStyleID")
                UserDefaults.standard.set(true, forKey: "HarnessNotes.completionCognitivePrompt.v4")
                try? await policyStore.saveCompletionSettings(loadedCompletion)
            }
            // 一次性迁移：移除 FIM 时代的 64/128 输出 Token 硬限制，默认切至 2048 输入 + 不限制输出（用户可在设置里自由填写）
            if !UserDefaults.standard.bool(forKey: "HarnessNotes.completionChatNative.v5") {
                if loadedCompletion.maxPromptTokens == 1024 {
                    loadedCompletion.maxPromptTokens = 2048
                }
                if loadedCompletion.maxOutputTokens == 64 || loadedCompletion.maxOutputTokens == 128 {
                    loadedCompletion.maxOutputTokens = 0
                }
                UserDefaults.standard.set(true, forKey: "HarnessNotes.completionChatNative.v5")
                try? await policyStore.saveCompletionSettings(loadedCompletion)
            }
            // 当前选中的补全风格同时镜像到本机偏好，保证重启后绝不回退到默认
            if let mirroredID = UserDefaults.standard.string(forKey: "HarnessNotes.completionActiveStyleID"),
               loadedCompletion.styles.contains(where: { $0.id == mirroredID }) {
                loadedCompletion.activeStyleID = mirroredID
            }
            self.completionSettings = loadedCompletion
            self.steeringHistory = try await policyStore.loadSteeringHistory()
            self.anchors = try await anchorStore.listAnchors()
            self.proposals = try await anchorStore.listProposals()
            self.savedViews = try await anchorStore.listSavedViews()
            self.topicClusters = (try? await gardening.loadTopics()) ?? []
            self.socraticInsights = (try? await gardening.loadInsights()) ?? []
            self.gardeningRuns = (try? await gardening.loadRunReports()) ?? []

            for anchor in anchors {
                if let content = try? await anchorStore.readContent(of: anchor) {
                    anchorContents[anchor.id] = content
                }
            }
            for view in savedViews {
                if let cited = try? await rawStore.read(ids: view.citedRawIDs) {
                    viewRecalledEntries[view.id] = cited
                }
            }

            // 恢复未提交的写作草稿与上次打开的全部标签页（Chrome 级会话恢复，绝不丢进度）
            let restoredDrafts = (try? await draftStore.loadDrafts()) ?? []
            for draft in restoredDrafts {
                draftsByTabID[draft.id] = draft.content
            }

            if tabs.count == 1,
               tabs[0].kind == .write,
               (draftsByTabID[tabs[0].id] ?? "").isEmpty {
                if let savedSession = loadWorkspaceTabsSession(), !savedSession.tabs.isEmpty {
                    var validTabs = savedSession.tabs.compactMap { tab -> BrowserTab? in
                        var copy = tab
                        switch tab.kind {
                        case .anchor(let id):
                            guard let doc = anchors.first(where: { $0.id == id }) else { return nil }
                            copy.title = doc.title
                            return copy
                        case .dynamicView(let id):
                            guard let view = savedViews.first(where: { $0.id == id }) else { return nil }
                            copy.title = view.query
                            return copy
                        case .write:
                            if let draftText = draftsByTabID[tab.id] {
                                copy.title = Self.draftTitle(from: draftText)
                            }
                            return copy
                        case .externalFile(let path):
                            guard FileManager.default.fileExists(atPath: path),
                                  let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
                            externalFileContents[path] = text
                            copy.title = URL(fileURLWithPath: path).lastPathComponent
                            return copy
                        default:
                            return copy
                        }
                    }
                    let restoredIDs = Set(validTabs.map(\.id))
                    validTabs += restoredDrafts.filter { !restoredIDs.contains($0.id) }.map {
                        BrowserTab(id: $0.id, kind: .write, title: Self.draftTitle(from: $0.content))
                    }
                    if !validTabs.isEmpty {
                        tabs = validTabs
                        activeTabID = validTabs.contains(where: { $0.id == savedSession.activeTabID })
                            ? savedSession.activeTabID
                            : validTabs[0].id
                        tabHistory = [activeTabID]
                        historyCursor = 0
                    }
                } else {
                    var initialTabs: [BrowserTab] = []
                    for draft in restoredDrafts {
                        initialTabs.append(BrowserTab(
                            id: draft.id,
                            kind: .write,
                            title: Self.draftTitle(from: draft.content)
                        ))
                    }
                    // 若首次升级恢复且有近期编辑的受保护笔记，自动一起打开方便无缝接续
                    if let recentAnchor = anchors.sorted(by: { $0.updatedAt > $1.updatedAt }).first {
                        initialTabs.append(BrowserTab(kind: .anchor(recentAnchor.id), title: recentAnchor.title))
                    }
                    if !initialTabs.isEmpty {
                        tabs = initialTabs
                        activeTabID = initialTabs.last!.id
                        tabHistory = [activeTabID]
                        historyCursor = 0
                    }
                }
            }

            await syncBookmarksFromStore()
            loadChatSessions()
            await refreshEmbeddingStats()
            syncEmbeddingSendAuthority()
            // 远程后端须明确授权历史补建；本机后端可静默补齐。
            if CloudEmbeddingSendGate.allows(
                .historyBackfill,
                consent: cloudEmbeddingConsent,
                config: routerConfig,
                vaultPath: vaultPath
            ) {
                Task { await backfillEmbeddingsSilently() }
            }
            startPeriodicGardeningLoop()
            startFileWatcher(layout: layout)
            self.lastErrorMessage = nil
        } catch {
            self.lastErrorMessage = "初始化 Vault 失败：\(error.localizedDescription)"
        }
    }

    func toggleExternalCacheIndex(_ enabled: Bool) async {
        useExternalCacheIndex = enabled
        UserDefaults.standard.set(enabled, forKey: "HarnessNotes.useExternalCacheIndex")
        await bootstrapVault()
        showToast(enabled ? "已开启同步友好模式：SQLite 索引已移至本机缓存" : "SQLite 索引已切回 Vault 根目录")
    }

    func refreshEmbeddingStats() async {
        guard let ingestion else { return }
        let layout = vaultLayout
        let model = routerConfig.activeEmbeddingModelKey
        let count = (try? await ingestion.embeddedCount(forModelKey: model)) ?? 0
        guard vaultLayout == layout, self.ingestion === ingestion, routerConfig.activeEmbeddingModelKey == model else { return }
        embeddedEntryCount = count
    }

    func backfillEmbeddingsSilently(showCompletionToast: Bool = false) async {
        guard let ingestion, !isBackfillingEmbeddings else { return }
        guard let prepared = await prepareEmbeddingSend(for: .historyBackfill) else {
            if showCompletionToast {
                if needsCloudEmbeddingConsent {
                    showToast("尚未授权远程向量发送；请先在「语义搜索」中确认授权")
                } else if CloudEmbeddingSendGate.requiresExplicitConsent(config: routerConfig),
                          cloudEmbeddingConsent?.allowHistoryBackfill != true {
                    showToast("当前授权不含历史随记补建；可重新授权并勾选历史补建")
                }
            }
            return
        }
        isBackfillingEmbeddings = true
        defer { isBackfillingEmbeddings = false }

        let key = prepared.modelKey
        let authority = embeddingSendAuthority
        let binding = prepared.binding
        let permit = EmbeddingCommitPermit(authority: authority, binding: binding)
        do {
            let added = try await ingestion.backfillMissingEmbeddings(
                provider: prepared.provider,
                modelKey: key,
                shouldSendNext: { authority.allows(binding) },
                commitPermit: permit
            )
            embeddedEntryCount = (try? await ingestion.embeddedCount(forModelKey: key)) ?? embeddedEntryCount
            if showCompletionToast {
                showToast(added > 0 ? "已完成 \(added) 条原始流的语义向量化（共 \(embeddedEntryCount)/\(entries.count)）" : "所有原始流均已完成语义向量化")
            }
        } catch {
            if showCompletionToast {
                lastErrorMessage = "向量化失败：\(error.localizedDescription)"
            }
        }
    }

    func rebuildAllEmbeddings() async {
        guard let ingestion else { return }
        guard await prepareEmbeddingSend(for: .historyBackfill) != nil else {
            if needsCloudEmbeddingConsent {
                showToast("尚未授权远程向量发送；请先在「语义搜索」中确认授权")
            }
            return
        }
        do {
            try await ingestion.clearAllVectors()
            embeddedEntryCount = 0
            await backfillEmbeddingsSilently(showCompletionToast: true)
        } catch {
            lastErrorMessage = "清空向量失败：\(error.localizedDescription)"
        }
    }

    private func syncBookmarksFromStore() async {
        guard let bookmarkStore else { return }
        let fileExists = FileManager.default.fileExists(atPath: vaultLayout.bookmarksFileURL.path)
        var snapshot = (try? await bookmarkStore.load()) ?? BookmarksSnapshot()
        guard self.bookmarkStore === bookmarkStore else { return }

        // 清理无效父分组/环路与已失效的目标
        let originalSnapshot = snapshot
        _ = BookmarkStore.sanitizeHierarchy(&snapshot)
        let validFolderIDs = Set(snapshot.folders.map(\.id))
        var cleaned: [BookmarkEntry] = []
        for var entry in snapshot.entries {
            if let fid = entry.folderID, !validFolderIDs.contains(fid) {
                entry.folderID = nil
            }
            switch entry.target {
            case .anchor(let id):
                guard anchors.contains(where: { $0.id == id }) else { continue }
                cleaned.append(entry)
            case .dynamicView(let id):
                guard savedViews.contains(where: { $0.id == id }) else { continue }
                cleaned.append(entry)
            }
        }
        snapshot.entries = cleaned

        // 首次初始化且尚无 bookmarks.json 时，自动创建 2 个示范书签分组，方便用户直观理解书签夹能力
        if !fileExists && snapshot.folders.isEmpty && snapshot.entries.isEmpty {
            let defaultFolders = [
                BookmarkFolder(name: "核心项目"),
                BookmarkFolder(name: "思考与研究")
            ]
            snapshot.folders = defaultFolders
            if let firstAnchor = anchors.first {
                snapshot.entries.append(
                    BookmarkEntry(
                        title: firstAnchor.title,
                        target: .anchor(firstAnchor.id),
                        folderID: defaultFolders[0].id
                    )
                )
            }
            try? await bookmarkStore.save(snapshot)
        } else if snapshot != originalSnapshot {
            try? await bookmarkStore.save(snapshot)
        }

        guard self.bookmarkStore === bookmarkStore else { return }
        bookmarkFolders = snapshot.folders
        bookmarkEntries = snapshot.entries
    }

    func switchVaultFolder(to url: URL) async {
        guard !isSwitchingVault else { return }
        isSwitchingVault = true
        defer { isSwitchingVault = false }
        let candidate = VaultLayout(rootURL: url, useExternalCacheIndex: useExternalCacheIndex)
        do {
            try candidate.ensureDirectoriesExist()
            let candidateAnchors = try AnchorStore(layout: candidate)
            _ = try await candidateAnchors.listAnchors()
        } catch {
            lastErrorMessage = "无法打开所选资料库。\(error.localizedDescription)"
            return
        }
        guard await flushAllDirtyDocuments(), await flushDraftsAndTabsImmediately(showError: true) else { return }
        vaultPath = url.path
        UserDefaults.standard.set(vaultPath, forKey: "HarnessNotes.vaultPath")
        anchorContents = [:]
        anchorSaveLedger = DocumentSaveLedger()
        anchorSaveJobs = [:]
        anchorConflicts = []
        lastAutoSnapshotAtByAnchor = [:]
        lastInternalWriteAt = .distantPast
        viewRecalledEntries = [:]
        compilingViewIDs = []
        viewCompilationErrors = [:]
        gardeningJob?.cancel()
        gardeningJob = nil
        gardeningStage = nil
        draftsByTabID = [:]
        commandPaletteQuery = ""
        commandPaletteQueryGeneration &+= 1
        commandPaletteHits = []
        commandPaletteHitsEpoch = nil
        commandPaletteAnchorHits = []
        commandPaletteIsSearching = false
        commandPaletteSearchTask?.cancel()
        searchQuery = ""
        searchHits = []
        isSearching = false
        // 换 Vault：与撤销同一失效入口，同步抬高代次后再发布新路径。
        let seq = nextEmbeddingAuthorityPublishSeq()
        _ = embeddingSendAuthority.invalidate(seq: seq)
        syncEmbeddingSendAuthority()
        let home = BrowserTab(kind: .write, title: "写作")
        tabs = [home]
        activeTabID = home.id
        tabHistory = [home.id]
        historyCursor = 0
        await bootstrapVault()
        if lastErrorMessage == nil { showToast("已切换资料库：\(url.lastPathComponent)") }
    }

    func loadDemoVault() async {
        guard let ingestion, let anchorStore, let policyStore else { return }
        do {
            try await DemoVaultSeeder.seedDemoContent(
                ingestion: ingestion,
                anchorStore: anchorStore,
                policyStore: policyStore
            )
            await bootstrapVault()
            if let firstAnchor = anchors.first {
                if !bookmarkEntries.contains(where: { $0.target == .anchor(firstAnchor.id) }) {
                    await upsertBookmark(
                        title: firstAnchor.title,
                        target: .anchor(firstAnchor.id),
                        folderID: bookmarkFolders.first?.id
                    )
                }
                openAnchorTab(firstAnchor)
            }
            showToast("已加载示例数据：受保护笔记已加入书签，含修改建议待审阅")
        } catch {
            lastErrorMessage = "载入演示库失败：\(error.localizedDescription)"
        }
    }

    func rebuildIndex() async {
        guard let ingestion else { return }
        do {
            entries = try await ingestion.syncIndexFromRawStream()
            showToast("已重新索引 \(entries.count) 条随记")
        } catch {
            lastErrorMessage = "重建索引失败：\(error.localizedDescription)"
        }
        searchIndexNeedsRebuild = await ingestion.indexNeedsRebuild
    }

    func revealVaultInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([vaultLayout.rootURL])
    }

    // MARK: - 多草稿状态管理与自动暂存

    func draftText(forTab tabID: UUID) -> String {
        draftsByTabID[tabID] ?? ""
    }

    func updateDraft(_ text: String, forTab tabID: UUID) {
        draftsByTabID[tabID] = text
        if let idx = tabs.firstIndex(where: { $0.id == tabID && $0.kind == .write }) {
            tabs[idx].title = Self.draftTitle(from: text)
        }
        scheduleDraftAutoSave()
    }

    func scheduleDraftAutoSave() {
        let previous = draftSaveTask
        previous?.cancel()
        let snapshot = pendingWritingDrafts()
        let store = draftStore
        draftSaveTask = Task {
            try? await Task.sleep(for: .milliseconds(350))
            await previous?.value
            guard !Task.isCancelled else { return }
            try? await store?.saveDrafts(snapshot)
        }
    }

    private func pendingWritingDrafts() -> [SavedDraft] {
        tabs
            .filter { $0.kind == .write }
            .compactMap { tab in
                let text = draftsByTabID[tab.id] ?? ""
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                return SavedDraft(id: tab.id, content: text, updatedAt: Date())
            }
    }

    @discardableResult
    func flushDraftsAndTabsImmediately(showError: Bool = false) async -> Bool {
        persistWorkspaceTabs()
        let job = draftSaveTask
        job?.cancel()
        await job?.value
        let snapshot = pendingWritingDrafts()
        do {
            guard let draftStore else {
                if snapshot.isEmpty { return true }
                throw CocoaError(.fileWriteUnknown)
            }
            try await draftStore.saveDrafts(snapshot)
            return true
        } catch {
            guard !snapshot.isEmpty else { return true }
            if showError { lastErrorMessage = "写作草稿暂时无法保存。草稿仍在写作页。\(error.localizedDescription)" }
            return false
        }
    }

    func persistWorkspaceTabs() {
        guard !tabs.isEmpty else { return }
        let session = WorkspaceTabsSession(tabs: tabs, activeTabID: activeTabID)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        if let data = try? encoder.encode(session) {
            try? data.write(to: vaultLayout.workspaceTabsFileURL, options: .atomic)
        }
    }

    private func loadWorkspaceTabsSession() -> WorkspaceTabsSession? {
        guard let data = try? Data(contentsOf: vaultLayout.workspaceTabsFileURL) else { return nil }
        return try? JSONDecoder().decode(WorkspaceTabsSession.self, from: data)
    }

    static func draftTitle(from text: String) -> String {
        let firstLine = text
            .components(separatedBy: .newlines)
            .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }?
            .replacingOccurrences(of: "#", with: "")
            .trimmingCharacters(in: .whitespaces) ?? ""
        guard !firstLine.isEmpty else { return "写作" }
        return String(firstLine.prefix(14))
    }

    // MARK: - 附件图片落盘与解析

    func saveImageAsset(data: Data, fileExtension: String = "png") async -> String? {
        guard let assetStore else { return nil }
        do {
            let relativePath = try await assetStore.saveAsset(data: data, fileExtension: fileExtension)
            guard self.assetStore === assetStore else { return nil }
            showToast("图片已归档至 \(relativePath)")
            return relativePath
        } catch {
            guard self.assetStore === assetStore else { return nil }
            lastErrorMessage = "保存图片失败：\(error.localizedDescription)"
            return nil
        }
    }

    func resolveAssetURL(for path: String) -> URL? {
        if let assetStore {
            return assetStore.resolveURL(for: path)
        }
        return AssetStore.resolveRelativeURL(path, inside: vaultLayout.rootURL)
    }

    // MARK: - FSEvents 外部文件热监听（兼容 VS Code / Obsidian / 终端编辑）

    private func startFileWatcher(layout: VaultLayout) {
        fileWatcher?.stop()
        let watcher = VaultFileWatcher(layout: layout) { [weak self] event in
            Task { @MainActor [weak self] in
                guard let self, self.vaultLayout == layout else { return }
                await self.handleExternalVaultChange(event)
            }
        }
        watcher.start()
        self.fileWatcher = watcher
    }

    private func handleExternalVaultChange(_ event: VaultFileWatcher.ChangeEvent) async {
        let layout = vaultLayout
        if event.contains(.proposals), let anchorStore,
           let current = try? await anchorStore.listProposals(), self.anchorStore === anchorStore {
            proposals = current
        }
        if event.contains(.raw), let rawStore,
           let current = try? await rawStore.readAll(), self.rawStore === rawStore {
            var merged = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var changed = false
            var replaced = false
            for entry in current {
                if let previous = merged[entry.id] {
                    guard entry.createdAt > previous.createdAt else { continue }
                    replaced = true
                }
                merged[entry.id] = entry
                changed = true
            }
            if changed {
                entries = merged.values.sorted { $0.createdAt > $1.createdAt }
                if let ingestion {
                    if replaced {
                        _ = try? await ingestion.syncIndexFromRawStream()
                    } else {
                        try? await ingestion.warmIndex()
                    }
                    let needsRebuild = await ingestion.indexNeedsRebuild
                    guard self.ingestion === ingestion else { return }
                    searchIndexNeedsRebuild = needsRebuild
                }
                let query = searchQuery
                if !query.isEmpty { await performSearch(query) }
            }
        }
        guard vaultLayout == layout else { return }
        var reloadedAny = false
        if event.contains(.anchors), Date().timeIntervalSince(lastInternalWriteAt) >= 1.2, let anchorStore {
            if let list = try? await anchorStore.listAnchors(), self.anchorStore === anchorStore {
                anchors = list
                for doc in list {
                    if pendingAnchorDraft(anchorID: doc.id) == nil,
                       let diskText = try? await anchorStore.readContent(of: doc),
                       self.anchorStore === anchorStore,
                       pendingAnchorDraft(anchorID: doc.id) == nil,
                       anchorContents[doc.id] != diskText {
                        anchorContents[doc.id] = diskText
                        reloadedAny = true
                    }
                }
            }
        }
        guard vaultLayout == layout else { return }
        if event.contains(.policy) {
            if let policyStore, let latestPolicy = try? await policyStore.loadPolicy(),
               self.policyStore === policyStore, latestPolicy != policy {
                policy = latestPolicy
                reloadedAny = true
            }
            if vaultLayout == layout { await syncBookmarksFromStore() }
        }
        if reloadedAny, vaultLayout == layout {
            showToast("检测到外部编辑器改动，已自动热重载")
        }
    }

    // MARK: - Markdown 批量导入与导出

    func importMarkdownWithPanel(mode: MarkdownImportMode) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.prompt = mode == .asRawEntries ? "导入为随记" : "导入为受保护笔记"
        panel.message = "选择单个或多个 .md 文件，或直接选择整个 Obsidian / Notion 导出的 Markdown 文件夹。"
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            let urls = panel.urls
            Task { await performMarkdownImport(urls: urls, mode: mode) }
        }
    }

    func performMarkdownImport(urls: [URL], mode: MarkdownImportMode) async {
        guard let ingestion, let anchorStore, let bookmarkStore else { return }
        let layout = vaultLayout
        func isCurrentVault() -> Bool {
            vaultLayout == layout && self.ingestion === ingestion
                && self.anchorStore === anchorStore && self.bookmarkStore === bookmarkStore
        }
        lastInternalWriteAt = Date()
        do {
            let prepared = await resolvedPreparedEmbedding(for: .newEntryIndexing, ingestion: ingestion)
            guard isCurrentVault() else { return }
            let report = try await MarkdownTransfer.importURLs(
                urls,
                mode: mode,
                ingestion: ingestion,
                anchorStore: anchorStore,
                bookmarkStore: bookmarkStore,
                assetStore: assetStore,
                embeddingProvider: prepared?.provider,
                embeddingModelKey: prepared?.modelKey,
                commitPermit: prepared.map { embeddingCommitPermit(for: $0) }
            )
            guard isCurrentVault() else { return }
            let latestEntries = try await ingestion.recentEntries(limit: 200)
            let latestAnchors = try await anchorStore.listAnchors()
            guard isCurrentVault() else { return }
            entries = latestEntries
            anchors = latestAnchors
            for doc in latestAnchors where anchorContents[doc.id] == nil {
                let content = (try? await anchorStore.readContent(of: doc)) ?? ""
                guard isCurrentVault() else { return }
                if anchorContents[doc.id] == nil { anchorContents[doc.id] = content }
            }
            await syncBookmarksFromStore()
            guard isCurrentVault() else { return }
            loadChatSessions()
            await refreshEmbeddingStats()
            guard isCurrentVault() else { return }

            if report.importedCount == 0 {
                showToast("未发现可导入的 .md / .txt 文件")
            } else {
                var message: String
                if let folder = report.createdFolderName {
                    message = "已导入 \(report.importedCount) 篇笔记并归入书签分组「\(folder)」"
                } else {
                    let kindLabel = mode == .asRawEntries ? "随记" : "受保护笔记"
                    message = "已成功导入 \(report.importedCount) 篇\(kindLabel)"
                }
                if !report.unresolvedReferences.isEmpty {
                    message += "；\(report.unresolvedReferences.count) 处引用未能迁移"
                    let preview = report.unresolvedReferences.prefix(3).map {
                        "\(($0.sourceFile as NSString).lastPathComponent) → \($0.reference)（\($0.reason)）"
                    }.joined(separator: "；")
                    lastErrorMessage = "导入时有引用未迁移：\(preview)"
                }
                showToast(message)
            }
        } catch {
            guard isCurrentVault() else { return }
            lastErrorMessage = "导入 Markdown 失败：\(error.localizedDescription)"
        }
    }

    func exportMarkdownWithPanel(defaultTitle: String, markdown: String) {
        let panel = NSSavePanel()
        let safeName = defaultTitle.replacingOccurrences(of: "/", with: "-")
        panel.nameFieldStringValue = safeName.hasSuffix(".md") ? safeName : "\(safeName).md"
        panel.prompt = "导出 Markdown"
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try MarkdownTransfer.exportMarkdown(markdown, to: url)
                showToast("已导出至 \(url.lastPathComponent)")
            } catch {
                lastErrorMessage = "导出失败：\(error.localizedDescription)"
            }
        }
    }

    func copyMarkdownToPasteboard(_ markdown: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(markdown, forType: .string)
        showToast("已复制 Markdown 到剪贴板")
    }

    func copyRichTextToPasteboard(_ markdown: String) {
        let html = MarkdownInlinePatcher.markdownToRichHTML(markdown)
        let pb = NSPasteboard.general
        pb.clearContents()
        if let htmlData = html.data(using: .utf8) {
            pb.setData(htmlData, forType: .html)
            if let attr = try? NSAttributedString(
                data: htmlData,
                options: [
                    .documentType: NSAttributedString.DocumentType.html,
                    .characterEncoding: String.Encoding.utf8.rawValue
                ],
                documentAttributes: nil
            ), let rtfData = try? attr.data(
                from: NSRange(location: 0, length: attr.length),
                documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]
            ) {
                pb.setData(rtfData, forType: .rtf)
            }
        }
        pb.setString(markdown, forType: .string)
        showToast("已复制为富文本（可直接粘贴至飞书/邮件）")
    }
}
