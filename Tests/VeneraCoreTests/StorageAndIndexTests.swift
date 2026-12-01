import XCTest
@testable import VeneraCore

final class StorageAndIndexTests: XCTestCase {
    func testComicSourceIndexParserAndStoragePaths() throws {
        let indexJSON = """
        [
          {
            "name": "MYCOMIC",
            "fileName": "mycomic.js",
            "key": "mycomic",
            "version": "1.1.0",
            "description": "mycomic.com漫画源"
          },
          {
            "name": "External Source",
            "url": "https://example.com/custom.js",
            "key": "custom",
            "version": "2.0.0"
          }
        ]
        """
        XCTAssertTrue(ComicSourceIndexParser.looksLikeIndexJSON(indexJSON))
        XCTAssertFalse(ComicSourceIndexParser.looksLikeIndexJSON("class S extends ComicSource {}"))

        let entries = try ComicSourceIndexParser.parse(
            data: Data(indexJSON.utf8),
            indexURL: "https://cdn.jsdelivr.net/gh/venera-app/venera-configs@main/index.json"
        )
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries[0].downloadURL, "https://cdn.jsdelivr.net/gh/venera-app/venera-configs@main/mycomic.js")
        XCTAssertEqual(entries[1].downloadURL, "https://example.com/custom.js")

        let storageDir = VeneraStoragePaths.appStorageDirectory()
        XCTAssertEqual(storageDir.lastPathComponent, "VeneraTV")
    }
}
