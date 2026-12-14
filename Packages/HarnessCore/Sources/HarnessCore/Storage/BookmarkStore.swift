import Foundation

/// 书签栏分组（轻量收藏夹，类似浏览器书签栏的文件夹菜单，支持多级嵌套，绝不改变底层物理文件存储）
public struct BookmarkFolder: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public var name: String
    /// `nil` 表示位于书签栏顶层；非 `nil` 表示嵌套在对应父书签分组内
    public var parentID: UUID?
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        parentID: UUID? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.parentID = parentID
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, parentID, createdAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.name = try container.decode(String.self, forKey: .name)
        self.parentID = try container.decodeIfPresent(UUID.self, forKey: .parentID)
        self.createdAt = try container.decode(Date.self, forKey: .createdAt)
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

public enum BookmarkStoreError: LocalizedError, Equatable, Sendable {
    case folderNotFound

    public var errorDescription: String? { "所选书签分组已不存在。" }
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

    // MARK: - Hierarchy Validation Helpers

    /// 判断 `candidateID` 是否为 `ancestorID` 的后代分组（用于防止文件夹循环嵌套）
    public static func isDescendant(
        _ candidateID: UUID,
        of ancestorID: UUID,
        in folders: [BookmarkFolder]
    ) -> Bool {
        if candidateID == ancestorID { return true }
        let parentByID = Dictionary(uniqueKeysWithValues: folders.map { ($0.id, $0.parentID) })
        var cursor = parentByID[candidateID] ?? nil
        var visited: Set<UUID> = [candidateID]
        while let parent = cursor {
            if parent == ancestorID { return true }
            if !visited.insert(parent).inserted { break }
            cursor = parentByID[parent] ?? nil
        }
        return false
    }

    /// 收集 `rootID` 及其全部后代分组 ID
    public static func descendantFolderIDs(
        of rootID: UUID,
        in folders: [BookmarkFolder]
    ) -> Set<UUID> {
        var result: Set<UUID> = [rootID]
        var frontier: [UUID] = [rootID]
        while !frontier.isEmpty {
            let current = frontier.removeFirst()
            for folder in folders where folder.parentID == current {
                if result.insert(folder.id).inserted {
                    frontier.append(folder.id)
                }
            }
        }
        return result
    }

    /// 清理无效的父级引用或潜在环路，返回是否有修改
    @discardableResult
    public static func sanitizeHierarchy(_ snapshot: inout BookmarksSnapshot) -> Bool {
        var changed = false
        let validIDs = Set(snapshot.folders.map(\.id))

        for idx in snapshot.folders.indices {
            if let pid = snapshot.folders[idx].parentID {
                if !validIDs.contains(pid) || pid == snapshot.folders[idx].id {
                    snapshot.folders[idx].parentID = nil
                    changed = true
                }
            }
        }

        // 防御性破环：若存在祖先环路则将环路起点提升至顶层
        for idx in snapshot.folders.indices {
            let folderID = snapshot.folders[idx].id
            guard let pid = snapshot.folders[idx].parentID else { continue }
            if isDescendant(pid, of: folderID, in: snapshot.folders) {
                snapshot.folders[idx].parentID = nil
                changed = true
            }
        }

        for idx in snapshot.entries.indices {
            if let fid = snapshot.entries[idx].folderID, !validIDs.contains(fid) {
                snapshot.entries[idx].folderID = nil
                changed = true
            }
        }
        return changed
    }

    // MARK: - Folder CRUD

    @discardableResult
    public func createFolder(name: String, parentID: UUID? = nil) throws -> (BookmarkFolder, BookmarksSnapshot) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var snapshot = try load()
        if let parentID, !snapshot.folders.contains(where: { $0.id == parentID }) {
            throw BookmarkStoreError.folderNotFound
        }
        let folder = BookmarkFolder(
            name: trimmed.isEmpty ? "新分组" : trimmed,
            parentID: parentID
        )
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

    /// 移动书签分组到新的父分组（`parentID == nil` 表示提升到书签栏顶层），内置循环嵌套保护
    @discardableResult
    public func moveFolder(id: UUID, toParentID parentID: UUID?) throws -> BookmarksSnapshot {
        var snapshot = try load()
        guard let idx = snapshot.folders.firstIndex(where: { $0.id == id }) else { return snapshot }

        let resolvedParentID: UUID?
        if let parentID {
            guard snapshot.folders.contains(where: { $0.id == parentID }) else { return snapshot }
            // 禁止拖入自身或自身任意后代分组
            guard !Self.isDescendant(parentID, of: id, in: snapshot.folders) else { return snapshot }
            resolvedParentID = parentID
        } else {
            resolvedParentID = nil
        }

        if snapshot.folders[idx].parentID == resolvedParentID {
            return snapshot
        }

        var folder = snapshot.folders.remove(at: idx)
        folder.parentID = resolvedParentID
        snapshot.folders.append(folder)
        try save(snapshot)
        return snapshot
    }

