import HarnessCore
import SwiftUI

/// ⌘K 召之即来、挥之即去的全局悬浮命令栏（支持 ↑ / ↓ 方向键导航与 ↩ 直达）
struct CommandPaletteView: View {
    @Bindable var appState: AppState
    @FocusState private var queryFocused: Bool
    @State private var selectedIndex: Int = 0

    private struct PaletteEntry: Identifiable {
        let id: String
        let section: String
        let icon: String
        let title: String
        let subtitle: String
        let trailing: String?
        let action: () -> Void
    }

    private var trimmedQuery: String {
        appState.commandPaletteQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var entries: [PaletteEntry] {
        var list: [PaletteEntry] = []

        let matchingAnchors = trimmedQuery.isEmpty
            ? Array(appState.anchors.prefix(4))
            : appState.anchors
                .filter { $0.title.localizedCaseInsensitiveContains(trimmedQuery) }
                .sorted { lhs, rhs in
                    let lPrefix = lhs.title.lowercased().hasPrefix(trimmedQuery.lowercased())
                    let rPrefix = rhs.title.lowercased().hasPrefix(trimmedQuery.lowercased())
                    if lPrefix != rPrefix { return lPrefix }
                    return lhs.updatedAt > rhs.updatedAt
                }

        // 有匹配的受保护笔记时置顶（盲打回车秒开笔记），无匹配时将「生成 AI 视图」置顶
        if !trimmedQuery.isEmpty, !matchingAnchors.isEmpty {
            for doc in matchingAnchors {
                let pending = appState.pendingHunkCount(forAnchor: doc.id)
                list.append(
                    PaletteEntry(
                        id: "anchor-\(doc.id.uuidString)",
                        section: "受保护笔记",
                        icon: "lock.doc",
                        title: doc.title,
                        subtitle: pending > 0 ? "\(pending) 处修改建议待审阅" : "受保护笔记",
                        trailing: pending > 0 ? "\(pending) 建议" : "↩"
                    ) {
                        dismiss()
                        appState.openAnchorTab(doc)
                    }
                )
            }
        }

        if !trimmedQuery.isEmpty {
            let q = trimmedQuery
            list.append(
                PaletteEntry(
                    id: "compile-\(q)",
                    section: "AI 视图",
                    icon: "sparkles",
                    title: "生成 AI 视图：「\(q)」",
                    subtitle: "基于历史随记与你的 AI 偏好，在新标签页生成",
                    trailing: matchingAnchors.isEmpty ? "↩" : nil
                ) {
                    dismiss()
                    Task { await appState.compileIntentInNewTab(query: q) }
                }
            )
        }

        if trimmedQuery.isEmpty {
            // 第一组固定是「最近写过」：按时间混排最近的受保护笔记与随记，不用先收藏
            enum RecentItem {
                case anchor(AnchorDocument)
                case entry(RawEntry)

                var timestamp: Date {
                    switch self {
                    case .anchor(let doc): return doc.updatedAt
                    case .entry(let entry): return entry.createdAt
                    }
                }
            }

            let mergedRecent: [RecentItem] = (
                appState.anchors.map { RecentItem.anchor($0) }
                + appState.entries.prefix(24).map { RecentItem.entry($0) }
            )
            .sorted { $0.timestamp > $1.timestamp }
            .prefix(6)
            .map { $0 }

            for item in mergedRecent {
                switch item {
                case .anchor(let doc):
                    let pending = appState.pendingHunkCount(forAnchor: doc.id)
                    let timeLabel = doc.updatedAt.formatted(.relative(presentation: .named))
                    list.append(
                        PaletteEntry(
                            id: "recent-anchor-\(doc.id.uuidString)",
                            section: "最近写过",
                            icon: "lock.doc",
                            title: doc.title,
                            subtitle: pending > 0 ? "\(timeLabel) · \(pending) 处修改建议待审阅" : "\(timeLabel) · 笔记",
                            trailing: pending > 0 ? "\(pending) 建议" : "笔记"
                        ) {
                            dismiss()
                            appState.openAnchorTab(doc)
                        }
                    )
                case .entry(let entry):
                    let firstLine = entry.content
                        .components(separatedBy: .newlines)
                        .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }?
                        .replacingOccurrences(of: "#", with: "")
                        .trimmingCharacters(in: .whitespaces) ?? String(entry.content.prefix(48))
                    let timeLabel = entry.createdAt.formatted(.relative(presentation: .named))
                    list.append(
                        PaletteEntry(
                            id: "recent-entry-\(entry.id.uuidString)",
                            section: "最近写过",
                            icon: "tray",
                            title: String(firstLine.prefix(60)),
                            subtitle: "\(timeLabel) · \(entry.source.displayName)",
                            trailing: "随记"
                        ) {
                            dismiss()
                            appState.openRawArchiveTab(focusingEntryID: entry.id, entry: entry)
                        }
                    )
                }
            }
        }

        let matchingViews = trimmedQuery.isEmpty
            ? Array(appState.savedViews.prefix(4))
            : appState.savedViews.filter { $0.query.localizedCaseInsensitiveContains(trimmedQuery) }
        for view in matchingViews {
            list.append(
                PaletteEntry(
                    id: "view-\(view.id.uuidString)",
                    section: "AI 视图",
                    icon: view.layoutHint.symbolName,
                    title: view.query,
                    subtitle: view.layoutHint.displayName,
                    trailing: nil
                ) {
                    dismiss()
                    appState.openDynamicViewTab(view)
                }
            )
        }

        if !appState.commandPaletteHits.isEmpty {
            for hit in appState.commandPaletteHits.prefix(5) {
                list.append(
                    PaletteEntry(
                        id: "raw-\(hit.id.uuidString)",
                        section: "随记搜索结果",
                        icon: hit.matchKind == .keyword ? "text.alignleft" : "sparkles.rectangle.stack",
                        title: String(hit.entry.content.prefix(64)),
                        subtitle: hit.entry.source.displayName,
                        trailing: hit.matchKind.badgeLabel
                    ) {
                        dismiss()
                        appState.openRawArchiveTab(focusingEntryID: hit.entry.id, entry: hit.entry)
                    }
                )
            }
        }

        if trimmedQuery.isEmpty {
            list.append(
                PaletteEntry(id: "cmd-new-write", section: "快捷指令", icon: "square.and.pencil", title: "新建写作页", subtitle: "⌘T", trailing: nil) {
                    dismiss()
                    appState.openNewStreamTab()
                }
            )
            list.append(
                PaletteEntry(id: "cmd-gardening", section: "快捷指令", icon: "sparkles", title: "打开 AI 整理", subtitle: "\(appState.topicClusters.count) 个自动主题 · \(appState.unreadInsightCount) 条思考提醒", trailing: nil) {
                    dismiss()
                    appState.openGardeningHubTab()
                }
            )
            list.append(
                PaletteEntry(id: "cmd-run-gardening", section: "快捷指令", icon: "wand.and.stars", title: "立即运行 AI 整理", subtitle: "自动归纳主题、发现思考提醒、提出笔记修改建议", trailing: nil) {
                    dismiss()
                    appState.openGardeningHubTab()
                    Task { await appState.runGardeningNow(trigger: "manual") }
                }
            )
            list.append(
                PaletteEntry(id: "cmd-bookmarks", section: "快捷指令", icon: "bookmark", title: "打开书签管理", subtitle: "管理书签分组与收藏的笔记", trailing: nil) {
                    dismiss()
                    appState.openBookmarksManagerTab()
                }
            )
            list.append(
                PaletteEntry(id: "cmd-raw", section: "快捷指令", icon: "tray.full", title: "查看全部随记", subtitle: "共 \(appState.entries.count) 条", trailing: nil) {
                    dismiss()
                    appState.openRawArchiveTab()
                }
            )
            list.append(
                PaletteEntry(id: "cmd-policy", section: "快捷指令", icon: "slider.horizontal.3", title: "编辑 AI 偏好", subtitle: "设置归类、表达风格与自动整理频率", trailing: nil) {
                    dismiss()
                    appState.openPolicyTab()
                }
            )
            if appState.entries.isEmpty {
                list.append(
                    PaletteEntry(id: "cmd-demo", section: "快捷指令", icon: "wand.and.stars", title: "加载示例数据", subtitle: "体验随记、AI 视图与笔记修改建议", trailing: nil) {
                        dismiss()
                        Task { await appState.loadDemoVault() }
                    }
                )
            }
        }

        return list
    }

