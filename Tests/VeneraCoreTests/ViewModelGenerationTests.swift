import XCTest
@testable import VeneraCore

#if canImport(JavaScriptCore)

/// A JS HTTP transport whose responses are released by the test in a deterministic order.
///
/// Every request carries a unique gate token in its URL path (`<kind>_<seq>`). The transport
/// suspends each request on a checked continuation until the test releases that exact gate,
/// which makes out-of-order completion deterministic without any `sleep`.
private actor GateHTTPTransport: JSHTTPTransport {
    private var continuations: [String: CheckedContinuation<JSHTTPResponse, Error>] = [:]
    private var released: [String: JSHTTPResponse] = [:]
    private var arrivals: [String] = []
    private var arrivalWaiters: [CheckedContinuation<Void, Never>] = []

    func sendRequest(_ request: JSHTTPRequest) async throws -> JSHTTPResponse {
        let gate = Self.gate(from: request.url)
        arrivals.append(gate)
        let waiters = arrivalWaiters
        arrivalWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
        if let response = released.removeValue(forKey: gate) {
            return response
        }
        return try await withCheckedThrowingContinuation { continuation in
            continuations[gate] = continuation
        }
    }

    /// Suspends until at least `count` requests have arrived at the transport.
    func waitForArrivals(_ count: Int) async {
        while arrivals.count < count {
            await withCheckedContinuation { arrivalWaiters.append($0) }
        }
    }

    func arrivalGates() -> [String] {
        arrivals
    }

    /// Resumes the request for `gate` with a successful JSON response body.
    func release(_ gate: String, body: String) {
        let response = JSHTTPResponse(statusCode: 200, headers: [:], bodyText: body)
        if let continuation = continuations.removeValue(forKey: gate) {
            continuation.resume(returning: response)
        } else {
            released[gate] = response
        }
    }

    private static func gate(from urlString: String) -> String {
        guard let url = URL(string: urlString) else { return urlString }
        let last = url.lastPathComponent
        return last.isEmpty ? urlString : last
    }
}

