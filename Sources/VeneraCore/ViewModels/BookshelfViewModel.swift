import Foundation
import Observation

/// Bounded concurrency for re-fetching local bookshelf placeholders after a cache purge.
private let localHydrationConcurrency = 4

/// Fetches one comic's snapshot for a local bookshelf placeholder. Returns `nil` when the source
/// cannot resolve the ID (login required, removed comic, or network failure).
private func fetchLocalSnapshot(
    id: String,
    sourceKey: String,
    sourceManager: ComicSourceManager
) async -> (String, Comic?) {
    let details = try? await sourceManager.parser.loadComicInfo(sourceKey: sourceKey, comicId: id)
    return (id, details?.toComic())
}

/// ViewModel managing per-source account bookshelves (`ComicSource.favorites != nil`)
/// plus the local bookshelf used by sources without account favorites.
///
/// Remote sources keep their account-bound favorites (single-folder and multi-folder) and
/// authentication (`password`, `cookies`, or LAN QR `webviewCompanion`). Enabled sources that
/// declare no `favorites` occupy one folder each inside the local bookshelf instead.
@MainActor
@Observable
public final class BookshelfViewModel {
    private let sourceManager: ComicSourceManager
    private let favoriteStatusStore: FavoriteStatusStore?
    private let localBookshelfStore: LocalBookshelfStore?

    // MARK: - Sources & Selection

    public var favoriteSources: [ComicSourceDescriptor] = []
    /// Enabled sources without account favorites; each occupies one folder in the local bookshelf.
    public private(set) var localBookshelfSources: [ComicSourceDescriptor] = []
    public private(set) var isLocalBookshelfSelected: Bool = false
    public var selectedSourceKey: String?
    public var authStateBySource: [String: AccountAuthState] = [:]

    public var hasLocalBookshelf: Bool { !localBookshelfSources.isEmpty }

    public var selectedSource: ComicSourceDescriptor? {
        guard let selectedSourceKey else { return nil }
        return favoriteSources.first { $0.key == selectedSourceKey }
    }

    public var selectedSourceAuthState: AccountAuthState {
        guard let selectedSourceKey else { return .loggedOut }
        return authStateBySource[selectedSourceKey] ?? .loggedOut
    }

    public var isSelectedSourceLoggedIn: Bool {
        guard let selectedSource else { return false }
        if selectedSource.account == nil {
            // Sources with favorites but no explicit account config behave as immediately accessible.
            return true
        }
        return selectedSourceAuthState.isLoggedIn
    }

    // MARK: - Account Login Form State

    public var usernameInput: String = ""
    public var passwordInput: String = ""
    public var cookieFieldInputs: [String: String] = [:]
    public var isAuthenticating: Bool = false
    public var authErrorMessage: String?

    // MARK: - Folders & Comics State

    public var folders: [FavoriteFolder] = []
    public var selectedFolder: FavoriteFolder?
    public var comics: [Comic] = []

    public var isLoadingFolders: Bool = false
    public var isLoadingComics: Bool = false
    public var isLoadingMoreComics: Bool = false
    public var isMutatingRemote: Bool = false
    public var contentErrorMessage: String?

    private var currentPage: Int = 1
    private var maxPage: Int?
    private var nextToken: String?
    private var selectionGeneration: Int = 0

    public var hasMoreComics: Bool {
        guard let config = selectedSource?.favorites else { return false }
        if config.usesNextToken {
            return nextToken?.isEmpty == false
        }
        if let maxPage {
            return currentPage < maxPage
        }
        return false
    }

    // MARK: - Initialization

    public init(
        sourceManager: ComicSourceManager,
        favoriteStatusStore: FavoriteStatusStore? = nil,
        localBookshelfStore: LocalBookshelfStore? = nil
    ) {
        self.sourceManager = sourceManager
        self.favoriteStatusStore = favoriteStatusStore
        self.localBookshelfStore = localBookshelfStore
    }

    // MARK: - Source Management

