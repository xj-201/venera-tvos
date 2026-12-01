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
    public var isLoading: Bool = false
    public var isRefreshingMetadata: Bool = false
    public var errorMessage: String?

    public init(historyStore: HistoryStore, sourceManager: ComicSourceManager) {
        self.historyStore = historyStore
        self.sourceManager = sourceManager
    }

    public func load() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            items = try await historyStore.allItems()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func deleteItem(_ item: HistoryItem) async {
        errorMessage = nil
        do {
            try await historyStore.remove(comicId: item.comicId, sourceKey: item.sourceKey)
            items.removeAll { $0.id == item.id }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func clearAll() async {
        errorMessage = nil
        do {
            try await historyStore.clearAll()
            items = []
        } catch {
            errorMessage = error.localizedDescription
        }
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
