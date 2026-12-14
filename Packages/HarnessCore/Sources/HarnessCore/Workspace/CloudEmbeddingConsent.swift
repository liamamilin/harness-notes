import Foundation

/// 云端 / 远程向量发送的分轨用途：查询、新随记、历史补建各自独立校验。
public enum CloudEmbeddingSendKind: String, Sendable, Equatable, CaseIterable {
    case queryEmbed
    case newEntryIndexing
    case historyBackfill

    public var displayName: String {
        switch self {
        case .queryEmbed: return "云端语义查询"
        case .newEntryIndexing: return "新随记向量化"
        case .historyBackfill: return "历史随记补建"
        }
    }
}

/// 云端向量发送目的地指纹：后端 / 模型 / 服务地址任一变化都视为新目的地。
/// 主机名大小写不敏感，**路径大小写保留**。
public struct CloudEmbeddingDestination: Hashable, Codable, Sendable, Equatable {
    public var backend: EmbeddingBackend
    public var modelKey: String
    public var serviceURL: String

    public init(backend: EmbeddingBackend, modelKey: String, serviceURL: String) {
        self.backend = backend
        self.modelKey = modelKey
        self.serviceURL = serviceURL
    }

    public var fingerprint: String {
        "\(backend.rawValue)|\(modelKey)|\(CloudEmbeddingSendGate.fingerprintServiceURL(serviceURL))"
    }

    public var displayName: String {
        switch backend {
        case .openAI: return "OpenAI Embedding（\(modelKey)）"
        case .gemini: return "Gemini Embedding（\(modelKey)）"
        case .ollama:
            if CloudEmbeddingSendGate.isLoopbackServiceURL(serviceURL) {
                return "本地 Ollama Embedding（\(modelKey)）"
            }
            return "远程 Ollama Embedding（\(modelKey) @ \(serviceURL)）"
        case .appleOnDevice: return "macOS 本机语义向量"
        }
    }
}

/// 启动向量任务时冻结的绑定：Vault、目的地、用途、授权代次。
public struct EmbeddingSendTaskBinding: Hashable, Sendable, Equatable {
    public let generation: UInt64
    public let vaultPath: String
    public let destinationFingerprint: String
    public let kind: CloudEmbeddingSendKind

    public init(
        generation: UInt64,
        vaultPath: String,
        destinationFingerprint: String,
        kind: CloudEmbeddingSendKind
    ) {
        self.generation = generation
        self.vaultPath = vaultPath
        self.destinationFingerprint = destinationFingerprint
        self.kind = kind
    }
}

/// 准备向量发送前捕获的配置快照：与 Provider / 授权绑定共用，跨 await 后须仍有效。
public struct EmbeddingPrepareSnapshot: Sendable, Equatable {
    public let vaultPath: String
    public let config: ModelRouterConfig
    public let consent: CloudEmbeddingConsent?
    public let kind: CloudEmbeddingSendKind

    public init(
        vaultPath: String,
        config: ModelRouterConfig,
        consent: CloudEmbeddingConsent?,
        kind: CloudEmbeddingSendKind
    ) {
        self.vaultPath = vaultPath
        self.config = config
        self.consent = consent
        self.kind = kind
    }

    public var modelKey: String { config.activeEmbeddingModelKey }
    public var destinationFingerprint: String {
        CloudEmbeddingSendGate.destination(for: config).fingerprint
    }
}

/// 用户对远程向量发送的明确授权；三项发送用途可分别开关。
public struct CloudEmbeddingConsent: Hashable, Codable, Sendable, Equatable {
    public var destinationFingerprint: String
    public var vaultPath: String
    public var allowQueryEmbed: Bool
    public var allowNewEntryIndexing: Bool
    public var allowHistoryBackfill: Bool
    public var authorizedAt: Date

