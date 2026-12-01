import Foundation

// MARK: - DOM Model

/// Node kind exposed to `HtmlNode.type` in `Resources/init.js`.
public enum HTMLNodeKind: String, Sendable {
    case element
    case text
    case comment
    case document
    case unknown
}

/// Lightweight mutable DOM node stored inside a parsed `HTMLDocumentInstance`.
public final class HTMLDOMNode {
    public let kind: HTMLNodeKind
    public let tagName: String // Lowercase tag name for elements, empty otherwise.
    public var attributes: [String: String]
    public var attributeOrder: [String]
    public var textContent: String
    public weak var parent: HTMLDOMNode?
    public var children: [HTMLDOMNode] = []

    init(
        kind: HTMLNodeKind,
        tagName: String = "",
        attributes: [String: String] = [:],
        attributeOrder: [String] = [],
        textContent: String = ""
    ) {
        self.kind = kind
        self.tagName = tagName
        self.attributes = attributes
        self.attributeOrder = attributeOrder
        self.textContent = textContent
    }

    public var id: String? {
        attributes["id"]
    }

    public var classNames: [String] {
        guard let raw = attributes["class"], !raw.isEmpty else { return [] }
        return raw.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    public var elementChildren: [HTMLDOMNode] {
        children.filter { $0.kind == .element }
    }

    public var parentElement: HTMLDOMNode? {
        guard let parent, parent.kind == .element else { return nil }
        return parent
    }

    public var previousElementSibling: HTMLDOMNode? {
        guard let parent else { return nil }
        let siblings = parent.children
        guard let idx = siblings.firstIndex(where: { $0 === self }) else { return nil }
        var cursor = idx - 1
        while cursor >= 0 {
            if siblings[cursor].kind == .element {
                return siblings[cursor]
            }
            cursor -= 1
        }
        return nil
    }

    public var nextElementSibling: HTMLDOMNode? {
        guard let parent else { return nil }
        let siblings = parent.children
        guard let idx = siblings.firstIndex(where: { $0 === self }) else { return nil }
        var cursor = idx + 1
        while cursor < siblings.count {
            if siblings[cursor].kind == .element {
                return siblings[cursor]
            }
            cursor += 1
        }
        return nil
    }

    /// Concatenated text content of this node and all non-comment descendants.
    public var text: String {
        switch kind {
        case .text:
            return textContent
        case .comment:
            return ""
        case .element, .document, .unknown:
            var result = ""
            appendText(to: &result)
            return result
        }
    }

    private func appendText(to buffer: inout String) {
        switch kind {
        case .text:
            buffer.append(textContent)
        case .comment:
            break
        case .element, .document, .unknown:
            for child in children {
                child.appendText(to: &buffer)
            }
        }
    }

    /// Serializes child nodes as HTML.
    public var innerHTML: String {
        var result = ""
        for child in children {
            child.appendOuterHTML(to: &result)
        }
        return result
    }

    public var outerHTML: String {
        var result = ""
        appendOuterHTML(to: &result)
        return result
    }

    private func appendOuterHTML(to buffer: inout String) {
        switch kind {
        case .text:
            buffer.append(HTMLParserEngine.escapeHTMLText(textContent))
        case .comment:
            buffer.append("<!--\(textContent)-->")
        case .document:
            for child in children {
                child.appendOuterHTML(to: &buffer)
            }
        case .element:
            buffer.append("<")
            buffer.append(tagName)
            let keys = attributeOrder.isEmpty ? attributes.keys.sorted() : attributeOrder
            for key in keys {
                guard let value = attributes[key] else { continue }
                buffer.append(" ")
                buffer.append(key)
                buffer.append("=\"")
                buffer.append(HTMLParserEngine.escapeHTMLAttribute(value))
                buffer.append("\"")
            }
            buffer.append(">")
            if !HTMLParserEngine.voidTags.contains(tagName) {
                for child in children {
                    child.appendOuterHTML(to: &buffer)
                }
                buffer.append("</\(tagName)>")
            }
        case .unknown:
            break
        }
    }

    func appendChild(_ node: HTMLDOMNode) {
        node.parent = self
        children.append(node)
    }
}

/// Parsed HTML document maintaining element/node key tables compatible with `init.js`.
public final class HTMLDocumentInstance {
    public let root: HTMLDOMNode
    private var elements: [HTMLDOMNode] = []
    private var nodes: [HTMLDOMNode] = []

    public init(html: String) {
        self.root = HTMLParserEngine.parse(html)
    }

    private func registerElement(_ node: HTMLDOMNode) -> Int {
        elements.append(node)
        return elements.count - 1
    }

    private func registerNode(_ node: HTMLDOMNode) -> Int {
        nodes.append(node)
        return nodes.count - 1
    }

    private func element(at key: Int) -> HTMLDOMNode? {
        guard elements.indices.contains(key) else { return nil }
        return elements[key]
    }

    private func node(at key: Int) -> HTMLDOMNode? {
        guard nodes.indices.contains(key) else { return nil }
        return nodes[key]
    }

    public func querySelector(_ query: String) -> Int? {
        guard let matched = CSSSelectorEngine.queryFirst(selector: query, within: root) else {
            return nil
        }
        return registerElement(matched)
    }

    public func querySelectorAll(_ query: String) -> [Int] {
        CSSSelectorEngine.queryAll(selector: query, within: root).map { registerElement($0) }
    }

