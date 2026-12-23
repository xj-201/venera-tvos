import Foundation
import Observation

/// ViewModel driving aggregated multi-source search, search history,
/// source filter chips, and single-source paginated drilldown (including category-backed tag drilldown).
@MainActor
@Observable
public final class SearchViewModel {
    private let searchService: AggregatedSearchService
    private let sourceManager: ComicSourceManager
    private let userDefaultsSuiteName: String?

    private static let searchHistoryDefaultsKey = "venera.tvos.searchHistory"
    private static let selectedSearchSourcesDefaultsKey = "venera.tvos.selectedSearchSources"
    private static let maxHistoryCount = 50

    // MARK: - Search Input & History

    public var keyword: String = ""
    public var lastSearchedKeyword: String = ""
    public var searchHistory: [String] = []

    // MARK: - Source Filters & Aggregated Results

    public var searchableSources: [ComicSourceDescriptor] = []
    public var selectedSourceKeys: Set<String> = []
    /// When the user last changed the source selection themselves (toggle / select-all).
    /// Inherited selections (`adoptSourceSelection`) and adoptions from tag sessions
    /// (`adoptUserSourceSelection(_:changedAt:)`, which replays the original user-action time)
    /// do not advance this past the user's actual choice, so the main search can tell whether
    /// a tag-search session holds a newer user choice worth adopting.
    public private(set) var lastUserSourceSelectionAt: Date?
    public var groups: [AggregatedSearchGroup] = []
    public var isSearching: Bool = false

    private var perSourceSearchTasks: [String: Task<Void, Never>] = [:]
    private var perSourceGenerations: [String: Int] = [:]
    private var hasExplicitSourceSelection = false
    private let persistsSourceSelection: Bool
    private var lastSearchWasTagMode = false
    private var lastTagPriority: String?

    // MARK: - Single-Source Drilldown

    public var drilldownSource: ComicSourceDescriptor?
    public var drilldownKeyword: String = ""
    public var drilldownOptionGroups: [SearchOptionGroup] = []
    public var drilldownSelectedOptions: [String] = []
    public var drilldownComics: [Comic] = []
    public var isLoadingDrilldown: Bool = false
    public var isLoadingMoreDrilldown: Bool = false
    public var drilldownErrorMessage: String?

    private var drilldownPageNumber: Int = 1
    private var drilldownMaxPage: Int?
    private var drilldownNextToken: String?
    private var drilldownCategoryItem: CategoryItem?

    /// Incremented whenever the drilldown target or query/options change, or a fresh page-1
    /// reload supersedes an in-flight request. Captured by drilldown loads and checked after `await`.
    private var drilldownGeneration: Int = 0

    public var hasMoreDrilldown: Bool {
        if drilldownCategoryItem != nil {
            if let drilldownMaxPage {
                return drilldownPageNumber < drilldownMaxPage
            }
            return false
        }
        guard let source = drilldownSource, let searchDesc = source.search else { return false }
        if searchDesc.usesNextToken {
            return drilldownNextToken?.isEmpty == false
        }
        if let drilldownMaxPage {
            return drilldownPageNumber < drilldownMaxPage
        }
        return false
    }

    // MARK: - Initialization

    public init(
        searchService: AggregatedSearchService,
        sourceManager: ComicSourceManager,
        userDefaultsSuiteName: String? = nil,
        persistsSourceSelection: Bool = true
    ) {
        self.searchService = searchService
        self.sourceManager = sourceManager
        self.userDefaultsSuiteName = userDefaultsSuiteName
        self.persistsSourceSelection = persistsSourceSelection
        loadPersistedState()
    }

    // MARK: - Source Configuration

    public func updateSources(_ enabledSources: [ComicSourceDescriptor]) {
        searchableSources = enabledSources.filter(\.supportsSearch)
        let validKeys = Set(searchableSources.map(\.key))

        if !hasExplicitSourceSelection || selectedSourceKeys.isEmpty {
            selectedSourceKeys = validKeys
        } else {
            selectedSourceKeys = selectedSourceKeys.intersection(validKeys)
            if selectedSourceKeys.isEmpty {
                selectedSourceKeys = validKeys
            }
        }

        if !groups.isEmpty {
            let staleKeys = Set(groups.map(\.sourceKey)).subtracting(validKeys)
            for staleKey in staleKeys {
                perSourceSearchTasks.removeValue(forKey: staleKey)?.cancel()
                perSourceGenerations[staleKey, default: 0] += 1
            }
            groups.removeAll { !validKeys.contains($0.sourceKey) }
            sortGroupsBySourceOrder()
            isSearching = !perSourceSearchTasks.isEmpty
        }
    }

