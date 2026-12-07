import HarnessCore
import SwiftUI

// MARK: - 笔记版本历史弹窗（File History）

struct AnchorHistorySheet: View {
    let appState: AppState
    let anchorID: UUID
    let title: String
    let currentContent: String
    let initialSnapshots: [AnchorSnapshot]
    let onRestore: (AnchorSnapshot) -> Void
    let onClose: () -> Void

    @State private var snapshots: [AnchorSnapshot] = []
    @State private var selectedID: UUID?
    @State private var isLoading: Bool = true

    private var selectedSnapshot: AnchorSnapshot? {
        if let id = selectedID {
            return snapshots.first { $0.id == id }
        }
        return snapshots.first
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("版本历史 · \(title)")
                        .font(.headline)
                    Text("每次保存或接受修改建议前自动留档，随时可一键无损回滚。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("关闭", action: onClose)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(16)

            Rectangle().fill(HarnessTheme.hairline).frame(height: 1)

            if isLoading && snapshots.isEmpty {
                ProgressView("加载历史快照…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if snapshots.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "clock")
                        .font(.system(size: 28))
                        .foregroundStyle(.tertiary)
                    Text("暂无历史快照")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text("编辑保存或接受一次修改建议后，历史版本会自动记录在这里。")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HSplitView {
                    List(snapshots, selection: $selectedID) { snap in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(snap.reason)
                                .font(.system(size: 12.5, weight: .medium))
                            Text(snap.createdAt.formatted(date: .abbreviated, time: .shortened))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 3)
                        .tag(snap.id)
                    }
                    .frame(minWidth: 200, maxWidth: 240)

                    if let snap = selectedSnapshot {
                        VStack(alignment: .leading, spacing: 0) {
                            HStack(spacing: 8) {
                                Text("快照预览（\(snap.content.count) 字）")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                let delta = snap.content.count - currentContent.count
                                Text(
                                    snap.content == currentContent
                                        ? "与当前一致"
                                        : (delta > 0 ? "较当前 +\(delta) 字" : (delta < 0 ? "较当前 \(delta) 字" : "字数相同、内容有差异"))
                                )
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(snap.content == currentContent ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.orange))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.primary.opacity(0.05), in: Capsule())
                                Spacer()
                                Button("恢复到此版本") {
                                    onRestore(snap)
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .disabled(snap.content == currentContent)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)

                            Rectangle().fill(HarnessTheme.hairline).frame(height: 1)

                            ScrollView {
                                Text(snap.content)
                                    .font(.system(size: 13.5, design: .monospaced))
                                    .lineSpacing(4)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(16)
                            }
                        }
                    }
                }
            }
        }
        .frame(width: 680, height: 460)
        .task(id: anchorID) {
            if !initialSnapshots.isEmpty {
                snapshots = initialSnapshots
                selectedID = initialSnapshots.first?.id
            }
            let loaded = await appState.listAnchorSnapshots(anchorID: anchorID)
            snapshots = loaded
            if selectedID == nil || !loaded.contains(where: { $0.id == selectedID }) {
                selectedID = loaded.first?.id
            }
            isLoading = false
        }
    }
}
