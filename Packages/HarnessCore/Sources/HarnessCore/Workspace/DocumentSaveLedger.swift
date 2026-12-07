import Foundation

/// 按文档维度记录「编辑器中尚未落盘的草稿」与「保存代次」，防止跨文档串写与迟到保存回滚内容。
///
/// - 每次保存通过 `beginSave` 领取票据，票据同时冻结目标文档 ID 与内容快照；
///   落盘必须使用票据中的 ID 与内容，因此延迟执行的保存不可能写到别的文档。
/// - 同一文档的多次保存乱序完成时，只有最新代次可以回写内存中的「已持久化内容」，
///   旧代次完成后不会把编辑器内容回滚成旧版本。
public struct DocumentSaveLedger<DocumentID: Hashable & Sendable>: Sendable {
    public struct Ticket: Hashable, Sendable {
        public let documentID: DocumentID
        public let content: String
        public let generation: UInt64
    }

    public private(set) var pendingDrafts: [DocumentID: String] = [:]
    private var nextGeneration: UInt64 = 0
    private var latestGeneration: [DocumentID: UInt64] = [:]

    public init() {}

    public func pendingDraft(for id: DocumentID) -> String? {
        pendingDrafts[id]
    }

    /// 编辑器内容变化时调用：与已落盘内容一致则清除草稿，否则记为待保存
    public mutating func noteDraft(_ content: String, for id: DocumentID, persisted: String?) {
        if persisted == content {
            pendingDrafts.removeValue(forKey: id)
        } else {
            pendingDrafts[id] = content
        }
    }

    /// 保存失败时保留草稿，等待下次重试或退出前冲刷
    public mutating func markDirty(_ content: String, for id: DocumentID) {
        pendingDrafts[id] = content
    }

    /// 从磁盘重新加载等场景下主动丢弃草稿
    public mutating func discardDraft(for id: DocumentID) {
        pendingDrafts.removeValue(forKey: id)
    }

    /// 仅当草稿与给定内容一致时清除（保存期间用户继续输入的新草稿不会被误清）
    public mutating func clearDraft(for id: DocumentID, ifMatching content: String) {
        if pendingDrafts[id] == content {
            pendingDrafts.removeValue(forKey: id)
        }
    }

    public mutating func beginSave(_ content: String, for id: DocumentID) -> Ticket {
        nextGeneration &+= 1
        latestGeneration[id] = nextGeneration
        return Ticket(documentID: id, content: content, generation: nextGeneration)
    }

    public func isLatest(_ ticket: Ticket) -> Bool {
        latestGeneration[ticket.documentID] == ticket.generation
    }

    /// 落盘成功后调用：清除与本次内容一致的草稿；返回是否为该文档的最新代次（仅最新代次可回写内存）
    @discardableResult
    public mutating func completeSave(_ ticket: Ticket) -> Bool {
        clearDraft(for: ticket.documentID, ifMatching: ticket.content)
        return isLatest(ticket)
    }
}
