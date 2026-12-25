import Foundation

private enum VorbisWindows {
    private static let lock = NSLock()
    private static var cache: [Int: (rising: [SIMD4<Float>], falling: [SIMD4<Float>])] = [:]

    static func pair(for size: Int) -> (rising: [SIMD4<Float>], falling: [SIMD4<Float>]) {
        lock.lock()
        defer { lock.unlock() }
        if let existing = cache[size] { return existing }
        let count = size / 8
        let rising: [SIMD4<Float>] = (0..<count).map { place in
            SIMD4((0..<4).map { lane in
                let turn = sin(Double.pi * (Double(place * 4 + lane) + 0.5) / Double(size))
                return Float(sin(Double.pi / 2 * turn * turn))
            })
        }
        let falling: [SIMD4<Float>] = (0..<count).map { index in
            let w = rising[count - 1 - index]
            return SIMD4(w[3], w[2], w[1], w[0])
        }
        let pair = (rising, falling)
        cache[size] = pair
        return pair
    }
}

struct VorbisHeader {
    static let magic = [1] + Array("vorbis".utf8)

    let channels: Int
    let rate: Int
    let sizes: [Int]

    init(_ bytes: [UInt8], _ packet: Range<Int>) throws {
        var bits = try Self.open(bytes, packet, kind: 1)
        guard bits.read(32) == 0 else { throw LoomAudioPayloadError.unsupportedVersion }
        (channels, rate) = (bits.read(8), bits.read(32))
        bits.skip(96)
        sizes = [1 << bits.read(4), 1 << bits.read(4)]
        guard channels > 0, rate > 0, sizes[0] >= 64, sizes[0] <= sizes[1], sizes[1] <= 8192, bits.flag() else { throw LoomAudioPayloadError.badFormat }
    }

    static func open(_ bytes: [UInt8], _ packet: Range<Int>, kind: UInt8) throws -> VorbisBits {
        guard packet.count >= magic.count, bytes[packet.lowerBound] == kind, bytes[packet].dropFirst().starts(with: magic.dropFirst()) else { throw LoomAudioPayloadError.badFormat }
        return VorbisBits(bytes, (packet.lowerBound + magic.count)..<packet.upperBound)
    }
}

struct VorbisMapping {
    private static let mostCouples = 8

    let couples: [(magnitude: Int, angle: Int)]
    let floors: [Int]
    let groups: [(channels: [Int], residue: Int)]

    init(_ bits: inout VorbisBits, channels: Int, floors floorCount: Int, residues residueCount: Int) throws {
        guard bits.read(16) == 0 else { throw LoomAudioPayloadError.badFormat }
        let groupCount = bits.flag() ? bits.read(4) + 1 : 1, width = VorbisBits.width(channels - 1)
        couples = (0..<(bits.flag() ? bits.read(8) + 1 : 0)).map { _ in (bits.read(width), bits.read(width)) }
        guard couples.count <= Self.mostCouples, couples.allSatisfy({ $0 != $1 && $0 < channels && $1 < channels }), bits.read(2) == 0 else { throw LoomAudioPayloadError.badFormat }
        let owners = (0..<channels).map { _ in groupCount > 1 ? bits.read(4) : 0 }
        let parts = (0..<groupCount).map { _ -> (floor: Int, residue: Int) in
            bits.skip(8)
            return (bits.read(8), bits.read(8))
        }
        guard owners.allSatisfy({ $0 < groupCount }), parts.allSatisfy({ $0.floor < floorCount && $0.residue < residueCount }), bits.left >= 0 else {
            throw LoomAudioPayloadError.badFormat
        }
        floors = owners.map { parts[$0].floor }
        groups = parts.enumerated().map { index, part in (owners.indices.filter { owners[$0] == index }, part.residue) }
    }
}

struct VorbisDecoder {
    let header: VorbisHeader
    private let books: [VorbisBook]
    private let floors: [VorbisFloor]
    private let residues: [VorbisResidue]
    private let mappings: [VorbisMapping]
    private let modes: [(isLong: Bool, mapping: Int)]
    private let modeWidth: Int
    private let windows: [(rising: [SIMD4<Float>], falling: [SIMD4<Float>])]
    private var transforms: [AACTransform]
    private var spectra: [[Float]]
    private var lanes: [SIMD4<Float>]
    private var wave: [SIMD4<Float>]
    private var tails: [[SIMD4<Float>]]
    private var tailCounts: [Int]
    private var floorScratch: [VorbisFloorScratch]
    private var heard: [Bool]
    private var residueJoined: [Float]
    private var residueKinds: [Int]
    private var residueEntries: [Int]

