import SwiftUI
import VeneraCore

private enum CategoryComicsFocusRow: Hashable {
    case optionGroup(Int)
    case comicsGrid
    case loadMore
}

private typealias CategoryComicsFocusID = TVRowFocusItem<CategoryComicsFocusRow>

/// Filtered & paginated comic grid for a selected category (`categoryComics`).
struct CategoryComicsView: View {
    let appViewModel: AppViewModel
    @Bindable var viewModel: DiscoverViewModel
    let onSelectComic: (Comic) -> Void

    @FocusState private var focusedItem: CategoryComicsFocusID?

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
                    comicsGridSection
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

    private var comicsGridSection: some View {
        let cols = appViewModel.listColumnsPerRow
        let indexed = TVLayout.indexedComics(viewModel.categoryComics)
        return Group {
            LazyVGrid(
                columns: TVLayout.posterGridColumns(forColumns: cols),
                spacing: TVLayout.gridSpacing(forColumns: cols)
            ) {
                ForEach(indexed) { entry in
                    ComicCardView(
                        comic: entry.comic,
                        imageCache: appViewModel.imageCache,
                        showFavoriteBadge: true,
                        onSelect: { onSelectComic(entry.comic) }
                    )
                    .focused($focusedItem, equals: CategoryComicsFocusID(row: .comicsGrid, index: entry.index, id: entry.id))
                    .onAppear {
                        if entry.index == indexed.count - 1,
                           viewModel.hasMoreCategoryPages {
                            Task { await viewModel.loadMoreCategoryComics() }
                        }
                    }
                }
            }
            .padding(.horizontal, TVLayout.horizontalPadding)
            .tvFullWidthFocusSection(alignment: .center)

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
                    .focused($focusedItem, equals: CategoryComicsFocusID(row: .loadMore, index: 0, id: "load-more"))
                    .disabled(viewModel.isLoadingMoreCategory)
                    Spacer()
                }
                .padding(.vertical, 20)
                .tvFullWidthFocusSection()
            }
        }
    }

    private var filterGroupsBar: some View {
        VStack(alignment: .leading, spacing: 18) {
            ForEach(Array(viewModel.categoryOptionGroups.enumerated()), id: \.element.id) { groupIndex, group in
                optionGroupRow(groupIndex: groupIndex, group: group)
            }
        }
    }

    private func optionGroupRow(groupIndex: Int, group: CategoryOptionGroup) -> some View {
        let selectedValue: String = viewModel.selectedCategoryOptions.indices.contains(groupIndex)
            ? viewModel.selectedCategoryOptions[groupIndex]
            : group.defaultValue
        return VStack(alignment: .leading, spacing: 12) {
            if !group.label.isEmpty {
                Text(group.label)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, TVLayout.horizontalPadding)
            }

            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) {
                        ForEach(Array(group.options.enumerated()), id: \.element.id) { optIdx, option in
                            let item = CategoryComicsFocusID(row: .optionGroup(groupIndex), index: optIdx, id: option.value)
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

    private func preferredItem(for row: CategoryComicsFocusRow) -> CategoryComicsFocusID? {
        switch row {
        case .optionGroup(let groupIndex):
            guard viewModel.categoryOptionGroups.indices.contains(groupIndex) else { return nil }
            let options = viewModel.categoryOptionGroups[groupIndex].options
            guard !options.isEmpty else { return nil }
            let selectedValue = viewModel.selectedCategoryOptions.indices.contains(groupIndex)
                ? viewModel.selectedCategoryOptions[groupIndex]
                : viewModel.categoryOptionGroups[groupIndex].defaultValue
            if let idx = options.firstIndex(where: { $0.value == selectedValue }) {
                return CategoryComicsFocusID(row: .optionGroup(groupIndex), index: idx, id: options[idx].value)
            }
            return CategoryComicsFocusID(row: .optionGroup(groupIndex), index: 0, id: options[0].value)

        case .comicsGrid:
            guard let first = viewModel.categoryComics.first else { return nil }
            return CategoryComicsFocusID(row: .comicsGrid, index: 0, id: first.uniqueID)

        case .loadMore:
            return viewModel.isLoadingMoreCategory ? nil : CategoryComicsFocusID(row: .loadMore, index: 0, id: "load-more")
        }
    }
}

private enum RankingComicsFocusRow: Hashable {
    case options
    case comicsGrid
    case loadMore
}

private typealias RankingComicsFocusID = TVRowFocusItem<RankingComicsFocusRow>

/// Paginated ranking comic grid (`categoryComics.ranking`).
struct RankingComicsView: View {
    let appViewModel: AppViewModel
    @Bindable var viewModel: DiscoverViewModel
    let onSelectComic: (Comic) -> Void

    @FocusState private var focusedItem: RankingComicsFocusID?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 32) {
                if let options = viewModel.rankingDescriptor?.options, !options.isEmpty {
                    rankingOptionsBar(options: options)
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
                    rankingGridSection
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

    private func rankingOptionsBar(options: [FilterOptionItem]) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 16) {
                    ForEach(Array(options.enumerated()), id: \.element.id) { idx, option in
                        let item = RankingComicsFocusID(row: .options, index: idx, id: option.value)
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

    private var rankingGridSection: some View {
        let cols = appViewModel.listColumnsPerRow
        let indexed = TVLayout.indexedComics(viewModel.rankingComics)
        return Group {
            LazyVGrid(
                columns: TVLayout.posterGridColumns(forColumns: cols),
                spacing: TVLayout.gridSpacing(forColumns: cols)
            ) {
                ForEach(indexed) { entry in
                    ComicCardView(
                        comic: entry.comic,
                        imageCache: appViewModel.imageCache,
                        badgeText: "#\(entry.index + 1)",
                        showFavoriteBadge: true,
                        onSelect: { onSelectComic(entry.comic) }
                    )
                    .focused($focusedItem, equals: RankingComicsFocusID(row: .comicsGrid, index: entry.index, id: entry.id))
                    .onAppear {
                        if entry.index == indexed.count - 1, viewModel.hasMoreRankingPages {
                            Task { await viewModel.loadMoreRankings() }
                        }
                    }
                }
            }
            .padding(.horizontal, TVLayout.horizontalPadding)
            .tvFullWidthFocusSection(alignment: .center)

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
                    .focused($focusedItem, equals: RankingComicsFocusID(row: .loadMore, index: 0, id: "load-more"))
                    .disabled(viewModel.isLoadingMoreRanking)
                    Spacer()
                }
                .padding(.vertical, 20)
                .tvFullWidthFocusSection()
            }
        }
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

    private func preferredItem(for row: RankingComicsFocusRow) -> RankingComicsFocusID? {
        switch row {
        case .options:
            guard let options = viewModel.rankingDescriptor?.options, !options.isEmpty else { return nil }
            if let selected = viewModel.selectedRankingOption,
               let idx = options.firstIndex(where: { $0.value == selected }) {
                return RankingComicsFocusID(row: .options, index: idx, id: selected)
            }
            return RankingComicsFocusID(row: .options, index: 0, id: options[0].value)

        case .comicsGrid:
            guard let first = viewModel.rankingComics.first else { return nil }
            return RankingComicsFocusID(row: .comicsGrid, index: 0, id: first.uniqueID)

        case .loadMore:
            return viewModel.isLoadingMoreRanking ? nil : RankingComicsFocusID(row: .loadMore, index: 0, id: "load-more")
        }
    }
}
