import XCTest
@testable import VeneraCore

/// In-memory stand-in for iCloud Key-Value Storage.
private final class InMemoryDurableStore: LocalBookshelfDurableStore, @unchecked Sendable {
    private let lock = NSLock()
    private var payloads: [String: Data] = [:]

    func loadFolderPayloads() -> [String: Data] {
        lock.lock()
        defer { lock.unlock() }
        return payloads
    }

    func setFolderPayload(_ data: Data?, forSourceKey sourceKey: String) {
        lock.lock()
        defer { lock.unlock() }
        if let data {
            payloads[sourceKey] = data
        } else {
            payloads.removeValue(forKey: sourceKey)
        }
    }

    var sourceKeys: [String] {
        lock.lock()
        defer { lock.unlock() }
        return payloads.keys.sorted()
    }

    var totalBytes: Int {
        lock.lock()
        defer { lock.unlock() }
        return payloads.values.reduce(0, +)
    }
}

final class LocalBookshelfStoreTests: XCTestCase {
    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("venera.localbookshelf.\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeComic(id: String, sourceKey: String, title: String = "Title") -> Comic {
        Comic(
            id: id,
            sourceKey: sourceKey,
            title: title,
            cover: "https://example.com/\(id).jpg"
        )
    }

    func testAddRemoveAndReloadFromDisk() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent("local_bookshelf.json")

        let store = LocalBookshelfStore(storageURL: fileURL)
        try await store.add(makeComic(id: "c1", sourceKey: "srcA"))
        try await store.add(makeComic(id: "c2", sourceKey: "srcA", title: "Second"))
        try await store.add(makeComic(id: "c1", sourceKey: "srcB"))

        // Each source keeps its own folder, newest entry first.
        let comicsA = try await store.comics(sourceKey: "srcA")
        XCTAssertEqual(comicsA.map(\.id), ["c2", "c1"])
        let isFavoritedA = try await store.isFavorited(comicId: "c1", sourceKey: "srcA")
        XCTAssertTrue(isFavoritedA)
        let isFavoritedUnknown = try await store.isFavorited(comicId: "c1", sourceKey: "srcC")
        XCTAssertFalse(isFavoritedUnknown)
        let countB = try await store.count(sourceKey: "srcB")
        XCTAssertEqual(countB, 1)

        // Re-adding refreshes the stored snapshot and moves the comic to the front.
        try await store.add(makeComic(id: "c1", sourceKey: "srcA", title: "Renamed"))
        let refreshed = try await store.comics(sourceKey: "srcA")
        XCTAssertEqual(refreshed.map(\.id), ["c1", "c2"])
        XCTAssertEqual(refreshed.first?.title ?? "", "Renamed")

        // A fresh store instance reloads the persisted folders.
        let reloaded = LocalBookshelfStore(storageURL: fileURL)
        let reloadedA = try await reloaded.comics(sourceKey: "srcA")
        XCTAssertEqual(reloadedA.map(\.id), ["c1", "c2"])
        let reloadedCountB = try await reloaded.count(sourceKey: "srcB")
        XCTAssertEqual(reloadedCountB, 1)

        try await reloaded.remove(comicId: "c1", sourceKey: "srcA")
        let afterRemove = try await reloaded.comics(sourceKey: "srcA")
        XCTAssertEqual(afterRemove.map(\.id), ["c2"])
        let stillFavorited = try await reloaded.isFavorited(comicId: "c1", sourceKey: "srcA")
        XCTAssertFalse(stillFavorited)

