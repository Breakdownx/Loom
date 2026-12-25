struct VorbisBits {
    private let bytes: [UInt8]
    private let endByte: Int
    private var nextByte: Int
    var buffer: UInt64
    var buffered: Int

    var left: Int { (endByte &- nextByte) &* 8 &+ buffered }

    init(_ bytes: [UInt8], _ range: Range<Int>) {
        self.bytes = bytes
        endByte = range.upperBound
        nextByte = range.lowerBound
        buffer = 0
        buffered = 0
        refill()
    }

    @inline(__always)
    mutating func refill() {
        if buffered >= 32 { return }
        if nextByte &+ 4 <= endByte {
            let word = UInt64(bytes[nextByte])
                | UInt64(bytes[nextByte &+ 1]) << 8
                | UInt64(bytes[nextByte &+ 2]) << 16
                | UInt64(bytes[nextByte &+ 3]) << 24
            buffer |= word &<< UInt64(truncatingIfNeeded: buffered)
            nextByte &+= 4
            buffered &+= 32
        } else {
            refillTail()
        }
    }

    @inline(never)
    private mutating func refillTail() {
        guard buffered >= 0 else { return }
        while buffered < 56 && nextByte < endByte {
            buffer |= UInt64(bytes[nextByte]) &<< UInt64(truncatingIfNeeded: buffered)
            nextByte &+= 1
            buffered &+= 8
        }
    }

    @inline(__always)
    mutating func consume(_ count: Int) {
        buffer &>>= UInt64(truncatingIfNeeded: count)
        buffered &-= count
        if buffered < 0 { buffer = 0 }
    }

    @inline(__always)
    mutating func skip(_ count: Int) {
        if count <= buffered {
            buffer &>>= UInt64(truncatingIfNeeded: count)
            buffered &-= count
        } else {
            skipLarge(count)
        }
    }

    @inline(never)
    private mutating func skipLarge(_ count: Int) {
        if buffered < 0 {
            buffered &-= count
            return
        }
        let drop = count &- buffered
        let skipBytes = drop >> 3
        let remBits = drop & 7
        let availableBytes = endByte &- nextByte
        if skipBytes > availableBytes {
            buffered = availableBytes &* 8 &- drop
            nextByte = endByte
            buffer = 0
            return
        }
        nextByte &+= skipBytes
        buffer = 0
        buffered = 0
        refill()
        if remBits <= buffered {
            buffer &>>= UInt64(truncatingIfNeeded: remBits)
            buffered &-= remBits
        } else {
            buffered &-= remBits
            buffer = 0
        }
    }

    @inline(__always)
    mutating func read(_ count: Int) -> Int {
        refill()
        let value = Int(truncatingIfNeeded: buffer & (1 &<< UInt64(truncatingIfNeeded: count) &- 1))
        consume(count)
        return value
    }

    @inline(__always)
    mutating func flag() -> Bool { read(1) == 1 }

    static func width(_ value: Int) -> Int { Int.bitWidth - max(0, value).leadingZeroBitCount }
}
