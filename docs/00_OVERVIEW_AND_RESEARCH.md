# 00. 开源笔记全景调研与 HarnessNotes 产品定位

> **核心范式**：从 `笔记软件 + LLM`（人类当图书管理员，AI 当外挂问答）转向 `LLM + Harness + 笔记底层`（人类专注写作与表达意图，Harness 在后台调谐，文件退居不可变底座）。

---

## 1. 开源与本地优先笔记项目全景调研

在确定我们要做什么、不做什么之前，先对当前最具代表性的 12 个开源 / 本地优先 / AI 原生笔记工具做了横向拆解，分为三大阵营：

### 阵营一：传统与现代本地优先 PKM
| 项目 | 核心范式 | 存储形态 | 最强亮点 | 核心痛点（心智税） |
| :--- | :--- | :--- | :--- | :--- |
| **Obsidian** | 双向链接 + 文件夹 Markdown | 本地 `.md` 文件夹 | 极强生态、透明本地文件、双链与图谱 | 目录树 + 标签 + MOC 维护成本极高，容易沦为“整理癖工具” |
| **Logseq** | 大纲（Outliner）+ 每日日记 | 本地 Markdown / EDN | 块级引用、查询引擎、内置闪卡/SRS、PDF 标注 | 强绑定大纲结构，长文写作别扭；库大后性能下降 |
| **SiYuan（思源笔记）** | 块级结构化笔记 | 本地 JSON 块文件 | 极强的块 ID 引用、代码/排版好、自托管同步 | 专有 JSON 格式外部不直观；界面偏重功能堆砌 |
| **AFFiNE** | 文档 + 无限白板（Notion + Miro） | 本地 IndexedDB / SQLite | 文档与画布无缝切换、BlockSuite 引擎 | Electron 偏重；白板/协作复杂度远超个人写作需求 |
| **AppFlowy** | 开源 Notion（关系型数据库） | Rust + Flutter + SQLite | 速度快、多维表格/看板/日历视图齐全 | 重度偏向项目管理与填表，而非个人思想演化 |
| **Anytype** | 本地优先面向对象系统 | 端到端加密（E2EE）对象库 | P2P 局域网同步、极强隐私、类型与关系模型 | 前期设计 Object Schema 的认知门槛极高 |
| **Memos** | 轻量微日记 / 碎片流 | 自托管 SQLite | 极速零摩擦捕捉、时间线回顾、极简 UI | 几乎无法承载长文精修与结构化知识沉淀 |
| **SilverBullet** | 可编程 Markdown Wiki | 纯文本 Markdown 空间 | 极度透明、可脚本化（SpaceScript） | 面向极客折腾，缺少原生桌面写作手感 |

### 阵营二：本地优先 AI 笔记 / 第二大脑
| 项目 | 核心范式 | 技术栈 | 最强亮点 | 局限性 |
| :--- | :--- | :--- | :--- | :--- |
| **Reor** | 零配置本地 AI 思考伙伴 | Electron + LanceDB + llama.cpp | 基于向量相似度自动关联笔记（免手动建链）、直接读写本地 MD 文件夹 | Electron 体积大；AI 主要是被动 RAG，缺少后台持续园艺与偏好沉淀 |
| **Blinko** | AI 驱动的碎片卡片捕捉 | Tauri + LibSQL + 多模型 | 全局快捷键极速捕捉、语义模糊搜索、每日回顾 | 偏碎片卡片，缺少精修长文与人机共编边界 |
| **Khoj** | 多端开源个人 AI 副驾驶 | Python + Postgres/pgvector | 支持 MD/PDF/GitHub/Notion 多源接入、自定义 Agent 与研究流 | 架构重（依赖服务端部署），不是原生写作软件 |
| **Nodes** | macOS 纯原生 Markdown 笔记 | Swift + AppKit TextKit 2 (`swift-markdown-engine`) + GRDB + `sqlite-vec` | 真正 macOS 原生性能、实时渲染 Markdown + LaTeX + Writing Tools + 本地向量 | 仍偏传统双向链接笔记，尚未围绕声明式 Harness 重构工作流 |

