import Foundation

// MARK: - Swift 6 Sendable JSON Value

public enum HarnessJSONValue: Codable, Hashable, Sendable {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case array([HarnessJSONValue])
    case object([String: HarnessJSONValue])
    case null

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let b = try? container.decode(Bool.self) {
            self = .bool(b)
        } else if let i = try? container.decode(Int.self) {
            self = .int(i)
        } else if let d = try? container.decode(Double.self) {
            self = .double(d)
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else if let arr = try? container.decode([HarnessJSONValue].self) {
            self = .array(arr)
        } else if let obj = try? container.decode([String: HarnessJSONValue].self) {
            self = .object(obj)
        } else {
            self = .null
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let s): try container.encode(s)
        case .int(let i): try container.encode(i)
        case .double(let d): try container.encode(d)
        case .bool(let b): try container.encode(b)
        case .array(let a): try container.encode(a)
        case .object(let o): try container.encode(o)
        case .null: try container.encodeNil()
        }
    }

    public var stringValue: String? {
        switch self {
        case .string(let s): return s
        case .int(let i): return String(i)
        case .double(let d): return String(d)
        case .bool(let b): return b ? "true" : "false"
        default: return nil
        }
    }

    public var intValue: Int? {
        switch self {
        case .int(let i): return i
        case .double(let d): return Int(d)
        case .string(let s): return Int(s.trimmingCharacters(in: .whitespaces))
        default: return nil
        }
    }

    public var boolValue: Bool? {
        switch self {
        case .bool(let b): return b
        case .string(let s):
            let lower = s.lowercased().trimmingCharacters(in: .whitespaces)
            if lower == "true" || lower == "1" { return true }
            if lower == "false" || lower == "0" { return false }
            return nil
        default: return nil
        }
    }
}

// MARK: - Tool Call, Trace & Workspace Snapshot Models

public struct AgentToolCall: Codable, Equatable, Sendable {
    public let name: String
    public let arguments: [String: HarnessJSONValue]

    public init(name: String, arguments: [String: HarnessJSONValue] = [:]) {
        self.name = name
        self.arguments = arguments
    }

    public func string(_ key: String) -> String? {
        arguments[key]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func int(_ key: String) -> Int? {
        arguments[key]?.intValue
    }

    public func bool(_ key: String) -> Bool? {
        arguments[key]?.boolValue
    }
}

public struct AgentToolExecutionResult: Sendable {
    public let toolName: String
    public let ok: Bool
    public let summary: String
    public let output: String
    public let proposalID: UUID?

    public init(toolName: String, ok: Bool, summary: String, output: String, proposalID: UUID? = nil) {
        self.toolName = toolName
        self.ok = ok
        self.summary = summary
        self.output = output
        self.proposalID = proposalID
    }
}

public struct AgentToolTrace: Identifiable, Hashable, Codable, Sendable {
    public let id: UUID
    public let toolName: String
    public let summary: String
    public let ok: Bool
    public let proposalID: UUID?

    public init(id: UUID = UUID(), toolName: String, summary: String, ok: Bool, proposalID: UUID? = nil) {
        self.id = id
        self.toolName = toolName
        self.summary = summary
        self.ok = ok
        self.proposalID = ok ? proposalID : nil
    }

    public init(result: AgentToolExecutionResult) {
        self.init(
            toolName: result.toolName, summary: result.summary, ok: result.ok, proposalID: result.proposalID
        )
    }
}

public struct HarnessWorkspaceSnapshot: Sendable {
    public struct TabSummary: Sendable {
        public let title: String
        public let kindLabel: String
        public let isActive: Bool

        public init(title: String, kindLabel: String, isActive: Bool) {
            self.title = title
            self.kindLabel = kindLabel
            self.isActive = isActive
        }
    }

    public struct AnchorSummary: Sendable {
        public let id: UUID
        public let title: String
        public let isLocked: Bool
        public let pendingHunkCount: Int

        public init(id: UUID, title: String, isLocked: Bool, pendingHunkCount: Int) {
            self.id = id
            self.title = title
            self.isLocked = isLocked
            self.pendingHunkCount = pendingHunkCount
        }
    }

