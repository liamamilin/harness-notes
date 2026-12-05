# 02. 系统技术架构与数据规范设计

---

## 1. 整体分层架构

```mermaid
flowchart TB
    subgraph UI["表现层 · macOS Native (SwiftUI + AppKit)"]
        Chrome["2 层极简浏览器壳\n(多标签 + 书签栏 + ⌘K 浮层)"]
        Canvas["Main Pane 纯净纸张\n(写作 / 动态视图 / Nimbalyst 行内 Diff)"]
        SidePanel["右侧 AI 协作者\n(页内对话 / 溯源 / 宪法)"]
        HUD["Quick Capture 浮窗 (NSPanel)\n+ MenuBarExtra"]
    end

    subgraph Kernel["Harness 编排内核 · Swift 6 Actors (HarnessCore)"]
        Ingest["IngestionActor\n0延迟落盘 + FTS5 + 异步 Embedding"]
        Garden["GardeningActor\n空闲调谐 + 聚类 + 冲突探测 + 生成 PR"]
        Compiler["ViewCompilerActor\n混合召回 + 视图编译 + 纠偏 + 行内 Diff"]
        Router["ModelRouter\nFast/Local vs. Reasoning + Embedding"]
    end

    subgraph Storage["Event-Sourced 本地透明存储 (~/Documents/HarnessVault)"]
        Raw["raw/YYYY-MM.jsonl\n[只增不改 · 随记真相源]"]
        Anchors["anchors/*.md + .history/\n[受保护笔记 · 仅限审批合并]"]
        Compiled["compiled/topics & insights & views\n[衍生缓存 · 随时重新整理]"]
        Policy["policy/constitution.yaml + bookmarks.json\n+ steering_history.jsonl"]
        SQLite["index.sqlite\nGRDB + FTS5 + Accelerate 本地向量"]
    end

    UI --> Kernel
    Kernel --> Storage
```

---

## 2. 工程目录与模块边界

采用 **双层解耦结构**（已在当前仓库落地）：
- **`Packages/HarnessCore`**（纯 Swift 6 Package，不依赖 AppKit / SwiftUI）：
  - 封装全部领域模型、文件存储、GRDB/FTS5/向量索引、LLM/Embedding 协议、Harness 三大 Actor。
  - 可脱离 UI 直接通过 `swift test` 秒级验证并发安全与核心不变量（Event Sourcing 铁律、锚点锁隔离、行内 Diff 合并）。
- **`HarnessNotesApp`**（macOS App Target，依赖 `HarnessCore`）：
  - 仅负责 `@MainActor` 状态管理（`AppState`）、SwiftUI 视图层、AppKit 性能关键组件（`NSPanel` 全局浮窗、`NSTextView` / TextKit 2 编辑器封装、Carbon 全局热键）。
  - 关闭 App Sandbox（或配合 Security-Scoped Bookmark），保证用户可自由选择本地目录或 iCloud 目录作为 Vault。

---

## 3. 本地 Vault 文件系统规范（透明、可读、可备份）

```text
~/Documents/HarnessVault/
├── raw/                             # [不可变真相源] Append-Only，AI 严禁修改/删除
│   ├── 2026-12.jsonl                # 按月分片，每行一条 ISO8601 JSON (RawEntry)
│   └── assets/                      # 图片、PDF、音频等附件，按 YYYY-MM 归档
│       └── 2026-12/
├── anchors/                         # [人类主权区] 标准 Markdown，兼容任何编辑器
│   ├── .anchors.json                # 锚点元数据清单（id、isLocked、updatedAt）
│   ├── .history/                    # [P1] 每次合并 Diff 或保存的轻量版本快照
│   └── harnessnotes-architecture.md
├── compiled/                        # [可销毁衍生层] 随时基于 raw/ + policy/ 全量重编
│   ├── topics/                      # Gardening 生成的主题聚类摘要
│   ├── insights/                    # 苏格拉底冲突与回顾洞察卡片
│   ├── views/views.json             # 缓存的动态视图（ViewIntent）
│   └── proposals.json               # 锚点区待审变更建议（ChangeProposal + DiffHunk）
├── policy/                          # [个人认知宪法与导航偏好]
│   ├── constitution.yaml            # 人类可读 YAML（聚类/风格/节奏/护栏）
│   ├── bookmarks.json               # 书签分组与收藏快捷方式（重建 compiled/ 时保留）
│   └── steering_history.jsonl       # Append-Only 纠偏演化日志
└── index.sqlite                     # [可重建衍生索引] GRDB + FTS5 + sqlite-vec
```

