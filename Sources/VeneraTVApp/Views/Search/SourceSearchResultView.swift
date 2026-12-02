import SwiftUI
import VeneraCore

private enum SourceSearchFocusRow: Hashable {
    case keywordHeader
    case optionGroup(Int)
    case comicsGrid
    case loadMore
}

/// Single-source paginated search grid with per-source `SearchOptionGroup` filters.
struct SourceSearchResultView: View {
    let appViewModel: AppViewModel
    @Bindable var viewModel: SearchViewModel
    let onSelectComic: (Comic) -> Void

    @FocusState private var focusedItem: TVRowFocusItem<SourceSearchFocusRow>?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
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
                        message: "尝试调整关键词或筛选选项后再试。"
                    )
                } else {
                    LazyVGrid(columns: TVLayout.posterGridColumns, spacing: TVLayout.cardSpacing) {
                        ForEach(Array(viewModel.drilldownComics.enumerated()), id: \.element.id) { idx, comic in
                            ComicCardView(
                                comic: comic,
                                imageCache: appViewModel.imageCache,
                                onSelect: { onSelectComic(comic) }
                            )
                            .focused($focusedItem, equals: TVRowFocusItem(row: .comicsGrid, index: idx, id: comic.uniqueID))
                            .onAppear {
                                if comic.id == viewModel.drilldownComics.last?.id,
                                   viewModel.hasMoreDrilldown {
                                    Task { await viewModel.loadMoreDrilldown() }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, TVLayout.horizontalPadding)
                    .tvFullWidthFocusSection()

                    if viewModel.hasMoreDrilldown {
                        HStack {
                            Spacer()
                            Button {
                                Task { await viewModel.loadMoreDrilldown() }
                            } label: {
                                if viewModel.isLoadingMoreDrilldown {
                                    ProgressView()
                                } else {
                                    Text("加载下一页")
                                }
                            }
                            .buttonStyle(TVPillButtonStyle(isSelected: true))
                            .focused($focusedItem, equals: TVRowFocusItem(row: .loadMore, index: 0, id: "load-more"))
                            .disabled(viewModel.isLoadingMoreDrilldown)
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

    private var keywordHeaderBar: some View {
        HStack(spacing: 20) {
            TextField("源内搜索关键词", text: $viewModel.drilldownKeyword)
                .focused($focusedItem, equals: TVRowFocusItem(row: .keywordHeader, index: 0, id: "input"))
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
            .focused($focusedItem, equals: TVRowFocusItem(row: .keywordHeader, index: 1, id: "search"))
        }
        .padding(.horizontal, TVLayout.horizontalPadding)
        .tvFullWidthFocusSection()
    }

    private var searchOptionsSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(Array(viewModel.drilldownOptionGroups.enumerated()), id: \.element.id) { groupIndex, group in
                VStack(alignment: .leading, spacing: 10) {
                    if !group.label.isEmpty {
                        Text(group.label)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, TVLayout.horizontalPadding)
                    }

                    ScrollViewReader { proxy in
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 14) {
                                let selectedVal = viewModel.drilldownSelectedOptions.indices.contains(groupIndex)
                                    ? viewModel.drilldownSelectedOptions[groupIndex]
                                    : group.defaultValue

                                ForEach(Array(group.options.enumerated()), id: \.element.id) { optIdx, option in
                                    let item = TVRowFocusItem(row: .optionGroup(groupIndex), index: optIdx, id: option.value)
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

    private var orderedRows: [SourceSearchFocusRow] {
        var rows: [SourceSearchFocusRow] = [.keywordHeader]
        rows.append(contentsOf: viewModel.drilldownOptionGroups.indices.map { .optionGroup($0) })
        if !viewModel.drilldownComics.isEmpty {
            rows.append(.comicsGrid)
            if viewModel.hasMoreDrilldown {
                rows.append(.loadMore)
            }
        }
        return rows
    }

    private func preferredItem(for row: SourceSearchFocusRow) -> TVRowFocusItem<SourceSearchFocusRow>? {
        switch row {
        case .keywordHeader:
            return TVRowFocusItem(row: .keywordHeader, index: 0, id: "input")

        case .optionGroup(let groupIndex):
            guard viewModel.drilldownOptionGroups.indices.contains(groupIndex) else { return nil }
            let options = viewModel.drilldownOptionGroups[groupIndex].options
            guard !options.isEmpty else { return nil }
            let selectedVal = viewModel.drilldownSelectedOptions.indices.contains(groupIndex)
                ? viewModel.drilldownSelectedOptions[groupIndex]
                : viewModel.drilldownOptionGroups[groupIndex].defaultValue
            if let idx = options.firstIndex(where: { $0.value == selectedVal }) {
                return TVRowFocusItem(row: .optionGroup(groupIndex), index: idx, id: options[idx].value)
            }
            return TVRowFocusItem(row: .optionGroup(groupIndex), index: 0, id: options[0].value)

        case .comicsGrid:
            guard let first = viewModel.drilldownComics.first else { return nil }
            return TVRowFocusItem(row: .comicsGrid, index: 0, id: first.uniqueID)

        case .loadMore:
            return viewModel.isLoadingMoreDrilldown ? nil : TVRowFocusItem(row: .loadMore, index: 0, id: "load-more")
        }
    }
}
