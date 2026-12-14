import AppKit
import HarnessCore
import SwiftUI

private struct MCPClientCommand: Encodable {
    var command: String
    var args: [String]
}

struct SettingsView: View {
    @Bindable var appState: AppState

    @State private var openCodeGoKey: String = ""
    @State private var openAIKey: String = ""
    @State private var anthropicKey: String = ""
    @State private var geminiKey: String = ""
    @State private var compatibleKey: String = ""
    @State private var editingStyleID: String = ""
    @State private var maxPromptTokensText: String = ""
    @State private var maxOutputTokensText: String = ""

    var body: some View {
        TabView(selection: $appState.selectedSettingsTab) {
            modelsAndRoutingTab
                .tabItem {
                    Label("模型", systemImage: "cpu")
                }
                .tag(SettingsTab.models)

            completionStylesTab
                .tabItem {
                    Label("补全", systemImage: "sparkle")
                }
                .tag(SettingsTab.completion)

            embeddingsTab
                .tabItem {
                    Label("语义搜索", systemImage: "point.3.connected.trianglepath.dotted")
                }
                .tag(SettingsTab.embeddings)

            vaultAndSyncTab
                .tabItem {
                    Label("数据与同步", systemImage: "externaldrive")
                }
                .tag(SettingsTab.vault)
        }
        .frame(width: 660, height: 520)
        .onAppear {
            loadKeysFromKeychain()
            if editingStyleID.isEmpty {
                editingStyleID = appState.completionSettings.activeStyle.id
            }
            syncTokenInputFields()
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
                SecureField("DeepSeek / OpenAI 兼容 API Key（留空自动读 .env）", text: $compatibleKey)
                    .onChange(of: compatibleKey) { _, val in
                        try? KeychainStore.save(key: val, account: ProviderKind.openAICompatible.keychainAccount)
                    }
                if appState.routerConfig.compatibleBaseURL.lowercased().contains("deepseek") {
                    Text("DeepSeek 密钥状态：\(DeepSeekKeyResolver.keySourceDescription(keychainKey: compatibleKey))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - 2. 行内幽灵字补全风格管理与触发配置

    private var completionStylesTab: some View {
        VStack(spacing: 0) {
            // 顶部触发模式与 Token/延迟配置条
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Text("触发模式")
                        .font(.system(size: 12.5, weight: .medium))
                    Picker("", selection: Binding(
                        get: { appState.completionSettings.triggerMode },
                        set: { mode in appState.selectCompletionTriggerMode(mode) }
                    )) {
                        ForEach(CompletionTriggerMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 270)

                    Spacer()

                    Text("⌥Tab 触发 · Tab 接受 · ⌘→ 逐句 · Esc 忽略")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                }

                Text(appState.completionSettings.triggerMode.detailHint)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)

                HStack {
                    Toggle("补全时启用记忆向量检索", isOn: Binding(
                        get: { appState.completionSettings.enableVaultMemorySearch },
                        set: { val in appState.updateCompletionSettings { $0.enableVaultMemorySearch = val } }
                    ))
                    .font(.system(size: 12))

                    Text("默认关闭，开启后会检索历史随记并增加延迟与 Token")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                    Spacer()
                }

                HStack(spacing: 12) {
                    switch appState.completionSettings.triggerMode {
                    case .auto:
                        Text("防抖延迟")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        Slider(
                            value: Binding(
                                get: { Double(appState.completionSettings.debounceMilliseconds) },
                                set: { val in appState.updateCompletionSettings { $0.debounceMilliseconds = Int(val) } }
                            ),
                            in: 250...600,
                            step: 50
                        )
                        .frame(maxWidth: 180)
                        Text("\(appState.completionSettings.debounceMilliseconds) ms")
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 56, alignment: .trailing)
                    case .pause:
                        Text("停顿延迟")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        Slider(
                            value: Binding(
                                get: { Double(appState.completionSettings.pauseMilliseconds) },
                                set: { val in appState.updateCompletionSettings { $0.pauseMilliseconds = Int(val) } }
                            ),
                            in: 500...2500,
                            step: 100
                        )
                        .frame(maxWidth: 180)
                        Text("\(appState.completionSettings.pauseMilliseconds) ms")
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 60, alignment: .trailing)
                    case .manual:
                        Text("仅手动触发（按 ⌥Tab 发起请求，平时不消耗 Token）")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("恢复默认预设") {
                        appState.resetCompletionStylesToDefaults()
                        editingStyleID = appState.completionSettings.activeStyle.id
                        syncTokenInputFields()
                    }
                    .controlSize(.small)
                }

                HStack(spacing: 16) {
                    HStack(spacing: 6) {
                        Text("最大输入")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        TextField("2048", text: $maxPromptTokensText)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))
                            .frame(width: 72)
                            .onChange(of: maxPromptTokensText) { _, val in
                                let digits = val.filter(\.isNumber)
                                if digits != val { maxPromptTokensText = digits }
                                if let num = Int(digits), num >= 256 {
                                    appState.updateCompletionSettings { $0.maxPromptTokens = num }
                                }
                            }
                        Text("tokens")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                    }

                    HStack(spacing: 6) {
                        Text("最大输出")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        TextField("不限制", text: $maxOutputTokensText)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))
                            .frame(width: 72)
                            .onChange(of: maxOutputTokensText) { _, val in
                                let digits = val.filter(\.isNumber)
                                if digits != val { maxOutputTokensText = digits }
                                if digits.isEmpty {
                                    appState.updateCompletionSettings { $0.maxOutputTokens = 0 }
                                } else if let num = Int(digits) {
                                    appState.updateCompletionSettings { $0.maxOutputTokens = num }
                                }
                            }
                        Text("tokens（留空或 0 不限制）")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                    }
                    Spacer()
                }

