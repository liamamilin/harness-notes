import Foundation

/// 管理个人认知宪法 (`policy/constitution.yaml`) 与纠偏历史 (`policy/steering_history.jsonl`)
public actor PolicyStore {
    private let layout: VaultLayout
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(layout: VaultLayout) throws {
        self.layout = layout
        try layout.ensureDirectoriesExist()

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        self.encoder = encoder

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.decoder = decoder
    }

    public func loadPolicy() throws -> UserPolicy {
        let url = layout.constitutionFileURL
        guard FileManager.default.fileExists(atPath: url.path) else {
            let defaultPolicy = UserPolicy()
            try savePolicy(defaultPolicy)
            return defaultPolicy
        }
        let yaml = try String(contentsOf: url, encoding: .utf8)
        return Self.parseYAML(yaml)
    }

    public func savePolicy(_ policy: UserPolicy) throws {
        try layout.ensureDirectoriesExist()
        let yaml = Self.serializeYAML(policy)
        try yaml.write(to: layout.constitutionFileURL, atomically: true, encoding: .utf8)
    }

    public func appendSteeringDiff(_ diff: SteeringDiff) throws {
        try layout.ensureDirectoriesExist()
        let data = try encoder.encode(diff)
        guard var line = String(data: data, encoding: .utf8) else { return }
        line.append("\n")
        let fileURL = layout.steeringHistoryFileURL
        let fm = FileManager.default
        if !fm.fileExists(atPath: fileURL.path) {
            fm.createFile(atPath: fileURL.path, contents: Data(line.utf8))
        } else {
            let handle = try FileHandle(forWritingTo: fileURL)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(line.utf8))
        }
    }

    public func loadSteeringHistory() throws -> [SteeringDiff] {
        let fileURL = layout.steeringHistoryFileURL
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return []
        }
        let text = try String(contentsOf: fileURL, encoding: .utf8)
        var result: [SteeringDiff] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, let data = line.data(using: .utf8) else { continue }
            if let diff = try? decoder.decode(SteeringDiff.self, from: data) {
                result.append(diff)
            }
        }
        return result.sorted { $0.createdAt > $1.createdAt }
    }

    // MARK: - 行内补全风格配置持久化（policy/completion_styles.json）

    public func loadCompletionSettings() throws -> CompletionSettings {
        let url = layout.completionSettingsFileURL
        guard FileManager.default.fileExists(atPath: url.path) else {
            let defaults = CompletionSettings.default
            try? saveCompletionSettings(defaults)
            return defaults
        }
        let data = try Data(contentsOf: url)
        var decoded = try decoder.decode(CompletionSettings.self, from: data)
        if decoded.styles.isEmpty {
            decoded.styles = CompletionStyleProfile.builtInPresets
        }
        return decoded
    }

    public func saveCompletionSettings(_ settings: CompletionSettings) throws {
        try layout.ensureDirectoriesExist()
        let prettyEncoder = JSONEncoder()
        prettyEncoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try prettyEncoder.encode(settings)
        try data.write(to: layout.completionSettingsFileURL, options: .atomic)
    }

    // MARK: - 轻量、透明的 YAML 序列化/解析（零第三方依赖）

    public static func serializeYAML(_ policy: UserPolicy) -> String {
        var lines: [String] = [
            "# HarnessNotes 个人认知宪法 (User Policy)",
            "# 指导所有后台 Gardening 与动态视图编译行为",
            "",
            "review_cadence: \(escapeScalar(policy.reviewCadence))",
            "",
            policy.clusteringRules.isEmpty ? "clustering_rules: []" : "clustering_rules:"
        ]
        for rule in policy.clusteringRules {
            lines.append("  - \(escapeScalar(rule))")
        }
        lines.append("")
        lines.append(policy.styleRules.isEmpty ? "style_rules: []" : "style_rules:")
        for rule in policy.styleRules {
            lines.append("  - \(escapeScalar(rule))")
        }
        lines.append("")
        return lines.joined(separator: "\n")
    }

    public static func parseYAML(_ yaml: String) -> UserPolicy {
        var clustering: [String]?
        var style: [String]?
        var cadence = "daily"
        var currentSection: String?

        for rawLine in yaml.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }

            if trimmed.hasPrefix("review_cadence:") {
                let value = trimmed.dropFirst("review_cadence:".count).trimmingCharacters(in: .whitespaces)
                cadence = unescapeScalar(value)
                currentSection = nil
            } else if trimmed == "clustering_rules:" {
                clustering = clustering ?? []
                currentSection = "clustering"
            } else if trimmed == "style_rules:" {
                style = style ?? []
                currentSection = "style"
            } else if trimmed == "clustering_rules: []" {
                clustering = []
                currentSection = nil
            } else if trimmed == "style_rules: []" {
                style = []
                currentSection = nil
            } else if trimmed.hasPrefix("- ") {
                let item = unescapeScalar(String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces))
                if currentSection == "clustering" {
                    clustering?.append(item)
                } else if currentSection == "style" {
                    style?.append(item)
                }
            }
        }

        return UserPolicy(
            clusteringRules: clustering ?? UserPolicy().clusteringRules,
            styleRules: style ?? UserPolicy().styleRules,
            reviewCadence: cadence
        )
    }

    private static func escapeScalar(_ value: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
    }

    private static func unescapeScalar(_ value: String) -> String {
        var s = value
        if s.hasPrefix("\""), s.hasSuffix("\""), s.count >= 2 {
            if let decoded = try? JSONDecoder().decode(String.self, from: Data(s.utf8)) { return decoded }
            s = String(s.dropFirst().dropLast())
            s = s.replacingOccurrences(of: "\\\"", with: "\"")
                .replacingOccurrences(of: "\\\\", with: "\\")
        } else if s.hasPrefix("'"), s.hasSuffix("'"), s.count >= 2 {
            s = String(s.dropFirst().dropLast())
        }
        return s
    }
}