### 阵营三：AI Agent 文档审查新物种
| 项目 | 核心范式 | 最强亮点 | 对 HarnessNotes 的直接启发 |
| :--- | :--- | :--- | :--- |
| **Nimbalyst** | 本地 WYSIWYG Markdown + AI Agent 行内 Diff 审查台 | 1. 本地标准 `.md` 文件无锁定；<br>2. 右侧 AI 面板协作修改，左侧文档**就地流式渲染红删绿增行内 Diff**，逐块 Accept / Reject / 编辑；<br>3. 内置 **File History** 版本回溯；<br>4. 原生预览 Mermaid / 图表。 | 完美解决 **「锚点区（Anchor Zone）」人机协作安全阀** 难题——把 AI 对核心文档的修改从“黑盒覆写”变成“可视化行内 PR 审查”。 |

---

## 2. 笔记软件完整功能全集 vs. HarnessNotes「留 / 改 / 砍」决策矩阵

把上述 12 款软件的功能拆解成 7 大能力域，我们对每一项都做明确决策，**绝不堆砌功能**：

- **Keep（核心保留并做到极致）**：直接服务于「零摩擦写作 + 本地透明 + 原生质感」。
- **Transform（范式重构，交给 Harness）**：传统软件让人类手动做苦力，我们交给后台 Harness 自动调谐。
- **Cut（坚决砍掉）**：引入高心智税、破坏极简灵魂，或偏离个人认知操作系统定位。

