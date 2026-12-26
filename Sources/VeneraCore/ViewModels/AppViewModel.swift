import Foundation
import Observation

/// Top-level tvOS tabs coordinated by `AppViewModel`.
public enum AppTab: String, CaseIterable, Hashable, Sendable {
    case discover
    case search
    case bookshelf
    case history
    case settings
}

/// Interactive dialog request surfaced from JS `UI.showDialog` / `UI.showSelectDialog` / `UI.showInputDialog`.
public enum AppDialogPrompt: Identifiable, Sendable {
    case messageDialog(
        id: UUID,
        title: String,
        content: String,
        actions: [JSDialogAction],
        dismiss: @Sendable () -> Void
    )
    case inputDialog(
        id: UUID,
        title: String,
        imageURL: String?,
        imageData: Data?,
        submit: @Sendable (String?) async -> String?
    )
    case selectDialog(
        id: UUID,
        title: String,
        options: [String],
        initialIndex: Int?,
        select: @Sendable (Int?) -> Void
    )

    public var id: UUID {
        switch self {
        case .messageDialog(let id, _, _, _, _): return id
        case .inputDialog(let id, _, _, _, _): return id
        case .selectDialog(let id, _, _, _, _): return id
        }
    }
}

/// Owns the set of active JS loading IDs. A value type used only under `@MainActor`;
/// the public count is derived from it so duplicate/missing cancels cannot drift.
internal struct LoadingIDTracker: Sendable {
    private var ids: Set<Int> = []

    var count: Int { ids.count }

    /// - Returns: `true` when the id was newly inserted (a duplicate start is a no-op).
    @discardableResult
    mutating func start(_ id: Int) -> Bool {
        ids.insert(id).inserted
    }

    /// - Returns: `true` when the id was present (an unknown/repeated stop is a no-op).
    @discardableResult
    mutating func stop(_ id: Int) -> Bool {
        ids.remove(id) != nil
    }
}

/// Root `@Observable` `@MainActor` coordinator owning core tvOS services,
/// child tab ViewModels, startup plugin loading, global alerts/toasts,
/// and cross-screen ViewModel factories.
@MainActor
@Observable
public final class AppViewModel {
    // MARK: - Core Services

    public let cookieStore: CookieStore
    public let networkClient: NetworkClient
    public let sourceManager: ComicSourceManager
    public let imageCache: ImageCacheService
    public let historyStore: HistoryStore
    public let searchService: AggregatedSearchService
    public let lanServer: LANCompanionServer
    public let metadataEnricher: ComicMetadataEnricher
    public let favoriteStatusStore: FavoriteStatusStore
    public let localBookshelfStore: LocalBookshelfStore

    // MARK: - Tab ViewModels

    public let discoverViewModel: DiscoverViewModel
    public let searchViewModel: SearchViewModel
    public let bookshelfViewModel: BookshelfViewModel
    public let historyViewModel: HistoryViewModel
    public let settingsViewModel: SettingsViewModel

    // MARK: - Root UI State

    public var selectedTab: AppTab = .discover
    public var isInitialized: Bool = false
    public var isLoading: Bool = false
    public var allSources: [ComicSourceDescriptor] = []
    public var activeSources: [ComicSourceDescriptor] = []
    public var sourceLoadErrors: [String: String] = [:]

    public var alertErrorMessage: String?
    public var toastMessage: String?
    public var activeDialog: AppDialogPrompt?
    public var isLANCompanionPresented: Bool = false
    /// Derived from `activeLoadingIDs`; never mutated directly by JS callbacks.
    public private(set) var activeJSLoadingCount: Int = 0
    @ObservationIgnored private var activeLoadingIDs = LoadingIDTracker()

    private let userDefaultsSuiteName: String?
    private let jsUIDelegateBridge: AppJSUIDelegateBridge
    private var lanObservationTask: Task<Void, Never>?
    @ObservationIgnored private var tagSearchSessions: [UUID: SearchViewModel] = [:]
    @ObservationIgnored private var tagSearchSessionOrder: [UUID] = []

    // MARK: - Initialization

