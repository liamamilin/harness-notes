import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// RStudio 风格的 Source / Visual / 分屏编辑模式
enum EditorViewMode: String, CaseIterable, Identifiable, Hashable {
    case source = "Source"
    case visual = "Visual"
    case split = "分屏"

    var id: String { rawValue }

    var help: String {
        switch self {
        case .source:
            return "源码编辑：直接写 Markdown"
        case .visual:
            return "可视化编辑：Milkdown/ProseMirror 富文本，回写为 Markdown"
        case .split:
            return "左侧 Source、右侧 Visual；焦点方为权威，另一侧节流同步"
        }
    }
}

/// 顶栏分段控件：Source | Visual | 分屏
struct EditorViewModePicker: View {
    @Binding var mode: EditorViewMode
    var includesSplit: Bool = true
    var onWillChange: ((EditorViewMode) -> Void)? = nil

    private var modes: [EditorViewMode] {
        includesSplit ? EditorViewMode.allCases : [.source, .visual]
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(modes) { m in
                Button {
                    guard mode != m else { return }
                    onWillChange?(m)
                    withAnimation(.easeOut(duration: 0.14)) {
                        mode = m
                    }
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
                .help(m.help)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("编辑模式")
    }
}

/// 持久化同一 WKWebView / Milkdown 会话：切模式不重载、分屏按焦点权威同步。
@MainActor @Observable
final class VisualEditSession {
    private(set) var errorMessage: String?
    private(set) var conflictingDraft: String?
    private(set) var sourceLocation: (id: UUID, offset: Int)?

    @ObservationIgnored var sourceCaretOffset = 0
    private(set) var prefersSourceFocusInSplit = true

    @ObservationIgnored let undoManager: UndoManager = {
        let manager = UndoManager()
        manager.groupsByEvent = false
        manager.levelsOfUndo = 60
        return manager
    }()
    @ObservationIgnored private var typingEntry: UndoEntry?
    @ObservationIgnored private var sourceWasLastFocused = true
    @ObservationIgnored private var locationGeneration = 0

    private final class UndoEntry {
        let before: String
        var after: String
        let isSource: Bool
        var time = ProcessInfo.processInfo.systemUptime

        init(before: String, after: String, isSource: Bool) {
            self.before = before
            self.after = after
            self.isSource = isSource
        }
    }

    @ObservationIgnored private var pendingVisualLocation: Int?
    @ObservationIgnored private var webView: WKWebView?
    @ObservationIgnored private var readDocument: (() -> String)?
    @ObservationIgnored private var writeDocument: ((String) -> Void)?
    @ObservationIgnored private var lastSentDocument: String?
    @ObservationIgnored private var pendingHostDocument: (revision: Int, text: String)?
    @ObservationIgnored private var hostRevision = 0
    @ObservationIgnored private var documentReady = false
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var awaitingStart = false
    @ObservationIgnored private var settings = Settings()
    @ObservationIgnored private var lastSentSettings: Settings?
    @ObservationIgnored private var bridge: VisualEditorBridge?
    @ObservationIgnored private let assets = VisualEditorAssets()
    @ObservationIgnored private var saveImage: ((Data, String) async -> String?)?
    @ObservationIgnored private var openWikiLink: ((String) -> Void)?
    @ObservationIgnored private var openDocument: ((URL) -> Void)?
    @ObservationIgnored private var visualHasFocus = false
    @ObservationIgnored private var autofocusRequested = false
    @ObservationIgnored private var pushTask: Task<Void, Never>?
    @ObservationIgnored private var focusTask: Task<Void, Never>?

    /// Source→Visual 在分屏下的节流（接近 Quarto / RStudio 的昂贵转换节流）
    private let sourceToVisualDelayNs: UInt64 = 450_000_000

    struct Settings: Equatable {
        var editable = true
        var showOutline = false
        var horizontal: CGFloat = 42
        var vertical: CGFloat = 28
        var width: CGFloat = 840

        var arguments: [String: Any] {
            ["editable": editable, "showOutline": showOutline,
             "horizontal": horizontal, "vertical": vertical, "width": width]
        }
    }

    func attach(to container: NSView, autoFocus: Bool) {
        if webView == nil {
            guard let entry = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "VisualResources") else {
                errorMessage = "无法载入可视化编辑器。"
                return
            }
            errorMessage = nil
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = .nonPersistent()
            configuration.setURLSchemeHandler(assets, forURLScheme: "harness-asset")
            let bridge = VisualEditorBridge(session: self, entry: entry)
            self.bridge = bridge
            configuration.userContentController.add(bridge, name: "harnessEditor")
            let view = VisualEditorWebView(frame: .zero, configuration: configuration)
            view.editingSession = self
            view.registerForDraggedTypes(view.registeredDraggedTypes + [.fileURL])
            view.navigationDelegate = bridge
            #if DEBUG
            if #available(macOS 13.3, *) { view.isInspectable = true }
            #endif
            webView = view
            bridge.loadPage(in: view)
        }

        guard let webView else { return }
        if webView.superview !== container {
            focusTask?.cancel()
            autofocusRequested = autoFocus
            webView.removeFromSuperview()
            webView.frame = container.bounds
            webView.autoresizingMask = [.width, .height]
            container.addSubview(webView)
        }
        applyPendingLocation()
        focusIfRequested()
    }

    func synchronize(
        document: Binding<String>,
        settings: Settings,
        resolveAssetURL: ((String) -> URL?)?,
        saveImage: ((Data, String) async -> String?)?,
        openWikiLink: ((String) -> Void)?,
        openDocument: ((URL) -> Void)?
    ) {
        connectDocument(document)
        self.settings = settings
        assets.resolve = resolveAssetURL
        self.saveImage = saveImage
        self.openWikiLink = openWikiLink
        self.openDocument = openDocument
        pushSettings()

        if awaitingStart, documentReady, !loaded {
            startEditorIfPossible()
            return
        }

        if loaded, conflictingDraft == nil {
            schedulePushFromHost()
        }
    }

    func connectDocument(_ document: Binding<String>) {
        readDocument = { document.wrappedValue }
        writeDocument = { document.wrappedValue = $0 }
    }

    func sourceDidFocus() {
        sourceWasLastFocused = true
        typingEntry = nil
    }

    func recordEdit(before: String, after: String, isSource: Bool, typing: Bool) {
        guard before != after else { return }
        let time = ProcessInfo.processInfo.systemUptime
        if typing, let entry = typingEntry, entry.isSource == isSource, entry.after == before,
           time - entry.time < 0.55 {
            entry.after = after
            entry.time = time
            return
        }
        let entry = UndoEntry(before: before, after: after, isSource: isSource)
        typingEntry = typing ? entry : nil
        undoManager.beginUndoGrouping()
        undoManager.registerUndo(withTarget: self) { session in
            MainActor.assumeIsolated { session.restore(entry.before, replacing: entry.after) }
        }
        undoManager.setActionName("编辑文稿")
        undoManager.endUndoGrouping()
    }

    func performHistoryStep(redo: Bool) {
        guard conflictingDraft == nil else { return }
        typingEntry = nil
        if redo { undoManager.redo() } else { undoManager.undo() }
    }

    private func restore(_ text: String, replacing expected: String) {
        guard readDocument?() == expected, conflictingDraft == nil else { return }
        undoManager.registerUndo(withTarget: self) { session in
            MainActor.assumeIsolated { session.restore(expected, replacing: text) }
        }
        writeDocument?(text)
        schedulePushFromHost(force: true)
    }

    func resolveConflict(keepVisualDraft: Bool) {
        guard let conflictingDraft else { return }
        self.conflictingDraft = nil
        if keepVisualDraft {
            if let before = readDocument?() { recordEdit(before: before, after: conflictingDraft, isSource: false, typing: false) }
            writeDocument?(conflictingDraft)
        }
        lastSentDocument = nil
        pendingHostDocument = nil
        schedulePushFromHost(force: true)
        pushSettings()
    }

    func transferPosition(from current: EditorViewMode, to next: EditorViewMode) {
        focusTask?.cancel()
        autofocusRequested = false
        typingEntry = nil
        locationGeneration += 1
        let fromSource = current == .source || (current == .split && sourceWasLastFocused)
        if next == .split { prefersSourceFocusInSplit = fromSource }
        if fromSource && next != .source {
            pendingVisualLocation = sourceCaretOffset
            schedulePushFromHost(force: true)
        } else if !fromSource && (next == .source || next == .split) {
            pendingVisualLocation = nil
            captureVisualSourcePosition()
        } else if current == .split && next == .visual {
            schedulePushFromHost(force: true)
        } else if next == .source {
            sourceLocation = (UUID(), sourceCaretOffset)
        }
    }

    fileprivate func receive(_ message: [String: Any]) {
        guard let type = message["type"] as? String else { return }
        switch type {
        case "ready":
            documentReady = true
            startEditorIfPossible()
        case "loaded":
            guard acknowledgeHostDocument(message, applied: true) else { return }
            loaded = true
            awaitingStart = false
            schedulePushFromHost(force: true)
            applyPendingLocation()
            focusIfRequested()
        case "documentAcknowledged":
            guard acknowledgeHostDocument(message, applied: message["applied"] as? Bool == true) else { return }
            schedulePushFromHost()
        case "edit":
            guard let previous = message["previous"] as? String,
                  let edited = message["markdown"] as? String,
                  let current = readDocument?() else { return }
            if current == previous || current == edited {
                recordEdit(before: current, after: edited, isSource: false, typing: message["typing"] as? Bool == true)
                lastSentDocument = edited
                writeDocument?(edited)
            } else {
                conflictingDraft = edited
                pushSettings()
            }
        case "focus":
            visualHasFocus = true
            sourceWasLastFocused = false
            typingEntry = nil
            // 点击 Visual 时，先接上 Source 最新一笔尚在节流窗口内的编辑。
            schedulePushFromHost(force: true)
        case "blur":
            visualHasFocus = false
            // 失焦后把 Source 侧可能积压的改动灌进来
            schedulePushFromHost(force: true)
        case "undo", "redo":
            performHistoryStep(redo: type == "redo")
        case "openLink":
            if let target = message["target"] as? String { openLink(target, wiki: message["kind"] as? String == "wiki") }
        case "copyCode":
            if let text = message["text"] as? String {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
        case "importImage":
            if let id = message["id"] as? String, let payload = message["data"] as? String {
                importImage(id: id, payload: payload)
            }
        case "error":
            loadFailed()
        default:
            break
        }
    }

    private func openLink(_ target: String, wiki: Bool) {
        if wiki { openWikiLink?(target); return }
        guard let url = URL(string: target) else { return }
        if let scheme = url.scheme?.lowercased() {
            if ["https", "http", "mailto"].contains(scheme) { NSWorkspace.shared.open(url) }
        } else if url.host == nil, url.pathExtension.lowercased() == "md",
                  let destination = assets.resolve?(url.path), destination.isFileURL,
                  FileManager.default.fileExists(atPath: destination.path) {
            openDocument?(destination)
        }
    }

    private func importImage(id: String, payload: String) {
        let limit = 15 * 1024 * 1024
        guard canImportImages, payload.utf8.count <= (limit + 2) / 3 * 4,
              let data = Data(base64Encoded: payload) else {
            finishImageImport(id: id, error: "无法导入此图片")
            return
        }
        importImage(id: id, data: data)
    }

    fileprivate var canImportImages: Bool { loaded && settings.editable && conflictingDraft == nil && saveImage != nil }

    fileprivate func importDroppedImage(_ url: URL, at point: NSPoint) {
        guard canImportImages, let webView else { return }
        let id = UUID().uuidString
        Task { @MainActor in
            let accepted = try? await webView.callAsyncJavaScript(
                "return harnessVisual.beginImageDrop({id, x, y})",
                arguments: ["id": id, "x": point.x, "y": point.y], in: nil, contentWorld: .page
            ) as? Bool
            guard accepted == true else { return }
            guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  size <= 15 * 1024 * 1024, let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
                finishImageImport(id: id, error: "图片无法读取或超过 15 MB")
                return
            }
            importImage(id: id, data: data)
        }
    }

    private func importImage(id: String, data: Data) {
        guard canImportImages, data.count <= 15 * 1024 * 1024,
              let image = CGImageSourceCreateWithData(data as CFData, nil),
              let identifier = CGImageSourceGetType(image) as String?,
              let format = UTType(identifier),
              let ext = format.preferredFilenameExtension,
              ["png", "jpg", "jpeg", "gif", "webp", "tiff", "tif", "heic", "heif"].contains(ext),
              let saveImage else {
            finishImageImport(id: id, error: "无法导入此图片")
            return
        }
        Task { @MainActor in
            if let path = await saveImage(data, ext) {
                finishImageImport(id: id, path: path)
            } else {
                finishImageImport(id: id, error: "无法将图片保存到文档的附件目录")
            }
        }
    }

    private func finishImageImport(id: String, path: String = "", error: String = "") {
        evaluate("harnessVisual.receiveImage({id, path, error})", arguments: ["id": id, "path": path, "error": error])
    }

    static func saveImageBesideDocument(_ document: URL, data: Data, extension ext: String) -> String? {
        let folder = document.deletingLastPathComponent().appendingPathComponent("assets", isDirectory: true)
        let filename = "\(UUID().uuidString.lowercased()).\(ext)"
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: folder.appendingPathComponent(filename), options: .atomic)
            return "assets/\(filename)"
        } catch {
            return nil
        }
    }

    fileprivate func loadFailed() {
        errorMessage = "可视化编辑器加载失败"
        loaded = false
        documentReady = false
        awaitingStart = false
        visualHasFocus = false
        pushTask?.cancel()
        focusTask?.cancel()
        pendingHostDocument = nil
        lastSentDocument = nil
        lastSentSettings = nil
    }

    func reload() {
        errorMessage = nil
        if let webView { bridge?.loadPage(in: webView) }
    }

    // MARK: - Private

    private func startEditorIfPossible() {
        guard !loaded, pendingHostDocument == nil else { return }
        guard documentReady, let text = readDocument?() else {
            awaitingStart = true
            return
        }
        awaitingStart = false
        let revision = beginHostDocument(text)
        var effective = settings
        effective.editable = settings.editable && conflictingDraft == nil
        lastSentSettings = effective
        evaluate(
            "harnessVisual.configure(settings); return await harnessVisual.start(markdown, revision)",
            arguments: ["markdown": text, "revision": revision, "settings": effective.arguments],
            documentRevision: revision
        )
    }

    /// 宿主文档变更 → Visual。Visual 持焦时跳过，避免打字被 Source 回灌打断。
    private func schedulePushFromHost(force: Bool = false) {
        guard loaded, let text = readDocument?(), text != (pendingHostDocument?.text ?? lastSentDocument) else { return }
        guard conflictingDraft == nil else { return }

        if force {
            pushTask?.cancel()
            applyHostDocument(text)
            return
        }

        guard !visualOwnsInput else { return }

        pushTask?.cancel()
        pushTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: sourceToVisualDelayNs)
            guard !Task.isCancelled else { return }
            guard !visualOwnsInput, conflictingDraft == nil else { return }
            guard let latest = readDocument?(), latest != (pendingHostDocument?.text ?? lastSentDocument) else { return }
            applyHostDocument(latest)
        }
    }

    private var visualOwnsInput: Bool {
        guard visualHasFocus, let webView, let responder = webView.window?.firstResponder as? NSView else { return false }
        return responder === webView || responder.isDescendant(of: webView)
    }

    private func applyHostDocument(_ text: String) {
        let revision = beginHostDocument(text)
        evaluate(
            "harnessVisual.setDocument(markdown, revision)",
            arguments: ["markdown": text, "revision": revision],
            documentRevision: revision
        )
    }

    private func beginHostDocument(_ text: String) -> Int {
        hostRevision += 1
        pendingHostDocument = (hostRevision, text)
        return hostRevision
    }

    private func acknowledgeHostDocument(_ message: [String: Any], applied: Bool) -> Bool {
        guard let pending = pendingHostDocument, message["revision"] as? Int == pending.revision else { return false }
        pendingHostDocument = nil
        if applied { lastSentDocument = pending.text }
        return true
    }

    private func applyPendingLocation() {
        guard loaded, let offset = pendingVisualLocation else { return }
        pendingVisualLocation = nil
        evaluate("harnessVisual.revealSourcePosition(position)", arguments: ["position": offset])
    }

    private func captureVisualSourcePosition() {
        guard let webView, loaded else { return }
        let generation = locationGeneration
        Task { @MainActor in
            guard let result = try? await webView.callAsyncJavaScript(
                "return harnessVisual.sourcePosition()",
                arguments: [:],
                in: nil,
                contentWorld: .page
            ), let offset = result as? Int, generation == locationGeneration else { return }
            sourceLocation = (UUID(), offset)
        }
    }

    private func focusIfRequested() {
        guard loaded, autofocusRequested, settings.editable,
              let webView, let container = webView.superview else { return }
        autofocusRequested = false
        focusTask = Task { @MainActor in
            // 等 SwiftUI 完成挂载 / 模式切换动画
            try? await Task.sleep(nanoseconds: 80_000_000)
            guard !Task.isCancelled, webView.superview === container, settings.editable,
                  conflictingDraft == nil, webView.window?.makeFirstResponder(webView) == true else { return }
            evaluate("harnessVisual.focus()", arguments: [:])
        }
    }

    private func pushSettings() {
        guard documentReady else { return }
        var effective = settings
        effective.editable = settings.editable && conflictingDraft == nil
        guard effective != lastSentSettings else { return }
        lastSentSettings = effective
        evaluate("window.harnessVisual?.configure(settings)", arguments: ["settings": effective.arguments])
    }

    private func evaluate(_ script: String, arguments: [String: Any], documentRevision: Int? = nil) {
        guard let webView else { return }
        Task { @MainActor in
            do {
                _ = try await webView.callAsyncJavaScript(script, arguments: arguments, in: nil, contentWorld: .page)
            } catch {
                if let documentRevision, pendingHostDocument?.revision == documentRevision { loadFailed() }
            }
        }
    }
}

