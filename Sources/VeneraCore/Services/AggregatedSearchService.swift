import Foundation

/// Runs concurrent `TaskGroup` first-page searches across selected comic sources
/// and single-source paginated searches for drilldown.
public final class AggregatedSearchService: Sendable {
    public let sourceManager: ComicSourceManager

    public init(sourceManager: ComicSourceManager) {
        self.sourceManager = sourceManager
    }

    /// Searches page 1 across `sources` concurrently using `withTaskGroup`, calling
    /// `onGroupCompleted` incrementally as each source resolves while returning the final
    /// groups in the original `sources` order.
    @discardableResult
    public func searchAll(
        keyword: String,
        sources: [ComicSourceDescriptor],
        onGroupCompleted: (@Sendable (AggregatedSearchGroup) async -> Void)? = nil
    ) async -> [AggregatedSearchGroup] {
        let trimmedKeyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        let searchableSources = sources.filter { $0.isEnabled && $0.supportsSearch }
        guard !trimmedKeyword.isEmpty, !searchableSources.isEmpty else {
            return []
        }

        let orderedKeys = searchableSources.map(\.key)
        var resultsByKey: [String: AggregatedSearchGroup] = [:]

        await withTaskGroup(of: AggregatedSearchGroup.self) { group in
            for source in searchableSources {
                group.addTask { [self] in
                    let resultGroup = await self.performFirstPageSearch(
                        source: source,
                        keyword: trimmedKeyword
                    )
                    if let onGroupCompleted {
                        await onGroupCompleted(resultGroup)
                    }
                    return resultGroup
                }
            }

            for await groupResult in group {
                resultsByKey[groupResult.sourceKey] = groupResult
            }
        }

        return orderedKeys.compactMap { resultsByKey[$0] }
    }

    /// Executes a single-source search (first page or subsequent pages via `page` or `nextToken`).
    public func searchSource(
        source: ComicSourceDescriptor,
        keyword: String,
        options: [String]? = nil,
        page: Int = 1,
        nextToken: String? = nil
    ) async throws -> ComicPageResult {
        guard let searchDescriptor = source.search else {
            throw AppError.unsupportedCapability(sourceKey: source.key, capability: "search")
        }

        let resolvedOptions = options ?? searchDescriptor.options.map(\.defaultValue)
        if searchDescriptor.usesNextToken {
            return try await sourceManager.parser.searchNext(
                sourceKey: source.key,
                keyword: keyword,
                options: resolvedOptions,
                nextToken: nextToken
            )
        } else {
            return try await sourceManager.parser.search(
                sourceKey: source.key,
                keyword: keyword,
                options: resolvedOptions,
                page: max(1, page)
            )
        }
    }

    // MARK: - Helpers

    private func performFirstPageSearch(
        source: ComicSourceDescriptor,
        keyword: String
    ) async -> AggregatedSearchGroup {
        if Task.isCancelled {
            return AggregatedSearchGroup(
                sourceKey: source.key,
                sourceName: source.name,
                status: .failed(AppError.cancelled.localizedDescription)
            )
        }

        do {
            let pageResult = try await searchSource(
                source: source,
                keyword: keyword,
                options: nil,
                page: 1,
                nextToken: nil
            )
            return AggregatedSearchGroup(
                sourceKey: source.key,
                sourceName: source.name,
                status: .loaded(pageResult)
            )
        } catch is CancellationError {
            return AggregatedSearchGroup(
                sourceKey: source.key,
                sourceName: source.name,
                status: .failed(AppError.cancelled.localizedDescription)
            )
        } catch {
            return AggregatedSearchGroup(
                sourceKey: source.key,
                sourceName: source.name,
                status: .failed(Self.normalizeErrorMessage(error))
            )
        }
    }

    private static func normalizeErrorMessage(_ error: any Error) -> String {
        let message = error.localizedDescription
        if message.localizedCaseInsensitiveContains("CloudflareException") {
            return "Cloudflare verification required"
        }
        return message
    }
}
