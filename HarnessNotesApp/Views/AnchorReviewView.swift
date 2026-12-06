import HarnessCore
import SwiftUI

/// 受保护笔记纸张 + 原文旁侧修改建议（Google Docs 风格） + 笔记版本历史（File History）
/// - 打开笔记始终留在编辑态，不卸载编辑器、不丢光标
/// - 有待审建议时在正文对应段落轻高亮，同时在纸张右侧贴出建议卡片（支持逐条接受 / 编辑后再接受 / 拒绝、⌥↑/⌥↓ 跳转）
/// - 「阅读」在同一张纸张上收起全部 Markdown 语法符号；「分屏预览」收入右上角菜单
struct AnchorReviewView: View {
    @Bindable var appState: AppState
    @Environment(\.openSettings) private var openSettings
    let anchorID: UUID

    enum SaveState {
        case saved
        case dirty
        case saving
    }

    @State private var isReadingMode: Bool = false
    @State private var showSplitPreview: Bool = false
    @State private var showSuggestionsRail: Bool = true
    @State private var draftContent: String = ""
    @State private var focusedHunkIndex: Int = 0
    @State private var scrollRequestID: Int = 0
    @State private var scrollTargetOffset: Int? = nil
    @State private var showHistorySheet: Bool = false
    @State private var snapshots: [AnchorSnapshot] = []
    @State private var saveState: SaveState = .saved
    @State private var autoSaveTask: Task<Void, Never>?
    @State private var selectedCharCount: Int = 0
    @State private var showAppearancePopover: Bool = false

    private var anchor: AnchorDocument? {
        appState.anchors.first { $0.id == anchorID }
    }

    private var pendingPairs: [(proposal: ChangeProposal, hunk: DiffHunk)] {
        appState.pendingHunks(forAnchor: anchorID)
    }

    private var currentMarkdown: String {
        appState.anchorContents[anchorID] ?? ""
    }

    private var focusedHunkID: UUID? {
        guard !pendingPairs.isEmpty else { return nil }
        let idx = min(max(0, focusedHunkIndex), pendingPairs.count - 1)
        return pendingPairs[idx].hunk.id
    }

    private var hunkRangesByID: [UUID: NSRange] {
        guard !pendingPairs.isEmpty else { return [:] }
        let ns = draftContent as NSString
        var map: [UUID: NSRange] = [:]
        for pair in pendingPairs {
            let orig = pair.hunk.originalText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !orig.isEmpty else { continue }
            let found = ns.range(of: pair.hunk.originalText)
            if found.location != NSNotFound {
                map[pair.hunk.id] = found
            } else {
                let trimmedFound = ns.range(of: orig)
                if trimmedFound.location != NSNotFound {
                    map[pair.hunk.id] = trimmedFound
                }
            }
        }
        return map
    }

    private var suggestionHighlightRanges: [NSRange] {
        pendingPairs.compactMap { hunkRangesByID[$0.hunk.id] }
    }

    private var focusedSuggestionRange: NSRange? {
        guard let id = focusedHunkID else { return nil }
        return hunkRangesByID[id]
    }

    private var scrollToOffsetRequest: (id: Int, offset: Int)? {
        guard let offset = scrollTargetOffset else { return nil }
        return (scrollRequestID, offset)
    }

    private var isSuggestionsRailVisible: Bool {
        !pendingPairs.isEmpty && showSuggestionsRail
    }

    /// 建议栏与大纲共用右侧同一个位置：有待审建议展示时临时让大纲让开，建议栏关掉或处理完后自动回到大纲
    private var effectiveEditorPrefs: EditorPreferences {
        var prefs = appState.editorPrefs
        if isSuggestionsRailVisible {
            prefs.showOutline = false
        }
        return prefs
    }

