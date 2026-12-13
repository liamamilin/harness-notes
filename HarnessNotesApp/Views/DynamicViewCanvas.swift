import HarnessCore
import SwiftUI

/// 动态视图阅读纸张（纯净无噪声排版）
struct DynamicViewCanvas: View {
    @Bindable var appState: AppState
    let viewID: UUID
    @State private var showSources = false

    private static let sourceReference = try! NSRegularExpression(pattern: #"`\[#(\d+)\]`|\[#(\d+)\](?!\()"#)

    private var viewIntent: ViewIntent? {
        appState.savedViews.first { $0.id == viewID }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let view = viewIntent {
                let compiling = appState.compilingViewIDs.contains(viewID)
                HStack(spacing: 12) {
                    Menu {
                        ForEach(LayoutHint.allCases, id: \.self) { hint in
                            Button(hint.displayName) {
                                Task { await appState.recompileActiveView(layoutHint: hint) }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(view.layoutHint.displayName)
                            Image(systemName: "chevron.down").font(.system(size: 8.5))
                        }
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    }
                    .menuStyle(.borderlessButton)
                    .disabled(compiling)

                    if !view.citedRawIDs.isEmpty {
                        Button("\(view.citedRawIDs.count) 条参考随记") { showSources.toggle() }
                            .buttonStyle(.plain)
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.accentColor)
                            .popover(isPresented: $showSources, arrowEdge: .top) { sourcesList(for: view) }
                    }

                    if view.usedOfflineFallback == true {
                        Text("· 离线预览")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.orange)
                    }

                    Spacer()

                    Button("重新生成") {
                        Task { await appState.recompileActiveView() }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .disabled(compiling)

                    Button("存为笔记") {
                        Task { await appState.pinActiveViewAsAnchor() }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3.5)
                    .background(Color.primary.opacity(0.08), in: Capsule())
                    .disabled(view.generatedMarkdown.isEmpty || compiling)

                    Menu {
                        Button("复制 Markdown") {
                            appState.copyMarkdownToPasteboard(view.generatedMarkdown)
                        }
                        Button("复制为富文本（飞书/邮件友好）") {
                            appState.copyRichTextToPasteboard(view.generatedMarkdown)
                        }
                        Divider()
                        Button("导出为 .md 文件…") {
                            appState.exportMarkdownWithPanel(defaultTitle: view.query, markdown: view.generatedMarkdown)
                        }
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .menuStyle(.borderlessButton)
                    .disabled(view.generatedMarkdown.isEmpty)
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 8)
                .background(HarnessTheme.paperBackground)

                Rectangle().fill(HarnessTheme.hairline).frame(height: 1)

                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if let failure = appState.viewCompilationErrors[viewID] {
                            Label(failure, systemImage: "exclamationmark.triangle")
                                .font(.callout)
                                .foregroundStyle(.orange)
                        }
                        if compiling {
                            HStack(spacing: 10) {
                                ProgressView().controlSize(.small)
                                Text("正在生成 AI 视图…")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.top, 40)
                        }
                        if !view.generatedMarkdown.isEmpty {
                            RenderedMarkdownBlocks(
                                markdown: markdownWithSourceLinks(view),
                                resolveAssetURL: { appState.resolveAssetURL(for: $0) }
                            )
                            .environment(\.openURL, OpenURLAction { url in
                                guard url.scheme == "harness-source" else { return .systemAction }
                                guard let id = UUID(uuidString: url.lastPathComponent),
                                      view.citedRawIDs.contains(id) else { return .discarded }
                                openSource(id)
                                return .handled
                            })
                        }
                    }
                    .padding(.horizontal, 48)
                    .padding(.vertical, 36)
                    .frame(maxWidth: 740, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
                .background(Color(nsColor: .textBackgroundColor))
            }
        }
    }

    private func sourcesList(for view: ViewIntent) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(view.citedRawIDs.enumerated()), id: \.offset) { index, id in
                    let source = sourceEntry(id)
                    Button {
                        showSources = false
                        openSource(id)
                    } label: {
                        Label(source.map { "\(index + 1). \($0.content)" } ?? "\(index + 1). 随记暂不可用",
                              systemImage: "doc.text")
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .disabled(source == nil)
                }
            }
            .padding(14)
        }
        .frame(width: 340, height: min(320, CGFloat(view.citedRawIDs.count * 42 + 28)))
    }

    private func sourceEntry(_ id: UUID) -> RawEntry? {
        appState.viewRecalledEntries[viewID]?.first { $0.id == id } ?? appState.entries.first { $0.id == id }
    }

    private func openSource(_ id: UUID) {
        guard let entry = sourceEntry(id) else {
            appState.showToast("这条来源暂不可用")
            return
        }
        appState.openRawArchiveTab(focusingEntryID: id, entry: entry)
    }

    private func markdownWithSourceLinks(_ view: ViewIntent) -> String {
        var inCodeFence = false
        return view.generatedMarkdown.components(separatedBy: "\n").map { line in
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                inCodeFence.toggle()
                return line
            }
            guard !inCodeFence else { return line }
            let original = line as NSString
            var result = line
            let matches = Self.sourceReference.matches(in: line, range: NSRange(location: 0, length: original.length))
            for match in matches.reversed() {
                let digits = match.range(at: 1).location == NSNotFound ? match.range(at: 2) : match.range(at: 1)
                guard let number = Int(original.substring(with: digits)), number > 0,
                      view.citedRawIDs.indices.contains(number - 1), let range = Range(match.range, in: result) else { continue }
                let id = view.citedRawIDs[number - 1]
                result.replaceSubrange(range, with: "[来源 \(number)](harness-source://view/\(id.uuidString))")
            }
            return result
        }.joined(separator: "\n")
    }
}

