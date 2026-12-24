public final class LoomSpellingDictionary: Sendable {
    static let longestWord = 128
    static let largestAffixFile = 16 << 20
    static let largestWordFile = 32 << 20

    let rules: SpellingRules
    let words: SpellingWords
    let flags: SpellingFlagTable

    public var wordCount: Int { words.count }

    public init?(affixes: [UInt8], words source: [UInt8]) {
        guard affixes.count <= Self.largestAffixFile, source.count <= Self.largestWordFile, var rules = SpellingRules(affixes) else { return nil }
        var words = SpellingWordList(source.count), word: [UInt16] = [], at = source.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0
        while at < source.count, SpellingRules.isEnd(source[at]) { at += 1 }
        let first = source[at...].prefix { !SpellingRules.isEnd($0) }
        if first.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 || $0 == 0x20 || $0 == 0x09 }) || SpellingFlagSets.number(first) != nil && first.contains(0x23) { at = first.endIndex }
        while at < source.count { at = Self.add(source, at, &rules, &words, &word) + 1 }
        flags = SpellingFlagTable(rules.sets)
        rules.sets = SpellingFlagSets()
        (self.rules, self.words) = (rules, SpellingWords(words, letters: rules.letters, flags: flags))
    }

    private static func add(_ source: [UInt8], _ start: Int, _ rules: inout SpellingRules, _ words: inout SpellingWordList, _ word: inout [UInt16]) -> Int {
        var at = start, slash: Int?, isEscaped = false
        while at < source.count {
            let byte = source[at]
            if byte > 0x2F, byte != 0x5C {
                at += 1
                continue
            }
            if SpellingRules.isEnd(byte) || byte == 0x09 || byte == 0x20 && slash != nil { break }
            if byte == 0x20 {
                let next: Int = source[at...].firstIndex { $0 != 0x20 } ?? source.count
                if isField(source, next) { break }
                at = next
                continue
            }
            if byte == 0x5C, slash == nil { isEscaped = true }
            if byte == 0x2F, slash == nil, at > start, source[at - 1] != 0x5C { slash = at }
            at += 1
        }
        let end = at
        while at < source.count, !SpellingRules.isEnd(source[at]) { at += 1 }
        var last = slash ?? end
        while last > start, source[last - 1] == 0x20 { last -= 1 }
        if isEscaped {
            let text = unescaped(source[start ..< last])
            rules.read(text, text.indices, into: &word)
        } else {
            rules.read(source, start ..< last, into: &word)
        }
        guard !word.isEmpty, word.count <= longestWord else { return at }
        let set = rules.sets.set(source, (slash.map { $0 + 1 } ?? end) ..< end)
        words.append(word, set)
        if end < at {
            for sound in source[end ..< at].split(whereSeparator: { $0 == 0x20 || $0 == 0x09 }) where sound.starts(with: [0x70, 0x68, 0x3A]) {
                learn(rules.encoding.letters(sound.dropFirst(3)), of: word, &rules)
            }
        }
        let shape = rules.letters.shape(word)
        guard shape == .mixed || shape == .mixedTitle || shape == .upper && set != SpellingFlagSets.none, !rules.sets.flags(set).contains(rules.forbidden) else { return at }
        words.append(rules.letters.title(rules.letters.lower(word)), rules.sets.adding(SpellingFlagSets.hidden, to: set))
        return at
    }

    private static func learn(_ sound: [UInt16], of word: [UInt16], _ rules: inout SpellingRules) {
        guard !sound.isEmpty, rules.replacements.count < SpellingRules.largestTable else { return }
        let arrow = sound.indices.dropLast().first { sound[$0] == 0x2D && sound[$0 + 1] == 0x3E }
        if let arrow, arrow > 0 {
            rules.addReplacement(Array(sound[..<arrow]), Array(sound[(arrow + 2)...]))
        } else if sound.last == 0x2A, sound.count > 2, word.count > 1 {
            rules.addReplacement(Array(sound.dropLast(2)), Array(word.dropLast()))
        } else {
            rules.addReplacement(sound, word)
        }
    }

    private static func isField(_ source: [UInt8], _ start: Int) -> Bool {
        guard start + 3 < source.count, !SpellingRules.isEnd(source[start + 3]) else { return false }
        return source[start + 2] == 0x3A && source[start ..< start + 2].allSatisfy { $0 >= 0x61 && $0 <= 0x7A }
    }

    private static func unescaped(_ text: ArraySlice<UInt8>) -> [UInt8] {
        var result: [UInt8] = []
        for byte in text {
            if byte == 0x2F, result.last == 0x5C { result.removeLast() }
            result.append(byte)
        }
        return result
    }
}
