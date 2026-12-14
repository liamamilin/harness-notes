import AppKit
import Foundation
import HarnessCore
import Observation

// MARK: - 浏览器隐喻数据模型

struct BrowserTab: Identifiable, Hashable, Codable {
    enum Kind: Hashable, Codable {
        case write
        case rawArchive
        case dynamicView(UUID)
        case anchor(UUID)
        case policy
        case bookmarksManager
        case gardeningHub
        case externalFile(String)
    }

    let id: UUID
    var kind: Kind
    var title: String

    init(id: UUID = UUID(), kind: Kind, title: String) {
        self.id = id
        self.kind = kind
        self.title = title
    }

    var icon: String {
        switch kind {
        case .write: return "square.and.pencil"
        case .rawArchive: return "clock.arrow.circlepath"
        case .dynamicView: return "sparkles"
        case .anchor: return "lock.doc"
        case .policy: return "slider.horizontal.3"
        case .bookmarksManager: return "bookmark"
        case .gardeningHub: return "leaf"
        case .externalFile: return "doc.text"
        }
    }
}

extension BrowserTab: WorkspaceTabItem {
    var allowsDuplicateKind: Bool { kind == .write }
}

struct AISidePanelMessage: Identifiable, Hashable, Codable {
    enum Sender: String, Hashable, Codable {
        case user
        case assistant
        case systemNotice
    }

    struct UserRequest: Hashable, Codable {
        let prompt: String
        let mentions: [AIMentionTarget]
        let referencedTabIDs: Set<UUID>
        let anchorID: UUID?
    }

    let id: UUID
    let sender: Sender
    var text: String
    let timestamp: Date
    var promotableRule: String?
    var promotableIntentQuery: String?
    var citedEntries: [RawEntry]
    var toolTraces: [AgentToolTrace]
    let userRequest: UserRequest?
    let contextMode: AIAgentMode?

    init(
        id: UUID = UUID(),
        sender: Sender,
        text: String,
        timestamp: Date = Date(),
        promotableRule: String? = nil,
        promotableIntentQuery: String? = nil,
        citedEntries: [RawEntry] = [],
        toolTraces: [AgentToolTrace] = [],
        userRequest: UserRequest? = nil,
        contextMode: AIAgentMode? = nil
    ) {
        self.id = id
        self.sender = sender
        self.text = text
        self.timestamp = timestamp
        self.promotableRule = promotableRule
        self.promotableIntentQuery = promotableIntentQuery
        self.citedEntries = citedEntries
        self.toolTraces = toolTraces
        self.userRequest = userRequest
        self.contextMode = contextMode
    }
}

enum SidePanelSection: String, CaseIterable, Identifiable {
    case chat
    case citations
    case policy

    var id: String { rawValue }

    var title: String {
        switch self {
        case .chat: return "AI"
        case .citations: return "来源"
        case .policy: return "偏好"
        }
    }
}

enum AIAgentMode: String, CaseIterable, Identifiable, Codable {
    case auto = "自动"
    case chatOnly = "仅对话"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: "自动"
        case .chatOnly: "仅对话与手动引用"
        }
    }

    var subtitle: String {
        switch self {
        case .auto: "附带工作区及相关随记，可调用笔记工具"
        case .chatOnly: "发送近期提问、此模式的回复及手动引用"
        }
    }
}

enum AIMentionTarget: Identifiable, Hashable, Codable {
    case openTab(id: UUID, title: String)
    case anchor(id: UUID, title: String)
    case bookmarkFolder(id: UUID, name: String)
    case rawEntry(id: UUID, title: String)

    var id: String {
        switch self {
        case .openTab(let id, _): return "tab:\(id.uuidString)"
        case .anchor(let id, _): return "anchor:\(id.uuidString)"
        case .bookmarkFolder(let id, _): return "folder:\(id.uuidString)"
        case .rawEntry(let id, _): return "raw:\(id.uuidString)"
        }
    }

    var displayTitle: String {
        switch self {
        case .openTab(_, let title): return title
        case .anchor(_, let title): return title
        case .bookmarkFolder(_, let name): return name
        case .rawEntry(_, let title): return title
        }
    }

    var kindLabel: String {
        switch self {
        case .openTab: return "打开的标签页"
        case .anchor: return "受保护笔记"
        case .bookmarkFolder: return "书签分组"
        case .rawEntry: return "历史随记"
        }
    }

    var iconName: String {
        switch self {
        case .openTab: return "macwindow"
        case .anchor: return "lock.doc"
        case .bookmarkFolder: return "folder"
        case .rawEntry: return "tray"
        }
    }
}

struct CompletionTelemetrySample: Identifiable, Hashable {
    let id = UUID()
    let timestamp: Date
    let model: String
    let styleName: String
    let latencyMs: Int
    let cacheHit: Bool
    let estimatedPromptTokens: Int
    let estimatedOutputTokens: Int
}