    public func getElementById(_ id: String) -> Int? {
        guard !id.isEmpty, let matched = findElementByID(id, in: root) else {
            return nil
        }
        return registerElement(matched)
    }

    private func findElementByID(_ id: String, in node: HTMLDOMNode) -> HTMLDOMNode? {
        for child in node.children where child.kind == .element {
            if child.id == id {
                return child
            }
            if let nested = findElementByID(id, in: child) {
                return nested
            }
        }
        return nil
    }

    public func elementGetText(_ key: Int) -> String {
        element(at: key)?.text ?? ""
    }

    public func elementGetAttributes(_ key: Int) -> [String: String] {
        element(at: key)?.attributes ?? [:]
    }

    public func elementGetInnerHTML(_ key: Int) -> String {
        element(at: key)?.innerHTML ?? ""
    }

    public func elementGetParent(_ key: Int) -> Int? {
        guard let parent = element(at: key)?.parentElement else { return nil }
        return registerElement(parent)
    }

    public func elementQuerySelector(_ key: Int, query: String) -> Int? {
        guard let el = element(at: key),
              let matched = CSSSelectorEngine.queryFirst(selector: query, within: el) else {
            return nil
        }
        return registerElement(matched)
    }

    public func elementQuerySelectorAll(_ key: Int, query: String) -> [Int] {
        guard let el = element(at: key) else { return [] }
        return CSSSelectorEngine.queryAll(selector: query, within: el).map { registerElement($0) }
    }

    public func elementGetChildren(_ key: Int) -> [Int] {
        guard let el = element(at: key) else { return [] }
        return el.elementChildren.map { registerElement($0) }
    }

    public func elementGetNodes(_ key: Int) -> [Int] {
        guard let el = element(at: key) else { return [] }
        return el.children.map { registerNode($0) }
    }

    public func elementGetClassNames(_ key: Int) -> [String] {
        element(at: key)?.classNames ?? []
    }

    public func elementGetId(_ key: Int) -> String? {
        guard let id = element(at: key)?.id, !id.isEmpty else { return nil }
        return id
    }

    public func elementGetLocalName(_ key: Int) -> String {
        element(at: key)?.tagName ?? ""
    }

    public func elementGetPreviousSibling(_ key: Int) -> Int? {
        guard let sibling = element(at: key)?.previousElementSibling else { return nil }
        return registerElement(sibling)
    }

    public func elementGetNextSibling(_ key: Int) -> Int? {
        guard let sibling = element(at: key)?.nextElementSibling else { return nil }
        return registerElement(sibling)
    }

    public func nodeGetText(_ key: Int) -> String {
        node(at: key)?.text ?? ""
    }

    public func nodeType(_ key: Int) -> String {
        node(at: key)?.kind.rawValue ?? HTMLNodeKind.unknown.rawValue
    }

    public func nodeToElement(_ key: Int) -> Int? {
        guard let n = node(at: key), n.kind == .element else { return nil }
        return registerElement(n)
    }
}

// MARK: - Document Store (Bounded LRU/FIFO matching Venera)

/// Manages active parsed `HTMLDocumentInstance` objects keyed by JS `HtmlDocument.key`.
public final class HTMLDocumentStore {
    private var documents: [Int: HTMLDocumentInstance] = [:]
    private var insertionOrder: [Int] = []
    private let maxDocuments: Int

    public init(maxDocuments: Int = 8) {
        self.maxDocuments = maxDocuments
    }

    public func parse(key: Int, html: String) {
        if documents.count >= maxDocuments, documents[key] == nil, let oldest = insertionOrder.first {
            documents.removeValue(forKey: oldest)
            insertionOrder.removeFirst()
        }
        documents[key] = HTMLDocumentInstance(html: html)
        insertionOrder.removeAll { $0 == key }
        insertionOrder.append(key)
    }

    public func document(for key: Int) -> HTMLDocumentInstance? {
        documents[key]
    }

    public func dispose(key: Int) {
        documents.removeValue(forKey: key)
        insertionOrder.removeAll { $0 == key }
    }

    public func clear() {
        documents.removeAll()
        insertionOrder.removeAll()
    }

    public var activeCount: Int {
        documents.count
    }
}

// MARK: - Pure Swift Tolerant HTML Parser

enum HTMLParserEngine {
    static let voidTags: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input",
        "link", "meta", "param", "source", "track", "wbr"
    ]

    private static let rawTextTags: Set<String> = [
        "script", "style", "textarea", "title"
    ]

    private static let blockTagsClosingP: Set<String> = [
        "address", "article", "aside", "blockquote", "div", "dl", "fieldset",
        "figcaption", "figure", "footer", "form", "h1", "h2", "h3", "h4", "h5", "h6",
        "header", "hr", "main", "nav", "ol", "p", "pre", "section", "table", "ul"
    ]

