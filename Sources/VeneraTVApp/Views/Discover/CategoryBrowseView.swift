import SwiftUI
import VeneraCore

private enum CategoryBrowseFocusRow: Hashable {
    case rankingHeader
    case partRefresh(Int)
    case partGrid(Int)
}

private typealias CategoryBrowseFocusID = TVRowFocusItem<CategoryBrowseFocusRow>

/// Category directory view listing `.fixed`, `.random`, and `.dynamic` tag buckets plus Rankings entry.
struct CategoryBrowseView: View {
    let appViewModel: AppViewModel
    @Bindable var viewModel: DiscoverViewModel
    let onOpenRankings: () -> Void

    @State private var randomRefreshCounts: [Int: Int] = [:]
    @FocusState private var focusedItem: CategoryBrowseFocusID?

    var body: some View {
        Group {
            if let categoryData = viewModel.categoryData {
                // Resolve every section exactly once per render. section content, `orderedRows`
                // and `preferredItem` all consume this single snapshot, so the preferred focus
                // item can never belong to a different random batch than the rendered grid.
                let itemsByPart = resolvedItemsByPart(categoryData)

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
                                .focused($focusedItem, equals: CategoryBrowseFocusID(row: .rankingHeader, index: 0, id: "rankings"))
                            }
                            .padding(.horizontal, TVLayout.horizontalPadding)
                            .tvFullWidthFocusSection()
                        }

                        ForEach(Array(categoryData.parts.enumerated()), id: \.offset) { index, part in
                            categoryPartSection(index: index, part: part, items: itemsByPart[index] ?? [])
                        }
                    }
                    .padding(.vertical, TVLayout.verticalPadding)
                }
                .tvRowFocusNavigation(
                    focus: $focusedItem,
                    orderedRows: orderedRows(for: categoryData, itemsByPart: itemsByPart),
                    isMultiRowGrid: { row in
                        if case .partGrid = row { return true }
                        return false
                    },
                    preferredItem: { row in
                        preferredItem(for: row, itemsByPart: itemsByPart)
                    }
                )
            } else {
                TVEmptyStateView(
                    systemImage: "square.grid.2x2",
                    title: "暂无分类目录",
                    message: "当前漫画源未定义分类索引。"
                )
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .task(id: viewModel.selectedSourceKey) {
            await viewModel.loadDynamicCategoriesIfNeeded()
        }
    }

    private func categoryPartSection(index: Int, part: CategoryPart, items: [CategoryItem]) -> some View {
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
                    .focused($focusedItem, equals: CategoryBrowseFocusID(row: .partRefresh(index), index: 0, id: "refresh-\(index)"))
                }
            }
            .padding(.horizontal, TVLayout.horizontalPadding)
            .tvFullWidthFocusSection()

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
                    ForEach(Array(items.enumerated()), id: \.offset) { itemIdx, item in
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
                        .focused($focusedItem, equals: CategoryBrowseFocusID(row: .partGrid(index), index: itemIdx, id: item.id))
                    }
                }
                .padding(.horizontal, TVLayout.horizontalPadding)
                .tvFullWidthFocusSection()
            }
        }
    }

    /// One snapshot per render, keyed effectively by
    /// `(sourceKey, partIndex, refreshToken, inputItemsIdentity)`. Random sections use the
    /// deterministic selector; fixed and dynamic sections keep the ViewModel resolution
    /// (dynamic items only change when the source truly delivers new data).
    private func resolvedItemsByPart(_ categoryData: CategoryPageData) -> [Int: [CategoryItem]] {
        var result: [Int: [CategoryItem]] = [:]
        result.reserveCapacity(categoryData.parts.count)
        for (index, part) in categoryData.parts.enumerated() {
            if part.type == .random {
                result[index] = CategoryRandomSelection.stableItems(
                    from: part.items,
                    sourceKey: categoryData.sourceKey,
                    partIndex: index,
                    refreshToken: randomRefreshCounts[index] ?? 0,
                    randomNumber: part.randomNumber
                )
            } else {
                result[index] = viewModel.items(forPartAt: index)
            }
        }
        return result
    }

    private func orderedRows(
        for categoryData: CategoryPageData,
        itemsByPart: [Int: [CategoryItem]]
    ) -> [CategoryBrowseFocusRow] {
        var rows: [CategoryBrowseFocusRow] = []
        if categoryData.enableRankingPage || viewModel.rankingDescriptor != nil {
            rows.append(.rankingHeader)
        }
        for (index, part) in categoryData.parts.enumerated() {
            if part.type == .random {
                rows.append(.partRefresh(index))
            }
            if !(itemsByPart[index]?.isEmpty ?? true) {
                rows.append(.partGrid(index))
            }
        }
        return rows
    }

    private func preferredItem(
        for row: CategoryBrowseFocusRow,
        itemsByPart: [Int: [CategoryItem]]
    ) -> CategoryBrowseFocusID? {
        switch row {
        case .rankingHeader:
            return CategoryBrowseFocusID(row: .rankingHeader, index: 0, id: "rankings")
        case .partRefresh(let idx):
            return CategoryBrowseFocusID(row: .partRefresh(idx), index: 0, id: "refresh-\(idx)")
        case .partGrid(let idx):
            guard let first = itemsByPart[idx]?.first else { return nil }
            return CategoryBrowseFocusID(row: .partGrid(idx), index: 0, id: first.id)
        }
    }
}
