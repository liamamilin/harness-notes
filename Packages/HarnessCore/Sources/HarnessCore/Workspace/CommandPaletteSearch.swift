import Foundation

/// ⌘K 查询代次：输入变化时抬升；结果与回车激活都必须属于当前代次。
public struct CommandPaletteQueryEpoch: Hashable, Sendable, Equatable {
    public let generation: UInt64
    public let query: String

    public init(generation: UInt64, query: String) {
        self.generation = generation
        self.query = CommandPaletteAsyncGate.normalizedQuery(query)
    }
}

/// 应用实际的 ⌘K 输入状态机：Binding setter 同步写入查询、抬升代次并清空旧结果。
public struct CommandPaletteInputSession: Sendable, Equatable {
    public var query: String = ""
    public var generation: UInt64 = 0
    public var rawHits: [CommandPaletteRawHit] = []
    public var hitsEpoch: CommandPaletteQueryEpoch? = nil
    public var anchorHits: [CommandPaletteAnchorHit] = []
    public var isSearching: Bool = false

    public init() {}

    public var currentEpoch: CommandPaletteQueryEpoch {
        CommandPaletteQueryEpoch(generation: generation, query: query)
    }

    /// 与 TextField Binding setter / `AppState.applyCommandPaletteQuery` 同一入口：同步失效旧条目。
    @discardableResult
    public mutating func applyInput(_ newQuery: String) -> CommandPaletteQueryEpoch {
        query = newQuery
        generation &+= 1
        rawHits = []
        hitsEpoch = nil
        anchorHits = []
        isSearching = false
        return currentEpoch
    }

    public mutating func setAnchorHits(_ hits: [CommandPaletteAnchorHit]) {
        anchorHits = hits
    }

    public mutating func beginAsyncSearch() {
        isSearching = !CommandPaletteAsyncGate.normalizedQuery(query).isEmpty
    }

    @discardableResult
    public mutating func commitRawHits(
        _ hits: [SearchHit],
        producedFor: CommandPaletteQueryEpoch
    ) -> Bool {
        guard CommandPaletteAsyncGate.commitAsyncHitsIfCurrent(
            producedFor: producedFor,
            current: currentEpoch
        ) else { return false }
        rawHits = CommandPaletteRawHit.wrap(hits, queryEpoch: producedFor)
        hitsEpoch = producedFor
        isSearching = false
        return true
    }

    public func canActivate(_ hit: CommandPaletteRawHit) -> Bool {
        CommandPaletteRawHit.canActivate(
            entry: hit,
            currentEpoch: currentEpoch,
            currentEntryIDs: Set(rawHits.map(\.entryID))
        )
    }
}

/// ⌘K 异步 / 同步结果归属闸门。
public enum CommandPaletteAsyncGate: Sendable {
    public static func normalizedQuery(_ query: String) -> String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func areHitsSelectable(hitsQuery: String?, currentQuery: String) -> Bool {
        guard let hitsQuery else { return false }
        let current = normalizedQuery(currentQuery)
        guard !current.isEmpty, !hitsQuery.isEmpty else { return false }
        return hitsQuery == current
    }

    public static func canActivate(
        entryEpoch: CommandPaletteQueryEpoch?,
        currentEpoch: CommandPaletteQueryEpoch
    ) -> Bool {
        guard let entryEpoch else { return false }
        guard entryEpoch.generation == currentEpoch.generation else { return false }
        return entryEpoch.query == currentEpoch.query && !currentEpoch.query.isEmpty
    }

    /// 模拟 App 写入异步结果：仅当仍属当前代次时接受。
    public static func commitAsyncHitsIfCurrent(
        producedFor: CommandPaletteQueryEpoch,
        current: CommandPaletteQueryEpoch
    ) -> Bool {
        canActivate(entryEpoch: producedFor, currentEpoch: current)
    }
}

/// ⌘K 随记结果：查询代次随每条结果一起传入，激活时核对该条目自身的代次与 ID。
public struct CommandPaletteRawHit: Identifiable, Hashable, Sendable, Equatable {
    public var id: UUID { entryID }
    public let entryID: UUID
    public let entry: RawEntry
    public let snippet: String
    public let score: Double
    public let matchKind: SearchMatchKind
    public let queryEpoch: CommandPaletteQueryEpoch

    public init(
        entryID: UUID,
        entry: RawEntry,
        snippet: String,
        score: Double,
        matchKind: SearchMatchKind,
        queryEpoch: CommandPaletteQueryEpoch
    ) {
        self.entryID = entryID
        self.entry = entry
        self.snippet = snippet
        self.score = score
        self.matchKind = matchKind
        self.queryEpoch = queryEpoch
    }

