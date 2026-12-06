import Foundation

/// Metadata fields that users can choose to display below the fixed comic title on list/grid cards.
public enum ComicListDisplayField: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    case subtitle
    case descriptionOrLatest
    case tags
    case sourceName
    case author
    case updatedAt
    case engagementCount
    case commentsCount
    case chapterCount
    case pageCount
    case language
    case status
    case regionAndYear
    case uploaderOrGroup
    case attributes

    public var id: String { rawValue }

    /// Localized display label for tvOS settings UI.
    public var displayName: String {
        switch self {
        case .subtitle:
            return "副标题"
        case .descriptionOrLatest:
            return "最新话 / 简介"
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
        case .pageCount:
            return "页数"
        case .language:
            return "语言"
        case .status:
            return "连载状态"
        case .regionAndYear:
            return "地区 / 年代 / 受众"
        case .uploaderOrGroup:
            return "上传者 / 汉化组"
        case .attributes:
            return "状态 / 分类属性"
        }
    }

    /// Short description shown in Settings to help users pick card metadata fields.
    public var summaryDescription: String {
        switch self {
        case .subtitle:
            return "漫画源卡片附带的副标题（通常为作者或别名）"
        case .descriptionOrLatest:
            return "卡片返回的最新章节、更新摘要或简介（免额外请求）"
        case .tags:
            return "最多展示前几项题材或内容标签"
        case .sourceName:
            return "在聚合搜索和列表中显示来源名称"
        case .author:
            return "作者或画师信息（部分源需拉取详情）"
        case .updatedAt:
            return "最近更新时间（Komiic等直出，其余需拉取详情）"
        case .engagementCount:
            return "点赞数或收藏数"
        case .commentsCount:
            return "评论总数（部分源需拉取详情）"
        case .chapterCount:
            return "总章节数（部分源需拉取详情）"
        case .pageCount:
            return "总页数（Picacg/nhentai/EH等列表直出）"
        case .language:
            return "作品语言标签（多语言及外文源适用）"
        case .status:
            return "连载或完结状态（部分源需拉取详情）"
        case .regionAndYear:
            return "地区、年代与受众信息（漫画柜/MYCOMIC等，需详情）"
        case .uploaderOrGroup:
            return "上传者、汉化组或社团信息（部分源需拉取详情）"
        case .attributes:
            return "连载状态、分类、语言与评分综合属性"
        }
    }

    /// Whether displaying this field on list cards may require fetching `ComicDetails` when absent on `Comic`.
    public var requiresDetailLookup: Bool {
        switch self {
        case .author, .updatedAt, .commentsCount, .chapterCount, .status, .regionAndYear, .uploaderOrGroup, .attributes:
            return true
        case .subtitle, .descriptionOrLatest, .tags, .sourceName, .engagementCount, .pageCount, .language:
            return false
        }
    }

    /// Whether this field uses data directly returned by list endpoints with zero extra detail requests.
    public var isZeroCostListField: Bool {
        !requiresDetailLookup
    }

    /// Whether enabling this field on list cards may issue per-card detail requests that trigger anti-bot rate limits.
    public var mayTriggerRateLimit: Bool {
        requiresDetailLookup
    }

    /// Short request-cost badge text for Settings UI.
    public var costBadgeText: String {
        requiresDetailLookup ? "需额外加载详情" : "列表直出"
    }

    /// Short rate-limit warning badge text for Settings UI when extra detail requests are required.
    public var riskBadgeText: String? {
        mayTriggerRateLimit ? "可能触发风控" : nil
    }

    /// Detailed explanation of request overhead and rate-limit considerations for Settings UI.
    public var detailLoadRiskDescription: String {
        if requiresDetailLookup {
            return "列表接口通常不返回该字段，开启后会逐卡请求详情接口；高风控源（如拷贝/热辣漫画）已自动跳过后台补全，其他源仍可能触发限流或验证码。"
        }
        return "直接复用列表页返回的数据，零额外详情请求，不会增加风控风险。"
    }
}

/// Persisted list-grid layout and card-metadata display preferences.
public enum ComicListDisplayPreferences {
    public static let columnsPerRowKey = "venera.tvos.listColumnsPerRow"
    public static let displayFieldsKey = "venera.tvos.listDisplayFields"
    public static let perSourceDisplayFieldsKey = "venera.tvos.perSourceListDisplayFields"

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

    public static func sanitizedPerSourceDisplayFields(
        _ map: [String: [ComicListDisplayField]]
    ) -> [String: [ComicListDisplayField]] {
        var sanitized: [String: [ComicListDisplayField]] = [:]
        for (rawKey, fields) in map {
            let trimmedKey = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedKey.isEmpty else { continue }
            sanitized[trimmedKey] = sanitizedDisplayFields(fields)
        }
        return sanitized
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
    public let statusSummary: String?
    public let regionAndYearSummary: String?
    public let uploaderOrGroup: String?
    public let pageCount: Int?
    public let language: String?
    public let extraTags: [String]

    public init(
        author: String? = nil,
        updatedAt: String? = nil,
        chapterCount: Int? = nil,
        commentsCount: Int? = nil,
        likesCount: Int? = nil,
        stars: Double? = nil,
        statusOrCategorySummary: String? = nil,
        statusSummary: String? = nil,
        regionAndYearSummary: String? = nil,
        uploaderOrGroup: String? = nil,
        pageCount: Int? = nil,
        language: String? = nil,
        extraTags: [String] = []
    ) {
        self.author = author
        self.updatedAt = updatedAt
        self.chapterCount = chapterCount
        self.commentsCount = commentsCount
        self.likesCount = likesCount
        self.stars = stars
        self.statusOrCategorySummary = statusOrCategorySummary
        self.statusSummary = statusSummary
        self.regionAndYearSummary = regionAndYearSummary
        self.uploaderOrGroup = uploaderOrGroup
        self.pageCount = pageCount
        self.language = language
        self.extraTags = extraTags
    }
}
