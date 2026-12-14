import CryptoKit
import Darwin
import Foundation

public enum AnchorStoreError: Error, LocalizedError, Sendable {
    case anchorLockedForAgentWrite(title: String)
    case anchorNotFound
    case invalidAnchorPath
    case proposalNotFound
    case hunkOriginalNotUnique
    case proposalAlreadyReviewed
    case interruptedApproval

    public var errorDescription: String? {
        switch self {
        case .anchorLockedForAgentWrite(let title):
            return "笔记「\(title)」已保护。AI 可提交修改建议，由你审阅。"
        case .anchorNotFound:
            return "未找到目标笔记。"
        case .invalidAnchorPath:
            return "笔记的文件路径无效，或指向当前资料库之外。"
        case .proposalNotFound:
            return "未找到对应的变更建议（PR）。"
        case .hunkOriginalNotUnique:
            return "修改建议的原文片段找不到，或出现了多次，已停止合并以免改错位置。"
        case .proposalAlreadyReviewed:
            return "这条修改建议已经审阅。"
        case .interruptedApproval:
            return "上次接受建议后，磁盘内容又发生了变化。请查看原文和历史，确认后重新生成建议。"
        }
    }
}

/// 锚点区与变更建议（PR）管理器
/// 严格执行「流沙区 vs. 锚点区」隔离：isLocked == true 的文档禁止 Agent 直接写入。
public actor AnchorStore {
    private struct ApprovalJournal: Codable {
        let before: String
        let after: String
        let decision: ChangeProposal
    }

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
        let docs = try decoder.decode([AnchorDocument].self, from: data).map { stored in
            var document = stored
            document.filePath = try anchorURL(for: stored.filePath).path
            return document
        }
        return docs.sorted { $0.updatedAt > $1.updatedAt }
    }

    @discardableResult
    public func createAnchor(
        title: String,
        markdown: String,
        isLocked: Bool = true,
        id: UUID? = nil,
        sourceRawEntryID: UUID? = nil,
        referenceRawEntryIDs: [UUID]? = nil
    ) throws -> AnchorDocument {
        let lock = try lockProposals()
        defer { close(lock) }
        try layout.ensureDirectoriesExist()
        var all = try listAnchors()
        let slug = Self.slugify(title)
        var fileURL: URL
        repeat {
            let filename = "\(slug)-\(UUID().uuidString.prefix(6).lowercased()).md"
            fileURL = try anchorURL(for: filename)
        } while FileManager.default.fileExists(atPath: fileURL.path)
        try markdown.write(to: fileURL, atomically: true, encoding: .utf8)

        let doc = AnchorDocument(
            id: id ?? UUID(),
            title: title,
            filePath: fileURL.path,
            isLocked: isLocked,
            updatedAt: Date(),
            sourceRawEntryID: sourceRawEntryID,
            referenceRawEntryIDs: referenceRawEntryIDs
        )
        all.insert(doc, at: 0)
        do {
            try saveManifest(all)
        } catch {
            try? FileManager.default.removeItem(at: fileURL)
            throw error
        }
        return doc
    }

    public func readContent(of anchor: AnchorDocument) throws -> String {
        try String(contentsOf: anchorURL(for: anchor.filePath), encoding: .utf8)
    }

    /// 仅限用户显式手动编辑或受控自动保存时调用；按需在修改前自动留一份版本快照至 anchors/.history/
    public func saveUserEdit(
        anchorID: UUID,
        newContent: String,
        syncTitleFromHeading: Bool = true,
        snapshotReason: String = "手动保存前",
        recordSnapshot shouldRecordSnapshot: Bool = true,
        expectedContent: String? = nil
    ) throws -> AnchorDocument {
        let lock = try lockProposals()
        defer { close(lock) }
        return try saveUserEditLocked(
            anchorID: anchorID,
            newContent: newContent,
            syncTitleFromHeading: syncTitleFromHeading,
            snapshotReason: snapshotReason,
            recordSnapshot: shouldRecordSnapshot,
            expectedContent: expectedContent
        )
    }

    // Callers must hold the Vault lock across the file and manifest writes.
    private func saveUserEditLocked(
        anchorID: UUID,
        newContent: String,
        syncTitleFromHeading: Bool = true,
        snapshotReason: String = "手动保存前",
        recordSnapshot shouldRecordSnapshot: Bool = true,
        expectedContent: String? = nil
    ) throws -> AnchorDocument {
        var all = try listAnchors()
        guard let idx = all.firstIndex(where: { $0.id == anchorID }) else {
            throw AnchorStoreError.anchorNotFound
        }

        let fileURL = try anchorURL(for: all[idx].filePath)
        let existing = try? ExternalMarkdownFile.read(at: fileURL)
        if let expectedContent {
            guard existing?.utf8.elementsEqual(expectedContent.utf8) == true else {
                throw MarkdownWriteConflict()
            }
        }
        if shouldRecordSnapshot, let existing, existing != newContent {
            try? recordSnapshot(anchorID: anchorID, content: existing, reason: snapshotReason)
        }

        if let expectedContent {
            try ExternalMarkdownFile.write(newContent, to: fileURL, replacing: expectedContent)
        } else {
            try ExternalMarkdownFile.write(newContent, to: fileURL)
        }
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

        let lock = try lockProposals()
        defer { close(lock) }
        var all = try listAnchors()
        guard let idx = all.firstIndex(where: { $0.id == anchorID }) else {
            throw AnchorStoreError.anchorNotFound
        }

        let fileURL = try anchorURL(for: all[idx].filePath)
        if let current = try? String(contentsOf: fileURL, encoding: .utf8) {
            var lines = current.components(separatedBy: "\n")
            if let firstNonEmpty = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }),
               lines[firstNonEmpty].trimmingCharacters(in: .whitespaces).hasPrefix("# ") {
                lines[firstNonEmpty] = "# \(trimmed)"
                try lines.joined(separator: "\n").write(to: fileURL, atomically: true, encoding: .utf8)
            }
        }

        all[idx].title = trimmed
        all[idx].updatedAt = Date()
        try saveManifest(all)
        return all[idx]
    }

    /// 删除锚点文档及其关联的变更建议（仅允许用户显式删除，不影响不可变 raw/ 原始流）
    public func deleteAnchor(anchorID: UUID) throws {
        let lock = try lockProposals()
        defer { close(lock) }
        var all = try listAnchors()
        guard let idx = all.firstIndex(where: { $0.id == anchorID }) else {
            throw AnchorStoreError.anchorNotFound
        }
        let target = all.remove(at: idx)
        let fileURL = try anchorURL(for: target.filePath)
        if FileManager.default.fileExists(atPath: fileURL.path) {
            try FileManager.default.removeItem(at: fileURL)
        }
        try saveManifest(all)

        let remainingProposals = try readProposals().filter { $0.targetAnchorID != anchorID }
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
        let lock = try lockProposals()
        defer { close(lock) }
        let snapshots = try listSnapshots(anchorID: anchorID)
        guard let target = snapshots.first(where: { $0.id == snapshotID }) else {
            throw AnchorStoreError.anchorNotFound
        }
        let updated = try saveUserEditLocked(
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
    @discardableResult
    public func agentWrite(anchorID: UUID, newContent: String, expectedContent: String? = nil) throws -> AnchorDocument {
        let lock = try lockProposals()
        defer { close(lock) }
        try Task.checkCancellation()
        let all = try listAnchors()
        guard let anchor = all.first(where: { $0.id == anchorID }) else {
            throw AnchorStoreError.anchorNotFound
        }
        if anchor.isLocked {
            throw AnchorStoreError.anchorLockedForAgentWrite(title: anchor.title)
        }
        guard let expectedContent else {
            return try saveUserEditLocked(anchorID: anchorID, newContent: newContent)
        }
        let fileURL = try anchorURL(for: anchor.filePath)
        guard try ExternalMarkdownFile.read(at: fileURL).utf8.elementsEqual(expectedContent.utf8) else {
            throw MarkdownWriteConflict()
        }
        if newContent != expectedContent {
            try recordSnapshot(anchorID: anchorID, content: expectedContent, reason: "AI 直接修改前")
        }
        do {
            return try saveUserEditLocked(
                anchorID: anchorID, newContent: newContent, recordSnapshot: false, expectedContent: expectedContent
            )
        } catch {
            if !(error is MarkdownWriteConflict) {
                try? ExternalMarkdownFile.write(expectedContent, to: fileURL, replacing: newContent)
            }
            throw error
        }
    }

    public func setLocked(anchorID: UUID, isLocked: Bool) throws -> AnchorDocument {
        let lock = try lockProposals()
        defer { close(lock) }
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
        guard let lock = try? lockProposals() else { return try readProposals(recoverOnDisk: false) }
        defer { close(lock) }
        return try readProposals()
    }

    private func readProposals(recoverOnDisk: Bool = true) throws -> [ChangeProposal] {
        guard FileManager.default.fileExists(atPath: layout.proposalsFileURL.path) else {
            return []
        }
        let data = try Data(contentsOf: layout.proposalsFileURL)
        var list = try decoder.decode([ChangeProposal].self, from: data)
        var recovered: [URL] = []
        for index in list.indices {
            let proposal = list[index]
            let url = approvalJournalURL(for: proposal.id)
            if let journal = try? readApprovalJournal(at: url),
               let anchor = try? listAnchors().first(where: { $0.id == proposal.targetAnchorID }),
               let disk = try? readContent(of: anchor),
               Self.digest(disk) == journal.after {
                var reconciled = proposal
                for hunkIndex in reconciled.hunks.indices where reconciled.hunks[hunkIndex].status == .pending {
                    let id = reconciled.hunks[hunkIndex].id
                    if let accepted = journal.decision.hunks.first(where: { $0.id == id && $0.status == .accepted }) {
                        reconciled.hunks[hunkIndex] = accepted
                    }
                }
                if !reconciled.hunks.isEmpty {
                    reconciled.status = Self.recomputeProposalStatus(reconciled.hunks)
                } else if reconciled.status == .pending {
                    reconciled.status = journal.decision.status
                }
                list[index] = reconciled
                recovered.append(url)
            }
        }
        if recoverOnDisk, !recovered.isEmpty, (try? saveProposals(list)) != nil {
            for url in recovered { try? FileManager.default.removeItem(at: url) }
        }
        return list.sorted { $0.createdAt > $1.createdAt }
    }

    @discardableResult
    public func submitProposal(_ proposal: ChangeProposal) throws -> ChangeProposal {
        let lock = try lockProposals()
        defer { close(lock) }
        try Task.checkCancellation()
        var all = try readProposals()
        all.insert(proposal, at: 0)
        try saveProposals(all)
        return proposal
    }

    /// 用户审批通过整条 PR（接受所有待审 hunk）
    public func acceptProposal(id: UUID) throws -> (AnchorDocument, ChangeProposal) {
        let lock = try lockProposals()
        defer { close(lock) }
        var proposals = try readProposals()
        guard let pIdx = proposals.firstIndex(where: { $0.id == id }) else {
            throw AnchorStoreError.proposalNotFound
        }
        var proposal = proposals[pIdx]

        let anchors = try listAnchors()
        guard let anchor = anchors.first(where: { $0.id == proposal.targetAnchorID }) else {
            throw AnchorStoreError.anchorNotFound
        }

        if proposal.status == .accepted { return (anchor, proposal) }
        guard proposal.status == .pending else { throw AnchorStoreError.proposalAlreadyReviewed }
        let original = try readContent(of: anchor)
        var content = original
        if proposal.hunks.isEmpty {
            let addition = proposal.proposedAddition.isEmpty
                ? Self.extractAdditions(fromUnifiedDiff: proposal.diffPatch)
                : proposal.proposedAddition
            content = content.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n" + addition + "\n"
        } else {
            for idx in proposal.hunks.indices where proposal.hunks[idx].status == .pending {
                let hunk = proposal.hunks[idx]
                guard let merged = HunkMatcher.applying(
                    originalText: hunk.originalText,
                    proposedText: hunk.proposedText,
                    paragraphIndex: hunk.anchorParagraphIndex,
                    to: content
                ) else {
                    throw AnchorStoreError.hunkOriginalNotUnique
                }
                content = merged
                proposal.hunks[idx].status = .accepted
            }
        }

        proposal.status = .accepted
        proposals[pIdx] = proposal
        let updatedAnchor = try commitApproval(
            anchorID: anchor.id, before: original, after: content, decision: proposal,
            proposals: proposals, snapshotReason: "批量接受修改建议前"
        )
        return (updatedAnchor, proposal)
    }

    /// Nimbalyst 风格：逐块（Hunk）接受单处行内修改建议（支持「编辑后再接受」）
    public func acceptHunk(
        proposalID: UUID,
        hunkID: UUID,
        editedProposedText: String? = nil
    ) throws -> (AnchorDocument, ChangeProposal) {
        let lock = try lockProposals()
        defer { close(lock) }
        var proposals = try readProposals()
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

        var effectiveHunk = proposal.hunks[hIdx]
        if effectiveHunk.status == .accepted { return (anchor, proposal) }
        guard effectiveHunk.status == .pending else { throw AnchorStoreError.proposalAlreadyReviewed }
        let current = try readContent(of: anchor)
        if let editedProposedText {
            effectiveHunk = DiffHunk(
                id: effectiveHunk.id,
                anchorParagraphIndex: effectiveHunk.anchorParagraphIndex,
                originalText: effectiveHunk.originalText,
                proposedText: editedProposedText.trimmingCharacters(in: .whitespacesAndNewlines),
                rationale: effectiveHunk.rationale,
                sourceRawEntryIDs: effectiveHunk.sourceRawEntryIDs,
                status: effectiveHunk.status
            )
        }

        guard let merged = HunkMatcher.applying(
            originalText: effectiveHunk.originalText,
            proposedText: effectiveHunk.proposedText,
            paragraphIndex: effectiveHunk.anchorParagraphIndex,
            to: current
        ) else {
            throw AnchorStoreError.hunkOriginalNotUnique
        }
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
        let updatedAnchor = try commitApproval(
            anchorID: anchor.id, before: current, after: merged, decision: proposal,
            proposals: proposals, snapshotReason: "接受行内修改建议前"
        )
        return (updatedAnchor, proposal)
    }

    /// Nimbalyst 风格：逐块（Hunk）拒绝单处行内 Diff（文档原封不动）
    public func rejectHunk(proposalID: UUID, hunkID: UUID) throws -> ChangeProposal {
        let lock = try lockProposals()
        defer { close(lock) }
        var proposals = try readProposals()
        guard let pIdx = proposals.firstIndex(where: { $0.id == proposalID }) else {
            throw AnchorStoreError.proposalNotFound
        }
        var proposal = proposals[pIdx]
        guard let hIdx = proposal.hunks.firstIndex(where: { $0.id == hunkID }) else {
            throw AnchorStoreError.proposalNotFound
        }

        guard proposal.hunks[hIdx].status == .pending else { throw AnchorStoreError.proposalAlreadyReviewed }
        proposal.hunks[hIdx].status = .rejected
        proposal.status = Self.recomputeProposalStatus(proposal.hunks)
        proposals[pIdx] = proposal
        try saveProposals(proposals)
        try? FileManager.default.removeItem(at: approvalJournalURL(for: proposalID))
        return proposal
    }

    public func rejectProposal(id: UUID) throws -> ChangeProposal {
        let lock = try lockProposals()
        defer { close(lock) }
        var proposals = try readProposals()
        guard let pIdx = proposals.firstIndex(where: { $0.id == id }) else {
            throw AnchorStoreError.proposalNotFound
        }
        guard proposals[pIdx].status == .pending else { throw AnchorStoreError.proposalAlreadyReviewed }
        for hIdx in proposals[pIdx].hunks.indices where proposals[pIdx].hunks[hIdx].status == .pending {
            proposals[pIdx].hunks[hIdx].status = .rejected
        }
        proposals[pIdx].status = Self.recomputeProposalStatus(proposals[pIdx].hunks)
        try saveProposals(proposals)
        try? FileManager.default.removeItem(at: approvalJournalURL(for: id))
        return proposals[pIdx]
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

    private func lockProposals() throws -> Int32 {
        let url = layout.rootURL.appendingPathComponent(".proposals.lock")
        let descriptor = open(url.path, O_RDONLY | O_CREAT | O_CLOEXEC, 0o666)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard flock(descriptor, LOCK_EX) == 0 else {
            let failure = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            close(descriptor)
            throw failure
        }
        return descriptor
    }

    private func approvalJournalURL(for proposalID: UUID) -> URL {
        layout.anchorsHistoryDirectoryURL.appendingPathComponent(".approval-\(proposalID.uuidString).json")
    }

    private func readApprovalJournal(at url: URL) throws -> ApprovalJournal? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try decoder.decode(ApprovalJournal.self, from: Data(contentsOf: url))
    }

    private static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).description
    }

    private func commitApproval(
        anchorID: UUID, before: String, after: String, decision: ChangeProposal,
        proposals: [ChangeProposal], snapshotReason: String
    ) throws -> AnchorDocument {
        let url = approvalJournalURL(for: decision.id)
        let journal = ApprovalJournal(before: Self.digest(before), after: Self.digest(after), decision: decision)
        let previousJournal = try readApprovalJournal(at: url)
        if let previousJournal, previousJournal.before != journal.before {
            throw AnchorStoreError.interruptedApproval
        }
        try FileManager.default.createDirectory(at: layout.anchorsHistoryDirectoryURL, withIntermediateDirectories: true)
        if journal.before != journal.after {
            try recordSnapshot(anchorID: anchorID, content: before, reason: snapshotReason)
        }
        try encoder.encode(journal).write(to: url, options: .atomic)
        let updated: AnchorDocument
        do {
            updated = try saveUserEditLocked(
                anchorID: anchorID, newContent: after, recordSnapshot: false, expectedContent: before
            )
        } catch let error as MarkdownWriteConflict {
            // The version check failed before the document write.
            if let previousJournal {
                try? encoder.encode(previousJournal).write(to: url, options: .atomic)
            } else {
                try? FileManager.default.removeItem(at: url)
            }
            throw error
        }
        // The journal records the decision until it can be folded into the proposal list.
        if (try? saveProposals(proposals)) != nil {
            try? FileManager.default.removeItem(at: url)
        }
        return updated
    }

    // Earlier manifests stored absolute paths. The filename is stable across copies and moves.
    private func anchorURL(for path: String) throws -> URL {
        let filename = path.hasPrefix("/") ? (path as NSString).lastPathComponent : path
        guard !filename.contains("/"), (filename as NSString).pathExtension.lowercased() == "md" else {
            throw AnchorStoreError.invalidAnchorPath
        }
        let directory = layout.rootURL.resolvingSymlinksInPath().appendingPathComponent("anchors", isDirectory: true)
        let file = directory.appendingPathComponent(filename, isDirectory: false)
        guard file.resolvingSymlinksInPath().path == file.path else {
            throw AnchorStoreError.invalidAnchorPath
        }
        return file
    }

    private func saveManifest(_ anchors: [AnchorDocument]) throws {
        try layout.ensureDirectoriesExist()
        let stored = anchors.map { anchor in
            var document = anchor
            document.filePath = (anchor.filePath as NSString).lastPathComponent
            return document
        }
        let data = try encoder.encode(stored)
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
