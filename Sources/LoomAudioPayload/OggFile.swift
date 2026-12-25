struct OggFile {
    private struct Page {
        static let shortest = 27

        let start: Int
        let body: Int
        let kind: UInt8
        let granule: Int
        let serial: Int
        let number: Int
        let checksum: UInt32

        var isFirst: Bool { kind & 2 != 0 }
        var isLast: Bool { kind & 4 != 0 }

        init?(_ bytes: [UInt8], at start: Int) {
            guard bytes.count - start >= Self.shortest, bytes[start] == 0x4f, bytes[start &+ 1] == 0x67, bytes[start &+ 2] == 0x67, bytes[start &+ 3] == 0x53, bytes[start &+ 4] == 0 else { return nil }
            func u32(_ offset: Int) -> UInt32 {
                let p = start &+ offset
                return UInt32(bytes[p]) | UInt32(bytes[p &+ 1]) << 8 | UInt32(bytes[p &+ 2]) << 16 | UInt32(bytes[p &+ 3]) << 24
            }
            self.start = start
            body = start &+ Self.shortest &+ Int(bytes[start &+ 26])
            kind = bytes[start &+ 5]
            granule = Int(truncatingIfNeeded: UInt64(u32(6)) | UInt64(u32(10)) << 32)
            serial = Int(u32(14))
            number = Int(u32(18))
            checksum = u32(22)
        }
    }

    struct Mark {
        let packets: Int
        let granule: Int
        let isLast: Bool
    }

    private(set) var bytes: [UInt8] = []
    private(set) var packets: [Range<Int>] = []
    private(set) var marks: [Mark] = []

    static func starts(_ bytes: [UInt8]) -> Bool { bytes.starts(with: "OggS".utf8) }

    init(_ file: [UInt8], streamStartingWith magic: [UInt8]) throws {
        bytes.reserveCapacity(file.count)
        var offset = 0, serial: Int?, next = 0, start = 0, isInside = false, isOver = false
        while offset < file.count {
            guard let page = Page(file, at: offset) else {
                if isOver || file.count - offset >= Page.shortest { break }
                throw LoomAudioPayloadError.truncated
            }
            guard page.body <= file.count else { throw LoomAudioPayloadError.truncated }
            var bodySize = 0
            for index in (offset &+ Page.shortest)..<page.body { bodySize &+= Int(file[index]) }
            let end = page.body &+ bodySize
            guard end <= file.count else { throw LoomAudioPayloadError.truncated }
            offset = end
            if serial == nil {
                guard page.isFirst else { throw LoomAudioPayloadError.badMagic }
                guard file[page.body..<end].starts(with: magic) else { continue }
                serial = page.serial
            } else if page.isFirst, isOver || next > 1 {
                throw LoomAudioPayloadError.badFormat
            }
            guard page.serial == serial, !isOver else { continue }
            guard Self.checksum(file, page.start..<end) == page.checksum, page.number == next, (page.kind & 1 != 0) == isInside else { throw LoomAudioPayloadError.badFormat }
            next += 1
            let base = bytes.count
            bytes.append(contentsOf: file[page.body..<end])
            var place = base
            for index in (page.start &+ Page.shortest)..<page.body {
                let size = file[index]
                place &+= Int(size)
                isInside = size == 255
                guard !isInside else { continue }
                if start < place { packets.append(start..<place) }
                start = place
            }
            if page.granule != -1 {
                guard page.granule >= 0 else { throw LoomAudioPayloadError.badFormat }
                marks.append(Mark(packets: packets.count, granule: page.granule, isLast: page.isLast))
            }
            isOver = page.isLast
        }
        guard serial != nil else { throw LoomAudioPayloadError.badMagic }
        guard offset == file.count || isOver else { throw LoomAudioPayloadError.badFormat }
    }

    private static let tables: (t0: [UInt32], t1: [UInt32], t2: [UInt32], t3: [UInt32]) = {
        let t0: [UInt32] = (0..<256).map { index in
            (0..<8).reduce(UInt32(index) << 24) { value, _ in value << 1 ^ (value & 0x8000_0000 == 0 ? 0 : 0x04c1_1db7) }
        }
        func next(_ prev: [UInt32]) -> [UInt32] {
            (0..<256).map { i in (prev[i] << 8) ^ t0[Int(prev[i] >> 24)] }
        }
        let t1 = next(t0)
        let t2 = next(t1)
        let t3 = next(t2)
        return (t0, t1, t2, t3)
    }()

    private static func checksum(_ bytes: [UInt8], _ range: Range<Int>) -> UInt32 {
        let (t0, t1, t2, t3) = tables
        let fieldStart = range.lowerBound &+ 22
        let fieldEnd = range.lowerBound &+ 26
        var value: UInt32 = 0
        @inline(__always)
        func step(_ from: Int, _ to: Int) {
            var index = from
            while index &+ 4 <= to {
                let w = UInt32(bytes[index]) << 24 | UInt32(bytes[index &+ 1]) << 16 | UInt32(bytes[index &+ 2]) << 8 | UInt32(bytes[index &+ 3])
                let x = value ^ w
                value = t3[Int(x >> 24)] ^ t2[Int((x >> 16) & 0xff)] ^ t1[Int((x >> 8) & 0xff)] ^ t0[Int(x & 0xff)]
                index &+= 4
            }
            while index < to {
                value = value << 8 ^ t0[Int(value >> 24 ^ UInt32(bytes[index]))]
                index &+= 1
            }
        }
        step(range.lowerBound, fieldStart)
        value = t3[Int(value >> 24)] ^ t2[Int((value >> 16) & 0xff)] ^ t1[Int((value >> 8) & 0xff)] ^ t0[Int(value & 0xff)]
        step(fieldEnd, range.upperBound)
        return value
    }
}
