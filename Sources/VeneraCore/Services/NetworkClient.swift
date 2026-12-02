import Foundation
#if canImport(CoreFoundation)
import CoreFoundation
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// `URLSession`-backed asynchronous HTTP client conforming to `JSHTTPTransport`.
///
/// Uses the tvOS system/router network stack directly (no custom proxy or DNS override),
/// injects and persists cookies via `CookieStore`, and supports binary image fetching
/// for `ImageCacheService`.
public final class NetworkClient: JSHTTPTransport, Sendable {
    public static let defaultUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/128.0.0.0 Safari/537.36"

    public let cookieStore: CookieStore
    private let session: URLSession
    private let delegate: RedirectCookieDelegate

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
        self.session = URLSession(configuration: config, delegate: redirectDelegate, delegateQueue: nil)
    }

    deinit {
        session.invalidateAndCancel()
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

            let (data, urlResponse) = try await session.data(for: urlRequest)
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
        bodyString: String? = nil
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

        let (data, urlResponse) = try await session.data(for: urlRequest)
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
            if lower == "http_client" {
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

private final class RedirectCookieDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    private let cookieStore: CookieStore

    init(cookieStore: CookieStore) {
        self.cookieStore = cookieStore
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
