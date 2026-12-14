import AppKit
import Foundation
import HarnessCore
import Observation

extension AppState {
    // MARK: - 15 项受安全边界约束的 App Harness 工具执行器

    func executeHarnessTool(_ call: AgentToolCall) async -> AgentToolExecutionResult {
        let result = await performHarnessTool(call)
        let visualTools: Set<String> = [
            "open_anchor", "open_raw_entry", "create_anchor_note",
            "update_current_draft",
            "compile_ai_view", "steer_active_view", "run_ai_gardening", "navigate_app"
        ]
        if result.ok && visualTools.contains(call.name) {
            pulseAgentHighlight(forTabID: activeTabID)
        }
        return result
    }

    private func performHarnessTool(_ call: AgentToolCall) async -> AgentToolExecutionResult {
        switch call.name {
        case "open_anchor":
            let query = call.string("title") ?? ""
            let matched: AnchorDocument?
            if query.isEmpty {
                matched = anchors.sorted(by: { $0.updatedAt > $1.updatedAt }).first
            } else {
                matched = anchors.first { $0.title.caseInsensitiveCompare(query) == .orderedSame }
                    ?? anchors.first { $0.title.localizedCaseInsensitiveContains(query) }
            }
            if let doc = matched {
                openAnchorTab(doc)
                let preview = String((anchorContents[doc.id] ?? "").prefix(600))
                return AgentToolExecutionResult(
                    toolName: call.name,
                    ok: true,
                    summary: "已打开笔记「\(doc.title)」",
                    output: "已切换到笔记标签页「\(doc.title)」。内容预览：\n\(preview)"
                )
            }
            // 若受保护笔记里没找到，但最近随记里正好匹配，顺手用继续写方式打开或告知模型
            if !query.isEmpty,
               let rawMatch = entries.first(where: { $0.content.localizedCaseInsensitiveContains(query) }) {
                continueWritingFromRawEntry(rawMatch)
                return AgentToolExecutionResult(
                    toolName: call.name,
                    ok: true,
                    summary: "未找到同名笔记，已在新写作页打开匹配随记",
                    output: "内容：\n\(String(rawMatch.content.prefix(500)))"
                )
            }
            return AgentToolExecutionResult(
                toolName: call.name,
                ok: false,
                summary: "未找到匹配的笔记「\(query)」",
                output: "当前受保护笔记共 \(anchors.count) 篇。若目标在随记中，请改用 open_raw_entry。"
            )

        case "open_raw_entry":
            let mode = (call.string("mode") ?? "continue_writing").lowercased()
            let keyword = call.string("keyword") ?? ""
            let index = call.int("index")

            let target: RawEntry?
            if let index, index >= 1, index <= entries.count {
                target = entries[index - 1]
            } else if !keyword.isEmpty {
                target = entries.first { $0.content.localizedCaseInsensitiveContains(keyword) }
            } else {
                target = entries.first
            }

            guard let entry = target else {
                return AgentToolExecutionResult(
                    toolName: call.name,
                    ok: false,
                    summary: "没有找到可打开的随记",
                    output: "当前随记列表为空。"
                )
            }

            let shortTitle = Self.draftTitle(from: entry.content)
            switch mode {
            case "promote_to_anchor":
                guard await promoteRawEntryToAnchor(entry) else {
                    return AgentToolExecutionResult(
                        toolName: call.name, ok: false, summary: "未能将随记转为受保护笔记", output: ""
                    )
                }
                return AgentToolExecutionResult(
                    toolName: call.name,
                    ok: true,
                    summary: "已将随记「\(shortTitle)」转为受保护笔记并打开",
                    output: "原随记永久保留；已在新标签页打开可编辑受保护笔记，正文：\n\(String(entry.content.prefix(600)))"
                )
            case "archive":
                openRawArchiveTab()
                return AgentToolExecutionResult(
                    toolName: call.name,
                    ok: true,
                    summary: "已打开随记时间线列表",
                    output: "已切换至随记列表页。"
                )
            default:
                continueWritingFromRawEntry(entry)
                return AgentToolExecutionResult(
                    toolName: call.name,
                    ok: true,
                    summary: "已在新写作页打开随记「\(shortTitle)」",
                    output: "已在新写作标签页载入完整内容，用户可直接继续编辑：\n\(String(entry.content.prefix(600)))"
                )
            }

        case "read_anchor":
            let query = call.string("title") ?? ""
            let matched: AnchorDocument?
            if query.isEmpty {
                matched = activeAnchor ?? anchors.first
            } else {
                matched = anchors.first { $0.title.caseInsensitiveCompare(query) == .orderedSame }
                    ?? anchors.first { $0.title.localizedCaseInsensitiveContains(query) }
            }
            guard let doc = matched else {
                return AgentToolExecutionResult(toolName: call.name, ok: false, summary: "未找到笔记「\(query)」", output: "")
            }
            let content = anchorContents[doc.id] ?? ""
            return AgentToolExecutionResult(
                toolName: call.name,
                ok: true,
                summary: "已读取笔记「\(doc.title)」（\(content.count) 字）",
                output: String(content.prefix(4000))
            )

        case "search_knowledge":
            let query = call.string("query") ?? ""
            let limit = min(12, max(1, call.int("limit") ?? 6))
            guard !query.isEmpty, let ingestion else {
                return AgentToolExecutionResult(toolName: call.name, ok: false, summary: "缺少检索词", output: "")
            }
            let pair = await resolvedPreparedEmbedding(for: .queryEmbed, ingestion: ingestion)
            let hits = (try? await ingestion.hybridSearch(
                query: query,
                embeddingProvider: pair?.provider,
                embeddingModelKey: pair?.modelKey,
                limit: limit
            )) ?? []
            let matchingAnchors = anchors.filter {
                $0.title.localizedCaseInsensitiveContains(query)
                    || (anchorContents[$0.id] ?? "").localizedCaseInsensitiveContains(query)
            }
            var lines: [String] = []
            for (idx, hit) in hits.enumerated() {
                lines.append("随记[#\(idx + 1)] (\(hit.matchKind.badgeLabel)): \(String(hit.entry.content.prefix(240)))")
            }
            for doc in matchingAnchors.prefix(5) {
                lines.append("笔记「\(doc.title)」: \(String((anchorContents[doc.id] ?? "").prefix(200)))")
            }
            return AgentToolExecutionResult(
                toolName: call.name,
                ok: true,
                summary: "检索「\(query)」命中 \(hits.count) 条随记、\(matchingAnchors.count) 篇笔记",
                output: lines.isEmpty ? "未找到相关内容。" : lines.joined(separator: "\n")
            )

        case "capture_raw_entry":
            let content = call.string("content") ?? ""
            guard !content.isEmpty else {
                return AgentToolExecutionResult(toolName: call.name, ok: false, summary: "写入内容为空", output: "")
            }
            guard await capture(content: content, source: .quickCapture) else {
                return AgentToolExecutionResult(toolName: call.name, ok: false, summary: "随记写入失败", output: "")
            }
            return AgentToolExecutionResult(
                toolName: call.name,
                ok: true,
                summary: "已写入随记（\(content.count) 字）",
                output: "已保存到随记。"
            )

        case "create_anchor_note":
            let title = call.string("title") ?? "新笔记"
            let rawContent = call.string("content") ?? ""
            let folderName = call.string("folder")
            let markdown = rawContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "# \(title)\n\n"
                : (rawContent.hasPrefix("# ") ? rawContent : "# \(title)\n\n\(rawContent)")
            let store = anchorStore
            guard let created = await createNewAnchorDocument(title: title, content: markdown),
                  self.anchorStore === store else {
                return AgentToolExecutionResult(toolName: call.name, ok: false, summary: "未能新建笔记", output: "")
            }
            if let folderName, !folderName.isEmpty {
                guard let folderID = await ensureBookmarkFolderID(named: folderName),
                      self.anchorStore === store,
                      await upsertBookmark(title: created.title, target: .anchor(created.id), folderID: folderID),
                      self.anchorStore === store else {
                    return AgentToolExecutionResult(
                        toolName: call.name, ok: false, summary: "已创建笔记，收藏失败",
                        output: "笔记已保存在资料库。"
                    )
                }
                return AgentToolExecutionResult(
                    toolName: call.name,
                    ok: true,
                    summary: "已新建笔记「\(title)」并收藏至「\(folderName)」",
                    output: "已打开新建的受保护笔记标签页，并归入书签分组「\(folderName)」。"
                )
            }
            return AgentToolExecutionResult(
                toolName: call.name,
                ok: true,
                summary: "已新建受保护笔记「\(title)」并打开",
                output: "已创建并切换到笔记「\(title)」。"
            )

        case "propose_anchor_edit":
            let titleQuery = call.string("title") ?? ""
            let instruction = call.string("instruction") ?? ""
            guard !instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return AgentToolExecutionResult(toolName: call.name, ok: false, summary: "缺少修改要求", output: "")
            }
            let targetAnchor: AnchorDocument?
            if titleQuery.isEmpty {
                targetAnchor = shareActiveTabContext ? activeAnchor : nil
            } else {
                targetAnchor = anchors.first { $0.title.caseInsensitiveCompare(titleQuery) == .orderedSame }
                    ?? anchors.first { $0.title.localizedCaseInsensitiveContains(titleQuery) }
            }
            guard let anchor = targetAnchor else {
                return AgentToolExecutionResult(toolName: call.name, ok: false, summary: "未找到要审阅的笔记", output: "")
            }
            return await submitAnchorEditSuggestion(for: anchor, instruction: instruction)

        case "update_current_draft":
            let content = call.string("content") ?? ""
            let mode = (call.string("mode") ?? "append").lowercased()
            guard !content.isEmpty else {
                return AgentToolExecutionResult(toolName: call.name, ok: false, summary: "写入内容为空", output: "")
            }
            if activeTab?.kind != .write {
                openNewStreamTab()
            }
            let existing = draftText(forTab: activeTabID)
            let updated: String
            if mode == "replace" || existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                updated = content
            } else {
                updated = existing.hasSuffix("\n") ? "\(existing)\n\(content)" : "\(existing)\n\n\(content)"
            }
            updateDraft(updated, forTab: activeTabID)
            recordExternalAuthorshipDiff(docID: activeTabID, oldText: existing, newText: updated, source: .ai)
            return AgentToolExecutionResult(
                toolName: call.name,
                ok: true,
                summary: mode == "replace" ? "已更新当前写作页内容" : "已将内容追加到当前写作页",
                output: "当前写作页共 \(updated.count) 字。"
            )

