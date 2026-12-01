import XCTest
@testable import VeneraCore

private actor SourceTestHTTPTransport: JSHTTPTransport {
    func sendRequest(_ request: JSHTTPRequest) async throws -> JSHTTPResponse {
        JSHTTPResponse(statusCode: 200, headers: [:], bodyText: "{\"url\":\"\(request.url)\"}")
    }
}

final class ComicSourceParserAndManagerTests: XCTestCase {
    private static func repoInitJSURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources/init.js")
    }

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("venera-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static let samplePluginJS = """
    class SampleOnlineSource extends ComicSource {
        name = "Sample Source"
        key = "sample_source"
        version = "1.2.0"
        minAppVersion = "1.0.0"
        url = "https://example.com/sample.js"

        init() {
            this._initialized = true;
            this._sessionValid = false;
        }

        account = {
            login: async (account, pwd) => {
                if (account !== "reader" || pwd !== "pass123") {
                    throw "Invalid credentials";
                }
                this._sessionValid = true;
                this.saveData("token", "tok_" + account);
                return true;
            },
            loginWithCookies: {
                fields: ["sid", "uid"],
                validate: async (values) => values[0] === "valid_sid" && values[1] === "42"
            },
            loginWithWebview: {
                url: "https://example.com/login",
                checkStatus: (url, title) => url.includes("/home"),
                onLoginSuccess: () => {
                    this._webviewCompleted = true;
                }
            },
            logout: () => {
                this._sessionValid = false;
                this.deleteData("token");
            },
            registerWebsite: "https://example.com/register"
        }

        favorites = {
            multiFolder: true,
            addOrDelFavorite: async (comicId, folderId, isAdding, favoriteId) => {
                if (!this._sessionValid) { throw "Login expired"; }
                this._lastFavOp = { comicId, folderId, isAdding, favoriteId };
                return true;
            },
            loadFolders: async (comicId) => {
                if (!this._sessionValid) {
                    throw "Login expired";
                }
                return {
                    folders: { "f_default": "Default", "f_reading": "Reading" },
                    favorited: comicId === "c1" ? ["f_reading"] : []
                };
            },
            addFolder: async (name) => true,
            deleteFolder: async (folderId) => true,
            loadComics: async (page, folder) => {
                if (!this._sessionValid) { throw "Login expired"; }
                return {
                    comics: [
                        new Comic({
                            id: "c1",
                            title: "Fav Comic",
                            subtitle: "Sub",
                            cover: "https://example.com/c1.jpg",
                            tags: ["Action"],
                            description: "Desc",
                            favoriteId: "fav_99"
                        })
                    ],
                    maxPage: 2
                };
            }
        }

        explore = [
            {
                title: "Featured",
                type: "multiPartPage",
                load: async () => [
                    {
                        title: "Hot Today",
                        comics: [new Comic({ id: "e1", title: "Explore 1", cover: "https://example.com/e1.jpg" })],
                        viewMore: "category:Hot@hot"
                    }
                ]
            },
            {
                title: "Latest",
                type: "multiPageComicList",
                load: async (page) => ({
                    comics: [new Comic({ id: "l" + page, title: "Latest " + page, cover: "https://example.com/l.jpg" })],
                    maxPage: 3
                })
            }
        ]

        category = {
            title: "Categories",
            enableRankingPage: true,
            parts: [
                {
                    name: "Genre",
                    type: "fixed",
                    categories: ["Action", "Romance"],
                    itemType: "category",
                    categoryParams: ["act", "rom"]
                },
                {
                    name: "Dynamic",
                    type: "dynamic",
                    loader: () => [
                        { label: "Sci-Fi", target: { page: "search", attributes: { text: "sci-fi" } } }
                    ]
                }
            ]
        }

        categoryComics = {
            load: async (category, param, options, page) => ({
                comics: [new Comic({ id: "cat1", title: category + "-" + (param ?? ""), cover: "https://example.com/cat.jpg" })],
                maxPage: 1
            }),
            optionList: [
                { label: "Sort", options: ["new-Newest", "hot-Hottest"] }
            ],
            ranking: {
                options: ["day-Daily", "week-Weekly"],
                load: async (option, page) => ({
                    comics: [new Comic({ id: "r1", title: "Rank " + option, cover: "https://example.com/r1.jpg" })],
                    maxPage: 1
                })
            }
        }

        search = {
            load: async (keyword, options, page) => ({
                comics: [new Comic({ id: "s1", title: "Result " + keyword, cover: "https://example.com/s1.jpg" })],
                maxPage: 1
            }),
            optionList: [
                { type: "select", label: "Order", options: ["0-Time", "1-Popular"], default: "0" }
            ],
            enableTagsSuggestions: true,
            onTagSuggestionSelected: (ns, tag) => ns + ":" + tag
        }

        comic = {
            loadInfo: async (id) => new ComicDetails({
                title: "Detail Title",
                subTitle: "Detail Sub",
                cover: "https://example.com/detail.jpg",
                description: "Long description",
                tags: {
                    "作者": ["Author A"],
                    "Genre": ["Action", "Drama"]
                },
                chapters: {
                    "ep10": "Chapter 10",
                    "ep2": "Chapter 2",
                    "ep1": "Chapter 1"
                },
                subId: "sub_7",
                stars: 4.8,
                comments: [
                    new Comment({ userName: "User1", content: "Great!", time: 1700000000, replyCount: 2, id: "cm1", score: 5, voteStatus: 1 })
                ]
            }),
            loadEp: async (comicId, epId) => ({
                images: ["https://example.com/p1.jpg", "https://example.com/p2.jpg"]
            }),
            onImageLoad: (url, comicId, epId) => ({
                url: url + "?token=" + (this.loadData("token") ?? ""),
                headers: { "Referer": "https://example.com/" },
                onResponse: (bytes) => bytes,
                onLoadFailed: () => ({ url: url + "?retry=1" })
            }),
            loadComments: async (comicId, subId, page, replyTo) => ({
                comments: [
                    new Comment({ userName: "Alice", content: "Nice", replyCount: null, id: null })
                ],
                maxPage: 1
            }),
            sendComment: async (comicId, subId, content, replyTo) => {
                if (!this._sessionValid) { throw "Login expired"; }
                return true;
            },
            likeComic: async (id, isLike) => true,
            likeComment: async (comicId, subId, commentId, isLike) => 11,
            voteComment: async (comicId, subId, commentId, isUp, isCancel) => 42,
            starRating: async (id, rating) => true,
            onClickTag: (ns, tag) => ({ action: "search", keyword: ns + ":" + tag }),
            link: {
                domains: ["example.com"],
                linkToId: (url) => url.split("/").pop() ?? null
            }
        }

        settings = {
            imageQuality: {
                title: "Image Quality",
                type: "select",
                options: [
                    { value: "original", text: "Original" },
                    { value: "compressed", text: "Compressed" }
                ],
                default: "original"
            }
        }

        translation = {
            zh_CN: {
                "Image Quality": "图片画质"
            }
        }
    }
    """

    func testManagerImportPersistReloadAndCapabilityFilters() async throws {
        #if canImport(JavaScriptCore)
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let manager = ComicSourceManager(
            sourcesDirectory: dir,
            initScriptURL: Self.repoInitJSURL(),
            httpTransport: SourceTestHTTPTransport()
        )
        let descriptor = try await manager.importSource(script: Self.samplePluginJS, fileName: "sample.js")

        XCTAssertEqual(descriptor.key, "sample_source")
        XCTAssertEqual(descriptor.name, "Sample Source")
        XCTAssertEqual(descriptor.localizedString("Image Quality", localeIdentifier: "zh_CN"), "图片画质")
        XCTAssertTrue(descriptor.supportsFavorites)
        XCTAssertTrue(descriptor.supportsExplore)
        XCTAssertTrue(descriptor.supportsCategory)
        XCTAssertTrue(descriptor.supportsSearch)
        XCTAssertTrue(descriptor.supportsComments)
        XCTAssertTrue(descriptor.supportsStarRating)

        let favoriteKeys = await manager.favoriteSources().map(\.key)
        let searchKeys = await manager.searchSources().map(\.key)
        let exploreKeys = await manager.exploreSources().map(\.key)
        let categoryKeys = await manager.categorySources().map(\.key)
        XCTAssertEqual(favoriteKeys, ["sample_source"])
        XCTAssertEqual(searchKeys, ["sample_source"])
        XCTAssertEqual(exploreKeys, ["sample_source"])
        XCTAssertEqual(categoryKeys, ["sample_source"])

        // Settings persistence to ${key}.data
        try manager.setSettingValue(.string("compressed"), forKey: "imageQuality", sourceKey: "sample_source")
        let effectiveSetting = await manager.effectiveSettingValue(forKey: "imageQuality", sourceKey: "sample_source")
        XCTAssertEqual(effectiveSetting, .string("compressed"))

        // Reload from disk preserves ${key}.data and disabled state
        try await manager.setSourceEnabled(false, for: "sample_source")
        let enabledFavsAfterDisable = await manager.favoriteSources(enabledOnly: true)
        let allFavsAfterDisable = await manager.favoriteSources(enabledOnly: false)
        XCTAssertTrue(enabledFavsAfterDisable.isEmpty)
        XCTAssertEqual(allFavsAfterDisable.count, 1)

        try await manager.reload()
        let reloadedSetting = await manager.effectiveSettingValue(forKey: "imageQuality", sourceKey: "sample_source")
        let enabledFavsAfterReload = await manager.favoriteSources(enabledOnly: true)
        XCTAssertEqual(reloadedSetting, .string("compressed"))
        XCTAssertTrue(enabledFavsAfterReload.isEmpty)

        // Delete removes .js and .data
        try await manager.deleteSource(key: "sample_source", deletePersistedData: true)
        let sourcesAfterDelete = await manager.allSources
        XCTAssertTrue(sourcesAfterDelete.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("sample.js").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("sample_source.data").path))
        #else
        throw XCTSkip("Requires Apple JavaScriptCore framework")
        #endif
    }

    func testParserFlowsAndFavoritesRetryZoneAutoReLogin() async throws {
        #if canImport(JavaScriptCore)
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let manager = ComicSourceManager(
            sourcesDirectory: dir,
            initScriptURL: Self.repoInitJSURL(),
            httpTransport: SourceTestHTTPTransport()
        )
        _ = try await manager.importSource(script: Self.samplePluginJS, fileName: "sample.js")

        // Calling favorites while logged out must throw AppError.notLoggedIn
        do {
            _ = try await manager.parser.loadFavoriteFolders(sourceKey: "sample_source")
            XCTFail("Expected notLoggedIn error")
        } catch let error as AppError {
            XCTAssertEqual(error, .notLoggedIn(sourceKey: "sample_source"))
        }

        // Login with password -> persists credentials in ${key}.data
        try await manager.parser.login(sourceKey: "sample_source", account: "reader", password: "pass123")
        XCTAssertTrue(manager.isLoggedIn(sourceKey: "sample_source"))

        // Simulate expired session in JS memory while credentials remain persisted -> retryZone auto re-logins!
        try await manager.engine.evaluateVoid("ComicSource.sources.sample_source._sessionValid = false;")
        let folders = try await manager.parser.loadFavoriteFolders(sourceKey: "sample_source", comicId: "c1")
        XCTAssertEqual(folders.folders.map(\.id), ["f_default", "f_reading"])
        XCTAssertEqual(folders.favoritedFolderIDs, ["f_reading"])

        let favComics = try await manager.parser.loadFavoriteComics(sourceKey: "sample_source", page: 1, folderId: "f_reading")
        XCTAssertEqual(favComics.comics.first?.favoriteId, "fav_99")

        // Explore, Category, Ranking, Search
        let exploreMulti = try await manager.parser.loadExplorePage(sourceKey: "sample_source", pageIndex: 0)
        guard case .multiPart(let parts) = exploreMulti else {
            return XCTFail("Expected multiPart explore result")
        }
        XCTAssertEqual(parts.first?.viewMore?.action, .category)
        XCTAssertEqual(parts.first?.viewMore?.param, "hot")

        let dynamicItems = try await manager.parser.loadDynamicCategoryItems(sourceKey: "sample_source", partIndex: 1)
        XCTAssertEqual(dynamicItems.first?.target.keyword, "sci-fi")

        let searchResult = try await manager.parser.search(sourceKey: "sample_source", keyword: "mecha", options: ["0"], page: 1)
        XCTAssertEqual(searchResult.comics.first?.title, "Result mecha")

        // Comic details (verifying preserved JS chapter key insertion order: ep10, ep2, ep1), pages, image hooks, comments
        let details = try await manager.parser.loadComicInfo(sourceKey: "sample_source", comicId: "c1")
        XCTAssertEqual(details.chapters?.allChapters.map(\.id), ["ep10", "ep2", "ep1"])
        XCTAssertEqual(details.findAuthor(), "Author A")
        XCTAssertEqual(details.comments?.first?.canReply, true)

        let pages = try await manager.parser.loadEpisodePages(sourceKey: "sample_source", comicId: "c1", episodeId: "ep10")
        XCTAssertEqual(pages.count, 2)

        let imgConfig = try await manager.parser.getImageLoadingConfig(
            sourceKey: "sample_source",
            imageKey: pages[0],
            comicId: "c1",
            episodeId: "ep10"
        )
        XCTAssertEqual(imgConfig.url, "https://example.com/p1.jpg?token=tok_reader")
        XCTAssertTrue(imgConfig.hasOnResponseHook)
        XCTAssertTrue(imgConfig.hasOnLoadFailedHook)

        if let token = imgConfig.hookToken {
            let processed = try await manager.engine.invokeImageOnResponse(hookToken: token, data: Data([1, 2, 3]))
            XCTAssertEqual(processed, Data([1, 2, 3]))
            let fallback = try await manager.engine.invokeImageOnLoadFailed(hookToken: token)
            XCTAssertEqual(fallback?.url, "https://example.com/p1.jpg?retry=1")
            await manager.engine.releaseImageHook(hookToken: token)
        }

        let comments = try await manager.parser.loadComments(sourceKey: "sample_source", comicId: "c1", subId: "sub_7", page: 1)
        XCTAssertEqual(comments.comments.first?.canReply, false)
        let voteScore = try await manager.parser.voteComment(sourceKey: "sample_source", comicId: "c1", subId: nil, commentId: "cm1", isUp: true, isCancel: false)
        let likesCount = try await manager.parser.likeComment(sourceKey: "sample_source", comicId: "c1", subId: nil, commentId: "cm1", isLiking: true)
        XCTAssertEqual(voteScore, 42)
        XCTAssertEqual(likesCount, 11)
        try await manager.parser.starRating(sourceKey: "sample_source", comicId: "c1", rating: 9)

        // Deep link resolution
        let resolvedLink = await manager.resolveComicURL("https://example.com/comic/987")
        XCTAssertEqual(resolvedLink?.sourceKey, "sample_source")
        XCTAssertEqual(resolvedLink?.comicId, "987")

        // Webview QR session import + logout
        try await manager.parser.importWebviewSession(
            sourceKey: "sample_source",
            payload: WebviewSessionImportPayload(
                sourceKey: "sample_source",
                targetURL: "https://example.com/home",
                rawCookieHeader: "cf_clearance=abc; sid=def",
                localStorage: ["jwt": "token-xyz"]
            )
        )
        let webviewFlag = try await manager.engine.evaluateJSON("ComicSource.sources.sample_source._webviewCompleted;")
        XCTAssertEqual(webviewFlag.boolValue, true)
        XCTAssertEqual(manager.persistence.loadData(sourceKey: "sample_source", dataKey: "_localStorage")?.objectValue?["jwt"]?.stringValue, "token-xyz")

        try await manager.parser.logout(sourceKey: "sample_source")
        XCTAssertFalse(manager.isLoggedIn(sourceKey: "sample_source"))
        #else
        throw XCTSkip("Requires Apple JavaScriptCore framework")
        #endif
    }

    func testParserRejectsInvalidKeyDuplicateKeyAndUnsupportedMinAppVersion() async throws {
        #if canImport(JavaScriptCore)
        let engine = JSEngine(
            initScriptURL: Self.repoInitJSURL(),
            dependencies: JSBridgeDependencies(
                environment: JSRuntimeEnvironment(appVersion: "1.0.0")
            )
        )
        let parser = ComicSourceParser(engine: engine)

        let badKeyJS = """
        class BadKey extends ComicSource {
            name = "Bad"
            key = "bad-key!"
            version = "1.0.0"
        }
        """
        do {
            _ = try await parser.parse(script: badKeyJS, filePath: "/tmp/bad.js")
            XCTFail("Expected invalidSourceKey")
        } catch let err as AppError {
            XCTAssertEqual(err, .invalidSourceKey("bad-key!"))
        }

        let highMinVersionJS = """
        class FutureSource extends ComicSource {
            name = "Future"
            key = "future_src"
            version = "1.0.0"
            minAppVersion = "2.5.0"
        }
        """
        do {
            _ = try await parser.parse(script: highMinVersionJS, filePath: "/tmp/future.js")
            XCTFail("Expected unsupportedMinAppVersion")
        } catch let err as AppError {
            XCTAssertEqual(err, .unsupportedMinAppVersion(required: "2.5.0", current: "1.0.0"))
        }

        let validJS = """
        class ValidSource extends ComicSource {
            name = "Valid"
            key = "valid_src"
            version = "1.0.0"
        }
        """
        _ = try await parser.parse(script: validJS, filePath: "/tmp/valid.js", existingKeys: [])
        do {
            _ = try await parser.parse(script: validJS, filePath: "/tmp/valid2.js", existingKeys: ["valid_src"])
            XCTFail("Expected duplicateSourceKey")
        } catch let err as AppError {
            XCTAssertEqual(err, .duplicateSourceKey("valid_src"))
        }
        #else
        throw XCTSkip("Requires Apple JavaScriptCore framework")
        #endif
    }

    func testParserSupportsES6MapForTagsAndChapters() async throws {
        #if canImport(JavaScriptCore)
        let engine = JSEngine(initScriptURL: Self.repoInitJSURL())
        let parser = ComicSourceParser(engine: engine)

        let mapSourceJS = """
        class MapBasedSource extends ComicSource {
            name = "Map Source"
            key = "map_source"
            version = "1.0.0"

            comic = {
                loadInfo: async (id) => {
                    const tags = new Map([
                        ["作者", ["MapAuthor"]],
                        ["分类", ["Action", "Mystery"]]
                    ]);
                    const chapters = new Map([
                        ["ep10", "第10话"],
                        ["ep2", "第2话"],
                        ["ep1", "第1话"]
                    ]);
                    return new ComicDetails({
                        title: "Map Comic",
                        cover: "https://example.com/map.jpg",
                        tags: tags,
                        chapters: chapters
                    });
                }
            }
        }
        """

        _ = try await parser.parse(script: mapSourceJS, filePath: "/tmp/map.js")
        let details = try await parser.loadComicInfo(sourceKey: "map_source", comicId: "1")
        XCTAssertEqual(details.findAuthor(), "MapAuthor")
        XCTAssertEqual(details.tagGroups.map(\.namespace), ["作者", "分类"])
        XCTAssertEqual(details.chapters?.allChapters.map(\.id), ["ep10", "ep2", "ep1"])
        XCTAssertEqual(details.chapters?.allChapters.map(\.title), ["第10话", "第2话", "第1话"])
        #else
        throw XCTSkip("Requires Apple JavaScriptCore framework")
        #endif
    }
}
