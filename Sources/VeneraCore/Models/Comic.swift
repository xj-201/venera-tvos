import Foundation

/// Lightweight comic summary returned by search, explore, category, and source favorites APIs.
public struct Comic: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let sourceKey: String
    public let title: String
    public let cover: String
    public let subtitle: String?
    public let tags: [String]
    public let description: String
    public let maxPage: Int?
    public let language: String?
    public let favoriteId: String?
    /// Star rating in the range `0.0...5.0`.
    public let stars: Double?
    /// Optional number of likes exposed by some comic sources.
    public let likesCount: Int?
    /// Optional number of favorites/bookmarks exposed by some comic sources.
    public let favoriteCount: Int?
    /// Optional update date or string directly provided by list endpoints.
    public let updateTime: String?
    /// Optional serialization status directly provided by list endpoints.
    public let status: String?
    /// Optional author directly provided by list endpoints (`author` property).
    public let author: String?

    /// Globally unique identifier across comic sources (`"\(sourceKey)@\(id)"`).
    public var uniqueID: String { "\(sourceKey)@\(id)" }

    /// Preferred engagement metric for list cards:
    /// prefers `likesCount` when both are available, falls back to `favoriteCount`, or `nil` if neither exists.
    public var preferredEngagementMetric: (count: Int, isLikes: Bool)? {
        if let likesCount {
            return (likesCount, true)
        }
        if let favoriteCount {
            return (favoriteCount, false)
        }
        return nil
    }

    public static func formatCompactCount(_ count: Int) -> String {
        if count >= 10_000 {
            let wan = Double(count) / 10_000.0
            return String(format: wan >= 100 ? "%.0f万" : "%.1f万", wan)
        }
        return "\(count)"
    }

    public init(
        id: String,
        sourceKey: String,
        title: String,
        cover: String,
        subtitle: String? = nil,
        tags: [String] = [],
        description: String = "",
        maxPage: Int? = nil,
        language: String? = nil,
        favoriteId: String? = nil,
        stars: Double? = nil,
        likesCount: Int? = nil,
        favoriteCount: Int? = nil,
        updateTime: String? = nil,
        status: String? = nil,
        author: String? = nil
    ) {
        self.id = id
        self.sourceKey = sourceKey
        self.title = title
        self.cover = cover
        self.subtitle = subtitle
        self.tags = tags
        self.description = description
        self.maxPage = maxPage
        self.language = language
        self.favoriteId = favoriteId
        self.stars = stars
        self.likesCount = likesCount
        self.favoriteCount = favoriteCount
        self.updateTime = updateTime
        self.status = status
        self.author = author
    }

    public static func == (lhs: Comic, rhs: Comic) -> Bool {
        lhs.id == rhs.id && lhs.sourceKey == rhs.sourceKey
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(sourceKey)
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case sourceKey
        case title
        case cover
        case subtitle
        case subTitle
        case tags
        case description
        case maxPage
        case language
        case favoriteId
        case stars
        case likesCount
        case favoriteCount
        case updateTime
        case status
        case author
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.sourceKey = try container.decode(String.self, forKey: .sourceKey)
        self.title = try container.decode(String.self, forKey: .title)
        self.cover = try container.decode(String.self, forKey: .cover)
        let sub = try container.decodeIfPresent(String.self, forKey: .subtitle)
            ?? container.decodeIfPresent(String.self, forKey: .subTitle)
        self.subtitle = (sub?.isEmpty ?? true) ? nil : sub
        self.tags = try container.decodeIfPresent([String].self, forKey: .tags) ?? []
        self.description = try container.decodeIfPresent(String.self, forKey: .description) ?? ""
        self.maxPage = try container.decodeIfPresent(Int.self, forKey: .maxPage)
        self.language = try container.decodeIfPresent(String.self, forKey: .language)
        self.favoriteId = try container.decodeIfPresent(String.self, forKey: .favoriteId)
        self.stars = try container.decodeIfPresent(Double.self, forKey: .stars)
        self.likesCount = try container.decodeIfPresent(Int.self, forKey: .likesCount)
        self.favoriteCount = try container.decodeIfPresent(Int.self, forKey: .favoriteCount)
        self.updateTime = try container.decodeIfPresent(String.self, forKey: .updateTime)
        self.status = try container.decodeIfPresent(String.self, forKey: .status)
        self.author = try container.decodeIfPresent(String.self, forKey: .author)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(sourceKey, forKey: .sourceKey)
        try container.encode(title, forKey: .title)
        try container.encode(cover, forKey: .cover)
        try container.encodeIfPresent(subtitle, forKey: .subtitle)
        try container.encode(tags, forKey: .tags)
        try container.encode(description, forKey: .description)
        try container.encodeIfPresent(maxPage, forKey: .maxPage)
        try container.encodeIfPresent(language, forKey: .language)
        try container.encodeIfPresent(favoriteId, forKey: .favoriteId)
        try container.encodeIfPresent(stars, forKey: .stars)
        try container.encodeIfPresent(likesCount, forKey: .likesCount)
        try container.encodeIfPresent(favoriteCount, forKey: .favoriteCount)
        try container.encodeIfPresent(updateTime, forKey: .updateTime)
        try container.encodeIfPresent(status, forKey: .status)
        try container.encodeIfPresent(author, forKey: .author)
    }
}

/// Composite identifier referencing a comic within a specific source.
public struct ComicID: Hashable, Codable, Sendable, CustomStringConvertible {
    public let sourceKey: String
    public let id: String

    public var description: String { "\(sourceKey)@\(id)" }

    public init(sourceKey: String, id: String) {
        self.sourceKey = sourceKey
        self.id = id
    }
}

/// Standardized paginated list result supporting both numeric `maxPage` and cursor `nextToken` sources.
public struct ComicPageResult: Hashable, Codable, Sendable {
    public let comics: [Comic]
    public let maxPage: Int?
    public let nextToken: String?
    public let currentPage: Int?

    public init(
        comics: [Comic],
        maxPage: Int? = nil,
        nextToken: String? = nil,
        currentPage: Int? = nil
    ) {
        self.comics = comics
        self.maxPage = maxPage
        self.nextToken = nextToken
        self.currentPage = currentPage
    }

    public var hasNextPage: Bool {
        if let nextToken, !nextToken.isEmpty {
            return true
        }
        if let maxPage, let currentPage {
            return currentPage < maxPage
        }
        return false
    }
}
