import XCTest
@testable import VeneraCore

/// WP-09B：条漫 slot 窗口化的纯逻辑测试。
///
/// `Sources/VeneraTVApp` 不在 SwiftPM target 内，真正的"哪些索引需要真实图片
/// 视图"判定被放进 `ReaderWindowPolicy`（VeneraCore）才能被本 target import。
/// 这里只测纯函数：给定 count / center / 余量，返回 materialization 索引集合。
/// 所有 index 都是 0-based slot index，漫画逻辑页码为 index + 1。
///
/// 本文件全部同步、无 await、无无截止等待，可在 macOS 上直接 swift test。
final class WebtoonWindowVirtualizationTests: XCTestCase {

    private var defaultMargin: Int { ReaderWindowPolicy.materializationMargin }
    /// 窗口宽度上限 = 保留窗口(3+5+1=9) + 两侧各一个余量。
    private var maxMaterializedCount: Int {
        ReaderWindowPolicy.retainBeforeCenter + ReaderWindowPolicy.retainAfterCenter + 1 + 2 * defaultMargin
    }

    // MARK: - 200 / 500 页中部

    func testMaterializationIndicesAtMiddleOf200And500Pages() {
        let on200 = ReaderWindowPolicy.materializationIndices(centerIndex: 100, count: 200)
        XCTAssertEqual(on200, Set(96...106))
        XCTAssertEqual(on200.count, 11)

        let on500 = ReaderWindowPolicy.materializationIndices(centerIndex: 250, count: 500)
        XCTAssertEqual(on500, Set(246...256))
        XCTAssertEqual(on500.count, 11)

        // 中部窗口必须完整包住图片保留窗口 [center-3, center+5]。
        let keep200 = ReaderWindowPolicy.imageRetentionRange(centerIndex: 100, count: 200)
        guard let lower200 = on200.min(), let upper200 = on200.max() else {
            XCTFail("200 页中部 materialization 集合不应为空")
            return
        }
        XCTAssertTrue(keep200.lower >= lower200 && keep200.upper <= upper200)

        let keep500 = ReaderWindowPolicy.imageRetentionRange(centerIndex: 250, count: 500)
        guard let lower500 = on500.min(), let upper500 = on500.max() else {
            XCTFail("500 页中部 materialization 集合不应为空")
            return
        }
        XCTAssertTrue(keep500.lower >= lower500 && keep500.upper <= upper500)
    }

    // MARK: - 首尾页 clamp

    func testMaterializationAtFirstAndLastPageIsClamped() {
        let first = ReaderWindowPolicy.materializationIndices(centerIndex: 0, count: 200)
        XCTAssertEqual(first, Set(0...6))                 // keep [0,5] + 1 余量 → [0,6]
        XCTAssertFalse(first.contains(-1))
        XCTAssertFalse(first.contains(7))

        let last = ReaderWindowPolicy.materializationIndices(centerIndex: 199, count: 200)
        XCTAssertEqual(last, Set(195...199))              // keep [196,199] + 1 余量 → [195,199]
        XCTAssertFalse(last.contains(194))
        XCTAssertFalse(last.contains(200))
    }

    // MARK: - 0 页 / 1 页

    func testMaterializationOfEmptyAndSinglePageChapters() {
        for center in [Int.min, -1, 0, 1, Int.max] {
            XCTAssertTrue(
                ReaderWindowPolicy.materializationIndices(centerIndex: center, count: 0).isEmpty,
                "0 页章节不应 materialize 任何索引"
            )
        }
        for center in [Int.min, -1, 0, 1, 500, Int.max] {
            XCTAssertEqual(
                ReaderWindowPolicy.materializationIndices(centerIndex: center, count: 1),
                Set([0])
            )
        }
    }

    // MARK: - 跳转中部

    func testMaterializationAfterJumpToMiddle() {
        let count = 500
        let target = 137
        let visible = ReaderWindowPolicy.visibleIndex(rawIndex: target, count: count)
        XCTAssertEqual(visible, 137)

        let indices = ReaderWindowPolicy.materializationIndices(centerIndex: visible, count: count)
        XCTAssertEqual(indices, Set(133...143))
        XCTAssertTrue(indices.contains(137))
        XCTAssertEqual(indices.count, maxMaterializedCount)

        // 视图层换算的 1-based 页码保持正确。
        XCTAssertEqual(visible + 1, 138)
    }

