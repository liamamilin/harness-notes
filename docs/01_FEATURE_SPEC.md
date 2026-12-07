# 01. HarnessNotes 完整功能规格清单 (PRD)

> **可验证基准日期**：2026-12-07（`./scripts/verify.sh` 4 步全绿，`HarnessCore` 单测 44/44 通过；状态标注：`[已实现]` = 已在代码库落地并经编译/单测验证；`[规划中]` = 下一阶段待做）。
> 界面文案统一遵循 [04_TERMINOLOGY_GUIDE.md](./04_TERMINOLOGY_GUIDE.md)（用户侧使用「随记 / 受保护笔记 / 整理 / AI 视图 / 修改建议 / AI 偏好 / 来源 / 补全风格」，工程术语仅用于内核说明）。

---

## 模块 A：浏览器隐喻工作台与原生写作体验（Workspace & Writing）

### A1. 界面骨架（2 层极细顶栏 + 双栏工作区 + 浮层）
- **第 1 层 · 标签与极轻工具栏** `[已实现]`
  - 多标签页：支持同时打开多个独立写作页、随记归档、AI 整理中心、AI 视图、受保护笔记、AI 偏好、书签管理与外部 `.md` 文件；支持 `⌘T` 新建写作页、`⌘W` 关闭、`⌘⇧T` 按后进先出恢复刚关闭的标签（含未保存草稿，最多 10 条）、右键「关闭其他标签页」、`⌘1`–`⌘9` 快捷切换（`⌘9` 为最后一个）、`⌘[` / `⌘]` 历史后退前进；重复打开同一笔记或外部文件时复用已有标签，只剩 1 个标签时关闭操作不会清空标签栏。
  - 标签栏与 macOS 左上角红黄绿窗口按钮水平齐平（`WindowChromeConfigurator`）。
  - **Chrome 风格打开标签页会话恢复**：实时持久化 `compiled/workspace_tabs.json`，重启后自动恢复所有标签页与当前激活页；切出窗口或退出 App 时强制落盘草稿与标签状态。
  - 右侧轻量工具组：`🔍 搜索 / 提问 (⌘K)`、模型状态与切换菜单（含 OpenCode Go 免费模型与本地 Ollama）、快速记录 (`⚡`)、右侧 AI 助手开关 (`⌘\`)。
- **第 2 层 · 极细书签栏（32pt 固定高度 · Chrome 级嵌套与拖拽）** `[已实现]`
  - 彻底取代传统左侧物理目录树，严格区分「写作入口」与「虚拟书签收藏」（仅维护 `policy/bookmarks.json`，不移动或删除原 `.md` 文件）。
  - 左侧固定入口：`随记`（显示总条数）与 `整理`（有未读思考提醒时亮橙点）。
  - 中间横向平铺：多级嵌套书签分组（点击弹出原生级联 `NSMenu`，有待审修改建议时递归亮橙点）+ 顶层置顶书签；全程支持原生拖拽（调整顺序、拖入分组嵌套、拖至右侧「松手置顶」区移回书签栏顶层，内置防成环校验）。
  - 右侧 Chrome 式 `☆/★` 收藏浮窗（`⌘D`，支持缩进式多级分组选择与即时新建子分组）与独立「书签管理」页（左侧可展开多级树、可点击与可拖放面包屑、子分组卡片与条目拖拽排序/跨级移动）。
- **`⌘K` / `⌘L` 悬浮命令栏** `[已实现]`
  - 支持 `↑ / ↓` 键盘导航、`↩` 直达、实时联想受保护笔记、AI 视图、随记（智能搜索命中片段），并置顶「生成 AI 视图」入口。

### A2. Main Pane：统一原生 Markdown 编辑器与沉浸写作
- **统一 AppKit 写作内核（`MarkdownEditorView` + `LiveMarkdownStyler`）** `[已实现]`
  - 写作页与受保护笔记共用同一套原生 `NSTextView` 编辑器，100% 纯粹纸张无嵌套卡片，居中舒适版心，启用 macOS 15.1+ **Apple Writing Tools**。
  - **实时排版与非当前行语法隐藏（Live Preview）**：边写边渲染 H1–H3、粗体、斜体、删除线、高亮 `==`、行内/围栏代码、链接、`[[双向引用]]`、表格行、引用左侧竖线、分割线细线、待办复选框与 `#标签`；非光标所在行自动隐藏 Markdown 语法符号，光标移入立即显露；中文输入法 `hasMarkedText()` 组词态 100% 避让且不污染 `⌘Z` 撤销栈。
  - **高频编辑手感**：智能列表/待办/引用 `↩` 续行与空项退出、`Tab`/`⇧Tab` 缩进、格式化快捷键（`⌘B`/`⌘I`/`⌘E`/`⌘⇧X`/`⌘⇧H`/`⌘⇧L`/`⌘⌥1-3`）、选中智能包裹、选中文字粘贴 URL 自动成 `[文字](url)`、原生文内查找替换（`⌘F`/`⌥⌘F`）、点击复选框直接勾选、`⌘+点击` 打开链接或跳转 `[[笔记]]`（支持 `[[标题|显示名]]` 与 `[[标题#小节]]`）。
  - **行级编辑与成对符号**：`⌥↑` / `⌥↓` 上下移动当前行、`⌘⇧D` 复制当前行（均可 `⌘Z` 一步撤销）；输入 `(`、`[`、`"`、`` ` ``、`「` 等自动成对闭合并将光标置于中间，空对中 `Backspace` 成对删除；中文输入法组词期间不触发。
  - **表格快捷编辑**：在 Markdown 表格行内 `Tab` / `⇧Tab` 依次跳格并选中单元格内容（末格 `Tab` 跳到下一行首格）；表格行尾 `↩` 自动新增同列数空行并将光标置入第 1 格。
  - **文字来源标注（作者归属追踪）**：会话级记录 AI 生成（接受幽灵补全、AI 工具写入写作页、采纳 AI 修改提案）与粘贴进来的文字区间，以紫色 / 青色细下划线与淡底色区分，人类在其中改写的字自动归为本人；`Aa` 版式浮窗可开关「标注文字来源（AI / 粘贴）」并显示 AI / 粘贴字数统计。仅存于内存，不写入 `.md` 文件。
  - **轻交互浮窗**：`/` 斜杠命令面板（标题/待办/引用/代码块/Mermaid/表格/分割线/日期）、`[[` 笔记/主题双向引用补全、`#` 历史标签补全、选中文字悬浮工具条（格式 + **润色 / 精简 / 找漏洞 / 问 AI**）。
  - **编辑态内联图片画廊 + 灯箱**：支持 `⌘V` 粘贴截图与拖拽图片自动归档至 `raw/assets/YYYY-MM/`，顶部出现缩略图条，点击可弹出灯箱查看大图。
  - **沉浸长文环境**：`Aa` 版式浮窗支持切换无衬线/衬线/等宽字体、字号缩放（`⌘=`/`⌘-`/`⌘0`）、窄/中/宽版心、段落专注模式、打字机居中滚动、浮动大纲目录（`⌘⇧O`）与纯净写作模式（`⌘⇧\`）；右下角展示选中/全文字数与预计阅读时间。
  - **离线原生 Mermaid 图表渲染**：受保护笔记审阅模式与 AI 视图均支持纯 SwiftUI 离线渲染 `flowchart` / `graph` / `sequenceDiagram` 并切换查看源码。
- **外部 `.md` 原位编辑与编辑 / 分屏 / 阅读三态** `[已实现]`
  - 通过 `⌘O`、Finder「打开方式」或 `open -a HarnessNotes 文件.md` 打开任意本地 Markdown 文件（`Info.plist` 已声明 `net.daringfireball.markdown` 文档类型），复用当前主窗口以「外部文件（原位编辑）」标签打开，修改停顿 600ms 自动写回原路径（也可 `⌘S` 立即保存，顶栏显示「已原位保存 / 编辑中…」），不在 `anchors/` 生成副本；同一文件重复打开复用已有标签。
  - 外部文件顶栏提供 **编辑 / 分屏 / 阅读** 三态：分屏为左侧编辑、右侧实时渲染，阅读态整页渲染；渲染区可直接勾选待办复选框并一键复制代码块。受保护笔记提供「阅读」开关（同一张纸收起全部语法符号）与「分屏渲染预览（含 Mermaid 图表）」开关。
- **行内幽灵字补全（Inline Ghost Text）与补全风格管理** `[已实现]`
  - **纯渲染层幽灵字（Copilot 式自然折行）**：短句直接绘制在光标右侧（附极轻 `Tab` 胶囊）；光标后无正文遮挡时自动以 `firstLineHeadIndent` 沿当前行自然折行续写，仅当光标后方已有文本会被遮挡时才退化为光标行正下方浮卡；绝不写入 `NSTextStorage`，零自动保存/撤销栈污染。
  - **触发、防误触与缓存**：三态触发模式（**自动触发**默认 `300ms` / **停顿触发**默认 `900ms` / **仅手动触发**）+ 词中防误触守卫（`isWordContinuationScalar`，避免在英文/汉字词中间打断输入）+ 随时 **`⌥Tab`** 手动触发；**`Tab`** 接受全部、**`⌘→`** 按自然标点逐句接受、**`Esc`** 忽略；内置前端 LRU + 前缀续接缓存（`InlineCompletionCache`，32 条 / 5 分钟 TTL，自动触发命中零延迟零 Token，手动 `⌥Tab` 绕过缓存强制重生成）。
  - **中英双语、高密度共创提示与自定义 Token 预算**：自动识别光标前文语言（中/英），英文自动切换英文系统提示与风格指令并按 `2.4x` 放宽字符预算；支持自定义最大输入 Token 预算（默认 `2048`）与最大输出 Token 上限（默认 `0` 不限制、由客户端实时断流），请求侧显式开启 `disableThinking`（关闭推理思考链，DeepSeek 透传 `reasoning_effort: "none"`）；**「补全时启用记忆向量检索」开关默认关闭**，开启后才按风格融合本地向量召回的历史随记与笔记标题。
  - **多风格管理与可靠持久化**：内置 5 套预设（**认知拓宽（默认）/ 锋利续句 / 结构展开 / 记忆关联 / 批判追问**），持久化至 `policy/completion_styles.json` 并通过 `UserDefaults` 双重镜像当前激活风格 ID；支持右下角胶囊、`Aa` 浮窗一键切换，以及 `⌘,` → **「补全」** 标签页新建/复制/编辑/删除/恢复默认。
- **随记时间线与「随记 ↔ 笔记」双向关联** `[已实现]`
  - 全局快捷键快速记录浮窗（`⌥⇧Space`）与菜单栏常驻入口。
  - 「随记」页点击条目可展开完整阅读卡片；支持「转为笔记」「继续写」「复制」「生成视图 →」。
  - 随记升级为受保护笔记后记录 `sourceRawEntryID`（并兼容回溯旧笔记），条目右上角自动显示实时同步标题的绿色胶囊 **`已关联笔记：xxx ↗`**，点击直达原笔记，杜绝重复创建。
  - 受保护笔记底部「来路」区汇总这篇笔记从哪条随记转来、哪些笔记用 `[[ ]]` 链接过它、哪些随记提到它，点击直达。
- **写作时「历史相关随记」零 Token 轻提示** `[已实现]`
  - 写作页与受保护笔记编辑态输入停顿 900ms 后，纯本地 Accelerate SIMD + FTS5 混合检索（`<2ms`、零 LLM 调用、零 Token 消耗）静默召回 1–4 条相关历史随记与已有笔记，在底栏呈现极轻的 `💡 N 条相关旧记录` 胶囊，点击可展开预览、直达打开、插入 `[[引用]]` 或一键拉入右侧 AI 侧边栏。
- **补全实测观测仪与隐式偏好演化** `[已实现]`
  - 记录最近 30 次补全的实测耗时、缓存命中率与估算输入/输出 Token，在 `⌘,` →「补全」直观呈现以便横向对比模型。
  - 在「AI 偏好」页自动检测连续拒绝修改建议与高频视图调整模式，提炼候选长期规则，用户一键「采纳写入」或「忽略」。
- **外部捕捉入口（Apple Shortcuts / 剪贴板一键速记）** `[已实现]`
  - 通过原生 `AppIntents` 注册「存入 HarnessNotes 随记」与「搜索 HarnessNotes 知识库」至系统快捷指令与 Spotlight；主菜单与菜单栏支持 `⌥⇧⌘V` 一键将剪贴板文本存入不可变随记流；剪贴板含网页 URL 时自动整理为固定形状的结构化摘录（标题、链接、日期、引用原文，`ClipboardClippingFormatter`），在随记时间线、搜索与「来路」中可一眼区分外部摘录与自己写的内容。
- **本地 MCP Server（`harness-mcp`）** `[已实现]`
  - 在 `Packages/HarnessCore` 提供纯 Swift 6 stdio JSON-RPC 2.0 MCP 服务（`MCPServerEngine` + `harness-mcp`），暴露 6 项受控工具（`search_knowledge` / `list_anchors` / `read_anchor` / `capture_raw_entry` / `propose_anchor_edit` / `list_recent_raw`）与 `resources/list` + `resources/read`，严守受保护笔记安全阀；设置页支持一键复制客户端 JSON 配置。

---

## 模块 B：Harness 认知与执行内核（HarnessCore）

### B1. 静默摄入与本地混合语义检索（`IngestionActor` + `DatabaseManager`）`[已实现]`
- **Event Sourcing 落盘**：`RawStreamStore` 仅提供追加与读取接口，写入 `raw/YYYY-MM.jsonl`。
- **混合检索（Hybrid RRF）**：GRDB + FTS5（含中文子串回退）+ 单文件 SQLite `entry_vectors` BLOB + Apple Accelerate `vDSP_dotpr` SIMD 余弦近邻 + RRF 融合；默认使用零配置离线 macOS `NaturalLanguage` 语义向量，可选切换 Ollama / OpenAI / Gemini Embedding。

### B2. 后台自主整理（`GardeningActor`）`[已实现]`
- 支持按 `reviewCadence` 定时触发、累积新随记自动触发与手动「立即整理」。
- 自动生成「自动主题」（`compiled/topics/`）、「思考提醒」（`compiled/insights/`）与针对受保护笔记的自动「修改建议」。
- 支持一键「重新整理全部」，仅重编 `compiled/` 衍生层，绝不触碰 `raw/` 与 `policy/`（含书签与偏好）。

### B3. AI 视图编译、视图调整与 AI 偏好（`ViewCompilerActor` + `PolicyStore`）`[已实现]`
- 4 种视图形态（大纲 / 时间线 / 对比表 / 卡片）流式生成，强制标注 `[#N]` 可点击引用来源气泡，支持一键存为受保护笔记。
- 针对 AI 视图微调后自动记录 `policy/steering_history.jsonl`，并可一键沉淀为长期规则写入 `policy/constitution.yaml`。

### B4. 受保护笔记安全阀与版本历史（`AnchorStore` + `AnchorReviewView`）`[已实现]`
- `isLocked == true` 的受保护笔记禁止 AI 直接覆写磁盘，强制通过结构化 JSON（`replace` / `append`）产出红删绿增行内 `DiffHunk`。
- 支持逐条 **接受 / 编辑后再接受 / 拒绝**、全部接受/拒绝、`⌥↑` / `⌥↓` 快捷键跳转聚焦。
- 每次编辑保存（0.6s 自动保存节流 + `⌘S` 手动保存）或接受修改建议自动留档至 `anchors/.history/<id>.json`（保留近 40 个快照），支持预览对比与一键无损回滚。

### B5. 应用内 Harness Agent 引擎（`AgentHarnessEngine` · 15 项受控工具）`[已实现]`
- 跨所有模型（OpenCode Go / Ollama / OpenAI / Anthropic / Gemini）统一支持最多 5 步多工具串联调用与流式最终答复。
- 15 项工具覆盖全应用真实业务与界面操作：`open_anchor`、`open_raw_entry`、`read_anchor`、`search_knowledge`、`capture_raw_entry`、`create_anchor_note`、`propose_anchor_edit`（严守安全阀）、`update_current_draft`、`create_bookmark_folder`（支持可选 `parent` 嵌套建组）、`bookmark_document`、`compile_ai_view`、`steer_active_view`、`run_ai_gardening`、`save_ai_preference`、`navigate_app`。

---

## 模块 C：Chrome「问问 Gemini」级 AI 侧边栏与多模型路由

### C1. AI 侧边栏交互（`AISidePanelView`）`[已实现]`
- **显式共享胶囊**：输入框顶部实时展示 `✦ 正在共享「当前页」×`，切页同步，点 `×` 可随时断开或重连。
- **跨文档 `@` 提及与 `+` 快捷添加**：输入 `@` 浮现候选面板或点 `+`，可将多个打开标签页、任意受保护笔记、整个书签分组（递归包含其子分组下所有笔记）与最近随记一并拉入上下文。
- **多会话持久化**：顶栏支持 `+ 新对话` 与 `历史对话` 下拉切换，自动保存近 30 组会话至 `compiled/chat_sessions.json`。
- **模式切换与可视化反馈**：右下角一键切 **`自动`**（可执行 15 项应用工具）与 **`仅对话`**（纯只读讨论）；空态按当前页面内容动态生成 3 条推荐指令；Agent 操作左侧标签页时，对应标签与画布短暂亮起发光边框脉冲，聊天内实时展示绿色执行轨迹卡片。

### C2. 多模型与双轨路由（`ModelRouter`）`[已实现]`
- **OpenCode Go（默认推荐 · 免费模型）**：纯 Swift `OpenCodeGoProvider`，端点 `https://opencode.ai/zen/go/v1`，自动附带 `x-opencode-session` 与 `User-Agent`，按 `Keychain → 环境变量 → 本机 .env` 静默读取密钥，支持 `auto-free` 实时从 `GET /models` 探测免费对话模型并按优先级自动容灾切换。
- **本地与云端多 Provider**：同步支持本地 Ollama、OpenAI、Anthropic Claude、Google Gemini 与 OpenAI-Compatible 接口，API Key 统一存于 macOS Keychain，支持**主力模型 / 轻量模型 / 向量后端**三轨独立配置。

---

## 模块 D：外部互通与工程底座

| 能力 | 状态 | 说明 |
| :--- | :--- | :--- |
| **`FSEvents` 外部文件热监听** | `[已实现]` | 监听 `anchors/` 与 `policy/`（450ms 防抖 + 内部写入防回环），兼容 VS Code / Obsidian / 终端同步读写。 |
| **Markdown 批量导入与导出** | `[已实现]` | 支持导入单个 `.md` 或整个目录（自动剥离 YAML frontmatter，可导入为随记或受保护笔记并自动建书签分组）；支持复制与导出标准 `.md`。 |
| **跨设备同步友好模式** | `[已实现]` | 支持一键将 `index.sqlite` 移至本机 `~/Library/Caches/HarnessNotes/<hash>/`，Vault 内保持 100% 纯文本，适配 iCloud Drive / Git / Syncthing。 |
| **浅色 / 深色原生视觉体系** | `[已实现]` | `HarnessTheme` 动态表面色，彻底解决浅色模式灰暗问题。 |
| **本地 MCP Server 暴露** | `[已实现]` | `harness-mcp`（stdio JSON-RPC 2.0）安全暴露检索、只读、随记写入与受保护修改建议提案给外部 Coding Agent。 |
| **`scripts/verify.sh` 回归门禁** | `[已实现]` | 一条命令顺序执行 4 步：`HarnessCore` 单测（当前 44/44，含 21 条工作区状态机 P0 回归）→ 编译 `harness-mcp` → 临时 Vault 下 MCP stdio 冒烟（`initialize` + `tools/list` 断言 6 项工具）→ `xcodebuild` Debug 构建 App；任一步失败立即非零退出，作为每次改动的合并前门禁。 |
| **MLX Swift 纯端侧推理** | `[规划中 · M5 / 低优]` | 可选脱离外部进程，当前已有 OpenCode Go 免费模型与 Ollama 双轨覆盖。 |
