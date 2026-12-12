import Foundation

/// A cancel handle that tolerates cancellation arriving before its Task is attached.
/// Kept separate from the Task because registration must happen before `Task {}` starts.
final class JSHTTPCancellable: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<Void, Never>?
    private var cancelRequested = false

    func attach(_ task: Task<Void, Never>) {
        lock.lock()
        self.task = task
        let shouldCancel = cancelRequested
        lock.unlock()
        if shouldCancel { task.cancel() }
    }

    func cancel() {
        lock.lock()
        let task = self.task
        cancelRequested = true
        lock.unlock()
        task?.cancel()
    }
}

/// In-flight JS HTTP Tasks, keyed by the transport instance that serves them.
///
/// Each HTTP request runs in an unstructured `Task {}` so it can outlive the JS
/// `evaluate` call that spawned it. Structured cancellation of that caller (for
/// example an `AggregatedSearchService.searchAll` child task) therefore never
/// reaches the transport Task on its own. This registry lets the search forward
/// its cancellation into the transport, so `JSHTTPTransport.sendRequest` observes
/// `Task.isCancelled` and abandons the in-flight request instead of burning
/// traffic until it finishes naturally.
final class JSHTTPTaskRegistry: @unchecked Sendable {
    static let shared = JSHTTPTaskRegistry()

    private struct Entry {
        let transportID: ObjectIdentifier
        let handle: JSHTTPCancellable
    }

    private let lock = NSLock()
    private var entries: [UInt64: Entry] = [:]

    /// Registration happens before the Task is created, so a cancel that arrives in
    /// between is remembered by the handle and applied as soon as the Task attaches.
    @discardableResult
    func register(id: UInt64, transportID: ObjectIdentifier?) -> JSHTTPCancellable {
        let handle = JSHTTPCancellable()
        guard let transportID else { return handle }
        lock.lock()
        entries[id] = Entry(transportID: transportID, handle: handle)
        lock.unlock()
        return handle
    }

    func remove(id: UInt64) {
        lock.lock()
        entries.removeValue(forKey: id)
        lock.unlock()
    }

    /// Cancelling a Task is safe from any thread; its `withTaskCancellationHandler`
    /// then forwards cancellation into `JSHTTPTransport.sendRequest`.
    func cancelAll(transportID: ObjectIdentifier) {
        lock.lock()
        let pending = entries.values.filter { $0.transportID == transportID }.map(\.handle)
        lock.unlock()
        for handle in pending { handle.cancel() }
    }
}

#if canImport(JavaScriptCore)
import JavaScriptCore

/// Queue-confined diagnostic snapshot used by lifecycle tests (`@testable import`).
struct BridgeDiagnosticSnapshot: Sendable {
    let pendingPromises: Int
    let jsCallbacks: Int
    let loadingMappings: Int
    /// Callbacks owned by a still-pending Promise (`promiseCallbacks`), so tests can
    /// assert that `reset()` leaves no Promise-owned callback in the registry.
    let promiseCallbacks: Int
    let activeHTTPOperations: Int
    let generation: UInt64
}

/// Bridges Venera `Resources/init.js` `sendMessage({...})` calls to native Swift implementations.
///
/// All methods execute synchronously on `JSEngine`'s serial runtime queue. Asynchronous operations
/// (`http`, `delay`, async `UI`, `compute`) return native JS `Promise` instances via
/// `JSValue(newPromiseIn:)` and settle back onto the runtime queue when complete.
final class SendMessageBridge: @unchecked Sendable {
    typealias AsyncTaskScheduler = @Sendable (_ work: @escaping @Sendable () async -> Void) -> Void

    private let dependencies: JSBridgeDependencies
    private let htmlStore = HTMLDocumentStore(maxDocuments: 8)
    private var nextPromiseID: UInt64 = 1
    private var pendingPromises: [UInt64: (resolve: JSValue, reject: JSValue)] = [:]
    private var nextCallbackID: UInt64 = 1
    private var jsCallbacks: [UInt64: JSValue] = [:]
    /// loadingID <-> callbackID mapping so programmatic/user cancel can release the
    /// JS `onCancel` callback instead of leaking it until `reset()`.
    private var loadingCallbackIDs: [Int: UInt64] = [:]
    private var callbackLoadingIDs: [UInt64: Int] = [:]
    /// Callbacks owned by a Promise; released on every settle path (success/error/cancel).
    private var promiseCallbacks: [UInt64: Set<UInt64>] = [:]
    /// Queue-confined HTTP Task handles, keyed by operation id, so cancellation can be
    /// forwarded into the underlying transport Task.
    private var httpTaskHandles: [UInt64: Task<Void, Never>] = [:]
    /// Reuses the WP-07A `JSOperationRegistry` primitive (bridge-local instance, since
    /// `JSEngine` owns its own and this class cannot be injected with it without an
    /// out-of-scope change). Every member is queue-confined, like `JSEngine.registry`.
    private let operationRegistry = JSOperationRegistry()
    private var generation: JSGeneration = 0
    private weak var runtimeContext: JSContext?
    private let queue: DispatchQueue
    private let initScriptProvider: @Sendable () -> String?

    init(
        dependencies: JSBridgeDependencies,
        queue: DispatchQueue,
        initScriptProvider: @escaping @Sendable () -> String?
    ) {
        self.dependencies = dependencies
        self.queue = queue
        self.initScriptProvider = initScriptProvider
    }

    private func dispatchToQueue(_ work: @escaping @Sendable () -> Void) {
        queue.async(execute: work)
    }

    func attach(to context: JSContext) {
        dispatchPrecondition(condition: .onQueue(queue))
        self.runtimeContext = context
    }

    func reset() {
        dispatchPrecondition(condition: .onQueue(queue))
        // Settle every pending Promise FIRST, while the runtime context is still
        // alive and `generation` is unchanged, so JS observers actually see a
        // `rejected` result with cancel semantics. `rejectPromise` removes the
        // entry and releases its callbacks, so each Promise settles exactly once.
        for promiseID in Array(pendingPromises.keys) {
            rejectPromise(id: promiseID, message: "cancelled")
        }
        // Only now invalidate the generation. From this point on any late settle
        // from a cancelled transport Task is dropped by settleCancelledHTTPOperation's
        // generation guard, which prevents a second settle of the Promise above.
        generation += 1
        // cancelAll cancels every in-flight HTTP Task (forwarding cancellation into
        // the transport) and finishes its JSOperation; it cannot re-reject the
        // Promise because the generation no longer matches.
        operationRegistry.cancelAll()
        httpTaskHandles.removeAll()
        // Release loading callbacks through the delegate so its own active-ID set
        // (and AppViewModel's derived count) cannot keep stale loadings alive.
        for loadingID in Array(loadingCallbackIDs.keys) {
            releaseLoadingCallback(for: loadingID)
            dependencies.uiDelegate.cancelLoading(id: loadingID)
        }
        htmlStore.clear()
        pendingPromises.removeAll()
        jsCallbacks.removeAll()
        loadingCallbackIDs.removeAll()
        callbackLoadingIDs.removeAll()
        promiseCallbacks.removeAll()
    }

