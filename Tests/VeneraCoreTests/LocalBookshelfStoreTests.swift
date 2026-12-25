import XCTest
@testable import VeneraCore

/// In-memory stand-in for the durable mirror.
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
        return payloads.values.reduce(0) { $0 + $1.count }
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

    func testDurableMirrorRestoresPurgedCacheFileAsPlaceholders() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent("local_bookshelf.json")
        let mirror = InMemoryDurableStore()

        let store = LocalBookshelfStore(storageURL: fileURL, durableStore: mirror)
        try await store.add(makeComic(id: "c1", sourceKey: "srcA", title: "First"))
        try await store.add(makeComic(id: "c2", sourceKey: "srcA", title: "Second"))

        // Simulate tvOS purging the cache file: only IDs survive in the mirror.
        try FileManager.default.removeItem(at: fileURL)

        let restored = LocalBookshelfStore(storageURL: fileURL, durableStore: mirror)
        let placeholders = try await restored.comics(sourceKey: "srcA")
        XCTAssertEqual(placeholders.map(\.id), ["c2", "c1"])
        XCTAssertEqual(placeholders.map(\.title), ["c2", "c1"])
        XCTAssertTrue(placeholders.allSatisfy { $0.cover.isEmpty })
        let pending = try await restored.pendingHydrationIDs(sourceKey: "srcA")
        XCTAssertEqual(pending, ["c2", "c1"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))

        // Fetching a snapshot fills the placeholder in place and persists it.
        try await restored.updateSnapshot(makeComic(id: "c2", sourceKey: "srcA", title: "Second"))
        let hydrated = try await restored.comics(sourceKey: "srcA")
        XCTAssertEqual(hydrated.first?.title ?? "", "Second")
        let remaining = try await restored.pendingHydrationIDs(sourceKey: "srcA")
        XCTAssertEqual(remaining, ["c1"])

        let reloaded = LocalBookshelfStore(storageURL: fileURL)
        let reloadedComics = try await reloaded.comics(sourceKey: "srcA")
        XCTAssertEqual(reloadedComics.first?.title ?? "", "Second")
        XCTAssertEqual(reloadedComics.first?.cover ?? "", "https://example.com/c2.jpg")
    }

    func testDurableMirrorWinsWhenNewerThanCacheFile() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent("local_bookshelf.json")

        let fileOnly = LocalBookshelfStore(storageURL: fileURL)
        try await fileOnly.add(makeComic(id: "c1", sourceKey: "srcA", title: "Cached"))

        let mirror = InMemoryDurableStore()
        let mirrorOnly = LocalBookshelfStore(persistToDisk: false, durableStore: mirror)
        try await mirrorOnly.add(makeComic(id: "c1", sourceKey: "srcA"))
        try await mirrorOnly.add(makeComic(id: "c2", sourceKey: "srcA"))

        let merged = LocalBookshelfStore(storageURL: fileURL, durableStore: mirror)
        let comics = try await merged.comics(sourceKey: "srcA")
        // Mirror order wins, but the cached snapshot is kept instead of a placeholder.
        XCTAssertEqual(comics.map(\.id), ["c2", "c1"])
        XCTAssertEqual(comics.last?.title ?? "", "Cached")
        let pending = try await merged.pendingHydrationIDs(sourceKey: "srcA")
        XCTAssertEqual(pending, ["c2"])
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
        let limit = 200
        let store = LocalBookshelfStore(
            persistToDisk: false,
            durableStore: mirror,
            durableByteLimit: limit
        )

        var accepted = 0
        var rejection: (any Error)?
        for index in 0..<50 {
            do {
                try await store.add(makeComic(id: "c\(index)", sourceKey: "srcA"))
                accepted += 1
            } catch {
                rejection = error
                break
            }
        }

        XCTAssertNotNil(rejection)
        XCTAssertEqual(rejection as? AppError, .localBookshelfFull(limitBytes: limit))
        let count = try await store.count(sourceKey: "srcA")
        XCTAssertEqual(count, accepted)
        XCTAssertLessThanOrEqual(mirror.totalBytes, limit)
    }

    func testUserDefaultsDurableStoreRoundTrip() throws {
        let suiteName = "venera.localbookshelf.ud.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Could not create UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let durable = UserDefaultsDurableStore(suiteName: suiteName)
        let payload = Data("{\"ids\":[\"c1\"]}".utf8)

        durable.setFolderPayload(payload, forSourceKey: "srcA")
        XCTAssertEqual(durable.loadFolderPayloads()["srcA"], payload)
        XCTAssertEqual(
            defaults.data(forKey: UserDefaultsDurableStore.keyPrefix + "srcA"),
            payload
        )

        durable.setFolderPayload(payload, forSourceKey: "srcB")
        XCTAssertEqual(Set(durable.loadFolderPayloads().keys), ["srcA", "srcB"])

        durable.setFolderPayload(nil, forSourceKey: "srcA")
        XCTAssertNil(durable.loadFolderPayloads()["srcA"])
        XCTAssertEqual(durable.loadFolderPayloads()["srcB"], payload)
    }

    func testUserDefaultsMirrorRestoresPurgedCacheFile() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent("local_bookshelf.json")
        let suiteName = "venera.localbookshelf.restore.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }

        let store = LocalBookshelfStore(
            storageURL: fileURL,
            durableStore: UserDefaultsDurableStore(suiteName: suiteName)
        )
        try await store.add(makeComic(id: "c1", sourceKey: "srcA", title: "First"))
        try FileManager.default.removeItem(at: fileURL)

        let restored = LocalBookshelfStore(
            storageURL: fileURL,
            durableStore: UserDefaultsDurableStore(suiteName: suiteName)
        )
        let comics = try await restored.comics(sourceKey: "srcA")
        XCTAssertEqual(comics.map(\.id), ["c1"])
        let pending = try await restored.pendingHydrationIDs(sourceKey: "srcA")
        XCTAssertEqual(pending, ["c1"])
    }

    func testExportBackupThenImportMergesAndPreservesSnapshots() async throws {
        let source = LocalBookshelfStore(persistToDisk: false)
        try await source.add(makeComic(id: "c1", sourceKey: "srcA", title: "First"))
        try await source.add(makeComic(id: "c2", sourceKey: "srcA", title: "Second"))
        try await source.add(makeComic(id: "c3", sourceKey: "srcB"))

        let backup = try await source.exportBackup()
        XCTAssertEqual(backup.version, LocalBookshelfBackup.currentVersion)
        XCTAssertEqual(backup.folders.map(\.sourceKey), ["srcA", "srcB"])
        XCTAssertEqual(backup.folders.first?.ids, ["c2", "c1"])
        XCTAssertEqual(backup.comicCount, 3)

        // Target already has a hydrated snapshot for c1 plus an extra comic c9.
        let target = LocalBookshelfStore(persistToDisk: false)
        try await target.add(makeComic(id: "c1", sourceKey: "srcA", title: "Cached First"))
        try await target.add(makeComic(id: "c9", sourceKey: "srcA", title: "Extra"))

        let summary = try await target.importBackup(backup)
        XCTAssertEqual(summary, LocalBookshelfImportSummary(folderCount: 2, comicCount: 3))

        let comicsA = try await target.comics(sourceKey: "srcA")
        // Imported order first, existing-only entries kept after, existing snapshots retained.
        XCTAssertEqual(comicsA.map(\.id), ["c2", "c1", "c9"])
        XCTAssertEqual(comicsA[0].title, "c2")
        XCTAssertEqual(comicsA[1].title, "Cached First")
        XCTAssertEqual(comicsA[2].title, "Extra")
        let pendingA = try await target.pendingHydrationIDs(sourceKey: "srcA")
        XCTAssertEqual(pendingA, ["c2"])

        let comicsB = try await target.comics(sourceKey: "srcB")
        XCTAssertEqual(comicsB.map(\.id), ["c3"])
        let pendingB = try await target.pendingHydrationIDs(sourceKey: "srcB")
        XCTAssertEqual(pendingB, ["c3"])
    }

    func testImportBackupReplaceRemovesOtherFoldersAndSkipsInvalidEntries() async throws {
        let backup = LocalBookshelfBackup(folders: [
            .init(sourceKey: "srcA", ids: ["c1"]),
            .init(sourceKey: "bad key!", ids: ["x"]),
            .init(sourceKey: "srcEmpty", ids: [])
        ])
        let target = LocalBookshelfStore(persistToDisk: false)
        try await target.add(makeComic(id: "old", sourceKey: "srcOld"))

        let summary = try await target.importBackup(backup, replaceExisting: true)
        XCTAssertEqual(summary, LocalBookshelfImportSummary(folderCount: 1, comicCount: 1))
        let old = try await target.comics(sourceKey: "srcOld")
        XCTAssertTrue(old.isEmpty)
        let comicsA = try await target.comics(sourceKey: "srcA")
        XCTAssertEqual(comicsA.map(\.id), ["c1"])
    }

    func testImportBackupRespectsDurableBudget() async throws {
        let mirror = InMemoryDurableStore()
        let limit = 60
        let store = LocalBookshelfStore(
            persistToDisk: false,
            durableStore: mirror,
            durableByteLimit: limit
        )
        let backup = LocalBookshelfBackup(folders: [
            .init(sourceKey: "srcA", ids: (0..<20).map { "comic-\($0)" })
        ])

        do {
            _ = try await store.importBackup(backup)
            XCTFail("Expected localBookshelfFull")
        } catch {
            XCTAssertEqual(error as? AppError, .localBookshelfFull(limitBytes: limit))
        }
        let count = try await store.count(sourceKey: "srcA")
        XCTAssertEqual(count, 0)
        XCTAssertTrue(mirror.sourceKeys.isEmpty)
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
