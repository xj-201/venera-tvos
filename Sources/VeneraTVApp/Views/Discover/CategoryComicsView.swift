import SwiftUI
import VeneraCore

/// Filtered & paginated comic grid for a selected category (`categoryComics`).
struct CategoryComicsView: View {
    let appViewModel: AppViewModel
    @Bindable var viewModel: DiscoverViewModel
    let onSelectComic: (Comic) -> Void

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
                        ForEach(viewModel.categoryComics) { comic in
                            ComicCardView(
                                comic: comic,
                                imageCache: appViewModel.imageCache,
                                onSelect: { onSelectComic(comic) }
                            )
                            .onAppear {
                                if comic.id == viewModel.categoryComics.last?.id,
                                   viewModel.hasMoreCategoryPages {
                                    Task { await viewModel.loadMoreCategoryComics() }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, TVLayout.horizontalPadding)
                    .focusSection()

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
                            .disabled(viewModel.isLoadingMoreCategory)
                            Spacer()
                        }
                        .padding(.vertical, 20)
                    }
                }
            }
            .padding(.vertical, TVLayout.verticalPadding)
        }
        .navigationTitle(viewModel.selectedCategory ?? "分类漫画")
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

                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 14) {
                            let selectedValue = viewModel.selectedCategoryOptions.indices.contains(groupIndex)
                                ? viewModel.selectedCategoryOptions[groupIndex]
                                : group.defaultValue
                            ForEach(group.options) { option in
                                Button(option.label) {
                                    Task {
                                        await viewModel.selectCategoryOption(groupIndex: groupIndex, value: option.value)
                                    }
                                }
                                .buttonStyle(TVPillButtonStyle(isSelected: selectedValue == option.value))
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

/// Paginated ranking comic grid (`categoryComics.ranking`).
struct RankingComicsView: View {
    let appViewModel: AppViewModel
    @Bindable var viewModel: DiscoverViewModel
    let onSelectComic: (Comic) -> Void

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 32) {
                if let options = viewModel.rankingDescriptor?.options, !options.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 16) {
                            ForEach(options) { option in
                                Button(option.label) {
                                    Task {
                                        await viewModel.loadRankings(option: option.value, refresh: true)
                                    }
                                }
                                .buttonStyle(TVPillButtonStyle(
                                    isSelected: viewModel.selectedRankingOption == option.value
                                ))
                            }
                        }
                        .padding(.horizontal, TVLayout.horizontalPadding)
                        .padding(.vertical, 6)
                    }
                    .focusSection()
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
                            .onAppear {
                                if idx == viewModel.rankingComics.count - 1, viewModel.hasMoreRankingPages {
                                    Task { await viewModel.loadMoreRankings() }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, TVLayout.horizontalPadding)
                    .focusSection()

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
                            .disabled(viewModel.isLoadingMoreRanking)
                            Spacer()
                        }
                        .padding(.vertical, 20)
                    }
                }
            }
            .padding(.vertical, TVLayout.verticalPadding)
        }
        .navigationTitle("排行榜")
        .task(id: viewModel.selectedSourceKey) {
            await viewModel.loadRankings(refresh: viewModel.rankingComics.isEmpty)
        }
    }
}
