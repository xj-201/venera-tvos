import Foundation
#if canImport(JavaScriptCore)
import JavaScriptCore
#endif

/// Result wrapper returned by `JSHookRegistrar` for `ImageLoadingConfig` extraction.
public struct RegisteredImageHooks: Sendable {
    public let hasOnResponse: Bool
    public let hasOnLoadFailed: Bool
    public let hookToken: String?

    public init(hasOnResponse: Bool, hasOnLoadFailed: Bool, hookToken: String?) {
        self.hasOnResponse = hasOnResponse
        self.hasOnLoadFailed = hasOnLoadFailed
        self.hookToken = hookToken
    }
}

#if canImport(JavaScriptCore)
/// Allows `ComicSourceParser` transforms inside `JSEngine` to register `onResponse` / `onLoadFailed`
/// JS callbacks without exposing raw `JSValue` objects outside the runtime queue.
public final class JSHookRegistrar {
    private let registerClosure: (_ onResponse: JSValue?, _ onLoadFailed: JSValue?) -> RegisteredImageHooks

    init(registerClosure: @escaping (_ onResponse: JSValue?, _ onLoadFailed: JSValue?) -> RegisteredImageHooks) {
        self.registerClosure = registerClosure
    }

    public func registerImageHooks(onResponse: JSValue?, onLoadFailed: JSValue?) -> RegisteredImageHooks {
        registerClosure(onResponse, onLoadFailed)
    }
}
#endif

/// Thread-safe JavaScriptCore runtime container executing `Resources/init.js` and Venera `.js`
/// comic source plugins on a dedicated serial dispatch queue.
public final class JSEngine: Sendable {
    public let dependencies: JSBridgeDependencies

    /// Caches only the `init.js` text. The loader (file I/O) runs at most once per engine;
    /// `reset()` still re-evaluates the cached text in a fresh context.
    private let initScriptCache: InitScriptCache

    #if canImport(JavaScriptCore)
    private let runtime: JSRuntimeCore
    #endif

    /// Creates a `JSEngine` configured with explicit `initScript` content, a file `initScriptURL`,
    /// or `Bundle.main` lookup for `init.js`.
    public convenience init(
        initScript: String? = nil,
        initScriptURL: URL? = nil,
        dependencies: JSBridgeDependencies = JSBridgeDependencies()
    ) {
        self.init(
            dependencies: dependencies,
            initScriptCache: InitScriptCache {
                try Self.resolveInitScript(override: initScript, url: initScriptURL)
            }
        )
    }

    /// Internal initializer used by tests to inject a counting `init.js` loader and an
    /// observable hook fired on every continuation resume of an async JS operation.
    /// `@testable import` exposes this to the test target; the hook is never used in
    /// production callers. It is attached only to the four registry-backed entry
    /// points (not `ensureInitialized` / `reset`), so a test can assert that one
    /// operation resumed exactly once.
    convenience init(
        initScriptLoader: @escaping @Sendable () throws -> String,
        dependencies: JSBridgeDependencies = JSBridgeDependencies(),
        resumeHook: (@Sendable () -> Void)? = nil
    ) {
        self.init(
            dependencies: dependencies,
            initScriptCache: InitScriptCache(loader: initScriptLoader),
            resumeHook: resumeHook
        )
    }

    private init(
        dependencies: JSBridgeDependencies,
        initScriptCache: InitScriptCache,
        resumeHook: (@Sendable () -> Void)? = nil
    ) {
        self.dependencies = dependencies
        self.initScriptCache = initScriptCache
        #if canImport(JavaScriptCore)
        self.runtime = JSRuntimeCore(
            dependencies: dependencies,
            initScriptProvider: { try? initScriptCache.resolved() },
            resumeHook: resumeHook
        )
        #endif
    }

    private func resolvedInitScript() throws -> String {
        try initScriptCache.resolved()
    }

