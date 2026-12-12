import XCTest
@testable import VeneraCore

#if canImport(JavaScriptCore)
import JavaScriptCore

// MARK: - Test utilities

/// A gate whose `wait()` throws `CancellationError` when the awaiting Task is cancelled,
/// so tests can prove cancellation was forwarded into the HTTP transport Task. The
/// cancellation count is observable state that the test polls with a deadline.
private final class CancellableGate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var isCancelled = false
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
                if isCancelled {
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
            isCancelled = true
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

private struct GateHTTPTransport: JSHTTPTransport {
    let gate: CancellableGate
    let response: JSHTTPResponse

    func sendRequest(_ request: JSHTTPRequest) async throws -> JSHTTPResponse {
        try await gate.wait()
        return response
    }
}

/// A transport that deliberately IGNORES cancellation: it never throws
/// `CancellationError`. When the caller's Task is cancelled it keeps sleeping for
/// a short delay, then returns a normal response. This models a real HTTP reply
/// that was already in flight when `reset()` cancelled the bridge Task, so the
/// bridge must rely on `isHTTPOperationActive` (not a transport throw) to drop
/// the late response.
///
/// Completion is published as a counted, lock-protected value so tests poll it
/// with a deadline instead of awaiting a continuation that might be lost.
private final class IgnoreCancellationTransport: JSHTTPTransport, @unchecked Sendable {
    private let delaySeconds: Double
    private let response: JSHTTPResponse
    private let lock = NSLock()
    private var returnCount = 0

    init(delaySeconds: Double = 0.04, response: JSHTTPResponse) {
        self.delaySeconds = delaySeconds
        self.response = response
    }

    func sendRequest(_ request: JSHTTPRequest) async throws -> JSHTTPResponse {
        // Intentionally ignore Task cancellation. A dispatch-after continuation is
        // NOT cancellation-aware (unlike `Task.sleep`), so the response is produced
        // after a real delay even though `reset()` cancelled the caller's Task.
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().asyncAfter(deadline: .now() + delaySeconds) {
                continuation.resume()
            }
        }
        lock.withLock { returnCount += 1 }
        return response
    }

    func observedReturnCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return returnCount
    }
}

/// A UI delegate whose `showDialog` stays open just long enough for the test to
/// call `reset()`. The park is hard-bounded so the helper Task cannot survive
/// forever; `reset()` releases the Promise first, making its late completion a
/// no-op. Every other method is a no-op.
private final class PendingDialogUIDelegate: JSUIDelegate, @unchecked Sendable {
    func showMessage(_ message: String) {}
    func launchURL(_ url: String) {}
    func showLoading(onCancel: (@Sendable () -> Void)?) -> Int { 0 }
    func cancelLoading(id: Int) {}
    func showInputDialog(
        title: String, imageURL: String?, imageData: Data?,
        validator: (@Sendable (String) async -> String?)?
    ) async -> String? { nil }
    func showSelectDialog(title: String, options: [String], initialIndex: Int?) async -> Int? { nil }
    func setClipboardText(_ text: String) async {}
    func getClipboardText() async -> String? { nil }

    func showDialog(title: String, content: String, actions: [JSDialogAction]) async {
        try? await Task.sleep(nanoseconds: 3_000_000_000)
    }
}

/// Records console entries for assertions. No continuation is fired from `log()`;
/// tests wait on bridge/JS observable state instead of a log signal.
private final class CapturingLogDelegate: JSLogDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(JSLogLevel, String, String)] = []

    func log(level: JSLogLevel, title: String, content: String) {
        lock.lock()
        entries.append((level, title, content))
        lock.unlock()
    }

    func contents() -> [(JSLogLevel, String, String)] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }
}

/// Owns the queue-confined bridge/context pair used by these tests.
/// All JSContext access happens on `queue`; `@unchecked Sendable` lets the queue
/// closures capture the fixture under Swift 6 strict concurrency.
private final class BridgeFixture: @unchecked Sendable {
    let queue = DispatchQueue(label: "test.jsbridge.promise.serial")
    let bridge: SendMessageBridge
    let context: JSContext
    let log: CapturingLogDelegate

    init(transport: any JSHTTPTransport, uiDelegate: any JSUIDelegate = NoOpJSUIDelegate()) {
        log = CapturingLogDelegate()
        let deps = JSBridgeDependencies(
            httpTransport: transport,
            cookieTransport: InMemoryCookieTransport(),
            persistence: InMemorySourceDataPersistence(),
            uiDelegate: uiDelegate,
            logDelegate: log,
            environment: JSRuntimeEnvironment()
        )
        bridge = SendMessageBridge(
            dependencies: deps,
            queue: queue,
            initScriptProvider: { nil }
        )
        context = JSContext()
        queue.sync {
            self.bridge.attach(to: self.context)
        }
    }

