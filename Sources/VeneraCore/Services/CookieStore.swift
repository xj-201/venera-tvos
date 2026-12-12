import Foundation

/// Persistent, thread-safe HTTP cookie store conforming to `JSCookieTransport`.
///
/// Mirrors Venera's `CookieJarSql` semantics (domain/path matching, expiry pruning,
/// cookie specificity ordering) and backs them with both an optional `HTTPCookieStorage`
/// and atomic JSON persistence so cookies survive tvOS app restarts.
public final class CookieStore: JSCookieTransport, @unchecked Sendable {
    /// Returns `true` when `domain` is a public suffix and therefore cannot carry cookies.
    /// The default rejects only obvious suffixes; inject a complete PSL-backed closure later
    /// without changing callers.
    public typealias PublicSuffixValidator = @Sendable (String) -> Bool

    public let storageURL: URL
    public let httpCookieStorage: HTTPCookieStorage?

    private let lock = NSLock()
    private var cookies: [StoredCookie] = []
    private let fileManager = FileManager.default
    private let publicSuffixValidator: PublicSuffixValidator

    public init(
        storageURL: URL? = nil,
        httpCookieStorage: HTTPCookieStorage? = .shared,
        publicSuffixValidator: PublicSuffixValidator? = nil
    ) {
        if let storageURL {
            self.storageURL = storageURL
        } else {
            self.storageURL = VeneraStoragePaths.appStorageDirectory()
                .appendingPathComponent("cookies.json", isDirectory: false)
        }
        self.httpCookieStorage = httpCookieStorage
        self.publicSuffixValidator = publicSuffixValidator ?? Self.defaultPublicSuffixValidator
        loadFromDiskLocked()
    }

    // MARK: - JSCookieTransport

    public func setCookies(_ incomingCookies: [StoredCookie], for url: URL) {
        guard !incomingCookies.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }

        let fallbackHost = Self.normalizeHost(url.host ?? "")
        let now = Date()

        for incoming in incomingCookies {
            let trimmedName = incoming.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedName.isEmpty else { continue }

            // RFC 6265: an absent Domain attribute means a host-only cookie for the request host.
            // The JS bridge pre-fills `domain` with the host, so `hostOnly` on `incoming` is the
            // explicit signal in that path; its default (false) preserves prior plugin behavior.
            let rawDomain = incoming.domain
            let resolvedDomain: String
            let resolvedHostOnly: Bool
            if rawDomain.isEmpty {
                resolvedDomain = fallbackHost
                resolvedHostOnly = true
            } else {
                let comparableDomain = Self.stripLeadingDot(rawDomain).lowercased()
                // Reject writes aimed at a public suffix or at a host unrelated to the request.
                // Acceptance is silent by design, matching how user agents ignore invalid
                // Set-Cookie Domain attributes; the observable result is that no cookie is stored.
                guard Self.isAcceptableWriteDomain(
                    comparableDomain,
                    for: fallbackHost,
                    validator: publicSuffixValidator
                ) else { continue }
                // A host-only cookie cannot target a different host.
                if incoming.hostOnly && comparableDomain != fallbackHost { continue }
                // Preserve the original spelling (including a leading dot) so host-only and
                // Domain cookies with the same name/path remain distinct entries.
                resolvedDomain = rawDomain
                resolvedHostOnly = incoming.hostOnly || Self.isLocalOrIPLiteral(fallbackHost)
            }
            guard !resolvedDomain.isEmpty else { continue }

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
                isHTTPOnly: incoming.isHTTPOnly,
                hostOnly: resolvedHostOnly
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

        let host = Self.normalizeHost(url.host ?? "")
        let path = url.path.isEmpty ? "/" : url.path
        let isHTTPS = url.scheme?.lowercased() == "https"

        return cookies.filter { cookie in
            if cookie.isSecure && !isHTTPS {
                return false
            }
            return Self.domainMatches(cookie: cookie, host: host) &&
                Self.pathMatches(cookiePath: cookie.path, requestPath: path)
        }
    }

