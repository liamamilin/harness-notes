import Foundation
import HarnessCore

/// HarnessNotes 本地 MCP Server（stdio JSON-RPC 2.0 入口）
/// 用法：
///   harness-mcp [--vault /path/to/HarnessVault] [--external-cache-index]
@main
struct HarnessMCPMain {
    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        var vaultPath = ProcessInfo.processInfo.environment["HARNESS_VAULT_PATH"]
        var useExternalCacheIndex = ProcessInfo.processInfo.environment["HARNESS_EXTERNAL_CACHE_INDEX"] == "1"

        var idx = 0
        while idx < args.count {
            switch args[idx] {
            case "--vault" where idx + 1 < args.count:
                vaultPath = args[idx + 1]
                idx += 2
            case "--external-cache-index":
                useExternalCacheIndex = true
                idx += 1
            default:
                idx += 1
            }
        }

        let vaultURL: URL
        if let custom = vaultPath?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            vaultURL = URL(fileURLWithPath: (custom as NSString).expandingTildeInPath, isDirectory: true)
        } else {
            vaultURL = VaultLayout.defaultVaultURL
        }

        let layout = VaultLayout(rootURL: vaultURL, useExternalCacheIndex: useExternalCacheIndex)
        let engine: MCPServerEngine
        do {
            engine = try MCPServerEngine(layout: layout)
            try await engine.warmIndex()
        } catch {
            FileHandle.standardError.write(Data("[harness-mcp] 启动失败：\(error.localizedDescription)\n".utf8))
            exit(1)
        }

        while let line = readLine(strippingNewline: true) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let requestData = trimmed.data(using: .utf8) else { continue }
            if let responseData = await engine.handleJSONRPCData(requestData) {
                FileHandle.standardOutput.write(responseData)
                FileHandle.standardOutput.write(Data("\n".utf8))
                fflush(stdout)
            }
        }
    }
}
