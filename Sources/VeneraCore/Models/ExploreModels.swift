import Foundation

/// Navigation target action produced by `viewMore`, category items, and `comic.onClickTag`.
public enum PageJumpAction: String, Hashable, Codable, Sendable {
    case search
    case category
    case unknown
}

/// Cross-page navigation target resolved from Venera source objects or legacy string syntax.
public struct PageJumpTarget: Hashable, Codable, Sendable {
    public let sourceKey: String
    public let action: PageJumpAction
    public let keyword: String?
    public let category: String?
    public let param: String?
    public let options: [String]

    public init(
        sourceKey: String,
        action: PageJumpAction,
        keyword: String? = nil,
        category: String? = nil,
        param: String? = nil,
        options: [String] = []
    ) {
        self.sourceKey = sourceKey
        self.action = action
        self.keyword = keyword
        self.category = category
        self.param = param
        self.options = options
    }

    /// Parses legacy string targets such as `"search:keyword"`, `"category:name"`, or `"category:name@param"`.
    public static func parse(sourceKey: String, legacyString value: String) -> PageJumpTarget {
        let segments = value.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        let page = segments.first.map(String.init) ?? ""
        let payload = segments.count > 1 ? String(segments[1]) : ""

        switch page {
        case "search":
            return PageJumpTarget(
                sourceKey: sourceKey,
                action: .search,
                keyword: payload
            )
        case "category":
            if let atIndex = payload.firstIndex(of: "@") {
                let categoryName = String(payload[..<atIndex])
                let paramValue = String(payload[payload.index(after: atIndex)...])
                return PageJumpTarget(
                    sourceKey: sourceKey,
                    action: .category,
                    category: categoryName,
                    param: paramValue
                )
            }
            return PageJumpTarget(
                sourceKey: sourceKey,
                action: .category,
                category: payload
            )
        default:
            return PageJumpTarget(sourceKey: sourceKey, action: .unknown)
        }
    }
}

/// Explore page layout type defined by a Venera `.js` comic source.
public enum ExplorePageType: String, Hashable, Codable, Sendable {
    case multiPageComicList
    case singlePageWithMultiPart
    case mixed
    case override
}

/// Static descriptor for an entry in `ComicSource.explore`.
public struct ExplorePageDescriptor: Identifiable, Hashable, Codable, Sendable {
    public var id: String { "\(sourceKey):\(index):\(title)" }

    public let sourceKey: String
    public let index: Int
    public let title: String
    public let type: ExplorePageType
    public let usesNextToken: Bool

    public init(
        sourceKey: String,
        index: Int,
        title: String,
        type: ExplorePageType,
        usesNextToken: Bool = false
    ) {
        self.sourceKey = sourceKey
        self.index = index
        self.title = title
        self.type = type
        self.usesNextToken = usesNextToken
    }
}

/// Section shelf inside a `singlePageWithMultiPart` (`multiPartPage`) or `mixed` explore page.
public struct ExplorePart: Identifiable, Hashable, Codable, Sendable {
    public var id: String { "\(title)-\(viewMore?.category ?? viewMore?.keyword ?? "")" }

    public let title: String
    public let comics: [Comic]
    public let viewMore: PageJumpTarget?

    public init(title: String, comics: [Comic], viewMore: PageJumpTarget? = nil) {
        self.title = title
        self.comics = comics
        self.viewMore = viewMore
    }
}

/// Item within a `mixed` explore page response (`data: [Comic[] | ExplorePart]`).
public enum ExploreMixedItem: Hashable, Codable, Sendable {
    case comics([Comic])
    case part(ExplorePart)
}

/// Normalized loaded content for any `ExplorePageType`.
public enum ExplorePageContent: Hashable, Sendable {
    case comicList(ComicPageResult)
    case multiPart([ExplorePart])
    case mixed(items: [ExploreMixedItem], maxPage: Int?)
}
