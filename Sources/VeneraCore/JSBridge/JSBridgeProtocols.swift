import Foundation

/// JSON-compatible value that safely crosses Swift 6 `Sendable` actor boundaries
/// between JavaScriptCore and native persistence/network layers.
public enum SendableJSON: Hashable, Codable, Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([SendableJSON])
    case object([String: SendableJSON])

    public var isNull: Bool {
        if case .null = self { return true }
        return false
    }

    public var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    public var intValue: Int? {
        switch self {
        case .int(let value):
            return value
        case .double(let value):
            // Keep the historical truncation (`Int(3.7) == 3`) but never trap: a plugin
            // can hand back NaN, ±∞ or a value past ±2^63. `Int(exactly:)` on the
            // truncated value is the tightest check — it rejects non-finite and
            // out-of-range input while still accepting `Int.min` (== -2^63).
            // Out-of-range doubles report "no usable integer" rather than clamping to
            // Int.max, because a clamped value would surface as a bogus count upstream.
            guard value.isFinite else { return nil }
            return Int(exactly: value.rounded(.towardZero))
        default:
            return nil
        }
    }

    public var doubleValue: Double? {
        switch self {
        case .double(let value):
            return value
        case .int(let value):
            return Double(value)
        default:
            return nil
        }
    }

    public var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    public var arrayValue: [SendableJSON]? {
        if case .array(let value) = self { return value }
        return nil
    }

    public var objectValue: [String: SendableJSON]? {
        if case .object(let value) = self { return value }
        return nil
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let bool = try? container.decode(Bool.self) {
            self = .bool(bool)
        } else if let int = try? container.decode(Int.self) {
            self = .int(int)
        } else if let double = try? container.decode(Double.self) {
            self = .double(double)
        } else if let string = try? container.decode(String.self) {
            self = .string(string)
        } else if let array = try? container.decode([SendableJSON].self) {
            self = .array(array)
        } else if let object = try? container.decode([String: SendableJSON].self) {
            self = .object(object)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported JSON value"
            )
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case .bool(let value):
            try container.encode(value)
        case .int(let value):
            try container.encode(value)
        case .double(let value):
            try container.encode(value)
        case .string(let value):
            try container.encode(value)
        case .array(let value):
            try container.encode(value)
        case .object(let value):
            try container.encode(value)
        }
    }

    /// Converts a persisted JSON value into a `SourceSettingValue` if representable.
    public func toSettingValue() -> SourceSettingValue? {
        switch self {
        case .string(let value):
            return .string(value)
        case .bool(let value):
            return .bool(value)
        case .int(let value):
            return .number(Double(value))
        case .double(let value):
            return .number(value)
        case .null:
            return .null
        case .array, .object:
            return nil
        }
    }

    /// Creates a `SendableJSON` from a `SourceSettingValue`.
    public static func fromSettingValue(_ value: SourceSettingValue) -> SendableJSON {
        switch value {
        case .string(let str):
            return .string(str)
        case .bool(let flag):
            return .bool(flag)
        case .number(let num):
            // `Int(exactly:)` rejects NaN, ±∞, fractions and anything outside the
            // Int64 range, so this branch can never trap. Same idiom as `intValue`.
            if let int = Int(exactly: num) {
                return .int(int)
            }
            return .double(num)
        case .null:
            return .null
        }
    }
}

// MARK: - HTTP Transport

/// Request body payload forwarded from JS `Network.*` or `fetch(...)`.
public enum JSHTTPBody: Hashable, Sendable {
    case none
    case data(Data)
    case text(String)
    case json(SendableJSON)
}

/// Normalized HTTP request received from `sendMessage({ method: "http", ... })`.
public struct JSHTTPRequest: Hashable, Sendable {
    public let method: String
    public let url: String
    public let headers: [String: String]
    public let body: JSHTTPBody
    public let expectsBytes: Bool
    public let extra: [String: SendableJSON]