    /// Initializes the underlying `JSContext`, injects `sendMessage` and `appVersion`,
    /// and evaluates `Resources/init.js`. Idempotent across concurrent callers.
    public func ensureInitialized() async throws {
        #if canImport(JavaScriptCore)
        let initScript = try resolvedInitScript()
        try await runtime.ensureInitialized(initScript: initScript)
        #else
        throw AppError.jsInitializationFailed("JavaScriptCore is unavailable on this platform.")
        #endif
    }

    /// Tears down the current `JSContext` and re-evaluates `init.js` from scratch.
    /// Every in-flight operation is resumed as `.cancelled` and late callbacks from
    /// the old context are rejected by the generation guard.
    public func reset() async throws {
        #if canImport(JavaScriptCore)
        let initScript = try resolvedInitScript()
        try await runtime.reset(initScript: initScript)
        #else
        throw AppError.jsInitializationFailed("JavaScriptCore is unavailable on this platform.")
        #endif
    }

    /// Evaluates JS code (awaiting any returned Promise) and discards the result.
    public func evaluateVoid(_ script: String, sourceURL: URL? = nil) async throws {
        try await ensureInitialized()
        #if canImport(JavaScriptCore)
        try await runtime.evaluate(script, sourceURL: sourceURL) { _, _, _ in () }
        #else
        throw AppError.jsInitializationFailed("JavaScriptCore is unavailable on this platform.")
        #endif
    }

    /// Evaluates JS code (awaiting any returned Promise) and converts the result into `SendableJSON`.
    public func evaluateJSON(_ script: String, sourceURL: URL? = nil) async throws -> SendableJSON {
        try await ensureInitialized()
        #if canImport(JavaScriptCore)
        return try await runtime.evaluate(script, sourceURL: sourceURL) { value, _, _ in
            ArrayBufferBridge.toSendableJSON(value)
        }
        #else
        throw AppError.jsInitializationFailed("JavaScriptCore is unavailable on this platform.")
        #endif
    }

    #if canImport(JavaScriptCore)
    /// Evaluates JS code (awaiting any returned Promise) and transforms the live `JSValue`
    /// directly inside `JSEngine`'s serial queue before crossing back to Swift concurrency.
    public func evaluate<T: Sendable>(
        _ script: String,
        sourceURL: URL? = nil,
        transform: @escaping @Sendable (JSValue, JSContext, JSHookRegistrar) throws -> T
    ) async throws -> T {
        try await ensureInitialized()
        return try await runtime.evaluate(script, sourceURL: sourceURL, transform: transform)
    }
    #endif

    /// Executes a `compute(funcString, ...args)` function with serialized JSON arguments.
    public func evaluateCompute(functionSource: String, arguments: [SendableJSON]) async throws -> SendableJSON {
        try await ensureInitialized()
        #if canImport(JavaScriptCore)
        return try await runtime.evaluateCompute(functionSource: functionSource, arguments: arguments)
        #else
        throw AppError.jsInitializationFailed("JavaScriptCore is unavailable on this platform.")
        #endif
    }

    /// Invokes a previously registered `ImageLoadingConfig.onResponse(ArrayBuffer)` hook.
    public func invokeImageOnResponse(hookToken: String, data: Data) async throws -> Data {
        try await ensureInitialized()
        #if canImport(JavaScriptCore)
        return try await runtime.invokeImageOnResponse(hookToken: hookToken, data: data)
        #else
        throw AppError.jsInitializationFailed("JavaScriptCore is unavailable on this platform.")
        #endif
    }

    /// Invokes a previously registered `ImageLoadingConfig.onLoadFailed()` hook.
    public func invokeImageOnLoadFailed(hookToken: String) async throws -> ImageLoadingConfig? {
        try await ensureInitialized()
        #if canImport(JavaScriptCore)
        return try await runtime.invokeImageOnLoadFailed(hookToken: hookToken)
        #else
        throw AppError.jsInitializationFailed("JavaScriptCore is unavailable on this platform.")
        #endif
    }

    /// Releases any retained JS closures associated with `hookToken`.
    public func releaseImageHook(hookToken: String) async {
        #if canImport(JavaScriptCore)
        await runtime.releaseImageHook(hookToken: hookToken)
        #endif
    }