    public init(
        destinationFingerprint: String,
        vaultPath: String,
        allowQueryEmbed: Bool = false,
        allowNewEntryIndexing: Bool = true,
        allowHistoryBackfill: Bool = false,
        authorizedAt: Date = Date()
    ) {
        self.destinationFingerprint = destinationFingerprint
        self.vaultPath = vaultPath
        self.allowQueryEmbed = allowQueryEmbed
        self.allowNewEntryIndexing = allowNewEntryIndexing
        self.allowHistoryBackfill = allowHistoryBackfill
        self.authorizedAt = authorizedAt
    }

    private enum CodingKeys: String, CodingKey {
        case destinationFingerprint, vaultPath
        case allowQueryEmbed, allowNewEntryIndexing, allowHistoryBackfill
        case authorizedAt
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        destinationFingerprint = try c.decode(String.self, forKey: .destinationFingerprint)
        vaultPath = try c.decode(String.self, forKey: .vaultPath)
        allowHistoryBackfill = try c.decode(Bool.self, forKey: .allowHistoryBackfill)
        allowQueryEmbed = (try? c.decode(Bool.self, forKey: .allowQueryEmbed)) ?? true
        allowNewEntryIndexing = (try? c.decode(Bool.self, forKey: .allowNewEntryIndexing)) ?? true
        authorizedAt = (try? c.decode(Date.self, forKey: .authorizedAt)) ?? Date()
    }

    public func allows(_ kind: CloudEmbeddingSendKind) -> Bool {
        switch kind {
        case .queryEmbed: return allowQueryEmbed
        case .newEntryIndexing: return allowNewEntryIndexing
        case .historyBackfill: return allowHistoryBackfill
        }
    }
}

/// 统一远程向量发送边界。本机 Apple NL / loopback Ollama 无门槛；其余须目的地 + Vault + 分轨授权均匹配。
public enum CloudEmbeddingSendGate: Sendable {
    /// 指纹用服务地址：scheme/host 小写，路径与 query **保留大小写**。
    public static func fingerprintServiceURL(_ urlString: String) -> String {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        guard var components = URLComponents(string: trimmed) else {
            return trimmed
        }
        components.scheme = components.scheme?.lowercased()
        components.host = components.host?.lowercased()
        // path / query / fragment 保持原样
        return components.string ?? trimmed
    }

