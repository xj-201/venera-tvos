import XCTest
@testable import VeneraCore

/// LAN companion routes for exporting / importing the local bookshelf backup.
final class LocalBookshelfLANBackupTests: XCTestCase {
    private struct ImportRequest: Encodable {
        let token: String
        let replace: Bool
        let backup: LocalBookshelfBackup
    }

    private func makeServer() async throws -> (
        server: LANCompanionServer,
        store: LocalBookshelfStore,
        directory: URL
    ) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("venera-lan-backup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let manager = ComicSourceManager(sourcesDirectory: directory, initScript: "")
        let cookieStore = CookieStore(storageURL: directory.appendingPathComponent("cookies.json"))
        let store = LocalBookshelfStore(
            storageURL: directory.appendingPathComponent("local_bookshelf.json")
        )
        let server = LANCompanionServer(
            sourceManager: manager,
            cookieStore: cookieStore,
            localBookshelfStore: store
        )
        await server.configureMockSessionForTesting(token: "token123")
        return (server, store, directory)
    }

    private func makeComic(id: String, sourceKey: String, title: String) -> Comic {
        Comic(
            id: id,
            sourceKey: sourceKey,
            title: title,
            cover: "https://example.com/\(id).jpg"
        )
    }

    func testExportReturnsBackupJSON() async throws {
        let (server, store, directory) = try await makeServer()
        defer { try? FileManager.default.removeItem(at: directory) }

        try await store.add(makeComic(id: "c1", sourceKey: "srcA", title: "First"))
        try await store.add(makeComic(id: "c2", sourceKey: "srcA", title: "Second"))

        let response = await server.handleHTTPRequest(
            method: "GET",
            target: "/api/local-bookshelf/export?token=token123",
            headers: [:],
            body: Data()
        )
        XCTAssertEqual(response.statusCode, 200)
        XCTAssertTrue(response.contentType.hasPrefix("application/json"))

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let backup = try decoder.decode(LocalBookshelfBackup.self, from: response.body)
        XCTAssertEqual(backup.folders.map(\.sourceKey), ["srcA"])
        XCTAssertEqual(backup.folders.first?.ids, ["c2", "c1"])
    }