    public struct RawSummary: Sendable {
        public let index: Int
        public let id: UUID
        public let timestamp: String
        public let snippet: String

        public init(index: Int, id: UUID, timestamp: String, snippet: String) {
            self.index = index
            self.id = id
            self.timestamp = timestamp
            self.snippet = snippet
        }
    }

    public let activeTabDescription: String
    public let activeAnchorTitle: String?
    public let activeAnchorContentPreview: String?
    public let activeDynamicViewQuery: String?
    public let currentDraftPreview: String
    public let openTabs: [TabSummary]
    public let anchors: [AnchorSummary]
    public let recentEntries: [RawSummary]
    public let bookmarkFolders: [String]
    public let referencedContexts: [(title: String, content: String)]
    public let policySummary: String

    public init(
        activeTabDescription: String,
        activeAnchorTitle: String? = nil,
        activeAnchorContentPreview: String? = nil,
        activeDynamicViewQuery: String? = nil,
        currentDraftPreview: String = "",
        openTabs: [TabSummary] = [],
        anchors: [AnchorSummary] = [],
        recentEntries: [RawSummary] = [],
        bookmarkFolders: [String] = [],
        referencedContexts: [(title: String, content: String)] = [],
        policySummary: String = ""
    ) {
        self.activeTabDescription = activeTabDescription
        self.activeAnchorTitle = activeAnchorTitle
        self.activeAnchorContentPreview = activeAnchorContentPreview
        self.activeDynamicViewQuery = activeDynamicViewQuery
        self.currentDraftPreview = currentDraftPreview
        self.openTabs = openTabs
        self.anchors = anchors
        self.recentEntries = recentEntries
        self.bookmarkFolders = bookmarkFolders
        self.referencedContexts = referencedContexts
        self.policySummary = policySummary
    }

    public func renderContextBlock() -> String {
        var lines: [String] = []
        lines.append("【当前工作区实时状态】")
        lines.append("- 当前激活页面：\(activeTabDescription)")

        if !openTabs.isEmpty {
            let tabStr = openTabs.map { ($0.isActive ? "*" : "") + "\($0.title)(\($0.kindLabel))" }.joined(separator: " | ")
            lines.append("- 已打开标签页：\(tabStr)")
        }

        if let title = activeAnchorTitle {
            lines.append("- 当前受保护笔记：「\(title)」")
            if let preview = activeAnchorContentPreview, !preview.isEmpty {
                lines.append("  正文摘录：\n\(String(preview.prefix(1500)))")
            }
        }

        if let viewQuery = activeDynamicViewQuery {
            lines.append("- 当前 AI 视图主题：「\(viewQuery)」")
        }

        let trimmedDraft = currentDraftPreview.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedDraft.isEmpty {
            lines.append("- 当前写作页草稿：\n\(String(trimmedDraft.prefix(1500)))")
        }

        if anchors.isEmpty {
            lines.append("- 受保护笔记列表：（暂无）")
        } else {
            let anchorLines = anchors.prefix(20).map { a in
                let lock = a.isLocked ? "已保护" : "未保护"
                let diff = a.pendingHunkCount > 0 ? "，\(a.pendingHunkCount)处待审建议" : ""
                return "  · 「\(a.title)」(\(lock)\(diff))"
            }
            lines.append("- 受保护笔记列表（共 \(anchors.count) 篇）：\n" + anchorLines.joined(separator: "\n"))
        }

        if recentEntries.isEmpty {
            lines.append("- 最近随记：（暂无）")
        } else {
            let rawLines = recentEntries.prefix(12).map { r in
                "  · [#\(r.index)] (\(r.timestamp)) \(r.snippet)"
            }
            lines.append("- 最近随记（按时间倒序，共 \(recentEntries.count) 条展示）：\n" + rawLines.joined(separator: "\n"))
        }

        if !bookmarkFolders.isEmpty {
            lines.append("- 书签分组：\(bookmarkFolders.joined(separator: "、"))")
        }

        if !referencedContexts.isEmpty { lines.append(renderManualReferences()) }

        if !policySummary.isEmpty {
            lines.append("- 用户长期 AI 偏好：\n\(policySummary)")
        }

        return lines.joined(separator: "\n")
    }

