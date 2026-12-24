import Foundation
import LoomSIMD

private extension AsciiColor {
    static func luma(_ c: F3) -> Float { c.x * 0.2126 + c.y * 0.7152 + c.z * 0.0722 }

    @inline(__always)
    static func fromLab(_ lab: F3) -> F3 {
        var l = lab.x + 0.3963377774 * lab.y + 0.2158037573 * lab.z
        var m = lab.x - 0.1055613458 * lab.y - 0.0638541728 * lab.z
        var s = lab.x - 0.0894841775 * lab.y - 1.2914855480 * lab.z
        l = l * l * l
        m = m * m * m
        s = s * s * s
        return simd_max(.zero, F3(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
                                  -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
                                  -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s))
    }

    @inline(__always)
    static func shifted(_ lab: F3, _ strength: Float) -> F3 {
        guard strength > 0 else { return lab }
        let t = ((lab.x - 0.5) * 2.4).clamped(-1...1)
        if t == 0 { return lab }
        let chroma = (lab.y * lab.y + lab.z * lab.z).squareRoot() + abs(t) * strength * 0.025
        var hue = atan2(lab.z, lab.y)
        var delta = (t > 0 ? 1.4835 : 4.6251) - hue
        delta -= 6.2831853 * floor((delta + 3.1415927) / 6.2831853)
        hue += delta * abs(t) * strength * 0.55
        return F3(lab.x, chroma * cos(hue), chroma * sin(hue))
    }
}

extension AsciiInput3D {
    fileprivate var valid: Bool {
        (1...16384).contains(width) && (1...16384).contains(height) &&
            cols > 0 && rows > 0 && cols <= width && rows <= height && cellWidth > 0 && cellHeight > 0 &&
            info.count == width * height && pixels.count == info.count * 4 &&
            (!(config.edges || config.outline > 0) || depth.count == info.count)
    }

    @inline(__always)
    fileprivate func color(_ i: Int) -> F3 {
        let start = i * 4, u = AsciiColor.byteUnit
        return F3(u[Int(pixels[start])], u[Int(pixels[start + 1])], u[Int(pixels[start + 2])])
    }

    func sample(_ uv: SIMD2<Float>) -> F3 {
        let x = min(Float(width - 1), max(0, uv.x * Float(width) - 0.5))
        let y = min(Float(height - 1), max(0, uv.y * Float(height) - 0.5))
        let left = Int(x), right = min(left + 1, width - 1)
        let top = Int(y) * width, bottom = min(top + width, (height - 1) * width)
        let dx = x - Float(left), dy = y - Float(Int(y))
        let a = color(top + left) * (1 - dx) + color(top + right) * dx
        let b = color(bottom + left) * (1 - dx) + color(bottom + right) * dx
        return a * (1 - dy) + b * dy
    }
}

struct AsciiCells3D {
    static let samplesX = 6
    static let samplesY = 8

    private var edges: [UInt8] = []
    private var edgeScratch = AsciiEdges3D.Scratch()

    var bytes: Int { edges.capacity + edgeScratch.bytes }

    mutating func analyze(_ frame: AsciiInput3D, glyphs: AsciiGlyphSet) -> [AsciiCell3D] {
        guard frame.valid else { return [] }
        if frame.config.edges || frame.config.outline > 0 {
            AsciiEdges3D.run(frame, scratch: &edgeScratch, into: &edges)
        } else {
            edges = []
            edgeScratch.clear()
        }
        let pass = AsciiCellPass(frame, glyphs, edges, level: 1)
        return pass.analyzeAll()
    }

    mutating func refine(_ frame: AsciiInput3D, glyphs: AsciiGlyphSet, parent: [AsciiCell3D]) -> [AsciiCell3D] {
        let level = frame.fineLevel
        guard frame.valid, (2...4).contains(level), parent.count == frame.cols * frame.rows,
              edges.isEmpty || edges.count == frame.info.count else { return [] }
        let count = parent.reduce(0) { $0 + ($1.mode == 0.5 ? 1 : 0) }
        guard (1...AsciiGrid3D.maxFineCells).contains(count) else { return [] }
        let pass = AsciiCellPass(frame, glyphs, edges, level: level)
        return pass.refineAll(parent: parent, count: count, level: level)
    }
}

private struct AsciiCellSamples {
    var sum = F3.zero
    var tint = F4.zero
    var fill: Float = 0
    var depth: Float = 0
    var luma: Float = 0
    var squares: Float = 0
    var sky = 0
    var stylesBits: UInt64 = 0
    var votesBits: UInt32 = 0
    var silhouette = 0

    @inline(__always)
    private func styleCount(_ raw: Int) -> Int { Int((stylesBits >> (UInt64(raw) * 8)) & 255) }

    @inline(__always)
    func voteCount(_ dir: Int) -> Int { Int((votesBits >> (UInt32(dir) * 8)) & 255) }

    @inline(__always)
    var totalVotes: Int {
        Int(votesBits & 255) + Int((votesBits >> 8) & 255) + Int((votesBits >> 16) & 255) + Int((votesBits >> 24) & 255)
    }

    @inline(__always)
    var detail: Int { styleCount(Int(AsciiNodeStyle.heroDetail.rawValue)) + styleCount(Int(AsciiNodeStyle.standardDetail.rawValue)) }

    @inline(__always)
    var direction: Int {
        let v0 = votesBits & 255, v1 = (votesBits >> 8) & 255, v2 = (votesBits >> 16) & 255, v3 = (votesBits >> 24) & 255
        var best = 0, bestV = v0
        if v1 > bestV { best = 1; bestV = v1 }
        if v2 > bestV { best = 2; bestV = v2 }
        if v3 > bestV { best = 3 }
        return best
    }

