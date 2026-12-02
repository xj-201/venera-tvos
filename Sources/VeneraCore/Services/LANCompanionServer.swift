import Foundation
#if canImport(Network)
import Network
#endif
#if canImport(CoreImage)
import CoreImage
#endif
#if canImport(CoreGraphics)
import CoreGraphics
#endif
#if canImport(Darwin)
import Darwin
#endif

/// Events emitted by `LANCompanionServer` when a mobile client imports credentials or uploads a `.js` source.
public enum LANCompanionEvent: Sendable, Hashable {
    case started(LANCompanionSessionInfo)
    case stopped
    case sessionImported(sourceKey: String, message: String)
    case sourceImported(ComicSourceDescriptor)
    case error(String)
}

/// Lightweight LAN HTTP/1.1 server (`NWListener`) + QR generator (`CIQRCodeGenerator`)
/// allowing mobile browsers on the same Wi-Fi/LAN to:
/// 1. Submit cookies / JSON cookies / `localStorage` for tvOS WebView-login comic sources.
/// 2. Upload Venera `.js` comic source files directly to Apple TV.
public actor LANCompanionServer {
    private let sourceManager: ComicSourceManager
    private let cookieStore: CookieStore
    private let networkClient: NetworkClient

    private var currentSession: LANCompanionSessionInfo?
    private var currentQRCodePNG: Data?
    private var observers: [UUID: AsyncStream<LANCompanionEvent>.Continuation] = [:]

    #if canImport(Network)
    private var listenerCoordinator: NWListenerCoordinator?
    #endif

    public init(
        sourceManager: ComicSourceManager,
        cookieStore: CookieStore,
        networkClient: NetworkClient? = nil
    ) {
        self.sourceManager = sourceManager
        self.cookieStore = cookieStore
        self.networkClient = networkClient ?? NetworkClient(cookieStore: cookieStore)
    }

    deinit {
        #if canImport(Network)
        listenerCoordinator?.stop()
        #endif
        for continuation in observers.values {
            continuation.finish()
        }
    }

    // MARK: - Lifecycle & Observation

    public var sessionInfo: LANCompanionSessionInfo? {
        currentSession
    }

    public var qrCodePNGData: Data? {
        currentQRCodePNG
    }

    /// Creates a multi-subscriber `AsyncStream` of companion server events.
    public func eventStream() -> AsyncStream<LANCompanionEvent> {
        let id = UUID()
        return AsyncStream { continuation in
            observers[id] = continuation
            if let currentSession, currentSession.isRunning {
                continuation.yield(.started(currentSession))
            }
            continuation.onTermination = { [weak self] _ in
                Task {
                    await self?.removeObserver(id)
                }
            }
        }
    }

    private func removeObserver(_ id: UUID) {
        observers.removeValue(forKey: id)
    }

    private func broadcast(_ event: LANCompanionEvent) {
        for continuation in observers.values {
            continuation.yield(event)
        }
    }

    /// Starts the LAN HTTP/1.1 server on an ephemeral (or specified) port with a fresh one-time token
    /// and generates a matching QR code PNG payload.
    @discardableResult
    public func start(
        targetSourceKey: String? = nil,
        preferredPort: UInt16 = 0
    ) async throws -> LANCompanionSessionInfo {
        await stop()

        let token = Self.generateSessionToken()
        #if canImport(Network)
        let coordinator = NWListenerCoordinator { [weak self] method, target, headers, body in
            guard let self else {
                return (503, "application/json; charset=utf-8", Data("{\"ok\":false,\"error\":\"Server unavailable\"}".utf8))
            }
            return await self.handleHTTPRequest(
                method: method,
                target: target,
                headers: headers,
                body: body
            )
        }
        let boundPort = try await coordinator.start(port: preferredPort)
        self.listenerCoordinator = coordinator

        let ip = Self.localIPv4Address() ?? "127.0.0.1"
        var urlComponents = URLComponents()
        urlComponents.scheme = "http"
        urlComponents.host = ip
        urlComponents.port = Int(boundPort)
        urlComponents.path = "/"
        var queryItems = [URLQueryItem(name: "token", value: token)]
        if let targetSourceKey, !targetSourceKey.isEmpty {
            queryItems.append(URLQueryItem(name: "source", value: targetSourceKey))
        }
        urlComponents.queryItems = queryItems
        let urlString = urlComponents.string ?? "http://\(ip):\(boundPort)/?token=\(token)"

        let session = LANCompanionSessionInfo(
            urlString: urlString,
            token: token,
            port: boundPort,
            targetSourceKey: targetSourceKey,
            isRunning: true,
            lastEventMessage: nil
        )
        self.currentSession = session
        self.currentQRCodePNG = Self.generateQRCodePNG(from: urlString, scale: 10)
        broadcast(.started(session))
        return session
        #else
        throw AppError.lanCompanionError("Network.framework is unavailable on this platform.")
        #endif
    }

    /// Stops the active LAN HTTP server and clears its one-time token session.
    public func stop() async {
        #if canImport(Network)
        listenerCoordinator?.stop()
        listenerCoordinator = nil
        #endif
        let wasRunning = currentSession?.isRunning ?? false
        currentSession = nil
        currentQRCodePNG = nil
        if wasRunning {
            broadcast(.stopped)
        }
    }

    /// Configures a deterministic test session without binding a real TCP socket.
    public func configureMockSessionForTesting(
        token: String,
        targetSourceKey: String? = nil,
        port: UInt16 = 8080
    ) -> LANCompanionSessionInfo {
        let session = LANCompanionSessionInfo(
            urlString: "http://127.0.0.1:\(port)/?token=\(token)",
            token: token,
            port: port,
            targetSourceKey: targetSourceKey,
            isRunning: true,
            lastEventMessage: nil
        )
        currentSession = session
        currentQRCodePNG = Self.generateQRCodePNG(from: session.urlString, scale: 8)
        return session
    }

    // MARK: - HTTP Request Router

    /// Processes a single HTTP/1.1 request and returns `(statusCode, contentType, bodyData)`.
    public func handleHTTPRequest(
        method: String,
        target: String,
        headers: [String: String],
        body: Data
    ) async -> (statusCode: Int, contentType: String, body: Data) {
        let normalizedMethod = method.uppercased()
        let parsedComponents = URLComponents(string: target)
        let path = parsedComponents?.path ?? target
        let queryItems = parsedComponents?.queryItems ?? []

        guard isAuthorized(headers: headers, queryItems: queryItems, body: body) else {
            return Self.jsonError(status: 403, message: "Invalid or missing companion token.")
        }

        switch (normalizedMethod, path) {
        case ("GET", "/"):
            let sources = await sourceManager.allSources
            let html = Self.renderCompanionHTML(
                token: currentSession?.token ?? "",
                sources: sources,
                targetSourceKey: currentSession?.targetSourceKey
            )
            return (200, "text/html; charset=utf-8", Data(html.utf8))

        case ("GET", "/api/sources"):
            let sources = await sourceManager.allSources
            let list = sources.map { descriptor in
                SourceSummaryDTO(
                    key: descriptor.key,
                    name: descriptor.name,
                    version: descriptor.version,
                    loginWebsite: descriptor.account?.loginWebsite,
                    cookieFields: descriptor.account?.cookieFields,
                    supportsCookieValidation: descriptor.account?.supportsCookieValidation ?? false,
                    isLoggedIn: sourceManager.isLoggedIn(sourceKey: descriptor.key)
                )
            }
            return Self.jsonResponse(status: 200, payload: SourcesResponseDTO(ok: true, sources: list))

        case ("POST", "/api/session"):
            return await handleSessionImport(body: body)

        case ("POST", "/api/source"):
            return await handleSourceUpload(headers: headers, body: body)

        case ("POST", "/api/source/url"):
            return await handleSourceURLInstall(body: body)

        case ("POST", "/api/index/fetch"):
            return await handleIndexFetch(body: body)

        default:
            return Self.jsonError(status: 404, message: "Not found")
        }
    }

    // MARK: - Route Implementations

    private func handleSessionImport(body: Data) async -> (Int, String, Data) {
        guard let request = try? JSONDecoder().decode(SessionImportRequestDTO.self, from: body) else {
            return Self.jsonError(status: 400, message: "Invalid JSON payload.")
        }

        let sourceKey = request.sourceKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sourceKey.isEmpty, let descriptor = await sourceManager.source(forKey: sourceKey) else {
            return Self.jsonError(status: 404, message: "Source '\(request.sourceKey)' not found.")
        }

        // Branch A: Explicit `cookieFields` validation (AccountConfig.loginWithCookies.validate)
        if let cookieValues = request.cookieValues,
           !cookieValues.isEmpty,
           descriptor.account?.supportsCookieValidation == true {
            do {
                let valid = try await sourceManager.parser.validateCookies(
                    sourceKey: sourceKey,
                    values: cookieValues
                )
                guard valid else {
                    return Self.jsonError(status: 400, message: "Cookie validation returned false for \(descriptor.name).")
                }
                let msg = "已为「\(descriptor.name)」导入并验证 Cookie 登录状态"
                updateLastEventMessage(msg)
                broadcast(.sessionImported(sourceKey: sourceKey, message: msg))
                return Self.jsonResponse(status: 200, payload: GenericOKResponseDTO(ok: true, message: msg))
            } catch {
                broadcast(.error(error.localizedDescription))
                return Self.jsonError(status: 400, message: error.localizedDescription)
            }
        }

        // Branch B: WebView Cookie / JSON / localStorage session import
        let linkDomainURL = descriptor.linkHandler?.domains.first.map { "https://\($0)" }
        let targetURLString = Self.nonEmpty(request.targetURL)
            ?? Self.nonEmpty(descriptor.account?.loginWebsite)
            ?? Self.nonEmpty(descriptor.account?.registerWebsite)
            ?? linkDomainURL
            ?? (descriptor.url.hasPrefix("http") ? descriptor.url : nil)
            ?? "https://localhost"

        let fallbackDomain = URL(string: targetURLString)?.host ?? ""
        var parsedCookies: [StoredCookie] = (request.cookies ?? []).map { item in
            StoredCookie(
                name: item.name,
                value: item.value,
                domain: (item.domain?.isEmpty == false) ? item.domain! : fallbackDomain,
                path: (item.path?.isEmpty == false) ? item.path! : "/",
                expires: item.expirationDate.map { Date(timeIntervalSince1970: $0) },
                isSecure: item.secure ?? false,
                isHTTPOnly: item.httpOnly ?? false
            )
        }

        var rawCookieHeader = Self.nonEmpty(request.rawCookieHeader)
        if parsedCookies.isEmpty, let raw = rawCookieHeader {
            if raw.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("["),
               let rawData = raw.data(using: .utf8),
               let jsonCookies = try? JSONDecoder().decode([CookieInputDTO].self, from: rawData) {
                parsedCookies = jsonCookies.map { item in
                    StoredCookie(
                        name: item.name,
                        value: item.value,
                        domain: (item.domain?.isEmpty == false) ? item.domain! : fallbackDomain,
                        path: (item.path?.isEmpty == false) ? item.path! : "/",
                        expires: item.expirationDate.map { Date(timeIntervalSince1970: $0) },
                        isSecure: item.secure ?? false,
                        isHTTPOnly: item.httpOnly ?? false
                    )
                }
                rawCookieHeader = nil
            } else {
                parsedCookies = CookieStore.parseCookieHeader(raw, domain: fallbackDomain)
            }
        }

        var localStorageMap = request.localStorage ?? [:]
        if localStorageMap.isEmpty,
           let rawLS = Self.nonEmpty(request.localStorageJSON),
           let rawLSData = rawLS.data(using: .utf8),
           let decodedObj = try? JSONDecoder().decode([String: SendableJSON].self, from: rawLSData) {
            for (k, v) in decodedObj {
                if let str = v.stringValue {
                    localStorageMap[k] = str
                } else if let encoded = try? JSONEncoder().encode(v),
                          let str = String(data: encoded, encoding: .utf8) {
                    localStorageMap[k] = str
                }
            }
        }

        guard !parsedCookies.isEmpty || !localStorageMap.isEmpty else {
            return Self.jsonError(status: 400, message: "Please provide Cookies or localStorage JSON.")
        }

        let payload = WebviewSessionImportPayload(
            sourceKey: sourceKey,
            targetURL: targetURLString,
            cookies: parsedCookies,
            rawCookieHeader: rawCookieHeader,
            localStorage: localStorageMap
        )

        do {
            try await sourceManager.parser.importWebviewSession(
                sourceKey: sourceKey,
                payload: payload,
                fallbackURL: descriptor.account?.loginWebsite
            )
            let msg = "已为「\(descriptor.name)」导入 \(parsedCookies.count) 条 Cookie 与 \(localStorageMap.count) 项 localStorage"
            updateLastEventMessage(msg)
            broadcast(.sessionImported(sourceKey: sourceKey, message: msg))
            return Self.jsonResponse(status: 200, payload: GenericOKResponseDTO(ok: true, message: msg))
        } catch {
            broadcast(.error(error.localizedDescription))
            return Self.jsonError(status: 400, message: error.localizedDescription)
        }
    }

    private func handleSourceUpload(headers: [String: String], body: Data) async -> (Int, String, Data) {
        let script: String
        let fileName: String

        if let jsonRequest = try? JSONDecoder().decode(SourceUploadRequestDTO.self, from: body) {
            script = jsonRequest.script
            fileName = jsonRequest.fileName
        } else if let rawText = String(data: body, encoding: .utf8),
                  !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            script = rawText
            fileName = headers["x-filename"] ?? "uploaded_source.js"
        } else {
            return Self.jsonError(status: 400, message: "Empty or invalid .js comic source payload.")
        }

        guard !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return Self.jsonError(status: 400, message: "JavaScript source content cannot be empty.")
        }

        if ComicSourceIndexParser.looksLikeIndexJSON(script) {
            return Self.jsonError(
                status: 400,
                message: "检测到粘贴内容是 index.json 索引配置而非单个 .js 漫画源源码，请使用上方「从漫画源仓库 (index.json) 安装」区域拉取或解析。"
            )
        }

        return await importSourceScript(script: script, fileName: fileName)
    }

    private func handleSourceURLInstall(body: Data) async -> (Int, String, Data) {
        guard let request = try? JSONDecoder().decode(SourceURLInstallRequestDTO.self, from: body),
              let urlString = Self.nonEmpty(request.url),
              let url = URL(string: urlString),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return Self.jsonError(status: 400, message: "请提供有效的 http/https .js 漫画源 URL。")
        }

        do {
            let response = try await networkClient.fetchData(
                url: urlString,
                method: "GET",
                headers: ["Cache-Control": "no-cache"]
            )
            guard (200..<300).contains(response.statusCode),
                  let script = String(data: response.data, encoding: .utf8),
                  !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw AppError.httpError(statusCode: response.statusCode, message: "无法从 URL 下载 .js 文件")
            }

            let fileName = Self.nonEmpty(request.fileName)
                ?? (url.lastPathComponent.isEmpty ? "source.js" : url.lastPathComponent)
            return await importSourceScript(script: script, fileName: fileName)
        } catch {
            broadcast(.error(error.localizedDescription))
            return Self.jsonError(status: 400, message: error.localizedDescription)
        }
    }

    private func handleIndexFetch(body: Data) async -> (Int, String, Data) {
        guard let request = try? JSONDecoder().decode(IndexFetchRequestDTO.self, from: body) else {
            return Self.jsonError(status: 400, message: "Invalid index fetch request.")
        }

        let indexURL = Self.nonEmpty(request.indexURL) ?? ComicSourceIndexParser.defaultIndexURL
        do {
            let payloadData: Data
            if let inlineJSON = Self.nonEmpty(request.indexJSON) {
                payloadData = Data(inlineJSON.utf8)
            } else {
                let response = try await networkClient.fetchData(
                    url: indexURL,
                    method: "GET",
                    headers: ["Cache-Control": "no-cache"]
                )
                guard (200..<300).contains(response.statusCode) else {
                    throw AppError.httpError(statusCode: response.statusCode, message: "拉取 index.json 失败")
                }
                payloadData = response.data
            }

            let entries = try ComicSourceIndexParser.parse(data: payloadData, indexURL: indexURL)
            let installedSources = await sourceManager.allSources
            let installedByKey = Dictionary(uniqueKeysWithValues: installedSources.map { ($0.key, $0) })

            let dtos = entries.map { entry in
                let installed = entry.key.flatMap { installedByKey[$0] }
                return IndexEntryDTO(
                    name: entry.name,
                    key: entry.key,
                    version: entry.version,
                    description: entry.description,
                    fileName: entry.fileName,
                    downloadURL: entry.downloadURL,
                    installed: installed != nil,
                    installedVersion: installed?.version
                )
            }
            return Self.jsonResponse(status: 200, payload: IndexFetchResponseDTO(ok: true, entries: dtos))
        } catch {
            return Self.jsonError(status: 400, message: error.localizedDescription)
        }
    }

    private func importSourceScript(script: String, fileName: String) async -> (Int, String, Data) {
        do {
            let descriptor = try await sourceManager.importSource(script: script, fileName: fileName)
            let msg = "已成功导入漫画源「\(descriptor.name)」(v\(descriptor.version))"
            updateLastEventMessage(msg)
            broadcast(.sourceImported(descriptor))
            return Self.jsonResponse(
                status: 200,
                payload: SourceImportResponseDTO(
                    ok: true,
                    message: msg,
                    sourceKey: descriptor.key,
                    sourceName: descriptor.name,
                    version: descriptor.version
                )
            )
        } catch {
            broadcast(.error(error.localizedDescription))
            return Self.jsonError(status: 400, message: error.localizedDescription)
        }
    }

    private func updateLastEventMessage(_ message: String) {
        guard let existing = currentSession else { return }
        currentSession = LANCompanionSessionInfo(
            urlString: existing.urlString,
            token: existing.token,
            port: existing.port,
            targetSourceKey: existing.targetSourceKey,
            isRunning: existing.isRunning,
            lastEventMessage: message
        )
    }

    private func isAuthorized(
        headers: [String: String],
        queryItems: [URLQueryItem],
        body: Data
    ) -> Bool {
        guard let expectedToken = currentSession?.token, !expectedToken.isEmpty else {
            return false
        }
        if let queryToken = queryItems.first(where: { $0.name == "token" })?.value,
           queryToken == expectedToken {
            return true
        }
        if let headerToken = headers["x-companion-token"], headerToken == expectedToken {
            return true
        }
        if !body.isEmpty,
           let tokenWrapper = try? JSONDecoder().decode(TokenOnlyDTO.self, from: body),
           tokenWrapper.token == expectedToken {
            return true
        }
        return false
    }

    // MARK: - QR Code Generation & LAN IP Discovery

    /// Renders a sharp QR code PNG image using CoreImage `CIQRCodeGenerator`.
    public static func generateQRCodePNG(from content: String, scale: CGFloat = 10) -> Data? {
        #if canImport(CoreImage) && canImport(CoreGraphics)
        guard let data = content.data(using: .utf8),
              let filter = CIFilter(name: "CIQRCodeGenerator") else {
            return nil
        }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let outputImage = filter.outputImage else {
            return nil
        }

        let clampedScale = max(1, scale)
        let transformed = outputImage.transformed(by: CGAffineTransform(scaleX: clampedScale, y: clampedScale))
        let context = CIContext(options: [.useSoftwareRenderer: false])
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        return context.pngRepresentation(of: transformed, format: .RGBA8, colorSpace: colorSpace)
        #else
        return nil
        #endif
    }

    /// Discovers the best active non-loopback IPv4 LAN address (e.g. Wi-Fi `en0` or Ethernet `en1`).
    public static func localIPv4Address() -> String? {
        #if canImport(Darwin)
        var addressList: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addressList) == 0, let firstAddr = addressList else {
            return nil
        }
        defer { freeifaddrs(addressList) }

        var preferredIP: String?
        var fallbackIP: String?

        var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = cursor {
            defer { cursor = current.pointee.ifa_next }
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            guard isUp && !isLoopback, let addr = current.pointee.ifa_addr else {
                continue
            }
            guard addr.pointee.sa_family == UInt8(AF_INET) else {
                continue
            }

            var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let result = getnameinfo(
                addr,
                socklen_t(addr.pointee.sa_len),
                &hostBuffer,
                socklen_t(hostBuffer.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            guard result == 0 else { continue }
            let ipBytes = hostBuffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
            let ip = String(decoding: ipBytes, as: UTF8.self)
            guard !ip.isEmpty, !ip.hasPrefix("169.254.") else { continue }

            let name = String(cString: current.pointee.ifa_name)
            if name == "en0" || name == "en1" {
                preferredIP = ip
                break
            } else if fallbackIP == nil {
                fallbackIP = ip
            }
        }
        return preferredIP ?? fallbackIP
        #else
        return nil
        #endif
    }

    // MARK: - Embedded Responsive Mobile HTML Page

    private static func renderCompanionHTML(
        token: String,
        sources: [ComicSourceDescriptor],
        targetSourceKey: String?
    ) -> String {
        let escapedToken = htmlEscape(token)
        let optionsHTML = sources.map { source in
            let selected = (source.key == targetSourceKey) ? " selected" : ""
            let website = htmlEscape(source.account?.loginWebsite ?? "")
            let fields = htmlEscape((source.account?.cookieFields ?? []).joined(separator: ","))
            let supportsValidate = (source.account?.supportsCookieValidation == true) ? "1" : "0"
            return """
            <option value="\(htmlEscape(source.key))" data-url="\(website)" data-fields="\(fields)" data-validate="\(supportsValidate)"\(selected)>\(htmlEscape(source.name)) (\(htmlEscape(source.key)))</option>
            """
        }.joined(separator: "\n")

        return """
        <!DOCTYPE html>
        <html lang="zh-CN">
        <head>
          <meta charset="utf-8" />
          <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1" />
          <title>Venera tvOS 局域网助手</title>
          <style>
            :root { color-scheme: light dark; --bg: #0f1115; --card: #191d24; --border: #2c3340; --text: #f3f5f8; --muted: #98a2b3; --accent: #3b82f6; --ok: #10b981; --err: #ef4444; }
            @media (prefers-color-scheme: light) { :root { --bg: #f4f6fa; --card: #ffffff; --border: #d0d7de; --text: #111827; --muted: #4b5563; --accent: #2563eb; } }
            * { box-sizing: border-box; }
            body { margin: 0; padding: 16px; font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif; background: var(--bg); color: var(--text); line-height: 1.5; }
            .wrap { max-width: 680px; margin: 0 auto; display: grid; gap: 16px; }
            .card { background: var(--card); border: 1px solid var(--border); border-radius: 16px; padding: 18px; }
            h1 { margin: 0 0 4px; font-size: 20px; }
            h2 { margin: 0 0 12px; font-size: 16px; }
            p.sub { margin: 0; color: var(--muted); font-size: 13px; }
            label { display: block; font-size: 13px; font-weight: 600; margin: 12px 0 6px; }
            select, input[type="text"], input[type="url"], textarea { width: 100%; padding: 10px 12px; border-radius: 10px; border: 1px solid var(--border); background: transparent; color: inherit; font-size: 14px; font-family: inherit; }
            textarea { min-height: 96px; font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 12px; }
            .btn { margin-top: 14px; width: 100%; padding: 12px 16px; border: 0; border-radius: 12px; background: var(--accent); color: #fff; font-size: 15px; font-weight: 600; cursor: pointer; }
            .btn-secondary { background: transparent; border: 1px solid var(--border); color: inherit; margin-top: 8px; }
            .status { margin-top: 12px; padding: 10px 12px; border-radius: 10px; font-size: 13px; display: none; }
            .status.ok { display: block; background: rgba(16,185,129,.15); color: var(--ok); }
            .status.err { display: block; background: rgba(239,68,68,.15); color: var(--err); }
            .hint { font-size: 12px; color: var(--muted); margin-top: 6px; }
            code { font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 12px; }
          </style>
        </head>
        <body>
          <div class="wrap">
            <div class="card">
              <h1>Venera tvOS 局域网助手</h1>
              <p class="sub">导入漫画源账号 Cookie / Session，或直接向 Apple TV 上传 .js 漫画源文件。</p>
            </div>

            <div class="card">
              <h2>1. 导入漫画源 Cookie / Session</h2>
              <label for="sourceSelect">选择漫画源</label>
              <select id="sourceSelect">
                \(optionsHTML)
              </select>
              <div id="loginLinkHint" class="hint"></div>

              <label for="targetURL">目标网址 (可选，用于匹配 Cookie 域名)</label>
              <input id="targetURL" type="url" placeholder="https://example.com" />

              <div id="cookieFieldsBox" style="display:none;"></div>

              <label for="rawCookie">Cookie 字符串或 Cookie JSON 数组</label>
              <textarea id="rawCookie" placeholder="session=abc; token=xyz  或  [{&quot;name&quot;:&quot;token&quot;,&quot;value&quot;:&quot;...&quot;,&quot;domain&quot;:&quot;.example.com&quot;}]"></textarea>

              <label for="localStorageInput">localStorage JSON (可选)</label>
              <textarea id="localStorageInput" placeholder="{&quot;token&quot;:&quot;...&quot;}"></textarea>
              <p class="hint">提示：浏览器控制台可执行 <code>copy(JSON.stringify(localStorage))</code> 复制。</p>

              <button class="btn" onclick="submitSession()">发送到 Apple TV</button>
              <div id="sessionStatus" class="status"></div>
            </div>

            <div class="card">
              <h2>2. 从漫画源仓库 (index.json) 安装</h2>
              <label for="indexURL">源列表索引 URL（默认 Venera 官方源库）</label>
              <input id="indexURL" type="url" value="\(htmlEscape(ComicSourceIndexParser.defaultIndexURL))" />
              <button class="btn" onclick="fetchIndexFromURL()">拉取源列表</button>
              <div id="indexStatus" class="status"></div>
              <div id="indexList" style="margin-top:12px; display:grid; gap:10px;"></div>
            </div>

            <div class="card">
              <h2>3. 上传单个 .js 漫画源文件</h2>
              <p class="hint">仅支持单个 <code>.js</code> 漫画源源码（若您复制的是 <code>index.json</code> 列表，也可直接粘贴在下方，系统会自动解析为安装列表）。</p>
              <label for="jsFile">选择本地 .js 文件</label>
              <input id="jsFile" type="file" accept=".js,text/javascript,application/javascript" onchange="readJSFile(this)" />

              <label for="jsFileName">文件名</label>
              <input id="jsFileName" type="text" placeholder="my_source.js" />

              <label for="jsScript">或粘贴 JavaScript 源码</label>
              <textarea id="jsScript" placeholder="class MySource extends ComicSource { ... }"></textarea>

              <button class="btn" onclick="submitSource()">上传并安装到 Apple TV</button>
              <div id="sourceStatus" class="status"></div>
            </div>
          </div>

          <script>
            const TOKEN = "\(escapedToken)";
            const sourceSelect = document.getElementById("sourceSelect");
            const targetURLInput = document.getElementById("targetURL");
            const loginLinkHint = document.getElementById("loginLinkHint");
            const cookieFieldsBox = document.getElementById("cookieFieldsBox");

            function syncSelectedSource() {
              const opt = sourceSelect.options[sourceSelect.selectedIndex];
              if (!opt) return;
              const loginURL = opt.getAttribute("data-url") || "";
              targetURLInput.value = loginURL;
              loginLinkHint.textContent = "";
              if (/^https?:\\/\\//i.test(loginURL)) {
                loginLinkHint.appendChild(document.createTextNode("登录地址："));
                const link = document.createElement("a");
                link.href = loginURL;
                link.target = "_blank";
                link.rel = "noopener noreferrer";
                link.textContent = loginURL;
                loginLinkHint.appendChild(link);
              }
              const fieldsRaw = opt.getAttribute("data-fields") || "";
              const validate = opt.getAttribute("data-validate") === "1";
              cookieFieldsBox.innerHTML = "";
              if (validate && fieldsRaw) {
                cookieFieldsBox.style.display = "block";
                fieldsRaw.split(",").forEach((name, idx) => {
                  const lbl = document.createElement("label");
                  lbl.textContent = "Cookie 字段: " + name;
                  const inp = document.createElement("input");
                  inp.type = "text";
                  inp.dataset.cookieFieldIndex = String(idx);
                  inp.placeholder = name;
                  cookieFieldsBox.appendChild(lbl);
                  cookieFieldsBox.appendChild(inp);
                });
              } else {
                cookieFieldsBox.style.display = "none";
              }
            }
            sourceSelect.addEventListener("change", syncSelectedSource);
            syncSelectedSource();

            function showStatus(id, ok, text) {
              const el = document.getElementById(id);
              el.className = "status " + (ok ? "ok" : "err");
              el.textContent = text;
            }

            async function refreshSourceSelect(selectKey) {
              try {
                const res = await fetch("/api/sources?token=" + encodeURIComponent(TOKEN));
                const json = await res.json();
                if (!res.ok || !json.ok || !Array.isArray(json.sources)) return;
                const previous = selectKey || sourceSelect.value;
                sourceSelect.innerHTML = "";
                json.sources.forEach(s => {
                  const opt = document.createElement("option");
                  opt.value = s.key;
                  opt.textContent = s.name + " (" + s.key + ")";
                  opt.setAttribute("data-url", s.loginWebsite || "");
                  opt.setAttribute("data-fields", (s.cookieFields || []).join(","));
                  opt.setAttribute("data-validate", s.supportsCookieValidation ? "1" : "0");
                  if (s.key === previous) opt.selected = true;
                  sourceSelect.appendChild(opt);
                });
                syncSelectedSource();
              } catch (_) {}
            }

            async function submitSession() {
              const sourceKey = sourceSelect.value;
              if (!sourceKey) {
                showStatus("sessionStatus", false, "请先选择一个已安装的漫画源。");
                return;
              }
              const fieldInputs = cookieFieldsBox.querySelectorAll("input[data-cookie-field-index]");
              const cookieValues = Array.from(fieldInputs).map(i => i.value.trim()).filter(Boolean);
              const payload = {
                token: TOKEN,
                sourceKey: sourceKey,
                targetURL: targetURLInput.value.trim() || null,
                rawCookieHeader: document.getElementById("rawCookie").value.trim() || null,
                localStorageJSON: document.getElementById("localStorageInput").value.trim() || null,
                cookieValues: cookieValues.length === fieldInputs.length && fieldInputs.length > 0 ? cookieValues : null
              };
              try {
                const res = await fetch("/api/session?token=" + encodeURIComponent(TOKEN), {
                  method: "POST",
                  headers: { "Content-Type": "application/json", "X-Companion-Token": TOKEN },
                  body: JSON.stringify(payload)
                });
                const json = await res.json();
                showStatus("sessionStatus", res.ok && json.ok, json.message || json.error || "完成");
              } catch (e) {
                showStatus("sessionStatus", false, String(e));
              }
            }

            async function fetchIndexFromURL(inlineJSON) {
              const indexURL = document.getElementById("indexURL").value.trim();
              showStatus("indexStatus", true, "正在加载漫画源列表…");
              try {
                const res = await fetch("/api/index/fetch?token=" + encodeURIComponent(TOKEN), {
                  method: "POST",
                  headers: { "Content-Type": "application/json", "X-Companion-Token": TOKEN },
                  body: JSON.stringify({
                    token: TOKEN,
                    indexURL: indexURL || null,
                    indexJSON: inlineJSON || null
                  })
                });
                const json = await res.json();
                if (!res.ok || !json.ok) {
                  showStatus("indexStatus", false, json.error || "拉取源列表失败");
                  return;
                }
                renderIndexEntries(json.entries || []);
                showStatus("indexStatus", true, "已加载 " + (json.entries || []).length + " 个漫画源，点击即可安装到 Apple TV。");
              } catch (e) {
                showStatus("indexStatus", false, String(e));
              }
            }

            function renderIndexEntries(entries) {
              const container = document.getElementById("indexList");
              container.innerHTML = "";
              entries.forEach(entry => {
                const row = document.createElement("div");
                row.style.cssText = "border:1px solid var(--border);border-radius:12px;padding:12px;display:flex;justify-content:space-between;align-items:center;gap:12px;";

                const info = document.createElement("div");
                info.style.cssText = "min-width:0;flex:1;";

                const title = document.createElement("div");
                title.style.cssText = "font-weight:600;font-size:14px;";
                title.textContent = entry.name + (entry.version ? " (v" + entry.version + ")" : "");
                info.appendChild(title);

                if (entry.description) {
                  const desc = document.createElement("div");
                  desc.className = "hint";
                  desc.textContent = entry.description;
                  info.appendChild(desc);
                }

                const btn = document.createElement("button");
                btn.className = "btn";
                btn.style.cssText = "width:auto;margin-top:0;padding:8px 14px;font-size:13px;flex-shrink:0;";
                btn.textContent = entry.installed ? "重新安装" : "安装";
                btn.onclick = async () => {
                  btn.disabled = true;
                  btn.textContent = "安装中…";
                  try {
                    const res = await fetch("/api/source/url?token=" + encodeURIComponent(TOKEN), {
                      method: "POST",
                      headers: { "Content-Type": "application/json", "X-Companion-Token": TOKEN },
                      body: JSON.stringify({
                        token: TOKEN,
                        url: entry.downloadURL,
                        fileName: entry.fileName || null
                      })
                    });
                    const json = await res.json();
                    if (res.ok && json.ok) {
                      btn.textContent = "已安装";
                      showStatus("indexStatus", true, json.message || "安装成功");
                      await refreshSourceSelect(json.sourceKey);
                    } else {
                      btn.textContent = "重试";
                      showStatus("indexStatus", false, json.error || "安装失败");
                    }
                  } catch (e) {
                    btn.textContent = "重试";
                    showStatus("indexStatus", false, String(e));
                  } finally {
                    btn.disabled = false;
                  }
                };

                row.appendChild(info);
                row.appendChild(btn);
                container.appendChild(row);
              });
            }

            function readJSFile(input) {
              const file = input.files && input.files[0];
              if (!file) return;
              document.getElementById("jsFileName").value = file.name;
              const reader = new FileReader();
              reader.onload = () => {
                document.getElementById("jsScript").value = String(reader.result || "");
              };
              reader.readAsText(file);
            }

            async function submitSource() {
              const fileName = document.getElementById("jsFileName").value.trim() || "uploaded_source.js";
              const script = document.getElementById("jsScript").value;
              const trimmed = script.trim();
              if (!trimmed) {
                showStatus("sourceStatus", false, "请先选择或粘贴 .js 漫画源内容。");
                return;
              }
              if (trimmed.startsWith("[") || trimmed.startsWith("{")) {
                await fetchIndexFromURL(trimmed);
                showStatus("sourceStatus", true, "检测到您粘贴的是 index.json 索引，已为您在上方「从漫画源仓库安装」区域解析出源列表。");
                return;
              }
              try {
                const res = await fetch("/api/source?token=" + encodeURIComponent(TOKEN), {
                  method: "POST",
                  headers: { "Content-Type": "application/json", "X-Companion-Token": TOKEN },
                  body: JSON.stringify({ token: TOKEN, fileName, script })
                });
                const json = await res.json();
                showStatus("sourceStatus", res.ok && json.ok, json.message || json.error || "上传完成");
                if (res.ok && json.ok) {
                  await refreshSourceSelect(json.sourceKey);
                }
              } catch (e) {
                showStatus("sourceStatus", false, String(e));
              }
            }
          </script>
        </body>
        </html>
        """
    }

    // MARK: - Small Utilities

    private static func generateSessionToken() -> String {
        let raw = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        return String(raw.prefix(16))
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func htmlEscape(_ string: String) -> String {
        string
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    private static func jsonResponse<T: Encodable>(status: Int, payload: T) -> (Int, String, Data) {
        let data = (try? JSONEncoder().encode(payload)) ?? Data("{}".utf8)
        return (status, "application/json; charset=utf-8", data)
    }

    private static func jsonError(status: Int, message: String) -> (Int, String, Data) {
        jsonResponse(status: status, payload: GenericErrorResponseDTO(ok: false, error: message))
    }
}

// MARK: - DTOs

private struct TokenOnlyDTO: Decodable {
    let token: String?
}

private struct CookieInputDTO: Decodable {
    let name: String
    let value: String
    let domain: String?
    let path: String?
    let expirationDate: Double?
    let secure: Bool?
    let httpOnly: Bool?
}

private struct SessionImportRequestDTO: Decodable {
    let token: String?
    let sourceKey: String
    let targetURL: String?
    let rawCookieHeader: String?
    let cookies: [CookieInputDTO]?
    let localStorage: [String: String]?
    let localStorageJSON: String?
    let cookieValues: [String]?
}

private struct SourceUploadRequestDTO: Decodable {
    let token: String?
    let fileName: String
    let script: String
}

private struct SourceURLInstallRequestDTO: Decodable {
    let token: String?
    let url: String
    let fileName: String?
}

private struct IndexFetchRequestDTO: Decodable {
    let token: String?
    let indexURL: String?
    let indexJSON: String?
}

private struct IndexEntryDTO: Encodable {
    let name: String
    let key: String?
    let version: String?
    let description: String?
    let fileName: String?
    let downloadURL: String
    let installed: Bool
    let installedVersion: String?
}

private struct IndexFetchResponseDTO: Encodable {
    let ok: Bool
    let entries: [IndexEntryDTO]
}

private struct SourceSummaryDTO: Encodable {
    let key: String
    let name: String
    let version: String
    let loginWebsite: String?
    let cookieFields: [String]?
    let supportsCookieValidation: Bool
    let isLoggedIn: Bool
}

private struct SourcesResponseDTO: Encodable {
    let ok: Bool
    let sources: [SourceSummaryDTO]
}

private struct GenericOKResponseDTO: Encodable {
    let ok: Bool
    let message: String
}

private struct GenericErrorResponseDTO: Encodable {
    let ok: Bool
    let error: String
}

private struct SourceImportResponseDTO: Encodable {
    let ok: Bool
    let message: String
    let sourceKey: String
    let sourceName: String
    let version: String
}

// MARK: - Queue-Confined NWListener HTTP/1.1 Server

#if canImport(Network)
private final class NWListenerCoordinator: @unchecked Sendable {
    typealias RequestHandler = @Sendable (
        _ method: String,
        _ target: String,
        _ headers: [String: String],
        _ body: Data
    ) async -> (statusCode: Int, contentType: String, body: Data)

    private let queue = DispatchQueue(label: "com.venera.lancompanion.http", qos: .userInitiated)
    private let requestHandler: RequestHandler
    private var listener: NWListener?

    init(requestHandler: @escaping RequestHandler) {
        self.requestHandler = requestHandler
    }

    func start(port: UInt16) async throws -> UInt16 {
        try await withCheckedThrowingContinuation { continuation in
            let once = ListenerOnceContinuation<UInt16>(continuation)
            queue.async { [self] in
                do {
                    let params = NWParameters.tcp
                    params.allowLocalEndpointReuse = true
                    let nwPort: NWEndpoint.Port = (port == 0) ? .any : (NWEndpoint.Port(rawValue: port) ?? .any)
                    let listener = try NWListener(using: params, on: nwPort)
                    self.listener = listener

                    listener.stateUpdateHandler = { [weak self] state in
                        switch state {
                        case .ready:
                            let boundPort = self?.listener?.port?.rawValue ?? port
                            once.resume(returning: boundPort)
                        case .failed(let error):
                            once.resume(throwing: AppError.lanCompanionError(error.localizedDescription))
                        case .cancelled:
                            once.resume(throwing: AppError.cancelled)
                        default:
                            break
                        }
                    }

                    listener.newConnectionHandler = { [weak self] connection in
                        self?.handleConnection(ConnectionBox(connection))
                    }

                    listener.start(queue: self.queue)
                } catch {
                    once.resume(throwing: AppError.lanCompanionError(error.localizedDescription))
                }
            }
        }
    }

    func stop() {
        queue.async { [self] in
            listener?.cancel()
            listener = nil
        }
    }

    private func handleConnection(_ connectionBox: ConnectionBox) {
        connectionBox.connection.start(queue: queue)
        receiveHTTPRequest(on: connectionBox, buffer: Data())
    }

    private func receiveHTTPRequest(on connectionBox: ConnectionBox, buffer: Data) {
        let maxRequestSize = 8 * 1024 * 1024
        connectionBox.connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] chunk, _, isComplete, error in
            guard let self else {
                connectionBox.connection.cancel()
                return
            }
            if error != nil {
                connectionBox.connection.cancel()
                return
            }

            var accumulated = buffer
            if let chunk {
                accumulated.append(chunk)
            }

            if accumulated.count > maxRequestSize {
                self.sendResponse(
                    statusCode: 413,
                    contentType: "application/json; charset=utf-8",
                    body: Data("{\"ok\":false,\"error\":\"Payload too large\"}".utf8),
                    on: connectionBox
                )
                return
            }

            switch Self.tryParseHTTPRequest(from: accumulated, maxRequestSize: maxRequestSize) {
            case .parsed(let parsed):
                let handler = self.requestHandler
                Task {
                    let response = await handler(
                        parsed.method,
                        parsed.target,
                        parsed.headers,
                        parsed.body
                    )
                    self.queue.async {
                        self.sendResponse(
                            statusCode: response.statusCode,
                            contentType: response.contentType,
                            body: response.body,
                            on: connectionBox
                        )
                    }
                }
                return

            case .invalid(let statusCode, let message):
                let encoded = (try? JSONSerialization.data(withJSONObject: ["ok": false, "error": message]))
                    ?? Data("{\"ok\":false,\"error\":\"Invalid HTTP request\"}".utf8)
                self.sendResponse(
                    statusCode: statusCode,
                    contentType: "application/json; charset=utf-8",
                    body: encoded,
                    on: connectionBox
                )
                return

            case .incomplete:
                break
            }

            if isComplete {
                self.sendResponse(
                    statusCode: 400,
                    contentType: "application/json; charset=utf-8",
                    body: Data("{\"ok\":false,\"error\":\"Incomplete HTTP request\"}".utf8),
                    on: connectionBox
                )
                return
            }

            self.receiveHTTPRequest(on: connectionBox, buffer: accumulated)
        }
    }

    private func sendResponse(
        statusCode: Int,
        contentType: String,
        body: Data,
        on connectionBox: ConnectionBox
    ) {
        let reason: String
        switch statusCode {
        case 200: reason = "OK"
        case 400: reason = "Bad Request"
        case 403: reason = "Forbidden"
        case 404: reason = "Not Found"
        case 413: reason = "Payload Too Large"
        case 503: reason = "Service Unavailable"
        default: reason = "Error"
        }

        let headerText =
            "HTTP/1.1 \(statusCode) \(reason)\r\n" +
            "Content-Type: \(contentType)\r\n" +
            "Content-Length: \(body.count)\r\n" +
            "Cache-Control: no-store\r\n" +
            "Connection: close\r\n\r\n"

        var payload = Data(headerText.utf8)
        payload.append(body)

        connectionBox.connection.send(content: payload, completion: .contentProcessed { _ in
            connectionBox.connection.cancel()
        })
    }

    private enum HTTPParseResult {
        case incomplete
        case invalid(statusCode: Int, message: String)
        case parsed(ParsedHTTPRequest)
    }

    private struct ParsedHTTPRequest {
        let method: String
        let target: String
        let headers: [String: String]
        let body: Data
    }

    private static func tryParseHTTPRequest(from data: Data, maxRequestSize: Int) -> HTTPParseResult {
        let separator = Data("\r\n\r\n".utf8)
        guard let range = data.range(of: separator) else {
            return .incomplete
        }

        let headerData = data[..<range.lowerBound]
        guard let headerString = String(data: headerData, encoding: .utf8) else {
            return .invalid(statusCode: 400, message: "Malformed HTTP header encoding")
        }

        let lines = headerString.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            return .invalid(statusCode: 400, message: "Missing HTTP request line")
        }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else {
            return .invalid(statusCode: 400, message: "Malformed HTTP request line")
        }

        let method = String(parts[0])
        let target = String(parts[1])

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces).lowercased()
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }

        let contentLength: Int
        if let rawLength = headers["content-length"] {
            guard let parsedLength = Int(rawLength), parsedLength >= 0 else {
                return .invalid(statusCode: 400, message: "Invalid Content-Length header")
            }
            guard parsedLength <= maxRequestSize else {
                return .invalid(statusCode: 413, message: "Payload too large")
            }
            contentLength = parsedLength
        } else {
            contentLength = 0
        }

        let bodyStart = range.upperBound
        let availableBody = data[bodyStart...]
        guard availableBody.count >= contentLength else {
            return .incomplete
        }

        let exactBody = Data(availableBody.prefix(contentLength))
        return .parsed(ParsedHTTPRequest(method: method, target: target, headers: headers, body: exactBody))
    }
}

private final class ConnectionBox: @unchecked Sendable {
    let connection: NWConnection
    init(_ connection: NWConnection) { self.connection = connection }
}

private final class ListenerOnceContinuation<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, any Error>?

    init(_ continuation: CheckedContinuation<T, any Error>) {
        self.continuation = continuation
    }

    func resume(returning value: T) {
        lock.lock()
        let current = continuation
        continuation = nil
        lock.unlock()
        current?.resume(returning: value)
    }

    func resume(throwing error: any Error) {
        lock.lock()
        let current = continuation
        continuation = nil
        lock.unlock()
        current?.resume(throwing: error)
    }
}
#endif
