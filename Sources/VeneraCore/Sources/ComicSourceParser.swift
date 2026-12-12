import Foundation
#if canImport(JavaScriptCore)
import JavaScriptCore
#endif

/// Parses Venera `.js` comic source plugins into `ComicSourceDescriptor` metadata and exposes
/// typed Swift 6 async APIs wrapping every online capability (`account`, `favorites`, `explore`,
/// `category`, `categoryComics`, `search`, `comic`, `comments`, `settings`).
///
/// Offline `comic.archive` (`archiveDownloader`) is intentionally omitted for the pure-online tvOS reader.
public final class ComicSourceParser: Sendable {
    public let engine: JSEngine

    public init(engine: JSEngine) {
        self.engine = engine
    }

    // MARK: - SemVer & Class Extraction Helpers

    /// Compares two Venera SemVer strings (`major.minor.patch` + optional `-hotfix`/4th segment).
    /// Returns `1` if `ver1 > ver2`, `-1` if `ver1 < ver2`, or `0` if equal.
    public static func compareSemVer(_ ver1: String, _ ver2: String) -> Int {
        let parts1 = ver1.replacingOccurrences(of: "-", with: ".").split(separator: ".").map(String.init)
        let parts2 = ver2.replacingOccurrences(of: "-", with: ".").split(separator: ".").map(String.init)

        for i in 0..<3 {
            let num1 = i < parts1.count ? (Int(parts1[i]) ?? 0) : 0
            let num2 = i < parts2.count ? (Int(parts2[i]) ?? 0) : 0
            if num1 > num2 { return 1 }
            if num1 < num2 { return -1 }
        }

        let v14 = parts1.count > 3 ? parts1[3] : nil
        let v24 = parts2.count > 3 ? parts2[3] : nil
        if v14 != v24 {
            if v14 == nil && v24 != "hotfix" { return 1 }
            if v14 == nil { return -1 }
            if v24 == nil { return v14 == "hotfix" ? 1 : -1 }
            if let v14, let v24 {
                return v14 > v24 ? 1 : -1
            }
        }
        return 0
    }

    /// Validates Venera source key (`^[a-zA-Z0-9_]+$`).
    public static func isValidSourceKey(_ key: String) -> Bool {
        !key.isEmpty && key.range(of: "^[a-zA-Z0-9_]+$", options: .regularExpression) != nil
    }

