import XCTest
@testable import VeneraCore

/// WP-09A：条漫窗口策略的纯逻辑测试。
/// 只覆盖 `ReaderWindowPolicy`，不触碰 UIKit / SwiftUI，可在 macOS 上执行。
/// 本文件中的所有 index 都是 0-based slot index；漫画逻辑页码为 index + 1。
final class ReaderWindowPolicyWP09ATests: XCTestCase {

    // MARK: - 0 页 / 1 页

    func testEmptyChapterWindowsAreDeterministicAndNonInverted() {
        XCTAssertEqual(ReaderWindowPolicy.visibleIndex(rawIndex: 0, count: 0), 0)
        XCTAssertEqual(ReaderWindowPolicy.visibleIndex(rawIndex: -7, count: 0), 0)
        XCTAssertEqual(ReaderWindowPolicy.visibleIndex(rawIndex: 999, count: 0), 0)
        XCTAssertEqual(ReaderWindowPolicy.clampCenterIndex(Int.min, count: 0), 0)
        XCTAssertEqual(ReaderWindowPolicy.clampCenterIndex(Int.max, count: 0), 0)

        let keep = ReaderWindowPolicy.imageRetentionRange(centerIndex: 0, count: 0)
        XCTAssertEqual(keep, .empty)
        XCTAssertTrue(keep.isEmpty)
        XCTAssertFalse(keep.isValid)
        XCTAssertEqual(keep.lower, 0, "空窗口不得出现负下界")
        XCTAssertFalse(keep.contains(0))
        XCTAssertFalse(keep.contains(-1))
        XCTAssertFalse(keep.contains(1))

        let prefetch = ReaderWindowPolicy.prefetchRange(centerIndex: 42, count: 0)
        XCTAssertEqual(prefetch, keep)
        XCTAssertFalse(ReaderWindowPolicy.shouldPrefetch(index: 0, centerIndex: 0, count: 0))
    }

    func testSinglePageWindowCollapsesToOneIndex() {
        for center in [-10, 0, 1, 500] {
            let keep = ReaderWindowPolicy.imageRetentionRange(centerIndex: center, count: 1)
            XCTAssertEqual(keep.lower, 0)
            XCTAssertEqual(keep.upper, 0)
            XCTAssertTrue(keep.isValid)
            XCTAssertTrue(keep.contains(0))
            XCTAssertFalse(keep.contains(1))
        }
        XCTAssertEqual(ReaderWindowPolicy.visibleIndex(rawIndex: 500, count: 1), 0)
    }

    // MARK: - 首尾页 / 长章节边界

    func testFirstPageWindowClampsLowerBound() {
        let keep = ReaderWindowPolicy.imageRetentionRange(centerIndex: 0, count: 200)
        XCTAssertEqual(keep.lower, 0)
        XCTAssertEqual(keep.upper, 5)
        XCTAssertTrue(keep.contains(0))
        XCTAssertTrue(keep.contains(5))
        XCTAssertFalse(keep.contains(6))
    }

    func testLastPageWindowClampsUpperBound() {
        let keep = ReaderWindowPolicy.imageRetentionRange(centerIndex: 199, count: 200)
        XCTAssertEqual(keep.lower, 196)
        XCTAssertEqual(keep.upper, 199)
        XCTAssertTrue(keep.contains(196))
        XCTAssertFalse(keep.contains(195))
    }

    func testBottomReportsShortLastPage() {
        // 4K 16:9 webtoon: 20 pages, each 540pt high in a 1080pt viewport.
        // At maxOffset (9720pt), the 30% reading probe is 10044pt; page 20's
        // top is 10260pt, so the scan line alone reports slot 18 (page 19).
        // At the content end, the last page is visible and must be reported.
        let maxOffset = 20.0 * 540.0 - 1080.0
        XCTAssertEqual(maxOffset, 9720)
        XCTAssertEqual(maxOffset + 1080.0 * 0.3, 10044)
        XCTAssertEqual(ReaderWindowPolicy.visibleIndex(rawIndex: 18, count: 20), 18)
        XCTAssertEqual(
            ReaderWindowPolicy.visibleIndex(rawIndex: 18, count: 20, isAtBottom: true),
            19
        )
        // Guardrails: empty chapters stay deterministic, and bottom on a
        // longer last page does not change normal non-bottom scanning.
        XCTAssertEqual(
            ReaderWindowPolicy.visibleIndex(rawIndex: 18, count: 0, isAtBottom: true),
            0
        )
        XCTAssertEqual(
            ReaderWindowPolicy.visibleIndex(rawIndex: 19, count: 20),
            19
        )
    }

