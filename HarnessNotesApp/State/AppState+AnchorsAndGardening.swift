import AppKit
import Foundation
import HarnessCore
import Observation

extension AppState {
    // MARK: - 写入原始流 & Hybrid 检索

    @discardableResult
    func capture(content: String, source: EntrySource = .quickCapture, showError: Bool = true) async -> Bool {
        await capture(RawEntry(content: content, source: source), showError: showError)
    }

    @discardableResult
    func capture(_ draft: RawEntry, deduplicateByID: Bool = false, showError: Bool = true) async -> Bool {
        guard let ingestion else {
            if showError { lastErrorMessage = "资料库暂不可用，暂时无法存入随记。" }
            return false
        }
        guard !draft.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        do {
            let prepared = await resolvedPreparedEmbedding(for: .newEntryIndexing, ingestion: ingestion)
            guard self.ingestion === ingestion else { return false }
            let entry = try await ingestion.ingest(
                draft,
                deduplicateByID: deduplicateByID,
                embeddingProvider: prepared?.provider,
                embeddingModelKey: prepared?.modelKey,
                commitPermit: prepared.map { embeddingCommitPermit(for: $0) }
            )
            let needsRebuild = await ingestion.indexNeedsRebuild
            guard self.ingestion === ingestion else { return true }
            let isNewEntry = !entries.contains(where: { $0.id == entry.id })
            if isNewEntry { entries.insert(entry, at: 0) }
            searchIndexNeedsRebuild = needsRebuild
            if !searchQuery.isEmpty {
                let query = searchQuery
                Task { await performSearch(query) }
            }
            Task {
                try? await Task.sleep(for: .milliseconds(600))
                await refreshEmbeddingStats()
            }
            // 累积满 3 条新碎片且非 manual 模式时，自动静默触发一次后台园艺调谐
            if isNewEntry { capturesSinceLastGarden += 1 }
            if capturesSinceLastGarden >= 3 && policy.reviewCadence != "manual" {
                capturesSinceLastGarden = 0
                Task { await runGardeningNow(trigger: "threshold", silent: true) }
            }
            showToast("已存入随记")
            return true
        } catch {
            if showError { lastErrorMessage = "写入失败：\(error.localizedDescription)" }
            return false
        }
    }

