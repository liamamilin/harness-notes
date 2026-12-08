import AppKit
import HarnessCore
import SwiftUI

extension HarnessTextView {
    // MARK: - 格式化编辑原语（全 Undo 兼容）

    func toggleInlineWrap(_ marker: String) {
        guard isEditable else { return }
        let sel = selectedRange()
        let ns = string as NSString
        let markerLen = (marker as NSString).length

        if sel.length == 0 {
            replaceTextWithUndo(in: sel, with: "\(marker)\(marker)")
            setSelectedRange(NSRange(location: sel.location + markerLen, length: 0))
            return
        }

        if sel.location >= markerLen && NSMaxRange(sel) + markerLen <= ns.length {
            let before = ns.substring(with: NSRange(location: sel.location - markerLen, length: markerLen))
            let after = ns.substring(with: NSRange(location: NSMaxRange(sel), length: markerLen))
            if before == marker && after == marker {
                let selected = ns.substring(with: sel)
                let expanded = NSRange(location: sel.location - markerLen, length: sel.length + markerLen * 2)
                replaceTextWithUndo(in: expanded, with: selected)
                setSelectedRange(NSRange(location: sel.location - markerLen, length: sel.length))
                return
            }
        }

        let selected = ns.substring(with: sel)
        if selected.hasPrefix(marker) && selected.hasSuffix(marker) && selected.count >= marker.count * 2 {
            let inner = String(selected.dropFirst(marker.count).dropLast(marker.count))
            replaceTextWithUndo(in: sel, with: inner)
            setSelectedRange(NSRange(location: sel.location, length: (inner as NSString).length))
        } else {
            let wrapped = "\(marker)\(selected)\(marker)"
            replaceTextWithUndo(in: sel, with: wrapped)
            setSelectedRange(NSRange(location: sel.location + markerLen, length: sel.length))
        }
    }

    func wrapSelection(open: String, close: String) {
        let sel = selectedRange()
        let ns = string as NSString
        let selected = ns.substring(with: sel)
        let wrapped = "\(open)\(selected)\(close)"
        replaceTextWithUndo(in: sel, with: wrapped)
        setSelectedRange(NSRange(location: sel.location + (open as NSString).length, length: sel.length))
    }

    func toggleLineHeading(level: Int) {
        guard isEditable else { return }
        let sel = selectedRange()
        let ns = string as NSString
        let lineRange = ns.lineRange(for: NSRange(location: min(sel.location, ns.length), length: 0))
        let line = ns.substring(with: lineRange)
        let hasNewline = line.hasSuffix("\n")
        let body = hasNewline ? String(line.dropLast()) : line

        var stripped = body
        while stripped.hasPrefix("#") {
            stripped.removeFirst()
        }
        stripped = stripped.trimmingCharacters(in: .whitespaces)

        let targetPrefix = level > 0 ? String(repeating: "#", count: level) + " " : ""
        let alreadySame = level > 0 && body.hasPrefix(targetPrefix)
        let updatedBody = alreadySame ? stripped : "\(targetPrefix)\(stripped)"
        let replacement = hasNewline ? "\(updatedBody)\n" : updatedBody

        replaceTextWithUndo(in: lineRange, with: replacement)
        setSelectedRange(NSRange(location: lineRange.location + (updatedBody as NSString).length, length: 0))
    }

    func toggleCurrentLineTaskCheckbox() {
        guard isEditable else { return }
        let sel = selectedRange()
        let ns = string as NSString
        let lineRange = ns.lineRange(for: NSRange(location: min(sel.location, ns.length), length: 0))
        let line = ns.substring(with: lineRange)
        let hasNewline = line.hasSuffix("\n")
        let body = hasNewline ? String(line.dropLast()) : line
        let bodyNS = body as NSString

        let newBody: String
        if let m = Self.taskLineRegex.firstMatch(in: body, range: NSRange(location: 0, length: bodyNS.length)) {
            let indent = bodyNS.substring(with: m.range(at: 1))
            let bullet = bodyNS.substring(with: m.range(at: 2))
            let state = bodyNS.substring(with: m.range(at: 3))
            let rest = bodyNS.substring(with: m.range(at: 5))
            let toggled = state == " " ? "x" : " "
            newBody = "\(indent)\(bullet) [\(toggled)] \(rest)"
        } else {
            let trimmed = body.trimmingCharacters(in: .whitespaces)
            newBody = "- [ ] \(trimmed)"
        }

        let replacement = hasNewline ? "\(newBody)\n" : newBody
        replaceTextWithUndo(in: lineRange, with: replacement)
        setSelectedRange(NSRange(location: lineRange.location + (newBody as NSString).length, length: 0))
    }