struct ImplicitPreferenceSuggestion: Identifiable, Hashable {
    let id: UUID
    let proposedRule: String
    let evidence: String

    init(id: UUID = UUID(), proposedRule: String, evidence: String) {
        self.id = id
        self.proposedRule = proposedRule
        self.evidence = evidence
    }
}

struct AmbientRelatedNote: Identifiable, Hashable {
    enum Kind: Hashable {
        case rawEntry(RawEntry)
        case anchor(AnchorDocument)
    }

    let id: String
    let kind: Kind
    let title: String
    let snippet: String
    let matchBadge: String
    let timestamp: Date
}

struct BookmarkFolderTreeItem: Identifiable, Hashable {
    let folder: BookmarkFolder
    let depth: Int
    let pathLabel: String

    var id: UUID { folder.id }

    var indentedLabel: String {
        guard depth > 0 else { return folder.name }
        return String(repeating: "　", count: depth) + "└ " + folder.name
    }
}

enum BookmarkDragPayload {
    static let folderPrefix = "harness-bookmark-folder:"
    static let entryPrefix = "harness-bookmark-entry:"

    case folder(UUID)
    case entry(UUID)

    var rawValue: String {
        switch self {
        case .folder(let id): return "\(Self.folderPrefix)\(id.uuidString)"
        case .entry(let id): return "\(Self.entryPrefix)\(id.uuidString)"
        }
    }

    init?(rawValue: String) {
        if rawValue.hasPrefix(Self.folderPrefix),
           let id = UUID(uuidString: String(rawValue.dropFirst(Self.folderPrefix.count))) {
            self = .folder(id)
        } else if rawValue.hasPrefix(Self.entryPrefix),
                  let id = UUID(uuidString: String(rawValue.dropFirst(Self.entryPrefix.count))) {
            self = .entry(id)
        } else {
            return nil
        }
    }
}

struct WorkspaceTabsSession: Codable {
    let tabs: [BrowserTab]
    let activeTabID: UUID
}

struct AIChatSession: Identifiable, Codable, Hashable {
    let id: UUID
    var title: String
    var updatedAt: Date
    var messages: [AISidePanelMessage]

    init(
        id: UUID = UUID(),
        title: String = "新对话",
        updatedAt: Date = Date(),
        messages: [AISidePanelMessage] = []
    ) {
        self.id = id
        self.title = title
        self.updatedAt = updatedAt
        self.messages = messages
    }
}

enum EditorFontFamily: String, Codable, CaseIterable, Identifiable, Sendable {
    case sans = "无衬线"
    case serif = "衬线"
    case mono = "等宽"

    var id: String { rawValue }
}

enum EditorFocusScope: String, Codable, CaseIterable, Identifiable, Sendable {
    case off = "关闭"
    case paragraph = "段落"
    case sentence = "句子"

    var id: String { rawValue }
}

struct EditorPreferences: Codable, Equatable, Sendable {
    var fontFamily: EditorFontFamily = .sans
    var fontSize: Double = 16.0
    var measureWidth: Double = 700.0
    var hideSyntaxOnInactiveLines: Bool = true
    var focusScope: EditorFocusScope = .off
    var typewriterMode: Bool = false
    var showOutline: Bool = false
    var showAuthorshipHighlights: Bool = true

    var focusMode: Bool {
        get { focusScope != .off }
        set { focusScope = newValue ? .paragraph : .off }
    }

    private enum CodingKeys: String, CodingKey {
        case fontFamily, fontSize, measureWidth, hideSyntaxOnInactiveLines
        case focusMode, focusScope, typewriterMode, showOutline, showAuthorshipHighlights
    }

    init() {}

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        fontFamily = try c.decodeIfPresent(EditorFontFamily.self, forKey: .fontFamily) ?? .sans
        fontSize = try c.decodeIfPresent(Double.self, forKey: .fontSize) ?? 16.0
        measureWidth = try c.decodeIfPresent(Double.self, forKey: .measureWidth) ?? 700.0
        hideSyntaxOnInactiveLines = try c.decodeIfPresent(Bool.self, forKey: .hideSyntaxOnInactiveLines) ?? true
        if let decodedScope = try c.decodeIfPresent(EditorFocusScope.self, forKey: .focusScope) {
            focusScope = decodedScope
        } else {
            let legacyFocus = try c.decodeIfPresent(Bool.self, forKey: .focusMode) ?? false
            focusScope = legacyFocus ? .paragraph : .off
        }
        typewriterMode = try c.decodeIfPresent(Bool.self, forKey: .typewriterMode) ?? false
        showOutline = try c.decodeIfPresent(Bool.self, forKey: .showOutline) ?? false
        showAuthorshipHighlights = try c.decodeIfPresent(Bool.self, forKey: .showAuthorshipHighlights) ?? true
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(fontFamily, forKey: .fontFamily)
        try c.encode(fontSize, forKey: .fontSize)
        try c.encode(measureWidth, forKey: .measureWidth)
        try c.encode(hideSyntaxOnInactiveLines, forKey: .hideSyntaxOnInactiveLines)
        try c.encode(focusScope, forKey: .focusScope)
        try c.encode(focusScope != .off, forKey: .focusMode)
        try c.encode(typewriterMode, forKey: .typewriterMode)
        try c.encode(showOutline, forKey: .showOutline)
        try c.encode(showAuthorshipHighlights, forKey: .showAuthorshipHighlights)
    }
}

