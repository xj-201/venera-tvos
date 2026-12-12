import Foundation

/// Trap-free conversion helpers for numbers that originate in JavaScript.
///
/// JavaScript numbers are IEEE-754 doubles. Converting a non-finite or out-of-range
/// double with `Int(_:)` / `UInt8(_:)` traps in Swift, which lets a hostile plugin
/// terminate the app. Every bridge conversion therefore goes through this file.
///
/// The helpers are deliberately non-throwing: callers express failure as `nil`, a
/// documented clamp bound, or a sentinel value so existing bridge contracts keep
/// their signatures.
enum JSNumericConversion {

    // MARK: - Strict conversion

    /// Returns an `Int` only for a finite, integral, exactly representable value.
    /// `nil` covers NaN, infinities, fractions and the ±2^63 boundary.
    static func strictInt(from value: Double) -> Int? {
        guard value.isFinite else { return nil }
        return Int(exactly: value)
    }

    /// Finite, truncating conversion clamped to `Int.min...Int.max`.
    /// Non-finite inputs return `nil`; this preserves the historic `Int(3.7) == 3`
    /// behaviour without trapping on `1e300` or `±2^63`.
    static func intTruncating(from value: Double) -> Int? {
        guard value.isFinite else { return nil }
        if value >= Double(Int.max) { return Int.max }
        if value <= Double(Int.min) { return Int.min }
        return Int(value.rounded(.towardZero))
    }

    /// Finite, clamped conversion for call sites that require a concrete `Int`.
    /// Non-finite values collapse to `fallback`.
    static func clampedInt(from value: Double, fallback: Int = 0) -> Int {
        guard value.isFinite else { return fallback }
        if value >= Double(Int.max) { return Int.max }
        if value <= Double(Int.min) { return Int.min }
        return Int(value.rounded(.towardZero))
    }

    /// Returns `value` when finite, otherwise `fallback`.
    static func finite(_ value: Double, or fallback: Double) -> Double {
        value.isFinite ? value : fallback
    }

    // MARK: - Byte conversion

    /// Validates the JavaScript byte range `[0, 255]` before narrowing.
    /// Fractional values are truncated toward zero, matching JS typed-array
    /// assignment; negatives, >255, NaN and infinities are rejected.
    static func byteValue(from value: Double) -> UInt8? {
        guard value.isFinite, value >= 0, value <= 255 else { return nil }
        return UInt8(exactly: value.rounded(.towardZero))
    }

    // MARK: - Random helpers

    /// Deterministic double sample used by `randomInt` / `randomDouble`.
    /// `fraction` is expected in `[0, 1)`; non-finite bounds are replaced with
    /// the JS defaults (0 and 1) so the result is always finite.
    static func randomDoubleSample(min: Double, max: Double, fraction: Double) -> Double {
        let lower = finite(min, or: 0)
        let upper = finite(max, or: 1)
        return finite(lower + (upper - lower) * finite(fraction, or: 0), or: 0)
    }

    /// Integer form of `randomDoubleSample`, clamped to `Int.min...Int.max`.
    static func randomIntSample(min: Double, max: Double, fraction: Double) -> Int {
        clampedInt(from: randomDoubleSample(min: min, max: max, fraction: fraction), fallback: 0)
    }

    // MARK: - Delay conversion

    /// A zero or negative delay would let a plugin spin the JS queue with
    /// immediately-resolving promises. 1 ms is the smallest practical timer
    /// granularity and matches the API's documented 1 ms baseline.
    static let minimumDelayMilliseconds: Double = 1

    /// Delays longer than 60 s have no legitimate UI use and would leave a
    /// pending promise alive indefinitely; the cap also keeps the nanosecond
    /// product ~5 orders of magnitude below `UInt64.max`.
    static let maximumDelayMilliseconds: Double = 60_000

    static func normalizedDelayMilliseconds(from value: Double) -> Double {
        guard value.isFinite else {
            return value > 0 ? maximumDelayMilliseconds : minimumDelayMilliseconds
        }
        return min(max(value, minimumDelayMilliseconds), maximumDelayMilliseconds)
    }

    static func delayNanoseconds(fromMilliseconds value: Double) -> UInt64 {
        let milliseconds = normalizedDelayMilliseconds(from: value)
        let nanoseconds = (milliseconds * 1_000_000).rounded(.toNearestOrAwayFromZero)
        return UInt64(exactly: nanoseconds) ?? UInt64(maximumDelayMilliseconds * 1_000_000)
    }
}
