extension LoomSpellingDictionary {
    public func suggestions(for word: String, limit: Int = 8) -> [String] {
        SpellingSuggester(self).suggestions(Array(word.utf16), limit: limit).map { String(decoding: $0, as: UTF16.self) }
    }
}

final class SpellingSuggester {
    static let effort = 1_500_000
    private static let reserve = 200_000
    private static let longest = 64
    private static let joinedWords = 3
    private static let alphabet = 80
    private static let mostPieces = 4
    private static let mostRelations = 8

    private struct WordPool {
        private var units: [UInt16] = []
        private var ends: [UInt32] = [0]
        private var table: [UInt32] = Array(repeating: 0, count: 256)
        private var marks: [UInt8] = Array(repeating: 0, count: 256)
        private var hashes: [UInt64] = []

        mutating func clear() {
            units.removeAll(keepingCapacity: true)
            ends.removeAll(keepingCapacity: true)
            ends.append(0)
            hashes.removeAll(keepingCapacity: true)
            for i in marks.indices { marks[i] = 0 }
        }

        mutating func insert(_ word: [UInt16], hash: SpellingHash) -> Bool {
            let mark = hash.mark, mask = marks.count - 1
            var slot = hash.slot & mask
            while marks[slot] != 0 {
                if marks[slot] == mark {
                    let id = Int(table[slot]), start = Int(ends[id]), end = Int(ends[id + 1])
                    if end - start == word.count {
                        var equal = true
                        for i in 0 ..< word.count where units[start &+ i] != word[i] { equal = false; break }
                        if equal { return false }
                    }
                }
                slot = (slot + 1) & mask
            }
            if hashes.count * 2 >= marks.count {
                grow()
                return insert(word, hash: hash)
            }
            let id = UInt32(hashes.count)
            hashes.append(hash.value)
            units.append(contentsOf: word)
            ends.append(UInt32(units.count))
            table[slot] = id
            marks[slot] = mark
            return true
        }

        private mutating func grow() {
            let newSize = marks.count * 2, mask = newSize - 1
            var newTable = Array(repeating: UInt32(0), count: newSize)
            var newMarks = Array(repeating: UInt8(0), count: newSize)
            for id in 0 ..< hashes.count {
                let hash = SpellingHash(value: hashes[id]), mark = hash.mark
                var slot = hash.slot & mask
                while newMarks[slot] != 0 { slot = (slot + 1) & mask }
                newTable[slot] = UInt32(id)
                newMarks[slot] = mark
            }
            (table, marks) = (newTable, newMarks)
        }
    }

    private let reader: SpellingReader
    private let rules: SpellingRules
    private let words: SpellingWords
    private var found: [[UInt16]] = []
    private var seen: Set<[UInt16]> = []
    private var tried = WordPool()
    private var joined = 0
    private let reserve: Int
    private(set) var left: Int

    convenience init(_ dictionary: LoomSpellingDictionary) { self.init(SpellingReader(dictionary), left: Self.effort, reserve: Self.reserve) }

    private init(_ reader: SpellingReader, left: Int, reserve: Int) { (self.reader, rules, words, self.left, self.reserve) = (reader, reader.dictionary.rules, reader.dictionary.words, left, reserve) }

    func suggestions(_ source: [UInt16], limit: Int, isPart: Bool = false) -> [[UInt16]] {
        let word = Array(rules.input.apply(source).reversed().drop { $0 == 0x2E }.reversed())
        guard limit > 0, !word.isEmpty, word.count <= Self.longest else { return [] }
        let parts = isPart ? [word] : word.split(separator: 0x2D, omittingEmptySubsequences: false).map(Array.init)
        if parts.count > 1, parts.filter({ part in !part.isEmpty && !works { reader.accepts(part) } }).count > 1 { return pieces(parts, limit) }
        let shape = rules.letters.shape(word), low = rules.letters.lower(word)
        let forms = shape == .lower ? [word] : shape == .upper || shape == .title ? [low, word] : [word, low]
        var result: [[UInt16]] = []
        func add(_ candidates: [[UInt16]]) {
            for candidate in candidates where result.count < limit {
                let shown = rules.output.apply(cased(candidate, shape))
                if shown != source, shown != word, !result.contains(shown), candidate.contains(0x20) || works({ reader.accepts(candidate) }) { result.append(shown) }
            }
        }
        for form in forms { edit(form, joins: false) }
        add(found)
        if result.isEmpty, rules.joins {
            tried.clear()
            for form in forms where joined < Self.joinedWords { edit(form, joins: true) }
            add(found)
        }
        if result.count < limit, rules.similar > 0, word.count > 2, word.count <= SpellingSimilarity.longest, result.isEmpty || word.count > 4 && result.count < 3 {
            left = max(left, reserve)
            add(SpellingSimilarity(reader.dictionary, low).nearest(rules.similar, unlike: seen).filter { suits($0, hash: SpellingHash($0, $0.indices), joins: false) })
        }
        return result.isEmpty ? pieces(parts, limit) : result
    }

