import Foundation

/// Encapsulates the local bookshelf data path for enabled sources that declare no account
/// favorites (`ComicSource.favorites == nil`).
///
/// `BookshelfViewModel` stays the observable UI state holder shared by the remote account
/// bookshelf and the local bookshelf; this coordinator owns local-store access, folder derivation,
/// and snapshot hydration helpers so local logic does not mix with the remote favorite flow.
struct LocalBookshelfCoordinator: Sendable {
    static let hydrationConcurrency = 4

    private let store: LocalBookshelfStore?

    init(store: LocalBookshelfStore?) {
        self.store = store
    }

    var isAvailable: Bool { store != nil }

    /// One folder per enabled source without account favorites.
    func folders(for sources: [ComicSourceDescriptor]) -> [FavoriteFolder] {
        sources.map { FavoriteFolder(id: $0.key, name: $0.name, sourceKey: $0.key) }
    }

    func loadComics(sourceKey: String) async throws -> [Comic] {
        guard let store else { return [] }
        return try await store.comics(sourceKey: sourceKey)
    }

    func remove(comic: Comic) async throws {
        guard let store else { return }
        try await store.remove(comicId: comic.id, sourceKey: comic.sourceKey)
    }

    func pendingHydrationIDs(sourceKey: String) async -> [String] {
        guard let store else { return [] }
        return (try? await store.pendingHydrationIDs(sourceKey: sourceKey)) ?? []
    }

    func updateSnapshot(_ comic: Comic) async {
        guard let store else { return }
        try? await store.updateSnapshot(comic)
    }

    /// Fetches one placeholder's snapshot; `nil` when the source cannot resolve the ID
    /// (login required, removed comic, or network failure).
    static func fetchSnapshot(
        id: String,
        sourceKey: String,
        sourceManager: ComicSourceManager
    ) async -> (String, Comic?) {
        let details = try? await sourceManager.parser.loadComicInfo(sourceKey: sourceKey, comicId: id)
        return (id, details?.toComic())
    }
}