    /// Test-only queue-confined snapshot (internal for `@testable import`).
    func diagnosticSnapshot() -> BridgeDiagnosticSnapshot {
        queue.sync {
            BridgeDiagnosticSnapshot(
                pendingPromises: pendingPromises.count,
                jsCallbacks: jsCallbacks.count,
                loadingMappings: loadingCallbackIDs.count,
                promiseCallbacks: promiseCallbacks.count,
                activeHTTPOperations: operationRegistry.count,
                generation: generation
            )
        }
    }

    func handle(message: JSValue, in context: JSContext) -> JSValue {
        guard message.isObject,
              let method = ArrayBufferBridge.stringValue(message.forProperty("method")) else {
            return JSValue(undefinedIn: context)
        }

        switch method {
        case "log":
            return handleLog(message: message, context: context)
        case "uuid":
            return JSValue(object: UUID().uuidString.lowercased(), in: context)
        case "random":
            return handleRandom(message: message, context: context)
        case "getLocale":
            return JSValue(object: dependencies.environment.localeProvider(), in: context)
        case "getPlatform":
            return JSValue(object: dependencies.environment.platform, in: context)
        case "load_data":
            return handleLoadData(message: message, context: context)
        case "save_data":
            return handleSaveData(message: message, context: context)
        case "delete_data":
            return handleDeleteData(message: message, context: context)
        case "load_setting":
            return handleLoadSetting(message: message, context: context)
        case "isLogged":
            return handleIsLogged(message: message, context: context)
        case "convert":
            return handleConvert(message: message, context: context)
        case "html":
            return handleHTML(message: message, context: context)
        case "cookie":
            return handleCookie(message: message, context: context)
        case "delay":
            return handleDelay(message: message, context: context)
        case "http":
            return handleHTTP(message: message, context: context)
        case "UI":
            return handleUI(message: message, context: context)
        case "setClipboard":
            return handleSetClipboard(message: message, context: context)
        case "getClipboard":
            return handleGetClipboard(context: context)
        case "compute":
            return handleCompute(message: message, context: context)
        default:
            return JSValue(undefinedIn: context)
        }
    }

    // MARK: - Promise Settlement & Callback Invocation (Queue-Confined)

    private func registerPromise(in context: JSContext) -> (id: UInt64, promise: JSValue)? {
        var capturedResolve: JSValue?
        var capturedReject: JSValue?
        let promise = JSValue(newPromiseIn: context) { resolve, reject in
            let resolveBox: JSValue? = resolve
            let rejectBox: JSValue? = reject
            capturedResolve = resolveBox
            capturedReject = rejectBox
        }
        guard let promise, let resolve = capturedResolve, let reject = capturedReject else {
            return nil
        }
        let id = nextPromiseID
        nextPromiseID += 1
        pendingPromises[id] = (resolve: resolve, reject: reject)
        return (id, promise)
    }

    private func resolvePromise(id: UInt64, buildArg: (JSContext) -> JSValue?) {
        releaseCallbacks(forPromise: id)
        guard let pair = pendingPromises.removeValue(forKey: id),
              let context = runtimeContext else {
            return
        }
        if let arg = buildArg(context) {
            pair.resolve.call(withArguments: [arg])
        } else {
            pair.resolve.call(withArguments: [])
        }
    }

    private func rejectPromise(id: UInt64, message: String) {
        releaseCallbacks(forPromise: id)
        guard let pair = pendingPromises.removeValue(forKey: id),
              let context = runtimeContext else {
            return
        }
        let err = JSValue(newErrorFromMessage: message, in: context) ?? JSValue(object: message, in: context)!
        pair.reject.call(withArguments: [err])
    }

    private func registerCallback(_ value: JSValue?) -> UInt64? {
        guard let value, !value.isNull, !value.isUndefined, value.isObject else {
            return nil
        }
        let id = nextCallbackID
        nextCallbackID += 1
        jsCallbacks[id] = value
        return id
    }

    private func invokeCallback(id: UInt64, arguments: [SendableJSON], releaseAfter: Bool) {
        guard let fn = jsCallbacks[id], let context = runtimeContext else { return }
        if releaseAfter {
            jsCallbacks.removeValue(forKey: id)
        }
        let jsArgs = arguments.map { ArrayBufferBridge.toJSValue($0, in: context) }
        fn.call(withArguments: jsArgs)
    }

    private func invokeCallbackAsync(id: UInt64, arguments: [SendableJSON], releaseAfter: Bool) async -> SendableJSON {
        await withCheckedContinuation { continuation in
            let safeContinuation = BridgeOnceContinuation<SendableJSON>(continuation)
            dispatchToQueue { [weak self] in
                guard let self, let fn = self.jsCallbacks[id], let context = self.runtimeContext else {
                    safeContinuation.resume(returning: .null)
                    return
                }
                if releaseAfter {
                    self.jsCallbacks.removeValue(forKey: id)
                }
                let jsArgs = arguments.map { ArrayBufferBridge.toJSValue($0, in: context) }
                let result = fn.call(withArguments: jsArgs)
                if Self.isThenable(result, in: context) {
                    let onResolve: @convention(block) (JSValue) -> Void = { resolved in
                        safeContinuation.resume(returning: ArrayBufferBridge.toSendableJSON(resolved))
                    }
                    let onReject: @convention(block) (JSValue) -> Void = { _ in
                        safeContinuation.resume(returning: .null)
                    }
                    result?.invokeMethod("then", withArguments: [onResolve, onReject])
                } else {
                    safeContinuation.resume(returning: ArrayBufferBridge.toSendableJSON(result))
                }
            }
        }
    }

    private static func isThenable(_ value: JSValue?, in context: JSContext) -> Bool {
        guard let value, !value.isNull, !value.isUndefined, value.isObject else {
            return false
        }
        guard let checker = context.evaluateScript("(v) => !!v && typeof v.then === 'function'") else {
            return false
        }
        return checker.call(withArguments: [value])?.toBool() ?? false
    }

    // MARK: - Cancellable HTTP operation lifecycle (queue-confined)

