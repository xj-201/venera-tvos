import Foundation
import Observation

/// ViewModel managing comic metadata, chapter listing, per-source account favorite toggling,
/// like/star rating, thumbnail previews, and reading-history resume state.
///
/// Strictly pure-online: omits offline chapter/archive download state.
@MainActor
@Observable
public final class ComicDetailViewModel {
    private let sourceManager: ComicSourceManager
    private let historyStore: HistoryStore
    private let favoriteStatusStore: FavoriteStatusStore?
    private let localBookshelfStore: LocalBookshelfStore?

    public let comicId: String
    public let sourceKey: String
    public let initialComic: Comic?

    // MARK: - Core State

    public var source: ComicSourceDescriptor?
    public var details: ComicDetails?
    public var readingHistory: HistoryItem?

    public var isLoading: Bool = false
    public var errorMessage: String?
    public var actionMessage: String?

    // MARK: - Per-Source Account Favorites

    public var isFavorite: Bool = false
    public var availableFolders: [FavoriteFolder] = []
    public var favoritedFolderIDs: Set<String> = []
    public var isLoadingFolders: Bool = false
    public var isUpdatingFavorite: Bool = false

    // MARK: - Like & Star Rating

    public var isLiked: Bool = false
    public var likesCount: Int?
    public var isUpdatingLike: Bool = false
    public var currentRatingStars: Double?
    public var isSubmittingRating: Bool = false

    // MARK: - Chapters & Thumbnails

    public var selectedChapterGroupIndex: Int = 0
    public var reverseChapterOrder: Bool = false
    public var thumbnails: [String] = []
    public var isLoadingMoreThumbnails: Bool = false
    private var thumbnailsNextToken: String?

    public var hasMoreThumbnails: Bool {
        thumbnailsNextToken?.isEmpty == false && source?.supportsThumbnailsLoader == true
    }

    public var displayTitle: String {
        details?.title ?? initialComic?.title ?? ""
    }

    public var displayCover: String {
        details?.cover ?? initialComic?.cover ?? ""
    }

    public var displaySubtitle: String? {
        details?.subtitle ?? initialComic?.subtitle
    }

    /// `true` when the source declares no account favorites, so favorites fall back to the
    /// source's folder inside the local bookshelf.
    public var usesLocalFavorites: Bool {
        guard let source else { return false }
        return !source.supportsFavorites
    }

    /// Whether the detail page should present a favorite toggle: either the source exposes
    /// mutable account favorites, or the source has no favorites and falls back to the local
    /// bookshelf folder.
    public var canToggleFavorite: Bool {
        if usesLocalFavorites { return true }
        return source?.supportsFavorites == true && source?.favorites?.supportsAddOrRemove == true
    }

    public var isMultiFolderFavorites: Bool {
        if usesLocalFavorites { return false }
        return source?.favorites?.multiFolder == true
    }

    public var isLoggedInToSource: Bool {
        guard let source else { return false }
        if source.account == nil { return true }
        return sourceManager.isLoggedIn(sourceKey: sourceKey)
    }

    // MARK: - Initialization

    public init(
        comicId: String,
        sourceKey: String,
        initialComic: Comic? = nil,
        sourceManager: ComicSourceManager,
        historyStore: HistoryStore,
        favoriteStatusStore: FavoriteStatusStore? = nil,
        localBookshelfStore: LocalBookshelfStore? = nil
    ) {
        self.comicId = comicId
        self.sourceKey = sourceKey
        self.initialComic = initialComic
        self.sourceManager = sourceManager
        self.historyStore = historyStore
        self.favoriteStatusStore = favoriteStatusStore
        self.localBookshelfStore = localBookshelfStore
    }

    // MARK: - Loading

    public func load() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        source = await sourceManager.source(forKey: sourceKey)
        readingHistory = try? await historyStore.find(comicId: comicId, sourceKey: sourceKey)