    /// Executes `ImageLoadingConfig.modifyImage` inside an isolated JSContext with `init.js` + `Image` APIs.
    public func modifyImage(data: Data, script: String) async throws -> Data {
        let initScript = try resolvedInitScript()
        // Pass the runtime environment so the isolated modifyImage context reports the
        // real appVersion instead of the bridge's default (WP-08B integration wiring).
        return try await ImageManipulationBridge.modifyImage(
            data: data,
            script: script,
            initScript: initScript,
            environment: dependencies.environment
        )
    }

    /// Runs `operation` with a cooperative deadline. On timeout the underlying Task is
    /// cancelled, which forwards a `.cancelled` resume through `withTaskCancellationHandler`.
    ///
    /// This is cooperative only: it cannot interrupt a synchronous JavaScriptCore loop
    /// (a `while(true){}` in a plugin blocks the serial queue). Such loops need an
    /// execution budget in the JS layer, not a Swift watchdog.
    public func withTimeout<T: Sendable>(
        seconds: TimeInterval,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await operation()
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
                throw AppError.cancelled
            }
            guard let first = try await group.next() else {
                throw AppError.cancelled
            }
            group.cancelAll()
            return first
        }
    }

    /// Resolves `init.js` using explicit overrides, `Bundle.main`, or repository `Resources/init.js`.
    public static func resolveInitScript(override: String? = nil, url: URL? = nil) throws -> String {
        if let override, !override.isEmpty {
            return override
        }
        if let url, FileManager.default.fileExists(atPath: url.path) {
            return try String(contentsOf: url, encoding: .utf8)
        }
        if let bundleURL = Bundle.main.url(forResource: "init", withExtension: "js"),
           FileManager.default.fileExists(atPath: bundleURL.path) {
            return try String(contentsOf: bundleURL, encoding: .utf8)
        }
        let cwdFallback = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Resources/init.js")
        if FileManager.default.fileExists(atPath: cwdFallback.path) {
            return try String(contentsOf: cwdFallback, encoding: .utf8)
        }
        throw AppError.initJSNotFound
    }

    #if canImport(JavaScriptCore)
    /// Parses a JS `ImageLoadingConfig` object and retains any `onResponse`/`onLoadFailed` callbacks.
    public static func parseImageLoadingConfig(
        from value: JSValue?,
        registrar: JSHookRegistrar,
        allowModifyAndFailHooks: Bool = true
    ) -> ImageLoadingConfig? {
        JSRuntimeCore.parseImageLoadingConfig(
            from: value,
            registrar: registrar,
            allowModifyAndFailHooks: allowModifyAndFailHooks
        )
    }
    #endif
}

#if canImport(JavaScriptCore)
// MARK: - Queue-Confined JavaScriptCore Execution Core

private final class JSRuntimeCore: @unchecked Sendable {
    private struct ImageHookEntry {
        let onResponse: JSValue?
        let onLoadFailed: JSValue?
    }

    private let queue: DispatchQueue
    private let dependencies: JSBridgeDependencies
    private let bridge: SendMessageBridge
    private let exceptionBox = LockedStringBox()

    /// Test-only observability: fired once per `EngineOnceContinuation.resume*` call
    /// belonging to a registry-backed operation (never for init/reset). `nil` in
    /// production. The hook itself is `@Sendable`; all state it touches is owned by
    /// the caller (e.g. a lock-protected counter in tests).
    private let resumeHook: (@Sendable () -> Void)?

    /// Queue-confined active-operation registry and context generation.
    private let registry = JSOperationRegistry()
    private var generation: JSGeneration = 0

    private var vm: JSVirtualMachine?
    private var context: JSContext?
    private var isInitialized = false
    private var imageHooks: [String: ImageHookEntry] = [:]