    public func updateSources(_ enabledSources: [ComicSourceDescriptor]) async {
        favoriteSources = enabledSources.filter(\.supportsFavorites)
        localBookshelfSources = enabledSources.filter { !$0.supportsFavorites }
        refreshAuthStates()

        if isLocalBookshelfSelected {
            if hasLocalBookshelf {
                await loadLocalFolders(autoSelectFirst: true)
                return
            }
            isLocalBookshelfSelected = false
            clearContentState()
        }

        if let currentKey = selectedSourceKey,
           favoriteSources.contains(where: { $0.key == currentKey }) {
            return
        }

        if let first = favoriteSources.first {
            await selectSource(first.key)
        } else if hasLocalBookshelf {
            await selectLocalBookshelf()
        } else {
            selectionGeneration &+= 1
            selectedSourceKey = nil
            clearContentState()
        }
    }

    public func refreshAuthStates() {
        var map: [String: AccountAuthState] = [:]
        for source in favoriteSources {
            map[source.key] = sourceManager.authState(sourceKey: source.key)
        }
        authStateBySource = map
    }

    public func isSourceLoggedIn(_ sourceKey: String) -> Bool {
        if let source = favoriteSources.first(where: { $0.key == sourceKey }), source.account == nil {
            return true
        }
        return authStateBySource[sourceKey]?.isLoggedIn ?? sourceManager.isLoggedIn(sourceKey: sourceKey)
    }

    public func selectSource(_ sourceKey: String) async {
        guard let source = favoriteSources.first(where: { $0.key == sourceKey }) else { return }
        selectionGeneration &+= 1
        isLocalBookshelfSelected = false
        selectedSourceKey = source.key
        clearAuthInputs()
        clearContentState()
        refreshAuthStates()

        if isSelectedSourceLoggedIn {
            await loadBookshelfContent(refresh: true)
        }
    }

    /// Switches to the local bookshelf, where every enabled source without account favorites
    /// occupies one folder.
    public func selectLocalBookshelf() async {
        guard hasLocalBookshelf else { return }
        selectionGeneration &+= 1
        isLocalBookshelfSelected = true
        selectedSourceKey = nil
        clearAuthInputs()
        clearContentState()
        await loadLocalFolders(autoSelectFirst: true)
    }

    // MARK: - Account Authentication

    @discardableResult
    public func loginWithPassword() async -> Bool {
        guard let source = selectedSource else { return false }
        let user = usernameInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let pass = passwordInput
        guard !user.isEmpty, !pass.isEmpty else {
            authErrorMessage = "请输入账号与密码。"
            return false
        }

        isAuthenticating = true
        authErrorMessage = nil
        defer { isAuthenticating = false }

        do {
            try await sourceManager.parser.login(sourceKey: source.key, account: user, password: pass)
            passwordInput = ""
            refreshAuthStates()
            await loadBookshelfContent(refresh: true)
            return true
        } catch {
            authErrorMessage = error.localizedDescription
            return false
        }
    }

