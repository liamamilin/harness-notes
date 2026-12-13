import AppKit
import HarnessCore
import SwiftUI

extension HarnessTextView {
    // MARK: - 快捷键与格式化（⌘B / ⌘I / ⌘E / ⌘⇧X / ⌘⇧H / ⌘⇧L / ⌘⌥1-3 / ⌘F）

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, window?.firstResponder === self else {
            return super.performKeyEquivalent(with: event)
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""

        if key == "z", isEditable, !hasMarkedText(), let editingSession,
           flags == .command || flags == [.command, .shift] {
            editingSession.performHistoryStep(redo: flags.contains(.shift))
            return true
        }

        if key == "f" && flags == .command {
            performTextFinderAction(NSTextFinder.Action.showFindInterface)
            return true
        }
        if key == "f" && flags == [.command, .option] {
            performTextFinderAction(NSTextFinder.Action.showReplaceInterface)
            return true
        }

        guard isEditable else { return super.performKeyEquivalent(with: event) }

        if flags == .command {
            switch key {
            case "b":
                toggleInlineWrap("**")
                return true
            case "i":
                toggleInlineWrap("*")
                return true
            case "e":
                toggleInlineWrap("`")
                return true
            default:
                break
            }
        }

        if flags == [.command, .shift] {
            switch key {
            case "x":
                toggleInlineWrap("~~")
                return true
            case "h":
                toggleInlineWrap("==")
                return true
            case "l":
                toggleCurrentLineTaskCheckbox()
                return true
            default:
                break
            }
        }

        if flags == [.command, .option] {
            switch key {
            case "1": toggleLineHeading(level: 1); return true
            case "2": toggleLineHeading(level: 2); return true
            case "3": toggleLineHeading(level: 3); return true
            case "0": toggleLineHeading(level: 0); return true
            default: break
            }
        }

        return super.performKeyEquivalent(with: event)
    }

    private func performTextFinderAction(_ action: NSTextFinder.Action) {
        let item = NSMenuItem()
        item.tag = action.rawValue
        performFindPanelAction(item)
    }

    // MARK: - 键盘交互（浮窗补全导航、⌘↩、智能列表续行、Tab 缩进、选中智能包裹）

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        // 1. `/` 斜杠菜单或 `[[`/`#` 自动补全键盘导航
        if isFloatingPickerActive && !hasMarkedText() {
            switch event.keyCode {
            case 126: // Up
                onPickerNavigate?(-1)
                return
            case 125: // Down
                onPickerNavigate?(1)
                return
            case 36, 76: // Return / Enter
                onPickerCommit?()
                return
            case 53: // Escape
                onPickerDismiss?()
                return
            default:
                break
            }
        }

        // 1.5 行内幽灵字快捷键（⌥Tab 手动触发 · Tab 接受全部 · ⌘→ 逐句接受 · Esc 忽略）
        if isEditable && !hasMarkedText() {
            if event.keyCode == 48 && flags == .option {
                onRequestManualCompletion?()
                return
            }
            if hasActiveGhostText {
                if event.keyCode == 48 && flags.isEmpty {
                    acceptFullGhostText()
                    return
                }
                if event.keyCode == 124 && flags == .command {
                    acceptNextGhostClause()
                    return
                }
                if event.keyCode == 53 && flags.isEmpty {
                    clearGhostText()
                    return
                }
            }
        }

        // 2. ⌘↩ 快速提交 / 保存
        if flags.contains(.command) && (event.keyCode == 36 || event.keyCode == 76) {
            if let onCommandEnter {
                onCommandEnter()
                return
            }
        }

        // 2.5 W2 高频行编辑快捷键：⌥↑ / ⌥↓ 上下移动当前行，⌘⇧D 向下复制当前行
        if isEditable && !hasMarkedText() {
            if flags == .option && (event.keyCode == 126 || event.keyCode == 125) {
                if moveCurrentLine(up: event.keyCode == 126) {
                    return
                }
            }
            if flags == [.command, .shift],
               event.charactersIgnoringModifiers?.lowercased() == "d" {
                if duplicateCurrentLine() {
                    return
                }
            }
        }

        // 3. 智能列表 / 待办 / 引用 / 表格续行（避让中文输入法组词态）
        if isEditable && !hasMarkedText() && flags.isEmpty && (event.keyCode == 36 || event.keyCode == 76) {
            if handleSmartReturn() {
                return
            }
        }

