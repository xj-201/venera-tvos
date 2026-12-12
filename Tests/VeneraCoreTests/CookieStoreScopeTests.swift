import XCTest
@testable import VeneraCore

/// WP-02: RFC 6265 domain/path scope and `CookieStore.setCookies` write-domain validation.
///
/// All storage is backed by a per-test temporary `cookies.json`; the system `HTTPCookieStorage`
/// is disabled so these tests never touch global state.
final class CookieStoreScopeTests: XCTestCase {
    private var tempDirectories: [URL] = []

    override func tearDown() {
        for dir in tempDirectories {
            try? FileManager.default.removeItem(at: dir)
        }
        tempDirectories.removeAll()
        super.tearDown()
    }

    private func makeStore(
        validator: CookieStore.PublicSuffixValidator? = nil
    ) throws -> (store: CookieStore, storageURL: URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CookieStoreScopeTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDirectories.append(dir)
        let storageURL = dir.appendingPathComponent("cookies.json", isDirectory: false)
        let store = CookieStore(
            storageURL: storageURL,
            httpCookieStorage: nil,
            publicSuffixValidator: validator
        )
        return (store, storageURL)
    }

    private func url(
        _ string: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> URL {
        try XCTUnwrap(URL(string: string), "Invalid test URL: \(string)", file: file, line: line)
    }

    // MARK: - Domain scope matrix

    func testHostOnlyCookieIsSentOnlyToExactHost() throws {
        let (store, _) = try makeStore()
        let target = try url("https://example.com/")
        store.setCookies(
            [StoredCookie(name: "sid", value: "host", domain: "example.com", path: "/", hostOnly: true)],
            for: target
        )

        XCTAssertEqual(store.getCookies(for: target).map(\.value), ["host"])
        XCTAssertTrue(store.getCookies(for: try url("https://sub.example.com/")).isEmpty)
        XCTAssertTrue(store.getCookies(for: try url("https://notexample.com/")).isEmpty)
    }

    func testDomainCookieIsSentToHostAndSubdomains() throws {
        let (store, _) = try makeStore()
        let target = try url("https://example.com/")
        store.setCookies(
            [StoredCookie(name: "sid", value: "domain", domain: ".example.com", path: "/", hostOnly: false)],
            for: target
        )

        XCTAssertEqual(store.getCookies(for: target).map(\.value), ["domain"])
        XCTAssertEqual(store.getCookies(for: try url("https://www.example.com/")).map(\.value), ["domain"])
        XCTAssertEqual(store.getCookies(for: try url("https://a.b.example.com/")).map(\.value), ["domain"])
        XCTAssertTrue(store.getCookies(for: try url("https://notexample.com/")).isEmpty)
    }

    func testHostOnlyAndDomainCookieWithSameNameCoexistAndHeaderPrefersHostOnly() throws {
        let target = try url("https://example.com/")

        // Domain cookie written first.
        let (first, _) = try makeStore()
        first.setCookies(
            [StoredCookie(name: "sid", value: "domain", domain: ".example.com", path: "/", hostOnly: false)],
            for: target
        )
        first.setCookies(
            [StoredCookie(name: "sid", value: "host", domain: "example.com", path: "/", hostOnly: true)],
            for: target
        )
        XCTAssertEqual(first.cookieHeader(for: target), "sid=host")

        // Reverse insertion order must not change specificity resolution.
        let (second, _) = try makeStore()
        second.setCookies(
            [StoredCookie(name: "sid", value: "host", domain: "example.com", path: "/", hostOnly: true)],
            for: target
        )
        second.setCookies(
            [StoredCookie(name: "sid", value: "domain", domain: ".example.com", path: "/", hostOnly: false)],
            for: target
        )
        XCTAssertEqual(second.cookieHeader(for: target), "sid=host")
    }

    // MARK: - Path matching matrix

    func testPathFooMatchesExactSlashAndDescendantsButNotFooBar() throws {
        let (store, _) = try makeStore()
        let target = try url("https://example.com/")
        store.setCookies(
            [StoredCookie(name: "p", value: "pv", domain: "example.com", path: "/foo", hostOnly: true)],
            for: target
        )

        for path in ["/foo", "/foo/", "/foo/bar", "/foo/bar/baz"] {
            XCTAssertEqual(
                store.getCookies(for: try url("https://example.com\(path)")).map(\.value),
                ["pv"],
                "Expected /foo cookie to match \(path)"
            )
        }
        for path in ["/foobar", "/", "/food", "/Foo"] {
            XCTAssertTrue(
                store.getCookies(for: try url("https://example.com\(path)")).isEmpty,
                "Expected /foo cookie not to match \(path)"
            )
        }
    }

    func testCookiePathEndingInSlashUsesPrefixMatching() throws {
        let (store, _) = try makeStore()
        store.setCookies(
            [StoredCookie(name: "p", value: "pv", domain: "example.com", path: "/foo/", hostOnly: true)],
            for: try url("https://example.com/")
        )
        XCTAssertEqual(store.getCookies(for: try url("https://example.com/foo/bar")).count, 1)
        XCTAssertTrue(store.getCookies(for: try url("https://example.com/foo")).isEmpty)
    }

    // MARK: - setCookies write-domain validation

    func testWritingCookieForUnrelatedDomainIsRejected() throws {
        let (store, _) = try makeStore()
        let target = try url("https://example.com/")
        store.setCookies(
            [StoredCookie(name: "evil", value: "1", domain: "unrelated.example", path: "/")],
            for: target
        )
        XCTAssertTrue(store.getCookies(for: target).isEmpty)
        XCTAssertTrue(store.getCookies(for: try url("https://unrelated.example/")).isEmpty)
        XCTAssertTrue(store.allCookies().isEmpty)
    }

    func testWritingSubdomainCookieForCurrentHostIsAllowed() throws {
        let (store, _) = try makeStore()
        store.setCookies(
            [StoredCookie(name: "ok", value: "1", domain: ".example.com", path: "/")],
            for: try url("https://sub.example.com/")
        )
        XCTAssertEqual(store.getCookies(for: try url("https://sub.example.com/")).map(\.value), ["1"])
        XCTAssertEqual(store.getCookies(for: try url("https://example.com/")).map(\.value), ["1"])
    }

    func testHostOnlyCookieCannotBeSetForDifferentDomain() throws {
        let (store, _) = try makeStore()
        store.setCookies(
            [StoredCookie(name: "bad", value: "1", domain: "other.example", path: "/", hostOnly: true)],
            for: try url("https://example.com/")
        )
        XCTAssertTrue(store.allCookies().isEmpty)
    }

    func testObviousPublicSuffixIsRejectedByDefault() throws {
        let (store, _) = try makeStore()
        let target = try url("https://example.com/")
        for suffix in ["com", "net", "cn", "com.cn", "co.uk"] {
            store.setCookies(
                [StoredCookie(name: "s", value: suffix, domain: suffix, path: "/")],
                for: target
            )
        }
        XCTAssertTrue(store.allCookies().isEmpty)
    }

    func testPublicSuffixValidatorIsInjectable() throws {
        // A validator that rejects exactly `example.com` must block an otherwise valid write.
        let (blocking, _) = try makeStore(validator: { $0 == "example.com" })
        blocking.setCookies(
            [StoredCookie(name: "s", value: "1", domain: "example.com", path: "/")],
            for: try url("https://example.com/")
        )
        XCTAssertTrue(blocking.allCookies().isEmpty)

        // A permissive validator allows a suffix the default validator rejects.
        let (permissive, _) = try makeStore(validator: { _ in false })
        permissive.setCookies(
            [StoredCookie(name: "s", value: "1", domain: "com", path: "/")],
            for: try url("https://example.com/")
        )
        XCTAssertEqual(permissive.allCookies().map(\.name), ["s"])
    }

    // MARK: - localhost / IP literals

    func testLocalhostAndIPLiteralCookiesAreHostOnly() throws {
        let (store, _) = try makeStore()

        store.setCookies(
            [StoredCookie(name: "local", value: "1", domain: "", path: "/")],
            for: try url("http://localhost:8080/")
        )
        XCTAssertEqual(store.getCookies(for: try url("http://localhost/")).map(\.value), ["1"])
        XCTAssertTrue(store.getCookies(for: try url("http://127.0.0.1/")).isEmpty)

        store.setCookies(
            [StoredCookie(name: "ip", value: "2", domain: "", path: "/")],
            for: try url("http://127.0.0.1:9000/")
        )
        XCTAssertEqual(store.getCookies(for: try url("http://127.0.0.1/")).map(\.value), ["2"])
        XCTAssertTrue(store.getCookies(for: try url("http://127.0.0.2/")).isEmpty)

        // A dot-prefixed localhost domain is normalized to the literal host.
        store.setCookies(
            [StoredCookie(name: "ld", value: "3", domain: ".localhost", path: "/")],
            for: try url("http://localhost/")
        )
        XCTAssertEqual(store.getCookies(for: try url("http://localhost/")).map(\.name), ["local", "ld"])

        // An unrelated domain cannot be written from an IP host.
        store.setCookies(
            [StoredCookie(name: "bad", value: "4", domain: "example.com", path: "/")],
            for: try url("http://127.0.0.1/")
        )
        XCTAssertTrue(store.getCookies(for: try url("http://127.0.0.1/")).filter { $0.name == "bad" }.isEmpty)
    }

    func testIPv6LiteralCookieMatchesBracketedURL() throws {
        let (store, _) = try makeStore()
        store.setCookies(
            [StoredCookie(name: "v6", value: "1", domain: "", path: "/")],
            for: try url("http://[::1]:8080/")
        )
        XCTAssertEqual(store.getCookies(for: try url("http://[::1]/")).map(\.value), ["1"])
        XCTAssertTrue(store.getCookies(for: try url("http://[::2]/")).isEmpty)
    }

    func testEmptyDomainFallsBackToHostOnlyCookie() throws {
        let (store, _) = try makeStore()
        store.setCookies(
            [StoredCookie(name: "fb", value: "1", domain: "", path: "/")],
            for: try url("https://example.com/")
        )
        let stored = try XCTUnwrap(store.allCookies().first)
        XCTAssertEqual(stored.domain, "example.com")
        XCTAssertTrue(stored.hostOnly)
        XCTAssertTrue(store.getCookies(for: try url("https://sub.example.com/")).isEmpty)
    }

    // MARK: - Persistence and migration

    func testLegacyCookiesJSONIsReadAndMigratedAsDomainCookie() throws {
        let (_, storageURL) = try makeStore()
        let legacyJSON = """
        [
          {
            "name" : "legacy",
            "value" : "old",
            "domain" : "example.com",
            "path" : "/",
            "expires" : null,
            "maxAge" : null,
            "isSecure" : false,
            "isHTTPOnly" : false
          }
        ]
        """
        try legacyJSON.write(to: storageURL, atomically: true, encoding: .utf8)

        let store = CookieStore(storageURL: storageURL, httpCookieStorage: nil)
        let stored = try XCTUnwrap(store.allCookies().first)
        XCTAssertEqual(stored.name, "legacy")
        // Migration rule: legacy data had no hostOnly, and every legacy cookie was a Domain cookie.
        // Defaulting to false preserves the exact previous matching behavior (no silent loss).
        XCTAssertFalse(stored.hostOnly)
        XCTAssertEqual(store.getCookies(for: try url("https://example.com/")).count, 1)
        XCTAssertEqual(store.getCookies(for: try url("https://sub.example.com/")).count, 1)
    }

    func testHostOnlyFlagSurvivesPersistenceRoundTrip() throws {
        let (store, storageURL) = try makeStore()
        store.setCookies(
            [StoredCookie(name: "h", value: "v", domain: "example.com", path: "/", hostOnly: true)],
            for: try url("https://example.com/")
        )

        let reloaded = CookieStore(storageURL: storageURL, httpCookieStorage: nil)
        let stored = try XCTUnwrap(reloaded.allCookies().first)
        XCTAssertTrue(stored.hostOnly)
        XCTAssertEqual(reloaded.getCookies(for: try url("https://example.com/")).count, 1)
        XCTAssertTrue(reloaded.getCookies(for: try url("https://sub.example.com/")).isEmpty)
    }

    // MARK: - Existing attribute behavior must not change

    func testSecureHTTPOnlyAndMaxAgeBehaviorPreserved() throws {
        let (store, _) = try makeStore()
        store.setCookies(
            [
                StoredCookie(
                    name: "sec",
                    value: "s",
                    domain: "example.com",
                    path: "/",
                    maxAge: 3600,
                    isSecure: true,
                    isHTTPOnly: true,
                    hostOnly: true
                )
            ],
            for: try url("https://example.com/")
        )

        let https = store.getCookies(for: try url("https://example.com/"))
        XCTAssertEqual(https.count, 1)
        XCTAssertTrue(https[0].isSecure)
        XCTAssertTrue(https[0].isHTTPOnly)
        XCTAssertNotNil(https[0].expires)
        XCTAssertTrue(store.getCookies(for: try url("http://example.com/")).isEmpty)

        store.setCookies(
            [
                StoredCookie(
                    name: "old",
                    value: "x",
                    domain: "example.com",
                    path: "/",
                    expires: Date.distantPast,
                    hostOnly: true
                )
            ],
            for: try url("https://example.com/")
        )
        XCTAssertTrue(store.getCookies(for: try url("https://example.com/")).filter { $0.name == "old" }.isEmpty)
    }
}
