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
                if Task.isCancelled {
                    // already-cancelled-at-entry: onCancel ran synchronously when the
                    // handler was installed, before this body registered a waiter, so
                    // it bumped forwardCount but resumed nobody. Resume here, but do
                    // NOT bump the counter again (that would double-count one cancel).
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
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
    private let gate = SearchGate()
    private let lock = NSLock()
    private var enteredCount = 0

    func sendRequest(_ request: JSHTTPRequest) async throws -> JSHTTPResponse {
        lock.lock()
        enteredCount += 1
        lock.unlock()
        try await gate.wait()
        return JSHTTPResponse(statusCode: 200, headers: [:], bodyText: "{}")
    }

    /// Observable state used by the test's deadline-bounded poll. No continuation is
    /// fired from `sendRequest`, so a request that never starts cannot hang the test.
    func observedEnteredCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return enteredCount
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
    /// Polls observable state with a hard deadline; a never-true condition is a
    /// named XCTFail instead of a permanently suspended test.
    private func waitUntil(
        _ label: String,
        timeout: TimeInterval = 3,
        _ condition: @Sendable () async -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("Timed out after \(timeout)s waiting for: \(label)")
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

        // Wait until BOTH child requests have actually entered the gate. If a source
        // never issues its request, the deadline poll fails the test instead of
        // suspending forever on a continuation.
        await waitUntil("both gated search requests entered") {
            transport.observedEnteredCount() >= 2
        }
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
        // The transport Task is now cancelled as part of forwarding this search's
        // cancellation into the HTTP layer, so gate.wait()'s onCancel really fires.
        XCTAssertGreaterThanOrEqual(transport.observedForwardCount(), 1)
    }

    /// Regression for the gate stub itself: a wait entered on an already-cancelled
    /// task must throw promptly and count one forward, not leave a waiter hanging
    /// because onCancel ran before the continuation was registered.
    func testSearchGateAlreadyCancelledWaitThrowsOnce() async throws {
        let gate = SearchGate()
        let cancelled = Task { try await gate.wait() }
        cancelled.cancel()
        let threwCancellation: Bool = try await withSearchTimeout {
            do {
                try await cancelled.value
                return false
            } catch is CancellationError {
                return true
            } catch {
                return false
            }
        }
        XCTAssertTrue(threwCancellation)
        XCTAssertEqual(gate.observedForwardCount(), 1)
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
        await waitUntil("first gated search request entered") {
            transport.observedEnteredCount() >= 1
        }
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
