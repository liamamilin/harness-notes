import Foundation

/// 书签栏分组（轻量收藏夹，类似浏览器书签栏的分组菜单，不是强制物理目录树）
public struct BookmarkFolder: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public var name: String
    public let createdAt: Date

    public init(id: UUID = UUID(), name: String, createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
    }
}

/// 收藏的书签条目（可指向一篇锁定锚点文档或一个动态视图）
public struct BookmarkEntry: Codable, Identifiable, Hashable, Sendable {
    public enum Target: Codable, Hashable, Sendable {
        case anchor(UUID)
        case dynamicView(UUID)
    }

    public let id: UUID
    public var title: String
    public var target: Target
    /// `nil` 表示直接显示在书签栏顶层；非 `nil` 表示收纳在对应书签分组内
    public var folderID: UUID?
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        title: String,
        target: Target,
        folderID: UUID? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.target = target
        self.folderID = folderID
        self.createdAt = createdAt
    }
}

public struct BookmarksSnapshot: Codable, Equatable, Sendable {
    public var folders: [BookmarkFolder]
    public var entries: [BookmarkEntry]

    public init(folders: [BookmarkFolder] = [], entries: [BookmarkEntry] = []) {
        self.folders = folders
        self.entries = entries
    }
}

/// 本地书签持久化管理（存储于 policy/bookmarks.json，重建 compiled/ 缓存时绝不丢失用户书签）
public actor BookmarkStore {
    private let layout: VaultLayout
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(layout: VaultLayout) throws {
        self.layout = layout
        try layout.ensureDirectoriesExist()

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        self.encoder = encoder

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.decoder = decoder
    }

    public func load() throws -> BookmarksSnapshot {
        guard FileManager.default.fileExists(atPath: layout.bookmarksFileURL.path) else {
            return BookmarksSnapshot()
        }
        let data = try Data(contentsOf: layout.bookmarksFileURL)
        return try decoder.decode(BookmarksSnapshot.self, from: data)
    }

    public func save(_ snapshot: BookmarksSnapshot) throws {
        try layout.ensureDirectoriesExist()
        let data = try encoder.encode(snapshot)
        try data.write(to: layout.bookmarksFileURL, options: .atomic)
    }

    // MARK: - Folder CRUD

    @discardableResult
    public func createFolder(name: String) throws -> (BookmarkFolder, BookmarksSnapshot) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var snapshot = try load()
        let folder = BookmarkFolder(name: trimmed.isEmpty ? "新分组" : trimmed)
        snapshot.folders.append(folder)
        try save(snapshot)
        return (folder, snapshot)
    }

    @discardableResult
    public func renameFolder(id: UUID, newName: String) throws -> BookmarksSnapshot {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return try load() }
        var snapshot = try load()
        if let idx = snapshot.folders.firstIndex(where: { $0.id == id }) {
            snapshot.folders[idx].name = trimmed
            try save(snapshot)
        }
        return snapshot
    }

    /// 删除书签分组：可选择把组内书签释放到书签栏顶层，或仅移除组内书签快捷方式（绝不删除底层文档）
    @discardableResult
    public func deleteFolder(id: UUID, keepEntriesAtTopLevel: Bool = true) throws -> BookmarksSnapshot {
        var snapshot = try load()
        snapshot.folders.removeAll { $0.id == id }
        if keepEntriesAtTopLevel {
            for idx in snapshot.entries.indices where snapshot.entries[idx].folderID == id {
                snapshot.entries[idx].folderID = nil
            }
        } else {
            snapshot.entries.removeAll { $0.folderID == id }
        }
        try save(snapshot)
        return snapshot
    }

    @discardableResult
    public func reorderFolder(id: UUID, offset: Int) throws -> BookmarksSnapshot {
        var snapshot = try load()
        guard let idx = snapshot.folders.firstIndex(where: { $0.id == id }) else { return snapshot }
        let target = max(0, min(snapshot.folders.count - 1, idx + offset))
        guard target != idx else { return snapshot }
        let item = snapshot.folders.remove(at: idx)
        snapshot.folders.insert(item, at: target)
        try save(snapshot)
        return snapshot
    }

    // MARK: - Entry CRUD

    /// 收藏或更新某个目标（锚点/动态视图）的书签标题与所属分组
    @discardableResult
    public func upsertEntry(title: String, target: BookmarkEntry.Target, folderID: UUID?) throws -> BookmarksSnapshot {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var snapshot = try load()
        let validFolderID = folderID.flatMap { fid in snapshot.folders.contains { $0.id == fid } ? fid : nil }

        if let idx = snapshot.entries.firstIndex(where: { $0.target == target }) {
            if !trimmed.isEmpty {
                snapshot.entries[idx].title = trimmed
            }
            snapshot.entries[idx].folderID = validFolderID
        } else {
            let entry = BookmarkEntry(
                title: trimmed.isEmpty ? "未命名书签" : trimmed,
                target: target,
                folderID: validFolderID
            )
            snapshot.entries.append(entry)
        }
        try save(snapshot)
        return snapshot
    }

    @discardableResult
    public func moveEntry(id: UUID, toFolderID folderID: UUID?) throws -> BookmarksSnapshot {
        var snapshot = try load()
        let validFolderID = folderID.flatMap { fid in snapshot.folders.contains { $0.id == fid } ? fid : nil }
        if let idx = snapshot.entries.firstIndex(where: { $0.id == id }) {
            snapshot.entries[idx].folderID = validFolderID
            try save(snapshot)
        }
        return snapshot
    }

    @discardableResult
    public func renameEntry(id: UUID, newTitle: String) throws -> BookmarksSnapshot {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return try load() }
        var snapshot = try load()
        if let idx = snapshot.entries.firstIndex(where: { $0.id == id }) {
            snapshot.entries[idx].title = trimmed
            try save(snapshot)
        }
        return snapshot
    }

    @discardableResult
    public func removeEntry(id: UUID) throws -> BookmarksSnapshot {
        var snapshot = try load()
        snapshot.entries.removeAll { $0.id == id }
        try save(snapshot)
        return snapshot
    }

    @discardableResult
    public func removeEntries(forTarget target: BookmarkEntry.Target) throws -> BookmarksSnapshot {
        var snapshot = try load()
        snapshot.entries.removeAll { $0.target == target }
        try save(snapshot)
        return snapshot
    }
}