    /// Extracts the `class <Name> extends ComicSource` identifier from JS source code.
    public static func extractSourceClassName(from script: String) throws -> String {
        let normalized = script.replacingOccurrences(of: "\r\n", with: "\n")
        for rawLine in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("class "), trimmed.contains("extends ComicSource") else {
                continue
            }
            let afterClass = trimmed.dropFirst("class ".count)
            guard let extendsRange = afterClass.range(of: "extends ComicSource") else {
                continue
            }
            let candidate = afterClass[..<extendsRange.lowerBound]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !candidate.isEmpty {
                return candidate
            }
        }
        throw AppError.sourceParseError("Invalid Content: missing `class <Name> extends ComicSource` declaration")
    }

    // MARK: - Source Parsing & Registration

    /// Evaluates a Venera `.js` source script, registers it into `ComicSource.sources[key]`,
    /// parses its `ComicSourceDescriptor`, and runs `init()` if defined.
    public func parse(
        script: String,
        filePath: String,
        existingKeys: Set<String> = [],
        runInit: Bool = true
    ) async throws -> ComicSourceDescriptor {
        #if canImport(JavaScriptCore)
        let normalized = script.replacingOccurrences(of: "\r\n", with: "\n")
        let className = try Self.extractSourceClassName(from: normalized)
        let appVersion = engine.dependencies.environment.appVersion
        let currentBaseVersion = String(appVersion.split(separator: "-").first ?? Substring(appVersion))

        let sourceTag = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let singleStepJS = """
        (() => {
            \(normalized)
            return new \(className)();
        })();
        """

        let descriptor = try await engine.evaluate(
            singleStepJS,
            sourceURL: URL(string: "venera://src/\(sourceTag)/\(className).js")
        ) { value, context, _ in
            guard !value.isNull, !value.isUndefined, value.isObject else {
                throw AppError.sourceParseError("Failed to instantiate \(className)")
            }

            guard let name = ArrayBufferBridge.stringValue(value.forProperty("name")), !name.isEmpty else {
                throw AppError.sourceParseError("name is required")
            }
            guard let key = ArrayBufferBridge.stringValue(value.forProperty("key")), !key.isEmpty else {
                throw AppError.sourceParseError("key is required")
            }
            let version = ArrayBufferBridge.stringValue(value.forProperty("version")) ?? "1.0.0"
            let minAppVersion = ArrayBufferBridge.stringValue(value.forProperty("minAppVersion"))
            let url = ArrayBufferBridge.stringValue(value.forProperty("url")) ?? ""

            if let minAppVersion, !minAppVersion.isEmpty,
               Self.compareSemVer(minAppVersion, currentBaseVersion) > 0 {
                throw AppError.unsupportedMinAppVersion(required: minAppVersion, current: currentBaseVersion)
            }

            guard Self.isValidSourceKey(key) else {
                throw AppError.invalidSourceKey(key)
            }
            guard !existingKeys.contains(key) else {
                throw AppError.duplicateSourceKey(key)
            }

            // Register under ComicSource.sources[key] using lexical lookup (ComicSource is an ES6 class).
            let sourcesObj = context.evaluateScript("ComicSource.sources")
            sourcesObj?.setObject(value, forKeyedSubscript: key as NSString)

            // Install idempotent Network source-key attribution hook & register this script's unique tag.
            context.evaluateScript(Self.networkSourceHookJS)
            if let tagMap = context.evaluateScript("globalThis.__veneraSourceTagMap") {
                tagMap.setObject(key, forKeyedSubscript: sourceTag as NSString)
            }

            return try Self.buildDescriptor(
                from: value,
                key: key,
                name: name,
                version: version,
                minAppVersion: minAppVersion,
                url: url,
                filePath: filePath,
                context: context
            )
        }

        if runInit {
            try? await self.runInit(sourceKey: descriptor.key)
        }
        return descriptor
        #else
        throw AppError.jsInitializationFailed("JavaScriptCore is unavailable on this platform.")
        #endif
    }

    public func runInit(sourceKey: String) async throws {
        try await engine.evaluateVoid("""
        (() => {
            const key = \(Self.jsLiteral(sourceKey));
            globalThis.__veneraActiveSourceKey = key;
            try {
                const s = ComicSource.sources[key];
                if (s && typeof s.init === 'function') {
                    return s.init();
                }
            } finally {
                if (globalThis.__veneraActiveSourceKey === key) {
                    globalThis.__veneraActiveSourceKey = null;
                }
            }
        })();
        """)
    }

    public func unregisterSource(sourceKey: String) async {
        try? await engine.evaluateVoid("""
        (() => {
            const key = \(Self.jsLiteral(sourceKey));
            delete ComicSource.sources[key];
            if (globalThis.__veneraSourceTagMap) {
                for (const tag of Object.keys(globalThis.__veneraSourceTagMap)) {
                    if (globalThis.__veneraSourceTagMap[tag] === key) {
                        delete globalThis.__veneraSourceTagMap[tag];
                    }
                }
            }
        })();
        """)
    }

    public func clearAllSourcesInJS() async {
        try? await engine.evaluateVoid("""
        ComicSource.sources = {};
        if (globalThis.__veneraSourceTagMap) {
            globalThis.__veneraSourceTagMap = Object.create(null);
        }
        """)
    }

    private static let networkSourceHookJS = """
    (() => {
        if (!globalThis.__veneraSourceTagMap) {
            globalThis.__veneraSourceTagMap = Object.create(null);
        }
        if (globalThis.__veneraNetworkProxyHookInstalled || typeof Network === 'undefined' || !Network) {
            return;
        }
        globalThis.__veneraNetworkProxyHookInstalled = true;
        const detectSourceKey = () => {
            try {
                const stack = String((new Error()).stack || '');
                const regex = /venera:\\/\\/src\\/([a-zA-Z0-9]+)\\//g;
                let match;
                while ((match = regex.exec(stack)) !== null) {
                    const mapped = globalThis.__veneraSourceTagMap[match[1]];
                    if (mapped) {
                        return mapped;
                    }
                }
            } catch (_) {}
            return globalThis.__veneraActiveSourceKey || null;
        };
        const origSendRequest = Network.sendRequest.bind(Network);
        Network.sendRequest = async function(method, url, headers, data, extra) {
            const sourceKey = detectSourceKey();
            if (!sourceKey) {
                return origSendRequest(method, url, headers, data, extra);
            }
            const upperMethod = String(method || '').toUpperCase();
            let nextExtra = extra;
            if ((upperMethod === 'GET' || upperMethod === 'HEAD')
                && !nextExtra
                && data
                && typeof data === 'object'
                && !(data instanceof ArrayBuffer)
                && !ArrayBuffer.isView(data)) {
                nextExtra = Object.assign({}, data, { __veneraSourceKey: sourceKey });
            } else {
                nextExtra = Object.assign({}, nextExtra || {}, { __veneraSourceKey: sourceKey });
            }
            return origSendRequest(method, url, headers, data, nextExtra);
        };
        const origFetchBytes = Network.fetchBytes.bind(Network);
        Network.fetchBytes = async function(method, url, headers, data, extra) {
            const sourceKey = detectSourceKey();
            if (!sourceKey) {
                return origFetchBytes(method, url, headers, data, extra);
            }
            const nextExtra = Object.assign({}, extra || {}, { __veneraSourceKey: sourceKey });
            return origFetchBytes(method, url, headers, data, nextExtra);
        };
    })();
    """

    // MARK: - Account & Authentication

    public func login(sourceKey: String, account: String, password: String) async throws {
        let js = """
        ComicSource.sources[\(Self.jsLiteral(sourceKey))].account.login(
            \(Self.jsLiteral(account)),
            \(Self.jsLiteral(password))
        );
        """
        do {
            try await engine.evaluateVoid(js)
            try engine.dependencies.persistence.savePasswordCredentials(
                sourceKey: sourceKey,
                username: account,
                password: password
            )
        } catch let error as AppError {
            throw error
        } catch {
            throw AppError.authenticationFailed(error.localizedDescription)
        }
    }

    public func validateCookies(sourceKey: String, values: [String]) async throws -> Bool {
        let encodedValues = Self.jsArrayLiteral(values.map { Optional($0) })
        let js = """
        ComicSource.sources[\(Self.jsLiteral(sourceKey))].account.loginWithCookies.validate(\(encodedValues));
        """
        let json = try await engine.evaluateJSON(js)
        let valid = json.boolValue ?? false
        if valid {
            try engine.dependencies.persistence.markSessionLoggedIn(
                sourceKey: sourceKey,
                state: .loggedInWithCookies
            )
        }
        return valid
    }

    /// Imports cookies and `localStorage` submitted via the LAN QR companion page on tvOS,
    /// stores `_localStorage` in `${key}.data`, marks the account logged in, and calls
    /// `account.loginWithWebview.onLoginSuccess()` if present.
    public func importWebviewSession(
        sourceKey: String,
        payload: WebviewSessionImportPayload,
        fallbackURL: String? = nil
    ) async throws {
        let urlString = payload.targetURL ?? fallbackURL ?? "https://localhost"
        guard let targetURL = URL(string: urlString) else {
            throw AppError.invalidCookies("Invalid target URL '\(urlString)'")
        }

        var cookiesToStore = payload.cookies
        if cookiesToStore.isEmpty, let rawHeader = payload.rawCookieHeader, !rawHeader.isEmpty {
            let domain = targetURL.host ?? ""
            cookiesToStore = Self.parseCookieHeader(rawHeader, domain: domain)
        }
        if !cookiesToStore.isEmpty {
            engine.dependencies.cookieTransport.setCookies(cookiesToStore, for: targetURL)
        }

        let localStorageJSON = SendableJSON.object(payload.localStorage.mapValues { .string($0) })
        try engine.dependencies.persistence.saveData(
            sourceKey: sourceKey,
            dataKey: "_localStorage",
            value: localStorageJSON
        )
        try engine.dependencies.persistence.markSessionLoggedIn(
            sourceKey: sourceKey,
            state: .loggedInWithWebviewSession
        )

        let hookJS = """
        (() => {
            const s = ComicSource.sources[\(Self.jsLiteral(sourceKey))];
            if (s && s.account && s.account.loginWithWebview && typeof s.account.loginWithWebview.onLoginSuccess === 'function') {
                return s.account.loginWithWebview.onLoginSuccess();
            }
        })();
        """
        try await engine.evaluateVoid(hookJS)
    }

    @discardableResult
    public func reLogin(sourceKey: String) async throws -> Bool {
        guard let creds = engine.dependencies.persistence.savedPasswordCredentials(sourceKey: sourceKey) else {
            return false
        }
        try await login(sourceKey: sourceKey, account: creds.username, password: creds.password)
        return true
    }

    public func logout(sourceKey: String) async throws {
        try engine.dependencies.persistence.clearAccount(sourceKey: sourceKey)
        let js = """
        (() => {
            const s = ComicSource.sources[\(Self.jsLiteral(sourceKey))];
            if (s && s.account && typeof s.account.logout === 'function') {
                return s.account.logout();
            }
        })();
        """
        try await engine.evaluateVoid(js)
    }

    // MARK: - Explore

    public func loadExplorePage(
        sourceKey: String,
        pageIndex: Int,
        page: Int = 1,
        nextToken: String? = nil
    ) async throws -> ExplorePageContent {
        #if canImport(JavaScriptCore)
        let script = """
        (async () => {
            const s = ComicSource.sources[\(Self.jsLiteral(sourceKey))];
            if (!s || !s.explore || !s.explore[\(pageIndex)]) {
                throw new Error('Explore page not found at index \(pageIndex)');
            }
            const ep = s.explore[\(pageIndex)];
            const type = ep.type;
            let payload;
            if (type === 'singlePageWithMultiPart' || type === 'multiPartPage') {
                payload = await ep.load();
            } else if (type === 'multiPageComicList') {
                payload = typeof ep.load === 'function'
                    ? await ep.load(\(page))
                    : await ep.loadNext(\(Self.jsLiteral(nextToken)));
            } else if (type === 'mixed') {
                payload = await ep.load(\(page));
            } else {
                throw new Error('Unknown explore page type: ' + type);
            }
            return { type, payload };
        })();
        """

        return try await engine.evaluate(script) { wrapper, _, _ in
            let typeStr = ArrayBufferBridge.stringValue(wrapper.forProperty("type")) ?? ""
            guard let value = wrapper.forProperty("payload") else {
                throw AppError.invalidResponse("Explore page returned empty payload")
            }

            switch typeStr {
            case "singlePageWithMultiPart", "multiPartPage":
                if value.isArray {
                    let parts = ArrayBufferBridge.arrayElements(of: value).compactMap { item in
                        Self.parseExplorePart(from: item, sourceKey: sourceKey)
                    }
                    return .multiPart(parts)
                }
                if value.isObject {
                    var parts: [ExplorePart] = []
                    for (title, listVal) in ArrayBufferBridge.orderedEntries(of: value) {
                        let comics = ArrayBufferBridge.arrayElements(of: listVal).compactMap {
                            Self.parseComic(from: $0, sourceKey: sourceKey)
                        }
                        parts.append(ExplorePart(title: title, comics: comics, viewMore: nil))
                    }
                    return .multiPart(parts)
                }
                throw AppError.invalidResponse("Explore multiPart returned unexpected type")

            case "multiPageComicList":
                let comics = Self.parseComicList(from: value.forProperty("comics"), sourceKey: sourceKey)
                let maxPage = Self.intValue(value.forProperty("maxPage"))
                let next = ArrayBufferBridge.stringValue(value.forProperty("next"))
                return .comicList(
                    ComicPageResult(
                        comics: comics,
                        maxPage: maxPage,
                        nextToken: next,
                        currentPage: maxPage != nil ? page : nil
                    )
                )

            case "mixed":
                let maxPage = Self.intValue(value.forProperty("maxPage"))
                let dataElements = value.forProperty("data").map { ArrayBufferBridge.arrayElements(of: $0) } ?? []
                var items: [ExploreMixedItem] = []
                for element in dataElements {
                    if element.isArray {
                        let comics = Self.parseComicList(from: element, sourceKey: sourceKey)
                        items.append(.comics(comics))
                    } else if element.isObject, let part = Self.parseExplorePart(from: element, sourceKey: sourceKey) {
                        items.append(.part(part))
                    }
                }
                return .mixed(items: items, maxPage: maxPage)

            default:
                throw AppError.invalidResponse("Unsupported explore page type '\(typeStr)'")
            }
        }
        #else
        throw AppError.jsInitializationFailed("JavaScriptCore is unavailable on this platform.")
        #endif
    }

    // MARK: - Category & Ranking

    public func loadDynamicCategoryItems(sourceKey: String, partIndex: Int) async throws -> [CategoryItem] {
        #if canImport(JavaScriptCore)
        let js = """
        ComicSource.sources[\(Self.jsLiteral(sourceKey))].category.parts[\(partIndex)].loader();
        """
        return try await engine.evaluate(js) { value, _, _ in
            guard value.isArray else {
                throw AppError.invalidResponse("Dynamic category loader must return an Array")
            }
            return ArrayBufferBridge.arrayElements(of: value).compactMap { item in
                guard let label = ArrayBufferBridge.stringValue(item.forProperty("label")) else { return nil }
                let target = Self.parsePageJumpTarget(from: item.forProperty("target"), sourceKey: sourceKey)
                    ?? PageJumpTarget(sourceKey: sourceKey, action: .unknown)
                return CategoryItem(label: label, target: target)
            }
        }
        #else
        throw AppError.jsInitializationFailed("JavaScriptCore is unavailable on this platform.")
        #endif
    }

    public func loadCategoryOptions(
        sourceKey: String,
        category: String,
        param: String?
    ) async throws -> [CategoryOptionGroup] {
        #if canImport(JavaScriptCore)
        let js = """
        ComicSource.sources[\(Self.jsLiteral(sourceKey))].categoryComics.optionLoader(
            \(Self.jsLiteral(category)),
            \(Self.jsLiteral(param))
        );
        """
        return try await engine.evaluate(js) { value, _, _ in
            guard value.isArray else {
                throw AppError.invalidResponse("categoryComics.optionLoader must return an Array")
            }
            return Self.parseCategoryOptions(from: value)
        }
        #else
        throw AppError.jsInitializationFailed("JavaScriptCore is unavailable on this platform.")
        #endif
    }

    public func loadCategoryComics(
        sourceKey: String,
        category: String,
        param: String?,
        options: [String],
        page: Int
    ) async throws -> ComicPageResult {
        #if canImport(JavaScriptCore)
        let js = """
        ComicSource.sources[\(Self.jsLiteral(sourceKey))].categoryComics.load(
            \(Self.jsLiteral(category)),
            \(Self.jsLiteral(param)),
            \(Self.jsArrayLiteral(options.map { Optional($0) })),
            \(page)
        );
        """
        return try await engine.evaluate(js) { value, _, _ in
            Self.parseComicPageResult(from: value, sourceKey: sourceKey, currentPage: page)
        }
        #else
        throw AppError.jsInitializationFailed("JavaScriptCore is unavailable on this platform.")
        #endif
    }

    public func loadRankingComics(
        sourceKey: String,
        option: String,
        page: Int
    ) async throws -> ComicPageResult {
        #if canImport(JavaScriptCore)
        let js = """
        ComicSource.sources[\(Self.jsLiteral(sourceKey))].categoryComics.ranking.load(
            \(Self.jsLiteral(option)),
            \(page)
        );
        """
        return try await engine.evaluate(js) { value, _, _ in
            Self.parseComicPageResult(from: value, sourceKey: sourceKey, currentPage: page)
        }
        #else
        throw AppError.jsInitializationFailed("JavaScriptCore is unavailable on this platform.")
        #endif
    }

    public func loadRankingComicsNext(
        sourceKey: String,
        option: String,
        nextToken: String?
    ) async throws -> ComicPageResult {
        #if canImport(JavaScriptCore)
        let js = """
        ComicSource.sources[\(Self.jsLiteral(sourceKey))].categoryComics.ranking.loadWithNext(
            \(Self.jsLiteral(option)),
            \(Self.jsLiteral(nextToken))
        );
        """
        return try await engine.evaluate(js) { value, _, _ in
            Self.parseComicPageResult(from: value, sourceKey: sourceKey, currentPage: nil)
        }
        #else
        throw AppError.jsInitializationFailed("JavaScriptCore is unavailable on this platform.")
        #endif
    }

    // MARK: - Search

    public func search(
        sourceKey: String,
        keyword: String,
        options: [String?] = [],
        page: Int
    ) async throws -> ComicPageResult {
        #if canImport(JavaScriptCore)
        let js = """
        ComicSource.sources[\(Self.jsLiteral(sourceKey))].search.load(
            \(Self.jsLiteral(keyword)),
            \(Self.jsArrayLiteral(options)),
            \(page)
        );
        """
        return try await engine.evaluate(js) { value, _, _ in
            Self.parseComicPageResult(from: value, sourceKey: sourceKey, currentPage: page)
        }
        #else
        throw AppError.jsInitializationFailed("JavaScriptCore is unavailable on this platform.")
        #endif
    }

    public func search(
        sourceKey: String,
        keyword: String,
        options: [String],
        page: Int
    ) async throws -> ComicPageResult {
        try await search(sourceKey: sourceKey, keyword: keyword, options: options.map { Optional($0) }, page: page)
    }

    public func searchNext(
        sourceKey: String,
        keyword: String,
        options: [String?] = [],
        nextToken: String?
    ) async throws -> ComicPageResult {
        #if canImport(JavaScriptCore)
        let js = """
        ComicSource.sources[\(Self.jsLiteral(sourceKey))].search.loadNext(
            \(Self.jsLiteral(keyword)),
            \(Self.jsArrayLiteral(options)),
            \(Self.jsLiteral(nextToken))
        );
        """
        return try await engine.evaluate(js) { value, _, _ in
            Self.parseComicPageResult(from: value, sourceKey: sourceKey, currentPage: nil)
        }
        #else
        throw AppError.jsInitializationFailed("JavaScriptCore is unavailable on this platform.")
        #endif
    }

    public func searchNext(
        sourceKey: String,
        keyword: String,
        options: [String],
        nextToken: String?
    ) async throws -> ComicPageResult {
        try await searchNext(sourceKey: sourceKey, keyword: keyword, options: options.map { Optional($0) }, nextToken: nextToken)
    }

    public func onTagSuggestionSelected(
        sourceKey: String,
        namespace: String,
        tag: String
    ) async throws -> String {
        let js = """
        (() => {
            const s = ComicSource.sources[\(Self.jsLiteral(sourceKey))];
            if (s && s.search && typeof s.search.onTagSuggestionSelected === 'function') {
                return s.search.onTagSuggestionSelected(\(Self.jsLiteral(namespace)), \(Self.jsLiteral(tag)));
            }
            return \(Self.jsLiteral("\(namespace):\(tag)"));
        })();
        """
        let res = try await engine.evaluateJSON(js)
        return res.stringValue ?? "\(namespace):\(tag)"
    }

    // MARK: - Favorites (with retryZone auto re-login on "Login expired")

    public func loadFavoriteFolders(
        sourceKey: String,
        comicId: String? = nil
    ) async throws -> FavoriteFoldersResult {
        #if canImport(JavaScriptCore)
        return try await withFavoriteRetry(sourceKey: sourceKey) { [self] in
            let js = """
            ComicSource.sources[\(Self.jsLiteral(sourceKey))].favorites.loadFolders(\(Self.jsLiteral(comicId)));
            """
            return try await self.engine.evaluate(js) { value, _, _ in
                guard value.isObject else {
                    throw AppError.invalidResponse("favorites.loadFolders returned non-object")
                }
                var folders: [FavoriteFolder] = []
                if let foldersVal = value.forProperty("folders"), foldersVal.isObject {
                    for (folderID, folderNameVal) in ArrayBufferBridge.orderedEntries(of: foldersVal) {
                        let name = ArrayBufferBridge.stringValue(folderNameVal) ?? folderID
                        folders.append(FavoriteFolder(id: folderID, name: name, sourceKey: sourceKey))
                    }
                }
                let favoritedIDs: [String] = value.forProperty("favorited").map { arr in
                    ArrayBufferBridge.arrayElements(of: arr).compactMap { ArrayBufferBridge.stringValue($0) }
                } ?? []
                return FavoriteFoldersResult(folders: folders, favoritedFolderIDs: favoritedIDs)
            }
        }
        #else
        throw AppError.jsInitializationFailed("JavaScriptCore is unavailable on this platform.")
        #endif
    }

    public func loadFavoriteComics(
        sourceKey: String,
        page: Int,
        folderId: String? = nil
    ) async throws -> ComicPageResult {
        #if canImport(JavaScriptCore)
        return try await withFavoriteRetry(sourceKey: sourceKey) { [self] in
            let js = """
            ComicSource.sources[\(Self.jsLiteral(sourceKey))].favorites.loadComics(
                \(page),
                \(Self.jsLiteral(folderId))
            );
            """
            return try await self.engine.evaluate(js) { value, _, _ in
                Self.parseComicPageResult(from: value, sourceKey: sourceKey, currentPage: page)
            }
        }
        #else
        throw AppError.jsInitializationFailed("JavaScriptCore is unavailable on this platform.")
        #endif
    }

    public func loadFavoriteComicsNext(
        sourceKey: String,
        nextToken: String?,
        folderId: String? = nil
    ) async throws -> ComicPageResult {
        #if canImport(JavaScriptCore)
        return try await withFavoriteRetry(sourceKey: sourceKey) { [self] in
            let js = """
            ComicSource.sources[\(Self.jsLiteral(sourceKey))].favorites.loadNext(
                \(Self.jsLiteral(nextToken)),
                \(Self.jsLiteral(folderId))
            );
            """
            return try await self.engine.evaluate(js) { value, _, _ in
                Self.parseComicPageResult(from: value, sourceKey: sourceKey, currentPage: nil)
            }
        }
        #else
        throw AppError.jsInitializationFailed("JavaScriptCore is unavailable on this platform.")
        #endif
    }

    public func addOrDeleteFavorite(
        sourceKey: String,
        comicId: String,
        folderId: String,
        isAdding: Bool,
        favoriteId: String? = nil
    ) async throws {
        try await withFavoriteRetry(sourceKey: sourceKey) { [self] in
            let js = """
            ComicSource.sources[\(Self.jsLiteral(sourceKey))].favorites.addOrDelFavorite(
                \(Self.jsLiteral(comicId)),
                \(Self.jsLiteral(folderId)),
                \(isAdding ? "true" : "false"),
                \(Self.jsLiteral(favoriteId))
            );
            """
            try await self.engine.evaluateVoid(js)
        }
    }

    public func addFavoriteFolder(sourceKey: String, name: String) async throws {
        try await withFavoriteRetry(sourceKey: sourceKey) { [self] in
            let js = """
            ComicSource.sources[\(Self.jsLiteral(sourceKey))].favorites.addFolder(\(Self.jsLiteral(name)));
            """
            try await self.engine.evaluateVoid(js)
        }
    }

    public func deleteFavoriteFolder(sourceKey: String, folderId: String) async throws {
        try await withFavoriteRetry(sourceKey: sourceKey) { [self] in
            let js = """
            ComicSource.sources[\(Self.jsLiteral(sourceKey))].favorites.deleteFolder(\(Self.jsLiteral(folderId)));
            """
            try await self.engine.evaluateVoid(js)
        }
    }

    // MARK: - Comic Details, Chapters, Images

    public func loadComicInfo(sourceKey: String, comicId: String) async throws -> ComicDetails {
        #if canImport(JavaScriptCore)
        let js = """
        ComicSource.sources[\(Self.jsLiteral(sourceKey))].comic.loadInfo(\(Self.jsLiteral(comicId)));
        """
        return try await engine.evaluate(js) { value, _, _ in
            guard value.isObject else {
                throw AppError.invalidResponse("comic.loadInfo returned invalid data")
            }
            return try Self.parseComicDetails(from: value, comicId: comicId, sourceKey: sourceKey)
        }
        #else
        throw AppError.jsInitializationFailed("JavaScriptCore is unavailable on this platform.")
        #endif
    }

    public func loadThumbnails(
        sourceKey: String,
        comicId: String,
        nextToken: String? = nil
    ) async throws -> (thumbnails: [String], nextToken: String?) {
        #if canImport(JavaScriptCore)
        let js = """
        ComicSource.sources[\(Self.jsLiteral(sourceKey))].comic.loadThumbnails(
            \(Self.jsLiteral(comicId)),
            \(Self.jsLiteral(nextToken))
        );
        """
        return try await engine.evaluate(js) { value, _, _ in
            let thumbs = value.forProperty("thumbnails").map { arr in
                ArrayBufferBridge.arrayElements(of: arr).compactMap { ArrayBufferBridge.stringValue($0) }
            } ?? []
            let next = ArrayBufferBridge.stringValue(value.forProperty("next"))
            return (thumbnails: thumbs, nextToken: next)
        }
        #else
        throw AppError.jsInitializationFailed("JavaScriptCore is unavailable on this platform.")
        #endif
    }

    public func loadEpisodePages(
        sourceKey: String,
        comicId: String,
        episodeId: String?
    ) async throws -> [String] {
        #if canImport(JavaScriptCore)
        let js = """
        ComicSource.sources[\(Self.jsLiteral(sourceKey))].comic.loadEp(
            \(Self.jsLiteral(comicId)),
            \(Self.jsLiteral(episodeId))
        );
        """
        return try await engine.evaluate(js) { value, _, _ in
            guard let imagesVal = value.forProperty("images"), imagesVal.isArray else {
                throw AppError.invalidResponse("comic.loadEp missing images array")
            }
            return ArrayBufferBridge.arrayElements(of: imagesVal).compactMap {
                ArrayBufferBridge.stringValue($0)
            }
        }
        #else
        throw AppError.jsInitializationFailed("JavaScriptCore is unavailable on this platform.")
        #endif
    }

    public func getImageLoadingConfig(
        sourceKey: String,
        imageKey: String,
        comicId: String,
        episodeId: String?
    ) async throws -> ImageLoadingConfig {
        #if canImport(JavaScriptCore)
        let js = """
        (() => {
            const s = ComicSource.sources[\(Self.jsLiteral(sourceKey))];
            if (!s || !s.comic || typeof s.comic.onImageLoad !== 'function') {
                return {};
            }
            return s.comic.onImageLoad(
                \(Self.jsLiteral(imageKey)),
                \(Self.jsLiteral(comicId)),
                \(Self.jsLiteral(episodeId))
            );
        })();
        """
        return try await engine.evaluate(js) { value, _, registrar in
            JSEngine.parseImageLoadingConfig(from: value, registrar: registrar, allowModifyAndFailHooks: true)
                ?? ImageLoadingConfig()
        }
        #else
        throw AppError.jsInitializationFailed("JavaScriptCore is unavailable on this platform.")
        #endif
    }

    public func getThumbnailLoadingConfig(
        sourceKey: String,
        imageKey: String
    ) async throws -> ImageLoadingConfig {
        #if canImport(JavaScriptCore)
        let js = """
        (() => {
            const s = ComicSource.sources[\(Self.jsLiteral(sourceKey))];
            if (!s || !s.comic || typeof s.comic.onThumbnailLoad !== 'function') {
                return {};
            }
            return s.comic.onThumbnailLoad(\(Self.jsLiteral(imageKey)));
        })();
        """
        return try await engine.evaluate(js) { value, _, registrar in
            guard value.isObject else {
                throw AppError.invalidResponse("onThumbnailLoad returned invalid data")
            }
            return JSEngine.parseImageLoadingConfig(from: value, registrar: registrar, allowModifyAndFailHooks: false)
                ?? ImageLoadingConfig()
        }
        #else
        throw AppError.jsInitializationFailed("JavaScriptCore is unavailable on this platform.")
        #endif
    }

    // MARK: - Comments & Interactions

    public func loadComments(
        sourceKey: String,
        comicId: String,
        subId: String?,
        page: Int,
        replyTo: String? = nil
    ) async throws -> CommentPageResult {
        #if canImport(JavaScriptCore)
        let js = """
        ComicSource.sources[\(Self.jsLiteral(sourceKey))].comic.loadComments(
            \(Self.jsLiteral(comicId)),
            \(Self.jsLiteral(subId)),
            \(page),
            \(Self.jsLiteral(replyTo))
        );
        """
        return try await engine.evaluate(js) { value, _, _ in
            Self.parseCommentPageResult(from: value)
        }
        #else
        throw AppError.jsInitializationFailed("JavaScriptCore is unavailable on this platform.")
        #endif
    }

    public func sendComment(
        sourceKey: String,
        comicId: String,
        subId: String?,
        content: String,
        replyTo: String? = nil
    ) async throws {
        try await withLoginExpiredRetry(sourceKey: sourceKey) { [self] in
            let js = """
            ComicSource.sources[\(Self.jsLiteral(sourceKey))].comic.sendComment(
                \(Self.jsLiteral(comicId)),
                \(Self.jsLiteral(subId)),
                \(Self.jsLiteral(content)),
                \(Self.jsLiteral(replyTo))
            );
            """
            try await self.engine.evaluateVoid(js)
        }
    }

    public func loadChapterComments(
        sourceKey: String,
        comicId: String,
        episodeId: String,
        page: Int,
        replyTo: String? = nil
    ) async throws -> CommentPageResult {
        #if canImport(JavaScriptCore)
        let js = """
        ComicSource.sources[\(Self.jsLiteral(sourceKey))].comic.loadChapterComments(
            \(Self.jsLiteral(comicId)),
            \(Self.jsLiteral(episodeId)),
            \(page),
            \(Self.jsLiteral(replyTo))
        );
        """
        return try await engine.evaluate(js) { value, _, _ in
            Self.parseCommentPageResult(from: value)
        }
        #else
        throw AppError.jsInitializationFailed("JavaScriptCore is unavailable on this platform.")
        #endif
    }

    public func sendChapterComment(
        sourceKey: String,
        comicId: String,
        episodeId: String,
        content: String,
        replyTo: String? = nil
    ) async throws {
        try await withLoginExpiredRetry(sourceKey: sourceKey) { [self] in
            let js = """
            ComicSource.sources[\(Self.jsLiteral(sourceKey))].comic.sendChapterComment(
                \(Self.jsLiteral(comicId)),
                \(Self.jsLiteral(episodeId)),
                \(Self.jsLiteral(content)),
                \(Self.jsLiteral(replyTo))
            );
            """
            try await self.engine.evaluateVoid(js)
        }
    }

    public func likeComic(sourceKey: String, comicId: String, isLiking: Bool) async throws {
        let js = """
        ComicSource.sources[\(Self.jsLiteral(sourceKey))].comic.likeComic(
            \(Self.jsLiteral(comicId)),
            \(isLiking ? "true" : "false")
        );
        """
        try await engine.evaluateVoid(js)
    }

    public func likeComment(
        sourceKey: String,
        comicId: String,
        subId: String?,
        commentId: String,
        isLiking: Bool
    ) async throws -> Int? {
        let js = """
        ComicSource.sources[\(Self.jsLiteral(sourceKey))].comic.likeComment(
            \(Self.jsLiteral(comicId)),
            \(Self.jsLiteral(subId)),
            \(Self.jsLiteral(commentId)),
            \(isLiking ? "true" : "false")
        );
        """
        let res = try await engine.evaluateJSON(js)
        return res.intValue
    }

    public func voteComment(
        sourceKey: String,
        comicId: String,
        subId: String?,
        commentId: String,
        isUp: Bool,
        isCancel: Bool
    ) async throws -> Int? {
        let js = """
        ComicSource.sources[\(Self.jsLiteral(sourceKey))].comic.voteComment(
            \(Self.jsLiteral(comicId)),
            \(Self.jsLiteral(subId)),
            \(Self.jsLiteral(commentId)),
            \(isUp ? "true" : "false"),
            \(isCancel ? "true" : "false")
        );
        """
        let res = try await engine.evaluateJSON(js)
        return res.intValue
    }

    /// Submits a comic rating (`0...10`, where `1 = 0.5 star`).
    public func starRating(sourceKey: String, comicId: String, rating: Int) async throws {
        let js = """
        ComicSource.sources[\(Self.jsLiteral(sourceKey))].comic.starRating(
            \(Self.jsLiteral(comicId)),
            \(rating)
        );
        """
        try await engine.evaluateVoid(js)
    }

    public func onClickTag(
        sourceKey: String,
        namespace: String,
        tag: String
    ) async throws -> PageJumpTarget? {
        #if canImport(JavaScriptCore)
        let js = """
        (() => {
            const s = ComicSource.sources[\(Self.jsLiteral(sourceKey))];
            if (!s || !s.comic || typeof s.comic.onClickTag !== 'function') {
                return null;
            }
            return s.comic.onClickTag(\(Self.jsLiteral(namespace)), \(Self.jsLiteral(tag)));
        })();
        """
        return try await engine.evaluate(js) { value, _, _ in
            Self.parsePageJumpTarget(from: value, sourceKey: sourceKey)
        }
        #else
        throw AppError.jsInitializationFailed("JavaScriptCore is unavailable on this platform.")
        #endif
    }

    public func linkToID(sourceKey: String, url: String) async throws -> String? {
        let js = """
        (() => {
            const s = ComicSource.sources[\(Self.jsLiteral(sourceKey))];
            if (!s || !s.comic || !s.comic.link || typeof s.comic.link.linkToId !== 'function') {
                return null;
            }
            return s.comic.link.linkToId(\(Self.jsLiteral(url)));
        })();
        """
        let res = try await engine.evaluateJSON(js)
        return res.stringValue
    }

    // MARK: - Settings

    public func getDynamicSettings(sourceKey: String) async throws -> [SourceSettingItem] {
        #if canImport(JavaScriptCore)
        let js = "ComicSource.sources[\(Self.jsLiteral(sourceKey))].settings;"
        return try await engine.evaluate(js) { value, _, _ in
            Self.parseSettings(from: value)
        }
        #else
        throw AppError.jsInitializationFailed("JavaScriptCore is unavailable on this platform.")
        #endif
    }

    public func invokeSettingCallback(sourceKey: String, settingKey: String) async throws {
        let js = """
        (() => {
            const s = ComicSource.sources[\(Self.jsLiteral(sourceKey))];
            if (!s || !s.settings || !s.settings[\(Self.jsLiteral(settingKey))] ||
                typeof s.settings[\(Self.jsLiteral(settingKey))].callback !== 'function') {
                throw new Error('Setting callback not found: ' + \(Self.jsLiteral(settingKey)));
            }
            return s.settings[\(Self.jsLiteral(settingKey))].callback();
        })();
        """
        try await engine.evaluateVoid(js)
    }

    // MARK: - RetryZone Helpers

    private func withFavoriteRetry<T: Sendable>(
        sourceKey: String,
        operation: @Sendable () async throws -> T
    ) async throws -> T {
        guard engine.dependencies.persistence.isLoggedIn(sourceKey: sourceKey) else {
            throw AppError.notLoggedIn(sourceKey: sourceKey)
        }
        return try await withLoginExpiredRetry(sourceKey: sourceKey, operation: operation)
    }

    private func withLoginExpiredRetry<T: Sendable>(
        sourceKey: String,
        operation: @Sendable () async throws -> T
    ) async throws -> T {
        do {
            return try await operation()
        } catch {
            let isExpired: Bool
            if let appErr = error as? AppError {
                isExpired = appErr.isLoginExpired
            } else {
                isExpired = error.localizedDescription.localizedCaseInsensitiveContains("login expired")
            }
            guard isExpired else {
                throw error
            }
            let relogged: Bool
            do {
                relogged = try await reLogin(sourceKey: sourceKey)
            } catch {
                throw AppError.reLoginFailed(sourceKey: sourceKey, reason: error.localizedDescription)
            }
            guard relogged else {
                throw AppError.reLoginFailed(
                    sourceKey: sourceKey,
                    reason: "No saved password credentials available for automatic re-login"
                )
            }
            return try await operation()
        }
    }

    // MARK: - JSON / Cookie Helpers

    static func jsLiteral(_ string: String?) -> String {
        guard let string else { return "null" }
        if let data = try? JSONSerialization.data(withJSONObject: [string], options: []),
           let encoded = String(data: data, encoding: .utf8),
           encoded.count >= 2 {
            return String(encoded.dropFirst().dropLast())
        }
        return "null"
    }

    static func jsArrayLiteral(_ strings: [String?]) -> String {
        let items = strings.map { jsLiteral($0) }
        return "[\(items.joined(separator: ","))]"
    }

    static func parseCookieHeader(_ header: String, domain: String) -> [StoredCookie] {
        header.split(separator: ";").compactMap { rawPair in
            let trimmed = rawPair.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let eq = trimmed.firstIndex(of: "=") else { return nil }
            let name = String(trimmed[..<eq]).trimmingCharacters(in: .whitespaces)
            let value = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { return nil }
            return StoredCookie(name: name, value: value, domain: domain)
        }
    }
}

