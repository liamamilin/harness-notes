import Darwin
import Foundation

public enum MarkdownImportMode: String, CaseIterable, Sendable {
    case asRawEntries   // 导入为随记（写入不可变 raw/YYYY-MM.jsonl）
    case asAnchors      // 导入为受保护笔记（写入 anchors/*.md，并自动归入书签分组）
}

public struct MarkdownImportIssue: Sendable, Equatable {
    public let sourceFile: String
    public let reference: String
    public let reason: String

    public init(sourceFile: String, reference: String, reason: String) {
        self.sourceFile = sourceFile
        self.reference = reference
        self.reason = reason
    }
}

public struct MarkdownImportNoteResult: Sendable, Equatable {
    public let id: UUID
    public let title: String
    public let sourcePath: String

    public init(id: UUID, title: String, sourcePath: String) {
        self.id = id
        self.title = title
        self.sourcePath = sourcePath
    }
}

public struct MarkdownImportReport: Sendable {
    public let importedCount: Int
    public let skippedCount: Int
    public let createdFolderName: String?
    public let importedNotes: [MarkdownImportNoteResult]
    public let unresolvedReferences: [MarkdownImportIssue]

    public init(
        importedCount: Int,
        skippedCount: Int,
        createdFolderName: String?,
        importedNotes: [MarkdownImportNoteResult] = [],
        unresolvedReferences: [MarkdownImportIssue] = []
    ) {
        self.importedCount = importedCount
        self.skippedCount = skippedCount
        self.createdFolderName = createdFolderName
        self.importedNotes = importedNotes
        self.unresolvedReferences = unresolvedReferences
    }
}

/// 标准 Markdown 批量导入与导出器（无缝迁移 Obsidian / Notion 导出的本地 .md 文件夹）
public enum MarkdownTransfer {
    /// 递归扫描文件或文件夹，批量导入 .md / .markdown / .txt 文件
    public static func importURLs(
        _ urls: [URL],
        mode: MarkdownImportMode,
        ingestion: IngestionActor,
        anchorStore: AnchorStore,
        bookmarkStore: BookmarkStore,
        assetStore: AssetStore? = nil,
        embeddingProvider: (any EmbeddingProvider)? = nil,
        embeddingModelKey: String? = nil,
        commitPermit: EmbeddingCommitPermit? = nil,
        waitForEmbedding: Bool = false
    ) async throws -> MarkdownImportReport {
        let mdFiles = collectMarkdownFiles(from: urls)
        guard !mdFiles.isEmpty else {
            return MarkdownImportReport(importedCount: 0, skippedCount: 0, createdFolderName: nil)
        }

        let importRoots = normalizedRoots(from: urls)

        switch mode {
        case .asRawEntries:
            return try await importAsRawEntries(
                mdFiles: mdFiles,
                ingestion: ingestion,
                embeddingProvider: embeddingProvider,
                embeddingModelKey: embeddingModelKey,
                commitPermit: commitPermit,
                waitForEmbedding: waitForEmbedding
            )
        case .asAnchors:
            return try await importAsAnchors(
                mdFiles: mdFiles,
                urls: urls,
                importRoots: importRoots,
                anchorStore: anchorStore,
                bookmarkStore: bookmarkStore,
                assetStore: assetStore
            )
        }
    }

    public static func exportMarkdown(_ markdown: String, to destinationURL: URL) throws {
        try markdown.write(to: destinationURL, atomically: true, encoding: .utf8)
    }

    // MARK: - Raw import

    private static func importAsRawEntries(
        mdFiles: [URL],
        ingestion: IngestionActor,
        embeddingProvider: (any EmbeddingProvider)?,
        embeddingModelKey: String?,
        commitPermit: EmbeddingCommitPermit?,
        waitForEmbedding: Bool
    ) async throws -> MarkdownImportReport {
        var imported = 0
        var skipped = 0
        for fileURL in mdFiles {
            guard let rawText = try? String(contentsOf: fileURL, encoding: .utf8) else {
                skipped += 1
                continue
            }
            let cleaned = stripYAMLFrontmatter(rawText).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else {
                skipped += 1
                continue
            }
            let fallbackTitle = fileURL.deletingPathExtension().lastPathComponent
            let title = extractTitle(from: cleaned) ?? fallbackTitle
            let content = cleaned.hasPrefix("# ") ? cleaned : "# \(title)\n\n\(cleaned)"
            _ = try await ingestion.ingest(
                content: content,
                source: .fileImport,
                extraMetadata: ["importedFile": fileURL.lastPathComponent],
                embeddingProvider: embeddingProvider,
                embeddingModelKey: embeddingModelKey,
                commitPermit: commitPermit,
                waitForEmbedding: waitForEmbedding
            )
            imported += 1
        }
        return MarkdownImportReport(importedCount: imported, skippedCount: skipped, createdFolderName: nil)
    }

