@testable import LoomSpelling
import XCTest

final class SpellingSuggestionTests: XCTestCase {
    private func first(_ dictionary: LoomSpellingDictionary, _ pairs: [(String, String)], file: StaticString = #filePath, line: UInt = #line) {
        for (typed, wanted) in pairs { XCTAssertEqual(dictionary.suggestions(for: typed).first, wanted, typed, file: file, line: line) }
    }

    func testOneMistake() throws {
        first(try SpellingSamples.english(), [("wrold", "world"), ("helllo", "hello"), ("hllo", "hello"), ("fone", "phone"), ("stashun", "station"), ("wprld", "world"), ("partyes", "parties")])
        first(try SpellingSamples.russian(), [("мошина", "машина"), ("првиет", "привет"), ("машны", "машины"), ("гуляеет", "гуляет")])
    }

    func testAMissingSpace() throws {
        let dictionary = try SpellingSamples.english()
        XCTAssertEqual(dictionary.suggestions(for: "alot").first, "a lot")
        XCTAssertTrue(dictionary.suggestions(for: "helloworld").contains("hello world"))
    }

    func testTheCaseOfTheMistakeStays() throws {
        let dictionary = try SpellingSamples.english()
        first(dictionary, [("Wrold", "World"), ("WROLD", "WORLD"), ("lodnon", "London"), ("nasa", "NASA")])
        first(try SpellingSamples.russian(), [("масква", "Москва"), ("Првиет", "Привет")])
    }

    func testTwoMistakesFindTheNearestForms() throws {
        XCTAssertTrue(try SpellingSamples.english().suggestions(for: "stasions").contains("stations"))
        XCTAssertTrue(try SpellingSamples.russian().suggestions(for: "мошыной").contains("машиной"))
    }

    func testHiddenAndForbiddenWordsAreNotOffered() throws {
        let dictionary = try SpellingSamples.english()
        XCTAssertTrue(dictionary.accepts("damn"))
        XCTAssertFalse(dictionary.suggestions(for: "damm").contains("damn"))
        XCTAssertFalse(dictionary.suggestions(for: "undoubtedd").contains("undoubted"))
    }

    func testAHyphenatedWordKeepsItsRightPart() throws {
        XCTAssertEqual(try SpellingSamples.russian().suggestions(for: "машина-лапма").first, "машина-лампа")
    }

    func testOnlyAFewPartsAreCorrected() throws {
        let dictionary = try SpellingSamples.english(), suggester = SpellingSuggester(dictionary)
        XCTAssertEqual(dictionary.suggestions(for: "wrold-hello-helllo").first, "world-hello-hello")
        XCTAssertEqual(suggester.suggestions(Array(Array(repeating: "wrold", count: 20).joined(separator: "-").utf16), limit: 8), [])
        XCTAssertGreaterThan(suggester.left, 0)
        XCTAssertEqual(dictionary.suggestions(for: "wrold--helllo"), [])
    }

    func testAConversionThatMakesHyphensEnds() throws {
        let dictionary = try SpellingSamples.dictionary("SET UTF-8\nTRY ab\nICONV 1\nICONV a a-a\n", "2\nb\ncab\n")
        XCTAssertEqual(dictionary.suggestions(for: "ac"), [])
        XCTAssertEqual(dictionary.suggestions(for: "cb").first, "b")
    }

    func testTheLimitHolds() throws {
        let dictionary = try SpellingSamples.english()
        XCTAssertEqual(dictionary.suggestions(for: "wrold", limit: 0), [])
        XCTAssertEqual(dictionary.suggestions(for: "wrold", limit: 1), ["world"])
        XCTAssertEqual(dictionary.suggestions(for: ""), [])
    }

    func testAllEditKindsAndLargeTryAlphabetFindExpectedWords() throws {
        let alphabet = "abcdefghijklmnopqrstuvwxyz0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ-'"
        let affixes = "SET UTF-8\nTRY \(alphabet)\nKEY qwertyuiop|asdfghjkl|zxcvbnm\nPFX U Y 1\nPFX U 0 un .\nSFX S Y 1\nSFX S 0 s .\n"
        let words = "6\nplanet/S\ncreate/US\nsignal/S\nstream/S\nbridge/S\ngarden/S\n"
        let dictionary = try SpellingSamples.dictionary(affixes, words)
        first(dictionary, [("planat", "planet"), ("plnet", "planet"), ("plannet", "planet"), ("palnet", "planet"), ("lanetp", "planet"), ("uncreats", "uncreates"), ("brdiges", "bridges")])
    }
}