    public init(
        sourcesDirectory: URL? = nil,
        initScript: String? = nil,
        initScriptURL: URL? = nil,
        cookieStorageURL: URL? = nil,
        historyStorageURL: URL? = nil,
        imageCacheDirectory: URL? = nil,
        httpCookieStorage: HTTPCookieStorage? = .shared,
        userDefaultsSuiteName: String? = nil,
        favoriteStatusStorageURL: URL? = nil,
        localBookshelfStorageURL: URL? = nil
    ) {
        let cookieStore = CookieStore(
            storageURL: cookieStorageURL,
            httpCookieStorage: httpCookieStorage
        )
        let networkClient = NetworkClient(cookieStore: cookieStore)
        let uiBridge = AppJSUIDelegateBridge()
        let sourceManager = ComicSourceManager(
            sourcesDirectory: sourcesDirectory ?? ComicSourceManager.defaultSourcesDirectory(),
            initScript: initScript,
            initScriptURL: initScriptURL,
            httpTransport: networkClient,
            cookieTransport: cookieStore,
            uiDelegate: uiBridge
        )
        let defaults = userDefaultsSuiteName.flatMap { UserDefaults(suiteName: $0) } ?? .standard
        let storedCacheMB = defaults.integer(forKey: ImageCachePreferences.maxCacheSizeMBKey)
        let initialCacheMB = storedCacheMB > 0
            ? ImageCachePreferences.clampedMaxSizeMB(storedCacheMB)
            : ImageCachePreferences.defaultMaxCacheSizeMB
        let initialAutoClear = defaults.object(forKey: ImageCachePreferences.autoClearEnabledKey) != nil
            ? defaults.bool(forKey: ImageCachePreferences.autoClearEnabledKey)
            : ImageCachePreferences.defaultAutoClearEnabled
        let storedAgeDays = defaults.integer(forKey: ImageCachePreferences.maxAgeDaysKey)
        let initialMaxAgeDays = storedAgeDays > 0
            ? ImageCachePreferences.clampedMaxAgeDays(storedAgeDays)
            : ImageCachePreferences.defaultMaxAgeDays

        let imageCache = ImageCacheService(
            networkClient: networkClient,
            sourceManager: sourceManager,
            cacheDirectory: imageCacheDirectory,
            maxDiskSizeMB: initialCacheMB,
            autoCleanupEnabled: initialAutoClear,
            maxDiskAgeDays: initialMaxAgeDays
        )
        let historyStore = HistoryStore(storageURL: historyStorageURL)
        let searchService = AggregatedSearchService(sourceManager: sourceManager)

        let resolvedFavoriteStatusURL = favoriteStatusStorageURL
            ?? historyStorageURL?.deletingLastPathComponent().appendingPathComponent("favorite_status.json", isDirectory: false)
        let favoriteStatusStore = FavoriteStatusStore(storageURL: resolvedFavoriteStatusURL)
        let localBookshelfStore = LocalBookshelfStore(
            storageURL: localBookshelfStorageURL,
            durableStore: UserDefaultsDurableStore(suiteName: userDefaultsSuiteName)
        )
        let lanServer = LANCompanionServer(
            sourceManager: sourceManager,
            cookieStore: cookieStore,
            networkClient: networkClient,
            localBookshelfStore: localBookshelfStore
        )

        self.cookieStore = cookieStore
        self.networkClient = networkClient
        self.sourceManager = sourceManager
        self.imageCache = imageCache
        self.historyStore = historyStore
        self.searchService = searchService
        self.lanServer = lanServer
        self.metadataEnricher = ComicMetadataEnricher(sourceManager: sourceManager)
        self.favoriteStatusStore = favoriteStatusStore
        self.localBookshelfStore = localBookshelfStore
        self.userDefaultsSuiteName = userDefaultsSuiteName
        self.jsUIDelegateBridge = uiBridge

        self.discoverViewModel = DiscoverViewModel(sourceManager: sourceManager)
        self.searchViewModel = SearchViewModel(
            searchService: searchService,
            sourceManager: sourceManager,
            userDefaultsSuiteName: userDefaultsSuiteName
        )
        self.bookshelfViewModel = BookshelfViewModel(
            sourceManager: sourceManager,
            favoriteStatusStore: favoriteStatusStore,
            localBookshelfStore: localBookshelfStore
        )
        self.historyViewModel = HistoryViewModel(
            historyStore: historyStore,
            sourceManager: sourceManager
        )
        self.settingsViewModel = SettingsViewModel(
            sourceManager: sourceManager,
            networkClient: networkClient,
            imageCache: imageCache,
            lanServer: lanServer,
            userDefaultsSuiteName: userDefaultsSuiteName,
            localBookshelfStore: localBookshelfStore,
            favoriteStatusStore: favoriteStatusStore
        )

        wireCallbacks()
    }

