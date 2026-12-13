# 03. 分阶段研发路线图、缺陷清零台账与验收标准

> **可验证基准日期**：2026-12-07（`./scripts/verify.sh` 4 步全绿：`HarnessCore` 单测 **44/44 全部通过**（`HarnessCoreTests` 23 + `WorkspaceStateRegressionTests` 21）、`harness-mcp` 构建与 MCP stdio 冒烟通过、`HarnessNotes.app` Debug 构建 **BUILD SUCCEEDED**）。

---

## 0. 当前进展总览

- **Milestone 1（原型收口与纯净写作闭环）**：✅ 已完成
- **Milestone 2（本地语义混合检索与多模型双轨路由）**：✅ 已完成
- **Milestone 3（后台自主整理与认知演化闭环）**：✅ 已完成
- **Milestone 4（行内修改建议精修、版本历史、热监听、Mermaid 与导入导出）**：✅ 已完成
- **Milestone 4.5（深度写作体验 Phase A/B + OpenCode Go + 15 工具 Harness Agent + 问问 Gemini 侧边栏 + 行内幽灵字补全）**：✅ 已完成
- **术语收束与文档治理**：✅ 已完成（[04_TERMINOLOGY_GUIDE.md](./04_TERMINOLOGY_GUIDE.md)、[README.md](../README.md)、旧 v1 蓝图已归档至 [docs/archive/ARCHIVE_INDEX.md](./archive/ARCHIVE_INDEX.md)）
- **Milestone 5（本地 MCP Server、零 Token 相关旧记录轻提示、补全实测仪与隐式偏好演化、外部捕捉与语音速记）**：✅ 核心与语音速记已验。系统快捷指令执行仍待 Apple Team ID，MLX Swift 为可选项。
- **Milestone 5.5（写作精修增量：外部 `.md` 原位编辑、编辑/分屏/阅读三态、文字来源标注、剪贴板结构化摘录、行级与表格快捷编辑）**：✅ 已完成
- **工程治理（`AppState` / `MarkdownEditorView` 按职责拆分、`HarnessCore/Workspace` 状态机下沉、21 条 P0 回归单测、`scripts/verify.sh` 回归门禁）**：✅ 已完成

### 已清零的历史缺陷台账

| ID | 位置 | 现象与根因 | 状态 |
| :--- | :--- | :--- | :--- |
| **BUG-01** | 顶部标签栏左上角 | macOS 红黄绿窗口按钮与标签栏上下错位 | ✅ 已修复 |
| **BUG-02** | 书签栏管理 | 误将新建空文档放在书签栏；缺少分组与管理 | ✅ 已重构为书签分组 + `⌘D` 浮窗 + 书签管理 |
| **BUG-03** | 顶部 `+` 新建标签 | 点击 `+` 未开启独立草稿写作页 | ✅ 已修复（多写作页独立草稿） |
| **BUG-04** | AI 视图持久化 ID | 编译与重编时产生重复条目 | ✅ 已修复 |
| **BUG-05** | `⌘K` 命令栏键盘导航 | 缺少 `↑ / ↓` 高亮与滚动 | ✅ 已修复 |
| **BUG-06** | 写作草稿防丢 | 未提交草稿重启丢失 | ✅ 已修复（`DraftStore` + 切出/退出强落盘） |
| **BUG-07** | 浅色模式灰暗 | `underPageBackgroundColor` 在浅色模式下发泥灰 | ✅ 已修复（`HarnessTheme` 动态表面色） |
| **BUG-08** | 中文输入法组词丢失 | 组词期间 `textViewDidChangeSelection` 触发 SwiftUI 重绘覆写 `textView.string` 且标题回车残留粗体 | ✅ 已修复（三处 `hasMarkedText()` 守卫 + `typingAttributes` 重置） |
| **BUG-09** | 重启后标签页重置 | 重启 App 后仅打开空白写作页，未恢复上次打开的笔记标签 | ✅ 已修复（`compiled/workspace_tabs.json` Chrome 级会话恢复） |
| **BUG-10** | 随记升级后关系不明 | 随记转为笔记并改名后，随记页仍显示「转为笔记」且易重复创建 | ✅ 已修复（`sourceRawEntryID` 双向关联 + 实时同步绿色跳转胶囊） |
| **BUG-11** | 自动保存反复弹窗 | 编辑受保护笔记自动保存时反复触发「已更新书签名称」Toast | ✅ 已修复（标题未变化早返回 + `syncAnchorTitleEverywhere` 静默更新） |
| **BUG-12** | 书签栏拉高与拖拽失效 | 占位容器撑高书签栏，且 SwiftUI `Menu`/`Button` 吞掉拖拽手势 | ✅ 已修复（固定 32pt 高度 + 纯布局视图 `.draggable` + 原生级联 `NSMenu`） |
| **BUG-13** | 补全风格重启回退默认 | 切换补全风格后磁盘写入静默失败导致重启回退默认风格 | ✅ 已修复（`UserDefaults` 镜像 `activeStyleID` + 写盘失败显性报错） |
| **BUG-14** | 幽灵字折行与英文截断 | 长句补全行尾无遮挡时仍弹下方浮卡，且中英文字数预算失衡 | ✅ 已修复（无遮挡行内自然折行流 + 双语自动识别与 `2.4x` 英文预算） |

