import Foundation

/// 修改建议如何落到原文：审阅界面和真正合并必须共用这一结果。
public enum HunkPlacement: Equatable, Sendable {
    /// 引用为空，追加到文末（或按段落索引插入）
    case append
    /// 全文里恰好出现一次，`startLine` 是命中起点所在行（0-based）
    case replace(startLine: Int)
    /// 引用找不到，或出现了多次
    case unmatched
}

public enum HunkMatcher {
    public static func placement(originalText: String, in document: String) -> HunkPlacement {
        let quote = originalText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !quote.isEmpty else { return .append }
        let ranges = matchRanges(of: quote, in: document)
        guard ranges.count == 1, let range = ranges.first else { return .unmatched }
        return .replace(startLine: lineIndex(at: range.lowerBound, in: document))
    }

    /// 能安全合并时返回新正文；引用不是唯一命中时返回 nil，调用方不得改原文。
    public static func applying(
        originalText: String,
        proposedText: String,
        paragraphIndex: Int?,
        to document: String
    ) -> String? {
        let quote = originalText.trimmingCharacters(in: .whitespacesAndNewlines)
        if quote.isEmpty {
            guard !proposedText.isEmpty else { return document }
            return append(proposedText, afterParagraphIndex: paragraphIndex, to: document)
        }
        let ranges = matchRanges(of: quote, in: document)
        guard ranges.count == 1, let range = ranges.first else { return nil }
        var copy = document
        copy.replaceSubrange(range, with: proposedText)
        return copy
    }

    private static func matchRanges(of quote: String, in document: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var search = document.startIndex
        while search < document.endIndex,
              let range = document.range(of: quote, range: search..<document.endIndex) {
            ranges.append(range)
            search = document.index(after: range.lowerBound)
        }
        return ranges
    }

    private static func lineIndex(at index: String.Index, in document: String) -> Int {
        document[..<index].reduce(0) { count, character in
            character == "\n" ? count + 1 : count
        }
    }

    private static func append(_ proposedText: String, afterParagraphIndex: Int?, to document: String) -> String {
        var paragraphs = document.components(separatedBy: "\n\n")
        if let afterIndex = afterParagraphIndex, afterIndex >= 0, afterIndex < paragraphs.count {
            paragraphs.insert(proposedText, at: afterIndex + 1)
            return paragraphs.joined(separator: "\n\n")
        }
        return document.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n" + proposedText + "\n"
    }
}
