import Foundation
import Observation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// ViewModel managing pure-online comic reading: `loadEp` page fetching,
/// sliding-window image preloading (`index + 1 ... index + 3`), LTR/RTL/Webtoon reading modes,
/// chapter switching (flat & grouped), optional arc-timeline preview scrubbing,
/// and debounced reading progress persistence.
@MainActor
@Observable
public final class ReaderViewModel {
    private struct PageLoadTaskEntry {
        let token: UUID
        let task: Task<Void, Never>
    }

    private let sourceManager: ComicSourceManager
    private let imageCache: ImageCacheService
    private let historyStore: HistoryStore
    private let userDefaultsSuiteName: String?

    private static let readingModeDefaultsKey = ReaderPreferenceKeys.readingMode

    public let sourceKey: String
    public let comicId: String
    public let defaultInitialChapterNumber: Int
    public let defaultInitialPageNumber: Int
    public let defaultInitialGroupNumber: Int?

    // MARK: - Comic & Chapter State

    public var details: ComicDetails?
    public var comicTitle: String
    public var comicCover: String
    public var chapters: ComicChapters?

    /// 0-based index inside `chapters?.allChapters` (or `0` when the comic has no chapter list).
    public var currentChapterFlatIndex: Int = 0
    public var currentChapterContext: ReaderChapterContext?

    // MARK: - Pages & Sliding-Window State

    public var pages: [ReaderPage] = []
    public var pageStates: [Int: ReaderPageLoadState] = [:]
    public var currentPageIndex: Int = 0

    public var readingMode: ReadingMode
    public var pagedDirection: PagedDirectionMode
    public var scrollDirection: ScrollDirectionMode
    public var webtoonWidthRatio: Double
    public var isJogWheelEnabled: Bool
    public var isArcTimelinePreviewEnabled: Bool
    public var isLoadingChapter: Bool = false
    public var errorMessage: String?
    public var isOverlayVisible: Bool = false
    public private(set) var pageAspectRatios: [Int: Double] = [:]
    public private(set) var webtoonJumpRequest: (pageIndex: Int, token: UUID)?

    public var readingModeCategory: ReaderModeCategory {
        readingMode.category
    }

    public var supportsPageWidthAdjustment: Bool {
        readingMode.supportsPageWidthAdjustment
    }

    public var isPagedTurnRightToLeft: Bool {
        pagedDirection == .rightToLeft
    }

    // MARK: - Arc Timeline Preview State

    public private(set) var isTimelinePreviewActive: Bool = false
    public private(set) var timelinePreviewPageIndex: Int = 0
    public private(set) var previewPageStates: [Int: ReaderPageLoadState] = [:]

    private var hasStarted: Bool = false
    private var pageTasks: [Int: PageLoadTaskEntry] = [:]
    private var previewTasks: [Int: PageLoadTaskEntry] = [:]
    private var historySaveTask: Task<Void, Never>?
    private var activeLoadGeneration: UInt64 = 0
    private var previewGeneration: UInt64 = 0
    /// The next/previous chapter request currently flushing progress, if any.
    private var activeChapterTransitionID: UInt64?
    private var chapterTransitionSerial: UInt64 = 0

    // MARK: - Computed Properties

    public var totalPages: Int {
        pages.count
    }

    /// 1-based current page number for HUD & history display.
    public var currentDisplayPageNumber: Int {
        guard !pages.isEmpty else { return 0 }
        return min(pages.count, max(1, currentPageIndex + 1))
    }

    /// 1-based preview page number for arc timeline preview display.
    public var previewDisplayPageNumber: Int {
        guard !pages.isEmpty else { return 0 }
        return min(pages.count, max(1, timelinePreviewPageIndex + 1))
    }

    public var allFlatChapters: [ComicChapter] {
        chapters?.allChapters ?? []
    }

    public var totalChaptersCount: Int {
        max(1, allFlatChapters.count)
    }

    public var hasPreviousChapter: Bool {
        currentChapterFlatIndex > 0
    }

    public var hasNextChapter: Bool {
        currentChapterFlatIndex + 1 < allFlatChapters.count
    }

    // MARK: - Initialization

