import Foundation
import Observation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// ViewModel managing pure-online comic reading: `loadEp` page fetching,
/// sliding-window image preloading (`index + 1 ... index + 3`), LTR/RTL/Webtoon reading modes,
/// chapter switching (flat & grouped), and debounced reading progress persistence.
@MainActor
@Observable
public final class ReaderViewModel {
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
    public var scrollDirection: ScrollDirectionMode
    public var webtoonWidthRatio: Double
    public var isJogWheelEnabled: Bool
    public var isLoadingChapter: Bool = false
    public var errorMessage: String?
    public var isOverlayVisible: Bool = false
    public private(set) var pageAspectRatios: [Int: Double] = [:]
    public private(set) var webtoonJumpRequest: (pageIndex: Int, token: UUID)?

    private var hasStarted: Bool = false
    private var pageTasks: [Int: Task<Void, Never>] = [:]
    private var historySaveTask: Task<Void, Never>?
    private var activeLoadGeneration: UInt64 = 0

    // MARK: - Computed Properties

    public var totalPages: Int {
        pages.count
    }

    /// 1-based current page number for HUD & history display.
    public var currentDisplayPageNumber: Int {
        guard !pages.isEmpty else { return 0 }
        return min(pages.count, max(1, currentPageIndex + 1))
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
        if let rawMode = defaults.string(forKey: Self.readingModeDefaultsKey),
           let savedMode = ReadingMode(rawValue: rawMode) {
            self.readingMode = savedMode
        } else {
            self.readingMode = .leftToRight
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
        cancelAllPageTasks()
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
            if readingMode == .webtoon && resolvedPage > 0 {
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

    public func nextChapter() async {
        guard hasNextChapter else { return }
        await flushProgress()
        await loadChapter(at: currentChapterFlatIndex + 1, initialPageIndex: 0)
    }

    public func previousChapter(jumpToLastPage: Bool = false) async {
        guard hasPreviousChapter else { return }
        await flushProgress()
        await loadChapter(
            at: currentChapterFlatIndex - 1,
            initialPageIndex: 0,
            jumpToLastPage: jumpToLastPage
        )
    }

    // MARK: - Page Navigation & Reading Mode

    /// Returns 1 page index (single/webtoon mode or wide double-spread page) or 2 page indices
    /// for double-page reading mode.
    public var displayedPageIndices: [Int] {
        guard !pages.isEmpty else { return [] }
        let current = max(0, min(pages.count - 1, currentPageIndex))
        guard readingMode.isDoublePage else { return [current] }

        if let currentRatio = pageAspectRatios[current], currentRatio > 1.15 {
            return [current]
        }

        let next = current + 1
        guard next < pages.count else { return [current] }
        if let nextRatio = pageAspectRatios[next], nextRatio > 1.15 {
            return [current]
        }
        return [current, next]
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
        let step = readingMode.isDoublePage ? max(1, displayedPageIndices.count) : 1
        if currentPageIndex + step < pages.count {
            goToPage(currentPageIndex + step)
        } else if hasNextChapter {
            await nextChapter()
        }
    }

    public func goToPreviousPage() async {
        guard !pages.isEmpty else { return }
        if currentPageIndex > 0 {
            if !readingMode.isDoublePage {
                goToPage(currentPageIndex - 1)
            } else {
                let prev = currentPageIndex - 1
                if prev == 0 {
                    goToPage(0)
                } else if (pageAspectRatios[prev] ?? 0) > 1.15 || (pageAspectRatios[prev - 1] ?? 0) > 1.15 {
                    goToPage(prev)
                } else {
                    goToPage(max(0, currentPageIndex - 2))
                }
            }
        } else if hasPreviousChapter {
            await previousChapter(jumpToLastPage: true)
        }
    }

    public func setReadingMode(_ mode: ReadingMode) {
        readingMode = mode
        let defaults = userDefaultsSuiteName.flatMap { UserDefaults(suiteName: $0) } ?? .standard
        defaults.set(mode.rawValue, forKey: Self.readingModeDefaultsKey)
        if mode == .webtoon {
            webtoonJumpRequest = (pageIndex: currentPageIndex, token: UUID())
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
    }

    public func toggleOverlay() {
        isOverlayVisible.toggle()
    }

    // MARK: - Sliding-Window Image Prefetcher (`index+1...index+3`)

    /// Ensures the current page and upcoming `index + 1 ... index + 3` pages are loaded,
    /// cancelling out-of-window tasks and shedding distant in-memory byte buffers.
    public func preloadWindow(around index: Int) {
        guard !pages.isEmpty else { return }
        let clamped = max(0, min(pages.count - 1, index))
        let lowerFetchBound = max(0, clamped - (readingMode.isDoublePage ? 2 : 1))
        let upperFetchBound = min(pages.count - 1, clamped + (readingMode.isDoublePage ? 4 : 3))
        let activeFetchRange = lowerFetchBound...upperFetchBound

        // Cancel tasks outside the active sliding window.
        for (idx, task) in pageTasks where !activeFetchRange.contains(idx) {
            task.cancel()
            pageTasks.removeValue(forKey: idx)
        }

        // Release distant in-memory Data entries from @Observable state while disk cache retains them.
        let lowerKeepBound = max(0, clamped - 4)
        let upperKeepBound = min(pages.count - 1, clamped + 6)
        let keepRange = lowerKeepBound...upperKeepBound
        for idx in Array(pageStates.keys) where !keepRange.contains(idx) {
            pageStates.removeValue(forKey: idx)
        }

        // Prioritize current page, then forward sliding window index+1..index+3, then index-1.
        var prioritizedIndices: [Int] = [clamped]
        if clamped + 1 <= upperFetchBound {
            prioritizedIndices.append(contentsOf: (clamped + 1)...upperFetchBound)
        }
        if lowerFetchBound < clamped {
            prioritizedIndices.append(lowerFetchBound)
        }

        for pageIndex in prioritizedIndices {
            startLoadingPageIfNeeded(at: pageIndex)
        }
    }

    public func retryPage(at index: Int) {
        guard pages.indices.contains(index) else { return }
        pageTasks[index]?.cancel()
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

    /// Immediately persists reading progress and cancels background prefetch tasks when closing the reader.
    public func flushProgress() async {
        historySaveTask?.cancel()
        historySaveTask = nil
        await persistProgressNow()
    }

    public func cleanupOnDisappear() async {
        await flushProgress()
        cancelAllPageTasks()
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
        guard !comicId.isEmpty, sourceKey != "local", let context = currentChapterContext else {
            return
        }
        let pageNumber = pages.isEmpty ? 1 : (currentPageIndex + 1)
        let title = comicTitle.isEmpty ? (details?.title ?? comicId) : comicTitle
        let cover = comicCover.isEmpty ? (details?.cover ?? "") : comicCover
        let subtitle = details?.subtitle ?? details?.findAuthor()

        _ = try? await historyStore.recordProgress(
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
            maxPage: pages.isEmpty ? nil : pages.count
        )
    }

    // MARK: - Private Page Loading & Chapter Mapping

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
                await MainActor.run {
                    guard !Task.isCancelled, self.activeLoadGeneration == generation else { return }
                    self.pageStates[index] = .loaded(data)
                    self.pageTasks.removeValue(forKey: index)
                }
            } catch is CancellationError {
                await MainActor.run {
                    guard self.activeLoadGeneration == generation else { return }
                    if case .loading = self.pageStates[index] {
                        self.pageStates[index] = .idle
                    }
                    self.pageTasks.removeValue(forKey: index)
                }
            } catch {
                await MainActor.run {
                    guard !Task.isCancelled, self.activeLoadGeneration == generation else { return }
                    self.pageStates[index] = .failed(error.localizedDescription)
                    self.pageTasks.removeValue(forKey: index)
                }
            }
        }
        pageTasks[index] = task
    }

    private func cancelAllPageTasks() {
        for task in pageTasks.values {
            task.cancel()
        }
        pageTasks.removeAll()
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