    public init(
        method: String,
        url: String,
        headers: [String: String] = [:],
        body: JSHTTPBody = .none,
        expectsBytes: Bool = false,
        extra: [String: SendableJSON] = [:]
    ) {
        self.method = method
        self.url = url
        self.headers = headers
        self.body = body
        self.expectsBytes = expectsBytes
        self.extra = extra
    }
}

/// Normalized HTTP response returned to `sendMessage({ method: "http", ... })`.
public struct JSHTTPResponse: Hashable, Sendable {
    public let statusCode: Int?
    public let headers: [String: String]
    public let bodyData: Data?
    public let bodyText: String?
    public let error: String?

    public init(
        statusCode: Int? = nil,
        headers: [String: String] = [:],
        bodyData: Data? = nil,
        bodyText: String? = nil,
        error: String? = nil
    ) {
        self.statusCode = statusCode
        self.headers = headers
        self.bodyData = bodyData
        self.bodyText = bodyText
        self.error = error
    }
}

/// Asynchronous HTTP transport abstraction implemented by app networking services (e.g. `URLSession`).
public protocol JSHTTPTransport: Sendable {
    func sendRequest(_ request: JSHTTPRequest) async throws -> JSHTTPResponse
}

/// Fallback HTTP transport used when no network implementation has been injected.
public struct UnconfiguredJSHTTPTransport: JSHTTPTransport {
    public init() {}

    public func sendRequest(_ request: JSHTTPRequest) async throws -> JSHTTPResponse {
        JSHTTPResponse(
            statusCode: nil,
            headers: [:],
            bodyData: nil,
            bodyText: nil,
            error: "No JSHTTPTransport configured for request to \(request.url)"
        )
    }
}

// MARK: - Cookie Transport

/// Synchronous thread-safe cookie storage bridge backing `Network.setCookies/getCookies/deleteCookies`.
public protocol JSCookieTransport: Sendable {
    func setCookies(_ cookies: [StoredCookie], for url: URL)
    func getCookies(for url: URL) -> [StoredCookie]
    func deleteCookies(for url: URL)
}

/// Thread-safe in-memory cookie store used by default or during isolated tests.
public final class InMemoryCookieTransport: JSCookieTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [StoredCookie] = []

    public init() {}

    public func setCookies(_ cookies: [StoredCookie], for url: URL) {
        lock.lock()
        defer { lock.unlock() }
        let host = url.host?.lowercased() ?? ""
        for incoming in cookies {
            let domain = incoming.domain.isEmpty ? host : incoming.domain
            let normalized = StoredCookie(
                name: incoming.name,
                value: incoming.value,
                domain: domain,
                path: incoming.path.isEmpty ? "/" : incoming.path,
                expires: incoming.expires,
                maxAge: incoming.maxAge,
                isSecure: incoming.isSecure,
                isHTTPOnly: incoming.isHTTPOnly
            )
            storage.removeAll {
                $0.name == normalized.name &&
                $0.domain.caseInsensitiveCompare(normalized.domain) == .orderedSame &&
                $0.path == normalized.path
            }
            storage.append(normalized)
        }
    }

    public func getCookies(for url: URL) -> [StoredCookie] {
        lock.lock()
        defer { lock.unlock() }
        let host = (url.host ?? "").lowercased()
        let path = url.path.isEmpty ? "/" : url.path
        let now = Date()
        storage.removeAll { cookie in
            if let expires = cookie.expires, expires < now {
                return true
            }
            return false
        }
        return storage.filter { cookie in
            Self.domainMatches(cookieDomain: cookie.domain.lowercased(), host: host) &&
            Self.pathMatches(cookiePath: cookie.path, requestPath: path)
        }
    }

    public func deleteCookies(for url: URL) {
        lock.lock()
        defer { lock.unlock() }
        let host = (url.host ?? "").lowercased()
        storage.removeAll { cookie in
            Self.domainMatches(cookieDomain: cookie.domain.lowercased(), host: host)
        }
    }

    private static func domainMatches(cookieDomain: String, host: String) -> Bool {
        if cookieDomain.isEmpty || host.isEmpty {
            return cookieDomain == host
        }
        if cookieDomain == host {
            return true
        }
        if cookieDomain.hasPrefix(".") {
            let trimmed = String(cookieDomain.dropFirst())
            return host == trimmed || host.hasSuffix(cookieDomain)
        }
        return host.hasSuffix(".\(cookieDomain)")
    }

    private static func pathMatches(cookiePath: String, requestPath: String) -> Bool {
        if cookiePath.isEmpty || cookiePath == "/" {
            return true
        }
        return requestPath.hasPrefix(cookiePath)
    }
}

