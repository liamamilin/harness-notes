import Foundation

/// 浏览器隐喻标签页需要满足的最小形状：唯一 ID + 可比较的内容类型
public protocol WorkspaceTabItem: Identifiable, Equatable, Sendable where ID == UUID {
    associatedtype Kind: Hashable, Sendable
    var kind: Kind { get }
    /// 为 true 时同类标签允许并存（如写作纸张）；为 false 时重复打开/恢复会复用已存在的同类标签
    var allowsDuplicateKind: Bool { get }
}

public struct ClosedTabRecord<Tab: WorkspaceTabItem>: Equatable, Sendable {
    public let tab: Tab
    public let draft: String?

    public init(tab: Tab, draft: String?) {
        self.tab = tab
        self.draft = draft
    }
}

/// 标签栏 + 历史栈 + 已关闭栈的纯值状态机（无 UI 依赖，App 层负责持久化与草稿等副作用）
public struct WorkspaceTabState<Tab: WorkspaceTabItem>: Equatable, Sendable {
    public static var closedTabCapacity: Int { 10 }

    public enum ReopenOutcome: Equatable, Sendable {
        /// 已存在同类标签，直接激活它（关闭记录中的草稿被丢弃）
        case focusedExisting(UUID)
        /// 原样恢复了关闭的标签，草稿由调用方决定是否回填
        case restored(ClosedTabRecord<Tab>)
    }

    public var tabs: [Tab]
    public var activeTabID: UUID
    public var history: [UUID]
    public var historyCursor: Int
    public var recentlyClosed: [ClosedTabRecord<Tab>]

    public init(
        tabs: [Tab],
        activeTabID: UUID,
        history: [UUID],
        historyCursor: Int,
        recentlyClosed: [ClosedTabRecord<Tab>] = []
    ) {
        self.tabs = tabs
        self.activeTabID = activeTabID
        self.history = history
        self.historyCursor = historyCursor
        self.recentlyClosed = recentlyClosed
    }

    public var canGoBack: Bool { previousHistoryIndex != nil }
    public var canGoForward: Bool { nextHistoryIndex != nil }
    public var canReopenClosedTab: Bool { !recentlyClosed.isEmpty }

    private var previousHistoryIndex: Int? {
        guard history.indices.contains(historyCursor) else { return nil }
        return history[..<historyCursor].indices.reversed().first(where: canVisitHistoryEntry)
    }

    private var nextHistoryIndex: Int? {
        guard history.indices.contains(historyCursor) else { return nil }
        return history[(historyCursor + 1)...].indices.first(where: canVisitHistoryEntry)
    }

    private func canVisitHistoryEntry(_ index: Int) -> Bool {
        let id = history[index]
        return id != activeTabID && contains(id)
    }

    public func contains(_ id: UUID) -> Bool {
        tabs.contains { $0.id == id }
    }

    /// 激活标签；`recordHistory` 时截断前进分支并追加到历史栈。目标不存在返回 false。
    @discardableResult
    public mutating func select(_ id: UUID, recordHistory: Bool = true) -> Bool {
        guard contains(id) else { return false }
        activeTabID = id
        if recordHistory {
            if historyCursor < history.count - 1 {
                history = Array(history.prefix(historyCursor + 1))
            }
            if history.last != id {
                history.append(id)
                historyCursor = history.count - 1
            }
        }
        return true
    }

    /// 打开标签：不允许重复的类型若已存在同类标签则复用并激活，否则追加并激活。返回最终激活的标签 ID。
    @discardableResult
    public mutating func open(_ tab: Tab) -> UUID {
        if !tab.allowsDuplicateKind, let existing = tabs.first(where: { $0.kind == tab.kind }) {
            select(existing.id)
            return existing.id
        }
        tabs.append(tab)
        select(tab.id)
        return tab.id
    }

    /// 关闭标签并压入已关闭栈；只剩 1 个标签或目标不存在时拒绝（返回 false），保证标签栏永不被掏空。
    /// 关闭的是当前标签时，激活其左侧相邻标签（不记录历史）。
    @discardableResult
    public mutating func close(_ id: UUID, draft: String?) -> Bool {
        guard tabs.count > 1, let idx = tabs.firstIndex(where: { $0.id == id }) else { return false }
        let removed = tabs.remove(at: idx)
        pushClosed([ClosedTabRecord(tab: removed, draft: draft)])
        if activeTabID == id {
            select(tabs[max(0, idx - 1)].id, recordHistory: false)
        }
        return true
    }

    /// 关闭除目标外的全部标签，按原顺序压栈以便 `⌘⇧T` 逐个找回。返回被关闭的标签；不满足条件返回 nil。
    public mutating func closeOthers(keeping id: UUID, draftFor: (UUID) -> String?) -> [Tab]? {
        guard tabs.count > 1, let target = tabs.first(where: { $0.id == id }) else { return nil }
        let closed = tabs.filter { $0.id != id }
        pushClosed(closed.map { ClosedTabRecord(tab: $0, draft: draftFor($0.id)) })
        tabs = [target]
        select(target.id, recordHistory: false)
        return closed
    }

    /// 按 LIFO 恢复最近关闭的标签。
    public mutating func reopenLastClosed() -> ReopenOutcome? {
        guard let last = recentlyClosed.popLast() else { return nil }
        if !last.tab.allowsDuplicateKind, let existing = tabs.first(where: { $0.kind == last.tab.kind }) {
            select(existing.id)
            return .focusedExisting(existing.id)
        }
        tabs.append(last.tab)
        select(last.tab.id)
        return .restored(last)
    }

    /// `⌘1`–`⌘9` 映射（`⌘9` 固定为最后一个标签）
    public func tabID(atShortcutIndex oneBasedIndex: Int) -> UUID? {
        guard !tabs.isEmpty else { return nil }
        if oneBasedIndex == 9 { return tabs.last?.id }
        let idx = oneBasedIndex - 1
        return tabs.indices.contains(idx) ? tabs[idx].id : nil
    }

    /// 历史后退；跳过已关闭的标签和当前标签。
    @discardableResult
    public mutating func goBack() -> Bool {
        guard let index = previousHistoryIndex else { return false }
        historyCursor = index
        return select(history[index], recordHistory: false)
    }

    @discardableResult
    public mutating func goForward() -> Bool {
        guard let index = nextHistoryIndex else { return false }
        historyCursor = index
        return select(history[index], recordHistory: false)
    }

    private mutating func pushClosed(_ records: [ClosedTabRecord<Tab>]) {
        recentlyClosed.append(contentsOf: records)
        if recentlyClosed.count > Self.closedTabCapacity {
            recentlyClosed.removeFirst(recentlyClosed.count - Self.closedTabCapacity)
        }
    }
}
