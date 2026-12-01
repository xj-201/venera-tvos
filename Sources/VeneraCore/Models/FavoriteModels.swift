import Foundation

/// Capabilities and configuration for a comic source's account-bound network favorites (`ComicSource.favorites`).
///
/// Note: Venera tvOS strictly presents per-source account bookshelves and omits cross-source local bookshelves.
public struct FavoriteConfig: Hashable, Codable, Sendable {
    public let sourceKey: String
    public let title: String
    public let multiFolder: Bool
    public let supportsAddFolder: Bool
    public let supportsDeleteFolder: Bool
    public let supportsAddOrRemove: Bool
    public let usesNextToken: Bool
    public let allFavoritesId: String?
    public let isOldToNewSort: Bool?
    public let singleFolderForSingleComic: Bool

    public init(
        sourceKey: String,
        title: String,
        multiFolder: Bool,
        supportsAddFolder: Bool = false,
        supportsDeleteFolder: Bool = false,
        supportsAddOrRemove: Bool = false,
        usesNextToken: Bool = false,
        allFavoritesId: String? = nil,
        isOldToNewSort: Bool? = nil,
        singleFolderForSingleComic: Bool = false
    ) {
        self.sourceKey = sourceKey
        self.title = title
        self.multiFolder = multiFolder
        self.supportsAddFolder = supportsAddFolder
        self.supportsDeleteFolder = supportsDeleteFolder
        self.supportsAddOrRemove = supportsAddOrRemove
        self.usesNextToken = usesNextToken
        self.allFavoritesId = allFavoritesId
        self.isOldToNewSort = isOldToNewSort
        self.singleFolderForSingleComic = singleFolderForSingleComic
    }
}

/// Remote favorite folder owned by a source account.
public struct FavoriteFolder: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let name: String
    public let sourceKey: String

    public init(id: String, name: String, sourceKey: String) {
        self.id = id
        self.name = name
        self.sourceKey = sourceKey
    }
}

/// Result returned by `favorites.loadFolders(comicId?)`.
public struct FavoriteFoldersResult: Hashable, Codable, Sendable {
    public let folders: [FavoriteFolder]
    /// Folder IDs currently containing the queried `comicId` (from JS `res["favorited"]`).
    public let favoritedFolderIDs: [String]

    public init(folders: [FavoriteFolder], favoritedFolderIDs: [String] = []) {
        self.folders = folders
        self.favoritedFolderIDs = favoritedFolderIDs
    }
}
