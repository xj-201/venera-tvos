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

    private static func repoInitJSURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources/init.js")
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

    func testUserDefaultsDurableStoreRoundTrip() throws {
        XCTAssertEqual(LocalBookshelfStore.durableByteLimit, 300 * 1024)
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

        // Purged cache file: only IDs survive in UserDefaults; entries come back as placeholders.
        let restored = LocalBookshelfStore(
            storageURL: fileURL,
            durableStore: UserDefaultsDurableStore(suiteName: suiteName)
        )
        let placeholders = try await restored.comics(sourceKey: "srcA")
        XCTAssertEqual(placeholders.map(\.id), ["c1"])
        XCTAssertEqual(placeholders.map(\.title), ["c1"])
        XCTAssertTrue(placeholders.allSatisfy { $0.cover.isEmpty })
        let pending = try await restored.pendingHydrationIDs(sourceKey: "srcA")
        XCTAssertEqual(pending, ["c1"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))

        // Fetching a snapshot fills the placeholder in place and persists it.
        try await restored.updateSnapshot(
            makeComic(id: "c1", sourceKey: "srcA", title: "Hydrated")
        )
        let hydrated = try await restored.comics(sourceKey: "srcA")
        XCTAssertEqual(hydrated.first?.title ?? "", "Hydrated")
        let remaining = try await restored.pendingHydrationIDs(sourceKey: "srcA")
        XCTAssertTrue(remaining.isEmpty)

        let reloaded = LocalBookshelfStore(storageURL: fileURL)
        let reloadedComics = try await reloaded.comics(sourceKey: "srcA")
        XCTAssertEqual(reloadedComics.first?.title ?? "", "Hydrated")
        XCTAssertEqual(reloadedComics.first?.cover ?? "", "https://example.com/c1.jpg")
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

        // Importing the same backup again is idempotent.
        let secondSummary = try await target.importBackup(backup)
        XCTAssertEqual(secondSummary, LocalBookshelfImportSummary(folderCount: 2, comicCount: 3))
        let comicsA2 = try await target.comics(sourceKey: "srcA")
        XCTAssertEqual(comicsA2.map(\.id), ["c2", "c1", "c9"])
        let comicsB2 = try await target.comics(sourceKey: "srcB")
        XCTAssertEqual(comicsB2.map(\.id), ["c3"])
    }

    // MARK: - Reliability: healing, corruption, budget boundaries

    func testMirrorAndCacheMergeUsesNewerCopyAndHealsStaleSide() async throws {
        // Scenario A: mirror is newer → mirror order wins, cached snapshots are kept.
        do {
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
            XCTAssertEqual(comics.map(\.id), ["c2", "c1"])
            XCTAssertEqual(comics.last?.title ?? "", "Cached")
            let pending = try await merged.pendingHydrationIDs(sourceKey: "srcA")
            XCTAssertEqual(pending, ["c2"])
        }

        // Scenario B: cache file is newer → file wins and the stale mirror is healed.
        do {
            let dir = try makeTempDirectory()
            defer { try? FileManager.default.removeItem(at: dir) }
            let fileURL = dir.appendingPathComponent("local_bookshelf.json")
            let mirror = InMemoryDurableStore()

            let first = LocalBookshelfStore(storageURL: fileURL, durableStore: mirror)
            try await first.add(makeComic(id: "c1", sourceKey: "srcA", title: "First"))
            try await Task.sleep(nanoseconds: 2_000_000)

            let fileOnly = LocalBookshelfStore(storageURL: fileURL)
            try await fileOnly.add(makeComic(id: "c2", sourceKey: "srcA", title: "Second"))

            let healed = LocalBookshelfStore(storageURL: fileURL, durableStore: mirror)
            let comics = try await healed.comics(sourceKey: "srcA")
            XCTAssertEqual(comics.map(\.id), ["c2", "c1"])

            // After healing, purging the cache file still restores the newer IDs from the mirror.
            try FileManager.default.removeItem(at: fileURL)
            let restored = LocalBookshelfStore(storageURL: fileURL, durableStore: mirror)
            let restoredComics = try await restored.comics(sourceKey: "srcA")
            XCTAssertEqual(restoredComics.map(\.id), ["c2", "c1"])
        }
    }

    func testMirrorHealReplacesOldPayloadWithoutDoubleCounting() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent("local_bookshelf.json")
        let mirror = InMemoryDurableStore()

        let first = LocalBookshelfStore(storageURL: fileURL, durableStore: mirror)
        try await first.add(makeComic(id: "c1", sourceKey: "srcA", title: "First"))
        let oldMirrorBytes = mirror.totalBytes
        try await Task.sleep(nanoseconds: 2_000_000)

        // The cache file gains c2 while the mirror still holds the old c1 payload.
        let fileOnly = LocalBookshelfStore(storageURL: fileURL)
        try await fileOnly.add(makeComic(id: "c2", sourceKey: "srcA", title: "Second"))

        // Budget fits the new single-folder payload but not old + new (which a double-count would require).
        let limit = oldMirrorBytes + 40
        let healed = LocalBookshelfStore(storageURL: fileURL, durableStore: mirror, durableByteLimit: limit)
        let comics = try await healed.comics(sourceKey: "srcA")
        XCTAssertEqual(comics.map(\.id), ["c2", "c1"])

        try FileManager.default.removeItem(at: fileURL)
        let restored = LocalBookshelfStore(storageURL: fileURL, durableStore: mirror)
        let restoredIDs = try await restored.comics(sourceKey: "srcA").map(\.id)
        XCTAssertEqual(restoredIDs, ["c2", "c1"])
    }

    func testCorruptCacheFileRecoversFromMirrorOrThrowsWithoutMirror() async throws {
        // With a mirror the corrupt cache file is recovered and rewritten.
        do {
            let dir = try makeTempDirectory()
            defer { try? FileManager.default.removeItem(at: dir) }
            let fileURL = dir.appendingPathComponent("local_bookshelf.json")
            let mirror = InMemoryDurableStore()

            let store = LocalBookshelfStore(storageURL: fileURL, durableStore: mirror)
            try await store.add(makeComic(id: "c1", sourceKey: "srcA", title: "First"))
            try Data("{not-json".utf8).write(to: fileURL)

            let recovered = LocalBookshelfStore(storageURL: fileURL, durableStore: mirror)
            let comics = try await recovered.comics(sourceKey: "srcA")
            XCTAssertEqual(comics.map(\.id), ["c1"])

            // The corrupt cache file is rewritten from the mirror on load.
            let raw = try Data(contentsOf: fileURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .secondsSince1970
            let folders = try decoder.decode([String: LocalFavoriteFolder].self, from: raw)
            XCTAssertEqual(folders["srcA"]?.entries.map(\.comic.id), ["c1"])
        }

        // Without a mirror a corrupt cache file surfaces persistenceError instead of wiping silently.
        do {
            let dir = try makeTempDirectory()
            defer { try? FileManager.default.removeItem(at: dir) }
            let fileURL = dir.appendingPathComponent("local_bookshelf.json")
            try Data("{corrupt".utf8).write(to: fileURL)

            let store = LocalBookshelfStore(storageURL: fileURL)
            do {
                _ = try await store.comics(sourceKey: "srcA")
                XCTFail("Expected persistenceError")
            } catch let error as AppError {
                guard case .persistenceError = error else {
                    XCTFail("Unexpected AppError: \(error)")
                    return
                }
            } catch {
                XCTFail("Unexpected error: \(error)")
            }
        }
    }

    func testFailedBudgetAddLeavesStateAndMirrorUnchangedAndRemoveFreesBudget() async throws {
        let longA = String(repeating: "a", count: 900)
        let longB = String(repeating: "b", count: 80)

        // Measure a single 900-char ID payload, then leave 50 bytes of slack.
        let probeMirror = InMemoryDurableStore()
        let probe = LocalBookshelfStore(persistToDisk: false, durableStore: probeMirror)
        try await probe.add(makeComic(id: longA, sourceKey: "srcA"))
        let limit = probeMirror.totalBytes + 50

        let mirror = InMemoryDurableStore()
        let store = LocalBookshelfStore(
            persistToDisk: false,
            durableStore: mirror,
            durableByteLimit: limit
        )
        try await store.add(makeComic(id: longA, sourceKey: "srcA"))

        // The second ID adds ~83 bytes (more than the 50-byte slack): rejected atomically.
        let bytesBefore = mirror.totalBytes
        do {
            try await store.add(makeComic(id: longB, sourceKey: "srcA"))
            XCTFail("Expected localBookshelfFull")
        } catch {
            XCTAssertEqual(error as? AppError, .localBookshelfFull(limitBytes: limit))
        }
        let afterFailure = try await store.comics(sourceKey: "srcA")
        XCTAssertEqual(afterFailure.map(\.id), [longA])
        XCTAssertEqual(mirror.totalBytes, bytesBefore)
        let backup = try await store.exportBackup()
        XCTAssertEqual(backup.folders.first?.ids, [longA])

        // Removing the large entry frees enough budget for the smaller one.
        try await store.remove(comicId: longA, sourceKey: "srcA")
        let afterRemove = try await store.comics(sourceKey: "srcA")
        XCTAssertTrue(afterRemove.isEmpty)
        try await store.add(makeComic(id: longB, sourceKey: "srcA"))
        let afterAdd = try await store.comics(sourceKey: "srcA")
        XCTAssertEqual(afterAdd.map(\.id), [longB])
    }

    // MARK: - Safety: import validation, privacy

    func testImportDedupesAndTrimsIDsAndRejectsUnsafeSourceKeys() async throws {
        let backup = LocalBookshelfBackup(folders: [
            .init(sourceKey: " srcA ", ids: [" c1 ", "c1", "", "   "]),
            .init(sourceKey: "../evil", ids: ["x"]),
            .init(sourceKey: "a/b", ids: ["x"]),
            .init(sourceKey: "has space", ids: ["x"])
        ])
        let store = LocalBookshelfStore(persistToDisk: false)

        let summary = try await store.importBackup(backup)
        XCTAssertEqual(summary, LocalBookshelfImportSummary(folderCount: 1, comicCount: 1))
        let comics = try await store.comics(sourceKey: "srcA")
        XCTAssertEqual(comics.map(\.id), ["c1"])
        let evil = try await store.comics(sourceKey: "../evil")
        XCTAssertTrue(evil.isEmpty)
        let exported = try await store.exportBackup()
        XCTAssertEqual(exported.folders.map(\.sourceKey), ["srcA"])
        XCTAssertEqual(exported.folders.first?.ids, ["c1"])
    }

    func testFailedImportLeavesExistingStateUnchanged() async throws {
        // Invalid source keys → invalidResponse; existing data intact.
        let store = LocalBookshelfStore(persistToDisk: false, durableStore: InMemoryDurableStore())
        try await store.add(makeComic(id: "c1", sourceKey: "srcA", title: "Existing"))

        do {
            _ = try await store.importBackup(
                LocalBookshelfBackup(folders: [.init(sourceKey: "../evil", ids: ["x"])])
            )
            XCTFail("Expected invalidResponse")
        } catch let error as AppError {
            guard case .invalidResponse = error else {
                XCTFail("Unexpected AppError: \(error)")
                return
            }
        }
        let comics = try await store.comics(sourceKey: "srcA")
        XCTAssertEqual(comics.map(\.id), ["c1"])
        XCTAssertEqual(comics.first?.title ?? "", "Existing")

        // Over-budget import → localBookshelfFull; nothing is written.
        let mirror = InMemoryDurableStore()
        let limit = 60
        let limited = LocalBookshelfStore(
            persistToDisk: false,
            durableStore: mirror,
            durableByteLimit: limit
        )
        let bigBackup = LocalBookshelfBackup(folders: [
            .init(sourceKey: "srcA", ids: (0..<20).map { "comic-\($0)" })
        ])
        do {
            _ = try await limited.importBackup(bigBackup)
            XCTFail("Expected localBookshelfFull")
        } catch {
            XCTAssertEqual(error as? AppError, .localBookshelfFull(limitBytes: limit))
        }
        let count = try await limited.count(sourceKey: "srcA")
        XCTAssertEqual(count, 0)
        let exported = try await limited.exportBackup()
        XCTAssertTrue(exported.folders.isEmpty)
        XCTAssertTrue(mirror.sourceKeys.isEmpty)
    }

    func testExportBackupJSONContainsOnlyIDsAndFolderKeys() async throws {
        let store = LocalBookshelfStore(persistToDisk: false)
        try await store.add(
            Comic(
                id: "secret-id-1",
                sourceKey: "srcA",
                title: "Secret Title",
                cover: "https://example.com/secret-cover.jpg",
                subtitle: "Secret Subtitle",
                tags: ["secret-tag"],
                description: "Secret Description"
            )
        )
        let backup = try await store.exportBackup()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let data = try encoder.encode(backup)
        let object = try JSONSerialization.jsonObject(with: data)
        let json = try XCTUnwrap(object as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["version", "exportedAt", "folders"])

        let folders = try XCTUnwrap(json["folders"] as? [[String: Any]])
        XCTAssertEqual(folders.count, 1)
        XCTAssertEqual(Set(folders[0].keys), ["sourceKey", "ids"])
        XCTAssertEqual(folders[0]["sourceKey"] as? String, "srcA")
        XCTAssertEqual(folders[0]["ids"] as? [String], ["secret-id-1"])

        let text = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertFalse(text.contains("Secret Title"))
        XCTAssertFalse(text.contains("secret-cover.jpg"))
        XCTAssertFalse(text.contains("Secret Subtitle"))
        XCTAssertFalse(text.contains("Secret Description"))
    }

    func testConcurrentAddsSerializeWithoutDataLoss() async throws {
        let mirror = InMemoryDurableStore()
        let store = LocalBookshelfStore(persistToDisk: false, durableStore: mirror)

        await withTaskGroup(of: Void.self) { group in
            for index in 0..<50 {
                group.addTask {
                    _ = try? await store.add(
                        Comic(
                            id: "c\(index)",
                            sourceKey: "srcA",
                            title: "T\(index)",
                            cover: "https://example.com/c\(index).jpg"
                        )
                    )
                }
            }
        }

        let comics = try await store.comics(sourceKey: "srcA")
        XCTAssertEqual(comics.count, 50)
        let ids = Set(comics.map(\.id))
        XCTAssertEqual(ids.count, 50)
        let exported = try await store.exportBackup()
        XCTAssertEqual(Set(exported.folders.first?.ids ?? []), ids)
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

    @MainActor
    func testDisabledSourceHidesLocalFolderAndDataReturnsWhenReenabled() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let manager = ComicSourceManager(sourcesDirectory: dir, initScriptURL: Self.repoInitJSURL())
        let store = LocalBookshelfStore(persistToDisk: false)
        let viewModel = BookshelfViewModel(
            sourceManager: manager,
            favoriteStatusStore: FavoriteStatusStore(persistToDisk: false),
            localBookshelfStore: store
        )
        let local = ComicSourceDescriptor(key: "localonly", name: "本地源", version: "1.0.0")
        try await store.add(Comic(id: "c1", sourceKey: "localonly", title: "First", cover: "https://example.com/c1.jpg"))

        await viewModel.updateSources([local])
        XCTAssertTrue(viewModel.isLocalBookshelfSelected)
        XCTAssertEqual(viewModel.comics.map(\.id), ["c1"])

        // Source disabled: AppViewModel only passes enabled sources.
        await viewModel.updateSources([])
        XCTAssertFalse(viewModel.hasLocalBookshelf)
        XCTAssertFalse(viewModel.isLocalBookshelfSelected)
        XCTAssertTrue(viewModel.folders.isEmpty)
        XCTAssertTrue(viewModel.comics.isEmpty)

        // Re-enabled: the folder and its saved comics come back.
        await viewModel.updateSources([local])
        XCTAssertTrue(viewModel.isLocalBookshelfSelected)
        XCTAssertEqual(viewModel.folders.map(\.id), ["localonly"])
        XCTAssertEqual(viewModel.comics.map(\.id), ["c1"])
    }

    @MainActor
    func testSourceWithFavoritesStaysInRemoteBookshelf() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let remoteJS = """
        class RemoteFavSource extends ComicSource {
            name = "远程源"
            key = "remotesrc"
            version = "1.0.0"
            minAppVersion = "1.0.0"

            favorites = {
                multiFolder: false,
                loadComics: async (page, folder) => ({ comics: [], maxPage: 1 })
            }
        }
        """
        let manager = ComicSourceManager(sourcesDirectory: dir, initScriptURL: Self.repoInitJSURL())
        _ = try await manager.importSource(script: remoteJS, fileName: "remotesrc.js")

        let store = LocalBookshelfStore(persistToDisk: false)
        let viewModel = BookshelfViewModel(
            sourceManager: manager,
            favoriteStatusStore: FavoriteStatusStore(persistToDisk: false),
            localBookshelfStore: store
        )
        let remote = ComicSourceDescriptor(
            key: "remotesrc",
            name: "远程源",
            version: "1.0.0",
            favorites: FavoriteConfig(
                sourceKey: "remotesrc",
                title: "远程源",
                multiFolder: false,
                supportsAddOrRemove: true
            )
        )
        let local = ComicSourceDescriptor(key: "localonly", name: "本地源", version: "1.0.0")

        await viewModel.updateSources([remote, local])
        XCTAssertEqual(viewModel.favoriteSources.map(\.key), ["remotesrc"])
        XCTAssertEqual(viewModel.localBookshelfSources.map(\.key), ["localonly"])
        XCTAssertFalse(viewModel.isLocalBookshelfSelected)
        XCTAssertEqual(viewModel.selectedSourceKey, "remotesrc")
    }

    @MainActor
    func testComicDetailViewModelTogglesLocalFavoriteAndLoadsState() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let localJS = """
        class LocalOnlySource extends ComicSource {
            name = "本地源"
            key = "localonly"
            version = "1.0.0"
            minAppVersion = "1.0.0"

            comic = {
                loadInfo: async (id) => new ComicDetails({
                    title: "标题-" + id,
                    cover: "https://example.com/" + id + ".jpg",
                    chapters: { "1": "第 1 话" }
                })
            }
        }
        """
        let manager = ComicSourceManager(sourcesDirectory: dir, initScriptURL: Self.repoInitJSURL())
        _ = try await manager.importSource(script: localJS, fileName: "localonly.js")

        let store = LocalBookshelfStore(persistToDisk: false)
        let favoriteStatusStore = FavoriteStatusStore(persistToDisk: false)
        let historyStore = HistoryStore(storageURL: dir.appendingPathComponent("history.json"))
        let viewModel = ComicDetailViewModel(
            comicId: "c1",
            sourceKey: "localonly",
            sourceManager: manager,
            historyStore: historyStore,
            favoriteStatusStore: favoriteStatusStore,
            localBookshelfStore: store
        )

        await viewModel.load()
        XCTAssertTrue(viewModel.usesLocalFavorites)
        XCTAssertTrue(viewModel.canToggleFavorite)
        XCTAssertFalse(viewModel.isFavorite)

        await viewModel.toggleFavorite()
        XCTAssertTrue(viewModel.isFavorite)
        let saved = try await store.comics(sourceKey: "localonly")
        XCTAssertEqual(saved.map(\.id), ["c1"])
        XCTAssertEqual(saved.first?.title ?? "", "标题-c1")
        XCTAssertTrue(favoriteStatusStore.isFavorited(comicId: "c1", sourceKey: "localonly"))

        // A fresh view model reflects the persisted local favorite state.
        let reloaded = ComicDetailViewModel(
            comicId: "c1",
            sourceKey: "localonly",
            sourceManager: manager,
            historyStore: historyStore,
            favoriteStatusStore: favoriteStatusStore,
            localBookshelfStore: store
        )
        await reloaded.load()
        XCTAssertTrue(reloaded.isFavorite)

        await reloaded.toggleFavorite()
        XCTAssertFalse(reloaded.isFavorite)
        let afterRemove = try await store.comics(sourceKey: "localonly")
        XCTAssertTrue(afterRemove.isEmpty)
    }

    @MainActor
    func testPlaceholdersHydrateFromSourceAfterCachePurge() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let suiteName = "venera.localbookshelf.hydrate.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }

        let localJS = """
        class LocalOnlySource extends ComicSource {
            name = "本地源"
            key = "localonly"
            version = "1.0.0"
            minAppVersion = "1.0.0"

            comic = {
                loadInfo: async (id) => new ComicDetails({
                    title: "标题-" + id,
                    cover: "https://example.com/" + id + ".jpg",
                    chapters: { "1": "第 1 话" }
                })
            }
        }
        """
        let manager = ComicSourceManager(sourcesDirectory: dir, initScriptURL: Self.repoInitJSURL())
        _ = try await manager.importSource(script: localJS, fileName: "localonly.js")

        let fileURL = dir.appendingPathComponent("local_bookshelf.json")
        let first = LocalBookshelfStore(
            storageURL: fileURL,
            durableStore: UserDefaultsDurableStore(suiteName: suiteName)
        )
        try await first.add(
            Comic(id: "c1", sourceKey: "localonly", title: "原标题", cover: "https://example.com/c1.jpg")
        )
        // Simulate the OS purging the cache file; only IDs survive in UserDefaults.
        try FileManager.default.removeItem(at: fileURL)

        let store = LocalBookshelfStore(
            storageURL: fileURL,
            durableStore: UserDefaultsDurableStore(suiteName: suiteName)
        )
        let viewModel = BookshelfViewModel(
            sourceManager: manager,
            favoriteStatusStore: FavoriteStatusStore(persistToDisk: false),
            localBookshelfStore: store
        )
        let local = ComicSourceDescriptor(key: "localonly", name: "本地源", version: "1.0.0")
        await viewModel.updateSources([local])

        XCTAssertEqual(viewModel.comics.map(\.id), ["c1"])

        // Progressive hydration fetches the snapshot from the source and replaces the placeholder.
        for _ in 0..<200 {
            if viewModel.comics.first?.title == "标题-c1" { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(viewModel.comics.first?.title ?? "", "标题-c1")
        XCTAssertEqual(viewModel.comics.first?.cover ?? "", "https://example.com/c1.jpg")
        let pending = try await store.pendingHydrationIDs(sourceKey: "localonly")
        XCTAssertTrue(pending.isEmpty)
    }

    @MainActor
    func testHandleLocalBookshelfImportedRefreshesVisibleLocalBookshelf() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let manager = ComicSourceManager(sourcesDirectory: dir, initScriptURL: Self.repoInitJSURL())
        let store = LocalBookshelfStore(persistToDisk: false)
        let viewModel = BookshelfViewModel(
            sourceManager: manager,
            favoriteStatusStore: FavoriteStatusStore(persistToDisk: false),
            localBookshelfStore: store
        )
        let local = ComicSourceDescriptor(key: "localonly", name: "本地源", version: "1.0.0")
        await viewModel.updateSources([local])
        XCTAssertTrue(viewModel.comics.isEmpty)

        _ = try await store.importBackup(
            LocalBookshelfBackup(folders: [.init(sourceKey: "localonly", ids: ["c2", "c1"])])
        )
        // Simulates AppViewModel handling LANCompanionEvent.localBookshelfImported.
        await viewModel.handleLocalBookshelfImported()
        XCTAssertEqual(viewModel.comics.map(\.id), ["c2", "c1"])
    }

    @MainActor
    func testDeleteSourceCascadesLocalFavoritesAndMarkers() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let localJS = """
        class LocalSrc extends ComicSource {
            name = "本地源"
            key = "localsrc"
            version = "1.0.0"
            minAppVersion = "1.0.0"
        }
        """
        let manager = ComicSourceManager(sourcesDirectory: dir, initScriptURL: Self.repoInitJSURL())
        _ = try await manager.importSource(script: localJS, fileName: "localsrc.js")

        let cookieStore = CookieStore(storageURL: dir.appendingPathComponent("cookies.json"))
        let networkClient = NetworkClient(cookieStore: cookieStore)
        let imageCache = ImageCacheService(
            networkClient: networkClient,
            sourceManager: manager,
            cacheDirectory: dir.appendingPathComponent("cache", isDirectory: true)
        )
        let lanServer = LANCompanionServer(
            sourceManager: manager,
            cookieStore: cookieStore,
            networkClient: networkClient
        )
        let store = LocalBookshelfStore(persistToDisk: false)
        let favoriteStatusStore = FavoriteStatusStore(persistToDisk: false)
        let settings = SettingsViewModel(
            sourceManager: manager,
            networkClient: networkClient,
            imageCache: imageCache,
            lanServer: lanServer,
            userDefaultsSuiteName: nil,
            localBookshelfStore: store,
            favoriteStatusStore: favoriteStatusStore
        )

        try await store.add(
            Comic(id: "c1", sourceKey: "localsrc", title: "First", cover: "https://example.com/c1.jpg")
        )
        favoriteStatusStore.setFavorited(true, comicId: "c1", sourceKey: "localsrc")
        let countBefore = await settings.localFavoriteCount(sourceKey: "localsrc")
        XCTAssertEqual(countBefore, 1)

        await settings.deleteSource(key: "localsrc")

        let comics = try await store.comics(sourceKey: "localsrc")
        XCTAssertTrue(comics.isEmpty)
        XCTAssertFalse(favoriteStatusStore.isFavorited(comicId: "c1", sourceKey: "localsrc"))
        let countAfter = await settings.localFavoriteCount(sourceKey: "localsrc")
        XCTAssertEqual(countAfter, 0)
    }
    #endif
}
