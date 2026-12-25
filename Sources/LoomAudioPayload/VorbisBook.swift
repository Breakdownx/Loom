struct VorbisBook {
    private static let fastWidth = 9
    private static let mostEntries = 1 << 20
    private static let mostValues = 1 << 22
    private static let byteReverse: [UInt32] = (0..<256).map { index in
        var v = UInt32(index), r: UInt32 = 0
        for _ in 0..<8 {
            r = (r << 1) | (v & 1)
            v >>= 1
        }
        return r
    }

    let dimensions: Int
    let entries: Int
    private(set) var hasValues = false
    private(set) var values: [Float] = []
    private var fast: [UInt32] = []
    private var fastMask: UInt64 = 0
    private var codes: [UInt32] = []
    private var places: [UInt32] = []

    var isEmpty: Bool { fast.isEmpty }

    init(_ bits: inout VorbisBits, room: inout (entries: Int, values: Int)) throws {
        guard bits.read(24) == 0x564342 else { throw LoomAudioPayloadError.badFormat }
        dimensions = bits.read(16)
        entries = bits.read(24)
        guard dimensions > 0, entries > 0, entries <= room.entries else { throw LoomAudioPayloadError.badFormat }
        room.entries -= entries
        let lengths = try Self.lengths(&bits, entries)
        let kind = bits.read(4)
        let usedCount = try index(lengths, compact: kind > 0)
        guard kind <= 2 else { throw LoomAudioPayloadError.badFormat }
        if kind > 0 {
            hasValues = true
            try readValues(&bits, isShared: kind == 1, lengths: lengths, usedCount: usedCount, room: &room.values)
        }
        guard bits.left >= 0 else { throw LoomAudioPayloadError.truncated }
    }

    static func room() -> (entries: Int, values: Int) { (mostEntries, mostValues) }

    private static func lengths(_ bits: inout VorbisBits, _ entries: Int) throws -> [UInt8] {
        var lengths: [UInt8] = []
        lengths.reserveCapacity(entries)
        if bits.flag() {
            var length = bits.read(5) + 1
            while lengths.count < entries {
                let count = bits.read(VorbisBits.width(entries - lengths.count))
                guard length <= 32, count <= entries - lengths.count, bits.left >= 0 else { throw LoomAudioPayloadError.badFormat }
                lengths.append(contentsOf: repeatElement(UInt8(length), count: count))
                length += 1
            }
        } else {
            let isSparse = bits.flag()
            guard bits.left >= entries * (isSparse ? 1 : 5) else { throw LoomAudioPayloadError.truncated }
            if isSparse {
                for _ in 0..<entries { lengths.append(bits.flag() ? UInt8(bits.read(5) + 1) : 0) }
            } else {
                for _ in 0..<entries { lengths.append(UInt8(bits.read(5) + 1)) }
            }
        }
        return lengths
    }

    private mutating func index(_ lengths: [UInt8], compact: Bool) throws -> Int {
        var usedCount = 0, onlyEntry = 0, longest: UInt8 = 0
        for entry in 0..<lengths.count {
            let l = lengths[entry]
            if l > 0 {
                usedCount &+= 1
                onlyEntry = entry
                if l > longest { longest = l }
            }
        }
        guard longest > 0 else { return 0 }
        if usedCount == 1 {
            guard longest == 1 else { throw LoomAudioPayloadError.badFormat }
            let target = compact ? 0 : onlyEntry
            (fast, fastMask) = ([UInt32](repeating: UInt32(target) << 6 | 1, count: 2), 1)
            return 1
        }
        let width = min(Self.fastWidth, Int(longest))
        let fastCount = 1 << width
        fast = [UInt32](repeating: 0, count: fastCount)
        fastMask = UInt64(fastCount - 1)
        var free = [UInt32](repeating: 0, count: 33), freeMask: UInt64 = 0, long: [(code: UInt32, place: UInt32)] = [], isOpen = false
        var dense = 0
        for entry in 0..<lengths.count {
            let length = Int(lengths[entry])
            guard length > 0 else { continue }
            var code: UInt32 = 0
            if isOpen {
                let candidates = freeMask & ((UInt64(1) &<< UInt64(length &+ 1)) &- 1)
                guard candidates != 0 else { throw LoomAudioPayloadError.badFormat }
                let from = 63 &- candidates.leadingZeroBitCount
                code = free[from]
                free[from] = 0
                freeMask &= ~(UInt64(1) &<< UInt64(from))
                if from < length {
                    for step in from..<length {
                        free[step &+ 1] = code | (1 &<< UInt32(31 &- step))
                        freeMask |= UInt64(1) &<< UInt64(step &+ 1)
                    }
                }
            } else {
                for step in 1...length {
                    free[step] = 1 &<< UInt32(32 &- step)
                    freeMask |= UInt64(1) &<< UInt64(step)
                }
                isOpen = true
            }
            let target = compact ? dense : entry
            dense &+= 1
            let place = UInt32(target) << 6 | UInt32(length)
            if length <= width {
                let step = 1 << length
                var index = Int(Self.reversed(code))
                while index < fastCount {
                    fast[index] = place
                    index &+= step
                }
            } else {
                long.append((code, place))
            }
        }
        guard freeMask == 0 else { throw LoomAudioPayloadError.badFormat }
        if !long.isEmpty {
            long.sort { $0.code < $1.code }
            codes.reserveCapacity(long.count)
            places.reserveCapacity(long.count)
            for item in long {
                codes.append(item.code)
                places.append(item.place)
            }
        }
        return usedCount
    }

    private mutating func readValues(_ bits: inout VorbisBits, isShared: Bool, lengths: [UInt8], usedCount: Int, room: inout Int) throws {
        let least = Self.number(bits.read(32)), step = Self.number(bits.read(32)), width = bits.read(4) + 1, isSequence = bits.flag()
        let (total, overflow) = entries.multipliedReportingOverflow(by: dimensions)
        guard !overflow, total <= room else { throw LoomAudioPayloadError.badFormat }
        room -= total
        let count = isShared ? Self.root(entries, dimensions) : total
        guard bits.left >= count * width else { throw LoomAudioPayloadError.truncated }
        if !isShared {
            values = [Float](repeating: 0, count: usedCount * dimensions)
            var out = 0
            for entry in 0..<entries {
                if lengths[entry] == 0 {
                    bits.skip(dimensions &* width)
                    continue
                }
                var last: Float = 0
                for _ in 0..<dimensions {
                    let value = Float(bits.read(width)) * step + least + last
                    if isSequence { last = value }
                    values[out] = value
                    out &+= 1
                }
            }
            return
        }
        var scaled: [Float] = []
        scaled.reserveCapacity(count)
        for _ in 0..<count { scaled.append(Float(bits.read(width)) * step + least) }
        values = [Float](repeating: 0, count: usedCount * dimensions)
        guard usedCount > 0 else { return }
        var out = 0
        for entry in 0..<entries where lengths[entry] > 0 {
            var last: Float = 0, rest = entry
            for _ in 0..<dimensions {
                let value = scaled[rest % count] + last
                if isSequence { last = value }
                values[out] = value
                out &+= 1
                rest /= count
            }
        }
    }

    private static func root(_ entries: Int, _ dimensions: Int) -> Int {
        func fits(_ value: Int) -> Bool {
            var product = 1
            for _ in 0..<dimensions {
                product *= value
                if product > entries { return false }
                if value == 1 { return true }
            }
            return true
        }
        var value = 1
        while fits(value + 1) { value += 1 }
        return value
    }

    private static func number(_ bits: Int) -> Float {
        Float(Double(sign: bits >> 31 & 1 == 0 ? .plus : .minus, exponent: (bits >> 21 & 1023) - 788, significand: Double(bits & 0x1f_ffff)))
    }

    @inline(__always)
    private static func reversed(_ value: UInt32) -> UInt32 {
        let lut = byteReverse
        return lut[Int(value & 0xff)] << 24
            | lut[Int((value >> 8) & 0xff)] << 16
            | lut[Int((value >> 16) & 0xff)] << 8
            | lut[Int(value >> 24)]
    }

    @inline(__always)
    func decode(_ bits: inout VorbisBits) -> Int? {
        guard !fast.isEmpty else { return nil }
        return decodeNonEmpty(&bits)
    }

    @inline(__always)
    func decodeNonEmpty(_ bits: inout VorbisBits) -> Int? {
        bits.refill()
        let window = bits.buffer
        var place = fast[Int(truncatingIfNeeded: window & fastMask)]
        if place == 0 { place = find(window) }
        bits.consume(Int(place & 63))
        return bits.buffered >= 0 ? Int(place >> 6) : nil
    }

    @inline(never)
    private func find(_ window: UInt64) -> UInt32 {
        let code = Self.reversed(UInt32(truncatingIfNeeded: window))
        var low = 0, high = codes.count
        while high &- low > 1 {
            let middle = (low &+ high) &>> 1
            if codes[middle] <= code { low = middle } else { high = middle }
        }
        return places[low]
    }
}