    // MARK: - Protected-note import with asset/link rewrite

    private static func importAsAnchors(
        mdFiles: [URL],
        urls: [URL],
        importRoots: [URL],
        anchorStore: AnchorStore,
        bookmarkStore: BookmarkStore,
        assetStore: AssetStore?
    ) async throws -> MarkdownImportReport {
        var createdFolder: BookmarkFolder? = nil
        if let firstURL = urls.first {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: firstURL.path, isDirectory: &isDir), isDir.boolValue {
                let (folder, _) = try await bookmarkStore.createFolder(name: firstURL.lastPathComponent)
                createdFolder = folder
            }
        }

        // Pass 1: 读入并预分配稳定 ID（按规范化源路径识别目标）
        struct PreparedNote {
            let plannedID: UUID
            let sourceURL: URL
            let normalizedPath: String
            let title: String
            let body: String
        }

        let existingAnchors = (try? await anchorStore.listAnchors()) ?? []
        var vaultTitles = existingAnchors.map(\.title)
        var prepared: [PreparedNote] = []
        var skipped = 0

        for fileURL in mdFiles {
            guard let rawText = try? String(contentsOf: fileURL, encoding: .utf8) else {
                skipped += 1
                continue
            }
            let cleaned = stripYAMLFrontmatter(rawText).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else {
                skipped += 1
                continue
            }
            let normalizedPath = normalizePath(fileURL)
            let fallbackTitle = fileURL.deletingPathExtension().lastPathComponent
            let title = extractTitle(from: cleaned) ?? fallbackTitle
            let body = cleaned.hasPrefix("# ") ? cleaned : "# \(title)\n\n\(cleaned)"
            prepared.append(
                PreparedNote(
                    plannedID: UUID(),
                    sourceURL: fileURL,
                    normalizedPath: normalizedPath,
                    title: title,
                    body: body
                )
            )
            vaultTitles.append(title)
        }

        let pathToID = Dictionary(uniqueKeysWithValues: prepared.map { ($0.normalizedPath, $0.plannedID) })
        let pathToTitle = Dictionary(uniqueKeysWithValues: prepared.map { ($0.normalizedPath, $0.title) })
        var unresolved: [MarkdownImportIssue] = []
        var importedNotes: [MarkdownImportNoteResult] = []

        for note in prepared {
            let rewritten = await rewriteAnchorsMarkdown(
                note.body,
                sourceFileURL: note.sourceURL,
                importRoots: importRoots,
                pathToID: pathToID,
                pathToTitle: pathToTitle,
                vaultTitles: vaultTitles,
                assetStore: assetStore,
                unresolved: &unresolved
            )
            let doc = try await anchorStore.createAnchor(
                title: note.title,
                markdown: rewritten,
                isLocked: true,
                id: note.plannedID
            )
            if let folder = createdFolder {
                _ = try await bookmarkStore.upsertEntry(
                    title: doc.title,
                    target: .anchor(doc.id),
                    folderID: folder.id
                )
            }
            importedNotes.append(
                MarkdownImportNoteResult(id: doc.id, title: doc.title, sourcePath: note.normalizedPath)
            )
        }

