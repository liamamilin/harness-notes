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
    /// 只读（`isEditable == false`）时双击正文的回调；为 nil 时保持 NSTextView 原生双击选词
    var onReadOnlyDoubleClick: (() -> Void)? = nil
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
    var onSourceCaretChange: ((Int) -> Void)? = nil
    var restoreCaretRequest: (id: UUID, offset: Int)? = nil
    var editingSession: VisualEditSession? = nil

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
                            onReadOnlyDoubleClick: onReadOnlyDoubleClick,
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
                                if preferences.showOutline { caretOffset = offset }
                                onSourceCaretChange?(offset)
                            },
                            authorshipTracker: authorshipTracker,
                            authorshipRevision: authorshipRevision,
                            onAuthorshipChange: onAuthorshipChange,
                            hideAllSyntax: hideAllSyntax,
                            suggestionHighlightRanges: suggestionHighlightRanges,
                            focusedSuggestionRange: focusedSuggestionRange,
                            scrollToOffsetRequest: scrollToOffsetRequest,
                            shouldSuppressAutoCompletion: shouldSuppressAutoCompletion,
                            onGhostActivityChange: onGhostActivityChange,
                            restoreCaretRequest: restoreCaretRequest,
                            editingSession: editingSession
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

struct MarkdownTextViewRepresentable: NSViewRepresentable {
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
    let onReadOnlyDoubleClick: (() -> Void)?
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
    let restoreCaretRequest: (id: UUID, offset: Int)?
    let editingSession: VisualEditSession?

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
        textView.editingSession = editingSession
        editingSession?.connectDocument($text)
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

        context.coordinator.lastCommittedString = text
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
        editingSession?.connectDocument($text)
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
        if let request = restoreCaretRequest, request.id != context.coordinator.lastCaretRequestID {
            context.coordinator.lastCaretRequestID = request.id
            let offset = min(max(0, request.offset), (textView.string as NSString).length)
            let caret = NSRange(location: offset, length: 0)
            textView.setSelectedRange(caret)
            textView.scrollRangeToVisible(caret)
            if autoFocus, textView.window?.firstResponder !== textView {
                textView.window?.makeFirstResponder(textView)
            }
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
        textView.onReadOnlyDoubleClick = onReadOnlyDoubleClick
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
}
