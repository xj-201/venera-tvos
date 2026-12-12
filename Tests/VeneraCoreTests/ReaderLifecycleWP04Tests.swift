import XCTest
@testable import VeneraCore

/// Counts backend writes so reader teardown can be asserted without touching the real history file.
/// Supports an optional one-shot gate to force a save to stay in flight while a second
/// caller arrives or the visible page advances.
private actor CountingHistoryBackend: HistoryStorageBackend {
    private(set) var saveCount = 0
    private(set) var savedItems: [HistoryItem] = []

    private var gateArmed = false
    private var gateContinuation: CheckedContinuation<Void, Never>?
    private var saveWaiters: [CheckedContinuation<Void, Never>] = []

    /// The next `save` will suspend until `releaseGate()` is called.
    func armGate() {
        gateArmed = true
    }

    func releaseGate() {
        let continuation = gateContinuation
        gateContinuation = nil
        continuation?.resume()
    }

    /// Suspends until at least `count` saves have been entered.
    func waitForSaveCount(_ count: Int) async {
        while saveCount < count {
            await withCheckedContinuation { continuation in
                saveWaiters.append(continuation)
            }
        }
    }

    func load() async throws -> [HistoryItem] {
        []
    }

    func save(_ items: [HistoryItem]) async throws {
        saveCount += 1
        savedItems = items
        let waiters = saveWaiters
        saveWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
        if gateArmed {
            gateArmed = false
            await withCheckedContinuation { continuation in
                gateContinuation = continuation
            }
        }
    }
}

final class ReaderLifecycleWP04Tests: XCTestCase {
    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("venera-wp04-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @MainActor
    private func makeViewModel(
        backend: CountingHistoryBackend,
        suiteName: String,
        directory: URL
    ) -> (ReaderViewModel, HistoryStore) {
        let sourceManager = ComicSourceManager(
            sourcesDirectory: directory.appendingPathComponent("sources", isDirectory: true)
        )
        let imageCache = ImageCacheService(
            networkClient: NetworkClient(),
            sourceManager: sourceManager,
            cacheDirectory: directory.appendingPathComponent("cache", isDirectory: true)
        )
        let historyStore = HistoryStore(backend: backend)
        let viewModel = ReaderViewModel(
            sourceKey: "wp04_src",
            comicId: "wp04_comic",
            comicTitle: "WP04 Comic",
            comicCover: "https://example.com/cover.jpg",
            sourceManager: sourceManager,
            imageCache: imageCache,
            historyStore: historyStore,
            userDefaultsSuiteName: suiteName
        )
        return (viewModel, historyStore)
    }

    @MainActor
    private func seedReadingState(on viewModel: ReaderViewModel) {
        viewModel.currentChapterContext = ReaderChapterContext(
            comicId: "wp04_comic",
            sourceKey: "wp04_src",
            comicTitle: "WP04 Comic",
            chapterId: "ch-1",
            chapterTitle: "Chapter 1",
            chapterNumber: 3,
            groupNumber: 2
        )
        viewModel.pages = (0..<5).map { index in
            ReaderPage(
                index: index,
                comicId: "wp04_comic",
                chapterId: "ch-1",
                imageKey: "img-\(index)"
            )
        }
        // 0-based index 1 => 1-based page 2 in history.
        viewModel.currentPageIndex = 1
    }

    /// A flush must write the newest chapter/page once; an unchanged progress must not
    /// trigger another full history write (HistoryStore.recordProgress always persists).
    @MainActor
    func testFlushProgressWritesLatestPageAndSkipsUnchangedProgress() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let suiteName = "venera.wp04.flush.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let backend = CountingHistoryBackend()
        let (viewModel, historyStore) = makeViewModel(backend: backend, suiteName: suiteName, directory: dir)
        seedReadingState(on: viewModel)

        await viewModel.flushProgress()
        let firstCount = await backend.saveCount
        XCTAssertEqual(firstCount, 1)

        await viewModel.flushProgress()
        let secondCount = await backend.saveCount
        XCTAssertEqual(secondCount, 1, "unchanged progress must not persist twice")

        let item = try await historyStore.find(comicId: "wp04_comic", sourceKey: "wp04_src")
        XCTAssertEqual(item?.chapterIndex, 3)
        XCTAssertEqual(item?.pageIndex, 2)
        XCTAssertEqual(item?.groupIndex, 2)
        XCTAssertEqual(item?.maxPage, 5)
    }

