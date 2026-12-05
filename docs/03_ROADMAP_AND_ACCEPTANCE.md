# 03. 分阶段研发路线图、原型缺陷清单与验收标准

---

## 0. 当前进展总览与已清零缺陷

- **Milestone 1（原型收口与纯净写作闭环）**：✅ 已完成（含 6 项原型 Bug 修复、浅/深色 `HarnessTheme`、书签分组与书签管理、图片粘贴拖拽、可点击来源气泡）
- **Milestone 2（本地语义混合检索与多模型双轨路由）**：✅ 已完成（Accelerate SIMD 向量 + RRF 混合检索、Apple NL 离线语义 + Ollama / OpenAI / Anthropic / Gemini + Keychain + 同步友好缓存）
- **Milestone 3（后台自主整理与认知演化闭环）**：✅ 已完成（`GardeningActor` 三重触发 + 自动主题 + 思考提醒 + 受保护笔记自动修改建议 + 重新整理全部）
- **Milestone 4（精修写作体验、行内审阅与外部互通）**：✅ 已完成（行内红删绿增精准替换 + 编辑后再接受 + `⌥↑`/`⌥↓` 逐块跳转 + 笔记版本历史与恢复 + 实时 Markdown 样式编辑器 & Apple Writing Tools + 离线原生 Mermaid 图表预览 + `FSEvents` 外部热监听 + Markdown 批量导入导出）
- **术语收束规范**：✅ 已建立 [04_TERMINOLOGY_GUIDE.md](./04_TERMINOLOGY_GUIDE.md) 并全面落地至 UI 文案
- **下一阶段**：**Milestone 5**（本地 MCP Server、网页剪藏 / Shortcuts、语音速记转写、MLX Swift 纯端侧推理）

### 已清零的 v0.1 原型 Bug 清单

| ID | 位置 | 现象与根因 | 状态 |
| :--- | :--- | :--- | :--- |
| **BUG-01** | 顶部标签栏左上角 | macOS 红黄绿窗口按钮与标签栏上下错位 | ✅ 已修复 |
| **BUG-02** | 书签栏管理 | 误将新建空文档放在书签栏；缺少分组与管理 | ✅ 已重构为完整书签分组 + `⌘D` 收藏浮窗 + 书签管理器 |
| **BUG-03** | 顶部 `+` 新建标签 | 点击 `+` 未开启独立草稿写作页 | ✅ 已修复（多写作页独立草稿） |
| **BUG-04** | AI 视图持久化 ID | 编译与重编时产生重复条目 | ✅ 已修复 |
| **BUG-05** | `⌘K` 命令栏键盘导航 | 缺少 `↑ / ↓` 高亮与滚动 | ✅ 已修复 |
| **BUG-06** | 写作草稿防丢 | 未提交草稿重启丢失 | ✅ 已修复（`DraftStore` 自动暂存恢复） |
| **BUG-07** | 浅色模式灰暗 | `underPageBackgroundColor` 在浅色模式下发泥灰 | ✅ 已修复（`HarnessTheme` 动态表面色） |

---

## 1. 分阶段研发路线图（Milestones）

### Milestone 1：原型收口与「天天能用起来」的写作闭环（1 周） ✅
> **目标**：修完上述 6 个原型缺陷，把日常捕捉、纯净写作、书签管理和本地 Ollama 对话打磨到零卡顿、可长期自用。

- [x] 修复 **BUG-01 ~ BUG-06**（窗口齐平、书签右键管理、首行标题同步、多写作标签、视图去重、`⌘K` 方向键、草稿防丢）。
- [x] 支持 **附件图片拖拽/粘贴**（自动落盘 `raw/assets/YYYY-MM/`，原始流与锚点文档均可预览图片）。
- [x] 优化 **右侧 AI 侧边栏 Markdown 渲染**（代码块、列表、加粗与 `[#N]` 可点击溯源气泡，点一下直接浮现对应原始流原话）。
- [ ] **验收标准**：你愿意把日常 100% 的临时想法与至少 3 篇核心锚点文档迁移到 HarnessNotes 中连续使用 3 天无阻塞。

---

### Milestone 2：混合语义检索与多模型路由（1–2 周） ✅
> **目标**：突破纯关键词检索的局限，让「我想要什么」真正能按意思召回，同时支持按需切换云端强模型。

- [x] 落地 **单文件 SQLite 向量表 + Accelerate `vDSP` SIMD 余弦近邻检索**（`entry_vectors` + 自动检测 Embedding 模型变化重算）。
- [x] 实现 **`EmbeddingProvider`** 异步队列（内置零配置离线 macOS `NaturalLanguage` 语义向量 + 本地 Ollama `/api/embed` + OpenAI / Gemini Embedding，后台静默向量化新记录，不卡主线程）。
- [x] 升级 `ViewCompilerActor` 与 `IngestionActor` 为 **Hybrid Retrieval（FTS5 BM25 + 本地语义向量 + RRF 融合）**，检索结果标注 `混合 / 语义 / 关键词`。
- [x] 扩展 `LLMProvider`：新增 **OpenAI / Anthropic Claude / Google Gemini / OpenAI-Compatible** 纯 Swift 流式接入 + **macOS Keychain** 安全存储 API Key + **Fast / Reasoning 双轨路由配置**。
- [x] 适配跨设备同步友好布局：支持在设置中一键开启把 `index.sqlite` 独立存放到本机 Caches 目录（Vault 目录保持 100% 纯文本）。
- [ ] **验收标准**：输入与原文措辞完全不同的概念提问（如原文写“避免当图书管理员”，搜“整理心智负担”），能准确召回原文并编译出带溯源的动态视图。

