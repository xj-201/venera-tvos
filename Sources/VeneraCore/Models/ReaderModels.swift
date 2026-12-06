import Foundation

/// Online reader layout and paging direction modes supported on tvOS.
public enum ReadingMode: String, CaseIterable, Hashable, Codable, Sendable {
    case leftToRight = "galleryLeftToRight"
    case rightToLeft = "galleryRightToLeft"
    case doublePageLeftToRight = "doublePageLeftToRight"
    case doublePageRightToLeft = "doublePageRightToLeft"
    case webtoon = "continuousTopToBottom"

    public var displayName: String {
        switch self {
        case .leftToRight:
            return "单页 · 从左到右"
        case .rightToLeft:
            return "单页 · 从右到左"
        case .doublePageLeftToRight:
            return "双页 · 从左到右"
        case .doublePageRightToLeft:
            return "双页 · 从右到左"
        case .webtoon:
            return "纵向滚动"
        }
    }

    public var isPaged: Bool {
        self != .webtoon
    }

    public var isSinglePage: Bool {
        self == .leftToRight || self == .rightToLeft
    }

    public var isDoublePage: Bool {
        self == .doublePageLeftToRight || self == .doublePageRightToLeft
    }

    public var isRightToLeft: Bool {
        self == .rightToLeft || self == .doublePageRightToLeft
    }

    public var directionFlipped: ReadingMode {
        switch self {
        case .leftToRight:
            return .rightToLeft
        case .rightToLeft:
            return .leftToRight
        case .doublePageLeftToRight:
            return .doublePageRightToLeft
        case .doublePageRightToLeft:
            return .doublePageLeftToRight
        case .webtoon:
            return .webtoon
        }
    }

    public static func singlePage(rightToLeft: Bool) -> ReadingMode {
        rightToLeft ? .rightToLeft : .leftToRight
    }

    public static func doublePage(rightToLeft: Bool) -> ReadingMode {
        rightToLeft ? .doublePageRightToLeft : .doublePageLeftToRight
    }

    /// Switches to single-page mode preserving the current LTR/RTL direction,
    /// or flips LTR <-> RTL when already in single-page mode.
    public func togglingSinglePage() -> ReadingMode {
        isSinglePage ? directionFlipped : Self.singlePage(rightToLeft: isRightToLeft)
    }

    /// Switches to double-page mode preserving the current LTR/RTL direction,
    /// or flips LTR <-> RTL when already in double-page mode.
    public func togglingDoublePage() -> ReadingMode {
        isDoublePage ? directionFlipped : Self.doublePage(rightToLeft: isRightToLeft)
    }

    /// Compact pill label with directional arrow for Settings mode buttons.
    public var compactArrowLabel: String {
        switch self {
        case .leftToRight:
            return "单页 →"
        case .rightToLeft:
            return "单页 ←"
        case .doublePageLeftToRight:
            return "双页 →"
        case .doublePageRightToLeft:
            return "双页 ←"
        case .webtoon:
            return "纵向滚动"
        }
    }
}

/// Scrolling & swipe polarity preference for tvOS Siri Remote navigation.
public enum ScrollDirectionMode: String, CaseIterable, Hashable, Codable, Sendable {
    case natural
    case traditional

    public var displayName: String {
        switch self {
        case .natural:
            return "自然滚动"
        case .traditional:
            return "传统滚动"
        }
    }
}

/// Preset screen-width ratios for vertical webtoon images on 16:9 TV screens (30%–100%).
public enum WebtoonWidthPreset: Double, CaseIterable, Hashable, Sendable {
    case narrow = 0.30
    case compact = 0.45
    case medium = 0.60
    case balanced = 0.75
    case wide = 0.90
    case full = 1.0

    public var displayName: String {
        switch self {
        case .narrow: return "30%"
        case .compact: return "45%"
        case .medium: return "60%"
        case .balanced: return "75%"
        case .wide: return "90%"
        case .full: return "100% 铺满"
        }
    }

