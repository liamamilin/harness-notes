import Foundation

/// 本地 MCP（Model Context Protocol）服务端内核（JSON-RPC 2.0 over stdio）
/// 将 HarnessNotes 本地知识库的混合检索、受保护笔记只读、不可变随记写入、
/// 以及行内修改建议安全阀（propose_anchor_edit）安全暴露给外部 Coding Agent。
public actor MCPServerEngine {
    public let layout: VaultLayout
    private let rawStore: RawStreamStore
    private let database: DatabaseManager
    private let anchorStore: AnchorStore
    private let policyStore: PolicyStore
    private let ingestion: IngestionActor
    private let embedder: AppleNLEmbeddingProvider

    public init(layout: VaultLayout) throws {
        try layout.ensureDirectoriesExist()
        self.layout = layout
        self.rawStore = try RawStreamStore(layout: layout)
        self.database = try DatabaseManager(databaseURL: layout.databaseFileURL)
        self.anchorStore = try AnchorStore(layout: layout)
        self.policyStore = try PolicyStore(layout: layout)
        self.ingestion = IngestionActor(rawStore: rawStore, database: database)
        self.embedder = AppleNLEmbeddingProvider()
    }

    /// 启动时确保 SQLite FTS 索引与不可变 raw/*.jsonl 同步
    public func warmIndex() async throws {
        let count = try await database.countEntries()
        let rawEntries = try await rawStore.readAll()
        if count < rawEntries.count {
            _ = try await ingestion.syncIndexFromRawStream()
        }
    }

    /// 处理单条 JSON-RPC 2.0 请求；Notification 类消息返回 nil
    public func handleJSONRPCData(_ data: Data) async -> Data? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return encodeJSONRPCError(id: nil, code: -32700, message: "Parse error: invalid JSON")
        }

        let id = obj["id"]
        guard let method = obj["method"] as? String else {
            return encodeJSONRPCError(id: id, code: -32600, message: "Invalid Request: missing method")
        }
        let params = obj["params"] as? [String: Any] ?? [:]

        // Notifications（无 id）不返回响应
        if id == nil || method.hasPrefix("notifications/") {
            return nil
        }

        switch method {
        case "initialize":
            let result: [String: Any] = [
                "protocolVersion": "2024-11-05",
                "capabilities": [
                    "tools": ["listChanged": false],
                    "resources": ["subscribe": false, "listChanged": false]
                ],
                "serverInfo": [
                    "name": "harness-notes",
                    "version": "1.0.0"
                ]
            ]
            return encodeJSONRPCResult(id: id, result: result)

        case "ping":
            return encodeJSONRPCResult(id: id, result: [String: Any]())

        case "tools/list":
            return encodeJSONRPCResult(id: id, result: ["tools": Self.makeToolDefinitions()])

        case "tools/call":
            guard let name = params["name"] as? String else {
                return encodeJSONRPCError(id: id, code: -32602, message: "Missing tool name")
            }
            let args = params["arguments"] as? [String: Any] ?? [:]
            let toolResult = await executeTool(name: name, arguments: args)
            return encodeJSONRPCResult(id: id, result: toolResult)

        case "resources/list":
            let resources = await listResources()
            return encodeJSONRPCResult(id: id, result: ["resources": resources])

        case "resources/read":
            guard let uri = params["uri"] as? String else {
                return encodeJSONRPCError(id: id, code: -32602, message: "Missing resource uri")
            }
            do {
                let contents = try await readResource(uri: uri)
                return encodeJSONRPCResult(id: id, result: ["contents": contents])
            } catch {
                return encodeJSONRPCError(id: id, code: -32002, message: error.localizedDescription)
            }

        default:
            return encodeJSONRPCError(id: id, code: -32601, message: "Method not found: \(method)")
        }
    }

    // MARK: - Tools

    private func executeTool(name: String, arguments: [String: Any]) async -> [String: Any] {
        do {
            switch name {
            case "search_knowledge":
                let query = (arguments["query"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !query.isEmpty else {
                    return Self.toolError("参数 query 不能为空")
                }
                let limit = min(30, max(1, (arguments["limit"] as? Int) ?? 8))
                try await warmIndex()
                let hits = try await ingestion.hybridSearch(
                    query: query,
                    embeddingProvider: embedder,
                    embeddingModelKey: embedder.modelName,
                    limit: limit
                )
                let anchors = try await anchorStore.listAnchors()
                let lowerQuery = query.lowercased()
                let matchedAnchors = anchors.filter { $0.title.lowercased().contains(lowerQuery) }

                var lines: [String] = []
                if !matchedAnchors.isEmpty {
                    lines.append("### 匹配的受保护笔记（\(matchedAnchors.count)）")
                    for a in matchedAnchors.prefix(5) {
                        lines.append("- [\(a.title)] (id: \(a.id.uuidString), locked: \(a.isLocked))")
                    }
                }
                lines.append("### 相关随记（\(hits.count)）")
                if hits.isEmpty {
                    lines.append("（无匹配随记）")
                } else {
                    let df = ISO8601DateFormatter()
                    for (idx, hit) in hits.enumerated() {
                        let snippet = hit.entry.content.replacingOccurrences(of: "\n", with: " ")
                        lines.append("[\(idx + 1)] (id: \(hit.entry.id.uuidString), time: \(df.string(from: hit.entry.createdAt)), match: \(hit.matchKind.badgeLabel)) \(String(snippet.prefix(240)))")
                    }
                }
                return Self.toolSuccess(lines.joined(separator: "\n"))

            case "list_anchors":
                let limit = min(100, max(1, (arguments["limit"] as? Int) ?? 40))
                let anchors = try await anchorStore.listAnchors()
                let proposals = try await anchorStore.listProposals()
                var pendingByAnchor: [UUID: Int] = [:]
                for p in proposals {
                    pendingByAnchor[p.targetAnchorID, default: 0] += p.pendingHunkCount
                }

                if anchors.isEmpty {
                    return Self.toolSuccess("当前知识库暂无受保护笔记。")
                }
                let df = ISO8601DateFormatter()
                let lines = anchors.prefix(limit).map { a in
                    let pending = pendingByAnchor[a.id] ?? 0
                    return "- \(a.title) | id: \(a.id.uuidString) | locked: \(a.isLocked) | pending_suggestions: \(pending) | updated: \(df.string(from: a.updatedAt))"
                }
                return Self.toolSuccess(lines.joined(separator: "\n"))

            case "read_anchor":
                let anchor = try await resolveAnchor(
                    idString: arguments["id"] as? String,
                    title: arguments["title"] as? String
                )
                let content = try await anchorStore.readContent(of: anchor)
                let header = "# 元数据\n- title: \(anchor.title)\n- id: \(anchor.id.uuidString)\n- isLocked: \(anchor.isLocked)\n\n---\n\n"
                return Self.toolSuccess(header + content)

            case "capture_raw_entry":
                let content = (arguments["content"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !content.isEmpty else {
                    return Self.toolError("参数 content 不能为空")
                }
                var finalContent = content
                if let tags = arguments["tags"] as? [String], !tags.isEmpty {
                    let formatted = tags
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                        .map { $0.hasPrefix("#") ? $0 : "#\($0)" }
                    if !formatted.isEmpty {
                        finalContent += "\n\n" + formatted.joined(separator: " ")
                    }
                }
                let entry = try await ingestion.ingest(
                    content: finalContent,
                    source: .mcp,
                    extraMetadata: ["client": "mcp"],
                    embeddingProvider: embedder
                )
                return Self.toolSuccess("已安全追加至不可变随记流。\n- id: \(entry.id.uuidString)\n- source: mcp\n- length: \(entry.content.count) chars")

            case "propose_anchor_edit":
                let proposedText = (arguments["proposed_text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !proposedText.isEmpty else {
                    return Self.toolError("参数 proposed_text 不能为空")
                }
                let anchor = try await resolveAnchor(
                    idString: arguments["anchor_id"] as? String,
                    title: arguments["anchor_title"] as? String
                )
                let originalQuote = (arguments["original_quote"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let rationale = (arguments["rationale"] as? String ?? "外部 MCP Agent 提交的受保护修改建议").trimmingCharacters(in: .whitespacesAndNewlines)
                let currentMarkdown = try await anchorStore.readContent(of: anchor)
                let placement = HunkMatcher.placement(originalText: originalQuote, in: currentMarkdown)
                if case .unmatched = placement {
                    return Self.toolError("original_quote 在目标笔记中找不到，或出现了多次。请贴出更完整、且只出现一次的原文片段。未提交建议。")
                }

                let finalRationale = rationale.isEmpty ? "外部 MCP Agent 提交的受保护修改建议" : rationale
                let hunk = DiffHunk(
                    originalText: originalQuote,
                    proposedText: proposedText,
                    rationale: finalRationale
                )
                let diffPatch = hunk.isReplacement
                    ? "- \(originalQuote)\n+ \(proposedText)"
                    : "+ \(proposedText)"
                let proposal = ChangeProposal(
                    targetAnchorID: anchor.id,
                    sourceRawEntryIDs: [],
                    rationale: finalRationale,
                    diffPatch: diffPatch,
                    proposedAddition: proposedText,
                    hunks: [hunk]
                )
                let saved = try await anchorStore.submitProposal(proposal)
                return Self.toolSuccess(
                    "已提交受保护笔记的行内修改建议（原文零改动，需用户在 HarnessNotes 中逐条审阅接受）：\n- proposal_id: \(saved.id.uuidString)\n- anchor: \(anchor.title) (\(anchor.id.uuidString))\n- mode: \(placement == .append ? "append" : "replace")"
                )

            case "list_recent_raw":
                let limit = min(50, max(1, (arguments["limit"] as? Int) ?? 15))
                let entries = try await rawStore.readAll()
                let recent = Array(entries.suffix(limit).reversed())
                if recent.isEmpty {
                    return Self.toolSuccess("当前暂无随记记录。")
                }
                let df = ISO8601DateFormatter()
                let lines = recent.enumerated().map { idx, e in
                    let preview = e.content.replacingOccurrences(of: "\n", with: " ")
                    return "[\(idx + 1)] (id: \(e.id.uuidString), source: \(e.source.rawValue), time: \(df.string(from: e.createdAt))) \(String(preview.prefix(240)))"
                }
                return Self.toolSuccess(lines.joined(separator: "\n"))

            default:
                return Self.toolError("未知工具：\(name)")
            }
        } catch {
            return Self.toolError(error.localizedDescription)
        }
    }

    private func resolveAnchor(idString: String?, title: String?) async throws -> AnchorDocument {
        let anchors = try await anchorStore.listAnchors()
        if let idStr = idString?.trimmingCharacters(in: .whitespacesAndNewlines),
           let uuid = UUID(uuidString: idStr),
           let found = anchors.first(where: { $0.id == uuid }) {
            return found
        }
        if let rawTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines), !rawTitle.isEmpty {
            let exact = anchors.filter { $0.title.caseInsensitiveCompare(rawTitle) == .orderedSame }
            if exact.count == 1, let only = exact.first {
                return only
            }
            if exact.count > 1 {
                throw Self.ambiguousAnchorError(exact)
            }
            let partial = anchors.filter { $0.title.localizedCaseInsensitiveContains(rawTitle) }
            if partial.count == 1, let only = partial.first {
                return only
            }
            if partial.count > 1 {
                throw Self.ambiguousAnchorError(partial)
            }
        }
        throw NSError(
            domain: "HarnessMCPServer",
            code: 404,
            userInfo: [NSLocalizedDescriptionKey: "未找到匹配的受保护笔记（请提供有效的 id 或 title）"]
        )
    }

    private static func ambiguousAnchorError(_ anchors: [AnchorDocument]) -> NSError {
        let lines = anchors.prefix(8).map { "- \($0.title) (\($0.id.uuidString))" }.joined(separator: "\n")
        return NSError(
            domain: "HarnessMCPServer",
            code: 409,
            userInfo: [NSLocalizedDescriptionKey: "标题匹配到多篇笔记，请改用 id：\n\(lines)"]
        )
    }

    // MARK: - Resources

    private func listResources() async -> [[String: Any]] {
        var resources: [[String: Any]] = [
            [
                "uri": "harness://policy/constitution",
                "name": "AI 偏好与写作规则 (constitution.yaml)",
                "mimeType": "text/yaml",
                "description": "用户的长期个人知识库与写作风格偏好"
            ]
        ]
        if let anchors = try? await anchorStore.listAnchors() {
            for anchor in anchors.prefix(50) {
                resources.append([
                    "uri": "harness://anchors/\(anchor.id.uuidString)",
                    "name": anchor.title,
                    "mimeType": "text/markdown",
                    "description": anchor.isLocked ? "受保护笔记（只读，修改请调用 propose_anchor_edit）" : "笔记文档"
                ])
            }
        }
        return resources
    }

    private func readResource(uri: String) async throws -> [[String: Any]] {
        if uri == "harness://policy/constitution" {
            _ = try await policyStore.loadPolicy()
            let text = (try? String(contentsOf: layout.constitutionFileURL, encoding: .utf8)) ?? ""
            return [[
                "uri": uri,
                "mimeType": "text/yaml",
                "text": text
            ]]
        }
        let prefix = "harness://anchors/"
        if uri.hasPrefix(prefix) {
            let idStr = String(uri.dropFirst(prefix.count))
            let anchor = try await resolveAnchor(idString: idStr, title: nil)
            let md = try await anchorStore.readContent(of: anchor)
            return [[
                "uri": uri,
                "mimeType": "text/markdown",
                "text": md
            ]]
        }
        throw NSError(
            domain: "HarnessMCPServer",
            code: 404,
            userInfo: [NSLocalizedDescriptionKey: "未知资源 URI：\(uri)"]
        )
    }

    // MARK: - JSON-RPC Helpers

    private static func toolSuccess(_ text: String) -> [String: Any] {
        [
            "content": [["type": "text", "text": text]],
            "isError": false
        ]
    }

    private static func toolError(_ text: String) -> [String: Any] {
        [
            "content": [["type": "text", "text": text]],
            "isError": true
        ]
    }

    private func encodeJSONRPCResult(id: Any?, result: Any) -> Data? {
        var payload: [String: Any] = [
            "jsonrpc": "2.0",
            "result": result
        ]
        if let id { payload["id"] = id }
        return try? JSONSerialization.data(withJSONObject: payload, options: [])
    }

    private func encodeJSONRPCError(id: Any?, code: Int, message: String) -> Data? {
        var payload: [String: Any] = [
            "jsonrpc": "2.0",
            "error": [
                "code": code,
                "message": message
            ]
        ]
        if let id { payload["id"] = id } else { payload["id"] = NSNull() }
        return try? JSONSerialization.data(withJSONObject: payload, options: [])
    }

    // MARK: - Tool Schemas

    public static func makeToolDefinitions() -> [[String: Any]] {
        [
        [
            "name": "search_knowledge",
            "description": "在 HarnessNotes 本地知识库中执行混合检索（FTS5 关键词 + 本地语义向量），返回相关随记（含溯源 ID）与匹配的受保护笔记。",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "query": ["type": "string", "description": "检索关键词或语义问题"],
                    "limit": ["type": "integer", "description": "最大返回条数（1-30，默认 8）"]
                ],
                "required": ["query"]
            ]
        ],
        [
            "name": "list_anchors",
            "description": "列出 HarnessNotes 中的受保护笔记清单（含标题、ID、锁定状态与待审修改建议数）。",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "limit": ["type": "integer", "description": "最大返回条数（1-100，默认 40）"]
                ]
            ]
        ],
        [
            "name": "read_anchor",
            "description": "读取指定受保护笔记的完整 Markdown 正文（可传 id 或 title）。",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "id": ["type": "string", "description": "笔记 UUID"],
                    "title": ["type": "string", "description": "笔记标题（支持模糊匹配）"]
                ]
            ]
        ],
        [
            "name": "capture_raw_entry",
            "description": "向不可变随记流（raw/YYYY-MM.jsonl）安全追加一条新随记并自动建立本地语义索引。",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "content": ["type": "string", "description": "要记录的随记正文（Markdown 纯文本）"],
                    "tags": [
                        "type": "array",
                        "items": ["type": "string"],
                        "description": "可选标签列表（如 [\"架构\", \"灵感\"]）"
                    ]
                ],
                "required": ["content"]
            ]
        ],
        [
            "name": "propose_anchor_edit",
            "description": "向受保护笔记提交结构化行内修改建议（DiffHunk）。严禁直接覆写锁定原文，提交后用户在 HarnessNotes 中逐条审阅接受或拒绝。",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "anchor_id": ["type": "string", "description": "目标笔记 UUID（与 anchor_title 二选一）"],
                    "anchor_title": ["type": "string", "description": "目标笔记标题（与 anchor_id 二选一）"],
                    "original_quote": ["type": "string", "description": "可选：原文中要精准替换的片段；留空则作为文末追加建议"],
                    "proposed_text": ["type": "string", "description": "建议替换或追加的新正文"],
                    "rationale": ["type": "string", "description": "修改理由说明"]
                ],
                "required": ["proposed_text"]
            ]
        ],
        [
            "name": "list_recent_raw",
            "description": "按时间倒序读取最近 N 条不可变随记。",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "limit": ["type": "integer", "description": "返回条数（1-50，默认 15）"]
                ]
            ]
        ]
        ]
    }
}
