import Foundation

/// Monotonic context generation. Every async JS callback captures the generation it
/// was created under; `reset()` increments it so a late callback from a discarded
/// context can never transform values inside the new context.
typealias JSGeneration = UInt64

/// Thread-safe cache of the `init.js` script *text* only. Evaluation state is never
/// cached: `reset()` re-evaluates the cached string in a fresh `JSContext`. The loader
/// performs any file I/O and runs at most once per `JSEngine` instance, so repeated
/// `evaluate` calls no longer hit the filesystem.
final class InitScriptCache: @unchecked Sendable {
    private let lock = NSLock()
    private let loader: @Sendable () throws -> String
    private var cached: String?

    init(loader: @escaping @Sendable () throws -> String) {
        self.loader = loader
    }

    func resolved() throws -> String {
        lock.lock()
        if let cached {
            lock.unlock()
            return cached
        }
        lock.unlock()

        // File I/O stays outside the lock; a concurrent caller may win the race,
        // in which case its value is adopted below.
        let value = try loader()

        lock.lock()
        if let cached {
            lock.unlock()
            return cached
        }
        cached = value
        lock.unlock()
        return value
    }
}

/// Thread-safe cancellation + terminal-state flag for a single async JS operation.
///
/// `requestCancellation()` is invoked from `withTaskCancellationHandler.onCancel` on
/// an arbitrary thread. The actual continuation resume is owned by `cancelAction`,
/// which always hops onto the JS serial queue. No continuation and no user transform
/// is ever executed while `lock` is held.
final class JSOperation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancellationRequested = false
    private var cancelAction: (@Sendable () -> Void)?
    private var isFinished = false

    /// Called from an arbitrary thread when the caller's Task is cancelled.
    func requestCancellation() {
        lock.lock()
        if isFinished {
            lock.unlock()
            return
        }
        cancellationRequested = true
        let action = cancelAction
        lock.unlock()
        action?()
    }

    /// Called on the JS serial queue right after the operation is registered.
    /// - Returns: `true` when cancellation arrived before registration. In that
    ///   case the caller must resume `.cancelled` itself and must not start JS work.
    @discardableResult
    func installCancelAction(_ action: @escaping @Sendable () -> Void) -> Bool {
        lock.lock()
        if isFinished {
            lock.unlock()
            return true
        }
        let shouldCancel = cancellationRequested
        if !shouldCancel {
            cancelAction = action
        }
        lock.unlock()
        return shouldCancel
    }

    /// Called on the JS serial queue on every terminal path. Once finished, later
    /// cancels are no-ops and cannot resume the continuation a second time.
    func markFinished() {
        lock.lock()
        isFinished = true
        cancelAction = nil
        lock.unlock()
    }
}

/// Queue-confined registry of in-flight JS operations. Every member must be touched
/// only on the JS serial queue. Registration happens before JS work starts, and every
/// completion / error / cancellation path removes its entry.
final class JSOperationRegistry: @unchecked Sendable {
    struct Entry {
        let generation: JSGeneration
        /// Queue-confined cancel: resumes the operation's continuation as cancelled.
        let cancel: @Sendable () -> Void
    }

    private var nextID: UInt64 = 1
    private var entries: [UInt64: Entry] = [:]

    @discardableResult
    func allocateID() -> UInt64 {
        let id = nextID
        nextID += 1
        return id
    }

    func register(id: UInt64, generation: JSGeneration, cancel: @escaping @Sendable () -> Void) {
        entries[id] = Entry(generation: generation, cancel: cancel)
    }

    func remove(id: UInt64) {
        entries.removeValue(forKey: id)
    }

    /// A callback may settle only while its own operation is still registered under
    /// the same generation. Stale / reset / cancelled operations fail this check.
    func isCurrent(id: UInt64, generation: JSGeneration) -> Bool {
        entries[id]?.generation == generation
    }

    /// Drains all operations. Called by `reset()` so no continuation outlives the
    /// context it was created in.
    func cancelAll() {
        let pending = Array(entries.values)
        entries.removeAll()
        for entry in pending {
            entry.cancel()
        }
    }

    var count: Int { entries.count }
}