// MARK: - Per-Source Data Persistence

/// Synchronous thread-safe persistence backing `ComicSource.loadData/saveData/deleteData/loadSetting/isLogged`
/// and `${key}.data` storage.
public protocol SourceDataPersistence: Sendable {
    func loadData(sourceKey: String, dataKey: String) -> SendableJSON?
    func saveData(sourceKey: String, dataKey: String, value: SendableJSON) throws
    func deleteData(sourceKey: String, dataKey: String) throws

    func loadAllData(sourceKey: String) -> [String: SendableJSON]
    func saveAllData(sourceKey: String, data: [String: SendableJSON]) throws
    func removeAllData(sourceKey: String) throws

    func loadSetting(sourceKey: String, settingKey: String) -> SourceSettingValue?
    func saveSetting(sourceKey: String, settingKey: String, value: SourceSettingValue) throws

    func isLoggedIn(sourceKey: String) -> Bool
    func authState(sourceKey: String) -> AccountAuthState
    func savedPasswordCredentials(sourceKey: String) -> (username: String, password: String)?
    func savePasswordCredentials(sourceKey: String, username: String, password: String) throws
    func markSessionLoggedIn(sourceKey: String, state: AccountAuthState) throws
    func clearAccount(sourceKey: String) throws
}

/// Thread-safe in-memory implementation of `SourceDataPersistence` useful for unit tests.
public final class InMemorySourceDataPersistence: SourceDataPersistence, @unchecked Sendable {
    private let lock = NSLock()
    private var store: [String: [String: SendableJSON]] = [:]

    public init() {}

    public func loadData(sourceKey: String, dataKey: String) -> SendableJSON? {
        lock.lock()
        defer { lock.unlock() }
        return store[sourceKey]?[dataKey]
    }

    public func saveData(sourceKey: String, dataKey: String, value: SendableJSON) throws {
        lock.lock()
        defer { lock.unlock() }
        var sourceMap = store[sourceKey] ?? [:]
        if value.isNull {
            sourceMap.removeValue(forKey: dataKey)
        } else {
            sourceMap[dataKey] = value
        }
        store[sourceKey] = sourceMap
    }

    public func deleteData(sourceKey: String, dataKey: String) throws {
        lock.lock()
        defer { lock.unlock() }
        store[sourceKey]?.removeValue(forKey: dataKey)
    }

    public func loadAllData(sourceKey: String) -> [String: SendableJSON] {
        lock.lock()
        defer { lock.unlock() }
        return store[sourceKey] ?? [:]
    }

    public func saveAllData(sourceKey: String, data: [String: SendableJSON]) throws {
        lock.lock()
        defer { lock.unlock() }
        store[sourceKey] = data
    }

    public func removeAllData(sourceKey: String) throws {
        lock.lock()
        defer { lock.unlock() }
        store.removeValue(forKey: sourceKey)
    }

    public func loadSetting(sourceKey: String, settingKey: String) -> SourceSettingValue? {
        lock.lock()
        defer { lock.unlock() }
        guard case .object(let settings) = store[sourceKey]?["settings"],
              let raw = settings[settingKey],
              !raw.isNull else {
            return nil
        }
        return raw.toSettingValue()
    }

