import XCTest
@testable import VeneraCore

// WP-08C：ImageCache 下载登记与缓存生命周期的时序测试。
//
// 所有下载都通过 ImageCacheService 的带默认值注入 loader（downloadLoader）完成，
// 不访问真实网络。Gate 用可控 continuation 放行；CallCounter 统计底层 loader 次数；
// 通过内部诊断 isDownloadInFlight(forKey:) 观察登记生命周期。
//
// 等待者取消策略（本任务选定）：**等待者取消不影响共享下载**。
// 共享下载由 service 所有（Task {} 不继承创建者取消），登记只在底层任务终结时移除；
// 被取消的等待者仍收到同一份结果/错误，不会触发第二次下载。

private enum LifecycleTestError: Error {
    case conditionNotMet
}

/// 可控门闩：未 open 前阻塞底层 loader；任务取消时自动放行以便 loader 观察取消。
private actor Gate {
    private var isOpen = false
    private var waiter: CheckedContinuation<Void, Never>?
    private(set) var hasWaiter = false

    func wait() async {
        if isOpen { return }
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if self.isOpen {
                    continuation.resume()
                } else {
                    self.waiter = continuation
                    self.hasWaiter = true
                }
            }
        } onCancel: {
            Task { await self.open() }
        }
    }

    func open() {
        isOpen = true
        hasWaiter = false
        let pending = waiter
        waiter = nil
        pending?.resume()
    }
}

private enum LoadOutcome: Sendable {
    case bytes(Data)
    case empty
    case failure(String)
}

/// 注入 loader 的行为载体：记录每次调用的 key，受 Gate 控制放行，按 outcome 返回/抛错。
private actor LoaderHarness {
    private let gate: Gate
    private var outcome: LoadOutcome
    private(set) var calls: [String] = []

    init(gate: Gate, outcome: LoadOutcome) {
        self.gate = gate
        self.outcome = outcome
    }

    func load(_ key: String) async throws -> Data {
        calls.append(key)
        await gate.wait()
        try Task.checkCancellation()
        switch outcome {
        case .bytes(let data):
            return data
        case .empty:
            return Data()
        case .failure(let message):
            throw AppError.imageLoadFailed(message)
        }
    }

    func callCount() -> Int { calls.count }
    func setOutcome(_ newOutcome: LoadOutcome) { outcome = newOutcome }
}

/// File-level constant so `Task {}` closures never have to touch `Self.` inside:
/// under Swift 6 strict concurrency the closure is `sending`, and referencing the
/// test class through `Self` inside it made the closure non-Sendable.
private let wp08cImageURL = "https://example.com/wp08c/shared-image.jpg"

final class ImageCacheLifecycleWP08CTests: XCTestCase {
    private static let payload = Data([0xAA, 0xBB, 0xCC, 0xDD])
    private static let imageURL = "https://example.com/wp08c/shared-image.jpg"

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("venera-wp08c-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeCache(in dir: URL, loader: @escaping @Sendable (String) async throws -> Data) -> ImageCacheService {
        let cookieStore = CookieStore(storageURL: dir.appendingPathComponent("cookies.json"))
        let networkClient = NetworkClient(cookieStore: cookieStore)
        return ImageCacheService(
            networkClient: networkClient,
            cacheDirectory: dir.appendingPathComponent("cache", isDirectory: true),
            autoCleanupEnabled: false,
            downloadLoader: loader
        )
    }

    private func cacheKey(_ url: String = ImageCacheLifecycleWP08CTests.imageURL) -> String {
        ImageCacheService.thumbnailCacheKey(url: url, sourceKey: nil)
    }

    private func cacheFileCount(in dir: URL) -> Int {
        let cacheDir = dir.appendingPathComponent("cache", isDirectory: true)
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: cacheDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        return files.filter { !$0.hasDirectoryPath }.count
    }

    private func waitUntil(_ condition: @Sendable () async -> Bool) async throws {
        for _ in 0..<10_000 {
            if await condition() { return }
            await Task.yield()
        }
        throw LifecycleTestError.conditionNotMet
    }

    // MARK: - Core lifecycle

    func testTwoConcurrentWaitersTriggerOnlyOneDownloadAndShareResult() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let gate = Gate()
        let harness = LoaderHarness(gate: gate, outcome: .bytes(Self.payload))
        let cache = makeCache(in: dir, loader: { key in try await harness.load(key) })
        let key = cacheKey()