#if canImport(JavaScriptCore)
// MARK: - JavaScriptCore Object Parsing

private extension ComicSourceParser {
    static func exists(_ obj: JSValue?, property: String) -> Bool {
        guard let obj, !obj.isNull, !obj.isUndefined, let val = obj.forProperty(property) else {
            return false
        }
        return !val.isNull && !val.isUndefined
    }
}

// WP-01: internal visibility lets the boundary-safety tests exercise the hardened
// conversion directly; no public API is changed.
extension ComicSourceParser {
    static func intValue(_ val: JSValue?) -> Int? {
        guard let val, !val.isNull, !val.isUndefined else { return nil }
        if val.isNumber {
            return JSNumericConversion.intTruncating(from: val.toDouble())
        }
        if val.isString, let parsed = Int(val.toString()) {
            return parsed
        }
        return nil
    }

    /// Parses counts such as `12`, `1.2万`, `3k`. Lives in this internal extension
    /// (rather than the private parsing helpers below) so boundary tests can assert
    /// the overflow behaviour directly. Returns `nil` for anything that is not a
    /// finite, in-range count.
    static func parseScaledNumber(_ raw: String, unit: String? = nil) -> Int? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: "")
            .lowercased()
        var multiplier = 1.0
        if let unit = unit?.lowercased() {
            if unit == "万" || unit == "w" {
                multiplier = 10_000.0
            } else if unit == "k" {
                multiplier = 1_000.0
            }
        } else if cleaned.hasSuffix("万") {
            multiplier = 10_000.0
            cleaned.removeLast()
        } else if cleaned.hasSuffix("w") {
            multiplier = 10_000.0
            cleaned.removeLast()
        } else if cleaned.hasSuffix("k") {
            multiplier = 1_000.0
            cleaned.removeLast()
        }
        guard let base = Double(cleaned), base.isFinite else { return nil }
        // `base * multiplier` can overflow to infinity even when `base` is finite
        // (e.g. a plugin reporting "1e300万"), and `Int(_:)` would trap there.
        // An out-of-range like/comment count is meaningless, so report nil instead of
        // clamping to Int.max and rendering 9.2e18 in the UI.
        let scaled = (base * multiplier).rounded()
        return Int(exactly: scaled)
    }
}

