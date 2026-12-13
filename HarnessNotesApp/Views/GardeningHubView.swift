import HarnessCore
import SwiftUI

/// 后台自主园艺与认知洞察中心（GardeningHub）：
/// - 苏格拉底观点冲突与演化回顾卡片
/// - 流沙区自动主题聚类卡片（compiled/topics/）
/// - 后台调谐运行日志与一键基于 raw/ 全量重编 compiled/
struct GardeningHubView: View {
    @Bindable var appState: AppState

    @State private var highlightedTopicID: UUID?
    @State private var highlightClearTask: Task<Void, Never>?

    private var activeInsights: [SocraticInsight] {
        appState.socraticInsights.filter { $0.status != .dismissed }
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    headerSection
                    insightsSection
                    topicsSection
                    runHistorySection
                }
                .padding(.horizontal, 48)
                .padding(.vertical, 34)
                .frame(maxWidth: 860, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .background(HarnessTheme.paperBackground)
            .onAppear {
                scrollToFocusedTopicIfNeeded(using: proxy)
            }
            .onChange(of: appState.focusedTopicClusterNonce) { _, _ in
                scrollToFocusedTopicIfNeeded(using: proxy)
            }
        }
    }

    private func scrollToFocusedTopicIfNeeded(using proxy: ScrollViewProxy) {
        guard let targetID = appState.focusedTopicClusterID else { return }
        highlightedTopicID = targetID
        highlightClearTask?.cancel()
        DispatchQueue.main.async {
            proxy.scrollTo(targetID, anchor: .center)
        }
        highlightClearTask = Task {
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.22)) {
                proxy.scrollTo(targetID, anchor: .center)
            }
            try? await Task.sleep(for: .milliseconds(3500))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.35)) {
                if highlightedTopicID == targetID {
                    highlightedTopicID = nil
                }
            }
            if appState.focusedTopicClusterID == targetID {
                appState.focusedTopicClusterID = nil
            }
        }
    }

    // MARK: - 顶部控制与状态

    private var headerSection: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("AI 整理")
                        .font(.title2.weight(.semibold))
                    if appState.isGardeningRunning {
                        ProgressView().controlSize(.small)
                        Text(appState.gardeningStage?.displayName ?? "准备整理…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Text("自动归类随记主题、提醒观点变化，并在发现相关新想法时为受保护笔记提出修改建议。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                Task { await appState.rebuildCompiledKnowledgeNow() }
            } label: {
                Label("重新整理全部", systemImage: "arrow.triangle.2.circlepath")
                    .font(.system(size: 12))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(appState.isGardeningRunning || appState.entries.isEmpty)
            .help("基于全部历史随记重新生成自动主题与思考提醒（绝不改动随记、笔记与书签）")

            if appState.isGardeningRunning {
                Button("停止整理", action: appState.cancelGardening)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            } else {
                Button {
                    Task { await appState.runGardeningNow(trigger: "manual") }
                } label: {
                    Label("立即整理", systemImage: "sparkles")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(appState.entries.isEmpty)
            }
        }
    }

    // MARK: - 1. 苏格拉底回顾洞察卡片

    private var insightsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("思考提醒（\(activeInsights.count)）", systemImage: "sparkles")
                    .font(.headline)
                Spacer()
                if appState.totalPendingHunks > 0 {
                    Text("另有 \(appState.totalPendingHunks) 处笔记修改建议待审阅")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            if activeInsights.isEmpty {
                emptyBlock(
                    text: appState.entries.isEmpty
                        ? "还没有随记。随手记下几条想法后，点击右上角「立即整理」即可自动归纳主题与提醒。"
                        : "暂无新的思考提醒。点击右上角「立即整理」重新审视你的随记。"
                )
            } else {
                VStack(spacing: 10) {
                    ForEach(activeInsights) { insight in
                        SocraticInsightCard(
                            insight: insight,
                            onDiscuss: {
                                Task { await appState.discussInsightInSidePanel(insight) }
                            },
                            onCompileComparison: {
                                Task {
                                    await appState.updateInsightStatus(insight.id, status: .acknowledged)
                                    await appState.compileIntentInNewTab(
                                        query: "围绕「\(insight.title)」分析：\(insight.promptQuestion)",
                                        layoutHint: .comparisonTable
                                    )
                                }
                            },
                            onDismiss: {
                                Task { await appState.updateInsightStatus(insight.id, status: .dismissed) }
                            }
                        )
                    }
                }
            }
        }
    }

    // MARK: - 2. 流沙区主题聚类卡片

    private var topicsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("自动主题（\(appState.topicClusters.count)）", systemImage: "rectangle.3.group")
                    .font(.headline)
                Spacer()
                Text("随最新随记自动更新")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.tertiary)
            }

            if appState.topicClusters.isEmpty {
                emptyBlock(text: "暂无自动主题。每记录 3 条新随记会自动整理，也可点击右上角「立即整理」。")
            } else {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    ForEach(appState.topicClusters) { topic in
                        let isHighlighted = highlightedTopicID == topic.id
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(topic.title)
                                    .font(.system(size: 14, weight: .semibold))
                                    .lineLimit(1)
                                Spacer()
                                Text("\(topic.entryIDs.count) 条")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                            }

                            Text(topic.summary)
                                .font(.system(size: 12.5))
                                .foregroundStyle(.secondary)
                                .lineSpacing(3.5)
                                .lineLimit(3)

                            Spacer(minLength: 4)

                            HStack {
                                if !topic.keywords.isEmpty {
                                    HStack(spacing: 4) {
                                        ForEach(topic.keywords.prefix(3), id: \.self) { kw in
                                            Text("#\(kw)")
                                                .font(.system(size: 10.5))
                                                .foregroundStyle(.tertiary)
                                        }
                                    }
                                }
                                Spacer()
                                Button("生成视图 →") {
                                    Task {
                                        await appState.compileIntentInNewTab(
                                            query: "系统梳理主题「\(topic.title)」的核心脉络与结论",
                                            layoutHint: .outline
                                        )
                                    }
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.primary)
                            }
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, minHeight: 118, alignment: .topLeading)
                        .background(
                            isHighlighted ? Color.accentColor.opacity(0.08) : HarnessTheme.subtleChip,
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(
                                    isHighlighted ? Color.accentColor.opacity(0.65) : HarnessTheme.hairline,
                                    lineWidth: isHighlighted ? 1.5 : 0.8
                                )
                        )
                        .id(topic.id)
                    }
                }
            }
        }
    }

    // MARK: - 3. 后台园艺运行日志

    private var runHistorySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("整理记录", systemImage: "clock.arrow.circlepath")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("自动整理频率：\(appState.policy.reviewCadence)")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }

            if appState.gardeningRuns.isEmpty {
                Text("暂无运行记录。")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            } else {
                VStack(spacing: 6) {
                    ForEach(appState.gardeningRuns.prefix(6)) { run in
                        HStack(spacing: 10) {
                            Text(run.completedAt.formatted(date: .abbreviated, time: .shortened))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.tertiary)
                            Text(run.trigger)
                                .font(.system(size: 10.5, design: .monospaced))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(HarnessTheme.subtleChip, in: Capsule())
                            Text("扫描 \(run.processedEntryCount) 条随记 · \(run.topicsGenerated) 主题 · \(run.insightsGenerated) 提醒 · \(run.proposalsGenerated) 建议")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(String(format: "%.1fs · %@", run.durationSeconds, run.modelUsed))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 4)
                        Divider().opacity(0.2)
                    }
                }
            }
        }
    }

    private func emptyBlock(text: String) -> some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(HarnessTheme.subtleChip, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

private struct SocraticInsightCard: View {
    let insight: SocraticInsight
    let onDiscuss: () -> Void
    let onCompileComparison: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: insight.kind.symbolName)
                    .font(.system(size: 12))
                    .foregroundStyle(insight.kind == .contradiction ? .orange : .secondary)
                Text(insight.kind.displayName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(insight.kind == .contradiction ? .orange : .secondary)
                if insight.status == .unread {
                    Circle().fill(Color.orange).frame(width: 6, height: 6)
                }
                Spacer()
                Button("忽略", action: onDismiss)
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }

            Text(insight.title)
                .font(.system(size: 15, weight: .semibold))

            Text(insight.promptQuestion)
                .font(.system(size: 14))
                .lineSpacing(4)
                .foregroundStyle(.primary)

            if !insight.evidenceSummary.isEmpty {
                Text(insight.evidenceSummary)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .lineSpacing(3.5)
            }

            HStack(spacing: 10) {
                Button(action: onDiscuss) {
                    Label("在右侧 AI 展开讨论", systemImage: "bubble.left.and.bubble.right")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button(action: onCompileComparison) {
                    Label("生成对比视图", systemImage: "tablecells")
                        .font(.system(size: 11.5))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.top, 2)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HarnessTheme.subtleChip, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    insight.status == .unread ? Color.orange.opacity(0.35) : HarnessTheme.hairline,
                    lineWidth: 1
                )
        )
    }
}
