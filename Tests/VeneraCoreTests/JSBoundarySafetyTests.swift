import XCTest
import Foundation
@testable import VeneraCore
#if canImport(JavaScriptCore)
import JavaScriptCore
#endif

/// WP-01 regression coverage for plugin-controlled numeric and object-graph inputs.
///
/// These tests intentionally exercise values that previously trapped (`Int(Double)`
/// on NaN / infinity / 1e300 / ±2^63) or recursed without a cycle budget.
final class JSBoundarySafetyTests: XCTestCase {

    // MARK: - Numeric conversion helpers (no JavaScriptCore required)

    func testStrictIntRejectsNonFiniteFractionalAndOverflow() throws {
        XCTAssertEqual(JSNumericConversion.strictInt(from: 42.0), 42)
        XCTAssertEqual(JSNumericConversion.strictInt(from: -7.0), -7)
        XCTAssertNil(JSNumericConversion.strictInt(from: .nan))
        XCTAssertNil(JSNumericConversion.strictInt(from: .infinity))
        XCTAssertNil(JSNumericConversion.strictInt(from: -.infinity))
        XCTAssertNil(JSNumericConversion.strictInt(from: 3.7))
        XCTAssertNil(JSNumericConversion.strictInt(from: 1e300))
        XCTAssertNil(JSNumericConversion.strictInt(from: 9_223_372_036_854_775_808.0))
    }

    /// Mirrors the hardening applied to `ComicSourceParser.intValue`: finite values
    /// are truncated toward zero (preserving plugin behaviour) but clamped safely.
    func testIntTruncatingCoversIntValueBoundaryCases() throws {
        XCTAssertEqual(JSNumericConversion.intTruncating(from: 3.7), 3)
        XCTAssertEqual(JSNumericConversion.intTruncating(from: -3.7), -3)
        XCTAssertNil(JSNumericConversion.intTruncating(from: .nan))
        XCTAssertNil(JSNumericConversion.intTruncating(from: .infinity))
        XCTAssertEqual(JSNumericConversion.intTruncating(from: 9_223_372_036_854_775_808.0), Int.max)
        XCTAssertEqual(JSNumericConversion.intTruncating(from: -9_223_372_036_854_775_808.0), Int.min)
        XCTAssertEqual(JSNumericConversion.intTruncating(from: 1e300), Int.max)
    }

    func testByteValueEnforcesUint8Range() throws {
        XCTAssertEqual(JSNumericConversion.byteValue(from: 0), 0)
        XCTAssertEqual(JSNumericConversion.byteValue(from: 255), 255)
        XCTAssertEqual(JSNumericConversion.byteValue(from: 1.9), 1)
        XCTAssertNil(JSNumericConversion.byteValue(from: -1))
        XCTAssertNil(JSNumericConversion.byteValue(from: 256))
        XCTAssertNil(JSNumericConversion.byteValue(from: 1e300))
        XCTAssertNil(JSNumericConversion.byteValue(from: .nan))
        XCTAssertNil(JSNumericConversion.byteValue(from: .infinity))
    }

    // MARK: - randomInt boundaries

    func testRandomIntSampleNormalAndReversedRanges() throws {
        XCTAssertEqual(JSNumericConversion.randomIntSample(min: 10, max: 20, fraction: 0.5), 15)
        XCTAssertEqual(JSNumericConversion.randomIntSample(min: 20, max: 10, fraction: 0.25), 17)
    }

    func testRandomIntSampleHugeNaNAndInfiniteRangesDoNotTrap() throws {
        XCTAssertEqual(JSNumericConversion.randomIntSample(min: 0, max: 1e300, fraction: 0.5), Int.max)
        XCTAssertEqual(JSNumericConversion.randomIntSample(min: -1e300, max: 0, fraction: 0.5), Int.min)
        XCTAssertEqual(JSNumericConversion.randomIntSample(min: .nan, max: 1, fraction: 0.5), 0)
        XCTAssertEqual(JSNumericConversion.randomIntSample(min: 0, max: .infinity, fraction: 0.5), 0)
        XCTAssertEqual(JSNumericConversion.randomDoubleSample(min: .nan, max: .infinity, fraction: 0.5), 0.5)
    }

    // MARK: - delay boundaries

    func testDelayNanosecondsNormalizeAllInputsWithoutTrap() throws {
        XCTAssertEqual(JSNumericConversion.delayNanoseconds(fromMilliseconds: 0), 1_000_000)
        XCTAssertEqual(JSNumericConversion.delayNanoseconds(fromMilliseconds: -5), 1_000_000)
        XCTAssertEqual(JSNumericConversion.delayNanoseconds(fromMilliseconds: 1), 1_000_000)
        XCTAssertEqual(JSNumericConversion.delayNanoseconds(fromMilliseconds: 10), 10_000_000)
        XCTAssertEqual(JSNumericConversion.delayNanoseconds(fromMilliseconds: 1e20), 60_000_000_000)
        XCTAssertEqual(JSNumericConversion.delayNanoseconds(fromMilliseconds: .nan), 1_000_000)
        XCTAssertEqual(JSNumericConversion.delayNanoseconds(fromMilliseconds: .infinity), 60_000_000_000)
    }

