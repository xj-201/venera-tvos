import XCTest
@testable import VeneraCore

private actor ReaderTestHTTPTransport: JSHTTPTransport {
    func sendRequest(_ request: JSHTTPRequest) async throws -> JSHTTPResponse {
        JSHTTPResponse(statusCode: 200, headers: [:], bodyText: "{}")
    }
}

final class ReaderPreferencesAndMetricsTests: XCTestCase {
    private static func repoInitJSURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources/init.js")
    }

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("venera-reader-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testComicPreferredEngagementMetricPriorityAndFormatting() throws {
        let bothMetrics = Comic(
            id: "c1",
            sourceKey: "picacg",
            title: "Both Metrics",
            cover: "https://example.com/1.jpg",
            tags: ["校园", "恋爱"],
            likesCount: 18291,
            favoriteCount: 9500
        )
        XCTAssertEqual(bothMetrics.preferredEngagementMetric?.count, 18291)
        XCTAssertEqual(bothMetrics.preferredEngagementMetric?.isLikes, true)
        XCTAssertEqual(Comic.formatCompactCount(18291), "1.8万")

        let onlyFavorite = Comic(
            id: "c2",
            sourceKey: "komiic",
            title: "Fav Only",
            cover: "https://example.com/2.jpg",
            likesCount: nil,
            favoriteCount: 432
        )
        XCTAssertEqual(onlyFavorite.preferredEngagementMetric?.count, 432)
        XCTAssertEqual(onlyFavorite.preferredEngagementMetric?.isLikes, false)
        XCTAssertEqual(Comic.formatCompactCount(432), "432")

        let neitherMetric = Comic(
            id: "c3",
            sourceKey: "copy",
            title: "None",
            cover: "https://example.com/3.jpg"
        )
        XCTAssertNil(neitherMetric.preferredEngagementMetric)

        let encoded = try JSONEncoder().encode(bothMetrics)
        let decoded = try JSONDecoder().decode(Comic.self, from: encoded)
        XCTAssertEqual(decoded.likesCount, 18291)
        XCTAssertEqual(decoded.favoriteCount, 9500)
        XCTAssertEqual(decoded.tags, ["校园", "恋爱"])
    }

    func testJogWheelPreferenceCascadePersistsPreviewOff() throws {
        let suiteName = "venera.reader.jogwheel.test.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))

        ReaderJogWheelPreferences.persistJogWheelEnabled(true, defaults: defaults)
        XCTAssertTrue(defaults.bool(forKey: ReaderPreferenceKeys.jogWheelEnabled))

        defaults.set(true, forKey: ReaderPreferenceKeys.arcTimelinePreviewEnabled)
        ReaderJogWheelPreferences.persistJogWheelEnabled(false, defaults: defaults)
        XCTAssertFalse(defaults.bool(forKey: ReaderPreferenceKeys.jogWheelEnabled))
        XCTAssertFalse(defaults.bool(forKey: ReaderPreferenceKeys.arcTimelinePreviewEnabled))

        // Re-enabling the jog wheel must not implicitly re-enable timeline preview.
        ReaderJogWheelPreferences.persistJogWheelEnabled(true, defaults: defaults)
        XCTAssertTrue(defaults.bool(forKey: ReaderPreferenceKeys.jogWheelEnabled))
        XCTAssertFalse(defaults.bool(forKey: ReaderPreferenceKeys.arcTimelinePreviewEnabled))
    }

    func testReadingModesAndWebtoonWidthClamping() {
        XCTAssertFalse(ReadingMode.leftToRight.isDoublePage)
        XCTAssertFalse(ReadingMode.rightToLeft.isDoublePage)
        XCTAssertTrue(ReadingMode.doublePageLeftToRight.isDoublePage)
        XCTAssertTrue(ReadingMode.doublePageRightToLeft.isDoublePage)
        XCTAssertFalse(ReadingMode.webtoon.isDoublePage)

        XCTAssertTrue(ReadingMode.rightToLeft.isRightToLeft)
        XCTAssertTrue(ReadingMode.doublePageRightToLeft.isRightToLeft)
        XCTAssertFalse(ReadingMode.doublePageLeftToRight.isRightToLeft)

        XCTAssertTrue(ReadingMode.doublePageLeftToRight.isPaged)
        XCTAssertFalse(ReadingMode.webtoon.isPaged)

        XCTAssertEqual(WebtoonWidthPreset.clampedRatio(0.1), 0.30, accuracy: 0.0001)
        XCTAssertEqual(WebtoonWidthPreset.clampedRatio(0.3), 0.30, accuracy: 0.0001)
        XCTAssertEqual(WebtoonWidthPreset.clampedRatio(1.5), 1.0, accuracy: 0.0001)
        XCTAssertEqual(WebtoonWidthPreset.clampedRatio(.nan), 1.0, accuracy: 0.0001)
        XCTAssertEqual(WebtoonWidthPreset.clampedRatio(0.75), 0.75, accuracy: 0.0001)
    }

    @MainActor
    func testPicacgDescriptionLikesFallbackAndDiverseTagFormats() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let pluginJS = """
        class DiverseMetricsSource extends ComicSource {
            name = "Diverse Source"
            key = "diverse_source"
            version = "1.0.0"
            minAppVersion = "1.0.0"

            explore = [
                {
                    title: "List",
                    type: "multiPageComicList",
                    load: async () => ({
                        comics: [
                            new Comic({
                                id: "picacg1",
                                title: "Picacg Style",
                                cover: "https://example.com/1.jpg",
                                tags: ["恋爱", ""],
                                categories: ["校园", { name: "搞笑" }, "恋爱"],
                                description: "18291 likes"
                            }),
                            new Comic({
                                id: "fav1",
                                title: "Fav Description Style",
                                cover: "https://example.com/2.jpg",
                                tag: "科幻, 冒险",
                                genres: [{ title: "热血" }],
                                description: "2.5万 收藏"
                            }),
                            new Comic({
                                id: "bad1",
                                title: "Undefined Metric",
                                cover: "https://example.com/3.jpg",
                                tags: ["null", "undefined", "日常"],
                                description: "undefined likes"
                            })
                        ],
                        maxPage: 1
                    })
                }
            ]
        }
        """

        let manager = ComicSourceManager(
            sourcesDirectory: dir,
            initScriptURL: Self.repoInitJSURL(),
            httpTransport: ReaderTestHTTPTransport()
        )
        _ = try await manager.importSource(script: pluginJS, fileName: "diverse_source.js")

        let content = try await manager.parser.loadExplorePage(sourceKey: "diverse_source", pageIndex: 0, page: 1)
        guard case .comicList(let result) = content else {
            return XCTFail("Expected .comicList explore content")
        }

        XCTAssertEqual(result.comics.count, 3)

        let picacg = result.comics[0]
        XCTAssertEqual(picacg.likesCount, 18291)
        XCTAssertEqual(picacg.preferredEngagementMetric?.count, 18291)
        XCTAssertEqual(picacg.preferredEngagementMetric?.isLikes, true)
        XCTAssertEqual(picacg.tags, ["恋爱", "校园", "搞笑"])

        let favComic = result.comics[1]
        XCTAssertNil(favComic.likesCount)
        XCTAssertEqual(favComic.favoriteCount, 25_000)
        XCTAssertEqual(favComic.preferredEngagementMetric?.count, 25_000)
        XCTAssertEqual(favComic.preferredEngagementMetric?.isLikes, false)
        XCTAssertEqual(favComic.tags, ["科幻", "冒险", "热血"])

        let badComic = result.comics[2]
        XCTAssertNil(badComic.likesCount)
        XCTAssertNil(badComic.favoriteCount)
        XCTAssertNil(badComic.preferredEngagementMetric)
        XCTAssertEqual(badComic.tags, ["日常"])
    }

    @MainActor
    func testReaderViewModelDoublePageSpreadStartIdempotencyAndWebtoonSync() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let pluginJS = """
        class ReaderTestSource extends ComicSource {
            name = "Reader Test Source"
            key = "reader_test"
            version = "1.0.0"
            minAppVersion = "1.0.0"

            explore = [
                {
                    title: "List",
                    type: "multiPageComicList",
                    load: async () => ({
                        comics: [
                            new Comic({
                                id: "c1",
                                title: "Metric Comic",
                                cover: "https://example.com/c.jpg",
                                tags: ["TagA", "TagB"],
                                likes: 1200,
                                favorites: 300
                            })
                        ],
                        maxPage: 1
                    })
                }
            ]

            comic = {
                loadInfo: async (id) => new ComicDetails({
                    title: "Test Comic",
                    cover: "https://example.com/c.jpg",
                    chapters: {
                        "ep1": "第1话",
                        "ep2": "第2话"
                    }
                }),
                loadEp: async (comicId, epId) => ({
                    images: [
                        "https://example.com/" + epId + "/1.jpg",
                        "https://example.com/" + epId + "/2.jpg",
                        "https://example.com/" + epId + "/3.jpg",
                        "https://example.com/" + epId + "/4.jpg",
                        "https://example.com/" + epId + "/5.jpg"
                    ]
                })
            }
        }
        """

        let manager = ComicSourceManager(
            sourcesDirectory: dir,
            initScriptURL: Self.repoInitJSURL(),
            httpTransport: ReaderTestHTTPTransport()
        )
        _ = try await manager.importSource(script: pluginJS, fileName: "reader_test.js")

        let exploreContent = try await manager.parser.loadExplorePage(sourceKey: "reader_test", pageIndex: 0, page: 1)
        guard case .comicList(let exploreResult) = exploreContent else {
            return XCTFail("Expected .comicList explore content")
        }
        XCTAssertEqual(exploreResult.comics.first?.likesCount, 1200)
        XCTAssertEqual(exploreResult.comics.first?.favoriteCount, 300)
        XCTAssertEqual(exploreResult.comics.first?.preferredEngagementMetric?.count, 1200)
        XCTAssertEqual(exploreResult.comics.first?.preferredEngagementMetric?.isLikes, true)

        let suiteName = "venera.reader.test.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let testNetworkClient = NetworkClient()
        let imageCache = ImageCacheService(
            networkClient: testNetworkClient,
            sourceManager: manager,
            cacheDirectory: dir.appendingPathComponent("cache", isDirectory: true)
        )
        let historyStore = HistoryStore(storageURL: dir.appendingPathComponent("history.json"))

        let vm = ReaderViewModel(
            sourceKey: "reader_test",
            comicId: "c1",
            sourceManager: manager,
            imageCache: imageCache,
            historyStore: historyStore,
            userDefaultsSuiteName: suiteName
        )

        await vm.start(initialChapterNumber: 1, initialPageNumber: 1)
        XCTAssertEqual(vm.currentChapterContext?.chapterId, "ep1")
        XCTAssertEqual(vm.pages.count, 5)

        // Switching chapter then calling start() again must NOT reset back to chapter 1.
        await vm.selectChapter(id: "ep2")
        XCTAssertEqual(vm.currentChapterContext?.chapterId, "ep2")
        await vm.start(initialChapterNumber: 1, initialPageNumber: 1)
        XCTAssertEqual(vm.currentChapterContext?.chapterId, "ep2")

        // Double-page solo cover (page 0 alone, spreads start at [1, 2]) + wide-image fallback
        vm.setReadingMode(.doublePageLeftToRight)
        XCTAssertEqual(vm.displayedPageIndices, [0])

        await vm.goToNextPage()
        XCTAssertEqual(vm.currentPageIndex, 1)
        XCTAssertEqual(vm.displayedPageIndices, [1, 2])

        // Mark page 2 as wide (> 1.15 aspect ratio): page 1 stands alone and wide page 2 renders alone.
        vm.updatePageAspectRatio(1.6, forPageAt: 2)
        XCTAssertEqual(vm.displayedPageIndices, [1])

        await vm.goToNextPage()
        XCTAssertEqual(vm.currentPageIndex, 2)
        XCTAssertEqual(vm.displayedPageIndices, [2])

        await vm.goToNextPage()
        XCTAssertEqual(vm.currentPageIndex, 3)
        XCTAssertEqual(vm.displayedPageIndices, [3, 4])

        // Stepping backwards from [3, 4] past wide page 2 stops at [2], then [1], then solo cover [0].
        await vm.goToPreviousPage()
        XCTAssertEqual(vm.currentPageIndex, 2)
        await vm.goToPreviousPage()
        XCTAssertEqual(vm.currentPageIndex, 1)
        await vm.goToPreviousPage()
        XCTAssertEqual(vm.currentPageIndex, 0)
        XCTAssertEqual(vm.displayedPageIndices, [0])

        // Webtoon jump vs scroll-sync separation
        vm.setReadingMode(.webtoon)
        let tokenAfterSwitch = vm.webtoonJumpRequest?.token
        vm.updateVisibleWebtoonPage(4)
        XCTAssertEqual(vm.currentPageIndex, 4)
        XCTAssertEqual(vm.webtoonJumpRequest?.token, tokenAfterSwitch)

        vm.jumpToPage(1)
        XCTAssertEqual(vm.currentPageIndex, 1)
        XCTAssertEqual(vm.webtoonJumpRequest?.pageIndex, 1)
        XCTAssertNotEqual(vm.webtoonJumpRequest?.token, tokenAfterSwitch)

        // Scroll direction, webtoon width & jog wheel persistence
        vm.setScrollDirection(.traditional)
        vm.setWebtoonWidthRatio(0.72)
        vm.setJogWheelEnabled(false)

        let settingsVM = SettingsViewModel(
            sourceManager: manager,
            networkClient: testNetworkClient,
            imageCache: imageCache,
            lanServer: LANCompanionServer(sourceManager: manager, cookieStore: CookieStore()),
            userDefaultsSuiteName: suiteName
        )
        XCTAssertEqual(settingsVM.defaultReadingMode, .webtoon)
        XCTAssertEqual(settingsVM.scrollDirection, .traditional)
        XCTAssertEqual(settingsVM.webtoonWidthRatio, 0.72, accuracy: 0.0001)
        XCTAssertFalse(settingsVM.isJogWheelEnabled)

        // SettingsViewModel uses the same cascade owner: disabling jog wheel clears preview too.
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.set(true, forKey: ReaderPreferenceKeys.arcTimelinePreviewEnabled)
        settingsVM.setJogWheelEnabled(false)
        XCTAssertFalse(defaults.bool(forKey: ReaderPreferenceKeys.jogWheelEnabled))
        XCTAssertFalse(defaults.bool(forKey: ReaderPreferenceKeys.arcTimelinePreviewEnabled))
    }

    @MainActor
    func testJMNumericIDShortcutSourceFilterToggleAndTagPrioritization() async throws {
        XCTAssertTrue(AppViewModel.isPureNumericComicID("97186"))
        XCTAssertTrue(AppViewModel.isPureNumericComicID(" 422866 "))
        XCTAssertFalse(AppViewModel.isPureNumericComicID("jm97186"))
        XCTAssertFalse(AppViewModel.isPureNumericComicID("97186a"))
        XCTAssertFalse(AppViewModel.isPureNumericComicID("   "))

        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let jmJS = """
        class MockJMSource extends ComicSource {
            name = "禁漫天堂"
            key = "jm"
            version = "1.0.0"
            minAppVersion = "1.0.0"

            search = {
                load: async (keyword, options, page) => ({
                    comics: [
                        new Comic({
                            id: "other1",
                            title: "中文标题但无标签",
                            subtitle: "OtherAuthor",
                            cover: "https://example.com/o.jpg",
                            tags: ["日常"]
                        }),
                        new Comic({
                            id: "matchTag",
                            title: "Body Position",
                            subtitle: "Ttodareun",
                            cover: "https://example.com/m.jpg",
                            tags: ["韓漫", "中文"]
                        })
                    ],
                    maxPage: 1
                })
            }
        }
        """

        let otherJS = """
        class MockOtherSource extends ComicSource {
            name = "其他漫画源"
            key = "other_src"
            version = "1.0.0"
            minAppVersion = "1.0.0"

            search = {
                load: async (keyword, options, page) => ({
                    comics: [],
                    maxPage: 1
                })
            }
        }
        """

        let suiteName = "venera.search.test.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let cookieStore = CookieStore(storageURL: dir.appendingPathComponent("cookies.json"))
        let networkClient = NetworkClient(cookieStore: cookieStore)
        let manager = ComicSourceManager(
            sourcesDirectory: dir,
            initScriptURL: Self.repoInitJSURL(),
            httpTransport: ReaderTestHTTPTransport()
        )
        _ = try await manager.importSource(script: jmJS, fileName: "jm.js")
        _ = try await manager.importSource(script: otherJS, fileName: "other_src.js")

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

        XCTAssertEqual(appVM.enabledJMComicSource()?.key, "jm")
        XCTAssertEqual(appVM.searchViewModel.selectedSourceKeys, Set(["jm", "other_src"]))

        // Unchecking a source works and persists; last remaining source is preserved.
        appVM.searchViewModel.toggleSourceSelection("other_src")
        XCTAssertEqual(appVM.searchViewModel.selectedSourceKeys, Set(["jm"]))
        appVM.searchViewModel.toggleSourceSelection("jm")
        XCTAssertEqual(appVM.searchViewModel.selectedSourceKeys, Set(["jm"]))

        // Tag search prioritizes comics carrying the tag/author in tags or subtitle.
        await appVM.searchViewModel.search(keyword: "中文", tagPriority: "中文")
        XCTAssertEqual(appVM.searchViewModel.groups.count, 1)
        if case .loaded(let page) = appVM.searchViewModel.groups.first?.status {
            XCTAssertEqual(page.comics.map(\.id), ["matchTag", "other1"])
        } else {
            XCTFail("Expected loaded search group")
        }

        // Author tag matching via subtitle also works cleanly.
        let sampleComic = Comic(
            id: "a1",
            sourceKey: "jm",
            title: "Body Position",
            cover: "https://example.com/a.jpg",
            subtitle: "Jsol&NEUR, Ttodareun",
            tags: ["韓漫", "中文"]
        )
        XCTAssertTrue(SearchViewModel.comicMatchesTag(sampleComic, tag: "Ttodareun"))
        XCTAssertTrue(SearchViewModel.comicMatchesTag(sampleComic, tag: "中文"))
        XCTAssertFalse(SearchViewModel.comicMatchesTag(sampleComic, tag: "科幻"))

        // Disabling JM removes it from enabledJMComicSource().
        try await manager.setSourceEnabled(false, for: "jm")
        await appVM.refreshSources()
        XCTAssertNil(appVM.enabledJMComicSource())
    }

    @MainActor
    func testSourceReorderingPersistenceAndJMMetadataEnrichment() async throws {
        let suiteName = "venera.order.test.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("venera-order-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let alphaJS = """
        class AlphaSource extends ComicSource {
            name = "Alpha"
            key = "alpha"
            version = "1.0.0"
            minAppVersion = "1.0.0"
            search = {
                load: async (keyword, options, page) => ({
                    comics: [
                        new Comic({
                            id: "a1",
                            title: "Alpha Comic",
                            cover: "https://example.com/a.jpg"
                        })
                    ],
                    maxPage: 1
                })
            }
        }
        """
        let jmJS = """
        class JMTestSource extends ComicSource {
            name = "禁漫天堂"
            key = "jm"
            version = "1.0.0"
            minAppVersion = "1.0.0"
            search = {
                load: async (keyword, options, page) => ({
                    comics: [
                        new Comic({
                            id: "j1",
                            title: "Body Position",
                            cover: "https://example.com/j.jpg",
                            tags: ["韓漫"]
                        })
                    ],
                    maxPage: 1
                })
            }
            comic = {
                loadInfo: async (id) => ({
                    title: "Body Position",
                    cover: "https://example.com/j.jpg",
                    subTitle: "Jsol&NEUR",
                    likesCount: 274,
                    tags: {
                        "Author": ["Jsol&NEUR", "Ttodareun"],
                        "Tag": ["韓漫", "女性向", "連載中", "中文"]
                    },
                    chapters: { "1": "第1話" }
                })
            }
        }
        """
        let gammaJS = """
        class GammaSource extends ComicSource {
            name = "Gamma"
            key = "gamma"
            version = "1.0.0"
            minAppVersion = "1.0.0"
            search = {
                load: async (keyword, options, page) => ({
                    comics: [],
                    maxPage: 1
                })
            }
        }
        """

        let cookieStore = CookieStore(storageURL: dir.appendingPathComponent("cookies.json"))
        let networkClient = NetworkClient(cookieStore: cookieStore)
        let manager = ComicSourceManager(
            sourcesDirectory: dir,
            initScriptURL: Self.repoInitJSURL(),
            httpTransport: ReaderTestHTTPTransport()
        )
        _ = try await manager.importSource(script: alphaJS, fileName: "alpha.js")
        _ = try await manager.importSource(script: jmJS, fileName: "jm.js")
        _ = try await manager.importSource(script: gammaJS, fileName: "gamma.js")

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

        let initialSources = await manager.allSources
        let initialKeys = initialSources.map(\.key)
        XCTAssertEqual(initialKeys.count, 3)

        // Move the last source to front and verify persisted order after reload.
        let lastKey = initialKeys[2]
        await appVM.moveSourceToFirst(key: lastKey)
        let afterFrontSources = await manager.allSources
        let afterFrontKeys = afterFrontSources.map(\.key)
        XCTAssertEqual(afterFrontKeys.first, lastKey)

        // Move the second source down by one step.
        let secondKey = afterFrontKeys[1]
        await appVM.moveSource(key: secondKey, step: 1)
        let afterStepSources = await manager.allSources
        let afterStepKeys = afterStepSources.map(\.key)
        XCTAssertEqual(afterStepKeys, [afterFrontKeys[0], afterFrontKeys[2], secondKey])

        // Re-create manager pointing to the same directory to verify source_order.json persistence.
        let reloadedManager = ComicSourceManager(
            sourcesDirectory: dir,
            initScriptURL: Self.repoInitJSURL(),
            httpTransport: ReaderTestHTTPTransport()
        )
        try await reloadedManager.loadAll()
        let reloadedSources = await reloadedManager.allSources
        let persistedKeys = reloadedSources.map(\.key)
        XCTAssertEqual(persistedKeys, afterStepKeys)

        // Verify SearchViewModel re-sorts existing search groups when source order changes.
        await appVM.searchViewModel.search(keyword: "Body")
        let beforeGroupOrder = appVM.searchViewModel.groups.map(\.sourceKey)
        XCTAssertEqual(beforeGroupOrder.first, afterStepKeys.first)
        await appVM.moveSourceToFirst(key: afterStepKeys[2])
        let afterGroupOrder = appVM.searchViewModel.groups.map(\.sourceKey)
        XCTAssertEqual(afterGroupOrder.first, afterStepKeys[2])

        // Verify JM metadata enrichment extracts the explicit "Tag" group and likesCount.
        let listCard = Comic(
            id: "j1",
            sourceKey: "jm",
            title: "Body Position",
            cover: "https://example.com/j.jpg",
            tags: ["韓漫"]
        )
        let nonJMCard = Comic(
            id: "a1",
            sourceKey: "alpha",
            title: "Alpha",
            cover: "https://example.com/a.jpg",
            tags: ["动作"]
        )
        XCTAssertTrue(ComicMetadataEnricher.shouldEnrich(listCard))
        XCTAssertFalse(ComicMetadataEnricher.shouldEnrich(nonJMCard))

        await appVM.metadataEnricher.enrichIfNeeded(listCard)
        let enriched = appVM.metadataEnricher.comic(for: listCard)
        XCTAssertEqual(enriched.tags, ["韓漫", "女性向", "連載中", "中文"])
        XCTAssertEqual(enriched.likesCount, 274)
        XCTAssertEqual(enriched.preferredEngagementMetric?.count, 274)
        XCTAssertEqual(enriched.preferredEngagementMetric?.isLikes, true)
    }
}
