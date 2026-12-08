import AppKit
import HarnessCore
import SwiftUI

/// 精炼 2 层顶栏浏览器隐喻壳：
/// - 第 1 层（38pt，与红黄绿窗口按钮水平齐平）：多标签页 + 唯一 `+` 写作入口 + ⌘K + Ollama + Quick Capture + AI 交互
/// - 第 2 层（28pt）：纯粹的书签栏（原始流 + 书签分组菜单 + 顶层置顶书签 + Chrome 式 ☆ 收藏弹窗 + 所有书签管理）
struct RootShellView: View {
    @Bindable var appState: AppState
    @Environment(\.openSettings) private var openSettings

    @State private var renamingAnchorID: UUID?
    @State private var renameDraft: String = ""
    @State private var deletingAnchorID: UUID?

    @State private var creatingFolderDialog: Bool = false
    @State private var creatingFolderParentID: UUID? = nil
    @State private var newFolderDraft: String = ""
    @State private var renamingFolder: BookmarkFolder?
    @State private var renameFolderDraft: String = ""
    @State private var isTopLevelBarDropTargeted: Bool = false

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                if !appState.isZenMode {
                    topTabAndActionRow
                    bookmarksBar
                    Rectangle().fill(HarnessTheme.hairline).frame(height: 1)
                } else {
                    zenTopSpacerBar
                }

