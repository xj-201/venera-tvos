import Foundation

/// Runs concurrent `TaskGroup` first-page searches across selected comic sources
/// and single-source paginated searches for drilldown.
///
/// Supports category-backed tag lookups (`categoryComics.load`) for sources whose `search.load`
/// only indexes titles/authors or full-text synopses (e.g. `komiic`, `manhuagui`, `copy_manga`),
/// with Simplified/Traditional Chinese variant matching.
public final class AggregatedSearchService: Sendable {
    public let sourceManager: ComicSourceManager

    private static let genericCatchAllCategoryLabels: Set<String> = [
        "全部", "全部漫画", "全部漫畫", "all", "最新", "热门", "熱門", "推荐", "推薦"
    ]

    public init(sourceManager: ComicSourceManager) {
        self.sourceManager = sourceManager
    }

    /// Searches page 1 across `sources` concurrently using `withTaskGroup`, calling
    /// `onGroupCompleted` incrementally as each source resolves while returning the final
    /// groups in the original `sources` order.
    @discardableResult
    public func searchAll(
        keyword: String,
        sources: [ComicSourceDescriptor],
        isTagSearch: Bool = false,
        onGroupCompleted: (@Sendable (AggregatedSearchGroup) async -> Void)? = nil
    ) async -> [AggregatedSearchGroup] {
        let trimmedKeyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        let searchableSources = sources.filter { $0.isEnabled && $0.supportsSearch }
        guard !trimmedKeyword.isEmpty, !searchableSources.isEmpty else {
            return []
        }

        let orderedKeys = searchableSources.map(\.key)
        var resultsByKey: [String: AggregatedSearchGroup] = [:]

        await withTaskGroup(of: AggregatedSearchGroup.self) { group in
            for source in searchableSources {
                // Do not start new children once cancellation has been requested.
                if Task.isCancelled { break }
                group.addTask { [self] in
                    let cancelledGroup = AggregatedSearchGroup(
                        sourceKey: source.key,
                        sourceName: source.name,
                        status: .failed(AppError.cancelled.localizedDescription)
                    )
                    if Task.isCancelled { return cancelledGroup }

                    // The Bridge runs each HTTP request in an unstructured Task, so
                    // cancelling this child does not by itself cancel the in-flight
                    // transport request. Forward the cancellation explicitly so the
                    // transport stops burning traffic instead of finishing and having
                    // its result discarded.
                    let transportID = ObjectIdentifier(
                        self.sourceManager.engine.dependencies.httpTransport as AnyObject
                    )
                    let resultGroup = await withTaskCancellationHandler {
                        await self.performFirstPageSearch(
                            source: source,
                            keyword: trimmedKeyword,
                            isTagSearch: isTagSearch
                        )
                    } onCancel: {
                        JSHTTPTaskRegistry.shared.cancelAll(transportID: transportID)
                    }

                    // Cancellation may arrive while the parser await was in flight.
                    if Task.isCancelled { return cancelledGroup }
                    if let onGroupCompleted {
                        await onGroupCompleted(resultGroup)
                    }
                    if Task.isCancelled { return cancelledGroup }
                    return resultGroup
                }
            }

            for await groupResult in group {
                // Propagate parent cancellation to every remaining child promptly.
                if Task.isCancelled { group.cancelAll() }
                resultsByKey[groupResult.sourceKey] = groupResult
            }
        }

        return orderedKeys.compactMap { resultsByKey[$0] }
    }

    /// Executes a single-source search (first page or subsequent pages via `page` or `nextToken`).
    public func searchSource(
        source: ComicSourceDescriptor,
        keyword: String,
        options: [String]? = nil,
        page: Int = 1,
        nextToken: String? = nil
    ) async throws -> ComicPageResult {
        guard let searchDescriptor = source.search else {
            throw AppError.unsupportedCapability(sourceKey: source.key, capability: "search")
        }

        let resolvedOptions = options ?? searchDescriptor.options.map(\.defaultValue)
        if searchDescriptor.usesNextToken {
            return try await sourceManager.parser.searchNext(
                sourceKey: source.key,
                keyword: keyword,
                options: resolvedOptions,
                nextToken: nextToken
            )
        } else {
            return try await sourceManager.parser.search(
                sourceKey: source.key,
                keyword: keyword,
                options: resolvedOptions,
                page: max(1, page)
            )
        }
    }

    /// Resolves visible `CategoryOptionGroup` filters for `categoryItem` on `source`.
    public func loadCategoryOptionGroups(
        for source: ComicSourceDescriptor,
        categoryItem: CategoryItem
    ) async throws -> [CategoryOptionGroup] {
        let categoryName = categoryItem.target.category ?? categoryItem.label
        let rawGroups: [CategoryOptionGroup]
        if source.hasDynamicCategoryOptions {
            rawGroups = try await sourceManager.parser.loadCategoryOptions(
                sourceKey: source.key,
                category: categoryName,
                param: categoryItem.target.param
            )
        } else {
            rawGroups = source.categoryOptions
        }
        return rawGroups.filter { $0.isVisible(forCategory: categoryName) }
    }

