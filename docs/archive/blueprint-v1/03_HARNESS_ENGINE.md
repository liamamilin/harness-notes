# 03. Harness 编排引擎设计

Harness 是整个系统的操作系统内核，采用类似 Kubernetes 的 **声明式调谐循环（Reconciliation Loop）**。

## 1. 三大核心 Actor 模块

### A. IngestionActor（无摩擦摄入）
- **触发时机**：用户在极简输入框按下 `Cmd + Enter` 或全局快捷键提交。
- **执行步骤**：
  1. 立即将原文追加写入 `raw/YYYY-MM.jsonl`（确保 0 延迟、永不丢失）。
  2. 写入 `index.sqlite` 的 FTS5 全文表。
  3. 异步调用 Embedding 模型生成向量，写入 `sqlite-vec`。
  4. 轻量级分类：提取实体、时间引用与主题候选，不打扰用户写作。

### B. GardeningActor（后台自主园艺）
- **触发时机**：系统空闲时 / 定时任务 / 累积满 N 条新碎片。
- **核心任务**：
  1. **读取约束**：加载 `policy/constitution.yaml` 与最近的 `steering_history.jsonl`。
  2. **流沙区聚类**：对未锁定的碎片进行去重、主题聚合，更新 `compiled/` 下的主题卡片。
  3. **矛盾与关联探测**：对比新碎片与历史观点，若发现冲突，生成一张“苏格拉底式回顾卡片”推给用户确认。
  4. **锚点区 PR 生成**：若新碎片与 `anchors/` 中某篇锁定文档高度相关，生成 `ChangeProposal` 等待审批。

### C. ViewCompilerActor（按需视图编译 & 差异纠偏）
- **响应「我想要什么」**：
  - 接收用户自然语言意图 -> 混合检索（FTS5 + `sqlite-vec`）召回 Top-K 原始流与相关锚点 -> 注入 `UserPolicy` -> 流式编译出动态视图（时间线 / 对比表 / 大纲），并强制附带 `citedRawIDs` 溯源链接。
- **响应「我期望什么不同」**：
  - 接收用户对当前视图的 Diff 反馈 -> 重新编译视图 -> 询问用户：“是否将这次调整沉淀为长期偏好规则？” -> 若确认，自动写入 `constitution.yaml`。

---

## 2. 防止 AI 失控的工程护栏
1. **强制溯源（Citation-First）**：编译视图中的每一段总结，必须绑定原始 `RawEntry.id`，用户点击即可展开原话。
2. **只增不改（Append-Only Raw）**：文件系统权限与代码逻辑双重保证，`RawStreamStore` 仅暴露 `append()` 与 `read()` 接口，不提供 `update()` 或 `delete()`。
3. **Token 与成本控制**：
   - 日常摄入与基础提取使用轻量快速模型（或本地小模型）。
   - 深度园艺、观点冲突发现与动态视图编译使用高推理能力模型。