private extension ComicSourceParser {
    static func doubleValue(_ val: JSValue?) -> Double? {
        guard let val, !val.isNull, !val.isUndefined else { return nil }
        if val.isNumber {
            let num = val.toDouble()
            return num.isFinite ? num : nil
        }
        if val.isString {
            return Double(val.toString())
        }
        return nil
    }

    static func boolValue(_ val: JSValue?) -> Bool? {
        guard let val, !val.isNull, !val.isUndefined else { return nil }
        if val.isBoolean {
            return val.toBool()
        }
        return nil
    }

    static func buildDescriptor(
        from src: JSValue,
        key: String,
        name: String,
        version: String,
        minAppVersion: String?,
        url: String,
        filePath: String,
        context: JSContext
    ) throws -> ComicSourceDescriptor {
        let account = parseAccountConfig(from: src.forProperty("account"), sourceKey: key)
        let favorites = parseFavoriteConfig(from: src.forProperty("favorites"), sourceKey: key, title: name)
        let explorePages = try parseExplorePages(from: src.forProperty("explore"), sourceKey: key)
        let category = parseCategoryPageData(from: src.forProperty("category"), sourceKey: key)

        let categoryComicsVal = src.forProperty("categoryComics")
        let hasCategoryComics = categoryComicsVal != nil && !categoryComicsVal!.isNull && !categoryComicsVal!.isUndefined
        let categoryOptions = hasCategoryComics
            ? parseCategoryOptions(from: categoryComicsVal?.forProperty("optionList"))
            : []
        let hasDynamicCategoryOptions = exists(categoryComicsVal, property: "optionLoader")
        let ranking = hasCategoryComics ? parseRankingDescriptor(from: categoryComicsVal?.forProperty("ranking")) : nil

        let searchVal = src.forProperty("search")
        let search = parseSearchDescriptor(from: searchVal)
        let settings = parseSettings(from: src.forProperty("settings"))
        let translations = parseTranslations(from: src.forProperty("translation"))

        let comicVal = src.forProperty("comic")
        let idMatcherPattern = ArrayBufferBridge.stringValue(comicVal?.forProperty("idMatch"))
        let linkHandler = parseLinkHandler(from: comicVal?.forProperty("link"))

        return ComicSourceDescriptor(
            key: key,
            name: name,
            version: version,
            minAppVersion: minAppVersion,
            url: url,
            filePath: filePath,
            isEnabled: true,
            account: account,
            favorites: favorites,
            explorePages: explorePages,
            category: category,
            hasCategoryComics: hasCategoryComics,
            categoryOptions: categoryOptions,
            hasDynamicCategoryOptions: hasDynamicCategoryOptions,
            ranking: ranking,
            search: search,
            settings: settings,
            translations: translations,
            idMatcherPattern: idMatcherPattern,
            linkHandler: linkHandler,
            supportsComments: exists(comicVal, property: "loadComments"),
            supportsSendComment: exists(comicVal, property: "sendComment"),
            supportsChapterComments: exists(comicVal, property: "loadChapterComments"),
            supportsSendChapterComment: exists(comicVal, property: "sendChapterComment"),
            supportsLikeComic: exists(comicVal, property: "likeComic"),
            supportsLikeComment: exists(comicVal, property: "likeComment"),
            supportsVoteComment: exists(comicVal, property: "voteComment"),
            supportsStarRating: exists(comicVal, property: "starRating"),
            supportsThumbnailsLoader: exists(comicVal, property: "loadThumbnails"),
            enableTagsSuggestions: boolValue(searchVal?.forProperty("enableTagsSuggestions")) ?? false,
            enableTagsTranslate: boolValue(comicVal?.forProperty("enableTagsTranslate")) ?? false
        )
    }

