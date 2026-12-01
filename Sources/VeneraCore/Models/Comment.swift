import Foundation

/// Vote direction matching Venera JS `Comment.voteStatus`.
public enum CommentVoteStatus: Int, Hashable, Codable, Sendable {
    case none = 0
    case upvote = 1
    case downvote = -1
}

/// Comment item returned by `comic.loadComments` or `comic.loadChapterComments`.
public struct Comment: Identifiable, Hashable, Codable, Sendable {
    /// Non-optional UI identity (uses `commentID` when available, otherwise a stable generated ID).
    public let id: String
    /// Raw server comment ID from JS. `nil` disables replies per Venera's contract.
    public let commentID: String?
    public let userName: String
    public let avatar: String?
    public let content: String
    public let time: String?
    public let replyCount: Int?
    public var score: Int?
    public var isLiked: Bool?
    public var voteStatus: CommentVoteStatus?

    /// Reply button is active only when both `commentID` and `replyCount` are present.
    public var canReply: Bool {
        commentID != nil && replyCount != nil
    }

    public init(
        commentID: String? = nil,
        userName: String,
        avatar: String? = nil,
        content: String,
        time: String? = nil,
        replyCount: Int? = nil,
        score: Int? = nil,
        isLiked: Bool? = nil,
        voteStatus: CommentVoteStatus? = nil,
        stableID: String? = nil
    ) {
        self.commentID = commentID
        self.id = stableID ?? commentID ?? UUID().uuidString
        self.userName = userName
        self.avatar = avatar
        self.content = content
        self.time = time
        self.replyCount = replyCount
        self.score = score
        self.isLiked = isLiked
        self.voteStatus = voteStatus
    }

    /// Formats Unix seconds/milliseconds timestamps or raw date strings consistently with Venera.
    public static func formatTimestamp(_ timestamp: Double) -> String {
        let seconds = timestamp < 10_000_000_000 ? timestamp : timestamp / 1000.0
        let date = Date(timeIntervalSince1970: seconds)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: date)
    }
}

/// Paginated response from `loadComments` / `loadChapterComments`.
public struct CommentPageResult: Hashable, Codable, Sendable {
    public let comments: [Comment]
    public let maxPage: Int?

    public init(comments: [Comment], maxPage: Int? = nil) {
        self.comments = comments
        self.maxPage = maxPage
    }
}
