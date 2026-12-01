import SwiftUI
import VeneraCore

/// Navigation routes inside the Search tab's `NavigationStack`.
enum SearchRoute: Hashable {
    case drilldown(sourceKey: String)
    case comic(ComicRoute)
    case tagSearch(TagSearchRoute)
    case tagDrilldown(TagDrilldownRoute)
}

/// Tab 2: Multi-source concurrent search with Siri Remote dictation / Continuity Keyboard,
/// search history chips, source filter chips, and per-source horizontal result shelves.
struct AggregatedSearchView: View {
    let appViewModel: AppViewModel
    @Bindable var viewModel: SearchViewModel

    @State private var navPath: [SearchRoute] = []

    var body: some View {
        NavigationStack(path: $navPath) {
            Group {
                if viewModel.searchableSources.isEmpty {
                    TVNoSourcesOnboardingView(appViewModel: appViewModel)
                } else {
                    AggregatedSearchContentView(
                        appViewModel: appViewModel,
                        viewModel: viewModel,
                        onSelectComic: { comic in
                            navPath.append(.comic(ComicRoute(comic: comic)))
                        },
                        onOpenDrilldown: { sourceKey in
                            Task {
                                await viewModel.openDrilldown(for: sourceKey)
                            }
                        }
                    )
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: SearchRoute.self) { route in
                switch route {
                case .drilldown:
                    SourceSearchResultView(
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
            .onChange(of: viewModel.drilldownSource?.key) { _, newKey in
                guard let newKey else { return }
                let targetRoute = SearchRoute.drilldown(sourceKey: newKey)
                if navPath.last != targetRoute {
                    navPath.append(targetRoute)
                }
            }
            .onChange(of: navPath) { _, updatedPath in
                let stillInDrilldown = updatedPath.contains {
                    if case .drilldown = $0 { return true }
                    return false
                }
                if !stillInDrilldown && viewModel.drilldownSource != nil {
                    viewModel.closeDrilldown()
                }
            }
        }
    }
}

/// Embedded aggregated search screen pushed onto the active tab's `NavigationStack` when tapping
/// a tag in `ComicDetailView`, preserving layer-by-layer Back navigation back to the detail page.
struct TagAggregatedSearchView: View {
    let appViewModel: AppViewModel
    let route: TagSearchRoute
    let onSelectComic: (Comic) -> Void
    let onOpenDrilldown: (TagDrilldownRoute) -> Void

    @State private var sessionViewModel: SearchViewModel
    @State private var hasTriggeredInitialSearch = false

    init(
        appViewModel: AppViewModel,
        route: TagSearchRoute,
        onSelectComic: @escaping (Comic) -> Void,
        onOpenDrilldown: @escaping (TagDrilldownRoute) -> Void
    ) {
        self.appViewModel = appViewModel
        self.route = route
        self.onSelectComic = onSelectComic
        self.onOpenDrilldown = onOpenDrilldown
        _sessionViewModel = State(
            initialValue: appViewModel.tagSearchSession(
                for: route.id,
                initialKeyword: route.keyword
            )
        )
    }

    var body: some View {
        Group {
            if sessionViewModel.searchableSources.isEmpty {
                TVNoSourcesOnboardingView(appViewModel: appViewModel)
            } else {
                AggregatedSearchContentView(
                    appViewModel: appViewModel,
                    viewModel: sessionViewModel,
                    headerTitle: "标签聚合搜索：\(route.keyword)",
                    onSelectComic: onSelectComic,
                    onOpenDrilldown: { sourceKey in
                        Task {
                            await sessionViewModel.openDrilldown(for: sourceKey)
                            let activeKeyword = sessionViewModel.lastSearchedKeyword.isEmpty
                                ? route.keyword
                                : sessionViewModel.lastSearchedKeyword
                            onOpenDrilldown(
                                TagDrilldownRoute(
                                    sessionId: route.id,
                                    sourceKey: sourceKey,
                                    keyword: activeKeyword
                                )
                            )
                        }
                    }
                )
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .task {
            guard !hasTriggeredInitialSearch else { return }
            hasTriggeredInitialSearch = true
            await sessionViewModel.search(keyword: route.keyword)
        }
    }
}

/// Reusable multi-source aggregated search UI shared between Tab 2 and pushed tag searches.
struct AggregatedSearchContentView: View {
    let appViewModel: AppViewModel
    @Bindable var viewModel: SearchViewModel
    var headerTitle: String? = nil
    let onSelectComic: (Comic) -> Void
    let onOpenDrilldown: (String) -> Void

    @FocusState private var isSearchFieldFocused: Bool

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 32) {
                if let headerTitle, !headerTitle.isEmpty {
                    Text(headerTitle)
                        .font(.title3.weight(.bold))
                        .padding(.horizontal, TVLayout.horizontalPadding)
                }

                searchInputSection
                sourceFilterSection

                if !viewModel.searchHistory.isEmpty {
                    searchHistorySection
                }

                resultsSection
            }
            .padding(.vertical, TVLayout.verticalPadding)
        }
    }

    private var searchInputSection: some View {
        HStack(spacing: 20) {
            TextField("输入漫画名、作者或标签（支持 Siri 听写 / 手机键盘输入）", text: $viewModel.keyword)
                .focused($isSearchFieldFocused)
                .submitLabel(.search)
                .onSubmit {
                    Task { await viewModel.search() }
                }

            Button {
                Task { await viewModel.search() }
            } label: {
                Label(viewModel.isSearching ? "搜索中" : "搜索", systemImage: "magnifyingglass")
            }
            .buttonStyle(TVPillButtonStyle(isSelected: true))

            if viewModel.isSearching {
                Button("取消") {
                    viewModel.cancelSearch()
                }
                .buttonStyle(TVPillButtonStyle())
            }
        }
        .padding(.horizontal, TVLayout.horizontalPadding)
        .focusSection()
    }

    private var sourceFilterSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 16) {
                Text("搜索源筛选（已选 \(viewModel.selectedSourceKeys.count)/\(viewModel.searchableSources.count)）")
                    .font(.headline)
                    .foregroundStyle(.secondary)

                Spacer()

                Button("全选") {
                    viewModel.selectAllSources()
                }
                .buttonStyle(TVPillButtonStyle())
            }
            .padding(.horizontal, TVLayout.horizontalPadding)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 16) {
                    ForEach(viewModel.searchableSources) { source in
                        let selected = viewModel.isSourceSelected(source.key)
                        Button {
                            viewModel.toggleSourceSelection(source.key)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                Text(source.name)
                            }
                        }
                        .buttonStyle(TVPillButtonStyle(isSelected: selected, tint: .indigo))
                    }
                }
                .padding(.horizontal, TVLayout.horizontalPadding)
                .padding(.vertical, 6)
            }
        }
        .focusSection()
    }

    private var searchHistorySection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("搜索历史")
                    .font(.headline)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("清空历史") {
                    viewModel.clearSearchHistory()
                }
                .buttonStyle(TVPillButtonStyle())
            }
            .padding(.horizontal, TVLayout.horizontalPadding)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 14) {
                    ForEach(viewModel.searchHistory, id: \.self) { term in
                        Button(term) {
                            Task {
                                await viewModel.search(keyword: term)
                            }
                        }
                        .buttonStyle(TVPillButtonStyle())
                        .contextMenu {
                            Button("搜索「\(term)」") {
                                Task { await viewModel.search(keyword: term) }
                            }
                            Button("删除此记录", role: .destructive) {
                                viewModel.removeSearchHistory(term)
                            }
                        }
                    }
                }
                .padding(.horizontal, TVLayout.horizontalPadding)
                .padding(.vertical, 6)
            }
        }
        .focusSection()
    }

    @ViewBuilder
    private var resultsSection: some View {
        if viewModel.groups.isEmpty {
            TVEmptyStateView(
                systemImage: "magnifyingglass",
                title: "跨源聚合搜索",
                message: "输入关键词后将并发检索已勾选的漫画源，并按漫画源分组展示结果。"
            )
            .padding(.top, 24)
        } else {
            LazyVStack(alignment: .leading, spacing: 40) {
                ForEach(viewModel.groups) { group in
                    searchGroupShelf(group)
                }
            }
        }
    }

    private func searchGroupShelf(_ group: AggregatedSearchGroup) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 16) {
                Text(group.sourceName)
                    .font(.title3.weight(.bold))

                if case .loaded(let page) = group.status {
                    Text("\(page.comics.count) 条结果\(group.hasMore ? "+" : "")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button {
                    onOpenDrilldown(group.sourceKey)
                } label: {
                    Label("深入搜索 / 筛选", systemImage: "chevron.right")
                }
                .buttonStyle(TVPillButtonStyle())
            }
            .padding(.horizontal, TVLayout.horizontalPadding)

            switch group.status {
            case .loading:
                HStack(spacing: 14) {
                    ProgressView()
                    Text("正在检索 \(group.sourceName)…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, TVLayout.horizontalPadding)
                .padding(.vertical, 48)

            case .failed(let message):
                HStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                .padding(.horizontal, TVLayout.horizontalPadding)
                .padding(.vertical, 28)

            case .loaded(let page):
                if page.comics.isEmpty {
                    Text("未在该漫画源中找到匹配作品")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, TVLayout.horizontalPadding)
                        .padding(.vertical, 28)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 36) {
                            ForEach(page.comics) { comic in
                                ComicCardView(
                                    comic: comic,
                                    imageCache: appViewModel.imageCache,
                                    onSelect: {
                                        onSelectComic(comic)
                                    }
                                ) {
                                    Button("查看详情") {
                                        onSelectComic(comic)
                                    }
                                    Button("在「\(group.sourceName)」中查看更多") {
                                        onOpenDrilldown(group.sourceKey)
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, TVLayout.horizontalPadding)
                        .padding(.vertical, 16)
                    }
                }
            }
        }
        .focusSection()
    }
}