    fileprivate func renderManualReferences() -> String {
        guard !referencedContexts.isEmpty else { return "" }
        let items = referencedContexts.map { "  ### @\($0.title)\n  \(String($0.content.prefix(1200)))" }
        return "【用户手动引用的资料】\n" + items.joined(separator: "\n")
    }
}

public struct AgentHarnessTurnResult: Sendable {
    public let finalAnswer: String
    public let toolTraces: [AgentToolTrace]
    public let citedEntries: [RawEntry]

    public init(finalAnswer: String, toolTraces: [AgentToolTrace], citedEntries: [RawEntry]) {
        self.finalAnswer = finalAnswer
        self.toolTraces = toolTraces
        self.citedEntries = citedEntries
    }
}

// MARK: - Provider-Agnostic Multi-Step Agent Harness Engine

/// HarnessNotes 应用内 Agent 引擎：
/// - 跨所有 Provider（OpenCode Go 免费模型 / Ollama / OpenAI / Anthropic / Gemini）统一支持多步工具调用
/// - 严守两大铁律：绝不删除/覆写随记日志；绝不跳过行内审阅直接修改受保护笔记
/// - 工具调用期间向 UI 实时回调 AgentToolTrace；最终回复流式输出并剥离任何原始标签
public struct AgentHarnessEngine: Sendable {
    public let maxSteps: Int

    public init(maxSteps: Int = 5) {
        self.maxSteps = maxSteps
    }

    public static let toolCatalogPrompt: String = """
    你是 HarnessNotes 应用内置的智能工作台 Agent（Harness AI），你可以直接调用以下应用工具来帮助用户**真正操作界面、打开文档、整理笔记与管理书签**，不要再说“我无法操作界面”。

    ## 安全边界（必须遵守）
    1. 「随记」是永久追加记录，绝不能删除或覆写历史随记；需要把随记变成可编辑文档时，调用 `open_raw_entry`（`mode: "promote_to_anchor"` 或 `"continue_writing"`）。
    2. 已保存笔记的行内修改建议由 `propose_anchor_edit` 提交。明确的直接修改由应用单独处理，受保护笔记始终需要审阅。只有本轮成功的工具结果才能证明建议已生成。禁止把聊天中的改写文字、以前的回复或计划描述为已经生成建议、打开审阅或写入正文。
    3. 严禁虚构不存在的随记或笔记；不确定时先调用 `search_knowledge` 或查看工作区状态。

    ## 工具调用格式
    当你需要执行应用操作时，在回复中输出一个或多个 `<tool_call>` JSON 块（可连续调用多个工具），系统会立刻执行并将结果以 `<tool_result>` 返回给你，随后你再继续下一步或给用户简明结论：
    <tool_call>{"name": "工具名", "arguments": {"参数": "值"}}</tool_call>

    注意：
    - 当用户要求“打开刚才写的文档 / 打开某篇笔记 / 把随记转成笔记 / 收藏到分组 / 写进随记 / 修改某篇笔记 / 调整视图 / 开始整理”时，**必须直接调用对应工具执行**，不要只口头指导用户去点按钮！
    - 仅当不需要任何工具操作（纯问答、头脑风暴、讨论观点）时，才直接输出中文回复。
    - 最终给用户的答复应简洁、自然、使用中文，不要输出 `<tool_call>` 原始 JSON。

    ## 可用工具清单
    1. `open_anchor` — 在新标签页打开一篇已有的受保护笔记。
       参数：`{"title": "笔记标题或关键词"}`（留空则打开最近更新的一篇笔记）
    2. `open_raw_entry` — 打开某条随记进行编辑或查看（当用户说“打开刚才写的文档”且内容在随记里时优先用这个！）。
       参数：`{"index": 1, "keyword": "可选关键词", "mode": "continue_writing" | "promote_to_anchor" | "archive"}`
       说明：`index` 为最近随记编号（1 = 最新一条）；`continue_writing` 会在新写作页载入继续写；`promote_to_anchor` 会直接转为可编辑受保护笔记并打开；`archive` 切换到随记列表页。
    3. `read_anchor` — 读取某篇受保护笔记的完整正文（用于审阅、总结或回答问题）。
       参数：`{"title": "笔记标题或关键词"}`
    4. `search_knowledge` — 用本地混合语义检索搜索全部历史随记与笔记。
       参数：`{"query": "检索语义或关键词", "limit": 6}`
    5. `capture_raw_entry` — 将一段内容永久存入「随记」。
       参数：`{"content": "要保存的 Markdown 内容"}`
    6. `create_anchor_note` — 创建一篇新的受保护笔记并立即打开标签页。
       参数：`{"title": "笔记标题", "content": "完整 Markdown 正文", "folder": "可选：顺便收藏到的书签分组名"}`
    7. `propose_anchor_edit` — 为已保存笔记提交行内红删绿增修改建议。成功后应用在回复里显示「查看修改建议」，由用户打开并审阅。
       参数：`{"title": "笔记标题（留空默认当前打开的笔记）", "instruction": "具体的修改、补充、精简或大纲起草要求"}`
    8. `update_current_draft` — 在当前写作页草稿中追加或写入内容（仅当用户明确让你帮写/扩写/起草到当前写作页时调用）。
       参数：`{"content": "Markdown 文本", "mode": "append" | "replace"}`
    9. `create_bookmark_folder` — 新建一个书签分组。
       参数：`{"name": "分组名称"}`
    10. `bookmark_document` — 将指定笔记（或当前页面）收藏到某个书签分组（分组不存在时自动创建）。
       参数：`{"title": "笔记标题（留空默认当前页）", "folder": "书签分组名（留空放书签栏顶层）"}`
    11. `compile_ai_view` — 围绕某个主题在独立标签页生成一份带来源的 AI 视图。
       参数：`{"query": "视图主题或问题", "layout": "outline" | "timeline" | "comparisonTable" | "cardGrid"}`
    12. `steer_active_view` — 按用户反馈调整当前打开的 AI 视图结构或风格。
       参数：`{"feedback": "用户的调整要求"}`
    13. `run_ai_gardening` — 立即运行一次后台 AI 整理（聚合同类随记、发现思考提醒、为受保护笔记提建议）。
       参数：`{}`
    14. `save_ai_preference` — 保存一条长期 AI 偏好（写作风格或归类规则）。
       参数：`{"rule": "偏好描述", "category": "writing_style" | "clustering"}`
    15. `navigate_app` — 切换工作区页面或写作模式。
       参数：`{"target": "write" | "raw_archive" | "gardening" | "bookmarks" | "policy" | "zen_mode" | "outline"}`
    """

