import AppKit
import HarnessCore
import SwiftUI

extension MarkdownTextViewRepresentable {
    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MarkdownTextViewRepresentable
        private var lastActiveLineRange: NSRange = NSRange(location: NSNotFound, length: 0)
        private var lastActiveFocusRange: NSRange = NSRange(location: NSNotFound, length: 0)
        private var completionTask: Task<Void, Never>?
        var lastCommittedString: String = ""
        var lastAuthorshipRevision: Int = 0
        var lastHideAllSyntax: Bool = false
        var lastSuggestionHighlightRanges: [NSRange] = []
        var lastFocusedSuggestionRange: NSRange? = nil
        var lastScrollRequestID: Int = -1
        var lastCaretRequestID: UUID?
        private var lastReportedCaretOffset: Int = -1
        private var isSlashActive: Bool = false
        private var isCompletionActive: Bool = false
        private var isBubbleActive: Bool = false

        private func setSlashState(_ state: SlashTriggerState?) {
            if state == nil, !isSlashActive { return }
            isSlashActive = (state != nil)
            parent.onSlashStateChange(state)
        }

        private func setCompletionState(_ state: InlineCompletionState?) {
            if state == nil, !isCompletionActive { return }
            isCompletionActive = (state != nil)
            parent.onCompletionStateChange(state)
        }

        private func setBubbleState(_ state: SelectionBubbleState?) {
            if state == nil, !isBubbleActive { return }
            isBubbleActive = (state != nil)
            parent.onSelectionBubbleChange(state)
        }

        init(_ parent: MarkdownTextViewRepresentable) {
            self.parent = parent
        }

        nonisolated deinit {
            NotificationCenter.default.removeObserver(self)
        }

        @objc func clipViewDidScroll(_ notification: Notification) {
            setBubbleState(nil)
            setSlashState(nil)
            setCompletionState(nil)
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? HarnessTextView else { return }
            // 中文输入法正在组词时：立即静默并清除幽灵字，绝不打断拼音下划线
            if textView.hasMarkedText() {
                completionTask?.cancel()
                textView.clearGhostText()
                return
            }
            syncCommittedText(in: textView)
        }

        func syncAfterCompositionEnded(in textView: HarnessTextView) {
            guard !textView.hasMarkedText() else { return }
            if parent.text != textView.string {
                syncCommittedText(in: textView)
            }
        }

