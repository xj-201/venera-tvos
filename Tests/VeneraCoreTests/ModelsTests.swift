import XCTest
@testable import VeneraCore

final class ModelsTests: XCTestCase {
    func testAppErrorLoginExpiredDetection() {
        XCTAssertTrue(AppError.loginExpired(sourceKey: "komiic").isLoginExpired)
        XCTAssertTrue(AppError.jsException("Error: Login expired, please retry").isLoginExpired)
        XCTAssertTrue(AppError.fromJSError("Login expired", sourceKey: "picacg") == .loginExpired(sourceKey: "picacg"))
        XCTAssertFalse(AppError.networkError("timeout").isLoginExpired)
        XCTAssertFalse(AppError.notLoggedIn(sourceKey: "komiic").isLoginExpired)
    }

    func testComicCodableHandlesSubtitleAndSubTitle() throws {
        let json = """
        {
            "id": "c101",
            "sourceKey": "komiic",
            "title": "Sample Manga",
            "cover": "https://example.com/cover.jpg",
            "subTitle": "Author Name",
            "tags": ["Action", "Sci-Fi"],
            "maxPage": 5,
            "stars": 4.5
        }
        """
        let decoded = try JSONDecoder().decode(Comic.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.uniqueID, "komiic@c101")
        XCTAssertEqual(decoded.subtitle, "Author Name")
        XCTAssertEqual(decoded.tags, ["Action", "Sci-Fi"])
        XCTAssertEqual(decoded.maxPage, 5)
        XCTAssertEqual(decoded.stars, 4.5)

        let page = ComicPageResult(comics: [decoded], maxPage: 3, currentPage: 1)
        XCTAssertTrue(page.hasNextPage)
        let lastPage = ComicPageResult(comics: [decoded], maxPage: 3, currentPage: 3)
        XCTAssertFalse(lastPage.hasNextPage)
        let cursorPage = ComicPageResult(comics: [decoded], nextToken: "cursor-2")
        XCTAssertTrue(cursorPage.hasNextPage)
    }

    func testComicChaptersFlatAndGroupedLookup() {
        let flat = ComicChapters.flat([
            ComicChapter(id: "ep1", title: "Chapter 1"),
            ComicChapter(id: "ep2", title: "Chapter 2")
        ])
        XCTAssertFalse(flat.isGrouped)
        XCTAssertEqual(flat.totalCount, 2)
        XCTAssertEqual(flat.title(forChapterID: "ep2"), "Chapter 2")
        let loc = flat.location(forChapterID: "ep2")
        XCTAssertNil(loc?.groupIndex)
        XCTAssertEqual(loc?.chapterIndex, 1)

        let grouped = ComicChapters.grouped([
            ComicChapterGroup(name: "Serial", chapters: [ComicChapter(id: "s1", title: "Ch 1")]),
            ComicChapterGroup(name: "Volume", chapters: [ComicChapter(id: "v1", title: "Vol 1")])
        ])
        XCTAssertTrue(grouped.isGrouped)
        XCTAssertEqual(grouped.groupCount, 2)
        XCTAssertEqual(grouped.groupNames, ["Serial", "Volume"])
        let groupedLoc = grouped.location(forChapterID: "v1")
        XCTAssertEqual(groupedLoc?.groupIndex, 1)
        XCTAssertEqual(groupedLoc?.chapterIndex, 0)
        XCTAssertEqual(grouped.chapter(atGroupIndex: 1, chapterIndex: 0)?.title, "Vol 1")
    }

    func testComicDetailsHelpers() {
        let details = ComicDetails(
            comicId: "42",
            sourceKey: "copy",
            title: "Test Title",
            cover: "https://example.com/1.jpg",
            tagGroups: [
                ComicTagGroup(namespace: "作者", tags: ["TestAuthor"]),
                ComicTagGroup(namespace: "更新", tags: ["2025-11-30 12:00:00"]),
                ComicTagGroup(namespace: "Genre", tags: ["Adventure", "Comedy"])
            ],
            updateTime: nil
        )
        XCTAssertEqual(details.findAuthor(), "TestAuthor")
        XCTAssertEqual(details.findUpdateTime(), "2025-11-30")
        XCTAssertEqual(details.plainTags, ["作者:TestAuthor", "更新:2025-11-30 12:00:00", "Genre:Adventure", "Genre:Comedy"])
        XCTAssertEqual(details.toComic().id, "42")
    }

    func testCommentCanReplyAndTimestampFormatting() {
        let replyDisabled = Comment(commentID: nil, userName: "Alice", content: "Hi", replyCount: 3)
        XCTAssertFalse(replyDisabled.canReply)

        let replyEnabled = Comment(commentID: "99", userName: "Bob", content: "Hello", replyCount: 0)
        XCTAssertTrue(replyEnabled.canReply)

        let formatted = Comment.formatTimestamp(1_700_000_000)
        XCTAssertEqual(formatted.count, 19)
    }

    func testPageJumpTargetAndCategoryFilterHelpers() {
        let searchTarget = PageJumpTarget.parse(sourceKey: "jm", legacyString: "search:sci-fi")
        XCTAssertEqual(searchTarget.action, .search)
        XCTAssertEqual(searchTarget.keyword, "sci-fi")

        let catTarget = PageJumpTarget.parse(sourceKey: "jm", legacyString: "category:action@page1")
        XCTAssertEqual(catTarget.action, .category)
        XCTAssertEqual(catTarget.category, "action")
        XCTAssertEqual(catTarget.param, "page1")

        let option = FilterOptionItem.parseOptionString("newToOld-New to Old")
        XCTAssertEqual(option?.value, "newToOld")
        XCTAssertEqual(option?.label, "New to Old")

        let group = CategoryOptionGroup(
            label: "Sort",
            options: [FilterOptionItem(value: "a", label: "A")],
            notShowWhen: ["Hidden"],
            showWhen: ["All", "Hidden"]
        )
        XCTAssertTrue(group.isVisible(forCategory: "All"))
        XCTAssertFalse(group.isVisible(forCategory: "Hidden"))
        XCTAssertFalse(group.isVisible(forCategory: "Other"))
    }

    func testAccountHistoryAndDescriptorLocalization() {
        let account = AccountConfigDescriptor(
            sourceKey: "s1",
            supportsPasswordLogin: true,
            loginWebsite: "https://example.com/login",
            cookieFields: ["token"],
            supportsCookieValidation: true
        )
        XCTAssertEqual(account.supportedLoginMethods, [.password, .cookies, .webviewCompanion])

        let history = HistoryItem(
            comicId: "c1",
            sourceKey: "s1",
            title: "History Comic",
            cover: "https://example.com/c.jpg",
            chapterIndex: 3,
            chapterTitle: "第 3 话",
            pageIndex: 5,
            maxPage: 20,
            readEpisodes: [HistoryItem.readEpisodeKey(chapterNumber: 3, groupNumber: 1)]
        )
        XCTAssertTrue(history.isChapterRead(chapterNumber: 3, groupNumber: 1))
        XCTAssertEqual(history.progressDescription, "第 3 话 · 第 5/20 页")

        let descriptor = ComicSourceDescriptor(
            key: "s1",
            name: "S1",
            version: "1.0.0",
            translations: ["zh_CN": ["Sort": "排序"]]
        )
        XCTAssertEqual(descriptor.localizedString("Sort", localeIdentifier: "zh-CN"), "排序")
        XCTAssertEqual(descriptor.localizedString("Missing", localeIdentifier: "zh_CN"), "Missing")
    }
}
