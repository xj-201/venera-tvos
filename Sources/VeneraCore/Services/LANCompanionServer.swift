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
        receiveHTTPRequest(on: connectionBox, state: HTTPConnectionParseState())
    }

    private func receiveHTTPRequest(on connectionBox: ConnectionBox, state: HTTPConnectionParseState) {
        connectionBox.connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] chunk, _, isComplete, error in
            guard let self else {
                connectionBox.connection.cancel()
                return
            }
            if error != nil {
                connectionBox.connection.cancel()
                return
            }

            var result: LANCompanionHTTPParser.Result = .needMoreData
            if let chunk, !chunk.isEmpty {
                result = state.parser.receive(chunk)
            }
            if case .needMoreData = result, isComplete {
                result = state.parser.finish()
            }

            switch result {
            case .request(let parsed):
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

            case .failure(let failure):
                self.sendJSONError(
                    statusCode: failure.statusCode,
                    message: failure.message,
                    on: connectionBox
                )
                return

            case .needMoreData:
                if isComplete {
                    self.sendJSONError(
                        statusCode: 400,
                        message: "Incomplete HTTP request",
                        on: connectionBox
                    )
                    return
                }
                self.receiveHTTPRequest(on: connectionBox, state: state)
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
