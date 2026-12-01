import Foundation

/// Ordered namespace-to-tags bucket on `ComicDetails`.
public struct ComicTagGroup: Identifiable, Hashable, Codable, Sendable {
    public var id: String { namespace }
    public let namespace: String
    public let tags: [String]

    public init(namespace: String, tags: [String]) {
        self.namespace = namespace
        self.tags = tags
    }
}

/// Full metadata and chapter/comment payload returned by `comic.loadInfo(id)`.
public struct ComicDetails: Identifiable, Hashable, Codable, Sendable {
    public var id: String { uniqueID }
    public var uniqueID: String { "\(sourceKey)@\(comicId)" }

    public let comicId: String
    public let sourceKey: String
    public let title: String
    public let subtitle: String?
    public let cover: String
    public let description: String?
    public let tagGroups: [ComicTagGroup]
    public let chapters: ComicChapters?
    public let thumbnails: [String]?
    public let recommend: [Comic]?
    public let isFavorite: Bool?
    public let subId: String?
    public let isLiked: Bool?
    public let likesCount: Int?
    public let commentCount: Int?
    public let uploader: String?
    public let uploadTime: String?
    public let updateTime: String?
    public let url: String?
    public let stars: Double?
    public let maxPage: Int?
    public let comments: [Comment]?

    public init(
        comicId: String,
        sourceKey: String,
        title: String,
        subtitle: String? = nil,
        cover: String,
        description: String? = nil,
        tagGroups: [ComicTagGroup] = [],
        chapters: ComicChapters? = nil,
        thumbnails: [String]? = nil,
        recommend: [Comic]? = nil,
        isFavorite: Bool? = nil,
        subId: String? = nil,
        isLiked: Bool? = nil,
        likesCount: Int? = nil,
        commentCount: Int? = nil,
        uploader: String? = nil,
        uploadTime: String? = nil,
        updateTime: String? = nil,
        url: String? = nil,
        stars: Double? = nil,
        maxPage: Int? = nil,
        comments: [Comment]? = nil
    ) {
        self.comicId = comicId
        self.sourceKey = sourceKey
        self.title = title
        self.subtitle = subtitle
        self.cover = cover
        self.description = description
        self.tagGroups = tagGroups
        self.chapters = chapters
        self.thumbnails = thumbnails
        self.recommend = recommend
        self.isFavorite = isFavorite
        self.subId = subId
        self.isLiked = isLiked
        self.likesCount = likesCount
        self.commentCount = commentCount
        self.uploader = uploader
        self.uploadTime = uploadTime
        self.updateTime = updateTime
        self.url = url
        self.stars = stars
        self.maxPage = maxPage
        self.comments = comments
    }

    public var tagsMap: [String: [String]] {
        Dictionary(tagGroups.map { ($0.namespace, $0.tags) }, uniquingKeysWith: { existing, incoming in
            existing + incoming
        })
    }

    public var plainTags: [String] {
        tagGroups.flatMap { group in
            group.tags.map { "\(group.namespace):\($0)" }
        }
    }

    public var hasChapters: Bool {
        !(chapters?.isEmpty ?? true)
    }

    /// Finds the primary author/artist value from localized tag namespaces.
    public func findAuthor() -> String? {
        let authorNamespaces: Set<String> = [
            "author", "authors", "artist", "artists", "作者", "画师", "畫師"
        ]
        for group in tagGroups where authorNamespaces.contains(group.namespace.lowercased()) {
            if let first = group.tags.first, !first.isEmpty {
                return first
            }
        }
        return nil
    }

    /// Resolves a normalized `YYYY-MM-DD` update date from `updateTime` or tag metadata.
    public func findUpdateTime() -> String? {
        if let updateTime, let parsed = Self.validateUpdateTime(updateTime) {
            return parsed
        }
        let acceptedNamespaces: Set<String> = [
            "更新", "最後更新", "最后更新", "update", "last update"
        ]
        for group in tagGroups where acceptedNamespaces.contains(group.namespace.lowercased()) {
            if let first = group.tags.first, let parsed = Self.validateUpdateTime(first) {
                return parsed
            }
        }
        return nil
    }

    /// Converts these details into a summary `Comic` for history or card presentation.
    public func toComic() -> Comic {
        Comic(
            id: comicId,
            sourceKey: sourceKey,
            title: title,
            cover: cover,
            subtitle: subtitle,
            tags: plainTags,
            description: description ?? "",
            maxPage: maxPage,
            stars: stars
        )
    }

    private static func validateUpdateTime(_ raw: String) -> String? {
        let datePart = raw.split(separator: " ").first.map(String.init) ?? raw
        let segments = datePart.split(separator: "-")
        guard segments.count == 3,
              let year = Int(segments[0]),
              let month = Int(segments[1]),
              let day = Int(segments[2]),
              (2000...3000).contains(year),
              (1...12).contains(month),
              (1...31).contains(day) else {
            return nil
        }
        return "\(year)-\(month)-\(day)"
    }
}