    public static let chatOnlyPrompt: String = """
    你是 HarnessNotes 内置的个人认知助手，当前处于「仅对话与手动引用」模式。
    - 根据对话和用户手动引用的资料回答。需要其他笔记时，请用户手动添加。
    - 当前模式下不要输出任何 `<tool_call>`，也不要声称你已经修改了文件或界面。
    - 请清晰、自然地用中文回答。
    """

    public func runTurn(
        userPrompt: String,
        workspaceSnapshot: HarnessWorkspaceSnapshot,
        recalledEntries: [RawEntry],
        conversationHistory: [LLMMessage],
        provider: any LLMProvider,
        model: String,
        allowTools: Bool = true,
        executeTool: @Sendable (AgentToolCall) async -> AgentToolExecutionResult,
        onToolExecuted: (@Sendable (AgentToolTrace) async -> Void)? = nil,
        onStreamingAnswerDelta: (@Sendable (String) async -> Void)? = nil
    ) async throws -> AgentHarnessTurnResult {
        var recallBlock = ""
        let includedEntries = allowTools ? recalledEntries : []
        if !includedEntries.isEmpty {
            let formatted = includedEntries.enumerated().map { idx, e in
                "[#\(idx + 1)] \(String(e.content.prefix(320)))"
            }.joined(separator: "\n")
            recallBlock = "\n\n【自动语义召回的相关历史随记】\n\(formatted)"
        }

        let baseInstruction = allowTools ? Self.toolCatalogPrompt : Self.chatOnlyPrompt
        let contextBlock = allowTools ? workspaceSnapshot.renderContextBlock() : workspaceSnapshot.renderManualReferences()
        let systemPrompt = """
        \(baseInstruction)

        \(contextBlock)\(recallBlock)
        """

        var messages: [LLMMessage] = [LLMMessage(role: .system, content: systemPrompt)]
        messages.append(contentsOf: conversationHistory.suffix(8))
        messages.append(LLMMessage(role: .user, content: userPrompt))

        var allTraces: [AgentToolTrace] = []
        var finalAnswer = ""
        let stepLimit = allowTools ? maxSteps : 1

        for step in 0..<stepLimit {
            var rawStepOutput = ""
            var streamedProse = ""
            var decidedAsToolTurn = false
            var startedStreamingProse = false
            var suppressProse = false

            let stream = provider.streamChat(
                messages: messages,
                options: LLMRequestOptions(model: model, temperature: step == 0 ? 0.25 : 0.3)
            )

            for try await piece in stream {
                rawStepOutput.append(piece)

                if !decidedAsToolTurn {
                    let trimmed = rawStepOutput.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty {
                        continue
                    }
                    // 检测是否为工具调用前缀（或包含 <tool_call>）
                    if trimmed.contains("<tool_call>")
                        || "<tool_call>".hasPrefix(trimmed)
                        || (trimmed.hasPrefix("```") && trimmed.count < 24) {
                        if trimmed.contains("<tool_call>") {
                            decidedAsToolTurn = true
                        }
                        continue
                    }
                    // 已确认不是工具调用开头 -> 流式输出（但仍防备句尾突然出现 <tool_call>）
                    if rawStepOutput.contains("<tool_call>") {
                        decidedAsToolTurn = true
                        continue
                    }
                    startedStreamingProse = true
                    let safeDelta = Self.stripIncompleteToolTag(rawStepOutput)
                    if !suppressProse {
                        suppressProse = Self.hasUnverifiedAnchorEditClaim(String(safeDelta.suffix(160)), traces: allTraces)
                    }
                    guard !suppressProse else { continue }
                    if safeDelta.count > streamedProse.count {
                        let newChunk = String(safeDelta.dropFirst(streamedProse.count))
                        streamedProse = safeDelta
                        if !newChunk.isEmpty {
                            await onStreamingAnswerDelta?(newChunk)
                        }
                    }
                }
            }

            let parsedCalls = allowTools ? Self.parseToolCalls(from: rawStepOutput) : []
            if parsedCalls.isEmpty {
                let answer = Self.stripToolCallBlocks(from: rawStepOutput).trimmingCharacters(in: .whitespacesAndNewlines)
                if Self.hasUnverifiedAnchorEditClaim(answer, traces: allTraces) {
                    finalAnswer = allTraces.last(where: { $0.ok && $0.proposalID != nil })?.summary
                        ?? "本轮没有执行这项笔记修改。请明确要修改的笔记和内容后重试。"
                } else {
                    finalAnswer = answer
                }
                if !startedStreamingProse && !finalAnswer.isEmpty {
                    await onStreamingAnswerDelta?(finalAnswer)
                }
                break
            }

            // 执行本步所有工具调用
            messages.append(LLMMessage(role: .assistant, content: rawStepOutput))
            var observations: [String] = []

            for call in parsedCalls {
                let res = await executeTool(call)
                let trace = AgentToolTrace(result: res)
                allTraces.append(trace)
                await onToolExecuted?(trace)
                observations.append(
                    "<tool_result name=\"\(res.toolName)\" ok=\"\(res.ok)\">\(res.summary)\n\(res.output)</tool_result>"
                )
            }

            messages.append(
                LLMMessage(
                    role: .user,
                    content: observations.joined(separator: "\n") + "\n请根据上述工具执行结果继续下一步工具调用，或用简明自然的中文向用户汇报最终结果（不要再输出 <tool_call>）。"
                )
            )
        }

        // 若达到最大步数且模型没再补总结，则用执行摘要收尾
        if finalAnswer.isEmpty && !allTraces.isEmpty {
            finalAnswer = allTraces.map { ($0.ok ? "✓ " : "✕ ") + $0.summary }.joined(separator: "\n")
        }

        return AgentHarnessTurnResult(
            finalAnswer: finalAnswer,
            toolTraces: allTraces,
            citedEntries: includedEntries
        )
    }