    public static func isLoopbackServiceURL(_ urlString: String) -> Bool {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if let url = URL(string: trimmed), let host = url.host?.lowercased() {
            return isLoopbackHost(host)
        }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            let withoutScheme = lower.split(separator: "://", maxSplits: 1).last.map(String.init) ?? lower
            let host = withoutScheme.split(separator: "/").first
                .flatMap { $0.split(separator: ":").first }
                .map(String.init)?
                .lowercased() ?? ""
            return isLoopbackHost(host)
        }
        return isLoopbackHost(lower)
    }

    private static func isLoopbackHost(_ host: String) -> Bool {
        ["localhost", "127.0.0.1", "::1", "0.0.0.0"].contains(host)
    }

    public static func destination(for config: ModelRouterConfig) -> CloudEmbeddingDestination {
        let backend = config.embeddingBackend
        let serviceURL: String
        switch backend {
        case .openAI: serviceURL = config.openAIBaseURL
        case .gemini: serviceURL = config.geminiBaseURL
        case .ollama: serviceURL = config.ollamaBaseURL
        case .appleOnDevice: serviceURL = "local:apple-nl"
        }
        return CloudEmbeddingDestination(
            backend: backend,
            modelKey: config.activeEmbeddingModelKey,
            serviceURL: serviceURL
        )
    }

    public static func requiresExplicitConsent(config: ModelRouterConfig) -> Bool {
        switch config.embeddingBackend {
        case .appleOnDevice:
            return false
        case .ollama:
            return !isLoopbackServiceURL(config.ollamaBaseURL)
        case .openAI, .gemini:
            return true
        }
    }

    public static func requiresExplicitConsent(_ backend: EmbeddingBackend) -> Bool {
        switch backend {
        case .appleOnDevice: return false
        case .ollama, .openAI, .gemini: return true
        }
    }

    public static func isConsentValid(
        _ consent: CloudEmbeddingConsent?,
        config: ModelRouterConfig,
        vaultPath: String
    ) -> Bool {
        guard requiresExplicitConsent(config: config) else { return true }
        guard let consent else { return false }
        let dest = destination(for: config)
        return consent.destinationFingerprint == dest.fingerprint
            && consent.vaultPath == vaultPath
    }

    public static func allows(
        _ kind: CloudEmbeddingSendKind,
        consent: CloudEmbeddingConsent?,
        config: ModelRouterConfig,
        vaultPath: String
    ) -> Bool {
        guard requiresExplicitConsent(config: config) else { return true }
        guard isConsentValid(consent, config: config, vaultPath: vaultPath) else { return false }
        return consent?.allows(kind) == true
    }

    /// 核对任务自身绑定：代次、Vault、目的地必须与当前权威一致，且分轨仍允许。
    /// 新配置的授权或本机免授权都不会放行「旧远程目的地」上的绑定。
    public static func allows(
        binding: EmbeddingSendTaskBinding,
        generation: UInt64,
        consent: CloudEmbeddingConsent?,
        config: ModelRouterConfig,
        vaultPath: String
    ) -> Bool {
        guard binding.generation == generation else { return false }
        guard binding.vaultPath == vaultPath else { return false }
        let currentDest = destination(for: config)
        guard binding.destinationFingerprint == currentDest.fingerprint else { return false }
        return allows(binding.kind, consent: consent, config: config, vaultPath: vaultPath)
    }

    public static func authorizationPrompt(
        config: ModelRouterConfig,
        scopes: CloudEmbeddingConsent
    ) -> (service: String, dataSummary: String, scopeSummary: String) {
        let dest = destination(for: config)
        let data = "可能发送随记正文或查询词到向量接口；不会发送受保护笔记正文。"
        var parts: [String] = []
        if scopes.allowQueryEmbed { parts.append("云端语义查询") }
        if scopes.allowNewEntryIndexing { parts.append("新随记向量化") }
        if scopes.allowHistoryBackfill { parts.append("历史随记补建") }
        let scopeSummary = parts.isEmpty ? "未勾选任何发送用途。" : "将授权：\(parts.joined(separator: "、"))。"
        return (dest.displayName, data, scopeSummary)
    }
}

/// 可在发送过程中热更新的授权权威。撤销 / 切换在调用方同步抬高代次；
/// `publish(seq:)` / `invalidate(seq:)` 拒绝较早排队的更新覆盖较新状态。
public final class LiveEmbeddingSendAuthority: @unchecked Sendable {
    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var lastPublishSeq: UInt64 = 0
    private var consent: CloudEmbeddingConsent?
    private var vaultPath: String = ""
    private var config: ModelRouterConfig = ModelRouterConfig()

    public init() {}

    public var currentGeneration: UInt64 {
        lock.lock(); defer { lock.unlock() }
        return generation
    }

    public var lastSeq: UInt64 {
        lock.lock(); defer { lock.unlock() }
        return lastPublishSeq
    }