    /// 拖拽排序分组：将 `id` 移动到与 `targetID` 同层级并排在 `targetID` 之前（内置循环嵌套保护）
    @discardableResult
    public func reorderFolder(id: UUID, beforeFolderID targetID: UUID) throws -> BookmarksSnapshot {
        guard id != targetID else { return try load() }
        var snapshot = try load()
        guard let sourceIdx = snapshot.folders.firstIndex(where: { $0.id == id }),
              let targetFolder = snapshot.folders.first(where: { $0.id == targetID })
        else { return snapshot }

        if let targetParent = targetFolder.parentID,
           Self.isDescendant(targetParent, of: id, in: snapshot.folders) {
            return snapshot
        }

        var moving = snapshot.folders.remove(at: sourceIdx)
        moving.parentID = targetFolder.parentID
        guard let newTargetIdx = snapshot.folders.firstIndex(where: { $0.id == targetID }) else {
            snapshot.folders.append(moving)
            try save(snapshot)
            return snapshot
        }
        snapshot.folders.insert(moving, at: newTargetIdx)
        try save(snapshot)
        return snapshot
    }

    /// 删除书签分组：
    /// - `keepEntriesAtTopLevel == true`：将子分组与组内书签安全提升到被删分组的上一级（若本身是顶层则释放到书签栏顶层）
    /// - `keepEntriesAtTopLevel == false`：移除该分组及所有子分组快捷方式（绝不删除底层文档）
    @discardableResult
    public func deleteFolder(id: UUID, keepEntriesAtTopLevel: Bool = true) throws -> BookmarksSnapshot {
        var snapshot = try load()
        guard let deletingFolder = snapshot.folders.first(where: { $0.id == id }) else {
            return snapshot
        }
        let fallbackParentID = deletingFolder.parentID

        if keepEntriesAtTopLevel {
            snapshot.folders.removeAll { $0.id == id }
            for idx in snapshot.folders.indices where snapshot.folders[idx].parentID == id {
                snapshot.folders[idx].parentID = fallbackParentID
            }
            for idx in snapshot.entries.indices where snapshot.entries[idx].folderID == id {
                snapshot.entries[idx].folderID = fallbackParentID
            }
        } else {
            let toRemove = Self.descendantFolderIDs(of: id, in: snapshot.folders)
            snapshot.folders.removeAll { toRemove.contains($0.id) }
            snapshot.entries.removeAll { entry in
                guard let fid = entry.folderID else { return false }
                return toRemove.contains(fid)
            }
        }
        try save(snapshot)
        return snapshot
    }

    /// 在同一父级下的兄弟分组之间左移/右移（上移/下移）
    @discardableResult
    public func reorderFolder(id: UUID, offset: Int) throws -> BookmarksSnapshot {
        var snapshot = try load()
        guard let currentIdx = snapshot.folders.firstIndex(where: { $0.id == id }) else { return snapshot }
        let parentID = snapshot.folders[currentIdx].parentID
        let siblingIndices = snapshot.folders.indices.filter { snapshot.folders[$0].parentID == parentID }
        guard let siblingPos = siblingIndices.firstIndex(of: currentIdx) else { return snapshot }
        let targetSiblingPos = max(0, min(siblingIndices.count - 1, siblingPos + offset))
        guard targetSiblingPos != siblingPos else { return snapshot }

        let targetGlobalIdx = siblingIndices[targetSiblingPos]
        let item = snapshot.folders.remove(at: currentIdx)
        let adjustedTarget = targetGlobalIdx > currentIdx ? targetGlobalIdx - 1 : targetGlobalIdx
        let finalInsertIdx = offset > 0 ? min(snapshot.folders.count, adjustedTarget + 1) : max(0, adjustedTarget)
        snapshot.folders.insert(item, at: finalInsertIdx)
        try save(snapshot)
        return snapshot
    }

    // MARK: - Entry CRUD

    /// 收藏或更新某个目标（锚点/动态视图）的书签标题与所属分组
    @discardableResult
    public func upsertEntry(title: String, target: BookmarkEntry.Target, folderID: UUID?) throws -> BookmarksSnapshot {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var snapshot = try load()
        if let folderID, !snapshot.folders.contains(where: { $0.id == folderID }) {
            throw BookmarkStoreError.folderNotFound
        }

        if let idx = snapshot.entries.firstIndex(where: { $0.target == target }) {
            if !trimmed.isEmpty {
                snapshot.entries[idx].title = trimmed
            }
            snapshot.entries[idx].folderID = folderID
        } else {
            let entry = BookmarkEntry(
                title: trimmed.isEmpty ? "未命名书签" : trimmed,
                target: target,
                folderID: folderID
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
            if snapshot.entries[idx].folderID != validFolderID {
                var entry = snapshot.entries.remove(at: idx)
                entry.folderID = validFolderID
                snapshot.entries.append(entry)
                try save(snapshot)
            }
        }
        return snapshot
    }

    /// 拖拽排序书签条目：将 `id` 移动到 `targetID` 所在分组并排在 `targetID` 之前
    @discardableResult
    public func reorderEntry(id: UUID, beforeEntryID targetID: UUID) throws -> BookmarksSnapshot {
        guard id != targetID else { return try load() }
        var snapshot = try load()
        guard let sourceIdx = snapshot.entries.firstIndex(where: { $0.id == id }),
              let targetEntry = snapshot.entries.first(where: { $0.id == targetID })
        else { return snapshot }

        var moving = snapshot.entries.remove(at: sourceIdx)
        moving.folderID = targetEntry.folderID
        guard let newTargetIdx = snapshot.entries.firstIndex(where: { $0.id == targetID }) else {
            snapshot.entries.append(moving)
            try save(snapshot)
            return snapshot
        }
        snapshot.entries.insert(moving, at: newTargetIdx)
        try save(snapshot)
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
