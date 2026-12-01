import XCTest
@testable import VeneraCore

final class HTMLAndCryptoBridgeTests: XCTestCase {
    // MARK: - HTMLDocumentBridge Tests

    func testHTMLParsingSelectorsAndNavigation() {
        let html = """
        <!DOCTYPE html>
        <html>
          <head><title>Comics &amp; Manga</title></head>
          <body>
            <div id="main" class="container active">
              <ul class="comic-list">
                <li data-id="101" class="card featured">
                  <a href="https://example.com/comic/101" title="Title &quot;One&quot;">First Comic</a>
                  <img src="https://example.com/1.jpg" alt="cover">
                </li>
                <li data-id="102" class="card">
                  <a href="/comic/102">Second Comic</a>
                  <!-- ignored comment -->
                  <span class="badge">New</span>
                </li>
              </ul>
              <p>Unclosed paragraph
              <p>Second paragraph</p>
            </div>
          </body>
        </html>
        """

        let doc = HTMLDocumentInstance(html: html)
        guard let mainKey = doc.getElementById("main") else {
            return XCTFail("Expected #main element")
        }
        XCTAssertEqual(doc.elementGetId(mainKey), "main")
        XCTAssertEqual(doc.elementGetClassNames(mainKey), ["container", "active"])
        XCTAssertEqual(doc.elementGetLocalName(mainKey), "div")

        let cardKeys = doc.elementQuerySelectorAll(mainKey, query: "ul.comic-list > li.card")
        XCTAssertEqual(cardKeys.count, 2)

        let firstCard = cardKeys[0]
        let secondCard = cardKeys[1]
        XCTAssertEqual(doc.elementGetAttributes(firstCard)["data-id"], "101")
        XCTAssertEqual(doc.elementGetNextSibling(firstCard).map { doc.elementGetAttributes($0)["data-id"] ?? "" }, "102")
        XCTAssertEqual(doc.elementGetPreviousSibling(secondCard).map { doc.elementGetAttributes($0)["data-id"] ?? "" }, "101")

        guard let firstLink = doc.elementQuerySelector(firstCard, query: "a[href^=\"https\"]") else {
            return XCTFail("Expected link in first card")
        }
        XCTAssertEqual(doc.elementGetText(firstLink), "First Comic")
        XCTAssertEqual(doc.elementGetAttributes(firstLink)["title"], "Title \"One\"")
        XCTAssertEqual(doc.elementGetParent(firstLink).map { doc.elementGetAttributes($0)["data-id"] ?? "" }, "101")

        let nthMatch = doc.querySelector("li.card:nth-child(2) span.badge")
        XCTAssertNotNil(nthMatch)
        XCTAssertEqual(nthMatch.map { doc.elementGetText($0) }, "New")

        // Verify nodes & nodeToElement on second card
        let nodeKeys = doc.elementGetNodes(secondCard)
        let types = nodeKeys.map { doc.nodeType($0) }
        XCTAssertTrue(types.contains("comment"))
        XCTAssertTrue(types.contains("element"))
        let elementNodeKey = nodeKeys.first { doc.nodeType($0) == "element" }
        XCTAssertNotNil(elementNodeKey.flatMap { doc.nodeToElement($0) })

        // Verify implicit <p> closing
        XCTAssertEqual(doc.querySelectorAll("#main > p").count, 2)
    }

    func testHTMLDocumentStoreEvictsOldestBeyondMaxLimit() {
        let store = HTMLDocumentStore(maxDocuments: 8)
        for i in 0..<10 {
            store.parse(key: i, html: "<p>Doc \(i)</p>")
        }
        XCTAssertEqual(store.activeCount, 8)
        XCTAssertNil(store.document(for: 0))
        XCTAssertNil(store.document(for: 1))
        XCTAssertNotNil(store.document(for: 2))
        XCTAssertNotNil(store.document(for: 9))
        store.dispose(key: 9)
        XCTAssertEqual(store.activeCount, 7)
    }

    // MARK: - PixelImageBuffer Tests

