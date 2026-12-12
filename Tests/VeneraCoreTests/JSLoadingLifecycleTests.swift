import XCTest
@testable import VeneraCore

#if canImport(JavaScriptCore)
import JavaScriptCore

// MARK: - Test utilities

/// UI delegate that stores each `onCancel` handler so the test can simulate a user tap.
private final class LoadingCapturingUIDelegate: JSUIDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var nextID = 100
    private var handlers: [Int: @Sendable () -> Void] = [:]
    private var canceledIDs: [Int] = []

    func showMessage(_ message: String) {}
    func launchURL(_ url: String) {}
    func showDialog(title: String, content: String, actions: [JSDialogAction]) async {}
    func showInputDialog(title: String, imageURL: String?, imageData: Data?, validator: (@Sendable (String) async -> String?)?) async -> String? { nil }
    func showSelectDialog(title: String, options: [String], initialIndex: Int?) async -> Int? { nil }
    func setClipboardText(_ text: String) async {}
    func getClipboardText() async -> String? { nil }

    func showLoading(onCancel: (@Sendable () -> Void)?) -> Int {
        lock.lock()
        let id = nextID
        nextID += 1
        if let onCancel { handlers[id] = onCancel }
        lock.unlock()
        return id
    }

    func cancelLoading(id: Int) {
        lock.lock()
        canceledIDs.append(id)
        let handler = handlers.removeValue(forKey: id)
        lock.unlock()
        handler?()
    }

    func fireUserCancel(id: Int) {
        lock.lock()
        let handler = handlers.removeValue(forKey: id)
        lock.unlock()
        handler?()
    }

    func observedCanceledIDs() -> [Int] {
        lock.lock()
        defer { lock.unlock() }
        return canceledIDs
    }
}

private final class LoadingFixture: @unchecked Sendable {
    let queue = DispatchQueue(label: "test.jsbridge.loading.serial")
    let bridge: SendMessageBridge
    let context: JSContext
    let ui: LoadingCapturingUIDelegate

    init() {
        ui = LoadingCapturingUIDelegate()
        let deps = JSBridgeDependencies(
            httpTransport: UnconfiguredJSHTTPTransport(),
            cookieTransport: InMemoryCookieTransport(),
            persistence: InMemorySourceDataPersistence(),
            uiDelegate: ui,
            logDelegate: PrintJSLogDelegate(),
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

    /// Returns the native loadingID for the just-shown loading. The JS `onCancel`
    /// writes to `globalThis.cancelFiredCount`, an observable state the test polls
    /// (console.log is not wired to JSLogDelegate without init.js, so it must not
    /// be used as a completion signal).
    func showLoading() async -> Int {
        await withCheckedContinuation { (continuation: CheckedContinuation<Int, Never>) in
            queue.async {
                guard let message = self.context.evaluateScript(
                    "({ method: 'UI', function: 'showLoading', onCancel: () => { "
                        + "globalThis.cancelFiredCount = (globalThis.cancelFiredCount || 0) + 1; } })"
                ) else {
                    continuation.resume(returning: -1)
                    return
                }
                let value = self.bridge.handle(message: message, in: self.context)
                continuation.resume(returning: Int(value.toInt32()))
            }
        }
    }

    func cancelLoading(id: Int) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                defer { continuation.resume() }
                guard let message = self.context.evaluateScript(
                    "({ method: 'UI', function: 'cancelLoading', id: \(id) })"
                ) else { return }
                _ = self.bridge.handle(message: message, in: self.context)
            }
        }
    }

    func reset() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                defer { continuation.resume() }
                self.bridge.reset()
            }
        }
    }

    func cancelFiredCountSnapshot() -> Int {
        queue.sync { Int(self.context.objectForKeyedSubscript("cancelFiredCount")?.toInt32() ?? 0) }
    }
}

final class JSLoadingLifecycleTests: XCTestCase {
    /// Polls observable state with a hard deadline; a never-true condition is a
    /// named XCTFail rather than a permanently suspended test.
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

    /// AppViewModel's loading IDs are tracked as a Set: duplicate cancels are no-ops
    /// and cannot corrupt the count of other active loadings.
    func testLoadingTrackerIsIdempotentAndDoesNotDrift() {
        var tracker = LoadingIDTracker()
        XCTAssertTrue(tracker.start(1))
        XCTAssertTrue(tracker.start(2))
        XCTAssertEqual(tracker.count, 2)

        XCTAssertTrue(tracker.stop(1))
        XCTAssertFalse(tracker.stop(1)) // repeated cancel is a no-op
        XCTAssertEqual(tracker.count, 1)

        XCTAssertFalse(tracker.stop(99)) // unknown id cannot go negative
        XCTAssertEqual(tracker.count, 1)

        XCTAssertTrue(tracker.stop(2))
        XCTAssertEqual(tracker.count, 0)

        XCTAssertTrue(tracker.start(3)) // ids are reusable after release
        XCTAssertEqual(tracker.count, 1)
        XCTAssertTrue(tracker.stop(3))
        XCTAssertEqual(tracker.count, 0)
    }

    /// Programmatic `UI.cancelLoading(id)` releases the JS onCancel callback exactly once.
    func testNormalCancelLoadingReleasesCallback() async {
        let fixture = LoadingFixture()
        let loadingID = await fixture.showLoading()
        XCTAssertEqual(fixture.bridge.diagnosticSnapshot().jsCallbacks, 1)
        XCTAssertEqual(fixture.bridge.diagnosticSnapshot().loadingMappings, 1)

        await fixture.cancelLoading(id: loadingID)

        let snapshot = fixture.bridge.diagnosticSnapshot()
        XCTAssertEqual(snapshot.jsCallbacks, 0)
        XCTAssertEqual(snapshot.loadingMappings, 0)
        XCTAssertEqual(fixture.ui.observedCanceledIDs(), [loadingID])
        XCTAssertEqual(fixture.cancelFiredCountSnapshot(), 0) // programmatic cancel does not run user callback
    }

    /// A user-initiated cancel invokes the JS onCancel callback once and releases it.
    func testUserCancelFiresCallbackOnceAndReleases() async {
        let fixture = LoadingFixture()
        let loadingID = await fixture.showLoading()

        fixture.ui.fireUserCancel(id: loadingID)
        await waitUntil("JS onCancel callback fired") {
            fixture.cancelFiredCountSnapshot() >= 1
        }
        fixture.ui.fireUserCancel(id: loadingID) // second tap must be ignored

        XCTAssertEqual(fixture.cancelFiredCountSnapshot(), 1)
        XCTAssertEqual(fixture.bridge.diagnosticSnapshot().jsCallbacks, 0)
        XCTAssertEqual(fixture.bridge.diagnosticSnapshot().loadingMappings, 0)
    }

    /// reset clears every loading callback and mapping (no stale generation leakage).
    func testResetClearsLoadingRegistry() async {
        let fixture = LoadingFixture()
        _ = await fixture.showLoading()
        _ = await fixture.showLoading()
        XCTAssertEqual(fixture.bridge.diagnosticSnapshot().jsCallbacks, 2)
        XCTAssertEqual(fixture.bridge.diagnosticSnapshot().loadingMappings, 2)

        await fixture.reset()

        let snapshot = fixture.bridge.diagnosticSnapshot()
        XCTAssertEqual(snapshot.jsCallbacks, 0)
        XCTAssertEqual(snapshot.loadingMappings, 0)
    }
}
#endif