    /// Installs a bridge operation from a JS `sendMessage`-style message object and
    /// wires its returned Promise to JS-observable state (`settleCount`/`settled`).
    /// Runs via `queue.async` wrapped in a continuation so a `queue.sync` closure
    /// never nests another queue-confined call.
    func installHTTPAndObserve() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                defer { continuation.resume() }
                guard let message = self.context.evaluateScript(
                    "({ method: 'http', url: 'https://example.com/lifecycle', http_method: 'GET' })"
                ) else { return }
                let promise = self.bridge.handle(message: message, in: self.context)
                self.context.setObject(promise, forKeyedSubscript: "nativePromise" as NSString)
                self.context.evaluateScript("""
                globalThis.settled = null;
                globalThis.settledError = null;
                globalThis.resolvedStatus = null;
                globalThis.settleCount = 0;
                nativePromise.then(
                    (r) => {
                        globalThis.settleCount += 1;
                        globalThis.settled = r.status;
                        globalThis.resolvedStatus = r.status;
                    },
                    (e) => {
                        globalThis.settleCount += 1;
                        globalThis.settled = 'rejected';
                        globalThis.settledError = (e && e.message) ? e.message : String(e);
                    }
                );
                """)
            }
        }
    }

    /// Installs a `showLoading` bridge call.
    func installShowLoading() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                defer { continuation.resume() }
                guard let message = self.context.evaluateScript(
                    "({ method: 'UI', function: 'showLoading', onCancel: () => {} })"
                ) else { return }
                _ = self.bridge.handle(message: message, in: self.context)
            }
        }
    }

    /// Installs a `UI.showDialog` with a callback owned by its Promise, so the
    /// `promiseCallbacks` registry has an entry that reset must release.
    func installShowDialogWithCallback() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                defer { continuation.resume() }
                guard let message = self.context.evaluateScript(
                    "({ method: 'UI', function: 'showDialog', title: 't', content: 'c', "
                        + "actions: [{ text: 'OK', callback: () => {} }] })"
                ) else { return }
                _ = self.bridge.handle(message: message, in: self.context)
            }
        }
    }

    /// Queue-confined reset, again via `queue.async` + continuation so no test code
    /// performs a nested `queue.sync`.
    func reset() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                defer { continuation.resume() }
                self.bridge.reset()
            }
        }
    }

    /// Flushes work already enqueued on the serial queue without blocking a
    /// queue-confined closure on another `queue.sync`.
    func drain() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { continuation.resume() }
        }
    }

    func settledSnapshot() -> JSValue? {
        queue.sync { self.context.objectForKeyedSubscript("settled") }
    }

    func settledErrorSnapshot() -> JSValue? {
        queue.sync { self.context.objectForKeyedSubscript("settledError") }
    }

    func resolvedStatusSnapshot() -> JSValue? {
        queue.sync { self.context.objectForKeyedSubscript("resolvedStatus") }
    }

    func settleCountSnapshot() -> Int {
        queue.sync { Int(self.context.objectForKeyedSubscript("settleCount")?.toInt32() ?? 0) }
    }
}

final class JSBridgePromiseLifecycleTests: XCTestCase {
    /// Polls observable state with a hard deadline. A condition that never becomes
    /// true produces a named XCTFail instead of hanging the whole test process.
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

    /// HTTP completion settles the promise and releases its pending entry.
    func testHTTPCompletionReleasesPendingPromise() async throws {
        let gate = CancellableGate()
        let transport = GateHTTPTransport(
            gate: gate,
            response: JSHTTPResponse(statusCode: 200, headers: [:], bodyText: "ok")
        )
        let fixture = BridgeFixture(transport: transport)
        await fixture.installHTTPAndObserve()

        let before = fixture.bridge.diagnosticSnapshot()
        XCTAssertEqual(before.pendingPromises, 1)

        gate.open()
        await waitUntil("HTTP promise settled") { fixture.settleCountSnapshot() >= 1 }

        XCTAssertEqual(fixture.settledSnapshot().map { Int($0.toInt32()) }, 200)
        let after = fixture.bridge.diagnosticSnapshot()
        XCTAssertEqual(after.pendingPromises, 0)
        XCTAssertEqual(gate.observedForwardCount(), 0)
    }