    init(_ header: VorbisHeader, _ bytes: [UInt8], setup: Range<Int>) throws {
        var bits = try VorbisHeader.open(bytes, setup, kind: 5), room = VorbisBook.room()
        let bookCount = bits.read(8) + 1
        var books: [VorbisBook] = []
        books.reserveCapacity(bookCount)
        for _ in 0..<bookCount { books.append(try VorbisBook(&bits, room: &room)) }
        for _ in 0..<(bits.read(6) + 1) { guard bits.read(16) == 0 else { throw LoomAudioPayloadError.badFormat } }
        let floors = try (0..<(bits.read(6) + 1)).map { _ in try VorbisFloor(&bits, books: books, sizes: header.sizes) }
        let residues = try (0..<(bits.read(6) + 1)).map { _ in try VorbisResidue(&bits, books: books) }
        let mappings = try (0..<(bits.read(6) + 1)).map { _ in try VorbisMapping(&bits, channels: header.channels, floors: floors.count, residues: residues.count) }
        modes = try (0..<(bits.read(6) + 1)).map { _ in
            let isLong = bits.flag(), isPlain = bits.read(32) == 0, mapping = bits.read(8)
            guard isPlain, mapping < mappings.count else { throw LoomAudioPayloadError.badFormat }
            return (isLong, mapping)
        }
        guard bits.flag(), bits.left >= 0 else { throw LoomAudioPayloadError.badFormat }
        (self.header, self.books, self.floors, self.residues, self.mappings) = (header, books, floors, residues, mappings)
        modeWidth = VorbisBits.width(modes.count - 1)
        windows = header.sizes.map(VorbisWindows.pair(for:))
        transforms = header.sizes.map { AACTransform.vorbis(size: $0 / 2) }
        let maxHalf = header.sizes[1] / 2
        spectra = [[Float]](repeating: [Float](repeating: 0, count: maxHalf), count: header.channels)
        lanes = [SIMD4<Float>](repeating: .zero, count: header.sizes[1] / 8)
        wave = [SIMD4<Float>](repeating: .zero, count: header.sizes[1] / 4)
        tails = [[SIMD4<Float>]](repeating: [SIMD4<Float>](repeating: .zero, count: header.sizes[1] / 8), count: header.channels)
        tailCounts = [Int](repeating: 0, count: header.channels)
        floorScratch = [VorbisFloorScratch](repeating: VorbisFloorScratch(), count: header.channels)
        heard = [Bool](repeating: false, count: header.channels)
        residueJoined = [Float](repeating: 0, count: maxHalf * header.channels)
        residueKinds = []
        residueEntries = []
    }

    func size(_ bytes: [UInt8], _ packet: Range<Int>) throws -> Int {
        var bits = VorbisBits(bytes, packet)
        return header.sizes[try mode(&bits).isLong ? 1 : 0]
    }

    @inline(__always)
    private func mode(_ bits: inout VorbisBits) throws -> (isLong: Bool, mapping: Int) {
        let isSound = !bits.flag(), index = bits.read(modeWidth)
        guard isSound, modes.indices.contains(index), bits.left >= 0 else { throw LoomAudioPayloadError.badFormat }
        return modes[index]
    }

    mutating func decode(_ bytes: [UInt8], _ packet: Range<Int>, into planes: inout [[Float]]) throws {
        var bits = VorbisBits(bytes, packet)
        let mode = try mode(&bits), mapping = mappings[mode.mapping], kind = mode.isLong ? 1 : 0, count = header.sizes[kind] / 2
        if mode.isLong { bits.skip(2) }
        let channelCount = header.channels
        for channel in 0..<channelCount {
            heard[channel] = floors[mapping.floors[channel]].decode(&bits, books: books, into: &floorScratch[channel])
        }
        for (magnitude, angle) in mapping.couples where heard[magnitude] || heard[angle] {
            (heard[magnitude], heard[angle]) = (true, true)
        }
        for channel in 0..<channelCount where heard[channel] {
            var spectrum: [Float] = []
            swap(&spectrum, &spectra[channel])
            for index in 0..<count { spectrum[index] = 0 }
            swap(&spectrum, &spectra[channel])
        }
        for (channels, residue) in mapping.groups {
            residues[residue].decode(&bits, books: books, into: &spectra, channels: channels, isHeard: heard, count: count,
                                     joined: &residueJoined, kinds: &residueKinds, entries: &residueEntries)
        }
        for (magnitude, angle) in mapping.couples.reversed() {
            if heard[magnitude] || heard[angle] { separate(magnitude, angle, count) }
        }
        let laneCount = count >> 2
        for channel in 0..<channelCount {
            if floorScratch[channel].active {
                floors[mapping.floors[channel]].apply(&floorScratch[channel], to: &spectra[channel], count: count)
                let spectrum = spectra[channel]
                for index in 0..<laneCount {
                    let base = index &<< 2
                    lanes[index] = SIMD4(spectrum[base], spectrum[base &+ 1], spectrum[base &+ 2], spectrum[base &+ 3])
                }
                transforms[kind].inverse(lanes, at: 0, into: &wave)
            } else {
                for index in 0..<(count >> 1) { wave[index] = .zero }
            }
            join(channel, count >> 2, into: &planes[channel])
        }
    }

