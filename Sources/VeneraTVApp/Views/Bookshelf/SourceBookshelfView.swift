import SwiftUI
import VeneraCore

enum BookshelfDetailRoute: Hashable {
    case comic(ComicRoute)
    case tagSearch(TagSearchRoute)
    case tagDrilldown(TagDrilldownRoute)
}

/// Tab 3: Per-source account bookshelf (`NavigationSplitView`).
/// Strictly displays each comic source's own account-bound remote favorites (single-folder or multi-folder),
/// with NO cross-source local bookshelf.
struct SourceBookshelfView: View {
    let appViewModel: AppViewModel
    @Bindable var viewModel: BookshelfViewModel

    @State private var detailNavPath: [BookshelfDetailRoute] = []
    @State private var isAddFolderSheetPresented = false
    @State private var newFolderName = ""

    var body: some View {
        Group {
            if viewModel.favoriteSources.isEmpty {
                NavigationStack {
                    TVEmptyStateView(
                        systemImage: "books.vertical",
                        title: "暂无支持账号书架的漫画源",
                        message: "请安装并启用支持网络收藏夹（favorites）的 Venera .js 漫画源，例如 Komiic、拷贝漫画或 Picacg。",
                        actionTitle: "打开局域网扫码传源"
                    ) {
                        Task { await appViewModel.presentLANCompanion() }
                    }
                    .toolbar(.hidden, for: .navigationBar)
                }
            } else {
                NavigationSplitView {
                    sidebarContent
                        .toolbar(.hidden, for: .navigationBar)
                } detail: {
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
                                    SourceSearchResultView(
                                        appViewModel: appViewModel,
                                        viewModel: appViewModel.tagSearchSession(
                                            for: drilldownRoute.sessionId,
                                            initialKeyword: drilldownRoute.keyword
                                        ),
                                        onSelectComic: { comic in
                                            detailNavPath.append(.comic(ComicRoute(comic: comic)))
                                        }
                                    )
                                }
                            }
                    }
                }
            }
        }
        .sheet(isPresented: $isAddFolderSheetPresented) {
            createFolderSheet
        }
    }

    // MARK: - Sidebar (Favorite-Capable Sources)

    private var sidebarContent: some View {
        List {
            ForEach(viewModel.favoriteSources) { source in
                let isSelected = viewModel.selectedSourceKey == source.key
                let isLogged = viewModel.isSourceLoggedIn(source.key)
                let multiFolder = source.favorites?.multiFolder == true

                Button {
                    detailNavPath.removeAll()
                    Task {
                        await viewModel.selectSource(source.key)
                    }
                } label: {
                    HStack(spacing: 14) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(source.name)
                                .font(.headline)
                            Text(multiFolder ? "多文件夹书架" : "单书架")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        loginStatusBadge(source: source, isLogged: isLogged)
                    }
                    .padding(.vertical, 8)
                }
                .listRowBackground(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(isSelected ? Color.accentColor.opacity(0.28) : Color.clear)
                )
            }
        }
    }

    @ViewBuilder
    private func loginStatusBadge(source: ComicSourceDescriptor, isLogged: Bool) -> some View {
        if source.account == nil {
            Label("免登录", systemImage: "checkmark.seal.fill")
                .font(.caption)
                .foregroundStyle(.teal)
        } else if isLogged {
            Label("已登录", systemImage: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.green)
        } else {
            Label("未登录", systemImage: "person.crop.circle")
                .font(.caption)
                .foregroundStyle(.orange)
        }
    }

    // MARK: - Detail Pane

    @ViewBuilder
    private var detailPane: some View {
        if let source = viewModel.selectedSource {
            if !viewModel.isSelectedSourceLoggedIn {
                loginPromptView(for: source)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 28) {
                        bookshelfHeader(for: source)

                        if source.favorites?.multiFolder == true {
                            folderSelectorSection(for: source)
                        }

                        comicsContentSection(for: source)
                    }
                    .padding(.vertical, TVLayout.verticalPadding)
                }
                .toolbar(.hidden, for: .navigationBar)
            }
        } else {
            TVEmptyStateView(
                systemImage: "books.vertical",
                title: "请选择漫画源",
                message: "在左侧列表中选择一个支持远程收藏夹的漫画源。"
            )
        }
    }

    private func bookshelfHeader(for source: ComicSourceDescriptor) -> some View {
        HStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text(source.name)
                    .font(.title2.weight(.bold))
                Text(authSummaryText(for: source))
                    .font(.caption)
                    .foregroundStyle(.secondary)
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

            if source.account != nil && source.account?.supportsLogout == true {
                Button(role: .destructive) {
                    Task {
                        await viewModel.logoutSelectedSource()
                    }
                } label: {
                    Label("退出账号", systemImage: "rectangle.portrait.and.arrow.right")
                }
                .buttonStyle(TVPillButtonStyle(tint: .red))
            }
        }
        .padding(.horizontal, TVLayout.horizontalPadding)
        .focusSection()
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
    private func folderSelectorSection(for source: ComicSourceDescriptor) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("账号收藏夹")
                    .font(.headline)
                    .foregroundStyle(.secondary)

                Spacer()

                if source.favorites?.supportsAddFolder == true {
                    Button {
                        newFolderName = ""
                        isAddFolderSheetPresented = true
                    } label: {
                        Label("新建收藏夹", systemImage: "folder.badge.plus")
                    }
                    .buttonStyle(TVPillButtonStyle())
                }
            }
            .padding(.horizontal, TVLayout.horizontalPadding)

            if viewModel.isLoadingFolders && viewModel.folders.isEmpty {
                ProgressView("正在加载收藏夹…")
                    .padding(.horizontal, TVLayout.horizontalPadding)
            } else if viewModel.folders.isEmpty {
                Text("暂无远程收藏夹")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, TVLayout.horizontalPadding)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 16) {
                        ForEach(viewModel.folders) { folder in
                            Button(folder.name) {
                                Task {
                                    await viewModel.selectFolder(folder)
                                }
                            }
                            .buttonStyle(TVPillButtonStyle(
                                isSelected: viewModel.selectedFolder?.id == folder.id
                            ))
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
                    .padding(.horizontal, TVLayout.horizontalPadding)
                    .padding(.vertical, 6)
                }
            }
        }
        .focusSection()
    }

    // MARK: - Comics Grid

    @ViewBuilder
    private func comicsContentSection(for source: ComicSourceDescriptor) -> some View {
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
                secondaryTitle: source.account?.supportsPasswordLogin == true ? "自动续登" : nil,
                onSecondary: source.account?.supportsPasswordLogin == true ? {
                    Task { await viewModel.reLoginSelectedSource() }
                } : nil
            )
        } else if viewModel.comics.isEmpty {
            TVEmptyStateView(
                systemImage: "tray",
                title: "书架为空",
                message: "当前收藏夹暂无漫画，可在漫画详情页添加到当前源的收藏夹。"
            )
            .padding(.vertical, 40)
        } else {
            LazyVGrid(columns: TVLayout.posterGridColumns, spacing: TVLayout.cardSpacing) {
                ForEach(viewModel.comics) { comic in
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
                        if source.favorites?.supportsAddOrRemove == true {
                            Button("移出收藏夹", role: .destructive) {
                                Task { await viewModel.removeFavorite(comic: comic) }
                            }
                        }
                    }
                    .onAppear {
                        if comic.id == viewModel.comics.last?.id, viewModel.hasMoreComics {
                            Task { await viewModel.loadMoreComics() }
                        }
                    }
                }
            }
            .padding(.horizontal, TVLayout.horizontalPadding)
            .focusSection()

            if viewModel.hasMoreComics {
                HStack {
                    Spacer()
                    Button {
                        Task { await viewModel.loadMoreComics() }
                    } label: {
                        if viewModel.isLoadingMoreComics {
                            ProgressView()
                        } else {
                            Text("加载更多")
                        }
                    }
                    .buttonStyle(TVPillButtonStyle(isSelected: true))
                    .disabled(viewModel.isLoadingMoreComics)
                    Spacer()
                }
                .padding(.vertical, 20)
            }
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
                    Text("登录后即可同步并浏览该漫画源账号绑定的远程收藏夹。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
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

                if methods.contains(.webviewCompanion) || methods.isEmpty {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("手机扫码导入 Cookie / Session")
                            .font(.headline)

                        Text("tvOS 无内置网页浏览器。点击下方按钮开启局域网扫码页，在手机上完成网页登录并回传 Cookie 与 localStorage。")
                            .font(.callout)
                            .foregroundStyle(.secondary)

                        if let website = source.account?.loginWebsite, !website.isEmpty {
                            Text("目标登录页：\(website)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Button {
                            Task {
                                await appViewModel.presentLANCompanion(forSourceKey: source.key)
                            }
                        } label: {
                            Label("打开局域网扫码登录", systemImage: "qrcode")
                        }
                        .buttonStyle(TVPillButtonStyle(isSelected: true))
                    }
                    .padding(28)
                    .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 20))
                    .focusSection()
                }
            }
            .padding(.horizontal, TVLayout.horizontalPadding)
            .padding(.vertical, TVLayout.verticalPadding)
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
