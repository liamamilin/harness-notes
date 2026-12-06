import AppKit
import HarnessCore
import SwiftUI

// MARK: - 编辑器交互模型

enum SelectionAIAction: String, CaseIterable, Identifiable {
    case polish = "润色"
    case tighten = "精简"
    case critique = "找漏洞"
    case askAI = "问 AI"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .polish: return "wand.and.stars"
        case .tighten: return "arrow.down.right.and.arrow.up.left"
        case .critique: return "exclamationmark.bubble"
        case .askAI: return "sparkles"
        }
    }
}

struct SlashTriggerState: Equatable {
    let query: String
    let replaceRange: NSRange
    let anchorRect: CGRect
}

enum InlineCompletionKind: Equatable {
    case wikiLink
    case tag
}

struct InlineCompletionState: Equatable {
    let kind: InlineCompletionKind
    let query: String
    let replaceRange: NSRange
    let anchorRect: CGRect
}

struct InlineCompletionItem: Identifiable, Equatable {
    let id: String
    let title: String
    let subtitle: String
    let icon: String
    let insertionText: String
}

struct SelectionBubbleState: Equatable {
    let selectedText: String
    let selectedRange: NSRange
    let anchorRect: CGRect
}

struct SlashCommandItem: Identifiable, Equatable {
    let id: String
    let title: String
    let subtitle: String
    let icon: String
    let keywords: [String]
    let snippet: String
    /// 插入后光标相对 snippet 末尾的回退偏移（例如代码块内回退到中间行）
    let cursorBackOffset: Int

    static let catalog: [SlashCommandItem] = [
        SlashCommandItem(
            id: "h1",
            title: "一级标题",
            subtitle: "# 大标题",
            icon: "textformat.size.larger",
            keywords: ["h1", "heading", "title", "biaoti", "标题", "一级"],
            snippet: "# ",
            cursorBackOffset: 0
        ),
        SlashCommandItem(
            id: "h2",
            title: "二级标题",
            subtitle: "## 章节标题",
            icon: "textformat.size",
            keywords: ["h2", "heading", "section", "biaoti", "标题", "二级"],
            snippet: "## ",
            cursorBackOffset: 0
        ),
        SlashCommandItem(
            id: "h3",
            title: "三级标题",
            subtitle: "### 小节标题",
            icon: "textformat.size.smaller",
            keywords: ["h3", "heading", "sub", "标题", "三级"],
            snippet: "### ",
            cursorBackOffset: 0
        ),
        SlashCommandItem(
            id: "todo",
            title: "待办清单",
            subtitle: "- [ ] 可勾选任务项",
            icon: "checklist",
            keywords: ["todo", "task", "check", "daiban", "待办", "任务"],
            snippet: "- [ ] ",
            cursorBackOffset: 0
        ),
        SlashCommandItem(
            id: "quote",
            title: "引用块",
            subtitle: "> 引述或摘录",
            icon: "text.quote",
            keywords: ["quote", "blockquote", "yinyong", "引用"],
            snippet: "> ",
            cursorBackOffset: 0
        ),
        SlashCommandItem(
            id: "code",
            title: "代码块",
            subtitle: "``` 多行代码",
            icon: "chevron.left.forwardslash.chevron.right",
            keywords: ["code", "snippet", "daima", "代码"],
            snippet: "```\n\n```",
            cursorBackOffset: 4
        ),
        SlashCommandItem(
            id: "mermaid",
            title: "Mermaid 流程图",
            subtitle: "离线原生图表渲染",
            icon: "point.3.connected.trianglepath.dotted",
            keywords: ["mermaid", "diagram", "flow", "chart", "图", "流程图", "架构"],
            snippet: "```mermaid\nflowchart LR\n    A[想法] --> B[验证]\n    B --> C[沉淀]\n```",
            cursorBackOffset: 0
        ),
        SlashCommandItem(
            id: "table",
            title: "Markdown 表格",
            subtitle: "2 列对比表",
            icon: "tablecells",
            keywords: ["table", "grid", "biaoge", "表格"],
            snippet: "| 维度 | 说明 |\n| --- | --- |\n|  |  |",
            cursorBackOffset: 5
        ),
        SlashCommandItem(
            id: "hr",
            title: "分割线",
            subtitle: "--- 段落分隔",
            icon: "minus",
            keywords: ["hr", "divider", "line", "fengexian", "分割线"],
            snippet: "---\n",
            cursorBackOffset: 0
        ),
        SlashCommandItem(
            id: "date",
            title: "当前日期时间",
            subtitle: "插入今日时间戳",
            icon: "calendar",
            keywords: ["date", "time", "today", "now", "riqi", "日期", "时间"],
            snippet: "__TODAY__",
            cursorBackOffset: 0
        )
    ]