    public func isSourceSelected(_ sourceKey: String) -> Bool {
        selectedSourceKeys.contains(sourceKey)
    }

    /// Adopts an inherited source selection (e.g. from the previous tag-search session),
    /// marking it explicit so later `updateSources` calls preserve it. Does not count as a
    /// user-made change (`lastUserSourceSelectionAt` stays untouched).
    public func adoptSourceSelection(_ keys: Set<String>) {
        guard !keys.isEmpty else { return }
        selectedSourceKeys = keys
        hasExplicitSourceSelection = true
    }

    /// Adopts a newer user-made selection performed on another search surface (a tag-search
    /// session) into this — persisting — main search: replaces the selection, records the
    /// original user-action time so the adopted state is not itself treated as a further user
    /// change, refreshes in-flight search groups the same way an explicit toggle would, and
    /// persists the selection as this view model's own.
    public func adoptUserSourceSelection(_ keys: Set<String>, changedAt: Date) {
        guard !keys.isEmpty else { return }

        // Always absorb the observed user-action time, even when the selection already
        // matches: otherwise, once the newer tag session is FIFO-evicted, a sync could
        // still see an older differing session as "newer than main" and roll the main
        // search back to a selection the user already abandoned.
        advanceUserSourceSelectionWatermark(to: changedAt)

        guard keys != selectedSourceKeys else { return }

        let removedKeys = selectedSourceKeys.subtracting(keys)
        for removedKey in removedKeys {
            perSourceSearchTasks.removeValue(forKey: removedKey)?.cancel()
            perSourceGenerations[removedKey, default: 0] += 1
            groups.removeAll { $0.sourceKey == removedKey }
        }

        selectedSourceKeys = keys
        hasExplicitSourceSelection = true

        // Mirror `toggleSourceSelection`: with an active query, sources that became selected
        // get their shelves filled in so the visible results match the adopted selection.
        let activeQuery = lastSearchedKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
        if !activeQuery.isEmpty {
            for source in searchableSources where keys.contains(source.key) {
                guard !groups.contains(where: { $0.sourceKey == source.key }) else { continue }
                upsertGroupInOrder(
                    AggregatedSearchGroup(
                        sourceKey: source.key,
                        sourceName: source.name,
                        status: .loading
                    )
                )
                _ = launchPerSourceSearchTask(
                    for: source,
                    query: activeQuery,
                    isTagSearch: lastSearchWasTagMode,
                    tagPriority: lastTagPriority
                )
            }
        }
        isSearching = !perSourceSearchTasks.isEmpty
        saveSelectedSourceKeys()
    }

    public func toggleSourceSelection(_ sourceKey: String) {
        hasExplicitSourceSelection = true
        if selectedSourceKeys.contains(sourceKey) {
            // Keep at least one source selected if possible.
            guard selectedSourceKeys.count > 1 else {
                // No-op branch: nothing changed, so do not stamp a new user-action time.
                return
            }
            selectedSourceKeys.remove(sourceKey)
            advanceUserSourceSelectionWatermark(to: Date())
            perSourceSearchTasks.removeValue(forKey: sourceKey)?.cancel()
            perSourceGenerations[sourceKey, default: 0] += 1
            groups.removeAll { $0.sourceKey == sourceKey }
            isSearching = !perSourceSearchTasks.isEmpty
        } else {
            selectedSourceKeys.insert(sourceKey)
            advanceUserSourceSelectionWatermark(to: Date())
            let activeQuery = lastSearchedKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
            if !activeQuery.isEmpty,
               let source = searchableSources.first(where: { $0.key == sourceKey }),
               !groups.contains(where: { $0.sourceKey == sourceKey }) {
                upsertGroupInOrder(
                    AggregatedSearchGroup(
                        sourceKey: source.key,
                        sourceName: source.name,
                        status: .loading
                    )
                )
                isSearching = true
                _ = launchPerSourceSearchTask(
                    for: source,
                    query: activeQuery,
                    isTagSearch: lastSearchWasTagMode,
                    tagPriority: lastTagPriority
                )
            }
        }
        saveSelectedSourceKeys()
    }

