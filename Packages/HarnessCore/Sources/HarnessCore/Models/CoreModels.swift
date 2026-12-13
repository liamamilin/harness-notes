import Foundation

// MARK: - 1. 原始输入条目（不可变 / Append-Only）

public struct RawEntry: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public let createdAt: Date
    public let content: String
    public let source: EntrySource
    public let metadata: [String: String]

    public init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        content: String,
        source: EntrySource = .quickCapture,
        metadata: [String: String] = [:]
    ) {
        self.id = id
        self.createdAt = createdAt
        self.content = content
        self.source = source
        self.metadata = metadata
    }
}

public enum EntrySource: String, Codable, CaseIterable, Sendable {
    case quickCapture
    case clipper
    case voice
    case fileImport
    case mcp
    case shortcut

    public var displayName: String {
        switch self {
        case .quickCapture: return "快速捕捉"
        case .clipper: return "摘录"
        case .voice: return "语音"
        case .fileImport: return "导入"
        case .mcp: return "MCP"
        case .shortcut: return "快捷指令"
        }
    }

    public var symbolName: String {
        switch self {
        case .quickCapture: return "bolt.fill"
        case .clipper: return "doc.on.clipboard"
        case .voice: return "waveform"
        case .fileImport: return "square.and.arrow.down"
        case .mcp: return "network"
        case .shortcut: return "bolt.badge.automatic"
        }
    }
}

// MARK: - 2. 锚点文档（用户接管区）与版本历史快照

public struct AnchorDocument: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public var title: String
    public var filePath: String
    public var isLocked: Bool // true = 锚点区，AI 只能提 PR
    public var updatedAt: Date
    /// 若由某条随记升级而来，记录源随记 ID 以便双向溯源与防重复创建
    public var sourceRawEntryID: UUID?
    public var referenceRawEntryIDs: [UUID]?

    public init(
        id: UUID = UUID(),
        title: String,
        filePath: String,
        isLocked: Bool = true,
        updatedAt: Date = Date(),
        sourceRawEntryID: UUID? = nil,
        referenceRawEntryIDs: [UUID]? = nil
    ) {
        self.id = id
        self.title = title
        self.filePath = filePath
        self.isLocked = isLocked
        self.updatedAt = updatedAt
        self.sourceRawEntryID = sourceRawEntryID
        self.referenceRawEntryIDs = referenceRawEntryIDs
    }
}

/// 受保护笔记的轻量版本快照（anchors/.history/<anchorID>/，借鉴 Nimbalyst File History）
public struct AnchorSnapshot: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public let anchorID: UUID
    public let reason: String
    public let content: String
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        anchorID: UUID,
        reason: String,
        content: String,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.anchorID = anchorID
        self.reason = reason
        self.content = content
        self.createdAt = createdAt
    }
}

// MARK: - 3. 变更建议（AI 对锚点区发起的行内 Diff PR — Nimbalyst 安全阀）

public struct DiffHunk: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    /// 目标段落索引（nil 表示追加在文档末尾）
    public let anchorParagraphIndex: Int?
    /// 原文片段（为空表示纯新增；非空表示对该段落的修改/替换）
    public let originalText: String
    /// AI 建议的新增或替换内容
    public let proposedText: String
    /// 本块改动的理由
    public let rationale: String
    /// 强溯源原始流 ID
    public let sourceRawEntryIDs: [UUID]
    public var status: ProposalStatus

    public init(
        id: UUID = UUID(),
        anchorParagraphIndex: Int? = nil,
        originalText: String = "",
        proposedText: String,
        rationale: String,
        sourceRawEntryIDs: [UUID] = [],
        status: ProposalStatus = .pending
    ) {
        self.id = id
        self.anchorParagraphIndex = anchorParagraphIndex
        self.originalText = originalText
        self.proposedText = proposedText
        self.rationale = rationale
        self.sourceRawEntryIDs = sourceRawEntryIDs
        self.status = status
    }

    public var isReplacement: Bool {
        !originalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

public struct ChangeProposal: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public let targetAnchorID: UUID
    public let sourceRawEntryIDs: [UUID]
    public let rationale: String
    public let diffPatch: String
    public let proposedAddition: String
    public var hunks: [DiffHunk]
    public var status: ProposalStatus
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        targetAnchorID: UUID,
        sourceRawEntryIDs: [UUID],
        rationale: String,
        diffPatch: String,
        proposedAddition: String = "",
        hunks: [DiffHunk] = [],
        status: ProposalStatus = .pending,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.targetAnchorID = targetAnchorID
        self.sourceRawEntryIDs = sourceRawEntryIDs
        self.rationale = rationale
        self.diffPatch = diffPatch
        self.proposedAddition = proposedAddition
        if hunks.isEmpty, !proposedAddition.isEmpty {
            self.hunks = [
                DiffHunk(
                    anchorParagraphIndex: nil,
                    originalText: "",
                    proposedText: proposedAddition,
                    rationale: rationale,
                    sourceRawEntryIDs: sourceRawEntryIDs,
                    status: status
                )
            ]
        } else {
            self.hunks = hunks
        }
        self.status = status
        self.createdAt = createdAt
    }

    public var pendingHunkCount: Int {
        hunks.filter { $0.status == .pending }.count
    }
}

