import Foundation

/// Uses the current user's command as permission to edit, never model output or earlier turns.
public enum AnchorChatEditIntent: Equatable, Sendable {
    case direct
    case review

    private static let polite = #"^(?:(?:好|那就|现在|麻烦|请|你|帮我|给我|就)\s*)*"#
    private static let edit = #"(?:修改|改写|重写|编辑|调整|改|润色|精简|替换|删除|补充|追加|写入)"#

    public static func recognize(_ prompt: String) -> AnchorChatEditIntent? {
        let directive = firstDirective(in: prompt)
        guard !directive.contains("?"), !directive.contains("？"),
              directive.range(of: #"不要|不用|别|不许|如果|假如|仅讨论|怎么|如何|能否|能不能|可不可以"#,
                              options: .regularExpression) == nil else { return nil }

        let target = #"(?:《[^》]+》|当前(?:这篇)?(?:笔记|文档)|这[篇份本](?:笔记|文档)?|原文|正文)"#
        let direct = polite + #"(?:(?:把|将|在)"# + target + #")?直接(?:帮我|给我|在原文中?)?\s*(?:"# + edit
            + #"|(?:把|将).{1,44}(?:改成|改为|换成|替换为|替换成|写成|删掉|删除|精简|润色|调整))"#
        let review = polite + #"(?:(?:给|为|对)"# + target + #")?(?:生成|提交|提出|给出)(?:一份|一些|行内|待审|的)*修改建议"#
        if directive.range(of: review, options: .regularExpression) != nil { return .review }
        if directive.range(of: direct, options: .regularExpression) != nil,
           prompt.range(of: #"不要(?:实际)?(?:写入|改动|保存|覆盖|直接改)|只(?:需要|要)?(?:给|提供)(?:修改)?建议"#,
                        options: .regularExpression) == nil,
           !directive.contains("修改建议"), !directive.contains("先给建议") { return .direct }
        return nil
    }

    public static func namedTargets(in prompt: String) -> [String] {
        let directive = firstDirective(in: prompt)
        let namedTarget = polite + #"(?:直接\s*(?:帮我|给我)?\s*)?(?:把|将|在|给|为|对|"# + edit
            + #")\s*《[^》]+》(?>\s*(?:和|与|及|、)\s*《[^》]+》)*"#
        guard let range = directive.range(of: namedTarget, options: .regularExpression) else { return [] }
        let pieces = directive[range].split(separator: "《").dropFirst()
        return pieces.compactMap { part in
            guard let end = part.firstIndex(of: "》"), end > part.startIndex else { return nil }
            return String(part[..<end])
        }
    }

    private static func firstDirective(in prompt: String) -> String {
        prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"^(?:好[的吧]?|行|可以)[，,]\s*"#,
                                  with: "", options: .regularExpression)
            .prefix { !"，,：:。；;\n".contains($0) }
            .trimmingCharacters(in: .whitespaces)
    }
}
