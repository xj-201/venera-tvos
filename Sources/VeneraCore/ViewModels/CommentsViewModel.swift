import Foundation
import Observation

/// ViewModel managing paginated source comments, nested reply threads,
/// comment submission, likes, and upvotes/downvotes.
@MainActor
@Observable
public final class CommentsViewModel {
    private let sourceManager: ComicSourceManager

    public let sourceKey: String
    public let comicId: String
    public let subId: String?
    public let episodeId: String?
    public let replyToComment: Comment?
    public let source: ComicSourceDescriptor?

    // MARK: - State

    public var comments: [Comment] = []
    public var currentPage: Int = 1
    public var maxPage: Int?
    public var isLoading: Bool = false
    public var isLoadingMore: Bool = false
    public var isSending: Bool = false
    public var draftComment: String = ""
    public var errorMessage: String?
    public var actionErrorMessage: String?

    /// Incremented by `loadInitial`, resets and post-send refreshes so an in-flight page load
    /// from an older generation can never mutate results or pagination after `await`.
    private var loadGeneration: Int = 0

    public var hasMorePages: Bool {
        if let maxPage {
            return currentPage < maxPage
        }
        return !comments.isEmpty
    }

    public var commentContext: CommentContext {
        episodeId.map { .chapter(episodeId: $0) } ?? .comic
    }

    public var canSendComment: Bool {
        source?.supportsSendingComment(in: commentContext) ?? false
    }

    public var canLikeComment: Bool {
        source?.supportsLikeComment == true
    }

    public var canVoteComment: Bool {
        source?.supportsVoteComment == true
    }

    // MARK: - Initialization

    public init(
        sourceKey: String,
        comicId: String,
        subId: String? = nil,
        episodeId: String? = nil,
        replyToComment: Comment? = nil,
        source: ComicSourceDescriptor? = nil,
        sourceManager: ComicSourceManager
    ) {
        self.sourceKey = sourceKey
        self.comicId = comicId
        self.subId = subId
        self.episodeId = episodeId
        self.replyToComment = replyToComment
        self.source = source
        self.sourceManager = sourceManager
    }

    // MARK: - Loading & Pagination

    public func loadInitial() async {
        guard !isLoading else { return }
        bumpLoadGeneration()
        let generation = loadGeneration
        isLoading = true
        errorMessage = nil
        actionErrorMessage = nil
        currentPage = 1
        maxPage = nil
        defer {
            if loadGeneration == generation {
                isLoading = false
            }
        }

        do {
            let result = try await fetchCommentsPage(1)
            guard loadGeneration == generation else { return }
            comments = Self.deduplicateComments(result.comments)
            maxPage = result.maxPage
            if maxPage == nil && result.comments.isEmpty {
                maxPage = 1
            }
        } catch {
            guard loadGeneration == generation else { return }
            errorMessage = error.localizedDescription
        }
    }

    public func loadMore() async {
        guard !isLoading, !isLoadingMore, hasMorePages else { return }
        let generation = loadGeneration
        let basePageNumber = currentPage
        let nextPage = basePageNumber + 1
        isLoadingMore = true
        actionErrorMessage = nil
        defer {
            if loadGeneration == generation {
                isLoadingMore = false
            }
        }

        do {
            let result = try await fetchCommentsPage(nextPage)
            guard loadGeneration == generation, currentPage == basePageNumber else { return }
            comments = Self.deduplicateComments(result.comments, existing: comments)
            currentPage = nextPage
            if let fetchedMax = result.maxPage {
                maxPage = fetchedMax
            } else if result.comments.isEmpty {
                maxPage = currentPage
            }
        } catch {
            guard loadGeneration == generation, currentPage == basePageNumber else { return }
            actionErrorMessage = error.localizedDescription
        }
    }

    // MARK: - Interactions

