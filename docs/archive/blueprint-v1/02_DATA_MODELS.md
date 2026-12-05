# 02. 核心数据模型与本地目录规范

## 1. 本地 Vault 目录结构（纯本地、透明可读）
```text
~/Documents/HarnessVault/
├── raw/                          # [不可变] 原始输入流，按月分片
│   ├── 2026-12.jsonl
│   └── assets/                   # 图片、音频等附件
├── anchors/                      # [用户锁定] 锚点区核心 Markdown 文档
│   └── project-alpha.md
├── compiled/                     # [AI 编译] 可随时销毁重编的缓存视图与摘要
│   ├── topics/
│   └── views/
├── policy/                       # 个人认知宪法与纠偏记录
│   ├── constitution.yaml         # 显式偏好规则
│   └── steering_history.jsonl    # 历史 Diff 纠偏日志
└── index.sqlite                  # GRDB + FTS5 + sqlite-vec 统一本地索引
```

---

## 2. 核心 Swift 数据结构蓝图

```swift
import Foundation

// 1. 原始输入条目（不可变）
public struct RawEntry: Codable, Identifiable, Sendable {
    public let id: UUID
    public let createdAt: Date
    public let content: String
    public let source: EntrySource // .quickCapture, .clipper, .voice, .import
    public let metadata: [String: String]
}

public enum EntrySource: String, Codable, Sendable {
    case quickCapture, clipper, voice, fileImport
}

// 2. 锚点文档（用户接管区）
public struct AnchorDocument: Codable, Identifiable, Sendable {
    public let id: UUID
    public var title: String
    public var filePath: String
    public var isLocked: Bool // true = 锚点区，AI 只能提 PR
    public var updatedAt: Date
}

// 3. 变更建议（AI 对锚点区发起的 PR）
public struct ChangeProposal: Codable, Identifiable, Sendable {
    public let id: UUID
    public let targetAnchorID: UUID
    public let sourceRawEntryIDs: [UUID]
    public let rationale: String      // 为什么建议合并这条内容
    public let diffPatch: String      // Unified Diff 或结构化行内变更
    public var status: ProposalStatus // .pending, .accepted, .rejected
    public let createdAt: Date
}

public enum ProposalStatus: String, Codable, Sendable {
    case pending, accepted, rejected
}

// 4. 个人认知宪法（我的偏好是什么）
public struct UserPolicy: Codable, Sendable {
    public var clusteringRules: [String] // e.g., "技术笔记按解决的问题聚类，不按语言聚类"
    public var styleRules: [String]      // e.g., "摘要只要骨架不要废话；灵感保留原话"
    public var reviewCadence: String     // e.g., "daily", "weekly"
}

// 5. 动态视图请求（我想要什么）
public struct ViewIntent: Codable, Identifiable, Sendable {
    public let id: UUID
    public let query: String             // 自然语言意图
    public let layoutHint: LayoutHint    // .timeline, .outline, .comparisonTable, .cards
    public let generatedMarkdown: String
    public let citedRawIDs: [UUID]       // 强溯源：每条结论都可点击回看原始流
}

public enum LayoutHint: String, Codable, Sendable {
    case timeline, outline, comparisonTable, cards
}

// 6. 纠偏指令（我期望什么不同）
public struct SteeringDiff: Codable, Identifiable, Sendable {
    public let id: UUID
    public let targetViewID: UUID
    public let userFeedback: String      // e.g., "把 A 和 B 拆开，它们不是一个维度"
    public let extractedRule: String?    // 可选：是否沉淀为长期 UserPolicy
    public let createdAt: Date
}
```
