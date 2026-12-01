import Foundation

/// Authentication mechanisms supported by a comic source on tvOS.
public enum AccountLoginMethod: String, Hashable, Codable, Sendable {
    case password
    case cookies
    /// Replaces in-app WebView login on tvOS using the LAN QR companion webpage.
    case webviewCompanion
}

/// Parsed `ComicSource.account` capability descriptor.
public struct AccountConfigDescriptor: Hashable, Codable, Sendable {
    public let sourceKey: String
    public let supportsPasswordLogin: Bool
    public let loginWebsite: String?
    public let registerWebsite: String?
    public let cookieFields: [String]?
    public let supportsCookieValidation: Bool
    public let supportsLogout: Bool
    public let hasWebviewLoginSuccessHook: Bool

    public init(
        sourceKey: String,
        supportsPasswordLogin: Bool = false,
        loginWebsite: String? = nil,
        registerWebsite: String? = nil,
        cookieFields: [String]? = nil,
        supportsCookieValidation: Bool = false,
        supportsLogout: Bool = false,
        hasWebviewLoginSuccessHook: Bool = false
    ) {
        self.sourceKey = sourceKey
        self.supportsPasswordLogin = supportsPasswordLogin
        self.loginWebsite = loginWebsite
        self.registerWebsite = registerWebsite
        self.cookieFields = cookieFields
        self.supportsCookieValidation = supportsCookieValidation
        self.supportsLogout = supportsLogout
        self.hasWebviewLoginSuccessHook = hasWebviewLoginSuccessHook
    }

    public var supportedLoginMethods: [AccountLoginMethod] {
        var methods: [AccountLoginMethod] = []
        if supportsPasswordLogin {
            methods.append(.password)
        }
        if supportsCookieValidation, let cookieFields, !cookieFields.isEmpty {
            methods.append(.cookies)
        }
        if loginWebsite != nil {
            methods.append(.webviewCompanion)
        }
        return methods
    }
}

/// Current authentication state persisted for a comic source.
public enum AccountAuthState: Hashable, Codable, Sendable {
    case loggedOut
    case loggedInWithPassword(username: String)
    case loggedInWithCookies
    case loggedInWithWebviewSession

    public var isLoggedIn: Bool {
        if case .loggedOut = self {
            return false
        }
        return true
    }
}

/// Serialized HTTP cookie shared between `CookieStore`, `JSBridge`, and LAN QR session imports.
public struct StoredCookie: Identifiable, Hashable, Codable, Sendable {
    public var id: String { "\(domain)|\(path)|\(name)" }

    public let name: String
    public let value: String
    public let domain: String
    public let path: String
    public let expires: Date?
    public let maxAge: Int?
    public let isSecure: Bool
    public let isHTTPOnly: Bool

    public var isSession: Bool {
        expires == nil && maxAge == nil
    }

    public init(
        name: String,
        value: String,
        domain: String,
        path: String = "/",
        expires: Date? = nil,
        maxAge: Int? = nil,
        isSecure: Bool = false,
        isHTTPOnly: Bool = false
    ) {
        self.name = name
        self.value = value
        self.domain = domain
        self.path = path
        self.expires = expires
        self.maxAge = maxAge
        self.isSecure = isSecure
        self.isHTTPOnly = isHTTPOnly
    }
}

/// Live state of the tvOS LAN QR companion HTTP server (`NWListener` + `CIQRCodeGenerator`).
public struct LANCompanionSessionInfo: Hashable, Codable, Sendable {
    public let urlString: String
    public let token: String
    public let port: UInt16
    public let targetSourceKey: String?
    public let isRunning: Bool
    public let lastEventMessage: String?

    public init(
        urlString: String,
        token: String,
        port: UInt16,
        targetSourceKey: String? = nil,
        isRunning: Bool = true,
        lastEventMessage: String? = nil
    ) {
        self.urlString = urlString
        self.token = token
        self.port = port
        self.targetSourceKey = targetSourceKey
        self.isRunning = isRunning
        self.lastEventMessage = lastEventMessage
    }
}

/// Cookie and `localStorage` payload submitted from a mobile browser via the LAN companion page.
public struct WebviewSessionImportPayload: Hashable, Codable, Sendable {
    public let sourceKey: String
    public let targetURL: String?
    public let cookies: [StoredCookie]
    public let rawCookieHeader: String?
    public let localStorage: [String: String]

    public init(
        sourceKey: String,
        targetURL: String? = nil,
        cookies: [StoredCookie] = [],
        rawCookieHeader: String? = nil,
        localStorage: [String: String] = [:]
    ) {
        self.sourceKey = sourceKey
        self.targetURL = targetURL
        self.cookies = cookies
        self.rawCookieHeader = rawCookieHeader
        self.localStorage = localStorage
    }
}
