# HarnessNotes

> **纯原生 macOS 本地优先 AI 个人笔记工作台（Swift 6 + SwiftUI + AppKit）**
> 以浏览器「多标签 + 书签分组 + ⌘K 直达 + 右侧 Harness AI」作为零心智导航骨架，给人类留出 100% 纯粹写作纸张；底层以 Event Sourcing 守护「随记」永不丢失，以安全阀行内「修改建议」守护受保护笔记的人类主权，并以 15 项受控工具让 AI 真正安全协作整个工作区。

---

## 权威文档索引（Single Source of Truth）

| 文档 | 定位 | 状态 |
| :--- | :--- | :--- |
| [docs/00_OVERVIEW_AND_RESEARCH.md](./docs/00_OVERVIEW_AND_RESEARCH.md) | 竞品调研、产品定位与「留 / 改 / 砍」边界 | 权威（已对齐实装） |
| [docs/01_FEATURE_SPEC.md](./docs/01_FEATURE_SPEC.md) | 完整功能规格清单（写作 / 补全 / 随记 / 笔记 / 书签 / Harness Agent / 模型路由） | 权威（已对齐实装） |
| [docs/02_ARCHITECTURE_AND_DATA.md](./docs/02_ARCHITECTURE_AND_DATA.md) | 系统分层架构、代码目录、本地 Vault 规范、SQLite Schema 与技术决策 | 权威（已对齐实装） |
| [docs/03_ROADMAP_AND_ACCEPTANCE.md](./docs/03_ROADMAP_AND_ACCEPTANCE.md) | 已完成里程碑、缺陷清零台账与下一阶段路线图 | 权威（已对齐实装） |
| [docs/04_TERMINOLOGY_GUIDE.md](./docs/04_TERMINOLOGY_GUIDE.md) | 用户界面术语收束规范与文案铁律 | 权威（已对齐实装） |
| [docs/archive/ARCHIVE_INDEX.md](./docs/archive/ARCHIVE_INDEX.md) | 已归档历史文档索引（原 v1.0 蓝图归档记录与替代关系） | 归档索引 |

---

## 核心架构铁律（研发与 AI Agent 必须遵守）

1. **不做传统左侧物理目录树**：导航统一采用「2 层浏览器顶栏（多标签页 + 支持虚拟多级嵌套与拖拽的书签分组栏）+ `⌘K` 悬浮直达」；书签分组仅存于 `policy/bookmarks.json`，绝不移动或删除磁盘上的 `anchors/*.md`。
2. **Event Sourcing 铁律**：`RawStreamStore`（`raw/YYYY-MM.jsonl`）严格 Append-Only，严禁任何修改或删除历史随记的接口；`compiled/` 与 `index.sqlite` 均为可重建衍生层。
3. **受保护笔记安全阀**：任何 `isLocked == true` 的 `AnchorDocument`（`anchors/*.md`），AI 绝不能直接覆写原文，只能提交结构化 `ChangeProposal`（`DiffHunk`）由用户逐条「接受 / 编辑后再接受 / 拒绝」，并自动留存 `anchors/.history/` 版本快照。
4. **Swift 6 严格并发安全**：所有 IO、SQLite、向量检索与网络流式推理均收敛在 `Packages/HarnessCore` 的 `actor` 与 `Sendable` 类型中；`@MainActor` 仅承载 `AppState` 与 UI 状态。
5. **本地优先与零锁定**：所有用户数据以纯文本 JSONL / Markdown / YAML 保存在本地 `~/Documents/HarnessVault/`（支持外部编辑器热重载与同步友好模式）。
6. **界面零黑话**：用户界面层严格遵循 [docs/04_TERMINOLOGY_GUIDE.md](./docs/04_TERMINOLOGY_GUIDE.md)，使用「随记 / 受保护笔记 / 整理 / AI 视图 / 修改建议 / AI 偏好 / 来源 / 补全风格」等日常中文。

---

## 快速构建与测试

- **一键验证门禁（每次改动后必须全绿）**：
  ```bash
  ./scripts/verify.sh
  ```
  依次执行 4 步，任一步失败即中止（`set -euo pipefail`）：
  1. `swift test --package-path Packages/HarnessCore`：核心单元测试（当前基准：**44/44 通过**，其中 `HarnessCoreTests` 23 项 + `WorkspaceStateRegressionTests` 21 项 P0 工作区状态机回归）
  2. `swift build --package-path Packages/HarnessCore --product harness-mcp`：编译本地 MCP Server
  3. `harness-mcp` stdio JSON-RPC 冒烟：在临时 Vault 上发送 `initialize` + `tools/list`，断言返回合法 JSON 且声明全部 6 项工具（结束后自动清理临时目录）
  4. `xcodebuild … -scheme HarnessNotes -configuration Debug build`：编译 macOS 应用
- **单独运行核心单元测试**：
  ```bash
  swift test --package-path Packages/HarnessCore
  ```
- **单独编译 macOS 应用**：
  ```bash
  xcodebuild -project HarnessNotes.xcodeproj \
    -scheme HarnessNotes \
    -configuration Debug \
    -destination 'platform=macOS' \
    -derivedDataPath /tmp/HarnessNotesDerivedData \
    build
  ```
- **代码规模（可验证基准 · 2026-12-07）**：共 70 个 Swift 文件（`HarnessCore` 34 + `HarnessMCPServer` 1 + 测试 2 + `HarnessNotesApp` 33）
  - `Packages/HarnessCore`：34 个核心源码文件（约 9.0k 行）+ `HarnessMCPServer` stdio 可执行入口 + 2 个测试文件（44 项 Swift Testing 用例）
    - `Engine/`（11）：Agent / 补全 / 摄入 / 整理 / 视图编译，以及写作辅助纯逻辑（`TextAuthorshipTracker`、`ClipboardClippingFormatter`、`WikiLinkParser`、`MarkdownInlinePatcher`、`HunkMatcher`）
    - `Storage/`（10）、`LLM/`（7）、`MCP/`（1）、`Models/`（1）
    - `Workspace/`（4）：无 UI 依赖的工作区状态机（标签页导航与关闭恢复、跨文档保存代次、外部 `.md` 原位读写、AI 流式请求代次闸门）
  - `HarnessNotesApp`：33 个 Swift 源码文件（约 18.4k 行）
    - 根目录（2）：`HarnessNotesApp.swift`（入口 / 菜单 / App Intents）、`AppState.swift`（数据模型、存储属性、HarnessCore 句柄与初始化）
    - `State/`（7）：按业务域拆分的 `AppState` 扩展（Bootstrap、Navigation、Bookmarks、Completion、AIAndTools、HarnessTools、AnchorsAndGardening）
    - `AppKit/`（3）+ `AppKit/Editor/`（4）：`MarkdownEditorView` 封装、`LiveMarkdownStyler`、快速记录浮窗；`HarnessTextView` 本体 / 键盘输入 / 编辑原语与粘贴拖拽，以及编辑器 `Coordinator`
    - `Views/`（14）+ `Views/Anchor/`（3）：SwiftUI 视图层；受保护笔记子视图 `NimbalystHunkInlineBlock`（行内修改建议块）、`AnchorHistorySheet`（版本历史弹窗）、`AnchorProvenanceFooter`（底部「来路」）
