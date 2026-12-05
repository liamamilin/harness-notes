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
        let trimmed = entry.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw RawStreamError.emptyContent
        }

        try layout.ensureDirectoriesExist()
        let fileURL = monthFileURL(for: entry.createdAt)
        let data = try encoder.encode(entry)
        guard var line = String(data: data, encoding: .utf8) else {
            throw RawStreamError.encodingFailed
        }
        line.append("\n")
        guard let lineData = line.data(using: .utf8) else {
            throw RawStreamError.encodingFailed
        }

        let fm = FileManager.default
        if !fm.fileExists(atPath: fileURL.path) {
            fm.createFile(atPath: fileURL.path, contents: lineData)
        } else {
            let handle = try FileHandle(forWritingTo: fileURL)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: lineData)
        }
        return fileURL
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
        return try parseJSONL(at: fileURL).sorted { $0.createdAt > $1.createdAt }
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
        let text = try String(contentsOf: fileURL, encoding: .utf8)
        var results: [RawEntry] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, let data = line.data(using: .utf8) else { continue }
            if let entry = try? decoder.decode(RawEntry.self, from: data) {
                results.append(entry)
            }
        }
        return results
    }
}
