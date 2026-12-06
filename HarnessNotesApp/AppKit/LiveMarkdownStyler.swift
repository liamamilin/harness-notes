import AppKit

/// 原生 AppKit 实时 Markdown 排版与语法高亮引擎（Phase B：Typora 级语法按行隐藏 + 段落专注 + 字体风格）
/// - 支持：H1–H3 标题层级、粗体、斜体、行内代码、围栏代码块、删除线、高亮（==text==）、
///   链接、[[双向引用]]、图片引用标记、引用块、分割线、表格行、待办复选框与 #标签
/// - 当 hideSyntaxOnInactiveLines 开启时，非光标所在行自动隐藏 Markdown 语法符号，光标移入立即显露
/// - 当 focusMode 开启时，柔和淡化非当前段落，聚焦眼下正在书写的一段
/// - 关闭样式渲染期间的 Undo 注册，并严格避让中文 IME 组词态（hasMarkedText）
@MainActor
enum LiveMarkdownStyler {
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
        activeSelection: NSRange? = nil
    ) {
        // 关键：中文输入法正在组词时绝不修改 storage attributes，避免打断候选词
        guard !textView.hasMarkedText(),
              let storage = textView.textStorage else { return }

        let fullText = storage.string
        let nsText = fullText as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        let baseFontSize = CGFloat(preferences.fontSize)
        let baseFont = makeBaseFont(family: preferences.fontFamily, size: baseFontSize, weight: .regular)
        let baseStyle = NSMutableParagraphStyle()
        baseStyle.lineSpacing = 4.5
        baseStyle.paragraphSpacing = 3.5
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

        let activeLineRange = nsText.lineRange(for: safeCaretRange)
        let activeParagraphRange = nsText.paragraphRange(for: safeCaretRange)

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

        let hideInactive = preferences.hideSyntaxOnInactiveLines

        func isRangeOnActiveLine(_ range: NSRange) -> Bool {
            if NSIntersectionRange(range, activeLineRange).length > 0 { return true }
            if activeLineRange.length == 0 && range.location == activeLineRange.location { return true }
            // 光标紧贴行尾换行符之前时仍视为该行激活
            return safeCaretLoc >= range.location && safeCaretLoc <= NSMaxRange(range)
        }

        func styleSyntaxRange(_ r: NSRange, collapseIfInactive: Bool) {
            guard r.length > 0, NSMaxRange(r) <= nsText.length else { return }
            if hideInactive && collapseIfInactive && !isRangeOnActiveLine(r) {
                storage.addAttributes([
                    .font: hiddenSyntaxFont,
                    .foregroundColor: NSColor.clear,
                    .backgroundColor: NSColor.clear
                ], range: r)
            } else {
                storage.addAttribute(.foregroundColor, value: syntaxMuted, range: r)
            }
        }

        storage.beginEditing()
        storage.setAttributes([
            .font: baseFont,
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: baseStyle
        ], range: fullRange)

        // 1. 逐行块级样式：标题、引用、围栏代码块、表格
        var inCodeBlock = false
        var activeLineInCodeBlock = false
        var activeLineIsQuote = false
        var activeLineIsHeading = false
        var protectedCodeRanges: [NSRange] = []
        var cursor = 0

        let quoteStyle = NSMutableParagraphStyle()
        quoteStyle.lineSpacing = 4.5
        quoteStyle.paragraphSpacing = 3.5
        quoteStyle.headIndent = 16
        quoteStyle.firstLineHeadIndent = 16

        let codeStyle = NSMutableParagraphStyle()
        codeStyle.lineSpacing = 3.0
        codeStyle.paragraphSpacing = 0
        codeStyle.headIndent = 10
        codeStyle.firstLineHeadIndent = 10

        let codeFenceStyle = NSMutableParagraphStyle()
        codeFenceStyle.lineSpacing = 2.0
        codeFenceStyle.paragraphSpacing = 0

        while cursor < nsText.length {
            let lineRange = nsText.lineRange(for: NSRange(location: cursor, length: 0))
            let line = nsText.substring(with: lineRange)
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            let lineActive = isRangeOnActiveLine(lineRange)

            if trimmed.hasPrefix("```") {
                inCodeBlock.toggle()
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
                    hiddenFont: hiddenSyntaxFont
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
                    hiddenFont: hiddenSyntaxFont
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
                    hiddenFont: hiddenSyntaxFont
                )
            } else if trimmed.hasPrefix("> ") || trimmed == ">" {
                if lineActive { activeLineIsQuote = true }
                storage.addAttributes([
                    .foregroundColor: NSColor.secondaryLabelColor,
                    .paragraphStyle: quoteStyle
                ], range: lineRange)
                let gtRange = nsText.range(of: ">", options: [], range: lineRange)
                if gtRange.location != NSNotFound {
                    let afterGT = NSMaxRange(gtRange)
                    let hasTrailingSpace = afterGT < NSMaxRange(lineRange) && nsText.character(at: afterGT) == 0x20
                    let prefixRange = NSRange(location: gtRange.location, length: hasTrailingSpace ? 2 : 1)
                    styleSyntaxRange(prefixRange, collapseIfInactive: true)
                }
            } else if trimmed.hasPrefix("|") && trimmed.hasSuffix("|") && trimmed.count >= 3 {
                let tableStyle = NSMutableParagraphStyle()
                tableStyle.lineSpacing = 5
                tableStyle.paragraphSpacing = 3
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
        for match in hrRegex.matches(in: fullText, range: fullRange) where !isInsideProtectedCode(match.range) {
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
        for match in bulletPrefixRegex.matches(in: fullText, range: fullRange) where !isInsideProtectedCode(match.range) {
            storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: match.range(at: 1))
        }

        // 4. 优先匹配行内代码并加入保护区，避免内部星号/井号被二次误伤
        for match in inlineCodeRegex.matches(in: fullText, range: fullRange) where !isInsideProtectedCode(match.range) {
            protectedCodeRanges.append(match.range)
            let inner = match.range(at: 1)
            storage.addAttributes([
                .font: monoFont,
                .backgroundColor: codeBg
            ], range: inner)
            styleDelimiters(fullMatch: match.range, inner: inner, collapseIfInactive: true, styleFn: styleSyntaxRange)
        }

        // 5. 其余行内样式：粗体、斜体、删除线、高亮、链接、[[双向引用]]、图片、#标签、待办任务（全部避让代码块与行内代码）
        for match in boldRegex.matches(in: fullText, range: fullRange) where !isInsideProtectedCode(match.range) {
            let inner = match.range(at: 1)
            storage.addAttribute(.font, value: boldFont, range: inner)
            styleDelimiters(fullMatch: match.range, inner: inner, collapseIfInactive: true, styleFn: styleSyntaxRange)
        }

        for match in italicRegex.matches(in: fullText, range: fullRange) where !isInsideProtectedCode(match.range) {
            let inner = match.range(at: 1)
            storage.addAttribute(.font, value: italicFont, range: inner)
            styleDelimiters(fullMatch: match.range, inner: inner, collapseIfInactive: true, styleFn: styleSyntaxRange)
        }

        for match in strikeRegex.matches(in: fullText, range: fullRange) where !isInsideProtectedCode(match.range) {
            let inner = match.range(at: 1)
            storage.addAttributes([
                .foregroundColor: NSColor.secondaryLabelColor,
                .strikethroughStyle: NSUnderlineStyle.single.rawValue
            ], range: inner)
            styleDelimiters(fullMatch: match.range, inner: inner, collapseIfInactive: true, styleFn: styleSyntaxRange)
        }

        for match in highlightRegex.matches(in: fullText, range: fullRange) where !isInsideProtectedCode(match.range) {
            let inner = match.range(at: 1)
            storage.addAttribute(.backgroundColor, value: highlightBg, range: inner)
            styleDelimiters(fullMatch: match.range, inner: inner, collapseIfInactive: true, styleFn: styleSyntaxRange)
        }

        for match in linkRegex.matches(in: fullText, range: fullRange) where !isInsideProtectedCode(match.range) {
            let labelRange = match.range(at: 1)
            let openBracket = NSRange(location: match.range.location, length: 1)
            let tailStart = NSMaxRange(labelRange)
            let tailRange = NSRange(location: tailStart, length: NSMaxRange(match.range) - tailStart)
            storage.addAttributes([
                .foregroundColor: NSColor.controlAccentColor,
                .underlineStyle: NSUnderlineStyle.single.rawValue
            ], range: labelRange)
            styleSyntaxRange(openBracket, collapseIfInactive: true)
            if hideInactive && !isRangeOnActiveLine(match.range) {
                styleSyntaxRange(tailRange, collapseIfInactive: true)
            } else {
                storage.addAttributes([
                    .foregroundColor: syntaxMuted,
                    .font: smallMonoFont
                ], range: tailRange)
            }
        }

        for match in wikiLinkRegex.matches(in: fullText, range: fullRange) where !isInsideProtectedCode(match.range) {
            let inner = match.range(at: 1)
            storage.addAttributes([
                .foregroundColor: NSColor.controlAccentColor,
                .backgroundColor: wikiBg
            ], range: inner)
            styleDelimiters(fullMatch: match.range, inner: inner, collapseIfInactive: true, styleFn: styleSyntaxRange)
        }

        for match in imageRegex.matches(in: fullText, range: fullRange) where !isInsideProtectedCode(match.range) {
            storage.addAttributes([
                .font: smallMonoFont,
                .foregroundColor: NSColor.secondaryLabelColor,
                .backgroundColor: NSColor.controlAccentColor.withAlphaComponent(0.08)
            ], range: match.range)
        }

        for match in tagRegex.matches(in: fullText, range: fullRange) where !isInsideProtectedCode(match.range) {
            storage.addAttribute(.foregroundColor, value: NSColor.controlAccentColor, range: match.range(at: 1))
        }

        for match in taskTodoRegex.matches(in: fullText, range: fullRange) where !isInsideProtectedCode(match.range) {
            storage.addAttributes([
                .foregroundColor: NSColor.controlAccentColor,
                .font: monoFont
            ], range: match.range(at: 1))
        }

        for match in taskDoneRegex.matches(in: fullText, range: fullRange) where !isInsideProtectedCode(match.range) {
            storage.addAttributes([
                .foregroundColor: NSColor.systemGreen.withAlphaComponent(0.85),
                .font: monoFont
            ], range: match.range(at: 1))
            storage.addAttributes([
                .foregroundColor: NSColor.tertiaryLabelColor,
                .strikethroughStyle: NSUnderlineStyle.single.rawValue
            ], range: match.range(at: 2))
        }

        // 6. 段落专注模式：柔和淡化非当前段落
        if preferences.focusMode {
            dimNonActiveParagraphs(storage: storage, fullRange: fullRange, activeParagraphRange: activeParagraphRange)
        }

        storage.endEditing()
        textView.selectedRanges = savedSelection

        // 按光标所在行类型精准同步 typingAttributes，消除代码块/引用行打字闪烁与标题换行粗体残留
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
        hiddenFont: NSFont
    ) {
        let headingFont = makeBaseFont(family: family, size: fontSize, weight: weight)
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 4
        style.paragraphSpacingBefore = hashCount == 1 ? 2 : 6
        style.paragraphSpacing = 4

        storage.addAttributes([
            .font: headingFont,
            .paragraphStyle: style
        ], range: lineRange)

        let marker = String(repeating: "#", count: hashCount) + " "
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
            storage.addAttribute(
                .foregroundColor,
                value: NSColor.tertiaryLabelColor,
                range: prefixRange
            )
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

    private static func dimNonActiveParagraphs(
        storage: NSTextStorage,
        fullRange: NSRange,
        activeParagraphRange: NSRange
    ) {
        var rangesToDim: [NSRange] = []
        if activeParagraphRange.location > 0 {
            rangesToDim.append(NSRange(location: 0, length: activeParagraphRange.location))
        }
        let activeEnd = NSMaxRange(activeParagraphRange)
        if activeEnd < NSMaxRange(fullRange) {
            rangesToDim.append(NSRange(location: activeEnd, length: NSMaxRange(fullRange) - activeEnd))
        }

        for r in rangesToDim where r.length > 0 {
            storage.enumerateAttribute(.foregroundColor, in: r) { value, subRange, _ in
                guard let color = value as? NSColor else { return }
                // 保持已隐藏语法符号（透明）不变
                if color == .clear || color.alphaComponent < 0.01 { return }
                storage.addAttribute(.foregroundColor, value: color.withAlphaComponent(color.alphaComponent * 0.34), range: subRange)
            }
        }
    }
}
