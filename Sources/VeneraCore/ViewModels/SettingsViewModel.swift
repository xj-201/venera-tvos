import Foundation
import Observation

/// Injectable script-text reader. Defaults to reading the descriptor's `filePath`;
/// tests replace it to observe that no disk I/O happens on the main actor.
public typealias SourceScriptTextLoader = @Sendable (String) async -> String?

/// Minimal, `Sendable` snapshot captured before computing supported display fields
/// off the main actor. We never capture live descriptors across the actor hop.
private struct SupportedFieldsSourceSnapshot: Sendable {
    let key: String
    let filePath: String
}

/// ViewModel managing installed `.js` comic sources, per-source settings & accounts,
/// online image cache limits/clearing, default reading mode, and the LAN QR companion server.
///
/// Intentionally omits WebDAV sync, custom proxy/DNS settings UI, and offline download settings.
@MainActor
@Observable
public final class SettingsViewModel {
    private let sourceManager: ComicSourceManager
    private let networkClient: NetworkClient
    private let imageCache: ImageCacheService
    private let lanServer: LANCompanionServer
    private let userDefaultsSuiteName: String?
    private let scriptTextLoader: SourceScriptTextLoader
    private let localBookshelfStore: LocalBookshelfStore?
    private let favoriteStatusStore: FavoriteStatusStore?

    /// Incremented on every `updateSources` call; a background computation is only
    /// applied if its generation still matches when it returns to the main actor.
    private var sourcesGeneration: UInt64 = 0

    /// Test hook: counts background apply attempts (including stale ones rejected by
    /// the generation guard) so tests can deterministically wait for completion.
    private(set) var supportedFieldsApplyAttempts: UInt64 = 0

    private static let maxCacheMBDefaultsKey = ImageCachePreferences.maxCacheSizeMBKey
    private static let readingModeDefaultsKey = ReaderPreferenceKeys.readingMode

    public static let allowedCacheMaxSizeMBPresets = ImageCachePreferences.allowedMaxSizeMBPresets
    public static let allowedCacheMaxAgeDaysPresets = ImageCachePreferences.allowedMaxAgeDaysPresets

    public var onSourcesChanged: (@MainActor () async -> Void)?

    // MARK: - Comic Source Management State

    public var sources: [ComicSourceDescriptor] = []
    public var sourceLoadErrors: [String: String] = [:]
    public var authStates: [String: AccountAuthState] = [:]
    public var dynamicSettingsBySource: [String: [SourceSettingItem]] = [:]

    public var isReloadingSources: Bool = false
    public var isImportingSource: Bool = false
    public var isLoadingIndex: Bool = false
    public var indexURLInput: String = ComicSourceIndexParser.defaultIndexURL
    public var indexEntries: [ComicSourceIndexEntry] = []
    public var statusMessage: String?
    public var errorMessage: String?

    // MARK: - Cache & Reader Defaults

    public var cacheUsageBytes: Int64 = 0
    public var maxCacheSizeMB: Int
    public var autoClearCacheEnabled: Bool
    public var cacheMaxAgeDays: Int
    public var lastCacheCleanupAt: Date?
    public var defaultReadingMode: ReadingMode
    public var scrollDirection: ScrollDirectionMode
    public var webtoonWidthRatio: Double
    public var isJogWheelEnabled: Bool

    // MARK: - List Display Preferences

    public var listColumnsPerRow: Int
    public var listDisplayFields: [ComicListDisplayField]
    public private(set) var perSourceListDisplayFields: [String: [ComicListDisplayField]]
    public var showHelperCaptions: Bool
    private var supportedFieldsBySourceKey: [String: [ComicListDisplayField]] = [:]

    public var formattedCacheUsage: String {
        ByteCountFormatter.string(fromByteCount: cacheUsageBytes, countStyle: .memory)
    }

    public var maxCacheSizeBytes: Int64 {
        Int64(maxCacheSizeMB) * 1024 * 1024
    }

    public var formattedLastCacheCleanup: String? {
        guard let lastCacheCleanupAt else { return nil }
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter.string(from: lastCacheCleanupAt)
    }

    // MARK: - App-Level Proxy State

