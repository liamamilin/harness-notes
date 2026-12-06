# 02. 系统技术架构与数据规范设计

> **可验证基准日期**：2026-12-06（与当前仓库 45 个 Swift 源码文件及 18/18 通过单测完全对齐）。

---

## 1. 整体分层架构

```mermaid
flowchart TB
    subgraph UI["表现层 · macOS Native (SwiftUI + AppKit · 19 Files)"]
        Chrome["2 层极简浏览器壳\n(多标签+会话恢复 / 书签分组 / ⌘K / Zen)"]
        Canvas["Main Pane 纯净纸张\n(统一 Markdown 编辑器 / 实时语法隐藏 / 幽灵字补全 / 行内修改建议 / Mermaid)"]
        SidePanel["右侧 Harness AI 侧边栏\n(显式共享胶囊 / @跨文档引用 / 多会话 / 自动与仅对话模式 / 来源 / 偏好)"]
        HUD["Quick Capture 浮窗 (NSPanel)\n+ MenuBarExtra + Settings (⌘,)"]
    end

    subgraph Kernel["Harness 编排与推理内核 · Swift 6 Actors (HarnessCore · 24 Files)"]
        Agent["AgentHarnessEngine\n15 项受控应用工具多步循环"]
        Complete["InlineCompletionEngine + Cache\n双语 FIM 补全 / LRU 前缀缓存 / 风格管理"]
        Ingest["IngestionActor\n0延迟落盘 + FTS5 + 异步 Embedding"]
        Garden["GardeningActor\n定时/定量/手动整理 + 主题 + 思考提醒 + 自动建议"]
        Compiler["ViewCompilerActor\n混合召回 + AI 视图 + 视图调整 + 精准替换 Diff"]
        Router["ModelRouter\nOpenCode Go (auto-free) / Ollama / OpenAI / Anthropic / Gemini + Apple NL"]
    end

    subgraph Storage["Event-Sourced 本地透明存储 (~/Documents/HarnessVault)"]
        Raw["raw/YYYY-MM.jsonl + assets/\n[只增不改 · 随记真相源]"]
        Anchors["anchors/*.md + .anchors.json + .history/\n[受保护笔记 · sourceRawEntryID · 40 版本快照]"]
        Compiled["compiled/topics & insights & views & proposals\n+ drafts.json + chat_sessions.json + workspace_tabs.json"]
        Policy["policy/constitution.yaml + bookmarks.json\n+ completion_styles.json + steering_history.jsonl"]
        SQLite["index.sqlite (可迁至本机 Caches)\nGRDB + FTS5 + Accelerate SIMD entry_vectors"]
    end

    UI --> Kernel
    Kernel --> Storage
```

---

## 2. 工程目录与模块边界（已验证源码清单）

采用 **双层解耦结构**：
- **`Packages/HarnessCore`**（纯 Swift 6 Package，依赖 `GRDB.swift` 7.12.1，不依赖 AppKit / SwiftUI，共 25 个核心源码文件 + `HarnessMCPServer` stdio 入口）：
  - `Models/`：`CoreModels.swift`（`RawEntry`、`AnchorDocument` 含 `sourceRawEntryID`、`AnchorSnapshot`、`DiffHunk`、`ChangeProposal`、`UserPolicy`、`ViewIntent`、`SteeringDiff`、`SearchHit`、`TopicCluster`、`SocraticInsight`、`GardeningRunReport`、`CompletionStyleProfile`、`CompletionSettings` 含 `enableVaultMemorySearch` 默认 `false`）
  - `Storage/`：`VaultManager.swift`、`RawStreamStore.swift`、`DatabaseManager.swift`、`AnchorStore.swift`、`PolicyStore.swift`、`BookmarkStore.swift`（含 `BookmarkFolder.parentID` 多级虚拟嵌套与防成环校验）、`DraftStore.swift`、`AssetStore.swift`、`VaultFileWatcher.swift`（`FSEvents`）、`MarkdownTransfer.swift`
  - `LLM/`：`LLMProvider.swift`（含 `FIMCompletionProvider` 协议与 `LLMRequestOptions.maxTokens`）、`OpenCodeGoProvider.swift`、`OllamaProvider.swift`（`/api/generate` FIM + `think: false`）、`CloudLLMProviders.swift`、`AppleNLEmbeddingProvider.swift`、`KeychainStore.swift`、`ModelRouter.swift`
  - `Engine/`：`IngestionActor.swift`、`ViewCompilerActor.swift`、`GardeningActor.swift`、`AgentHarnessEngine.swift`、`InlineCompletionEngine.swift`（含双语识别、流式 `onPartial` 渐显、`isWordContinuationScalar` 词中守卫与 `InlineCompletionCache` actor）、`DemoVaultSeeder.swift`
  - `MCP/`：`MCPServerEngine.swift`（JSON-RPC 2.0 协议路由 + 6 项受控本地工具与 Resources）+ `Sources/HarnessMCPServer/main.swift`（`harness-mcp` stdio 可执行入口）
  - `Tests/HarnessCoreTests/HarnessCoreTests.swift`（18 项 Swift Testing 单测全绿）
