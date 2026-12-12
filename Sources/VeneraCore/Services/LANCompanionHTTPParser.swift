import Foundation

/// A fully decoded HTTP/1.1 request consumed by ``LANCompanionServer``.
struct LANCompanionHTTPRequest: Sendable, Equatable {
    let method: String
    let target: String
    let headers: [String: String]
    let body: Data
}

/// Terminal HTTP-layer failure produced while parsing a LAN companion request.
///
/// `statusCode` is written to the HTTP status line and `message` becomes the JSON
/// `error` field, so malformed requests are rejected before the application router
/// sees an empty or truncated body.
struct LANCompanionHTTPFailure: Error, Sendable, Equatable {
    let statusCode: Int
    let message: String

    init(statusCode: Int, message: String) {
        self.statusCode = statusCode
        self.message = message
    }
}

/// Incremental HTTP/1.1 request parser used by the LAN companion server.
///
/// The parser is a pure value type. Feed received bytes with ``receive(_:)``; when the
/// peer closes its write side call ``finish()`` so a truncated header or body fails
/// with an explicit error instead of being mistaken for a complete empty-body request.
///
/// Exactly one request per connection is supported (the server always answers with
/// `Connection: close`); bytes after a complete request are ignored. The parser keeps a
/// single buffer plus scan cursors, which keeps header terminator searching and chunked
/// framing linear in the number of bytes fed.
struct LANCompanionHTTPParser: Sendable {

    /// Hard limits applied while parsing a single request.
    struct Limits: Sendable, Equatable {
        /// Maximum size of the header block, request line included.
        var maxHeaderBytes: Int
        /// Maximum size of the decoded request body.
        var maxBodyBytes: Int
        /// Maximum length of one chunk-size or chunk-extension line.
        var maxChunkLineBytes: Int
        /// Maximum size of the chunked trailer section.
        var maxTrailerBytes: Int

        init(
            maxHeaderBytes: Int = 64 * 1024,
            maxBodyBytes: Int = 8 * 1024 * 1024,
            maxChunkLineBytes: Int = 256,
            maxTrailerBytes: Int = 8 * 1024
        ) {
            self.maxHeaderBytes = maxHeaderBytes
            self.maxBodyBytes = maxBodyBytes
            self.maxChunkLineBytes = maxChunkLineBytes
            self.maxTrailerBytes = maxTrailerBytes
        }

        static let standard = Limits()
    }

    /// Outcome of a ``receive(_:)`` / ``finish()`` call.
    enum Result: Sendable, Equatable {
        case needMoreData
        case request(LANCompanionHTTPRequest)
        case failure(LANCompanionHTTPFailure)
    }

    let limits: Limits

    /// Total number of buffer bytes inspected by the header-terminator scan.
    ///
    /// Exposed internally so tests can prove that single-byte feeds are scanned
    /// linearly instead of rescanning the whole buffer on every chunk.
    private(set) var totalScannedBytes = 0

    private enum BodyFraming: Sendable {
        case none
        case contentLength(Int)
        case chunked
    }

    private struct Head: Sendable {
        let method: String
        let target: String
        let headers: [String: String]
        let framing: BodyFraming
    }

    private enum ChunkState: Sendable {
        case sizeLine
        case data(remaining: Int)
        case trailers(consumed: Int)
        case complete
    }

    /// Extra wire bytes tolerated for chunk framing on top of the decoded body cap.
    private static let chunkOverheadAllowance = 64 * 1024

    private var buffer: [UInt8] = []
    private var headerScanIndex = 0
    private var headerEndIndex: Int?
    private var head: Head?
    private var decodedBody: [UInt8] = []
    private var chunkCursor = 0
    private var chunkState: ChunkState = .sizeLine
    private var completedRequest: LANCompanionHTTPRequest?

    init(limits: Limits = .standard) {
        self.limits = limits
    }

    /// Appends newly received bytes and advances parsing as far as possible.
    mutating func receive(_ data: Data) -> Result {
        if let completedRequest {
            return .request(completedRequest)
        }
        buffer.append(contentsOf: data)
        return advance()
    }

    /// Reports the final state after the peer closed its write side.
    mutating func finish() -> Result {
        if let completedRequest {
            return .request(completedRequest)
        }
        return .failure(LANCompanionHTTPFailure(statusCode: 400, message: "Incomplete HTTP request"))
    }

    // MARK: - Header phase

