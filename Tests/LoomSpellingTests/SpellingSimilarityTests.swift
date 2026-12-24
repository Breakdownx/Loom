@testable import LoomSpelling
import XCTest

final class SpellingSimilarityTests: XCTestCase {
    private struct Simple {
        let rules: SpellingRules
        let words: SpellingWords
        let flags: SpellingFlagTable
        let wanted: [UInt16]

        func nearest(_ limit: Int, unlike: Set<[UInt16]>) -> (words: [[UInt16]], left: Int) {
            let reach = min(4, max(1, (wanted.count + 1) / 3))
            var best: [(word: [UInt16], cost: Int)] = [], seen = unlike, left = 6_000
            func fits(_ length: Int) -> Bool { abs(length - wanted.count) <= reach }
            func offer(_ word: [UInt16]) {
                left -= 1
                guard fits(word.count), let cost = distance(word, within: reach * 5), seen.insert(word).inserted else { return }
                let place = best.firstIndex { $0.cost > cost } ?? best.count
                guard place < limit else { return }
                best.insert((word, cost), at: place)
                if best.count > limit { best.removeLast() }
            }
            for root in roots() {
                let word = Array(words[root])
                offer(word)
                for flag in flags.flags(words.flags(root)) {
                    for index in rules.suffixes.byFlag[flag] ?? [] where left > 0 {
                        let affix = rules.suffixes.affixes[index]
                        guard fits(word.count - affix.strip.count + affix.add.count), let form = rules.suffixes.added(index, atEndOf: word) else { continue }
                        offer(form)
                    }
                }
                if left <= 0 { break }
            }
            return (best.map(\.word), left)
        }

        func roots() -> [Int] {
            let letters = Set(wanted.map { $0 & 63 }), pairs = Set(zip(wanted, wanted.dropFirst()).map { [$0, $1] })
            var ranked: [(word: Int, score: Int)] = [], floor = 0
            for index in 0 ..< words.count {
                let word = rules.letters.lower(Array(words[index]))
                guard word.count <= wanted.count + 3, word.count + 8 >= wanted.count, !flags.contains(words.flags(index), SpellingFlagSets.hidden),
                      Set(word.map { $0 & 63 }).subtracting(letters).count <= 2 else { continue }
                let start = zip(word, wanted).prefix { $0 == $1 }.count, shared = zip(word, word.dropFirst()).filter { pairs.contains([$0, $1]) }.count
                let score = (shared * 3 + start) * 4 - abs(word.count - wanted.count) * 2 - max(0, word.count - wanted.count) * 2
                guard score > floor else { continue }
                ranked.append((index, score))
                if ranked.count >= 320 {
                    ranked = Array(sorted(ranked).prefix(80))
                    floor = ranked.last?.score ?? 0
                }
            }
            return sorted(ranked).prefix(80).map(\.word)
        }

        private func sorted(_ ranked: [(word: Int, score: Int)]) -> [(word: Int, score: Int)] {
            ranked.sorted { $0.score == $1.score ? $0.word < $1.word : $0.score > $1.score }
        }

        private func distance(_ raw: [UInt16], within limit: Int) -> Int? {
            let word = rules.letters.lower(raw)
            var rows = [(0 ... word.count).map { $0 * 4 }]
            for (i, letter) in wanted.enumerated() {
                var next = [(i + 1) * 4]
                for (j, other) in word.enumerated() {
                    var cost = min(rows[i][j] + (letter == other ? 0 : 5), rows[i][j + 1] + 4, next[j] + 4)
                    if i > 0, j > 0, letter == word[j - 1], wanted[i - 1] == other { cost = min(cost, rows[i - 1][j - 1] + 4) }
                    next.append(cost)
                }
                rows.append(next)
            }
            guard let cost = rows.last?.last, cost <= limit else { return nil }
            return cost * 2 + (word.first == wanted.first ? 0 : 3)
        }
    }

    private var state: UInt64 = 0x5EED

    private func below(_ count: Int) -> Int {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Int((state >> 33) % UInt64(count))
    }

    private func word(_ letters: [Character], _ length: ClosedRange<Int>) -> String {
        String((0 ..< length.lowerBound + below(length.count)).map { _ in letters[below(letters.count)] })
    }

    @discardableResult
    private func compare(_ head: String, _ alphabet: String, words count: Int, typed: Int, file: StaticString = #filePath, line: UInt = #line) throws -> Int {
        let letters = Array(alphabet), endings = (0 ..< 5).map { _ in "SFX S 0 \(word(letters, 1 ... 3)) ." }.joined(separator: "\n")
        let list = (0 ..< count).map { _ in word(letters, 3 ... 9) }
        let dictionary = try SpellingSamples.dictionary("SET UTF-8\n\(head)SFX S Y 5\n\(endings)\n", "\(count)\n\(list.map { $0 + ["", "/S"][below(2)] }.joined(separator: "\n"))\n")
        var found = 0
        for _ in 0 ..< typed {
            var mistake = Array(list[below(count)]) + word(letters, 1 ... 2)
            mistake.swapAt(below(mistake.count), below(mistake.count))
            let wanted = dictionary.rules.letters.lower(Array(String(mistake).utf16)), limit = below(6)
            let similar = SpellingSimilarity(dictionary, wanted), simple = Simple(rules: dictionary.rules, words: dictionary.words, flags: dictionary.flags, wanted: wanted)
            let first = simple.nearest(limit, unlike: []).words
            XCTAssertEqual(similar.nearest(limit, unlike: []), first, file: file, line: line)
            let known = Set(first.prefix(2))
            XCTAssertEqual(similar.nearest(limit, unlike: known), simple.nearest(limit, unlike: known).words, file: file, line: line)
            found += first.count
        }
        return found
    }