    static func parse(_ html: String) -> HTMLDOMNode {
        let document = HTMLDOMNode(kind: .document)
        var stack: [HTMLDOMNode] = [document]
        let scalars = Array(html.unicodeScalars)
        let count = scalars.count
        var index = 0

        while index < count {
            if scalars[index] == "<" {
                if index + 1 < count, scalars[index + 1] == "!" {
                    // Comment or DOCTYPE / CDATA
                    if matches(scalars, at: index, literal: "<!--") {
                        let start = index + 4
                        if let end = findLiteral(scalars, from: start, literal: "-->") {
                            let comment = decodeScalarSlice(scalars[start..<end])
                            stack.last?.appendChild(HTMLDOMNode(kind: .comment, textContent: comment))
                            index = end + 3
                        } else {
                            let comment = decodeScalarSlice(scalars[start..<count])
                            stack.last?.appendChild(HTMLDOMNode(kind: .comment, textContent: comment))
                            index = count
                        }
                        continue
                    } else if matchesCaseInsensitive(scalars, at: index, literal: "<![cdata[") {
                        let start = index + 9
                        if let end = findLiteral(scalars, from: start, literal: "]]>") {
                            let text = decodeScalarSlice(scalars[start..<end])
                            appendText(text, to: stack.last)
                            index = end + 3
                        } else {
                            let text = decodeScalarSlice(scalars[start..<count])
                            appendText(text, to: stack.last)
                            index = count
                        }
                        continue
                    } else {
                        // DOCTYPE or unknown <!...>
                        if let close = findChar(scalars, from: index + 2, target: ">") {
                            index = close + 1
                        } else {
                            index = count
                        }
                        continue
                    }
                }

                if index + 1 < count, scalars[index + 1] == "?" {
                    if let close = findChar(scalars, from: index + 2, target: ">") {
                        index = close + 1
                    } else {
                        index = count
                    }
                    continue
                }

                if index + 1 < count, scalars[index + 1] == "/" {
                    // Closing tag
                    var cursor = index + 2
                    let nameStart = cursor
                    while cursor < count, !scalars[cursor].properties.isWhitespace, scalars[cursor] != ">" {
                        cursor += 1
                    }
                    let tagName = decodeScalarSlice(scalars[nameStart..<cursor]).lowercased()
                    if let close = findChar(scalars, from: cursor, target: ">") {
                        index = close + 1
                    } else {
                        index = count
                    }
                    if !tagName.isEmpty, let matchIdx = stack.lastIndex(where: { $0.kind == .element && $0.tagName == tagName }) {
                        stack.removeSubrange(matchIdx..<stack.count)
                    }
                    continue
                }

                // Opening tag
                if index + 1 < count, isASCIIAlpha(scalars[index + 1]) {
                    let parsed = parseStartTag(scalars, from: index + 1)
                    index = parsed.nextIndex
                    let tagName = parsed.tagName

                    // Implicit HTML auto-closing rules for malformed markup.
                    if tagName == "li", let last = stack.last, last.tagName == "li" {
                        stack.removeLast()
                    } else if (tagName == "td" || tagName == "th"),
                              let last = stack.last,
                              (last.tagName == "td" || last.tagName == "th") {
                        stack.removeLast()
                    } else if tagName == "tr", let last = stack.last, (last.tagName == "td" || last.tagName == "th") {
                        stack.removeLast()
                        if stack.last?.tagName == "tr" { stack.removeLast() }
                    } else if tagName == "tr", let last = stack.last, last.tagName == "tr" {
                        stack.removeLast()
                    } else if tagName == "option", let last = stack.last, last.tagName == "option" {
                        stack.removeLast()
                    } else if blockTagsClosingP.contains(tagName), let last = stack.last, last.tagName == "p" {
                        stack.removeLast()
                    }

                    let element = HTMLDOMNode(
                        kind: .element,
                        tagName: tagName,
                        attributes: parsed.attributes,
                        attributeOrder: parsed.attributeOrder
                    )
                    stack.last?.appendChild(element)

                    if rawTextTags.contains(tagName), !parsed.selfClosing {
                        let closingLiteral = "</\(tagName)"
                        if let closeStart = findClosingRawTag(scalars, from: index, closingTagLower: closingLiteral) {
                            let rawContent = decodeScalarSlice(scalars[index..<closeStart])
                            let decoded = tagName == "title" ? decodeEntities(rawContent) : rawContent
                            if !decoded.isEmpty {
                                element.appendChild(HTMLDOMNode(kind: .text, textContent: decoded))
                            }
                            if let tagEnd = findChar(scalars, from: closeStart + closingLiteral.count, target: ">") {
                                index = tagEnd + 1
                            } else {
                                index = count
                            }
                        } else {
                            let rawContent = decodeScalarSlice(scalars[index..<count])
                            if !rawContent.isEmpty {
                                element.appendChild(HTMLDOMNode(kind: .text, textContent: rawContent))
                            }
                            index = count
                        }
                        continue
                    }

                    if !parsed.selfClosing && !voidTags.contains(tagName) {
                        stack.append(element)
                    }
                    continue
                }
            }

            // Text node up to next '<'
            let textStart = index
            index += 1
            while index < count, scalars[index] != "<" {
                index += 1
            }
            let rawText = decodeScalarSlice(scalars[textStart..<index])
            let decoded = decodeEntities(rawText)
            appendText(decoded, to: stack.last)
        }

        return document
    }

    private static func appendText(_ text: String, to parent: HTMLDOMNode?) {
        guard !text.isEmpty, let parent else { return }
        if let last = parent.children.last, last.kind == .text {
            last.textContent.append(text)
        } else {
            parent.appendChild(HTMLDOMNode(kind: .text, textContent: text))
        }
    }

    private struct ParsedTag {
        let tagName: String
        let attributes: [String: String]
        let attributeOrder: [String]
        let selfClosing: Bool
        let nextIndex: Int
    }

