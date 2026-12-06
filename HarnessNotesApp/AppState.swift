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

struct AISidePanelMessage: Identifiable, Hashable, Codable {
    enum Sender: String, Hashable, Codable {
        case user
        case assistant
        case systemNotice
    }

    let id: UUID
    let sender: Sender
    var text: String
    let timestamp: Date
    var promotableRule: String?
    var promotableIntentQuery: String?
    var citedEntries: [RawEntry]
    var toolTraces: [AgentToolTrace]

    init(
        id: UUID = UUID(),
        sender: Sender,
        text: String,
        timestamp: Date = Date(),
        promotableRule: String? = nil,
        promotableIntentQuery: String? = nil,
        citedEntries: [RawEntry] = [],
        toolTraces: [AgentToolTrace] = []
    ) {
        self.id = id
        self.sender = sender
        self.text = text
        self.timestamp = timestamp
        self.promotableRule = promotableRule
        self.promotableIntentQuery = promotableIntentQuery
        self.citedEntries = citedEntries
        self.toolTraces = toolTraces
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

    var subtitle: String {
        switch self {
        case .auto: return "可自主打开/编辑/归类文档"
        case .chatOnly: return "纯思考讨论，不操作界面"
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
    var commandPaletteQuery: String = ""
    var commandPaletteHits: [SearchHit] = []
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
    private var draftSaveTask: Task<Void, Never>?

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
    var aiAgentMode: AIAgentMode = .auto
    var chatSessions: [AIChatSession] = []
    var activeChatSessionID: UUID = UUID()
    var agentHighlightedTabID: UUID? = nil
    private var agentHighlightClearTask: Task<Void, Never>?

    // MARK: - Vault & 原始流 & 向量索引状态
    var vaultPath: String
    var useExternalCacheIndex: Bool
    var entries: [RawEntry] = []
    var embeddedEntryCount: Int = 0
    var isBackfillingEmbeddings: Bool = false
    var searchQuery: String = ""
    var searchHits: [SearchHit] = []
    var isSearching: Bool = false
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
    private var ambientRecallTask: Task<Void, Never>?

    // MARK: - 补全实测观测仪 & 隐式偏好演化
    var completionTelemetry: [CompletionTelemetrySample] = []
    var implicitPreferenceSuggestions: [ImplicitPreferenceSuggestion] = []
    private var dismissedImplicitRules: Set<String> = []

    // MARK: - 性能优化缓存（避免每次按键/光标移动全库正则扫描）
    private static let vaultTagRegex = try? NSRegularExpression(pattern: #"(?:^|\s)#([\p{L}\p{N}_\-/]+)"#)
    @ObservationIgnored private var cachedTagsFingerprint: (entryCount: Int, latestEntryID: UUID?, anchorCount: Int, anchorTotalChars: Int) = (-1, nil, -1, -1)
    @ObservationIgnored private var cachedKnownVaultTags: [String] = []
    @ObservationIgnored private var commandPaletteSearchTask: Task<Void, Never>?
    @ObservationIgnored private var sidePanelRequestTask: Task<Void, Never>?
    @ObservationIgnored private var lastSidePanelPrompt: String = ""
    private var recentlyClosedTabs: [(tab: BrowserTab, draft: String?)] = []

    // MARK: - 动态视图
    var selectedLayoutHint: LayoutHint = .outline
    var savedViews: [ViewIntent] = []
    var viewRecalledEntries: [UUID: [RawEntry]] = [:]
    var isCompilingView: Bool = false
    var usedOfflineFallback: Bool = false

    // MARK: - 锚点区 & Nimbalyst 行内 Diff 安全阀
    var anchors: [AnchorDocument] = []
    var anchorContents: [UUID: String] = [:]
    var externalFileContents: [String: String] = [:]
    /// 尚未成功落盘的笔记草稿。退出和重新打开标签时以这里为准，避免用旧内存覆盖新输入。
    private var dirtyAnchorDrafts: [UUID: String] = [:]
    private var dirtyExternalDrafts: [String: String] = [:]
    var proposals: [ChangeProposal] = []

    // MARK: - 个人认知宪法 & 后台园艺 (GardeningActor)
    var policy: UserPolicy = UserPolicy()
    var steeringHistory: [SteeringDiff] = []
    var topicClusters: [TopicCluster] = []
    var socraticInsights: [SocraticInsight] = []
    var gardeningRuns: [GardeningRunReport] = []
    var isGardeningRunning: Bool = false
    private var capturesSinceLastGarden: Int = 0
    private var periodicGardeningTask: Task<Void, Never>?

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
        case .openAI, .anthropic, .gemini, .openAICompatible:
            let key = KeychainStore.load(account: routerConfig.reasoningRoute.provider.keychainAccount) ?? ""
            return !key.isEmpty
        }
    }

    // MARK: - Toast / Error
    var toastMessage: String?
    var lastErrorMessage: String?

    // MARK: - HarnessCore Actors
    private var vaultLayout: VaultLayout
    private var rawStore: RawStreamStore?
    private var database: DatabaseManager?
    private var policyStore: PolicyStore?
    private var anchorStore: AnchorStore?
    private var bookmarkStore: BookmarkStore?
    private var draftStore: DraftStore?
    private var assetStore: AssetStore?
    private var ingestion: IngestionActor?
    private var viewCompiler: ViewCompilerActor?
    private var gardeningActor: GardeningActor?
    private var fileWatcher: VaultFileWatcher?
    private var lastInternalWriteAt: Date = .distantPast
    private var lastAutoSnapshotAtByAnchor: [UUID: Date] = [:]
    private let inlineCompletionCache = InlineCompletionCache()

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
            return anchors.first { $0.id == id }?.title ?? "锚点文档"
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

    var canGoBack: Bool { historyCursor > 0 }
    var canGoForward: Bool { historyCursor >= 0 && historyCursor < tabHistory.count - 1 }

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

        // 切出窗口或退出应用时立刻同步落盘草稿与打开标签页，彻底防丢
        NotificationCenter.default.addObserver(
            forName: NSApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.flushDraftsAndTabsImmediately()
            }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.flushDraftsAndTabsImmediately()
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

    // MARK: - 行内幽灵字补全风格管理与轻量快轨请求

    func updateCompletionSettings(_ mutate: (inout CompletionSettings) -> Void) {
        mutate(&completionSettings)
        completionSettings.debounceMilliseconds = min(1500, max(250, completionSettings.debounceMilliseconds))
        completionSettings.pauseMilliseconds = min(2500, max(500, completionSettings.pauseMilliseconds))
        completionSettings.maxPromptTokens = min(32768, max(256, completionSettings.maxPromptTokens))
        completionSettings.maxOutputTokens = completionSettings.maxOutputTokens <= 0 ? 0 : min(16384, max(16, completionSettings.maxOutputTokens))
        let latest = completionSettings
        UserDefaults.standard.set(latest.activeStyleID, forKey: "HarnessNotes.completionActiveStyleID")
        lastInternalWriteAt = Date()
        Task {
            do {
                try await policyStore?.saveCompletionSettings(latest)
            } catch {
                lastErrorMessage = "保存补全风格失败：\(error.localizedDescription)"
            }
        }
    }

    func selectCompletionTriggerMode(_ mode: CompletionTriggerMode) {
        updateCompletionSettings { $0.triggerMode = mode }
        showToast("行内补全已切至「\(mode.displayName)」")
    }

    func selectCompletionStyle(_ styleID: String) {
        updateCompletionSettings { $0.activeStyleID = styleID }
        showToast("行内补全风格已切至「\(completionSettings.activeStyle.name)」")
    }

    func upsertCompletionStyle(_ profile: CompletionStyleProfile) {
        updateCompletionSettings { settings in
            if let idx = settings.styles.firstIndex(where: { $0.id == profile.id }) {
                settings.styles[idx] = profile
            } else {
                settings.styles.append(profile)
            }
        }
    }

    func deleteCompletionStyle(_ styleID: String) {
        updateCompletionSettings { settings in
            guard settings.styles.count > 1 else { return }
            settings.styles.removeAll { $0.id == styleID }
            if settings.activeStyleID == styleID, let first = settings.styles.first {
                settings.activeStyleID = first.id
            }
        }
    }

    func resetCompletionStylesToDefaults() {
        updateCompletionSettings { settings in
            settings.styles = CompletionStyleProfile.builtInPresets
            settings.activeStyleID = CompletionStyleProfile.builtInPresets[0].id
            settings.triggerMode = .auto
            settings.enableVaultMemorySearch = false
            settings.debounceMilliseconds = 300
            settings.pauseMilliseconds = 900
            settings.maxPromptTokens = 2048
            settings.maxOutputTokens = 0
        }
        Task { await inlineCompletionCache.clear() }
        showToast("已恢复默认补全风格预设")
    }

    /// 写作时零 Token 后台召回相关历史随记与受保护笔记（本地 FTS5 + Accelerate SIMD，<2ms，不调用 LLM）
    func scheduleAmbientRelatedNotesRefresh(for text: String, excludingAnchorID: UUID? = nil) {
        ambientRecallTask?.cancel()
        ambientRecallClaimedCurrentPause = false
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count >= 12 else {
            if !ambientRelatedNotes.isEmpty {
                ambientRelatedNotes = []
            }
            return
        }
        let querySeed = String(cleaned.suffix(180))
        ambientRecallTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled, let self else { return }
            guard !self.isInlineGhostCompletionActive else { return }
            await self.refreshAmbientRelatedNotesNow(querySeed: querySeed, excludingAnchorID: excludingAnchorID)
        }
    }

    private func refreshAmbientRelatedNotesNow(querySeed: String, excludingAnchorID: UUID?) async {
        var results: [AmbientRelatedNote] = []

        // 1. 本地混合检索历史随记（零 Token、零网络）
        if let ingestion {
            let embedder = routerConfig.makeEmbeddingProvider()
            let hits = (try? await ingestion.hybridSearch(
                query: querySeed,
                embeddingProvider: embedder,
                embeddingModelKey: routerConfig.activeEmbeddingModelKey,
                limit: 3
            )) ?? []
            for hit in hits {
                let compact = hit.entry.content
                    .replacingOccurrences(of: "\n", with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !compact.isEmpty else { continue }
                // 避免把与当前正文完全相同的内容召回
                if querySeed.contains(compact.prefix(40)) { continue }
                let firstLine = hit.entry.content
                    .components(separatedBy: .newlines)
                    .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }?
                    .replacingOccurrences(of: "#", with: "")
                    .trimmingCharacters(in: .whitespaces) ?? "随记"
                results.append(
                    AmbientRelatedNote(
                        id: "raw:\(hit.entry.id.uuidString)",
                        kind: .rawEntry(hit.entry),
                        title: String(firstLine.prefix(28)),
                        snippet: String(compact.prefix(110)),
                        matchBadge: hit.matchKind.badgeLabel,
                        timestamp: hit.entry.createdAt
                    )
                )
            }
        }

        // 2. 轻量匹配已有受保护笔记（排除当前正在编辑的笔记）
        let lowerSeed = querySeed.lowercased()
        for doc in anchors where doc.id != excludingAnchorID {
            let lowerTitle = doc.title.lowercased()
            let titleTokens = lowerTitle.split(whereSeparator: { $0.isWhitespace || $0.isPunctuation }).filter { $0.count >= 2 }
            let matched = (!lowerTitle.isEmpty && lowerSeed.contains(lowerTitle))
                || titleTokens.contains(where: { lowerSeed.contains($0) })
            if matched {
                let preview = (anchorContents[doc.id] ?? "")
                    .replacingOccurrences(of: "\n", with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                results.append(
                    AmbientRelatedNote(
                        id: "anchor:\(doc.id.uuidString)",
                        kind: .anchor(doc),
                        title: doc.title,
                        snippet: preview.isEmpty ? "受保护笔记" : String(preview.prefix(110)),
                        matchBadge: "笔记",
                        timestamp: doc.updatedAt
                    )
                )
            }
            if results.count >= 4 { break }
        }

        guard !isInlineGhostCompletionActive else { return }
        let finalResults = Array(results.prefix(4))
        ambientRelatedNotes = finalResults
        if !finalResults.isEmpty {
            ambientRecallClaimedCurrentPause = true
        }
    }

    /// 笔记底部「来路」数据：从哪条随记转来、谁用 [[ ]] 链过这篇、哪些随记提到它
    struct AnchorBacklinkItem: Identifiable, Hashable {
        let anchor: AnchorDocument
        let excerpt: String
        var id: UUID { anchor.id }
    }

    struct AnchorProvenance {
        let sourceEntry: RawEntry?
        let backlinks: [AnchorBacklinkItem]
        let mentioningEntries: [RawEntry]

        var totalCount: Int {
            (sourceEntry == nil ? 0 : 1) + backlinks.count + mentioningEntries.count
        }
        var isEmpty: Bool { totalCount == 0 }
    }

    func anchorProvenance(for anchorID: UUID) -> AnchorProvenance {
        guard let target = anchors.first(where: { $0.id == anchorID }) else {
            return AnchorProvenance(sourceEntry: nil, backlinks: [], mentioningEntries: [])
        }

        let sourceEntry = target.sourceRawEntryID.flatMap { sourceID in
            entries.first(where: { $0.id == sourceID })
        }

        let rawTitle = target.title.trimmingCharacters(in: .whitespacesAndNewlines)

        var backlinks: [AnchorBacklinkItem] = []
        if !rawTitle.isEmpty {
            for doc in anchors where doc.id != anchorID {
                let body = anchorContents[doc.id] ?? ""
                guard let matchedLine = WikiLinkParser.firstMatchingLine(in: body, targetingTitle: rawTitle) else { continue }
                backlinks.append(AnchorBacklinkItem(anchor: doc, excerpt: String(matchedLine.prefix(100))))
            }
            backlinks.sort { $0.anchor.updatedAt > $1.anchor.updatedAt }
        }

        var mentioningEntries: [RawEntry] = []
        if !rawTitle.isEmpty {
            for entry in entries {
                if entry.id == target.sourceRawEntryID { continue }
                let explicitLink = WikiLinkParser.extractTargetTitles(in: entry.content)
                    .contains { $0.caseInsensitiveCompare(rawTitle) == .orderedSame }
                if explicitLink {
                    mentioningEntries.append(entry)
                    if mentioningEntries.count >= 8 { break }
                }
            }
        }

        return AnchorProvenance(
            sourceEntry: sourceEntry,
            backlinks: backlinks,
            mentioningEntries: mentioningEntries
        )
    }

    private func recordCompletionTelemetry(
        model: String,
        styleName: String,
        latencyMs: Int,
        cacheHit: Bool,
        estimatedPromptTokens: Int,
        estimatedOutputTokens: Int
    ) {
        completionTelemetry.append(
            CompletionTelemetrySample(
                timestamp: Date(),
                model: model,
                styleName: styleName,
                latencyMs: latencyMs,
                cacheHit: cacheHit,
                estimatedPromptTokens: estimatedPromptTokens,
                estimatedOutputTokens: estimatedOutputTokens
            )
        )
        if completionTelemetry.count > 30 {
            completionTelemetry.removeFirst(completionTelemetry.count - 30)
        }
    }

    func clearCompletionTelemetry() {
        completionTelemetry.removeAll()
    }

    /// 基于历史拒绝修改建议与视图调整记录，提炼可一键沉淀为长期偏好的隐式规则建议
    func refreshImplicitPreferenceSuggestions() {
        var candidates: [ImplicitPreferenceSuggestion] = []
        let existingRules = Set(policy.styleRules + policy.clusteringRules)

        // 1. 分析连续拒绝的修改建议模式
        let rejectedHunks = proposals.flatMap(\.hunks).filter { $0.status == .rejected }
        let rejectedLongRewrites = rejectedHunks.filter { $0.isReplacement && $0.proposedText.count > 80 }
        if rejectedLongRewrites.count >= 2 {
            let rule = "修改受保护笔记时优先做精准局部微调，避免大段重写原文"
            if !existingRules.contains(rule) && !dismissedImplicitRules.contains(rule) {
                candidates.append(
                    ImplicitPreferenceSuggestion(
                        proposedRule: rule,
                        evidence: "检测到你已拒绝 \(rejectedLongRewrites.count) 次较长段落改写建议"
                    )
                )
            }
        }
        let rejectedAppends = rejectedHunks.filter { !$0.isReplacement }
        if rejectedAppends.count >= 2 {
            let rule = "仅在补充实质性新观点或案例时才向受保护笔记追加段落，避免泛泛总结"
            if !existingRules.contains(rule) && !dismissedImplicitRules.contains(rule) {
                candidates.append(
                    ImplicitPreferenceSuggestion(
                        proposedRule: rule,
                        evidence: "检测到你已拒绝 \(rejectedAppends.count) 次文末追加建议"
                    )
                )
            }
        }

        // 2. 分析高频重复的视图调整意图
        let steeringTexts = steeringHistory.map(\.userFeedback)
        let conciseHits = steeringTexts.filter {
            $0.contains("简短") || $0.contains("精简") || $0.contains("太长") || $0.contains("简洁")
        }
        if conciseHits.count >= 2 {
            let rule = "输出保持高信息密度与简短句式，直接给结论，避免冗长铺垫"
            if !existingRules.contains(rule) && !dismissedImplicitRules.contains(rule) {
                candidates.append(
                    ImplicitPreferenceSuggestion(
                        proposedRule: rule,
                        evidence: "你在 \(conciseHits.count) 次视图调整中反复要求更精简"
                    )
                )
            }
        }

        let bilingualHits = steeringTexts.filter {
            $0.contains("英文") || $0.contains("双语") || $0.lowercased().contains("english")
        }
        if bilingualHits.count >= 2 {
            let rule = "涉及英文概念或学习笔记时保留原词与双语对照"
            if !existingRules.contains(rule) && !dismissedImplicitRules.contains(rule) {
                candidates.append(
                    ImplicitPreferenceSuggestion(
                        proposedRule: rule,
                        evidence: "你在 \(bilingualHits.count) 次视图调整中提及英文/双语要求"
                    )
                )
            }
        }

        implicitPreferenceSuggestions = candidates
    }

    func acceptImplicitPreferenceSuggestion(_ suggestion: ImplicitPreferenceSuggestion) async {
        if !policy.styleRules.contains(suggestion.proposedRule) {
            policy.styleRules.append(suggestion.proposedRule)
            await savePolicy()
        }
        dismissedImplicitRules.insert(suggestion.proposedRule)
        implicitPreferenceSuggestions.removeAll { $0.id == suggestion.id }
        showToast("已沉淀为长期 AI 偏好规则")
    }

    func dismissImplicitPreferenceSuggestion(_ suggestion: ImplicitPreferenceSuggestion) {
        dismissedImplicitRules.insert(suggestion.proposedRule)
        implicitPreferenceSuggestions.removeAll { $0.id == suggestion.id }
    }

    func requestInlineCompletion(
        prefix: String,
        suffix: String,
        documentTitle: String?,
        manualTrigger: Bool,
        onPartial: (@MainActor (String) -> Void)? = nil
    ) async -> String? {
        let style = completionSettings.activeStyle
        let route = routerConfig.fastRoute
        let useMemory = completionSettings.enableVaultMemorySearch && style.useVaultMemory

        // 自动触发优先命中前台 LRU / 前缀延展缓存（0ms、0 Token）；手动 ⌥Tab 允许跳过缓存重新生成
        if !manualTrigger,
           let cached = await inlineCompletionCache.lookup(
               prefix: prefix,
               suffix: suffix,
               styleID: style.id,
               model: route.model,
               memoryEnabled: useMemory
           ) {
            recordCompletionTelemetry(
                model: route.model,
                styleName: style.name,
                latencyMs: 0,
                cacheHit: true,
                estimatedPromptTokens: 0,
                estimatedOutputTokens: 0
            )
            return cached
        }

        let startDate = Date()
        let provider = routerConfig.makeLLMProvider(for: route)

        var recalled: [RawEntry] = []
        if useMemory, let ingestion {
            let querySeed = String(prefix.suffix(120)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !querySeed.isEmpty {
                let embedder = routerConfig.makeEmbeddingProvider()
                let hits = (try? await ingestion.hybridSearch(
                    query: querySeed,
                    embeddingProvider: embedder,
                    embeddingModelKey: routerConfig.activeEmbeddingModelKey,
                    limit: 2
                )) ?? []
                recalled = hits.map(\.entry)
            }
        }

        let engine = InlineCompletionEngine()
        var effectiveStyle = style
        effectiveStyle.useVaultMemory = useMemory
        let req = InlineCompletionRequest(
            prefixText: prefix,
            suffixText: suffix,
            documentTitle: documentTitle,
            style: effectiveStyle,
            policyStyleRules: policy.styleRules,
            recalledEntries: recalled,
            knownAnchorTitles: useMemory ? anchors.map(\.title) : [],
            maxPromptTokens: completionSettings.maxPromptTokens,
            maxOutputTokens: completionSettings.maxOutputTokens
        )
        do {
            let partialHandler: (@Sendable (String) async -> Void)? = onPartial.map { cb in
                { @Sendable partial in
                    await MainActor.run {
                        cb(partial)
                    }
                }
            }
            let suggestion = try await engine.complete(
                request: req,
                provider: provider,
                model: route.model,
                onPartial: partialHandler
            )
            guard !suggestion.isEmpty else {
                if manualTrigger {
                    showToast("当前模型未返回补全内容，可重试或切换模型")
                }
                return nil
            }
            await inlineCompletionCache.store(
                completion: suggestion,
                prefix: prefix,
                suffix: suffix,
                styleID: style.id,
                model: route.model,
                memoryEnabled: useMemory
            )
            let latencyMs = max(1, Int(Date().timeIntervalSince(startDate) * 1000))
            let estPrompt = min(completionSettings.maxPromptTokens, InlineCompletionEngine.estimateTokens(prefix) + InlineCompletionEngine.estimateTokens(suffix) + 180)
            let estOut = InlineCompletionEngine.estimateTokens(suggestion)
            recordCompletionTelemetry(
                model: route.model,
                styleName: style.name,
                latencyMs: latencyMs,
                cacheHit: false,
                estimatedPromptTokens: estPrompt,
                estimatedOutputTokens: estOut
            )
            return suggestion
        } catch {
            if manualTrigger {
                showToast("补全请求失败：\(error.localizedDescription)")
            }
            return nil
        }
    }

    /// Vault 中已使用过的全部标签（供 `#` 自动补全使用，按出现频次降序；带 O(1) 指纹缓存避免每次按键全库扫描）
    var knownVaultTags: [String] {
        let totalAnchorChars = anchorContents.values.reduce(0) { $0 + $1.utf16.count }
        let fp = (entries.count, entries.first?.id, anchors.count, totalAnchorChars)
        if fp == cachedTagsFingerprint {
            return cachedKnownVaultTags
        }
        var counts: [String: Int] = [:]
        let regex = Self.vaultTagRegex
        let texts: [String] = entries.map(\.content) + Array(anchorContents.values)
        for text in texts where text.contains("#") {
            let ns = text as NSString
            if let matches = regex?.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                for m in matches {
                    let tag = ns.substring(with: m.range(at: 1))
                    if !tag.isEmpty {
                        counts[tag, default: 0] += 1
                    }
                }
            }
        }
        let sorted = counts
            .sorted { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value > rhs.value }
                return lhs.key < rhs.key
            }
            .map(\.key)
        cachedTagsFingerprint = fp
        cachedKnownVaultTags = sorted
        return sorted
    }

    /// 供 `[[` 双向引用补全使用的候选目标（受保护笔记 + 自动主题）
    var wikiLinkSuggestions: [(title: String, subtitle: String, isAnchor: Bool)] {
        var result: [(String, String, Bool)] = anchors.map { doc in
            (doc.title, doc.isLocked ? "受保护笔记" : "笔记", true)
        }
        let anchorTitles = Set(anchors.map(\.title))
        for topic in topicClusters where !anchorTitles.contains(topic.title) {
            result.append((topic.title, "自动主题 · \(topic.entryIDs.count) 条随记", false))
        }
        return result
    }

    /// ⌘+点击 `[[笔记标题]]` / `[[标题|显示名]]` / `[[标题#小节]]` 时按完整标题打开对应受保护笔记或自动主题
    func openWikiLink(title: String) {
        let trimmed = WikiLinkParser.targetTitle(from: title)
        guard !trimmed.isEmpty else { return }
        if let exact = anchors.first(where: { $0.title.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            openAnchorTab(exact)
            return
        }
        if let topic = topicClusters.first(where: { $0.title.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            openGardeningHubTab(focusingTopicID: topic.id)
            showToast("已定位至自动主题「\(topic.title)」")
            return
        }
        showToast("未找到笔记「\(trimmed)」，按 ⌘K 可全局检索")
    }

    func persistRouterConfig() {
        if let data = try? JSONEncoder().encode(routerConfig) {
            UserDefaults.standard.set(data, forKey: "HarnessNotes.routerConfig")
        }
    }

    // MARK: - Bootstrap & Vault

    func bootstrapVault() async {
        let layout = VaultLayout(
            rootURL: URL(fileURLWithPath: vaultPath, isDirectory: true),
            useExternalCacheIndex: useExternalCacheIndex
        )
        self.vaultLayout = layout
        do {
            try layout.ensureDirectoriesExist()
            let rawStore = try RawStreamStore(layout: layout)
            let db = try DatabaseManager(databaseURL: layout.databaseFileURL)
            let policyStore = try PolicyStore(layout: layout)
            let anchorStore = try AnchorStore(layout: layout)
            let bookmarkStore = try BookmarkStore(layout: layout)
            let draftStore = try DraftStore(layout: layout)
            let assetStore = try AssetStore(layout: layout)
            let ingestion = IngestionActor(rawStore: rawStore, database: db)
            let compiler = ViewCompilerActor(database: db, policyStore: policyStore, anchorStore: anchorStore)
            let gardening = try GardeningActor(
                layout: layout,
                rawStore: rawStore,
                database: db,
                policyStore: policyStore,
                anchorStore: anchorStore
            )

            self.rawStore = rawStore
            self.database = db
            self.policyStore = policyStore
            self.anchorStore = anchorStore
            self.bookmarkStore = bookmarkStore
            self.draftStore = draftStore
            self.assetStore = assetStore
            self.ingestion = ingestion
            self.viewCompiler = compiler
            self.gardeningActor = gardening

            self.entries = try await ingestion.syncIndexFromRawStream()
            self.policy = try await policyStore.loadPolicy()
            var loadedCompletion = (try? await policyStore.loadCompletionSettings()) ?? .default
            // 一次性迁移：仅「记忆关联」风格默认带入历史随记，其余内置风格不再每次触发都检索并注入记忆（直接省 token 与延迟）
            if !UserDefaults.standard.bool(forKey: "HarnessNotes.completionDefaults.v2") {
                for idx in loadedCompletion.styles.indices where loadedCompletion.styles[idx].isBuiltIn {
                    loadedCompletion.styles[idx].useVaultMemory = loadedCompletion.styles[idx].id == "memory_weave"
                }
                UserDefaults.standard.set(true, forKey: "HarnessNotes.completionDefaults.v2")
                try? await policyStore.saveCompletionSettings(loadedCompletion)
            }
            // 一次性迁移：应用低延迟与省 Token 补全默认参数（防抖 300ms、最大输入 1024 tokens、最大输出 64 tokens）
            if !UserDefaults.standard.bool(forKey: "HarnessNotes.completionTokenDelayOpt.v3") {
                loadedCompletion.debounceMilliseconds = 300
                loadedCompletion.maxPromptTokens = 1024
                loadedCompletion.maxOutputTokens = 64
                UserDefaults.standard.set(true, forKey: "HarnessNotes.completionTokenDelayOpt.v3")
                try? await policyStore.saveCompletionSettings(loadedCompletion)
            }
            // 一次性迁移：升级内置补全风格为高认知增量 Prompt（保留用户自定义风格），默认切至「认知拓宽」
            if !UserDefaults.standard.bool(forKey: "HarnessNotes.completionCognitivePrompt.v4") {
                let customStyles = loadedCompletion.styles.filter { !$0.isBuiltIn }
                loadedCompletion.styles = CompletionStyleProfile.builtInPresets + customStyles
                if loadedCompletion.activeStyleID == "concise_continue" || !loadedCompletion.styles.contains(where: { $0.id == loadedCompletion.activeStyleID }) {
                    loadedCompletion.activeStyleID = "cognitive_expand"
                }
                UserDefaults.standard.set(loadedCompletion.activeStyleID, forKey: "HarnessNotes.completionActiveStyleID")
                UserDefaults.standard.set(true, forKey: "HarnessNotes.completionCognitivePrompt.v4")
                try? await policyStore.saveCompletionSettings(loadedCompletion)
            }
            // 一次性迁移：移除 FIM 时代的 64/128 输出 Token 硬限制，默认切至 2048 输入 + 不限制输出（用户可在设置里自由填写）
            if !UserDefaults.standard.bool(forKey: "HarnessNotes.completionChatNative.v5") {
                if loadedCompletion.maxPromptTokens == 1024 {
                    loadedCompletion.maxPromptTokens = 2048
                }
                if loadedCompletion.maxOutputTokens == 64 || loadedCompletion.maxOutputTokens == 128 {
                    loadedCompletion.maxOutputTokens = 0
                }
                UserDefaults.standard.set(true, forKey: "HarnessNotes.completionChatNative.v5")
                try? await policyStore.saveCompletionSettings(loadedCompletion)
            }
            // 当前选中的补全风格同时镜像到本机偏好，保证重启后绝不回退到默认
            if let mirroredID = UserDefaults.standard.string(forKey: "HarnessNotes.completionActiveStyleID"),
               loadedCompletion.styles.contains(where: { $0.id == mirroredID }) {
                loadedCompletion.activeStyleID = mirroredID
            }
            self.completionSettings = loadedCompletion
            self.steeringHistory = try await policyStore.loadSteeringHistory()
            self.anchors = try await anchorStore.listAnchors()
            self.proposals = try await anchorStore.listProposals()
            self.savedViews = try await anchorStore.listSavedViews()
            self.topicClusters = (try? await gardening.loadTopics()) ?? []
            self.socraticInsights = (try? await gardening.loadInsights()) ?? []
            self.gardeningRuns = (try? await gardening.loadRunReports()) ?? []

            for anchor in anchors {
                if let content = try? await anchorStore.readContent(of: anchor) {
                    anchorContents[anchor.id] = content
                }
            }
            for view in savedViews {
                if let cited = try? await rawStore.read(ids: view.citedRawIDs) {
                    viewRecalledEntries[view.id] = cited
                }
            }

            // 恢复未提交的写作草稿与上次打开的全部标签页（Chrome 级会话恢复，绝不丢进度）
            let restoredDrafts = (try? await draftStore.loadDrafts()) ?? []
            for draft in restoredDrafts {
                draftsByTabID[draft.id] = draft.content
            }

            if tabs.count == 1,
               tabs[0].kind == .write,
               (draftsByTabID[tabs[0].id] ?? "").isEmpty {
                if let savedSession = loadWorkspaceTabsSession(), !savedSession.tabs.isEmpty {
                    let validTabs = savedSession.tabs.compactMap { tab -> BrowserTab? in
                        var copy = tab
                        switch tab.kind {
                        case .anchor(let id):
                            guard let doc = anchors.first(where: { $0.id == id }) else { return nil }
                            copy.title = doc.title
                            return copy
                        case .dynamicView(let id):
                            guard let view = savedViews.first(where: { $0.id == id }) else { return nil }
                            copy.title = view.query
                            return copy
                        case .write:
                            if let draftText = draftsByTabID[tab.id] {
                                copy.title = Self.draftTitle(from: draftText)
                            }
                            return copy
                        case .externalFile(let path):
                            guard FileManager.default.fileExists(atPath: path),
                                  let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
                            externalFileContents[path] = text
                            copy.title = URL(fileURLWithPath: path).lastPathComponent
                            return copy
                        default:
                            return copy
                        }
                    }
                    if !validTabs.isEmpty {
                        tabs = validTabs
                        activeTabID = validTabs.contains(where: { $0.id == savedSession.activeTabID })
                            ? savedSession.activeTabID
                            : validTabs[0].id
                        tabHistory = [activeTabID]
                        historyCursor = 0
                    }
                } else {
                    var initialTabs: [BrowserTab] = []
                    for draft in restoredDrafts {
                        initialTabs.append(BrowserTab(
                            id: draft.id,
                            kind: .write,
                            title: Self.draftTitle(from: draft.content)
                        ))
                    }
                    // 若首次升级恢复且有近期编辑的受保护笔记，自动一起打开方便无缝接续
                    if let recentAnchor = anchors.sorted(by: { $0.updatedAt > $1.updatedAt }).first {
                        initialTabs.append(BrowserTab(kind: .anchor(recentAnchor.id), title: recentAnchor.title))
                    }
                    if !initialTabs.isEmpty {
                        tabs = initialTabs
                        activeTabID = initialTabs.last!.id
                        tabHistory = [activeTabID]
                        historyCursor = 0
                    }
                }
            }

            await syncBookmarksFromStore()
            loadChatSessions()
            await refreshEmbeddingStats()
            Task { await backfillEmbeddingsSilently() }
            startPeriodicGardeningLoop()
            startFileWatcher(layout: layout)
            self.lastErrorMessage = nil
        } catch {
            self.lastErrorMessage = "初始化 Vault 失败：\(error.localizedDescription)"
        }
    }

    func toggleExternalCacheIndex(_ enabled: Bool) async {
        useExternalCacheIndex = enabled
        UserDefaults.standard.set(enabled, forKey: "HarnessNotes.useExternalCacheIndex")
        await bootstrapVault()
        showToast(enabled ? "已开启同步友好模式：SQLite 索引已移至本机缓存" : "SQLite 索引已切回 Vault 根目录")
    }

    func refreshEmbeddingStats() async {
        guard let ingestion else { return }
        embeddedEntryCount = (try? await ingestion.embeddedCount(forModelKey: routerConfig.activeEmbeddingModelKey)) ?? 0
    }

    func backfillEmbeddingsSilently(showCompletionToast: Bool = false) async {
        guard let ingestion, !isBackfillingEmbeddings else { return }
        isBackfillingEmbeddings = true
        defer { isBackfillingEmbeddings = false }

        let embedder = routerConfig.makeEmbeddingProvider()
        let key = routerConfig.activeEmbeddingModelKey
        do {
            let added = try await ingestion.backfillMissingEmbeddings(provider: embedder, modelKey: key)
            embeddedEntryCount = (try? await ingestion.embeddedCount(forModelKey: key)) ?? embeddedEntryCount
            if showCompletionToast {
                showToast(added > 0 ? "已完成 \(added) 条原始流的语义向量化（共 \(embeddedEntryCount)/\(entries.count)）" : "所有原始流均已完成语义向量化")
            }
        } catch {
            if showCompletionToast {
                lastErrorMessage = "向量化失败：\(error.localizedDescription)"
            }
        }
    }

    func rebuildAllEmbeddings() async {
        guard let ingestion else { return }
        do {
            try await ingestion.clearAllVectors()
            embeddedEntryCount = 0
            await backfillEmbeddingsSilently(showCompletionToast: true)
        } catch {
            lastErrorMessage = "清空向量失败：\(error.localizedDescription)"
        }
    }

    private func syncBookmarksFromStore() async {
        guard let bookmarkStore else { return }
        let fileExists = FileManager.default.fileExists(atPath: vaultLayout.bookmarksFileURL.path)
        var snapshot = (try? await bookmarkStore.load()) ?? BookmarksSnapshot()

        // 清理无效父分组/环路与已失效的目标
        let originalSnapshot = snapshot
        _ = BookmarkStore.sanitizeHierarchy(&snapshot)
        let validFolderIDs = Set(snapshot.folders.map(\.id))
        var cleaned: [BookmarkEntry] = []
        for var entry in snapshot.entries {
            if let fid = entry.folderID, !validFolderIDs.contains(fid) {
                entry.folderID = nil
            }
            switch entry.target {
            case .anchor(let id):
                guard anchors.contains(where: { $0.id == id }) else { continue }
                cleaned.append(entry)
            case .dynamicView(let id):
                guard savedViews.contains(where: { $0.id == id }) else { continue }
                cleaned.append(entry)
            }
        }
        snapshot.entries = cleaned

        // 首次初始化且尚无 bookmarks.json 时，自动创建 2 个示范书签分组，方便用户直观理解书签夹能力
        if !fileExists && snapshot.folders.isEmpty && snapshot.entries.isEmpty {
            let defaultFolders = [
                BookmarkFolder(name: "核心项目"),
                BookmarkFolder(name: "思考与研究")
            ]
            snapshot.folders = defaultFolders
            if let firstAnchor = anchors.first {
                snapshot.entries.append(
                    BookmarkEntry(
                        title: firstAnchor.title,
                        target: .anchor(firstAnchor.id),
                        folderID: defaultFolders[0].id
                    )
                )
            }
            try? await bookmarkStore.save(snapshot)
        } else if snapshot != originalSnapshot {
            try? await bookmarkStore.save(snapshot)
        }

        bookmarkFolders = snapshot.folders
        bookmarkEntries = snapshot.entries
    }

    func switchVaultFolder(to url: URL) async {
        vaultPath = url.path
        UserDefaults.standard.set(vaultPath, forKey: "HarnessNotes.vaultPath")
        anchorContents = [:]
        viewRecalledEntries = [:]
        draftsByTabID = [:]
        let home = BrowserTab(kind: .write, title: "写作")
        tabs = [home]
        activeTabID = home.id
        tabHistory = [home.id]
        historyCursor = 0
        await bootstrapVault()
        showToast("已切换 Vault：\(url.lastPathComponent)")
    }

    func loadDemoVault() async {
        guard let ingestion, let anchorStore, let policyStore else { return }
        do {
            try await DemoVaultSeeder.seedDemoContent(
                ingestion: ingestion,
                anchorStore: anchorStore,
                policyStore: policyStore
            )
            await bootstrapVault()
            if let firstAnchor = anchors.first {
                if !bookmarkEntries.contains(where: { $0.target == .anchor(firstAnchor.id) }) {
                    await upsertBookmark(
                        title: firstAnchor.title,
                        target: .anchor(firstAnchor.id),
                        folderID: bookmarkFolders.first?.id
                    )
                }
                openAnchorTab(firstAnchor)
            }
            showToast("已加载示例数据：受保护笔记已加入书签，含修改建议待审阅")
        } catch {
            lastErrorMessage = "载入演示库失败：\(error.localizedDescription)"
        }
    }

    func rebuildIndex() async {
        guard let ingestion else { return }
        do {
            entries = try await ingestion.syncIndexFromRawStream()
            showToast("已重新索引 \(entries.count) 条随记")
        } catch {
            lastErrorMessage = "重建索引失败：\(error.localizedDescription)"
        }
    }

    func revealVaultInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([vaultLayout.rootURL])
    }

    // MARK: - 多草稿状态管理与自动暂存

    func draftText(forTab tabID: UUID) -> String {
        draftsByTabID[tabID] ?? ""
    }

    func updateDraft(_ text: String, forTab tabID: UUID) {
        draftsByTabID[tabID] = text
        if let idx = tabs.firstIndex(where: { $0.id == tabID && $0.kind == .write }) {
            tabs[idx].title = Self.draftTitle(from: text)
        }
        scheduleDraftAutoSave()
    }

    private func scheduleDraftAutoSave() {
        draftSaveTask?.cancel()
        let snapshot: [SavedDraft] = tabs
            .filter { $0.kind == .write }
            .compactMap { tab in
                let text = draftsByTabID[tab.id] ?? ""
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                return SavedDraft(id: tab.id, content: text, updatedAt: Date())
            }
        let store = draftStore
        draftSaveTask = Task {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            try? await store?.saveDrafts(snapshot)
        }
    }

    func flushDraftsAndTabsImmediately() {
        persistWorkspaceTabs()
        let snapshot: [SavedDraft] = tabs
            .filter { $0.kind == .write }
            .compactMap { tab in
                let text = draftsByTabID[tab.id] ?? ""
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                return SavedDraft(id: tab.id, content: text, updatedAt: Date())
            }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        if let data = try? encoder.encode(snapshot) {
            try? data.write(to: vaultLayout.draftsFileURL, options: .atomic)
        }
    }

    private func persistWorkspaceTabs() {
        guard !tabs.isEmpty else { return }
        let session = WorkspaceTabsSession(tabs: tabs, activeTabID: activeTabID)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        if let data = try? encoder.encode(session) {
            try? data.write(to: vaultLayout.workspaceTabsFileURL, options: .atomic)
        }
    }

    private func loadWorkspaceTabsSession() -> WorkspaceTabsSession? {
        guard let data = try? Data(contentsOf: vaultLayout.workspaceTabsFileURL) else { return nil }
        return try? JSONDecoder().decode(WorkspaceTabsSession.self, from: data)
    }

    private static func draftTitle(from text: String) -> String {
        let firstLine = text
            .components(separatedBy: .newlines)
            .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }?
            .replacingOccurrences(of: "#", with: "")
            .trimmingCharacters(in: .whitespaces) ?? ""
        guard !firstLine.isEmpty else { return "写作" }
        return String(firstLine.prefix(14))
    }

    // MARK: - 附件图片落盘与解析

    func saveImageAsset(data: Data, fileExtension: String = "png") async -> String? {
        guard let assetStore else { return nil }
        do {
            let relativePath = try await assetStore.saveAsset(data: data, fileExtension: fileExtension)
            showToast("图片已归档至 \(relativePath)")
            return relativePath
        } catch {
            lastErrorMessage = "保存图片失败：\(error.localizedDescription)"
            return nil
        }
    }

    func resolveAssetURL(for path: String) -> URL {
        if let assetStore {
            return assetStore.resolveURL(for: path)
        }
        return vaultLayout.rootURL.appendingPathComponent(path)
    }

    // MARK: - 浏览器标签页导航

    func selectTab(_ id: UUID, recordHistory: Bool = true) {
        guard tabs.contains(where: { $0.id == id }) else { return }
        if activeTabID != id {
            ambientRecallTask?.cancel()
            ambientRelatedNotes = []
            isInlineGhostCompletionActive = false
            isAmbientRelatedPopoverOpen = false
            ambientRecallClaimedCurrentPause = false
        }
        activeTabID = id
        if recordHistory {
            if historyCursor < tabHistory.count - 1 {
                tabHistory = Array(tabHistory.prefix(historyCursor + 1))
            }
            if tabHistory.last != id {
                tabHistory.append(id)
                historyCursor = tabHistory.count - 1
            }
        }
        persistWorkspaceTabs()
    }

    /// 每次点击 `+` 或 `⌘T` 均开启一张全新的独立写作纸张
    func openNewStreamTab() {
        let tab = BrowserTab(kind: .write, title: "写作")
        tabs.append(tab)
        draftsByTabID[tab.id] = ""
        selectTab(tab.id)
    }

    func openRawArchiveTab(focusingEntryID: UUID? = nil, entry: RawEntry? = nil) {
        let targetID = entry?.id ?? focusingEntryID
        if let targetID {
            if isSearching || !searchQuery.isEmpty {
                searchQuery = ""
                searchHits = []
                isSearching = false
            }
            if let entry, !entries.contains(where: { $0.id == entry.id }) {
                pinnedHistoricalRawEntry = entry
            } else if entries.contains(where: { $0.id == targetID }) {
                pinnedHistoricalRawEntry = nil
            }
            focusedRawEntryID = targetID
            focusedRawEntryNonce &+= 1
        }
        if let existing = tabs.first(where: { $0.kind == .rawArchive }) {
            selectTab(existing.id)
            return
        }
        let tab = BrowserTab(kind: .rawArchive, title: "随记")
        tabs.append(tab)
        selectTab(tab.id)
    }

    /// 统一剪贴板存入随记入口（主菜单与菜单栏共用）：
    /// 若剪贴板附带 Safari/浏览器 URL，则按固定形状（标题、链接、日期、引用原文）落盘。
    func captureClipboardToRawStream() {
        let pb = NSPasteboard.general
        let plainText = pb.string(forType: .string)

        var extractedURL: String? = pb.string(forType: .URL)
            ?? pb.string(forType: NSPasteboard.PasteboardType("public.url"))
        var extractedTitle: String? = pb.string(forType: NSPasteboard.PasteboardType("public.url-name"))

        // Safari / WebKit 复制网页链接或选区时常写入 WebURLsWithTitlesPboardType = [[urls], [titles]]
        if let list = pb.propertyList(forType: NSPasteboard.PasteboardType("WebURLsWithTitlesPboardType")) as? [[String]] {
            if extractedURL == nil, let firstURL = list.first?.first, !firstURL.isEmpty {
                extractedURL = firstURL
            }
            if (extractedTitle == nil || extractedTitle?.isEmpty == true),
               list.count >= 2,
               let firstTitle = list[1].first,
               !firstTitle.isEmpty {
                extractedTitle = firstTitle
            }
        }

        // Chrome / Arc / Edge 划选文字复制时通常写入 org.chromium.source-url
        if extractedURL == nil,
           let chromiumURL = pb.string(forType: NSPasteboard.PasteboardType("org.chromium.source-url")),
           !chromiumURL.isEmpty {
            extractedURL = chromiumURL
        }

        // Safari 划选文字复制时通常把页面地址写入 com.apple.webarchive 的 WebMainResource.WebResourceURL
        if (extractedURL == nil || extractedTitle == nil),
           let archiveData = pb.data(forType: NSPasteboard.PasteboardType("com.apple.webarchive")) {
            let meta = ClipboardClippingFormatter.extractMetadataFromWebArchive(archiveData)
            if extractedURL == nil { extractedURL = meta.url }
            if extractedTitle == nil { extractedTitle = meta.title }
        }

        // 兜底：从 public.html 片段提取 SourceURL / og:url / canonical 与标题
        if (extractedURL == nil || extractedTitle == nil),
           let html = pb.string(forType: .html) {
            let meta = ClipboardClippingFormatter.extractMetadataFromHTML(html)
            if extractedURL == nil { extractedURL = meta.url }
            if extractedTitle == nil { extractedTitle = meta.title }
        }

        guard let formatted = ClipboardClippingFormatter.format(
            text: plainText,
            url: extractedURL,
            title: extractedTitle
        ) else {
            showToast("剪贴板中暂无可存入的文本")
            return
        }

        Task {
            await capture(content: formatted.markdown, source: .clipper)
            showToast(formatted.isStructuredWebClip ? "已将网页摘录存入随记" : "已将剪贴板内容存入随记")
        }
    }

    func openAnchorTab(_ anchor: AnchorDocument) {
        if let existing = tabs.first(where: { $0.kind == .anchor(anchor.id) }) {
            selectTab(existing.id)
            return
        }
        let tab = BrowserTab(kind: .anchor(anchor.id), title: anchor.title)
        tabs.append(tab)
        selectTab(tab.id)
    }

    func openDynamicViewTab(_ view: ViewIntent) {
        if let existing = tabs.first(where: { $0.kind == .dynamicView(view.id) }) {
            selectTab(existing.id)
            return
        }
        let tab = BrowserTab(kind: .dynamicView(view.id), title: view.query)
        tabs.append(tab)
        selectTab(tab.id)
    }

    func openPolicyTab() {
        if let existing = tabs.first(where: { $0.kind == .policy }) {
            selectTab(existing.id)
            return
        }
        let tab = BrowserTab(kind: .policy, title: "AI 偏好")
        tabs.append(tab)
        selectTab(tab.id)
    }

    func openBookmarksManagerTab() {
        if let existing = tabs.first(where: { $0.kind == .bookmarksManager }) {
            selectTab(existing.id)
            return
        }
        let tab = BrowserTab(kind: .bookmarksManager, title: "书签管理")
        tabs.append(tab)
        selectTab(tab.id)
    }

    func openGardeningHubTab(focusingTopicID: UUID? = nil) {
        if let topicID = focusingTopicID {
            focusedTopicClusterID = topicID
            focusedTopicClusterNonce &+= 1
        }
        if let existing = tabs.first(where: { $0.kind == .gardeningHub }) {
            selectTab(existing.id)
            return
        }
        let tab = BrowserTab(kind: .gardeningHub, title: "AI 整理")
        tabs.append(tab)
        selectTab(tab.id)
    }

    // MARK: - 原位打开外部 Markdown 文件（不复制进 Vault，直接读写原路径）

    func openExternalMarkdownFileWithPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = "原位打开"
        panel.message = "直接原位打开本地 Markdown 文件编辑并保存回原路径（不会复制进 Vault）"
        if panel.runModal() == .OK {
            for url in panel.urls {
                openExternalMarkdownFile(at: url)
            }
        }
    }

