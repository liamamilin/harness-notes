import HarnessCore
import SwiftUI

/// 安静、克制的右侧 AI 交互侧边栏：
/// - 支持结构化 Markdown 渲染（标题 / 列表 / 引用 / 代码块）
/// - 支持可点击 `[#N]` 溯源气泡，点击直接弹窗查看原始流原话与时间
/// - 实时感知左侧写作草稿与 `@` 引用标签页
struct AISidePanelView: View {
    @Bindable var appState: AppState
    @State private var quickRuleDraft: String = ""

    var body: some View {
        VStack(spacing: 0) {
            minimalHeader
            Rectangle().fill(HarnessTheme.hairline).frame(height: 1)

            switch appState.sidePanelSection {
            case .chat:
                chatBody
            case .citations:
                citationsBody
            case .policy:
                policyBody
            }
        }
        .background(HarnessTheme.sidePanelBackground)
    }

    // MARK: - 极简无噪声顶栏（含 + 新对话 与 历史对话切换）

    private var minimalHeader: some View {
        HStack(spacing: 4) {
            ForEach(SidePanelSection.allCases) { sec in
                let active = appState.sidePanelSection == sec
                Button {
                    appState.sidePanelSection = sec
                } label: {
                    Text(sec.title)
                        .font(.system(size: 12, weight: active ? .semibold : .regular))
                        .foregroundStyle(active ? .primary : .secondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            active ? Color.primary.opacity(0.08) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
            }

            Spacer()

            // 新对话
            Button {
                appState.startNewChatSession()
            } label: {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .help("发起新对话")

            // 历史对话菜单
            Menu {
                if appState.chatSessions.isEmpty {
                    Text("暂无历史对话")
                } else {
                    Section("最近对话") {
                        ForEach(appState.chatSessions.prefix(15)) { session in
                            Button {
                                appState.selectChatSession(session.id)
                            } label: {
                                if session.id == appState.activeChatSessionID {
                                    Label("\(session.title)（\(session.messages.count)）", systemImage: "checkmark")
                                } else {
                                    Text("\(session.title)（\(session.messages.count)）")
                                }
                            }
                        }
                    }
                }
                if !appState.sidePanelMessages.isEmpty {
                    Divider()
                    Button("清空当前对话", role: .destructive) {
                        appState.clearCurrentChatSession()
                    }
                }
            } label: {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("查看或切换历史对话")

            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    appState.showAISidePanel = false
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    // MARK: - 1. 对话与纠偏区

    private var chatBody: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    if appState.sidePanelMessages.isEmpty {
                        calmEmptyState
                    } else {
                        VStack(alignment: .leading, spacing: 14) {
                            ForEach(appState.sidePanelMessages) { msg in
                                messageRow(msg)
                                    .id(msg.id)
                            }
                            if appState.isSidePanelBusy {
                                HStack(spacing: 8) {
                                    ProgressView().controlSize(.small)
                                    Text("思考中…")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.top, 4)
                            }
                        }
                        .padding(14)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onChange(of: appState.sidePanelMessages.count) { _, _ in
                    if let last = appState.sidePanelMessages.last {
                        withAnimation(.easeOut(duration: 0.16)) {
                            proxy.scrollTo(last.id, anchor: .bottom)
                        }
                    }
                }
                .onChange(of: appState.sidePanelMessages.last?.text.utf16.count ?? 0) { _, _ in
                    guard appState.isSidePanelBusy, let last = appState.sidePanelMessages.last else { return }
                    proxy.scrollTo(last.id, anchor: .bottom)
                }
            }

            // Chrome「问问 Gemini」风格一体化底部输入卡片（显式共享胶囊 + @ 跨文档提及浮窗 + + 附件 + 模式切换）
            VStack(alignment: .leading, spacing: 6) {
                // 输入 `@` 时自动浮现跨文档提及候选面板
                if let mentionQuery = activeAtMentionQuery {
                    let candidates = appState.mentionCandidates(matching: mentionQuery)
                    if !candidates.isEmpty {
                        mentionPickerCard(candidates: candidates)
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    // 1. 显式「正在共享当前页」胶囊 + 已添加的 @ 提及胶囊
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            if appState.aiAgentMode == .auto && appState.shareActiveTabContext {
                                HStack(spacing: 5) {
                                    Image(systemName: "sparkles")
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .foregroundStyle(Color.accentColor)
                                    Text("正在共享「\(appState.activeTabDisplayTitle)」")
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(.primary.opacity(0.85))
                                        .lineLimit(1)
                                    Button {
                                        appState.shareActiveTabContext = false
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.system(size: 8.5, weight: .semibold))
                                            .foregroundStyle(.tertiary)
                                    }
                                    .buttonStyle(.plain)
                                    .help("暂停共享当前页上下文")
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.accentColor.opacity(0.11), in: Capsule())
                                .overlay(Capsule().strokeBorder(Color.accentColor.opacity(0.22), lineWidth: 0.7))
                            } else if appState.aiAgentMode == .auto {
                                Button {
                                    appState.shareActiveTabContext = true
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "plus")
                                            .font(.system(size: 9))
                                        Text("共享「\(appState.activeTabDisplayTitle)」")
                                            .font(.system(size: 11))
                                            .lineLimit(1)
                                    }
                                    .foregroundStyle(.tertiary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(Color.primary.opacity(0.045), in: Capsule())
                                }
                                .buttonStyle(.plain)
                                .help("重新共享当前标签页上下文")
                            }

                            ForEach(appState.attachedMentions) { mention in
                                HStack(spacing: 4) {
                                    Image(systemName: mention.iconName)
                                        .font(.system(size: 9.5))
                                        .foregroundStyle(.secondary)
                                    Text("@\(mention.displayTitle)")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.primary.opacity(0.85))
                                        .lineLimit(1)
                                    Button {
                                        appState.removeMention(mention)
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.system(size: 8, weight: .semibold))
                                            .foregroundStyle(.tertiary)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 7.5)
                                .padding(.vertical, 4)
                                .background(Color.primary.opacity(0.07), in: Capsule())
                            }
                        }
                    }

                    // 2. 多行输入框（支持输入 @ 添加笔记/标签/分组）
                    TextField(contextualPlaceholder, text: $appState.sidePanelInput, axis: .vertical)
                        .textFieldStyle(.plain)
                        .lineLimit(2...5)
                        .font(.system(size: 14))
                        .frame(minHeight: 44, alignment: .topLeading)
                        .onSubmit {
                            appState.submitSidePanelMessage()
                        }

                    // 3. 底部功能栏：左侧 `+` 快速附加，右侧 `自动/仅对话` 模式切换 + 发送
                    HStack(spacing: 8) {
                        Menu {
                            let openTabs = appState.tabs.filter {
                                appState.aiAgentMode == .chatOnly || $0.id != appState.activeTabID
                            }
                            if !openTabs.isEmpty {
                                Section("已打开标签页") {
                                    ForEach(openTabs) { tab in
                                        Button {
                                            appState.addMention(.openTab(id: tab.id, title: tab.title))
                                        } label: {
                                            Label(tab.title, systemImage: tab.icon)
                                        }
                                    }
                                }
                            }
                            if !appState.anchors.isEmpty {
                                Section("受保护笔记") {
                                    ForEach(appState.anchors.prefix(12)) { doc in
                                        Button {
                                            appState.addMention(.anchor(id: doc.id, title: doc.title))
                                        } label: {
                                            Label(doc.title, systemImage: "lock.doc")
                                        }
                                    }
                                }
                            }
                            if !appState.bookmarkFolders.isEmpty {
                                Section("整个书签分组") {
                                    ForEach(appState.flattenedBookmarkFolders()) { item in
                                        Button {
                                            appState.addMention(.bookmarkFolder(id: item.folder.id, name: item.pathLabel))
                                        } label: {
                                            Label(item.indentedLabel, systemImage: "folder")
                                        }
                                    }
                                }
                            }
                            if !appState.entries.isEmpty {
                                Section("最近随记") {
                                    ForEach(appState.entries.prefix(6)) { entry in
                                        let label = String(entry.content.replacingOccurrences(of: "\n", with: " ").prefix(26))
                                        Button {
                                            appState.addMention(.rawEntry(id: entry.id, title: label))
                                        } label: {
                                            Label(label, systemImage: "tray")
                                        }
                                    }
                                }
                            }
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.secondary)
                                .frame(width: 24, height: 24)
                                .background(Color.primary.opacity(0.05), in: Circle())
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .help("添加其他标签页、受保护笔记或书签分组作为参考")

                        Spacer()

                        // 模式切换（自动 / 仅对话）
                        Menu {
                            ForEach(AIAgentMode.allCases) { mode in
                                Button {
                                    appState.aiAgentMode = mode
                                } label: {
                                    if appState.aiAgentMode == mode {
                                        Label(mode.title, systemImage: "checkmark")
                                    } else {
                                        Text(mode.title)
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Text(appState.aiAgentMode.title)
                                    .font(.system(size: 11, weight: .medium))
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 8.5, weight: .semibold))
                            }
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3.5)
                            .background(Color.primary.opacity(0.05), in: Capsule())
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .disabled(appState.isSidePanelBusy)
                        .accessibilityLabel("发送范围：\(appState.aiAgentMode.title)")

                        if appState.isSidePanelBusy {
                            Button {
                                appState.stopSidePanelGeneration()
                            } label: {
                                Image(systemName: "stop.circle.fill")
                                    .font(.system(size: 20))
                                    .foregroundStyle(.red.opacity(0.85))
                            }
                            .buttonStyle(.plain)
                            .help("停止生成")
                        } else {
                            Button {
                                appState.submitSidePanelMessage()
                            } label: {
                                Image(systemName: "arrow.up.circle.fill")
                                    .font(.system(size: 20))
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(
                                appState.sidePanelInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                    ? Color.primary.opacity(0.2)
                                    : Color.primary.opacity(0.88)
                            )
                            .disabled(appState.sidePanelInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            .help("发送 (↩)")
                        }
                    }

                    let destination = "发送到 \(sendDestination)"
                    let scope = appState.aiAgentMode == .auto ? "工作区、随记与工具" : "对话与手动引用"
                    Text("\(destination) · \(scope)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help("\(destination) · \(appState.aiAgentMode.subtitle)")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(HarnessTheme.elevatedSurface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(HarnessTheme.hairline, lineWidth: 1)
                )
            }
            .padding(12)
            .animation(.easeOut(duration: 0.14), value: activeAtMentionQuery != nil)
        }
    }

    /// 检测输入框末尾是否正在键入 `@关键词`
    private var activeAtMentionQuery: String? {
        let input = appState.sidePanelInput
        guard let atIdx = input.lastIndex(of: "@") else { return nil }
        let after = String(input[input.index(after: atIdx)...])
        if after.contains(" ") || after.contains("\n") || after.count > 20 { return nil }
        if atIdx > input.startIndex {
            let prev = input[input.index(before: atIdx)]
            if prev != " " && prev != "\n" && prev != "\t" { return nil }
        }
        return after
    }

    private func acceptMention(_ target: AIMentionTarget) {
        if let atIdx = appState.sidePanelInput.lastIndex(of: "@") {
            appState.sidePanelInput = String(appState.sidePanelInput[..<atIdx])
        }
        appState.addMention(target)
    }

    private func mentionPickerCard(candidates: [AIMentionTarget]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("添加到本次上下文")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.tertiary)
                Spacer()
                Text("支持跨文档对比")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.quaternary)
            }
            .padding(.horizontal, 10)
            .padding(.top, 7)
            .padding(.bottom, 4)

            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(candidates) { item in
                        Button {
                            acceptMention(item)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: item.iconName)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 16)
                                Text(item.displayTitle)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Spacer()
                                Text(item.kindLabel)
                                    .font(.system(size: 10))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5.5)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 4)
                .padding(.bottom, 6)
            }
            .frame(maxHeight: 190)
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(HarnessTheme.hairline, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.14), radius: 12, y: 4)
    }

    private var calmEmptyState: some View {
        VStack(alignment: .leading, spacing: 14) {
            Spacer().frame(height: 32)

            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                Text("我们应该重点关注什么？")
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundStyle(.primary.opacity(0.9))
            }

            Text("输入 @ 可同时拉入多篇笔记或书签分组对比；在「自动」模式下我可直接帮你打开文档、归档随记或发起受保护修改建议。")
                .font(.system(size: 12))
                .lineSpacing(4)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 6) {
                ForEach(appState.dynamicContextualSuggestions, id: \.self) { prompt in
                    Button {
                        appState.sidePanelInput = prompt
                        appState.submitSidePanelMessage()
                    } label: {
                        HStack(spacing: 6) {
                            Text(prompt)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.leading)
                            Spacer()
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8.5)
                        .background(HarnessTheme.subtleChip, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.top, 4)
        }
        .padding(.horizontal, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var contextualPlaceholder: String {
        switch appState.aiAgentMode {
        case .chatOnly:
            return "输入问题，或用 @ 手动引用笔记…"
        case .auto:
            switch appState.activeTab?.kind {
            case .anchor: return "提出修改建议，或输入 @ 添加参考笔记…"
            case .dynamicView: return "调整左侧视图，或输入 @ 添加上下文…"
            default: return "输入 @ 添加笔记/分组，或直接吩咐 AI…"
            }
        }
    }

    private var sendDestination: String {
        let config = appState.routerConfig
        let route = config.reasoningRoute
        let endpoint = URLComponents(string: config.baseURL(for: route.provider))
        var destination = endpoint?.host ?? route.provider.displayName
        if let port = endpoint?.port { destination += ":\(port)" }
        return "\(destination) · \(route.model)"
    }

    private func messageRow(_ msg: AISidePanelMessage) -> some View {
        VStack(alignment: msg.sender == .user ? .trailing : .leading, spacing: 7) {
            // Harness 工具执行轨迹卡片（透明展示每一步实际操作）
            if msg.sender == .assistant, !msg.toolTraces.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(msg.toolTraces) { trace in
                        HStack(spacing: 6) {
                            Image(systemName: trace.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(trace.ok ? .green : .orange)
                            Text(trace.summary)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.primary.opacity(0.85))
                                .lineLimit(2)
                            Spacer(minLength: 0)
                            if let proposalID = trace.proposalID, appState.pendingProposal(proposalID) != nil {
                                Button("查看修改建议") {
                                    appState.openSuggestionReview(proposalID)
                                }
                                .font(.system(size: 11))
                                .foregroundStyle(Color.accentColor)
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5.5)
                        .background(
                            (trace.ok ? Color.green : Color.orange).opacity(0.08),
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder((trace.ok ? Color.green : Color.orange).opacity(0.22), lineWidth: 0.8)
                        )
                    }
                }
                .padding(.horizontal, 2)
            }

            if !msg.text.isEmpty {
                if msg.sender == .user {
                    Text(msg.text)
                        .font(.system(size: 13))
                        .lineSpacing(4)
                        .textSelection(.enabled)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 8)
                        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .frame(maxWidth: .infinity, alignment: .trailing)
                } else {
                    CompactMarkdownView(markdown: msg.text)
                        .padding(.horizontal, 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            // 可点击 [#N] 溯源气泡（点击即浮出原始流原话）
            if msg.sender == .assistant, !msg.citedEntries.isEmpty, !msg.text.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(Array(msg.citedEntries.enumerated()), id: \.element.id) { idx, entry in
                            CitationPillButton(index: idx + 1, entry: entry)
                        }
                    }
                }
                .padding(.horizontal, 2)
            }

            if let rule = msg.promotableRule {
                HStack(spacing: 6) {
                    Button("保存为写作风格偏好") {
                        Task { await appState.promoteRuleToPolicy(rule, asClustering: false) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)

                    Button("保存为归类偏好") {
                        Task { await appState.promoteRuleToPolicy(rule, asClustering: true) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }

            if msg.sender == .assistant, !msg.text.isEmpty, !appState.isSidePanelBusy {
                HStack(spacing: 12) {
                    Button {
                        appState.copyMarkdownToPasteboard(msg.text)
                    } label: {
                        Label("复制", systemImage: "doc.on.doc")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)

                    if msg.id == appState.sidePanelMessages.last?.id,
                       (msg.text.hasPrefix("执行失败：") || msg.text == "（已停止生成）") {
                        Button {
                            appState.retryLastSidePanelMessage()
                        } label: {
                            Label("重试", systemImage: "arrow.clockwise")
                                .font(.system(size: 10.5))
                                .foregroundStyle(Color.accentColor)
                        }
                        .buttonStyle(.plain)
                    }

                    if let intentQuery = msg.promotableIntentQuery {
                        Button {
                            Task { await appState.compileIntentInNewTab(query: intentQuery) }
                        } label: {
                            Label("打开为独立 AI 视图", systemImage: "arrow.up.right.square")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 4)
            }
        }
    }

    // MARK: - 2. 本页溯源

    private var citationsBody: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if appState.activeCitations.isEmpty {
                    Text("当前页暂无引用来源。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.top, 24)
                } else {
                    ForEach(Array(appState.activeCitations.enumerated()), id: \.element.id) { idx, entry in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("[#\(idx + 1)]")
                                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text(entry.source.displayName)
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                            Text(entry.content)
                                .font(.system(size: 12.5))
                                .lineSpacing(3.5)
                                .textSelection(.enabled)
                        }
                        .padding(.bottom, 8)
                        Divider().opacity(0.2)
                    }
                }
            }
            .padding(14)
        }
    }

    // MARK: - 3. 个人认知宪法

    private var policyBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("AI 偏好")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Button("完整编辑 →") {
                        appState.openPolicyTab()
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("归类偏好").font(.caption).foregroundStyle(.tertiary)
                    ForEach(appState.policy.clusteringRules, id: \.self) { rule in
                        Text("· \(rule)").font(.system(size: 12.5)).lineSpacing(3)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("表达偏好").font(.caption).foregroundStyle(.tertiary)
                    ForEach(appState.policy.styleRules, id: \.self) { rule in
                        Text("· \(rule)").font(.system(size: 12.5)).lineSpacing(3)
                    }
                }

                HStack(spacing: 6) {
                    TextField("添加一条偏好规则…", text: $quickRuleDraft)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .onSubmit(addQuickRule)

                    Button("添加", action: addQuickRule)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(quickRuleDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(14)
        }
    }

    private func addQuickRule() {
        let trimmed = quickRuleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        quickRuleDraft = ""
        Task {
            await appState.promoteRuleToPolicy(trimmed, asClustering: false)
        }
    }
}

// MARK: - 可点击 [#N] 溯源气泡与原话 Popover

private struct CitationPillButton: View {
    let index: Int
    let entry: RawEntry
    @State private var showPopover = false

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    var body: some View {
        Button {
            showPopover.toggle()
        } label: {
            HStack(spacing: 3) {
                Text("#\(index)")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                Text(String(entry.content.prefix(10)))
                    .font(.system(size: 10.5))
                    .lineLimit(1)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Color.primary.opacity(0.06), in: Capsule())
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showPopover, arrowEdge: .leading) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("引用来源 [#\(index)]")
                        .font(.caption.weight(.semibold))
                    Spacer()
                    Text(Self.formatter.string(from: entry.createdAt))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                Divider().opacity(0.3)

                ScrollView {
                    Text(entry.content)
                        .font(.system(size: 13))
                        .lineSpacing(4)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 200)

                HStack {
                    Text("来源：\(entry.source.displayName)")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    Spacer()
                    Text("id: \(entry.id.uuidString.prefix(8).lowercased())")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(14)
            .frame(width: 320)
        }
    }
}

// MARK: - 侧边栏紧凑 Markdown 渲染器（支持围栏代码块、标题、引用、列表）

private struct CompactMarkdownView: View {
    let markdown: String

    private enum Segment: Identifiable {
        case code(id: Int, language: String, body: String)
        case prose(id: Int, lines: [String])

        var id: Int {
            switch self {
            case .code(let id, _, _): return id
            case .prose(let id, _): return id
            }
        }
    }

    private var segments: [Segment] {
        let allLines = markdown.components(separatedBy: "\n")
        var result: [Segment] = []
        var buffer: [String] = []
        var inCode = false
        var codeLang = ""
        var counter = 0

        func flushProse() {
            if !buffer.isEmpty {
                result.append(.prose(id: counter, lines: buffer))
                counter += 1
                buffer = []
            }
        }

        for line in allLines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if inCode {
                    result.append(.code(id: counter, language: codeLang, body: buffer.joined(separator: "\n")))
                    counter += 1
                    buffer = []
                    codeLang = ""
                    inCode = false
                } else {
                    flushProse()
                    codeLang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                    inCode = true
                }
            } else {
                buffer.append(line)
            }
        }

        if inCode {
            result.append(.code(id: counter, language: codeLang, body: buffer.joined(separator: "\n")))
        } else {
            flushProse()
        }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(segments) { seg in
                switch seg {
                case .code(_, let lang, let codeBody):
                    VStack(alignment: .leading, spacing: 4) {
                        if !lang.isEmpty {
                            Text(lang)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.tertiary)
                        }
                        ScrollView(.horizontal, showsIndicators: false) {
                            Text(codeBody)
                                .font(.system(size: 11.5, design: .monospaced))
                                .textSelection(.enabled)
                        }
                    }
                    .padding(9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(HarnessTheme.elevatedSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(HarnessTheme.hairline, lineWidth: 0.8))

                case .prose(_, let lines):
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                        renderProseLine(line)
                    }
                }
            }
        }
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func renderProseLine(_ line: String) -> some View {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            Spacer().frame(height: 3)
        } else if trimmed.hasPrefix("### ") {
            inline(String(trimmed.dropFirst(4)))
                .font(.system(size: 13.5, weight: .semibold))
                .padding(.top, 4)
        } else if trimmed.hasPrefix("## ") {
            inline(String(trimmed.dropFirst(3)))
                .font(.system(size: 14, weight: .semibold))
                .padding(.top, 5)
        } else if trimmed.hasPrefix("# ") {
            inline(String(trimmed.dropFirst(2)))
                .font(.system(size: 15, weight: .bold))
                .padding(.top, 5)
        } else if trimmed.hasPrefix("> ") {
            HStack(alignment: .top, spacing: 7) {
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color.primary.opacity(0.25))
                    .frame(width: 2)
                inline(String(trimmed.dropFirst(2)))
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            }
        } else {
            inline(line)
                .font(.system(size: 13))
                .lineSpacing(4)
        }
    }

    private func inline(_ text: String) -> Text {
        if let attributed = try? AttributedString(
            markdown: text,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            return Text(attributed)
        }
        return Text(text)
    }
}
