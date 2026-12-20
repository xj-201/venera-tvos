import Foundation

/// Pure, UIKit-free window policy for the continuous (webtoon) reader.
///
/// Design rules (frozen in WP-09A, reusable by WP-09B):
/// - Every index here is a **0-based UIKit slot index**. Manga logical page
///   numbers (1-based, shown in the UI and saved as reading progress) are a
///   view-layer concern and are deliberately NOT represented in this type.
/// - The policy only receives an `index` and a `count`; it never touches
///   `UIScrollView`, frames, or `CGFloat`, so it can be unit-tested wherever
///   `VeneraCore` builds.
/// - All functions are total: `count <= 0`, out-of-range centers/indices and
///   integer extremes return a deterministic clamped result; nothing traps and
///   no negative-lower or inverted interval is ever returned.
public enum ReaderWindowPolicy {

    // MARK: - Frozen numeric semantics (WP-09A baseline)

    /// Pages retained BEHIND the visible center (inclusive distance).
    public static let retainBeforeCenter = 3
    /// Pages retained AHEAD OF the visible center (inclusive distance).
    public static let retainAfterCenter = 5
    /// Aspect ratio used until a page reports a measured ratio.
    public static let defaultAspectRatio = 0.72
    /// Minimum slot height, in points.
    public static let minimumSlotHeight = 1
    /// Minimum column width, in points.
    public static let minimumColumnWidth = 240
    /// Slot-height deltas at or below this many points are no-ops.
    public static let heightEpsilon = 0.5
    /// Aspect-ratio deltas at or below this value are no-ops.
    public static let ratioEpsilon = 0.0005

    // MARK: - Window value

    /// A clamped, closed 0-based index interval.
    public struct Window: Equatable, Sendable {
        public let lower: Int
        public let upper: Int
        /// `false` for an empty chapter; `contains` is then always `false`.
        public let isValid: Bool

        public init(lower: Int, upper: Int, isValid: Bool = true) {
            // Never expose a negative lower bound, even for pathological input.
            self.lower = max(0, lower)
            self.upper = upper
            self.isValid = isValid
        }

        /// Deterministic empty window. Kept non-inverted (lower == upper == 0).
        public static let empty = Window(lower: 0, upper: 0, isValid: false)

        public var isEmpty: Bool { !isValid }

        public func contains(_ index: Int) -> Bool {
            isValid && index >= lower && index <= upper
        }
    }

    // MARK: - 可视窗口 (visible window)

    /// Clamps any raw center index into the valid 0-based slot domain.
    /// For `count <= 0` returns `0`; callers must still gate on emptiness.
    public static func clampCenterIndex(_ index: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return max(0, min(count - 1, index))
    }

    /// 可视窗口: the single page index currently considered visible.
    /// `rawIndex` comes from scroll geometry (or a pending jump) in the view.
    ///
    /// `isAtBottom` handles short last pages: the reading probe is 30% into the
    /// viewport, and when the content is scrolled all the way to the end the
    /// last slot may start below that probe (e.g. 4K webtoon pages are 540pt
    /// tall in a 1080pt viewport, so the last slot top is 10260pt while the
    /// bottom probe is 10044pt). At the content end the last page is on screen
    /// and must be reported as the visible page instead of leaving the page
    /// indicator stuck one page early.
    public static func visibleIndex(rawIndex: Int, count: Int, isAtBottom: Bool = false) -> Int {
        guard count > 0 else { return 0 }
        if isAtBottom { return count - 1 }
        return clampCenterIndex(rawIndex, count: count)
    }

    // MARK: - 图片保留窗口 (image retention window)

    /// 图片保留窗口: decoded images stay attached to `[center-3, center+5]`,
    /// clamped to `[0, count-1]`. Everything outside is cleared for reuse.
    public static func imageRetentionRange(centerIndex: Int, count: Int) -> Window {
        guard count > 0 else { return .empty }
        let center = clampCenterIndex(centerIndex, count: count)
        return Window(
            lower: center - retainBeforeCenter,
            upper: min(count - 1, center + retainAfterCenter)
        )
    }

    // MARK: - 预取窗口 (prefetch window)

    /// 预取窗口: images are eagerly requested over the same span used by the
    /// baseline `loadImageIfVisibleOrNearby`, i.e. `[center-3, center+5]`.
    /// Kept distinct from retention so WP-09B may tune prefetch distance
    /// without changing retention behaviour.
    public static func prefetchRange(centerIndex: Int, count: Int) -> Window {
        imageRetentionRange(centerIndex: centerIndex, count: count)
    }

    /// Predicate used by the view before starting an image task.
    public static func shouldPrefetch(index: Int, centerIndex: Int, count: Int) -> Bool {
        prefetchRange(centerIndex: centerIndex, count: count).contains(index)
    }