    func openExternalMarkdownFile(at url: URL) {
        let standardized = url.standardizedFileURL
        guard standardized.isFileURL else { return }
        let path = standardized.path
        do {
            let content = try String(contentsOf: standardized, encoding: .utf8)
            externalFileContents[path] = content
            if let existing = tabs.first(where: { $0.kind == .externalFile(path) }) {
                selectTab(existing.id)
                return
            }
            let title = standardized.lastPathComponent
            let tab = BrowserTab(kind: .externalFile(path), title: title)
            tabs.append(tab)
            selectTab(tab.id)
        } catch {
            lastErrorMessage = "无法打开外部文件「\(standardized.lastPathComponent)」：\(error.localizedDescription)"
        }
    }

    @discardableResult
    func saveExternalFile(path: String, content: String, isAutoSave: Bool = false) -> Bool {
        let url = URL(fileURLWithPath: path)
        do {
            try content.write(to: url, atomically: true, encoding: .utf8)
            externalFileContents[path] = content
            if dirtyExternalDrafts[path] == content {
                dirtyExternalDrafts.removeValue(forKey: path)
            }
            if !isAutoSave {
                showToast("已保存到原文件：\(url.lastPathComponent)")
            }
            return true
        } catch {
            dirtyExternalDrafts[path] = content
            lastErrorMessage = "保存外部文件失败：\(error.localizedDescription)"
            return false
        }
    }

