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

    public var displayName: String {
        switch self {
        case .quickCapture: return "快速捕捉"
        case .clipper: return "摘录"
        case .voice: return "语音"
        case .fileImport: return "导入"
        }
    }

    public var symbolName: String {
        switch self {
        case .quickCapture: return "bolt.fill"
        case .clipper: return "doc.on.clipboard"
        case .voice: return "waveform"
        case .fileImport: return "square.and.arrow.down"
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

    public init(
        id: UUID = UUID(),
        title: String,
        filePath: String,
        isLocked: Bool = true,
        updatedAt: Date = Date(),
        sourceRawEntryID: UUID? = nil
    ) {
        self.id = id
        self.title = title
        self.filePath = filePath
        self.isLocked = isLocked
        self.updatedAt = updatedAt
        self.sourceRawEntryID = sourceRawEntryID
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
    public let createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        query: String,
        layoutHint: LayoutHint = .outline,
        generatedMarkdown: String = "",
        citedRawIDs: [UUID] = [],
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.query = query
        self.layoutHint = layoutHint
        self.generatedMarkdown = generatedMarkdown
        self.citedRawIDs = citedRawIDs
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
