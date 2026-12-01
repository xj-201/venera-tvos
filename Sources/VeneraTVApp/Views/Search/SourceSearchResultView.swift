import SwiftUI
import VeneraCore

/// Single-source paginated search grid with per-source `SearchOptionGroup` filters.
struct SourceSearchResultView: View {
    let appViewModel: AppViewModel
    @Bindable var viewModel: SearchViewModel
    let onSelectComic: (Comic) -> Void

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
                        ForEach(viewModel.drilldownComics) { comic in
                            ComicCardView(
                                comic: comic,
                                imageCache: appViewModel.imageCache,
                                onSelect: { onSelectComic(comic) }
                            )
                            .onAppear {
                                if comic.id == viewModel.drilldownComics.last?.id,
                                   viewModel.hasMoreDrilldown {
                                    Task { await viewModel.loadMoreDrilldown() }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, TVLayout.horizontalPadding)
                    .focusSection()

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
                            .disabled(viewModel.isLoadingMoreDrilldown)
                            Spacer()
                        }
                        .padding(.vertical, 20)
                    }
                }
            }
            .padding(.vertical, TVLayout.verticalPadding)
        }
        .navigationTitle(viewModel.drilldownSource?.name ?? "源内搜索")
    }

    private var keywordHeaderBar: some View {
        HStack(spacing: 20) {
            TextField("源内搜索关键词", text: $viewModel.drilldownKeyword)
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
        }
        .padding(.horizontal, TVLayout.horizontalPadding)
        .focusSection()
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

                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 14) {
                            let selectedVal = viewModel.drilldownSelectedOptions.indices.contains(groupIndex)
                                ? viewModel.drilldownSelectedOptions[groupIndex]
                                : group.defaultValue

                            ForEach(group.options) { option in
                                Button(option.label) {
                                    Task {
                                        await viewModel.selectDrilldownOption(
                                            groupIndex: groupIndex,
                                            value: option.value
                                        )
                                    }
                                }
                                .buttonStyle(TVPillButtonStyle(isSelected: selectedVal == option.value))
                            }
                        }
                        .padding(.horizontal, TVLayout.horizontalPadding)
                        .padding(.vertical, 4)
                    }
                }
            }
        }
        .focusSection()
    }
}