    public func deleteCookies(for url: URL) {
        lock.lock()
        defer { lock.unlock() }

        let host = Self.normalizeHost(url.host ?? "")
        let removed = cookies.filter { cookie in
            Self.domainMatches(cookie: cookie, host: host)
        }
        cookies.removeAll { cookie in
            Self.domainMatches(cookie: cookie, host: host)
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
                let incomingHostOnly = cookie.hostOnly
                let existingHostOnly = existing.hostOnly
                if incomingHostOnly != existingHostOnly {
                    // Host-only always wins, independent of insertion order.
                    if incomingHostOnly {
                        chosenByName[cookie.name] = cookie
                    }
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

    /// Lowercases and removes IPv6 brackets so literal hosts normalize the same way on
    /// write and on read, regardless of how Foundation exposes `URL.host`.
    private static func normalizeHost(_ raw: String) -> String {
        let trimmed = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("["), trimmed.hasSuffix("]") {
            return String(trimmed.dropFirst().dropLast())
        }
        return trimmed
    }

    private static func stripLeadingDot(_ domain: String) -> String {
        domain.hasPrefix(".") ? String(domain.dropFirst()) : domain
    }

    /// Localhost and IP literals can only carry host-only cookies for the exact literal host.
    private static func isLocalOrIPLiteral(_ host: String) -> Bool {
        if host == "localhost" || host.hasSuffix(".localhost") { return true }
        if host.contains(":") {
            let literal = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            return !literal.isEmpty && literal.utf8.allSatisfy { byte in
                (byte >= 48 && byte <= 57) || (byte >= 97 && byte <= 102) || byte == 58 || byte == 46
            }
        }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { part in
            guard !part.isEmpty, part.count <= 3,
                  part.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }) else { return false }
            return (Int(part) ?? 256) <= 255
        }
    }

    /// Intentionally small: rejects single-label TLDs and a few well-known multi-label suffixes.
    /// This is NOT a full Public Suffix List; inject one via `init(publicSuffixValidator:)`.
    public static func defaultPublicSuffixValidator(_ domain: String) -> Bool {
        let lowered = domain.lowercased()
        if !lowered.contains(".") { return true }
        return knownPublicSuffixes.contains(lowered)
    }

    private static let knownPublicSuffixes: Set<String> = [
        "co.uk", "org.uk", "ac.uk", "com.cn", "net.cn", "org.cn", "com.au",
        "net.au", "co.jp", "ne.jp", "co.nz", "com.br", "com.tw", "com.hk",
    ]

    private static func isAcceptableWriteDomain(
        _ domain: String,
        for fallbackHost: String,
        validator: PublicSuffixValidator
    ) -> Bool {
        guard !domain.isEmpty, !fallbackHost.isEmpty else { return false }
        if isLocalOrIPLiteral(fallbackHost) { return domain == fallbackHost }
        if validator(domain) { return false }
        return domain == fallbackHost || fallbackHost.hasSuffix(".\(domain)")
    }

    private static func domainMatches(cookie: StoredCookie, host: String) -> Bool {
        let domain = stripLeadingDot(cookie.domain).lowercased()
        if domain.isEmpty || host.isEmpty { return domain == host }
        if cookie.hostOnly { return domain == host }
        return domain == host || host.hasSuffix(".\(domain)")
    }

    /// RFC 6265 path-match: exact equality, a prefix whose next request character is `/`,
    /// or a cookie path that itself ends in `/`.
    private static func pathMatches(cookiePath: String, requestPath: String) -> Bool {
        if cookiePath.isEmpty || cookiePath == "/" { return true }
        guard requestPath.hasPrefix(cookiePath) else { return false }
        if requestPath == cookiePath || cookiePath.hasSuffix("/") { return true }
        let nextIndex = requestPath.index(requestPath.startIndex, offsetBy: cookiePath.count)
        return requestPath[nextIndex] == "/"
    }
}
