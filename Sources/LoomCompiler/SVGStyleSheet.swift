import Foundation

struct SVGStyleSheet {
    private enum Combinator { case descendant, child }
    private enum Outcome { case matched, failed, exhausted }

    private struct Compound {
        var type: String?
        var isRoot = false
        var ids: [String] = []
        var classes: [String] = []
        var attributes: [(name: String, known: SVGName?, value: String?)] = []

        var specificity: Int {
            let middle = classes.count + attributes.count + (isRoot ? 1 : 0)
            return (min(ids.count, 1023) << 20) | (min(middle, 1023) << 10) | (type == nil ? 0 : 1)
        }

        func matches(_ node: Node, isRoot: Bool, sourceBytes: [UInt8]) -> Bool {
            if let type, type != node.element.name { return false }
            if self.isRoot, !isRoot { return false }
            let attrs = node.element.attrs
            if !ids.isEmpty {
                guard let id = attrs[.id] else { return false }
                for wanted in ids where wanted != id { return false }
            }
            if !classes.isEmpty {
                for wanted in classes where !node.hasClass(wanted) { return false }
            }
            if !attributes.isEmpty {
                for (name, known, value) in attributes {
                    let actual: String?
                    if let known {
                        if let found = attrs[known] {
                            actual = found
                        } else if known == .d, node.element.rawDStart >= 0 {
                            actual = String(decoding: sourceBytes[Int(node.element.rawDStart)..<Int(node.element.rawDEnd)], as: UTF8.self)
                        } else {
                            actual = nil
                        }
                    } else {
                        actual = attrs.others[name]
                    }
                    guard let actual else { return false }
                    if let value, actual != value { return false }
                }
            }
            return true
        }
    }

    private struct Declaration {
        let name: String
        let known: SVGName?
        let value: String
        let isImportant: Bool
    }

    private struct Rule {
        let compounds: [Compound]
        let combinators: [Combinator]
        let specificity: Int
        let declarations: [Declaration]
        let hasDuplicateNames: Bool
    }

    private struct Node {
        let element: XMLElement
        let singleClass: String?
        let classes: [String]

        init(_ element: XMLElement, splitClasses: Bool) {
            self.element = element
            guard splitClasses, let raw = element.attrs[.className], !raw.isEmpty else {
                singleClass = nil
                classes = []
                return
            }
            var hasSpace = false
            for byte in raw.utf8 {
                if byte == 0x20 || byte == 0x09 || byte == 0x0a || byte == 0x0d || byte >= 0x80 {
                    hasSpace = true
                    break
                }
            }
            if !hasSpace {
                singleClass = raw
                classes = []
            } else {
                singleClass = nil
                classes = raw.split(whereSeparator: \.isWhitespace).map(String.init)
            }
        }

        func hasClass(_ wanted: String) -> Bool {
            if let singleClass { return singleClass == wanted }
            return classes.contains(wanted)
        }
    }

    private static let properties: Set<String> = [
        "color", "fill", "fill-opacity", "fill-rule", "clip-rule", "clip-path", "stroke", "stroke-opacity", "stroke-width", "stroke-linecap",
        "stroke-linejoin", "stroke-miterlimit", "stroke-dasharray", "stroke-dashoffset", "paint-order", "opacity", "display", "visibility", "stop-color",
        "stop-opacity", "filter", "mask", "transform-origin", "transform-box", "font-size", "overflow", "marker", "marker-start", "marker-mid", "marker-end",
    ]
    static let paints: Set<String> = ["color", "fill", "stroke", "stop-color"]

    static func expandedNames(_ name: String) -> [String] {
        name == "marker" ? ["marker-start", "marker-mid", "marker-end"] : [name]
    }

    private static let maximumCompounds = 16
    private static let maximumNesting = 8

    private(set) var warnings: [String] = []
    private var rules: [Rule] = []
    private var byID: [String: [Int]] = [:]
    private var byClass: [String: [Int]] = [:]
    private var byType: [String: [Int]] = [:]
    private var universal: [Int] = []
    private let maximumSteps: Int
    private(set) var steps = 0
    private(set) var copied = 0

