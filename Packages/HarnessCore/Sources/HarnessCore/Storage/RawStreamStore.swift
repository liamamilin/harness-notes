import Darwin
import Foundation

public enum RawStreamError: Error, LocalizedError, Sendable {
    case encodingFailed
    case emptyContent

    public var errorDescription: String? {
        switch self {
        case .encodingFailed:
            return "无法将原始记录编码为 UTF-8 JSONL。"
        case .emptyContent:
            return "原始记录内容不能为空。"
        }
    }
}

/// Event Sourcing 铁律守卫者：
/// RawStreamStore 仅暴露 append() 与 read*() 接口，严禁提供任何 update 或 delete 逻辑。
public actor RawStreamStore {
    private let layout: VaultLayout
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(layout: VaultLayout) throws {
        self.layout = layout
        try layout.ensureDirectoriesExist()

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        self.encoder = encoder

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.decoder = decoder
    }

    /// 唯一写入入口：严格以 Append-Only 方式追加到 `raw/YYYY-MM.jsonl`
    @discardableResult
    public func append(_ entry: RawEntry) throws -> URL {
        try append(entry, deduplicateByID: false).url
    }

    /// A retry of the same submission returns the original entry under the file lock.
    public func appendOnce(_ entry: RawEntry) throws -> RawEntry {
        try append(entry, deduplicateByID: true).entry
    }

    private func append(_ entry: RawEntry, deduplicateByID: Bool) throws -> (url: URL, entry: RawEntry) {
        let trimmed = entry.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw RawStreamError.emptyContent
        }

        try layout.ensureDirectoriesExist()
        let fileURL = monthFileURL(for: entry.createdAt)
        var line = try encoder.encode(entry)
        line.append(0x0A)

        let descriptor = open(fileURL.path, O_RDWR | O_CREAT | O_APPEND | O_CLOEXEC, 0o666)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        // App Intents、MCP 和桌面应用可能分别打开同一个月度文件。
        guard flock(descriptor, LOCK_EX) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        if deduplicateByID, let data = try handle.readToEnd(),
           let existing = data.split(separator: 0x0A).lazy.compactMap({ try? self.decoder.decode(RawEntry.self, from: $0) })
               .first(where: { $0.id == entry.id }) {
            return (fileURL, existing)
        }
        let end = try handle.seekToEnd()
        if end > 0 {
            try handle.seek(toOffset: end - 1)
            // 追加前为一次中断留下的不完整行补分隔符，保留历史字节。
            if try handle.read(upToCount: 1)?.first != 0x0A { line.insert(0x0A, at: 0) }
        }
        try handle.write(contentsOf: line)
        return (fileURL, entry)
    }

    /// 读取全量原始记录，默认按时间倒序（最新在前）
    public func readAll(newestFirst: Bool = true) throws -> [RawEntry] {
        try layout.ensureDirectoriesExist()
        let fm = FileManager.default
        let files = try fm.contentsOfDirectory(
            at: layout.rawDirectoryURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        .filter { $0.pathExtension == "jsonl" }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }

        var entries: [RawEntry] = []
        for fileURL in files {
            let fileEntries = try parseJSONL(at: fileURL)
            entries.append(contentsOf: fileEntries)
        }

        entries = Self.uniqueEntries(entries)
        if newestFirst {
            entries.sort { $0.createdAt > $1.createdAt }
        } else {
            entries.sort { $0.createdAt < $1.createdAt }
        }
        return entries
    }

    /// 按月份读取（例如 "2026-12"）
    public func readMonth(_ yearMonth: String) throws -> [RawEntry] {
        let fileURL = layout.rawDirectoryURL.appendingPathComponent("\(yearMonth).jsonl")
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return []
        }
        return try Self.uniqueEntries(parseJSONL(at: fileURL)).sorted { $0.createdAt > $1.createdAt }
    }

    /// Keep the newest version of each UUID, using the first record for equal timestamps.
    static func uniqueEntries(_ entries: [RawEntry]) -> [RawEntry] {
        let byID = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, next in
            next.createdAt > first.createdAt ? next : first
        })
        var seen = Set<UUID>()
        return entries.compactMap { seen.insert($0.id).inserted ? byID[$0.id] : nil }
    }

    /// 按 UUID 集合精确溯源读取原始记录
    public func read(ids: [UUID]) throws -> [RawEntry] {
        let idSet = Set(ids)
        guard !idSet.isEmpty else { return [] }
        let all = try readAll(newestFirst: false)
        let byID = Dictionary(uniqueKeysWithValues: all.filter { idSet.contains($0.id) }.map { ($0.id, $0) })
        return ids.compactMap { byID[$0] }
    }

    /// 列出所有按月分片的原始日志文件
    public func listMonthFiles() throws -> [URL] {
        try layout.ensureDirectoriesExist()
        return try FileManager.default.contentsOfDirectory(
            at: layout.rawDirectoryURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        .filter { $0.pathExtension == "jsonl" }
        .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    // MARK: - Helpers

    private func monthFileURL(for date: Date) -> URL {
        let calendar = Calendar(identifier: .gregorian)
        let comps = calendar.dateComponents([.year, .month], from: date)
        let year = comps.year ?? 2026
        let month = comps.month ?? 1
        let filename = String(format: "%04d-%02d.jsonl", year, month)
        return layout.rawDirectoryURL.appendingPathComponent(filename, isDirectory: false)
    }

    private func parseJSONL(at fileURL: URL) throws -> [RawEntry] {
        let contents = try Data(contentsOf: fileURL)
        return contents.split(separator: 0x0A).compactMap { line in
            try? decoder.decode(RawEntry.self, from: line)
        }
    }
}
