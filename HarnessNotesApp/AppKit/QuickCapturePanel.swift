import AppKit
import Carbon
import HarnessCore
import SwiftUI

/// Spotlight 风格全局 Quick Capture 悬浮窗（NSPanel）+ 全局热键（Option + Shift + Space）
@MainActor
final class QuickCaptureController {
    static let shared = QuickCaptureController()

    private var panel: NSPanel?
    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?
    private var resignKeyObserver: NSObjectProtocol?
    private weak var appState: AppState?

    static let didShowNotification = Notification.Name("HarnessNotes.quickCaptureDidShow")

    private init() {}

    func configure(appState: AppState) {
        self.appState = appState
        registerGlobalHotKey()
    }

    func toggle() {
        if let panel, panel.isVisible {
            hide()
        } else {
            show()
        }
    }

    func show() {
        guard let appState else { return }
        if panel == nil {
            createPanel(appState: appState)
        }
        guard let panel else { return }
        centerPanelOnActiveScreen(panel)
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        NotificationCenter.default.post(name: Self.didShowNotification, object: nil)
    }

    func hide() {
        panel?.orderOut(nil)
    }

    private func createPanel(appState: AppState) {
        let rootView = QuickCaptureHUDView(
            appState: appState,
            onDismiss: { [weak self] in
                self?.hide()
            }
        )
        let hostingView = NSHostingView(rootView: rootView)

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 620, height: 210),
            styleMask: [.titled, .closable, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.contentView = hostingView
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        self.panel = panel

        resignKeyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.hide()
            }
        }
    }

    private func centerPanelOnActiveScreen(_ panel: NSPanel) {
        let mouseLocation = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouseLocation, $0.frame, false) } ?? NSScreen.main
        guard let frame = screen?.visibleFrame else { return }
        let width = panel.frame.width
        let height = panel.frame.height
        let x = frame.midX - width / 2
        let y = frame.maxY - height - frame.height * 0.22
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }

    // 注册全局快捷键：Option + Shift + Space（不依赖辅助功能权限）
    private func registerGlobalHotKey() {
        guard hotKeyRef == nil else { return }

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let callback: EventHandlerUPP = { _, _, _ in
            Task { @MainActor in
                QuickCaptureController.shared.toggle()
            }
            return noErr
        }

        InstallEventHandler(
            GetApplicationEventTarget(),
            callback,
            1,
            &eventType,
            nil,
            &eventHandlerRef
        )

        let hotKeyID = EventHotKeyID(signature: OSType(0x484E5143), id: 1) // 'HNQC'
        let modifiers = UInt32(optionKey | shiftKey)
        let keyCode = UInt32(kVK_Space)

        RegisterEventHotKey(
            keyCode,
            modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
    }
}

private struct QuickCaptureHUDView: View {
    @Bindable var appState: AppState
    let onDismiss: () -> Void

    @State private var draft = ""
    @State private var selectedSource: EntrySource = .quickCapture
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "bolt.circle.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.tint)
                Text("快速记录 · 存入随记")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("", selection: $selectedSource) {
                    ForEach([EntrySource.quickCapture, .clipper, .voice], id: \.self) { src in
                        Text(src.displayName).tag(src)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 196)
                .controlSize(.small)
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 8)

            Divider().opacity(0.4)

            TextEditor(text: $draft)
                .font(.system(size: 15))
                .scrollContentBackground(.hidden)
                .focused($isFocused)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .frame(minHeight: 96, maxHeight: 120)
                .overlay(alignment: .topLeading) {
                    if draft.isEmpty {
                        Text("随手记下一个念头、摘录或决定… 无需标题，无需分类（支持 #标签）")
                            .font(.system(size: 14))
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 19)
                            .padding(.vertical, 10)
                            .allowsHitTesting(false)
                    }
                }

            Divider().opacity(0.4)

            HStack {
                Text("快捷键 ⌥⇧Space 唤起 · Esc 关闭")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                Spacer()
                Button("取消") {
                    onDismiss()
                }
                .keyboardShortcut(.cancelAction)
                .controlSize(.small)

                Button {
                    submit()
                } label: {
                    Label("存入随记", systemImage: "return")
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .controlSize(.small)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .background(.ultraThickMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(.primary.opacity(0.12), lineWidth: 1)
        )
        .onAppear {
            isFocused = true
        }
        .onReceive(NotificationCenter.default.publisher(for: QuickCaptureController.didShowNotification)) { _ in
            isFocused = true
        }
    }

    private func submit() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        draft = ""
        onDismiss()
        Task {
            await appState.capture(content: text, source: selectedSource)
        }
    }
}