enum SettingsTab: Hashable {
    case models
    case completion
    case embeddings
    case vault
}

@MainActor
@Observable
final class AppState {
    // MARK: - 浏览器标签栏 & 历史栈
    var tabs: [BrowserTab] = []
    var activeTabID: UUID
    var tabHistory: [UUID] = []
    var historyCursor: Int = -1
    var selectedSettingsTab: SettingsTab = .models

    // MARK: - 悬浮命令栏 (⌘K) & 书签系统（分组 + 收藏条目）
    var showCommandPalette: Bool = false
    @ObservationIgnored weak var commandPalettePreviousResponder: NSView?
    @ObservationIgnored var commandPaletteOriginTab: UUID?
    var commandPaletteQuery: String = ""
    /// 随记搜索结果；每条自带查询代次，激活时按条目校验。
    var commandPaletteHits: [CommandPaletteRawHit] = []
    /// 当前输入的查询代次；改词时同步抬升，旧结果立即失效。
    var commandPaletteQueryGeneration: UInt64 = 0
    /// 当前 `commandPaletteHits` 列表所属代次（输入变化时清空并失效）。
    var commandPaletteHitsEpoch: CommandPaletteQueryEpoch? = nil
    var commandPaletteAnchorHits: [CommandPaletteAnchorHit] = []
    var commandPaletteIsSearching: Bool = false
    var showBookmarkPopover: Bool = false
    var bookmarkFolders: [BookmarkFolder] = []
    var bookmarkEntries: [BookmarkEntry] = []

    // MARK: - 写作排版、行内补全与沉浸模式偏好
    var editorPrefs: EditorPreferences = EditorPreferences()
    var completionSettings: CompletionSettings = .default
    var isZenMode: Bool = false
    /// 当前正展开右侧修改建议栏的笔记 ID（用于让 ⌘⇧O 与 Aa 大纲开关与建议栏协调，且避免切标签时 onDisappear 竞态）
    var activeSuggestionsRailAnchorID: UUID? = nil
    var dismissSuggestionsRailNonce: Int = 0
    var suggestionReviewRequest: (proposalID: UUID, token: UUID)?

    var isActiveAnchorSuggestionsRailOpen: Bool {
        guard let id = activeSuggestionsRailAnchorID,
              case .anchor(let activeID) = activeTab?.kind else {
            return false
        }
        return id == activeID
    }

    var isAISidePanelEffectivelyVisible: Bool {
        showAISidePanel && !isZenMode && !isActiveAnchorSuggestionsRailOpen
    }

    func toggleAISidePanelConsideringSuggestionsRail() {
        if isActiveAnchorSuggestionsRailOpen {
            dismissSuggestionsRailNonce &+= 1
            if !showAISidePanel {
                showAISidePanel = true
            }
        } else {
            showAISidePanel.toggle()
        }
    }

    func openAISidePanelConsideringSuggestionsRail() {
        if isActiveAnchorSuggestionsRailOpen {
            dismissSuggestionsRailNonce &+= 1
        }
        showAISidePanel = true
    }

    func toggleOutlineConsideringSuggestionsRail() {
        if isActiveAnchorSuggestionsRailOpen {
            dismissSuggestionsRailNonce &+= 1
            if !editorPrefs.showOutline {
                updateEditorPrefs { $0.showOutline = true }
            }
        } else {
            updateEditorPrefs { $0.showOutline.toggle() }
        }
    }

    func setOutlineVisibleConsideringSuggestionsRail(_ visible: Bool) {
        if visible && isActiveAnchorSuggestionsRailOpen {
            dismissSuggestionsRailNonce &+= 1
        }
        if editorPrefs.showOutline != visible {
            updateEditorPrefs { $0.showOutline = visible }
        }
    }

    // MARK: - 多写作标签独立草稿（支持防丢自动暂存）
    var draftsByTabID: [UUID: String] = [:]
    var draftSaveTask: Task<Void, Never>?

    // MARK: - 会话级作者归属追踪（iA Writer 风格：纯内存，不污染 .md 文件）
    @ObservationIgnored private var authorshipTrackers: [UUID: TextAuthorshipTracker] = [:]
    var authorshipRevision: Int = 0