    // MARK: - intValue boundaries (ComicSourceParser now exposes the helper internally)

    func testComicSourceIntValueHandlesFractionsStringsAndOverflow() throws {
        #if canImport(JavaScriptCore)
        let context = try XCTUnwrap(JSContext())
        XCTAssertEqual(ComicSourceParser.intValue(JSValue(double: 3.7, in: context)), 3)
        XCTAssertEqual(ComicSourceParser.intValue(JSValue(object: "42", in: context)), 42)
        XCTAssertEqual(
            ComicSourceParser.intValue(JSValue(double: 9_223_372_036_854_775_808.0, in: context)),
            Int.max
        )
        XCTAssertEqual(
            ComicSourceParser.intValue(JSValue(double: -9_223_372_036_854_775_808.0, in: context)),
            Int.min
        )
        XCTAssertEqual(ComicSourceParser.intValue(JSValue(double: 1e300, in: context)), Int.max)
        XCTAssertNil(ComicSourceParser.intValue(JSValue(double: .nan, in: context)))
        #else
        throw XCTSkip("Requires Apple JavaScriptCore framework")
        #endif
    }

    /// End-to-end coverage through the real JS bridge contract. Extreme values are
    /// read via `.doubleValue` because `SendableJSON.intValue` is owned by another
    /// work package and still narrows large doubles without a guard.
    func testRandomIntBridgeSurvivesExtremeBounds() async throws {
        #if canImport(JavaScriptCore)
        let engine = JSEngine(initScriptURL: Self.repoInitJSURL())
        try await engine.ensureInitialized()
        let result = try await engine.evaluateJSON("""
        (() => ({
            normal: randomInt(10, 20),
            reversed: randomInt(20, 10),
            huge: randomInt(0, 1e300),
            nan: randomInt(NaN, 1),
            infinity: randomInt(0, Infinity)
        }))();
        """)
        XCTAssertTrue((10...20).contains(result.objectValue?["normal"]?.intValue ?? -1))
        XCTAssertTrue((10...20).contains(result.objectValue?["reversed"]?.intValue ?? -1))
        XCTAssertEqual(result.objectValue?["huge"]?.doubleValue, Double(Int.max))
        XCTAssertEqual(result.objectValue?["nan"]?.intValue, 0)
        XCTAssertEqual(result.objectValue?["infinity"]?.intValue, 0)
        #else
        throw XCTSkip("Requires Apple JavaScriptCore framework")
        #endif
    }

    // MARK: - JSON recursion boundaries

    func testToSendableJSONDetectsSelfReferenceWithoutStackOverflow() throws {
        #if canImport(JavaScriptCore)
        let context = try XCTUnwrap(JSContext())
        let value = try XCTUnwrap(context.evaluateScript("(() => { const o = {a: 1}; o.self = o; return o; })()"))
        let json = ArrayBufferBridge.toSendableJSON(value)
        XCTAssertEqual(json.objectValue?["a"], .int(1))
        XCTAssertTrue(Self.containsBoundaryError(json.objectValue?["self"]))
        #else
        throw XCTSkip("Requires Apple JavaScriptCore framework")
        #endif
    }

    func testToSendableJSONDetectsMutualReferenceWithoutStackOverflow() throws {
        #if canImport(JavaScriptCore)
        let context = try XCTUnwrap(JSContext())
        let value = try XCTUnwrap(context.evaluateScript("""
        (() => {
            const a = { name: 'a' };
            const b = { name: 'b' };
            a.b = b;
            b.a = a;
            return a;
        })();
        """))
        let json = ArrayBufferBridge.toSendableJSON(value)
        XCTAssertEqual(json.objectValue?["name"], .string("a"))
        XCTAssertEqual(json.objectValue?["b"]?.objectValue?["name"], .string("b"))
        XCTAssertTrue(Self.containsBoundaryError(json.objectValue?["b"]?.objectValue?["a"]))
        #else
        throw XCTSkip("Requires Apple JavaScriptCore framework")
        #endif
    }