    public static func clampedRatio(_ value: Double) -> Double {
        guard value.isFinite, value > 0 else { return 1.0 }
        return min(1.0, max(0.30, value))
    }
}

/// Shared `UserDefaults` keys for reader preferences synchronized between `SettingsViewModel` and `ReaderViewModel`.
public enum ReaderPreferenceKeys {
    public static let readingMode = "venera.tvos.readingMode"
    public static let scrollDirection = "venera.tvos.scrollDirection"
    public static let webtoonWidthRatio = "venera.tvos.webtoonWidthRatio"
    public static let jogWheelEnabled = "venera.tvos.jogWheelEnabled"
    public static let arcTimelinePreviewEnabled = "venera.tvos.arcTimelinePreviewEnabled"
}

/// Request and post-processing configuration returned by `comic.onImageLoad` / `comic.onThumbnailLoad`.
public struct ImageLoadingConfig: Hashable, Codable, Sendable {
    public let url: String?
    public let method: String?
    public let headers: [String: String]
    public let bodyData: Data?
    public let bodyString: String?
    public let hasOnResponseHook: Bool
    /// JavaScript snippet defining `function modifyImage(image)` executed for tile-descrambling sources.
    public let modifyImageScript: String?
    public let hasOnLoadFailedHook: Bool
    /// Opaque JS callback registration token used to invoke `onResponse` / `onLoadFailed` via `JSEngine`.
    public let hookToken: String?

    public init(
        url: String? = nil,
        method: String? = nil,
        headers: [String: String] = [:],
        bodyData: Data? = nil,
        bodyString: String? = nil,
        hasOnResponseHook: Bool = false,
        modifyImageScript: String? = nil,
        hasOnLoadFailedHook: Bool = false,
        hookToken: String? = nil
    ) {
        self.url = url
        self.method = method
        self.headers = headers
        self.bodyData = bodyData
        self.bodyString = bodyString
        self.hasOnResponseHook = hasOnResponseHook
        self.modifyImageScript = modifyImageScript
        self.hasOnLoadFailedHook = hasOnLoadFailedHook
        self.hookToken = hookToken
    }
}

/// Descriptor for a single image page within an online chapter.
public struct ReaderPage: Identifiable, Hashable, Codable, Sendable {
    public var id: String { "\(chapterId)#\(index):\(imageKey)" }

    /// 0-based page index in the chapter.
    public let index: Int
    public let comicId: String
    public let chapterId: String
    public let imageKey: String

    public init(index: Int, comicId: String, chapterId: String, imageKey: String) {
        self.index = index
        self.comicId = comicId
        self.chapterId = chapterId
        self.imageKey = imageKey
    }
}

/// Loading status for a page inside the reader sliding-window cache.
public enum ReaderPageLoadState: Hashable, Sendable {
    case idle
    case loading
    case loaded(Data)
    case failed(String)
}

/// Active chapter context opened inside `OnlineReaderView`.
public struct ReaderChapterContext: Identifiable, Hashable, Codable, Sendable {
    public var id: String { chapterId }

    public let comicId: String
    public let sourceKey: String
    public let comicTitle: String
    public let chapterId: String
    public let chapterTitle: String
    /// 1-based chapter index for history tracking.
    public let chapterNumber: Int
    /// 1-based chapter group index if the comic uses grouped chapters.
    public let groupNumber: Int?

    public init(
        comicId: String,
        sourceKey: String,
        comicTitle: String,
        chapterId: String,
        chapterTitle: String,
        chapterNumber: Int,
        groupNumber: Int? = nil
    ) {
        self.comicId = comicId
        self.sourceKey = sourceKey
        self.comicTitle = comicTitle
        self.chapterId = chapterId
        self.chapterTitle = chapterTitle
        self.chapterNumber = chapterNumber
        self.groupNumber = groupNumber
    }
}