        case "create_bookmark_folder":
            let name = call.string("name")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !name.isEmpty else {
                return AgentToolExecutionResult(toolName: call.name, ok: false, summary: "分组名称为空", output: "")
            }
            let parentName = call.string("parent")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let parentID: UUID?
            if !parentName.isEmpty {
                guard let parent = bookmarkFolders.first(where: { $0.name.caseInsensitiveCompare(parentName) == .orderedSame }) else {
                    return AgentToolExecutionResult(toolName: call.name, ok: false, summary: "未找到父分组「\(parentName)」", output: "")
                }
                parentID = parent.id
            } else {
                parentID = nil
            }
            guard let folder = await createBookmarkFolder(name: name, parentID: parentID) else {
                return AgentToolExecutionResult(toolName: call.name, ok: false, summary: "未能创建书签分组「\(name)」", output: "")
            }
            let location = parentID == nil ? "书签分组「\(folder.name)」" : "「\(parentName)」下的子分组「\(folder.name)」"
            return AgentToolExecutionResult(
                toolName: call.name,
                ok: true,
                summary: "已创建\(location)",
                output: "书签栏已新增\(location)。"
            )

        case "bookmark_document":
            let docTitle = call.string("title")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let folderName = call.string("folder")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let doc: AnchorDocument?
            if docTitle.isEmpty {
                guard canBookmarkCurrentTab else {
                    return AgentToolExecutionResult(
                        toolName: call.name, ok: false, summary: "当前页无法收藏", output: "请先打开或指定一篇笔记。"
                    )
                }
                doc = nil
            } else {
                let exactMatches = anchors.filter { $0.title.caseInsensitiveCompare(docTitle) == .orderedSame }
                let matches = exactMatches.isEmpty
                    ? anchors.filter { $0.title.localizedCaseInsensitiveContains(docTitle) }
                    : exactMatches
                guard let match = matches.first else {
                    return AgentToolExecutionResult(toolName: call.name, ok: false, summary: "未找到笔记「\(docTitle)」", output: "")
                }
                guard matches.count == 1 else {
                    return AgentToolExecutionResult(
                        toolName: call.name, ok: false, summary: "有多篇笔记匹配「\(docTitle)」", output: "请指定完整标题，或打开目标笔记后收藏当前页。"
                    )
                }
                doc = match
            }
            guard let bookmarkStore else {
                return AgentToolExecutionResult(toolName: call.name, ok: false, summary: "书签暂不可用", output: "")
            }
            let tabID = activeTabID
            let folderID: UUID?
            if !folderName.isEmpty {
                guard let resolvedID = await ensureBookmarkFolderID(named: folderName),
                      self.bookmarkStore === bookmarkStore else {
                    return AgentToolExecutionResult(
                        toolName: call.name, ok: false, summary: "无法使用书签分组「\(folderName)」", output: ""
                    )
                }
                folderID = resolvedID
            } else {
                folderID = nil
            }
            let folderLabel = folderID.map { folderPathLabel(for: $0) } ?? "书签栏顶层"

