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
        return requestedFields.contains { field in
            switch field {
            case .author:
                let hasAuthor = !(comic.author?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                if hasAuthor {
                    return false
                }
                let hasSubtitle = !(comic.subtitle?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                if hasSubtitle && !ComicListDisplayPreferences.requiresDetailLookup(for: .author, sourceKey: comic.sourceKey) {
                    return false
                }
                return true
            case .updatedAt:
                return (comic.updateTime?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            case .status:
                return (comic.status?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            case .commentsCount, .chapterCount, .regionAndYear, .uploaderOrGroup, .attributes:
                return true
            case .subtitle, .descriptionOrLatest, .tags, .sourceName, .engagementCount, .pageCount, .language:
                return false
            }
        }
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

        case .descriptionOrLatest:
            let trimmed = resolvedComic.description.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed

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
            if let directAuthor = resolvedComic.author?.trimmingCharacters(in: .whitespacesAndNewlines),
               !directAuthor.isEmpty {
                return directAuthor
            }
            let detailAuthor = detail?.author?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let detailAuthor, !detailAuthor.isEmpty {
                return detailAuthor
            }
            let fallbackSub = resolvedComic.subtitle?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (fallbackSub?.isEmpty == false) ? fallbackSub : nil

        case .updatedAt:
            let updated = resolvedComic.updateTime?.trimmingCharacters(in: .whitespacesAndNewlines)
                ?? detail?.updatedAt?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let updated, !updated.isEmpty else {
                return nil
            }
            return updated.hasPrefix("更新") ? updated : "更新 \(updated)"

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

        case .pageCount:
            guard let pages = resolvedComic.maxPage ?? detail?.pageCount, pages > 0 else { return nil }
            return "\(pages) 页"

        case .language:
            let lang = resolvedComic.language?.trimmingCharacters(in: .whitespacesAndNewlines)
                ?? detail?.language?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (lang?.isEmpty == false) ? lang : nil

        case .status:
            let statusText = resolvedComic.status?.trimmingCharacters(in: .whitespacesAndNewlines)
                ?? detail?.statusSummary?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (statusText?.isEmpty == false) ? statusText : nil

        case .regionAndYear:
            let regionYear = detail?.regionAndYearSummary?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (regionYear?.isEmpty == false) ? regionYear : nil

        case .uploaderOrGroup:
            let uploader = detail?.uploaderOrGroup?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (uploader?.isEmpty == false) ? uploader : nil

        case .attributes:
            var parts: [String] = []
            let statusPart = resolvedComic.status?.trimmingCharacters(in: .whitespacesAndNewlines)
                ?? detail?.statusOrCategorySummary?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let statusPart, !statusPart.isEmpty {
                parts.append(statusPart)
            }
            let language = resolvedComic.language?.trimmingCharacters(in: .whitespacesAndNewlines)
                ?? detail?.language?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let language, !language.isEmpty {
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
            return lower == "tags" || lower == "标签" || lower == "標籤"
        }

        let extraTags = (preferredTagGroup?.tags ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let attributeKeywords = ["状态", "狀態", "连载", "連載", "进度", "status", "state", "分类", "分類", "类型", "類型", "category", "type", "题材"]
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

        let statusSummary = details.findStatusText()
        let combinedAttributes: String?
        if !attributeValues.isEmpty {
            combinedAttributes = attributeValues.joined(separator: " · ")
        } else {
            combinedAttributes = statusSummary
        }

        let updatedAt = details.findDisplayUpdateText()

        return ComicCardDetailMetadata(
            author: details.findAuthor() ?? details.subtitle,
            updatedAt: updatedAt,
            chapterCount: details.chapters?.totalCount,
            commentsCount: details.commentCount,
            likesCount: details.likesCount,
            stars: details.stars,
            statusOrCategorySummary: combinedAttributes,
            statusSummary: statusSummary,
            regionAndYearSummary: details.findRegionAndYearText(),
            uploaderOrGroup: details.findUploaderOrGroupText(),
            pageCount: details.findPageCount(),
            language: details.findLanguageText(),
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
            favoriteCount: comic.favoriteCount,
            updateTime: comic.updateTime ?? details.findDisplayUpdateText(),
            status: comic.status ?? details.findStatusText(),
            author: comic.author ?? details.findAuthor()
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
