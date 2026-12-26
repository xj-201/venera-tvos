import Foundation

/// Which comment surface is being queried for a source's send capability.
public enum CommentContext: Hashable, Sendable {
    case comic
    case chapter(episodeId: String)
}

/// Selectable item inside a `select` type source setting.
public struct SourceSettingSelectOption: Identifiable, Hashable, Codable, Sendable {
    public var id: String { value }

    public let value: String
    public let text: String

    public init(value: String, text: String? = nil) {
        self.value = value
        self.text = text ?? value
    }
}

/// Supported per-source setting control types from `ComicSource.settings`.
public enum SourceSettingType: String, Hashable, Codable, Sendable {
    case select
    case `switch`
    case input
    case callback
}

/// Strongly typed persisted setting value stored under `${key}.data["settings"]`.
public enum SourceSettingValue: Hashable, Codable, Sendable {
    case string(String)
    case bool(Bool)
    case number(Double)
    case null

    public var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    public var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    public var numberValue: Double? {
        if case .number(let value) = self { return value }
        return nil
    }
}

/// Metadata describing one setting row declared on a `.js` comic source.
public struct SourceSettingItem: Identifiable, Hashable, Codable, Sendable {
    public var id: String { key }

    public let key: String
    public let title: String
    public let type: SourceSettingType
    public let options: [SourceSettingSelectOption]
    public let defaultValue: SourceSettingValue?
    public let validatorRegex: String?
    public let buttonText: String?

    public init(
        key: String,
        title: String,
        type: SourceSettingType,
        options: [SourceSettingSelectOption] = [],
        defaultValue: SourceSettingValue? = nil,
        validatorRegex: String? = nil,
        buttonText: String? = nil
    ) {
        self.key = key
        self.title = title
        self.type = type
        self.options = options
        self.defaultValue = defaultValue
        self.validatorRegex = validatorRegex
        self.buttonText = buttonText
    }
}

/// Domains matched by `comic.link` for URL-to-comicID resolution.
public struct SourceLinkHandlerDescriptor: Hashable, Codable, Sendable {
    public let domains: [String]

    public init(domains: [String]) {
        self.domains = domains
    }
}

/// Parsed descriptor for an installed Venera `.js` comic source plugin.
///
/// Note: Offline archive downloading (`comic.archive`) is intentionally omitted in the tvOS online reader.
public struct ComicSourceDescriptor: Identifiable, Hashable, Codable, Sendable {
    public var id: String { key }

    public let key: String
    public let name: String
    public let version: String
    public let minAppVersion: String?
    public let url: String
    public let filePath: String
    public var isEnabled: Bool

    public let account: AccountConfigDescriptor?
    public let favorites: FavoriteConfig?
    public let explorePages: [ExplorePageDescriptor]
    public let category: CategoryPageData?
    public let hasCategoryComics: Bool
    public let categoryOptions: [CategoryOptionGroup]
    public let hasDynamicCategoryOptions: Bool
    public let ranking: RankingDescriptor?
    public let search: SearchSourceDescriptor?
    public let settings: [SourceSettingItem]
    public let translations: [String: [String: String]]
    public let idMatcherPattern: String?
    public let linkHandler: SourceLinkHandlerDescriptor?

    public let supportsComments: Bool
    public let supportsSendComment: Bool
    public let supportsChapterComments: Bool
    public let supportsSendChapterComment: Bool
    public let supportsLikeComic: Bool
    public let supportsLikeComment: Bool
    public let supportsVoteComment: Bool
    public let supportsStarRating: Bool
    public let supportsThumbnailsLoader: Bool
    public let enableTagsSuggestions: Bool
    public let enableTagsTranslate: Bool

    public init(
        key: String,
        name: String,
        version: String,
        minAppVersion: String? = nil,
        url: String = "",
        filePath: String = "",
        isEnabled: Bool = true,
        account: AccountConfigDescriptor? = nil,
        favorites: FavoriteConfig? = nil,
        explorePages: [ExplorePageDescriptor] = [],
        category: CategoryPageData? = nil,
        hasCategoryComics: Bool = false,
        categoryOptions: [CategoryOptionGroup] = [],
        hasDynamicCategoryOptions: Bool = false,
        ranking: RankingDescriptor? = nil,
        search: SearchSourceDescriptor? = nil,
        settings: [SourceSettingItem] = [],
        translations: [String: [String: String]] = [:],
        idMatcherPattern: String? = nil,
        linkHandler: SourceLinkHandlerDescriptor? = nil,
        supportsComments: Bool = false,
        supportsSendComment: Bool = false,
        supportsChapterComments: Bool = false,
        supportsSendChapterComment: Bool = false,
        supportsLikeComic: Bool = false,
        supportsLikeComment: Bool = false,
        supportsVoteComment: Bool = false,
        supportsStarRating: Bool = false,
        supportsThumbnailsLoader: Bool = false,
        enableTagsSuggestions: Bool = false,
        enableTagsTranslate: Bool = false
    ) {
        self.key = key
        self.name = name
        self.version = version
        self.minAppVersion = minAppVersion
        self.url = url
        self.filePath = filePath
        self.isEnabled = isEnabled
        self.account = account
        self.favorites = favorites
        self.explorePages = explorePages
        self.category = category
        self.hasCategoryComics = hasCategoryComics
        self.categoryOptions = categoryOptions
        self.hasDynamicCategoryOptions = hasDynamicCategoryOptions
        self.ranking = ranking
        self.search = search
        self.settings = settings
        self.translations = translations
        self.idMatcherPattern = idMatcherPattern
        self.linkHandler = linkHandler
        self.supportsComments = supportsComments
        self.supportsSendComment = supportsSendComment
        self.supportsChapterComments = supportsChapterComments
        self.supportsSendChapterComment = supportsSendChapterComment
        self.supportsLikeComic = supportsLikeComic
        self.supportsLikeComment = supportsLikeComment
        self.supportsVoteComment = supportsVoteComment
        self.supportsStarRating = supportsStarRating
        self.supportsThumbnailsLoader = supportsThumbnailsLoader
        self.enableTagsSuggestions = enableTagsSuggestions
        self.enableTagsTranslate = enableTagsTranslate
    }

    public var supportsFavorites: Bool { favorites != nil }
    public var supportsExplore: Bool { !explorePages.isEmpty }
    public var supportsCategory: Bool { category != nil }
    public var supportsSearch: Bool { search != nil }

    /// Whether this source can submit a comment in the given context (chapter comments vs. comic comments).
    public func supportsSendingComment(in context: CommentContext) -> Bool {
        switch context {
        case .comic:
            return supportsSendComment
        case .chapter:
            return supportsSendChapterComment
        }
    }

    /// Translates a source setting or UI key using `ComicSource.translation` for the preferred locale.
    public func localizedString(_ key: String, localeIdentifier: String) -> String {
        if let exact = translations[localeIdentifier]?[key] {
            return exact
        }
        let normalized = localeIdentifier.replacingOccurrences(of: "-", with: "_")
        if let matched = translations[normalized]?[key] {
            return matched
        }
        return key
    }
}
