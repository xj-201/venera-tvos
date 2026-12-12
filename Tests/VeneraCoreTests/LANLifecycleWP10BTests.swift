import XCTest
@testable import VeneraCore

/// WP-10B: connection/session lifecycle tests with **no real socket**.
///
/// Connection bookkeeping is exercised against `LANConnectionRegistry` directly
/// with injected dates (idle timeout / cap / cancellation tokens). Session TTL is
/// exercised through `LANCompanionServer.handleHTTPRequest` with an injected
/// clock. No `NWListener`, no port binding, no real `sleep`, no unbounded waits.
final class LANConnectionRegistryWP10BTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_700_000_000)

    func testMaximumConnectionsRejectsOverflowAndFreesSlotOnRemove() throws {
        let registry = LANConnectionRegistry(maximumConnections: 2, idleTimeout: 30)
        let first = UUID()
        let second = UUID()
        let overflow = UUID()

        XCTAssertNoThrow(try registry.register(id: first, now: base))
        XCTAssertNoThrow(try registry.register(id: second, now: base))
        XCTAssertThrowsError(try registry.register(id: overflow, now: base)) { error in
            XCTAssertEqual(error as? LANConnectionRegistryError, .maximumConnectionsReached(limit: 2))
        }
        XCTAssertEqual(registry.count(), 2)

        XCTAssertTrue(registry.remove(id: first).isEmpty)
        XCTAssertNoThrow(try registry.register(id: overflow, now: base))
        XCTAssertEqual(registry.count(), 2)
        XCTAssertEqual(Set(registry.snapshot().map(\.id)), [second, overflow])
    }

    func testIdleTimeoutPrunesOnlySilentReadIdleConnections() throws {
        let registry = LANConnectionRegistry(maximumConnections: 8, idleTimeout: 30)
        let silent = UUID()
        let active = UUID()
        let handling = UUID()
        try registry.register(id: silent, now: base)
        try registry.register(id: active, now: base)
        try registry.register(id: handling, now: base)

        // Recent read activity must reset the deadline; a handling request is
        // never evicted by the read-idle timer (it may be doing a slow import).
        registry.transition(id: active, to: .reading, now: base)
        registry.touch(id: active, now: base.addingTimeInterval(20))
        registry.transition(id: handling, to: .handling, now: base)

        let removed = registry.pruneIdle(now: base.addingTimeInterval(35))
        XCTAssertEqual(Set(removed), [silent])
        XCTAssertEqual(registry.state(of: silent), nil)
        XCTAssertEqual(registry.state(of: active), .reading)
        XCTAssertEqual(registry.state(of: handling), .handling)

        // Just before the deadline nothing is evicted (seconds, not milliseconds).
        XCTAssertTrue(registry.pruneIdle(now: base.addingTimeInterval(45)).isEmpty)
        XCTAssertEqual(Set(registry.pruneIdle(now: base.addingTimeInterval(51))), [active])
    }

    func testRequestTokenIsReturnedOnDisconnectAndOnListenerWideStop() throws {
        let registry = LANConnectionRegistry(maximumConnections: 4, idleTimeout: 30)
        let disconnected = UUID()
        let stillOpen = UUID()
        try registry.register(id: disconnected, now: base)
        try registry.register(id: stillOpen, now: base)
        let disconnectedToken = try XCTUnwrap(registry.beginRequest(id: disconnected, now: base))
        let openToken = try XCTUnwrap(registry.beginRequest(id: stillOpen, now: base))
        XCTAssertEqual(registry.state(of: disconnected), .handling)

        // Simulates `NWConnection.stateUpdateHandler` receiving .cancelled/.failed:
        // the coordinator must cancel exactly the request task of that connection.
        XCTAssertEqual(registry.remove(id: disconnected), [disconnectedToken])
        XCTAssertNil(registry.beginRequest(id: disconnected, now: base))

        // Simulates `NWListener.stop` / .failed / .cancelled: every remaining
        // request token is handed back so no import task survives.
        XCTAssertEqual(Set(registry.removeAll()), [openToken])
        XCTAssertEqual(registry.count(), 0)
        XCTAssertTrue(registry.snapshot().isEmpty)
    }

    func testStateTransitionsAndDefaultsMatchDocumentedRationale() throws {
        let registry = LANConnectionRegistry()
        XCTAssertEqual(registry.maximumConnectionCount, LANLifecycleDefaults.maximumConnections)
        XCTAssertEqual(registry.idleTimeoutSeconds, LANLifecycleDefaults.idleTimeout)
        XCTAssertEqual(LANLifecycleDefaults.maximumConnections, 8)
        XCTAssertEqual(LANLifecycleDefaults.idleTimeout, 30)
        XCTAssertEqual(LANLifecycleDefaults.sessionTTL, 900)

        let id = UUID()
        try registry.register(id: id, now: base)
        XCTAssertEqual(registry.state(of: id), .idle)
        registry.transition(id: id, to: .reading, now: base)
        XCTAssertEqual(registry.state(of: id), .reading)
        _ = try XCTUnwrap(registry.beginRequest(id: id, now: base))
        XCTAssertEqual(registry.state(of: id), .handling)
        registry.transition(id: id, to: .closing, now: base)
        XCTAssertEqual(registry.state(of: id), .closing)
        XCTAssertEqual(registry.lastActivity(of: id), base)
    }
}

