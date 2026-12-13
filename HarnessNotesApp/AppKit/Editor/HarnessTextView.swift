import AppKit
import HarnessCore
import SwiftUI

// MARK: - 原生 AppKit 高级写作 NSTextView

@MainActor
final class HarnessTextView: NSTextView {
    weak var editingSession: VisualEditSession?

    override func becomeFirstResponder() -> Bool {
        let focused = super.becomeFirstResponder()
        if focused { editingSession?.sourceDidFocus() }
        return focused
    }

    var placeholderText: String = ""
    var preferences: EditorPreferences = EditorPreferences()
    var topVerticalInset: CGFloat = 36
    var authorshipTracker: TextAuthorshipTracker = TextAuthorshipTracker()
    var pendingEditSource: TextAuthorSource?
    var onAuthorshipTrackerChange: ((TextAuthorshipTracker) -> Void)?
    var onCommandEnter: (() -> Void)?
    var onImageDataReceived: (@MainActor (Data, String, @escaping @MainActor (String) -> Void) -> Void)?
    var onOpenWikiLink: ((String) -> Void)?
    var onReadOnlyDoubleClick: (() -> Void)?
    var isFloatingPickerActive: Bool = false
    var onPickerNavigate: ((Int) -> Void)?
    var onPickerCommit: (() -> Void)?
    var onPickerDismiss: (() -> Void)?
    var onCompositionFinished: (() -> Void)?
    var onRequestManualCompletion: (() -> Void)?
    var onGhostActivityChange: ((Bool) -> Void)?

    // 行内幽灵字状态（纯渲染层绘制，绝不写入 NSTextStorage，零 Undo / 自动保存污染）
    var ghostText: String = ""
    var ghostAnchorOffset: Int = NSNotFound
    var isLoadingGhostText: Bool = false

    var hasActiveGhostText: Bool {
        !ghostText.isEmpty
            && !hasMarkedText()
            && selectedRange() == NSRange(location: ghostAnchorOffset, length: 0)
    }

    func setGhostText(_ text: String, atOffset offset: Int) {
        ghostText = text
        ghostAnchorOffset = offset
        isLoadingGhostText = false
        onGhostActivityChange?(!text.isEmpty)
        needsDisplay = true
    }

    func clearGhostText() {
        let had = !ghostText.isEmpty || isLoadingGhostText
        ghostText = ""
        ghostAnchorOffset = NSNotFound
        isLoadingGhostText = false
        if had {
            onGhostActivityChange?(false)
            needsDisplay = true
        }
    }

    func acceptFullGhostText() {
        guard hasActiveGhostText else { return }
        let accepted = ghostText
        let sel = selectedRange()
        clearGhostText()
        pendingEditSource = .ai
        defer { pendingEditSource = nil }
        replaceTextWithUndo(in: sel, with: accepted)
        setSelectedRange(NSRange(location: sel.location + (accepted as NSString).length, length: 0))
    }

    /// 精准控制光标竖线高度，只贴合当前字符字高，避免把 paragraphStyle.lineSpacing 拖进光标里显得过长
    override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {
        let currentFont = (typingAttributes[.font] as? NSFont)
            ?? LiveMarkdownStyler.makeBaseFont(family: preferences.fontFamily, size: CGFloat(preferences.fontSize))
        let naturalHeight = ceil(currentFont.ascender - currentFont.descender + currentFont.leading) + 2
        var adjusted = rect
        if adjusted.height > naturalHeight {
            adjusted.size.height = naturalHeight
        }
        super.drawInsertionPoint(in: adjusted, color: color, turnedOn: flag)
    }

    func acceptNextGhostClause() {
        guard hasActiveGhostText else { return }
        let (chunk, remaining) = InlineCompletionEngine.nextClauseChunk(in: ghostText)
        guard !chunk.isEmpty else { return }
        let sel = selectedRange()
        if remaining.isEmpty {
            clearGhostText()
        } else {
            ghostText = remaining
            ghostAnchorOffset = sel.location + (chunk as NSString).length
        }
        pendingEditSource = .ai
        defer { pendingEditSource = nil }
        replaceTextWithUndo(in: sel, with: chunk)
        setSelectedRange(NSRange(location: sel.location + (chunk as NSString).length, length: 0))
        needsDisplay = true
    }

