import XCTest
import Foundation
@testable import VeneraCore
#if canImport(JavaScriptCore)
import JavaScriptCore
#endif
#if canImport(CoreGraphics)
import CoreGraphics
#endif
#if canImport(ImageIO)
import ImageIO
#endif

/// WP-08B: hostile image sizes must fail with an error rather than trap or OOM,
/// `modifyImage` must reject invalid results, and a real appVersion must be injected.
/// Dimension/budget/key semantics are compiled on every platform; CoreGraphics and
/// JavaScriptCore cases use the same `#if` gate as the production implementation.
final class ImageManipulationSafetyWP08BTests: XCTestCase {

    private static let minimalInitScript = "class Image { constructor(k) { this.key = k; } }"

    // MARK: - Helpers

    private func assertImageLoadFails(
        _ body: () throws -> Void,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertThrowsError(try body(), file: file, line: line) { error in
            guard case AppError.imageLoadFailed = error else {
                XCTFail("Expected AppError.imageLoadFailed, got \(error)", file: file, line: line)
                return
            }
        }
    }

    private func makeBuffer(width: Int, height: Int) throws -> PixelImageBuffer {
        try PixelImageBuffer(
            width: width,
            height: height,
            bytes: [UInt8](repeating: 0, count: width * height * 4)
        )
    }

    // MARK: - Zero / negative / Int boundary (cross-platform)

    func testRejectsZeroAndNegativeDimensions() {
        assertImageLoadFails { _ = try PixelImageBuffer(width: 0, height: 4, bytes: []) }
        assertImageLoadFails { _ = try PixelImageBuffer(width: 4, height: 0, bytes: []) }
        assertImageLoadFails { _ = try PixelImageBuffer(width: -1, height: 4, bytes: []) }
        assertImageLoadFails { _ = try PixelImageBuffer(width: 4, height: -1, bytes: []) }
        assertImageLoadFails { _ = try PixelImageBuffer.empty(width: 0, height: 0) }
    }

    func testRejectsLengthMismatchAndAcceptsExactLength() throws {
        assertImageLoadFails {
            _ = try PixelImageBuffer(width: 2, height: 2, bytes: [UInt8](repeating: 0, count: 15))
        }
        let exact = try PixelImageBuffer(width: 2, height: 2, bytes: [UInt8](repeating: 0, count: 16))
        XCTAssertEqual(exact.bytes.count, 16)
    }

    func testRejectsIntegerMultiplicationOverflow() {
        assertImageLoadFails { _ = try PixelImageBuffer(width: Int.max, height: 2, bytes: []) }
        assertImageLoadFails { _ = try PixelImageBuffer(width: Int.max, height: Int.max, bytes: []) }
        assertImageLoadFails { _ = try PixelImageBuffer.empty(width: Int.max, height: 2) }
        XCTAssertThrowsError(try PixelImageBuffer.validatedByteCount(width: Int.max, height: 2))
        XCTAssertThrowsError(try PixelImageBuffer.validatedByteCount(width: Int.min, height: 2))
    }

    // MARK: - Pixel budget (cross-platform)

    func testRejectsOverBudgetAndAcceptsLegalBoundary() throws {
        let budget = PixelImageBuffer.maxPixelCount
        XCTAssertEqual(try PixelImageBuffer.validatedByteCount(width: budget, height: 1), budget * 4)
        XCTAssertEqual(try PixelImageBuffer.validatedByteCount(width: 1, height: budget), budget * 4)
        assertImageLoadFails { _ = try PixelImageBuffer.validatedByteCount(width: budget + 1, height: 1) }
        assertImageLoadFails { _ = try PixelImageBuffer.validatedByteCount(width: 2, height: budget) }
        // The budget check must happen before any allocation.
        assertImageLoadFails { _ = try PixelImageBuffer.empty(width: budget + 1, height: 1) }
    }

    // MARK: - Coordinate arithmetic (cross-platform)