    func applySnippetInsertion(snippet: String, replaceRange: NSRange, cursorBackOffset: Int) {
        guard isEditable else { return }
        let ns = string as NSString
        guard NSMaxRange(replaceRange) <= ns.length else { return }
        replaceTextWithUndo(in: replaceRange, with: snippet)
        let endLoc = replaceRange.location + (snippet as NSString).length
        let targetLoc = max(replaceRange.location, endLoc - cursorBackOffset)
        setSelectedRange(NSRange(location: targetLoc, length: 0))
    }

    func replaceTextWithUndo(in range: NSRange, with replacement: String) {
        if shouldChangeText(in: range, replacementString: replacement) {
            textStorage?.replaceCharacters(in: range, with: replacement)
            didChangeText()
        }
    }

    // MARK: - 鼠标交互（点击勾选待办 + ⌘点击打开链接 / 双向引用）

    override func mouseDown(with event: NSEvent) {
        if !isEditable,
           event.clickCount == 2,
           !event.modifierFlags.contains(.command),
           let onReadOnlyDoubleClick {
            onReadOnlyDoubleClick()
            return
        }

        let pointInView = convert(event.locationInWindow, from: nil)
        let pointInContainer = NSPoint(
            x: pointInView.x - textContainerOrigin.x,
            y: pointInView.y - textContainerOrigin.y
        )

        if let layoutManager, let textContainer {
            var fraction: CGFloat = 0
            let charIndex = layoutManager.characterIndex(
                for: pointInContainer,
                in: textContainer,
                fractionOfDistanceBetweenInsertionPoints: &fraction
            )
            let ns = string as NSString
            if charIndex < ns.length {
                if event.modifierFlags.contains(.command) {
                    if let wikiTitle = wikiLinkAtCharacterIndex(charIndex, in: ns) {
                        onOpenWikiLink?(wikiTitle)
                        return
                    }
                    if let url = urlAtCharacterIndex(charIndex, in: ns) {
                        NSWorkspace.shared.open(url)
                        return
                    }
                }

                if isEditable && toggleCheckboxIfClicked(at: charIndex, in: ns) {
                    return
                }
            }
        }

        super.mouseDown(with: event)
    }

    private func toggleCheckboxIfClicked(at charIndex: Int, in ns: NSString) -> Bool {
        let lineRange = ns.lineRange(for: NSRange(location: charIndex, length: 0))
        let line = ns.substring(with: lineRange)
        let lineNS = line as NSString
        guard let m = Self.taskLineRegex.firstMatch(in: line, range: NSRange(location: 0, length: lineNS.length)) else {
            return false
        }
        let bracketEnd = m.range(at: 3).location + 2
        let offset = charIndex - lineRange.location
        guard offset >= m.range(at: 2).location && offset <= bracketEnd else {
            return false
        }
        let stateRange = NSRange(location: lineRange.location + m.range(at: 3).location, length: 1)
        let current = ns.substring(with: stateRange)
        let next = current == " " ? "x" : " "
        replaceTextWithUndo(in: stateRange, with: next)
        return true
    }

    private func wikiLinkAtCharacterIndex(_ charIndex: Int, in ns: NSString) -> String? {
        let lineRange = ns.lineRange(for: NSRange(location: charIndex, length: 0))
        let line = ns.substring(with: lineRange)
        let offset = charIndex - lineRange.location
        let lineNS = line as NSString
        for m in Self.wikiLinkRegex.matches(in: line, range: NSRange(location: 0, length: lineNS.length)) {
            if NSLocationInRange(offset, m.range) {
                return lineNS.substring(with: m.range(at: 1))
            }
        }
        return nil
    }

