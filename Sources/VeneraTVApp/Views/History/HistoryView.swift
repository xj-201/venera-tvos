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
                    TVEmptyStateView(
                        systemImage: "clock",
                        title: "暂无阅读历史",
                        message: "开始在线阅读漫画后，这里会自动记录您的阅读章节与页码进度。"
                    )
                } else {
                    historyContent
                }
            }
            .toolbar(.hidden, for: .navigationBar)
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
                LazyVStack(alignment: .leading, spacing: 28) {
                    Color.clear
                        .frame(height: 1)
                        .id("history-scroll-top")

                    HStack(spacing: 18) {
                        Text("最近阅读（\(viewModel.items.count) 部）")
                            .font(.headline)
                            .foregroundStyle(.secondary)

                        Spacer()

                        Button {
                            Task { await viewModel.refreshAllMetadata() }
                        } label: {
                            Label(
                                viewModel.isRefreshingMetadata ? "同步元数据中…" : "刷新信息",
                                systemImage: "arrow.triangle.2.circlepath"
                            )
                        }
                        .buttonStyle(TVPillButtonStyle())
                        .focused($focusedItem, equals: HistoryFocusID(row: .headerActions, index: 0, id: "refresh"))
                        .disabled(viewModel.isRefreshingMetadata)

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
                    LazyVGrid(
                        columns: TVLayout.posterGridColumns(forColumns: cols),
                        spacing: TVLayout.gridSpacing(forColumns: cols)
                    ) {
                        ForEach(Array(viewModel.items.enumerated()), id: \.element.id) { idx, item in
                            ComicCardView(
                                comic: item.toComic(),
                                imageCache: appViewModel.imageCache,
                                badgeText: sourceName(for: item.sourceKey),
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
                            .focused($focusedItem, equals: HistoryFocusID(row: .comicsGrid, index: idx, id: item.id))
                        }
                    }
                    .padding(.horizontal, TVLayout.horizontalPadding)
                    .tvFullWidthFocusSection(alignment: .center)
                }
                .padding(.vertical, TVLayout.verticalPadding)
            }
            .onChange(of: focusedItem) { oldValue, newValue in
                let cols = appViewModel.listColumnsPerRow
                if let newValue {
                    if newValue.row == .headerActions || (newValue.row == .comicsGrid && newValue.index < cols) {
                        withAnimation(.easeOut(duration: 0.2)) {
                            verticalProxy.scrollTo("history-scroll-top", anchor: .top)
                        }
                    }
                } else if oldValue != nil, navPath.isEmpty, !isClearConfirmPresented {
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
            preferredItem: preferredFocusItem(for:)
        )
    }

    private func preferredFocusItem(for row: HistoryFocusRow) -> HistoryFocusID? {
        switch row {
        case .headerActions:
            return viewModel.isRefreshingMetadata
                ? HistoryFocusID(row: .headerActions, index: 1, id: "clear")
                : HistoryFocusID(row: .headerActions, index: 0, id: "refresh")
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
