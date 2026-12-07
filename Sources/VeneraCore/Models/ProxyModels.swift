import Foundation

/// Application-level proxy protocol supported by `NetworkClient`.
public enum ProxyType: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    case http
    case socks5

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .http:
            return "HTTP / HTTPS"
        case .socks5:
            return "SOCKS5"
        }
    }
}

/// Global application-level proxy configuration persisted in `UserDefaults` and applied to `NetworkClient`.
public struct GlobalProxyConfiguration: Codable, Hashable, Sendable {
    public var isEnabled: Bool
    public var type: ProxyType
    public var host: String
    public var port: Int
    public var username: String?
    public var password: String?

    public init(
        isEnabled: Bool = false,
        type: ProxyType = .http,
        host: String = "",
        port: Int = 7890,
        username: String? = nil,
        password: String? = nil
    ) {
        self.isEnabled = isEnabled
        self.type = type
        self.host = host
        self.port = port
        self.username = username
        self.password = password
    }

    public var trimmedHost: String {
        host.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var trimmedUsername: String? {
        guard let trimmed = username?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    public var isValidEndpoint: Bool {
        !trimmedHost.isEmpty && (1...65535).contains(port)
    }

    public var isEffectivelyActive: Bool {
        isEnabled && isValidEndpoint
    }

    public var summaryText: String {
        guard isEnabled else {
            return "已关闭"
        }
        guard isValidEndpoint else {
            return "未配置服务器"
        }
        return "\(type.displayName) · \(trimmedHost):\(port)"
    }
}

/// Per-source proxy override policy. Defaults to `.followGlobal` when unset.
public enum SourceProxyPolicy: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    case followGlobal
    case direct
    case proxied

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .followGlobal:
            return "跟随全局"
        case .direct:
            return "直连"
        case .proxied:
            return "使用代理"
        }
    }
}

/// `UserDefaults` keys for app-level proxy preferences.
public enum ProxyPreferences {
    public static let globalConfigKey = "venera.tvos.proxy.globalConfig"
    public static let perSourcePoliciesKey = "venera.tvos.proxy.perSourcePolicies"
}
