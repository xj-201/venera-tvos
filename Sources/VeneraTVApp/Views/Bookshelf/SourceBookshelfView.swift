import SwiftUI
import VeneraCore

enum BookshelfDetailRoute: Hashable {
    case comic(ComicRoute)
    case tagSearch(TagSearchRoute)
    case tagDrilldown(TagDrilldownRoute)
}

private enum BookshelfFocusRow: Hashable {
    case headerActions
    case folders
    case comicsGrid
    case loadMore
}

private typealias BookshelfFocusID = TVRowFocusItem<BookshelfFocusRow>

/// Identifies a row in the Play/Pause source drawer: the local bookshelf or a remote source.
private enum BookshelfDrawerTarget: Hashable {
    case localBookshelf
    case source(String)
}

/// Presentation flags for one bookshelf pane: a remote source's account bookshelf or the local bookshelf.
private struct BookshelfPaneConfig {
    let title: String
    let isMultiFolder: Bool
    let supportsAddFolder: Bool
    let supportsRemoveFavorite: Bool
    let showsLogout: Bool
    let supportsReLogin: Bool
    let emptyMessage: String

    /// Local bookshelf: one folder per enabled source without account favorites, no login,
    /// no remote folder management, and no pagination.
    static var local: BookshelfPaneConfig {
        BookshelfPaneConfig(
            title: "本地书架",
            isMultiFolder: true,
            supportsAddFolder: false,
            supportsRemoveFavorite: true,
            showsLogout: false,
            supportsReLogin: false,
            emptyMessage: "该文件夹暂无漫画，可在漫画详情页点击「收藏」加入本地书架。"
        )
    }

    static func remote(_ source: ComicSourceDescriptor) -> BookshelfPaneConfig {
        BookshelfPaneConfig(
            title: source.name,
            isMultiFolder: source.favorites?.multiFolder == true,
            supportsAddFolder: source.favorites?.supportsAddFolder == true,
            supportsRemoveFavorite: source.favorites?.supportsAddOrRemove == true,
            showsLogout: source.account != nil && source.account?.supportsLogout == true,
            supportsReLogin: source.account?.supportsPasswordLogin == true,
            emptyMessage: "当前收藏夹暂无漫画，可在漫画详情页添加到当前源的收藏夹。"
        )
    }
}

/// Tab 3: Per-source account bookshelf plus the local bookshelf.
/// Displays each comic source's own account-bound remote favorites (single-folder or multi-folder);
/// enabled sources without account favorites each occupy one folder inside the local bookshelf.
/// Press Play/Pause on the remote to open/close the source drawer.
struct SourceBookshelfView: View {
    let appViewModel: AppViewModel
    @Bindable var viewModel: BookshelfViewModel

    @State private var detailNavPath: [BookshelfDetailRoute] = []
    @State private var isAddFolderSheetPresented = false
    @State private var newFolderName = ""
    @State private var isSourceSidebarPresented = false
    @State private var isSourceOrderPresented = false
    @State private var lastPlayPauseUptime: TimeInterval = 0
    @State private var savedFocusBeforeDrawer: BookshelfFocusID?
    @Namespace private var drawerFocusScope
    @FocusState private var focusedSidebarTarget: BookshelfDrawerTarget?
    @FocusState private var focusedItem: BookshelfFocusID?