    // MARK: - 快速拖动序列

    func testMaterializationDuringFastDragSequence() {
        let count = 500
        let centers = [0, 5, 25, 90, 137, 250, 380, 495, 499]
        for center in centers {
            let indices = ReaderWindowPolicy.materializationIndices(centerIndex: center, count: count)
            let keep = ReaderWindowPolicy.imageRetentionRange(centerIndex: center, count: count)

            XCTAssertLessThanOrEqual(indices.count, maxMaterializedCount,
                                     "任意滚动位置的真实视图数都必须有上限")
            XCTAssertFalse(indices.isEmpty)
            for idx in keep.lower...keep.upper {
                XCTAssertTrue(indices.contains(idx), "保留窗口内索引必须已 materialize")
            }
            XCTAssertTrue(indices.allSatisfy { $0 >= 0 && $0 < count })
        }
    }

    // MARK: - 集合大小恒定（不随页数增长）

    func testMaterializationSetSizeDoesNotGrowWithChapterLength() {
        // 居中且两侧都足够宽时，集合大小恒为常量 11，与 count 无关。
        for count in [20, 50, 200, 500, 5000] {
            let indices = ReaderWindowPolicy.materializationIndices(centerIndex: count / 2, count: count)
            XCTAssertEqual(indices.count, maxMaterializedCount,
                           "count=\(count) 时集合大小仍应恒定")
        }
    }

    // MARK: - 与保留窗口 / 预取窗口一致

    func testMaterializationIsConsistentWithRetentionAndPrefetchWindows() {
        let count = 200
        let center = 100
        let keep = ReaderWindowPolicy.imageRetentionRange(centerIndex: center, count: count)
        let prefetch = ReaderWindowPolicy.prefetchRange(centerIndex: center, count: count)
        XCTAssertEqual(keep, prefetch, "WP-09A 冻结：保留窗口 == 预取窗口")

        // 零余量时 materialization 精确等于保留窗口 / 预取窗口。
        let zeroMargin = ReaderWindowPolicy.materializationIndices(
            centerIndex: center, count: count, extraMargin: 0
        )
        XCTAssertEqual(zeroMargin, Set(keep.lower...keep.upper))
        XCTAssertEqual(zeroMargin, Set(prefetch.lower...prefetch.upper))

        // 默认余量只做对称外扩一页，必须完整包含保留窗口。
        let defaultSet = ReaderWindowPolicy.materializationIndices(centerIndex: center, count: count)
        XCTAssertTrue(zeroMargin.isSubset(of: defaultSet))
        XCTAssertEqual(defaultSet.count, zeroMargin.count + 2)
    }

    func testMaterializationRangeMatchesIndices() {
        let range = ReaderWindowPolicy.materializationRange(centerIndex: 250, count: 500)
        XCTAssertTrue(range.isValid)
        let indices = ReaderWindowPolicy.materializationIndices(centerIndex: 250, count: 500)
        XCTAssertEqual(indices, Set(range.lower...range.upper))
    }

    // MARK: - 极端输入不 trap

    func testMaterializationExtremeInputsDoNotTrap() {
        // center 极端值被 clamp；count<=0 返回空集。
        XCTAssertEqual(
            ReaderWindowPolicy.materializationRange(centerIndex: Int.min, count: 500),
            ReaderWindowPolicy.materializationRange(centerIndex: 0, count: 500)
        )
        XCTAssertEqual(
            ReaderWindowPolicy.materializationRange(centerIndex: Int.max, count: 500),
            ReaderWindowPolicy.materializationRange(centerIndex: 499, count: 500)
        )

        // 病态 extraMargin 走 overflow-safe 分支：不越界、不含负数、不崩溃。
        let pathological = ReaderWindowPolicy.materializationIndices(
            centerIndex: Int.max, count: 500, extraMargin: Int.max
        )
        XCTAssertEqual(pathological, Set(0..<500))
        XCTAssertTrue(pathological.allSatisfy { $0 >= 0 && $0 < 500 })
    }
}