    private static func hasUnverifiedAnchorEditClaim(_ text: String, traces: [AgentToolTrace]) -> Bool {
        let savedAnchor = #"已(?:经)?(?:帮你|为你|替你|成功|直接|自动|按[^，。！？\n]{1,20}){0,2}(?:修改|改写|重写|更新|保存|写入|覆盖|应用)(?:了|到|进|至|好)?[^，。！？\n]{0,24}(?:原文|正文|笔记|文档)|(?:原文|正文|笔记|文档)[^，。！？\n]{0,16}已(?:经)?(?:修改|改写|重写|更新|保存|写入|覆盖)"#
        let review = #"已(?:经)?(?:帮你|为你|替你|成功|自动){0,2}(?:生成|提交|保存)[^，。！？\n]{0,24}(?:修改建议|行内建议|待审建议|审阅建议)|(?:修改建议|行内建议|待审建议|审阅建议)[^，。！？\n]{0,16}已(?:经)?(?:生成|提交|保存)"#
        let openedReview = #"已(?:经)?[^，。！？\n]{0,22}打开[^，。！？\n]{0,12}(?:审阅|建议栏)"#
        if text.range(of: savedAnchor, options: .regularExpression) != nil
            || text.range(of: openedReview, options: .regularExpression) != nil { return true }
        return !traces.contains { $0.ok && $0.proposalID != nil }
            && text.range(of: review, options: .regularExpression) != nil
    }

