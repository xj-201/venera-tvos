import XCTest
@testable import VeneraCore

private enum SearchTimeoutError: Error { case timedOut }

/// Bounded wait so a missing `group.cancelAll()` fails fast instead of hanging CI.
private func withSearchTimeout<T: Sendable>(
    seconds: Double = 3,
    operation: @escaping @Sendable () async -> T
) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { await operation() }
        group.addTask {
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            throw SearchTimeoutError.timedOut
        }
        let result = try await group.next()
        group.cancelAll()
        return try XCTUnwrap(result)
    }
}

// MARK: - Test utilities

private final class AsyncSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func signal() {
        lock.lock()
        fired = true
        let pending = waiters
        waiters.removeAll()
        lock.unlock()
        for waiter in pending { waiter.resume() }
    }

    func wait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if fired {
                lock.unlock()
                continuation.resume()
            } else {
                waiters.append(continuation)
                lock.unlock()
            }
        }
    }
}

private final class SearchGate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, any Error>] = []
    private var forwardCount = 0

    func wait() async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                lock.lock()
                if isOpen {
                    lock.unlock()
                    continuation.resume(returning: ())
                    return
                }
                waiters.append(continuation)
                lock.unlock()
            }
        } onCancel: {
            lock.lock()
            if isOpen {
                lock.unlock()
                return
            }
            forwardCount += 1
            let pending = waiters
            waiters.removeAll()
            lock.unlock()
            for waiter in pending { waiter.resume(throwing: CancellationError()) }
        }
    }

    func open() {
        lock.lock()
        isOpen = true
        let pending = waiters
        waiters.removeAll()
        lock.unlock()
        for waiter in pending { waiter.resume(returning: ()) }
    }

    func observedForwardCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return forwardCount
    }
}

private final class GatedSearchTransport: JSHTTPTransport, @unchecked Sendable {
    let entered = AsyncSignal()
    private let gate = SearchGate()

    func sendRequest(_ request: JSHTTPRequest) async throws -> JSHTTPResponse {
        entered.signal()
        try await gate.wait()
        return JSHTTPResponse(statusCode: 200, headers: [:], bodyText: "{}")
    }

    func open() { gate.open() }
    func observedForwardCount() -> Int { gate.observedForwardCount() }
}

private final class ImmediateSearchTransport: JSHTTPTransport, Sendable {
    func sendRequest(_ request: JSHTTPRequest) async throws -> JSHTTPResponse {
        JSHTTPResponse(statusCode: 200, headers: [:], bodyText: "{}")
    }
}

final class AggregatedSearchCancellationTests: XCTestCase {
    /// A lost `CheckedContinuation` makes `swift test` hang until the CI runner is
    /// killed (GitHub allows 6h). A per-test allowance turns that into a fast failure
    /// that names the offending test instead.
    override func setUp() {
        super.setUp()
        executionTimeAllowance = 30
    }

    private static func repoInitJSURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources/init.js")
    }

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("venera-search-cancel-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func gatedSource(key: String) -> String {
        """
        class \(key)Source extends ComicSource {
            name = "\(key)"
            key = "\(key)"
            version = "1.0.0"
            minAppVersion = "1.0.0"
            search = {
                load: async (keyword, options, page) => {
                    await Network.get('https://gate.example/' + keyword, {});
                    return {
                        comics: [ new Comic({ id: '\(key)_\' + keyword, title: keyword, cover: 'https://example.com/c.jpg', tags: [] }) ],
                        maxPage: 1
                    };
                }
            }
        }
        """
    }

    private func immediateSource(key: String) -> String {
        """
        class \(key)Source extends ComicSource {
            name = "\(key)"
            key = "\(key)"
            version = "1.0.0"
            minAppVersion = "1.0.0"
            search = {
                load: async (keyword, options, page) => ({
                    comics: [ new Comic({ id: '\(key)_\' + keyword, title: keyword, cover: 'https://example.com/c.jpg', tags: [] }) ],
                    maxPage: 1
                })
            }
        }
        """
    }

    /// Cancelling an aggregated search ends every child task promptly and reports
    /// cancellation for each source (proves group.cancelAll + child checkpoints).
    func testCancelSearchAllEndsAllChildren() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let transport = GatedSearchTransport()
        let manager = ComicSourceManager(
            sourcesDirectory: dir,
            initScriptURL: Self.repoInitJSURL(),
            httpTransport: transport
        )
        try await manager.importSource(script: gatedSource(key: "gatea"), fileName: "gatea.js")
        try await manager.importSource(script: gatedSource(key: "gateb"), fileName: "gateb.js")
        let sources = await manager.searchSources()
        XCTAssertEqual(sources.count, 2)

        let service = AggregatedSearchService(sourceManager: manager)
        let searchTask = Task {
            await service.searchAll(keyword: "hello", sources: sources)
        }

        await transport.entered.wait()
        await transport.entered.wait()
        searchTask.cancel()

        let groups = try await withSearchTimeout { await searchTask.value }
        XCTAssertEqual(groups.count, 2)
        for group in groups {
            if case .failed(let message) = group.status {
                XCTAssertTrue(message.localizedCaseInsensitiveContains("cancel"))
            } else {
                XCTFail("expected cancelled group for \(group.sourceKey)")
            }
        }
        XCTAssertGreaterThanOrEqual(transport.observedForwardCount(), 1)
    }

    /// Normal multi-source search keeps the original source order regardless of
    /// completion order (regression guard for the cancellation refactor).
    func testSearchAllPreservesSourceOrder() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let manager = ComicSourceManager(
            sourcesDirectory: dir,
            initScriptURL: Self.repoInitJSURL(),
            httpTransport: ImmediateSearchTransport()
        )
        try await manager.importSource(script: immediateSource(key: "alpha"), fileName: "alpha.js")
        try await manager.importSource(script: immediateSource(key: "beta"), fileName: "beta.js")
        let sources = await manager.searchSources()
        let orderedKeys = sources.map(\.key)

        let service = AggregatedSearchService(sourceManager: manager)
        let groups = try await withSearchTimeout {
            await service.searchAll(keyword: "hi", sources: sources)
        }
        XCTAssertEqual(groups.map(\.sourceKey), orderedKeys)
        XCTAssertTrue(groups.allSatisfy { if case .loaded = $0.status { return true }; return false })
    }

    /// A cancelled search never occupies a later search: the next call still loads.
    func testNewSearchIsNotBlockedByCancelledGeneration() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let transport = GatedSearchTransport()
        let manager = ComicSourceManager(
            sourcesDirectory: dir,
            initScriptURL: Self.repoInitJSURL(),
            httpTransport: transport
        )
        try await manager.importSource(script: gatedSource(key: "reuse"), fileName: "reuse.js")
        let sources = await manager.searchSources()
        let service = AggregatedSearchService(sourceManager: manager)

        let first = Task { await service.searchAll(keyword: "first", sources: sources) }
        await transport.entered.wait()
        first.cancel()
        _ = try await withSearchTimeout { await first.value }

        transport.open()
        let second = try await withSearchTimeout {
            await service.searchAll(keyword: "second", sources: sources)
        }
        XCTAssertEqual(second.count, 1)
        XCTAssertTrue(second.allSatisfy { if case .loaded = $0.status { return true }; return false })
    }
}
