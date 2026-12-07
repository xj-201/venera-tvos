import SwiftUI
import VeneraCore

/// Navigation routes inside the Search tab's `NavigationStack`.
enum SearchRoute: Hashable {
    case drilldown(sourceKey: String)
    case comic(ComicRoute)
    case tagSearch(TagSearchRoute)
    case tagDrilldown(TagDrilldownRoute)
}

/// Tab 2: Multi-source concurrent search with Siri Remote dictation / Continuity Keyboard,
/// search history chips, source filter chips, and per-source horizontal result shelves.
struct AggregatedSearchView: View {
    let appViewModel: AppViewModel
    @Bindable var viewModel: SearchViewModel

    @State private var navPath: [SearchRoute] = []

    var body: some View {
        NavigationStack(path: $navPath) {
            Group {
                if viewModel.searchableSources.isEmpty {
                    TVNoSourcesOnboardingView(appViewModel: appViewModel)
                } else {
                    AggregatedSearchContentView(
                        appViewModel: appViewModel,
                        viewModel: viewModel,
                        onSelectComic: { comic in
                            navPath.append(.comic(ComicRoute(comic: comic)))
                        },
                        onOpenDrilldown: { sourceKey in
                            Task {
                                await viewModel.openDrilldown(for: sourceKey)
                            }
                        }
                    )
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: SearchRoute.self) { route in
                switch route {
                case .drilldown:
                    SourceSearchResultView(
                        appViewModel: appViewModel,
                        viewModel: viewModel,
                        onSelectComic: { comic in
                            navPath.append(.comic(ComicRoute(comic: comic)))
                        }
                    )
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
            .onChange(of: viewModel.drilldownSource?.key) { _, newKey in
                guard let newKey else { return }
                let targetRoute = SearchRoute.drilldown(sourceKey: newKey)
                if navPath.last != targetRoute {
                    navPath.append(targetRoute)
                }
            }
            .onChange(of: navPath) { _, updatedPath in
                let stillInDrilldown = updatedPath.contains {
                    if case .drilldown = $0 { return true }
                    return false
                }
                if !stillInDrilldown && viewModel.drilldownSource != nil {
                    viewModel.closeDrilldown()
                }
            }
        }
    }
}

/// Embedded aggregated search screen pushed onto the active tab's `NavigationStack` when tapping
/// a tag in `ComicDetailView`, preserving layer-by-layer Back navigation back to the detail page.
struct TagAggregatedSearchView: View {
    let appViewModel: AppViewModel
    let route: TagSearchRoute
    let onSelectComic: (Comic) -> Void
    let onOpenDrilldown: (TagDrilldownRoute) -> Void

    @State private var sessionViewModel: SearchViewModel?

    var body: some View {
        Group {
            if let sessionViewModel {
                if sessionViewModel.searchableSources.isEmpty {
                    TVNoSourcesOnboardingView(appViewModel: appViewModel)
                } else {
                    AggregatedSearchContentView(
                        appViewModel: appViewModel,
                        viewModel: sessionViewModel,
                        headerTitle: "标签聚合搜索：\(route.keyword)",
                        tagFilterKeyword: route.keyword,
                        onSelectComic: onSelectComic,
                        onOpenDrilldown: { sourceKey in
                            let activeKeyword = sessionViewModel.lastSearchedKeyword.isEmpty
                                ? route.keyword
                                : sessionViewModel.lastSearchedKeyword
                            onOpenDrilldown(
                                TagDrilldownRoute(
                                    sessionId: route.id,
                                    sourceKey: sourceKey,
                                    keyword: activeKeyword
                                )
                            )
                        }
                    )
                }
            } else {
                ProgressView("正在准备标签搜索…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .task(id: route.id) {
            let vm: SearchViewModel
            if let existing = sessionViewModel {
                vm = existing
            } else {
                vm = appViewModel.tagSearchSession(
                    for: route.id,
                    initialKeyword: route.keyword
                )
                sessionViewModel = vm
            }
            appViewModel.searchViewModel.addSearchHistory(route.keyword)
            if vm.groups.isEmpty && !vm.isSearching {
                await vm.search(keyword: route.keyword, tagPriority: route.keyword)
            }
        }
    }
}

/// Hosts single-source paginated drilldown pushed from `TagAggregatedSearchView` without
/// mutating `@Observable` session state inside `navigationDestination`.
struct TagDrilldownSearchView: View {
    let appViewModel: AppViewModel
    let route: TagDrilldownRoute
    let onSelectComic: (Comic) -> Void

    @State private var sessionViewModel: SearchViewModel?
    @State private var hasLoadedInitialDrilldown = false

    var body: some View {
        Group {
            if let sessionViewModel {
                SourceSearchResultView(
                    appViewModel: appViewModel,
                    viewModel: sessionViewModel,
                    onSelectComic: onSelectComic
                )
            } else {
                ProgressView("正在加载源内搜索…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .task(id: route.id) {
            let vm: SearchViewModel
            if let existing = sessionViewModel {
                vm = existing
            } else {
                vm = appViewModel.tagSearchSession(
                    for: route.sessionId,
                    initialKeyword: route.keyword
                )
                sessionViewModel = vm
            }
            guard !hasLoadedInitialDrilldown else { return }
            hasLoadedInitialDrilldown = true
            await vm.openDrilldown(for: route.sourceKey, keyword: route.keyword)
        }
    }
}

private enum SearchContentFocusRow: Hashable {
    case tagHeader
    case searchInput
    case sourceFilterHeader
    case sourceChips
    case historyHeader
    case historyChips
    case groupHeader(Int)
    case groupShelf(Int)
}

private typealias SearchContentFocusID = TVRowFocusItem<SearchContentFocusRow>

/// Reusable multi-source aggregated search UI shared between Tab 2 and pushed tag searches.
struct AggregatedSearchContentView: View {
    let appViewModel: AppViewModel
    @Bindable var viewModel: SearchViewModel
    var headerTitle: String? = nil
    var tagFilterKeyword: String? = nil
    let onSelectComic: (Comic) -> Void
    let onOpenDrilldown: (String) -> Void

    @FocusState private var focusedItem: SearchContentFocusID?
    @State private var onlyShowExactTagMatches = false
    @State private var isSourceOrderPresented = false

    var body: some View {
        ScrollViewReader { verticalProxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 32) {
                    Color.clear
                        .frame(height: 1)
                        .id("search-scroll-top")

                    if let headerTitle, !headerTitle.isEmpty {
                        if let tag = tagFilterKeyword, !tag.isEmpty {
                            HStack(spacing: 18) {
                                Text(headerTitle)
                                    .font(.title3.weight(.bold))

                                Spacer()

                                Button {
                                    onlyShowExactTagMatches.toggle()
                                } label: {
                                    Label(
                                        onlyShowExactTagMatches ? "仅看含「\(tag)」标签：开" : "仅看含「\(tag)」标签：关",
                                        systemImage: onlyShowExactTagMatches ? "tag.fill" : "tag"
                                    )
                                }
                                .buttonStyle(TVPillButtonStyle(isSelected: onlyShowExactTagMatches))
                                .focused($focusedItem, equals: SearchContentFocusID(row: .tagHeader, index: 0, id: "tag-filter"))
                            }
                            .padding(.horizontal, TVLayout.horizontalPadding)
                            .tvFullWidthFocusSection()
                        } else {
                            Text(headerTitle)
                                .font(.title3.weight(.bold))
                                .padding(.horizontal, TVLayout.horizontalPadding)
                        }
                    }

                    searchInputSection
                    sourceFilterSection

                    if !viewModel.searchHistory.isEmpty {
                        searchHistorySection
                    }

                    resultsSection
                }
                .padding(.vertical, TVLayout.verticalPadding)
            }
            .onChange(of: focusedItem) { oldValue, newValue in
                guard !isSourceOrderPresented else { return }
                let shouldReset = TVScrollResetPolicy.shouldScrollToTop(
                    oldValue: oldValue,
                    newValue: newValue,
                    orderedRows: orderedFocusRows,
                    gridColumns: 1,
                    isTopResetRow: { row in
                        switch row {
                        case .tagHeader, .searchInput:
                            return true
                        default:
                            return false
                        }
                    }
                )
                if shouldReset {
                    withAnimation(.easeOut(duration: 0.2)) {
                        verticalProxy.scrollTo("search-scroll-top", anchor: .top)
                    }
                }
            }
        }
        .tvRowFocusNavigation(
            focus: $focusedItem,
            orderedRows: orderedFocusRows,
            preferredItem: preferredFocusItem(for:)
        )
        .sheet(isPresented: $isSourceOrderPresented) {
            SourceOrderSheet(
                appViewModel: appViewModel,
                title: "搜索页漫画源排序",
                sources: viewModel.searchableSources
            )
        }
    }

    private var isJMSourceSelected: Bool {
        guard tagFilterKeyword == nil,
              let jmSource = appViewModel.enabledJMComicSource() else {
            return false
        }
        return viewModel.isSourceSelected(jmSource.key)
    }

    private var searchInputPrompt: String {
        isJMSourceSelected
            ? "输入漫画名、作者、标签或禁漫数字 ID（如 80507）"
            : "输入漫画名、作者或标签"
    }

    private var searchEmptyMessage: String {
        guard appViewModel.showHelperCaptions else { return "" }
        return isJMSourceSelected
            ? "输入关键词后将并发检索已勾选的漫画源；输入纯数字（如 80507）且已启用禁漫天堂时将直接打开对应漫画详情页。"
            : "输入关键词后将并发检索已勾选的漫画源。"
    }

    private var searchInputSection: some View {
        let isInputFocused = focusedItem?.row == .searchInput && focusedItem?.index == 0

        return HStack(spacing: 16) {
            HStack(spacing: 14) {
                Image(systemName: "magnifyingglass")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(isInputFocused ? .black : .secondary)

                TextField(searchInputPrompt, text: $viewModel.keyword)
                    .textFieldStyle(.plain)
                    .foregroundStyle(isInputFocused ? .black : .primary)
                    .focused($focusedItem, equals: SearchContentFocusID(row: .searchInput, index: 0, id: "input"))
                    .autocorrectionDisabled(true)
                    .submitLabel(.search)
                    .onSubmit {
                        submitSearch()
                    }
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity)
            .background(
                Capsule()
                    .fill(isInputFocused ? Color.white : Color.white.opacity(0.09))
            )
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(
                        isInputFocused ? Color.clear : Color.white.opacity(0.18),
                        lineWidth: 1
                    )
            )
            .scaleEffect(isInputFocused ? 1.025 : 1.0)
            .shadow(color: isInputFocused ? .white.opacity(0.22) : .clear, radius: 12, y: 6)
            .animation(.spring(response: 0.22, dampingFraction: 0.8), value: isInputFocused)

            if viewModel.isSearching {
                Button("取消") {
                    viewModel.cancelSearch()
                }
                .buttonStyle(TVPillButtonStyle())
                .focused($focusedItem, equals: SearchContentFocusID(row: .searchInput, index: 1, id: "cancel"))
            }
        }
        .padding(.horizontal, TVLayout.horizontalPadding)
        .tvFullWidthFocusSection()
    }

    private func submitSearch(overrideKeyword: String? = nil) {
        let rawQuery = overrideKeyword ?? viewModel.keyword
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        // If the user enters a pure numeric ID (e.g. 80507) and an enabled JM source exists,
        // open the matching JM comic detail page directly instead of doing a keyword search.
        if tagFilterKeyword == nil,
           AppViewModel.isPureNumericComicID(trimmed),
           let jmSource = appViewModel.enabledJMComicSource() {
            viewModel.keyword = trimmed
            viewModel.addSearchHistory(trimmed)
            onSelectComic(
                Comic(
                    id: trimmed,
                    sourceKey: jmSource.key,
                    title: "JM \(trimmed)",
                    cover: ""
                )
            )
            return
        }

        Task {
            await viewModel.search(keyword: trimmed, tagPriority: tagFilterKeyword)
        }
    }

    private var sourceFilterSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 16) {
                Text("搜索源筛选（已选 \(viewModel.selectedSourceKeys.count)/\(viewModel.searchableSources.count)）")
                    .font(.headline)
                    .foregroundStyle(.secondary)

                Button("全选") {
                    viewModel.selectAllSources()
                }
                .buttonStyle(TVPillButtonStyle())
                .focused($focusedItem, equals: SearchContentFocusID(row: .sourceFilterHeader, index: 0, id: "select-all"))

                if appViewModel.showHelperCaptions {
                    Text("点击漫画源可勾选 / 取消（长按可调序）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()
            }
            .padding(.horizontal, TVLayout.horizontalPadding)
            .tvFullWidthFocusSection()

            SearchFilterChipFlowLayout(horizontalSpacing: 16, verticalSpacing: 14) {
                let subsetKeys = viewModel.searchableSources.map(\.key)
                ForEach(Array(viewModel.searchableSources.enumerated()), id: \.element.key) { index, source in
                    let selected = viewModel.isSourceSelected(source.key)
                    Button {
                        if selected && viewModel.selectedSourceKeys.count <= 1 {
                            appViewModel.showToast("至少需要保留 1 个搜索源")
                        } else {
                            viewModel.toggleSourceSelection(source.key)
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            Text(source.name)
                        }
                    }
                    .buttonStyle(TVPillButtonStyle(isSelected: selected))
                    .focused($focusedItem, equals: SearchContentFocusID(row: .sourceChips, index: index, id: source.key))
                    .contextMenu {
                        if index > 0 {
                            Button("置顶") {
                                Task { await appViewModel.moveSourceToFirst(key: source.key) }
                            }
                            Button("前移一位") {
                                Task { await appViewModel.moveSource(key: source.key, step: -1, withinSubsetKeys: subsetKeys) }
                            }
                        }
                        if index < viewModel.searchableSources.count - 1 {
                            Button("后移一位") {
                                Task { await appViewModel.moveSource(key: source.key, step: 1, withinSubsetKeys: subsetKeys) }
                            }
                        }
                        Button("打开源排序管理") {
                            isSourceOrderPresented = true
                        }
                    }
                }
            }
            .padding(.horizontal, TVLayout.horizontalPadding)
            .padding(.vertical, 6)
            .tvFullWidthFocusSection()
        }
    }

    private var searchHistorySection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 16) {
                Text("搜索历史")
                    .font(.headline)
                    .foregroundStyle(.secondary)

                Button("清空历史") {
                    viewModel.clearSearchHistory()
                }
                .buttonStyle(TVPillButtonStyle())
                .focused($focusedItem, equals: SearchContentFocusID(row: .historyHeader, index: 0, id: "clear-history"))

                Spacer()
            }
            .padding(.horizontal, TVLayout.horizontalPadding)
            .tvFullWidthFocusSection()

            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 0) {
                        Color.clear
                            .frame(width: TVLayout.horizontalPadding, height: 1)
                            .id("history-leading")

                        HStack(spacing: 14) {
                            ForEach(Array(viewModel.searchHistory.enumerated()), id: \.element) { idx, term in
                                let item = SearchContentFocusID(row: .historyChips, index: idx, id: term)
                                Button(term) {
                                    submitSearch(overrideKeyword: term)
                                }
                                .buttonStyle(TVPillButtonStyle())
                                .focused($focusedItem, equals: item)
                                .id(item)
                                .contextMenu {
                                    Button("搜索「\(term)」") {
                                        submitSearch(overrideKeyword: term)
                                    }
                                    Button("删除此记录", role: .destructive) {
                                        viewModel.removeSearchHistory(term)
                                    }
                                }
                            }
                        }

                        Color.clear
                            .frame(width: TVLayout.horizontalPadding, height: 1)
                    }
                    .padding(.vertical, 12)
                }
                .onChange(of: focusedItem) { _, newValue in
                    if let newValue, newValue.row == .historyChips {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            if newValue.index == 0 {
                                proxy.scrollTo("history-leading", anchor: .leading)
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

    @ViewBuilder
    private var resultsSection: some View {
        if viewModel.groups.isEmpty {
            TVEmptyStateView(
                systemImage: "magnifyingglass",
                title: "跨源聚合搜索",
                message: searchEmptyMessage
            )
            .padding(.top, 24)
        } else {
            VStack(alignment: .leading, spacing: 40) {
                ForEach(Array(viewModel.groups.enumerated()), id: \.element.id) { idx, group in
                    searchGroupShelf(group, groupIndex: idx)
                }
            }
        }
    }

    private func filteredComics(for page: ComicPageResult) -> [Comic] {
        guard onlyShowExactTagMatches, let tag = tagFilterKeyword, !tag.isEmpty else {
            return page.comics
        }
        return page.comics.filter { SearchViewModel.comicMatchesTag($0, tag: tag) }
    }

    private func searchGroupShelf(_ group: AggregatedSearchGroup, groupIndex: Int) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 16) {
                Text(group.sourceName)
                    .font(.title3.weight(.bold))

                if case .loaded(let page) = group.status {
                    let visible = filteredComics(for: page)
                    Text("\(visible.count) 条结果\(group.hasMore ? "+" : "")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button {
                    onOpenDrilldown(group.sourceKey)
                } label: {
                    Label("深入搜索 / 筛选", systemImage: "chevron.right")
                }
                .buttonStyle(TVPillButtonStyle())
                .focused($focusedItem, equals: SearchContentFocusID(row: .groupHeader(groupIndex), index: 0, id: "drill-\(group.sourceKey)"))
            }
            .padding(.horizontal, TVLayout.horizontalPadding)
            .tvFullWidthFocusSection()

            switch group.status {
            case .loading:
                HStack(spacing: 14) {
                    ProgressView()
                    Text("正在检索 \(group.sourceName)…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, TVLayout.horizontalPadding)
                .padding(.vertical, 48)

            case .failed(let message):
                HStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                .padding(.horizontal, TVLayout.horizontalPadding)
                .padding(.vertical, 28)

            case .loaded(let page):
                let visibleComics = filteredComics(for: page)
                if visibleComics.isEmpty {
                    Text(onlyShowExactTagMatches ? "该源当前页结果中暂无显式包含该标签的作品（可关闭右上角「仅看标签匹配」）" : "未在该漫画源中找到匹配作品")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, TVLayout.horizontalPadding)
                        .padding(.vertical, 28)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 0) {
                                Color.clear
                                    .frame(width: TVLayout.horizontalPadding, height: 1)
                                    .id("group-\(groupIndex)-leading")

                                LazyHStack(alignment: .top, spacing: TVLayout.gridSpacing(forColumns: appViewModel.listColumnsPerRow)) {
                                    ForEach(TVLayout.indexedComics(visibleComics)) { entry in
                                        let cardItem = SearchContentFocusID(row: .groupShelf(groupIndex), index: entry.index, id: entry.id)
                                        ComicCardView(
                                            comic: entry.comic,
                                            imageCache: appViewModel.imageCache,
                                            showFavoriteBadge: true,
                                            onSelect: {
                                                onSelectComic(entry.comic)
                                            }
                                        ) {
                                            Button("查看详情") {
                                                onSelectComic(entry.comic)
                                            }
                                            Button("在「\(group.sourceName)」中查看更多") {
                                                onOpenDrilldown(group.sourceKey)
                                            }
                                        }
                                        .focused($focusedItem, equals: cardItem)
                                        .id(cardItem)
                                    }
                                }

                                Color.clear
                                    .frame(width: TVLayout.horizontalPadding, height: 1)
                            }
                            .padding(.vertical, 22)
                        }
                        .onChange(of: focusedItem) { _, newValue in
                            if let newValue, newValue.row == .groupShelf(groupIndex) && newValue.index == 0 {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    proxy.scrollTo("group-\(groupIndex)-leading", anchor: .leading)
                                }
                            }
                        }
                    }
                    .tvFullWidthFocusSection()
                }
            }
        }
    }

    // MARK: - Row Focus Order

    private var orderedFocusRows: [SearchContentFocusRow] {
        var rows: [SearchContentFocusRow] = []
        if let headerTitle, !headerTitle.isEmpty, let tag = tagFilterKeyword, !tag.isEmpty {
            rows.append(.tagHeader)
        }
        rows.append(.searchInput)
        rows.append(.sourceFilterHeader)
        if !viewModel.searchableSources.isEmpty {
            rows.append(.sourceChips)
        }
        if !viewModel.searchHistory.isEmpty {
            rows.append(.historyHeader)
            rows.append(.historyChips)
        }
        for (idx, group) in viewModel.groups.enumerated() {
            rows.append(.groupHeader(idx))
            if case .loaded(let page) = group.status, !filteredComics(for: page).isEmpty {
                rows.append(.groupShelf(idx))
            }
        }
        return rows
    }

    private func preferredFocusItem(for row: SearchContentFocusRow) -> SearchContentFocusID? {
        switch row {
        case .tagHeader:
            return SearchContentFocusID(row: .tagHeader, index: 0, id: "tag-filter")

        case .searchInput:
            return SearchContentFocusID(row: .searchInput, index: 0, id: "input")

        case .sourceFilterHeader:
            return SearchContentFocusID(row: .sourceFilterHeader, index: 0, id: "select-all")

        case .sourceChips:
            guard !viewModel.searchableSources.isEmpty else { return nil }
            if let idx = viewModel.searchableSources.firstIndex(where: { viewModel.isSourceSelected($0.key) }) {
                return SearchContentFocusID(row: .sourceChips, index: idx, id: viewModel.searchableSources[idx].key)
            }
            return SearchContentFocusID(row: .sourceChips, index: 0, id: viewModel.searchableSources[0].key)

        case .historyHeader:
            return SearchContentFocusID(row: .historyHeader, index: 0, id: "clear-history")

        case .historyChips:
            guard let first = viewModel.searchHistory.first else { return nil }
            return SearchContentFocusID(row: .historyChips, index: 0, id: first)

        case .groupHeader(let idx):
            guard viewModel.groups.indices.contains(idx) else { return nil }
            return SearchContentFocusID(row: .groupHeader(idx), index: 0, id: "drill-\(viewModel.groups[idx].sourceKey)")

        case .groupShelf(let idx):
            guard viewModel.groups.indices.contains(idx),
                  case .loaded(let page) = viewModel.groups[idx].status,
                  let first = filteredComics(for: page).first else {
                return nil
            }
            return SearchContentFocusID(row: .groupShelf(idx), index: 0, id: first.uniqueID)
        }
    }
}

