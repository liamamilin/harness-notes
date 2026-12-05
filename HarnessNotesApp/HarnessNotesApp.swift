import AppKit
import HarnessCore
import SwiftUI

@main
struct HarnessNotesApp: App {
    @State private var appState = AppState()

    var body: some Scene {
        WindowGroup("HarnessNotes") {
            RootShellView(appState: appState)
                .frame(minWidth: 960, minHeight: 620)
                .onAppear {
                    QuickCaptureController.shared.configure(appState: appState)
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

                Button("关闭当前标签页") {
                    appState.closeTab(appState.activeTabID)
                }
                .keyboardShortcut("w", modifiers: .command)

                Button("快速记录浮窗") {
                    QuickCaptureController.shared.toggle()
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])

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
            }
        }

        Settings {
            SettingsView(appState: appState)
        }

        MenuBarExtra("HarnessNotes", systemImage: "waveform.path.ecg") {
            Button("快速记录 (⌥⇧Space)") {
                QuickCaptureController.shared.toggle()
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