    /// Enrolls an HTTP request in the shared operation primitive. The operation is
    /// created and fully enrolled on this serial queue, so registration cannot lose
    /// a cancellation race; cancellation is always forwarded through the registered
    /// closure or the HTTP Task's `onCancel`.
    private func beginHTTPOperation(promiseID: UInt64) -> (id: UInt64, generation: JSGeneration, operation: JSOperation) {
        let operation = JSOperation()
        let gen = generation
        let opID = operationRegistry.allocateID()

        // Invoked from an arbitrary thread by `onCancel`. Hop onto the serial queue
        // before touching bridge state / JS, mirroring `JSEngine.beginOperation`.
        let queueCancel: @Sendable () -> Void = { [weak self] in
            guard let self else { return }
            self.dispatchToQueue { [weak self] in
                self?.settleCancelledHTTPOperation(
                    opID: opID,
                    promiseID: promiseID,
                    operation: operation,
                    generation: gen
                )
            }
        }

        // `operation` is created and enrolled entirely on this serial queue; no
        // external holder can call `requestCancellation()` before this install, so
        // the "cancellation arrived before registration" branch (`true` return)
        // is unreachable here. Install the action anyway so the HTTP Task's
        // `onCancel` reaches the same terminal path. The registration below owns
        // the `reset().cancelAll()` path.
        operation.installCancelAction(queueCancel)

        // Queue-confined cancel used by `reset().cancelAll()`.
        operationRegistry.register(id: opID, generation: gen) { [weak self] in
            self?.settleCancelledHTTPOperation(
                opID: opID,
                promiseID: promiseID,
                operation: operation,
                generation: gen
            )
        }
        return (opID, gen, operation)
    }

    /// Single terminal path for cancellation: cancel the underlying Task (so the
    /// transport sees `Task.isCancelled`), drop its handle, finish the operation and
    /// settle the promise. Idempotent via registry removal + `JSOperation` terminal flag.
    private func settleCancelledHTTPOperation(
        opID: UInt64,
        promiseID: UInt64,
        operation: JSOperation,
        generation: JSGeneration
    ) {
        dispatchPrecondition(condition: .onQueue(queue))
        httpTaskHandles.removeValue(forKey: opID)?.cancel()
        operationRegistry.remove(id: opID)
        operation.markFinished()
        // A stale (reset) generation must never touch the JS context.
        guard self.generation == generation else { return }
        rejectPromise(id: promiseID, message: "cancelled")
    }

    private func finishHTTPOperation(opID: UInt64, operation: JSOperation) {
        dispatchPrecondition(condition: .onQueue(queue))
        operationRegistry.remove(id: opID)
        operation.markFinished()
    }

    private func isHTTPOperationActive(opID: UInt64, generation: JSGeneration) -> Bool {
        dispatchPrecondition(condition: .onQueue(queue))
        return operationRegistry.isCurrent(id: opID, generation: generation) && self.generation == generation
    }

    // MARK: - Loading callback release (queue-confined)

