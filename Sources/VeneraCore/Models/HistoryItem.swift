import Foundation

/// Online reading history record persisting last-read chapter, page, and read chapter markers.
///
/// Mirrors Venera's 1-based `ep` / `page` / `group` conventions while excluding `'local'` offline entries.
public struct HistoryItem: Identifiable, Hashable, Codable, Sendable {
    public var id: String { "\(sourceKey)@\(comicId)" }

    public let comicId: String
    public let sourceKey: String
    public var title: String
    public var subtitle: String
    public var cover: String
    public var lastReadAt: Date

    /// 1-based chapter index (`0` if chapter unknown).
    public var chapterIndex: Int
    /// Optional raw chapter identifier from `ComicChapters`.
    public var chapterId: String?
    /// Optional human-readable chapter title.
    public var chapterTitle: String?
    /// 1-based page index within the chapter (`0` if unknown).
    public var pageIndex: Int
    /// 1-based group index for grouped chapters (`nil` if flat).
    public var groupIndex: Int?
    public var maxPage: Int?
    /// Read chapter keys (`"ep"` or `"group-ep"`, 1-based) matching Venera's `readEpisode`.
    public var readEpisodes: Set<String>

    public init(
        comicId: String,
        sourceKey: String,
        title: String,
        subtitle: String = "",
        cover: String,
        lastReadAt: Date = Date(),
        chapterIndex: Int = 1,
        chapterId: String? = nil,
        chapterTitle: String? = nil,
        pageIndex: Int = 1,
        groupIndex: Int? = nil,
        maxPage: Int? = nil,
        readEpisodes: Set<String> = []
    ) {
        self.comicId = comicId
        self.sourceKey = sourceKey
        self.title = title
        self.subtitle = subtitle
        self.cover = cover
        self.lastReadAt = lastReadAt
        self.chapterIndex = chapterIndex
        self.chapterId = chapterId
        self.chapterTitle = chapterTitle
        self.pageIndex = pageIndex
        self.groupIndex = groupIndex
        self.maxPage = maxPage
        self.readEpisodes = readEpisodes
    }

    /// Formatted summary of reading progress suitable for tvOS history cards.
    public var progressDescription: String {
        var components: [String] = []
        if let chapterTitle, !chapterTitle.isEmpty {
            components.append(chapterTitle)
        } else {
            if let groupIndex {
                components.append("分组 \(groupIndex)")
            }
            if chapterIndex >= 1 {
                components.append("第 \(chapterIndex) 话")
            }
        }
        if pageIndex >= 1 {
            if let maxPage, maxPage > 0 {
                components.append("第 \(pageIndex)/\(maxPage) 页")
            } else {
                components.append("第 \(pageIndex) 页")
            }
        }
        return components.joined(separator: " · ")
    }

    public func toComic() -> Comic {
        Comic(
            id: comicId,
            sourceKey: sourceKey,
            title: title,
            cover: cover,
            subtitle: subtitle.isEmpty ? nil : subtitle,
            description: progressDescription,
            maxPage: maxPage
        )
    }

    /// Formats a 1-based chapter key matching Venera's `readEpisode` set (`"ep"` or `"group-ep"`).
    public static func readEpisodeKey(chapterNumber: Int, groupNumber: Int? = nil) -> String {
        if let groupNumber {
            return "\(groupNumber)-\(chapterNumber)"
        }
        return "\(chapterNumber)"
    }

    public func isChapterRead(chapterNumber: Int, groupNumber: Int? = nil) -> Bool {
        readEpisodes.contains(Self.readEpisodeKey(chapterNumber: chapterNumber, groupNumber: groupNumber))
    }
}
