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

/// One source folder in the local bookshelf, as stored in the local cache file.
struct LocalFavoriteFolder: Hashable, Codable, Sendable {
    let sourceKey: String
    var updatedAt: Date
    var entries: [LocalFavoriteEntry]
}

/// Compact comic record mirrored into durable storage. Tags and description are re-fetched from
/// the source when the detail page opens, so they are not worth the durable storage budget.
struct LocalFavoriteRecord: Hashable, Codable, Sendable {
    let id: String
    let title: String
    let cover: String
    let subtitle: String?
    let addedAt: Date
}

/// Compact per-folder payload written to the durable mirror.
struct LocalFavoriteFolderPayload: Hashable, Codable, Sendable {
    let sourceKey: String
    let updatedAt: Date
    let records: [LocalFavoriteRecord]
}

/// Actor-isolated store backing the local bookshelf used by comic sources that do not
/// declare their own account favorites (`ComicSource.favorites == nil`).
///
/// Every such source occupies exactly one folder keyed by `sourceKey`. Folder display names
/// come from the installed source descriptor, so only the saved comics are persisted.
///
/// Persistence has two layers: a JSON cache file (fast path) plus an optional durable mirror
/// (`LocalBookshelfDurableStore`) that survives tvOS cache purges. When both hold a folder, the
/// most recently updated copy wins; whichever side is missing gets healed on load. Timestamps are
/// coded as fractional seconds since 1970 so rapid mutations keep a strict order.
public actor LocalBookshelfStore {
    /// Byte budget reserved for the durable mirror (iCloud Key-Value Storage allows 1 MB per app).
    public static let durableByteLimit = 900 * 1024

    private let fileURL: URL?
    private let durableStore: (any LocalBookshelfDurableStore)?
    private var foldersBySourceKey: [String: LocalFavoriteFolder] = [:]
    private var durableBytesBySourceKey: [String: Int] = [:]
    private var isLoaded = false

    public init(
        storageURL: URL? = nil,
        persistToDisk: Bool = true,
        durableStore: (any LocalBookshelfDurableStore)? = nil
    ) {
        if persistToDisk {
            self.fileURL = storageURL ?? VeneraStoragePaths.appStorageDirectory()
                .appendingPathComponent("local_bookshelf.json", isDirectory: false)
        } else {
            self.fileURL = nil
        }
        self.durableStore = durableStore
    }

    // MARK: - Reads

    /// Saved comics of one source folder, most recently added first.
    public func comics(sourceKey: String) async throws -> [Comic] {
        try await ensureLoaded()
        return foldersBySourceKey[sourceKey]?.entries.map(\.comic) ?? []
    }

    public func isFavorited(comicId: String, sourceKey: String) async throws -> Bool {
        try await ensureLoaded()
        return foldersBySourceKey[sourceKey]?.entries.contains { $0.comic.id == comicId } ?? false
    }

    public func count(sourceKey: String) async throws -> Int {
        try await ensureLoaded()
        return foldersBySourceKey[sourceKey]?.entries.count ?? 0
    }

    // MARK: - Mutations

    /// Adds (or refreshes) a comic at the front of its source folder.
    /// - Throws: `AppError.localBookshelfFull` when the durable mirror budget would be exceeded.
    public func add(_ comic: Comic) async throws {
        try await ensureLoaded()

        var folder = foldersBySourceKey[comic.sourceKey]
            ?? LocalFavoriteFolder(sourceKey: comic.sourceKey, updatedAt: Date(), entries: [])
        folder.entries.removeAll { $0.comic.id == comic.id }
        folder.entries.insert(LocalFavoriteEntry(comic: comic), at: 0)
        folder.updatedAt = Date()

        if let durableStore {
            let payload = try Self.encodePayload(for: folder)
            let projectedBytes = durableBytesBySourceKey.values.reduce(0, +)
                - (durableBytesBySourceKey[comic.sourceKey] ?? 0)
                + payload.count
            guard projectedBytes <= Self.durableByteLimit else {
                throw AppError.localBookshelfFull(limitBytes: Self.durableByteLimit)
            }
            durableStore.setFolderPayload(payload, forSourceKey: comic.sourceKey)
            durableBytesBySourceKey[comic.sourceKey] = payload.count
        }

        foldersBySourceKey[comic.sourceKey] = folder
        try persistFile()
    }

    public func remove(comicId: String, sourceKey: String) async throws {
        try await ensureLoaded()
        guard var folder = foldersBySourceKey[sourceKey],
              folder.entries.contains(where: { $0.comic.id == comicId }) else {
            return
        }
        folder.entries.removeAll { $0.comic.id == comicId }
        folder.updatedAt = Date()
        try write(folder)
    }

    /// Drops the whole folder of a source (used when the source itself is deleted).
    public func removeFolder(sourceKey: String) async throws {
        try await ensureLoaded()
        guard foldersBySourceKey.removeValue(forKey: sourceKey) != nil else { return }
        durableStore?.setFolderPayload(nil, forSourceKey: sourceKey)
        durableBytesBySourceKey.removeValue(forKey: sourceKey)
        try persistFile()
    }

    public func clearAll() async throws {
        try await ensureLoaded()
        guard !foldersBySourceKey.isEmpty else { return }
        for sourceKey in foldersBySourceKey.keys {
            durableStore?.setFolderPayload(nil, forSourceKey: sourceKey)
        }
        foldersBySourceKey.removeAll()
        durableBytesBySourceKey.removeAll()
        try persistFile()
    }

    // MARK: - Loading & Healing

    private func ensureLoaded() async throws {
        guard !isLoaded else { return }

        var loaded: [String: LocalFavoriteFolder] = [:]
        var fileNeedsWrite = false
        var fileDecodeError: (any Error)?

        if let fileURL, FileManager.default.fileExists(atPath: fileURL.path) {
            do {
                let data = try Data(contentsOf: fileURL)
                if !data.isEmpty {
                    let decoder = JSONDecoder()
                    decoder.dateDecodingStrategy = .secondsSince1970
                    loaded = try decoder.decode([String: LocalFavoriteFolder].self, from: data)
                }
            } catch {
                fileDecodeError = error
                loaded = [:]
            }
        }

        var mirroredPayloads: [String: Data] = [:]
        var mirrorKeysToPush: Set<String> = []

        if let durableStore {
            mirroredPayloads = durableStore.loadFolderPayloads()
            for (sourceKey, data) in mirroredPayloads {
                guard let mirrored = try? Self.decodePayload(data) else { continue }
                if let existing = loaded[sourceKey] {
                    if mirrored.updatedAt > existing.updatedAt {
                        loaded[sourceKey] = mirrored
                        fileNeedsWrite = true
                    } else if existing.updatedAt > mirrored.updatedAt {
                        mirrorKeysToPush.insert(sourceKey)
                    }
                } else {
                    loaded[sourceKey] = mirrored
                    fileNeedsWrite = true
                }
            }
            for sourceKey in loaded.keys where mirroredPayloads[sourceKey] == nil {
                mirrorKeysToPush.insert(sourceKey)
            }
            durableBytesBySourceKey = mirroredPayloads.mapValues(\.count)
        }

        // A corrupt cache file is only recoverable through the mirror; without one, surface the error.
        if let fileDecodeError, loaded.isEmpty {
            throw AppError.persistenceError(
                "Failed to read local bookshelf: \(fileDecodeError.localizedDescription)"
            )
        }
        if fileDecodeError != nil {
            fileNeedsWrite = true
        }

        foldersBySourceKey = loaded
        isLoaded = true

        if fileNeedsWrite {
            try? persistFile()
        }
        for sourceKey in mirrorKeysToPush {
            guard let folder = foldersBySourceKey[sourceKey],
                  let payload = try? Self.encodePayload(for: folder) else { continue }
            let projectedBytes = durableBytesBySourceKey.values.reduce(0, +) + payload.count
            guard projectedBytes <= Self.durableByteLimit else { continue }
            durableStore?.setFolderPayload(payload, forSourceKey: sourceKey)
            durableBytesBySourceKey[sourceKey] = payload.count
        }
    }

    // MARK: - Persistence

    private func write(_ folder: LocalFavoriteFolder) throws {
        if folder.entries.isEmpty {
            foldersBySourceKey.removeValue(forKey: folder.sourceKey)
            durableStore?.setFolderPayload(nil, forSourceKey: folder.sourceKey)
            durableBytesBySourceKey.removeValue(forKey: folder.sourceKey)
        } else {
            foldersBySourceKey[folder.sourceKey] = folder
            if let durableStore {
                let payload = try Self.encodePayload(for: folder)
                durableStore.setFolderPayload(payload, forSourceKey: folder.sourceKey)
                durableBytesBySourceKey[folder.sourceKey] = payload.count
            }
        }
        try persistFile()
    }

    private func persistFile() throws {
        guard let fileURL else { return }
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true,
                attributes: nil
            )
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .secondsSince1970
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(foldersBySourceKey)
            try data.write(to: fileURL, options: [.atomic])
        } catch {
            throw AppError.persistenceError("Failed to write local bookshelf: \(error.localizedDescription)")
        }
    }

    private static func encodePayload(for folder: LocalFavoriteFolder) throws -> Data {
        let payload = LocalFavoriteFolderPayload(
            sourceKey: folder.sourceKey,
            updatedAt: folder.updatedAt,
            records: folder.entries.map { entry in
                LocalFavoriteRecord(
                    id: entry.comic.id,
                    title: entry.comic.title,
                    cover: entry.comic.cover,
                    subtitle: entry.comic.subtitle,
                    addedAt: entry.addedAt
                )
            }
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return try encoder.encode(payload)
    }

    private static func decodePayload(_ data: Data) throws -> LocalFavoriteFolder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let payload = try decoder.decode(LocalFavoriteFolderPayload.self, from: data)
        let entries = payload.records.map { record in
            LocalFavoriteEntry(
                comic: Comic(
                    id: record.id,
                    sourceKey: payload.sourceKey,
                    title: record.title,
                    cover: record.cover,
                    subtitle: record.subtitle
                ),
                addedAt: record.addedAt
            )
        }
        return LocalFavoriteFolder(
            sourceKey: payload.sourceKey,
            updatedAt: payload.updatedAt,
            entries: entries
        )
    }
}