final class ViewModelGenerationTests: XCTestCase {
    private static func repoInitJSURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources/init.js")
    }

    /// A single plugin whose loaders all go through the gated transport. `this._seq` gives every
    /// request a unique gate so concurrent page-1 reloads can be controlled independently.
    private func gatedSourceJS(key: String) -> String {
        """
        class GatedSource_\(key) extends ComicSource {
            name = "\(key)"
            key = "\(key)"
            version = "1.0.0"
            minAppVersion = "1.0.0"
            url = "https://gate.test/\(key).js"

            async loadGate(kind, page) {
                this._seq = (this._seq || 0) + 1;
                const gate = kind + "_" + this._seq;
                const res = await Network.get('https://gate.test/' + gate + '?page=' + page, {});
                if (res.error) { throw res.error; }
                return JSON.parse(res.body);
            }

            explore = [{
                title: "Feed",
                type: "multiPageComicList",
                load: async (page) => {
                    const d = await this.loadGate('\(key)_explore', page);
                    return {
                        comics: d.comics.map(c => new Comic({ id: c.id, title: c.title, cover: c.cover })),
                        maxPage: d.maxPage,
                        next: null
                    };
                }
            }];

            category = {
                title: "Categories",
                parts: [{
                    name: "Genre",
                    type: "fixed",
                    categories: ["All"],
                    itemType: "category",
                    categoryParams: ["all"]
                }]
            };
            categoryComics = {
                load: async (category, param, options, page) => {
                    const d = await this.loadGate('\(key)_category', page);
                    return {
                        comics: d.comics.map(c => new Comic({ id: c.id, title: c.title, cover: c.cover })),
                        maxPage: d.maxPage
                    };
                },
                optionList: [{ label: "Sort", options: ["0-New", "1-Hot"] }]
            };
            search = {
                load: async (keyword, options, page) => {
                    const d = await this.loadGate('\(key)_search', page);
                    return {
                        comics: d.comics.map(c => new Comic({ id: c.id, title: c.title, cover: c.cover })),
                        maxPage: d.maxPage
                    };
                },
                optionList: [{ label: "Sort", options: ["0-New", "1-Hot"] }]
            };
            comic = {
                loadComments: async (comicId, subId, page, replyTo) => {
                    const d = await this.loadGate('\(key)_comments', page);
                    return {
                        comments: d.comments.map(c => new Comment({ id: c.id, content: c.content, userName: c.userName })),
                        maxPage: d.maxPage
                    };
                },
                sendComment: async (comicId, subId, content, replyTo) => true
            };
        }
        """
    }

    @MainActor
    private func makeHarness(
        keys: [String]
    ) async throws -> (manager: ComicSourceManager, transport: GateHTTPTransport, dir: URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("venera-gen-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let transport = GateHTTPTransport()
        let manager = ComicSourceManager(
            sourcesDirectory: dir,
            initScriptURL: Self.repoInitJSURL(),
            httpTransport: transport
        )
        for key in keys {
            _ = try await manager.importSource(script: gatedSourceJS(key: key), fileName: "\(key).js")
        }
        return (manager, transport, dir)
    }

    private func comicPageBody(ids: [String], maxPage: Int = 1) -> String {
        let comics = ids.map { "{\"id\":\"\($0)\",\"title\":\"\($0)\",\"cover\":\"\"}" }
            .joined(separator: ",")
        return "{\"comics\":[\(comics)],\"maxPage\":\(maxPage)}"
    }

    private func commentsBody(ids: [String], maxPage: Int) -> String {
        let comments = ids.map { "{\"id\":\"\($0)\",\"content\":\"text-\($0)\",\"userName\":\"u\"}" }
            .joined(separator: ",")
        return "{\"comments\":[\(comments)],\"maxPage\":\(maxPage)}"
    }

    // MARK: - Discover

    @MainActor
    func testDiscoverSourceSwitchLateOldResultIgnoredAndLoadingKept() async throws {
        let (manager, transport, dir) = try await makeHarness(keys: ["srca", "srcb"])
        defer { try? FileManager.default.removeItem(at: dir) }

        let descriptors = (await manager.allSources).sorted { $0.key < $1.key }
        let vm = DiscoverViewModel(sourceManager: manager)

        // Source A load is issued but deliberately left pending.
        let initial = Task { await vm.updateSources(descriptors) }
        await transport.waitForArrivals(1)
        let gateA = (await transport.arrivalGates())[0]

        // Switch to B while A is still in flight.
        let switchTask = Task { await vm.selectSource("srcb") }
        await transport.waitForArrivals(2)
        let gateB = (await transport.arrivalGates())[1]

        // A (old generation) returns first: its result must be ignored and it must not
        // clear the loading flag owned by B's still-pending request.
        await transport.release(gateA, body: comicPageBody(ids: ["a1", "a2"], maxPage: 2))
        await initial.value
        XCTAssertEqual(vm.selectedSourceKey, "srcb")
        XCTAssertTrue(vm.isLoadingExplore, "stale generation must not clear the new request's loading flag")

        // B returns: only B content is shown and loading completes.
        await transport.release(gateB, body: comicPageBody(ids: ["b1"], maxPage: 1))
        await switchTask.value
        XCTAssertEqual(vm.exploreComics.map(\.id), ["b1"])
        XCTAssertFalse(vm.isLoadingExplore)
    }

    @MainActor
    func testDiscoverCategoryOptionRacesDoNotAppendOldResult() async throws {
        let (manager, transport, dir) = try await makeHarness(keys: ["srca"])
        defer { try? FileManager.default.removeItem(at: dir) }

        let descriptor = (await manager.allSources)[0]
        let vm = DiscoverViewModel(sourceManager: manager)

        let bootstrap = Task { await vm.updateSources([descriptor]) }
        await transport.waitForArrivals(1)
        await transport.release((await transport.arrivalGates())[0], body: comicPageBody(ids: ["e1"]))
        await bootstrap.value

        // First category load, then a filter change while it is still in flight.
        let open = Task { await vm.openCategory(category: "All") }
        await transport.waitForArrivals(2)
        let reload = Task { await vm.selectCategoryOption(groupIndex: 0, value: "1") }
        await transport.waitForArrivals(3)
        let gates = await transport.arrivalGates()

        // Newest generation first, oldest last.
        await transport.release(gates[2], body: comicPageBody(ids: ["fresh"], maxPage: 1))
        await reload.value
        await transport.release(gates[1], body: comicPageBody(ids: ["stale1", "stale2"], maxPage: 2))
        await open.value

        XCTAssertEqual(vm.categoryComics.map(\.id), ["fresh"])
        XCTAssertFalse(vm.isLoadingCategory)
    }

    // MARK: - Search drilldown

    @MainActor
    func testSearchDrilldownReloadOutOfOrderDoesNotAppendOldResult() async throws {
        let (manager, transport, dir) = try await makeHarness(keys: ["srca"])
        defer { try? FileManager.default.removeItem(at: dir) }

        let suiteName = "venera.gen.search.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let descriptor = (await manager.allSources)[0]
        let vm = SearchViewModel(
            searchService: AggregatedSearchService(sourceManager: manager),
            sourceManager: manager,
            userDefaultsSuiteName: suiteName
        )
        await vm.updateSources([descriptor])

        let first = Task { await vm.openDrilldown(for: "srca", keyword: "alpha") }
        await transport.waitForArrivals(1)
        await transport.release((await transport.arrivalGates())[0], body: comicPageBody(ids: ["old1"], maxPage: 1))
        await first.value
        XCTAssertEqual(vm.drilldownComics.map(\.id), ["old1"])

        // Two reloads in flight; complete the newer one first.
        let older = Task { await vm.reloadDrilldown() }
        await transport.waitForArrivals(2)
        let newer = Task { await vm.reloadDrilldown() }
        await transport.waitForArrivals(3)
        let gates = await transport.arrivalGates()

        await transport.release(gates[2], body: comicPageBody(ids: ["newest"], maxPage: 1))
        await newer.value
        await transport.release(gates[1], body: comicPageBody(ids: ["stale1", "stale2"], maxPage: 2))
        await older.value

        XCTAssertEqual(vm.drilldownComics.map(\.id), ["newest"])
        XCTAssertFalse(vm.isLoadingDrilldown)
    }

    // MARK: - Comments

    @MainActor
    func testCommentsInitialAndNextPageInterleaveSafely() async throws {
        let (manager, transport, dir) = try await makeHarness(keys: ["srca"])
        defer { try? FileManager.default.removeItem(at: dir) }

        let vm = CommentsViewModel(sourceKey: "srca", comicId: "c1", sourceManager: manager)

        let initial = Task { await vm.loadInitial() }
        await transport.waitForArrivals(1)
        await transport.release((await transport.arrivalGates())[0], body: commentsBody(ids: ["p1a", "p1b"], maxPage: 3))
        await initial.value
        XCTAssertEqual(vm.comments.map(\.id), ["p1a", "p1b"])
        XCTAssertEqual(vm.currentPage, 1)
        XCTAssertEqual(vm.maxPage, 3)

        // Page 2 starts, then a reset (loadInitial) supersedes it while page 2 is in flight.
        let more = Task { await vm.loadMore() }
        await transport.waitForArrivals(2)
        let moreGate = (await transport.arrivalGates())[1]

        let reinitial = Task { await vm.loadInitial() }
        await transport.waitForArrivals(3)
        let reGate = (await transport.arrivalGates())[2]

        // Newer initial first, stale page 2 afterwards.
        await transport.release(reGate, body: commentsBody(ids: ["fresh1", "fresh2"], maxPage: 2))
        await reinitial.value
        await transport.release(moreGate, body: commentsBody(ids: ["stale2a"], maxPage: 3))
        await more.value

        XCTAssertEqual(vm.comments.map(\.id), ["fresh1", "fresh2"])
        XCTAssertEqual(vm.currentPage, 1)
        XCTAssertEqual(vm.maxPage, 2)
        XCTAssertFalse(vm.isLoading)
        XCTAssertFalse(vm.isLoadingMore)
    }
}

#else

final class ViewModelGenerationTests: XCTestCase {
    func testRequiresJavaScriptCore() throws {
        throw XCTSkip("Requires Apple JavaScriptCore framework")
    }
}

#endif
