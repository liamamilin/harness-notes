import HarnessCore
import SwiftUI

/// Chrome 风格「收藏到书签」浮窗（点击书签栏右上角 ☆ 或按 ⌘D 弹出）
struct BookmarkEditorPopover: View {
    @Bindable var appState: AppState
    @Binding var isPresented: Bool

    @State private var title: String = ""
    @State private var selectedFolderID: UUID? = nil
    @State private var isAddingFolder: Bool = false
    @State private var newFolderName: String = ""

    private var isEditingExisting: Bool {
        appState.bookmarkEntryForCurrentTab != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(isEditingExisting ? "编辑书签" : "收藏到书签")
                    .font(.system(size: 13.5, weight: .semibold))
                Spacer()
                if appState.activeTab?.kind == .write {
                    Text("将存为受保护笔记")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("名称")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("输入书签显示名称", text: $title)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .onSubmit(saveBookmark)
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("书签分组")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(isAddingFolder ? "取消" : "+ 新建分组") {
                        withAnimation(.easeOut(duration: 0.14)) {
                            isAddingFolder.toggle()
                            newFolderName = ""
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(.tint)
                }

                Picker("", selection: $selectedFolderID) {
                    Text("书签栏（顶层置顶）").tag(UUID?.none)
                    ForEach(appState.bookmarkFolders) { folder in
                        Label(folder.name, systemImage: "folder").tag(Optional(folder.id))
                    }
                }
                .labelsHidden()
                .controlSize(.small)

                if isAddingFolder {
                    HStack(spacing: 6) {
                        TextField("输入新分组名称（如：项目 / 大模型）", text: $newFolderName)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                            .onSubmit(createInlineFolder)
                        Button("创建", action: createInlineFolder)
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(newFolderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    .padding(.top, 2)
                }
            }

            Divider().opacity(0.3)

            HStack(spacing: 8) {
                if let existing = appState.bookmarkEntryForCurrentTab {
                    Button("移出书签", role: .destructive) {
                        isPresented = false
                        Task { await appState.removeBookmarkEntry(existing.id) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                Spacer()

                Button("取消") {
                    isPresented = false
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("完成", action: saveBookmark)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 300)
        .onAppear {
            title = appState.suggestedBookmarkTitleForCurrentTab
            selectedFolderID = appState.bookmarkEntryForCurrentTab?.folderID
            isAddingFolder = false
            newFolderName = ""
        }
    }

    private func createInlineFolder() {
        let name = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        newFolderName = ""
        isAddingFolder = false
        Task {
            if let folder = await appState.createBookmarkFolder(name: name) {
                selectedFolderID = folder.id
            }
        }
    }

    private func saveBookmark() {
        let finalTitle = title
        let folderID = selectedFolderID
        isPresented = false
        Task {
            await appState.bookmarkCurrentPage(title: finalTitle, folderID: folderID)
        }
    }
}

/// Chrome 风格独立「书签管理」标签页（管理书签分组与所有收藏文档）
struct BookmarksManagerView: View {
    @Bindable var appState: AppState

    enum Scope: Hashable {
        case all
        case topLevel
        case folder(UUID)
    }

    @State private var selectedScope: Scope = .all
    @State private var newFolderName: String = ""
    @State private var renamingFolder: BookmarkFolder?
    @State private var renameFolderDraft: String = ""
    @State private var renamingEntry: BookmarkEntry?
    @State private var renameEntryDraft: String = ""

    private var filteredEntries: [BookmarkEntry] {
        switch selectedScope {
        case .all:
            return appState.bookmarkEntries
        case .topLevel:
            return appState.topLevelBookmarks
        case .folder(let id):
            return appState.bookmarks(inFolder: id)
        }
    }

    private var scopeTitle: String {
        switch selectedScope {
        case .all: return "全部书签"
        case .topLevel: return "书签栏顶层"
        case .folder(let id):
            return appState.bookmarkFolders.first { $0.id == id }?.name ?? "分组"
        }
    }

    var body: some View {
        HSplitView {
            // 左侧：书签分组列表
            VStack(alignment: .leading, spacing: 10) {
                Text("书签分组")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.top, 14)

                ScrollView {
                    VStack(spacing: 3) {
                        scopeRow(scope: .all, icon: "bookmark.fill", title: "全部书签", count: appState.bookmarkEntries.count)
                        scopeRow(scope: .topLevel, icon: "star", title: "书签栏顶层", count: appState.topLevelBookmarks.count)

                        Divider().opacity(0.25).padding(.vertical, 6)

                        ForEach(appState.bookmarkFolders) { folder in
                            let count = appState.bookmarks(inFolder: folder.id).count
                            scopeRow(scope: .folder(folder.id), icon: "folder", title: folder.name, count: count)
                                .contextMenu {
                                    Button("重命名分组…") {
                                        renamingFolder = folder
                                        renameFolderDraft = folder.name
                                    }
                                    Button("左移 / 上移") {
                                        Task { await appState.reorderBookmarkFolder(id: folder.id, offset: -1) }
                                    }
                                    Button("右移 / 下移") {
                                        Task { await appState.reorderBookmarkFolder(id: folder.id, offset: 1) }
                                    }
                                    Divider()
                                    Button("删除分组（保留书签到顶层）", role: .destructive) {
                                        if selectedScope == .folder(folder.id) { selectedScope = .all }
                                        Task { await appState.deleteBookmarkFolder(id: folder.id, keepEntriesAtTopLevel: true) }
                                    }
                                }
                        }
                    }
                    .padding(.horizontal, 8)
                }

                Divider().opacity(0.25)

                HStack(spacing: 6) {
                    TextField("新建书签分组…", text: $newFolderName)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(HarnessTheme.elevatedSurface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(HarnessTheme.hairline, lineWidth: 0.8))
                        .onSubmit(addFolder)

                    Button("新建", action: addFolder)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(newFolderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(10)
            }
            .frame(minWidth: 210, idealWidth: 240, maxWidth: 290)
            .background(HarnessTheme.sidePanelBackground)

            // 右侧：当前分组下的书签条目
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(scopeTitle)
                        .font(.title3.weight(.semibold))
                    Text("· \(filteredEntries.count) 项")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if case .folder(let fid) = selectedScope,
                       let folder = appState.bookmarkFolders.first(where: { $0.id == fid }) {
                        Button("重命名分组") {
                            renamingFolder = folder
                            renameFolderDraft = folder.name
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button("删除分组", role: .destructive) {
                            selectedScope = .all
                            Task { await appState.deleteBookmarkFolder(id: fid, keepEntriesAtTopLevel: true) }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 18)

                Rectangle().fill(HarnessTheme.hairline).frame(height: 1)

                if filteredEntries.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "bookmark")
                            .font(.system(size: 30))
                            .foregroundStyle(.tertiary)
                        Text("该分组还没有收藏的笔记")
                            .font(.headline)
                            .foregroundStyle(.secondary)
                        Text("打开任意受保护笔记或 AI 视图，点击书签栏右侧 ☆（或按 ⌘D）即可收藏到此分组。")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 360)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(filteredEntries) { entry in
                                bookmarkRow(entry)
                            }
                        }
                        .padding(24)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(HarnessTheme.paperBackground)
        }
        .alert("重命名书签分组", isPresented: Binding(
            get: { renamingFolder != nil },
            set: { if !$0 { renamingFolder = nil } }
        )) {
            TextField("分组名称", text: $renameFolderDraft)
            Button("取消", role: .cancel) { renamingFolder = nil }
            Button("保存") {
                if let folder = renamingFolder {
                    let name = renameFolderDraft
                    renamingFolder = nil
                    Task { await appState.renameBookmarkFolder(id: folder.id, newName: name) }
                }
            }
        }
        .alert("重命名书签", isPresented: Binding(
            get: { renamingEntry != nil },
            set: { if !$0 { renamingEntry = nil } }
        )) {
            TextField("书签显示名称", text: $renameEntryDraft)
            Button("取消", role: .cancel) { renamingEntry = nil }
            Button("保存") {
                if let entry = renamingEntry {
                    let name = renameEntryDraft
                    renamingEntry = nil
                    Task { await appState.renameBookmarkEntry(entry.id, newTitle: name) }
                }
            }
        }
    }

    private func scopeRow(scope: Scope, icon: String, title: String, count: Int) -> some View {
        let selected = selectedScope == scope
        return Button {
            selectedScope = scope
        } label: {
            HStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.system(size: 11.5))
                    .foregroundStyle(selected ? .primary : .secondary)
                    .frame(width: 16)
                Text(title)
                    .font(.system(size: 12.5, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? .primary : .secondary)
                    .lineLimit(1)
                Spacer()
                Text("\(count)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6.5)
            .background(
                selected ? Color.primary.opacity(0.09) : Color.clear,
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
        }
        .buttonStyle(.plain)
    }

    private func bookmarkRow(_ entry: BookmarkEntry) -> some View {
        HStack(spacing: 12) {
            Image(systemName: iconName(for: entry))
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title)
                    .font(.system(size: 13.5, weight: .medium))
                Text(subtitle(for: entry))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                appState.openBookmarkEntry(entry)
            }

            Spacer()

            // 直接切换所属书签分组
            Picker("", selection: Binding(
                get: { entry.folderID },
                set: { newFolderID in
                    Task { await appState.moveBookmarkEntry(entry.id, toFolderID: newFolderID) }
                }
            )) {
                Text("书签栏顶层").tag(UUID?.none)
                ForEach(appState.bookmarkFolders) { folder in
                    Text(folder.name).tag(Optional(folder.id))
                }
            }
            .labelsHidden()
            .frame(width: 124)
            .controlSize(.small)

            Button("打开") {
                appState.openBookmarkEntry(entry)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button {
                renamingEntry = entry
                renameEntryDraft = entry.title
            } label: {
                Image(systemName: "pencil")
                    .font(.system(size: 11.5))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("重命名书签")

            Button(role: .destructive) {
                Task { await appState.removeBookmarkEntry(entry.id) }
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 11.5))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("移出书签（不删除原文档）")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(HarnessTheme.subtleChip, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func addFolder() {
        let trimmed = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        newFolderName = ""
        Task {
            if let folder = await appState.createBookmarkFolder(name: trimmed) {
                selectedScope = .folder(folder.id)
            }
        }
    }

    private func iconName(for entry: BookmarkEntry) -> String {
        switch entry.target {
        case .anchor: return "lock.doc"
        case .dynamicView: return "sparkles"
        }
    }

    private func subtitle(for entry: BookmarkEntry) -> String {
        let typeLabel: String
        switch entry.target {
        case .anchor: typeLabel = "受保护笔记"
        case .dynamicView: typeLabel = "AI 视图"
        }
        let folderLabel = entry.folderID.flatMap { fid in appState.bookmarkFolders.first { $0.id == fid }?.name } ?? "书签栏顶层"
        return "\(typeLabel) · \(folderLabel)"
    }
}
