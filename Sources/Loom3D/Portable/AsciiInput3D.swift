import Foundation
import LoomSIMD

struct AsciiInput3D {
    var width: Int
    var height: Int
    var cols: Int
    var rows: Int
    var pixels: [UInt8]
    var depth: [Float]
    var info: [SIMD4<UInt8>]
    var config: Ascii3DConfig
    var cellWidth: Int = 6
    var cellHeight: Int = 10
    var time: Float = 0
    var background: UInt32 = 0
    var fogColor: UInt32 = 0
    var sets: [F4] = [F4(1, 0, 0, 1)]
    var tints: [F4] = [.zero]
    var fineLevel: Int = 1
    var fineRects: [F4] = []
}

struct AsciiCell3D {
    private let foreground: SIMD4<UInt8>
    private let background: SIMD4<UInt8>

    init(ink: F3, paper: F3, glyph: Int, mode: Float) {
        foreground = SIMD4(AsciiColor.byte(ink.x), AsciiColor.byte(ink.y), AsciiColor.byte(ink.z), UInt8(clamping: glyph))
        background = SIMD4(AsciiColor.byte(paper.x), AsciiColor.byte(paper.y), AsciiColor.byte(paper.z), mode > 0.75 ? 2 : mode > 0.25 ? 1 : 0)
    }

    @inline(__always)
    init(linearInk: F3, linearPaper: F3, glyph: Int, mode: Float) {
        foreground = SIMD4(AsciiColor.displayByte(linearInk.x), AsciiColor.displayByte(linearInk.y), AsciiColor.displayByte(linearInk.z), UInt8(clamping: glyph))
        background = SIMD4(AsciiColor.displayByte(linearPaper.x), AsciiColor.displayByte(linearPaper.y), AsciiColor.displayByte(linearPaper.z), mode > 0.75 ? 2 : mode > 0.25 ? 1 : 0)
    }

    @inline(__always)
    var ink: F3 {
        let u = AsciiColor.byteUnit
        return F3(u[Int(foreground.x)], u[Int(foreground.y)], u[Int(foreground.z)])
    }

    @inline(__always)
    var paper: F3 {
        let u = AsciiColor.byteUnit
        return F3(u[Int(background.x)], u[Int(background.y)], u[Int(background.z)])
    }

    @inline(__always)
    var inkF4: F4 {
        let u = AsciiColor.byteUnit
        return F4(u[Int(foreground.x)], u[Int(foreground.y)], u[Int(foreground.z)], 0)
    }

    @inline(__always)
    var paperF4: F4 {
        let u = AsciiColor.byteUnit
        return F4(u[Int(background.x)], u[Int(background.y)], u[Int(background.z)], 0)
    }

    @inline(__always)
    var inkWord: UInt32 {
        UInt32(foreground.x) | (UInt32(foreground.y) << 8) | (UInt32(foreground.z) << 16) | 0xFF00_0000
    }

    @inline(__always)
    var paperWord: UInt32 {
        UInt32(background.x) | (UInt32(background.y) << 8) | (UInt32(background.z) << 16) | 0xFF00_0000
    }

    @inline(__always)
    var glyph: Int { Int(foreground.w) }
    @inline(__always)
    var mode: Float { Float(background.w) * 0.5 }
    @inline(__always)
    var modeCode: UInt8 { background.w }
}
