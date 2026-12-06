import HarnessCore
import SwiftUI

/// 受保护笔记纸张 + Nimbalyst 级行内「修改建议」精修 + 笔记版本历史（File History）
/// - 支持逐条「编辑后再接受（Edit & Accept）」、「拒绝」、全部接受/拒绝
/// - 支持 ⌥↑ / ⌥↓ 快捷键在多处修改建议之间快速跳转聚焦
/// - 支持查看历史快照（anchors/.history/）并一键无损回滚
/// - 支持导出/复制标准 Markdown 与 Mermaid 图表原生渲染
struct AnchorReviewView: View {
    @Bindable var appState: AppState
    @Environment(\.openSettings) private var openSettings
    let anchorID: UUID

    enum EditorMode: String, CaseIterable {
        case inlineReview = "审阅建议"
        case livePreview = "阅读"
        case splitPreview = "分屏"
        case rawWrite = "编辑"
    }

    enum SaveState {
        case saved
        case dirty
        case saving
    }

    @State private var mode: EditorMode = .rawWrite
    @State private var draftContent: String = ""
    @State private var focusedHunkIndex: Int = 0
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

    var body: some View {
        VStack(spacing: 0) {
            if let anchor {
                topStrip(anchor: anchor)
                Rectangle().fill(HarnessTheme.hairline).frame(height: 1)

                if mode == .inlineReview {
                    nimbalystInlineDiffSheet
                } else if mode == .livePreview {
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
                        .padding(.horizontal, 48)
                        .padding(.vertical, 32)
                        .frame(maxWidth: 880, alignment: .leading)
                        .frame(maxWidth: .infinity)
                    }
                    .background(HarnessTheme.paperBackground)
                } else if mode == .splitPreview {
                    HSplitView {
                        anchorEditorCanvas(anchor: anchor)
                            .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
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
                    anchorEditorCanvas(anchor: anchor)
                }
            }
        }
        .background(HarnessTheme.paperBackground)
        .sheet(isPresented: $showHistorySheet) {
            AnchorHistorySheet(
                appState: appState,
                anchorID: anchorID,
                title: anchor?.title ?? "版本历史",
                currentContent: mode != .inlineReview ? draftContent : currentMarkdown,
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
            mode = pendingPairs.isEmpty ? .rawWrite : .inlineReview
            appState.scheduleAmbientRelatedNotesRefresh(for: draftContent, excludingAnchorID: anchorID)
        }
        .onDisappear {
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
            // 保存进行中或本地还有新输入时，不用磁盘回流覆盖草稿
            if saveState == .saved && draftContent != newValue {
                draftContent = newValue
            }
        }
        .onChange(of: pendingPairs.count) { oldCount, newCount in
            if newCount > oldCount {
                mode = .inlineReview
                focusedHunkIndex = 0
            } else if newCount > 0 {
                focusedHunkIndex = min(focusedHunkIndex, newCount - 1)
            } else if oldCount > 0 && newCount == 0 && mode == .inlineReview {
                // 审阅完最后一条建议后平滑切回编辑态，直接继续写作
                withAnimation(.easeOut(duration: 0.15)) {
                    mode = .rawWrite
                }
            }
        }
    }

    // MARK: - 极细顶部控制条

    private func anchorEditorCanvas(anchor: AnchorDocument) -> some View {
        ZStack(alignment: .bottomTrailing) {
            MarkdownEditorView(
                text: $draftContent,
                placeholder: "开始编辑受保护笔记…（/ 插入 · [[ 引用 · ⌥Tab 补全 · ⌘F 查找 · 自动保存）",
                isEditable: true,
                autoFocus: false,
                preferences: appState.editorPrefs,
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
            .padding(.trailing, appState.editorPrefs.showOutline ? 206 : 0)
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
                Text("\(pendingPairs.count) 处修改建议")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.orange)

                // ⌥↑ / ⌥↓ 逐条跳转控制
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
                    Task { await appState.acceptAllPendingHunks(forAnchor: anchorID) }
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

            // 大纲目录开关 & 版式设置（编辑模式）
            if mode == .rawWrite {
                Button {
                    appState.updateEditorPrefs { $0.showOutline.toggle() }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "list.bullet.indent")
                            .font(.system(size: 11))
                        Text("大纲")
                            .font(.system(size: 11.5))
                    }
                    .foregroundStyle(appState.editorPrefs.showOutline ? Color.accentColor : .secondary)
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

            // 导出 / 复制 Markdown
            Menu {
                Button("复制 Markdown") {
                    appState.copyMarkdownToPasteboard(mode != .inlineReview ? draftContent : currentMarkdown)
                }
                Button("复制为富文本（飞书/邮件友好）") {
                    appState.copyRichTextToPasteboard(mode != .inlineReview ? draftContent : currentMarkdown)
                }
                Divider()
                Button("导出为 .md 文件…") {
                    appState.exportMarkdownWithPanel(
                        defaultTitle: anchor.title,
                        markdown: mode != .inlineReview ? draftContent : currentMarkdown
                    )
                }
            } label: {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .menuStyle(.borderlessButton)
            .help("复制或导出 Markdown")

            HStack(spacing: 2) {
                ForEach(EditorMode.allCases, id: \.self) { m in
                    Button {
                        if mode != .inlineReview && m == .inlineReview && draftContent != currentMarkdown {
                            saveNow(isAutoSave: true)
                        }
                        mode = m
                    } label: {
                        Text(m.rawValue)
                            .font(.system(size: 11, weight: mode == m ? .semibold : .regular))
                            .foregroundStyle(mode == m ? .primary : .secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(
                                mode == m ? Color.primary.opacity(0.08) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            if mode != .inlineReview {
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
        mode = .inlineReview
        focusedHunkIndex = (focusedHunkIndex + delta + pendingPairs.count) % pendingPairs.count
    }

    // MARK: - Nimbalyst 风格行内修改建议纸张

    private var nimbalystInlineDiffSheet: some View {
        let lines = currentMarkdown.components(separatedBy: "\n")
        let matched = matchHunks(in: currentMarkdown, pendingPairs: pendingPairs)
        let mermaidBlocks = extractMermaidLineRanges(lines: lines)

        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { idx, line in
                        if let replacements = matched.replacementsByLine[idx], !replacements.isEmpty {
                            ForEach(replacements) { replacement in
                                NimbalystHunkInlineBlock(
                                    hunk: replacement.hunk,
                                    isFocused: focusedHunkID == replacement.hunk.id,
                                    canAccept: true,
                                    unavailableReason: nil,
                                    onAccept: { editedText in
                                        Task {
                                            await appState.acceptHunk(
                                                proposalID: replacement.proposal.id,
                                                hunkID: replacement.hunk.id,
                                                editedProposedText: editedText
                                            )
                                        }
                                    },
                                    onReject: {
                                        Task {
                                            await appState.rejectHunk(
                                                proposalID: replacement.proposal.id,
                                                hunkID: replacement.hunk.id
                                            )
                                        }
                                    }
                                )
                                .id(replacement.hunk.id)
                            }
                        } else if let mermaid = mermaidBlocks.startMap[idx] {
                            MermaidDiagramView(source: mermaid)
                        } else if mermaidBlocks.skipIndices.contains(idx) {
                            EmptyView()
                        } else {
                            QuietDocumentLine(line: line, resolveAssetURL: { appState.resolveAssetURL(for: $0) })
                                .onTapGesture(count: 2) {
                                    mode = .rawWrite
                                }
                        }
                    }

                    ForEach(matched.trailingAdditions) { item in
                        hunkCard(item, canAccept: true, unavailableReason: nil)
                            .padding(.top, 8)
                    }

                    ForEach(matched.unmatched) { item in
                        hunkCard(
                            item,
                            canAccept: false,
                            unavailableReason: "原文未找到或出现多次，无法合并"
                        )
                        .padding(.top, 8)
                    }
                }
                .padding(.horizontal, 48)
                .padding(.vertical, 36)
                .frame(maxWidth: 740, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .background(HarnessTheme.paperBackground)
            .onChange(of: focusedHunkIndex) { _, _ in
                if let id = focusedHunkID {
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo(id, anchor: .center)
                    }
                }
            }
        }
    }

    private struct ReviewedHunk: Identifiable {
        let proposal: ChangeProposal
        let hunk: DiffHunk
        var id: UUID { hunk.id }
    }

    private struct MatchedHunks {
        var replacementsByLine: [Int: [ReviewedHunk]] = [:]
        var trailingAdditions: [ReviewedHunk] = []
        var unmatched: [ReviewedHunk] = []
    }

    private func matchHunks(
        in document: String,
        pendingPairs: [(proposal: ChangeProposal, hunk: DiffHunk)]
    ) -> MatchedHunks {
        var result = MatchedHunks()
        for pair in pendingPairs {
            let item = ReviewedHunk(proposal: pair.proposal, hunk: pair.hunk)
            switch HunkMatcher.placement(originalText: pair.hunk.originalText, in: document) {
            case .replace(let startLine):
                result.replacementsByLine[startLine, default: []].append(item)
            case .append:
                result.trailingAdditions.append(item)
            case .unmatched:
                result.unmatched.append(item)
            }
        }
        return result
    }

    @ViewBuilder
    private func hunkCard(_ item: ReviewedHunk, canAccept: Bool, unavailableReason: String?) -> some View {
        NimbalystHunkInlineBlock(
            hunk: item.hunk,
            isFocused: focusedHunkID == item.hunk.id,
            canAccept: canAccept,
            unavailableReason: unavailableReason,
            onAccept: { editedText in
                Task {
                    await appState.acceptHunk(
                        proposalID: item.proposal.id,
                        hunkID: item.hunk.id,
                        editedProposedText: editedText
                    )
                }
            },
            onReject: {
                Task {
                    await appState.rejectHunk(
                        proposalID: item.proposal.id,
                        hunkID: item.hunk.id
                    )
                }
            }
        )
        .id(item.hunk.id)
    }

    private struct MermaidRanges {
        var startMap: [Int: String] = [:]
        var skipIndices: Set<Int> = []
    }

    private func extractMermaidLineRanges(lines: [String]) -> MermaidRanges {
        var out = MermaidRanges()
        var idx = 0
        while idx < lines.count {
            let trimmed = lines[idx].trimmingCharacters(in: .whitespaces).lowercased()
            if trimmed == "```mermaid" {
                let start = idx
                var body: [String] = []
                idx += 1
                while idx < lines.count {
                    out.skipIndices.insert(idx)
                    if lines[idx].trimmingCharacters(in: .whitespaces) == "```" {
                        break
                    }
                    body.append(lines[idx])
                    idx += 1
                }
                out.startMap[start] = body.joined(separator: "\n")
            }
            idx += 1
        }
        return out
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

private struct QuietDocumentLine: View {
    let line: String
    let resolveAssetURL: (String) -> URL

    var body: some View {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            Spacer().frame(height: 6)
        } else if let imagePath = MarkdownImageHelper.extractImagePath(from: trimmed) {
            InlineAssetImageView(url: resolveAssetURL(imagePath))
        } else if trimmed.hasPrefix("# ") {
            Text(String(trimmed.dropFirst(2)))
                .font(.system(size: 24, weight: .bold))
                .padding(.top, 4)
        } else if trimmed.hasPrefix("## ") {
            Text(String(trimmed.dropFirst(3)))
                .font(.system(size: 19, weight: .semibold))
                .padding(.top, 10)
        } else if trimmed.hasPrefix("### ") {
            Text(String(trimmed.dropFirst(4)))
                .font(.system(size: 16.5, weight: .semibold))
                .padding(.top, 6)
        } else {
            inlineMarkdown(line)
                .font(.system(size: 16))
                .lineSpacing(6)
                .textSelection(.enabled)
        }
    }

    private func inlineMarkdown(_ text: String) -> Text {
        if let attributed = try? AttributedString(
            markdown: text,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            return Text(attributed)
        }
        return Text(text)
    }
}