                HSplitView {
                    mainViewport
                        .frame(minWidth: 560, maxWidth: .infinity, maxHeight: .infinity)
                        .overlay {
                            // Agent 刚刚操作该页面时短暂亮起克制的发光边框（仿 Chrome Auto Browse 视觉引导）
                            if appState.agentHighlightedTabID == appState.activeTabID {
                                Rectangle()
                                    .strokeBorder(Color.accentColor.opacity(0.55), lineWidth: 2)
                                    .allowsHitTesting(false)
                                    .transition(.opacity)
                            }
                        }
                        .animation(.easeInOut(duration: 0.25), value: appState.agentHighlightedTabID)

                    if appState.isAISidePanelEffectivelyVisible {
                        AISidePanelView(appState: appState)
                            .frame(minWidth: 290, idealWidth: 340, maxWidth: 440, maxHeight: .infinity)
                    }
                }
            }
            .ignoresSafeArea(.container, edges: .top)

            if appState.showCommandPalette {
                CommandPaletteView(appState: appState)
                    .transition(.opacity)
                    .zIndex(20)
            }

            if let toast = appState.toastMessage {
                Text(toast)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(.ultraThickMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(.primary.opacity(0.1), lineWidth: 0.8))
                    .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
                    .padding(.bottom, 20)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(30)
            }
        }
        .background(WindowChromeConfigurator())
        .animation(.easeOut(duration: 0.16), value: appState.showCommandPalette)
        .animation(.easeOut(duration: 0.2), value: appState.toastMessage)
        .background(HarnessTheme.toolbarBackground)
        // 新建书签分组 / 子分组弹窗
        .alert(
            creatingFolderParentID == nil ? "新建书签分组" : "新建子分组",
            isPresented: $creatingFolderDialog
        ) {
            TextField("如：项目 / 大模型 / 阅读", text: $newFolderDraft)
            Button("取消", role: .cancel) {
                newFolderDraft = ""
                creatingFolderParentID = nil
            }
            Button("创建") {
                let name = newFolderDraft
                let parentID = creatingFolderParentID
                newFolderDraft = ""
                creatingFolderParentID = nil
                Task { _ = await appState.createBookmarkFolder(name: name, parentID: parentID) }
            }
        } message: {
            if let parentID = creatingFolderParentID {
                Text("将在「\(appState.folderPathLabel(for: parentID))」下创建子分组，不会改变底层文件存储结构。")
            } else {
                Text("书签分组支持多级嵌套与拖拽排序，仅用于组织快捷入口，不会改变底层文件存储结构。")
            }
        }
        // 重命名书签分组弹窗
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
        // 重命名笔记弹窗
        .alert("重命名笔记", isPresented: Binding(
            get: { renamingAnchorID != nil },
            set: { if !$0 { renamingAnchorID = nil } }
        )) {
            TextField("输入新标题", text: $renameDraft)
            Button("取消", role: .cancel) { renamingAnchorID = nil }
            Button("保存") {
                if let id = renamingAnchorID {
                    let title = renameDraft
                    renamingAnchorID = nil
                    Task { await appState.renameAnchor(anchorID: id, newTitle: title) }
                }
            }
        } message: {
            Text("将同步更新文档首行标题、标签页标题及对应书签名称。")
        }
        // 删除笔记确认弹窗
        .alert("删除这篇笔记？", isPresented: Binding(
            get: { deletingAnchorID != nil },
            set: { if !$0 { deletingAnchorID = nil } }
        )) {
            Button("取消", role: .cancel) { deletingAnchorID = nil }
            Button("删除", role: .destructive) {
                if let id = deletingAnchorID {
                    deletingAnchorID = nil
                    Task { await appState.deleteAnchor(anchorID: id) }
                }
            }
        } message: {
            Text("该笔记文件及其待审修改建议将被移除；历史随记不会受影响。")
        }
        .alert("操作提示", isPresented: Binding(
            get: { appState.lastErrorMessage != nil },
            set: { if !$0 { appState.lastErrorMessage = nil } }
        )) {
            Button("知道了", role: .cancel) { appState.lastErrorMessage = nil }
        } message: {
            Text(appState.lastErrorMessage ?? "")
        }
    }

    // MARK: - 纯净写作模式极简顶栏（仅保留红黄绿按钮留白与退出按钮）

    private var zenTopSpacerBar: some View {
        HStack {
            Spacer()
            Button {
                appState.toggleZenMode()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                        .font(.system(size: 10))
                    Text("退出纯净模式 ⌘⇧\\")
                        .font(.system(size: 11))
                }
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 9)
                .padding(.vertical, 3.5)
                .background(Color.primary.opacity(0.05), in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.trailing, 14)
        }
        .frame(height: 34)
        .background(HarnessTheme.paperBackground)
    }

    // MARK: - 第 1 层：多标签页 + 唯一新建写作 `+` 入口

    private var topTabAndActionRow: some View {
        HStack(spacing: 6) {
            Spacer().frame(width: 74)

            ScrollViewReader { tabProxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 2) {
                        ForEach(appState.tabs) { tab in
                            BrowserTabItem(
                                tab: tab,
                                isActive: tab.id == appState.activeTabID,
                                isAgentHighlighted: tab.id == appState.agentHighlightedTabID,
                                pendingDiffCount: pendingBadgeCount(for: tab),
                                canClose: appState.tabs.count > 1,
                                onSelect: { appState.selectTab(tab.id) },
                                onClose: { appState.closeTab(tab.id) }
                            )
                            .id(tab.id)
                            .contextMenu {
                                Button("新建写作标签 (⌘T)") {
                                    appState.openNewStreamTab()
                                }
                                if appState.canReopenClosedTab {
                                    Button("重新打开关闭的标签页 (⌘⇧T)") {
                                        appState.reopenLastClosedTab()
                                    }
                                }
                                if case .anchor(let anchorID) = tab.kind {
                                    Button("收藏到书签分组 (⌘D)") {
                                        appState.selectTab(tab.id)
                                        appState.triggerBookmarkPopover()
                                    }
                                    Button("重命名笔记…") {
                                        beginRenameAnchor(anchorID: anchorID)
                                    }
                                    Button("在 Finder 中显示") {
                                        appState.revealAnchorInFinder(anchorID)
                                    }
                                } else if case .dynamicView = tab.kind {
                                    Button("收藏到书签分组 (⌘D)") {
                                        appState.selectTab(tab.id)
                                        appState.triggerBookmarkPopover()
                                    }
                                } else if case .externalFile(let path) = tab.kind {
                                    Button("在 Finder 中显示") {
                                        appState.revealExternalFileInFinder(path: path)
                                    }
                                    Button("从磁盘重新加载") {
                                        appState.reloadExternalFile(path: path)
                                    }
                                }
                                if appState.tabs.count > 1 {
                                    Divider()
                                    Button("关闭其他标签页") {
                                        appState.closeOtherTabs(keeping: tab.id)
                                    }
                                    Button("关闭标签页 (⌘W)") {
                                        appState.closeTab(tab.id)
                                    }
                                }
                            }
                        }

                        Button {
                            appState.openNewStreamTab()
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .frame(width: 24, height: 24)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("新建纯净写作页 (⌘T)")
                        .padding(.leading, 2)
                    }
                    .padding(.top, 5)
                }
                .onChange(of: appState.activeTabID) { _, newID in
                    withAnimation(.easeOut(duration: 0.15)) {
                        tabProxy.scrollTo(newID, anchor: .center)
                    }
                }
            }

            Spacer(minLength: 10)

            Button {
                appState.toggleCommandPalette()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 10.5))
                    Text("搜索 / 提问")
                        .font(.system(size: 11.5))
                    Text("⌘K")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(.plain)
            .help("搜索笔记、跳转书签或生成 AI 视图 (⌘K)")

            ollamaMenu

            Button {
                QuickCaptureController.shared.toggle()
            } label: {
                Image(systemName: "bolt")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .help("全局快速记录浮窗 (⌥⇧Space)")

            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    appState.toggleAISidePanelConsideringSuggestionsRail()
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "sidebar.right")
                        .font(.system(size: 11.5))
                    Text("AI 助手")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(appState.isAISidePanelEffectivelyVisible ? .primary : .secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    appState.isAISidePanelEffectivelyVisible ? Color.primary.opacity(0.09) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
            }
            .buttonStyle(.plain)
            .help("展开/收起右侧 AI 助手 (⌘\\)")
            .padding(.trailing, 10)
        }
        .frame(height: 38)
        .background(HarnessTheme.tabBarBackground)
    }

    // MARK: - 第 2 层：纯粹的浏览器式书签栏（分组下拉 + 置顶书签 + ☆ 收藏弹窗 + 书签管理）

    private var bookmarksBar: some View {
        HStack(spacing: 8) {
            Button {
                appState.openRawArchiveTab()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "tray.full")
                        .font(.system(size: 10.5))
                    Text(appState.entries.isEmpty ? "随记" : "随记 · \(appState.entries.count)")
                        .font(.system(size: 11.5))
                }
                .foregroundStyle(appState.activeTab?.kind == .rawArchive ? .primary : .secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2.5)
                .background(
                    appState.activeTab?.kind == .rawArchive ? Color.primary.opacity(0.08) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                )
            }
            .buttonStyle(.plain)

            Button {
                appState.openGardeningHubTab()
            } label: {
                HStack(spacing: 4) {
                    if appState.isGardeningRunning {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "sparkles")
                            .font(.system(size: 10.5))
                    }
                    Text("整理")
                        .font(.system(size: 11.5))
                    if appState.unreadInsightCount > 0 {
                        Circle()
                            .fill(Color.orange)
                            .frame(width: 5.5, height: 5.5)
                    }
                }
                .foregroundStyle(appState.activeTab?.kind == .gardeningHub ? .primary : .secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2.5)
                .background(
                    appState.activeTab?.kind == .gardeningHub ? Color.primary.opacity(0.08) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                )
            }
            .buttonStyle(.plain)
            .help("打开 AI 整理：查看自动主题、思考提醒与整理记录")

            Divider().frame(height: 12).opacity(0.4)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    // 1. 顶层书签分组（支持嵌套级联子菜单 + 拖拽排序 + 拖入嵌套）
                    ForEach(appState.topLevelBookmarkFolders) { folder in
                        BookmarkFolderBarItem(
                            appState: appState,
                            folder: folder,
                            onCreateSubfolder: { parentID in
                                creatingFolderParentID = parentID
                                newFolderDraft = ""
                                creatingFolderDialog = true
                            },
                            onRenameFolder: { target in
                                renamingFolder = target
                                renameFolderDraft = target.name
                            }
                        )
                    }

                    // 2. 直接置顶在书签栏顶层的单个书签（支持拖拽排序与拖入分组）
                    ForEach(appState.topLevelBookmarks) { entry in
                        BookmarkEntryButton(
                            entry: entry,
                            pendingCount: pendingCountForEntry(entry),
                            isSelected: isEntryActive(entry),
                            onSelect: { appState.openBookmarkEntry(entry) },
                            onDropPayload: { payload in
                                appState.handleBookmarkDrop(payload: payload, beforeEntryID: entry.id)
                            }
                        )
                        .contextMenu {
                            bookmarkEntryContextMenu(entry)
                        }
                    }

                    // 3. 尾部拖拽区：拖入任意书签或子分组即可置顶到书签栏顶层
                    ZStack(alignment: .leading) {
                        Color.clear
                            .frame(width: 44, height: 22)
                        if isTopLevelBarDropTargeted {
                            Text("松手置顶")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .strokeBorder(Color.accentColor.opacity(0.6), lineWidth: 1)
                                )
                        }
                    }
                    .fixedSize()
                    .dropDestination(for: String.self) { items, _ in
                        guard let payload = items.first else { return false }
                        return appState.handleBookmarkDrop(payload: payload, ontoFolderID: nil)
                    } isTargeted: { targeted in
                        isTopLevelBarDropTargeted = targeted
                    }
                }
                .frame(height: 22)
            }
            .frame(height: 22)
            .contextMenu {
                Button("新建书签分组…") {
                    creatingFolderParentID = nil
                    newFolderDraft = ""
                    creatingFolderDialog = true
                }
                Button("打开书签管理器") {
                    appState.openBookmarksManagerTab()
                }
            }

            Spacer(minLength: 8)

            // Chrome 风格 ☆/★ 收藏按钮（⌘D）：打开弹窗把当前页收藏到任意书签分组
            Button {
                appState.triggerBookmarkPopover()
            } label: {
                HStack(spacing: 3.5) {
                    Image(systemName: appState.isCurrentTabBookmarked ? "star.fill" : "star")
                        .font(.system(size: 11))
                        .foregroundStyle(appState.isCurrentTabBookmarked ? .orange : .secondary)
                    if !appState.isCurrentTabBookmarked && appState.canBookmarkCurrentTab {
                        Text("收藏")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 2.5)
                .background(
                    appState.showBookmarkPopover ? Color.primary.opacity(0.08) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                )
            }
            .buttonStyle(.plain)
            .opacity(appState.canBookmarkCurrentTab ? 1.0 : 0.35)
            .help("收藏当前笔记到书签栏或指定分组 (⌘D)")
            .popover(isPresented: $appState.showBookmarkPopover, arrowEdge: .bottom) {
                BookmarkEditorPopover(appState: appState, isPresented: $appState.showBookmarkPopover)
            }

            // 最右侧：「所有书签 ▾」（对应 Chrome 最右侧「所有书签」）
            Menu {
                Button("新建书签分组…") {
                    creatingFolderParentID = nil
                    newFolderDraft = ""
                    creatingFolderDialog = true
                }
                Button("书签管理器…") {
                    appState.openBookmarksManagerTab()
                }
                Divider()
                Section("受保护笔记 (\(appState.anchors.count))") {
                    if appState.anchors.isEmpty {
                        Text("暂无笔记（写完内容或生成视图后可存为笔记）")
                    } else {
                        ForEach(appState.anchors) { doc in
                            let count = appState.pendingHunkCount(forAnchor: doc.id)
                            Button {
                                appState.openAnchorTab(doc)
                            } label: {
                                Text(count > 0 ? "\(doc.title)（\(count) 处建议）" : doc.title)
                            }
                        }
                    }
                }
                Section("AI 视图 (\(appState.savedViews.count))") {
                    if appState.savedViews.isEmpty {
                        Text("暂无 AI 视图")
                    } else {
                        ForEach(appState.savedViews.prefix(8)) { view in
                            Button(view.query) {
                                appState.openDynamicViewTab(view)
                            }
                        }
                    }
                }
                Divider()
                Button("原位打开本地 Markdown 文件… (⌘O)") {
                    appState.openExternalMarkdownFileWithPanel()
                }
                Menu("导入 Markdown…") {
                    Button("导入为随记（文件或文件夹）…") {
                        appState.importMarkdownWithPanel(mode: .asRawEntries)
                    }
                    Button("导入为受保护笔记（自动建立书签分组）…") {
                        appState.importMarkdownWithPanel(mode: .asAnchors)
                    }
                }
                Button("AI 偏好设置") {
                    appState.openPolicyTab()
                }
                Button("加载示例数据") {
                    Task { await appState.loadDemoVault() }
                }
                Button("在 Finder 中打开笔记文件夹") {
                    appState.revealVaultInFinder()
                }
            } label: {
                HStack(spacing: 4) {
                    Text("所有书签")
                        .font(.system(size: 11.5))
                    if appState.totalPendingHunks > 0 {
                        Circle()
                            .fill(Color.orange)
                            .frame(width: 5.5, height: 5.5)
                    }
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                }
                .foregroundStyle(.secondary)
            }
            .menuStyle(.borderlessButton)
        }
        .padding(.horizontal, 14)
        .frame(height: 32)
        .background(HarnessTheme.toolbarBackground)
    }

    @ViewBuilder
    private func bookmarkEntryContextMenu(_ entry: BookmarkEntry) -> some View {
        Button("打开") {
            appState.openBookmarkEntry(entry)
        }
        Menu("移动到书签分组") {
            Button("书签栏顶层") {
                Task { await appState.moveBookmarkEntry(entry.id, toFolderID: nil) }
            }
            Divider()
            ForEach(appState.flattenedBookmarkFolders()) { item in
                Button(item.indentedLabel) {
                    Task { await appState.moveBookmarkEntry(entry.id, toFolderID: item.folder.id) }
                }
            }
        }
        if case .anchor(let anchorID) = entry.target {
            Button("重命名文档…") {
                beginRenameAnchor(anchorID: anchorID)
            }
            Button("在 Finder 中显示") {
                appState.revealAnchorInFinder(anchorID)
            }
        }
        Button("移出书签栏") {
            Task { await appState.removeBookmarkEntry(entry.id) }
        }
        if case .anchor(let anchorID) = entry.target {
            Divider()
            Button("删除笔记…", role: .destructive) {
                deletingAnchorID = anchorID
            }
        }
    }

    // MARK: - 主画布路由

    @ViewBuilder
    private var mainViewport: some View {
        switch appState.activeTab?.kind {
        case .write, .none:
            StreamComposerView(appState: appState, tabID: appState.activeTabID)
                .id(appState.activeTabID)
        case .rawArchive:
            RawArchiveView(appState: appState)
        case .dynamicView(let id):
            DynamicViewCanvas(appState: appState, viewID: id)
                .id(id)
        case .anchor(let id):
            AnchorReviewView(appState: appState, anchorID: id)
                .id(id)
        case .policy:
            PolicyConstitutionView(appState: appState)
        case .bookmarksManager:
            BookmarksManagerView(appState: appState)
        case .gardeningHub:
            GardeningHubView(appState: appState)
        case .externalFile(let path):
            ExternalFileEditorView(appState: appState, filePath: path)
                .id(path)
        }
    }

    // MARK: - 模型路由与向量状态菜单

    private var ollamaMenu: some View {
        Menu {
            Section("当前主力：\(appState.routerConfig.reasoningRoute.provider.displayName)") {
                Text("模型：\(appState.routerConfig.reasoningRoute.model)")
                Text("语义索引：\(appState.embeddedEntryCount)/\(appState.entries.count) 条随记")
            }

            Section("OpenCode Go（免费模型）") {
                Button {
                    appState.selectOpenCodeGoModel(OpenCodeGoProvider.autoFreeModel)
                } label: {
                    if appState.routerConfig.reasoningRoute.provider == .openCodeGo
                        && appState.routerConfig.reasoningRoute.model == OpenCodeGoProvider.autoFreeModel {
                        Label("自动优选免费模型 (auto-free)", systemImage: "checkmark")
                    } else {
                        Text("自动优选免费模型 (auto-free)")
                    }
                }

                ForEach(appState.openCodeGoFreeModels, id: \.self) { modelID in
                    Button {
                        appState.selectOpenCodeGoModel(modelID)
                    } label: {
                        if appState.routerConfig.reasoningRoute.provider == .openCodeGo
                            && appState.routerConfig.reasoningRoute.model == modelID {
                            Label(modelID, systemImage: "checkmark")
                        } else {
                            Text(modelID)
                        }
                    }
                }

                Button("刷新 OpenCode 免费模型列表") {
                    Task { await appState.refreshOpenCodeGoModels(showFeedback: true) }
                }
            }

            if !appState.availableModels.isEmpty {
                Section("切换本地 Ollama 模型") {
                    ForEach(appState.availableModels) { model in
                        Button {
                            appState.updateSelectedModel(model.name)
                        } label: {
                            if appState.routerConfig.reasoningRoute.provider == .ollama && model.name == appState.selectedModel {
                                Label(model.name, systemImage: "checkmark")
                            } else {
                                Text(model.name)
                            }
                        }
                    }
                }
            }

            Divider()
            Button("立即 AI 整理") {
                Task { await appState.runGardeningNow(trigger: "manual") }
            }
            Button("重新整理全部内容") {
                Task { await appState.rebuildCompiledKnowledgeNow() }
            }
            Button("模型与搜索设置 (⌘,)…") {
                appState.selectedSettingsTab = .models
                openSettings()
                NSApp.activate(ignoringOtherApps: true)
            }
            Button("补全语义索引") {
                Task { await appState.backfillEmbeddingsSilently(showCompletionToast: true) }
            }
            Button("刷新本地 Ollama 连接") {
                Task { await appState.refreshOllamaStatus() }
            }
            Button("重建搜索索引") {
                Task { await appState.rebuildIndex() }
            }
        } label: {
            HStack(spacing: 5) {
                Circle()
                    .fill(appState.isActiveReasoningReady ? Color.green.opacity(0.85) : Color.orange.opacity(0.85))
                    .frame(width: 6, height: 6)
                Text(appState.activeReasoningDisplayLabel)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .fixedSize(horizontal: true, vertical: false)
        }
        .menuStyle(.borderlessButton)
    }

    // MARK: - Helpers

    private func beginRenameAnchor(anchorID: UUID) {
        renameDraft = appState.anchors.first { $0.id == anchorID }?.title ?? ""
        renamingAnchorID = anchorID
    }

    private func pendingBadgeCount(for tab: BrowserTab) -> Int {
        if case .anchor(let id) = tab.kind {
            return appState.pendingHunkCount(forAnchor: id)
        }
        return 0
    }

    private func pendingCountForEntry(_ entry: BookmarkEntry) -> Int {
        if case .anchor(let id) = entry.target {
            return appState.pendingHunkCount(forAnchor: id)
        }
        return 0
    }

    private func isEntryActive(_ entry: BookmarkEntry) -> Bool {
        switch (entry.target, appState.activeTab?.kind) {
        case (.anchor(let a), .anchor(let b)): return a == b
        case (.dynamicView(let a), .dynamicView(let b)): return a == b
        default: return false
        }
    }
}

