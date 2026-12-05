# 01. 系统架构设计（Pure Swift macOS）

## 1. 技术栈选型（一步到位纯原生）
- **开发语言与框架**：Swift 6 + SwiftUI + AppKit（关键性能与编辑体验下沉至 AppKit）
- **并发模型**：Swift Concurrency（`async/await` + `Actor` 隔离 Harness 后台任务与 UI 渲染）
- **原生 Markdown 编辑器**：集成 `nodes-app/swift-markdown-engine`（基于 TextKit 2，支持实时渲染、双链、代码块、LaTeX、Writing Tools）
- **本地存储与索引**：
  - 原始数据：本地文件系统（Markdown + JSONL），配合 `FSEvents` 监听变动
  - 结构化与全文索引：`GRDB.swift`（SQLite）+ `FTS5`
  - 本地向量检索：`sqlite-vec`（单文件本地数据库，零外部服务依赖）
- **LLM 接入层**：抽象 `LLMProvider` 协议（纯 Swift `URLSession` SSE 流式请求），支持 OpenAI / Anthropic / Gemini / 本地 Ollama / MLX Swift。

---

## 2. 三层架构职责划分

```text
+-------------------------------------------------------+
|  LLM 交互与推理层 (Frontend & Reasoning)               |
|  - 全局极简输入流 (无目录/无标题焦虑)                    |
|  - 动态视图渲染器 (Just-in-Time UI)                    |
|  - Diff 审查与偏好配置界面                              |
+-------------------------------------------------------+
                          |
                          v
+-------------------------------------------------------+
|  Harness 编排内核 (The Reconciliation Kernel)          |
|  - Ingestion Actor: 清洗、实体提取、时间戳、静默入库     |
|  - Gardening Actor: 后台聚类、去重、冲突发现、摘要编译   |
|  - Steering Engine: 捕获用户 Diff，更新视图与 Policy    |
+-------------------------------------------------------+
                          |
                          v
+-------------------------------------------------------+
|  底层持久化记忆库 (Event-Sourced Storage)               |
|  - [Raw Stream]    不可变原始日志 (Append-Only)         |
|  - [Compiled Wiki] AI 编译出的结构化知识库 (可一键重编)  |
|  - [Anchor Zone]   用户锁定的核心文档 (只读 + PR 建议)   |
+-------------------------------------------------------+
```

---

## 3. 解决两大核心痛点的架构机制

### 痛点一：记忆漂移与“黑盒焦虑” -> Event Sourcing 双层存储
- **原始流层（Raw Stream）**：用户输入的每一条文字、摘录、语音转写均以 Append-Only 方式写入本地日志（如 `raw/2026-12.jsonl`）。**AI 绝对无权修改或删除原始流**。
- **编译视图层（Compiled Wiki）**：Harness 在后台读取原始流，结合 `UserPolicy` 生成结构化实体、主题聚合与摘要。任何时候换了更强模型或修改了偏好，均可基于原始流一键重编（Rebuild），彻底消除数据被改坏的焦虑。

### 痛点二：人机协作冲突 -> “流沙区 vs. 锚点区”权限隔离
- **流沙区（Sand Zone，默认全托管）**：随手记录的碎片、草稿处于 `unlocked` 状态，Harness 拥有完全的聚类、提炼与重组权限。
- **锚点区（Anchor Zone，人为接管）**：用户亲手精修或点击 `Pin（锁定）` 的核心文档进入 `locked` 状态。Harness 失去直接写入权，当后台发现新碎片与锚点文档相关时，只能生成 **ChangeProposal（类似 Git PR 的行内 Diff 卡片）**，由用户一键 Accept / Reject / 修改。
