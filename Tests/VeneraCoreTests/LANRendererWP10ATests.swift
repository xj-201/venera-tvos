import XCTest
@testable import VeneraCore

/// WP-10A renderer tests.
///
/// All pages are rendered from in-memory descriptors; nothing is loaded from disk or
/// fetched from the network.
final class LANRendererWP10ATests: XCTestCase {

    // MARK: - Helpers

    private func descriptor(
        key: String = "demo",
        name: String = "Demo Source",
        loginWebsite: String? = "https://example.com/login",
        cookieFields: [String]? = ["session", "token"],
        supportsCookieValidation: Bool = true
    ) -> ComicSourceDescriptor {
        let account: AccountConfigDescriptor? = {
            guard loginWebsite != nil || cookieFields != nil else { return nil }
            return AccountConfigDescriptor(
                sourceKey: key,
                loginWebsite: loginWebsite,
                cookieFields: cookieFields,
                supportsCookieValidation: supportsCookieValidation
            )
        }()
        return ComicSourceDescriptor(
            key: key,
            name: name,
            version: "1.0.0",
            url: "https://example.com",
            account: account
        )
    }

    private func render(
        token: String = "abc123",
        sources: [ComicSourceDescriptor] = [],
        targetSourceKey: String? = nil,
        indexURL: String = ComicSourceIndexParser.defaultIndexURL
    ) -> String {
        LANCompanionPageRenderer.render(
            token: token,
            sources: sources,
            targetSourceKey: targetSourceKey,
            indexURL: indexURL
        )
    }

    // MARK: - Escaping

    func testHTMLBareEscapesAllSpecialCharacters() {
        XCTAssertEqual(
            LANCompanionPageRenderer.htmlEscape("<&>\"'"),
            "&lt;&amp;&gt;&quot;&#39;"
        )
    }

    func testHostileSourceMetadataIsEscaped() {
        let hostileName = "</option><script>alert('name')</script>"
        let hostileKey = "k\" onmouseover=\"alert(1)"
        let hostileWebsite = "\" onfocus=\"alert(2)\" data-x=\""
        let hostileFields = ["a\"><script>alert(3)</script>", "b&c"]
        let hostileToken = "tok\"</script><script>alert(4)</script>"

        let page = render(
            token: hostileToken,
            sources: [
                descriptor(
                    key: hostileKey,
                    name: hostileName,
                    loginWebsite: hostileWebsite,
                    cookieFields: hostileFields
                )
            ],
            targetSourceKey: hostileKey
        )

        // The only script element must be the page's own script block.
        XCTAssertEqual(page.components(separatedBy: "<script>").count - 1, 1)
        XCTAssertEqual(page.components(separatedBy: "</script>").count - 1, 1)
        XCTAssertFalse(page.contains("alert('name')"))
        XCTAssertFalse(page.contains("onmouseover=\"alert(1)\""))
        XCTAssertFalse(page.contains("onfocus=\"alert(2)\""))
        XCTAssertFalse(page.contains("b&c<"))

        XCTAssertTrue(page.contains("&lt;/option&gt;&lt;script&gt;alert(&#39;name&#39;)&lt;/script&gt;"))
        XCTAssertTrue(page.contains("k&quot; onmouseover=&quot;alert(1)"))
        XCTAssertTrue(page.contains("&quot; onfocus=&quot;alert(2)&quot; data-x=&quot;"))
        XCTAssertTrue(page.contains("b&amp;c"))
        XCTAssertTrue(page.contains("tok&quot;&lt;/script&gt;&lt;script&gt;alert(4)&lt;/script&gt;"))
    }

    func testIndexURLIsEscapedInTheInputValue() {
        let page = render(indexURL: "https://example.com/\"onload=\"alert(1)")
        XCTAssertFalse(page.contains("onload=\"alert(1)"))
        XCTAssertTrue(page.contains("https://example.com/&quot;onload=&quot;alert(1)"))
    }

    // MARK: - DOM and fetch contract