    func testMiddleWindowOn200And500Pages() {
        let keep200 = ReaderWindowPolicy.imageRetentionRange(centerIndex: 100, count: 200)
        XCTAssertEqual(keep200.lower, 97)
        XCTAssertEqual(keep200.upper, 105)

        let keep500 = ReaderWindowPolicy.imageRetentionRange(centerIndex: 250, count: 500)
        XCTAssertEqual(keep500.lower, 247)
        XCTAssertEqual(keep500.upper, 255)

        // 三段窗口数值语义必须一致：保留 = 预取 = [center-3, center+5]。
        XCTAssertEqual(ReaderWindowPolicy.prefetchRange(centerIndex: 100, count: 200), keep200)
        XCTAssertEqual(ReaderWindowPolicy.prefetchRange(centerIndex: 250, count: 500), keep500)
    }

    func testCenterNearBothEndsIsClamped() {
        XCTAssertEqual(ReaderWindowPolicy.visibleIndex(rawIndex: -10, count: 200), 0)
        XCTAssertEqual(ReaderWindowPolicy.visibleIndex(rawIndex: 999, count: 200), 199)
        XCTAssertEqual(ReaderWindowPolicy.visibleIndex(rawIndex: Int.min, count: 500), 0)
        XCTAssertEqual(ReaderWindowPolicy.visibleIndex(rawIndex: Int.max, count: 500), 499)

        let belowZero = ReaderWindowPolicy.imageRetentionRange(centerIndex: -50, count: 500)
        XCTAssertEqual(belowZero.lower, 0)
        XCTAssertEqual(belowZero.upper, 5)
        XCTAssertGreaterThanOrEqual(belowZero.lower, 0)

        let pastEnd = ReaderWindowPolicy.imageRetentionRange(centerIndex: 10_000, count: 500)
        XCTAssertEqual(pastEnd.lower, 496)
        XCTAssertEqual(pastEnd.upper, 499)
        XCTAssertLessThanOrEqual(pastEnd.upper, 499)
    }

    // MARK: - 跳转中部后的索引映射

    func testJumpToMiddleMapsVisibleIndexAndWindows() {
        let count = 500
        let jumpTarget = 137
        let visible = ReaderWindowPolicy.visibleIndex(rawIndex: jumpTarget, count: count)
        XCTAssertEqual(visible, 137)

        let keep = ReaderWindowPolicy.imageRetentionRange(centerIndex: visible, count: count)
        XCTAssertEqual(keep.lower, 134)
        XCTAssertEqual(keep.upper, 142)

        XCTAssertTrue(ReaderWindowPolicy.shouldPrefetch(index: 136, centerIndex: visible, count: count))
        XCTAssertTrue(ReaderWindowPolicy.shouldPrefetch(index: 142, centerIndex: visible, count: count))
        XCTAssertFalse(ReaderWindowPolicy.shouldPrefetch(index: 133, centerIndex: visible, count: count))
        XCTAssertFalse(ReaderWindowPolicy.shouldPrefetch(index: 143, centerIndex: visible, count: count))
        XCTAssertFalse(ReaderWindowPolicy.shouldPrefetch(index: -1, centerIndex: visible, count: count))
        XCTAssertFalse(ReaderWindowPolicy.shouldPrefetch(index: count, centerIndex: visible, count: count))

        // 视图层再把 0-based index 换算为 1-based 页码：137 -> 138。
        XCTAssertEqual(visible + 1, 138)
    }

    // MARK: - 比例逐页到达：只更新必要槽位

    func testRatioArrivalOnlyUpdatesNecessaryIndices() {
        let updated = ReaderWindowPolicy.indicesNeedingHeightUpdate(
            changedRatioIndices: [7, 42],
            count: 200
        )
        XCTAssertEqual(updated, [7, 42])
        XCTAssertEqual(updated.count, 2, "比例逐页到达时不得隐式返回整章索引")

        let clamped = ReaderWindowPolicy.indicesNeedingHeightUpdate(
            changedRatioIndices: [-1, 0, 42, 199, 200, Int.max],
            count: 200
        )
        XCTAssertEqual(clamped, [0, 42, 199])

        XCTAssertEqual(
            ReaderWindowPolicy.indicesNeedingHeightUpdate(changedRatioIndices: [0], count: 0),
            []
        )
    }