        do {
            let loadedDetails = try await sourceManager.parser.loadComicInfo(
                sourceKey: sourceKey,
                comicId: comicId
            )
            details = loadedDetails
            // 收藏状态解析优先级：
            //   0) 源没有账号收藏夹 -> 以本地书架为准；
            //   1) 源明确表态（true / false）-> 以源为准；
            //   2) 源未表态（nil）-> 回退到本地 FavoriteStatusStore。
            //
            // 修的是这个缺陷：本 VM 之前对 store **只写不读**，导致源不返回
            // isFavorite 时（如漫画柜）详情页永远显示「收藏」，即使本地已记录
            // 为已收藏。注意只在 nil 时回退——源明确返回 false 时不得被本地记录覆盖。
            if usesLocalFavorites {
                await refreshLocalFavoriteStatus()
            } else if let sourceFavorite = loadedDetails.isFavorite {
                isFavorite = sourceFavorite
            } else if let store = favoriteStatusStore {
                isFavorite = store.isFavorited(comicId: comicId, sourceKey: sourceKey)
            } else {
                isFavorite = false
            }
            isLiked = loadedDetails.isLiked ?? false
            likesCount = loadedDetails.likesCount
            currentRatingStars = loadedDetails.stars
            thumbnails = loadedDetails.thumbnails ?? []

            if let groupIndex = readingHistory?.groupIndex,
               groupIndex >= 1,
               let chapters = loadedDetails.chapters,
               chapters.isGrouped,
               groupIndex - 1 < chapters.groupCount {
                selectedChapterGroupIndex = groupIndex - 1
            }

            if usesLocalFavorites {
                return
            }

            if isMultiFolderFavorites && isLoggedInToSource {
                if loadedDetails.isFavorite == true {
                    favoriteStatusStore?.setFavorited(true, comicId: comicId, sourceKey: sourceKey)
                }
                await refreshFavoriteFoldersQuietly()
            } else if let knownFavorite = loadedDetails.isFavorite {
                favoriteStatusStore?.setFavorited(knownFavorite, comicId: comicId, sourceKey: sourceKey)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func refreshHistory() async {
        readingHistory = try? await historyStore.find(comicId: comicId, sourceKey: sourceKey)
    }

    // MARK: - Per-Source Account Favorites

    public func loadFavoriteFoldersForPicker() async {
        guard isMultiFolderFavorites else { return }
        guard isLoggedInToSource else {
            errorMessage = AppError.notLoggedIn(sourceKey: sourceKey).localizedDescription
            return
        }

        isLoadingFolders = true
        defer { isLoadingFolders = false }

        do {
            let result = try await sourceManager.parser.loadFavoriteFolders(
                sourceKey: sourceKey,
                comicId: comicId
            )
            availableFolders = result.folders
            favoritedFolderIDs = Set(result.favoritedFolderIDs)
            isFavorite = !favoritedFolderIDs.isEmpty
            favoriteStatusStore?.setFavorited(isFavorite, comicId: comicId, sourceKey: sourceKey)
        } catch {
            actionMessage = error.localizedDescription
        }
    }

    /// Toggles favorite status for a single-folder source, or removes/toggles a specific folder on multi-folder sources.
    public func toggleFavorite(inFolder folderId: String = "") async {
        guard canToggleFavorite else { return }
        if usesLocalFavorites {
            await toggleLocalFavorite()
            return
        }
        guard isLoggedInToSource else {
            actionMessage = "请先在书架页登录「\(source?.name ?? sourceKey)」账号。"
            return
        }

        isUpdatingFavorite = true
        defer { isUpdatingFavorite = false }

        if isMultiFolderFavorites {
            guard !folderId.isEmpty else { return }
            let currentlyInFolder = favoritedFolderIDs.contains(folderId)
            let isAdding = !currentlyInFolder
            do {
                try await sourceManager.parser.addOrDeleteFavorite(
                    sourceKey: sourceKey,
                    comicId: comicId,
                    folderId: folderId,
                    isAdding: isAdding,
                    favoriteId: nil
                )
                if isAdding {
                    if source?.favorites?.singleFolderForSingleComic == true {
                        favoritedFolderIDs = [folderId]
                    } else {
                        favoritedFolderIDs.insert(folderId)
                    }
                } else {
                    favoritedFolderIDs.remove(folderId)
                }
                isFavorite = !favoritedFolderIDs.isEmpty
                favoriteStatusStore?.setFavorited(isFavorite, comicId: comicId, sourceKey: sourceKey)
                actionMessage = isAdding ? "已添加到收藏夹" : "已从收藏夹移除"
            } catch {
                actionMessage = error.localizedDescription
            }
        } else {
            let isAdding = !isFavorite
            do {
                try await sourceManager.parser.addOrDeleteFavorite(
                    sourceKey: sourceKey,
                    comicId: comicId,
                    folderId: folderId,
                    isAdding: isAdding,
                    favoriteId: nil
                )
                isFavorite = isAdding
                favoriteStatusStore?.setFavorited(isAdding, comicId: comicId, sourceKey: sourceKey)
                actionMessage = isAdding ? "已收藏" : "已取消收藏"
            } catch {
                actionMessage = error.localizedDescription
            }
        }
    }

    // MARK: - Like & Star Rating

    public func toggleLike() async {
        guard source?.supportsLikeComic == true else { return }
        let targetLiked = !isLiked
        isUpdatingLike = true
        defer { isUpdatingLike = false }

        do {
            try await sourceManager.parser.likeComic(
                sourceKey: sourceKey,
                comicId: comicId,
                isLiking: targetLiked
            )
            isLiked = targetLiked
            if let existing = likesCount {
                likesCount = max(0, existing + (targetLiked ? 1 : -1))
            }
        } catch {
            actionMessage = error.localizedDescription
        }
    }

    /// Submits a star rating in `0...10` half-star increments (matching Venera's `starRating` contract).
    public func submitStarRating(halfStars: Int) async {
        guard source?.supportsStarRating == true else { return }
        let clamped = max(0, min(10, halfStars))
        isSubmittingRating = true
        defer { isSubmittingRating = false }

        do {
            try await sourceManager.parser.starRating(
                sourceKey: sourceKey,
                comicId: comicId,
                rating: clamped
            )
            currentRatingStars = Double(clamped) / 2.0
            actionMessage = "评分成功"
        } catch {
            actionMessage = error.localizedDescription
        }
    }

    // MARK: - Chapters & Thumbnails & Tag Jumps

    public func displayedChapters(inGroupIndex groupIndex: Int? = nil) -> [(number: Int, chapter: ComicChapter)] {
        guard let chapters = details?.chapters else { return [] }
        let list: [ComicChapter]
        if chapters.isGrouped {
            let idx = groupIndex ?? selectedChapterGroupIndex
            list = chapters.chapters(atGroupIndex: idx)
        } else {
            list = chapters.allChapters
        }
        let numbered = list.enumerated().map { (number: $0.offset + 1, chapter: $0.element) }
        return reverseChapterOrder ? numbered.reversed() : numbered
    }

    public func isChapterRead(chapterNumber: Int, groupNumber: Int? = nil) -> Bool {
        readingHistory?.isChapterRead(chapterNumber: chapterNumber, groupNumber: groupNumber) ?? false
    }

    public func loadMoreThumbnails() async {
        guard !isLoadingMoreThumbnails, source?.supportsThumbnailsLoader == true else { return }
        isLoadingMoreThumbnails = true
        defer { isLoadingMoreThumbnails = false }

        do {
            let res = try await sourceManager.parser.loadThumbnails(
                sourceKey: sourceKey,
                comicId: comicId,
                nextToken: thumbnailsNextToken
            )
            thumbnails.append(contentsOf: res.thumbnails)
            thumbnailsNextToken = res.nextToken
        } catch {
            actionMessage = error.localizedDescription
        }
    }

    public func resolveTagClick(namespace: String, tag: String) async -> PageJumpTarget? {
        try? await sourceManager.parser.onClickTag(
            sourceKey: sourceKey,
            namespace: namespace,
            tag: tag
        )
    }

    // MARK: - Private Helpers

    private func refreshLocalFavoriteStatus() async {
        guard let localBookshelfStore else {
            isFavorite = false
            return
        }
        let favorited = (try? await localBookshelfStore.isFavorited(
            comicId: comicId,
            sourceKey: sourceKey
        )) ?? false
        isFavorite = favorited
        favoriteStatusStore?.setFavorited(favorited, comicId: comicId, sourceKey: sourceKey)
    }

    private func toggleLocalFavorite() async {
        guard let localBookshelfStore else { return }
        guard let snapshot = details?.toComic() ?? initialComic else {
            actionMessage = "漫画信息尚未加载完成，请稍后再试。"
            return
        }

        isUpdatingFavorite = true
        defer { isUpdatingFavorite = false }

        let isAdding = !isFavorite
        do {
            if isAdding {
                try await localBookshelfStore.add(snapshot)
            } else {
                try await localBookshelfStore.remove(comicId: comicId, sourceKey: sourceKey)
            }
            isFavorite = isAdding
            favoriteStatusStore?.setFavorited(isAdding, comicId: comicId, sourceKey: sourceKey)
            actionMessage = isAdding ? "已收藏到本地书架" : "已从本地书架移除"
        } catch {
            actionMessage = error.localizedDescription
        }
    }

    private func refreshFavoriteFoldersQuietly() async {
        guard let result = try? await sourceManager.parser.loadFavoriteFolders(
            sourceKey: sourceKey,
            comicId: comicId
        ) else {
            return
        }
        availableFolders = result.folders
        favoritedFolderIDs = Set(result.favoritedFolderIDs)
        if !result.favoritedFolderIDs.isEmpty {
            isFavorite = true
            favoriteStatusStore?.setFavorited(true, comicId: comicId, sourceKey: sourceKey)
        } else if details?.isFavorite != true {
            favoriteStatusStore?.setFavorited(false, comicId: comicId, sourceKey: sourceKey)
        }
    }
}
