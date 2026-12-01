import Foundation
import Observation

/// ViewModel managing the Discover & Category Browse tab on tvOS:
/// comic source switching, explore shelves/lists, category tags, category comics filtering, and rankings.
@MainActor
@Observable
public final class DiscoverViewModel {
    private let sourceManager: ComicSourceManager

    // MARK: - Sources & Selection

    public var availableSources: [ComicSourceDescriptor] = []
    public var selectedSourceKey: String?

    public var selectedSource: ComicSourceDescriptor? {
        guard let selectedSourceKey else { return nil }
        return availableSources.first { $0.key == selectedSourceKey }
    }

    // MARK: - Explore State

    public var explorePages: [ExplorePageDescriptor] = []
    public var selectedExploreIndex: Int = 0
    public var exploreParts: [ExplorePart] = []
    public var exploreComics: [Comic] = []
    public var exploreMixedItems: [ExploreMixedItem] = []

    public var isLoadingExplore: Bool = false
    public var isLoadingMoreExplore: Bool = false
    public var exploreErrorMessage: String?

    private var explorePageNumber: Int = 1
    private var exploreMaxPage: Int?
    private var exploreNextToken: String?

    public var selectedExplorePage: ExplorePageDescriptor? {
        guard explorePages.indices.contains(selectedExploreIndex) else { return nil }
        return explorePages[selectedExploreIndex]
    }

    public var hasMoreExplorePages: Bool {
        guard let page = selectedExplorePage else { return false }
        switch page.type {
        case .multiPageComicList:
            if page.usesNextToken {
                return exploreNextToken?.isEmpty == false
            }
            if let exploreMaxPage {
                return explorePageNumber < exploreMaxPage
            }
            return false
        case .mixed:
            if let exploreMaxPage {
                return explorePageNumber < exploreMaxPage
            }
            return false
        case .singlePageWithMultiPart, .override:
            return false
        }
    }

    // MARK: - Category Directory & Comics Browse

    public var categoryData: CategoryPageData?
    public var dynamicCategoryItemsByPartIndex: [Int: [CategoryItem]] = [:]

    public var selectedCategory: String?
    public var selectedCategoryParam: String?
    public var categoryOptionGroups: [CategoryOptionGroup] = []
    public var selectedCategoryOptions: [String] = []
    public var categoryComics: [Comic] = []

    public var isLoadingCategory: Bool = false
    public var isLoadingMoreCategory: Bool = false
    public var categoryErrorMessage: String?

    private var categoryPageNumber: Int = 1
    private var categoryMaxPage: Int?

    public var hasMoreCategoryPages: Bool {
        guard let categoryMaxPage else { return false }
        return categoryPageNumber < categoryMaxPage
    }

    // MARK: - Rankings

    public var rankingDescriptor: RankingDescriptor?
    public var selectedRankingOption: String?
    public var rankingComics: [Comic] = []

    public var isLoadingRanking: Bool = false
    public var isLoadingMoreRanking: Bool = false
    public var rankingErrorMessage: String?

    private var rankingPageNumber: Int = 1
    private var rankingMaxPage: Int?
    private var rankingNextToken: String?

    public var hasMoreRankingPages: Bool {
        guard let rankingDescriptor else { return false }
        if rankingDescriptor.usesNextToken {
            return rankingNextToken?.isEmpty == false
        }
        if let rankingMaxPage {
            return rankingPageNumber < rankingMaxPage
        }
        return false
    }

    // MARK: - Initialization

    public init(sourceManager: ComicSourceManager) {
        self.sourceManager = sourceManager
    }

    // MARK: - Source Switching

    public func updateSources(_ enabledSources: [ComicSourceDescriptor]) async {
        availableSources = enabledSources.filter { $0.supportsExplore || $0.supportsCategory }

        if let currentKey = selectedSourceKey,
           let matched = availableSources.first(where: { $0.key == currentKey }) {
            syncDescriptorState(for: matched)
            return
        }

        if let first = availableSources.first {
            await selectSource(first.key)
        } else {
            selectedSourceKey = nil
            clearAllContent()
        }
    }