    var body: some View {
        Group {
            if viewModel.favoriteSources.isEmpty && !viewModel.hasLocalBookshelf {
                NavigationStack {
                    TVEmptyStateView(
                        systemImage: "books.vertical",
                        title: "暂无可用的漫画源",
                        message: "请安装并启用 Venera .js 漫画源。支持网络收藏夹（favorites）的源会显示账号书架，其余启用的源会自动在「本地书架」中占用一个文件夹。",
                        actionTitle: "打开局域网扫码传源"
                    ) {
                        Task { await appViewModel.presentLANCompanion() }
                    }
                    .toolbar(.hidden, for: .navigationBar)
                }
            } else {
                ZStack(alignment: .leading) {
                    NavigationStack(path: $detailNavPath) {
                        detailPane
                            .navigationDestination(for: BookshelfDetailRoute.self) { route in
                                switch route {
                                case .comic(let comicRoute):
                                    ComicDetailView(
                                        appViewModel: appViewModel,
                                        comicId: comicRoute.comicId,
                                        sourceKey: comicRoute.sourceKey,
                                        initialComic: comicRoute.initialComic,
                                        onSelectComic: { nextComic in
                                            detailNavPath.append(.comic(ComicRoute(comic: nextComic)))
                                        },
                                        onSearchTag: { tagKeyword in
                                            detailNavPath.append(.tagSearch(TagSearchRoute(keyword: tagKeyword)))
                                        }
                                    )
                                case .tagSearch(let tagRoute):
                                    TagAggregatedSearchView(
                                        appViewModel: appViewModel,
                                        route: tagRoute,
                                        onSelectComic: { comic in
                                            detailNavPath.append(.comic(ComicRoute(comic: comic)))
                                        },
                                        onOpenDrilldown: { drilldownRoute in
                                            detailNavPath.append(.tagDrilldown(drilldownRoute))
                                        }
                                    )
                                case .tagDrilldown(let drilldownRoute):
                                    TagDrilldownSearchView(
                                        appViewModel: appViewModel,
                                        route: drilldownRoute,
                                        onSelectComic: { comic in
                                            detailNavPath.append(.comic(ComicRoute(comic: comic)))
                                        }
                                    )
                                }
                            }
                    }
                    .disabled(isSourceSidebarPresented)

                    if isSourceSidebarPresented {
                        Color.black.opacity(0.55)
                            .ignoresSafeArea()
                            .allowsHitTesting(false)
                            .zIndex(9)

                        sourceDrawerOverlay
                            .zIndex(10)
                            .onExitCommand {
                                closeSourceDrawer(restoreFocus: true)
                            }
                    }
                }
                .onPlayPauseCommand {
                    guard detailNavPath.isEmpty,
                          (!viewModel.favoriteSources.isEmpty || viewModel.hasLocalBookshelf),
                          !isSourceOrderPresented,
                          !isAddFolderSheetPresented else {
                        return
                    }
                    let now = ProcessInfo.processInfo.systemUptime
                    guard now - lastPlayPauseUptime >= 0.3 else { return }
                    lastPlayPauseUptime = now

                    if isSourceSidebarPresented {
                        closeSourceDrawer(restoreFocus: true)
                    } else {
                        openSourceDrawer()
                    }
                }
            }
        }
        .sheet(isPresented: $isAddFolderSheetPresented) {
            createFolderSheet
        }
        .sheet(isPresented: $isSourceOrderPresented) {
            SourceOrderSheet(
                appViewModel: appViewModel,
                title: "书架页漫画源排序",
                sources: viewModel.favoriteSources
            )
        }
        .onChange(of: appViewModel.selectedTab) { _, newTab in
            if newTab != .bookshelf && isSourceSidebarPresented {
                closeSourceDrawer(restoreFocus: false)
            }
        }
    }

    // MARK: - Play/Pause Slide-Over Source Drawer

    private var preferredDrawerTarget: BookshelfDrawerTarget? {
        if viewModel.isLocalBookshelfSelected { return .localBookshelf }
        if let selectedSourceKey = viewModel.selectedSourceKey {
            return .source(selectedSourceKey)
        }
        if let firstSourceKey = viewModel.favoriteSources.first?.key {
            return .source(firstSourceKey)
        }
        return viewModel.hasLocalBookshelf ? .localBookshelf : nil
    }

    private var currentPaneConfig: BookshelfPaneConfig? {
        if viewModel.isLocalBookshelfSelected { return .local }
        guard let source = viewModel.selectedSource else { return nil }
        return .remote(source)
    }

    private func openSourceDrawer() {
        savedFocusBeforeDrawer = focusedItem
        let target = preferredDrawerTarget
        isSourceSidebarPresented = true
        focusedSidebarTarget = target
        Task { @MainActor in
            await Task.yield()
            if isSourceSidebarPresented, focusedSidebarTarget == nil {
                focusedSidebarTarget = target
            }
        }
    }

    private func closeSourceDrawer(restoreFocus: Bool) {
        let targetRestore = restoreFocus ? savedFocusBeforeDrawer : nil
        savedFocusBeforeDrawer = nil
        focusedSidebarTarget = nil
        isSourceSidebarPresented = false
        guard restoreFocus else { return }
        Task { @MainActor in
            await Task.yield()
            guard !isSourceSidebarPresented else { return }
            if let targetRestore {
                focusedItem = targetRestore
            } else if let config = currentPaneConfig {
                focusedItem = preferredFocusItem(for: .headerActions, config: config)
            }
        }
    }