    public init(
        sourceKey: String,
        comicId: String,
        comicTitle: String = "",
        comicCover: String = "",
        details: ComicDetails? = nil,
        defaultInitialChapterNumber: Int = 1,
        defaultInitialPageNumber: Int = 1,
        defaultInitialGroupNumber: Int? = nil,
        sourceManager: ComicSourceManager,
        imageCache: ImageCacheService,
        historyStore: HistoryStore,
        userDefaultsSuiteName: String? = nil
    ) {
        self.sourceKey = sourceKey
        self.comicId = comicId
        self.details = details
        self.comicTitle = details?.title ?? comicTitle
        self.comicCover = details?.cover ?? comicCover
        self.chapters = details?.chapters
        self.defaultInitialChapterNumber = max(1, defaultInitialChapterNumber)
        self.defaultInitialPageNumber = max(1, defaultInitialPageNumber)
        self.defaultInitialGroupNumber = defaultInitialGroupNumber
        self.sourceManager = sourceManager
        self.imageCache = imageCache
        self.historyStore = historyStore
        self.userDefaultsSuiteName = userDefaultsSuiteName

        let defaults = userDefaultsSuiteName.flatMap { UserDefaults(suiteName: $0) } ?? .standard
        let initialMode: ReadingMode
        if let rawMode = defaults.string(forKey: Self.readingModeDefaultsKey),
           let savedMode = ReadingMode(rawValue: rawMode) {
            initialMode = savedMode
        } else {
            initialMode = .leftToRight
        }
        self.readingMode = initialMode

        if let rawPagedDirection = defaults.string(forKey: ReaderPreferenceKeys.pagedDirection),
           let savedPagedDirection = PagedDirectionMode(rawValue: rawPagedDirection) {
            self.pagedDirection = savedPagedDirection
        } else {
            self.pagedDirection = initialMode.defaultPagedDirection
        }

        if let rawDirection = defaults.string(forKey: ReaderPreferenceKeys.scrollDirection),
           let savedDirection = ScrollDirectionMode(rawValue: rawDirection) {
            self.scrollDirection = savedDirection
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

        if defaults.object(forKey: ReaderPreferenceKeys.arcTimelinePreviewEnabled) != nil {
            self.isArcTimelinePreviewEnabled = defaults.bool(forKey: ReaderPreferenceKeys.arcTimelinePreviewEnabled)
        } else {
            self.isArcTimelinePreviewEnabled = false
        }
    }

    // MARK: - Session Startup & Chapter Navigation

    /// Initializes the reader (fetching `ComicDetails` if launched from history) and opens
    /// the requested (or preconfigured) 1-based chapter/group/page position.
    public func start(
        initialChapterNumber: Int? = nil,
        initialPageNumber: Int? = nil,
        initialGroupNumber: Int? = nil
    ) async {
        guard !hasStarted else { return }
        hasStarted = true
        let resolvedChapter = max(1, initialChapterNumber ?? defaultInitialChapterNumber)
        let resolvedPage = max(1, initialPageNumber ?? defaultInitialPageNumber)
        let resolvedGroup = initialGroupNumber ?? defaultInitialGroupNumber

        if details == nil {
            isLoadingChapter = true
            errorMessage = nil
            do {
                let loaded = try await sourceManager.parser.loadComicInfo(
                    sourceKey: sourceKey,
                    comicId: comicId
                )
                details = loaded
                comicTitle = loaded.title
                comicCover = loaded.cover
                chapters = loaded.chapters
            } catch {
                isLoadingChapter = false
                errorMessage = error.localizedDescription
                return
            }
        }

        let targetFlatIndex = resolveFlatChapterIndex(
            chapterNumber: resolvedChapter,
            groupNumber: resolvedGroup
        )
        let targetPageIndex = max(0, resolvedPage - 1)
        await loadChapter(at: targetFlatIndex, initialPageIndex: targetPageIndex, jumpToLastPage: false)
    }

    /// Loads pages for the chapter at `flatIndex` (0-based) and primes the sliding-window prefetcher.
    public func loadChapter(
        at flatIndex: Int,
        initialPageIndex: Int = 0,
        jumpToLastPage: Bool = false
    ) async {
        // An explicit load (chapter picker, timeline jump, or start) supersedes a
        // next/previous request still waiting on its progress flush. Clearing the
        // token lets newer navigation proceed; the old caller's generation check
        // stops it from loading over this explicit selection.
        activeChapterTransitionID = nil
        await performChapterLoad(
            at: flatIndex,
            initialPageIndex: initialPageIndex,
            jumpToLastPage: jumpToLastPage
        )
    }

    /// Shared chapter-load body. Public `loadChapter` clears any pending turn token
    /// first; next/previous keep their own token until this load finishes so a
    /// duplicate press cannot start a second chapter while the first is in flight.
    private func performChapterLoad(
        at flatIndex: Int,
        initialPageIndex: Int,
        jumpToLastPage: Bool
    ) async {
        // Fresh lifecycle entry (initial `start()` load or a chapter switch): allow a
        // future `cleanupOnDisappear` to flush this segment's progress again. Never
        // clear mid-teardown, otherwise two cleanup tasks could re-open the race window.
        if !isCleanupInFlight {
            cleanupTask = nil
        }
        cancelAllPageTasks()
        resetPreviewState()
        activeLoadGeneration &+= 1
        let loadGeneration = activeLoadGeneration

        let flatList = allFlatChapters
        let clampedFlatIndex = flatList.isEmpty ? 0 : max(0, min(flatList.count - 1, flatIndex))
        currentChapterFlatIndex = clampedFlatIndex

        let context = buildChapterContext(flatIndex: clampedFlatIndex)
        currentChapterContext = context

        pages = []
        pageStates = [:]
        pageAspectRatios = [:]
        webtoonJumpRequest = nil
        currentPageIndex = 0
        timelinePreviewPageIndex = 0
        isLoadingChapter = true
        errorMessage = nil

        do {
            let episodeArg: String? = flatList.isEmpty ? nil : context.chapterId
            let imageKeys = try await sourceManager.parser.loadEpisodePages(
                sourceKey: sourceKey,
                comicId: comicId,
                episodeId: episodeArg
            )
            guard loadGeneration == activeLoadGeneration else { return }

            let builtPages = imageKeys.enumerated().map { idx, key in
                ReaderPage(
                    index: idx,
                    comicId: comicId,
                    chapterId: context.chapterId,
                    imageKey: key
                )
            }
            pages = builtPages
            isLoadingChapter = false

            guard !builtPages.isEmpty else {
                errorMessage = "当前章节暂无图片内容。"
                return
            }

            let resolvedPage: Int
            if jumpToLastPage {
                resolvedPage = builtPages.count - 1
            } else {
                resolvedPage = max(0, min(builtPages.count - 1, initialPageIndex))
            }

            currentPageIndex = resolvedPage
            timelinePreviewPageIndex = resolvedPage
            if readingMode == .webtoon {
                webtoonJumpRequest = (pageIndex: resolvedPage, token: UUID())
            }
            preloadWindow(around: resolvedPage)
            scheduleProgressSave()
        } catch {
            guard loadGeneration == activeLoadGeneration else { return }
            isLoadingChapter = false
            errorMessage = error.localizedDescription
        }
    }

    public func selectChapter(id chapterId: String) async {
        guard let idx = allFlatChapters.firstIndex(where: { $0.id == chapterId }) else { return }
        await flushProgress()
        await loadChapter(at: idx, initialPageIndex: 0)
    }

    /// Reserves the single pending next/previous chapter turn. A double invocation
    /// during the progress flush or the following chapter load (e.g. WP-12's two
    /// onSingle calls at a chapter end) must be dropped rather than both advancing
    /// from the same boundary.
    private func beginChapterTransition() -> UInt64? {
        guard activeChapterTransitionID == nil else { return nil }
        chapterTransitionSerial &+= 1
        activeChapterTransitionID = chapterTransitionSerial
        return chapterTransitionSerial
    }

    private func finishChapterTransition(_ id: UInt64) {
        if activeChapterTransitionID == id {
            activeChapterTransitionID = nil
        }
    }

    public func nextChapter() async {
        guard hasNextChapter, let transitionID = beginChapterTransition() else { return }
        defer { finishChapterTransition(transitionID) }
        let generationBeforeFlush = activeLoadGeneration
        await flushProgress()
        // A direct loadChapter while we were flushing already chose the destination.
        guard activeLoadGeneration == generationBeforeFlush, hasNextChapter else { return }
        await performChapterLoad(
            at: currentChapterFlatIndex + 1,
            initialPageIndex: 0,
            jumpToLastPage: false
        )
    }

    public func previousChapter(jumpToLastPage: Bool = false) async {
        guard hasPreviousChapter, let transitionID = beginChapterTransition() else { return }
        defer { finishChapterTransition(transitionID) }
        let generationBeforeFlush = activeLoadGeneration
        await flushProgress()
        // As above: do not overwrite an explicit chapter selection made mid-flush.
        guard activeLoadGeneration == generationBeforeFlush, hasPreviousChapter else { return }
        await performChapterLoad(
            at: currentChapterFlatIndex - 1,
            initialPageIndex: 0,
            jumpToLastPage: jumpToLastPage
        )
    }

    // MARK: - Page Navigation & Reading Mode

    /// Returns 1 page index (single/webtoon mode, solo cover page `0`, or wide double-spread page)
    /// or 2 page indices for double-page reading mode (`[1, 2]`, `[3, 4]`, ...).
    public var displayedPageIndices: [Int] {
        guard !pages.isEmpty else { return [] }
        let current = max(0, min(pages.count - 1, currentPageIndex))
        guard readingMode.isDoublePage else { return [current] }
        let spreads = doublePageSpreads()
        return spreads.first(where: { $0.contains(current) }) ?? [current]
    }

    /// Computes canonical spread groups for double-page mode:
    /// index `0` (cover / page 1) always displays solo `[0]`; pages `>= 1` pair `[1, 2]`, `[3, 4]`, ...
    /// while isolating any wide landscape scan (`aspectRatio > 1.15`) on its own page.
    private func doublePageSpreads() -> [[Int]] {
        guard !pages.isEmpty else { return [] }
        var spreads: [[Int]] = [[0]]
        var idx = 1
        while idx < pages.count {
            if let ratio = pageAspectRatios[idx], ratio > 1.15 {
                spreads.append([idx])
                idx += 1
            } else if idx + 1 < pages.count {
                if let nextRatio = pageAspectRatios[idx + 1], nextRatio > 1.15 {
                    spreads.append([idx])
                    idx += 1
                } else {
                    spreads.append([idx, idx + 1])
                    idx += 2
                }
            } else {
                spreads.append([idx])
                idx += 1
            }
        }
        return spreads
    }

    public func updatePageAspectRatio(_ ratio: Double, forPageAt index: Int) {
        guard ratio.isFinite, ratio > 0 else { return }
        if let existing = pageAspectRatios[index], abs(existing - ratio) < 0.01 {
            return
        }
        pageAspectRatios[index] = ratio
    }

    public func goToPage(_ index: Int) {
        guard !pages.isEmpty else { return }
        let clamped = max(0, min(pages.count - 1, index))
        guard clamped != currentPageIndex || pageStates[clamped] == nil else {
            preloadWindow(around: clamped)
            return
        }
        currentPageIndex = clamped
        preloadWindow(around: clamped)
        scheduleProgressSave()
    }

    /// Jumps to a target page and notifies continuous readers (such as Webtoon) to scroll explicitly.
    public func jumpToPage(_ index: Int) {
        guard !pages.isEmpty else { return }
        let clamped = max(0, min(pages.count - 1, index))
        goToPage(clamped)
        webtoonJumpRequest = (pageIndex: clamped, token: UUID())
    }

    /// Updates visible page tracking from continuous scroll without triggering another scroll jump.
    public func updateVisibleWebtoonPage(_ index: Int) {
        goToPage(index)
    }

    public func goToNextPage() async {
        guard !pages.isEmpty else { return }
        if readingMode.isDoublePage {
            let spreads = doublePageSpreads()
            let current = max(0, min(pages.count - 1, currentPageIndex))
            if let spreadIdx = spreads.firstIndex(where: { $0.contains(current) }),
               spreadIdx + 1 < spreads.count,
               let nextTarget = spreads[spreadIdx + 1].first {
                goToPage(nextTarget)
                return
            }
            if hasNextChapter {
                await nextChapter()
            }
            return
        }

        if currentPageIndex + 1 < pages.count {
            goToPage(currentPageIndex + 1)
        } else if hasNextChapter {
            await nextChapter()
        }
    }

    public func goToPreviousPage() async {
        guard !pages.isEmpty else { return }
        if readingMode.isDoublePage {
            let spreads = doublePageSpreads()
            let current = max(0, min(pages.count - 1, currentPageIndex))
            if let spreadIdx = spreads.firstIndex(where: { $0.contains(current) }),
               spreadIdx > 0,
               let prevTarget = spreads[spreadIdx - 1].first {
                goToPage(prevTarget)
                return
            }
            if hasPreviousChapter {
                await previousChapter(jumpToLastPage: true)
            }
            return
        }

        if currentPageIndex > 0 {
            goToPage(currentPageIndex - 1)
        } else if hasPreviousChapter {
            await previousChapter(jumpToLastPage: true)
        }
    }

    public func setReadingMode(_ mode: ReadingMode) {
        if isTimelinePreviewActive {
            cancelTimelinePreview()
        }
        readingMode = mode
        let defaults = userDefaultsSuiteName.flatMap { UserDefaults(suiteName: $0) } ?? .standard
        defaults.set(mode.rawValue, forKey: Self.readingModeDefaultsKey)
        if mode.isPaged {
            let syncedDirection = mode.defaultPagedDirection
            pagedDirection = syncedDirection
            defaults.set(syncedDirection.rawValue, forKey: ReaderPreferenceKeys.pagedDirection)
        }
        if mode == .webtoon {
            webtoonJumpRequest = (pageIndex: currentPageIndex, token: UUID())
        }
        if !pages.isEmpty {
            preloadWindow(around: currentPageIndex)
        }
    }

    /// Selects one of the 4 top-level reading modes (`单页阅读`, `左右双页`, `右左双页`, `纵向滚动`).
    /// - `singlePage`: preserves the current `pagedDirection`.
    /// - `doublePageLeftToRight` / `doublePageRightToLeft`: updates `pagedDirection` to match the spread default (`从左到右` / `从右到左`), which can subsequently be overridden independently via `setPagedDirection(_:)`.
    public func selectModeCategory(_ category: ReaderModeCategory) {
        if isTimelinePreviewActive {
            cancelTimelinePreview()
        }
        let defaults = userDefaultsSuiteName.flatMap { UserDefaults(suiteName: $0) } ?? .standard
        let targetMode: ReadingMode
        switch category {
        case .singlePage:
            targetMode = category.readingMode(pagedDirection: pagedDirection)
        case .doublePageLeftToRight:
            targetMode = .doublePageLeftToRight
            pagedDirection = .leftToRight
            defaults.set(PagedDirectionMode.leftToRight.rawValue, forKey: ReaderPreferenceKeys.pagedDirection)
        case .doublePageRightToLeft:
            targetMode = .doublePageRightToLeft
            pagedDirection = .rightToLeft
            defaults.set(PagedDirectionMode.rightToLeft.rawValue, forKey: ReaderPreferenceKeys.pagedDirection)
        case .webtoon:
            targetMode = .webtoon
        }
        readingMode = targetMode
        defaults.set(targetMode.rawValue, forKey: Self.readingModeDefaultsKey)
        if targetMode == .webtoon {
            webtoonJumpRequest = (pageIndex: currentPageIndex, token: UUID())
        }
        if !pages.isEmpty {
            preloadWindow(around: currentPageIndex)
        }
    }

    /// Updates page-turning direction (`从左到右` / `从右到左`) for paged modes without changing double-page spread order.
    public func setPagedDirection(_ direction: PagedDirectionMode) {
        pagedDirection = direction
        let defaults = userDefaultsSuiteName.flatMap { UserDefaults(suiteName: $0) } ?? .standard
        defaults.set(direction.rawValue, forKey: ReaderPreferenceKeys.pagedDirection)
        if readingMode.isSinglePage {
            let syncedMode = ReadingMode.singlePage(rightToLeft: direction == .rightToLeft)
            readingMode = syncedMode
            defaults.set(syncedMode.rawValue, forKey: Self.readingModeDefaultsKey)
        }
    }

    public func setScrollDirection(_ direction: ScrollDirectionMode) {
        scrollDirection = direction
        let defaults = userDefaultsSuiteName.flatMap { UserDefaults(suiteName: $0) } ?? .standard
        defaults.set(direction.rawValue, forKey: ReaderPreferenceKeys.scrollDirection)
    }

    public func setWebtoonWidthRatio(_ ratio: Double) {
        let clamped = WebtoonWidthPreset.clampedRatio(ratio)
        webtoonWidthRatio = clamped
        let defaults = userDefaultsSuiteName.flatMap { UserDefaults(suiteName: $0) } ?? .standard
        defaults.set(clamped, forKey: ReaderPreferenceKeys.webtoonWidthRatio)
    }

    public func setJogWheelEnabled(_ enabled: Bool) {
        isJogWheelEnabled = enabled
        let defaults = userDefaultsSuiteName.flatMap { UserDefaults(suiteName: $0) } ?? .standard
        defaults.set(enabled, forKey: ReaderPreferenceKeys.jogWheelEnabled)
        // 预览开关只在圆环时间线开启时可用：关闭圆环时一并关闭预览并取消进行中的预览。
        if !enabled {
            isArcTimelinePreviewEnabled = false
            defaults.set(false, forKey: ReaderPreferenceKeys.arcTimelinePreviewEnabled)
            if isTimelinePreviewActive {
                cancelTimelinePreview()
            }
        }
    }

    public func setArcTimelinePreviewEnabled(_ enabled: Bool) {
        isArcTimelinePreviewEnabled = enabled
        let defaults = userDefaultsSuiteName.flatMap { UserDefaults(suiteName: $0) } ?? .standard
        defaults.set(enabled, forKey: ReaderPreferenceKeys.arcTimelinePreviewEnabled)
        if !enabled && isTimelinePreviewActive {
            cancelTimelinePreview()
        }
    }

    public func toggleOverlay() {
        isOverlayVisible.toggle()
    }

    // MARK: - Arc Timeline Preview Scrubbing

    /// Starts arc-timeline preview mode at `initialPageIndex` (defaults to `currentPageIndex`)
    /// without altering the currently displayed main page.
    public func beginTimelinePreview(initialPageIndex: Int? = nil) {
        guard !pages.isEmpty else { return }
        let target = max(0, min(pages.count - 1, initialPageIndex ?? currentPageIndex))
        isTimelinePreviewActive = true
        timelinePreviewPageIndex = target
        preloadPreviewWindow(around: target)
    }

    /// Updates the floating preview target page without mutating `currentPageIndex` or `webtoonJumpRequest`.
    public func updateTimelinePreviewPage(_ index: Int) {
        guard !pages.isEmpty else { return }
        let target = max(0, min(pages.count - 1, index))
        if !isTimelinePreviewActive {
            isTimelinePreviewActive = true
        }
        timelinePreviewPageIndex = target
        preloadPreviewWindow(around: target)
    }

    /// Steps the preview target page by `delta`, initiating preview mode if inactive.
    public func stepTimelinePreview(by delta: Int) {
        guard !pages.isEmpty else { return }
        let base = isTimelinePreviewActive ? timelinePreviewPageIndex : currentPageIndex
        updateTimelinePreviewPage(base + delta)
    }

    /// Confirms the previewed page, closes preview state, and jumps the main reader to that page.
    public func confirmTimelinePreviewJump() {
        guard !pages.isEmpty else {
            resetPreviewState()
            return
        }
        let target = max(0, min(pages.count - 1, timelinePreviewPageIndex))
        resetPreviewState()
        jumpToPage(target)
    }

    /// Cancels preview scrubbing and keeps the main reader stationary at `currentPageIndex`.
    public func cancelTimelinePreview() {
        resetPreviewState()
        timelinePreviewPageIndex = currentPageIndex
    }

    public func previewPageState(at index: Int) -> ReaderPageLoadState {
        if case .loaded = pageStates[index] {
            return pageStates[index] ?? .idle
        }
        return previewPageStates[index] ?? .idle
    }

    public func previewPageData(at index: Int) -> Data? {
        if let mainData = pageData(at: index) {
            return mainData
        }
        if case .loaded(let previewData) = previewPageStates[index] {
            return previewData
        }
        return nil
    }

    /// Ensures preview bytes are fetched for `index` (used by vertical Webtoon preview columns).
    public func ensurePreviewPageLoaded(at index: Int) {
        startLoadingPreviewPageIfNeeded(at: index)
    }

    #if canImport(CoreGraphics) && canImport(ImageIO)
    /// Decodes a lightweight preview thumbnail (`maxPixelSize: 480` by default) without mutating
    /// full-resolution `3840` decoded image cache entries.
    public func downsampledPreviewImage(at index: Int, maxPixelSize: Int = 480) async -> CGImage? {
        guard pages.indices.contains(index), let data = previewPageData(at: index) else {
            return nil
        }
        let page = pages[index]
        let episodeArg: String? = allFlatChapters.isEmpty ? nil : page.chapterId
        let key = ImageCacheService.pageCacheKey(
            imageKey: page.imageKey,
            sourceKey: sourceKey,
            comicId: comicId,
            episodeId: episodeArg
        )
        return await imageCache.downsampledCGImage(
            forKey: key,
            data: data,
            maxPixelSize: maxPixelSize
        )
    }
    #endif

    // MARK: - Sliding-Window Image Prefetcher (`index+1...index+3`)

    /// Ensures the current page and upcoming sliding-window pages are loaded,
    /// cancelling out-of-window tasks and shedding distant in-memory byte buffers.
    public func preloadWindow(around index: Int) {
        guard !pages.isEmpty else { return }
        let clamped = max(0, min(pages.count - 1, index))
        let backwardFetch = readingMode == .webtoon ? 3 : (readingMode.isDoublePage ? 2 : 1)
        let forwardFetch = readingMode == .webtoon ? 5 : (readingMode.isDoublePage ? 4 : 3)
        let lowerFetchBound = max(0, clamped - backwardFetch)
        let upperFetchBound = min(pages.count - 1, clamped + forwardFetch)
        let activeFetchRange = lowerFetchBound...upperFetchBound

        // Cancel tasks outside the active sliding window.
        for (idx, entry) in pageTasks where !activeFetchRange.contains(idx) {
            entry.task.cancel()
            pageTasks.removeValue(forKey: idx)
            if case .loading = pageStates[idx] {
                pageStates[idx] = .idle
            }
        }

        // Release distant in-memory Data entries from @Observable state while disk cache retains them.
        let backwardKeep = readingMode == .webtoon ? 5 : 4
        let forwardKeep = readingMode == .webtoon ? 7 : 6
        let lowerKeepBound = max(0, clamped - backwardKeep)
        let upperKeepBound = min(pages.count - 1, clamped + forwardKeep)
        let keepRange = lowerKeepBound...upperKeepBound
        for idx in Array(pageStates.keys) where !keepRange.contains(idx) {
            pageStates.removeValue(forKey: idx)
        }

        // Prioritize current page, then forward sliding window, then preceding neighbor(s).
        var prioritizedIndices: [Int] = [clamped]
        if clamped + 1 <= upperFetchBound {
            prioritizedIndices.append(contentsOf: (clamped + 1)...upperFetchBound)
        }
        if lowerFetchBound < clamped {
            prioritizedIndices.append(contentsOf: (lowerFetchBound..<clamped).reversed())
        }

        for pageIndex in prioritizedIndices {
            startLoadingPageIfNeeded(at: pageIndex)
        }
    }

    /// Demand-loads a specific page if idle/unloaded without cancelling existing active tasks.
    public func ensurePageLoaded(at index: Int) {
        startLoadingPageIfNeeded(at: index)
    }

    public func retryPage(at index: Int) {
        guard pages.indices.contains(index) else { return }
        pageTasks[index]?.task.cancel()
        pageTasks.removeValue(forKey: index)
        pageStates[index] = .idle
        startLoadingPageIfNeeded(at: index)
    }

    public func pageState(at index: Int) -> ReaderPageLoadState {
        pageStates[index] ?? .idle
    }

    public func pageData(at index: Int) -> Data? {
        if case .loaded(let data) = pageStates[index] {
            return data
        }
        return nil
    }

    #if canImport(CoreGraphics) && canImport(ImageIO)
    /// Decodes a 4K-safe downsampled `CGImage` for the page at `index`.
    public func downsampledPageImage(at index: Int, maxPixelSize: Int = 3840) async -> CGImage? {
        guard pages.indices.contains(index), let data = pageData(at: index) else {
            return nil
        }
        let page = pages[index]
        let episodeArg: String? = allFlatChapters.isEmpty ? nil : page.chapterId
        let key = ImageCacheService.pageCacheKey(
            imageKey: page.imageKey,
            sourceKey: sourceKey,
            comicId: comicId,
            episodeId: episodeArg
        )
        return await imageCache.downsampledCGImage(
            forKey: key,
            data: data,
            maxPixelSize: maxPixelSize
        )
    }
    #endif

    // MARK: - History Persistence

    /// Identity of the progress most recently written to history. Used to avoid a second
    /// full-history write when `onDisappear` fires more than once without new progress.
    private struct PersistedProgressSignature: Equatable {
        let chapterNumber: Int
        let chapterId: String?
        let chapterTitle: String?
        let pageNumber: Int
        let groupIndex: Int?
        let maxPage: Int?
    }

    private var lastPersistedProgress: PersistedProgressSignature?

    /// Signature of the write currently awaiting `recordProgress`. Registered before the
    /// first await (optimistic single-flight) so a concurrent caller skips instead of
    /// double-writing the same progress (TOCTOU guard).
    private var inFlightProgressSignature: PersistedProgressSignature?

    /// Single-flight teardown handle. The first caller creates the task; every later
    /// caller awaits this SAME task's `value` instead of returning early, so `dismiss()`
    /// can never race ahead of an in-flight flush. Intentionally NOT cleared when the
    /// task finishes — that keeps repeated `cleanupOnDisappear` idempotent. It is reset
    /// only at a fresh lifecycle entry (see `loadChapter(at:)`).
    private var cleanupTask: Task<Void, Never>?
    /// Mirrors whether `cleanupTask` is still running so a chapter switch during teardown
    /// cannot clear the shared handle and re-open the race window.
    private var isCleanupInFlight = false

    /// Immediately persists reading progress and cancels background prefetch tasks when closing the reader.
    public func flushProgress() async {
        historySaveTask?.cancel()
        historySaveTask = nil
        await persistProgressNow()
    }

    /// Single-flight, idempotent teardown. The first `onDisappear`/`onClose` caller owns
    /// the flush; a second caller waits for that exact task rather than returning while
    /// the first flush is still in flight. Repeated cleanup after completion is a no-op.
    public func cleanupOnDisappear() async {
        if let cleanupTask {
            // Later caller: wait for the SAME result (no early return → no dismiss race).
            await cleanupTask.value
            return
        }
        isCleanupInFlight = true
        let task = Task { [weak self] in
            guard let self else { return }
            await self.flushProgress()
            self.cancelAllPageTasks()
            self.resetPreviewState()
            self.isCleanupInFlight = false
        }
        cleanupTask = task
        await task.value
    }

    private func scheduleProgressSave() {
        historySaveTask?.cancel()
        historySaveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled, let self else { return }
            await self.persistProgressNow()
        }
    }