            if let doc {
                guard anchors.contains(where: { $0.id == doc.id }),
                      await upsertBookmark(title: doc.title, target: .anchor(doc.id), folderID: folderID) else {
                    return AgentToolExecutionResult(toolName: call.name, ok: false, summary: "未能收藏笔记「\(doc.title)」", output: "")
                }
                showToast("已收藏「\(doc.title)」到「\(folderLabel)」")
                return AgentToolExecutionResult(
                    toolName: call.name,
                    ok: true,
                    summary: "已将「\(doc.title)」收藏到「\(folderLabel)」",
                    output: "书签已保存。"
                )
            }
            guard activeTabID == tabID,
                  await bookmarkCurrentPage(title: suggestedBookmarkTitleForCurrentTab, folderID: folderID) else {
                return AgentToolExecutionResult(toolName: call.name, ok: false, summary: "未能收藏当前页", output: "")
            }
            return AgentToolExecutionResult(
                toolName: call.name,
                ok: true,
                summary: "已将当前页收藏到「\(folderLabel)」",
                output: "书签已保存。"
            )

        case "compile_ai_view":
            let query = call.string("query") ?? ""
            guard !query.isEmpty else {
                return AgentToolExecutionResult(toolName: call.name, ok: false, summary: "视图主题为空", output: "")
            }
            let layoutRaw = call.string("layout") ?? "outline"
            let hint = LayoutHint(rawValue: layoutRaw) ?? .outline
            guard await compileIntentInNewTab(query: query, layoutHint: hint) else {
                return AgentToolExecutionResult(toolName: call.name, ok: false, summary: "生成视图失败", output: "")
            }
            return AgentToolExecutionResult(
                toolName: call.name,
                ok: true,
                summary: "已生成 AI 视图「\(query)」",
                output: "已在独立标签页打开新编译的 AI 视图。"
            )