struct RenderedMarkdownBlocks: View {
    let markdown: String
    var resolveAssetURL: ((String) -> URL?)? = nil
    /// 可选：当用户点击阅读/分屏态中的待办复选框（行首 `- [ ]` / `- [x]`）时回调对应 0-based 行号
    var onToggleTaskLine: ((Int) -> Void)? = nil
    /// 可选：点击代码块右上角复制按钮时回调
    var onCopyCode: ((String) -> Void)? = nil
    /// 可选：提供此回调即启用「阅读即编辑（Live Preview）」——支持表格单元格直编、表内复选框直点、段落双击原地编辑与增删表行
    var onMarkdownChange: ((String) -> Void)? = nil

    private struct TableCellKey: Equatable, Hashable {
        let tableID: Int
        let lineIndex: Int
        let colIndex: Int
    }

    private enum CalloutKind: String {
        case note, tip, important, warning, caution

        var icon: String {
            switch self {
            case .note: return "info.circle.fill"
            case .tip: return "lightbulb.fill"
            case .important: return "exclamationmark.bubble.fill"
            case .warning: return "exclamationmark.triangle.fill"
            case .caution: return "flame.fill"
            }
        }

        var defaultTitle: String {
            switch self {
            case .note: return "说明"
            case .tip: return "提示"
            case .important: return "重要"
            case .warning: return "注意"
            case .caution: return "警告"
            }
        }

        var accentColor: Color {
            switch self {
            case .note: return .blue
            case .tip: return .green
            case .important: return .purple
            case .warning: return .orange
            case .caution: return .red
            }
        }
    }

    private enum Block: Identifiable {
        case frontmatter(id: Int, pairs: [(key: String, value: String)])
        case callout(id: Int, kind: CalloutKind, title: String, foldKey: String, lines: [(lineIndex: Int, text: String)])
        case mermaid(id: Int, source: String)
        case code(id: Int, language: String, body: String)
        case table(id: Int, headerLineIndex: Int, headers: [String], rows: [(lineIndex: Int, cells: [String])])
        case line(id: Int, lineIndex: Int, text: String)

        var id: Int {
            switch self {
            case .frontmatter(let id, _): return id
            case .callout(let id, _, _, _, _): return id
            case .mermaid(let id, _): return id
            case .code(let id, _, _): return id
            case .table(let id, _, _, _): return id
            case .line(let id, _, _): return id
            }
        }

        var headingLevel: Int? {
            guard case .line(_, _, let text) = self else { return nil }
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("### ") { return 3 }
            if trimmed.hasPrefix("## ") { return 2 }
            if trimmed.hasPrefix("# ") { return 1 }
            return nil
        }

        var headingLineIndex: Int? {
            guard case .line(_, let idx, _) = self, headingLevel != nil else { return nil }
            return idx
        }

        var headingTitle: String? {
            guard let level = headingLevel, case .line(_, _, let text) = self else { return nil }
            return String(text.trimmingCharacters(in: .whitespaces).dropFirst(level + 1))
        }
    }

    // 仅在文档内容真正变化时更新缓存的 Block 列表，避免悬停/打字触发全篇重解析
    @State private var cachedBlocks: [Block] = []
    @State private var activeCellKey: TableCellKey?
    @State private var collapsedHeadingPaths: Set<String> = []
    @State private var collapsedCalloutKeys: Set<String> = []
    @State private var isFrontmatterExpanded: Bool = true

    private var isInlineEditable: Bool {
        onMarkdownChange != nil
    }

    private static func parseCalloutHeader(_ trimmed: String) -> (CalloutKind, String)? {
        guard trimmed.hasPrefix(">") else { return nil }
        let afterQuote = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
        guard afterQuote.hasPrefix("[!"),
              let closeIdx = afterQuote.firstIndex(of: "]") else {
            return nil
        }
        let kindRaw = String(afterQuote[afterQuote.index(afterQuote.startIndex, offsetBy: 2)..<closeIdx]).lowercased()
        guard let kind = CalloutKind(rawValue: kindRaw) else { return nil }
        let customTitle = String(afterQuote[afterQuote.index(after: closeIdx)...]).trimmingCharacters(in: .whitespaces)
        return (kind, customTitle.isEmpty ? kind.defaultTitle : customTitle)
    }

