import XCTest
@testable import VeneraCore

/// WP-09B：条漫 slot 窗口化的纯逻辑测试。
///
/// `Sources/VeneraTVApp` 不在 SwiftPM target 内，UIKit 侧的复用池
/// （`syncMaterializedWindow` / `recycleSlot` / `layoutMaterializedSlots`）本 target
/// **完全测不到**。因此这里只断言生产代码真正调用的两个入口：
/// `ReaderWindowPolicy.materializationMargin`（`TVReaderHardwareViews.swift` 建池容量用）
/// 与 `ReaderWindowPolicy.materializationRange`（`syncMaterializedWindow` 用）。
///
/// 本文件不声称覆盖"视图真的窗口化了"——那部分只能进真机清单 / WP-13 的 app test target。
/// 所有 index 都是 0-based slot index，漫画逻辑页码为 index + 1（换算只发生在视图层）。
///
/// 本文件全部同步、无 await、无无截止等待，可在 macOS 上直接 swift test。
final class WebtoonWindowVirtualizationTests: XCTestCase {

    private var defaultMargin: Int { ReaderWindowPolicy.materializationMargin }

    /// 池容量表达式，与 `TVReaderHardwareViews.swift` 建池处完全同源。
    private var poolCapacity: Int {
        ReaderWindowPolicy.retainBeforeCenter
            + ReaderWindowPolicy.retainAfterCenter + 1
            + 2 * defaultMargin
    }

    private func width(_ window: ReaderWindowPolicy.Window) -> Int {
        window.isValid ? window.upper - window.lower + 1 : 0
    }

    // MARK: - 余量常量与池容量不变式

    /// 余量常量被硬编码锚定为 1，且「materializationRange 最大宽度 == 池容量」。
    /// 若将来只改一侧（例如调大 retainAfterCenter 却忘了池容量），这条会失败。
    func testMaterializationMarginAndPoolCapacityInvariant() {
        XCTAssertEqual(defaultMargin, 1)

        var observedMaxWidth = 0
        for count in [1, 2, 5, 9, 10, 11, 12, 20, 200, 500] {
            for center in 0..<count {
                let window = ReaderWindowPolicy.materializationRange(
                    centerIndex: center, count: count
                )
                observedMaxWidth = max(observedMaxWidth, width(window))
            }
        }
        XCTAssertEqual(observedMaxWidth, 11, "中部窗口宽度必须恒为常量 11")
        XCTAssertEqual(poolCapacity, 11)
        // 池容量不得小于窗口最大宽度，否则 syncMaterializedWindow 会池耗尽。
        XCTAssertGreaterThanOrEqual(poolCapacity, observedMaxWidth)
    }

    // MARK: - 200 / 500 页中部

    func testMaterializationRangeAtMiddleOf200And500Pages() {
        let on200 = ReaderWindowPolicy.materializationRange(centerIndex: 100, count: 200)
        XCTAssertEqual(on200, ReaderWindowPolicy.Window(lower: 96, upper: 106))
        XCTAssertEqual(width(on200), 11)

        let on500 = ReaderWindowPolicy.materializationRange(centerIndex: 250, count: 500)
        XCTAssertEqual(on500, ReaderWindowPolicy.Window(lower: 246, upper: 256))
        XCTAssertEqual(width(on500), 11)

        // 中部窗口必须完整包住图片保留窗口 [center-3, center+5]。
        let keep200 = ReaderWindowPolicy.imageRetentionRange(centerIndex: 100, count: 200)
        XCTAssertEqual(keep200, ReaderWindowPolicy.Window(lower: 97, upper: 105))
        XCTAssertTrue(on200.contains(keep200.lower))
        XCTAssertTrue(on200.contains(keep200.upper))

        let keep500 = ReaderWindowPolicy.imageRetentionRange(centerIndex: 250, count: 500)
        XCTAssertEqual(keep500, ReaderWindowPolicy.Window(lower: 247, upper: 255))
        XCTAssertTrue(on500.contains(keep500.lower))
        XCTAssertTrue(on500.contains(keep500.upper))
    }

    // MARK: - 首尾页 clamp

    func testMaterializationRangeClampsAtFirstAndLastPage() {
        let first = ReaderWindowPolicy.materializationRange(centerIndex: 0, count: 200)
        XCTAssertEqual(first, ReaderWindowPolicy.Window(lower: 0, upper: 6))   // keep [0,5] + 1
        XCTAssertFalse(first.contains(-1))
        XCTAssertFalse(first.contains(7))

        let last = ReaderWindowPolicy.materializationRange(centerIndex: 199, count: 200)
        XCTAssertEqual(last, ReaderWindowPolicy.Window(lower: 195, upper: 199)) // keep [196,199] + 1
        XCTAssertFalse(last.contains(194))
        XCTAssertFalse(last.contains(200))
    }

    // MARK: - 0 页 / 1 页

    func testMaterializationRangeOfEmptyAndSinglePageChapters() {
        for center in [Int.min, -1, 0, 1, Int.max] {
            let empty = ReaderWindowPolicy.materializationRange(centerIndex: center, count: 0)
            XCTAssertFalse(empty.isValid, "0 页章节不应 materialize 任何索引")
            XCTAssertTrue(empty.isEmpty)
            XCTAssertEqual(width(empty), 0)
        }
        for center in [Int.min, -1, 0, 1, 500, Int.max] {
            let single = ReaderWindowPolicy.materializationRange(centerIndex: center, count: 1)
            XCTAssertTrue(single.isValid)
            XCTAssertEqual(single, ReaderWindowPolicy.Window(lower: 0, upper: 0))
        }
    }