private extension BookmarkEntry.Target {
    var iconName: String {
        switch self {
        case .anchor: return "lock.doc"
        case .dynamicView: return "sparkles"
        }
    }
}

private struct WindowChromeConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            configure(window: view.window)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            configure(window: nsView.window)
        }
    }

    @MainActor
    private func configure(window: NSWindow?) {
        guard let window else { return }
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.styleMask.insert(.fullSizeContentView)
        window.isMovableByWindowBackground = false
    }
}

private struct BrowserTabItem: View {
    let tab: BrowserTab
    let isActive: Bool
    let isAgentHighlighted: Bool
    let pendingDiffCount: Int
    let canClose: Bool
    let onSelect: () -> Void
    let onClose: () -> Void

    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: isAgentHighlighted ? "sparkles" : tab.icon)
                .font(.system(size: 10.5))
                .foregroundStyle(
                    isAgentHighlighted
                        ? AnyShapeStyle(Color.accentColor)
                        : (isActive ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                )

            Text(tab.title)
                .font(.system(size: 11.5, weight: isActive ? .medium : .regular))
                .foregroundStyle(isActive ? .primary : .secondary)
                .lineLimit(1)
                .frame(maxWidth: 150, alignment: .leading)

            if pendingDiffCount > 0 {
                Circle()
                    .fill(Color.orange)
                    .frame(width: 6, height: 6)
            }

            if canClose {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 15, height: 15)
                }
                .buttonStyle(.plain)
                .opacity(hovering || isActive ? 0.8 : 0)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 6)
        .background(
            UnevenRoundedRectangle(
                topLeadingRadius: 8,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 0,
                topTrailingRadius: 8
            )
            .fill(isActive ? HarnessTheme.toolbarBackground : (hovering ? Color.primary.opacity(0.05) : Color.clear))
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .onHover { hovering = $0 }
    }
}

