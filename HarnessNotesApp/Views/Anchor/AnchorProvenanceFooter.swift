import HarnessCore
import SwiftUI

// MARK: - 笔记底部「来路」（源随记 + [[ ]] 反向链接 + 提及这篇的随记）

struct AnchorProvenanceFooter: View {
    let provenance: AppState.AnchorProvenance
    let onOpenAnchor: (AnchorDocument) -> Void
    let onOpenEntry: (RawEntry) -> Void

    @State private var isExpanded: Bool = false

    private var summaryParts: [String] {
        var parts: [String] = []
        if provenance.sourceEntry != nil {
            parts.append("源自 1 条随记")
        }
        if !provenance.references.isEmpty {
            parts.append("\(provenance.references.count) 条参考随记")
        }
        if !provenance.backlinks.isEmpty {
            parts.append("\(provenance.backlinks.count) 篇反向链接")
        }
        if !provenance.mentioningEntries.isEmpty {
            parts.append("\(provenance.mentioningEntries.count) 条随记提及")
        }
        return parts
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeOut(duration: 0.16)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .frame(width: 12)
                    Text("来路")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text(summaryParts.joined(separator: " · "))
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                    Spacer()
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 7)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let source = provenance.sourceEntry {
                            provenanceSection(title: "从这条随记转来", icon: "arrow.turn.down.right") {
                                provenanceEntryRow(source, badge: "源随记")
                            }
                        }

                        if !provenance.references.isEmpty {
                            provenanceSection(title: "参考随记", icon: "doc.text") {
                                ForEach(provenance.references) { source in
                                    provenanceEntryRow(source.entry, badge: "来源 \(source.number)")
                                }
                            }
                        }

                        if !provenance.backlinks.isEmpty {
                            provenanceSection(title: "链到这篇的笔记", icon: "link") {
                                ForEach(provenance.backlinks) { item in
                                    Button {
                                        onOpenAnchor(item.anchor)
                                    } label: {
                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack(spacing: 6) {
                                                Image(systemName: "lock.doc")
                                                    .font(.system(size: 10.5))
                                                    .foregroundStyle(.secondary)
                                                Text(item.anchor.title)
                                                    .font(.system(size: 12, weight: .medium))
                                                    .foregroundStyle(.primary)
                                                    .lineLimit(1)
                                                Spacer()
                                                Text(item.anchor.updatedAt.formatted(.relative(presentation: .named)))
                                                    .font(.system(size: 10.5))
                                                    .foregroundStyle(.tertiary)
                                            }
                                            if !item.excerpt.isEmpty {
                                                Text(item.excerpt)
                                                    .font(.system(size: 11))
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                            }
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }

                        if !provenance.mentioningEntries.isEmpty {
                            provenanceSection(title: "提到这篇的随记", icon: "tray") {
                                ForEach(provenance.mentioningEntries) { entry in
                                    provenanceEntryRow(entry, badge: entry.source.displayName)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, 4)
                    .padding(.bottom, 12)
                }
                .frame(maxHeight: 200)
            }
        }
        .background(HarnessTheme.paperBackground)
    }

    @ViewBuilder
    private func provenanceSection<Content: View>(
        title: String,
        icon: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                Text(title)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            content()
        }
    }

    private func provenanceEntryRow(_ entry: RawEntry, badge: String) -> some View {
        let compact = entry.content
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return Button {
            onOpenEntry(entry)
        } label: {
            HStack(spacing: 8) {
                Text(String(compact.prefix(96)))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer()
                Text(badge)
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                Text(entry.createdAt.formatted(.relative(presentation: .named)))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