---

## 1. 分阶段研发路线图（Milestones）

### Milestone 1：原型收口与纯净写作闭环 ✅
- [x] 修复 **BUG-01 ~ BUG-07**，建立浅/深色 `HarnessTheme` 与完整书签分组系统。
- [x] 支持附件图片粘贴/拖拽归档（`raw/assets/YYYY-MM/`）与右侧 AI 栏 `[#N]` 可点击引用来源气泡。
- [x] 完成术语收束规范（[04_TERMINOLOGY_GUIDE.md](./04_TERMINOLOGY_GUIDE.md)）。

### Milestone 2：混合语义检索与多模型双轨路由 ✅
- [x] 落地单文件 SQLite `entry_vectors` + Apple Accelerate `vDSP_dotpr` SIMD 精确余弦检索 + RRF 混合融合。
- [x] 内置零配置离线 macOS `NaturalLanguage` 语义向量 + Ollama / OpenAI / Gemini Embedding。
- [x] 接入 OpenAI / Anthropic / Gemini / OpenAI-Compatible + macOS Keychain + 主力/轻量双轨路由 + 同步友好缓存模式。

### Milestone 3：后台自主整理（`GardeningActor`）与认知演化闭环 ✅
- [x] 三重触发（定时 / 累积新随记 / 手动）生成自动主题、思考提醒与受保护笔记自动修改建议。
- [x] 一键「重新整理全部」与整理观测面板（[GardeningHubView.swift](../HarnessNotesApp/Views/GardeningHubView.swift)）。

### Milestone 4：行内审阅精修、版本历史、热监听与外部互通 ✅
- [x] 结构化 JSON 段级精准红删绿增替换（`replace` / `append`）、「编辑后再接受」、`⌥↑` / `⌥↓` 逐块跳转。
- [x] 受保护笔记版本历史（`anchors/.history/<id>.json`，近 40 个快照，预览与一键无损恢复）。
- [x] 评估 `swift-markdown-engine` 后改用原生 AppKit `LiveMarkdownStyler` 实时排版 + Apple Writing Tools。
- [x] 离线原生 SwiftUI Mermaid 图表渲染（[MermaidDiagramView.swift](../HarnessNotesApp/Views/MermaidDiagramView.swift)）。
- [x] `FSEvents` 外部文件热监听（[VaultFileWatcher.swift](../Packages/HarnessCore/Sources/HarnessCore/Storage/VaultFileWatcher.swift)）与 Markdown 批量导入/导出（[MarkdownTransfer.swift](../Packages/HarnessCore/Sources/HarnessCore/Storage/MarkdownTransfer.swift)）。