    public func selectAllSources() {
        hasExplicitSourceSelection = true
        let allKeys = Set(searchableSources.map(\.key))
        if allKeys != selectedSourceKeys {
            selectedSourceKeys = allKeys
            advanceUserSourceSelectionWatermark(to: Date())
            saveSelectedSourceKeys()
        }

        let activeQuery = lastSearchedKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !activeQuery.isEmpty else { return }
        for source in searchableSources where !groups.contains(where: { $0.sourceKey == source.key }) {
            upsertGroupInOrder(
                AggregatedSearchGroup(
                    sourceKey: source.key,
                    sourceName: source.name,
                    status: .loading
                )
            )
            isSearching = true
            _ = launchPerSourceSearchTask(
                for: source,
                query: activeQuery,
                isTagSearch: lastSearchWasTagMode,
                tagPriority: lastTagPriority
            )
        }
    }

    // MARK: - Aggregated Search

    public func search(keyword overrideKeyword: String? = nil, tagPriority: String? = nil) async {
        let query = (overrideKeyword ?? keyword).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }

        keyword = query
        lastSearchedKeyword = query
        addSearchHistory(query)

        cancelAllPerSourceTasks()

        let normalizedTagPriority = tagPriority?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let isTagSearch = normalizedTagPriority?.isEmpty == false
        lastSearchWasTagMode = isTagSearch
        lastTagPriority = normalizedTagPriority

        let targetSources = searchableSources.filter { selectedSourceKeys.contains($0.key) }
        guard !targetSources.isEmpty else {
            groups = []
            isSearching = false
            return
        }

        groups = targetSources.map {
            AggregatedSearchGroup(
                sourceKey: $0.key,
                sourceName: $0.name,
                status: .loading
            )
        }
        isSearching = true

        var launchedTasks: [Task<Void, Never>] = []
        launchedTasks.reserveCapacity(targetSources.count)
        for source in targetSources {
            let task = launchPerSourceSearchTask(
                for: source,
                query: query,
                isTagSearch: isTagSearch,
                tagPriority: normalizedTagPriority
            )
            launchedTasks.append(task)
        }

