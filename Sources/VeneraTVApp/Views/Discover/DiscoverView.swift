import SwiftUI
import VeneraCore

/// Navigation routes inside the Discover tab's `NavigationStack`.
enum DiscoverRoute: Hashable {
    case categories
    case categoryComics(String)
    case rankings
    case comic(ComicRoute)
    case tagSearch(TagSearchRoute)
    case tagDrilldown(TagDrilldownRoute)
}

/// Tab 1: Discover page supporting source switching, explore shelves/grids/mixed feeds,
/// category entry, and rankings.
struct DiscoverView: View {
    let appViewModel: AppViewModel
    @Bindable var viewModel: DiscoverViewModel

    @State private var navPath: [DiscoverRoute] = []
    @State private var isSourceOrderPresented = false
    @FocusState private var focusedSourceKey: String?

    var body: some View {
        NavigationStack(path: $navPath) {
            Group {
                if viewModel.availableSources.isEmpty {
                    TVNoSourcesOnboardingView(appViewModel: appViewModel)
                } else {
                    discoverContent
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: DiscoverRoute.self) { route in
                switch route {
                case .categories:
                    CategoryBrowseView(
                        appViewModel: appViewModel,
                        viewModel: viewModel,
                        onOpenRankings: {
                            navPath.append(.rankings)
                        }
                    )
                case .categoryComics:
                    CategoryComicsView(
                        appViewModel: appViewModel,
                        viewModel: viewModel,
                        onSelectComic: { comic in
                            navPath.append(.comic(ComicRoute(comic: comic)))
                        }
                    )
                case .rankings:
                    RankingComicsView(
                        appViewModel: appViewModel,
                        viewModel: viewModel,
                        onSelectComic: { comic in
                            navPath.append(.comic(ComicRoute(comic: comic)))
                        }
                    )
                case .comic(let comicRoute):
                    ComicDetailView(
                        appViewModel: appViewModel,
                        comicId: comicRoute.comicId,
                        sourceKey: comicRoute.sourceKey,
                        initialComic: comicRoute.initialComic,
                        onSelectComic: { nextComic in
                            navPath.append(.comic(ComicRoute(comic: nextComic)))
                        },
                        onSearchTag: { tagKeyword in
                            navPath.append(.tagSearch(TagSearchRoute(keyword: tagKeyword)))
                        }
                    )
                case .tagSearch(let tagRoute):
                    TagAggregatedSearchView(
                        appViewModel: appViewModel,
                        route: tagRoute,
                        onSelectComic: { comic in
                            navPath.append(.comic(ComicRoute(comic: comic)))
                        },
                        onOpenDrilldown: { drilldownRoute in
                            navPath.append(.tagDrilldown(drilldownRoute))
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
                            navPath.append(.comic(ComicRoute(comic: comic)))
                        }
                    )
                }
            }
            .onChange(of: viewModel.selectedCategory) { _, newValue in
                guard let category = newValue else { return }
                let token = "\(category)@\(viewModel.selectedCategoryParam ?? "")"
                let targetRoute = DiscoverRoute.categoryComics(token)
                if navPath.last != targetRoute {
                    navPath.append(targetRoute)
                }
            }
            .onChange(of: navPath) { _, updatedPath in
                let stillViewingCategory = updatedPath.contains {
                    if case .categoryComics = $0 { return true }
                    return false
                }
                if !stillViewingCategory && viewModel.selectedCategory != nil {
                    viewModel.clearCategorySelection()
                }
            }
            .sheet(isPresented: $isSourceOrderPresented) {
                SourceOrderSheet(
                    appViewModel: appViewModel,
                    title: "发现页漫画源排序",
                    sources: viewModel.availableSources
                )
            }
        }
    }

    private var discoverContent: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 36) {
                sourceSwitcherBar

                if !viewModel.explorePages.isEmpty {
                    exploreSubpageBar
                }

                exploreBody
            }
            .padding(.vertical, TVLayout.verticalPadding)
        }
    }

    private var sourceSwitcherBar: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 16) {
                Text("漫画源")
                    .font(.headline)
                    .foregroundStyle(.secondary)

                Spacer()

                if viewModel.selectedSource?.supportsCategory == true {
                    Button {
                        navPath.append(.categories)
                    } label: {
                        Label("分类浏览", systemImage: "square.grid.2x2")
                    }
                    .buttonStyle(TVPillButtonStyle())
                }

                if viewModel.selectedSource?.ranking != nil {
                    Button {
                        navPath.append(.rankings)
                    } label: {
                        Label("排行榜", systemImage: "chart.bar.fill")
                    }
                    .buttonStyle(TVPillButtonStyle())
                }

                Button {
                    isSourceOrderPresented = true
                } label: {
                    Label("排序", systemImage: "arrow.up.arrow.down")
                }
                .buttonStyle(TVPillButtonStyle())

                Button {
                    Task {
                        await viewModel.loadCurrentExplorePage(refresh: true)
                    }
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                }
                .buttonStyle(TVPillButtonStyle())
            }
            .padding(.horizontal, TVLayout.horizontalPadding)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 18) {
                    let subsetKeys = viewModel.availableSources.map(\.key)
                    ForEach(Array(viewModel.availableSources.enumerated()), id: \.element.key) { index, source in
                        Button(source.name) {
                            Task {
                                await viewModel.selectSource(source.key)
                            }
                        }
                        .buttonStyle(TVPillButtonStyle(isSelected: viewModel.selectedSourceKey == source.key))
                        .focused($focusedSourceKey, equals: source.key)
                        .contextMenu {
                            if index > 0 {
                                Button("置顶") {
                                    Task { await appViewModel.moveSourceToFirst(key: source.key) }
                                }
                                Button("前移一位") {
                                    Task { await appViewModel.moveSource(key: source.key, step: -1, withinSubsetKeys: subsetKeys) }
                                }
                            }
                            if index < viewModel.availableSources.count - 1 {
                                Button("后移一位") {
                                    Task { await appViewModel.moveSource(key: source.key, step: 1, withinSubsetKeys: subsetKeys) }
                                }
                            }
                            Button("打开源排序管理") {
                                isSourceOrderPresented = true
                            }
                        }
                    }
                }
                .padding(.horizontal, TVLayout.horizontalPadding)
                .padding(.vertical, 8)
            }
        }
        .focusSection()
    }

    private var exploreSubpageBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 16) {
                ForEach(Array(viewModel.explorePages.enumerated()), id: \.element.id) { index, page in
                    let localizedTitle = viewModel.selectedSource?.localizedString(
                        page.title,
                        localeIdentifier: Locale.current.identifier
                    ) ?? page.title

                    Button(localizedTitle) {
                        Task {
                            await viewModel.selectExplorePage(index: index)
                        }
                    }
                    .buttonStyle(TVPillButtonStyle(
                        isSelected: viewModel.selectedExploreIndex == index,
                        tint: .teal
                    ))
                }
            }
            .padding(.horizontal, TVLayout.horizontalPadding)
            .padding(.vertical, 6)
        }
        .focusSection()
    }

    @ViewBuilder
    private var exploreBody: some View {
        if viewModel.explorePages.isEmpty {
            if viewModel.selectedSource?.supportsCategory == true {
                TVEmptyStateView(
                    systemImage: "square.grid.2x2",
                    title: "该漫画源仅支持分类浏览",
                    message: "请打开「分类浏览」查看标签或排行榜内容。",
                    actionTitle: "打开分类浏览"
                ) {
                    navPath.append(.categories)
                }
            } else {
                TVEmptyStateView(
                    systemImage: "sparkles",
                    title: "暂无探索内容",
                    message: "当前漫画源未提供探索栏目。"
                )
            }
        } else if viewModel.isLoadingExplore && isExploreContentEmpty {
            VStack(spacing: 16) {
                ProgressView()
                Text("正在加载探索内容…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 120)
        } else if let error = viewModel.exploreErrorMessage, isExploreContentEmpty {
            TVErrorRetryView(message: error) {
                Task {
                    await viewModel.loadCurrentExplorePage(refresh: true)
                }
            }
        } else if let currentPage = viewModel.selectedExplorePage {
            switch currentPage.type {
            case .singlePageWithMultiPart:
                multiPartExploreList
            case .multiPageComicList:
                comicGridSection(comics: viewModel.exploreComics)
            case .mixed:
                mixedExploreList
            case .override:
                TVEmptyStateView(
                    systemImage: "exclamationmark.circle",
                    title: "暂不支持的探索页面格式",
                    message: viewModel.exploreErrorMessage ?? "此探索页使用了自定义覆写模式，请使用分类或搜索浏览。"
                )
            }
        }
    }

    private var isExploreContentEmpty: Bool {
        viewModel.exploreParts.isEmpty &&
        viewModel.exploreComics.isEmpty &&
        viewModel.exploreMixedItems.isEmpty
    }

    private var multiPartExploreList: some View {
        LazyVStack(alignment: .leading, spacing: 42) {
            ForEach(viewModel.exploreParts) { part in
                explorePartShelf(part)
            }
        }
    }

    private var mixedExploreList: some View {
        LazyVStack(alignment: .leading, spacing: 42) {
            ForEach(Array(viewModel.exploreMixedItems.enumerated()), id: \.offset) { _, item in
                switch item {
                case .part(let part):
                    explorePartShelf(part)
                case .comics(let comics):
                    LazyVGrid(columns: TVLayout.posterGridColumns, spacing: TVLayout.cardSpacing) {
                        ForEach(comics) { comic in
                            discoverComicCard(comic)
                        }
                    }
                    .padding(.horizontal, TVLayout.horizontalPadding)
                    .focusSection()
                }
            }

            if viewModel.hasMoreExplorePages {
                loadMoreExploreButton
            }
        }
    }

    private func explorePartShelf(_ part: ExplorePart) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 16) {
                Text(part.title)
                    .font(.title3.weight(.bold))

                Spacer()

                if let target = part.viewMore, target.action != .unknown {
                    Button {
                        Task {
                            await appViewModel.handlePageJump(target)
                        }
                    } label: {
                        Label("查看更多", systemImage: "chevron.right")
                    }
                    .buttonStyle(TVPillButtonStyle())
                }
            }
            .padding(.horizontal, TVLayout.horizontalPadding)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 36) {
                    ForEach(part.comics) { comic in
                        discoverComicCard(comic)
                    }
                }
                .padding(.horizontal, TVLayout.horizontalPadding)
                .padding(.vertical, 16)
            }
        }
        .focusSection()
    }

    private func comicGridSection(comics: [Comic]) -> some View {
        VStack(spacing: 32) {
            if comics.isEmpty {
                TVEmptyStateView(
                    systemImage: "books.vertical",
                    title: "暂无漫画",
                    message: "当前页面没有返回可展示的漫画条目。"
                )
            } else {
                LazyVGrid(columns: TVLayout.posterGridColumns, spacing: TVLayout.cardSpacing) {
                    ForEach(comics) { comic in
                        discoverComicCard(comic)
                            .onAppear {
                                if comic.id == comics.last?.id, viewModel.hasMoreExplorePages {
                                    Task { await viewModel.loadMoreExplore() }
                                }
                            }
                    }
                }
                .padding(.horizontal, TVLayout.horizontalPadding)
                .focusSection()

                if viewModel.hasMoreExplorePages {
                    loadMoreExploreButton
                }
            }
        }
    }

    private var loadMoreExploreButton: some View {
        HStack {
            Spacer()
            Button {
                Task { await viewModel.loadMoreExplore() }
            } label: {
                if viewModel.isLoadingMoreExplore {
                    ProgressView()
                } else {
                    Text("加载更多")
                }
            }
            .buttonStyle(TVPillButtonStyle(isSelected: true))
            .disabled(viewModel.isLoadingMoreExplore)
            Spacer()
        }
        .padding(.vertical, 24)
    }

    private func discoverComicCard(_ comic: Comic) -> some View {
        ComicCardView(
            comic: comic,
            imageCache: appViewModel.imageCache,
            onSelect: {
                navPath.append(.comic(ComicRoute(comic: comic)))
            }
        ) {
            Button("查看详情") {
                navPath.append(.comic(ComicRoute(comic: comic)))
            }
            Button("聚合搜索同名作品") {
                Task {
                    appViewModel.searchViewModel.keyword = comic.title
                    appViewModel.selectedTab = .search
                    await appViewModel.searchViewModel.search(keyword: comic.title)
                }
            }
        }
    }
}