    var body: some View {
        let items = entries
        let clampedIndex = items.isEmpty ? 0 : min(max(0, selectedIndex), items.count - 1)

        ZStack(alignment: .top) {
            Color.black.opacity(0.28)
                .ignoresSafeArea()
                .onTapGesture {
                    dismiss()
                }

            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)

                    TextField("搜索笔记与随记，或直接输入问题生成 AI 视图…", text: $appState.commandPaletteQuery)
                        .textFieldStyle(.plain)
                        .font(.system(size: 15))
                        .focused($queryFocused)
                        .onChange(of: appState.commandPaletteQuery) { _, newValue in
                            selectedIndex = 0
                            Task { await appState.updateCommandPaletteQuery(newValue) }
                        }
                        .onSubmit {
                            if !items.isEmpty {
                                items[clampedIndex].action()
                            }
                        }

                    if !trimmedQuery.isEmpty {
                        Button {
                            appState.commandPaletteQuery = ""
                            selectedIndex = 0
                            Task { await appState.updateCommandPaletteQuery("") }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                    }

                    Text("↑↓ · ↩")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 13)

                Divider().opacity(0.25)

                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                                if idx == 0 || items[idx - 1].section != item.section {
                                    Text(item.section)
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(.tertiary)
                                        .padding(.horizontal, 8)
                                        .padding(.top, idx == 0 ? 2 : 8)
                                        .padding(.bottom, 2)
                                }

                                let isSelected = idx == clampedIndex
                                Button(action: item.action) {
                                    HStack(spacing: 10) {
                                        Image(systemName: item.icon)
                                            .font(.system(size: 12.5))
                                            .foregroundStyle(isSelected ? .primary : .secondary)
                                            .frame(width: 20)

                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(item.title)
                                                .font(.system(size: 13, weight: isSelected ? .medium : .regular))
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            Text(item.subtitle)
                                                .font(.system(size: 11))
                                                .foregroundStyle(.tertiary)
                                                .lineLimit(1)
                                        }

                                        Spacer()

                                        if let trailing = item.trailing {
                                            Text(trailing)
                                                .font(.system(size: 11))
                                                .foregroundStyle(.secondary)
                                                .padding(.horizontal, 7)
                                                .padding(.vertical, 2)
                                                .background(Color.primary.opacity(0.06), in: Capsule())
                                        }
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 8)
                                    .contentShape(Rectangle())
                                    .background(
                                        isSelected ? Color.primary.opacity(0.11) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    )
                                }
                                .buttonStyle(.plain)
                                .id(item.id)
                                .onHover { hovered in
                                    if hovered { selectedIndex = idx }
                                }
                            }
                        }
                        .padding(10)
                    }
                    .frame(maxHeight: 370)
                    .onChange(of: selectedIndex) { _, newIdx in
                        if items.indices.contains(newIdx) {
                            withAnimation(.easeOut(duration: 0.1)) {
                                proxy.scrollTo(items[newIdx].id, anchor: .center)
                            }
                        }
                    }
                }
            }
            .frame(width: 580)
            .background(.ultraThickMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(.primary.opacity(0.14), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.28), radius: 24, y: 12)
            .padding(.top, 74)
        }
        .onKeyPress(.upArrow) {
            if !items.isEmpty {
                selectedIndex = (clampedIndex - 1 + items.count) % items.count
            }
            return .handled
        }
        .onKeyPress(.downArrow) {
            if !items.isEmpty {
                selectedIndex = (clampedIndex + 1) % items.count
            }
            return .handled
        }
        .onAppear {
            selectedIndex = 0
        }
        .defaultFocus($queryFocused, true, priority: .userInitiated)
        .task {
            await Task.yield()
            guard !Task.isCancelled else { return }
            queryFocused = true
        }
        .onDisappear { appState.restoreFocusAfterCommandPalette() }
        .onExitCommand {
            dismiss()
        }
    }

    private func dismiss() {
        appState.showCommandPalette = false
    }
}
