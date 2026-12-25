import XCTest
#if canImport(CryptoKit)
import CryptoKit
#endif
@testable import VeneraCore

private actor Wave7TestHTTPTransport: JSHTTPTransport {
    func sendRequest(_ request: JSHTTPRequest) async throws -> JSHTTPResponse {
        JSHTTPResponse(statusCode: 200, headers: [:], bodyText: "{}")
    }
}

final class Wave7ProxyCacheAndReaderModeTests: XCTestCase {
    private static func repoInitJSURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources/init.js")
    }

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("venera-wave7-tests-\(UUID().uuidString)", isDirectory: true)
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
            httpTransport: Wave7TestHTTPTransport()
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

    func testGlobalProxyConfigurationValidationAndConnectionProxyDictionary() {
        let defaults = GlobalProxyConfiguration()
        XCTAssertFalse(defaults.isEnabled)
        XCTAssertEqual(defaults.type, .http)
        XCTAssertEqual(defaults.port, 7890)
        XCTAssertFalse(defaults.isValidEndpoint)
        XCTAssertFalse(defaults.isEffectivelyActive)
        XCTAssertEqual(defaults.summaryText, "已关闭")
        XCTAssertNil(NetworkClient.buildConnectionProxyDictionary(from: defaults))

        let invalidPort = GlobalProxyConfiguration(isEnabled: true, type: .http, host: "127.0.0.1", port: 70000)
        XCTAssertFalse(invalidPort.isValidEndpoint)
        XCTAssertNil(NetworkClient.buildConnectionProxyDictionary(from: invalidPort))

        let httpConfig = GlobalProxyConfiguration(
            isEnabled: true,
            type: .http,
            host: " 192.168.1.10 ",
            port: 7890,
            username: " alice ",
            password: "secret"
        )
        XCTAssertTrue(httpConfig.isValidEndpoint)
        XCTAssertTrue(httpConfig.isEffectivelyActive)
        XCTAssertEqual(httpConfig.summaryText, "HTTP / HTTPS · 192.168.1.10:7890")

        let httpDict = NetworkClient.buildConnectionProxyDictionary(from: httpConfig)
        XCTAssertEqual(httpDict?["HTTPEnable"] as? Int, 1)
        XCTAssertEqual(httpDict?["HTTPProxy"] as? String, "192.168.1.10")
        XCTAssertEqual(httpDict?["HTTPPort"] as? Int, 7890)
        XCTAssertEqual(httpDict?["HTTPSEnable"] as? Int, 1)
        XCTAssertEqual(httpDict?["HTTPSProxy"] as? String, "192.168.1.10")
        XCTAssertEqual(httpDict?["HTTPSPort"] as? Int, 7890)
        XCTAssertEqual(httpDict?["HTTPUser"] as? String, "alice")
        XCTAssertEqual(httpDict?["HTTPPassword"] as? String, "secret")

        let socksConfig = GlobalProxyConfiguration(
            isEnabled: true,
            type: .socks5,
            host: "10.0.0.5",
            port: 1080,
            username: "bob",
            password: "pw"
        )
        let socksDict = NetworkClient.buildConnectionProxyDictionary(from: socksConfig)
        XCTAssertEqual(socksDict?["SOCKSEnable"] as? Int, 1)
        XCTAssertEqual(socksDict?["SOCKSProxy"] as? String, "10.0.0.5")
        XCTAssertEqual(socksDict?["SOCKSPort"] as? Int, 1080)
        XCTAssertEqual(socksDict?["SOCKSUser"] as? String, "bob")
        XCTAssertEqual(socksDict?["SOCKSPassword"] as? String, "pw")
    }

    @MainActor
    func testPerSourceProxyPoliciesAndSettingsPersistence() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let suiteName = "venera.wave7.proxy.test.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let appVM = try await makeAppViewModel(in: dir, suiteName: suiteName)
        let settings = appVM.settingsViewModel

        // Unconfigured host never activates proxy even with .proxied policy.
        settings.setProxyPolicy(.proxied, for: "komiic")
        XCTAssertFalse(appVM.isProxyActive(for: "komiic"))
        XCTAssertEqual(settings.effectiveProxyStatusText(for: "komiic"), "使用代理（需先配置全局服务器）")

        // Configure server endpoint with global OFF: .followGlobal & .direct stay direct, .proxied uses proxy.
        settings.setProxyEndpoint(host: "192.168.1.20", port: 7890)
        settings.setProxyType(.socks5)
        settings.setProxyCredentials(username: "u", password: "p")
        settings.setProxyPolicy(.direct, for: "jm")

        XCTAssertFalse(appVM.isProxyActive(for: nil))
        XCTAssertFalse(appVM.isProxyActive(for: "picacg")) // followGlobal while global is OFF
        XCTAssertFalse(appVM.isProxyActive(for: "jm"))     // direct
        XCTAssertTrue(appVM.isProxyActive(for: "komiic"))  // explicit .proxied

        // Enable global proxy: .followGlobal becomes active while .direct stays bypassed.
        settings.setProxyEnabled(true)
        XCTAssertTrue(appVM.isProxyActive(for: nil))
        XCTAssertTrue(appVM.isProxyActive(for: "picacg"))
        XCTAssertFalse(appVM.isProxyActive(for: "jm"))
        XCTAssertTrue(appVM.isProxyActive(for: "komiic"))
        XCTAssertEqual(settings.effectiveProxyStatusText(for: "jm"), "直连（不使用代理）")

        // Reload SettingsViewModel and verify NetworkClient receives persisted proxy & policies.
        let reloadedNetworkClient = NetworkClient(cookieStore: appVM.cookieStore)
        let reloadedSettings = SettingsViewModel(
            sourceManager: appVM.sourceManager,
            networkClient: reloadedNetworkClient,
            imageCache: appVM.imageCache,
            lanServer: appVM.lanServer,
            userDefaultsSuiteName: suiteName
        )
        XCTAssertTrue(reloadedSettings.proxyConfig.isEnabled)
        XCTAssertEqual(reloadedSettings.proxyConfig.type, .socks5)
        XCTAssertEqual(reloadedSettings.proxyConfig.host, "192.168.1.20")
        XCTAssertEqual(reloadedSettings.proxyConfig.port, 7890)
        XCTAssertEqual(reloadedSettings.proxyPolicy(for: "komiic"), .proxied)
        XCTAssertEqual(reloadedSettings.proxyPolicy(for: "jm"), .direct)
        XCTAssertTrue(reloadedNetworkClient.shouldUseProxy(for: "picacg"))
        XCTAssertFalse(reloadedNetworkClient.shouldUseProxy(for: "jm"))
        XCTAssertTrue(reloadedNetworkClient.shouldUseProxy(for: "komiic"))

        reloadedSettings.resetProxyConfig()
        XCTAssertFalse(reloadedSettings.proxyConfig.isEnabled)
        XCTAssertEqual(reloadedSettings.proxyConfig.host, "")
        XCTAssertEqual(reloadedSettings.proxyConfig.port, 7890)
    }

    @MainActor
    func testSettingsResetGlobalListDisplayFieldsPreservesPerSourceOverrides() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let suiteName = "venera.wave7.listreset.test.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let appVM = try await makeAppViewModel(in: dir, suiteName: suiteName)
        let settings = appVM.settingsViewModel

        settings.setListDisplayFields([.updatedAt], for: nil)
        settings.setListDisplayFields([.author, .chapterCount], for: "komiic")
        XCTAssertEqual(settings.listDisplayFields(for: nil), [.updatedAt])
        XCTAssertEqual(settings.listDisplayFields(for: "komiic"), [.author, .chapterCount])

        settings.resetGlobalListDisplayFields()
        XCTAssertEqual(settings.listDisplayFields(for: nil), ComicListDisplayPreferences.defaultDisplayFields)
        XCTAssertTrue(settings.hasCustomListDisplayFields(for: "komiic"))
        XCTAssertEqual(settings.listDisplayFields(for: "komiic"), [.author, .chapterCount])

        settings.resetAllPerSourceListDisplayFields()
        XCTAssertFalse(settings.hasCustomListDisplayFields(for: "komiic"))
        XCTAssertEqual(settings.listDisplayFields(for: "komiic"), ComicListDisplayPreferences.defaultDisplayFields)
    }

    @MainActor
    func testImageCacheBinaryMiBConsistencyAndStrictCeilingWithActiveMarkers() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let suiteName = "venera.wave7.cache.test.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let appVM = try await makeAppViewModel(in: dir, suiteName: suiteName)
        let settings = appVM.settingsViewModel

        // Display units must match binary MiB ceiling (`maxCacheSizeMB * 1024 * 1024`).
        await settings.setMaxCacheSizeMB(256)
        settings.cacheUsageBytes = 256 * 1024 * 1024
        XCTAssertEqual(settings.maxCacheSizeBytes, 256 * 1024 * 1024)
        // ByteCountFormatter separates value and unit with a locale-dependent space
        // (U+0020, U+00A0, U+2006, U+2009 or U+202F); normalize before comparing.
        let normalizedUsage = settings.formattedCacheUsage
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "\u{2006}", with: " ")
            .replacingOccurrences(of: "\u{2009}", with: " ")
            .replacingOccurrences(of: "\u{202F}", with: " ")
        XCTAssertEqual(normalizedUsage, "256 MB")

        let cacheDir = dir.appendingPathComponent("isolated-cache", isDirectory: true)
        let cache = ImageCacheService(
            networkClient: appVM.networkClient,
            sourceManager: appVM.sourceManager,
            cacheDirectory: cacheDir,
            maxDiskSizeMB: 16,
            autoCleanupEnabled: true,
            maxDiskAgeDays: 7
        )

        // Seed 9 x 2 MiB active reader pages (18 MiB > 16 MiB ceiling) and touch them via loadPageImageData
        // so all 9 files carry active recent reader timestamps.
        let chunk = Data(repeating: 0x5A, count: 2 * 1024 * 1024)
        let baseDate = Date(timeIntervalSinceNow: -3600)
        for index in 0..<9 {
            let key = ImageCacheService.pageCacheKey(
                imageKey: "img-\(index)",
                sourceKey: "src",
                comicId: "c1",
                episodeId: "ep1"
            )
            let fileName: String = {
                #if canImport(CryptoKit)
                let digest = SHA256.hash(data: Data(key.utf8))
                return digest.map { String(format: "%02x", $0) }.joined()
                #else
                return "file-\(index)"
                #endif
            }()
            let fileURL = cacheDir.appendingPathComponent(fileName, isDirectory: false)
            try chunk.write(to: fileURL, options: [.atomic])
            try FileManager.default.setAttributes(
                [.modificationDate: baseDate.addingTimeInterval(TimeInterval(index))],
                ofItemAtPath: fileURL.path
            )
            _ = try await cache.loadPageImageData(
                imageKey: "img-\(index)",
                sourceKey: "src",
                comicId: "c1",
                episodeId: "ep1"
            )
        }

        let ceilingBytes: Int64 = 16 * 1024 * 1024
        let report = await cache.performAutomaticCleanupIfNeeded(force: false)
        XCTAssertLessThanOrEqual(report.remainingBytes, ceilingBytes)
        let diskBytes = await cache.currentDiskUsageBytes()
        XCTAssertLessThanOrEqual(diskBytes, ceilingBytes)
    }

    @MainActor
    func testWave7ReaderModeCategoriesPagedDirectionAndWidthAdjustment() async throws {
        XCTAssertEqual(ReaderModeCategory.singlePage.displayName, "单页阅读")
        XCTAssertEqual(ReaderModeCategory.doublePageLeftToRight.displayName, "左右双页")
        XCTAssertEqual(ReaderModeCategory.doublePageRightToLeft.displayName, "右左双页")
        XCTAssertEqual(ReaderModeCategory.webtoon.displayName, "纵向滚动")

        XCTAssertTrue(ReaderModeCategory.singlePage.supportsPageWidthAdjustment)
        XCTAssertFalse(ReaderModeCategory.doublePageLeftToRight.supportsPageWidthAdjustment)
        XCTAssertFalse(ReaderModeCategory.doublePageRightToLeft.supportsPageWidthAdjustment)
        XCTAssertTrue(ReaderModeCategory.webtoon.supportsPageWidthAdjustment)

        XCTAssertEqual(PagedDirectionMode.resolve(storedRaw: nil, fallbackMode: .rightToLeft), .rightToLeft)
        XCTAssertEqual(PagedDirectionMode.resolve(storedRaw: "leftToRight", fallbackMode: .rightToLeft), .leftToRight)

        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let suiteName = "venera.wave7.reader.test.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let appVM = try await makeAppViewModel(in: dir, suiteName: suiteName)
        let vm = ReaderViewModel(
            sourceKey: "none",
            comicId: "c1",
            sourceManager: appVM.sourceManager,
            imageCache: appVM.imageCache,
            historyStore: appVM.historyStore,
            userDefaultsSuiteName: suiteName
        )

        // Switching to 左右双页 defaults pagedDirection to LTR; overriding direction keeps spread order LTR.
        vm.selectModeCategory(.doublePageLeftToRight)
        XCTAssertEqual(vm.readingMode, .doublePageLeftToRight)
        XCTAssertFalse(vm.readingMode.isSpreadRightToLeft)
        XCTAssertEqual(vm.pagedDirection, .leftToRight)
        XCTAssertFalse(vm.supportsPageWidthAdjustment)

        vm.setPagedDirection(.rightToLeft)
        XCTAssertEqual(vm.pagedDirection, .rightToLeft)
        XCTAssertTrue(vm.isPagedTurnRightToLeft)
        XCTAssertEqual(vm.readingMode, .doublePageLeftToRight)
        XCTAssertFalse(vm.readingMode.isSpreadRightToLeft)

        // Switching to 单页阅读 carries the chosen pagedDirection (.rightToLeft) and enables width adjustment.
        vm.selectModeCategory(.singlePage)
        XCTAssertEqual(vm.readingMode, .rightToLeft)
        XCTAssertTrue(vm.supportsPageWidthAdjustment)

        let reloadedVM = ReaderViewModel(
            sourceKey: "none",
            comicId: "c1",
            sourceManager: appVM.sourceManager,
            imageCache: appVM.imageCache,
            historyStore: appVM.historyStore,
            userDefaultsSuiteName: suiteName
        )
        XCTAssertEqual(reloadedVM.readingMode, .rightToLeft)
        XCTAssertEqual(reloadedVM.pagedDirection, .rightToLeft)
    }
}
