import Foundation
import Observation

/// ViewModel driving aggregated multi-source search, search history,
/// source filter chips, and single-source paginated drilldown.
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
    public var groups: [AggregatedSearchGroup] = []
    public var isSearching: Bool = false

    private var activeSearchTask: Task<Void, Never>?
    private var hasExplicitSourceSelection = false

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

    public var hasMoreDrilldown: Bool {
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
        userDefaultsSuiteName: String? = nil
    ) {
        self.searchService = searchService
        self.sourceManager = sourceManager
        self.userDefaultsSuiteName = userDefaultsSuiteName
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
    }

    public func isSourceSelected(_ sourceKey: String) -> Bool {
        selectedSourceKeys.contains(sourceKey)
    }

    public func toggleSourceSelection(_ sourceKey: String) {
        hasExplicitSourceSelection = true
        if selectedSourceKeys.contains(sourceKey) {
            // Keep at least one source selected if possible.
            if selectedSourceKeys.count > 1 {
                selectedSourceKeys.remove(sourceKey)
            }
        } else {
            selectedSourceKeys.insert(sourceKey)
        }
        saveSelectedSourceKeys()
    }

    public func selectAllSources() {
        hasExplicitSourceSelection = true
        selectedSourceKeys = Set(searchableSources.map(\.key))
        saveSelectedSourceKeys()
    }

    // MARK: - Aggregated Search

    public func search(keyword overrideKeyword: String? = nil) async {
        let query = (overrideKeyword ?? keyword).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }

        keyword = query
        lastSearchedKeyword = query
        addSearchHistory(query)

        activeSearchTask?.cancel()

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

        let service = searchService
        let task = Task { [weak self] in
            let _ = await service.searchAll(keyword: query, sources: targetSources) { groupUpdate in
                await MainActor.run {
                    guard let self, !Task.isCancelled else { return }
                    if let idx = self.groups.firstIndex(where: { $0.sourceKey == groupUpdate.sourceKey }) {
                        self.groups[idx] = groupUpdate
                    }
                }
            }
            await MainActor.run {
                guard let self, !Task.isCancelled else { return }
                self.isSearching = false
            }
        }
        activeSearchTask = task
        await task.value
    }

    public func cancelSearch() {
        activeSearchTask?.cancel()
        activeSearchTask = nil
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

        drilldownSource = source
        drilldownKeyword = query
        drilldownOptionGroups = source.search?.options ?? []
        drilldownSelectedOptions = drilldownOptionGroups.enumerated().map { idx, group in
            if let presetOptions, presetOptions.indices.contains(idx), !presetOptions[idx].isEmpty {
                return presetOptions[idx]
            }
            return group.defaultValue
        }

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

        drilldownComics = []
        drilldownPageNumber = 1
        drilldownMaxPage = nil
        drilldownNextToken = nil
        drilldownErrorMessage = nil
        isLoadingDrilldown = true
        defer { isLoadingDrilldown = false }

        do {
            let result = try await searchService.searchSource(
                source: source,
                keyword: query,
                options: drilldownSelectedOptions,
                page: 1,
                nextToken: nil
            )
            drilldownComics = result.comics
            drilldownMaxPage = result.maxPage
            drilldownNextToken = result.nextToken
            drilldownPageNumber = 1
        } catch {
            drilldownErrorMessage = error.localizedDescription
        }
    }

    public func loadMoreDrilldown() async {
        guard !isLoadingDrilldown, !isLoadingMoreDrilldown, hasMoreDrilldown,
              let source = drilldownSource else {
            return
        }
        isLoadingMoreDrilldown = true
        defer { isLoadingMoreDrilldown = false }

        do {
            let nextPage = drilldownPageNumber + 1
            let result = try await searchService.searchSource(
                source: source,
                keyword: drilldownKeyword,
                options: drilldownSelectedOptions,
                page: nextPage,
                nextToken: drilldownNextToken
            )
            drilldownComics.append(contentsOf: result.comics)
            drilldownMaxPage = result.maxPage ?? drilldownMaxPage
            drilldownNextToken = result.nextToken
            drilldownPageNumber = nextPage
        } catch {
            drilldownErrorMessage = error.localizedDescription
        }
    }

    public func closeDrilldown() {
        drilldownSource = nil
        drilldownKeyword = ""
        drilldownOptionGroups = []
        drilldownSelectedOptions = []
        drilldownComics = []
        drilldownPageNumber = 1
        drilldownMaxPage = nil
        drilldownNextToken = nil
        drilldownErrorMessage = nil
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

    // MARK: - Private UserDefaults Helpers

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
        if let savedKeys = defaults.stringArray(forKey: Self.selectedSearchSourcesDefaultsKey) {
            hasExplicitSourceSelection = true
            selectedSourceKeys = Set(savedKeys)
        }
    }

    private func saveSelectedSourceKeys() {
        defaults.set(Array(selectedSourceKeys).sorted(), forKey: Self.selectedSearchSourcesDefaultsKey)
    }
}
