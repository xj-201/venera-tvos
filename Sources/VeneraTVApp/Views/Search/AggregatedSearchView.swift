import SwiftUI
import VeneraCore

/// Navigation routes inside the Search tab's `NavigationStack`.
enum SearchRoute: Hashable {
    case drilldown(sourceKey: String)
    case comic(ComicRoute)
}

/// Tab 2: Multi-source concurrent search with Siri Remote dictation / Continuity Keyboard,
/// search history chips, source filter chips, and per-source horizontal result shelves.
struct AggregatedSearchView: View {
    let appViewModel: AppViewModel
    @Bindable var viewModel: SearchViewModel

    @State private var navPath: [SearchRoute] = []
    @FocusState private var isSearchFieldFocused: Bool

    var body: some View {
        NavigationStack(path: $navPath) {
            Group {
                if viewModel.searchableSources.isEmpty {
                    TVNoSourcesOnboardingView(appViewModel: appViewModel)
                } else {
                    searchContent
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

    private var searchContent: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 32) {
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
                    Task {
                        await viewModel.openDrilldown(for: group.sourceKey)
                    }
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
                                        navPath.append(.comic(ComicRoute(comic: comic)))
                                    }
                                ) {
                                    Button("查看详情") {
                                        navPath.append(.comic(ComicRoute(comic: comic)))
                                    }
                                    Button("在「\(group.sourceName)」中查看更多") {
                                        Task {
                                            await viewModel.openDrilldown(for: group.sourceKey)
                                        }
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
