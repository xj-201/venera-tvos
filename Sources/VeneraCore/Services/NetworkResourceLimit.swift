import Foundation

/// A per-request ceiling on the number of response body bytes `NetworkClient` may
/// materialize before it aborts the transfer.
///
/// The limit is deliberately generous for every preset: Venera comic sources routinely
/// return large chapter JSON, inline base64 thumbnails and full-resolution pages. A budget
/// that is too tight would silently break legitimate sources, so each preset leaves an
/// order-of-magnitude headroom over realistic payloads while still bounding runaway
/// responses (malformed sources, hostile endpoints, infinite streams).
///
/// This is a *download* budget, not a streaming rewrite: on the supported Apple path the
/// bytes are still appended into a single `Data` buffer, but the counter is enforced while
/// the bytes arrive so an over-limit body is never fully allocated.
public struct NetworkResponseBudget: Hashable, Sendable {
    /// Maximum number of body bytes tolerated for this request. Must be >= 1.
    public let maxBytes: Int

    public init(maxBytes: Int) {
        // Clamp instead of precondition/fatalError so callers can never create an
        // unusable (non-positive) budget from dynamic input.
        self.maxBytes = Swift.max(1, maxBytes)
    }

    /// Ordinary JS `Network.*` / `fetch()` requests (chapter lists, search results,
    /// source HTML, API JSON). 32 MiB comfortably exceeds even sources that embed base64
    /// payloads in JSON, while capping accidental multi-gigabyte API responses.
    public static let javascript = NetworkResponseBudget(maxBytes: 32 * 1024 * 1024)

    /// Binary page images fetched through JS `expectsBytes` or `ImageCacheService`.
    /// 64 MiB covers high-resolution comic pages and animated WebP/GIF without false
    /// positives on normal manga sites.
    public static let image = NetworkResponseBudget(maxBytes: 64 * 1024 * 1024)

    /// A single LAN-installed `.js` comic source script. Realistic source files are well
    /// under 1 MiB; 16 MiB gives large headroom for verbose sources with bundled data.
    public static let lanSource = NetworkResponseBudget(maxBytes: 16 * 1024 * 1024)

    /// A LAN-fetched `index.json` source catalog. Catalogs with hundreds of entries stay
    /// far below 16 MiB, so legitimate indexes are never rejected.
    public static let lanIndex = NetworkResponseBudget(maxBytes: 16 * 1024 * 1024)
}