        let first = Task { @Sendable in try await cache.loadThumbnailData(url: wp08cImageURL, sourceKey: nil) }
        let second = Task { @Sendable in try await cache.loadThumbnailData(url: wp08cImageURL, sourceKey: nil) }

        // Loader has started but is gated: exactly one underlying download, registration live.
        try await waitUntil { await harness.callCount() == 1 }
        let callsBeforeRelease = await harness.callCount()
        let registeredWhileRunning = await cache.isDownloadInFlight(forKey: key)
        XCTAssertEqual(callsBeforeRelease, 1)
        XCTAssertTrue(registeredWhileRunning, "registration must live while the download runs")

        await gate.open()

        let firstData = try await first.value
        let secondData = try await second.value
        let callsAfter = await harness.callCount()
        let registeredAfter = await cache.isDownloadInFlight(forKey: key)
        XCTAssertEqual(firstData, Self.payload)
        XCTAssertEqual(secondData, Self.payload)
        XCTAssertEqual(callsAfter, 1, "two waiters must not start two downloads")
        XCTAssertFalse(registeredAfter, "registration is removed when the task terminates, not at a waiter return")
        XCTAssertEqual(cacheFileCount(in: dir), 1, "a successful download writes exactly one cache file")
    }

    /// P2-1: 钉住"后到/退出的等待者不会误删登记"（token 防误删语义）。
    ///
    /// service-owned 语义下等待者无法在共享任务 T 终结前拿到数据（T 在返回 T.value 前先移除
    /// 登记），因此这里让 A 以"退出参与"（取消自身外层 Task）表示完成/离开：此刻 T 仍被 gate
    /// 阻塞，登记必须仍存在；C 在 A 离开后到来必须复用同一条登记（loader 不增加）；B 是第二个
    /// 完成的等待者，拿到数据且不抛错；登记只在 T 终结时被移除，且恰好移除一次。
    /// 若移除逻辑退化为"任一等待者返回即移除"，则 A 离开会删登记（C 触发第二次 loader）、或
    /// 移除计数不等于 1，本用例会失败。
    func testFirstWaiterLeaves_SecondCompletes_RegistrationRemovedOnlyOnceBySharedTask() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let gate = Gate()
        let harness = LoaderHarness(gate: gate, outcome: .bytes(Self.payload))
        let cache = makeCache(in: dir, loader: { key in try await harness.load(key) })
        let key = cacheKey()

        // A 创建共享下载 T，B 命中同一条登记。
        let first = Task { @Sendable in try await cache.loadThumbnailData(url: wp08cImageURL, sourceKey: nil) }
        try await waitUntil { await harness.callCount() == 1 }
        let second = Task { @Sendable in try await cache.loadThumbnailData(url: wp08cImageURL, sourceKey: nil) }
        try await waitUntil { await cache.isDownloadInFlight(forKey: key) }

        // A 完成/离开（取消自身 Task）；T 仍被 gate 阻塞。断言 (4)：登记仍存在。
        first.cancel()
        let registrationAfterFirstLeft = await cache.isDownloadInFlight(forKey: key)
        let callsAfterFirstLeft = await harness.callCount()
        XCTAssertTrue(registrationAfterFirstLeft, "A leaving must never remove the shared registration")
        XCTAssertEqual(callsAfterFirstLeft, 1)

        // A 离开后 C 到来：必须复用同一条登记，不得触发第二次下载。
        let late = Task { @Sendable in try await cache.loadThumbnailData(url: wp08cImageURL, sourceKey: nil) }
        await gate.open()

        // 断言 (2)：B 作为第二个完成的等待者拿到数据且不抛错。
        let secondData = try await second.value
        XCTAssertEqual(secondData, Self.payload)
        let lateData = try await late.value
        XCTAssertEqual(lateData, Self.payload)
        // 被取消的 A 仍收到同一份结果（Task.value 不观察等待者取消）。
        do {
            let firstData = try await first.value
            XCTAssertEqual(firstData, Self.payload)
        } catch {
            XCTFail("cancelled first waiter must still receive the shared result: \(error)")
        }

        // 断言 (1)/(3)：loader 只调用一次；登记在 T 终结时被移除且恰好一次。
        let callsAfter = await harness.callCount()
        let registrationAfter = await cache.isDownloadInFlight(forKey: key)
        let removalCount = await cache.registrationRemovalCount(forKey: key)
        XCTAssertEqual(callsAfter, 1, "(1) two waiters plus a late caller must trigger exactly one download")
        XCTAssertFalse(registrationAfter, "(3) registration removed when the shared task terminates")
        XCTAssertEqual(removalCount, 1, "(3) removal happens exactly once, owned by the shared task")
        XCTAssertEqual(cacheFileCount(in: dir), 1)
    }

    func testFirstWaiterCancelled_SecondStillGetsResult_RegistrationNotRemovedEarly() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let gate = Gate()
        let harness = LoaderHarness(gate: gate, outcome: .bytes(Self.payload))
        let cache = makeCache(in: dir, loader: { key in try await harness.load(key) })
        let key = cacheKey()

        let first = Task { @Sendable in try await cache.loadThumbnailData(url: wp08cImageURL, sourceKey: nil) }
        let second = Task { @Sendable in try await cache.loadThumbnailData(url: wp08cImageURL, sourceKey: nil) }
        try await waitUntil { await harness.callCount() == 1 }

        // First waiter cancels only its own Task; the shared download is unaffected.
        first.cancel()
        let registeredAfterCancel = await cache.isDownloadInFlight(forKey: key)
        let callsAfterCancel = await harness.callCount()
        XCTAssertTrue(registeredAfterCancel, "one waiter cancelling must not remove the registration")
        XCTAssertEqual(callsAfterCancel, 1)

        await gate.open()

        // Cancelled waiter still receives the shared result (Task.value ignores waiter cancel).
        do {
            let cancelledWaiterData = try await first.value
            XCTAssertEqual(cancelledWaiterData, Self.payload)
        } catch {
            XCTFail("waiter cancellation must not alter the shared result: \(error)")
        }
        let secondData = try await second.value
        let callsAfterRelease = await harness.callCount()
        XCTAssertEqual(secondData, Self.payload, "second waiter must still get the result")
        XCTAssertEqual(callsAfterRelease, 1)
        XCTAssertEqual(cacheFileCount(in: dir), 1)
    }

    func testAllWaitersCancelled_SharedDownloadContinuesAndCachesOnce() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let gate = Gate()
        let harness = LoaderHarness(gate: gate, outcome: .bytes(Self.payload))
        let cache = makeCache(in: dir, loader: { key in try await harness.load(key) })
        let key = cacheKey()

        let first = Task { @Sendable in try await cache.loadThumbnailData(url: wp08cImageURL, sourceKey: nil) }
        let second = Task { @Sendable in try await cache.loadThumbnailData(url: wp08cImageURL, sourceKey: nil) }
        try await waitUntil { await harness.callCount() == 1 }

        first.cancel()
        second.cancel()
        let registeredAfterAllCancelled = await cache.isDownloadInFlight(forKey: key)
        XCTAssertTrue(registeredAfterAllCancelled, "last waiter leaving does not cancel the service-owned download")

        await gate.open()

        do {
            let data = try await first.value
            XCTAssertEqual(data, Self.payload)
        } catch {
            XCTFail("cancelled waiter should still receive the shared result: \(error)")
        }
        do {
            let data = try await second.value
            XCTAssertEqual(data, Self.payload)
        } catch {
            XCTFail("cancelled waiter should still receive the shared result: \(error)")
        }
        let callsAfter = await harness.callCount()
        let registeredAfter = await cache.isDownloadInFlight(forKey: key)
        XCTAssertEqual(callsAfter, 1)
        XCTAssertFalse(registeredAfter)
        XCTAssertEqual(cacheFileCount(in: dir), 1, "cancelled waiters do not prevent the single cache write")
    }

    func testLateCallerJoinsSameDownloadAfterEarlierWaiterCancelled() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let gate = Gate()
        let harness = LoaderHarness(gate: gate, outcome: .bytes(Self.payload))
        let cache = makeCache(in: dir, loader: { key in try await harness.load(key) })

        let first = Task { @Sendable in try await cache.loadThumbnailData(url: wp08cImageURL, sourceKey: nil) }
        try await waitUntil { await harness.callCount() == 1 }
        first.cancel()

        // A fresh caller arrives while the still-running download remains registered.
        let late = Task { @Sendable in try await cache.loadThumbnailData(url: wp08cImageURL, sourceKey: nil) }
        await gate.open()

        let lateData = try await late.value
        let callsAfter = await harness.callCount()
        XCTAssertEqual(lateData, Self.payload)
        XCTAssertEqual(callsAfter, 1, "late caller must join the registered download, not trigger a second one")
        XCTAssertEqual(cacheFileCount(in: dir), 1)
    }

    func testUnderlyingDownloadCancelled_RemovesRegistrationAndWritesNothing() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let gate = Gate()
        let harness = LoaderHarness(gate: gate, outcome: .bytes(Self.payload))
        let cache = makeCache(in: dir, loader: { key in try await harness.load(key) })
        let key = cacheKey()

        let waiter = Task { @Sendable in try await cache.loadThumbnailData(url: wp08cImageURL, sourceKey: nil) }
        try await waitUntil { await harness.callCount() == 1 }
        // Ensure the loader is suspended in the gate so its cancellation handler is installed.
        try await waitUntil { await gate.hasWaiter }
        let registeredBeforeCancel = await cache.isDownloadInFlight(forKey: key)
        XCTAssertTrue(registeredBeforeCancel)

        // clearCache() is the only public lever that cancels the underlying shared task.
        try await cache.clearCache()

        do {
            _ = try await waiter.value
            XCTFail("waiter must observe the cancelled shared download")
        } catch {
            XCTAssertTrue(error is CancellationError, "expected CancellationError, got \(error)")
        }
        let registeredAfter = await cache.isDownloadInFlight(forKey: key)
        XCTAssertFalse(registeredAfter, "cancelled task removes its own registration")
        XCTAssertEqual(cacheFileCount(in: dir), 0, "cancelled download must not persist data")
    }

    // MARK: - Validation and cache writes

    func testEmptyPayloadIsNotSuccessForAnyWaiterAndWritesNothing() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let gate = Gate()
        let harness = LoaderHarness(gate: gate, outcome: .empty)
        let cache = makeCache(in: dir, loader: { key in try await harness.load(key) })
        let key = cacheKey()

        let first = Task { @Sendable in try await cache.loadThumbnailData(url: wp08cImageURL, sourceKey: nil) }
        let second = Task { @Sendable in try await cache.loadThumbnailData(url: wp08cImageURL, sourceKey: nil) }
        try await waitUntil { await harness.callCount() == 1 }
        await gate.open()

        for waiter in [first, second] {
            do {
                _ = try await waiter.value
                XCTFail("empty payload must fail for every waiter, including the non-creator")
            } catch let error as AppError {
                XCTAssertEqual(error, AppError.imageLoadFailed("Downloaded image payload was empty"))
            } catch {
                XCTFail("unexpected error type: \(error)")
            }
        }
        let callsAfter = await harness.callCount()
        let registeredAfter = await cache.isDownloadInFlight(forKey: key)
        XCTAssertEqual(callsAfter, 1)
        XCTAssertFalse(registeredAfter)
        XCTAssertEqual(cacheFileCount(in: dir), 0, "empty data must never be cached")
    }

    func testFailedDownloadWritesNothingAndNextCallStartsFresh() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let gate = Gate()
        let harness = LoaderHarness(gate: gate, outcome: .failure("boom"))
        let cache = makeCache(in: dir, loader: { key in try await harness.load(key) })
        let key = cacheKey()
        // This case does not need a gate stall: open up front so both the failure and retry
        // complete deterministically without suspending on the latch.
        await gate.open()

        do {
            _ = try await cache.loadThumbnailData(url: Self.imageURL, sourceKey: nil)
            XCTFail("failed download must throw")
        } catch let error as AppError {
            XCTAssertEqual(error, AppError.imageLoadFailed("boom"))
        } catch {
            XCTFail("unexpected error type: \(error)")
        }
        let callsAfterFailure = await harness.callCount()
        let registeredAfterFailure = await cache.isDownloadInFlight(forKey: key)
        XCTAssertEqual(callsAfterFailure, 1)
        XCTAssertFalse(registeredAfterFailure, "failure must not leave a stale registration")
        XCTAssertEqual(cacheFileCount(in: dir), 0, "failed download must not persist bad data")

        // A later call is a fresh download, not blocked by the failed one's registration.
        await harness.setOutcome(.bytes(Self.payload))
        let retry = try await cache.loadThumbnailData(url: Self.imageURL, sourceKey: nil)
        let callsAfterRetry = await harness.callCount()
        XCTAssertEqual(retry, Self.payload)
        XCTAssertEqual(callsAfterRetry, 2)
        XCTAssertEqual(cacheFileCount(in: dir), 1)
    }
}
