import AppIntents
import AppKit
import HarnessCore
import SwiftUI

@MainActor
final class AppTerminationDelegate: NSObject, NSApplicationDelegate {
    var flush: (() async -> Void)?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let work = flush
        Task {
            await work?()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

@main
struct HarnessNotesApp: App {
    @NSApplicationDelegateAdaptor(AppTerminationDelegate.self) private var terminationDelegate
    @State private var appState = AppState()

    var body: some Scene {
        Window("HarnessNotes", id: "main") {
            RootShellView(appState: appState)
                .frame(minWidth: 960, minHeight: 620)
                .onAppear {
                    QuickCaptureController.shared.configure(appState: appState)
                    terminationDelegate.flush = {
                        await appState.flushAllDirtyDocuments()
                    }
                }
                .onOpenURL { url in
                    appState.openExternalMarkdownFile(at: url)
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 800)
        .commands {
            CommandGroup(after: .newItem) {
                Button("新建写作页") {
                    appState.openNewStreamTab()
                }
                .keyboardShortcut("t", modifiers: .command)

                Button("打开本地 Markdown 文件…") {
                    appState.openExternalMarkdownFileWithPanel()
                }
                .keyboardShortcut("o", modifiers: .command)

                Button("重新打开关闭的标签页") {
                    appState.reopenLastClosedTab()
                }
                .keyboardShortcut("t", modifiers: [.command, .shift])
                .disabled(!appState.canReopenClosedTab)

                Button("关闭当前标签页") {
                    appState.closeTab(appState.activeTabID)
                }
                .keyboardShortcut("w", modifiers: .command)

                Button("快速记录浮窗") {
                    QuickCaptureController.shared.toggle()
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])

                Button("将剪贴板存入随记") {
                    if let text = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !text.isEmpty {
                        Task {
                            await appState.capture(content: text, source: .clipper)
                            appState.showToast("已将剪贴板内容存入随记")
                        }
                    } else {
                        appState.showToast("剪贴板中暂无可存入的文本")
                    }
                }
                .keyboardShortcut("v", modifiers: [.command, .shift, .option])

                Divider()

                Button("搜索 / 提问 (⌘K)") {
                    appState.toggleCommandPalette()
                }
                .keyboardShortcut("k", modifiers: .command)

                Button("搜索 / 提问 (⌘L)") {
                    appState.toggleCommandPalette()
                }
                .keyboardShortcut("l", modifiers: .command)

                Button("收藏当前页到书签…") {
                    appState.triggerBookmarkPopover()
                }
                .keyboardShortcut("d", modifiers: .command)

                Button("展开/收起右侧 AI 助手") {
                    appState.showAISidePanel.toggle()
                }
                .keyboardShortcut("\\", modifiers: .command)

                Button("纯净写作模式 (Zen)") {
                    appState.toggleZenMode()
                }
                .keyboardShortcut("\\", modifiers: [.command, .shift])

                Button("显示/隐藏大纲目录") {
                    appState.updateEditorPrefs { $0.showOutline.toggle() }
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])

                Divider()

                Button("放大正文字号") {
                    appState.adjustEditorFontSize(delta: 1)
                }
                .keyboardShortcut("=", modifiers: .command)

                Button("缩小正文字号") {
                    appState.adjustEditorFontSize(delta: -1)
                }
                .keyboardShortcut("-", modifiers: .command)

                Button("重置正文字号") {
                    appState.resetEditorFontSize()
                }
                .keyboardShortcut("0", modifiers: .command)

                Divider()

                Button("后退") { appState.goBack() }
                    .keyboardShortcut("[", modifiers: .command)
                Button("前进") { appState.goForward() }
                    .keyboardShortcut("]", modifiers: .command)

                Divider()

                ForEach(1...9, id: \.self) { index in
                    Button(index == 9 ? "切换到最后一个标签页" : "切换到标签页 \(index)") {
                        appState.selectTabAtShortcutIndex(index)
                    }
                    .keyboardShortcut(KeyEquivalent(Character("\(index)")), modifiers: .command)
                }
            }
        }

        Settings {
            SettingsView(appState: appState)
        }

        MenuBarExtra("HarnessNotes", systemImage: "waveform.path.ecg") {
            Button("快速记录 (⌥⇧Space)") {
                QuickCaptureController.shared.toggle()
            }
            Button("将剪贴板存入随记") {
                if let text = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !text.isEmpty {
                    Task {
                        await appState.capture(content: text, source: .clipper)
                        appState.showToast("已将剪贴板内容存入随记")
                    }
                } else {
                    appState.showToast("剪贴板中暂无可存入的文本")
                }
            }
            Button("打开主窗口") {
                NSApp.activate(ignoringOtherApps: true)
            }
            Divider()
            Text("随记：\(appState.entries.count) 条")
            Text("待审修改建议：\(appState.totalPendingHunks) 处")
            Text("主力模型：\(appState.activeReasoningDisplayLabel)")
            Divider()
            Button("退出 HarnessNotes") {
                NSApp.terminate(nil)
            }
            .keyboardShortcut("q")
        }
    }
}

// MARK: - Apple Shortcuts / App Intents（外部捕捉与本地检索入口）

private enum HarnessShortcutsVaultHelper {
    static func currentLayout() -> VaultLayout {
        let savedPath = UserDefaults.standard.string(forKey: "HarnessNotes.vaultPath")
        let useExternal = UserDefaults.standard.bool(forKey: "HarnessNotes.useExternalCacheIndex")
        let url: URL
        if let savedPath, !savedPath.isEmpty {
            url = URL(fileURLWithPath: savedPath, isDirectory: true)
        } else {
            url = VaultLayout.defaultVaultURL
        }
        return VaultLayout(rootURL: url, useExternalCacheIndex: useExternal)
    }
}

struct CaptureRawNoteIntent: AppIntent {
    static let title: LocalizedStringResource = "存入 HarnessNotes 随记"
    static let description = IntentDescription("将文本或剪贴板摘录安全追加到 HarnessNotes 不可变随记流，并自动建立本地语义索引。")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "随记内容")
    var content: String