---

### Milestone 3：后台自主园艺（`GardeningActor`）与认知演化闭环（2 周） ✅
> **目标**：让 Harness 真正“活”起来——你只管写，后台在空闲时替你聚类、发现矛盾、并给锁定锚点发起行内 Diff PR。

- [x] 实现 **`GardeningActor` 调谐循环**：支持按 `reviewCadence` 定时触发、累积 3 条新碎片自动触发与手动触发。
- [x] **流沙区自动聚类**：根据 `constitution.yaml` 与近期 `steering_history.jsonl`，后台将碎片聚合成 `compiled/topics/*.md` + 主题卡片。
- [x] **苏格拉底观点冲突探测**：识别观点张力、思考演进与待解问题，生成洞察卡片（支持在右侧 AI 展开讨论、编译对比视图或忽略）。
- [x] **自动锚点匹配 PR**：后台自动判断新碎片是否与某篇锁定锚点高度相关，严守安全阀铁律仅提交结构化 `DiffHunk`（绝不直接写文件），在书签栏与标签页亮起橙点。
- [x] **一键全量重编（Rebuild `compiled/`）** + 园艺运行状态观测面板（[GardeningHubView.swift](file:///Volumes/个人资料/2026/开发项目/harness-notes/HarnessNotesApp/Views/GardeningHubView.swift)）。
- [ ] **验收标准**：连续记录 15–20 条零散想法，不建目录、不手动归档，后台自动生成清晰主题聚合，并向相关锚点文档发起至少 1 条有价值的 Nimbalyst 行内 Diff PR。

---

### Milestone 4：Nimbalyst 级精修体验与原生富文本编辑器（2 周） ✅
> **目标**：把受保护笔记的写作、审阅与外部互通打磨到原生 macOS 高水准。

- [x] 升级 **行内修改建议交互**：
  - 升级 `ViewCompilerActor` 为结构化 JSON 精准段级替换（`replace` / `append`），产出真实红删绿增 Diff；
  - 支持「编辑后再接受（Edit & Accept）」与快捷键逐块跳转（`⌥↓` / `⌥↑` + `1/N` 焦点定位）；
  - 实现 **笔记版本历史（File History）**：每次保存或接受修改建议自动留档至 `anchors/.history/<id>.json`（保留近 40 个快照），支持预览对比与一键恢复。
- [x] 评估 `nodes-app/swift-markdown-engine`（目前为 0.1.0 alpha / Swift 5.9+，风险较高），改为基于原生 AppKit `NSTextView` 落地 **`LiveMarkdownStyler`** 实时 Markdown 排版（标题、加粗、斜体、行内/围栏代码、引用、任务列表、标签、中文输入法 `hasMarkedText()` 防打断）并开启 macOS 15.1+ **Apple Writing Tools**。
- [x] 支持 **Mermaid 架构图/流程图离线原生预览**（[MermaidDiagramView.swift](file:///Volumes/个人资料/2026/开发项目/harness-notes/HarnessNotesApp/Views/MermaidDiagramView.swift)，支持 `flowchart` / `graph` / `sequenceDiagram` 及源码切换，覆盖受保护笔记与 AI 视图）。
- [x] 实现 **`FSEvents` 外部文件热监听**（[VaultFileWatcher.swift](file:///Volumes/个人资料/2026/开发项目/harness-notes/Packages/HarnessCore/Sources/HarnessCore/Storage/VaultFileWatcher.swift)，450ms 防抖与内部写入防回环）与 **Markdown 批量导入/导出**（[MarkdownTransfer.swift](file:///Volumes/个人资料/2026/开发项目/harness-notes/Packages/HarnessCore/Sources/HarnessCore/Storage/MarkdownTransfer.swift)，支持导入为随记或受保护笔记并自动建立书签分组）。
- [ ] **验收标准**：在受保护笔记中与 AI 协作完成一篇 2000 字技术方案，全程通过行内修改建议逐块审阅合并，且随时可在外部编辑器/Finder 同步读写无冲突。

---

### Milestone 5：开放生态与认知入口拓展（持续演进）
- [ ] **本地 MCP Server**：将 HarnessNotes 的检索、溯源读取与“向锁定锚点提交 Diff PR（受安全阀保护）”暴露为本地 MCP 工具，让外部 Coding Agent（Antigravity / Claude Code / Codex）也能安全读写你的知识底座。
- [ ] **网页剪藏 / 剪贴板增强 / Apple Shortcuts**。
- [ ] **语音速记本地转写（Apple Speech / Whisper.cpp）**。
- [ ] **MLX Swift 纯本地端侧推理**（可选彻底摆脱 Ollama 外部进程依赖）。
