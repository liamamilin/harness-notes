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

- **运行核心单元测试**（当前基准：18/18 通过）：
  ```bash
  swift test --package-path Packages/HarnessCore
  ```
- **编译 macOS 应用**：
  ```bash
  xcodebuild -project HarnessNotes.xcodeproj \
    -scheme HarnessNotes \
    -configuration Debug \
    -destination 'platform=macOS' \
    -derivedDataPath /tmp/HarnessNotesDerivedData \
    build
  ```
- **代码规模（可验证基准）**：
  - `Packages/HarnessCore`：25 个核心源码文件（Engine / LLM / MCP / Models / Storage）+ `HarnessMCPServer` stdio 可执行入口 + `HarnessCoreTests`
  - `HarnessNotesApp`：19 个 Swift 源码文件（AppKit 编辑器与浮窗 / SwiftUI 视图 / App Intents / `AppState`）