    private func persistProgressNow() async {
        guard !comicId.isEmpty, sourceKey != "local", currentChapterContext != nil else {
            return
        }
        let title = comicTitle.isEmpty ? (details?.title ?? comicId) : comicTitle
        let cover = comicCover.isEmpty ? (details?.cover ?? "") : comicCover
        let subtitle = details?.subtitle ?? details?.findAuthor()

        // Settle loop: only one writer is in flight at a time. After each successful
        // write we recompute the signature from LIVE state, so progress that advanced
        // while the write was awaiting is written next instead of being lost to an
        // older snapshot. A second concurrent caller sees the in-flight marker and skips.
        while true {
            guard let context = currentChapterContext else { return }
            let pageNumber = pages.isEmpty ? 1 : (currentPageIndex + 1)
            let maxPage = pages.isEmpty ? nil : pages.count
            let signature = PersistedProgressSignature(
                chapterNumber: context.chapterNumber,
                chapterId: context.chapterId,
                chapterTitle: context.chapterTitle,
                pageNumber: pageNumber,
                groupIndex: context.groupNumber,
                maxPage: maxPage
            )
            // HistoryStore.recordProgress always rewrites the whole store. Skip when the
            // visible reading position has not advanced since the last successful write.
            guard lastPersistedProgress != signature else { return }
            guard inFlightProgressSignature == nil else { return }

            // Optimistic single-flight registration BEFORE the first await: a concurrent
            // cleanup / debounce caller now skips instead of passing the same comparison.
            inFlightProgressSignature = signature
            let saved = try? await historyStore.recordProgress(
                comicId: comicId,
                sourceKey: sourceKey,
                title: title,
                subtitle: subtitle,
                cover: cover,
                chapterIndex: context.chapterNumber,
                chapterId: context.chapterId,
                chapterTitle: context.chapterTitle,
                pageIndex: pageNumber,
                groupIndex: context.groupNumber,
                maxPage: maxPage
            )
            if saved != nil {
                lastPersistedProgress = signature
                inFlightProgressSignature = nil
                // Loop once more: if a newer page/chapter signature appeared during the
                // write, persist that newest value rather than leaving stale progress.
                continue
            }
            // Failure: roll back the in-flight marker so a later flush can retry.
            inFlightProgressSignature = nil
            return
        }
    }