    static func filtered(by query: String) -> [SlashCommandItem] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return catalog }
        return catalog.filter { item in
            item.title.lowercased().contains(q)
                || item.subtitle.lowercased().contains(q)
                || item.keywords.contains(where: { $0.contains(q) })
        }
    }

    var resolvedSnippet: String {
        if snippet == "__TODAY__" {
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd HH:mm"
            return f.string(from: Date())
        }
        return snippet
    }
}

// MARK: - 斜杠命令悬浮菜单（/）

struct SlashCommandPopoverView: View {
    let items: [SlashCommandItem]
    let selectedIndex: Int
    let onSelect: (SlashCommandItem) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("快速插入")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.tertiary)
                Spacer()
                Text("↑↓ 选择 · ↩ 插入 · Esc 关闭")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.quaternary)
            }
            .padding(.horizontal, 10)
            .padding(.top, 6)
            .padding(.bottom, 4)

            if items.isEmpty {
                Text("没有匹配的指令")
                    .font(.system(size: 12))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                            Button {
                                onSelect(item)
                            } label: {
                                HStack(spacing: 9) {
                                    Image(systemName: item.icon)
                                        .font(.system(size: 12))
                                        .foregroundStyle(idx == selectedIndex ? Color.accentColor : .secondary)
                                        .frame(width: 22, height: 22)
                                        .background(
                                            (idx == selectedIndex ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.05)),
                                            in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        )

                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(item.title)
                                            .font(.system(size: 12.5, weight: .medium))
                                            .foregroundStyle(.primary)
                                        Text(item.subtitle)
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(.tertiary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(
                                    idx == selectedIndex ? Color.primary.opacity(0.08) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 5)
                    .padding(.bottom, 6)
                }
                .frame(maxHeight: 250)
            }
        }
        .frame(width: 258)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(HarnessTheme.hairline, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.14), radius: 14, y: 6)
    }
}

// MARK: - `[[` 双向引用 & `#` 标签自动补全浮窗

struct InlineCompletionPopoverView: View {
    let kind: InlineCompletionKind
    let items: [InlineCompletionItem]
    let selectedIndex: Int
    let onSelect: (InlineCompletionItem) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(kind == .wikiLink ? "引用笔记 / 主题" : "插入已有标签")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.tertiary)
                Spacer()
                Text("↑↓ · ↩")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.quaternary)
            }
            .padding(.horizontal, 10)
            .padding(.top, 6)
            .padding(.bottom, 4)

            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                        Button {
                            onSelect(item)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: item.icon)
                                    .font(.system(size: 11))
                                    .foregroundStyle(idx == selectedIndex ? Color.accentColor : .secondary)
                                    .frame(width: 18)

                                VStack(alignment: .leading, spacing: 1) {
                                    Text(item.title)
                                        .font(.system(size: 12.5, weight: .medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    if !item.subtitle.isEmpty {
                                        Text(item.subtitle)
                                            .font(.system(size: 10))
                                            .foregroundStyle(.tertiary)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(
                                idx == selectedIndex ? Color.primary.opacity(0.08) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 5)
                .padding(.bottom, 6)
            }
            .frame(maxHeight: 220)
        }
        .frame(width: 248)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(HarnessTheme.hairline, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.14), radius: 14, y: 6)
    }
}

// MARK: - 选中文字悬浮格式 & AI 工具条（Bubble Menu）

struct SelectionBubbleMenuView: View {
    let onBold: () -> Void
    let onItalic: () -> Void
    let onCode: () -> Void
    let onHighlight: () -> Void
    let onStrike: () -> Void
    let onAIAction: ((SelectionAIAction) -> Void)?