    /// Drops the loadingID <-> callbackID association and removes the JS callback
    /// without invoking it. Safe to call repeatedly.
    private func releaseLoadingCallback(for loadingID: Int) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard let callbackID = loadingCallbackIDs.removeValue(forKey: loadingID) else { return }
        callbackLoadingIDs.removeValue(forKey: callbackID)
        jsCallbacks.removeValue(forKey: callbackID)
    }

    /// Associates a callback with a Promise so a failed/cancelled settle can release it.
    private func attachCallback(_ callbackID: UInt64, toPromise promiseID: UInt64) {
        dispatchPrecondition(condition: .onQueue(queue))
        promiseCallbacks[promiseID, default: []].insert(callbackID)
    }

    /// Releases every callback owned by `promiseID` (success/error/cancel paths).
    private func releaseCallbacks(forPromise promiseID: UInt64) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard let ids = promiseCallbacks.removeValue(forKey: promiseID) else { return }
        for callbackID in ids {
            jsCallbacks.removeValue(forKey: callbackID)
            if let loadingID = callbackLoadingIDs.removeValue(forKey: callbackID) {
                loadingCallbackIDs.removeValue(forKey: loadingID)
            }
        }
    }

    // MARK: - Sync Basic Handlers

    private func handleLog(message: JSValue, context: JSContext) -> JSValue {
        let levelStr = ArrayBufferBridge.stringValue(message.forProperty("level")) ?? "info"
        let level = JSLogLevel(rawValue: levelStr) ?? .warning
        let title = ArrayBufferBridge.stringValue(message.forProperty("title")) ?? "JS Console"
        let contentVal = message.forProperty("content")
        let content: String
        if let contentVal, !contentVal.isUndefined, !contentVal.isNull {
            if contentVal.isObject && !contentVal.isString {
                let json = ArrayBufferBridge.toSendableJSON(contentVal)
                if let encoded = try? JSONEncoder().encode(json),
                   let str = String(data: encoded, encoding: .utf8) {
                    content = str
                } else {
                    content = contentVal.toString()
                }
            } else {
                content = contentVal.toString()
            }
        } else {
            content = contentVal?.toString() ?? "null"
        }
        dependencies.logDelegate.log(level: level, title: title, content: content)
        return JSValue(undefinedIn: context)
    }

    private func handleRandom(message: JSValue, context: JSContext) -> JSValue {
        let minVal = message.forProperty("min")
        let maxVal = message.forProperty("max")
        let minNum = minVal.flatMap { $0.isNumber ? $0.toDouble() : nil } ?? 0.0
        let maxNum = maxVal.flatMap { $0.isNumber ? $0.toDouble() : nil } ?? 1.0
        let type = ArrayBufferBridge.stringValue(message.forProperty("type")) ?? "int"
        let fraction = Double.random(in: 0..<1)
        if type == "double" {
            let sample = JSNumericConversion.randomDoubleSample(min: minNum, max: maxNum, fraction: fraction)
            return JSValue(double: sample, in: context)
        }
        let intResult = JSNumericConversion.randomIntSample(min: minNum, max: maxNum, fraction: fraction)
        if let exact = Int32(exactly: intResult) {
            return JSValue(int32: exact, in: context)
        }
        return JSValue(double: Double(intResult), in: context)
    }

    // MARK: - Data & Settings Persistence

    private func handleLoadData(message: JSValue, context: JSContext) -> JSValue {
        guard let sourceKey = ArrayBufferBridge.stringValue(message.forProperty("key")),
              let dataKey = ArrayBufferBridge.stringValue(message.forProperty("data_key")) else {
            return JSValue(nullIn: context)
        }
        guard let value = dependencies.persistence.loadData(sourceKey: sourceKey, dataKey: dataKey) else {
            return JSValue(nullIn: context)
        }
        return ArrayBufferBridge.toJSValue(value, in: context)
    }

    private func handleSaveData(message: JSValue, context: JSContext) -> JSValue {
        guard let sourceKey = ArrayBufferBridge.stringValue(message.forProperty("key")),
              let dataKey = ArrayBufferBridge.stringValue(message.forProperty("data_key")) else {
            return JSValue(undefinedIn: context)
        }
        if dataKey == "setting" {
            setException("setting is not allowed to be saved", in: context)
            return JSValue(undefinedIn: context)
        }
        let payload = ArrayBufferBridge.toSendableJSON(message.forProperty("data"))
        do {
            try dependencies.persistence.saveData(sourceKey: sourceKey, dataKey: dataKey, value: payload)
        } catch {
            setException(error.localizedDescription, in: context)
        }
        return JSValue(undefinedIn: context)
    }

    private func handleDeleteData(message: JSValue, context: JSContext) -> JSValue {
        guard let sourceKey = ArrayBufferBridge.stringValue(message.forProperty("key")),
              let dataKey = ArrayBufferBridge.stringValue(message.forProperty("data_key")) else {
            return JSValue(undefinedIn: context)
        }
        do {
            try dependencies.persistence.deleteData(sourceKey: sourceKey, dataKey: dataKey)
        } catch {
            setException(error.localizedDescription, in: context)
        }
        return JSValue(undefinedIn: context)
    }

    private func handleLoadSetting(message: JSValue, context: JSContext) -> JSValue {
        guard let sourceKey = ArrayBufferBridge.stringValue(message.forProperty("key")),
              let settingKey = ArrayBufferBridge.stringValue(message.forProperty("setting_key")) else {
            return JSValue(undefinedIn: context)
        }
        if let persisted = dependencies.persistence.loadSetting(sourceKey: sourceKey, settingKey: settingKey),
           persisted != .null {
            return ArrayBufferBridge.toJSValue(persisted, in: context)
        }

        if let sourcesObj = context.evaluateScript("ComicSource.sources"),
           let sourceObj = sourcesObj.forProperty(sourceKey),
           !sourceObj.isNull, !sourceObj.isUndefined,
           let settingsObj = sourceObj.forProperty("settings"),
           !settingsObj.isNull, !settingsObj.isUndefined,
           let itemObj = settingsObj.forProperty(settingKey),
           !itemObj.isNull, !itemObj.isUndefined {
            if itemObj.isString || itemObj.isNumber || itemObj.isBoolean {
                return itemObj
            }
            if itemObj.hasProperty("default"),
               let defaultVal = itemObj.forProperty("default"),
               !defaultVal.isUndefined {
                return defaultVal
            }
            return JSValue(undefinedIn: context)
        }

        return JSValue(undefinedIn: context)
    }

    private func handleIsLogged(message: JSValue, context: JSContext) -> JSValue {
        guard let sourceKey = ArrayBufferBridge.stringValue(message.forProperty("key")) else {
            return JSValue(bool: false, in: context)
        }
        return JSValue(bool: dependencies.persistence.isLoggedIn(sourceKey: sourceKey), in: context)
    }

    // MARK: - Convert / Crypto

    private func handleConvert(message: JSValue, context: JSContext) -> JSValue {
        guard let type = ArrayBufferBridge.stringValue(message.forProperty("type")) else {
            return JSValue(nullIn: context)
        }
        let isEncode = message.forProperty("isEncode")?.toBool() ?? true
        let value = message.forProperty("value")

        do {
            switch type {
            case "utf8":
                if isEncode {
                    let str = ArrayBufferBridge.stringValue(value) ?? ""
                    return ArrayBufferBridge.makeArrayBuffer(from: CryptoBridge.encodeUTF8(str), in: context)
                } else {
                    guard let data = ArrayBufferBridge.extractData(from: value) else {
                        return JSValue(nullIn: context)
                    }
                    return JSValue(object: CryptoBridge.decodeUTF8(data), in: context)
                }

            case "gbk":
                if isEncode {
                    let str = ArrayBufferBridge.stringValue(value) ?? ""
                    let data = try CryptoBridge.encodeGBK(str)
                    return ArrayBufferBridge.makeArrayBuffer(from: data, in: context)
                } else {
                    guard let data = ArrayBufferBridge.extractData(from: value) else {
                        return JSValue(nullIn: context)
                    }
                    return JSValue(object: try CryptoBridge.decodeGBK(data), in: context)
                }

            case "base64":
                if isEncode {
                    guard let data = ArrayBufferBridge.extractData(from: value) else {
                        return JSValue(nullIn: context)
                    }
                    return JSValue(object: CryptoBridge.encodeBase64(data), in: context)
                } else {
                    let str = ArrayBufferBridge.stringValue(value) ?? ""
                    let data = try CryptoBridge.decodeBase64(str)
                    return ArrayBufferBridge.makeArrayBuffer(from: data, in: context)
                }

            case "md5", "sha1", "sha256", "sha512":
                guard let alg = CryptoHashAlgorithm(rawValue: type),
                      let data = ArrayBufferBridge.extractData(from: value) else {
                    return JSValue(nullIn: context)
                }
                let digest = try CryptoBridge.digest(data, algorithm: alg)
                return ArrayBufferBridge.makeArrayBuffer(from: digest, in: context)

            case "hmac":
                guard let hashStr = ArrayBufferBridge.stringValue(message.forProperty("hash")),
                      let alg = CryptoHashAlgorithm(rawValue: hashStr),
                      let keyData = ArrayBufferBridge.extractData(from: message.forProperty("key")),
                      let data = ArrayBufferBridge.extractData(from: value) else {
                    return JSValue(nullIn: context)
                }
                if message.forProperty("isString")?.toBool() == true {
                    let hex = try CryptoBridge.hmacHexString(key: keyData, data: data, algorithm: alg)
                    return JSValue(object: hex, in: context)
                }
                let mac = try CryptoBridge.hmac(key: keyData, data: data, algorithm: alg)
                return ArrayBufferBridge.makeArrayBuffer(from: mac, in: context)

            case "aes-ecb", "aes-cbc", "aes-cfb", "aes-ofb":
                guard let mode = AESCipherMode(rawValue: type),
                      let data = ArrayBufferBridge.extractData(from: value),
                      let keyData = ArrayBufferBridge.extractData(from: message.forProperty("key")) else {
                    return JSValue(nullIn: context)
                }
                let ivData = ArrayBufferBridge.extractData(from: message.forProperty("iv"))
                let blockSizeVal = message.forProperty("blockSize")
                let blockSize = (blockSizeVal?.isNumber == true) ? Int(blockSizeVal!.toInt32()) : nil
                let result = try CryptoBridge.aesCrypt(
                    data: data,
                    key: keyData,
                    iv: ivData,
                    mode: mode,
                    blockSize: blockSize,
                    encrypt: isEncode
                )
                return ArrayBufferBridge.makeArrayBuffer(from: result, in: context)

            case "rsa":
                guard !isEncode,
                      let data = ArrayBufferBridge.extractData(from: value),
                      let keyStr = ArrayBufferBridge.stringValue(message.forProperty("key")) else {
                    return JSValue(nullIn: context)
                }
                let decrypted = try CryptoBridge.decryptRSA(cipherData: data, privateKeyString: keyStr)
                return ArrayBufferBridge.makeArrayBuffer(from: decrypted, in: context)

            default:
                return value ?? JSValue(nullIn: context)
            }
        } catch {
            dependencies.logDelegate.log(
                level: .error,
                title: "JS Engine",
                content: "Failed to convert \(type): \(error.localizedDescription)"
            )
            return JSValue(nullIn: context)
        }
    }

    // MARK: - HTML DOM Bridge

    private func handleHTML(message: JSValue, context: JSContext) -> JSValue {
        guard let fn = ArrayBufferBridge.stringValue(message.forProperty("function")) else {
            return JSValue(nullIn: context)
        }

        switch fn {
        case "parse":
            let key = Int(message.forProperty("key")?.toInt32() ?? 0)
            let html = ArrayBufferBridge.stringValue(message.forProperty("data")) ?? ""
            htmlStore.parse(key: key, html: html)
            return JSValue(undefinedIn: context)

        case "dispose":
            let key = Int(message.forProperty("key")?.toInt32() ?? 0)
            htmlStore.dispose(key: key)
            return JSValue(undefinedIn: context)

        case "querySelector":
            let key = Int(message.forProperty("key")?.toInt32() ?? 0)
            let query = ArrayBufferBridge.stringValue(message.forProperty("query")) ?? ""
            guard let elKey = htmlStore.document(for: key)?.querySelector(query) else {
                return JSValue(nullIn: context)
            }
            return JSValue(int32: Int32(elKey), in: context)

        case "querySelectorAll":
            let key = Int(message.forProperty("key")?.toInt32() ?? 0)
            let query = ArrayBufferBridge.stringValue(message.forProperty("query")) ?? ""
            let keys = htmlStore.document(for: key)?.querySelectorAll(query) ?? []
            return JSValue(object: keys, in: context)

        case "getElementById":
            let key = Int(message.forProperty("key")?.toInt32() ?? 0)
            let id = ArrayBufferBridge.stringValue(message.forProperty("id")) ?? ""
            guard let elKey = htmlStore.document(for: key)?.getElementById(id) else {
                return JSValue(nullIn: context)
            }
            return JSValue(int32: Int32(elKey), in: context)

        case "getText":
            let docKey = Int(message.forProperty("doc")?.toInt32() ?? 0)
            let elKey = Int(message.forProperty("key")?.toInt32() ?? 0)
            let text = htmlStore.document(for: docKey)?.elementGetText(elKey) ?? ""
            return JSValue(object: text, in: context)

        case "getAttributes":
            let docKey = Int(message.forProperty("doc")?.toInt32() ?? 0)
            let elKey = Int(message.forProperty("key")?.toInt32() ?? 0)
            let attrs = htmlStore.document(for: docKey)?.elementGetAttributes(elKey) ?? [:]
            return JSValue(object: attrs, in: context)

        case "dom_querySelector":
            let docKey = Int(message.forProperty("doc")?.toInt32() ?? 0)
            let elKey = Int(message.forProperty("key")?.toInt32() ?? 0)
            let query = ArrayBufferBridge.stringValue(message.forProperty("query")) ?? ""
            guard let matched = htmlStore.document(for: docKey)?.elementQuerySelector(elKey, query: query) else {
                return JSValue(nullIn: context)
            }
            return JSValue(int32: Int32(matched), in: context)

        case "dom_querySelectorAll":
            let docKey = Int(message.forProperty("doc")?.toInt32() ?? 0)
            let elKey = Int(message.forProperty("key")?.toInt32() ?? 0)
            let query = ArrayBufferBridge.stringValue(message.forProperty("query")) ?? ""
            let keys = htmlStore.document(for: docKey)?.elementQuerySelectorAll(elKey, query: query) ?? []
            return JSValue(object: keys, in: context)

        case "getChildren":
            let docKey = Int(message.forProperty("doc")?.toInt32() ?? 0)
            let elKey = Int(message.forProperty("key")?.toInt32() ?? 0)
            let keys = htmlStore.document(for: docKey)?.elementGetChildren(elKey) ?? []
            return JSValue(object: keys, in: context)

        case "getNodes":
            let docKey = Int(message.forProperty("doc")?.toInt32() ?? 0)
            let elKey = Int(message.forProperty("key")?.toInt32() ?? 0)
            let keys = htmlStore.document(for: docKey)?.elementGetNodes(elKey) ?? []
            return JSValue(object: keys, in: context)

        case "getInnerHTML":
            let docKey = Int(message.forProperty("doc")?.toInt32() ?? 0)
            let elKey = Int(message.forProperty("key")?.toInt32() ?? 0)
            let inner = htmlStore.document(for: docKey)?.elementGetInnerHTML(elKey) ?? ""
            return JSValue(object: inner, in: context)

        case "getParent":
            let docKey = Int(message.forProperty("doc")?.toInt32() ?? 0)
            let elKey = Int(message.forProperty("key")?.toInt32() ?? 0)
            guard let parentKey = htmlStore.document(for: docKey)?.elementGetParent(elKey) else {
                return JSValue(nullIn: context)
            }
            return JSValue(int32: Int32(parentKey), in: context)

        case "getClassNames":
            let docKey = Int(message.forProperty("doc")?.toInt32() ?? 0)
            let elKey = Int(message.forProperty("key")?.toInt32() ?? 0)
            let names = htmlStore.document(for: docKey)?.elementGetClassNames(elKey) ?? []
            return JSValue(object: names, in: context)

        case "getId":
            let docKey = Int(message.forProperty("doc")?.toInt32() ?? 0)
            let elKey = Int(message.forProperty("key")?.toInt32() ?? 0)
            guard let id = htmlStore.document(for: docKey)?.elementGetId(elKey) else {
                return JSValue(nullIn: context)
            }
            return JSValue(object: id, in: context)

        case "getLocalName":
            let docKey = Int(message.forProperty("doc")?.toInt32() ?? 0)
            let elKey = Int(message.forProperty("key")?.toInt32() ?? 0)
            let name = htmlStore.document(for: docKey)?.elementGetLocalName(elKey) ?? ""
            return JSValue(object: name, in: context)

        case "getPreviousSibling":
            let docKey = Int(message.forProperty("doc")?.toInt32() ?? 0)
            let elKey = Int(message.forProperty("key")?.toInt32() ?? 0)
            guard let sibling = htmlStore.document(for: docKey)?.elementGetPreviousSibling(elKey) else {
                return JSValue(nullIn: context)
            }
            return JSValue(int32: Int32(sibling), in: context)

        case "getNextSibling":
            let docKey = Int(message.forProperty("doc")?.toInt32() ?? 0)
            let elKey = Int(message.forProperty("key")?.toInt32() ?? 0)
            guard let sibling = htmlStore.document(for: docKey)?.elementGetNextSibling(elKey) else {
                return JSValue(nullIn: context)
            }
            return JSValue(int32: Int32(sibling), in: context)

        case "node_text":
            let docKey = Int(message.forProperty("doc")?.toInt32() ?? 0)
            let nodeKey = Int(message.forProperty("key")?.toInt32() ?? 0)
            let text = htmlStore.document(for: docKey)?.nodeGetText(nodeKey) ?? ""
            return JSValue(object: text, in: context)

        case "node_type":
            let docKey = Int(message.forProperty("doc")?.toInt32() ?? 0)
            let nodeKey = Int(message.forProperty("key")?.toInt32() ?? 0)
            let kind = htmlStore.document(for: docKey)?.nodeType(nodeKey) ?? HTMLNodeKind.unknown.rawValue
            return JSValue(object: kind, in: context)

        case "node_toElement", "node_to_element":
            let docKey = Int(message.forProperty("doc")?.toInt32() ?? 0)
            let nodeKey = Int(message.forProperty("key")?.toInt32() ?? 0)
            guard let elKey = htmlStore.document(for: docKey)?.nodeToElement(nodeKey) else {
                return JSValue(nullIn: context)
            }
            return JSValue(int32: Int32(elKey), in: context)

        default:
            return JSValue(nullIn: context)
        }
    }

    // MARK: - Cookie Bridge

    private func handleCookie(message: JSValue, context: JSContext) -> JSValue {
        guard let fn = ArrayBufferBridge.stringValue(message.forProperty("function")),
              let urlStr = ArrayBufferBridge.stringValue(message.forProperty("url")),
              let url = URL(string: urlStr) else {
            return JSValue(nullIn: context)
        }

        switch fn {
        case "set":
            let rawCookies = message.forProperty("cookies")
            let elements = rawCookies.map { ArrayBufferBridge.arrayElements(of: $0) } ?? []
            let fallbackDomain = url.host ?? ""
            let cookies: [StoredCookie] = elements.compactMap { item in
                guard item.isObject,
                      let name = ArrayBufferBridge.stringValue(item.forProperty("name")),
                      let value = ArrayBufferBridge.stringValue(item.forProperty("value")) else {
                    return nil
                }
                let rawDomain = ArrayBufferBridge.stringValue(item.forProperty("domain"))
                let domain = (rawDomain?.isEmpty == false) ? rawDomain! : fallbackDomain
                let rawPath = ArrayBufferBridge.stringValue(item.forProperty("path"))
                let path = (rawPath?.isEmpty == false) ? rawPath! : "/"
                let secure = item.forProperty("secure")?.toBool() ?? false
                let httpOnly = item.forProperty("httpOnly")?.toBool() ?? false
                return StoredCookie(
                    name: name,
                    value: value,
                    domain: domain,
                    path: path,
                    isSecure: secure,
                    isHTTPOnly: httpOnly
                )
            }
            dependencies.cookieTransport.setCookies(cookies, for: url)
            return JSValue(nullIn: context)

        case "get":
            let cookies = dependencies.cookieTransport.getCookies(for: url)
            let jsArray = JSValue(newArrayIn: context)
            for (index, cookie) in cookies.enumerated() {
                let obj = JSValue(newObjectIn: context)
                obj?.setObject(cookie.name, forKeyedSubscript: "name" as NSString)
                obj?.setObject(cookie.value, forKeyedSubscript: "value" as NSString)
                obj?.setObject(cookie.domain, forKeyedSubscript: "domain" as NSString)
                obj?.setObject(cookie.path, forKeyedSubscript: "path" as NSString)
                if let expires = cookie.expires {
                    obj?.setObject(expires, forKeyedSubscript: "expires" as NSString)
                } else {
                    obj?.setObject(JSValue(nullIn: context), forKeyedSubscript: "expires" as NSString)
                }
                if let maxAge = cookie.maxAge {
                    obj?.setObject(JSValue(int32: Int32(clamping: maxAge), in: context), forKeyedSubscript: "max-age" as NSString)
                } else {
                    obj?.setObject(JSValue(nullIn: context), forKeyedSubscript: "max-age" as NSString)
                }
                obj?.setObject(JSValue(bool: cookie.isSecure, in: context), forKeyedSubscript: "secure" as NSString)
                obj?.setObject(JSValue(bool: cookie.isHTTPOnly, in: context), forKeyedSubscript: "httpOnly" as NSString)
                obj?.setObject(JSValue(bool: cookie.isSession, in: context), forKeyedSubscript: "session" as NSString)
                jsArray?.setValue(obj, at: index)
            }
            return jsArray ?? JSValue(undefinedIn: context)

        case "delete":
            dependencies.cookieTransport.deleteCookies(for: url)
            return JSValue(nullIn: context)

        default:
            return JSValue(nullIn: context)
        }
    }

    // MARK: - Async Delay & HTTP

    private func handleDelay(message: JSValue, context: JSContext) -> JSValue {
        guard let pending = registerPromise(in: context) else {
            return JSValue(undefinedIn: context)
        }
        // A plugin can pass 1e20, NaN or a negative number. Normalize first so
        // the nanosecond product can never trap and a zero delay cannot spin.
        let nanoseconds = JSNumericConversion.delayNanoseconds(
            fromMilliseconds: message.forProperty("time")?.toDouble() ?? 0
        )
        let promiseID = pending.id

        Task { [weak self] in
            // `Task.sleep` only throws on cancellation; resolving below keeps JS
            // callers from hanging during teardown (pre-existing error policy).
            try? await Task.sleep(nanoseconds: nanoseconds)
            self?.dispatchToQueue { [weak self] in
                self?.resolvePromise(id: promiseID) { _ in nil }
            }
        }
        return pending.promise
    }

    private func handleHTTP(message: JSValue, context: JSContext) -> JSValue {
        guard let pending = registerPromise(in: context) else {
            return JSValue(undefinedIn: context)
        }

        let httpMethod = (ArrayBufferBridge.stringValue(message.forProperty("http_method")) ?? "GET").uppercased()
        let url = ArrayBufferBridge.stringValue(message.forProperty("url")) ?? ""
        let expectsBytes = message.forProperty("bytes")?.toBool() ?? false

        var headers: [String: String] = [:]
        if let headersVal = message.forProperty("headers"), headersVal.isObject {
            for (k, v) in ArrayBufferBridge.orderedEntries(of: headersVal) {
                if let str = ArrayBufferBridge.stringValue(v) {
                    headers[k] = str
                }
            }
        }

        var extra: [String: SendableJSON] = [:]
        if let extraVal = message.forProperty("extra"),
           case .object(let map) = ArrayBufferBridge.toSendableJSON(extraVal) {
            extra = map
        }

        // Venera init.js `Network.get(url, headers, extra)` passes `extra` into the `data` parameter.
        // Omit HTTP body on GET/HEAD so URLSession never rejects body-on-GET requests.
        let body: JSHTTPBody
        let dataVal = message.forProperty("data")
        if httpMethod == "GET" || httpMethod == "HEAD" {
            body = .none
            if extra.isEmpty, let dataVal, !dataVal.isNull, !dataVal.isUndefined,
               case .object(let inferredExtra) = ArrayBufferBridge.toSendableJSON(dataVal) {
                extra = inferredExtra
            }
        } else if let dataVal, !dataVal.isNull, !dataVal.isUndefined {
            if ArrayBufferBridge.isBinaryValue(dataVal),
               let bytes = ArrayBufferBridge.extractData(from: dataVal) {
                body = .data(bytes)
            } else if dataVal.isString {
                body = .text(dataVal.toString())
            } else {
                body = .json(ArrayBufferBridge.toSendableJSON(dataVal))
            }
        } else {
            body = .none
        }

        let request = JSHTTPRequest(
            method: httpMethod,
            url: url,
            headers: headers,
            body: body,
            expectsBytes: expectsBytes,
            extra: extra
        )
        let promiseID = pending.id
        let transport = dependencies.httpTransport
        let started = beginHTTPOperation(promiseID: promiseID)
        let opID = started.id
        let gen = started.generation
        let operation = started.operation

        let registry = JSHTTPTaskRegistry.shared
        let transportID = ObjectIdentifier(transport as AnyObject)
        let cancelHandle = registry.register(id: opID, transportID: transportID)
        let task = Task { [weak self] in
            defer { registry.remove(id: opID) }
            guard let self else { return }
            await withTaskCancellationHandler {
                let response: JSHTTPResponse
                do {
                    response = try await transport.sendRequest(request)
                } catch is CancellationError {
                    // The cancel path already settled the promise; nothing to do.
                    return
                } catch {
                    response = JSHTTPResponse(error: error.localizedDescription)
                }

                self.dispatchToQueue { [weak self] in
                    guard let self else { return }
                    guard self.isHTTPOperationActive(opID: opID, generation: gen) else {
                        // Cancelled / reset while in flight: clean up without touching JS.
                        self.finishHTTPOperation(opID: opID, operation: operation)
                        return
                    }
                    self.finishHTTPOperation(opID: opID, operation: operation)
                    self.resolvePromise(id: promiseID) { ctx in
                        let result = JSValue(newObjectIn: ctx)
                        if let status = response.statusCode {
                            result?.setObject(status, forKeyedSubscript: "status" as NSString)
                        } else {
                            result?.setObject(JSValue(nullIn: ctx), forKeyedSubscript: "status" as NSString)
                        }

                        let headersObj = JSValue(newObjectIn: ctx)
                        for (k, v) in response.headers {
                            headersObj?.setObject(v, forKeyedSubscript: k.lowercased() as NSString)
                        }
                        result?.setObject(headersObj, forKeyedSubscript: "headers" as NSString)

                        if expectsBytes {
                            let data = response.bodyData ?? response.bodyText.map { Data($0.utf8) } ?? Data()
                            result?.setObject(
                                ArrayBufferBridge.makeArrayBuffer(from: data, in: ctx),
                                forKeyedSubscript: "body" as NSString
                            )
                        } else {
                            let text = response.bodyText ?? response.bodyData.map { CryptoBridge.decodeUTF8($0) }
                            if let text {
                                result?.setObject(text, forKeyedSubscript: "body" as NSString)
                            } else {
                                result?.setObject(JSValue(nullIn: ctx), forKeyedSubscript: "body" as NSString)
                            }
                        }

                        if let error = response.error {
                            result?.setObject(error, forKeyedSubscript: "error" as NSString)
                        } else {
                            result?.setObject(JSValue(nullIn: ctx), forKeyedSubscript: "error" as NSString)
                        }
                        return result
                    }
                }
            } onCancel: {
                operation.requestCancellation()
            }
        }
        cancelHandle.attach(task)
        httpTaskHandles[opID] = task
        return pending.promise
    }

    // MARK: - UI & Clipboard & Compute

    private func handleUI(message: JSValue, context: JSContext) -> JSValue {
        guard let fn = ArrayBufferBridge.stringValue(message.forProperty("function")) else {
            return JSValue(undefinedIn: context)
        }

        switch fn {
        case "showMessage":
            let text = ArrayBufferBridge.stringValue(message.forProperty("message")) ?? ""
            if !text.isEmpty {
                dependencies.uiDelegate.showMessage(text)
            }
            return JSValue(undefinedIn: context)

        case "launchUrl":
            let url = ArrayBufferBridge.stringValue(message.forProperty("url")) ?? ""
            if !url.isEmpty {
                dependencies.uiDelegate.launchURL(url)
            }
            return JSValue(undefinedIn: context)

        case "showLoading":
            let callbackID = registerCallback(message.forProperty("onCancel"))
            let onCancel: (@Sendable () -> Void)?
            if let callbackID {
                onCancel = { [weak self] in
                    self?.dispatchToQueue { [weak self] in
                        guard let self else { return }
                        // Drop the mapping first so a repeated user tap cannot re-fire.
                        guard let loadingID = self.callbackLoadingIDs.removeValue(forKey: callbackID) else {
                            return
                        }
                        self.loadingCallbackIDs.removeValue(forKey: loadingID)
                        self.invokeCallback(id: callbackID, arguments: [], releaseAfter: true)
                    }
                }
            } else {
                onCancel = nil
            }
            let loadingID = dependencies.uiDelegate.showLoading(onCancel: onCancel)
            if let callbackID {
                loadingCallbackIDs[loadingID] = callbackID
                callbackLoadingIDs[callbackID] = loadingID
            }
            return JSValue(int32: Int32(clamping: loadingID), in: context)

        case "cancelLoading":
            if let idVal = message.forProperty("id"), idVal.isNumber,
               let loadingID = JSNumericConversion.intTruncating(from: idVal.toDouble()) {
                // Release the JS callback before notifying the delegate so a
                // delegate-invoked onCancel cannot re-enter a released JS callback.
                releaseLoadingCallback(for: loadingID)
                dependencies.uiDelegate.cancelLoading(id: loadingID)
            }
            return JSValue(undefinedIn: context)

        case "showDialog":
            guard let pending = registerPromise(in: context) else {
                return JSValue(undefinedIn: context)
            }
            let title = ArrayBufferBridge.stringValue(message.forProperty("title")) ?? ""
            let content = ArrayBufferBridge.stringValue(message.forProperty("content")) ?? ""
            let rawActions = message.forProperty("actions").map { ArrayBufferBridge.arrayElements(of: $0) } ?? []
            var actions: [JSDialogAction] = []
            for actionVal in rawActions {
                let text = ArrayBufferBridge.stringValue(actionVal.forProperty("text")) ?? "OK"
                let style = ArrayBufferBridge.stringValue(actionVal.forProperty("style")) ?? "text"
                if let cbID = registerCallback(actionVal.forProperty("callback")) {
                    attachCallback(cbID, toPromise: pending.id)
                    actions.append(
                        JSDialogAction(text: text, style: style) { [weak self] in
                            guard let self else { return }
                            _ = await self.invokeCallbackAsync(id: cbID, arguments: [], releaseAfter: true)
                        }
                    )
                } else {
                    actions.append(JSDialogAction(text: text, style: style) {})
                }
            }
            let promiseID = pending.id
            let uiDelegate = dependencies.uiDelegate
            Task { [weak self] in
                await uiDelegate.showDialog(title: title, content: content, actions: actions)
                self?.dispatchToQueue { [weak self] in
                    self?.resolvePromise(id: promiseID) { _ in nil }
                }
            }
            return pending.promise

        case "showInputDialog":
            guard let pending = registerPromise(in: context) else {
                return JSValue(undefinedIn: context)
            }
            let title = ArrayBufferBridge.stringValue(message.forProperty("title")) ?? ""
            let imageVal = message.forProperty("image")
            let imageURL: String? = (imageVal?.isString == true) ? imageVal?.toString() : nil
            let imageData: Data? = ArrayBufferBridge.extractData(from: imageVal)
            let validatorID = registerCallback(message.forProperty("validator"))
            if let validatorID {
                attachCallback(validatorID, toPromise: pending.id)
            }
            let validator: (@Sendable (String) async -> String?)?
            if let validatorID {
                validator = { [weak self] input in
                    guard let self else { return nil }
                    let res = await self.invokeCallbackAsync(id: validatorID, arguments: [.string(input)], releaseAfter: false)
                    return res.stringValue
                }
            } else {
                validator = nil
            }
            let promiseID = pending.id
            let uiDelegate = dependencies.uiDelegate
            Task { [weak self] in
                let result = await uiDelegate.showInputDialog(
                    title: title,
                    imageURL: imageURL,
                    imageData: imageData,
                    validator: validator
                )
                self?.dispatchToQueue { [weak self] in
                    if let validatorID {
                        self?.jsCallbacks.removeValue(forKey: validatorID)
                    }
                    self?.resolvePromise(id: promiseID) { ctx in
                        if let result {
                            return JSValue(object: result, in: ctx)
                        }
                        return JSValue(nullIn: ctx)
                    }
                }
            }
            return pending.promise

        case "showSelectDialog":
            guard let pending = registerPromise(in: context) else {
                return JSValue(undefinedIn: context)
            }
            let title = ArrayBufferBridge.stringValue(message.forProperty("title")) ?? ""
            let options = message.forProperty("options")
                .map { ArrayBufferBridge.arrayElements(of: $0).compactMap { ArrayBufferBridge.stringValue($0) } } ?? []
            let initialVal = message.forProperty("initialIndex")
            let initialIndex = (initialVal?.isNumber == true) ? Int(initialVal!.toInt32()) : nil
            let promiseID = pending.id
            let uiDelegate = dependencies.uiDelegate
            Task { [weak self] in
                let selected = await uiDelegate.showSelectDialog(
                    title: title,
                    options: options,
                    initialIndex: initialIndex
                )
                self?.dispatchToQueue { [weak self] in
                    self?.resolvePromise(id: promiseID) { ctx in
                        if let selected {
                            return JSValue(int32: Int32(selected), in: ctx)
                        }
                        return JSValue(nullIn: ctx)
                    }
                }
            }
            return pending.promise

        default:
            return JSValue(undefinedIn: context)
        }
    }

    private func handleSetClipboard(message: JSValue, context: JSContext) -> JSValue {
        guard let pending = registerPromise(in: context) else {
            return JSValue(undefinedIn: context)
        }
        let text = ArrayBufferBridge.stringValue(message.forProperty("text")) ?? ""
        let promiseID = pending.id
        let uiDelegate = dependencies.uiDelegate
        Task { [weak self] in
            await uiDelegate.setClipboardText(text)
            self?.dispatchToQueue { [weak self] in
                self?.resolvePromise(id: promiseID) { _ in nil }
            }
        }
        return pending.promise
    }

    private func handleGetClipboard(context: JSContext) -> JSValue {
        guard let pending = registerPromise(in: context) else {
            return JSValue(undefinedIn: context)
        }
        let promiseID = pending.id
        let uiDelegate = dependencies.uiDelegate
        Task { [weak self] in
            let text = await uiDelegate.getClipboardText()
            self?.dispatchToQueue { [weak self] in
                self?.resolvePromise(id: promiseID) { ctx in
                    if let text {
                        return JSValue(object: text, in: ctx)
                    }
                    return JSValue(nullIn: ctx)
                }
            }
        }
        return pending.promise
    }

    private func handleCompute(message: JSValue, context: JSContext) -> JSValue {
        guard let pending = registerPromise(in: context) else {
            return JSValue(undefinedIn: context)
        }
        guard let funcCode = ArrayBufferBridge.stringValue(message.forProperty("function")) else {
            rejectPromise(id: pending.id, message: "Function must be a string")
            return pending.promise
        }
        let argsJSON: [SendableJSON]
        if let argsVal = message.forProperty("args"), argsVal.isArray {
            argsJSON = ArrayBufferBridge.arrayElements(of: argsVal).map { ArrayBufferBridge.toSendableJSON($0) }
        } else {
            argsJSON = []
        }

        let promiseID = pending.id
        let dependencies = self.dependencies
        let initScript = initScriptProvider()

        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let engine = JSEngine(initScript: initScript, dependencies: dependencies)
                try await engine.ensureInitialized()
                let result = try await engine.evaluateCompute(functionSource: funcCode, arguments: argsJSON)
                self?.dispatchToQueue { [weak self] in
                    self?.resolvePromise(id: promiseID) { ctx in
                        ArrayBufferBridge.toJSValue(result, in: ctx)
                    }
                }
            } catch {
                self?.dispatchToQueue { [weak self] in
                    self?.rejectPromise(id: promiseID, message: error.localizedDescription)
                }
            }
        }
        return pending.promise
    }

    // MARK: - Helper

    private func setException(_ message: String, in context: JSContext) {
        context.exception = JSValue(newErrorFromMessage: message, in: context)
    }
}

private final class BridgeOnceContinuation<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Never>?

    init(_ continuation: CheckedContinuation<T, Never>) {
        self.continuation = continuation
    }

    func resume(returning value: T) {
        lock.lock()
        let current = continuation
        continuation = nil
        lock.unlock()
        current?.resume(returning: value)
    }
}
#endif
