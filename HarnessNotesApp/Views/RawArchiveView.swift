import HarnessCore
import SwiftUI

/// 独立的「随记」时间线归档标签页（不可变永久记录，支持点击详情阅读、一键转为可编辑受保护笔记、继续扩写与生成 AI 视图）
struct RawArchiveView: View {
    @Bindable var appState: AppState

    @State private var selectedEntry: RawEntry?
    @State private var localFilter: String = ""
    @State private var highlightedEntryID: UUID?
    @State private var highlightClearTask: Task<Void, Never>?

    private var displayedRows: [(entry: RawEntry, matchKind: SearchMatchKind?)] {
        var base: [(entry: RawEntry, matchKind: SearchMatchKind?)] = appState.isSearching
            ? appState.searchHits.map { ($0.entry, $0.matchKind) }
            : appState.entries.map { ($0, nil) }
        if !appState.isSearching,
           let pinned = appState.pinnedHistoricalRawEntry,
           !base.contains(where: { $0.entry.id == pinned.id }) {
            base.insert((pinned, nil), at: 0)
        }
        let q = localFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return base }
        return base.filter {
            $0.entry.content.localizedCaseInsensitiveContains(q)
                || $0.entry.source.displayName.localizedCaseInsensitiveContains(q)
        }
    }

    private var linkedAnchorByRawID: [UUID: AnchorDocument] {
        var map: [UUID: AnchorDocument] = [:]
        for doc in appState.anchors {
            if let rawID = doc.sourceRawEntryID {
                map[rawID] = doc
            }
        }
        return map
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .firstTextBaseline) {
                    Text(appState.isSearching ? "搜索结果（\(displayedRows.count)）" : "随记")
                        .font(.title2.weight(.semibold))
                    Text("按时间永久记录 · 点击条目可阅读或转为可编辑笔记")
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                    Spacer()
                    HStack(spacing: 5) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                        TextField("筛选随记…", text: $localFilter)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12))
                            .frame(width: 140)
                        if !localFilter.isEmpty {
                            Button {
                                localFilter = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.tertiary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.primary.opacity(0.05), in: Capsule())

                    if appState.isSearching {
                        Button("清除筛选") {
                            Task { await appState.performSearch("") }
                        }
                        .buttonStyle(.plain)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    } else if appState.entries.isEmpty {
                        Button("加载示例数据") {
                            Task { await appState.loadDemoVault() }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }

                if !appState.isSearching, let pinned = appState.pinnedHistoricalRawEntry,
                   !appState.entries.contains(where: { $0.id == pinned.id }) {
                    HStack(spacing: 8) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.accentColor)
                        Text("已定位早于最近 200 条的历史随记并临时置顶")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("收起定位") {
                            appState.pinnedHistoricalRawEntry = nil
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }

                if displayedRows.isEmpty {
                    Text(appState.isSearching ? "未找到匹配的随记。" : "还没有随记。在「写作」页写下想法后按 ⌘↩ 即可存入。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.top, 24)
                } else {
                    let anchorMap = linkedAnchorByRawID
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(displayedRows, id: \.entry.id) { row in
                            let linked = anchorMap[row.entry.id] ?? appState.linkedAnchor(forRawEntry: row.entry)
                            ArchiveRow(
                                entry: row.entry,
                                matchKind: row.matchKind,
                                linkedAnchor: linked,
                                isHighlighted: highlightedEntryID == row.entry.id,
                                resolveAssetURL: { appState.resolveAssetURL(for: $0) },
                                onOpenDetail: {
                                    selectedEntry = row.entry
                                },
                                onOpenLinkedAnchor: { doc in
                                    appState.openAnchorTab(doc)
                                },
                                onPromoteToAnchor: {
                                    Task { await appState.promoteRawEntryToAnchor(row.entry) }
                                },
                                onContinueWriting: {
                                    appState.continueWritingFromRawEntry(row.entry)
                                },
                                onCopy: {
                                    appState.copyMarkdownToPasteboard(row.entry.content)
                                },
                                onCompileIntent: { query in
                                    Task { await appState.compileIntentInNewTab(query: query) }
                                }
                            )
                            .id(row.entry.id)
                            Divider().opacity(0.22)
                        }
                    }
                }
            }
            .padding(.horizontal, 48)
            .padding(.vertical, 36)
            .frame(maxWidth: 780, alignment: .leading)
            .frame(maxWidth: .infinity)
            }
            .background(HarnessTheme.paperBackground)
            .onAppear {
                scrollToFocusedEntryIfNeeded(using: proxy)
            }
            .onChange(of: appState.focusedRawEntryNonce) { _, _ in
                scrollToFocusedEntryIfNeeded(using: proxy)
            }
        }
        .sheet(item: $selectedEntry) { entry in
            let linked = appState.linkedAnchor(forRawEntry: entry)
            RawEntryDetailSheet(
                entry: entry,
                linkedAnchor: linked,
                resolveAssetURL: { appState.resolveAssetURL(for: $0) },
                onOpenLinkedAnchor: { doc in
                    selectedEntry = nil
                    appState.openAnchorTab(doc)
                },
                onPromoteToAnchor: {
                    selectedEntry = nil
                    Task { await appState.promoteRawEntryToAnchor(entry) }
                },
                onContinueWriting: {
                    selectedEntry = nil
                    appState.continueWritingFromRawEntry(entry)
                },
                onCopy: {
                    appState.copyMarkdownToPasteboard(entry.content)
                },
                onCompileIntent: {
                    selectedEntry = nil
                    let prefix = String(entry.content.prefix(20))
                    Task { await appState.compileIntentInNewTab(query: "围绕「\(prefix)」梳理我的相关想法") }
                },
                onClose: {
                    selectedEntry = nil
                }
            )
        }
    }

    private func scrollToFocusedEntryIfNeeded(using proxy: ScrollViewProxy) {
        guard let targetID = appState.focusedRawEntryID else { return }
        localFilter = ""
        highlightedEntryID = targetID
        highlightClearTask?.cancel()
        // 两阶段滚动校准：
        // 1) 立即无动画初跳，促使 LazyVStack 实例化目标及相邻条目并计算真实行高
        // 2) 120ms 后按真实行高二次居中校准，避免远距离目标因估算行高偏差而滚偏
        DispatchQueue.main.async {
            proxy.scrollTo(targetID, anchor: .center)
        }
        highlightClearTask = Task {
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.22)) {
                proxy.scrollTo(targetID, anchor: .center)
            }
            try? await Task.sleep(for: .milliseconds(4000))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.35)) {
                if highlightedEntryID == targetID {
                    highlightedEntryID = nil
                }
            }
            if appState.focusedRawEntryID == targetID {
                appState.focusedRawEntryID = nil
            }
        }
    }
}

