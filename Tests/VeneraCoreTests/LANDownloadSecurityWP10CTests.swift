import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import VeneraCore

/// WP-10C: LAN source/index downloads are budgeted, scheme-checked and validated.
///
/// All traffic is served by an in-process `URLProtocol` injected through
/// `NetworkClient(configuration:)` into `LANCompanionServer`, so no test binds a
/// socket or contacts a real website.
private final class LANDownloadStubURLProtocol: URLProtocol {
    struct Stub: Sendable {
        let statusCode: Int
        let headers: [String: String]
        let body: Data
        let redirectLocation: String?

        init(
            statusCode: Int = 200,
            headers: [String: String] = [:],
            body: Data = Data(),
            redirectLocation: String? = nil
        ) {
            self.statusCode = statusCode
            self.headers = headers
            self.body = body
            self.redirectLocation = redirectLocation
        }
    }

    private static let lock = NSLock()
    // Every access below is lock-guarded. URLProtocol callbacks arrive on arbitrary
    // queues, so `nonisolated(unsafe)` + an explicit lock is the sanctioned Swift 6
    // way to tell the concurrency checker synchronization is external.
    nonisolated(unsafe) private static var stubs: [String: Stub] = [:]
    nonisolated(unsafe) private static var started: [String] = []

    static func reset() {
        lock.withLock {
            stubs.removeAll()
            started.removeAll()
        }
    }

    static func register(_ stub: Stub, for url: String) {
        lock.withLock { stubs[url] = stub }
    }

    static func startedURLs() -> [String] {
        lock.withLock { started }
    }

    private static func stub(for url: String) -> Stub? {
        lock.withLock { stubs[url] }
    }

