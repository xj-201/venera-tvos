import Foundation

/// One comic saved inside a source's local favorites folder.
public struct LocalFavoriteEntry: Hashable, Codable, Sendable {
    public var comic: Comic
    /// `false` when the entry was restored from the durable mirror and still needs its
    /// title/cover fetched from the source.
    public var isHydrated: Bool

    public init(comic: Comic, isHydrated: Bool = true) {
        self.comic = comic
        self.isHydrated = isHydrated
    }
}

/// One source folder in the local bookshelf, as stored in the local cache file.
struct LocalFavoriteFolder: Hashable, Codable, Sendable {
    let sourceKey: String
    var updatedAt: Date
    var entries: [LocalFavoriteEntry]
}

/// Durable mirror payload. Only comic IDs are stored (newest first), which keeps the mirror
/// tiny enough for the 500 KB `UserDefaults` persistent allowance; titles and covers are
/// re-fetched from the source.
struct LocalFavoriteFolderPayload: Hashable, Codable, Sendable {
    let sourceKey: String
    let updatedAt: Date
    let ids: [String]
}

/// Actor-isolated store backing the local bookshelf used by comic sources that do not
/// declare their own account favorites (`ComicSource.favorites == nil`).
///
/// Every such source occupies exactly one folder keyed by `sourceKey`. Folder display names
/// come from the installed source descriptor, so only the saved comics are persisted.
///
/// Persistence has two layers: a JSON cache file holding full comic snapshots (fast path, no
/// network) plus an optional durable mirror (`LocalBookshelfDurableStore`, `UserDefaults` in
/// shipping builds) holding IDs only, so it survives tvOS cache purges. When both hold a folder
/// the most recently updated copy wins; entries restored from the mirror without a cached
/// snapshot come back as placeholders until `updateSnapshot(_:)` fills them in. Timestamps are
/// coded as fractional seconds since 1970 so rapid mutations keep a strict order.
///
/// `exportBackup()` / `importBackup(_:replaceExisting:)` exchange the same ID-only folders as a
/// JSON backup through the LAN companion page (manual backup / migration).
public actor LocalBookshelfStore {
    /// Byte budget reserved for the durable mirror.
    ///
    /// tvOS allows a single 500 KB persistent `UserDefaults` allowance per app, shared with all
    /// other preferences (proxy config, display fields, cache limits...). 300 KB leaves ample
    /// headroom while still holding roughly 8k–10k comic IDs.
    public static let durableByteLimit = 300 * 1024

    private let fileURL: URL?
    private let durableStore: (any LocalBookshelfDurableStore)?
    private let durableLimitBytes: Int
    private var foldersBySourceKey: [String: LocalFavoriteFolder] = [:]
    private var durableBytesBySourceKey: [String: Int] = [:]
    private var isLoaded = false

    public init(
        storageURL: URL? = nil,
        persistToDisk: Bool = true,
        durableStore: (any LocalBookshelfDurableStore)? = nil,
        durableByteLimit: Int = LocalBookshelfStore.durableByteLimit
    ) {
        if persistToDisk {
            self.fileURL = storageURL ?? VeneraStoragePaths.appStorageDirectory()
                .appendingPathComponent("local_bookshelf.json", isDirectory: false)
        } else {
            self.fileURL = nil
        }
        self.durableStore = durableStore
        self.durableLimitBytes = durableByteLimit
    }

    // MARK: - Reads

    /// Saved comics of one source folder, most recently added first. Entries still waiting for
    /// their snapshot come back as placeholders whose title is the comic ID.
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

    /// Comic IDs whose title/cover still have to be fetched from the source.
    public func pendingHydrationIDs(sourceKey: String) async throws -> [String] {
        try await ensureLoaded()
        return foldersBySourceKey[sourceKey]?.entries
            .filter { !$0.isHydrated }
            .map(\.comic.id) ?? []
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
            guard projectedBytes <= durableLimitBytes else {
                throw AppError.localBookshelfFull(limitBytes: durableLimitBytes)
            }
            durableStore.setFolderPayload(payload, forSourceKey: comic.sourceKey)
            durableBytesBySourceKey[comic.sourceKey] = payload.count
        }

        foldersBySourceKey[comic.sourceKey] = folder
        try persistFile()
    }

    /// Replaces a placeholder restored from the mirror with the snapshot fetched from its source.
    /// The durable mirror is untouched because the stored IDs do not change.
    public func updateSnapshot(_ comic: Comic) async throws {
        try await ensureLoaded()
        guard var folder = foldersBySourceKey[comic.sourceKey],
              let index = folder.entries.firstIndex(where: { $0.comic.id == comic.id }),
              !folder.entries[index].isHydrated else {
            return
        }
        folder.entries[index].comic = comic
        folder.entries[index].isHydrated = true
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

    // MARK: - Backup Export & Import (LAN companion)

    /// Returns every folder's comic IDs (newest first) as a portable backup.
    public func exportBackup() async throws -> LocalBookshelfBackup {
        try await ensureLoaded()
        let folders = foldersBySourceKey.values
            .sorted { $0.sourceKey < $1.sourceKey }
            .map { folder in
                LocalBookshelfBackup.Folder(
                    sourceKey: folder.sourceKey,
                    ids: folder.entries.map(\.comic.id)
                )
            }
        return LocalBookshelfBackup(folders: folders)
    }

    /// Imports a backup, merging by default or replacing the whole bookshelf when
    /// `replaceExisting` is `true`.
    ///
    /// Imported IDs that already have a cached snapshot keep it; IDs without a snapshot become
    /// placeholders so `pendingHydrationIDs(sourceKey:)` can hydrate them from their source.
    /// Returns the number of folders and IDs taken from the backup.
    /// - Throws: `AppError.invalidResponse` when the backup has no valid folder, or
    ///   `AppError.localBookshelfFull` when the resulting mirror would exceed its byte budget.
    @discardableResult
    public func importBackup(
        _ backup: LocalBookshelfBackup,
        replaceExisting: Bool = false
    ) async throws -> LocalBookshelfImportSummary {
        try await ensureLoaded()

        // Cached snapshots survive a replace so imported IDs keep their titles/covers.
        var snapshotsBySourceKey: [String: [String: Comic]] = [:]
        for (sourceKey, folder) in foldersBySourceKey {
            var snapshots: [String: Comic] = [:]
            for entry in folder.entries where entry.isHydrated {
                snapshots[entry.comic.id] = entry.comic
            }
            snapshotsBySourceKey[sourceKey] = snapshots
        }

        var newFolders: [String: LocalFavoriteFolder] = replaceExisting ? [:] : foldersBySourceKey
        var importedFolderCount = 0
        var importedComicCount = 0

        for imported in backup.folders {
            let sourceKey = imported.sourceKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard ComicSourceParser.isValidSourceKey(sourceKey) else { continue }

            var ids: [String] = []
            var seen: Set<String> = []
            for rawID in imported.ids {
                let id = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !id.isEmpty, seen.insert(id).inserted else { continue }
                ids.append(id)
            }
            guard !ids.isEmpty else { continue }

            let existingEntries = newFolders[sourceKey]?.entries ?? []
            let existingByID = Dictionary(
                existingEntries.map { ($0.comic.id, $0) },
                uniquingKeysWith: { first, _ in first }
            )

            var entries: [LocalFavoriteEntry] = []
            for id in ids {
                if let existing = existingByID[id] {
                    entries.append(existing)
                } else if let snapshot = snapshotsBySourceKey[sourceKey]?[id] {
                    entries.append(LocalFavoriteEntry(comic: snapshot, isHydrated: true))
                } else {
                    entries.append(
                        LocalFavoriteEntry(
                            comic: Comic(id: id, sourceKey: sourceKey, title: id, cover: ""),
                            isHydrated: false
                        )
                    )
                }
            }
            if !replaceExisting {
                for entry in existingEntries where !seen.contains(entry.comic.id) {
                    entries.append(entry)
                }
            }

            newFolders[sourceKey] = LocalFavoriteFolder(
                sourceKey: sourceKey,
                updatedAt: Date(),
                entries: entries
            )
            importedFolderCount += 1
            importedComicCount += ids.count
        }

        guard importedFolderCount > 0 else {
            throw AppError.invalidResponse("备份文件中没有可导入的本地书架收藏。")
        }

        // Enforce the durable mirror budget before touching persisted state.
        var payloadBySourceKey: [String: Data] = [:]
        var projectedBytes = 0
        for (sourceKey, folder) in newFolders {
            let payload = try Self.encodePayload(for: folder)
            projectedBytes += payload.count
            payloadBySourceKey[sourceKey] = payload
        }
        guard projectedBytes <= durableLimitBytes else {
            throw AppError.localBookshelfFull(limitBytes: durableLimitBytes)
        }

        let removedSourceKeys = Set(foldersBySourceKey.keys).subtracting(newFolders.keys)
        foldersBySourceKey = newFolders
        if let durableStore {
            durableBytesBySourceKey = [:]
            for sourceKey in removedSourceKeys {
                durableStore.setFolderPayload(nil, forSourceKey: sourceKey)
            }
            for (sourceKey, payload) in payloadBySourceKey {
                durableStore.setFolderPayload(payload, forSourceKey: sourceKey)
                durableBytesBySourceKey[sourceKey] = payload.count
            }
        }
        try persistFile()

        return LocalBookshelfImportSummary(
            folderCount: importedFolderCount,
            comicCount: importedComicCount
        )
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
                        loaded[sourceKey] = Self.merging(mirrored: mirrored, cachedEntries: existing.entries)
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
            guard projectedBytes <= durableLimitBytes else { continue }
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

    /// Mirror order wins; IDs that already have a cached snapshot keep it instead of a placeholder.
    private static func merging(
        mirrored: LocalFavoriteFolder,
        cachedEntries: [LocalFavoriteEntry]
    ) -> LocalFavoriteFolder {
        var cachedByID: [String: LocalFavoriteEntry] = [:]
        for entry in cachedEntries where entry.isHydrated {
            cachedByID[entry.comic.id] = entry
        }
        let entries = mirrored.entries.map { placeholder in
            cachedByID[placeholder.comic.id] ?? placeholder
        }
        return LocalFavoriteFolder(
            sourceKey: mirrored.sourceKey,
            updatedAt: mirrored.updatedAt,
            entries: entries
        )
    }

    private static func encodePayload(for folder: LocalFavoriteFolder) throws -> Data {
        let payload = LocalFavoriteFolderPayload(
            sourceKey: folder.sourceKey,
            updatedAt: folder.updatedAt,
            ids: folder.entries.map(\.comic.id)
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return try encoder.encode(payload)
    }

    private static func decodePayload(_ data: Data) throws -> LocalFavoriteFolder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let payload = try decoder.decode(LocalFavoriteFolderPayload.self, from: data)
        let entries = payload.ids.map { id in
            LocalFavoriteEntry(
                comic: Comic(id: id, sourceKey: payload.sourceKey, title: id, cover: ""),
                isHydrated: false
            )
        }
        return LocalFavoriteFolder(
            sourceKey: payload.sourceKey,
            updatedAt: payload.updatedAt,
            entries: entries
        )
    }
}