    @inline(__always)
    func style(_ count: Int) -> AsciiNodeStyle {
        if sky * 2 <= count, (styleCount(Int(AsciiNodeStyle.hero.rawValue)) + styleCount(Int(AsciiNodeStyle.heroDetail.rawValue))) * 4 >= count { return .hero }
        var best = 0, highest = styleCount(0) + styleCount(Int(AsciiNodeStyle.standardDetail.rawValue))
        for i in 1..<5 {
            let c = styleCount(i)
            if c > highest { best = i; highest = c }
        }
        return AsciiNodeStyle(rawValue: UInt8(best)) ?? .standard
    }
}

private struct AsciiCellPass {
    private static let edgeDelta: [UInt64] = [
        0,
        1 << 0, 1 << 8, 1 << 16, 1 << 24,
        (1 << 0) | (1 << 32), (1 << 8) | (1 << 32), (1 << 16) | (1 << 32), (1 << 24) | (1 << 32),
        0, 0, 0, 0, 0, 0, 0
    ]

    let frame: AsciiInput3D
    let glyphs: AsciiGlyphSet
    let edges: [UInt8]
    let fine: Bool
    let grid: SIMD2<Float>
    let sx: Int
    let sy: Int
    let columns: [Int]
    let rows: [Int]
    let isContiguous6x8: Bool
    let threshold: Float
    let time: Float
    let background: F3
    let horizon: F3?
    let waterSky: F3
    let waterShade: F3
    let fog: F3
    let fogLab: F3
    let outline: F3?
    let palette: [F3]
    let glowSamples: [F3]
    let sets: [F4]
    let tints: [F4]
    let hasInk: Bool
    let allDefaultNodes: Bool
    let hasEdges: Bool

    private struct ColorCache {
        var valid = false
        var sum = F3.zero
        var glow = F3.zero
        var avg = F3.zero
        var lit = F3.zero
        var lab = F3.zero
        var skyValid = false
        var skySum = F3.zero
        var skyGlow = F3.zero
        var skyInk = F3.zero
    }