    private static func parseStartTag(_ scalars: [Unicode.Scalar], from start: Int) -> ParsedTag {
        let count = scalars.count
        var cursor = start
        while cursor < count,
              !scalars[cursor].properties.isWhitespace,
              scalars[cursor] != ">",
              scalars[cursor] != "/" {
            cursor += 1
        }
        let tagName = decodeScalarSlice(scalars[start..<cursor]).lowercased()

        var attributes: [String: String] = [:]
        var attributeOrder: [String] = []
        var selfClosing = false

        while cursor < count {
            while cursor < count, scalars[cursor].properties.isWhitespace {
                cursor += 1
            }
            if cursor >= count {
                break
            }
            if scalars[cursor] == ">" {
                cursor += 1
                break
            }
            if scalars[cursor] == "/" {
                if cursor + 1 < count, scalars[cursor + 1] == ">" {
                    selfClosing = true
                    cursor += 2
                    break
                }
                cursor += 1
                continue
            }

            let nameStart = cursor
            while cursor < count,
                  !scalars[cursor].properties.isWhitespace,
                  scalars[cursor] != "=",
                  scalars[cursor] != ">",
                  scalars[cursor] != "/" {
                cursor += 1
            }
            let attrName = decodeScalarSlice(scalars[nameStart..<cursor]).lowercased()
            if attrName.isEmpty {
                cursor += 1
                continue
            }

            while cursor < count, scalars[cursor].properties.isWhitespace {
                cursor += 1
            }

            var attrValue = ""
            if cursor < count, scalars[cursor] == "=" {
                cursor += 1
                while cursor < count, scalars[cursor].properties.isWhitespace {
                    cursor += 1
                }
                if cursor < count, (scalars[cursor] == "\"" || scalars[cursor] == "'") {
                    let quote = scalars[cursor]
                    cursor += 1
                    let valStart = cursor
                    while cursor < count, scalars[cursor] != quote {
                        cursor += 1
                    }
                    attrValue = decodeEntities(decodeScalarSlice(scalars[valStart..<cursor]))
                    if cursor < count, scalars[cursor] == quote {
                        cursor += 1
                    }
                } else {
                    let valStart = cursor
                    while cursor < count,
                          !scalars[cursor].properties.isWhitespace,
                          scalars[cursor] != ">" {
                        cursor += 1
                    }
                    attrValue = decodeEntities(decodeScalarSlice(scalars[valStart..<cursor]))
                }
            }

            if attributes[attrName] == nil {
                attributeOrder.append(attrName)
            }
            attributes[attrName] = attrValue
        }

        return ParsedTag(
            tagName: tagName,
            attributes: attributes,
            attributeOrder: attributeOrder,
            selfClosing: selfClosing,
            nextIndex: cursor
        )
    }

    private static func isASCIIAlpha(_ scalar: Unicode.Scalar) -> Bool {
        (scalar.value >= 65 && scalar.value <= 90) || (scalar.value >= 97 && scalar.value <= 122)
    }

    private static func matches(_ scalars: [Unicode.Scalar], at index: Int, literal: String) -> Bool {
        let lit = Array(literal.unicodeScalars)
        guard index + lit.count <= scalars.count else { return false }
        for offset in 0..<lit.count {
            if scalars[index + offset] != lit[offset] { return false }
        }
        return true
    }

    private static func matchesCaseInsensitive(_ scalars: [Unicode.Scalar], at index: Int, literal: String) -> Bool {
        let lit = Array(literal.lowercased().unicodeScalars)
        guard index + lit.count <= scalars.count else { return false }
        for offset in 0..<lit.count {
            let ch = scalars[index + offset]
            let lower = (ch.value >= 65 && ch.value <= 90) ? Unicode.Scalar(ch.value + 32)! : ch
            if lower != lit[offset] { return false }
        }
        return true
    }

    private static func findLiteral(_ scalars: [Unicode.Scalar], from start: Int, literal: String) -> Int? {
        let lit = Array(literal.unicodeScalars)
        guard lit.count > 0, start + lit.count <= scalars.count else { return nil }
        var i = start
        let limit = scalars.count - lit.count
        while i <= limit {
            var matched = true
            for j in 0..<lit.count {
                if scalars[i + j] != lit[j] {
                    matched = false
                    break
                }
            }
            if matched { return i }
            i += 1
        }
        return nil
    }

    private static func findClosingRawTag(_ scalars: [Unicode.Scalar], from start: Int, closingTagLower: String) -> Int? {
        let lit = Array(closingTagLower.unicodeScalars)
        guard start + lit.count <= scalars.count else { return nil }
        var i = start
        let limit = scalars.count - lit.count
        while i <= limit {
            if matchesCaseInsensitive(scalars, at: i, literal: closingTagLower) {
                let after = i + lit.count
                if after == scalars.count || scalars[after] == ">" || scalars[after].properties.isWhitespace {
                    return i
                }
            }
            i += 1
        }
        return nil
    }

    private static func findChar(_ scalars: [Unicode.Scalar], from start: Int, target: Unicode.Scalar) -> Int? {
        var i = start
        while i < scalars.count {
            if scalars[i] == target { return i }
            i += 1
        }
        return nil
    }

