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

    /// Globally unique identifier across comic sources (`"\(sourceKey)@\(id)"`).
    public var uniqueID: String { "\(sourceKey)@\(id)" }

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
        stars: Double? = nil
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
