import XCTest
@testable import VeneraCore

// MARK: - Thread-safe Test Mocks

private actor MockHTTPTransport: JSHTTPTransport {
    typealias Handler = @Sendable (JSHTTPRequest) async throws -> JSHTTPResponse

    private var recordedRequests: [JSHTTPRequest] = []
    private let handler: Handler

    init(handler: @escaping Handler) {
        self.handler = handler
    }

    func sendRequest(_ request: JSHTTPRequest) async throws -> JSHTTPResponse {
        recordedRequests.append(request)
        return try await handler(request)
    }

    func requests() -> [JSHTTPRequest] {
        recordedRequests
    }
}

private final class MockUIDelegate: JSUIDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var shownMessages: [String] = []
    private(set) var shownDialogActionTexts: [[String]] = []
    private(set) var launchedURLs: [String] = []
    private(set) var canceledLoadingIDs: [Int] = []
    private var nextLoadingID = 10

    var inputDialogResult: String? = "captcha-1234"
    var selectDialogResult: Int? = 1

    func showMessage(_ message: String) {
        lock.lock()
        shownMessages.append(message)
        lock.unlock()
    }

    func showDialog(title: String, content: String, actions: [JSDialogAction]) async {
        lock.withLock {
            shownDialogActionTexts.append(actions.map(\.text))
        }
        if let first = actions.first {
            await first.callback()
        }
    }

    func snapshotShownMessages() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return shownMessages
    }

    func snapshotDialogActionTexts() -> [[String]] {
        lock.lock()
        defer { lock.unlock() }
        return shownDialogActionTexts
    }

    func launchURL(_ url: String) {
        lock.lock()
        launchedURLs.append(url)
        lock.unlock()
    }

    func showLoading(onCancel: (@Sendable () -> Void)?) -> Int {
        lock.lock()
        let id = nextLoadingID
        nextLoadingID += 1
        lock.unlock()
        return id
    }

    func cancelLoading(id: Int) {
        lock.lock()
        canceledLoadingIDs.append(id)
        lock.unlock()
    }

    func showInputDialog(
        title: String,
        imageURL: String?,
        imageData: Data?,
        validator: (@Sendable (String) async -> String?)?
    ) async -> String? {
        if let validator {
            _ = await validator("bad")
            _ = await validator(inputDialogResult ?? "")
        }
        return inputDialogResult
    }

    func showSelectDialog(title: String, options: [String], initialIndex: Int?) async -> Int? {
        selectDialogResult
    }

    func setClipboardText(_ text: String) async {}
    func getClipboardText() async -> String? { "clipboard-text" }
}

private final class MockLogDelegate: JSLogDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var entries: [(JSLogLevel, String, String)] = []

    func log(level: JSLogLevel, title: String, content: String) {
        lock.lock()
        entries.append((level, title, content))
        lock.unlock()
    }
}

// MARK: - JSBridge Contract Tests

