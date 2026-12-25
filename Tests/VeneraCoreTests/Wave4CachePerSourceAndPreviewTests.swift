import XCTest
@testable import VeneraCore

private actor Wave4TestHTTPTransport: JSHTTPTransport {
    func sendRequest(_ request: JSHTTPRequest) async throws -> JSHTTPResponse {
        JSHTTPResponse(statusCode: 200, headers: [:], bodyText: "{}")
    }
}

final class Wave4CachePerSourceAndPreviewTests: XCTestCase {
    private static func repoInitJSURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources/init.js")
    }

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("venera-wave4-tests-\(UUID().uuidString)", isDirectory: true)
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
            httpTransport: Wave4TestHTTPTransport()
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

    func testComicListDisplayFieldCostAndRateLimitRiskMetadata() {
        for field in ComicListDisplayField.allCases {
            XCTAssertEqual(field.isZeroCostListField, !field.requiresDetailLookup)
            XCTAssertEqual(field.mayTriggerRateLimit, field.requiresDetailLookup)
            if field.requiresDetailLookup {
                XCTAssertEqual(field.costBadgeText, "需额外加载详情")
                XCTAssertEqual(field.riskBadgeText, "可能触发风控")
            } else {
                XCTAssertEqual(field.costBadgeText, "列表直出")
                XCTAssertNil(field.riskBadgeText)
            }
            XCTAssertFalse(field.detailLoadRiskDescription.isEmpty)
        }
    }

    @MainActor
    func testPerSourceListDisplayFieldOverridesAndPersistence() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let suiteName = "venera.wave4.persource.test.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let appVM = try await makeAppViewModel(in: dir, suiteName: suiteName)
        let settings = appVM.settingsViewModel

        // Default global fields and uncustomized source fallback.
        XCTAssertEqual(settings.listDisplayFields(for: nil), [.subtitle, .tags])
        XCTAssertEqual(settings.listDisplayFields(for: "komiic"), [.subtitle, .tags])
        XCTAssertFalse(settings.hasCustomListDisplayFields(for: "komiic"))

        // Customize Komiic independently of global defaults and other sources.
        settings.setListDisplayFields([.author, .updatedAt, .chapterCount, .commentsCount], for: "komiic")
        XCTAssertTrue(settings.hasCustomListDisplayFields(for: "komiic"))
        XCTAssertEqual(settings.listDisplayFields(for: "komiic"), [.author, .updatedAt, .chapterCount])
        XCTAssertFalse(settings.canSelectMoreListDisplayFields(for: "komiic"))
        XCTAssertFalse(settings.toggleListDisplayField(.commentsCount, for: "komiic"))
        XCTAssertEqual(settings.listDisplayFields(for: nil), [.subtitle, .tags])
        XCTAssertEqual(appVM.listDisplayFields(for: "manhuagui"), [.subtitle, .tags])
        XCTAssertEqual(appVM.listDisplayFields(for: "komiic"), [.author, .updatedAt, .chapterCount])

        // Toggle off one field on customized source then verify persistence across re-init.
        XCTAssertTrue(settings.toggleListDisplayField(.updatedAt, for: "komiic"))
        XCTAssertTrue(settings.canSelectMoreListDisplayFields(for: "komiic"))

        let reloadedVM = try await makeAppViewModel(in: dir, suiteName: suiteName)
        XCTAssertTrue(reloadedVM.settingsViewModel.hasCustomListDisplayFields(for: "komiic"))
        XCTAssertEqual(reloadedVM.listDisplayFields(for: "komiic"), [.author, .chapterCount])
        XCTAssertEqual(reloadedVM.listDisplayFields(for: "jm"), [.subtitle, .tags])

        // Resetting a customized source falls back to current global defaults.
        reloadedVM.settingsViewModel.resetListDisplayFields(for: "komiic")
        XCTAssertFalse(reloadedVM.settingsViewModel.hasCustomListDisplayFields(for: "komiic"))
        XCTAssertEqual(reloadedVM.listDisplayFields(for: "komiic"), [.subtitle, .tags])
    }

    @MainActor
    func testImageCacheAutomaticCleanupExpirationLRUAndSettingsPersistence() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let suiteName = "venera.wave4.cache.test.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let cookieStore = CookieStore(storageURL: dir.appendingPathComponent("cookies.json"))
        let networkClient = NetworkClient(cookieStore: cookieStore)
        let manager = ComicSourceManager(
            sourcesDirectory: dir,
            initScriptURL: Self.repoInitJSURL(),
            httpTransport: Wave4TestHTTPTransport()
        )
        let cacheDir = dir.appendingPathComponent("cache", isDirectory: true)
        let imageCache = ImageCacheService(
            networkClient: networkClient,
            sourceManager: manager,
            cacheDirectory: cacheDir,
            maxDiskSizeMB: 16,
            autoCleanupEnabled: true,
            maxDiskAgeDays: 7
        )

        let fm = FileManager.default
        let now = Date()

        func writeCacheFile(name: String, byteCount: Int, ageSeconds: TimeInterval) throws -> URL {
            let url = cacheDir.appendingPathComponent(name)
            try Data(repeating: 0xAB, count: byteCount).write(to: url)
            try fm.setAttributes([.modificationDate: now.addingTimeInterval(-ageSeconds)], ofItemAtPath: url.path)
            return url
        }

        let expiredURL = try writeCacheFile(name: "expired_old", byteCount: 600, ageSeconds: 10 * 86_400)
        let olderFreshURL = try writeCacheFile(name: "fresh_older", byteCount: 600, ageSeconds: 2 * 86_400)
        let newerFreshURL = try writeCacheFile(name: "fresh_newer", byteCount: 600, ageSeconds: 60)

        // Expiration removes expired_old (10d > 7d), then LRU removes fresh_older so total (600) fits under 1000B.
        let report = await imageCache.pruneCache(maxBytes: 1_000, maxAgeDays: 7)
        XCTAssertEqual(report.removedFilesCount, 2)
        XCTAssertEqual(report.freedBytes, 1_200)
        XCTAssertEqual(report.remainingBytes, 600)
        XCTAssertFalse(fm.fileExists(atPath: expiredURL.path))
        XCTAssertFalse(fm.fileExists(atPath: olderFreshURL.path))
        XCTAssertTrue(fm.fileExists(atPath: newerFreshURL.path))

        // SettingsViewModel persistence for autoClearCacheEnabled and cacheMaxAgeDays.
        let historyStore = HistoryStore(storageURL: dir.appendingPathComponent("history.json"))
        let appVM = AppViewModel(
            cookieStore: cookieStore,
            networkClient: networkClient,
            sourceManager: manager,
            imageCache: imageCache,
            historyStore: historyStore,
            userDefaultsSuiteName: suiteName
        )
        XCTAssertTrue(appVM.settingsViewModel.autoClearCacheEnabled)
        XCTAssertEqual(appVM.settingsViewModel.cacheMaxAgeDays, 7)

        await appVM.settingsViewModel.setCacheMaxAgeDays(3)
        await appVM.settingsViewModel.setAutoClearCacheEnabled(false)

        // When autoCleanupEnabled == false, non-forced automatic cleanup skips pruning.
        let extraOldURL = try writeCacheFile(name: "skip_when_disabled", byteCount: 500, ageSeconds: 10 * 86_400)
        let skippedReport = await appVM.settingsViewModel.performAutomaticCacheCleanup(force: false)
        XCTAssertEqual(skippedReport.removedFilesCount, 0)
        XCTAssertTrue(fm.fileExists(atPath: extraOldURL.path))

        // Forced manual cleanup prunes the expired file cleanly.
        let forcedReport = await appVM.settingsViewModel.performAutomaticCacheCleanup(force: true)
        XCTAssertEqual(forcedReport.removedFilesCount, 1)
        XCTAssertFalse(fm.fileExists(atPath: extraOldURL.path))
        XCTAssertNotNil(appVM.settingsViewModel.formattedLastCacheCleanup)

        // Persisted auto-cleanup settings survive re-init.
        let reloadedSettings = SettingsViewModel(
            sourceManager: manager,
            networkClient: networkClient,
            imageCache: imageCache,
            lanServer: appVM.lanServer,
            userDefaultsSuiteName: suiteName
        )
        XCTAssertFalse(reloadedSettings.autoClearCacheEnabled)
        XCTAssertEqual(reloadedSettings.cacheMaxAgeDays, 3)
    }

    /// The persisted "last cleanup" time must only advance when a cleanup pass actually
    /// removes files. Launch-time / scene-reactivation no-op passes must not reset the
    /// displayed timestamp to the current time (user-reported bug).
    @MainActor
    func testLastCacheCleanupTimestampNotStampedByNoOpPasses() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let suiteName = "venera.wave4.lastcleanup.test.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let cookieStore = CookieStore(storageURL: dir.appendingPathComponent("cookies.json"))
        let networkClient = NetworkClient(cookieStore: cookieStore)
        let manager = ComicSourceManager(
            sourcesDirectory: dir,
            initScriptURL: Self.repoInitJSURL(),
            httpTransport: Wave4TestHTTPTransport()
        )
        let cacheDir = dir.appendingPathComponent("cache", isDirectory: true)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let imageCache = ImageCacheService(
            networkClient: networkClient,
            sourceManager: manager,
            cacheDirectory: cacheDir,
            maxDiskSizeMB: 16,
            autoCleanupEnabled: true,
            maxDiskAgeDays: 7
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
        let settings = appVM.settingsViewModel
        XCTAssertTrue(settings.autoClearCacheEnabled)
        XCTAssertNil(settings.lastCacheCleanupAt)

        // Empty cache directory: the automatic pass is a no-op and must not stamp.
        let noOpReport = await settings.performAutomaticCacheCleanup(force: false)
        XCTAssertEqual(noOpReport.removedFilesCount, 0)
        XCTAssertNil(settings.lastCacheCleanupAt)
        XCTAssertNil(settings.formattedLastCacheCleanup)

        // A pass that actually removes an expired file records the cleanup time.
        let expiredURL = cacheDir.appendingPathComponent("expired_old")
        try Data(repeating: 0xAB, count: 300).write(to: expiredURL)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-10 * 86_400)],
            ofItemAtPath: expiredURL.path
        )
        let report = await settings.performAutomaticCacheCleanup(force: false)
        XCTAssertEqual(report.removedFilesCount, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: expiredURL.path))
        let stampedAt = try XCTUnwrap(settings.lastCacheCleanupAt)
        XCTAssertNotNil(settings.formattedLastCacheCleanup)

        // A subsequent no-op pass must keep the recorded time (not float to "now").
        _ = await settings.performAutomaticCacheCleanup(force: false)
        XCTAssertEqual(settings.lastCacheCleanupAt, stampedAt)

        // The recorded time persists across re-init.
        let reloadedSettings = SettingsViewModel(
            sourceManager: manager,
            networkClient: networkClient,
            imageCache: imageCache,
            lanServer: appVM.lanServer,
            userDefaultsSuiteName: suiteName
        )
        // Persisted as `timeIntervalSince1970` and restored via `Date(timeIntervalSince1970:)`,
        // so compare with a tolerance instead of exact `Date` equality (FP round-trip may drop 1 ULP).
        XCTAssertEqual(
            reloadedSettings.lastCacheCleanupAt?.timeIntervalSince1970 ?? .nan,
            stampedAt.timeIntervalSince1970,
            accuracy: 0.001
        )
    }

    @MainActor
    func testReaderTimelinePreviewAndMidChapterWebtoonSwitch() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let suiteName = "venera.wave4.readerpreview.test.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let pluginJS = """
        class MockReaderPreviewSource extends ComicSource {
            name = "ReaderPreview"
            key = "reader_preview"
            version = "1.0.0"
            minAppVersion = "1.0.0"

            comic = {
                loadInfo: async (id) => new ComicDetails({
                    title: "Preview Comic",
                    cover: "https://example.com/c.jpg",
                    chapters: { "ep1": "第1话" }
                }),
                loadEp: async (comicId, epId) => ({
                    images: [
                        "https://example.com/1.jpg",
                        "https://example.com/2.jpg",
                        "https://example.com/3.jpg",
                        "https://example.com/4.jpg",
                        "https://example.com/5.jpg",
                        "https://example.com/6.jpg",
                        "https://example.com/7.jpg",
                        "https://example.com/8.jpg"
                    ]
                })
            }
        }
        """

        let appVM = try await makeAppViewModel(
            in: dir,
            suiteName: suiteName,
            scripts: [("reader_preview.js", pluginJS)]
        )
        let vm = ReaderViewModel(
            sourceKey: "reader_preview",
            comicId: "c1",
            sourceManager: appVM.sourceManager,
            imageCache: appVM.imageCache,
            historyStore: appVM.historyStore,
            userDefaultsSuiteName: suiteName
        )
        await vm.start(initialChapterNumber: 1, initialPageNumber: 1)
        XCTAssertEqual(vm.pages.count, 8)
        XCTAssertFalse(vm.isArcTimelinePreviewEnabled)

        // Persist timeline preview preference.
        vm.setArcTimelinePreviewEnabled(true)
        XCTAssertTrue(vm.isArcTimelinePreviewEnabled)

        // Disabling the jog wheel cascades to the preview preference and cancels an active preview.
        vm.beginTimelinePreview(initialPageIndex: 1)
        XCTAssertTrue(vm.isTimelinePreviewActive)
        vm.setJogWheelEnabled(false)
        XCTAssertFalse(vm.isJogWheelEnabled)
        XCTAssertFalse(vm.isArcTimelinePreviewEnabled)
        XCTAssertFalse(vm.isTimelinePreviewActive)
        let cascadeDefaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        XCTAssertFalse(cascadeDefaults.bool(forKey: ReaderPreferenceKeys.jogWheelEnabled))
        XCTAssertFalse(cascadeDefaults.bool(forKey: ReaderPreferenceKeys.arcTimelinePreviewEnabled))
        vm.setJogWheelEnabled(true)
        vm.setArcTimelinePreviewEnabled(true)

        // Scrubbing preview keeps currentPageIndex stationary until confirmed.
        vm.jumpToPage(2)
        XCTAssertEqual(vm.currentPageIndex, 2)

        vm.beginTimelinePreview(initialPageIndex: 3)
        XCTAssertTrue(vm.isTimelinePreviewActive)
        XCTAssertEqual(vm.timelinePreviewPageIndex, 3)
        XCTAssertEqual(vm.currentPageIndex, 2)

        vm.stepTimelinePreview(by: 2)
        XCTAssertEqual(vm.timelinePreviewPageIndex, 5)
        XCTAssertEqual(vm.previewDisplayPageNumber, 6)
        XCTAssertEqual(vm.currentPageIndex, 2)

        // Cancelling preview discards target and preserves main reader page.
        vm.cancelTimelinePreview()
        XCTAssertFalse(vm.isTimelinePreviewActive)
        XCTAssertEqual(vm.currentPageIndex, 2)
        XCTAssertEqual(vm.timelinePreviewPageIndex, 2)

        // Confirming preview commits the jump and emits webtoonJumpRequest in webtoon mode.
        vm.setReadingMode(.webtoon)
        XCTAssertEqual(vm.webtoonJumpRequest?.pageIndex, 2)

        vm.beginTimelinePreview(initialPageIndex: 2)
        vm.updateTimelinePreviewPage(6)
        vm.confirmTimelinePreviewJump()
        XCTAssertFalse(vm.isTimelinePreviewActive)
        XCTAssertEqual(vm.currentPageIndex, 6)
        XCTAssertEqual(vm.webtoonJumpRequest?.pageIndex, 6)

        // Reloading a chapter while in webtoon mode emits webtoonJumpRequest even for page 0.
        await vm.loadChapter(at: 0, initialPageIndex: 0)
        XCTAssertEqual(vm.webtoonJumpRequest?.pageIndex, 0)

        await vm.cleanupOnDisappear()

        let reloadedVM = ReaderViewModel(
            sourceKey: "reader_preview",
            comicId: "c1",
            sourceManager: appVM.sourceManager,
            imageCache: appVM.imageCache,
            historyStore: appVM.historyStore,
            userDefaultsSuiteName: suiteName
        )
        XCTAssertTrue(reloadedVM.isArcTimelinePreviewEnabled)
    }
}