    func testPageKeepsMobileDOMIdsAndFetchURLs() {
        let page = render(sources: [descriptor()], targetSourceKey: "demo")

        let requiredIDs = [
            "sourceSelect", "targetURL", "loginLinkHint", "cookieFieldsBox",
            "rawCookie", "localStorageInput", "indexURL", "indexStatus", "indexList",
            "jsFile", "jsFileName", "jsScript", "sessionStatus", "sourceStatus"
        ]
        for id in requiredIDs {
            XCTAssertTrue(page.contains("id=\"\(id)\""), "missing DOM id \(id)")
        }

        let requiredFetchURLs = [
            "/api/sources?token=",
            "/api/session?token=",
            "/api/index/fetch?token=",
            "/api/source/url?token=",
            "/api/source?token="
        ]
        for url in requiredFetchURLs {
            XCTAssertTrue(page.contains(url), "missing fetch URL \(url)")
        }

        XCTAssertTrue(page.contains("\"X-Companion-Token\": TOKEN"))
        XCTAssertTrue(page.contains("method: \"POST\""))
        XCTAssertTrue(page.contains("const TOKEN = \"abc123\";"))
        XCTAssertTrue(page.contains("data-url="))
        XCTAssertTrue(page.contains("data-fields="))
        XCTAssertTrue(page.contains("data-validate="))
        XCTAssertTrue(page.contains("type=\"file\""))
        XCTAssertTrue(page.contains("accept=\".js,text/javascript,application/javascript\""))
        XCTAssertTrue(page.contains("onclick=\"submitSession()\""))
        XCTAssertTrue(page.contains("onclick=\"fetchIndexFromURL()\""))
        XCTAssertTrue(page.contains("onclick=\"submitSource()\""))
        XCTAssertTrue(page.contains("onchange=\"readJSFile(this)\""))
    }

    func testSourceSelectionMarksOnlyMatchingTarget() {
        let sources = [
            descriptor(key: "alpha", name: "Alpha"),
            descriptor(key: "beta", name: "Beta")
        ]
        let page = render(sources: sources, targetSourceKey: "beta")
        let optionLines = page.components(separatedBy: "\n").filter { $0.contains("<option ") }
        XCTAssertEqual(optionLines.count, 2)
        XCTAssertFalse(optionLines[0].contains(" selected"))
        XCTAssertTrue(optionLines[1].contains(" selected"))
        XCTAssertTrue(optionLines[0].contains("Alpha (alpha)"))
        XCTAssertTrue(optionLines[1].contains("Beta (beta)"))
    }

    func testNoSourcesProducesEmptySelectAndPageStillLoads() {
        let page = render(sources: [])
        let optionLines = page.components(separatedBy: "\n").filter { $0.contains("<option ") }
        XCTAssertTrue(optionLines.isEmpty)
        XCTAssertTrue(page.contains("<select id=\"sourceSelect\">"))
        XCTAssertTrue(page.contains("syncSelectedSource();"))
    }

    func testIndexEntryNamesAndDescriptionsUseTextContentOnly() {
        let page = render()
        // Index entries arrive from `/api/index/fetch` as JSON. The page must insert
        // their name/description through textContent, never through HTML parsing.
        XCTAssertTrue(page.contains("title.textContent = entry.name"))
        XCTAssertTrue(page.contains("desc.textContent = entry.description"))
        XCTAssertFalse(page.contains("innerHTML += "))
        XCTAssertFalse(page.contains("insertAdjacentHTML"))
        XCTAssertFalse(page.contains("desc.innerHTML"))
        XCTAssertFalse(page.contains("title.innerHTML"))
    }

    func testCookieFieldInputsAreBuiltWithValueProperties() {
        let page = render()
        XCTAssertTrue(page.contains("cookieFieldsBox.innerHTML = \"\";"))
        XCTAssertTrue(page.contains("inp.type = \"text\";"))
        XCTAssertTrue(page.contains("lbl.textContent = \"Cookie 字段: \" + name;"))
        XCTAssertTrue(page.contains("inp.placeholder = name;"))
    }

    func testDefaultIndexURLIsRenderedWhenNotOverridden() {
        let page = render()
        XCTAssertTrue(page.contains("value=\"\(LANCompanionPageRenderer.htmlEscape(ComicSourceIndexParser.defaultIndexURL))\""))
    }

    // MARK: - Local Bookshelf Backup Section

    func testLocalBookshelfBackupSectionKeepsSingleScriptAndContract() {
        let hostileToken = "tok\"</script><script>alert(9)</script>"
        let page = render(token: hostileToken)

        // The backup card must stay inside the page's single script block.
        XCTAssertEqual(page.components(separatedBy: "<script>").count - 1, 1)
        XCTAssertEqual(page.components(separatedBy: "</script>").count - 1, 1)
        XCTAssertTrue(page.contains("tok&quot;&lt;/script&gt;&lt;script&gt;alert(9)&lt;/script&gt;"))

        for id in ["bookshelfBackupFile", "bookshelfReplaceExisting", "bookshelfExportStatus", "bookshelfImportStatus"] {
            XCTAssertTrue(page.contains("id=\"\(id)\""), "missing DOM id \(id)")
        }
        for url in ["/api/local-bookshelf/export?token=", "/api/local-bookshelf/import?token="] {
            XCTAssertTrue(page.contains(url), "missing fetch URL \(url)")
        }
        XCTAssertTrue(page.contains("onclick=\"exportLocalBookshelf()\""))
        XCTAssertTrue(page.contains("onclick=\"importLocalBookshelf()\""))
        XCTAssertTrue(page.contains("accept=\".json,application/json\""))
    }
}
