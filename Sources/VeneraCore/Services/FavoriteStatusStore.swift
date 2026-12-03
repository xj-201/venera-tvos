import Foundation
import Observation

/// Observable store tracking favorited comic `uniqueID`s (`"<sourceKey>@<comicId>"`)
/// across remote bookshelf loads and comic detail favorite toggles.
@MainActor
@Observable
public final class FavoriteStatusStore {
    public private(set) var favoritedUniqueIDs: Set<String> = []

    private let fileURL: URL?

    public init(storageURL: URL? = nil, persistToDisk: Bool = true) {
        if persistToDisk {
            self.fileURL = storageURL ?? VeneraStoragePaths.appStorageDirectory()
                .appendingPathComponent("favorite_status.json", isDirectory: false)
        } else {
            self.fileURL = nil
        }
        loadFromDisk()
    }

    public nonisolated static func uniqueID(comicId: String, sourceKey: String) -> String {
        "\(sourceKey)@\(comicId)"
    }

    public func isFavorited(_ comic: Comic) -> Bool {
        favoritedUniqueIDs.contains(comic.uniqueID)
    }

    public func isFavorited(comicId: String, sourceKey: String) -> Bool {
        favoritedUniqueIDs.contains(Self.uniqueID(comicId: comicId, sourceKey: sourceKey))
    }

    public func setFavorited(_ favorited: Bool, comic: Comic) {
        setFavorited(favorited, uniqueID: comic.uniqueID)
    }

    public func setFavorited(_ favorited: Bool, comicId: String, sourceKey: String) {
        setFavorited(favorited, uniqueID: Self.uniqueID(comicId: comicId, sourceKey: sourceKey))
    }

    public func recordFavoritedComics(_ comics: [Comic]) {
        guard !comics.isEmpty else { return }
        var changed = false
        for comic in comics {
            if favoritedUniqueIDs.insert(comic.uniqueID).inserted {
                changed = true
            }
        }
        if changed {
            saveToDisk()
        }
    }

    /// Replaces cached favorite markers for a source when the full single-page list is loaded.
    public func replaceSourceFavorites(_ comics: [Comic], sourceKey: String) {
        let prefix = "\(sourceKey)@"
        let newIDs = Set(comics.map(\.uniqueID))
        let existingForSource = favoritedUniqueIDs.filter { $0.hasPrefix(prefix) }
        guard existingForSource != newIDs else { return }
        favoritedUniqueIDs = favoritedUniqueIDs
            .filter { !$0.hasPrefix(prefix) }
            .union(newIDs)
        saveToDisk()
    }

    public func clearSource(_ sourceKey: String) {
        let prefix = "\(sourceKey)@"
        let filtered = favoritedUniqueIDs.filter { !$0.hasPrefix(prefix) }
        guard filtered.count != favoritedUniqueIDs.count else { return }
        favoritedUniqueIDs = filtered
        saveToDisk()
    }

    public func clearAll() {
        guard !favoritedUniqueIDs.isEmpty else { return }
        favoritedUniqueIDs.removeAll()
        saveToDisk()
    }

    private func setFavorited(_ favorited: Bool, uniqueID: String) {
        let changed: Bool
        if favorited {
            changed = favoritedUniqueIDs.insert(uniqueID).inserted
        } else {
            changed = favoritedUniqueIDs.remove(uniqueID) != nil
        }
        if changed {
            saveToDisk()
        }
    }

    private func loadFromDisk() {
        guard let fileURL,
              FileManager.default.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL),
              !data.isEmpty,
              let decoded = try? JSONDecoder().decode([String].self, from: data) else {
            return
        }
        favoritedUniqueIDs = Set(decoded)
    }

    private func saveToDisk() {
        guard let fileURL else { return }
        let directory = fileURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: nil
            )
            let data = try JSONEncoder().encode(favoritedUniqueIDs.sorted())
            try data.write(to: fileURL, options: [.atomic])
        } catch {
            // Non-fatal persistence cache; ignore disk errors so UI state stays responsive.
        }
    }
}