public enum ProposalStatus: String, Codable, CaseIterable, Sendable {
    case pending
    case accepted
    case rejected

    public var displayName: String {
        switch self {
        case .pending: return "待审查"
        case .accepted: return "已合并"
        case .rejected: return "已拒绝"
        }
    }
}

// MARK: - 4. 个人认知宪法（我的偏好是什么）

public struct UserPolicy: Codable, Equatable, Sendable {
    public var clusteringRules: [String]
    public var styleRules: [String]
    public var reviewCadence: String

    public init(
        clusteringRules: [String] = [
            "技术笔记按解决的问题聚类，不按编程语言聚类",
            "产品想法与实现细节分开呈现，保留思考演化脉络"
        ],
        styleRules: [String] = [
            "摘要只要骨架和结论，不要套话与客套开场",
            "灵感与个人判断保留原话引用，不强行润色"
        ],
        reviewCadence: String = "daily"
    ) {
        self.clusteringRules = clusteringRules
        self.styleRules = styleRules
        self.reviewCadence = reviewCadence
    }

    public func renderedForPrompt() -> String {
        let clusterLines = clusteringRules.map { "- \($0)" }.joined(separator: "\n")
        let styleLines = styleRules.map { "- \($0)" }.joined(separator: "\n")
        return """
        [聚类偏好]
        \(clusterLines)

        [表达与风格偏好]
        \(styleLines)

        [回顾节奏]
        \(reviewCadence)
        """
    }
}

// MARK: - 5. 动态视图请求（我想要什么）

public struct ViewIntent: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public let query: String
    public var layoutHint: LayoutHint
    public var generatedMarkdown: String
    public var citedRawIDs: [UUID]
    public var usedOfflineFallback: Bool?
    public let createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        query: String,
        layoutHint: LayoutHint = .outline,
        generatedMarkdown: String = "",
        citedRawIDs: [UUID] = [],
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        usedOfflineFallback: Bool? = nil
    ) {
        self.id = id
        self.query = query
        self.layoutHint = layoutHint
        self.generatedMarkdown = generatedMarkdown
        self.citedRawIDs = citedRawIDs
        self.usedOfflineFallback = usedOfflineFallback
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public enum LayoutHint: String, Codable, CaseIterable, Sendable {
    case outline
    case timeline
    case comparisonTable
    case cards

    public var displayName: String {
        switch self {
        case .outline: return "结构大纲"
        case .timeline: return "演化时间线"
        case .comparisonTable: return "维度对比表"
        case .cards: return "洞察卡片"
        }
    }

    public var symbolName: String {
        switch self {
        case .outline: return "list.bullet.indent"
        case .timeline: return "clock.arrow.circlepath"
        case .comparisonTable: return "tablecells"
        case .cards: return "rectangle.grid.2x2"
        }
    }

    public var promptInstruction: String {
        switch self {
        case .outline:
            return "请以清晰的分层大纲（Markdown 标题 + 精炼要点）组织内容。"
        case .timeline:
            return "请按时间演进顺序组织内容，标明时间节点与想法的变化过程。"
        case .comparisonTable:
            return "请提炼关键维度，优先使用 Markdown 对比表格呈现异同与权衡。"
        case .cards:
            return "请将内容拆分为 3-5 张独立的主题卡片（每张用 ### 标题开头，附一句话洞察与证据引用）。"
        }
    }
}

// MARK: - 6. 纠偏指令（我期望什么不同）

public struct SteeringDiff: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public let targetViewID: UUID
    public let userFeedback: String
    public let extractedRule: String?
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        targetViewID: UUID,
        userFeedback: String,
        extractedRule: String? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.targetViewID = targetViewID
        self.userFeedback = userFeedback
        self.extractedRule = extractedRule
        self.createdAt = createdAt
    }
}