    static func parseAccountConfig(from accountVal: JSValue?, sourceKey: String) -> AccountConfigDescriptor? {
        guard let accountVal, !accountVal.isNull, !accountVal.isUndefined, accountVal.isObject else {
            return nil
        }
        let supportsPassword = exists(accountVal, property: "login")
        let webviewVal = accountVal.forProperty("loginWithWebview")
        let loginWebsite = ArrayBufferBridge.stringValue(webviewVal?.forProperty("url"))
        let hasWebviewHook = exists(webviewVal, property: "onLoginSuccess")
        let registerWebsite = ArrayBufferBridge.stringValue(accountVal.forProperty("registerWebsite"))

        let cookiesVal = accountVal.forProperty("loginWithCookies")
        let cookieFields: [String]? = cookiesVal?.forProperty("fields").flatMap { arr in
            guard arr.isArray else { return nil }
            return ArrayBufferBridge.arrayElements(of: arr).compactMap { ArrayBufferBridge.stringValue($0) }
        }
        let supportsCookieValidation = exists(cookiesVal, property: "validate")
        let supportsLogout = exists(accountVal, property: "logout")

        return AccountConfigDescriptor(
            sourceKey: sourceKey,
            supportsPasswordLogin: supportsPassword,
            loginWebsite: loginWebsite,
            registerWebsite: registerWebsite,
            cookieFields: cookieFields,
            supportsCookieValidation: supportsCookieValidation,
            supportsLogout: supportsLogout,
            hasWebviewLoginSuccessHook: hasWebviewHook
        )
    }