    func authorshipTracker(for docID: UUID) -> TextAuthorshipTracker {
        authorshipTrackers[docID] ?? TextAuthorshipTracker()
    }

    func storeAuthorshipTracker(_ tracker: TextAuthorshipTracker, for docID: UUID) {
        authorshipTrackers[docID] = tracker
    }

    func recordExternalAuthorshipDiff(docID: UUID, oldText: String, newText: String, source: TextAuthorSource) {
        var tracker = authorshipTrackers[docID] ?? TextAuthorshipTracker()
        tracker.applyDiff(oldText: oldText, newText: newText, source: source)
        authorshipTrackers[docID] = tracker
        authorshipRevision &+= 1
    }

    func clearCurrentDocumentAuthorship() {
        if let docID = activeAuthorshipDocumentID {
            authorshipTrackers[docID] = TextAuthorshipTracker()
        } else {
            authorshipTrackers.removeAll()
        }
        authorshipRevision &+= 1
        showToast("已将当前文档文字全部归为本人")
    }

    var activeAuthorshipDocumentID: UUID? {
        guard let tab = activeTab else { return nil }
        switch tab.kind {
        case .write: return tab.id
        case .anchor(let id): return id
        default: return nil
        }
    }

    func activeDocumentAuthorshipSummary() -> (aiChars: Int, pastedChars: Int) {
        guard let docID = activeAuthorshipDocumentID else { return (0, 0) }
        return (authorshipTrackers[docID] ?? TextAuthorshipTracker()).summary()
    }

    var currentWritingDraft: String {
        get { draftsByTabID[activeTabID] ?? "" }
        set { updateDraft(newValue, forTab: activeTabID) }
    }

    // MARK: - 右侧 AI 交互侧边栏（Chrome 问问 Gemini 级上下文共享 + @ 跨文档提及 + 会话管理 + 操作脉冲反馈）
    var showAISidePanel: Bool = false {
        didSet {
            UserDefaults.standard.set(showAISidePanel, forKey: "HarnessNotes.showAISidePanel")
        }
    }
    var sidePanelSection: SidePanelSection = .chat
    var sidePanelInput: String = ""
    var sidePanelMessages: [AISidePanelMessage] = []
    var sidePanelCitedEntries: [RawEntry] = []
    var referencedTabIDs: Set<UUID> = []
    var isSidePanelBusy: Bool = false

    var shareActiveTabContext: Bool = true
    var attachedMentions: [AIMentionTarget] = []
    var aiAgentMode: AIAgentMode = UserDefaults.standard.string(forKey: "HarnessNotes.aiAgentMode")
        .flatMap(AIAgentMode.init(rawValue:)) ?? .auto {
        didSet { UserDefaults.standard.set(aiAgentMode.rawValue, forKey: "HarnessNotes.aiAgentMode") }
    }
    var chatSessions: [AIChatSession] = []
    var activeChatSessionID: UUID = UUID()
    var agentHighlightedTabID: UUID? = nil
    var agentHighlightClearTask: Task<Void, Never>?

    // MARK: - Vault & 原始流 & 向量索引状态
    var vaultPath: String
    var useExternalCacheIndex: Bool
    var entries: [RawEntry] = []
    var embeddedEntryCount: Int = 0
    var isBackfillingEmbeddings: Bool = false
    /// 云端 / 远程向量发送授权；换 Vault 或换发送目的地后自动失效，需重新确认。
    var cloudEmbeddingConsent: CloudEmbeddingConsent? = {
        guard let data = UserDefaults.standard.data(forKey: "HarnessNotes.cloudEmbeddingConsent"),
              let decoded = try? JSONDecoder().decode(CloudEmbeddingConsent.self, from: data) else {
            return nil
        }
        return decoded
    }()
    /// 授权前暂存的分轨选项。
    var cloudEmbeddingAuthorizeQuery: Bool = false
    var cloudEmbeddingAuthorizeNewEntries: Bool = true
    var cloudEmbeddingAuthorizeHistory: Bool = true
    /// 供补建 / 摄入在每次出站前热复核的授权权威。
    @ObservationIgnored let embeddingSendAuthority = LiveEmbeddingSendAuthority()
    /// 授权状态发布序号：较早排队的 publish 不得覆盖较新状态。
    @ObservationIgnored var embeddingAuthorityPublishSeq: UInt64 = 0
    /// 测试钩子：为 true 时 `syncEmbeddingSendAuthority` 只入队、不发布，模拟后台发布被暂停。
    @ObservationIgnored var embeddingAuthorityPublishSuspended = false
    @ObservationIgnored var embeddingAuthorityPendingPublishes:
        [(seq: UInt64, consent: CloudEmbeddingConsent?, vaultPath: String, config: ModelRouterConfig)] = []
    var searchQuery: String = ""
    var searchHits: [SearchHit] = []
    var isSearching: Bool = false
    var isSearchIndexTemporary = false
    var searchIndexNeedsRebuild = false
    var focusedRawEntryID: UUID? = nil
    var focusedRawEntryNonce: Int = 0
    /// 当从 ⌘K 或相关记录点开早于最近 200 条的历史随记时，临时置顶展示以便稳定落位
    var pinnedHistoricalRawEntry: RawEntry? = nil
    /// 从 [[主题]] 点击跳转到 AI 整理页时，滚到并高亮对应的自动主题卡片
    var focusedTopicClusterID: UUID? = nil
    var focusedTopicClusterNonce: Int = 0