    private var sourceDrawerOverlay: some View {
        let defaultTarget = preferredDrawerTarget
        return VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Text("书架漫画源")
                    .font(.title3.weight(.bold))

                Spacer()
            }
            .padding(.horizontal, 8)

            ScrollView {
                LazyVStack(spacing: 10) {
                    if viewModel.hasLocalBookshelf {
                        Button {
                            detailNavPath.removeAll()
                            closeSourceDrawer(restoreFocus: false)
                            Task {
                                await viewModel.selectLocalBookshelf()
                            }
                        } label: {
                            HStack(spacing: 12) {
                                Label("本地书架", systemImage: "internaldrive")
                                    .font(.headline)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.75)

                                Spacer(minLength: 8)

                                Label("\(viewModel.localBookshelfSources.count) 个文件夹", systemImage: "folder")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.teal)
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .padding(.horizontal, 18)
                            .frame(maxWidth: .infinity)
                            .frame(height: 68)
                        }
                        .buttonStyle(BookshelfDrawerRowButtonStyle(isSelected: viewModel.isLocalBookshelfSelected))
                        .focused($focusedSidebarTarget, equals: .localBookshelf)
                        .prefersDefaultFocus(defaultTarget == .localBookshelf, in: drawerFocusScope)
                    }

                    ForEach(viewModel.favoriteSources) { source in
                        let isSelected = viewModel.selectedSourceKey == source.key
                        let isLogged = viewModel.isSourceLoggedIn(source.key)

                        Button {
                            detailNavPath.removeAll()
                            closeSourceDrawer(restoreFocus: false)
                            Task {
                                await viewModel.selectSource(source.key)
                            }
                        } label: {
                            HStack(spacing: 12) {
                                Text(source.name)
                                    .font(.headline)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.75)

                                Spacer(minLength: 8)

                                loginStatusBadge(source: source, isLogged: isLogged)
                            }
                            .padding(.horizontal, 18)
                            .frame(maxWidth: .infinity)
                            .frame(height: 68)
                        }
                        .buttonStyle(BookshelfDrawerRowButtonStyle(isSelected: isSelected))
                        .focused($focusedSidebarTarget, equals: .source(source.key))
                        .prefersDefaultFocus(defaultTarget == .source(source.key), in: drawerFocusScope)
                        .contextMenu {
                            Button("置顶漫画源") {
                                Task { await appViewModel.moveSourceToFirst(key: source.key) }
                            }
                            Button("上移一位") {
                                Task {
                                    await appViewModel.moveSource(
                                        key: source.key,
                                        step: -1,
                                        withinSubsetKeys: viewModel.favoriteSources.map(\.key)
                                    )
                                }
                            }
                            Button("下移一位") {
                                Task {
                                    await appViewModel.moveSource(
                                        key: source.key,
                                        step: 1,
                                        withinSubsetKeys: viewModel.favoriteSources.map(\.key)
                                    )
                                }
                            }
                            Button("打开源排序管理") {
                                isSourceOrderPresented = true
                            }
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
            }

            if appViewModel.showHelperCaptions {
                Text("按 Play/Pause 键关闭 · 长按漫画源可调序")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
            }
        }
        .padding(24)
        .frame(width: 460)
        .frame(maxHeight: .infinity)
        .background(.ultraThinMaterial)
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(Color.white.opacity(0.14))
                .frame(width: 1)
        }
        // 侧栏改为圆角悬浮面板：上下留白避开系统悬浮胶囊（标签栏），
        // 不再贴满整页高度。
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
        )
        .padding(.vertical, 56)
        .focusSection()
        .focusScope(drawerFocusScope)
        .defaultFocus($focusedSidebarTarget, defaultTarget)
    }

    @ViewBuilder
    private func loginStatusBadge(source: ComicSourceDescriptor, isLogged: Bool) -> some View {
        Group {
            if source.account == nil {
                Label("免登录", systemImage: "checkmark.seal.fill")
                    .foregroundStyle(.teal)
            } else if isLogged {
                Label("已登录", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else {
                Label("未登录", systemImage: "person.crop.circle")
                    .foregroundStyle(.orange)
            }
        }
        .font(.caption.weight(.medium))
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
    }

    // MARK: - Detail Pane

    @ViewBuilder
    private var detailPane: some View {
        if viewModel.isLocalBookshelfSelected {
            bookshelfPane(config: .local)
        } else if let source = viewModel.selectedSource {
            if !viewModel.isSelectedSourceLoggedIn {
                loginPromptView(for: source)
            } else {
                bookshelfPane(config: .remote(source))
            }
        } else {
            TVEmptyStateView(
                systemImage: "books.vertical",
                title: "请选择漫画源",
                message: "在左侧列表中选择一个支持远程收藏夹的漫画源，或打开「本地书架」。"
            )
        }
    }

    private func bookshelfPane(config: BookshelfPaneConfig) -> some View {
        ScrollViewReader { verticalProxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    Color.clear
                        .frame(height: 1)
                        .id("bookshelf-scroll-top")

                    bookshelfHeader(config: config)

                    if config.isMultiFolder {
                        folderSelectorSection(config: config)
                    }

                    comicsContentSection(config: config)
                }
                .padding(.vertical, TVLayout.verticalPadding)
            }
            .onChange(of: focusedItem) { oldValue, newValue in
                guard detailNavPath.isEmpty,
                      !isSourceSidebarPresented,
                      !isSourceOrderPresented,
                      !isAddFolderSheetPresented else {
                    return
                }
                let cols = appViewModel.listColumnsPerRow
                let shouldReset = TVScrollResetPolicy.shouldScrollToTop(
                    oldValue: oldValue,
                    newValue: newValue,
                    orderedRows: orderedFocusRows(config: config),
                    gridColumns: cols,
                    isTopResetRow: { row in
                        switch row {
                        case .headerActions, .folders, .comicsGrid:
                            return true
                        case .loadMore:
                            return false
                        }
                    },
                    isMultiRowGrid: { $0 == .comicsGrid }
                )
                if shouldReset {
                    withAnimation(.easeOut(duration: 0.2)) {
                        verticalProxy.scrollTo("bookshelf-scroll-top", anchor: .top)
                    }
                }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .tvRowFocusNavigation(
            focus: $focusedItem,
            orderedRows: orderedFocusRows(config: config),
            isMultiRowGrid: { $0 == .comicsGrid },
            gridColumns: appViewModel.listColumnsPerRow,
            preferredItem: { row in preferredFocusItem(for: row, config: config) }
        )
    }

    private var headerCaption: String? {
        if viewModel.isLocalBookshelfSelected {
            return appViewModel.showHelperCaptions
                ? "没有账号收藏夹的漫画源在此各占一个文件夹 · 按 Play/Pause 切换漫画源"
                : nil
        }
        guard let source = viewModel.selectedSource else { return nil }
        let summary = authSummaryText(for: source)
        if appViewModel.showHelperCaptions {
            return "\(summary) · 按 Play/Pause 切换漫画源"
        }
        return source.account != nil ? summary : nil
    }

    private func bookshelfHeader(config: BookshelfPaneConfig) -> some View {
        HStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text(config.title)
                    .font(.title2.weight(.bold))
                if let caption = headerCaption {
                    Text(caption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            Button {
                Task {
                    await viewModel.loadBookshelfContent(refresh: true)
                }
            } label: {
                Label("刷新", systemImage: "arrow.clockwise")
            }
            .buttonStyle(TVPillButtonStyle())
            .focused($focusedItem, equals: BookshelfFocusID(row: .headerActions, index: 0, id: "refresh"))

            if config.showsLogout {
                Button(role: .destructive) {
                    Task {
                        await viewModel.logoutSelectedSource()
                    }
                } label: {
                    Label("退出账号", systemImage: "rectangle.portrait.and.arrow.right")
                }
                .buttonStyle(TVPillButtonStyle(tint: .red))
                .focused($focusedItem, equals: BookshelfFocusID(row: .headerActions, index: 1, id: "logout"))
            }
        }
        .padding(.horizontal, TVLayout.horizontalPadding)
        .tvFullWidthFocusSection()
    }

    private func authSummaryText(for source: ComicSourceDescriptor) -> String {
        if source.account == nil {
            return "无需账号即可浏览该源远程收藏"
        }
        switch viewModel.selectedSourceAuthState {
        case .loggedInWithPassword(let username):
            return "账号已登录：\(username)"
        case .loggedInWithCookies:
            return "Cookie 凭据已登录"
        case .loggedInWithWebviewSession:
            return "局域网扫码 Session 已登录"
        case .loggedOut:
            return "未登录"
        }
    }

    // MARK: - Multi-Folder Selector

    @ViewBuilder
    private func folderSelectorSection(config: BookshelfPaneConfig) -> some View {
        let supportsAddFolder = config.supportsAddFolder
        if viewModel.isLoadingFolders && viewModel.folders.isEmpty {
            ProgressView("正在加载收藏夹…")
                .padding(.horizontal, TVLayout.horizontalPadding)
        } else if viewModel.folders.isEmpty && !supportsAddFolder {
            Text("暂无远程收藏夹")
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.horizontal, TVLayout.horizontalPadding)
        } else {
            HStack(spacing: 16) {
                if viewModel.folders.isEmpty {
                    Text("暂无远程收藏夹")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                } else {
                    ScrollViewReader { proxy in
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 0) {
                                Color.clear
                                    .frame(width: 14, height: 1)
                                    .id("folders-leading")

                                HStack(spacing: 16) {
                                    ForEach(Array(viewModel.folders.enumerated()), id: \.element.id) { fIdx, folder in
                                        let item = BookshelfFocusID(row: .folders, index: fIdx, id: folder.id)
                                        Button(folder.name) {
                                            Task {
                                                await viewModel.selectFolder(folder)
                                            }
                                        }
                                        .buttonStyle(TVPillButtonStyle(
                                            isSelected: viewModel.selectedFolder?.id == folder.id
                                        ))
                                        .focused($focusedItem, equals: item)
                                        .id(item)
                                        .contextMenu {
                                            Button("加载「\(folder.name)」") {
                                                Task { await viewModel.selectFolder(folder) }
                                            }
                                            if viewModel.canDeleteFolder(folder) {
                                                Button("删除收藏夹", role: .destructive) {
                                                    Task { await viewModel.deleteFolder(folder) }
                                                }
                                            }
                                        }
                                    }
                                }

                                Color.clear
                                    .frame(width: 14, height: 1)
                            }
                            .padding(.vertical, 12)
                        }
                        .padding(.horizontal, -14)
                        .onChange(of: focusedItem) { _, newValue in
                            if let newValue, newValue.row == .folders, newValue.index < viewModel.folders.count {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    if newValue.index == 0 {
                                        proxy.scrollTo("folders-leading", anchor: .leading)
                                    } else {
                                        proxy.scrollTo(newValue, anchor: .center)
                                    }
                                }
                            }
                        }
                    }
                }

                if supportsAddFolder {
                    Button {
                        newFolderName = ""
                        isAddFolderSheetPresented = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.callout.weight(.semibold))
                    }
                    .buttonStyle(TVPillButtonStyle())
                    .accessibilityLabel("新建收藏夹")
                    .focused(
                        $focusedItem,
                        equals: BookshelfFocusID(row: .folders, index: viewModel.folders.count, id: "new-folder")
                    )
                }
            }
            .padding(.horizontal, TVLayout.horizontalPadding)
            .padding(.vertical, 6)
            .tvFullWidthFocusSection()
        }
    }

    // MARK: - Comics Grid

    @ViewBuilder
    private func comicsContentSection(config: BookshelfPaneConfig) -> some View {
        if (viewModel.isLoadingComics || viewModel.isLoadingFolders) && viewModel.comics.isEmpty {
            ProgressView("正在加载收藏漫画…")
                .frame(maxWidth: .infinity)
                .padding(.vertical, 100)
        } else if let error = viewModel.contentErrorMessage, viewModel.comics.isEmpty {
            TVErrorRetryView(
                message: error,
                retryTitle: "重试",
                onRetry: {
                    Task { await viewModel.loadBookshelfContent(refresh: true) }
                },
                secondaryTitle: config.supportsReLogin ? "自动续登" : nil,
                onSecondary: config.supportsReLogin ? {
                    Task { await viewModel.reLoginSelectedSource() }
                } : nil
            )
        } else if viewModel.comics.isEmpty {
            TVEmptyStateView(
                systemImage: "tray",
                title: "书架为空",
                message: config.emptyMessage
            )
            .padding(.vertical, 40)
        } else {
            let cols = appViewModel.listColumnsPerRow
            let indexed = TVLayout.indexedComics(viewModel.comics)
            TVComicGrid(
                items: indexed,
                columns: cols,
                onReachBottom: viewModel.hasMoreComics ? {
                    Task { await viewModel.loadMoreComics() }
                } : nil
            ) { entry in
                let comic = entry.comic
                ComicCardView(
                    comic: comic,
                    imageCache: appViewModel.imageCache,
                    onSelect: {
                        detailNavPath.append(.comic(ComicRoute(comic: comic)))
                    }
                ) {
                    Button("查看详情") {
                        detailNavPath.append(.comic(ComicRoute(comic: comic)))
                    }
                    if config.supportsRemoveFavorite {
                        Button("移出收藏夹", role: .destructive) {
                            Task { await viewModel.removeFavorite(comic: comic) }
                        }
                    }
                }
                .focused($focusedItem, equals: BookshelfFocusID(row: .comicsGrid, index: entry.index, id: entry.id))
            }

            if viewModel.hasMoreComics {
                HStack {
                    Spacer()
                    Button {
                        guard !viewModel.isLoadingMoreComics else { return }
                        Task { await viewModel.loadMoreComics() }
                    } label: {
                        if viewModel.isLoadingMoreComics {
                            HStack(spacing: 10) {
                                ProgressView()
                                Text("正在加载…")
                            }
                        } else {
                            Text("加载更多")
                        }
                    }
                    .buttonStyle(TVPillButtonStyle(isSelected: true))
                    .focused($focusedItem, equals: BookshelfFocusID(row: .loadMore, index: 0, id: "load-more"))
                    Spacer()
                }
                .padding(.vertical, 20)
                .tvFullWidthFocusSection()
            }
        }
    }

    private func orderedFocusRows(config: BookshelfPaneConfig) -> [BookshelfFocusRow] {
        var rows: [BookshelfFocusRow] = [.headerActions]
        if config.isMultiFolder,
           (!viewModel.folders.isEmpty || config.supportsAddFolder) {
            rows.append(.folders)
        }
        if !viewModel.comics.isEmpty {
            rows.append(.comicsGrid)
            if viewModel.hasMoreComics {
                rows.append(.loadMore)
            }
        }
        return rows
    }

    private func preferredFocusItem(
        for row: BookshelfFocusRow,
        config: BookshelfPaneConfig
    ) -> BookshelfFocusID? {
        switch row {
        case .headerActions:
            return BookshelfFocusID(row: .headerActions, index: 0, id: "refresh")
        case .folders:
            if !viewModel.folders.isEmpty {
                if let selected = viewModel.selectedFolder,
                   let idx = viewModel.folders.firstIndex(where: { $0.id == selected.id }) {
                    return BookshelfFocusID(row: .folders, index: idx, id: selected.id)
                }
                return BookshelfFocusID(row: .folders, index: 0, id: viewModel.folders[0].id)
            }
            if config.supportsAddFolder {
                return BookshelfFocusID(row: .folders, index: 0, id: "new-folder")
            }
            return nil
        case .comicsGrid:
            guard let first = viewModel.comics.first else { return nil }
            return BookshelfFocusID(row: .comicsGrid, index: 0, id: first.uniqueID)
        case .loadMore:
            return BookshelfFocusID(row: .loadMore, index: 0, id: "load-more")
        }
    }

    // MARK: - Login Prompt (Password / Cookies / LAN QR Companion)

    private func loginPromptView(for source: ComicSourceDescriptor) -> some View {
        let methods = source.account?.supportedLoginMethods ?? []

        return ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("登录「\(source.name)」账号")
                        .font(.title2.weight(.bold))
                    if appViewModel.showHelperCaptions {
                        Text("登录后即可同步并浏览该漫画源账号绑定的远程收藏夹。")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }

                if let authError = viewModel.authErrorMessage, !authError.isEmpty {
                    HStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(authError)
                            .font(.callout)
                    }
                    .padding(18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.orange.opacity(0.16), in: RoundedRectangle(cornerRadius: 14))
                }

                if methods.contains(.password) {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("账号密码登录")
                            .font(.headline)

                        TextField("账号 / 用户名 / 邮箱", text: $viewModel.usernameInput)
                            .autocorrectionDisabled(true)
                            .frame(maxWidth: 640)

                        SecureField("密码", text: $viewModel.passwordInput)
                            .frame(maxWidth: 640)

                        HStack(spacing: 18) {
                            Button(viewModel.isAuthenticating ? "登录中…" : "登录") {
                                Task { await viewModel.loginWithPassword() }
                            }
                            .buttonStyle(TVPillButtonStyle(isSelected: true))
                            .disabled(viewModel.isAuthenticating)

                            Button("尝试自动续登") {
                                Task { await viewModel.reLoginSelectedSource() }
                            }
                            .buttonStyle(TVPillButtonStyle())
                            .disabled(viewModel.isAuthenticating)
                        }
                    }
                    .padding(28)
                    .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 20))
                    .focusSection()
                }

                if methods.contains(.cookies), let fields = source.account?.cookieFields, !fields.isEmpty {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("Cookie 凭据登录")
                            .font(.headline)

                        ForEach(fields, id: \.self) { field in
                            TextField(
                                field,
                                text: Binding(
                                    get: { viewModel.cookieFieldInputs[field] ?? "" },
                                    set: { viewModel.cookieFieldInputs[field] = $0 }
                                )
                            )
                            .frame(maxWidth: 720)
                        }

                        Button(viewModel.isAuthenticating ? "验证中…" : "验证并登录") {
                            Task { await viewModel.validateAndLoginWithCookies() }
                        }
                        .buttonStyle(TVPillButtonStyle(isSelected: true))
                        .disabled(viewModel.isAuthenticating)
                    }
                    .padding(28)
                    .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 20))
                    .focusSection()
                }

                VStack(alignment: .leading, spacing: 14) {
                    Text("手机扫码导入 Cookie / Session")
                        .font(.headline)

                    if appViewModel.showHelperCaptions {
                        Text("tvOS 无内置网页浏览器。如遇到网页登录、滑块验证码或账号密码登录受限时，可点击下方按钮开启局域网扫码页，在手机浏览器完成登录后回传 Cookie 与 localStorage。")
                            .font(.callout)
                            .foregroundStyle(.secondary)

                        if let website = source.account?.loginWebsite ?? source.account?.registerWebsite, !website.isEmpty {
                            Text("参考站点：\(website)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Button {
                        Task {
                            await appViewModel.presentLANCompanion(forSourceKey: source.key)
                        }
                    } label: {
                        Label("打开局域网扫码登录", systemImage: "qrcode")
                    }
                    .buttonStyle(TVPillButtonStyle(isSelected: !methods.contains(.password)))
                }
                .padding(28)
                .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 20))
                .focusSection()
            }
            .padding(.horizontal, TVLayout.horizontalPadding)
            .padding(.vertical, TVLayout.verticalPadding)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .toolbar(.hidden, for: .navigationBar)
    }

    private var createFolderSheet: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 28) {
                Text("新建远程收藏夹")
                    .font(.title2.weight(.bold))

                TextField("输入收藏夹名称", text: $newFolderName)
                    .frame(maxWidth: 640)

                HStack(spacing: 20) {
                    Button("取消", role: .cancel) {
                        isAddFolderSheetPresented = false
                    }
                    .buttonStyle(TVPillButtonStyle())

                    Button("创建") {
                        let name = newFolderName
                        isAddFolderSheetPresented = false
                        Task {
                            await viewModel.createFolder(name: name)
                        }
                    }
                    .buttonStyle(TVPillButtonStyle(isSelected: true))
                    .disabled(newFolderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(60)
        }
    }
}

private struct BookshelfDrawerRowButtonStyle: ButtonStyle {
    let isSelected: Bool
    @Environment(\.isFocused) private var isFocused

    func makeBody(configuration: Configuration) -> some View {
        let scale: CGFloat = configuration.isPressed ? 0.97 : (isFocused ? 1.03 : 1.0)
        configuration.label
            .foregroundStyle(isFocused ? Color.black : Color.white)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(
                        isFocused
                            ? Color.white
                            : (isSelected ? Color.blue.opacity(0.32) : Color.white.opacity(0.08))
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        isSelected && !isFocused ? Color.blue.opacity(0.75) : Color.clear,
                        lineWidth: 2
                    )
            )
            .scaleEffect(scale)
            .focusEffectDisabled()
            .animation(.easeOut(duration: 0.14), value: isFocused)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}
