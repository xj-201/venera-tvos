import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
#if canImport(ImageIO)
import ImageIO
#endif
#if canImport(CryptoKit)
import CryptoKit
#endif

/// Summary of an automatic or manual disk-cache cleanup pass.
public struct ImageCacheCleanupReport: Hashable, Sendable {
    public let removedFilesCount: Int
    public let freedBytes: Int64
    public let remainingBytes: Int64

    public init(removedFilesCount: Int, freedBytes: Int64, remainingBytes: Int64) {
        self.removedFilesCount = removedFilesCount
        self.freedBytes = freedBytes
        self.remainingBytes = remainingBytes
    }
}

/// Shared `UserDefaults` keys, defaults, and presets for online image cache limits and automatic cleanup.
public enum ImageCachePreferences {
    public static let maxCacheSizeMBKey = "venera.tvos.maxCacheSizeMB"
    public static let autoClearEnabledKey = "venera.tvos.autoClearCacheEnabled"
    public static let maxAgeDaysKey = "venera.tvos.cacheMaxAgeDays"
    public static let lastCleanupAtKey = "venera.tvos.lastCacheCleanupAt"

    public static let defaultMaxCacheSizeMB = 512
    public static let defaultAutoClearEnabled = true
    public static let defaultMaxAgeDays = 7

    public static let allowedMaxSizeMBPresets: [Int] = [128, 256, 512, 1024, 2048]
    public static let allowedMaxAgeDaysPresets: [Int] = [1, 3, 7, 14, 30]

    public static func clampedMaxSizeMB(_ mb: Int) -> Int {
        max(64, mb)
    }

    public static func clampedMaxAgeDays(_ days: Int) -> Int {
        max(1, days)
    }
}

/// A single in-flight download shared by every waiter of one cache key.
///
/// Ownership: the registration lives in `ImageCacheService.inFlightDataTasks` until the
/// download task itself terminates. No waiter's return or cancellation removes it early.
/// `token` is a fresh UUID per download, letting the task remove only its own registration
/// and never a later replacement registered for the same key (and it is `Sendable`).
private struct InFlightDownload {
    let task: Task<Data, any Error>
    let token: UUID
}

