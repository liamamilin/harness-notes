import AppKit
import Foundation
import HarnessCore
import Observation

extension AppState {
    // MARK: - 书签分组与书签收藏完整管理

    func triggerBookmarkPopover() {
        if canBookmarkCurrentTab {
            showBookmarkPopover.toggle()
        } else {
            showToast("写点内容或打开一篇笔记 / AI 视图后再按 ⌘D 收藏")
        }
    }

    @discardableResult
    func createBookmarkFolder(name: String, parentID: UUID? = nil) async -> BookmarkFolder? {
        guard let bookmarkStore else { return nil }
        do {
            let (folder, snapshot) = try await bookmarkStore.createFolder(name: name, parentID: parentID)
            bookmarkFolders = snapshot.folders
            bookmarkEntries = snapshot.entries
            if let parentID {
                let parentName = bookmarkFolders.first { $0.id == parentID }?.name ?? "父分组"
                showToast("已在「\(parentName)」下新建子分组「\(folder.name)」")
            } else {
                showToast("已新建书签分组「\(folder.name)」")
            }
            return folder
        } catch {
            lastErrorMessage = "新建书签分组失败：\(error.localizedDescription)"
            return nil
        }
    }

    func moveBookmarkFolder(id: UUID, toParentID parentID: UUID?) async {
        guard let bookmarkStore else { return }
        guard canMoveBookmarkFolder(id, toParent: parentID) else {
            showToast("不能将分组拖入自身或其子分组内")
            return
        }
        let folderName = bookmarkFolders.first { $0.id == id }?.name ?? "分组"
        do {
            let snapshot = try await bookmarkStore.moveFolder(id: id, toParentID: parentID)
            bookmarkFolders = snapshot.folders
            bookmarkEntries = snapshot.entries
            let destLabel = parentID.map { folderPathLabel(for: $0) } ?? "书签栏顶层"
            showToast("已将「\(folderName)」移至「\(destLabel)」")
        } catch {
            lastErrorMessage = "移动分组失败：\(error.localizedDescription)"
        }
    }

    func reorderBookmarkFolder(id: UUID, beforeFolderID targetID: UUID) async {
        guard let bookmarkStore, id != targetID else { return }
        if let targetParent = bookmarkFolders.first(where: { $0.id == targetID })?.parentID,
           !canMoveBookmarkFolder(id, toParent: targetParent) {
            showToast("不能将分组移入自身或其子分组内")
            return
        }
        do {
            let snapshot = try await bookmarkStore.reorderFolder(id: id, beforeFolderID: targetID)
            bookmarkFolders = snapshot.folders
            bookmarkEntries = snapshot.entries
        } catch {
            lastErrorMessage = "调整分组顺序失败：\(error.localizedDescription)"
        }
    }

    func reorderBookmarkEntry(id: UUID, beforeEntryID targetID: UUID) async {
        guard let bookmarkStore, id != targetID else { return }
        do {
            let snapshot = try await bookmarkStore.reorderEntry(id: id, beforeEntryID: targetID)
            bookmarkFolders = snapshot.folders
            bookmarkEntries = snapshot.entries
        } catch {
            lastErrorMessage = "调整书签顺序失败：\(error.localizedDescription)"
        }
    }

    /// 统一处理拖拽落入某个分组（或 `nil` = 书签栏顶层）
    @discardableResult
    func handleBookmarkDrop(payload raw: String, ontoFolderID targetFolderID: UUID?) -> Bool {
        guard let item = BookmarkDragPayload(rawValue: raw) else { return false }
        switch item {
        case .entry(let entryID):
            Task { await moveBookmarkEntry(entryID, toFolderID: targetFolderID) }
            return true
        case .folder(let folderID):
            if folderID == targetFolderID { return false }
            guard canMoveBookmarkFolder(folderID, toParent: targetFolderID) else {
                showToast("不能将分组拖入自身或其子分组内")
                return false
            }
            Task { await moveBookmarkFolder(id: folderID, toParentID: targetFolderID) }
            return true
        }
    }

    /// 统一处理拖拽到某个分组前的排序槽位
    @discardableResult
    func handleBookmarkDrop(payload raw: String, beforeFolderID targetID: UUID) -> Bool {
        guard let item = BookmarkDragPayload(rawValue: raw) else { return false }
        switch item {
        case .folder(let folderID):
            guard folderID != targetID else { return false }
            Task { await reorderBookmarkFolder(id: folderID, beforeFolderID: targetID) }
            return true
        case .entry(let entryID):
            let parentID = bookmarkFolders.first { $0.id == targetID }?.parentID
            Task { await moveBookmarkEntry(entryID, toFolderID: parentID) }
            return true
        }
    }

    /// 统一处理拖拽到某条书签前的排序槽位
    @discardableResult
    func handleBookmarkDrop(payload raw: String, beforeEntryID targetID: UUID) -> Bool {
        guard let item = BookmarkDragPayload(rawValue: raw) else { return false }
        switch item {
        case .entry(let entryID):
            guard entryID != targetID else { return false }
            Task { await reorderBookmarkEntry(id: entryID, beforeEntryID: targetID) }
            return true
        case .folder(let folderID):
            let destFolderID = bookmarkEntries.first { $0.id == targetID }?.folderID
            guard canMoveBookmarkFolder(folderID, toParent: destFolderID) else { return false }
            Task { await moveBookmarkFolder(id: folderID, toParentID: destFolderID) }
            return true
        }
    }

