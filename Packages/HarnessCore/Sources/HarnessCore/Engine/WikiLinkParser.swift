import Foundation

/// 双向链接解析器：
/// 将 `[[标题]]`、`[[标题|显示名]]`、`[[标题#小节]]`、`[[标题#小节|显示名]]` 统一归一化为目标笔记标题，
/// 供点击跳转（openWikiLink）与笔记底部「来路」（反向链接 / 随记提及）共同使用。
public enum WikiLinkParser {
    private static let linkRegex = try! NSRegularExpression(pattern: #"\[\[([^\[\]\n]+?)\]\]"#)

    /// 从 `[[...]]` 内部文本中提取真正的目标（去掉 `|` 后的别名和 `#` 后的小节锚点）。
    /// 支持稳定 ID 链接：`id:<uuid>`。
    public static func targetTitle(from rawInner: String) -> String {
        var value = rawInner
        if let pipeIdx = value.firstIndex(of: "|") {
            value = String(value[..<pipeIdx])
        }
        if let hashIdx = value.firstIndex(of: "#") {
            value = String(value[..<hashIdx])
        }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 若目标为 `id:<uuid>`（或裸 UUID），返回对应 ID。
    public static func targetAnchorID(from rawInner: String) -> UUID? {
        let target = targetTitle(from: rawInner)
        if target.lowercased().hasPrefix("id:") {
            let raw = String(target.dropFirst(3)).trimmingCharacters(in: .whitespacesAndNewlines)
            return UUID(uuidString: raw)
        }
        return UUID(uuidString: target)
    }

    public static func idLink(anchorID: UUID, display: String? = nil) -> String {
        if let display, !display.isEmpty {
            return "[[id:\(anchorID.uuidString)|\(display)]]"
        }
        return "[[id:\(anchorID.uuidString)]]"
    }

    /// 与 `openWikiLink` 一致：标题按不区分大小写匹配；同一标题出现超过一次即视为歧义。
    public static func isTitleAmbiguous(_ title: String, among titles: [String]) -> Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let hits = titles.filter { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
        return hits.count != 1
    }

    /// 提取一段 Markdown 中所有 `[[...]]` 指向的规范化目标标题
    public static func extractTargetTitles(in markdown: String) -> [String] {
        guard markdown.contains("[[") else { return [] }
        let ns = markdown as NSString
        let matches = linkRegex.matches(in: markdown, range: NSRange(location: 0, length: ns.length))
        var result: [String] = []
        result.reserveCapacity(matches.count)
        for match in matches {
            let inner = ns.substring(with: match.range(at: 1))
            let target = targetTitle(from: inner)
            if !target.isEmpty {
                result.append(target)
            }
        }
        return result
    }

    /// 检查正文是否包含指向 `title` 的 `[[...]]` 链接，并返回首条命中行作为摘录
    public static func firstMatchingLine(in markdown: String, targetingTitle title: String) -> String? {
        firstMatchingLine(in: markdown, targetingAnchorID: nil, targetingTitle: title)
    }

    /// 按稳定 ID（优先）或标题查找反向链接行；兼容 `[[id:UUID|显示名]]` 与旧标题链接。
    public static func firstMatchingLine(
        in markdown: String,
        targetingAnchorID anchorID: UUID?,
        targetingTitle title: String?
    ) -> String? {
        guard markdown.contains("[[") else { return nil }
        let trimmedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let hasTitle = !trimmedTitle.isEmpty
        guard anchorID != nil || hasTitle else { return nil }

        for line in markdown.components(separatedBy: .newlines) {
            guard line.contains("[[") else { continue }
            if lineTargets(line, anchorID: anchorID, title: hasTitle ? trimmedTitle : nil) {
                return line.trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    /// 行内是否指向给定锚点 ID 或标题（ID 命中优先；标题不区分大小写）。
    public static func lineTargets(
        _ line: String,
        anchorID: UUID?,
        title: String?
    ) -> Bool {
        guard line.contains("[[") else { return false }
        let ns = line as NSString
        let matches = linkRegex.matches(in: line, range: NSRange(location: 0, length: ns.length))
        let trimmedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        for match in matches {
            let inner = ns.substring(with: match.range(at: 1))
            if let anchorID, let linkedID = targetAnchorID(from: inner), linkedID == anchorID {
                return true
            }
            if !trimmedTitle.isEmpty {
                let target = targetTitle(from: inner)
                // 纯 ID 链接不算标题命中，避免误把 id:UUID 当标题
                if targetAnchorID(from: inner) == nil,
                   target.caseInsensitiveCompare(trimmedTitle) == .orderedSame {
                    return true
                }
            }
        }
        return false
    }
}
