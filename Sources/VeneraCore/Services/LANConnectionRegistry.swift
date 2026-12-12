import Foundation

/// Default values for the LAN companion connection/session lifecycle.
///
/// Kept together so the numbers and their rationale are reviewed in one place.
/// All three are deliberately conservative: this server only exists for a short,
/// interactive QR setup flow on a trusted Wi-Fi, not for general-purpose traffic.
enum LANLifecycleDefaults {
    /// A mobile browser opens ~6 parallel connections per host for the companion
    /// page (HTML + `/api/sources` + import calls). 8 leaves headroom for one more
    /// tab or a retry, while still bounding how many sockets a stuck peer can hold.
    static let maximumConnections = 8

    /// A companion request is driven by a person scanning a QR code and tapping
    /// Import. 30 seconds of silence means the peer is gone (or never sent a
    /// request), so the slot can be released without hurting normal use.
    static let idleTimeout: TimeInterval = 30

    /// The QR/token is a one-time setup credential shown on the TV screen. 15
    /// minutes is long enough to scan, import cookies and install a `.js` source,
    /// but short enough to limit exposure if someone photographs the QR code.
    static let sessionTTL: TimeInterval = 15 * 60
}

/// Explicit lifecycle state of one accepted `NWConnection`.
///
/// `.handling` is intentionally exempt from idle eviction: a request handler may
/// be doing a slow source import or index fetch and must not be cancelled by the
/// read-idle timer. `.closing` means a response is being flushed before cancel.
enum LANConnectionState: String, Sendable, Equatable {
    case idle
    case reading
    case handling
    case closing
}

/// Read-only view of a registry entry, used by tests and diagnostics.
struct LANConnectionSnapshot: Sendable, Equatable {
    let id: UUID
    let state: LANConnectionState
    let lastActivity: Date
}

enum LANConnectionRegistryError: Error, Sendable, Equatable {
    case maximumConnectionsReached(limit: Int)
}

/// Bounds simultaneous LAN companion sockets, tracks per-connection state, and
/// identifies the in-flight request token whose task must be cancelled when a
/// connection goes away.
///
/// Every method is synchronous and serializes its mutations with `NSLock.withLock`
/// (never `lock()` / `unlock()` from an async context). This lets
/// `NWListenerCoordinator` call it directly from its serial dispatch queue without
/// leaving that queue, and lets tests drive the exact same state machine with
/// injected dates instead of real sockets or real sleeps.
final class LANConnectionRegistry: @unchecked Sendable {
    private struct Entry {
        var state: LANConnectionState
        var lastActivity: Date
    }

    private let lock = NSLock()
    private let maximumConnections: Int
    private let idleTimeout: TimeInterval
    private var entries: [UUID: Entry] = [:]
    /// connection id -> opaque id of the request task currently in flight.
    private var requestTokens: [UUID: UUID] = [:]

    init(
        maximumConnections: Int = LANLifecycleDefaults.maximumConnections,
        idleTimeout: TimeInterval = LANLifecycleDefaults.idleTimeout
    ) {
        self.maximumConnections = max(1, maximumConnections)
        self.idleTimeout = max(0, idleTimeout)
    }

    var maximumConnectionCount: Int { maximumConnections }
    var idleTimeoutSeconds: TimeInterval { idleTimeout }

    /// Reserves a slot for a newly accepted connection. Fails fast when the cap is
    /// reached so a slow peer cannot starve later clients.
    func register(id: UUID, now: Date) throws {
        try lock.withLock {
            guard entries.count < maximumConnections else {
                throw LANConnectionRegistryError.maximumConnectionsReached(limit: maximumConnections)
            }
            entries[id] = Entry(state: .idle, lastActivity: now)
        }
    }

    func transition(id: UUID, to state: LANConnectionState, now: Date) {
        lock.withLock {
            guard var entry = entries[id] else { return }
            entry.state = state
            entry.lastActivity = now
            entries[id] = entry
        }
    }

    /// Records fresh read activity so the idle timer treats the connection as live.
    func touch(id: UUID, now: Date) {
        lock.withLock {
            guard var entry = entries[id] else { return }
            entry.lastActivity = now
            entries[id] = entry
        }
    }

    /// Whether an entry is read-idle (not currently handling a request) and has
    /// been silent for at least the configured timeout.
    func isIdle(id: UUID, now: Date) -> Bool {
        lock.withLock {
            guard let entry = entries[id], Self.isReadIdle(entry.state) else { return false }
            return now.timeIntervalSince(entry.lastActivity) >= idleTimeout
        }
    }

    /// Removes all read-idle connections that exceeded the timeout and returns
    /// their ids so the coordinator can cancel the matching sockets.
    @discardableResult
    func pruneIdle(now: Date) -> [UUID] {
        lock.withLock {
            var removed: [UUID] = []
            for (id, entry) in entries where Self.isReadIdle(entry.state) {
                guard now.timeIntervalSince(entry.lastActivity) >= idleTimeout else { continue }
                entries.removeValue(forKey: id)
                requestTokens.removeValue(forKey: id)
                removed.append(id)
            }
            return removed
        }
    }

    /// Marks a request task as in flight for `id` and returns its opaque token.
    /// The coordinator maps this token to a real `Task` it can cancel.
    @discardableResult
    func beginRequest(id: UUID, now: Date) -> UUID? {
        lock.withLock {
            guard var entry = entries[id] else { return nil }
            let token = UUID()
            requestTokens[id] = token
            entry.state = .handling
            entry.lastActivity = now
            entries[id] = entry
            return token
        }
    }

    /// Clears the in-flight marker when a request finishes normally.
    @discardableResult
    func endRequest(id: UUID) -> UUID? {
        lock.withLock {
            requestTokens.removeValue(forKey: id)
        }
    }

    /// Removes one connection (client disconnect, error, or completed response)
    /// and returns the request tokens whose tasks must be cancelled.
    @discardableResult
    func remove(id: UUID) -> [UUID] {
        lock.withLock {
            entries.removeValue(forKey: id)
            if let token = requestTokens.removeValue(forKey: id) {
                return [token]
            }
            return []
        }
    }

    /// Clears every connection, e.g. on `NWListener.stop`, `.failed` or `.cancelled`.
    /// Returned tokens must all be cancelled by the caller.
    @discardableResult
    func removeAll() -> [UUID] {
        lock.withLock {
            entries.removeAll()
            let tokens = Array(requestTokens.values)
            requestTokens.removeAll()
            return tokens
        }
    }

    func count() -> Int {
        lock.withLock { entries.count }
    }

    func state(of id: UUID) -> LANConnectionState? {
        lock.withLock { entries[id]?.state }
    }

    func lastActivity(of id: UUID) -> Date? {
        lock.withLock { entries[id]?.lastActivity }
    }

    func snapshot() -> [LANConnectionSnapshot] {
        lock.withLock {
            entries.map { LANConnectionSnapshot(id: $0.key, state: $0.value.state, lastActivity: $0.value.lastActivity) }
        }
    }

    private static func isReadIdle(_ state: LANConnectionState) -> Bool {
        state == .idle || state == .reading
    }
}