    private mutating func separate(_ magnitude: Int, _ angle: Int, _ count: Int) {
        var left: [Float] = [], right: [Float] = []
        swap(&left, &spectra[magnitude])
        swap(&right, &spectra[angle])
        var index = 0
        let zero = SIMD4<Float>.zero
        while index &+ 4 <= count {
            let first = SIMD4(left[index], left[index &+ 1], left[index &+ 2], left[index &+ 3])
            let second = SIMD4(right[index], right[index &+ 1], right[index &+ 2], right[index &+ 3])
            let diff = first - second
            let sum = first + second
            let other = sum.replacing(with: diff, where: (first .> zero) .== (second .> zero))
            let posSecond = second .> zero
            let outLeft = other.replacing(with: first, where: posSecond)
            let outRight = first.replacing(with: other, where: posSecond)
            left[index] = outLeft[0]
            left[index &+ 1] = outLeft[1]
            left[index &+ 2] = outLeft[2]
            left[index &+ 3] = outLeft[3]
            right[index] = outRight[0]
            right[index &+ 1] = outRight[1]
            right[index &+ 2] = outRight[2]
            right[index &+ 3] = outRight[3]
            index &+= 4
        }
        swap(&left, &spectra[magnitude])
        swap(&right, &spectra[angle])
    }

    private mutating func join(_ channel: Int, _ half: Int, into plane: inout [Float]) {
        let last = tailCounts[channel]
        if last > 0 {
            let shared = min(last, half), before = (last &- shared) >> 1, skipped = (half &- shared) >> 1
            let pair = windows[shared == header.sizes[0] >> 3 ? 0 : 1]
            let rising = pair.rising, falling = pair.falling
            let tail = tails[channel]
            let afterStart = skipped &+ shared
            let totalVecs = before &+ shared &+ (half &- afterStart)
            var out = plane.count
            plane.append(contentsOf: repeatElement(0, count: totalVecs &<< 2))
            for index in 0..<before {
                let v = tail[index]
                plane[out] = v[0]; plane[out &+ 1] = v[1]; plane[out &+ 2] = v[2]; plane[out &+ 3] = v[3]
                out &+= 4
            }
            for index in 0..<shared {
                let v = tail[before &+ index] * falling[index] + wave[skipped &+ index] * rising[index]
                plane[out] = v[0]; plane[out &+ 1] = v[1]; plane[out &+ 2] = v[2]; plane[out &+ 3] = v[3]
                out &+= 4
            }
            for index in afterStart..<half {
                let v = wave[index]
                plane[out] = v[0]; plane[out &+ 1] = v[1]; plane[out &+ 2] = v[2]; plane[out &+ 3] = v[3]
                out &+= 4
            }
        }
        var tailBuf: [SIMD4<Float>] = []
        swap(&tailBuf, &tails[channel])
        for index in 0..<half { tailBuf[index] = wave[half &+ index] }
        swap(&tailBuf, &tails[channel])
        tailCounts[channel] = half
    }
}

extension SoundTrack {
    init(vorbis file: OggFile, limits: LoomAudioLimits) throws {
        guard file.packets.count > 3 else { throw LoomAudioPayloadError.truncated }
        let header = try VorbisHeader(file.bytes, file.packets[0])
        _ = try VorbisHeader.open(file.bytes, file.packets[1], kind: 3)
        let decoder = try VorbisDecoder(header, file.bytes, setup: file.packets[2])
        let marks = file.marks.filter { $0.packets > 3 }, longest = limits.maxFrames(sampleRate: header.rate)
        var last = 0, count = 0, start = 0
        for index in 3..<file.packets.count {
            let size = try decoder.size(file.bytes, file.packets[index])
            count += last == 0 ? 0 : (last + size) / 4
            last = size
            guard count / 2 <= longest else { throw LoomAudioPayloadError.limitExceeded }
            if let first = marks.first, first.packets == index + 1, !first.isLast { start = first.granule - count }
        }
        self.init(codec: .vorbis(decoder), packets: Array(file.packets[3...]), end: count)
        guard let final = marks.last, final.granule < 1 << 48 else { return }
        skipped = max(0, -start)
        if final.isLast { end = min(count, skipped + final.granule - max(0, start)) }
    }
}