    init(maximumSteps: Int) { self.maximumSteps = maximumSteps }

    mutating func add(_ element: XMLElement) {
        let type = (element.attrs["type"] ?? "").trimmed(newlines: true).lowercased()
        guard type.isEmpty || type == "text/css" else {
            warnings.append("style sheets of type \(type.prefix(32)) are ignored")
            return
        }
        guard applies(media: element.attrs["media"] ?? "") else { return }
        let css = Self.withoutComments(Array(element.text.utf8))
        parseBlocks(css, 0..<css.count, nesting: 0)
    }

    mutating func apply(to root: XMLElement, sourceBytes: [UInt8] = [], indexed: Bool = true) throws {
        guard !rules.isEmpty else { return }
        let needsClasses = !byClass.isEmpty || rules.contains { $0.compounds.contains { !$0.classes.isEmpty } }
        var styled: [(XMLElement, [Declaration])] = []
        var path: [Node] = []
        var matched: [Int] = []
        try collect(root, needsClasses: needsClasses, indexed: indexed, sourceBytes: sourceBytes, &path, &matched, &styled)
        for (element, winners) in styled { Self.write(winners, to: element) }
    }

    private mutating func collect(
        _ element: XMLElement,
        needsClasses: Bool,
        indexed: Bool,
        sourceBytes: [UInt8],
        _ path: inout [Node],
        _ matched: inout [Int],
        _ styled: inout [(XMLElement, [Declaration])]
    ) throws {
        let node = Node(element, splitClasses: needsClasses)
        path.append(node)
        defer { path.removeLast() }
        matched.removeAll(keepingCapacity: true)
        let depth = path.count - 1
        func check(_ list: [Int]) throws {
            for index in list {
                if try match(rules[index], 0, path, depth, sourceBytes: sourceBytes) == .matched { matched.append(index) }
            }
        }
        if !indexed {
            try check(Array(rules.indices))
        } else {
            try check(universal)
            if let list = byType[element.name] { try check(list) }
            if !byID.isEmpty, let id = element.attrs[.id], let list = byID[id] { try check(list) }
            if !byClass.isEmpty {
                if let single = node.singleClass {
                    if let list = byClass[single] { try check(list) }
                } else if !node.classes.isEmpty {
                    var seen: Set<String> = []
                    for name in node.classes where seen.insert(name).inserted {
                        if let list = byClass[name] { try check(list) }
                    }
                }
            }
        }
        if matched.count == 1 {
            let rule = rules[matched[0]]
            for declaration in rule.declarations {
                copied += 1 + (declaration.isImportant ? declaration.value.utf8.count : 0)
            }
            guard copied >> 2 <= CompileWork.limit else { throw SVGError(message: "more than \(CompileWork.limit) steps to apply the styles") }
            if !rule.hasDuplicateNames {
                styled.append((element, rule.declarations))
            } else {
                styled.append((element, Self.mergeDeclarations([matched[0]], rules: rules)))
            }
        } else if matched.count > 1 {
            matched.sort { (rules[$0].specificity, $0) < (rules[$1].specificity, $1) }
            for index in matched {
                for declaration in rules[index].declarations {
                    copied += 1 + (declaration.isImportant ? declaration.value.utf8.count : 0)
                }
                guard copied >> 2 <= CompileWork.limit else { throw SVGError(message: "more than \(CompileWork.limit) steps to apply the styles") }
            }
            styled.append((element, Self.mergeDeclarations(matched, rules: rules)))
        }
        for child in element.children {
            try collect(child, needsClasses: needsClasses, indexed: indexed, sourceBytes: sourceBytes, &path, &matched, &styled)
        }
    }

    private static func mergeDeclarations(_ matched: [Int], rules: [Rule]) -> [Declaration] {
        var winners: [String: Declaration] = [:]
        for index in matched {
            for declaration in rules[index].declarations {
                if let known = winners[declaration.name], known.isImportant, !declaration.isImportant { continue }
                winners[declaration.name] = declaration
            }
        }
        return Array(winners.values)
    }