        private func syncCommittedText(in textView: HarnessTextView) {
            let newString = textView.string
            let previousString = lastCommittedString
            lastCommittedString = newString

            // 若用户刚刚键入的字符恰好与当前幽灵字开头一致，则平滑吞并前缀而非闪烁消失（使用 O(1) UTF-16 长度与 NSRange 对齐）
            let nsNew = newString as NSString
            let nsPrev = previousString as NSString
            if !textView.ghostText.isEmpty,
               nsNew.length > nsPrev.length,
               textView.selectedRange().length == 0 {
                let insertedLen = nsNew.length - nsPrev.length
                let selLoc = textView.selectedRange().location
                if selLoc == textView.ghostAnchorOffset + insertedLen,
                   textView.ghostAnchorOffset >= 0,
                   textView.ghostAnchorOffset + insertedLen <= nsNew.length {
                    let typed = nsNew.substring(with: NSRange(location: textView.ghostAnchorOffset, length: insertedLen))
                    if textView.ghostText.hasPrefix(typed) {
                        let remaining = String(textView.ghostText.dropFirst(typed.count))
                        if remaining.isEmpty {
                            textView.clearGhostText()
                        } else {
                            textView.setGhostText(remaining, atOffset: selLoc)
                        }
                    } else {
                        textView.clearGhostText()
                    }
                } else {
                    textView.clearGhostText()
                }
            } else {
                textView.clearGhostText()
            }

            parent.text = newString
            let event = NSApp.currentEvent
            let typing = event?.type == .keyDown && event?.modifierFlags.contains(.command) == false
                && abs(nsPrev.length - nsNew.length) <= 2
            parent.editingSession?.recordEdit(before: previousString, after: newString, isSource: true, typing: typing)
            textView.authorshipTracker.clamp(to: nsNew.length)
            let previousFocusRange = Self.remapRange(
                lastActiveFocusRange,
                oldLength: nsPrev.length,
                newLength: nsNew.length
            )
            let incrementalRange = Self.computeIncrementalStyleRange(
                previous: nsPrev,
                new: nsNew,
                lastActiveLine: lastActiveLineRange,
                currentSelection: textView.selectedRange()
            )
            LiveMarkdownStyler.apply(
                to: textView,
                preferences: parent.preferences,
                authorshipSpans: textView.authorshipTracker.spans,
                hideAllSyntax: parent.hideAllSyntax,
                suggestionHighlightRanges: parent.suggestionHighlightRanges,
                focusedSuggestionRange: parent.focusedSuggestionRange,
                targetRange: incrementalRange,
                oldActiveFocusRange: previousFocusRange
            )
            recordActiveRanges(in: textView)
            textView.needsDisplay = true
            textView.centerCaretIfTypewriterMode()
            let caretLoc = textView.selectedRange().location
            if (parent.preferences.showOutline || parent.editingSession != nil), caretLoc != lastReportedCaretOffset {
                lastReportedCaretOffset = caretLoc
                parent.onCaretOffsetChange(caretLoc)
            }

            let slashTriggered = evaluateSlashTrigger(in: textView)
            let hasCompletionPopup: Bool
            if !slashTriggered {
                hasCompletionPopup = evaluateInlineCompletion(in: textView)
            } else {
                setCompletionState(nil)
                hasCompletionPopup = false
            }
            setBubbleState(nil)

            // 调度防抖自动幽灵字补全（仅在新增输入时自动触发，删字期间静默不打扰）
            let isDeletion = nsNew.length < nsPrev.length
            if !isDeletion && !slashTriggered && !hasCompletionPopup && textView.ghostText.isEmpty {
                scheduleAutoInlineCompletion(in: textView)
            } else if isDeletion || slashTriggered || hasCompletionPopup {
                completionTask?.cancel()
                if slashTriggered || hasCompletionPopup {
                    textView.clearGhostText()
                }
            }
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let textView = notification.object as? HarnessTextView else { return }
            // 关键：IME 组词期间绝不触发 SwiftUI @State 更新或幽灵字
            if textView.hasMarkedText() {
                completionTask?.cancel()
                textView.clearGhostText()
                return
            }

            let sel = textView.selectedRange()
            if !textView.ghostText.isEmpty && (sel.length > 0 || sel.location != textView.ghostAnchorOffset) {
                textView.clearGhostText()
            }
            if (parent.preferences.showOutline || parent.editingSession != nil), sel.location != lastReportedCaretOffset {
                lastReportedCaretOffset = sel.location
                parent.onCaretOffsetChange(sel.location)
            }

            // 光标移动时的轻量更新：
            // - 仅专注范围变化（且未跨越需要显隐语法的行）时，只增量改旧/新两段的透明度，绝不全篇重刷
            // - 跨行且涉及语法符号显隐时，才重刷样式
            let focusEnabled = parent.preferences.focusScope != .off && !parent.hideAllSyntax
            if (parent.preferences.hideSyntaxOnInactiveLines || focusEnabled),
               !textView.hasMarkedText() {
                let ns = textView.string as NSString
                let safeLoc = min(max(0, sel.location), ns.length)
                let safeLen = min(max(0, sel.length), ns.length - safeLoc)
                let safeRange = NSRange(location: safeLoc, length: safeLen)
                let lineRange = ns.length > 0 ? ns.lineRange(for: safeRange) : NSRange(location: 0, length: 0)
                let focusRange = focusEnabled
                    ? LiveMarkdownStyler.activeFocusRange(in: ns, for: safeRange, scope: parent.preferences.focusScope)
                    : NSRange(location: 0, length: 0)

                let lineChanged = lineRange != lastActiveLineRange
                let focusChanged = focusEnabled && focusRange != lastActiveFocusRange
                let needsSyntaxRefresh: Bool = {
                    guard parent.preferences.hideSyntaxOnInactiveLines && !parent.hideAllSyntax && lineChanged else {
                        return false
                    }
                    return Self.lineMayContainCollapsibleSyntax(in: ns, range: lastActiveLineRange)
                        || Self.lineMayContainCollapsibleSyntax(in: ns, range: lineRange)
                }()

                if needsSyntaxRefresh {
                    let previousLine = lastActiveLineRange
                    let previousFocus = lastActiveFocusRange
                    lastActiveLineRange = lineRange
                    lastActiveFocusRange = focusRange
                    let changedLines = [previousLine, lineRange].filter {
                        $0.location != NSNotFound && $0.length > 0 && NSMaxRange($0) <= ns.length
                    }
                    var styleRanges: [NSRange?] = [nil]
                    if lineRange.length > 0, let expanded = Self.expandingOverlappingCodeBlocks(changedLines, in: ns) {
                        styleRanges = expanded.map(Optional.some)
                    }
                    if styleRanges.count == 2, let first = styleRanges[0], let second = styleRanges[1],
                       NSIntersectionRange(first, second).length > 0 {
                        styleRanges = [NSUnionRange(first, second)]
                    }
                    for (index, range) in styleRanges.enumerated() {
                        LiveMarkdownStyler.apply(
                            to: textView,
                            preferences: parent.preferences,
                            activeSelection: safeRange,
                            authorshipSpans: textView.authorshipTracker.spans,
                            hideAllSyntax: parent.hideAllSyntax,
                            suggestionHighlightRanges: parent.suggestionHighlightRanges,
                            focusedSuggestionRange: parent.focusedSuggestionRange,
                            targetRange: range,
                            oldActiveFocusRange: focusChanged && index == styleRanges.count - 1 ? previousFocus : nil
                        )
                    }
                } else if focusChanged {
                    let previousFocus = lastActiveFocusRange
                    lastActiveLineRange = lineRange
                    lastActiveFocusRange = focusRange
                    LiveMarkdownStyler.updateFocusDimmingIncrementally(
                        in: textView,
                        oldActiveRange: previousFocus,
                        newActiveRange: focusRange
                    )
                } else if lineChanged {
                    lastActiveLineRange = lineRange
                }
            }

            let slashTriggered = evaluateSlashTrigger(in: textView)
            if !slashTriggered {
                _ = evaluateInlineCompletion(in: textView)
            } else {
                setCompletionState(nil)
            }
            evaluateSelectionBubble(in: textView)
        }