    static func parseFavoriteConfig(from favVal: JSValue?, sourceKey: String, title: String) -> FavoriteConfig? {
        guard let favVal, !favVal.isNull, !favVal.isUndefined, favVal.isObject else {
            return nil
        }
        let multiFolder = boolValue(favVal.forProperty("multiFolder")) ?? false
        let hasLoadComics = exists(favVal, property: "loadComics")
        let hasLoadNext = exists(favVal, property: "loadNext")
        return FavoriteConfig(
            sourceKey: sourceKey,
            title: title,
            multiFolder: multiFolder,
            supportsAddFolder: multiFolder && exists(favVal, property: "addFolder"),
            supportsDeleteFolder: multiFolder && exists(favVal, property: "deleteFolder"),
            supportsAddOrRemove: exists(favVal, property: "addOrDelFavorite"),
            usesNextToken: !hasLoadComics && hasLoadNext,
            allFavoritesId: ArrayBufferBridge.stringValue(favVal.forProperty("allFavoritesId")),
            isOldToNewSort: boolValue(favVal.forProperty("isOldToNewSort")),
            singleFolderForSingleComic: boolValue(favVal.forProperty("singleFolderForSingleComic")) ?? false
        )
    }

    static func parseExplorePages(from exploreVal: JSValue?, sourceKey: String) throws -> [ExplorePageDescriptor] {
        guard let exploreVal, !exploreVal.isNull, !exploreVal.isUndefined, exploreVal.isArray else {
            return []
        }
        var pages: [ExplorePageDescriptor] = []
        for (index, item) in ArrayBufferBridge.arrayElements(of: exploreVal).enumerated() {
            let title = ArrayBufferBridge.stringValue(item.forProperty("title")) ?? ""
            let typeStr = ArrayBufferBridge.stringValue(item.forProperty("type")) ?? ""
            let pageType: ExplorePageType
            switch typeStr {
            case "singlePageWithMultiPart", "multiPartPage":
                pageType = .singlePageWithMultiPart
            case "multiPageComicList":
                pageType = .multiPageComicList
            case "mixed":
                pageType = .mixed
            case "override":
                pageType = .override
            default:
                throw AppError.sourceParseError("Unknown explore page type '\(typeStr)'")
            }
            let usesNextToken = (pageType == .multiPageComicList) && !exists(item, property: "load") && exists(item, property: "loadNext")
            pages.append(
                ExplorePageDescriptor(
                    sourceKey: sourceKey,
                    index: index,
                    title: title,
                    type: pageType,
                    usesNextToken: usesNextToken
                )
            )
        }
        return pages
    }

    static func parseCategoryPageData(from catVal: JSValue?, sourceKey: String) -> CategoryPageData? {
        guard let catVal, !catVal.isNull, !catVal.isUndefined,
              let title = ArrayBufferBridge.stringValue(catVal.forProperty("title")) else {
            return nil
        }
        let enableRankingPage = boolValue(catVal.forProperty("enableRankingPage")) ?? false
        let rawParts = catVal.forProperty("parts").map { ArrayBufferBridge.arrayElements(of: $0) } ?? []
        var parts: [CategoryPart] = []

        for partVal in rawParts {
            let partName = ArrayBufferBridge.stringValue(partVal.forProperty("name")) ?? ""
            let partTypeStr = ArrayBufferBridge.stringValue(partVal.forProperty("type")) ?? "fixed"
            let partType = CategoryPartType(rawValue: partTypeStr) ?? .fixed
            let randomNumber = intValue(partVal.forProperty("randomNumber"))

            let categoriesVal = partVal.forProperty("categories")
            let hasCategoriesArray = categoriesVal != nil && !categoriesVal!.isNull && !categoriesVal!.isUndefined
            if hasCategoriesArray && !(categoriesVal!.isArray) {
                continue
            }

            let categoryElements = categoriesVal.map { ArrayBufferBridge.arrayElements(of: $0) } ?? []
            if partType == .dynamic && !hasCategoriesArray {
                parts.append(CategoryPart(title: partName, type: .dynamic, items: [], randomNumber: nil))
                continue
            }

            if let first = categoryElements.first, first.isObject, !first.isString {
                // Modern format: [{ label, target }]
                let items: [CategoryItem] = categoryElements.compactMap { elem in
                    guard let label = ArrayBufferBridge.stringValue(elem.forProperty("label")) else { return nil }
                    let target = parsePageJumpTarget(from: elem.forProperty("target"), sourceKey: sourceKey)
                        ?? PageJumpTarget(sourceKey: sourceKey, action: .unknown)
                    return CategoryItem(label: label, target: target)
                }
                if !items.isEmpty {
                    parts.append(CategoryPart(title: partName, type: partType, items: items, randomNumber: randomNumber))
                }
            } else {
                // Legacy format: categories: [string], itemType, categoryParams, groupParam
                let tags = categoryElements.compactMap { ArrayBufferBridge.stringValue($0) }
                let itemType = ArrayBufferBridge.stringValue(partVal.forProperty("itemType")) ?? "category"
                let groupParam = ArrayBufferBridge.stringValue(partVal.forProperty("groupParam"))
                let categoryParams: [String]? = partVal.forProperty("categoryParams").flatMap { arr in
                    guard arr.isArray else { return nil }
                    return ArrayBufferBridge.arrayElements(of: arr).compactMap { ArrayBufferBridge.stringValue($0) }
                }

                var items: [CategoryItem] = []
                for (idx, tag) in tags.enumerated() {
                    let target: PageJumpTarget
                    switch itemType {
                    case "category":
                        let param = groupParam ?? (categoryParams != nil && idx < categoryParams!.count ? categoryParams![idx] : nil)
                        target = PageJumpTarget(sourceKey: sourceKey, action: .category, category: tag, param: param)
                    case "search":
                        target = PageJumpTarget(sourceKey: sourceKey, action: .search, keyword: tag)
                    case "search_with_namespace":
                        target = PageJumpTarget(sourceKey: sourceKey, action: .search, keyword: "\(partName):\(tag)")
                    default:
                        target = PageJumpTarget(sourceKey: sourceKey, action: .unknown)
                    }
                    items.append(CategoryItem(label: tag, target: target))
                }
                if !items.isEmpty {
                    parts.append(CategoryPart(title: partName, type: partType, items: items, randomNumber: randomNumber))
                }
            }
        }

        return CategoryPageData(
            sourceKey: sourceKey,
            title: title,
            key: title,
            parts: parts,
            enableRankingPage: enableRankingPage
        )
    }

    static func parseCategoryOptions(from optionListVal: JSValue?) -> [CategoryOptionGroup] {
        guard let optionListVal, optionListVal.isArray else { return [] }
        return ArrayBufferBridge.arrayElements(of: optionListVal).compactMap { element in
            guard element.isObject else { return nil }
            let label = ArrayBufferBridge.stringValue(element.forProperty("label")) ?? ""
            let options = element.forProperty("options").map { arr in
                ArrayBufferBridge.arrayElements(of: arr)
                    .compactMap { ArrayBufferBridge.stringValue($0) }
                    .compactMap { FilterOptionItem.parseOptionString($0) }
            } ?? []
            let notShowWhen = element.forProperty("notShowWhen").map { arr in
                ArrayBufferBridge.arrayElements(of: arr).compactMap { ArrayBufferBridge.stringValue($0) }
            } ?? []
            let showWhen: [String]? = element.forProperty("showWhen").flatMap { arr in
                guard arr.isArray else { return nil }
                return ArrayBufferBridge.arrayElements(of: arr).compactMap { ArrayBufferBridge.stringValue($0) }
            }
            return CategoryOptionGroup(label: label, options: options, notShowWhen: notShowWhen, showWhen: showWhen)
        }
    }

    static func parseRankingDescriptor(from rankingVal: JSValue?) -> RankingDescriptor? {
        guard let rankingVal, !rankingVal.isNull, !rankingVal.isUndefined, rankingVal.isObject else {
            return nil
        }
        let options = rankingVal.forProperty("options").map { arr in
            ArrayBufferBridge.arrayElements(of: arr)
                .compactMap { ArrayBufferBridge.stringValue($0) }
                .compactMap { FilterOptionItem.parseOptionString($0) }
        } ?? []
        let usesNext = !exists(rankingVal, property: "load") && exists(rankingVal, property: "loadWithNext")
        return RankingDescriptor(options: options, usesNextToken: usesNext)
    }

    static func parseSearchDescriptor(from searchVal: JSValue?) -> SearchSourceDescriptor? {
        guard let searchVal, !searchVal.isNull, !searchVal.isUndefined, searchVal.isObject else {
            return nil
        }
        let optionGroups: [SearchOptionGroup] = searchVal.forProperty("optionList").map { list in
            ArrayBufferBridge.arrayElements(of: list).compactMap { element in
                guard element.isObject else { return nil }
                let label = ArrayBufferBridge.stringValue(element.forProperty("label")) ?? ""
                let typeStr = ArrayBufferBridge.stringValue(element.forProperty("type")) ?? "select"
                let optionType = SearchOptionType(rawValue: typeStr) ?? .select
                let items = element.forProperty("options").map { arr in
                    ArrayBufferBridge.arrayElements(of: arr)
                        .compactMap { ArrayBufferBridge.stringValue($0) }
                        .compactMap { FilterOptionItem.parseOptionString($0) }
                } ?? []
                let defaultVal = element.forProperty("default")
                let defaultRaw: String?
                if let defaultVal, !defaultVal.isNull, !defaultVal.isUndefined {
                    if defaultVal.isString {
                        defaultRaw = defaultVal.toString()
                    } else if let encoded = try? JSONEncoder().encode(ArrayBufferBridge.toSendableJSON(defaultVal)) {
                        defaultRaw = String(data: encoded, encoding: .utf8)
                    } else {
                        defaultRaw = nil
                    }
                } else {
                    defaultRaw = nil
                }
                return SearchOptionGroup(label: label, type: optionType, options: items, defaultRawValue: defaultRaw)
            }
        } ?? []
        let usesNext = !exists(searchVal, property: "load") && exists(searchVal, property: "loadNext")
        let enableTagsSuggestions = boolValue(searchVal.forProperty("enableTagsSuggestions")) ?? false
        return SearchSourceDescriptor(
            options: optionGroups,
            usesNextToken: usesNext,
            enableTagsSuggestions: enableTagsSuggestions
        )
    }