    /// A transport error settles the promise (error payload) and still releases pending state.
    func testHTTPFailureReleasesPendingPromise() async throws {
        let gate = CancellableGate()
        let transport = GateHTTPTransport(
            gate: gate,
            response: JSHTTPResponse(statusCode: nil, error: "transport failed")
        )
        let fixture = BridgeFixture(transport: transport)
        await fixture.installHTTPAndObserve()

        gate.open()
        await waitUntil("HTTP failure promise settled") { fixture.settleCountSnapshot() >= 1 }

        XCTAssertEqual(fixture.bridge.diagnosticSnapshot().pendingPromises, 0)
        XCTAssertTrue(fixture.settledSnapshot()?.isNull ?? false,
                      "error response must settle with a null status")
    }

    /// Cancelling the in-flight HTTP operation forwards cancellation to the transport,
    /// settles the promise exactly once, and releases pending state.
    func testCancelForwardsToTransportAndReleasesPromiseOnce() async throws {
        let gate = CancellableGate()
        let transport = GateHTTPTransport(
            gate: gate,
            response: JSHTTPResponse(statusCode: 200, bodyText: "late")
        )
        let fixture = BridgeFixture(transport: transport)
        await fixture.installHTTPAndObserve()
        XCTAssertEqual(fixture.bridge.diagnosticSnapshot().pendingPromises, 1)

        // reset cancels all bridge-held HTTP operations and drops stale state.
        await fixture.reset()

        XCTAssertGreaterThanOrEqual(gate.observedForwardCount(), 1)
        XCTAssertEqual(fixture.bridge.diagnosticSnapshot().pendingPromises, 0)
        XCTAssertEqual(fixture.bridge.diagnosticSnapshot().activeHTTPOperations, 0)

        // Cancellation is now genuinely observable in JS: a rejected Promise whose
        // error carries cancel semantics, settled exactly once.
        XCTAssertEqual(ArrayBufferBridge.stringValue(fixture.settledSnapshot()), "rejected")
        let errorText = ArrayBufferBridge.stringValue(fixture.settledErrorSnapshot()) ?? ""
        XCTAssertTrue(errorText.localizedCaseInsensitiveContains("cancel"),
                      "expected cancel semantics in rejection error, got: \(errorText)")
        XCTAssertEqual(fixture.settleCountSnapshot(), 1)

        // A late transport completion must not resurrect state or double-settle.
        gate.open()
        await fixture.drain()
        XCTAssertEqual(fixture.settleCountSnapshot(), 1)
        XCTAssertEqual(fixture.bridge.diagnosticSnapshot().pendingPromises, 0)
        XCTAssertEqual(fixture.bridge.diagnosticSnapshot().activeHTTPOperations, 0)
    }

    /// P1-1 in isolation: even without inspecting the transport, `reset()` makes
    /// cancellation visible to JS (rejected + error text contains "cancel"),
    /// settles exactly once, and leaves `pendingPromises` empty.
    func testResetRejectsPendingPromiseWithCancelSemantics() async throws {
        let gate = CancellableGate()
        let transport = GateHTTPTransport(
            gate: gate,
            response: JSHTTPResponse(statusCode: 200, bodyText: "late")
        )
        let fixture = BridgeFixture(transport: transport)
        await fixture.installHTTPAndObserve()
        XCTAssertEqual(fixture.bridge.diagnosticSnapshot().pendingPromises, 1)

        await fixture.reset()

        XCTAssertEqual(ArrayBufferBridge.stringValue(fixture.settledSnapshot()), "rejected")
        let errorText = ArrayBufferBridge.stringValue(fixture.settledErrorSnapshot()) ?? ""
        XCTAssertTrue(errorText.localizedCaseInsensitiveContains("cancel"),
                      "expected cancel semantics in rejection error, got: \(errorText)")
        XCTAssertEqual(fixture.settleCountSnapshot(), 1)
        XCTAssertEqual(fixture.bridge.diagnosticSnapshot().pendingPromises, 0)
        XCTAssertEqual(fixture.bridge.diagnosticSnapshot().generation, 1)

        // No second settle after the stale Task eventually completes.
        gate.open()
        await fixture.drain()
        XCTAssertEqual(fixture.settleCountSnapshot(), 1)
        XCTAssertEqual(fixture.bridge.diagnosticSnapshot().pendingPromises, 0)
    }

