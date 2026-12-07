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
- **Milestone 5（本地 MCP Server、零 Token 相关旧记录轻提示、补全实测仪与隐式偏好演化、Apple Shortcuts 外部捕捉）**：✅ 核心已完成（剩余可选：语音速记转写 / MLX Swift）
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
- [ ] **语音速记转写与 MLX Swift 纯本地端侧推理**（低优先级，按需开启）。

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
