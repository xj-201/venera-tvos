import Foundation

/// Single chapter entry preserving source ID and display title.
public struct ComicChapter: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let title: String

    public init(id: String, title: String) {
        self.id = id
        self.title = title
    }
}

/// Named group of chapters (for sources returning nested `{ groupName: { epId: epTitle } }`).
public struct ComicChapterGroup: Identifiable, Hashable, Codable, Sendable {
    public var id: String { name }
    public let name: String
    public let chapters: [ComicChapter]

    public init(name: String, chapters: [ComicChapter]) {
        self.name = name
        self.chapters = chapters
    }
}

/// Ordered representation of a comic's chapters, preserving JS key insertion order.
public enum ComicChapters: Hashable, Codable, Sendable {
    case flat([ComicChapter])
    case grouped([ComicChapterGroup])

    public var isGrouped: Bool {
        if case .grouped = self { return true }
        return false
    }

    public var isEmpty: Bool {
        totalCount == 0
    }

    public var totalCount: Int {
        switch self {
        case .flat(let chapters):
            return chapters.count
        case .grouped(let groups):
            return groups.reduce(0) { $0 + $1.chapters.count }
        }
    }

    public var groupCount: Int {
        switch self {
        case .flat:
            return 0
        case .grouped(let groups):
            return groups.count
        }
    }

    public var groupNames: [String] {
        switch self {
        case .flat:
            return []
        case .grouped(let groups):
            return groups.map(\.name)
        }
    }

    public var allChapters: [ComicChapter] {
        switch self {
        case .flat(let chapters):
            return chapters
        case .grouped(let groups):
            return groups.flatMap(\.chapters)
        }
    }

    public func chapters(inGroup name: String) -> [ComicChapter] {
        guard case .grouped(let groups) = self else { return [] }
        return groups.first(where: { $0.name == name })?.chapters ?? []
    }

    public func chapters(atGroupIndex index: Int) -> [ComicChapter] {
        guard case .grouped(let groups) = self, groups.indices.contains(index) else { return [] }
        return groups[index].chapters
    }

    public func title(forChapterID id: String) -> String? {
        allChapters.first(where: { $0.id == id })?.title
    }

    /// Returns 0-based indices locating `id` within flat or grouped chapters.
    public func location(forChapterID id: String) -> (groupIndex: Int?, chapterIndex: Int)? {
        switch self {
        case .flat(let chapters):
            guard let index = chapters.firstIndex(where: { $0.id == id }) else { return nil }
            return (nil, index)
        case .grouped(let groups):
            for (groupIndex, group) in groups.enumerated() {
                if let chapterIndex = group.chapters.firstIndex(where: { $0.id == id }) {
                    return (groupIndex, chapterIndex)
                }
            }
            return nil
        }
    }

    /// Resolves a chapter using 0-based indices.
    public func chapter(atGroupIndex groupIndex: Int?, chapterIndex: Int) -> ComicChapter? {
        switch self {
        case .flat(let chapters):
            guard chapters.indices.contains(chapterIndex) else { return nil }
            return chapters[chapterIndex]
        case .grouped(let groups):
            let resolvedGroupIndex = groupIndex ?? 0
            guard groups.indices.contains(resolvedGroupIndex) else { return nil }
            let chapters = groups[resolvedGroupIndex].chapters
            guard chapters.indices.contains(chapterIndex) else { return nil }
            return chapters[chapterIndex]
        }
    }
}
