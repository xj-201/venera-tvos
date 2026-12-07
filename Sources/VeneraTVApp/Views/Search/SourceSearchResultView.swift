import SwiftUI
import VeneraCore

private enum SourceSearchFocusRow: Hashable {
    case keywordHeader
    case optionGroup(Int)
    case comicsGrid
    case loadMore
}

private typealias SourceSearchFocusID = TVRowFocusItem<SourceSearchFocusRow>

/// Single-source paginated search grid with per-source `SearchOptionGroup` filters.
struct SourceSearchResultView: View {
    let appViewModel: AppViewModel
    @Bindable var viewModel: SearchViewModel
    let onSelectComic: (Comic) -> Void

    @FocusState private var focusedItem: SourceSearchFocusID?

    var body: some View {
        ScrollViewReader { verticalProxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 30) {
                    Color.clear
                        .frame(height: 1)
                        .id("source-search-scroll-top")

                    keywordHeaderBar

                    if !viewModel.drilldownOptionGroups.isEmpty {
                        searchOptionsSection
                    }

                    if viewModel.isLoadingDrilldown && viewModel.drilldownComics.isEmpty {
                        ProgressView("正在搜索…")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 120)
                    } else if let error = viewModel.drilldownErrorMessage, viewModel.drilldownComics.isEmpty {
                        TVErrorRetryView(message: error) {
                            Task { await viewModel.reloadDrilldown() }
                        }
                    } else if viewModel.drilldownComics.isEmpty {
                        TVEmptyStateView(
                            systemImage: "magnifyingglass",
                            title: "暂无结果",
                            message: appViewModel.showHelperCaptions ? "尝试调整关键词或筛选选项后再试。" : ""
                        )
                    } else {
                        comicsGridSection
                    }
                }
                .padding(.vertical, TVLayout.verticalPadding)
            }
            .onChange(of: focusedItem) { oldValue, newValue in
                let shouldReset = TVScrollResetPolicy.shouldScrollToTop(
                    oldValue: oldValue,
                    newValue: newValue,
                    orderedRows: orderedRows,
                    gridColumns: appViewModel.listColumnsPerRow,
                    isTopResetRow: { $0 == .keywordHeader }
                )
                if shouldReset {
                    withAnimation(.easeOut(duration: 0.2)) {
                        verticalProxy.scrollTo("source-search-scroll-top", anchor: .top)
                    }
                }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .tvRowFocusNavigation(
            focus: $focusedItem,
            orderedRows: orderedRows,
            isMultiRowGrid: { $0 == .comicsGrid },
            gridColumns: appViewModel.listColumnsPerRow,
            preferredItem: preferredItem(for:)
        )
    }

    private var comicsGridSection: some View {
        let cols = appViewModel.listColumnsPerRow
        let indexed = TVLayout.indexedComics(viewModel.drilldownComics)
        return Group {
            TVComicGrid(
                items: indexed,
                columns: cols,
                onReachBottom: viewModel.hasMoreDrilldown ? {
                    Task { await viewModel.loadMoreDrilldown() }
                } : nil
            ) { entry in
                ComicCardView(
                    comic: entry.comic,
                    imageCache: appViewModel.imageCache,
                    showFavoriteBadge: true,
                    onSelect: { onSelectComic(entry.comic) }
                )
                .focused($focusedItem, equals: SourceSearchFocusID(row: .comicsGrid, index: entry.index, id: entry.id))
            }

            if viewModel.hasMoreDrilldown {
                HStack {
                    Spacer()
                    Button {
                        guard !viewModel.isLoadingMoreDrilldown else { return }
                        Task { await viewModel.loadMoreDrilldown() }
                    } label: {
                        if viewModel.isLoadingMoreDrilldown {
                            HStack(spacing: 10) {
                                ProgressView()
                                Text("正在加载…")
                            }
                        } else {
                            Text("加载下一页")
                        }
                    }
                    .buttonStyle(TVPillButtonStyle(isSelected: true))
                    .focused($focusedItem, equals: SourceSearchFocusID(row: .loadMore, index: 0, id: "load-more"))
                    Spacer()
                }
                .padding(.vertical, 20)
                .tvFullWidthFocusSection()
            }
        }
    }

    private var keywordHeaderBar: some View {
        HStack(spacing: 20) {
            TextField("源内搜索关键词", text: $viewModel.drilldownKeyword)
                .focused($focusedItem, equals: SourceSearchFocusID(row: .keywordHeader, index: 0, id: "input"))
                .submitLabel(.search)
                .onSubmit {
                    Task { await viewModel.reloadDrilldown() }
                }

            Button {
                Task { await viewModel.reloadDrilldown() }
            } label: {
                Label("重新搜索", systemImage: "magnifyingglass")
            }
            .buttonStyle(TVPillButtonStyle(isSelected: true))
            .focused($focusedItem, equals: SourceSearchFocusID(row: .keywordHeader, index: 1, id: "search"))
        }
        .padding(.horizontal, TVLayout.horizontalPadding)
        .tvFullWidthFocusSection()
    }

    private var searchOptionsSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(Array(viewModel.drilldownOptionGroups.enumerated()), id: \.element.id) { groupIndex, group in
                if !group.options.isEmpty {
                    optionGroupRow(groupIndex: groupIndex, group: group)
                }
            }
        }
    }

    private func optionGroupRow(groupIndex: Int, group: SearchOptionGroup) -> some View {
        let selectedVal: String = viewModel.drilldownSelectedOptions.indices.contains(groupIndex)
            ? viewModel.drilldownSelectedOptions[groupIndex]
            : group.defaultValue
        return VStack(alignment: .leading, spacing: 10) {
            if !group.label.isEmpty {
                Text(group.label)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, TVLayout.horizontalPadding)
            }

            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) {
                        Color.clear
                            .frame(width: 0, height: 0)
                            .id("opt-\(groupIndex)-leading")

                        ForEach(Array(group.options.enumerated()), id: \.element.id) { optIdx, option in
                            let item = SourceSearchFocusID(row: .optionGroup(groupIndex), index: optIdx, id: option.value)
                            Button(option.label) {
                                Task {
                                    await viewModel.selectDrilldownOption(
                                        groupIndex: groupIndex,
                                        value: option.value
                                    )
                                }
                            }
                            .buttonStyle(TVPillButtonStyle(isSelected: selectedVal == option.value))
                            .focused($focusedItem, equals: item)
                            .id(item)
                        }
                    }
                    .padding(.horizontal, TVLayout.horizontalPadding)
                    .padding(.vertical, 12)
                }
                .onChange(of: focusedItem) { _, newValue in
                    if let newValue, newValue.row == .optionGroup(groupIndex) {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            if newValue.index == 0 {
                                proxy.scrollTo("opt-\(groupIndex)-leading", anchor: .leading)
                            } else {
                                proxy.scrollTo(newValue, anchor: .center)
                            }
                        }
                    }
                }
            }
            .tvFullWidthFocusSection()
        }
    }

    private var orderedRows: [SourceSearchFocusRow] {
        var rows: [SourceSearchFocusRow] = [.keywordHeader]
        rows.append(contentsOf: viewModel.drilldownOptionGroups.enumerated().compactMap {
            $0.element.options.isEmpty ? nil : .optionGroup($0.offset)
        })
        if !viewModel.drilldownComics.isEmpty {
            rows.append(.comicsGrid)
            if viewModel.hasMoreDrilldown {
                rows.append(.loadMore)
            }
        }
        return rows
    }

    private func preferredItem(for row: SourceSearchFocusRow) -> SourceSearchFocusID? {
        switch row {
        case .keywordHeader:
            return SourceSearchFocusID(row: .keywordHeader, index: 0, id: "input")

        case .optionGroup(let groupIndex):
            guard viewModel.drilldownOptionGroups.indices.contains(groupIndex) else { return nil }
            let options = viewModel.drilldownOptionGroups[groupIndex].options
            guard !options.isEmpty else { return nil }
            let selectedVal = viewModel.drilldownSelectedOptions.indices.contains(groupIndex)
                ? viewModel.drilldownSelectedOptions[groupIndex]
                : viewModel.drilldownOptionGroups[groupIndex].defaultValue
            if let idx = options.firstIndex(where: { $0.value == selectedVal }) {
                return SourceSearchFocusID(row: .optionGroup(groupIndex), index: idx, id: options[idx].value)
            }
            return SourceSearchFocusID(row: .optionGroup(groupIndex), index: 0, id: options[0].value)

        case .comicsGrid:
            guard let first = viewModel.drilldownComics.first else { return nil }
            return SourceSearchFocusID(row: .comicsGrid, index: 0, id: first.uniqueID)

        case .loadMore:
            return SourceSearchFocusID(row: .loadMore, index: 0, id: "load-more")
        }
    }
}
