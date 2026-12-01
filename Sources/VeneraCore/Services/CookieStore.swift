import Foundation

/// Persistent, thread-safe HTTP cookie store conforming to `JSCookieTransport`.
///
/// Mirrors Venera's `CookieJarSql` semantics (domain/path matching, expiry pruning,
/// cookie specificity ordering) and backs them with both an optional `HTTPCookieStorage`
/// and atomic JSON persistence so cookies survive tvOS app restarts.
public final class CookieStore: JSCookieTransport, @unchecked Sendable {
    public let storageURL: URL
    public let httpCookieStorage: HTTPCookieStorage?

    private let lock = NSLock()
    private var cookies: [StoredCookie] = []
    private let fileManager = FileManager.default

    public init(
        storageURL: URL? = nil,
        httpCookieStorage: HTTPCookieStorage? = .shared
    ) {
        if let storageURL {
            self.storageURL = storageURL
        } else {
            let supportDir = FileManager.default.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask
            ).first ?? FileManager.default.temporaryDirectory
            self.storageURL = supportDir
                .appendingPathComponent("VeneraTV", isDirectory: true)
                .appendingPathComponent("cookies.json", isDirectory: false)
        }
        self.httpCookieStorage = httpCookieStorage
        loadFromDiskLocked()
    }

    // MARK: - JSCookieTransport

    public func setCookies(_ incomingCookies: [StoredCookie], for url: URL) {
        guard !incomingCookies.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }

        let fallbackHost = url.host?.lowercased() ?? ""
        let now = Date()

        for incoming in incomingCookies {
            let trimmedName = incoming.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedName.isEmpty else { continue }

            let resolvedDomain = incoming.domain.isEmpty ? fallbackHost : incoming.domain
            let resolvedPath = incoming.path.isEmpty ? "/" : incoming.path
            let resolvedExpires: Date?
            if let explicit = incoming.expires {
                resolvedExpires = explicit
            } else if let maxAge = incoming.maxAge {
                resolvedExpires = now.addingTimeInterval(TimeInterval(maxAge))
            } else {
                resolvedExpires = nil
            }

            let normalized = StoredCookie(
                name: trimmedName,
                value: incoming.value,
                domain: resolvedDomain,
                path: resolvedPath,
                expires: resolvedExpires,
                maxAge: incoming.maxAge,
                isSecure: incoming.isSecure,
                isHTTPOnly: incoming.isHTTPOnly
            )

            // Match Venera's upsert behavior: remove existing cookie with matching name/domain/path.
            cookies.removeAll { existing in
                existing.name == normalized.name &&
                existing.domain.caseInsensitiveCompare(normalized.domain) == .orderedSame &&
                existing.path == normalized.path
            }

            if let expires = normalized.expires, expires <= now {
                deleteFromSystemStorage(normalized)
            } else {
                cookies.append(normalized)
                saveToSystemStorage(normalized, fallbackURL: url)
            }
        }

        persistToDiskLocked()
    }

    public func getCookies(for url: URL) -> [StoredCookie] {
        lock.lock()
        defer { lock.unlock() }
        pruneExpiredLocked(now: Date())

        let host = (url.host ?? "").lowercased()
        let path = url.path.isEmpty ? "/" : url.path
        let isHTTPS = url.scheme?.lowercased() == "https"

        return cookies.filter { cookie in
            if cookie.isSecure && !isHTTPS {
                return false
            }
            return Self.domainMatches(cookieDomain: cookie.domain.lowercased(), host: host) &&
                Self.pathMatches(cookiePath: cookie.path, requestPath: path)
        }
    }

    public func deleteCookies(for url: URL) {
        lock.lock()
        defer { lock.unlock() }

        let host = (url.host ?? "").lowercased()
        let removed = cookies.filter { cookie in
            Self.domainMatches(cookieDomain: cookie.domain.lowercased(), host: host)
        }
        cookies.removeAll { cookie in
            Self.domainMatches(cookieDomain: cookie.domain.lowercased(), host: host)
        }
        for cookie in removed {
            deleteFromSystemStorage(cookie)
        }
        persistToDiskLocked()
    }

    // MARK: - HTTP Integration Helpers

    /// Formats a `Cookie` request header for `url`, resolving duplicate names using domain specificity.
    public func cookieHeader(for url: URL) -> String {
        let matching = getCookies(for: url)
        guard !matching.isEmpty else { return "" }

        var chosenByName: [String: StoredCookie] = [:]
        for cookie in matching {
            if let existing = chosenByName[cookie.name] {
                let incomingHostOnly = !cookie.domain.hasPrefix(".")
                let existingHostOnly = !existing.domain.hasPrefix(".")
                if incomingHostOnly && !existingHostOnly {
                    chosenByName[cookie.name] = cookie
                } else if cookie.domain.count > existing.domain.count {
                    chosenByName[cookie.name] = cookie
                }
            } else {
                chosenByName[cookie.name] = cookie
            }
        }

        return chosenByName.values
            .sorted { $0.name < $1.name }
            .map { "\($0.name)=\($0.value)" }
            .joined(separator: "; ")
    }

    /// Extracts and stores `Set-Cookie` headers from an `HTTPURLResponse`.
    public func saveFromHTTPResponse(_ response: HTTPURLResponse, for url: URL) {
        var stringHeaders: [String: String] = [:]
        for (rawKey, rawValue) in response.allHeaderFields {
            let key = String(describing: rawKey)
            let value = String(describing: rawValue)
            stringHeaders[key] = value
        }
        let parsed = HTTPCookie.cookies(withResponseHeaderFields: stringHeaders, for: url)
        guard !parsed.isEmpty else { return }
        let stored = parsed.map(Self.toStoredCookie)
        setCookies(stored, for: url)
    }

    /// Returns all currently persisted non-expired cookies across all domains.
    public func allCookies() -> [StoredCookie] {
        lock.lock()
        defer { lock.unlock() }
        pruneExpiredLocked(now: Date())
        return cookies
    }

    /// Clears every persisted cookie from disk and the backed `HTTPCookieStorage`.
    public func deleteAllCookies() {
        lock.lock()
        defer { lock.unlock() }
        let previous = cookies
        cookies.removeAll()
        for cookie in previous {
            deleteFromSystemStorage(cookie)
        }
        persistToDiskLocked()
    }

    // MARK: - Parsing Helpers

    /// Parses a raw `"k1=v1; k2=v2"` cookie string into `StoredCookie` entries.
    public static func parseCookieHeader(
        _ header: String,
        domain: String,
        path: String = "/"
    ) -> [StoredCookie] {
        header.split(separator: ";").compactMap { rawPair in
            let trimmed = rawPair.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let eq = trimmed.firstIndex(of: "=") else { return nil }
            let name = String(trimmed[..<eq]).trimmingCharacters(in: .whitespacesAndNewlines)
            let value = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return nil }
            return StoredCookie(name: name, value: value, domain: domain, path: path)
        }
    }

    // MARK: - Private Helpers

    private func loadFromDiskLocked() {
        guard fileManager.fileExists(atPath: storageURL.path),
              let data = try? Data(contentsOf: storageURL),
              !data.isEmpty else {
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode([StoredCookie].self, from: data) {
            cookies = decoded
            pruneExpiredLocked(now: Date())
            for cookie in cookies {
                let scheme = cookie.isSecure ? "https" : "http"
                let host = cookie.domain.hasPrefix(".") ? String(cookie.domain.dropFirst()) : cookie.domain
                if let url = URL(string: "\(scheme)://\(host)\(cookie.path)") {
                    saveToSystemStorage(cookie, fallbackURL: url)
                }
            }
        }
    }

    private func persistToDiskLocked() {
        let dir = storageURL.deletingLastPathComponent()
        try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let encoded = try? encoder.encode(cookies) {
            try? encoded.write(to: storageURL, options: [.atomic])
        }
    }

    private func pruneExpiredLocked(now: Date) {
        let beforeCount = cookies.count
        cookies.removeAll { cookie in
            if let expires = cookie.expires, expires <= now {
                deleteFromSystemStorage(cookie)
                return true
            }
            return false
        }
        if cookies.count != beforeCount {
            persistToDiskLocked()
        }
    }

    private func saveToSystemStorage(_ stored: StoredCookie, fallbackURL: URL) {
        guard let httpCookieStorage else { return }
        if let httpCookie = Self.toHTTPCookie(stored, fallbackURL: fallbackURL) {
            httpCookieStorage.setCookie(httpCookie)
        }
    }

    private func deleteFromSystemStorage(_ stored: StoredCookie) {
        guard let httpCookieStorage, let existing = httpCookieStorage.cookies else { return }
        for candidate in existing where
            candidate.name == stored.name &&
            candidate.domain.caseInsensitiveCompare(stored.domain) == .orderedSame &&
            candidate.path == stored.path {
            httpCookieStorage.deleteCookie(candidate)
        }
    }

    private static func toStoredCookie(_ cookie: HTTPCookie) -> StoredCookie {
        StoredCookie(
            name: cookie.name,
            value: cookie.value,
            domain: cookie.domain,
            path: cookie.path,
            expires: cookie.expiresDate,
            maxAge: nil,
            isSecure: cookie.isSecure,
            isHTTPOnly: cookie.isHTTPOnly
        )
    }

    private static func toHTTPCookie(_ stored: StoredCookie, fallbackURL: URL) -> HTTPCookie? {
        var properties: [HTTPCookiePropertyKey: Any] = [
            .name: stored.name,
            .value: stored.value,
            .domain: stored.domain.isEmpty ? (fallbackURL.host ?? "") : stored.domain,
            .path: stored.path.isEmpty ? "/" : stored.path,
        ]
        if let expires = stored.expires {
            properties[.expires] = expires
        }
        if stored.isSecure {
            properties[.secure] = "TRUE"
        }
        if stored.isHTTPOnly {
            properties[HTTPCookiePropertyKey("HttpOnly")] = "TRUE"
        }
        return HTTPCookie(properties: properties)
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