@MainActor
private final class VisualEditorWebView: WKWebView {
    weak var editingSession: VisualEditSession?

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if imageURL(from: sender) != nil { return .copy }
        return super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if imageURL(from: sender) != nil { return .copy }
        return super.draggingUpdated(sender)
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        imageURL(from: sender) != nil || super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard let url = imageURL(from: sender) else { return super.performDragOperation(sender) }
        var point = convert(sender.draggingLocation, from: nil)
        if !isFlipped { point.y = bounds.height - point.y }
        editingSession?.importDroppedImage(url, at: point)
        return true
    }

    private func imageURL(from sender: any NSDraggingInfo) -> URL? {
        guard editingSession?.canImportImages == true else { return nil }
        let files = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        return files?.first { UTType(filenameExtension: $0.pathExtension)?.conforms(to: .image) == true }
    }
}

@MainActor
private final class VisualEditorBridge: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    private weak var session: VisualEditSession?
    private let entry: URL

    init(session: VisualEditSession, entry: URL) {
        self.session = session
        self.entry = entry.resolvingSymlinksInPath()
    }

    func loadPage(in webView: WKWebView) {
        webView.loadFileURL(entry, allowingReadAccessTo: entry.deletingLastPathComponent())
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let value = message.body as? [String: Any] else { return }
        session?.receive(value)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        navigationAction.request.url?.resolvingSymlinksInPath() == entry ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        session?.loadFailed()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        session?.loadFailed()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        session?.loadFailed()
    }
}

