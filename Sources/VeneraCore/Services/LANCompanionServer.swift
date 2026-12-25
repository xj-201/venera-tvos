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

/// Events emitted by `LANCompanionServer` when a mobile client imports credentials, uploads a `.js` source,
/// or imports a local bookshelf backup.
public enum LANCompanionEvent: Sendable, Hashable {
    case started(LANCompanionSessionInfo)
    case stopped
    case sessionImported(sourceKey: String, message: String)
    case sourceImported(ComicSourceDescriptor)
    case localBookshelfImported(message: String)
    case error(String)
}

/// Lightweight LAN HTTP/1.1 server (`NWListener`) + QR generator (`CIQRCodeGenerator`)
/// allowing mobile browsers on the same Wi-Fi/LAN to:
/// 1. Submit cookies / JSON cookies / `localStorage` for tvOS WebView-login comic sources.
/// 2. Upload Venera `.js` comic source files directly to Apple TV.
/// 3. Export / import a JSON backup of the local bookshelf.
public actor LANCompanionServer {
    private let sourceManager: ComicSourceManager
    private let cookieStore: CookieStore
    private let networkClient: NetworkClient
    private let localBookshelfStore: LocalBookshelfStore?

    private var currentSession: LANCompanionSessionInfo?
    private var currentQRCodePNG: Data?
    private var observers: [UUID: AsyncStream<LANCompanionEvent>.Continuation] = [:]

    /// Session TTL bookkeeping. Kept as actor state (not on the public
    /// `LANCompanionSessionInfo` DTO) so the public session model and its JSON
    /// contract stay unchanged — see WP-10B report.
    private var sessionCreatedAt: Date?
    private var sessionExpiresAt: Date?
    /// Injectable clock for deterministic tests; `nil` means real time. Never
    /// sleeps or waits — tests advance this value directly.
    private var testClock: Date?

    #if canImport(Network)
    private var listenerCoordinator: NWListenerCoordinator?
    #endif

    public init(
        sourceManager: ComicSourceManager,
        cookieStore: CookieStore,
        networkClient: NetworkClient? = nil,
        localBookshelfStore: LocalBookshelfStore? = nil
    ) {
        self.sourceManager = sourceManager
        self.cookieStore = cookieStore
        self.networkClient = networkClient ?? NetworkClient(cookieStore: cookieStore)
        self.localBookshelfStore = localBookshelfStore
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

        let session = installSession(
            token: token,
            port: boundPort,
            targetSourceKey: targetSourceKey,
            urlString: urlString,
            qrScale: 10
        )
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
        // A stopped session has no valid token or deadline; a restart installs a
        // fresh pair, so any token from the previous session fails immediately.
        sessionCreatedAt = nil
        sessionExpiresAt = nil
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
        return installSession(
            token: token,
            port: port,
            targetSourceKey: targetSourceKey,
            urlString: "http://127.0.0.1:\(port)/?token=\(token)",
            qrScale: 8
        )
    }

    /// Simulates a fresh `stop()` -> `start()` session without binding a socket.
    /// Uses the same token generator and TTL assembly as the real `start()` path,
    /// so restart semantics (new token + new deadline) are covered by tests.
    func startMockSessionForTesting(
        targetSourceKey: String? = nil,
        port: UInt16 = 8080
    ) -> LANCompanionSessionInfo {
        let token = Self.generateSessionToken()
        return installSession(
            token: token,
            port: port,
            targetSourceKey: targetSourceKey,
            urlString: "http://127.0.0.1:\(port)/?token=\(token)",
            qrScale: 8
        )
    }

    /// Overrides the session clock for deterministic tests. `nil` restores real time.
    func setClockForTesting(_ date: Date?) {
        testClock = date
    }

    var currentDate: Date {
        testClock ?? Date()
    }

    /// Exposes the internal session deadline for deterministic tests without
    /// changing the public `LANCompanionSessionInfo` JSON/schema contract.
    var sessionDeadlineForTesting: (createdAt: Date?, expiresAt: Date?) {
        (sessionCreatedAt, sessionExpiresAt)
    }

    /// Single assembly point for every session (real, mock and restart). This is
    /// where creation time and expiry are stamped, so no caller can forget them.
    private func installSession(
        token: String,
        port: UInt16,
        targetSourceKey: String?,
        urlString: String,
        qrScale: CGFloat
    ) -> LANCompanionSessionInfo {
        let created = currentDate
        sessionCreatedAt = created
        sessionExpiresAt = created.addingTimeInterval(LANLifecycleDefaults.sessionTTL)
        let session = LANCompanionSessionInfo(
            urlString: urlString,
            token: token,
            port: port,
            targetSourceKey: targetSourceKey,
            isRunning: true,
            lastEventMessage: nil
        )
        currentSession = session
        currentQRCodePNG = Self.generateQRCodePNG(from: urlString, scale: qrScale)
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

        switch authorizationStatus(headers: headers, queryItems: queryItems, body: body) {
        case .authorized:
            break
        case .expired:
            return Self.jsonError(
                status: 403,
                message: "Companion session has expired. Restart the LAN companion to get a new QR code."
            )
        case .invalidToken:
            return Self.jsonError(status: 403, message: "Invalid or missing companion token.")
        }

        switch (normalizedMethod, path) {
        case ("GET", "/"):
            let sources = await sourceManager.allSources
            let html = LANCompanionPageRenderer.render(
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

        case ("GET", "/api/local-bookshelf/export"):
            return await handleLocalBookshelfExport()

        case ("POST", "/api/local-bookshelf/import"):
            return await handleLocalBookshelfImport(body: body)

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

        if Task.isCancelled { return Self.clientGoneResponse() }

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

        // Re-check right before the mutating import in case cancellation arrived
        // while parsing cookies / localStorage above.
        if Task.isCancelled { return Self.clientGoneResponse() }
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
              let urlString = Self.nonEmpty(request.url) else {
            return Self.jsonError(status: 400, message: "请提供有效的 http/https .js 漫画源 URL。")
        }
        // WP-10C: reject non-http(s) schemes and unparseable URLs before any request.
        let url: URL
        do {
            url = try Self.validatedDownloadURL(urlString, purpose: ".js 漫画源")
        } catch {
            return Self.jsonError(status: 400, message: "请提供有效的 http/https .js 漫画源 URL。")
        }

        if Task.isCancelled { return Self.clientGoneResponse() }
        do {
            // WP-10C: `.lanSource` (16 MiB) instead of the default `.image` (64 MiB);
            // the budget is enforced byte-by-byte by NetworkClient, including after redirects.
            let response = try await networkClient.fetchData(
                url: urlString,
                method: "GET",
                headers: ["Cache-Control": "no-cache"],
                budget: .lanSource
            )
            guard (200..<300).contains(response.statusCode) else {
                throw Self.downloadHTTPError(statusCode: response.statusCode, purpose: ".js 漫画源")
            }
            guard !Self.looksLikeHTMLErrorBody(
                contentType: response.headers["content-type"],
                body: response.data
            ) else {
                throw AppError.invalidResponse("下载内容是 HTML 错误页而非 .js 源码，已拒绝导入。")
            }
            guard let script = String(data: response.data, encoding: .utf8),
                  !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw AppError.invalidResponse("下载内容不是有效的 UTF-8 .js 源码。")
            }
            // An index.json served from a .js URL is a catalog, not a single plugin.
            guard !ComicSourceIndexParser.looksLikeIndexJSON(script) else {
                return Self.jsonError(
                    status: 400,
                    message: "下载内容是 index.json 索引而非单个 .js 漫画源源码，请改用索引安装。"
                )
            }

            // Everything above is validated before importSourceScript touches disk;
            // ComicSourceManager.importSource removes any file it wrote if parsing fails.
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

        if Task.isCancelled { return Self.clientGoneResponse() }
        let indexURL = Self.nonEmpty(request.indexURL) ?? ComicSourceIndexParser.defaultIndexURL
        do {
            let payloadData: Data
            if let inlineJSON = Self.nonEmpty(request.indexJSON) {
                payloadData = Data(inlineJSON.utf8)
            } else {
                // WP-10C: only http(s) indexes may be fetched; validate before any request.
                try Self.validatedDownloadURL(indexURL, purpose: "index.json 索引")
                // WP-10C: `.lanIndex` (16 MiB) instead of the default `.image` (64 MiB).
                let response = try await networkClient.fetchData(
                    url: indexURL,
                    method: "GET",
                    headers: ["Cache-Control": "no-cache"],
                    budget: .lanIndex
                )
                guard (200..<300).contains(response.statusCode) else {
                    throw Self.downloadHTTPError(statusCode: response.statusCode, purpose: "index.json 索引")
                }
                guard !Self.looksLikeHTMLErrorBody(
                    contentType: response.headers["content-type"],
                    body: response.data
                ) else {
                    throw AppError.invalidResponse("拉取到 HTML 错误页而非 index.json，已拒绝解析。")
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

    private func handleLocalBookshelfExport() async -> (Int, String, Data) {
        guard let localBookshelfStore else {
            return Self.jsonError(status: 503, message: "本地书架不可用。")
        }
        do {
            let backup = try await localBookshelfStore.exportBackup()
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .secondsSince1970
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(backup)
            return (200, "application/json; charset=utf-8", data)
        } catch {
            return Self.jsonError(status: 500, message: error.localizedDescription)
        }
    }

    private func handleLocalBookshelfImport(body: Data) async -> (Int, String, Data) {
        guard let localBookshelfStore else {
            return Self.jsonError(status: 503, message: "本地书架不可用。")
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let request = try? decoder.decode(LocalBookshelfImportRequestDTO.self, from: body)
        let backup: LocalBookshelfBackup?
        if let inline = request?.backup {
            backup = inline
        } else {
            backup = try? decoder.decode(LocalBookshelfBackup.self, from: body)
        }
        guard let backup else {
            return Self.jsonError(status: 400, message: "无效的本地书架备份 JSON。")
        }
        if Task.isCancelled { return Self.clientGoneResponse() }

        do {
            let summary = try await localBookshelfStore.importBackup(
                backup,
                replaceExisting: request?.replace ?? false
            )
            let msg = "已导入本地书架备份：\(summary.folderCount) 个文件夹、\(summary.comicCount) 本漫画"
            updateLastEventMessage(msg)
            broadcast(.localBookshelfImported(message: msg))
            return Self.jsonResponse(
                status: 200,
                payload: LocalBookshelfImportResponseDTO(
                    ok: true,
                    message: msg,
                    folderCount: summary.folderCount,
                    comicCount: summary.comicCount
                )
            )
        } catch {
            broadcast(.error(error.localizedDescription))
            return Self.jsonError(status: 400, message: error.localizedDescription)
        }
    }

    private func importSourceScript(script: String, fileName: String) async -> (Int, String, Data) {
        if Task.isCancelled { return Self.clientGoneResponse() }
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

    private enum SessionAuthorization {
        case authorized
        case invalidToken
        case expired
    }

    /// Authorization now distinguishes an expired session from a bad token so
    /// callers and tests get an unambiguous, diagnosable rejection reason.
    private func authorizationStatus(
        headers: [String: String],
        queryItems: [URLQueryItem],
        body: Data
    ) -> SessionAuthorization {
        guard let session = currentSession, !session.token.isEmpty else {
            return .invalidToken
        }
        // Checked before token matching: even a correct token from an old QR code
        // must be refused once the deadline has passed.
        if let expiresAt = sessionExpiresAt, currentDate >= expiresAt {
            return .expired
        }
        let expectedToken = session.token
        if let queryToken = queryItems.first(where: { $0.name == "token" })?.value,
           queryToken == expectedToken {
            return .authorized
        }
        if let headerToken = headers["x-companion-token"], headerToken == expectedToken {
            return .authorized
        }
        if !body.isEmpty,
           let tokenWrapper = try? JSONDecoder().decode(TokenOnlyDTO.self, from: body),
           tokenWrapper.token == expectedToken {
            return .authorized
        }
        return .invalidToken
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

    // MARK: - Download safety (WP-10C)

    /// Only these two schemes may be fetched. `file`, `ftp`, `data:`, `javascript:` and
    /// scheme-less strings are refused before any `URLRequest` is built, so no request
    /// ever leaves the process for a non-http(s) URL.
    private static func isAllowedDownloadScheme(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }

    /// Parses and validates a download URL. Throws before any request is constructed
    /// when the string is unparseable or uses a non-http(s) scheme.
    @discardableResult
    private static func validatedDownloadURL(_ rawURL: String, purpose: String) throws -> URL {
        guard let url = URL(string: rawURL), isAllowedDownloadScheme(url) else {
            throw AppError.invalidResponse("\(purpose) URL 仅支持 http/https，且必须是可解析的 URL。")
        }
        return url
    }

    /// A 2xx response can still carry an HTML error page (CDN outage, captive portal,
    /// reverse-proxy error page). Such a body must never be imported as a plugin or index.
    private static func looksLikeHTMLErrorBody(contentType: String?, body: Data) -> Bool {
        if let contentType, contentType.lowercased().contains("html") { return true }
        let prefix = String(decoding: body.prefix(64), as: UTF8.self)
        return prefix.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<")
    }

    /// Maps a non-2xx status to an explicit client/server error AppError so callers get
    /// an unambiguous 4xx/5xx semantic instead of a generic "download failed" message.
    private static func downloadHTTPError(statusCode: Int, purpose: String) -> AppError {
        let family: String
        switch statusCode {
        case 400..<500: family = "客户端错误 (4xx)"
        case 500..<600: family = "服务端错误 (5xx)"
        default: family = "异常状态码"
        }
        return AppError.httpError(statusCode: statusCode, message: "\(family)：\(purpose)下载失败")
    }

    private static func jsonResponse<T: Encodable>(status: Int, payload: T) -> (Int, String, Data) {
        let data = (try? JSONEncoder().encode(payload)) ?? Data("{}".utf8)
        return (status, "application/json; charset=utf-8", data)
    }

    private static func jsonError(status: Int, message: String) -> (Int, String, Data) {
        jsonResponse(status: status, payload: GenericErrorResponseDTO(ok: false, error: message))
    }

    /// A cancelled request task means the client disconnected or the server
    /// stopped. The coordinator drops the response, but route handlers must also
    /// stop before mutating state so a gone client cannot finish an import.
    private static func clientGoneResponse() -> (Int, String, Data) {
        jsonError(status: 499, message: "Client disconnected before the request completed.")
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

private struct LocalBookshelfImportRequestDTO: Decodable {
    let token: String?
    let replace: Bool?
    let backup: LocalBookshelfBackup?
}

private struct LocalBookshelfImportResponseDTO: Encodable {
    let ok: Bool
    let message: String
    let folderCount: Int
    let comicCount: Int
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
    private let registry: LANConnectionRegistry
    private let now: @Sendable () -> Date
    private var listener: NWListener?
    /// All of these are confined to `queue` (the only place they are mutated).
    private var contexts: [UUID: LANConnectionContext] = [:]
    private var requestTasks: [UUID: Task<Void, Never>] = [:]
    private var isStopped = false

    init(
        requestHandler: @escaping RequestHandler,
        registry: LANConnectionRegistry = LANConnectionRegistry(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.requestHandler = requestHandler
        self.registry = registry
        self.now = now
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
                            // Listener died: no connection or request may survive it.
                            self?.cleanupAllConnections()
                            once.resume(throwing: AppError.lanCompanionError(error.localizedDescription))
                        case .cancelled:
                            self?.cleanupAllConnections()
                            once.resume(throwing: AppError.cancelled)
                        case .waiting:
                            // Binding/rebinding (e.g. after a Wi-Fi address change):
                            // transitional only, there is nothing to release yet.
                            break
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
            isStopped = true
            listener?.cancel()
            listener = nil
            // Cancel every in-flight read and request task, not just the listener.
            cleanupAllConnections()
        }
    }

    // MARK: Connection lifecycle

    private func handleConnection(_ connectionBox: ConnectionBox) {
        guard !isStopped else {
            connectionBox.connection.cancel()
            return
        }
        connectionBox.connection.start(queue: queue)
        let id = UUID()
        do {
            try registry.register(id: id, now: now())
        } catch {
            // Resource cap reached: refuse explicitly rather than let a stuck
            // peer silently hold a slot forever.
            sendJSONError(statusCode: 503, message: "Companion server is busy; try again.", on: connectionBox)
            return
        }
        let context = LANConnectionContext(id: id, box: connectionBox, parseState: HTTPConnectionParseState())
        contexts[id] = context
        connectionBox.connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .cancelled, .failed:
                // Client disconnected: cancel its request task and free the slot.
                self?.teardownConnection(id: id)
            default:
                break
            }
        }
        scheduleIdleTimeout(for: id)
        receiveHTTPRequest(context: context)
    }

    /// Re-arms a per-connection deadline. Each read refreshes `lastActivity`, so a
    /// live-but-slow peer is never evicted; a silent one is cancelled after the
    /// configured idle timeout. Implemented with `asyncAfter` (no blocking sleep).
    private func scheduleIdleTimeout(for id: UUID) {
        queue.asyncAfter(deadline: .now() + registry.idleTimeoutSeconds) { [weak self] in
            guard let self, !self.isStopped, self.contexts[id] != nil else { return }
            if self.registry.isIdle(id: id, now: self.now()) {
                self.teardownConnection(id: id)
            } else {
                self.scheduleIdleTimeout(for: id)
            }
        }
    }

    /// Drops registry bookkeeping and cancels request tasks, but does not cancel
    /// the socket (used when a response still needs to flush).
    @discardableResult
    private func forgetConnection(id: UUID) -> [UUID] {
        let tokens = registry.remove(id: id)
        contexts.removeValue(forKey: id)
        cancelRequestTasks(tokens: tokens)
        return tokens
    }

    /// Full teardown for a disconnect or read error: bookkeeping + socket cancel.
    private func teardownConnection(id: UUID) {
        let box = contexts[id]?.connectionBox
        forgetConnection(id: id)
        box?.connection.cancel()
    }

    private func cleanupAllConnections() {
        let tokens = registry.removeAll()
        for context in contexts.values {
            context.connectionBox.connection.cancel()
        }
        contexts.removeAll()
        cancelRequestTasks(tokens: tokens)
    }

    private func cancelRequestTasks(tokens: [UUID]) {
        for token in tokens {
            requestTasks.removeValue(forKey: token)?.cancel()
        }
    }

    private func rejectAndClose(statusCode: Int, message: String, context: LANConnectionContext) {
        registry.transition(id: context.id, to: .closing, now: now())
        sendJSONError(statusCode: statusCode, message: message, on: context.connectionBox)
        // Do not cancel the socket here: let sendResponse's completion flush it.
        forgetConnection(id: context.id)
    }

    private func finishRequest(
        token: UUID,
        connectionID: UUID,
        response: (statusCode: Int, contentType: String, body: Data),
        context: LANConnectionContext
    ) {
        requestTasks.removeValue(forKey: token)
        registry.endRequest(id: connectionID)
        guard !isStopped, contexts[connectionID] != nil else {
            // Client disconnected / server stopped while the handler was running.
            // Never send a response and never let an import continue on this socket.
            context.connectionBox.connection.cancel()
            return
        }
        registry.transition(id: connectionID, to: .closing, now: now())
        sendResponse(
            statusCode: response.statusCode,
            contentType: response.contentType,
            body: response.body,
            on: context.connectionBox
        )
        forgetConnection(id: connectionID)
    }

    // MARK: Request receive loop

    private func receiveHTTPRequest(context: LANConnectionContext) {
        let id = context.id
        context.connectionBox.connection.receive(
            minimumIncompleteLength: 1,
            maximumLength: 65_536
        ) { [weak self] chunk, _, isComplete, error in
            guard let self else {
                context.connectionBox.connection.cancel()
                return
            }
            guard !self.isStopped, self.contexts[id] != nil else {
                context.connectionBox.connection.cancel()
                return
            }
            if error != nil {
                self.teardownConnection(id: id)
                return
            }

            self.registry.touch(id: id, now: self.now())
            self.registry.transition(id: id, to: .reading, now: self.now())

            var result: LANCompanionHTTPParser.Result = .needMoreData
            if let chunk, !chunk.isEmpty {
                result = context.parseState.parser.receive(chunk)
            }
            if case .needMoreData = result, isComplete {
                result = context.parseState.parser.finish()
            }

            switch result {
            case .request(let parsed):
                let handler = self.requestHandler
                guard let token = self.registry.beginRequest(id: id, now: self.now()) else {
                    self.teardownConnection(id: id)
                    return
                }
                let task = Task { [weak self] in
                    let response = await handler(
                        parsed.method,
                        parsed.target,
                        parsed.headers,
                        parsed.body
                    )
                    guard let self else { return }
                    self.queue.async {
                        self.finishRequest(
                            token: token,
                            connectionID: id,
                            response: response,
                            context: context
                        )
                    }
                }
                self.requestTasks[token] = task
                return

            case .failure(let failure):
                self.rejectAndClose(statusCode: failure.statusCode, message: failure.message, context: context)
                return

            case .needMoreData:
                if isComplete {
                    self.rejectAndClose(statusCode: 400, message: "Incomplete HTTP request", context: context)
                    return
                }
                self.receiveHTTPRequest(context: context)
            }
        }
    }

    private func sendJSONError(statusCode: Int, message: String, on connectionBox: ConnectionBox) {
        let body: Data
        do {
            body = try JSONEncoder().encode(LANCompanionHTTPErrorBody(error: message))
        } catch {
            // A String-only payload cannot fail in practice; fall back to a static,
            // valid JSON body rather than sending a half-encoded response.
            body = Data("{\"ok\":false,\"error\":\"Request rejected\"}".utf8)
        }
        sendResponse(
            statusCode: statusCode,
            contentType: "application/json; charset=utf-8",
            body: body,
            on: connectionBox
        )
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
        case 431: reason = "Request Header Fields Too Large"
        case 499: reason = "Client Closed Request"
        case 501: reason = "Not Implemented"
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
}

private final class ConnectionBox: @unchecked Sendable {
    let connection: NWConnection
    init(_ connection: NWConnection) { self.connection = connection }
}

/// Per-connection bookkeeping. `NWListenerCoordinator.queue` is serial and is the
/// only place these fields are mutated, so no internal locking is needed; the
/// `@unchecked Sendable` documents that confinement for `@Sendable` callbacks.
private final class LANConnectionContext: @unchecked Sendable {
    let id: UUID
    let connectionBox: ConnectionBox
    var parseState: HTTPConnectionParseState

    init(id: UUID, box: ConnectionBox, parseState: HTTPConnectionParseState) {
        self.id = id
        self.connectionBox = box
        self.parseState = parseState
    }
}

/// Mutable parsing state for one `NWConnection`.
///
/// `handleConnection` and every `NWConnection.receive` callback run on
/// `NWListenerCoordinator.queue`, which is serial, so the parser needs no locking.
/// `@unchecked Sendable` documents that queue confinement for the `@Sendable`
/// receive callback.
private final class HTTPConnectionParseState: @unchecked Sendable {
    var parser = LANCompanionHTTPParser()
}

private struct LANCompanionHTTPErrorBody: Encodable {
    let ok = false
    let error: String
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
