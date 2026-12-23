import XCTest
import VeneraCore
@testable import VeneraTV

/// WP-13：App 层（`Sources/VeneraTVApp`）的最小可编译测试目标。
///
/// 存在理由：`Sources/VeneraTVApp` 不在 SwiftPM package 内（`Package.swift` 只声明
/// `VeneraCore` 与 `VeneraCoreTests`），因此 app 层类型无法被 `swift test` 触达。
/// 本文件通过 XcodeGen 的 hosted unit-test bundle（`VeneraTVAppTests`，host =
/// `VeneraTV.app`）覆盖 `TVLayout` 的纯数值计算——它是 tvOS 固定列网格的核心，
/// 直接决定卡片宽度、行切片与焦点行边界，且不需要 UIKit 视图层级或网络。
///
/// 覆盖边界（不要高估）：本目标**只**验证纯函数数值与分块语义。阅读器复用池、
/// 焦点引擎真实行为、手势与内存表现**不在**此目标内，仍是真机 / WP-14 范围。
///
/// 状态：本文件从未被编译或执行（本机无 swift / swiftc / xcodebuild），
/// 所有断言结论一律 NOT_RUN，不得写成 PASS。详见 `docs/TESTING.md`。
final class TVLayoutTests: XCTestCase {

    // MARK: - 可用内容宽度

    /// 内容宽度必须扣掉左右 overscan 安全区与视图内边距，否则固定列网格会溢出右边界。
    func testUsableContentWidthSubtractsOverscanAndPadding() {
        let expected = 1920
            - (TVLayout.tvOverscanHorizontalInset * 2)
            - (TVLayout.horizontalPadding * 2)
        XCTAssertEqual(TVLayout.usableContentWidth, expected)
        XCTAssertGreaterThan(TVLayout.usableContentWidth, 0)
    }

    /// 1920pt 视口下 1644pt 是可核对的固定值；改动任一常量都会让这条断言失败，
    /// 从而强制在文档与真机清单里同步（见 docs/TESTING.md 的网格章节）。
    func testUsableContentWidthMatchesDocumentedValue() {
        XCTAssertEqual(TVLayout.usableContentWidth, 1644)
    }

    // MARK: - 列间距

    /// 列数越少、卡片越宽，间距必须随之收紧；列数经 `clampedColumnsPerRow` 钳制到 3...7。
    func testGridSpacingIsMonotonicallyNonIncreasingWithColumns() {
        let spacings = (3...7).map { TVLayout.gridSpacing(forColumns: $0) }
        for (previous, next) in zip(spacings, spacings.dropFirst()) {
            XCTAssertGreaterThanOrEqual(previous, next)
        }
    }

    /// 越界列数必须被钳制到允许区间，而不是返回负间距或零宽度。
    func testGridSpacingClampsOutOfRangeColumns() {
        XCTAssertEqual(
            TVLayout.gridSpacing(forColumns: 1),
            TVLayout.gridSpacing(forColumns: ComicListDisplayPreferences.allowedColumnsRange.lowerBound)
        )
        XCTAssertEqual(
            TVLayout.gridSpacing(forColumns: 99),
            TVLayout.gridSpacing(forColumns: ComicListDisplayPreferences.allowedColumnsRange.upperBound)
        )
    }

    // MARK: - 卡片宽度与整行宽度

    /// 任意允许列数下，一行卡片的总宽度都不得超过可用内容宽度（防右边界溢出）。
    func testGridContentWidthNeverExceedsUsableWidth() {
        for columns in ComicListDisplayPreferences.allowedColumnsRange {
            let width = TVLayout.gridContentWidth(forColumns: columns)
            XCTAssertLessThanOrEqual(
                width,
                TVLayout.usableContentWidth,
                "列数 \(columns) 的整行宽度 \(width) 超出可用宽度 \(TVLayout.usableContentWidth)"
            )
        }
    }