| 能力域 | 传统开源笔记常见功能 | HarnessNotes 决策 | 说明与落地方式 |
| :--- | :--- | :--- | :--- |
| **1. 捕捉与写作** | 沉浸式无干扰 Markdown 写作 | **Keep** | Main Pane 100% 纯粹写作纸张，未来升级 TextKit 2 实时渲染 |
| | 全局快捷键 Quick Capture 浮窗 | **Keep** | `⌥⇧Space` 随处唤起，写入即隐退（借鉴 Memos / Blinko） |
| | 图片/文件拖拽粘贴与本地附件管理 | **Keep** | 统一落盘至 `raw/assets/`，Markdown 相对路径引用 |
| | 剪贴板摘录 / 网页剪藏 / 语音转写 | **Keep (Phase 2-3)** | 全部作为 `RawEntry`（区分 `source`）写入不可变原始流 |
| | 块级大纲编辑（Logseq 式强制缩进） | **Cut** | 不强迫大纲格式，保持自由自然段写作 |
| | 无限白板 / 绘图画布（AFFiNE / Excalidraw） | **Cut** | 保持文字与思考纯粹性；仅支持渲染 Mermaid 文本图表 |
| **2. 组织与导航** | 左侧多层嵌套文件夹目录树 | **Cut（核心禁忌）** | 彻底消灭目录树！改用「多标签 + 横向书签栏 + `⌘K` 直达」 |
| | 顶部多标签工作上下文 + 书签栏收藏 | **Keep（差异化创新）** | 参考浏览器但不 1:1 复刻：砍掉常驻地址栏，只留标签栏 + 书签栏 |
| | 手动建双向链接 `[[Page]]` 与星云图谱 | **Transform** | 不强迫手动连线；由后台向量检索 + Gardening 自动发现关联与冲突 |
| | 手动打标签分类与维护目录页（MOC） | **Transform** | 允许随手写 `#标签`，但聚类与聚合视图完全交由 Harness 按需编译 |
| | 关系型多维表格 / 看板 / 日历 / Object Schema | **Cut** | 拒绝把笔记软件做成项目管理/填表工具 |
| **3. 检索与回顾** | 全文关键词检索（FTS5） | **Keep** | GRDB + FTS5 + 中文子串回退，`⌘K` 毫秒级直达 |
| | 本地语义向量混合检索 | **Keep (Phase 2)** | `sqlite-vec` 单文件本地向量 + BM25 混合召回（RRF 融合） |
| | 间隔重复闪卡（SRS） | **Cut** | 非核心主线；用「苏格拉底式观点冲突回顾卡片」替代死记硬背 |
| | 每日/每周回顾 | **Transform** | 由 `GardeningActor` 根据 `review_cadence` 后台静默生成洞察与待审 PR |
| **4. AI 协作与可控性** | 通用 AI 聊天问答 / 总结 | **Transform** | 升级为「页内协作者」：感知当前写作草稿 + `@` 跨标签引用 + 强制溯源 `[#N]` |
| | AI 直接改写/覆盖用户文档 | **Cut（安全红线）** | 锚点文档严禁直接覆写；强制走 **Nimbalyst 行内 Diff 安全阀** |
| | 按需编译动态视图（我想要什么） | **Keep（原语 1）** | 大纲 / 时间线 / 对比表 / 卡片，强溯源、随时重编、一键 Pin 为锚点 |
| | 差异纠偏（我期望什么不同） | **Keep（原语 2）** | 针对动态视图持续纠偏，并可一键将纠偏沉淀为长期偏好规则 |
| | 个人认知宪法（我的偏好是什么） | **Keep（原语 3）** | 显性化 `policy/constitution.yaml`，约束所有后台 Agent 与视图编译 |
| **5. 存储与数据主权** | 本地纯文本透明文件（MD / JSONL / YAML） | **Keep** | `~/Documents/HarnessVault/`，Finder 直接可读，零厂商锁定 |
| | Event Sourcing（原始流不可变 + 编译层可重编） | **Keep（架构护栏）** | `raw/` 只增不改；换模型或改偏好时可一键全量重编 `compiled/` |
| | 锚点文档版本快照（File History） | **Keep（借鉴 Nimbalyst）** | 每次合并 Diff 或手动保存留轻快照，随时一键回滚 |
| | 外部编辑器协同（`FSEvents` 监听） | **Keep (Phase 2)** | 允许用 VS Code / Obsidian / 终端修改锚点文件，App 自动同步 |
| **6. 模型与隐私** | 本地模型优先（Ollama / MLX Swift） | **Keep** | 默认本地运行、零 API 成本、数据不出本机 |
| | 多模型分层路由（本地小模型 + 云端强推理） | **Keep (Phase 2)** | 协议抽象支持 OpenAI / Anthropic / Gemini / Ollama，按任务路由 |
| **7. 同步与扩展** | 自建云端账号/服务器/多人实时协作 | **Cut** | 专注个人单机极致体验；多端同步兼容 iCloud Drive / Git / Syncthing |
| | 重型第三方 JS 插件市场 | **Cut（v1-v2）** | 先用 MCP Server / Apple Shortcuts 开放数据与能力，不背插件沙盒包袱 |

---

## 3. 一句话产品定位

> **HarnessNotes** 是一款 **macOS 纯原生、本地优先的 AI 个人笔记工作台**：
> 它借用了浏览器「多标签 + 书签分组 + 右侧 AI 助手 + `⌘K`」的零心智导航骨架，给人类留出 100% 纯粹的写作纸张；底层以 Event Sourcing 守护「随记」永不丢失，中层以 Harness 引擎在后台完成「AI 整理、生成视图、沉淀偏好」，并以 Nimbalyst 风格的行内「修改建议」守护受保护笔记的人类主权。

> 术语约定：面向用户的界面文案规范详见 [04_TERMINOLOGY_GUIDE.md](./04_TERMINOLOGY_GUIDE.md)（统一收束为「随记 / 笔记 / 整理 / AI 视图 / 修改建议 / AI 偏好 / 来源」等零学习成本日常用语）。