    /// Dependency-injection initializer useful for unit tests with custom services.
    public init(
        cookieStore: CookieStore,
        networkClient: NetworkClient,
        sourceManager: ComicSourceManager,
        imageCache: ImageCacheService,
        historyStore: HistoryStore,
        userDefaultsSuiteName: String? = nil,
        favoriteStatusStore: FavoriteStatusStore? = nil,
        localBookshelfStore: LocalBookshelfStore? = nil
    ) {
        self.cookieStore = cookieStore
        self.networkClient = networkClient
        self.sourceManager = sourceManager
        self.imageCache = imageCache
        self.historyStore = historyStore
        self.searchService = AggregatedSearchService(sourceManager: sourceManager)
        let resolvedFavoriteStatusStore = favoriteStatusStore ?? FavoriteStatusStore(persistToDisk: false)
        let resolvedLocalBookshelfStore = localBookshelfStore ?? LocalBookshelfStore(persistToDisk: false)
        self.lanServer = LANCompanionServer(
            sourceManager: sourceManager,
            cookieStore: cookieStore,
            networkClient: networkClient,
            localBookshelfStore: resolvedLocalBookshelfStore
        )
        self.metadataEnricher = ComicMetadataEnricher(sourceManager: sourceManager)
        self.favoriteStatusStore = resolvedFavoriteStatusStore
        self.localBookshelfStore = resolvedLocalBookshelfStore
        self.userDefaultsSuiteName = userDefaultsSuiteName
        self.jsUIDelegateBridge = AppJSUIDelegateBridge()

        self.discoverViewModel = DiscoverViewModel(sourceManager: sourceManager)
        self.searchViewModel = SearchViewModel(
            searchService: self.searchService,
            sourceManager: sourceManager,
            userDefaultsSuiteName: userDefaultsSuiteName
        )
        self.bookshelfViewModel = BookshelfViewModel(
            sourceManager: sourceManager,
            favoriteStatusStore: resolvedFavoriteStatusStore,
            localBookshelfStore: resolvedLocalBookshelfStore
        )
        self.historyViewModel = HistoryViewModel(
            historyStore: historyStore,
            sourceManager: sourceManager
        )
        self.settingsViewModel = SettingsViewModel(
            sourceManager: sourceManager,
            networkClient: networkClient,
            imageCache: imageCache,
            lanServer: self.lanServer,
            userDefaultsSuiteName: userDefaultsSuiteName,
            localBookshelfStore: resolvedLocalBookshelfStore,
            favoriteStatusStore: resolvedFavoriteStatusStore
        )

        wireCallbacks()
    }

    private func wireCallbacks() {
        settingsViewModel.onSourcesChanged = { [weak self] in
            await self?.refreshSources()
        }

        jsUIDelegateBridge.configure(
            onShowMessage: { [weak self] message in
                Task { @MainActor [weak self] in
                    self?.showToast(message)
                }
            },
            onLaunchURL: { [weak self] urlString in
                Task { @MainActor [weak self] in
                    self?.showToast("请使用手机浏览器打开: \(urlString)")
                }
            },
            onLoadingStarted: { [weak self] loadingID in
                Task { @MainActor [weak self] in
                    guard let self, self.activeLoadingIDs.start(loadingID) else { return }
                    self.activeJSLoadingCount = self.activeLoadingIDs.count
                }
            },
            onLoadingStopped: { [weak self] loadingID in
                Task { @MainActor [weak self] in
                    guard let self, self.activeLoadingIDs.stop(loadingID) else { return }
                    self.activeJSLoadingCount = self.activeLoadingIDs.count
                }
            },
            onPresentPrompt: { [weak self] prompt in
                Task { @MainActor [weak self] in
                    self?.activeDialog = prompt
                }
            },
            onDismissPrompt: { [weak self] promptID in
                Task { @MainActor [weak self] in
                    if self?.activeDialog?.id == promptID {
                        self?.activeDialog = nil
                    }
                }
            }
        )
    }

    // MARK: - Lifecycle