    private static func decodeScalarSlice(_ slice: ArraySlice<Unicode.Scalar>) -> String {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: slice)
        return String(view)
    }

    // MARK: - Entities & Escaping

    private static let namedEntities: [String: String] = [
        "amp": "&",
        "lt": "<",
        "gt": ">",
        "quot": "\"",
        "apos": "'",
        "nbsp": "\u{00A0}",
        "copy": "©",
        "reg": "®",
        "trade": "™",
        "mdash": "—",
        "ndash": "–",
        "hellip": "…",
        "laquo": "«",
        "raquo": "»",
        "times": "×",
        "divide": "÷",
        "middot": "·",
        "bull": "•",
        "lsquo": "‘",
        "rsquo": "’",
        "ldquo": "“",
        "rdquo": "”"
    ]

    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = ""
        result.reserveCapacity(text.count)
        var index = text.startIndex

        while index < text.endIndex {
            if text[index] == "&",
               let semi = text[index...].firstIndex(of: ";"),
               text.distance(from: index, to: semi) <= 12 {
                let entityBody = String(text[text.index(after: index)..<semi])
                if let decoded = decodeSingleEntity(entityBody) {
                    result.append(decoded)
                    index = text.index(after: semi)
                    continue
                }
            }
            result.append(text[index])
            index = text.index(after: index)
        }
        return result
    }

    private static func decodeSingleEntity(_ body: String) -> String? {
        if body.hasPrefix("#x") || body.hasPrefix("#X") {
            let hex = String(body.dropFirst(2))
            if let codePoint = UInt32(hex, radix: 16), let scalar = Unicode.Scalar(codePoint) {
                return String(scalar)
            }
            return nil
        }
        if body.hasPrefix("#") {
            let dec = String(body.dropFirst(1))
            if let codePoint = UInt32(dec, radix: 10), let scalar = Unicode.Scalar(codePoint) {
                return String(scalar)
            }
            return nil
        }
        return namedEntities[body] ?? namedEntities[body.lowercased()]
    }

    static func escapeHTMLText(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    static func escapeHTMLAttribute(_ text: String) -> String {
        escapeHTMLText(text).replacingOccurrences(of: "\"", with: "&quot;")
    }
}

// MARK: - Pure Swift CSS Selector Engine

enum CSSSelectorEngine {
    enum Combinator {
        case descendant
        case child
        case adjacentSibling
        case generalSibling
    }

    enum AttributeOperator: String {
        case exists
        case equals = "="
        case includesWord = "~="
        case dashPrefix = "|="
        case prefix = "^="
        case suffix = "$="
        case substring = "*="
    }

    struct AttributeMatcher {
        let name: String
        let op: AttributeOperator
        let value: String?
        let caseInsensitive: Bool
    }

    enum PseudoClass {
        case firstChild
        case lastChild
        case onlyChild
        case firstOfType
        case lastOfType
        case onlyOfType
        case nthChild(step: Int, offset: Int, fromEnd: Bool)
        case nthOfType(step: Int, offset: Int, fromEnd: Bool)
        case empty
        case root
        case not([ComplexSelector])
        case isAny([ComplexSelector])
    }

    struct CompoundSelector {
        var tag: String?
        var id: String?
        var classes: [String] = []
        var attributes: [AttributeMatcher] = []
        var pseudos: [PseudoClass] = []
    }

    struct ComplexSelector {
        // Right-to-left or sequential: head is leftmost, rest are (combinator, compound) pairs.
        var head: CompoundSelector
        var tail: [(combinator: Combinator, compound: CompoundSelector)]
    }

    static func queryFirst(selector: String, within root: HTMLDOMNode) -> HTMLDOMNode? {
        let selectors = parseSelectorList(selector)
        guard !selectors.isEmpty else { return nil }
        return depthFirstFindFirst(node: root, root: root, selectors: selectors)
    }

    static func queryAll(selector: String, within root: HTMLDOMNode) -> [HTMLDOMNode] {
        let selectors = parseSelectorList(selector)
        guard !selectors.isEmpty else { return [] }
        var matches: [HTMLDOMNode] = []
        depthFirstCollect(node: root, root: root, selectors: selectors, into: &matches)
        return matches
    }

    private static func depthFirstFindFirst(
        node: HTMLDOMNode,
        root: HTMLDOMNode,
        selectors: [ComplexSelector]
    ) -> HTMLDOMNode? {
        for child in node.children where child.kind == .element {
            if selectors.contains(where: { matchesComplex($0, element: child, rootScope: root) }) {
                return child
            }
            if let nested = depthFirstFindFirst(node: child, root: root, selectors: selectors) {
                return nested
            }
        }
        return nil
    }

    private static func depthFirstCollect(
        node: HTMLDOMNode,
        root: HTMLDOMNode,
        selectors: [ComplexSelector],
        into results: inout [HTMLDOMNode]
    ) {
        for child in node.children where child.kind == .element {
            if selectors.contains(where: { matchesComplex($0, element: child, rootScope: root) }) {
                results.append(child)
            }
            depthFirstCollect(node: child, root: root, selectors: selectors, into: &results)
        }
    }

    private static func matchesComplex(
        _ selector: ComplexSelector,
        element: HTMLDOMNode,
        rootScope: HTMLDOMNode
    ) -> Bool {
        // Build ordered array of compounds: [head, tail[0].compound, ...]
        var compounds = [selector.head]
        var combinators: [Combinator] = []
        for segment in selector.tail {
            combinators.append(segment.combinator)
            compounds.append(segment.compound)
        }
        return matchRecursive(
            compounds: compounds,
            combinators: combinators,
            index: compounds.count - 1,
            element: element,
            rootScope: rootScope
        )
    }