    private static func hasGlowStyle(_ info: [SIMD4<UInt8>]) -> Bool {
        let glowRaw = UInt32(AsciiNodeStyle.glow.rawValue)
        #if compiler(>=6.4) && _endian(little)
        if #available(macOS 26.0, *) {
            let info32 = Span<UInt32>(viewing: info.span.bytes)
            let n = info32.count, target = SIMD4<UInt32>(repeating: glowRaw)
            var i = 0
            while i + 4 <= n {
                let v = SIMD4<UInt32>(info32[i], info32[i + 1], info32[i + 2], info32[i + 3])
                if any(((v &>> 8) & 255) .== target) { return true }
                i += 4
            }
            while i < n {
                if ((info32[i] >> 8) & 255) == glowRaw { return true }
                i += 1
            }
            return false
        }
        #endif
        let glowByte = AsciiNodeStyle.glow.rawValue
        for item in info where item.y == glowByte { return true }
        return false
    }

    init(_ frame: AsciiInput3D, _ glyphs: AsciiGlyphSet, _ edges: [UInt8], level: Int) {
        self.frame = frame
        self.glyphs = glyphs
        self.edges = edges
        fine = level > 1
        grid = SIMD2(Float(frame.cols * level), Float(frame.rows * level))
        let config = frame.config
        let full = Float(AsciiCells3D.samplesX * AsciiCells3D.samplesY)
        sx = max(1, AsciiCells3D.samplesX / level)
        sy = max(1, AsciiCells3D.samplesY / level)
        threshold = ceil(config.edgeThreshold * full) / full * Float(sx * sy)
        let count = AsciiNodeSets.capacity
        let nodeSets = (0..<count).map { $0 < frame.sets.count ? frame.sets[$0] : AsciiNodeSets.defaults }
        let nodeTints = (0..<count).map { i in
            let tint = i < frame.tints.count ? frame.tints[i] : .zero
            return F4(tint.x * tint.w, tint.y * tint.w, tint.z * tint.w, tint.w)
        }
        sets = nodeSets
        tints = nodeTints
        hasInk = nodeSets.contains { $0.y != 0 } || nodeTints.contains { $0 != .zero }
        allDefaultNodes = !hasInk && nodeSets.allSatisfy { $0.x == 1 && $0.z < 0.5 }
        let exact6x8 = level == 1 && sx == 6 && sy == 8 && frame.width == frame.cols * 6 && frame.height == frame.rows * 8
        isContiguous6x8 = exact6x8
        if exact6x8 && allDefaultNodes {
            columns = []
            rows = []
        } else {
            func coordinates(_ count: Int, _ size: Int, _ samples: Int, _ stride: Int) -> [Int] {
                (0..<(count * samples)).map { i in
                    let pos = Float(i / samples) + (Float(i % samples) + 0.5) / Float(samples)
                    return min(Int(pos / Float(count) * Float(size)), size - 1) * stride
                }
            }
            columns = coordinates(frame.cols * level, frame.width, sx, 1)
            rows = coordinates(frame.rows * level, frame.height, sy, frame.width)
        }
        time = config.animate && frame.time.isFinite ? frame.time : 0
        let base = Scene3DModel.rgb(config.background ?? frame.background)
        background = AsciiColor.linear(base)
        let sky = config.horizon.map { Scene3DModel.rgb($0) }
        horizon = sky.map { AsciiColor.linear($0) }
        waterSky = AsciiColor.oklab(sky.map { base * 0.4 + $0 * 0.6 } ?? base * 1.4)
        waterShade = AsciiColor.linear(AsciiColor.fromLab(waterSky)) * config.shade * 1.5
        fog = AsciiColor.linear(Scene3DModel.rgb(config.fogColor ?? frame.fogColor))
        fogLab = AsciiColor.fromLinear(fog)
        outline = config.outlineColor.map { AsciiColor.oklab(Scene3DModel.rgb($0)) }
        palette = config.palette.prefix(Ascii3DConfig.maxPalette).map { AsciiColor.oklab(Scene3DModel.rgb($0)) }
        hasEdges = !edges.isEmpty
        if config.glow > 0, Self.hasGlowStyle(frame.info) {
            let ratio = Float(frame.cellHeight) / Float(frame.cellWidth)
            glowSamples = (0..<12).map { k in
                let angle = Float(k) * 0.5235988 + (k >= 6 ? 0.26 : 0)
                let radius: Float = k % 2 == 0 ? 1.6 : 3.4
                return F3(cos(angle) * radius * ratio, sin(angle) * radius, k % 2 == 0 ? 1 : 0.6)
            }
        } else {
            glowSamples = []
        }
    }

    @inline(__always)
    func skyPaperForRow(_ y: Int) -> F3 {
        let down = Float(y) / max(1, grid.y - 1)
        if let horizon {
            return mix(background, horizon, smooth(0, 0.55, down) * 0.85 + 0.15 * down)
        }
        return background * (0.6 + 0.9 * down)
    }

    func analyzeAll() -> [AsciiCell3D] {
        var result: [AsciiCell3D] = []
        result.reserveCapacity(frame.cols * frame.rows)
        var cache = ColorCache()
        #if compiler(>=6.4) && _endian(little)
        if #available(macOS 26.0, *) {
            let unit = AsciiColor.byteUnit, eLut = Self.edgeDelta
            let edgeSpan = edges.span, unitSpan = unit.span, eLutSpan = eLut.span
            if allDefaultNodes && isContiguous6x8 {
                let pix32 = Span<UInt32>(viewing: frame.pixels.span.bytes)
                let info32 = Span<UInt32>(viewing: frame.info.span.bytes)
                let w = frame.width
                for y in 0..<frame.rows {
                    let skyPaper = skyPaperForRow(y)
                    for x in 0..<frame.cols {
                        let s = collectFast6x8Span(x, y, width: w, pix32: pix32, info32: info32, edgeSpan: edgeSpan, unitSpan: unitSpan, edgeLut: eLutSpan)
                        result.append(shadeSamples(x, y, samples: s, skyPaper: skyPaper, cache: &cache))
                    }
                }
                return result
            }
            let lr = AsciiColor.lumaR, lg = AsciiColor.lumaG, lb = AsciiColor.lumaB
            let pixSpan = frame.pixels.span, infoSpan = frame.info.span
            let colSpan = columns.span, rowSpan = rows.span
            let lrSpan = lr.span, lgSpan = lg.span, lbSpan = lb.span
            let setSpan = sets.span, tintSpan = tints.span
            for y in 0..<frame.rows {
                let skyPaper = skyPaperForRow(y)
                for x in 0..<frame.cols {
                    let s = allDefaultNodes
                        ? collectDefaultSpan(x, y, pixSpan: pixSpan, infoSpan: infoSpan, edgeSpan: edgeSpan, colSpan: colSpan, rowSpan: rowSpan, unitSpan: unitSpan, lrSpan: lrSpan, lgSpan: lgSpan, lbSpan: lbSpan)
                        : collectGeneralSpan(x, y, pixSpan: pixSpan, infoSpan: infoSpan, edgeSpan: edgeSpan, colSpan: colSpan, rowSpan: rowSpan, unitSpan: unitSpan, setSpan: setSpan, tintSpan: tintSpan)
                    result.append(shadeSamples(x, y, samples: s, skyPaper: skyPaper, cache: &cache))
                }
            }
            return result
        }
        #endif
        let unit = AsciiColor.byteUnit, lr = AsciiColor.lumaR, lg = AsciiColor.lumaG, lb = AsciiColor.lumaB
        for y in 0..<frame.rows {
            let skyPaper = skyPaperForRow(y)
            for x in 0..<frame.cols {
                let s = allDefaultNodes
                    ? (isContiguous6x8 ? collectFast6x8(x, y, unit: unit, lr: lr, lg: lg, lb: lb) : collectDefault(x, y, unit: unit, lr: lr, lg: lg, lb: lb))
                    : collectGeneral(x, y, unit: unit)
                result.append(shadeSamples(x, y, samples: s, skyPaper: skyPaper, cache: &cache))
            }
        }
        return result
    }

    func refineAll(parent: [AsciiCell3D], count: Int, level: Int) -> [AsciiCell3D] {
        var result: [AsciiCell3D] = []
        result.reserveCapacity(count * level * level)
        var cache = ColorCache()
        #if compiler(>=6.4) && _endian(little)
        if #available(macOS 26.0, *) {
            let unit = AsciiColor.byteUnit, lr = AsciiColor.lumaR, lg = AsciiColor.lumaG, lb = AsciiColor.lumaB
            let pixSpan = frame.pixels.span, infoSpan = frame.info.span, edgeSpan = edges.span
            let colSpan = columns.span, rowSpan = rows.span
            let unitSpan = unit.span, lrSpan = lr.span, lgSpan = lg.span, lbSpan = lb.span
            let setSpan = sets.span, tintSpan = tints.span
            for i in parent.indices where parent[i].mode == 0.5 {
                let x = (i % frame.cols) * level, y = (i / frame.cols) * level
                for j in 0..<level {
                    let skyPaper = skyPaperForRow(y + j)
                    for k in 0..<level {
                        let s = allDefaultNodes
                            ? collectDefaultSpan(x + k, y + j, pixSpan: pixSpan, infoSpan: infoSpan, edgeSpan: edgeSpan, colSpan: colSpan, rowSpan: rowSpan, unitSpan: unitSpan, lrSpan: lrSpan, lgSpan: lgSpan, lbSpan: lbSpan)
                            : collectGeneralSpan(x + k, y + j, pixSpan: pixSpan, infoSpan: infoSpan, edgeSpan: edgeSpan, colSpan: colSpan, rowSpan: rowSpan, unitSpan: unitSpan, setSpan: setSpan, tintSpan: tintSpan)
                        result.append(shadeSamples(x + k, y + j, samples: s, skyPaper: skyPaper, cache: &cache))
                    }
                }
            }
            return result
        }
        #endif
        let unit = AsciiColor.byteUnit, lr = AsciiColor.lumaR, lg = AsciiColor.lumaG, lb = AsciiColor.lumaB
        for i in parent.indices where parent[i].mode == 0.5 {
            let x = (i % frame.cols) * level, y = (i / frame.cols) * level
            for j in 0..<level {
                let skyPaper = skyPaperForRow(y + j)
                for k in 0..<level {
                    let s = allDefaultNodes
                        ? collectDefault(x + k, y + j, unit: unit, lr: lr, lg: lg, lb: lb)
                        : collectGeneral(x + k, y + j, unit: unit)
                    result.append(shadeSamples(x + k, y + j, samples: s, skyPaper: skyPaper, cache: &cache))
                }
            }
        }
        return result
    }

    #if compiler(>=6.4) && _endian(little)
    @available(macOS 26.0, *)
    @inline(__always)
    private static func add4Pixels(
        _ v: SIMD4<UInt32>,
        sumR: inout Float, sumG: inout Float, sumB: inout Float,
        lumaSum: inout Float, sqSum: inout Float
    ) {
        let r4 = F4(v & 255) / 255
        let g4 = F4((v &>> 8) & 255) / 255
        let b4 = F4((v &>> 16) & 255) / 255
        let l4 = r4 * 0.2126 + g4 * 0.7152 + b4 * 0.0722
        let q4 = l4 * l4
        sumR = (((sumR + r4[0]) + r4[1]) + r4[2]) + r4[3]
        sumG = (((sumG + g4[0]) + g4[1]) + g4[2]) + g4[3]
        sumB = (((sumB + b4[0]) + b4[1]) + b4[2]) + b4[3]
        lumaSum = (((lumaSum + l4[0]) + l4[1]) + l4[2]) + l4[3]
        sqSum = (((sqSum + q4[0]) + q4[1]) + q4[2]) + q4[3]
    }

    @available(macOS 26.0, *)
    @inline(__always)
    private static func add6Edges(
        _ edgeSpan: Span<UInt8>, at p0: Int, edgeLut: Span<UInt64>, edgeBits: inout UInt64
    ) {
        let e0 = edgeSpan[p0], e1 = edgeSpan[p0 + 1], e2 = edgeSpan[p0 + 2]
        let e3 = edgeSpan[p0 + 3], e4 = edgeSpan[p0 + 4], e5 = edgeSpan[p0 + 5]
        if (e0 | e1 | e2 | e3 | e4 | e5) != 0 {
            edgeBits &+= edgeLut[Int(e0 & 15)] &+ edgeLut[Int(e1 & 15)] &+ edgeLut[Int(e2 & 15)]
                &+ edgeLut[Int(e3 & 15)] &+ edgeLut[Int(e4 & 15)] &+ edgeLut[Int(e5 & 15)]
        }
    }

    @available(macOS 26.0, *)
    @inline(__always)
    private static func add6Info(
        _ info32: Span<UInt32>, at p0: Int, unitSpan: Span<Float>,
        skyCount: inout Int, depthSum: inout Float, styles: inout UInt64
    ) {
        let i0 = info32[p0], i1 = info32[p0 + 1], i2 = info32[p0 + 2]
        let i3 = info32[p0 + 3], i4 = info32[p0 + 4], i5 = info32[p0 + 5]
        if ((i0 ^ i1) | (i0 ^ i2) | (i0 ^ i3) | (i0 ^ i4) | (i0 ^ i5)) & 0xFFFF == 0 {
            let ix = i0 & 255
            if ix == 255 {
                skyCount &+= 6
            } else {
                let d = unitSpan[Int(ix)]
                depthSum = (((((depthSum + d) + d) + d) + d) + d) + d
            }
            styles &+= 6 << (UInt64(min((i0 >> 8) & 255, 7)) * 8)
        } else {
            for k in 0..<6 {
                let iw = info32[p0 + k], ix = iw & 255
                if ix == 255 { skyCount &+= 1 } else { depthSum += unitSpan[Int(ix)] }
                styles &+= 1 << (UInt64(min((iw >> 8) & 255, 7)) * 8)
            }
        }
    }

    @available(macOS 26.0, *)
    @inline(__always)
    private func collectFast6x8Span(
        _ x: Int, _ y: Int, width: Int,
        pix32: Span<UInt32>, info32: Span<UInt32>, edgeSpan: Span<UInt8>, unitSpan: Span<Float>, edgeLut: Span<UInt64>
    ) -> AsciiCellSamples {
        var result = AsciiCellSamples()
        var sumR: Float = 0, sumG: Float = 0, sumB: Float = 0
        var styles: UInt64 = 0, edgeBits: UInt64 = 0
        var lumaSum: Float = 0, sqSum: Float = 0, depthSum: Float = 0
        var skyCount = 0
        var p0 = (y * 8) * width + x * 6
        let step2 = width * 2
        for _ in 0..<4 {
            let p1 = p0 + width
            if hasEdges {
                Self.add6Edges(edgeSpan, at: p0, edgeLut: edgeLut, edgeBits: &edgeBits)
                Self.add6Edges(edgeSpan, at: p1, edgeLut: edgeLut, edgeBits: &edgeBits)
            }
            let a0 = pix32[p0], a1 = pix32[p0 + 1], a2 = pix32[p0 + 2], a3 = pix32[p0 + 3], a4 = pix32[p0 + 4], a5 = pix32[p0 + 5]
            let b0 = pix32[p1], b1 = pix32[p1 + 1], b2 = pix32[p1 + 2], b3 = pix32[p1 + 3], b4 = pix32[p1 + 4], b5 = pix32[p1 + 5]
            Self.add4Pixels(SIMD4<UInt32>(a0, a1, a2, a3), sumR: &sumR, sumG: &sumG, sumB: &sumB, lumaSum: &lumaSum, sqSum: &sqSum)
            Self.add4Pixels(SIMD4<UInt32>(a4, a5, b0, b1), sumR: &sumR, sumG: &sumG, sumB: &sumB, lumaSum: &lumaSum, sqSum: &sqSum)
            Self.add4Pixels(SIMD4<UInt32>(b2, b3, b4, b5), sumR: &sumR, sumG: &sumG, sumB: &sumB, lumaSum: &lumaSum, sqSum: &sqSum)
            Self.add6Info(info32, at: p0, unitSpan: unitSpan, skyCount: &skyCount, depthSum: &depthSum, styles: &styles)
            Self.add6Info(info32, at: p1, unitSpan: unitSpan, skyCount: &skyCount, depthSum: &depthSum, styles: &styles)
            p0 += step2
        }
        result.sum = F3(sumR, sumG, sumB)
        result.luma = lumaSum
        result.squares = sqSum
        result.depth = depthSum
        result.sky = skyCount
        result.silhouette = Int(edgeBits >> 32)
        result.stylesBits = styles
        result.votesBits = UInt32(truncatingIfNeeded: edgeBits)
        return result
    }

    @available(macOS 26.0, *)
    @inline(__always)
    private func collectDefaultSpan(
        _ x: Int, _ y: Int,
        pixSpan: Span<UInt8>, infoSpan: Span<SIMD4<UInt8>>, edgeSpan: Span<UInt8>,
        colSpan: Span<Int>, rowSpan: Span<Int>,
        unitSpan: Span<Float>, lrSpan: Span<Float>, lgSpan: Span<Float>, lbSpan: Span<Float>
    ) -> AsciiCellSamples {
        var result = AsciiCellSamples()
        var sumR: Float = 0, sumG: Float = 0, sumB: Float = 0
        var styles: UInt64 = 0, votes: UInt32 = 0
        var lumaSum: Float = 0, sqSum: Float = 0, depthSum: Float = 0
        var skyCount = 0, silCount = 0
        let xBase = x * sx, yBase = y * sy
        if hasEdges {
            for j in 0..<sy {
                let row = rowSpan[yBase + j]
                for i in 0..<sx {
                    let p = row + colSpan[xBase + i], info = infoSpan[p]
                    let code = edgeSpan[p]
                    if code > 0 {
                        votes &+= 1 << (UInt32((code - 1) & 3) * 8)
                        if code > 4 { silCount &+= 1 }
                    }
                    let start = p * 4
                    let r = Int(pixSpan[start]), g = Int(pixSpan[start + 1]), b = Int(pixSpan[start + 2])
                    sumR += unitSpan[r]; sumG += unitSpan[g]; sumB += unitSpan[b]
                    let luma = lrSpan[r] + lgSpan[g] + lbSpan[b]
                    lumaSum += luma
                    sqSum += luma * luma
                    if info.x == 255 { skyCount &+= 1 } else { depthSum += unitSpan[Int(info.x)] }
                    styles &+= 1 << (UInt64(min(info.y, 7)) * 8)
                }
            }
        } else {
            for j in 0..<sy {
                let row = rowSpan[yBase + j]
                for i in 0..<sx {
                    let p = row + colSpan[xBase + i], info = infoSpan[p]
                    let start = p * 4
                    let r = Int(pixSpan[start]), g = Int(pixSpan[start + 1]), b = Int(pixSpan[start + 2])
                    sumR += unitSpan[r]; sumG += unitSpan[g]; sumB += unitSpan[b]
                    let luma = lrSpan[r] + lgSpan[g] + lbSpan[b]
                    lumaSum += luma
                    sqSum += luma * luma
                    if info.x == 255 { skyCount &+= 1 } else { depthSum += unitSpan[Int(info.x)] }
                    styles &+= 1 << (UInt64(min(info.y, 7)) * 8)
                }
            }
        }
        result.sum = F3(sumR, sumG, sumB)
        result.luma = lumaSum
        result.squares = sqSum
        result.depth = depthSum
        result.sky = skyCount
        result.silhouette = silCount
        result.stylesBits = styles
        result.votesBits = votes
        return result
    }

    @available(macOS 26.0, *)
    @inline(__always)
    private func collectGeneralSpan(
        _ x: Int, _ y: Int,
        pixSpan: Span<UInt8>, infoSpan: Span<SIMD4<UInt8>>, edgeSpan: Span<UInt8>,
        colSpan: Span<Int>, rowSpan: Span<Int>,
        unitSpan: Span<Float>, setSpan: Span<F4>, tintSpan: Span<F4>
    ) -> AsciiCellSamples {
        var result = AsciiCellSamples()
        var sum = F4.zero, styles: UInt64 = 0, votes: UInt32 = 0
        let weights = F4(0.2126, 0.7152, 0.0722, 0)
        let xBase = x * sx, yBase = y * sy
        for j in 0..<sy {
            let row = rowSpan[yBase + j]
            for i in 0..<sx {
                let p = row + colSpan[xBase + i], info = infoSpan[p]
                let index = min(Int(info.z), AsciiNodeSets.capacity - 1), node = setSpan[index]
                if hasInk {
                    result.tint += tintSpan[index]
                    result.fill += node.y
                }
                if hasEdges {
                    let code = edgeSpan[p]
                    if code > 4 || (code > 0 && node.z < 0.5) { votes &+= 1 << (UInt32((code - 1) & 3) * 8) }
                    if code > 4 { result.silhouette &+= 1 }
                }
                let start = p * 4
                let color = F4(unitSpan[Int(pixSpan[start])], unitSpan[Int(pixSpan[start + 1])], unitSpan[Int(pixSpan[start + 2])], 0) * node.x
                sum += color
                let parts = color * weights, luma = parts.x + parts.y + parts.z
                result.luma += luma
                result.squares += luma * luma
                if info.x == 255 { result.sky &+= 1 } else { result.depth += unitSpan[Int(info.x)] }
                styles &+= 1 << (UInt64(min(info.y, 7)) * 8)
            }
        }
        result.sum = F3(sum.x, sum.y, sum.z)
        result.stylesBits = styles
        result.votesBits = votes
        return result
    }
    #endif

    private func collectFast6x8(_ x: Int, _ y: Int, unit: [Float], lr: [Float], lg: [Float], lb: [Float]) -> AsciiCellSamples {
        var result = AsciiCellSamples()
        var sumR: Float = 0, sumG: Float = 0, sumB: Float = 0
        var styles: UInt64 = 0, edgeBits: UInt64 = 0
        var lumaSum: Float = 0, sqSum: Float = 0, depthSum: Float = 0
        var skyCount = 0
        let pixels = frame.pixels, infos = frame.info, edges = edges, edgeLut = Self.edgeDelta
        let width = frame.width
        var p0 = (y * 8) * width + x * 6
        for _ in 0..<8 {
            if hasEdges {
                let e0 = edges[p0], e1 = edges[p0 + 1], e2 = edges[p0 + 2], e3 = edges[p0 + 3], e4 = edges[p0 + 4], e5 = edges[p0 + 5]
                if (e0 | e1 | e2 | e3 | e4 | e5) != 0 {
                    edgeBits &+= edgeLut[Int(e0 & 15)] &+ edgeLut[Int(e1 & 15)] &+ edgeLut[Int(e2 & 15)]
                        &+ edgeLut[Int(e3 & 15)] &+ edgeLut[Int(e4 & 15)] &+ edgeLut[Int(e5 & 15)]
                }
            }
            for i in 0..<6 {
                let p = p0 + i, info = infos[p], start = p * 4
                let r = Int(pixels[start]), g = Int(pixels[start + 1]), b = Int(pixels[start + 2])
                sumR += unit[r]; sumG += unit[g]; sumB += unit[b]
                let luma = lr[r] + lg[g] + lb[b]
                lumaSum += luma
                sqSum += luma * luma
                if info.x == 255 { skyCount &+= 1 } else { depthSum += unit[Int(info.x)] }
                styles &+= 1 << (UInt64(min(info.y, 7)) * 8)
            }
            p0 += width
        }
        result.sum = F3(sumR, sumG, sumB)
        result.luma = lumaSum
        result.squares = sqSum
        result.depth = depthSum
        result.sky = skyCount
        result.silhouette = Int(edgeBits >> 32)
        result.stylesBits = styles
        result.votesBits = UInt32(truncatingIfNeeded: edgeBits)
        return result
    }

    private func collectDefault(_ x: Int, _ y: Int, unit: [Float], lr: [Float], lg: [Float], lb: [Float]) -> AsciiCellSamples {
        var result = AsciiCellSamples()
        var sumR: Float = 0, sumG: Float = 0, sumB: Float = 0
        var styles: UInt64 = 0, votes: UInt32 = 0
        var lumaSum: Float = 0, sqSum: Float = 0, depthSum: Float = 0
        var skyCount = 0, silCount = 0
        let pixels = frame.pixels, infos = frame.info, edges = edges
        let xBase = x * sx, yBase = y * sy
        for j in 0..<sy {
            let row = rows[yBase + j]
            for i in 0..<sx {
                let p = row + columns[xBase + i], info = infos[p]
                if hasEdges {
                    let code = edges[p]
                    if code > 0 {
                        votes &+= 1 << (UInt32((code - 1) & 3) * 8)
                        if code > 4 { silCount &+= 1 }
                    }
                }
                let start = p * 4
                let r = Int(pixels[start]), g = Int(pixels[start + 1]), b = Int(pixels[start + 2])
                sumR += unit[r]; sumG += unit[g]; sumB += unit[b]
                let luma = lr[r] + lg[g] + lb[b]
                lumaSum += luma
                sqSum += luma * luma
                if info.x == 255 { skyCount &+= 1 } else { depthSum += unit[Int(info.x)] }
                styles &+= 1 << (UInt64(min(info.y, 7)) * 8)
            }
        }
        result.sum = F3(sumR, sumG, sumB)
        result.luma = lumaSum
        result.squares = sqSum
        result.depth = depthSum
        result.sky = skyCount
        result.silhouette = silCount
        result.stylesBits = styles
        result.votesBits = votes
        return result
    }

    private func collectGeneral(_ x: Int, _ y: Int, unit: [Float]) -> AsciiCellSamples {
        var result = AsciiCellSamples()
        var sum = F4.zero, styles: UInt64 = 0, votes: UInt32 = 0
        let weights = F4(0.2126, 0.7152, 0.0722, 0)
        let pixels = frame.pixels, infos = frame.info, edges = edges, sets = sets
        let xBase = x * sx, yBase = y * sy
        for j in 0..<sy {
            let row = rows[yBase + j]
            for i in 0..<sx {
                let p = row + columns[xBase + i], info = infos[p]
                let index = min(Int(info.z), AsciiNodeSets.capacity - 1), node = sets[index]
                if hasInk {
                    result.tint += tints[index]
                    result.fill += node.y
                }
                if hasEdges {
                    let code = edges[p]
                    if code > 4 || (code > 0 && node.z < 0.5) { votes &+= 1 << (UInt32((code - 1) & 3) * 8) }
                    if code > 4 { result.silhouette &+= 1 }
                }
                let start = p * 4
                let color = F4(unit[Int(pixels[start])], unit[Int(pixels[start + 1])], unit[Int(pixels[start + 2])], 0) * node.x
                sum += color
                let parts = color * weights, luma = parts.x + parts.y + parts.z
                result.luma += luma
                result.squares += luma * luma
                if info.x == 255 { result.sky &+= 1 } else { result.depth += unit[Int(info.x)] }
                styles &+= 1 << (UInt64(min(info.y, 7)) * 8)
            }
        }
        result.sum = F3(sum.x, sum.y, sum.z)
        result.stylesBits = styles
        result.votesBits = votes
        return result
    }

    private func halo(_ cell: SIMD2<Float>) -> F3 {
        guard !glowSamples.isEmpty else { return .zero }
        var intensity: Float = 0, color = F3.zero
        for sample in glowSamples {
            let uv = (cell + 0.5 + SIMD2(sample.x, sample.y)) / grid
            let x = Int(min(Float(frame.width - 1), max(0, uv.x * Float(frame.width))))
            let y = Int(min(Float(frame.height - 1), max(0, uv.y * Float(frame.height))))
            if frame.info[y * frame.width + x].y == AsciiNodeStyle.glow.rawValue {
                intensity += sample.z
                color += frame.sample(uv)
            }
        }
        guard intensity > 0 else { return .zero }
        let rgb = simd_min(color / (intensity / 0.8), F3(repeating: 1))
        return AsciiColor.linear(rgb) * frame.config.glow * smooth(0, 0.5, intensity / 9.6)
    }

    @inline(__always)
    private func smooth(_ lo: Float, _ hi: Float, _ value: Float) -> Float {
        let t = ((value - lo) / (hi - lo)).clamped(0...1)
        return t * t * (3 - 2 * t)
    }

    @inline(__always)
    private func mix(_ a: F3, _ b: F3, _ t: Float) -> F3 { a + (b - a) * t }

    @inline(__always)
    private func slot(_ value: Float, _ count: Int) -> Int {
        value > 0 ? Int(min(value, Float(count - 1))) : 0
    }

    @inline(__always)
    private func hash(_ cell: SIMD2<Float>) -> Float {
        func fract(_ x: Float) -> Float { x - floor(x) }
        let x = fract(cell.x * 0.1031), y = fract(cell.y * 0.1031)
        let d = x * (y + 33.33) + y * (x + 33.33) + x * (x + 33.33)
        return fract(((x + d) + (y + d)) * (x + d))
    }

    private func sky(_ cell: SIMD2<Float>, _ seed: Float, _ skyPaper: F3, _ ink: inout F3, _ paper: inout F3) -> Int {
        paper = skyPaper
        guard seed < frame.config.stars, !glyphs.stars.isEmpty else { return 0 }
        let twinkle: Float = frame.config.animate ? 0.65 + 0.35 * sin(time * (1.3 + seed * 3) + seed * 40) : 1
        ink = AsciiColor.fromLinear(F3(0.86, 0.85, 0.80) * twinkle)
        return glyphs.starStart + slot(hash(cell + 17) * Float(glyphs.stars.count), glyphs.stars.count)
    }

    private func water(_ cell: SIMD2<Float>, _ seed: Float, _ level: Float, _ lightness: Float, _ ink: inout F3, _ paper: inout F3) -> Int {
        let wave: Float = frame.config.animate ? sin(time * 1.9 + cell.x * 0.55 + cell.y * 1.35 + seed * 2) : 0
        let fresnel = 0.38 + 0.12 * wave
        ink = mix(ink, F3(max(waterSky.x, ink.x), waterSky.y, waterSky.z), fresnel)
        paper = mix(paper, waterShade, fresnel * 0.6)
        ink.x = min(1, ink.x * (0.88 + 0.18 * wave))
        if frame.config.animate, lightness > 0.32, hash(cell + floor(time * 2.5 + seed * 7)) > 0.975 {
            ink.x = 0.97
            return glyphs.starStart + glyphs.stars.count - 1
        }
        let value = min(1, level + fresnel * 0.25) * Float(glyphs.water.count) + wave * 0.9 + 0.35
        return glyphs.waterStart + slot(value, glyphs.water.count)
    }

    private func grass(_ cell: SIMD2<Float>, _ seed: Float, _ level: Float, _ ink: inout F3) -> Int {
        var sway: Float = 0
        if frame.config.animate {
            sway = sin(time * 1.3 + cell.x * 0.35 + seed * 6.2831)
            let ripple = 0.8 * sin(time * 0.31 + cell.y * 0.13)
            let band = sin(cell.x * 0.09 - time * 1.1 + cell.y * 0.05 + ripple)
            let patch = 0.5 + 0.5 * sin(cell.y * 0.19 - cell.x * 0.03 + time * 0.37)
            let gust = smooth(0.955, 0.995, band) * smooth(0.3, 0.75, patch)
            if gust > 0.4, level > 0.12 {
                ink.x = min(1, ink.x + 0.07 * gust)
                return glyphs.edgeStart + 1
            }
        }
        let value = level * Float(glyphs.grass.count) + 0.3 * sway + (seed - 0.5) * 0.9
        return glyphs.grassStart + slot(value, glyphs.grass.count)
    }

    private func nearestInk(_ ink: F3) -> F3 {
        guard !palette.isEmpty else { return ink }
        var nearest = ink, distance = Float.greatestFiniteMagnitude
        for color in palette {
            let delta = (color - ink) * F3(1, 1.6, 1.6)
            let d = (delta * delta).sum()
            if d < distance { distance = d; nearest = color }
        }
        nearest.x += (ink.x - nearest.x) * 0.35
        return nearest
    }

    @inline(__always)
    private func shadeSamples(_ x: Int, _ y: Int, samples: AsciiCellSamples, skyPaper: F3, cache: inout ColorCache) -> AsciiCell3D {
        let config = frame.config, cell = SIMD2(Float(x), Float(y))
        let count = sx * sy, n = Float(count)
        let style = samples.style(count), isSky = samples.sky * 2 > count
        let glow = halo(cell)
        let avg: F3
        let lit: F3
        var lab: F3
        if cache.valid && samples.sum == cache.sum && glow == cache.glow {
            avg = cache.avg
            lit = cache.lit
            lab = cache.lab
        } else {
            avg = AsciiColor.linear(samples.sum / n)
            lit = avg * config.exposure
            lab = AsciiColor.fromLinear(lit + glow * 0.3)
            cache.valid = true
            cache.sum = samples.sum
            cache.glow = glow
            cache.avg = avg
            cache.lit = lit
            cache.lab = lab
        }
        let seed = hash(cell)
        var paper = lit * config.shade + glow * 0.1
        if isSky {
            if !(seed < config.stars && !glyphs.stars.isEmpty) {
                if cache.skyValid && samples.sum == cache.skySum && glow == cache.skyGlow {
                    return AsciiCell3D(linearInk: cache.skyInk, linearPaper: skyPaper, glyph: 0, mode: 0)
                }
                let shifted = AsciiColor.shifted(lab, config.hueShift)
                let ink = nearestInk(F3(min(1, shifted.x * 1.12 + 0.1), shifted.y * 1.2, shifted.z * 1.2))
                let linInk = AsciiColor.fromLab(ink)
                cache.skyValid = true
                cache.skySum = samples.sum
                cache.skyGlow = glow
                cache.skyInk = linInk
                return AsciiCell3D(linearInk: linInk, linearPaper: skyPaper, glyph: 0, mode: 0)
            }
            lab = AsciiColor.shifted(lab, config.hueShift)
            var ink = F3(min(1, lab.x * 1.12 + 0.1), lab.y * 1.2, lab.z * 1.2)
            let glyph = sky(cell, seed, skyPaper, &ink, &paper)
            ink = nearestInk(ink)
            return AsciiCell3D(linearInk: AsciiColor.fromLab(ink), linearPaper: paper, glyph: glyph, mode: 0)
        }
        let direction = samples.direction
        let depth = samples.depth / Float(max(1, count - samples.sky))
        let distance = depth >= 0.999 ? 1e6 : 8 * depth / max(1 - depth, 1e-3)
        if let range = config.fog {
            let amount = smooth(range.x, range.y, distance)
            lab = mix(lab, fogLab, amount)
            paper = mix(paper, fog * config.shade, amount)
        }
        lab = AsciiColor.shifted(lab, config.hueShift)
        let range = config.asciiAerialRange
        let far = config.aerial > 0 ? config.aerial * smooth(range.x, range.y, distance) : 0
        let outlined = config.outline > 0 && style != .plain && Float(samples.silhouette) >= threshold
        let mean = samples.luma / n
        let contrast = max(0, samples.squares / n - mean * mean).squareRoot()
        let activity = contrast * 2.2 + Float(samples.totalVotes) / n
        let calm = config.quiet > 0 && !outlined && style == .grass && activity < 0.05 + 0.17 * config.quiet
        var level = ((lab.x - 0.12) / 0.78).clamped(0...1) * (1 - 0.5 * far)
        var ink = F3(min(1, lab.x * 1.12 + 0.1), lab.y * 1.2, lab.z * 1.2)
        if style == .grass {
            let dim = config.groundDim
            level *= 1 - 0.4 * dim
            ink *= F3(1 - 0.45 * dim, 1 - 0.65 * dim, 1 - 0.65 * dim)
            paper *= 1 - 0.5 * dim
        }
        let fill = samples.fill / n
        if fill > 0 { paper = mix(paper, lit * 0.85, fill) }
        if style == .hero {
            let focus = config.focus
            level = min(1, level + 0.2 * focus)
            ink.x = min(1, ink.x + 0.12 * focus)
            ink *= F3(1, 1 + 0.4 * focus, 1 + 0.4 * focus)
            paper *= 1 + 0.8 * focus
        }

        var glyph = slot(level * Float(glyphs.ramp.count), glyphs.ramp.count)
        var mode: Float = 0
        switch style {
        case .water:
            glyph = water(cell, seed, level, lab.x, &ink, &paper)
        case .grass:
            glyph = grass(cell, seed, level, &ink)
            if calm {
                let quiet = config.quiet
                if glyph != glyphs.edgeStart + 1 {
                    let density = 0.5 - 0.43 * quiet
                    glyph = glyphs.quietStart + (seed < density ? (hash(cell + 5) < 0.6 ? 1 : 2) : 0)
                    ink.x += (AsciiColor.fromLinearL(paper) + 0.16 - ink.x) * (0.45 * quiet)
                }
                paper = mix(paper, lit * max(config.shade, 0.1), 0.35 * quiet)
            }
        case .glow:
            glyph = glyphs.ramp.count - 1
            ink = F3(max(0.82, ink.x), ink.y * 1.25, ink.z * 1.25)
            paper = avg * 0.55
        case .plain:
            mode = 1
        default:
            break
        }
        if config.edges, !calm, style != .glow, style != .plain, Float(samples.voteCount(direction)) >= threshold {
            glyph = glyphs.edgeStart + direction
        }
        if outlined {
            glyph = glyphs.edgeStart + direction
            ink = mix(ink, outline ?? F3(0.97, ink.y * 0.45, ink.z * 0.45), config.outline)
            paper *= 1 - 0.6 * config.outline
        }
        if far > 0 {
            var faded = AsciiColor.fromLinear(paper)
            faded *= F3(1, 1 - 0.75 * far, 1 - 0.75 * far)
            paper = AsciiColor.fromLab(faded)
            ink *= F3(1, 1 - 0.85 * far, 1 - 0.85 * far)
            ink.x += (faded.x + 0.16 - ink.x) * (0.55 * far)
        }
        let tint = samples.tint
        if tint.w > 0 { ink = mix(ink, F3(tint.x, tint.y, tint.z) / tint.w, min(1, tint.w / n)) }
        if fine, samples.silhouette > 0, mode == 0 {
            glyph = glyphs.edgeStart + direction
            ink = F3(max(ink.x, 0.93), ink.y * 0.4, ink.z * 0.4)
        }
        ink = nearestInk(ink)
        if fill > 0.25 && style != .glow {
            let base = AsciiColor.fromLinearL(paper)
            if base > 0.55 {
                ink.x = min(ink.x, base - 0.3)
            } else if !(outlined && outline != nil) {
                ink.x = max(ink.x, base + 0.14)
            }
        } else if !(outlined && outline != nil) {
            let maxChan = max(paper.x, max(paper.y, paper.z))
            let lim = (ink.x - 0.14) * 0.995
            if !(lim > 0 && maxChan <= lim * lim * lim) {
                let base = AsciiColor.fromLinearL(paper)
                ink.x = max(ink.x, base + 0.14)
            }
        }
        if !fine, mode == 0, frame.fineLevel > 1, samples.detail * 2 >= count,
           frame.fineRects.prefix(AsciiGrid3D.maxFineRects).contains(where: { cell.x >= $0.x && cell.x < $0.z && cell.y >= $0.y && cell.y < $0.w }) {
            mode = 0.5
        }
        return AsciiCell3D(linearInk: AsciiColor.fromLab(ink), linearPaper: paper, glyph: glyph, mode: mode)
    }
}
