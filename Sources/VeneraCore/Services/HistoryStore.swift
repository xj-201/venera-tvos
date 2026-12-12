import Foundation

/// One metadata refresh instruction for the batched history update API.
/// Only title/subtitle/cover are refreshed; reading progress is never included.
public struct HistoryMetadataUpdate: Sendable {
    public let comicId: String
    public let sourceKey: String
    public let title: String
    public let subtitle: String?
    public let cover: String

    public init(
        comicId: String,
        sourceKey: String,
        title: String,
        subtitle: String?,
        cover: String
    ) {
        self.comicId = comicId
        self.sourceKey = sourceKey
        self.title = title
        self.subtitle = subtitle
        self.cover = cover
    }
}

/// Abstraction over reading-history persistence so the default JSON store
/// can later be swapped for a SwiftData or SQLite backend without changing callers.
public protocol HistoryStorageBackend: Sendable {
    func load() async throws -> [HistoryItem]
    func save(_ items: [HistoryItem]) async throws
}

/// Atomic JSON file persistence backend for online reading history.
public struct JSONHistoryStorageBackend: HistoryStorageBackend, Sendable {
    public let fileURL: URL

    public init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            self.fileURL = VeneraStoragePaths.appStorageDirectory()
                .appendingPathComponent("history.json", isDirectory: false)
        }
    }

    public func load() async throws -> [HistoryItem] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return []
        }
        do {
            let data = try Data(contentsOf: fileURL)
            if data.isEmpty {
                return []
            }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode([HistoryItem].self, from: data)
        } catch {
            throw AppError.persistenceError("Failed to read reading history: \(error.localizedDescription)")
        }
    }

    public func save(_ items: [HistoryItem]) async throws {
        let directory = fileURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: nil
            )
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(items)
            try data.write(to: fileURL, options: [.atomic])
        } catch {
            throw AppError.persistenceError("Failed to write reading history: \(error.localizedDescription)")
        }
    }
}