    @discardableResult
    public func publish(
        seq: UInt64,
        consent: CloudEmbeddingConsent?,
        vaultPath: String,
        config: ModelRouterConfig
    ) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard seq >= lastPublishSeq else { return false }
        lastPublishSeq = seq
        let newDest = CloudEmbeddingSendGate.destination(for: config).fingerprint
        let oldDest = CloudEmbeddingSendGate.destination(for: self.config).fingerprint
        let changed = self.vaultPath != vaultPath
            || oldDest != newDest
            || self.consent != consent
            || self.config.embeddingBackend != config.embeddingBackend
            || self.config.activeEmbeddingModelKey != config.activeEmbeddingModelKey
        if changed {
            generation &+= 1
        }
        self.consent = consent
        self.vaultPath = vaultPath
        self.config = config
        return true
    }

    /// 兼容旧调用：视作单调递增的隐式序号。
    public func publish(
        consent: CloudEmbeddingConsent?,
        vaultPath: String,
        config: ModelRouterConfig
    ) {
        lock.lock()
        lastPublishSeq &+= 1
        let seq = lastPublishSeq
        lock.unlock()
        _ = publish(seq: seq, consent: consent, vaultPath: vaultPath, config: config)
    }

    /// 同步失效：撤销按钮与目的地 / Vault 切换的统一入口。`seq` 过旧则拒绝（避免迟到撤销盖住新授权）。
    @discardableResult
    public func invalidate(seq: UInt64) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard seq >= lastPublishSeq else { return false }
        lastPublishSeq = seq
        generation &+= 1
        consent = nil
        return true
    }

    /// 无序号的同步失效（内部自增 seq）。
    public func invalidate() {
        lock.lock()
        lastPublishSeq &+= 1
        let seq = lastPublishSeq
        lock.unlock()
        _ = invalidate(seq: seq)
    }

    public func revoke() {
        invalidate()
    }

    public func matches(_ snapshot: EmbeddingPrepareSnapshot) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return vaultPath == snapshot.vaultPath
            && CloudEmbeddingSendGate.destination(for: config).fingerprint == snapshot.destinationFingerprint
            && consent == snapshot.consent
            && config.embeddingBackend == snapshot.config.embeddingBackend
            && config.activeEmbeddingModelKey == snapshot.modelKey
    }

    /// 若当前允许该用途，冻结一份任务绑定；否则返回 nil。
    public func beginTask(kind: CloudEmbeddingSendKind) -> EmbeddingSendTaskBinding? {
        lock.lock(); defer { lock.unlock() }
        guard CloudEmbeddingSendGate.allows(
            kind,
            consent: consent,
            config: config,
            vaultPath: vaultPath
        ) else { return nil }
        let dest = CloudEmbeddingSendGate.destination(for: config)
        return EmbeddingSendTaskBinding(
            generation: generation,
            vaultPath: vaultPath,
            destinationFingerprint: dest.fingerprint,
            kind: kind
        )
    }

    /// 仅当权威仍与准备快照一致时开始任务，避免跨 await 后绑到新目的地。
    public func beginTask(matching snapshot: EmbeddingPrepareSnapshot) -> EmbeddingSendTaskBinding? {
        guard matches(snapshot) else { return nil }
        return beginTask(kind: snapshot.kind)
    }

    /// 每条出站前核对：代次、Vault、目的地与授权。
    public func allows(_ binding: EmbeddingSendTaskBinding) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return CloudEmbeddingSendGate.allows(
            binding: binding,
            generation: generation,
            consent: consent,
            config: config,
            vaultPath: vaultPath
        )
    }

    /// 在权限锁内核对绑定并执行提交体；与 `invalidate` 互斥，保证撤销与写入的明确顺序。
    /// 锁不覆盖队列等待 / 网络请求——调用方须在进入数据库写事务后再调用。
    @discardableResult
    public func performCommitIfAllowed(
        _ binding: EmbeddingSendTaskBinding,
        _ body: () throws -> Void
    ) rethrows -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard CloudEmbeddingSendGate.allows(
            binding: binding,
            generation: generation,
            consent: consent,
            config: config,
            vaultPath: vaultPath
        ) else { return false }
        try body()
        return true
    }

    public func snapshot() -> (
        generation: UInt64,
        consent: CloudEmbeddingConsent?,
        vaultPath: String,
        config: ModelRouterConfig
    ) {
        lock.lock(); defer { lock.unlock() }
        return (generation, consent, vaultPath, config)
    }
}

/// 原任务的同步提交许可：随记 / 导入 / 补建传入 `DatabaseManager.upsertVector`，在写事务内最终校验。
public struct EmbeddingCommitPermit: Sendable {
    public let authority: LiveEmbeddingSendAuthority
    public let binding: EmbeddingSendTaskBinding