/// 书签栏文件夹项：
/// - 点击：弹出原生 NSMenu 多级级联子菜单（与 Chrome 一致，且不会吞掉拖拽手势）
/// - 拖动：拖拽整个文件夹重排 / 嵌套到别的文件夹
/// - 松手：接收书签或其他文件夹，放入此文件夹
private struct BookmarkFolderBarItem: View {
    @Bindable var appState: AppState
    let folder: BookmarkFolder
    let onCreateSubfolder: (UUID) -> Void
    let onRenameFolder: (BookmarkFolder) -> Void

    @State private var isDropTargeted = false
    @State private var isInsertBeforeTargeted = false

    private var pendingCount: Int {
        appState.pendingHunkCount(inFolder: folder.id)
    }

    private var hasSubfolders: Bool {
        !appState.childBookmarkFolders(of: folder.id).isEmpty
    }

    var body: some View {
        HStack(spacing: 0) {
            // 左侧细条拖拽排序槽：拖动其他分组到此可水平重排顺序
            ZStack {
                Color.clear
                if isInsertBeforeTargeted {
                    Capsule()
                        .fill(Color.accentColor)
                        .frame(width: 2.5, height: 16)
                }
            }
            .frame(width: 8, height: 22)
            .contentShape(Rectangle())
            .dropDestination(for: String.self) { items, _ in
                guard let payload = items.first else { return false }
                return appState.handleBookmarkDrop(payload: payload, beforeFolderID: folder.id)
            } isTargeted: { targeted in
                isInsertBeforeTargeted = targeted
            }

            HStack(spacing: 4.5) {
                Image(systemName: isDropTargeted ? "folder.fill.badge.plus" : (hasSubfolders ? "folder.fill" : "folder"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(isDropTargeted ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
                Text(folder.name)
                    .font(.system(size: 11.5, weight: isDropTargeted ? .medium : .regular))
                    .foregroundStyle(isDropTargeted ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
                    .lineLimit(1)
                if pendingCount > 0 {
                    Circle()
                        .fill(Color.orange)
                        .frame(width: 5.5, height: 5.5)
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 7.5, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(
                isDropTargeted ? Color.accentColor.opacity(0.16) : Color.clear,
                in: RoundedRectangle(cornerRadius: 5, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(isDropTargeted ? Color.accentColor.opacity(0.7) : Color.clear, lineWidth: 1)
            )
            .contentShape(Rectangle())
            .onTapGesture {
                BookmarkNSMenuPresenter.present(
                    appState: appState,
                    folder: folder,
                    onCreateSubfolder: onCreateSubfolder,
                    onRenameFolder: onRenameFolder
                )
            }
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
            .contextMenu {
                Button("在此新建子分组…") {
                    onCreateSubfolder(folder.id)
                }
                Button("重命名分组…") {
                    onRenameFolder(folder)
                }
                let moveTargets = appState.flattenedBookmarkFolders(excluding: folder.id)
                if !moveTargets.isEmpty {
                    Menu("移动到分组内") {
                        ForEach(moveTargets) { item in
                            Button(item.indentedLabel) {
                                Task { await appState.moveBookmarkFolder(id: folder.id, toParentID: item.folder.id) }
                            }
                        }
                    }
                }
                Button("左移") {
                    Task { await appState.reorderBookmarkFolder(id: folder.id, offset: -1) }
                }
                Button("右移") {
                    Task { await appState.reorderBookmarkFolder(id: folder.id, offset: 1) }
                }
                Divider()
                Button("打开书签管理器") {
                    appState.openBookmarksManagerTab()
                }
                Button("删除分组（保留内容）", role: .destructive) {
                    Task { await appState.deleteBookmarkFolder(id: folder.id, keepEntriesAtTopLevel: true) }
                }
            }
        }
        .fixedSize()
    }
}

/// 以原生 NSMenu 弹出多级级联书签菜单（任意层级嵌套子文件夹）
@MainActor
private enum BookmarkNSMenuPresenter {
    private final class ActionItem: NSMenuItem {
        private var handler: (() -> Void)?

        convenience init(title: String, symbol: String? = nil, handler: @escaping () -> Void) {
            self.init(title: title, action: #selector(fire), keyEquivalent: "")
            self.handler = handler
            self.target = self
            if let symbol {
                self.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            }
        }

        @objc private func fire() {
            handler?()
        }
    }

    static func present(
        appState: AppState,
        folder: BookmarkFolder,
        onCreateSubfolder: @escaping (UUID) -> Void,
        onRenameFolder: @escaping (BookmarkFolder) -> Void
    ) {
        let menu = buildMenu(
            appState: appState,
            folder: folder,
            depth: 0,
            onCreateSubfolder: onCreateSubfolder,
            onRenameFolder: onRenameFolder
        )
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    private static func buildMenu(
        appState: AppState,
        folder: BookmarkFolder,
        depth: Int,
        onCreateSubfolder: @escaping (UUID) -> Void,
        onRenameFolder: @escaping (BookmarkFolder) -> Void
    ) -> NSMenu {
        let menu = NSMenu(title: folder.name)
        menu.autoenablesItems = false

        let subfolders = appState.childBookmarkFolders(of: folder.id)
        let entries = appState.bookmarks(inFolder: folder.id)

        if subfolders.isEmpty && entries.isEmpty {
            let empty = NSMenuItem(title: "分组为空 — 按 ⌘D 收藏笔记，或拖拽到书签栏分组上", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        }

        if depth < 8 {
            for sub in subfolders {
                let count = appState.bookmarksRecursively(inFolder: sub.id).count
                let pending = appState.pendingHunkCount(inFolder: sub.id)
                let suffix = pending > 0 ? "（\(pending) 待审）" : (count > 0 ? "（\(count)）" : "")
                let item = NSMenuItem(title: sub.name + suffix, action: nil, keyEquivalent: "")
                item.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
                item.submenu = buildMenu(
                    appState: appState,
                    folder: sub,
                    depth: depth + 1,
                    onCreateSubfolder: onCreateSubfolder,
                    onRenameFolder: onRenameFolder
                )
                menu.addItem(item)
            }
        }

        if !subfolders.isEmpty && !entries.isEmpty {
            menu.addItem(.separator())
        }

        for entry in entries {
            var pending = 0
            if case .anchor(let id) = entry.target {
                pending = appState.pendingHunkCount(forAnchor: id)
            }
            let title = pending > 0 ? "\(entry.title)（\(pending) 待审）" : entry.title
            let symbol: String
            switch entry.target {
            case .anchor: symbol = "lock.doc"
            case .dynamicView: symbol = "sparkles"
            }
            menu.addItem(ActionItem(title: title, symbol: symbol) {
                appState.openBookmarkEntry(entry)
            })
        }

        menu.addItem(.separator())

        if appState.canBookmarkCurrentTab {
            menu.addItem(ActionItem(title: "将当前页收藏到「\(folder.name)」", symbol: "star") {
                Task {
                    await appState.bookmarkCurrentPage(
                        title: appState.suggestedBookmarkTitleForCurrentTab,
                        folderID: folder.id
                    )
                }
            })
        }
        menu.addItem(ActionItem(title: "在此新建子分组…", symbol: "folder.badge.plus") {
            onCreateSubfolder(folder.id)
        })
        menu.addItem(ActionItem(title: "重命名分组…", symbol: "pencil") {
            onRenameFolder(folder)
        })
        if folder.parentID != nil {
            menu.addItem(ActionItem(title: "移至书签栏顶层", symbol: "arrow.up.to.line") {
                Task { await appState.moveBookmarkFolder(id: folder.id, toParentID: nil) }
            })
        }
        menu.addItem(ActionItem(title: "管理所有书签…", symbol: "books.vertical") {
            appState.openBookmarksManagerTab()
        })
        menu.addItem(ActionItem(
            title: folder.parentID == nil ? "删除分组（保留内容到顶层）" : "删除子分组（保留内容到上级）",
            symbol: "trash"
        ) {
            Task { await appState.deleteBookmarkFolder(id: folder.id, keepEntriesAtTopLevel: true) }
        })

        return menu
    }
}

private struct BookmarkEntryButton: View {
    let entry: BookmarkEntry
    let pendingCount: Int
    let isSelected: Bool
    let onSelect: () -> Void
    let onDropPayload: (String) -> Bool

    @State private var hovering = false
    @State private var isDropTargeted = false

    var body: some View {
        HStack(spacing: 0) {
            ZStack {
                Color.clear
                if isDropTargeted {
                    Capsule()
                        .fill(Color.accentColor)
                        .frame(width: 2.5, height: 16)
                }
            }
            .frame(width: 6, height: 22)

            HStack(spacing: 4.5) {
                Image(systemName: entry.target.iconName)
                    .font(.system(size: 10))
                    .foregroundStyle(isSelected ? .primary : .tertiary)
                Text(entry.title)
                    .font(.system(size: 11.5, weight: isSelected ? .medium : .regular))
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .lineLimit(1)
                    .frame(maxWidth: 148, alignment: .leading)
                if pendingCount > 0 {
                    Circle()
                        .fill(Color.orange)
                        .frame(width: 5.5, height: 5.5)
                }
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(
                isSelected
                    ? Color.primary.opacity(0.09)
                    : (hovering ? Color.primary.opacity(0.045) : Color.clear),
                in: RoundedRectangle(cornerRadius: 5, style: .continuous)
            )
            .contentShape(Rectangle())
            .onTapGesture(perform: onSelect)
            .onHover { hovering = $0 }
            .draggable(BookmarkDragPayload.entry(entry.id).rawValue) {
                HStack(spacing: 5) {
                    Image(systemName: entry.target.iconName)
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
        .fixedSize()
        .dropDestination(for: String.self) { items, _ in
            guard let payload = items.first else { return false }
            return onDropPayload(payload)
        } isTargeted: { targeted in
            isDropTargeted = targeted
        }
    }
}

// MARK: - 外部本地 Markdown 文件原位编辑器（直接读写原路径，绝不拷贝进 Vault）

private struct ExternalFileEditorView: View {
    @Bindable var appState: AppState
    let filePath: String

    private enum ViewMode: String, CaseIterable {
        case edit = "编辑"
        case split = "分屏"
        case read = "阅读"
    }

    @State private var draftContent: String = ""
    @State private var saveState: SaveState = .saved
    @State private var autoSaveTask: Task<Void, Never>?
    @State private var selectedCharCount: Int = 0
    @State private var showAppearancePopover: Bool = false
    @State private var viewMode: ViewMode = .edit
    @State private var previewViewportHeight: CGFloat = 0

    private enum SaveState {
        case saved, dirty, saving
    }

    private var fileURL: URL { URL(fileURLWithPath: filePath) }
    private var fileName: String { fileURL.lastPathComponent }
    private var diskContent: String { appState.externalFileContents[filePath] ?? "" }

    var body: some View {
        VStack(spacing: 0) {
            // 极细顶部控制条：明确标示外部原位文件，避免与 Vault 混淆
            HStack(spacing: 10) {
                HStack(spacing: 5) {
                    Image(systemName: "doc.text")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color.accentColor)
                    Text("外部文件（原位编辑）")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text("·").foregroundStyle(.quaternary)
                    Text(filePath)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer()

                Button {
                    appState.updateEditorPrefs { $0.showOutline.toggle() }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "list.bullet.indent")
                            .font(.system(size: 11))
                        Text("大纲")
                            .font(.system(size: 11.5))
                    }
                    .foregroundStyle(appState.editorPrefs.showOutline ? Color.accentColor : .secondary)
                }
                .buttonStyle(.plain)

                Button {
                    showAppearancePopover.toggle()
                } label: {
                    Text("Aa")
                        .font(.system(size: 11.5, weight: .medium, design: .serif))
                        .foregroundStyle(showAppearancePopover ? .primary : .secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showAppearancePopover, arrowEdge: .bottom) {
                    WritingAppearancePopover(appState: appState)
                }

                Button("重新加载") {
                    appState.reloadExternalFile(path: filePath)
                    draftContent = appState.externalFileContents[filePath] ?? ""
                    saveState = .saved
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)

                Button("在 Finder 中显示") {
                    appState.revealExternalFileInFinder(path: filePath)
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)

                Button("收入笔记") {
                    let title = fileURL.deletingPathExtension().lastPathComponent
                    let content = draftContent
                    Task {
                        await appState.createNewAnchorDocument(title: title, content: content)
                    }
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .help("另存一份副本到 HarnessVault 作为受保护笔记")

                HStack(spacing: 2) {
                    ForEach(ViewMode.allCases, id: \.self) { m in
                        Button {
                            if viewMode != .read && m == .read && draftContent != diskContent {
                                saveNow(isAutoSave: true)
                            }
                            viewMode = m
                        } label: {
                            Text(m.rawValue)
                                .font(.system(size: 11, weight: viewMode == m ? .semibold : .regular))
                                .foregroundStyle(viewMode == m ? .primary : .secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(viewMode == m ? Color.primary.opacity(0.08) : Color.clear, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }

                HStack(spacing: 8) {
                    Text(saveState == .saved ? "已原位保存" : (saveState == .dirty ? "编辑中…" : "保存中…"))
                        .font(.system(size: 11))
                        .foregroundStyle(saveState == .saved ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.secondary))

                    Button("保存 ⌘S") {
                        saveNow(isAutoSave: false)
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(saveState == .dirty ? .primary : .secondary)
                    .keyboardShortcut("s", modifiers: .command)
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 8)
            .background(HarnessTheme.paperBackground)

            Rectangle().fill(HarnessTheme.hairline).frame(height: 1)

            switch viewMode {
            case .read:
                previewPane
            case .split:
                HSplitView {
                    editorPane
                        .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
                    previewPane
                        .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
                }
            case .edit:
                editorPane
            }
        }
        .background(HarnessTheme.paperBackground)
        .onAppear {
            if let pending = appState.pendingExternalDraft(path: filePath) {
                draftContent = pending
                saveState = .dirty
            } else {
                draftContent = diskContent
                saveState = .saved
            }
        }
        .onDisappear {
            autoSaveTask?.cancel()
            if draftContent != diskContent {
                _ = appState.saveExternalFile(path: filePath, content: draftContent, isAutoSave: true)
            }
        }
        .onChange(of: draftContent) { _, newValue in
            appState.noteExternalDraft(path: filePath, content: newValue)
            guard newValue != diskContent else {
                saveState = .saved
                return
            }
            saveState = .dirty
            autoSaveTask?.cancel()
            autoSaveTask = Task {
                try? await Task.sleep(for: .milliseconds(600))
                guard !Task.isCancelled else { return }
                saveNow(isAutoSave: true)
            }
        }
        .onChange(of: diskContent) { _, newValue in
            if saveState == .saved && draftContent != newValue {
                draftContent = newValue
            }
        }
    }

    private var previewPane: some View {
        ScrollView {
            RenderedMarkdownBlocks(
                markdown: draftContent,
                resolveAssetURL: { rel in
                    let candidate = fileURL.deletingLastPathComponent().appendingPathComponent(rel)
                    return FileManager.default.fileExists(atPath: candidate.path)
                        ? candidate
                        : appState.resolveAssetURL(for: rel)
                },
                onToggleTaskLine: { lineIdx in
                    toggleTaskCheckbox(atLine: lineIdx)
                },
                onCopyCode: { code in
                    appState.copyMarkdownToPasteboard(code)
                },
                onMarkdownChange: { updated in
                    draftContent = updated
                }
            )
            .padding(.horizontal, viewMode == .split ? 28 : 48)
            .padding(.vertical, 28)
            .frame(maxWidth: 880, alignment: .leading)
            .frame(maxWidth: .infinity)
            .frame(minHeight: previewViewportHeight, alignment: .top)
            .contentShape(Rectangle())
            // 正文行单击原地编辑、表格单元格单击直编由子视图优先响应；这里只接住空白纸面（页边与文末）的双击
            .onTapGesture(count: 2) {
                guard viewMode == .read else { return }
                viewMode = .edit
            }
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { height in
            previewViewportHeight = height
        }
        .background(HarnessTheme.paperBackground)
    }

    private var editorPane: some View {
        ZStack(alignment: .bottomTrailing) {
            MarkdownEditorView(
                text: $draftContent,
                placeholder: "编辑外部 Markdown 文件（⌘S 写回原路径）…",
                isEditable: true,
                autoFocus: true,
                preferences: appState.editorPrefs,
                completionSettings: appState.completionSettings,
                topVerticalInset: 28,
                wikiLinkSuggestions: appState.wikiLinkSuggestions,
                tagSuggestions: appState.knownVaultTags,
                resolveAssetURL: { rel in
                    let base = fileURL.deletingLastPathComponent()
                    let candidate = base.appendingPathComponent(rel)
                    return FileManager.default.fileExists(atPath: candidate.path)
                        ? candidate
                        : appState.resolveAssetURL(for: rel)
                },
                onCommandEnter: {
                    saveNow(isAutoSave: false)
                },
                onSelectionAIAction: { snippet, action in
                    Task {
                        await appState.handleSelectionAIAction(
                            selectedText: snippet,
                            action: action,
                            anchorID: nil
                        )
                    }
                },
                onSelectionStatsChange: { count in
                    selectedCharCount = count
                },
                onOpenWikiLink: { title in
                    appState.openWikiLink(title: title)
                },
                onCloseOutline: {
                    appState.updateEditorPrefs { $0.showOutline = false }
                },
                onRequestInlineCompletion: { prefix, suffix, manual, onPartial in
                    await appState.requestInlineCompletion(
                        prefix: prefix,
                        suffix: suffix,
                        documentTitle: fileName,
                        manualTrigger: manual,
                        onPartial: onPartial
                    )
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(HarnessTheme.paperBackground)

            let totalChars = draftContent.trimmingCharacters(in: .whitespacesAndNewlines).count
            HStack(spacing: 8) {
                if selectedCharCount > 0 {
                    Text("已选 \(selectedCharCount) 字 ·")
                        .foregroundStyle(.secondary)
                }
                Text("\(totalChars) 字")
            }
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(.tertiary)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .padding(.trailing, appState.editorPrefs.showOutline ? 206 : 0)
        }
    }

    private func toggleTaskCheckbox(atLine index: Int) {
        var lines = draftContent.components(separatedBy: "\n")
        guard lines.indices.contains(index) else { return }
        if let r = lines[index].range(of: "[ ]") {
            lines[index].replaceSubrange(r, with: "[x]")
        } else if let r = lines[index].range(of: "[x]") ?? lines[index].range(of: "[X]") {
            lines[index].replaceSubrange(r, with: "[ ]")
        } else {
            return
        }
        draftContent = lines.joined(separator: "\n")
    }

    private func saveNow(isAutoSave: Bool) {
        autoSaveTask?.cancel()
        let contentToSave = draftContent
        appState.noteExternalDraft(path: filePath, content: contentToSave)
        saveState = .saving
        let ok = appState.saveExternalFile(path: filePath, content: contentToSave, isAutoSave: isAutoSave)
        guard draftContent == contentToSave else { return }
        saveState = ok ? .saved : .dirty
    }
}