    public func selectSource(_ sourceKey: String) async {
        guard let source = availableSources.first(where: { $0.key == sourceKey }) else { return }
        selectedSourceKey = source.key
        clearAllContent()
        syncDescriptorState(for: source)

        if !explorePages.isEmpty {
            await selectExplorePage(index: 0)
        }
        if categoryData != nil {
            await loadDynamicCategoriesIfNeeded()
        }
        if let ranking = source.ranking, let defaultOpt = ranking.options.first?.value {
            selectedRankingOption = defaultOpt
        }
    }

    // MARK: - Explore Loading

    public func selectExplorePage(index: Int) async {
        guard explorePages.indices.contains(index) else { return }
        selectedExploreIndex = index
        await loadCurrentExplorePage(refresh: true)
    }

    public func loadCurrentExplorePage(refresh: Bool = false) async {
        guard let source = selectedSource, let page = selectedExplorePage else { return }
        if refresh {
            exploreParts = []
            exploreComics = []
            exploreMixedItems = []
            explorePageNumber = 1
            exploreMaxPage = nil
            exploreNextToken = nil
            exploreErrorMessage = nil
        }

        guard page.type != .override else {
            exploreErrorMessage = "此探索页使用了自定义覆写模式，tvOS 暂不支持。"
            return
        }

        isLoadingExplore = true
        exploreErrorMessage = nil
        defer { isLoadingExplore = false }

        do {
            let content = try await sourceManager.parser.loadExplorePage(
                sourceKey: source.key,
                pageIndex: page.index,
                page: 1,
                nextToken: nil
            )
            applyExploreContent(content, appending: false)
        } catch {
            exploreErrorMessage = error.localizedDescription
        }
    }

    public func loadMoreExplore() async {
        guard !isLoadingExplore, !isLoadingMoreExplore, hasMoreExplorePages,
              let source = selectedSource, let page = selectedExplorePage else {
            return
        }

        isLoadingMoreExplore = true
        defer { isLoadingMoreExplore = false }

        do {
            let nextPageNumber = explorePageNumber + 1
            let content = try await sourceManager.parser.loadExplorePage(
                sourceKey: source.key,
                pageIndex: page.index,
                page: nextPageNumber,
                nextToken: exploreNextToken
            )
            explorePageNumber = nextPageNumber
            applyExploreContent(content, appending: true)
        } catch {
            exploreErrorMessage = error.localizedDescription
        }
    }

    // MARK: - Category Directory & Comics

    public func loadDynamicCategoriesIfNeeded() async {
        guard let source = selectedSource, let categoryData else { return }
        for (index, part) in categoryData.parts.enumerated() where part.type == .dynamic {
            if dynamicCategoryItemsByPartIndex[index] != nil { continue }
            if let items = try? await sourceManager.parser.loadDynamicCategoryItems(
                sourceKey: source.key,
                partIndex: index
            ) {
                dynamicCategoryItemsByPartIndex[index] = items
            }
        }
    }

    /// Returns items to render for a category section, resolving dynamic parts if loaded.
    public func items(forPartAt index: Int) -> [CategoryItem] {
        guard let categoryData, categoryData.parts.indices.contains(index) else { return [] }
        let part = categoryData.parts[index]
        if part.type == .dynamic {
            return dynamicCategoryItemsByPartIndex[index] ?? part.items
        }
        return part.displayedItems()
    }