        for task in launchedTasks {
            await task.value
        }
    }

    private func launchPerSourceSearchTask(
        for source: ComicSourceDescriptor,
        query: String,
        isTagSearch: Bool,
        tagPriority: String?
    ) -> Task<Void, Never> {
        perSourceSearchTasks.removeValue(forKey: source.key)?.cancel()
        let generation = (perSourceGenerations[source.key] ?? 0) + 1
        perSourceGenerations[source.key] = generation
        let service = searchService

        let task = Task { [weak self] in
            let results = await service.searchAll(
                keyword: query,
                sources: [source],
                isTagSearch: isTagSearch
            ) { groupUpdate in
                let prioritizedUpdate = Self.prioritizingTagMatches(groupUpdate, tag: tagPriority)
                await MainActor.run {
                    guard let self,
                          !Task.isCancelled,
                          self.perSourceGenerations[source.key] == generation,
                          self.selectedSourceKeys.contains(source.key) else {
                        return
                    }
                    self.upsertGroupInOrder(prioritizedUpdate)
                }
            }
            await MainActor.run {
                guard let self, self.perSourceGenerations[source.key] == generation else { return }
                if !Task.isCancelled,
                   self.selectedSourceKeys.contains(source.key),
                   let finalGroup = results.first {
                    let prioritized = Self.prioritizingTagMatches(finalGroup, tag: tagPriority)
                    self.upsertGroupInOrder(prioritized)
                }
                self.perSourceSearchTasks.removeValue(forKey: source.key)
                self.isSearching = !self.perSourceSearchTasks.isEmpty
            }
        }
        perSourceSearchTasks[source.key] = task
        return task
    }

    private func upsertGroupInOrder(_ group: AggregatedSearchGroup) {
        if let idx = groups.firstIndex(where: { $0.sourceKey == group.sourceKey }) {
            groups[idx] = group
        } else {
            groups.append(group)
            sortGroupsBySourceOrder()
        }
    }

    private func sortGroupsBySourceOrder() {
        let rank = Dictionary(uniqueKeysWithValues: searchableSources.enumerated().map { ($0.element.key, $0.offset) })
        groups.sort { (rank[$0.sourceKey] ?? .max) < (rank[$1.sourceKey] ?? .max) }
    }

    private func cancelAllPerSourceTasks() {
        for (key, task) in perSourceSearchTasks {
            perSourceGenerations[key, default: 0] += 1
            task.cancel()
        }
        perSourceSearchTasks.removeAll()
    }

    /// Checks whether a comic directly carries `tag` in its `tags` list or `subtitle` (author/label),
    /// with Simplified/Traditional Chinese variant normalization.
    public nonisolated static func comicMatchesTag(_ comic: Comic, tag: String) -> Bool {
        AggregatedSearchService.comic(comic, matchesTag: tag)
    }

    private nonisolated static func prioritizingTagMatches(
        _ group: AggregatedSearchGroup,
        tag: String?
    ) -> AggregatedSearchGroup {
        guard let tag, !tag.isEmpty, case .loaded(let page) = group.status, !page.comics.isEmpty else {
            return group
        }
        var matched: [Comic] = []
        var remaining: [Comic] = []
        matched.reserveCapacity(page.comics.count)
        for comic in page.comics {
            if comicMatchesTag(comic, tag: tag) {
                matched.append(comic)
            } else {
                remaining.append(comic)
            }
        }
        guard !matched.isEmpty && !remaining.isEmpty else {
            return group
        }
        let reorderedPage = ComicPageResult(
            comics: matched + remaining,
            maxPage: page.maxPage,
            nextToken: page.nextToken,
            currentPage: page.currentPage
        )
        return AggregatedSearchGroup(
            sourceKey: group.sourceKey,
            sourceName: group.sourceName,
            status: .loaded(reorderedPage)
        )
    }

    public func cancelSearch() {
        cancelAllPerSourceTasks()
        isSearching = false
    }

    // MARK: - Single-Source Drilldown

    public func openDrilldown(
        for sourceKey: String,
        keyword overrideKeyword: String? = nil,
        presetOptions: [String]? = nil
    ) async {
        guard let source = searchableSources.first(where: { $0.key == sourceKey }) else { return }
        let query = (overrideKeyword ?? (lastSearchedKeyword.isEmpty ? keyword : lastSearchedKeyword))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }

        bumpDrilldownGeneration()
        let generation = drilldownGeneration

        drilldownSource = source
        drilldownKeyword = query
        drilldownCategoryItem = nil

        if (lastSearchWasTagMode || query == lastSearchedKeyword),
           let catItem = AggregatedSearchService.matchingCategoryItem(in: source, for: query) {
            if catItem.target.action == .category && source.hasCategoryComics {
                await configureCategoryDrilldown(
                    source: source,
                    categoryItem: catItem,
                    presetOptions: presetOptions,
                    generation: generation
                )
                guard drilldownGeneration == generation else { return }
                await reloadDrilldown()
                return
            }
            if lastSearchWasTagMode && catItem.target.action == .search {
                let canonical = catItem.target.keyword?.trimmingCharacters(in: .whitespacesAndNewlines)
                if let canonical, !canonical.isEmpty {
                    drilldownKeyword = canonical
                }
            }
        }

        configureKeywordDrilldown(source: source, presetOptions: presetOptions)
        await reloadDrilldown()
    }

    public func selectDrilldownOption(groupIndex: Int, value: String) async {
        guard drilldownOptionGroups.indices.contains(groupIndex),
              drilldownSelectedOptions.indices.contains(groupIndex) else {
            return
        }
        guard drilldownSelectedOptions[groupIndex] != value else { return }
        drilldownSelectedOptions[groupIndex] = value
        await reloadDrilldown()
    }

    public func reloadDrilldown() async {
        guard let source = drilldownSource else { return }
        let query = drilldownKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }

        // If the user edited the drilldown query away from the active category tag,
        // seamlessly switch back to keyword search mode with the source's search options.
        if let activeCat = drilldownCategoryItem {
            let matched = AggregatedSearchService.matchingCategoryItem(in: source, for: query)
            if matched?.id != activeCat.id {
                drilldownCategoryItem = nil
                configureKeywordDrilldown(source: source, presetOptions: nil)
            }
        }

        bumpDrilldownGeneration()
        let generation = drilldownGeneration
        let sourceKey = source.key

        drilldownComics = []
        drilldownPageNumber = 1
        drilldownMaxPage = nil
        drilldownNextToken = nil
        drilldownErrorMessage = nil
        isLoadingDrilldown = true
        defer {
            if drilldownGeneration == generation {
                isLoadingDrilldown = false
            }
        }

        let requestOptions = drilldownSelectedOptions
        let requestCategoryID = drilldownCategoryItem?.id
        do {
            let result: ComicPageResult
            if let catItem = drilldownCategoryItem {
                result = try await searchService.searchCategory(
                    source: source,
                    categoryItem: catItem,
                    options: requestOptions,
                    page: 1
                )
            } else {
                result = try await searchService.searchSource(
                    source: source,
                    keyword: query,
                    options: requestOptions,
                    page: 1,
                    nextToken: nil
                )
            }
            guard drilldownGeneration == generation,
                  drilldownSource?.key == sourceKey,
                  drilldownKeyword == query,
                  drilldownCategoryItem?.id == requestCategoryID else {
                return
            }
            drilldownComics = result.comics
            drilldownMaxPage = result.maxPage
            drilldownNextToken = result.nextToken
            drilldownPageNumber = 1
        } catch {
            guard drilldownGeneration == generation,
                  drilldownSource?.key == sourceKey,
                  drilldownKeyword == query,
                  drilldownCategoryItem?.id == requestCategoryID else {
                return
            }
            drilldownErrorMessage = error.localizedDescription
        }
    }

    public func loadMoreDrilldown() async {
        guard !isLoadingDrilldown, !isLoadingMoreDrilldown, hasMoreDrilldown,
              let source = drilldownSource else {
            return
        }
        let generation = drilldownGeneration
        let sourceKey = source.key
        let keyword = drilldownKeyword
        let requestOptions = drilldownSelectedOptions
        let requestCategoryID = drilldownCategoryItem?.id
        let basePageNumber = drilldownPageNumber
        let nextPage = basePageNumber + 1
        isLoadingMoreDrilldown = true
        defer {
            if drilldownGeneration == generation {
                isLoadingMoreDrilldown = false
            }
        }

        do {
            let result: ComicPageResult
            if let catItem = drilldownCategoryItem {
                result = try await searchService.searchCategory(
                    source: source,
                    categoryItem: catItem,
                    options: requestOptions,
                    page: nextPage
                )
            } else {
                result = try await searchService.searchSource(
                    source: source,
                    keyword: keyword,
                    options: requestOptions,
                    page: nextPage,
                    nextToken: drilldownNextToken
                )
            }
            guard drilldownGeneration == generation,
                  drilldownSource?.key == sourceKey,
                  drilldownKeyword == keyword,
                  drilldownCategoryItem?.id == requestCategoryID,
                  drilldownPageNumber == basePageNumber else {
                return
            }
            drilldownComics.append(contentsOf: result.comics)
            drilldownMaxPage = result.maxPage ?? drilldownMaxPage
            drilldownNextToken = result.nextToken
            drilldownPageNumber = nextPage
        } catch {
            guard drilldownGeneration == generation,
                  drilldownSource?.key == sourceKey,
                  drilldownKeyword == keyword,
                  drilldownCategoryItem?.id == requestCategoryID,
                  drilldownPageNumber == basePageNumber else {
                return
            }
            drilldownErrorMessage = error.localizedDescription
        }
    }

    public func closeDrilldown() {
        bumpDrilldownGeneration()
        drilldownSource = nil
        drilldownKeyword = ""
        drilldownOptionGroups = []
        drilldownSelectedOptions = []
        drilldownComics = []
        drilldownPageNumber = 1
        drilldownMaxPage = nil
        drilldownNextToken = nil
        drilldownErrorMessage = nil
        drilldownCategoryItem = nil
    }

    // MARK: - Search History Persistence

    public func addSearchHistory(_ term: String) {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        searchHistory.removeAll { $0 == trimmed }
        searchHistory.insert(trimmed, at: 0)
        if searchHistory.count > Self.maxHistoryCount {
            searchHistory = Array(searchHistory.prefix(Self.maxHistoryCount))
        }
        defaults.set(searchHistory, forKey: Self.searchHistoryDefaultsKey)
    }

    public func removeSearchHistory(_ term: String) {
        searchHistory.removeAll { $0 == term }
        defaults.set(searchHistory, forKey: Self.searchHistoryDefaultsKey)
    }

    public func clearSearchHistory() {
        searchHistory.removeAll()
        defaults.removeObject(forKey: Self.searchHistoryDefaultsKey)
    }

    // MARK: - Private Drilldown & UserDefaults Helpers

    /// Invalidates every in-flight drilldown load and clears their loading flags.
    private func bumpDrilldownGeneration() {
        drilldownGeneration &+= 1
        isLoadingDrilldown = false
        isLoadingMoreDrilldown = false
    }

    private func configureKeywordDrilldown(
        source: ComicSourceDescriptor,
        presetOptions: [String]?
    ) {
        drilldownOptionGroups = source.search?.options ?? []
        drilldownSelectedOptions = drilldownOptionGroups.enumerated().map { idx, group in
            if let presetOptions, presetOptions.indices.contains(idx), !presetOptions[idx].isEmpty {
                return presetOptions[idx]
            }
            return group.defaultValue
        }
    }

    private func configureCategoryDrilldown(
        source: ComicSourceDescriptor,
        categoryItem: CategoryItem,
        presetOptions: [String]?,
        generation: Int
    ) async {
        drilldownCategoryItem = categoryItem
        let categoryGroups = (try? await searchService.loadCategoryOptionGroups(
            for: source,
            categoryItem: categoryItem
        )) ?? source.categoryOptions.filter {
            $0.isVisible(forCategory: categoryItem.target.category ?? categoryItem.label)
        }
        guard drilldownGeneration == generation,
              drilldownSource?.key == source.key,
              drilldownCategoryItem?.id == categoryItem.id else {
            return
        }
        drilldownOptionGroups = categoryGroups.map { group in
            SearchOptionGroup(
                label: group.label,
                type: .select,
                options: group.options,
                defaultRawValue: group.defaultValue
            )
        }
        drilldownSelectedOptions = categoryGroups.enumerated().map { idx, group in
            if let presetOptions, presetOptions.indices.contains(idx), !presetOptions[idx].isEmpty {
                return presetOptions[idx]
            }
            if categoryItem.target.options.indices.contains(idx), !categoryItem.target.options[idx].isEmpty {
                return categoryItem.target.options[idx]
            }
            return group.defaultValue
        }
    }

    private var defaults: UserDefaults {
        if let userDefaultsSuiteName, let suite = UserDefaults(suiteName: userDefaultsSuiteName) {
            return suite
        }
        return .standard
    }

    private func loadPersistedState() {
        if let savedHistory = defaults.stringArray(forKey: Self.searchHistoryDefaultsKey) {
            searchHistory = savedHistory
        }
        if persistsSourceSelection,
           let savedKeys = defaults.stringArray(forKey: Self.selectedSearchSourcesDefaultsKey) {
            hasExplicitSourceSelection = true
            selectedSourceKeys = Set(savedKeys)
        }
    }

    /// Advances the user-action watermark monotonically; it never moves backwards, so an
    /// adopted (older) tag-session timestamp cannot erase a newer local user action.
    private func advanceUserSourceSelectionWatermark(to date: Date) {
        lastUserSourceSelectionAt = max(lastUserSourceSelectionAt ?? .distantPast, date)
    }

    private func saveSelectedSourceKeys() {
        guard persistsSourceSelection else { return }
        defaults.set(Array(selectedSourceKeys).sorted(), forKey: Self.selectedSearchSourcesDefaultsKey)
    }
}