/// Online-only image caching and 4K tvOS downsampling service.
///
/// Combines a memory `NSCache` (bounded by byte cost), a bounded disk cache inside the system
/// `Caches` directory (never permanent offline storage), in-flight request deduplication,
/// Venera JS `onImageLoad` / `onThumbnailLoad` / `onResponse` / `modifyImage` hooks,
/// and `CGImageSource` hardware-friendly downsampling for Apple TV 4K memory ceilings.
public actor ImageCacheService {
    public let cacheDirectory: URL
    private let networkClient: NetworkClient
    private let sourceManager: ComicSourceManager?
    /// Optional test seam. When set, it replaces the network-backed page/thumbnail loader but
    /// keeps the exact same dedup, validation and cache-write lifecycle. Defaults to `nil`, so
    /// production behaviour (and every existing caller) still goes through `NetworkClient`.
    private let customDownloadLoader: (@Sendable (String) async throws -> Data)?

    private let dataCache = LockedDataMemoryCache()
    #if canImport(CoreGraphics)
    private let decodedImageCache = LockedCGImageMemoryCache()
    #endif

    private var inFlightDataTasks: [String: InFlightDownload] = [:]
    /// Diagnostic-only tally of successful token-checked removals per key (internal, @testable).
    /// A correct lifecycle removes exactly once per shared download; a "any waiter return removes"
    /// regression would either bypass this counter (count stays 0) or double-count (count > 1).
    private var registrationRemovals: [String: Int] = [:]
    private var maxDiskSizeBytes: Int64
    private var autoCleanupEnabled: Bool
    private var maxDiskAgeDays: Int
    private var recentActivePageFileNames: [String: Date] = [:]
    private var writesSinceLastCleanup: Int = 0
    private var lastAutomaticCleanupDate: Date = .distantPast
    private var estimatedDiskBytes: Int64?
    private var fileManager: FileManager { .default }

    public init(
        networkClient: NetworkClient,
        sourceManager: ComicSourceManager? = nil,
        cacheDirectory: URL? = nil,
        maxMemoryDataMB: Int = 96,
        maxMemoryDecodedMB: Int = 128,
        maxDiskSizeMB: Int = ImageCachePreferences.defaultMaxCacheSizeMB,
        autoCleanupEnabled: Bool = ImageCachePreferences.defaultAutoClearEnabled,
        maxDiskAgeDays: Int = ImageCachePreferences.defaultMaxAgeDays,
        downloadLoader: (@Sendable (String) async throws -> Data)? = nil
    ) {
        self.networkClient = networkClient
        self.sourceManager = sourceManager
        self.customDownloadLoader = downloadLoader
        if let cacheDirectory {
            self.cacheDirectory = cacheDirectory
        } else {
            let cachesDir = FileManager.default.urls(
                for: .cachesDirectory,
                in: .userDomainMask
            ).first ?? FileManager.default.temporaryDirectory
            self.cacheDirectory = cachesDir.appendingPathComponent("VeneraImageCache", isDirectory: true)
        }
        self.maxDiskSizeBytes = Int64(max(16, maxDiskSizeMB)) * 1024 * 1024
        self.autoCleanupEnabled = autoCleanupEnabled
        self.maxDiskAgeDays = ImageCachePreferences.clampedMaxAgeDays(maxDiskAgeDays)
        self.dataCache.configure(totalCostLimit: max(8, maxMemoryDataMB) * 1024 * 1024, countLimit: 256)
        #if canImport(CoreGraphics)
        self.decodedImageCache.configure(totalCostLimit: max(8, maxMemoryDecodedMB) * 1024 * 1024, countLimit: 120)
        #endif
        try? FileManager.default.createDirectory(at: self.cacheDirectory, withIntermediateDirectories: true)
    }

    // MARK: - Public Loading APIs

    /// Loads and caches a comic page image, applying source `onImageLoad`, `onResponse`,
    /// `modifyImage`, and `onLoadFailed` hooks when present.
    public func loadPageImageData(
        imageKey: String,
        sourceKey: String?,
        comicId: String,
        episodeId: String?
    ) async throws -> Data {
        let cacheKey = Self.pageCacheKey(
            imageKey: imageKey,
            sourceKey: sourceKey,
            comicId: comicId,
            episodeId: episodeId
        )
        markPageKeyActive(cacheKey)
        return try await fetchCachedOrDownload(cacheKey: cacheKey) { [self] in
            try await self.downloadPageImageData(
                imageKey: imageKey,
                sourceKey: sourceKey,
                comicId: comicId,
                episodeId: episodeId
            )
        }
    }

    /// Loads and caches a cover or thumbnail image, applying `onThumbnailLoad` if configured.
    public func loadThumbnailData(
        url rawURL: String,
        sourceKey: String?,
        comicId: String? = nil
    ) async throws -> Data {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw AppError.imageLoadFailed("Empty thumbnail URL")
        }
        let cacheKey = Self.thumbnailCacheKey(url: trimmed, sourceKey: sourceKey, comicId: comicId)
        return try await fetchCachedOrDownload(cacheKey: cacheKey) { [self] in
            try await self.downloadThumbnailData(url: trimmed, sourceKey: sourceKey, comicId: comicId)
        }
    }

    /// Returns cached bytes from memory or disk without hitting the network.
    public func cachedData(forKey cacheKey: String) -> Data? {
        if let memoryData = dataCache.data(forKey: cacheKey) {
            return memoryData
        }
        let diskURL = diskFileURL(forKey: cacheKey)
        guard fileManager.fileExists(atPath: diskURL.path),
              let data = try? Data(contentsOf: diskURL),
              !data.isEmpty else {
            return nil
        }
        touchDiskFile(at: diskURL)
        if cacheKey.hasPrefix("page:") {
            markPageKeyActive(cacheKey)
        }
        dataCache.setData(data, forKey: cacheKey)
        return data
    }

    #if canImport(CoreGraphics) && canImport(ImageIO)
    /// Decodes and caches a downsampled `CGImage` capped at `maxPixelSize` on its longest edge
    /// to stay safely within Apple TV 4K memory limits.
    public func downsampledCGImage(
        forKey cacheKey: String,
        data: Data,
        maxPixelSize: Int = 3840
    ) -> CGImage? {
        let clampedPixels = max(64, maxPixelSize)
        let decodedKey = "\(cacheKey)#px\(clampedPixels)"
        if let cached = decodedImageCache.image(forKey: decodedKey) {
            return cached
        }
        guard let image = Self.downsampleCGImage(data: data, maxPixelSize: clampedPixels) else {
            return nil
        }
        let estimatedBytes = image.bytesPerRow * image.height
        decodedImageCache.setImage(image, forKey: decodedKey, cost: max(1, estimatedBytes))
        return image
    }

    /// Convenience helper loading thumbnail bytes and decoding a downsampled `CGImage`.
    public func loadThumbnailCGImage(
        url: String,
        sourceKey: String?,
        comicId: String? = nil,
        maxPixelSize: Int = 720
    ) async throws -> CGImage {
        let data = try await loadThumbnailData(url: url, sourceKey: sourceKey, comicId: comicId)
        let key = Self.thumbnailCacheKey(url: url, sourceKey: sourceKey, comicId: comicId)
        guard let image = downsampledCGImage(forKey: key, data: data, maxPixelSize: maxPixelSize) else {
            throw AppError.imageLoadFailed("Failed to decode thumbnail image")
        }
        return image
    }

    /// Convenience helper loading comic page bytes and decoding a downsampled `CGImage`.
    public func loadPageCGImage(
        imageKey: String,
        sourceKey: String?,
        comicId: String,
        episodeId: String?,
        maxPixelSize: Int = 3840
    ) async throws -> CGImage {
        let data = try await loadPageImageData(
            imageKey: imageKey,
            sourceKey: sourceKey,
            comicId: comicId,
            episodeId: episodeId
        )
        let key = Self.pageCacheKey(
            imageKey: imageKey,
            sourceKey: sourceKey,
            comicId: comicId,
            episodeId: episodeId
        )
        guard let image = downsampledCGImage(forKey: key, data: data, maxPixelSize: maxPixelSize) else {
            throw AppError.imageLoadFailed("Failed to decode comic page image")
        }
        return image
    }

    /// Performs `CGImageSource` incremental thumbnail downsampling without allocating a full-res bitmap.
    public static func downsampleCGImage(data: Data, maxPixelSize: Int) -> CGImage? {
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            return nil
        }

        // Check intrinsic dimensions first so small images are not unnecessarily upscaled.
        var targetMaxPixel = max(64, maxPixelSize)
        if let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = properties[kCGImagePropertyPixelWidth] as? Int,
           let height = properties[kCGImagePropertyPixelHeight] as? Int {
            let maxDimension = max(width, height)
            if maxDimension > 0 && maxDimension < targetMaxPixel {
                targetMaxPixel = maxDimension
            }
        }

        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: targetMaxPixel,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary)
    }
    #endif

    // MARK: - Cache Management

    /// Synchronizes automatic cleanup policy settings without scanning disk unless requested.
    public func configureAutomaticCleanup(
        enabled: Bool,
        maxDiskSizeMB: Int,
        maxAgeDays: Int
    ) {
        autoCleanupEnabled = enabled
        maxDiskSizeBytes = Int64(max(16, maxDiskSizeMB)) * 1024 * 1024
        maxDiskAgeDays = ImageCachePreferences.clampedMaxAgeDays(maxAgeDays)
    }

    /// Updates the disk cache ceiling in megabytes and evicts oldest entries when automatic cleanup is enabled.
    public func setMaxDiskSizeMB(_ mb: Int) {
        maxDiskSizeBytes = Int64(max(16, mb)) * 1024 * 1024
        if autoCleanupEnabled {
            _ = pruneCache(maxBytes: maxDiskSizeBytes, maxAgeDays: maxDiskAgeDays)
        }
    }

    /// Updates automatic retention age in days and prunes expired entries when automatic cleanup is enabled.
    public func setMaxDiskAgeDays(_ days: Int) {
        maxDiskAgeDays = ImageCachePreferences.clampedMaxAgeDays(days)
        if autoCleanupEnabled {
            _ = pruneCache(maxBytes: maxDiskSizeBytes, maxAgeDays: maxDiskAgeDays)
        }
    }

    /// Runs automatic LRU + expiration disk pruning if enabled (or always when `force == true`).
    @discardableResult
    public func performAutomaticCleanupIfNeeded(force: Bool = false) -> ImageCacheCleanupReport {
        guard force || autoCleanupEnabled else {
            return ImageCacheCleanupReport(
                removedFilesCount: 0,
                freedBytes: 0,
                remainingBytes: currentDiskUsageBytes()
            )
        }
        return pruneCache(maxBytes: maxDiskSizeBytes, maxAgeDays: maxDiskAgeDays)
    }

    /// Evicts expired files older than `maxAgeDays` first, then removes oldest-modified files
    /// until disk footprint fits within `maxBytes` (target 80% of ceiling), preserving active reader pages when possible.
    @discardableResult
    public func pruneCache(
        maxBytes: Int64? = nil,
        maxAgeDays: Int? = nil
    ) -> ImageCacheCleanupReport {
        let effectiveMaxBytes = max(0, maxBytes ?? maxDiskSizeBytes)
        let effectiveMaxAgeDays = maxAgeDays ?? maxDiskAgeDays
        lastAutomaticCleanupDate = Date()
        writesSinceLastCleanup = 0

        guard let entries = try? fileManager.contentsOfDirectory(
            at: cacheDirectory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return ImageCacheCleanupReport(removedFilesCount: 0, freedBytes: 0, remainingBytes: 0)
        }

        let now = Date()
        pruneExpiredActiveMarkers(now: now)
        let inFlightNames = Set(inFlightDataTasks.keys.map { Self.sha256Hex($0) })
        let protectedNames = inFlightNames.union(recentActivePageFileNames.keys)

        struct DiskEntry {
            let url: URL
            let fileName: String
            let size: Int64
            let modified: Date
            let isProtected: Bool
            let isInFlight: Bool
        }

        var files: [DiskEntry] = []
        var totalSize: Int64 = 0
        for url in entries {
            guard let values = try? url.resourceValues(
                forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
            ), values.isRegularFile == true else {
                continue
            }
            let size = Int64(values.fileSize ?? 0)
            let modified = values.contentModificationDate ?? .distantPast
            let fileName = url.lastPathComponent
            files.append(
                DiskEntry(
                    url: url,
                    fileName: fileName,
                    size: size,
                    modified: modified,
                    isProtected: protectedNames.contains(fileName),
                    isInFlight: inFlightNames.contains(fileName)
                )
            )
            totalSize += size
        }

        var removedCount = 0
        var freedBytes: Int64 = 0
        var surviving: [DiskEntry] = []

        if effectiveMaxAgeDays > 0 {
            let cutoff = now.addingTimeInterval(-TimeInterval(effectiveMaxAgeDays) * 86_400)
            for file in files {
                if !file.isProtected && file.modified < cutoff {
                    if (try? fileManager.removeItem(at: file.url)) != nil {
                        removedCount += 1
                        freedBytes += file.size
                        totalSize = max(0, totalSize - file.size)
                        continue
                    }
                }
                surviving.append(file)
            }
        } else {
            surviving = files
        }

        if totalSize > effectiveMaxBytes {
            let targetSize = Int64(Double(effectiveMaxBytes) * 0.8)
            let unprotectedSorted = surviving
                .filter { !$0.isProtected }
                .sorted { $0.modified < $1.modified }
            var removedURLs: Set<URL> = []

            for file in unprotectedSorted {
                guard totalSize > targetSize else { break }
                if (try? fileManager.removeItem(at: file.url)) != nil {
                    removedURLs.insert(file.url)
                    removedCount += 1
                    freedBytes += file.size
                    totalSize = max(0, totalSize - file.size)
                }
            }

            if totalSize > effectiveMaxBytes {
                let fallbackProtected = surviving
                    .filter { $0.isProtected && !$0.isInFlight && !removedURLs.contains($0.url) }
                    .sorted { $0.modified < $1.modified }
                for file in fallbackProtected {
                    guard totalSize > effectiveMaxBytes else { break }
                    if (try? fileManager.removeItem(at: file.url)) != nil {
                        removedCount += 1
                        freedBytes += file.size
                        totalSize = max(0, totalSize - file.size)
                    }
                }
            }
        }

        let remaining = max(0, totalSize)
        estimatedDiskBytes = remaining
        return ImageCacheCleanupReport(
            removedFilesCount: removedCount,
            freedBytes: freedBytes,
            remainingBytes: remaining
        )
    }

    /// Computes current on-disk cache footprint in bytes.
    public func currentDiskUsageBytes() -> Int64 {
        guard let enumerator = fileManager.enumerator(
            at: cacheDirectory,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            estimatedDiskBytes = 0
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                  values.isRegularFile == true,
                  let size = values.fileSize else {
                continue
            }
            total += Int64(size)
        }
        estimatedDiskBytes = total
        return total
    }

    /// Purges both memory `NSCache` entries and the online disk cache directory.
    ///
    /// Interaction with the owner semantics: `clearCache()` is the ONLY public path that cancels the
    /// service-owned shared download itself (waiter cancellation never does). It cancels every
    /// in-flight task and then drops all registrations with `removeAll()` under actor isolation, so
    /// no owner entry/token can survive the clear. Each cancelled task later unwinds through
    /// `makeDownloadTask`'s `catch`, whose `removeInFlightRegistration` is a no-op because the entry
    /// is already gone; and if a fresh download for the same key were registered in between, the
    /// token check would stop the stale task from removing that newer entry. Net: no residue, and
    /// every waiter of a cleared download observes a cancellation error rather than stale bytes.
    public func clearCache() throws {
        for download in inFlightDataTasks.values {
            download.task.cancel()
        }
        inFlightDataTasks.removeAll()
        recentActivePageFileNames.removeAll()
        dataCache.removeAll()
        #if canImport(CoreGraphics)
        decodedImageCache.removeAll()
        #endif
        if fileManager.fileExists(atPath: cacheDirectory.path) {
            try fileManager.removeItem(at: cacheDirectory)
        }
        try fileManager.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        estimatedDiskBytes = 0
    }

    // MARK: - Cache Keys

    public static func pageCacheKey(
        imageKey: String,
        sourceKey: String?,
        comicId: String,
        episodeId: String?
    ) -> String {
        "page:\(sourceKey ?? "direct"):\(comicId):\(episodeId ?? "0"):\(imageKey)"
    }

    public static func thumbnailCacheKey(
        url: String,
        sourceKey: String?,
        comicId: String? = nil
    ) -> String {
        if let comicId, !comicId.isEmpty {
            return "thumb:\(sourceKey ?? "direct"):\(comicId):\(url)"
        }
        return "thumb:\(sourceKey ?? "direct"):\(url)"
    }

    // MARK: - Private Download & Deduplication

    /// Returns cached bytes, or joins/creates one shared download for `cacheKey`.
    ///
    /// Waiter-cancellation policy: cancelling any waiter's task never cancels the shared
    /// download. The download belongs to this service, not to the caller that happened to
    /// create it, so an abandoned prefetch cannot tear down a download other readers need.
    /// `Task.value` does not observe the awaiting task's cancellation flag, so a cancelled
    /// waiter still receives the same shared result (or the same error); no waiter can make
    /// a second download start for the same key.
    private func fetchCachedOrDownload(
        cacheKey: String,
        loader: @escaping @Sendable () async throws -> Data
    ) async throws -> Data {
        if let cached = cachedData(forKey: cacheKey) {
            return cached
        }

        let download: InFlightDownload
        if let existing = inFlightDataTasks[cacheKey] {
            download = existing
        } else {
            let token = UUID()
            let task = makeDownloadTask(cacheKey: cacheKey, token: token, loader: loader)
            download = InFlightDownload(task: task, token: token)
            inFlightDataTasks[cacheKey] = download
        }

        // There is deliberately no `defer { removeValue }` here: this frame is a waiter,
        // not the owner. The download task removes its own registration on termination.
        return try await download.task.value
    }

    /// Creates the one structured-owner download task for a cache key.
    ///
    /// `Task {}` inherits this actor's isolation and priority but NOT the creator's
    /// cancellation (unlike `async let`/task groups), which is what makes the "waiter cancel
    /// does not affect the shared download" policy hold. Validation and the single cache
    /// write happen here, inside the task, so every waiter observes identical semantics.
    private func makeDownloadTask(
        cacheKey: String,
        token: UUID,
        loader: @escaping @Sendable () async throws -> Data
    ) -> Task<Data, any Error> {
        let injectedLoader = customDownloadLoader
        return Task { [weak self] in
            guard let self else {
                throw AppError.cancelled
            }
            do {
                let data: Data
                if let injectedLoader {
                    data = try await injectedLoader(cacheKey)
                } else {
                    data = try await loader()
                }
                guard !data.isEmpty else {
                    throw AppError.imageLoadFailed("Downloaded image payload was empty")
                }
                // Single cache-write point: validated bytes are stored exactly once, by the
                // shared task, before its registration is removed. Failures (including user
                // cancellation) never reach this line, so bad data is never persisted.
                await self.storeData(data, forKey: cacheKey)
                await self.removeInFlightRegistration(forKey: cacheKey, token: token)
                return data
            } catch {
                // Registration is removed here too, so a failed/cancelled download never
                // leaves a stale entry that would mask a later retry.
                await self.removeInFlightRegistration(forKey: cacheKey, token: token)
                throw error
            }
        }
    }

    /// Removes a registration only if it still belongs to the terminating task's token.
    private func removeInFlightRegistration(forKey cacheKey: String, token: UUID) {
        guard let current = inFlightDataTasks[cacheKey], current.token == token else { return }
        inFlightDataTasks.removeValue(forKey: cacheKey)
        registrationRemovals[cacheKey, default: 0] += 1
    }

    /// Lifecycle diagnostic used by `ImageCacheLifecycleWP08CTests` (internal, @testable only).
    /// Reports whether a shared download is registered for `cacheKey` right now.
    internal func isDownloadInFlight(forKey cacheKey: String) -> Bool {
        inFlightDataTasks[cacheKey] != nil
    }

    /// Lifecycle diagnostic used by `ImageCacheLifecycleWP08CTests` (internal, @testable only).
    /// How many token-checked removals have completed for `cacheKey`; must be exactly 1 per download.
    internal func registrationRemovalCount(forKey cacheKey: String) -> Int {
        registrationRemovals[cacheKey] ?? 0
    }

    private func downloadPageImageData(
        imageKey: String,
        sourceKey: String?,
        comicId: String,
        episodeId: String?
    ) async throws -> Data {
        var config: ImageLoadingConfig
        if let sourceKey, let sourceManager {
            config = try await sourceManager.parser.getImageLoadingConfig(
                sourceKey: sourceKey,
                imageKey: imageKey,
                comicId: comicId,
                episodeId: episodeId
            )
        } else {
            config = ImageLoadingConfig()
        }

        var retriesRemaining = 4
        while true {
            let currentToken = config.hookToken
            do {
                let targetURL = config.url ?? imageKey
                let response = try await networkClient.fetchData(
                    url: targetURL,
                    method: config.method ?? "GET",
                    headers: config.headers,
                    bodyData: config.bodyData,
                    bodyString: config.bodyString,
                    sourceKey: sourceKey
                )
                guard (200..<300).contains(response.statusCode) else {
                    throw AppError.httpError(statusCode: response.statusCode, message: "Image fetch failed")
                }

                var processed = response.data
                if config.hasOnResponseHook, let currentToken, let sourceManager {
                    processed = try await sourceManager.engine.invokeImageOnResponse(
                        hookToken: currentToken,
                        data: processed
                    )
                }
                if let modifyScript = config.modifyImageScript, !modifyScript.isEmpty, let sourceManager {
                    processed = try await sourceManager.engine.modifyImage(
                        data: processed,
                        script: modifyScript
                    )
                }

                if let currentToken, let sourceManager {
                    await sourceManager.engine.releaseImageHook(hookToken: currentToken)
                }
                return processed
            } catch {
                if config.hasOnLoadFailedHook,
                   let currentToken,
                   let sourceManager,
                   retriesRemaining > 0,
                   let nextConfig = try? await sourceManager.engine.invokeImageOnLoadFailed(hookToken: currentToken) {
                    await sourceManager.engine.releaseImageHook(hookToken: currentToken)
                    config = nextConfig
                    retriesRemaining -= 1
                    continue
                }
                if let currentToken, let sourceManager {
                    await sourceManager.engine.releaseImageHook(hookToken: currentToken)
                }
                throw error
            }
        }
    }

    private func downloadThumbnailData(
        url rawURL: String,
        sourceKey: String?,
        comicId: String?
    ) async throws -> Data {
        var config = ImageLoadingConfig()
        if let sourceKey, let sourceManager {
            config = try await sourceManager.parser.getThumbnailLoadingConfig(
                sourceKey: sourceKey,
                imageKey: rawURL
            )
        }

        let currentToken = config.hookToken
        defer {
            if let currentToken, let sourceManager {
                Task {
                    await sourceManager.engine.releaseImageHook(hookToken: currentToken)
                }
            }
        }

        let resolvedURL = config.url ?? rawURL
        if resolvedURL.hasPrefix("cover."), let sourceKey, let comicId, let sourceManager {
            let details = try await sourceManager.parser.loadComicInfo(sourceKey: sourceKey, comicId: comicId)
            return try await loadThumbnailData(url: details.cover, sourceKey: sourceKey, comicId: nil)
        }

        let response = try await networkClient.fetchData(
            url: resolvedURL,
            method: config.method ?? "GET",
            headers: config.headers,
            bodyData: config.bodyData,
            bodyString: config.bodyString,
            sourceKey: sourceKey
        )
        guard (200..<300).contains(response.statusCode) else {
            throw AppError.httpError(statusCode: response.statusCode, message: "Thumbnail fetch failed")
        }

        var data = response.data
        if config.hasOnResponseHook, let currentToken, let sourceManager {
            data = try await sourceManager.engine.invokeImageOnResponse(
                hookToken: currentToken,
                data: data
            )
        }
        return data
    }

    // MARK: - Disk Storage & Eviction

    private func storeData(_ data: Data, forKey cacheKey: String) {
        dataCache.setData(data, forKey: cacheKey)
        let diskURL = diskFileURL(forKey: cacheKey)
        try? fileManager.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        try? data.write(to: diskURL, options: [.atomic])
        let baseUsage = estimatedDiskBytes ?? currentDiskUsageBytes()
        estimatedDiskBytes = baseUsage + Int64(data.count)
        enforceDiskLimitIfNeeded()
    }

    private func touchDiskFile(at url: URL) {
        try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
    }

    private func markPageKeyActive(_ cacheKey: String) {
        let now = Date()
        pruneExpiredActiveMarkers(now: now)
        recentActivePageFileNames[Self.sha256Hex(cacheKey)] = now
    }

    private func pruneExpiredActiveMarkers(now: Date) {
        let activeTTL: TimeInterval = 600
        recentActivePageFileNames = recentActivePageFileNames.filter {
            now.timeIntervalSince($0.value) <= activeTTL
        }
    }

    private func enforceDiskLimitIfNeeded() {
        guard autoCleanupEnabled else { return }
        writesSinceLastCleanup += 1
        let elapsed = Date().timeIntervalSince(lastAutomaticCleanupDate)
        let overEstimatedBudget = (estimatedDiskBytes ?? 0) > maxDiskSizeBytes
        guard overEstimatedBudget || writesSinceLastCleanup >= 20 || elapsed >= 60 else { return }
        _ = pruneCache(maxBytes: maxDiskSizeBytes, maxAgeDays: maxDiskAgeDays)
    }

    private func diskFileURL(forKey cacheKey: String) -> URL {
        cacheDirectory.appendingPathComponent(Self.sha256Hex(cacheKey), isDirectory: false)
    }

    private static func sha256Hex(_ string: String) -> String {
        #if canImport(CryptoKit)
        let digest = SHA256.hash(data: Data(string.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
        #else
        var hash: UInt64 = 14695981039346656037
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return String(format: "%016llx", hash)
        #endif
    }
}

private final class DataBox: NSObject {
    let data: Data
    init(_ data: Data) { self.data = data }
}

private final class LockedDataMemoryCache: @unchecked Sendable {
    private let cache = NSCache<NSString, DataBox>()

    func configure(totalCostLimit: Int, countLimit: Int) {
        cache.totalCostLimit = totalCostLimit
        cache.countLimit = countLimit
    }

    func data(forKey key: String) -> Data? {
        cache.object(forKey: key as NSString)?.data
    }

    func setData(_ data: Data, forKey key: String) {
        cache.setObject(DataBox(data), forKey: key as NSString, cost: max(1, data.count))
    }

    func removeAll() {
        cache.removeAllObjects()
    }
}

#if canImport(CoreGraphics)
private final class CGImageBox: NSObject {
    let image: CGImage
    init(_ image: CGImage) { self.image = image }
}

private final class LockedCGImageMemoryCache: @unchecked Sendable {
    private let cache = NSCache<NSString, CGImageBox>()

    func configure(totalCostLimit: Int, countLimit: Int) {
        cache.totalCostLimit = totalCostLimit
        cache.countLimit = countLimit
    }

    func image(forKey key: String) -> CGImage? {
        cache.object(forKey: key as NSString)?.image
    }

    func setImage(_ image: CGImage, forKey key: String, cost: Int) {
        cache.setObject(CGImageBox(image), forKey: key as NSString, cost: max(1, cost))
    }

    func removeAll() {
        cache.removeAllObjects()
    }
}
#endif
