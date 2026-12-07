import AppKit
import Foundation
import HarnessCore
import Observation

extension AppState {
    // MARK: - 写入原始流 & Hybrid 检索

    func capture(content: String, source: EntrySource = .quickCapture) async {
        guard let ingestion else { return }
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            let embedder = routerConfig.makeEmbeddingProvider()
            let key = routerConfig.activeEmbeddingModelKey
            let entry = try await ingestion.ingest(
                content: trimmed,
                source: source,
                embeddingProvider: embedder,
                embeddingModelKey: key
            )
            entries.insert(entry, at: 0)
            if !searchQuery.isEmpty {
                await performSearch(searchQuery)
            }
            Task {
                try? await Task.sleep(for: .milliseconds(600))
                await refreshEmbeddingStats()
            }
            // 累积满 3 条新碎片且非 manual 模式时，自动静默触发一次后台园艺调谐
            capturesSinceLastGarden += 1
            if capturesSinceLastGarden >= 3 && policy.reviewCadence != "manual" {
                capturesSinceLastGarden = 0
                Task { await runGardeningNow(trigger: "threshold", silent: true) }
            }
            showToast("已存入随记")
        } catch {
            lastErrorMessage = "写入失败：\(error.localizedDescription)"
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
        do {
            let embedder = routerConfig.makeEmbeddingProvider()
            searchHits = try await ingestion.hybridSearch(
                query: trimmed,
                embeddingProvider: embedder,
                embeddingModelKey: routerConfig.activeEmbeddingModelKey,
                limit: 40
            )
        } catch {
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

        if let anchorID, action != .askAI,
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
            sidePanelMessages.append(AISidePanelMessage(sender: .user, text: "[\(action.rawValue)] 「\(String(excerpt.prefix(80)))」"))
            isSidePanelBusy = true
            let res = await executeHarnessTool(
                AgentToolCall(
                    name: "propose_anchor_edit",
                    arguments: [
                        "title": .string(anchor.title),
                        "instruction": .string(instruction)
                    ]
                )
            )
            isSidePanelBusy = false
            sidePanelMessages.append(
                AISidePanelMessage(
                    sender: .assistant,
                    text: res.ok
                        ? "已针对选中段落生成行内修改建议，请在左侧文档审阅并选择「接受 / 编辑后再接受 / 拒绝」。"
                        : "生成修改建议失败：\(res.output)",
                    toolTraces: [AgentToolTrace(toolName: res.toolName, summary: res.summary, ok: res.ok)]
                )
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

    @discardableResult
    func saveAnchorEdit(anchorID: UUID, newContent: String, isAutoSave: Bool = false) async -> Bool {
        guard let anchorStore else { return false }
        if isAutoSave && anchorContents[anchorID] == newContent {
            anchorSaveLedger.clearDraft(for: anchorID, ifMatching: newContent)
            return true
        }
        noteAnchorDraft(anchorID: anchorID, content: newContent)
        let ticket = anchorSaveLedger.beginSave(newContent, for: anchorID)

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
                recordSnapshot: shouldSnapshot
            )
            let isLatestSave = anchorSaveLedger.completeSave(ticket)
            if isLatestSave {
                anchorContents[anchorID] = newContent
            }
            if shouldSnapshot && isAutoSave {
                lastAutoSnapshotAtByAnchor[anchorID] = Date()
            }
            anchors = try await anchorStore.listAnchors()
            if isLatestSave {
                syncAnchorTitleEverywhere(anchorID: anchorID, title: updated.title)
            }
            if !isAutoSave {
                showToast("笔记已保存")
            }
            return true
        } catch {
            lastErrorMessage = "保存笔记失败：\(error.localizedDescription)"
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
            anchors = try await anchorStore.listAnchors()
            anchorContents[anchorID] = restoredContent
            syncAnchorTitleEverywhere(anchorID: anchorID, title: updated.title)
            showToast("已恢复到选定历史版本（恢复前内容已自动留档）")
        } catch {
            lastErrorMessage = "恢复历史版本失败：\(error.localizedDescription)"
        }
    }

    func createNewAnchorDocument(
        title: String? = nil,
        content: String? = nil,
        bookmarkFolderID: UUID? = nil,
        sourceRawEntryID: UUID? = nil
    ) async {
        guard let anchorStore else { return }
        let resolvedTitle = title ?? nextDefaultAnchorTitle()
        let body = content ?? "# \(resolvedTitle)\n\n"
        do {
            let doc = try await anchorStore.createAnchor(
                title: resolvedTitle,
                markdown: body,
                isLocked: true,
                sourceRawEntryID: sourceRawEntryID
            )
            anchors = try await anchorStore.listAnchors()
            anchorContents[doc.id] = body
            if let folderID = bookmarkFolderID {
                await upsertBookmark(title: doc.title, target: .anchor(doc.id), folderID: folderID)
            }
            openAnchorTab(doc)
            showToast("已存为受保护笔记「\(doc.title)」")
        } catch {
            lastErrorMessage = "创建锚点失败：\(error.localizedDescription)"
        }
    }

    func renameAnchor(anchorID: UUID, newTitle: String) async {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let anchorStore else { return }
        do {
            let updated = try await anchorStore.renameAnchor(anchorID: anchorID, newTitle: trimmed)
            anchors = try await anchorStore.listAnchors()
            if let content = try? await anchorStore.readContent(of: updated) {
                anchorContents[anchorID] = content
            }
            syncAnchorTitleEverywhere(anchorID: anchorID, title: updated.title)
            showToast("已重命名为「\(updated.title)」")
        } catch {
            lastErrorMessage = "重命名失败：\(error.localizedDescription)"
        }
    }

    func deleteAnchor(anchorID: UUID) async {
        guard let anchorStore else { return }
        let title = anchors.first { $0.id == anchorID }?.title ?? "锚点文档"
        do {
            try await anchorStore.deleteAnchor(anchorID: anchorID)
            anchors = try await anchorStore.listAnchors()
            proposals = try await anchorStore.listProposals()
            anchorContents.removeValue(forKey: anchorID)
            if let bookmarkStore {
                let snapshot = try await bookmarkStore.removeEntries(forTarget: .anchor(anchorID))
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
            lastErrorMessage = "删除锚点失败：\(error.localizedDescription)"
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
        while existingTitles.contains("新锚点 \(n)") {
            n += 1
        }
        return "新锚点 \(n)"
    }

    func toggleAnchorLock(_ id: UUID) async {
        guard let anchorStore, let doc = anchors.first(where: { $0.id == id }) else { return }
        do {
            _ = try await anchorStore.setLocked(anchorID: id, isLocked: !doc.isLocked)
            anchors = try await anchorStore.listAnchors()
        } catch {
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
            anchors = try await anchorStore.listAnchors()
            proposals = try await anchorStore.listProposals()
            if let content = try? await anchorStore.readContent(of: updatedAnchor) {
                let previous = anchorContents[updatedAnchor.id] ?? ""
                anchorContents[updatedAnchor.id] = content
                recordExternalAuthorshipDiff(
                    docID: updatedAnchor.id,
                    oldText: previous,
                    newText: content,
                    source: editedProposedText == nil ? .ai : .human
                )
            }
            showToast(editedProposedText == nil ? "✓ 已接受该处修改建议" : "✓ 已保存微调并接受该处修改建议")
        } catch {
            lastErrorMessage = "接受修改失败：\(error.localizedDescription)"
        }
    }

    func rejectHunk(proposalID: UUID, hunkID: UUID) async {
        guard let anchorStore else { return }
        do {
            _ = try await anchorStore.rejectHunk(proposalID: proposalID, hunkID: hunkID)
            proposals = try await anchorStore.listProposals()
            showToast("已拒绝该处建议，原文保持不变")
        } catch {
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
                let (updatedAnchor, _) = try await anchorStore.acceptProposal(id: p.id)
                if let content = try? await anchorStore.readContent(of: updatedAnchor) {
                    anchorContents[updatedAnchor.id] = content
                }
            }
            if let latestAll = anchorContents[anchorID] {
                recordExternalAuthorshipDiff(docID: anchorID, oldText: previousAll, newText: latestAll, source: .ai)
            }
            anchors = try await anchorStore.listAnchors()
            proposals = try await anchorStore.listProposals()
            showToast("已接受全部修改建议")
        } catch {
            lastErrorMessage = "批量接受失败：\(error.localizedDescription)"
        }
    }

    func rejectAllPendingHunks(forAnchor anchorID: UUID) async {
        let targets = proposals.filter { $0.targetAnchorID == anchorID && $0.pendingHunkCount > 0 }
        guard let anchorStore else { return }
        do {
            for p in targets {
                _ = try await anchorStore.rejectProposal(id: p.id)
            }
            proposals = try await anchorStore.listProposals()
            showToast("已拒绝全部修改建议")
        } catch {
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

    func runGardeningNow(trigger: String = "manual", silent: Bool = false) async {
        guard let gardeningActor, !isGardeningRunning else { return }
        isGardeningRunning = true
        defer { isGardeningRunning = false }

        let route = routerConfig.reasoningRoute
        let provider = routerConfig.makeLLMProvider(for: route)
        let embedder = routerConfig.makeEmbeddingProvider()

        do {
            let report = try await gardeningActor.runReconciliationCycle(
                trigger: trigger,
                provider: provider,
                model: route.model,
                embeddingProvider: embedder,
                embeddingModelKey: routerConfig.activeEmbeddingModelKey
            )
            await reloadGardeningArtifacts()
            if !silent {
                showToast("整理完成：\(report.topicsGenerated) 个自动主题 · \(report.insightsGenerated) 条思考提醒 · \(report.proposalsGenerated) 条修改建议")
            }
        } catch {
            if !silent {
                lastErrorMessage = "后台园艺失败：\(error.localizedDescription)"
            }
        }
    }

    func rebuildCompiledKnowledgeNow() async {
        guard let gardeningActor, !isGardeningRunning else { return }
        isGardeningRunning = true
        defer { isGardeningRunning = false }

        let route = routerConfig.reasoningRoute
        let provider = routerConfig.makeLLMProvider(for: route)
        let embedder = routerConfig.makeEmbeddingProvider()

        do {
            let report = try await gardeningActor.rebuildCompiledKnowledge(
                provider: provider,
                model: route.model,
                embeddingProvider: embedder,
                embeddingModelKey: routerConfig.activeEmbeddingModelKey
            )
            await reloadGardeningArtifacts()
            showToast("已重新整理全部内容（\(report.topicsGenerated) 个主题 · \(report.insightsGenerated) 条提醒）")
        } catch {
            lastErrorMessage = "全量重编失败：\(error.localizedDescription)"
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
            startPeriodicGardeningLoop()
            showToast("AI 偏好已保存")
        } catch {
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
