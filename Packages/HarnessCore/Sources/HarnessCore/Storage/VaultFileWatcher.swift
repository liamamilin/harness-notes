import CoreServices
import Foundation

/// macOS 原生 FSEvents 文件热监听：
/// 当用户在 VS Code / Obsidian / 终端修改本地 anchors/*.md 或 policy/constitution.yaml 时，
/// 自动去抖通知 App 无感热重载，保持本地透明互操作。
public final class VaultFileWatcher: @unchecked Sendable {
    public struct ChangeEvent: OptionSet, Sendable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }

        public static let anchors = Self(rawValue: 1 << 0)
        public static let policy = Self(rawValue: 1 << 1)
        public static let raw = Self(rawValue: 1 << 2)
        public static let proposals = Self(rawValue: 1 << 3)
    }

    private let lock = NSLock()
    private var streamRef: FSEventStreamRef?
    private let queue = DispatchQueue(label: "com.harnessnotes.vault.fsevents", qos: .utility)
    private let onChange: @Sendable (ChangeEvent) -> Void
    private let anchorsPath: String
    private let policyPath: String
    private let rawPath: String
    private let compiledPath: String
    private var pendingWorkItem: DispatchWorkItem?
    private var pending: ChangeEvent = []
    private var externalTimer: DispatchSourceTimer?
    private var externalFiles = ExternalFiles()

    private final class CallbackContext {
        weak var watcher: VaultFileWatcher?

        init(watcher: VaultFileWatcher) { self.watcher = watcher }
    }

    private struct FileStamp: Equatable {
        let modified: Date?
        let size: NSNumber?
        let inode: NSNumber?
    }

    private struct ExternalFiles {
        var raw: [String: FileStamp] = [:]
        var proposals: FileStamp?
    }

    public init(layout: VaultLayout, onChange: @escaping @Sendable (ChangeEvent) -> Void) {
        self.anchorsPath = layout.anchorsDirectoryURL.resolvingSymlinksInPath().path
        self.policyPath = layout.policyDirectoryURL.resolvingSymlinksInPath().path
        self.rawPath = layout.rawDirectoryURL.resolvingSymlinksInPath().path
        self.compiledPath = layout.compiledDirectoryURL.resolvingSymlinksInPath().path
        self.onChange = onChange
    }

    deinit {
        stop()
    }

    public func start() {
        lock.lock()
        defer { lock.unlock() }
        guard externalTimer == nil else { return }

        // Some volumes start an FSEvents stream but omit changes to these shared files.
        // Poll their metadata only, and reload content only when it has changed.
        externalFiles = externalFileStamps()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .seconds(2), repeating: .seconds(2), leeway: .milliseconds(500))
        timer.setEventHandler { [weak self] in self?.checkExternalFiles() }
        externalTimer = timer
        timer.resume()

        let pathsToWatch = [anchorsPath, policyPath, rawPath, compiledPath] as CFArray
        let callbackContext = CallbackContext(watcher: self)
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(callbackContext).toOpaque(),
            retain: { pointer in
                guard let pointer else { return nil }
                return UnsafeRawPointer(Unmanaged<CallbackContext>.fromOpaque(pointer).retain().toOpaque())
            },
            release: { pointer in
                if let pointer { Unmanaged<CallbackContext>.fromOpaque(pointer).release() }
            },
            copyDescription: nil
        )

        let callback: FSEventStreamCallback = { stream, clientCallBackInfo, numEvents, eventPaths, _, _ in
            guard let info = clientCallBackInfo else { return }
            let context = Unmanaged<CallbackContext>.fromOpaque(info).takeUnretainedValue()
            guard let watcher = context.watcher else { return }
            guard let paths = unsafeBitCast(eventPaths, to: NSArray.self) as? [String] else { return }
            watcher.handleRawPaths(Array(paths.prefix(numEvents)), stream: stream)
        }

        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes |
            kFSEventStreamCreateFlagFileEvents |
            kFSEventStreamCreateFlagNoDefer
        )

        guard let stream = withExtendedLifetime(callbackContext, {
            FSEventStreamCreate(
                kCFAllocatorDefault,
                callback,
                &context,
                pathsToWatch,
                FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                0.35,
                flags
            )
        }) else {
            return
        }

        FSEventStreamSetDispatchQueue(stream, queue)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return
        }
        self.streamRef = stream
    }

    public func stop() {
        lock.lock()
        let stream = streamRef
        streamRef = nil
        externalTimer?.cancel()
        externalTimer = nil
        pendingWorkItem?.cancel()
        pendingWorkItem = nil
        pending = []
        lock.unlock()

        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }

    private func handleRawPaths(_ paths: [String], stream: ConstFSEventStreamRef) {
        var events: ChangeEvent = []

        for reported in paths {
            let path = URL(fileURLWithPath: reported).resolvingSymlinksInPath().path
            // 忽略隐藏快照文件与临时交换文件
            let name = URL(fileURLWithPath: path).lastPathComponent
            if name.hasPrefix(".") || path.contains("/.history/") {
                continue
            }
            if path.hasPrefix(anchorsPath + "/") && path.hasSuffix(".md") {
                events.insert(.anchors)
            }
            if path.hasPrefix(policyPath + "/") && (name == "constitution.yaml" || name == "bookmarks.json") {
                events.insert(.policy)
            }
            if path == compiledPath + "/proposals.json" { events.insert(.proposals) }
            if path == rawPath + "/" + name && name.hasSuffix(".jsonl") { events.insert(.raw) }
        }

        guard !events.isEmpty else { return }

        lock.lock()
        guard streamRef == stream else {
            lock.unlock()
            return
        }
        pending.formUnion(events)
        pendingWorkItem?.cancel()

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let event = self.pending
            self.pending = []
            self.lock.unlock()
            if !event.isEmpty { self.onChange(event) }
        }
        pendingWorkItem = work
        lock.unlock()

        queue.asyncAfter(deadline: .now() + 0.45, execute: work)
    }

    private func externalFileStamps() -> ExternalFiles {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: rawPath)) ?? []
        var snapshot = ExternalFiles()
        for name in names where name.hasSuffix(".jsonl") {
            snapshot.raw[name] = stamp(for: rawPath + "/" + name)
        }
        snapshot.proposals = stamp(for: compiledPath + "/proposals.json")
        return snapshot
    }

    private func stamp(for path: String) -> FileStamp? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }
        return FileStamp(modified: attributes[.modificationDate] as? Date, size: attributes[.size] as? NSNumber,
                         inode: attributes[.systemFileNumber] as? NSNumber)
    }

    private func checkExternalFiles() {
        let current = externalFileStamps()
        lock.lock()
        guard externalTimer != nil else { lock.unlock(); return }
        let previous = externalFiles
        externalFiles = current
        lock.unlock()

        var changes: ChangeEvent = []
        if current.raw != previous.raw { changes.insert(.raw) }
        if current.proposals != previous.proposals { changes.insert(.proposals) }
        if !changes.isEmpty { onChange(changes) }
    }
}