    private mutating func match(_ rule: Rule, _ position: Int, _ path: [Node], _ depth: Int, sourceBytes: [UInt8]) throws -> Outcome {
        steps += 1
        guard steps <= maximumSteps else { throw SVGError(message: "style sheets need more than \(maximumSteps) matching steps") }
        guard rule.compounds[position].matches(path[depth], isRoot: depth == 0, sourceBytes: sourceBytes) else { return .failed }
        guard position < rule.combinators.count else { return .matched }
        switch rule.combinators[position] {
        case .child:
            return depth > 0 ? try match(rule, position + 1, path, depth - 1, sourceBytes: sourceBytes) : .exhausted
        case .descendant:
            for ancestor in stride(from: depth - 1, through: 0, by: -1) {
                let outcome = try match(rule, position + 1, path, ancestor, sourceBytes: sourceBytes)
                if outcome != .failed { return outcome }
            }
            return .exhausted
        }
    }

    static func stripImportant(_ value: String) -> (value: String, isImportant: Bool) {
        guard value.utf8.contains(0x21), let mark = value.lastIndex(of: "!"),
              String(value[value.index(after: mark)...]).trimmed(newlines: true).lowercased() == "important" else {
            return (value, false)
        }
        return (String(value[..<mark]).trimmed(newlines: true), true)
    }

    private static func write(_ winners: [Declaration], to element: XMLElement) {
        var hasImportant = false
        for declaration in winners where declaration.isImportant {
            hasImportant = true
            break
        }
        if !hasImportant {
            for declaration in winners {
                if let known = declaration.known {
                    element.attrs[known] = declaration.value
                } else {
                    element.attrs.others[declaration.name] = declaration.value
                }
            }
            return
        }
        let inline = withoutComments(Array((element.attrs[.style] ?? "").utf8))
        let fixed = Set(inlineDeclarations(inline).compactMap { part -> String? in
            guard let colon = part.firstIndex(of: ":"), Self.stripImportant(String(part[part.index(after: colon)...])).isImportant else { return nil }
            return String(part[..<colon]).trimmed(newlines: true).lowercased()
        })
        var important = ""
        for declaration in winners {
            if !declaration.isImportant {
                if let known = declaration.known {
                    element.attrs[known] = declaration.value
                } else {
                    element.attrs.others[declaration.name] = declaration.value
                }
            } else if !fixed.contains(declaration.name) {
                important += "\(declaration.name):\(declaration.value)!important;"
            }
        }
        if !important.isEmpty { element.attrs[.style] = important + String(decoding: inline, as: UTF8.self) }
    }

    private mutating func applies(media: String) -> Bool {
        let queries = media.lowercased().split(separator: ",").map { String($0).trimmed(newlines: true) }
        if queries.isEmpty || queries.contains(where: { $0.isEmpty || $0 == "all" || $0 == "screen" }) { return true }
        if queries.contains(where: { $0 != "print" }) { warnings.append("media conditions in style sheets are ignored with their rules") }
        return false
    }

    private mutating func parseBlocks(_ css: [UInt8], _ range: Range<Int>, nesting: Int) {
        var start = range.lowerBound
        while start < range.upperBound {
            while start < range.upperBound, Self.isSpace(css[start]) { start += 1 }
            let isAtRule = start < range.upperBound && css[start] == UInt8(ascii: "@")
            let end = Self.end(css, start..<range.upperBound) { $0 == UInt8(ascii: "{") || isAtRule && $0 == UInt8(ascii: ";") }
            let prelude = Self.string(css, start..<end)
            guard end < range.upperBound, css[end] == UInt8(ascii: "{") else {
                if prelude.lowercased().hasPrefix("@import") { warnings.append("external references are ignored") }
                start = end + 1
                continue
            }
            let close = Self.closingBrace(css, end + 1..<range.upperBound)
            if isAtRule {
                parseAtRule(prelude, css, end + 1..<close, nesting: nesting)
            } else {
                parseRule(prelude, css, end + 1..<close)
            }
            start = close + 1
        }
    }

