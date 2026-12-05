import CryptoKit
import Foundation

/// 本地 Vault 目录管理器：维护透明可读的本地文件系统布局
/// ```
/// HarnessVault/
/// ├── raw/                  # [不可变] 原始输入流 YYYY-MM.jsonl + assets/
/// ├── anchors/              # [用户锁定] 锚点区 Markdown 文档
/// ├── compiled/             # [AI 编译] 可随时重编的视图与主题缓存
/// ├── policy/               # constitution.yaml + bookmarks.json + steering_history.jsonl
/// └── index.sqlite          # GRDB + FTS5 + 本地向量索引（同步友好模式下可独立存至本机 Caches）
/// ```
public struct VaultLayout: Sendable, Equatable {
    public let rootURL: URL
    /// 开启后将 index.sqlite 存于 ~/Library/Caches/HarnessNotes/<hash>/，避免 iCloud/Git/Syncthing 同步 SQLite 产生锁冲突
    public let useExternalCacheIndex: Bool

    public init(rootURL: URL, useExternalCacheIndex: Bool = false) {
        self.rootURL = rootURL
        self.useExternalCacheIndex = useExternalCacheIndex
    }

    public static var defaultVaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Documents", isDirectory: true)
            .appendingPathComponent("HarnessVault", isDirectory: true)
    }

    public var rawDirectoryURL: URL {
        rootURL.appendingPathComponent("raw", isDirectory: true)
    }

    public var rawAssetsDirectoryURL: URL {
        rawDirectoryURL.appendingPathComponent("assets", isDirectory: true)
    }

    public var anchorsDirectoryURL: URL {
        rootURL.appendingPathComponent("anchors", isDirectory: true)
    }

    public var compiledDirectoryURL: URL {
        rootURL.appendingPathComponent("compiled", isDirectory: true)
    }

    public var compiledTopicsDirectoryURL: URL {
        compiledDirectoryURL.appendingPathComponent("topics", isDirectory: true)
    }

    public var compiledInsightsDirectoryURL: URL {
        compiledDirectoryURL.appendingPathComponent("insights", isDirectory: true)
    }

    public var compiledViewsDirectoryURL: URL {
        compiledDirectoryURL.appendingPathComponent("views", isDirectory: true)
    }

    public var topicsIndexFileURL: URL {
        compiledTopicsDirectoryURL.appendingPathComponent("topics.json", isDirectory: false)
    }

    public var insightsFileURL: URL {
        compiledInsightsDirectoryURL.appendingPathComponent("insights.json", isDirectory: false)
    }

    public var gardeningRunsFileURL: URL {
        compiledDirectoryURL.appendingPathComponent("gardening_runs.json", isDirectory: false)
    }

    public var policyDirectoryURL: URL {
        rootURL.appendingPathComponent("policy", isDirectory: true)
    }

    public var constitutionFileURL: URL {
        policyDirectoryURL.appendingPathComponent("constitution.yaml", isDirectory: false)
    }

    public var steeringHistoryFileURL: URL {
        policyDirectoryURL.appendingPathComponent("steering_history.jsonl", isDirectory: false)
    }

    public var bookmarksFileURL: URL {
        policyDirectoryURL.appendingPathComponent("bookmarks.json", isDirectory: false)
    }

    public var completionSettingsFileURL: URL {
        policyDirectoryURL.appendingPathComponent("completion_styles.json", isDirectory: false)
    }

    public var anchorsManifestURL: URL {
        anchorsDirectoryURL.appendingPathComponent(".anchors.json", isDirectory: false)
    }

    public var anchorsHistoryDirectoryURL: URL {
        anchorsDirectoryURL.appendingPathComponent(".history", isDirectory: true)
    }

    public var proposalsFileURL: URL {
        compiledDirectoryURL.appendingPathComponent("proposals.json", isDirectory: false)
    }

    public var savedViewsFileURL: URL {
        compiledViewsDirectoryURL.appendingPathComponent("views.json", isDirectory: false)
    }

    public var draftsFileURL: URL {
        compiledDirectoryURL.appendingPathComponent("drafts.json", isDirectory: false)
    }

    public var chatSessionsFileURL: URL {
        compiledDirectoryURL.appendingPathComponent("chat_sessions.json", isDirectory: false)
    }

    public var workspaceTabsFileURL: URL {
        compiledDirectoryURL.appendingPathComponent("workspace_tabs.json", isDirectory: false)
    }

    public var databaseFileURL: URL {
        if useExternalCacheIndex {
            let digest = SHA256.hash(data: Data(rootURL.standardizedFileURL.path.utf8))
            let hex = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
            let cacheDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            return cacheDir
                .appendingPathComponent("HarnessNotes", isDirectory: true)
                .appendingPathComponent(hex, isDirectory: true)
                .appendingPathComponent("index.sqlite", isDirectory: false)
        }
        return rootURL.appendingPathComponent("index.sqlite", isDirectory: false)
    }

    public func ensureDirectoriesExist() throws {
        let fm = FileManager.default
        var directories = [
            rootURL,
            rawDirectoryURL,
            rawAssetsDirectoryURL,
            anchorsDirectoryURL,
            compiledDirectoryURL,
            compiledTopicsDirectoryURL,
            compiledInsightsDirectoryURL,
            compiledViewsDirectoryURL,
            policyDirectoryURL
        ]
        if useExternalCacheIndex {
            directories.append(databaseFileURL.deletingLastPathComponent())
        }
        for dir in directories {
            if !fm.fileExists(atPath: dir.path) {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            }
        }
    }
}
