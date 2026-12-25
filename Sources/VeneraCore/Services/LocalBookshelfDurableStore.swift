import Foundation

/// Durable mirror for the local bookshelf, used to survive tvOS cache purges.
///
/// tvOS guarantees only 500 KB of persistent local storage (`UserDefaults`); everything under
/// `Library/Caches` may be deleted by the system at any time. The local bookshelf therefore
/// mirrors a compact copy of every source folder into `UserDefaults`.
public protocol LocalBookshelfDurableStore: Sendable {
    /// Compact folder payloads currently known to the mirror, keyed by `sourceKey`.
    func loadFolderPayloads() -> [String: Data]

    /// Stores one source folder's compact payload, or removes it when `data` is `nil`.
    func setFolderPayload(_ data: Data?, forSourceKey sourceKey: String)
}

/// `UserDefaults`-backed mirror.
///
/// Each source folder lives under `venera.localBookshelf.v1.<sourceKey>` in one `UserDefaults`
/// domain. On tvOS that domain shares the 500 KB persistent-storage allowance with the app's
/// other preferences, so `LocalBookshelfStore` keeps the mirror within its own smaller budget.
public struct UserDefaultsDurableStore: LocalBookshelfDurableStore {
    /// Key prefix used for every folder payload; kept stable across releases.
    public static let keyPrefix = "venera.localBookshelf.v1."

    /// Suite name used for the mirror; `nil` targets `UserDefaults.standard`.
    private let suiteName: String?

    public init(suiteName: String? = nil) {
        self.suiteName = suiteName
    }

    private var defaults: UserDefaults {
        if let suiteName, let suite = UserDefaults(suiteName: suiteName) {
            return suite
        }
        return .standard
    }

    public func loadFolderPayloads() -> [String: Data] {
        var payloads: [String: Data] = [:]
        for (key, value) in defaults.dictionaryRepresentation() where key.hasPrefix(Self.keyPrefix) {
            guard let data = value as? Data else { continue }
            payloads[String(key.dropFirst(Self.keyPrefix.count))] = data
        }
        return payloads
    }

    public func setFolderPayload(_ data: Data?, forSourceKey sourceKey: String) {
        let key = Self.keyPrefix + sourceKey
        if let data {
            defaults.set(data, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
}
