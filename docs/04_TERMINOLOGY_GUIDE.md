# 04. 产品术语收束与文案规范（Terminology Guide）

> **核心原则：架构复杂留给自己，界面语言还给人类。**
> - **代码层（`HarnessCore`）与技术架构文档**：保留精准的工程术语（`RawStreamStore`、`GardeningActor`、`AnchorDocument`、`ViewCompilerActor`、`ChangeProposal`、`UserPolicy`），便于研发对齐架构不变量。
> - **用户界面层（`HarnessNotesApp`）与对外文案**：全面收敛为**零学习成本的日常中文**，用户不需要先读完一篇架构宣言就能看懂每一个按钮。

---

## 1. 官方术语对照表（铁律：UI 层严禁混用旧词）

| 废弃的界面术语（高学习成本） | 统一的 UI 界面术语 | 英文/代码层对应（保持不变） | 使用场景说明 |
| :--- | :--- | :--- | :--- |
| 原始流 / 不可变原始流 / Raw Stream | **随记** | `RawEntry` / `RawStreamStore` | 书签栏入口：`随记`；提交按钮：`存入随记 ⌘↩` |
| 园艺 / 立即园艺 / 后台园艺与洞察 | **整理** / **AI 整理** | `GardeningActor` / `GardeningHubView` | 书签栏入口：`整理`；按钮：`立即整理` |
| 流沙区主题聚类 | **自动主题** | `TopicCluster` | 整理页中的自动聚合主题卡片 |
| 苏格拉底回顾洞察 | **思考提醒** | `SocraticInsight` | 整理页中发现的观点冲突、思考演进与待解问题 |
| 全量重编 `compiled/` | **重新整理全部** | `rebuildCompiledKnowledge()` | 基于不可变随记重新生成全部自动主题与提醒 |
| 锚点 / 锁定锚点文档 / 锚点区 | **笔记** / **受保护笔记** | `AnchorDocument` | 动作：`存为笔记`；顶部状态：`🔒 已保护`（AI 不可直接覆盖） |
| 行内 Diff 安全阀 / ChangeProposal / PR / 待审 Hunk | **修改建议** | `ChangeProposal` / `DiffHunk` | `2 处修改建议`；模式切换：`审阅建议` / `编辑`；按钮：`接受` / `拒绝` |
| 动态视图 / 编译动态视图 / 我想要什么 | **AI 视图** / **生成视图** | `ViewIntent` / `ViewCompilerActor` | 动作：`生成视图` / `重新生成` / `存为笔记` |
| 纠偏重编 / 我期望什么不同（Steering Diff） | **调整视图** | `SteeringDiff` | 提示语：`哪里不满意？直接告诉我怎么改…` |
| 个人认知宪法（`constitution.yaml`） | **AI 偏好** | `UserPolicy` | 侧边栏第 3 栏：`偏好`；独立页标题：`AI 偏好` |
| 本页溯源 / 强溯源原始记录 | **来源** / **引用来源** | `citedRawIDs` | 侧边栏第 2 栏：`来源`；气泡弹窗：`引用来源 [#1]` |
| Quick Capture 悬浮窗 | **快速记录** | `QuickCaptureController` | 菜单与提示：`快速记录 (⌥⇧Space)` |
| 书签分组 / 书签管理器 / 嵌套子分组 | **分组** / **子分组** / **书签栏顶层** / **书签管理** | `BookmarkFolder` (`parentID`) / `BookmarkEntry` | 保持自然浏览器心智，强调虚拟收藏不改动原文件 |
| Reasoning 轨 / Fast 轨 / Hybrid RRF | **主力模型** / **轻量模型** / **智能搜索** | `ModelRouterConfig` / `hybridSearch` | 设置页与搜索结果标签（`智能` / `语义` / `关键词`） |
| 加载演示认知库 | **加载示例数据** | `DemoVaultSeeder` | 仅收纳在菜单与设置页 |
| Inline Ghost Text / FIM Completion | **行内补全** / **补全风格** / **补全时启用记忆向量检索** | `InlineCompletionEngine` / `CompletionStyleProfile` / `enableVaultMemorySearch` | 右下角风格胶囊、`Aa` 浮窗、设置页「补全」标签页（内置：认知拓宽 / 锋利续句 / 结构展开 / 记忆关联 / 批判追问；三态触发：自动 / 停顿 / 手动；记忆向量检索默认关闭） |
| Active Context Injection | **正在共享「当前页」** | `shareActiveTabContext` | 右侧 AI 输入框顶部显式共享胶囊，点 `×` 可临时断开 |
| Tool-Calling Agent Mode vs. Read-Only | **自动** / **仅对话** | `AIAgentMode`（`allowTools`） | 右侧 AI 输入框右下角模式切换（`自动` 可操作应用，`仅对话` 纯讨论） |
| `sourceRawEntryID` Link | **已关联笔记：xxx ↗** | `AnchorDocument.sourceRawEntryID` | 随记页中已升级为笔记的条目右上角绿色跳转胶囊 |
| Zen Mode / Focus Mode / Typewriter / TOC | **纯净写作模式** / **段落专注模式** / **打字机居中滚动** / **大纲目录** | `isZenMode` / `EditorPreferences` | `Aa` 版式浮窗与菜单栏快捷键（`⌘⇧\` / `⌘⇧O`） |
| OpenCode Go Auto-Free Route | **OpenCode Go（免费模型）** / **自动优选免费模型** | `OpenCodeGoProvider` (`auto-free`) | 顶部模型切换菜单与设置页 |

---

## 2. UI 文案写作 4 条铁律

1. **动词说人话，不暴露底层机制**：用「存入随记」「生成视图」「立即整理」「接受修改」，不用「Append-Only 落盘」「编译动态视图」「运行调谐循环」「合并 PR」。
2. **不把工程文件路径塞进普通界面**：`raw/YYYY-MM.jsonl`、`compiled/topics/*.md`、`policy/constitution.yaml`、`index.sqlite` 只出现在「设置 → 本地数据与同步」或「偏好源码预览」等专业位置，主界面保持干净。
3. **不发明双套近义词**：全 App 中同一个对象只能有一个名字——比如统一叫「随记」，就不要某处写「碎片」、某处写「原始流」、某处写「日志」。
4. **状态用极简符号 + 短词**：如 `🔒 已保护`、`2 处建议`、`整理中…`，减少大段解释性副标题。
