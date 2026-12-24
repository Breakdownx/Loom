struct SpellingHash {
    static let factor: UInt64 = 0x9E37_79B9_7F4A_7C15
    private static let inverse: UInt64 = 0xF1DE_83E1_9937_733D

    private(set) var value: UInt64 = 0

    init() {}

    init(value: UInt64) { self.value = value }

    init(_ word: [UInt16], _ range: Range<Int>) { for at in range { add(word[at]) } }

    var slot: Int { Int(truncatingIfNeeded: value >> 32) }

    var mark: UInt8 { max(1, UInt8(truncatingIfNeeded: value >> 56)) }

    mutating func add(_ letter: UInt16) { value = (value &+ UInt64(letter) &+ 1) &* Self.factor }

    mutating func remove(_ letter: UInt16) { value = value &* Self.inverse &- UInt64(letter) &- 1 }

    func followed(by tail: SpellingTail) -> SpellingHash {
        var result = self
        result.value = value &* tail.scale &+ tail.shift
        return result
    }
}

struct SpellingTail: Sendable {
    let scale: UInt64
    let shift: UInt64

    init(_ letters: [UInt16], _ range: Range<Int>) {
        scale = range.reduce(1) { scale, _ in scale &* SpellingHash.factor }
        shift = SpellingHash(letters, range).value
    }
}

struct SpellingKey<Unit: FixedWidthInteger & UnsignedInteger & Sendable>: Hashable, Sendable {
    let units: ArraySlice<Unit>

    init(_ units: ArraySlice<Unit>) { self.units = units }

    func hash(into hasher: inout Hasher) {
        var gathered: UInt64 = 0, room = 64
        for unit in units {
            gathered = gathered << UInt64(Unit.bitWidth) | UInt64(unit)
            room -= Unit.bitWidth
            guard room == 0 else { continue }
            hasher.combine(gathered)
            (gathered, room) = (0, 64)
        }
        hasher.combine(gathered)
        hasher.combine(units.count)
    }
}
