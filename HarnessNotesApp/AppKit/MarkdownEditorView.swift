import AppKit
import HarnessCore
import SwiftUI

/// 编辑器指令控制器：让 SwiftUI 悬浮菜单（/ 斜杠命令、[[ 引用补全、# 标签补全、选中格式条、大纲跳转）直接操作底层 NSTextView
@MainActor
final class MarkdownEditorController: ObservableObject {
    weak var textView: HarnessTextView?

    func toggleWrap(_ marker: String) {
        textView?.toggleInlineWrap(marker)
    }

    func toggleHeading(level: Int) {
        textView?.toggleLineHeading(level: level)
    }

    func toggleTaskCheckbox() {
        textView?.toggleCurrentLineTaskCheckbox()
    }

    func insertSnippet(_ snippet: String, replaceRange: NSRange, cursorBackOffset: Int = 0) {
        textView?.applySnippetInsertion(snippet: snippet, replaceRange: replaceRange, cursorBackOffset: cursorBackOffset)
    }

    func scrollToCharacterOffset(_ offset: Int) {
        textView?.jumpToCharacterOffset(offset)
    }

    func focus() {
        guard let textView else { return }
        textView.window?.makeFirstResponder(textView)
    }
}

/// 统一原生 Markdown 写作编辑器（Phase A + Phase B）
/// - 智能列表/待办/引用续行、`Tab`/`⇧Tab` 列表缩进、格式化快捷键与选中包裹
/// - 原生文内查找替换（⌘F / ⌥⌘F）、可点击待办与 ⌘+点击打开链接 / `[[双向引用]]`
/// - 非当前行自动隐藏 Markdown 语法符号（Typora 级 Live Preview）
/// - 段落专注模式、打字机居中滚动、字体风格/字号/版心偏好、浮动大纲目录（TOC）
/// - `/` 斜杠命令面板 + `[[` 笔记引用与 `#` 标签自动补全 + 选中悬浮格式 & AI 工具条 + 内联图片预览画廊
struct MarkdownEditorView: View {
    @Binding var text: String
    var placeholder: String = ""
    var isEditable: Bool = true
    var autoFocus: Bool = false
    var preferences: EditorPreferences = EditorPreferences()
    var completionSettings: CompletionSettings = .default
    var topVerticalInset: CGFloat = 36
    var wikiLinkSuggestions: [(title: String, subtitle: String, isAnchor: Bool)] = []
    var tagSuggestions: [String] = []
    var resolveAssetURL: ((String) -> URL?)? = nil
    var onCommandEnter: (() -> Void)? = nil
    var onImageDataReceived: (@MainActor (Data, String, @escaping @MainActor (String) -> Void) -> Void)? = nil
    var onSelectionAIAction: ((String, SelectionAIAction) -> Void)? = nil
    var onSelectionStatsChange: ((Int) -> Void)? = nil
    var onOpenWikiLink: ((String) -> Void)? = nil
    var onCloseOutline: (() -> Void)? = nil
    var onRequestInlineCompletion: ((_ prefix: String, _ suffix: String, _ manual: Bool, _ onPartial: @escaping @MainActor (String) -> Void) async -> String?)? = nil
    var authorshipTracker: TextAuthorshipTracker = TextAuthorshipTracker()
    var authorshipRevision: Int = 0
    var onAuthorshipChange: ((TextAuthorshipTracker) -> Void)? = nil
    var hideAllSyntax: Bool = false
    var suggestionHighlightRanges: [NSRange] = []
    var focusedSuggestionRange: NSRange? = nil
    var scrollToOffsetRequest: (id: Int, offset: Int)? = nil
    var shouldSuppressAutoCompletion: (() -> Bool)? = nil
    var onGhostActivityChange: ((Bool) -> Void)? = nil

    @StateObject private var controller = MarkdownEditorController()
    @State private var slashState: SlashTriggerState?
    @State private var slashSelectedIndex: Int = 0
    @State private var completionState: InlineCompletionState?
    @State private var completionSelectedIndex: Int = 0
    @State private var bubbleState: SelectionBubbleState?
    @State private var caretOffset: Int = 0
    @State private var lightboxItem: (url: URL, title: String)?

