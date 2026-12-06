import HarnessCore
import SwiftUI

/// 原语 3：「我的偏好是什么（UserPolicy / 个人认知宪法）」
struct PolicyConstitutionView: View {
    @Bindable var appState: AppState
    @State private var newClusteringRule = ""
    @State private var newStyleRule = ""

    var body: some View {
        HSplitView {
            structuredEditor
                .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)

            yamlAndHistoryPane
                .frame(minWidth: 300, idealWidth: 350, maxWidth: 440, maxHeight: .infinity)
        }
    }

    private var structuredEditor: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("AI 偏好设置")
                            .font(.title2.weight(.semibold))
                        Text("告诉 AI 你偏好的归类方式、表达风格与自动整理频率，所有 AI 整理与视图生成都会自动遵循。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        Task { await appState.savePolicy() }
                    } label: {
                        Label("保存偏好", systemImage: "checkmark.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                }

                // 隐式偏好演化建议（仅当检测到明确习惯信号时呈现）
                if !appState.implicitPreferenceSuggestions.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("从你的近期操作中发现的偏好建议", systemImage: "sparkles")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.orange)
                        ForEach(appState.implicitPreferenceSuggestions) { item in
                            HStack(alignment: .center, spacing: 12) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.proposedRule)
                                        .font(.system(size: 12.5, weight: .medium))
                                    Text(item.evidence)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("忽略") {
                                    appState.dismissImplicitPreferenceSuggestion(item)
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                Button("采纳写入") {
                                    Task { await appState.acceptImplicitPreferenceSuggestion(item) }
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }
                            .padding(10)
                            .background(Color.orange.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }
                }

                // 归类偏好
                ruleSection(
                    title: "归类与整理偏好",
                    subtitle: "指导 AI 整理自动主题时的划分维度",
                    rules: $appState.policy.clusteringRules,
                    draft: $newClusteringRule,
                    placeholder: "例如：技术方案按要解决的问题归类，不按语言归类"
                )

                // 表达风格偏好
                ruleSection(
                    title: "摘要与表达风格",
                    subtitle: "指导 AI 视图与回答的语气、长度与原话保留策略",
                    rules: $appState.policy.styleRules,
                    draft: $newStyleRule,
                    placeholder: "例如：摘要只要骨架结论不要废话；灵感保留原话"
                )

                // 自动整理频率
                VStack(alignment: .leading, spacing: 8) {
                    Text("AI 自动整理频率")
                        .font(.headline)
                    Picker("", selection: $appState.policy.reviewCadence) {
                        Text("每日").tag("daily")
                        Text("每周").tag("weekly")
                        Text("仅手动").tag("manual")
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 340)
                    .onChange(of: appState.policy.reviewCadence) { _, _ in
                        Task { await appState.savePolicy() }
                    }
                }
            }
            .padding(24)
        }
        .onAppear {
            appState.refreshImplicitPreferenceSuggestions()
        }
    }

    private func ruleSection(
        title: String,
        subtitle: String,
        rules: Binding<[String]>,
        draft: Binding<String>,
        placeholder: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            VStack(spacing: 6) {
                ForEach(Array(rules.wrappedValue.enumerated()), id: \.offset) { idx, rule in
                    HStack(spacing: 8) {
                        Image(systemName: "line.3.horizontal")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                        Text(rule)
                            .font(.system(size: 13.5))
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button(role: .destructive) {
                            rules.wrappedValue.remove(at: idx)
                            Task { await appState.savePolicy() }
                        } label: {
                            Image(systemName: "trash")
                                .font(.caption)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }

            HStack(spacing: 8) {
                TextField(placeholder, text: draft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        addRule(to: rules, draft: draft)
                    }
                Button("添加") {
                    addRule(to: rules, draft: draft)
                }
                .buttonStyle(.bordered)
                .disabled(draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private func addRule(to rules: Binding<[String]>, draft: Binding<String>) {
        let trimmed = draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        rules.wrappedValue.append(trimmed)
        draft.wrappedValue = ""
        Task { await appState.savePolicy() }
    }

    private var yamlAndHistoryPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label("policy/constitution.yaml", systemImage: "doc.plaintext")
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer()
                Button("Finder 查看") {
                    appState.revealVaultInFinder()
                }
                .buttonStyle(.link)
                .font(.caption)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.quaternary.opacity(0.28))

            Divider().opacity(0.3)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text(appState.renderedConstitutionYAML)
                        .font(.system(size: 12, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                    VStack(alignment: .leading, spacing: 8) {
                        Label("视图调整记录", systemImage: "clock.arrow.circlepath")
                            .font(.system(size: 12.5, weight: .semibold))

                        if appState.steeringHistory.isEmpty {
                            Text("在 AI 视图页向右侧助手提出调整要求后，历史记录会沉淀在这里。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(appState.steeringHistory) { diff in
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(diff.userFeedback)
                                        .font(.system(size: 12.5))
                                    Text(diff.createdAt.formatted(date: .abbreviated, time: .shortened))
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(9)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                        }
                    }
                }
                .padding(14)
            }
        }
        .background(HarnessTheme.sidePanelBackground)
    }
}