    // MARK: - 写作时零 Token 历史相关记录轻提示（Ambient Recall）
    var ambientRelatedNotes: [AmbientRelatedNote] = []
    /// 停顿帮助仲裁：行内补全与底栏相关旧记录不在同一次停顿里同时说话
    var isInlineGhostCompletionActive: Bool = false
    var isAmbientRelatedPopoverOpen: Bool = false
    var ambientRecallClaimedCurrentPause: Bool = false

    var shouldSuppressAutoInlineCompletion: Bool {
        isAmbientRelatedPopoverOpen || ambientRecallClaimedCurrentPause
    }

    func setInlineGhostCompletionActive(_ active: Bool) {
        guard isInlineGhostCompletionActive != active else { return }
        isInlineGhostCompletionActive = active
        if active {
            ambientRecallTask?.cancel()
            ambientRecallClaimedCurrentPause = false
        }
    }
    var ambientRecallTask: Task<Void, Never>?

    // MARK: - 补全实测观测仪 & 隐式偏好演化
    var completionTelemetry: [CompletionTelemetrySample] = []
    var implicitPreferenceSuggestions: [ImplicitPreferenceSuggestion] = []
    var dismissedImplicitRules: Set<String> = []

    // MARK: - 性能优化缓存（避免每次按键/光标移动全库正则扫描）
    static let vaultTagRegex = try? NSRegularExpression(pattern: #"(?:^|\s)#([\p{L}\p{N}_\-/]+)"#)
    @ObservationIgnored var cachedTagsFingerprint: (entryCount: Int, latestEntryID: UUID?, anchorCount: Int, anchorTotalChars: Int) = (-1, nil, -1, -1)
    @ObservationIgnored var cachedKnownVaultTags: [String] = []
    @ObservationIgnored var commandPaletteSearchTask: Task<Void, Never>?
    @ObservationIgnored var sidePanelRequestTask: Task<Void, Never>?
    @ObservationIgnored var sidePanelRequestGate = StreamingRequestGate()
    var recentlyClosedTabs: [ClosedTabRecord<BrowserTab>] = []

    // MARK: - 动态视图
    var selectedLayoutHint: LayoutHint = .outline
    var savedViews: [ViewIntent] = []
    var viewRecalledEntries: [UUID: [RawEntry]] = [:]
    var compilingViewIDs: Set<UUID> = []
    var viewCompilationErrors: [UUID: String] = [:]

    // MARK: - 锚点区 & Nimbalyst 行内 Diff 安全阀
    var anchors: [AnchorDocument] = []
    var anchorContents: [UUID: String] = [:]
    var externalFileContents: [String: String] = [:]
    /// 尚未成功落盘的笔记草稿。退出和重新打开标签时以这里为准，避免用旧内存覆盖新输入。
    var anchorSaveLedger = DocumentSaveLedger<UUID>()
    var externalDraftLedger = DocumentSaveLedger<String>()
    var anchorSaveJobs: [UUID: Task<Bool, Never>] = [:]
    var anchorConflicts: Set<UUID> = []
    var externalConflicts: Set<String> = []
    var proposals: [ChangeProposal] = []

    // MARK: - 个人认知宪法 & 后台园艺 (GardeningActor)
    var policy: UserPolicy = UserPolicy()
    var steeringHistory: [SteeringDiff] = []
    var topicClusters: [TopicCluster] = []
    var socraticInsights: [SocraticInsight] = []
    var gardeningRuns: [GardeningRunReport] = []
    var isGardeningRunning: Bool { gardeningJob != nil }
    var gardeningStage: GardeningStage?
    var gardeningJob: Task<GardeningRunReport, any Error>?
    var capturesSinceLastGarden: Int = 0
    var periodicGardeningTask: Task<Void, Never>?

    // MARK: - 多模型双轨路由 & OpenCode Go / Ollama 状态
    var routerConfig: ModelRouterConfig
    var availableModels: [LLMModelInfo] = []
    var ollamaOnline: Bool = false
    var isCheckingOllama: Bool = false
    var openCodeGoFreeModels: [String] = []
    var openCodeGoOnline: Bool = false
    var isCheckingOpenCodeGo: Bool = false
    var connectionTestResult: String?

    var ollamaBaseURL: String {
        get { routerConfig.ollamaBaseURL }
        set {
            routerConfig.ollamaBaseURL = newValue
            persistRouterConfig()
        }
    }

    var selectedModel: String {
        get { routerConfig.reasoningRoute.model }
        set {
            routerConfig.reasoningRoute.model = newValue
            persistRouterConfig()
        }
    }

    var activeReasoningDisplayLabel: String {
        switch routerConfig.reasoningRoute.provider {
        case .openCodeGo:
            let m = routerConfig.reasoningRoute.model
            if m.isEmpty || m.lowercased() == OpenCodeGoProvider.autoFreeModel {
                if let top = openCodeGoFreeModels.first {
                    return "Go免费 · \(top)"
                }
                return "OpenCode 免费"
            }
            return "Go · \(m)"
        case .ollama:
            return ollamaOnline ? routerConfig.reasoningRoute.model : "Ollama 离线"
        default:
            return "\(routerConfig.reasoningRoute.model)"
        }
    }

    var isActiveReasoningReady: Bool {
        switch routerConfig.reasoningRoute.provider {
        case .openCodeGo:
            let key = OpenCodeGoKeyResolver.resolve(explicitKey: KeychainStore.load(account: ProviderKind.openCodeGo.keychainAccount))
            return !key.isEmpty
        case .ollama:
            return ollamaOnline
        case .openAICompatible where routerConfig.compatibleBaseURL.lowercased().contains("deepseek"):
            return !DeepSeekKeyResolver.resolve(explicitKey: KeychainStore.load(account: ProviderKind.openAICompatible.keychainAccount)).isEmpty
        case .openAI, .anthropic, .gemini, .openAICompatible:
            let key = KeychainStore.load(account: routerConfig.reasoningRoute.provider.keychainAccount) ?? ""
            return !key.isEmpty
        }
    }

    // MARK: - Toast / Error
    var toastMessage: String?
    var lastErrorMessage: String?

    // MARK: - HarnessCore Actors
    var vaultLayout: VaultLayout
    @ObservationIgnored var isSwitchingVault = false
    var rawStore: RawStreamStore?
    var database: DatabaseManager?
    var policyStore: PolicyStore?
    var anchorStore: AnchorStore?
    var bookmarkStore: BookmarkStore?
    var draftStore: DraftStore?
    var assetStore: AssetStore?
    var ingestion: IngestionActor?
    var viewCompiler: ViewCompilerActor?
    var gardeningActor: GardeningActor?
    var fileWatcher: VaultFileWatcher?
    var lastInternalWriteAt: Date = .distantPast
    var lastAutoSnapshotAtByAnchor: [UUID: Date] = [:]
    let inlineCompletionCache = InlineCompletionCache()

    // MARK: - Computed Helpers

    var activeTab: BrowserTab? {
        tabs.first { $0.id == activeTabID }
    }

    var activeAnchor: AnchorDocument? {
        guard case .anchor(let id) = activeTab?.kind else { return nil }
        return anchors.first { $0.id == id }
    }

    var activeDynamicView: ViewIntent? {
        guard case .dynamicView(let id) = activeTab?.kind else { return nil }
        return savedViews.first { $0.id == id }
    }

    var unreadInsightCount: Int {
        socraticInsights.filter { $0.status == .unread }.count
    }

    var totalPendingHunks: Int {
        proposals.reduce(0) { $0 + $1.pendingHunkCount }
    }

    func pendingHunkCount(forAnchor id: UUID) -> Int {
        proposals
            .filter { $0.targetAnchorID == id }
            .reduce(0) { $0 + $1.pendingHunkCount }
    }

    func pendingHunks(forAnchor id: UUID) -> [(proposal: ChangeProposal, hunk: DiffHunk)] {
        var result: [(ChangeProposal, DiffHunk)] = []
        for proposal in proposals where proposal.targetAnchorID == id {
            for hunk in proposal.hunks where hunk.status == .pending {
                result.append((proposal, hunk))
            }
        }
        return result
    }

    func pendingProposal(_ id: UUID) -> ChangeProposal? {
        proposals.first { $0.id == id && $0.pendingHunkCount > 0 }
    }

    func openSuggestionReview(_ proposalID: UUID) {
        guard let proposal = pendingProposal(proposalID),
              let anchor = anchors.first(where: { $0.id == proposal.targetAnchorID }) else { return }
        suggestionReviewRequest = (proposalID, UUID())
        openAnchorTab(anchor)
    }

    var activeCitations: [RawEntry] {
        switch activeTab?.kind {
        case .dynamicView(let id):
            return viewRecalledEntries[id] ?? []
        case .anchor(let id):
            let ids = proposals
                .filter { $0.targetAnchorID == id }
                .flatMap { $0.sourceRawEntryIDs }
            let set = Set(ids)
            return entries.filter { set.contains($0.id) }
        default:
            return sidePanelCitedEntries.isEmpty ? Array(entries.prefix(6)) : sidePanelCitedEntries
        }
    }

    var bookmarkEntryForCurrentTab: BookmarkEntry? {
        switch activeTab?.kind {
        case .anchor(let id):
            return bookmarkEntries.first { $0.target == .anchor(id) }
        case .dynamicView(let id):
            return bookmarkEntries.first { $0.target == .dynamicView(id) }
        default:
            return nil
        }
    }

    var isCurrentTabBookmarked: Bool {
        bookmarkEntryForCurrentTab != nil
    }

    var canBookmarkCurrentTab: Bool {
        switch activeTab?.kind {
        case .anchor, .dynamicView:
            return true
        case .write:
            return !currentWritingDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        default:
            return false
        }
    }

    var suggestedBookmarkTitleForCurrentTab: String {
        if let existing = bookmarkEntryForCurrentTab {
            return existing.title
        }
        switch activeTab?.kind {
        case .anchor(let id):
            return anchors.first { $0.id == id }?.title ?? "受保护笔记"
        case .dynamicView(let id):
            return savedViews.first { $0.id == id }?.query ?? "动态视图"
        case .write:
            let first = currentWritingDraft
                .components(separatedBy: .newlines)
                .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }?
                .replacingOccurrences(of: "#", with: "")
                .trimmingCharacters(in: .whitespaces) ?? ""
            return first.isEmpty ? "新笔记" : String(first.prefix(28))
        default:
            return ""
        }
    }