/// Actor-isolated store for online reading history and per-comic chapter/page progress.
///
/// Mirrors Venera's 1-based chapter/page progress tracking while excluding `'local'` offline entries.
public actor HistoryStore {
    private let backend: any HistoryStorageBackend
    private var itemsByID: [String: HistoryItem] = [:]
    private var isLoaded = false

    public init(backend: any HistoryStorageBackend) {
        self.backend = backend
    }

    public init(storageURL: URL? = nil) {
        self.backend = JSONHistoryStorageBackend(fileURL: storageURL)
    }

    /// Loads persisted history records on first access.
    public func ensureLoaded() async throws {
        guard !isLoaded else { return }
        let loaded = try await backend.load()
        var map: [String: HistoryItem] = [:]
        for item in loaded where item.sourceKey != "local" {
            map[item.id] = item
        }
        itemsByID = map
        isLoaded = true
    }

    /// Returns all online reading history sorted by most recently read first.
    public func allItems() async throws -> [HistoryItem] {
        try await ensureLoaded()
        return sortedItems()
    }

    /// Returns up to `limit` most recently read comics.
    public func recentItems(limit: Int = 20) async throws -> [HistoryItem] {
        try await ensureLoaded()
        guard limit > 0 else { return [] }
        return Array(sortedItems().prefix(limit))
    }

    /// Looks up reading progress for a specific comic within a source.
    public func find(comicId: String, sourceKey: String) async throws -> HistoryItem? {
        try await ensureLoaded()
        guard sourceKey != "local" else { return nil }
        return itemsByID[Self.compositeID(comicId: comicId, sourceKey: sourceKey)]
    }

    /// Inserts or updates a history item, preserving any previously marked read episodes.
    public func upsert(_ item: HistoryItem) async throws {
        guard item.sourceKey != "local" else {
            throw AppError.unsupportedCapability(sourceKey: "local", capability: "local-history")
        }
        try await ensureLoaded()

        var merged = item
        if let existing = itemsByID[item.id] {
            merged.readEpisodes = existing.readEpisodes.union(item.readEpisodes)
        }
        itemsByID[item.id] = merged
        try await persist()
    }

    /// Records reading progress for a comic chapter/page and updates `readEpisodes`.
    @discardableResult
    public func recordProgress(
        comicId: String,
        sourceKey: String,
        title: String,
        subtitle: String? = nil,
        cover: String,
        chapterIndex: Int,
        chapterId: String? = nil,
        chapterTitle: String? = nil,
        pageIndex: Int,
        groupIndex: Int? = nil,
        maxPage: Int? = nil
    ) async throws -> HistoryItem {
        guard sourceKey != "local" else {
            throw AppError.unsupportedCapability(sourceKey: "local", capability: "local-history")
        }
        try await ensureLoaded()

        let key = Self.compositeID(comicId: comicId, sourceKey: sourceKey)
        var episodes = itemsByID[key]?.readEpisodes ?? []
        if chapterIndex >= 1 {
            episodes.insert(
                HistoryItem.readEpisodeKey(
                    chapterNumber: chapterIndex,
                    groupNumber: groupIndex
                )
            )
        }

        let updated = HistoryItem(
            comicId: comicId,
            sourceKey: sourceKey,
            title: title,
            subtitle: subtitle ?? "",
            cover: cover,
            lastReadAt: Date(),
            chapterIndex: max(0, chapterIndex),
            chapterId: chapterId,
            chapterTitle: chapterTitle,
            pageIndex: max(0, pageIndex),
            groupIndex: groupIndex,
            maxPage: maxPage,
            readEpisodes: episodes
        )
        itemsByID[key] = updated
        try await persist()
        return updated
    }

    /// Convenience helper recording reading progress directly from `ComicDetails`.
    @discardableResult
    public func recordProgress(
        for details: ComicDetails,
        chapterIndex: Int,
        chapterId: String? = nil,
        chapterTitle: String? = nil,
        pageIndex: Int,
        groupIndex: Int? = nil,
        maxPage: Int? = nil
    ) async throws -> HistoryItem {
        try await recordProgress(
            comicId: details.comicId,
            sourceKey: details.sourceKey,
            title: details.title,
            subtitle: details.subtitle ?? details.findAuthor(),
            cover: details.cover,
            chapterIndex: chapterIndex,
            chapterId: chapterId,
            chapterTitle: chapterTitle,
            pageIndex: pageIndex,
            groupIndex: groupIndex,
            maxPage: maxPage
        )
    }

    /// Refreshes comic metadata (title/subtitle/cover) while preserving chapter/page progress.
    @discardableResult
    public func updateMetadata(
        comicId: String,
        sourceKey: String,
        title: String,
        subtitle: String?,
        cover: String
    ) async throws -> HistoryItem? {
        try await ensureLoaded()
        let key = Self.compositeID(comicId: comicId, sourceKey: sourceKey)
        guard var existing = itemsByID[key] else {
            return nil
        }
        existing.title = title
        existing.subtitle = subtitle ?? ""
        existing.cover = cover
        itemsByID[key] = existing
        try await persist()
        return existing
    }

    /// Applies a batch of metadata refreshes with a single persistence write.
    ///
    /// Mirrors `removeItems` write amplification semantics: the in-memory map is
    /// mutated fully before `persist()` is called at most once. Identical refreshes
    /// are ignored so a no-op batch performs zero writes. Chapter/page progress,
    /// `chapterId`, `chapterTitle`, `lastReadAt` and `readEpisodes` are preserved.
    @discardableResult
    public func updateMetadataBatch(_ updates: [HistoryMetadataUpdate]) async throws -> [HistoryItem] {
        guard !updates.isEmpty else { return [] }
        try await ensureLoaded()

        var applied: [HistoryItem] = []
        var changed = false
        for update in updates {
            let key = Self.compositeID(comicId: update.comicId, sourceKey: update.sourceKey)
            guard var existing = itemsByID[key] else { continue }
            let newSubtitle = update.subtitle ?? ""
            guard existing.title != update.title ||
                    existing.subtitle != newSubtitle ||
                    existing.cover != update.cover else {
                continue
            }
            existing.title = update.title
            existing.subtitle = newSubtitle
            existing.cover = update.cover
            itemsByID[key] = existing
            applied.append(existing)
            changed = true
        }
        if changed {
            try await persist()
        }
        return applied
    }

    /// Deletes a single comic's reading history entry.
    public func remove(comicId: String, sourceKey: String) async throws {
        try await ensureLoaded()
        let key = Self.compositeID(comicId: comicId, sourceKey: sourceKey)
        guard itemsByID.removeValue(forKey: key) != nil else { return }
        try await persist()
    }

    /// Batch deletes the specified comics from reading history.
    public func removeItems(_ comicIDs: [ComicID]) async throws {
        guard !comicIDs.isEmpty else { return }
        try await ensureLoaded()
        var changed = false
        for comicID in comicIDs {
            let key = Self.compositeID(comicId: comicID.id, sourceKey: comicID.sourceKey)
            if itemsByID.removeValue(forKey: key) != nil {
                changed = true
            }
        }
        if changed {
            try await persist()
        }
    }

    /// Removes all reading history records.
    public func clearAll() async throws {
        try await ensureLoaded()
        guard !itemsByID.isEmpty else { return }
        itemsByID.removeAll()
        try await persist()
    }

    /// Total number of persisted history items.
    public func count() async throws -> Int {
        try await ensureLoaded()
        return itemsByID.count
    }

    private func sortedItems() -> [HistoryItem] {
        itemsByID.values.sorted { lhs, rhs in
            if lhs.lastReadAt != rhs.lastReadAt {
                return lhs.lastReadAt > rhs.lastReadAt
            }
            return lhs.id < rhs.id
        }
    }

    private func persist() async throws {
        try await backend.save(sortedItems())
    }

    private static func compositeID(comicId: String, sourceKey: String) -> String {
        "\(sourceKey)@\(comicId)"
    }
}