        private func scheduleAutoInlineCompletion(in textView: HarnessTextView) {
            completionTask?.cancel()
            guard let delayMs = parent.completionSettings.effectiveAutoDelayMilliseconds,
                  parent.onRequestInlineCompletion != nil,
                  textView.isEditable,
                  !textView.hasMarkedText(),
                  !parent.isFloatingPickerActive else { return }

            let sel = textView.selectedRange()
            guard sel.length == 0 else { return }
            let ns = textView.string as NSString
            guard sel.location > 0, sel.location <= ns.length else { return }

            // 自动/停顿触发防打扰：光标紧后方若是字母/数字/汉字（处于单词中间）时不自动触发；行尾或空格/标点前可触发
            if sel.location < ns.length {
                let nextRange = ns.rangeOfComposedCharacterSequence(at: sel.location)
                let nextStr = ns.substring(with: nextRange)
                if let firstScalar = nextStr.unicodeScalars.first,
                   InlineCompletionEngine.isWordContinuationScalar(firstScalar) {
                    return
                }
            }

            let lineRange = ns.lineRange(for: NSRange(location: sel.location, length: 0))
            let beforeCaretOnLine = ns.substring(with: NSRange(location: lineRange.location, length: sel.location - lineRange.location))
            let trimmedLine = beforeCaretOnLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmedLine.count >= 4, !trimmedLine.hasPrefix("```") else { return }

            completionTask = Task { [weak self, weak textView] in
                try? await Task.sleep(for: .milliseconds(delayMs))
                guard !Task.isCancelled, let self, let textView else { return }
                if self.parent.shouldSuppressAutoCompletion?() == true {
                    return
                }
                self.triggerInlineCompletion(in: textView, manual: false)
            }
        }

        func triggerInlineCompletion(in textView: HarnessTextView, manual: Bool) {
            completionTask?.cancel()
            guard let requestFn = parent.onRequestInlineCompletion,
                  textView.isEditable,
                  !textView.hasMarkedText(),
                  !parent.isFloatingPickerActive else { return }

            let sel = textView.selectedRange()
            guard sel.length == 0 else { return }
            let fullText = textView.string
            let ns = fullText as NSString
            guard sel.location <= ns.length else { return }

            let prefix = ns.substring(to: sel.location)
            let suffix = ns.substring(from: sel.location)
            guard !prefix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }

            let capturedOffset = sel.location
            let capturedText = fullText
            if manual {
                textView.isLoadingGhostText = true
                textView.ghostAnchorOffset = capturedOffset
                textView.onGhostActivityChange?(true)
                textView.needsDisplay = true
            }

            completionTask = Task { [weak textView] in
                let suggestion = await requestFn(prefix, suffix, manual) { partial in
                    guard let textView,
                          !Task.isCancelled,
                          !textView.hasMarkedText(),
                          textView.string == capturedText,
                          textView.selectedRange() == NSRange(location: capturedOffset, length: 0) else { return }
                    textView.setGhostText(partial, atOffset: capturedOffset)
                }
                await MainActor.run {
                    guard let textView else { return }
                    textView.isLoadingGhostText = false
                    guard !Task.isCancelled,
                          !textView.hasMarkedText(),
                          textView.string == capturedText,
                          textView.selectedRange() == NSRange(location: capturedOffset, length: 0),
                          let suggestion,
                          !suggestion.isEmpty else {
                        textView.onGhostActivityChange?(!textView.ghostText.isEmpty)
                        textView.needsDisplay = true
                        return
                    }
                    textView.setGhostText(suggestion, atOffset: capturedOffset)
                }
            }
        }

        private static func remapRange(_ range: NSRange, oldLength: Int, newLength: Int) -> NSRange? {
            guard range.location != NSNotFound, range.length > 0, newLength > 0 else { return nil }
            let start = min(max(0, range.location), newLength)
            let end = min(max(start, NSMaxRange(range) + (newLength - oldLength)), newLength)
            guard end > start else { return nil }
            return NSRange(location: start, length: end - start)
        }

        /// 计算本次打字编辑所需的最小局部重排范围（所在段落、拆出的两段或整块围栏代码）。
        /// 若改动触碰了 ``` 围栏行本身或涉及未闭合围栏，返回 nil 安全回退至全篇重排。
        private static func computeIncrementalStyleRange(
            previous nsPrev: NSString,
            new nsNew: NSString,
            lastActiveLine: NSRange,
            currentSelection: NSRange
        ) -> NSRange? {
            let oldLen = nsPrev.length
            let newLen = nsNew.length
            guard oldLen > 0, newLen > 0 else { return nil }

            // 1. 公共前缀/后缀算出本次改动区间
            var prefix = 0
            let minLen = min(oldLen, newLen)
            while prefix < minLen && nsPrev.character(at: prefix) == nsNew.character(at: prefix) {
                prefix += 1
            }
            var suffix = 0
            while suffix < (oldLen - prefix) && suffix < (newLen - prefix)
                && nsPrev.character(at: oldLen - 1 - suffix) == nsNew.character(at: newLen - 1 - suffix) {
                suffix += 1
            }

            let removedRange = NSRange(location: prefix, length: oldLen - prefix - suffix)
            let insertedRange = NSRange(location: prefix, length: newLen - prefix - suffix)

            // 2. 若本次编辑的旧行或新行触碰了 ``` 围栏标记，可能翻转后文所有围栏开闭，直接安全全篇重排
            let oldTouchedLines = nsPrev.lineRange(for: NSRange(location: min(removedRange.location, oldLen), length: removedRange.length))
            let newTouchedLines = nsNew.lineRange(for: NSRange(location: min(insertedRange.location, newLen), length: insertedRange.length))
            if nsPrev.substring(with: oldTouchedLines).contains("```")
                || nsNew.substring(with: newTouchedLines).contains("```") {
                return nil
            }

            // 3. 扩展到完整段落（敲回车拆成两段时自动覆盖上下两段）
            var dirty = nsNew.paragraphRange(for: NSRange(location: min(insertedRange.location, newLen), length: insertedRange.length))

            // 并入当前光标行，确保新光标行语法显露
            let safeSelLoc = min(max(0, currentSelection.location), newLen)
            let safeSelLen = min(max(0, currentSelection.length), newLen - safeSelLoc)
            let currentLine = nsNew.lineRange(for: NSRange(location: safeSelLoc, length: safeSelLen))
            dirty = NSUnionRange(dirty, currentLine)

            // 若敲回车等操作离开旧活跃行，并入旧行使其语法及时收起
            if lastActiveLine.location != NSNotFound, lastActiveLine.location < newLen {
                let mappedOldLoc = lastActiveLine.location <= prefix
                    ? lastActiveLine.location
                    : min(newLen, max(0, lastActiveLine.location + (newLen - oldLen)))
                let oldLineNow = nsNew.lineRange(for: NSRange(location: min(mappedOldLoc, newLen), length: 0))
                dirty = NSUnionRange(dirty, oldLineNow)
            }

            guard let styledRange = expandingOverlappingCodeBlocks([dirty], in: nsNew)?.first,
                  styledRange.length < (newLen * 3) / 4 else { return nil }
            return styledRange
        }

        /// An incremental styling pass must begin at the opening fence to recover the block's language and comment state.
        private static func expandingOverlappingCodeBlocks(_ lineRanges: [NSRange], in text: NSString) -> [NSRange]? {
            guard text.range(of: "```").location != NSNotFound else { return lineRanges }
            var ranges = lineRanges
            var cursor = 0
            var openFenceStart: Int? = nil
            while cursor < text.length {
                let lineRange = text.lineRange(for: NSRange(location: cursor, length: 0))
                let trimmed = text.substring(with: lineRange).trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.hasPrefix("```") {
                    if let start = openFenceStart {
                        let blockRange = NSRange(location: start, length: NSMaxRange(lineRange) - start)
                        for index in ranges.indices where NSIntersectionRange(ranges[index], blockRange).length > 0 {
                            ranges[index] = NSUnionRange(ranges[index], blockRange)
                        }
                        openFenceStart = nil
                    } else {
                        openFenceStart = lineRange.location
                    }
                }
                cursor = NSMaxRange(lineRange)
            }

            if let unclosedStart = openFenceStart, ranges.contains(where: { NSMaxRange($0) > unclosedStart }) {
                return nil
            }
            return ranges
        }

        private static func lineMayContainCollapsibleSyntax(in ns: NSString, range: NSRange) -> Bool {
            guard range.location != NSNotFound, range.length > 0, NSMaxRange(range) <= ns.length else {
                return false
            }
            let line = ns.substring(with: range)
            for scalar in line.unicodeScalars {
                switch scalar {
                case "#", ">", "*", "~", "=", "`", "[", "-", "_":
                    return true
                default:
                    continue
                }
            }
            return false
        }

        func recordActiveRanges(in textView: HarnessTextView) {
            let ns = textView.string as NSString
            guard ns.length > 0 else {
                lastActiveLineRange = NSRange(location: 0, length: 0)
                lastActiveFocusRange = NSRange(location: 0, length: 0)
                return
            }
            let sel = textView.selectedRange()
            let safeLoc = min(max(0, sel.location), ns.length)
            let safeLen = min(max(0, sel.length), ns.length - safeLoc)
            let safeRange = NSRange(location: safeLoc, length: safeLen)
            lastActiveLineRange = ns.lineRange(for: safeRange)
            lastActiveFocusRange = parent.preferences.focusScope != .off
                ? LiveMarkdownStyler.activeFocusRange(in: ns, for: safeRange, scope: parent.preferences.focusScope)
                : NSRange(location: 0, length: 0)
        }

        @discardableResult
        private func evaluateSlashTrigger(in textView: HarnessTextView) -> Bool {
            guard textView.isEditable, !textView.hasMarkedText() else {
                setSlashState(nil)
                return false
            }
            let sel = textView.selectedRange()
            guard sel.length == 0 else {
                setSlashState(nil)
                return false
            }
            let ns = textView.string as NSString
            guard sel.location <= ns.length else {
                setSlashState(nil)
                return false
            }
            let lineRange = ns.lineRange(for: NSRange(location: sel.location, length: 0))
            let prefixLen = sel.location - lineRange.location
            guard prefixLen > 0 else {
                setSlashState(nil)
                return false
            }
            let beforeCaret = ns.substring(with: NSRange(location: lineRange.location, length: prefixLen))
            guard let slashIdx = beforeCaret.lastIndex(of: "/") else {
                setSlashState(nil)
                return false
            }
            let query = String(beforeCaret[beforeCaret.index(after: slashIdx)...])
            if query.contains(" ") || query.contains("\t") || query.count > 16 {
                setSlashState(nil)
                return false
            }
            let beforeSlash = beforeCaret[..<slashIdx]
            let validTriggerPosition = beforeSlash.isEmpty || beforeSlash.last == " " || beforeSlash.last == "\t"
            guard validTriggerPosition else {
                setSlashState(nil)
                return false
            }

            let slashOffsetInLine = (String(beforeSlash) as NSString).length
            let replaceRange = NSRange(
                location: lineRange.location + slashOffsetInLine,
                length: sel.location - (lineRange.location + slashOffsetInLine)
            )
            if let rect = textView.rectInScrollView(forCharacterRange: NSRange(location: sel.location, length: 0)) {
                setSlashState(
                    SlashTriggerState(query: query, replaceRange: replaceRange, anchorRect: rect)
                )
                return true
            }
            setSlashState(nil)
            return false
        }

        @discardableResult
        private func evaluateInlineCompletion(in textView: HarnessTextView) -> Bool {
            guard textView.isEditable, !textView.hasMarkedText() else {
                setCompletionState(nil)
                return false
            }
            let sel = textView.selectedRange()
            guard sel.length == 0 else {
                setCompletionState(nil)
                return false
            }
            let ns = textView.string as NSString
            guard sel.location <= ns.length else {
                setCompletionState(nil)
                return false
            }
            let lineRange = ns.lineRange(for: NSRange(location: sel.location, length: 0))
            let prefixLen = sel.location - lineRange.location
            guard prefixLen > 0 else {
                setCompletionState(nil)
                return false
            }
            let beforeCaret = ns.substring(with: NSRange(location: lineRange.location, length: prefixLen))

            // 1) `[[` 双向笔记引用补全
            if let rangeOfOpen = beforeCaret.range(of: "[[", options: .backwards) {
                let query = String(beforeCaret[rangeOfOpen.upperBound...])
                if !query.contains("]") && !query.contains("\n") && query.count <= 32 {
                    let beforeOpen = String(beforeCaret[..<rangeOfOpen.lowerBound])
                    let startOffset = lineRange.location + (beforeOpen as NSString).length
                    let replaceRange = NSRange(location: startOffset, length: sel.location - startOffset)
                    if let rect = textView.rectInScrollView(forCharacterRange: NSRange(location: sel.location, length: 0)) {
                        setCompletionState(
                            InlineCompletionState(kind: .wikiLink, query: query, replaceRange: replaceRange, anchorRect: rect)
                        )
                        return true
                    }
                }
            }

            // 2) `#` 标签自动补全（避让行首 `# ` 标题输入）
            if let hashIdx = beforeCaret.lastIndex(of: "#") {
                let beforeHash = beforeCaret[..<hashIdx]
                let query = String(beforeCaret[beforeCaret.index(after: hashIdx)...])
                let validPrefix = beforeHash.isEmpty || beforeHash.last == " " || beforeHash.last == "\t"
                let isHeadingHazard = beforeHash.isEmpty && query.isEmpty
                if validPrefix && !isHeadingHazard && !query.contains(" ") && !query.contains("\t") && !query.contains("#") && query.count <= 24 {
                    let startOffset = lineRange.location + (String(beforeHash) as NSString).length
                    let replaceRange = NSRange(location: startOffset, length: sel.location - startOffset)
                    if let rect = textView.rectInScrollView(forCharacterRange: NSRange(location: sel.location, length: 0)) {
                        setCompletionState(
                            InlineCompletionState(kind: .tag, query: query, replaceRange: replaceRange, anchorRect: rect)
                        )
                        return true
                    }
                }
            }

            setCompletionState(nil)
            return false
        }

        private func evaluateSelectionBubble(in textView: HarnessTextView) {
            guard textView.isEditable, !textView.hasMarkedText() else {
                setBubbleState(nil)
                return
            }
            let sel = textView.selectedRange()
            guard sel.length > 0 else {
                setBubbleState(nil)
                return
            }
            let ns = textView.string as NSString
            guard NSMaxRange(sel) <= ns.length else {
                setBubbleState(nil)
                return
            }
            let selectedText = ns.substring(with: sel).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !selectedText.isEmpty,
                  let rect = textView.rectInScrollView(forCharacterRange: sel) else {
                setBubbleState(nil)
                return
            }
            setBubbleState(
                SelectionBubbleState(selectedText: selectedText, selectedRange: sel, anchorRect: rect)
            )
        }
    }
}