    private mutating func parseAtRule(_ prelude: String, _ css: [UInt8], _ body: Range<Int>, nesting: Int) {
        let name = String(prelude.prefix { !$0.isWhitespace && $0 != "(" }).lowercased()
        switch name {
        case "@media":
            guard nesting < Self.maximumNesting, applies(media: String(prelude.dropFirst(name.count))) else { return }
            parseBlocks(css, body, nesting: nesting + 1)
        case "@font-face", "@page": break
        case "@keyframes", "@-webkit-keyframes": warnings.append("SVG animations are ignored; animate with Loom modifiers")
        default: warnings.append("\(name.prefix(32)) rules in style sheets are ignored")
        }
    }

    private mutating func parseRule(_ prelude: String, _ css: [UInt8], _ body: Range<Int>) {
        let declarations = parseDeclarations(css, body)
        guard !declarations.isEmpty else { return }
        var seen: Set<String> = []
        var hasDuplicateNames = false
        for declaration in declarations where !seen.insert(declaration.name).inserted {
            hasDuplicateNames = true
            break
        }
        let source = Array(prelude.utf8)
        var start = 0
        while start <= source.count {
            let end = Self.end(source, start..<source.count) { $0 == UInt8(ascii: ",") }
            if let (compounds, combinators) = Self.selector(source[start..<end]) {
                add(Rule(compounds: compounds, combinators: combinators, specificity: compounds.reduce(0) { $0 + $1.specificity }, declarations: declarations, hasDuplicateNames: hasDuplicateNames))
            } else {
                warnings.append("the style selector \(Self.string(source, start..<end).prefix(48)) is not supported and is ignored")
            }
            start = end + 1
        }
    }

    private mutating func add(_ rule: Rule) {
        let index = rules.count
        rules.append(rule)
        let subject = rule.compounds[0]
        if let id = subject.ids.first {
            byID[id, default: []].append(index)
        } else if let name = subject.classes.first {
            byClass[name, default: []].append(index)
        } else if let type = subject.type {
            byType[type, default: []].append(index)
        } else {
            universal.append(index)
        }
    }

    private mutating func parseDeclarations(_ css: [UInt8], _ body: Range<Int>) -> [Declaration] {
        var out: [Declaration] = []
        var start = body.lowerBound
        while start < body.upperBound {
            let end = Self.end(css, start..<body.upperBound) { $0 == UInt8(ascii: ";") }
            let text = Self.string(css, start..<end)
            start = end + 1
            guard let colon = text.firstIndex(of: ":"), !text.contains("{"), !text.contains(";") else { continue }
            let name = String(text[..<colon]).trimmed(newlines: true).lowercased()
            let (value, isImportant) = Self.stripImportant(String(text[text.index(after: colon)...]).trimmed(newlines: true))
            if name == "transform" { warnings.append("transform in style sheets is ignored; use the transform attribute") }
            guard Self.properties.contains(name), !value.isEmpty else { continue }
            guard !Self.paints.contains(name) || Self.isPaint(value) else {
                warnings.append("unknown paint \(value.prefix(32))")
                continue
            }
            for property in Self.expandedNames(name) {
                out.append(Declaration(name: property, known: SVGName.known[property], value: value, isImportant: isImportant))
            }
        }
        return out
    }

    private static func selector(_ source: ArraySlice<UInt8>) -> ([Compound], [Combinator])? {
        var compounds: [Compound] = []
        var combinators: [Combinator] = []
        var pending: Combinator?
        var i = source.startIndex
        while true {
            let start = i
            while i < source.endIndex, isSpace(source[i]) { i += 1 }
            guard i < source.endIndex else { break }
            if source[i] == UInt8(ascii: ">") {
                guard !compounds.isEmpty, pending == nil else { return nil }
                pending = .child
                i += 1
                continue
            }
            if !compounds.isEmpty {
                guard pending != nil || i > start else { return nil }
                combinators.append(pending ?? .descendant)
                pending = nil
            }
            guard compounds.count < maximumCompounds, let next = compound(source, &i) else { return nil }
            compounds.append(next)
        }
        guard !compounds.isEmpty, pending == nil else { return nil }
        return (compounds.reversed(), combinators.reversed())
    }

