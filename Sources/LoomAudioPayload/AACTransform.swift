import Foundation

struct AACTransform {
    private struct Points {
        var real = SIMD4<Float>()
        var imaginary = SIMD4<Float>()

        init(_ real: SIMD4<Float>, _ imaginary: SIMD4<Float>) { (self.real, self.imaginary) = (real, imaginary) }

        init(_ angles: [Double], scale: Double = 1) {
            for (lane, angle) in angles.enumerated() { (real[lane], imaginary[lane]) = (Float(cos(angle) * scale), Float(sin(angle) * scale)) }
        }

        @inline(__always)
        func turned(by other: Points) -> Points {
            Points(real * other.real - imaginary * other.imaginary, real * other.imaginary + imaginary * other.real)
        }

        @inline(__always)
        static func + (left: Points, right: Points) -> Points { Points(left.real + right.real, left.imaginary + right.imaginary) }

        @inline(__always)
        static func - (left: Points, right: Points) -> Points { Points(left.real - right.real, left.imaginary - right.imaginary) }
    }

    static let long = AACTransform(size: 1024, divisor: 1024 * 32768)
    static let short = AACTransform(size: 128, divisor: 128 * 32768)
    private static let cacheLock = NSLock()
    private static var vorbisCache: [Int: AACTransform] = [:]

    static func vorbis(size: Int) -> AACTransform {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let existing = vorbisCache[size] { return existing }
        let made = AACTransform(size: size, divisor: 1)
        vorbisCache[size] = made
        return made
    }

    private let twiddles: [Points]
    private let first: (Points, Points)
    private let roots: [Points]
    private let order: [Int]
    private var points: [Points]

    init(size: Int, divisor: Double) {
        let quarter = size / 2, count = quarter / 4, scale = 1 / divisor.squareRoot()
        func root(_ index: Int) -> Double { 2 * Double.pi * Double(index) / Double(quarter) }
        twiddles = (0..<count).map { place in
            Points((0..<4).map { Double.pi / Double(size) * (Double(place * 4 + $0) + 0.125) }, scale: scale)
        }
        first = (Points([Double](repeating: root(0), count: 4)), Points([Double](repeating: root(count), count: 4)))
        var roots: [Points] = [], span = 1
        while span < count {
            roots += (0..<span).map { place in Points((0..<4).map { root((place * 4 + $0) * (count / 2 / span)) }) }
            span *= 2
        }
        self.roots = roots
        let width = count.trailingZeroBitCount
        order = (0..<count).map { index in (0..<width).reduce(0) { $0 | (index >> $1 & 1) << (width - 1 - $1) } }
        points = [Points](repeating: Points(.zero, .zero), count: count)
    }

    mutating func inverse(_ spectrum: [SIMD4<Float>], at start: Int, into output: inout [SIMD4<Float>]) {
        fold(spectrum, start)
        combine()
        let count = points.count, half = count / 2, signs = SIMD4<Float>(1, -1, 1, -1)
        for index in 0..<count { points[index] = points[index].turned(by: twiddles[index]) }
        for index in 0..<half {
            let inner = points[half + index], mirrored = points[half - 1 - index], outer = points[index], last = points[count - 1 - index]
            func write(_ even: SIMD4<Float>, _ odd: SIMD4<Float>, _ signs: SIMD4<Float>, _ part: Int) {
                output[part * count + 2 * index] = SIMD4(even[0], odd[3], even[1], odd[2]) * signs
                output[part * count + 2 * index + 1] = SIMD4(even[2], odd[1], even[3], odd[0]) * signs
            }
            write(inner.imaginary, mirrored.real, signs, 0)
            write(outer.real, last.imaginary, signs, 1)
            write(inner.real, mirrored.imaginary, signs, 2)
            write(outer.imaginary, last.real, signs * -1, 3)
        }
    }

    private mutating func fold(_ spectrum: [SIMD4<Float>], _ start: Int) {
        let count = points.count, part = count / 4, last = start + 2 * count - 1
        @inline(__always)
        func point(_ index: Int) -> Points {
            let low = (spectrum[start + 2 * index], spectrum[start + 2 * index + 1]), high = (spectrum[last - 2 * index], spectrum[last - 1 - 2 * index])
            return Points(SIMD4(high.0[3], high.0[1], high.1[3], high.1[1]), SIMD4(low.0[0], low.0[2], low.1[0], low.1[2])).turned(by: twiddles[index])
        }
        for index in 0..<part {
            let even = point(index), odd = point(2 * part + index).turned(by: first.0), later = point(part + index), latest = point(3 * part + index).turned(by: first.0)
            let sums = (even + odd, (later + latest).turned(by: first.0)), differences = (even - odd, (later - latest).turned(by: first.1))
            let columns = (sums.0 + sums.1, differences.0 + differences.1, sums.0 - sums.1, differences.0 - differences.1)
            for lane in 0..<4 {
                points[order[4 * index + lane]] = Points(SIMD4(columns.0.real[lane], columns.1.real[lane], columns.2.real[lane], columns.3.real[lane]),
                                                         SIMD4(columns.0.imaginary[lane], columns.1.imaginary[lane], columns.2.imaginary[lane], columns.3.imaginary[lane]))
            }
        }
    }

    private mutating func combine() {
        var span = 1
        while span < points.count {
            for start in stride(from: 0, to: points.count, by: 2 * span) {
                for index in 0..<span {
                    let low = points[start + index], high = points[start + index + span].turned(by: roots[span - 1 + index])
                    points[start + index] = low + high
                    points[start + index + span] = low - high
                }
            }
            span *= 2
        }
    }
}

struct AACWindowShape {
    let rise: [SIMD4<Float>]
    let fall: [SIMD4<Float>]

    private init(_ values: [Float]) {
        rise = Self.lanes(values)
        fall = Self.lanes(values.reversed())
    }

    static let long = [AACWindowShape(sine(1024)), AACWindowShape(kaiser(1024, 4))]
    static let short = [AACWindowShape(sine(128)), AACWindowShape(kaiser(128, 6))]

    private static func lanes(_ values: [Float]) -> [SIMD4<Float>] {
        stride(from: 0, to: values.count, by: 4).map { SIMD4(values[$0], values[$0 + 1], values[$0 + 2], values[$0 + 3]) }
    }

    private static func sine(_ size: Int) -> [Float] {
        (0..<size).map { Float(sin(Double.pi / Double(2 * size) * (Double($0) + 0.5))) }
    }

    private static func kaiser(_ size: Int, _ alpha: Double) -> [Float] {
        let weights = (0...size).map { index in
            let offset = 2 * Double(index) / Double(size) - 1
            return bessel(Double.pi * alpha * (1 - offset * offset).squareRoot())
        }
        let total = weights.reduce(0, +)
        var sum = 0.0
        return weights.dropLast().map { weight in
            sum += weight
            return Float((sum / total).squareRoot())
        }
    }

    private static func bessel(_ value: Double) -> Double {
        var term = 1.0, sum = 1.0, index = 1.0
        while term > sum * 1e-17 {
            term *= (value / 2 / index) * (value / 2 / index)
            sum += term
            index += 1
        }
        return sum
    }
}
