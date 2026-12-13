import Foundation

/// 无损 Markdown 原地补丁与格式转换引擎
/// - 专为「阅读态原地直接编辑（Live Preview）」设计：精准修改指定行/列/复选框，零破坏其他行字节
/// - 同时提供网页 HTML 粘贴转干净 Markdown 与 Markdown 导出富文本 HTML（飞书/邮件友好）
public enum MarkdownInlinePatcher: Sendable {
    private static let checkboxPattern = #"\[([ xX])\]"#

    // MARK: - 表格行解析与格式化（支持 \| 转义）

    public static func splitTableRow(_ line: String) -> [String] {
        var s = line.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("|") { s.removeFirst() }
        if s.hasSuffix("|") && !s.hasSuffix("\\|") { s.removeLast() }

        var cells: [String] = []
        var current = ""
        var escaped = false
        for ch in s {
            if escaped {
                current.append(ch)
                escaped = false
            } else if ch == "\\" {
                escaped = true
                current.append(ch)
            } else if ch == "|" {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(ch)
            }
        }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        return cells
    }

    public static func isTableSeparatorRow(_ line: String) -> Bool {
        let cells = splitTableRow(line)
        guard !cells.isEmpty else { return false }
        return cells.allSatisfy { cell in
            let cleaned = cell
                .replacingOccurrences(of: ":", with: "")
                .replacingOccurrences(of: "-", with: "")
                .trimmingCharacters(in: .whitespaces)
            return cleaned.isEmpty && cell.contains("-")
        }
    }

    public static func sanitizeCellForMarkdown(_ value: String) -> String {
        let normalizedNewlines = value
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\n", with: "<br>")
            .trimmingCharacters(in: .whitespaces)

        // 将未转义的 `|` 转义为 `\|`
        var result = ""
        var prevBackslash = false
        for ch in normalizedNewlines {
            if ch == "|" && !prevBackslash {
                result.append("\\|")
            } else {
                result.append(ch)
            }
            prevBackslash = (ch == "\\" && !prevBackslash)
        }
        return result
    }

    public static func formatTableRow(_ cells: [String], leadingWhitespace: String = "") -> String {
        let joined = cells.map { $0.isEmpty ? " " : " \($0) " }.joined(separator: "|")
        return "\(leadingWhitespace)|\(joined)|"
    }

    // MARK: - 复选框精准切换

    /// 切换指定行中第 `occurrenceIndex`（0-based）个 `[ ]` / `[x]` / `[X]`
    public static func toggleCheckbox(
        in markdown: String,
        lineIndex: Int,
        occurrenceIndex: Int = 0
    ) -> String {
        var lines = markdown.components(separatedBy: "\n")
        guard lines.indices.contains(lineIndex) else { return markdown }
        guard let updated = toggleCheckboxInString(lines[lineIndex], occurrenceIndex: occurrenceIndex) else {
            return markdown
        }
        lines[lineIndex] = updated
        return lines.joined(separator: "\n")
    }

    /// 切换表格指定行、指定列中第 `occurrenceIndex` 个 `[ ]` / `[x]`
    public static func toggleTableCellCheckbox(
        in markdown: String,
        lineIndex: Int,
        columnIndex: Int,
        occurrenceIndex: Int
    ) -> String {
        var lines = markdown.components(separatedBy: "\n")
        guard lines.indices.contains(lineIndex) else { return markdown }
        let originalLine = lines[lineIndex]
        let leading = String(originalLine.prefix(while: { $0 == " " || $0 == "\t" }))
        var cells = splitTableRow(originalLine)
        guard cells.indices.contains(columnIndex) else { return markdown }
        guard let updatedCell = toggleCheckboxInString(cells[columnIndex], occurrenceIndex: occurrenceIndex) else {
            return markdown
        }
        cells[columnIndex] = updatedCell
        lines[lineIndex] = formatTableRow(cells, leadingWhitespace: leading)
        return lines.joined(separator: "\n")
    }

