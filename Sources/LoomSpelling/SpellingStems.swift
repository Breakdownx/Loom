protocol SpellingSearch {
    mutating func take(_ reading: SpellingReader.Reading) -> Bool
}

extension LoomSpellingDictionary {
    func each(_ word: [UInt16], _ range: Range<Int>, _ left: inout Int, _ search: inout some SpellingSearch) -> Bool {
        each(word, range, hash: SpellingHash(word, range), &left, &search)
    }

    func each(_ word: [UInt16], _ range: Range<Int>, hash: SpellingHash, _ left: inout Int, _ search: inout some SpellingSearch) -> Bool {
        guard spend(1 + range.count / 8, &left) else { return false }
        var steps = 0
        while let plain = words.next(hash, &steps, word, range, [], 0 ..< 0) {
            if search.take(SpellingReader.Reading(word: plain)) { return true }
        }
        if suffixed(word, range, hash, by: [], &left, &search) { return true }
        var node = 0, length = 0
        while true {
            for group in rules.prefixes.groups(at: node) where prefixed(word, range, length, group, &left, &search) { return true }
            guard length < range.count, let next = rules.prefixes.node(after: node, word[range.lowerBound + length]) else { return false }
            (node, length) = (next, length + 1)
        }
    }

    private func prefixed(_ word: [UInt16], _ range: Range<Int>, _ length: Int, _ group: Int, _ left: inout Int, _ search: inout some SpellingSearch) -> Bool {
        let strip = rules.prefixes.groups[group].strip, affixes = rules.prefixes.groups[group].affixes
        guard spend(1 + range.count / 8 + affixes.count, &left), length < range.count || rules.stripsFully && !strip.isEmpty else { return false }
        let rest = range.lowerBound + length ..< range.upperBound
        var fitting: [Int] = []
        for member in affixes where rules.prefixes.holds(rules.prefixes.members[member], atStartOf: word, rest) { fitting.append(rules.prefixes.members[member]) }
        guard !fitting.isEmpty else { return false }
        guard strip.isEmpty else {
            let inner = Self.joined(rules.prefixes.letters, strip, word, rest)
            return stripped(inner, inner.indices, by: fitting, &left, &search)
        }
        return stripped(word, rest, by: fitting, &left, &search)
    }

    private func stripped(_ word: [UInt16], _ range: Range<Int>, by prefixes: [Int], _ left: inout Int, _ search: inout some SpellingSearch) -> Bool {
        let hash = SpellingHash(word, range)
        var steps = 0
        while let plain = words.next(hash, &steps, word, range, [], 0 ..< 0) {
            let set = words.flags(plain)
            for prefix in prefixes where has(set, rules.prefixes.affixes[prefix].flag) && search.take(SpellingReader.Reading(word: plain, prefix: prefix)) { return true }
        }
        return suffixed(word, range, hash, by: prefixes, &left, &search)
    }

    private func suffixed(_ word: [UInt16], _ range: Range<Int>, _ hash: SpellingHash, by prefixes: [Int], _ left: inout Int, _ search: inout some SpellingSearch) -> Bool {
        var start = hash, node = 0, rest = range
        let cost = 2 + range.count / 8
        while true {
            for group in rules.suffixes.groups(at: node) {
                guard spend(cost, &left) else { continue }
                let strip = rules.suffixes.groups[group].strip, following = rules.suffixes.groups[group].following
                guard !rest.isEmpty || rules.stripsFully && !strip.isEmpty else { continue }
                let hash = start.followed(by: rules.suffixes.groups[group].tail)
                if ends(word, rest, group, hash, by: prefixes, &left, &search) { return true }
                guard !following.isEmpty, spend(following.count, &left) else { continue }
                var outer: [Int] = []
                for member in following where rules.suffixes.holds(rules.suffixes.members[member], atEndOf: word, rest) { outer.append(rules.suffixes.members[member]) }
                guard !outer.isEmpty else { continue }
                if strip.isEmpty {
                    if twice(word, rest, hash, by: outer, prefixes, &left, &search) { return true }
                } else {
                    let inner = Self.joined(word, rest, rules.suffixes.letters, strip)
                    if twice(inner, inner.indices, hash, by: outer, prefixes, &left, &search) { return true }
                }
            }
            guard !rest.isEmpty, let next = rules.suffixes.node(after: node, word[rest.upperBound - 1]) else { return false }
            start.remove(word[rest.upperBound - 1])
            (node, rest) = (next, rest.dropLast())
        }
    }

    private func ends(_ word: [UInt16], _ rest: Range<Int>, _ group: Int, _ hash: SpellingHash, by prefixes: [Int], _ left: inout Int, _ search: inout some SpellingSearch) -> Bool {
        var steps = 0
        while let stem = words.next(hash, &steps, word, rest, rules.suffixes.letters, rules.suffixes.groups[group].strip) {
            let members = rules.suffixes.groups[group].affixes, set = words.flags(stem)
            guard spend(members.count * max(1, prefixes.count), &left) else { continue }
            for member in members {
                let suffix = rules.suffixes.members[member], affix = rules.suffixes.affixes[suffix]
                let isListed = has(set, affix.flag)
                guard isListed || !prefixes.isEmpty, rules.suffixes.holds(suffix, atEndOf: word, rest) else { continue }
                if prefixes.isEmpty {
                    if search.take(SpellingReader.Reading(word: stem, suffix: suffix)) { return true }
                    continue
                }
                guard affix.crosses else { continue }
                for prefix in prefixes {
                    let front = rules.prefixes.affixes[prefix]
                    guard front.crosses, isListed || has(front.next, affix.flag), has(set, front.flag) || has(affix.next, front.flag) else { continue }
                    if search.take(SpellingReader.Reading(word: stem, prefix: prefix, suffix: suffix)) { return true }
                }
            }
        }
        return false
    }