    func testPixelImageBufferTileOperations() throws {
        var pixels = [UInt8](repeating: 0, count: 4 * 4 * 4)
        // Top-left pixel (0, 0) = red; bottom-right pixel (3, 3) = blue
        pixels[0] = 255; pixels[3] = 255
        let brOffset = (3 * 4 + 3) * 4
        pixels[brOffset + 2] = 255; pixels[brOffset + 3] = 255

        let source = try PixelImageBuffer(width: 4, height: 4, bytes: pixels)
        let cropped = try source.copyRange(x: 2, y: 2, width: 2, height: 2)
        XCTAssertEqual(cropped.width, 2)
        XCTAssertEqual(cropped.height, 2)
        XCTAssertEqual(cropped.bytes[(1 * 2 + 1) * 4 + 2], 255)

        let canvas = try PixelImageBuffer.empty(width: 4, height: 4)
        try canvas.fillImageAt(x: 0, y: 0, source: cropped)
        XCTAssertEqual(canvas.bytes[(1 * 4 + 1) * 4 + 2], 255)

        let rotated = try cropped.copyAndRotate90()
        XCTAssertEqual(rotated.width, 2)
        XCTAssertEqual(rotated.height, 2)
    }

    // MARK: - CryptoBridge Tests

    func testCryptoEncodingsAndHex() throws {
        let utf8 = CryptoBridge.encodeUTF8("Hello 世界")
        XCTAssertEqual(CryptoBridge.decodeUTF8(utf8), "Hello 世界")

        let b64 = CryptoBridge.encodeBase64(utf8)
        XCTAssertEqual(try CryptoBridge.decodeBase64(b64), utf8)

        let raw = Data([0x00, 0x0F, 0xA5, 0xFF])
        XCTAssertEqual(CryptoBridge.hexEncode(raw), "000fa5ff")
        XCTAssertEqual(CryptoBridge.hexDecode("000fa5ff"), raw)
    }

    func testCryptoHashesAndHMAC() throws {
        #if canImport(CryptoKit)
        let payload = Data("abc".utf8)
        let md5Hex = CryptoBridge.hexEncode(try CryptoBridge.digest(payload, algorithm: .md5))
        XCTAssertEqual(md5Hex, "900150983cd24fb0d6963f7d28e17f72")

        let sha256Hex = CryptoBridge.hexEncode(try CryptoBridge.digest(payload, algorithm: .sha256))
        XCTAssertEqual(sha256Hex, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")

        let hmacHex = try CryptoBridge.hmacHexString(
            key: Data("key".utf8),
            data: Data("The quick brown fox jumps over the lazy dog".utf8),
            algorithm: .sha256
        )
        XCTAssertEqual(hmacHex, "f7bc83f430538424b13298e6aa6fb143ef4d59a14946175997479dbc2d1a3cd8")
        #else
        throw XCTSkip("CryptoKit unavailable on this platform")
        #endif
    }

    func testCryptoAESModesRoundTrip() throws {
        #if canImport(CommonCrypto)
        let key = Data("0123456789abcdef".utf8) // 16 bytes
        let iv = Data("fedcba9876543210".utf8)  // 16 bytes
        let plaintext = Data("0123456789abcdef0123456789abcdef".utf8) // 32 bytes

        for mode in [AESCipherMode.ecb, .cbc, .cfb, .ofb] {
            let encrypted = try CryptoBridge.aesCrypt(
                data: plaintext,
                key: key,
                iv: mode == .ecb ? nil : iv,
                mode: mode,
                blockSize: 128,
                encrypt: true
            )
            XCTAssertNotEqual(encrypted, plaintext)
            let decrypted = try CryptoBridge.aesCrypt(
                data: encrypted,
                key: key,
                iv: mode == .ecb ? nil : iv,
                mode: mode,
                blockSize: 128,
                encrypt: false
            )
            XCTAssertEqual(decrypted, plaintext, "Failed round-trip for mode \(mode.rawValue)")
        }
        #else
        throw XCTSkip("CommonCrypto unavailable on this platform")
        #endif
    }

    func testGBKAndPKCS8Unwrapping() throws {
        #if canImport(CoreFoundation) && !os(Linux)
        let chinese = "简体中文漫画"
        let gbk = try CryptoBridge.encodeGBK(chinese)
        XCTAssertEqual(try CryptoBridge.decodeGBK(gbk), chinese)
        #endif

        // Minimal synthetic PKCS#8 DER wrapper: SEQUENCE { INTEGER(0), SEQUENCE(empty), OCTET STRING(0xAA, 0xBB) }
        let syntheticPKCS8 = Data([0x30, 0x09, 0x02, 0x01, 0x00, 0x30, 0x00, 0x04, 0x02, 0xAA, 0xBB])
        let extracted = try CryptoBridge.extractRSAPrivateKeyPKCS1DER(from: syntheticPKCS8.base64EncodedString())
        XCTAssertEqual(extracted, Data([0xAA, 0xBB]))
    }
}
