import Foundation

public enum MarkdownImportMode: String, CaseIterable, Sendable {
    case asRawEntries   // 导入为随记（写入不可变 raw/YYYY-MM.jsonl）
    case asAnchors      // 导入为受保护笔记（写入 anchors/*.md，并自动归入书签分组）
}

public struct MarkdownImportReport: Sendable {
    public let importedCount: Int
    public let skippedCount: Int
    public let createdFolderName: String?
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
        embeddingProvider: (any EmbeddingProvider)? = nil,
        embeddingModelKey: String? = nil
    ) async throws -> MarkdownImportReport {
        let mdFiles = collectMarkdownFiles(from: urls)
        guard !mdFiles.isEmpty else {
            return MarkdownImportReport(importedCount: 0, skippedCount: 0, createdFolderName: nil)
        }

        var imported = 0
        var skipped = 0
        var createdFolder: BookmarkFolder? = nil

        if mode == .asAnchors, let firstURL = urls.first {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: firstURL.path, isDirectory: &isDir), isDir.boolValue {
                let (folder, _) = try await bookmarkStore.createFolder(name: firstURL.lastPathComponent)
                createdFolder = folder
            }
        }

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

            switch mode {
            case .asRawEntries:
                let content = cleaned.hasPrefix("# ") ? cleaned : "# \(title)\n\n\(cleaned)"
                _ = try await ingestion.ingest(
                    content: content,
                    source: .fileImport,
                    extraMetadata: ["importedFile": fileURL.lastPathComponent],
                    embeddingProvider: embeddingProvider,
                    embeddingModelKey: embeddingModelKey
                )
                imported += 1

            case .asAnchors:
                let markdown = cleaned.hasPrefix("# ") ? cleaned : "# \(title)\n\n\(cleaned)"
                let doc = try await anchorStore.createAnchor(title: title, markdown: markdown, isLocked: true)
                if let folder = createdFolder {
                    _ = try await bookmarkStore.upsertEntry(
                        title: doc.title,
                        target: .anchor(doc.id),
                        folderID: folder.id
                    )
                }
                imported += 1
            }
        }

        return MarkdownImportReport(
            importedCount: imported,
            skippedCount: skipped,
            createdFolderName: createdFolder?.name
        )
    }

    public static func exportMarkdown(_ markdown: String, to destinationURL: URL) throws {
        try markdown.write(to: destinationURL, atomically: true, encoding: .utf8)
    }

    // MARK: - Helpers

    private static func collectMarkdownFiles(from urls: [URL]) -> [URL] {
        let fm = FileManager.default
        let validExts: Set<String> = ["md", "markdown", "txt"]
        var results: [URL] = []

        for url in urls {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            if !isDir.boolValue {
                if validExts.contains(url.pathExtension.lowercased()) {
                    results.append(url)
                }
            } else if let enumerator = fm.enumerator(
                at: url,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) {
                for case let itemURL as URL in enumerator {
                    if validExts.contains(itemURL.pathExtension.lowercased()) {
                        results.append(itemURL)
                    }
                }
            }
        }
        return results.sorted { $0.lastPathComponent < $1.lastPathComponent }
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
