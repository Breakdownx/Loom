struct SpellingConditions: Sendable {
    private struct Unit: Sendable {
        let letters: Range<Int>
        let mask: UInt64
        let excluded: Bool
    }

    private var units: [Unit] = []
    private var letters: [UInt16] = []

    mutating func append(_ pattern: [UInt16]) -> Range<Int> {
        let first = units.count
        guard pattern != [0x2E] else { return first ..< first }
        var at = 0
        while at < pattern.count {
            let letter = pattern[at], start = letters.count
            var excluded = false
            at += 1
            switch letter {
            case 0x2E: excluded = true
            case 0x5B:
                let end = pattern[at...].firstIndex(of: 0x5D) ?? pattern.count
                excluded = at < end && pattern[at] == 0x5E
                letters += pattern[(excluded ? at + 1 : at) ..< end]
                at = min(end + 1, pattern.count)
            default: letters.append(letter)
            }
            units.append(Unit(letters: start ..< letters.count, mask: letters[start...].reduce(0) { $0 | 1 << UInt64($1 & 63) }, excluded: excluded))
        }
        return first ..< units.count
    }

    func holds(_ unit: Int, _ letter: UInt16) -> Bool {
        let unit = units[unit]
        guard unit.mask & 1 << UInt64(letter & 63) != 0 else { return unit.excluded }
        for at in unit.letters where letters[at] == letter { return !unit.excluded }
        return unit.excluded
    }
}

struct SpellingAffix: Sendable {
    let flag: UInt16
    let crosses: Bool
    let next: UInt32
    let strip: Range<Int>
    let add: Range<Int>
    let condition: Range<Int>
}

struct SpellingAffixList {
    fileprivate var affixes: [SpellingAffix] = []
    fileprivate var letters: [UInt16] = []
    fileprivate var conditions = SpellingConditions()
    private var known: [SpellingKey<UInt8>: Range<Int>] = [:]

    var count: Int { affixes.count }

    var sets: Set<UInt32> { affixes.reduce(into: []) { if $1.next != SpellingFlagSets.none { $0.insert($1.next) } } }

    mutating func append(flag: UInt16, crosses: Bool, strip: [UInt16], add: [UInt16], next: UInt32, condition: ArraySlice<UInt8>, _ encoding: SpellingEncoding) {
        let start = letters.count, middle = start + strip.count
        letters += strip
        letters += add
        affixes.append(SpellingAffix(flag: flag, crosses: crosses, next: next, strip: start ..< middle, add: middle ..< letters.count, condition: units(condition, encoding)))
    }

    private mutating func units(_ pattern: ArraySlice<UInt8>, _ encoding: SpellingEncoding) -> Range<Int> {
        if let found = known[SpellingKey(pattern)] { return found }
        let units = conditions.append(encoding.letters(pattern))
        known[SpellingKey(pattern)] = units
        return units
    }
}

final class SpellingAffixTree: Sendable {
    struct Group: Sendable {
        let strip: Range<Int>
        let tail: SpellingTail
        let affixes: Range<Int>
        let following: Range<Int>
        let leading: Range<Int>
    }

    static let longest = 64

    let affixes: [SpellingAffix]
    let letters: [UInt16]
    let members: [Int]
    let groups: [Group]
    let byFlag: [UInt16: [Int]]
    private let nodes: [Range<Int>]
    private let links: SpellingLinks
    private let conditions: SpellingConditions

    init(_ list: SpellingAffixList = SpellingAffixList(), atEnd: Bool = false, continued: [Bool] = []) {
        let affixes = list.affixes, letters = list.letters
        var links = SpellingLinks(), byFlag: [UInt16: [Int]] = [:], owners: [Int] = [], lists: [[Int]] = []
        var places: [UInt64: Int] = [:], strips: [ArraySlice<UInt16>: Int] = [:], size = 1, first = 0
        for (index, affix) in affixes.enumerated() {
            var node = 0
            for offset in 0 ..< affix.add.count {
                let letter = letters[atEnd ? affix.add.upperBound - 1 - offset : affix.add.lowerBound + offset]
                if let next = links.node(after: node, letter) {
                    node = next
                } else {
                    links.insert(size, after: node, letter)
                    (node, size) = (size, size + 1)
                }
            }
            var strip = 0
            if !affix.strip.isEmpty {
                strip = strips[letters[affix.strip]] ?? strips.count + 1
                if strip > strips.count { strips[letters[affix.strip]] = strip }
            }
            let key = UInt64(node) << 32 | UInt64(strip)
            if let place = places[key] {
                lists[place].append(index)
            } else {
                places[key] = lists.count
                owners.append(node)
                lists.append([index])
            }
            if index + 1 == affixes.count || affixes[index + 1].flag != affix.flag {
                byFlag[affix.flag, default: []] += first ... index
                first = index + 1
            }
        }
        var starts = Array(repeating: 0, count: size + 1), order = lists, members: [Int] = []
        for node in owners { starts[node + 1] += 1 }
        for node in 0 ..< size { starts[node + 1] += starts[node] }
        nodes = (0 ..< size).map { starts[$0] ..< starts[$0 + 1] }
        for (list, node) in zip(lists, owners) {
            order[starts[node]] = list
            starts[node] += 1
        }
        func take(_ list: [Int], where isTaken: (SpellingAffix) -> Bool) -> Range<Int> {
            let start = members.count
            for index in list where isTaken(affixes[index]) { members.append(index) }
            return start ..< members.count
        }
        groups = order.map { list in
            let strip = affixes[list[0]].strip
            return Group(strip: strip, tail: SpellingTail(letters, strip), affixes: take(list) { _ in true },
                         following: take(list) { continued[Int($0.flag)] }, leading: take(list) { $0.next != SpellingFlagSets.none })
        }
        (self.affixes, self.letters, self.members, self.byFlag, self.links, conditions) = (affixes, letters, members, byFlag, links, list.conditions)
    }

