import Foundation

/// Deterministic, single-source-of-truth selection for `.random` category sections.
///
/// The previous implementation relied on `CategoryPart.displayedItems()`, which calls
/// `shuffled()` on every invocation. Because a tvOS `body` reads the same section three
/// times (section content, `orderedRows` emptiness, `preferredItem`), each read produced
/// a different slice and the preferred focus item could point at a tag that was not
/// rendered at all.
///
/// This helper makes the selection a pure function of:
/// `(sourceKey, partIndex, refreshToken, inputItemsIdentity)`. Repeated calls with the
/// same inputs return the identical array; only an explicit refresh-token bump (the
/// "换一批" action) or a genuine input change alters the result. It intentionally
/// depends on no SwiftUI state and imports only Foundation so it can be unit-tested.
public enum CategoryRandomSelection {

    /// Stable, order-sensitive identity of an item set.
    ///
    /// Uses length-prefixed fields so labels containing separators cannot collide.
    /// A change in count, order, or content produces a different key.
    public static func identityKey(for items: [CategoryItem]) -> String {
        var key = ""
        key.reserveCapacity(items.count * 24)
        for item in items {
            let id = item.id
            let label = item.label
            key += "\(id.utf8.count):\(id)\(label.utf8.count):\(label)|"
        }
        return key
    }

    /// Returns the items to render for a random category section.
    ///
    /// - Parameters:
    ///   - items: Full candidate items declared by the source part.
    ///   - sourceKey: Source identifier; part indices are only unique within a source.
    ///   - partIndex: Index of the part inside the category page.
    ///   - refreshToken: Incremented only by the "换一批" button.
    ///   - randomNumber: Desired slice size. Non-positive or `>= items.count` returns all
    ///     items in their original order, matching `CategoryPart.displayedItems()`.
    /// - Returns: A deterministic, duplicate-free subset of `items`.
    public static func stableItems(
        from items: [CategoryItem],
        sourceKey: String,
        partIndex: Int,
        refreshToken: Int,
        randomNumber: Int?
    ) -> [CategoryItem] {
        guard let randomNumber, randomNumber > 0, randomNumber < items.count else {
            return items
        }

        let identity = identityKey(for: items)
        let seedText = "\(sourceKey)\u{1F}\(partIndex)\u{1F}\(refreshToken)\u{1F}\(identity)"
        var generator = SplitMix64(seed: fnv1a64(seedText))

        var pool = items
        for destination in 0..<randomNumber {
            let remaining = items.count - destination
            let offset = Int(generator.next() % UInt64(remaining))
            pool.swapAt(destination, destination + offset)
        }
        return Array(pool.prefix(randomNumber))
    }

    // MARK: - Deterministic primitives

    /// FNV-1a 64-bit. Unlike `String.hashValue`, this is stable across processes, so a
    /// selection computed in one render is identical to one recomputed later.
    private static func fnv1a64(_ text: String) -> UInt64 {
        var hash: UInt64 = 0xCBF29CE484222325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x100000001B3
        }
        return hash
    }

    /// SplitMix64: small, fast, well-distributed PRNG with an explicit seed.
    private struct SplitMix64 {
        private var state: UInt64

        init(seed: UInt64) {
            state = seed
        }

        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var value = state
            value = (value ^ (value >> 30)) &* 0xBF58476D1CE4E5B9
            value = (value ^ (value >> 27)) &* 0x94D049BB133111EB
            return value ^ (value >> 31)
        }
    }
}
