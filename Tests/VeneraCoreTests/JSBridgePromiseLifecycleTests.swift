import XCTest
@testable import VeneraCore

#if canImport(JavaScriptCore)
import JavaScriptCore

// MARK: - Thread-safe test utilities (no static mutable state, no Thread.current in async)

/// Signature-free one-shot/multi-waiter signal. All mutable state is lock protected.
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

/// A gate whose `wait()` throws `CancellationError` when the awaiting Task is cancelled,
/// so tests can prove cancellation was forwarded into the HTTP transport Task.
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
private final class IgnoreCancellationTransport: JSHTTPTransport, @unchecked Sendable {
    private let delaySeconds: Double
    private let response: JSHTTPResponse
    private let returnedSignal = AsyncSignal()

    init(delaySeconds: Double = 0.04, response: JSHTTPResponse) {
        self.delaySeconds = delaySeconds
        self.response = response
    }

    func sendRequest(_ request: JSHTTPRequest) async throws -> JSHTTPResponse {
        // Intentionally ignore Task cancellation. A dispatch-after continuation is
        // NOT cancellation-aware (unlike `Task.sleep`), so the response is produced
        // after a real delay even though `reset()` cancelled the caller's Task.
        // This models an HTTP reply already in flight at teardown time.
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().asyncAfter(deadline: .now() + delaySeconds) {
                continuation.resume()
            }
        }
        returnedSignal.signal()
        return response
    }

    /// Fires once the (late) response has been produced, so the test can wait until
    /// the transport is guaranteed to have completed before asserting JS state.
    func waitUntilReturned() async {
        await returnedSignal.wait()
    }
}

/// A UI delegate whose `showDialog` never returns, so the dialog Promise and its
/// attached action callback stay pending until `reset()` cancels them. Every other
/// method is a no-op.
private final class PendingDialogUIDelegate: JSUIDelegate, @unchecked Sendable {
    private let never = AsyncSignal()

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
        // Suspend forever; the one-shot signal is never fired by this test.
        await never.wait()
    }
}

private final class SignalingLogDelegate: JSLogDelegate, @unchecked Sendable {
    let messageSignal = AsyncSignal()
    private let lock = NSLock()
    private var entries: [(JSLogLevel, String, String)] = []

