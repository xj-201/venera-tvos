import XCTest
@testable import VeneraCore

/// WP-10A parser tests.
///
/// Every request is fed as in-memory `Data` through the incremental HTTP parser, so
/// these tests never open a socket, bind a port, or contact a comic site.
final class LANParserWP10ATests: XCTestCase {

    // MARK: - Helpers

    private func makeParser(
        maxHeaderBytes: Int = 64 * 1024,
        maxBodyBytes: Int = 8 * 1024 * 1024
    ) -> LANCompanionHTTPParser {
        LANCompanionHTTPParser(
            limits: LANCompanionHTTPParser.Limits(
                maxHeaderBytes: maxHeaderBytes,
                maxBodyBytes: maxBodyBytes
            )
        )
    }

    private func requestData(
        _ method: String = "POST",
        _ target: String = "/api/session",
        headerLines: [String] = [],
        body: Data = Data()
    ) -> Data {
        var head = "\(method) \(target) HTTP/1.1\r\n"
        for line in headerLines {
            head += line + "\r\n"
        }
        head += "\r\n"
        var data = Data(head.utf8)
        data.append(body)
        return data
    }

    private func assertFailure(
        _ result: LANCompanionHTTPParser.Result,
        status: Int,
        contains fragment: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        switch result {
        case .failure(let failure):
            XCTAssertEqual(failure.statusCode, status, file: file, line: line)
            XCTAssertTrue(
                failure.message.localizedCaseInsensitiveContains(fragment),
                "expected message containing '\(fragment)', got '\(failure.message)'",
                file: file,
                line: line
            )
        case .request, .needMoreData:
            XCTFail("expected failure, got \(result)", file: file, line: line)
        }
    }

    private func assertNeedsMoreData(
        _ result: LANCompanionHTTPParser.Result,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        guard case .needMoreData = result else {
            return XCTFail("expected needMoreData, got \(result)", file: file, line: line)
        }
    }