    public init(authority: LiveEmbeddingSendAuthority, binding: EmbeddingSendTaskBinding) {
        self.authority = authority
        self.binding = binding
    }

    public func isAllowed() -> Bool {
        authority.allows(binding)
    }

    @discardableResult
    public func perform(_ body: () throws -> Void) rethrows -> Bool {
        try authority.performCommitIfAllowed(binding, body)
    }
}

/// 测试用：暂停数据库写队列中的向量落库，模拟排队期间发生撤销。
public final class VectorWriteGate: @unchecked Sendable {
    private let condition = NSCondition()
    private var paused = false
    private var waitingCount = 0

    public init() {}

    public var isWaiting: Bool {
        condition.lock(); defer { condition.unlock() }
        return waitingCount > 0
    }

    public func pause() {
        condition.lock()
        paused = true
        condition.unlock()
    }

    public func resume() {
        condition.lock()
        paused = false
        condition.broadcast()
        condition.unlock()
    }

    public func waitWhilePaused() {
        condition.lock()
        waitingCount += 1
        while paused {
            condition.wait()
        }
        waitingCount -= 1
        condition.unlock()
    }
}

/// 与 App 撤销 / 授权按钮同一语义，供回归直接调用。
public enum CloudEmbeddingConsentControl: Sendable {
    /// 对应 `AppState.revokeCloudEmbeddingConsent`：同步抬高代次并清空授权。
    @discardableResult
    public static func revoke(
        authority: LiveEmbeddingSendAuthority,
        seq: UInt64
    ) -> Bool {
        authority.invalidate(seq: seq)
    }

    /// 对应明确授权：按序号发布新同意；过旧序号不得恢复已撤销状态。
    @discardableResult
    public static func authorize(
        authority: LiveEmbeddingSendAuthority,
        seq: UInt64,
        consent: CloudEmbeddingConsent,
        vaultPath: String,
        config: ModelRouterConfig
    ) -> Bool {
        authority.publish(seq: seq, consent: consent, vaultPath: vaultPath, config: config)
    }
}

/// 用同一份配置快照发布权威、取得绑定并构造 Provider；跨 await 后快照失效则停止。
public enum EmbeddingSendPreparation: Sendable {
    public struct Result: Sendable {
        public let provider: any EmbeddingProvider
        public let binding: EmbeddingSendTaskBinding
        public let modelKey: String
        public let vaultPath: String
        public let snapshot: EmbeddingPrepareSnapshot

        public init(
            provider: any EmbeddingProvider,
            binding: EmbeddingSendTaskBinding,
            modelKey: String,
            vaultPath: String,
            snapshot: EmbeddingPrepareSnapshot
        ) {
            self.provider = provider
            self.binding = binding
            self.modelKey = modelKey
            self.vaultPath = vaultPath
            self.snapshot = snapshot
        }
    }

    public static func prepare(
        snapshot: EmbeddingPrepareSnapshot,
        authority: LiveEmbeddingSendAuthority,
        publishSeq: UInt64,
        inner: (any EmbeddingProvider)? = nil,
        afterPublish: (@Sendable () async -> Void)? = nil
    ) async -> Result? {
        let accepted = authority.publish(
            seq: publishSeq,
            consent: snapshot.consent,
            vaultPath: snapshot.vaultPath,
            config: snapshot.config
        )
        guard accepted else { return nil }
        if let afterPublish {
            await afterPublish()
        }
        guard authority.matches(snapshot) else { return nil }
        guard let binding = authority.beginTask(matching: snapshot) else { return nil }
        guard binding.destinationFingerprint == snapshot.destinationFingerprint,
              binding.vaultPath == snapshot.vaultPath,
              binding.kind == snapshot.kind else { return nil }
        guard authority.allows(binding) else { return nil }

        let resolvedInner = inner ?? snapshot.config.makeEmbeddingProvider()
        let provider = GatedEmbeddingProvider(inner: resolvedInner, binding: binding, authority: authority)
        return Result(
            provider: provider,
            binding: binding,
            modelKey: snapshot.modelKey,
            vaultPath: snapshot.vaultPath,
            snapshot: snapshot
        )
    }
}