    private mutating func advance() -> Result {
        if head == nil {
            if headerEndIndex == nil {
                if let end = scanForHeaderTerminator() {
                    headerEndIndex = end
                } else if buffer.count > limits.maxHeaderBytes {
                    return .failure(
                        LANCompanionHTTPFailure(statusCode: 431, message: "HTTP header too large")
                    )
                } else {
                    return .needMoreData
                }
            }

            guard let end = headerEndIndex else {
                return .needMoreData
            }
            let headerByteCount = end - 4
            guard headerByteCount <= limits.maxHeaderBytes else {
                return .failure(
                    LANCompanionHTTPFailure(statusCode: 431, message: "HTTP header too large")
                )
            }
            switch Self.parseHead(buffer[0..<headerByteCount], limits: limits) {
            case .failure(let failure):
                return .failure(failure)
            case .success(let parsedHead):
                head = parsedHead
            }
        }

        guard let head, let headerEndIndex else {
            return .needMoreData
        }

        switch head.framing {
        case .none:
            return complete(with: Data())

        case .contentLength(let length):
            let bodyStart = headerEndIndex
            guard buffer.count - bodyStart >= length else {
                return .needMoreData
            }
            let body = length == 0 ? Data() : Data(buffer[bodyStart..<(bodyStart + length)])
            return complete(with: body)

        case .chunked:
            let wireLimit = limits.maxHeaderBytes + limits.maxBodyBytes + Self.chunkOverheadAllowance
            guard buffer.count <= wireLimit else {
                return .failure(
                    LANCompanionHTTPFailure(statusCode: 413, message: "Payload too large")
                )
            }
            return decodeChunkedBody(headerEndIndex: headerEndIndex)
        }
    }

    /// Scans for `\r\n\r\n`, starting from the previous scan position minus the
    /// three-byte overlap that could still form a terminator with new bytes.
    private mutating func scanForHeaderTerminator() -> Int? {
        guard buffer.count >= 4 else {
            return nil
        }
        var index = max(0, headerScanIndex - 3)
        let lastCandidate = buffer.count - 4
        while index <= lastCandidate {
            totalScannedBytes += 1
            if buffer[index] == 13,
               buffer[index + 1] == 10,
               buffer[index + 2] == 13,
               buffer[index + 3] == 10 {
                headerScanIndex = index + 4
                return index + 4
            }
            index += 1
        }
        headerScanIndex = buffer.count
        return nil
    }

    private enum HeadParseResult {
        case success(Head)
        case failure(LANCompanionHTTPFailure)
    }

    private static func parseHead(_ headerBytes: ArraySlice<UInt8>, limits: Limits) -> HeadParseResult {
        guard let headerString = String(bytes: headerBytes, encoding: .utf8) else {
            return .failure(
                LANCompanionHTTPFailure(statusCode: 400, message: "Malformed HTTP header encoding")
            )
        }

        let lines = headerString.components(separatedBy: "\r\n")
        guard let requestLine = lines.first, !requestLine.isEmpty else {
            return .failure(
                LANCompanionHTTPFailure(statusCode: 400, message: "Missing HTTP request line")
            )
        }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else {
            return .failure(
                LANCompanionHTTPFailure(statusCode: 400, message: "Malformed HTTP request line")
            )
        }
        let method = String(parts[0])
        let target = String(parts[1])

        var headers: [String: String] = [:]
        var contentLengthValues: [String] = []
        var transferEncodingValues: [String] = []

        for line in lines.dropFirst() {
            if line.isEmpty {
                return .failure(
                    LANCompanionHTTPFailure(statusCode: 400, message: "Malformed HTTP header line")
                )
            }
            guard let colon = line.firstIndex(of: ":") else {
                return .failure(
                    LANCompanionHTTPFailure(statusCode: 400, message: "Malformed HTTP header line")
                )
            }
            let name = String(line[..<colon]).trimmingCharacters(in: .whitespaces).lowercased()
            guard !name.isEmpty, !name.contains(where: { $0.isWhitespace }) else {
                return .failure(
                    LANCompanionHTTPFailure(statusCode: 400, message: "Malformed HTTP header name")
                )
            }
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            headers[name] = value
            if name == "content-length" {
                contentLengthValues.append(value)
            } else if name == "transfer-encoding" {
                transferEncodingValues.append(value)
            }
        }

        guard contentLengthValues.isEmpty || transferEncodingValues.isEmpty else {
            return .failure(
                LANCompanionHTTPFailure(
                    statusCode: 400,
                    message: "Conflicting Content-Length and Transfer-Encoding headers"
                )
            )
        }

        let framing: BodyFraming
        if let rawContentLength = contentLengthValues.first {
            guard contentLengthValues.count == 1 else {
                return .failure(
                    LANCompanionHTTPFailure(statusCode: 400, message: "Duplicate Content-Length header")
                )
            }
            let isAsciiDigits = rawContentLength.unicodeScalars.allSatisfy { scalar in
                scalar.value >= 48 && scalar.value <= 57
            }
            guard !rawContentLength.isEmpty, isAsciiDigits, let length = Int(rawContentLength) else {
                return .failure(
                    LANCompanionHTTPFailure(statusCode: 400, message: "Invalid Content-Length header")
                )
            }
            guard length <= limits.maxBodyBytes else {
                return .failure(
                    LANCompanionHTTPFailure(statusCode: 413, message: "Payload too large")
                )
            }
            framing = .contentLength(length)
        } else if !transferEncodingValues.isEmpty {
            let codings = transferEncodingValues
                .flatMap { $0.split(separator: ",") }
                .map { String($0).trimmingCharacters(in: .whitespaces).lowercased() }
            guard !codings.isEmpty, codings.allSatisfy({ !$0.isEmpty }) else {
                return .failure(
                    LANCompanionHTTPFailure(statusCode: 400, message: "Malformed Transfer-Encoding header")
                )
            }
            guard codings == ["chunked"] else {
                return .failure(
                    LANCompanionHTTPFailure(
                        statusCode: 501,
                        message: "Unsupported Transfer-Encoding: \(codings.joined(separator: ", "))"
                    )
                )
            }
            framing = .chunked
        } else {
            framing = .none
        }

        return .success(
            Head(method: method, target: target, headers: headers, framing: framing)
        )
    }