    public var proxyConfig: GlobalProxyConfiguration
    public private(set) var perSourceProxyPolicies: [String: SourceProxyPolicy]

    // MARK: - LAN QR Companion State

    public var lanSession: LANCompanionSessionInfo?
    public var lanQRCodePNG: Data?
    public var isLANServerStarting: Bool = false
    public var lanEventMessage: String?

    // MARK: - Initialization

    public init(
        sourceManager: ComicSourceManager,
        networkClient: NetworkClient,
        imageCache: ImageCacheService,
        lanServer: LANCompanionServer,
        userDefaultsSuiteName: String? = nil,
        scriptTextLoader: SourceScriptTextLoader? = nil,
        localBookshelfStore: LocalBookshelfStore? = nil,
        favoriteStatusStore: FavoriteStatusStore? = nil
    ) {
        self.sourceManager = sourceManager
        self.networkClient = networkClient
        self.imageCache = imageCache
        self.lanServer = lanServer
        self.userDefaultsSuiteName = userDefaultsSuiteName
        self.localBookshelfStore = localBookshelfStore
        self.favoriteStatusStore = favoriteStatusStore
        self.scriptTextLoader = scriptTextLoader ?? { path in
            (try? String(contentsOfFile: path, encoding: .utf8))
        }

        let defaults = userDefaultsSuiteName.flatMap { UserDefaults(suiteName: $0) } ?? .standard
        let storedMB = defaults.integer(forKey: Self.maxCacheMBDefaultsKey)
        self.maxCacheSizeMB = storedMB > 0
            ? ImageCachePreferences.clampedMaxSizeMB(storedMB)
            : ImageCachePreferences.defaultMaxCacheSizeMB

        if defaults.object(forKey: ImageCachePreferences.autoClearEnabledKey) != nil {
            self.autoClearCacheEnabled = defaults.bool(forKey: ImageCachePreferences.autoClearEnabledKey)
        } else {
            self.autoClearCacheEnabled = ImageCachePreferences.defaultAutoClearEnabled
        }

        let storedAgeDays = defaults.integer(forKey: ImageCachePreferences.maxAgeDaysKey)
        self.cacheMaxAgeDays = storedAgeDays > 0
            ? ImageCachePreferences.clampedMaxAgeDays(storedAgeDays)
            : ImageCachePreferences.defaultMaxAgeDays

        if let storedCleanupTimestamp = defaults.object(forKey: ImageCachePreferences.lastCleanupAtKey) as? Double,
           storedCleanupTimestamp > 0 {
            self.lastCacheCleanupAt = Date(timeIntervalSince1970: storedCleanupTimestamp)
        } else {
            self.lastCacheCleanupAt = nil
        }

        if let rawMode = defaults.string(forKey: Self.readingModeDefaultsKey),
           let mode = ReadingMode(rawValue: rawMode) {
            self.defaultReadingMode = mode
        } else {
            self.defaultReadingMode = .leftToRight
        }

        if let rawDirection = defaults.string(forKey: ReaderPreferenceKeys.scrollDirection),
           let direction = ScrollDirectionMode(rawValue: rawDirection) {
            self.scrollDirection = direction
        } else {
            self.scrollDirection = .natural
        }

        let storedWidth = defaults.double(forKey: ReaderPreferenceKeys.webtoonWidthRatio)
        self.webtoonWidthRatio = storedWidth > 0 ? WebtoonWidthPreset.clampedRatio(storedWidth) : 1.0

        if defaults.object(forKey: ReaderPreferenceKeys.jogWheelEnabled) != nil {
            self.isJogWheelEnabled = defaults.bool(forKey: ReaderPreferenceKeys.jogWheelEnabled)
        } else {
            self.isJogWheelEnabled = true
        }

        let storedColumns = defaults.integer(forKey: ComicListDisplayPreferences.columnsPerRowKey)
        self.listColumnsPerRow = storedColumns > 0
            ? ComicListDisplayPreferences.clampedColumnsPerRow(storedColumns)
            : ComicListDisplayPreferences.defaultColumnsPerRow

        if let fieldsData = defaults.data(forKey: ComicListDisplayPreferences.displayFieldsKey),
           let decodedFields = try? JSONDecoder().decode([ComicListDisplayField].self, from: fieldsData) {
            self.listDisplayFields = ComicListDisplayPreferences.sanitizedDisplayFields(decodedFields)
        } else {
            self.listDisplayFields = ComicListDisplayPreferences.defaultDisplayFields
        }

        if let perSourceData = defaults.data(forKey: ComicListDisplayPreferences.perSourceDisplayFieldsKey),
           let decodedMap = try? JSONDecoder().decode([String: [ComicListDisplayField]].self, from: perSourceData) {
            self.perSourceListDisplayFields = ComicListDisplayPreferences.sanitizedPerSourceDisplayFields(decodedMap)
        } else {
            self.perSourceListDisplayFields = [:]
        }

        if defaults.object(forKey: ComicListDisplayPreferences.showHelperCaptionsKey) != nil {
            self.showHelperCaptions = defaults.bool(forKey: ComicListDisplayPreferences.showHelperCaptionsKey)
        } else {
            self.showHelperCaptions = true
        }

        if let proxyData = defaults.data(forKey: ProxyPreferences.globalConfigKey),
           let decodedProxy = try? JSONDecoder().decode(GlobalProxyConfiguration.self, from: proxyData) {
            self.proxyConfig = decodedProxy
        } else {
            self.proxyConfig = GlobalProxyConfiguration()
        }

        if let policiesData = defaults.data(forKey: ProxyPreferences.perSourcePoliciesKey),
           let decodedPolicies = try? JSONDecoder().decode([String: SourceProxyPolicy].self, from: policiesData) {
            self.perSourceProxyPolicies = decodedPolicies
        } else {
            self.perSourceProxyPolicies = [:]
        }

        syncProxyConfigurationToNetworkClient()
    }

