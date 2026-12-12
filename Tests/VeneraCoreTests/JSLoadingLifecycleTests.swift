import XCTest
@testable import VeneraCore

#if canImport(JavaScriptCore)
import JavaScriptCore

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

private final class CountingLogDelegate: JSLogDelegate, @unchecked Sendable {
    let cancelSignal = AsyncSignal()
    private let lock = NSLock()
    private var cancelCount = 0

    func log(level: JSLogLevel, title: String, content: String) {
        guard content == "CANCEL_FIRED" else { return }
        lock.lock()
        cancelCount += 1
        lock.unlock()
        cancelSignal.signal()
    }

    func observedCancelCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return cancelCount
    }
}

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
    let log: CountingLogDelegate

    init() {
        ui = LoadingCapturingUIDelegate()
        log = CountingLogDelegate()
        let deps = JSBridgeDependencies(
            httpTransport: UnconfiguredJSHTTPTransport(),
            cookieTransport: InMemoryCookieTransport(),
            persistence: InMemorySourceDataPersistence(),
            uiDelegate: ui,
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

    /// Returns the native loadingID for the just-shown loading.
    func showLoading() -> Int {
        queue.sync {
            guard let message = self.context.evaluateScript(
                "({ method: 'UI', function: 'showLoading', onCancel: () => console.log('CANCEL_FIRED') })"
            ) else { return -1 }
            let value = self.bridge.handle(message: message, in: self.context)
            return Int(value.toInt32())
        }
    }

    func cancelLoading(id: Int) {
        queue.sync {
            guard let message = self.context.evaluateScript(
                "({ method: 'UI', function: 'cancelLoading', id: \(id) })"
            ) else { return }
            _ = self.bridge.handle(message: message, in: self.context)
        }
    }
}

final class JSLoadingLifecycleTests: XCTestCase {
    /// A lost `CheckedContinuation` makes `swift test` hang until the CI runner is
    /// killed (GitHub allows 6h). A per-test allowance turns that into a fast failure
    /// that names the offending test instead.
    override func setUp() {
        super.setUp()
        executionTimeAllowance = 30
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
    func testNormalCancelLoadingReleasesCallback() {
        let fixture = LoadingFixture()
        let loadingID = fixture.showLoading()
        XCTAssertEqual(fixture.bridge.diagnosticSnapshot().jsCallbacks, 1)
        XCTAssertEqual(fixture.bridge.diagnosticSnapshot().loadingMappings, 1)

        fixture.cancelLoading(id: loadingID)

        let snapshot = fixture.bridge.diagnosticSnapshot()
        XCTAssertEqual(snapshot.jsCallbacks, 0)
        XCTAssertEqual(snapshot.loadingMappings, 0)
        XCTAssertEqual(fixture.ui.observedCanceledIDs(), [loadingID])
        XCTAssertEqual(fixture.log.observedCancelCount(), 0) // programmatic cancel does not fire user callback
    }

    /// A user-initiated cancel invokes the JS onCancel callback once and releases it.
    func testUserCancelFiresCallbackOnceAndReleases() async {
        let fixture = LoadingFixture()
        let loadingID = fixture.showLoading()

        fixture.ui.fireUserCancel(id: loadingID)
        await fixture.log.cancelSignal.wait()
        fixture.ui.fireUserCancel(id: loadingID) // second tap must be ignored

        XCTAssertEqual(fixture.log.observedCancelCount(), 1)
        XCTAssertEqual(fixture.bridge.diagnosticSnapshot().jsCallbacks, 0)
        XCTAssertEqual(fixture.bridge.diagnosticSnapshot().loadingMappings, 0)
    }

    /// reset clears every loading callback and mapping (no stale generation leakage).
    func testResetClearsLoadingRegistry() {
        let fixture = LoadingFixture()
        _ = fixture.showLoading()
        _ = fixture.showLoading()
        XCTAssertEqual(fixture.bridge.diagnosticSnapshot().jsCallbacks, 2)
        XCTAssertEqual(fixture.bridge.diagnosticSnapshot().loadingMappings, 2)

        fixture.queue.sync { fixture.bridge.reset() }

        let snapshot = fixture.bridge.diagnosticSnapshot()
        XCTAssertEqual(snapshot.jsCallbacks, 0)
        XCTAssertEqual(snapshot.loadingMappings, 0)
    }
}
#endif