    private func pieces(_ parts: [[UInt16]], _ limit: Int) -> [[UInt16]] {
        guard parts.count > 1, parts.count <= Self.mostPieces, !parts.contains([]) else { return [] }
        var result: [[UInt16]] = [[]]
        for (index, part) in parts.enumerated() {
            var choices = [part]
            if !works({ reader.accepts(part) }) {
                let own = SpellingSuggester(reader, left: left / (parts.count - index), reserve: reserve / parts.count)
                choices = own.suggestions(part, limit: 3, isPart: true)
                left -= left / (parts.count - index) - own.left
            }
            result = Array(result.flatMap { head in choices.map { head + (index > 0 ? [0x2D] : []) + $0 } }.prefix(limit))
        }
        return result
    }

    private func cased(_ word: [UInt16], _ shape: SpellingLetters.Shape) -> [UInt16] {
        switch shape {
        case .title, .mixedTitle: return rules.letters.title(word)
        case .upper: return rules.letters.upper(rules.checksSharps ? word.flatMap { $0 == 0xDF ? [0x73, 0x73] : [$0] } : word)
        case .lower, .mixed: return word
        }
    }

    private func works(_ question: () -> Bool) -> Bool {
        guard left > 0 else { return false }
        reader.rest()
        let answer = question()
        left -= 4 + SpellingReader.effort - reader.left
        return answer
    }

    private func suits(_ word: [UInt16], hash: SpellingHash, joins: Bool) -> Bool {
        works {
            let verdict = reader.look(word, hash: hash)
            if let reading = verdict.reading {
                let set = reader.stem(reading)
                return !reader.has(set, rules.noSuggest) && !(rules.substandard != 0 && reader.has(set, rules.substandard))
            }
            return joins && verdict.answer == .unknown && reader.joins(word, capital: false)
        }
    }

    private func offer(_ word: [UInt16], joins: Bool) {
        offer(word, hash: SpellingHash(word, word.indices), joins: joins)
    }

    private func offer(_ word: [UInt16], hash: SpellingHash, joins: Bool) {
        guard left > 0, !word.isEmpty, !joins || joined < Self.joinedWords, tried.insert(word, hash: hash), suits(word, hash: hash, joins: joins) else { return }
        let owned = Array(word)
        guard seen.insert(owned).inserted else { return }
        if joins { joined += 1 }
        found.append(owned)
    }

    private func offer(pair: [UInt16]) {
        guard left > 0, tried.insert(pair, hash: SpellingHash(pair, pair.indices)) else { return }
        guard words.contains(pair) || pair.split(separator: 0x20).allSatisfy({ let p = Array($0); return suits(p, hash: SpellingHash(p, p.indices), joins: false) }), seen.insert(pair).inserted else { return }
        found.append(pair)
    }

    private func charge(_ steps: Int) -> Bool {
        left -= steps
        return left > 0
    }

