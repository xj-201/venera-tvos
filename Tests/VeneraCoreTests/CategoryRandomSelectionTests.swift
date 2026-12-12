import XCTest
@testable import VeneraCore

/// Regression tests for WP-05: a `.random` category section must render one stable
/// selection within a render (and across ordinary redraws / focus moves), changing
/// only on an explicit refresh-token bump or a genuine input change.
///
/// These tests would fail against `CategoryPart.displayedItems()` because that
/// method calls `shuffled()` on every invocation.
final class CategoryRandomSelectionTests: XCTestCase {

    private func makeItems(count: Int, labelPrefix: String = "标签") -> [CategoryItem] {
        (0..<count).map { index in
            CategoryItem(
                label: "\(labelPrefix)\(index)",
                target: PageJumpTarget(
                    sourceKey: "source_a",
                    action: .category,
                    category: "category-\(index)"
                ),
                id: "item-\(index)"
            )
        }
    }

    private func select(
        _ items: [CategoryItem],
        sourceKey: String = "source_a",
        partIndex: Int = 0,
        refreshToken: Int = 0,
        randomNumber: Int? = 4
    ) -> [CategoryItem] {
        CategoryRandomSelection.stableItems(
            from: items,
            sourceKey: sourceKey,
            partIndex: partIndex,
            refreshToken: refreshToken,
            randomNumber: randomNumber
        )
    }

    // MARK: - Determinism

    func testSameInputProducesIdenticalResultAcrossRepeatedCalls() {
        let items = makeItems(count: 12)

        let results = (0..<32).map { _ in select(items) }

        XCTAssertEqual(Set(results.map { $0.map(\.id) }).count, 1,
                       "同一组输入必须始终返回同一批、同一顺序的项")
    }

    func testDifferentSourceAndPartProduceDifferentSelection() {
        let items = makeItems(count: 12)
        let base = select(items, sourceKey: "source_a", partIndex: 0)

        let otherSource = select(items, sourceKey: "source_b", partIndex: 0)
        let otherPart = select(items, sourceKey: "source_a", partIndex: 1)

        XCTAssertNotEqual(base.map(\.id), otherSource.map(\.id))
        XCTAssertNotEqual(base.map(\.id), otherPart.map(\.id))
    }

    // MARK: - Refresh token

    func testRefreshTokenChangeProducesDifferentSelection() {
        let items = makeItems(count: 12)

        let results = (0..<8).map { select(items, refreshToken: $0).map(\.id) }

        XCTAssertGreaterThan(Set(results).count, 1,
                             "换一批递增 refreshToken 后应当产生新的切片")
    }

    func testUnchangedRefreshTokenKeepsSelectionStable() {
        let items = makeItems(count: 12)
        let first = select(items, refreshToken: 3)
        let second = select(items, refreshToken: 3)
        XCTAssertEqual(first.map(\.id), second.map(\.id))
    }

    // MARK: - Input identity

    func testIdentityKeyReflectsCountOrderAndContent() {
        let items = makeItems(count: 4)
        let identity = CategoryRandomSelection.identityKey(for: items)

        XCTAssertEqual(identity, CategoryRandomSelection.identityKey(for: makeItems(count: 4)))
        XCTAssertNotEqual(identity, CategoryRandomSelection.identityKey(for: makeItems(count: 5)))
        XCTAssertNotEqual(identity, CategoryRandomSelection.identityKey(for: Array(items.reversed())))
        XCTAssertNotEqual(identity, CategoryRandomSelection.identityKey(for: makeItems(count: 4, labelPrefix: "其他")))
    }

    func testInputOrderChangeRecomputesSelection() {
        let items = makeItems(count: 12)
        let reordered = Array(items.reversed())

        XCTAssertNotEqual(select(items, randomNumber: 4).map(\.id),
                          select(reordered, randomNumber: 4).map(\.id))
    }

    func testInputContentChangeRecomputesSelection() {
        let items = makeItems(count: 12)
        let relabeled = items.map { item in
            CategoryItem(label: "新\(item.label)", target: item.target, id: item.id)
        }

        XCTAssertNotEqual(CategoryRandomSelection.identityKey(for: items),
                          CategoryRandomSelection.identityKey(for: relabeled))
        XCTAssertNotEqual(select(items, randomNumber: 4).map(\.id),
                          select(relabeled, randomNumber: 4).map(\.id))
    }

    // MARK: - Boundaries

    func testEmptyItemsReturnsEmpty() {
        XCTAssertTrue(select([], randomNumber: 4).isEmpty)
        XCTAssertTrue(select([], randomNumber: nil).isEmpty)
    }

    func testSingleElementReturnsThatElement() {
        let items = makeItems(count: 1)
        XCTAssertEqual(select(items, randomNumber: 1).map(\.id), items.map(\.id))
        XCTAssertEqual(select(items, randomNumber: 99).map(\.id), items.map(\.id))
    }

    func testRandomNumberGreaterThanOrEqualCountReturnsAllItems() {
        let items = makeItems(count: 5)
        XCTAssertEqual(select(items, randomNumber: 5).map(\.id), items.map(\.id))
        XCTAssertEqual(select(items, randomNumber: 10).map(\.id), items.map(\.id))
        XCTAssertEqual(select(items, randomNumber: nil).map(\.id), items.map(\.id))
    }

    func testNonPositiveRandomNumberReturnsAllItems() {
        let items = makeItems(count: 6)
        XCTAssertEqual(select(items, randomNumber: 0).map(\.id), items.map(\.id))
        XCTAssertEqual(select(items, randomNumber: -3).map(\.id), items.map(\.id))
    }

    // MARK: - Membership & uniqueness

    func testReturnedItemsBelongToInputAndHaveNoDuplicates() {
        let items = makeItems(count: 20)
        let allowedIDs = Set(items.map(\.id))

        for token in 0..<12 {
            let selected = select(items, refreshToken: token, randomNumber: 7)
            XCTAssertEqual(selected.count, 7)
            XCTAssertTrue(selected.allSatisfy { allowedIDs.contains($0.id) },
                          "返回项必须全部来自输入集合")
            XCTAssertEqual(Set(selected.map(\.id)).count, selected.count,
                           "返回项不得重复")
        }
    }
}