    private static func matchRecursive(
        compounds: [CompoundSelector],
        combinators: [Combinator],
        index: Int,
        element: HTMLDOMNode,
        rootScope: HTMLDOMNode
    ) -> Bool {
        guard matchesCompound(compounds[index], element: element, rootScope: rootScope) else {
            return false
        }
        if index == 0 {
            return true
        }
        let combinator = combinators[index - 1]
        switch combinator {
        case .child:
            guard let parent = element.parentElement else { return false }
            return matchRecursive(
                compounds: compounds,
                combinators: combinators,
                index: index - 1,
                element: parent,
                rootScope: rootScope
            )
        case .descendant:
            var ancestor = element.parentElement
            while let current = ancestor {
                if matchRecursive(
                    compounds: compounds,
                    combinators: combinators,
                    index: index - 1,
                    element: current,
                    rootScope: rootScope
                ) {
                    return true
                }
                ancestor = current.parentElement
            }
            return false
        case .adjacentSibling:
            guard let prev = element.previousElementSibling else { return false }
            return matchRecursive(
                compounds: compounds,
                combinators: combinators,
                index: index - 1,
                element: prev,
                rootScope: rootScope
            )
        case .generalSibling:
            var prev = element.previousElementSibling
            while let current = prev {
                if matchRecursive(
                    compounds: compounds,
                    combinators: combinators,
                    index: index - 1,
                    element: current,
                    rootScope: rootScope
                ) {
                    return true
                }
                prev = current.previousElementSibling
            }
            return false
        }
    }

    private static func matchesCompound(
        _ compound: CompoundSelector,
        element: HTMLDOMNode,
        rootScope: HTMLDOMNode
    ) -> Bool {
        if let tag = compound.tag, tag != "*", element.tagName != tag {
            return false
        }
        if let id = compound.id, element.id != id {
            return false
        }
        if !compound.classes.isEmpty {
            let classSet = Set(element.classNames)
            for required in compound.classes where !classSet.contains(required) {
                return false
            }
        }
        for attr in compound.attributes {
            if !matchesAttribute(attr, element: element) {
                return false
            }
        }
        for pseudo in compound.pseudos {
            if !matchesPseudo(pseudo, element: element, rootScope: rootScope) {
                return false
            }
        }
        return true
    }

    private static func matchesAttribute(_ attr: AttributeMatcher, element: HTMLDOMNode) -> Bool {
        guard let actualRaw = element.attributes[attr.name] else {
            return false
        }
        if attr.op == .exists {
            return true
        }
        guard let expectedRaw = attr.value else { return false }
        let actual = attr.caseInsensitive ? actualRaw.lowercased() : actualRaw
        let expected = attr.caseInsensitive ? expectedRaw.lowercased() : expectedRaw

        switch attr.op {
        case .exists:
            return true
        case .equals:
            return actual == expected
        case .includesWord:
            guard !expected.isEmpty else { return false }
            return actual.split(whereSeparator: { $0.isWhitespace }).contains { String($0) == expected }
        case .dashPrefix:
            return actual == expected || actual.hasPrefix("\(expected)-")
        case .prefix:
            return !expected.isEmpty && actual.hasPrefix(expected)
        case .suffix:
            return !expected.isEmpty && actual.hasSuffix(expected)
        case .substring:
            return !expected.isEmpty && actual.contains(expected)
        }
    }

    private static func matchesPseudo(
        _ pseudo: PseudoClass,
        element: HTMLDOMNode,
        rootScope: HTMLDOMNode
    ) -> Bool {
        switch pseudo {
        case .firstChild:
            return elementIndexInParent(element) == 1
        case .lastChild:
            guard let info = elementIndexAndTotalInParent(element) else { return false }
            return info.index == info.total
        case .onlyChild:
            guard let info = elementIndexAndTotalInParent(element) else { return false }
            return info.total == 1
        case .firstOfType:
            return elementTypeIndexAndTotal(element)?.index == 1
        case .lastOfType:
            guard let info = elementTypeIndexAndTotal(element) else { return false }
            return info.index == info.total
        case .onlyOfType:
            guard let info = elementTypeIndexAndTotal(element) else { return false }
            return info.total == 1
        case .nthChild(let step, let offset, let fromEnd):
            guard let info = elementIndexAndTotalInParent(element) else { return false }
            let position = fromEnd ? (info.total - info.index + 1) : info.index
            return matchesNth(position: position, step: step, offset: offset)
        case .nthOfType(let step, let offset, let fromEnd):
            guard let info = elementTypeIndexAndTotal(element) else { return false }
            let position = fromEnd ? (info.total - info.index + 1) : info.index
            return matchesNth(position: position, step: step, offset: offset)
        case .empty:
            return element.children.allSatisfy {
                $0.kind == .comment || ($0.kind == .text && $0.textContent.isEmpty)
            }
        case .root:
            return element.parent?.kind == .document || element.tagName == "html"
        case .not(let inner):
            return !inner.contains(where: { matchesComplex($0, element: element, rootScope: rootScope) })
        case .isAny(let inner):
            return inner.contains(where: { matchesComplex($0, element: element, rootScope: rootScope) })
        }
    }

    private static func elementIndexInParent(_ element: HTMLDOMNode) -> Int? {
        elementIndexAndTotalInParent(element)?.index
    }

    private static func elementIndexAndTotalInParent(_ element: HTMLDOMNode) -> (index: Int, total: Int)? {
        guard let parent = element.parent else { return nil }
        let siblings = parent.elementChildren
        guard let idx = siblings.firstIndex(where: { $0 === element }) else { return nil }
        return (idx + 1, siblings.count)
    }

    private static func elementTypeIndexAndTotal(_ element: HTMLDOMNode) -> (index: Int, total: Int)? {
        guard let parent = element.parent else { return nil }
        let sameType = parent.elementChildren.filter { $0.tagName == element.tagName }
        guard let idx = sameType.firstIndex(where: { $0 === element }) else { return nil }
        return (idx + 1, sameType.count)
    }

