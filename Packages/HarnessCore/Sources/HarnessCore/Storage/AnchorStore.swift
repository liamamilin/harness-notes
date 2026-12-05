import Foundation

public enum AnchorStoreError: Error, LocalizedError, Sendable {
    case anchorLockedForAgentWrite(title: String)
    case anchorNotFound
    case proposalNotFound

    public var errorDescription: String? {
        switch self {
        case .anchorLockedForAgentWrite(let title):
            return "锚点文档「\(title)」已锁定：后台 Agent 禁止直接覆写，必须提交 ChangeProposal 经用户审批。"
        case .anchorNotFound:
            return "未找到目标锚点文档。"
        case .proposalNotFound:
            return "未找到对应的变更建议（PR）。"
        }
    }
}

/// 锚点区与变更建议（PR）管理器
/// 严格执行「流沙区 vs. 锚点区」隔离：isLocked == true 的文档禁止 Agent 直接写入。
public actor AnchorStore {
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

    // MARK: - Anchor Documents

    public func listAnchors() throws -> [AnchorDocument] {
        guard FileManager.default.fileExists(atPath: layout.anchorsManifestURL.path) else {
            return []
        }
        let data = try Data(contentsOf: layout.anchorsManifestURL)
        let docs = try decoder.decode([AnchorDocument].self, from: data)
        return docs.sorted { $0.updatedAt > $1.updatedAt }
    }

    @discardableResult
    public func createAnchor(
        title: String,
        markdown: String,
        isLocked: Bool = true,
        sourceRawEntryID: UUID? = nil
    ) throws -> AnchorDocument {
        try layout.ensureDirectoriesExist()
        let slug = Self.slugify(title)
        let filename = "\(slug)-\(UUID().uuidString.prefix(6).lowercased()).md"
        let fileURL = layout.anchorsDirectoryURL.appendingPathComponent(filename, isDirectory: false)
        try markdown.write(to: fileURL, atomically: true, encoding: .utf8)

        let doc = AnchorDocument(
            title: title,
            filePath: fileURL.path,
            isLocked: isLocked,
            updatedAt: Date(),
            sourceRawEntryID: sourceRawEntryID
        )
        var all = try listAnchors()
        all.insert(doc, at: 0)
        try saveManifest(all)
        return doc
    }

    public func readContent(of anchor: AnchorDocument) throws -> String {
        try String(contentsOfFile: anchor.filePath, encoding: .utf8)
    }

    /// 仅限用户显式手动编辑或受控自动保存时调用；按需在修改前自动留一份版本快照至 anchors/.history/
    public func saveUserEdit(
        anchorID: UUID,
        newContent: String,
        syncTitleFromHeading: Bool = true,
        snapshotReason: String = "手动保存前",
        recordSnapshot shouldRecordSnapshot: Bool = true
    ) throws -> AnchorDocument {
        var all = try listAnchors()
        guard let idx = all.firstIndex(where: { $0.id == anchorID }) else {
            throw AnchorStoreError.anchorNotFound
        }

        if shouldRecordSnapshot,
           let existing = try? String(contentsOfFile: all[idx].filePath, encoding: .utf8),
           existing != newContent {
            try? recordSnapshot(anchorID: anchorID, content: existing, reason: snapshotReason)
        }

        try newContent.write(toFile: all[idx].filePath, atomically: true, encoding: .utf8)
        if syncTitleFromHeading, let heading = Self.extractPrimaryHeading(from: newContent) {
            all[idx].title = heading
        }
        all[idx].updatedAt = Date()
        try saveManifest(all)
        return all[idx]
    }

    /// 重命名锚点文档（同步更新元数据；若首行为 `# 原标题`，一并更新首行）
    public func renameAnchor(anchorID: UUID, newTitle: String) throws -> AnchorDocument {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AnchorStoreError.anchorNotFound }

        var all = try listAnchors()
        guard let idx = all.firstIndex(where: { $0.id == anchorID }) else {
            throw AnchorStoreError.anchorNotFound
        }

        if let current = try? String(contentsOfFile: all[idx].filePath, encoding: .utf8) {
            var lines = current.components(separatedBy: "\n")
            if let firstNonEmpty = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }),
               lines[firstNonEmpty].trimmingCharacters(in: .whitespaces).hasPrefix("# ") {
                lines[firstNonEmpty] = "# \(trimmed)"
                try lines.joined(separator: "\n").write(toFile: all[idx].filePath, atomically: true, encoding: .utf8)
            }
        }

        all[idx].title = trimmed
        all[idx].updatedAt = Date()
        try saveManifest(all)
        return all[idx]
    }

    /// 删除锚点文档及其关联的变更建议（仅允许用户显式删除，不影响不可变 raw/ 原始流）
    public func deleteAnchor(anchorID: UUID) throws {
        var all = try listAnchors()
        guard let idx = all.firstIndex(where: { $0.id == anchorID }) else {
            throw AnchorStoreError.anchorNotFound
        }
        let target = all.remove(at: idx)
        if FileManager.default.fileExists(atPath: target.filePath) {
            try? FileManager.default.removeItem(atPath: target.filePath)
        }
        try saveManifest(all)

        let remainingProposals = try listProposals().filter { $0.targetAnchorID != anchorID }
        try saveProposals(remainingProposals)
        let histFile = snapshotFileURL(for: anchorID)
        if FileManager.default.fileExists(atPath: histFile.path) {
            try? FileManager.default.removeItem(at: histFile)
        }
    }

    // MARK: - Anchor Version Snapshots (File History)

    public func listSnapshots(anchorID: UUID) throws -> [AnchorSnapshot] {
        let fileURL = snapshotFileURL(for: anchorID)
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return []
        }
        let data = try Data(contentsOf: fileURL)
        return try decoder.decode([AnchorSnapshot].self, from: data)
            .sorted { $0.createdAt > $1.createdAt }
    }

    @discardableResult
    public func restoreSnapshot(anchorID: UUID, snapshotID: UUID) throws -> (AnchorDocument, String) {
        let snapshots = try listSnapshots(anchorID: anchorID)
        guard let target = snapshots.first(where: { $0.id == snapshotID }) else {
            throw AnchorStoreError.anchorNotFound
        }
        let updated = try saveUserEdit(
            anchorID: anchorID,
            newContent: target.content,
            syncTitleFromHeading: true,
            snapshotReason: "恢复历史版本前"
        )
        return (updated, target.content)
    }

    private func recordSnapshot(anchorID: UUID, content: String, reason: String) throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: layout.anchorsHistoryDirectoryURL.path) {
            try fm.createDirectory(at: layout.anchorsHistoryDirectoryURL, withIntermediateDirectories: true)
        }
        var existing = (try? listSnapshots(anchorID: anchorID)) ?? []
        let snap = AnchorSnapshot(anchorID: anchorID, reason: reason, content: content)
        existing.insert(snap, at: 0)
        let capped = Array(existing.prefix(40))
        let data = try encoder.encode(capped)
        try data.write(to: snapshotFileURL(for: anchorID), options: .atomic)
    }

    private func snapshotFileURL(for anchorID: UUID) -> URL {
        layout.anchorsHistoryDirectoryURL.appendingPathComponent("\(anchorID.uuidString).json", isDirectory: false)
    }

    /// 后台 Agent 写入入口：若文档已锁定（isLocked == true），强制拒绝并抛错
    public func agentWrite(anchorID: UUID, newContent: String) throws {
        let all = try listAnchors()
        guard let anchor = all.first(where: { $0.id == anchorID }) else {
            throw AnchorStoreError.anchorNotFound
        }
        if anchor.isLocked {
            throw AnchorStoreError.anchorLockedForAgentWrite(title: anchor.title)
        }
        _ = try saveUserEdit(anchorID: anchorID, newContent: newContent)
    }

    public func setLocked(anchorID: UUID, isLocked: Bool) throws -> AnchorDocument {
        var all = try listAnchors()
        guard let idx = all.firstIndex(where: { $0.id == anchorID }) else {
            throw AnchorStoreError.anchorNotFound
        }
        all[idx].isLocked = isLocked
        all[idx].updatedAt = Date()
        try saveManifest(all)
        return all[idx]
    }

    // MARK: - Change Proposals (PRs)

    public func listProposals() throws -> [ChangeProposal] {
        guard FileManager.default.fileExists(atPath: layout.proposalsFileURL.path) else {
            return []
        }
        let data = try Data(contentsOf: layout.proposalsFileURL)
        let list = try decoder.decode([ChangeProposal].self, from: data)
        return list.sorted { $0.createdAt > $1.createdAt }
    }

    @discardableResult
    public func submitProposal(_ proposal: ChangeProposal) throws -> ChangeProposal {
        var all = try listProposals()
        all.insert(proposal, at: 0)
        try saveProposals(all)
        return proposal
    }

    /// 用户审批通过整条 PR（接受所有待审 hunk）
    public func acceptProposal(id: UUID) throws -> (AnchorDocument, ChangeProposal) {
        var proposals = try listProposals()
        guard let pIdx = proposals.firstIndex(where: { $0.id == id }) else {
            throw AnchorStoreError.proposalNotFound
        }
        var proposal = proposals[pIdx]

        let anchors = try listAnchors()
        guard let anchor = anchors.first(where: { $0.id == proposal.targetAnchorID }) else {
            throw AnchorStoreError.anchorNotFound
        }

        var content = try readContent(of: anchor)
        if proposal.hunks.isEmpty {
            let addition = proposal.proposedAddition.isEmpty
                ? Self.extractAdditions(fromUnifiedDiff: proposal.diffPatch)
                : proposal.proposedAddition
            content = content.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n" + addition + "\n"
        } else {
            for idx in proposal.hunks.indices where proposal.hunks[idx].status == .pending {
                content = Self.applyHunk(proposal.hunks[idx], to: content)
                proposal.hunks[idx].status = .accepted
            }
        }

        let updatedAnchor = try saveUserEdit(
            anchorID: anchor.id,
            newContent: content,
            snapshotReason: "批量接受修改建议前"
        )
        proposal.status = .accepted
        proposals[pIdx] = proposal
        try saveProposals(proposals)
        return (updatedAnchor, proposal)
    }

    /// Nimbalyst 风格：逐块（Hunk）接受单处行内修改建议（支持「编辑后再接受」）
    public func acceptHunk(
        proposalID: UUID,
        hunkID: UUID,
        editedProposedText: String? = nil
    ) throws -> (AnchorDocument, ChangeProposal) {
        var proposals = try listProposals()
        guard let pIdx = proposals.firstIndex(where: { $0.id == proposalID }) else {
            throw AnchorStoreError.proposalNotFound
        }
        var proposal = proposals[pIdx]
        guard let hIdx = proposal.hunks.firstIndex(where: { $0.id == hunkID }) else {
            throw AnchorStoreError.proposalNotFound
        }

        let anchors = try listAnchors()
        guard let anchor = anchors.first(where: { $0.id == proposal.targetAnchorID }) else {
            throw AnchorStoreError.anchorNotFound
        }

        let current = try readContent(of: anchor)
        var effectiveHunk = proposal.hunks[hIdx]
        if let editedProposedText {
            let trimmed = editedProposedText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                effectiveHunk = DiffHunk(
                    id: effectiveHunk.id,
                    anchorParagraphIndex: effectiveHunk.anchorParagraphIndex,
                    originalText: effectiveHunk.originalText,
                    proposedText: trimmed,
                    rationale: effectiveHunk.rationale,
                    sourceRawEntryIDs: effectiveHunk.sourceRawEntryIDs,
                    status: effectiveHunk.status
                )
            }
        }

        let merged = Self.applyHunk(effectiveHunk, to: current)
        let updatedAnchor = try saveUserEdit(
            anchorID: anchor.id,
            newContent: merged,
            snapshotReason: "接受行内修改建议前"
        )

        proposal.hunks[hIdx] = DiffHunk(
            id: effectiveHunk.id,
            anchorParagraphIndex: effectiveHunk.anchorParagraphIndex,
            originalText: effectiveHunk.originalText,
            proposedText: effectiveHunk.proposedText,
            rationale: effectiveHunk.rationale,
            sourceRawEntryIDs: effectiveHunk.sourceRawEntryIDs,
            status: .accepted
        )
        proposal.status = Self.recomputeProposalStatus(proposal.hunks)
        proposals[pIdx] = proposal
        try saveProposals(proposals)
        return (updatedAnchor, proposal)
    }

    /// Nimbalyst 风格：逐块（Hunk）拒绝单处行内 Diff（文档原封不动）
    public func rejectHunk(proposalID: UUID, hunkID: UUID) throws -> ChangeProposal {
        var proposals = try listProposals()
        guard let pIdx = proposals.firstIndex(where: { $0.id == proposalID }) else {
            throw AnchorStoreError.proposalNotFound
        }
        var proposal = proposals[pIdx]
        guard let hIdx = proposal.hunks.firstIndex(where: { $0.id == hunkID }) else {
            throw AnchorStoreError.proposalNotFound
        }

        proposal.hunks[hIdx].status = .rejected
        proposal.status = Self.recomputeProposalStatus(proposal.hunks)
        proposals[pIdx] = proposal
        try saveProposals(proposals)
        return proposal
    }

    public func rejectProposal(id: UUID) throws -> ChangeProposal {
        var proposals = try listProposals()
        guard let pIdx = proposals.firstIndex(where: { $0.id == id }) else {
            throw AnchorStoreError.proposalNotFound
        }
        for hIdx in proposals[pIdx].hunks.indices where proposals[pIdx].hunks[hIdx].status == .pending {
            proposals[pIdx].hunks[hIdx].status = .rejected
        }
        proposals[pIdx].status = .rejected
        try saveProposals(proposals)
        return proposals[pIdx]
    }

    private static func applyHunk(_ hunk: DiffHunk, to document: String) -> String {
        let orig = hunk.originalText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !orig.isEmpty, let range = document.range(of: orig) {
            var copy = document
            copy.replaceSubrange(range, with: hunk.proposedText)
            return copy
        }
        // 纯新增：按段落索引插入，或追加在末尾
        var paragraphs = document.components(separatedBy: "\n\n")
        if let afterIndex = hunk.anchorParagraphIndex, afterIndex >= 0, afterIndex < paragraphs.count {
            paragraphs.insert(hunk.proposedText, at: afterIndex + 1)
            return paragraphs.joined(separator: "\n\n")
        }
        return document.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n" + hunk.proposedText + "\n"
    }

    private static func recomputeProposalStatus(_ hunks: [DiffHunk]) -> ProposalStatus {
        if hunks.contains(where: { $0.status == .pending }) {
            return .pending
        }
        if hunks.contains(where: { $0.status == .accepted }) {
            return .accepted
        }
        return .rejected
    }

    // MARK: - Saved Dynamic Views

    public func listSavedViews() throws -> [ViewIntent] {
        guard FileManager.default.fileExists(atPath: layout.savedViewsFileURL.path) else {
            return []
        }
        let data = try Data(contentsOf: layout.savedViewsFileURL)
        return try decoder.decode([ViewIntent].self, from: data)
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    public func saveView(_ view: ViewIntent) throws {
        var all = try listSavedViews()
        if let idx = all.firstIndex(where: { $0.id == view.id }) {
            all[idx] = view
        } else {
            all.insert(view, at: 0)
        }
        try layout.ensureDirectoriesExist()
        let data = try encoder.encode(all)
        try data.write(to: layout.savedViewsFileURL, options: .atomic)
    }

    // MARK: - Helpers

    private func saveManifest(_ anchors: [AnchorDocument]) throws {
        try layout.ensureDirectoriesExist()
        let data = try encoder.encode(anchors)
        try data.write(to: layout.anchorsManifestURL, options: .atomic)
    }

    private func saveProposals(_ proposals: [ChangeProposal]) throws {
        try layout.ensureDirectoriesExist()
        let data = try encoder.encode(proposals)
        try data.write(to: layout.proposalsFileURL, options: .atomic)
    }

    private static func slugify(_ title: String) -> String {
        let allowed = CharacterSet.alphanumerics
        let cleaned = title
            .lowercased()
            .unicodeScalars
            .map { allowed.contains($0) ? Character($0) : "-" }
        let collapsed = String(cleaned)
            .components(separatedBy: "-")
            .filter { !$0.isEmpty }
            .prefix(5)
            .joined(separator: "-")
        return collapsed.isEmpty ? "anchor" : collapsed
    }

    private static func extractPrimaryHeading(from markdown: String) -> String? {
        for rawLine in markdown.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if trimmed.hasPrefix("# ") {
                let heading = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                return heading.isEmpty ? nil : String(heading.prefix(60))
            }
            return nil
        }
        return nil
    }

    private static func extractAdditions(fromUnifiedDiff diff: String) -> String {
        diff.components(separatedBy: .newlines)
            .filter { $0.hasPrefix("+") && !$0.hasPrefix("+++") }
            .map { String($0.dropFirst()) }
            .joined(separator: "\n")
    }
}