### Milestone 4.5：深度写作体验 + OpenCode Go + 应用内 Harness Agent + 幽灵字补全 ✅
- [x] **写作体验 Phase A/B**：统一 `MarkdownEditorView` 内核、智能列表/待办续行、格式化快捷键、`⌘F`/`⌥⌘F` 查找替换、`/` 斜杠命令、选中悬浮工具条 + 选中即 AI、编辑态内联图片画廊与灯箱、非当前行隐藏语法符号、段落专注模式、打字机居中滚动、浮动大纲目录（`⌘⇧O`）、纯净写作模式（`⌘⇧\`）、`[[` 双向笔记引用与 `#` 标签自动补全。
- [x] **随记体验与双向关联**：点击随记展开阅读详情、一键转为受保护笔记/继续写、`sourceRawEntryID` 实时关联胶囊与防重复创建。
- [x] **OpenCode Go 免费模型原生接入**：[OpenCodeGoProvider.swift](../Packages/HarnessCore/Sources/HarnessCore/LLM/OpenCodeGoProvider.swift) 自动读取密钥、支持 `auto-free` 实时探测免费模型与自动容灾，设为默认主力/轻量轨。
- [x] **15 工具应用内 Harness Agent + Chrome「问问 Gemini」侧边栏**：[AgentHarnessEngine.swift](../Packages/HarnessCore/Sources/HarnessCore/Engine/AgentHarnessEngine.swift) 跨模型多步工具调用、显式共享当前页胶囊、`@` 跨文档/书签分组提及、多会话历史（`compiled/chat_sessions.json`）、`自动 / 仅对话` 模式切换、动态页面感知推荐与 Agent 操作脉冲发光边框。
- [x] **Chrome 式多级虚拟嵌套书签与原生拖拽**：`BookmarkFolder.parentID` 多级嵌套（防成环校验）、书签栏原生级联 `NSMenu`、书签栏与书签管理页全流程拖拽（排序/入组嵌套/面包屑与顶层移出）、AI 侧边栏 `@分组` 递归展开。
- [x] **行内幽灵字补全（Inline Ghost Text）与双语低 Token 管线**：[InlineCompletionEngine.swift](../Packages/HarnessCore/Sources/HarnessCore/Engine/InlineCompletionEngine.swift)、无遮挡行内自然折行幽灵字（停顿自动 + 词中防误触 + `⌥Tab` 手动 + `Tab` 全接 + `⌘→` 逐句 + `Esc` 忽略）、中英文自动识别、`FIMCompletionProvider`（Ollama `/api/generate` + `think: false`）、前端 `InlineCompletionCache`（LRU + 前缀续接）、默认关闭的「补全时启用记忆向量检索」全局开关、4 套内置风格与双重持久化。
- [x] **Chrome 级打开标签页会话恢复**：`compiled/workspace_tabs.json` 持久化与切出/退出强落盘。

---

### Milestone 5：开放生态、轻记忆提示与多形态认知入口 ✅（核心已落地）
- [x] **本地 MCP Server（`harness-mcp`）**：[MCPServerEngine.swift](../Packages/HarnessCore/Sources/HarnessCore/MCP/MCPServerEngine.swift) + [main.swift](../Packages/HarnessCore/Sources/HarnessMCPServer/main.swift)，基于 stdio JSON-RPC 2.0 暴露 6 项受控工具与 Resources，设置页支持一键复制配置 JSON。
- [x] **写作时「历史相关随记」零 Token 轻提示**：复用本地 Accelerate SIMD + FTS5（`<2ms`、0 Token），在写作页与笔记编辑态底栏克制展示 `💡 N 条相关旧记录` 胶囊，支持点击打开、插入引用与一键拉入 AI。
- [x] **补全实测观测仪与隐式偏好演化**：记录最近 30 次补全耗时/缓存命中率/估算 Token（设置页可横向对比）；「AI 偏好」页自动从拒绝修改建议与高频视图调整中提炼规则建议，一键采纳写入 `constitution.yaml`。
- [x] **外部捕捉入口**：原生 `AppIntents` 注册「存入 HarnessNotes 随记」「搜索 HarnessNotes 知识库」至 Apple Shortcuts 与 Spotlight；菜单栏与 `⌥⇧⌘V` 支持一键剪贴板存随记。
- [x] **语音速记转写**：快速记录浮窗可按需录音、选择普通话或英语在设备端转写、停止后编辑并保存。权限异常时可改用文字输入，离开窗口立即停止录音。
- [ ] **MLX Swift 纯本地端侧推理**（低优先级）。有明确的无需 Ollama 进程且需在应用内运行模型的需求时再投入。

### Milestone 5.5：写作精修增量 ✅
- [x] **外部 `.md` 原位编辑**：`⌘O` / Finder「打开方式」/ `open -a HarnessNotes` 打开任意本地 Markdown，复用主窗口以「外部文件（原位编辑）」标签打开，停顿 600ms 自动写回原路径（`⌘S` 立即保存），不在 `anchors/` 生成副本；同一文件重复打开复用标签。
- [x] **编辑 / 分屏 / 阅读三态**：外部文件顶栏三态切换，渲染区可勾选待办复选框与一键复制代码块；受保护笔记提供「阅读」开关与「分屏渲染预览（含 Mermaid 图表）」。
- [x] **文字来源标注（作者归属追踪）**：[TextAuthorshipTracker.swift](../Packages/HarnessCore/Sources/HarnessCore/Engine/TextAuthorshipTracker.swift) 会话级记录 AI 生成与粘贴文字区间（紫色 / 青色细下划线），`Aa` 浮窗开关并统计字数，不写入 `.md`。
- [x] **剪贴板结构化摘录**：[ClipboardClippingFormatter.swift](../Packages/HarnessCore/Sources/HarnessCore/Engine/ClipboardClippingFormatter.swift) 在 `⌥⇧⌘V` 剪贴板含网页 URL 时整理为「标题、链接、日期、引用原文」固定形状随记。
- [x] **行级与表格快捷编辑**：`⌥↑` / `⌥↓` 移动行、`⌘⇧D` 复制行、括号引号自动成对与成对删除；表格 `Tab` / `⇧Tab` 跳格、行尾 `↩` 新增同列数空行。
- [x] **来路与双链增强**：[WikiLinkParser.swift](../Packages/HarnessCore/Sources/HarnessCore/Engine/WikiLinkParser.swift) 支持 `[[标题|显示名]]` / `[[标题#小节]]`；受保护笔记底部「来路」汇总源随记、`[[ ]]` 反向链接与提及它的随记。

### 工程治理：模块化拆分与回归门禁 ✅
- [x] **`AppState` 按领域拆分**（`a597935`）：主文件保留状态声明，行为拆入 [HarnessNotesApp/State/](../HarnessNotesApp/State/) 7 个 `AppState+*.swift` 扩展（Bootstrap / Navigation / Bookmarks / Completion / AIAndTools / HarnessTools / AnchorsAndGardening），零行为变更。
- [x] **`MarkdownEditorView` 按职责拆分**（`3ea0ba8`）：`HarnessTextView` 本体、输入快捷键、编辑与 IO、Representable 协调器拆入 [HarnessNotesApp/AppKit/Editor/](../HarnessNotesApp/AppKit/Editor/) 4 个文件，零行为变更。
- [x] **工作区状态机下沉与 P0 回归**（`ed1c19e`）：标签页（`WorkspaceTabState`）、保存票据（`DocumentSaveLedger`）、流式请求代际门控（`StreamingRequestGate`）、外部文件模型（`ExternalMarkdownFile`）下沉至 [HarnessCore/Workspace/](../Packages/HarnessCore/Sources/HarnessCore/Workspace/)；新增 [WorkspaceStateRegressionTests.swift](../Packages/HarnessCore/Tests/HarnessCoreTests/WorkspaceStateRegressionTests.swift) 21 条 Swift Testing 回归（覆盖 QA 清单 T4-03/T4-06、T6-02/T6-03、T8-01、T8-05），并加固 AI 请求与保存竞态。
- [x] **[scripts/verify.sh](../scripts/verify.sh) 回归门禁**：顺序执行 `HarnessCore` 单测 → `harness-mcp` 构建 → MCP stdio 冒烟（`initialize` + `tools/list` 断言 6 项工具）→ `xcodebuild` Debug 构建；任一步失败即非零退出，作为每次改动的合并前门禁。

## 2. 成品交付账本

上方勾选项记录功能落地。以下按使用者路径验收现有 M1–M5.5 和 PRD A–D，每轮同时记录回归验证和真实入口体验。未获得的证据保持待验。

- **完整**：从安装和首启开始，能捕捉和写作、搜索和回看、整理和复用、审阅和恢复、从系统及 MCP 取用，并能搬走自己的资料。
- **成熟**：旧 Vault 可升级和恢复。保存冲突、断网、权限拒绝、部分写入失败及重启都有可理解的下一步，草稿和原件可找回。规格与实际行为一致。
- **优秀**：高频入口可发现，键盘和中文输入顺畅，预览与编辑互相校验。等待、空态、失败和完成反馈明确，发布包可在外部环境使用。

| 顺序 | 必经里程碑 | 成品验收 | 状态 |
| --- | --- | --- | --- |
| 1 | 本地写作与数据安全（M1/M4/M5.5） | 搬迁旧库、打开书签、写回和恢复历史。双编辑器冲突保留两份内容。草稿和标签可重启恢复。 | 已验迁移、冲突、历史和 Release 重启 |
| 2 | 捕捉、检索与外部入口（M1/M2/M5） | 浮窗、语音、剪贴板、随记转笔记、搜索、附件、快捷指令及 MCP 能接力。索引或模型不可用时，随记仍能存取。 | 已验浮窗、实机语音、剪贴板、附件、索引故障、随记转笔记和 MCP。系统快捷指令可发现，执行受测试签名缺少 Apple Team ID 阻塞。 |
| 3 | AI 整理与可控协作（M2/M3/M4/M4.5） | 临时资料完成整理、来源回查、AI 视图保存、修改建议接受/拒绝/恢复。模拟提供方失败和批准中途失败，确认可重试。 | 本地模型与断线整理、生成视图、来源、审阅与回滚已验 |
| 4 | 写作、导航和交互表现（M1/M4/M4.5/M5.5） | 新使用者能找到入口，长文可读可改，处理建议和书签后能回到写作。复验浅深色、键盘操作、忙闲与异常反馈。 | 已验主要键盘入口、图片/表格/Mermaid 阅读、分屏编辑回写、表格跳格及新增行、浅深色抽查、整理进度与停止。 |
| 5 | 发布、文档与交接 | 验证 Release 包、内置 MCP、隔离首启、旧库升级与离线使用。核对 README、规格、QA 和实际入口，并归档证据。 | Apple Silicon 本机验收 ZIP 已验，对外分发受签名和公证限制 |

本阶段按既有路线图补齐快速记录已有的语音入口。验收覆盖录音权限、设备端转写、编辑确认、随记来源及中断恢复。本地 Ollama 路径沿用此前的真实模型验收记录。

### 验证记录

| 日期 | 切片 | 回归 / 运行证据 | 真实入口自审 |
| --- | --- | --- | --- |
| 2026-12-10 | 现状基线 | 临时 Vault 复现副本写回原库、外部编辑被覆盖、接受建议失败后重复追加。44 项通过为 12 月 7 日历史基线。 | App 源码已核对，手工验收待重跑。先修 Vault 搬迁与保存安全。 |
| 2026-12-10 | Vault 搬迁与旧清单兼容 | `verify.sh` 4 步通过，45 项测试。旧库副本保留 ID 和快照，原目录移走后仍可读写和恢复。 | 独立 Debug App 从旧清单恢复副本书签和笔记，编辑后显示「笔记已保存」。磁盘确认只改副本、保留上个版本，阅读态能显示样例表格。 |
| 2026-12-10 | 双编辑器保存保护 | `verify.sh` 4 步通过，47 项测试。外部 Markdown 和库内笔记均检测磁盘版本变化。 | 通过系统打开文件入口进入 Debug App，模拟外部写入后保存，看到冲突提示和原草稿，退出被拦下。从系统保存面板另存后载入磁盘版本，确认两份文件各自保留编辑。 |
| 2026-12-10 | 捕捉失败恢复与检索降级 | `verify.sh` 4 步通过，50 项测试。使用故障磁盘索引的 Vault，实跑 MCP `search_knowledge`、`capture_raw_entry`、`list_recent_raw`。 | Debug App 在写入受阻时保留快速记录草稿，解除阻塞后重试仅保存一条。用 `⌘K` 搜到该条，再转为受保护笔记，磁盘验证 ID 关联与原文。 |
| 2026-12-10 | 审阅重试和版本历史 | `verify.sh` 4 步通过，51 项测试。建议状态目录只读时可恢复已审批状态，同一追加重试仍只写一次。 | MCP 先提交两条建议，原文不变。独立 Debug App 在状态目录只读时接受其一并看到正文更新。恢复权限后拒绝另一条，从版本历史恢复并核对两条状态与快照。 |
| 2026-12-10 | 本地 AI 视图与阅读切换 | `verify.sh` 4 步通过，52 项测试。离线时间线排序后来源编号匹配，重新调整失败时保留原视图。 | 独立 Debug App 用已安装的 Ollama `qwen3.5:2b` 生成视图，通过来源列表打开原随记，再将视图存为笔记。另外在受保护笔记中读到渲染表格，双击正文回到编辑。 |
| 2026-12-10 | 运行中外部写入与审阅反馈 | `verify.sh` 4 步通过，53 项测试。两份存储实例并发提交的建议均可读取。 | MCP 连续提交随记和建议，打开的 App 未重启即显示新计数和提案。整理进行中显示步骤，按停止后可重新开始。新存笔记的「来路」可回看视图的编号来源。 |
| 2026-12-10 | 本机 Release 与离线闭环 | 解压包通过签名结构检验，随包 MCP 实际启动、捕捉和检索。App Intents 元数据含捕捉及搜索两项。 | 隔离首启后 `⌘K` 可直接输入，Esc 回到同一草稿，退出重启保留正文，再存入随记后磁盘只有一条记录。禁用测试配置的模型连接后，整理仍扫描三条随记并生成一项主题和一条提醒，视图明确标记离线。 |
| 2026-12-11 | 本地模型复验与最终 ZIP | 四步回归门禁通过，53/53 项。最终 ZIP 解压后通过 `codesign --verify --deep --strict`。包内 MCP 回报 6 个工具，实测写入和检索均成功。SHA-256 为 `a31938a19cb3026c50908a821794d48845512f1f698e4e1066773eec2cfd82c9`。 | 最新 Debug App 通过本机 Ollama `qwen3.5:2b` 处理 3 条随记，约 6.4 秒生成 1 个主题和 1 条提醒，运行记录确认未用离线回退。最终 Release 的隔离副本通过 macOS 文件入口打开 Markdown，目视确认图片、表格和 Mermaid 图表。 |
| 2026-12-11 | AI Desktop Assistant 重签与分发评估 | `HarnessNotes-v0.1.0-macOS-Apple-Silicon-AI-Desktop-Assistant.zip` 解压后通过 `codesign --verify --deep --strict`，App 和内置 MCP 的签名身份均为 `AI Desktop Assistant`。MCP 实际启动并列出 6 项工具。SHA-256 为 `4f94ced1b21cffcd6bae3af7f57c968136e13eb1de74420e9cc7ab80905d77f5`。 | 解压出的原签名 App 本机正常启动，可打开、编辑并保存测试 Markdown。Gatekeeper 已启用，`spctl` 返回 `rejected`（退出码 3），`syspolicy_check distribution` 报 `Notary Ticket Missing`。 |
| 2026-12-11 | 发布包写作与捕捉复验 | `verify.sh` 四步通过，53/53 项。磁盘确认外部 Markdown 原位写回勾选和表格编辑。附件与测试 PNG 字节一致，随记持久化相对路径。 | 独立 Release 副本验证分屏切换待办、改单元格、Tab/Shift+Tab 跳格、表格行尾回车及整行复制撤销。预览区复制纯代码后可存为「摘录」。Finder 图片文件可粘贴归档、通过灯箱打开并随正文提交。无可捕捉文本时提示且随记数不变，空白浮窗按提交键不落盘。 |
| 2026-12-11 | 系统快捷指令与业务方法 | 用临时 Vault 直接调用两个 App Intent 的 `perform()`，确认空文本未写入、带标签的文本只写一条且可被搜索动作检索。 | 系统编辑器发现两个发布动作，也能添加两个带测试专用名称的动作。图形入口和 Release CLI 实跑时，系统服务 `linkd` 无法取得测试进程的 Team ID，捕捉动作未执行，隔离 Vault 无写入。 |
| 2026-12-11 | Release 的 MCP 配置复制 | 修正配置引用构建机源代码路径的问题。`verify.sh` 四步通过，53/53 项。修复 ZIP 完整性与解压签名验证通过，App 和包内 MCP 均为 `AI Desktop Assistant` 签名。SHA-256 为 `8c8213801a2b4d0100b1dfc96272a1c372a00a604b40f805cc48d5bf62e14770`。 | 从新版 ZIP 解压的隔离副本在设置页复制 JSON，粘贴后确认命令指向包内 MCP，含双引号和反斜杠的 Vault 路径完整保留。使用配置原样启动，列出六项工具，写入一条且可检索。 |
| 2026-12-11 | 设备端语音速记 | `verify.sh` 四步通过，53/53 项。合成普通话、英语短句经设备端识别。会话测试覆盖中断保留文字、迟到回调失效和空结果。新版 ZIP 解压签名有效，音频输入权限只授予 App，SHA-256 为 `651a77a82c4381f1634eec467cd61c9180f0b2c02984b98d00ce57bfe0e45161`。 | 在独立 Release 副本完成首次授权，实机麦克风识别合成普通话短句。停止后既有草稿和转写都有保留，编辑提交后临时 Vault 只有一条语音随记且无音频附件。关闭录音浮窗可停止录音，重开为待录音状态。测试后撤销副本的两项系统授权。 |
| 2026-12-11 | 长文输入与局部排版 | 修正跨格式行时整篇重排。在同一份 13,709 个 UTF-16 单元的样本中，原生编辑器跨行跳转约由 15–37 毫秒降到 5–26 毫秒。 | 正常文件入口打开样本，经 AppKit 的 marked text 接口组词并上屏，连续输入 102 次后快速滚动。引用缩进、标题换行、围栏样式及原位写回均核对通过。仍待目视复验滚动和排版闪烁。 |
| 2026-12-11 | AI 会话切换与取消 | 修正快速连发取消首条请求、召回返回后写入旧会话、历史重试取错问题，以及显式附件遗漏外部文本。会话保留原问题和显式引用，兼容缺少此字段的旧历史。 | 独立 App 走真实 Ollama 流式接口，对端只收到一次连发请求，点停止对应的路径使连接断开并保留部分回答。切换时清掉未发送文字和引用，保留关闭当前页共享的选择。重开旧会话重试用原问题及附件，召回中取消没有发出旧模型请求。 |
| 2026-12-11 | 语音授权兜底 | 修正等待权限时文字被锁住的问题。可取消等待或继续保存文字，保存使迟到的授权结果失效。注入语音与麦克风两种拒绝状态以及延迟回调，每次均保存一条语音来源文字，且无音频文件。 | 独立 Release 触发真实系统授权提示。提示尚未返回时，保留原草稿，编辑提交后落盘一条。真实授权提示的「不允许」按钮未获得结果，拒绝分支由上述注入状态复验。 |
| 2026-12-11 | 长文滚动与排版画面补验 | 原发行 ZIP 解压后签名结构复核通过。用相同源码构建隔离 Release 渲染副本，在原生 AppKit 编辑窗口打开 13,770 字符样本。采样前后的文档文字一致。 | 目视检查 20 张快速上下滚动画面和 8 张光标跨标题、引用及围栏代码的排版画面。采样未见整页白闪、断字或样式错挂。桌面连接超时，缺少原发行包的连续桌面录像。 |
| 2026-12-11 | 真实语音拒绝补验待确认 | 隔离副本索取真实语音识别权限，首次收到允许后清除了该副本的测试授权，随后发起新请求。复验程序只有确认 macOS 返回拒绝才会编辑并保存测试随记。 | 已显示新系统请求，等待在「HarnessNotes 拒绝验收」弹窗选择「不允许」。桌面控制连接反复超时，尚无真实拒绝后的落盘记录。 |
| 2026-12-11 | 语音首次授权回调崩溃修复 | 实机诊断确认，Speech 在后台队列回传首次授权结果，Swift 6 在回调入口触发 MainActor 断言。回调现在显式为 `@Sendable`，等待它的状态代码仍在主执行器运行。后台队列分别回传允许和拒绝的定向回归通过，`verify.sh` 四步通过，53/53 项。 | 修复 ZIP 解压后通过签名结构验证，App 与 MCP 均为 `AI Desktop Assistant` 签名。SHA-256 为 `b6562ddc257e40ecdbd99d7976fa1959c508bf6b7cecdc9c18d289c2ee925bf0`。已清除旧隔离副本的测试授权，并为修复副本发起新的系统拒绝复验。 |
| 2026-12-11 | AI 资料发送范围 | `verify.sh` 四步通过，55/55 项。回归向引擎传入工作区、自动召回和手动引用，确认受限请求仅包含手动资料，且模型返回工具调用时不执行。 | 在独立 Release 的实际输入框发送三次，由本机测试服务记录请求。自动模式有工作区、随记和偏好标记。两次受限请求均排除自动资料和旧自动回复，未发起向量检索或工具后续请求。手动引用的标题和正文只出现在附上该笔记的请求。发送范围重启后仍保留。 |
| 2026-12-11 | 速记草稿强退恢复 | 两个存储实例同时重试同一提交时，磁盘仅增加一条。在隔离 Vault 的实际浮窗输入测试文字并选语音来源，强退前核对草稿已单独保存，原始流尚无该条。 | 强退 Release 进程并重新启动，浮窗恢复文字及语音来源，编辑后提交。模拟原始流不可写时保留草稿，恢复写入后核对仅有一条随记及同一提交 ID。重启前放回已提交的草稿，确认浮窗保持空白、记录总数未增加。 |
| 2026-12-11 | 发送范围与速记恢复 Release 包 | ZIP 完整性和解压后签名结构验证通过。App 与内置 MCP 均使用 `AI Desktop Assistant`，从解压包启动 MCP 能列出 6 个工具。SHA-256 为 `cdccec0168fd9dfd9147cde211e9c92d99e6ff302e7466c88e1c316e0981040d`。 | 桌面验收使用独立 Bundle ID 和临时 Vault，只向本机回环服务发送合成样本。 |
| 2026-12-11 | 重新打包与启动版本核对 | `HarnessNotes-v0.1.0-macOS-Apple-Silicon-20261211.zip`。55 项测试及四步回归通过，解压后的 App 与 MCP 均验证为 `AI Desktop Assistant` 签名，包内 MCP 能列出 6 个工具。SHA-256 为 `afef6ab18a5841f8174faac3bd7cbbceb472c720903711afa143cf43dec1be6c`。 | macOS 默认启动路径和当前进程均指向 `/Applications/HarnessNotes.app`，其可执行文件为 12 月 10 日的构建，与本次 ZIP 的文件摘要不同。 |
| 2026-12-11 | 安装新版并复验原启动入口 | 等旧版正常退出后，从已校验的 12 月 11 日 ZIP 安装到 `/Applications/HarnessNotes.app`。已安装可执行文件与 ZIP 解压文件的 SHA-256 均为 `cffaa0d27cedc8e5b04a5844bb035b6a20ae5a295b2c43818ba02dce0b57fe25`。 | 从系统默认入口打开后，新进程确实从 `/Applications/HarnessNotes.app` 运行。主窗口响应，快速记录按钮可用，未发现应用启动弹窗。旧应用已备份。 |
| 2026-12-11 | 已安装 Release 的界面卡死诊断 | 21:12:08 起无响应约 66 秒。macOS hang 报告的二进制 UUID 与已安装 Release 一致。主线程在 1.20 秒采样窗口中耗用约 1.10 秒 CPU，主要栈为 SwiftUI 滚动容器、惰性列表和布局更新。 | 卡死前系统日志有密集的窗口场景更新。独立 Release 的含表格合成笔记，在编辑、阅读和分屏各进行 24 次窗口尺寸变更，均保持响应。具体触发操作和视图待复现。 |
| 2026-12-11 | 卡死时的第二个进程 | 同一份 hang 报告记录了正式版 `com.harnessnotes.app`（PID 73188）和长文目视验收副本 `com.harnessnotes.finalrenderqa`（PID 70348）。验收副本使用临时 Vault，主线程在采样时等待事件，该进程合计仅用约 1 毫秒 CPU。 | 验收结束后该副本曾留在后台。复查时两个进程均已退出，原启动入口仍解析到 `/Applications/HarnessNotes.app`。现场证据仍指向正式版的界面布局。 |
| 2026-12-11 | App 搜索与 Dock 快速启动 | 底层 Spotlight 索引已包含正式安装，但 App 面板搜全名时只显示 App Store 建议。清理与正式版标识相同的旧构建注册，重新注册 `/Applications/HarnessNotes.app` 并刷新 Spotlight 搜索进程。 | 从 Dock 的「App」面板输入 `Harness`，显示并点开 HarnessNotes。单独固定的 Dock 图标也通过实测，两个入口均打开同一份正式安装。 |
| 2026-12-11 | AI 输入区微调 | 保留原输入卡片和控件顺序。编辑区默认留两行，发送提示合并为一行，超宽时截断并提供完整提示。 | 在窄侧栏的 Release 实测，输入区可扩展到四行，底部仍为 13 pt 单行。切换受限模式后用键盘输入并发送，本机服务收到一条请求且未带入工作区资料。 |
| 2026-12-11 | 安装输入区微调版 | `HarnessNotes-v0.1.0-macOS-Apple-Silicon-Composer-Micro.zip` 通过 55 项测试、解压和签名校验，包内 MCP 列出 6 项工具。ZIP SHA-256 为 `a6dd886e3dc7980a918ab93ff2d819a6a779e94eae95eb0cc92c44a0c4ff53a8`。 | 旧版正常退出并备份，从原 Dock 图标启动新安装，运行文件与 ZIP 解压文件一致。正式窗口中发送提示为单行。清理旧构建和临时验收包后，LaunchServices 只保留 `/Applications/HarnessNotes.app`。 |
| 2026-12-12 | AI 聊天列表反复布局修复 | 12 月 11 日 23:23 的崩溃报告显示，AppKit 在主线程反复更新窗口约束后抛出异常。隔离旧 Release 收完同一份 128 段流式回复后仍卡住，主线程采样落在 AI 消息的惰性布局与滚动定位。仅将消息列表改为普通堆栈布局，Release 构建及 HarnessCore 55 项测试通过。 | 隔离修复版用原场景与 291 pt 窄侧栏连续收完三份长回复，均能继续输入，上下滚动正常。窗口重启后从历史菜单可打开完整对话。现场闪退的具体触发操作未确认，修复尚未安装到正式入口。 |
| 2026-12-12 | AI 布局修复版打包与安装 | `HarnessNotes-v0.1.0-macOS-Apple-Silicon-AI-Chat-Layout-Fix.zip`。四步回归门禁、55 项测试及解压签名校验通过，App 与包内 MCP 均由 `AI Desktop Assistant` 签名，MCP 实跑列出 6 个工具。ZIP SHA-256 为 `796fb12deea0dd0ea7b18f28f127245ef9c546db53b90bcb61b5ceb7c40a6307`。 | 旧版正常退出并保留备份。从原 Dock 图标打开后，进程指向 `/Applications/HarnessNotes.app`，运行文件与解压文件一致。同构建隔离副本经本机模拟服务收完 128 段长回复，窗口显示回复末尾，临时 Vault 保存一条完整回复，重开历史后可继续输入。旧构建及验收副本的注册已清理。 |
| 2026-12-12 | AI 直改、保护审阅与执行反馈 | Release 构建与 58 项 HarnessCore 测试通过。覆盖仅从本轮明确命令取得直改授权、目标与参考资料区分、写入时重新检查保护状态及原文、写前快照和模型误报。 | 独立 Release 从聊天发送请求，未保护笔记正文立即落盘，保留其余段落、原文快照且没有待审建议，即使请求提到另一篇参考笔记也只改当前目标。受保护笔记先只落盘一条建议，从回复点「查看修改建议」打开红删绿增，点「接受」后才写入。模型声称已生成却未调用工具、以及返回无效改稿时，均未生成建议或写入。使用临时 Vault 和本机模拟服务。 |
| 2026-12-12 | 清理重复进程、修复分屏焦点与同步 | 正常退出一个重复的正式进程并保留原窗口。调整 Visual 的聚焦时机和分屏交接，避免 SwiftUI 刷新时抢占焦点。macOS Release 构建、58 项 HarnessCore 测试和 Visual Markdown 往返检查通过。 | 隔离 Release 的外部 Markdown 分屏实测，Source 连续输入两次焦点仍在左侧，Visual 同步。快速切到 Visual 再写入时，两边编辑均落盘，其余 Markdown 逐字保持。受保护笔记的分屏同步并保存通过，新建写作页切到 Visual 后可直接输入。测试副本已退出并注销，正式安装维持原构建，复核只剩一个正式进程。 |
| 2026-12-12 | Visual 回写保真与切换位置 | Source 和 Visual 共用文稿撤销记录。Markdown 往返测试覆盖双链、引用式链接及其定义、代码围栏样式和参数，以及普通段落、重复表格单元格和代码行的 UTF-16 光标映射。 | 隔离 Release 用 74 节合成长文实测，Source 切到 Visual 落在第二个同名单元格，回到 Source 仍紧跟新输入。跨模式撤销和重做逐字对照通过，连续撤销恢复原文件。 |
| 2026-12-12 | Visual 对象编辑和技术写作 | macOS Release、58 项 HarnessCore 测试、Visual 回归与干净锁文件安装通过。两种编辑器共用文稿撤销，查找框等原生输入控件各自处理输入撤销。 | 隔离 Release 实测表格换格、多格粘贴与一步撤销，查找替换，链接编辑与打开，代码缩进、复制和围栏参数保留。图片粘贴、跨窗口拖入和替换均使用相对路径，选中文本保留。用 `/` 插入公式并离线渲染，编辑 Quarto 提示框保留属性。系统简体拼音组词期间文件无临时拼音，上屏后保存中文。受保护笔记分屏保存及纯净写作页 Visual 输入通过。验收副本已退出并注销。 |
| 2026-12-12 | 安装 Visual 写作增强版 | 将通过验收的 macOS Release 与当前的 `harness-mcp` 打包，两项均使用 `AI Desktop Assistant` 签名。签名校验通过，内置 MCP 在临时 Vault 中列出 6 个工具。正式安装的可执行文件 SHA-256 为 `c93343ad1c66ab4e25ae9a5f3cb995df49a9925bff148aa32480781cc4a99f5a`，与签名包一致。 | 旧版正常退出并备份。通过原有 Dock 图标启动 `/Applications/HarnessNotes.app`，新进程单实例运行，主窗口和快速记录入口响应，启动时没有弹窗。清理 7 条旧构建的启动注册，复核只剩正式安装路径。 |
| 2026-12-12 | Visual 大纲入口修复与安装 | 顶栏和快捷键共用大纲状态。Visual 大纲固定在工具栏下方，分屏沿用 Source 大纲。macOS Release、58 项 HarnessCore 测试与 Visual 回归通过。 | 在受保护笔记和外部 `.md` 的 Visual 中实测开合、长文连续跳转、滚动后重开及写作页空态。外部文档逐字对照未变化。修复版已签名安装到 `/Applications`，从原 Dock 图标正常重启并复核单实例。 |

### 待人工补充

- 系统快捷指令执行待用带 Apple Team ID 的签名构建复验。本机钥匙串未找到 Apple 开发团队签名身份。复验应通过系统快捷指令把一条测试随记写入临时 Vault，再用第二个动作搜索并核对内容。
- 对外分发评估已按本轮范围暂缓。继续对外发布时复验正式签名、公证、另一台 Mac 的下载及首次启动。
