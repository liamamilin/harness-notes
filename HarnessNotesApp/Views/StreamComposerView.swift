import AppKit
import HarnessCore
import SwiftUI

/// 100% 纯粹写作主画布（「Main Pane 就放写作，其他不要放」）
/// - 共用统一原生 Markdown 编辑器内核（实时语法隐藏、专注/打字机模式、浮动大纲、/ 斜杠命令、[[ 引用与 # 标签补全、选中悬浮工具条）
/// - 每个写作标签页拥有独立草稿与防丢自动暂存
struct StreamComposerView: View {
    @Bindable var appState: AppState
    let tabID: UUID

    @State private var selectedCharCount: Int = 0
    @State private var showAppearancePopover: Bool = false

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
            MarkdownEditorView(
                text: draftBinding,
                placeholder: "开始写点什么…（输入 / 插入 · [[ 引用笔记 · ⌘F 查找）",
                isEditable: true,
                autoFocus: true,
                preferences: appState.editorPrefs,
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
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(HarnessTheme.paperBackground)

            HStack(spacing: 10) {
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

                    Button {
                        commitToRawStream()
                    } label: {
                        Text("存入随记 ⌘↩")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4.5)
                            .background(Color.primary.opacity(0.09), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.return, modifiers: .command)
                } else {
                    Text("⌘↩ 存入随记 · / 快速插入 · [[ 引用笔记")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
            .padding(.trailing, appState.editorPrefs.showOutline ? 206 : 0)
        }
    }

    private func commitToRawStream() {
        let content = trimmedDraft
        guard !content.isEmpty else { return }
        appState.updateDraft("", forTab: tabID)
        Task {
            await appState.capture(content: content, source: .quickCapture)
        }
    }

    private func commitAsAnchor() {
        let content = trimmedDraft
        guard !content.isEmpty else { return }
        let firstLine = content
            .components(separatedBy: .newlines)
            .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }?
            .replacingOccurrences(of: "#", with: "")
            .trimmingCharacters(in: .whitespaces) ?? "新笔记"
        let title = String(firstLine.prefix(28))
        let markdown = content.hasPrefix("# ") ? content : "# \(title)\n\n\(content)"
        appState.updateDraft("", forTab: tabID)
        Task {
            await appState.createNewAnchorDocument(title: title, content: markdown)
        }
    }
}