    /// 卡片宽度必须为正，且列数越多卡片越窄。
    func testCardWidthIsPositiveAndShrinksAsColumnsGrow() {
        let widths = ComicListDisplayPreferences.allowedColumnsRange.map {
            TVLayout.cardWidth(forColumns: $0)
        }
        XCTAssertTrue(widths.allSatisfy { $0 > 0 })
        for (previous, next) in zip(widths, widths.dropFirst()) {
            XCTAssertGreaterThan(previous, next)
        }
    }

    /// 5 列是默认布局，宽度在 1920pt 视口下应为 303pt（303 * 5 + 32 * 4 = 1643）。
    func testDefaultFiveColumnCardWidth() {
        XCTAssertEqual(
            TVLayout.cardWidth(forColumns: ComicListDisplayPreferences.defaultColumnsPerRow),
            303
        )
    }

    /// 3 列纵向网格卡片必须被高度上限钳制为 420pt（封面高 583pt、整行 1340pt）。
    /// 未钳制时封面高 `521 / 0.72 ≈ 724pt`，加上标题/元数据与 1.07 焦点放大后整卡
    /// 超过 TabBar 下方可视高度，历史页纵向滚动时单张卡片仍无法完整显示。
    func testThreeColumnGridCardWidthIsCappedForViewportHeight() {
        XCTAssertEqual(TVLayout.gridCardWidth(forColumns: 3), 420)
        let posterHeight = (TVLayout.gridCardWidth(forColumns: 3) / 0.72).rounded()
        XCTAssertEqual(posterHeight, 583)
        XCTAssertEqual(TVLayout.gridContentWidth(forColumns: 3), 1340)
    }

    /// 3 列宽度钳制只作用于纵向网格；横向书架卡片沿用未钳制的 521pt。
    func testThreeColumnShelfCardWidthStaysUnclamped() {
        XCTAssertEqual(TVLayout.cardWidth(forColumns: 3), 521)
        XCTAssertGreaterThan(
            TVLayout.cardWidth(forColumns: 3),
            TVLayout.gridCardWidth(forColumns: 3)
        )
    }

    /// 4–7 列分摊宽度均低于上限，卡片宽度与整行宽度必须与钳制前完全一致。
    func testFourToSevenColumnWidthsAreUnchangedByGridCap() {
        let expectedCardWidths: [Int: CGFloat] = [4: 384, 5: 303, 6: 250, 7: 214]
        let expectedContentWidths: [Int: CGFloat] = [4: 1644, 5: 1643, 6: 1640, 7: 1642]
        for columns in 4...7 {
            XCTAssertEqual(TVLayout.gridCardWidth(forColumns: columns), expectedCardWidths[columns])
            XCTAssertEqual(TVLayout.cardWidth(forColumns: columns), expectedCardWidths[columns])
            XCTAssertEqual(TVLayout.gridContentWidth(forColumns: columns), expectedContentWidths[columns])
            XCTAssertFalse(TVLayout.gridRowUsesLeadingAlignment(forColumns: columns))
        }
    }

    /// 3 列被钳制后行宽 1340pt 小于可用内容宽度 1644pt；为避免居中后左右各空出约
    /// 152pt、与左对齐的页面标题错位，网格行必须改用左对齐。
    func testThreeColumnGridRowUsesLeadingAlignmentToMatchTitles() {
        XCTAssertTrue(TVLayout.gridRowUsesLeadingAlignment(forColumns: 3))
        XCTAssertLessThan(
            TVLayout.gridContentWidth(forColumns: 3),
            TVLayout.usableContentWidth
        )
    }

