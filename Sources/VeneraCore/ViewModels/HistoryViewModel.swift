import Foundation
import Observation

/// ViewModel managing the online reading history tab: listing recent comics,
/// deleting entries, clearing history, and refreshing metadata from sources.
@MainActor
@Observable
public final class HistoryViewModel {
    private let historyStore: HistoryStore
    private let sourceManager: ComicSourceManager

    public var items: [HistoryItem] = []
    public private(set) var totalStoredCount: Int = 0
    public var isLoading: Bool = false
    public var isRefreshingMetadata: Bool = false
    public var errorMessage: String?

    private var allLoadedItems: [HistoryItem] = []
    private var disabledSourceKeys: Set<String> = []

    /// Bounds concurrent `loadComicInfo` calls. A long history list must not fan out
    /// unbounded JS/network work on tvOS; four in flight balances refresh latency
    /// against JSEngine and network pressure while keeping the UI responsive.
    private static let metadataRefreshConcurrencyLimit = 4

    public var hiddenDisabledCount: Int {
        max(0, totalStoredCount - items.count)
    }

    public init(historyStore: HistoryStore, sourceManager: ComicSourceManager) {
        self.historyStore = historyStore
        self.sourceManager = sourceManager
    }

    public func updateSources(_ allSources: [ComicSourceDescriptor]) {
        disabledSourceKeys = Set(allSources.filter { !$0.isEnabled }.map(\.key))
        applySourceFilter()
    }

    public func load() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let loaded = try await historyStore.allItems()
            let allSources = await sourceManager.allSources
            disabledSourceKeys = Set(allSources.filter { !$0.isEnabled }.map(\.key))
            allLoadedItems = loaded
            totalStoredCount = loaded.count
            applySourceFilter()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func deleteItem(_ item: HistoryItem) async {
        errorMessage = nil
        do {
            try await historyStore.remove(comicId: item.comicId, sourceKey: item.sourceKey)
            allLoadedItems.removeAll { $0.id == item.id }
            totalStoredCount = allLoadedItems.count
            applySourceFilter()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func clearAll() async {
        errorMessage = nil
        do {
            try await historyStore.clearAll()
            allLoadedItems = []
            totalStoredCount = 0
            items = []
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func applySourceFilter() {
        guard !disabledSourceKeys.isEmpty else {
            items = allLoadedItems
            return
        }
        items = allLoadedItems.filter { !disabledSourceKeys.contains($0.sourceKey) }
    }

    /// Refreshes title, subtitle, and cover from comic sources while preserving reading progress.
    /// Details are loaded with bounded concurrency; all changed metadata is written back
    /// in one batch instead of one full-file rewrite per history entry.
    public func refreshAllMetadata() async {
        guard !isRefreshingMetadata else { return }
        isRefreshingMetadata = true
        errorMessage = nil
        defer { isRefreshingMetadata = false }

        let snapshot = items
        var eligible: [HistoryItem] = []
        for entry in snapshot {
            if await sourceManager.source(forKey: entry.sourceKey)?.isEnabled == true {
                eligible.append(entry)
            }
        }
        guard !eligible.isEmpty else {
            await load()
            return
        }

        let parser = sourceManager.parser
        let limit = Self.metadataRefreshConcurrencyLimit
        let updates = await withTaskGroup(
            of: HistoryMetadataUpdate?.self,
            returning: [HistoryMetadataUpdate].self
        ) { group in
            var iterator = eligible.makeIterator()
            var inFlight = 0
            var collected: [HistoryMetadataUpdate] = []

            // Best-effort per item matches the previous behavior: an unavailable source
            // leaves that entry's stored metadata untouched.
            while inFlight < limit, let entry = iterator.next() {
                group.addTask {
                    guard let details = try? await parser.loadComicInfo(
                        sourceKey: entry.sourceKey,
                        comicId: entry.comicId
                    ) else { return nil }
                    return HistoryMetadataUpdate(
                        comicId: entry.comicId,
                        sourceKey: entry.sourceKey,
                        title: details.title,
                        subtitle: details.subtitle ?? details.findAuthor(),
                        cover: details.cover
                    )
                }
                inFlight += 1
            }
            while let result = await group.next() {
                inFlight -= 1
                if let update = result {
                    collected.append(update)
                }
                if let entry = iterator.next() {
                    group.addTask {
                        guard let details = try? await parser.loadComicInfo(
                            sourceKey: entry.sourceKey,
                            comicId: entry.comicId
                        ) else { return nil }
                        return HistoryMetadataUpdate(
                            comicId: entry.comicId,
                            sourceKey: entry.sourceKey,
                            title: details.title,
                            subtitle: details.subtitle ?? details.findAuthor(),
                            cover: details.cover
                        )
                    }
                    inFlight += 1
                }
            }
            return collected
        }

        if !updates.isEmpty {
            do {
                try await historyStore.updateMetadataBatch(updates)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        await load()
    }
}