    // MARK: - Body phase

    private mutating func complete(with body: Data) -> Result {
        guard let head else {
            return .needMoreData
        }
        let request = LANCompanionHTTPRequest(
            method: head.method,
            target: head.target,
            headers: head.headers,
            body: body
        )
        completedRequest = request
        return .request(request)
    }

    /// Decodes RFC 7230 chunked framing incrementally, resuming from ``chunkCursor``
    /// after every ``needMoreData`` result.
    private mutating func decodeChunkedBody(headerEndIndex: Int) -> Result {
        if chunkCursor < headerEndIndex {
            chunkCursor = headerEndIndex
        }

        while true {
            switch chunkState {
            case .sizeLine:
                guard let lineEnd = findCRLF(from: chunkCursor, maxLength: limits.maxChunkLineBytes) else {
                    if buffer.count - chunkCursor > limits.maxChunkLineBytes {
                        return .failure(
                            LANCompanionHTTPFailure(statusCode: 400, message: "Invalid chunk size line")
                        )
                    }
                    return .needMoreData
                }
                let sizeLine = String(decoding: buffer[chunkCursor..<lineEnd], as: UTF8.self)
                let hexPart = sizeLine
                    .split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)
                    .first
                    .map(String.init) ?? ""
                let trimmedHex = hexPart.trimmingCharacters(in: .whitespaces)
                guard !trimmedHex.isEmpty,
                      let parsedSize = UInt64(trimmedHex, radix: 16),
                      parsedSize <= UInt64(Int.max) else {
                    return .failure(
                        LANCompanionHTTPFailure(statusCode: 400, message: "Invalid chunk size")
                    )
                }
                let size = Int(parsedSize)
                chunkCursor = lineEnd + 2
                if size == 0 {
                    chunkState = .trailers(consumed: 0)
                } else {
                    guard size <= limits.maxBodyBytes - decodedBody.count else {
                        return .failure(
                            LANCompanionHTTPFailure(statusCode: 413, message: "Payload too large")
                        )
                    }
                    chunkState = .data(remaining: size)
                }

            case .data(let remaining):
                let required = remaining + 2
                guard buffer.count - chunkCursor >= required else {
                    return .needMoreData
                }
                let dataEnd = chunkCursor + remaining
                guard buffer[dataEnd] == 13, buffer[dataEnd + 1] == 10 else {
                    return .failure(
                        LANCompanionHTTPFailure(statusCode: 400, message: "Invalid chunk terminator")
                    )
                }
                decodedBody.append(contentsOf: buffer[chunkCursor..<dataEnd])
                chunkCursor = dataEnd + 2
                chunkState = .sizeLine

            case .trailers(let consumed):
                guard let lineEnd = findCRLF(from: chunkCursor, maxLength: limits.maxTrailerBytes) else {
                    if buffer.count - chunkCursor > limits.maxTrailerBytes {
                        return .failure(
                            LANCompanionHTTPFailure(statusCode: 431, message: "HTTP trailer section too large")
                        )
                    }
                    return .needMoreData
                }
                let lineLength = lineEnd - chunkCursor
                chunkCursor = lineEnd + 2
                if lineLength == 0 {
                    chunkState = .complete
                    return complete(with: Data(decodedBody))
                }
                let updatedConsumed = consumed + lineLength + 2
                guard updatedConsumed <= limits.maxTrailerBytes else {
                    return .failure(
                        LANCompanionHTTPFailure(statusCode: 431, message: "HTTP trailer section too large")
                    )
                }
                chunkState = .trailers(consumed: updatedConsumed)

            case .complete:
                return complete(with: Data(decodedBody))
            }
        }
    }

    /// Finds the next CRLF at or after `start`, refusing to scan further than
    /// `maxLength` bytes. Callers bound unterminated lines explicitly.
    private func findCRLF(from start: Int, maxLength: Int) -> Int? {
        guard start < buffer.count else {
            return nil
        }
        let lastStart = min(buffer.count - 2, start + maxLength)
        var index = start
        while index <= lastStart {
            if buffer[index] == 13, buffer[index + 1] == 10 {
                return index
            }
            index += 1
        }
        return nil
    }
}