private struct ArchiveRow: View {
    let entry: RawEntry
    let matchKind: SearchMatchKind?
    let linkedAnchor: AnchorDocument?
    let isHighlighted: Bool
    let resolveAssetURL: (String) -> URL?
    let onOpenDetail: () -> Void
    let onOpenLinkedAnchor: (AnchorDocument) -> Void
    let onPromoteToAnchor: () -> Void
    let onContinueWriting: () -> Void
    let onCopy: () -> Void
    let onCompileIntent: (String) -> Void

    @State private var isHovering: Bool = false

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(Self.formatter.string(from: entry.createdAt))
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
                Text("·").foregroundStyle(.quaternary)
                Text(entry.source.displayName)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.tertiary)
                if let matchKind {
                    Text(matchKind.badgeLabel)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(HarnessTheme.subtleChip, in: Capsule())
                }
                Spacer()

                HStack(spacing: 10) {
                    if let linkedAnchor {
                        Button {
                            onOpenLinkedAnchor(linkedAnchor)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "lock.doc")
                                    .font(.system(size: 10))
                                Text("已关联笔记：\(linkedAnchor.title)")
                                    .lineLimit(1)
                                Image(systemName: "arrow.up.right")
                                    .font(.system(size: 9, weight: .semibold))
                            }
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.green)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.green.opacity(0.11), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .help("这条随记已升级为受保护笔记（标题随笔记实时同步），点击直接打开")
                    } else {
                        Button("转为笔记") {
                            onPromoteToAnchor()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                        .help("升级为可编辑的受保护笔记并立即打开（原随记永久保留）")
                    }

                    Button("继续写") {
                        onContinueWriting()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .help("在新写作页载入内容继续扩写")

                    Button("复制") {
                        onCopy()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)

                    Button("生成视图 →") {
                        let prefix = String(entry.content.prefix(20))
                        onCompileIntent("围绕「\(prefix)」梳理我的相关想法")
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                }
            }

            RenderedMarkdownBlocks(markdown: entry.content, resolveAssetURL: resolveAssetURL)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture {
                    onOpenDetail()
                }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            isHighlighted
                ? Color.accentColor.opacity(0.09)
                : (isHovering ? Color.primary.opacity(0.035) : Color.clear),
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(isHighlighted ? Color.accentColor.opacity(0.55) : Color.clear, lineWidth: 1.2)
        )
        .onHover { hovering in
            isHovering = hovering
        }
    }
}

private struct RawEntryDetailSheet: View {
    let entry: RawEntry
    let linkedAnchor: AnchorDocument?
    let resolveAssetURL: (String) -> URL?
    let onOpenLinkedAnchor: (AnchorDocument) -> Void
    let onPromoteToAnchor: () -> Void
    let onContinueWriting: () -> Void
    let onCopy: () -> Void
    let onCompileIntent: () -> Void
    let onClose: () -> Void

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("随记详情")
                        .font(.system(size: 14, weight: .semibold))
                    Text("\(Self.formatter.string(from: entry.createdAt)) · \(entry.source.displayName) · 永久只读记录")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
                Spacer()
                Button("复制") { onCopy() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Button("继续写") { onContinueWriting() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                if let linkedAnchor {
                    Button("打开关联笔记「\(linkedAnchor.title)」↗") {
                        onOpenLinkedAnchor(linkedAnchor)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                } else {
                    Button("转为可编辑笔记") { onPromoteToAnchor() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                }
                Button("关闭") { onClose() }
                    .buttonStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Divider()

            ScrollView {
                RenderedMarkdownBlocks(markdown: entry.content, resolveAssetURL: resolveAssetURL)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(24)
            }

            Divider()

            HStack {
                Text("提示：随记按时间永久留档不可直接覆写；点击「转为可编辑笔记」可在新标签页持续编辑并归入书签分组。")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                Spacer()
                Button("围绕此随记生成 AI 视图 →") { onCompileIntent() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color.accentColor)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
        }
        .frame(minWidth: 660, minHeight: 460)
        .background(HarnessTheme.paperBackground)
    }
}