    private static func parseBlocks(from markdown: String, ensureEditableBlankLine: Bool) -> [Block] {
        let lines = markdown.components(separatedBy: "\n")
        var result: [Block] = []
        var idx = 0
        var counter = 0
        var calloutCounts: [String: Int] = [:]

        // 空文档：Visual 可编辑时合成一行空白，便于直接开写
        if ensureEditableBlankLine && (markdown.isEmpty || (lines.count == 1 && lines[0].isEmpty)) {
            return [.line(id: 0, lineIndex: 0, text: "")]
        }

        // 1. 识别顶部 YAML Frontmatter
        if lines.first?.trimmingCharacters(in: .whitespaces) == "---" {
            var endIdx = 1
            var pairs: [(String, String)] = []
            var validYAML = false
            while endIdx < lines.count {
                let t = lines[endIdx].trimmingCharacters(in: .whitespaces)
                if t == "---" {
                    validYAML = !pairs.isEmpty
                    break
                }
                if let colon = t.firstIndex(of: ":") {
                    let k = String(t[..<colon]).trimmingCharacters(in: .whitespaces)
                    let v = String(t[t.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                    if !k.isEmpty {
                        pairs.append((k, v))
                    }
                }
                endIdx += 1
            }
            if validYAML {
                result.append(.frontmatter(id: counter, pairs: pairs))
                counter += 1
                idx = endIdx + 1
            }
        }

        while idx < lines.count {
            let trimmed = lines[idx].trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces).lowercased()
                var buf: [String] = []
                idx += 1
                while idx < lines.count && lines[idx].trimmingCharacters(in: .whitespaces) != "```" {
                    buf.append(lines[idx])
                    idx += 1
                }
                let content = buf.joined(separator: "\n")
                if lang == "mermaid" {
                    result.append(.mermaid(id: counter, source: content))
                } else {
                    result.append(.code(id: counter, language: lang, body: content))
                }
                counter += 1
            } else if let (kind, title) = Self.parseCalloutHeader(trimmed) {
                var bodyLines: [(Int, String)] = []
                idx += 1
                while idx < lines.count {
                    let qt = lines[idx].trimmingCharacters(in: .whitespaces)
                    guard qt.hasPrefix(">") else { break }
                    var content = String(qt.dropFirst())
                    if content.hasPrefix(" ") { content.removeFirst() }
                    bodyLines.append((idx, content))
                    idx += 1
                }
                let identity = "\(kind.rawValue)|\(title)"
                let ordinal = calloutCounts[identity, default: 0]
                calloutCounts[identity] = ordinal + 1
                result.append(.callout(
                    id: counter,
                    kind: kind,
                    title: title,
                    foldKey: "\(identity)|\(ordinal)",
                    lines: bodyLines
                ))
                counter += 1
                continue
            } else if trimmed.hasPrefix("|"),
                      idx + 1 < lines.count,
                      MarkdownInlinePatcher.isTableSeparatorRow(lines[idx + 1]) {
                let headerLineIndex = idx
                let headers = MarkdownInlinePatcher.splitTableRow(trimmed)
                idx += 2
                var rows: [(Int, [String])] = []
                while idx < lines.count {
                    let rowTrimmed = lines[idx].trimmingCharacters(in: .whitespaces)
                    guard rowTrimmed.hasPrefix("|") else { break }
                    rows.append((idx, MarkdownInlinePatcher.splitTableRow(rowTrimmed)))
                    idx += 1
                }
                result.append(.table(id: counter, headerLineIndex: headerLineIndex, headers: headers, rows: rows))
                counter += 1
                continue
            } else {
                result.append(.line(id: counter, lineIndex: idx, text: lines[idx]))
                counter += 1
            }
            idx += 1
        }
        return result
    }

    private struct VisibleItem {
        let block: Block
        let isFoldedHeading: Bool
        let headingPath: String?
    }

    private var visibleBlocks: [VisibleItem] {
        let source = cachedBlocks.isEmpty && !markdown.isEmpty
            ? Self.parseBlocks(from: markdown, ensureEditableBlankLine: isInlineEditable)
            : cachedBlocks
        var result: [VisibleItem] = []
        var activeFoldLevel: Int? = nil
        var headingStack: [(level: Int, title: String)] = []

        for block in source {
            if let level = block.headingLevel, let title = block.headingTitle {
                while let last = headingStack.last, last.level >= level {
                    headingStack.removeLast()
                }
                headingStack.append((level, title))
                let path = headingStack.map(\.title).joined(separator: " / ")
                if let foldLevel = activeFoldLevel, level <= foldLevel {
                    activeFoldLevel = nil
                }
                if activeFoldLevel == nil {
                    let folded = collapsedHeadingPaths.contains(path)
                    result.append(VisibleItem(block: block, isFoldedHeading: folded, headingPath: path))
                    if folded {
                        activeFoldLevel = level
                    }
                }
            } else if activeFoldLevel == nil {
                result.append(VisibleItem(block: block, isFoldedHeading: false, headingPath: nil))
            }
        }
        return result
    }

    var body: some View {
        // 可编辑态禁止 LazyVStack：点选行进入 TextField 时 Lazy 布局会与焦点滚入/尺寸变化互搏，
        // 在「填满视口的 minHeight」等场景下会主线程 100% 卡死（采样落在 LazySubviewPlacements）。
        // 只读大文档仍用 LazyVStack。
        Group {
            if isInlineEditable {
                VStack(alignment: .leading, spacing: 9) {
                    blockRows
                }
            } else {
                LazyVStack(alignment: .leading, spacing: 9) {
                    blockRows
                }
            }
        }
        .modifier(ConditionalTextSelection(enabled: !isInlineEditable))
        .onAppear {
            cachedBlocks = Self.parseBlocks(from: markdown, ensureEditableBlankLine: isInlineEditable)
        }
        .onChange(of: markdown) { _, newValue in
            cachedBlocks = Self.parseBlocks(from: newValue, ensureEditableBlankLine: isInlineEditable)
        }
    }