/// Session TTL / restart semantics through the public request entry point.
final class LANSessionLifecycleWP10BTests: XCTestCase {
    private func makeServer() throws -> (server: LANCompanionServer, directory: URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("venera-wp10b-\(UUID().uuidString)", isDirectory: true)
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

    func testExpiredSessionIsRejectedWithDistinctDiagnosableError() async throws {
        let (server, directory) = try makeServer()
        defer { try? FileManager.default.removeItem(at: directory) }
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        await server.setClockForTesting(base)
        await server.configureMockSessionForTesting(token: "token123")

        let valid = await server.handleHTTPRequest(
            method: "GET",
            target: "/api/sources?token=token123",
            headers: [:],
            body: Data()
        )
        XCTAssertEqual(valid.statusCode, 200)

        await server.setClockForTesting(base.addingTimeInterval(LANLifecycleDefaults.sessionTTL + 1))
        let expired = await server.handleHTTPRequest(
            method: "GET",
            target: "/api/sources?token=token123",
            headers: [:],
            body: Data()
        )
        XCTAssertEqual(expired.statusCode, 403)
        let json = try jsonObject(from: expired.body)
        XCTAssertEqual(json["ok"] as? Bool, false)
        XCTAssertEqual(
            json["error"] as? String,
            "Companion session has expired. Restart the LAN companion to get a new QR code."
        )
    }

    func testDeadlineUsesSecondsAndStaysValidJustBeforeExpiry() async throws {
        let (server, directory) = try makeServer()
        defer { try? FileManager.default.removeItem(at: directory) }
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        await server.setClockForTesting(base)
        await server.configureMockSessionForTesting(token: "token123")

        // A milliseconds/units bug would expire this request almost immediately.
        await server.setClockForTesting(base.addingTimeInterval(LANLifecycleDefaults.sessionTTL - 1))
        let stillValid = await server.handleHTTPRequest(
            method: "GET",
            target: "/api/sources",
            headers: ["x-companion-token": "token123"],
            body: Data()
        )
        XCTAssertEqual(stillValid.statusCode, 200)

        let deadline = await server.sessionDeadlineForTesting
        XCTAssertEqual(deadline.createdAt, base)
        XCTAssertEqual(deadline.expiresAt, base.addingTimeInterval(LANLifecycleDefaults.sessionTTL))
    }

    func testRestartGeneratesNewTokenAndDeadlineAndOldTokenFailsAtOnce() async throws {
        let (server, directory) = try makeServer()
        defer { try? FileManager.default.removeItem(at: directory) }
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        await server.setClockForTesting(base)
        let first = await server.startMockSessionForTesting()

        // The first QR has expired by the time we restart.
        await server.setClockForTesting(base.addingTimeInterval(LANLifecycleDefaults.sessionTTL + 1))
        let stale = await server.handleHTTPRequest(
            method: "GET",
            target: "/api/sources?token=\(first.token)",
            headers: [:],
            body: Data()
        )
        XCTAssertEqual(stale.statusCode, 403)

        await server.stop()
        let cleared = await server.sessionDeadlineForTesting
        XCTAssertNil(cleared.createdAt)
        XCTAssertNil(cleared.expiresAt)

        // A fresh stop -> start cycle must stamp a new deadline at the new now.
        let restartTime = base.addingTimeInterval(LANLifecycleDefaults.sessionTTL + 2)
        await server.setClockForTesting(restartTime)
        let second = await server.startMockSessionForTesting()
        XCTAssertNotEqual(first.token, second.token)
        let fresh = await server.sessionDeadlineForTesting
        XCTAssertEqual(fresh.createdAt, restartTime)
        XCTAssertEqual(fresh.expiresAt, restartTime.addingTimeInterval(LANLifecycleDefaults.sessionTTL))

        let withNewToken = await server.handleHTTPRequest(
            method: "GET",
            target: "/api/sources?token=\(second.token)",
            headers: [:],
            body: Data()
        )
        XCTAssertEqual(withNewToken.statusCode, 200)
        let withOldToken = await server.handleHTTPRequest(
            method: "GET",
            target: "/api/sources?token=\(first.token)",
            headers: [:],
            body: Data()
        )
        XCTAssertEqual(withOldToken.statusCode, 403)
    }

    func testStoppedSessionRejectsAllTokens() async throws {
        let (server, directory) = try makeServer()
        defer { try? FileManager.default.removeItem(at: directory) }
        await server.configureMockSessionForTesting(token: "token123")
        await server.stop()

        let response = await server.handleHTTPRequest(
            method: "GET",
            target: "/?token=token123",
            headers: [:],
            body: Data()
        )
        XCTAssertEqual(response.statusCode, 403)
    }

    func testCancelledRequestTaskIsRefusedBeforeAnySourceImport() async throws {
        let (server, directory) = try makeServer()
        defer { try? FileManager.default.removeItem(at: directory) }
        await server.configureMockSessionForTesting(token: "token123")

        // Bounded yield loop (no real sleep, no bare continuation): guarantees the
        // task observes cancellation before it reaches the mutating import.
        let task = Task {
            for _ in 0..<1_000 {
                if Task.isCancelled { break }
                await Task.yield()
            }
            return await server.handleHTTPRequest(
                method: "POST",
                target: "/api/source?token=token123",
                headers: [:],
                body: Data("{\"token\":\"token123\",\"fileName\":\"a.js\",\"script\":\"console.log(1)\"}".utf8)
            )
        }
        task.cancel()
        let response = await task.value
        XCTAssertEqual(response.statusCode, 499)
        let json = try jsonObject(from: response.body)
        XCTAssertEqual(json["error"] as? String, "Client disconnected before the request completed.")
    }
}
