import Foundation

/// Clickable category tag entry with its resolved jump target.
public struct CategoryItem: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let label: String
    public let target: PageJumpTarget

    public init(label: String, target: PageJumpTarget, id: String? = nil) {
        self.label = label
        self.target = target
        self.id = id ?? "\(label)-\(target.action.rawValue)-\(target.category ?? target.keyword ?? "")-\(target.param ?? "")"
    }
}

/// Strategy used by a section on a source's category page.
public enum CategoryPartType: String, Hashable, Codable, Sendable {
    case fixed
    case random
    case dynamic
}

/// Section of category tags defined in `ComicSource.category.parts`.
public struct CategoryPart: Identifiable, Hashable, Codable, Sendable {
    public var id: String { "\(title)-\(type.rawValue)" }

    public let title: String
    public let type: CategoryPartType
    public let items: [CategoryItem]
    public let randomNumber: Int?

    public init(
        title: String,
        type: CategoryPartType,
        items: [CategoryItem] = [],
        randomNumber: Int? = nil
    ) {
        self.title = title
        self.type = type
        self.items = items
        self.randomNumber = randomNumber
    }

    /// Returns items to render for display (`randomNumber` slice when `.random`, or all items).
    public func displayedItems() -> [CategoryItem] {
        guard type == .random, let randomNumber, randomNumber > 0, randomNumber < items.count else {
            return items
        }
        return Array(items.shuffled().prefix(randomNumber))
    }
}

/// Descriptor for a source's category directory (`ComicSource.category`).
public struct CategoryPageData: Hashable, Codable, Sendable {
    public let sourceKey: String
    public let title: String
    public let key: String
    public let parts: [CategoryPart]
    public let enableRankingPage: Bool

    public init(
        sourceKey: String,
        title: String,
        key: String,
        parts: [CategoryPart],
        enableRankingPage: Bool = false
    ) {
        self.sourceKey = sourceKey
        self.title = title
        self.key = key
        self.parts = parts
        self.enableRankingPage = enableRankingPage
    }
}

/// Value-label option parsed from Venera's `"value-DisplayText"` string format.
public struct FilterOptionItem: Identifiable, Hashable, Codable, Sendable {
    public var id: String { value }

    public let value: String
    public let label: String

    public init(value: String, label: String) {
        self.value = value
        self.label = label
    }

    /// Parses `"value-label"` strings as used by `categoryComics.optionList`, `ranking.options`, and `search.optionList`.
    public static func parseOptionString(_ raw: String) -> FilterOptionItem? {
        guard !raw.isEmpty, let dashIndex = raw.firstIndex(of: "-") else {
            return nil
        }
        let value = String(raw[..<dashIndex])
        let label = String(raw[raw.index(after: dashIndex)...])
        return FilterOptionItem(value: value, label: label)
    }
}

/// Filter option group for `categoryComics`.
public struct CategoryOptionGroup: Identifiable, Hashable, Codable, Sendable {
    public var id: String { "\(label)-\(options.map(\.value).joined(separator: ","))" }

    public let label: String
    public let options: [FilterOptionItem]
    public let notShowWhen: [String]
    public let showWhen: [String]?

    public init(
        label: String,
        options: [FilterOptionItem],
        notShowWhen: [String] = [],
        showWhen: [String]? = nil
    ) {
        self.label = label
        self.options = options
        self.notShowWhen = notShowWhen
        self.showWhen = showWhen
    }

    public var defaultValue: String {
        options.first?.value ?? ""
    }

    /// Evaluates whether this filter group should be shown for the given category name.
    public func isVisible(forCategory category: String) -> Bool {
        if notShowWhen.contains(category) {
            return false
        }
        if let showWhen {
            return showWhen.contains(category)
        }
        return true
    }
}

/// Descriptor for `categoryComics.ranking`.
public struct RankingDescriptor: Hashable, Codable, Sendable {
    public let options: [FilterOptionItem]
    public let usesNextToken: Bool

    public init(options: [FilterOptionItem], usesNextToken: Bool = false) {
        self.options = options
        self.usesNextToken = usesNextToken
    }
}
