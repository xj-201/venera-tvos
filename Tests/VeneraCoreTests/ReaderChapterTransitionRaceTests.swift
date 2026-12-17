import XCTest
@testable import VeneraCore

/// History backend whose next save can be held in flight, so a second chapter
/// transition is forced to arrive while the first is still awaiting its flush.
private actor GatedHistoryBackend: HistoryStorageBackend {
    private(set) var saveCount = 0

    private var gateArmed = false
    private var gateContinuation: CheckedContinuation<Void, Never>?
    private var saveWaiters: [CheckedContinuation<Void, Never>] = []

    func armNextSaveGate() {
        gateArmed = true
    }

    func releaseGate() {
        let continuation = gateContinuation
        gateContinuation = nil
        continuation?.resume()
    }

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

/// Regression coverage for WP-12 M-1: two `onSingle` callbacks emitted by the
/// select detector at a chapter boundary must not both advance `ReaderViewModel`.
final class ReaderChapterTransitionRaceTests: XCTestCase {
    private static let pluginJS = """
    class ChapterRaceSource extends ComicSource {
        name = "Chapter Race Source"
        key = "chapter_race"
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
                            title: "Chapter Race",
                            cover: "https://example.com/cover.jpg"
                        })
                    ],
                    maxPage: 1
                })
            }
        ]

        comic = {
            loadInfo: async (id) => new ComicDetails({
                title: "Chapter Race",
                cover: "https://example.com/cover.jpg",
                chapters: {
                    "ep1": "第1话",
                    "ep2": "第2话",
                    "ep3": "第3话",
                    "ep4": "第4话"
                }
            }),
            loadEp: async (comicId, epId) => ({
                images: [
                    "https://example.com/" + epId + "/1.jpg",
                    "https://example.com/" + epId + "/2.jpg"
                ]
            })
        }
    }
    """

    private static func repoInitJSURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources/init.js")
    }

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("venera-wp12-m1-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Starts the reader on `chapterNumber`, flushes page 1 so the next save is
    /// deterministic, then moves to the last page without scheduling the 0.8s
    /// debounce. The returned view model therefore has exactly one pending save.
    @MainActor
    private func makeViewModelAtLastPage(
        backend: GatedHistoryBackend,
        directory: URL,
        suiteName: String,
        chapterNumber: Int
    ) async throws -> ReaderViewModel {
        let manager = ComicSourceManager(
            sourcesDirectory: directory.appendingPathComponent("sources", isDirectory: true),
            initScriptURL: Self.repoInitJSURL()
        )
        _ = try await manager.importSource(script: Self.pluginJS, fileName: "chapter_race.js")

        let imageCache = ImageCacheService(
            networkClient: NetworkClient(),
            sourceManager: manager,
            cacheDirectory: directory.appendingPathComponent("cache", isDirectory: true)
        )
        let viewModel = ReaderViewModel(
            sourceKey: "chapter_race",
            comicId: "c1",
            sourceManager: manager,
            imageCache: imageCache,
            historyStore: HistoryStore(backend: backend),
            userDefaultsSuiteName: suiteName
        )

        await viewModel.start(initialChapterNumber: chapterNumber, initialPageNumber: 1)
        XCTAssertEqual(viewModel.pages.count, 2)
        XCTAssertEqual(viewModel.currentPageIndex, 0)
        await viewModel.flushProgress()
        let baselineSaveCount = await backend.saveCount
        XCTAssertEqual(baselineSaveCount, 1)

        // Last page, different from the persisted page 1 signature, with no
        // automatic debounce task left that could race the forced gate.
        viewModel.currentPageIndex = 1
        return viewModel
    }

    @MainActor
    func testConcurrentNextChapterWhileProgressFlushesAdvancesExactlyOnce() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let suiteName = "venera.wp12.m1.next.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let backend = GatedHistoryBackend()
        let viewModel = try await makeViewModelAtLastPage(
            backend: backend,
            directory: dir,
            suiteName: suiteName,
            chapterNumber: 1
        )
        XCTAssertEqual(viewModel.currentChapterContext?.chapterId, "ep1")
        await backend.armNextSaveGate()

        let first = Task { @MainActor in await viewModel.nextChapter() }
        await backend.waitForSaveCount(2)
        let second = Task { @MainActor in await viewModel.nextChapter() }
        // With the guard the duplicate turn returns immediately; without it this
        // task starts loading ep2 while the first save is still gated.
        await second.value

        XCTAssertEqual(viewModel.currentChapterFlatIndex, 0, "duplicate turn must not advance from ep1 while the flush is in flight")
        XCTAssertEqual(viewModel.currentChapterContext?.chapterId, "ep1")

        await backend.releaseGate()
        await first.value

        XCTAssertEqual(viewModel.currentChapterFlatIndex, 1)
        XCTAssertEqual(viewModel.currentChapterContext?.chapterId, "ep2", "ep2 must not be skipped by the duplicate nextChapter call")
        XCTAssertEqual(viewModel.pages.count, 2)
        XCTAssertFalse(viewModel.isLoadingChapter)
    }

    @MainActor
    func testConcurrentPreviousChapterWhileProgressFlushesAdvancesExactlyOnce() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let suiteName = "venera.wp12.m1.previous.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let backend = GatedHistoryBackend()
        let viewModel = try await makeViewModelAtLastPage(
            backend: backend,
            directory: dir,
            suiteName: suiteName,
            chapterNumber: 3
        )
        XCTAssertEqual(viewModel.currentChapterContext?.chapterId, "ep3")
        await backend.armNextSaveGate()

        let first = Task { @MainActor in await viewModel.previousChapter() }
        await backend.waitForSaveCount(2)
        let second = Task { @MainActor in await viewModel.previousChapter() }
        await second.value

        XCTAssertEqual(viewModel.currentChapterFlatIndex, 2, "duplicate turn must not advance from ep3 while the flush is in flight")
        XCTAssertEqual(viewModel.currentChapterContext?.chapterId, "ep3")

        await backend.releaseGate()
        await first.value

        XCTAssertEqual(viewModel.currentChapterFlatIndex, 1)
        XCTAssertEqual(viewModel.currentChapterContext?.chapterId, "ep2", "ep2 must not be skipped by the duplicate previousChapter call")
        XCTAssertEqual(viewModel.pages.count, 2)
        XCTAssertFalse(viewModel.isLoadingChapter)
    }

    @MainActor
    func testDuplicateNextChapterAfterProgressAlreadyPersistedAdvancesExactlyOnce() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let suiteName = "venera.wp12.m1.next-persisted.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let backend = GatedHistoryBackend()
        let viewModel = try await makeViewModelAtLastPage(
            backend: backend,
            directory: dir,
            suiteName: suiteName,
            chapterNumber: 1
        )
        // The last page is already durable, so flushProgress returns without an
        // await. The first turn then suspends in loadChapter; the duplicate must
        // still be rejected while that load owns the transition token.
        await viewModel.flushProgress()
        let persistedSaveCount = await backend.saveCount
        XCTAssertEqual(persistedSaveCount, 2)

        let first = Task { @MainActor in await viewModel.nextChapter() }
        let second = Task { @MainActor in await viewModel.nextChapter() }
        await first.value
        await second.value

        XCTAssertEqual(viewModel.currentChapterFlatIndex, 1)
        XCTAssertEqual(viewModel.currentChapterContext?.chapterId, "ep2")
        XCTAssertEqual(viewModel.pages.count, 2)
        XCTAssertFalse(viewModel.isLoadingChapter)
    }

    @MainActor
    func testDuplicatePreviousChapterAfterProgressAlreadyPersistedAdvancesExactlyOnce() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let suiteName = "venera.wp12.m1.previous-persisted.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let backend = GatedHistoryBackend()
        let viewModel = try await makeViewModelAtLastPage(
            backend: backend,
            directory: dir,
            suiteName: suiteName,
            chapterNumber: 3
        )
        await viewModel.flushProgress()
        let persistedSaveCount = await backend.saveCount
        XCTAssertEqual(persistedSaveCount, 2)

        let first = Task { @MainActor in await viewModel.previousChapter() }
        let second = Task { @MainActor in await viewModel.previousChapter() }
        await first.value
        await second.value

        XCTAssertEqual(viewModel.currentChapterFlatIndex, 1)
        XCTAssertEqual(viewModel.currentChapterContext?.chapterId, "ep2")
        XCTAssertEqual(viewModel.pages.count, 2)
        XCTAssertFalse(viewModel.isLoadingChapter)
    }

    @MainActor
    func testExplicitLoadChapterDuringPendingNextSupersedesStaleTransition() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let suiteName = "venera.wp12.m1.explicit.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let backend = GatedHistoryBackend()
        let viewModel = try await makeViewModelAtLastPage(
            backend: backend,
            directory: dir,
            suiteName: suiteName,
            chapterNumber: 1
        )
        await backend.armNextSaveGate()

        let staleNext = Task { @MainActor in await viewModel.nextChapter() }
        await backend.waitForSaveCount(2)

        // A direct selection (e.g. chapter picker) wins over the turn still flushing.
        await viewModel.loadChapter(at: 2, initialPageIndex: 0)
        XCTAssertEqual(viewModel.currentChapterContext?.chapterId, "ep3")

        await backend.releaseGate()
        await staleNext.value

        XCTAssertEqual(viewModel.currentChapterFlatIndex, 2)
        XCTAssertEqual(viewModel.currentChapterContext?.chapterId, "ep3", "stale nextChapter must not overwrite an explicit load with ep4")
        XCTAssertEqual(viewModel.pages.count, 2)
        XCTAssertFalse(viewModel.isLoadingChapter)
    }
}