        // 4. Tab / ⇧Tab：优先表格单元格跳转，其次列表缩进与反缩进
        if isEditable && !hasMarkedText() && event.keyCode == 48 {
            if flags.isEmpty && handleTableTabNavigation(backward: false) {
                return
            }
            if flags == .shift && handleTableTabNavigation(backward: true) {
                return
            }
            if flags.isEmpty && handleListIndent(outdent: false) {
                return
            }
            if flags == .shift && handleListIndent(outdent: true) {
                return
            }
        }

        // 4.5 成对符号空对 Backspace 同步删除
        if isEditable && !hasMarkedText() && flags.isEmpty && event.keyCode == 51 && selectedRange().length == 0 {
            if handleEmptyPairBackspace() {
                return
            }
        }

        // 5. 选中文字时的智能配对包裹 & 无选中时的成对符号自动闭合
        if isEditable && !hasMarkedText(),
           !flags.contains(.command), !flags.contains(.control), !flags.contains(.option),
           let chars = event.characters, chars.count == 1 {
            if selectedRange().length > 0 {
                let pairs: [String: (String, String)] = [
                    "*": ("*", "*"),
                    "`": ("`", "`"),
                    "~": ("~~", "~~"),
                    "=": ("==", "=="),
                    "(": ("(", ")"),
                    "[": ("[", "]"),
                    "\"": ("\"", "\""),
                    "“": ("“", "”")
                ]
                if let (open, close) = pairs[chars] {
                    wrapSelection(open: open, close: close)
                    return
                }
            } else if handleAutoClosePair(chars) {
                return
            }
        }