    public func saveSetting(sourceKey: String, settingKey: String, value: SourceSettingValue) throws {
        lock.lock()
        defer { lock.unlock() }
        var sourceMap = store[sourceKey] ?? [:]
        var settings: [String: SendableJSON]
        if case .object(let existing) = sourceMap["settings"] {
            settings = existing
        } else {
            settings = [:]
        }
        if case .null = value {
            settings.removeValue(forKey: settingKey)
        } else {
            settings[settingKey] = SendableJSON.fromSettingValue(value)
        }
        sourceMap["settings"] = .object(settings)
        store[sourceKey] = sourceMap
    }

    public func isLoggedIn(sourceKey: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let account = store[sourceKey]?["account"] else { return false }
        return !account.isNull
    }

    public func authState(sourceKey: String) -> AccountAuthState {
        lock.lock()
        defer { lock.unlock() }
        guard let account = store[sourceKey]?["account"], !account.isNull else {
            return .loggedOut
        }
        if case .array(let items) = account, let username = items.first?.stringValue {
            return .loggedInWithPassword(username: username)
        }
        if let kind = store[sourceKey]?["_authKind"]?.stringValue, kind == "webview" {
            return .loggedInWithWebviewSession
        }
        return .loggedInWithCookies
    }

    public func savedPasswordCredentials(sourceKey: String) -> (username: String, password: String)? {
        lock.lock()
        defer { lock.unlock() }
        guard case .array(let items) = store[sourceKey]?["account"],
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
        var sourceMap = store[sourceKey] ?? [:]
        sourceMap["account"] = .array([.string(username), .string(password)])
        sourceMap.removeValue(forKey: "_authKind")
        store[sourceKey] = sourceMap
    }

    public func markSessionLoggedIn(sourceKey: String, state: AccountAuthState) throws {
        lock.lock()
        defer { lock.unlock() }
        var sourceMap = store[sourceKey] ?? [:]
        switch state {
        case .loggedOut:
            sourceMap.removeValue(forKey: "account")
            sourceMap.removeValue(forKey: "_authKind")
        case .loggedInWithPassword(let username):
            if sourceMap["account"] == nil {
                sourceMap["account"] = .array([.string(username), .string("")])
            }
            sourceMap.removeValue(forKey: "_authKind")
        case .loggedInWithCookies:
            sourceMap["account"] = .string("ok")
            sourceMap["_authKind"] = .string("cookies")
        case .loggedInWithWebviewSession:
            sourceMap["account"] = .string("ok")
            sourceMap["_authKind"] = .string("webview")
        }
        store[sourceKey] = sourceMap
    }

    public func clearAccount(sourceKey: String) throws {
        lock.lock()
        defer { lock.unlock() }
        store[sourceKey]?.removeValue(forKey: "account")
        store[sourceKey]?.removeValue(forKey: "_authKind")
        store[sourceKey]?.removeValue(forKey: "_localStorage")
    }
}

// MARK: - UI & Logging Delegates

/// Button action descriptor passed to `JSUIDelegate.showDialog`.
public struct JSDialogAction: Identifiable, Sendable {
    public let id: String
    public let text: String
    public let style: String
    public let callback: @Sendable () async -> Void

    public init(
        id: String = UUID().uuidString,
        text: String,
        style: String = "text",
        callback: @escaping @Sendable () async -> Void
    ) {
        self.id = id
        self.text = text
        self.style = style
        self.callback = callback
    }
}

/// UI interaction bridge handling `UI.*` calls from JS comic sources.
public protocol JSUIDelegate: Sendable {
    func showMessage(_ message: String)
    func showDialog(title: String, content: String, actions: [JSDialogAction]) async
    func launchURL(_ url: String)
    func showLoading(onCancel: (@Sendable () -> Void)?) -> Int
    func cancelLoading(id: Int)
    func showInputDialog(
        title: String,
        imageURL: String?,
        imageData: Data?,
        validator: (@Sendable (String) async -> String?)?
    ) async -> String?
    func showSelectDialog(title: String, options: [String], initialIndex: Int?) async -> Int?
    func setClipboardText(_ text: String) async
    func getClipboardText() async -> String?
}