    /// Loads installed `.js` comic sources, reading history, cache metrics, and starts
    /// listening to LAN companion events. Idempotent across repeated `.task` invocations.
    public func initialize() async {
        guard !isInitialized else { return }
        isLoading = true
        defer {
            isLoading = false
            isInitialized = true
        }

        startLANEventObserverIfNeeded()

        do {
            try await sourceManager.ensureLoaded()
        } catch {
            presentError(error)
        }

        await refreshSources()
        await historyViewModel.load()
        await settingsViewModel.performAutomaticCacheCleanup(force: false)
    }

    /// Runs lightweight foreground housekeeping (such as automatic expired/oversized cache pruning)
    /// when returning from tvOS background suspension.
    public func handleSceneDidBecomeActive() async {
        guard isInitialized, settingsViewModel.autoClearCacheEnabled else { return }
        _ = await settingsViewModel.performAutomaticCacheCleanup(force: false)
    }

    /// Synchronizes source descriptors and capabilities across all tab ViewModels.
    public func refreshSources() async {
        let all = await sourceManager.allSources
        let enabled = await sourceManager.enabledSources
        let errors = await sourceManager.loadErrors

        allSources = all
        activeSources = enabled
        sourceLoadErrors = errors

        await discoverViewModel.updateSources(enabled)
        searchViewModel.updateSources(enabled)
        for session in tagSearchSessions.values {
            session.updateSources(enabled)
        }
        await bookshelfViewModel.updateSources(enabled)
        settingsViewModel.updateSources(all, loadErrors: errors)
        historyViewModel.updateSources(all)
    }

    /// Reorders `key` in persistent source order (`step < 0` moves earlier, `step > 0` moves later)
    /// and synchronizes Discover, Search, Bookshelf, and Settings immediately.
    public func moveSource(key: String, step: Int, withinSubsetKeys: [String]? = nil) async {
        do {
            try await sourceManager.moveSource(key: key, step: step, withinSubsetKeys: withinSubsetKeys)
            await refreshSources()
        } catch {
            presentError(error)
        }
    }

    public func moveSourceToFirst(key: String) async {
        do {
            try await sourceManager.moveSourceToFront(key: key)
            await refreshSources()
        } catch {
            presentError(error)
        }
    }

    // MARK: - Alerts, Toasts & LAN Companion Presentation

    public func presentError(_ error: any Error) {
        alertErrorMessage = error.localizedDescription
    }

    public func presentErrorMessage(_ message: String) {
        alertErrorMessage = message
    }

    public func dismissError() {
        alertErrorMessage = nil
    }

    public func showToast(_ message: String) {
        toastMessage = message
    }

    public func dismissToast() {
        toastMessage = nil
    }

    public func presentLANCompanion(forSourceKey sourceKey: String? = nil) async {
        isLANCompanionPresented = true
        await settingsViewModel.startLANCompanion(targetSourceKey: sourceKey)
    }

    public func dismissLANCompanion() async {
        isLANCompanionPresented = false
        await settingsViewModel.stopLANCompanion()
    }

    // MARK: - Cross-Page Jumps & ViewModel Factories

    public func handlePageJump(_ target: PageJumpTarget) async {
        switch target.action {
        case .search:
            selectedTab = .search
            let keyword = target.keyword ?? ""
            if !keyword.isEmpty {
                await searchViewModel.openDrilldown(
                    for: target.sourceKey,
                    keyword: keyword,
                    presetOptions: target.options.isEmpty ? nil : target.options
                )
            }

        case .category:
            selectedTab = .discover
            await discoverViewModel.selectSource(target.sourceKey)
            if let category = target.category, !category.isEmpty {
                await discoverViewModel.openCategory(
                    category: category,
                    param: target.param,
                    presetOptions: target.options.isEmpty ? nil : target.options
                )
            }

        case .unknown:
            break
        }
    }

    /// Returns a dedicated aggregated `SearchViewModel` bound to a pushed tag-search route
    /// so nested tag searches preserve their own results when popping layer by layer back to detail views.
    ///
    /// Safe to read during SwiftUI view evaluation: existing lookups perform zero `@Observable` mutations.
    public func tagSearchSession(for sessionId: UUID, initialKeyword: String) -> SearchViewModel {
        if let existing = tagSearchSessions[sessionId] {
            return existing
        }

        let session = SearchViewModel(
            searchService: searchService,
            sourceManager: sourceManager,
            userDefaultsSuiteName: userDefaultsSuiteName,
            persistsSourceSelection: false
        )
        session.updateSources(activeSources)
        if let previousKeys = lastTagSearchSelection() {
            session.adoptSourceSelection(previousKeys)
        }
        session.keyword = initialKeyword

        if tagSearchSessionOrder.count >= 16, let oldestKey = tagSearchSessionOrder.first {
            tagSearchSessionOrder.removeFirst()
            tagSearchSessions.removeValue(forKey: oldestKey)
        }
        tagSearchSessionOrder.append(sessionId)
        tagSearchSessions[sessionId] = session
        return session
    }

