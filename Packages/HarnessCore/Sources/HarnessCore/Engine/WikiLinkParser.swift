import Foundation

/// 双向链接解析器：
/// 将 `[[标题]]`、`[[标题|显示名]]`、`[[标题#小节]]`、`[[标题#小节|显示名]]` 统一归一化为目标笔记标题，
/// 供点击跳转（openWikiLink）与笔记底部「来路」（反向链接 / 随记提及）共同使用。
public enum WikiLinkParser {
    private static let linkRegex = try! NSRegularExpression(pattern: #"\[\[([^\[\]\n]+?)\]\]"#)

    /// 从 `[[...]]` 内部文本中提取真正的目标标题（去掉 `|` 后的别名和 `#` 后的小节锚点）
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
        let trimmedTarget = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTarget.isEmpty, markdown.contains("[[") else { return nil }
        for line in markdown.components(separatedBy: .newlines) {
            guard line.contains("[[") else { continue }
            let targets = extractTargetTitles(in: line)
            if targets.contains(where: { $0.caseInsensitiveCompare(trimmedTarget) == .orderedSame }) {
                return line.trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }
}