    var topLevelBookmarkFolders: [BookmarkFolder] {
        bookmarkFolders.filter { $0.parentID == nil }
    }

    func childBookmarkFolders(of parentID: UUID?) -> [BookmarkFolder] {
        bookmarkFolders.filter { $0.parentID == parentID }
    }

    func ancestorChain(forFolder id: UUID) -> [BookmarkFolder] {
        var chain: [BookmarkFolder] = []
        var visited: Set<UUID> = []
        var cursor: UUID? = id
        while let currentID = cursor,
              visited.insert(currentID).inserted,
              let folder = bookmarkFolders.first(where: { $0.id == currentID }) {
            chain.append(folder)
            cursor = folder.parentID
        }
        return chain.reversed()
    }

    func folderPathLabel(for id: UUID) -> String {
        let names = ancestorChain(forFolder: id).map(\.name)
        return names.isEmpty ? "书签栏顶层" : names.joined(separator: " / ")
    }

    func flattenedBookmarkFolders(excluding excludedSubtreeRootID: UUID? = nil) -> [BookmarkFolderTreeItem] {
        let excludedIDs: Set<UUID> = excludedSubtreeRootID.map {
            BookmarkStore.descendantFolderIDs(of: $0, in: bookmarkFolders)
        } ?? []

        var result: [BookmarkFolderTreeItem] = []
        var visited: Set<UUID> = []

        func walk(parentID: UUID?, depth: Int, prefixNames: [String]) {
            guard depth <= 12 else { return }
            for folder in childBookmarkFolders(of: parentID) {
                guard !excludedIDs.contains(folder.id), visited.insert(folder.id).inserted else { continue }
                let names = prefixNames + [folder.name]
                result.append(BookmarkFolderTreeItem(
                    folder: folder,
                    depth: depth,
                    pathLabel: names.joined(separator: " / ")
                ))
                walk(parentID: folder.id, depth: depth + 1, prefixNames: names)
            }
        }

        walk(parentID: nil, depth: 0, prefixNames: [])
        return result
    }