    var body: some View {
        VStack(spacing: 0) {
            if let anchor {
                topStrip(anchor: anchor)
                Rectangle().fill(HarnessTheme.hairline).frame(height: 1)

                if showSplitPreview {
                    HSplitView {
                        editorWithSuggestionsArea(anchor: anchor)
                            .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
                        ScrollView {
                            RenderedMarkdownBlocks(
                                markdown: draftContent,
                                resolveAssetURL: { appState.resolveAssetURL(for: $0) },
                                onToggleTaskLine: { lineIdx in
                                    toggleAnchorTaskCheckbox(atLine: lineIdx)
                                },
                                onCopyCode: { code in
                                    appState.copyMarkdownToPasteboard(code)
                                },
                                onMarkdownChange: { updated in
                                    draftContent = updated
                                }
                            )
                            .padding(.horizontal, 28)
                            .padding(.vertical, 28)
                            .frame(maxWidth: 860, alignment: .leading)
                            .frame(maxWidth: .infinity)
                        }
                        .background(HarnessTheme.paperBackground)
                        .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else {
                    editorWithSuggestionsArea(anchor: anchor)
                }
            }
        }
        .background(HarnessTheme.paperBackground)
        .sheet(isPresented: $showHistorySheet) {
            AnchorHistorySheet(
                appState: appState,
                anchorID: anchorID,
                title: anchor?.title ?? "版本历史",
                currentContent: draftContent,
                initialSnapshots: snapshots,
                onRestore: { snap in
                    showHistorySheet = false
                    Task { await appState.restoreAnchorSnapshot(anchorID: anchorID, snapshotID: snap.id) }
                },
                onClose: { showHistorySheet = false }
            )
        }
        .onAppear {
            if let pending = appState.pendingAnchorDraft(anchorID: anchorID) {
                draftContent = pending
                saveState = .dirty
            } else {
                draftContent = currentMarkdown
                saveState = .saved
            }
            // 打开笔记始终留在编辑态；有待审建议时展开侧边建议栏（大纲自动临时让开，不改写用户偏好）
            isReadingMode = false
            showSuggestionsRail = !pendingPairs.isEmpty
            appState.activeSuggestionsRailAnchorID = isSuggestionsRailVisible ? anchorID : nil
            appState.scheduleAmbientRelatedNotesRefresh(for: draftContent, excludingAnchorID: anchorID)
        }
        .onDisappear {
            if appState.activeSuggestionsRailAnchorID == anchorID {
                appState.activeSuggestionsRailAnchorID = nil
            }
            autoSaveTask?.cancel()
            let latest = draftContent
            appState.noteAnchorDraft(anchorID: anchorID, content: latest)
            if latest != currentMarkdown {
                Task { _ = await appState.saveAnchorEdit(anchorID: anchorID, newContent: latest, isAutoSave: true) }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in
            if draftContent != currentMarkdown {
                saveNow(isAutoSave: true)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            if draftContent != currentMarkdown {
                saveNow(isAutoSave: true)
            }
        }
        .onChange(of: draftContent) { _, newValue in
            appState.noteAnchorDraft(anchorID: anchorID, content: newValue)
            appState.scheduleAmbientRelatedNotesRefresh(for: newValue, excludingAnchorID: anchorID)
            guard newValue != currentMarkdown else {
                saveState = .saved
                return
            }
            scheduleAutoSave(content: newValue)
        }
        .onChange(of: currentMarkdown) { _, newValue in
            // 接受修改建议或外部磁盘更新时同步到编辑器，replacePreservingSelection 会保住光标位置
            if saveState == .saved && draftContent != newValue {
                draftContent = newValue
            }
        }
        .onChange(of: pendingPairs.count) { oldCount, newCount in
            if newCount > oldCount {
                showSuggestionsRail = true
                focusedHunkIndex = 0
                scrollToFocusedHunk()
            } else if newCount > 0 {
                focusedHunkIndex = min(focusedHunkIndex, newCount - 1)
            } else if oldCount > 0 && newCount == 0 {
                // 处理完最后一条建议后静默收起侧边建议栏，人还在原来的光标处，大纲按原偏好自动回来
                withAnimation(.easeOut(duration: 0.18)) {
                    showSuggestionsRail = false
                }
            }
        }
        .onChange(of: isSuggestionsRailVisible) { _, visible in
            if visible {
                appState.activeSuggestionsRailAnchorID = anchorID
            } else if appState.activeSuggestionsRailAnchorID == anchorID {
                appState.activeSuggestionsRailAnchorID = nil
            }
        }
        .onChange(of: appState.dismissSuggestionsRailNonce) { _, _ in
            if showSuggestionsRail {
                withAnimation(.easeOut(duration: 0.16)) {
                    showSuggestionsRail = false
                }
            }
        }
        .onChange(of: appState.editorPrefs.showOutline) { _, isOpen in
            if isOpen && isSuggestionsRailVisible {
                withAnimation(.easeOut(duration: 0.16)) {
                    showSuggestionsRail = false
                }
            }
        }
    }

    // MARK: - 编辑器 + 原文旁侧修改建议栏

    @ViewBuilder
    private func editorWithSuggestionsArea(anchor: AnchorDocument) -> some View {
        let provenance = appState.anchorProvenance(for: anchorID)
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                anchorEditorCanvas(anchor: anchor)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                if !pendingPairs.isEmpty && showSuggestionsRail {
                    Rectangle().fill(HarnessTheme.hairline).frame(width: 1)
                    suggestionsSideRail
                        .frame(width: 316)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .animation(.easeOut(duration: 0.18), value: showSuggestionsRail && !pendingPairs.isEmpty)

            if !provenance.isEmpty {
                Rectangle().fill(HarnessTheme.hairline).frame(height: 1)
                AnchorProvenanceFooter(
                    provenance: provenance,
                    onOpenAnchor: { doc in
                        appState.openAnchorTab(doc)
                    },
                    onOpenEntry: { entry in
                        appState.openRawArchiveTab(focusingEntryID: entry.id, entry: entry)
                    }
                )
            }
        }
    }

    private var suggestionsSideRail: some View {
        let rangeMap = hunkRangesByID
        return ScrollViewReader { proxy in
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    Image(systemName: "text.badge.checkmark")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                    Text("修改建议 · \(pendingPairs.count)")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        withAnimation(.easeOut(duration: 0.16)) {
                            showSuggestionsRail = false
                        }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .help("暂时收起建议栏（仍可在顶栏重新打开）")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)

                Rectangle().fill(HarnessTheme.hairline).frame(height: 1)

                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(pendingPairs.enumerated()), id: \.element.hunk.id) { idx, pair in
                            let matchedRange = rangeMap[pair.hunk.id]
                            let canAccept: Bool = {
                                switch HunkMatcher.placement(originalText: pair.hunk.originalText, in: draftContent) {
                                case .replace, .append: return true
                                case .unmatched: return false
                                }
                            }()
                            let unavailableReason = canAccept ? nil : "原文已改动或出现多次，无法自动合并"

                            NimbalystHunkInlineBlock(
                                hunk: pair.hunk,
                                isFocused: focusedHunkID == pair.hunk.id,
                                canAccept: canAccept,
                                unavailableReason: unavailableReason,
                                onAccept: { editedText in
                                    acceptSingleHunk(
                                        proposalID: pair.proposal.id,
                                        hunkID: pair.hunk.id,
                                        editedText: editedText
                                    )
                                },
                                onReject: {
                                    Task {
                                        await appState.rejectHunk(
                                            proposalID: pair.proposal.id,
                                            hunkID: pair.hunk.id
                                        )
                                    }
                                }
                            )
                            .id(pair.hunk.id)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                focusedHunkIndex = idx
                                if let r = matchedRange {
                                    scrollRequestID &+= 1
                                    scrollTargetOffset = r.location
                                }
                            }
                        }
                    }
                    .padding(12)
                }
            }
            .background(HarnessTheme.paperBackground)
            .onChange(of: focusedHunkIndex) { _, _ in
                if let id = focusedHunkID {
                    withAnimation(.easeOut(duration: 0.18)) {
                        proxy.scrollTo(id, anchor: .center)
                    }
                }
            }
        }
    }

    private func acceptSingleHunk(proposalID: UUID, hunkID: UUID, editedText: String?) {
        Task {
            if draftContent != currentMarkdown {
                autoSaveTask?.cancel()
                let ok = await appState.saveAnchorEdit(anchorID: anchorID, newContent: draftContent, isAutoSave: true)
                if ok {
                    saveState = .saved
                }
            }
            await appState.acceptHunk(
                proposalID: proposalID,
                hunkID: hunkID,
                editedProposedText: editedText
            )
            if let latest = appState.anchorContents[anchorID], draftContent != latest {
                draftContent = latest
                saveState = .saved
            }
        }
    }

    private func acceptAllHunksPreservingCursor() {
        Task {
            if draftContent != currentMarkdown {
                autoSaveTask?.cancel()
                let ok = await appState.saveAnchorEdit(anchorID: anchorID, newContent: draftContent, isAutoSave: true)
                if ok {
                    saveState = .saved
                }
            }
            await appState.acceptAllPendingHunks(forAnchor: anchorID)
            if let latest = appState.anchorContents[anchorID], draftContent != latest {
                draftContent = latest
                saveState = .saved
            }
        }
    }

    private func scrollToFocusedHunk() {
        guard let id = focusedHunkID, let range = hunkRangesByID[id] else { return }
        scrollRequestID &+= 1
        scrollTargetOffset = range.location
    }

    // MARK: - 极细顶部控制条

    private func anchorEditorCanvas(anchor: AnchorDocument) -> some View {
        ZStack(alignment: .bottomTrailing) {
            MarkdownEditorView(
                text: $draftContent,
                placeholder: "开始编辑受保护笔记…（/ 插入 · [[ 引用 · ⌥Tab 补全 · ⌘F 查找 · 自动保存）",
                isEditable: !isReadingMode,
                autoFocus: false,
                preferences: effectiveEditorPrefs,
                completionSettings: appState.completionSettings,
                topVerticalInset: 36,
                wikiLinkSuggestions: appState.wikiLinkSuggestions,
                tagSuggestions: appState.knownVaultTags,
                resolveAssetURL: { appState.resolveAssetURL(for: $0) },
                onCommandEnter: {
                    saveNow(isAutoSave: false)
                },
                onImageDataReceived: { data, ext, insertAtCursor in
                    Task {
                        if let relPath = await appState.saveImageAsset(data: data, fileExtension: ext) {
                            insertAtCursor("\n![image](\(relPath))\n")
                        }
                    }
                },
                onSelectionAIAction: { selectedText, action in
                    if draftContent != currentMarkdown {
                        saveNow(isAutoSave: true)
                    }
                    Task {
                        await appState.handleSelectionAIAction(
                            selectedText: selectedText,
                            action: action,
                            anchorID: anchorID
                        )
                    }
                },
                onSelectionStatsChange: { count in
                    selectedCharCount = count
                },
                onOpenWikiLink: { title in
                    appState.openWikiLink(title: title)
                },
                onCloseOutline: {
                    appState.updateEditorPrefs { $0.showOutline = false }
                },
                onRequestInlineCompletion: { prefix, suffix, manual, onPartial in
                    await appState.requestInlineCompletion(
                        prefix: prefix,
                        suffix: suffix,
                        documentTitle: anchor.title,
                        manualTrigger: manual,
                        onPartial: onPartial
                    )
                },
                authorshipTracker: appState.authorshipTracker(for: anchorID),
                authorshipRevision: appState.authorshipRevision,
                onAuthorshipChange: { tracker in
                    appState.storeAuthorshipTracker(tracker, for: anchorID)
                },
                hideAllSyntax: isReadingMode,
                suggestionHighlightRanges: suggestionHighlightRanges,
                focusedSuggestionRange: focusedSuggestionRange,
                scrollToOffsetRequest: scrollToOffsetRequest,
                shouldSuppressAutoCompletion: {
                    appState.shouldSuppressAutoInlineCompletion
                },
                onGhostActivityChange: { active in
                    appState.setInlineGhostCompletionActive(active)
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(HarnessTheme.paperBackground)

            let totalChars = draftContent.trimmingCharacters(in: .whitespacesAndNewlines).count
            let readMins = max(1, Int(ceil(Double(totalChars) / 380.0)))
            HStack(spacing: 8) {
                AmbientRelatedNotesPill(appState: appState) { snippet in
                    draftContent += snippet
                }

                Menu {
                    Section("触发模式") {
                        ForEach(CompletionTriggerMode.allCases) { mode in
                            Button {
                                appState.selectCompletionTriggerMode(mode)
                            } label: {
                                if mode == appState.completionSettings.triggerMode {
                                    Label(mode.displayName, systemImage: "checkmark")
                                } else {
                                    Text(mode.displayName)
                                }
                            }
                        }
                    }
                    Divider()
                    Toggle("补全时启用记忆向量检索", isOn: Binding(
                        get: { appState.completionSettings.enableVaultMemorySearch },
                        set: { val in appState.updateCompletionSettings { $0.enableVaultMemorySearch = val } }
                    ))
                    Divider()
                    Section("切换补全风格") {
                        ForEach(appState.completionSettings.styles) { style in
                            Button {
                                appState.selectCompletionStyle(style.id)
                            } label: {
                                if style.id == appState.completionSettings.activeStyle.id {
                                    Label(style.name, systemImage: "checkmark")
                                } else {
                                    Text(style.name)
                                }
                            }
                        }
                    }
                    Divider()
                    Button("管理与自定义补全设置…") {
                        appState.selectedSettingsTab = .completion
                        openSettings()
                        NSApp.activate(ignoringOtherApps: true)
                    }
                } label: {
                    HStack(spacing: 3.5) {
                        Image(systemName: "sparkle")
                            .font(.system(size: 9.5))
                        Text("\(appState.completionSettings.activeStyle.name) · \(appState.completionSettings.triggerMode.shortLabel)")
                            .font(.system(size: 11))
                    }
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2.5)
                    .background(Color.primary.opacity(0.04), in: Capsule())
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("当前：\(appState.completionSettings.triggerMode.displayName)（\(appState.completionSettings.triggerMode.detailHint)）· ⌥Tab 随时手动触发")

                if selectedCharCount > 0 {
                    Text("已选 \(selectedCharCount) 字 ·")
                        .foregroundStyle(.secondary)
                }
                Text("\(totalChars) 字")
                if totalChars >= 240 {
                    Text("· 约 \(readMins) 分钟")
                }
            }
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(.tertiary)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .padding(.trailing, effectiveEditorPrefs.showOutline ? 206 : 0)
        }
    }

    private func toggleAnchorTaskCheckbox(atLine index: Int) {
        var lines = draftContent.components(separatedBy: "\n")
        guard lines.indices.contains(index) else { return }
        if let r = lines[index].range(of: "[ ]") {
            lines[index].replaceSubrange(r, with: "[x]")
        } else if let r = lines[index].range(of: "[x]") ?? lines[index].range(of: "[X]") {
            lines[index].replaceSubrange(r, with: "[ ]")
        } else {
            return
        }
        draftContent = lines.joined(separator: "\n")
    }

    private func topStrip(anchor: AnchorDocument) -> some View {
        HStack(spacing: 10) {
            Button {
                Task { await appState.toggleAnchorLock(anchor.id) }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: anchor.isLocked ? "lock.fill" : "lock.open")
                        .font(.system(size: 10.5))
                    Text(anchor.isLocked ? "已保护" : "未保护")
                        .font(.system(size: 11.5))
                }
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)

            if !pendingPairs.isEmpty {
                Text("·").foregroundStyle(.quaternary)
                Button {
                    withAnimation(.easeOut(duration: 0.16)) {
                        showSuggestionsRail.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(Color.orange)
                            .frame(width: 5.5, height: 5.5)
                        Text("\(pendingPairs.count) 处修改建议")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.orange)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(
                        showSuggestionsRail ? Color.orange.opacity(0.12) : Color.orange.opacity(0.05),
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)
                .help(showSuggestionsRail ? "收起旁侧修改建议" : "展开旁侧修改建议")

                // ⌥↑ / ⌥↓ 逐条跳转聚焦（编辑器不卸载，直接滚动定位对应段落）
                HStack(spacing: 2) {
                    Button {
                        jumpHunk(by: -1)
                    } label: {
                        Image(systemName: "chevron.up")
                            .font(.system(size: 10, weight: .semibold))
                            .frame(width: 20, height: 20)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .keyboardShortcut(.upArrow, modifiers: .option)
                    .help("上一处修改建议 (⌥↑)")

                    Text("\(min(focusedHunkIndex + 1, pendingPairs.count))/\(pendingPairs.count)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.tertiary)

                    Button {
                        jumpHunk(by: 1)
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .frame(width: 20, height: 20)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .keyboardShortcut(.downArrow, modifiers: .option)
                    .help("下一处修改建议 (⌥↓)")
                }

                Button("全部接受") {
                    acceptAllHunksPreservingCursor()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.green)

                Button("全部拒绝") {
                    Task { await appState.rejectAllPendingHunks(forAnchor: anchorID) }
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            }

            Spacer()

            // 大纲目录开关（与建议栏共用右侧同一位置）& 版式设置
            Button {
                appState.toggleOutlineConsideringSuggestionsRail()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "list.bullet.indent")
                        .font(.system(size: 11))
                    Text("大纲")
                        .font(.system(size: 11.5))
                }
                .foregroundStyle(effectiveEditorPrefs.showOutline ? Color.accentColor : .secondary)
            }
            .buttonStyle(.plain)
            .help("显示/隐藏文档大纲目录 (⌘⇧O)")

            Button {
                showAppearancePopover.toggle()
            } label: {
                Text("Aa")
                    .font(.system(size: 11.5, weight: .medium, design: .serif))
                    .foregroundStyle(showAppearancePopover ? .primary : .secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(
                        showAppearancePopover ? Color.primary.opacity(0.08) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                    )
            }
            .buttonStyle(.plain)
            .help("字体、语法隐藏、专注模式与打字机滚动")
            .popover(isPresented: $showAppearancePopover, arrowEdge: .bottom) {
                WritingAppearancePopover(appState: appState)
            }

            // 阅读态开关（同一张纸张收起全部语法符号，不换页）
            Button {
                isReadingMode.toggle()
            } label: {
                HStack(spacing: 3.5) {
                    Image(systemName: isReadingMode ? "pencil" : "book")
                        .font(.system(size: 10.5))
                    Text(isReadingMode ? "返回编辑" : "阅读")
                        .font(.system(size: 11.5))
                }
                .foregroundStyle(isReadingMode ? Color.accentColor : .secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2.5)
                .background(
                    isReadingMode ? Color.accentColor.opacity(0.1) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                )
            }
            .buttonStyle(.plain)
            .help(isReadingMode ? "恢复编辑并显示光标行语法符号" : "在当前纸张收起全部语法符号，安静阅读")

            // 版本历史（File History）
            Button {
                Task {
                    snapshots = await appState.listAnchorSnapshots(anchorID: anchorID)
                    showHistorySheet = true
                }
            } label: {
                HStack(spacing: 3.5) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 11))
                    Text("历史")
                        .font(.system(size: 11.5))
                }
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("查看笔记历史版本并随时回滚")

            // 更多菜单：分屏预览、导出与复制（把分屏收进菜单，不再占日常四档）
            Menu {
                Toggle("分屏渲染预览（含 Mermaid 图表）", isOn: $showSplitPreview)
                Divider()
                Button("复制 Markdown") {
                    appState.copyMarkdownToPasteboard(draftContent)
                }
                Button("复制为富文本（飞书/邮件友好）") {
                    appState.copyRichTextToPasteboard(draftContent)
                }
                Divider()
                Button("导出为 .md 文件…") {
                    appState.exportMarkdownWithPanel(
                        defaultTitle: anchor.title,
                        markdown: draftContent
                    )
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 11.5))
                    .foregroundStyle(showSplitPreview ? Color.accentColor : .secondary)
            }
            .menuStyle(.borderlessButton)
            .help("分屏预览、复制或导出 Markdown")

            if !isReadingMode {
                HStack(spacing: 8) {
                    Group {
                        switch saveState {
                        case .saved:
                            Text("已保存")
                                .foregroundStyle(.quaternary)
                        case .dirty:
                            Text("编辑中…")
                                .foregroundStyle(.tertiary)
                        case .saving:
                            Text("保存中…")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .font(.system(size: 11))

                    Button("保存 ⌘S") {
                        saveNow(isAutoSave: false)
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(saveState == .dirty ? .primary : .secondary)
                    .keyboardShortcut("s", modifiers: .command)
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 8)
        .background(HarnessTheme.paperBackground)
    }

    private func scheduleAutoSave(content: String) {
        saveState = .dirty
        autoSaveTask?.cancel()
        autoSaveTask = Task {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            saveNow(isAutoSave: true)
        }
    }

    private func saveNow(isAutoSave: Bool) {
        autoSaveTask?.cancel()
        let contentToSave = draftContent
        appState.noteAnchorDraft(anchorID: anchorID, content: contentToSave)
        saveState = .saving
        Task {
            let ok = await appState.saveAnchorEdit(anchorID: anchorID, newContent: contentToSave, isAutoSave: isAutoSave)
            guard draftContent == contentToSave else { return }
            saveState = ok ? .saved : .dirty
        }
    }

    private func jumpHunk(by delta: Int) {
        guard !pendingPairs.isEmpty else { return }
        showSuggestionsRail = true
        focusedHunkIndex = (focusedHunkIndex + delta + pendingPairs.count) % pendingPairs.count
        scrollToFocusedHunk()
    }
}

// MARK: - 单个行内修改建议块（支持就地「编辑后再接受」）

private struct NimbalystHunkInlineBlock: View {
    let hunk: DiffHunk
    let isFocused: Bool
    let canAccept: Bool
    let unavailableReason: String?
    let onAccept: (String?) -> Void
    let onReject: () -> Void

    @State private var isEditing: Bool = false
    @State private var editedDraft: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if hunk.isReplacement {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(hunk.originalText.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                        HStack(alignment: .top, spacing: 8) {
                            Text("−")
                                .font(.system(size: 13, weight: .bold, design: .monospaced))
                                .foregroundStyle(.red.opacity(0.85))
                                .frame(width: 14)
                            Text(line)
                                .font(.system(size: 15.5))
                                .strikethrough(true, color: .red.opacity(0.65))
                                .foregroundStyle(.red.opacity(0.85))
                                .lineSpacing(5)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Color.red.opacity(0.09))
                .overlay(alignment: .leading) {
                    Rectangle().fill(Color.red.opacity(0.65)).frame(width: 2.5)
                }
            }

            if isEditing {
                VStack(alignment: .leading, spacing: 6) {
                    Text("微调建议内容后再接受：")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextEditor(text: $editedDraft)
                        .font(.system(size: 15))
                        .lineSpacing(5)
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: 90, maxHeight: 240)
                        .padding(6)
                        .background(HarnessTheme.elevatedSurface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(HarnessTheme.hairline, lineWidth: 0.8))
                }
                .padding(12)
                .background(Color.green.opacity(0.08))
                .overlay(alignment: .leading) {
                    Rectangle().fill(Color.green.opacity(0.85)).frame(width: 2.5)
                }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(hunk.proposedText.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                        HStack(alignment: .top, spacing: 8) {
                            Text("+")
                                .font(.system(size: 13, weight: .bold, design: .monospaced))
                                .foregroundStyle(.green.opacity(0.9))
                                .frame(width: 14)
                            Text(line.isEmpty ? " " : line)
                                .font(.system(size: 15.5, weight: line.hasPrefix("#") ? .semibold : .regular))
                                .foregroundStyle(.primary)
                                .lineSpacing(5)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Color.green.opacity(0.11))
                .overlay(alignment: .leading) {
                    Rectangle().fill(Color.green.opacity(0.75)).frame(width: 2.5)
                }
            }

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    if let unavailableReason {
                        Text(unavailableReason)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.orange)
                    }
                    Text(hunk.rationale)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                Spacer()

                if isEditing && canAccept {
                    Button("取消") {
                        isEditing = false
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)

                    Button {
                        let text = editedDraft
                        isEditing = false
                        onAccept(text)
                    } label: {
                        Text("保存并接受")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.green)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 3.5)
                            .background(Color.green.opacity(0.18), in: Capsule())
                    }
                    .buttonStyle(.plain)
                } else {
                    Button("拒绝", action: onReject)
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)

                    if canAccept {
                        Button("编辑") {
                            editedDraft = hunk.proposedText
                            isEditing = true
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)

                        Button {
                            onAccept(nil)
                        } label: {
                            Text("接受")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.green)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 3.5)
                                .background(Color.green.opacity(0.16), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(0.035))
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(isFocused ? Color.orange.opacity(0.65) : HarnessTheme.hairline, lineWidth: isFocused ? 1.5 : 0.8)
        )
    }
}

// MARK: - 笔记版本历史弹窗（File History）

private struct AnchorHistorySheet: View {
    let appState: AppState
    let anchorID: UUID
    let title: String
    let currentContent: String
    let initialSnapshots: [AnchorSnapshot]
    let onRestore: (AnchorSnapshot) -> Void
    let onClose: () -> Void

    @State private var snapshots: [AnchorSnapshot] = []
    @State private var selectedID: UUID?
    @State private var isLoading: Bool = true

    private var selectedSnapshot: AnchorSnapshot? {
        if let id = selectedID {
            return snapshots.first { $0.id == id }
        }
        return snapshots.first
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("版本历史 · \(title)")
                        .font(.headline)
                    Text("每次保存或接受修改建议前自动留档，随时可一键无损回滚。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("关闭", action: onClose)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(16)

            Rectangle().fill(HarnessTheme.hairline).frame(height: 1)

            if isLoading && snapshots.isEmpty {
                ProgressView("加载历史快照…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if snapshots.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "clock")
                        .font(.system(size: 28))
                        .foregroundStyle(.tertiary)
                    Text("暂无历史快照")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text("编辑保存或接受一次修改建议后，历史版本会自动记录在这里。")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HSplitView {
                    List(snapshots, selection: $selectedID) { snap in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(snap.reason)
                                .font(.system(size: 12.5, weight: .medium))
                            Text(snap.createdAt.formatted(date: .abbreviated, time: .shortened))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 3)
                        .tag(snap.id)
                    }
                    .frame(minWidth: 200, maxWidth: 240)

                    if let snap = selectedSnapshot {
                        VStack(alignment: .leading, spacing: 0) {
                            HStack(spacing: 8) {
                                Text("快照预览（\(snap.content.count) 字）")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                let delta = snap.content.count - currentContent.count
                                Text(
                                    snap.content == currentContent
                                        ? "与当前一致"
                                        : (delta > 0 ? "较当前 +\(delta) 字" : (delta < 0 ? "较当前 \(delta) 字" : "字数相同、内容有差异"))
                                )
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(snap.content == currentContent ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.orange))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.primary.opacity(0.05), in: Capsule())
                                Spacer()
                                Button("恢复到此版本") {
                                    onRestore(snap)
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .disabled(snap.content == currentContent)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)

                            Rectangle().fill(HarnessTheme.hairline).frame(height: 1)

                            ScrollView {
                                Text(snap.content)
                                    .font(.system(size: 13.5, design: .monospaced))
                                    .lineSpacing(4)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(16)
                            }
                        }
                    }
                }
            }
        }
        .frame(width: 680, height: 460)
        .task(id: anchorID) {
            if !initialSnapshots.isEmpty {
                snapshots = initialSnapshots
                selectedID = initialSnapshots.first?.id
            }
            let loaded = await appState.listAnchorSnapshots(anchorID: anchorID)
            snapshots = loaded
            if selectedID == nil || !loaded.contains(where: { $0.id == selectedID }) {
                selectedID = loaded.first?.id
            }
            isLoading = false
        }
    }
}