    func testToSendableJSONKeepsRepeatedNonCyclicSubobject() throws {
        #if canImport(JavaScriptCore)
        let context = try XCTUnwrap(JSContext())
        let value = try XCTUnwrap(context.evaluateScript("""
        (() => { const shared = { v: 7 }; return { left: shared, right: shared }; })();
        """))
        let json = ArrayBufferBridge.toSendableJSON(value)
        XCTAssertEqual(json.objectValue?["left"]?.objectValue?["v"], .int(7))
        XCTAssertEqual(json.objectValue?["right"]?.objectValue?["v"], .int(7))
        XCTAssertFalse(Self.containsBoundaryError(json))
        #else
        throw XCTSkip("Requires Apple JavaScriptCore framework")
        #endif
    }

    func testToSendableJSONReportsMaximumDepth() throws {
        #if canImport(JavaScriptCore)
        let context = try XCTUnwrap(JSContext())
        let value = try XCTUnwrap(context.evaluateScript("""
        (() => {
            let root = {};
            let cur = root;
            for (let i = 0; i < \(SendableJSONBoundary.maxDepth + 32); i++) {
                cur.next = {};
                cur = cur.next;
            }
            return root;
        })();
        """))
        let json = ArrayBufferBridge.toSendableJSON(value)
        XCTAssertTrue(Self.containsBoundaryError(json))
        #else
        throw XCTSkip("Requires Apple JavaScriptCore framework")
        #endif
    }

    func testToSendableJSONReportsNodeBudget() throws {
        #if canImport(JavaScriptCore)
        let context = try XCTUnwrap(JSContext())
        let value = try XCTUnwrap(context.evaluateScript("""
        (() => {
            const arr = [];
            for (let i = 0; i < \(SendableJSONBoundary.maxNodes + 16); i++) arr.push(i);
            return arr;
        })();
        """))
        let json = ArrayBufferBridge.toSendableJSON(value)
        XCTAssertTrue(Self.containsBoundaryError(json))
        #else
        throw XCTSkip("Requires Apple JavaScriptCore framework")
        #endif
    }

    func testToSendableJSONPreservesValidValues() throws {
        #if canImport(JavaScriptCore)
        let context = try XCTUnwrap(JSContext())
        let value = try XCTUnwrap(context.evaluateScript("""
        ({ s: 'ok', b: true, n: 42, d: 1.5, m: new Map([['k', 'v']]), arr: [1, 2] })
        """))
        let json = ArrayBufferBridge.toSendableJSON(value)
        XCTAssertEqual(json.objectValue?["s"], .string("ok"))
        XCTAssertEqual(json.objectValue?["b"], .bool(true))
        XCTAssertEqual(json.objectValue?["n"], .int(42))
        XCTAssertEqual(json.objectValue?["d"], .double(1.5))
        XCTAssertEqual(json.objectValue?["m"]?.objectValue?["k"], .string("v"))
        XCTAssertEqual(json.objectValue?["arr"], .array([.int(1), .int(2)]))
        XCTAssertFalse(Self.containsBoundaryError(json))
        #else
        throw XCTSkip("Requires Apple JavaScriptCore framework")
        #endif
    }

    func testToSendableJSONAvoidsTrapAtInt64Boundary() throws {
        #if canImport(JavaScriptCore)
        let context = try XCTUnwrap(JSContext())
        let value = try XCTUnwrap(context.evaluateScript("9223372036854775808"))
        let json = ArrayBufferBridge.toSendableJSON(value)
        if case .double(let number) = json {
            XCTAssertEqual(number, 9_223_372_036_854_775_808.0)
        } else {
            XCTFail("Expected .double for 2^63, got \(json)")
        }
        #else
        throw XCTSkip("Requires Apple JavaScriptCore framework")
        #endif
    }

    // MARK: - binary detection / buffer cycles (P1-A)

    func testIsBinaryValueSelfReferentialBufferReturnsFalse() throws {
        #if canImport(JavaScriptCore)
        let context = try XCTUnwrap(JSContext())
        let value = try XCTUnwrap(context.evaluateScript("""
        (() => { const o = { byteLength: 1 }; o.buffer = o; return o; })()
        """))
        // The cycle is detected inside isBinaryValue instead of recursing to a stack overflow.
        XCTAssertFalse(ArrayBufferBridge.isBinaryValue(value))
        let json = ArrayBufferBridge.toSendableJSON(value)
        // Upper layer falls back to ordinary, bounded JSON conversion.
        XCTAssertEqual(json.objectValue?["byteLength"], .int(1))
        XCTAssertTrue(Self.containsBoundaryError(json.objectValue?["buffer"]))
        #else
        throw XCTSkip("Requires Apple JavaScriptCore framework")
        #endif
    }

