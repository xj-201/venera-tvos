import Foundation
#if canImport(CoreFoundation)
import CoreFoundation
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// `URLSession`-backed asynchronous HTTP client conforming to `JSHTTPTransport`.
///
/// Supports optional app-level HTTP/HTTPS/SOCKS5 proxying (`connectionProxyDictionary`) with
/// per-comic-source overrides (`followGlobal` / `direct` / `proxied`), injects and persists
/// cookies via `CookieStore`, and supports binary image fetching for `ImageCacheService`.
public final class NetworkClient: JSHTTPTransport, Sendable {
    public static let defaultUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/128.0.0.0 Safari/537.36"

    public let cookieStore: CookieStore
    private let directSession: URLSession
    private let delegate: RedirectCookieDelegate
    private let proxyStore: LockedProxySessionStore

    public init(
        cookieStore: CookieStore = CookieStore(),
        configuration: URLSessionConfiguration = .ephemeral,
        timeoutInterval: TimeInterval = 30
    ) {
        self.cookieStore = cookieStore
        let config = (configuration.copy() as? URLSessionConfiguration) ?? .ephemeral
        config.timeoutIntervalForRequest = timeoutInterval
        config.timeoutIntervalForResource = max(timeoutInterval * 2, 60)
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil

        let redirectDelegate = RedirectCookieDelegate(cookieStore: cookieStore)
        self.delegate = redirectDelegate
        self.directSession = URLSession(configuration: config, delegate: redirectDelegate, delegateQueue: nil)
        self.proxyStore = LockedProxySessionStore(baseConfiguration: config, delegate: redirectDelegate)
    }

    deinit {
        directSession.invalidateAndCancel()
        proxyStore.invalidateAll()
    }

    // MARK: - App-Level Proxy Configuration

    public func configureProxy(
        globalConfig: GlobalProxyConfiguration,
        perSourcePolicies: [String: SourceProxyPolicy] = [:]
    ) {
        proxyStore.configure(globalConfig: globalConfig, perSourcePolicies: perSourcePolicies)
    }

    public func shouldUseProxy(for sourceKey: String? = nil) -> Bool {
        proxyStore.shouldUseProxy(for: sourceKey)
    }

    /// Builds `URLSessionConfiguration.connectionProxyDictionary` entries for `config`,
    /// or `nil` when `config` does not have a valid host and port.
    public static func buildConnectionProxyDictionary(from config: GlobalProxyConfiguration) -> [String: Any]? {
        guard config.isValidEndpoint else { return nil }
        let host = config.trimmedHost
        let port = config.port
        switch config.type {
        case .http:
            var dict: [String: Any] = [
                "HTTPEnable": 1,
                "HTTPProxy": host,
                "HTTPPort": port,
                "HTTPSEnable": 1,
                "HTTPSProxy": host,
                "HTTPSPort": port
            ]
            if let user = config.trimmedUsername {
                dict["HTTPUser"] = user
                dict["HTTPPassword"] = config.password ?? ""
            }
            return dict
        case .socks5:
            var dict: [String: Any] = [
                "SOCKSEnable": 1,
                "SOCKSProxy": host,
                "SOCKSPort": port
            ]
            if let user = config.trimmedUsername {
                dict["SOCKSUser"] = user
                dict["SOCKSPassword"] = config.password ?? ""
            }
            return dict
        }
    }

    // MARK: - JSHTTPTransport

    public func sendRequest(_ request: JSHTTPRequest) async throws -> JSHTTPResponse {
        do {
            let urlRequest = try buildURLRequest(
                method: request.method,
                rawURL: request.url,
                headers: request.headers,
                body: request.body,
                extra: request.extra
            )

            let sourceKey = request.extra["__veneraSourceKey"]?.stringValue
            let activeSession = proxyStore.session(forSourceKey: sourceKey) ?? directSession
            let (data, urlResponse) = try await activeSession.data(for: urlRequest)
            guard let httpResponse = urlResponse as? HTTPURLResponse else {
                return JSHTTPResponse(
                    statusCode: nil,
                    headers: [:],
                    bodyData: request.expectsBytes ? data : nil,
                    bodyText: request.expectsBytes ? nil : Self.decodeText(data: data, encodingName: nil),
                    error: nil
                )
            }

            if let responseURL = httpResponse.url ?? urlRequest.url {
                cookieStore.saveFromHTTPResponse(httpResponse, for: responseURL)
            }

            let responseHeaders = Self.extractHeaders(from: httpResponse)
            if request.expectsBytes {
                return JSHTTPResponse(
                    statusCode: httpResponse.statusCode,
                    headers: responseHeaders,
                    bodyData: data,
                    bodyText: nil,
                    error: nil
                )
            }

            let text = Self.decodeText(data: data, encodingName: httpResponse.textEncodingName)
            return JSHTTPResponse(
                statusCode: httpResponse.statusCode,
                headers: responseHeaders,
                bodyData: data,
                bodyText: text,
                error: nil
            )
        } catch is CancellationError {
            return JSHTTPResponse(error: AppError.cancelled.localizedDescription)
        } catch let urlError as URLError where urlError.code == .cancelled {
            return JSHTTPResponse(error: AppError.cancelled.localizedDescription)
        } catch {
            return JSHTTPResponse(error: error.localizedDescription)
        }
    }