    func groups(at node: Int) -> Range<Int> { nodes[node] }

    func node(after node: Int, _ letter: UInt16) -> Int? { links.node(after: node, letter) }

    func holds(_ affix: Int, atEndOf word: [UInt16], _ rest: Range<Int>) -> Bool {
        let units = affixes[affix].condition, strip = affixes[affix].strip
        guard units.count <= rest.count + strip.count else { return false }
        for offset in 0 ..< units.count {
            let letter = offset < strip.count ? letters[strip.upperBound - 1 - offset] : word[rest.upperBound - 1 - (offset - strip.count)]
            guard conditions.holds(units.upperBound - 1 - offset, letter) else { return false }
        }
        return true
    }

    func holds(_ affix: Int, atStartOf word: [UInt16], _ rest: Range<Int>) -> Bool {
        let units = affixes[affix].condition, strip = affixes[affix].strip
        guard units.count <= strip.count + rest.count else { return false }
        for offset in 0 ..< units.count {
            let letter = offset < strip.count ? letters[strip.lowerBound + offset] : word[rest.lowerBound + offset - strip.count]
            guard conditions.holds(units.lowerBound + offset, letter) else { return false }
        }
        return true
    }

    func added(_ affix: Int, atEndOf word: [UInt16]) -> [UInt16]? {
        var result: [UInt16] = []
        return appendAdded(affix, atEndOf: word, into: &result) ? result : nil
    }

    func added(_ affix: Int, atStartOf word: [UInt16]) -> [UInt16]? {
        var result: [UInt16] = []
        return appendAdded(affix, atStartOf: word, into: &result) ? result : nil
    }

    func appendAdded(_ affix: Int, atEndOf word: [UInt16], into result: inout [UInt16]) -> Bool {
        let stripRange = affixes[affix].strip, stripCount = stripRange.count, restCount = word.count - stripCount
        guard restCount >= 0 else { return false }
        for offset in 0 ..< stripCount where word[restCount + offset] != letters[stripRange.lowerBound + offset] { return false }
        guard holds(affix, atEndOf: word, 0 ..< restCount) else { return false }
        let addRange = affixes[affix].add
        result.removeAll(keepingCapacity: true)
        result.reserveCapacity(restCount + addRange.count)
        for at in 0 ..< restCount { result.append(word[at]) }
        for at in addRange { result.append(letters[at]) }
        return true
    }

    func appendAdded(_ affix: Int, atStartOf word: [UInt16], into result: inout [UInt16]) -> Bool {
        let stripRange = affixes[affix].strip, stripCount = stripRange.count
        guard stripCount <= word.count else { return false }
        for offset in 0 ..< stripCount where word[offset] != letters[stripRange.lowerBound + offset] { return false }
        guard holds(affix, atStartOf: word, stripCount ..< word.count) else { return false }
        let addRange = affixes[affix].add
        result.removeAll(keepingCapacity: true)
        result.reserveCapacity(addRange.count + word.count - stripCount)
        for at in addRange { result.append(letters[at]) }
        for at in stripCount ..< word.count { result.append(word[at]) }
        return true
    }
}

struct SpellingLinks: Sendable {
    private var keys: [UInt64] = Array(repeating: 0, count: 64)
    private var nodes: [Int] = Array(repeating: 0, count: 64)
    private var count = 0
    private var rootMask: UInt64 = 0
    private let factor = UInt64.random(in: 0 ... .max) | 1

    private static func key(_ node: Int, _ letter: UInt16) -> UInt64 { UInt64(node) << 16 | UInt64(letter) }

    private func slot(_ key: UInt64) -> Int { Int(truncatingIfNeeded: (key &* factor) >> 32) & (keys.count - 1) }

    func node(after node: Int, _ letter: UInt16) -> Int? {
        if node == 0, rootMask & (1 &<< UInt64(letter & 63)) == 0 { return nil }
        let key = Self.key(node, letter)
        var at = slot(key)
        while nodes[at] != 0 {
            if keys[at] == key { return nodes[at] }
            at = (at + 1) & (keys.count - 1)
        }
        return nil
    }

    mutating func insert(_ next: Int, after node: Int, _ letter: UInt16) {
        if node == 0 { rootMask |= 1 &<< UInt64(letter & 63) }
        if count * 2 >= keys.count { grow() }
        put(next, Self.key(node, letter))
        count += 1
    }

    private mutating func put(_ node: Int, _ key: UInt64) {
        var at = slot(key)
        while nodes[at] != 0 { at = (at + 1) & (keys.count - 1) }
        (keys[at], nodes[at]) = (key, node)
    }

    private mutating func grow() {
        let old = (keys, nodes)
        keys = Array(repeating: 0, count: old.0.count * 2)
        nodes = Array(repeating: 0, count: old.0.count * 2)
        for at in old.1.indices where old.1[at] != 0 { put(old.1[at], old.0[at]) }
    }
}