    func testCopyRangeRejectsOverflowingRanges() throws {
        let image = try makeBuffer(width: 2, height: 2)
        assertImageLoadFails { _ = try image.copyRange(x: Int.max, y: 0, width: 1, height: 1) }
        assertImageLoadFails { _ = try image.copyRange(x: 0, y: Int.max, width: 1, height: 1) }
        assertImageLoadFails { _ = try image.copyRange(x: 1, y: 1, width: Int.max, height: 1) }
        assertImageLoadFails { _ = try image.copyRange(x: 1, y: 1, width: 1, height: Int.max) }
    }

    func testFillImageRangeAtRejectsOverflowingRanges() throws {
        let target = try makeBuffer(width: 2, height: 2)
        let source = try makeBuffer(width: 2, height: 2)
        assertImageLoadFails {
            try target.fillImageRangeAt(x: Int.max, y: 0, source: source, srcX: 0, srcY: 0, width: 1, height: 1)
        }
        assertImageLoadFails {
            try target.fillImageRangeAt(x: 0, y: Int.max, source: source, srcX: 0, srcY: 0, width: 1, height: 1)
        }
        assertImageLoadFails {
            try target.fillImageRangeAt(x: 0, y: 0, source: source, srcX: Int.max, srcY: 0, width: 1, height: 1)
        }
        assertImageLoadFails {
            try target.fillImageRangeAt(x: 0, y: 0, source: source, srcX: 0, srcY: Int.max, width: 1, height: 1)
        }
        assertImageLoadFails {
            try target.fillImageRangeAt(x: 0, y: 0, source: source, srcX: 0, srcY: 0, width: Int.max, height: 1)
        }
    }

    func testCopyAndRotate90SwapsDimensionsAndKeepsByteCount() throws {
        let image = try makeBuffer(width: 2, height: 3)
        let rotated = try image.copyAndRotate90()
        XCTAssertEqual(rotated.width, 3)
        XCTAssertEqual(rotated.height, 2)
        XCTAssertEqual(rotated.bytes.count, 3 * 2 * 4)
    }

    func testLegalCopyRangeStillWorks() throws {
        let image = try makeBuffer(width: 4, height: 4)
        let cropped = try image.copyRange(x: 2, y: 2, width: 2, height: 2)
        XCTAssertEqual(cropped.width, 2)
        XCTAssertEqual(cropped.height, 2)
        XCTAssertEqual(cropped.bytes.count, 2 * 2 * 4)
    }

    func testRevisionTracksOnlyRealFills() throws {
        let target = try makeBuffer(width: 2, height: 2)
        let source = try makeBuffer(width: 1, height: 1)
        XCTAssertEqual(target.revision, 0)
        try target.fillImageRangeAt(x: 0, y: 0, source: source, srcX: 0, srcY: 0, width: 0, height: 0)
        XCTAssertEqual(target.revision, 0)
        try target.fillImageAt(x: 0, y: 0, source: source)
        XCTAssertEqual(target.revision, 1)
    }

    // MARK: - CoreGraphics / ImageIO (Apple only, mirrors production #if)

    #if canImport(CoreGraphics) && canImport(ImageIO) && !os(Linux)