    private var extractedImages: [ExtractedMarkdownImage] {
        guard resolveAssetURL != nil, text.contains("![") else { return [] }
        return MarkdownImageExtractor.extract(from: text)
    }

    private var outlineHeadings: [MarkdownHeadingItem] {
        guard preferences.showOutline else { return [] }
        return MarkdownOutlineExtractor.extract(from: text)
    }

    private var activeOutlineHeadingID: Int? {
        outlineHeadings.last(where: { $0.characterOffset <= caretOffset })?.id ?? outlineHeadings.first?.id
    }

    private var filteredSlashItems: [SlashCommandItem] {
        SlashCommandItem.filtered(by: slashState?.query ?? "")
    }

    private var filteredCompletionItems: [InlineCompletionItem] {
        guard let comp = completionState else { return [] }
        let q = comp.query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch comp.kind {
        case .wikiLink:
            let filtered = wikiLinkSuggestions.filter {
                q.isEmpty || $0.title.lowercased().contains(q)
            }
            return filtered.prefix(10).map { item in
                InlineCompletionItem(
                    id: "wiki:\(item.title)",
                    title: item.title,
                    subtitle: item.subtitle,
                    icon: item.isAnchor ? "doc.text" : "sparkles.rectangle.stack",
                    insertionText: "[[\(item.title)]]"
                )
            }
        case .tag:
            let filtered = tagSuggestions.filter {
                q.isEmpty || $0.lowercased().contains(q)
            }
            return filtered.prefix(10).map { tag in
                InlineCompletionItem(
                    id: "tag:\(tag)",
                    title: "#\(tag)",
                    subtitle: "已有标签",
                    icon: "number",
                    insertionText: "#\(tag) "
                )
            }
        }
    }