    public func releaseTagSearchSession(_ sessionId: UUID) {
        tagSearchSessions.removeValue(forKey: sessionId)
        tagSearchSessionOrder.removeAll { $0 == sessionId }
    }

    /// Most recent tag-search session's source selection, for inheriting into new tag sessions.
    private func lastTagSearchSelection() -> Set<String>? {
        for sessionId in tagSearchSessionOrder.reversed() {
            guard let session = tagSearchSessions[sessionId] else { continue }
            if !session.selectedSourceKeys.isEmpty {
                return session.selectedSourceKeys
            }
        }
        return nil
    }

    /// Adopts the newest user-made tag-search source selection into the main search tab, so
    /// exiting a tag search and entering 搜索 shows the user's most recent source choice
    /// instead of the pre-tag selection. Only sessions the user actually toggled in are
    /// considered (inherited `adoptSourceSelection` selections carry no user-action time), and
    /// only when strictly newer than the main search's own latest user choice — so the main
    /// tab's explicit toggles always win over older tag-page choices. Idempotent: re-running
    /// without newer user actions changes nothing.
    public func syncMainSearchSourceSelectionFromTagSessions() {
        var newestKeys: Set<String>?
        var newestAt: Date?
        for session in tagSearchSessions.values {
            guard let at = session.lastUserSourceSelectionAt,
                  !session.selectedSourceKeys.isEmpty,
                  at > (newestAt ?? .distantPast) else { continue }
            newestKeys = session.selectedSourceKeys
            newestAt = at
        }
        guard let keys = newestKeys,
              let at = newestAt,
              at > (searchViewModel.lastUserSourceSelectionAt ?? .distantPast) else { return }
        searchViewModel.adoptUserSourceSelection(keys, changedAt: at)
    }

    /// Returns the active (non-disabled) 禁漫天堂 / JM source if installed and enabled.
    public func enabledJMComicSource() -> ComicSourceDescriptor? {
        activeSources.first { source in
            guard source.isEnabled else { return false }
            let lowerKey = source.key.lowercased()
            return lowerKey == "jm"
                || lowerKey.hasPrefix("jm_")
                || source.name.contains("禁漫天堂")
        }
    }

    /// Returns `true` when `raw` trims to a non-empty ASCII digit string (e.g. `"97186"`).
    public nonisolated static func isPureNumericComicID(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return trimmed.allSatisfy { $0.isASCII && $0.isNumber }
    }

    public func isComicFavorited(_ comic: Comic) -> Bool {
        favoriteStatusStore.isFavorited(comic)
    }

    public func isComicFavorited(comicId: String, sourceKey: String) -> Bool {
        favoriteStatusStore.isFavorited(comicId: comicId, sourceKey: sourceKey)
    }

    public var listColumnsPerRow: Int {
        settingsViewModel.listColumnsPerRow
    }

    public var listDisplayFields: [ComicListDisplayField] {
        settingsViewModel.listDisplayFields
    }

    public var showHelperCaptions: Bool {
        settingsViewModel.showHelperCaptions
    }

    public func supportedListDisplayFields(for sourceKey: String?) -> [ComicListDisplayField] {
        settingsViewModel.supportedListDisplayFields(for: sourceKey)
    }

    public func isProxyActive(for sourceKey: String? = nil) -> Bool {
        settingsViewModel.isProxyEffectivelyActive(for: sourceKey)
    }

    public func listDisplayFields(for sourceKey: String?) -> [ComicListDisplayField] {
        settingsViewModel.listDisplayFields(for: sourceKey)
    }

    public func sourceDisplayName(for sourceKey: String) -> String? {
        sourceDescriptor(forKey: sourceKey)?.name
    }

    public func sourceDescriptor(forKey sourceKey: String) -> ComicSourceDescriptor? {
        allSources.first(where: { $0.key == sourceKey })
    }