/// Multi-row wrapping layout for search source filter pills on tvOS so every source chip
/// remains directly reachable by D-pad without right-aligned header buttons trapping focus.
private struct SearchFilterChipFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 16
    var verticalSpacing: CGFloat = 14

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        let resolvedWidth = max(1, proposal.replacingUnspecifiedDimensions(by: CGSize(width: 1600, height: 400)).width)
        return computePlacement(maxWidth: resolvedWidth, subviews: subviews).size
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        let placement = computePlacement(maxWidth: max(1, bounds.width), subviews: subviews)
        for (index, frame) in placement.frames.enumerated() where index < subviews.count {
            subviews[index].place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(width: frame.width, height: frame.height)
            )
        }
    }

    private func computePlacement(
        maxWidth: CGFloat,
        subviews: Subviews
    ) -> (size: CGSize, frames: [CGRect]) {
        var frames: [CGRect] = []
        frames.reserveCapacity(subviews.count)
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for subview in subviews {
            let measured = subview.sizeThatFits(.unspecified)
            let clampedWidth = min(measured.width, maxWidth)
            if x > 0 && x + clampedWidth > maxWidth {
                x = 0
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            let frame = CGRect(x: x, y: y, width: clampedWidth, height: measured.height)
            frames.append(frame)
            usedWidth = max(usedWidth, frame.maxX)
            rowHeight = max(rowHeight, measured.height)
            x += clampedWidth + horizontalSpacing
        }

        let totalHeight = frames.isEmpty ? 0 : (y + rowHeight)
        return (CGSize(width: min(maxWidth, usedWidth), height: totalHeight), frames)
    }
}