    private var hasActiveFloatingPicker: Bool {
        slashState != nil || (completionState != nil && !filteredCompletionItems.isEmpty)
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                if let resolver = resolveAssetURL, !extractedImages.isEmpty {
                    InlineImageGalleryBar(
                        images: extractedImages,
                        resolveAssetURL: resolver,
                        onPreview: { url, title in
                            lightboxItem = (url, title)
                        }
                    )
                }

                GeometryReader { geo in
                    ZStack(alignment: .topLeading) {
                        MarkdownTextViewRepresentable(
                            text: $text,
                            placeholder: placeholder,
                            isEditable: isEditable,
                            autoFocus: autoFocus,
                            preferences: preferences,
                            completionSettings: completionSettings,
                            topVerticalInset: topVerticalInset,
                            controller: controller,
                            isFloatingPickerActive: hasActiveFloatingPicker,
                            onCommandEnter: onCommandEnter,
                            onImageDataReceived: onImageDataReceived,
                            onOpenWikiLink: onOpenWikiLink,
                            onRequestInlineCompletion: onRequestInlineCompletion,
                            onSlashStateChange: { newState in
                                if newState?.query != slashState?.query {
                                    slashSelectedIndex = 0
                                }
                                slashState = newState
                                if newState != nil {
                                    completionState = nil
                                }
                            },
                            onCompletionStateChange: { newComp in
                                if newComp?.query != completionState?.query || newComp?.kind != completionState?.kind {
                                    completionSelectedIndex = 0
                                }
                                completionState = newComp
                            },
                            onPickerNavigate: { delta in
                                navigateActivePicker(by: delta)
                            },
                            onPickerCommit: {
                                commitActivePicker()
                            },
                            onPickerDismiss: {
                                slashState = nil
                                completionState = nil
                            },
                            onSelectionBubbleChange: { newBubble in
                                bubbleState = newBubble
                                onSelectionStatsChange?(newBubble?.selectedText.count ?? 0)
                            },
                            onCaretOffsetChange: { offset in
                                caretOffset = offset
                            },
                            authorshipTracker: authorshipTracker,
                            authorshipRevision: authorshipRevision,
                            onAuthorshipChange: onAuthorshipChange,
                            hideAllSyntax: hideAllSyntax,
                            suggestionHighlightRanges: suggestionHighlightRanges,
                            focusedSuggestionRange: focusedSuggestionRange,
                            scrollToOffsetRequest: scrollToOffsetRequest,
                            shouldSuppressAutoCompletion: shouldSuppressAutoCompletion,
                            onGhostActivityChange: onGhostActivityChange
                        )

                        // 选中悬浮格式与 AI 工具条
                        if isEditable, !hasActiveFloatingPicker, let bubble = bubbleState {
                            let bubbleWidth: CGFloat = onSelectionAIAction != nil ? 336 : 150
                            let x = min(max(14, bubble.anchorRect.midX - bubbleWidth / 2), max(14, geo.size.width - bubbleWidth - 14))
                            let aboveY = bubble.anchorRect.minY - 42
                            let y = aboveY >= 10 ? aboveY : min(geo.size.height - 44, bubble.anchorRect.maxY + 8)

                            SelectionBubbleMenuView(
                                onBold: { controller.toggleWrap("**") },
                                onItalic: { controller.toggleWrap("*") },
                                onCode: { controller.toggleWrap("`") },
                                onHighlight: { controller.toggleWrap("==") },
                                onStrike: { controller.toggleWrap("~~") },
                                onAIAction: onSelectionAIAction.map { handler in
                                    { action in
                                        let selected = bubble.selectedText
                                        bubbleState = nil
                                        handler(selected, action)
                                    }
                                }
                            )
                            .offset(x: x, y: y)
                            .transition(.opacity.combined(with: .scale(scale: 0.96)))
                            .zIndex(20)
                        }

                        // `/` 斜杠命令浮窗
                        if isEditable, let slash = slashState {
                            let menuW: CGFloat = 258
                            let menuH: CGFloat = 270
                            let x = min(max(16, slash.anchorRect.minX), max(16, geo.size.width - menuW - 16))
                            let belowY = slash.anchorRect.maxY + 6
                            let y = (belowY + menuH < geo.size.height) ? belowY : max(12, slash.anchorRect.minY - menuH - 6)

                            SlashCommandPopoverView(
                                items: filteredSlashItems,
                                selectedIndex: min(slashSelectedIndex, max(0, filteredSlashItems.count - 1)),
                                onSelect: { item in
                                    controller.insertSnippet(
                                        item.resolvedSnippet,
                                        replaceRange: slash.replaceRange,
                                        cursorBackOffset: item.cursorBackOffset
                                    )
                                    slashState = nil
                                }
                            )
                            .offset(x: x, y: y)
                            .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .topLeading)))
                            .zIndex(30)
                        }