    private static func markStarted(_ url: String) {
        lock.withLock { started.append(url) }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        Self.markStarted(url.absoluteString)
        guard let stub = Self.stub(for: url.absoluteString) else {
            client?.urlProtocol(self, didFailWithError: URLError(.fileDoesNotExist))
            return
        }

        if let location = stub.redirectLocation, let target = URL(string: location) {
            // Literal stub input is compile-time known-valid; force unwrap is intentional.
            let response = HTTPURLResponse(
                url: url,
                statusCode: 302,
                httpVersion: "HTTP/1.1",
                headerFields: ["Location": location]
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(
                self,
                wasRedirectedTo: URLRequest(url: target),
                redirectResponse: response
            )
            client?.urlProtocolDidFinishLoading(self)
            return
        }

        // Literal stub status/headers are compile-time known-valid; force unwrap is intentional.
        let response = HTTPURLResponse(
            url: url,
            statusCode: stub.statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: stub.headers
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let body = stub.body
        var offset = 0
        while offset < body.count {
            let end = min(offset + 8_192, body.count)
            client?.urlProtocol(self, didLoad: body.subdata(in: offset..<end))
            offset = end
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class LANDownloadSecurityWP10CTests: XCTestCase {
    private struct SourceURLBody: Encodable {
        let url: String
        let fileName: String?
    }

    private struct IndexURLBody: Encodable {
        let indexURL: String
        let indexJSON: String?
    }

    /// One byte beyond both `.lanSource` and `.lanIndex` (16 MiB).
    private static let oversizedByteCount = 16 * 1024 * 1024 + 1

    private static let validSourceJS = """
    class WPLANSuccessSource extends ComicSource {
        name = "WP LAN Source"
        key = "wp_lan_source"
        version = "1.0.0"
        url = "https://example.com/wp.js"
    }
    """

    private static let validIndexJSON = """
    [{"name":"Demo","key":"demo","version":"1.0","url":"https://example.com/demo.js"}]
    """

    private static func repoInitJSURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources/init.js")
    }

    override func setUp() {
        super.setUp()
        LANDownloadStubURLProtocol.reset()
    }

    private func makeServer(
        useRealInitJS: Bool = false
    ) throws -> (server: LANCompanionServer, directory: URL, manager: ComicSourceManager) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("venera-wp10c-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let manager: ComicSourceManager
        if useRealInitJS {
            manager = ComicSourceManager(sourcesDirectory: directory, initScriptURL: Self.repoInitJSURL())
        } else {
            manager = ComicSourceManager(sourcesDirectory: directory, initScript: "")
        }
        let cookieStore = CookieStore(storageURL: directory.appendingPathComponent("cookies.json"))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LANDownloadStubURLProtocol.self]
        let client = NetworkClient(cookieStore: cookieStore, configuration: configuration)
        let server = LANCompanionServer(
            sourceManager: manager,
            cookieStore: cookieStore,
            networkClient: client
        )
        return (server, directory, manager)
    }

    private func sourceURLBody(url: String, fileName: String? = nil) throws -> Data {
        try JSONEncoder().encode(SourceURLBody(url: url, fileName: fileName))
    }

    private func indexURLBody(url: String) throws -> Data {
        try JSONEncoder().encode(IndexURLBody(indexURL: url, indexJSON: nil))
    }

    private func jsFiles(in directory: URL) -> [URL] {
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []
        return entries.filter { $0.pathExtension.lowercased() == "js" }
    }

    private func errorText(from body: Data) -> String {
        guard let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let message = object["error"] as? String else {
            return String(decoding: body, as: UTF8.self)
        }
        return message
    }

    private func assertOverBudget(
        _ message: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertTrue(
            message.contains(AppError.responseLimitMarker),
            "Expected over-budget marker in '\(message)'",
            file: file,
            line: line
        )
    }

    // MARK: - Real byte budgets (16 MiB + 1)

    func testSourceURLRejectsOversizedBodyAndLeavesNoResidue() async throws {
        let (server, directory, manager) = try makeServer()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = await server.configureMockSessionForTesting(token: "token123")
        LANDownloadStubURLProtocol.register(
            .init(
                headers: ["Content-Type": "application/javascript"],
                body: Data(repeating: 0x41, count: Self.oversizedByteCount)
            ),
            for: "https://lan.test/oversized.js"
        )

        let body = try sourceURLBody(url: "https://lan.test/oversized.js", fileName: "oversized.js")
        let response = await server.handleHTTPRequest(
            method: "POST",
            target: "/api/source/url?token=token123",
            headers: [:],
            body: body
        )
        XCTAssertEqual(response.statusCode, 400)
        assertOverBudget(errorText(from: response.body))
        XCTAssertTrue(jsFiles(in: directory).isEmpty, "Over-budget download must not leave a .js file")
        let sources = await manager.allSources
        XCTAssertTrue(sources.isEmpty, "Over-budget download must not register a source")
    }

    func testIndexFetchRejectsOversizedBody() async throws {
        let (server, directory, _) = try makeServer()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = await server.configureMockSessionForTesting(token: "token123")
        LANDownloadStubURLProtocol.register(
            .init(
                headers: ["Content-Type": "application/json"],
                body: Data(repeating: 0x41, count: Self.oversizedByteCount)
            ),
            for: "https://lan.test/oversized-index.json"
        )

        let body = try indexURLBody(url: "https://lan.test/oversized-index.json")
        let response = await server.handleHTTPRequest(
            method: "POST",
            target: "/api/index/fetch?token=token123",
            headers: [:],
            body: body
        )
        XCTAssertEqual(response.statusCode, 400)
        assertOverBudget(errorText(from: response.body))
    }

    /// The budget must apply to the FINAL response, not just the first hop.
    func testRedirectToOversizedBodyIsRejected() async throws {
        let (server, directory, _) = try makeServer()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = await server.configureMockSessionForTesting(token: "token123")
        let finalURL = "https://lan.test/final-oversized.js"
        LANDownloadStubURLProtocol.register(
            .init(statusCode: 302, headers: ["Location": finalURL], redirectLocation: finalURL),
            for: "https://lan.test/redirect.js"
        )
        LANDownloadStubURLProtocol.register(
            .init(
                headers: ["Content-Type": "application/javascript"],
                body: Data(repeating: 0x41, count: Self.oversizedByteCount)
            ),
            for: finalURL
        )

        let body = try sourceURLBody(url: "https://lan.test/redirect.js")
        let response = await server.handleHTTPRequest(
            method: "POST",
            target: "/api/source/url?token=token123",
            headers: [:],
            body: body
        )
        XCTAssertEqual(response.statusCode, 400)
        assertOverBudget(errorText(from: response.body))
        XCTAssertTrue(
            LANDownloadStubURLProtocol.startedURLs().contains(finalURL),
            "Redirect target must have been fetched"
        )
    }

    // MARK: - Non-success status with explicit 4xx / 5xx semantics

    func testSourceURLNonSuccessStatusHasExplicitClientErrorSemantics() async throws {
        let (server, directory, _) = try makeServer()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = await server.configureMockSessionForTesting(token: "token123")
        LANDownloadStubURLProtocol.register(
            .init(
                statusCode: 404,
                headers: ["Content-Type": "text/html"],
                body: Data("<html>Not Found</html>".utf8)
            ),
            for: "https://lan.test/missing.js"
        )

        let body = try sourceURLBody(url: "https://lan.test/missing.js")
        let response = await server.handleHTTPRequest(
            method: "POST",
            target: "/api/source/url?token=token123",
            headers: [:],
            body: body
        )
        XCTAssertEqual(response.statusCode, 400)
        let message = errorText(from: response.body)
        XCTAssertTrue(message.contains("404"), "Expected 4xx status in '\(message)'")
        XCTAssertTrue(
            message.contains("4xx") || message.contains("客户端错误"),
            "Expected explicit client-error semantics in '\(message)'"
        )
        XCTAssertTrue(jsFiles(in: directory).isEmpty)
    }

    func testIndexFetchServerErrorHasExplicitSemantics() async throws {
        let (server, directory, _) = try makeServer()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = await server.configureMockSessionForTesting(token: "token123")
        LANDownloadStubURLProtocol.register(
            .init(
                statusCode: 500,
                headers: ["Content-Type": "text/plain"],
                body: Data("upstream failure".utf8)
            ),
            for: "https://lan.test/broken-index.json"
        )

        let body = try indexURLBody(url: "https://lan.test/broken-index.json")
        let response = await server.handleHTTPRequest(
            method: "POST",
            target: "/api/index/fetch?token=token123",
            headers: [:],
            body: body
        )
        XCTAssertEqual(response.statusCode, 400)
        let message = errorText(from: response.body)
        XCTAssertTrue(message.contains("500"), "Expected 5xx status in '\(message)'")
        XCTAssertTrue(
            message.contains("5xx") || message.contains("服务端错误"),
            "Expected explicit server-error semantics in '\(message)'"
        )
    }

    // MARK: - HTML error pages disguised as successful downloads

    func testSourceURLHTMLSuccessBodyIsNotImported() async throws {
        let (server, directory, _) = try makeServer()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = await server.configureMockSessionForTesting(token: "token123")
        LANDownloadStubURLProtocol.register(
            .init(
                statusCode: 200,
                headers: ["Content-Type": "text/html; charset=utf-8"],
                body: Data("<html><body>captive portal</body></html>".utf8)
            ),
            for: "https://lan.test/html-source.js"
        )

        let body = try sourceURLBody(url: "https://lan.test/html-source.js")
        let response = await server.handleHTTPRequest(
            method: "POST",
            target: "/api/source/url?token=token123",
            headers: [:],
            body: body
        )
        XCTAssertEqual(response.statusCode, 400)
        XCTAssertTrue(errorText(from: response.body).contains("HTML 错误页"))
        XCTAssertTrue(jsFiles(in: directory).isEmpty)
    }

    func testIndexFetchHTMLSuccessBodyIsNotParsed() async throws {
        let (server, directory, _) = try makeServer()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = await server.configureMockSessionForTesting(token: "token123")
        LANDownloadStubURLProtocol.register(
            .init(
                statusCode: 200,
                headers: ["Content-Type": "text/html"],
                body: Data("<html><body>gateway error</body></html>".utf8)
            ),
            for: "https://lan.test/html-index.json"
        )

        let body = try indexURLBody(url: "https://lan.test/html-index.json")
        let response = await server.handleHTTPRequest(
            method: "POST",
            target: "/api/index/fetch?token=token123",
            headers: [:],
            body: body
        )
        XCTAssertEqual(response.statusCode, 400)
        XCTAssertTrue(errorText(from: response.body).contains("HTML 错误页"))
    }

    /// Even without a content-type header, a body beginning with `<` is rejected.
    func testSourceURLBodyStartingWithAngleBracketIsRejected() async throws {
        let (server, directory, _) = try makeServer()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = await server.configureMockSessionForTesting(token: "token123")
        LANDownloadStubURLProtocol.register(
            .init(statusCode: 200, headers: [:], body: Data("<html>error</html>".utf8)),
            for: "https://lan.test/untyped-html.js"
        )

        let body = try sourceURLBody(url: "https://lan.test/untyped-html.js")
        let response = await server.handleHTTPRequest(
            method: "POST",
            target: "/api/source/url?token=token123",
            headers: [:],
            body: body
        )
        XCTAssertEqual(response.statusCode, 400)
        XCTAssertTrue(errorText(from: response.body).contains("HTML 错误页"))
    }

    // MARK: - Scheme whitelist: refused before any request is constructed

    func testNonWhitelistedSchemesAreRejectedWithoutAnyRequest() async throws {
        let (server, directory, _) = try makeServer()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = await server.configureMockSessionForTesting(token: "token123")

        let sourceURLs = [
            "file:///etc/passwd",
            "ftp://lan.test/source.js",
            "data:text/javascript,alert(1)",
            "javascript:alert(1)"
        ]
        for candidate in sourceURLs {
            LANDownloadStubURLProtocol.reset()
            let body = try sourceURLBody(url: candidate)
            let response = await server.handleHTTPRequest(
                method: "POST",
                target: "/api/source/url?token=token123",
                headers: [:],
                body: body
            )
            XCTAssertEqual(response.statusCode, 400, "Scheme '\(candidate)' must be rejected")
            XCTAssertTrue(
                LANDownloadStubURLProtocol.startedURLs().isEmpty,
                "No request may be sent for '\(candidate)'"
            )
        }

        for candidate in ["file:///tmp/index.json", "ftp://lan.test/index.json"] {
            LANDownloadStubURLProtocol.reset()
            let body = try indexURLBody(url: candidate)
            let response = await server.handleHTTPRequest(
                method: "POST",
                target: "/api/index/fetch?token=token123",
                headers: [:],
                body: body
            )
            XCTAssertEqual(response.statusCode, 400, "Scheme '\(candidate)' must be rejected")
            XCTAssertTrue(
                LANDownloadStubURLProtocol.startedURLs().isEmpty,
                "No request may be sent for '\(candidate)'"
            )
        }
    }

    // MARK: - Legitimate LAN URLs still work (no private-network blocking)

    func testAllowedLANSourceURLIsDownloadedAndImported() async throws {
        let (server, directory, manager) = try makeServer(useRealInitJS: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = await server.configureMockSessionForTesting(token: "token123")
        let lanURL = "http://192.168.1.50:8080/wp.js"
        LANDownloadStubURLProtocol.register(
            .init(
                headers: ["Content-Type": "application/javascript"],
                body: Data(Self.validSourceJS.utf8)
            ),
            for: lanURL
        )

        let body = try sourceURLBody(url: lanURL, fileName: "wp.js")
        let response = await server.handleHTTPRequest(
            method: "POST",
            target: "/api/source/url?token=token123",
            headers: [:],
            body: body
        )
        XCTAssertEqual(response.statusCode, 200, errorText(from: response.body))
        XCTAssertTrue(LANDownloadStubURLProtocol.startedURLs().contains(lanURL))
        let source = await manager.source(forKey: "wp_lan_source")
        XCTAssertNotNil(source, "A legitimate LAN source must still import successfully")
    }

    func testAllowedLANIndexURLIsFetched() async throws {
        let (server, directory, _) = try makeServer()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = await server.configureMockSessionForTesting(token: "token123")
        let lanURL = "http://192.168.1.50:8080/index.json"
        LANDownloadStubURLProtocol.register(
            .init(
                headers: ["Content-Type": "application/json"],
                body: Data(Self.validIndexJSON.utf8)
            ),
            for: lanURL
        )

        let body = try indexURLBody(url: lanURL)
        let response = await server.handleHTTPRequest(
            method: "POST",
            target: "/api/index/fetch?token=token123",
            headers: [:],
            body: body
        )
        XCTAssertEqual(response.statusCode, 200, errorText(from: response.body))
        XCTAssertTrue(LANDownloadStubURLProtocol.startedURLs().contains(lanURL))
        guard let object = (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any],
              let entries = object["entries"] as? [[String: Any]] else {
            return XCTFail("Expected entries JSON")
        }
        XCTAssertEqual(entries.count, 1)
    }

    // MARK: - Failure leaves no half-installed state

    func testFailedSourceParseLeavesNoPartialInstallation() async throws {
        let (server, directory, manager) = try makeServer(useRealInitJS: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = await server.configureMockSessionForTesting(token: "token123")
        let brokenJS = "class BrokenSource extends ComicSource { this is not valid javascript"
        LANDownloadStubURLProtocol.register(
            .init(
                headers: ["Content-Type": "application/javascript"],
                body: Data(brokenJS.utf8)
            ),
            for: "https://lan.test/broken.js"
        )

        let body = try sourceURLBody(url: "https://lan.test/broken.js", fileName: "broken.js")
        let response = await server.handleHTTPRequest(
            method: "POST",
            target: "/api/source/url?token=token123",
            headers: [:],
            body: body
        )
        XCTAssertEqual(response.statusCode, 400)
        XCTAssertTrue(
            jsFiles(in: directory).isEmpty,
            "A JS parse failure must remove the already-written .js file"
        )
        let sources = await manager.allSources
        XCTAssertTrue(sources.isEmpty, "A JS parse failure must not register a source")
    }

    // MARK: - WP-10B token / cancellation integration

    func testExpiredSessionDoesNotTriggerAnyDownload() async throws {
        let (server, directory, _) = try makeServer()
        defer { try? FileManager.default.removeItem(at: directory) }
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        await server.setClockForTesting(base)
        _ = await server.configureMockSessionForTesting(token: "token123")
        await server.setClockForTesting(base.addingTimeInterval(LANLifecycleDefaults.sessionTTL + 1))
        LANDownloadStubURLProtocol.register(
            .init(body: Data(Self.validSourceJS.utf8)),
            for: "https://lan.test/expired.js"
        )

        let body = try sourceURLBody(url: "https://lan.test/expired.js")
        let response = await server.handleHTTPRequest(
            method: "POST",
            target: "/api/source/url?token=token123",
            headers: [:],
            body: body
        )
        XCTAssertEqual(response.statusCode, 403)
        XCTAssertTrue(
            LANDownloadStubURLProtocol.startedURLs().isEmpty,
            "An expired token must not trigger any download callback"
        )
    }

    func testCancelledRequestDoesNotTriggerAnyDownload() async throws {
        let (server, directory, _) = try makeServer()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = await server.configureMockSessionForTesting(token: "token123")
        LANDownloadStubURLProtocol.register(
            .init(body: Data(Self.validSourceJS.utf8)),
            for: "https://lan.test/cancelled.js"
        )
        let body = try sourceURLBody(url: "https://lan.test/cancelled.js")

        // Bounded yield loop (no real sleep, no bare continuation): the request task
        // observes cancellation before the download callback can be constructed.
        let task = Task {
            for _ in 0..<1_000 {
                if Task.isCancelled { break }
                await Task.yield()
            }
            return await server.handleHTTPRequest(
                method: "POST",
                target: "/api/source/url?token=token123",
                headers: [:],
                body: body
            )
        }
        task.cancel()
        let response = await task.value
        XCTAssertEqual(response.statusCode, 499)
        XCTAssertTrue(
            LANDownloadStubURLProtocol.startedURLs().isEmpty,
            "A cancelled request must not trigger any download callback"
        )
    }

    /// The phone browser's same-origin inline form flow must not regress: inline JSON
    /// parses without issuing any network request.
    func testInlineIndexJSONStillWorksWithoutDownload() async throws {
        let (server, directory, _) = try makeServer()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = await server.configureMockSessionForTesting(token: "token123")
        let body = try JSONEncoder().encode(
            IndexURLBody(indexURL: "https://lan.test/index.json", indexJSON: Self.validIndexJSON)
        )

        let response = await server.handleHTTPRequest(
            method: "POST",
            target: "/api/index/fetch?token=token123",
            headers: [:],
            body: body
        )
        XCTAssertEqual(response.statusCode, 200, errorText(from: response.body))
        XCTAssertTrue(
            LANDownloadStubURLProtocol.startedURLs().isEmpty,
            "Inline JSON must not trigger a download"
        )
    }
}