    var body: some View {
        HStack(spacing: 2) {
            formatButton(label: "B", weight: .bold, help: "加粗 (⌘B)", action: onBold)
            formatButton(label: "I", italic: true, help: "斜体 (⌘I)", action: onItalic)
            iconButton(systemName: "chevron.left.forwardslash.chevron.right", help: "行内代码 (⌘E)", action: onCode)
            iconButton(systemName: "highlighter", help: "高亮 (⌘⇧H)", action: onHighlight)
            iconButton(systemName: "strikethrough", help: "删除线 (⌘⇧X)", action: onStrike)

            if let onAIAction {
                Divider()
                    .frame(height: 14)
                    .padding(.horizontal, 4)

                ForEach(SelectionAIAction.allCases) { act in
                    Button {
                        onAIAction(act)
                    } label: {
                        HStack(spacing: 3) {
                            if act == .polish {
                                Image(systemName: act.icon)
                                    .font(.system(size: 10))
                            }
                            Text(act.rawValue)
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundStyle(act == .polish ? Color.accentColor : .primary)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 4)
                        .background(
                            act == .polish ? Color.accentColor.opacity(0.11) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(.regularMaterial, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(HarnessTheme.hairline, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.14), radius: 12, y: 4)
    }

    private func formatButton(
        label: String,
        weight: Font.Weight = .medium,
        italic: Bool = false,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 12, weight: weight, design: italic ? .serif : .default))
                .italic(italic)
                .foregroundStyle(.primary)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func iconButton(systemName: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11))
                .foregroundStyle(.primary)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

// MARK: - 浮动大纲目录（TOC）

struct MarkdownHeadingItem: Identifiable, Equatable {
    let id: Int // characterOffset
    let level: Int
    let title: String
    let characterOffset: Int
}

enum MarkdownOutlineExtractor {
    static func extract(from markdown: String) -> [MarkdownHeadingItem] {
        let ns = markdown as NSString
        var items: [MarkdownHeadingItem] = []
        var inCodeBlock = false
        var cursor = 0

        while cursor < ns.length {
            let lineRange = ns.lineRange(for: NSRange(location: cursor, length: 0))
            let line = ns.substring(with: lineRange)
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)

            if trimmed.hasPrefix("```") {
                inCodeBlock.toggle()
            } else if !inCodeBlock {
                if trimmed.hasPrefix("### ") {
                    let title = String(trimmed.dropFirst(4)).trimmingCharacters(in: .whitespaces)
                    if !title.isEmpty {
                        items.append(MarkdownHeadingItem(id: lineRange.location, level: 3, title: title, characterOffset: lineRange.location))
                    }
                } else if trimmed.hasPrefix("## ") {
                    let title = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                    if !title.isEmpty {
                        items.append(MarkdownHeadingItem(id: lineRange.location, level: 2, title: title, characterOffset: lineRange.location))
                    }
                } else if trimmed.hasPrefix("# ") {
                    let title = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                    if !title.isEmpty {
                        items.append(MarkdownHeadingItem(id: lineRange.location, level: 1, title: title, characterOffset: lineRange.location))
                    }
                }
            }
            cursor = NSMaxRange(lineRange)
        }
        return items
    }
}

struct FloatingOutlineView: View {
    let headings: [MarkdownHeadingItem]
    let activeHeadingID: Int?
    let onSelect: (MarkdownHeadingItem) -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("大纲目录")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help("隐藏大纲 (⌘⇧O)")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Rectangle().fill(HarnessTheme.hairline).frame(height: 1)

            if headings.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("暂无标题")
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                    Text("使用 # / ## / ### 即可自动生成目录")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.quaternary)
                }
                .padding(12)
                Spacer()
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(headings) { h in
                                let isActive = activeHeadingID == h.id
                                Button {
                                    onSelect(h)
                                } label: {
                                    HStack(spacing: 6) {
                                        Circle()
                                            .fill(isActive ? Color.accentColor : Color.primary.opacity(0.18))
                                            .frame(width: h.level == 1 ? 5 : 3.5, height: h.level == 1 ? 5 : 3.5)

                                        Text(h.title)
                                            .font(.system(size: h.level == 1 ? 12 : 11.5, weight: isActive ? .semibold : (h.level == 1 ? .medium : .regular)))
                                            .foregroundStyle(isActive ? Color.accentColor : .secondary)
                                            .lineLimit(2)
                                            .multilineTextAlignment(.leading)

                                        Spacer(minLength: 0)
                                    }
                                    .padding(.leading, CGFloat((h.level - 1) * 11) + 8)
                                    .padding(.trailing, 8)
                                    .padding(.vertical, 5)
                                    .background(
                                        isActive ? Color.accentColor.opacity(0.08) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    )
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .id(h.id)
                            }
                        }
                        .padding(.vertical, 8)
                        .padding(.horizontal, 4)
                    }
                    .onAppear {
                        if let activeID = activeHeadingID {
                            proxy.scrollTo(activeID, anchor: .center)
                        }
                    }
                    .onChange(of: activeHeadingID) { _, newID in
                        if let newID {
                            withAnimation(.easeOut(duration: 0.16)) {
                                proxy.scrollTo(newID, anchor: .center)
                            }
                        }
                    }
                }
            }
        }
        .frame(width: 206)
        .background(HarnessTheme.paperBackground)
        .overlay(alignment: .leading) {
            Rectangle().fill(HarnessTheme.hairline).frame(width: 1)
        }
    }
}

