import Foundation

/// Centralizes writable local storage paths across Apple platforms.
///
/// On tvOS, `Library/Documents` and `Library/Application Support` are not writable
/// by sandboxed apps (attempts fail with `NSFileWriteNoPermissionError` / code 513).
/// Only `Library/Caches` (and `tmp`) are writable on tvOS.
public enum VeneraStoragePaths {
    public static func appStorageDirectory() -> URL {
        #if os(tvOS)
        let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        #else
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        #endif
        return root.appendingPathComponent("VeneraTV", isDirectory: true)
    }
}

/// Entry parsed from a Venera `index.json` comic source repository list.
public struct ComicSourceIndexEntry: Sendable, Hashable, Identifiable, Codable {
    public var id: String { "\(key ?? name)@\(downloadURL)" }

    public let name: String
    public let key: String?
    public let version: String?
    public let description: String?
    public let fileName: String?
    public let downloadURL: String

    public init(
        name: String,
        key: String? = nil,
        version: String? = nil,
        description: String? = nil,
        fileName: String? = nil,
        downloadURL: String
    ) {
        self.name = name
        self.key = key
        self.version = version
        self.description = description
        self.fileName = fileName
        self.downloadURL = downloadURL
    }
}

/// Parses Venera `index.json` source repository manifests and resolves `.js` download URLs.
public enum ComicSourceIndexParser {
    public static let defaultIndexURL =
        "https://cdn.jsdelivr.net/gh/venera-app/venera-configs@main/index.json"

    private struct RawEntry: Decodable {
        let name: String?
        let key: String?
        let version: String?
        let description: String?
        let url: String?
        let fileName: String?
        let filename: String?
    }

    /// Returns `true` when `text` looks like a JSON array/object (e.g. `index.json`) rather than JS code.
    public static func looksLikeIndexJSON(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("[") || trimmed.hasPrefix("{") else {
            return false
        }
        guard let data = trimmed.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) else {
            return false
        }
        return json is [[String: Any]] || json is [String: Any]
    }

    /// Parses a Venera `index.json` payload and resolves each entry's `.js` download URL.
    public static func parse(data: Data, indexURL: String? = nil) throws -> [ComicSourceIndexEntry] {
        let rawEntries: [RawEntry]
        do {
            rawEntries = try JSONDecoder().decode([RawEntry].self, from: data)
        } catch {
            throw AppError.invalidResponse("无效的漫画源索引 JSON（应为数组格式）：\(error.localizedDescription)")
        }

        let baseIndexURL = (indexURL?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
            $0.isEmpty ? nil : $0
        } ?? defaultIndexURL

        var resolved: [ComicSourceIndexEntry] = []
        for item in rawEntries {
            let fileName = nonEmpty(item.fileName) ?? nonEmpty(item.filename)
            guard let downloadURL = resolveDownloadURL(
                explicitURL: item.url,
                fileName: fileName,
                indexURL: baseIndexURL
            ) else {
                continue
            }
            let displayName = nonEmpty(item.name) ?? nonEmpty(item.key) ?? fileName ?? downloadURL
            resolved.append(
                ComicSourceIndexEntry(
                    name: displayName,
                    key: nonEmpty(item.key),
                    version: nonEmpty(item.version),
                    description: nonEmpty(item.description),
                    fileName: fileName,
                    downloadURL: downloadURL
                )
            )
        }

        guard !resolved.isEmpty else {
            throw AppError.invalidResponse("索引列表中未找到有效的漫画源下载链接。")
        }
        return resolved
    }

    public static func resolveDownloadURL(
        explicitURL: String?,
        fileName: String?,
        indexURL: String
    ) -> String? {
        if let explicit = nonEmpty(explicitURL),
           let parsed = URL(string: explicit),
           let scheme = parsed.scheme?.lowercased(),
           scheme == "http" || scheme == "https" {
            return explicit
        }
        guard let fileName = nonEmpty(fileName) else {
            return nil
        }
        if let base = URL(string: indexURL) {
            if indexURL.hasSuffix("/") {
                return base.appendingPathComponent(fileName).absoluteString
            }
            return base.deletingLastPathComponent().appendingPathComponent(fileName).absoluteString
        }
        return nil
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
