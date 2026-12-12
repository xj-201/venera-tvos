import XCTest
@testable import VeneraCore

#if canImport(JavaScriptCore)

// MARK: - Deterministic test doubles (no sleeps)

/// HTTP transport that suspends each request on a gate named by the URL's last
/// path component, mirroring `GateHTTPTransport` in `ViewModelGenerationTests`.
private actor CancellationGateHTTPTransport: JSHTTPTransport {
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

    func waitForArrivals(_ count: Int) async {
        while arrivals.count < count {
            await withCheckedContinuation { arrivalWaiters.append($0) }
        }
    }

    func release(_ gate: String, body: String = "{\"ok\":true}") {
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

/// Log delegate that resumes waiters when a JS `console.log('<signal>')` fires.
private final class SignalLogDelegate: JSLogDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var fired: Set<String> = []
    private var waiters: [String: [CheckedContinuation<Void, Never>]] = [:]

    func log(level: JSLogLevel, title: String, content: String) {
        lock.lock()
        let wasFired = fired.contains(content)
        fired.insert(content)
        let pending = wasFired ? [] : (waiters.removeValue(forKey: content) ?? [])
        lock.unlock()
        for waiter in pending {
            waiter.resume()
        }
    }

    func wait(for signal: String) async {
        let needsWait = lock.withLock { !fired.contains(signal) }
        guard needsWait else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if fired.contains(signal) {
                lock.unlock()
                continuation.resume()
            } else {
                waiters[signal, default: []].append(continuation)
                lock.unlock()
            }
        }
    }
}

private final class LockCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func increment() {
        lock.lock()
        value += 1
        lock.unlock()
    }

    var current: Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

// MARK: - Cancellation core tests