// MARK: - 检索结果包装（支持关键词 / 语义向量 / 混合 RRF 标注）

public enum SearchMatchKind: String, Codable, Hashable, Sendable {
    case keyword
    case semantic
    case hybrid

    public var badgeLabel: String {
        switch self {
        case .keyword: return "关键词"
        case .semantic: return "语义"
        case .hybrid: return "智能"
        }
    }
}

public struct SearchHit: Identifiable, Hashable, Sendable {
    public let entry: RawEntry
    public let snippet: String
    public let score: Double
    public let matchKind: SearchMatchKind

    public var id: UUID { entry.id }

    public init(
        entry: RawEntry,
        snippet: String,
        score: Double = 0,
        matchKind: SearchMatchKind = .keyword
    ) {
        self.entry = entry
        self.snippet = snippet
        self.score = score
        self.matchKind = matchKind
    }
}

// MARK: - 7. 后台园艺（GardeningActor）产物模型：流沙区主题聚类 / 苏格拉底冲突洞察 / 运行日志

public struct TopicCluster: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public var title: String
    public var summary: String
    public var entryIDs: [UUID]
    public var keywords: [String]
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        title: String,
        summary: String,
        entryIDs: [UUID],
        keywords: [String] = [],
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.summary = summary
        self.entryIDs = entryIDs
        self.keywords = keywords
        self.updatedAt = updatedAt
    }
}

public enum InsightKind: String, Codable, CaseIterable, Sendable {
    case contradiction
    case evolution
    case openQuestion

    public var displayName: String {
        switch self {
        case .contradiction: return "观点张力 / 冲突"
        case .evolution: return "思考演进"
        case .openQuestion: return "待解问题"
        }
    }

    public var symbolName: String {
        switch self {
        case .contradiction: return "bolt.trianglebadge.exclamationmark"
        case .evolution: return "arrow.triangle.2.circlepath"
        case .openQuestion: return "questionmark.circle"
        }
    }
}

public enum InsightStatus: String, Codable, CaseIterable, Sendable {
    case unread
    case acknowledged
    case dismissed
}

public struct SocraticInsight: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public var kind: InsightKind
    public var title: String
    public var promptQuestion: String
    public var evidenceSummary: String
    public var relatedEntryIDs: [UUID]
    public var status: InsightStatus
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        kind: InsightKind,
        title: String,
        promptQuestion: String,
        evidenceSummary: String,
        relatedEntryIDs: [UUID] = [],
        status: InsightStatus = .unread,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.promptQuestion = promptQuestion
        self.evidenceSummary = evidenceSummary
        self.relatedEntryIDs = relatedEntryIDs
        self.status = status
        self.createdAt = createdAt
    }
}

public struct GardeningRunReport: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public let trigger: String
    public let processedEntryCount: Int
    public let topicsGenerated: Int
    public let insightsGenerated: Int
    public let proposalsGenerated: Int
    public let durationSeconds: Double
    public let modelUsed: String
    public let usedOfflineFallback: Bool
    public let completedAt: Date

    public init(
        id: UUID = UUID(),
        trigger: String,
        processedEntryCount: Int,
        topicsGenerated: Int,
        insightsGenerated: Int,
        proposalsGenerated: Int,
        durationSeconds: Double,
        modelUsed: String,
        usedOfflineFallback: Bool = false,
        completedAt: Date = Date()
    ) {
        self.id = id
        self.trigger = trigger
        self.processedEntryCount = processedEntryCount
        self.topicsGenerated = topicsGenerated
        self.insightsGenerated = insightsGenerated
        self.proposalsGenerated = proposalsGenerated
        self.durationSeconds = durationSeconds
        self.modelUsed = modelUsed
        self.usedOfflineFallback = usedOfflineFallback
        self.completedAt = completedAt
    }
}

// MARK: - 9. 行内幽灵字补全风格配置（可管理、可自定义，落盘 policy/completion_styles.json）

