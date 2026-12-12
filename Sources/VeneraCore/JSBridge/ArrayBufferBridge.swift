import Foundation
#if canImport(JavaScriptCore)
import JavaScriptCore

/// Hard limits for converting an untrusted JS object graph into `SendableJSON`.
/// When a limit is hit the offending node is replaced with a diagnosable
/// sentinel string instead of recursing until the stack (or memory) runs out.
/// Sentinels are reserved for pathological inputs (cycles, excessive depth,
/// genuine budget exhaustion); legitimate large plugin responses must never
/// be replaced.
public enum SendableJSONBoundary {
    /// Maximum nesting depth of the produced JSON tree. Kept conservative:
    /// valid plugin payloads never nest anywhere near this deep, while a deep
    /// limit would let a hostile graph consume the Swift stack.
    public static let maxDepth: Int = 64
    /// Maximum number of JS values visited while producing the tree.
    /// Real plugins return large lists (thousands of entries with a dozen
    /// fields each, i.e. tens of thousands of nodes); the former 10k budget
    /// wrongly rejected such valid responses. This is well above realistic
    /// payloads yet still caps runaway graphs. Stack usage is bounded by
    /// `maxDepth`, not by node count, so a large flat tree is safe.
    public static let maxNodes: Int = 200_000
    /// Stable marker prefix carried by the replacement node. It retains the
    /// original marker as a prefix and appends a nonce so a legitimate plugin
    /// string is very unlikely to be mistaken for a boundary sentinel.
    public static let errorPrefix: String = "__VENERA_JSON_BOUNDARY_ERROR__:9f3c17:"

    public static func isError(_ value: SendableJSON) -> Bool {
        guard case .string(let text) = value else { return false }
        return text.hasPrefix(errorPrefix)
    }
}

/// Bridges Swift `Data`, JSON values, and key-order-preserving JS objects with `JavaScriptCore`.
public enum ArrayBufferBridge {
    private static let arrayBufferDeallocator: JSTypedArrayBytesDeallocator = { bytes, _ in
        bytes?.deallocate()
    }

    /// Creates a JS `ArrayBuffer` containing a copy of `data`.
    public static func makeArrayBuffer(from data: Data, in context: JSContext) -> JSValue {
        if data.isEmpty {
            return context.evaluateScript("new ArrayBuffer(0)") ?? JSValue(undefinedIn: context)
        }
        let count = data.count
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: count, alignment: 1)
        data.copyBytes(to: buffer.assumingMemoryBound(to: UInt8.self), count: count)