    // MARK: - Direct Binary / Image Fetching

    /// Downloads raw response bytes using system networking and persisted `CookieStore` cookies.
    public func fetchData(
        url rawURL: String,
        method: String = "GET",
        headers: [String: String] = [:],
        bodyData: Data? = nil,
        bodyString: String? = nil,
        sourceKey: String? = nil
    ) async throws -> (data: Data, statusCode: Int, headers: [String: String]) {
        let body: JSHTTPBody
        if let bodyData {
            body = .data(bodyData)
        } else if let bodyString {
            body = .text(bodyString)
        } else {
            body = .none
        }

        let urlRequest = try buildURLRequest(
            method: method,
            rawURL: rawURL,
            headers: headers,
            body: body,
            extra: [:]
        )

        let activeSession = proxyStore.session(forSourceKey: sourceKey) ?? directSession
        let (data, urlResponse) = try await activeSession.data(for: urlRequest)
        guard let httpResponse = urlResponse as? HTTPURLResponse else {
            throw AppError.invalidResponse("Non-HTTP response for \(rawURL)")
        }

        if let responseURL = httpResponse.url ?? urlRequest.url {
            cookieStore.saveFromHTTPResponse(httpResponse, for: responseURL)
        }

        return (
            data: data,
            statusCode: httpResponse.statusCode,
            headers: Self.extractHeaders(from: httpResponse)
        )
    }

    // MARK: - Request & Response Helpers

    private func buildURLRequest(
        method: String,
        rawURL: String,
        headers: [String: String],
        body: JSHTTPBody,
        extra: [String: SendableJSON]
    ) throws -> URLRequest {
        let normalizedURLString = Self.normalizeURLString(rawURL)
        guard let url = URL(string: normalizedURLString) else {
            throw AppError.networkError("Invalid URL: \(rawURL)")
        }

        var urlRequest = URLRequest(url: url)
        let upperMethod = method.uppercased()
        urlRequest.httpMethod = upperMethod
        urlRequest.httpShouldHandleCookies = false

        if let timeoutSeconds = extra["timeout"]?.doubleValue, timeoutSeconds > 0 {
            urlRequest.timeoutInterval = timeoutSeconds
        }

        var finalHeaders: [String: String] = [:]
        var hasUserAgent = false
        var hasContentType = false
        var existingCookieHeader: String?

        for (key, value) in headers {
            let lower = key.lowercased()
            if lower == "http_client" || lower == "x-venera-source-key" {
                continue
            }
            if lower == "user-agent" {
                hasUserAgent = true
            } else if lower == "content-type" {
                hasContentType = true
            } else if lower == "cookie" {
                existingCookieHeader = value
                continue
            }
            finalHeaders[key] = value
        }

        if !hasUserAgent {
            finalHeaders["User-Agent"] = Self.defaultUserAgent
        }

        let storedCookieHeader = cookieStore.cookieHeader(for: url)
        if !storedCookieHeader.isEmpty || !(existingCookieHeader ?? "").isEmpty {
            let parts = [existingCookieHeader, storedCookieHeader]
                .compactMap { $0 }
                .filter { !$0.isEmpty }
            finalHeaders["Cookie"] = parts.joined(separator: "; ")
        }

        if upperMethod != "GET" && upperMethod != "HEAD" {
            switch body {
            case .none:
                break
            case .data(let data):
                urlRequest.httpBody = data
            case .text(let text):
                urlRequest.httpBody = Data(text.utf8)
            case .json(let json):
                let encoder = JSONEncoder()
                urlRequest.httpBody = try encoder.encode(json)
                if !hasContentType {
                    finalHeaders["Content-Type"] = "application/json"
                }
            }
        }

        for (key, value) in finalHeaders {
            urlRequest.setValue(value, forHTTPHeaderField: key)
        }

        return urlRequest
    }

    private static func normalizeURLString(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("//") {
            return "https:\(trimmed)"
        }
        return trimmed
    }

    private static func extractHeaders(from response: HTTPURLResponse) -> [String: String] {
        var result: [String: String] = [:]
        for (rawKey, rawValue) in response.allHeaderFields {
            let key = String(describing: rawKey).lowercased()
            let value = String(describing: rawValue)
            result[key] = value
        }
        return result
    }

    private static func decodeText(data: Data, encodingName: String?) -> String {
        if data.isEmpty {
            return ""
        }
        if let encodingName {
            let cfEncoding = CFStringConvertIANACharSetNameToEncoding(encodingName as CFString)
            if cfEncoding != kCFStringEncodingInvalidId {
                let nsEncoding = CFStringConvertEncodingToNSStringEncoding(cfEncoding)
                if let decoded = String(data: data, encoding: String.Encoding(rawValue: nsEncoding)) {
                    return decoded
                }
            }
        }
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8
        }
        return String(decoding: data, as: UTF8.self)
    }
}