    /// Executes a `categoryComics.load` query for a matched `CategoryItem`.
    public func searchCategory(
        source: ComicSourceDescriptor,
        categoryItem: CategoryItem,
        options: [String]? = nil,
        page: Int = 1
    ) async throws -> ComicPageResult {
        guard source.hasCategoryComics else {
            throw AppError.unsupportedCapability(sourceKey: source.key, capability: "categoryComics")
        }

        let categoryName = categoryItem.target.category ?? categoryItem.label
        let resolvedOptions: [String]
        if let options {
            resolvedOptions = options
        } else {
            let visibleGroups = try await loadCategoryOptionGroups(for: source, categoryItem: categoryItem)
            resolvedOptions = visibleGroups.enumerated().map { idx, group in
                if categoryItem.target.options.indices.contains(idx),
                   !categoryItem.target.options[idx].isEmpty {
                    return categoryItem.target.options[idx]
                }
                return group.defaultValue
            }
        }

        return try await sourceManager.parser.loadCategoryComics(
            sourceKey: source.key,
            category: categoryName,
            param: categoryItem.target.param,
            options: resolvedOptions,
            page: max(1, page)
        )
    }

    // MARK: - Tag / Category / Chinese Variant Matching

    /// Finds a non-generic `CategoryItem` on `source` matching `query` (including Simplified/Traditional variants).
    /// Prefers `.category` action targets over `.search` action targets.
    public static func matchingCategoryItem(
        in source: ComicSourceDescriptor,
        for query: String
    ) -> CategoryItem? {
        guard let parts = source.category?.parts else { return nil }
        let queryKeys = normalizedLookupKeys(for: query)
        guard !queryKeys.isEmpty else { return nil }

        var searchFallbackMatch: CategoryItem?
        for part in parts {
            for item in part.items {
                let labelTrimmed = item.label.trimmingCharacters(in: .whitespacesAndNewlines)
                let labelLower = labelTrimmed.lowercased()
                if genericCatchAllCategoryLabels.contains(labelLower) {
                    continue
                }
                if item.target.action == .category, item.target.param == "0" {
                    continue
                }

                let itemKeys = normalizedLookupKeys(for: labelTrimmed)
                    .union(item.target.category.map { normalizedLookupKeys(for: $0) } ?? [])
                guard !queryKeys.isDisjoint(with: itemKeys) else { continue }

                if item.target.action == .category && source.hasCategoryComics {
                    return item
                }
                if searchFallbackMatch == nil && item.target.action == .search {
                    searchFallbackMatch = item
                }
            }
        }
        return searchFallbackMatch
    }

    /// Returns `true` when `comic` carries `tag` in `tags` or `subtitle`,
    /// normalizing Simplified and Traditional Chinese characters.
    public static func comic(_ comic: Comic, matchesTag tag: String) -> Bool {
        let needles = chineseVariants(of: tag)
        guard !needles.isEmpty else { return false }

        if comic.tags.contains(where: { textMatchesAnyVariant($0, needles: needles) }) {
            return true
        }
        if let subtitle = comic.subtitle, textMatchesAnyVariant(subtitle, needles: needles) {
            return true
        }
        return false
    }

    /// Returns `true` when `comic` carries `query` in `tags`, `title`, or `subtitle`,
    /// normalizing Simplified and Traditional Chinese characters.
    public static func comic(_ comic: Comic, matchesKeywordOrTag query: String) -> Bool {
        if Self.comic(comic, matchesTag: query) {
            return true
        }
        let needles = chineseVariants(of: query)
        guard !needles.isEmpty else { return false }
        return textMatchesAnyVariant(comic.title, needles: needles)
    }

    /// Generates deduplicated lowercase variants (original, Simplified, Traditional) for `text`.
    public static func chineseVariants(of text: String) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        var candidates: [String] = []
        func appendIfUnique(_ value: String) {
            let lower = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !lower.isEmpty && !candidates.contains(lower) {
                candidates.append(lower)
            }
        }

