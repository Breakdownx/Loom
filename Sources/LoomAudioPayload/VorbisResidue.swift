struct VorbisResidue {
    private let kind: Int
    private let start: Int
    private let end: Int
    private let size: Int
    private let classes: Int
    private let chooser: Int
    private let choices: Int
    private let bookTable: [Int]
    private let classWords: [UInt8]
    private let classStep: Int
    private let passes: Int

    init(_ bits: inout VorbisBits, books all: [VorbisBook]) throws {
        kind = bits.read(16)
        (start, end, size, classes, chooser) = (bits.read(24), bits.read(24), bits.read(24) + 1, bits.read(6) + 1, bits.read(8))
        let flags = (0..<classes).map { _ -> Int in
            let low = bits.read(3)
            return bits.flag() ? low | bits.read(5) << 3 : low
        }
        let books = flags.map { flags in (0..<8).map { flags >> $0 & 1 == 1 ? bits.read(8) : nil } }
        passes = VorbisBits.width(flags.reduce(0, |))
        guard kind <= 2, start <= end, all.indices.contains(chooser), bits.left >= 0,
              books.joined().allSatisfy({ $0.map { all.indices.contains($0) && all[$0].hasValues } ?? true }) else { throw LoomAudioPayloadError.badFormat }
        let mostWidth = kind == 0 ? size : Int.max
        var table = [Int](repeating: -1, count: classes * 8)
        for c in 0..<classes {
            for p in 0..<8 {
                if let b = books[c][p], all[b].dimensions <= mostWidth {
                    table[c * 8 + p] = b
                }
            }
        }
        bookTable = table
        let step = all[chooser].dimensions
        classStep = step
        var choices = 1
        for _ in 0..<step where classes > 1 {
            choices *= classes
            guard choices <= all[chooser].entries else { throw LoomAudioPayloadError.badFormat }
        }
        self.choices = choices
        if classes > 1 && choices <= 8192 {
            var words = [UInt8](repeating: 0, count: choices * step)
            for value in 0..<choices {
                var v = value
                for offset in (0..<step).reversed() {
                    words[value * step + offset] = UInt8(v % classes)
                    v /= classes
                }
            }
            classWords = words
        } else {
            classWords = []
        }
    }

    func decode(_ bits: inout VorbisBits, books all: [VorbisBook], into planes: inout [[Float]], channels: [Int], isHeard: [Bool], count: Int,
                joined: inout [Float], kinds: inout [Int], entries: inout [Int]) {
        var heardCount = 0
        for channel in channels where isHeard[channel] { heardCount &+= 1 }
        guard heardCount > 0 else { return }
        if kind == 2 {
            let chCount = channels.count
            let total = count &* chCount
            if joined.count < total { joined = [Float](repeating: 0, count: total) }
            for i in 0..<total { joined[i] = 0 }
            readSingle(&bits, all, &joined, total, &kinds, &entries)
            if chCount == 2 {
                let c0 = channels[0], c1 = channels[1]
                var p0: [Float] = [], p1: [Float] = []
                swap(&p0, &planes[c0])
                swap(&p1, &planes[c1])
                var src = 0
                for i in 0..<count {
                    p0[i] = joined[src]
                    p1[i] = joined[src &+ 1]
                    src &+= 2
                }
                swap(&p0, &planes[c0])
                swap(&p1, &planes[c1])
            } else {
                for offset in 0..<chCount {
                    let ch = channels[offset]
                    var plane: [Float] = []
                    swap(&plane, &planes[ch])
                    var src = offset
                    for i in 0..<count {
                        plane[i] = joined[src]
                        src &+= chCount
                    }
                    swap(&plane, &planes[ch])
                }
            }
            return
        }
        var heard: [Int] = []
        heard.reserveCapacity(heardCount)
        for channel in channels where isHeard[channel] { heard.append(channel) }
        readMulti(&bits, all, &planes, heard, count, &kinds, &entries)
    }

    private func readSingle(_ bits: inout VorbisBits, _ all: [VorbisBook], _ plane: inout [Float], _ count: Int,
                            _ kinds: inout [Int], _ entries: inout [Int]) {
        let start = min(start, count), parts = (min(end, count) - start) / size
        guard parts > 0 else { return }
        let chooser = all[chooser], step = classStep
        if kinds.count < parts { kinds = [Int](repeating: 0, count: parts) }
        let hasWords = !classWords.isEmpty
        for pass in 0..<passes {
            var part = 0
            while part < parts {
                if pass == 0 {
                    guard var choice = chooser.decode(&bits), choice < choices else { return }
                    let limit = min(part &+ step, parts)
                    if classes <= 1 {
                        for place in part..<limit { kinds[place] = 0 }
                    } else if hasWords {
                        let base = choice &* step
                        for offset in 0..<(limit &- part) { kinds[part &+ offset] = Int(classWords[base &+ offset]) }
                    } else {
                        for place in (part..<(part &+ step)).reversed() {
                            if place < parts { kinds[place] = choice % classes }
                            choice /= classes
                        }
                    }
                }
                let limit = min(part &+ step, parts)
                var p = part
                while p < limit {
                    let bookIndex = bookTable[kinds[p] &* 8 &+ pass]
                    if bookIndex >= 0 {
                        guard add(&bits, all[bookIndex], to: &plane, at: start &+ p &* size, &entries) else { return }
                    }
                    p &+= 1
                }
                part = limit
            }
        }
    }

    private func readMulti(_ bits: inout VorbisBits, _ all: [VorbisBook], _ planes: inout [[Float]], _ channels: [Int], _ count: Int,
                           _ kinds: inout [Int], _ entries: inout [Int]) {
        let start = min(start, count), parts = (min(end, count) - start) / size
        guard parts > 0 else { return }
        let chooser = all[chooser], step = classStep, chCount = channels.count
        let neededKinds = chCount &* parts
        if kinds.count < neededKinds { kinds = [Int](repeating: 0, count: neededKinds) }
        let hasWords = !classWords.isEmpty
        for pass in 0..<passes {
            var part = 0
            while part < parts {
                let limit = min(part &+ step, parts)
                if pass == 0 {
                    for chIndex in 0..<chCount {
                        guard var choice = chooser.decode(&bits), choice < choices else { return }
                        let row = chIndex &* parts
                        if classes <= 1 {
                            for place in part..<limit { kinds[row &+ place] = 0 }
                        } else if hasWords {
                            let base = choice &* step
                            for offset in 0..<(limit &- part) { kinds[row &+ part &+ offset] = Int(classWords[base &+ offset]) }
                        } else {
                            for place in (part..<(part &+ step)).reversed() {
                                if place < parts { kinds[row &+ place] = choice % classes }
                                choice /= classes
                            }
                        }
                    }
                }
                var p = part
                while p < limit {
                    let at = start &+ p &* size
                    for chIndex in 0..<chCount {
                        let bookIndex = bookTable[kinds[chIndex &* parts &+ p] &* 8 &+ pass]
                        if bookIndex >= 0 {
                            let ch = channels[chIndex]
                            guard add(&bits, all[bookIndex], to: &planes[ch], at: at, &entries) else { return }
                        }
                    }
                    p &+= 1
                }
                part = limit
            }
        }
    }

    @inline(__always)
    private func add(_ bits: inout VorbisBits, _ book: VorbisBook, to plane: inout [Float], at start: Int, _ entries: inout [Int]) -> Bool {
        guard !book.isEmpty else { return false }
        let width = book.dimensions, end = start &+ size
        let values = book.values
        if kind == 0 {
            let step = size / width
            entries.removeAll(keepingCapacity: true)
            for _ in 0..<step {
                guard let entry = book.decodeNonEmpty(&bits) else { return false }
                entries.append(entry)
            }
            for offset in 0..<step {
                let base = entries[offset] &* width
                var dst = start &+ offset
                for index in 0..<width {
                    plane[dst] += values[base &+ index]
                    dst &+= step
                }
            }
            return true
        }
        var offset = start
        switch width {
        case 1:
            while offset < end {
                guard let entry = book.decodeNonEmpty(&bits) else { return false }
                plane[offset] += values[entry]
                offset &+= 1
            }
        case 2:
            while offset &+ 2 <= end {
                guard let entry = book.decodeNonEmpty(&bits) else { return false }
                let base = entry &* 2
                plane[offset] += values[base]
                plane[offset &+ 1] += values[base &+ 1]
                offset &+= 2
            }
        case 4:
            while offset &+ 4 <= end {
                guard let entry = book.decodeNonEmpty(&bits) else { return false }
                let base = entry &* 4
                plane[offset] += values[base]
                plane[offset &+ 1] += values[base &+ 1]
                plane[offset &+ 2] += values[base &+ 2]
                plane[offset &+ 3] += values[base &+ 3]
                offset &+= 4
            }
        case 8:
            while offset &+ 8 <= end {
                guard let entry = book.decodeNonEmpty(&bits) else { return false }
                let base = entry &* 8
                plane[offset] += values[base]
                plane[offset &+ 1] += values[base &+ 1]
                plane[offset &+ 2] += values[base &+ 2]
                plane[offset &+ 3] += values[base &+ 3]
                plane[offset &+ 4] += values[base &+ 4]
                plane[offset &+ 5] += values[base &+ 5]
                plane[offset &+ 6] += values[base &+ 6]
                plane[offset &+ 7] += values[base &+ 7]
                offset &+= 8
            }
        default:
            break
        }
        while offset < end {
            guard let entry = book.decodeNonEmpty(&bits) else { return false }
            let base = entry &* width
            let count = min(width, end &- offset)
            for index in 0..<count { plane[offset &+ index] += values[base &+ index] }
            offset &+= width
        }
        return true
    }
}