                        // `[[` 双向引用 & `#` 标签自动补全浮窗
                        if isEditable, slashState == nil, let comp = completionState, !filteredCompletionItems.isEmpty {
                            let menuW: CGFloat = 248
                            let menuH: CGFloat = 230
                            let x = min(max(16, comp.anchorRect.minX), max(16, geo.size.width - menuW - 16))
                            let belowY = comp.anchorRect.maxY + 6
                            let y = (belowY + menuH < geo.size.height) ? belowY : max(12, comp.anchorRect.minY - menuH - 6)

                            InlineCompletionPopoverView(
                                kind: comp.kind,
                                items: filteredCompletionItems,
                                selectedIndex: min(completionSelectedIndex, max(0, filteredCompletionItems.count - 1)),
                                onSelect: { item in
                                    controller.insertSnippet(item.insertionText, replaceRange: comp.replaceRange)
                                    completionState = nil
                                }
                            )
                            .offset(x: x, y: y)
                            .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .topLeading)))
                            .zIndex(28)
                        }
                    }
                    .animation(.easeOut(duration: 0.12), value: slashState != nil)
                    .animation(.easeOut(duration: 0.12), value: completionState != nil)
                    .animation(.easeOut(duration: 0.12), value: bubbleState != nil)
                }
            }

            if preferences.showOutline {
                FloatingOutlineView(
                    headings: outlineHeadings,
                    activeHeadingID: activeOutlineHeadingID,
                    onSelect: { heading in
                        controller.scrollToCharacterOffset(heading.characterOffset)
                    },
                    onClose: {
                        onCloseOutline?()
                    }
                )
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.16), value: preferences.showOutline)
        .sheet(isPresented: Binding(
            get: { lightboxItem != nil },
            set: { if !$0 { lightboxItem = nil } }
        )) {
            if let item = lightboxItem {
                ImageLightboxSheet(url: item.url, title: item.title) {
                    lightboxItem = nil
                }
            }
        }
    }

    private func navigateActivePicker(by delta: Int) {
        if slashState != nil {
            let count = filteredSlashItems.count
            guard count > 0 else { return }
            slashSelectedIndex = (slashSelectedIndex + delta + count) % count
        } else if completionState != nil {
            let count = filteredCompletionItems.count
            guard count > 0 else { return }
            completionSelectedIndex = (completionSelectedIndex + delta + count) % count
        }
    }

    private func commitActivePicker() {
        if let slash = slashState {
            let items = filteredSlashItems
            guard !items.isEmpty else {
                slashState = nil
                return
            }
            let idx = min(max(0, slashSelectedIndex), items.count - 1)
            controller.insertSnippet(
                items[idx].resolvedSnippet,
                replaceRange: slash.replaceRange,
                cursorBackOffset: items[idx].cursorBackOffset
            )
            slashState = nil
        } else if let comp = completionState {
            let items = filteredCompletionItems
            guard !items.isEmpty else {
                completionState = nil
                return
            }
            let idx = min(max(0, completionSelectedIndex), items.count - 1)
            controller.insertSnippet(items[idx].insertionText, replaceRange: comp.replaceRange)
            completionState = nil
        }
    }
}

// MARK: - AppKit NSTextView Representable