    func noteExternalDraft(path: String, content: String) {
        if externalFileContents[path] == content {
            dirtyExternalDrafts.removeValue(forKey: path)
        } else {
            dirtyExternalDrafts[path] = content
        }
    }

    func pendingExternalDraft(path: String) -> String? {
        dirtyExternalDrafts[path]
    }

    func noteAnchorDraft(anchorID: UUID, content: String) {
        if anchorContents[anchorID] == content {
            dirtyAnchorDrafts.removeValue(forKey: anchorID)
        } else {
            dirtyAnchorDrafts[anchorID] = content
        }
    }

    func pendingAnchorDraft(anchorID: UUID) -> String? {
        dirtyAnchorDrafts[anchorID]
    }

    /// 退出前调用：等笔记和外部文件写完，再结束进程。
    func flushAllDirtyDocuments() async {
        flushDraftsAndTabsImmediately()
        let anchors = dirtyAnchorDrafts
        for (id, content) in anchors {
            _ = await saveAnchorEdit(anchorID: id, newContent: content, isAutoSave: true)
        }
        let files = dirtyExternalDrafts
        for (path, content) in files {
            _ = saveExternalFile(path: path, content: content, isAutoSave: true)
        }
    }

    func reloadExternalFile(path: String) {
        let url = URL(fileURLWithPath: path)
        do {
            let content = try String(contentsOf: url, encoding: .utf8)
            externalFileContents[path] = content
            dirtyExternalDrafts.removeValue(forKey: path)
            showToast("已从磁盘重新加载 \(url.lastPathComponent)")
        } catch {
            lastErrorMessage = "重新加载失败：\(error.localizedDescription)"
        }
    }

