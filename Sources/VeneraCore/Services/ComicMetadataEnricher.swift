import Foundation
import Observation

/// Lazily hydrates list `Comic` cards with detail-level metadata (such as JM's `Tag` group
/// and `likesCount`, which JM's list API omits) using bounded background concurrency and caching.
@MainActor
@Observable
public final class ComicMetadataEnricher {
    private let sourceManager: ComicSourceManager

    public private(set) var enrichedByID: [String: Comic] = [:]
    private var attemptedIDs: Set<String> = []
    private var inFlightIDs: Set<String> = []

    private let maxConcurrentRequests = 3
    private var activeRequestCount = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public init(sourceManager: ComicSourceManager) {
        self.sourceManager = sourceManager
    }

    /// Returns the enriched `Comic` if already resolved, otherwise returns `base`.
    public func comic(for base: Comic) -> Comic {
        enrichedByID[base.uniqueID] ?? base
    }

    /// Returns `true` when `comic` comes from a source whose list endpoint omits `Tag` / `likesCount`
    /// (specifically `jm` / 禁漫天堂) and has not yet been enriched.
    public nonisolated static func shouldEnrich(_ comic: Comic) -> Bool {
        let lowerKey = comic.sourceKey.lowercased()
        let isJM = lowerKey == "jm" || lowerKey.hasPrefix("jm_")
        return isJM && comic.likesCount == nil
    }

    /// Extracts card display tags preferring the explicit `"Tag"` group (as shown on comic detail pages),
    /// and merges `likesCount` and fallback fields from `ComicDetails` into `comic`.
    public nonisolated static func merge(details: ComicDetails, into comic: Comic) -> Comic {
        let preferredTagGroup = details.tagGroups.first {
            $0.namespace.caseInsensitiveCompare("Tag") == .orderedSame
        } ?? details.tagGroups.first {
            let lower = $0.namespace.lowercased()
            return lower == "tags" || lower == "标签"
        }

        let resolvedTags: [String]
        if let groupTags = preferredTagGroup?.tags.filter({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
           !groupTags.isEmpty {
            resolvedTags = groupTags
        } else {
            resolvedTags = comic.tags
        }

        return Comic(
            id: comic.id,
            sourceKey: comic.sourceKey,
            title: comic.title.isEmpty ? details.title : comic.title,
            cover: comic.cover.isEmpty ? details.cover : comic.cover,
            subtitle: (comic.subtitle?.isEmpty == false) ? comic.subtitle : details.subtitle,
            tags: resolvedTags,
            description: comic.description.isEmpty ? (details.description ?? "") : comic.description,
            maxPage: comic.maxPage ?? details.maxPage,
            language: comic.language,
            favoriteId: comic.favoriteId,
            stars: comic.stars ?? details.stars,
            likesCount: details.likesCount ?? comic.likesCount,
            favoriteCount: comic.favoriteCount
        )
    }

    /// Records already-fetched `ComicDetails` (e.g. from `ComicDetailView`) so list cards update immediately.
    public func recordLoadedDetails(_ details: ComicDetails, baseComic: Comic? = nil) {
        let base = baseComic ?? Comic(
            id: details.comicId,
            sourceKey: details.sourceKey,
            title: details.title,
            cover: details.cover,
            subtitle: details.subtitle,
            tags: [],
            description: details.description ?? "",
            maxPage: details.maxPage,
            stars: details.stars,
            likesCount: details.likesCount
        )
        let merged = Self.merge(details: details, into: base)
        enrichedByID[merged.uniqueID] = merged
        attemptedIDs.insert(merged.uniqueID)
    }

    /// Fetches detail metadata on demand for eligible cards with bounded concurrency.
    public func enrichIfNeeded(_ comic: Comic) async {
        guard Self.shouldEnrich(comic) else { return }
        let uid = comic.uniqueID
        guard enrichedByID[uid] == nil, !attemptedIDs.contains(uid), !inFlightIDs.contains(uid) else {
            return
        }

        inFlightIDs.insert(uid)
        await acquireSlot()
        defer {
            releaseSlot()
            inFlightIDs.remove(uid)
            attemptedIDs.insert(uid)
        }

        guard !Task.isCancelled else { return }
        if let details = try? await sourceManager.parser.loadComicInfo(
            sourceKey: comic.sourceKey,
            comicId: comic.id
        ) {
            enrichedByID[uid] = Self.merge(details: details, into: comic)
        }
    }

    private func acquireSlot() async {
        if activeRequestCount < maxConcurrentRequests {
            activeRequestCount += 1
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    private func releaseSlot() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.resume()
        } else {
            activeRequestCount = max(0, activeRequestCount - 1)
        }
    }
}