- **`HarnessNotesApp`**（macOS App Target，关闭 App Sandbox 以自由读写用户本地 Vault，共 19 个源码文件）：
  - 根状态与入口：`HarnessNotesApp.swift`、`AppState.swift`（`@MainActor @Observable`）
  - `AppKit/`：`MarkdownEditorView.swift`（统一高级编辑器 + 行内幽灵字渲染）、`LiveMarkdownStyler.swift`（实时排版与非当前行语法隐藏）、`QuickCapturePanel.swift`
  - `Views/`：`RootShellView.swift`、`StreamComposerView.swift`、`AnchorReviewView.swift`、`RawArchiveView.swift`、`DynamicViewCanvas.swift`、`AISidePanelView.swift`、`EditorOverlays.swift`、`MermaidDiagramView.swift`、`GardeningHubView.swift`、`BookmarksManagerView.swift`、`CommandPaletteView.swift`、`PolicyConstitutionView.swift`、`SettingsView.swift`、`HarnessTheme.swift`

---

## 3. 本地 Vault 文件系统规范（透明、可读、可备份）

```text
~/Documents/HarnessVault/
├── raw/                             # [不可变真相源] Append-Only，严禁修改/删除
│   ├── 2026-12.jsonl                # 按月分片，每行一条 ISO8601 JSON (RawEntry)
│   └── assets/YYYY-MM/              # 粘贴/拖拽图片附件，Markdown 相对路径引用
├── anchors/                         # [人类主权区] 标准 Markdown，兼容任何外部编辑器
│   ├── .anchors.json                # 笔记清单（id、title、isLocked、sourceRawEntryID、updatedAt）
│   ├── .history/<anchorID>.json     # 自动版本快照（每次保存/接受建议留档，上限 40 份）
│   └── *.md                         # 受保护笔记正文
├── compiled/                        # [可重建衍生层与工作区会话]
│   ├── topics/                      # GardeningActor 生成的自动主题
│   ├── insights/                    # 思考提醒卡片
│   ├── views/views.json             # AI 视图缓存（ViewIntent）
│   ├── proposals.json               # 待审修改建议（ChangeProposal + DiffHunk）
│   ├── gardening_runs.json          # AI 整理运行记录与统计
│   ├── drafts.json                  # 写作页未提交草稿防丢暂存
│   ├── chat_sessions.json           # AI 侧边栏近 30 组历史对话
│   └── workspace_tabs.json          # 打开的标签页与当前激活页会话恢复
├── policy/                          # [AI 偏好、书签与补全风格 · 重新整理时保留]
│   ├── constitution.yaml            # 人类可读 YAML（归类/风格/整理节奏）
│   ├── bookmarks.json               # 多级嵌套虚拟书签分组（parentID）与收藏快捷方式
│   ├── completion_styles.json       # 行内幽灵字补全触发设置（含记忆检索开关）与自定义风格列表
│   └── steering_history.jsonl       # Append-Only 视图调整演化日志
└── index.sqlite                     # [可重建衍生索引] GRDB + FTS5 + entry_vectors BLOB
```

> **跨设备同步友好模式（已实现）**：在「设置 → 数据与同步」开启后，`index.sqlite` 自动移至本机 `~/Library/Caches/HarnessNotes/<vault-hash>/index.sqlite`，Vault 目录内 100% 为纯文本文件，放入 iCloud Drive / Git / Syncthing 零 SQLite 锁冲突。

---

## 4. SQLite Schema（`DatabaseManager.swift` 已实装）

| 表名 | 用途 | 状态 |
| :--- | :--- | :--- |
| `raw_entries` | `raw/*.jsonl` 结构化只读镜像（`id`, `created_at`, `content`, `source`, `metadata_json`） | **已实现** |
| `raw_entries_fts` | FTS5 虚拟表（`unicode61` 分词 + 中文 `LIKE` 补充回退） | **已实现** |
| `entry_embeddings_meta` | 记录向量化模型、维度与更新时间（切换 Embedding 后端自动检测重算） | **已实现** |
| `entry_vectors` | 单文件 SQLite `Float32` BLOB + L2 范数，配合 Apple Accelerate `vDSP_dotpr` SIMD 加速余弦近邻与 RRF 混合融合 | **已实现** |

---

## 5. 核心关键流程

### 流程 A：受保护笔记行内修改建议安全阀