/// Default no-op UI delegate used in headless execution or unit tests.
public struct NoOpJSUIDelegate: JSUIDelegate {
    public init() {}

    public func showMessage(_ message: String) {}
    public func showDialog(title: String, content: String, actions: [JSDialogAction]) async {}
    public func launchURL(_ url: String) {}
    public func showLoading(onCancel: (@Sendable () -> Void)?) -> Int { 0 }
    public func cancelLoading(id: Int) {}
    public func showInputDialog(
        title: String,
        imageURL: String?,
        imageData: Data?,
        validator: (@Sendable (String) async -> String?)?
    ) async -> String? { nil }
    public func showSelectDialog(title: String, options: [String], initialIndex: Int?) async -> Int? { nil }
    public func setClipboardText(_ text: String) async {}
    public func getClipboardText() async -> String? { nil }
}

/// Severity level emitted by JS `console.log/warn/error` and `log(...)`.
public enum JSLogLevel: String, Hashable, Codable, Sendable {
    case info
    case warning
    case error
}

/// Console log sink receiving `console.*` output from JS plugins.
public protocol JSLogDelegate: Sendable {
    func log(level: JSLogLevel, title: String, content: String)
}

/// Default stderr/print logger for JS runtime diagnostics.
public struct PrintJSLogDelegate: JSLogDelegate {
    public init() {}

    public func log(level: JSLogLevel, title: String, content: String) {
        print("[\(level.rawValue.uppercased())] [\(title)] \(content)")
    }
}

/// Runtime metadata exposed via `APP.version`, `APP.platform`, and `APP.locale`.
public struct JSRuntimeEnvironment: Sendable {
    public let appVersion: String
    public let platform: String
    public let localeProvider: @Sendable () -> String

    public init(
        appVersion: String = "1.6.0",
        platform: String = Self.defaultPlatform,
        localeProvider: @escaping @Sendable () -> String = Self.defaultLocale
    ) {
        self.appVersion = appVersion
        self.platform = platform
        self.localeProvider = localeProvider
    }

    public static var defaultPlatform: String {
        #if os(tvOS) || os(iOS)
        return "ios"
        #elseif os(macOS)
        return "macos"
        #elseif os(Linux)
        return "linux"
        #else
        return "ios"
        #endif
    }

    public static func defaultLocale() -> String {
        let locale = Locale.current
        let language = locale.language.languageCode?.identifier ?? "en"
        if let region = locale.region?.identifier, !region.isEmpty {
            return "\(language)_\(region)"
        }
        if let script = locale.language.script?.identifier {
            if language == "zh", script == "Hant" {
                return "zh_TW"
            }
            if language == "zh", script == "Hans" {
                return "zh_CN"
            }
        }
        return language == "zh" ? "zh_CN" : "\(language)_US"
    }
}

/// Aggregated native dependencies injected into `JSEngine`.
public struct JSBridgeDependencies: Sendable {
    public let httpTransport: any JSHTTPTransport
    public let cookieTransport: any JSCookieTransport
    public let persistence: any SourceDataPersistence
    public let uiDelegate: any JSUIDelegate
    public let logDelegate: any JSLogDelegate
    public let environment: JSRuntimeEnvironment

    public init(
        httpTransport: any JSHTTPTransport = UnconfiguredJSHTTPTransport(),
        cookieTransport: any JSCookieTransport = InMemoryCookieTransport(),
        persistence: any SourceDataPersistence = InMemorySourceDataPersistence(),
        uiDelegate: any JSUIDelegate = NoOpJSUIDelegate(),
        logDelegate: any JSLogDelegate = PrintJSLogDelegate(),
        environment: JSRuntimeEnvironment = JSRuntimeEnvironment()
    ) {
        self.httpTransport = httpTransport
        self.cookieTransport = cookieTransport
        self.persistence = persistence
        self.uiDelegate = uiDelegate
        self.logDelegate = logDelegate
        self.environment = environment
    }
}
