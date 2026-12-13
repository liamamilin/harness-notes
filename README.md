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
  首次验证或更新前端依赖后，先运行 `npm --prefix EditorWeb ci`。
  ```bash
  ./scripts/verify.sh
  ```
  1. 运行 EditorWeb 测试，并重建到内存检查应用中的脚本和第三方声明是否最新。前端修改后运行 `npm --prefix EditorWeb run build` 更新产物。
  2. `swift test --package-path Packages/HarnessCore` 运行核心行为与工作区回归测试。验收记录见 [成品交付账本](./docs/03_ROADMAP_AND_ACCEPTANCE.md#2-成品交付账本)。
  3. `swift build --package-path Packages/HarnessCore --product harness-mcp` 编译本地 MCP Server。
  4. 在临时 Vault 上发送 `initialize` 和 `tools/list`，检查 MCP 是否返回合法 JSON 以及全部 6 项工具。
  5. `xcodebuild … -scheme HarnessNotes -configuration Debug build` 编译 macOS 应用。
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
- **构建完整本机验收包**：`./scripts/install_app.sh --package-only`。通过回归门禁后构建 Release，并把 `harness-mcp` 放进应用包。需安装时，正常退出旧版，再运行 `./scripts/install_app.sh`。
- **连接 MCP 客户端**：将 HarnessNotes 放到日常使用的位置，在「设置 → 数据与同步」复制客户端配置。配置使用应用包内的 `harness-mcp` 和当前 Vault。移动应用或切换 Vault 后，重新复制配置。
- **搬家或恢复**：复制整个 Vault 目录，在「设置 → 数据与同步」选择副本。书签、笔记历史与来源关系随目录保留。两处编辑发生冲突时，App 会保留草稿并提供另存入口。
- **模型密钥**可在应用设置中保存到 Keychain。OpenCode Go 和 DeepSeek 也支持 `OPENCODE_API_KEY` 和 `DEEPSEEK_API_KEY`，或用 `OPENCODE_ENV_FILE` 和 `DEEPSEEK_ENV_FILE` 明确指定配置文件。默认配置文件分别为 `~/.opencode/.env` 和 `~/.harness-notes/.env`。
- **代码规模（2026-12-13）**共有 73 个 Swift 文件，以及可视化编辑器源文件 `EditorWeb/` 和随 App 打包的 `HarnessNotesApp/VisualResources/`。
  - `Packages/HarnessCore` 有 35 个核心源码文件、`HarnessMCPServer` stdio 入口和 2 个测试文件。
    - `Engine/`（12）包含 Agent、补全、摄入、整理、视图编译和写作辅助。
    - `Storage/`（10）、`LLM/`（7）、`MCP/`（1）、`Models/`（1）
    - `Workspace/`（4）：无 UI 依赖的工作区状态机（标签页导航与关闭恢复、跨文档保存代次、外部 `.md` 原位读写、AI 流式请求代次闸门）
  - `HarnessNotesApp` 有 35 个 Swift 源码文件。
    - 根目录（2）：`HarnessNotesApp.swift`（入口 / 菜单 / App Intents）、`AppState.swift`（数据模型、存储属性、HarnessCore 句柄与初始化）
    - `State/`（7）：按业务域拆分的 `AppState` 扩展（Bootstrap、Navigation、Bookmarks、Completion、AIAndTools、HarnessTools、AnchorsAndGardening）
    - `AppKit/`（4）和 `AppKit/Editor/`（4）实现 Markdown 源码编辑器、实时样式、快速记录浮窗和本机语音转写。
    - `Views/`（15）和 `Views/Anchor/`（3）实现 SwiftUI 界面、可视化编辑器、行内修改建议、版本历史与来源。
