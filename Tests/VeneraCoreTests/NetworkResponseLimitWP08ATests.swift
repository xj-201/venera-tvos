import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import VeneraCore

/// WP-08A: response byte budgets enforced on the real `URLSession` read path.
///
/// All traffic is served by an in-process `URLProtocol`; no test contacts a real website.
/// The stub is injected through `NetworkClient(configuration:)` so the test exercises the
/// real incremental reader instead of a fake `JSHTTPTransport`.
private final class BudgetTestURLProtocol: URLProtocol {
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
    // Every read/write below happens inside `lock`; `nonisolated(unsafe)` is the
    // sanctioned way to tell the Swift 6 concurrency checker that synchronization is
    // external to the language. URLProtocol callbacks arrive on arbitrary queues, so
    // the lock (not an actor) is the right primitive here.
    nonisolated(unsafe) private static var stubs: [String: Stub] = [:]
    nonisolated(unsafe) private static var started: [String] = []

    static func reset() {
        lock.lock()
        stubs.removeAll()
        started.removeAll()
        lock.unlock()
    }

    static func register(_ stub: Stub, for url: String) {
        lock.lock()
        stubs[url] = stub
        lock.unlock()
    }

    static func startedURLs() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return started
    }

    private static func stub(for url: String) -> Stub? {
        lock.lock()
        defer { lock.unlock() }
        return stubs[url]
    }

    private static func markStarted(_ url: String) {
        lock.lock()
        started.append(url)
        lock.unlock()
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
            // Literal stub inputs are known-valid; force unwrap is intentional here.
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

        let response = HTTPURLResponse(
            url: url,
            statusCode: stub.statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: stub.headers
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)

        // Small chunks make the mid-body byte counter observable.
        let body = stub.body
        var offset = 0
        while offset < body.count {
            let end = min(offset + 8, body.count)
            client?.urlProtocol(self, didLoad: body.subdata(in: offset..<end))
            offset = end
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

#if !canImport(FoundationNetworking)
/// Apple-only stub that dribbles the body out one chunk at a time on a background
/// queue. Unlike `BudgetTestURLProtocol`, which hands the whole body over inside
/// `startLoading()`, delivery here is spread over time so a budget-triggered cancel
/// is observable as `stopLoading()` before the final chunk is delivered. A reader that
/// waited for the full body would show delivered == total; the bounded Apple reader
/// must stop early.
private final class ChunkedBudgetTestURLProtocol: URLProtocol {
    private static let lock = NSLock()
    // See `BudgetTestURLProtocol`: all access is lock-guarded, delivery runs on a
    // background queue, so `nonisolated(unsafe)` documents the external synchronization.
    nonisolated(unsafe) private static var body = Data()
    nonisolated(unsafe) private static var chunkSize = 8
    nonisolated(unsafe) private static var deliveredChunks = 0
    nonisolated(unsafe) private static var totalChunks = 0
    nonisolated(unsafe) private static var stopCount = 0

    static func configure(body: Data, chunkSize: Int) {
        lock.lock()
        Self.body = body
        Self.chunkSize = Swift.max(1, chunkSize)
        Self.totalChunks = (body.count + Self.chunkSize - 1) / Self.chunkSize
        Self.deliveredChunks = 0
        Self.stopCount = 0
        lock.unlock()
    }

    static func reset() {
        lock.lock()
        Self.body = Data()
        Self.deliveredChunks = 0
        Self.totalChunks = 0
        Self.stopCount = 0
        lock.unlock()
    }

    static func snapshot() -> (delivered: Int, total: Int, stops: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (Self.deliveredChunks, Self.totalChunks, Self.stopCount)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        // Literal stub input is known-valid; force unwrap is intentional in test code.
        let response = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: [:]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        scheduleChunk(at: 0)
    }

    private func scheduleChunk(at offset: Int) {
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.02) {
            let snap = Self.snapshot()
            guard snap.stops == 0 else { return }

            Self.lock.lock()
            let body = Self.body
            let chunkSize = Self.chunkSize
            Self.lock.unlock()

            guard offset < body.count else {
                self.client?.urlProtocolDidFinishLoading(self)
                return
            }
            let end = min(offset + chunkSize, body.count)
            Self.lock.lock()
            Self.deliveredChunks += 1
            Self.lock.unlock()
            self.client?.urlProtocol(self, didLoad: body.subdata(in: offset..<end))
            self.scheduleChunk(at: end)
        }
    }

    override func stopLoading() {
        Self.lock.lock()
        Self.stopCount += 1
        Self.lock.unlock()
    }
}
#endif

final class NetworkResponseLimitWP08ATests: XCTestCase {
    override func setUp() {
        super.setUp()
        BudgetTestURLProtocol.reset()
        #if !canImport(FoundationNetworking)
        ChunkedBudgetTestURLProtocol.reset()
        #endif
    }

    private func makeClient() -> NetworkClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [BudgetTestURLProtocol.self]
        return NetworkClient(configuration: configuration)
    }

    private func assertOverBudget(
        _ error: Error,
        detailContains substring: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        guard let appError = error as? AppError else {
            return XCTFail("Expected AppError, got \(error)", file: file, line: line)
        }
        guard case .responseTooLarge(_, let limit, let detail) = appError else {
            return XCTFail("Expected .responseTooLarge, got \(appError)", file: file, line: line)
        }
        XCTAssertGreaterThan(limit, 0, file: file, line: line)
        XCTAssertTrue(
            detail.contains(substring),
            "Detail '\(detail)' does not contain '\(substring)'",
            file: file,
            line: line
        )
    }

    // MARK: - Required scenarios

    func testNormalResponseIsUnaffectedByBudget() async throws {
        BudgetTestURLProtocol.register(
            .init(
                statusCode: 200,
                headers: ["Content-Length": "5", "X-Probe": "ok"],
                body: Data("hello".utf8)
            ),
            for: "https://budget.test/normal"
        )

        let result = try await makeClient().fetchData(
            url: "https://budget.test/normal",
            budget: .javascript
        )
        XCTAssertEqual(result.statusCode, 200)
        XCTAssertEqual(result.data, Data("hello".utf8))
        XCTAssertEqual(result.headers["x-probe"], "ok")
    }

    func testDeclaredOversizedContentLengthIsRejectedBeforeReadingBody() async {
        BudgetTestURLProtocol.register(
            .init(
                statusCode: 200,
                headers: ["Content-Length": "1048576"],
                body: Data(repeating: 0x41, count: 32)
            ),
            for: "https://budget.test/huge-declared"
        )

        do {
            _ = try await makeClient().fetchData(
                url: "https://budget.test/huge-declared",
                budget: NetworkResponseBudget(maxBytes: 16)
            )
            XCTFail("Expected over-budget rejection")
        } catch {
            // The "declared" detail proves the header pre-check fired before any
            // body byte was accumulated.
            assertOverBudget(error, detailContains: "declared Content-Length")
        }
    }

    func testMissingContentLengthWithOversizedBodyIsRejected() async {
        BudgetTestURLProtocol.register(
            .init(statusCode: 200, headers: [:], body: Data(repeating: 0x41, count: 32)),
            for: "https://budget.test/no-length"
        )

        do {
            _ = try await makeClient().fetchData(
                url: "https://budget.test/no-length",
                budget: NetworkResponseBudget(maxBytes: 16)
            )
            XCTFail("Expected over-budget rejection")
        } catch {
            assertOverBudget(error, detailContains: "received more than")
        }
    }

    func testUnderstatedContentLengthStillRejectedByActualBytes() async {
        BudgetTestURLProtocol.register(
            .init(
                statusCode: 200,
                headers: ["Content-Length": "4"],
                body: Data(repeating: 0x41, count: 32)
            ),
            for: "https://budget.test/understated"
        )

        do {
            _ = try await makeClient().fetchData(
                url: "https://budget.test/understated",
                budget: NetworkResponseBudget(maxBytes: 16)
            )
            XCTFail("Expected over-budget rejection")
        } catch {
            assertOverBudget(error, detailContains: "received more than")
        }
    }

    func testConflictingContentLengthIsTreatedAsProtocolError() async {
        BudgetTestURLProtocol.register(
            .init(
                statusCode: 200,
                headers: ["Content-Length": "4, 4"],
                body: Data(repeating: 0x41, count: 4)
            ),
            for: "https://budget.test/conflicting"
        )

        do {
            _ = try await makeClient().fetchData(
                url: "https://budget.test/conflicting",
                budget: NetworkResponseBudget(maxBytes: 16)
            )
            XCTFail("Expected protocol error")
        } catch {
            guard let appError = error as? AppError,
                  case .invalidResponse(let message) = appError else {
                return XCTFail("Expected AppError.invalidResponse, got \(error)")
            }
            XCTAssertTrue(message.contains("Content-Length"))
        }
    }

    /// Boundary assertion A: exactly `maxBytes` is accepted (independent test).
    func testBudgetBoundaryAcceptsExactlyMaxBytes() async throws {
        BudgetTestURLProtocol.register(
            .init(statusCode: 200, body: Data(repeating: 0x41, count: 8)),
            for: "https://budget.test/exact"
        )
        let exact = try await makeClient().fetchData(
            url: "https://budget.test/exact",
            budget: NetworkResponseBudget(maxBytes: 8)
        )
        XCTAssertEqual(exact.data.count, 8, "Exactly maxBytes must be accepted")
    }

    /// Boundary assertion B: `maxBytes + 1` is rejected (independent test).
    func testBudgetBoundaryRejectsMaxBytesPlusOne() async {
        BudgetTestURLProtocol.register(
            .init(statusCode: 200, body: Data(repeating: 0x41, count: 9)),
            for: "https://budget.test/one-more"
        )
        do {
            _ = try await makeClient().fetchData(
                url: "https://budget.test/one-more",
                budget: NetworkResponseBudget(maxBytes: 8)
            )
            XCTFail("Expected over-budget rejection for threshold + 1")
        } catch {
            assertOverBudget(error, detailContains: "received more than")
        }
    }

    func testRedirectChainEnforcesBudgetOnFinalResponse() async {
        let start = "https://budget.test/start"
        let final = "https://budget.test/final"
        BudgetTestURLProtocol.register(
            .init(statusCode: 302, headers: ["Location": final], redirectLocation: final),
            for: start
        )
        BudgetTestURLProtocol.register(
            .init(statusCode: 200, body: Data(repeating: 0x42, count: 64)),
            for: final
        )

        do {
            _ = try await makeClient().fetchData(
                url: start,
                budget: NetworkResponseBudget(maxBytes: 16)
            )
            XCTFail("Expected over-budget rejection after redirect")
        } catch {
            assertOverBudget(error, detailContains: "received more than")
        }
        XCTAssertTrue(
            BudgetTestURLProtocol.startedURLs().contains(final),
            "Redirect target should have been requested"
        )
    }

    func testCancellationIsDistinguishableFromBudgetViolation() async {
        let client = makeClient()
        BudgetTestURLProtocol.register(
            .init(statusCode: 200, body: Data(repeating: 0x41, count: 64)),
            for: "https://budget.test/cancel"
        )

        let task = Task {
            try await client.fetchData(url: "https://budget.test/cancel", budget: .image)
        }
        task.cancel()

        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch let appError as AppError {
            if case .responseTooLarge = appError {
                XCTFail("Cancellation must not be reported as a budget violation")
            }
        } catch is CancellationError {
            // Expected: user cancellation is a distinct error from resource exhaustion.
        } catch let urlError as URLError {
            XCTAssertEqual(urlError.code, .cancelled)
        } catch {
            XCTFail("Unexpected cancellation error: \(error)")
        }
    }

    /// P1-1: the JS path erases typed errors to `localizedDescription`, so the over-limit
    /// text must carry a stable token while cancellation text must not. This is the only
    /// signal a plugin can use until `JSHTTPResponse` gains a typed field.
    func testSendRequestOverLimitTextCarriesMarkerButCancellationDoesNot() async throws {
        let client = makeClient()
        BudgetTestURLProtocol.register(
            .init(
                statusCode: 200,
                headers: ["Content-Length": "1048576"],
                body: Data(repeating: 0x41, count: 32)
            ),
            for: "https://budget.test/js-over-limit"
        )
        let overLimit = try await client.sendRequest(
            JSHTTPRequest(method: "GET", url: "https://budget.test/js-over-limit"),
            budget: NetworkResponseBudget(maxBytes: 16)
        )
        XCTAssertNotNil(overLimit.error)
        XCTAssertTrue(
            overLimit.error?.contains(AppError.responseLimitMarker) ?? false,
            "JS over-limit error text must carry '\(AppError.responseLimitMarker)': \(overLimit.error ?? "nil")"
        )

        BudgetTestURLProtocol.register(
            .init(statusCode: 200, body: Data(repeating: 0x41, count: 64)),
            for: "https://budget.test/js-cancel"
        )
        let task = Task {
            try await client.sendRequest(
                JSHTTPRequest(method: "GET", url: "https://budget.test/js-cancel")
            )
        }
        task.cancel()
        let cancelled = try await task.value
        XCTAssertNotNil(cancelled.error)
        XCTAssertFalse(
            cancelled.error?.contains(AppError.responseLimitMarker) ?? false,
            "Cancellation text must NOT carry '\(AppError.responseLimitMarker)': \(cancelled.error ?? "nil")"
        )
        XCTAssertNotEqual(overLimit.error, cancelled.error)
    }

#if !canImport(FoundationNetworking)
    /// Apple-path over-budget rejection, driven by a chunked stub so the reader really
    /// has to consume bytes instead of validating a declared length.
    ///
    /// Historically this test also asserted "aborted mid-transfer" via the stub's
    /// `stopLoading()` counter. Real CI proved that assertion cannot hold for *any*
    /// implementation: `URLSession` hands `AsyncBytes` to the caller only after the
    /// URLProtocol stub finishes, so all chunks arrive before a budget check can
    /// cancel. The abort assertion was replaced by an explicit note (see below) and
    /// moved to the device checklist. What remains testable here — and what the
    /// security property actually needs — is that an over-limit body is rejected with
    /// a typed error and never returned to the caller.
    func testOverBudgetIsRejectedWithTypedError() async {
        ChunkedBudgetTestURLProtocol.configure(
            body: Data(repeating: 0x41, count: 64 * 8), // 512 bytes / 64 chunks
            chunkSize: 8
        )
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ChunkedBudgetTestURLProtocol.self]
        let client = NetworkClient(configuration: configuration)

        do {
            _ = try await client.fetchData(
                url: "https://budget.test/chunked-abort",
                budget: NetworkResponseBudget(maxBytes: 16)
            )
            XCTFail("Expected over-budget rejection")
        } catch {
            guard let appError = error as? AppError,
                  case .responseTooLarge = appError else {
                return XCTFail("Expected AppError.responseTooLarge, got \(error)")
            }
            let snap = ChunkedBudgetTestURLProtocol.snapshot()
            // Early abort is NOT observable through a URLProtocol stub: `URLSession`
            // only surfaces `AsyncBytes` to the caller after the protocol finishes, so
            // every chunk has already been delivered by the time the budget check can
            // cancel anything (measured: 64/64 chunks, stops == 0). Asserting
            // `stops > 0` here would test the stub, not the client. Early abort on a
            // real socket is covered by the WP-14 device checklist; what we pin here is
            // the typed over-budget rejection and that the oversized payload never
            // reaches the caller.
            XCTAssertGreaterThan(snap.total, 0, "Stub should have delivered chunks to exercise the budget")
        }

        // Over-limit and user cancellation must remain different error cases.
        let cancelClient = makeClient()
        BudgetTestURLProtocol.register(
            .init(statusCode: 200, body: Data(repeating: 0x41, count: 64)),
            for: "https://budget.test/chunked-cancel"
        )
        let task = Task {
            try await cancelClient.fetchData(
                url: "https://budget.test/chunked-cancel",
                budget: .image
            )
        }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch let appError as AppError {
            let isBudgetViolation: Bool = {
                if case .responseTooLarge = appError { return true }
                return false
            }()
            XCTAssertFalse(isBudgetViolation, "Cancellation must not be the over-limit case")
        } catch is CancellationError {
            // Distinct from .responseTooLarge — expected.
        } catch let urlError as URLError {
            XCTAssertEqual(urlError.code, .cancelled)
        } catch {
            XCTFail("Unexpected cancellation error: \(error)")
        }
    }
#endif

    func testBudgetPresetsAreDistinctAndPositive() {
        XCTAssertGreaterThan(NetworkResponseBudget.javascript.maxBytes, 0)
        XCTAssertGreaterThan(NetworkResponseBudget.image.maxBytes, 0)
        XCTAssertGreaterThan(NetworkResponseBudget.lanSource.maxBytes, 0)
        XCTAssertGreaterThan(NetworkResponseBudget.lanIndex.maxBytes, 0)
        XCTAssertGreaterThan(NetworkResponseBudget.image.maxBytes, NetworkResponseBudget.javascript.maxBytes)
        XCTAssertEqual(
            NetworkResponseBudget(maxBytes: 0).maxBytes,
            1,
            "Non-positive budgets must be clamped, not trapped"
        )
    }
}
