import AppKit
import HarnessCore
import SwiftUI

/// 精炼 2 层顶栏浏览器隐喻壳：
/// - 第 1 层（38pt，与红黄绿窗口按钮水平齐平）：多标签页 + 唯一 `+` 写作入口 + ⌘K + Ollama + Quick Capture + AI 交互
/// - 第 2 层（28pt）：纯粹的书签栏（原始流 + 书签分组菜单 + 顶层置顶书签 + Chrome 式 ☆ 收藏弹窗 + 所有书签管理）
struct RootShellView: View {
    @Bindable var appState: AppState

    @State private var renamingAnchorID: UUID?
    @State private var renameDraft: String = ""
    @State private var deletingAnchorID: UUID?

    @State private var creatingFolderDialog: Bool = false
    @State private var newFolderDraft: String = ""
    @State private var renamingFolder: BookmarkFolder?
    @State private var renameFolderDraft: String = ""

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

                    if appState.showAISidePanel && !appState.isZenMode {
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
        // 新建书签分组弹窗
        .alert("新建书签分组", isPresented: $creatingFolderDialog) {
            TextField("如：项目 / 大模型 / 阅读", text: $newFolderDraft)
            Button("取消", role: .cancel) { newFolderDraft = "" }
            Button("创建") {
                let name = newFolderDraft
                newFolderDraft = ""
                Task { _ = await appState.createBookmarkFolder(name: name) }
            }
        } message: {
            Text("书签分组只用于收纳常用笔记快捷入口，不会改变底层文件存储结构。")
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
                        .contextMenu {
                            Button("新建写作标签 (⌘T)") {
                                appState.openNewStreamTab()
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
                            }
                            if appState.tabs.count > 1 {
                                Divider()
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
                    appState.showAISidePanel.toggle()
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "sidebar.right")
                        .font(.system(size: 11.5))
                    Text("AI 助手")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(appState.showAISidePanel ? .primary : .secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    appState.showAISidePanel ? Color.primary.opacity(0.09) : Color.clear,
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
                HStack(spacing: 4) {
                    // 1. 书签分组（对应 Chrome 书签栏里的文件夹下拉菜单）
                    ForEach(appState.bookmarkFolders) { folder in
                        bookmarkFolderMenu(folder)
                    }

                    // 2. 直接置顶在书签栏顶层的单个书签
                    ForEach(appState.topLevelBookmarks) { entry in
                        BookmarkEntryButton(
                            entry: entry,
                            pendingCount: pendingCountForEntry(entry),
                            isSelected: isEntryActive(entry)
                        ) {
                            appState.openBookmarkEntry(entry)
                        }
                        .contextMenu {
                            bookmarkEntryContextMenu(entry)
                        }
                    }
                }
            }
            .contextMenu {
                Button("新建书签分组…") {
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
        .padding(.vertical, 5)
        .background(HarnessTheme.toolbarBackground)
    }

    private func bookmarkFolderMenu(_ folder: BookmarkFolder) -> some View {
        let items = appState.bookmarks(inFolder: folder.id)
        let pending = appState.pendingHunkCount(inFolder: folder.id)

        return Menu {
            if items.isEmpty {
                Text("分组为空 — 打开任意笔记后按 ⌘D 可收藏至此")
            } else {
                ForEach(items) { entry in
                    let pCount = pendingCountForEntry(entry)
                    Button {
                        appState.openBookmarkEntry(entry)
                    } label: {
                        let label = pCount > 0 ? "\(entry.title)（\(pCount) 待审）" : entry.title
                        Label(label, systemImage: entry.target.iconName)
                    }
                }
            }
            Divider()
            if appState.canBookmarkCurrentTab {
                Button("将当前页收藏到「\(folder.name)」") {
                    Task {
                        await appState.bookmarkCurrentPage(
                            title: appState.suggestedBookmarkTitleForCurrentTab,
                            folderID: folder.id
                        )
                    }
                }
            }
            Button("重命名分组…") {
                renamingFolder = folder
                renameFolderDraft = folder.name
            }
            Button("管理所有书签…") {
                appState.openBookmarksManagerTab()
            }
            Button("删除分组（保留书签到顶层）", role: .destructive) {
                Task { await appState.deleteBookmarkFolder(id: folder.id, keepEntriesAtTopLevel: true) }
            }
        } label: {
            HStack(spacing: 4.5) {
                Image(systemName: "folder")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                Text(folder.name)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if pending > 0 {
                    Circle()
                        .fill(Color.orange)
                        .frame(width: 5.5, height: 5.5)
                }
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
        }
        .menuStyle(.borderlessButton)
        .contextMenu {
            Button("重命名分组…") {
                renamingFolder = folder
                renameFolderDraft = folder.name
            }
            Button("左移") {
                Task { await appState.reorderBookmarkFolder(id: folder.id, offset: -1) }
            }
            Button("右移") {
                Task { await appState.reorderBookmarkFolder(id: folder.id, offset: 1) }
            }
            Divider()
            Button("删除分组", role: .destructive) {
                Task { await appState.deleteBookmarkFolder(id: folder.id, keepEntriesAtTopLevel: true) }
            }
        }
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
            ForEach(appState.bookmarkFolders) { folder in
                Button(folder.name) {
                    Task { await appState.moveBookmarkEntry(entry.id, toFolderID: folder.id) }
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
        case .anchor(let id):
            AnchorReviewView(appState: appState, anchorID: id)
        case .policy:
            PolicyConstitutionView(appState: appState)
        case .bookmarksManager:
            BookmarksManagerView(appState: appState)
        case .gardeningHub:
            GardeningHubView(appState: appState)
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
                NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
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

private struct BookmarkEntryButton: View {
    let entry: BookmarkEntry
    let pendingCount: Int
    let isSelected: Bool
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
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
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