    private func assertRequest(
        _ result: LANCompanionHTTPParser.Result,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> LANCompanionHTTPRequest? {
        guard case .request(let request) = result else {
            XCTFail("expected parsed request, got \(result)", file: file, line: line)
            return nil
        }
        return request
    }

    // MARK: - Basic parsing

    func testParsesSimpleGetWithNoBody() {
        var parser = makeParser()
        let data = requestData(
            "GET",
            "/?token=abc",
            headerLines: ["Host: 192.168.1.2:8080", "X-Companion-Token: abc"]
        )
        guard let request = assertRequest(parser.receive(data)) else { return }
        XCTAssertEqual(request.method, "GET")
        XCTAssertEqual(request.target, "/?token=abc")
        XCTAssertEqual(request.headers["host"], "192.168.1.2:8080")
        XCTAssertEqual(request.headers["x-companion-token"], "abc")
        XCTAssertTrue(request.body.isEmpty)
    }

    func testContentLengthBodyArrivesAcrossChunks() {
        var parser = makeParser()
        assertNeedsMoreData(parser.receive(Data("POST /api/session HTTP/1.1\r\nContent-Length: 11\r\n\r\n".utf8)))
        assertNeedsMoreData(parser.receive(Data("hello ".utf8)))
        guard let request = assertRequest(parser.receive(Data("world".utf8))) else { return }
        XCTAssertEqual(String(decoding: request.body, as: UTF8.self), "hello world")
        XCTAssertEqual(request.headers["content-length"], "11")
    }

    func testHeaderTerminatorSplitAcrossChunksIsDetectedOnce() {
        var parser = makeParser()
        assertNeedsMoreData(parser.receive(Data("POST /x HTTP/1.1\r\nContent-Length: 3\r".utf8)))
        assertNeedsMoreData(parser.receive(Data("\n\r".utf8)))
        guard let request = assertRequest(parser.receive(Data("\nabc".utf8))) else { return }
        XCTAssertEqual(String(decoding: request.body, as: UTF8.self), "abc")
    }

    func testExtraBytesAfterContentLengthBodyAreIgnored() {
        var parser = makeParser()
        let data = requestData(headerLines: ["Content-Length: 3"], body: Data("abcJUNK".utf8))
        guard let request = assertRequest(parser.receive(data)) else { return }
        XCTAssertEqual(String(decoding: request.body, as: UTF8.self), "abc")
    }

    // MARK: - Missing / duplicate / conflicting lengths

    func testTruncatedBodyFinishesAsErrorNotEmptyJSON() {
        var parser = makeParser()
        let partial = Data("POST /api/session HTTP/1.1\r\nContent-Length: 100\r\n\r\n{\"token\"".utf8)
        assertNeedsMoreData(parser.receive(partial))
        assertFailure(parser.finish(), status: 400, contains: "Incomplete")
    }

    func testDuplicateContentLengthWithSameValueIsRejected() {
        var parser = makeParser()
        let data = requestData(
            headerLines: ["Content-Length: 5", "Content-Length: 5"],
            body: Data("aaaaa".utf8)
        )
        assertFailure(parser.receive(data), status: 400, contains: "Content-Length")
    }

    func testConflictingContentLengthIsRejected() {
        var parser = makeParser()
        let data = requestData(
            headerLines: ["Content-Length: 5", "Content-Length: 6"],
            body: Data("aaaaa".utf8)
        )
        assertFailure(parser.receive(data), status: 400, contains: "Content-Length")
    }

    func testInvalidContentLengthValuesAreRejected() {
        for value in ["", "abc", "-1", "+5", "5, 5", "0x10", "1e3"] {
            var parser = makeParser()
            let data = requestData(headerLines: ["Content-Length: \(value)"], body: Data("x".utf8))
            assertFailure(parser.receive(data), status: 400, contains: "Content-Length")
        }
    }

    // MARK: - Size boundaries

    func testEightMiBContentLengthBoundaryOnDefaultLimits() {
        let boundary = 8 * 1024 * 1024
        var accepted = makeParser()
        let header = Data("POST /api/source HTTP/1.1\r\nContent-Length: \(boundary)\r\n\r\n".utf8)
        assertNeedsMoreData(accepted.receive(header))

        var rejected = makeParser()
        let oversized = Data("POST /api/source HTTP/1.1\r\nContent-Length: \(boundary + 1)\r\n\r\n".utf8)
        assertFailure(rejected.receive(oversized), status: 413, contains: "large")
    }

    func testEightMiBBodyIsAcceptedAndReturnedExactly() {
        let boundary = 8 * 1024 * 1024
        var parser = makeParser()
        let header = Data("POST /api/source HTTP/1.1\r\nContent-Length: \(boundary)\r\n\r\n".utf8)
        assertNeedsMoreData(parser.receive(header))

        let chunk = Data(repeating: 0x61, count: 64 * 1024)
        var delivered = 0
        var finalResult: LANCompanionHTTPParser.Result = .needMoreData
        while delivered < boundary {
            let take = min(chunk.count, boundary - delivered)
            finalResult = parser.receive(Data(chunk.prefix(take)))
            delivered += take
        }
        guard let request = assertRequest(finalResult) else { return }
        XCTAssertEqual(request.body.count, boundary)
        XCTAssertEqual(request.body.first, UInt8(0x61))
        XCTAssertEqual(request.body.last, UInt8(0x61))
    }

    func testConfiguredBodyLimitBoundary() {
        var accepted = makeParser(maxBodyBytes: 8)
        let acceptedData = requestData(headerLines: ["Content-Length: 8"], body: Data(repeating: 0x62, count: 8))
        guard let request = assertRequest(accepted.receive(acceptedData)) else { return }
        XCTAssertEqual(request.body.count, 8)

        var rejected = makeParser(maxBodyBytes: 8)
        let rejectedData = requestData(headerLines: ["Content-Length: 9"], body: Data(repeating: 0x62, count: 9))
        assertFailure(rejected.receive(rejectedData), status: 413, contains: "large")
    }

    // MARK: - Incomplete / malformed headers

    func testIncompleteHeaderAtEndReportsError() {
        var parser = makeParser()
        assertNeedsMoreData(parser.receive(Data("GET / HTTP/1.1\r\nHost".utf8)))
        assertFailure(parser.finish(), status: 400, contains: "Incomplete")
    }

    func testEmptyConnectionFinishReportsError() {
        var parser = makeParser()
        assertFailure(parser.finish(), status: 400, contains: "Incomplete")
    }

    func testMalformedRequestLineIsRejected() {
        var parser = makeParser()
        assertFailure(parser.receive(Data("GET\r\n\r\n".utf8)), status: 400, contains: "request line")
    }

    func testMalformedHeaderLineIsRejected() {
        var parser = makeParser()
        let data = Data("GET / HTTP/1.1\r\nHost example.com\r\n\r\n".utf8)
        assertFailure(parser.receive(data), status: 400, contains: "header")
    }

    func testHeaderSizeLimitBoundary() {
        // "GET / HTTP/1.1\r\nX-Pad: aaaaaaaaa" is exactly 32 bytes.
        let exactHeader = "GET / HTTP/1.1\r\nX-Pad: aaaaaaaaa"
        XCTAssertEqual(Data(exactHeader.utf8).count, 32)
        var accepted = makeParser(maxHeaderBytes: 32)
        guard let request = assertRequest(accepted.receive(Data((exactHeader + "\r\n\r\n").utf8))) else { return }
        XCTAssertEqual(request.method, "GET")

        let oversizedHeader = "GET / HTTP/1.1\r\nX-Pad: aaaaaaaaaa"
        XCTAssertEqual(Data(oversizedHeader.utf8).count, 33)
        var rejected = makeParser(maxHeaderBytes: 32)
        assertFailure(
            rejected.receive(Data((oversizedHeader + "\r\n\r\n").utf8)),
            status: 431,
            contains: "header"
        )

        var unterminated = makeParser(maxHeaderBytes: 32)
        assertFailure(
            unterminated.receive(Data(repeating: 0x41, count: 33)),
            status: 431,
            contains: "header"
        )
    }

    // MARK: - Chunked transfer encoding

    func testChunkedBodyIsDecodedAcrossSingleByteFeeds() {
        var parser = makeParser()
        assertNeedsMoreData(parser.receive(Data("POST /api/session HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n".utf8)))
        let payload = Data("4;ext=1\r\nWiki\r\n5\r\npedia\r\n0\r\n\r\n".utf8)
        var finalResult: LANCompanionHTTPParser.Result = .needMoreData
        for byte in payload {
            finalResult = parser.receive(Data([byte]))
        }
        guard let request = assertRequest(finalResult) else { return }
        XCTAssertEqual(String(decoding: request.body, as: UTF8.self), "Wikipedia")
        XCTAssertEqual(request.headers["transfer-encoding"], "chunked")
    }

    func testChunkedTrailersAreAccepted() {
        var parser = makeParser()
        assertNeedsMoreData(parser.receive(Data("POST /x HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n".utf8)))
        let payload = Data("0\r\nX-Checksum: abc\r\n\r\n".utf8)
        guard let request = assertRequest(parser.receive(payload)) else { return }
        XCTAssertTrue(request.body.isEmpty)
    }

    func testChunkedInvalidSizeIsRejected() {
        var parser = makeParser()
        assertNeedsMoreData(parser.receive(Data("POST /x HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n".utf8)))
        assertFailure(parser.receive(Data("ZZ\r\n".utf8)), status: 400, contains: "chunk")
    }

    func testChunkedInvalidTerminatorIsRejected() {
        var parser = makeParser()
        assertNeedsMoreData(parser.receive(Data("POST /x HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n".utf8)))
        assertFailure(parser.receive(Data("4\r\nWikiXX0\r\n\r\n".utf8)), status: 400, contains: "chunk")
    }

    func testChunkedTruncatedAtEndReportsError() {
        var parser = makeParser()
        assertNeedsMoreData(parser.receive(Data("POST /x HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n".utf8)))
        assertNeedsMoreData(parser.receive(Data("4\r\nWi".utf8)))
        assertFailure(parser.finish(), status: 400, contains: "Incomplete")
    }

    func testChunkedPayloadOverLimitIsRejected() {
        var parser = makeParser(maxBodyBytes: 4)
        assertNeedsMoreData(parser.receive(Data("POST /x HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n".utf8)))
        assertFailure(parser.receive(Data("5\r\nAAAAA\r\n0\r\n\r\n".utf8)), status: 413, contains: "large")
    }

    func testContentLengthAndChunkedConflictIsRejected() {
        var parser = makeParser()
        let data = Data(
            "POST /x HTTP/1.1\r\nContent-Length: 3\r\nTransfer-Encoding: chunked\r\n\r\nabc".utf8
        )
        assertFailure(parser.receive(data), status: 400, contains: "Conflicting")
    }

    func testUnsupportedTransferEncodingIsRejectedAsNotImplemented() {
        for value in ["gzip", "gzip, chunked", "chunked, chunked", "identity"] {
            var parser = makeParser()
            let data = Data("POST /x HTTP/1.1\r\nTransfer-Encoding: \(value)\r\n\r\n".utf8)
            assertFailure(parser.receive(data), status: 501, contains: "Transfer-Encoding")
        }
    }

    // MARK: - Linear scanning

    func testHeaderScanningStaysLinearAcrossSingleByteFeeds() {
        var parser = makeParser()
        let payload = Data(repeating: 0x41, count: 4096)
        for byte in payload {
            assertNeedsMoreData(parser.receive(Data([byte])))
        }
        // Re-scanning at most a 3-byte overlap per feed keeps the total byte
        // inspections proportional to the payload, not quadratic.
        XCTAssertLessThanOrEqual(parser.totalScannedBytes, payload.count * 4 + 16)
    }
}

// MARK: - Server request routing without sockets

/// Exercises `LANCompanionServer.handleHTTPRequest` with a mock token session so the
/// parser/renderer integration is covered without binding a real `NWListener`.
final class LANCompanionRequestWP10ATests: XCTestCase {

