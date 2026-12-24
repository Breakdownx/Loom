import Foundation
@testable import Loom3D
import LoomSIMD
import XCTest

final class AsciiFastPathTests: XCTestCase {
    private struct Generator {
        var state: UInt64

        mutating func below(_ count: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 33) % UInt64(count))
        }

        mutating func unit() -> Float { Float(below(4096)) / 4095 }
        mutating func byte() -> UInt8 { UInt8(below(256)) }
    }

    private func frame(_ random: inout Generator, cols: Int, rows: Int, width: Int, height: Int) -> AsciiInput3D {
        var input = AsciiInput3D(width: width, height: height, cols: cols, rows: rows, pixels: [], depth: [], info: [], config: Ascii3DConfig())
        let isSmooth = random.below(3) == 0
        for y in 0..<height {
            for x in 0..<width {
                let block = (x / 5 + y / 3) % 3, isNoise = random.below(4) == 0
                input.depth.append(isNoise ? random.unit() : isSmooth ? 0.5 + Float(x) * 0.001 : [0.2, 0.6, 1][block])
                input.info.append(SIMD4(random.byte(), isNoise ? UInt8(random.below(8)) : UInt8(block), UInt8(random.below(3)), isNoise ? random.byte() : UInt8(block * 90)))
                input.pixels += isNoise ? [random.byte(), random.byte(), random.byte(), 255] : [UInt8(block * 100), 80, UInt8(block * 60), 255]
            }
        }
        input.sets = [AsciiNodeSets.defaults, F4(0.7, 0.4, 1, 1), F4(1.6, 0, 0, 1)]
        input.tints = [.zero, F4(0.6, 0.1, -0.1, 0.7), .zero]
        return input
    }

    private func referenceEdges(_ input: AsciiInput3D) -> [UInt8] {
        let width = input.width, height = input.height
        func at(_ x: Int, _ y: Int) -> Int { min(max(y, 0), height - 1) * width + min(max(x, 0), width - 1) }
        func luma(_ x: Int, _ y: Int) -> Float {
            let i = at(x, y) * 4
            return Float(input.pixels[i]) / 255 * 0.2126 + Float(input.pixels[i + 1]) / 255 * 0.7152 + Float(input.pixels[i + 2]) / 255 * 0.0722
        }
        func narrow(_ x: Int, _ y: Int) -> Float { (luma(x - 1, y) + 2 * luma(x, y) + luma(x + 1, y)) / 4 }
        func wide(_ x: Int, _ y: Int) -> Float { (luma(x - 2, y) + 4 * luma(x - 1, y) + 6 * luma(x, y) + 4 * luma(x + 1, y) + luma(x + 2, y)) / 16 }
        func detail(_ i: Int) -> Float {
            let x = i % width, y = i / width
            let fine = (narrow(x, y - 1) + 2 * narrow(x, y) + narrow(x, y + 1)) / 4
            let side = wide(x, y - 2) + 4 * wide(x, y - 1) + 4 * wide(x, y + 1) + wide(x, y + 2)
            return fine - (side + 6 * wide(x, y)) / 16 > 0.004 ? 1 : 0
        }
        func direction(_ x: Float, _ y: Float) -> UInt8 {
            let angle = atan2(y, x)
            return UInt8((angle < 0 ? angle + 3.1415927 : angle) / 0.7853982 + 0.5) & 3
        }
        return (0..<width * height).map { i in
            func signs(_ x: Int, _ y: Int) -> F3 {
                let p = at(i % width + x, i / width + y)
                return F3(input.depth[p], Float(input.info[p].w) / 255, detail(p))
            }
            let a = signs(-1, -1), b = signs(0, -1), c = signs(1, -1), d = signs(-1, 0), e = signs(1, 0), f = signs(-1, 1), g = signs(0, 1), h = signs(1, 1)
            let x = (c + 2 * e + h) - (a + 2 * d + f), y = (f + 2 * g + h) - (a + 2 * b + c), strength = x * x + y * y, center = input.depth[i]
            let bend = abs(4 * center - b.x - g.x - d.x - e.x), near = max(1e-6, 1 - max(center, b.x, g.x, d.x, e.x))
            if bend > 0.6 * near, strength.x > 0 { return 5 + direction(x.x, y.x) }
            if strength.y > 0.55 * 0.55, center < 1 { return 1 + direction(x.y, y.y) }
            return input.info[i].y != 1 && input.info[i].y != 2 && strength.z > 2.25 ? 1 + direction(x.z, y.z) : 0
        }
    }

    private func referencePicture(_ image: AsciiImage3D, _ width: Int, _ height: Int) -> [UInt8] {
        let frame = image.frame, cw = frame.cellWidth, ch = frame.cellHeight
        func mix(_ a: F3, _ b: F3, _ share: Float) -> F3 { a * (1 - share) + b * share }
        return (0..<height).flatMap { y in
            (0..<width).flatMap { x -> [UInt8] in
                let col = x / cw, row = y / ch, index = row * frame.cols + col, cell = image.coarse[index]
                let u = Float(x) + 0.5, v = Float(y) + 0.5
                let px = max(0, u / Float(cw) - 0.5), py = max(0, v / Float(ch) - 0.5), left = Int(px), top = Int(py)
                func paper(_ x: Int, _ y: Int) -> F3 { image.coarse[min(y, frame.rows - 1) * frame.cols + min(x, frame.cols - 1)].paper }
                let upper = mix(paper(left, top), paper(left + 1, top), px - Float(left))
                let lower = mix(paper(left, top + 1), paper(left + 1, top + 1), px - Float(left))
                let base = frame.config.crisp ? cell.paper : mix(upper, lower, py - Float(top))
                var color = mix(base, cell.ink, image.atlas.coverage(cell.glyph, x - col * cw, y - row * ch))
                if frame.config.vignette > 0 {
                    let place = frame.config.crisp ? SIMD2(Float(col * cw) + Float(cw) * 0.5, Float(row * ch) + Float(ch) * 0.5) : SIMD2(u, v)
                    let q = place / SIMD2(Float(width), Float(height)) * 2 - 1
                    color *= 1 - frame.config.vignette * 0.225 * (q.x * q.x + q.y * q.y)
                }
                func byte(_ value: Float) -> UInt8 { UInt8(value > 0 ? (min(value, 1) * 255).rounded(.toNearestOrEven) : 0) }
                return [byte(color.x), byte(color.y), byte(color.z), 255]
            }
        }
    }

    func testDisplayByteMatchesPowForThresholdsAndSamples() {
        func reference(_ value: Float) -> UInt8 {
            AsciiColor.byte(value > 0 ? pow(value, 1 / 2.2) : 0)
        }
        for edge in [-1, -Float.ulpOfOne, -0.0, 0.0, Float.leastNonzeroMagnitude, Float.ulpOfOne, 1 - Float.ulpOfOne, 1.0, 1.5, Float.infinity] as [Float] {
            XCTAssertEqual(AsciiColor.displayByte(edge), reference(edge), "edge \(edge)")
        }
        XCTAssertEqual(AsciiColor.displayByte(.nan), 0)
        for bucket in 0...4096 {
            let v = Float(bucket) / 4096
            for sample in [v.nextDown, v, v.nextUp] {
                XCTAssertEqual(AsciiColor.displayByte(sample), reference(sample), "bucket \(bucket)")
            }
        }
        for i in 0...10000 {
            let t = Float(i) / 10000
            let linear = t * t * t
            XCTAssertEqual(AsciiColor.displayByte(t), reference(t))
            XCTAssertEqual(AsciiColor.displayByte(linear), reference(linear))
        }
    }

    func testEdgesFollowFormulaForAlignedWidthsAndReuseScratch() {
        var random = Generator(state: 7)
        var scratch = AsciiEdges3D.Scratch()
        var result: [UInt8] = [9, 9, 9]
        for (width, height) in [(4, 1), (8, 2), (12, 4), (24, 10), (16, 7), (48, 12), (4, 5)] {
            let input = frame(&random, cols: 1, rows: 1, width: width, height: height)
            let expected = referenceEdges(input)
            AsciiEdges3D.run(input, scratch: &scratch, into: &result)
            XCTAssertEqual(result, expected, "\(width) x \(height)")
        }
        XCTAssertGreaterThan(scratch.bytes, 0)
        scratch.clear()
        XCTAssertEqual(scratch.bytes, 0)
    }

    func testPictureMatchesFormulaForAlignedCellsAndStrongVignette() {
        var random = Generator(state: 11)
        for cw in [4, 8, 12] {
            for crisp in [false, true] {
                for vignette in [Float(0), Float(0.5), Float(2.5)] {
                    let cols = 4, rows = 3, ch = 8
                    var input = frame(&random, cols: cols, rows: rows, width: cols * 6, height: rows * 8)
                    input.cellWidth = cw
                    input.cellHeight = ch
                    input.config.crisp = crisp
                    input.config.vignette = vignette
                    let atlas = AsciiMasks3D(slot: SIMD2(cw, ch), config: input.config) { text, w, h, _ in
                        (0..<w * h).map { i in
                            let k = (i + Int(text.unicodeScalars.first?.value ?? 0)) % 7
                            return k == 0 ? 0 : k == 1 ? 255 : UInt8(k * 37)
                        }
                    }
                    let coarse = (0..<(cols * rows)).map { _ in
                        AsciiCell3D(ink: F3(random.unit(), random.unit(), random.unit()),
                                    paper: F3(random.unit(), random.unit(), random.unit()),
                                    glyph: random.below(atlas.glyphs.all.count), mode: 0)
                    }
                    let image = AsciiImage3D(frame: input, atlas: atlas, coarse: coarse, fine: nil, detail: [])
                    var pixels: [UInt8] = []
                    let width = cols * cw, height = rows * ch
                    image.compose(width: width, height: height, pixels: &pixels)
                    XCTAssertEqual(pixels, referencePicture(image, width, height), "cw=\(cw) crisp=\(crisp) vig=\(vignette)")
                }
            }
        }
    }

    func testCellsFastPathMatchesGeneralPathAcrossStyles() {
        var random = Generator(state: 19)
        let cols = 6, rows = 4
        var input = frame(&random, cols: cols, rows: rows, width: cols * 6, height: rows * 8)
        input.sets = [AsciiNodeSets.defaults]
        input.tints = [.zero]
        for i in input.info.indices { input.info[i].z = 0 }
        input.config.edges = true
        input.config.outline = 0.6
        input.config.hueShift = 0.35
        input.config.fog = SIMD2(4, 30)
        input.config.aerial = 0.4
        input.config.stars = 0.3
        input.config.animate = true
        input.time = 2.25
        let glyphs = AsciiGlyphSet(config: input.config) { _ in true }
        var fastCells = AsciiCells3D()
        let fast = fastCells.analyze(input, glyphs: glyphs)

        var generalInput = input
        generalInput.sets = [F4(1, 0, 0, 1), F4(0.99, 0, 0, 1)]
        var generalCells = AsciiCells3D()
        let general = generalCells.analyze(generalInput, glyphs: glyphs)

        XCTAssertEqual(fast.count, general.count)
        for i in fast.indices {
            XCTAssertEqual(fast[i].glyph, general[i].glyph, "glyph \(i)")
            XCTAssertEqual(fast[i].ink, general[i].ink, "ink \(i)")
            XCTAssertEqual(fast[i].paper, general[i].paper, "paper \(i)")
            XCTAssertEqual(fast[i].mode, general[i].mode, "mode \(i)")
        }
    }
}