private struct MarkdownTextViewRepresentable: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let isEditable: Bool
    let autoFocus: Bool
    let preferences: EditorPreferences
    let completionSettings: CompletionSettings
    let topVerticalInset: CGFloat
    let controller: MarkdownEditorController
    let isFloatingPickerActive: Bool
    let onCommandEnter: (() -> Void)?
    let onImageDataReceived: (@MainActor (Data, String, @escaping @MainActor (String) -> Void) -> Void)?
    let onOpenWikiLink: ((String) -> Void)?
    let onRequestInlineCompletion: ((_ prefix: String, _ suffix: String, _ manual: Bool, _ onPartial: @escaping @MainActor (String) -> Void) async -> String?)?
    let onSlashStateChange: (SlashTriggerState?) -> Void
    let onCompletionStateChange: (InlineCompletionState?) -> Void
    let onPickerNavigate: (Int) -> Void
    let onPickerCommit: () -> Void
    let onPickerDismiss: () -> Void
    let onSelectionBubbleChange: (SelectionBubbleState?) -> Void
    let onCaretOffsetChange: (Int) -> Void
    let authorshipTracker: TextAuthorshipTracker
    let authorshipRevision: Int
    let onAuthorshipChange: ((TextAuthorshipTracker) -> Void)?
    let hideAllSyntax: Bool
    let suggestionHighlightRanges: [NSRange]
    let focusedSuggestionRange: NSRange?
    let scrollToOffsetRequest: (id: Int, offset: Int)?
    let shouldSuppressAutoCompletion: (() -> Bool)?
    let onGhostActivityChange: ((Bool) -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder

        let textView = HarnessTextView()
        textView.delegate = context.coordinator
        textView.placeholderText = placeholder
        textView.topVerticalInset = topVerticalInset
        textView.preferences = preferences
        textView.isEditable = isEditable
        textView.isSelectable = true
        textView.isRichText = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true

        let font = LiveMarkdownStyler.makeBaseFont(
            family: preferences.fontFamily,
            size: CGFloat(preferences.fontSize),
            weight: .regular
        )
        textView.font = font
        textView.textColor = .labelColor
        textView.insertionPointColor = .labelColor
        textView.markedTextAttributes = [
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .foregroundColor: NSColor.labelColor,
            .underlineColor: NSColor.labelColor.withAlphaComponent(0.75)
        ]

        let bodyIndent = LiveMarkdownStyler.bodyLeftIndent(forFontSize: preferences.fontSize)
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 7.5
        style.paragraphSpacing = 8
        style.headIndent = bodyIndent
        style.firstLineHeadIndent = bodyIndent
        textView.defaultParagraphStyle = style
        textView.typingAttributes = [
            .font: font,
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: style
        ]

        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.registerForDraggedTypes([.fileURL, .png, .tiff])
        if #available(macOS 15.1, *) {
            textView.writingToolsBehavior = .complete
        }

        wireCallbacks(on: textView, coordinator: context.coordinator)
        textView.authorshipTracker = authorshipTracker
        textView.authorshipTracker.clamp(to: (text as NSString).length)
        textView.onAuthorshipTrackerChange = onAuthorshipChange
        context.coordinator.lastAuthorshipRevision = authorshipRevision
        controller.textView = textView

        textView.string = text
        LiveMarkdownStyler.apply(
            to: textView,
            preferences: preferences,
            authorshipSpans: textView.authorshipTracker.spans,
            hideAllSyntax: hideAllSyntax,
            suggestionHighlightRanges: suggestionHighlightRanges,
            focusedSuggestionRange: focusedSuggestionRange
        )
        context.coordinator.lastHideAllSyntax = hideAllSyntax
        context.coordinator.lastSuggestionHighlightRanges = suggestionHighlightRanges
        context.coordinator.lastFocusedSuggestionRange = focusedSuggestionRange
        context.coordinator.recordActiveRanges(in: textView)
        scrollView.documentView = textView

        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            context.coordinator,
            selector: #selector(Coordinator.clipViewDidScroll(_:)),
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )

        if autoFocus {
            DispatchQueue.main.async {
                textView.window?.makeFirstResponder(textView)
            }
        }
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? HarnessTextView else { return }

        // 关键保护：中文/日文 IME 正在组词（存在带下划线的拼音 markedText）时，
        // 绝不能覆写 textView.string 或重刷属性，否则会直接打断输入法并抹掉下划线拼音
        if textView.hasMarkedText() {
            textView.updateEditorialInsets(forWidth: scrollView.bounds.width, viewportHeight: scrollView.bounds.height)
            return
        }

        let prefsChanged = textView.preferences != preferences
        let authorshipSyncedFromOutside = context.coordinator.lastAuthorshipRevision != authorshipRevision
        let visualOverlayChanged =
            context.coordinator.lastHideAllSyntax != hideAllSyntax
            || context.coordinator.lastSuggestionHighlightRanges != suggestionHighlightRanges
            || context.coordinator.lastFocusedSuggestionRange != focusedSuggestionRange
        textView.isEditable = isEditable
        textView.placeholderText = placeholder
        textView.topVerticalInset = topVerticalInset
        textView.preferences = preferences
        textView.onAuthorshipTrackerChange = onAuthorshipChange
        textView.onGhostActivityChange = onGhostActivityChange
        controller.textView = textView
        wireCallbacks(on: textView, coordinator: context.coordinator)

        if authorshipSyncedFromOutside {
            context.coordinator.lastAuthorshipRevision = authorshipRevision
            textView.authorshipTracker = authorshipTracker
            textView.authorshipTracker.clamp(to: (text as NSString).length)
        }

        if context.coordinator.lastCommittedString != text, textView.string != text {
            let previous = textView.string
            context.coordinator.lastCommittedString = text
            replacePreservingSelection(in: textView, from: previous, to: text)
            if !authorshipSyncedFromOutside {
                textView.authorshipTracker.applyDiff(oldText: previous, newText: text, source: .human)
                onAuthorshipChange?(textView.authorshipTracker)
            }
            LiveMarkdownStyler.apply(
                to: textView,
                preferences: preferences,
                authorshipSpans: textView.authorshipTracker.spans,
                hideAllSyntax: hideAllSyntax,
                suggestionHighlightRanges: suggestionHighlightRanges,
                focusedSuggestionRange: focusedSuggestionRange
            )
            context.coordinator.lastHideAllSyntax = hideAllSyntax
            context.coordinator.lastSuggestionHighlightRanges = suggestionHighlightRanges
            context.coordinator.lastFocusedSuggestionRange = focusedSuggestionRange
            context.coordinator.recordActiveRanges(in: textView)
            textView.needsDisplay = true
        } else if prefsChanged || authorshipSyncedFromOutside || visualOverlayChanged {
            let font = LiveMarkdownStyler.makeBaseFont(
                family: preferences.fontFamily,
                size: CGFloat(preferences.fontSize),
                weight: .regular
            )
            textView.font = font
            var typing = textView.typingAttributes
            typing[.font] = font
            textView.typingAttributes = typing
            LiveMarkdownStyler.apply(
                to: textView,
                preferences: preferences,
                authorshipSpans: textView.authorshipTracker.spans,
                hideAllSyntax: hideAllSyntax,
                suggestionHighlightRanges: suggestionHighlightRanges,
                focusedSuggestionRange: focusedSuggestionRange
            )
            context.coordinator.lastHideAllSyntax = hideAllSyntax
            context.coordinator.lastSuggestionHighlightRanges = suggestionHighlightRanges
            context.coordinator.lastFocusedSuggestionRange = focusedSuggestionRange
            context.coordinator.recordActiveRanges(in: textView)
            textView.needsDisplay = true
        }

        if let req = scrollToOffsetRequest, req.id != context.coordinator.lastScrollRequestID {
            context.coordinator.lastScrollRequestID = req.id
            let safeOffset = min(max(0, req.offset), (textView.string as NSString).length)
            textView.scrollRangeToVisible(NSRange(location: safeOffset, length: 0))
        }
        textView.updateEditorialInsets(forWidth: scrollView.bounds.width, viewportHeight: scrollView.bounds.height)
    }

    /// 预览侧改动只替换变化区间，避免整篇赋值把光标打回开头。
    private func replacePreservingSelection(in textView: NSTextView, from old: String, to new: String) {
        let oldNS = old as NSString
        let newNS = new as NSString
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
        let changeLength = oldLen - prefix - suffix
        let inserted = newNS.substring(with: NSRange(location: prefix, length: newLen - prefix - suffix))
        let delta = newLen - oldLen
        let selected = textView.selectedRange()

        textView.undoManager?.disableUndoRegistration()
        textView.textStorage?.replaceCharacters(
            in: NSRange(location: prefix, length: changeLength),
            with: inserted
        )
        textView.undoManager?.enableUndoRegistration()

        let editEnd = prefix + changeLength
        let newSelection: NSRange
        if NSMaxRange(selected) <= prefix {
            newSelection = selected
        } else if selected.location >= editEnd {
            let location = min(max(0, selected.location + delta), newLen)
            let length = min(selected.length, max(0, newLen - location))
            newSelection = NSRange(location: location, length: length)
        } else {
            let caret = min(max(0, prefix + changeLength + delta), newLen)
            newSelection = NSRange(location: caret, length: 0)
        }
        textView.setSelectedRange(newSelection)
    }

    private func wireCallbacks(on textView: HarnessTextView, coordinator: Coordinator) {
        textView.onCommandEnter = onCommandEnter
        textView.onImageDataReceived = onImageDataReceived
        textView.onOpenWikiLink = onOpenWikiLink
        textView.isFloatingPickerActive = isFloatingPickerActive
        textView.onPickerNavigate = onPickerNavigate
        textView.onPickerCommit = onPickerCommit
        textView.onPickerDismiss = onPickerDismiss
        textView.onCompositionFinished = { [weak coordinator, weak textView] in
            guard let coordinator, let textView else { return }
            coordinator.syncAfterCompositionEnded(in: textView)
        }
        textView.onRequestManualCompletion = { [weak coordinator, weak textView] in
            guard let coordinator, let textView else { return }
            coordinator.triggerInlineCompletion(in: textView, manual: true)
        }
    }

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
            if parent.preferences.showOutline, caretLoc != lastReportedCaretOffset {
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
            if parent.preferences.showOutline, sel.location != lastReportedCaretOffset {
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
                    lastActiveLineRange = lineRange
                    lastActiveFocusRange = focusRange
                    LiveMarkdownStyler.apply(
                        to: textView,
                        preferences: parent.preferences,
                        activeSelection: safeRange,
                        authorshipSpans: textView.authorshipTracker.spans,
                        hideAllSyntax: parent.hideAllSyntax,
                        suggestionHighlightRanges: parent.suggestionHighlightRanges,
                        focusedSuggestionRange: parent.focusedSuggestionRange
                    )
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

            // 4. 轻量扫描围栏代码块边界：若 dirty 落在某个围栏块内，扩展为重排整个围栏块
            var cursor = 0
            var openFenceStart: Int? = nil
            while cursor < newLen {
                let lineRange = nsNew.lineRange(for: NSRange(location: cursor, length: 0))
                let trimmed = nsNew.substring(with: lineRange).trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.hasPrefix("```") {
                    if let start = openFenceStart {
                        let blockRange = NSRange(location: start, length: NSMaxRange(lineRange) - start)
                        if NSIntersectionRange(dirty, blockRange).length > 0 {
                            dirty = NSUnionRange(dirty, blockRange)
                        }
                        openFenceStart = nil
                    } else {
                        openFenceStart = lineRange.location
                    }
                }
                cursor = NSMaxRange(lineRange)
            }

            // 若存在未闭合围栏且 dirty 位于其后，安全回退全篇重排
            if let unclosedStart = openFenceStart, NSMaxRange(dirty) > unclosedStart {
                return nil
            }

            // 脏区已接近全文时直接走全篇
            if dirty.length >= (newLen * 3) / 4 {
                return nil
            }
            return dirty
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

// MARK: - 原生 AppKit 高级写作 NSTextView

@MainActor
final class HarnessTextView: NSTextView {
    var placeholderText: String = ""
    var preferences: EditorPreferences = EditorPreferences()
    var topVerticalInset: CGFloat = 36
    var authorshipTracker: TextAuthorshipTracker = TextAuthorshipTracker()
    var pendingEditSource: TextAuthorSource?
    var onAuthorshipTrackerChange: ((TextAuthorshipTracker) -> Void)?
    var onCommandEnter: (() -> Void)?
    var onImageDataReceived: (@MainActor (Data, String, @escaping @MainActor (String) -> Void) -> Void)?
    var onOpenWikiLink: ((String) -> Void)?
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

    private static let taskLineRegex = try! NSRegularExpression(pattern: #"^(\s*)([-*])\s+\[([ xX])\](\s*)(.*)$"#)
    private static let bulletLineRegex = try! NSRegularExpression(pattern: #"^(\s*)([-*+])(\s+)(.*)$"#)
    private static let orderedLineRegex = try! NSRegularExpression(pattern: #"^(\s*)(\d+)\.(\s+)(.*)$"#)
    private static let quoteLineRegex = try! NSRegularExpression(pattern: #"^(\s*)>(\s?)(.*)$"#)
    private static let hrLineRegex = try! NSRegularExpression(pattern: #"^\s*(?:---+|\*\*\*+|___+)\s*$"#)
    private static let linkRegex = try! NSRegularExpression(pattern: #"(?<!!)\[([^\]]+)\]\((https?://[^)\s]+)\)"#)
    private static let wikiLinkRegex = try! NSRegularExpression(pattern: #"\[\[([^\[\]\n]+?)\]\]"#)
    private static let bareURLRegex = try! NSRegularExpression(pattern: #"https?://[^\s\)\]>]+"#)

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

    // MARK: - 快捷键与格式化（⌘B / ⌘I / ⌘E / ⌘⇧X / ⌘⇧H / ⌘⇧L / ⌘⌥1-3 / ⌘F）

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, window?.firstResponder === self else {
            return super.performKeyEquivalent(with: event)
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""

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

    private func replaceTextWithUndo(in range: NSRange, with replacement: String) {
        if shouldChangeText(in: range, replacementString: replacement) {
            textStorage?.replaceCharacters(in: range, with: replacement)
            didChangeText()
        }
    }

    // MARK: - 鼠标交互（点击勾选待办 + ⌘点击打开链接 / 双向引用）

    override func mouseDown(with event: NSEvent) {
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