    private struct InlineIndexRequest: Encodable {
        let token: String
        let indexJSON: String
    }

    private func makeServer() throws -> (server: LANCompanionServer, directory: URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("venera-wp10a-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let manager = ComicSourceManager(sourcesDirectory: directory, initScript: "")
        let cookieStore = CookieStore(storageURL: directory.appendingPathComponent("cookies.json"))
        let server = LANCompanionServer(sourceManager: manager, cookieStore: cookieStore)
        return (server, directory)
    }

    private func jsonObject(from data: Data) throws -> [String: Any] {
        let object = try JSONSerialization.jsonObject(with: data)
        return try XCTUnwrap(object as? [String: Any])
    }

    func testUnauthorizedRequestsAreRejected() async throws {
        let (server, directory) = try makeServer()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = await server.configureMockSessionForTesting(token: "token123")

        var response = await server.handleHTTPRequest(method: "GET", target: "/", headers: [:], body: Data())
        XCTAssertEqual(response.statusCode, 403)
        response = await server.handleHTTPRequest(method: "GET", target: "/?token=wrong", headers: [:], body: Data())
        XCTAssertEqual(response.statusCode, 403)
    }

    func testTokenFromQueryHeaderAndBodyIsAccepted() async throws {
        let (server, directory) = try makeServer()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = await server.configureMockSessionForTesting(token: "token123")

        let query = await server.handleHTTPRequest(
            method: "GET",
            target: "/api/sources?token=token123",
            headers: [:],
            body: Data()
        )
        XCTAssertEqual(query.statusCode, 200)

        let header = await server.handleHTTPRequest(
            method: "GET",
            target: "/api/sources",
            headers: ["x-companion-token": "token123"],
            body: Data()
        )
        XCTAssertEqual(header.statusCode, 200)

        let body = await server.handleHTTPRequest(
            method: "GET",
            target: "/api/sources",
            headers: [:],
            body: Data("{\"token\":\"token123\"}".utf8)
        )
        XCTAssertEqual(body.statusCode, 200)
    }

    func testStoppedSessionRejectsFurtherRequests() async throws {
        let (server, directory) = try makeServer()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = await server.configureMockSessionForTesting(token: "token123")
        await server.stop()

        let response = await server.handleHTTPRequest(
            method: "GET",
            target: "/?token=token123",
            headers: [:],
            body: Data()
        )
        XCTAssertEqual(response.statusCode, 403)
    }

    func testCompanionPageUsesRendererAndKeepsToken() async throws {
        let (server, directory) = try makeServer()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = await server.configureMockSessionForTesting(token: "token123", targetSourceKey: "demo")

        let response = await server.handleHTTPRequest(
            method: "GET",
            target: "/?token=token123",
            headers: [:],
            body: Data()
        )
        XCTAssertEqual(response.statusCode, 200)
        XCTAssertEqual(response.contentType, "text/html; charset=utf-8")
        let html = try XCTUnwrap(String(data: response.body, encoding: .utf8))
        XCTAssertTrue(html.contains("const TOKEN = \"token123\";"))
        XCTAssertTrue(html.contains("id=\"sourceSelect\""))
    }

    func testEmptyBodySessionImportReturnsJSONError() async throws {
        let (server, directory) = try makeServer()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = await server.configureMockSessionForTesting(token: "token123")

        let response = await server.handleHTTPRequest(
            method: "POST",
            target: "/api/session?token=token123",
            headers: [:],
            body: Data()
        )
        XCTAssertEqual(response.statusCode, 400)
        let json = try jsonObject(from: response.body)
        XCTAssertEqual(json["ok"] as? Bool, false)
        XCTAssertEqual(json["error"] as? String, "Invalid JSON payload.")
    }

    func testUnknownRouteIsNotFound() async throws {
        let (server, directory) = try makeServer()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = await server.configureMockSessionForTesting(token: "token123")

        let response = await server.handleHTTPRequest(
            method: "GET",
            target: "/nope?token=token123",
            headers: [:],
            body: Data()
        )
        XCTAssertEqual(response.statusCode, 404)
    }

    func testIndexFetchInlineJSONKeepsHostileDescriptionOutOfPageHTML() async throws {
        let (server, directory) = try makeServer()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = await server.configureMockSessionForTesting(token: "token123")

        let hostileDescription = "<script>alert('desc')</script>"
        let indexJSON = """
        [{"name":"<img src=x onerror=alert(1)>","key":"evil","description":"<script>alert('desc')</script>","url":"https://example.com/evil.js"}]
        """
        let body = try JSONEncoder().encode(InlineIndexRequest(token: "token123", indexJSON: indexJSON))
        let response = await server.handleHTTPRequest(
            method: "POST",
            target: "/api/index/fetch",
            headers: [:],
            body: body
        )
        XCTAssertEqual(response.statusCode, 200)

        // The description travels as JSON data, not as page markup.
        let json = try jsonObject(from: response.body)
        let entries = try XCTUnwrap(json["entries"] as? [[String: Any]])
        XCTAssertEqual(entries.first?["description"] as? String, hostileDescription)

        let page = await server.handleHTTPRequest(
            method: "GET",
            target: "/?token=token123",
            headers: [:],
            body: Data()
        )
        let html = try XCTUnwrap(String(data: page.body, encoding: .utf8))
        XCTAssertFalse(html.contains("onerror=alert(1)"))
        XCTAssertFalse(html.contains(hostileDescription))
    }
}
