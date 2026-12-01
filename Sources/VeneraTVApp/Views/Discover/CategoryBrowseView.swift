import SwiftUI
import VeneraCore

/// Category directory view listing `.fixed`, `.random`, and `.dynamic` tag buckets plus Rankings entry.
struct CategoryBrowseView: View {
    let appViewModel: AppViewModel
    @Bindable var viewModel: DiscoverViewModel
    let onOpenRankings: () -> Void

    @State private var randomRefreshCounts: [Int: Int] = [:]

    var body: some View {
        Group {
            if let categoryData = viewModel.categoryData {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 36) {
                        if categoryData.enableRankingPage || viewModel.rankingDescriptor != nil {
                            HStack(spacing: 20) {
                                Text(categoryData.title)
                                    .font(.title2.weight(.bold))
                                Spacer()
                                Button {
                                    onOpenRankings()
                                } label: {
                                    Label("进入排行榜", systemImage: "chart.bar.fill")
                                }
                                .buttonStyle(TVPillButtonStyle(isSelected: true))
                            }
                            .padding(.horizontal, TVLayout.horizontalPadding)
                            .focusSection()
                        }

                        ForEach(Array(categoryData.parts.enumerated()), id: \.offset) { index, part in
                            categoryPartSection(index: index, part: part)
                        }
                    }
                    .padding(.vertical, TVLayout.verticalPadding)
                }
            } else {
                TVEmptyStateView(
                    systemImage: "square.grid.2x2",
                    title: "暂无分类目录",
                    message: "当前漫画源未定义分类索引。"
                )
            }
        }
        .navigationTitle(viewModel.categoryData?.title ?? "分类浏览")
        .task(id: viewModel.selectedSourceKey) {
            await viewModel.loadDynamicCategoriesIfNeeded()
        }
    }

    private func categoryPartSection(index: Int, part: CategoryPart) -> some View {
        // Reading randomRefreshCounts[index] triggers reshuffle of `.random` sections on demand.
        let _ = randomRefreshCounts[index] ?? 0
        let items = viewModel.items(forPartAt: index)

        return VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text(part.title)
                    .font(.title3.weight(.bold))

                Spacer()

                if part.type == .random {
                    Button {
                        randomRefreshCounts[index, default: 0] += 1
                    } label: {
                        Label("换一批", systemImage: "shuffle")
                    }
                    .buttonStyle(TVPillButtonStyle())
                }
            }
            .padding(.horizontal, TVLayout.horizontalPadding)

            if items.isEmpty {
                Text(part.type == .dynamic ? "正在加载动态分类…" : "暂无标签")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, TVLayout.horizontalPadding)
            } else {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 180, maximum: 280), spacing: 20)],
                    spacing: 20
                ) {
                    ForEach(items) { item in
                        Button {
                            Task {
                                await appViewModel.handlePageJump(item.target)
                            }
                        } label: {
                            Text(item.label)
                                .font(.callout.weight(.medium))
                                .lineLimit(1)
                                .frame(maxWidth: .infinity)
                                .padding(.horizontal, 18)
                                .padding(.vertical, 14)
                        }
                        .buttonStyle(TVSurfaceCardButtonStyle())
                    }
                }
                .padding(.horizontal, TVLayout.horizontalPadding)
            }
        }
        .focusSection()
    }
}