    func canMoveBookmarkFolder(_ folderID: UUID, toParent parentID: UUID?) -> Bool {
        guard let parentID else { return true }
        return !BookmarkStore.isDescendant(parentID, of: folderID, in: bookmarkFolders)
    }

    var topLevelBookmarks: [BookmarkEntry] {
        bookmarkEntries.filter { $0.folderID == nil }
    }

    func bookmarks(inFolder folderID: UUID) -> [BookmarkEntry] {
        bookmarkEntries.filter { $0.folderID == folderID }
    }

    func bookmarksRecursively(inFolder folderID: UUID) -> [BookmarkEntry] {
        let subtreeIDs = BookmarkStore.descendantFolderIDs(of: folderID, in: bookmarkFolders)
        return bookmarkEntries.filter { entry in
            guard let fid = entry.folderID else { return false }
            return subtreeIDs.contains(fid)
        }
    }

    func pendingHunkCount(inFolder folderID: UUID) -> Int {
        bookmarksRecursively(inFolder: folderID).reduce(0) { acc, entry in
            if case .anchor(let id) = entry.target {
                return acc + pendingHunkCount(forAnchor: id)
            }
            return acc
        }
    }

    var canGoBack: Bool { workspaceTabState.canGoBack }
    var canGoForward: Bool { workspaceTabState.canGoForward }