    /// CRC32 needed to rebuild a syntactically valid PNG header after patching IHDR.
    private static func pngCRC32(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in bytes {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc & 1) == 1 ? (crc >> 1) ^ 0xEDB88320 : crc >> 1
            }
        }
        return ~crc
    }

    /// Rewrites only the IHDR width of a valid 1x1 PNG, keeping all chunks and CRC
    /// consistent. The compressed payload stays tiny while the declared canvas is huge.
    private static func pixelBombPNG(from base: Data, declaredWidth: Int) -> Data {
        var bytes = [UInt8](base)
        let payloadStart = 8 + 8 // PNG signature + IHDR length + "IHDR"
        guard bytes.count >= payloadStart + 13 else { return base }
        let width = UInt32(truncatingIfNeeded: declaredWidth)
        bytes[payloadStart + 0] = UInt8(truncatingIfNeeded: width >> 24)
        bytes[payloadStart + 1] = UInt8(truncatingIfNeeded: width >> 16)
        bytes[payloadStart + 2] = UInt8(truncatingIfNeeded: width >> 8)
        bytes[payloadStart + 3] = UInt8(truncatingIfNeeded: width)
        let typeStart = 8 + 4
        let crcInput = Array(bytes[typeStart..<(payloadStart + 13)])
        let crc = pngCRC32(crcInput)
        let crcStart = payloadStart + 13
        bytes[crcStart + 0] = UInt8(truncatingIfNeeded: crc >> 24)
        bytes[crcStart + 1] = UInt8(truncatingIfNeeded: crc >> 16)
        bytes[crcStart + 2] = UInt8(truncatingIfNeeded: crc >> 8)
        bytes[crcStart + 3] = UInt8(truncatingIfNeeded: crc)
        return Data(bytes)
    }

    func testDecodeRejectsTinyPNGWithHugeDeclaredDimensions() throws {
        let base = try PixelImageBuffer(width: 1, height: 1, bytes: [255, 0, 0, 255]).encodePNG()
        let bomb = Self.pixelBombPNG(from: base, declaredWidth: PixelImageBuffer.maxPixelCount + 1)
        assertImageLoadFails { _ = try PixelImageBuffer.decode(from: bomb) }
    }

    func testDecodeEncodeRoundTripRemainsValid() throws {
        let original = try PixelImageBuffer(
            width: 2,
            height: 3,
            bytes: [UInt8](repeating: 128, count: 2 * 3 * 4)
        )
        let decoded = try PixelImageBuffer.decode(from: original.encodePNG())
        XCTAssertEqual(decoded.width, 2)
        XCTAssertEqual(decoded.height, 3)
        XCTAssertEqual(decoded.bytes.count, 2 * 3 * 4)
    }
    #endif

    // MARK: - modifyImage semantics (Apple only, mirrors production #if)

    #if canImport(JavaScriptCore) && canImport(CoreGraphics) && canImport(ImageIO) && !os(Linux)

    private func tinyPNG() throws -> Data {
        try PixelImageBuffer(width: 2, height: 2, bytes: [UInt8](repeating: 0, count: 16)).encodePNG()
    }

    func testModifyImageRejectsNullResult() async throws {
        do {
            _ = try await ImageManipulationBridge.modifyImage(
                data: try tinyPNG(),
                script: "function modifyImage(img) { return null; }",
                initScript: Self.minimalInitScript
            )
            XCTFail("Invalid modifyImage result must fail")
        } catch {
            guard case AppError.imageLoadFailed = error else {
                return XCTFail("Expected imageLoadFailed, got \(error)")
            }
        }
    }

    func testModifyImageRejectsUnknownKey() async throws {
        do {
            _ = try await ImageManipulationBridge.modifyImage(
                data: try tinyPNG(),
                script: "function modifyImage(img) { return { key: 999 }; }",
                initScript: Self.minimalInitScript
            )
            XCTFail("Unknown image key must fail")
        } catch {
            guard case AppError.imageLoadFailed = error else {
                return XCTFail("Expected imageLoadFailed, got \(error)")
            }
        }
    }

    /// A hostile `result.key` must fail explicitly instead of trapping. Production
    /// converts with `Int(exactly:)`, so 2^63 (which `Double(Int.max)` rounds up to),
    /// infinity-sized values, fractions and negatives must all be rejected.
    func testModifyImageRejectsNonRepresentableKeys() async throws {
        let hostileKeys = [
            ("2^63", "9223372036854775808"),
            ("1e300", "1e300"),
            ("fractional", "3.5"),
            ("negative", "-1")
        ]
        for (label, literal) in hostileKeys {
            do {
                _ = try await ImageManipulationBridge.modifyImage(
                    data: try tinyPNG(),
                    script: "function modifyImage(img) { return { key: \(literal) }; }",
                    initScript: Self.minimalInitScript
                )
                XCTFail("\(label) key must fail explicitly, not trap or succeed")
            } catch {
                guard case AppError.imageLoadFailed = error else {
                    return XCTFail("\(label) key: expected imageLoadFailed, got \(error)")
                }
            }
        }
    }

    func testModifyImageExplicitKeyZeroReturnsOriginalBytes() async throws {
        let png = try tinyPNG()
        let output = try await ImageManipulationBridge.modifyImage(
            data: png,
            script: "function modifyImage(img) { return img; }",
            initScript: Self.minimalInitScript
        )
        XCTAssertEqual(output, png)
    }

    func testModifyImageUsesInjectedAppVersion() async throws {
        let png = try tinyPNG()
        let output = try await ImageManipulationBridge.modifyImage(
            data: png,
            script: "function modifyImage(img) { if (appVersion !== '9.9.9') throw new Error('version mismatch'); return img; }",
            initScript: Self.minimalInitScript,
            environment: JSRuntimeEnvironment(appVersion: "9.9.9")
        )
        XCTAssertEqual(output, png)

        do {
            _ = try await ImageManipulationBridge.modifyImage(
                data: png,
                script: "function modifyImage(img) { if (appVersion !== '9.9.9') throw new Error('version mismatch'); return img; }",
                initScript: Self.minimalInitScript,
                environment: JSRuntimeEnvironment(appVersion: "0.0.1")
            )
            XCTFail("Wrong appVersion must fail")
        } catch {
            guard case AppError.jsException = error else {
                return XCTFail("Expected jsException, got \(error)")
            }
        }
    }

    func testModifyImageInPlaceFillIsEncodedAsPNG() async throws {
        let png = try tinyPNG()
        let script = """
        function modifyImage(img) {
            let src = sendMessage({ method: 'image', function: 'emptyImage', width: 1, height: 1 });
            sendMessage({ method: 'image', function: 'fillImageAt', key: img.key, x: 0, y: 0, image: src });
            return img;
        }
        """
        let output = try await ImageManipulationBridge.modifyImage(
            data: png,
            script: script,
            initScript: Self.minimalInitScript
        )
        let decoded = try PixelImageBuffer.decode(from: output)
        XCTAssertEqual(decoded.width, 2)
        XCTAssertEqual(decoded.height, 2)
    }

    /// Verifies the gate's concurrency *ceiling is in effect*, not merely that
    /// concurrent calls can run to completion. An unbounded implementation would
    /// let the atomic peak climb toward all six callers and fail `<= 2`.
    func testConcurrentModifyImageCallsRespectConcurrencyCeiling() async throws {
        let png = try tinyPNG()
        let gateLimit = 2
        await ImageManipulationBridge.resetConcurrentModificationPeak()
        // Keep each gated execution alive long enough for the other callers to
        // queue up, so the ceiling is genuinely exercised rather than vacuous.
        let script = """
        function modifyImage(img) {
            let sink = 0;
            for (let i = 0; i < 300000; i++) { sink += i; }
            if (sink < 0) { throw new Error('unreachable'); }
            return img;
        }
        """
        try await withThrowingTaskGroup(of: Data.self) { group in
            for _ in 0..<6 {
                group.addTask {
                    try await ImageManipulationBridge.modifyImage(
                        data: png,
                        script: script,
                        initScript: ImageManipulationSafetyWP08BTests.minimalInitScript
                    )
                }
            }
            for try await output in group {
                XCTAssertEqual(output, png)
            }
        }
        // The gate actor maintains this peak atomically; 2 is the configured limit.
        let peak = await ImageManipulationBridge.concurrentModificationPeak()
        XCTAssertLessThanOrEqual(peak, gateLimit, "Concurrency ceiling was exceeded")
        XCTAssertGreaterThanOrEqual(peak, 2, "The ceiling was not actually exercised")
    }
    #endif
}