    private static func toggleCheckboxInString(_ text: String, occurrenceIndex: Int) -> String? {
        guard occurrenceIndex >= 0,
              let regex = try? NSRegularExpression(pattern: checkboxPattern) else { return nil }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard occurrenceIndex < matches.count else { return nil }
        let target = matches[occurrenceIndex]
        let token = ns.substring(with: target.range)
        let replacement = (token == "[ ]") ? "[x]" : "[ ]"
        return ns.replacingCharacters(in: target.range, with: replacement)
    }

    // MARK: - 表格单元格与行原地编辑

    /// 精准更新表格某一行某一列的内容，不破坏其他行与列
    public static func updateTableCell(
        in markdown: String,
        lineIndex: Int,
        columnIndex: Int,
        newValue: String
    ) -> String {
        var lines = markdown.components(separatedBy: "\n")
        guard lines.indices.contains(lineIndex), columnIndex >= 0 else { return markdown }
        let originalLine = lines[lineIndex]
        let leading = String(originalLine.prefix(while: { $0 == " " || $0 == "\t" }))
        var cells = splitTableRow(originalLine)
        while cells.count <= columnIndex {
            cells.append("")
        }
        cells[columnIndex] = sanitizeCellForMarkdown(newValue)
        lines[lineIndex] = formatTableRow(cells, leadingWhitespace: leading)
        return lines.joined(separator: "\n")
    }

    /// 在表格指定行之后追加一行空数据行
    public static func appendTableRow(
        in markdown: String,
        afterLineIndex: Int,
        columnCount: Int
    ) -> String {
        var lines = markdown.components(separatedBy: "\n")
        guard afterLineIndex >= 0, afterLineIndex < lines.count else { return markdown }
        let cols = max(1, columnCount)
        let leading = String(lines[afterLineIndex].prefix(while: { $0 == " " || $0 == "\t" }))
        let emptyRow = formatTableRow(Array(repeating: "", count: cols), leadingWhitespace: leading)
        lines.insert(emptyRow, at: afterLineIndex + 1)
        return lines.joined(separator: "\n")
    }

    /// 删除指定行（用于删除表格数据行）
    public static func deleteLine(
        in markdown: String,
        lineIndex: Int
    ) -> String {
        var lines = markdown.components(separatedBy: "\n")
        guard lines.indices.contains(lineIndex) else { return markdown }
        lines.remove(at: lineIndex)
        return lines.joined(separator: "\n")
    }

    /// 原地替换单行（段落/标题/列表/引用）
    public static func updateLine(
        in markdown: String,
        lineIndex: Int,
        newLine: String
    ) -> String {
        var lines = markdown.components(separatedBy: "\n")
        // 空文档：允许从 0 行起写
        if lines.isEmpty || (lines.count == 1 && lines[0].isEmpty && lineIndex == 0) {
            return newLine
        }
        guard lines.indices.contains(lineIndex) else { return markdown }
        lines[lineIndex] = newLine
        return lines.joined(separator: "\n")
    }

    /// 在指定行后插入一行（Visual 回车续写新段落）
    public static func insertLineAfter(
        in markdown: String,
        lineIndex: Int,
        newLine: String = ""
    ) -> String {
        var lines = markdown.components(separatedBy: "\n")
        if lines.isEmpty {
            return newLine.isEmpty ? "\n" : "\(newLine)"
        }
        let insertAt = min(max(lineIndex + 1, 0), lines.count)
        lines.insert(newLine, at: insertAt)
        return lines.joined(separator: "\n")
    }

    // MARK: - 网页 HTML 粘贴转干净 Markdown