    @Parameter(title: "标签（可选，逗号分隔）")
    var tags: String?

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let cleaned = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            return .result(value: "随记内容为空，未写入。")
        }

        var finalText = cleaned
        if let tags, !tags.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let formatted = tags
                .split(whereSeparator: { $0 == "," || $0 == "，" || $0.isWhitespace })
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .map { $0.hasPrefix("#") ? $0 : "#\($0)" }
            if !formatted.isEmpty {
                finalText += "\n\n" + formatted.joined(separator: " ")
            }
        }

        let layout = HarnessShortcutsVaultHelper.currentLayout()
        try layout.ensureDirectoriesExist()
        let rawStore = try RawStreamStore(layout: layout)
        let db = try DatabaseManager(databaseURL: layout.databaseFileURL)
        let ingestion = IngestionActor(rawStore: rawStore, database: db)
        let embedder = AppleNLEmbeddingProvider()
        let entry = try await ingestion.ingest(
            content: finalText,
            source: .shortcut,
            extraMetadata: ["via": "apple_shortcuts"],
            embeddingProvider: embedder
        )
        return .result(value: "已存入 HarnessNotes 随记（\(entry.content.count) 字）")
    }
}

struct SearchHarnessVaultIntent: AppIntent {
    static let title: LocalizedStringResource = "搜索 HarnessNotes 知识库"
    static let description = IntentDescription("在本地 HarnessNotes 知识库中执行混合检索，返回最相关的历史随记片段。")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "关键词或问题")
    var query: String

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let cleaned = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            return .result(value: "请输入检索关键词。")
        }
        let layout = HarnessShortcutsVaultHelper.currentLayout()
        try layout.ensureDirectoriesExist()
        let rawStore = try RawStreamStore(layout: layout)
        let db = try DatabaseManager(databaseURL: layout.databaseFileURL)
        let ingestion = IngestionActor(rawStore: rawStore, database: db)
        let embedder = AppleNLEmbeddingProvider()
        let hits = try await ingestion.hybridSearch(
            query: cleaned,
            embeddingProvider: embedder,
            embeddingModelKey: embedder.modelName,
            limit: 5
        )
        guard !hits.isEmpty else {
            return .result(value: "未找到与「\(cleaned)」相关的历史随记。")
        }
        let lines: [String] = hits.enumerated().map { idx, hit in
            let line = hit.entry.content.replacingOccurrences(of: "\n", with: " ")
            return "[\(idx + 1)] \(String(line.prefix(140)))"
        }
        let summary: String = lines.joined(separator: "\n")
        return .result(value: summary)
    }
}

struct HarnessNotesShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: CaptureRawNoteIntent(),
            phrases: [
                "用 \(.applicationName) 记一条随记",
                "Save a note to \(.applicationName)"
            ],
            shortTitle: "存入随记",
            systemImageName: "bolt.fill"
        )
        AppShortcut(
            intent: SearchHarnessVaultIntent(),
            phrases: [
                "在 \(.applicationName) 中搜索",
                "Search \(.applicationName)"
            ],
            shortTitle: "搜索知识库",
            systemImageName: "magnifyingglass"
        )
    }
}
