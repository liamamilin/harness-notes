import Foundation

public enum GardeningStage: Sendable {
    case topics, insights, proposals

    public var displayName: String {
        switch self {
        case .topics: return "归纳随记主题…"
        case .insights: return "检查思考提醒…"
        case .proposals: return "检查笔记修改建议…"
        }
    }
}

/// B. GardeningActor（后台自主园艺调谐循环 — Reconciliation Kernel）
/// - 读取 `policy/constitution.yaml` 与最近 `steering_history.jsonl`
/// - 流沙区自动聚类 -> 写入 `compiled/topics/`（JSON 索引 + 透明可读 `.md` 文件）
/// - 苏格拉底观点冲突与演化探测 -> 生成 `SocraticInsight` 回顾卡片
/// - 自动匹配锁定锚点文档 -> 仅通过 `AnchorStore.submitProposal` 提交行内 Diff PR（严格遵守安全阀铁律）
/// - 支持基于 `raw/` 一键全量重编 `compiled/`（绝不触碰 `raw/`、`anchors/` 与 `policy/bookmarks.json`）
public actor GardeningActor {
    private let layout: VaultLayout
    private let rawStore: RawStreamStore
    private let database: DatabaseManager
    private let policyStore: PolicyStore
    private let anchorStore: AnchorStore
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(
        layout: VaultLayout,
        rawStore: RawStreamStore,
        database: DatabaseManager,
        policyStore: PolicyStore,
        anchorStore: AnchorStore
    ) throws {
        self.layout = layout
        self.rawStore = rawStore
        self.database = database
        self.policyStore = policyStore
        self.anchorStore = anchorStore
        try layout.ensureDirectoriesExist()

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        self.encoder = encoder

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.decoder = decoder
    }

    // MARK: - Persistence Readers / Updaters

    public func loadTopics() throws -> [TopicCluster] {
        guard FileManager.default.fileExists(atPath: layout.topicsIndexFileURL.path) else {
            return []
        }
        let data = try Data(contentsOf: layout.topicsIndexFileURL)
        return try decoder.decode([TopicCluster].self, from: data)
            .sorted { $0.entryIDs.count > $1.entryIDs.count }
    }

    public func loadInsights() throws -> [SocraticInsight] {
        guard FileManager.default.fileExists(atPath: layout.insightsFileURL.path) else {
            return []
        }
        let data = try Data(contentsOf: layout.insightsFileURL)
        return try decoder.decode([SocraticInsight].self, from: data)
            .sorted { $0.createdAt > $1.createdAt }
    }

    public func loadRunReports() throws -> [GardeningRunReport] {
        guard FileManager.default.fileExists(atPath: layout.gardeningRunsFileURL.path) else {
            return []
        }
        let data = try Data(contentsOf: layout.gardeningRunsFileURL)
        return try decoder.decode([GardeningRunReport].self, from: data)
            .sorted { $0.completedAt > $1.completedAt }
    }

    public func updateInsightStatus(id: UUID, status: InsightStatus) throws -> [SocraticInsight] {
        var all = try loadInsights()
        if let idx = all.firstIndex(where: { $0.id == id }) {
            all[idx].status = status
            try saveInsights(all)
        }
        return all
    }

    // MARK: - Core Reconciliation Loop

    /// 执行一次完整的后台园艺调谐周期
    @discardableResult
    public func runReconciliationCycle(
        trigger: String = "manual",
        provider: any LLMProvider,
        model: String,
        embeddingProvider: (any EmbeddingProvider)? = nil,
        embeddingModelKey: String? = nil,
        onStage: @Sendable (GardeningStage) async -> Void = { _ in }
    ) async throws -> GardeningRunReport {
        let startTime = Date()
        let entries = try await rawStore.readAll(newestFirst: true)
        let policy = try await policyStore.loadPolicy()
        let recentSteering = try await policyStore.loadSteeringHistory().prefix(6)

        guard !entries.isEmpty else {
            let emptyReport = GardeningRunReport(
                trigger: trigger,
                processedEntryCount: 0,
                topicsGenerated: 0,
                insightsGenerated: 0,
                proposalsGenerated: 0,
                durationSeconds: Date().timeIntervalSince(startTime),
                modelUsed: model
            )
            try appendRunReport(emptyReport)
            return emptyReport
        }

        // 1. 流沙区主题聚类（compiled/topics/）
        try Task.checkCancellation()
        await onStage(.topics)
        let (topics, clusterFallback) = await buildTopicClusters(
            entries: entries,
            policy: policy,
            steeringHints: Array(recentSteering),
            provider: provider,
            model: model
        )
        try Task.checkCancellation()
        try saveTopicsAndMarkdown(topics, allEntries: entries)

        // 2. 苏格拉底观点冲突与演化探测（compiled/insights/）
        await onStage(.insights)
        let existingInsights = (try? loadInsights()) ?? []
        let (newInsights, insightFallback) = await detectSocraticInsights(
            entries: entries,
            policy: policy,
            existingTitles: Set(existingInsights.map(\.title)),
            provider: provider,
            model: model
        )
        try Task.checkCancellation()
        if !newInsights.isEmpty {
            let mergedInsights = newInsights + existingInsights
            try saveInsights(Array(mergedInsights.prefix(40)))
        }

        // 3. 锚点区自动匹配与行内 Diff PR 生成（严守 isLocked 安全阀）
        await onStage(.proposals)
        let proposalsCreated = try await generateAnchorProposalsIfRelevant(
            entries: entries,
            policy: policy,
            provider: provider,
            model: model,
            embeddingProvider: embeddingProvider,
            embeddingModelKey: embeddingModelKey
        )

        try Task.checkCancellation()
        let report = GardeningRunReport(
            trigger: trigger,
            processedEntryCount: entries.count,
            topicsGenerated: topics.count,
            insightsGenerated: newInsights.count,
            proposalsGenerated: proposalsCreated,
            durationSeconds: Date().timeIntervalSince(startTime),
            modelUsed: model,
            usedOfflineFallback: clusterFallback && insightFallback
        )
        try appendRunReport(report)
        return report
    }

    /// 一键全量重编：重建索引后按原始随记及偏好重新生成主题与洞察。
    /// 铁律：绝不触碰 raw/、anchors/ 以及 policy/bookmarks.json！
    @discardableResult
    public func rebuildCompiledKnowledge(
        provider: any LLMProvider,
        model: String,
        embeddingProvider: (any EmbeddingProvider)? = nil,
        embeddingModelKey: String? = nil,
        onStage: @Sendable (GardeningStage) async -> Void = { _ in }
    ) async throws -> GardeningRunReport {
        try Task.checkCancellation()
        let entries = try await rawStore.readAll(newestFirst: true)
        try await database.rebuildIndex(from: entries)

        return try await runReconciliationCycle(
            trigger: "rebuild",
            provider: provider,
            model: model,
            embeddingProvider: embeddingProvider,
            embeddingModelKey: embeddingModelKey,
            onStage: onStage
        )
    }

    // MARK: - Stage 1: Sand Zone Clustering

    private func buildTopicClusters(
        entries: [RawEntry],
        policy: UserPolicy,
        steeringHints: [SteeringDiff],
        provider: any LLMProvider,
        model: String
    ) async -> ([TopicCluster], Bool) {
        let sample = Array(entries.prefix(40))
        let numbered = sample.enumerated().map { idx, e in
            "[\(idx + 1)] \(e.content.replacingOccurrences(of: "\n", with: " ").prefix(220))"
        }.joined(separator: "\n")

        let steeringNote = steeringHints.isEmpty
            ? "无"
            : steeringHints.map { "- \($0.userFeedback)" }.joined(separator: "\n")

        let systemPrompt = """
        你是 HarnessNotes 的后台园艺聚类器（GardeningActor）。请将用户的原始碎片流聚合成 2 到 5 个精炼主题。
        必须遵守用户的认知宪法：
        \(policy.renderedForPrompt())
        用户近期纠偏偏好：
        \(steeringNote)

        请仅输出严格的 JSON 数组（不要输出 Markdown 代码围栏或额外说明），格式如下：
        [{"title":"主题名","summary":"一句话骨架结论","entry_indices":[1,2],"keywords":["关键词1","关键词2"]}]
        """

        let userPrompt = "原始记录列表（共 \(sample.count) 条）：\n\(numbered)"

        if let rawJSON = await collectLLMText(
            messages: [
                LLMMessage(role: .system, content: systemPrompt),
                LLMMessage(role: .user, content: userPrompt)
            ],
            provider: provider,
            model: model,
            temperature: 0.2,
            disableThinking: true
        ),
           let parsed = Self.decodeJSONArray(LLMTopicDTO.self, from: rawJSON),
           !parsed.isEmpty {
            let clusters: [TopicCluster] = parsed.compactMap { dto in
                let ids: [UUID] = dto.entryIndices.compactMap { idx in
                    let zeroBased = idx - 1
                    return sample.indices.contains(zeroBased) ? sample[zeroBased].id : nil
                }
                let finalIDs = ids.isEmpty ? [sample[0].id] : Array(Set(ids))
                return TopicCluster(
                    title: dto.title.trimmingCharacters(in: .whitespacesAndNewlines),
                    summary: dto.summary.trimmingCharacters(in: .whitespacesAndNewlines),
                    entryIDs: finalIDs,
                    keywords: dto.keywords ?? []
                )
            }
            if !clusters.isEmpty {
                return (clusters, false)
            }
        }

        // 确定性离线回退：按 #标签 与来源聚合，保证离线或小模型输出非标准 JSON 时依然产出可用主题
        return (Self.deterministicFallbackClusters(from: sample), true)
    }

    private static func deterministicFallbackClusters(from entries: [RawEntry]) -> [TopicCluster] {
        var buckets: [String: [RawEntry]] = [:]
        for entry in entries {
            let tags = (entry.metadata["tags"] ?? "")
                .split(separator: ",")
                .map { String($0).trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            let key = tags.first ?? entry.source.displayName
            buckets[key, default: []].append(entry)
        }

        return buckets.sorted { $0.value.count > $1.value.count }.prefix(6).map { key, group in
            let lead = group.first?.content.replacingOccurrences(of: "\n", with: " ").prefix(90) ?? ""
            return TopicCluster(
                title: key,
                summary: "聚合 \(group.count) 条相关碎片，核心脉络：\(lead)…",
                entryIDs: group.map(\.id),
                keywords: [key]
            )
        }
    }

    // MARK: - Stage 2: Socratic Contradiction & Evolution Detection

    private func detectSocraticInsights(
        entries: [RawEntry],
        policy: UserPolicy,
        existingTitles: Set<String>,
        provider: any LLMProvider,
        model: String
    ) async -> ([SocraticInsight], Bool) {
        guard entries.count >= 2 else { return ([], false) }
        let sample = Array(entries.prefix(30))
        let numbered = sample.enumerated().map { idx, e in
            "[\(idx + 1)] \(e.content.replacingOccurrences(of: "\n", with: " ").prefix(200))"
        }.joined(separator: "\n")

        let systemPrompt = """
        你是 HarnessNotes 的苏格拉底式思考教练。请审视用户的原始碎片流，找出 1 到 2 个最值得用户深思的：
        - contradiction（前后观点张力或潜在冲突）
        - evolution（想法如何从早期演化到后期）
        - openQuestion（反复出现但尚未敲定的关键决策）

        遵守用户认知宪法：
        \(policy.renderedForPrompt())

        仅输出严格 JSON 数组（无代码围栏），格式：
        [{"kind":"contradiction","title":"简短标题","prompt_question":"向用户提出一个尖锐具体的问题","evidence_summary":"概括相关碎片证据","entry_indices":[1,3]}]
        """

        if let rawJSON = await collectLLMText(
            messages: [
                LLMMessage(role: .system, content: systemPrompt),
                LLMMessage(role: .user, content: "原始记录：\n\(numbered)")
            ],
            provider: provider,
            model: model,
            temperature: 0.3,
            disableThinking: true
        ),
           let parsed = Self.decodeJSONArray(LLMInsightDTO.self, from: rawJSON),
           !parsed.isEmpty {
            let mapped: [SocraticInsight] = parsed.compactMap { dto in
                let title = dto.title.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty, !existingTitles.contains(title) else { return nil }
                let kind = InsightKind(rawValue: dto.kind) ?? .openQuestion
                let ids: [UUID] = dto.entryIndices.compactMap { idx in
                    let i = idx - 1
                    return sample.indices.contains(i) ? sample[i].id : nil
                }
                return SocraticInsight(
                    kind: kind,
                    title: title,
                    promptQuestion: dto.promptQuestion.trimmingCharacters(in: .whitespacesAndNewlines),
                    evidenceSummary: dto.evidenceSummary.trimmingCharacters(in: .whitespacesAndNewlines),
                    relatedEntryIDs: ids
                )
            }
            return (mapped, false)
        }

        // 离线兜底：若尚无回顾卡片，自动基于最近 2 条碎片生成 1 张苏格拉底回顾卡
        let fallbackTitle = "最近思考的主线收敛检查"
        if !existingTitles.contains(fallbackTitle) {
            let pair = Array(sample.prefix(2))
            let snippet = pair.map { "「\($0.content.prefix(42))…」" }.joined(separator: " 与 ")
            let insight = SocraticInsight(
                kind: .openQuestion,
                title: fallbackTitle,
                promptQuestion: "你最近记录了 \(snippet)，这两条想法是否指向同一个核心原则，还是存在取舍边界？",
                evidenceSummary: "由后台园艺基于最近 \(pair.count) 条原始流自动提炼（连接本地或云端大模型后可深度分析冲突）。",
                relatedEntryIDs: pair.map(\.id)
            )
            return ([insight], true)
        }
        return ([], true)
    }

    // MARK: - Stage 3: Automatic Anchor Zone PR Generation (Safety Valve Guarded)

    private func generateAnchorProposalsIfRelevant(
        entries: [RawEntry],
        policy: UserPolicy,
        provider: any LLMProvider,
        model: String,
        embeddingProvider: (any EmbeddingProvider)?,
        embeddingModelKey: String?
    ) async throws -> Int {
        let lockedAnchors = try await anchorStore.listAnchors().filter(\.isLocked)
        guard !lockedAnchors.isEmpty else { return 0 }

        let existingProposals = try await anchorStore.listProposals()
        var createdCount = 0

        for anchor in lockedAnchors {
            try Task.checkCancellation()
            let anchorContent = (try? await anchorStore.readContent(of: anchor)) ?? ""
            guard !anchorContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }

            // 已在历史 PR 中处理过的原始条目不再重复发 PR
            let alreadyProposedIDs = Set(
                existingProposals
                    .filter { $0.targetAnchorID == anchor.id }
                    .flatMap(\.sourceRawEntryIDs)
            )

            // 用锚点标题 + 关键内容做混合召回，找出高度相关且尚未合并的新碎片
            let queryText = "\(anchor.title) \(anchorContent.prefix(260))"
            var queryVec: [Float]? = nil
            if let embeddingProvider {
                queryVec = try? await embeddingProvider.embed(text: queryText)
            }
            let hits = try await database.hybridSearch(
                query: anchor.title,
                queryVector: queryVec,
                embeddingModel: embeddingModelKey ?? embeddingProvider?.modelName,
                limit: 8
            )

            let freshRelevant = hits
                .map(\.entry)
                .filter { !alreadyProposedIDs.contains($0.id) }
                .filter { entry in
                    // 若原文已经包含这段碎片的显著片段，说明早已合并，跳过
                    let probe = String(entry.content.prefix(18))
                    return !anchorContent.contains(probe)
                }

            guard !freshRelevant.isEmpty else { continue }
            let selected = Array(freshRelevant.prefix(3))

            let addition = await draftAnchorProposalAddition(
                anchor: anchor,
                anchorContent: anchorContent,
                freshEntries: selected,
                policy: policy,
                provider: provider,
                model: model
            )
            try Task.checkCancellation()

            let trimmedAddition = addition.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedAddition.isEmpty else { continue }

            let hunk = DiffHunk(
                anchorParagraphIndex: nil,
                originalText: "",
                proposedText: trimmedAddition,
                rationale: "后台园艺发现 \(selected.count) 条与「\(anchor.title)」高度相关的新原始碎片，建议补充。",
                sourceRawEntryIDs: selected.map(\.id),
                status: .pending
            )

            let diffPatch = trimmedAddition
                .components(separatedBy: .newlines)
                .map { "+\($0)" }
                .joined(separator: "\n")

            let proposal = ChangeProposal(
                targetAnchorID: anchor.id,
                sourceRawEntryIDs: selected.map(\.id),
                rationale: "后台 Gardening 自动匹配到 \(selected.count) 条相关新碎片，已生成行内 Diff 建议等待审阅。",
                diffPatch: "@@ 后台园艺建议补充 @@\n\(diffPatch)",
                proposedAddition: trimmedAddition,
                hunks: [hunk],
                status: .pending
            )

            // 安全阀铁律：只通过 submitProposal 提交 PR，绝不修改 anchors/*.md！
            _ = try await anchorStore.submitProposal(proposal)
            createdCount += 1
        }

        return createdCount
    }

    private func draftAnchorProposalAddition(
        anchor: AnchorDocument,
        anchorContent: String,
        freshEntries: [RawEntry],
        policy: UserPolicy,
        provider: any LLMProvider,
        model: String
    ) async -> String {
        let snippets = freshEntries.enumerated().map { idx, e in
            "[#\(idx + 1)] \(e.content)"
        }.joined(separator: "\n")

        let systemPrompt = """
        你是 HarnessNotes 的后台园艺 PR 起草器。目标文档「\(anchor.title)」是用户锁定的锚点文档。
        请把新发现的相关原始流碎片提炼成一段克制、简洁、可直接追加在文档末尾的 Markdown 补充小节（包含 ### 小标题与 2-4 条要点，每条带 `[#编号]` 溯源）。
        遵守用户认知宪法：
        \(policy.renderedForPrompt())
        直接输出 Markdown 段落，不要寒暄或代码围栏。
        """

        let userPrompt = """
        【锚点文档现状（节选）】
        \(anchorContent.prefix(1200))

        【新发现的相关原始流碎片】
        \(snippets)
        """

        if let generated = await collectLLMText(
            messages: [
                LLMMessage(role: .system, content: systemPrompt),
                LLMMessage(role: .user, content: userPrompt)
            ],
            provider: provider,
            model: model,
            temperature: 0.25
        ),
           !generated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return generated
        }

        // 离线回退：结构化整理原话待审
        let bullets = freshEntries.enumerated().map { idx, e in
            "- \(e.content) `[#\(idx + 1)]`"
        }.joined(separator: "\n")
        return "### 近期演进补充（后台园艺建议）\n\(bullets)"
    }

    // MARK: - Persistence & LLM Helpers

    private func saveTopicsAndMarkdown(_ topics: [TopicCluster], allEntries: [RawEntry]) throws {
        try layout.ensureDirectoriesExist()
        let data = try encoder.encode(topics)
        try data.write(to: layout.topicsIndexFileURL, options: .atomic)

        let byID = Dictionary(uniqueKeysWithValues: allEntries.map { ($0.id, $0) })
        // 同步生成透明可读的 compiled/topics/*.md，让 Finder / 外部工具也能直接阅读编译层
        let fm = FileManager.default
        if let existingFiles = try? fm.contentsOfDirectory(at: layout.compiledTopicsDirectoryURL, includingPropertiesForKeys: nil) {
            for f in existingFiles where f.pathExtension == "md" {
                try? fm.removeItem(at: f)
            }
        }
        for topic in topics {
            let slug = Self.slugify(topic.title)
            let mdURL = layout.compiledTopicsDirectoryURL.appendingPathComponent("\(slug).md")
            let quotes = topic.entryIDs.compactMap { byID[$0] }.map { "- \($0.content)" }.joined(separator: "\n")
            let md = """
            # \(topic.title)

            > \(topic.summary)

            ## 关联原始流（\(topic.entryIDs.count) 条）
            \(quotes)
            """
            try? md.write(to: mdURL, atomically: true, encoding: .utf8)
        }
    }

    private func saveInsights(_ insights: [SocraticInsight]) throws {
        try layout.ensureDirectoriesExist()
        let data = try encoder.encode(insights)
        try data.write(to: layout.insightsFileURL, options: .atomic)
    }

    private func appendRunReport(_ report: GardeningRunReport) throws {
        try layout.ensureDirectoriesExist()
        var history = (try? loadRunReports()) ?? []
        history.insert(report, at: 0)
        let trimmed = Array(history.prefix(30))
        let data = try encoder.encode(trimmed)
        try data.write(to: layout.gardeningRunsFileURL, options: .atomic)
    }

    private func collectLLMText(
        messages: [LLMMessage],
        provider: any LLMProvider,
        model: String,
        temperature: Double,
        disableThinking: Bool = false
    ) async -> String? {
        var result = ""
        do {
            let stream = provider.streamChat(
                messages: messages,
                options: LLMRequestOptions(model: model, temperature: temperature, disableThinking: disableThinking)
            )
            for try await chunk in stream {
                result.append(chunk)
            }
            let cleaned = result.trimmingCharacters(in: .whitespacesAndNewlines)
            return cleaned.isEmpty ? nil : cleaned
        } catch {
            return nil
        }
    }

    private static func decodeJSONArray<T: Decodable>(_ type: T.Type, from raw: String) -> [T]? {
        let cleaned = raw
            .replacingOccurrences(of: "```json", with: "")
            .replacingOccurrences(of: "```", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let start = cleaned.firstIndex(of: "["),
              let end = cleaned.lastIndex(of: "]"),
              start <= end else {
            return nil
        }
        let slice = String(cleaned[start...end])
        guard let data = slice.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode([T].self, from: data)
    }

    private static func slugify(_ text: String) -> String {
        let allowed = CharacterSet.alphanumerics
        let mapped = text.lowercased().unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" }
        let joined = String(mapped).components(separatedBy: "-").filter { !$0.isEmpty }.prefix(5).joined(separator: "-")
        return joined.isEmpty ? "topic-\(UUID().uuidString.prefix(6).lowercased())" : joined
    }
}

// MARK: - Internal JSON DTOs

private struct LLMTopicDTO: Decodable {
    let title: String
    let summary: String
    let entryIndices: [Int]
    let keywords: [String]?

    enum CodingKeys: String, CodingKey {
        case title
        case summary
        case entryIndices = "entry_indices"
        case keywords
    }
}

private struct LLMInsightDTO: Decodable {
    let kind: String
    let title: String
    let promptQuestion: String
    let evidenceSummary: String
    let entryIndices: [Int]

    enum CodingKeys: String, CodingKey {
        case kind
        case title
        case promptQuestion = "prompt_question"
        case evidenceSummary = "evidence_summary"
        case entryIndices = "entry_indices"
    }
}