    func testImportMergesBackupAndKeepsSnapshots() async throws {
        let (server, store, directory) = try await makeServer()
        defer { try? FileManager.default.removeItem(at: directory) }

        try await store.add(makeComic(id: "c1", sourceKey: "srcA", title: "Existing"))

        let backup = LocalBookshelfBackup(folders: [
            .init(sourceKey: "srcA", ids: ["c2", "c1"]),
            .init(sourceKey: "srcB", ids: ["c3"])
        ])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let body = try encoder.encode(
            ImportRequest(token: "token123", replace: false, backup: backup)
        )

        let response = await server.handleHTTPRequest(
            method: "POST",
            target: "/api/local-bookshelf/import?token=token123",
            headers: ["content-type": "application/json"],
            body: body
        )
        XCTAssertEqual(response.statusCode, 200)

        let json = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: response.body) as? [String: Any]
        )
        XCTAssertEqual(json["ok"] as? Bool, true)
        XCTAssertEqual(json["folderCount"] as? Int, 2)
        XCTAssertEqual(json["comicCount"] as? Int, 3)

        let comicsA = try await store.comics(sourceKey: "srcA")
        XCTAssertEqual(comicsA.map(\.id), ["c2", "c1"])
        XCTAssertEqual(comicsA.last?.title ?? "", "Existing")
        let comicsB = try await store.comics(sourceKey: "srcB")
        XCTAssertEqual(comicsB.map(\.id), ["c3"])
    }

    func testImportWithReplaceRemovesExistingFolders() async throws {
        let (server, store, directory) = try await makeServer()
        defer { try? FileManager.default.removeItem(at: directory) }

        try await store.add(makeComic(id: "old", sourceKey: "srcOld", title: "Old"))

        let backup = LocalBookshelfBackup(folders: [
            .init(sourceKey: "srcA", ids: ["c1"])
        ])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let body = try encoder.encode(
            ImportRequest(token: "token123", replace: true, backup: backup)
        )

        let response = await server.handleHTTPRequest(
            method: "POST",
            target: "/api/local-bookshelf/import?token=token123",
            headers: ["content-type": "application/json"],
            body: body
        )
        XCTAssertEqual(response.statusCode, 200)

        let old = try await store.comics(sourceKey: "srcOld")
        XCTAssertTrue(old.isEmpty)
        let comicsA = try await store.comics(sourceKey: "srcA")
        XCTAssertEqual(comicsA.map(\.id), ["c1"])
    }

    func testMissingTokenIsRejected() async throws {
        let (server, _, directory) = try await makeServer()
        defer { try? FileManager.default.removeItem(at: directory) }

        let response = await server.handleHTTPRequest(
            method: "GET",
            target: "/api/local-bookshelf/export",
            headers: [:],
            body: Data()
        )
        XCTAssertEqual(response.statusCode, 403)
    }

    func testExpiredTokenRejectsExport() async throws {
        let (server, store, directory) = try await makeServer()
        defer { try? FileManager.default.removeItem(at: directory) }
        try await store.add(makeComic(id: "c1", sourceKey: "srcA", title: "First"))

        await server.setClockForTesting(Date().addingTimeInterval(2_000))

        let response = await server.handleHTTPRequest(
            method: "GET",
            target: "/api/local-bookshelf/export?token=token123",
            headers: [:],
            body: Data()
        )
        XCTAssertEqual(response.statusCode, 403)
        let object = try JSONSerialization.jsonObject(with: response.body)
        let json = try XCTUnwrap(object as? [String: Any])
        XCTAssertTrue((json["error"] as? String ?? "").contains("expired"))
    }

    func testImportRequiresToken() async throws {
        let (server, store, directory) = try await makeServer()
        defer { try? FileManager.default.removeItem(at: directory) }

        let backup = LocalBookshelfBackup(folders: [.init(sourceKey: "srcA", ids: ["c1"])])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let body = try encoder.encode(backup)

        let response = await server.handleHTTPRequest(
            method: "POST",
            target: "/api/local-bookshelf/import",
            headers: ["content-type": "application/json"],
            body: body
        )
        XCTAssertEqual(response.statusCode, 403)
        let count = try await store.count(sourceKey: "srcA")
        XCTAssertEqual(count, 0)
    }

    func testInvalidImportBodyReturns400() async throws {
        let (server, store, directory) = try await makeServer()
        defer { try? FileManager.default.removeItem(at: directory) }

        let response = await server.handleHTTPRequest(
            method: "POST",
            target: "/api/local-bookshelf/import?token=token123",
            headers: ["content-type": "application/json"],
            body: Data("{\"token\":\"token123\",\"backup\":{\"folders\":\"nope\"}}".utf8)
        )
        XCTAssertEqual(response.statusCode, 400)
        let exported = try await store.exportBackup()
        XCTAssertTrue(exported.folders.isEmpty)
    }

    func testImportWithOnlyUnsafeSourceKeysReturns400AndLeavesStoreUnchanged() async throws {
        let (server, store, directory) = try await makeServer()
        defer { try? FileManager.default.removeItem(at: directory) }
        try await store.add(makeComic(id: "c1", sourceKey: "srcA", title: "Existing"))

        let backup = LocalBookshelfBackup(folders: [
            .init(sourceKey: "../evil", ids: ["x"]),
            .init(sourceKey: "has space", ids: ["y"])
        ])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let body = try encoder.encode(ImportRequest(token: "token123", replace: false, backup: backup))

        let response = await server.handleHTTPRequest(
            method: "POST",
            target: "/api/local-bookshelf/import?token=token123",
            headers: ["content-type": "application/json"],
            body: body
        )
        XCTAssertEqual(response.statusCode, 400)
        let comics = try await store.comics(sourceKey: "srcA")
        XCTAssertEqual(comics.map(\.id), ["c1"])
        let evil = try await store.comics(sourceKey: "../evil")
        XCTAssertTrue(evil.isEmpty)
    }

    func testImportAcceptsRawBackupBodyWithQueryToken() async throws {
        let (server, store, directory) = try await makeServer()
        defer { try? FileManager.default.removeItem(at: directory) }

        let backup = LocalBookshelfBackup(folders: [.init(sourceKey: "srcA", ids: ["c1"])])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let body = try encoder.encode(backup)

        let response = await server.handleHTTPRequest(
            method: "POST",
            target: "/api/local-bookshelf/import?token=token123",
            headers: ["content-type": "application/json"],
            body: body
        )
        XCTAssertEqual(response.statusCode, 200)
        let comics = try await store.comics(sourceKey: "srcA")
        XCTAssertEqual(comics.map(\.id), ["c1"])
    }

    func testExportThenImportRoundTripOnFreshStore() async throws {
        let (sourceServer, sourceStore, sourceDir) = try await makeServer()
        defer { try? FileManager.default.removeItem(at: sourceDir) }
        try await sourceStore.add(makeComic(id: "c1", sourceKey: "srcA", title: "First"))
        try await sourceStore.add(makeComic(id: "c2", sourceKey: "srcA", title: "Second"))
        try await sourceStore.add(makeComic(id: "c3", sourceKey: "srcB", title: "Third"))

        let exported = await sourceServer.handleHTTPRequest(
            method: "GET",
            target: "/api/local-bookshelf/export?token=token123",
            headers: [:],
            body: Data()
        )
        XCTAssertEqual(exported.statusCode, 200)

        let (targetServer, targetStore, targetDir) = try await makeServer()
        defer { try? FileManager.default.removeItem(at: targetDir) }
        let imported = await targetServer.handleHTTPRequest(
            method: "POST",
            target: "/api/local-bookshelf/import?token=token123",
            headers: ["content-type": "application/json"],
            body: exported.body
        )
        XCTAssertEqual(imported.statusCode, 200)

        let comicsA = try await targetStore.comics(sourceKey: "srcA")
        XCTAssertEqual(comicsA.map(\.id), ["c2", "c1"])
        let comicsB = try await targetStore.comics(sourceKey: "srcB")
        XCTAssertEqual(comicsB.map(\.id), ["c3"])

        // Restored entries start as placeholders until progressive hydration runs.
        let pendingA = try await targetStore.pendingHydrationIDs(sourceKey: "srcA")
        XCTAssertEqual(pendingA, ["c2", "c1"])
    }
}
