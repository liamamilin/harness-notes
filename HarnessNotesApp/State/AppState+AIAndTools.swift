import AppKit
import Foundation
import HarnessCore
import Observation

extension AppState {
    // MARK: - OpenCode Go / Ollama & 云端 Provider 连接测试

    func refreshOpenCodeGoModels(showFeedback: Bool = false) async {
        isCheckingOpenCodeGo = true
        defer { isCheckingOpenCodeGo = false }

        let key = KeychainStore.load(account: ProviderKind.openCodeGo.keychainAccount)
        let provider = OpenCodeGoProvider(baseURLString: routerConfig.openCodeGoBaseURL, apiKey: key)
        do {
            let free = try await provider.discoverFreeModels()
            openCodeGoFreeModels = free
            openCodeGoOnline = !free.isEmpty
            if showFeedback {
                showToast(free.isEmpty ? "OpenCode Go 已连接，但当前暂无免费模型" : "已发现 \(free.count) 个 OpenCode Go 免费模型（首选：\(free[0])）")
            }
        } catch {
            openCodeGoOnline = false
            if showFeedback {
                lastErrorMessage = "获取 OpenCode Go 免费模型失败：\(error.localizedDescription)"
            }
        }
    }

    func selectOpenCodeGoModel(_ model: String) {
        routerConfig.reasoningRoute = ModelRouteTarget(provider: .openCodeGo, model: model)
        routerConfig.fastRoute = ModelRouteTarget(provider: .openCodeGo, model: model)
        persistRouterConfig()
        let label = model == OpenCodeGoProvider.autoFreeModel ? "自动优选免费模型" : model
        showToast("已切换至 OpenCode Go：\(label)")
    }

    func refreshOllamaStatus() async {
        isCheckingOllama = true
        defer { isCheckingOllama = false }

        persistRouterConfig()
        let provider = OllamaProvider(baseURLString: routerConfig.ollamaBaseURL)
        let online = await provider.checkHealth()
        ollamaOnline = online

        if online {
            if let models = try? await provider.listModels() {
                availableModels = models
                if routerConfig.reasoningRoute.provider == .ollama,
                   !models.isEmpty,
                   !models.contains(where: { $0.name == routerConfig.reasoningRoute.model }) {
                    routerConfig.reasoningRoute.model = models[0].name
                    persistRouterConfig()
                }
                if routerConfig.fastRoute.provider == .ollama,
                   !models.isEmpty,
                   !models.contains(where: { $0.name == routerConfig.fastRoute.model }) {
                    routerConfig.fastRoute.model = models.last?.name ?? models[0].name
                    persistRouterConfig()
                }
            }
        } else {
            availableModels = []
        }
    }

    func testActiveReasoningProvider() async {
        connectionTestResult = "正在测试连接…"
        let route = routerConfig.reasoningRoute
        if route.provider == .openCodeGo {
            let key = KeychainStore.load(account: ProviderKind.openCodeGo.keychainAccount)
            let provider = OpenCodeGoProvider(baseURLString: routerConfig.openCodeGoBaseURL, apiKey: key)
            do {
                let free = try await provider.discoverFreeModels()
                openCodeGoFreeModels = free
                openCodeGoOnline = !free.isEmpty
                var reply = ""
                let stream = provider.streamChat(
                    messages: [LLMMessage(role: .user, content: "只回复 OK")],
                    options: LLMRequestOptions(model: route.model, temperature: 0.1)
                )
                for try await piece in stream {
                    reply.append(piece)
                    if reply.count >= 24 { break }
                }
                let trimmed = reply.trimmingCharacters(in: .whitespacesAndNewlines)
                connectionTestResult = "✓ OpenCode Go 连通正常（发现 \(free.count) 个免费模型，回复：\(trimmed.isEmpty ? "OK" : trimmed)）"
            } catch {
                openCodeGoOnline = false
                connectionTestResult = "✕ OpenCode Go 测试失败：\(error.localizedDescription)"
            }
            return
        }

        let provider = routerConfig.makeLLMProvider(for: route)
        let ok = await provider.checkHealth()
        connectionTestResult = ok
            ? "✓ \(route.provider.displayName) 连接正常（模型：\(route.model)）"
            : "✕ 无法连接 \(route.provider.displayName)，请检查服务地址或 API Key"
    }

