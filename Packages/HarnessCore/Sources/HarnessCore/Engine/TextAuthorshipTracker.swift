import Foundation

/// 文本来源归属（iA Writer 风格会话级作者追踪，不污染磁盘 Markdown 纯文本）
public enum TextAuthorSource: String, Sendable, Equatable, Codable {
    /// 人类亲手输入或修改归化的文字
    case human
    /// AI 生成或建议注入的文字（幽灵字接受、update_current_draft、接受修改建议）
    case ai
    /// 从外部剪贴板粘贴进入的文字
    case pasted
}

/// UTF-16 偏移区间对应的非本人来源标记
public struct AuthorshipSpan: Sendable, Equatable {
    public var location: Int
    public var length: Int
    public var source: TextAuthorSource

    public var end: Int { location + length }

    public init(location: Int, length: Int, source: TextAuthorSource) {
        self.location = location
        self.length = length
        self.source = source
    }
}

/// 纯会话态文本作者归属区间追踪器
/// - 仅保存非 `.human`（即 `.ai` / `.pasted`）区间，保持严格升序、互不重叠、相邻同源自动合并
/// - 人类在任意非本人区间内插入或改写字符时，区间自动拆分并偏移，新打的字即刻归化为 `.human`
public struct TextAuthorshipTracker: Sendable, Equatable {
    public private(set) var spans: [AuthorshipSpan] = []

    public init(spans: [AuthorshipSpan] = []) {
        self.spans = spans
        normalize()
    }

    public var isEmpty: Bool { spans.isEmpty }

    public mutating func clearAll() {
        spans.removeAll()
    }

    /// 统计当前文档内各类非本人来源的字符数（UTF-16 长度近似）
    public func summary() -> (aiChars: Int, pastedChars: Int) {
        var ai = 0
        var pasted = 0
        for s in spans {
            switch s.source {
            case .ai: ai += s.length
            case .pasted: pasted += s.length
            case .human: break
            }
        }
        return (ai, pasted)
    }

    /// 记录一次编辑操作（UTF-16 坐标系，与 NSTextView / NSRange 一致）
    public mutating func recordEdit(
        location: Int,
        replacedLength: Int,
        replacementLength: Int,
        source: TextAuthorSource
    ) {
        let editStart = max(0, location)
        let delLen = max(0, replacedLength)
        let insLen = max(0, replacementLength)
        let editEnd = editStart + delLen
        let delta = insLen - delLen

        var updated: [AuthorshipSpan] = []
        updated.reserveCapacity(spans.count + 2)

        for span in spans {
            if span.end <= editStart {
                // 完全在编辑点左侧：保持不变
                updated.append(span)
            } else if span.location >= editEnd {
                // 完全在编辑点右侧：整体平移
                let newLoc = span.location + delta
                if newLoc >= 0 && span.length > 0 {
                    updated.append(AuthorshipSpan(location: newLoc, length: span.length, source: span.source))
                }
            } else {
                // 与编辑区间有交集（或编辑点正好插在区间内部）：按左右残片拆分
                if span.location < editStart {
                    let leftLen = editStart - span.location
                    if leftLen > 0 {
                        updated.append(AuthorshipSpan(location: span.location, length: leftLen, source: span.source))
                    }
                }
                if span.end > editEnd {
                    let rightLen = span.end - editEnd
                    let rightLoc = editStart + insLen
                    if rightLen > 0 && rightLoc >= 0 {
                        updated.append(AuthorshipSpan(location: rightLoc, length: rightLen, source: span.source))
                    }
                }
            }
        }

        if source != .human && insLen > 0 {
            updated.append(AuthorshipSpan(location: editStart, length: insLen, source: source))
        }

        spans = updated
        normalize()
    }

    /// 通过 UTF-16 共同前后缀 diff 追踪外部整体文本替换（如 update_current_draft 或接受 DiffHunk）
    public mutating func applyDiff(oldText: String, newText: String, source: TextAuthorSource) {
        guard oldText != newText else { return }
        let oldNS = oldText as NSString
        let newNS = newText as NSString
        let oldLen = oldNS.length
        let newLen = newNS.length

        var prefix = 0
        while prefix < oldLen && prefix < newLen && oldNS.character(at: prefix) == newNS.character(at: prefix) {
            prefix += 1
        }

        var suffix = 0
        while suffix < (oldLen - prefix) && suffix < (newLen - prefix)
            && oldNS.character(at: oldLen - 1 - suffix) == newNS.character(at: newLen - 1 - suffix) {
            suffix += 1
        }

        let replacedLen = oldLen - prefix - suffix
        let replacementLen = newLen - prefix - suffix
        recordEdit(location: prefix, replacedLength: replacedLen, replacementLength: replacementLen, source: source)
        clamp(to: newLen)
    }

    /// 安全裁剪所有区间，确保绝不越界
    public mutating func clamp(to totalUTF16Length: Int) {
        let limit = max(0, totalUTF16Length)
        spans = spans.compactMap { span in
            let start = max(0, min(span.location, limit))
            let end = max(start, min(span.end, limit))
            let len = end - start
            return len > 0 ? AuthorshipSpan(location: start, length: len, source: span.source) : nil
        }
        normalize()
    }

    private mutating func normalize() {
        spans = spans
            .filter { $0.source != .human && $0.length > 0 && $0.location >= 0 }
            .sorted { lhs, rhs in
                if lhs.location != rhs.location { return lhs.location < rhs.location }
                return lhs.length < rhs.length
            }

        guard spans.count > 1 else { return }
        var merged: [AuthorshipSpan] = []
        merged.reserveCapacity(spans.count)
        for span in spans {
            if let last = merged.last, last.source == span.source && last.end >= span.location {
                let newEnd = max(last.end, span.end)
                merged[merged.count - 1].length = newEnd - last.location
            } else {
                merged.append(span)
            }
        }
        spans = merged
    }
}