        super.keyDown(with: event)
    }

    private func handleSmartReturn() -> Bool {
        let sel = selectedRange()
        guard sel.length == 0 else { return false }
        let ns = string as NSString
        guard sel.location <= ns.length else { return false }

        let lineRange = ns.lineRange(for: NSRange(location: sel.location, length: 0))
        let rawLine = ns.substring(with: lineRange)
        let lineNoNewline = rawLine.trimmingCharacters(in: CharacterSet.newlines)
        let lineNS = lineNoNewline as NSString
        let matchRange = NSRange(location: 0, length: lineNS.length)
        let offsetInLine = sel.location - lineRange.location

        if let m = Self.taskLineRegex.firstMatch(in: lineNoNewline, range: matchRange) {
            let indent = lineNS.substring(with: m.range(at: 1))
            let bullet = lineNS.substring(with: m.range(at: 2))
            let body = lineNS.substring(with: m.range(at: 5)).trimmingCharacters(in: .whitespaces)
            guard offsetInLine >= m.range(at: 5).location else { return false }
            if body.isEmpty {
                replaceTextWithUndo(in: NSRange(location: lineRange.location, length: lineNS.length), with: "")
                return true
            }
            replaceTextWithUndo(in: sel, with: "\n\(indent)\(bullet) [ ] ")
            return true
        }

        if let m = Self.bulletLineRegex.firstMatch(in: lineNoNewline, range: matchRange) {
            let indent = lineNS.substring(with: m.range(at: 1))
            let bullet = lineNS.substring(with: m.range(at: 2))
            let body = lineNS.substring(with: m.range(at: 4)).trimmingCharacters(in: .whitespaces)
            guard offsetInLine >= m.range(at: 4).location else { return false }
            if body.isEmpty {
                replaceTextWithUndo(in: NSRange(location: lineRange.location, length: lineNS.length), with: "")
                return true
            }
            replaceTextWithUndo(in: sel, with: "\n\(indent)\(bullet) ")
            return true
        }

        if let m = Self.orderedLineRegex.firstMatch(in: lineNoNewline, range: matchRange) {
            let indent = lineNS.substring(with: m.range(at: 1))
            let num = Int(lineNS.substring(with: m.range(at: 2))) ?? 1
            let body = lineNS.substring(with: m.range(at: 4)).trimmingCharacters(in: .whitespaces)
            guard offsetInLine >= m.range(at: 4).location else { return false }
            if body.isEmpty {
                replaceTextWithUndo(in: NSRange(location: lineRange.location, length: lineNS.length), with: "")
                return true
            }
            replaceTextWithUndo(in: sel, with: "\n\(indent)\(num + 1). ")
            return true
        }

        if let m = Self.quoteLineRegex.firstMatch(in: lineNoNewline, range: matchRange) {
            let indent = lineNS.substring(with: m.range(at: 1))
            let body = lineNS.substring(with: m.range(at: 3)).trimmingCharacters(in: .whitespaces)
            guard offsetInLine >= m.range(at: 3).location else { return false }
            if body.isEmpty {
                replaceTextWithUndo(in: NSRange(location: lineRange.location, length: lineNS.length), with: "")
                return true
            }
            replaceTextWithUndo(in: sel, with: "\n\(indent)> ")
            return true
        }

        // W3: Markdown 表格行末尾回车自动续增同列数新行，并将光标放入首格
        let trimmedTable = lineNoNewline.trimmingCharacters(in: .whitespaces)
        if trimmedTable.hasPrefix("|"), trimmedTable.hasSuffix("|"),
           offsetInLine >= lineNS.length {
            let pipeCount = trimmedTable.filter { $0 == "|" }.count
            let colCount = max(1, pipeCount - 1)
            let emptyRow = "\n|" + String(repeating: "  |", count: colCount)
            replaceTextWithUndo(in: sel, with: emptyRow)
            setSelectedRange(NSRange(location: sel.location + 3, length: 0))
            return true
        }

        return false
    }

    // MARK: - W2 & W3：行移动、复制行、成对符号闭合与表格 Tab 跳格

    private func moveCurrentLine(up: Bool) -> Bool {
        let ns = string as NSString
        guard ns.length > 0 else { return false }
        let sel = selectedRange()
        guard sel.length == 0, sel.location <= ns.length else { return false }

        let curRange = ns.lineRange(for: NSRange(location: sel.location, length: 0))
        let offsetInLine = sel.location - curRange.location

        if up {
            guard curRange.location > 0 else { return false }
            let prevRange = ns.lineRange(for: NSRange(location: curRange.location - 1, length: 0))
            let curLine = ns.substring(with: curRange)
            let prevLine = ns.substring(with: prevRange)
            let combined = NSRange(location: prevRange.location, length: prevRange.length + curRange.length)
            let curClean = curLine.trimmingCharacters(in: .newlines)
            let prevClean = prevLine.trimmingCharacters(in: .newlines)
            let trailingNL = curLine.hasSuffix("\n") ? "\n" : ""
            let swapped = "\(curClean)\n\(prevClean)\(trailingNL)"
            replaceTextWithUndo(in: combined, with: swapped)
            let newLoc = prevRange.location + min(offsetInLine, (curClean as NSString).length)
            setSelectedRange(NSRange(location: newLoc, length: 0))
            return true
        } else {
            let nextStart = NSMaxRange(curRange)
            guard nextStart < ns.length else { return false }
            let nextRange = ns.lineRange(for: NSRange(location: nextStart, length: 0))
            let curLine = ns.substring(with: curRange)
            let nextLine = ns.substring(with: nextRange)
            let combined = NSRange(location: curRange.location, length: curRange.length + nextRange.length)
            let curClean = curLine.trimmingCharacters(in: .newlines)
            let nextClean = nextLine.trimmingCharacters(in: .newlines)
            let trailingNL = nextLine.hasSuffix("\n") ? "\n" : ""
            let swapped = "\(nextClean)\n\(curClean)\(trailingNL)"
            replaceTextWithUndo(in: combined, with: swapped)
            let newLoc = curRange.location + (nextClean as NSString).length + 1 + min(offsetInLine, (curClean as NSString).length)
            setSelectedRange(NSRange(location: newLoc, length: 0))
            return true
        }
    }

    private func duplicateCurrentLine() -> Bool {
        let ns = string as NSString
        let sel = selectedRange()
        guard sel.location <= ns.length else { return false }
        let curRange = ns.lineRange(for: NSRange(location: sel.location, length: 0))
        let curLine = ns.substring(with: curRange)
        let curClean = curLine.trimmingCharacters(in: .newlines)
        let offsetInLine = sel.location - curRange.location
        let insertLoc = curRange.location + (curClean as NSString).length
        replaceTextWithUndo(in: NSRange(location: insertLoc, length: 0), with: "\n\(curClean)")
        let newLoc = insertLoc + 1 + min(offsetInLine, (curClean as NSString).length)
        setSelectedRange(NSRange(location: newLoc, length: 0))
        return true
    }

    private func handleAutoClosePair(_ char: String) -> Bool {
        let autoPairs: [String: String] = [
            "(": ")",
            "[": "]",
            "\"": "\"",
            "`": "`",
            "「": "」"
        ]
        guard let closing = autoPairs[char] else { return false }
        let sel = selectedRange()
        let ns = string as NSString
        guard sel.length == 0, sel.location <= ns.length else { return false }

        if sel.location < ns.length {
            let nextRange = ns.rangeOfComposedCharacterSequence(at: sel.location)
            let nextStr = ns.substring(with: nextRange)
            if let scalar = nextStr.unicodeScalars.first,
               InlineCompletionEngine.isWordContinuationScalar(scalar) {
                return false
            }
        }
        replaceTextWithUndo(in: sel, with: "\(char)\(closing)")
        setSelectedRange(NSRange(location: sel.location + (char as NSString).length, length: 0))
        return true
    }

    private func handleEmptyPairBackspace() -> Bool {
        let sel = selectedRange()
        let ns = string as NSString
        guard sel.length == 0, sel.location > 0, sel.location < ns.length else { return false }
        let pairStr = ns.substring(with: NSRange(location: sel.location - 1, length: 2))
        let emptyPairs: Set<String> = ["()", "[]", "\"\"", "``", "「」"]
        guard emptyPairs.contains(pairStr) else { return false }
        replaceTextWithUndo(in: NSRange(location: sel.location - 1, length: 2), with: "")
        setSelectedRange(NSRange(location: sel.location - 1, length: 0))
        return true
    }

    private func handleTableTabNavigation(backward: Bool) -> Bool {
        let ns = string as NSString
        let sel = selectedRange()
        guard sel.location <= ns.length else { return false }
        let lineRange = ns.lineRange(for: NSRange(location: sel.location, length: 0))
        let rawLine = ns.substring(with: lineRange)
        let lineNoNL = rawLine.trimmingCharacters(in: .newlines)
        let trimmed = lineNoNL.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("|") else { return false }

        let lineNS = lineNoNL as NSString
        var pipeOffsets: [Int] = []
        for i in 0..<lineNS.length where lineNS.character(at: i) == 0x7C {
            pipeOffsets.append(lineRange.location + i)
        }
        guard pipeOffsets.count >= 2 else { return false }

        var cells: [NSRange] = []
        for i in 0..<(pipeOffsets.count - 1) {
            let start = pipeOffsets[i] + 1
            let end = pipeOffsets[i + 1]
            guard end >= start else { continue }
            var cStart = start
            var cEnd = end
            while cStart < cEnd && ns.character(at: cStart) == 0x20 { cStart += 1 }
            while cEnd > cStart && ns.character(at: cEnd - 1) == 0x20 { cEnd -= 1 }
            if cStart == cEnd {
                let mid = min(start + 1, end)
                cells.append(NSRange(location: mid, length: 0))
            } else {
                cells.append(NSRange(location: cStart, length: cEnd - cStart))
            }
        }
        guard !cells.isEmpty else { return false }

        let caret = sel.location
        let currentIdx = cells.lastIndex(where: { caret >= $0.location }) ?? 0
        let targetIdx = backward
            ? max(0, currentIdx - 1)
            : min(cells.count - 1, currentIdx + 1)

        if targetIdx == currentIdx && !backward {
            let nextStart = NSMaxRange(lineRange)
            if nextStart < ns.length {
                let nextLineRange = ns.lineRange(for: NSRange(location: nextStart, length: 0))
                if ns.substring(with: nextLineRange).trimmingCharacters(in: .whitespaces).hasPrefix("|") {
                    setSelectedRange(NSRange(location: nextLineRange.location, length: 0))
                    return handleTableTabNavigation(backward: false)
                }
            }
        }
        setSelectedRange(cells[targetIdx])
        return true
    }

    private func handleListIndent(outdent: Bool) -> Bool {
        let sel = selectedRange()
        let ns = string as NSString
        guard sel.location <= ns.length else { return false }
        let lineRange = ns.lineRange(for: NSRange(location: sel.location, length: 0))
        let line = ns.substring(with: lineRange)
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        let isListLine = trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ")
            || (trimmed.first?.isNumber == true && trimmed.contains(". "))
        guard isListLine else { return false }

        if outdent {
            if line.hasPrefix("  ") {
                replaceTextWithUndo(in: NSRange(location: lineRange.location, length: 2), with: "")
                setSelectedRange(NSRange(location: max(lineRange.location, sel.location - 2), length: sel.length))
                return true
            } else if line.hasPrefix("\t") {
                replaceTextWithUndo(in: NSRange(location: lineRange.location, length: 1), with: "")
                setSelectedRange(NSRange(location: max(lineRange.location, sel.location - 1), length: sel.length))
                return true
            }
            return true
        } else {
            replaceTextWithUndo(in: NSRange(location: lineRange.location, length: 0), with: "  ")
            setSelectedRange(NSRange(location: sel.location + 2, length: sel.length))
            return true
        }
    }
}
