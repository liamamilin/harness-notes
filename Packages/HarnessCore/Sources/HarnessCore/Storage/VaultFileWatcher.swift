import CoreServices
import Foundation

/// macOS 原生 FSEvents 文件热监听：
/// 当用户在 VS Code / Obsidian / 终端修改本地 anchors/*.md 或 policy/constitution.yaml 时，
/// 自动去抖通知 App 无感热重载，保持本地透明互操作。
public final class VaultFileWatcher: @unchecked Sendable {
    public struct ChangeEvent: Sendable {
        public let touchedAnchors: Bool
        public let touchedPolicy: Bool
    }

    private let lock = NSLock()
    private var streamRef: FSEventStreamRef?
    private let queue = DispatchQueue(label: "com.harnessnotes.vault.fsevents", qos: .utility)
    private let onChange: @Sendable (ChangeEvent) -> Void
    private var anchorsPath: String
    private var policyPath: String
    private var pendingWorkItem: DispatchWorkItem?
    private var pendingAnchors = false
    private var pendingPolicy = false

    public init(layout: VaultLayout, onChange: @escaping @Sendable (ChangeEvent) -> Void) {
        self.anchorsPath = layout.anchorsDirectoryURL.standardizedFileURL.path
        self.policyPath = layout.policyDirectoryURL.standardizedFileURL.path
        self.onChange = onChange
    }

    deinit {
        stop()
    }

    public func start() {
        lock.lock()
        defer { lock.unlock() }
        guard streamRef == nil else { return }

        let pathsToWatch = [anchorsPath, policyPath] as CFArray
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )

        let callback: FSEventStreamCallback = { _, clientCallBackInfo, numEvents, eventPaths, _, _ in
            guard let info = clientCallBackInfo else { return }
            let watcher = Unmanaged<VaultFileWatcher>.fromOpaque(info).takeUnretainedValue()
            guard let paths = unsafeBitCast(eventPaths, to: NSArray.self) as? [String] else { return }
            watcher.handleRawPaths(Array(paths.prefix(numEvents)))
        }

        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes |
            kFSEventStreamCreateFlagFileEvents |
            kFSEventStreamCreateFlagNoDefer
        )

        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            callback,
            &context,
            pathsToWatch,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.35,
            flags
        ) else {
            return
        }

        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
        self.streamRef = stream
    }

    public func stop() {
        lock.lock()
        let stream = streamRef
        streamRef = nil
        pendingWorkItem?.cancel()
        pendingWorkItem = nil
        lock.unlock()

        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }

    private func handleRawPaths(_ paths: [String]) {
        var hitAnchors = false
        var hitPolicy = false

        for path in paths {
            // 忽略隐藏快照文件与临时交换文件
            let name = URL(fileURLWithPath: path).lastPathComponent
            if name.hasPrefix(".") || path.contains("/.history/") {
                continue
            }
            if path.hasPrefix(anchorsPath) && path.hasSuffix(".md") {
                hitAnchors = true
            }
            if path.hasPrefix(policyPath) && (name == "constitution.yaml" || name == "bookmarks.json") {
                hitPolicy = true
            }
        }

        guard hitAnchors || hitPolicy else { return }

        lock.lock()
        pendingAnchors = pendingAnchors || hitAnchors
        pendingPolicy = pendingPolicy || hitPolicy
        pendingWorkItem?.cancel()

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let event = ChangeEvent(touchedAnchors: self.pendingAnchors, touchedPolicy: self.pendingPolicy)
            self.pendingAnchors = false
            self.pendingPolicy = false
            self.lock.unlock()
            self.onChange(event)
        }
        pendingWorkItem = work
        lock.unlock()

        queue.asyncAfter(deadline: .now() + 0.45, execute: work)
    }
}