public struct CompletionStyleProfile: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public var name: String
    public var summary: String
    public var systemInstruction: String
    public var maxCharacters: Int
    public var temperature: Double
    public var useVaultMemory: Bool
    public var isBuiltIn: Bool

    public init(
        id: String = UUID().uuidString.lowercased(),
        name: String,
        summary: String,
        systemInstruction: String,
        maxCharacters: Int = 45,
        temperature: Double = 0.25,
        useVaultMemory: Bool = true,
        isBuiltIn: Bool = false
    ) {
        self.id = id
        self.name = name
        self.summary = summary
        self.systemInstruction = systemInstruction
        self.maxCharacters = maxCharacters
        self.temperature = temperature
        self.useVaultMemory = useVaultMemory
        self.isBuiltIn = isBuiltIn
    }

    public static let builtInPresets: [CompletionStyleProfile] = [
        CompletionStyleProfile(
            id: "cognitive_expand",
            name: "认知拓宽",
            summary: "顺着你的思路深挖一层：点破底层机制、精准抽象或反直觉推论，绝不补 etc./等等",
            systemInstruction: "顺着用户正在写的观点往深一层推进：提炼其背后的底层机制、核心抽象或精准对比，给出让人眼前一亮的认知增量（1 句精炼直白的话即可）。严禁输出 etc.、等等、之类的、综上所述等敷衍或显而易见的废话收尾。",
            maxCharacters: 75,
            temperature: 0.55,
            useVaultMemory: false,
            isBuiltIn: true
        ),
        CompletionStyleProfile(
            id: "concise_continue",
            name: "锋利续句",
            summary: "高信息密度补完当前句，把模糊直觉凝练成精准表达，拒绝平庸收尾",
            systemInstruction: "顺着用户正在写的半句话，用高信息密度、更锋利精准的表达把它推向本质结论（最多 1 句）。必须带来新的区分度或因果机制，严禁补 etc.、等等、and so on 或毫无营养的客套收尾。",
            maxCharacters: 55,
            temperature: 0.45,
            useVaultMemory: false,
            isBuiltIn: true
        ),
        CompletionStyleProfile(
            id: "structured_expand",
            name: "结构展开",
            summary: "顺着当前观点往下补充 1–2 个高含金量维度、判据或具体例证",
            systemInstruction: "顺着用户当前思路往下展开 1 到 2 个高含金量的观察维度、判断标准或鲜活例证，保持 Markdown 结构整洁（若在列表里延续列表格式），简洁有力，拒绝空泛套话与 etc. 式省略。",
            maxCharacters: 105,
            temperature: 0.5,
            useVaultMemory: false,
            isBuiltIn: true
        ),
        CompletionStyleProfile(
            id: "memory_weave",
            name: "记忆关联",
            summary: "结合历史随记与已有笔记，撞出跨主题连接或 [[笔记引用]]",
            systemInstruction: "优先参考下方召回的历史随记与已有笔记标题，若与当前所写存在深层呼应或张力，自然地把过去的洞见、对照案例或 [[笔记标题]] 织入续写中；若无强相关内容，则直接向深一层推进当前观点。",
            maxCharacters: 90,
            temperature: 0.45,
            useVaultMemory: true,
            isBuiltIn: true
        ),
        CompletionStyleProfile(
            id: "socratic_challenge",
            name: "批判追问",
            summary: "顺着当前论点补上一句尖锐反例、隐含前提或边界失效条件",
            systemInstruction: "在用户写完一个判断后，顺畅衔接一句尖锐的反例、隐含前提或边界失效条件（例如“但一旦脱离……就不再成立”或“更深一层看，真正的分水岭在于……”），直接帮用户打破思维盲区。",
            maxCharacters: 80,
            temperature: 0.55,
            useVaultMemory: false,
            isBuiltIn: true
        )
    ]
}

/// 行内补全触发模式：自动（快速防抖）/ 停顿（明显停顿后触发）/ 手动（仅 ⌥Tab）
public enum CompletionTriggerMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case auto
    case pause
    case manual

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: return "自动触发"
        case .pause: return "停顿触发"
        case .manual: return "仅手动触发"
        }
    }

    public var shortLabel: String {
        switch self {
        case .auto: return "自动"
        case .pause: return "停顿"
        case .manual: return "手动"
        }
    }

    public var detailHint: String {
        switch self {
        case .auto: return "输入间隙快速防抖触发（默认 300ms），边写边续写"
        case .pause: return "停止打字明显停顿后才触发（默认 900ms），减少打扰与消耗"
        case .manual: return "关闭后台自动请求，仅按 ⌥Tab 时触发，零无效 Token 消耗"
        }
    }
}

public struct CompletionSettings: Codable, Equatable, Sendable {
    /// 补全触发模式（自动 / 停顿 / 仅手动）
    public var triggerMode: CompletionTriggerMode
    /// 补全时是否启用 Vault 记忆向量检索（默认关闭以节省延迟与 Token）
    public var enableVaultMemorySearch: Bool
    /// 「自动触发」防抖时间（毫秒，推荐 250–350ms）
    public var debounceMilliseconds: Int
    /// 「停顿触发」停顿等待时间（毫秒，推荐 700–1200ms）
    public var pauseMilliseconds: Int
    /// 最大输入 Token 预算（用户自定义，范围 256...32768，默认 2048）
    public var maxPromptTokens: Int
    /// 最大输出 Token 上限（用户自定义；0 表示不限制，避免思考型对话模型被截断为空）
    public var maxOutputTokens: Int
    public var activeStyleID: String
    public var styles: [CompletionStyleProfile]