    public func makeComicDetailViewModel(
        comicId: String,
        sourceKey: String,
        initialComic: Comic? = nil
    ) -> ComicDetailViewModel {
        ComicDetailViewModel(
            comicId: comicId,
            sourceKey: sourceKey,
            initialComic: initialComic,
            sourceManager: sourceManager,
            historyStore: historyStore,
            favoriteStatusStore: favoriteStatusStore,
            localBookshelfStore: localBookshelfStore
        )
    }

    public func makeCommentsViewModel(
        comic: ComicDetails,
        replyToComment: Comment? = nil,
        episodeId: String? = nil
    ) -> CommentsViewModel {
        let source = allSources.first { $0.key == comic.sourceKey }
        return CommentsViewModel(
            sourceKey: comic.sourceKey,
            comicId: comic.comicId,
            subId: comic.subId,
            episodeId: episodeId,
            replyToComment: replyToComment,
            source: source,
            sourceManager: sourceManager
        )
    }

    public func makeReaderViewModel(
        comic: ComicDetails,
        initialChapterIndex: Int = 1,
        initialPageIndex: Int = 1,
        initialGroupIndex: Int? = nil
    ) -> ReaderViewModel {
        ReaderViewModel(
            sourceKey: comic.sourceKey,
            comicId: comic.comicId,
            comicTitle: comic.title,
            comicCover: comic.cover,
            details: comic,
            defaultInitialChapterNumber: max(1, initialChapterIndex),
            defaultInitialPageNumber: max(1, initialPageIndex),
            defaultInitialGroupNumber: initialGroupIndex,
            sourceManager: sourceManager,
            imageCache: imageCache,
            historyStore: historyStore
        )
    }

    public func makeReaderViewModel(from historyItem: HistoryItem) -> ReaderViewModel {
        ReaderViewModel(
            sourceKey: historyItem.sourceKey,
            comicId: historyItem.comicId,
            comicTitle: historyItem.title,
            comicCover: historyItem.cover,
            details: nil,
            defaultInitialChapterNumber: max(1, historyItem.chapterIndex),
            defaultInitialPageNumber: max(1, historyItem.pageIndex),
            defaultInitialGroupNumber: historyItem.groupIndex,
            sourceManager: sourceManager,
            imageCache: imageCache,
            historyStore: historyStore
        )
    }

    // MARK: - LAN Companion Event Stream

    private func startLANEventObserverIfNeeded() {
        guard lanObservationTask == nil else { return }
        let server = lanServer
        lanObservationTask = Task { [weak self] in
            let stream = await server.eventStream()
            for await event in stream {
                guard !Task.isCancelled, let self else { break }
                await self.settingsViewModel.applyLANEvent(event)
                switch event {
                case .sessionImported(let sourceKey, let message):
                    await self.bookshelfViewModel.handleExternalSessionImported(sourceKey: sourceKey)
                    self.showToast(message)
                case .sourceImported(let descriptor):
                    await self.refreshSources()
                    self.showToast("已导入漫画源「\(descriptor.name)」")
                case .localBookshelfImported(let message):
                    await self.bookshelfViewModel.handleLocalBookshelfImported()
                    self.showToast(message)
                case .error(let message):
                    self.showToast(message)
                case .started, .stopped:
                    break
                }
            }
        }
    }
}

// MARK: - JSUIDelegate Bridge

