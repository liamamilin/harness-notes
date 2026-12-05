import Foundation

/// 不可变附件存储（raw/assets/YYYY-MM/）：图片、文件拖拽/粘贴后统一归档，返回 Vault 内相对路径。
public actor AssetStore {
    private let layout: VaultLayout

    public init(layout: VaultLayout) throws {
        self.layout = layout
        try layout.ensureDirectoriesExist()
    }

    /// 保存二进制图片或附件到 raw/assets/YYYY-MM/<uuid>.<ext>，返回相对路径（如 "raw/assets/2026-12/a1b2c3d4.png"）
    public func saveAsset(data: Data, fileExtension: String = "png") throws -> String {
        let ext = fileExtension
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            .lowercased()
        let safeExt = ext.isEmpty ? "png" : ext

        let calendar = Calendar(identifier: .gregorian)
        let comps = calendar.dateComponents([.year, .month], from: Date())
        let monthFolder = String(format: "%04d-%02d", comps.year ?? 2026, comps.month ?? 1)

        let dirURL = layout.rawAssetsDirectoryURL.appendingPathComponent(monthFolder, isDirectory: true)
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

        let filename = "\(UUID().uuidString.prefix(12).lowercased()).\(safeExt)"
        let fileURL = dirURL.appendingPathComponent(filename, isDirectory: false)
        try data.write(to: fileURL, options: .atomic)

        return "raw/assets/\(monthFolder)/\(filename)"
    }

    /// 将相对路径（或绝对路径）解析为磁盘文件 URL
    public nonisolated func resolveURL(for path: String) -> URL {
        if path.hasPrefix("/") {
            return URL(fileURLWithPath: path)
        }
        return layout.rootURL.appendingPathComponent(path)
    }
}