    func testMeasuredRatioAcceptanceRules() {
        XCTAssertFalse(ReaderWindowPolicy.shouldApplyMeasuredRatio(ratio: 0, previousRatio: nil, alreadyMeasured: false))
        XCTAssertFalse(ReaderWindowPolicy.shouldApplyMeasuredRatio(ratio: -1, previousRatio: nil, alreadyMeasured: false))
        XCTAssertFalse(ReaderWindowPolicy.shouldApplyMeasuredRatio(ratio: .nan, previousRatio: nil, alreadyMeasured: false))

        // 首次测量无条件应用。
        XCTAssertTrue(ReaderWindowPolicy.shouldApplyMeasuredRatio(ratio: 1.5, previousRatio: nil, alreadyMeasured: false))
        // 后续只有超出 ratioEpsilon 才应用。
        XCTAssertFalse(ReaderWindowPolicy.shouldApplyMeasuredRatio(ratio: 1.5, previousRatio: 1.5, alreadyMeasured: true))
        XCTAssertFalse(ReaderWindowPolicy.shouldApplyMeasuredRatio(ratio: 1.5004, previousRatio: 1.5, alreadyMeasured: true))
        XCTAssertTrue(ReaderWindowPolicy.shouldApplyMeasuredRatio(ratio: 1.5006, previousRatio: 1.5, alreadyMeasured: true))
        XCTAssertTrue(ReaderWindowPolicy.shouldApplyMeasuredRatio(ratio: 0.7206, previousRatio: nil, alreadyMeasured: true))
        XCTAssertFalse(ReaderWindowPolicy.shouldApplyMeasuredRatio(ratio: 0.7204, previousRatio: nil, alreadyMeasured: true))
    }

    // MARK: - 宽度不变无需重算（用版本比较返回值断言）

    func testNoFullRecalcWhenWidthVersionUnchanged() {
        XCTAssertFalse(ReaderWindowPolicy.shouldRecalculateAllHeights(
            widthVersion: 3,
            appliedWidthVersion: 3
        ))
        XCTAssertFalse(ReaderWindowPolicy.shouldRecalculateAllHeights(
            widthVersion: 0,
            appliedWidthVersion: 0
        ))
        XCTAssertTrue(ReaderWindowPolicy.isLayoutNoOp(
            widthVersion: 3,
            appliedWidthVersion: 3,
            ratioVersion: 7,
            appliedRatioVersion: 7
        ))
    }

    func testFullRecalcWhenWidthVersionChanged() {
        XCTAssertTrue(ReaderWindowPolicy.shouldRecalculateAllHeights(
            widthVersion: 4,
            appliedWidthVersion: 3
        ))
        XCTAssertFalse(ReaderWindowPolicy.isLayoutNoOp(
            widthVersion: 4,
            appliedWidthVersion: 3,
            ratioVersion: 7,
            appliedRatioVersion: 7
        ))
        XCTAssertFalse(ReaderWindowPolicy.isLayoutNoOp(
            widthVersion: 3,
            appliedWidthVersion: 3,
            ratioVersion: 8,
            appliedRatioVersion: 7
        ))
    }

    // MARK: - 宽度 / 高度数值语义保持

    func testColumnWidthAndSlotHeightSemantics() {
        XCTAssertEqual(ReaderWindowPolicy.clampedColumnWidth(baseWidth: 1920, widthRatio: 0.75), 1440)
        XCTAssertEqual(ReaderWindowPolicy.clampedColumnWidth(baseWidth: 100, widthRatio: 0.1), 240, "宽度下限 240")
        XCTAssertEqual(ReaderWindowPolicy.clampedColumnWidth(baseWidth: 0, widthRatio: 0.75), 1440, "未布局时用 1920 回退")

        XCTAssertEqual(ReaderWindowPolicy.slotHeight(columnWidth: 1000, aspectRatio: 0.72), 1389)
        XCTAssertEqual(ReaderWindowPolicy.slotHeight(columnWidth: 1000, aspectRatio: nil), 1389, "默认比例 0.72")
        XCTAssertEqual(ReaderWindowPolicy.slotHeight(columnWidth: 1000, aspectRatio: 0), 1, "最小高度 1")
        XCTAssertEqual(ReaderWindowPolicy.slotHeight(columnWidth: 0, aspectRatio: 0.72), 1)

        XCTAssertFalse(ReaderWindowPolicy.heightNeedsUpdate(current: 100, proposed: 100.4))
        XCTAssertTrue(ReaderWindowPolicy.heightNeedsUpdate(current: 100, proposed: 100.6))
    }
}
