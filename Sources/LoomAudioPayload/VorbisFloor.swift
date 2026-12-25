import Foundation

struct VorbisFloorScratch {
    var active = false
    var lines = [Int](repeating: 0, count: 65)
    var curve: [Float] = []
    var roots: [Double] = []
}

enum VorbisFloor {
    case curve(VorbisCurve)
    case lines(VorbisLines)

    init(_ bits: inout VorbisBits, books: [VorbisBook], sizes: [Int]) throws {
        switch bits.read(16) {
        case 0: self = .curve(try VorbisCurve(&bits, books: books, sizes: sizes))
        case 1: self = .lines(try VorbisLines(&bits, books: books))
        default: throw LoomAudioPayloadError.badFormat
        }
    }

    func decode(_ bits: inout VorbisBits, books: [VorbisBook], into scratch: inout VorbisFloorScratch) -> Bool {
        switch self {
        case .curve(let floor):
            scratch.active = floor.decode(&bits, books: books, into: &scratch.curve)
        case .lines(let floor):
            scratch.active = floor.decode(&bits, books: books, into: &scratch.lines)
        }
        return scratch.active
    }

    func apply(_ scratch: inout VorbisFloorScratch, to spectrum: inout [Float], count: Int) {
        switch self {
        case .curve(let floor): floor.apply(scratch.curve, roots: &scratch.roots, to: &spectrum, count: count)
        case .lines(let floor): floor.apply(scratch.lines, to: &spectrum, count: count)
        }
    }
}

struct VorbisCurve {
    private let order: Int
    private let amplitudeWidth: Int
    private let loudest: Int
    private let choices: [Int]
    private let maps: [(places: [UInt16], cosines: [SIMD8<Double>])]

    init(_ bits: inout VorbisBits, books: [VorbisBook], sizes: [Int]) throws {
        let rate: Int, mapSize: Int
        (order, rate, mapSize, amplitudeWidth, loudest) = (bits.read(8), bits.read(16), bits.read(16), bits.read(6), bits.read(8))
        choices = (0..<(bits.read(4) + 1)).map { _ in bits.read(8) }
        guard order > 0, rate > 0, mapSize > 0, (1...32).contains(amplitudeWidth), choices.allSatisfy({ books.indices.contains($0) && books[$0].hasValues }) else {
            throw LoomAudioPayloadError.badFormat
        }
        func bark(_ value: Double) -> Double { 13.1 * atan(0.00074 * value) + 2.24 * atan(0.0000000185 * value * value) + 0.0001 * value }
        let scale = Double(mapSize) / bark(Double(rate) / 2)
        maps = sizes.map { size in
            var places: [UInt16] = [], cosines: [SIMD8<Double>] = [], last = -1, count = 0
            places.reserveCapacity(size / 2)
            for index in 0..<(size / 2) {
                let place = min(mapSize - 1, Int(bark(Double(rate) * Double(index) / Double(size)) * scale))
                if place != last {
                    if count.isMultiple(of: 8) { cosines.append(.zero) }
                    cosines[count / 8][count % 8] = cos(Double.pi * Double(place) / Double(mapSize))
                    (last, count) = (place, count + 1)
                }
                places.append(UInt16(count - 1))
            }
            return (places, cosines)
        }
    }

    func decode(_ bits: inout VorbisBits, books: [VorbisBook], into shape: inout [Float]) -> Bool {
        let amplitude = bits.read(amplitudeWidth)
        guard amplitude > 0, bits.left >= 0 else { return false }
        let choice = bits.read(VorbisBits.width(choices.count))
        guard choices.indices.contains(choice) else { return false }
        let book = books[choices[choice]]
        shape.removeAll(keepingCapacity: true)
        shape.append(Float(amplitude) * Float(loudest) / Float(1 << amplitudeWidth - 1))
        var last: Float = 0
        while shape.count <= order {
            guard let entry = book.decode(&bits) else { return false }
            let start = entry * book.dimensions
            let end = start + min(book.dimensions, order + 1 - shape.count)
            for index in start..<end { shape.append(book.values[index] + last) }
            last = shape[shape.count - 1]
        }
        return true
    }

    func apply(_ shape: [Float], roots: inout [Double], to spectrum: inout [Float], count: Int) {
        guard let map = maps.first(where: { $0.places.count == count }) else { return }
        roots.removeAll(keepingCapacity: true)
        for index in 1..<shape.count { roots.append(cos(Double(shape[index]))) }
        let gains = gains(at: map.cosines, roots, amplitude: Double(shape[0]))
        let places = map.places
        for index in 0..<count { spectrum[index] *= gains[Int(places[index])] }
    }

    private func gains(at cosines: [SIMD8<Double>], _ roots: [Double], amplitude: Double) -> [Float] {
        var gains = [Float](repeating: 0, count: cosines.count * 8)
        var out = 0
        let loudestDouble = Double(loudest)
        for places in cosines {
            var parts = (SIMD8<Double>(repeating: 0.25), SIMD8<Double>(repeating: 0.25))
            var index = 0
            while index < order - 1 {
                let even = roots[index] - places, odd = roots[index &+ 1] - places
                parts = (parts.0 * even * even * 4, parts.1 * odd * odd * 4)
                index &+= 2
            }
            if order.isMultiple(of: 2) {
                parts = (parts.0 * (1 + places) * 2, parts.1 * (1 - places) * 2)
            } else {
                let even = roots[order - 1] - places
                parts = (parts.0 * even * even * 4, parts.1 * (1 - places * places) * 4)
            }
            let levels = amplitude / (parts.0 + parts.1).squareRoot() - loudestDouble
            for lane in 0..<8 {
                gains[out &+ lane] = Float(exp(0.11512925 * levels[lane]))
            }
            out &+= 8
        }
        return gains
    }
}