        return MarkdownImportReport(
            importedCount: importedNotes.count,
            skippedCount: skipped,
            createdFolderName: createdFolder?.name,
            importedNotes: importedNotes,
            unresolvedReferences: unresolved
        )
    }

    private static func rewriteAnchorsMarkdown(
        _ markdown: String,
        sourceFileURL: URL,
        importRoots: [URL],
        pathToID: [String: UUID],
        pathToTitle: [String: String],
        vaultTitles: [String],
        assetStore: AssetStore?,
        unresolved: inout [MarkdownImportIssue]
    ) async -> String {
        let sourceLabel = sourceFileURL.path
        let sourceDirectory = sourceFileURL.deletingLastPathComponent()
        var pieces = splitOutsideFencedCode(markdown)
        for index in pieces.indices where !pieces[index].isFence {
            pieces[index].text = await rewriteProseSegment(
                pieces[index].text,
                sourceLabel: sourceLabel,
                sourceDirectory: sourceDirectory,
                importRoots: importRoots,
                pathToID: pathToID,
                pathToTitle: pathToTitle,
                vaultTitles: vaultTitles,
                assetStore: assetStore,
                unresolved: &unresolved
            )
        }
        return pieces.map(\.text).joined()
    }

    private static func rewriteProseSegment(
        _ segment: String,
        sourceLabel: String,
        sourceDirectory: URL,
        importRoots: [URL],
        pathToID: [String: UUID],
        pathToTitle: [String: String],
        vaultTitles: [String],
        assetStore: AssetStore?,
        unresolved: inout [MarkdownImportIssue]
    ) async -> String {
        var output = segment

        // Images: ![alt](relative)
        let imagePattern = #"!\[([^\]]*)\]\(([^)\s]+)(?:\s+\"[^\"]*\")?\)"#
        if let regex = try? NSRegularExpression(pattern: imagePattern) {
            let ns = output as NSString
            let matches = regex.matches(in: output, range: NSRange(location: 0, length: ns.length)).reversed()
            for match in matches {
                guard match.numberOfRanges >= 3,
                      let altRange = Range(match.range(at: 1), in: output),
                      let pathRange = Range(match.range(at: 2), in: output) else { continue }
                let alt = String(output[altRange])
                let rawPath = String(output[pathRange])
                if isRemoteOrAbsoluteURL(rawPath) { continue }

                guard let resolved = resolveImportRelativeURL(rawPath, relativeTo: sourceDirectory, withinRoots: importRoots) else {
                    unresolved.append(
                        MarkdownImportIssue(
                            sourceFile: sourceLabel,
                            reference: rawPath,
                            reason: "图片路径越界或无法解析"
                        )
                    )
                    continue
                }
                guard FileManager.default.fileExists(atPath: resolved.path),
                      let data = try? Data(contentsOf: resolved) else {
                    unresolved.append(
                        MarkdownImportIssue(
                            sourceFile: sourceLabel,
                            reference: rawPath,
                            reason: "找不到图片文件"
                        )
                    )
                    continue
                }
                guard let assetStore else {
                    unresolved.append(
                        MarkdownImportIssue(
                            sourceFile: sourceLabel,
                            reference: rawPath,
                            reason: "附件存储不可用，未能归档图片"
                        )
                    )
                    continue
                }
                let ext = resolved.pathExtension.isEmpty ? "png" : resolved.pathExtension
                do {
                    let vaultPath = try await assetStore.saveAsset(data: data, fileExtension: ext)
                    let replacement = "![\(alt)](\(vaultPath))"
                    if let full = Range(match.range, in: output) {
                        output.replaceSubrange(full, with: replacement)
                    }
                } catch {
                    unresolved.append(
                        MarkdownImportIssue(
                            sourceFile: sourceLabel,
                            reference: rawPath,
                            reason: "归档图片失败：\(error.localizedDescription)"
                        )
                    )
                }
            }
        }

        // Markdown links to other notes: [text](relative.md) or [text](relative.md#anchor)
        let linkPattern = #"(?<!!)\[([^\]]+)\]\(([^)\s]+\.(?:md|markdown|txt)(?:#[^)\s]*)?)(?:\s+\"[^\"]*\")?\)"#
        if let regex = try? NSRegularExpression(pattern: linkPattern) {
            let ns = output as NSString
            let matches = regex.matches(in: output, range: NSRange(location: 0, length: ns.length)).reversed()
            for match in matches {
                guard match.numberOfRanges >= 3,
                      let textRange = Range(match.range(at: 1), in: output),
                      let pathRange = Range(match.range(at: 2), in: output) else { continue }
                let linkText = String(output[textRange])
                let rawPath = String(output[pathRange])
                if isRemoteOrAbsoluteURL(rawPath) { continue }

                let (pathOnly, fragment) = splitLinkPathAndFragment(rawPath)
                if let fragment, !fragment.isEmpty {
                    unresolved.append(
                        MarkdownImportIssue(
                            sourceFile: sourceLabel,
                            reference: rawPath,
                            reason: "含标题锚点 #\(fragment)，已保留原链接"
                        )
                    )
                    continue
                }

                guard let resolved = resolveImportRelativeURL(pathOnly, relativeTo: sourceDirectory, withinRoots: importRoots) else {
                    unresolved.append(
                        MarkdownImportIssue(
                            sourceFile: sourceLabel,
                            reference: rawPath,
                            reason: "笔记链接越界或无法解析，已保留原链接"
                        )
                    )
                    continue
                }
                let key = normalizePath(resolved)
                guard let targetID = pathToID[key] else {
                    unresolved.append(
                        MarkdownImportIssue(
                            sourceFile: sourceLabel,
                            reference: rawPath,
                            reason: "目标笔记不在本次导入批次中，已保留原链接"
                        )
                    )
                    continue
                }
                let targetTitle = pathToTitle[key] ?? linkText
                // 与 openWikiLink 一致：若标题在整个 Vault（含已有笔记）中歧义，必须用稳定 ID
                if WikiLinkParser.isTitleAmbiguous(targetTitle, among: vaultTitles) {
                    let replacement = WikiLinkParser.idLink(anchorID: targetID, display: linkText)
                    if let full = Range(match.range, in: output) {
                        output.replaceSubrange(full, with: replacement)
                    }
                } else {
                    // 标题唯一时仍优先写 ID，避免随后编辑已有笔记造成错跳
                    let replacement = WikiLinkParser.idLink(anchorID: targetID, display: linkText)
                    if let full = Range(match.range, in: output) {
                        output.replaceSubrange(full, with: replacement)
                    }
                }
            }
        }

        return output
    }

    private static func fenceMarker(in trimmedLine: String) -> (char: Character, count: Int)? {
        guard let first = trimmedLine.first, first == "`" || first == "~" else { return nil }
        var count = 0
        for ch in trimmedLine {
            if ch == first { count += 1 } else { break }
        }
        guard count >= 3 else { return nil }
        return (first, count)
    }

    /// 结束围栏：与起始同字符、长度 ≥ 起始，标记后仅允许水平空白（不含 info string）。
    private static func isClosingFence(_ trimmedLine: String, open: (char: Character, count: Int)) -> Bool {
        guard let marker = fenceMarker(in: trimmedLine),
              marker.char == open.char,
              marker.count >= open.count else { return false }
        let after = trimmedLine.dropFirst(marker.count)
        return after.allSatisfy { $0 == " " || $0 == "\t" }
    }

    /// 围栏代码块原样保留：结束符须与起始字符相同，长度不少于起始围栏，且标记后只有水平空白。
    public static func splitOutsideFencedCode(_ markdown: String) -> [(text: String, isFence: Bool)] {
        var result: [(text: String, isFence: Bool)] = []
        var current = ""
        var openFence: (char: Character, count: Int)?
        let lines = markdown.split(separator: "\n", omittingEmptySubsequences: false)
        for (index, line) in lines.enumerated() {
            let isLast = index == lines.count - 1
            let lineStr = String(line)
            let trimmed = lineStr.trimmingCharacters(in: .whitespaces)
            if openFence == nil, let marker = fenceMarker(in: trimmed) {
                if !current.isEmpty {
                    result.append((current, false))
                    current = ""
                }
                openFence = marker
                current = lineStr + (isLast ? "" : "\n")
            } else if let open = openFence, isClosingFence(trimmed, open: open) {
                current += lineStr + (isLast ? "" : "\n")
                result.append((current, true))
                current = ""
                openFence = nil
            } else {
                current += lineStr + (isLast ? "" : "\n")
            }
        }
        if !current.isEmpty {
            result.append((current, openFence != nil))
        }
        return result
    }

    private static func splitLinkPathAndFragment(_ raw: String) -> (path: String, fragment: String?) {
        if let hash = raw.firstIndex(of: "#") {
            let path = String(raw[..<hash])
            let fragment = String(raw[raw.index(after: hash)...])
            return (path, fragment)
        }
        return (raw, nil)
    }

    // MARK: - Path helpers

    /// 仅允许解析落在导入根目录内的相对路径（沿用 Vault 附件边界思路）。
    public static func resolveImportRelativeURL(
        _ path: String,
        relativeTo directory: URL,
        withinRoots: [URL]
    ) -> URL? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\0") else { return nil }
        if trimmed.hasPrefix("/") { return nil }
        if let scheme = URL(string: trimmed)?.scheme, !scheme.isEmpty { return nil }

        let rootPaths = withinRoots.map { normalizePath($0) }
        guard let resolvedDirectory = realpath(directory.path, nil) else { return nil }
        defer { free(resolvedDirectory) }
        let dirPath = String(cString: resolvedDirectory)
        let absolutePath = (dirPath as NSString).appendingPathComponent(trimmed)
        if let resolved = realpath(absolutePath, nil) {
            defer { free(resolved) }
            let candidate = URL(fileURLWithPath: String(cString: resolved)).standardizedFileURL
            guard isPath(candidate.path, withinRoots: rootPaths) else { return nil }
            return candidate
        }
        // File may be missing: still compute lexical path for boundary check + missing report
        let lexical = URL(fileURLWithPath: absolutePath).standardizedFileURL
        guard isPath(lexical.path, withinRoots: rootPaths) else { return nil }
        return lexical
    }

    public static func normalizePath(_ url: URL) -> String {
        if let resolved = realpath(url.path, nil) {
            defer { free(resolved) }
            return URL(fileURLWithPath: String(cString: resolved)).standardizedFileURL.path
        }
        return url.standardizedFileURL.path
    }

    private static func normalizedRoots(from urls: [URL]) -> [URL] {
        urls.map { url in
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                return URL(fileURLWithPath: normalizePath(url), isDirectory: true)
            }
            return URL(fileURLWithPath: normalizePath(url.deletingLastPathComponent()), isDirectory: true)
        }
    }

    private static func isPath(_ path: String, withinRoots: [String]) -> Bool {
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        return withinRoots.contains { root in
            let rootPath = URL(fileURLWithPath: root).standardizedFileURL.path
            return standardized == rootPath || standardized.hasPrefix(rootPath.hasSuffix("/") ? rootPath : rootPath + "/")
        }
    }

    private static func isRemoteOrAbsoluteURL(_ path: String) -> Bool {
        if path.hasPrefix("/") { return true }
        if let scheme = URL(string: path)?.scheme?.lowercased(),
           ["http", "https", "mailto", "file"].contains(scheme) {
            return true
        }
        return false
    }

    private static func uniquedTitle(_ base: String, path: URL, used: inout Set<String>) -> String {
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        let seed = trimmed.isEmpty ? path.deletingPathExtension().lastPathComponent : trimmed
        if used.insert(seed).inserted { return seed }
        let parent = path.deletingLastPathComponent().lastPathComponent
        let withParent = "\(seed)（\(parent)）"
        if used.insert(withParent).inserted { return withParent }
        var index = 2
        while true {
            let candidate = "\(seed)（\(parent)-\(index)）"
            if used.insert(candidate).inserted { return candidate }
            index += 1
        }
    }

    // MARK: - Helpers

    private static func collectMarkdownFiles(from urls: [URL]) -> [URL] {
        let fm = FileManager.default
        let validExts: Set<String> = ["md", "markdown", "txt"]
        var byPath: [String: URL] = [:]

        for url in urls {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            if !isDir.boolValue {
                if validExts.contains(url.pathExtension.lowercased()) {
                    byPath[normalizePath(url)] = url
                }
            } else if let enumerator = fm.enumerator(
                at: url,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) {
                for case let itemURL as URL in enumerator {
                    if validExts.contains(itemURL.pathExtension.lowercased()) {
                        byPath[normalizePath(itemURL)] = itemURL
                    }
                }
            }
        }
        // 文件夹 + 其中文件同时选中时按规范化源路径去重
        return byPath.keys.sorted().compactMap { byPath[$0] }
    }

    public static func stripYAMLFrontmatter(_ text: String) -> String {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        guard normalized.hasPrefix("---\n") else { return normalized }
        let afterOpen = normalized.index(normalized.startIndex, offsetBy: 4)
        if let closeRange = normalized.range(of: "\n---\n", range: afterOpen..<normalized.endIndex) {
            return String(normalized[closeRange.upperBound...])
        }
        return normalized
    }

    private static func extractTitle(from markdown: String) -> String? {
        for line in markdown.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if trimmed.hasPrefix("# ") {
                let t = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                return t.isEmpty ? nil : String(t.prefix(60))
            }
            return nil
        }
        return nil
    }
}
