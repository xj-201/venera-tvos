import SwiftUI
import VeneraCore

private enum CategoryComicsFocusRow: Hashable {
    case optionGroup(Int)
    case comicsGrid
    case loadMore
}

/// Filtered & paginated comic grid for a selected category (`categoryComics`).
struct CategoryComicsView: View {
    let appViewModel: AppViewModel
    @Bindable var viewModel: DiscoverViewModel
    let onSelectComic: (Comic) -> Void

    @FocusState private var focusedItem: TVRowFocusItem<CategoryComicsFocusRow>?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 32) {
                if !viewModel.categoryOptionGroups.isEmpty {
                    filterGroupsBar
                }

                if viewModel.isLoadingCategory && viewModel.categoryComics.isEmpty {
                    ProgressView("正在加载分类漫画…")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 120)
                } else if let error = viewModel.categoryErrorMessage, viewModel.categoryComics.isEmpty {
                    TVErrorRetryView(message: error) {
                        Task { await viewModel.reloadSelectedCategoryComics() }
                    }
                } else if viewModel.categoryComics.isEmpty {
                    TVEmptyStateView(
                        systemImage: "books.vertical",
                        title: "该分类下暂无漫画",
                        message: "尝试调整筛选条件或返回上一级重新选择。"
                    )
                } else {
                    LazyVGrid(columns: TVLayout.posterGridColumns, spacing: TVLayout.cardSpacing) {
                        ForEach(Array(viewModel.categoryComics.enumerated()), id: \.element.id) { idx, comic in
                            ComicCardView(
                                comic: comic,
                                imageCache: appViewModel.imageCache,
                                onSelect: { onSelectComic(comic) }
                            )
                            .focused($focusedItem, equals: TVRowFocusItem(row: .comicsGrid, index: idx, id: comic.uniqueID))
                            .onAppear {
                                if comic.id == viewModel.categoryComics.last?.id,
                                   viewModel.hasMoreCategoryPages {
                                    Task { await viewModel.loadMoreCategoryComics() }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, TVLayout.horizontalPadding)
                    .tvFullWidthFocusSection()

                    if viewModel.hasMoreCategoryPages {
                        HStack {
                            Spacer()
                            Button {
                                Task { await viewModel.loadMoreCategoryComics() }
                            } label: {
                                if viewModel.isLoadingMoreCategory {
                                    ProgressView()
                                } else {
                                    Text("加载下一页")
                                }
                            }
                            .buttonStyle(TVPillButtonStyle(isSelected: true))
                            .focused($focusedItem, equals: TVRowFocusItem(row: .loadMore, index: 0, id: "load-more"))
                            .disabled(viewModel.isLoadingMoreCategory)
                            Spacer()
                        }
                        .padding(.vertical, 20)
                        .tvFullWidthFocusSection()
                    }
                }
            }
            .padding(.vertical, TVLayout.verticalPadding)
        }
        .toolbar(.hidden, for: .navigationBar)
        .tvRowFocusNavigation(
            focus: $focusedItem,
            orderedRows: orderedRows,
            isMultiRowGrid: { $0 == .comicsGrid },
            preferredItem: preferredItem(for:)
        )
    }

    private var filterGroupsBar: some View {
        VStack(alignment: .leading, spacing: 18) {
            ForEach(Array(viewModel.categoryOptionGroups.enumerated()), id: \.element.id) { groupIndex, group in
                VStack(alignment: .leading, spacing: 12) {
                    if !group.label.isEmpty {
                        Text(group.label)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, TVLayout.horizontalPadding)
                    }

                    ScrollViewReader { proxy in
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 14) {
                                let selectedValue = viewModel.selectedCategoryOptions.indices.contains(groupIndex)
                                    ? viewModel.selectedCategoryOptions[groupIndex]
                                    : group.defaultValue
                                ForEach(Array(group.options.enumerated()), id: \.element.id) { optIdx, option in
                                    let item = TVRowFocusItem(row: .optionGroup(groupIndex), index: optIdx, id: option.value)
                                    Button(option.label) {
                                        Task {
                                            await viewModel.selectCategoryOption(groupIndex: groupIndex, value: option.value)
                                        }
                                    }
                                    .buttonStyle(TVPillButtonStyle(isSelected: selectedValue == option.value))
                                    .focused($focusedItem, equals: item)
                                    .id(item)
                                }
                            }
                            .padding(.horizontal, TVLayout.horizontalPadding)
                            .padding(.vertical, 4)
                        }
                        .onChange(of: focusedItem) { _, newValue in
                            if let newValue, newValue.row == .optionGroup(groupIndex) {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    proxy.scrollTo(newValue, anchor: newValue.index == 0 ? .leading : .center)
                                }
                            }
                        }
                    }
                    .tvFullWidthFocusSection()
                }
            }
        }
    }

    private var orderedRows: [CategoryComicsFocusRow] {
        var rows: [CategoryComicsFocusRow] = viewModel.categoryOptionGroups.indices.map { .optionGroup($0) }
        if !viewModel.categoryComics.isEmpty {
            rows.append(.comicsGrid)
            if viewModel.hasMoreCategoryPages {
                rows.append(.loadMore)
            }
        }
        return rows
    }

    private func preferredItem(for row: CategoryComicsFocusRow) -> TVRowFocusItem<CategoryComicsFocusRow>? {
        switch row {
        case .optionGroup(let groupIndex):
            guard viewModel.categoryOptionGroups.indices.contains(groupIndex) else { return nil }
            let options = viewModel.categoryOptionGroups[groupIndex].options
            guard !options.isEmpty else { return nil }
            let selectedValue = viewModel.selectedCategoryOptions.indices.contains(groupIndex)
                ? viewModel.selectedCategoryOptions[groupIndex]
                : viewModel.categoryOptionGroups[groupIndex].defaultValue
            if let idx = options.firstIndex(where: { $0.value == selectedValue }) {
                return TVRowFocusItem(row: .optionGroup(groupIndex), index: idx, id: options[idx].value)
            }
            return TVRowFocusItem(row: .optionGroup(groupIndex), index: 0, id: options[0].value)

        case .comicsGrid:
            guard let first = viewModel.categoryComics.first else { return nil }
            return TVRowFocusItem(row: .comicsGrid, index: 0, id: first.uniqueID)

        case .loadMore:
            return viewModel.isLoadingMoreCategory ? nil : TVRowFocusItem(row: .loadMore, index: 0, id: "load-more")
        }
    }
}