        appendIfUnique(trimmed)
        #if canImport(Darwin)
        if let simplified = trimmed.applyingTransform(StringTransform(rawValue: "Hant-Hans"), reverse: false) {
            appendIfUnique(simplified)
        }
        if let traditional = trimmed.applyingTransform(StringTransform(rawValue: "Hans-Hant"), reverse: false) {
            appendIfUnique(traditional)
        }
        #endif
        appendIfUnique(convertViaFallbackMap(trimmed, toTraditional: false))
        appendIfUnique(convertViaFallbackMap(trimmed, toTraditional: true))
        return candidates
    }

    // MARK: - Private Search Execution

    private func performFirstPageSearch(
        source: ComicSourceDescriptor,
        keyword: String,
        isTagSearch: Bool
    ) async -> AggregatedSearchGroup {
        if Task.isCancelled {
            return AggregatedSearchGroup(
                sourceKey: source.key,
                sourceName: source.name,
                status: .failed(AppError.cancelled.localizedDescription)
            )
        }

        do {
            let matchedCategory = Self.matchingCategoryItem(in: source, for: keyword)
            let pageResult: ComicPageResult

            if isTagSearch {
                pageResult = try await executeTagSearchFirstPage(
                    source: source,
                    keyword: keyword,
                    matchedCategory: matchedCategory
                )
            } else {
                pageResult = try await executeDirectSearchFirstPage(
                    source: source,
                    keyword: keyword,
                    matchedCategory: matchedCategory
                )
            }

            return AggregatedSearchGroup(
                sourceKey: source.key,
                sourceName: source.name,
                status: .loaded(pageResult)
            )
        } catch is CancellationError {
            return AggregatedSearchGroup(
                sourceKey: source.key,
                sourceName: source.name,
                status: .failed(AppError.cancelled.localizedDescription)
            )
        } catch {
            return AggregatedSearchGroup(
                sourceKey: source.key,
                sourceName: source.name,
                status: .failed(Self.normalizeErrorMessage(error))
            )
        }
    }

    private func executeTagSearchFirstPage(
        source: ComicSourceDescriptor,
        keyword: String,
        matchedCategory: CategoryItem?
    ) async throws -> ComicPageResult {
        if let matchedCategory {
            if matchedCategory.target.action == .category && source.hasCategoryComics {
                return try await searchCategory(source: source, categoryItem: matchedCategory, page: 1)
            }
            if matchedCategory.target.action == .search {
                let effectiveKeyword = matchedCategory.target.keyword?.trimmingCharacters(in: .whitespacesAndNewlines)
                let queryToRun = (effectiveKeyword?.isEmpty == false) ? effectiveKeyword! : matchedCategory.label
                return try await searchSource(
                    source: source,
                    keyword: queryToRun,
                    options: matchedCategory.target.options.isEmpty ? nil : matchedCategory.target.options,
                    page: 1,
                    nextToken: nil
                )
            }
        }

        return try await searchSource(
            source: source,
            keyword: keyword,
            options: nil,
            page: 1,
            nextToken: nil
        )
    }

    private func executeDirectSearchFirstPage(
        source: ComicSourceDescriptor,
        keyword: String,
        matchedCategory: CategoryItem?
    ) async throws -> ComicPageResult {
        // Standard keyword search when the query does not correspond to a source category tag.
        guard let matchedCategory else {
            return try await searchSource(
                source: source,
                keyword: keyword,
                options: nil,
                page: 1,
                nextToken: nil
            )
        }

        // For `.search`-action category tags whose canonical spelling differs (e.g. Simplified -> Traditional),
        // retry with the source's canonical spelling if the raw query yields zero hits.
        if matchedCategory.target.action == .search {
            let initialPage = try await searchSource(
                source: source,
                keyword: keyword,
                options: nil,
                page: 1,
                nextToken: nil
            )
            if initialPage.comics.isEmpty,
               let canonical = matchedCategory.target.keyword?.trimmingCharacters(in: .whitespacesAndNewlines),
               !canonical.isEmpty,
               canonical.caseInsensitiveCompare(keyword) != .orderedSame {
                return try await searchSource(
                    source: source,
                    keyword: canonical,
                    options: matchedCategory.target.options.isEmpty ? nil : matchedCategory.target.options,
                    page: 1,
                    nextToken: nil
                )
            }
            return initialPage
        }

        // When a direct keyword matches a `.category` tag (e.g. "搞笑", "冒险"),
        // keep genuine title/tag/author matches from `search.load` (filtering synopsis-only false positives)
        // and append deduplicated comics from `categoryComics.load`.
        guard matchedCategory.target.action == .category && source.hasCategoryComics else {
            return try await searchSource(source: source, keyword: keyword, page: 1)
        }

        var searchPage: ComicPageResult?
        var searchError: (any Error)?
        do {
            searchPage = try await searchSource(source: source, keyword: keyword, page: 1)
        } catch {
            if error is CancellationError { throw error }
            searchError = error
        }

        var categoryPage: ComicPageResult?
        var categoryError: (any Error)?
        do {
            categoryPage = try await searchCategory(source: source, categoryItem: matchedCategory, page: 1)
        } catch {
            if error is CancellationError { throw error }
            categoryError = error
        }

        if searchPage == nil && categoryPage == nil {
            throw categoryError ?? searchError ?? AppError.unknown("Search failed")
        }

        var merged: [Comic] = []
        var seenIDs: Set<String> = []

        if let searchPage {
            for comic in searchPage.comics {
                if seenIDs.insert(comic.id).inserted {
                    merged.append(comic)
                }
            }
        }

        if let categoryPage {
            for comic in categoryPage.comics {
                if seenIDs.insert(comic.id).inserted {
                    merged.append(comic)
                }
            }
        }

        return ComicPageResult(
            comics: merged,
            maxPage: categoryPage?.maxPage ?? searchPage?.maxPage,
            nextToken: searchPage?.nextToken ?? categoryPage?.nextToken,
            currentPage: 1
        )
    }

    // MARK: - Private Text Normalization Helpers

    private static func normalizedLookupKeys(for raw: String) -> Set<String> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        var keys = Set(chineseVariants(of: trimmed))
        if let colonIdx = trimmed.firstIndex(of: ":") {
            let suffix = String(trimmed[trimmed.index(after: colonIdx)...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !suffix.isEmpty {
                keys.formUnion(chineseVariants(of: suffix))
            }
        }
        return keys
    }

    private static func textMatchesAnyVariant(_ candidate: String, needles: [String]) -> Bool {
        let candidateVariants = chineseVariants(of: candidate)
        guard !candidateVariants.isEmpty else { return false }
        for variant in candidateVariants {
            for needle in needles {
                if variant == needle || variant.contains(needle) {
                    return true
                }
            }
        }
        return false
    }

    private static let simplifiedToTraditionalCharMap: [Character: Character] = [
        "爱": "愛", "险": "險", "园": "園", "悬": "懸", "宫": "宮", "斗": "鬥",
        "励": "勵", "愈": "癒", "竞": "競", "侦": "偵", "伪": "偽", "历": "曆",
        "战": "戰", "机": "機", "乐": "樂", "体": "體", "纯": "純", "闪": "閃",
        "萝": "蘿", "丝": "絲", "恶": "惡", "兽": "獸", "后": "後", "发": "發",
        "复": "複", "杂": "雜", "志": "誌", "画": "畫", "书": "書", "馆": "館",
        "门": "門", "开": "開", "关": "關", "风": "風", "飞": "飛", "龙": "龍",
        "灵": "靈", "异": "異", "转": "轉", "国": "國", "学": "學", "师": "師",
        "医": "醫", "军": "軍", "杀": "殺", "猎": "獵", "选": "選", "择": "擇",
        "时": "時", "间": "間", "实": "實", "验": "驗", "现": "現", "装": "裝",
        "统": "統", "无": "無", "双": "雙", "职": "職", "场": "場", "热": "熱",
        "轻": "輕", "说": "說", "编": "編", "游": "遊", "戏": "戲", "长": "長",
        "条": "條", "单": "單", "连": "連", "载": "載", "结": "結", "话": "話",
        "剧": "劇", "宠": "寵", "娇": "嬌", "总": "總", "恋": "戀", "马": "馬",
        "岁": "歲", "节": "節", "韩": "韓", "欧": "歐", "都": "都", "丧": "喪",
        "尸": "屍", "网": "網", "电": "電", "经": "經", "营": "營", "驱": "驅",
        "苏": "蘇", "鲁": "魯", "郁": "鬱", "脑": "腦", "调": "調", "妇": "婦",
        "护": "護", "仆": "僕", "骑": "騎", "废": "廢", "袭": "襲", "敌": "敵",
        "圣": "聖", "袜": "襪", "贫": "貧", "猫": "貓", "组": "組", "系": "系",
        "满": "滿", "汉": "漢", "语": "語", "颜": "顏", "色": "色", "触": "觸"
    ]

    private static let traditionalToSimplifiedCharMap: [Character: Character] = {
        var reversed: [Character: Character] = [:]
        for (simp, trad) in simplifiedToTraditionalCharMap where reversed[trad] == nil {
            reversed[trad] = simp
        }
        return reversed
    }()

    private static func convertViaFallbackMap(_ text: String, toTraditional: Bool) -> String {
        let table = toTraditional ? simplifiedToTraditionalCharMap : traditionalToSimplifiedCharMap
        var output = String()
        output.reserveCapacity(text.count)
        for ch in text {
            output.append(table[ch] ?? ch)
        }
        return output
    }

    private static func normalizeErrorMessage(_ error: any Error) -> String {
        let message = error.localizedDescription
        if message.localizedCaseInsensitiveContains("CloudflareException") {
            return "Cloudflare verification required"
        }
        return message
    }
}