    // MARK: - 跳转中部

    func testMaterializationRangeAfterJumpToMiddle() {
        let count = 500
        let target = 137
        let visible = ReaderWindowPolicy.visibleIndex(rawIndex: target, count: count)
        XCTAssertEqual(visible, 137)

        let window = ReaderWindowPolicy.materializationRange(centerIndex: visible, count: count)
        XCTAssertEqual(window, ReaderWindowPolicy.Window(lower: 133, upper: 143))
        XCTAssertTrue(window.contains(137))
        XCTAssertEqual(width(window), poolCapacity)

        // 跳到越界目标时 center 先被 clamp，窗口跟随 clamp 后的页。
        XCTAssertEqual(ReaderWindowPolicy.visibleIndex(rawIndex: 999, count: count), 499)
        XCTAssertEqual(
            ReaderWindowPolicy.materializationRange(centerIndex: 999, count: count),
            ReaderWindowPolicy.materializationRange(centerIndex: 499, count: count)
        )
    }

    // MARK: - 快速拖动序列

    func testMaterializationRangeDuringFastDragSequence() {
        let count = 500
        let centers = [0, 5, 25, 90, 137, 250, 380, 495, 499]
        for center in centers {
            let window = ReaderWindowPolicy.materializationRange(centerIndex: center, count: count)
            let keep = ReaderWindowPolicy.imageRetentionRange(centerIndex: center, count: count)

            XCTAssertLessThanOrEqual(width(window), poolCapacity,
                                     "任意滚动位置的真实视图数都必须有上限")
            XCTAssertTrue(window.isValid)
            XCTAssertGreaterThanOrEqual(window.lower, 0)
            XCTAssertLessThan(window.upper, count)
            XCTAssertTrue(window.contains(center))
            for idx in keep.lower...keep.upper {
                XCTAssertTrue(window.contains(idx), "保留窗口内索引必须已 materialize")
            }
        }
    }

    // MARK: - 窗口宽度不随页数增长

    func testMaterializationRangeWidthDoesNotGrowWithChapterLength() {
        // 居中且两侧都足够宽时，窗口宽度恒为常量 11，与 count 无关。
        for count in [20, 50, 200, 500, 5000] {
            let window = ReaderWindowPolicy.materializationRange(
                centerIndex: count / 2, count: count
            )
            XCTAssertEqual(width(window), 11, "count=\(count) 时窗口宽度仍应恒定")
        }
    }

    // MARK: - 零余量 == 保留 / 预取窗口；默认余量精确外扩一页

    func testZeroMarginMaterializationEqualsRetentionAndPrefetchWindows() {
        let count = 200
        let center = 100
        let keep = ReaderWindowPolicy.imageRetentionRange(centerIndex: center, count: count)
        let prefetch = ReaderWindowPolicy.prefetchRange(centerIndex: center, count: count)

        // 用硬编码值锚定两条 WP-09A 冻结窗口，避免只做"实现 == 实现"的自证断言。
        XCTAssertEqual(keep, ReaderWindowPolicy.Window(lower: 97, upper: 105))
        XCTAssertEqual(prefetch, ReaderWindowPolicy.Window(lower: 97, upper: 105))

        let zeroMargin = ReaderWindowPolicy.materializationRange(
            centerIndex: center, count: count, extraMargin: 0
        )
        XCTAssertEqual(zeroMargin, keep)
        XCTAssertEqual(zeroMargin, prefetch)

        let widened = ReaderWindowPolicy.materializationRange(centerIndex: center, count: count)
        XCTAssertEqual(widened.lower, zeroMargin.lower - defaultMargin)
        XCTAssertEqual(widened.upper, zeroMargin.upper + defaultMargin)
        XCTAssertEqual(width(widened), width(zeroMargin) + 2 * defaultMargin)

        // 负余量按 0 处理，不得把窗口收窄到比保留窗口还小。
        let negative = ReaderWindowPolicy.materializationRange(
            centerIndex: center, count: count, extraMargin: -5
        )
        XCTAssertEqual(negative, zeroMargin)
    }

    // MARK: - 极端输入不 trap（范围见方法文档）

    /// 覆盖 `centerIndex` 与 `extraMargin` 两个维度的极端值。
    /// **不覆盖 `count` 维度**：冻结的 WP-09A `imageRetentionRange` 在
    /// `count` 接近 `Int.max` 时 `center + retainAfterCenter` 会溢出 trap，
    /// 本分支不修（需单独立项），因此这里只用真实章节量级的 count。
    func testMaterializationRangeExtremeCenterAndMarginDoNotTrap() {
        // center 极端值被 clamp 到 [0, count-1]。
        XCTAssertEqual(
            ReaderWindowPolicy.materializationRange(centerIndex: Int.min, count: 500),
            ReaderWindowPolicy.Window(lower: 0, upper: 6)
        )
        XCTAssertEqual(
            ReaderWindowPolicy.materializationRange(centerIndex: Int.max, count: 500),
            ReaderWindowPolicy.Window(lower: 495, upper: 499)
        )

        // 病态 extraMargin 走 overflow-safe 分支：铺满整章、不越界、不含负数。
        let pathological = ReaderWindowPolicy.materializationRange(
            centerIndex: Int.max, count: 500, extraMargin: Int.max
        )
        XCTAssertEqual(pathological, ReaderWindowPolicy.Window(lower: 0, upper: 499))
        XCTAssertEqual(width(pathological), 500)
        XCTAssertFalse(pathological.contains(-1))
        XCTAssertFalse(pathological.contains(500))
    }
}