    /// 查找某条随记是否已经升级为受保护笔记（优先精确 ID 匹配，兼容旧版按初始文件名 slug 回溯匹配）
    func linkedAnchor(forRawEntry entry: RawEntry) -> AnchorDocument? {
        if let exact = anchors.first(where: { $0.sourceRawEntryID == entry.id }) {
            return exact
        }
        let firstLine = entry.content
            .components(separatedBy: .newlines)
            .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }?
            .replacingOccurrences(of: "#", with: "")
            .trimmingCharacters(in: .whitespaces) ?? ""
        guard !firstLine.isEmpty else { return nil }
        let slug = firstLine
            .lowercased()
            .replacingOccurrences(of: " ", with: "-")
            .replacingOccurrences(of: "/", with: "-")
        guard !slug.isEmpty else { return nil }
        return anchors.first { doc in
            let stem = URL(fileURLWithPath: doc.filePath).deletingPathExtension().lastPathComponent.lowercased()
            return stem.hasPrefix("\(slug)-") || doc.title.caseInsensitiveCompare(firstLine) == .orderedSame
        }
    }

    /// 将随记一键升级为可编辑的受保护笔记（若已关联过则直接打开该笔记防重复；原随记永久保留于 raw/ 日志中）
    @discardableResult
    func promoteRawEntryToAnchor(_ entry: RawEntry) async -> Bool {
        if let existing = linkedAnchor(forRawEntry: entry) {
            openAnchorTab(existing)
            showToast("已打开关联笔记「\(existing.title)」")
            return true
        }
        let content = entry.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { return false }
        let firstLine = content
            .components(separatedBy: .newlines)
            .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }?
            .replacingOccurrences(of: "#", with: "")
            .trimmingCharacters(in: .whitespaces) ?? "随记笔记"
        let title = String(firstLine.prefix(32))
        let markdown = content.hasPrefix("# ") ? content : "# \(title)\n\n\(content)"
        guard await createNewAnchorDocument(title: title, content: markdown, sourceRawEntryID: entry.id) != nil else {
            return false
        }
        showToast("已转为受保护笔记（原随记仍永久保留）")
        return true
    }

    /// 在新的纯净写作标签页载入某条随记继续扩写
    func continueWritingFromRawEntry(_ entry: RawEntry) {
        let tab = BrowserTab(kind: .write, title: Self.draftTitle(from: entry.content))
        tabs.append(tab)
        updateDraft(entry.content, forTab: tab.id)
        selectTab(tab.id)
        showToast("已在新写作页打开，可继续扩写")
    }

    func updateSelectedModel(_ model: String) {
        routerConfig.reasoningRoute = ModelRouteTarget(provider: .ollama, model: model)
        persistRouterConfig()
    }

    // MARK: - 原语 1：动态视图编译（固定 ID，彻底去重）

    @discardableResult
    func compileIntentInNewTab(query: String, layoutHint: LayoutHint? = nil) async -> Bool {
        let finalQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !finalQuery.isEmpty, viewCompiler != nil else { return false }

        let hint = layoutHint ?? selectedLayoutHint
        selectedLayoutHint = hint
        let placeholder = ViewIntent(query: finalQuery, layoutHint: hint, generatedMarkdown: "")
        savedViews.insert(placeholder, at: 0)
        let newTab = BrowserTab(kind: .dynamicView(placeholder.id), title: finalQuery)
        tabs.append(newTab)
        selectTab(newTab.id)

        return await generateDynamicView(placeholder, layout: hint)
    }

    func recompileActiveView(layoutHint: LayoutHint? = nil) async {
        guard let view = activeDynamicView else { return }
        let hint = layoutHint ?? view.layoutHint
        selectedLayoutHint = hint
        _ = await generateDynamicView(view, layout: hint)
    }

    private func generateDynamicView(_ view: ViewIntent, layout hint: LayoutHint) async -> Bool {
        guard let viewCompiler, compilingViewIDs.insert(view.id).inserted else { return false }
        defer {
            if self.viewCompiler === viewCompiler { compilingViewIDs.remove(view.id) }
        }
        viewCompilationErrors[view.id] = nil
        let previousSources = viewRecalledEntries[view.id]
        let provider = routerConfig.makeLLMProvider(for: routerConfig.reasoningRoute)
        let pair = await resolvedPreparedEmbedding(for: .queryEmbed, ingestion: ingestion)

        do {
            let compiled = try await viewCompiler.compileView(
                id: view.id,
                query: view.query,
                layoutHint: hint,
                provider: provider,
                model: routerConfig.reasoningRoute.model,
                embeddingProvider: pair?.provider,
                embeddingModelKey: pair?.modelKey
            ) { [weak self] update in
                await MainActor.run {
                    guard let self, self.viewCompiler === viewCompiler,
                          let idx = self.savedViews.firstIndex(where: { $0.id == view.id }) else { return }
                    self.viewRecalledEntries[view.id] = update.recalledEntries
                    self.savedViews[idx].layoutHint = hint
                    self.savedViews[idx].generatedMarkdown = update.partialMarkdown
                    self.savedViews[idx].citedRawIDs = update.recalledEntries.map(\.id)
                    self.savedViews[idx].usedOfflineFallback = update.usedFallback
                }
            }
            guard self.viewCompiler === viewCompiler,
                  let idx = savedViews.firstIndex(where: { $0.id == view.id }) else { return false }
            savedViews[idx] = compiled
            return true
        } catch {
            guard self.viewCompiler === viewCompiler,
                  let idx = savedViews.firstIndex(where: { $0.id == view.id }) else { return false }
            savedViews[idx] = view
            viewRecalledEntries[view.id] = previousSources
            viewCompilationErrors[view.id] = "生成视图失败。\(error.localizedDescription)"
            return false
        }
    }

    func pinActiveViewAsAnchor() async {
        guard let view = activeDynamicView, let anchorStore else { return }
        let layout = vaultLayout
        do {
            let doc = try await anchorStore.createAnchor(
                title: view.query,
                markdown: view.generatedMarkdown,
                isLocked: true,
                referenceRawEntryIDs: view.citedRawIDs
            )
            let latestAnchors = try await anchorStore.listAnchors()
            guard vaultLayout == layout, self.anchorStore === anchorStore else { return }
            anchors = latestAnchors
            anchorContents[doc.id] = view.generatedMarkdown
            openAnchorTab(doc)
            showToast("已存为受保护笔记（按 ⌘D 可收藏到书签分组）")
        } catch {
            guard vaultLayout == layout, self.anchorStore === anchorStore else { return }
            lastErrorMessage = "保存笔记失败：\(error.localizedDescription)"
        }
    }

    // MARK: - 右侧「Harness AI」统一 Agentic 入口（15 项受安全阀约束的应用操作工具）

    func submitSidePanelMessage() {
        _ = startSidePanelRequest()
    }

    func stopSidePanelGeneration() {
        guard isSidePanelBusy || sidePanelRequestTask != nil else { return }
        sidePanelRequestGate.invalidate()
        sidePanelRequestTask?.cancel()
        sidePanelRequestTask = nil
        isSidePanelBusy = false
        if let lastIdx = sidePanelMessages.indices.last,
           sidePanelMessages[lastIdx].sender == .assistant {
            if sidePanelMessages[lastIdx].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                sidePanelMessages[lastIdx].text = "（已停止生成）"
            }
            persistCurrentChatSession()
        }
    }

    func retryLastSidePanelMessage() {
        guard !isSidePanelBusy,
              let userIndex = sidePanelMessages.lastIndex(where: { $0.sender == .user }) else { return }
        let userMessage = sidePanelMessages[userIndex]
        let previousRequest = userMessage.userRequest
        let prompt = previousRequest?.prompt ?? userMessage.text.components(separatedBy: "\n（引用：").first ?? ""
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if let previousRequest {
            attachedMentions = previousRequest.mentions
            referencedTabIDs = previousRequest.referencedTabIDs
        }
        sidePanelMessages.removeSubrange(userIndex...)
        sidePanelInput = prompt
        submitSidePanelMessage()
    }

    func sendSidePanelMessage() async {
        guard !Task.isCancelled else { return }
        await waitForSidePanelTask(startSidePanelRequest())
    }

    func sendSidePanelSelectionEdit(anchor: AnchorDocument, instruction: String, label: String) async {
        guard !Task.isCancelled else { return }
        await waitForSidePanelTask(startSidePanelTask { state, token in
            let response = AISidePanelMessage(sender: .assistant, text: "")
            state.sidePanelMessages.append(AISidePanelMessage(sender: .user, text: label))
            state.sidePanelMessages.append(response)
            let result = await state.submitAnchorEditSuggestion(for: anchor, instruction: instruction)
            guard state.sidePanelRequestGate.isCurrent(token),
                  let index = state.sidePanelMessages.firstIndex(where: { $0.id == response.id }) else { return }
            if Task.isCancelled {
                state.sidePanelMessages[index].text = "（已停止生成）"
            } else {
                state.sidePanelMessages[index].text = result.ok
                    ? "已针对选中段落生成行内修改建议。"
                    : "生成修改建议失败：\(result.output)"
                state.sidePanelMessages[index].toolTraces = [AgentToolTrace(result: result)]
            }
            state.persistCurrentChatSession()
        })
    }

    private func waitForSidePanelTask(_ task: Task<Void, Never>?) async {
        guard let task else { return }
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func startSidePanelRequest() -> Task<Void, Never>? {
        let input = sidePanelInput
        let prompt = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return nil }
        let contextMode = aiAgentMode
        let currentAnchor = activeAnchor
        let sharesCurrentAnchor = shareActiveTabContext
        return startSidePanelTask { state, requestToken in
            await state.runSidePanelRequest(
                prompt: prompt, input: input, contextMode: contextMode, token: requestToken,
                currentAnchor: currentAnchor, sharesCurrentAnchor: sharesCurrentAnchor
            )
        }
    }

    private func startSidePanelTask(
        _ operation: @escaping @MainActor (AppState, StreamingRequestGate.Token) async -> Void
    ) -> Task<Void, Never>? {
        guard !isSidePanelBusy, let token = sidePanelRequestGate.begin() else { return nil }
        isSidePanelBusy = true
        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                if sidePanelRequestGate.finish(token) {
                    sidePanelRequestTask = nil
                    isSidePanelBusy = false
                }
            }
            guard sidePanelRequestGate.isCurrent(token), !Task.isCancelled else { return }
            await operation(self, token)
        }
        sidePanelRequestTask = task
        return task
    }

    private func runSidePanelRequest(
        prompt: String, input: String, contextMode: AIAgentMode, token requestToken: StreamingRequestGate.Token,
        currentAnchor: AnchorDocument?, sharesCurrentAnchor: Bool
    ) async {
        guard sidePanelRequestGate.isCurrent(requestToken), !Task.isCancelled else { return }
        if sidePanelInput == input { sidePanelInput = "" }
        sidePanelSection = .chat

        let refTitles = tabs
            .filter { referencedTabIDs.contains($0.id) && $0.id != activeTabID }
            .map(\.title)
        let mentionLabels = attachedMentions.map { "@\($0.displayTitle)" }
            + refTitles.map { "@\($0)" }
        let uniqueMentionLabels = Array(NSOrderedSet(array: mentionLabels).compactMap { $0 as? String })
        let displayText = uniqueMentionLabels.isEmpty
            ? prompt
            : "\(prompt)\n（引用：\(uniqueMentionLabels.joined(separator: " "))）"
        let userRequest = AISidePanelMessage.UserRequest(
            prompt: prompt, mentions: attachedMentions, referencedTabIDs: referencedTabIDs,
            anchorID: sharesCurrentAnchor ? currentAnchor?.id : nil
        )
        sidePanelMessages.append(AISidePanelMessage(sender: .user, text: displayText, userRequest: userRequest))

        let route = routerConfig.reasoningRoute
        let provider = routerConfig.makeLLMProvider(for: route)
        let allowTools = contextMode == .auto
        let references = resolveSidePanelReferences()
        let snapshot = allowTools
            ? buildWorkspaceSnapshot(references: references)
            : HarnessWorkspaceSnapshot(activeTabDescription: "", referencedContexts: references)

        let historyMessages: [LLMMessage] = sidePanelMessages.dropLast().compactMap { m in
            switch m.sender {
            case .user:
                let prompt = allowTools ? m.text : m.userRequest?.prompt ?? m.text.components(separatedBy: "\n（引用：").first ?? ""
                return LLMMessage(role: .user, content: prompt)
            case .assistant:
                if !allowTools {
                    guard m.contextMode == .chatOnly else { return nil }
                    return LLMMessage(role: .assistant, content: m.text)
                }
                let traceHeader = m.toolTraces.isEmpty
                    ? ""
                    : m.toolTraces.map { "[\($0.ok ? "已执行" : "失败"):\($0.summary)]" }.joined(separator: " ") + "\n"
                return LLMMessage(role: .assistant, content: traceHeader + m.text)
            case .systemNotice: return nil
            }
        }

        let assistantMsgID = UUID()
        sidePanelMessages.append(
            AISidePanelMessage(
                id: assistantMsgID,
                sender: .assistant,
                text: "",
                promotableIntentQuery: prompt,
                contextMode: contextMode
            )
        )

        let editTargets = AnchorChatEditIntent.namedTargets(in: prompt)
        if let editIntent = AnchorChatEditIntent.recognize(prompt),
           currentAnchor != nil || !editTargets.isEmpty {
            let operation: AgentToolExecutionResult
            let matchingAnchors = editTargets.isEmpty
                ? (sharesCurrentAnchor ? anchors.filter { $0.id == currentAnchor?.id } : [])
                : anchors.filter { doc in editTargets.contains { $0.caseInsensitiveCompare(doc.title) == .orderedSame } }
            if !allowTools {
                operation = AgentToolExecutionResult(
                    toolName: "anchor_edit", ok: false, summary: "未执行笔记修改",
                    output: "「仅对话与手动引用」模式不操作笔记。切到「自动」后可重新发送。"
                )
            } else if editTargets.count <= 1, matchingAnchors.count == 1, let target = matchingAnchors.first {
                let earlierRequests = sidePanelMessages.dropLast(2).compactMap { message -> String? in
                    guard let request = message.userRequest, request.anchorID == target.id else { return nil }
                    return request.prompt
                }.suffix(2)
                let instruction = earlierRequests.isEmpty ? prompt : """
                本轮要求：\(prompt)

                同一笔记的前序要求（仅在本轮明确承接时参考，本轮要求优先）：
                \(earlierRequests.joined(separator: "\n"))
                """
                if editIntent == .direct && !target.isLocked {
                    operation = await applyDirectAnchorEdit(for: target, instruction: instruction)
                } else {
                    operation = await submitAnchorEditSuggestion(for: target, instruction: instruction)
                }
            } else {
                operation = AgentToolExecutionResult(
                    toolName: "anchor_edit", ok: false, summary: "未找到唯一的目标笔记",
                    output: "请打开并共享要修改的笔记，或用《笔记标题》指定唯一目标。"
                )
            }
            guard sidePanelRequestGate.isCurrent(requestToken),
                  let index = sidePanelMessages.firstIndex(where: { $0.id == assistantMsgID }) else { return }
            sidePanelMessages[index].text = operation.output.isEmpty ? operation.summary : operation.output
            sidePanelMessages[index].toolTraces = [AgentToolTrace(result: operation)]
            sidePanelMessages[index].promotableIntentQuery = nil
            sidePanelCitedEntries = []
            persistCurrentChatSession()
            return
        }

        let engine = AgentHarnessEngine(maxSteps: 5)
        do {
            let recalled: [RawEntry]
            if allowTools, let ingestion {
                let pair = await resolvedPreparedEmbedding(for: .queryEmbed, ingestion: ingestion)
                let hits = (try? await ingestion.hybridSearch(
                    query: prompt,
                    embeddingProvider: pair?.provider,
                    embeddingModelKey: pair?.modelKey,
                    limit: 6
                )) ?? []
                recalled = hits.isEmpty ? Array(entries.prefix(5)) : hits.map(\.entry)
            } else {
                recalled = []
            }
            guard sidePanelRequestGate.isCurrent(requestToken) else { return }
            try Task.checkCancellation()
            sidePanelCitedEntries = recalled
            if let index = sidePanelMessages.firstIndex(where: { $0.id == assistantMsgID }) {
                sidePanelMessages[index].citedEntries = recalled
            }
            let result = try await engine.runTurn(
                userPrompt: prompt,
                workspaceSnapshot: snapshot,
                recalledEntries: recalled,
                conversationHistory: historyMessages,
                provider: provider,
                model: route.model,
                allowTools: allowTools,
                executeTool: { [weak self] call in
                    guard let self else {
                        return AgentToolExecutionResult(toolName: call.name, ok: false, summary: "应用上下文不可用", output: "")
                    }
                    let isCurrentRequest = await MainActor.run { self.sidePanelRequestGate.isCurrent(requestToken) }
                    guard isCurrentRequest else {
                        return AgentToolExecutionResult(toolName: call.name, ok: false, summary: "请求已停止", output: "")
                    }
                    return await self.executeHarnessTool(call)
                },
                onToolExecuted: { [weak self] trace in
                    await MainActor.run {
                        guard let self,
                              self.sidePanelRequestGate.isCurrent(requestToken),
                              let idx = self.sidePanelMessages.firstIndex(where: { $0.id == assistantMsgID }) else { return }
                        self.sidePanelMessages[idx].toolTraces.append(trace)
                    }
                },
                onStreamingAnswerDelta: { [weak self] delta in
                    await MainActor.run {
                        guard let self,
                              self.sidePanelRequestGate.isCurrent(requestToken),
                              let idx = self.sidePanelMessages.firstIndex(where: { $0.id == assistantMsgID }) else { return }
                        self.sidePanelMessages[idx].text.append(delta)
                    }
                }
            )

            guard sidePanelRequestGate.isCurrent(requestToken) else { return }
            try Task.checkCancellation()
            if let idx = sidePanelMessages.firstIndex(where: { $0.id == assistantMsgID }) {
                let trimmed = result.finalAnswer.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty && result.toolTraces.isEmpty {
                    sidePanelMessages[idx].text = "（模型未返回内容，请检查当前模型连接状态）"
                } else {
                    sidePanelMessages[idx].text = trimmed
                }
                sidePanelMessages[idx].toolTraces = result.toolTraces
                sidePanelMessages[idx].citedEntries = result.citedEntries
                if !result.toolTraces.isEmpty {
                    sidePanelMessages[idx].promotableIntentQuery = nil
                }
            }
            persistCurrentChatSession()
        } catch is CancellationError {
            guard sidePanelRequestGate.isCurrent(requestToken) else { return }
            if let idx = sidePanelMessages.firstIndex(where: { $0.id == assistantMsgID }),
               sidePanelMessages[idx].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                sidePanelMessages[idx].text = "（已停止生成）"
            }
            persistCurrentChatSession()
        } catch {
            guard sidePanelRequestGate.isCurrent(requestToken) else { return }
            if let idx = sidePanelMessages.firstIndex(where: { $0.id == assistantMsgID }) {
                sidePanelMessages[idx].text = "执行失败：\(error.localizedDescription)"
            }
            persistCurrentChatSession()
        }
    }

    // MARK: - 会话历史管理、@ 跨文档提及与 Agent 操作视觉高亮

    func startNewChatSession() {
        stopSidePanelGeneration()
        persistCurrentChatSession()
        activeChatSessionID = UUID()
        sidePanelMessages = []
        resetSidePanelComposer()
    }

    func selectChatSession(_ sessionID: UUID) {
        guard sessionID != activeChatSessionID,
              let target = chatSessions.first(where: { $0.id == sessionID }) else { return }
        stopSidePanelGeneration()
        persistCurrentChatSession()
        activeChatSessionID = target.id
        sidePanelMessages = target.messages
        resetSidePanelComposer()
        sidePanelCitedEntries = target.messages.last(where: { $0.sender == .assistant })?.citedEntries ?? []
        sidePanelSection = .chat
    }

    func deleteChatSession(_ sessionID: UUID) {
        if activeChatSessionID == sessionID {
            stopSidePanelGeneration()
            activeChatSessionID = UUID()
            sidePanelMessages = []
            resetSidePanelComposer()
        }
        chatSessions.removeAll { $0.id == sessionID }
        saveChatSessionsToDisk()
    }

    func clearCurrentChatSession() {
        stopSidePanelGeneration()
        sidePanelMessages = []
        resetSidePanelComposer()
        chatSessions.removeAll { $0.id == activeChatSessionID }
        saveChatSessionsToDisk()
    }

    private func resetSidePanelComposer() {
        sidePanelInput = ""
        attachedMentions = []
        referencedTabIDs = []
        sidePanelCitedEntries = []
    }

    func persistCurrentChatSession() {
        guard !sidePanelMessages.isEmpty else { return }
        let firstUser = sidePanelMessages.first(where: { $0.sender == .user })?.text ?? "对话"
        let cleanTitle = firstUser
            .components(separatedBy: .newlines)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "对话"
        let title = String(cleanTitle.prefix(24))
        let session = AIChatSession(
            id: activeChatSessionID,
            title: title.isEmpty ? "对话" : title,
            updatedAt: Date(),
            messages: sidePanelMessages
        )
        if let idx = chatSessions.firstIndex(where: { $0.id == activeChatSessionID }) {
            chatSessions[idx] = session
        } else {
            chatSessions.insert(session, at: 0)
        }
        chatSessions.sort { $0.updatedAt > $1.updatedAt }
        if chatSessions.count > 30 {
            chatSessions = Array(chatSessions.prefix(30))
        }
        saveChatSessionsToDisk()
    }

    func loadChatSessions() {
        let url = vaultLayout.chatSessionsFileURL
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([AIChatSession].self, from: data) else {
            return
        }
        chatSessions = decoded.sorted { $0.updatedAt > $1.updatedAt }
    }

    private func saveChatSessionsToDisk() {
        let url = vaultLayout.chatSessionsFileURL
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(chatSessions) {
            try? data.write(to: url, options: .atomic)
        }
    }

    func addMention(_ target: AIMentionTarget) {
        if !attachedMentions.contains(target) {
            attachedMentions.append(target)
        }
    }

    func removeMention(_ target: AIMentionTarget) {
        attachedMentions.removeAll { $0 == target }
    }

    func mentionCandidates(matching query: String) -> [AIMentionTarget] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var results: [AIMentionTarget] = []

        // 1. 其他已打开标签页
        for tab in tabs where tab.id != activeTabID {
            let candidate = AIMentionTarget.openTab(id: tab.id, title: tab.title)
            if !attachedMentions.contains(candidate),
               (q.isEmpty || tab.title.lowercased().contains(q)) {
                results.append(candidate)
            }
        }
        // 2. 所有受保护笔记
        for doc in anchors {
            let candidate = AIMentionTarget.anchor(id: doc.id, title: doc.title)
            if !attachedMentions.contains(candidate),
               (q.isEmpty || doc.title.lowercased().contains(q)) {
                results.append(candidate)
            }
        }
        // 3. 书签分组（含嵌套子分组，整组拉入上下文对比）
        for item in flattenedBookmarkFolders() {
            let candidate = AIMentionTarget.bookmarkFolder(id: item.folder.id, name: item.pathLabel)
            if !attachedMentions.contains(candidate),
               (q.isEmpty || item.pathLabel.lowercased().contains(q)) {
                results.append(candidate)
            }
        }
        // 4. 最近随记
        for entry in entries.prefix(8) {
            let title = Self.draftTitle(from: entry.content)
            let candidate = AIMentionTarget.rawEntry(id: entry.id, title: title)
            if !attachedMentions.contains(candidate),
               (q.isEmpty || title.lowercased().contains(q) || entry.content.lowercased().contains(q)) {
                results.append(candidate)
            }
        }
        return Array(results.prefix(12))
    }

    func pulseAgentHighlight(forTabID tabID: UUID) {
        agentHighlightClearTask?.cancel()
        agentHighlightedTabID = tabID
        agentHighlightClearTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(2200))
            guard !Task.isCancelled else { return }
            self?.agentHighlightedTabID = nil
        }
    }

    /// 页面感知动态推荐指令（仿 Chrome「问问 Gemini」按当前真实页面生成高相关快捷问题）
    var dynamicContextualSuggestions: [String] {
        switch activeTab?.kind {
        case .anchor(let id):
            let title = anchors.first(where: { $0.id == id })?.title ?? "这篇笔记"
            return [
                "结合历史随记，为「\(title)」提出补充修改建议",
                "提炼「\(title)」的核心结论，帮我精简冗余段落",
                "把「\(title)」拆成可执行的下一步行动清单"
            ]
        case .dynamicView(let id):
            let query = savedViews.first(where: { $0.id == id })?.query ?? "当前视图"
            return [
                "把「\(query)」改成结论前置 + 对比表格结构",
                "找出「\(query)」里最关键的 2 个分歧点",
                "把这份 AI 视图存为受保护笔记并收藏"
            ]
        case .rawArchive:
            if let latest = entries.first {
                let latestTitle = Self.draftTitle(from: latest.content)
                return [
                    "把「\(latestTitle)」转为受保护笔记并打开",
                    "帮我整理全部随记，归纳出核心主题",
                    "找出我最近随记里反复出现的想法"
                ]
            }
            return ["加载示例数据并帮我体验 AI 整理"]
        case .write, .none:
            let draft = currentWritingDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            if !draft.isEmpty {
                let topic = Self.draftTitle(from: draft)
                return [
                    "对「\(topic)」提出 2 个尖锐反例与思考盲区",
                    "检索历史随记里与「\(topic)」相关的内容",
                    "把当前草稿存为受保护笔记并归入合适的书签分组"
                ]
            }
            var items: [String] = []
            if let latest = entries.first {
                let latestTitle = Self.draftTitle(from: latest.content)
                items.append("帮我打开刚才写的「\(latestTitle)」，并转为可编辑笔记")
            } else if let latestAnchor = anchors.first {
                items.append("帮我打开笔记「\(latestAnchor.title)」并梳理核心要点")
            }
            items.append("整理我最近的随记，看看有哪些值得沉淀的主题")
            items.append("围绕我最近关注的方向生成一份结构化 AI 视图")
            return Array(items.prefix(3))
        default:
            return [
                "帮我打开最近写的那条随记并转为笔记",
                "立即整理我的随记并查看思考提醒",
                "汇总我所有受保护笔记的核心主题"
            ]
        }
    }

    var activeTabDisplayTitle: String {
        activeTab?.title ?? "写作"
    }

    private func buildWorkspaceSnapshot(references: [(title: String, content: String)]) -> HarnessWorkspaceSnapshot {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm"

        let activeDesc: String
        var activeAnchorTitle: String?
        var activeAnchorPreview: String?
        var activeViewQuery: String?

        switch activeTab?.kind {
        case .write, .none:
            activeDesc = "纯净写作页（\(activeTab?.title ?? "写作")）"
        case .rawArchive:
            activeDesc = "随记时间线列表（共 \(entries.count) 条）"
        case .anchor(let id):
            let doc = anchors.first { $0.id == id }
            activeAnchorTitle = doc?.title
            activeAnchorPreview = anchorContents[id]
            activeDesc = "受保护笔记「\(doc?.title ?? "笔记")」（\(doc?.isLocked == true ? "已保护" : "未保护")）"
        case .dynamicView(let id):
            let view = savedViews.first { $0.id == id }
            activeViewQuery = view?.query
            activeDesc = "AI 视图「\(view?.query ?? "视图")」"
        case .gardeningHub:
            activeDesc = "AI 整理中心（\(topicClusters.count) 个主题 · \(socraticInsights.count) 条提醒）"
        case .bookmarksManager:
            activeDesc = "所有书签管理页"
        case .policy:
            activeDesc = "AI 偏好设置页"
        case .externalFile(let path):
            let name = URL(fileURLWithPath: path).lastPathComponent
            activeAnchorTitle = name
            activeAnchorPreview = externalFileContents[path]
            activeDesc = "外部本地文件「\(name)」（原位编辑：\(path)）"
        }

        let tabSummaries: [HarnessWorkspaceSnapshot.TabSummary] = tabs.map { tab in
            let kindLabel: String
            switch tab.kind {
            case .write: kindLabel = "写作"
            case .rawArchive: kindLabel = "随记"
            case .anchor: kindLabel = "笔记"
            case .dynamicView: kindLabel = "AI视图"
            case .gardeningHub: kindLabel = "整理"
            case .bookmarksManager: kindLabel = "书签"
            case .policy: kindLabel = "偏好"
            case .externalFile: kindLabel = "外部文件"
            }
            return HarnessWorkspaceSnapshot.TabSummary(
                title: tab.title,
                kindLabel: kindLabel,
                isActive: tab.id == activeTabID
            )
        }

        let anchorSummaries = anchors.map { doc in
            HarnessWorkspaceSnapshot.AnchorSummary(
                id: doc.id,
                title: doc.title,
                isLocked: doc.isLocked,
                pendingHunkCount: pendingHunkCount(forAnchor: doc.id)
            )
        }

        let rawSummaries = entries.prefix(15).enumerated().map { idx, entry in
            let oneLine = entry.content
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return HarnessWorkspaceSnapshot.RawSummary(
                index: idx + 1,
                id: entry.id,
                timestamp: df.string(from: entry.createdAt),
                snippet: String(oneLine.prefix(120))
            )
        }

        var policyParts: [String] = []
        if !policy.styleRules.isEmpty {
            policyParts.append("写作风格：" + policy.styleRules.joined(separator: "；"))
        }
        if !policy.clusteringRules.isEmpty {
            policyParts.append("归类偏好：" + policy.clusteringRules.joined(separator: "；"))
        }

        return HarnessWorkspaceSnapshot(
            activeTabDescription: shareActiveTabContext ? activeDesc : "（已暂停共享当前页内容）",
            activeAnchorTitle: shareActiveTabContext ? activeAnchorTitle : nil,
            activeAnchorContentPreview: shareActiveTabContext ? activeAnchorPreview : nil,
            activeDynamicViewQuery: shareActiveTabContext ? activeViewQuery : nil,
            currentDraftPreview: (shareActiveTabContext && activeTab?.kind == .write) ? currentWritingDraft : "",
            openTabs: tabSummaries,
            anchors: anchorSummaries,
            recentEntries: rawSummaries,
            bookmarkFolders: bookmarkFolders.map(\.name),
            referencedContexts: references,
            policySummary: policyParts.joined(separator: "\n")
        )
    }

    private func resolveSidePanelReferences() -> [(title: String, content: String)] {
        func contentForReferencedTab(_ tab: BrowserTab) -> String? {
            switch tab.kind {
            case .anchor(let id): return pendingAnchorDraft(anchorID: id) ?? anchorContents[id]
            case .dynamicView(let id): return savedViews.first { $0.id == id }?.generatedMarkdown
            case .write: return draftsByTabID[tab.id]
            case .externalFile(let path): return pendingExternalDraft(path: path) ?? externalFileContents[path]
            default: return nil
            }
        }

        var refContexts: [(title: String, content: String)] = tabs
            .filter { referencedTabIDs.contains($0.id) && $0.id != activeTabID }
            .compactMap { tab in
                guard let content = contentForReferencedTab(tab) else { return nil }
                return (tab.title, content)
            }

        // 解析用户通过 `@` 或 `+` 显式引用的多标签页 / 笔记 / 书签分组 / 随记
        for mention in attachedMentions {
            switch mention {
            case .openTab(let id, let title):
                if let tab = tabs.first(where: { $0.id == id }), let content = contentForReferencedTab(tab) {
                    refContexts.append((title, content))
                }
            case .anchor(let id, let title):
                refContexts.append((title, anchorContents[id] ?? ""))
            case .bookmarkFolder(let fid, let name):
                let folderEntries = bookmarksRecursively(inFolder: fid)
                var combined: [String] = []
                for entry in folderEntries.prefix(8) {
                    switch entry.target {
                    case .anchor(let aid):
                        let body = anchorContents[aid] ?? ""
                        combined.append("#### \(entry.title)\n\(String(body.prefix(600)))")
                    case .dynamicView(let vid):
                        let body = savedViews.first { $0.id == vid }?.generatedMarkdown ?? ""
                        combined.append("#### \(entry.title)\n\(String(body.prefix(600)))")
                    }
                }
                if !combined.isEmpty {
                    refContexts.append(("书签分组:\(name)", combined.joined(separator: "\n\n")))
                }
            case .rawEntry(let rid, let title):
                if let entry = entries.first(where: { $0.id == rid }) {
                    refContexts.append(("随记:\(title)", entry.content))
                }
            }
        }

        return refContexts
    }
}
