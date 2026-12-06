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
    public func refreshAllMetadata() async {
        guard !isRefreshingMetadata else { return }
        isRefreshingMetadata = true
        errorMessage = nil
        defer { isRefreshingMetadata = false }

        let snapshot = items
        for entry in snapshot {
            guard await sourceManager.source(forKey: entry.sourceKey)?.isEnabled == true else {
                continue
            }
            if let details = try? await sourceManager.parser.loadComicInfo(
                sourceKey: entry.sourceKey,
                comicId: entry.comicId
            ) {
                _ = try? await historyStore.updateMetadata(
                    comicId: entry.comicId,
                    sourceKey: entry.sourceKey,
                    title: details.title,
                    subtitle: details.subtitle ?? details.findAuthor(),
                    cover: details.cover
                )
            }
        }

        await load()
    }
}