        var exception: JSValueRef?
        let objRef = JSObjectMakeArrayBufferWithBytesNoCopy(
            context.jsGlobalContextRef,
            buffer,
            count,
            arrayBufferDeallocator,
            nil,
            &exception
        )
        if let exception {
            buffer.deallocate()
            context.exception = JSValue(jsValueRef: exception, in: context)
            return JSValue(undefinedIn: context)
        }
        guard let objRef else {
            buffer.deallocate()
            return JSValue(undefinedIn: context)
        }
        return JSValue(jsValueRef: objRef, in: context)
    }

    /// Extracts raw bytes from a JS `ArrayBuffer`, `TypedArray` (`Uint8Array`, etc.), `DataView`, or byte `Array`.
    public static func extractData(from value: JSValue?) -> Data? {
        guard let value, !value.isNull, !value.isUndefined, let context = value.context else {
            return nil
        }
        let ctxRef = context.jsGlobalContextRef
        guard let valueRef = value.jsValueRef else {
            return nil
        }

        var exception: JSValueRef?
        let typedArrayType = JSValueGetTypedArrayType(ctxRef, valueRef, &exception)
        if exception == nil {
            if typedArrayType == kJSTypedArrayTypeArrayBuffer {
                guard let objRef = JSValueToObject(ctxRef, valueRef, &exception), exception == nil else {
                    return nil
                }
                let length = JSObjectGetArrayBufferByteLength(ctxRef, objRef, &exception)
                guard exception == nil else { return nil }
                if length == 0 { return Data() }
                guard let bytesPtr = JSObjectGetArrayBufferBytesPtr(ctxRef, objRef, &exception),
                      exception == nil else {
                    return nil
                }
                return Data(bytes: bytesPtr, count: length)
            }

            if typedArrayType != kJSTypedArrayTypeNone {
                guard let objRef = JSValueToObject(ctxRef, valueRef, &exception), exception == nil else {
                    return nil
                }
                let byteLength = JSObjectGetTypedArrayByteLength(ctxRef, objRef, &exception)
                guard exception == nil else { return nil }
                if byteLength == 0 { return Data() }
                let byteOffset = JSObjectGetTypedArrayByteOffset(ctxRef, objRef, &exception)
                guard exception == nil,
                      let backingBuffer = JSObjectGetTypedArrayBuffer(ctxRef, objRef, &exception),
                      exception == nil,
                      let basePtr = JSObjectGetArrayBufferBytesPtr(ctxRef, backingBuffer, &exception),
                      exception == nil else {
                    return nil
                }
                let totalLength = JSObjectGetArrayBufferByteLength(ctxRef, backingBuffer, &exception)
                guard exception == nil, byteOffset + byteLength <= totalLength else {
                    return nil
                }
                return Data(bytes: basePtr.advanced(by: byteOffset), count: byteLength)
            }
        }

        // Handle DataView or plain JS array of byte numbers if passed by a plugin.
        if value.isObject,
           let bufferProp = value.forProperty("buffer"),
           !bufferProp.isUndefined,
           let bufferData = extractData(from: bufferProp),
           let byteLengthProp = value.forProperty("byteLength"),
           byteLengthProp.isNumber {
            let offset = value.forProperty("byteOffset")?.isNumber == true
                ? Int(value.forProperty("byteOffset").toInt32())
                : 0
            let length = Int(byteLengthProp.toInt32())
            if offset >= 0, length >= 0, offset + length <= bufferData.count {
                return bufferData.subdata(in: offset..<(offset + length))
            }
        }

        if value.isArray {
            let elements = arrayElements(of: value)
            var bytes = Data()
            bytes.reserveCapacity(elements.count)
            for element in elements {
                guard element.isNumber, !element.isBoolean,
                      let byte = JSNumericConversion.byteValue(from: element.toDouble()) else {
                    return nil
                }
                bytes.append(byte)
            }
            return bytes
        }

        return nil
    }

    /// Returns `true` when `value` is an `ArrayBuffer`, `TypedArray`, or `DataView`
    /// (excluding plain JS `Array` values).
    ///
    /// Public entry point: starts with fresh boundary state. Callers already
    /// converting a graph must use the `state`-taking overload so the
    /// `buffer`-chasing walk shares the path-cycle guard.
    public static func isBinaryValue(_ value: JSValue?) -> Bool {
        var state = JSONConversionState()
        return isBinaryValue(value, state: &state)
    }

    /// Binary detection with shared conversion state.
    ///
    /// A DataView-like object reaches its backing store through `buffer`. That
    /// chain is followed using the same `path` the JSON converter maintains, so
    /// a self-reference (`o.buffer === o`) or a link back to any ancestor is
    /// reported as "not binary" and the caller falls back to bounded ordinary
    /// JSON conversion instead of recursing until the stack overflows.
    /// `bufferHops` additionally caps a long chain of *distinct* objects, which
    /// a path-only cycle check cannot catch.
    private static func isBinaryValue(
        _ value: JSValue?,
        state: inout JSONConversionState,
        bufferHops: Int = 0
    ) -> Bool {
        guard let value, !value.isNull, !value.isUndefined, let context = value.context,
              let valueRef = value.jsValueRef else {
            return false
        }
        var exception: JSValueRef?
        let typedArrayType = JSValueGetTypedArrayType(context.jsGlobalContextRef, valueRef, &exception)
        if exception == nil && typedArrayType != kJSTypedArrayTypeNone {
            return true
        }
        guard bufferHops <= SendableJSONBoundary.maxDepth,
              value.isObject && !value.isArray,
              value.hasProperty("buffer"), value.hasProperty("byteLength"),
              let bufferProp = value.forProperty("buffer"),
              !bufferProp.isNull, !bufferProp.isUndefined,
              let bufferIdentity = objectIdentity(bufferProp) else {
            return false
        }
        // Refuse to follow a backing buffer already on the current recursion
        // path; that is a cycle, not binary data.
        guard !state.path.contains(bufferIdentity) else { return false }
        let identity = objectIdentity(value)
        if let identity { state.path.append(identity) }
        defer { if identity != nil { state.path.removeLast() } }
        return isBinaryValue(bufferProp, state: &state, bufferHops: bufferHops + 1)
    }

    // MARK: - Ordered Object Extraction & SendableJSON Bridging

    private struct JSONConversionState {
        /// Underlying JS object identities on the current recursion path.
        /// Only this array determines whether a reference is a cycle.
        var path: [OpaquePointer] = []
        /// Every object identity seen anywhere in the graph. This is diagnostic
        /// only: a repeated but non-cyclic subobject must still be converted.
        var seen: Set<OpaquePointer> = []
        var nodeCount: Int = 0

        mutating func consumeNode() -> Bool {
            nodeCount += 1
            return nodeCount <= SendableJSONBoundary.maxNodes
        }
    }

    /// Returns own enumerable keys and values in JavaScript insertion order
    /// (supporting both plain objects and ES6 `Map` instances), avoiding hash randomization
    /// from Swift `Dictionary` conversion.
    public static func orderedEntries(of jsObject: JSValue) -> [(key: String, value: JSValue)] {
        guard jsObject.isObject, !jsObject.isNull, !jsObject.isUndefined,
              let context = jsObject.context else {
            return []
        }

        if let isMapFn = context.evaluateScript("(v) => v instanceof Map"),
           isMapFn.call(withArguments: [jsObject])?.toBool() == true,
           let entriesFn = context.evaluateScript("(m) => Array.from(m.entries())"),
           let pairsArray = entriesFn.call(withArguments: [jsObject]) {
            var entries: [(key: String, value: JSValue)] = []
            for pair in arrayElements(of: pairsArray) {
                if let rawKey = pair.atIndex(0),
                   let key = stringValue(rawKey),
                   let child = pair.atIndex(1) {
                    entries.append((key: key, value: child))
                }
            }
            return entries
        }

        guard let objectCtor = context.objectForKeyedSubscript("Object"),
              let keysValue = objectCtor.invokeMethod("keys", withArguments: [jsObject]),
              let keys = keysValue.toArray() as? [String] else {
            return []
        }
        return keys.compactMap { key in
            guard let child = jsObject.forProperty(key) else { return nil }
            return (key: key, value: child)
        }
    }

    /// Returns array elements preserving JS index order.
    public static func arrayElements(of jsArray: JSValue) -> [JSValue] {
        guard jsArray.isArray, let lengthValue = jsArray.forProperty("length"), lengthValue.isNumber else {
            return []
        }
        let count = Int(lengthValue.toInt32())
        guard count > 0 else { return [] }
        var result: [JSValue] = []
        result.reserveCapacity(count)
        for index in 0..<count {
            if let item = jsArray.atIndex(index) {
                result.append(item)
            }
        }
        return result
    }

    /// Converts any `JSValue` into a `SendableJSON` representation.
    ///
    /// Untrusted object graphs are bounded by `SendableJSONBoundary`: cycles,
    /// excessive depth and excessive node counts produce a diagnosable sentinel
    /// node instead of recursing until the process traps or runs out of stack.
    /// Repeated references that are not on the current recursion path are still
    /// converted normally, so ordinary shared subobjects are not misread as cycles.
    public static func toSendableJSON(_ value: JSValue?) -> SendableJSON {
        var state = JSONConversionState()
        return convert(value, depth: 0, state: &state)
    }

    /// Sentinels carry only the marker and a short code. Runtime statistics are
    /// deliberately kept out of user-visible strings; a valid large response
    /// must never be replaced by a sentinel in the first place.
    private static func boundaryError(_ code: String) -> SendableJSON {
        .string("\(SendableJSONBoundary.errorPrefix)\(code)")
    }

    /// Identity of the underlying JS object, stable across `JSValue` wrappers.
    private static func objectIdentity(_ value: JSValue) -> OpaquePointer? {
        value.jsValueRef
    }

    private static func convert(
        _ value: JSValue?,
        depth: Int,
        state: inout JSONConversionState
    ) -> SendableJSON {
        guard let value, !value.isNull, !value.isUndefined else { return .null }

        guard depth <= SendableJSONBoundary.maxDepth else {
            return boundaryError("DEPTH")
        }
        guard state.consumeNode() else {
            return boundaryError("NODES")
        }

        if value.isBoolean {
            return .bool(value.toBool())
        }
        if value.isNumber {
            let number = value.toDouble()
            if let integer = JSNumericConversion.strictInt(from: number) {
                return .int(integer)
            }
            return .double(number)
        }
        if value.isString {
            return .string(value.toString())
        }
        if value.isDate, let date = value.toDate() {
            return .double(date.timeIntervalSince1970 * 1000.0)
        }

        // Only the current recursion path decides whether a reference is a cycle.
        // `seen` is diagnostic state and must never suppress a repeated but
        // non-cyclic subobject.
        let identity = objectIdentity(value)
        if let identity {
            _ = state.seen.insert(identity)
            guard !state.path.contains(identity) else {
                return boundaryError("CYCLE")
            }
            state.path.append(identity)
        }
        defer {
            if identity != nil { state.path.removeLast() }
        }

        if value.isArray {
            return .array(arrayElements(of: value).map {
                convert($0, depth: depth + 1, state: &state)
            })
        }
        if value.isObject {
            if isBinaryValue(value, state: &state), let data = extractData(from: value) {
                return .string(data.base64EncodedString())
            }
            var dict: [String: SendableJSON] = [:]
            for (key, child) in orderedEntries(of: value) where !child.isUndefined {
                dict[key] = convert(child, depth: depth + 1, state: &state)
            }
            return .object(dict)
        }
        return .null
    }

    /// Converts a `SendableJSON` value into a `JSValue` inside `context`.
    public static func toJSValue(_ json: SendableJSON, in context: JSContext) -> JSValue {
        switch json {
        case .null:
            return JSValue(nullIn: context)
        case .bool(let flag):
            return JSValue(bool: flag, in: context)
        case .int(let intValue):
            if let exact32 = Int32(exactly: intValue) {
                return JSValue(int32: exact32, in: context)
            }
            return JSValue(double: Double(intValue), in: context)
        case .double(let doubleValue):
            return JSValue(double: doubleValue, in: context)
        case .string(let str):
            return JSValue(object: str, in: context)
        case .array(let items):
            let array = JSValue(newArrayIn: context)
            for (index, item) in items.enumerated() {
                array?.setValue(toJSValue(item, in: context), at: index)
            }
            return array ?? JSValue(undefinedIn: context)
        case .object(let map):
            let object = JSValue(newObjectIn: context)
            for (key, value) in map {
                object?.setObject(toJSValue(value, in: context), forKeyedSubscript: key as NSString)
            }
            return object ?? JSValue(undefinedIn: context)
        }
    }

    /// Converts a `SourceSettingValue` into a `JSValue`.
    public static func toJSValue(_ setting: SourceSettingValue, in context: JSContext) -> JSValue {
        toJSValue(SendableJSON.fromSettingValue(setting), in: context)
    }

    /// Extracts a string representation from JS string or numeric IDs without trailing `.0`.
    public static func stringValue(_ value: JSValue?) -> String? {
        guard let value, !value.isNull, !value.isUndefined else {
            return nil
        }
        if value.isString {
            return value.toString()
        }
        if value.isNumber {
            let num = value.toDouble()
            if num.isFinite, num.rounded() == num, abs(num) < Double(Int64.max) {
                return String(Int64(num))
            }
            return value.toString()
        }
        return value.toString()
    }
}
#endif
