import XCTest
@testable import VeneraCore

/// `Thread.isMainThread` and `Thread.current` are both unavailable from async
/// contexts under Swift 6, so the recorder calls this synchronous helper instead.
private func isRunningOnMainThread() -> Bool {
    Thread.isMainThread
}

/// WP-06 tests: settings-page disk I/O must stay off the main actor, and history
/// metadata refreshes must collapse N full-file rewrites into at most one write.
/// All disk/network boundaries are faked; no real comic site is contacted.
final class StoragePerformanceWP06Tests: XCTestCase {

    // MARK: - Fakes

    /// Counts persistence writes and records whether a script "read" happened on
    /// the main thread. `load` can be gated so a stale computation can be held back
    /// while a newer source list is installed.
    private actor ScriptReadRecorder {
        private(set) var invocations: [(path: String, onMainThread: Bool)] = []
        private let scripts: [String: String]
        private let gatedPaths: Set<String>
        private var releasedPaths: Set<String> = []
        private var pathWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]
        private var countWaiters: [CheckedContinuation<Void, Never>] = []
        private var gateWaiters: [String: CheckedContinuation<Void, Never>] = [:]

        init(scripts: [String: String] = [:], gatedPaths: Set<String> = []) {
            self.scripts = scripts
            self.gatedPaths = gatedPaths
        }

        func load(_ path: String) async -> String? {
            // `Thread.isMainThread` (the class property) is unavailable from async
            // contexts under Swift 6; go through the synchronous helper above.
            invocations.append((path, isRunningOnMainThread()))
            let waitersForPath = pathWaiters.removeValue(forKey: path) ?? []
            for waiter in waitersForPath { waiter.resume() }
            let waitersForCount = countWaiters
            countWaiters.removeAll()
            for waiter in waitersForCount { waiter.resume() }

            if gatedPaths.contains(path), !releasedPaths.contains(path) {
                await withCheckedContinuation { gateWaiters[path] = $0 }
            }
            return scripts[path]
        }

        func release(_ path: String) {
            releasedPaths.insert(path)
            gateWaiters.removeValue(forKey: path)?.resume()
        }

        var recordedInvocations: [(path: String, onMainThread: Bool)] { invocations }

        func waitUntilInvoked(_ path: String) async {
            while !invocations.contains(where: { $0.path == path }) {
                await withCheckedContinuation { pathWaiters[path, default: []].append($0) }
            }
        }

