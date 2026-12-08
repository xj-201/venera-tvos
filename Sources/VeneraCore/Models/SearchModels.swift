import Foundation

/// Input control style for a search option defined in `search.optionList`.
public enum SearchOptionType: String, Hashable, Codable, Sendable {
    case select
    case multiSelect = "multi-select"
    case dropdown
}

/// Search option group parsed from `ComicSource.search.optionList`.
public struct SearchOptionGroup: Identifiable, Hashable, Codable, Sendable {
    public var id: String {
        let optionSignature = options.map { "\($0.value):\($0.label)" }.joined(separator: ",")
        return "\(label)-\(type.rawValue)-\(optionSignature)"
    }

    public let label: String
    public let type: SearchOptionType
    public let options: [FilterOptionItem]
    public let defaultRawValue: String?

    public init(
        label: String,
        type: SearchOptionType = .select,
        options: [FilterOptionItem],
        defaultRawValue: String? = nil
    ) {
        self.label = label
        self.type = type
        self.options = options
        self.defaultRawValue = defaultRawValue
    }

    public var defaultValue: String {
        defaultRawValue ?? options.first?.value ?? ""
    }
}

/// Parsed search capabilities for a comic source (`ComicSource.search`).
public struct SearchSourceDescriptor: Hashable, Codable, Sendable {
    public let options: [SearchOptionGroup]
    public let usesNextToken: Bool
    public let enableTagsSuggestions: Bool

    public init(
        options: [SearchOptionGroup] = [],
        usesNextToken: Bool = false,
        enableTagsSuggestions: Bool = false
    ) {
        self.options = options
        self.usesNextToken = usesNextToken
        self.enableTagsSuggestions = enableTagsSuggestions
    }
}

/// Execution state for one source inside an aggregated search operation.
public enum AggregatedSearchStatus: Hashable, Sendable {
    case loading
    case loaded(ComicPageResult)
    case failed(String)
}

/// Per-source result shelf displayed in the aggregated search screen.
public struct AggregatedSearchGroup: Identifiable, Hashable, Sendable {
    public var id: String { sourceKey }

    public let sourceKey: String
    public let sourceName: String
    public var status: AggregatedSearchStatus

    public init(
        sourceKey: String,
        sourceName: String,
        status: AggregatedSearchStatus = .loading
    ) {
        self.sourceKey = sourceKey
        self.sourceName = sourceName
        self.status = status
    }

    public var comics: [Comic] {
        if case .loaded(let page) = status {
            return page.comics
        }
        return []
    }

    public var isLoading: Bool {
        if case .loading = status { return true }
        return false
    }

    public var errorMessage: String? {
        if case .failed(let message) = status { return message }
        return nil
    }

    public var hasMore: Bool {
        if case .loaded(let page) = status {
            return page.hasNextPage
        }
        return false
    }
}
