# 归档内容索引与替代关系（Archive Index）

> 本文档记录所有因架构演进或阶段收口而失效的历史文档归档位置、归档原因与权威替代来源。
> 遵循 **只归档、不永久删除** 原则，保留完整历史脉络供审计追溯。

| 归档路径 | 原路径 | 归档日期 | 归档原因 | 权威替代来源 |
| :--- | :--- | :--- | :--- | :--- |
| [blueprint-v1/README.md](./blueprint-v1/README.md) | `HarnessNotes_Blueprint/README.md` | 2026-12-05 | v1.0 立项阶段蓝图总览，已被当前仓库入口与完整调研定位取代 | [README.md](../../README.md)、[00_OVERVIEW_AND_RESEARCH.md](../00_OVERVIEW_AND_RESEARCH.md) |
| [blueprint-v1/01_ARCHITECTURE.md](./blueprint-v1/01_ARCHITECTURE.md) | `HarnessNotes_Blueprint/01_ARCHITECTURE.md` | 2026-12-05 | 与实装架构冲突（原假设使用 `swift-markdown-engine` 与 `sqlite-vec`，实装为原生 `LiveMarkdownStyler` + Accelerate SIMD `entry_vectors`） | [02_ARCHITECTURE_AND_DATA.md](../02_ARCHITECTURE_AND_DATA.md) |
| [blueprint-v1/02_DATA_MODELS.md](./blueprint-v1/02_DATA_MODELS.md) | `HarnessNotes_Blueprint/02_DATA_MODELS.md` | 2026-12-05 | 模型字段与 Vault 目录已大幅扩展（缺 `AnchorSnapshot`、`sourceRawEntryID`、书签、补全风格、会话与标签页持久化等） | [02_ARCHITECTURE_AND_DATA.md](../02_ARCHITECTURE_AND_DATA.md)、[CoreModels.swift](../../Packages/HarnessCore/Sources/HarnessCore/Models/CoreModels.swift) |
| [blueprint-v1/03_HARNESS_ENGINE.md](./blueprint-v1/03_HARNESS_ENGINE.md) | `HarnessNotes_Blueprint/03_HARNESS_ENGINE.md` | 2026-12-05 | 仅覆盖早期三原语设想，未覆盖已落地的 15 工具 `AgentHarnessEngine`、`GardeningActor` 与 `InlineCompletionEngine` | [01_FEATURE_SPEC.md](../01_FEATURE_SPEC.md)、[02_ARCHITECTURE_AND_DATA.md](../02_ARCHITECTURE_AND_DATA.md) |
| [blueprint-v1/04_MVP_ROADMAP.md](./blueprint-v1/04_MVP_ROADMAP.md) | `HarnessNotes_Blueprint/04_MVP_ROADMAP.md` | 2026-12-05 | 全部为初始化阶段未勾选 `[ ]` 任务，与当前已完成 M1–M4 及多轮功能迭代的真实状态冲突 | [03_ROADMAP_AND_ACCEPTANCE.md](../03_ROADMAP_AND_ACCEPTANCE.md) |
| [blueprint-v1/AGENT_INSTRUCTIONS.md](./blueprint-v1/AGENT_INSTRUCTIONS.md) | `HarnessNotes_Blueprint/AGENT_INSTRUCTIONS.md` | 2026-12-05 | “第一步任务建议”仍停留在冷启动建工程阶段，易误导后续 Coding Agent；其中有效的 5 条核心架构铁律已升级合并至根目录权威说明 | [README.md](../../README.md)、[04_TERMINOLOGY_GUIDE.md](../04_TERMINOLOGY_GUIDE.md) |