private final class LockedProxySessionStore: @unchecked Sendable {
    private let lock = NSLock()
    private let baseConfiguration: URLSessionConfiguration
    private let delegate: RedirectCookieDelegate

    private var globalConfig = GlobalProxyConfiguration()
    private var sourcePolicies: [String: SourceProxyPolicy] = [:]
    private var proxiedSession: URLSession?

    init(baseConfiguration: URLSessionConfiguration, delegate: RedirectCookieDelegate) {
        self.baseConfiguration = (baseConfiguration.copy() as? URLSessionConfiguration) ?? .ephemeral
        self.delegate = delegate
    }

    func configure(
        globalConfig: GlobalProxyConfiguration,
        perSourcePolicies: [String: SourceProxyPolicy]
    ) {
        var sessionToInvalidate: URLSession?
        lock.lock()
        let configChanged = self.globalConfig != globalConfig
        self.globalConfig = globalConfig
        self.sourcePolicies = perSourcePolicies
        if configChanged {
            sessionToInvalidate = self.proxiedSession
            if globalConfig.isValidEndpoint,
               let proxyDict = NetworkClient.buildConnectionProxyDictionary(from: globalConfig) {
                let config = (baseConfiguration.copy() as? URLSessionConfiguration) ?? .ephemeral
                #if !canImport(FoundationNetworking)
                config.connectionProxyDictionary = proxyDict
                #else
                _ = proxyDict
                #endif
                self.proxiedSession = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
            } else {
                self.proxiedSession = nil
            }
        }
        lock.unlock()

        delegate.updateProxyCredentials(
            username: globalConfig.trimmedUsername,
            password: globalConfig.password
        )
        sessionToInvalidate?.finishTasksAndInvalidate()
    }

    func shouldUseProxy(for sourceKey: String?) -> Bool {
        lock.lock()
        let config = globalConfig
        let policies = sourcePolicies
        lock.unlock()

        guard config.isValidEndpoint else { return false }
        if let rawKey = sourceKey?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawKey.isEmpty {
            let policy = policies[rawKey] ?? .followGlobal
            switch policy {
            case .followGlobal:
                return config.isEnabled
            case .direct:
                return false
            case .proxied:
                return true
            }
        }
        return config.isEnabled
    }

    func session(forSourceKey sourceKey: String?) -> URLSession? {
        lock.lock()
        let config = globalConfig
        let policies = sourcePolicies
        let activeProxied = proxiedSession
        lock.unlock()

        guard config.isValidEndpoint else { return nil }
        let useProxy: Bool
        if let rawKey = sourceKey?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawKey.isEmpty {
            switch policies[rawKey] ?? .followGlobal {
            case .followGlobal:
                useProxy = config.isEnabled
            case .direct:
                useProxy = false
            case .proxied:
                useProxy = true
            }
        } else {
            useProxy = config.isEnabled
        }
        return useProxy ? activeProxied : nil
    }

    func invalidateAll() {
        lock.lock()
        let session = proxiedSession
        proxiedSession = nil
        lock.unlock()
        session?.invalidateAndCancel()
    }
}

private final class RedirectCookieDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let cookieStore: CookieStore
    private let credentialsLock = NSLock()
    private var proxyUsername: String?
    private var proxyPassword: String?

    init(cookieStore: CookieStore) {
        self.cookieStore = cookieStore
    }

    func updateProxyCredentials(username: String?, password: String?) {
        credentialsLock.lock()
        proxyUsername = username
        proxyPassword = password
        credentialsLock.unlock()
    }

    private func currentProxyCredentials() -> (user: String, password: String)? {
        credentialsLock.lock()
        defer { credentialsLock.unlock() }
        guard let user = proxyUsername, !user.isEmpty else { return nil }
        return (user, proxyPassword ?? "")
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        if challenge.protectionSpace.isProxy(),
           challenge.previousFailureCount == 0,
           let creds = currentProxyCredentials() {
            completionHandler(
                .useCredential,
                URLCredential(user: creds.user, password: creds.password, persistence: .forSession)
            )
            return
        }
        completionHandler(.performDefaultHandling, nil)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        if let currentURL = response.url ?? task.currentRequest?.url {
            cookieStore.saveFromHTTPResponse(response, for: currentURL)
        }

        var updatedRequest = request
        updatedRequest.httpShouldHandleCookies = false
        if let targetURL = request.url {
            let cookieHeader = cookieStore.cookieHeader(for: targetURL)
            if !cookieHeader.isEmpty {
                updatedRequest.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
            } else {
                updatedRequest.setValue(nil, forHTTPHeaderField: "Cookie")
            }
        }
        completionHandler(updatedRequest)
    }
}