        case "steer_active_view":
            let feedback = call.string("feedback") ?? ""
            guard !feedback.isEmpty,
                  case .dynamicView(let viewID) = activeTab?.kind,
                  let existing = savedViews.first(where: { $0.id == viewID }),
                  let viewCompiler else {
                return AgentToolExecutionResult(toolName: call.name, ok: false, summary: "当前未打开 AI 视图页", output: "")
            }
            guard compilingViewIDs.insert(viewID).inserted else {
                return AgentToolExecutionResult(toolName: call.name, ok: false, summary: "该视图正在生成", output: "稍后可重试调整。")
            }
            defer {
                if self.viewCompiler === viewCompiler { compilingViewIDs.remove(viewID) }
            }
            let recalled = viewRecalledEntries[viewID] ?? []
            let provider = routerConfig.makeLLMProvider(for: routerConfig.reasoningRoute)
            do {
                let (updated, diff) = try await viewCompiler.steerView(
                    existing: existing,
                    feedback: feedback,
                    recalledEntries: recalled,
                    provider: provider,
                    model: routerConfig.reasoningRoute.model
                ) { [weak self] update in
                    await MainActor.run {
                        guard let self, self.viewCompiler === viewCompiler,
                              let idx = self.savedViews.firstIndex(where: { $0.id == viewID }) else { return }
                        self.savedViews[idx].generatedMarkdown = update.partialMarkdown
                    }
                }
                if self.viewCompiler === viewCompiler, let idx = savedViews.firstIndex(where: { $0.id == viewID }) {
                    savedViews[idx] = updated
                }
                steeringHistory.insert(diff, at: 0)
                return AgentToolExecutionResult(
                    toolName: call.name,
                    ok: true,
                    summary: "已按要求重新调整视图「\(existing.query)」",
                    output: "左侧视图已更新，并记录本次调整偏好。"
                )
            } catch {
                if self.viewCompiler === viewCompiler, let idx = savedViews.firstIndex(where: { $0.id == viewID }) {
                    savedViews[idx] = existing
                }
                return AgentToolExecutionResult(toolName: call.name, ok: false, summary: "调整视图失败", output: error.localizedDescription)
            }

