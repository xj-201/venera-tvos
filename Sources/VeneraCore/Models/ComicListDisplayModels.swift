import Foundation

/// Metadata fields that users can choose to display below the fixed comic title on list/grid cards.
public enum ComicListDisplayField: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    case subtitle
    case tags
    case sourceName
    case author
    case updatedAt
    case engagementCount
    case commentsCount
    case chapterCount
    case attributes

    public var id: String { rawValue }

    /// Localized display label for tvOS settings UI.
    public var displayName: String {
        switch self {
        case .subtitle:
            return "副标题"
        case .tags:
            return "标签"
        case .sourceName:
            return "所属漫画源"
        case .author:
            return "作者"
        case .updatedAt:
            return "更新时间"
        case .engagementCount:
            return "点赞 / 收藏数"
        case .commentsCount:
            return "评论数"
        case .chapterCount:
            return "章节数"
        case .attributes:
            return "状态 / 分类属性"
        }
    }

    /// Short description shown in Settings to help users pick card metadata fields.
    public var summaryDescription: String {
        switch self {
        case .subtitle:
            return "漫画源卡片附带的副标题或简介"
        case .tags:
            return "最多展示前几项题材或内容标签"
        case .sourceName:
            return "在聚合搜索和列表中显示来源名称"
        case .author:
            return "作者或画师信息（部分源需拉取详情）"
        case .updatedAt:
            return "最近更新时间（部分源需拉取详情）"
        case .engagementCount:
            return "点赞数或收藏数"
        case .commentsCount:
            return "评论总数（部分源需拉取详情）"
        case .chapterCount:
            return "总章节数（部分源需拉取详情）"
        case .attributes:
            return "连载状态、分类、语言或评分属性"
        }
    }

    /// Whether displaying this field on list cards may require fetching `ComicDetails` when absent on `Comic`.
    public var requiresDetailLookup: Bool {
        switch self {
        case .author, .updatedAt, .commentsCount, .chapterCount, .attributes:
            return true
        case .subtitle, .tags, .sourceName, .engagementCount:
            return false
        }
    }
}

/// Persisted list-grid layout and card-metadata display preferences.
public enum ComicListDisplayPreferences {
    public static let columnsPerRowKey = "venera.tvos.listColumnsPerRow"
    public static let displayFieldsKey = "venera.tvos.listDisplayFields"

    public static let allowedColumnsRange: ClosedRange<Int> = 3...7
    public static let defaultColumnsPerRow: Int = 5
    public static let maxSelectedFields: Int = 3
    public static let defaultDisplayFields: [ComicListDisplayField] = [.subtitle, .tags]

    public static func clampedColumnsPerRow(_ value: Int) -> Int {
        guard value > 0 else { return defaultColumnsPerRow }
        return min(allowedColumnsRange.upperBound, max(allowedColumnsRange.lowerBound, value))
    }

    public static func sanitizedDisplayFields(_ fields: [ComicListDisplayField]) -> [ComicListDisplayField] {
        var result: [ComicListDisplayField] = []
        for field in fields where !result.contains(field) {
            result.append(field)
            if result.count >= maxSelectedFields {
                break
            }
        }
        return result
    }
}

/// Detail-derived card metadata cached by `ComicMetadataEnricher` for optional `ComicListDisplayField` rendering.
public struct ComicCardDetailMetadata: Hashable, Sendable {
    public let author: String?
    public let updatedAt: String?
    public let chapterCount: Int?
    public let commentsCount: Int?
    public let likesCount: Int?
    public let stars: Double?
    public let statusOrCategorySummary: String?
    public let extraTags: [String]

    public init(
        author: String? = nil,
        updatedAt: String? = nil,
        chapterCount: Int? = nil,
        commentsCount: Int? = nil,
        likesCount: Int? = nil,
        stars: Double? = nil,
        statusOrCategorySummary: String? = nil,
        extraTags: [String] = []
    ) {
        self.author = author
        self.updatedAt = updatedAt
        self.chapterCount = chapterCount
        self.commentsCount = commentsCount
        self.likesCount = likesCount
        self.stars = stars
        self.statusOrCategorySummary = statusOrCategorySummary
        self.extraTags = extraTags
    }
}