    override func shouldChangeText(in affectedCharRange: NSRange, replacementString: String?) -> Bool {
        let allowed = super.shouldChangeText(in: affectedCharRange, replacementString: replacementString)
        guard allowed else {
            pendingEditSource = nil
            return false
        }
        if !hasMarkedText(), let rep = replacementString {
            let source = pendingEditSource ?? .human
            pendingEditSource = nil
            authorshipTracker.recordEdit(
                location: affectedCharRange.location,
                replacedLength: affectedCharRange.length,
                replacementLength: (rep as NSString).length,
                source: source
            )
            onAuthorshipTrackerChange?(authorshipTracker)
        }
        return true
    }

    override func unmarkText() {
        super.unmarkText()
        needsDisplay = true
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.hasMarkedText() else { return }
            self.onCompositionFinished?()
        }
    }

    static let taskLineRegex = try! NSRegularExpression(pattern: #"^(\s*)([-*])\s+\[([ xX])\](\s*)(.*)$"#)
    static let bulletLineRegex = try! NSRegularExpression(pattern: #"^(\s*)([-*+])(\s+)(.*)$"#)
    static let orderedLineRegex = try! NSRegularExpression(pattern: #"^(\s*)(\d+)\.(\s+)(.*)$"#)
    static let quoteLineRegex = try! NSRegularExpression(pattern: #"^(\s*)>(\s?)(.*)$"#)
    private static let hrLineRegex = try! NSRegularExpression(pattern: #"^\s*(?:---+|\*\*\*+|___+)\s*$"#)
    static let linkRegex = try! NSRegularExpression(pattern: #"(?<!!)\[([^\]]+)\]\((https?://[^)\s]+)\)"#)
    static let wikiLinkRegex = try! NSRegularExpression(pattern: #"\[\[([^\[\]\n]+?)\]\]"#)
    static let bareURLRegex = try! NSRegularExpression(pattern: #"https?://[^\s\)\]>]+"#)

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        let vpHeight = enclosingScrollView?.bounds.height ?? 600
        updateEditorialInsets(forWidth: newSize.width, viewportHeight: vpHeight)
    }

    func updateEditorialInsets(forWidth width: CGFloat, viewportHeight: CGFloat) {
        let maxMeasure = CGFloat(preferences.measureWidth)
        let horizontal = max(44, (width - maxMeasure) / 2)
        let vertical: CGFloat = preferences.typewriterMode
            ? max(topVerticalInset, viewportHeight * 0.40)
            : topVerticalInset
        let target = NSSize(width: horizontal, height: vertical)
        if abs(textContainerInset.width - target.width) > 1 || abs(textContainerInset.height - target.height) > 1 {
            textContainerInset = target
        }
    }

    /// 打字机模式：平滑将当前光标行保持在视口中上部（44% 高度处）
    func centerCaretIfTypewriterMode() {
        guard preferences.typewriterMode,
              !hasMarkedText(),
              let layoutManager,
              let textContainer,
              let scrollView = enclosingScrollView else { return }

        let ns = string as NSString
        let caret = min(max(0, selectedRange().location), ns.length)
        let caretRect: NSRect
        if ns.length == 0 {
            caretRect = NSRect(x: 0, y: textContainerOrigin.y, width: 2, height: CGFloat(preferences.fontSize) + 6)
        } else {
            let glyphIndex = layoutManager.glyphIndexForCharacter(at: min(caret, ns.length - 1))
            var r = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyphIndex, length: 0), in: textContainer)
            if r.height < 10 {
                r = layoutManager.extraLineFragmentRect
            }
            r.origin.y += textContainerOrigin.y
            caretRect = r
        }

        let clipBounds = scrollView.contentView.bounds
        let targetY = max(0, caretRect.midY - clipBounds.height * 0.44)
        let maxScrollY = max(0, frame.height - clipBounds.height)
        let clampedY = min(targetY, maxScrollY)

        if abs(clipBounds.origin.y - clampedY) > 4 {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.15
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                context.allowsImplicitAnimation = true
                scrollView.contentView.animator().setBoundsOrigin(NSPoint(x: 0, y: clampedY))
            } completionHandler: { [weak scrollView] in
                Task { @MainActor in
                    guard let scrollView else { return }
                    scrollView.reflectScrolledClipView(scrollView.contentView)
                }
            }
        }
    }

    /// 大纲目录跳转：将指定标题滚到视口舒适位置并聚焦编辑器
    func jumpToCharacterOffset(_ offset: Int) {
        let ns = string as NSString
        let safeLoc = min(max(0, offset), ns.length)
        setSelectedRange(NSRange(location: safeLoc, length: 0))
        if let layoutManager, let textContainer, let scrollView = enclosingScrollView, ns.length > 0 {
            let glyphIndex = layoutManager.glyphIndexForCharacter(at: min(safeLoc, ns.length - 1))
            var r = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyphIndex, length: 0), in: textContainer)
            r.origin.y += textContainerOrigin.y
            let targetY = max(0, r.minY - 64)
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: targetY))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        } else {
            scrollRangeToVisible(NSRange(location: safeLoc, length: 0))
        }
        window?.makeFirstResponder(self)
    }

    // MARK: - 块级装饰绘制（引用左竖条 + 分割线细线）与占位符

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let layoutManager, let textContainer else { return }

        let ns = string as NSString
        guard ns.length > 0 else { return }

        let origin = textContainerOrigin
        let visibleGlyphRange = layoutManager.glyphRange(forBoundingRect: rect, in: textContainer)
        let visibleCharRange = layoutManager.characterRange(forGlyphRange: visibleGlyphRange, actualGlyphRange: nil)

        let bodyIndent = LiveMarkdownStyler.bodyLeftIndent(forFontSize: preferences.fontSize)
        var cursor = visibleCharRange.location
        let maxEnd = NSMaxRange(visibleCharRange)

        while cursor < maxEnd && cursor < ns.length {
            let lineRange = ns.lineRange(for: NSRange(location: cursor, length: 0))
            let line = ns.substring(with: lineRange)
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)

            if trimmed.hasPrefix(">") {
                let glyphRange = layoutManager.glyphRange(forCharacterRange: lineRange, actualCharacterRange: nil)
                var lineRect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
                lineRect.origin.x += origin.x
                lineRect.origin.y += origin.y
                let bar = NSRect(
                    x: origin.x + bodyIndent + 4,
                    y: lineRect.minY + 3,
                    width: 3,
                    height: max(14, lineRect.height - 8)
                )
                NSColor.controlAccentColor.withAlphaComponent(0.35).setFill()
                NSBezierPath(roundedRect: bar, xRadius: 1.5, yRadius: 1.5).fill()
            } else if Self.hrLineRegex.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) != nil {
                let glyphRange = layoutManager.glyphRange(forCharacterRange: lineRange, actualCharacterRange: nil)
                var lineRect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
                lineRect.origin.y += origin.y
                let ruleY = lineRect.midY
                let ruleRect = NSRect(
                    x: origin.x + bodyIndent,
                    y: ruleY,
                    width: max(120, textContainer.containerSize.width - bodyIndent - 6),
                    height: 1
                )
                NSColor.separatorColor.withAlphaComponent(0.5).setFill()
                ruleRect.fill()
            }

            cursor = NSMaxRange(lineRange)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if string.isEmpty, !placeholderText.isEmpty {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: LiveMarkdownStyler.makeBaseFont(
                    family: preferences.fontFamily,
                    size: CGFloat(preferences.fontSize),
                    weight: .regular
                ),
                .foregroundColor: NSColor.placeholderTextColor.withAlphaComponent(0.55)
            ]
            let origin = NSPoint(
                x: textContainerInset.width + (textContainer?.lineFragmentPadding ?? 5) + LiveMarkdownStyler.bodyLeftIndent(forFontSize: preferences.fontSize),
                y: textContainerInset.height
            )
            placeholderText.draw(at: origin, withAttributes: attrs)
        } else if isEditable && !hasMarkedText() {
            drawInlineGhostTextIfNeeded()
        }
    }

    private func drawInlineGhostTextIfNeeded() {
        guard let layoutManager, let textContainer else { return }
        let sel = selectedRange()
        guard sel.length == 0, sel.location == ghostAnchorOffset else { return }

        let caretPos = caretDrawingGeometry(at: sel.location, layoutManager: layoutManager, textContainer: textContainer)
        let activeFont = (typingAttributes[.font] as? NSFont) ?? LiveMarkdownStyler.makeBaseFont(
            family: preferences.fontFamily,
            size: CGFloat(preferences.fontSize),
            weight: .regular
        )
        let naturalFontHeight = ceil(activeFont.ascender - activeFont.descender + activeFont.leading)

        // 手动 ⌥Tab 请求中时显示极轻的「…」脉冲提示
        if isLoadingGhostText && ghostText.isEmpty {
            let loadingAttrs: [NSAttributedString.Key: Any] = [
                .font: activeFont,
                .foregroundColor: NSColor.tertiaryLabelColor.withAlphaComponent(0.65)
            ]
            (" …" as NSString).draw(at: NSPoint(x: caretPos.x, y: caretPos.y), withAttributes: loadingAttrs)
            return
        }

        guard !ghostText.isEmpty else { return }

        let ghostAttrs: [NSAttributedString.Key: Any] = [
            .font: activeFont,
            .foregroundColor: NSColor.placeholderTextColor.withAlphaComponent(0.75)
        ]

        let paperRight = textContainerOrigin.x + textContainer.containerSize.width - 8
        let availWidth = max(40, paperRight - caretPos.x)
        let hasNewline = ghostText.contains("\n")
        let singleLineSize = (ghostText as NSString).size(withAttributes: ghostAttrs)

        // 1) 单行且剩余宽度足够 -> 直接在光标右侧行内渲染（纯粹 Cursor Tab 观感）
        if !hasNewline && singleLineSize.width <= availWidth - 38 {
            (ghostText as NSString).draw(at: NSPoint(x: caretPos.x, y: caretPos.y), withAttributes: ghostAttrs)
            drawGhostTabPill(
                label: "Tab",
                atX: caretPos.x + singleLineSize.width + 6,
                lineTopY: caretPos.y,
                lineHeight: naturalFontHeight
            )
            return
        }

        // 2) 长句/多行且光标下方无正文（文档末尾）-> 纯行内流式续写，与正文 0px 基线齐平
        let nsAll = string as NSString
        let curLine = nsAll.lineRange(for: NSRange(location: min(sel.location, nsAll.length), length: 0))
        let afterLineStart = NSMaxRange(curLine)
        let hasFollowingText = afterLineStart < nsAll.length
            && !nsAll.substring(from: afterLineStart).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        if !hasFollowingText {
            let leftX = textContainerOrigin.x + textContainer.lineFragmentPadding
            let flowWidth = max(120, paperRight - leftX)
            let flowPara = NSMutableParagraphStyle()
            flowPara.firstLineHeadIndent = max(0, caretPos.x - leftX)
            flowPara.lineSpacing = (typingAttributes[.paragraphStyle] as? NSParagraphStyle)?.lineSpacing ?? 4.5
            flowPara.lineBreakMode = .byWordWrapping
            var flowAttrs = ghostAttrs
            flowAttrs[.paragraphStyle] = flowPara
            let flowText = ghostText.trimmingCharacters(in: CharacterSet.newlines) as NSString
            let drawRect = NSRect(x: leftX, y: caretPos.y, width: flowWidth, height: 400)
            let usedRect = flowText.boundingRect(
                with: drawRect.size,
                options: [.usesLineFragmentOrigin],
                attributes: flowAttrs
            )
            flowText.draw(
                with: drawRect,
                options: [.usesLineFragmentOrigin],
                attributes: flowAttrs
            )
            drawGhostTabPill(
                label: "Tab 接受 · ⌘→ 逐句",
                atX: leftX,
                lineTopY: caretPos.y + ceil(usedRect.height) + 6,
                lineHeight: 16
            )
            return
        }

        // 3) 文档中间补写（下方有正文）-> 绝不弹浮层卡片，行内单行折叠显示，按 Tab 接受全部、⌘→ 逐句接受
        let rawLines = ghostText
            .trimmingCharacters(in: CharacterSet.newlines)
            .components(separatedBy: "\n")
        let firstLine = rawLines.first ?? ""
        let extraLines = max(0, rawLines.count - 1)
        let pillLabel = extraLines > 0 ? "+\(extraLines)行 Tab" : "Tab"
        let pillReserve = ghostTabPillSize(for: pillLabel).width + 10
        let maxInlineWidth = max(0, availWidth - pillReserve)

        let inlinePreview = truncateGhostLine(
            firstLine,
            forceEllipsis: extraLines > 0,
            maxWidth: maxInlineWidth,
            attributes: ghostAttrs
        )
        let previewWidth = (inlinePreview as NSString).size(withAttributes: ghostAttrs).width
        if !inlinePreview.isEmpty {
            (inlinePreview as NSString).draw(at: NSPoint(x: caretPos.x, y: caretPos.y), withAttributes: ghostAttrs)
        }
        drawGhostTabPill(
            label: pillLabel,
            atX: caretPos.x + previewWidth + (inlinePreview.isEmpty ? 4 : 6),
            lineTopY: caretPos.y,
            lineHeight: caretPos.lineHeight
        )
    }

    private func ghostTabPillSize(for label: String) -> NSSize {
        let badgeFont = NSFont.monospacedSystemFont(ofSize: 9.5, weight: .medium)
        let bSize = (label as NSString).size(withAttributes: [.font: badgeFont])
        return NSSize(width: bSize.width + 8, height: bSize.height + 4)
    }

    private func drawGhostTabPill(label: String, atX x: CGFloat, lineTopY: CGFloat, lineHeight: CGFloat) {
        let badgeFont = NSFont.monospacedSystemFont(ofSize: 9.5, weight: .medium)
        let badgeAttrs: [NSAttributedString.Key: Any] = [
            .font: badgeFont,
            .foregroundColor: NSColor.tertiaryLabelColor
        ]
        let pillSize = ghostTabPillSize(for: label)
        let pillRect = NSRect(
            x: x,
            y: lineTopY + max(1, (lineHeight - pillSize.height) / 2),
            width: pillSize.width,
            height: pillSize.height
        )
        NSColor.labelColor.withAlphaComponent(0.06).setFill()
        NSBezierPath(roundedRect: pillRect, xRadius: 4, yRadius: 4).fill()
        (label as NSString).draw(at: NSPoint(x: pillRect.minX + 4, y: pillRect.minY + 2), withAttributes: badgeAttrs)
    }

    private func truncateGhostLine(
        _ line: String,
        forceEllipsis: Bool,
        maxWidth: CGFloat,
        attributes: [NSAttributedString.Key: Any]
    ) -> String {
        guard maxWidth > 16 else { return "" }
        let full = forceEllipsis ? "\(line)…" : line
        if (full as NSString).size(withAttributes: attributes).width <= maxWidth {
            return full
        }
        var endIdx = line.endIndex
        while endIdx > line.startIndex {
            endIdx = line.index(before: endIdx)
            let candidate = "\(line[..<endIdx])…"
            if (candidate as NSString).size(withAttributes: attributes).width <= maxWidth {
                return candidate
            }
        }
        return "…"
    }

    private func caretDrawingGeometry(
        at offset: Int,
        layoutManager: NSLayoutManager,
        textContainer: NSTextContainer
    ) -> (x: CGFloat, y: CGFloat, lineHeight: CGFloat, lineBottomY: CGFloat) {
        let ns = string as NSString
        let defaultH = CGFloat(preferences.fontSize) + 6

        if offset > 0 && offset <= ns.length {
            let prevChar = ns.substring(with: NSRange(location: offset - 1, length: 1))
            if prevChar != "\n" {
                let glyphIdx = layoutManager.glyphIndexForCharacter(at: offset - 1)
                let glyphRect = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyphIdx, length: 1), in: textContainer)
                let lineRect = layoutManager.lineFragmentUsedRect(forGlyphAt: glyphIdx, effectiveRange: nil)
                let x = textContainerOrigin.x + glyphRect.maxX
                let y = textContainerOrigin.y + lineRect.minY
                return (x, y, lineRect.height, y + lineRect.height)
            }
        }

        if offset == ns.length {
            let extra = layoutManager.extraLineFragmentRect
            if extra.height > 0 {
                let x = textContainerOrigin.x + textContainer.lineFragmentPadding
                let y = textContainerOrigin.y + extra.minY
                return (x, y, extra.height, y + extra.height)
            }
        }

        let safeIdx = min(max(0, offset), max(0, ns.length - 1))
        let glyphIdx = layoutManager.glyphIndexForCharacter(at: safeIdx)
        let r = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyphIdx, length: 0), in: textContainer)
        let x = textContainerOrigin.x + r.minX
        let y = textContainerOrigin.y + r.minY
        let h = r.height > 0 ? r.height : defaultH
        return (x, y, h, y + h)
    }

    // MARK: - 坐标换算（给 SwiftUI 浮窗精确定位）

    func rectInScrollView(forCharacterRange range: NSRange) -> CGRect? {
        guard let layoutManager, let textContainer, let scrollView = enclosingScrollView else { return nil }
        let ns = string as NSString
        let safeLoc = min(max(0, range.location), ns.length)
        let safeLen = min(max(0, range.length), ns.length - safeLoc)
        let safeRange = NSRange(location: safeLoc, length: safeLen)

        let rectInView: NSRect
        if safeRange.length == 0 {
            let glyphIndex = layoutManager.glyphIndexForCharacter(at: min(safeLoc, max(0, ns.length - 1)))
            var r = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyphIndex, length: 0), in: textContainer)
            if r.height < 12 {
                r = layoutManager.extraLineFragmentRect
            }
            if r.isEmpty {
                r = NSRect(x: 0, y: 0, width: 2, height: CGFloat(preferences.fontSize) + 6)
            }
            r.origin.x += textContainerOrigin.x
            r.origin.y += textContainerOrigin.y
            rectInView = r
        } else {
            let glyphRange = layoutManager.glyphRange(forCharacterRange: safeRange, actualCharacterRange: nil)
            var r = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
            r.origin.x += textContainerOrigin.x
            r.origin.y += textContainerOrigin.y
            rectInView = r
        }

        return scrollView.convert(rectInView, from: self)
    }
}
