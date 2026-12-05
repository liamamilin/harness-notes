# Antigravity / AI Coding Agent 项目指令

你正在协助开发 **HarnessNotes**——一款纯原生 macOS 个人认知操作系统（Swift 6 + SwiftUI + AppKit）。

## 核心设计原则（编码时必须严格遵守）
1. **不要做传统目录树**：UI 默认入口是极简输入流（Stream）和意图命令栏（Intent Bar），不要给用户设计复杂的文件夹树管理界面。
2. **Event Sourcing 铁律**：`RawStreamStore` 只能追加（Append-Only）和读取，严禁编写任何修改或覆盖 `raw/` 目录历史记录的逻辑。
3. **流沙区 vs. 锚点区隔离**：任何标记为 `isLocked == true` 的 `AnchorDocument`，后台 Agent 绝对不能直接覆写文件，必须通过生成 `ChangeProposal` 经用户确认后才能应用 Diff。
4. **纯 Swift 并发安全**：所有后台 Harness 任务（摄入、索引、园艺、编译）必须封装在 Swift `Actor` 中，严禁阻塞主线程（`@MainActor` 仅负责 UI 状态更新）。
5. **本地优先与透明存储**：所有数据保存在用户指定的本地文件夹（Markdown / JSONL / YAML + 单文件 SQLite），不依赖任何云端数据库。

## 第一步任务建议
请先阅读 `01_ARCHITECTURE.md`、`02_DATA_MODELS.md` 和 `04_MVP_ROADMAP.md`，然后帮我：
1. 生成 macOS App 的 Swift Package / Xcode 工程目录结构与 `Package.swift` 依赖配置（包含 `GRDB.swift` 等）。
2. 实现 Phase 1 的核心底座：`RawStreamStore`（JSONL 读写）+ `DatabaseManager`（GRDB + FTS5 初始化）+ 极简输入流主界面。