struct VorbisLines {
    private struct Group {
        let count: Int
        let width: Int
        let master: Int
        let books: [Int]
    }

    private static let mostPoints = 65
    private static let ranges = [256, 128, 86, 64]
    private static let levels = (0..<256).map { Float(pow(10, (Double($0) - 255) * 140 / 256 / 20)) }

    private let parts: [Group]
    private let step: Int
    private let range: Int
    private let rangeWidth: Int
    private let points: [Int]
    private let order: [Int]
    private let neighbors: [(low: Int, high: Int)]

    init(_ bits: inout VorbisBits, books: [VorbisBook]) throws {
        let kinds = (0..<bits.read(5)).map { _ in bits.read(4) }
        var groups: [Group] = []
        for _ in 0..<((kinds.max() ?? -1) + 1) {
            let count = bits.read(3) + 1, width = bits.read(2), master = width > 0 ? bits.read(8) : 0
            let choices = (0..<(1 << width)).map { _ -> Int in
                let book = bits.read(8)
                return book > 0 ? book - 1 : -1
            }
            guard width == 0 || books.indices.contains(master), choices.allSatisfy({ $0 < 0 || books.indices.contains($0) }) else { throw LoomAudioPayloadError.badFormat }
            groups.append(Group(count: count, width: width, master: master, books: choices))
        }
        parts = kinds.map { groups[$0] }
        step = bits.read(2) + 1
        range = Self.ranges[step - 1]
        rangeWidth = VorbisBits.width(range - 1)
        let width = bits.read(4)
        var points = [0, 1 << width]
        for part in parts { for _ in 0..<part.count { points.append(bits.read(width)) } }
        guard points.count <= Self.mostPoints, Set(points).count == points.count, bits.left >= 0 else { throw LoomAudioPayloadError.badFormat }
        self.points = points
        order = points.indices.sorted { points[$0] < points[$1] }
        neighbors = points.indices.map { index in
            let earlier = points.indices.prefix(index)
            return (earlier.filter { points[$0] < points[index] }.max { points[$0] < points[$1] } ?? 0,
                    earlier.filter { points[$0] > points[index] }.min { points[$0] < points[$1] } ?? 0)
        }
    }

    func decode(_ bits: inout VorbisBits, books: [VorbisBook], into values: inout [Int]) -> Bool {
        guard bits.flag() else { return false }
        values[0] = bits.read(rangeWidth)
        values[1] = bits.read(rangeWidth)
        var count = 2
        for part in parts {
            var choice = 0
            let mask = (1 << part.width) - 1
            if part.width > 0 {
                guard let entry = books[part.master].decode(&bits) else { return false }
                choice = entry
            }
            for _ in 0..<part.count {
                let book = part.books[choice & mask]
                choice >>= part.width
                if book < 0 {
                    values[count] = 0
                } else {
                    guard let height = books[book].decode(&bits) else { return false }
                    values[count] = height
                }
                count &+= 1
            }
        }
        guard bits.left >= 0 else { return false }
        var usedLow: UInt64 = 3
        var usedHigh = false
        for index in 2..<count {
            let pair = neighbors[index]
            let low = pair.low, high = pair.high, change = values[index]
            let expected = Self.height(points[low], values[low], points[high], values[high], at: points[index])
            if change <= 0 {
                values[index] = expected
                continue
            }
            if low < 64 { usedLow |= UInt64(1) &<< UInt64(low) } else { usedHigh = true }
            if high < 64 { usedLow |= UInt64(1) &<< UInt64(high) } else { usedHigh = true }
            if index < 64 { usedLow |= UInt64(1) &<< UInt64(index) } else { usedHigh = true }
            let above = range &- expected, room = 2 &* min(above, expected)
            let updated: Int
            if change >= room {
                updated = above > expected ? change : range &- 1 &- change
            } else {
                updated = change & 1 == 0 ? expected &+ (change >> 1) : expected &- ((change &+ 1) >> 1)
            }
            values[index] = updated & 0x7fff
        }
        for index in 0..<count {
            let isUsed = index < 64 ? ((usedLow &>> UInt64(index)) & 1 != 0) : usedHigh
            values[index] = isUsed ? min(values[index] &* step, 255) : -1
        }
        return true
    }

    @inline(__always)
    private static func height(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int, at x: Int) -> Int {
        let rise = abs(y1 &- y0) &* (x &- x0) / (x1 &- x0)
        return y1 < y0 ? y0 &- rise : y0 &+ rise
    }

    func apply(_ shape: [Int], to spectrum: inout [Float], count: Int) {
        let levels = Self.levels
        let order = order
        let points = points
        var x = 0, y = shape[0]
        for orderIndex in 1..<order.count {
            let index = order[orderIndex]
            let height = shape[index]
            guard height >= 0 else { continue }
            let next = points[index], limit = min(next, max(x, count))
            if height == y {
                let gain = levels[y]
                var place = x
                while place < limit {
                    spectrum[place] *= gain
                    place &+= 1
                }
                x = next
                continue
            }
            let width = next &- x, diff = height &- y
            let base = diff / width
            let turn = height < y ? base &- 1 : base &+ 1
            let rest = abs(diff) &- abs(base) &* width
            var level = y, error = 0
            var place = x
            while place < limit {
                spectrum[place] *= levels[level]
                error &+= rest
                if error >= width {
                    error &-= width
                    level &+= turn
                } else {
                    level &+= base
                }
                place &+= 1
            }
            (x, y) = (next, height)
        }
        let tail = levels[y]
        var place = x
        while place < count {
            spectrum[place] *= tail
            place &+= 1
        }
    }
}
