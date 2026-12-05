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
    @State private var createAsChildOfSelected: Bool = true

    private var isEditingExisting: Bool {
        appState.bookmarkEntryForCurrentTab != nil
    }

    private var selectedFolderName: String? {
        selectedFolderID.flatMap { fid in appState.bookmarkFolders.first { $0.id == fid }?.name }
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
                    Button(isAddingFolder ? "取消" : (selectedFolderID == nil ? "+ 新建分组" : "+ 新建子分组")) {
                        withAnimation(.easeOut(duration: 0.14)) {
                            isAddingFolder.toggle()
                            newFolderName = ""
                            createAsChildOfSelected = selectedFolderID != nil
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(.tint)
                }

                Picker("", selection: $selectedFolderID) {
                    Text("书签栏（顶层置顶）").tag(UUID?.none)
                    ForEach(appState.flattenedBookmarkFolders()) { item in
                        Label(item.indentedLabel, systemImage: "folder")
                            .tag(Optional(item.folder.id))
                    }
                }
                .labelsHidden()
                .controlSize(.small)

                if isAddingFolder {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            TextField(
                                (createAsChildOfSelected && selectedFolderName != nil)
                                    ? "在「\(selectedFolderName!)」下新建子分组"
                                    : "输入新顶层分组名称",
                                text: $newFolderName
                            )
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                            .onSubmit(createInlineFolder)

                            Button("创建", action: createInlineFolder)
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(newFolderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }

                        if let parentName = selectedFolderName {
                            Toggle("作为「\(parentName)」的子分组", isOn: $createAsChildOfSelected)
                                .toggleStyle(.checkbox)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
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
        .frame(width: 316)
        .onAppear {
            title = appState.suggestedBookmarkTitleForCurrentTab
            selectedFolderID = appState.bookmarkEntryForCurrentTab?.folderID
            isAddingFolder = false
            newFolderName = ""
            createAsChildOfSelected = selectedFolderID != nil
        }
    }

    private func createInlineFolder() {
        let name = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let parentID = createAsChildOfSelected ? selectedFolderID : nil
        newFolderName = ""
        isAddingFolder = false
        Task {
            if let folder = await appState.createBookmarkFolder(name: name, parentID: parentID) {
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

/// Chrome 风格独立「书签管理」标签页（支持多级嵌套文件夹树、面包屑导航、原生拖拽排序与拖入嵌套）
struct BookmarksManagerView: View {
    @Bindable var appState: AppState

    enum Scope: Hashable {
        case all
        case topLevel
        case folder(UUID)
    }

    @State private var selectedScope: Scope = .all
    @State private var expandedFolderIDs: Set<UUID> = []
    @State private var newFolderName: String = ""
    @State private var creatingSubfolderParentID: UUID? = nil
    @State private var showCreateSubfolderAlert: Bool = false
    @State private var subfolderDraft: String = ""
    @State private var renamingFolder: BookmarkFolder?
    @State private var renameFolderDraft: String = ""
    @State private var renamingEntry: BookmarkEntry?
    @State private var renameEntryDraft: String = ""
    @State private var isTopLevelDropTargeted: Bool = false
    @State private var targetedBreadcrumbID: UUID? = nil
    @State private var isRootBreadcrumbTargeted: Bool = false

    private var currentParentFolderID: UUID? {
        if case .folder(let id) = selectedScope { return id }
        return nil
    }

    private var currentSubfolders: [BookmarkFolder] {
        switch selectedScope {
        case .all:
            return []
        case .topLevel:
            return appState.topLevelBookmarkFolders
        case .folder(let id):
            return appState.childBookmarkFolders(of: id)
        }
    }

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

    private var quickCreatePlaceholder: String {
        if let pid = currentParentFolderID,
           let parent = appState.bookmarkFolders.first(where: { $0.id == pid }) {
            return "在「\(parent.name)」下新建子分组…"
        }
        return "新建书签分组…"
    }

    var body: some View {
        HSplitView {
            // 左侧：可展开的多级嵌套书签文件夹树（全节点支持拖拽嵌套与接收书签）
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("书签分组")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("支持拖拽嵌套")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 12)
                .padding(.top, 14)

                ScrollView {
                    VStack(spacing: 2) {
                        scopeRow(
                            scope: .all,
                            icon: "bookmark.fill",
                            title: "全部书签",
                            count: appState.bookmarkEntries.count,
                            isDropTargeted: false
                        )

                        scopeRow(
                            scope: .topLevel,
                            icon: "star",
                            title: "书签栏顶层",
                            count: appState.topLevelBookmarks.count,
                            isDropTargeted: isTopLevelDropTargeted
                        )
                        .dropDestination(for: String.self) { items, _ in
                            guard let payload = items.first else { return false }
                            return appState.handleBookmarkDrop(payload: payload, ontoFolderID: nil)
                        } isTargeted: { targeted in
                            isTopLevelDropTargeted = targeted
                        }

                        Divider().opacity(0.25).padding(.vertical, 6)

                        ForEach(appState.topLevelBookmarkFolders) { folder in
                            BookmarkManagerTreeNode(
                                appState: appState,
                                folder: folder,
                                depth: 0,
                                selectedScope: $selectedScope,
                                expandedFolderIDs: $expandedFolderIDs,
                                onCreateSubfolder: { parentID in
                                    creatingSubfolderParentID = parentID
                                    subfolderDraft = ""
                                    showCreateSubfolderAlert = true
                                },
                                onRenameFolder: { target in
                                    renamingFolder = target
                                    renameFolderDraft = target.name
                                }
                            )
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 8)
                }

                Divider().opacity(0.25)

                HStack(spacing: 6) {
                    TextField(quickCreatePlaceholder, text: $newFolderName)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(HarnessTheme.elevatedSurface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(HarnessTheme.hairline, lineWidth: 0.8))
                        .onSubmit(addFolderFromSidebar)

                    Button("新建", action: addFolderFromSidebar)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(newFolderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(10)
            }
            .frame(minWidth: 228, idealWidth: 256, maxWidth: 320)
            .background(HarnessTheme.sidePanelBackground)

            // 右侧：面包屑路径 + 子分组卡片 + 可拖拽排序的书签条目
            VStack(alignment: .leading, spacing: 0) {
                rightHeader
                    .padding(.horizontal, 28)
                    .padding(.vertical, 16)

                Rectangle().fill(HarnessTheme.hairline).frame(height: 1)

                if currentSubfolders.isEmpty && filteredEntries.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "folder.badge.plus")
                            .font(.system(size: 30))
                            .foregroundStyle(.tertiary)
                        Text("该分组还没有子分组或书签")
                            .font(.headline)
                            .foregroundStyle(.secondary)
                        Text("可直接从左侧或列表拖拽书签与分组到此，或打开任意笔记按 ⌘D 收藏。")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 380)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            if !currentSubfolders.isEmpty {
                                Text("子分组 (\(currentSubfolders.count))")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .padding(.bottom, 2)

                                ForEach(currentSubfolders) { sub in
                                    BookmarkManagerSubfolderRow(
                                        appState: appState,
                                        folder: sub,
                                        onOpen: {
                                            expandedFolderIDs.insert(sub.id)
                                            if let parentID = sub.parentID {
                                                expandedFolderIDs.insert(parentID)
                                            }
                                            selectedScope = .folder(sub.id)
                                        },
                                        onCreateSubfolder: {
                                            creatingSubfolderParentID = sub.id
                                            subfolderDraft = ""
                                            showCreateSubfolderAlert = true
                                        },
                                        onRename: {
                                            renamingFolder = sub
                                            renameFolderDraft = sub.name
                                        },
                                        onDelete: {
                                            if selectedScope == .folder(sub.id) {
                                                selectedScope = sub.parentID.map { .folder($0) } ?? .topLevel
                                            }
                                            Task { await appState.deleteBookmarkFolder(id: sub.id, keepEntriesAtTopLevel: true) }
                                        }
                                    )
                                }
                            }

                            if !filteredEntries.isEmpty {
                                if !currentSubfolders.isEmpty {
                                    Text("书签 (\(filteredEntries.count))")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                        .padding(.top, 10)
                                        .padding(.bottom, 2)
                                }

                                ForEach(filteredEntries) { entry in
                                    BookmarkManagerEntryRow(
                                        appState: appState,
                                        entry: entry,
                                        onRename: {
                                            renamingEntry = entry
                                            renameEntryDraft = entry.title
                                        }
                                    )
                                }
                            }
                        }
                        .padding(24)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(HarnessTheme.paperBackground)
        }
        .onAppear {
            // 默认展开包含子分组的文件夹，方便一眼看到层级结构
            for folder in appState.bookmarkFolders where folder.parentID != nil {
                if let pid = folder.parentID {
                    expandedFolderIDs.insert(pid)
                }
            }
        }
        .alert(
            creatingSubfolderParentID == nil ? "新建书签分组" : "新建子分组",
            isPresented: $showCreateSubfolderAlert
        ) {
            TextField("分组名称", text: $subfolderDraft)
            Button("取消", role: .cancel) {
                subfolderDraft = ""
                creatingSubfolderParentID = nil
            }
            Button("创建") {
                let name = subfolderDraft
                let parentID = creatingSubfolderParentID
                subfolderDraft = ""
                creatingSubfolderParentID = nil
                Task {
                    if let created = await appState.createBookmarkFolder(name: name, parentID: parentID) {
                        if let parentID {
                            expandedFolderIDs.insert(parentID)
                        }
                        selectedScope = .folder(created.id)
                    }
                }
            }
        } message: {
            if let parentID = creatingSubfolderParentID {
                Text("将在「\(appState.folderPathLabel(for: parentID))」下创建子分组。")
            } else {
                Text("将在书签栏顶层创建新分组。")
            }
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

    // MARK: - 右侧头部与可拖拽面包屑

    private var rightHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            if case .folder(let fid) = selectedScope {
                let chain = appState.ancestorChain(forFolder: fid)
                HStack(spacing: 4) {
                    Button {
                        selectedScope = .topLevel
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "star")
                                .font(.system(size: 10))
                            Text("书签栏顶层")
                                .font(.caption)
                        }
                        .foregroundStyle(isRootBreadcrumbTargeted ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(
                            isRootBreadcrumbTargeted ? Color.accentColor.opacity(0.16) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)
                    .dropDestination(for: String.self) { items, _ in
                        guard let payload = items.first else { return false }
                        return appState.handleBookmarkDrop(payload: payload, ontoFolderID: nil)
                    } isTargeted: { targeted in
                        isRootBreadcrumbTargeted = targeted
                    }

                    ForEach(chain) { crumb in
                        Image(systemName: "chevron.right")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(.tertiary)

                        let isCurrent = crumb.id == fid
                        let isTargeted = targetedBreadcrumbID == crumb.id
                        Button {
                            selectedScope = .folder(crumb.id)
                        } label: {
                            Text(crumb.name)
                                .font(.caption.weight(isCurrent ? .semibold : .regular))
                                .foregroundStyle(
                                    isTargeted
                                        ? AnyShapeStyle(Color.accentColor)
                                        : (isCurrent ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                                )
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2.5)
                                .background(
                                    isTargeted ? Color.accentColor.opacity(0.16) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                                )
                        }
                        .buttonStyle(.plain)
                        .dropDestination(for: String.self) { items, _ in
                            guard let payload = items.first else { return false }
                            return appState.handleBookmarkDrop(payload: payload, ontoFolderID: crumb.id)
                        } isTargeted: { targeted in
                            targetedBreadcrumbID = targeted ? crumb.id : (targetedBreadcrumbID == crumb.id ? nil : targetedBreadcrumbID)
                        }
                    }

                    Spacer()
                }
            }

            HStack {
                Text(scopeTitle)
                    .font(.title3.weight(.semibold))
                let totalLabel = currentSubfolders.isEmpty
                    ? "· \(filteredEntries.count) 项"
                    : "· \(currentSubfolders.count) 个子分组 · \(filteredEntries.count) 条书签"
                Text(totalLabel)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                Spacer()

                Button {
                    creatingSubfolderParentID = currentParentFolderID
                    subfolderDraft = ""
                    showCreateSubfolderAlert = true
                } label: {
                    Label(currentParentFolderID == nil ? "新建分组" : "新建子分组", systemImage: "folder.badge.plus")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                if case .folder(let fid) = selectedScope,
                   let folder = appState.bookmarkFolders.first(where: { $0.id == fid }) {
                    Button("重命名") {
                        renamingFolder = folder
                        renameFolderDraft = folder.name
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button("删除分组", role: .destructive) {
                        selectedScope = folder.parentID.map { .folder($0) } ?? .topLevel
                        Task { await appState.deleteBookmarkFolder(id: fid, keepEntriesAtTopLevel: true) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
    }

    private func scopeRow(
        scope: Scope,
        icon: String,
        title: String,
        count: Int,
        isDropTargeted: Bool
    ) -> some View {
        let selected = selectedScope == scope
        return Button {
            selectedScope = scope
        } label: {
            HStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.system(size: 11.5))
                    .foregroundStyle(isDropTargeted ? AnyShapeStyle(Color.accentColor) : (selected ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary)))
                    .frame(width: 16)
                Text(title)
                    .font(.system(size: 12.5, weight: selected ? .semibold : .regular))
                    .foregroundStyle(isDropTargeted ? AnyShapeStyle(Color.accentColor) : (selected ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary)))
                    .lineLimit(1)
                Spacer()
                Text("\(count)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6.5)
            .background(
                isDropTargeted
                    ? Color.accentColor.opacity(0.16)
                    : (selected ? Color.primary.opacity(0.09) : Color.clear),
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(isDropTargeted ? Color.accentColor.opacity(0.7) : Color.clear, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private func addFolderFromSidebar() {
        let trimmed = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let parentID = currentParentFolderID
        newFolderName = ""
        Task {
            if let folder = await appState.createBookmarkFolder(name: trimmed, parentID: parentID) {
                if let parentID {
                    expandedFolderIDs.insert(parentID)
                }
                selectedScope = .folder(folder.id)
            }
        }
    }
}

// MARK: - 左侧嵌套树节点（支持展开/收起 + 拖拽排序 + 拖入嵌套）

private struct BookmarkManagerTreeNode: View {
    @Bindable var appState: AppState
    let folder: BookmarkFolder
    let depth: Int
    @Binding var selectedScope: BookmarksManagerView.Scope
    @Binding var expandedFolderIDs: Set<UUID>
    let onCreateSubfolder: (UUID) -> Void
    let onRenameFolder: (BookmarkFolder) -> Void

    @State private var isDropTargeted = false
    @State private var isInsertBeforeTargeted = false

    private var children: [BookmarkFolder] {
        appState.childBookmarkFolders(of: folder.id)
    }

    private var isExpanded: Bool {
        expandedFolderIDs.contains(folder.id)
    }

    private var isSelected: Bool {
        selectedScope == .folder(folder.id)
    }

    private var recursiveCount: Int {
        appState.bookmarksRecursively(inFolder: folder.id).count
    }

    private var pendingCount: Int {
        appState.pendingHunkCount(inFolder: folder.id)
    }

    var body: some View {
        VStack(spacing: 1) {
            // 上方细条：拖拽其他分组到此可直接排序到当前分组之前
            ZStack {
                Color.clear.frame(height: 3)
                if isInsertBeforeTargeted {
                    Capsule()
                        .fill(Color.accentColor)
                        .frame(height: 2)
                        .padding(.leading, CGFloat(depth) * 14 + 10)
                        .padding(.trailing, 8)
                }
            }
            .contentShape(Rectangle())
            .dropDestination(for: String.self) { items, _ in
                guard let payload = items.first else { return false }
                return appState.handleBookmarkDrop(payload: payload, beforeFolderID: folder.id)
            } isTargeted: { targeted in
                isInsertBeforeTargeted = targeted
            }

            HStack(spacing: 4) {
                if !children.isEmpty {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .frame(width: 14, height: 18)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            withAnimation(.easeOut(duration: 0.14)) {
                                if isExpanded {
                                    expandedFolderIDs.remove(folder.id)
                                } else {
                                    expandedFolderIDs.insert(folder.id)
                                }
                            }
                        }
                } else {
                    Spacer().frame(width: 14)
                }

                Group {
                    HStack(spacing: 6) {
                        Image(systemName: isDropTargeted ? "folder.fill.badge.plus" : (children.isEmpty ? "folder" : "folder.fill"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(
                                isDropTargeted
                                    ? AnyShapeStyle(Color.accentColor)
                                    : (isSelected ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                            )
                            .frame(width: 15)

                        Text(folder.name)
                            .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                            .foregroundStyle(
                                isDropTargeted
                                    ? AnyShapeStyle(Color.accentColor)
                                    : (isSelected ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                            )
                            .lineLimit(1)

                        if pendingCount > 0 {
                            Circle()
                                .fill(Color.orange)
                                .frame(width: 5, height: 5)
                        }

                        Spacer()

                        Text("\(recursiveCount)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .onTapGesture {
                    selectedScope = .folder(folder.id)
                }
            }
            .padding(.leading, CGFloat(depth) * 14 + 6)
            .padding(.trailing, 10)
            .padding(.vertical, 5.5)
            .background(
                isDropTargeted
                    ? Color.accentColor.opacity(0.16)
                    : (isSelected ? Color.primary.opacity(0.09) : Color.clear),
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(isDropTargeted ? Color.accentColor.opacity(0.7) : Color.clear, lineWidth: 1)
            )
            .draggable(BookmarkDragPayload.folder(folder.id).rawValue) {
                HStack(spacing: 5) {
                    Image(systemName: "folder.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.accentColor)
                    Text(folder.name)
                        .font(.system(size: 12, weight: .medium))
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(.ultraThickMaterial, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .dropDestination(for: String.self) { items, _ in
                guard let payload = items.first else { return false }
                let ok = appState.handleBookmarkDrop(payload: payload, ontoFolderID: folder.id)
                if ok {
                    expandedFolderIDs.insert(folder.id)
                }
                return ok
            } isTargeted: { targeted in
                isDropTargeted = targeted
            }
            .contextMenu {
                Button("在此新建子分组…") {
                    onCreateSubfolder(folder.id)
                }
                Button("重命名分组…") {
                    onRenameFolder(folder)
                }
                if folder.parentID != nil {
                    Button("移至书签栏顶层") {
                        Task { await appState.moveBookmarkFolder(id: folder.id, toParentID: nil) }
                    }
                }
                Button("上移 / 左移") {
                    Task { await appState.reorderBookmarkFolder(id: folder.id, offset: -1) }
                }
                Button("下移 / 右移") {
                    Task { await appState.reorderBookmarkFolder(id: folder.id, offset: 1) }
                }
                Divider()
                Button(
                    folder.parentID == nil ? "删除分组（保留内容到顶层）" : "删除子分组（保留内容到上级）",
                    role: .destructive
                ) {
                    if selectedScope == .folder(folder.id) {
                        selectedScope = folder.parentID.map { .folder($0) } ?? .topLevel
                    }
                    Task { await appState.deleteBookmarkFolder(id: folder.id, keepEntriesAtTopLevel: true) }
                }
            }

            if isExpanded && depth < 8 {
                ForEach(children) { child in
                    BookmarkManagerTreeNode(
                        appState: appState,
                        folder: child,
                        depth: depth + 1,
                        selectedScope: $selectedScope,
                        expandedFolderIDs: $expandedFolderIDs,
                        onCreateSubfolder: onCreateSubfolder,
                        onRenameFolder: onRenameFolder
                    )
                }
            }
        }
    }
}

// MARK: - 右侧子分组卡片（点击进入 + 拖入嵌套 + 拖拽移动）

private struct BookmarkManagerSubfolderRow: View {
    @Bindable var appState: AppState
    let folder: BookmarkFolder
    let onOpen: () -> Void
    let onCreateSubfolder: () -> Void
    let onRename: () -> Void
    let onDelete: () -> Void

    @State private var isDropTargeted = false

    private var childFolderCount: Int {
        appState.childBookmarkFolders(of: folder.id).count
    }

    private var directEntryCount: Int {
        appState.bookmarks(inFolder: folder.id).count
    }

    private var totalEntryCount: Int {
        appState.bookmarksRecursively(inFolder: folder.id).count
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: isDropTargeted ? "folder.fill.badge.plus" : "folder.fill")
                .font(.system(size: 14))
                .foregroundStyle(isDropTargeted ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 2) {
                Text(folder.name)
                    .font(.system(size: 13.5, weight: .medium))
                Text(
                    childFolderCount > 0
                        ? "\(childFolderCount) 个子分组 · 共 \(totalEntryCount) 条书签"
                        : "\(directEntryCount) 条书签"
                )
                .font(.caption)
                .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: onOpen)

            Spacer()

            Menu {
                Button("书签栏顶层") {
                    Task { await appState.moveBookmarkFolder(id: folder.id, toParentID: nil) }
                }
                Divider()
                ForEach(appState.flattenedBookmarkFolders(excluding: folder.id)) { item in
                    Button(item.indentedLabel) {
                        Task { await appState.moveBookmarkFolder(id: folder.id, toParentID: item.folder.id) }
                    }
                }
            } label: {
                Text("移动到")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            Button("进入", action: onOpen)
                .buttonStyle(.bordered)
                .controlSize(.small)

            Button(action: onCreateSubfolder) {
                Image(systemName: "folder.badge.plus")
                    .font(.system(size: 11.5))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("在此新建子分组")

            Button(action: onRename) {
                Image(systemName: "pencil")
                    .font(.system(size: 11.5))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("重命名分组")

            Button(role: .destructive, action: onDelete) {
                Image(systemName: "trash")
                    .font(.system(size: 11.5))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("删除分组（保留内部书签到上级）")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            isDropTargeted ? Color.accentColor.opacity(0.14) : HarnessTheme.subtleChip,
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isDropTargeted ? Color.accentColor.opacity(0.7) : Color.clear, lineWidth: 1.2)
        )
        .draggable(BookmarkDragPayload.folder(folder.id).rawValue) {
            HStack(spacing: 5) {
                Image(systemName: "folder.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.accentColor)
                Text(folder.name)
                    .font(.system(size: 12, weight: .medium))
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(.ultraThickMaterial, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .dropDestination(for: String.self) { items, _ in
            guard let payload = items.first else { return false }
            return appState.handleBookmarkDrop(payload: payload, ontoFolderID: folder.id)
        } isTargeted: { targeted in
            isDropTargeted = targeted
        }
    }
}

// MARK: - 右侧书签条目行（拖拽排序 + 拖入任意左侧/右侧分组）

private struct BookmarkManagerEntryRow: View {
    @Bindable var appState: AppState
    let entry: BookmarkEntry
    let onRename: () -> Void

    @State private var isDropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            if isDropTargeted {
                Capsule()
                    .fill(Color.accentColor)
                    .frame(height: 2.5)
                    .padding(.horizontal, 6)
                    .padding(.bottom, 4)
            }

            HStack(spacing: 12) {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.quaternary)

                Image(systemName: iconName)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(width: 20)

                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.title)
                        .font(.system(size: 13.5, weight: .medium))
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    appState.openBookmarkEntry(entry)
                }

                Spacer()

                // 直接切换所属书签分组（支持多级缩进路径）
                Picker("", selection: Binding(
                    get: { entry.folderID },
                    set: { newFolderID in
                        Task { await appState.moveBookmarkEntry(entry.id, toFolderID: newFolderID) }
                    }
                )) {
                    Text("书签栏顶层").tag(UUID?.none)
                    ForEach(appState.flattenedBookmarkFolders()) { item in
                        Text(item.indentedLabel).tag(Optional(item.folder.id))
                    }
                }
                .labelsHidden()
                .frame(width: 148)
                .controlSize(.small)

                Button("打开") {
                    appState.openBookmarkEntry(entry)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button(action: onRename) {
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
            .draggable(BookmarkDragPayload.entry(entry.id).rawValue) {
                HStack(spacing: 5) {
                    Image(systemName: iconName)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color.accentColor)
                    Text(entry.title)
                        .font(.system(size: 12, weight: .medium))
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(.ultraThickMaterial, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
        }
        .dropDestination(for: String.self) { items, _ in
            guard let payload = items.first else { return false }
            return appState.handleBookmarkDrop(payload: payload, beforeEntryID: entry.id)
        } isTargeted: { targeted in
            isDropTargeted = targeted
        }
    }

    private var iconName: String {
        switch entry.target {
        case .anchor: return "lock.doc"
        case .dynamicView: return "sparkles"
        }
    }

    private var subtitle: String {
        let typeLabel: String
        switch entry.target {
        case .anchor: typeLabel = "受保护笔记"
        case .dynamicView: typeLabel = "AI 视图"
        }
        let folderLabel = entry.folderID.map { appState.folderPathLabel(for: $0) } ?? "书签栏顶层"
        return "\(typeLabel) · \(folderLabel)"
    }
}
