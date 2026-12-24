struct SpellingWordList {
    fileprivate var letters: [UInt16] = []
    fileprivate var ends: [UInt32] = [0]
    fileprivate var sets: [UInt32] = []

    init(_ largest: Int) { letters.reserveCapacity(largest) }

    mutating func append(_ word: [UInt16], _ flags: UInt32) {
        letters.append(contentsOf: word)
        ends.append(UInt32(letters.count))
        sets.append(flags)
    }
}

final class SpellingWords: Sendable {
    private static let homonyms = 64

    let letters: [UInt16]
    let ends: [UInt32]
    let simBuckets: [Int]
    let simLetters: [UInt64]
    let simBigrams: [UInt64]
    let simWords: [UInt32]
    private let sets: [UInt32]
    private let table: [UInt32]
    private let marks: [UInt8]

    static func bigramBit(_ first: UInt16, _ second: UInt16) -> UInt64 {
        1 &<< UInt64((first &* 29 &+ second) & 63)
    }

    init(_ list: SpellingWordList, letters casing: SpellingLetters = .usual, flags: SpellingFlagTable? = nil) {
        let letters = Self.trimmed(list.letters), ends = Self.trimmed(list.ends), sets = Self.trimmed(list.sets), count = sets.count
        var size = 16
        while size < count * 3 / 2 { size *= 2 }
        var table = Array(repeating: UInt32(0), count: size), marks = Array(repeating: UInt8(0), count: size)
        var rawLetters = Array(repeating: UInt64(0), count: count)
        var rawBigrams = Array(repeating: UInt64(0), count: count)
        var maxLen = 0
        for word in 0 ..< count {
            let length = Int(ends[word + 1] - ends[word])
            if length > maxLen { maxLen = length }
        }
        var bucketCounts = Array(repeating: 0, count: maxLen + 1)
        for word in 0 ..< count {
            let start = Int(ends[word]), end = Int(ends[word + 1]), length = end - start
            var hash = SpellingHash(), lmask: UInt64 = 0, bmask: UInt64 = 0, prev: UInt16 = 0
            for at in start ..< end {
                let raw = letters[at]
                hash.add(raw)
                let low = casing.lower(raw)
                lmask |= 1 &<< UInt64(low & 63)
                if at > start { bmask |= Self.bigramBit(prev, low) }
                prev = low
            }
            rawLetters[word] = lmask
            rawBigrams[word] = bmask
            if !(flags?.contains(sets[word], SpellingFlagSets.hidden) ?? false) {
                bucketCounts[length] += 1
            }
            let mark = hash.mark
            var slot = hash.slot & (size - 1), same = 0
            while marks[slot] != 0 {
                let other = Int(table[slot])
                if marks[slot] == mark, letters[Int(ends[other]) ..< Int(ends[other + 1])] == letters[start ..< end] { same += 1 }
                if same >= Self.homonyms { break }
                slot = (slot + 1) & (size - 1)
            }
            if same < Self.homonyms { (table[slot], marks[slot]) = (UInt32(word), mark) }
        }
        var simBuckets = Array(repeating: 0, count: maxLen + 2)
        for len in 0 ... maxLen { simBuckets[len + 1] = simBuckets[len] + bucketCounts[len] }
        let simCount = simBuckets[maxLen + 1]
        var cursor = simBuckets
        var simLetters = Array(repeating: UInt64(0), count: simCount)
        var simBigrams = Array(repeating: UInt64(0), count: simCount)
        var simWords = Array(repeating: UInt32(0), count: simCount)
        for word in 0 ..< count {
            let length = Int(ends[word + 1] - ends[word])
            guard length <= maxLen, !(flags?.contains(sets[word], SpellingFlagSets.hidden) ?? false) else { continue }
            let pos = cursor[length]
            cursor[length] = pos + 1
            simLetters[pos] = rawLetters[word]
            simBigrams[pos] = rawBigrams[word]
            simWords[pos] = UInt32(word)
        }
        (self.letters, self.ends, self.simBuckets, self.simLetters, self.simBigrams, self.simWords, self.sets, self.table, self.marks) = (letters, ends, simBuckets, simLetters, simBigrams, simWords, sets, table, marks)
    }

    private static func trimmed<Element>(_ array: [Element]) -> [Element] {
        var result: [Element] = []
        result.reserveCapacity(array.count)
        result.append(contentsOf: array)
        return result
    }

    var count: Int { sets.count }

    subscript(word: Int) -> ArraySlice<UInt16> { letters[Int(ends[word]) ..< Int(ends[word + 1])] }

    func flags(_ word: Int) -> UInt32 { sets[word] }

    private func length(_ word: Int) -> Int { Int(ends[word + 1] - ends[word]) }

    private func matches(_ word: Int, _ head: [UInt16], _ range: Range<Int>, _ tail: [UInt16], _ strip: Range<Int>) -> Bool {
        guard length(word) == range.count + strip.count else { return false }
        let start = Int(ends[word]) - range.lowerBound, middle = start + range.upperBound - strip.lowerBound
        for at in range where letters[start + at] != head[at] { return false }
        for at in strip where letters[middle + at] != tail[at] { return false }
        return true
    }

    func next(_ hash: SpellingHash, _ steps: inout Int, _ head: [UInt16], _ range: Range<Int>, _ tail: [UInt16], _ strip: Range<Int>) -> Int? {
        let mark = hash.mark
        var slot = (hash.slot + steps) & (marks.count - 1)
        while marks[slot] != 0 {
            steps += 1
            if marks[slot] == mark, matches(Int(table[slot]), head, range, tail, strip) { return Int(table[slot]) }
            slot = (slot + 1) & (marks.count - 1)
        }
        return nil
    }

    func contains(_ word: [UInt16]) -> Bool {
        var steps = 0
        return next(SpellingHash(word, word.indices), &steps, word, word.indices, [], 0 ..< 0) != nil
    }
}