    func testIsBinaryValueBufferPointingToAncestorReturnsFalse() throws {
        #if canImport(JavaScriptCore)
        let context = try XCTUnwrap(JSContext())
        let root = try XCTUnwrap(context.evaluateScript("""
        (() => { const r = {}; r.child = { buffer: r, byteLength: 1 }; return r; })()
        """))
        let child = try XCTUnwrap(root.forProperty("child"))
        XCTAssertFalse(ArrayBufferBridge.isBinaryValue(child))
        let json = ArrayBufferBridge.toSendableJSON(root)
        XCTAssertTrue(Self.containsBoundaryError(json.objectValue?["child"]))
        #else
        throw XCTSkip("Requires Apple JavaScriptCore framework")
        #endif
    }

    func testIsBinaryValueStillRecognizesValidBinaryValues() throws {
        #if canImport(JavaScriptCore)
        let context = try XCTUnwrap(JSContext())
        let typedArray = try XCTUnwrap(context.evaluateScript("new Uint8Array([1, 2, 3])"))
        let arrayBuffer = try XCTUnwrap(context.evaluateScript("new Uint8Array([1, 2, 3]).buffer"))
        let dataView = try XCTUnwrap(context.evaluateScript("new DataView(new Uint8Array([1, 2, 3]).buffer)"))
        let plainArray = try XCTUnwrap(context.evaluateScript("[1, 2, 3]"))
        XCTAssertTrue(ArrayBufferBridge.isBinaryValue(typedArray))
        XCTAssertTrue(ArrayBufferBridge.isBinaryValue(arrayBuffer))
        XCTAssertTrue(ArrayBufferBridge.isBinaryValue(dataView))
        XCTAssertFalse(ArrayBufferBridge.isBinaryValue(plainArray))
        #else
        throw XCTSkip("Requires Apple JavaScriptCore framework")
        #endif
    }

    func testToSendableJSONKeepsArrayBufferNestedInArray() throws {
        #if canImport(JavaScriptCore)
        let context = try XCTUnwrap(JSContext())
        let value = try XCTUnwrap(context.evaluateScript("[new Uint8Array([4, 5]).buffer]"))
        let json = ArrayBufferBridge.toSendableJSON(value)
        guard case .array(let items) = json, items.count == 1 else {
            return XCTFail("Expected a single-element array, got \(json)")
        }
        guard case .string(let base64) = items[0], let bytes = Data(base64Encoded: base64) else {
            return XCTFail("Expected a base64 string for the nested ArrayBuffer, got \(items[0])")
        }
        XCTAssertEqual(bytes, Data([4, 5]))
        XCTAssertFalse(Self.containsBoundaryError(json))
        #else
        throw XCTSkip("Requires Apple JavaScriptCore framework")
        #endif
    }

    // MARK: - large valid responses (P1-B)

    func testToSendableJSONPreservesLargeValidResponse() throws {
        #if canImport(JavaScriptCore)
        let context = try XCTUnwrap(JSContext())
        // 1200 entries x 12 fields ~ 15k nodes, above the old 10k budget.
        let value = try XCTUnwrap(context.evaluateScript("""
        (() => {
            const arr = [];
            for (let i = 0; i < 1200; i++) {
                arr.push({ a: i, b: 'b', c: true, d: 1.5, e: null,
                           f: i, g: 'g', h: false, i2: 2, j: 3, k: 4, l: 5 });
            }
            return arr;
        })()
        """))
        let json = ArrayBufferBridge.toSendableJSON(value)
        XCTAssertEqual(json.arrayValue?.count, 1200)
        XCTAssertEqual(json.arrayValue?.first?.objectValue?["a"], .int(0))
        XCTAssertFalse(Self.containsBoundaryError(json))
        #else
        throw XCTSkip("Requires Apple JavaScriptCore framework")
        #endif
    }

    // MARK: - byte array boundaries

    func testExtractDataRejectsInvalidBytesAndAcceptsValidUint8() throws {
        #if canImport(JavaScriptCore)
        let context = try XCTUnwrap(JSContext())
        let valid = try XCTUnwrap(context.evaluateScript("[0, 1, 255]"))
        XCTAssertEqual(ArrayBufferBridge.extractData(from: valid), Data([0, 1, 255]))

        for badJS in ["[-1, 2]", "[256, 2]", "[1e300, 2]", "[NaN, 2]"] {
            let value = try XCTUnwrap(context.evaluateScript(badJS))
            XCTAssertNil(ArrayBufferBridge.extractData(from: value), "Expected rejection of \(badJS)")
        }
        #else
        throw XCTSkip("Requires Apple JavaScriptCore framework")
        #endif
    }

    // MARK: - helpers

    private static func repoInitJSURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources/init.js")
    }

    private static func containsBoundaryError(_ json: SendableJSON?) -> Bool {
        guard let json else { return false }
        if SendableJSONBoundary.isError(json) { return true }
        switch json {
        case .array(let items):
            return items.contains { containsBoundaryError($0) }
        case .object(let map):
            return map.values.contains { containsBoundaryError($0) }
        default:
            return false
        }
    }
}
