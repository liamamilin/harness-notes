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
    private let speech = QuickCaptureSpeech()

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
        speech.interrupt()
        panel?.orderOut(nil)
    }

    func closeForVaultSwitch() {
        if let resignKeyObserver { NotificationCenter.default.removeObserver(resignKeyObserver) }
        resignKeyObserver = nil
        hide()
        panel = nil
    }

    private func createPanel(appState: AppState) {
        let rootView = QuickCaptureHUDView(
            appState: appState,
            layout: appState.vaultLayout,
            speech: speech,
            onVoiceModeChanged: { [weak self] isVoiceMode in
                self?.resizePanel(isVoiceMode: isVoiceMode)
            },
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
                guard let self, let panel = self.panel, panel.isVisible, !panel.isKeyWindow,
                      self.speech.phase != .authorizing else { return }
                self.hide()
            }
        }
    }

    private func resizePanel(isVoiceMode: Bool) {
        guard let panel else { return }
        var frame = panel.frame
        let content = NSRect(x: 0, y: 0, width: frame.width, height: isVoiceMode ? 250 : 210)
        let height = panel.frameRect(forContentRect: content).height
        frame.origin.y += frame.height - height
        frame.size.height = height
        panel.setFrame(frame, display: true)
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

private struct QuickCaptureDraft: Codable {
    var id = UUID()
    var text = ""
    var source: EntrySource = .quickCapture
    var submittedAt: Date?

    static func load(from layout: VaultLayout) throws -> Self {
        do {
            return try JSONDecoder().decode(Self.self, from: Data(contentsOf: fileURL(in: layout)))
        } catch CocoaError.fileReadNoSuchFile {
            return Self()
        }
    }

    func save(in layout: VaultLayout) throws {
        if text.isEmpty {
            try Self.clear(in: layout)
        } else {
            try JSONEncoder().encode(self).write(to: Self.fileURL(in: layout), options: .atomic)
        }
    }

    static func clear(in layout: VaultLayout) throws {
        do {
            try FileManager.default.removeItem(at: fileURL(in: layout))
        } catch CocoaError.fileNoSuchFile {
            // A fresh Vault has no draft file to remove.
        }
    }

    private static func fileURL(in layout: VaultLayout) -> URL {
        layout.compiledDirectoryURL.appendingPathComponent("quick_capture_draft.json")
    }
}

private struct QuickCaptureHUDView: View {
    @Bindable var appState: AppState
    let layout: VaultLayout
    let speech: QuickCaptureSpeech
    let onVoiceModeChanged: (Bool) -> Void
    let onDismiss: () -> Void

    @AppStorage("HarnessNotes.quickCaptureSpeechLanguage") private var speechLanguage =
        Locale.preferredLanguages.first?.hasPrefix("en") == true ? "en-US" : "zh-CN"
    @State private var draft = QuickCaptureDraft()
    @State private var isReady = false
    @State private var recoveryFailed = false
    @State private var restoredDraft = false
    @State private var draftWriteFailed = false
    @State private var isSubmitting = false
    @State private var saveFailed = false
    @FocusState private var isFocused: Bool

    private var selectedSource: EntrySource { draft.source }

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
                Picker("", selection: Binding(get: { selectedSource }, set: { source in
                    draft.source = source
                    persistDraft()
                })) {
                    ForEach([EntrySource.quickCapture, .clipper, .voice], id: \.self) { src in
                        Text(src.displayName).tag(src)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 196)
                .controlSize(.small)
                .disabled(!isReady || speech.isTranscribing || isSubmitting)
                .help("选择随记来源。语音模式可在本机转写录音。")
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 8)

            Divider().opacity(0.4)

            if selectedSource == .voice {
                voiceControls
            }

            TextEditor(text: speech.isTranscribing
                ? .constant(draftWithTranscript(speech.transcript))
                : Binding(get: { draft.text }, set: updateDraftText))
                .font(.system(size: 15))
                .scrollContentBackground(.hidden)
                .accessibilityLabel("速记草稿")
                .focused($isFocused)
                .disabled(!isReady || isSubmitting || speech.isTranscribing)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .frame(minHeight: 96, maxHeight: 120)
                .overlay(alignment: .topLeading) {
                    if draft.text.isEmpty && speech.transcript.isEmpty {
                        Text(speech.phase == .recording ? "开始说话…" : "随手记下一个念头、摘录或决定… 无需标题，无需分类（支持 #标签）")
                            .font(.system(size: 14))
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 19)
                            .padding(.vertical, 10)
                            .allowsHitTesting(false)
                    }
                }

            Divider().opacity(0.4)

            HStack {
                Text(footerMessage)
                    .font(.caption)
                    .foregroundStyle(saveFailed || draftWriteFailed || recoveryFailed ? Color.orange : Color.secondary)
                    .lineLimit(2)
                Spacer()
                Button("取消") {
                    onDismiss()
                }
                .keyboardShortcut(.cancelAction)
                .controlSize(.small)

                Button {
                    if recoveryFailed {
                        Task { await restoreDraft() }
                    } else {
                        submit()
                    }
                } label: {
                    Label(recoveryFailed ? "重新读取" : (isSubmitting ? "保存中…" : "存入随记"), systemImage: "return")
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!recoveryFailed && (
                    !isReady || isSubmitting || speech.isTranscribing || draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ))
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
        .task { await restoreDraft() }
        .onReceive(NotificationCenter.default.publisher(for: QuickCaptureController.didShowNotification)) { _ in
            if !speech.isBusy { isFocused = true }
        }
        .onChange(of: selectedSource) { _, source in
            if source != .voice && speech.phase == .authorizing { speech.interrupt() }
            onVoiceModeChanged(source == .voice)
        }
        .onChange(of: speech.phase) { _, phase in
            if phase == .idle { isFocused = true }
        }
    }

    private var footerMessage: String {
        if recoveryFailed { return "无法读取速记草稿。检查资料库后可重新读取。" }
        if !isReady { return "正在读取速记草稿…" }
        if saveFailed { return "保存失败，草稿仍在。请检查资料库后重试。" }
        if draftWriteFailed { return "草稿暂未写入磁盘。请检查资料库后重试。" }
        if selectedSource == .voice {
            if speech.phase == .authorizing { return "等待期间仍可编辑并保存文字。" }
            if let message = speech.message { return message }
        }
        if restoredDraft { return "已恢复上次的速记草稿。" }
        if selectedSource == .voice { return "转写完成后可修改文字，再存入随记。" }
        return "快捷键 ⌥⇧Space 唤起 · Esc 关闭"
    }

    private var voiceControls: some View {
        HStack(spacing: 10) {
            Button {
                if speech.phase == .recording {
                    speech.stop()
                } else if speech.phase == .authorizing {
                    speech.interrupt()
                } else {
                    speech.start(locale: Locale(identifier: speechLanguage)) { text in
                        updateDraftText(draftWithTranscript(text))
                    }
                }
            } label: {
                switch speech.phase {
                case .recording:
                    Label("停止录音", systemImage: "stop.circle.fill").foregroundStyle(Color.red)
                case .authorizing:
                    Label("取消等待", systemImage: "xmark.circle")
                case .idle, .finishing:
                    Label("开始录音", systemImage: "mic.fill")
                }
            }
            .disabled(isSubmitting || speech.phase == .finishing)

            Picker("转写语言", selection: $speechLanguage) {
                Text("普通话").tag("zh-CN")
                Text("English").tag("en-US")
            }
            .labelsHidden()
            .accessibilityLabel("转写语言")
            .frame(width: 96)
            .disabled(speech.isBusy || isSubmitting)

            Text(voiceStatus)
                .font(.caption)
                .foregroundStyle(speech.phase == .recording ? Color.red : Color.secondary)
            Spacer()
        }
        .controlSize(.small)
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
    }

    private var voiceStatus: String {
        switch speech.phase {
        case .idle: "音频仅在本机转写"
        case .authorizing: "等待系统权限确认…"
        case .recording: "录音中 · 本机转写"
        case .finishing: "正在完成转写…"
        }
    }

    private func draftWithTranscript(_ transcript: String) -> String {
        let draft = draft.text
        guard !transcript.isEmpty else { return draft }
        let separator = draft.isEmpty || draft.hasSuffix("\n") ? "" : "\n"
        return draft + separator + transcript
    }

    private func restoreDraft() async {
        guard !isReady else { return }
        recoveryFailed = false
        do {
            let saved = try QuickCaptureDraft.load(from: layout)
            if saved.submittedAt != nil {
                let rawStore = try RawStreamStore(layout: layout)
                if let committed = try await rawStore.read(ids: [saved.id]).first {
                    // The previous process stopped after append but before clearing its draft.
                    try? QuickCaptureDraft.clear(in: layout)
                    draft = QuickCaptureDraft(source: committed.source)
                    isReady = true
                    isFocused = true
                    return
                }
            }
            draft = saved
            restoredDraft = !saved.text.isEmpty
            isReady = true
            isFocused = true
        } catch {
            recoveryFailed = true
        }
    }

    private func updateDraftText(_ text: String) {
        guard text != draft.text else { return }
        if text.isEmpty {
            draft = QuickCaptureDraft(source: selectedSource)
        } else {
            draft.text = text
        }
        restoredDraft = false
        saveFailed = false
        persistDraft()
    }

    private func persistDraft() {
        do {
            try draft.save(in: layout)
            draftWriteFailed = false
        } catch {
            draftWriteFailed = true
        }
    }

    private func submit() {
        let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isReady, !isSubmitting, !speech.isTranscribing, !text.isEmpty else { return }
        if speech.phase == .authorizing { speech.interrupt() }
        let submittedAt = draft.submittedAt ?? Date()
        draft.submittedAt = submittedAt
        // Persist the submission identity before append so a retry after a crash uses the same entry.
        persistDraft()
        guard !draftWriteFailed else { return }
        let entry = RawEntry(id: draft.id, createdAt: submittedAt, content: text, source: selectedSource)
        isSubmitting = true
        saveFailed = false
        Task {
            defer { isSubmitting = false }
            guard appState.vaultLayout == layout else { return }
            if await appState.capture(entry, deduplicateByID: true, showError: false) {
                try? QuickCaptureDraft.clear(in: layout)
                draft = QuickCaptureDraft(source: entry.source)
                if appState.vaultLayout == layout { onDismiss() }
            } else {
                saveFailed = true
                isFocused = true
            }
        }
    }
}
