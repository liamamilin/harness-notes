# 04. MVP 分阶段开发路线图

遵循“先跑通最小闭环、让自己天天用起来”的原则，分为 4 个阶段：

## Phase 1：极简捕捉与原生写作（Week 1-2）
- [ ] 初始化 macOS SwiftUI + AppKit 工程，配置 `GRDB.swift` 与 `swift-markdown-engine`。
- [ ] 实现全局快捷键唤起（Quick Capture 浮窗）与主界面极简输入流（彻底无目录树）。
- [ ] 实现 `RawStreamStore`（Append-Only JSONL 落盘 + FTS5 索引）。
- [ ] 实现基础的 `LLMProvider` 协议（支持配置 API Key 与流式响应）。

## Phase 2：动态视图与「我想要什么」（Week 3-4）
- [ ] 集成 `sqlite-vec` 实现本地混合检索（关键词 + 向量）。
- [ ] 实现 `ViewCompilerActor`：输入自然语言意图，实时编译带溯源链接的动态视图。
- [ ] 支持将满意的动态视图一键固化（Pin）为「锚点区」Markdown 文档。

## Phase 3：偏好宪法与「我期望什么不同」（Week 5-6）
- [ ] 实现 `UserPolicy`（`constitution.yaml`）编辑器与注入机制。
- [ ] 实现视图内联纠偏（Steering Diff）：用户直接对视图提修改意见，系统重编并可选沉淀为长期偏好。
- [ ] 实现 `GardeningActor` 后台定时任务：自动聚类流沙区碎片，生成每日/每周洞察卡片。

## Phase 4：锚点区 PR 审查体验（Week 7-8）
- [ ] 实现 `ChangeProposal` 生成机制：后台自动将新碎片匹配到相关锚点文档。
- [ ] 实现行内 Diff 审查 UI（类似 GitHub PR / Nimbalyst 体验），支持一键 Accept / Reject。
- [ ] 支持基于 `raw/` 一键全量重编 `compiled/`。