    private static func compound(_ source: ArraySlice<UInt8>, _ i: inout Int) -> Compound? {
        var out = Compound()
        let start = i
        if source[i] == UInt8(ascii: "*") {
            i += 1
        } else {
            out.type = identifier(source, &i)
        }
        while i < source.endIndex {
            let mark = source[i]
            if mark == UInt8(ascii: ".") || mark == UInt8(ascii: "#") {
                i += 1
                guard let name = identifier(source, &i) else { return nil }
                if mark == UInt8(ascii: ".") { out.classes.append(name) } else { out.ids.append(name) }
            } else if mark == UInt8(ascii: ":") {
                i += 1
                guard identifier(source, &i) == "root" else { return nil }
                out.isRoot = true
            } else if mark == UInt8(ascii: "[") {
                guard let test = attribute(source, &i) else { return nil }
                out.attributes.append(test)
            } else {
                break
            }
        }
        return i > start ? out : nil
    }

    private static func attribute(_ source: ArraySlice<UInt8>, _ i: inout Int) -> (name: String, known: SVGName?, value: String?)? {
        var close = i + 1
        while close < source.endIndex, source[close] != UInt8(ascii: "]") {
            if isQuote(source[close]) {
                let quote = source[close]
                close += 1
                while close < source.endIndex, source[close] != quote {
                    close += source[close] == UInt8(ascii: "\\") ? 2 : 1
                }
                close = min(close + 1, source.endIndex)
            } else {
                close += 1
            }
        }
        guard close < source.endIndex else { return nil }
        let text = string(source, i + 1..<close)
        i = close + 1
        guard let equals = text.firstIndex(of: "=") else { return isName(text) ? (text, SVGName.known[text], nil) : nil }
        let name = String(text[..<equals]).trimmed(newlines: true)
        var value = String(text[text.index(after: equals)...]).trimmed(newlines: true)
        if let quote = value.first, quote == "\"" || quote == "'" {
            guard value.count >= 2, value.last == quote else { return nil }
            value = String(value.dropFirst().dropLast())
        } else if !isName(value) {
            return nil
        }
        return isName(name) && !value.contains("\\") ? (name, SVGName.known[name], value) : nil
    }

    static func isPaint(_ value: String) -> Bool {
        let lower = value.lowercased()
        return ["none", "inherit"].contains(lower) || ["url(", "var(", "context-"].contains(where: lower.hasPrefix) || SVGBuilder.color(value, current: 0) != nil
    }

    private static func isName(_ text: String) -> Bool { !text.isEmpty && text.utf8.allSatisfy { isNameByte($0) || $0 == UInt8(ascii: ":") } }

    private static func identifier(_ source: ArraySlice<UInt8>, _ i: inout Int) -> String? {
        let start = i
        guard i < source.endIndex, !(UInt8(ascii: "0")...UInt8(ascii: "9")).contains(source[i]) else { return nil }
        while i < source.endIndex, isNameByte(source[i]) { i += 1 }
        return i > start ? String(decoding: source[start..<i], as: UTF8.self) : nil
    }

