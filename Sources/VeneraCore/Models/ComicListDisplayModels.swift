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

    /// Fields selectable by users in Settings UI (`sourceName` is intentionally excluded).
    public static var selectableCases: [ComicListDisplayField] {
        allCases.filter { $0 != .sourceName }
    }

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

    /// Short concise definition of what the field represents (without source examples or request-type hints).
    public var summaryDescription: String {
        switch self {
        case .subtitle:
            return "卡片附带的副标题信息"
        case .descriptionOrLatest:
            return "最新章节、更新摘要或简介"
        case .tags:
            return "作品分类或题材标签"
        case .sourceName:
            return "所属漫画源名称"
        case .author:
            return "作者或画师名称"
        case .updatedAt:
            return "最近更新时间"
        case .engagementCount:
            return "点赞数或收藏数"
        case .commentsCount:
            return "评论总数"
        case .chapterCount:
            return "总章节数"
        case .pageCount:
            return "总页数"
        case .language:
            return "作品语言"
        case .status:
            return "连载或完结状态"
        case .regionAndYear:
            return "作品地区、年代或受众"
        case .uploaderOrGroup:
            return "上传者、汉化组或社团"
        case .attributes:
            return "状态、分类、语言与评分综合属性"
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

    /// Whether displaying this field for a specific `sourceKey` requires an extra `loadInfo` request beyond list endpoints.
    public func requiresDetailLookup(for sourceKey: String?) -> Bool {
        ComicListDisplayPreferences.requiresDetailLookup(for: self, sourceKey: sourceKey)
    }

    /// Whether displaying this field for a specific `sourceKey` uses only list-endpoint data with zero extra requests.
    public func isZeroCostListField(for sourceKey: String?) -> Bool {
        !requiresDetailLookup(for: sourceKey)
    }

    /// Whether displaying this field for a specific `sourceKey` may trigger anti-bot rate limits via per-card detail requests.
    public func mayTriggerRateLimit(for sourceKey: String?) -> Bool {
        ComicListDisplayPreferences.mayTriggerRateLimit(for: self, sourceKey: sourceKey)
    }

    /// Request-cost badge text evaluated specifically for `sourceKey` (or global default when `nil`).
    public func costBadgeText(for sourceKey: String?) -> String {
        requiresDetailLookup(for: sourceKey) ? "需额外加载详情" : "列表直出"
    }

    /// Rate-limit warning badge text evaluated specifically for `sourceKey` (or global default when `nil`).
    public func riskBadgeText(for sourceKey: String?) -> String? {
        mayTriggerRateLimit(for: sourceKey) ? "可能触发风控" : nil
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
    public static let showHelperCaptionsKey = "venera.tvos.showHelperCaptions"

    /// Supported grid columns per row. Three columns is not offered because its
    /// card height overflows the tvOS viewport; positive values below 4 (including
    /// previously persisted `3` values) are clamped up to `lowerBound`, while
    /// non-positive values fall back to `defaultColumnsPerRow`.
    public static let allowedColumnsRange: ClosedRange<Int> = 4...7
    public static let defaultColumnsPerRow: Int = 5
    public static let maxSelectedFields: Int = 3
    public static let defaultDisplayFields: [ComicListDisplayField] = [.subtitle, .tags]

    public static func clampedColumnsPerRow(_ value: Int) -> Int {
        guard value > 0 else { return defaultColumnsPerRow }
        return min(allowedColumnsRange.upperBound, max(allowedColumnsRange.lowerBound, value))
    }

    public static func sanitizedDisplayFields(_ fields: [ComicListDisplayField]) -> [ComicListDisplayField] {
        let allowed = Set(ComicListDisplayField.selectableCases)
        var result: [ComicListDisplayField] = []
        for field in fields where allowed.contains(field) && !result.contains(field) {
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

    /// Returns the ordered list of selectable display fields supported by `sourceKey`
    /// (falling back to `ComicListDisplayField.selectableCases` when `sourceKey` is `nil`
    /// or represents an unknown source without inspectable `.js` script).
    public static func supportedDisplayFields(
        for sourceKey: String?,
        scriptText: String? = nil
    ) -> [ComicListDisplayField] {
        guard let rawKey = sourceKey?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawKey.isEmpty else {
            return ComicListDisplayField.selectableCases
        }

        let lower = rawKey.lowercased()
        if let known = knownSupportedFields(forNormalizedKey: lower) {
            return ComicListDisplayField.selectableCases.filter { known.contains($0) }
        }

        if let scriptText, !scriptText.isEmpty {
            let inferred = inferSupportedFields(fromScript: scriptText)
            if !inferred.isEmpty {
                return ComicListDisplayField.selectableCases.filter { inferred.contains($0) }
            }
        }

        return ComicListDisplayField.selectableCases
    }

    /// Returns whether `field` requires an extra detail (`loadInfo`) lookup for `sourceKey`.
    /// When `sourceKey` is `nil`, falls back to the global default `field.requiresDetailLookup`.
    public static func requiresDetailLookup(
        for field: ComicListDisplayField,
        sourceKey: String?
    ) -> Bool {
        guard let rawKey = sourceKey?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawKey.isEmpty else {
            return field.requiresDetailLookup
        }

        let lower = rawKey.lowercased()
        if let listDirect = knownListDirectFields(forNormalizedKey: lower) {
            return !listDirect.contains(field)
        }
        return field.requiresDetailLookup
    }

    /// Returns whether `field` on `sourceKey` may trigger rate-limiting or anti-scraping risks.
    /// Self-hosted NAS sources (`lanraragi`, `komga`, `kavita`) never trigger external site rate limits.
    public static func mayTriggerRateLimit(
        for field: ComicListDisplayField,
        sourceKey: String?
    ) -> Bool {
        guard requiresDetailLookup(for: field, sourceKey: sourceKey) else {
            return false
        }
        guard let rawKey = sourceKey?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawKey.isEmpty else {
            return true
        }
        let lower = rawKey.lowercased()
        if lower == "lanraragi" || lower == "komga" || lower == "kavita" {
            return false
        }
        return true
    }

    /// Fields directly provided by each source's list endpoints (zero extra detail request needed).
    private static func knownListDirectFields(forNormalizedKey lower: String) -> Set<ComicListDisplayField>? {
        if lower == "copy_manga" || lower.hasPrefix("copy_manga_") || lower == "hot_manga" || lower.hasPrefix("hot_manga_") {
            return [.subtitle, .descriptionOrLatest, .tags, .author]
        }
        if lower == "jm" || lower.hasPrefix("jm_") {
            return [.subtitle, .descriptionOrLatest, .author]
        }
        if lower == "wnacg" || lower.hasPrefix("wnacg_") {
            return [.subtitle, .descriptionOrLatest]
        }

        switch lower {
        case "komiic":
            return [.subtitle, .descriptionOrLatest, .tags, .author, .updatedAt]
        case "picacg":
            return [.subtitle, .descriptionOrLatest, .tags, .author, .engagementCount, .pageCount]
        case "manhuagui":
            return [.descriptionOrLatest, .tags]
        case "baozi", "ikmmh", "zaimanhua", "ccc", "mxs", "happy":
            return [.subtitle, .descriptionOrLatest, .tags, .author]
        case "ykmh", "manhuaren", "comick", "shonen_jump_plus":
            return [.descriptionOrLatest, .tags]
        case "manwaba":
            return [.subtitle, .descriptionOrLatest, .tags, .status]
        case "mh1234", "goda", "mh18", "kavita":
            return []
        case "mycomic":
            return [.descriptionOrLatest, .language]
        case "nhentai", "ehentai":
            return [.subtitle, .descriptionOrLatest, .tags, .author, .pageCount, .language]
        case "hitomi":
            return [.subtitle, .descriptionOrLatest, .tags, .author, .language]
        case "manga_dex":
            return [.descriptionOrLatest, .tags, .status]
        case "hcomic":
            return [.subtitle, .descriptionOrLatest, .tags, .updatedAt]
        case "jcomic", "comic_walker":
            return [.tags]
        case "lanraragi":
            return [.subtitle, .descriptionOrLatest, .tags]
        case "komga":
            return [.subtitle, .tags]
        default:
            return nil
        }
    }

    private static func knownSupportedFields(forNormalizedKey lower: String) -> Set<ComicListDisplayField>? {
        if lower == "copy_manga" || lower.hasPrefix("copy_manga_") || lower == "hot_manga" || lower.hasPrefix("hot_manga_") {
            return [.subtitle, .descriptionOrLatest, .tags, .author, .updatedAt, .chapterCount, .status, .attributes]
        }
        if lower == "jm" || lower.hasPrefix("jm_") {
            return [.subtitle, .descriptionOrLatest, .tags, .author, .updatedAt, .engagementCount, .chapterCount, .attributes]
        }
        if lower == "wnacg" || lower.hasPrefix("wnacg_") {
            return [.subtitle, .descriptionOrLatest, .tags, .chapterCount, .pageCount, .uploaderOrGroup, .attributes]
        }

        switch lower {
        case "komiic":
            return [.subtitle, .descriptionOrLatest, .tags, .author, .updatedAt, .chapterCount, .attributes]
        case "picacg":
            return [.subtitle, .descriptionOrLatest, .tags, .author, .updatedAt, .engagementCount, .commentsCount, .chapterCount, .pageCount, .uploaderOrGroup, .attributes]
        case "manhuagui":
            return [.subtitle, .descriptionOrLatest, .tags, .author, .updatedAt, .chapterCount, .status, .regionAndYear, .attributes]
        case "baozi":
            return [.subtitle, .descriptionOrLatest, .tags, .author, .updatedAt, .chapterCount, .attributes]
        case "ikmmh":
            return [.subtitle, .descriptionOrLatest, .tags, .author, .updatedAt, .chapterCount, .attributes]
        case "ykmh":
            return [.descriptionOrLatest, .tags, .author, .updatedAt, .chapterCount, .status, .attributes]
        case "zaimanhua":
            return [.subtitle, .descriptionOrLatest, .tags, .author, .updatedAt, .chapterCount, .status, .attributes]
        case "manwaba":
            return [.subtitle, .descriptionOrLatest, .tags, .updatedAt, .chapterCount, .status, .attributes]
        case "mh1234":
            return [.descriptionOrLatest, .tags, .author, .updatedAt, .chapterCount, .attributes]
        case "ccc":
            return [.subtitle, .descriptionOrLatest, .tags, .author, .updatedAt, .engagementCount, .chapterCount, .attributes]
        case "goda", "mh18":
            return [.descriptionOrLatest, .tags, .author, .chapterCount, .attributes]
        case "mxs":
            return [.subtitle, .descriptionOrLatest, .tags, .author, .updatedAt, .commentsCount, .chapterCount, .status, .regionAndYear, .attributes]
        case "manhuaren":
            return [.descriptionOrLatest, .tags, .author, .updatedAt, .chapterCount, .status, .attributes]
        case "happy":
            return [.subtitle, .descriptionOrLatest, .tags, .author, .updatedAt, .chapterCount, .status, .attributes]
        case "mycomic":
            return [.descriptionOrLatest, .tags, .author, .chapterCount, .language, .regionAndYear, .uploaderOrGroup, .attributes]
        case "nhentai":
            return [.subtitle, .descriptionOrLatest, .tags, .author, .updatedAt, .pageCount, .language, .uploaderOrGroup, .attributes]
        case "ehentai":
            return [.subtitle, .descriptionOrLatest, .tags, .author, .updatedAt, .pageCount, .language, .uploaderOrGroup, .attributes]
        case "hitomi":
            return [.subtitle, .descriptionOrLatest, .tags, .author, .updatedAt, .pageCount, .language, .uploaderOrGroup, .attributes]
        case "manga_dex":
            return [.subtitle, .descriptionOrLatest, .tags, .author, .updatedAt, .chapterCount, .status, .attributes]
        case "comick":
            return [.descriptionOrLatest, .tags, .author, .updatedAt, .chapterCount, .language, .status, .attributes]
        case "hcomic":
            return [.subtitle, .descriptionOrLatest, .tags, .updatedAt, .chapterCount, .attributes]
        case "jcomic":
            return [.tags, .author, .updatedAt, .chapterCount, .pageCount, .attributes]
        case "shonen_jump_plus":
            return [.subtitle, .descriptionOrLatest, .tags, .author, .updatedAt, .chapterCount, .attributes]
        case "comic_walker":
            return [.subtitle, .descriptionOrLatest, .tags, .author, .updatedAt, .chapterCount, .pageCount, .attributes]
        case "lanraragi":
            return [.subtitle, .descriptionOrLatest, .tags, .updatedAt, .pageCount, .attributes]
        case "komga":
            return [.subtitle, .tags, .author, .updatedAt, .chapterCount, .language, .attributes]
        case "kavita":
            return [.subtitle, .descriptionOrLatest, .tags, .updatedAt, .chapterCount, .attributes]
        default:
            return nil
        }
    }

    private static func inferSupportedFields(fromScript script: String) -> Set<ComicListDisplayField> {
        var result: Set<ComicListDisplayField> = []

        func containsAny(_ tokens: [String]) -> Bool {
            tokens.contains { script.contains($0) }
        }

        if containsAny(["subTitle", "subtitle"]) {
            result.insert(.subtitle)
        }
        if containsAny(["description"]) {
            result.insert(.descriptionOrLatest)
        }
        if containsAny(["tags"]) {
            result.insert(.tags)
        }
        if containsAny(["author", "Author", "作者", "Artist", "artists"]) {
            result.insert(.author)
        }
        if containsAny(["updateTime", "uploadTime", "latestPublishAt", "更新", "Update", "日期"]) {
            result.insert(.updatedAt)
        }
        if containsAny(["likesCount", "favoriteCount"]) {
            result.insert(.engagementCount)
        }
        if containsAny(["commentCount"]) {
            result.insert(.commentsCount)
        }
        if containsAny(["chapters"]) {
            result.insert(.chapterCount)
        }
        if containsAny(["maxPage", "页数", "頁數", "Pages"]) {
            result.insert(.pageCount)
        }
        if containsAny(["language", "Language", "语言", "語言"]) {
            result.insert(.language)
        }
        if containsAny(["status", "Status", "状态", "狀態", "连载", "連載"]) {
            result.insert(.status)
        }
        if containsAny(["地区", "地區", "年代", "受众", "受眾", "region", "year"]) {
            result.insert(.regionAndYear)
        }
        if containsAny(["uploader", "汉化组", "漢化組", "社团", "社團", "Chinese Team", "groups"]) {
            result.insert(.uploaderOrGroup)
        }
        if containsAny(["stars", "tags", "status", "分类", "分類", "类型", "類型", "Category"]) {
            result.insert(.attributes)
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