// MARK: - 写作版式与沉浸模式快速浮窗（Aa）

struct WritingAppearancePopover: View {
    @Bindable var appState: AppState
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // 字体风格
            VStack(alignment: .leading, spacing: 6) {
                Text("字体风格")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                HStack(spacing: 4) {
                    ForEach(EditorFontFamily.allCases) { family in
                        let selected = appState.editorPrefs.fontFamily == family
                        Button {
                            appState.updateEditorPrefs { $0.fontFamily = family }
                        } label: {
                            Text(family.rawValue)
                                .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                                .foregroundStyle(selected ? .primary : .secondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 5)
                                .background(
                                    selected ? Color.primary.opacity(0.09) : Color.primary.opacity(0.03),
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // 字号与版心宽度
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("字号")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 4) {
                        Button("A-") { appState.adjustEditorFontSize(delta: -1) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        Text("\(Int(appState.editorPrefs.fontSize))")
                            .font(.system(size: 11.5, design: .monospaced))
                            .frame(width: 26)
                        Button("A+") { appState.adjustEditorFontSize(delta: 1) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text("纸张版心")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 3) {
                        measureButton("窄", width: 620)
                        measureButton("中", width: 700)
                        measureButton("宽", width: 820)
                    }
                }
            }

            Divider()

            // 沉浸与视觉开关
            VStack(alignment: .leading, spacing: 9) {
                Toggle("非当前行隐藏语法符号", isOn: Binding(
                    get: { appState.editorPrefs.hideSyntaxOnInactiveLines },
                    set: { val in appState.updateEditorPrefs { $0.hideSyntaxOnInactiveLines = val } }
                ))
                HStack(spacing: 8) {
                    Text("专注淡化")
                        .font(.system(size: 12))
                    Spacer()
                    HStack(spacing: 3) {
                        ForEach(EditorFocusScope.allCases) { scope in
                            let active = appState.editorPrefs.focusScope == scope
                            Button(scope.rawValue) {
                                appState.updateEditorPrefs { $0.focusScope = scope }
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 11, weight: active ? .semibold : .regular))
                            .foregroundStyle(active ? .primary : .secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(
                                active ? Color.primary.opacity(0.1) : Color.primary.opacity(0.035),
                                in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                            )
                        }
                    }
                }
                Toggle("打字机居中滚动（仅打字时）", isOn: Binding(
                    get: { appState.editorPrefs.typewriterMode },
                    set: { val in appState.updateEditorPrefs { $0.typewriterMode = val } }
                ))
                Toggle("显示大纲目录 (⌘⇧O)", isOn: Binding(
                    get: { appState.editorPrefs.showOutline && !appState.isActiveAnchorSuggestionsRailOpen },
                    set: { val in appState.setOutlineVisibleConsideringSuggestionsRail(val) }
                ))
                Toggle("标注文字来源（AI / 粘贴）", isOn: Binding(
                    get: { appState.editorPrefs.showAuthorshipHighlights },
                    set: { val in appState.updateEditorPrefs { $0.showAuthorshipHighlights = val } }
                ))

                if appState.editorPrefs.showAuthorshipHighlights {
                    let summary = appState.activeDocumentAuthorshipSummary()
                    HStack(spacing: 8) {
                        HStack(spacing: 4) {
                            Circle().fill(Color.purple.opacity(0.65)).frame(width: 6, height: 6)
                            Text("AI \(summary.aiChars)")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        HStack(spacing: 4) {
                            Circle().fill(Color.teal.opacity(0.65)).frame(width: 6, height: 6)
                            Text("粘贴 \(summary.pastedChars)")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if summary.aiChars > 0 || summary.pastedChars > 0 {
                            Button("归为本人") {
                                appState.clearCurrentDocumentAuthorship()
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                        }
                    }
                    .padding(.top, 1)
                }
            }
            .toggleStyle(.switch)
            .controlSize(.mini)
            .font(.system(size: 12))

            Divider()

            // 行内幽灵字补全快速控制
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("行内补全触发")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)

                    Spacer()

                    Button("管理…") {
                        appState.selectedSettingsTab = .completion
                        openSettings()
                        NSApp.activate(ignoringOtherApps: true)
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.accentColor)
                }

                // 自动 / 停顿 / 手动 三态快切
                HStack(spacing: 4) {
                    ForEach(CompletionTriggerMode.allCases) { mode in
                        let selected = appState.completionSettings.triggerMode == mode
                        Button {
                            appState.selectCompletionTriggerMode(mode)
                        } label: {
                            Text(mode.shortLabel)
                                .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                                .foregroundStyle(selected ? .primary : .secondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 4.5)
                                .background(
                                    selected ? Color.primary.opacity(0.09) : Color.primary.opacity(0.03),
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                )
                        }
                        .buttonStyle(.plain)
                        .help(mode.detailHint)
                    }
                }

                Toggle("补全时启用记忆向量检索", isOn: Binding(
                    get: { appState.completionSettings.enableVaultMemorySearch },
                    set: { val in appState.updateCompletionSettings { $0.enableVaultMemorySearch = val } }
                ))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)

                // 补全风格一键切换胶囊
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(appState.completionSettings.styles) { style in
                            let active = style.id == appState.completionSettings.activeStyle.id
                            Button(style.name) {
                                appState.selectCompletionStyle(style.id)
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 11, weight: active ? .semibold : .regular))
                            .foregroundStyle(active ? Color.accentColor : .secondary)
                            .padding(.horizontal, 7.5)
                            .padding(.vertical, 3.5)
                            .background(
                                active ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.045),
                                in: Capsule()
                            )
                        }
                    }
                }