    func log(level: JSLogLevel, title: String, content: String) {
        lock.lock()
        entries.append((level, title, content))
        lock.unlock()
        messageSignal.signal()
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
    let log: SignalingLogDelegate

    init(transport: any JSHTTPTransport, uiDelegate: any JSUIDelegate = NoOpJSUIDelegate()) {
        log = SignalingLogDelegate()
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
    /// wires its returned Promise to `console.log` signals for safe observation.
    func installHTTPAndObserve() {
        queue.sync {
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
                    console.log('HTTP_DONE');
                },
                (e) => {
                    globalThis.settleCount += 1;
                    globalThis.settled = 'rejected';
                    globalThis.settledError = (e && e.message) ? e.message : String(e);
                    console.log('HTTP_REJECTED');
                }
            );
            """)
        }
    }

    /// Installs a `showLoading` bridge call (no XCTest assertion inside the queue closure).
    func installShowLoading() {
        queue.sync {
            guard let message = self.context.evaluateScript(
                "({ method: 'UI', function: 'showLoading', onCancel: () => {} })"
            ) else { return }
            _ = self.bridge.handle(message: message, in: self.context)
        }
    }

    /// Installs a `UI.showDialog` with a callback owned by its Promise, so the
    /// `promiseCallbacks` registry has an entry that reset must release.
    func installShowDialogWithCallback() {
        queue.sync {
            guard let message = self.context.evaluateScript(
                "({ method: 'UI', function: 'showDialog', title: 't', content: 'c', "
                    + "actions: [{ text: 'OK', callback: () => {} }] })"
            ) else { return }
            _ = self.bridge.handle(message: message, in: self.context)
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
    /// A lost `CheckedContinuation` makes `swift test` hang until the CI runner is
    /// killed (GitHub allows 6h). A per-test allowance turns that into a fast failure
    /// that names the offending test instead.
    override func setUp() {
        super.setUp()
        executionTimeAllowance = 30
    }

    /// HTTP completion settles the promise and releases its pending entry.
    func testHTTPCompletionReleasesPendingPromise() async throws {
        let gate = CancellableGate()
        let transport = GateHTTPTransport(
            gate: gate,
            response: JSHTTPResponse(statusCode: 200, headers: [:], bodyText: "ok")
        )
        let fixture = BridgeFixture(transport: transport)
        fixture.installHTTPAndObserve()

        let before = fixture.bridge.diagnosticSnapshot()
        XCTAssertEqual(before.pendingPromises, 1)

        gate.open()
        await fixture.log.messageSignal.wait()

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
        fixture.installHTTPAndObserve()

        gate.open()
        await fixture.log.messageSignal.wait()

        XCTAssertEqual(fixture.bridge.diagnosticSnapshot().pendingPromises, 0)
        XCTAssertTrue(fixture.log.contents().contains { $0.2 == "HTTP_DONE" })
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
        fixture.installHTTPAndObserve()
        XCTAssertEqual(fixture.bridge.diagnosticSnapshot().pendingPromises, 1)

        // reset cancels all bridge-held HTTP operations and drops stale state.
        fixture.queue.sync { fixture.bridge.reset() }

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
        fixture.queue.sync { }
        XCTAssertEqual(fixture.settleCountSnapshot(), 1)
        XCTAssertEqual(fixture.bridge.diagnosticSnapshot().pendingPromises, 0)
        XCTAssertEqual(fixture.bridge.diagnosticSnapshot().activeHTTPOperations, 0)
    }

    /// P1-1 in isolation: even without inspecting the transport, `reset()` makes
    /// cancellation visible to JS (rejected + error text contains "cancel"),
    /// settles exactly once, and leaves `pendingPromises` empty.
    func testResetRejectsPendingPromiseWithCancelSemantics() throws {
        let gate = CancellableGate()
        let transport = GateHTTPTransport(
            gate: gate,
            response: JSHTTPResponse(statusCode: 200, bodyText: "late")
        )
        let fixture = BridgeFixture(transport: transport)
        fixture.installHTTPAndObserve()
        XCTAssertEqual(fixture.bridge.diagnosticSnapshot().pendingPromises, 1)

        fixture.queue.sync { fixture.bridge.reset() }

        XCTAssertEqual(ArrayBufferBridge.stringValue(fixture.settledSnapshot()), "rejected")
        let errorText = ArrayBufferBridge.stringValue(fixture.settledErrorSnapshot()) ?? ""
        XCTAssertTrue(errorText.localizedCaseInsensitiveContains("cancel"),
                      "expected cancel semantics in rejection error, got: \(errorText)")
        XCTAssertEqual(fixture.settleCountSnapshot(), 1)
        XCTAssertEqual(fixture.bridge.diagnosticSnapshot().pendingPromises, 0)
        XCTAssertEqual(fixture.bridge.diagnosticSnapshot().generation, 1)

        // No second settle after the stale Task eventually completes.
        gate.open()
        fixture.queue.sync { }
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
        fixture.installHTTPAndObserve()
        XCTAssertEqual(fixture.bridge.diagnosticSnapshot().pendingPromises, 1)

        fixture.queue.sync { fixture.bridge.reset() }
        XCTAssertEqual(ArrayBufferBridge.stringValue(fixture.settledSnapshot()), "rejected")
        XCTAssertEqual(fixture.settleCountSnapshot(), 1)
        XCTAssertEqual(fixture.bridge.diagnosticSnapshot().pendingPromises, 0)

        // Wait for the (ignored-cancellation) transport to produce its late response
        // and for the bridge Task to process it on the serial queue.
        await transport.waitUntilReturned()
        for _ in 0..<50 { await Task.yield() }
        fixture.queue.sync { }

        // JS side was NOT written by the late response.
        XCTAssertEqual(fixture.settleCountSnapshot(), 1)
        XCTAssertEqual(ArrayBufferBridge.stringValue(fixture.settledSnapshot()), "rejected")
        XCTAssertTrue(fixture.resolvedStatusSnapshot()?.isNull ?? true,
                      "late response must not resolve the Promise with a status")
        XCTAssertFalse(fixture.log.contents().contains { $0.2 == "HTTP_DONE" })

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
            fixture.installHTTPAndObserve()

            if iteration % 2 == 0 {
                gate.open()
                await fixture.log.messageSignal.wait()
            } else {
                fixture.queue.sync { fixture.bridge.reset() }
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
        fixture.installShowLoading()
        XCTAssertEqual(fixture.bridge.diagnosticSnapshot().jsCallbacks, 1)
        XCTAssertEqual(fixture.bridge.diagnosticSnapshot().loadingMappings, 1)

        fixture.queue.sync { fixture.bridge.reset() }
        let after = fixture.bridge.diagnosticSnapshot()
        XCTAssertEqual(after.jsCallbacks, 0)
        XCTAssertEqual(after.loadingMappings, 0)
    }

    /// `promiseCallbacks` is observable in the snapshot: a pending dialog keeps its
    /// action callback registered, and `reset()` releases it (no stale callback).
    func testResetReleasesPromiseOwnedCallbacks() {
        let fixture = BridgeFixture(
            transport: GateHTTPTransport(gate: CancellableGate(), response: JSHTTPResponse(statusCode: 200)),
            uiDelegate: PendingDialogUIDelegate()
        )
        fixture.installShowDialogWithCallback()
        XCTAssertEqual(fixture.bridge.diagnosticSnapshot().promiseCallbacks, 1)
        XCTAssertEqual(fixture.bridge.diagnosticSnapshot().pendingPromises, 1)

        fixture.queue.sync { fixture.bridge.reset() }

        let after = fixture.bridge.diagnosticSnapshot()
        XCTAssertEqual(after.promiseCallbacks, 0)
        XCTAssertEqual(after.jsCallbacks, 0)
        XCTAssertEqual(after.pendingPromises, 0)
        XCTAssertEqual(after.generation, 1)
    }
}
#endif