    private static func matchesNth(position: Int, step: Int, offset: Int) -> Bool {
        if step == 0 {
            return position == offset
        }
        let diff = position - offset
        if step > 0 {
            return diff >= 0 && diff % step == 0
        } else {
            return diff <= 0 && diff % step == 0
        }
    }

    // MARK: - CSS Selector Parser

    static func parseSelectorList(_ raw: String) -> [ComplexSelector] {
        splitTopLevel(raw, separator: ",").compactMap { parseComplexSelector($0) }
    }

    private static func parseComplexSelector(_ raw: String) -> ComplexSelector? {
        let chars = Array(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !chars.isEmpty else { return nil }

        var index = 0
        var compounds: [CompoundSelector] = []
        var combinators: [Combinator] = []

        while index < chars.count {
            let (compound, nextIndex) = parseCompound(chars, from: index)
            compounds.append(compound)
            index = nextIndex

            var sawWhitespace = false
            while index < chars.count, chars[index].isWhitespace {
                sawWhitespace = true
                index += 1
            }
            if index >= chars.count {
                break
            }

            let ch = chars[index]
            if ch == ">" {
                combinators.append(.child)
                index += 1
            } else if ch == "+" {
                combinators.append(.adjacentSibling)
                index += 1
            } else if ch == "~" {
                combinators.append(.generalSibling)
                index += 1
            } else if sawWhitespace {
                combinators.append(.descendant)
            } else {
                // Unexpected character; bail gracefully.
                return nil
            }

            while index < chars.count, chars[index].isWhitespace {
                index += 1
            }
        }

        guard let head = compounds.first else { return nil }
        var tail: [(combinator: Combinator, compound: CompoundSelector)] = []
        for idx in 1..<compounds.count {
            guard idx - 1 < combinators.count else { break }
            tail.append((combinators[idx - 1], compounds[idx]))
        }
        return ComplexSelector(head: head, tail: tail)
    }

    private static func parseCompound(_ chars: [Character], from start: Int) -> (CompoundSelector, Int) {
        var compound = CompoundSelector()
        var index = start

        if index < chars.count {
            if chars[index] == "*" {
                compound.tag = "*"
                index += 1
            } else if isIdentStart(chars[index]) {
                let (ident, next) = readIdentifier(chars, from: index)
                compound.tag = ident.lowercased()
                index = next
            }
        }

        while index < chars.count {
            let ch = chars[index]
            if ch.isWhitespace || ch == ">" || ch == "+" || ch == "~" {
                break
            }
            if ch == "#" {
                index += 1
                let (ident, next) = readIdentifier(chars, from: index)
                compound.id = ident
                index = next
            } else if ch == "." {
                index += 1
                let (ident, next) = readIdentifier(chars, from: index)
                if !ident.isEmpty {
                    compound.classes.append(ident)
                }
                index = next
            } else if ch == "[" {
                let (attr, next) = parseAttributeMatcher(chars, from: index)
                if let attr {
                    compound.attributes.append(attr)
                }
                index = next
            } else if ch == ":" {
                index += 1
                if index < chars.count, chars[index] == ":" {
                    index += 1
                }
                let (name, afterName) = readIdentifier(chars, from: index)
                index = afterName
                var argument: String?
                if index < chars.count, chars[index] == "(" {
                    let (arg, afterArg) = readBalancedParens(chars, from: index)
                    argument = arg
                    index = afterArg
                }
                if let pseudo = parsePseudoClass(name: name.lowercased(), argument: argument) {
                    compound.pseudos.append(pseudo)
                }
            } else {
                index += 1
            }
        }

        return (compound, index)
    }

    private static func parseAttributeMatcher(_ chars: [Character], from start: Int) -> (AttributeMatcher?, Int) {
        var index = start + 1
        while index < chars.count, chars[index].isWhitespace { index += 1 }
        let (attrName, afterName) = readIdentifier(chars, from: index)
        index = afterName
        while index < chars.count, chars[index].isWhitespace { index += 1 }

        guard index < chars.count else { return (nil, index) }
        if chars[index] == "]" {
            return (
                AttributeMatcher(name: attrName.lowercased(), op: .exists, value: nil, caseInsensitive: false),
                index + 1
            )
        }

        var opString = ""
        if ["~", "|", "^", "$", "*"].contains(chars[index]) {
            opString.append(chars[index])
            index += 1
        }
        if index < chars.count, chars[index] == "=" {
            opString.append("=")
            index += 1
        }
        let op = AttributeOperator(rawValue: opString) ?? .equals

        while index < chars.count, chars[index].isWhitespace { index += 1 }
        let value: String
        if index < chars.count, (chars[index] == "\"" || chars[index] == "'") {
            let quote = chars[index]
            index += 1
            var buf = ""
            while index < chars.count, chars[index] != quote {
                if chars[index] == "\\", index + 1 < chars.count {
                    index += 1
                }
                buf.append(chars[index])
                index += 1
            }
            if index < chars.count, chars[index] == quote {
                index += 1
            }
            value = buf
        } else {
            var buf = ""
            while index < chars.count, !chars[index].isWhitespace, chars[index] != "]" {
                buf.append(chars[index])
                index += 1
            }
            value = buf
        }

        while index < chars.count, chars[index].isWhitespace { index += 1 }
        var caseInsensitive = false
        if index < chars.count, (chars[index] == "i" || chars[index] == "I") {
            caseInsensitive = true
            index += 1
        } else if index < chars.count, (chars[index] == "s" || chars[index] == "S") {
            index += 1
        }
        while index < chars.count, chars[index] != "]" { index += 1 }
        if index < chars.count, chars[index] == "]" { index += 1 }

        return (
            AttributeMatcher(name: attrName.lowercased(), op: op, value: value, caseInsensitive: caseInsensitive),
            index
        )
    }

    private static func parsePseudoClass(name: String, argument: String?) -> PseudoClass? {
        switch name {
        case "first-child":
            return .firstChild
        case "last-child":
            return .lastChild
        case "only-child":
            return .onlyChild
        case "first-of-type":
            return .firstOfType
        case "last-of-type":
            return .lastOfType
        case "only-of-type":
            return .onlyOfType
        case "empty":
            return .empty
        case "root":
            return .root
        case "nth-child":
            guard let argument, let parsed = parseAnPlusB(argument) else { return nil }
            return .nthChild(step: parsed.step, offset: parsed.offset, fromEnd: false)
        case "nth-last-child":
            guard let argument, let parsed = parseAnPlusB(argument) else { return nil }
            return .nthChild(step: parsed.step, offset: parsed.offset, fromEnd: true)
        case "nth-of-type":
            guard let argument, let parsed = parseAnPlusB(argument) else { return nil }
            return .nthOfType(step: parsed.step, offset: parsed.offset, fromEnd: false)
        case "nth-last-of-type":
            guard let argument, let parsed = parseAnPlusB(argument) else { return nil }
            return .nthOfType(step: parsed.step, offset: parsed.offset, fromEnd: true)
        case "not":
            guard let argument else { return nil }
            return .not(parseSelectorList(argument))
        case "is", "where":
            guard let argument else { return nil }
            return .isAny(parseSelectorList(argument))
        default:
            return nil
        }
    }

    private static func parseAnPlusB(_ raw: String) -> (step: Int, offset: Int)? {
        let normalized = raw.lowercased().filter { !$0.isWhitespace }
        if normalized == "odd" { return (2, 1) }
        if normalized == "even" { return (2, 0) }
        if let exact = Int(normalized) { return (0, exact) }
        guard let nIdx = normalized.firstIndex(of: "n") else { return nil }

        let aPart = String(normalized[..<nIdx])
        let bPart = String(normalized[normalized.index(after: nIdx)...])

        let step: Int
        if aPart.isEmpty || aPart == "+" {
            step = 1
        } else if aPart == "-" {
            step = -1
        } else if let parsedA = Int(aPart) {
            step = parsedA
        } else {
            return nil
        }

        let offset: Int
        if bPart.isEmpty {
            offset = 0
        } else if let parsedB = Int(bPart) {
            offset = parsedB
        } else {
            return nil
        }
        return (step, offset)
    }

    private static func readIdentifier(_ chars: [Character], from start: Int) -> (String, Int) {
        var index = start
        var ident = ""
        while index < chars.count {
            let ch = chars[index]
            if ch == "\\", index + 1 < chars.count {
                index += 1
                ident.append(chars[index])
                index += 1
                continue
            }
            if ch.isLetter || ch.isNumber || ch == "-" || ch == "_" || (ch.asciiValue ?? 128) >= 128 {
                ident.append(ch)
                index += 1
            } else {
                break
            }
        }
        return (ident, index)
    }

    private static func isIdentStart(_ ch: Character) -> Bool {
        ch.isLetter || ch == "_" || ch == "-" || ch == "\\" || (ch.asciiValue ?? 128) >= 128
    }

    private static func readBalancedParens(_ chars: [Character], from start: Int) -> (String, Int) {
        var depth = 0
        var index = start
        var content = ""
        var quote: Character?
        while index < chars.count {
            let ch = chars[index]
            if let activeQuote = quote {
                if ch == activeQuote { quote = nil }
                content.append(ch)
                index += 1
                continue
            }
            if ch == "\"" || ch == "'" {
                quote = ch
                content.append(ch)
            } else if ch == "(" {
                if depth > 0 { content.append(ch) }
                depth += 1
            } else if ch == ")" {
                depth -= 1
                if depth == 0 {
                    index += 1
                    break
                }
                content.append(ch)
            } else {
                content.append(ch)
            }
            index += 1
        }
        return (content, index)
    }

    private static func splitTopLevel(_ raw: String, separator: Character) -> [String] {
        var parts: [String] = []
        var current = ""
        var parenDepth = 0
        var bracketDepth = 0
        var quote: Character?

        for ch in raw {
            if let activeQuote = quote {
                if ch == activeQuote { quote = nil }
                current.append(ch)
                continue
            }
            if ch == "\"" || ch == "'" {
                quote = ch
                current.append(ch)
            } else if ch == "(" {
                parenDepth += 1
                current.append(ch)
            } else if ch == ")" {
                parenDepth = max(0, parenDepth - 1)
                current.append(ch)
            } else if ch == "[" {
                bracketDepth += 1
                current.append(ch)
            } else if ch == "]" {
                bracketDepth = max(0, bracketDepth - 1)
                current.append(ch)
            } else if ch == separator && parenDepth == 0 && bracketDepth == 0 {
                let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { parts.append(trimmed) }
                current = ""
            } else {
                current.append(ch)
            }
        }
        let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { parts.append(trimmed) }
        return parts
    }
}