    private static func isNameByte(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "0")...UInt8(ascii: "9"),
             UInt8(ascii: "-"), UInt8(ascii: "_"), 0x80...: return true
        default: return false
        }
    }

    private static func isSpace(_ byte: UInt8) -> Bool { XMLReader.isSpace(byte) || byte == 0x0c }

    private static func string<Bytes: RandomAccessCollection>(_ bytes: Bytes, _ range: Range<Int>) -> String where Bytes.Element == UInt8, Bytes.Index == Int {
        String(decoding: bytes[range], as: UTF8.self).trimmed(newlines: true)
    }

    private static func pastString(_ css: [UInt8], _ i: Int, _ limit: Int) -> Int {
        var k = i + 1
        while k < limit, css[k] != css[i] { k += css[k] == UInt8(ascii: "\\") ? 2 : 1 }
        return min(k + 1, limit)
    }

    private static func isQuote(_ byte: UInt8) -> Bool { byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'") }

    private static func end(_ css: [UInt8], _ range: Range<Int>, where stops: (UInt8) -> Bool) -> Int {
        var i = range.lowerBound
        var brackets = 0
        while i < range.upperBound {
            let byte = css[i]
            if isQuote(byte) { i = pastString(css, i, range.upperBound); continue }
            if byte == UInt8(ascii: "(") || byte == UInt8(ascii: "[") { brackets += 1 }
            if byte == UInt8(ascii: ")") || byte == UInt8(ascii: "]") { brackets = max(0, brackets - 1) }
            if brackets == 0, stops(byte) { return i }
            i += 1
        }
        return range.upperBound
    }

    static func applyInlineStyle(_ style: String, buffer: inout [UInt8], into out: inout SVGAttributes, warn: (String) -> Void) {
        buffer.removeAll(keepingCapacity: true)
        buffer.append(contentsOf: style.utf8)
        let cleaned = withoutComments(buffer)
        let count = cleaned.count
        var important: Set<String> = []
        var start = 0
        while start < count {
            let stop = end(cleaned, start..<count) { $0 == UInt8(ascii: ";") }
            var colon = -1
            var k = start
            while k < stop {
                if cleaned[k] == UInt8(ascii: ":") { colon = k; break }
                k += 1
            }
            let nextStart = stop + 1
            guard colon >= 0 else { start = nextStart; continue }
            let key = string(cleaned, start..<colon).lowercased()
            guard !key.isEmpty else { start = nextStart; continue }
            let (value, isImportant) = stripImportant(string(cleaned, colon + 1..<stop))
            guard !paints.contains(key) || isPaint(value) else {
                warn("unknown paint \(value.prefix(32))")
                start = nextStart
                continue
            }
            for name in expandedNames(key) {
                if isImportant { important.insert(name) } else if important.contains(name) { continue }
                out[name] = value
            }
            start = nextStart
        }
    }

    static func inlineDeclarations(_ css: [UInt8]) -> [String] {
        var declarations: [String] = []
        var start = 0
        while start < css.count {
            let stop = end(css, start..<css.count) { $0 == UInt8(ascii: ";") }
            declarations.append(string(css, start..<stop))
            start = stop + 1
        }
        return declarations
    }

    private static func closingBrace(_ css: [UInt8], _ range: Range<Int>) -> Int {
        var i = range.lowerBound
        var depth = 0
        while i < range.upperBound {
            let byte = css[i]
            if isQuote(byte) { i = pastString(css, i, range.upperBound); continue }
            if byte == UInt8(ascii: "{") { depth += 1 }
            if byte == UInt8(ascii: "}") {
                if depth == 0 { return i }
                depth -= 1
            }
            i += 1
        }
        return range.upperBound
    }

    static func withoutComments(_ css: [UInt8]) -> [UInt8] {
        var needsWork = false
        let count = css.count
        var scan = 0
        while scan < count {
            let b = css[scan]
            if b == 0x2f, scan + 1 < count, css[scan + 1] == 0x2a { needsWork = true; break }
            if b == 0x3c, scan + 3 < count, css[scan + 1] == 0x21, css[scan + 2] == 0x2d, css[scan + 3] == 0x2d { needsWork = true; break }
            if b == 0x2d, scan + 2 < count, css[scan + 1] == 0x2d, css[scan + 2] == 0x3e { needsWork = true; break }
            scan += 1
        }
        guard needsWork else { return css }
        var out: [UInt8] = []
        out.reserveCapacity(count)
        var i = 0
        while i < css.count {
            if isQuote(css[i]) {
                let end = pastString(css, i, css.count)
                out += css[i..<end]
                i = end
            } else if css[i...].starts(with: "/*".utf8) {
                i += 2
                while i < css.count, !css[i...].starts(with: "*/".utf8) { i += 1 }
                i = min(i + 2, css.count)
                out.append(0x20)
            } else if css[i...].starts(with: "<!--".utf8) {
                i += 4
            } else if css[i...].starts(with: "-->".utf8) {
                i += 3
            } else {
                out.append(css[i])
                i += 1
            }
        }
        return out
    }
}