    // MARK: - Private Page & Preview Loading

    private func startLoadingPageIfNeeded(at index: Int) {
        guard pages.indices.contains(index) else { return }
        switch pageStates[index] {
        case .loading, .loaded:
            return
        case .idle, .failed, .none:
            break
        }

        let page = pages[index]
        let episodeArg: String? = allFlatChapters.isEmpty ? nil : page.chapterId
        let generation = activeLoadGeneration
        let taskToken = UUID()
        pageStates[index] = .loading

        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let data = try await self.imageCache.loadPageImageData(
                    imageKey: page.imageKey,
                    sourceKey: self.sourceKey,
                    comicId: self.comicId,
                    episodeId: episodeArg
                )
                guard self.activeLoadGeneration == generation,
                      self.pageTasks[index]?.token == taskToken else {
                    return
                }
                if Task.isCancelled {
                    if case .loading = self.pageStates[index] {
                        self.pageStates[index] = .idle
                    }
                    self.pageTasks.removeValue(forKey: index)
                    return
                }
                self.pageStates[index] = .loaded(data)
                self.pageTasks.removeValue(forKey: index)
            } catch {
                guard self.activeLoadGeneration == generation,
                      self.pageTasks[index]?.token == taskToken else {
                    return
                }
                if Self.isCancellationError(error) {
                    if case .loading = self.pageStates[index] {
                        self.pageStates[index] = .idle
                    }
                    self.pageTasks.removeValue(forKey: index)
                    return
                }
                self.pageStates[index] = .failed(error.localizedDescription)
                self.pageTasks.removeValue(forKey: index)
            }
        }
        pageTasks[index] = PageLoadTaskEntry(token: taskToken, task: task)
    }

    private func preloadPreviewWindow(around index: Int) {
        guard !pages.isEmpty else { return }
        let clamped = max(0, min(pages.count - 1, index))
        let radius = readingMode == .webtoon ? 4 : 2
        let lowerFetchBound = max(0, clamped - radius)
        let upperFetchBound = min(pages.count - 1, clamped + radius)
        let activeFetchRange = lowerFetchBound...upperFetchBound

        for (idx, entry) in previewTasks where !activeFetchRange.contains(idx) {
            entry.task.cancel()
            previewTasks.removeValue(forKey: idx)
            if case .loading = previewPageStates[idx] {
                previewPageStates[idx] = .idle
            }
        }

        let keepRadius = readingMode == .webtoon ? 8 : 4
        let keepRange = max(0, clamped - keepRadius)...min(pages.count - 1, clamped + keepRadius)
        for idx in Array(previewPageStates.keys) where !keepRange.contains(idx) {
            previewPageStates.removeValue(forKey: idx)
        }

        var prioritizedIndices: [Int] = [clamped]
        for offset in 1...radius {
            if clamped + offset <= upperFetchBound {
                prioritizedIndices.append(clamped + offset)
            }
            if clamped - offset >= lowerFetchBound {
                prioritizedIndices.append(clamped - offset)
            }
        }

        for pageIndex in prioritizedIndices {
            startLoadingPreviewPageIfNeeded(at: pageIndex)
        }
    }

    private func startLoadingPreviewPageIfNeeded(at index: Int) {
        guard pages.indices.contains(index) else { return }
        if let mainData = pageData(at: index) {
            if case .loaded = previewPageStates[index] {
                return
            }
            previewPageStates[index] = .loaded(mainData)
            return
        }
        switch previewPageStates[index] {
        case .loading, .loaded:
            return
        case .idle, .failed, .none:
            break
        }

        let page = pages[index]
        let episodeArg: String? = allFlatChapters.isEmpty ? nil : page.chapterId
        let loadGen = activeLoadGeneration
        let previewGen = previewGeneration
        let taskToken = UUID()
        previewPageStates[index] = .loading

        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let data = try await self.imageCache.loadPageImageData(
                    imageKey: page.imageKey,
                    sourceKey: self.sourceKey,
                    comicId: self.comicId,
                    episodeId: episodeArg
                )
                guard self.activeLoadGeneration == loadGen,
                      self.previewGeneration == previewGen,
                      self.previewTasks[index]?.token == taskToken else {
                    return
                }
                if Task.isCancelled {
                    if case .loading = self.previewPageStates[index] {
                        self.previewPageStates[index] = .idle
                    }
                    self.previewTasks.removeValue(forKey: index)
                    return
                }
                self.previewPageStates[index] = .loaded(data)
                self.previewTasks.removeValue(forKey: index)
            } catch {
                guard self.activeLoadGeneration == loadGen,
                      self.previewGeneration == previewGen,
                      self.previewTasks[index]?.token == taskToken else {
                    return
                }
                if Self.isCancellationError(error) {
                    if case .loading = self.previewPageStates[index] {
                        self.previewPageStates[index] = .idle
                    }
                    self.previewTasks.removeValue(forKey: index)
                    return
                }
                self.previewPageStates[index] = .failed(error.localizedDescription)
                self.previewTasks.removeValue(forKey: index)
            }
        }
        previewTasks[index] = PageLoadTaskEntry(token: taskToken, task: task)
    }

    private static func isCancellationError(_ error: any Error) -> Bool {
        if Task.isCancelled || error is CancellationError {
            return true
        }
        if let urlError = error as? URLError, urlError.code == .cancelled {
            return true
        }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
    }

    private func cancelAllPageTasks() {
        for entry in pageTasks.values {
            entry.task.cancel()
        }
        pageTasks.removeAll()
    }

    private func resetPreviewState() {
        previewGeneration &+= 1
        for entry in previewTasks.values {
            entry.task.cancel()
        }
        previewTasks.removeAll()
        previewPageStates.removeAll()
        isTimelinePreviewActive = false
    }

    private func resolveFlatChapterIndex(chapterNumber: Int, groupNumber: Int?) -> Int {
        guard let chapters, !chapters.isEmpty else { return 0 }
        let zeroBasedChapter = max(0, chapterNumber - 1)
        guard chapters.isGrouped else {
            return min(chapters.totalCount - 1, zeroBasedChapter)
        }
        let targetGroup = max(0, (groupNumber ?? 1) - 1)
        var offset = 0
        for g in 0..<min(targetGroup, chapters.groupCount) {
            offset += chapters.chapters(atGroupIndex: g).count
        }
        return min(chapters.totalCount - 1, offset + zeroBasedChapter)
    }

    private func buildChapterContext(flatIndex: Int) -> ReaderChapterContext {
        let title = comicTitle.isEmpty ? (details?.title ?? comicId) : comicTitle
        guard let chapters, !chapters.isEmpty else {
            return ReaderChapterContext(
                comicId: comicId,
                sourceKey: sourceKey,
                comicTitle: title,
                chapterId: "0",
                chapterTitle: "第 1 话",
                chapterNumber: 1,
                groupNumber: nil
            )
        }

        if !chapters.isGrouped {
            let flatList = chapters.allChapters
            let ch = flatList[flatIndex]
            return ReaderChapterContext(
                comicId: comicId,
                sourceKey: sourceKey,
                comicTitle: title,
                chapterId: ch.id,
                chapterTitle: ch.title,
                chapterNumber: flatIndex + 1,
                groupNumber: nil
            )
        }

        var remaining = flatIndex
        for g in 0..<chapters.groupCount {
            let groupChapters = chapters.chapters(atGroupIndex: g)
            if remaining < groupChapters.count {
                let ch = groupChapters[remaining]
                return ReaderChapterContext(
                    comicId: comicId,
                    sourceKey: sourceKey,
                    comicTitle: title,
                    chapterId: ch.id,
                    chapterTitle: ch.title,
                    chapterNumber: remaining + 1,
                    groupNumber: g + 1
                )
            }
            remaining -= groupChapters.count
        }

        let fallback = chapters.allChapters[flatIndex]
        return ReaderChapterContext(
            comicId: comicId,
            sourceKey: sourceKey,
            comicTitle: title,
            chapterId: fallback.id,
            chapterTitle: fallback.title,
            chapterNumber: flatIndex + 1,
            groupNumber: nil
        )
    }
}
