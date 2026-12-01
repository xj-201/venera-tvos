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

    private let initScriptOverride: String?
    private let initScriptURL: URL?

    #if canImport(JavaScriptCore)
    private let runtime: JSRuntimeCore
    #endif

    /// Creates a `JSEngine` configured with explicit `initScript` content, a file `initScriptURL`,
    /// or `Bundle.main` lookup for `init.js`.
    public init(
        initScript: String? = nil,
        initScriptURL: URL? = nil,
        dependencies: JSBridgeDependencies = JSBridgeDependencies()
    ) {
        self.initScriptOverride = initScript
        self.initScriptURL = initScriptURL
        self.dependencies = dependencies
        #if canImport(JavaScriptCore)
        self.runtime = JSRuntimeCore(
            dependencies: dependencies,
            initScriptProvider: { [initScript, initScriptURL] in
                try? Self.resolveInitScript(override: initScript, url: initScriptURL)
            }
        )
        #endif
    }

    /// Initializes the underlying `JSContext`, injects `sendMessage` and `appVersion`,
    /// and evaluates `Resources/init.js`. Idempotent across concurrent callers.
    public func ensureInitialized() async throws {
        #if canImport(JavaScriptCore)
        let initScript = try Self.resolveInitScript(override: initScriptOverride, url: initScriptURL)
        try await runtime.ensureInitialized(initScript: initScript)
        #else
        throw AppError.jsInitializationFailed("JavaScriptCore is unavailable on this platform.")
        #endif
    }

    /// Tears down the current `JSContext` and re-evaluates `init.js` from scratch.
    public func reset() async throws {
        #if canImport(JavaScriptCore)
        let initScript = try Self.resolveInitScript(override: initScriptOverride, url: initScriptURL)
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
        let initScript = try Self.resolveInitScript(override: initScriptOverride, url: initScriptURL)
        return try await ImageManipulationBridge.modifyImage(data: data, script: script, initScript: initScript)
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

    private var vm: JSVirtualMachine?
    private var context: JSContext?
    private var isInitialized = false
    private var imageHooks: [String: ImageHookEntry] = [:]
    private var nextContinuationID: UInt64 = 1
    private var activeCancelHandlers: [UInt64: () -> Void] = [:]

    init(
        dependencies: JSBridgeDependencies,
        initScriptProvider: @escaping @Sendable () -> String?
    ) {
        let serialQueue = DispatchQueue(label: "com.venera.jsruntime.serial", qos: .userInitiated)
        self.queue = serialQueue
        self.dependencies = dependencies
        self.bridge = SendMessageBridge(
            dependencies: dependencies,
            queue: serialQueue,
            initScriptProvider: initScriptProvider
        )
    }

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
                let pendingCancels = Array(self.activeCancelHandlers.values)
                self.activeCancelHandlers.removeAll()
                for cancel in pendingCancels {
                    cancel()
                }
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

    func evaluate<T: Sendable>(
        _ script: String,
        sourceURL: URL?,
        transform: @escaping @Sendable (JSValue, JSContext, JSHookRegistrar) throws -> T
    ) async throws -> T {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, any Error>) in
            let once = EngineOnceContinuation(continuation)
            queue.async { [self] in
                guard let context = self.context else {
                    once.resume(throwing: AppError.jsInitializationFailed("JSContext is not initialized"))
                    return
                }

                let contID = self.nextContinuationID
                self.nextContinuationID += 1
                self.activeCancelHandlers[contID] = {
                    once.resume(throwing: AppError.cancelled)
                }

                self.exceptionBox.clear()
                context.exception = nil

                let result: JSValue?
                if let sourceURL {
                    result = context.evaluateScript(script, withSourceURL: sourceURL)
                } else {
                    result = context.evaluateScript(script)
                }

                if let errorMessage = self.consumeException(in: context) {
                    self.activeCancelHandlers.removeValue(forKey: contID)
                    once.resume(throwing: AppError.fromJSError(errorMessage))
                    return
                }

                let registrar = self.makeRegistrar()
                guard let result else {
                    self.activeCancelHandlers.removeValue(forKey: contID)
                    do {
                        let undefined = JSValue(undefinedIn: context)!
                        let transformed = try transform(undefined, context, registrar)
                        once.resume(returning: transformed)
                    } catch {
                        once.resume(throwing: error)
                    }
                    return
                }

                if Self.isPromise(result, in: context) {
                    let onFulfilled: @convention(block) (JSValue) -> Void = { [weak self] resolvedValue in
                        guard let self, let activeContext = self.context else {
                            once.resume(throwing: AppError.cancelled)
                            return
                        }
                        self.activeCancelHandlers.removeValue(forKey: contID)
                        do {
                            let transformed = try transform(resolvedValue, activeContext, self.makeRegistrar())
                            once.resume(returning: transformed)
                        } catch {
                            once.resume(throwing: error)
                        }
                    }
                    let onRejected: @convention(block) (JSValue) -> Void = { [weak self] rejectedValue in
                        self?.activeCancelHandlers.removeValue(forKey: contID)
                        let message = Self.formatJSValueError(rejectedValue)
                        once.resume(throwing: AppError.fromJSError(message))
                    }
                    result.invokeMethod("then", withArguments: [onFulfilled, onRejected])
                    if let errorMessage = self.consumeException(in: context) {
                        self.activeCancelHandlers.removeValue(forKey: contID)
                        once.resume(throwing: AppError.fromJSError(errorMessage))
                    }
                } else {
                    self.activeCancelHandlers.removeValue(forKey: contID)
                    do {
                        let transformed = try transform(result, context, registrar)
                        once.resume(returning: transformed)
                    } catch {
                        once.resume(throwing: error)
                    }
                }
            }
        }
    }

    func evaluateCompute(functionSource: String, arguments: [SendableJSON]) async throws -> SendableJSON {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<SendableJSON, any Error>) in
            let once = EngineOnceContinuation(continuation)
            queue.async { [self] in
                guard let context = self.context else {
                    once.resume(throwing: AppError.jsInitializationFailed("JSContext is not initialized"))
                    return
                }
                self.exceptionBox.clear()
                context.exception = nil

                let fnValue = context.evaluateScript("(\(functionSource))")
                if let errorMessage = self.consumeException(in: context) {
                    once.resume(throwing: AppError.fromJSError(errorMessage))
                    return
                }
                guard let fnValue, !fnValue.isNull, !fnValue.isUndefined else {
                    once.resume(throwing: AppError.jsException("The provided code does not evaluate to a function."))
                    return
                }

                let jsArgs = arguments.map { ArrayBufferBridge.toJSValue($0, in: context) }
                let result = fnValue.call(withArguments: jsArgs)
                if let errorMessage = self.consumeException(in: context) {
                    once.resume(throwing: AppError.fromJSError(errorMessage))
                    return
                }

                if let result, Self.isPromise(result, in: context) {
                    let onFulfilled: @convention(block) (JSValue) -> Void = { resolved in
                        once.resume(returning: ArrayBufferBridge.toSendableJSON(resolved))
                    }
                    let onRejected: @convention(block) (JSValue) -> Void = { rejected in
                        once.resume(throwing: AppError.fromJSError(Self.formatJSValueError(rejected)))
                    }
                    result.invokeMethod("then", withArguments: [onFulfilled, onRejected])
                } else {
                    once.resume(returning: ArrayBufferBridge.toSendableJSON(result))
                }
            }
        }
    }

    func invokeImageOnResponse(hookToken: String, data: Data) async throws -> Data {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, any Error>) in
            let once = EngineOnceContinuation(continuation)
            queue.async { [self] in
                guard let context = self.context,
                      let entry = self.imageHooks[hookToken],
                      let onResponse = entry.onResponse else {
                    once.resume(returning: data)
                    return
                }
                self.exceptionBox.clear()
                context.exception = nil

                let bufferArg = ArrayBufferBridge.makeArrayBuffer(from: data, in: context)
                let result = onResponse.call(withArguments: [bufferArg])
                if let err = self.consumeException(in: context) {
                    once.resume(throwing: AppError.fromJSError(err))
                    return
                }

                if let result, Self.isPromise(result, in: context) {
                    let onFulfilled: @convention(block) (JSValue) -> Void = { resolved in
                        if let outData = ArrayBufferBridge.extractData(from: resolved) {
                            once.resume(returning: outData)
                        } else {
                            once.resume(throwing: AppError.invalidResponse("onResponse hook did not return ArrayBuffer"))
                        }
                    }
                    let onRejected: @convention(block) (JSValue) -> Void = { rejected in
                        once.resume(throwing: AppError.fromJSError(Self.formatJSValueError(rejected)))
                    }
                    result.invokeMethod("then", withArguments: [onFulfilled, onRejected])
                } else if let outData = ArrayBufferBridge.extractData(from: result) {
                    once.resume(returning: outData)
                } else {
                    once.resume(throwing: AppError.invalidResponse("onResponse hook did not return ArrayBuffer"))
                }
            }
        }
    }

    func invokeImageOnLoadFailed(hookToken: String) async throws -> ImageLoadingConfig? {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<ImageLoadingConfig?, any Error>) in
            let once = EngineOnceContinuation(continuation)
            queue.async { [self] in
                guard let context = self.context,
                      let entry = self.imageHooks[hookToken],
                      let onLoadFailed = entry.onLoadFailed else {
                    once.resume(returning: nil)
                    return
                }
                self.exceptionBox.clear()
                context.exception = nil

                let result = onLoadFailed.call(withArguments: [])
                if let err = self.consumeException(in: context) {
                    once.resume(throwing: AppError.fromJSError(err))
                    return
                }

                let registrar = self.makeRegistrar()
                if let result, Self.isPromise(result, in: context) {
                    let onFulfilled: @convention(block) (JSValue) -> Void = { resolved in
                        let parsed = Self.parseImageLoadingConfig(from: resolved, registrar: registrar)
                        once.resume(returning: parsed)
                    }
                    let onRejected: @convention(block) (JSValue) -> Void = { rejected in
                        once.resume(throwing: AppError.fromJSError(Self.formatJSValueError(rejected)))
                    }
                    result.invokeMethod("then", withArguments: [onFulfilled, onRejected])
                } else {
                    let parsed = Self.parseImageLoadingConfig(from: result, registrar: registrar)
                    once.resume(returning: parsed)
                }
            }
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

    init(_ continuation: CheckedContinuation<T, any Error>) {
        self.continuation = continuation
    }

    func resume(returning value: T) {
        lock.lock()
        let current = continuation
        continuation = nil
        lock.unlock()
        current?.resume(returning: value)
    }

    func resume(throwing error: any Error) {
        lock.lock()
        let current = continuation
        continuation = nil
        lock.unlock()
        current?.resume(throwing: error)
    }
}
#endif
