import HarnessCore
import SwiftUI

/// 动态视图阅读纸张（纯净无噪声排版）
struct DynamicViewCanvas: View {
    @Bindable var appState: AppState
    let viewID: UUID

    private var viewIntent: ViewIntent? {
        appState.savedViews.first { $0.id == viewID }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let view = viewIntent {
                HStack(spacing: 12) {
                    Menu {
                        ForEach(LayoutHint.allCases, id: \.self) { hint in
                            Button(hint.displayName) {
                                Task { await appState.recompileActiveView(layoutHint: hint) }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(view.layoutHint.displayName)
                            Image(systemName: "chevron.down").font(.system(size: 8.5))
                        }
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    }
                    .menuStyle(.borderlessButton)

                    Text("·").foregroundStyle(.quaternary)
                    Text("\(view.citedRawIDs.count) 条来源")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.tertiary)

                    if appState.usedOfflineFallback {
                        Text("· 离线预览")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.orange)
                    }

                    Spacer()

                    Button("重新生成") {
                        Task { await appState.recompileActiveView() }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .disabled(appState.isCompilingView)

                    Button("存为笔记") {
                        Task { await appState.pinActiveViewAsAnchor() }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3.5)
                    .background(Color.primary.opacity(0.08), in: Capsule())
                    .disabled(view.generatedMarkdown.isEmpty || appState.isCompilingView)

                    Menu {
                        Button("复制 Markdown") {
                            appState.copyMarkdownToPasteboard(view.generatedMarkdown)
                        }
                        Button("导出为 .md 文件…") {
                            appState.exportMarkdownWithPanel(defaultTitle: view.query, markdown: view.generatedMarkdown)
                        }
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .menuStyle(.borderlessButton)
                    .disabled(view.generatedMarkdown.isEmpty)
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 8)
                .background(HarnessTheme.paperBackground)

                Rectangle().fill(HarnessTheme.hairline).frame(height: 1)

                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if view.generatedMarkdown.isEmpty && appState.isCompilingView {
                            HStack(spacing: 10) {
                                ProgressView().controlSize(.small)
                                Text("正在生成 AI 视图…")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.top, 40)
                        } else {
                            RenderedMarkdownBlocks(
                                markdown: view.generatedMarkdown,
                                resolveAssetURL: { appState.resolveAssetURL(for: $0) }
                            )
                        }
                    }
                    .padding(.horizontal, 48)
                    .padding(.vertical, 36)
                    .frame(maxWidth: 740, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
                .background(Color(nsColor: .textBackgroundColor))
            }
        }
    }
}

struct RenderedMarkdownBlocks: View {
    let markdown: String
    var resolveAssetURL: ((String) -> URL)? = nil

    private enum Block: Identifiable {
        case mermaid(id: Int, source: String)
        case code(id: Int, language: String, body: String)
        case line(id: Int, text: String)

        var id: Int {
            switch self {
            case .mermaid(let id, _): return id
            case .code(let id, _, _): return id
            case .line(let id, _): return id
            }
        }
    }

    private var blocks: [Block] {
        let lines = markdown.components(separatedBy: "\n")
        var result: [Block] = []
        var idx = 0
        var counter = 0

        while idx < lines.count {
            let trimmed = lines[idx].trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces).lowercased()
                var buf: [String] = []
                idx += 1
                while idx < lines.count && lines[idx].trimmingCharacters(in: .whitespaces) != "```" {
                    buf.append(lines[idx])
                    idx += 1
                }
                let content = buf.joined(separator: "\n")
                if lang == "mermaid" {
                    result.append(.mermaid(id: counter, source: content))
                } else {
                    result.append(.code(id: counter, language: lang, body: content))
                }
                counter += 1
            } else {
                result.append(.line(id: counter, text: lines[idx]))
                counter += 1
            }
            idx += 1
        }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(blocks) { block in
                switch block {
                case .mermaid(_, let source):
                    MermaidDiagramView(source: source)
                case .code(_, let lang, let body):
                    VStack(alignment: .leading, spacing: 4) {
                        if !lang.isEmpty {
                            Text(lang)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.tertiary)
                        }
                        ScrollView(.horizontal, showsIndicators: false) {
                            Text(body)
                                .font(.system(size: 13, design: .monospaced))
                                .textSelection(.enabled)
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(HarnessTheme.subtleChip, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(HarnessTheme.hairline, lineWidth: 0.8))
                case .line(_, let line):
                    renderLine(line)
                }
            }
        }
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func renderLine(_ line: String) -> some View {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            Spacer().frame(height: 5)
        } else if let imagePath = MarkdownImageHelper.extractImagePath(from: trimmed),
                  let url = resolveAssetURL?(imagePath) {
            InlineAssetImageView(url: url)
        } else if trimmed == "---" {
            Divider().opacity(0.3).padding(.vertical, 6)
        } else if trimmed.hasPrefix("# ") {
            inlineMarkdown(String(trimmed.dropFirst(2)))
                .font(.system(size: 24, weight: .bold))
                .padding(.top, 4)
        } else if trimmed.hasPrefix("## ") {
            inlineMarkdown(String(trimmed.dropFirst(3)))
                .font(.system(size: 19, weight: .semibold))
                .padding(.top, 10)
        } else if trimmed.hasPrefix("### ") {
            inlineMarkdown(String(trimmed.dropFirst(4)))
                .font(.system(size: 16.5, weight: .semibold))
                .padding(.top, 6)
        } else if trimmed.hasPrefix("> ") {
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color.primary.opacity(0.22))
                    .frame(width: 2.5)
                inlineMarkdown(String(trimmed.dropFirst(2)))
                    .font(.system(size: 14.5))
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)
        } else if trimmed.hasPrefix("|") {
            Text(trimmed)
                .font(.system(size: 13, design: .monospaced))
        } else {
            inlineMarkdown(line)
                .font(.system(size: 15.5))
                .lineSpacing(6)
        }
    }

    private func inlineMarkdown(_ text: String) -> Text {
        if let attributed = try? AttributedString(
            markdown: text,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            return Text(attributed)
        }
        return Text(text)
    }
}

enum MarkdownImageHelper {
    /// 识别 `![alt](path)` 语法并返回本地图片相对/绝对路径
    static func extractImagePath(from line: String) -> String? {
        guard line.hasPrefix("!["),
              let mid = line.range(of: "]("),
              line.hasSuffix(")") else {
            return nil
        }
        let path = String(line[mid.upperBound..<line.index(before: line.endIndex)])
            .trimmingCharacters(in: .whitespaces)
        return path.isEmpty ? nil : path
    }
}

struct InlineAssetImageView: View {
    let url: URL

    var body: some View {
        if let nsImage = NSImage(contentsOf: url) {
            Image(nsImage: nsImage)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: 560, maxHeight: 360, alignment: .leading)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(.primary.opacity(0.08), lineWidth: 0.8)
                )
                .padding(.vertical, 4)
        } else {
            Label("找不到图片附件：\(url.lastPathComponent)", systemImage: "photo.badge.exclamationmark")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