                Text("停顿自动出现 · ⌥Tab 手动触发 · Tab 接受 · ⌘→ 逐句")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }

            Divider()

            Button {
                appState.toggleZenMode()
            } label: {
                HStack {
                    Image(systemName: appState.isZenMode ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 11))
                    Text(appState.isZenMode ? "退出纯净写作模式" : "进入纯净写作模式")
                        .font(.system(size: 12, weight: .medium))
                    Spacer()
                    Text("⌘⇧\\")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .frame(width: 266)
    }

    private func measureButton(_ label: String, width: Double) -> some View {
        let active = abs(appState.editorPrefs.measureWidth - width) < 5
        return Button(label) {
            appState.updateEditorPrefs { $0.measureWidth = width }
        }
        .buttonStyle(.plain)
        .font(.system(size: 11, weight: active ? .semibold : .regular))
        .foregroundStyle(active ? .primary : .secondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            active ? Color.primary.opacity(0.1) : Color.primary.opacity(0.04),
            in: RoundedRectangle(cornerRadius: 5, style: .continuous)
        )
    }
}

// MARK: - 编辑态内联图片预览条 + 点击放大灯箱

struct ExtractedMarkdownImage: Identifiable, Equatable {
    let id: String
    let alt: String
    let relativePath: String
}

enum MarkdownImageExtractor {
    private static let regex = try! NSRegularExpression(pattern: #"!\[([^\]]*)\]\(([^)\s]+)\)"#)

    static func extract(from markdown: String) -> [ExtractedMarkdownImage] {
        let ns = markdown as NSString
        let matches = regex.matches(in: markdown, range: NSRange(location: 0, length: ns.length))
        var seen: Set<String> = []
        var result: [ExtractedMarkdownImage] = []
        for m in matches {
            let alt = ns.substring(with: m.range(at: 1))
            let path = ns.substring(with: m.range(at: 2))
            guard !path.isEmpty, !seen.contains(path) else { continue }
            seen.insert(path)
            result.append(ExtractedMarkdownImage(id: path, alt: alt, relativePath: path))
        }
        return result
    }
}

struct InlineImageGalleryBar: View {
    let images: [ExtractedMarkdownImage]
    let resolveAssetURL: (String) -> URL?
    let onPreview: (URL, String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                HStack(spacing: 4) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 10.5))
                    Text("\(images.count) 张图片")
                        .font(.system(size: 11, weight: .medium))
                }
                .foregroundStyle(.tertiary)
                .padding(.trailing, 2)

                ForEach(images) { item in
                    if let url = resolveAssetURL(item.relativePath),
                       let nsImage = NSImage(contentsOf: url) {
                        Button {
                            onPreview(url, item.alt.isEmpty ? url.lastPathComponent : item.alt)
                        } label: {
                            HStack(spacing: 7) {
                                Image(nsImage: nsImage)
                                    .resizable()
                                    .aspectRatio(contentMode: .fill)
                                    .frame(width: 42, height: 32)
                                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))

                                Text(item.alt.isEmpty || item.alt == "image" ? url.lastPathComponent : item.alt)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .frame(maxWidth: 110, alignment: .leading)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(HarnessTheme.hairline, lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                        .help("点击查看大图")
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 7)
        }
        .background(HarnessTheme.paperBackground)
        .overlay(alignment: .bottom) {
            Rectangle().fill(HarnessTheme.hairline).frame(height: 1)
        }
    }
}

