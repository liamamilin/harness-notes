import AppKit
import HarnessCore
import SwiftUI

struct SettingsView: View {
    @Bindable var appState: AppState

    @State private var openCodeGoKey: String = ""
    @State private var openAIKey: String = ""
    @State private var anthropicKey: String = ""
    @State private var geminiKey: String = ""
    @State private var compatibleKey: String = ""

    var body: some View {
        TabView {
            modelsAndRoutingTab
                .tabItem {
                    Label("模型", systemImage: "cpu")
                }

            embeddingsTab
                .tabItem {
                    Label("语义搜索", systemImage: "point.3.connected.trianglepath.dotted")
                }

            vaultAndSyncTab
                .tabItem {
                    Label("数据与同步", systemImage: "externaldrive")
                }
        }
        .frame(width: 580, height: 470)
        .onAppear {
            loadKeysFromKeychain()
        }
    }

    // MARK: - 1. 双轨模型路由与云端/本地 Provider 配置

    private var modelsAndRoutingTab: some View {
        Form {
            Section("主力与轻量模型") {
                HStack {
                    Picker("主力模型（对话 / 视图 / 整理）", selection: Binding(
                        get: { appState.routerConfig.reasoningRoute.provider },
                        set: { newProvider in
                            appState.routerConfig.reasoningRoute.provider = newProvider
                            appState.routerConfig.reasoningRoute.model = defaultModel(for: newProvider)
                            appState.persistRouterConfig()
                        }
                    )) {
                        ForEach(ProviderKind.allCases) { kind in
                            Text(kind.displayName).tag(kind)
                        }
                    }
                }

                if appState.routerConfig.reasoningRoute.provider == .openCodeGo {
                    Picker("推理模型", selection: Binding(
                        get: { appState.routerConfig.reasoningRoute.model },
                        set: {
                            appState.routerConfig.reasoningRoute.model = $0
                            appState.persistRouterConfig()
                        }
                    )) {
                        Text("auto-free（自动优选免费模型）").tag(OpenCodeGoProvider.autoFreeModel)
                        ForEach(appState.openCodeGoFreeModels, id: \.self) { m in
                            Text("\(m) [免费]").tag(m)
                        }
                    }
                } else if appState.routerConfig.reasoningRoute.provider == .ollama && !appState.availableModels.isEmpty {
                    Picker("推理模型", selection: Binding(
                        get: { appState.routerConfig.reasoningRoute.model },
                        set: {
                            appState.routerConfig.reasoningRoute.model = $0
                            appState.persistRouterConfig()
                        }
                    )) {
                        ForEach(appState.availableModels) { m in
                            Text(m.name).tag(m.name)
                        }
                    }
                } else {
                    TextField("推理模型名称", text: Binding(
                        get: { appState.routerConfig.reasoningRoute.model },
                        set: {
                            appState.routerConfig.reasoningRoute.model = $0
                            appState.persistRouterConfig()
                        }
                    ))
                }

                Divider()

                Picker("轻量模型（后台快速处理）", selection: Binding(
                    get: { appState.routerConfig.fastRoute.provider },
                    set: { newProvider in
                        appState.routerConfig.fastRoute.provider = newProvider
                        appState.routerConfig.fastRoute.model = defaultModel(for: newProvider)
                        appState.persistRouterConfig()
                    }
                )) {
                    ForEach(ProviderKind.allCases) { kind in
                        Text(kind.displayName).tag(kind)
                    }
                }

                if appState.routerConfig.fastRoute.provider == .openCodeGo {
                    Picker("快速模型", selection: Binding(
                        get: { appState.routerConfig.fastRoute.model },
                        set: {
                            appState.routerConfig.fastRoute.model = $0
                            appState.persistRouterConfig()
                        }
                    )) {
                        Text("auto-free（自动优选免费模型）").tag(OpenCodeGoProvider.autoFreeModel)
                        ForEach(appState.openCodeGoFreeModels, id: \.self) { m in
                            Text("\(m) [免费]").tag(m)
                        }
                    }
                } else if appState.routerConfig.fastRoute.provider == .ollama && !appState.availableModels.isEmpty {
                    Picker("快速模型", selection: Binding(
                        get: { appState.routerConfig.fastRoute.model },
                        set: {
                            appState.routerConfig.fastRoute.model = $0
                            appState.persistRouterConfig()
                        }
                    )) {
                        ForEach(appState.availableModels) { m in
                            Text(m.name).tag(m.name)
                        }
                    }
                } else {
                    TextField("快速模型名称", text: Binding(
                        get: { appState.routerConfig.fastRoute.model },
                        set: {
                            appState.routerConfig.fastRoute.model = $0
                            appState.persistRouterConfig()
                        }
                    ))
                }

                HStack {
                    Button("测试主力模型连通性") {
                        Task { await appState.testActiveReasoningProvider() }
                    }
                    if let result = appState.connectionTestResult {
                        Text(result)
                            .font(.caption)
                            .foregroundStyle(result.hasPrefix("✓") ? .green : .orange)
                            .lineLimit(2)
                    }
                }
            }

            Section("OpenCode Go（免费云端模型 · 自动探测）") {
                HStack {
                    TextField("OpenCode Go 地址", text: Binding(
                        get: { appState.routerConfig.openCodeGoBaseURL },
                        set: {
                            appState.routerConfig.openCodeGoBaseURL = $0
                            appState.persistRouterConfig()
                        }
                    ))
                    Button(appState.isCheckingOpenCodeGo ? "探测中…" : "刷新免费模型") {
                        Task { await appState.refreshOpenCodeGoModels(showFeedback: true) }
                    }
                }

                SecureField("OPENCODE_API_KEY（留空自动读本机 .env）", text: $openCodeGoKey)
                    .onChange(of: openCodeGoKey) { _, val in
                        try? KeychainStore.save(key: val, account: ProviderKind.openCodeGo.keychainAccount)
                    }

                HStack {
                    Text("密钥状态：\(OpenCodeGoKeyResolver.keySourceDescription(keychainKey: openCodeGoKey))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if !appState.openCodeGoFreeModels.isEmpty {
                        Text("已发现 \(appState.openCodeGoFreeModels.count) 个免费模型")
                            .font(.caption)
                            .foregroundStyle(.green)
                    }
                }
            }

            Section("其他服务地址与 API Keys（安全存入 macOS Keychain）") {
                HStack {
                    TextField("Ollama 地址", text: Binding(
                        get: { appState.routerConfig.ollamaBaseURL },
                        set: { appState.ollamaBaseURL = $0 }
                    ))
                    Button(appState.isCheckingOllama ? "检测中…" : "检测 Ollama") {
                        Task { await appState.refreshOllamaStatus() }
                    }
                }

                SecureField("OpenAI API Key", text: $openAIKey)
                    .onChange(of: openAIKey) { _, val in
                        try? KeychainStore.save(key: val, account: ProviderKind.openAI.keychainAccount)
                    }

                SecureField("Anthropic API Key", text: $anthropicKey)
                    .onChange(of: anthropicKey) { _, val in
                        try? KeychainStore.save(key: val, account: ProviderKind.anthropic.keychainAccount)
                    }

                SecureField("Google Gemini API Key", text: $geminiKey)
                    .onChange(of: geminiKey) { _, val in
                        try? KeychainStore.save(key: val, account: ProviderKind.gemini.keychainAccount)
                    }

                TextField("OpenAI 兼容地址 (DeepSeek / OpenRouter)", text: Binding(
                    get: { appState.routerConfig.compatibleBaseURL },
                    set: {
                        appState.routerConfig.compatibleBaseURL = $0
                        appState.persistRouterConfig()
                    }
                ))
                SecureField("OpenAI 兼容 API Key", text: $compatibleKey)
                    .onChange(of: compatibleKey) { _, val in
                        try? KeychainStore.save(key: val, account: ProviderKind.openAICompatible.keychainAccount)
                    }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - 2. 语义向量检索配置

    private var embeddingsTab: some View {
        Form {
            Section("语义向量引擎（Hybrid RRF 混合检索）") {
                Picker("向量后端", selection: Binding(
                    get: { appState.routerConfig.embeddingBackend },
                    set: { backend in
                        appState.routerConfig.embeddingBackend = backend
                        appState.persistRouterConfig()
                        Task {
                            await appState.refreshEmbeddingStats()
                            await appState.backfillEmbeddingsSilently()
                        }
                    }
                )) {
                    ForEach(EmbeddingBackend.allCases) { backend in
                        Text(backend.displayName).tag(backend)
                    }
                }

                switch appState.routerConfig.embeddingBackend {
                case .appleOnDevice:
                    Text("使用 macOS 内置 NaturalLanguage 语义向量，零下载、完全离线，自动在后台为原始流建立本地向量索引。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                case .ollama:
                    TextField("Ollama Embedding 模型", text: Binding(
                        get: { appState.routerConfig.ollamaEmbeddingModel },
                        set: {
                            appState.routerConfig.ollamaEmbeddingModel = $0
                            appState.persistRouterConfig()
                        }
                    ))
                    Text("推荐先在终端拉取：ollama pull nomic-embed-text 或 ollama pull bge-m3")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                case .openAI:
                    TextField("OpenAI Embedding 模型", text: Binding(
                        get: { appState.routerConfig.openAIEmbeddingModel },
                        set: {
                            appState.routerConfig.openAIEmbeddingModel = $0
                            appState.persistRouterConfig()
                        }
                    ))
                case .gemini:
                    TextField("Gemini Embedding 模型", text: Binding(
                        get: { appState.routerConfig.geminiEmbeddingModel },
                        set: {
                            appState.routerConfig.geminiEmbeddingModel = $0
                            appState.persistRouterConfig()
                        }
                    ))
                }
            }

            Section("语义搜索索引") {
                LabeledContent("当前模型标识") {
                    Text(appState.routerConfig.activeEmbeddingModelKey)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                LabeledContent("索引进度") {
                    HStack(spacing: 8) {
                        if appState.isBackfillingEmbeddings {
                            ProgressView().controlSize(.small)
                        }
                        Text("\(appState.embeddedEntryCount) / \(appState.entries.count) 条随记")
                            .font(.system(size: 12, design: .monospaced))
                    }
                }

                HStack {
                    Button("补全语义索引") {
                        Task { await appState.backfillEmbeddingsSilently(showCompletionToast: true) }
                    }
                    .disabled(appState.isBackfillingEmbeddings)

                    Button("重新建立全部索引") {
                        Task { await appState.rebuildAllEmbeddings() }
                    }
                    .disabled(appState.isBackfillingEmbeddings)
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - 3. 本地 Vault 与多端同步友好设置

    private var vaultAndSyncTab: some View {
        Form {
            Section("本地 Vault 存储（Event Sourcing）") {
                LabeledContent("当前目录") {
                    Text(appState.vaultPath)
                        .font(.system(size: 12, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                HStack {
                    Button("切换 Vault 目录…") {
                        pickVaultFolder()
                    }
                    Button("在 Finder 中打开") {
                        appState.revealVaultInFinder()
                    }
                    Button("重建 FTS5 索引") {
                        Task { await appState.rebuildIndex() }
                    }
                }
            }

            Section("跨设备同步友好模式") {
                Toggle(
                    "将 index.sqlite 独立存于本机 Caches 目录",
                    isOn: Binding(
                        get: { appState.useExternalCacheIndex },
                        set: { newVal in
                            Task { await appState.toggleExternalCacheIndex(newVal) }
                        }
                    )
                )
                Text("开启后，Vault 目录内只保留 100% 纯文本（JSONL / Markdown / YAML），放入 iCloud Drive、Git 或 Syncthing 同步时彻底避免 SQLite 锁冲突。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Markdown 批量迁移（Obsidian / Notion）") {
                HStack {
                    Button("导入为随记…") {
                        appState.importMarkdownWithPanel(mode: .asRawEntries)
                    }
                    Button("导入为受保护笔记（自动建书签分组）…") {
                        appState.importMarkdownWithPanel(mode: .asAnchors)
                    }
                }
                Text("支持选择单个 .md 文件或整个目录（自动清理 YAML frontmatter）；支持用外部编辑器修改本地笔记，App 通过 FSEvents 自动热重载。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("示例数据") {
                Button("加载示例数据") {
                    Task { await appState.loadDemoVault() }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func loadKeysFromKeychain() {
        openCodeGoKey = KeychainStore.load(account: ProviderKind.openCodeGo.keychainAccount) ?? ""
        openAIKey = KeychainStore.load(account: ProviderKind.openAI.keychainAccount) ?? ""
        anthropicKey = KeychainStore.load(account: ProviderKind.anthropic.keychainAccount) ?? ""
        geminiKey = KeychainStore.load(account: ProviderKind.gemini.keychainAccount) ?? ""
        compatibleKey = KeychainStore.load(account: ProviderKind.openAICompatible.keychainAccount) ?? ""
    }

    private func defaultModel(for provider: ProviderKind) -> String {
        if provider == .ollama, let first = appState.availableModels.first {
            return first.name
        }
        return provider.defaultModel
    }

    private func pickVaultFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "选择 Vault 目录"
        if panel.runModal() == .OK, let url = panel.url {
            Task { await appState.switchVaultFolder(to: url) }
        }
    }
}
