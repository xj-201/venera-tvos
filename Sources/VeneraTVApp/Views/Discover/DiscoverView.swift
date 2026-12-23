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

private enum DiscoverFocusRow: Hashable {
    case sources
    case headerActions
    case exploreSubpages
    case emptyCategoryAction
    case partHeader(Int)
    case partShelf(Int)
    case mixedGrid(Int)
    case exploreGrid
    case loadMore
}

private typealias DiscoverFocusID = TVRowFocusItem<DiscoverFocusRow>

/// Tab 1: Discover page supporting source switching, explore shelves/grids/mixed feeds,
/// category entry, and rankings.
struct DiscoverView: View {
    let appViewModel: AppViewModel
    @Bindable var viewModel: DiscoverViewModel

    @Environment(TVSidebarNavigator.self) private var sidebarNavigator: TVSidebarNavigator?
    @State private var navPath: [DiscoverRoute] = []
    @State private var isSourceOrderPresented = false
    @FocusState private var focusedItem: DiscoverFocusID?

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
            .onExitCommand {
                guard navPath.isEmpty, !isSourceOrderPresented else { return }
                sidebarNavigator?.present()
            }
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
                    TagDrilldownSearchView(
                        appViewModel: appViewModel,
                        route: drilldownRoute,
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
                    title: "推荐页漫画源排序",
                    sources: viewModel.availableSources
                )
            }
        }
    }

    private var discoverContent: some View {
        ScrollViewReader { verticalProxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 36) {
                    Color.clear
                        .frame(height: 1)
                        .id("discover-scroll-top")

                    Text("推荐页")
                        .font(.title.weight(.bold))
                        .padding(.horizontal, TVLayout.horizontalPadding)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    sourcesChipsRow
                    headerActionsRow

                    if viewModel.explorePages.count > 1 {
                        exploreSubpageBar
                    }

                    exploreBody
                }
                .padding(.vertical, TVLayout.verticalPadding)
            }
            .onChange(of: focusedItem) { oldValue, newValue in
                guard navPath.isEmpty, !isSourceOrderPresented else { return }
                let cols = appViewModel.listColumnsPerRow
                let shouldReset = TVScrollResetPolicy.shouldScrollToTop(
                    oldValue: oldValue,
                    newValue: newValue,
                    orderedRows: orderedFocusRows,
                    gridColumns: cols,
                    isTopResetRow: { row in
                        switch row {
                        case .sources, .headerActions, .exploreSubpages, .emptyCategoryAction,
                             .partHeader(0), .partShelf(0), .mixedGrid(0), .exploreGrid:
                            return true
                        default:
                            return false
                        }
                    },
                    isMultiRowGrid: { row in
                        switch row {
                        case .exploreGrid, .mixedGrid:
                            return true
                        default:
                            return false
                        }
                    }
                )
                if shouldReset {
                    withAnimation(.easeOut(duration: 0.2)) {
                        verticalProxy.scrollTo("discover-scroll-top", anchor: .top)
                    }
                }
            }
        }
        .tvRowFocusNavigation(
            focus: $focusedItem,
            orderedRows: orderedFocusRows,
            isMultiRowGrid: { row in
                switch row {
                case .exploreGrid, .mixedGrid:
                    return true
                default:
                    return false
                }
            },
            gridColumns: appViewModel.listColumnsPerRow,
            preferredItem: preferredFocusItem(for:)
        )
    }

    private var headerActionsRow: some View {
        HStack(spacing: 16) {
            if viewModel.selectedSource?.supportsCategory == true {
                Button {
                    navPath.append(.categories)
                } label: {
                    Label("分类浏览", systemImage: "square.grid.2x2")
                }
                .buttonStyle(TVPillButtonStyle())
                .focused($focusedItem, equals: DiscoverFocusID(row: .headerActions, index: 0, id: "categories"))
            }

            if viewModel.selectedSource?.ranking != nil {
                Button {
                    navPath.append(.rankings)
                } label: {
                    Label("排行榜", systemImage: "chart.bar.fill")
                }
                .buttonStyle(TVPillButtonStyle())
                .focused($focusedItem, equals: DiscoverFocusID(row: .headerActions, index: 1, id: "rankings"))
            }

            Button {
                Task {
                    await viewModel.loadCurrentExplorePage(refresh: true)
                }
            } label: {
                Label("刷新", systemImage: "arrow.clockwise")
            }
            .buttonStyle(TVPillButtonStyle())
            .focused($focusedItem, equals: DiscoverFocusID(row: .headerActions, index: 2, id: "refresh"))

            Spacer()
        }
        .padding(.horizontal, TVLayout.horizontalPadding)
        .tvFullWidthFocusSection()
    }

    private var sourcesChipsRow: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    Color.clear
                        .frame(width: TVLayout.horizontalPadding, height: 1)
                        .id("sources-leading")

                    HStack(spacing: 18) {
                        // 「推荐」页名胶囊：位于源胶囊行首，仅作页面标识（不可聚焦切换）。
                        Text("推荐")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 22)
                            .frame(minHeight: 62)
                            .background(Capsule().fill(Color.veneraAccent.opacity(0.85)))
                            .accessibilityAddTraits(.isHeader)

                        let subsetKeys = viewModel.availableSources.map(\.key)
                        ForEach(Array(viewModel.availableSources.enumerated()), id: \.element.key) { index, source in
                            let item = DiscoverFocusID(row: .sources, index: index, id: source.key)
                            Button(source.name) {
                                Task {
                                    await viewModel.selectSource(source.key)
                                }
                            }
                            .buttonStyle(TVPillButtonStyle(isSelected: viewModel.selectedSourceKey == source.key))
                            .focused($focusedItem, equals: item)
                            .id(item)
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

                    Color.clear
                        .frame(width: TVLayout.horizontalPadding, height: 1)
                }
                .padding(.vertical, 12)
            }
            .onChange(of: focusedItem) { _, newValue in
                if let newValue, newValue.row == .sources {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        if newValue.index == 0 {
                            proxy.scrollTo("sources-leading", anchor: .leading)
                        } else {
                            proxy.scrollTo(newValue, anchor: .center)
                        }
                    }
                }
            }
        }
        .tvFullWidthFocusSection()
    }

    private var exploreSubpageBar: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    Color.clear
                        .frame(width: TVLayout.horizontalPadding, height: 1)
                        .id("explore-subpages-leading")

                    HStack(spacing: 16) {
                        ForEach(Array(viewModel.explorePages.enumerated()), id: \.element.id) { index, page in
                            let localizedTitle = viewModel.selectedSource?.localizedString(
                                page.title,
                                localeIdentifier: Locale.current.identifier
                            ) ?? page.title
                            let item = DiscoverFocusID(row: .exploreSubpages, index: index, id: "\(index)")

                            Button(localizedTitle) {
                                Task {
                                    await viewModel.selectExplorePage(index: index)
                                }
                            }
                            .buttonStyle(TVPillButtonStyle(
                                isSelected: viewModel.selectedExploreIndex == index
                            ))
                            .focused($focusedItem, equals: item)
                            .id(item)
                        }
                    }

                    Color.clear
                        .frame(width: TVLayout.horizontalPadding, height: 1)
                }
                .padding(.vertical, 12)
            }
            .onChange(of: focusedItem) { _, newValue in
                if let newValue, newValue.row == .exploreSubpages {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        if newValue.index == 0 {
                            proxy.scrollTo("explore-subpages-leading", anchor: .leading)
                        } else {
                            proxy.scrollTo(newValue, anchor: .center)
                        }
                    }
                }
            }
        }
        .tvFullWidthFocusSection()
    }

    @ViewBuilder
    private var exploreBody: some View {
        if viewModel.explorePages.isEmpty {
            if viewModel.selectedSource?.supportsCategory == true {
                VStack(spacing: 18) {
                    Image(systemName: "square.grid.2x2")
                        .font(.system(size: 56))
                        .foregroundStyle(.secondary)
                    Text("该漫画源仅支持分类浏览")
                        .font(.title3.weight(.semibold))
                    if appViewModel.showHelperCaptions {
                        Text("请打开「分类浏览」查看标签或排行榜内容。")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 680)
                    }
                    Button("打开分类浏览") {
                        navPath.append(.categories)
                    }
                    .buttonStyle(TVPillButtonStyle(isSelected: true))
                    .focused($focusedItem, equals: DiscoverFocusID(row: .emptyCategoryAction, index: 0, id: "open-cat"))
                    .padding(.top, 6)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(48)
                .tvFullWidthFocusSection()
            } else {
                TVEmptyStateView(
                    systemImage: "sparkles",
                    title: "暂无探索内容",
                    message: appViewModel.showHelperCaptions ? "当前漫画源未提供探索栏目。" : ""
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
                    message: viewModel.exploreErrorMessage
                        ?? (appViewModel.showHelperCaptions ? "此探索页使用了自定义覆写模式，请使用分类或搜索浏览。" : "")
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
        VStack(alignment: .leading, spacing: 42) {
            ForEach(Array(viewModel.exploreParts.enumerated()), id: \.offset) { idx, part in
                explorePartShelf(part, partIndex: idx)
            }
        }
    }

    private var mixedExploreList: some View {
        VStack(alignment: .leading, spacing: 42) {
            ForEach(Array(viewModel.exploreMixedItems.enumerated()), id: \.offset) { idx, item in
                switch item {
                case .part(let part):
                    explorePartShelf(part, partIndex: idx)
                case .comics(let comics):
                    let cols = appViewModel.listColumnsPerRow
                    TVComicGrid(
                        items: TVLayout.indexedComics(comics),
                        columns: cols
                    ) { entry in
                        discoverComicCard(entry.comic)
                            .focused($focusedItem, equals: DiscoverFocusID(row: .mixedGrid(idx), index: entry.index, id: entry.id))
                    }
                }
            }

            if viewModel.hasMoreExplorePages {
                loadMoreExploreButton
            }
        }
    }

    private func explorePartShelf(_ part: ExplorePart, partIndex: Int) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            if let target = part.viewMore, target.action != .unknown {
                HStack(spacing: 16) {
                    Text(part.title)
                        .font(.title3.weight(.bold))

                    Spacer()

                    Button {
                        Task {
                            await appViewModel.handlePageJump(target)
                        }
                    } label: {
                        Label("查看更多", systemImage: "chevron.right")
                    }
                    .buttonStyle(TVPillButtonStyle())
                    .focused($focusedItem, equals: DiscoverFocusID(row: .partHeader(partIndex), index: 0, id: "more-\(partIndex)"))
                }
                .padding(.horizontal, TVLayout.horizontalPadding)
                .tvFullWidthFocusSection()
            } else {
                Text(part.title)
                    .font(.title3.weight(.bold))
                    .padding(.horizontal, TVLayout.horizontalPadding)
            }

            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 0) {
                        Color.clear
                            .frame(width: TVLayout.horizontalPadding, height: 1)
                            .id("shelf-\(partIndex)-leading")

                        LazyHStack(alignment: .top, spacing: TVLayout.gridSpacing(forColumns: appViewModel.listColumnsPerRow)) {
                            ForEach(TVLayout.indexedComics(part.comics)) { entry in
                                let cardItem = DiscoverFocusID(row: .partShelf(partIndex), index: entry.index, id: entry.id)
                                discoverComicCard(entry.comic)
                                    .focused($focusedItem, equals: cardItem)
                                    .id(cardItem)
                            }
                        }

                        Color.clear
                            .frame(width: TVLayout.horizontalPadding, height: 1)
                    }
                    .padding(.vertical, 22)
                }
                .onChange(of: focusedItem) { _, newValue in
                    if let newValue, newValue.row == .partShelf(partIndex) && newValue.index == 0 {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            proxy.scrollTo("shelf-\(partIndex)-leading", anchor: .leading)
                        }
                    }
                }
            }
            .tvFullWidthFocusSection()
        }
    }

    private func comicGridSection(comics: [Comic]) -> some View {
        VStack(spacing: 32) {
            if comics.isEmpty {
                TVEmptyStateView(
                    systemImage: "books.vertical",
                    title: "暂无漫画",
                    message: appViewModel.showHelperCaptions ? "当前页面没有返回可展示的漫画条目。" : ""
                )
            } else {
                let cols = appViewModel.listColumnsPerRow
                let indexed = TVLayout.indexedComics(comics)
                TVComicGrid(
                    items: indexed,
                    columns: cols,
                    onReachBottom: viewModel.hasMoreExplorePages ? {
                        Task { await viewModel.loadMoreExplore() }
                    } : nil
                ) { entry in
                    discoverComicCard(entry.comic)
                        .focused($focusedItem, equals: DiscoverFocusID(row: .exploreGrid, index: entry.index, id: entry.id))
                }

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
                guard !viewModel.isLoadingMoreExplore else { return }
                Task { await viewModel.loadMoreExplore() }
            } label: {
                if viewModel.isLoadingMoreExplore {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("正在加载…")
                    }
                } else {
                    Text("加载更多")
                }
            }
            .buttonStyle(TVPillButtonStyle(isSelected: true))
            .focused($focusedItem, equals: DiscoverFocusID(row: .loadMore, index: 0, id: "load-more"))
            Spacer()
        }
        .padding(.vertical, 24)
        .tvFullWidthFocusSection()
    }

    private func discoverComicCard(_ comic: Comic) -> some View {
        ComicCardView(
            comic: comic,
            imageCache: appViewModel.imageCache,
            showFavoriteBadge: true,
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

    // MARK: - Row Focus Order

    private var orderedFocusRows: [DiscoverFocusRow] {
        var rows: [DiscoverFocusRow] = [.sources, .headerActions]
        if viewModel.explorePages.count > 1 {
            rows.append(.exploreSubpages)
        }

        if viewModel.explorePages.isEmpty {
            if viewModel.selectedSource?.supportsCategory == true {
                rows.append(.emptyCategoryAction)
            }
        } else if let currentPage = viewModel.selectedExplorePage {
            switch currentPage.type {
            case .singlePageWithMultiPart:
                for (idx, part) in viewModel.exploreParts.enumerated() {
                    if let target = part.viewMore, target.action != .unknown {
                        rows.append(.partHeader(idx))
                    }
                    if !part.comics.isEmpty {
                        rows.append(.partShelf(idx))
                    }
                }
            case .multiPageComicList:
                if !viewModel.exploreComics.isEmpty {
                    rows.append(.exploreGrid)
                    if viewModel.hasMoreExplorePages {
                        rows.append(.loadMore)
                    }
                }
            case .mixed:
                for (idx, item) in viewModel.exploreMixedItems.enumerated() {
                    switch item {
                    case .part(let part):
                        if let target = part.viewMore, target.action != .unknown {
                            rows.append(.partHeader(idx))
                        }
                        if !part.comics.isEmpty {
                            rows.append(.partShelf(idx))
                        }
                    case .comics(let comics):
                        if !comics.isEmpty {
                            rows.append(.mixedGrid(idx))
                        }
                    }
                }
                if viewModel.hasMoreExplorePages {
                    rows.append(.loadMore)
                }
            case .override:
                break
            }
        }
        return rows
    }

    private func preferredFocusItem(for row: DiscoverFocusRow) -> DiscoverFocusID? {
        switch row {
        case .headerActions:
            if viewModel.selectedSource?.supportsCategory == true {
                return DiscoverFocusID(row: .headerActions, index: 0, id: "categories")
            }
            if viewModel.selectedSource?.ranking != nil {
                return DiscoverFocusID(row: .headerActions, index: 1, id: "rankings")
            }
            return DiscoverFocusID(row: .headerActions, index: 2, id: "refresh")

        case .sources:
            guard !viewModel.availableSources.isEmpty else { return nil }
            if let key = viewModel.selectedSourceKey,
               let idx = viewModel.availableSources.firstIndex(where: { $0.key == key }) {
                return DiscoverFocusID(row: .sources, index: idx, id: key)
            }
            return DiscoverFocusID(row: .sources, index: 0, id: viewModel.availableSources[0].key)

        case .exploreSubpages:
            guard viewModel.explorePages.count > 1 else { return nil }
            let idx = viewModel.explorePages.indices.contains(viewModel.selectedExploreIndex)
                ? viewModel.selectedExploreIndex
                : 0
            return DiscoverFocusID(row: .exploreSubpages, index: idx, id: "\(idx)")

        case .emptyCategoryAction:
            return DiscoverFocusID(row: .emptyCategoryAction, index: 0, id: "open-cat")

        case .partHeader(let idx):
            return DiscoverFocusID(row: .partHeader(idx), index: 0, id: "more-\(idx)")

        case .partShelf(let idx):
            let comics: [Comic]
            if viewModel.selectedExplorePage?.type == .mixed {
                guard viewModel.exploreMixedItems.indices.contains(idx),
                      case .part(let part) = viewModel.exploreMixedItems[idx] else { return nil }
                comics = part.comics
            } else {
                guard viewModel.exploreParts.indices.contains(idx) else { return nil }
                comics = viewModel.exploreParts[idx].comics
            }
            guard let first = comics.first else { return nil }
            return DiscoverFocusID(row: .partShelf(idx), index: 0, id: first.uniqueID)

        case .mixedGrid(let idx):
            guard viewModel.exploreMixedItems.indices.contains(idx),
                  case .comics(let comics) = viewModel.exploreMixedItems[idx],
                  let first = comics.first else { return nil }
            return DiscoverFocusID(row: .mixedGrid(idx), index: 0, id: first.uniqueID)

        case .exploreGrid:
            guard let first = viewModel.exploreComics.first else { return nil }
            return DiscoverFocusID(row: .exploreGrid, index: 0, id: first.uniqueID)

        case .loadMore:
            return DiscoverFocusID(row: .loadMore, index: 0, id: "load-more")
        }
    }
}