    // MARK: - Source List Sync & Operations

    /// Synchronous entry point used by `AppViewModel.refreshSources` (including source
    /// reordering). Disk reads are moved to a background task so reordering sources no
    /// longer re-reads every script on the main actor.
    public func updateSources(
        _ allSources: [ComicSourceDescriptor],
        loadErrors: [String: String]
    ) {
        sources = allSources
        sourceLoadErrors = loadErrors

        sourcesGeneration &+= 1
        let generation = sourcesGeneration

        // Install an I/O-free, safe default for every source so SwiftUI body evaluation
        // never blocks on disk while the real values are computed in the background.
        var defaults: [String: [ComicListDisplayField]] = [:]
        for source in allSources {
            defaults[source.key] = ComicListDisplayPreferences.supportedDisplayFields(for: source.key)
        }
        supportedFieldsBySourceKey = defaults

        let snapshot = allSources.map {
            SupportedFieldsSourceSnapshot(key: $0.key, filePath: $0.filePath)
        }
        let loader = scriptTextLoader
        Task.detached(priority: .utility) { [self, snapshot, loader, generation] in
            var computed: [String: [ComicListDisplayField]] = [:]
            for source in snapshot {
                let scriptText = source.filePath.isEmpty ? nil : await loader(source.filePath)
                computed[source.key] = ComicListDisplayPreferences.supportedDisplayFields(
                    for: source.key,
                    scriptText: scriptText
                )
            }
            await self.applySupportedFields(computed, generation: generation)
        }
        refreshAuthStates()
    }

    /// Applies background results only when they still belong to the newest source list.
    private func applySupportedFields(
        _ fields: [String: [ComicListDisplayField]],
        generation: UInt64
    ) {
        supportedFieldsApplyAttempts &+= 1
        guard generation == sourcesGeneration else { return }
        supportedFieldsBySourceKey = fields
    }

    public func refreshAuthStates() {
        var map: [String: AccountAuthState] = [:]
        for source in sources {
            map[source.key] = sourceManager.authState(sourceKey: source.key)
        }
        authStates = map
    }