    /// 整行宽度必须与「卡片宽度 * 列数 + 间距 * (列数 - 1)」自洽，两者不得各算一套。
    func testGridContentWidthIsConsistentWithCardWidthAndSpacing() {
        for columns in ComicListDisplayPreferences.allowedColumnsRange {
            let clamped = ComicListDisplayPreferences.clampedColumnsPerRow(columns)
            let width = TVLayout.gridCardWidth(forColumns: clamped)
            let spacing = TVLayout.gridSpacing(forColumns: clamped)
            let expected = CGFloat(clamped) * width + CGFloat(clamped - 1) * spacing
            XCTAssertEqual(TVLayout.gridContentWidth(forColumns: clamped), expected)
        }
    }

    // MARK: - 行切片

    /// 空列表不得产生任何行（否则 `LazyVStack` 会渲染一个空的焦点 section）。
    func testGridRowsProducesNoRowsForEmptyInput() {
        XCTAssertTrue(TVLayout.gridRows([Int](), columns: 5).isEmpty)
    }

    /// 行切片必须覆盖全部元素、按行号递增、且除末行外每行正好等于列数。
    func testGridRowsChunksItemsByClampedColumns() {
        let items = Array(0..<12)
        let rows = TVLayout.gridRows(items, columns: 5)

        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows.map(\.rowIndex), [0, 1, 2])
        XCTAssertEqual(rows.map { $0.items.count }, [5, 5, 2])
        XCTAssertEqual(rows.flatMap { $0.items }, items, "行切片不得丢失或重排元素")
        XCTAssertEqual(rows.map { $0.id }, [0, 1, 2], "行 id 必须等于 rowIndex 以保证稳定身份")
    }

    /// 元素数正好是列数整数倍时不得多出一个空行。
    func testGridRowsDoesNotEmitTrailingEmptyRow() {
        let rows = TVLayout.gridRows(Array(0..<10), columns: 5)
        XCTAssertEqual(rows.count, 2)
        XCTAssertTrue(rows.allSatisfy { $0.items.count == 5 })
    }

    /// 越界列数同样必须被钳制，不能导致除零或空行切片。
    func testGridRowsClampsOutOfRangeColumns() {
        let rows = TVLayout.gridRows(Array(0..<8), columns: 1)
        let clamped = ComicListDisplayPreferences.clampedColumnsPerRow(1)
        XCTAssertEqual(rows.first?.items.count, clamped)
        XCTAssertEqual(rows.flatMap { $0.items }, Array(0..<8))
    }

    // MARK: - 列表身份去重

    /// 同一 `uniqueID` 的重复条目必须拿到不同 `id`，否则 `LazyVGrid` 会跳过槽位。
    func testIndexedComicsGivesDuplicateEntriesDistinctIdentifiers() {
        let comic = Comic(id: "c1", sourceKey: "src", title: "标题", cover: "https://example.invalid/c.jpg")
        let indexed = TVLayout.indexedComics([comic, comic])

        XCTAssertEqual(indexed.count, 2)
        XCTAssertEqual(indexed.map(\.index), [0, 1])
        XCTAssertNotEqual(indexed[0].id, indexed[1].id)
        XCTAssertEqual(Set(indexed.map(\.id)).count, 2)
        XCTAssertEqual(indexed[0].id, comic.uniqueID, "首个条目沿用 uniqueID")
    }

    /// 不同漫画必须保留各自 `uniqueID` 作为 `id`，去重逻辑不得改写无冲突的条目。
    func testIndexedComicsKeepsUniqueIdentifiersForDistinctComics() {
        let first = Comic(id: "c1", sourceKey: "srcA", title: "A", cover: "https://example.invalid/a.jpg")
        let second = Comic(id: "c2", sourceKey: "srcB", title: "B", cover: "https://example.invalid/b.jpg")
        let indexed = TVLayout.indexedComics([first, second])

        XCTAssertEqual(indexed.map(\.id), [first.uniqueID, second.uniqueID])
    }

    /// 空列表必须返回空结果，不得崩溃。
    func testIndexedComicsHandlesEmptyInput() {
        XCTAssertTrue(TVLayout.indexedComics([]).isEmpty)
    }
}