        case "run_ai_gardening":
            guard await runGardeningNow(trigger: "agent_harness", silent: false) else {
                return AgentToolExecutionResult(toolName: call.name, ok: false, summary: "整理未完成", output: "")
            }
            openGardeningHubTab()
            return AgentToolExecutionResult(
                toolName: call.name,
                ok: true,
                summary: "已完成一轮 AI 整理并打开整理中心",
                output: "当前共 \(topicClusters.count) 个自动主题、\(socraticInsights.count) 条思考提醒、\(totalPendingHunks) 处待审修改建议。"
            )

        case "save_ai_preference":
            let rule = call.string("rule") ?? ""
            let category = (call.string("category") ?? "writing_style").lowercased()
            guard !rule.isEmpty else {
                return AgentToolExecutionResult(toolName: call.name, ok: false, summary: "偏好内容为空", output: "")
            }
            await promoteRuleToPolicy(rule, asClustering: category == "clustering")
            return AgentToolExecutionResult(
                toolName: call.name,
                ok: true,
                summary: "已保存长期 AI 偏好：「\(rule)」",
                output: "已写入 policy/constitution.yaml，后续对话与整理将自动遵循。"
            )

        case "navigate_app":
            let target = (call.string("target") ?? "").lowercased()
            switch target {
            case "write":
                openNewStreamTab()
                return AgentToolExecutionResult(toolName: call.name, ok: true, summary: "已新建写作标签页", output: "")
            case "raw_archive":
                openRawArchiveTab()
                return AgentToolExecutionResult(toolName: call.name, ok: true, summary: "已打开随记列表", output: "")
            case "gardening":
                openGardeningHubTab()
                return AgentToolExecutionResult(toolName: call.name, ok: true, summary: "已打开 AI 整理中心", output: "")
            case "bookmarks":
                openBookmarksManagerTab()
                return AgentToolExecutionResult(toolName: call.name, ok: true, summary: "已打开书签管理页", output: "")
            case "policy":
                openPolicyTab()
                return AgentToolExecutionResult(toolName: call.name, ok: true, summary: "已打开 AI 偏好设置页", output: "")
            case "zen_mode":
                toggleZenMode()
                return AgentToolExecutionResult(toolName: call.name, ok: true, summary: isZenMode ? "已进入纯净写作模式" : "已退出纯净写作模式", output: "")
            case "outline":
                toggleOutlineConsideringSuggestionsRail()
                return AgentToolExecutionResult(toolName: call.name, ok: true, summary: editorPrefs.showOutline ? "已展开大纲目录" : "已隐藏大纲目录", output: "")
            default:
                return AgentToolExecutionResult(toolName: call.name, ok: false, summary: "未知导航目标：\(target)", output: "")
            }

        default:
            return AgentToolExecutionResult(
                toolName: call.name,
                ok: false,
                summary: "未注册的工具：\(call.name)",
                output: "请从系统提示词的 15 个工具中选择。"
            )
        }
    }

    private func ensureBookmarkFolderID(named name: String) async -> UUID? {
        if let existing = bookmarkFolders.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            return existing.id
        }
        return await createBookmarkFolder(name: name)?.id
    }

    func toggleReferencedTab(_ id: UUID) {
        if referencedTabIDs.contains(id) {
            referencedTabIDs.remove(id)
        } else {
            referencedTabIDs.insert(id)
        }
    }

    func promoteRuleToPolicy(_ rule: String, asClustering: Bool) async {
        if asClustering {
            policy.clusteringRules.append(rule)
        } else {
            policy.styleRules.append(rule)
        }
        await savePolicy()
        for idx in sidePanelMessages.indices where sidePanelMessages[idx].promotableRule == rule {
            sidePanelMessages[idx].promotableRule = nil
        }
        showToast("已保存为长期 AI 偏好")
    }
}
