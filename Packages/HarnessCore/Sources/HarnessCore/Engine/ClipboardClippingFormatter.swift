import Foundation

/// 剪贴板摘录结构化格式化器：
/// 当剪贴板包含网页 URL 时，统一写成固定形状的随记（标题、链接、日期、引用原文），
/// 方便在「随记」时间线、搜索与来路里一眼分辨哪些是外部摘录、哪些是自己写的。
public enum ClipboardClippingFormatter {
    public struct Result: Equatable, Sendable {
        public let markdown: String
        public let isStructuredWebClip: Bool

        public init(markdown: String, isStructuredWebClip: Bool) {
            self.markdown = markdown
            self.isStructuredWebClip = isStructuredWebClip
        }
    }

    public static func format(
        text: String?,
        url: String?,
        title: String? = nil,
        date: Date = Date()
    ) -> Result? {
        let trimmedText = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedURL = normalizeHTTPURL(url) ?? extractStandaloneHTTPURL(from: trimmedText)
        let trimmedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if let resolvedURL {
            let displayTitle: String
            if !trimmedTitle.isEmpty {
                displayTitle = trimmedTitle
            } else if let host = URL(string: resolvedURL)?.host, !host.isEmpty {
                displayTitle = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
            } else {
                displayTitle = resolvedURL
            }

            let dateString = formatDate(date)
            var lines: [String] = [
                "### \(displayTitle)",
                "链接：[\(resolvedURL)](\(resolvedURL))",
                "日期：\(dateString)"
            ]

            // 若剪贴板正文并非 URL 本身（也不是和标题完全一致的空泛重复），则作为引用原文附上
            if !trimmedText.isEmpty && trimmedText != resolvedURL && trimmedText != displayTitle {
                let quotedLines: [String] = trimmedText
                    .components(separatedBy: .newlines)
                    .map { line in
                        let cleaned = line.trimmingCharacters(in: .whitespaces)
                        return cleaned.isEmpty ? ">" : "> \(cleaned)"
                    }
                let quotedBody: String = quotedLines.joined(separator: "\n")
                lines.append("")
                lines.append(quotedBody)
            }

            return Result(markdown: lines.joined(separator: "\n"), isStructuredWebClip: true)
        }

        guard !trimmedText.isEmpty else { return nil }
        return Result(markdown: trimmedText, isStructuredWebClip: false)
    }

    private static func normalizeHTTPURL(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let parsed = URL(string: trimmed),
              let scheme = parsed.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              parsed.host != nil else {
            return nil
        }
        return trimmed
    }

    private static func extractStandaloneHTTPURL(from text: String) -> String? {
        guard !text.isEmpty, !text.contains(where: { $0.isWhitespace || $0.isNewline }) else {
            return nil
        }
        return normalizeHTTPURL(text)
    }

    private static func formatDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    /// 从 Safari / WebKit 写入剪贴板的 `com.apple.webarchive`（binary/XML plist）中提取来源 URL 与标题
    public static func extractMetadataFromWebArchive(_ data: Data) -> (url: String?, title: String?) {
        guard let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let mainResource = plist["WebMainResource"] as? [String: Any] else {
            return (nil, nil)
        }
        let rawURL = mainResource["WebResourceURL"] as? String
        let normalizedURL = normalizeHTTPURL(rawURL)

        var extractedTitle: String? = nil
        if let htmlData = mainResource["WebResourceData"] as? Data,
           let html = String(data: htmlData, encoding: .utf8) {
            let htmlMeta = extractMetadataFromHTML(html)
            extractedTitle = htmlMeta.title
        }
        return (normalizedURL, extractedTitle)
    }

    /// 从剪贴板 `public.html` 片段中提取页面来源 URL（SourceURL / og:url / canonical）与标题（og:title / <title>）
    public static func extractMetadataFromHTML(_ html: String) -> (url: String?, title: String?) {
        let trimmed = html.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return (nil, nil) }

        let urlPatterns = [
            #"SourceURL:(https?://[^\s\r\n<>"]+)"#,
            #"<meta[^>]+property=["']og:url["'][^>]+content=["'](https?://[^"']+)["']"#,
            #"<meta[^>]+content=["'](https?://[^"']+)["'][^>]+property=["']og:url["']"#,
            #"<link[^>]+rel=["']canonical["'][^>]+href=["'](https?://[^"']+)["']"#,
            #"<link[^>]+href=["'](https?://[^"']+)["'][^>]+rel=["']canonical["']"#
        ]
        var foundURL: String? = nil
        for pattern in urlPatterns {
            if let match = firstCaptureGroup(pattern: pattern, in: trimmed),
               let valid = normalizeHTTPURL(decodeHTMLEntities(match)) {
                foundURL = valid
                break
            }
        }

        let titlePatterns = [
            #"<meta[^>]+property=["']og:title["'][^>]+content=["']([^"']+)["']"#,
            #"<meta[^>]+content=["']([^"']+)["'][^>]+property=["']og:title["']"#,
            #"<title[^>]*>([^<]+)</title>"#
        ]
        var foundTitle: String? = nil
        for pattern in titlePatterns {
            if let match = firstCaptureGroup(pattern: pattern, in: trimmed) {
                let cleaned = decodeHTMLEntities(match).trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty {
                    foundTitle = cleaned
                    break
                }
            }
        }

        return (foundURL, foundTitle)
    }

    private static func firstCaptureGroup(pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges >= 2 else {
            return nil
        }
        let range = match.range(at: 1)
        guard range.location != NSNotFound else { return nil }
        return ns.substring(with: range)
    }

    /// 解码常见 HTML 命名实体与十进制/十六进制数字字符引用（如 &amp;、&quot;、&#39;、&#x27;）
    static func decodeHTMLEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }

        let namedEntities: [String: String] = [
            "&amp;": "&",
            "&lt;": "<",
            "&gt;": ">",
            "&quot;": "\"",
            "&apos;": "'",
            "&nbsp;": " ",
            "&mdash;": "—",
            "&ndash;": "–",
            "&hellip;": "…",
            "&lsquo;": "‘",
            "&rsquo;": "’",
            "&ldquo;": "“",
            "&rdquo;": "”",
            "&middot;": "·"
        ]

        var result = text
        // 先解数字实体 &#123; / &#x1A;
        if let numericRegex = try? NSRegularExpression(pattern: #"&#(?:x([0-9a-fA-F]+)|(\d+));"#) {
            let ns = result as NSString
            let matches = numericRegex.matches(in: result, range: NSRange(location: 0, length: ns.length))
            if !matches.isEmpty {
                let mutable = NSMutableString(string: result)
                for match in matches.reversed() {
                    var codePoint: UInt32? = nil
                    let hexRange = match.range(at: 1)
                    let decRange = match.range(at: 2)
                    if hexRange.location != NSNotFound {
                        codePoint = UInt32(ns.substring(with: hexRange), radix: 16)
                    } else if decRange.location != NSNotFound {
                        codePoint = UInt32(ns.substring(with: decRange), radix: 10)
                    }
                    if let cp = codePoint, let scalar = UnicodeScalar(cp) {
                        mutable.replaceCharacters(in: match.range, with: String(scalar))
                    }
                }
                result = mutable as String
            }
        }

        // 再解常见命名实体（&amp; 放最后，避免二次解码 &amp;lt;）
        for (entity, replacement) in namedEntities where entity != "&amp;" {
            if result.contains(entity) {
                result = result.replacingOccurrences(of: entity, with: replacement)
            }
        }
        if result.contains("&amp;") {
            result = result.replacingOccurrences(of: "&amp;", with: "&")
        }
        return result
    }
}