    @ViewBuilder
    private var blockRows: some View {
        ForEach(visibleBlocks, id: \.block.id) { item in
            switch item.block {
            case .frontmatter(_, let pairs):
                renderFrontmatter(pairs: pairs)
            case .callout(_, let kind, let title, let foldKey, let lines):
                renderCallout(foldKey: foldKey, kind: kind, title: title, lines: lines)
            case .mermaid(_, let source):
                MermaidDiagramView(source: source)
            case .code(_, let lang, let body):
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(lang.isEmpty ? "code" : lang)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.tertiary)
                        Spacer()
                        Button {
                            if let onCopyCode {
                                onCopyCode(body)
                            } else {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(body, forType: .string)
                            }
                        } label: {
                            Label("复制", systemImage: "doc.on.doc")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    // 可编辑栈内避免再套横向 ScrollView，减少嵌套懒布局风险
                    Text(body)
                        .font(.system(size: 13, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(HarnessTheme.subtleChip, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(HarnessTheme.hairline, lineWidth: 0.8))
            case .table(let tableID, let headerLineIndex, let headers, let rows):
                renderTable(tableID: tableID, headerLineIndex: headerLineIndex, headers: headers, rows: rows)
            case .line(_, let lineIndex, let line):
                EditableMarkdownLineRow(
                    line: line,
                    lineIndex: lineIndex,
                    isEditable: isInlineEditable,
                    isFoldedHeading: item.isFoldedHeading,
                    resolveAssetURL: resolveAssetURL,
                    onToggleTask: (onToggleTaskLine != nil || isInlineEditable) ? {
                        handleToggleLineTask(lineIndex)
                    } : nil,
                    onToggleFoldHeading: {
                        guard let path = item.headingPath else { return }
                        withAnimation(.easeOut(duration: 0.14)) {
                            if collapsedHeadingPaths.contains(path) {
                                collapsedHeadingPaths.remove(path)
                            } else {
                                collapsedHeadingPaths.insert(path)
                            }
                        }
                    },
                    onCommitLineEdit: { newLine, insertBlankAfter in
                        var updated = MarkdownInlinePatcher.updateLine(in: markdown, lineIndex: lineIndex, newLine: newLine)
                        if insertBlankAfter {
                            updated = MarkdownInlinePatcher.insertLineAfter(in: updated, lineIndex: lineIndex, newLine: "")
                        }
                        if updated != markdown {
                            onMarkdownChange?(updated)
                        }
                    }
                )
            }
        }
    }

    // MARK: - YAML Frontmatter 胶囊条

    @ViewBuilder
    private func renderFrontmatter(pairs: [(key: String, value: String)]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeOut(duration: 0.14)) {
                    isFrontmatterExpanded.toggle()
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: isFrontmatterExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                    Text("文档属性 (\(pairs.count))")
                        .font(.system(size: 11, weight: .medium))
                }
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)

            if isFrontmatterExpanded {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(pairs.enumerated()), id: \.offset) { _, pair in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(pair.key)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .frame(minWidth: 72, alignment: .leading)
                            Text(pair.value.isEmpty ? "—" : pair.value)
                                .font(.system(size: 12))
                                .foregroundStyle(.primary.opacity(0.88))
                                .textSelection(.enabled)
                        }
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(HarnessTheme.hairline, lineWidth: 0.7)
        )
        .padding(.bottom, 4)
    }

    // MARK: - Callout 提示卡片（Obsidian / GitHub 风格）

    @ViewBuilder
    private func renderCallout(foldKey: String, kind: CalloutKind, title: String, lines: [(lineIndex: Int, text: String)]) -> some View {
        let isCollapsed = collapsedCalloutKeys.contains(foldKey)
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeOut(duration: 0.14)) {
                    if isCollapsed {
                        collapsedCalloutKeys.remove(foldKey)
                    } else {
                        collapsedCalloutKeys.insert(foldKey)
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: kind.icon)
                        .font(.system(size: 12.5))
                        .foregroundStyle(kind.accentColor)
                    Text(title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(kind.accentColor)
                    Spacer()
                    Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(kind.accentColor.opacity(0.7))
                }
            }
            .buttonStyle(.plain)

            if !isCollapsed && !lines.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(lines, id: \.lineIndex) { item in
                        if item.text.trimmingCharacters(in: .whitespaces).isEmpty {
                            Spacer().frame(height: 3)
                        } else {
                            MarkdownInlineTextRenderer.text(item.text)
                                .font(.system(size: 14))
                                .lineSpacing(4.5)
                                .foregroundStyle(.primary.opacity(0.88))
                        }
                    }
                }
                .padding(.leading, 2)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(kind.accentColor.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 2)
                .fill(kind.accentColor.opacity(0.85))
                .frame(width: 3)
                .padding(.vertical, 4)
        }
        .padding(.vertical, 2)
    }

    // MARK: - 可原地编辑的交互式表格（局部刷新隔离，打字/悬停零卡顿）

    @ViewBuilder
    private func renderTable(
        tableID: Int,
        headerLineIndex: Int,
        headers: [String],
        rows: [(lineIndex: Int, cells: [String])]
    ) -> some View {
        let colCount = max(headers.count, rows.map(\.cells.count).max() ?? 0)
        let rowLineIndices = rows.map(\.lineIndex)
        let lastLineIndex = rows.last?.lineIndex ?? (headerLineIndex + 1)

        VStack(alignment: .leading, spacing: 4) {
            VStack(alignment: .leading, spacing: 0) {
                // 表头
                HStack(alignment: .top, spacing: 0) {
                    ForEach(0..<colCount, id: \.self) { col in
                        let title = col < headers.count ? headers[col] : ""
                        let key = TableCellKey(tableID: tableID, lineIndex: headerLineIndex, colIndex: col)
                        EditableTableCellView(
                            rawText: title,
                            isHeader: true,
                            isEditable: isInlineEditable,
                            isEditing: activeCellKey == key,
                            onActivate: { activeCellKey = key },
                            onToggleCheckbox: { _ in },
                            onCommit: { newVal, advance in
                                commitTableCell(
                                    tableID: tableID,
                                    headerLineIndex: headerLineIndex,
                                    rowLineIndices: rowLineIndices,
                                    lineIndex: headerLineIndex,
                                    rowOffset: -1,
                                    colIndex: col,
                                    colCount: colCount,
                                    newValue: newVal,
                                    advance: advance
                                )
                            },
                            onCancel: {
                                if activeCellKey == key { activeCellKey = nil }
                            }
                        )
                    }
                }
                .background(Color.primary.opacity(0.055))

                // 数据行
                ForEach(Array(rows.enumerated()), id: \.element.lineIndex) { rowIdx, row in
                    Rectangle().fill(HarnessTheme.hairline).frame(height: 0.7)
                    EditableTableRowContainer(
                        isStriped: rowIdx % 2 == 1,
                        canDelete: isInlineEditable,
                        onDelete: {
                            activeCellKey = nil
                            let updated = MarkdownInlinePatcher.deleteLine(in: markdown, lineIndex: row.lineIndex)
                            onMarkdownChange?(updated)
                        }
                    ) {
                        HStack(alignment: .top, spacing: 0) {
                            ForEach(0..<colCount, id: \.self) { col in
                                let cell = col < row.cells.count ? row.cells[col] : ""
                                let key = TableCellKey(tableID: tableID, lineIndex: row.lineIndex, colIndex: col)
                                EditableTableCellView(
                                    rawText: cell,
                                    isHeader: false,
                                    isEditable: isInlineEditable,
                                    isEditing: activeCellKey == key,
                                    onActivate: { activeCellKey = key },
                                    onToggleCheckbox: { occIdx in
                                        activeCellKey = nil
                                        let updated = MarkdownInlinePatcher.toggleTableCellCheckbox(
                                            in: markdown,
                                            lineIndex: row.lineIndex,
                                            columnIndex: col,
                                            occurrenceIndex: occIdx
                                        )
                                        onMarkdownChange?(updated)
                                    },
                                    onCommit: { newVal, advance in
                                        commitTableCell(
                                            tableID: tableID,
                                            headerLineIndex: headerLineIndex,
                                            rowLineIndices: rowLineIndices,
                                            lineIndex: row.lineIndex,
                                            rowOffset: rowIdx,
                                            colIndex: col,
                                            colCount: colCount,
                                            newValue: newVal,
                                            advance: advance
                                        )
                                    },
                                    onCancel: {
                                        if activeCellKey == key { activeCellKey = nil }
                                    }
                                )
                            }
                        }
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(HarnessTheme.hairline, lineWidth: 0.9)
            )

            if isInlineEditable {
                HStack(spacing: 8) {
                    Spacer()
                    Button {
                        activeCellKey = nil
                        let updated = MarkdownInlinePatcher.appendTableRow(
                            in: markdown,
                            afterLineIndex: lastLineIndex,
                            columnCount: colCount
                        )
                        onMarkdownChange?(updated)
                    } label: {
                        Label("添加行", systemImage: "plus")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func commitTableCell(
        tableID: Int,
        headerLineIndex: Int,
        rowLineIndices: [Int],
        lineIndex: Int,
        rowOffset: Int,
        colIndex: Int,
        colCount: Int,
        newValue: String,
        advance: Int // 0 = 结束, 1 = Tab 下一格, -1 = ⇧Tab 上一格
    ) {
        let updated = MarkdownInlinePatcher.updateTableCell(
            in: markdown,
            lineIndex: lineIndex,
            columnIndex: colIndex,
            newValue: newValue
        )
        if updated != markdown {
            onMarkdownChange?(updated)
        }

        guard advance != 0 else {
            if activeCellKey == TableCellKey(tableID: tableID, lineIndex: lineIndex, colIndex: colIndex) {
                activeCellKey = nil
            }
            return
        }

        var nextRowOffset = rowOffset
        var nextCol = colIndex + advance
        if nextCol >= colCount {
            nextCol = 0
            nextRowOffset += 1
        } else if nextCol < 0 {
            nextCol = max(0, colCount - 1)
            nextRowOffset -= 1
        }

        if nextRowOffset >= -1 && nextRowOffset < rowLineIndices.count {
            let nextLineIdx = (nextRowOffset == -1) ? headerLineIndex : rowLineIndices[nextRowOffset]
            activeCellKey = TableCellKey(tableID: tableID, lineIndex: nextLineIdx, colIndex: nextCol)
        } else {
            activeCellKey = nil
        }
    }

    private func handleToggleLineTask(_ lineIndex: Int) {
        if let onToggleTaskLine {
            onToggleTaskLine(lineIndex)
        } else if let onMarkdownChange {
            onMarkdownChange(MarkdownInlinePatcher.toggleCheckbox(in: markdown, lineIndex: lineIndex, occurrenceIndex: 0))
        }
    }
}

// MARK: - 独立隔离的轻量级行内渲染与编辑组件（避免单格打字/悬停引发全篇重绘）

private enum MarkdownInlineTextRenderer {
    static let checkboxRegex = try! NSRegularExpression(pattern: #"\[([ xX])\]"#)

    /// macOS TextField 程序聚焦时默认会全选文本；将当前 field editor 光标移到最后一个非空白字符之后（忽略行尾多余空格）
    @MainActor
    static func moveActiveFieldEditorCaretToEnd() {
        DispatchQueue.main.async {
            guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView else { return }
            let raw = editor.string
            let trimmedTail = raw.replacingOccurrences(of: #"[ \t]+$"#, with: "", options: .regularExpression)
            let len = (trimmedTail as NSString).length
            editor.setSelectedRange(NSRange(location: len, length: 0))
        }
    }

    struct CheckboxItem {
        let checked: Bool
        let label: String
    }

    static func text(_ raw: String) -> Text {
        if let attributed = try? AttributedString(
            markdown: raw,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            return Text(attributed)
        }
        return Text(raw)
    }

    static func parseInlineCheckboxes(in cell: String) -> [CheckboxItem]? {
        guard cell.contains("[") else { return nil }
        let stripped = cell.trimmingCharacters(in: .whitespaces)
        let unwrapped: String
        if stripped.hasPrefix("`") && stripped.hasSuffix("`") && stripped.count >= 2 {
            unwrapped = String(stripped.dropFirst().dropLast())
        } else {
            unwrapped = stripped
        }
        let ns = unwrapped as NSString
        let matches = checkboxRegex.matches(in: unwrapped, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return nil }

        var items: [CheckboxItem] = []
        items.reserveCapacity(matches.count)
        for i in 0..<matches.count {
            let m = matches[i]
            let token = ns.substring(with: m.range)
            let checked = token != "[ ]"
            let labelStart = NSMaxRange(m.range)
            let labelEnd = (i + 1 < matches.count) ? matches[i + 1].range.location : ns.length
            let label = ns.substring(with: NSRange(location: labelStart, length: max(0, labelEnd - labelStart)))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            items.append(CheckboxItem(checked: checked, label: label.isEmpty ? "选项 \(i + 1)" : label))
        }
        return items
    }
}

private struct EditableTableRowContainer<Content: View>: View {
    let isStriped: Bool
    let canDelete: Bool
    let onDelete: () -> Void
    @ViewBuilder let content: () -> Content

    @State private var isHovered: Bool = false

    var body: some View {
        content()
            .background(isStriped ? Color.primary.opacity(0.02) : Color.clear)
            .overlay(alignment: .topTrailing) {
                if canDelete && isHovered {
                    Button(action: onDelete) {
                        Image(systemName: "minus.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary.opacity(0.65))
                            .padding(4)
                    }
                    .buttonStyle(.plain)
                    .help("删除此行")
                }
            }
            .onHover { hovering in
                isHovered = hovering
            }
    }
}

private struct EditableTableCellView: View {
    let rawText: String
    let isHeader: Bool
    let isEditable: Bool
    let isEditing: Bool
    let onActivate: () -> Void
    let onToggleCheckbox: (Int) -> Void
    let onCommit: (String, Int) -> Void
    let onCancel: () -> Void

    @State private var draft: String = ""
    @State private var isHovered: Bool = false
    @State private var editingStartedAt: Date = .distantPast
    @State private var didCommitOrCancel: Bool = false
    @FocusState private var isFocused: Bool

    private static func decodeCellText(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "<br>", with: "\n")
            .replacingOccurrences(of: "<br/>", with: "\n")
            .replacingOccurrences(of: "<br />", with: "\n")
            .replacingOccurrences(of: "\\|", with: "|")
    }

    var body: some View {
        if isEditable && isEditing {
            TextField(isHeader ? "表头…" : "输入内容…", text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5, weight: isHeader ? .semibold : .regular))
                .focused($isFocused)
                .onSubmit {
                    guard !didCommitOrCancel else { return }
                    didCommitOrCancel = true
                    onCommit(draft, 0)
                }
                .onExitCommand {
                    didCommitOrCancel = true
                    onCancel()
                }
                .onKeyPress(keys: [.tab]) { press in
                    guard !didCommitOrCancel else { return .handled }
                    didCommitOrCancel = true
                    onCommit(draft, press.modifiers.contains(.shift) ? -1 : 1)
                    return .handled
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .background(Color(nsColor: .textBackgroundColor))
                .overlay(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.65), lineWidth: 1.2)
                        .padding(1)
                )
                .onAppear {
                    draft = Self.decodeCellText(rawText)
                    didCommitOrCancel = false
                    editingStartedAt = Date()
                    DispatchQueue.main.async {
                        isFocused = true
                    }
                }
                .onDisappear {
                    // 用户在编辑格 A 时直接点击格 B：格 A 被卸载前确保将草稿落盘不丢字
                    if !didCommitOrCancel {
                        didCommitOrCancel = true
                        onCommit(draft, 0)
                    }
                }
                .onChange(of: isFocused) { wasFocused, nowFocused in
                    if nowFocused {
                        MarkdownInlineTextRenderer.moveActiveFieldEditorCaretToEnd()
                    } else if wasFocused && !didCommitOrCancel && Date().timeIntervalSince(editingStartedAt) > 0.18 {
                        didCommitOrCancel = true
                        onCommit(draft, 0)
                    }
                }
        } else if !isHeader, isEditable, let checkboxItems = MarkdownInlineTextRenderer.parseInlineCheckboxes(in: rawText) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(checkboxItems.enumerated()), id: \.offset) { idx, item in
                    Button {
                        onToggleCheckbox(idx)
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Image(systemName: item.checked ? "checkmark.square.fill" : "square")
                                .font(.system(size: 12))
                                .foregroundStyle(item.checked ? Color.green : Color.accentColor)
                            Text(item.label)
                                .font(.system(size: 12.5, weight: item.checked ? .medium : .regular))
                                .foregroundStyle(item.checked ? Color.primary : Color.primary.opacity(0.85))
                        }
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1.5)
                        .background(
                            item.checked ? Color.green.opacity(0.09) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .overlay(alignment: .topTrailing) {
                if isHovered {
                    Button(action: onActivate) {
                        Image(systemName: "pencil")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                            .padding(4)
                    }
                    .buttonStyle(.plain)
                    .help("编辑此单元格原始文本")
                }
            }
            .onHover { hovering in
                isHovered = hovering
            }
        } else {
            let displayText = Self.decodeCellText(rawText)
            let cellLabel = Group {
                if displayText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && isEditable && !isHeader {
                    Text("点击填写…")
                        .font(.system(size: 12))
                        .foregroundStyle(.quaternary)
                } else {
                    MarkdownInlineTextRenderer.text(displayText)
                        .font(.system(size: 12.5, weight: isHeader ? .semibold : .regular))
                        .lineSpacing(3.5)
                        .foregroundStyle(isHeader ? Color.primary : Color.primary.opacity(0.9))
                }
            }
            .frame(maxWidth: .infinity, minHeight: 20, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                (isEditable && isHovered) ? Color.accentColor.opacity(0.06) : Color.clear
            )
            .contentShape(Rectangle())

            if isEditable {
                Button(action: onActivate) {
                    cellLabel
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    isHovered = hovering
                }
            } else {
                cellLabel
            }
        }
    }
}

private struct EditableMarkdownLineRow: View {
    let line: String
    let lineIndex: Int
    let isEditable: Bool
    let isFoldedHeading: Bool
    let resolveAssetURL: ((String) -> URL?)?
    let onToggleTask: (() -> Void)?
    let onToggleFoldHeading: () -> Void
    /// (newLine, insertBlankAfter) — ↩ 保存并可在下方插入空行以续写
    let onCommitLineEdit: (String, Bool) -> Void

    @State private var isEditing: Bool = false
    @State private var draft: String = ""
    @State private var isHovered: Bool = false
    @State private var editingStartedAt: Date = .distantPast
    @State private var didCommitOrCancel: Bool = false
    @FocusState private var isFocused: Bool

    private var editingFont: Font {
        let trimmed = draft.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("# ") { return .system(size: 21, weight: .bold) }
        if trimmed.hasPrefix("## ") { return .system(size: 17.5, weight: .semibold) }
        if trimmed.hasPrefix("### ") { return .system(size: 15.5, weight: .semibold) }
        return .system(size: 14.5)
    }

    var body: some View {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if isEditable && isEditing {
            VStack(alignment: .leading, spacing: 4) {
                TextField("", text: $draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(editingFont)
                    .focused($isFocused)
                    .onSubmit {
                        commit(insertBlankAfter: true)
                    }
                    .onExitCommand {
                        cancel()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color.accentColor.opacity(0.55), lineWidth: 1.1)
                    )

                HStack(spacing: 8) {
                    Text("↩ 保存并换行 · Esc 取消 · 可继续写 ## / ** / - ")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                    Spacer()
                    Button("取消") { cancel() }
                        .buttonStyle(.plain)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Button("保存") { commit(insertBlankAfter: false) }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                }
                .padding(.horizontal, 2)
            }
            .padding(.vertical, 2)
            .onAppear {
                didCommitOrCancel = false
                editingStartedAt = Date()
                DispatchQueue.main.async {
                    isFocused = true
                }
            }
            .onChange(of: isFocused) { wasFocused, nowFocused in
                if nowFocused {
                    MarkdownInlineTextRenderer.moveActiveFieldEditorCaretToEnd()
                } else if wasFocused && isEditing && !didCommitOrCancel && Date().timeIntervalSince(editingStartedAt) > 0.18 {
                    // 延迟 80ms，让点击「取消」按钮先置位 didCommitOrCancel，避免失焦抢先保存
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                        if isEditing && !didCommitOrCancel {
                            commit(insertBlankAfter: false)
                        }
                    }
                }
            }
        } else {
            // 空白行与正文均可点选进入 Visual 编辑；分割线除外
            let canEditLine = isEditable && trimmed != "---"
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                lineContentView(trimmed: trimmed)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if canEditLine && isHovered {
                    Button {
                        beginEdit()
                    } label: {
                        Image(systemName: "pencil")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .padding(4)
                            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .help("编辑此行")
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, trimmed.isEmpty ? 6 : 1)
            .frame(minHeight: trimmed.isEmpty ? 22 : nil)
            .background(
                (canEditLine && isHovered) ? Color.primary.opacity(0.025) : Color.clear,
                in: RoundedRectangle(cornerRadius: 5, style: .continuous)
            )
            .contentShape(Rectangle())
            .onHover { hovering in
                isHovered = hovering
            }
            .onTapGesture {
                guard canEditLine else { return }
                beginEdit()
            }
        }
    }

    private func beginEdit() {
        draft = line
        didCommitOrCancel = false
        isEditing = true
    }

    private func commit(insertBlankAfter: Bool) {
        guard !didCommitOrCancel else { return }
        didCommitOrCancel = true
        isEditing = false
        isFocused = false
        if draft != line || insertBlankAfter {
            onCommitLineEdit(draft, insertBlankAfter)
        }
    }

    private func cancel() {
        didCommitOrCancel = true
        isEditing = false
        isFocused = false
    }

    @ViewBuilder
    private func headingView(level: Int, text: String) -> some View {
        let fontSize: CGFloat = level == 1 ? 24 : (level == 2 ? 19 : 16.5)
        let weight: Font.Weight = level == 1 ? .bold : .semibold
        let topPad: CGFloat = level == 1 ? 4 : (level == 2 ? 10 : 6)
        let showChevron = isFoldedHeading || isHovered

        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Button(action: onToggleFoldHeading) {
                Image(systemName: isFoldedHeading ? "chevron.right" : "chevron.down")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(isFoldedHeading ? Color.accentColor : Color.secondary.opacity(0.65))
                    .frame(width: 14, height: 14)
                    .opacity(showChevron ? 1 : 0)
            }
            .buttonStyle(.plain)
            .help(isFoldedHeading ? "展开此章节" : "折叠此章节")

            MarkdownInlineTextRenderer.text(text)
                .font(.system(size: fontSize, weight: weight))

            if isFoldedHeading {
                Text("已折叠")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(Color.primary.opacity(0.06), in: Capsule())
            }
        }
        .padding(.top, topPad)
    }

    @ViewBuilder
    private func lineContentView(trimmed: String) -> some View {
        if trimmed.isEmpty {
            Spacer().frame(height: 5)
        } else if let imagePath = MarkdownImageHelper.extractImagePath(from: trimmed),
                  let url = resolveAssetURL?(imagePath) {
            InlineAssetImageView(url: url)
        } else if trimmed == "---" {
            Divider().opacity(0.3).padding(.vertical, 6)
        } else if trimmed.hasPrefix("# ") {
            headingView(level: 1, text: String(trimmed.dropFirst(2)))
        } else if trimmed.hasPrefix("## ") {
            headingView(level: 2, text: String(trimmed.dropFirst(3)))
        } else if trimmed.hasPrefix("### ") {
            headingView(level: 3, text: String(trimmed.dropFirst(4)))
        } else if trimmed.hasPrefix("> ") {
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color.primary.opacity(0.22))
                    .frame(width: 2.5)
                MarkdownInlineTextRenderer.text(String(trimmed.dropFirst(2)))
                    .font(.system(size: 14.5))
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)
        } else if trimmed.hasPrefix("- [ ] ") || trimmed.hasPrefix("* [ ] ") {
            HStack(alignment: .top, spacing: 8) {
                Button {
                    onToggleTask?()
                } label: {
                    Image(systemName: "square")
                        .font(.system(size: 13))
                        .foregroundStyle(onToggleTask != nil ? Color.accentColor : .secondary)
                        .padding(.top, 2)
                }
                .buttonStyle(.plain)
                .disabled(onToggleTask == nil)
                MarkdownInlineTextRenderer.text(String(trimmed.dropFirst(6)))
                    .font(.system(size: 15))
                    .lineSpacing(5)
            }
        } else if trimmed.hasPrefix("- [x] ") || trimmed.hasPrefix("- [X] ") || trimmed.hasPrefix("* [x] ") || trimmed.hasPrefix("* [X] ") {
            HStack(alignment: .top, spacing: 8) {
                Button {
                    onToggleTask?()
                } label: {
                    Image(systemName: "checkmark.square.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.green)
                        .padding(.top, 2)
                }
                .buttonStyle(.plain)
                .disabled(onToggleTask == nil)
                MarkdownInlineTextRenderer.text(String(trimmed.dropFirst(6)))
                    .font(.system(size: 15))
                    .strikethrough(true, color: .secondary)
                    .foregroundStyle(.secondary)
                    .lineSpacing(5)
            }
        } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
            HStack(alignment: .top, spacing: 8) {
                Text("•")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.secondary)
                MarkdownInlineTextRenderer.text(String(trimmed.dropFirst(2)))
                    .font(.system(size: 15))
                    .lineSpacing(5)
            }
        } else if trimmed.hasPrefix("|") {
            Text(trimmed)
                .font(.system(size: 13, design: .monospaced))
        } else {
            MarkdownInlineTextRenderer.text(line)
                .font(.system(size: 15.5))
                .lineSpacing(6)
        }
    }
}

private struct ConditionalTextSelection: ViewModifier {
    let enabled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.textSelection(.enabled)
        } else {
            content.textSelection(.disabled)
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

enum MarkdownImageHelper {
    /// 识别 `![alt](path)` 语法并返回本地图片相对/绝对路径
    static func extractImagePath(from line: String) -> String? {
        guard line.hasPrefix("!["),
              let mid = line.range(of: "]("),
              line.hasSuffix(")") else {
            return nil
        }
        let path = String(line[mid.upperBound..<line.index(before: line.endIndex)])
            .trimmingCharacters(in: .whitespaces)
        return path.isEmpty ? nil : path
    }
}

struct InlineAssetImageView: View {
    let url: URL

    var body: some View {
        if let nsImage = NSImage(contentsOf: url) {
            Image(nsImage: nsImage)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: 560, maxHeight: 360, alignment: .leading)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(.primary.opacity(0.08), lineWidth: 0.8)
                )
                .padding(.vertical, 4)
        } else {
            Label("找不到图片附件：\(url.lastPathComponent)", systemImage: "photo.badge.exclamationmark")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
