import XCTest
@testable import VeneraCore

private actor Wave5TestHTTPTransport: JSHTTPTransport {
    func sendRequest(_ request: JSHTTPRequest) async throws -> JSHTTPResponse {
        JSHTTPResponse(statusCode: 200, headers: [:], bodyText: "{}")
    }
}

final class Wave5DynamicSearchHistoryAndDisplayTests: XCTestCase {
    private static func repoInitJSURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources/init.js")
    }

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("venera-wave5-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @MainActor
    private func makeAppViewModel(
        in dir: URL,
        suiteName: String,
        scripts: [(fileName: String, content: String)] = []
    ) async throws -> AppViewModel {
        let cookieStore = CookieStore(storageURL: dir.appendingPathComponent("cookies.json"))
        let networkClient = NetworkClient(cookieStore: cookieStore)
        let manager = ComicSourceManager(
            sourcesDirectory: dir,
            initScriptURL: Self.repoInitJSURL(),
            httpTransport: Wave5TestHTTPTransport()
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

    func testComicListDisplayFieldSelectableCasesSupportedFilteringAndSummaryDescriptions() {
        XCTAssertFalse(ComicListDisplayField.selectableCases.contains(.sourceName))
        XCTAssertEqual(
            ComicListDisplayField.selectableCases,
            ComicListDisplayField.allCases.filter { $0 != .sourceName }
        )
        XCTAssertEqual(
            ComicListDisplayPreferences.sanitizedDisplayFields([.sourceName, .author, .tags]),
            [.author, .tags]
        )

        for field in ComicListDisplayField.selectableCases {
            XCTAssertFalse(field.summaryDescription.isEmpty)
            XCTAssertFalse(field.summaryDescription.contains("列表直出"))
            XCTAssertFalse(field.summaryDescription.contains("需额外加载详情"))
            XCTAssertFalse(field.summaryDescription.contains("如 "))
        }

        let komiicFields = ComicListDisplayPreferences.supportedDisplayFields(for: "komiic")
        XCTAssertFalse(komiicFields.contains(.sourceName))
        XCTAssertFalse(komiicFields.contains(.pageCount))
        XCTAssertFalse(komiicFields.contains(.engagementCount))
        XCTAssertTrue(komiicFields.contains(.author))
        XCTAssertTrue(komiicFields.contains(.chapterCount))

        let inferredFields = ComicListDisplayPreferences.supportedDisplayFields(
            for: "custom_unknown_source",
            scriptText: "return { subTitle: 'sub', author: 'a', tags: ['t'], commentCount: 12 }"
        )
        XCTAssertEqual(
            inferredFields,
            [.subtitle, .tags, .author, .commentsCount, .attributes]
        )
    }

    @MainActor
    func testSettingsShowHelperCaptionsAndPerSourceSupportedFieldsPersistence() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let suiteName = "venera.wave5.settings.test.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let appVM = try await makeAppViewModel(in: dir, suiteName: suiteName)
        let settings = appVM.settingsViewModel

        // Helper captions default to true and persist across instances.
        XCTAssertTrue(settings.showHelperCaptions)
        XCTAssertTrue(appVM.showHelperCaptions)

        settings.setShowHelperCaptions(false)
        XCTAssertFalse(settings.showHelperCaptions)
        XCTAssertFalse(appVM.showHelperCaptions)

        let reloadedSettings = SettingsViewModel(
            sourceManager: appVM.sourceManager,
            networkClient: appVM.networkClient,
            imageCache: appVM.imageCache,
            lanServer: LANCompanionServer(sourceManager: appVM.sourceManager, cookieStore: appVM.cookieStore),
            userDefaultsSuiteName: suiteName
        )
        XCTAssertFalse(reloadedSettings.showHelperCaptions)

        // Setting per-source fields filters out fields unsupported by that source.
        settings.setListDisplayFields([.author, .pageCount, .chapterCount], for: "komiic")
        XCTAssertEqual(settings.listDisplayFields(for: "komiic"), [.author, .chapterCount])
        XCTAssertFalse(settings.supportedListDisplayFields(for: nil).contains(.sourceName))
    }

    @MainActor
    func testSearchViewModelDynamicSourceToggleAndTagModePreservation() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let suiteName = "venera.wave5.search.test.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let alphaJS = """
        class AlphaSearchSource extends ComicSource {
            name = "Alpha"
            key = "alpha"
            version = "1.0.0"
            minAppVersion = "1.0.0"

            search = {
                load: async (keyword, options, page) => ({
                    comics: [
                        new Comic({
                            id: "a1",
                            title: `Alpha:${keyword}`,
                            cover: "https://example.com/a.jpg"
                        })
                    ],
                    maxPage: 1
                })
            }
        }
        """

        let betaJS = """
        class BetaSearchSource extends ComicSource {
            name = "Beta"
            key = "beta"
            version = "1.0.0"
            minAppVersion = "1.0.0"

            search = {
                load: async (keyword, options, page) => ({
                    comics: [
                        new Comic({
                            id: "b1",
                            title: `Beta:${keyword}`,
                            cover: "https://example.com/b.jpg"
                        })
                    ],
                    maxPage: 1
                })
            }

            category = {
                title: "Beta",
                parts: [
                    {
                        name: "Tag",
                        type: "fixed",
                        categories: ["romance"],
                        itemType: "category",
                        categoryParams: ["r1"]
                    }
                ],
                enableRankingPage: false
            }

            categoryComics = {
                load: async (category, param, options, page) => ({
                    comics: [
                        new Comic({
                            id: "bt1",
                            title: `BetaTag:${category}`,
                            cover: "https://example.com/bt.jpg"
                        })
                    ],
                    maxPage: 1
                })
            }
        }
        """

        let appVM = try await makeAppViewModel(
            in: dir,
            suiteName: suiteName,
            scripts: [("alpha.js", alphaJS), ("beta.js", betaJS)]
        )
        let searchVM = appVM.searchViewModel

        await searchVM.search(keyword: "hero")
        XCTAssertEqual(searchVM.groups.map(\.sourceKey), ["alpha", "beta"])
        XCTAssertEqual(searchVM.groups.first(where: { $0.sourceKey == "beta" })?.comics.first?.title, "Beta:hero")

        // Deselecting beta immediately removes its group while leaving alpha intact.
        searchVM.toggleSourceSelection("beta")
        XCTAssertEqual(searchVM.selectedSourceKeys, ["alpha"])
        XCTAssertEqual(searchVM.groups.map(\.sourceKey), ["alpha"])

        // Attempting to deselect the last remaining source is ignored.
        searchVM.toggleSourceSelection("alpha")
        XCTAssertEqual(searchVM.selectedSourceKeys, ["alpha"])
        XCTAssertEqual(searchVM.groups.map(\.sourceKey), ["alpha"])

        // Re-selecting beta triggers a live search for beta without disturbing alpha.
        searchVM.toggleSourceSelection("beta")
        XCTAssertEqual(searchVM.selectedSourceKeys, ["alpha", "beta"])
        for _ in 0..<40 where searchVM.isSearching {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertFalse(searchVM.isSearching)
        XCTAssertEqual(searchVM.groups.map(\.sourceKey), ["alpha", "beta"])
        XCTAssertEqual(searchVM.groups.first(where: { $0.sourceKey == "beta" })?.comics.first?.title, "Beta:hero")

        // Verify tag-mode search metadata is preserved across selectAllSources().
        searchVM.toggleSourceSelection("beta")
        await searchVM.search(keyword: "romance", tagPriority: "romance")
        XCTAssertEqual(searchVM.groups.map(\.sourceKey), ["alpha"])

        searchVM.selectAllSources()
        for _ in 0..<40 where searchVM.isSearching {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertFalse(searchVM.isSearching)
        XCTAssertEqual(searchVM.groups.first(where: { $0.sourceKey == "beta" })?.comics.first?.title, "BetaTag:romance")
    }

    @MainActor
    func testHistoryViewModelFiltersDisabledSourcesWithoutDeletingRecords() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let suiteName = "venera.wave5.history.test.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let srcA = """
        class HistorySourceA extends ComicSource {
            name = "Source A"
            key = "src_a"
            version = "1.0.0"
            minAppVersion = "1.0.0"
        }
        """
        let srcB = """
        class HistorySourceB extends ComicSource {
            name = "Source B"
            key = "src_b"
            version = "1.0.0"
            minAppVersion = "1.0.0"
        }
        """

        let appVM = try await makeAppViewModel(
            in: dir,
            suiteName: suiteName,
            scripts: [("src_a.js", srcA), ("src_b.js", srcB)]
        )

        _ = try await appVM.historyStore.recordProgress(
            comicId: "cA",
            sourceKey: "src_a",
            title: "Comic A",
            cover: "https://example.com/a.jpg",
            chapterIndex: 1,
            pageIndex: 2
        )
        _ = try await appVM.historyStore.recordProgress(
            comicId: "cB",
            sourceKey: "src_b",
            title: "Comic B",
            cover: "https://example.com/b.jpg",
            chapterIndex: 1,
            pageIndex: 3
        )

        await appVM.historyViewModel.load()
        XCTAssertEqual(appVM.historyViewModel.items.count, 2)
        XCTAssertEqual(appVM.historyViewModel.totalStoredCount, 2)
        XCTAssertEqual(appVM.historyViewModel.hiddenDisabledCount, 0)

        // Disabling src_b hides its entry in the ViewModel without deleting it from HistoryStore.
        try await appVM.sourceManager.setSourceEnabled(false, for: "src_b")
        await appVM.refreshSources()

        XCTAssertEqual(appVM.historyViewModel.items.map(\.comicId), ["cA"])
        XCTAssertEqual(appVM.historyViewModel.totalStoredCount, 2)
        XCTAssertEqual(appVM.historyViewModel.hiddenDisabledCount, 1)

        let storedAfterDisable = try await appVM.historyStore.allItems()
        XCTAssertEqual(storedAfterDisable.count, 2)

        // Re-enabling src_b restores visibility immediately.
        try await appVM.sourceManager.setSourceEnabled(true, for: "src_b")
        await appVM.refreshSources()

        XCTAssertEqual(appVM.historyViewModel.items.count, 2)
        XCTAssertEqual(appVM.historyViewModel.hiddenDisabledCount, 0)
    }

    @MainActor
    func testWave5ReadingModeLabelsDirectionTogglesAndPreviewCancellation() async throws {
        XCTAssertEqual(ReadingMode.webtoon.displayName, "纵向滚动")
        XCTAssertEqual(ScrollDirectionMode.traditional.displayName, "传统滚动")

        XCTAssertEqual(ReadingMode.leftToRight.compactArrowLabel, "单页 →")
        XCTAssertEqual(ReadingMode.rightToLeft.compactArrowLabel, "单页 ←")
        XCTAssertEqual(ReadingMode.doublePageLeftToRight.compactArrowLabel, "双页 →")
        XCTAssertEqual(ReadingMode.doublePageRightToLeft.compactArrowLabel, "双页 ←")
        XCTAssertEqual(ReadingMode.webtoon.compactArrowLabel, "纵向滚动")

        XCTAssertEqual(ReadingMode.leftToRight.togglingSinglePage(), .rightToLeft)
        XCTAssertEqual(ReadingMode.rightToLeft.togglingSinglePage(), .leftToRight)
        XCTAssertEqual(ReadingMode.rightToLeft.togglingDoublePage(), .doublePageRightToLeft)
        XCTAssertEqual(ReadingMode.doublePageRightToLeft.togglingDoublePage(), .doublePageLeftToRight)
        XCTAssertEqual(ReadingMode.doublePageRightToLeft.togglingSinglePage(), .rightToLeft)
        XCTAssertEqual(ReadingMode.webtoon.togglingSinglePage(), .leftToRight)
        XCTAssertEqual(ReadingMode.webtoon.togglingDoublePage(), .doublePageLeftToRight)

        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let suiteName = "venera.wave5.reader.test.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let pluginJS = """
        class MockReaderModeCancelSource extends ComicSource {
            name = "ReaderMode"
            key = "reader_mode_cancel"
            version = "1.0.0"
            minAppVersion = "1.0.0"

            comic = {
                loadInfo: async (id) => new ComicDetails({
                    title: "Mode Comic",
                    cover: "https://example.com/c.jpg",
                    chapters: { "ep1": "第1话" }
                }),
                loadEp: async (comicId, epId) => ({
                    images: [
                        "https://example.com/1.jpg",
                        "https://example.com/2.jpg",
                        "https://example.com/3.jpg",
                        "https://example.com/4.jpg"
                    ]
                })
            }
        }
        """

        let appVM = try await makeAppViewModel(
            in: dir,
            suiteName: suiteName,
            scripts: [("reader_mode_cancel.js", pluginJS)]
        )
        let vm = ReaderViewModel(
            sourceKey: "reader_mode_cancel",
            comicId: "c1",
            sourceManager: appVM.sourceManager,
            imageCache: appVM.imageCache,
            historyStore: appVM.historyStore,
            userDefaultsSuiteName: suiteName
        )
        await vm.start(initialChapterNumber: 1, initialPageNumber: 1)

        vm.beginTimelinePreview(initialPageIndex: 2)
        XCTAssertTrue(vm.isTimelinePreviewActive)
        XCTAssertEqual(vm.timelinePreviewPageIndex, 2)

        vm.setReadingMode(.doublePageLeftToRight)
        XCTAssertFalse(vm.isTimelinePreviewActive)
        XCTAssertEqual(vm.readingMode, .doublePageLeftToRight)
        XCTAssertEqual(vm.currentPageIndex, 0)

        await vm.cleanupOnDisappear()
    }

    @MainActor
    func testPerSourceCostAndRiskProfileAndGlobalFieldOnlyReset() async throws {
        // Komiic returns author & updatedAt directly in list APIs -> no extra detail / rate-limit badges.
        XCTAssertFalse(ComicListDisplayField.updatedAt.requiresDetailLookup(for: "komiic"))
        XCTAssertFalse(ComicListDisplayField.updatedAt.mayTriggerRateLimit(for: "komiic"))
        XCTAssertEqual(ComicListDisplayField.updatedAt.costBadgeText(for: "komiic"), "列表直出")
        XCTAssertNil(ComicListDisplayField.updatedAt.riskBadgeText(for: "komiic"))

        // Chapter count still requires detail on Komiic.
        XCTAssertTrue(ComicListDisplayField.chapterCount.requiresDetailLookup(for: "komiic"))
        XCTAssertTrue(ComicListDisplayField.chapterCount.mayTriggerRateLimit(for: "komiic"))

        // Self-hosted NAS sources (lanraragi / komga / kavita) require detail for some fields, without anti-bot risk.
        XCTAssertTrue(ComicListDisplayField.pageCount.requiresDetailLookup(for: "lanraragi"))
        XCTAssertFalse(ComicListDisplayField.pageCount.mayTriggerRateLimit(for: "lanraragi"))
        XCTAssertNil(ComicListDisplayField.pageCount.riskBadgeText(for: "lanraragi"))

        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let suiteName = "venera.wave6.resetfields.test.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let appVM = try await makeAppViewModel(in: dir, suiteName: suiteName)
        let settings = appVM.settingsViewModel

        settings.setListColumnsPerRow(7)
        settings.setListDisplayFields([.author, .tags, .descriptionOrLatest])
        settings.resetGlobalListDisplayFields()

        XCTAssertEqual(settings.listColumnsPerRow, 7)
        XCTAssertEqual(settings.listDisplayFields, ComicListDisplayPreferences.defaultDisplayFields)
    }
}