    /// 兼容旧开关语义：非手动模式即为自动类触发开启
    public var isAutoEnabled: Bool {
        get { triggerMode != .manual }
        set {
            if newValue {
                if triggerMode == .manual { triggerMode = .auto }
            } else {
                triggerMode = .manual
            }
        }
    }

    /// 返回当前模式对应的自动触发延迟（毫秒）；手动模式返回 nil（绝不自动发请求）
    public var effectiveAutoDelayMilliseconds: Int? {
        switch triggerMode {
        case .auto:
            return min(1500, max(250, debounceMilliseconds))
        case .pause:
            return min(2500, max(500, pauseMilliseconds))
        case .manual:
            return nil
        }
    }

    public init(
        triggerMode: CompletionTriggerMode = .auto,
        enableVaultMemorySearch: Bool = false,
        debounceMilliseconds: Int = 300,
        pauseMilliseconds: Int = 900,
        maxPromptTokens: Int = 2048,
        maxOutputTokens: Int = 0,
        activeStyleID: String = "cognitive_expand",
        styles: [CompletionStyleProfile] = CompletionStyleProfile.builtInPresets
    ) {
        self.triggerMode = triggerMode
        self.enableVaultMemorySearch = enableVaultMemorySearch
        self.debounceMilliseconds = debounceMilliseconds
        self.pauseMilliseconds = pauseMilliseconds
        self.maxPromptTokens = maxPromptTokens
        self.maxOutputTokens = maxOutputTokens
        self.activeStyleID = activeStyleID
        self.styles = styles.isEmpty ? CompletionStyleProfile.builtInPresets : styles
    }

    private enum CodingKeys: String, CodingKey {
        case triggerMode, isAutoEnabled, enableVaultMemorySearch, debounceMilliseconds, pauseMilliseconds, maxPromptTokens, maxOutputTokens, activeStyleID, styles
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let mode = try c.decodeIfPresent(CompletionTriggerMode.self, forKey: .triggerMode) {
            self.triggerMode = mode
        } else {
            let legacyAuto = try c.decodeIfPresent(Bool.self, forKey: .isAutoEnabled) ?? true
            self.triggerMode = legacyAuto ? .auto : .manual
        }
        self.enableVaultMemorySearch = try c.decodeIfPresent(Bool.self, forKey: .enableVaultMemorySearch) ?? false
        self.debounceMilliseconds = try c.decodeIfPresent(Int.self, forKey: .debounceMilliseconds) ?? 300
        self.pauseMilliseconds = try c.decodeIfPresent(Int.self, forKey: .pauseMilliseconds) ?? 900
        self.maxPromptTokens = try c.decodeIfPresent(Int.self, forKey: .maxPromptTokens) ?? 2048
        self.maxOutputTokens = try c.decodeIfPresent(Int.self, forKey: .maxOutputTokens) ?? 0
        self.activeStyleID = try c.decodeIfPresent(String.self, forKey: .activeStyleID) ?? "cognitive_expand"
        let decodedStyles = try c.decodeIfPresent([CompletionStyleProfile].self, forKey: .styles) ?? []
        self.styles = decodedStyles.isEmpty ? CompletionStyleProfile.builtInPresets : decodedStyles
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(triggerMode, forKey: .triggerMode)
        try c.encode(isAutoEnabled, forKey: .isAutoEnabled)
        try c.encode(enableVaultMemorySearch, forKey: .enableVaultMemorySearch)
        try c.encode(debounceMilliseconds, forKey: .debounceMilliseconds)
        try c.encode(pauseMilliseconds, forKey: .pauseMilliseconds)
        try c.encode(maxPromptTokens, forKey: .maxPromptTokens)
        try c.encode(maxOutputTokens, forKey: .maxOutputTokens)
        try c.encode(activeStyleID, forKey: .activeStyleID)
        try c.encode(styles, forKey: .styles)
    }

    public static let `default` = CompletionSettings()

    public var activeStyle: CompletionStyleProfile {
        styles.first(where: { $0.id == activeStyleID })
            ?? styles.first
            ?? CompletionStyleProfile.builtInPresets[0]
    }
}