    static func parseSettings(from settingsVal: JSValue?) -> [SourceSettingItem] {
        guard let settingsVal, !settingsVal.isNull, !settingsVal.isUndefined, settingsVal.isObject else {
            return []
        }
        var items: [SourceSettingItem] = []
        for (key, itemVal) in ArrayBufferBridge.orderedEntries(of: settingsVal) {
            guard itemVal.isObject,
                  let typeStr = ArrayBufferBridge.stringValue(itemVal.forProperty("type")),
                  let type = SourceSettingType(rawValue: typeStr) else {
                continue
            }
            let title = ArrayBufferBridge.stringValue(itemVal.forProperty("title")) ?? key
            let options = itemVal.forProperty("options").map { arr in
                ArrayBufferBridge.arrayElements(of: arr).compactMap { opt -> SourceSettingSelectOption? in
                    guard opt.isObject,
                          let val = ArrayBufferBridge.stringValue(opt.forProperty("value")) else {
                        return nil
                    }
                    let text = ArrayBufferBridge.stringValue(opt.forProperty("text"))
                    return SourceSettingSelectOption(value: val, text: text)
                }
            } ?? []
            let defaultValue = ArrayBufferBridge.toSendableJSON(itemVal.forProperty("default")).toSettingValue()
            let validatorRegex = ArrayBufferBridge.stringValue(itemVal.forProperty("validator"))
            let buttonText = ArrayBufferBridge.stringValue(itemVal.forProperty("buttonText"))
            items.append(
                SourceSettingItem(
                    key: key,
                    title: title,
                    type: type,
                    options: options,
                    defaultValue: defaultValue,
                    validatorRegex: validatorRegex,
                    buttonText: buttonText
                )
            )
        }
        return items
    }

    static func parseTranslations(from translationVal: JSValue?) -> [String: [String: String]] {
        guard let translationVal, !translationVal.isNull, !translationVal.isUndefined, translationVal.isObject else {
            return [:]
        }
        var result: [String: [String: String]] = [:]
        for (localeKey, mapVal) in ArrayBufferBridge.orderedEntries(of: translationVal) where mapVal.isObject {
            var dict: [String: String] = [:]
            for (k, v) in ArrayBufferBridge.orderedEntries(of: mapVal) {
                if let str = ArrayBufferBridge.stringValue(v) {
                    dict[k] = str
                }
            }
            result[localeKey] = dict
        }
        return result
    }

    static func parseLinkHandler(from linkVal: JSValue?) -> SourceLinkHandlerDescriptor? {
        guard let linkVal, !linkVal.isNull, !linkVal.isUndefined, linkVal.isObject else {
            return nil
        }
        let domains = linkVal.forProperty("domains").map { arr in
            ArrayBufferBridge.arrayElements(of: arr).compactMap { ArrayBufferBridge.stringValue($0) }
        } ?? []
        guard !domains.isEmpty else { return nil }
        return SourceLinkHandlerDescriptor(domains: domains)
    }

    static func parsePageJumpTarget(from value: JSValue?, sourceKey: String) -> PageJumpTarget? {
        guard let value, !value.isNull, !value.isUndefined else {
            return nil
        }
        if value.isString {
            return PageJumpTarget.parse(sourceKey: sourceKey, legacyString: value.toString())
        }
        guard value.isObject else { return nil }

        if let page = ArrayBufferBridge.stringValue(value.forProperty("page")) {
            let attrs = value.forProperty("attributes")
            let action = PageJumpAction(rawValue: page) ?? .unknown
            let keyword = ArrayBufferBridge.stringValue(attrs?.forProperty("text"))
                ?? ArrayBufferBridge.stringValue(attrs?.forProperty("keyword"))
            let category = ArrayBufferBridge.stringValue(attrs?.forProperty("category"))
            let param = ArrayBufferBridge.stringValue(attrs?.forProperty("param"))
            let options = attrs?.forProperty("options").map { arr in
                ArrayBufferBridge.arrayElements(of: arr).compactMap { ArrayBufferBridge.stringValue($0) }
            } ?? []
            return PageJumpTarget(
                sourceKey: sourceKey,
                action: action,
                keyword: keyword,
                category: category,
                param: param,
                options: options
            )
        }

        if let actionStr = ArrayBufferBridge.stringValue(value.forProperty("action")) {
            if actionStr == "search" {
                return PageJumpTarget(
                    sourceKey: sourceKey,
                    action: .search,
                    keyword: ArrayBufferBridge.stringValue(value.forProperty("keyword"))
                )
            }
            if actionStr == "category" {
                return PageJumpTarget(
                    sourceKey: sourceKey,
                    action: .category,
                    category: ArrayBufferBridge.stringValue(value.forProperty("keyword")),
                    param: ArrayBufferBridge.stringValue(value.forProperty("param"))
                )
            }
            return PageJumpTarget(sourceKey: sourceKey, action: .unknown)
        }

        return nil
    }

    static func parseExplorePart(from value: JSValue, sourceKey: String) -> ExplorePart? {
        guard value.isObject else { return nil }
        let title = ArrayBufferBridge.stringValue(value.forProperty("title")) ?? ""
        let comics = parseComicList(from: value.forProperty("comics"), sourceKey: sourceKey)
        let viewMore = parsePageJumpTarget(from: value.forProperty("viewMore"), sourceKey: sourceKey)
        return ExplorePart(title: title, comics: comics, viewMore: viewMore)
    }

    static func parseComicList(from arrayVal: JSValue?, sourceKey: String) -> [Comic] {
        guard let arrayVal, arrayVal.isArray else { return [] }
        return ArrayBufferBridge.arrayElements(of: arrayVal).compactMap {
            parseComic(from: $0, sourceKey: sourceKey)
        }
    }

    static func parseComic(from value: JSValue, sourceKey: String) -> Comic? {
        guard value.isObject,
              let id = ArrayBufferBridge.stringValue(value.forProperty("id")),
              let title = ArrayBufferBridge.stringValue(value.forProperty("title")) else {
            return nil
        }
        let cover = ArrayBufferBridge.stringValue(value.forProperty("cover")) ?? ""
        let sub = ArrayBufferBridge.stringValue(value.forProperty("subtitle"))
            ?? ArrayBufferBridge.stringValue(value.forProperty("subTitle"))
        let subtitle = (sub?.isEmpty ?? true) ? nil : sub
        let tags = parseComicTags(from: value)
        let description = ArrayBufferBridge.stringValue(value.forProperty("description")) ?? ""
        let maxPage = intValue(value.forProperty("maxPage"))
        let language = ArrayBufferBridge.stringValue(value.forProperty("language"))
        let favoriteId = ArrayBufferBridge.stringValue(value.forProperty("favoriteId"))
        let stars = doubleValue(value.forProperty("stars"))
            ?? normalizedScoreValue(value.forProperty("score"))
        let listUpdateTime = ArrayBufferBridge.stringValue(value.forProperty("updateTime"))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let listStatus = ArrayBufferBridge.stringValue(value.forProperty("status"))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let listAuthor = ArrayBufferBridge.stringValue(value.forProperty("author"))?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let likesKeys = [
            "likesCount", "likes", "totalLikes", "likeCount",
            "total_likes", "likes_count", "like_count"
        ]
        let favoriteKeys = [
            "favoriteCount", "favoritesCount", "favorites", "bookmarks",
            "collections", "favouriteCount", "favorite_count", "favCount", "totalFavorites"
        ]

        let explicitLikes = firstMetricCount(in: value, keys: likesKeys)
        let explicitFavorites = firstMetricCount(in: value, keys: favoriteKeys)

        let combinedMetaTexts = [description, subtitle ?? ""]
        let likesCount = explicitLikes ?? combinedMetaTexts.lazy
            .compactMap { parseMetricFromText($0, keywords: ["likes", "like", "喜欢", "点赞", "赞"]) }
            .first
        let favoriteCount = explicitFavorites ?? combinedMetaTexts.lazy
            .compactMap { parseMetricFromText($0, keywords: ["favorites", "favorite", "favourites", "favourite", "favs", "bookmarks", "bookmark", "收藏数", "收藏", "书签"]) }
            .first

        return Comic(
            id: id,
            sourceKey: sourceKey,
            title: title,
            cover: cover,
            subtitle: subtitle,
            tags: tags,
            description: description,
            maxPage: maxPage,
            language: language,
            favoriteId: favoriteId,
            stars: stars,
            likesCount: likesCount,
            favoriteCount: favoriteCount,
            updateTime: (listUpdateTime?.isEmpty == false) ? listUpdateTime : nil,
            status: (listStatus?.isEmpty == false) ? listStatus : nil,
            author: (listAuthor?.isEmpty == false) ? listAuthor : nil
        )
    }

    private static func normalizedScoreValue(_ val: JSValue?) -> Double? {
        guard let raw = doubleValue(val), raw > 0 else { return nil }
        if raw > 5.0 && raw <= 10.0 {
            return raw / 2.0
        }
        return raw <= 5.0 ? raw : nil
    }

    static func parseComicTags(from comicVal: JSValue) -> [String] {
        let candidateKeys = [
            "tags", "tag",
            "categories", "category",
            "genres", "genre",
            "themes", "theme",
            "types", "type",
            "标签", "类型", "分类"
        ]
        var seen: Set<String> = []
        var collected: [String] = []

        func appendCleanedTag(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let lower = trimmed.lowercased()
            guard lower != "null", lower != "undefined", lower != "[object object]" else { return }
            if seen.insert(lower).inserted {
                collected.append(trimmed)
            }
        }

        func extract(from propertyVal: JSValue?) {
            guard let propertyVal, !propertyVal.isNull, !propertyVal.isUndefined else { return }
            if propertyVal.isArray {
                for element in ArrayBufferBridge.arrayElements(of: propertyVal) {
                    extract(from: element)
                }
            } else if propertyVal.isString, let str = ArrayBufferBridge.stringValue(propertyVal) {
                if str.contains(",") || str.contains("，") || str.contains("、") {
                    for part in str.components(separatedBy: CharacterSet(charactersIn: ",，、")) {
                        appendCleanedTag(part)
                    }
                } else {
                    appendCleanedTag(str)
                }
            } else if propertyVal.isObject {
                let directName = ArrayBufferBridge.stringValue(propertyVal.forProperty("name"))
                    ?? ArrayBufferBridge.stringValue(propertyVal.forProperty("title"))
                    ?? ArrayBufferBridge.stringValue(propertyVal.forProperty("label"))
                    ?? ArrayBufferBridge.stringValue(propertyVal.forProperty("text"))
                if let directName {
                    appendCleanedTag(directName)
                } else {
                    for (_, nestedVal) in ArrayBufferBridge.orderedEntries(of: propertyVal) {
                        extract(from: nestedVal)
                    }
                }
            }
        }

        for key in candidateKeys {
            extract(from: comicVal.forProperty(key))
        }
        return collected
    }

