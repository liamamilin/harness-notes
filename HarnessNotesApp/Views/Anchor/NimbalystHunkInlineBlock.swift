import HarnessCore
import SwiftUI

// MARK: - 单个行内修改建议块（支持就地「编辑后再接受」）

struct NimbalystHunkInlineBlock: View {
    let hunk: DiffHunk
    let isFocused: Bool
    let canAccept: Bool
    let unavailableReason: String?
    let onAccept: (String?) -> Void
    let onReject: () -> Void

    @State private var isEditing: Bool = false
    @State private var editedDraft: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if hunk.isReplacement {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(hunk.originalText.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                        HStack(alignment: .top, spacing: 8) {
                            Text("−")
                                .font(.system(size: 13, weight: .bold, design: .monospaced))
                                .foregroundStyle(.red.opacity(0.85))
                                .frame(width: 14)
                            Text(line)
                                .font(.system(size: 15.5))
                                .strikethrough(true, color: .red.opacity(0.65))
                                .foregroundStyle(.red.opacity(0.85))
                                .lineSpacing(5)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Color.red.opacity(0.09))
                .overlay(alignment: .leading) {
                    Rectangle().fill(Color.red.opacity(0.65)).frame(width: 2.5)
                }
            }

            if isEditing {
                VStack(alignment: .leading, spacing: 6) {
                    Text("微调建议内容后再接受：")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextEditor(text: $editedDraft)
                        .font(.system(size: 15))
                        .lineSpacing(5)
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: 90, maxHeight: 240)
                        .padding(6)
                        .background(HarnessTheme.elevatedSurface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(HarnessTheme.hairline, lineWidth: 0.8))
                }
                .padding(12)
                .background(Color.green.opacity(0.08))
                .overlay(alignment: .leading) {
                    Rectangle().fill(Color.green.opacity(0.85)).frame(width: 2.5)
                }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(hunk.proposedText.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                        HStack(alignment: .top, spacing: 8) {
                            Text("+")
                                .font(.system(size: 13, weight: .bold, design: .monospaced))
                                .foregroundStyle(.green.opacity(0.9))
                                .frame(width: 14)
                            Text(line.isEmpty ? " " : line)
                                .font(.system(size: 15.5, weight: line.hasPrefix("#") ? .semibold : .regular))
                                .foregroundStyle(.primary)
                                .lineSpacing(5)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Color.green.opacity(0.11))
                .overlay(alignment: .leading) {
                    Rectangle().fill(Color.green.opacity(0.75)).frame(width: 2.5)
                }
            }

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    if let unavailableReason {
                        Text(unavailableReason)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.orange)
                    }
                    Text(hunk.rationale)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                Spacer()

                if isEditing && canAccept {
                    Button("取消") {
                        isEditing = false
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)

                    Button {
                        let text = editedDraft
                        isEditing = false
                        onAccept(text)
                    } label: {
                        Text("保存并接受")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.green)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 3.5)
                            .background(Color.green.opacity(0.18), in: Capsule())
                    }
                    .buttonStyle(.plain)
                } else {
                    Button("拒绝", action: onReject)
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)

                    if canAccept {
                        Button("编辑") {
                            editedDraft = hunk.proposedText
                            isEditing = true
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)

                        Button {
                            onAccept(nil)
                        } label: {
                            Text("接受")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.green)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 3.5)
                                .background(Color.green.opacity(0.16), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(0.035))
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(isFocused ? Color.orange.opacity(0.65) : HarnessTheme.hairline, lineWidth: isFocused ? 1.5 : 0.8)
        )
    }
}