                if !appState.completionTelemetry.isEmpty {
                    let samples = appState.completionTelemetry
                    let hitCount = samples.filter(\.cacheHit).count
                    let hitRate = Int((Double(hitCount) / Double(samples.count)) * 100)
                    let nonCache = samples.filter { !$0.cacheHit }
                    let avgLatency = nonCache.isEmpty ? 0 : nonCache.map(\.latencyMs).reduce(0, +) / nonCache.count
                    let avgPrompt = nonCache.isEmpty ? 0 : nonCache.map(\.estimatedPromptTokens).reduce(0, +) / nonCache.count
                    let avgOut = nonCache.isEmpty ? 0 : nonCache.map(\.estimatedOutputTokens).reduce(0, +) / nonCache.count
                    HStack(spacing: 10) {
                        Label("实测（最近 \(samples.count) 次）", systemImage: "gauge.with.dots.needle.50percent")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                        Text("均耗时 \(avgLatency)ms · 缓存命中 \(hitRate)% · 均估 \(avgPrompt)/\(avgOut) tokens")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.tertiary)
                        Spacer()
                        Button("清空") {
                            appState.clearCompletionTelemetry()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)

            Divider()

            // 左右分栏：左侧风格列表（启用 / 新建 / 复制 / 删除），右侧完整编辑配置
            HSplitView {
                VStack(spacing: 0) {
                    List(selection: $editingStyleID) {
                        ForEach(appState.completionSettings.styles) { style in
                            HStack(spacing: 6) {
                                Image(systemName: style.id == appState.completionSettings.activeStyle.id ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 11))
                                    .foregroundStyle(style.id == appState.completionSettings.activeStyle.id ? Color.accentColor : .secondary)
                                    .onTapGesture {
                                        appState.selectCompletionStyle(style.id)
                                    }

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(style.name)
                                        .font(.system(size: 12.5, weight: .medium))
                                        .lineLimit(1)
                                    Text("≤\(style.maxCharacters)字 · \(style.useVaultMemory ? "融合随记" : "仅当前文")")
                                        .font(.system(size: 10))
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .padding(.vertical, 2)
                            .tag(style.id)
                        }
                    }
                    .listStyle(.sidebar)

                    Divider()

                    HStack(spacing: 6) {
                        Button {
                            let newStyle = CompletionStyleProfile(
                                name: "自定义风格 \(appState.completionSettings.styles.count + 1)",
                                summary: "自定义补全风格",
                                systemInstruction: "顺着用户正在写的观点，用简洁、具体的语言自然续写当前句子或下一要点。",
                                maxCharacters: 55,
                                temperature: 0.3,
                                useVaultMemory: true,
                                isBuiltIn: false
                            )
                            appState.upsertCompletionStyle(newStyle)
                            editingStyleID = newStyle.id
                        } label: {
                            Label("新建", systemImage: "plus")
                                .font(.system(size: 11.5))
                        }
                        .buttonStyle(.borderless)

                        Button {
                            if let current = selectedEditingStyle {
                                let copy = CompletionStyleProfile(
                                    name: "\(current.name) 副本",
                                    summary: current.summary,
                                    systemInstruction: current.systemInstruction,
                                    maxCharacters: current.maxCharacters,
                                    temperature: current.temperature,
                                    useVaultMemory: current.useVaultMemory,
                                    isBuiltIn: false
                                )
                                appState.upsertCompletionStyle(copy)
                                editingStyleID = copy.id
                            }
                        } label: {
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 11))
                        }
                        .buttonStyle(.borderless)
                        .help("复制当前选中风格")

                        Spacer()

                        Button {
                            if let current = selectedEditingStyle, appState.completionSettings.styles.count > 1 {
                                appState.deleteCompletionStyle(current.id)
                                editingStyleID = appState.completionSettings.activeStyle.id
                            }
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 11))
                        }
                        .buttonStyle(.borderless)
                        .disabled(appState.completionSettings.styles.count <= 1)
                        .help("删除选中风格")
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                }
                .frame(minWidth: 185, maxWidth: 215)

                // 右侧风格属性编辑表单
                if let style = selectedEditingStyle {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            HStack {
                                Text(style.name)
                                    .font(.system(size: 14, weight: .semibold))
                                if style.id == appState.completionSettings.activeStyle.id {
                                    Text("当前生效")
                                        .font(.system(size: 10.5, weight: .medium))
                                        .foregroundStyle(.green)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(Color.green.opacity(0.12), in: Capsule())
                                } else {
                                    Button("设为当前风格") {
                                        appState.selectCompletionStyle(style.id)
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                }
                                Spacer()
                            }

                            VStack(alignment: .leading, spacing: 5) {
                                Text("风格名称")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                TextField("例如：技术博客 / 英文润色 / 批判反问", text: styleBinding(style, keyPath: \.name))
                                    .textFieldStyle(.roundedBorder)
                            }

                            VStack(alignment: .leading, spacing: 5) {
                                Text("一句话简介")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                TextField("说明该风格适合什么写作场景", text: styleBinding(style, keyPath: \.summary))
                                    .textFieldStyle(.roundedBorder)
                            }

                            VStack(alignment: .leading, spacing: 5) {
                                Text("补全指令（Prompt）")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                TextEditor(text: styleBinding(style, keyPath: \.systemInstruction))
                                    .font(.system(size: 12.5))
                                    .frame(minHeight: 92)
                                    .padding(6)
                                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                                    )
                            }

                            HStack(spacing: 16) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("单次最大补全字数：\(style.maxCharacters) 字")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Slider(
                                        value: Binding(
                                            get: { Double(style.maxCharacters) },
                                            set: { val in updateStyle(style.id) { $0.maxCharacters = Int(val) } }
                                        ),
                                        in: 20...300,
                                        step: 5
                                    )
                                }

                                VStack(alignment: .leading, spacing: 4) {
                                    Text(String(format: "发散度（Temperature）：%.2f", style.temperature))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Slider(
                                        value: Binding(
                                            get: { style.temperature },
                                            set: { val in updateStyle(style.id) { $0.temperature = val } }
                                        ),
                                        in: 0.05...0.85,
                                        step: 0.05
                                    )
                                }
                            }

                            Toggle("结合本地历史随记与已有笔记标题（Harness 记忆增强）", isOn: Binding(
                                get: { style.useVaultMemory },
                                set: { val in updateStyle(style.id) { $0.useVaultMemory = val } }
                            ))
                            .font(.system(size: 12))

                            Text("配置自动保存在 Vault 的 policy/completion_styles.json，支持跨设备纯文本同步与外部编辑。")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        .padding(18)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }

    private var selectedEditingStyle: CompletionStyleProfile? {
        appState.completionSettings.styles.first(where: { $0.id == editingStyleID })
            ?? appState.completionSettings.activeStyle
    }

    private func styleBinding<T>(_ style: CompletionStyleProfile, keyPath: WritableKeyPath<CompletionStyleProfile, T>) -> Binding<T> {
        Binding(
            get: {
                (appState.completionSettings.styles.first(where: { $0.id == style.id }) ?? style)[keyPath: keyPath]
            },
            set: { newVal in
                updateStyle(style.id) { $0[keyPath: keyPath] = newVal }
            }
        )
    }

    private func updateStyle(_ id: String, mutate: (inout CompletionStyleProfile) -> Void) {
        appState.updateCompletionSettings { settings in
            if let idx = settings.styles.firstIndex(where: { $0.id == id }) {
                mutate(&settings.styles[idx])
            }
        }
    }

    private func syncTokenInputFields() {
        maxPromptTokensText = "\(appState.completionSettings.maxPromptTokens)"
        maxOutputTokensText = appState.completionSettings.maxOutputTokens > 0
            ? "\(appState.completionSettings.maxOutputTokens)"
            : ""
    }

    // MARK: - 3. 语义向量检索配置

    private var embeddingsTab: some View {
        Form {
            Section("语义向量引擎（Hybrid RRF 混合检索）") {
                Picker("向量后端", selection: Binding(
                    get: { appState.routerConfig.embeddingBackend },
                    set: { backend in
                        // 远程：只切换后端，不自动发送。本机 Apple NL / loopback Ollama 可静默补齐。
                        appState.routerConfig.embeddingBackend = backend
                        appState.persistRouterConfig()
                        Task {
                            await appState.refreshEmbeddingStats()
                            if !CloudEmbeddingSendGate.requiresExplicitConsent(config: appState.routerConfig) {
                                await appState.backfillEmbeddingsSilently()
                            }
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
                    TextField("Ollama 服务地址", text: Binding(
                        get: { appState.routerConfig.ollamaBaseURL },
                        set: {
                            appState.routerConfig.ollamaBaseURL = $0
                            appState.persistRouterConfig()
                        }
                    ))
                    Text(
                        CloudEmbeddingSendGate.isLoopbackServiceURL(appState.routerConfig.ollamaBaseURL)
                            ? "本机 Ollama（localhost）无需额外授权。推荐：ollama pull nomic-embed-text"
                            : "远程 Ollama 会把随记正文发到该地址，须在下方明确授权。"
                    )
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

            if CloudEmbeddingSendGate.requiresExplicitConsent(config: appState.routerConfig) {
                Section("远程向量发送授权") {
                    let draft = CloudEmbeddingConsent(
                        destinationFingerprint: appState.cloudEmbeddingDestination.fingerprint,
                        vaultPath: appState.vaultPath,
                        allowQueryEmbed: appState.cloudEmbeddingAuthorizeQuery,
                        allowNewEntryIndexing: appState.cloudEmbeddingAuthorizeNewEntries,
                        allowHistoryBackfill: appState.cloudEmbeddingAuthorizeHistory
                    )
                    let prompt = CloudEmbeddingSendGate.authorizationPrompt(
                        config: appState.routerConfig,
                        scopes: draft
                    )
                    LabeledContent("目标服务") {
                        Text(prompt.service)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                    }
                    Text(prompt.dataSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(prompt.scopeSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if appState.hasValidCloudEmbeddingConsent, let consent = appState.cloudEmbeddingConsent {
                        let scopes = [
                            consent.allowQueryEmbed ? "云端查询" : nil,
                            consent.allowNewEntryIndexing ? "新随记向量化" : nil,
                            consent.allowHistoryBackfill ? "历史补建" : nil
                        ].compactMap { $0 }
                        Text(scopes.isEmpty
                             ? "已授权当前资料库，但未开启任何发送用途。"
                             : "已授权：\(scopes.joined(separator: "、"))。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("取消授权", role: .destructive) {
                            appState.revokeCloudEmbeddingConsent()
                        }
                    } else {
                        Toggle("授权云端语义查询", isOn: $appState.cloudEmbeddingAuthorizeQuery)
                        Toggle("授权新随记向量化", isOn: $appState.cloudEmbeddingAuthorizeNewEntries)
                        Toggle("授权历史随记补建", isOn: $appState.cloudEmbeddingAuthorizeHistory)
                        Button("明确授权并开始") {
                            appState.authorizeCloudEmbedding(
                                allowQueryEmbed: appState.cloudEmbeddingAuthorizeQuery,
                                allowNewEntryIndexing: appState.cloudEmbeddingAuthorizeNewEntries,
                                allowHistoryBackfill: appState.cloudEmbeddingAuthorizeHistory
                            )
                        }
                        .buttonStyle(.borderedProminent)
                        Text("普通 ⌘K 始终只走本机关键词。切换资料库或更换模型/服务地址后需重新确认。")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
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
                    .disabled(appState.isBackfillingEmbeddings || appState.needsCloudEmbeddingConsent)

                    Button("重新建立全部索引") {
                        Task { await appState.rebuildAllEmbeddings() }
                    }
                    .disabled(appState.isBackfillingEmbeddings || appState.needsCloudEmbeddingConsent)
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
                if appState.searchIndexNeedsRebuild {
                    Text("索引暂不可用，当前按随记原文查找。可尝试重建索引。")
                        .foregroundStyle(.secondary)
                } else if appState.isSearchIndexTemporary {
                    Text("磁盘索引暂不可用。本次使用临时索引，随记仍保存到资料库。")
                        .foregroundStyle(.secondary)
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
                Text("开启后，这台 Mac 会在本机缓存建索引。同步资料库时，可排除以前留在库里的索引文件 index.sqlite。")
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

            Section("本地 MCP 服务（接入外部 AI 助手）") {
                Text("暴露 6 项受控本地工具：混合检索、列出/只读笔记、追加不可变随记、以及向受保护笔记提交行内修改建议（严守安全阀，绝不直接覆写原文）。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let command = mcpClientCommand() {
                    Button("复制 MCP 客户端配置 JSON") {
                        copyMCPConfiguration(command)
                    }
                } else {
                    Text("此应用包缺少 MCP 程序。请使用包含 MCP 的 HarnessNotes 安装包。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("示例数据") {
                Button("加载示例数据") {
                    Task { await appState.loadDemoVault() }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func mcpClientCommand() -> MCPClientCommand? {
        var args = ["--vault", appState.vaultPath]
        if appState.useExternalCacheIndex {
            args.append("--external-cache-index")
        }

        if let executable = Bundle.main.url(forAuxiliaryExecutable: "harness-mcp"),
           FileManager.default.isExecutableFile(atPath: executable.path) {
            return MCPClientCommand(command: executable.path, args: args)
        }

        #if DEBUG
        let package = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Packages/HarnessCore", isDirectory: true)
        if FileManager.default.fileExists(atPath: package.appendingPathComponent("Package.swift").path) {
            return MCPClientCommand(
                command: "/usr/bin/swift",
                args: ["run", "--package-path", package.path, "harness-mcp"] + args
            )
        }
        #endif

        return nil
    }

    private func copyMCPConfiguration(_ command: MCPClientCommand) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(["mcpServers": ["harness-notes": command]]) else {
            appState.showToast("无法生成 MCP 配置 JSON")
            return
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let copied = pasteboard.setString(String(decoding: data, as: UTF8.self), forType: .string)
        appState.showToast(copied ? "已复制本地 MCP 配置 JSON" : "无法写入剪贴板")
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