    public func openCategory(
        category: String,
        param: String? = nil,
        presetOptions: [String]? = nil
    ) async {
        guard let source = selectedSource else { return }
        guard source.hasCategoryComics else {
            categoryErrorMessage = "当前漫画源不支持分类筛选浏览。"
            return
        }

        selectedCategory = category
        selectedCategoryParam = param
        categoryComics = []
        categoryPageNumber = 1
        categoryMaxPage = nil
        categoryErrorMessage = nil
        isLoadingCategory = true
        defer { isLoadingCategory = false }

        do {
            let rawGroups: [CategoryOptionGroup]
            if source.hasDynamicCategoryOptions {
                rawGroups = try await sourceManager.parser.loadCategoryOptions(
                    sourceKey: source.key,
                    category: category,
                    param: param
                )
            } else {
                rawGroups = source.categoryOptions
            }

            let visibleGroups = rawGroups.filter { $0.isVisible(forCategory: category) }
            categoryOptionGroups = visibleGroups
            selectedCategoryOptions = Self.alignedOptionValues(
                groups: visibleGroups,
                preset: presetOptions
            )

            let result = try await sourceManager.parser.loadCategoryComics(
                sourceKey: source.key,
                category: category,
                param: param,
                options: selectedCategoryOptions,
                page: 1
            )
            categoryComics = result.comics
            categoryMaxPage = result.maxPage
            categoryPageNumber = 1
        } catch {
            categoryErrorMessage = error.localizedDescription
        }
    }

    public func selectCategoryOption(groupIndex: Int, value: String) async {
        guard categoryOptionGroups.indices.contains(groupIndex),
              selectedCategoryOptions.indices.contains(groupIndex) else {
            return
        }
        guard selectedCategoryOptions[groupIndex] != value else { return }
        selectedCategoryOptions[groupIndex] = value
        await reloadSelectedCategoryComics()
    }

    public func reloadSelectedCategoryComics() async {
        guard let source = selectedSource, let category = selectedCategory else { return }
        categoryComics = []
        categoryPageNumber = 1
        categoryMaxPage = nil
        categoryErrorMessage = nil
        isLoadingCategory = true
        defer { isLoadingCategory = false }

        do {
            let result = try await sourceManager.parser.loadCategoryComics(
                sourceKey: source.key,
                category: category,
                param: selectedCategoryParam,
                options: selectedCategoryOptions,
                page: 1
            )
            categoryComics = result.comics
            categoryMaxPage = result.maxPage
            categoryPageNumber = 1
        } catch {
            categoryErrorMessage = error.localizedDescription
        }
    }

    public func loadMoreCategoryComics() async {
        guard !isLoadingCategory, !isLoadingMoreCategory, hasMoreCategoryPages,
              let source = selectedSource, let category = selectedCategory else {
            return
        }
        isLoadingMoreCategory = true
        defer { isLoadingMoreCategory = false }

        do {
            let nextPage = categoryPageNumber + 1
            let result = try await sourceManager.parser.loadCategoryComics(
                sourceKey: source.key,
                category: category,
                param: selectedCategoryParam,
                options: selectedCategoryOptions,
                page: nextPage
            )
            categoryComics.append(contentsOf: result.comics)
            categoryPageNumber = nextPage
            if let maxPage = result.maxPage {
                categoryMaxPage = maxPage
            }
        } catch {
            categoryErrorMessage = error.localizedDescription
        }
    }

    public func clearCategorySelection() {
        selectedCategory = nil
        selectedCategoryParam = nil
        categoryOptionGroups = []
        selectedCategoryOptions = []
        categoryComics = []
        categoryPageNumber = 1
        categoryMaxPage = nil
        categoryErrorMessage = nil
    }

    // MARK: - Rankings