    func revealExternalFileInFinder(path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    func closeTab(_ id: UUID) {
        guard tabs.count > 1, let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        let removedTab = tabs.remove(at: idx)
        let removedDraft = draftsByTabID.removeValue(forKey: id)
        recentlyClosedTabs.append((tab: removedTab, draft: removedDraft))
        if recentlyClosedTabs.count > 10 {
            recentlyClosedTabs.removeFirst(recentlyClosedTabs.count - 10)
        }
        referencedTabIDs.remove(id)
        scheduleDraftAutoSave()
        if activeTabID == id {
            let nextIdx = max(0, idx - 1)
            selectTab(tabs[nextIdx].id, recordHistory: false)
        } else {
            persistWorkspaceTabs()
        }
    }

    var canReopenClosedTab: Bool {
        !recentlyClosedTabs.isEmpty
    }

    func reopenLastClosedTab() {
        guard let last = recentlyClosedTabs.popLast() else { return }
        if let existing = tabs.first(where: { $0.kind == last.tab.kind && last.tab.kind != .write }) {
            selectTab(existing.id)
            return
        }
        tabs.append(last.tab)
        if let draft = last.draft, !draft.isEmpty {
            draftsByTabID[last.tab.id] = draft
            scheduleDraftAutoSave()
        }
        selectTab(last.tab.id)
    }

    func closeOtherTabs(keeping id: UUID) {
        guard tabs.count > 1, let target = tabs.first(where: { $0.id == id }) else { return }
        for tab in tabs where tab.id != id {
            let draft = draftsByTabID.removeValue(forKey: tab.id)
            recentlyClosedTabs.append((tab: tab, draft: draft))
            referencedTabIDs.remove(tab.id)
        }
        if recentlyClosedTabs.count > 10 {
            recentlyClosedTabs.removeFirst(recentlyClosedTabs.count - 10)
        }
        tabs = [target]
        scheduleDraftAutoSave()
        selectTab(target.id, recordHistory: false)
    }

    /// Chrome 级 `⌘1`–`⌘9` 快捷切标签（`⌘9` 固定切至最后一个标签）
    func selectTabAtShortcutIndex(_ oneBasedIndex: Int) {
        guard !tabs.isEmpty else { return }
        if oneBasedIndex == 9 {
            if let last = tabs.last { selectTab(last.id) }
            return
        }
        let idx = oneBasedIndex - 1
        if tabs.indices.contains(idx) {
            selectTab(tabs[idx].id)
        }
    }

    func goBack() {
        guard canGoBack else { return }
        historyCursor -= 1
        let target = tabHistory[historyCursor]
        if tabs.contains(where: { $0.id == target }) {
            selectTab(target, recordHistory: false)
        }
    }

    func goForward() {
        guard canGoForward else { return }
        historyCursor += 1
        let target = tabHistory[historyCursor]
        if tabs.contains(where: { $0.id == target }) {
            selectTab(target, recordHistory: false)
        }
    }

    // MARK: - 书签分组与书签收藏完整管理

    func triggerBookmarkPopover() {
        if canBookmarkCurrentTab {
            showBookmarkPopover.toggle()
        } else {
            showToast("写点内容或打开一篇笔记 / AI 视图后再按 ⌘D 收藏")
        }
    }

    @discardableResult
    func createBookmarkFolder(name: String, parentID: UUID? = nil) async -> BookmarkFolder? {
        guard let bookmarkStore else { return nil }
        do {
            let (folder, snapshot) = try await bookmarkStore.createFolder(name: name, parentID: parentID)
            bookmarkFolders = snapshot.folders
            bookmarkEntries = snapshot.entries
            if let parentID {
                let parentName = bookmarkFolders.first { $0.id == parentID }?.name ?? "父分组"
                showToast("已在「\(parentName)」下新建子分组「\(folder.name)」")
            } else {
                showToast("已新建书签分组「\(folder.name)」")
            }
            return folder
        } catch {
            lastErrorMessage = "新建书签分组失败：\(error.localizedDescription)"
            return nil
        }
    }

    func moveBookmarkFolder(id: UUID, toParentID parentID: UUID?) async {
        guard let bookmarkStore else { return }
        guard canMoveBookmarkFolder(id, toParent: parentID) else {
            showToast("不能将分组拖入自身或其子分组内")
            return
        }
        let folderName = bookmarkFolders.first { $0.id == id }?.name ?? "分组"
        do {
            let snapshot = try await bookmarkStore.moveFolder(id: id, toParentID: parentID)
            bookmarkFolders = snapshot.folders
            bookmarkEntries = snapshot.entries
            let destLabel = parentID.map { folderPathLabel(for: $0) } ?? "书签栏顶层"
            showToast("已将「\(folderName)」移至「\(destLabel)」")
        } catch {
            lastErrorMessage = "移动分组失败：\(error.localizedDescription)"
        }
    }

    func reorderBookmarkFolder(id: UUID, beforeFolderID targetID: UUID) async {
        guard let bookmarkStore, id != targetID else { return }
        if let targetParent = bookmarkFolders.first(where: { $0.id == targetID })?.parentID,
           !canMoveBookmarkFolder(id, toParent: targetParent) {
            showToast("不能将分组移入自身或其子分组内")
            return
        }
        do {
            let snapshot = try await bookmarkStore.reorderFolder(id: id, beforeFolderID: targetID)
            bookmarkFolders = snapshot.folders
            bookmarkEntries = snapshot.entries
        } catch {
            lastErrorMessage = "调整分组顺序失败：\(error.localizedDescription)"
        }
    }

    func reorderBookmarkEntry(id: UUID, beforeEntryID targetID: UUID) async {
        guard let bookmarkStore, id != targetID else { return }
        do {
            let snapshot = try await bookmarkStore.reorderEntry(id: id, beforeEntryID: targetID)
            bookmarkFolders = snapshot.folders
            bookmarkEntries = snapshot.entries
        } catch {
            lastErrorMessage = "调整书签顺序失败：\(error.localizedDescription)"
        }
    }

    /// 统一处理拖拽落入某个分组（或 `nil` = 书签栏顶层）
    @discardableResult
    func handleBookmarkDrop(payload raw: String, ontoFolderID targetFolderID: UUID?) -> Bool {
        guard let item = BookmarkDragPayload(rawValue: raw) else { return false }
        switch item {
        case .entry(let entryID):
            Task { await moveBookmarkEntry(entryID, toFolderID: targetFolderID) }
            return true
        case .folder(let folderID):
            if folderID == targetFolderID { return false }
            guard canMoveBookmarkFolder(folderID, toParent: targetFolderID) else {
                showToast("不能将分组拖入自身或其子分组内")
                return false
            }
            Task { await moveBookmarkFolder(id: folderID, toParentID: targetFolderID) }
            return true
        }
    }

    /// 统一处理拖拽到某个分组前的排序槽位
    @discardableResult
    func handleBookmarkDrop(payload raw: String, beforeFolderID targetID: UUID) -> Bool {
        guard let item = BookmarkDragPayload(rawValue: raw) else { return false }
        switch item {
        case .folder(let folderID):
            guard folderID != targetID else { return false }
            Task { await reorderBookmarkFolder(id: folderID, beforeFolderID: targetID) }
            return true
        case .entry(let entryID):
            let parentID = bookmarkFolders.first { $0.id == targetID }?.parentID
            Task { await moveBookmarkEntry(entryID, toFolderID: parentID) }
            return true
        }
    }

    /// 统一处理拖拽到某条书签前的排序槽位
    @discardableResult
    func handleBookmarkDrop(payload raw: String, beforeEntryID targetID: UUID) -> Bool {
        guard let item = BookmarkDragPayload(rawValue: raw) else { return false }
        switch item {
        case .entry(let entryID):
            guard entryID != targetID else { return false }
            Task { await reorderBookmarkEntry(id: entryID, beforeEntryID: targetID) }
            return true
        case .folder(let folderID):
            let destFolderID = bookmarkEntries.first { $0.id == targetID }?.folderID
            guard canMoveBookmarkFolder(folderID, toParent: destFolderID) else { return false }
            Task { await moveBookmarkFolder(id: folderID, toParentID: destFolderID) }
            return true
        }
    }

    func renameBookmarkFolder(id: UUID, newName: String) async {
        guard let bookmarkStore else { return }
        do {
            let snapshot = try await bookmarkStore.renameFolder(id: id, newName: newName)
            bookmarkFolders = snapshot.folders
            bookmarkEntries = snapshot.entries
            showToast("已重命名书签分组")
        } catch {
            lastErrorMessage = "重命名分组失败：\(error.localizedDescription)"
        }
    }

    func deleteBookmarkFolder(id: UUID, keepEntriesAtTopLevel: Bool = true) async {
        guard let bookmarkStore else { return }
        do {
            let snapshot = try await bookmarkStore.deleteFolder(id: id, keepEntriesAtTopLevel: keepEntriesAtTopLevel)
            bookmarkFolders = snapshot.folders
            bookmarkEntries = snapshot.entries
            showToast("已删除书签分组（原文档不受影响）")
        } catch {
            lastErrorMessage = "删除分组失败：\(error.localizedDescription)"
        }
    }

    func reorderBookmarkFolder(id: UUID, offset: Int) async {
        guard let bookmarkStore else { return }
        do {
            let snapshot = try await bookmarkStore.reorderFolder(id: id, offset: offset)
            bookmarkFolders = snapshot.folders
            bookmarkEntries = snapshot.entries
        } catch {
            lastErrorMessage = "调整分组顺序失败：\(error.localizedDescription)"
        }
    }

    func upsertBookmark(title: String, target: BookmarkEntry.Target, folderID: UUID?) async {
        guard let bookmarkStore else { return }
        do {
            let snapshot = try await bookmarkStore.upsertEntry(title: title, target: target, folderID: folderID)
            bookmarkFolders = snapshot.folders
            bookmarkEntries = snapshot.entries
        } catch {
            lastErrorMessage = "保存书签失败：\(error.localizedDescription)"
        }
    }

    /// Chrome 风格收藏当前页到书签栏或指定书签分组（若是未保存的写作草稿，自动固化为锁定锚点再收藏）
    func bookmarkCurrentPage(title: String, folderID: UUID?) async {
        let finalTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? suggestedBookmarkTitleForCurrentTab
            : title.trimmingCharacters(in: .whitespacesAndNewlines)

        let folderLabel = folderID.map { folderPathLabel(for: $0) } ?? "书签栏顶层"

        switch activeTab?.kind {
        case .anchor(let id):
            await upsertBookmark(title: finalTitle, target: .anchor(id), folderID: folderID)
            showToast("已收藏到「\(folderLabel)」")

        case .dynamicView(let id):
            await upsertBookmark(title: finalTitle, target: .dynamicView(id), folderID: folderID)
            showToast("已收藏动态视图到「\(folderLabel)」")

        case .write:
            let content = currentWritingDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !content.isEmpty, let anchorStore else { return }
            let markdown = content.hasPrefix("# ") ? content : "# \(finalTitle)\n\n\(content)"
            do {
                let doc = try await anchorStore.createAnchor(title: finalTitle, markdown: markdown, isLocked: true)
                anchors = try await anchorStore.listAnchors()
                anchorContents[doc.id] = markdown
                updateDraft("", forTab: activeTabID)
                await upsertBookmark(title: finalTitle, target: .anchor(doc.id), folderID: folderID)
                openAnchorTab(doc)
                showToast("已存为受保护笔记并收藏到「\(folderLabel)」")
            } catch {
                lastErrorMessage = "收藏失败：\(error.localizedDescription)"
            }

        default:
            break
        }
    }

    func removeBookmarkEntry(_ id: UUID) async {
        guard let bookmarkStore else { return }
        do {
            let snapshot = try await bookmarkStore.removeEntry(id: id)
            bookmarkFolders = snapshot.folders
            bookmarkEntries = snapshot.entries
            showToast("已移出书签")
        } catch {
            lastErrorMessage = "移出书签失败：\(error.localizedDescription)"
        }
    }

    func moveBookmarkEntry(_ id: UUID, toFolderID folderID: UUID?) async {
        guard let bookmarkStore else { return }
        do {
            let snapshot = try await bookmarkStore.moveEntry(id: id, toFolderID: folderID)
            bookmarkFolders = snapshot.folders
            bookmarkEntries = snapshot.entries
            let label = folderID.map { folderPathLabel(for: $0) } ?? "书签栏顶层"
            showToast("已移动到「\(label)」")
        } catch {
            lastErrorMessage = "移动书签失败：\(error.localizedDescription)"
        }
    }

    func renameBookmarkEntry(_ id: UUID, newTitle: String, silent: Bool = false) async {
        guard let bookmarkStore else { return }
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if bookmarkEntries.first(where: { $0.id == id })?.title == trimmed { return }
        do {
            let snapshot = try await bookmarkStore.renameEntry(id: id, newTitle: newTitle)
            bookmarkFolders = snapshot.folders
            bookmarkEntries = snapshot.entries
            if !silent { showToast("已更新书签名称") }
        } catch {
            lastErrorMessage = "重命名书签失败：\(error.localizedDescription)"
        }
    }

    func openBookmarkEntry(_ entry: BookmarkEntry) {
        switch entry.target {
        case .anchor(let id):
            if let anchor = anchors.first(where: { $0.id == id }) {
                openAnchorTab(anchor)
            }
        case .dynamicView(let id):
            if let view = savedViews.first(where: { $0.id == id }) {
                openDynamicViewTab(view)
            }
        }
    }

    func revealAnchorInFinder(_ anchorID: UUID) {
        guard let doc = anchors.first(where: { $0.id == anchorID }) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: doc.filePath)])
    }

    // MARK: - 悬浮命令栏 (⌘K)

    func toggleCommandPalette() {
        showCommandPalette.toggle()
        if showCommandPalette {
            commandPaletteQuery = ""
            commandPaletteHits = []
        }
    }

    func updateCommandPaletteQuery(_ query: String) async {
        commandPaletteQuery = query
        commandPaletteSearchTask?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let ingestion else {
            commandPaletteHits = []
            return
        }
        let embedder = routerConfig.makeEmbeddingProvider()
        let embeddingModelKey = routerConfig.activeEmbeddingModelKey
        commandPaletteSearchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, let self else { return }
            let hits = (try? await ingestion.hybridSearch(
                query: trimmed,
                embeddingProvider: embedder,
                embeddingModelKey: embeddingModelKey,
                limit: 8
            )) ?? []
            guard !Task.isCancelled else { return }
            let currentTrimmed = self.commandPaletteQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            if currentTrimmed == trimmed {
                self.commandPaletteHits = hits
            }
        }
    }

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
    func promoteRawEntryToAnchor(_ entry: RawEntry) async {
        if let existing = linkedAnchor(forRawEntry: entry) {
            openAnchorTab(existing)
            showToast("已打开关联笔记「\(existing.title)」")
            return
        }
        let content = entry.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { return }
        let firstLine = content
            .components(separatedBy: .newlines)
            .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }?
            .replacingOccurrences(of: "#", with: "")
            .trimmingCharacters(in: .whitespaces) ?? "随记笔记"
        let title = String(firstLine.prefix(32))
        let markdown = content.hasPrefix("# ") ? content : "# \(title)\n\n\(content)"
        await createNewAnchorDocument(title: title, content: markdown, sourceRawEntryID: entry.id)
        showToast("已转为受保护笔记（原随记仍永久保留）")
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

    func compileIntentInNewTab(query: String, layoutHint: LayoutHint? = nil) async {
        let finalQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !finalQuery.isEmpty, let viewCompiler else { return }

        let hint = layoutHint ?? selectedLayoutHint
        selectedLayoutHint = hint
        isCompilingView = true
        usedOfflineFallback = false

        let placeholder = ViewIntent(query: finalQuery, layoutHint: hint, generatedMarkdown: "")
        savedViews.insert(placeholder, at: 0)
        let newTab = BrowserTab(kind: .dynamicView(placeholder.id), title: finalQuery)
        tabs.append(newTab)
        selectTab(newTab.id)

        let provider = routerConfig.makeLLMProvider(for: routerConfig.reasoningRoute)
        let embedder = routerConfig.makeEmbeddingProvider()

        do {
            let compiled = try await viewCompiler.compileView(
                id: placeholder.id,
                query: finalQuery,
                layoutHint: hint,
                provider: provider,
                model: routerConfig.reasoningRoute.model,
                embeddingProvider: embedder,
                embeddingModelKey: routerConfig.activeEmbeddingModelKey
            ) { [weak self] update in
                await MainActor.run {
                    guard let self else { return }
                    self.usedOfflineFallback = update.usedFallback
                    self.viewRecalledEntries[placeholder.id] = update.recalledEntries
                    if let idx = self.savedViews.firstIndex(where: { $0.id == placeholder.id }) {
                        self.savedViews[idx].generatedMarkdown = update.partialMarkdown
                        self.savedViews[idx].citedRawIDs = update.recalledEntries.map(\.id)
                    }
                }
            }

            if let idx = savedViews.firstIndex(where: { $0.id == placeholder.id }) {
                savedViews[idx] = compiled
            }
        } catch {
            lastErrorMessage = "编译视图失败：\(error.localizedDescription)"
        }

        isCompilingView = false
    }

    func recompileActiveView(layoutHint: LayoutHint? = nil) async {
        guard let view = activeDynamicView, let viewCompiler else { return }
        let hint = layoutHint ?? view.layoutHint
        selectedLayoutHint = hint
        isCompilingView = true
        let provider = routerConfig.makeLLMProvider(for: routerConfig.reasoningRoute)
        let embedder = routerConfig.makeEmbeddingProvider()

        do {
            let compiled = try await viewCompiler.compileView(
                id: view.id,
                query: view.query,
                layoutHint: hint,
                provider: provider,
                model: routerConfig.reasoningRoute.model,
                embeddingProvider: embedder,
                embeddingModelKey: routerConfig.activeEmbeddingModelKey
            ) { [weak self] update in
                await MainActor.run {
                    guard let self else { return }
                    self.usedOfflineFallback = update.usedFallback
                    self.viewRecalledEntries[view.id] = update.recalledEntries
                    if let idx = self.savedViews.firstIndex(where: { $0.id == view.id }) {
                        self.savedViews[idx].layoutHint = hint
                        self.savedViews[idx].generatedMarkdown = update.partialMarkdown
                        self.savedViews[idx].citedRawIDs = update.recalledEntries.map(\.id)
                    }
                }
            }
            if let idx = savedViews.firstIndex(where: { $0.id == view.id }) {
                savedViews[idx] = compiled
            }
        } catch {
            lastErrorMessage = "重新编译失败：\(error.localizedDescription)"
        }

        isCompilingView = false
    }

    func pinActiveViewAsAnchor() async {
        guard let view = activeDynamicView, let anchorStore else { return }
        do {
            let doc = try await anchorStore.createAnchor(
                title: view.query,
                markdown: view.generatedMarkdown,
                isLocked: true
            )
            anchors = try await anchorStore.listAnchors()
            anchorContents[doc.id] = view.generatedMarkdown
            openAnchorTab(doc)
            showToast("已存为受保护笔记（按 ⌘D 可收藏到书签分组）")
        } catch {
            lastErrorMessage = "固化锚点失败：\(error.localizedDescription)"
        }
    }

    // MARK: - 右侧「Harness AI」统一 Agentic 入口（15 项受安全阀约束的应用操作工具）

    func submitSidePanelMessage() {
        guard !isSidePanelBusy else { return }
        let trimmed = sidePanelInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        lastSidePanelPrompt = trimmed
        sidePanelRequestTask?.cancel()
        sidePanelRequestTask = Task { [weak self] in
            await self?.sendSidePanelMessage()
        }
    }

    func stopSidePanelGeneration() {
        guard isSidePanelBusy || sidePanelRequestTask != nil else { return }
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
        guard !isSidePanelBusy else { return }
        let fallbackUserText = sidePanelMessages.last(where: { $0.sender == .user })?.text
            .components(separatedBy: "\n（引用：").first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let target = !lastSidePanelPrompt.isEmpty ? lastSidePanelPrompt : fallbackUserText
        guard !target.isEmpty else { return }
        if let last = sidePanelMessages.last, last.sender == .assistant {
            sidePanelMessages.removeLast()
        }
        if let last = sidePanelMessages.last, last.sender == .user {
            sidePanelMessages.removeLast()
        }
        sidePanelInput = target
        submitSidePanelMessage()
    }

    func sendSidePanelMessage() async {
        guard !isSidePanelBusy else { return }
        let prompt = sidePanelInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        lastSidePanelPrompt = prompt
        sidePanelInput = ""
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
        sidePanelMessages.append(AISidePanelMessage(sender: .user, text: displayText))

        isSidePanelBusy = true
        defer { isSidePanelBusy = false }

        let provider = routerConfig.makeLLMProvider(for: routerConfig.reasoningRoute)
        let embedder = routerConfig.makeEmbeddingProvider()

        // 1. 语义 + 关键词混合召回相关历史随记作为背景上下文
        var recalled: [RawEntry] = []
        if let ingestion {
            let hits = (try? await ingestion.hybridSearch(
                query: prompt,
                embeddingProvider: embedder,
                embeddingModelKey: routerConfig.activeEmbeddingModelKey,
                limit: 6
            )) ?? []
            recalled = hits.map(\.entry)
        }
        if recalled.isEmpty {
            recalled = Array(entries.prefix(5))
        }
        sidePanelCitedEntries = recalled

        // 2. 构建实时工作区快照（严格遵循「是否共享当前页」与 `@` 显式引用）
        let snapshot = buildWorkspaceSnapshot()

        let historyMessages: [LLMMessage] = sidePanelMessages.dropLast().compactMap { m in
            switch m.sender {
            case .user: return LLMMessage(role: .user, content: m.text)
            case .assistant:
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
                citedEntries: recalled
            )
        )

        let engine = AgentHarnessEngine(maxSteps: 5)
        do {
            let result = try await engine.runTurn(
                userPrompt: prompt,
                workspaceSnapshot: snapshot,
                recalledEntries: recalled,
                conversationHistory: historyMessages,
                provider: provider,
                model: routerConfig.reasoningRoute.model,
                allowTools: aiAgentMode == .auto,
                executeTool: { [weak self] call in
                    guard let self else {
                        return AgentToolExecutionResult(toolName: call.name, ok: false, summary: "应用上下文不可用", output: "")
                    }
                    return await self.executeHarnessTool(call)
                },
                onToolExecuted: { [weak self] trace in
                    await MainActor.run {
                        guard let self,
                              let idx = self.sidePanelMessages.firstIndex(where: { $0.id == assistantMsgID }) else { return }
                        self.sidePanelMessages[idx].toolTraces.append(trace)
                    }
                },
                onStreamingAnswerDelta: { [weak self] delta in
                    await MainActor.run {
                        guard let self,
                              let idx = self.sidePanelMessages.firstIndex(where: { $0.id == assistantMsgID }) else { return }
                        self.sidePanelMessages[idx].text.append(delta)
                    }
                }
            )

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
            if let idx = sidePanelMessages.firstIndex(where: { $0.id == assistantMsgID }),
               sidePanelMessages[idx].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                sidePanelMessages[idx].text = "（已停止生成）"
            }
            persistCurrentChatSession()
        } catch {
            if let idx = sidePanelMessages.firstIndex(where: { $0.id == assistantMsgID }) {
                sidePanelMessages[idx].text = "执行失败：\(error.localizedDescription)"
            }
            persistCurrentChatSession()
        }
        sidePanelRequestTask = nil
    }

    // MARK: - 会话历史管理、@ 跨文档提及与 Agent 操作视觉高亮

    func startNewChatSession() {
        stopSidePanelGeneration()
        persistCurrentChatSession()
        activeChatSessionID = UUID()
        sidePanelMessages = []
        attachedMentions = []
        referencedTabIDs = []
        shareActiveTabContext = true
    }

    func selectChatSession(_ sessionID: UUID) {
        stopSidePanelGeneration()
        persistCurrentChatSession()
        guard let target = chatSessions.first(where: { $0.id == sessionID }) else { return }
        activeChatSessionID = target.id
        sidePanelMessages = target.messages
        attachedMentions = []
        sidePanelSection = .chat
    }

    func deleteChatSession(_ sessionID: UUID) {
        chatSessions.removeAll { $0.id == sessionID }
        if activeChatSessionID == sessionID {
            activeChatSessionID = UUID()
            sidePanelMessages = []
        }
        saveChatSessionsToDisk()
    }

    func clearCurrentChatSession() {
        sidePanelMessages = []
        chatSessions.removeAll { $0.id == activeChatSessionID }
        saveChatSessionsToDisk()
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

    private func loadChatSessions() {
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

    private func buildWorkspaceSnapshot() -> HarnessWorkspaceSnapshot {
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

        var refContexts: [(title: String, content: String)] = tabs
            .filter { referencedTabIDs.contains($0.id) && $0.id != activeTabID }
            .compactMap { tab in
                switch tab.kind {
                case .anchor(let id):
                    return (tab.title, anchorContents[id] ?? "")
                case .dynamicView(let id):
                    return (tab.title, savedViews.first { $0.id == id }?.generatedMarkdown ?? "")
                case .write:
                    return (tab.title, draftsByTabID[tab.id] ?? "")
                default:
                    return nil
                }
            }

        // 解析用户通过 `@` 或 `+` 显式引用的多标签页 / 笔记 / 书签分组 / 随记
        for mention in attachedMentions {
            switch mention {
            case .openTab(let id, let title):
                if let tab = tabs.first(where: { $0.id == id }) {
                    switch tab.kind {
                    case .anchor(let aid):
                        refContexts.append((title, anchorContents[aid] ?? ""))
                    case .dynamicView(let vid):
                        refContexts.append((title, savedViews.first { $0.id == vid }?.generatedMarkdown ?? ""))
                    case .write:
                        refContexts.append((title, draftsByTabID[tab.id] ?? ""))
                    default:
                        break
                    }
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

        var policyParts: [String] = []
        if !policy.styleRules.isEmpty {
            policyParts.append("写作风格：" + policy.styleRules.joined(separator: "；"))
        }
        if !policy.clusteringRules.isEmpty {
            policyParts.append("归类偏好：" + policy.clusteringRules.joined(separator: "；"))
        }

        let effectiveActiveDesc = shareActiveTabContext
            ? activeDesc
            : "（用户已手动暂停共享当前页上下文，请勿假设正在编辑当前页，仅依据对话与 @ 显式引用回答）"

        return HarnessWorkspaceSnapshot(
            activeTabDescription: effectiveActiveDesc,
            activeAnchorTitle: shareActiveTabContext ? activeAnchorTitle : nil,
            activeAnchorContentPreview: shareActiveTabContext ? activeAnchorPreview : nil,
            activeDynamicViewQuery: shareActiveTabContext ? activeViewQuery : nil,
            currentDraftPreview: (shareActiveTabContext && activeTab?.kind == .write) ? currentWritingDraft : "",
            openTabs: tabSummaries,
            anchors: anchorSummaries,
            recentEntries: rawSummaries,
            bookmarkFolders: bookmarkFolders.map(\.name),
            referencedContexts: refContexts,
            policySummary: policyParts.joined(separator: "\n")
        )
    }

    // MARK: - 15 项受安全边界约束的 App Harness 工具执行器

    func executeHarnessTool(_ call: AgentToolCall) async -> AgentToolExecutionResult {
        let result = await performHarnessTool(call)
        let visualTools: Set<String> = [
            "open_anchor", "open_raw_entry", "create_anchor_note",
            "propose_anchor_edit", "update_current_draft",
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
                await promoteRawEntryToAnchor(entry)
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
            let embedder = routerConfig.makeEmbeddingProvider()
            let hits = (try? await ingestion.hybridSearch(
                query: query,
                embeddingProvider: embedder,
                embeddingModelKey: routerConfig.activeEmbeddingModelKey,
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
            await capture(content: content, source: .quickCapture)
            return AgentToolExecutionResult(
                toolName: call.name,
                ok: true,
                summary: "已写入随记（\(content.count) 字）",
                output: "已追加至不可变随记并完成语义索引。"
            )

        case "create_anchor_note":
            let title = call.string("title") ?? "新笔记"
            let rawContent = call.string("content") ?? ""
            let folderName = call.string("folder")
            let markdown = rawContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "# \(title)\n\n"
                : (rawContent.hasPrefix("# ") ? rawContent : "# \(title)\n\n\(rawContent)")
            await createNewAnchorDocument(title: title, content: markdown)
            if let folderName, !folderName.isEmpty,
               let created = anchors.first(where: { $0.title == title }) {
                let folderID = await ensureBookmarkFolderID(named: folderName)
                await upsertBookmark(title: created.title, target: .anchor(created.id), folderID: folderID)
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
            guard !instruction.isEmpty, let viewCompiler else {
                return AgentToolExecutionResult(toolName: call.name, ok: false, summary: "缺少修改要求", output: "")
            }
            let targetAnchor: AnchorDocument?
            if titleQuery.isEmpty {
                targetAnchor = activeAnchor ?? anchors.first
            } else {
                targetAnchor = anchors.first { $0.title.caseInsensitiveCompare(titleQuery) == .orderedSame }
                    ?? anchors.first { $0.title.localizedCaseInsensitiveContains(titleQuery) }
            }
            guard let anchor = targetAnchor else {
                return AgentToolExecutionResult(toolName: call.name, ok: false, summary: "未找到目标受保护笔记", output: "")
            }
            let currentMarkdown = anchorContents[anchor.id] ?? ""
            let provider = routerConfig.makeLLMProvider(for: routerConfig.reasoningRoute)
            let embedder = routerConfig.makeEmbeddingProvider()
            do {
                let proposal = try await viewCompiler.proposeAnchorInlineEdit(
                    anchor: anchor,
                    currentMarkdown: currentMarkdown,
                    instruction: instruction,
                    provider: provider,
                    model: routerConfig.reasoningRoute.model,
                    embeddingProvider: embedder,
                    embeddingModelKey: routerConfig.activeEmbeddingModelKey
                )
                if let anchorStore {
                    proposals = try await anchorStore.listProposals()
                }
                openAnchorTab(anchor)
                showToast("已为「\(anchor.title)」生成 \(proposal.pendingHunkCount) 处修改建议")
                return AgentToolExecutionResult(
                    toolName: call.name,
                    ok: true,
                    summary: "已向「\(anchor.title)」提交 \(proposal.pendingHunkCount) 处行内修改建议（待审批）",
                    output: "已遵守安全阀：未直接覆写原文，已打开审阅视图供用户逐条接受/编辑/拒绝。"
                )
            } catch {
                return AgentToolExecutionResult(toolName: call.name, ok: false, summary: "生成修改建议失败", output: error.localizedDescription)
            }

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
            let name = call.string("name") ?? ""
            guard !name.isEmpty else {
                return AgentToolExecutionResult(toolName: call.name, ok: false, summary: "分组名称为空", output: "")
            }
            let parentName = call.string("parent")
            let parentID: UUID?
            if let parentName, !parentName.isEmpty {
                parentID = bookmarkFolders.first(where: { $0.name.caseInsensitiveCompare(parentName) == .orderedSame })?.id
            } else {
                parentID = nil
            }
            _ = await createBookmarkFolder(name: name, parentID: parentID)
            let location = parentName?.isEmpty == false ? "「\(parentName!)」下的子分组「\(name)」" : "书签分组「\(name)」"
            return AgentToolExecutionResult(
                toolName: call.name,
                ok: true,
                summary: "已创建\(location)",
                output: "书签栏已新增\(location)。"
            )

        case "bookmark_document":
            let docTitle = call.string("title") ?? ""
            let folderName = call.string("folder")
            let folderID: UUID?
            if let folderName, !folderName.isEmpty {
                folderID = await ensureBookmarkFolderID(named: folderName)
            } else {
                folderID = nil
            }
            let folderLabel = folderName?.isEmpty == false ? folderName! : "书签栏顶层"

            if !docTitle.isEmpty,
               let doc = anchors.first(where: { $0.title.localizedCaseInsensitiveContains(docTitle) }) {
                await upsertBookmark(title: doc.title, target: .anchor(doc.id), folderID: folderID)
                showToast("已收藏「\(doc.title)」到「\(folderLabel)」")
                return AgentToolExecutionResult(
                    toolName: call.name,
                    ok: true,
                    summary: "已将「\(doc.title)」收藏到「\(folderLabel)」",
                    output: "书签已保存。"
                )
            }
            if canBookmarkCurrentTab {
                await bookmarkCurrentPage(title: suggestedBookmarkTitleForCurrentTab, folderID: folderID)
                return AgentToolExecutionResult(
                    toolName: call.name,
                    ok: true,
                    summary: "已将当前页收藏到「\(folderLabel)」",
                    output: "书签已保存。"
                )
            }
            return AgentToolExecutionResult(
                toolName: call.name,
                ok: false,
                summary: "未找到可收藏的目标文档",
                output: "请先打开或指定一篇笔记。"
            )

        case "compile_ai_view":
            let query = call.string("query") ?? ""
            guard !query.isEmpty else {
                return AgentToolExecutionResult(toolName: call.name, ok: false, summary: "视图主题为空", output: "")
            }
            let layoutRaw = call.string("layout") ?? "outline"
            let hint = LayoutHint(rawValue: layoutRaw) ?? .outline
            await compileIntentInNewTab(query: query, layoutHint: hint)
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
            let recalled = viewRecalledEntries[viewID] ?? Array(entries.prefix(8))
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
                        guard let self,
                              let idx = self.savedViews.firstIndex(where: { $0.id == viewID }) else { return }
                        self.savedViews[idx].generatedMarkdown = update.partialMarkdown
                    }
                }
                if let idx = savedViews.firstIndex(where: { $0.id == viewID }) {
                    savedViews[idx].generatedMarkdown = updated.generatedMarkdown
                    savedViews[idx].updatedAt = Date()
                }
                steeringHistory.insert(diff, at: 0)
                return AgentToolExecutionResult(
                    toolName: call.name,
                    ok: true,
                    summary: "已按要求重新调整视图「\(existing.query)」",
                    output: "左侧视图已更新，并记录本次调整偏好。"
                )
            } catch {
                return AgentToolExecutionResult(toolName: call.name, ok: false, summary: "调整视图失败", output: error.localizedDescription)
            }

        case "run_ai_gardening":
            await runGardeningNow(trigger: "agent_harness", silent: false)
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

    // MARK: - FSEvents 外部文件热监听（兼容 VS Code / Obsidian / 终端编辑）

    private func startFileWatcher(layout: VaultLayout) {
        fileWatcher?.stop()
        let watcher = VaultFileWatcher(layout: layout) { [weak self] event in
            Task { @MainActor [weak self] in
                guard let self else { return }
                // 忽略刚刚由本 App 自己触发的落盘事件
                if Date().timeIntervalSince(self.lastInternalWriteAt) < 1.2 {
                    return
                }
                await self.handleExternalVaultChange(event)
            }
        }
        watcher.start()
        self.fileWatcher = watcher
    }

    private func handleExternalVaultChange(_ event: VaultFileWatcher.ChangeEvent) async {
        var reloadedAny = false
        if event.touchedAnchors, let anchorStore {
            if let list = try? await anchorStore.listAnchors() {
                anchors = list
                for doc in list {
                    if let diskText = try? await anchorStore.readContent(of: doc),
                       anchorContents[doc.id] != diskText {
                        anchorContents[doc.id] = diskText
                        reloadedAny = true
                    }
                }
            }
        }
        if event.touchedPolicy {
            if let policyStore, let latestPolicy = try? await policyStore.loadPolicy(), latestPolicy != policy {
                policy = latestPolicy
                reloadedAny = true
            }
            await syncBookmarksFromStore()
        }
        if reloadedAny {
            showToast("检测到外部编辑器改动，已自动热重载")
        }
    }

    // MARK: - Markdown 批量导入与导出

    func importMarkdownWithPanel(mode: MarkdownImportMode) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.prompt = mode == .asRawEntries ? "导入为随记" : "导入为受保护笔记"
        panel.message = "选择单个或多个 .md 文件，或直接选择整个 Obsidian / Notion 导出的 Markdown 文件夹。"
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            let urls = panel.urls
            Task { await performMarkdownImport(urls: urls, mode: mode) }
        }
    }

    func performMarkdownImport(urls: [URL], mode: MarkdownImportMode) async {
        guard let ingestion, let anchorStore, let bookmarkStore else { return }
        lastInternalWriteAt = Date()
        do {
            let embedder = routerConfig.makeEmbeddingProvider()
            let report = try await MarkdownTransfer.importURLs(
                urls,
                mode: mode,
                ingestion: ingestion,
                anchorStore: anchorStore,
                bookmarkStore: bookmarkStore,
                embeddingProvider: embedder,
                embeddingModelKey: routerConfig.activeEmbeddingModelKey
            )
            entries = try await ingestion.recentEntries(limit: 200)
            anchors = try await anchorStore.listAnchors()
            for doc in anchors where anchorContents[doc.id] == nil {
                anchorContents[doc.id] = (try? await anchorStore.readContent(of: doc)) ?? ""
            }
            await syncBookmarksFromStore()
            loadChatSessions()
            await refreshEmbeddingStats()

            if report.importedCount == 0 {
                showToast("未发现可导入的 .md / .txt 文件")
            } else if let folder = report.createdFolderName {
                showToast("已导入 \(report.importedCount) 篇笔记并归入书签分组「\(folder)」")
            } else {
                let kindLabel = mode == .asRawEntries ? "随记" : "受保护笔记"
                showToast("已成功导入 \(report.importedCount) 篇\(kindLabel)")
            }
        } catch {
            lastErrorMessage = "导入 Markdown 失败：\(error.localizedDescription)"
        }
    }

    func exportMarkdownWithPanel(defaultTitle: String, markdown: String) {
        let panel = NSSavePanel()
        let safeName = defaultTitle.replacingOccurrences(of: "/", with: "-")
        panel.nameFieldStringValue = safeName.hasSuffix(".md") ? safeName : "\(safeName).md"
        panel.prompt = "导出 Markdown"
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try MarkdownTransfer.exportMarkdown(markdown, to: url)
                showToast("已导出至 \(url.lastPathComponent)")
            } catch {
                lastErrorMessage = "导出失败：\(error.localizedDescription)"
            }
        }
    }

    func copyMarkdownToPasteboard(_ markdown: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(markdown, forType: .string)
        showToast("已复制 Markdown 到剪贴板")
    }

    func copyRichTextToPasteboard(_ markdown: String) {
        let html = MarkdownInlinePatcher.markdownToRichHTML(markdown)
        let pb = NSPasteboard.general
        pb.clearContents()
        if let htmlData = html.data(using: .utf8) {
            pb.setData(htmlData, forType: .html)
            if let attr = try? NSAttributedString(
                data: htmlData,
                options: [
                    .documentType: NSAttributedString.DocumentType.html,
                    .characterEncoding: String.Encoding.utf8.rawValue
                ],
                documentAttributes: nil
            ), let rtfData = try? attr.data(
                from: NSRange(location: 0, length: attr.length),
                documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]
            ) {
                pb.setData(rtfData, forType: .rtf)
            }
        }
        pb.setString(markdown, forType: .string)
        showToast("已复制为富文本（可直接粘贴至飞书/邮件）")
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
            if dirtyAnchorDrafts[anchorID] == newContent {
                dirtyAnchorDrafts.removeValue(forKey: anchorID)
            }
            return true
        }
        noteAnchorDraft(anchorID: anchorID, content: newContent)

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
                anchorID: anchorID,
                newContent: newContent,
                syncTitleFromHeading: true,
                snapshotReason: isAutoSave ? "自动保存快照" : "手动保存前",
                recordSnapshot: shouldSnapshot
            )
            anchorContents[anchorID] = newContent
            if dirtyAnchorDrafts[anchorID] == newContent {
                dirtyAnchorDrafts.removeValue(forKey: anchorID)
            }
            if shouldSnapshot && isAutoSave {
                lastAutoSnapshotAtByAnchor[anchorID] = Date()
            }
            anchors = try await anchorStore.listAnchors()
            syncAnchorTitleEverywhere(anchorID: anchorID, title: updated.title)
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