final class JSBridgeContractTests: XCTestCase {
    private static func repoInitJSURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources/init.js")
    }

    func testInitJSRuntimeUtilitiesConvertCookiesDataAndHTML() async throws {
        #if canImport(JavaScriptCore)
        let persistence = InMemorySourceDataPersistence()
        let cookies = InMemoryCookieTransport()
        let uiDelegate = MockUIDelegate()
        let logDelegate = MockLogDelegate()
        let httpTransport = MockHTTPTransport { request in
            if request.expectsBytes {
                return JSHTTPResponse(
                    statusCode: 200,
                    headers: ["content-type": "application/octet-stream"],
                    bodyData: Data([0x41, 0x42, 0x43])
                )
            }
            return JSHTTPResponse(
                statusCode: 200,
                headers: ["content-type": "application/json"],
                bodyText: "{\"ok\":true,\"method\":\"\(request.method)\"}"
            )
        }

        let deps = JSBridgeDependencies(
            httpTransport: httpTransport,
            cookieTransport: cookies,
            persistence: persistence,
            uiDelegate: uiDelegate,
            logDelegate: logDelegate,
            environment: JSRuntimeEnvironment(
                appVersion: "1.6.0",
                platform: "ios",
                localeProvider: { "zh_CN" }
            )
        )
        let engine = JSEngine(initScriptURL: Self.repoInitJSURL(), dependencies: deps)
        try await engine.ensureInitialized()

        // 1. APP metadata, UUID, Random, Console
        let meta = try await engine.evaluateJSON("""
        (() => {
            console.log('hello log');
            return {
                version: APP.version,
                platform: APP.platform,
                locale: APP.locale,
                uuid: createUuid(),
                rInt: randomInt(10, 20),
                rDbl: randomDouble(1.0, 2.0)
            };
        })();
        """)
        XCTAssertEqual(meta.objectValue?["version"]?.stringValue, "1.6.0")
        XCTAssertEqual(meta.objectValue?["platform"]?.stringValue, "ios")
        XCTAssertEqual(meta.objectValue?["locale"]?.stringValue, "zh_CN")
        XCTAssertEqual(meta.objectValue?["uuid"]?.stringValue?.count, 36)
        XCTAssertTrue((10...20).contains(meta.objectValue?["rInt"]?.intValue ?? -1))
        XCTAssertTrue((1.0...2.0).contains(meta.objectValue?["rDbl"]?.doubleValue ?? -1))
        XCTAssertEqual(logDelegate.entries.first?.2, "hello log")

        // 2. Convert APIs via ArrayBuffer bridge
        let convertResult = try await engine.evaluateJSON("""
        (() => {
            const raw = Convert.encodeUtf8('venera-tvos');
            const b64 = Convert.encodeBase64(raw);
            const decoded = Convert.decodeUtf8(Convert.decodeBase64(b64));
            const shaHex = Convert.hexEncode(Convert.sha256(raw));
            const hmacHex = Convert.hmacString(Convert.encodeUtf8('secret'), raw, 'sha256');
            const key = Convert.encodeUtf8('0123456789abcdef');
            const iv = Convert.encodeUtf8('fedcba9876543210');
            const block = Convert.encodeUtf8('0123456789abcdef');
            const decCbc = Convert.decodeUtf8(Convert.decryptAesCbc(Convert.encryptAesCbc(block, key, iv), key, iv));
            return { b64, decoded, shaHex, hmacHex, decCbc };
        })();
        """)
        XCTAssertEqual(convertResult.objectValue?["decoded"]?.stringValue, "venera-tvos")
        XCTAssertEqual(convertResult.objectValue?["decCbc"]?.stringValue, "0123456789abcdef")
        XCTAssertEqual(convertResult.objectValue?["shaHex"]?.stringValue?.count, 64)
        XCTAssertEqual(convertResult.objectValue?["hmacHex"]?.stringValue?.count, 64)

        // 3. Async Network + fetch + delay/setTimeout (plain arrays stay JSON, typed arrays stay binary)
        let networkResult = try await engine.evaluateJSON("""
        (async () => {
            const getRes = await Network.get('https://example.com/api', { 'X-Test': '1' });
            const postRes = await Network.post('https://example.com/post', {}, 'hello');
            await Network.post('https://example.com/json-nums', {}, [1, 2, 3]);
            await Network.post('https://example.com/json-bools', {}, [true, false]);
            await Network.post('https://example.com/bin-u8', {}, new Uint8Array([1, 2, 3]));
            const bytesRes = await Network.fetchBytes('GET', 'https://example.com/bin', {});
            const fetchRes = await fetch('https://example.com/bin2');
            const delayed = await new Promise((resolve) => setTimeout(() => resolve('woke'), 10));
            return {
                getStatus: getRes.status,
                getBody: JSON.parse(getRes.body),
                postBody: JSON.parse(postRes.body),
                bytesHex: Convert.hexEncode(bytesRes.body),
                fetchOk: fetchRes.ok,
                fetchText: await fetchRes.text(),
                delayed
            };
        })();
        """)
        XCTAssertEqual(networkResult.objectValue?["getStatus"]?.intValue, 200)
        XCTAssertEqual(networkResult.objectValue?["bytesHex"]?.stringValue, "414243")
        XCTAssertEqual(networkResult.objectValue?["fetchOk"]?.boolValue, true)
        XCTAssertEqual(networkResult.objectValue?["fetchText"]?.stringValue, "ABC")
        XCTAssertEqual(networkResult.objectValue?["delayed"]?.stringValue, "woke")
        let recordedReqs = await httpTransport.requests()
        let numArrayReq = recordedReqs.first { $0.url == "https://example.com/json-nums" }
        XCTAssertEqual(numArrayReq?.body, .json(.array([.int(1), .int(2), .int(3)])))
        let boolArrayReq = recordedReqs.first { $0.url == "https://example.com/json-bools" }
        XCTAssertEqual(boolArrayReq?.body, .json(.array([.bool(true), .bool(false)])))
        let u8Req = recordedReqs.first { $0.url == "https://example.com/bin-u8" }
        XCTAssertEqual(u8Req?.body, .data(Data([1, 2, 3])))

        // 4. Cookies (including empty domain fallback to URL host)
        let cookieResult = try await engine.evaluateJSON("""
        (() => {
            const url = 'https://example.com/comics';
            Network.setCookies(url, [
                new Cookie({ name: 'sid', value: 'xyz', domain: 'example.com' }),
                new Cookie({ name: 'empty_dom', value: 'fallback', domain: '' })
            ]);
            const beforeDelete = Network.getCookies(url);
            Network.deleteCookies(url);
            const afterDelete = Network.getCookies(url);
            return {
                beforeCount: beforeDelete.length,
                sid: beforeDelete[0]?.value,
                fallbackDomain: beforeDelete[1]?.domain,
                afterCount: afterDelete.length
            };
        })();
        """)
        XCTAssertEqual(cookieResult.objectValue?["beforeCount"]?.intValue, 2)
        XCTAssertEqual(cookieResult.objectValue?["sid"]?.stringValue, "xyz")
        XCTAssertEqual(cookieResult.objectValue?["fallbackDomain"]?.stringValue, "example.com")
        XCTAssertEqual(cookieResult.objectValue?["afterCount"]?.intValue, 0)

        // 5. HtmlDocument / HtmlElement / HtmlNode
        let htmlResult = try await engine.evaluateJSON("""
        (() => {
            const doc = new HtmlDocument('<div id="box"><a class="link" href="/1">One</a><!-- c --><span>Two</span></div>');
            const box = doc.getElementById('box');
            const link = box.querySelector('a.link');
            const nodes = box.nodes;
            const nodeTypes = nodes.map(n => n.type);
            const elFromNode = nodes[0].toElement();
            const out = {
                text: link.text,
                href: link.attributes.href,
                classes: link.classNames,
                nextText: link.nextElementSibling.text,
                nodeTypes,
                elTag: elFromNode.localName
            };
            doc.dispose();
            return out;
        })();
        """)
        XCTAssertEqual(htmlResult.objectValue?["text"]?.stringValue, "One")
        XCTAssertEqual(htmlResult.objectValue?["href"]?.stringValue, "/1")
        XCTAssertEqual(htmlResult.objectValue?["nextText"]?.stringValue, "Two")
        XCTAssertEqual(htmlResult.objectValue?["elTag"]?.stringValue, "a")

        // 6. ComicSource data, settings, isLogged, translate & UI
        try persistence.saveSetting(sourceKey: "demo", settingKey: "quality", value: .string("hd"))
        let uiAndData = try await engine.evaluateJSON("""
        (async () => {
            class DemoSource extends ComicSource {
                key = 'demo';
                name = 'Demo';
                settings = {
                    quality: { title: 'Quality', type: 'select', default: 'sd' },
                    fallbackOnly: { title: 'Fallback', type: 'switch', default: true }
                };
                translation = { zh_CN: { Quality: '画质' } };
            }
            const s = new DemoSource();
            ComicSource.sources.demo = s;
            s.saveData('token', 'abc123');
            const token = s.loadData('token');
            s.deleteData('token');
            const deleted = s.loadData('token');
            const q = s.loadSetting('quality');
            const fb = s.loadSetting('fallbackOnly');
            const translated = s.translate('Quality');

            UI.showMessage('toast');
            UI.showDialog('Notice', 'Body', [{ text: 'OK' }, { text: 'Confirm', style: 'filled', callback: () => {} }]);
            const lid = UI.showLoading(null);
            UI.cancelLoading(lid);
            const input = await UI.showInputDialog('Code', (v) => v === 'bad' ? 'Invalid' : null, null);
            const selected = await UI.showSelectDialog('Pick', ['A', 'B'], 0);
            const computed = await compute('(a, b) => a + b', 20, 22);
            return { token, deleted, q, fb, translated, isLogged: s.isLogged, input, selected, computed };
        })();
        """)
        XCTAssertEqual(uiAndData.objectValue?["token"]?.stringValue, "abc123")
        XCTAssertEqual(uiAndData.objectValue?["deleted"], .null)
        XCTAssertEqual(uiAndData.objectValue?["q"]?.stringValue, "hd")
        XCTAssertEqual(uiAndData.objectValue?["fb"]?.boolValue, true)
        XCTAssertEqual(uiAndData.objectValue?["translated"]?.stringValue, "画质")
        XCTAssertEqual(uiAndData.objectValue?["isLogged"]?.boolValue, false)
        XCTAssertEqual(uiAndData.objectValue?["input"]?.stringValue, "captcha-1234")
        XCTAssertEqual(uiAndData.objectValue?["selected"]?.intValue, 1)
        XCTAssertEqual(uiAndData.objectValue?["computed"]?.intValue, 42)
        XCTAssertEqual(uiDelegate.snapshotShownMessages(), ["toast"])
        for _ in 0..<20 where uiDelegate.snapshotDialogActionTexts().isEmpty {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(uiDelegate.snapshotDialogActionTexts().first, ["OK", "Confirm"])
        #else
        throw XCTSkip("Requires Apple JavaScriptCore framework")
        #endif
    }

    func testSaveDataSettingKeyThrowsJSException() async throws {
        #if canImport(JavaScriptCore)
        let engine = JSEngine(initScriptURL: Self.repoInitJSURL())
        try await engine.ensureInitialized()

        do {
            try await engine.evaluateVoid("""
            (() => {
                const s = new ComicSource();
                s.key = 'demo';
                s.saveData('setting', { a: 1 });
            })();
            """)
            XCTFail("Expected saving reserved 'setting' key to throw")
        } catch let error as AppError {
            guard case .jsException(let message) = error else {
                return XCTFail("Unexpected AppError: \(error)")
            }
            XCTAssertTrue(message.contains("setting is not allowed"))
        }
        #else
        throw XCTSkip("Requires Apple JavaScriptCore framework")
        #endif
    }

    func testLoadSettingSupportsMutatedPrimitiveAndMissingKeyAndLowercasesResponseHeaders() async throws {
        #if canImport(JavaScriptCore)
        let httpTransport = MockHTTPTransport { _ in
            JSHTTPResponse(
                statusCode: 200,
                headers: ["Set-Cookie": "my=cookie123; Path=/; HttpOnly", "Content-Type": "application/json"],
                bodyText: "{\"ok\":true}"
            )
        }
        let engine = JSEngine(
            initScriptURL: Self.repoInitJSURL(),
            dependencies: JSBridgeDependencies(httpTransport: httpTransport)
        )
        try await engine.ensureInitialized()

        let result = try await engine.evaluateJSON("""
        (async () => {
            class SampleSource extends ComicSource {
                key = 'copy_test';
                name = 'Copy Test';
                settings = {
                    base_url: { title: 'API', type: 'input', default: 'api.copy2000.online' }
                };
            }
            const s = new SampleSource();
            ComicSource.sources.copy_test = s;
            const initialBase = s.loadSetting('base_url');
            s.settings.base_url = 'api.2025copy.com';
            const mutatedBase = s.loadSetting('base_url');
            const missingType = typeof s.loadSetting('non_existent_key');

            const res = await Network.post('https://example.com/login', { 'content-type': 'application/x-www-form-urlencoded' }, 'a=1');
            return {
                initialBase,
                mutatedBase,
                missingType,
                setCookie: res.headers['set-cookie'],
                contentType: res.headers['content-type']
            };
        })();
        """)

        XCTAssertEqual(result.objectValue?["initialBase"]?.stringValue, "api.copy2000.online")
        XCTAssertEqual(result.objectValue?["mutatedBase"]?.stringValue, "api.2025copy.com")
        XCTAssertEqual(result.objectValue?["missingType"]?.stringValue, "undefined")
        XCTAssertEqual(result.objectValue?["setCookie"]?.stringValue, "my=cookie123; Path=/; HttpOnly")
        XCTAssertEqual(result.objectValue?["contentType"]?.stringValue, "application/json")
        #else
        throw XCTSkip("Requires Apple JavaScriptCore framework")
        #endif
    }
}
