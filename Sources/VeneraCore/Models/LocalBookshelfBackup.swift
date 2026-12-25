import Foundation

/// Portable backup of the local bookshelf exchanged through the LAN companion page.
///
/// Only comic IDs are stored (newest first per folder); titles and covers are re-fetched from
/// the comic source after import, matching the compact durable mirror format.
public struct LocalBookshelfBackup: Hashable, Codable, Sendable {
    public static let currentVersion = 1

    public struct Folder: Hashable, Codable, Sendable {
        public let sourceKey: String
        public let ids: [String]

        public init(sourceKey: String, ids: [String]) {
            self.sourceKey = sourceKey
            self.ids = ids
        }
    }

    public let version: Int
    public let exportedAt: Date?
    public let folders: [Folder]

    public init(
        version: Int = LocalBookshelfBackup.currentVersion,
        exportedAt: Date? = Date(),
        folders: [Folder]
    ) {
        self.version = version
        self.exportedAt = exportedAt
        self.folders = folders
    }

    public var comicCount: Int {
        folders.reduce(0) { $0 + $1.ids.count }
    }
}

/// Outcome of importing a local bookshelf backup.
public struct LocalBookshelfImportSummary: Hashable, Sendable {
    public let folderCount: Int
    public let comicCount: Int

    public init(folderCount: Int, comicCount: Int) {
        self.folderCount = folderCount
        self.comicCount = comicCount
    }
}