    /// Two consecutive onDisappear cleanups must write exactly once, yet a later
    /// progress advance must still be flushed by a subsequent flushProgress call.
    @MainActor
    func testCleanupOnDisappearIsIdempotentAndStillFlushesNewProgress() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let suiteName = "venera.wp04.cleanup.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let backend = CountingHistoryBackend()
        let (viewModel, historyStore) = makeViewModel(backend: backend, suiteName: suiteName, directory: dir)
        seedReadingState(on: viewModel)

        await viewModel.cleanupOnDisappear()
        let firstCount = await backend.saveCount
        XCTAssertEqual(firstCount, 1)

        await viewModel.cleanupOnDisappear()
        let secondCount = await backend.saveCount
        XCTAssertEqual(secondCount, 1, "repeated onDisappear cleanup must be idempotent")

        viewModel.currentPageIndex = 4
        await viewModel.flushProgress()
        let thirdCount = await backend.saveCount
        XCTAssertEqual(thirdCount, 2, "new progress after cleanup must still be persisted")

        let item = try await historyStore.find(comicId: "wp04_comic", sourceKey: "wp04_src")
        XCTAssertEqual(item?.pageIndex, 5)
    }

    /// Two cleanups arriving together must single-flight: the second awaits the first
    /// flush instead of returning early, so no duplicate write and no lost progress.
    @MainActor
    func testConcurrentCleanupWritesOnceAndKeepsLatestChapterAndPage() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let suiteName = "venera.wp04.concurrent-cleanup.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let backend = CountingHistoryBackend()
        let (viewModel, historyStore) = makeViewModel(backend: backend, suiteName: suiteName, directory: dir)
        seedReadingState(on: viewModel)
        // Hold the first flush in flight so the second cleanup truly overlaps it.
        await backend.armGate()

        let first = Task { @MainActor in await viewModel.cleanupOnDisappear() }
        await backend.waitForSaveCount(1)
        let second = Task { @MainActor in await viewModel.cleanupOnDisappear() }
        await backend.releaseGate()
        await first.value
        await second.value

        let count = await backend.saveCount
        XCTAssertEqual(count, 1, "concurrent cleanup must single-flight to one write")
        let item = try await historyStore.find(comicId: "wp04_comic", sourceKey: "wp04_src")
        XCTAssertEqual(item?.chapterIndex, 3)
        XCTAssertEqual(item?.pageIndex, 2, "second cleanup must not skip and lose the flushed page")
        XCTAssertEqual(item?.groupIndex, 2)
    }

    /// Progress that advances while a write is in flight must win: the settle loop
    /// rewrites the newer snapshot instead of letting the older in-flight value stand.
    @MainActor
    func testProgressAdvanceDuringInFlightWritePersistsNewestPage() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let suiteName = "venera.wp04.inflight-progress.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let backend = CountingHistoryBackend()
        let (viewModel, _) = makeViewModel(backend: backend, suiteName: suiteName, directory: dir)
        seedReadingState(on: viewModel) // page 2 (0-based index 1)
        await backend.armGate()

        let flush = Task { @MainActor in await viewModel.flushProgress() }
        await backend.waitForSaveCount(1) // first write (page 2) is gated in flight
        viewModel.currentPageIndex = 4    // user turns to page 5 mid-flight
        await backend.releaseGate()
        await flush.value

        let count = await backend.saveCount
        XCTAssertEqual(count, 2, "newer snapshot must trigger a second write after settle")
        let persisted = await backend.savedItems.last
        XCTAssertEqual(persisted?.pageIndex, 5, "newest page must win over stale in-flight snapshot")
    }
}