> **多设备同步防冲突约定**：如果用户把 `HarnessVault` 放入 iCloud Drive / Git / Syncthing，后续应支持将 `index.sqlite` 放置在本地缓存路径（`~/Library/Caches/HarnessNotes/<vault-hash>/index.sqlite`），确保跨设备只同步纯文本 JSONL / Markdown / YAML，彻底杜绝 SQLite 二进制同步损坏。

---

## 4. SQLite Schema 演进设计（GRDB + FTS5 + 本地向量）

| 表名 | 用途 | 阶段 |
| :--- | :--- | :--- |
| `raw_entries` | 映射 `raw/*.jsonl` 的结构化只读镜像（`id`, `created_at`, `content`, `source`, `metadata_json`） | **已实现 (M1)** |
| `raw_entries_fts` | FTS5 虚拟表（`unicode61` 分词 + 中文 `LIKE` 补充回退） | **已实现 (M1)** |
| `entry_embeddings_meta` | 记录每条记录已向量化的模型、维度与更新时间（换模型自动触发重算） | **已实现 (M2)** |
| `entry_vectors` | 单文件 SQLite `Float32` BLOB + L2 范数表，配合 Apple Accelerate `vDSP_dotpr` SIMD 加速余弦近邻与 RRF 混合融合（十万级以上可无缝切 `sqlite-vec`） | **已实现 (M2)** |
| `entry_enrichments` | 轻量本地模型提取的实体、主题候选、时间提及与摘要句（可随时重建） | **待实现 (M4+)** |
| `gardening_runs` | 当前已落盘至 `compiled/gardening_runs.json`（运行游标、耗时与产出统计） | **已实现 (M3)** |

---

## 5. 核心关键流程时序

### 流程 A：锚点区 Nimbalyst 行内 Diff 安全阀闭环

```mermaid
sequenceDiagram
    actor User as 用户
    participant UI as Main Pane (锚点纸张) + AI 栏
    participant Compiler as ViewCompilerActor
    participant Store as AnchorStore
    participant Disk as anchors/*.md

    User->>UI: 在锁定锚点页向右侧 AI 提修改要求
    UI->>Compiler: proposeAnchorInlineEdit(anchor, instruction)
    Note over Compiler: 检查 anchor.isLocked == true<br/>严禁调用直接写入接口
    Compiler->>Compiler: 召回相关原始流 + 注入 UserPolicy + 调用 Reasoning 模型
    Compiler->>Store: submitProposal(ChangeProposal + DiffHunks[])
    Store-->>UI: 返回新待审 Hunks（不改动 .md 原文件）
    UI-->>User: 在文档对应段落就地渲染红删绿增 Diff 块
    User->>UI: 逐块点击「接受此块」或「拒绝」
    alt 用户接受某块 Hunk
        UI->>Store: acceptHunk(proposalID, hunkID)
        Store->>Disk: 保存快照至 .history/ 后精确合并该块写入 .md
    else 用户拒绝某块 Hunk
        UI->>Store: rejectHunk(proposalID, hunkID)
        Note over Disk: 原文档零修改
    end
```

---

## 6. 关键技术选型与风险控制

1. **编辑器演进策略**：
   - 保持 `MarkdownEditorView` 抽象协议不变；先用原生 AppKit `NSTextView`（已具备居中舒适版心、大行距、原生中文输入法与 `⌘↩`）稳住写作手感；
   - 在 Milestone 3 独立拉分支验证 `nodes-app/swift-markdown-engine` 在 macOS 26 / Swift 6.4 下的编译、中文 IME 兼容性与性能，通过后再无缝替换内部实现。
2. **本地向量检索（Accelerate SIMD → `sqlite-vec` 演进）**：
   - 已在 Milestone 2 落地单文件 SQLite `entry_vectors` + Apple Accelerate `vDSP_dotpr` SIMD 精确余弦近邻 + RRF 混合检索，搭配零配置离线的 Apple `NaturalLanguage` 语义向量与 Ollama / OpenAI / Gemini Embedding；万级笔记亚毫秒级精确召回且零外部依赖。
   - 未来库规模达到十万级以上时，可保持 `DatabaseManager` 接口不变无缝升级为 `sqlite-vec` `vec0` ANN 索引。
3. **深色 / 浅色原生视觉体系（`HarnessTheme`）**：
   - 使用语义化动态色彩（`NSColor(name:dynamicProvider:)`）区分标签栏、书签栏、写作纸张与右侧 AI 栏表面，避免系统 `underPageBackgroundColor` 在浅色模式下发灰。
4. **Swift 6 严格并发护栏**：
   - 所有 IO、SQLite、网络流式请求全部收敛在 `actor` 与 `Sendable` 类型中；
   - `@MainActor` 仅持有 `AppState` 视图状态，保证主线程 60/120fps 丝滑写作。