    func performSearch(_ query: String) async {
        searchQuery = query
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            isSearching = false
            searchHits = []
            return
        }
        guard let ingestion else { return }
        isSearching = true
        defer {
            if searchQuery == query { isSearching = false }
        }
        do {
            let prepared = await resolvedPreparedEmbedding(for: .queryEmbed, ingestion: ingestion)
            guard self.ingestion === ingestion, searchQuery == query else { return }
            let hits = try await ingestion.hybridSearch(
                query: trimmed,
                embeddingProvider: prepared?.provider,
                embeddingModelKey: prepared?.modelKey,
                limit: 40
            )
            guard searchQuery == query, self.ingestion === ingestion else { return }
            searchHits = hits
        } catch {
            guard searchQuery == query else { return }
            lastErrorMessage = "检索失败：\(error.localizedDescription)"
        }
    }

    // MARK: - 锚点文档写作、自动保存、选中即 AI 改写与版本历史

    func handleSelectionAIAction(
        selectedText: String,
        action: SelectionAIAction,
        anchorID: UUID?
    ) async {
        let excerpt = selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !excerpt.isEmpty else { return }

        openAISidePanelConsideringSuggestionsRail()
        sidePanelSection = .chat

        if aiAgentMode == .auto, let anchorID, action != .askAI,
           let anchor = anchors.first(where: { $0.id == anchorID }) {
            // 受保护笔记内选中改写：直接通过 Harness 工具定向生成针对该段落的行内红删绿增修改建议（单次调用、零延迟）
            let directive: String
            switch action {
            case .polish:
                directive = "请对以下选中段落进行语言润色，让表达更清晰自然、专业克制，保留原意。"
            case .tighten:
                directive = "请精简以下选中段落，去除冗余废话，保留核心信息与关键论点。"
            case .critique:
                directive = "请检查以下选中段落的论证漏洞或隐含前提，并给出补强后的改写版本。"
            case .askAI:
                directive = "请分析以下段落。"
            }

            let instruction = """
            \(directive)
            请务必针对下面这段原文生成 replace 模式的精准修改建议（original_quote 需与原文精确一致）：
            「\(excerpt)」
            """
            await sendSidePanelSelectionEdit(
                anchor: anchor,
                instruction: instruction,
                label: "[\(action.rawValue)] 「\(String(excerpt.prefix(80)))」"
            )
            return
        }

        // 写作页或「问 AI」：结合本地随记在右侧 AI 侧边栏流式回复
        switch action {
        case .polish:
            sidePanelInput = "请帮我润色下面这段文字，直接给出更清晰、更有力度的改写版本：\n\n「\(excerpt)」"
        case .tighten:
            sidePanelInput = "请帮我把下面这段文字精简一半左右，保留最核心的意思：\n\n「\(excerpt)」"
        case .critique:
            sidePanelInput = "请站在批判性思考者的角度，对下面这段观点提出 2–3 个尖锐反例或潜在漏洞：\n\n「\(excerpt)」"
        case .askAI:
            sidePanelInput = "结合我过去的随记与上下文，帮我展开分析或补充下面这段内容：\n\n「\(excerpt)」"
        }
        await sendSidePanelMessage()
    }

    func submitAnchorEditSuggestion(for anchor: AnchorDocument, instruction: String) async -> AgentToolExecutionResult {
        let toolName = "propose_anchor_edit"
        guard let viewCompiler, let anchorStore, let markdown = anchorContents[anchor.id] else {
            return AgentToolExecutionResult(toolName: toolName, ok: false, summary: "无法读取目标笔记", output: "")
        }
        let route = routerConfig.reasoningRoute
        let prepared = await resolvedPreparedEmbedding(for: .queryEmbed, ingestion: ingestion)
        do {
            let proposal = try await viewCompiler.proposeAnchorInlineEdit(
                anchor: anchor, currentMarkdown: markdown, instruction: instruction,
                provider: routerConfig.makeLLMProvider(for: route), model: route.model,
                embeddingProvider: prepared?.provider,
                embeddingModelKey: prepared?.modelKey,
                requiresStructuredEdit: true
            )
            let latestProposals = try await anchorStore.listProposals()
            guard self.anchorStore === anchorStore else { throw CancellationError() }
            proposals = latestProposals
            return AgentToolExecutionResult(
                toolName: toolName, ok: true,
                summary: "已为「\(anchor.title)」生成 \(proposal.pendingHunkCount) 处修改建议",
                output: "原文未改动。可通过回复中的「查看修改建议」打开审阅。",
                proposalID: proposal.id
            )
        } catch {
            return AgentToolExecutionResult(
                toolName: toolName, ok: false, summary: "未生成修改建议", output: error.localizedDescription
            )
        }
    }

    func applyDirectAnchorEdit(for anchor: AnchorDocument, instruction: String) async -> AgentToolExecutionResult {
        let toolName = "apply_anchor_edit"
        guard let viewCompiler, let anchorStore, let baseline = anchorContents[anchor.id] else {
            return AgentToolExecutionResult(toolName: toolName, ok: false, summary: "无法读取目标笔记", output: "")
        }
        let route = routerConfig.reasoningRoute
        do {
            guard pendingAnchorDraft(anchorID: anchor.id) == nil, anchorSaveJobs[anchor.id] == nil else {
                throw MarkdownWriteConflict()
            }
            guard let updated = try await viewCompiler.prepareDirectAnchorEdit(
                anchor: anchor, currentMarkdown: baseline, instruction: instruction,
                provider: routerConfig.makeLLMProvider(for: route), model: route.model
            ) else {
                return AgentToolExecutionResult(toolName: toolName, ok: false, summary: "模型未提出实际改动", output: "")
            }
            try Task.checkCancellation()
            guard self.anchorStore === anchorStore,
                  pendingAnchorDraft(anchorID: anchor.id) == nil, anchorSaveJobs[anchor.id] == nil,
                  anchorContents[anchor.id] == baseline else { throw MarkdownWriteConflict() }
            lastInternalWriteAt = Date()
            let saved = try await anchorStore.agentWrite(
                anchorID: anchor.id, newContent: updated, expectedContent: baseline
            )
            if self.anchorStore === anchorStore, let index = anchors.firstIndex(where: { $0.id == saved.id }) {
                anchors[index] = saved
                anchorContents[saved.id] = updated
                syncAnchorTitleEverywhere(anchorID: saved.id, title: saved.title)
                recordExternalAuthorshipDiff(docID: saved.id, oldText: baseline, newText: updated, source: .ai)
            }
            return AgentToolExecutionResult(
                toolName: toolName, ok: true, summary: "已直接修改「\(saved.title)」",
                output: "正文已保存。修改前的内容可在笔记「历史」中恢复。"
            )
        } catch is MarkdownWriteConflict {
            return AgentToolExecutionResult(
                toolName: toolName, ok: false, summary: "未写入笔记",
                output: "笔记有未保存或较新的修改。请保存或检查磁盘内容后重试。"
            )
        } catch {
            return AgentToolExecutionResult(
                toolName: toolName, ok: false, summary: "未写入笔记", output: error.localizedDescription
            )
        }
    }

    @discardableResult
    func saveAnchorEdit(anchorID: UUID, newContent: String, isAutoSave: Bool = false) async -> Bool {
        guard let anchorStore else { return false }
        noteAnchorDraft(anchorID: anchorID, content: newContent)
        let ticket = anchorSaveLedger.beginSave(newContent, for: anchorID)
        let precedingSave = anchorSaveJobs[anchorID]
        let job = Task {
            _ = await precedingSave?.value
            guard self.anchorStore === anchorStore, anchorSaveLedger.isLatest(ticket) else { return false }
            defer {
                if self.anchorStore === anchorStore, anchorSaveLedger.isLatest(ticket) { anchorSaveJobs[anchorID] = nil }
            }
            return await writeAnchorDraft(ticket, to: anchorStore, isAutoSave: isAutoSave)
        }
        anchorSaveJobs[anchorID] = job
        return await job.value
    }

    private func writeAnchorDraft(
        _ ticket: DocumentSaveLedger<UUID>.Ticket,
        to anchorStore: AnchorStore,
        isAutoSave: Bool
    ) async -> Bool {
        guard self.anchorStore === anchorStore else { return false }
        let anchorID = ticket.documentID
        guard let baseline = anchorContents[anchorID] else {
            anchorConflicts.insert(anchorID)
            return false
        }
        if isAutoSave && baseline == ticket.content {
            anchorSaveLedger.clearDraft(for: anchorID, ifMatching: ticket.content)
            return true
        }

        // 自动保存默认不频繁产生快照（每 5 分钟最多留 1 份），手动 ⌘S 每次均留档
        let shouldSnapshot: Bool
        if isAutoSave {
            let last = lastAutoSnapshotAtByAnchor[anchorID] ?? .distantPast
            shouldSnapshot = Date().timeIntervalSince(last) >= 300
        } else {
            shouldSnapshot = true
        }

        lastInternalWriteAt = Date()
        do {
            let updated = try await anchorStore.saveUserEdit(
                anchorID: ticket.documentID,
                newContent: ticket.content,
                syncTitleFromHeading: true,
                snapshotReason: isAutoSave ? "自动保存快照" : "手动保存前",
                recordSnapshot: shouldSnapshot,
                expectedContent: baseline
            )
            guard self.anchorStore === anchorStore else { return false }
            let isLatestSave = anchorSaveLedger.completeSave(ticket)
            anchorContents[anchorID] = ticket.content
            anchorConflicts.remove(anchorID)
            if shouldSnapshot && isAutoSave {
                lastAutoSnapshotAtByAnchor[anchorID] = Date()
            }
            let latestAnchors = try await anchorStore.listAnchors()
            guard self.anchorStore === anchorStore else { return false }
            anchors = latestAnchors
            if isLatestSave {
                syncAnchorTitleEverywhere(anchorID: anchorID, title: updated.title)
            }
            if !isAutoSave {
                showToast("笔记已保存")
            }
            return true
        } catch is MarkdownWriteConflict {
            guard self.anchorStore === anchorStore else { return false }
            anchorConflicts.insert(anchorID)
            return false
        } catch {
            guard self.anchorStore === anchorStore else { return false }
            lastErrorMessage = "保存笔记失败：\(error.localizedDescription)"
            return false
        }
    }

    func exportAnchorConflictDraft(anchorID: UUID) async -> Bool {
        guard let anchorStore,
              let anchor = anchors.first(where: { $0.id == anchorID }),
              let draft = pendingAnchorDraft(anchorID: anchorID),
              exportConflictDraft(draft, original: URL(fileURLWithPath: anchor.filePath)) else { return false }
        do {
            let disk = try await anchorStore.readContent(of: anchor)
            guard self.anchorStore === anchorStore, pendingAnchorDraft(anchorID: anchorID) == draft else { return false }
            anchorSaveLedger.discardDraft(for: anchorID)
            anchorConflicts.remove(anchorID)
            anchorContents[anchorID] = disk
            return true
        } catch {
            guard self.anchorStore === anchorStore else { return false }
            lastErrorMessage = "草稿已另存。原笔记暂时无法打开：\(error.localizedDescription)"
            return false
        }
    }

    func listAnchorSnapshots(anchorID: UUID) async -> [AnchorSnapshot] {
        guard let anchorStore else { return [] }
        return (try? await anchorStore.listSnapshots(anchorID: anchorID)) ?? []
    }

    func restoreAnchorSnapshot(anchorID: UUID, snapshotID: UUID) async {
        guard let anchorStore else { return }
        lastInternalWriteAt = Date()
        do {
            let (updated, restoredContent) = try await anchorStore.restoreSnapshot(anchorID: anchorID, snapshotID: snapshotID)
            let latestAnchors = try await anchorStore.listAnchors()
            guard self.anchorStore === anchorStore else { return }
            anchors = latestAnchors
            anchorContents[anchorID] = restoredContent
            syncAnchorTitleEverywhere(anchorID: anchorID, title: updated.title)
            showToast("已恢复到选定历史版本（恢复前内容已自动留档）")
        } catch {
            guard self.anchorStore === anchorStore else { return }
            lastErrorMessage = "恢复历史版本失败：\(error.localizedDescription)"
        }
    }

    @discardableResult
    func createNewAnchorDocument(
        title: String? = nil,
        content: String? = nil,
        bookmarkFolderID: UUID? = nil,
        sourceRawEntryID: UUID? = nil
    ) async -> AnchorDocument? {
        guard let anchorStore else {
            lastErrorMessage = "资料库暂不可用，暂时无法存为笔记。"
            return nil
        }
        let resolvedTitle = title ?? nextDefaultAnchorTitle()
        let body = content ?? "# \(resolvedTitle)\n\n"
        do {
            let doc = try await anchorStore.createAnchor(
                title: resolvedTitle,
                markdown: body,
                isLocked: true,
                sourceRawEntryID: sourceRawEntryID
            )
            let latestAnchors = try await anchorStore.listAnchors()
            guard self.anchorStore === anchorStore else { return nil }
            anchors = latestAnchors
            anchorContents[doc.id] = body
            if let folderID = bookmarkFolderID {
                await upsertBookmark(title: doc.title, target: .anchor(doc.id), folderID: folderID)
            }
            guard self.anchorStore === anchorStore else { return nil }
            openAnchorTab(doc)
            showToast("已存为受保护笔记「\(doc.title)」")
            return doc
        } catch {
            guard self.anchorStore === anchorStore else { return nil }
            lastErrorMessage = "创建笔记失败：\(error.localizedDescription)"
            return nil
        }
    }

    func renameAnchor(anchorID: UUID, newTitle: String) async {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let anchorStore else { return }
        do {
            let updated = try await anchorStore.renameAnchor(anchorID: anchorID, newTitle: trimmed)
            let latestAnchors = try await anchorStore.listAnchors()
            guard self.anchorStore === anchorStore else { return }
            anchors = latestAnchors
            if let content = try? await anchorStore.readContent(of: updated) {
                guard self.anchorStore === anchorStore else { return }
                anchorContents[anchorID] = content
            }
            guard self.anchorStore === anchorStore else { return }
            syncAnchorTitleEverywhere(anchorID: anchorID, title: updated.title)
            showToast("已重命名为「\(updated.title)」")
        } catch {
            guard self.anchorStore === anchorStore else { return }
            lastErrorMessage = "重命名失败：\(error.localizedDescription)"
        }
    }

    func deleteAnchor(anchorID: UUID) async {
        guard let anchorStore else { return }
        let bookmarkStore = self.bookmarkStore
        let title = anchors.first { $0.id == anchorID }?.title ?? "受保护笔记"
        do {
            try await anchorStore.deleteAnchor(anchorID: anchorID)
            let latestAnchors = try await anchorStore.listAnchors()
            guard self.anchorStore === anchorStore else { return }
            anchors = latestAnchors
            let latestProposals = try await anchorStore.listProposals()
            guard self.anchorStore === anchorStore else { return }
            proposals = latestProposals
            anchorContents.removeValue(forKey: anchorID)
            if let bookmarkStore {
                let snapshot = try await bookmarkStore.removeEntries(forTarget: .anchor(anchorID))
                guard self.anchorStore === anchorStore else { return }
                guard self.bookmarkStore === bookmarkStore else { return }
                bookmarkFolders = snapshot.folders
                bookmarkEntries = snapshot.entries
            }

            if let openTab = tabs.first(where: { $0.kind == .anchor(anchorID) }) {
                if tabs.count == 1 {
                    let fallback = BrowserTab(kind: .write, title: "写作")
                    tabs = [fallback]
                    activeTabID = fallback.id
                } else {
                    closeTab(openTab.id)
                }
            }
            showToast("已删除笔记「\(title)」")
        } catch {
            guard self.anchorStore === anchorStore else { return }
            lastErrorMessage = "删除笔记失败：\(error.localizedDescription)"
        }
    }

    private func syncAnchorTitleEverywhere(anchorID: UUID, title: String) {
        for idx in tabs.indices where tabs[idx].kind == .anchor(anchorID) {
            tabs[idx].title = title
        }
        if let entry = bookmarkEntries.first(where: { $0.target == .anchor(anchorID) }),
           entry.title != title {
            Task {
                await renameBookmarkEntry(entry.id, newTitle: title, silent: true)
            }
        }
    }

    private func nextDefaultAnchorTitle() -> String {
        let existingTitles = Set(anchors.map(\.title))
        var n = 1
        while existingTitles.contains("新笔记 \(n)") {
            n += 1
        }
        return "新笔记 \(n)"
    }

    func toggleAnchorLock(_ id: UUID) async {
        guard let anchorStore, let doc = anchors.first(where: { $0.id == id }) else { return }
        do {
            _ = try await anchorStore.setLocked(anchorID: id, isLocked: !doc.isLocked)
            let latestAnchors = try await anchorStore.listAnchors()
            guard self.anchorStore === anchorStore else { return }
            anchors = latestAnchors
        } catch {
            guard self.anchorStore === anchorStore else { return }
            lastErrorMessage = "切换锁定状态失败：\(error.localizedDescription)"
        }
    }

    func acceptHunk(proposalID: UUID, hunkID: UUID, editedProposedText: String? = nil) async {
        guard let anchorStore else { return }
        lastInternalWriteAt = Date()
        do {
            let (updatedAnchor, _) = try await anchorStore.acceptHunk(
                proposalID: proposalID,
                hunkID: hunkID,
                editedProposedText: editedProposedText
            )
            let latestAnchors = try await anchorStore.listAnchors()
            guard self.anchorStore === anchorStore else { return }
            anchors = latestAnchors
            let latestProposals = try await anchorStore.listProposals()
            guard self.anchorStore === anchorStore else { return }
            proposals = latestProposals
            if let content = try? await anchorStore.readContent(of: updatedAnchor) {
                guard self.anchorStore === anchorStore else { return }
                let previous = anchorContents[updatedAnchor.id] ?? ""
                anchorContents[updatedAnchor.id] = content
                recordExternalAuthorshipDiff(
                    docID: updatedAnchor.id,
                    oldText: previous,
                    newText: content,
                    source: editedProposedText == nil ? .ai : .human
                )
            }
            guard self.anchorStore === anchorStore else { return }
            showToast(editedProposedText == nil ? "✓ 已接受该处修改建议" : "✓ 已保存微调并接受该处修改建议")
        } catch {
            guard self.anchorStore === anchorStore else { return }
            lastErrorMessage = "接受修改失败：\(error.localizedDescription)"
        }
    }

    func rejectHunk(proposalID: UUID, hunkID: UUID) async {
        guard let anchorStore else { return }
        do {
            _ = try await anchorStore.rejectHunk(proposalID: proposalID, hunkID: hunkID)
            let latestProposals = try await anchorStore.listProposals()
            guard self.anchorStore === anchorStore else { return }
            proposals = latestProposals
            showToast("已拒绝该处建议，原文保持不变")
        } catch {
            guard self.anchorStore === anchorStore else { return }
            lastErrorMessage = "拒绝建议失败：\(error.localizedDescription)"
        }
    }

    func acceptAllPendingHunks(forAnchor anchorID: UUID) async {
        let targets = proposals.filter { $0.targetAnchorID == anchorID && $0.pendingHunkCount > 0 }
        guard let anchorStore else { return }
        lastInternalWriteAt = Date()
        do {
            let previousAll = anchorContents[anchorID] ?? ""
            for p in targets {
                guard self.anchorStore === anchorStore else { return }
                let (updatedAnchor, _) = try await anchorStore.acceptProposal(id: p.id)
                if let content = try? await anchorStore.readContent(of: updatedAnchor) {
                    guard self.anchorStore === anchorStore else { return }
                    anchorContents[updatedAnchor.id] = content
                }
            }
            guard self.anchorStore === anchorStore else { return }
            if let latestAll = anchorContents[anchorID] {
                recordExternalAuthorshipDiff(docID: anchorID, oldText: previousAll, newText: latestAll, source: .ai)
            }
            let latestAnchors = try await anchorStore.listAnchors()
            guard self.anchorStore === anchorStore else { return }
            anchors = latestAnchors
            let latestProposals = try await anchorStore.listProposals()
            guard self.anchorStore === anchorStore else { return }
            proposals = latestProposals
            showToast("已接受全部修改建议")
        } catch {
            guard self.anchorStore === anchorStore else { return }
            if let refreshed = try? await anchorStore.listProposals(), self.anchorStore === anchorStore {
                proposals = refreshed
            }
            guard self.anchorStore === anchorStore else { return }
            lastErrorMessage = "批量接受失败：\(error.localizedDescription)"
        }
    }

    func rejectAllPendingHunks(forAnchor anchorID: UUID) async {
        let targets = proposals.filter { $0.targetAnchorID == anchorID && $0.pendingHunkCount > 0 }
        guard let anchorStore else { return }
        do {
            for p in targets {
                guard self.anchorStore === anchorStore else { return }
                _ = try await anchorStore.rejectProposal(id: p.id)
            }
            let latestProposals = try await anchorStore.listProposals()
            guard self.anchorStore === anchorStore else { return }
            proposals = latestProposals
            showToast("已拒绝全部修改建议")
        } catch {
            guard self.anchorStore === anchorStore else { return }
            lastErrorMessage = "批量拒绝失败：\(error.localizedDescription)"
        }
    }

    // MARK: - 后台自主园艺（GardeningActor 调谐循环 & 全量重编）

    func startPeriodicGardeningLoop() {
        periodicGardeningTask?.cancel()
        guard policy.reviewCadence != "manual" else { return }
        // 每 30 分钟检查一次是否达到 reviewCadence（daily=24h / weekly=7d）
        periodicGardeningTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1800))
                guard !Task.isCancelled, let self else { break }
                let interval: TimeInterval = self.policy.reviewCadence == "weekly" ? 7 * 86400 : 86400
                let lastRun = self.gardeningRuns.first?.completedAt ?? .distantPast
                if Date().timeIntervalSince(lastRun) >= interval, !self.entries.isEmpty {
                    await self.runGardeningNow(trigger: "scheduled", silent: true)
                }
            }
        }
    }

    @discardableResult
    func runGardeningNow(trigger: String = "manual", silent: Bool = false) async -> Bool {
        await performGardening(trigger: trigger, rebuild: false, silent: silent)
    }

    func rebuildCompiledKnowledgeNow() async {
        _ = await performGardening(trigger: "rebuild", rebuild: true, silent: false)
    }

    func cancelGardening() {
        gardeningJob?.cancel()
        showToast("正在停止整理")
    }

    private func performGardening(trigger: String, rebuild: Bool, silent: Bool) async -> Bool {
        guard let gardeningActor, gardeningJob == nil else { return false }
        let route = routerConfig.reasoningRoute
        let provider = routerConfig.makeLLMProvider(for: route)
        let prepared = await resolvedPreparedEmbedding(for: .queryEmbed, ingestion: ingestion)
        let embedder = prepared?.provider
        let embeddingKey = prepared?.modelKey
        let onStage: @Sendable (GardeningStage) async -> Void = { [weak self] stage in
            await MainActor.run {
                guard let self, self.gardeningActor === gardeningActor else { return }
                self.gardeningStage = stage
            }
        }
        let job = Task {
            if rebuild {
                return try await gardeningActor.rebuildCompiledKnowledge(
                    provider: provider, model: route.model, embeddingProvider: embedder,
                    embeddingModelKey: embeddingKey, onStage: onStage
                )
            }
            return try await gardeningActor.runReconciliationCycle(
                trigger: trigger, provider: provider, model: route.model, embeddingProvider: embedder,
                embeddingModelKey: embeddingKey, onStage: onStage
            )
        }
        gardeningJob = job
        defer {
            if self.gardeningActor === gardeningActor {
                gardeningJob = nil
                gardeningStage = nil
            }
        }
        do {
            let report = try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
            guard self.gardeningActor === gardeningActor else { return false }
            await reloadGardeningArtifacts()
            if !silent {
                showToast("整理完成 · \(report.topicsGenerated) 个自动主题 · \(report.insightsGenerated) 条思考提醒 · \(report.proposalsGenerated) 条建议")
            }
            return true
        } catch {
            guard self.gardeningActor === gardeningActor else { return false }
            await reloadGardeningArtifacts()
            if error is CancellationError {
                if !silent { showToast("整理已停止。已完成的结果仍可查看。") }
            } else if !silent {
                lastErrorMessage = "整理失败：\(error.localizedDescription)"
            }
            return false
        }
    }

    func updateInsightStatus(_ id: UUID, status: InsightStatus) async {
        guard let gardeningActor else { return }
        if let updated = try? await gardeningActor.updateInsightStatus(id: id, status: status) {
            socraticInsights = updated
        }
    }

    func discussInsightInSidePanel(_ insight: SocraticInsight) async {
        openAISidePanelConsideringSuggestionsRail()
        sidePanelSection = .chat
        sidePanelInput = "针对思考提醒「\(insight.title)」：\(insight.promptQuestion) 请结合我相关的随记帮我深入分析一下。"
        await updateInsightStatus(insight.id, status: .acknowledged)
        await sendSidePanelMessage()
    }

    private func reloadGardeningArtifacts() async {
        if let gardeningActor {
            topicClusters = (try? await gardeningActor.loadTopics()) ?? topicClusters
            socraticInsights = (try? await gardeningActor.loadInsights()) ?? socraticInsights
            gardeningRuns = (try? await gardeningActor.loadRunReports()) ?? gardeningRuns
        }
        if let anchorStore {
            proposals = (try? await anchorStore.listProposals()) ?? proposals
        }
    }

    // MARK: - Policy

    func savePolicy() async {
        guard let policyStore else { return }
        lastInternalWriteAt = Date()
        do {
            try await policyStore.savePolicy(policy)
            guard self.policyStore === policyStore else { return }
            startPeriodicGardeningLoop()
            showToast("AI 偏好已保存")
        } catch {
            guard self.policyStore === policyStore else { return }
            lastErrorMessage = "保存偏好失败：\(error.localizedDescription)"
        }
    }

    var renderedConstitutionYAML: String {
        PolicyStore.serializeYAML(policy)
    }

    func showToast(_ message: String) {
        toastMessage = message
        Task {
            try? await Task.sleep(for: .seconds(3.2))
            if toastMessage == message {
                toastMessage = nil
            }
        }
    }
}
