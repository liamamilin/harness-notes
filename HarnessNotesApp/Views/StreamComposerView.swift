import AppKit
import HarnessCore
import SwiftUI

/// 100% 纯粹写作主画布（「Main Pane 就放写作，其他不要放」）
/// - Source / Visual / 分屏：同一份草稿 Markdown（RStudio 风格）
/// - Source：原生 AppKit Markdown 内核；Visual：WKWebView + Milkdown 富文本
/// - 每个写作标签页拥有独立草稿与防丢自动暂存
struct StreamComposerView: View {
    @Bindable var appState: AppState
    @Environment(\.openSettings) private var openSettings
    let tabID: UUID

    @State private var selectedCharCount: Int = 0
    @State private var showAppearancePopover: Bool = false
    @State private var isSubmitting = false
    @State private var viewMode: EditorViewMode = .source
    @State private var visualSession = VisualEditSession()

    private var draftBinding: Binding<String> {
        Binding(
            get: { appState.draftText(forTab: tabID) },
            set: { appState.updateDraft($0, forTab: tabID) }
        )
    }

    private var trimmedDraft: String {
        appState.draftText(forTab: tabID).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var readingMinutes: Int {
        max(1, Int(ceil(Double(trimmedDraft.count) / 380.0)))
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Group {
                switch viewMode {
                case .visual:
                    VisualMarkdownCanvas(
                        session: visualSession,
                        markdown: draftBinding,
                        horizontalPadding: 48,
                        verticalPadding: 46,
                        maxContentWidth: max(840, appState.editorPrefs.measureWidth + 100),
                        resolveAssetURL: { appState.resolveAssetURL(for: $0) },
                        saveImage: { await appState.saveImageAsset(data: $0, fileExtension: $1) },
                        openWikiLink: { appState.openWikiLink(title: $0) },
                        openDocument: { appState.openExternalMarkdownFile(at: $0) },
                        showOutline: appState.editorPrefs.showOutline
                    )
                case .split:
                    HSplitView {
                        sourceEditor
                            .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
                        VisualMarkdownCanvas(
                            session: visualSession,
                            markdown: draftBinding,
                            horizontalPadding: 28,
                            verticalPadding: 36,
                            maxContentWidth: 860,
                            resolveAssetURL: { appState.resolveAssetURL(for: $0) },
                            saveImage: { await appState.saveImageAsset(data: $0, fileExtension: $1) },
                            openWikiLink: { appState.openWikiLink(title: $0) },
                            openDocument: { appState.openExternalMarkdownFile(at: $0) },
                            autoFocus: !visualSession.prefersSourceFocusInSplit
                        )
                        .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
                    }
                case .source:
                    sourceEditor
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(HarnessTheme.paperBackground)

            HStack(spacing: 10) {
                EditorViewModePicker(mode: $viewMode) {
                    visualSession.transferPosition(from: viewMode, to: $0)
                }

                AmbientRelatedNotesPill(appState: appState) { snippet in
                    let current = appState.draftText(forTab: tabID)
                    appState.updateDraft(current + snippet, forTab: tabID)
                }

                // 补全触发模式与风格快速切换菜单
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

                Button {
                    appState.toggleOutlineConsideringSuggestionsRail()
                } label: {
                    Image(systemName: "list.bullet.indent")
                        .font(.system(size: 11))
                        .foregroundStyle(appState.editorPrefs.showOutline ? Color.accentColor : .secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("大纲")
                .help("显示/隐藏文档大纲目录 (⌘⇧O)")

                // 版式与专注模式快速按钮（Aa）
                Button {
                    showAppearancePopover.toggle()
                } label: {
                    Text("Aa")
                        .font(.system(size: 11, weight: .medium, design: .serif))
                        .foregroundStyle(showAppearancePopover ? .primary : .tertiary)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 3)
                        .background(
                            showAppearancePopover ? Color.primary.opacity(0.08) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
                .help("字体、专注模式、打字机滚动与大纲设置")
                .popover(isPresented: $showAppearancePopover, arrowEdge: .top) {
                    WritingAppearancePopover(appState: appState)
                }

                if !trimmedDraft.isEmpty {
                    HStack(spacing: 5) {
                        if selectedCharCount > 0 {
                            Text("已选 \(selectedCharCount) 字 ·")
                                .foregroundStyle(.secondary)
                        }
                        Text("\(trimmedDraft.count) 字")
                        if trimmedDraft.count >= 240 {
                            Text("· 约 \(readingMinutes) 分钟")
                        }
                    }
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.tertiary)

                    Button("存为笔记") {
                        commitAsAnchor()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .disabled(isSubmitting)

                    Button {
                        commitToRawStream()
                    } label: {
                        Text(isSubmitting ? "保存中…" : "存入随记 ⌘↩")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4.5)
                            .background(Color.primary.opacity(0.09), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(isSubmitting)
                } else {
                    Text("⌘↩ 存入随记 · / 快速插入 · [[ 引用笔记")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
            .padding(.trailing, appState.editorPrefs.showOutline && viewMode != .visual ? 206 : 0)
        }
        .onChange(of: appState.draftText(forTab: tabID)) { _, newValue in
            appState.scheduleAmbientRelatedNotesRefresh(for: newValue)
        }
        .onAppear {
            appState.scheduleAmbientRelatedNotesRefresh(for: appState.draftText(forTab: tabID))
        }
    }

    private var sourceEditor: some View {
        MarkdownEditorView(
            text: draftBinding,
            placeholder: "开始写点什么…（/ 插入 · [[ 引用 · ⌥Tab 补全 · ⌘F 查找）",
            isEditable: true,
            autoFocus: viewMode == .source || visualSession.prefersSourceFocusInSplit,
            preferences: appState.editorPrefs,
            completionSettings: appState.completionSettings,
            topVerticalInset: 46,
            wikiLinkSuggestions: appState.wikiLinkSuggestions,
            tagSuggestions: appState.knownVaultTags,
            resolveAssetURL: { appState.resolveAssetURL(for: $0) },
            onCommandEnter: {
                commitToRawStream()
            },
            onImageDataReceived: { data, ext, insertAtCursor in
                Task {
                    if let relPath = await appState.saveImageAsset(data: data, fileExtension: ext) {
                        insertAtCursor("\n![image](\(relPath))\n")
                    }
                }
            },
            onSelectionAIAction: { selectedText, action in
                Task {
                    await appState.handleSelectionAIAction(
                        selectedText: selectedText,
                        action: action,
                        anchorID: nil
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
                    documentTitle: nil,
                    manualTrigger: manual,
                    onPartial: onPartial
                )
            },
            authorshipTracker: appState.authorshipTracker(for: tabID),
            authorshipRevision: appState.authorshipRevision,
            onAuthorshipChange: { tracker in
                appState.storeAuthorshipTracker(tracker, for: tabID)
            },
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
    }

    private func commitToRawStream() {
        let draft = appState.draftText(forTab: tabID)
        let content = trimmedDraft
        guard !isSubmitting, !content.isEmpty else { return }
        isSubmitting = true
        Task {
            defer { isSubmitting = false }
            if await appState.capture(content: content, source: .quickCapture), appState.draftText(forTab: tabID) == draft {
                appState.updateDraft("", forTab: tabID)
            }
        }
    }

    private func commitAsAnchor() {
        let draft = appState.draftText(forTab: tabID)
        let content = trimmedDraft
        guard !isSubmitting, !content.isEmpty else { return }
        let firstLine = content
            .components(separatedBy: .newlines)
            .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }?
            .replacingOccurrences(of: "#", with: "")
            .trimmingCharacters(in: .whitespaces) ?? "新笔记"
        let title = String(firstLine.prefix(28))
        let markdown = content.hasPrefix("# ") ? content : "# \(title)\n\n\(content)"
        isSubmitting = true
        Task {
            defer { isSubmitting = false }
            if await appState.createNewAnchorDocument(title: title, content: markdown) != nil,
               appState.draftText(forTab: tabID) == draft {
                appState.updateDraft("", forTab: tabID)
            }
        }
    }
}