    // MARK: - Tool Call Parsing Helpers

    public static func parseToolCalls(from text: String) -> [AgentToolCall] {
        guard let regex = try? NSRegularExpression(
            pattern: #"<tool_call>\s*([\s\S]*?)\s*</tool_call>"#,
            options: [.caseInsensitive]
        ) else { return [] }

        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        var results: [AgentToolCall] = []
        let decoder = JSONDecoder()

        for m in matches where m.numberOfRanges >= 2 {
            var payload = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            // 容错：剥离模型可能多写的 ```json ... ``` 围栏
            if payload.hasPrefix("```") {
                if let firstNL = payload.firstIndex(of: "\n") {
                    payload = String(payload[payload.index(after: firstNL)...])
                }
                if payload.hasSuffix("```") {
                    payload = String(payload.dropLast(3))
                }
                payload = payload.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard let data = payload.data(using: .utf8) else { continue }
            if let call = try? decoder.decode(AgentToolCall.self, from: data) {
                results.append(call)
            } else if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let name = obj["name"] as? String {
                // 容错：当模型把 arguments 省略或写成顶层字段时也能正确解析
                let rawArgs = (obj["arguments"] as? [String: Any]) ?? [:]
                let converted = convertJSONDictionary(rawArgs)
                results.append(AgentToolCall(name: name, arguments: converted))
            }
        }
        return results
    }

    public static func stripToolCallBlocks(from text: String) -> String {
        guard let regex = try? NSRegularExpression(
            pattern: #"<tool_call>[\s\S]*?</tool_call>"#,
            options: [.caseInsensitive]
        ) else { return text }
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
    }

    private static func stripIncompleteToolTag(_ text: String) -> String {
        if let idx = text.range(of: "<tool_call", options: .caseInsensitive) {
            return String(text[..<idx.lowerBound])
        }
        return text
    }

    private static func convertJSONDictionary(_ dict: [String: Any]) -> [String: HarnessJSONValue] {
        var out: [String: HarnessJSONValue] = [:]
        for (k, v) in dict {
            out[k] = convertAny(v)
        }
        return out
    }

    private static func convertAny(_ value: Any) -> HarnessJSONValue {
        if let s = value as? String { return .string(s) }
        if let b = value as? Bool { return .bool(b) }
        if let i = value as? Int { return .int(i) }
        if let d = value as? Double { return .double(d) }
        if let arr = value as? [Any] { return .array(arr.map(convertAny)) }
        if let obj = value as? [String: Any] { return .object(convertJSONDictionary(obj)) }
        return .null
    }
}