@MainActor
private final class VisualEditorAssets: NSObject, WKURLSchemeHandler {
    var resolve: ((String) -> URL?)?

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let requestURL = task.request.url, requestURL.host == "local",
              let path = requestURL.path(percentEncoded: true).dropFirst().removingPercentEncoding,
              let file = resolve?(path), file.isFileURL,
              let type = UTType(filenameExtension: file.pathExtension), type.conforms(to: .image),
              let mime = type.preferredMIMEType, let data = try? Data(contentsOf: file, options: .mappedIfSafe) else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        task.didReceive(URLResponse(url: requestURL, mimeType: mime, expectedContentLength: data.count, textEncodingName: nil))
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}

struct VisualMarkdownCanvas: View {
    let session: VisualEditSession
    @Binding var markdown: String
    var horizontalPadding: CGFloat = 42
    var verticalPadding: CGFloat = 28
    var maxContentWidth: CGFloat = 840
    var resolveAssetURL: ((String) -> URL?)?
    var saveImage: ((Data, String) async -> String?)? = nil
    var openWikiLink: ((String) -> Void)? = nil
    var openDocument: ((URL) -> Void)? = nil
    var isEditable = true
    var autoFocus = true
    var showOutline = false
    @State private var showDiagramPreview = false

    var body: some View {
        VStack(spacing: 0) {
            if let message = session.errorMessage {
                ContentUnavailableView {
                    Label(message, systemImage: "exclamationmark.triangle")
                } description: {
                    Text("可切回 Source 继续编辑。")
                } actions: {
                    Button("重新载入可视化编辑器") { session.reload() }
                }
            } else {
                if session.conflictingDraft != nil {
                    HStack(spacing: 10) {
                        Text("Source 与 Visual 同时有未合并修改。")
                            .font(.system(size: 12))
                        Spacer()
                        Button("保留 Visual") { session.resolveConflict(keepVisualDraft: true) }
                        Button("载入 Source") { session.resolveConflict(keepVisualDraft: false) }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color.orange.opacity(0.12))
                }
                if markdown.contains("```mermaid") {
                    HStack {
                        Spacer()
                        Button("图表预览") { showDiagramPreview = true }
                            .buttonStyle(.plain)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                }
                VisualEditorHost(
                    session: session,
                    document: $markdown,
                    settings: .init(
                        editable: isEditable,
                        showOutline: showOutline,
                        horizontal: horizontalPadding,
                        vertical: verticalPadding,
                        width: maxContentWidth
                    ),
                    resolveAssetURL: resolveAssetURL,
                    saveImage: saveImage,
                    openWikiLink: openWikiLink,
                    openDocument: openDocument,
                    autoFocus: autoFocus
                )
            }
        }
        .sheet(isPresented: $showDiagramPreview) {
            VStack(spacing: 0) {
                HStack {
                    Text("Mermaid 预览")
                        .font(.headline)
                    Spacer()
                    Button("关闭") { showDiagramPreview = false }
                }
                .padding(14)
                ScrollView {
                    RenderedMarkdownBlocks(markdown: markdown, resolveAssetURL: resolveAssetURL)
                        .padding(24)
                }
            }
            .frame(minWidth: 620, minHeight: 460)
        }
    }
}

private struct VisualEditorHost: NSViewRepresentable {
    let session: VisualEditSession
    let document: Binding<String>
    let settings: VisualEditSession.Settings
    let resolveAssetURL: ((String) -> URL?)?
    let saveImage: ((Data, String) async -> String?)?
    let openWikiLink: ((String) -> Void)?
    let openDocument: ((URL) -> Void)?
    let autoFocus: Bool

    func makeNSView(context: Context) -> NSView {
        let container = NSView(frame: .zero)
        synchronize()
        session.attach(to: container, autoFocus: autoFocus)
        return container
    }

    func updateNSView(_ view: NSView, context: Context) {
        synchronize()
        if session.errorMessage == nil {
            session.attach(to: view, autoFocus: autoFocus)
        }
    }

    private func synchronize() {
        session.synchronize(document: document, settings: settings, resolveAssetURL: resolveAssetURL,
                            saveImage: saveImage, openWikiLink: openWikiLink, openDocument: openDocument)
    }
}
