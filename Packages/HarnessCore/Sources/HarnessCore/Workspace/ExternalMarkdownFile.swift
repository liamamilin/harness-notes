import Foundation

public struct MarkdownWriteConflict: LocalizedError, Sendable {
    public init() {}
    public var errorDescription: String? { "磁盘上的文件已变更，草稿已保留。" }
}

/// 外部 `.md` 原位读写：始终直接读写用户给出的原路径，不复制进 Vault。
/// 失败时原样抛出 Foundation 错误（文件不存在、无权限、目录只读等），由调用方展示，绝不静默吞掉。
public enum ExternalMarkdownFile {
    /// 规范化为本地文件路径；非 file URL 返回 nil
    public static func canonicalFileURL(for url: URL) -> URL? {
        let standardized = url.standardizedFileURL
        return standardized.isFileURL ? standardized : nil
    }

    public static func read(at url: URL) throws -> String {
        try String(contentsOf: url, encoding: .utf8)
    }

    /// 原子写回原路径（先写同目录临时文件再替换），目录只读时会明确失败
    public static func write(_ content: String, to url: URL) throws {
        try content.write(to: url, atomically: true, encoding: .utf8)
    }

    /// Check the version the editor actually loaded while coordinating the replacement.
    public static func write(_ content: String, to url: URL, replacing expectedContent: String) throws {
        var coordinationError: NSError?
        var writeError: (any Error)?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { target in
            do {
                let current = try read(at: target)
                guard current.utf8.elementsEqual(expectedContent.utf8) else {
                    throw MarkdownWriteConflict()
                }
                if !current.utf8.elementsEqual(content.utf8) {
                    try write(content, to: target)
                }
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                writeError = MarkdownWriteConflict()
            } catch {
                writeError = error
            }
        }
        if let coordinationError { throw coordinationError }
        if let writeError { throw writeError }
    }
}