    // MARK: - Init

    init() {
        let savedPath = UserDefaults.standard.string(forKey: "HarnessNotes.vaultPath")
            ?? VaultLayout.defaultVaultURL.path
        let externalCache = UserDefaults.standard.bool(forKey: "HarnessNotes.useExternalCacheIndex")
        self.vaultPath = savedPath
        self.useExternalCacheIndex = externalCache
        self.vaultLayout = VaultLayout(rootURL: URL(fileURLWithPath: savedPath, isDirectory: true), useExternalCacheIndex: externalCache)

        var loadedRouterConfig: ModelRouterConfig
        if let data = UserDefaults.standard.data(forKey: "HarnessNotes.routerConfig"),
           let decoded = try? JSONDecoder().decode(ModelRouterConfig.self, from: data) {
            loadedRouterConfig = decoded
        } else {
            loadedRouterConfig = ModelRouterConfig()
        }

        // 首次接入 OpenCode Go 时，自动切换默认主力/轻量轨至 OpenCode Go 免费模型（可随时在顶栏或设置切回）
        if !UserDefaults.standard.bool(forKey: "HarnessNotes.migratedOpenCodeGoFree.v1") {
            loadedRouterConfig.reasoningRoute = ModelRouteTarget(provider: .openCodeGo, model: OpenCodeGoProvider.autoFreeModel)
            loadedRouterConfig.fastRoute = ModelRouteTarget(provider: .openCodeGo, model: OpenCodeGoProvider.autoFreeModel)
            UserDefaults.standard.set(true, forKey: "HarnessNotes.migratedOpenCodeGoFree.v1")
            if let encoded = try? JSONEncoder().encode(loadedRouterConfig) {
                UserDefaults.standard.set(encoded, forKey: "HarnessNotes.routerConfig")
            }
        }
        // 将行内补全快速轨与主力 AI 助手保持一致（切回 OpenCode Go，暂不走 DeepSeek 直连 API）
        if !UserDefaults.standard.bool(forKey: "HarnessNotes.restoreFastRouteOpenCodeGo.v1") {
            loadedRouterConfig.fastRoute = loadedRouterConfig.reasoningRoute
            UserDefaults.standard.set(true, forKey: "HarnessNotes.restoreFastRouteOpenCodeGo.v1")
            if let encoded = try? JSONEncoder().encode(loadedRouterConfig) {
                UserDefaults.standard.set(encoded, forKey: "HarnessNotes.routerConfig")
            }
        }
        self.routerConfig = loadedRouterConfig

        let initialTab = BrowserTab(kind: .write, title: "写作")
        self.tabs = [initialTab]
        self.activeTabID = initialTab.id
        self.tabHistory = [initialTab.id]
        self.historyCursor = 0
        self.sidePanelMessages = []

        if let prefData = UserDefaults.standard.data(forKey: "HarnessNotes.editorPrefs"),
           let decodedPrefs = try? JSONDecoder().decode(EditorPreferences.self, from: prefData) {
            self.editorPrefs = decodedPrefs
        }
        if UserDefaults.standard.object(forKey: "HarnessNotes.showAISidePanel") != nil {
            self.showAISidePanel = UserDefaults.standard.bool(forKey: "HarnessNotes.showAISidePanel")
        } else {
            self.showAISidePanel = false
        }

        Task {
            await bootstrapVault()
            await refreshOpenCodeGoModels()
            await refreshOllamaStatus()
        }

        // 切出时落盘。退出由应用代理等待全部保存完成。
        NotificationCenter.default.addObserver(
            forName: NSApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.flushDraftsAndTabsImmediately()
            }
        }
    }

    func updateEditorPrefs(_ mutate: (inout EditorPreferences) -> Void) {
        mutate(&editorPrefs)
        editorPrefs.fontSize = min(22.0, max(13.0, editorPrefs.fontSize))
        if let data = try? JSONEncoder().encode(editorPrefs) {
            UserDefaults.standard.set(data, forKey: "HarnessNotes.editorPrefs")
        }
    }

    func adjustEditorFontSize(delta: Double) {
        updateEditorPrefs { $0.fontSize += delta }
    }

    func resetEditorFontSize() {
        updateEditorPrefs { $0.fontSize = 16.0 }
    }

    func toggleZenMode() {
        isZenMode.toggle()
        showToast(isZenMode ? "已进入纯净写作模式（⌘⇧\\ 退出）" : "已退出纯净写作模式")
    }
}