    private func edit(_ word: [UInt16], joins: Bool) {
        let count = word.count
        var letters = Array(rules.tried.prefix(Self.alphabet))
        if letters.isEmpty { letters = Array(Set(word)).sorted() }
        for form in [rules.letters.title(word), rules.letters.upper(word)] where form != word { offer(form, joins: joins) }
        for (entry, start) in rules.replacements.matches(in: word, spend: charge) {
            let made = SpellingReplacements.apply(entry, to: word, at: start)
            if made.contains(0x20) { offer(pair: made) } else { offer(made, joins: joins) }
        }
        if rules.splits, !joins, count > 2 {
            var pair = [UInt16](repeating: 0, count: count + 1)
            for at in 1 ..< count {
                for i in 0 ..< at { pair[i] = word[i] }
                pair[at] = 0x20
                for i in at ..< count { pair[i + 1] = word[i] }
                if words.contains(pair) { offer(pair: pair) }
            }
        }
        var turns = 2_000
        relate(word, from: 0, depth: 0, joins: joins, &turns)
        var probe = word
        for at in 0 ..< max(0, count - 1) where word[at] != word[at + 1] {
            probe.swapAt(at, at + 1)
            offer(probe, joins: joins)
            if count >= 4, count <= 5, at + 3 < count {
                probe.swapAt(at + 2, at + 3)
                offer(probe, joins: joins)
                probe.swapAt(at + 2, at + 3)
            }
            probe.swapAt(at, at + 1)
        }
        for at in 0 ..< count {
            for other in at + 2 ..< max(at + 2, min(count, at + 5)) where word[at] != word[other] {
                probe.swapAt(at, other)
                offer(probe, joins: joins)
                probe.swapAt(at, other)
            }
        }
        for at in 0 ..< count {
            let saved = probe[at]
            for key in rules.keys.indices where rules.keys[key] == saved {
                for near in [key - 1, key + 1] where rules.keys.indices.contains(near) && rules.keys[near] != 0x7C {
                    probe[at] = rules.keys[near]
                    offer(probe, joins: joins)
                }
            }
            probe[at] = saved
        }
        if count > 1 {
            var short = Array(word.dropFirst())
            for at in 0 ..< count {
                if at > 0 { short[at - 1] = word[at - 1] }
                offer(short, joins: joins)
            }
        }
        var pow = [UInt64](repeating: 1, count: count + 1)
        for i in 0 ..< count { pow[i + 1] = pow[i] &* SpellingHash.factor }
        var prefix = [UInt64](repeating: 0, count: count + 1)
        for i in 0 ..< count { prefix[i + 1] = (prefix[i] &+ UInt64(word[i]) &+ 1) &* SpellingHash.factor }
        let baseHash = prefix[count]
        var suffix = [UInt64](repeating: 0, count: count + 1)
        for i in (0 ..< count).reversed() {
            suffix[i] = (UInt64(word[i]) &+ 1) &* pow[count - i] &+ suffix[i + 1]
        }
        var inserted = [UInt16](repeating: 0, count: count + 1)
        for letter in letters {
            guard left > 0 else { break }
            for i in 0 ..< count { inserted[i] = word[i] }
            inserted[count] = letter
            let letterTerm = UInt64(letter) &+ 1
            for at in (0 ... count).reversed() where left > 0 {
                if at < count {
                    inserted[at + 1] = word[at]
                    inserted[at] = letter
                }
                let h = ((prefix[at] &+ letterTerm) &* SpellingHash.factor) &* pow[count - at] &+ suffix[at]
                offer(inserted, hash: SpellingHash(value: h), joins: joins)
            }
        }
        for at in 0 ..< count {
            for target in 0 ..< count where abs(target - at) > 1 && left > 0 {
                let moved = word[at]
                if target < at {
                    for i in 0 ..< target { probe[i] = word[i] }
                    probe[target] = moved
                    for i in target ..< at { probe[i + 1] = word[i] }
                    for i in (at + 1) ..< count { probe[i] = word[i] }
                } else {
                    for i in 0 ..< at { probe[i] = word[i] }
                    for i in (at + 1) ... target { probe[i - 1] = word[i] }
                    probe[target] = moved
                    for i in (target + 1) ..< count { probe[i] = word[i] }
                }
                offer(probe, joins: joins)
            }
        }
        probe = word
        for letter in letters {
            guard left > 0 else { break }
            let letterVal = UInt64(letter)
            for at in (0 ..< count).reversed() where word[at] != letter && left > 0 {
                let old = word[at]
                probe[at] = letter
                let h = baseHash &+ (letterVal &- UInt64(old)) &* pow[count - at]
                offer(probe, hash: SpellingHash(value: h), joins: joins)
                probe[at] = old
            }
        }
        for at in 0 ..< max(0, count - 4) where word[at] == word[at + 2] && word[at + 1] == word[at + 3] {
            offer(Array(word[..<at]) + Array(word[(at + 2)...]), joins: joins)
        }
        guard rules.splits, !joins, count > 2, found.isEmpty else { return }
        for at in 1 ..< count {
            let head = Array(word[..<at]), tail = Array(word[at...])
            guard min(head.count, tail.count) > 1 || count < 5,
                  suits(head, hash: SpellingHash(head, head.indices), joins: false),
                  suits(tail, hash: SpellingHash(tail, tail.indices), joins: false) else { continue }
            offer(pair: head + [0x20] + tail)
        }
    }

    private func relate(_ word: [UInt16], from start: Int, depth: Int, joins: Bool, _ turns: inout Int) {
        turns -= 1
        guard depth < Self.mostRelations else { return }
        for at in start ..< max(start, word.count) {
            for (length, other) in rules.related.others(in: word, at: at) {
                guard turns > 0, left > 0 else { return }
                let made = Array(word[..<at]) + other + Array(word[(at + length)...])
                offer(made, joins: joins)
                relate(made, from: at + other.count, depth: depth + 1, joins: joins, &turns)
            }
        }
    }
}