```mermaid
sequenceDiagram
    actor User as 用户
    participant UI as 受保护笔记纸张 + AI 栏
    participant Agent as AgentHarnessEngine / ViewCompilerActor
    participant Store as AnchorStore
    participant Disk as anchors/*.md + .history/

    User->>UI: 提出修改/润色要求（侧边栏或选中悬浮条）
    UI->>Agent: propose_anchor_edit(title, instruction)
    Note over Agent: 严禁直接覆写 locked 笔记<br/>生成结构化 JSON replace/append DiffHunk
    Agent->>Store: submitProposal(ChangeProposal + DiffHunks[])
    Store-->>UI: 返回待审修改建议（原 .md 零改动）
    UI-->>User: 就地渲染红删绿增 Diff 块（支持 ⌥↑/⌥↓ 跳转）
    User->>UI: 点击「接受」/「编辑后再接受」/「拒绝」
    alt 接受或编辑后接受
        UI->>Store: acceptHunk(proposalID, hunkID, editedProposedText)
        Store->>Disk: 先写快照至 .history/，再精准合并入 .md
    else 拒绝
        UI->>Store: rejectHunk(proposalID, hunkID)
        Note over Disk: 原文档零修改
    end
```

### 流程 B：行内幽灵字补全零污染管线

```mermaid
sequenceDiagram
    actor User as 用户
    participant TV as HarnessTextView (AppKit)
    participant State as AppState
    participant Engine as InlineCompletionEngine
    participant Fast as fastRoute (OpenCode Go / Ollama)

    User->>TV: 停顿 ≥debounceMs（或主动按 ⌥Tab）
    Note over TV: 检查 !hasMarkedText()、无浮窗冲突、非词中（isWordContinuationScalar）
    TV->>State: requestInlineCompletion(prefix, suffix, title, manual)
    alt 自动触发且命中 InlineCompletionCache（精确/前缀续接）
        State-->>TV: 0ms / 0 Token 直接返回缓存续写
    else 未命中或手动 ⌥Tab
        opt enableVaultMemorySearch == true && style.useVaultMemory
            State->>State: 本地 Accelerate 向量召回 2-3 条相关随记 (<2ms)
        end
        State->>Engine: complete(request, activeStyle, fastRoute)
        Note over Engine: 自动识别中/英文 + 按 maxPromptTokens 裁剪 + disableThinking: true
        Engine->>Fast: 流式请求（maxOutputTokens 可选 + 短 maxChars 提前截断 + 清洗重叠前文）
        Fast-->>State: 返回纯净续写文本并写入 LRU 缓存
        State-->>TV: 交付幽灵字
    end
    TV-->>User: 纯绘制层 draw() 渲染（无遮挡时行内折行，有遮挡时下方浮卡）
    User->>TV: Tab 全接 / ⌘→ 逐句 / Esc 忽略
```

---

## 6. 已定稿的关键技术决策

1. **原生 Markdown 编辑器（`LiveMarkdownStyler` 替代 `swift-markdown-engine`）**：
   - 经 M4 实测评估，`nodes-app/swift-markdown-engine` 处于 0.1.0 alpha 且面向 Swift 5.9+，与 Swift 6.4 存在兼容风险；因此改为基于原生 AppKit `NSTextView` 自研 `LiveMarkdownStyler` + `HarnessTextView`，已完整实现非当前行隐藏语法、中文 IME `hasMarkedText()` 保护、无 Undo 污染渲染、纯绘制层幽灵字与 Apple Writing Tools，同时保持 `MarkdownEditorView` 视图封装稳定。
2. **本地向量检索（Accelerate SIMD → 未来按需 `sqlite-vec`）**：
   - 当前单文件 SQLite `entry_vectors` + Apple Accelerate `vDSP_dotpr` SIMD 精确余弦检索在万级随记下亚毫秒级响应且零 C 扩展冲突；未来十万级以上可保持 `DatabaseManager` 接口不变无缝切入 `sqlite-vec`。
3. **跨模型通用工具调用（`AgentHarnessEngine`）**：
   - 鉴于免费模型（如 OpenCode Go `iceman-contributor-free`）与本地小模型对厂商原生 OpenAI `tools` 参数支持度参差不齐，采用统一 `<tool_call>` JSON 协议 + 多步观察反馈 + 实时标签剥离，确保全平台模型均可稳定驱动 15 项应用工具。
4. **Swift 6 严格并发护栏**：
   - 所有文件存储、SQLite、向量检索与网络流式调用全部封装于 `actor` 与 `Sendable` 类型中，`@MainActor` 专职 UI 状态与绘制。
5. **行内补全低 Token 与低延迟管线（FIM + LRU 缓存 + 记忆检索默认关闭）**：
   - 补全输入 Token 占比远高于输出，因此采用「自适应前缀窗口（500/900 字符）+ `enableVaultMemorySearch` 默认关闭 + 前端 32 条 LRU/前缀续接缓存 + `FIMCompletionProvider`（Ollama `/api/generate` 关闭思考链 `think: false`）」组合，兼顾中英文续写质量与极低 Token 消耗。
6. **macOS 原生书签拖拽与级联 `NSMenu`**：
   - SwiftUI `Menu` / `Button` 在 macOS 上会吞掉鼠标拖拽手势导致 `.draggable` 失效；书签栏分组与书签管理树统一采用纯布局视图 + `.onTapGesture` 唤起原生级联 `NSMenu`（`BookmarkNSMenuPresenter`），同时保留原生 `.draggable` 与 `.dropDestination` 体验。