    init(
        dependencies: JSBridgeDependencies,
        initScriptProvider: @escaping @Sendable () -> String?,
        resumeHook: (@Sendable () -> Void)? = nil
    ) {
        let serialQueue = DispatchQueue(label: "com.venera.jsruntime.serial", qos: .userInitiated)
        self.queue = serialQueue
        self.dependencies = dependencies
        self.resumeHook = resumeHook
        self.bridge = SendMessageBridge(
            dependencies: dependencies,
            queue: serialQueue,
            initScriptProvider: initScriptProvider
        )
    }

    // MARK: - Lifecycle

    func ensureInitialized(initScript: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            let once = EngineOnceContinuation(continuation)
            queue.async { [self] in
                if self.isInitialized, self.context != nil {
                    once.resume(returning: ())
                    return
                }
                do {
                    try self.initializeContextOnQueue(initScript: initScript)
                    once.resume(returning: ())
                } catch {
                    once.resume(throwing: error)
                }
            }
        }
    }

    func reset(initScript: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            let once = EngineOnceContinuation(continuation)
            queue.async { [self] in
                // Bump generation first: callbacks captured under the old generation
                // become stale before any in-flight continuation is resumed.
                self.generation += 1
                self.registry.cancelAll()
                self.imageHooks.removeAll()
                self.bridge.reset()
                self.context = nil
                self.vm = nil
                self.isInitialized = false
                do {
                    try self.initializeContextOnQueue(initScript: initScript)
                    once.resume(returning: ())
                } catch {
                    once.resume(throwing: error)
                }
            }
        }
    }

    // MARK: - Async operations (all funnel through one registry + generation)

    func evaluate<T: Sendable>(
        _ script: String,
        sourceURL: URL?,
        transform: @escaping @Sendable (JSValue, JSContext, JSHookRegistrar) throws -> T
    ) async throws -> T {
        let operation = JSOperation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, any Error>) in
                let once = EngineOnceContinuation(continuation, onResume: self.resumeHook)
                queue.async { [self] in
                    guard let context = self.context else {
                        operation.markFinished()
                        once.resume(throwing: AppError.jsInitializationFailed("JSContext is not initialized"))
                        return
                    }
                    guard let started = self.beginOperation(once: once, operation: operation) else { return }
                    let id = started.id
                    let gen = started.generation

                    self.exceptionBox.clear()
                    context.exception = nil

                    let result: JSValue?
                    if let sourceURL {
                        result = context.evaluateScript(script, withSourceURL: sourceURL)
                    } else {
                        result = context.evaluateScript(script)
                    }

                    if let errorMessage = self.consumeException(in: context) {
                        self.finish(id: id, operation: operation)
                        once.resume(throwing: AppError.fromJSError(errorMessage))
                        return
                    }

                    let registrar = self.makeRegistrar()
                    guard let result else {
                        self.finish(id: id, operation: operation)
                        do {
                            let undefined = JSValue(undefinedIn: context)!
                            once.resume(returning: try transform(undefined, context, registrar))
                        } catch {
                            once.resume(throwing: error)
                        }
                        return
                    }

                    if Self.isPromise(result, in: context) {
                        self.installPromiseHandlers(
                            on: result, in: context, id: id, generation: gen,
                            operation: operation, once: once,
                            fulfill: { [weak self] ctx, value in
                                guard let self else { throw AppError.cancelled }
                                return try transform(value, ctx, self.makeRegistrar())
                            },
                            reject: { AppError.fromJSError(Self.formatJSValueError($0)) }
                        )
                    } else {
                        self.finish(id: id, operation: operation)
                        do {
                            once.resume(returning: try transform(result, context, registrar))
                        } catch {
                            once.resume(throwing: error)
                        }
                    }
                }
            }
        } onCancel: {
            operation.requestCancellation()
        }
    }

    func evaluateCompute(functionSource: String, arguments: [SendableJSON]) async throws -> SendableJSON {
        let operation = JSOperation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<SendableJSON, any Error>) in
                let once = EngineOnceContinuation(continuation, onResume: self.resumeHook)
                queue.async { [self] in
                    guard let context = self.context else {
                        operation.markFinished()
                        once.resume(throwing: AppError.jsInitializationFailed("JSContext is not initialized"))
                        return
                    }
                    guard let started = self.beginOperation(once: once, operation: operation) else { return }
                    let id = started.id
                    let gen = started.generation

                    self.exceptionBox.clear()
                    context.exception = nil

                    let fnValue = context.evaluateScript("(\(functionSource))")
                    if let errorMessage = self.consumeException(in: context) {
                        self.finish(id: id, operation: operation)
                        once.resume(throwing: AppError.fromJSError(errorMessage))
                        return
                    }
                    guard let fnValue, !fnValue.isNull, !fnValue.isUndefined else {
                        self.finish(id: id, operation: operation)
                        once.resume(throwing: AppError.jsException("The provided code does not evaluate to a function."))
                        return
                    }

                    let jsArgs = arguments.map { ArrayBufferBridge.toJSValue($0, in: context) }
                    let result = fnValue.call(withArguments: jsArgs)
                    if let errorMessage = self.consumeException(in: context) {
                        self.finish(id: id, operation: operation)
                        once.resume(throwing: AppError.fromJSError(errorMessage))
                        return
                    }

                    if let result, Self.isPromise(result, in: context) {
                        self.installPromiseHandlers(
                            on: result, in: context, id: id, generation: gen,
                            operation: operation, once: once,
                            fulfill: { _, value in ArrayBufferBridge.toSendableJSON(value) },
                            reject: { AppError.fromJSError(Self.formatJSValueError($0)) }
                        )
                    } else {
                        self.finish(id: id, operation: operation)
                        once.resume(returning: ArrayBufferBridge.toSendableJSON(result))
                    }
                }
            }
        } onCancel: {
            operation.requestCancellation()
        }
    }

    func invokeImageOnResponse(hookToken: String, data: Data) async throws -> Data {
        let operation = JSOperation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, any Error>) in
                let once = EngineOnceContinuation(continuation, onResume: self.resumeHook)
                queue.async { [self] in
                    guard let context = self.context,
                          let entry = self.imageHooks[hookToken],
                          let onResponse = entry.onResponse else {
                        operation.markFinished()
                        once.resume(returning: data)
                        return
                    }
                    guard let started = self.beginOperation(once: once, operation: operation) else { return }
                    let id = started.id
                    let gen = started.generation

                    self.exceptionBox.clear()
                    context.exception = nil

                    let bufferArg = ArrayBufferBridge.makeArrayBuffer(from: data, in: context)
                    let result = onResponse.call(withArguments: [bufferArg])
                    if let err = self.consumeException(in: context) {
                        self.finish(id: id, operation: operation)
                        once.resume(throwing: AppError.fromJSError(err))
                        return
                    }

                    if let result, Self.isPromise(result, in: context) {
                        self.installPromiseHandlers(
                            on: result, in: context, id: id, generation: gen,
                            operation: operation, once: once,
                            fulfill: { _, value in
                                guard let outData = ArrayBufferBridge.extractData(from: value) else {
                                    throw AppError.invalidResponse("onResponse hook did not return ArrayBuffer")
                                }
                                return outData
                            },
                            reject: { AppError.fromJSError(Self.formatJSValueError($0)) }
                        )
                    } else if let outData = ArrayBufferBridge.extractData(from: result) {
                        self.finish(id: id, operation: operation)
                        once.resume(returning: outData)
                    } else {
                        self.finish(id: id, operation: operation)
                        once.resume(throwing: AppError.invalidResponse("onResponse hook did not return ArrayBuffer"))
                    }
                }
            }
        } onCancel: {
            operation.requestCancellation()
        }
    }

    func invokeImageOnLoadFailed(hookToken: String) async throws -> ImageLoadingConfig? {
        let operation = JSOperation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<ImageLoadingConfig?, any Error>) in
                let once = EngineOnceContinuation(continuation, onResume: self.resumeHook)
                queue.async { [self] in
                    guard let context = self.context,
                          let entry = self.imageHooks[hookToken],
                          let onLoadFailed = entry.onLoadFailed else {
                        operation.markFinished()
                        once.resume(returning: nil)
                        return
                    }
                    guard let started = self.beginOperation(once: once, operation: operation) else { return }
                    let id = started.id
                    let gen = started.generation

                    self.exceptionBox.clear()
                    context.exception = nil

                    let result = onLoadFailed.call(withArguments: [])
                    if let err = self.consumeException(in: context) {
                        self.finish(id: id, operation: operation)
                        once.resume(throwing: AppError.fromJSError(err))
                        return
                    }

                    let registrar = self.makeRegistrar()
                    if let result, Self.isPromise(result, in: context) {
                        self.installPromiseHandlers(
                            on: result, in: context, id: id, generation: gen,
                            operation: operation, once: once,
                            fulfill: { [weak self] _, value in
                                guard let self else { return nil }
                                return Self.parseImageLoadingConfig(from: value, registrar: self.makeRegistrar())
                            },
                            reject: { AppError.fromJSError(Self.formatJSValueError($0)) }
                        )
                    } else {
                        self.finish(id: id, operation: operation)
                        once.resume(returning: Self.parseImageLoadingConfig(from: result, registrar: registrar))
                    }
                }
            }
        } onCancel: {
            operation.requestCancellation()
        }
    }

    func releaseImageHook(hookToken: String) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                self.imageHooks.removeValue(forKey: hookToken)
                continuation.resume()
            }
        }
    }

    // MARK: - Shared queue-confined operation plumbing

    /// Registers the operation and installs a cancel bridge between Swift cancellation
    /// and the JS serial queue. Returns `nil` when cancellation won the race (the caller
    /// must stop; `.cancelled` has already been resumed on the queue).
    private func beginOperation<T: Sendable>(
        once: EngineOnceContinuation<T>,
        operation: JSOperation
    ) -> (id: UInt64, generation: JSGeneration)? {
        let gen = self.generation
        let id = registry.allocateID()

        // Invoked from an arbitrary thread by `onCancel`: hop onto the serial queue
        // before touching registry / continuation.
        let queueCancel: @Sendable () -> Void = { [weak self] in
            guard let self else { return }
            self.queue.async {
                self.registry.remove(id: id)
                operation.markFinished()
                once.resume(throwing: AppError.cancelled)
            }
        }

        if operation.installCancelAction(queueCancel) {
            // Cancellation won the race before registration. Tear down on this exit
            // as well so no terminal operation is left registered or active.
            registry.remove(id: id)
            operation.markFinished()
            once.resume(throwing: AppError.cancelled)
            return nil
        }

        // Queue-confined cancel used by `reset().cancelAll()`.
        registry.register(id: id, generation: gen) {
            operation.markFinished()
            once.resume(throwing: AppError.cancelled)
        }
        return (id, gen)
    }

    /// Removes the registration and marks the operation terminal. Must be called on
    /// the JS serial queue on every terminal path before resuming the continuation.
    private func finish(id: UInt64, operation: JSOperation) {
        registry.remove(id: id)
        operation.markFinished()
    }

    private func isActive(id: UInt64, generation: JSGeneration) -> Bool {
        registry.isCurrent(id: id, generation: generation) && self.generation == generation
    }

    /// Attaches `then` handlers that route both outcomes back onto the serial queue,
    /// guarded by generation + registry so a settled promise from a reset/cancelled
    /// context can never transform values in the new context.
    private func installPromiseHandlers<T: Sendable>(
        on promise: JSValue,
        in context: JSContext,
        id: UInt64,
        generation: JSGeneration,
        operation: JSOperation,
        once: EngineOnceContinuation<T>,
        fulfill: @escaping @Sendable (JSContext, JSValue) throws -> T,
        reject: @escaping @Sendable (JSValue) -> AppError
    ) {
        let onFulfilled: @convention(block) (JSValue) -> Void = { [weak self] resolved in
            guard let self else { return }
            self.queue.async {
                guard self.isActive(id: id, generation: generation) else {
                    // Late callback from a reset/cancelled operation. Clean up on this
                    // exit too so no terminal entry lingers in the registry.
                    self.finish(id: id, operation: operation)
                    return
                }
                self.finish(id: id, operation: operation)
                guard let ctx = self.context else {
                    once.resume(throwing: AppError.cancelled)
                    return
                }
                do {
                    once.resume(returning: try fulfill(ctx, resolved))
                } catch {
                    once.resume(throwing: error)
                }
            }
        }
        let onRejected: @convention(block) (JSValue) -> Void = { [weak self] rejected in
            guard let self else { return }
            self.queue.async {
                guard self.isActive(id: id, generation: generation) else {
                    // Late callback from a reset/cancelled operation. Clean up on this
                    // exit too so no terminal entry lingers in the registry.
                    self.finish(id: id, operation: operation)
                    return
                }
                self.finish(id: id, operation: operation)
                once.resume(throwing: reject(rejected))
            }
        }
        promise.invokeMethod("then", withArguments: [onFulfilled, onRejected])
        if let errorMessage = consumeException(in: context) {
            finish(id: id, operation: operation)
            once.resume(throwing: AppError.fromJSError(errorMessage))
        }
    }

    // MARK: - Internal Helpers (Queue-Confined)

    private func initializeContextOnQueue(initScript: String) throws {
        let newVM = JSVirtualMachine()
        let contextBox: JSContext? = JSContext(virtualMachine: newVM)
        guard let newContext = contextBox else {
            throw AppError.jsInitializationFailed("Failed to allocate JSContext")
        }

        let box = self.exceptionBox
        newContext.exceptionHandler = { _, exc in
            let excVal: JSValue? = exc
            box.set(Self.formatJSValueError(excVal))
        }

        bridge.attach(to: newContext)
        let sendMessageBlock: @convention(block) (JSValue) -> JSValue? = { [weak self, weak newContext] message in
            let current: JSContext? = JSContext.current()
            guard let activeCtx = current ?? newContext else {
                return nil
            }
            guard let self else {
                return JSValue(undefinedIn: activeCtx)
            }
            return self.bridge.handle(message: message, in: activeCtx)
        }

        newContext.setObject(sendMessageBlock, forKeyedSubscript: "sendMessage" as NSString)
        newContext.setObject(dependencies.environment.appVersion, forKeyedSubscript: "appVersion" as NSString)

        exceptionBox.clear()
        newContext.evaluateScript(initScript, withSourceURL: URL(string: "venera://init.js"))
        if let err = consumeException(in: newContext) {
            throw AppError.jsInitializationFailed(err)
        }

        self.vm = newVM
        self.context = newContext
        self.isInitialized = true
    }

    private func makeRegistrar() -> JSHookRegistrar {
        JSHookRegistrar { [weak self] onResponse, onLoadFailed in
            let hasResp = onResponse.map { !$0.isNull && !$0.isUndefined && $0.isObject } ?? false
            let hasFail = onLoadFailed.map { !$0.isNull && !$0.isUndefined && $0.isObject } ?? false
            guard let self, (hasResp || hasFail) else {
                return RegisteredImageHooks(hasOnResponse: false, hasOnLoadFailed: false, hookToken: nil)
            }
            let token = UUID().uuidString
            self.imageHooks[token] = ImageHookEntry(
                onResponse: hasResp ? onResponse : nil,
                onLoadFailed: hasFail ? onLoadFailed : nil
            )
            return RegisteredImageHooks(hasOnResponse: hasResp, hasOnLoadFailed: hasFail, hookToken: token)
        }
    }

    static func parseImageLoadingConfig(
        from value: JSValue?,
        registrar: JSHookRegistrar,
        allowModifyAndFailHooks: Bool = true
    ) -> ImageLoadingConfig? {
        guard let value, !value.isNull, !value.isUndefined, value.isObject else {
            return nil
        }
        let url = ArrayBufferBridge.stringValue(value.forProperty("url"))
        let method = ArrayBufferBridge.stringValue(value.forProperty("method"))
        var headers: [String: String] = [:]
        if let headersVal = value.forProperty("headers"), headersVal.isObject {
            for (k, v) in ArrayBufferBridge.orderedEntries(of: headersVal) {
                if let str = ArrayBufferBridge.stringValue(v) {
                    headers[k] = str
                }
            }
        }

        var bodyData: Data?
        var bodyString: String?
        if let dataVal = value.forProperty("data"), !dataVal.isNull, !dataVal.isUndefined {
            if ArrayBufferBridge.isBinaryValue(dataVal),
               let extracted = ArrayBufferBridge.extractData(from: dataVal) {
                bodyData = extracted
            } else if dataVal.isString {
                bodyString = dataVal.toString()
            } else {
                let json = ArrayBufferBridge.toSendableJSON(dataVal)
                if let encoded = try? JSONEncoder().encode(json) {
                    bodyData = encoded
                }
            }
        }

        let modifyImageScript = allowModifyAndFailHooks
            ? ArrayBufferBridge.stringValue(value.forProperty("modifyImage"))
            : nil
        let onResponse = value.forProperty("onResponse")
        let onLoadFailed = allowModifyAndFailHooks ? value.forProperty("onLoadFailed") : nil
        let hooks = registrar.registerImageHooks(onResponse: onResponse, onLoadFailed: onLoadFailed)

        return ImageLoadingConfig(
            url: url,
            method: method,
            headers: headers,
            bodyData: bodyData,
            bodyString: bodyString,
            hasOnResponseHook: hooks.hasOnResponse,
            modifyImageScript: modifyImageScript,
            hasOnLoadFailedHook: hooks.hasOnLoadFailed,
            hookToken: hooks.hookToken
        )
    }

    private func consumeException(in context: JSContext) -> String? {
        let excProp: JSValue? = context.exception
        context.exception = nil
        if let excProp, !excProp.isNull, !excProp.isUndefined {
            _ = exceptionBox.take()
            return Self.formatJSValueError(excProp)
        }
        return exceptionBox.take()
    }

    private static func isPromise(_ value: JSValue, in context: JSContext) -> Bool {
        guard !value.isNull, !value.isUndefined, value.isObject else {
            return false
        }
        guard let fn = context.evaluateScript("(v) => !!v && typeof v.then === 'function'") else {
            return false
        }
        return fn.call(withArguments: [value])?.toBool() ?? false
    }

    private static func formatJSValueError(_ value: JSValue?) -> String {
        guard let value, !value.isNull, !value.isUndefined else {
            return "Unknown JavaScript error"
        }
        if value.isString {
            return value.toString()
        }
        if value.isObject {
            if let message = ArrayBufferBridge.stringValue(value.forProperty("message")), !message.isEmpty {
                return message
            }
        }
        return value.toString()
    }
}

private final class LockedStringBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?

    func set(_ newValue: String) {
        lock.lock()
        value = newValue
        lock.unlock()
    }

    func take() -> String? {
        lock.lock()
        defer { lock.unlock() }
        let current = value
        value = nil
        return current
    }

    func clear() {
        lock.lock()
        value = nil
        lock.unlock()
    }
}

private final class EngineOnceContinuation<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, any Error>?
    /// Test-only observability: fired on every resume call (including a would-be
    /// duplicate) before the once-guard drops it, so a double-resume is countable.
    private let onResume: (@Sendable () -> Void)?

    init(
        _ continuation: CheckedContinuation<T, any Error>,
        onResume: (@Sendable () -> Void)? = nil
    ) {
        self.continuation = continuation
        self.onResume = onResume
    }

    func resume(returning value: T) {
        lock.lock()
        let current = continuation
        continuation = nil
        lock.unlock()
        onResume?()
        current?.resume(returning: value)
    }

    func resume(throwing error: any Error) {
        lock.lock()
        let current = continuation
        continuation = nil
        lock.unlock()
        onResume?()
        current?.resume(throwing: error)
    }
}
#endif
