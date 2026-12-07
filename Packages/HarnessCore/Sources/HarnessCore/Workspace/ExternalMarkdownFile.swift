import Foundation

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
}