    /// 将剪贴板中的网页 HTML 轻量清洗为干净的 Markdown（支持标题、粗体、斜体、链接、行内代码、代码块、列表、段落）
    public static func htmlToMarkdown(_ html: String) -> String {
        var s = html

        // 移除 script / style / head / html 注释
        let stripPatterns = [
            #"(?is)<script[^>]*>.*?</script>"#,
            #"(?is)<style[^>]*>.*?</style>"#,
            #"(?is)<head[^>]*>.*?</head>"#,
            #"(?s)<!--.*?-->"#
        ]
        for pattern in stripPatterns {
            s = regexReplace(s, pattern: pattern, template: "")
        }

        // 代码块 <pre><code>...</code></pre>
        s = regexReplace(s, pattern: #"(?is)<pre[^>]*>\s*<code[^>]*>(.*?)</code>\s*</pre>"#, template: "\n```\n$1\n```\n")
        s = regexReplace(s, pattern: #"(?is)<pre[^>]*>(.*?)</pre>"#, template: "\n```\n$1\n```\n")

        // 标题 h1-h6
        for level in 1...6 {
            let hashes = String(repeating: "#", count: level)
            s = regexReplace(s, pattern: "(?is)<h\(level)[^>]*>(.*?)</h\(level)>", template: "\n\(hashes) $1\n")
        }

        // 链接 <a href="...">text</a>
        s = regexReplace(s, pattern: #"(?is)<a[^>]*href\s*=\s*["']([^"']+)["'][^>]*>(.*?)</a>"#, template: "[$2]($1)")

        // 行内样式
        s = regexReplace(s, pattern: #"(?is)<(?:strong|b)[^>]*>(.*?)</(?:strong|b)>"#, template: "**$1**")
        s = regexReplace(s, pattern: #"(?is)<(?:em|i)[^>]*>(.*?)</(?:em|i)>"#, template: "*$1*")
        s = regexReplace(s, pattern: #"(?is)<(?:del|s|strike)[^>]*>(.*?)</(?:del|s|strike)>"#, template: "~~$1~~")
        s = regexReplace(s, pattern: #"(?is)<code[^>]*>(.*?)</code>"#, template: "`$1`")

        // 引用块与列表项
        s = regexReplace(s, pattern: #"(?is)<blockquote[^>]*>(.*?)</blockquote>"#, template: "\n> $1\n")
        s = regexReplace(s, pattern: #"(?is)<li[^>]*>(.*?)</li>"#, template: "\n- $1")
        s = regexReplace(s, pattern: #"(?is)<hr\s*/?>"#, template: "\n---\n")
        s = regexReplace(s, pattern: #"(?is)<br\s*/?>"#, template: "\n")
        s = regexReplace(s, pattern: #"(?is)</(?:p|div|section|article|tr)>"#, template: "\n\n")
        s = regexReplace(s, pattern: #"(?is)</(?:td|th)>"#, template: " | ")

        // 去除剩余所有 HTML 标签
        s = regexReplace(s, pattern: #"(?s)<[^>]+>"#, template: "")

        // 解码常见 HTML 实体
        let entities: [(String, String)] = [
            ("&nbsp;", " "),
            ("&lt;", "<"),
            ("&gt;", ">"),
            ("&quot;", "\""),
            ("&#39;", "'"),
            ("&apos;", "'"),
            ("&mdash;", "—"),
            ("&ndash;", "–"),
            ("&amp;", "&")
        ]
        for (entity, decoded) in entities {
            s = s.replacingOccurrences(of: entity, with: decoded)
        }

        // 规范化空白行与首尾空格
        let cleanedLines = s
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }

        var output: [String] = []
        var emptyStreak = 0
        for line in cleanedLines {
            if line.isEmpty {
                emptyStreak += 1
                if emptyStreak <= 1 && !output.isEmpty {
                    output.append("")
                }
            } else {
                emptyStreak = 0
                output.append(line)
            }
        }
        return output.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Markdown 导出为富文本 HTML（飞书 / 微信 / 邮件粘贴友好）

    /// 将 Markdown 转换为带内联样式的标准 HTML，写入剪贴板 RTF/HTML 后可直接粘贴到飞书、邮件或 Word
    public static func markdownToRichHTML(_ markdown: String) -> String {
        let lines = markdown.components(separatedBy: "\n")
        var bodyParts: [String] = []
        var idx = 0

        // 跳过顶部 YAML frontmatter
        if lines.first?.trimmingCharacters(in: .whitespaces) == "---" {
            var endIdx = 1
            while endIdx < lines.count && lines[endIdx].trimmingCharacters(in: .whitespaces) != "---" {
                endIdx += 1
            }
            if endIdx < lines.count {
                idx = endIdx + 1
            }
        }

        while idx < lines.count {
            let line = lines[idx]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                idx += 1
                continue
            }

            // 围栏代码块
            if trimmed.hasPrefix("```") {
                var codeLines: [String] = []
                idx += 1
                while idx < lines.count && lines[idx].trimmingCharacters(in: .whitespaces) != "```" {
                    codeLines.append(lines[idx])
                    idx += 1
                }
                let escaped = escapeHTML(codeLines.joined(separator: "\n"))
                bodyParts.append("<pre style=\"background:#f5f5f7;padding:10px 12px;border-radius:6px;font-family:Menlo,Monaco,monospace;font-size:13px;overflow-x:auto;\"><code>\(escaped)</code></pre>")
                idx += 1
                continue
            }

            // 表格
            if trimmed.hasPrefix("|"), idx + 1 < lines.count, isTableSeparatorRow(lines[idx + 1]) {
                let headers = splitTableRow(trimmed)
                idx += 2
                var rows: [[String]] = []
                while idx < lines.count {
                    let rowTrimmed = lines[idx].trimmingCharacters(in: .whitespaces)
                    guard rowTrimmed.hasPrefix("|") else { break }
                    rows.append(splitTableRow(rowTrimmed))
                    idx += 1
                }
                var html = "<table style=\"border-collapse:collapse;width:100%;margin:10px 0;font-size:13.5px;\">"
                html += "<thead><tr style=\"background:#f3f4f6;\">"
                for h in headers {
                    html += "<th style=\"border:1px solid #d1d5db;padding:6px 10px;text-align:left;font-weight:600;\">\(inlineMarkdownToHTML(h))</th>"
                }
                html += "</tr></thead><tbody>"
                for row in rows {
                    html += "<tr>"
                    for col in 0..<max(headers.count, row.count) {
                        let cell = col < row.count ? row[col] : ""
                        html += "<td style=\"border:1px solid #d1d5db;padding:6px 10px;vertical-align:top;\">\(inlineMarkdownToHTML(cell))</td>"
                    }
                    html += "</tr>"
                }
                html += "</tbody></table>"
                bodyParts.append(html)
                continue
            }

            // 标题
            if trimmed.hasPrefix("### ") {
                bodyParts.append("<h3 style=\"font-size:16px;font-weight:600;margin:14px 0 6px;\">\(inlineMarkdownToHTML(String(trimmed.dropFirst(4))))</h3>")
            } else if trimmed.hasPrefix("## ") {
                bodyParts.append("<h2 style=\"font-size:19px;font-weight:600;margin:18px 0 8px;\">\(inlineMarkdownToHTML(String(trimmed.dropFirst(3))))</h2>")
            } else if trimmed.hasPrefix("# ") {
                bodyParts.append("<h1 style=\"font-size:23px;font-weight:700;margin:20px 0 10px;\">\(inlineMarkdownToHTML(String(trimmed.dropFirst(2))))</h1>")
            } else if trimmed == "---" || trimmed == "***" {
                bodyParts.append("<hr style=\"border:none;border-top:1px solid #e5e7eb;margin:14px 0;\"/>")
            } else if trimmed.hasPrefix("> ") {
                bodyParts.append("<blockquote style=\"border-left:3px solid #cbd5e1;margin:8px 0;padding:4px 12px;color:#4b5563;\">\(inlineMarkdownToHTML(String(trimmed.dropFirst(2))))</blockquote>")
            } else if trimmed.hasPrefix("- [ ] ") || trimmed.hasPrefix("* [ ] ") {
                bodyParts.append("<p style=\"margin:4px 0;\">☐ \(inlineMarkdownToHTML(String(trimmed.dropFirst(6))))</p>")
            } else if trimmed.hasPrefix("- [x] ") || trimmed.hasPrefix("- [X] ") || trimmed.hasPrefix("* [x] ") || trimmed.hasPrefix("* [X] ") {
                bodyParts.append("<p style=\"margin:4px 0;color:#6b7280;text-decoration:line-through;\">☑ \(inlineMarkdownToHTML(String(trimmed.dropFirst(6))))</p>")
            } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                bodyParts.append("<p style=\"margin:4px 0;padding-left:12px;\">• \(inlineMarkdownToHTML(String(trimmed.dropFirst(2))))</p>")
            } else {
                bodyParts.append("<p style=\"margin:6px 0;line-height:1.65;\">\(inlineMarkdownToHTML(line))</p>")
            }
            idx += 1
        }

        return """
        <!DOCTYPE html>
        <html><head><meta charset="utf-8"></head>
        <body style="font-family:-apple-system,BlinkMacSystemFont,'PingFang SC','Helvetica Neue',sans-serif;font-size:14.5px;color:#1f2937;line-height:1.65;">
        \(bodyParts.joined(separator: "\n"))
        </body></html>
        """
    }

    private static let protectedInlinePattern = try! NSRegularExpression(
        pattern: #"(?<!`)(`+)([^`\n].*?)\1(?!`)|\[([^\]\n]+)\]\(([^)\s]+)\)"#
    )

    private static func inlineMarkdownToHTML(_ text: String) -> String {
        let source = text as NSString
        let matches = protectedInlinePattern.matches(in: text, range: NSRange(location: 0, length: source.length))
        let protectedText = NSMutableString(string: text)
        let marker = matches.isEmpty ? "" : UUID().uuidString
        var replacements: [(placeholder: String, html: String)] = []
        for (index, match) in matches.enumerated().reversed() {
            let placeholder = "HARNESS\(marker)INLINE\(index)END"
            let html: String
            if match.range(at: 2).location != NSNotFound {
                let code = escapeHTML(source.substring(with: match.range(at: 2)))
                html = "<code style=\"background:#f3f4f6;padding:1px 4px;border-radius:3px;font-family:Menlo,monospace;font-size:0.9em;\">\(code)</code>"
            } else {
                let label = inlineMarkdownToHTML(source.substring(with: match.range(at: 3)))
                let target = source.substring(with: match.range(at: 4))
                if let url = URL(string: target), let scheme = url.scheme?.lowercased(),
                   scheme == "mailto" || (["https", "http"].contains(scheme) && url.host?.isEmpty == false) {
                    let href = escapeHTML(url.absoluteString)
                    html = "<a href=\"\(href)\" style=\"color:#2563eb;text-decoration:none;\">\(label)</a>"
                } else {
                    html = label
                }
            }
            protectedText.replaceCharacters(in: match.range, with: placeholder)
            replacements.append((placeholder, html))
        }
        var s = escapeHTML(protectedText as String)
        // 还原 <br>
        s = s.replacingOccurrences(of: "&lt;br&gt;", with: "<br>")
        s = s.replacingOccurrences(of: "&lt;br/&gt;", with: "<br>")
        s = s.replacingOccurrences(of: "&lt;br /&gt;", with: "<br>")
        // 粗体、斜体、删除线、高亮
        s = regexReplace(s, pattern: #"\*\*([^\*\n]+?)\*\*"#, template: "<strong>$1</strong>")
        s = regexReplace(s, pattern: #"(?<!\*)\*([^\*\n]+?)\*(?!\*)"#, template: "<em>$1</em>")
        s = regexReplace(s, pattern: #"~~([^~\n]+?)~~"#, template: "<del>$1</del>")
        s = regexReplace(s, pattern: #"==([^=\n]+?)=="#, template: "<mark style=\"background:#fef08a;padding:0 2px;\">$1</mark>")
        for replacement in replacements {
            s = s.replacingOccurrences(of: replacement.placeholder, with: replacement.html)
        }
        return s
    }

    private static func escapeHTML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    private static func regexReplace(_ text: String, pattern: String, template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
    }
}