    public func setSourceEnabled(_ enabled: Bool, sourceKey: String) async {
        errorMessage = nil
        do {
            try await sourceManager.setSourceEnabled(enabled, for: sourceKey)
            await notifySourcesChanged()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func deleteSource(key: String) async {
        errorMessage = nil
        statusMessage = nil
        do {
            try await sourceManager.deleteSource(key: key, deletePersistedData: true)
            dynamicSettingsBySource.removeValue(forKey: key)
            if let localBookshelfStore {
                try? await localBookshelfStore.removeFolder(sourceKey: key)
            }
            favoriteStatusStore?.clearSource(key)
            statusMessage = "已删除漫画源「\(key)」"
            await notifySourcesChanged()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Number of comics saved in the source's local bookshelf folder
    /// (always `0` for sources that provide their own account favorites).
    public func localFavoriteCount(sourceKey: String) async -> Int {
        guard let localBookshelfStore else { return 0 }
        return (try? await localBookshelfStore.count(sourceKey: sourceKey)) ?? 0
    }

    public func reloadSources() async {
        isReloadingSources = true
        errorMessage = nil
        statusMessage = nil
        defer { isReloadingSources = false }

        do {
            try await sourceManager.reload()
            dynamicSettingsBySource.removeAll()
            statusMessage = "已重新加载全部漫画源"
            await notifySourcesChanged()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @discardableResult
    public func importSource(fromURL urlString: String, explicitFileName: String? = nil) async -> Bool {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        statusMessage = nil
        guard !trimmed.isEmpty, let url = URL(string: trimmed) else {
            errorMessage = "请输入有效的 .js 漫画源或 index.json URL。"
            return false
        }

        isImportingSource = true
        errorMessage = nil
        defer { isImportingSource = false }

        do {
            let response = try await networkClient.fetchData(
                url: trimmed,
                method: "GET",
                headers: ["Cache-Control": "no-cache"]
            )
            guard (200..<300).contains(response.statusCode),
                  let text = String(data: response.data, encoding: .utf8) else {
                throw AppError.httpError(statusCode: response.statusCode, message: "无法下载漫画源文件")
            }

            if url.pathExtension.lowercased() == "json" || ComicSourceIndexParser.looksLikeIndexJSON(text) {
                let entries = try ComicSourceIndexParser.parse(data: response.data, indexURL: trimmed)
                indexURLInput = trimmed
                indexEntries = entries
                statusMessage = "已加载源仓库列表（共 \(entries.count) 个漫画源），请选择要安装的源。"
                return true
            }

            let fileName = explicitFileName ?? (url.lastPathComponent.isEmpty ? "source.js" : url.lastPathComponent)
            let descriptor = try await sourceManager.importSource(script: text, fileName: fileName)
            statusMessage = "已导入「\(descriptor.name)」(v\(descriptor.version))"
            await notifySourcesChanged()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    public func fetchSourceIndex(from urlString: String? = nil) async {
        let target = (urlString ?? indexURLInput).trimmingCharacters(in: .whitespacesAndNewlines)
        statusMessage = nil
        guard !target.isEmpty, URL(string: target) != nil else {
            errorMessage = "请输入有效的 index.json 仓库 URL。"
            return
        }

        isLoadingIndex = true
        errorMessage = nil
        defer { isLoadingIndex = false }

        do {
            let response = try await networkClient.fetchData(
                url: target,
                method: "GET",
                headers: ["Cache-Control": "no-cache"]
            )
            guard (200..<300).contains(response.statusCode) else {
                throw AppError.httpError(statusCode: response.statusCode, message: "无法拉取漫画源仓库索引")
            }
            let entries = try ComicSourceIndexParser.parse(data: response.data, indexURL: target)
            indexURLInput = target
            indexEntries = entries
            statusMessage = "已加载 \(entries.count) 个可选漫画源"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @discardableResult
    public func installIndexEntry(_ entry: ComicSourceIndexEntry) async -> Bool {
        await importSource(fromURL: entry.downloadURL, explicitFileName: entry.fileName)
    }

    @discardableResult
    public func importSource(script: String, fileName: String) async -> Bool {
        isImportingSource = true
        errorMessage = nil
        defer { isImportingSource = false }

        do {
            let descriptor = try await sourceManager.importSource(script: script, fileName: fileName)
            statusMessage = "已导入「\(descriptor.name)」(v\(descriptor.version))"
            await notifySourcesChanged()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    // MARK: - Per-Source Settings & Account

    public func settingsItems(for source: ComicSourceDescriptor) -> [SourceSettingItem] {
        dynamicSettingsBySource[source.key] ?? source.settings
    }

    public func refreshDynamicSettings(for sourceKey: String) async {
        if let dynamic = try? await sourceManager.parser.getDynamicSettings(sourceKey: sourceKey),
           !dynamic.isEmpty {
            dynamicSettingsBySource[sourceKey] = dynamic
        }
    }

    public func settingValue(forKey settingKey: String, sourceKey: String) async -> SourceSettingValue? {
        await sourceManager.effectiveSettingValue(forKey: settingKey, sourceKey: sourceKey)
    }

    public func updateSetting(_ value: SourceSettingValue, forKey settingKey: String, sourceKey: String) async {
        errorMessage = nil
        do {
            try sourceManager.setSettingValue(value, forKey: settingKey, sourceKey: sourceKey)
            await refreshDynamicSettings(for: sourceKey)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func invokeSettingCallback(forKey settingKey: String, sourceKey: String) async {
        errorMessage = nil
        do {
            try await sourceManager.parser.invokeSettingCallback(sourceKey: sourceKey, settingKey: settingKey)
            await refreshDynamicSettings(for: sourceKey)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func loginWithPassword(sourceKey: String, username: String, password: String) async -> Bool {
        errorMessage = nil
        do {
            try await sourceManager.parser.login(sourceKey: sourceKey, account: username, password: password)
            refreshAuthStates()
            statusMessage = "账号登录成功"
            await notifySourcesChanged()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    public func validateCookies(sourceKey: String, values: [String]) async -> Bool {
        errorMessage = nil
        do {
            let valid = try await sourceManager.parser.validateCookies(sourceKey: sourceKey, values: values)
            refreshAuthStates()
            if valid {
                statusMessage = "Cookie 验证通过"
                await notifySourcesChanged()
            } else {
                errorMessage = "Cookie 验证失败"
            }
            return valid
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    public func logoutSource(key: String) async {
        errorMessage = nil
        do {
            try await sourceManager.parser.logout(sourceKey: key)
            refreshAuthStates()
            statusMessage = "已退出账号"
            await notifySourcesChanged()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Cache & Reader Defaults

    public func refreshCacheUsage() async {
        cacheUsageBytes = await imageCache.currentDiskUsageBytes()
    }

    public func setMaxCacheSizeMB(_ mb: Int) async {
        let clamped = ImageCachePreferences.clampedMaxSizeMB(mb)
        maxCacheSizeMB = clamped
        defaults.set(clamped, forKey: Self.maxCacheMBDefaultsKey)
        await imageCache.configureAutomaticCleanup(
            enabled: autoClearCacheEnabled,
            maxDiskSizeMB: clamped,
            maxAgeDays: cacheMaxAgeDays
        )
        await imageCache.setMaxDiskSizeMB(clamped)
        if autoClearCacheEnabled {
            _ = await performAutomaticCacheCleanup(force: false)
        } else {
            await refreshCacheUsage()
        }
    }

    public func setAutoClearCacheEnabled(_ enabled: Bool) async {
        autoClearCacheEnabled = enabled
        defaults.set(enabled, forKey: ImageCachePreferences.autoClearEnabledKey)
        await imageCache.configureAutomaticCleanup(
            enabled: enabled,
            maxDiskSizeMB: maxCacheSizeMB,
            maxAgeDays: cacheMaxAgeDays
        )
        if enabled {
            _ = await performAutomaticCacheCleanup(force: false)
        }
    }

    public func setCacheMaxAgeDays(_ days: Int) async {
        let clamped = ImageCachePreferences.clampedMaxAgeDays(days)
        cacheMaxAgeDays = clamped
        defaults.set(clamped, forKey: ImageCachePreferences.maxAgeDaysKey)
        await imageCache.configureAutomaticCleanup(
            enabled: autoClearCacheEnabled,
            maxDiskSizeMB: maxCacheSizeMB,
            maxAgeDays: clamped
        )
        await imageCache.setMaxDiskAgeDays(clamped)
        if autoClearCacheEnabled {
            _ = await performAutomaticCacheCleanup(force: false)
        } else {
            await refreshCacheUsage()
        }
    }

    @discardableResult
    public func performAutomaticCacheCleanup(force: Bool = false) async -> ImageCacheCleanupReport {
        await imageCache.configureAutomaticCleanup(
            enabled: autoClearCacheEnabled,
            maxDiskSizeMB: maxCacheSizeMB,
            maxAgeDays: cacheMaxAgeDays
        )
        let report = await imageCache.performAutomaticCleanupIfNeeded(force: force)
        cacheUsageBytes = report.remainingBytes
        // Only stamp the persisted "last cleanup" time when the pass actually removed
        // files (or was an explicit forced cleanup). `AppViewModel.initialize()` and
        // `handleSceneDidBecomeActive()` run a non-forced check on every launch /
        // foreground return; stamping those no-op passes would make the settings page
        // always show the current time instead of the real last cleanup time.
        if force || report.removedFilesCount > 0 {
            let now = Date()
            lastCacheCleanupAt = now
            defaults.set(now.timeIntervalSince1970, forKey: ImageCachePreferences.lastCleanupAtKey)
        }
        return report
    }

    public func clearImageCache() async {
        errorMessage = nil
        do {
            try await imageCache.clearCache()
            let now = Date()
            lastCacheCleanupAt = now
            defaults.set(now.timeIntervalSince1970, forKey: ImageCachePreferences.lastCleanupAtKey)
            await refreshCacheUsage()
            statusMessage = "已清理在线图片缓存"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func setDefaultReadingMode(_ mode: ReadingMode) {
        defaultReadingMode = mode
        defaults.set(mode.rawValue, forKey: Self.readingModeDefaultsKey)
    }

    public func setScrollDirection(_ direction: ScrollDirectionMode) {
        scrollDirection = direction
        defaults.set(direction.rawValue, forKey: ReaderPreferenceKeys.scrollDirection)
    }

    public func setWebtoonWidthRatio(_ ratio: Double) {
        let clamped = WebtoonWidthPreset.clampedRatio(ratio)
        webtoonWidthRatio = clamped
        defaults.set(clamped, forKey: ReaderPreferenceKeys.webtoonWidthRatio)
    }

    public func setJogWheelEnabled(_ enabled: Bool) {
        isJogWheelEnabled = enabled
        defaults.set(enabled, forKey: ReaderPreferenceKeys.jogWheelEnabled)
        if !enabled {
            defaults.set(false, forKey: ReaderPreferenceKeys.arcTimelinePreviewEnabled)
        }
    }

    // MARK: - List Display Preferences

    public var canSelectMoreListDisplayFields: Bool {
        listDisplayFields.count < ComicListDisplayPreferences.maxSelectedFields
    }

    public func setShowHelperCaptions(_ enabled: Bool) {
        showHelperCaptions = enabled
        defaults.set(enabled, forKey: ComicListDisplayPreferences.showHelperCaptionsKey)
    }

    public func supportedListDisplayFields(for sourceKey: String?) -> [ComicListDisplayField] {
        guard let trimmed = normalizedSourceKey(sourceKey) else {
            return ComicListDisplayField.selectableCases
        }
        if let cached = supportedFieldsBySourceKey[trimmed] {
            return cached
        }
        // Never read a script from disk while a SwiftUI view body is being evaluated.
        // `updateSources` precomputes this map off the main actor and installs I/O-free
        // defaults synchronously. On a miss, fall back to the same I/O-free static
        // default (`knownSupportedFields` / script-free inference) rather than the full
        // `selectableCases` set: returning everything would let `listDisplayFields`
        // keep fields the source cannot render (caught by
        // Wave5DynamicSearchHistoryAndDisplayTests for "komiic"/pageCount).
        return ComicListDisplayPreferences.supportedDisplayFields(for: trimmed)
    }

    public func listDisplayFields(for sourceKey: String?) -> [ComicListDisplayField] {
        guard let trimmed = normalizedSourceKey(sourceKey),
              let custom = perSourceListDisplayFields[trimmed] else {
            return listDisplayFields
        }
        let supported = Set(supportedListDisplayFields(for: trimmed))
        return custom.filter { supported.contains($0) }
    }

    public func hasCustomListDisplayFields(for sourceKey: String) -> Bool {
        guard let trimmed = normalizedSourceKey(sourceKey) else { return false }
        return perSourceListDisplayFields[trimmed] != nil
    }

    public func canSelectMoreListDisplayFields(for sourceKey: String?) -> Bool {
        listDisplayFields(for: sourceKey).count < ComicListDisplayPreferences.maxSelectedFields
    }

    public func setListColumnsPerRow(_ columns: Int) {
        let clamped = ComicListDisplayPreferences.clampedColumnsPerRow(columns)
        listColumnsPerRow = clamped
        defaults.set(clamped, forKey: ComicListDisplayPreferences.columnsPerRowKey)
    }

    public func setListDisplayFields(_ fields: [ComicListDisplayField]) {
        setListDisplayFields(fields, for: nil)
    }

    public func setListDisplayFields(_ fields: [ComicListDisplayField], for sourceKey: String?) {
        if let trimmed = normalizedSourceKey(sourceKey) {
            let supported = Set(supportedListDisplayFields(for: trimmed))
            let filtered = fields.filter { supported.contains($0) }
            perSourceListDisplayFields[trimmed] = ComicListDisplayPreferences.sanitizedDisplayFields(filtered)
            persistPerSourceListDisplayFields()
        } else {
            let sanitized = ComicListDisplayPreferences.sanitizedDisplayFields(fields)
            listDisplayFields = sanitized
            if let data = try? JSONEncoder().encode(sanitized) {
                defaults.set(data, forKey: ComicListDisplayPreferences.displayFieldsKey)
            }
        }
    }

    @discardableResult
    public func toggleListDisplayField(_ field: ComicListDisplayField) -> Bool {
        toggleListDisplayField(field, for: nil)
    }

    @discardableResult
    public func toggleListDisplayField(_ field: ComicListDisplayField, for sourceKey: String?) -> Bool {
        let current = listDisplayFields(for: sourceKey)
        if let index = current.firstIndex(of: field) {
            var updated = current
            updated.remove(at: index)
            setListDisplayFields(updated, for: sourceKey)
            return true
        }
        guard current.count < ComicListDisplayPreferences.maxSelectedFields else {
            return false
        }
        var updated = current
        updated.append(field)
        setListDisplayFields(updated, for: sourceKey)
        return true
    }

    public func resetListDisplayFields(for sourceKey: String) {
        guard let trimmed = normalizedSourceKey(sourceKey) else { return }
        guard perSourceListDisplayFields.removeValue(forKey: trimmed) != nil else { return }
        persistPerSourceListDisplayFields()
    }

    public func resetAllPerSourceListDisplayFields() {
        guard !perSourceListDisplayFields.isEmpty else { return }
        perSourceListDisplayFields = [:]
        persistPerSourceListDisplayFields()
    }

    /// Resets only the global display fields (preserving `listColumnsPerRow` and per-source overrides).
    public func resetGlobalListDisplayFields() {
        setListDisplayFields(ComicListDisplayPreferences.defaultDisplayFields)
    }

    public func resetListDisplayDefaults() {
        setListColumnsPerRow(ComicListDisplayPreferences.defaultColumnsPerRow)
        setListDisplayFields(ComicListDisplayPreferences.defaultDisplayFields)
    }

    private func normalizedSourceKey(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func persistPerSourceListDisplayFields() {
        if let data = try? JSONEncoder().encode(perSourceListDisplayFields) {
            defaults.set(data, forKey: ComicListDisplayPreferences.perSourceDisplayFieldsKey)
        }
    }

    // MARK: - App-Level Proxy Configuration

    public func updateProxyConfig(_ config: GlobalProxyConfiguration) {
        var sanitized = config
        sanitized.host = config.trimmedHost
        if !(1...65535).contains(sanitized.port) {
            sanitized.port = 7890
        }
        sanitized.username = config.trimmedUsername
        if sanitized.username == nil {
            sanitized.password = nil
        }
        proxyConfig = sanitized
        if let data = try? JSONEncoder().encode(sanitized) {
            defaults.set(data, forKey: ProxyPreferences.globalConfigKey)
        }
        syncProxyConfigurationToNetworkClient()
    }

    public func setProxyEnabled(_ enabled: Bool) {
        var next = proxyConfig
        next.isEnabled = enabled
        updateProxyConfig(next)
    }

    public func setProxyType(_ type: ProxyType) {
        var next = proxyConfig
        next.type = type
        updateProxyConfig(next)
    }

    public func setProxyEndpoint(host: String, port: Int) {
        var next = proxyConfig
        next.host = host
        next.port = port
        updateProxyConfig(next)
    }

    public func setProxyCredentials(username: String?, password: String?) {
        var next = proxyConfig
        next.username = username
        next.password = password
        updateProxyConfig(next)
    }

    public func resetProxyConfig() {
        updateProxyConfig(GlobalProxyConfiguration())
    }

    public func proxyPolicy(for sourceKey: String) -> SourceProxyPolicy {
        guard let trimmed = normalizedSourceKey(sourceKey) else {
            return .followGlobal
        }
        return perSourceProxyPolicies[trimmed] ?? .followGlobal
    }

    public func setProxyPolicy(_ policy: SourceProxyPolicy, for sourceKey: String) {
        guard let trimmed = normalizedSourceKey(sourceKey) else { return }
        if policy == .followGlobal {
            perSourceProxyPolicies.removeValue(forKey: trimmed)
        } else {
            perSourceProxyPolicies[trimmed] = policy
        }
        if let data = try? JSONEncoder().encode(perSourceProxyPolicies) {
            defaults.set(data, forKey: ProxyPreferences.perSourcePoliciesKey)
        }
        syncProxyConfigurationToNetworkClient()
    }

    public func isProxyEffectivelyActive(for sourceKey: String?) -> Bool {
        networkClient.shouldUseProxy(for: sourceKey)
    }

    public func effectiveProxyStatusText(for sourceKey: String) -> String {
        let policy = proxyPolicy(for: sourceKey)
        switch policy {
        case .followGlobal:
            return proxyConfig.isEffectivelyActive
                ? "跟随全局（已开启 · \(proxyConfig.trimmedHost):\(proxyConfig.port)）"
                : (proxyConfig.isEnabled ? "跟随全局（未配置服务器）" : "跟随全局（已关闭）")
        case .direct:
            return "直连（不使用代理）"
        case .proxied:
            return proxyConfig.isValidEndpoint
                ? "使用代理（\(proxyConfig.trimmedHost):\(proxyConfig.port)）"
                : "使用代理（需先配置全局服务器）"
        }
    }

    public func syncProxyConfigurationToNetworkClient() {
        networkClient.configureProxy(
            globalConfig: proxyConfig,
            perSourcePolicies: perSourceProxyPolicies
        )
    }

    // MARK: - LAN QR Companion Server

    public func startLANCompanion(targetSourceKey: String? = nil) async {
        isLANServerStarting = true
        errorMessage = nil
        lanEventMessage = nil
        defer { isLANServerStarting = false }

        do {
            let session = try await lanServer.start(targetSourceKey: targetSourceKey)
            lanSession = session
            lanQRCodePNG = await lanServer.qrCodePNGData
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func stopLANCompanion() async {
        await lanServer.stop()
        lanSession = nil
        lanQRCodePNG = nil
    }

    public func applyLANEvent(_ event: LANCompanionEvent) async {
        switch event {
        case .started(let session):
            lanSession = session
            lanQRCodePNG = await lanServer.qrCodePNGData
        case .stopped:
            lanSession = nil
            lanQRCodePNG = nil
        case .sessionImported(_, let message):
            lanEventMessage = message
            lanSession = await lanServer.sessionInfo
            refreshAuthStates()
            await notifySourcesChanged()
        case .sourceImported(let descriptor):
            lanEventMessage = "已通过局域网安装漫画源「\(descriptor.name)」"
            lanSession = await lanServer.sessionInfo
            await notifySourcesChanged()
        case .localBookshelfImported(let message):
            lanEventMessage = message
            lanSession = await lanServer.sessionInfo
        case .error(let message):
            lanEventMessage = message
            errorMessage = message
        }
    }

    // MARK: - Private Helpers

    private var defaults: UserDefaults {
        if let userDefaultsSuiteName, let suite = UserDefaults(suiteName: userDefaultsSuiteName) {
            return suite
        }
        return .standard
    }

    private func notifySourcesChanged() async {
        if let onSourcesChanged {
            await onSourcesChanged()
        }
    }
}