    func renameBookmarkFolder(id: UUID, newName: String) async {
        guard let bookmarkStore else { return }
        do {
            let snapshot = try await bookmarkStore.renameFolder(id: id, newName: newName)
            bookmarkFolders = snapshot.folders
            bookmarkEntries = snapshot.entries
            showToast("已重命名书签分组")
        } catch {
            lastErrorMessage = "重命名分组失败：\(error.localizedDescription)"
        }
    }

    func deleteBookmarkFolder(id: UUID, keepEntriesAtTopLevel: Bool = true) async {
        guard let bookmarkStore else { return }
        do {
            let snapshot = try await bookmarkStore.deleteFolder(id: id, keepEntriesAtTopLevel: keepEntriesAtTopLevel)
            bookmarkFolders = snapshot.folders
            bookmarkEntries = snapshot.entries
            showToast("已删除书签分组（原文档不受影响）")
        } catch {
            lastErrorMessage = "删除分组失败：\(error.localizedDescription)"
        }
    }

    func reorderBookmarkFolder(id: UUID, offset: Int) async {
        guard let bookmarkStore else { return }
        do {
            let snapshot = try await bookmarkStore.reorderFolder(id: id, offset: offset)
            bookmarkFolders = snapshot.folders
            bookmarkEntries = snapshot.entries
        } catch {
            lastErrorMessage = "调整分组顺序失败：\(error.localizedDescription)"
        }
    }

    func upsertBookmark(title: String, target: BookmarkEntry.Target, folderID: UUID?) async {
        guard let bookmarkStore else { return }
        do {
            let snapshot = try await bookmarkStore.upsertEntry(title: title, target: target, folderID: folderID)
            bookmarkFolders = snapshot.folders
            bookmarkEntries = snapshot.entries
        } catch {
            lastErrorMessage = "保存书签失败：\(error.localizedDescription)"
        }
    }

    /// Chrome 风格收藏当前页到书签栏或指定书签分组（若是未保存的写作草稿，自动固化为锁定锚点再收藏）
    func bookmarkCurrentPage(title: String, folderID: UUID?) async {
        let finalTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? suggestedBookmarkTitleForCurrentTab
            : title.trimmingCharacters(in: .whitespacesAndNewlines)

        let folderLabel = folderID.map { folderPathLabel(for: $0) } ?? "书签栏顶层"

        switch activeTab?.kind {
        case .anchor(let id):
            await upsertBookmark(title: finalTitle, target: .anchor(id), folderID: folderID)
            showToast("已收藏到「\(folderLabel)」")

        case .dynamicView(let id):
            await upsertBookmark(title: finalTitle, target: .dynamicView(id), folderID: folderID)
            showToast("已收藏动态视图到「\(folderLabel)」")

        case .write:
            let content = currentWritingDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !content.isEmpty, let anchorStore else { return }
            let markdown = content.hasPrefix("# ") ? content : "# \(finalTitle)\n\n\(content)"
            do {
                let doc = try await anchorStore.createAnchor(title: finalTitle, markdown: markdown, isLocked: true)
                anchors = try await anchorStore.listAnchors()
                anchorContents[doc.id] = markdown
                updateDraft("", forTab: activeTabID)
                await upsertBookmark(title: finalTitle, target: .anchor(doc.id), folderID: folderID)
                openAnchorTab(doc)
                showToast("已存为受保护笔记并收藏到「\(folderLabel)」")
            } catch {
                lastErrorMessage = "收藏失败：\(error.localizedDescription)"
            }

        default:
            break
        }
    }

    func removeBookmarkEntry(_ id: UUID) async {
        guard let bookmarkStore else { return }
        do {
            let snapshot = try await bookmarkStore.removeEntry(id: id)
            bookmarkFolders = snapshot.folders
            bookmarkEntries = snapshot.entries
            showToast("已移出书签")
        } catch {
            lastErrorMessage = "移出书签失败：\(error.localizedDescription)"
        }
    }

    func moveBookmarkEntry(_ id: UUID, toFolderID folderID: UUID?) async {
        guard let bookmarkStore else { return }
        do {
            let snapshot = try await bookmarkStore.moveEntry(id: id, toFolderID: folderID)
            bookmarkFolders = snapshot.folders
            bookmarkEntries = snapshot.entries
            let label = folderID.map { folderPathLabel(for: $0) } ?? "书签栏顶层"
            showToast("已移动到「\(label)」")
        } catch {
            lastErrorMessage = "移动书签失败：\(error.localizedDescription)"
        }
    }

    func renameBookmarkEntry(_ id: UUID, newTitle: String, silent: Bool = false) async {
        guard let bookmarkStore else { return }
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if bookmarkEntries.first(where: { $0.id == id })?.title == trimmed { return }
        do {
            let snapshot = try await bookmarkStore.renameEntry(id: id, newTitle: newTitle)
            bookmarkFolders = snapshot.folders
            bookmarkEntries = snapshot.entries
            if !silent { showToast("已更新书签名称") }
        } catch {
            lastErrorMessage = "重命名书签失败：\(error.localizedDescription)"
        }
    }

    func openBookmarkEntry(_ entry: BookmarkEntry) {
        switch entry.target {
        case .anchor(let id):
            if let anchor = anchors.first(where: { $0.id == id }) {
                openAnchorTab(anchor)
            }
        case .dynamicView(let id):
            if let view = savedViews.first(where: { $0.id == id }) {
                openDynamicViewTab(view)
            }
        }
    }

    func revealAnchorInFinder(_ anchorID: UUID) {
        guard let doc = anchors.first(where: { $0.id == anchorID }) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: doc.filePath)])
    }
}
