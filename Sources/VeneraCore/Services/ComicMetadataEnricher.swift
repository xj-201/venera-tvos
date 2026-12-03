import Foundation
import Observation

/// Lazily hydrates list `Comic` cards with detail-level metadata (such as JM's `Tag` group
/// and `likesCount`, which JM's list API omits) using bounded background concurrency and caching.
@MainActor
@Observable
public final class ComicMetadataEnricher {
    private let sourceManager: ComicSourceManager

    public private(set) var enrichedByID: [String: Comic] = [:]
    public private(set) var detailMetadataByID: [String: ComicCardDetailMetadata] = [:]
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
    /// Returns `true` when background `loadComicInfo` enrichment must be skipped
    /// (for example CopyManga / HotManga to avoid triggering HTTP 210 rate-limits).
    public nonisolated static func shouldSkipBackgroundEnrichment(sourceKey: String) -> Bool {
        let lower = sourceKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower == "copy_manga"
            || lower.hasPrefix("copy_manga_")
            || lower == "hot_manga"
            || lower.hasPrefix("hot_manga_")
    }

    public nonisolated static func shouldEnrich(_ comic: Comic) -> Bool {
        let lowerKey = comic.sourceKey.lowercased()
        let isJM = lowerKey == "jm" || lowerKey.hasPrefix("jm_")
        return isJM && comic.likesCount == nil
    }

    public nonisolated static func shouldEnrich(
        _ comic: Comic,
        requestedFields: [ComicListDisplayField]
    ) -> Bool {
        if Self.shouldEnrich(comic) {
            return true
        }
        guard !shouldSkipBackgroundEnrichment(sourceKey: comic.sourceKey) else {
            return false
        }
        return requestedFields.contains(where: \.requiresDetailLookup)
    }

    /// Returns cached detail-derived metadata for `comic`, if available.
    public func detailMetadata(for comic: Comic) -> ComicCardDetailMetadata? {
        detailMetadataByID[comic.uniqueID]
    }

    /// Formats a single requested `ComicListDisplayField` line for a card using both `Comic` and cached `ComicCardDetailMetadata`.
    public func displayLine(
        for field: ComicListDisplayField,
        comic: Comic,
        sourceName: String? = nil
    ) -> String? {
        let resolvedComic = self.comic(for: comic)
        let detail = detailMetadataByID[comic.uniqueID]

        switch field {
        case .subtitle:
            let trimmed = resolvedComic.subtitle?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (trimmed?.isEmpty == false) ? trimmed : nil

        case .tags:
            let tags = resolvedComic.tags.isEmpty ? (detail?.extraTags ?? []) : resolvedComic.tags
            let cleaned = tags
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            guard !cleaned.isEmpty else { return nil }
            return cleaned.prefix(3).joined(separator: " · ")

        case .sourceName:
            let trimmed = sourceName?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let trimmed, !trimmed.isEmpty {
                return trimmed
            }
            return resolvedComic.sourceKey

        case .author:
            let trimmed = detail?.author?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (trimmed?.isEmpty == false) ? trimmed : nil

        case .updatedAt:
            guard let updated = detail?.updatedAt?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !updated.isEmpty else {
                return nil
            }
            return "更新 \(updated)"

        case .engagementCount:
            guard let metric = resolvedComic.preferredEngagementMetric else {
                return nil
            }
            let label = metric.isLikes ? "点赞" : "收藏"
            return "\(label) \(Comic.formatCompactCount(metric.count))"

        case .commentsCount:
            guard let count = detail?.commentsCount else { return nil }
            return "评论 \(Comic.formatCompactCount(count))"

        case .chapterCount:
            guard let count = detail?.chapterCount, count > 0 else { return nil }
            return "\(count) 章"

        case .attributes:
            var parts: [String] = []
            if let status = detail?.statusOrCategorySummary?.trimmingCharacters(in: .whitespacesAndNewlines),
               !status.isEmpty {
                parts.append(status)
            }
            if let language = resolvedComic.language?.trimmingCharacters(in: .whitespacesAndNewlines),
               !language.isEmpty {
                parts.append(language)
            }
            if let stars = resolvedComic.stars ?? detail?.stars, stars > 0 {
                parts.append(String(format: "%.1f★", stars))
            }
            guard !parts.isEmpty else { return nil }
            return parts.joined(separator: " · ")
        }
    }

    /// Extracts structured detail metadata from `ComicDetails` for card rendering.
    public nonisolated static func extractDetailMetadata(from details: ComicDetails) -> ComicCardDetailMetadata {
        let preferredTagGroup = details.tagGroups.first {
            $0.namespace.caseInsensitiveCompare("Tag") == .orderedSame
        } ?? details.tagGroups.first {
            let lower = $0.namespace.lowercased()
            return lower == "tags" || lower == "标签"
        }

        let extraTags = (preferredTagGroup?.tags ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let attributeKeywords = ["状态", "连载", "进度", "status", "state", "分类", "类型", "category", "type", "题材"]
        var attributeValues: [String] = []
        for group in details.tagGroups {
            let lowerNS = group.namespace.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard attributeKeywords.contains(where: { lowerNS.contains($0) }) else { continue }
            for tag in group.tags {
                let cleaned = tag.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty, !attributeValues.contains(cleaned) {
                    attributeValues.append(cleaned)
                    if attributeValues.count >= 2 {
                        break
                    }
                }
            }
            if attributeValues.count >= 2 {
                break
            }
        }

        let statusSummary = attributeValues.isEmpty ? nil : attributeValues.joined(separator: " · ")
        let updatedAt = details.findUpdateTime() ?? details.updateTime ?? details.uploadTime

        return ComicCardDetailMetadata(
            author: details.findAuthor(),
            updatedAt: updatedAt,
            chapterCount: details.chapters?.totalCount,
            commentsCount: details.commentCount,
            likesCount: details.likesCount,
            stars: details.stars,
            statusOrCategorySummary: statusSummary,
            extraTags: extraTags
        )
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
        detailMetadataByID[merged.uniqueID] = Self.extractDetailMetadata(from: details)
        attemptedIDs.insert(merged.uniqueID)
    }

    /// Fetches detail metadata on demand for eligible cards with bounded concurrency.
    public func enrichIfNeeded(
        _ comic: Comic,
        requestedFields: [ComicListDisplayField] = []
    ) async {
        guard Self.shouldEnrich(comic, requestedFields: requestedFields) else { return }
        let uid = comic.uniqueID
        guard detailMetadataByID[uid] == nil, !attemptedIDs.contains(uid), !inFlightIDs.contains(uid) else {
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
            detailMetadataByID[uid] = Self.extractDetailMetadata(from: details)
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