    @discardableResult
    public func sendComment() async -> Bool {
        guard canSendComment else { return false }
        let trimmed = draftComment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        isSending = true
        actionErrorMessage = nil
        defer { isSending = false }

        do {
            if let episodeId {
                try await sourceManager.parser.sendChapterComment(
                    sourceKey: sourceKey,
                    comicId: comicId,
                    episodeId: episodeId,
                    content: trimmed,
                    replyTo: replyToComment?.commentID
                )
            } else {
                try await sourceManager.parser.sendComment(
                    sourceKey: sourceKey,
                    comicId: comicId,
                    subId: subId,
                    content: trimmed,
                    replyTo: replyToComment?.commentID
                )
            }
            draftComment = ""
            await refreshAfterSending()
            return true
        } catch {
            actionErrorMessage = error.localizedDescription
            return false
        }
    }

    public func toggleLike(comment: Comment) async {
        guard canLikeComment, let commentID = comment.commentID,
              let index = comments.firstIndex(where: { $0.id == comment.id }) else {
            return
        }

        let currentLiked = comments[index].isLiked ?? false
        let targetLiked = !currentLiked
        actionErrorMessage = nil

        do {
            _ = try await sourceManager.parser.likeComment(
                sourceKey: sourceKey,
                comicId: comicId,
                subId: subId,
                commentId: commentID,
                isLiking: targetLiked
            )
            comments[index].isLiked = targetLiked
            let baseScore = comments[index].score ?? 0
            comments[index].score = baseScore + (targetLiked ? 1 : -1)
        } catch {
            actionErrorMessage = error.localizedDescription
        }
    }

    public func vote(comment: Comment, isUp: Bool) async {
        guard canVoteComment, let commentID = comment.commentID,
              let index = comments.firstIndex(where: { $0.id == comment.id }) else {
            return
        }

        let currentStatus = comments[index].voteStatus ?? .none
        let isCancel = (isUp && currentStatus == .upvote) || (!isUp && currentStatus == .downvote)
        actionErrorMessage = nil

        do {
            let newScore = try await sourceManager.parser.voteComment(
                sourceKey: sourceKey,
                comicId: comicId,
                subId: subId,
                commentId: commentID,
                isUp: isUp,
                isCancel: isCancel
            )
            comments[index].voteStatus = isCancel ? .none : (isUp ? .upvote : .downvote)
            if let newScore {
                comments[index].score = newScore
            }
        } catch {
            actionErrorMessage = error.localizedDescription
        }
    }

    // MARK: - Private Helpers

    /// Invalidates every in-flight comments load and clears their loading flags.
    private func bumpLoadGeneration() {
        loadGeneration &+= 1
        isLoading = false
        isLoadingMore = false
    }

    /// Re-fetches the first page after a successful send and merges it with the already loaded
    /// pages. Bumping the generation first invalidates any in-flight page load, so a stale page
    /// cannot append itself onto the refreshed head or advance the pagination metadata.
    private func refreshAfterSending() async {
        bumpLoadGeneration()
        let generation = loadGeneration
        isLoading = true
        defer {
            if loadGeneration == generation {
                isLoading = false
            }
        }
        do {
            let result = try await fetchCommentsPage(1)
            guard loadGeneration == generation else { return }
            let existing = comments
            comments = Self.deduplicateComments(result.comments, existing: existing)
            if let fetchedMax = result.maxPage {
                maxPage = max(fetchedMax, maxPage ?? 1)
            }
        } catch {
            guard loadGeneration == generation else { return }
            actionErrorMessage = error.localizedDescription
        }
    }

    private func fetchCommentsPage(_ page: Int) async throws -> CommentPageResult {
        if let episodeId {
            return try await sourceManager.parser.loadChapterComments(
                sourceKey: sourceKey,
                comicId: comicId,
                episodeId: episodeId,
                page: page,
                replyTo: replyToComment?.commentID
            )
        }
        return try await sourceManager.parser.loadComments(
            sourceKey: sourceKey,
            comicId: comicId,
            subId: subId,
            page: page,
            replyTo: replyToComment?.commentID
        )
    }

    private static func deduplicateComments(_ incoming: [Comment], existing: [Comment] = []) -> [Comment] {
        var seenIDs = Set(existing.map(\.id))
        var result = existing
        for comment in incoming where seenIDs.insert(comment.id).inserted {
            result.append(comment)
        }
        return result
    }
}