private final class AppJSUIDelegateBridge: JSUIDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var nextLoadingID: Int = 1
    private var activeLoadingIDs: Set<Int> = []
    private var cancelHandlers: [Int: @Sendable () -> Void] = [:]
    private var onShowMessage: (@Sendable (String) -> Void)?
    private var onLaunchURL: (@Sendable (String) -> Void)?
    private var onLoadingStarted: (@Sendable (Int) -> Void)?
    private var onLoadingStopped: (@Sendable (Int) -> Void)?
    private var onPresentPrompt: (@Sendable (AppDialogPrompt) -> Void)?
    private var onDismissPrompt: (@Sendable (UUID) -> Void)?

    func configure(
        onShowMessage: @escaping @Sendable (String) -> Void,
        onLaunchURL: @escaping @Sendable (String) -> Void,
        onLoadingStarted: @escaping @Sendable (Int) -> Void,
        onLoadingStopped: @escaping @Sendable (Int) -> Void,
        onPresentPrompt: @escaping @Sendable (AppDialogPrompt) -> Void,
        onDismissPrompt: @escaping @Sendable (UUID) -> Void
    ) {
        lock.lock()
        self.onShowMessage = onShowMessage
        self.onLaunchURL = onLaunchURL
        self.onLoadingStarted = onLoadingStarted
        self.onLoadingStopped = onLoadingStopped
        self.onPresentPrompt = onPresentPrompt
        self.onDismissPrompt = onDismissPrompt
        lock.unlock()
    }

    func showMessage(_ message: String) {
        lock.lock()
        let handler = onShowMessage
        lock.unlock()
        handler?(message)
    }

    func launchURL(_ url: String) {
        lock.lock()
        let handler = onLaunchURL
        lock.unlock()
        handler?(url)
    }

    func showLoading(onCancel: (@Sendable () -> Void)?) -> Int {
        lock.lock()
        let id = nextLoadingID
        nextLoadingID += 1
        activeLoadingIDs.insert(id)
        let started = onLoadingStarted
        if let onCancel {
            cancelHandlers[id] = { [weak self] in
                guard let self else { return }
                self.finishLoading(id: id)
                onCancel()
            }
        }
        lock.unlock()
        started?(id)
        return id
    }

    func cancelLoading(id: Int) {
        lock.lock()
        let handler = cancelHandlers.removeValue(forKey: id)
        lock.unlock()
        finishLoading(id: id)
        handler?()
    }

    /// Marks `id` stopped only if it was active, so repeated cancels cannot
    /// under-count other live loadings.
    private func finishLoading(id: Int) {
        lock.lock()
        let wasActive = activeLoadingIDs.remove(id) != nil
        let stopped = onLoadingStopped
        lock.unlock()
        if wasActive { stopped?(id) }
    }

    private func currentPromptHandlers() -> ((@Sendable (AppDialogPrompt) -> Void)?, (@Sendable (UUID) -> Void)?) {
        lock.withLock {
            (onPresentPrompt, onDismissPrompt)
        }
    }

    func showDialog(title: String, content: String, actions: [JSDialogAction]) async {
        let (present, dismiss) = currentPromptHandlers()
        guard let present else { return }

        let promptID = UUID()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let once = BridgeOnceBox<Void>(continuation)
            let prompt = AppDialogPrompt.messageDialog(
                id: promptID,
                title: title,
                content: content,
                actions: actions,
                dismiss: {
                    dismiss?(promptID)
                    once.resume(returning: ())
                }
            )
            present(prompt)
        }
    }

    func showInputDialog(
        title: String,
        imageURL: String?,
        imageData: Data?,
        validator: (@Sendable (String) async -> String?)?
    ) async -> String? {
        let (present, dismiss) = currentPromptHandlers()
        guard let present else { return nil }

        let promptID = UUID()
        return await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
            let once = BridgeOnceBox<String?>(continuation)
            let prompt = AppDialogPrompt.inputDialog(
                id: promptID,
                title: title,
                imageURL: imageURL,
                imageData: imageData,
                submit: { input in
                    guard let input else {
                        dismiss?(promptID)
                        once.resume(returning: nil)
                        return nil
                    }
                    if let validator, let validationError = await validator(input) {
                        return validationError
                    }
                    dismiss?(promptID)
                    once.resume(returning: input)
                    return nil
                }
            )
            present(prompt)
        }
    }

    func showSelectDialog(title: String, options: [String], initialIndex: Int?) async -> Int? {
        let (present, dismiss) = currentPromptHandlers()
        guard let present else { return nil }

        let promptID = UUID()
        return await withCheckedContinuation { (continuation: CheckedContinuation<Int?, Never>) in
            let once = BridgeOnceBox<Int?>(continuation)
            let prompt = AppDialogPrompt.selectDialog(
                id: promptID,
                title: title,
                options: options,
                initialIndex: initialIndex,
                select: { selected in
                    dismiss?(promptID)
                    once.resume(returning: selected)
                }
            )
            present(prompt)
        }
    }

    func setClipboardText(_ text: String) async {
        // tvOS has no UIPasteboard; surface text via toast if needed.
        showMessage(text)
    }

    func getClipboardText() async -> String? {
        nil
    }
}

private final class BridgeOnceBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Never>?

    init(_ continuation: CheckedContinuation<T, Never>) {
        self.continuation = continuation
    }

    func resume(returning value: T) {
        lock.lock()
        let current = continuation
        continuation = nil
        lock.unlock()
        current?.resume(returning: value)
    }
}
