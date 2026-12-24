import Foundation
import LoomCore
import LoomSIMD

public enum AsciiNodeStyle: UInt8, CaseIterable {
    case standard = 0, water = 1, grass = 2, glow = 3, plain = 4, hero = 5, heroDetail = 6, standardDetail = 7

    public static let names: [String: AsciiNodeStyle] = ["standard": .standard, "none": .standard, "water": .water, "grass": .grass, "foliage": .grass, "glow": .glow, "plain": .plain, "hero": .hero]

    static func parse(_ v: Value?) -> UInt8 {
        guard let s = v?.asString else { return 0 }
        return names[s]?.rawValue ?? 0
    }
}

enum AsciiColor {
    static let byteUnit: [Float] = (0..<256).map { Float($0) / 255 }
    static let lumaR: [Float] = (0..<256).map { Float($0) / 255 * 0.2126 }
    static let lumaG: [Float] = (0..<256).map { Float($0) / 255 * 0.7152 }
    static let lumaB: [Float] = (0..<256).map { Float($0) / 255 * 0.0722 }

    private struct DisplayByteTable {
        static let bucketCount = 4096
        let threshBits: [UInt32]
        let bucketLo: [UInt8]
        let bucketHi: [UInt8]

        init() {
            let oneBits = Float(1).bitPattern
            var thresholds = [UInt32](repeating: 0, count: 255)
            for k in 0..<255 {
                var lo: UInt32 = 0, hi: UInt32 = oneBits
                while lo < hi {
                    let mid = lo + ((hi - lo) >> 1)
                    if AsciiColor.byte(pow(Float(bitPattern: mid), 1 / 2.2)) > UInt8(k) {
                        hi = mid
                    } else {
                        lo = mid + 1
                    }
                }
                thresholds[k] = lo
            }
            var loTable = [UInt8](repeating: 0, count: Self.bucketCount)
            var hiTable = [UInt8](repeating: 0, count: Self.bucketCount)
            for b in 0..<Self.bucketCount {
                loTable[b] = AsciiColor.byte(pow(Float(b) / Float(Self.bucketCount), 1 / 2.2))
                hiTable[b] = AsciiColor.byte(pow(Float(b + 1) / Float(Self.bucketCount), 1 / 2.2))
            }
            threshBits = thresholds
            bucketLo = loTable
            bucketHi = hiTable
        }

        @inline(__always)
        func lookup(_ value: Float) -> UInt8 {
            if !(value > 0) { return 0 }
            if value >= 1 { return 255 }
            let idx = Int(value * 4096)
            let lo = bucketLo[idx], hi = bucketHi[idx]
            if lo == hi { return lo }
            let bits = value.bitPattern
            if hi == lo &+ 1 { return bits < threshBits[Int(lo)] ? lo : hi }
            var a = Int(lo), b = Int(hi)
            while a < b {
                let mid = (a + b) >> 1
                if bits < threshBits[mid] { b = mid } else { a = mid + 1 }
            }
            return UInt8(a)
        }
    }

    private static let displayTable = DisplayByteTable()

    @inline(__always)
    static func displayByte(_ value: Float) -> UInt8 { displayTable.lookup(value) }

    @inline(__always)
    static func byte(_ value: Float) -> UInt8 {
        UInt8(truncatingIfNeeded: ((value > 0 ? min(value, 1) : 0) * 255 + 0x1p23).bitPattern)
    }

    @inline(__always)
    static func linear(_ c: Float) -> Float { c > 0 ? pow(c, 2.2) : 0 }

    @inline(__always)
    static func linear(_ rgb: F3) -> F3 {
        if rgb.x == rgb.y && rgb.y == rgb.z {
            return F3(repeating: linear(rgb.x))
        }
        return F3(linear(rgb.x), linear(rgb.y), linear(rgb.z))
    }

    static func oklab(_ rgb: F3) -> F3 { fromLinear(linear(rgb)) }

    @inline(__always)
    static func fromLinearL(_ rgb: F3) -> Float {
        if rgb == .zero { return 0 }
        let r = rgb.x, g = rgb.y, b = rgb.z
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        return 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s
    }

    @inline(__always)
    static func fromLinear(_ rgb: F3) -> F3 {
        if rgb == .zero { return .zero }
        let r = rgb.x, g = rgb.y, b = rgb.z
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        return F3(0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
                  1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
                  0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s)
    }
}
