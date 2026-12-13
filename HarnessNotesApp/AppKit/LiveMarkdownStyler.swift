import AppKit
import HarnessCore

/// 原生 AppKit 实时 Markdown 排版与语法高亮引擎（Phase B：Typora 级语法按行隐藏 + 段落专注 + 字体风格）
/// - 支持：H1–H3 标题层级、粗体、斜体、行内代码、围栏代码块、删除线、高亮（==text==）、
///   链接、[[双向引用]]、图片引用标记、引用块、分割线、表格行、待办复选框与 #标签
/// - 当 hideSyntaxOnInactiveLines 开启时，非光标所在行自动隐藏 Markdown 语法符号，光标移入立即显露
/// - 当 focusMode 开启时，柔和淡化非当前段落，聚焦眼下正在书写的一段
/// - 关闭样式渲染期间的 Undo 注册，并严格避让中文 IME 组词态（hasMarkedText）
@MainActor
enum LiveMarkdownStyler {
    /// 正文统一左留白基准：按当前字号动态测量 `### ` 宽度，确保拉大到 22pt+ 时三级标题记号也绝不推动正文横移
    static func bodyLeftIndent(forFontSize fontSize: Double) -> CGFloat {
        let smallMono = NSFont.monospacedSystemFont(ofSize: max(11.0, CGFloat(fontSize) - 3.0), weight: .regular)
        let h3Width = ("### " as NSString).size(withAttributes: [.font: smallMono]).width
        return max(36, ceil(h3Width) + 6)
    }
    private static let baseForegroundColorKey = NSAttributedString.Key("HarnessBaseForegroundColor")
    private static let focusDimFactor: CGFloat = 0.34