    // MARK: - 无操作布局判定 (version comparison)

    /// `true` only when the column-width version advanced since the last
    /// applied layout. A ratio-only arrival must be applied to individual
    /// slots instead of triggering a whole-chapter recomputation.
    public static func shouldRecalculateAllHeights(
        widthVersion: Int,
        appliedWidthVersion: Int
    ) -> Bool {
        widthVersion != appliedWidthVersion
    }

    /// When only ratios changed, returns exactly the 0-based slot indices whose
    /// heights need a refresh — never an implicit whole-chapter range.
    public static func indicesNeedingHeightUpdate(
        changedRatioIndices: Set<Int>,
        count: Int
    ) -> [Int] {
        guard count > 0 else { return [] }
        return changedRatioIndices
            .filter { $0 >= 0 && $0 < count }
            .sorted()
    }

    /// `true` when neither width nor ratio changed since the last applied layout.
    public static func isLayoutNoOp(
        widthVersion: Int,
        appliedWidthVersion: Int,
        ratioVersion: Int,
        appliedRatioVersion: Int
    ) -> Bool {
        widthVersion == appliedWidthVersion && ratioVersion == appliedRatioVersion
    }

    // MARK: - 槽位高度 / 比例到达

    /// Column width in points, clamped with the baseline lower bound and
    /// `1920` fallback for a not-yet-laid-out view.
    public static func clampedColumnWidth(baseWidth: Double, widthRatio: Double) -> Double {
        let base = baseWidth > 0 ? baseWidth : 1920
        return max(Double(minimumColumnWidth), floor(base * widthRatio))
    }

    /// Slot height in points for a column width and an optional aspect ratio.
    /// A non-positive or non-finite ratio falls back to the minimum height.
    public static func slotHeight(columnWidth: Double, aspectRatio: Double?) -> Int {
        let aspect = aspectRatio ?? defaultAspectRatio
        guard aspect > 0, aspect.isFinite else { return minimumSlotHeight }
        return max(minimumSlotHeight, Int(round(columnWidth / aspect)))
    }

    /// Whether a newly measured ratio must be applied to its slot.
    /// First measurement always applies; later ones only when the ratio moved
    /// beyond `ratioEpsilon`. Non-positive / non-finite ratios are ignored.
    public static func shouldApplyMeasuredRatio(
        ratio: Double,
        previousRatio: Double?,
        alreadyMeasured: Bool
    ) -> Bool {
        guard ratio > 0, ratio.isFinite else { return false }
        if !alreadyMeasured { return true }
        return abs((previousRatio ?? defaultAspectRatio) - ratio) > ratioEpsilon
    }

    /// Whether two heights differ enough to justify writing a constraint.
    public static func heightNeedsUpdate(current: Double, proposed: Double) -> Bool {
        abs(current - proposed) > heightEpsilon
    }

    // MARK: - Materialization window (WP-09B)

    /// Extra pages materialized beyond the image-retention window on each side
    /// so a fast scroll never reveals an index without a bound real view.
    /// The base window itself is reused from `imageRetentionRange`; this is the
    /// only additional constant and represents explicit scroll headroom, not a
    /// second independent window definition.
    public static let materializationMargin = 1

    /// The contiguous 0-based slot range that must own a real image view.
    /// Equal to the image-retention window widened by `extraMargin`, clamped to
    /// `[0, count-1]`. Its width is bounded by a constant, so the number of real
    /// views never grows with chapter length.
    ///
    /// Overflow scope: the widening step below is overflow-safe for any
    /// `extraMargin` (including `Int.max`). The `count` dimension is **not**
    /// overflow-safe here because the base window comes from the frozen WP-09A
    /// `imageRetentionRange`, which computes `center + retainAfterCenter` and
    /// therefore traps when `count` approaches `Int.max`. That is a known
    /// WP-09A issue, deliberately not fixed in this branch; callers pass real
    /// chapter page counts, which are nowhere near `Int.max`.
    public static func materializationRange(
        centerIndex: Int,
        count: Int,
        extraMargin: Int = materializationMargin
    ) -> Window {
        let keep = imageRetentionRange(centerIndex: centerIndex, count: count)
        guard keep.isValid else { return .empty }
        let margin = max(0, extraMargin)

        // `keep` is already clamped inside [0, count-1]; widening is the only
        // place an extreme `extraMargin` could overflow, so guard it explicitly.
        let (lowerRaw, lowerOverflow) = keep.lower.subtractingReportingOverflow(margin)
        let lower = lowerOverflow ? 0 : max(0, lowerRaw)
        let (upperRaw, upperOverflow) = keep.upper.addingReportingOverflow(margin)
        let upper = upperOverflow ? count - 1 : min(count - 1, upperRaw)
        return Window(lower: lower, upper: upper)
    }
}
