> [!WARNING]
> **已归档历史蓝图（2026-12-05）**：本目录原为 `HarnessNotes_Blueprint/`（v1.0 立项阶段设计草案），其中部分技术选型与路线图已过时或与实装代码存在冲突。
> 请以权威文档为准：项目入口 [README.md](../../../README.md)、架构规范 [02_ARCHITECTURE_AND_DATA.md](../../02_ARCHITECTURE_AND_DATA.md)、完整归档映射见 [ARCHIVE_INDEX.md](../ARCHIVE_INDEX.md)。

# HarnessNotes — 阶段设计蓝图 (v1.0)

> **核心范式转移**：从 `笔记软件 + LLM`（命令式整理）转向 `LLM + Harness + 笔记底层`（声明式管理）。

## 项目愿景
传统笔记软件（Obsidian / Notion / Roam）将大量认知带宽消耗在“安放信息”上（建目录、起标题、打标签、定期重构）。本项目旨在打造一款 **macOS 纯原生（Swift / SwiftUI / AppKit）** 的个人认知操作系统：
- **人只负责**：记录（Write）与表达三个认知原语。
- **Harness 负责**：静默摄入、后台园艺、按需编译视图与差异纠偏。
- **笔记层退居底层**：作为不可变的原始日志库与可重编的知识存储。

## 三个核心认知原语
1. **我想要什么（Intent / View）**：消灭目录树，按需实时编译动态视图。
2. **我期望什么不同（Diff / Steering）**：消灭手动重构，通过自然语言纠偏驱动视图与结构演化。
3. **我的偏好是什么（Policy / Taste）**：将个人隐性习惯显性化为长期约束（个人认知宪法），指导所有后台 Agent 行为。

## 目录说明
- `01_ARCHITECTURE.md`：纯 Swift macOS 整体架构、双层存储（Event Sourcing）与流沙区/锚点区权限模型。
- `02_DATA_MODELS.md`：核心 Swift 数据结构定义与本地文件目录规范。
- `03_HARNESS_ENGINE.md`：Harness 调谐循环、后台园艺机制与三大原语的工程映射。
- `04_MVP_ROADMAP.md`：分阶段 MVP 开发路线图（从最小可用闭环到完整形态）。
- `AGENT_INSTRUCTIONS.md`：可直接提供给 Antigravity 等 AI 编程工具的项目上下文与开发规范。