struct ImageLightboxSheet: View {
    let url: URL
    let title: String
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                Button("在访达中显示") {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
                .buttonStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)

                Button("关闭") {
                    onClose()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            if let nsImage = NSImage(contentsOf: url) {
                ScrollView([.horizontal, .vertical]) {
                    Image(nsImage: nsImage)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .padding(20)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Text("无法加载图片")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 640, minHeight: 460)
        .background(HarnessTheme.paperBackground)
    }
}

// MARK: - 写作时零 Token 历史相关记录轻提示胶囊（Ambient Related Past Notes）

struct AmbientRelatedNotesPill: View {
    let appState: AppState
    let onInsertSnippet: (String) -> Void

    @State private var showPopover: Bool = false

    var body: some View {
        if !appState.ambientRelatedNotes.isEmpty && !appState.isInlineGhostCompletionActive {
            Button {
                showPopover.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "lightbulb.min")
                        .font(.system(size: 10))
                        .foregroundStyle(.orange.opacity(0.85))
                    Text("\(appState.ambientRelatedNotes.count) 条相关旧记录")
                        .font(.system(size: 11))
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(Color.orange.opacity(0.08), in: Capsule())
            }
            .buttonStyle(.plain)
            .help("本地向量实时召回（零 Token 消耗），点击查看相关历史随记与笔记")
            .transition(.opacity.combined(with: .scale(scale: 0.94)))
            .popover(isPresented: $showPopover, arrowEdge: .top) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label("相关历史记录", systemImage: "lightbulb.min")
                            .font(.system(size: 12.5, weight: .semibold))
                        Spacer()
                        Text("本地召回 · 0 Token")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    }

                    Divider()

                    ForEach(appState.ambientRelatedNotes) { item in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                Image(systemName: isAnchor(item) ? "lock.doc" : "tray")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                                Text(item.title)
                                    .font(.system(size: 12, weight: .medium))
                                    .lineLimit(1)
                                Spacer()
                                Text(item.matchBadge)
                                    .font(.system(size: 9.5, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1.5)
                                    .background(Color.primary.opacity(0.06), in: Capsule())
                            }

                            Text(item.snippet)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)

                            HStack(spacing: 10) {
                                Button("打开") {
                                    showPopover = false
                                    switch item.kind {
                                    case .anchor(let doc):
                                        appState.openAnchorTab(doc)
                                    case .rawEntry(let entry):
                                        appState.openRawArchiveTab(focusingEntryID: entry.id, entry: entry)
                                    }
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(Color.accentColor)

                                Button("插入引用") {
                                    showPopover = false
                                    switch item.kind {
                                    case .anchor(let doc):
                                        onInsertSnippet("[[\(doc.title)]]")
                                    case .rawEntry:
                                        onInsertSnippet("\n> \(item.snippet)\n")
                                    }
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)

                                Button("拉入 AI") {
                                    showPopover = false
                                    switch item.kind {
                                    case .anchor(let doc):
                                        appState.addMention(.anchor(id: doc.id, title: doc.title))
                                    case .rawEntry(let entry):
                                        appState.addMention(.rawEntry(id: entry.id, title: item.title))
                                    }
                                    appState.openAISidePanelConsideringSuggestionsRail()
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            }
                        }
                        .padding(9)
                        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
                .padding(14)
                .frame(width: 340)
            }
            .onChange(of: showPopover) { _, isOpen in
                appState.isAmbientRelatedPopoverOpen = isOpen
            }
            .onDisappear {
                if appState.isAmbientRelatedPopoverOpen {
                    appState.isAmbientRelatedPopoverOpen = false
                }
            }
        }
    }

    private func isAnchor(_ item: AmbientRelatedNote) -> Bool {
        if case .anchor = item.kind { return true }
        return false
    }
}
