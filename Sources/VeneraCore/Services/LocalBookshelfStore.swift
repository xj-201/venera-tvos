import Foundation

/// One comic saved inside a source's local favorites folder.
public struct LocalFavoriteEntry: Hashable, Codable, Sendable {
    public let comic: Comic
    public let addedAt: Date

    public init(comic: Comic, addedAt: Date = Date()) {
        self.comic = comic
        self.addedAt = addedAt
    }
}

/// Actor-isolated store backing the local bookshelf used by comic sources that do not
/// declare their own account favorites (`ComicSource.favorites == nil`).
///
/// Every such source occupies exactly one folder keyed by `sourceKey`. Folder display names
/// come from the installed source descriptor, so only the saved comics are persisted; a
/// folder exists for as long as its source stays installed and enabled.
public actor LocalBookshelfStore {
    private let fileURL: URL?
    private var entriesBySourceKey: [String: [LocalFavoriteEntry]] = [:]
    private var isLoaded = false

    public init(storageURL: URL? = nil, persistToDisk: Bool = true) {
        if persistToDisk {
            self.fileURL = storageURL ?? VeneraStoragePaths.appStorageDirectory()
                .appendingPathComponent("local_bookshelf.json", isDirectory: false)
        } else {
            self.fileURL = nil
        }
    }

    // MARK: - Reads

    /// Saved comics of one source folder, most recently added first.
    public func comics(sourceKey: String) async throws -> [Comic] {
        try await ensureLoaded()
        return entriesBySourceKey[sourceKey]?.map(\.comic) ?? []
    }

    public func isFavorited(comicId: String, sourceKey: String) async throws -> Bool {
        try await ensureLoaded()
        return entriesBySourceKey[sourceKey]?.contains { $0.comic.id == comicId } ?? false
    }

    public func count(sourceKey: String) async throws -> Int {
        try await ensureLoaded()
        return entriesBySourceKey[sourceKey]?.count ?? 0
    }

    // MARK: - Mutations

    /// Adds (or refreshes) a comic at the front of its source folder.
    public func add(_ comic: Comic) async throws {
        try await ensureLoaded()
        var entries = entriesBySourceKey[comic.sourceKey] ?? []
        entries.removeAll { $0.comic.id == comic.id }
        entries.insert(LocalFavoriteEntry(comic: comic), at: 0)
        entriesBySourceKey[comic.sourceKey] = entries
        try persist()
    }

    public func remove(comicId: String, sourceKey: String) async throws {
        try await ensureLoaded()
        guard var entries = entriesBySourceKey[sourceKey],
              entries.contains(where: { $0.comic.id == comicId }) else {
            return
        }
        entries.removeAll { $0.comic.id == comicId }
        if entries.isEmpty {
            entriesBySourceKey.removeValue(forKey: sourceKey)
        } else {
            entriesBySourceKey[sourceKey] = entries
        }
        try persist()
    }

    /// Drops the whole folder of a source (used when the source itself is deleted).
    public func removeFolder(sourceKey: String) async throws {
        try await ensureLoaded()
        guard entriesBySourceKey.removeValue(forKey: sourceKey) != nil else { return }
        try persist()
    }

    public func clearAll() async throws {
        try await ensureLoaded()
        guard !entriesBySourceKey.isEmpty else { return }
        entriesBySourceKey.removeAll()
        try persist()
    }

    // MARK: - Persistence

    private func ensureLoaded() async throws {
        guard !isLoaded else { return }
        guard let fileURL,
              FileManager.default.fileExists(atPath: fileURL.path) else {
            isLoaded = true
            return
        }
        do {
            let data = try Data(contentsOf: fileURL)
            if !data.isEmpty {
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                entriesBySourceKey = try decoder.decode([String: [LocalFavoriteEntry]].self, from: data)
            }
            isLoaded = true
        } catch {
            throw AppError.persistenceError("Failed to read local bookshelf: \(error.localizedDescription)")
        }
    }

    private func persist() throws {
        guard let fileURL else { return }
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true,
                attributes: nil
            )
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(entriesBySourceKey)
            try data.write(to: fileURL, options: [.atomic])
        } catch {
            throw AppError.persistenceError("Failed to write local bookshelf: \(error.localizedDescription)")
        }
    }
}