    private static let boldRegex = try! NSRegularExpression(pattern: #"\*\*([^\*\n]+?)\*\*"#)
    private static let italicRegex = try! NSRegularExpression(pattern: #"(?<!\*)\*([^\*\n]+?)\*(?!\*)"#)
    private static let strikeRegex = try! NSRegularExpression(pattern: #"~~([^~\n]+?)~~"#)
    private static let highlightRegex = try! NSRegularExpression(pattern: #"==([^=\n]+?)=="#)
    private static let inlineCodeRegex = try! NSRegularExpression(pattern: #"`([^`\n]+?)`"#)
    private static let linkRegex = try! NSRegularExpression(pattern: #"(?<!!)\[([^\]]+)\]\(([^)\s]+)\)"#)
    private static let wikiLinkRegex = try! NSRegularExpression(pattern: #"\[\[([^\[\]\n]+?)\]\]"#)
    private static let imageRegex = try! NSRegularExpression(pattern: #"!\[([^\]]*)\]\(([^)\s]+)\)"#)
    private static let tagRegex = try! NSRegularExpression(pattern: #"(?:^|\s)(#[\p{L}\p{N}_\-/]+)"#)
    private static let taskDoneRegex = try! NSRegularExpression(pattern: #"^(\s*[-*]\s+\[[xX]\])\s+(.*)$"#, options: .anchorsMatchLines)
    private static let taskTodoRegex = try! NSRegularExpression(pattern: #"^(\s*[-*]\s+\[\s\])\s+"#, options: .anchorsMatchLines)
    private static let bulletPrefixRegex = try! NSRegularExpression(pattern: #"^(\s*(?:[-*+]|\d+\.))\s+"#, options: .anchorsMatchLines)
    private static let hrRegex = try! NSRegularExpression(pattern: #"^\s*(?:---+|\*\*\*+|___+)\s*$"#, options: .anchorsMatchLines)

    static func makeBaseFont(family: EditorFontFamily, size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        switch family {
        case .sans:
            return NSFont.systemFont(ofSize: size, weight: weight)
        case .serif:
            let base = NSFont.systemFont(ofSize: size, weight: weight)
            if let desc = base.fontDescriptor.withDesign(.serif),
               let serifFont = NSFont(descriptor: desc, size: size) {
                return serifFont
            }
            return NSFont(name: "Songti SC", size: size) ?? base
        case .mono:
            return NSFont.monospacedSystemFont(ofSize: max(12, size - 0.5), weight: weight)
        }
    }

    static func apply(
        to textView: NSTextView,
        preferences: EditorPreferences = EditorPreferences(),
        activeSelection: NSRange? = nil,
        authorshipSpans: [AuthorshipSpan] = [],
        hideAllSyntax: Bool = false,
        suggestionHighlightRanges: [NSRange] = [],
        focusedSuggestionRange: NSRange? = nil,
        targetRange: NSRange? = nil,
        oldActiveFocusRange: NSRange? = nil
    ) {
        // 关键：中文输入法正在组词时绝不修改 storage attributes，避免打断候选词
        guard !textView.hasMarkedText(),
              let storage = textView.textStorage else { return }

        let fullText = storage.string
        let nsText = fullText as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        let baseFontSize = CGFloat(preferences.fontSize)
        let bodyLeftIndent = Self.bodyLeftIndent(forFontSize: preferences.fontSize)
        let baseFont = makeBaseFont(family: preferences.fontFamily, size: baseFontSize, weight: .regular)
        let baseStyle = NSMutableParagraphStyle()
        baseStyle.lineSpacing = 4.5
        baseStyle.paragraphSpacing = 3.5
        baseStyle.headIndent = bodyLeftIndent
        baseStyle.firstLineHeadIndent = bodyLeftIndent
        guard fullRange.length > 0 else {
            textView.typingAttributes = [
                .font: baseFont,
                .foregroundColor: NSColor.labelColor,
                .paragraphStyle: baseStyle
            ]
            return
        }

        let savedSelection = textView.selectedRanges
        let caret = activeSelection ?? textView.selectedRange()
        let safeCaretLoc = min(max(0, caret.location), nsText.length)
        let safeCaretLen = min(max(0, caret.length), nsText.length - safeCaretLoc)
        let safeCaretRange = NSRange(location: safeCaretLoc, length: safeCaretLen)

        let scopeRange: NSRange = {
            guard let target = targetRange else { return fullRange }
            let clamped = clampRange(target, limit: nsText.length)
            guard clamped.length > 0 else { return fullRange }
            return nsText.lineRange(for: clamped)
        }()
        let isIncremental = scopeRange != fullRange

        let activeLineRange = nsText.lineRange(for: safeCaretRange)
        let activeFocusRange = Self.activeFocusRange(in: nsText, for: safeCaretRange, scope: preferences.focusScope)

        // 禁用 Undo 记录，避免样式刷新污染 ⌘Z 历史栈
        textView.undoManager?.disableUndoRegistration()
        defer { textView.undoManager?.enableUndoRegistration() }

        let boldFont = makeBaseFont(family: preferences.fontFamily, size: baseFontSize, weight: .semibold)
        let italicFont = NSFontManager.shared.convert(baseFont, toHaveTrait: .italicFontMask)
        let monoFont = NSFont.monospacedSystemFont(ofSize: max(11.5, baseFontSize - 2.0), weight: .regular)
        let smallMonoFont = NSFont.monospacedSystemFont(ofSize: max(11.0, baseFontSize - 3.0), weight: .regular)
        let hiddenSyntaxFont = NSFont.systemFont(ofSize: 1.0)

        let syntaxMuted = NSColor.tertiaryLabelColor
        let codeBg = NSColor.labelColor.withAlphaComponent(0.065)
        let highlightBg = NSColor.systemYellow.withAlphaComponent(0.28)
        let wikiBg = NSColor.controlAccentColor.withAlphaComponent(0.10)
        let tableBg = NSColor.labelColor.withAlphaComponent(0.032)

        let hideInactive = hideAllSyntax || preferences.hideSyntaxOnInactiveLines

        func isRangeOnActiveLine(_ range: NSRange) -> Bool {
            if hideAllSyntax { return false }
            if NSIntersectionRange(range, activeLineRange).length > 0 { return true }
            if activeLineRange.length == 0 && range.location == activeLineRange.location { return true }
            // 光标紧贴行尾换行符之前时仍视为该行激活
            return safeCaretLoc >= range.location && safeCaretLoc <= NSMaxRange(range)
        }

        /// 编辑态下，行内短分隔符（`、**、*、~~、==、[[、]]、[、]）收起时保持原字号只变透明，防止光标进入时文字横移；
        /// 阅读模式（hideAllSyntax）下不会再显露符号，以及长链接 `(url)` 尾巴，则一并折叠宽度消除句中空档。
        func styleSyntaxRange(_ r: NSRange, collapseIfInactive: Bool, collapseWidth: Bool = false) {
            guard r.length > 0, NSMaxRange(r) <= nsText.length else { return }
            if hideInactive && collapseIfInactive && !isRangeOnActiveLine(r) {
                var attrs: [NSAttributedString.Key: Any] = [
                    .foregroundColor: NSColor.clear,
                    .backgroundColor: NSColor.clear
                ]
                if collapseWidth || hideAllSyntax {
                    attrs[.font] = hiddenSyntaxFont
                }
                storage.addAttributes(attrs, range: r)
            } else {
                storage.addAttribute(.foregroundColor, value: syntaxMuted, range: r)
            }
        }

        storage.beginEditing()
        storage.setAttributes([
            .font: baseFont,
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: baseStyle
        ], range: scopeRange)

        // 1. 逐行块级样式：标题、引用、围栏代码块、表格
        var inCodeBlock = false
        var currentCodeLanguage = ""
        var inCodeBlockComment = false
        var activeLineInCodeBlock = false
        var activeLineIsQuote = false
        var activeLineIsHeading = false
        var protectedCodeRanges: [NSRange] = []
        var cursor = scopeRange.location
        let scopeEnd = NSMaxRange(scopeRange)

        let quoteStyle = NSMutableParagraphStyle()
        quoteStyle.lineSpacing = 4.5
        quoteStyle.paragraphSpacing = 3.5
        quoteStyle.headIndent = bodyLeftIndent + 16
        quoteStyle.firstLineHeadIndent = bodyLeftIndent + 16

        let codeStyle = NSMutableParagraphStyle()
        codeStyle.lineSpacing = 3.0
        codeStyle.paragraphSpacing = 0
        codeStyle.headIndent = bodyLeftIndent + 10
        codeStyle.firstLineHeadIndent = bodyLeftIndent + 10

        let codeFenceStyle = NSMutableParagraphStyle()
        codeFenceStyle.lineSpacing = 2.0
        codeFenceStyle.paragraphSpacing = 0
        codeFenceStyle.headIndent = bodyLeftIndent
        codeFenceStyle.firstLineHeadIndent = bodyLeftIndent

        while cursor < scopeEnd {
            let lineRange = nsText.lineRange(for: NSRange(location: cursor, length: 0))
            let line = nsText.substring(with: lineRange)
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            let lineActive = isRangeOnActiveLine(lineRange)

            if trimmed.hasPrefix("```") {
                inCodeBlock.toggle()
                inCodeBlockComment = false
                if inCodeBlock {
                    currentCodeLanguage = String(trimmed.dropFirst(3))
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .split(whereSeparator: { $0.isWhitespace })
                        .first
                        .map { String($0).lowercased() } ?? ""
                } else {
                    currentCodeLanguage = ""
                }
                protectedCodeRanges.append(lineRange)
                storage.addAttributes([
                    .font: smallMonoFont,
                    .foregroundColor: syntaxMuted,
                    .paragraphStyle: codeFenceStyle
                ], range: lineRange)
            } else if inCodeBlock {
                protectedCodeRanges.append(lineRange)
                if lineActive { activeLineInCodeBlock = true }
                storage.addAttributes([
                    .font: monoFont,
                    .foregroundColor: NSColor.labelColor.withAlphaComponent(0.88),
                    .backgroundColor: codeBg,
                    .paragraphStyle: codeStyle
                ], range: lineRange)
                applyCodeLineSyntaxHighlight(
                    storage: storage,
                    fullText: fullText,
                    nsText: nsText,
                    lineRange: lineRange,
                    language: currentCodeLanguage,
                    inBlockComment: &inCodeBlockComment
                )
            } else if trimmed.hasPrefix("# ") {
                if lineActive { activeLineIsHeading = true }
                applyHeading(
                    storage: storage,
                    nsText: nsText,
                    lineRange: lineRange,
                    hashCount: 1,
                    family: preferences.fontFamily,
                    fontSize: baseFontSize + 8,
                    weight: .bold,
                    hidePrefix: hideInactive && !lineActive,
                    hiddenFont: hiddenSyntaxFont,
                    markerFont: smallMonoFont,
                    bodyLeftIndent: bodyLeftIndent
                )
            } else if trimmed.hasPrefix("## ") {
                if lineActive { activeLineIsHeading = true }
                applyHeading(
                    storage: storage,
                    nsText: nsText,
                    lineRange: lineRange,
                    hashCount: 2,
                    family: preferences.fontFamily,
                    fontSize: baseFontSize + 4.5,
                    weight: .semibold,
                    hidePrefix: hideInactive && !lineActive,
                    hiddenFont: hiddenSyntaxFont,
                    markerFont: smallMonoFont,
                    bodyLeftIndent: bodyLeftIndent
                )
            } else if trimmed.hasPrefix("### ") {
                if lineActive { activeLineIsHeading = true }
                applyHeading(
                    storage: storage,
                    nsText: nsText,
                    lineRange: lineRange,
                    hashCount: 3,
                    family: preferences.fontFamily,
                    fontSize: baseFontSize + 2,
                    weight: .semibold,
                    hidePrefix: hideInactive && !lineActive,
                    hiddenFont: hiddenSyntaxFont,
                    markerFont: smallMonoFont,
                    bodyLeftIndent: bodyLeftIndent
                )
            } else if trimmed.hasPrefix("> ") || trimmed == ">" {
                if lineActive { activeLineIsQuote = true }
                let gtRange = nsText.range(of: ">", options: [], range: lineRange)
                let showQuotePrefix = !(hideInactive && !lineActive)
                let appliedQuoteStyle: NSMutableParagraphStyle
                if showQuotePrefix && gtRange.location != NSNotFound {
                    let afterGT = NSMaxRange(gtRange)
                    let hasTrailingSpace = afterGT < NSMaxRange(lineRange) && nsText.character(at: afterGT) == 0x20
                    let prefixStr = hasTrailingSpace ? "> " : ">"
                    let markerWidth = (prefixStr as NSString).size(withAttributes: [.font: smallMonoFont]).width
                    let hangingQuote = NSMutableParagraphStyle()
                    hangingQuote.lineSpacing = 4.5
                    hangingQuote.paragraphSpacing = 3.5
                    hangingQuote.headIndent = bodyLeftIndent + 16
                    hangingQuote.firstLineHeadIndent = max(0, bodyLeftIndent + 16 - markerWidth)
                    appliedQuoteStyle = hangingQuote
                } else {
                    appliedQuoteStyle = quoteStyle
                }
                storage.addAttributes([
                    .foregroundColor: NSColor.secondaryLabelColor,
                    .paragraphStyle: appliedQuoteStyle
                ], range: lineRange)
                if gtRange.location != NSNotFound {
                    let afterGT = NSMaxRange(gtRange)
                    let hasTrailingSpace = afterGT < NSMaxRange(lineRange) && nsText.character(at: afterGT) == 0x20
                    let prefixRange = NSRange(location: gtRange.location, length: hasTrailingSpace ? 2 : 1)
                    if showQuotePrefix {
                        storage.addAttributes([
                            .font: smallMonoFont,
                            .foregroundColor: syntaxMuted
                        ], range: prefixRange)
                    } else {
                        styleSyntaxRange(prefixRange, collapseIfInactive: true, collapseWidth: true)
                    }
                }
            } else if trimmed.hasPrefix("|") && trimmed.hasSuffix("|") && trimmed.count >= 3 {
                let tableStyle = NSMutableParagraphStyle()
                tableStyle.lineSpacing = 5
                tableStyle.paragraphSpacing = 3
                tableStyle.headIndent = bodyLeftIndent
                tableStyle.firstLineHeadIndent = bodyLeftIndent
                storage.addAttributes([
                    .font: smallMonoFont,
                    .backgroundColor: tableBg,
                    .paragraphStyle: tableStyle
                ], range: lineRange)
            }

            cursor = NSMaxRange(lineRange)
        }

        func isInsideProtectedCode(_ range: NSRange) -> Bool {
            for r in protectedCodeRanges where NSIntersectionRange(r, range).length > 0 {
                return true
            }
            return false
        }

        // 2. 分割线淡化（跳过围栏代码块；横线由 HarnessTextView.drawBackground 绘制）
        for match in hrRegex.matches(in: fullText, range: scopeRange) where !isInsideProtectedCode(match.range) {
            if hideInactive && !isRangeOnActiveLine(match.range) {
                storage.addAttributes([
                    .foregroundColor: NSColor.clear,
                    .font: smallMonoFont
                ], range: match.range)
            } else {
                storage.addAttributes([
                    .foregroundColor: NSColor.tertiaryLabelColor.withAlphaComponent(0.35),
                    .font: smallMonoFont
                ], range: match.range)
            }
        }

        // 3. 列表前缀柔和淡化（跳过围栏代码块）
        for match in bulletPrefixRegex.matches(in: fullText, range: scopeRange) where !isInsideProtectedCode(match.range) {
            storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: match.range(at: 1))
        }

        // 4. 优先匹配行内代码并加入保护区，避免内部星号/井号被二次误伤
        for match in inlineCodeRegex.matches(in: fullText, range: scopeRange) where !isInsideProtectedCode(match.range) {
            protectedCodeRanges.append(match.range)
            let inner = match.range(at: 1)
            storage.addAttributes([
                .font: monoFont,
                .backgroundColor: codeBg
            ], range: inner)
            styleDelimiters(fullMatch: match.range, inner: inner, collapseIfInactive: true) { r, c in
                styleSyntaxRange(r, collapseIfInactive: c)
            }
        }

        // 5. 其余行内样式：粗体、斜体、删除线、高亮、链接、[[双向引用]]、图片、#标签、待办任务（全部避让代码块与行内代码）
        for match in boldRegex.matches(in: fullText, range: scopeRange) where !isInsideProtectedCode(match.range) {
            let inner = match.range(at: 1)
            storage.addAttribute(.font, value: boldFont, range: inner)
            styleDelimiters(fullMatch: match.range, inner: inner, collapseIfInactive: true) { r, c in
                styleSyntaxRange(r, collapseIfInactive: c)
            }
        }

        for match in italicRegex.matches(in: fullText, range: scopeRange) where !isInsideProtectedCode(match.range) {
            let inner = match.range(at: 1)
            storage.addAttribute(.font, value: italicFont, range: inner)
            styleDelimiters(fullMatch: match.range, inner: inner, collapseIfInactive: true) { r, c in
                styleSyntaxRange(r, collapseIfInactive: c)
            }
        }

        for match in strikeRegex.matches(in: fullText, range: scopeRange) where !isInsideProtectedCode(match.range) {
            let inner = match.range(at: 1)
            storage.addAttributes([
                .foregroundColor: NSColor.secondaryLabelColor,
                .strikethroughStyle: NSUnderlineStyle.single.rawValue
            ], range: inner)
            styleDelimiters(fullMatch: match.range, inner: inner, collapseIfInactive: true) { r, c in
                styleSyntaxRange(r, collapseIfInactive: c)
            }
        }

        for match in highlightRegex.matches(in: fullText, range: scopeRange) where !isInsideProtectedCode(match.range) {
            let inner = match.range(at: 1)
            storage.addAttribute(.backgroundColor, value: highlightBg, range: inner)
            styleDelimiters(fullMatch: match.range, inner: inner, collapseIfInactive: true) { r, c in
                styleSyntaxRange(r, collapseIfInactive: c)
            }
        }

        for match in linkRegex.matches(in: fullText, range: scopeRange) where !isInsideProtectedCode(match.range) {
            let labelRange = match.range(at: 1)
            let openBracket = NSRange(location: match.range.location, length: 1)
            let closeBracket = NSRange(location: NSMaxRange(labelRange), length: 1)
            let urlParenStart = NSMaxRange(closeBracket)
            let urlParenRange = NSRange(location: urlParenStart, length: max(0, NSMaxRange(match.range) - urlParenStart))
            storage.addAttributes([
                .foregroundColor: NSColor.controlAccentColor,
                .underlineStyle: NSUnderlineStyle.single.rawValue
            ], range: labelRange)
            // [ 和 ] 收起时保留原字号只变透明，光标进来不推字；长 (url) 仍折叠避免句中留出大片空白
            styleSyntaxRange(openBracket, collapseIfInactive: true, collapseWidth: false)
            styleSyntaxRange(closeBracket, collapseIfInactive: true, collapseWidth: false)
            if urlParenRange.length > 0 {
                if hideInactive && !isRangeOnActiveLine(match.range) {
                    styleSyntaxRange(urlParenRange, collapseIfInactive: true, collapseWidth: true)
                } else {
                    storage.addAttributes([
                        .foregroundColor: syntaxMuted,
                        .font: smallMonoFont
                    ], range: urlParenRange)
                }
            }
        }

        for match in wikiLinkRegex.matches(in: fullText, range: scopeRange) where !isInsideProtectedCode(match.range) {
            let inner = match.range(at: 1)
            storage.addAttributes([
                .foregroundColor: NSColor.controlAccentColor,
                .backgroundColor: wikiBg
            ], range: inner)
            styleDelimiters(fullMatch: match.range, inner: inner, collapseIfInactive: true) { r, c in
                styleSyntaxRange(r, collapseIfInactive: c)
            }
        }

        for match in imageRegex.matches(in: fullText, range: scopeRange) where !isInsideProtectedCode(match.range) {
            storage.addAttributes([
                .font: smallMonoFont,
                .foregroundColor: NSColor.secondaryLabelColor,
                .backgroundColor: NSColor.controlAccentColor.withAlphaComponent(0.08)
            ], range: match.range)
        }

        for match in tagRegex.matches(in: fullText, range: scopeRange) where !isInsideProtectedCode(match.range) {
            storage.addAttribute(.foregroundColor, value: NSColor.controlAccentColor, range: match.range(at: 1))
        }

        for match in taskTodoRegex.matches(in: fullText, range: scopeRange) where !isInsideProtectedCode(match.range) {
            storage.addAttributes([
                .foregroundColor: NSColor.controlAccentColor,
                .font: monoFont
            ], range: match.range(at: 1))
        }

        for match in taskDoneRegex.matches(in: fullText, range: scopeRange) where !isInsideProtectedCode(match.range) {
            storage.addAttributes([
                .foregroundColor: NSColor.systemGreen.withAlphaComponent(0.85),
                .font: monoFont
            ], range: match.range(at: 1))
            storage.addAttributes([
                .foregroundColor: NSColor.tertiaryLabelColor,
                .strikethroughStyle: NSUnderlineStyle.single.rawValue
            ], range: match.range(at: 2))
        }

        // 5.5 iA Writer 风格作者归属标注（极克制微光下划线，仅会话内生效，绝不污染 Markdown 源码）
        if preferences.showAuthorshipHighlights && !authorshipSpans.isEmpty {
            applyAuthorshipHighlights(storage: storage, scopeRange: scopeRange, spans: authorshipSpans)
        }

        // 5.6 待审修改建议原文高亮（Google Docs 风格：建议贴在原文旁，正文里仅用轻底色标出对应段落）
        if !suggestionHighlightRanges.isEmpty {
            applySuggestionHighlights(
                storage: storage,
                scopeRange: scopeRange,
                ranges: suggestionHighlightRanges,
                focusedRange: focusedSuggestionRange
            )
        }

        // 6. 专注模式（段落 / 句子）：记录基础前景色并淡化非当前范围，供后续光标移动时增量更新
        if preferences.focusScope != .off && !hideAllSyntax {
            snapshotBaseForegroundColors(storage: storage, fullRange: scopeRange)
            dimOutsideActiveFocus(storage: storage, scopeRange: scopeRange, activeRange: activeFocusRange)
            if isIncremental, let oldFocus = oldActiveFocusRange {
                let clampedOld = clampRange(oldFocus, limit: nsText.length)
                if clampedOld.length > 0 && clampedOld != activeFocusRange {
                    applyFocusAlpha(storage: storage, range: clampedOld, dimmed: true)
                }
                if activeFocusRange.length > 0 {
                    applyFocusAlpha(storage: storage, range: activeFocusRange, dimmed: false)
                }
            }
        }

        storage.endEditing()
        textView.selectedRanges = savedSelection

        // 按光标所在行类型精准同步 typingAttributes，消除代码块/引用行打字闪烁与标题换行粗体残留
        let caretIsInScope = NSLocationInRange(safeCaretLoc, scopeRange)
            || (safeCaretLoc == fullRange.length && NSMaxRange(scopeRange) == fullRange.length)
        guard caretIsInScope else { return }
        if activeLineInCodeBlock {
            textView.typingAttributes = [
                .font: monoFont,
                .foregroundColor: NSColor.labelColor.withAlphaComponent(0.88),
                .backgroundColor: codeBg,
                .paragraphStyle: codeStyle
            ]
        } else if activeLineIsQuote {
            textView.typingAttributes = [
                .font: baseFont,
                .foregroundColor: NSColor.secondaryLabelColor,
                .paragraphStyle: quoteStyle
            ]
        } else if !activeLineIsHeading {
            textView.typingAttributes = [
                .font: baseFont,
                .foregroundColor: NSColor.labelColor,
                .paragraphStyle: baseStyle
            ]
        }
    }

    private static func applyHeading(
        storage: NSTextStorage,
        nsText: NSString,
        lineRange: NSRange,
        hashCount: Int,
        family: EditorFontFamily,
        fontSize: CGFloat,
        weight: NSFont.Weight,
        hidePrefix: Bool,
        hiddenFont: NSFont,
        markerFont: NSFont,
        bodyLeftIndent: CGFloat
    ) {
        let headingFont = makeBaseFont(family: family, size: fontSize, weight: weight)
        let marker = String(repeating: "#", count: hashCount) + " "
        let markerWidth = (marker as NSString).size(withAttributes: [.font: markerFont]).width

        let style = NSMutableParagraphStyle()
        style.lineSpacing = 4
        style.paragraphSpacingBefore = hashCount == 1 ? 2 : 6
        style.paragraphSpacing = 4
        style.headIndent = bodyLeftIndent
        style.firstLineHeadIndent = hidePrefix ? bodyLeftIndent : max(0, bodyLeftIndent - markerWidth)

        storage.addAttributes([
            .font: headingFont,
            .paragraphStyle: style
        ], range: lineRange)

        let markerRange = nsText.range(of: marker, options: [], range: lineRange)
        let prefixRange = markerRange.location != NSNotFound
            ? markerRange
            : NSRange(location: lineRange.location, length: min(hashCount + 1, lineRange.length))
        if hidePrefix {
            storage.addAttributes([
                .font: hiddenFont,
                .foregroundColor: NSColor.clear
            ], range: prefixRange)
        } else {
            storage.addAttributes([
                .font: markerFont,
                .foregroundColor: NSColor.tertiaryLabelColor
            ], range: prefixRange)
        }
    }

    private static func styleDelimiters(
        fullMatch: NSRange,
        inner: NSRange,
        collapseIfInactive: Bool,
        styleFn: (NSRange, Bool) -> Void
    ) {
        let leftLen = inner.location - fullMatch.location
        if leftLen > 0 {
            styleFn(NSRange(location: fullMatch.location, length: leftLen), collapseIfInactive)
        }
        let rightStart = NSMaxRange(inner)
        let rightLen = NSMaxRange(fullMatch) - rightStart
        if rightLen > 0 {
            styleFn(NSRange(location: rightStart, length: rightLen), collapseIfInactive)
        }
    }

    private static func applyAuthorshipHighlights(
        storage: NSTextStorage,
        scopeRange: NSRange,
        spans: [AuthorshipSpan]
    ) {
        let aiUnderline = NSColor.systemPurple.withAlphaComponent(0.38)
        let aiTint = NSColor.systemPurple.withAlphaComponent(0.05)
        let pastedUnderline = NSColor.systemTeal.withAlphaComponent(0.36)
        let pastedTint = NSColor.systemTeal.withAlphaComponent(0.045)
        let scopeEnd = NSMaxRange(scopeRange)

        for span in spans {
            guard span.source != .human else { continue }
            let start = max(scopeRange.location, min(span.location, scopeEnd))
            let end = max(start, min(span.end, scopeEnd))
            guard end > start else { continue }
            let range = NSRange(location: start, length: end - start)
            let underlineColor = (span.source == .ai) ? aiUnderline : pastedUnderline
            let tintColor = (span.source == .ai) ? aiTint : pastedTint

            storage.enumerateAttribute(.foregroundColor, in: range) { value, subRange, _ in
                // 跳过已隐藏的透明语法符号，避免出现 1px 孤立下划线
                if let color = value as? NSColor, (color == .clear || color.alphaComponent < 0.01) {
                    return
                }
                storage.addAttributes([
                    .underlineStyle: NSUnderlineStyle.single.rawValue,
                    .underlineColor: underlineColor
                ], range: subRange)
                if storage.attribute(.backgroundColor, at: subRange.location, effectiveRange: nil) == nil {
                    storage.addAttribute(.backgroundColor, value: tintColor, range: subRange)
                }
            }
        }
    }

    private static func applySuggestionHighlights(
        storage: NSTextStorage,
        scopeRange: NSRange,
        ranges: [NSRange],
        focusedRange: NSRange?
    ) {
        let normalBg = NSColor.systemOrange.withAlphaComponent(0.11)
        let focusedBg = NSColor.systemOrange.withAlphaComponent(0.22)
        let focusedUnderline = NSColor.systemOrange.withAlphaComponent(0.55)
        let scopeEnd = NSMaxRange(scopeRange)

        for raw in ranges {
            let start = max(scopeRange.location, min(raw.location, scopeEnd))
            let end = max(start, min(NSMaxRange(raw), scopeEnd))
            guard end > start else { continue }
            let clamped = NSRange(location: start, length: end - start)
            let isFocused = (focusedRange == raw)
            storage.addAttribute(.backgroundColor, value: isFocused ? focusedBg : normalBg, range: clamped)
            if isFocused {
                storage.addAttributes([
                    .underlineStyle: NSUnderlineStyle.single.rawValue,
                    .underlineColor: focusedUnderline
                ], range: clamped)
            }
        }
    }

    /// 计算专注模式下当前激活的范围（段落或句子）
    static func activeFocusRange(
        in nsText: NSString,
        for selection: NSRange,
        scope: EditorFocusScope
    ) -> NSRange {
        guard nsText.length > 0 else { return NSRange(location: 0, length: 0) }
        let safeLoc = min(max(0, selection.location), nsText.length)
        let safeLen = min(max(0, selection.length), nsText.length - safeLoc)
        let safeSel = NSRange(location: safeLoc, length: safeLen)
        let paraRange = nsText.paragraphRange(for: safeSel)
        guard scope == .sentence else { return paraRange }
        return sentenceRange(in: nsText, within: paraRange, caretLocation: safeLoc)
    }

    private static func sentenceRange(in nsText: NSString, within paraRange: NSRange, caretLocation: Int) -> NSRange {
        guard paraRange.length > 0 else { return paraRange }
        let paraStart = paraRange.location
        let paraEnd = NSMaxRange(paraRange)
        let clampedCaret = min(max(paraStart, caretLocation), paraEnd)

        func isSentenceTerminator(at index: Int) -> Bool {
            guard index >= paraStart, index < paraEnd else { return false }
            let ch = nsText.character(at: index)
            // 中文句末：。！？； 英文：! ?
            if ch == 0x3002 || ch == 0xFF01 || ch == 0xFF1F || ch == 0x0021 || ch == 0x003F {
                return true
            }
            // 英文句号：后面是空白、换行或段尾才算句末（避免 3.14 或 example.com 截断）
            if ch == 0x002E {
                let next = index + 1
                if next >= paraEnd { return true }
                let nextCh = nsText.character(at: next)
                return nextCh == 0x20 || nextCh == 0x09 || nextCh == 0x0A || nextCh == 0x0D || nextCh == 0x22 || nextCh == 0x27 || nextCh == 0x29
            }
            return false
        }

        // 向左找到前一个句末标点之后作为句首
        var start = paraStart
        if clampedCaret > paraStart {
            var idx = clampedCaret - 1
            while idx >= paraStart {
                if isSentenceTerminator(at: idx) {
                    var candidate = idx + 1
                    while candidate < clampedCaret && nsText.character(at: candidate) == 0x20 {
                        candidate += 1
                    }
                    start = candidate
                    break
                }
                if idx == paraStart { break }
                idx -= 1
            }
        }

        // 向右找到当前句末标点（含紧随的右引号/括号）作为句尾
        var end = paraEnd
        var idx = max(start, clampedCaret)
        while idx < paraEnd {
            if isSentenceTerminator(at: idx) {
                var candidate = idx + 1
                while candidate < paraEnd {
                    let c = nsText.character(at: candidate)
                    if c == 0x300D || c == 0x201D || c == 0x0022 || c == 0xFF09 || c == 0x0029 {
                        candidate += 1
                    } else {
                        break
                    }
                }
                end = candidate
                break
            }
            idx += 1
        }

        return NSRange(location: start, length: max(0, end - start))
    }

    /// 增量更新专注淡化：只改旧活跃范围（调暗）与新活跃范围（恢复），不重跑全篇语法解析
    static func updateFocusDimmingIncrementally(
        in textView: NSTextView,
        oldActiveRange: NSRange,
        newActiveRange: NSRange
    ) {
        guard !textView.hasMarkedText(),
              let storage = textView.textStorage else { return }
        let totalLength = storage.length
        guard totalLength > 0 else { return }

        let clampedOld = clampRange(oldActiveRange, limit: totalLength)
        let clampedNew = clampRange(newActiveRange, limit: totalLength)
        guard clampedOld != clampedNew else { return }

        textView.undoManager?.disableUndoRegistration()
        defer { textView.undoManager?.enableUndoRegistration() }

        storage.beginEditing()
        if clampedOld.length > 0 {
            applyFocusAlpha(storage: storage, range: clampedOld, dimmed: true)
        }
        if clampedNew.length > 0 {
            applyFocusAlpha(storage: storage, range: clampedNew, dimmed: false)
        }
        storage.endEditing()
    }

    private static func clampRange(_ r: NSRange, limit: Int) -> NSRange {
        guard r.location != NSNotFound, limit > 0 else { return NSRange(location: 0, length: 0) }
        let start = min(max(0, r.location), limit)
        let end = min(max(start, NSMaxRange(r)), limit)
        return NSRange(location: start, length: end - start)
    }

    private static func snapshotBaseForegroundColors(storage: NSTextStorage, fullRange: NSRange) {
        storage.enumerateAttribute(.foregroundColor, in: fullRange) { value, subRange, _ in
            guard let color = value as? NSColor else { return }
            if color == .clear || color.alphaComponent < 0.01 { return }
            storage.addAttribute(baseForegroundColorKey, value: color, range: subRange)
        }
    }

    private static func dimOutsideActiveFocus(
        storage: NSTextStorage,
        scopeRange: NSRange,
        activeRange: NSRange
    ) {
        let scopeStart = scopeRange.location
        let scopeEnd = NSMaxRange(scopeRange)
        let clampedActiveStart = min(max(scopeStart, activeRange.location), scopeEnd)
        let clampedActiveEnd = min(max(clampedActiveStart, NSMaxRange(activeRange)), scopeEnd)

        if clampedActiveStart > scopeStart {
            applyFocusAlpha(storage: storage, range: NSRange(location: scopeStart, length: clampedActiveStart - scopeStart), dimmed: true)
        }
        if clampedActiveEnd < scopeEnd {
            applyFocusAlpha(storage: storage, range: NSRange(location: clampedActiveEnd, length: scopeEnd - clampedActiveEnd), dimmed: true)
        }
    }

    private static func applyFocusAlpha(storage: NSTextStorage, range: NSRange, dimmed: Bool) {
        storage.enumerateAttribute(baseForegroundColorKey, in: range) { value, subRange, _ in
            guard let baseColor = value as? NSColor else { return }
            if baseColor == .clear || baseColor.alphaComponent < 0.01 { return }
            let target = dimmed
                ? baseColor.withAlphaComponent(baseColor.alphaComponent * focusDimFactor)
                : baseColor
            storage.addAttribute(.foregroundColor, value: target, range: subRange)
        }
    }

    // MARK: - 围栏代码块轻量三类着色（关键字 / 字符串 / 注释）

    private static let codeStringRegex = try! NSRegularExpression(
        pattern: #""(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'|`(?:\\.|[^`\\\n])*`"#
    )
    private static let slashCommentRegex = try! NSRegularExpression(pattern: #"//[^\n]*"#)
    private static let blockCommentInlineRegex = try! NSRegularExpression(pattern: #"/\*[^*\n]*(?:\*(?!/)[^*\n]*)*\*/"#)
    private static let hashCommentRegex = try! NSRegularExpression(pattern: #"(?:^|\s)#[^\n]*"#)
    private static let dashCommentRegex = try! NSRegularExpression(pattern: #"--[^\n]*"#)

    private static let swiftKeywordsRegex = makeKeywordRegex([
        "import", "func", "let", "var", "struct", "class", "enum", "actor", "protocol", "extension",
        "if", "else", "guard", "switch", "case", "default", "for", "while", "in", "return", "break",
        "continue", "throw", "throws", "try", "catch", "async", "await", "public", "private", "internal",
        "static", "final", "override", "init", "deinit", "self", "Self", "nil", "true", "false", "where", "some", "any"
    ])
    private static let pythonKeywordsRegex = makeKeywordRegex([
        "def", "class", "import", "from", "as", "return", "if", "elif", "else", "for", "while", "in",
        "not", "and", "or", "is", "None", "True", "False", "try", "except", "finally", "with", "yield",
        "lambda", "async", "await", "pass", "break", "continue", "raise"
    ])
    private static let jsKeywordsRegex = makeKeywordRegex([
        "const", "let", "var", "function", "return", "if", "else", "for", "while", "switch", "case",
        "default", "break", "continue", "class", "extends", "new", "this", "import", "export", "from",
        "async", "await", "try", "catch", "finally", "throw", "typeof", "interface", "type", "enum",
        "true", "false", "null", "undefined"
    ])
    private static let cLikeKeywordsRegex = makeKeywordRegex([
        "func", "fn", "pub", "struct", "enum", "impl", "trait", "class", "interface", "package", "import",
        "const", "let", "var", "mut", "static", "void", "int", "bool", "string", "if", "else", "for",
        "while", "switch", "match", "case", "return", "break", "continue", "defer", "go", "true", "false", "nil", "null"
    ])
    private static let shellKeywordsRegex = makeKeywordRegex([
        "if", "then", "else", "elif", "fi", "for", "in", "do", "done", "while", "case", "esac",
        "function", "export", "local", "return", "echo", "exit", "set", "cd", "grep", "awk", "sed"
    ])
    private static let sqlKeywordsRegex = makeKeywordRegex([
        "select", "from", "where", "join", "left", "right", "inner", "on", "group", "by", "order",
        "limit", "insert", "into", "values", "update", "set", "delete", "create", "table", "index",
        "and", "or", "not", "null", "as", "distinct", "having", "union", "case", "when", "then", "else", "end"
    ], caseInsensitive: true)
    private static let jsonKeywordsRegex = makeKeywordRegex(["true", "false", "null"])
    private static let yamlKeywordsRegex = makeKeywordRegex(["true", "false", "null", "yes", "no"])
    private static let rubyKeywordsRegex = makeKeywordRegex([
        "def", "end", "class", "module", "if", "elsif", "else", "unless", "case", "when",
        "while", "until", "for", "in", "do", "return", "yield", "begin", "rescue", "ensure",
        "require", "include", "true", "false", "nil", "self"
    ])

    private static func makeKeywordRegex(_ words: [String], caseInsensitive: Bool = false) -> NSRegularExpression {
        let pattern = "\\b(?:" + words.joined(separator: "|") + ")\\b"
        return try! NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : [])
    }

    private static func applyCodeLineSyntaxHighlight(
        storage: NSTextStorage,
        fullText: String,
        nsText: NSString,
        lineRange: NSRange,
        language: String,
        inBlockComment: inout Bool
    ) {
        guard lineRange.length > 0 else { return }
        if language == "text" || language == "txt" || language == "plain" || language == "markdown" || language == "md" {
            return
        }

        let keywordColor = NSColor.systemPurple
        let stringColor = NSColor.systemGreen
        let commentColor = NSColor.secondaryLabelColor

        let usesHashComment: Bool = {
            switch language {
            case "py", "python", "sh", "bash", "zsh", "shell", "yaml", "yml", "toml", "ruby", "rb":
                return true
            default:
                return false
            }
        }()
        let usesDashComment = (language == "sql" || language == "sqlite" || language == "lua")
        let isPlainCSS = (language == "css")
        let usesSlashComment: Bool = {
            switch language {
            case "swift", "js", "javascript", "ts", "typescript", "jsx", "tsx",
                 "c", "cpp", "c++", "cc", "h", "hpp", "objc", "objective-c",
                 "go", "golang", "rust", "rs", "java", "kotlin", "kt", "cs", "csharp",
                 "php", "dart", "jsonc", "scss", "less":
                return true
            default:
                return false
            }
        }()
        let supportsSlashBlockComment = usesSlashComment || usesDashComment || isPlainCSS

        // 0. 处理跨行 /* ... */ 块注释续行
        var activeRange = lineRange
        if supportsSlashBlockComment && inBlockComment {
            let closeRange = nsText.range(of: "*/", options: [], range: lineRange)
            if closeRange.location == NSNotFound {
                storage.addAttribute(.foregroundColor, value: commentColor, range: lineRange)
                return
            } else {
                let commentEnd = NSMaxRange(closeRange)
                let prefixComment = NSRange(location: lineRange.location, length: commentEnd - lineRange.location)
                storage.addAttribute(.foregroundColor, value: commentColor, range: prefixComment)
                inBlockComment = false
                let remainingLen = NSMaxRange(lineRange) - commentEnd
                if remainingLen <= 0 { return }
                activeRange = NSRange(location: commentEnd, length: remainingLen)
            }
        }

        // 1. 关键字（未标语言不强套 C 系关键字，避免误染日志或纯文本）
        let kwRegex: NSRegularExpression?
        switch language {
        case "swift":
            kwRegex = swiftKeywordsRegex
        case "py", "python":
            kwRegex = pythonKeywordsRegex
        case "js", "javascript", "ts", "typescript", "jsx", "tsx":
            kwRegex = jsKeywordsRegex
        case "sh", "bash", "zsh", "shell":
            kwRegex = shellKeywordsRegex
        case "sql", "sqlite":
            kwRegex = sqlKeywordsRegex
        case "json", "jsonc":
            kwRegex = jsonKeywordsRegex
        case "yaml", "yml", "toml":
            kwRegex = yamlKeywordsRegex
        case "ruby", "rb":
            kwRegex = rubyKeywordsRegex
        case "c", "cpp", "c++", "cc", "h", "hpp", "objc", "objective-c", "go", "golang", "rust", "rs", "java", "kotlin", "kt", "cs", "csharp", "php", "dart":
            kwRegex = cLikeKeywordsRegex
        default:
            kwRegex = nil
        }
        if let kwRegex {
            for match in kwRegex.matches(in: fullText, range: activeRange) {
                storage.addAttribute(.foregroundColor, value: keywordColor, range: match.range)
            }
        }

        // 2. 字符串（覆盖字符串内误中的关键字，并记录区间避免注释正则误伤 "https://..."）
        var stringRanges: [NSRange] = []
        for match in codeStringRegex.matches(in: fullText, range: activeRange) {
            stringRanges.append(match.range)
            storage.addAttribute(.foregroundColor, value: stringColor, range: match.range)
        }

        // 3. 单行注释与同行 /* ... */ 块注释（严格白名单，log/http/console 等未列出语言不把 // 误判为注释）
        let commentRegexes: [NSRegularExpression]
        if usesHashComment {
            commentRegexes = [hashCommentRegex]
        } else if usesDashComment {
            commentRegexes = [dashCommentRegex, blockCommentInlineRegex]
        } else if usesSlashComment {
            commentRegexes = [slashCommentRegex, blockCommentInlineRegex]
        } else if isPlainCSS {
            commentRegexes = [blockCommentInlineRegex]
        } else {
            commentRegexes = []
        }

        var lineCommentStart: Int? = nil
        for regex in commentRegexes {
            for match in regex.matches(in: fullText, range: activeRange) {
                let startLoc = match.range.location
                let insideString = stringRanges.contains { startLoc >= $0.location && startLoc < NSMaxRange($0) }
                if insideString { continue }
                storage.addAttribute(.foregroundColor, value: commentColor, range: match.range)
                if regex === slashCommentRegex || regex === hashCommentRegex || regex === dashCommentRegex {
                    lineCommentStart = min(lineCommentStart ?? startLoc, startLoc)
                }
            }
        }

        // 4. 检测本行是否开启了未闭合的跨行 /* 注释
        if supportsSlashBlockComment {
            var searchStart = activeRange.location
            let searchEnd = lineCommentStart ?? NSMaxRange(activeRange)
            while searchStart < searchEnd {
                let openRange = nsText.range(of: "/*", options: [], range: NSRange(location: searchStart, length: searchEnd - searchStart))
                guard openRange.location != NSNotFound else { break }
                let insideString = stringRanges.contains { openRange.location >= $0.location && openRange.location < NSMaxRange($0) }
                if insideString {
                    searchStart = NSMaxRange(openRange)
                    continue
                }
                let afterOpen = NSMaxRange(openRange)
                let closeRange = nsText.range(of: "*/", options: [], range: NSRange(location: afterOpen, length: searchEnd - afterOpen))
                if closeRange.location != NSNotFound {
                    searchStart = NSMaxRange(closeRange)
                } else {
                    let tailRange = NSRange(location: openRange.location, length: NSMaxRange(activeRange) - openRange.location)
                    storage.addAttribute(.foregroundColor, value: commentColor, range: tailRange)
                    inBlockComment = true
                    break
                }
            }
        }
    }
}