    @discardableResult
    public func validateAndLoginWithCookies() async -> Bool {
        guard let source = selectedSource,
              let fields = source.account?.cookieFields,
              !fields.isEmpty else {
            return false
        }

        let values = fields.map { (cookieFieldInputs[$0] ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        guard values.allSatisfy({ !$0.isEmpty }) else {
            authErrorMessage = "请完整填写所有 Cookie 字段。"
            return false
        }

        isAuthenticating = true
        authErrorMessage = nil
        defer { isAuthenticating = false }

        do {
            let valid = try await sourceManager.parser.validateCookies(sourceKey: source.key, values: values)
            guard valid else {
                authErrorMessage = "Cookie 验证失败，请检查内容是否有效或已过期。"
                return false
            }
            cookieFieldInputs = [:]
            refreshAuthStates()
            await loadBookshelfContent(refresh: true)
            return true
        } catch {
            authErrorMessage = error.localizedDescription
            return false
        }
    }

    @discardableResult
    public func reLoginSelectedSource() async -> Bool {
        guard let source = selectedSource else { return false }
        isAuthenticating = true
        authErrorMessage = nil
        defer { isAuthenticating = false }

        do {
            let ok = try await sourceManager.parser.reLogin(sourceKey: source.key)
            refreshAuthStates()
            if ok {
                await loadBookshelfContent(refresh: true)
            } else {
                authErrorMessage = "没有保存的账号密码凭据，无法自动续登。"
            }
            return ok
        } catch {
            authErrorMessage = error.localizedDescription
            return false
        }
    }

    public func logoutSelectedSource() async {
        guard let source = selectedSource else { return }
        isAuthenticating = true
        authErrorMessage = nil
        defer { isAuthenticating = false }

        do {
            try await sourceManager.parser.logout(sourceKey: source.key)
        } catch {
            authErrorMessage = error.localizedDescription
        }
        favoriteStatusStore?.clearSource(source.key)
        refreshAuthStates()
        clearContentState()
    }

    /// Invoked when the LAN QR companion finishes importing WebView cookies / localStorage for `sourceKey`.
    public func handleExternalSessionImported(sourceKey: String) async {
        refreshAuthStates()
        if selectedSourceKey == sourceKey {
            authErrorMessage = nil
            await loadBookshelfContent(refresh: true)
        }
    }

    /// Invoked after the LAN companion page imports a local bookshelf backup.
    public func handleLocalBookshelfImported() async {
        guard isLocalBookshelfSelected else { return }
        await loadBookshelfContent(refresh: true)
    }

    // MARK: - Bookshelf Content Loading (Single-Folder & Multi-Folder)

    public func loadBookshelfContent(refresh: Bool = false) async {
        if isLocalBookshelfSelected {
            if refresh {
                contentErrorMessage = nil
            }
            await loadLocalFolders(autoSelectFirst: true)
            return
        }

        guard let source = selectedSource, let favConfig = source.favorites else { return }
        guard isSelectedSourceLoggedIn else {
            clearContentState()
            return
        }

        if refresh {
            contentErrorMessage = nil
        }

        if favConfig.multiFolder {
            await loadFolders(autoSelectFirst: true)
        } else {
            folders = []
            selectedFolder = nil
            await loadComicsForCurrentSelection(refresh: true)
        }
    }

    public func loadFolders(autoSelectFirst: Bool = true) async {
        guard let source = selectedSource, let favConfig = source.favorites, favConfig.multiFolder else {
            return
        }

        let generation = selectionGeneration
        isLoadingFolders = true
        contentErrorMessage = nil
        defer {
            if selectionGeneration == generation {
                isLoadingFolders = false
            }
        }

        do {
            let result = try await sourceManager.parser.loadFavoriteFolders(sourceKey: source.key, comicId: nil)
            guard selectionGeneration == generation, selectedSourceKey == source.key else { return }
            var loadedFolders = result.folders
            if let allID = favConfig.allFavoritesId, !allID.isEmpty,
               !loadedFolders.contains(where: { $0.id == allID }) {
                loadedFolders.insert(
                    FavoriteFolder(id: allID, name: "全部收藏", sourceKey: source.key),
                    at: 0
                )
            }
            folders = loadedFolders
            refreshAuthStates()

            if let currentFolder = selectedFolder,
               let matching = loadedFolders.first(where: { $0.id == currentFolder.id }) {
                selectedFolder = matching
                await loadComicsForCurrentSelection(refresh: true)
            } else if autoSelectFirst, let first = loadedFolders.first {
                selectedFolder = first
                await loadComicsForCurrentSelection(refresh: true)
            } else {
                selectedFolder = nil
                comics = []
            }
        } catch {
            guard selectionGeneration == generation else { return }
            contentErrorMessage = error.localizedDescription
        }
    }

    public func selectFolder(_ folder: FavoriteFolder) async {
        selectionGeneration &+= 1
        selectedFolder = folder
        await loadComicsForCurrentSelection(refresh: true)
    }

    public func clearSelectedFolder() {
        selectedFolder = nil
        comics = []
        currentPage = 1
        maxPage = nil
        nextToken = nil
        contentErrorMessage = nil
    }

    public func loadComicsForCurrentSelection(refresh: Bool = false) async {
        if isLocalBookshelfSelected {
            await loadLocalComics(refresh: refresh)
            return
        }

        guard let source = selectedSource, let favConfig = source.favorites else { return }
        if favConfig.multiFolder && selectedFolder == nil {
            comics = []
            return
        }

        if refresh {
            comics = []
            currentPage = 1
            maxPage = nil
            nextToken = nil
            contentErrorMessage = nil
        }

        let generation = selectionGeneration
        let targetFolderID = selectedFolder?.id
        isLoadingComics = true
        contentErrorMessage = nil
        defer {
            if selectionGeneration == generation {
                isLoadingComics = false
            }
        }

        do {
            let folderID = favConfig.multiFolder ? targetFolderID : nil
            let result: ComicPageResult
            if favConfig.usesNextToken {
                result = try await sourceManager.parser.loadFavoriteComicsNext(
                    sourceKey: source.key,
                    nextToken: nil,
                    folderId: folderID
                )
            } else {
                result = try await sourceManager.parser.loadFavoriteComics(
                    sourceKey: source.key,
                    page: 1,
                    folderId: folderID
                )
            }
            guard selectionGeneration == generation,
                  selectedSourceKey == source.key,
                  (!favConfig.multiFolder || selectedFolder?.id == targetFolderID) else {
                return
            }
            let deduped = Self.deduplicateComics(result.comics)
            comics = deduped
            maxPage = result.maxPage
            nextToken = result.nextToken
            currentPage = 1
            if let favoriteStatusStore {
                if !favConfig.multiFolder && result.nextToken == nil && (result.maxPage ?? 1) <= 1 {
                    favoriteStatusStore.replaceSourceFavorites(deduped, sourceKey: source.key)
                } else {
                    favoriteStatusStore.recordFavoritedComics(deduped)
                }
            }
            refreshAuthStates()
        } catch {
            guard selectionGeneration == generation,
                  selectedSourceKey == source.key,
                  (!favConfig.multiFolder || selectedFolder?.id == targetFolderID) else {
                return
            }
            contentErrorMessage = error.localizedDescription
        }
    }

    public func loadMoreComics() async {
        guard !isLoadingComics, !isLoadingMoreComics, hasMoreComics,
              let source = selectedSource, let favConfig = source.favorites else {
            return
        }

        let generation = selectionGeneration
        let targetFolderID = selectedFolder?.id
        isLoadingMoreComics = true
        defer {
            if selectionGeneration == generation {
                isLoadingMoreComics = false
            }
        }

        do {
            let folderID = favConfig.multiFolder ? targetFolderID : nil
            let nextPage = currentPage + 1
            let result: ComicPageResult
            if favConfig.usesNextToken {
                result = try await sourceManager.parser.loadFavoriteComicsNext(
                    sourceKey: source.key,
                    nextToken: nextToken,
                    folderId: folderID
                )
            } else {
                result = try await sourceManager.parser.loadFavoriteComics(
                    sourceKey: source.key,
                    page: nextPage,
                    folderId: folderID
                )
            }
            guard selectionGeneration == generation,
                  selectedSourceKey == source.key,
                  (!favConfig.multiFolder || selectedFolder?.id == targetFolderID) else {
                return
            }
            comics = Self.deduplicateComics(result.comics, existing: comics)
            favoriteStatusStore?.recordFavoritedComics(result.comics)
            maxPage = result.maxPage ?? maxPage
            nextToken = result.nextToken
            currentPage = nextPage
        } catch {
            guard selectionGeneration == generation,
                  selectedSourceKey == source.key,
                  (!favConfig.multiFolder || selectedFolder?.id == targetFolderID) else {
                return
            }
            contentErrorMessage = error.localizedDescription
        }
    }

    // MARK: - Remote Favorite & Folder Mutations

    public func canDeleteFolder(_ folder: FavoriteFolder) -> Bool {
        guard let config = selectedSource?.favorites, config.supportsDeleteFolder else {
            return false
        }
        return folder.id != config.allFavoritesId
    }

    @discardableResult
    public func removeFavorite(comic: Comic) async -> Bool {
        if isLocalBookshelfSelected {
            return await removeLocalFavorite(comic: comic)
        }

        guard let source = selectedSource,
              source.favorites?.supportsAddOrRemove == true else {
            return false
        }

        isMutatingRemote = true
        contentErrorMessage = nil
        defer { isMutatingRemote = false }

        do {
            let folderID = selectedFolder?.id ?? ""
            try await sourceManager.parser.addOrDeleteFavorite(
                sourceKey: comic.sourceKey,
                comicId: comic.id,
                folderId: folderID,
                isAdding: false,
                favoriteId: comic.favoriteId
            )
            comics.removeAll { $0.id == comic.id && $0.sourceKey == comic.sourceKey }
            favoriteStatusStore?.setFavorited(false, comic: comic)
            return true
        } catch {
            contentErrorMessage = error.localizedDescription
            return false
        }
    }

    @discardableResult
    public func addFavorite(comicId: String, folderId: String = "") async -> Bool {
        guard let source = selectedSource,
              source.favorites?.supportsAddOrRemove == true else {
            return false
        }

        isMutatingRemote = true
        contentErrorMessage = nil
        defer { isMutatingRemote = false }

        do {
            try await sourceManager.parser.addOrDeleteFavorite(
                sourceKey: source.key,
                comicId: comicId,
                folderId: folderId,
                isAdding: true,
                favoriteId: nil
            )
            favoriteStatusStore?.setFavorited(true, comicId: comicId, sourceKey: source.key)
            await loadComicsForCurrentSelection(refresh: true)
            return true
        } catch {
            contentErrorMessage = error.localizedDescription
            return false
        }
    }

    @discardableResult
    public func createFolder(name: String) async -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let source = selectedSource,
              source.favorites?.supportsAddFolder == true else {
            return false
        }

        isMutatingRemote = true
        contentErrorMessage = nil
        defer { isMutatingRemote = false }

        do {
            try await sourceManager.parser.addFavoriteFolder(sourceKey: source.key, name: trimmed)
            await loadFolders(autoSelectFirst: selectedFolder == nil)
            return true
        } catch {
            contentErrorMessage = error.localizedDescription
            return false
        }
    }

    @discardableResult
    public func deleteFolder(_ folder: FavoriteFolder) async -> Bool {
        guard canDeleteFolder(folder), let source = selectedSource else {
            return false
        }

        isMutatingRemote = true
        contentErrorMessage = nil
        defer { isMutatingRemote = false }

        do {
            try await sourceManager.parser.deleteFavoriteFolder(sourceKey: source.key, folderId: folder.id)
            if selectedFolder?.id == folder.id {
                selectedFolder = nil
            }
            await loadFolders(autoSelectFirst: true)
            return true
        } catch {
            contentErrorMessage = error.localizedDescription
            return false
        }
    }

    // MARK: - Local Bookshelf (sources without account favorites)

    /// Rebuilds local folders from the enabled sources lacking account favorites, keeping the
    /// current folder when it still exists.
    private func loadLocalFolders(autoSelectFirst: Bool) async {
        let localFolders = localBookshelfSources.map {
            FavoriteFolder(id: $0.key, name: $0.name, sourceKey: $0.key)
        }
        folders = localFolders

        if let currentFolder = selectedFolder,
           let matching = localFolders.first(where: { $0.id == currentFolder.id }) {
            selectedFolder = matching
            await loadComicsForCurrentSelection(refresh: true)
        } else if autoSelectFirst, let first = localFolders.first {
            selectedFolder = first
            await loadComicsForCurrentSelection(refresh: true)
        } else {
            selectedFolder = nil
            comics = []
        }
    }

    private func loadLocalComics(refresh: Bool) async {
        guard let folder = selectedFolder, let localBookshelfStore else {
            comics = []
            return
        }

        if refresh {
            comics = []
            contentErrorMessage = nil
        }

        let generation = selectionGeneration
        let targetFolderID = folder.id
        isLoadingComics = true
        defer {
            if selectionGeneration == generation {
                isLoadingComics = false
            }
        }

        do {
            let loaded = try await localBookshelfStore.comics(sourceKey: folder.sourceKey)
            guard selectionGeneration == generation,
                  isLocalBookshelfSelected,
                  selectedFolder?.id == targetFolderID else {
                return
            }
            comics = loaded
            favoriteStatusStore?.replaceSourceFavorites(loaded, sourceKey: folder.sourceKey)
            scheduleLocalHydration(folder: folder, generation: generation)
        } catch {
            guard selectionGeneration == generation, isLocalBookshelfSelected else { return }
            contentErrorMessage = error.localizedDescription
        }
    }

    /// Fills placeholders restored from the durable mirror (cache file purged) by fetching each
    /// comic from its source and replacing cards in place. Runs detached from the caller so a large
    /// folder never blocks bookshelf loading, and stops scheduling work once the selection changes.
    private func scheduleLocalHydration(folder: FavoriteFolder, generation: Int) {
        guard let localBookshelfStore else { return }
        let sourceKey = folder.sourceKey
        let sourceManager = self.sourceManager
        Task { [weak self] in
            guard let self else { return }
            guard let pendingIDs = try? await localBookshelfStore.pendingHydrationIDs(sourceKey: sourceKey),
                  !pendingIDs.isEmpty else { return }

            await withTaskGroup(of: (String, Comic?).self) { group in
                var nextIndex = 0
                while nextIndex < min(localHydrationConcurrency, pendingIDs.count) {
                    let id = pendingIDs[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        await fetchLocalSnapshot(id: id, sourceKey: sourceKey, sourceManager: sourceManager)
                    }
                }

                for await (id, snapshot) in group {
                    if let snapshot {
                        try? await localBookshelfStore.updateSnapshot(snapshot)
                        guard selectionGeneration == generation,
                              isLocalBookshelfSelected,
                              selectedFolder?.id == folder.id,
                              let index = comics.firstIndex(where: { $0.id == id }) else { continue }
                        comics[index] = snapshot
                    }
                    guard selectionGeneration == generation, isLocalBookshelfSelected else { continue }
                    guard nextIndex < pendingIDs.count else { continue }
                    let nextID = pendingIDs[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        await fetchLocalSnapshot(id: nextID, sourceKey: sourceKey, sourceManager: sourceManager)
                    }
                }
            }
        }
    }

    @discardableResult
    private func removeLocalFavorite(comic: Comic) async -> Bool {
        guard let localBookshelfStore else { return false }

        isMutatingRemote = true
        contentErrorMessage = nil
        defer { isMutatingRemote = false }

        do {
            try await localBookshelfStore.remove(comicId: comic.id, sourceKey: comic.sourceKey)
            comics.removeAll { $0.id == comic.id && $0.sourceKey == comic.sourceKey }
            favoriteStatusStore?.setFavorited(false, comic: comic)
            return true
        } catch {
            contentErrorMessage = error.localizedDescription
            return false
        }
    }

    // MARK: - Private Cleanup Helpers

    private func clearAuthInputs() {
        usernameInput = ""
        passwordInput = ""
        cookieFieldInputs = [:]
        authErrorMessage = nil
    }

    private func clearContentState() {
        folders = []
        selectedFolder = nil
        comics = []
        currentPage = 1
        maxPage = nil
        nextToken = nil
        contentErrorMessage = nil
    }

    private static func deduplicateComics(_ incoming: [Comic], existing: [Comic] = []) -> [Comic] {
        var seenIDs = Set(existing.map(\.uniqueID))
        var result = existing
        for comic in incoming where seenIDs.insert(comic.uniqueID).inserted {
            result.append(comic)
        }
        return result
    }
}
