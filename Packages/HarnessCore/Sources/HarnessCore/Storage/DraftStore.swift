import Foundation

/// 未提交写作草稿的本地自动暂存，存放在 compiled/drafts.json。
/// 防止 App 意外退出或重启时丢失尚未按 ⌘↩ 写入原始流的内容。
public struct SavedDraft: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public var content: String
    public var updatedAt: Date

    public init(id: UUID = UUID(), content: String, updatedAt: Date = Date()) {
        self.id = id
        self.content = content
        self.updatedAt = updatedAt
    }
}

public actor DraftStore {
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

    public func loadDrafts() throws -> [SavedDraft] {
        guard FileManager.default.fileExists(atPath: layout.draftsFileURL.path) else {
            return []
        }
        let data = try Data(contentsOf: layout.draftsFileURL)
        if let drafts = try? decoder.decode([SavedDraft].self, from: data) { return drafts }
        // Older builds used Foundation's numeric date encoding when quitting.
        return try JSONDecoder().decode([SavedDraft].self, from: data)
    }

    public func saveDrafts(_ drafts: [SavedDraft]) throws {
        try layout.ensureDirectoriesExist()
        let nonEmpty = drafts.filter { !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let data = try encoder.encode(nonEmpty)
        try data.write(to: layout.draftsFileURL, options: .atomic)
    }
}