/// 测试用：记录每一次 embed 请求文本；可在请求登记后、返回向量前暂停响应。
public actor RecordingEmbeddingProvider: EmbeddingProvider {
    public let modelName: String
    private let dimension: Int
    public private(set) var requestTexts: [String] = []
    public var beforeEmbed: (@Sendable () async -> Void)?
    private var holdAfterRequest = false
    private var resumeWaiters: [CheckedContinuation<Void, Never>] = []

    public init(modelName: String = "recording-embed-v1", dimension: Int = 3) {
        self.modelName = modelName
        self.dimension = max(1, dimension)
    }

    public var requestCount: Int { requestTexts.count }

    public func reset() {
        requestTexts = []
        holdAfterRequest = false
        let waiters = resumeWaiters
        resumeWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    public func setBeforeEmbed(_ hook: (@Sendable () async -> Void)?) {
        beforeEmbed = hook
    }

    /// 请求进入并登记后暂停，直到 `releaseHeldResponses()`。
    public func setHoldResponsesAfterRequest(_ hold: Bool) {
        holdAfterRequest = hold
        if !hold {
            releaseHeldResponses()
        }
    }

    public func releaseHeldResponses() {
        let waiters = resumeWaiters
        resumeWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    public func embed(text: String) async throws -> [Float] {
        if let beforeEmbed {
            await beforeEmbed()
        }
        requestTexts.append(text)
        if holdAfterRequest {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                resumeWaiters.append(cont)
            }
        }
        var vector = Array(repeating: Float(0.01), count: dimension)
        if !text.isEmpty {
            vector[0] = Float(text.count % 97) / 97.0
        }
        return vector
    }
}

/// 与 App 补建入口相同的绑定语义，供回归直接复用。
public enum EmbeddingBackfillSession: Sendable {
    @discardableResult
    public static func run(
        ingestion: IngestionActor,
        authority: LiveEmbeddingSendAuthority,
        kind: CloudEmbeddingSendKind = .historyBackfill,
        inner: any EmbeddingProvider,
        modelKey: String
    ) async throws -> Int {
        guard let binding = authority.beginTask(kind: kind) else { return 0 }
        let gated = GatedEmbeddingProvider(inner: inner, binding: binding, authority: authority)
        let permit = EmbeddingCommitPermit(authority: authority, binding: binding)
        return try await ingestion.backfillMissingEmbeddings(
            provider: gated,
            modelKey: modelKey,
            shouldSendNext: { authority.allows(binding) },
            commitPermit: permit
        )
    }
}

/// 每次发送前与响应返回后按任务绑定复核；拒绝时不转发。
public struct GatedEmbeddingProvider: EmbeddingProvider, Sendable {
    public let modelName: String
    private let inner: any EmbeddingProvider
    private let isAllowed: @Sendable () -> Bool

    public init(inner: any EmbeddingProvider, isAllowed: @escaping @Sendable () -> Bool) {
        self.inner = inner
        self.modelName = inner.modelName
        self.isAllowed = isAllowed
    }

    public init(inner: any EmbeddingProvider, binding: EmbeddingSendTaskBinding, authority: LiveEmbeddingSendAuthority) {
        self.inner = inner
        self.modelName = inner.modelName
        self.isAllowed = { authority.allows(binding) }
    }

    public func embed(text: String) async throws -> [Float] {
        guard isAllowed() else {
            throw LLMProviderError.connectionFailed("远程向量发送未获授权或任务绑定已失效")
        }
        let vector = try await inner.embed(text: text)
        // 等待期间可能已撤销 / 切模型 / 切 Vault：旧响应不得继续外溢
        guard isAllowed() else {
            throw LLMProviderError.connectionFailed("远程向量发送未获授权或任务绑定已失效")
        }
        return vector
    }
}