    public func loadRankings(option: String? = nil, refresh: Bool = false) async {
        guard let source = selectedSource, let ranking = source.ranking else {
            rankingErrorMessage = "当前漫画源不支持排行榜。"
            return
        }

        let targetOption = option ?? selectedRankingOption ?? ranking.options.first?.value
        guard let targetOption else { return }

        if refresh || targetOption != selectedRankingOption || rankingComics.isEmpty {
            selectedRankingOption = targetOption
            rankingComics = []
            rankingPageNumber = 1
            rankingMaxPage = nil
            rankingNextToken = nil
            rankingErrorMessage = nil
        }

        isLoadingRanking = true
        rankingErrorMessage = nil
        defer { isLoadingRanking = false }

        do {
            let result: ComicPageResult
            if ranking.usesNextToken {
                result = try await sourceManager.parser.loadRankingComicsNext(
                    sourceKey: source.key,
                    option: targetOption,
                    nextToken: nil
                )
            } else {
                result = try await sourceManager.parser.loadRankingComics(
                    sourceKey: source.key,
                    option: targetOption,
                    page: 1
                )
            }
            rankingComics = result.comics
            rankingMaxPage = result.maxPage
            rankingNextToken = result.nextToken
            rankingPageNumber = 1
        } catch {
            rankingErrorMessage = error.localizedDescription
        }
    }

    public func loadMoreRankings() async {
        guard !isLoadingRanking, !isLoadingMoreRanking, hasMoreRankingPages,
              let source = selectedSource, let ranking = source.ranking,
              let option = selectedRankingOption else {
            return
        }
        isLoadingMoreRanking = true
        defer { isLoadingMoreRanking = false }

        do {
            let nextPage = rankingPageNumber + 1
            let result: ComicPageResult
            if ranking.usesNextToken {
                result = try await sourceManager.parser.loadRankingComicsNext(
                    sourceKey: source.key,
                    option: option,
                    nextToken: rankingNextToken
                )
            } else {
                result = try await sourceManager.parser.loadRankingComics(
                    sourceKey: source.key,
                    option: option,
                    page: nextPage
                )
            }
            rankingComics.append(contentsOf: result.comics)
            rankingMaxPage = result.maxPage ?? rankingMaxPage
            rankingNextToken = result.nextToken
            rankingPageNumber = nextPage
        } catch {
            rankingErrorMessage = error.localizedDescription
        }
    }

    // MARK: - Private Helpers

    private func syncDescriptorState(for source: ComicSourceDescriptor) {
        explorePages = source.explorePages
        categoryData = source.category
        rankingDescriptor = source.ranking
        if selectedRankingOption == nil {
            selectedRankingOption = source.ranking?.options.first?.value
        }
    }

    private func clearAllContent() {
        explorePages = []
        selectedExploreIndex = 0
        exploreParts = []
        exploreComics = []
        exploreMixedItems = []
        explorePageNumber = 1
        exploreMaxPage = nil
        exploreNextToken = nil
        exploreErrorMessage = nil

        categoryData = nil
        dynamicCategoryItemsByPartIndex = [:]
        clearCategorySelection()

        rankingDescriptor = nil
        selectedRankingOption = nil
        rankingComics = []
        rankingPageNumber = 1
        rankingMaxPage = nil
        rankingNextToken = nil
        rankingErrorMessage = nil
    }

    private func applyExploreContent(_ content: ExplorePageContent, appending: Bool) {
        switch content {
        case .multiPart(let parts):
            exploreParts = appending ? (exploreParts + parts) : parts
            exploreMaxPage = nil
            exploreNextToken = nil

        case .comicList(let result):
            if appending {
                exploreComics.append(contentsOf: result.comics)
            } else {
                exploreComics = result.comics
            }
            exploreMaxPage = result.maxPage
            exploreNextToken = result.nextToken

        case .mixed(let items, let maxPage):
            if appending {
                exploreMixedItems.append(contentsOf: items)
            } else {
                exploreMixedItems = items
            }
            exploreMaxPage = maxPage
            exploreNextToken = nil
        }
    }

    private static func alignedOptionValues(
        groups: [CategoryOptionGroup],
        preset: [String]?
    ) -> [String] {
        groups.enumerated().map { idx, group in
            if let preset, preset.indices.contains(idx), !preset[idx].isEmpty {
                return preset[idx]
            }
            return group.defaultValue
        }
    }
}
