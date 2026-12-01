import Foundation

/// Online reader layout and paging direction modes supported on tvOS.
public enum ReadingMode: String, CaseIterable, Hashable, Codable, Sendable {
    case leftToRight = "galleryLeftToRight"
    case rightToLeft = "galleryRightToLeft"
    case webtoon = "continuousTopToBottom"

    public var displayName: String {
        switch self {
        case .leftToRight:
            return "从左到右翻页"
        case .rightToLeft:
            return "从右到左翻页"
        case .webtoon:
            return "条漫纵向滚动"
        }
    }

    public var isPaged: Bool {
        self != .webtoon
    }

    public var isRightToLeft: Bool {
        self == .rightToLeft
    }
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