final class JSEngineCancellationCoreTests: XCTestCase {
    private static func repoInitJSURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources/init.js")
    }

    private func makeEngine(
        transport: CancellationGateHTTPTransport? = nil,
        logDelegate: SignalLogDelegate? = nil
    ) -> JSEngine {
        JSEngine(
            initScriptURL: Self.repoInitJSURL(),
            dependencies: JSBridgeDependencies(
                httpTransport: transport ?? UnconfiguredJSHTTPTransport(),
                logDelegate: logDelegate ?? PrintJSLogDelegate()
            )
        )
    }

    /// 1. Cancelling while the JS Promise is still pending (HTTP gate never released)
    /// resumes the caller as `.cancelled` and removes the operation from the registry.
    func testCancellationWhileHTTPPromisePending() async throws {
        let transport = CancellationGateHTTPTransport()
        let engine = makeEngine(transport: transport)
        try await engine.ensureInitialized()

        let task = Task {
            try await engine.evaluateJSON(
                "(async () => { const r = await Network.get('https://gate.test/cancel_me', {}); return r.status; })()"
            )
        }
        await transport.waitForArrivals(1)
        task.cancel()

        do {
            _ = try await task.value
            XCTFail("Expected .cancelled for a pending HTTP Promise")
        } catch let error as AppError {
            XCTAssertEqual(error, .cancelled)
        }
    }

    /// 2. A never-settling Promise (`new Promise(() => {})`) is cooperatively cancelled.
    /// A `console.log` gate confirms JS execution started before cancelling, without sleep.
    func testCancellationOfNeverSettlingPromise() async throws {
        let logs = SignalLogDelegate()
        let engine = makeEngine(logDelegate: logs)
        try await engine.ensureInitialized()

        let task = Task {
            try await engine.evaluateVoid("""
            (async () => {
                console.log('__never_settles__');
                return await new Promise(() => {});
            })()
            """)
        }
        await logs.wait(for: "__never_settles__")
        task.cancel()

        do {
            try await task.value
            XCTFail("Expected .cancelled for a never-settling Promise")
        } catch let error as AppError {
            XCTAssertEqual(error, .cancelled)
        }
    }

    /// 3. resolve / reject / cancel racing on the same operation completes exactly once.
    /// A double resume would crash the checked continuation; looping exercises all orders.
    /// No `try?` here: every outcome is asserted explicitly (`.cancelled` for the
    /// raced operation, `.success` for the two trigger evaluates).
    func testResolveRejectCancelRaceCompletesOnce() async throws {
        let logs = SignalLogDelegate()
        let engine = makeEngine(logDelegate: logs)
        try await engine.ensureInitialized()

        for iteration in 0..<8 {
            let resolveName = "__raceResolve_\(iteration)"
            let rejectName = "__raceReject_\(iteration)"
            let readySignal = "__race_ready_\(iteration)__"
            let task = Task {
                try await engine.evaluateJSON("""
                new Promise((resolve, reject) => {
                    globalThis.\(resolveName) = resolve;
                    globalThis.\(rejectName) = reject;
                    console.log('\(readySignal)');
                })
                """)
            }
            await logs.wait(for: readySignal)

            // Return Result so assertions run on the test task instead of swallowing
            // trigger errors inside a fire-and-forget Task.
            let resolveTask = Task<Result<Void, any Error>, Never> {
                do {
                    try await engine.evaluateVoid("globalThis.\(resolveName)(42)")
                    return .success(())
                } catch {
                    return .failure(error)
                }
            }
            let rejectTask = Task<Result<Void, any Error>, Never> {
                do {
                    try await engine.evaluateVoid("globalThis.\(rejectName)('boom')")
                    return .success(())
                } catch {
                    return .failure(error)
                }
            }
            task.cancel()

            do {
                _ = try await task.value
                XCTFail("Expected .cancelled in a resolve/reject/cancel race")
            } catch let error as AppError {
                XCTAssertEqual(error, .cancelled)
            }
            if case .failure(let error) = await resolveTask.value {
                XCTFail("resolve trigger unexpectedly threw: \(error)")
            }
            if case .failure(let error) = await rejectTask.value {
                XCTFail("reject trigger unexpectedly threw: \(error)")
            }
        }
    }

    /// 4. `reset()` cancels in-flight operations and bumps the generation so a late
    /// callback from the old context cannot land in the new context.
    func testResetCancelsStaleComputeAndNewContextStillWorks() async throws {
        let logs = SignalLogDelegate()
        let engine = makeEngine(logDelegate: logs)
        try await engine.ensureInitialized()

        let computeTask = Task {
            try await engine.evaluateCompute(
                functionSource: """
                (a) => new Promise(resolve => {
                    globalThis.__staleResolve = resolve;
                    console.log('__compute_ready__');
                })
                """,
                arguments: [.int(1)]
            )
        }
        await logs.wait(for: "__compute_ready__")
        try await engine.reset()

        do {
            _ = try await computeTask.value
            XCTFail("A stale compute operation must be cancelled by reset")
        } catch let error as AppError {
            XCTAssertEqual(error, .cancelled)
        }

        let value = try await engine.evaluateJSON("1 + 1")
        XCTAssertEqual(value.intValue, 2)
    }

    /// 5. Consecutive `evaluate` calls with distinct keys still reuse the cached
    /// `init.js` text: the counting loader fires once across different scripts.
    /// Each iteration uses a unique script + sourceURL so a per-key cache cannot
    /// make the "read once" assertion pass falsely. This case proves that
    /// consecutive evaluate calls across different keys still read init.js once.
    func testRepeatedEvaluateUsesCachedInitScriptText() async throws {
        let counter = LockCounter()
        let engine = JSEngine(
            initScriptLoader: {
                counter.increment()
                return try String(contentsOf: Self.repoInitJSURL(), encoding: .utf8)
            }
        )
        try await engine.ensureInitialized()
        for iteration in 0..<8 {
            let value = try await engine.evaluateJSON(
                "\(iteration) + 1",
                sourceURL: URL(string: "venera://cache-test/\(iteration).js")
            )
            XCTAssertEqual(value.intValue, iteration + 1)
        }
        XCTAssertEqual(counter.current, 1)
    }

    /// 6. Cancel arrives first, then the Promise settles. The continuation must be
    /// resumed exactly once as `.cancelled`, the late callback must never reach the
    /// user transform, and no double-resume may occur. The test-only resume hook
    /// makes "resumed once" directly observable instead of relying on a checked-
    /// continuation crash to reveal a regression.
    func testCancelThenLateResolveResumesExactlyOnce() async throws {
        for iteration in 0..<8 {
            let logs = SignalLogDelegate()
            let resumeCount = LockCounter()
            let transformCount = LockCounter()
            let engine = JSEngine(
                initScriptLoader: {
                    try String(contentsOf: Self.repoInitJSURL(), encoding: .utf8)
                },
                dependencies: JSBridgeDependencies(logDelegate: logs),
                resumeHook: { resumeCount.increment() }
            )
            try await engine.ensureInitialized()
            let baseline = resumeCount.current

            let resolveName = "__lateResolve_\(iteration)"
            let readySignal = "__late_ready_\(iteration)__"
            let task = Task {
                try await engine.evaluate("""
                new Promise((resolve) => {
                    globalThis.\(resolveName) = resolve;
                    console.log('\(readySignal)');
                })
                """) { value, _, _ in
                    transformCount.increment()
                    return ArrayBufferBridge.toSendableJSON(value)
                }
            }
            await logs.wait(for: readySignal)
            task.cancel()

            do {
                _ = try await task.value
                XCTFail("Expected .cancelled when cancellation precedes settlement")
            } catch let error as AppError {
                XCTAssertEqual(error, .cancelled)
            }
            // The cancel path is the only resume so far, and transform never ran.
            XCTAssertEqual(resumeCount.current - baseline, 1)
            XCTAssertEqual(transformCount.current, 0)

            // The Promise settles only now. Generation/registry guards must drop it.
            do {
                try await engine.evaluateVoid("globalThis.\(resolveName)(42)")
            } catch {
                XCTFail("Late resolve trigger unexpectedly threw: \(error)")
            }
            // Serial-queue barrier: guarantees the late `then` handler has drained.
            await engine.releaseImageHook(hookToken: "__barrier__")
            // Only cancel + the trigger operation resumed; the late resolve added none.
            XCTAssertEqual(resumeCount.current - baseline, 2)
            XCTAssertEqual(transformCount.current, 0)

            // Same guarantee on the reject path: a fresh operation cancelled before
            // its Promise rejects must likewise resume once and skip transform.
            let rejectName = "__lateReject_\(iteration)"
            let rejectReady = "__late_reject_ready_\(iteration)__"
            let rejectTask = Task {
                try await engine.evaluate("""
                new Promise((_, reject) => {
                    globalThis.\(rejectName) = reject;
                    console.log('\(rejectReady)');
                })
                """) { value, _, _ in
                    transformCount.increment()
                    return ArrayBufferBridge.toSendableJSON(value)
                }
            }
            await logs.wait(for: rejectReady)
            rejectTask.cancel()
            do {
                _ = try await rejectTask.value
                XCTFail("Expected .cancelled when cancellation precedes rejection")
            } catch let error as AppError {
                XCTAssertEqual(error, .cancelled)
            }
            XCTAssertEqual(resumeCount.current - baseline, 3)
            do {
                try await engine.evaluateVoid("globalThis.\(rejectName)('boom')")
            } catch {
                XCTFail("Late reject trigger unexpectedly threw: \(error)")
            }
            await engine.releaseImageHook(hookToken: "__barrier__")
            XCTAssertEqual(resumeCount.current - baseline, 4)
            XCTAssertEqual(transformCount.current, 0)
        }
    }
}

#else

final class JSEngineCancellationCoreTests: XCTestCase {
    func testRequiresJavaScriptCore() throws {
        throw XCTSkip("Requires Apple JavaScriptCore framework")
    }
}

#endif