    /// P1-2: a transport that IGNORES cancellation and returns a late normal
    /// response must not write into JS. `isHTTPOperationActive` (generation guard)
    /// drops the late result: no resolve, `pendingPromises` stays empty, no second
    /// settle, and no error/data is written into JS.
    func testLateHTTPResponseAfterCancelDoesNotWritePromise() async throws {
        let transport = IgnoreCancellationTransport(
            delaySeconds: 0.03,
            response: JSHTTPResponse(statusCode: 200, headers: [:], bodyText: "LATE_DATA_MUST_NOT_APPEAR")
        )
        let fixture = BridgeFixture(transport: transport)
        await fixture.installHTTPAndObserve()
        XCTAssertEqual(fixture.bridge.diagnosticSnapshot().pendingPromises, 1)

        await fixture.reset()
        XCTAssertEqual(ArrayBufferBridge.stringValue(fixture.settledSnapshot()), "rejected")
        XCTAssertEqual(fixture.settleCountSnapshot(), 1)
        XCTAssertEqual(fixture.bridge.diagnosticSnapshot().pendingPromises, 0)

        // Wait for the (ignored-cancellation) transport to produce its late response
        // and for the bridge Task to process it on the serial queue. The count is
        // observable state; the wait has a hard deadline.
        await waitUntil("late transport response produced") {
            transport.observedReturnCount() >= 1
        }
        for _ in 0..<50 { await Task.yield() }
        await fixture.drain()

        // JS side was NOT written by the late response.
        XCTAssertEqual(fixture.settleCountSnapshot(), 1)
        XCTAssertEqual(ArrayBufferBridge.stringValue(fixture.settledSnapshot()), "rejected")
        XCTAssertTrue(fixture.resolvedStatusSnapshot()?.isNull ?? true,
                      "late response must not resolve the Promise with a status")

        // Bridge state stays clean and no second settle occurred.
        XCTAssertEqual(fixture.bridge.diagnosticSnapshot().pendingPromises, 0)
        XCTAssertEqual(fixture.bridge.diagnosticSnapshot().activeHTTPOperations, 0)
        XCTAssertEqual(fixture.bridge.diagnosticSnapshot().generation, 1)
    }

    /// Every terminal path (normal / failure / cancel) leaves no pending promise behind.
    func testResolveRejectCancelRaceLeavesNoPendingState() async throws {
        for iteration in 0..<8 {
            let gate = CancellableGate()
            let transport = GateHTTPTransport(
                gate: gate,
                response: JSHTTPResponse(statusCode: 200, bodyText: "r\(iteration)")
            )
            let fixture = BridgeFixture(transport: transport)
            await fixture.installHTTPAndObserve()

            if iteration % 2 == 0 {
                gate.open()
                await waitUntil("race iteration \(iteration) settled") {
                    fixture.settleCountSnapshot() >= 1
                }
            } else {
                await fixture.reset()
                gate.open()
            }
            XCTAssertEqual(fixture.bridge.diagnosticSnapshot().pendingPromises, 0)
        }
    }

    /// reset clears stale callbacks and loading mappings from the registry.
    func testResetDropsStaleCallbacks() async throws {
        let fixture = BridgeFixture(transport: GateHTTPTransport(
            gate: CancellableGate(),
            response: JSHTTPResponse(statusCode: 200)
        ))
        await fixture.installShowLoading()
        XCTAssertEqual(fixture.bridge.diagnosticSnapshot().jsCallbacks, 1)
        XCTAssertEqual(fixture.bridge.diagnosticSnapshot().loadingMappings, 1)

        await fixture.reset()
        let after = fixture.bridge.diagnosticSnapshot()
        XCTAssertEqual(after.jsCallbacks, 0)
        XCTAssertEqual(after.loadingMappings, 0)
    }

    /// `promiseCallbacks` is observable in the snapshot: a pending dialog keeps its
    /// action callback registered, and `reset()` releases it (no stale callback).
    func testResetReleasesPromiseOwnedCallbacks() async throws {
        let fixture = BridgeFixture(
            transport: GateHTTPTransport(gate: CancellableGate(), response: JSHTTPResponse(statusCode: 200)),
            uiDelegate: PendingDialogUIDelegate()
        )
        await fixture.installShowDialogWithCallback()
        XCTAssertEqual(fixture.bridge.diagnosticSnapshot().promiseCallbacks, 1)
        XCTAssertEqual(fixture.bridge.diagnosticSnapshot().pendingPromises, 1)

        await fixture.reset()

        let after = fixture.bridge.diagnosticSnapshot()
        XCTAssertEqual(after.promiseCallbacks, 0)
        XCTAssertEqual(after.jsCallbacks, 0)
        XCTAssertEqual(after.pendingPromises, 0)
        XCTAssertEqual(after.generation, 1)
    }
}
#endif