// MARK: - 笔记底部「来路」（源随记 + [[ ]] 反向链接 + 提及这篇的随记）

private struct AnchorProvenanceFooter: View {
    let provenance: AppState.AnchorProvenance
    let onOpenAnchor: (AnchorDocument) -> Void
    let onOpenEntry: (RawEntry) -> Void

    @State private var isExpanded: Bool = false

    private var summaryParts: [String] {
        var parts: [String] = []
        if provenance.sourceEntry != nil {
            parts.append("源自 1 条随记")
        }
        if !provenance.backlinks.isEmpty {
            parts.append("\(provenance.backlinks.count) 篇反向链接")
        }
        if !provenance.mentioningEntries.isEmpty {
            parts.append("\(provenance.mentioningEntries.count) 条随记提及")
        }
        return parts
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeOut(duration: 0.16)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .frame(width: 12)
                    Text("来路")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text(summaryParts.joined(separator: " · "))
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                    Spacer()
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 7)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let source = provenance.sourceEntry {
                            provenanceSection(title: "从这条随记转来", icon: "arrow.turn.down.right") {
                                provenanceEntryRow(source, badge: "源随记")
                            }
                        }

                        if !provenance.backlinks.isEmpty {
                            provenanceSection(title: "链到这篇的笔记", icon: "link") {
                                ForEach(provenance.backlinks) { item in
                                    Button {
                                        onOpenAnchor(item.anchor)
                                    } label: {
                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack(spacing: 6) {
                                                Image(systemName: "lock.doc")
                                                    .font(.system(size: 10.5))
                                                    .foregroundStyle(.secondary)
                                                Text(item.anchor.title)
                                                    .font(.system(size: 12, weight: .medium))
                                                    .foregroundStyle(.primary)
                                                    .lineLimit(1)
                                                Spacer()
                                                Text(item.anchor.updatedAt.formatted(.relative(presentation: .named)))
                                                    .font(.system(size: 10.5))
                                                    .foregroundStyle(.tertiary)
                                            }
                                            if !item.excerpt.isEmpty {
                                                Text(item.excerpt)
                                                    .font(.system(size: 11))
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                            }
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }

                        if !provenance.mentioningEntries.isEmpty {
                            provenanceSection(title: "提到这篇的随记", icon: "tray") {
                                ForEach(provenance.mentioningEntries) { entry in
                                    provenanceEntryRow(entry, badge: entry.source.displayName)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, 4)
                    .padding(.bottom, 12)
                }
                .frame(maxHeight: 200)
            }
        }
        .background(HarnessTheme.paperBackground)
    }

    @ViewBuilder
    private func provenanceSection<Content: View>(
        title: String,
        icon: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                Text(title)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            content()
        }
    }

    private func provenanceEntryRow(_ entry: RawEntry, badge: String) -> some View {
        let compact = entry.content
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return Button {
            onOpenEntry(entry)
        } label: {
            HStack(spacing: 8) {
                Text(String(compact.prefix(96)))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer()
                Text(badge)
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                Text(entry.createdAt.formatted(.relative(presentation: .named)))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
