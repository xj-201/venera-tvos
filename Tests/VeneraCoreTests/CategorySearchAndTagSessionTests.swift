import XCTest
@testable import VeneraCore

private actor SearchContractTestHTTPTransport: JSHTTPTransport {
    func sendRequest(_ request: JSHTTPRequest) async throws -> JSHTTPResponse {
        JSHTTPResponse(statusCode: 200, headers: [:], bodyText: "{}")
    }
}

final class CategorySearchAndTagSessionTests: XCTestCase {
    private static func repoInitJSURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources/init.js")
    }

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("venera-search-contract-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @MainActor
    private func makeAppViewModel(
        in dir: URL,
        suiteName: String,
        scripts: [(fileName: String, content: String)]
    ) async throws -> AppViewModel {
        let cookieStore = CookieStore(storageURL: dir.appendingPathComponent("cookies.json"))
        let networkClient = NetworkClient(cookieStore: cookieStore)
        let manager = ComicSourceManager(
            sourcesDirectory: dir,
            initScriptURL: Self.repoInitJSURL(),
            httpTransport: SearchContractTestHTTPTransport()
        )
        for item in scripts {
            _ = try await manager.importSource(script: item.content, fileName: item.fileName)
        }
        let imageCache = ImageCacheService(
            networkClient: networkClient,
            sourceManager: manager,
            cacheDirectory: dir.appendingPathComponent("cache", isDirectory: true)
        )
        let historyStore = HistoryStore(storageURL: dir.appendingPathComponent("history.json"))
        let appVM = AppViewModel(
            cookieStore: cookieStore,
            networkClient: networkClient,
            sourceManager: manager,
            imageCache: imageCache,
            historyStore: historyStore,
            userDefaultsSuiteName: suiteName
        )
        await appVM.refreshSources()
        return appVM
    }

    @MainActor
    func testKomiicStyleCategoryBackedDirectTagSearchAndDrilldown() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let suiteName = "venera.komiic.search.test.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let komiicJS = """
        class MockKomiicSource extends ComicSource {
            name = "Komiic"
            key = "komiic"
            version = "1.0.0"
            minAppVersion = "1.0.0"

            category = {
                title: "Komiic",
                parts: [
                    {
                        name: "分類",
                        type: "fixed",
                        categories: ["全部", "搞笑", "冒險"],
                        itemType: "category",
                        categoryParams: ["0", "5", "3"]
                    }
                ]
            }

            categoryComics = {
                optionList: [
                    { label: "排序", options: ["DATE_UPDATED-更新", "VIEWS-人氣"] }
                ],
                load: async (category, param, options, page) => {
                    if (param === "5") {
                        if (page === 1) {
                            return {
                                comics: [
                                    new Comic({ id: "k_cat_1", title: "月光下的異世界之旅", cover: "https://example.com/1.jpg", tags: ["搞笑", "奇幻"] }),
                                    new Comic({ id: "k_title_1", title: "漫畫家日記", cover: "https://example.com/title.jpg", tags: ["搞笑"] }),
                                    new Comic({ id: "k_cat_2", title: "轉生貴族的異世界冒險錄", cover: "https://example.com/2.jpg", tags: ["搞笑"] })
                                ],
                                maxPage: 2
                            }
                        }
                        return {
                            comics: [
                                new Comic({ id: "k_cat_p2", title: "謎樣的愛子", cover: "https://example.com/3.jpg", tags: ["搞笑"] })
                            ],
                            maxPage: 2
                        }
                    }
                    if (param === "3") {
                        return {
                            comics: [
                                new Comic({ id: "k_adv_1", title: "葬送的芙莉蓮", cover: "https://example.com/adv.jpg", tags: ["冒險"] })
                            ],
                            maxPage: 1
                        }
                    }
                    return { comics: [], maxPage: 1 }
                }
            }

            search = {
                load: async (keyword, options, page) => {
                    if (keyword === "搞笑") {
                        return {
                            comics: [
                                new Comic({ id: "k_title_1", title: "漫畫家日記", cover: "https://example.com/title.jpg", tags: ["搞笑"] })
                            ],
                            maxPage: 1
                        }
                    }
                    if (keyword === "海贼王") {
                        return {
                            comics: [
                                new Comic({ id: "k_op", title: "航海王", cover: "https://example.com/op.jpg", tags: ["熱血"] })
                            ],
                            maxPage: 1
                        }
                    }
                    return { comics: [], maxPage: 1 }
                }
            }
        }
        """

        let appVM = try await makeAppViewModel(
            in: dir,
            suiteName: suiteName,
            scripts: [("komiic.js", komiicJS)]
        )
        let komiicSource = try XCTUnwrap(appVM.activeSources.first(where: { $0.key == "komiic" }))

        // Generic catch-all "全部" (param "0") must not match.
        XCTAssertNil(AggregatedSearchService.matchingCategoryItem(in: komiicSource, for: "全部"))
        // Simplified "冒险" matches Traditional "冒險" category (param "3").
        let adventureMatch = AggregatedSearchService.matchingCategoryItem(in: komiicSource, for: "冒险")
        XCTAssertEqual(adventureMatch?.target.param, "3")

        // Direct search "搞笑" keeps matching title result and appends deduplicated categoryComics.load hits.
        await appVM.searchViewModel.search(keyword: "搞笑", tagPriority: nil)
        XCTAssertEqual(appVM.searchViewModel.groups.first?.comics.map(\.id), ["k_title_1", "k_cat_1", "k_cat_2"])

        // Tag search "搞笑" routes directly to categoryComics.load (param "5").
        await appVM.searchViewModel.search(keyword: "搞笑", tagPriority: "搞笑")
        XCTAssertEqual(appVM.searchViewModel.groups.first?.comics.map(\.id), ["k_cat_1", "k_title_1", "k_cat_2"])

        // Direct search with Simplified "冒险" resolves Traditional category "冒險" (param "3").
        await appVM.searchViewModel.search(keyword: "冒险", tagPriority: nil)
        XCTAssertEqual(appVM.searchViewModel.groups.first?.comics.map(\.id), ["k_adv_1"])

        // Drilldown on "搞笑" uses categoryComics.load options & pagination, then reverts to keyword search when edited.
        await appVM.searchViewModel.search(keyword: "搞笑", tagPriority: "搞笑")
        await appVM.searchViewModel.openDrilldown(for: "komiic", keyword: "搞笑")
        XCTAssertEqual(appVM.searchViewModel.drilldownComics.map(\.id), ["k_cat_1", "k_title_1", "k_cat_2"])
        XCTAssertTrue(appVM.searchViewModel.hasMoreDrilldown)
        XCTAssertEqual(appVM.searchViewModel.drilldownOptionGroups.first?.label, "排序")

        await appVM.searchViewModel.loadMoreDrilldown()
        XCTAssertEqual(appVM.searchViewModel.drilldownComics.map(\.id), ["k_cat_1", "k_title_1", "k_cat_2", "k_cat_p2"])
        XCTAssertFalse(appVM.searchViewModel.hasMoreDrilldown)

        appVM.searchViewModel.drilldownKeyword = "海贼王"
        await appVM.searchViewModel.reloadDrilldown()
        XCTAssertEqual(appVM.searchViewModel.drilldownComics.map(\.id), ["k_op"])
    }

    @MainActor
    func testManhuaguiStyleCategoryMergePreservesDirectSearchResultsAndRoutesTagSearch() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let suiteName = "venera.manhuagui.search.test.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let manhuaguiJS = """
        class MockManhuaguiSource extends ComicSource {
            name = "漫画柜"
            key = "manhuagui"
            version = "1.0.0"
            minAppVersion = "1.0.0"

            category = {
                title: "漫画柜",
                parts: [
                    {
                        name: "类型",
                        type: "fixed",
                        categories: ["搞笑", "校园"],
                        itemType: "category",
                        categoryParams: ["gaoxiao", "xiaoyuan"]
                    }
                ]
            }

            categoryComics = {
                load: async (category, param, options, page) => ({
                    comics: [
                        new Comic({ id: "m_cat_1", title: "男高中生的日常", cover: "https://example.com/c1.jpg", tags: ["搞笑", "校园"] }),
                        new Comic({ id: "m_true_tagged", title: "日常爆笑物语", cover: "https://example.com/t1.jpg", tags: ["搞笑", "校园"] })
                    ],
                    maxPage: 2
                })
            }

            search = {
                load: async (keyword, options, page) => ({
                    comics: [
                        // Empty-tags synopsis match (e.g. Manhuagui card with no tag pills on search page).
                        new Comic({ id: "m_false_empty", title: "青春波纹", subtitle: "高校舰队", cover: "https://example.com/fe.jpg", tags: [] }),
                        // Tagged card whose tags/title/subtitle do not contain "搞笑".
                        new Comic({ id: "m_false_tagged", title: "与高中时期的傲慢女王大人同居的生活", cover: "https://example.com/ft.jpg", tags: ["校园", "恋爱"] }),
                        // Genuine matches by tag or title.
                        new Comic({ id: "m_true_tagged", title: "日常爆笑物语", cover: "https://example.com/t1.jpg", tags: ["搞笑", "校园"] }),
                        new Comic({ id: "m_true_title", title: "搞笑漫画日和", cover: "https://example.com/t2.jpg", tags: ["校园"] })
                    ],
                    maxPage: 1
                })
            }
        }
        """

        let appVM = try await makeAppViewModel(
            in: dir,
            suiteName: suiteName,
            scripts: [("manhuagui.js", manhuaguiJS)]
        )

        // Item 7: Direct search "搞笑" preserves all `search.load` results and appends deduplicated `categoryComics.load` hits.
        await appVM.searchViewModel.search(keyword: "搞笑", tagPriority: nil)
        let directIDs = appVM.searchViewModel.groups.first?.comics.map(\.id) ?? []
        XCTAssertEqual(directIDs, ["m_false_empty", "m_false_tagged", "m_true_tagged", "m_true_title", "m_cat_1"])

        // Tag search "搞笑": routes directly to categoryComics.load.
        await appVM.searchViewModel.search(keyword: "搞笑", tagPriority: "搞笑")
        let tagIDs = appVM.searchViewModel.groups.first?.comics.map(\.id) ?? []
        XCTAssertEqual(tagIDs, ["m_cat_1", "m_true_tagged"])
    }

    @MainActor
    func testTaglessNonCategorySourceAndTraditionalCanonicalSearchPreserved() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let suiteName = "venera.tagless.canonical.test.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let wnacgJS = """
        class MockWnacgSource extends ComicSource {
            name = "Wnacg"
            key = "wnacg"
            version = "1.0.0"
            minAppVersion = "1.0.0"

            search = {
                load: async (keyword, options, page) => ({
                    comics: [
                        new Comic({ id: "w1", title: "No Tags Comic A", cover: "https://example.com/w1.jpg", tags: [] }),
                        new Comic({ id: "w2", title: "No Tags Comic B", cover: "https://example.com/w2.jpg", tags: [] })
                    ],
                    maxPage: 1
                })
            }
        }
        """

        let picacgJS = """
        class MockPicacgSource extends ComicSource {
            name = "Picacg"
            key = "picacg"
            version = "1.0.0"
            minAppVersion = "1.0.0"

            category = {
                title: "Picacg",
                parts: [
                    {
                        name: "分類",
                        type: "fixed",
                        categories: ["純愛"],
                        itemType: "search"
                    }
                ]
            }

            search = {
                load: async (keyword, options, page) => {
                    if (keyword === "純愛") {
                        return {
                            comics: [
                                new Comic({ id: "p1", title: "純愛物語", cover: "https://example.com/p1.jpg", tags: ["純愛"] })
                            ],
                            maxPage: 1
                        }
                    }
                    return { comics: [], maxPage: 1 }
                }
            }
        }
        """

        let appVM = try await makeAppViewModel(
            in: dir,
            suiteName: suiteName,
            scripts: [("wnacg.js", wnacgJS), ("picacg.js", picacgJS)]
        )

        // Wnacg has no matching category item -> empty-tags search results stay intact.
        await appVM.searchViewModel.search(keyword: "搞笑", tagPriority: nil)
        let wnacgGroup = appVM.searchViewModel.groups.first(where: { $0.sourceKey == "wnacg" })
        XCTAssertEqual(wnacgGroup?.comics.map(\.id), ["w1", "w2"])

        // Simplified "纯爱" retries canonical Traditional "純愛" for `.search` category items.
        await appVM.searchViewModel.search(keyword: "纯爱", tagPriority: nil)
        let picacgGroup = appVM.searchViewModel.groups.first(where: { $0.sourceKey == "picacg" })
        XCTAssertEqual(picacgGroup?.comics.map(\.id), ["p1"])
    }

    @MainActor
    func testTagSearchSessionLookupIsSideEffectFreeAndBounded() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let suiteName = "venera.tagsession.test.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let appVM = try await makeAppViewModel(in: dir, suiteName: suiteName, scripts: [])

        let id1 = UUID()
        let first = appVM.tagSearchSession(for: id1, initialKeyword: "搞笑")
        XCTAssertEqual(first.keyword, "搞笑")
        // Creating a tag session must not mutate main searchViewModel.searchHistory synchronously.
        XCTAssertTrue(appVM.searchViewModel.searchHistory.isEmpty)

        // Repeated lookups return the exact same session instance without mutating groups/state.
        let sampleGroup = AggregatedSearchGroup(
            sourceKey: "komiic",
            sourceName: "Komiic",
            status: .loaded(ComicPageResult(comics: [], maxPage: 1, currentPage: 1))
        )
        first.groups = [sampleGroup]
        let second = appVM.tagSearchSession(for: id1, initialKeyword: "搞笑")
        XCTAssertTrue(first === second)
        XCTAssertEqual(second.groups, [sampleGroup])

        // Exceeding 16-session cap evicts the oldest session FIFO.
        for idx in 0..<16 {
            _ = appVM.tagSearchSession(for: UUID(), initialKeyword: "tag\(idx)")
        }
        let recreated = appVM.tagSearchSession(for: id1, initialKeyword: "搞笑")
        XCTAssertFalse(first === recreated)

        appVM.releaseTagSearchSession(id1)
        let afterRelease = appVM.tagSearchSession(for: id1, initialKeyword: "搞笑")
        XCTAssertFalse(recreated === afterRelease)
    }

    func testChineseVariantsAndComicTagNormalization() {
        let variants = AggregatedSearchService.chineseVariants(of: "冒险")
        XCTAssertTrue(variants.contains("冒险"))
        XCTAssertTrue(variants.contains("冒險"))

        let comic = Comic(
            id: "c1",
            sourceKey: "komiic",
            title: "轉生錄",
            cover: "https://example.com/c1.jpg",
            tags: ["冒險", "校園"]
        )
        XCTAssertTrue(SearchViewModel.comicMatchesTag(comic, tag: "冒险"))
        XCTAssertTrue(SearchViewModel.comicMatchesTag(comic, tag: "校园"))
        XCTAssertFalse(SearchViewModel.comicMatchesTag(comic, tag: "科幻"))
    }

    @MainActor
    func testListDisplayPreferencesPersistenceAndCopyMangaSkip() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let suiteName = "venera.listdisplay.test.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let appVM = try await makeAppViewModel(in: dir, suiteName: suiteName, scripts: [])
        let settings = appVM.settingsViewModel

        // Defaults and column clamping.
        XCTAssertEqual(settings.listColumnsPerRow, ComicListDisplayPreferences.defaultColumnsPerRow)
        XCTAssertEqual(settings.listDisplayFields, [.subtitle, .tags])

        settings.setListColumnsPerRow(99)
        XCTAssertEqual(settings.listColumnsPerRow, ComicListDisplayPreferences.allowedColumnsRange.upperBound)
        settings.setListColumnsPerRow(1)
        XCTAssertEqual(settings.listColumnsPerRow, ComicListDisplayPreferences.allowedColumnsRange.lowerBound)
        settings.setListColumnsPerRow(6)

        // Up to 3 selectable display fields.
        XCTAssertTrue(settings.canSelectMoreListDisplayFields)
        XCTAssertTrue(settings.toggleListDisplayField(.author))
        XCTAssertFalse(settings.canSelectMoreListDisplayFields)
        XCTAssertFalse(settings.toggleListDisplayField(.updatedAt))
        XCTAssertEqual(settings.listDisplayFields, [.subtitle, .tags, .author])

        // Persistence across SettingsViewModel re-creation.
        let reloadedAppVM = try await makeAppViewModel(in: dir, suiteName: suiteName, scripts: [])
        XCTAssertEqual(reloadedAppVM.listColumnsPerRow, 6)
        XCTAssertEqual(reloadedAppVM.listDisplayFields, [.subtitle, .tags, .author])

        reloadedAppVM.settingsViewModel.resetListDisplayDefaults()
        XCTAssertEqual(reloadedAppVM.listColumnsPerRow, 5)
        XCTAssertEqual(reloadedAppVM.listDisplayFields, [.subtitle, .tags])

        // CopyManga / HotManga must skip background detail enrichment to prevent HTTP 210.
        XCTAssertTrue(ComicMetadataEnricher.shouldSkipBackgroundEnrichment(sourceKey: "copy_manga"))
        XCTAssertTrue(ComicMetadataEnricher.shouldSkipBackgroundEnrichment(sourceKey: "copy_manga_multi_accounts"))
        XCTAssertTrue(ComicMetadataEnricher.shouldSkipBackgroundEnrichment(sourceKey: "hot_manga"))
        XCTAssertFalse(ComicMetadataEnricher.shouldSkipBackgroundEnrichment(sourceKey: "komiic"))

        let copyComic = Comic(
            id: "cm1",
            sourceKey: "copy_manga",
            title: "Copy Title",
            cover: "https://example.com/cm.jpg",
            subtitle: "Sub",
            tags: ["搞笑", "校园", "日常", "治愈"]
        )
        XCTAssertFalse(ComicMetadataEnricher.shouldEnrich(copyComic, requestedFields: [.author, .updatedAt, .chapterCount]))

        let komiicComic = Comic(id: "km1", sourceKey: "komiic", title: "Komiic Title", cover: "https://example.com/km.jpg")
        XCTAssertTrue(ComicMetadataEnricher.shouldEnrich(komiicComic, requestedFields: [.author]))
        XCTAssertFalse(ComicMetadataEnricher.shouldEnrich(komiicComic, requestedFields: [.subtitle, .tags]))

        // Manual detail recording populates metadata even for CopyManga without network calls.
        let details = ComicDetails(
            comicId: "cm1",
            sourceKey: "copy_manga",
            title: "Copy Title",
            cover: "https://example.com/cm.jpg",
            tagGroups: [
                ComicTagGroup(namespace: "作者", tags: ["TestAuthor"]),
                ComicTagGroup(namespace: "状态", tags: ["连载中"]),
                ComicTagGroup(namespace: "Tag", tags: ["搞笑", "校园"])
            ],
            chapters: .flat([
                ComicChapter(id: "c1", title: "第1话"),
                ComicChapter(id: "c2", title: "第2话")
            ]),
            likesCount: 1200,
            commentCount: 45,
            updateTime: "2026-12-01",
            stars: 4.8
        )
        appVM.metadataEnricher.recordLoadedDetails(details, baseComic: copyComic)

        XCTAssertEqual(appVM.metadataEnricher.displayLine(for: .author, comic: copyComic), "TestAuthor")
        XCTAssertEqual(appVM.metadataEnricher.displayLine(for: .updatedAt, comic: copyComic), "更新 2026-12-1")
        XCTAssertEqual(appVM.metadataEnricher.displayLine(for: .chapterCount, comic: copyComic), "2 章")
        XCTAssertEqual(appVM.metadataEnricher.displayLine(for: .commentsCount, comic: copyComic), "评论 45")
        XCTAssertEqual(appVM.metadataEnricher.displayLine(for: .engagementCount, comic: copyComic), "点赞 1200")
        XCTAssertEqual(appVM.metadataEnricher.displayLine(for: .sourceName, comic: copyComic, sourceName: "拷贝漫画"), "拷贝漫画")
        XCTAssertEqual(appVM.metadataEnricher.displayLine(for: .attributes, comic: copyComic), "连载中 · 4.8★")
    }

    @MainActor
    func testFavoriteStatusStorePersistenceAndBookshelfCommentsDeduplication() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let suiteName = "venera.favdedupe.test.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let wnacgJS = """
        class MockWnacgFavSource extends ComicSource {
            name = "绅士漫画"
            key = "wnacg"
            version = "1.0.0"
            minAppVersion = "1.0.0"

            account = {
                login: async (username, password) => true
            }

            favorites = {
                multiFolder: false,
                loadComics: async (page, folder) => {
                    if (page === 1) {
                        return {
                            comics: [
                                new Comic({ id: "w1", title: "First", cover: "https://example.com/w1.jpg" }),
                                new Comic({ id: "w1", title: "First Dup", cover: "https://example.com/w1.jpg" }),
                                new Comic({ id: "w2", title: "Second", cover: "https://example.com/w2.jpg" })
                            ],
                            maxPage: 2
                        }
                    }
                    return {
                        comics: [
                            new Comic({ id: "w2", title: "Second Overlap", cover: "https://example.com/w2.jpg" }),
                            new Comic({ id: "w3", title: "Third", cover: "https://example.com/w3.jpg" })
                        ],
                        maxPage: 2
                    }
                }
            }

            comic = {
                loadInfo: async (id) => new ComicDetails({
                    title: "Detail",
                    cover: "https://example.com/w1.jpg",
                    chapters: { "1": "Ch1" },
                    isFavorite: true
                }),
                loadComments: async (id, subId, page, replyTo) => {
                    if (id === "jm_no_id") {
                        return {
                            comments: [
                                new Comment({ userName: "JM1", content: "Same text", time: "2026-12-01" }),
                                new Comment({ userName: "JM2", content: "Same text", time: "2026-12-01" })
                            ],
                            maxPage: 1
                        }
                    }
                    if (page === 1) {
                        return {
                            comments: [
                                new Comment({ id: "cm1", userName: "Alice", content: "One", time: "2026-12-01" }),
                                new Comment({ id: "cm1", userName: "Alice", content: "One Dup", time: "2026-12-01" })
                            ],
                            maxPage: 2
                        }
                    }
                    return {
                        comments: [
                            new Comment({ id: "cm1", userName: "Alice", content: "One Overlap", time: "2026-12-01" }),
                            new Comment({ id: "cm2", userName: "Bob", content: "Two", time: "2026-12-02" })
                        ],
                        maxPage: 2
                    }
                }
            }
        }
        """

        let favFileURL = dir.appendingPathComponent("favorite_status.json")
        let cookieStore = CookieStore(storageURL: dir.appendingPathComponent("cookies.json"))
        let networkClient = NetworkClient(cookieStore: cookieStore)
        let manager = ComicSourceManager(
            sourcesDirectory: dir,
            initScriptURL: Self.repoInitJSURL(),
            httpTransport: SearchContractTestHTTPTransport()
        )
        _ = try await manager.importSource(script: wnacgJS, fileName: "wnacg.js")
        try await manager.parser.login(sourceKey: "wnacg", account: "tester", password: "secret")
        let imageCache = ImageCacheService(
            networkClient: networkClient,
            sourceManager: manager,
            cacheDirectory: dir.appendingPathComponent("cache", isDirectory: true)
        )
        let historyStore = HistoryStore(storageURL: dir.appendingPathComponent("history.json"))
        let appVM = AppViewModel(
            cookieStore: cookieStore,
            networkClient: networkClient,
            sourceManager: manager,
            imageCache: imageCache,
            historyStore: historyStore,
            userDefaultsSuiteName: suiteName,
            favoriteStatusStore: FavoriteStatusStore(storageURL: favFileURL)
        )
        await appVM.refreshSources()

        // Bookshelf page 1 & 2 deduplication + FavoriteStatusStore sync.
        await appVM.bookshelfViewModel.selectSource("wnacg")
        XCTAssertEqual(appVM.bookshelfViewModel.comics.map(\.id), ["w1", "w2"])
        await appVM.bookshelfViewModel.loadMoreComics()
        XCTAssertEqual(appVM.bookshelfViewModel.comics.map(\.id), ["w1", "w2", "w3"])
        XCTAssertTrue(appVM.isComicFavorited(comicId: "w1", sourceKey: "wnacg"))
        XCTAssertTrue(appVM.isComicFavorited(comicId: "w3", sourceKey: "wnacg"))
        XCTAssertFalse(appVM.isComicFavorited(comicId: "w999", sourceKey: "wnacg"))

        // Persisted FavoriteStatusStore reloads cached markers from disk.
        let reloadedFavStore = FavoriteStatusStore(storageURL: favFileURL)
        XCTAssertTrue(reloadedFavStore.isFavorited(comicId: "w1", sourceKey: "wnacg"))
        reloadedFavStore.clearSource("wnacg")
        XCTAssertFalse(reloadedFavStore.isFavorited(comicId: "w1", sourceKey: "wnacg"))

        // Comments page 1 & 2 deduplication when server provides commentID.
        let detailComic = ComicDetails(comicId: "w1", sourceKey: "wnacg", title: "First", cover: "https://example.com/w1.jpg")
        let commentsVM = appVM.makeCommentsViewModel(comic: detailComic)
        await commentsVM.loadInitial()
        XCTAssertEqual(commentsVM.comments.map(\.id), ["cm1"])
        await commentsVM.loadMore()
        XCTAssertEqual(commentsVM.comments.map(\.id), ["cm1", "cm2"])

        // JM-style comments without commentID receive distinct UUIDs and are never dropped.
        let jmDetailComic = ComicDetails(comicId: "jm_no_id", sourceKey: "wnacg", title: "JM", cover: "https://example.com/jm.jpg")
        let jmCommentsVM = appVM.makeCommentsViewModel(comic: jmDetailComic)
        await jmCommentsVM.loadInitial()
        XCTAssertEqual(jmCommentsVM.comments.count, 2)
        XCTAssertNil(jmCommentsVM.comments[0].commentID)
        XCTAssertNotEqual(jmCommentsVM.comments[0].id, jmCommentsVM.comments[1].id)
    }
}