private enum RankingComicsFocusRow: Hashable {
    case options
    case comicsGrid
    case loadMore
}

/// Paginated ranking comic grid (`categoryComics.ranking`).
struct RankingComicsView: View {
    let appViewModel: AppViewModel
    @Bindable var viewModel: DiscoverViewModel
    let onSelectComic: (Comic) -> Void

    @FocusState private var focusedItem: TVRowFocusItem<RankingComicsFocusRow>?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 32) {
                if let options = viewModel.rankingDescriptor?.options, !options.isEmpty {
                    ScrollViewReader { proxy in
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 16) {
                                ForEach(Array(options.enumerated()), id: \.element.id) { idx, option in
                                    let item = TVRowFocusItem(row: .options, index: idx, id: option.value)
                                    Button(option.label) {
                                        Task {
                                            await viewModel.loadRankings(option: option.value, refresh: true)
                                        }
                                    }
                                    .buttonStyle(TVPillButtonStyle(
                                        isSelected: viewModel.selectedRankingOption == option.value
                                    ))
                                    .focused($focusedItem, equals: item)
                                    .id(item)
                                }
                            }
                            .padding(.horizontal, TVLayout.horizontalPadding)
                            .padding(.vertical, 6)
                        }
                        .onChange(of: focusedItem) { _, newValue in
                            if let newValue, newValue.row == .options {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    proxy.scrollTo(newValue, anchor: newValue.index == 0 ? .leading : .center)
                                }
                            }
                        }
                    }
                    .tvFullWidthFocusSection()
                }

                if viewModel.isLoadingRanking && viewModel.rankingComics.isEmpty {
                    ProgressView("正在加载排行榜…")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 120)
                } else if let error = viewModel.rankingErrorMessage, viewModel.rankingComics.isEmpty {
                    TVErrorRetryView(message: error) {
                        Task { await viewModel.loadRankings(refresh: true) }
                    }
                } else if viewModel.rankingComics.isEmpty {
                    TVEmptyStateView(
                        systemImage: "chart.bar",
                        title: "暂无排行数据",
                        message: "点击上方选项重试加载排行榜。"
                    )
                } else {
                    LazyVGrid(columns: TVLayout.posterGridColumns, spacing: TVLayout.cardSpacing) {
                        ForEach(Array(viewModel.rankingComics.enumerated()), id: \.element.uniqueID) { idx, comic in
                            ComicCardView(
                                comic: comic,
                                imageCache: appViewModel.imageCache,
                                badgeText: "#\(idx + 1)",
                                onSelect: { onSelectComic(comic) }
                            )
                            .focused($focusedItem, equals: TVRowFocusItem(row: .comicsGrid, index: idx, id: comic.uniqueID))
                            .onAppear {
                                if idx == viewModel.rankingComics.count - 1, viewModel.hasMoreRankingPages {
                                    Task { await viewModel.loadMoreRankings() }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, TVLayout.horizontalPadding)
                    .tvFullWidthFocusSection()

                    if viewModel.hasMoreRankingPages {
                        HStack {
                            Spacer()
                            Button {
                                Task { await viewModel.loadMoreRankings() }
                            } label: {
                                if viewModel.isLoadingMoreRanking {
                                    ProgressView()
                                } else {
                                    Text("加载更多")
                                }
                            }
                            .buttonStyle(TVPillButtonStyle(isSelected: true))
                            .focused($focusedItem, equals: TVRowFocusItem(row: .loadMore, index: 0, id: "load-more"))
                            .disabled(viewModel.isLoadingMoreRanking)
                            Spacer()
                        }
                        .padding(.vertical, 20)
                        .tvFullWidthFocusSection()
                    }
                }
            }
            .padding(.vertical, TVLayout.verticalPadding)
        }
        .toolbar(.hidden, for: .navigationBar)
        .task(id: viewModel.selectedSourceKey) {
            await viewModel.loadRankings(refresh: viewModel.rankingComics.isEmpty)
        }
        .tvRowFocusNavigation(
            focus: $focusedItem,
            orderedRows: orderedRows,
            isMultiRowGrid: { $0 == .comicsGrid },
            preferredItem: preferredItem(for:)
        )
    }

    private var orderedRows: [RankingComicsFocusRow] {
        var rows: [RankingComicsFocusRow] = []
        if let options = viewModel.rankingDescriptor?.options, !options.isEmpty {
            rows.append(.options)
        }
        if !viewModel.rankingComics.isEmpty {
            rows.append(.comicsGrid)
            if viewModel.hasMoreRankingPages {
                rows.append(.loadMore)
            }
        }
        return rows
    }

    private func preferredItem(for row: RankingComicsFocusRow) -> TVRowFocusItem<RankingComicsFocusRow>? {
        switch row {
        case .options:
            guard let options = viewModel.rankingDescriptor?.options, !options.isEmpty else { return nil }
            if let selected = viewModel.selectedRankingOption,
               let idx = options.firstIndex(where: { $0.value == selected }) {
                return TVRowFocusItem(row: .options, index: idx, id: selected)
            }
            return TVRowFocusItem(row: .options, index: 0, id: options[0].value)

        case .comicsGrid:
            guard let first = viewModel.rankingComics.first else { return nil }
            return TVRowFocusItem(row: .comicsGrid, index: 0, id: first.uniqueID)

        case .loadMore:
            return viewModel.isLoadingMoreRanking ? nil : TVRowFocusItem(row: .loadMore, index: 0, id: "load-more")
        }
    }
}