    private func urlAtCharacterIndex(_ charIndex: Int, in ns: NSString) -> URL? {
        let lineRange = ns.lineRange(for: NSRange(location: charIndex, length: 0))
        let line = ns.substring(with: lineRange)
        let offset = charIndex - lineRange.location
        let lineNS = line as NSString
        let searchRange = NSRange(location: 0, length: lineNS.length)

        for m in Self.linkRegex.matches(in: line, range: searchRange) {
            if NSLocationInRange(offset, m.range) {
                return URL(string: lineNS.substring(with: m.range(at: 2)))
            }
        }
        for m in Self.bareURLRegex.matches(in: line, range: searchRange) {
            if NSLocationInRange(offset, m.range) {
                return URL(string: lineNS.substring(with: m.range))
            }
        }
        return nil
    }

    // MARK: - 粘贴与拖拽

    override func paste(_ sender: Any?) {
        if handleImagePasteboard(NSPasteboard.general) {
            return
        }
        pendingEditSource = .pasted
        defer { pendingEditSource = nil }
        if isEditable,
           selectedRange().length > 0,
           let raw = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
           (raw.hasPrefix("http://") || raw.hasPrefix("https://")),
           !raw.contains(where: { $0.isWhitespace }),
           URL(string: raw) != nil {
            let sel = selectedRange()
            let selected = (string as NSString).substring(with: sel)
            let linked = "[\(selected)](\(raw))"
            replaceTextWithUndo(in: sel, with: linked)
            setSelectedRange(NSRange(location: sel.location + (linked as NSString).length, length: 0))
            return
        }
        // 粘贴网页富文本 HTML 时自动清洗为干净 Markdown（保留 ⌥⇧⌘V 纯文本粘贴逃生口）
        if isEditable,
           let html = NSPasteboard.general.string(forType: .html),
           !html.isEmpty {
            let lower = html.lowercased()
            let hasRichStructure = lower.contains("<a ") || lower.contains("<strong") || lower.contains("<b ")
                || lower.contains("<b>") || lower.contains("<h1") || lower.contains("<h2")
                || lower.contains("<h3") || lower.contains("<li") || lower.contains("<blockquote")
                || lower.contains("<pre")
            let plain = NSPasteboard.general.string(forType: .string) ?? ""
            // 若原纯文本本身已是 Markdown（例如从编辑器/IDE复制的源码），不二次转换
            let looksLikeMarkdown = plain.contains("```") || plain.contains("## ") || plain.contains("](")
            if hasRichStructure && !looksLikeMarkdown {
                let converted = MarkdownInlinePatcher.htmlToMarkdown(html)
                if !converted.isEmpty {
                    let sel = selectedRange()
                    replaceTextWithUndo(in: sel, with: converted)
                    setSelectedRange(NSRange(location: sel.location + (converted as NSString).length, length: 0))
                    return
                }
            }
        }
        super.paste(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        if handleImagePasteboard(sender.draggingPasteboard) {
            return true
        }
        return super.performDragOperation(sender)
    }

    private func handleImagePasteboard(_ pb: NSPasteboard) -> Bool {
        guard isEditable, let handler = onImageDataReceived else { return false }

        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            let imageExts: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "tiff"]
            let imageURLs = urls.filter { imageExts.contains($0.pathExtension.lowercased()) }
            if !imageURLs.isEmpty {
                for url in imageURLs {
                    if let data = try? Data(contentsOf: url) {
                        handler(data, url.pathExtension.lowercased()) { [weak self] snippet in
                            self?.insertText(snippet, replacementRange: self?.selectedRange() ?? NSRange(location: 0, length: 0))
                            self?.didChangeText()
                        }
                    }
                }
                return true
            }
        }

        let hasPlainText = pb.string(forType: .string)?.isEmpty == false
        if !hasPlainText {
            if let png = pb.data(forType: .png) {
                handler(png, "png") { [weak self] snippet in
                    self?.insertText(snippet, replacementRange: self?.selectedRange() ?? NSRange(location: 0, length: 0))
                    self?.didChangeText()
                }
                return true
            }
            if let tiff = pb.data(forType: .tiff),
               let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                handler(png, "png") { [weak self] snippet in
                    self?.insertText(snippet, replacementRange: self?.selectedRange() ?? NSRange(location: 0, length: 0))
                    self?.didChangeText()
                }
                return true
            }
        }
        return false
    }
}
