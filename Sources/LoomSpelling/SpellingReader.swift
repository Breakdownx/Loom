final class SpellingReader {
    enum Place { case alone, first, middle, last }
    enum Answer { case unknown, forbidden, known }

    struct Reading {
        let word: Int
        var prefix = -1
        var suffix = -1
        var inner = -1
    }

    static let effort = 200_000

    let dictionary: LoomSpellingDictionary
    private(set) var left = effort
    var checked: [Range<Int>: Bool] = [:]

    init(_ dictionary: LoomSpellingDictionary) { self.dictionary = dictionary }

    var isTired: Bool { left <= 0 }

    @discardableResult
    func spend(_ steps: Int = 1) -> Bool {
        left = max(0, left - steps)
        return left > 0
    }

    func rest() { left = Self.effort }

    func has(_ set: UInt32, _ flag: UInt16) -> Bool { dictionary.has(set, flag) }

    func stem(_ reading: Reading) -> UInt32 { dictionary.words.flags(reading.word) }

    func each(_ word: [UInt16], _ range: Range<Int>, _ search: inout some SpellingSearch) {
        var left = left
        _ = dictionary.each(word, range, &left, &search)
        self.left = left
    }

    func look(_ word: [UInt16], capitals: Bool = false) -> (answer: Answer, reading: Reading?) {
        look(word, hash: SpellingHash(word, word.indices), capitals: capitals)
    }

    func look(_ word: [UInt16], hash: SpellingHash, capitals: Bool = false) -> (answer: Answer, reading: Reading?) {
        var search = Look(dictionary: dictionary, capitals: capitals)
        var left = left
        _ = dictionary.each(word, word.indices, hash: hash, &left, &search)
        self.left = left
        return search.reading.map { (.known, $0) } ?? (search.isForbidden ? .forbidden : .unknown, nil)
    }

    private struct Look: SpellingSearch {
        let dictionary: LoomSpellingDictionary
        let capitals: Bool
        var reading: Reading?
        var isForbidden = false

        mutating func take(_ reading: Reading) -> Bool {
            let set = dictionary.words.flags(reading.word)
            if dictionary.has(set, dictionary.rules.forbidden) {
                let isPlain = reading.prefix < 0 && reading.suffix < 0
                if isPlain || dictionary.fits(reading, .alone) { isForbidden = true }
                return isPlain
            }
            guard capitals || !dictionary.has(set, SpellingFlagSets.hidden), dictionary.fits(reading, .alone) else { return false }
            if dictionary.rules.forbidsWarned, dictionary.has(set, dictionary.rules.warned) { return false }
            self.reading = reading
            return true
        }
    }

    func keepsCase(_ reading: Reading?) -> Bool { reading.map { dictionary.marks($0, dictionary.rules.keepsCase) } ?? false }
}