    static func firstMetricCount(in value: JSValue, keys: [String]) -> Int? {
        for key in keys {
            if let parsed = parseMetricCount(from: value.forProperty(key)) {
                return parsed
            }
        }
        return nil
    }

    static func parseMetricCount(from val: JSValue?) -> Int? {
        if let exact = intValue(val) {
            return exact
        }
        guard let str = ArrayBufferBridge.stringValue(val) else { return nil }
        return parseScaledNumber(str)
    }

    static func parseMetricFromText(_ text: String, keywords: [String]) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let escaped = keywords.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")

        // Suffix form: "18291 likes", "1.8万 喜欢", "18,291收藏"
        let suffixPattern = "(?:^|[\\s·,|｜/\\\\(])(\\d[\\d,]*(?:\\.\\d+)?)\\s*(万|w|k)?\\s*(?:\(escaped))(?=$|[\\s·,|｜/\\\\)])"
        if let match = firstCaptureGroups(in: trimmed, pattern: suffixPattern),
           let value = parseScaledNumber(match.number, unit: match.unit) {
            return value
        }

        // Prefix form: "喜欢: 18291", "Likes 1.8k"
        let prefixPattern = "(?:^|[\\s·,|｜/\\\\(])(?:\(escaped))\\s*[:：]?\\s*(\\d[\\d,]*(?:\\.\\d+)?)\\s*(万|w|k)?(?=$|[\\s·,|｜/\\\\)])"
        if let match = firstCaptureGroups(in: trimmed, pattern: prefixPattern),
           let value = parseScaledNumber(match.number, unit: match.unit) {
            return value
        }
        return nil
    }

    private static func firstCaptureGroups(
        in text: String,
        pattern: String
    ) -> (number: String, unit: String?)? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges >= 2,
              let numRange = Range(match.range(at: 1), in: text) else {
            return nil
        }
        let unit: String?
        if match.numberOfRanges >= 3, let unitRange = Range(match.range(at: 2), in: text) {
            unit = String(text[unitRange])
        } else {
            unit = nil
        }
        return (String(text[numRange]), unit)
    }

    static func parseComicPageResult(from value: JSValue, sourceKey: String, currentPage: Int?) -> ComicPageResult {
        let comics = parseComicList(from: value.forProperty("comics"), sourceKey: sourceKey)
        let maxPage = intValue(value.forProperty("maxPage"))
        let nextToken = ArrayBufferBridge.stringValue(value.forProperty("next"))
        return ComicPageResult(
            comics: comics,
            maxPage: maxPage,
            nextToken: nextToken,
            currentPage: currentPage
        )
    }

    static func parseComicDetails(from value: JSValue, comicId: String, sourceKey: String) throws -> ComicDetails {
        guard let title = ArrayBufferBridge.stringValue(value.forProperty("title")) else {
            throw AppError.invalidResponse("ComicDetails missing title")
        }
        let cover = ArrayBufferBridge.stringValue(value.forProperty("cover")) ?? ""
        let subtitle = ArrayBufferBridge.stringValue(value.forProperty("subtitle"))
            ?? ArrayBufferBridge.stringValue(value.forProperty("subTitle"))
        let description = ArrayBufferBridge.stringValue(value.forProperty("description"))

        var tagGroups: [ComicTagGroup] = []
        if let tagsVal = value.forProperty("tags"), tagsVal.isObject {
            for (ns, tagsArrayVal) in ArrayBufferBridge.orderedEntries(of: tagsVal) {
                if tagsArrayVal.isArray {
                    let tags = ArrayBufferBridge.arrayElements(of: tagsArrayVal)
                        .compactMap { ArrayBufferBridge.stringValue($0) }
                    tagGroups.append(ComicTagGroup(namespace: ns, tags: tags))
                } else if let single = ArrayBufferBridge.stringValue(tagsArrayVal) {
                    tagGroups.append(ComicTagGroup(namespace: ns, tags: [single]))
                }
            }
        }

        let chapters = parseComicChapters(from: value.forProperty("chapters"))
        let thumbnails: [String]? = value.forProperty("thumbnails").flatMap { arr in
            guard arr.isArray else { return nil }
            return ArrayBufferBridge.arrayElements(of: arr).compactMap { ArrayBufferBridge.stringValue($0) }
        }
        let recommendVal = value.forProperty("recommend").flatMap { arr in
            arr.isArray ? arr : nil
        } ?? value.forProperty("related").flatMap { arr in
            arr.isArray ? arr : nil
        }
        let recommend: [Comic]? = recommendVal.map { parseComicList(from: $0, sourceKey: sourceKey) }
        let comments: [Comment]? = value.forProperty("comments").flatMap { arr in
            guard arr.isArray else { return nil }
            return ArrayBufferBridge.arrayElements(of: arr).compactMap { parseComment(from: $0) }
        }

        return ComicDetails(
            comicId: comicId,
            sourceKey: sourceKey,
            title: title,
            subtitle: subtitle,
            cover: cover,
            description: description,
            tagGroups: tagGroups,
            chapters: chapters,
            thumbnails: thumbnails,
            recommend: recommend,
            isFavorite: boolValue(value.forProperty("isFavorite")),
            subId: ArrayBufferBridge.stringValue(value.forProperty("subId")),
            isLiked: boolValue(value.forProperty("isLiked")),
            likesCount: intValue(value.forProperty("likesCount")),
            commentCount: intValue(value.forProperty("commentCount")),
            uploader: ArrayBufferBridge.stringValue(value.forProperty("uploader")),
            uploadTime: ArrayBufferBridge.stringValue(value.forProperty("uploadTime")),
            updateTime: ArrayBufferBridge.stringValue(value.forProperty("updateTime")),
            url: ArrayBufferBridge.stringValue(value.forProperty("url")),
            stars: doubleValue(value.forProperty("stars")),
            maxPage: intValue(value.forProperty("maxPage")),
            comments: comments,
            status: ArrayBufferBridge.stringValue(value.forProperty("status")),
            latestPublishAt: ArrayBufferBridge.stringValue(value.forProperty("latestPublishAt"))
        )
    }

    static func parseComicChapters(from chaptersVal: JSValue?) -> ComicChapters? {
        guard let chaptersVal, !chaptersVal.isNull, !chaptersVal.isUndefined, chaptersVal.isObject else {
            return nil
        }
        var flat: [ComicChapter] = []
        var grouped: [ComicChapterGroup] = []

        for (key, val) in ArrayBufferBridge.orderedEntries(of: chaptersVal) {
            if val.isObject && !val.isString {
                let innerChapters = ArrayBufferBridge.orderedEntries(of: val).compactMap { epKey, epTitleVal -> ComicChapter? in
                    guard let epTitle = ArrayBufferBridge.stringValue(epTitleVal) else { return nil }
                    return ComicChapter(id: epKey, title: epTitle)
                }
                grouped.append(ComicChapterGroup(name: key, chapters: innerChapters))
            } else if let title = ArrayBufferBridge.stringValue(val) {
                flat.append(ComicChapter(id: key, title: title))
            }
        }

        if !flat.isEmpty {
            return .flat(flat)
        }
        if !grouped.isEmpty {
            return .grouped(grouped)
        }
        return .flat([])
    }

    static func parseCommentPageResult(from value: JSValue) -> CommentPageResult {
        let comments = value.forProperty("comments").map { arr in
            ArrayBufferBridge.arrayElements(of: arr).compactMap { parseComment(from: $0) }
        } ?? []
        let maxPage = intValue(value.forProperty("maxPage"))
        return CommentPageResult(comments: comments, maxPage: maxPage)
    }

    static func parseComment(from value: JSValue) -> Comment? {
        guard value.isObject else { return nil }
        let userName = ArrayBufferBridge.stringValue(value.forProperty("userName")) ?? ""
        let content = ArrayBufferBridge.stringValue(value.forProperty("content")) ?? ""
        let avatar = ArrayBufferBridge.stringValue(value.forProperty("avatar"))
        let commentID = ArrayBufferBridge.stringValue(value.forProperty("id"))
        let replyCount = intValue(value.forProperty("replyCount"))
        let score = intValue(value.forProperty("score"))
        let isLiked = boolValue(value.forProperty("isLiked"))
        let voteStatus = intValue(value.forProperty("voteStatus")).flatMap { CommentVoteStatus(rawValue: $0) }

        let timeVal = value.forProperty("time")
        let timeStr: String?
        if let timeVal, !timeVal.isNull, !timeVal.isUndefined {
            if timeVal.isNumber {
                timeStr = Comment.formatTimestamp(timeVal.toDouble())
            } else if timeVal.isDate, let date = timeVal.toDate() {
                timeStr = Comment.formatTimestamp(date.timeIntervalSince1970)
            } else {
                timeStr = ArrayBufferBridge.stringValue(timeVal)
            }
        } else {
            timeStr = nil
        }

        return Comment(
            commentID: commentID,
            userName: userName,
            avatar: avatar,
            content: content,
            time: timeStr,
            replyCount: replyCount,
            score: score,
            isLiked: isLiked,
            voteStatus: voteStatus
        )
    }
}
#endif
