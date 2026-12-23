import SwiftUI
import VeneraCore

enum HistoryRoute: Hashable {
    case comic(ComicRoute)
    case tagSearch(TagSearchRoute)
    case tagDrilldown(TagDrilldownRoute)
}

private enum HistoryFocusRow: Hashable {
    case headerActions
    case comicsGrid
}

/// Tab 4: Online reading history with one-click resume reading (`OnlineReaderView`)
/// and comic detail drill-down.
struct HistoryView: View {
    let appViewModel: AppViewModel
    @Bindable var viewModel: HistoryViewModel

    @Environment(ReaderPresenter.self) private var readerPresenter
    @Environment(TVSidebarNavigator.self) private var sidebarNavigator: TVSidebarNavigator?

    @State private var navPath: [HistoryRoute] = []
    @State private var isClearConfirmPresented = false
    private typealias HistoryFocusID = TVRowFocusItem<HistoryFocusRow>
    @FocusState private var focusedItem: HistoryFocusID?

    var body: some View {
        NavigationStack(path: $navPath) {
            Group {
                if viewModel.isLoading && viewModel.items.isEmpty {
                    ProgressView("正在加载阅读历史…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let error = viewModel.errorMessage, viewModel.items.isEmpty {
                    TVErrorRetryView(message: error) {
                        Task { await viewModel.load() }
                    }
                } else if viewModel.items.isEmpty {
                    let emptyTitle = viewModel.hiddenDisabledCount > 0
                        ? "暂无已启用漫画源的阅读历史"
                        : "暂无阅读历史"
                    let emptyMessage: String = {
                        guard appViewModel.showHelperCaptions else { return "" }
                        if viewModel.hiddenDisabledCount > 0 {
                            return "另有 \(viewModel.hiddenDisabledCount) 部历史记录来自已禁用漫画源，重新启用对应漫画源后即可恢复显示。"
                        }
                        return "开始在线阅读漫画后，这里会自动记录您的阅读章节与页码进度。"
                    }()
                    TVEmptyStateView(
                        systemImage: "clock",
                        title: emptyTitle,
                        message: emptyMessage
                    )
                } else {
                    historyContent
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .onExitCommand {
                guard navPath.isEmpty, !isClearConfirmPresented else { return }
                sidebarNavigator?.present()
            }
            .navigationDestination(for: HistoryRoute.self) { route in
                switch route {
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
                    TagDrilldownSearchView(
                        appViewModel: appViewModel,
                        route: drilldownRoute,
                        onSelectComic: { comic in
                            navPath.append(.comic(ComicRoute(comic: comic)))
                        }
                    )
                }
            }
            .task {
                await viewModel.load()
            }
            .onChange(of: appViewModel.activeSources.map(\.key)) { _, _ in
                viewModel.updateSources(appViewModel.allSources)
            }
            .alert("确认清空全部阅读历史？", isPresented: $isClearConfirmPresented) {
                Button("取消", role: .cancel) {}
                Button("清空", role: .destructive) {
                    Task { await viewModel.clearAll() }
                }
            } message: {
                Text("清空后将移除本地保存的全部阅读章节与页码进度。")
            }
        }
    }

    private var historyContent: some View {
        ScrollViewReader { verticalProxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    Color.clear
                        .frame(height: 1)
                        .id("history-scroll-top")

                    HStack(spacing: 18) {
                        // 「历史」页名胶囊：位于头部行首，仅作页面标识（不可聚焦）。
                        Text("历史")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 22)
                            .frame(minHeight: 62)
                            .background(Capsule().fill(Color.veneraAccent.opacity(0.85)))
                            .accessibilityAddTraits(.isHeader)

                        Text("最近阅读（\(viewModel.items.count) 部）")
                            .font(.headline)
                            .foregroundStyle(.secondary)

                        if viewModel.hiddenDisabledCount > 0, appViewModel.showHelperCaptions {
                            Text("已隐藏 \(viewModel.hiddenDisabledCount) 部禁用源记录")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        Button {
                            guard !viewModel.isRefreshingMetadata else { return }
                            Task { await viewModel.refreshAllMetadata() }
                        } label: {
                            Label(
                                viewModel.isRefreshingMetadata ? "同步元数据中…" : "刷新信息",
                                systemImage: "arrow.triangle.2.circlepath"
                            )
                        }
                        .buttonStyle(TVPillButtonStyle())
                        .focused($focusedItem, equals: HistoryFocusID(row: .headerActions, index: 0, id: "refresh"))

                        Button(role: .destructive) {
                            isClearConfirmPresented = true
                        } label: {
                            Label("清空历史", systemImage: "trash")
                        }
                        .buttonStyle(TVPillButtonStyle(tint: .red))
                        .focused($focusedItem, equals: HistoryFocusID(row: .headerActions, index: 1, id: "clear"))
                    }
                    .padding(.horizontal, TVLayout.horizontalPadding)
                    .tvFullWidthFocusSection()

                    let cols = appViewModel.listColumnsPerRow
                    let indexedItems = viewModel.items.enumerated().map {
                        TVIndexedItem(index: $0.offset, element: $0.element, id: $0.element.id)
                    }
                    TVComicGrid(items: indexedItems, columns: cols) { entry in
                        let item = entry.element
                        ComicCardView(
                            comic: item.toComic(),
                            imageCache: appViewModel.imageCache,
                            badgeText: sourceName(for: item.sourceKey),
                            showEngagementBadge: false,
                            onSelect: {
                                resumeReading(item)
                            }
                        ) {
                            Button("继续阅读") {
                                resumeReading(item)
                            }
                            Button("查看漫画详情") {
                                navPath.append(.comic(ComicRoute(
                                    comicId: item.comicId,
                                    sourceKey: item.sourceKey,
                                    initialComic: item.toComic()
                                )))
                            }
                            Button("删除此记录", role: .destructive) {
                                Task { await viewModel.deleteItem(item) }
                            }
                        }
                        .focused($focusedItem, equals: HistoryFocusID(row: .comicsGrid, index: entry.index, id: entry.id))
                    }
                }
                .padding(.vertical, TVLayout.verticalPadding)
            }
            .onChange(of: focusedItem) { oldValue, newValue in
                guard navPath.isEmpty, !isClearConfirmPresented else { return }
                let cols = appViewModel.listColumnsPerRow
                let ordered: [HistoryFocusRow] = viewModel.items.isEmpty ? [.headerActions] : [.headerActions, .comicsGrid]
                let shouldReset = TVScrollResetPolicy.shouldScrollToTop(
                    oldValue: oldValue,
                    newValue: newValue,
                    orderedRows: ordered,
                    gridColumns: cols,
                    isTopResetRow: { _ in true },
                    isMultiRowGrid: { $0 == .comicsGrid }
                )
                if shouldReset {
                    withAnimation(.easeOut(duration: 0.2)) {
                        verticalProxy.scrollTo("history-scroll-top", anchor: .top)
                    }
                }
            }
        }
        .tvRowFocusNavigation(
            focus: $focusedItem,
            orderedRows: viewModel.items.isEmpty ? [.headerActions] : [.headerActions, .comicsGrid],
            isMultiRowGrid: { $0 == .comicsGrid },
            gridColumns: appViewModel.listColumnsPerRow,
            preferredItem: preferredFocusItem(for:)
        )
    }

    private func preferredFocusItem(for row: HistoryFocusRow) -> HistoryFocusID? {
        switch row {
        case .headerActions:
            return HistoryFocusID(row: .headerActions, index: 0, id: "refresh")
        case .comicsGrid:
            guard let first = viewModel.items.first else { return nil }
            return HistoryFocusID(row: .comicsGrid, index: 0, id: first.id)
        }
    }

    private func resumeReading(_ item: HistoryItem) {
        let readerVM = appViewModel.makeReaderViewModel(from: item)
        readerPresenter.present(
            ReaderLaunchTarget(
                viewModel: readerVM,
                initialChapterNumber: max(1, item.chapterIndex),
                initialPageNumber: max(1, item.pageIndex),
                initialGroupNumber: item.groupIndex
            )
        )
    }

    private func sourceName(for key: String) -> String {
        appViewModel.allSources.first { $0.key == key }?.name ?? key
    }
}
