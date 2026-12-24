import XCTest
@testable import VeneraCore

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