    private func twice(_ word: [UInt16], _ range: Range<Int>, _ hash: SpellingHash, by outer: [Int], _ prefixes: [Int], _ left: inout Int, _ search: inout some SpellingSearch) -> Bool {
        var start = hash, node = 0, rest = range
        while true {
            for group in rules.suffixes.groups(at: node) {
                let leading = rules.suffixes.groups[group].leading, strip = rules.suffixes.groups[group].strip
                guard !leading.isEmpty, spend(1 + leading.count * outer.count, &left), !rest.isEmpty || rules.stripsFully && !strip.isEmpty else { continue }
                if both(word, rest, group, start.followed(by: rules.suffixes.groups[group].tail), by: outer, prefixes, &left, &search) { return true }
            }
            guard !rest.isEmpty, let next = rules.suffixes.node(after: node, word[rest.upperBound - 1]) else { return false }
            start.remove(word[rest.upperBound - 1])
            (node, rest) = (next, rest.dropLast())
        }
    }

    private func both(_ word: [UInt16], _ rest: Range<Int>, _ group: Int, _ hash: SpellingHash, by outer: [Int], _ prefixes: [Int], _ left: inout Int, _ search: inout some SpellingSearch) -> Bool {
        var steps = 0, pairs: [(Int, Int)] = []
        while let stem = words.next(hash, &steps, word, rest, rules.suffixes.letters, rules.suffixes.groups[group].strip) {
            if pairs.isEmpty {
                for member in rules.suffixes.groups[group].leading {
                    let inner = rules.suffixes.members[member], next = rules.suffixes.affixes[inner].next
                    for suffix in outer where has(next, rules.suffixes.affixes[suffix].flag) { pairs.append((inner, suffix)) }
                }
                if pairs.isEmpty { return false }
            }
            guard spend(pairs.count * max(1, prefixes.count), &left) else { continue }
            let set = words.flags(stem)
            for (inner, suffix) in pairs {
                let affix = rules.suffixes.affixes[inner], end = rules.suffixes.affixes[suffix]
                let isListed = has(set, affix.flag)
                guard isListed || !prefixes.isEmpty, rules.suffixes.holds(inner, atEndOf: word, rest) else { continue }
                if prefixes.isEmpty {
                    if search.take(SpellingReader.Reading(word: stem, suffix: suffix, inner: inner)) { return true }
                    continue
                }
                guard affix.crosses, end.crosses else { continue }
                for prefix in prefixes {
                    let front = rules.prefixes.affixes[prefix]
                    guard front.crosses, isListed || has(front.next, affix.flag),
                          has(set, front.flag) || has(affix.next, front.flag) || has(end.next, front.flag) else { continue }
                    if search.take(SpellingReader.Reading(word: stem, prefix: prefix, suffix: suffix, inner: inner)) { return true }
                }
            }
        }
        return false
    }

    func has(_ set: UInt32, _ flag: UInt16) -> Bool { flags.contains(set, flag) }

    func marks(_ reading: SpellingReader.Reading, _ flag: UInt16) -> Bool {
        guard flag != 0 else { return false }
        return has(words.flags(reading.word), flag) || marksAffix(reading, flag)
    }

    func marksAffix(_ reading: SpellingReader.Reading, _ flag: UInt16) -> Bool {
        guard flag != 0 else { return false }
        return reading.prefix >= 0 && has(rules.prefixes.affixes[reading.prefix].next, flag)
            || reading.suffix >= 0 && has(rules.suffixes.affixes[reading.suffix].next, flag)
            || reading.inner >= 0 && has(rules.suffixes.affixes[reading.inner].next, flag)
    }

    func fits(_ reading: SpellingReader.Reading, _ place: SpellingReader.Place) -> Bool {
        let set = words.flags(reading.word)
        let hasPrefix = reading.prefix >= 0, hasSuffix = reading.suffix >= 0
        if hasPrefix || hasSuffix {
            let prefix = hasPrefix ? rules.prefixes.affixes[reading.prefix].next : 0
            let suffix = hasSuffix ? rules.suffixes.affixes[reading.suffix].next : 0
            let inner = reading.inner >= 0 ? rules.suffixes.affixes[reading.inner].next : 0
            if rules.circumfix != 0, has(prefix, rules.circumfix) != (has(suffix, rules.circumfix) || has(inner, rules.circumfix)) { return false }
            if rules.needsAffix != 0, !hasPrefix || has(prefix, rules.needsAffix), !hasSuffix || has(suffix, rules.needsAffix) { return false }
            if place == .alone {
                if marksAffix(reading, rules.onlyInCompound) { return false }
            } else {
                if marksAffix(reading, rules.compoundForbid) { return false }
                if place == .last, hasSuffix, has(suffix, rules.onlyInCompound) { return false }
                if hasSuffix, place != .last, !has(suffix, rules.compoundPermit) { return false }
                if hasPrefix, place != .first, !has(prefix, rules.compoundPermit) { return false }
                if reading.inner >= 0, place != .last, !rules.moreSuffixes { return false }
            }
        } else if has(set, rules.needsAffix) {
            return false
        }
        return place != .alone || !has(set, rules.onlyInCompound)
    }

    private static func joined(_ first: [UInt16], _ head: Range<Int>, _ second: [UInt16], _ tail: Range<Int>) -> [UInt16] {
        var result: [UInt16] = []
        result.reserveCapacity(head.count + tail.count)
        for at in head { result.append(first[at]) }
        for at in tail { result.append(second[at]) }
        return result
    }

    private func spend(_ steps: Int, _ left: inout Int) -> Bool {
        left = max(0, left - steps)
        return left > 0
    }
}
