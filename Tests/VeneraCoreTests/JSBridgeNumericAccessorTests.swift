import XCTest
@testable import VeneraCore

/// Regression tests for numeric accessors that used to convert a `Double` with
/// `Int(_:)` and trap on hostile input:
///
/// - `SendableJSON.intValue` (`.double` branch) crashed for NaN, ±∞ and values
///   outside ±2^63.
/// - `ComicSourceParser.parseScaledNumber` crashed when a plugin reported a count
///   whose unit scaling overflowed (e.g. `"1e300万"`).
///
/// Kept in a dedicated file so the WP-01/07/08 suites stay attributable to their
/// own tasks. Runtime execution requires macOS + Swift toolchain; see the WP-14
/// checklist for the exact command.
final class JSBridgeNumericAccessorTests: XCTestCase {

    // MARK: - SendableJSON.intValue

    func testIntValuePreservesTruncationForFiniteDoubles() {
        XCTAssertEqual(SendableJSON.double(3.7).intValue, 3)
        XCTAssertEqual(SendableJSON.double(-3.7).intValue, -3)
        XCTAssertEqual(SendableJSON.double(42).intValue, 42)
        XCTAssertEqual(SendableJSON.double(0).intValue, 0)
    }

    func testIntValueReturnsNilForNonFiniteDoubles() {
        XCTAssertNil(SendableJSON.double(Double.nan).intValue)
        XCTAssertNil(SendableJSON.double(Double.infinity).intValue)
        XCTAssertNil(SendableJSON.double(-Double.infinity).intValue)
    }

    func testIntValueReturnsNilPastInt64Boundary() {
        XCTAssertNil(SendableJSON.double(1e300).intValue)
        XCTAssertNil(SendableJSON.double(-1e300).intValue)
        // 2^63 == Double(Int.max) because Int.max is not exactly representable.
        XCTAssertNil(SendableJSON.double(9_223_372_036_854_775_808.0).intValue)
        // Just inside the boundary still converts.
        XCTAssertEqual(SendableJSON.double(-9_223_372_036_854_775_808.0).intValue, Int.min)
    }

    func testIntValuePassesThroughIntCaseAndRejectsNonNumeric() {
        XCTAssertEqual(SendableJSON.int(-7).intValue, -7)
        XCTAssertNil(SendableJSON.string("7").intValue)
        XCTAssertNil(SendableJSON.bool(true).intValue)
        XCTAssertNil(SendableJSON.null.intValue)
        XCTAssertNil(SendableJSON.array([.int(1)]).intValue)
        XCTAssertNil(SendableJSON.object(["a": .int(1)]).intValue)
    }

    // MARK: - SendableJSON.fromSettingValue

    func testFromSettingValueKeepsIntegralNumberAsInt() {
        guard case .int(let value) = SendableJSON.fromSettingValue(.number(12)) else {
            return XCTFail("Integral settings numbers should stay .int")
        }
        XCTAssertEqual(value, 12)
    }

    func testFromSettingValueKeepsExtremeNumbersAsDoubleWithoutTrapping() {
        guard case .double(let big) = SendableJSON.fromSettingValue(.number(1e300)) else {
            return XCTFail("Out-of-range numbers must fall back to .double")
        }
        XCTAssertEqual(big, 1e300)

        guard case .double(let nan) = SendableJSON.fromSettingValue(.number(Double.nan)) else {
            return XCTFail("NaN must fall back to .double")
        }
        XCTAssertTrue(nan.isNaN)

        guard case .double(let fraction) = SendableJSON.fromSettingValue(.number(1.5)) else {
            return XCTFail("Fractional numbers must stay .double")
        }
        XCTAssertEqual(fraction, 1.5)
    }

    // MARK: - ComicSourceParser.parseScaledNumber

    func testParseScaledNumberRejectsOverflowInsteadOfTrapping() {
        XCTAssertNil(ComicSourceParser.parseScaledNumber("1e300万"))
        XCTAssertNil(ComicSourceParser.parseScaledNumber("1e400"))
        XCTAssertNil(ComicSourceParser.parseScaledNumber("nan"))
        XCTAssertNil(ComicSourceParser.parseScaledNumber("abc"))
        XCTAssertNil(ComicSourceParser.parseScaledNumber(""))
    }

    func testParseScaledNumberKeepsUnitScalingBehaviour() {
        XCTAssertEqual(ComicSourceParser.parseScaledNumber("12"), 12)
        XCTAssertEqual(ComicSourceParser.parseScaledNumber("1.2万"), 12_000)
        XCTAssertEqual(ComicSourceParser.parseScaledNumber("3k"), 3_000)
        XCTAssertEqual(ComicSourceParser.parseScaledNumber("10w"), 100_000)
        XCTAssertEqual(ComicSourceParser.parseScaledNumber("1,234"), 1_234)
        XCTAssertEqual(ComicSourceParser.parseScaledNumber("12", unit: "万"), 120_000)
        XCTAssertEqual(ComicSourceParser.parseScaledNumber("  7  "), 7)
    }
}
