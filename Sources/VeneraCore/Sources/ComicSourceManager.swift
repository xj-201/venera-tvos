import Foundation

/// Central manager for Venera `.js` comic source plugins on tvOS.
///
/// Loads, imports, deletes, enables/disables, and persists `${key}.data` for installed
/// `.js` sources inside the app support `comic_source` directory, and exposes capability-filtered
/// source lists (`favoriteSources`, `searchSources`, `exploreSources`, `categorySources`).
public actor ComicSourceManager {
    public nonisolated let sourcesDirectory: URL
    public nonisolated let engine: JSEngine
    public nonisolated let parser: ComicSourceParser
    public nonisolated let persistence: any SourceDataPersistence

    private var sources: [ComicSourceDescriptor] = []
    private var disabledSourceKeys: Set<String> = []
    private var orderedSourceKeys: [String] = []
    private var lastLoadErrors: [String: String] = [:]
    private var hasLoaded = false

    private let fileManager = FileManager.default

    /// Creates a `ComicSourceManager` backed by `sourcesDirectory`.
    ///
    /// If `dependencies` omits custom persistence, a `FileSourceDataPersistence` storing
    /// `${key}.data` inside `sourcesDirectory` is automatically wired into `JSEngine`.
    public init(
        sourcesDirectory: URL = ComicSourceManager.defaultSourcesDirectory(),
        initScript: String? = nil,
        initScriptURL: URL? = nil,
        httpTransport: any JSHTTPTransport = UnconfiguredJSHTTPTransport(),
        cookieTransport: any JSCookieTransport = InMemoryCookieTransport(),
        persistence: (any SourceDataPersistence)? = nil,
        uiDelegate: any JSUIDelegate = NoOpJSUIDelegate(),
        logDelegate: any JSLogDelegate = PrintJSLogDelegate(),
        environment: JSRuntimeEnvironment = JSRuntimeEnvironment()
    ) {
        let resolvedPersistence = persistence ?? FileSourceDataPersistence(directoryURL: sourcesDirectory)
        let deps = JSBridgeDependencies(
            httpTransport: httpTransport,
            cookieTransport: cookieTransport,
            persistence: resolvedPersistence,
            uiDelegate: uiDelegate,
            logDelegate: logDelegate,
            environment: environment
        )
        let engine = JSEngine(
            initScript: initScript,
            initScriptURL: initScriptURL,
            dependencies: deps
        )
        self.sourcesDirectory = sourcesDirectory
        self.persistence = resolvedPersistence
        self.engine = engine
        self.parser = ComicSourceParser(engine: engine)
    }

    /// Creates a `ComicSourceManager` using an already-configured `JSEngine`.
    public init(
        sourcesDirectory: URL = ComicSourceManager.defaultSourcesDirectory(),
        engine: JSEngine
    ) {
        self.sourcesDirectory = sourcesDirectory
        self.engine = engine
        self.persistence = engine.dependencies.persistence
        self.parser = ComicSourceParser(engine: engine)
    }

    public static func defaultSourcesDirectory() -> URL {
        VeneraStoragePaths.appStorageDirectory()
            .appendingPathComponent("comic_source", isDirectory: true)
    }

    // MARK: - Loading & Reloading

    /// Loads all `.js` comic source plugins from `sourcesDirectory` if not already loaded.
    public func ensureLoaded() async throws {
        if hasLoaded { return }
        try await loadAll()
    }

    /// Scans `sourcesDirectory` and loads every `.js` comic source file.
    /// Individual malformed `.js` files record diagnostics in `loadErrors` without aborting valid sources.
    public func loadAll() async throws {
        try ensureDirectoryExists()
        try await engine.ensureInitialized()
        loadDisabledKeysFromDisk()
        loadSourceOrderFromDisk()

        sources.removeAll()
        lastLoadErrors.removeAll()

        let entries = try fileManager.contentsOfDirectory(
            at: sourcesDirectory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        )
        let jsFiles = entries
            .filter { $0.pathExtension.lowercased() == "js" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }

        var existingKeys: Set<String> = []
        for fileURL in jsFiles {
            do {
                let script = try String(contentsOf: fileURL, encoding: .utf8)
                var descriptor = try await parser.parse(
                    script: script,
                    filePath: fileURL.path,
                    existingKeys: existingKeys,
                    runInit: false
                )
                descriptor.isEnabled = !disabledSourceKeys.contains(descriptor.key)
                existingKeys.insert(descriptor.key)
                sources.append(descriptor)
            } catch {
                lastLoadErrors[fileURL.lastPathComponent] = error.localizedDescription
                engine.dependencies.logDelegate.log(
                    level: .error,
                    title: "ComicSource",
                    content: "Failed to load \(fileURL.lastPathComponent): \(error.localizedDescription)"
                )
            }
        }

        applySavedSourceOrder()
        hasLoaded = true

        // Run init() hooks after all sources and persisted data are registered.
        for descriptor in sources {
            try? await parser.runInit(sourceKey: descriptor.key)
        }
    }

    /// Resets `ComicSource.sources` in JS and reloads all `.js` files from disk.
    public func reload() async throws {
        sources.removeAll()
        hasLoaded = false
        await parser.clearAllSourcesInJS()
        try await loadAll()
    }

    // MARK: - Import / Delete / Enable

    /// Imports a `.js` comic source script into `sourcesDirectory`, parses it, and activates it.
    /// Removes the written `.js` file if parsing fails (matching Venera `createAndParse`).
    @discardableResult
    public func importSource(script: String, fileName: String) async throws -> ComicSourceDescriptor {
        try ensureDirectoryExists()
        try await engine.ensureInitialized()

        let normalizedName = Self.normalizedJSFileName(fileName)
        let targetURL = uniqueTargetURL(forFileName: normalizedName)
        try script.write(to: targetURL, atomically: true, encoding: .utf8)

        do {
            let existingKeys = Set(sources.map(\.key))
            var descriptor = try await parser.parse(
                script: script,
                filePath: targetURL.path,
                existingKeys: existingKeys,
                runInit: true
            )
            descriptor.isEnabled = !disabledSourceKeys.contains(descriptor.key)
            sources.append(descriptor)
            applySavedSourceOrder()
            try? saveSourceOrderToDisk()
            hasLoaded = true
            return descriptor
        } catch {
            try? fileManager.removeItem(at: targetURL)
            throw error
        }
    }

    /// Imports a `.js` comic source from an external local file URL.
    @discardableResult
    public func importSource(from fileURL: URL) async throws -> ComicSourceDescriptor {
        let script = try String(contentsOf: fileURL, encoding: .utf8)
        return try await importSource(script: script, fileName: fileURL.lastPathComponent)
    }

    /// Unregisters and deletes a comic source `.js` file (and optionally its `${key}.data` file).
    public func deleteSource(key: String, deletePersistedData: Bool = true) async throws {
        guard let index = sources.firstIndex(where: { $0.key == key }) else {
            throw AppError.sourceNotFound(key)
        }
        let descriptor = sources.remove(at: index)
        disabledSourceKeys.remove(key)
        orderedSourceKeys.removeAll { $0 == key }
        try? saveDisabledKeysToDisk()
        try? saveSourceOrderToDisk()

        await parser.unregisterSource(sourceKey: key)

        if !descriptor.filePath.isEmpty, fileManager.fileExists(atPath: descriptor.filePath) {
            try fileManager.removeItem(atPath: descriptor.filePath)
        }
        if deletePersistedData {
            try persistence.removeAllData(sourceKey: key)
        }
    }

    /// Enables or disables a loaded comic source without deleting its `.js` file.
    public func setSourceEnabled(_ enabled: Bool, for key: String) throws {
        guard let index = sources.firstIndex(where: { $0.key == key }) else {
            throw AppError.sourceNotFound(key)
        }
        sources[index].isEnabled = enabled
        if enabled {
            disabledSourceKeys.remove(key)
        } else {
            disabledSourceKeys.insert(key)
        }
        try saveDisabledKeysToDisk()
    }

    // MARK: - Source Reordering

    /// Moves `key` by `step` (`-1` earlier, `+1` later), optionally aligning relative position
    /// against `withinSubsetKeys` (for capability-filtered lists such as Discover/Search/Bookshelf).
    public func moveSource(key: String, step: Int, withinSubsetKeys: [String]? = nil) throws {
        guard step != 0,
              let currentIdx = sources.firstIndex(where: { $0.key == key }) else {
            return
        }

        let targetIdx: Int
        if let subset = withinSubsetKeys,
           let subsetIdx = subset.firstIndex(of: key) {
            let clampedSubsetIdx = max(0, min(subset.count - 1, subsetIdx + step))
            guard clampedSubsetIdx != subsetIdx else { return }
            let anchorKey = subset[clampedSubsetIdx]
            guard let anchorIdx = sources.firstIndex(where: { $0.key == anchorKey }) else { return }
            targetIdx = anchorIdx
        } else {
            targetIdx = max(0, min(sources.count - 1, currentIdx + step))
        }

        guard targetIdx != currentIdx else { return }
        let moved = sources.remove(at: currentIdx)
        sources.insert(moved, at: targetIdx)
        orderedSourceKeys = sources.map(\.key)
        try saveSourceOrderToDisk()
    }

    public func moveSourceToFront(key: String) throws {
        guard let currentIdx = sources.firstIndex(where: { $0.key == key }),
              currentIdx > 0 else {
            return
        }
        let moved = sources.remove(at: currentIdx)
        sources.insert(moved, at: 0)
        orderedSourceKeys = sources.map(\.key)
        try saveSourceOrderToDisk()
    }

    public func setSourceOrder(_ orderedKeys: [String]) throws {
        orderedSourceKeys = orderedKeys
        applySavedSourceOrder()
        try saveSourceOrderToDisk()
    }

    // MARK: - Queries & Capability Filters

    public var allSources: [ComicSourceDescriptor] {
        sources
    }

    public var enabledSources: [ComicSourceDescriptor] {
        sources.filter(\.isEnabled)
    }

    public var loadErrors: [String: String] {
        lastLoadErrors
    }

    public var isEmpty: Bool {
        sources.isEmpty
    }

    public func source(forKey key: String) -> ComicSourceDescriptor? {
        sources.first { $0.key == key }
    }

    public func favoriteSources(enabledOnly: Bool = true) -> [ComicSourceDescriptor] {
        filteredSources(enabledOnly: enabledOnly).filter(\.supportsFavorites)
    }

    public func searchSources(enabledOnly: Bool = true) -> [ComicSourceDescriptor] {
        filteredSources(enabledOnly: enabledOnly).filter(\.supportsSearch)
    }

    public func exploreSources(enabledOnly: Bool = true) -> [ComicSourceDescriptor] {
        filteredSources(enabledOnly: enabledOnly).filter(\.supportsExplore)
    }

    public func categorySources(enabledOnly: Bool = true) -> [ComicSourceDescriptor] {
        filteredSources(enabledOnly: enabledOnly).filter(\.supportsCategory)
    }

    // MARK: - Settings, Account State & Deep Links

    public nonisolated func isLoggedIn(sourceKey: String) -> Bool {
        persistence.isLoggedIn(sourceKey: sourceKey)
    }

    public nonisolated func authState(sourceKey: String) -> AccountAuthState {
        persistence.authState(sourceKey: sourceKey)
    }

    public func effectiveSettingValue(forKey settingKey: String, sourceKey: String) -> SourceSettingValue? {
        if let persisted = persistence.loadSetting(sourceKey: sourceKey, settingKey: settingKey),
           persisted != .null {
            return persisted
        }
        return source(forKey: sourceKey)?
            .settings
            .first(where: { $0.key == settingKey })?
            .defaultValue
    }

    public nonisolated func setSettingValue(
        _ value: SourceSettingValue,
        forKey settingKey: String,
        sourceKey: String
    ) throws {
        try persistence.saveSetting(sourceKey: sourceKey, settingKey: settingKey, value: value)
    }

    /// Resolves a comic URL against enabled sources declaring `comic.link.domains`.
    public func resolveComicURL(_ urlString: String) async -> (sourceKey: String, comicId: String)? {
        guard let host = URL(string: urlString)?.host?.lowercased() else { return nil }
        for descriptor in enabledSources {
            guard let domains = descriptor.linkHandler?.domains else { continue }
            let matchesDomain = domains.contains { domain in
                let normalized = domain.lowercased()
                return host == normalized || host.hasSuffix(".\(normalized)")
            }
            guard matchesDomain else { continue }
            if let comicId = try? await parser.linkToID(sourceKey: descriptor.key, url: urlString),
               !comicId.isEmpty {
                return (descriptor.key, comicId)
            }
        }
        return nil
    }

    // MARK: - Private Storage Helpers

    private func filteredSources(enabledOnly: Bool) -> [ComicSourceDescriptor] {
        enabledOnly ? enabledSources : sources
    }

    private func ensureDirectoryExists() throws {
        if !fileManager.fileExists(atPath: sourcesDirectory.path) {
            try fileManager.createDirectory(at: sourcesDirectory, withIntermediateDirectories: true)
        }
    }

    private var disabledKeysFileURL: URL {
        sourcesDirectory.appendingPathComponent("disabled_sources.json", isDirectory: false)
    }

    private var sourceOrderFileURL: URL {
        sourcesDirectory.appendingPathComponent("source_order.json", isDirectory: false)
    }

    private func loadSourceOrderFromDisk() {
        let url = sourceOrderFileURL
        guard fileManager.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let keys = try? JSONDecoder().decode([String].self, from: data) else {
            orderedSourceKeys = []
            return
        }
        orderedSourceKeys = keys
    }

    private func saveSourceOrderToDisk() throws {
        try ensureDirectoryExists()
        let encoded = try JSONEncoder().encode(orderedSourceKeys)
        try encoded.write(to: sourceOrderFileURL, options: .atomic)
    }

    private func applySavedSourceOrder() {
        guard !orderedSourceKeys.isEmpty, !sources.isEmpty else { return }
        let rankMap = Dictionary(uniqueKeysWithValues: orderedSourceKeys.enumerated().map { ($0.element, $0.offset) })
        let enumerated = Array(sources.enumerated())
        sources = enumerated.sorted { lhs, rhs in
            let lRank = rankMap[lhs.element.key]
            let rRank = rankMap[rhs.element.key]
            switch (lRank, rRank) {
            case let (l?, r?):
                return l < r
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                return lhs.offset < rhs.offset
            }
        }.map(\.element)
        orderedSourceKeys = sources.map(\.key)
    }

    private func loadDisabledKeysFromDisk() {
        let url = disabledKeysFileURL
        guard fileManager.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let keys = try? JSONDecoder().decode([String].self, from: data) else {
            return
        }
        disabledSourceKeys = Set(keys)
    }

    private func saveDisabledKeysToDisk() throws {
        try ensureDirectoryExists()
        let encoded = try JSONEncoder().encode(Array(disabledSourceKeys).sorted())
        try encoded.write(to: disabledKeysFileURL, options: .atomic)
    }

    private static func normalizedJSFileName(_ raw: String) -> String {
        let base = URL(fileURLWithPath: raw).lastPathComponent
        let sanitized = base.isEmpty ? "source" : base
        return sanitized.lowercased().hasSuffix(".js") ? sanitized : "\(sanitized).js"
    }

    private func uniqueTargetURL(forFileName fileName: String) -> URL {
        var candidate = sourcesDirectory.appendingPathComponent(fileName, isDirectory: false)
        if !fileManager.fileExists(atPath: candidate.path) {
            return candidate
        }
        let stem = candidate.deletingPathExtension().lastPathComponent
        var suffix = 0
        while fileManager.fileExists(atPath: candidate.path) {
            candidate = sourcesDirectory.appendingPathComponent("\(stem)(\(suffix)).js", isDirectory: false)
            suffix += 1
        }
        return candidate
    }
}
