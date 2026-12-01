import Foundation

/// File-backed `SourceDataPersistence` persisting `${key}.data` JSON files inside the sources directory.
///
/// Mirrors Venera's per-source `${key}.data` persistence while keeping all operations thread-safe
/// and synchronous for JS `loadData`/`saveData`/`loadSetting`/`isLogged` calls.
public final class FileSourceDataPersistence: SourceDataPersistence, @unchecked Sendable {
    public let directoryURL: URL

    private let lock = NSLock()
    private let fileManager = FileManager.default
    private var cache: [String: [String: SendableJSON]] = [:]

    public init(directoryURL: URL) {
        self.directoryURL = directoryURL
    }

    private func dataFileURL(for sourceKey: String) -> URL {
        let sanitized = sourceKey.replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "..", with: "_")
        return directoryURL.appendingPathComponent("\(sanitized).data", isDirectory: false)
    }

    private func ensureLoadedLocked(sourceKey: String) -> [String: SendableJSON] {
        if let cached = cache[sourceKey] {
            return cached
        }
        let url = dataFileURL(for: sourceKey)
        if fileManager.fileExists(atPath: url.path),
           let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode([String: SendableJSON].self, from: data) {
            cache[sourceKey] = decoded
            return decoded
        }
        cache[sourceKey] = [:]
        return [:]
    }

    private func persistLocked(sourceKey: String, map: [String: SendableJSON]) throws {
        if !fileManager.fileExists(atPath: directoryURL.path) {
            try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        }
        let url = dataFileURL(for: sourceKey)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let encoded = try encoder.encode(map)
        try encoded.write(to: url, options: .atomic)
    }

    public func loadData(sourceKey: String, dataKey: String) -> SendableJSON? {
        lock.lock()
        defer { lock.unlock() }
        return ensureLoadedLocked(sourceKey: sourceKey)[dataKey]
    }

    public func saveData(sourceKey: String, dataKey: String, value: SendableJSON) throws {
        lock.lock()
        defer { lock.unlock() }
        var map = ensureLoadedLocked(sourceKey: sourceKey)
        if value.isNull {
            map.removeValue(forKey: dataKey)
        } else {
            map[dataKey] = value
        }
        cache[sourceKey] = map
        try persistLocked(sourceKey: sourceKey, map: map)
    }

    public func deleteData(sourceKey: String, dataKey: String) throws {
        lock.lock()
        defer { lock.unlock() }
        var map = ensureLoadedLocked(sourceKey: sourceKey)
        map.removeValue(forKey: dataKey)
        cache[sourceKey] = map
        try persistLocked(sourceKey: sourceKey, map: map)
    }

    public func loadAllData(sourceKey: String) -> [String: SendableJSON] {
        lock.lock()
        defer { lock.unlock() }
        return ensureLoadedLocked(sourceKey: sourceKey)
    }

    public func saveAllData(sourceKey: String, data: [String: SendableJSON]) throws {
        lock.lock()
        defer { lock.unlock() }
        cache[sourceKey] = data
        try persistLocked(sourceKey: sourceKey, map: data)
    }

    public func removeAllData(sourceKey: String) throws {
        lock.lock()
        defer { lock.unlock() }
        cache.removeValue(forKey: sourceKey)
        let url = dataFileURL(for: sourceKey)
        if fileManager.fileExists(atPath: url.path) {
            try fileManager.removeItem(at: url)
        }
    }

    public func loadSetting(sourceKey: String, settingKey: String) -> SourceSettingValue? {
        lock.lock()
        defer { lock.unlock() }
        let map = ensureLoadedLocked(sourceKey: sourceKey)
        guard case .object(let settings) = map["settings"],
              let raw = settings[settingKey],
              !raw.isNull else {
            return nil
        }
        return raw.toSettingValue()
    }

    public func saveSetting(sourceKey: String, settingKey: String, value: SourceSettingValue) throws {
        lock.lock()
        defer { lock.unlock() }
        var map = ensureLoadedLocked(sourceKey: sourceKey)
        var settings: [String: SendableJSON]
        if case .object(let existing) = map["settings"] {
            settings = existing
        } else {
            settings = [:]
        }
        if case .null = value {
            settings.removeValue(forKey: settingKey)
        } else {
            settings[settingKey] = SendableJSON.fromSettingValue(value)
        }
        map["settings"] = .object(settings)
        cache[sourceKey] = map
        try persistLocked(sourceKey: sourceKey, map: map)
    }

    public func isLoggedIn(sourceKey: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let account = ensureLoadedLocked(sourceKey: sourceKey)["account"] else {
            return false
        }
        return !account.isNull
    }

    public func authState(sourceKey: String) -> AccountAuthState {
        lock.lock()
        defer { lock.unlock() }
        let map = ensureLoadedLocked(sourceKey: sourceKey)
        guard let account = map["account"], !account.isNull else {
            return .loggedOut
        }
        if case .array(let items) = account, let username = items.first?.stringValue {
            return .loggedInWithPassword(username: username)
        }
        if let kind = map["_authKind"]?.stringValue, kind == "webview" {
            return .loggedInWithWebviewSession
        }
        return .loggedInWithCookies
    }

    public func savedPasswordCredentials(sourceKey: String) -> (username: String, password: String)? {
        lock.lock()
        defer { lock.unlock() }
        let map = ensureLoadedLocked(sourceKey: sourceKey)
        guard case .array(let items) = map["account"],
              items.count >= 2,
              let username = items[0].stringValue,
              let password = items[1].stringValue else {
            return nil
        }
        return (username, password)
    }

    public func savePasswordCredentials(sourceKey: String, username: String, password: String) throws {
        lock.lock()
        defer { lock.unlock() }
        var map = ensureLoadedLocked(sourceKey: sourceKey)
        map["account"] = .array([.string(username), .string(password)])
        map.removeValue(forKey: "_authKind")
        cache[sourceKey] = map
        try persistLocked(sourceKey: sourceKey, map: map)
    }

    public func markSessionLoggedIn(sourceKey: String, state: AccountAuthState) throws {
        lock.lock()
        defer { lock.unlock() }
        var map = ensureLoadedLocked(sourceKey: sourceKey)
        switch state {
        case .loggedOut:
            map.removeValue(forKey: "account")
            map.removeValue(forKey: "_authKind")
        case .loggedInWithPassword(let username):
            if map["account"] == nil {
                map["account"] = .array([.string(username), .string("")])
            }
            map.removeValue(forKey: "_authKind")
        case .loggedInWithCookies:
            map["account"] = .string("ok")
            map["_authKind"] = .string("cookies")
        case .loggedInWithWebviewSession:
            map["account"] = .string("ok")
            map["_authKind"] = .string("webview")
        }
        cache[sourceKey] = map
        try persistLocked(sourceKey: sourceKey, map: map)
    }

    public func clearAccount(sourceKey: String) throws {
        lock.lock()
        defer { lock.unlock() }
        var map = ensureLoadedLocked(sourceKey: sourceKey)
        map.removeValue(forKey: "account")
        map.removeValue(forKey: "_authKind")
        map.removeValue(forKey: "_localStorage")
        cache[sourceKey] = map
        try persistLocked(sourceKey: sourceKey, map: map)
    }
}