    public init(hit: SearchHit, queryEpoch: CommandPaletteQueryEpoch) {
        self.init(
            entryID: hit.entry.id,
            entry: hit.entry,
            snippet: hit.snippet,
            score: hit.score,
            matchKind: hit.matchKind,
            queryEpoch: queryEpoch
        )
    }

    /// 激活闸门：条目代次必须属于当前查询，且 ID 仍在当前结果集中。
    public static func canActivate(
        entry: CommandPaletteRawHit,
        currentEpoch: CommandPaletteQueryEpoch,
        currentEntryIDs: Set<UUID>
    ) -> Bool {
        guard CommandPaletteAsyncGate.canActivate(
            entryEpoch: entry.queryEpoch,
            currentEpoch: currentEpoch
        ) else { return false }
        return currentEntryIDs.contains(entry.entryID)
    }

    public static func wrap(
        _ hits: [SearchHit],
        queryEpoch: CommandPaletteQueryEpoch
    ) -> [CommandPaletteRawHit] {
        hits.map { CommandPaletteRawHit(hit: $0, queryEpoch: queryEpoch) }
    }
}

public enum CommandPaletteAnchorMatchKind: String, Sendable, Equatable {
    case title
    case body
}

public struct CommandPaletteAnchorHit: Identifiable, Sendable, Equatable {
    public var id: UUID { documentID }
    public let documentID: UUID
    public let title: String
    public let matchKind: CommandPaletteAnchorMatchKind
    public let snippet: String
    public let updatedAt: Date
    public let queryEpoch: CommandPaletteQueryEpoch

    public init(
        documentID: UUID,
        title: String,
        matchKind: CommandPaletteAnchorMatchKind,
        snippet: String,
        updatedAt: Date,
        queryEpoch: CommandPaletteQueryEpoch
    ) {
        self.documentID = documentID
        self.title = title
        self.matchKind = matchKind
        self.snippet = snippet
        self.updatedAt = updatedAt
        self.queryEpoch = queryEpoch
    }
}

/// ⌘K 本机受保护笔记检索：标题优先，正文子串命中并返回片段；不依赖网络。
public enum CommandPaletteAnchorSearch: Sendable {
    public static func match(
        anchors: [AnchorDocument],
        contents: [UUID: String],
        query: String,
        queryEpoch: CommandPaletteQueryEpoch,
        limit: Int = 8
    ) -> [CommandPaletteAnchorHit] {
        let trimmed = CommandPaletteAsyncGate.normalizedQuery(query)
        guard !trimmed.isEmpty else { return [] }
        let needle = trimmed.lowercased()
        var titleHits: [CommandPaletteAnchorHit] = []
        var bodyHits: [CommandPaletteAnchorHit] = []

        for doc in anchors {
            if doc.title.localizedCaseInsensitiveContains(trimmed) {
                titleHits.append(
                    CommandPaletteAnchorHit(
                        documentID: doc.id,
                        title: doc.title,
                        matchKind: .title,
                        snippet: "受保护笔记",
                        updatedAt: doc.updatedAt,
                        queryEpoch: queryEpoch
                    )
                )
                continue
            }
            let body = contents[doc.id] ?? ""
            guard body.localizedCaseInsensitiveContains(trimmed) else { continue }
            bodyHits.append(
                CommandPaletteAnchorHit(
                    documentID: doc.id,
                    title: doc.title,
                    matchKind: .body,
                    snippet: makeSnippet(in: body, query: trimmed),
                    updatedAt: doc.updatedAt,
                    queryEpoch: queryEpoch
                )
            )
        }

        titleHits.sort { lhs, rhs in
            let lPrefix = lhs.title.lowercased().hasPrefix(needle)
            let rPrefix = rhs.title.lowercased().hasPrefix(needle)
            if lPrefix != rPrefix { return lPrefix }
            return lhs.updatedAt > rhs.updatedAt
        }
        bodyHits.sort { $0.updatedAt > $1.updatedAt }

        var seen = Set<UUID>()
        var merged: [CommandPaletteAnchorHit] = []
        for hit in titleHits + bodyHits {
            guard seen.insert(hit.documentID).inserted else { continue }
            merged.append(hit)
            if merged.count >= max(0, limit) { break }
        }
        return merged
    }

    public static func makeSnippet(in content: String, query: String, radius: Int = 36) -> String {
        let flattened = content
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !flattened.isEmpty else { return "" }
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty,
              let range = flattened.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) else {
            return String(flattened.prefix(radius * 2))
        }
        let lower = flattened.index(range.lowerBound, offsetBy: -radius, limitedBy: flattened.startIndex) ?? flattened.startIndex
        let upper = flattened.index(range.upperBound, offsetBy: radius, limitedBy: flattened.endIndex) ?? flattened.endIndex
        var snippet = String(flattened[lower..<upper])
        if lower != flattened.startIndex { snippet = "…" + snippet }
        if upper != flattened.endIndex { snippet += "…" }
        return snippet
    }
}
