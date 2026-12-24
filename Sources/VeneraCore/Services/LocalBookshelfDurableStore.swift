import Foundation

/// Durable mirror for the local bookshelf, used to survive tvOS cache purges.
///
/// tvOS guarantees only 500 KB of persistent local storage (`UserDefaults`); everything under
/// `Library/Caches` may be deleted by the system at any time. The local bookshelf therefore
/// mirrors a compact copy of every source folder into durable storage.
public protocol LocalBookshelfDurableStore: Sendable {
    /// Compact folder payloads currently known to the mirror, keyed by `sourceKey`.
    func loadFolderPayloads() -> [String: Data]

    /// Stores one source folder's compact payload, or removes it when `data` is `nil`.
    func setFolderPayload(_ data: Data?, forSourceKey sourceKey: String)
}

#if canImport(Darwin)
/// `NSUbiquitousKeyValueStore`-backed mirror (1 MB per app, survives cache purges and reinstalls).
///
/// Without the iCloud Key-Value Storage entitlement, or while the device is signed out of iCloud,
/// reads return nothing and writes are ignored, so the local bookshelf degrades to its cache file.
public struct ICloudKeyValueDurableStore: LocalBookshelfDurableStore {
    private static let keyPrefix = "venera.localBookshelf.v1."

    private var store: NSUbiquitousKeyValueStore { .default }

    public init() {}

    public func loadFolderPayloads() -> [String: Data] {
        _ = store.synchronize()
        var payloads: [String: Data] = [:]
        for (key, value) in store.dictionaryRepresentation() where key.hasPrefix(Self.keyPrefix) {
            guard let data = value as? Data else { continue }
            payloads[String(key.dropFirst(Self.keyPrefix.count))] = data
        }
        return payloads
    }

    public func setFolderPayload(_ data: Data?, forSourceKey sourceKey: String) {
        let key = Self.keyPrefix + sourceKey
        if let data {
            store.set(data, forKey: key)
        } else {
            store.removeObject(forKey: key)
        }
        _ = store.synchronize()
    }
}
#endif

/// Durable mirror used by shipping builds; `nil` when the platform has no durable store.
public enum LocalBookshelfDurableStoreFactory {
    public static var platformDefault: (any LocalBookshelfDurableStore)? {
        #if canImport(Darwin)
        return ICloudKeyValueDurableStore()
        #else
        return nil
        #endif
    }
}
