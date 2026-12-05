import AppKit
import SwiftUI

/// 100% 离线原生 SwiftUI Mermaid 图表预览组件（支持 flowchart / graph 与 sequenceDiagram，自带源码切换与复制）
struct MermaidDiagramView: View {
    let source: String
    @State private var showRawSource = false

    private struct FlowEdge: Identifiable {
        let id = UUID()
        let from: String
        let label: String
        let to: String
    }

    private var isHorizontal: Bool {
        let first = source.components(separatedBy: .newlines).first?.lowercased() ?? ""
        return first.contains(" lr") || first.contains(" rl")
    }

    private var parsedEdges: [FlowEdge] {
        var labelsByID: [String: String] = [:]
        var edges: [FlowEdge] = []

        func cleanNode(_ raw: String) -> String {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            // 解析 id["Label"] / id[Label] / id(Label)
            if let open = trimmed.firstIndex(where: { $0 == "[" || $0 == "(" || $0 == "{" }),
               let close = trimmed.lastIndex(where: { $0 == "]" || $0 == ")" || $0 == "}" }),
               open < close {
                let id = String(trimmed[..<open]).trimmingCharacters(in: .whitespaces)
                var inner = String(trimmed[trimmed.index(after: open)..<close])
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\"'[](){} "))
                inner = inner.replacingOccurrences(of: "\\n", with: " ")
                if !id.isEmpty && !inner.isEmpty {
                    labelsByID[id] = inner
                    return inner
                }
            }
            return labelsByID[trimmed] ?? trimmed
        }

        let arrowTokens = ["-->", "->>", "->", "==>", "-.->"]
        for rawLine in source.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("%%") || line.lowercased().hasPrefix("graph ") ||
                line.lowercased().hasPrefix("flowchart ") || line.lowercased().hasPrefix("sequencediagram") ||
                line.lowercased().hasPrefix("subgraph ") || line.lowercased() == "end" {
                continue
            }

            // 支持 sequenceDiagram `A->>B: message`
            if let arrow = arrowTokens.first(where: { line.contains($0) }),
               let range = line.range(of: arrow) {
                let leftRaw = String(line[..<range.lowerBound])
                var rightRaw = String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                var edgeLabel = ""

                // 提取 `-->|label| B`
                if rightRaw.hasPrefix("|"), let secondBar = rightRaw.dropFirst().firstIndex(of: "|") {
                    edgeLabel = String(rightRaw[rightRaw.index(after: rightRaw.startIndex)..<secondBar])
                        .trimmingCharacters(in: .whitespaces)
                    rightRaw = String(rightRaw[rightRaw.index(after: secondBar)...]).trimmingCharacters(in: .whitespaces)
                } else if let colon = rightRaw.firstIndex(of: ":") {
                    edgeLabel = String(rightRaw[rightRaw.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                    rightRaw = String(rightRaw[..<colon]).trimmingCharacters(in: .whitespaces)
                }

                let from = cleanNode(leftRaw)
                let to = cleanNode(rightRaw)
                if !from.isEmpty && !to.isEmpty {
                    edges.append(FlowEdge(from: from, label: edgeLabel, to: to))
                }
            }
        }
        return edges
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label("Mermaid 图表", systemImage: "point.3.connected.trianglepath.dotted")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(showRawSource ? "可视化" : "源码") {
                    showRawSource.toggle()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)

                Button("复制") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(source, forType: .string)
                }
                .buttonStyle(.plain)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            }

            if showRawSource || parsedEdges.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(source)
                        .font(.system(size: 12, design: .monospaced))
                        .textSelection(.enabled)
                }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(parsedEdges) { edge in
                            if isHorizontal {
                                HStack(spacing: 8) {
                                    nodePill(edge.from)
                                    arrowConnector(label: edge.label, horizontal: true)
                                    nodePill(edge.to)
                                }
                            } else {
                                HStack(spacing: 8) {
                                    nodePill(edge.from)
                                    arrowConnector(label: edge.label, horizontal: true)
                                    nodePill(edge.to)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HarnessTheme.subtleChip, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(HarnessTheme.hairline, lineWidth: 0.8)
        )
        .padding(.vertical, 4)
    }

    private func nodePill(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12.5, weight: .medium))
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(HarnessTheme.elevatedSurface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(HarnessTheme.hairline, lineWidth: 1)
            )
    }

    private func arrowConnector(label: String, horizontal: Bool) -> some View {
        HStack(spacing: 4) {
            if !label.isEmpty {
                Text(label)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(Color.primary.opacity(0.05), in: Capsule())
            }
            Image(systemName: "arrow.right")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.tertiary)
        }
    }
}