        try await reloaded.removeFolder(sourceKey: "srcB")
        let afterFolderRemoval = try await reloaded.comics(sourceKey: "srcB")
        XCTAssertTrue(afterFolderRemoval.isEmpty)
    }

    func testInMemoryStoreKeepsStateWithoutDisk() async throws {
        let store = LocalBookshelfStore(persistToDisk: false)
        try await store.add(makeComic(id: "c1", sourceKey: "srcA"))
        let count = try await store.count(sourceKey: "srcA")
        XCTAssertEqual(count, 1)

        try await store.clearAll()
        let comics = try await store.comics(sourceKey: "srcA")
        XCTAssertTrue(comics.isEmpty)
    }

    func testDurableMirrorRestoresPurgedCacheFile() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent("local_bookshelf.json")
        let mirror = InMemoryDurableStore()

        let store = LocalBookshelfStore(storageURL: fileURL, durableStore: mirror)
        try await store.add(makeComic(id: "c1", sourceKey: "srcA", title: "First"))
        try await store.add(makeComic(id: "c2", sourceKey: "srcA", title: "Second"))

        // Simulate tvOS purging the cache file.
        try FileManager.default.removeItem(at: fileURL)

        let restored = LocalBookshelfStore(storageURL: fileURL, durableStore: mirror)
        let comics = try await restored.comics(sourceKey: "srcA")
        XCTAssertEqual(comics.map(\.id), ["c2", "c1"])
        XCTAssertEqual(comics.first?.title ?? "", "Second")
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
    }

    func testDurableMirrorWinsWhenNewerThanCacheFile() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent("local_bookshelf.json")

        let fileOnly = LocalBookshelfStore(storageURL: fileURL)
        try await fileOnly.add(makeComic(id: "c1", sourceKey: "srcA"))

        let mirror = InMemoryDurableStore()
        let mirrorOnly = LocalBookshelfStore(persistToDisk: false, durableStore: mirror)
        try await mirrorOnly.add(makeComic(id: "c1", sourceKey: "srcA"))
        try await mirrorOnly.add(makeComic(id: "c2", sourceKey: "srcA"))

        let merged = LocalBookshelfStore(storageURL: fileURL, durableStore: mirror)
        let comics = try await merged.comics(sourceKey: "srcA")
        XCTAssertEqual(comics.map(\.id), ["c2", "c1"])
    }

    func testDurableMirrorKeysFollowFolderLifecycle() async throws {
        let mirror = InMemoryDurableStore()
        let store = LocalBookshelfStore(persistToDisk: false, durableStore: mirror)

        try await store.add(makeComic(id: "c1", sourceKey: "srcA"))
        try await store.add(makeComic(id: "c1", sourceKey: "srcB"))
        XCTAssertEqual(mirror.sourceKeys, ["srcA", "srcB"])

        try await store.remove(comicId: "c1", sourceKey: "srcA")
        XCTAssertEqual(mirror.sourceKeys, ["srcB"])

        try await store.removeFolder(sourceKey: "srcB")
        XCTAssertTrue(mirror.sourceKeys.isEmpty)
    }

    func testDurableMirrorBudgetRejectsNewEntries() async throws {
        let mirror = InMemoryDurableStore()
        let store = LocalBookshelfStore(persistToDisk: false, durableStore: mirror)

        // Every record carries a ~4 KB cover URL, so the durable budget fills up quickly.
        let longCover = String(repeating: "c", count: 4_000)
        var accepted = 0
        var rejection: (any Error)?
        for index in 0..<400 {
            do {
                try await store.add(
                    Comic(id: "c\(index)", sourceKey: "srcA", title: "T\(index)", cover: longCover)
                )
                accepted += 1
            } catch {
                rejection = error
                break
            }
        }

        XCTAssertNotNil(rejection)
        XCTAssertEqual(
            rejection as? AppError,
            .localBookshelfFull(limitBytes: LocalBookshelfStore.durableByteLimit)
        )
        let count = try await store.count(sourceKey: "srcA")
        XCTAssertEqual(count, accepted)
        XCTAssertLessThanOrEqual(mirror.totalBytes, LocalBookshelfStore.durableByteLimit)
    }

    #if canImport(JavaScriptCore)
    @MainActor
    func testBookshelfViewModelFallsBackToLocalBookshelf() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let manager = ComicSourceManager(sourcesDirectory: dir)
        let store = LocalBookshelfStore(storageURL: dir.appendingPathComponent("local_bookshelf.json"))
        let viewModel = BookshelfViewModel(
            sourceManager: manager,
            favoriteStatusStore: FavoriteStatusStore(persistToDisk: false),
            localBookshelfStore: store
        )

        // A source without `favorites` occupies one folder in the local bookshelf.
        let localOnly = ComicSourceDescriptor(key: "localonly", name: "本地源", version: "1.0.0")
        await viewModel.updateSources([localOnly])

        XCTAssertTrue(viewModel.isLocalBookshelfSelected)
        XCTAssertNil(viewModel.selectedSourceKey)
        XCTAssertEqual(viewModel.folders.map(\.id), ["localonly"])
        XCTAssertEqual(viewModel.selectedFolder?.id, "localonly")
        XCTAssertTrue(viewModel.comics.isEmpty)

        let comic = Comic(
            id: "c1",
            sourceKey: "localonly",
            title: "First",
            cover: "https://example.com/c1.jpg"
        )
        try await store.add(comic)
        await viewModel.loadBookshelfContent(refresh: true)
        XCTAssertEqual(viewModel.comics.map(\.id), ["c1"])
        XCTAssertFalse(viewModel.hasMoreComics)

        let removed = await viewModel.removeFavorite(comic: comic)
        XCTAssertTrue(removed)
        XCTAssertTrue(viewModel.comics.isEmpty)
    }
    #endif
}