    func testTheNearestFormsAndTheirOrderAreThoseOfTheSimpleCalculation() throws {
        for _ in 0 ..< 3 {
            XCTAssertGreaterThan(try compare("", "abst", words: 700, typed: 10), 10)
            XCTAssertGreaterThan(try compare("", "abcdefghijklmnopABCD-'", words: 700, typed: 10), 10)
            XCTAssertGreaterThan(try compare("", "привет", words: 300, typed: 10), 10)
        }
    }

    func testTurkishSharpSAndLettersWithoutAShortSmallFormAreComparedAsBefore() throws {
        for head in ["", "LANG tr_TR\n"] {
            for alphabet in ["iIıİs", "ßẞsSaA", "KkÅåſs", "ếẾệỆa", "აᲐბᲑ", "\u{5FF}\u{600}\u{601}a", "𐐀𐐨a"] {
                XCTAssertGreaterThan(try compare(head, alphabet, words: 400, typed: 8), 10, head + alphabet)
            }
        }
    }

    func testAWordWithThreeOtherLettersIsNotOffered() throws {
        let dictionary = try SpellingSamples.dictionary("SET UTF-8\n", "1\nabcdefghijklm\n")
        XCTAssertEqual(SpellingSimilarity(dictionary, Array("xbcdefyhijklm".utf16)).nearest(1, unlike: []), [Array("abcdefghijklm".utf16)])
        XCTAssertEqual(SpellingSimilarity(dictionary, Array("xbcdefyhijkzm".utf16)).nearest(1, unlike: []), [])
    }

    func testTheLimitOnTheFormsIsReachedAtTheSamePlace() throws {
        let endings = (0 ..< 200).map { _ in "SFX S 0 \(word(Array("abst"), 1 ... 3)) ." }.joined(separator: "\n")
        let list = (0 ..< 200).map { _ in word(Array("abst"), 4 ... 7) + "/S" }.joined(separator: "\n")
        let dictionary = try SpellingSamples.dictionary("SET UTF-8\nSFX S Y 200\n\(endings)\n", "200\n\(list)\n")
        var reached = 0
        for _ in 0 ..< 12 {
            let wanted = Array(word(Array("abst"), 7 ... 9).utf16), simple = Simple(rules: dictionary.rules, words: dictionary.words, flags: dictionary.flags, wanted: wanted).nearest(300, unlike: [])
            XCTAssertEqual(SpellingSimilarity(dictionary, wanted).nearest(300, unlike: []), simple.words)
            if simple.left <= 0 { reached += 1 }
        }
        XCTAssertGreaterThan(reached, 6)
    }

    func testRepeatedBigramsCrossLengthTiesAndEdgeLengthsMatchSimple() throws {
        var list: [String] = []
        let bases = ["ababab", "bababa", "banana", "anana", "aaaaaa", "aaaaaaa", "aaabaa", "ababa", "baban", "nanana"]
        for i in 0 ..< 220 {
            let base = bases[i % bases.count]
            let tail = String(repeating: i % 2 == 0 ? "a" : "b", count: i % 4)
            list.append(i % 7 == 0 ? base.uppercased() + tail : base + tail)
        }
        let dictionary = try SpellingSamples.dictionary("SET UTF-8\n", "\(list.count)\n\(list.joined(separator: "\n"))\n")
        for query in ["", "a", "ab", "ababab", "banana", "aaaaaa", "bababan", "abxaba", String((0 ..< 70).map { Character(UnicodeScalar(0x61 + ($0 % 26))!) })] {
            let wanted = dictionary.rules.letters.lower(Array(query.utf16))
            let simple = Simple(rules: dictionary.rules, words: dictionary.words, flags: dictionary.flags, wanted: wanted)
            let similar = SpellingSimilarity(dictionary, wanted)
            XCTAssertEqual(similar.nearest(8, unlike: []), simple.nearest(8, unlike: []).words, query)
        }
        let many = String((0 ..< 70).map { Character(UnicodeScalar(0x410 + $0)!) })
        let wideDict = try SpellingSamples.dictionary("SET UTF-8\n", "3\n\(many)\n\(String(many.dropLast()))\nAbCdEf\n")
        let wideWanted = wideDict.rules.letters.lower(Array(many.utf16))
        XCTAssertEqual(SpellingSimilarity(wideDict, wideWanted).nearest(4, unlike: []), Simple(rules: wideDict.rules, words: wideDict.words, flags: wideDict.flags, wanted: wideWanted).nearest(4, unlike: []).words)
    }
}
