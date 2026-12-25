import Foundation

/// Typed errors surfaced across the JS runtime, comic source parser, network client,
/// and tvOS application services.
public enum AppError: Error, LocalizedError, Sendable, Equatable, Hashable {
    case initJSNotFound
    case jsInitializationFailed(String)
    case jsException(String)
    case sourceParseError(String)
    case invalidSourceKey(String)
    case duplicateSourceKey(String)
    case unsupportedMinAppVersion(required: String, current: String)
    case invalidResponse(String)
    case networkError(String)
    case httpError(statusCode: Int, message: String?)
    case notLoggedIn(sourceKey: String)
    case loginExpired(sourceKey: String)
    case reLoginFailed(sourceKey: String, reason: String)
    case authenticationFailed(String)
    case invalidCookies(String)
    case unsupportedCapability(sourceKey: String, capability: String)
    case sourceNotFound(String)
    case comicNotFound(String)
    case persistenceError(String)
    /// The local bookshelf exceeded the byte budget reserved in its durable mirror.
    case localBookshelfFull(limitBytes: Int)
    case imageLoadFailed(String)
    case lanCompanionError(String)
    case cancelled
    /// Response body exceeded the configured `NetworkResponseBudget`.
    /// `detail` distinguishes a declared `Content-Length` violation from an
    /// actual accumulated-byte violation so callers can diagnose which check fired.
    case responseTooLarge(url: String, limitBytes: Int, detail: String)
    case unknown(String)

    /// Stable, machine-recognizable token embedded in `responseTooLarge`'s localized
    /// description. The JS transport erases typed errors into `localizedDescription`
    /// strings, so until `JSHTTPResponse` gains a typed field this token is the only
    /// signal a plugin can use to tell a response-limit violation from an ordinary
    /// network error or a user cancellation. Cancellation text never contains it.
    public static let responseLimitMarker = "VENERA_RESPONSE_LIMIT_EXCEEDED"

    /// Returns `true` when the error represents an expired login session that can trigger
    /// automatic `reLogin()` in Venera's `retryZone` flow.
    public var isLoginExpired: Bool {
        switch self {
        case .loginExpired:
            return true
        case .jsException(let message),
             .invalidResponse(let message),
             .networkError(let message),
             .authenticationFailed(let message),
             .unknown(let message):
            return message.localizedCaseInsensitiveContains("login expired")
        case .httpError(_, let message):
            return message?.localizedCaseInsensitiveContains("login expired") ?? false
        default:
            return false
        }
    }

    public var errorDescription: String? {
        switch self {
        case .initJSNotFound:
            return "Could not locate init.js runtime script."
        case .jsInitializationFailed(let reason):
            return "Failed to initialize JavaScript runtime: \(reason)"
        case .jsException(let message):
            return "JavaScript exception: \(message)"
        case .sourceParseError(let message):
            return "Failed to parse comic source: \(message)"
        case .invalidSourceKey(let key):
            return "Invalid comic source key '\(key)'. Keys must match ^[a-zA-Z0-9_]+$."
        case .duplicateSourceKey(let key):
            return "Comic source with key '\(key)' is already loaded."
        case .unsupportedMinAppVersion(let required, let current):
            return "Comic source requires app version \(required), current version is \(current)."
        case .invalidResponse(let message):
            return "Invalid response from comic source: \(message)"
        case .networkError(let message):
            return "Network error: \(message)"
        case .httpError(let statusCode, let message):
            if let message, !message.isEmpty {
                return "HTTP \(statusCode): \(message)"
            }
            return "HTTP error \(statusCode)"
        case .notLoggedIn(let sourceKey):
            return "Account login required for source '\(sourceKey)'."
        case .loginExpired(let sourceKey):
            return "Login expired for source '\(sourceKey)'."
        case .reLoginFailed(let sourceKey, let reason):
            return "Login expired for '\(sourceKey)' and automatic re-login failed: \(reason)"
        case .authenticationFailed(let reason):
            return "Authentication failed: \(reason)"
        case .invalidCookies(let reason):
            return "Invalid cookies: \(reason)"
        case .unsupportedCapability(let sourceKey, let capability):
            return "Source '\(sourceKey)' does not support '\(capability)'."
        case .sourceNotFound(let key):
            return "Comic source '\(key)' was not found."
        case .comicNotFound(let id):
            return "Comic '\(id)' was not found."
        case .persistenceError(let message):
            return "Storage error: \(message)"
        case .localBookshelfFull(let limitBytes):
            return "本地书架已满（上限 \(limitBytes / 1024) KB），请先移除部分收藏后再添加。"
        case .imageLoadFailed(let message):
            return "Failed to load image: \(message)"
        case .lanCompanionError(let message):
            return "LAN companion server error: \(message)"
        case .cancelled:
            return "Operation was cancelled."
        case .responseTooLarge(let url, let limitBytes, let detail):
            return "\(AppError.responseLimitMarker): Response from '\(url)' exceeded the \(limitBytes)-byte limit: \(detail)"
        case .unknown(let message):
            return message
        }
    }

    /// Normalizes a raw JS exception or error message into a structured `AppError`.
    public static func fromJSError(_ message: String, sourceKey: String? = nil) -> AppError {
        if message.localizedCaseInsensitiveContains("login expired"), let sourceKey {
            return .loginExpired(sourceKey: sourceKey)
        }
        return .jsException(message)
    }
}