        func waitUntilInvocationCount(_ count: Int) async {
            while invocations.count < count {
                await withCheckedContinuation { countWaiters.append($0) }
            }
        }
    }

    private actor CountingHistoryBackend: HistoryStorageBackend {
        private(set) var stored: [HistoryItem] = []
        private(set) var saveCount = 0

        func load() async throws -> [HistoryItem] { stored }

        func save(_ items: [HistoryItem]) async throws {
            stored = items
            saveCount += 1
        }

        func resetSaveCount() { saveCount = 0 }
    }

    // MARK: - Helpers

    @MainActor
    private func makeSettings(
        suiteName: String,
        scripts: [String: String],
        gatedPaths: Set<String> = []
    ) throws -> (SettingsViewModel, ScriptReadRecorder, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("venera-wp06-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let sourceManager = ComicSourceManager(sourcesDirectory: dir, initScript: "")
        let networkClient = NetworkClient()
        let imageCache = ImageCacheService(
            networkClient: networkClient,
            sourceManager: sourceManager,
            cacheDirectory: dir.appendingPathComponent("cache", isDirectory: true)
        )
        let lanServer = LANCompanionServer(sourceManager: sourceManager, cookieStore: CookieStore())
        let recorder = ScriptReadRecorder(scripts: scripts, gatedPaths: gatedPaths)
        let settings = SettingsViewModel(
            sourceManager: sourceManager,
            networkClient: networkClient,
            imageCache: imageCache,
            lanServer: lanServer,
            userDefaultsSuiteName: suiteName,
            scriptTextLoader: { path in await recorder.load(path) }
        )
        return (settings, recorder, dir)
    }

    private func descriptor(key: String, filePath: String) -> ComicSourceDescriptor {
        ComicSourceDescriptor(key: key, name: key, version: "1.0.0", filePath: filePath)
    }

    // MARK: - Settings I/O

    @MainActor
    func testSupportedFieldsCacheMissNeverReadsFromDisk() async throws {
        let suiteName = "venera.wp06.fields.test.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        let (settings, recorder, dir) = try makeSettings(suiteName: suiteName, scripts: [:])

        // A cache miss happens on the SwiftUI body evaluation stack. It must not fall
        // back to a synchronous `String(contentsOfFile:)` call.
        XCTAssertEqual(settings.supportedListDisplayFields(for: "unknown_source"), ComicListDisplayField.selectableCases)

        let invocations = await recorder.recordedInvocations
        XCTAssertTrue(invocations.isEmpty)
        try? FileManager.default.removeItem(at: dir)
    }

    @MainActor
    func testUpdateSourcesDoesNotReadScriptsOnMainActor() async throws {
        let suiteName = "venera.wp06.syncread.test.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        let (settings, recorder, dir) = try makeSettings(
            suiteName: suiteName,
            scripts: ["a.js": "subTitle", "b.js": "author"]
        )
        defer { try? FileManager.default.removeItem(at: dir) }

        // Synchronous call path (the exact path AppViewModel.refreshSources uses).
        settings.updateSources(
            [descriptor(key: "ka", filePath: "a.js"), descriptor(key: "kb", filePath: "b.js")],
            loadErrors: [:]
        )

        let immediate = await recorder.recordedInvocations
        XCTAssertTrue(immediate.allSatisfy { !$0.onMainThread })

        await recorder.waitUntilInvocationCount(2)
        let invocations = await recorder.recordedInvocations
        XCTAssertEqual(invocations.count, 2)
        XCTAssertTrue(invocations.allSatisfy { !$0.onMainThread })

        // The safe defaults are installed synchronously; real values land off actor.
        for _ in 0..<100 where settings.supportedListDisplayFields(for: "ka") != [.subtitle] {
            await Task.yield()
        }
        XCTAssertEqual(settings.supportedListDisplayFields(for: "ka"), [.subtitle])
        XCTAssertEqual(settings.supportedListDisplayFields(for: "kb"), [.author])
    }

    @MainActor
    func testStaleSupportedFieldsComputationDoesNotOverwriteNewSourceList() async throws {
        let suiteName = "venera.wp06.generation.test.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        let (settings, recorder, dir) = try makeSettings(
            suiteName: suiteName,
            scripts: ["a.js": "subTitle", "b.js": "author"],
            gatedPaths: ["a.js"]
        )
        defer { try? FileManager.default.removeItem(at: dir) }

        let sourceA = descriptor(key: "ka", filePath: "a.js")
        let sourceB = descriptor(key: "kb", filePath: "b.js")
        let expectedB: [ComicListDisplayField] = [.author]

        // First computation is parked inside the injected script read.
        settings.updateSources([sourceA], loadErrors: [:])
        await recorder.waitUntilInvoked("a.js")

        // A newer source list supersedes generation 1.
        settings.updateSources([sourceB], loadErrors: [:])
        var newerApplied = false
        for _ in 0..<100 {
            if settings.supportedListDisplayFields(for: "kb") == expectedB {
                newerApplied = true
                break
            }
            await Task.yield()
        }
        XCTAssertTrue(newerApplied)
        XCTAssertEqual(settings.supportedListDisplayFields(for: "kb"), expectedB)

        // Let the stale computation finish; it must be rejected by generation check.
        await recorder.release("a.js")
        for _ in 0..<100 where settings.supportedFieldsApplyAttempts < 2 {
            await Task.yield()
        }
        XCTAssertGreaterThanOrEqual(settings.supportedFieldsApplyAttempts, 2)
        XCTAssertEqual(settings.supportedListDisplayFields(for: "kb"), expectedB)
    }

    // MARK: - History batch writes

    func testBatchMetadataUpdateWritesAtMostOnceAndPreservesProgress() async throws {
        let backend = CountingHistoryBackend()
        let store = HistoryStore(backend: backend)
        let base = Date(timeIntervalSince1970: 1_700_000_000)

        for index in 0..<5 {
            let item = HistoryItem(
                comicId: "c\(index)",
                sourceKey: "src",
                title: "old\(index)",
                subtitle: "old-sub",
                cover: "old-cover",
                lastReadAt: base.addingTimeInterval(Double(index)),
                chapterIndex: index + 1,
                chapterId: "ch\(index)",
                chapterTitle: "CH\(index)",
                pageIndex: index + 2,
                groupIndex: index == 0 ? nil : 1,
                maxPage: 20,
                readEpisodes: ["1", "2"]
            )
            try await store.upsert(item)
        }

        await backend.resetSaveCount()
        let updates = (0..<5).map { index in
            HistoryMetadataUpdate(
                comicId: "c\(index)",
                sourceKey: "src",
                title: "new\(index)",
                subtitle: "author\(index)",
                cover: "new-cover\(index)"
            )
        }

        let applied = try await store.updateMetadataBatch(updates)
        XCTAssertEqual(applied.count, 5)
        let saveCount = await backend.saveCount
        XCTAssertEqual(saveCount, 1, "N metadata changes must collapse into one full-file write")

        let all = try await store.allItems()
        XCTAssertEqual(all.count, 5)
        for index in 0..<5 {
            let item = try XCTUnwrap(all.first { $0.comicId == "c\(index)" })
            XCTAssertEqual(item.title, "new\(index)")
            XCTAssertEqual(item.subtitle, "author\(index)")
            XCTAssertEqual(item.cover, "new-cover\(index)")
            XCTAssertEqual(item.chapterIndex, index + 1)
            XCTAssertEqual(item.chapterId, "ch\(index)")
            XCTAssertEqual(item.chapterTitle, "CH\(index)")
            XCTAssertEqual(item.pageIndex, index + 2)
            XCTAssertEqual(item.groupIndex, index == 0 ? nil : 1)
            XCTAssertEqual(item.maxPage, 20)
            XCTAssertEqual(item.readEpisodes, ["1", "2"])
        }

        // Re-applying identical metadata is a no-op and must not rewrite the file.
        await backend.resetSaveCount()
        _ = try await store.updateMetadataBatch(updates)
        let noOpSaveCount = await backend.saveCount
        XCTAssertEqual(noOpSaveCount, 0)
    }

    func testBatchMetadataUpdateIgnoresUnknownEntriesAndEmptyBatch() async throws {
        let backend = CountingHistoryBackend()
        let store = HistoryStore(backend: backend)
        try await store.upsert(
            HistoryItem(comicId: "known", sourceKey: "src", title: "before", cover: "cover")
        )
        await backend.resetSaveCount()

        let empty = try await store.updateMetadataBatch([])
        XCTAssertTrue(empty.isEmpty)

        let applied = try await store.updateMetadataBatch([
            HistoryMetadataUpdate(comicId: "missing", sourceKey: "src", title: "x", subtitle: nil, cover: "y"),
            HistoryMetadataUpdate(comicId: "known", sourceKey: "src", title: "after", subtitle: "s", cover: "c")
        ])
        XCTAssertEqual(applied.count, 1)

        let saveCount = await backend.saveCount
        XCTAssertEqual(saveCount, 1)
        // `XCTUnwrap` takes an autoclosure that cannot host an `await`, so resolve first.
        let found = try await store.find(comicId: "known", sourceKey: "src")
        let known = try XCTUnwrap(found)
        XCTAssertEqual(known.title, "after")
        XCTAssertEqual(known.subtitle, "s")
    }
}
