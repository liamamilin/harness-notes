import HarnessCore
import SwiftUI

/// 受保护笔记纸张 + 原文旁侧修改建议（Google Docs 风格） + 笔记版本历史（File History）
/// - Source / Visual / 分屏：同一份 Markdown 真源（RStudio 风格）
/// - 有待审建议时在正文对应段落轻高亮，同时在纸张右侧贴出建议卡片（支持逐条接受 / 编辑后再接受 / 拒绝、⌥↑/⌥↓ 跳转）
struct AnchorReviewView: View {
    @Bindable var appState: AppState
    @Environment(\.openSettings) private var openSettings
    let anchorID: UUID

    enum SaveState {
        case saved
        case dirty
        case saving
    }

    @State private var viewMode: EditorViewMode = .source
    @State private var visualSession = VisualEditSession()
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
    @State private var isApplyingSuggestion = false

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

                if appState.anchorConflicts.contains(anchorID) {
                    MarkdownConflictBanner {
                        Task {
                            guard await appState.exportAnchorConflictDraft(anchorID: anchorID) else { return }
                            autoSaveTask?.cancel()
                            draftContent = currentMarkdown
                            saveState = .saved
                        }
                    }
                }

                switch viewMode {
                case .split:
                    HSplitView {
                        editorWithSuggestionsArea(anchor: anchor, forceSource: true)
                            .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
                        VisualMarkdownCanvas(
                            session: visualSession,
                            markdown: $draftContent,
                            horizontalPadding: 28,
                            verticalPadding: 28,
                            maxContentWidth: 860,
                            resolveAssetURL: { appState.resolveAssetURL(for: $0) },
                            saveImage: { await appState.saveImageAsset(data: $0, fileExtension: $1) },
                            openWikiLink: { appState.openWikiLink(title: $0) },
                            openDocument: { appState.openExternalMarkdownFile(at: $0) },
                            isEditable: !isApplyingSuggestion,
                            autoFocus: !visualSession.prefersSourceFocusInSplit
                        )
                        .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
                    }
                case .source, .visual:
                    editorWithSuggestionsArea(anchor: anchor, forceSource: false)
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
                    applySuggestion { await appState.restoreAnchorSnapshot(anchorID: anchorID, snapshotID: snap.id) }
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
            // 打开笔记默认 Source；有待审建议时展开侧边建议栏（大纲自动临时让开，不改写用户偏好）
            viewMode = .source
            showSuggestionsRail = !pendingPairs.isEmpty && !appState.isAISidePanelEffectivelyVisible
            openRequestedSuggestion()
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
                focusedHunkIndex = 0
                if !appState.isAISidePanelEffectivelyVisible {
                    showSuggestionsRail = true
                    scrollToFocusedHunk()
                }
            } else if newCount > 0 {
                focusedHunkIndex = min(focusedHunkIndex, newCount - 1)
            } else if oldCount > 0 && newCount == 0 {
                // 处理完最后一条建议后静默收起侧边建议栏，人还在原来的光标处，大纲按原偏好自动回来
                withAnimation(.easeOut(duration: 0.18)) {
                    showSuggestionsRail = false
                }
            }
        }
        .onChange(of: appState.suggestionReviewRequest?.token) { _, _ in
            openRequestedSuggestion()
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
    private func editorWithSuggestionsArea(anchor: AnchorDocument, forceSource: Bool) -> some View {
        let provenance = appState.anchorProvenance(for: anchorID)
        let showVisual = !forceSource && viewMode == .visual
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                if showVisual {
                    anchorVisualCanvas
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    anchorEditorCanvas(anchor: anchor)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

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
        applySuggestion {
            await appState.acceptHunk(
                proposalID: proposalID,
                hunkID: hunkID,
                editedProposedText: editedText
            )
        }
    }

    private func acceptAllHunksPreservingCursor() {
        applySuggestion { await appState.acceptAllPendingHunks(forAnchor: anchorID) }
    }

    private func applySuggestion(_ accept: @escaping () async -> Void) {
        guard !isApplyingSuggestion else { return }
        isApplyingSuggestion = true
        let draft = draftContent
        Task {
            defer { isApplyingSuggestion = false }
            if draft != currentMarkdown {
                autoSaveTask?.cancel()
                guard await appState.saveAnchorEdit(anchorID: anchorID, newContent: draft, isAutoSave: true) else {
                    saveState = .dirty
                    return
                }
                saveState = .saved
            }
            guard draftContent == draft, !appState.anchorConflicts.contains(anchorID) else { return }
            await accept()
            if draftContent == draft, let latest = appState.anchorContents[anchorID], latest != draft {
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

    private var anchorVisualCanvas: some View {
        VisualMarkdownCanvas(
            session: visualSession,
            markdown: $draftContent,
            horizontalPadding: 48,
            verticalPadding: 34,
            maxContentWidth: max(840, appState.editorPrefs.measureWidth + 100),
            resolveAssetURL: { appState.resolveAssetURL(for: $0) },
            saveImage: { await appState.saveImageAsset(data: $0, fileExtension: $1) },
            openWikiLink: { appState.openWikiLink(title: $0) },
            openDocument: { appState.openExternalMarkdownFile(at: $0) },
            isEditable: !isApplyingSuggestion,
            showOutline: effectiveEditorPrefs.showOutline
        )
    }

    // MARK: - 极细顶部控制条

    private func anchorEditorCanvas(anchor: AnchorDocument) -> some View {
        ZStack(alignment: .bottomTrailing) {
            MarkdownEditorView(
                text: $draftContent,
                placeholder: "开始编辑受保护笔记…（/ 插入 · [[ 引用 · ⌥Tab 补全 · ⌘F 查找 · 自动保存）",
                // Source 与分屏左栏共用此画布：只要画布在显示就应可写。
                // 不可写成 viewMode == .source，否则分屏（.split）左栏会被误禁。
                isEditable: !isApplyingSuggestion,
                autoFocus: viewMode == .source ? visualSession.sourceLocation != nil : visualSession.prefersSourceFocusInSplit,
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
                onReadOnlyDoubleClick: {
                    guard viewMode == .visual else { return }
                    withAnimation(.easeOut(duration: 0.14)) {
                        viewMode = .source
                    }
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
                hideAllSyntax: false,
                suggestionHighlightRanges: suggestionHighlightRanges,
                focusedSuggestionRange: focusedSuggestionRange,
                scrollToOffsetRequest: scrollToOffsetRequest,
                shouldSuppressAutoCompletion: {
                    appState.shouldSuppressAutoInlineCompletion
                },
                onGhostActivityChange: { active in
                    appState.setInlineGhostCompletionActive(active)
                },
                onSourceCaretChange: { visualSession.sourceCaretOffset = $0 },
                restoreCaretRequest: visualSession.sourceLocation,
                editingSession: visualSession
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

            EditorViewModePicker(mode: $viewMode) {
                visualSession.transferPosition(from: viewMode, to: $0)
            }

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

            // 更多菜单：导出与复制
            Menu {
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
                    .foregroundStyle(.secondary)
            }
            .menuStyle(.borderlessButton)
            .help("复制或导出 Markdown")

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

    private func openRequestedSuggestion() {
        guard let request = appState.suggestionReviewRequest,
              let index = pendingPairs.firstIndex(where: { $0.proposal.id == request.proposalID }) else { return }
        appState.suggestionReviewRequest = nil
        if viewMode == .visual { viewMode = .source }
        showSuggestionsRail = true
        focusedHunkIndex = index
        scrollToFocusedHunk()
    }
}
