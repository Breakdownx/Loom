import Foundation
import LoomSIMD

struct AsciiEdges3D {
    fileprivate struct Blur {
        var narrow = F4.zero
        var wide = F4.zero
    }

    fileprivate struct Signs {
        var depth = F4.zero
        var facing = F4.zero
        var detail = F4.zero

        @inline(__always) static func weighted(_ a: Signs, _ b: Signs, _ c: Signs) -> Signs {
            Signs(depth: a.depth + 2 * b.depth + c.depth, facing: a.facing + 2 * b.facing + c.facing, detail: a.detail + 2 * b.detail + c.detail)
        }

        @inline(__always) static func - (a: Signs, b: Signs) -> Signs {
            Signs(depth: a.depth - b.depth, facing: a.facing - b.facing, detail: a.detail - b.detail)
        }

        @inline(__always) func before(_ next: Signs) -> Signs {
            Signs(depth: AsciiEdges3D.before(depth, next.depth), facing: AsciiEdges3D.before(facing, next.facing), detail: AsciiEdges3D.before(detail, next.detail))
        }

        @inline(__always) func after(_ next: Signs) -> Signs {
            Signs(depth: AsciiEdges3D.after(depth, next.depth), facing: AsciiEdges3D.after(facing, next.facing), detail: AsciiEdges3D.after(detail, next.detail))
        }

        @inline(__always) mutating func extend(from lane: Int) {
            for i in lane + 1..<4 { (depth[i], facing[i], detail[i]) = (depth[lane], facing[lane], detail[lane]) }
        }
    }

    struct Scratch {
        fileprivate var blurs: [Blur] = []
        fileprivate var signs: [Signs] = []
        fileprivate var across: [Signs] = []

        var bytes: Int {
            blurs.capacity * MemoryLayout<Blur>.stride
                + (signs.capacity + across.capacity) * MemoryLayout<Signs>.stride
        }

        mutating func prepare(packs: Int) {
            let bCount = packs * 5
            if blurs.count != bCount { blurs = Array(repeating: Blur(), count: bCount) }
            let sCount = (packs + 2) * 3
            if signs.count != sCount { signs = Array(repeating: Signs(), count: sCount) }
            let aCount = packs * 3
            if across.count != aCount { across = Array(repeating: Signs(), count: aCount) }
        }

        mutating func clear() {
            blurs = []
            signs = []
            across = []
        }
    }

    private let frame: AsciiInput3D
    private let width: Int
    private let height: Int
    private let packs: Int
    private let lastLane: Int
    private var scratch: Scratch

    init(_ frame: AsciiInput3D) {
        (self.frame, width, height) = (frame, frame.width, frame.height)
        (packs, lastLane) = ((frame.width + 3) / 4, (frame.width - 1) & 3)
        var s = Scratch()
        s.prepare(packs: packs)
        scratch = s
    }

    static func run(_ frame: AsciiInput3D, scratch: inout Scratch, into edges: inout [UInt8]) {
        let packs = (frame.width + 3) / 4
        scratch.prepare(packs: packs)
        var search = AsciiEdges3D(frame, packs: packs, scratch: scratch)
        scratch = Scratch()
        search.find(into: &edges)
        scratch = search.scratch
    }

    private init(_ frame: AsciiInput3D, packs: Int, scratch: Scratch) {
        (self.frame, width, height) = (frame, frame.width, frame.height)
        self.packs = packs
        lastLane = (frame.width - 1) & 3
        self.scratch = scratch
    }

    @inline(__always) private static func before(_ a: F4, _ b: F4) -> F4 { F4(a.w, b.x, b.y, b.z) }
    @inline(__always) private static func after(_ a: F4, _ b: F4) -> F4 { F4(a.y, a.z, a.w, b.x) }
    @inline(__always) private static func vmax(_ a: F4, _ b: F4) -> F4 { a.replacing(with: b, where: b .> a) }
    @inline(__always) private static func vabs(_ a: F4) -> F4 { a.replacing(with: -a, where: a .< 0) }

    @inline(__always)
    private static func direction(_ x: Float, _ y: Float) -> UInt8 {
        let ax = abs(x), ay = abs(y)
        let lo = 0.4141 * ax, hi = 2.4145 * ax
        if (ay < lo) || (ay > hi) || (ay > 0.4143 * ax && ay < 2.4140 * ax) {
            let diag: UInt8 = ((x.bitPattern ^ y.bitPattern) & 0x8000_0000) == 0 ? 1 : 3
            return ay < lo ? 0 : (ay > hi ? 2 : diag)
        }
        let angle = atan2(y, x)
        return UInt8((angle < 0 ? angle + 3.1415927 : angle) / 0.7853982 + 0.5) & 3
    }

    @inline(__always)
    private static func detailEdges4(_ xd: F4, _ yd: F4, active: SIMDMask<SIMD4<Int32>>) -> UInt32 {
        let ax = vabs(xd), ay = vabs(yd)
        let same = (xd .>= 0) .== (yd .>= 0)
        var edge = SIMD4<UInt32>(repeating: 4)
        edge.replace(with: 2, where: same)
        edge.replace(with: 1, where: ay .< 0.4141 * ax)
        edge.replace(with: 3, where: ay .> 2.4145 * ax)
        edge.replace(with: 0, where: .!active)
        return edge[0] | (edge[1] << 8) | (edge[2] << 16) | (edge[3] << 24)
    }

    #if compiler(>=6.4) && _endian(little)
    @available(macOS 26.0, *)
    @inline(__always)
    private static func lumaWords(_ v: SIMD4<UInt32>) -> F4 {
        (F4(v & 255) / 255) * 0.2126 + (F4((v &>> 8) & 255) / 255) * 0.7152 + (F4((v &>> 16) & 255) / 255) * 0.0722
    }

    @available(macOS 26.0, *)
    @inline(__always)
    private static func lumaSpanFull(_ pix32: Span<UInt32>, at p: Int) -> F4 {
        lumaWords(SIMD4<UInt32>(pix32[p], pix32[p + 1], pix32[p + 2], pix32[p + 3]))
    }

    @available(macOS 26.0, *)
    @inline(__always)
    private static func lumaSpanTail(_ pix32: Span<UInt32>, at p: Int, last: Int) -> F4 {
        lumaWords(SIMD4<UInt32>(pix32[p], pix32[min(p + 1, last)], pix32[min(p + 2, last)], pix32[min(p + 3, last)]))
    }

    @available(macOS 26.0, *)
    @inline(__always)
    private static func blurRowAligned(
        _ row: Int, width: Int, packs: Int, pix32: Span<UInt32>,
        blurs: inout MutableSpan<Blur>
    ) {
        let start = row * width, out = (row % 5) * packs, fullPacks = packs - 1
        var middle = lumaSpanFull(pix32, at: start)
        var last = F4(repeating: middle.x)
        var p = start + 4
        for pack in 0..<fullPacks {
            let next = lumaSpanFull(pix32, at: p)
            let a = F4(last.z, last.w, middle.x, middle.y), b = before(last, middle)
            let d = after(middle, next), e = F4(middle.z, middle.w, next.x, next.y)
            blurs[out + pack] = Blur(narrow: (b + 2 * middle + d) * 0.25, wide: (a + 4 * b + 6 * middle + 4 * d + e) * 0.0625)
            (last, middle) = (middle, next)
            p += 4
        }
        let next = F4(repeating: middle.w)
        let a = F4(last.z, last.w, middle.x, middle.y), b = before(last, middle)
        let d = after(middle, next), e = F4(middle.z, middle.w, next.x, next.y)
        blurs[out + fullPacks] = Blur(narrow: (b + 2 * middle + d) * 0.25, wide: (a + 4 * b + 6 * middle + 4 * d + e) * 0.0625)
    }

    @available(macOS 26.0, *)
    @inline(__always)
    private static func makeSignAligned(
        pack: Int, a: Int, b: Int, c: Int, d: Int, e: Int, source: Int,
        blurs: borrowing MutableSpan<Blur>, info32: Span<UInt32>, depths: Span<Float>
    ) -> Signs {
        let above = blurs[b + pack], middle = blurs[c + pack], below = blurs[d + pack]
        let fine: F4 = (above.narrow + 2 * middle.narrow + below.narrow) * 0.25
        let side: F4 = blurs[a + pack].wide + 4 * above.wide + 4 * below.wide + blurs[e + pack].wide
        let soft: F4 = (side + 6 * middle.wide) * 0.0625
        let p = source + pack * 4
        let iv = SIMD4<UInt32>(info32[p], info32[p + 1], info32[p + 2], info32[p + 3])
        return Signs(
            depth: F4(depths[p], depths[p + 1], depths[p + 2], depths[p + 3]),
            facing: F4(iv &>> 24) / 255,
            detail: F4.zero.replacing(with: 1, where: fine - soft .> 0.004)
        )
    }

    @available(macOS 26.0, *)
    @inline(__always)
    private static func loadRowAligned(
        _ row: Int, width: Int, height: Int, packs: Int,
        blurs: borrowing MutableSpan<Blur>, info32: Span<UInt32>, depths: Span<Float>,
        signs: inout MutableSpan<Signs>, across: inout MutableSpan<Signs>
    ) {
        let source = row * width, slot = row % 3, out = slot * (packs + 2), acrossBase = slot * packs
        let fullPacks = packs - 1
        let a = (max(0, row - 2) % 5) * packs, b = (max(0, row - 1) % 5) * packs
        let c = (row % 5) * packs, d = (min(height - 1, row + 1) % 5) * packs, e = (min(height - 1, row + 2) % 5) * packs
        var middle = makeSignAligned(pack: 0, a: a, b: b, c: c, d: d, e: e, source: source, blurs: blurs, info32: info32, depths: depths)
        var last = Signs(depth: F4(repeating: middle.depth.x), facing: F4(repeating: middle.facing.x), detail: F4(repeating: middle.detail.x))
        signs[out] = last
        signs[out + 1] = middle
        for pack in 0..<fullPacks {
            let next = makeSignAligned(pack: pack + 1, a: a, b: b, c: c, d: d, e: e, source: source, blurs: blurs, info32: info32, depths: depths)
            signs[out + pack + 2] = next
            across[acrossBase + pack] = .weighted(last.before(middle), middle, middle.after(next))
            (last, middle) = (middle, next)
        }
        let end = Signs(depth: F4(repeating: middle.depth.w), facing: F4(repeating: middle.facing.w), detail: F4(repeating: middle.detail.w))
        signs[out + packs + 1] = end
        across[acrossBase + fullPacks] = .weighted(last.before(middle), middle, middle.after(end))
    }

    @available(macOS 26.0, *)
    @inline(__always)
    private static func traceRowAligned(
        _ row: Int, width: Int, height: Int, packs: Int,
        signs: borrowing MutableSpan<Signs>, across: borrowing MutableSpan<Signs>, info32: Span<UInt32>,
        eWords: inout MutableSpan<UInt32>
    ) {
        let above = max(row - 1, 0) % 3, below = min(row + 1, height - 1) % 3, stride = packs + 2
        let top = above * stride, middle = (row % 3) * stride, bottom = below * stride
        let aboveAcross = above * packs, belowAcross = below * packs, rowPack = row * packs, rowStart = row * width
        var last = Signs.weighted(signs[top], signs[middle], signs[bottom])
        var high = signs[top + 1], centre = signs[middle + 1], low = signs[bottom + 1], before = signs[middle]
        var column = Signs.weighted(high, centre, low)
        let creaseThreshold = F4(repeating: 0.55 * 0.55), detailThreshold = F4(repeating: 2.25), minGap = F4(repeating: 1e-6)
        let waterRaw = UInt32(AsciiNodeStyle.water.rawValue), grassRaw = UInt32(AsciiNodeStyle.grass.rawValue)
        for pack in 0..<packs {
            let nextHigh = signs[top + pack + 2], next = signs[middle + pack + 2], nextLow = signs[bottom + pack + 2]
            let nextColumn = Signs.weighted(nextHigh, next, nextLow)
            let x = column.after(nextColumn) - last.before(column)
            let y = across[belowAcross + pack] - across[aboveAcross + pack]
            let depth = centre.depth, left = Self.before(before.depth, depth), right = Self.after(depth, next.depth)
            let bend: F4 = 4 * depth - high.depth - low.depth - left - right
            let farthest: F4 = vmax(vmax(high.depth, low.depth), vmax(left, right))
            let near: F4 = 0.6 * vmax(minGap, 1 - vmax(depth, farthest))
            let depthStrength: F4 = x.depth * x.depth + y.depth * y.depth
            let facingStrength: F4 = x.facing * x.facing + y.facing * y.facing
            let detailStrength: F4 = x.detail * x.detail + y.detail * y.detail
            let outlined = (vabs(bend) .> near) .& (depthStrength .> 0)
            let creased = (facingStrength .> creaseThreshold) .& (depth .< 1)
            let detailed = detailStrength .> detailThreshold
            (last, column, high, before, centre, low) = (column, nextColumn, nextHigh, centre, next, nextLow)
            if !any(outlined .| creased) {
                if !any(detailed) {
                    eWords[rowPack + pack] = 0
                    continue
                }
                let start = rowStart + pack * 4
                let iv = SIMD4<UInt32>(info32[start], info32[start + 1], info32[start + 2], info32[start + 3])
                let st = (iv &>> 8) & 255
                let active = detailed .& (st .!= waterRaw) .& (st .!= grassRaw)
                eWords[rowPack + pack] = any(active) ? detailEdges4(x.detail, y.detail, active: active) : 0
                continue
            }
            let start = rowStart + pack * 4
            var w0: UInt32 = 0
            for lane in 0..<4 {
                let v: UInt8
                if outlined[lane] {
                    v = 5 + direction(x.depth[lane], y.depth[lane])
                } else if creased[lane] {
                    v = 1 + direction(x.facing[lane], y.facing[lane])
                } else if detailed[lane] {
                    let style = (info32[start + lane] >> 8) & 255
                    v = (style != waterRaw && style != grassRaw) ? 1 + direction(x.detail[lane], y.detail[lane]) : 0
                } else {
                    v = 0
                }
                w0 |= UInt32(v) << (UInt32(lane) * 8)
            }
            eWords[rowPack + pack] = w0
        }
    }

    @available(macOS 26.0, *)
    private static func blurRowSpan(
        _ row: Int, width: Int, packs: Int, pix32: Span<UInt32>,
        blurs: inout MutableSpan<Blur>
    ) {
        let start = row * width, out = (row % 5) * packs
        let lastIdx = start + width - 1, fullPacks = packs - 1
        var middle = fullPacks > 0 ? lumaSpanFull(pix32, at: start) : lumaSpanTail(pix32, at: start, last: lastIdx)
        var last = F4(repeating: middle.x)
        var p = start + 4
        for pack in 0..<fullPacks {
            let next = pack + 1 < fullPacks ? lumaSpanFull(pix32, at: p) : lumaSpanTail(pix32, at: p, last: lastIdx)
            let a = F4(last.z, last.w, middle.x, middle.y), b = before(last, middle)
            let d = after(middle, next), e = F4(middle.z, middle.w, next.x, next.y)
            blurs[out + pack] = Blur(narrow: (b + 2 * middle + d) * 0.25, wide: (a + 4 * b + 6 * middle + 4 * d + e) * 0.0625)
            (last, middle) = (middle, next)
            p += 4
        }
        let next = F4(repeating: middle.w)
        let a = F4(last.z, last.w, middle.x, middle.y), b = before(last, middle)
        let d = after(middle, next), e = F4(middle.z, middle.w, next.x, next.y)
        blurs[out + fullPacks] = Blur(narrow: (b + 2 * middle + d) * 0.25, wide: (a + 4 * b + 6 * middle + 4 * d + e) * 0.0625)
    }

    @available(macOS 26.0, *)
    @inline(__always)
    private static func makeSignSpan(
        pack: Int, a: Int, b: Int, c: Int, d: Int, e: Int, source: Int, full: Bool, lastIdx: Int,
        blurs: borrowing MutableSpan<Blur>, info32: Span<UInt32>, depths: Span<Float>
    ) -> Signs {
        let above = blurs[b + pack], middle = blurs[c + pack], below = blurs[d + pack]
        let fine: F4 = (above.narrow + 2 * middle.narrow + below.narrow) * 0.25
        let side: F4 = blurs[a + pack].wide + 4 * above.wide + 4 * below.wide + blurs[e + pack].wide
        let soft: F4 = (side + 6 * middle.wide) * 0.0625
        let p = source + pack * 4
        let depth: F4
        let facing: F4
        if full {
            let iv = SIMD4<UInt32>(info32[p], info32[p + 1], info32[p + 2], info32[p + 3])
            facing = F4(iv &>> 24) / 255
            depth = F4(depths[p], depths[p + 1], depths[p + 2], depths[p + 3])
        } else {
            let q = min(p + 1, lastIdx), r = min(p + 2, lastIdx), s = min(p + 3, lastIdx)
            let iv = SIMD4<UInt32>(info32[p], info32[q], info32[r], info32[s])
            facing = F4(iv &>> 24) / 255
            depth = F4(depths[p], depths[q], depths[r], depths[s])
        }
        return Signs(depth: depth, facing: facing, detail: F4.zero.replacing(with: 1, where: fine - soft .> 0.004))
    }

    @available(macOS 26.0, *)
    private static func loadRowSpan(
        _ row: Int, width: Int, height: Int, packs: Int, lastLane: Int,
        blurs: borrowing MutableSpan<Blur>, info32: Span<UInt32>, depths: Span<Float>,
        signs: inout MutableSpan<Signs>, across: inout MutableSpan<Signs>
    ) {
        let source = row * width, slot = row % 3, out = slot * (packs + 2), acrossBase = slot * packs
        let lastIdx = source + width - 1, fullPacks = packs - 1
        func line(_ y: Int) -> Int { (min(height - 1, max(0, y)) % 5) * packs }
        let a = line(row - 2), b = line(row - 1), c = line(row), d = line(row + 1), e = line(row + 2)
        var middle = makeSignSpan(pack: 0, a: a, b: b, c: c, d: d, e: e, source: source, full: fullPacks > 0, lastIdx: lastIdx, blurs: blurs, info32: info32, depths: depths)
        if fullPacks == 0 { middle.extend(from: lastLane) }
        var last = Signs(depth: F4(repeating: middle.depth.x), facing: F4(repeating: middle.facing.x), detail: F4(repeating: middle.detail.x))
        signs[out] = last
        signs[out + 1] = middle
        for pack in 0..<fullPacks {
            var next = makeSignSpan(pack: pack + 1, a: a, b: b, c: c, d: d, e: e, source: source, full: pack + 1 < fullPacks, lastIdx: lastIdx, blurs: blurs, info32: info32, depths: depths)
            if pack + 1 == fullPacks { next.extend(from: lastLane) }
            signs[out + pack + 2] = next
            across[acrossBase + pack] = .weighted(last.before(middle), middle, middle.after(next))
            (last, middle) = (middle, next)
        }
        let end = Signs(depth: F4(repeating: middle.depth.w), facing: F4(repeating: middle.facing.w), detail: F4(repeating: middle.detail.w))
        signs[out + packs + 1] = end
        across[acrossBase + fullPacks] = .weighted(last.before(middle), middle, middle.after(end))
    }

    @available(macOS 26.0, *)
    private static func traceRowSpan(
        _ row: Int, width: Int, height: Int, packs: Int, lastLane: Int,
        signs: borrowing MutableSpan<Signs>, across: borrowing MutableSpan<Signs>, info32: Span<UInt32>,
        edges: inout MutableSpan<UInt8>
    ) {
        let above = max(row - 1, 0) % 3, below = min(row + 1, height - 1) % 3, stride = packs + 2
        let top = above * stride, middle = (row % 3) * stride, bottom = below * stride
        let aboveAcross = above * packs, belowAcross = below * packs
        let rowStart = row * width, fullPacks = packs - 1
        var last = Signs.weighted(signs[top], signs[middle], signs[bottom])
        var high = signs[top + 1], centre = signs[middle + 1], low = signs[bottom + 1], before = signs[middle]
        var column = Signs.weighted(high, centre, low)
        let creaseThreshold = F4(repeating: 0.55 * 0.55), detailThreshold = F4(repeating: 2.25), minGap = F4(repeating: 1e-6)
        let waterRaw = UInt32(AsciiNodeStyle.water.rawValue), grassRaw = UInt32(AsciiNodeStyle.grass.rawValue)
        for pack in 0..<packs {
            let nextHigh = signs[top + pack + 2], next = signs[middle + pack + 2], nextLow = signs[bottom + pack + 2]
            let nextColumn = Signs.weighted(nextHigh, next, nextLow)
            let x = column.after(nextColumn) - last.before(column)
            let y = across[belowAcross + pack] - across[aboveAcross + pack]
            let depth = centre.depth, left = Self.before(before.depth, depth), right = Self.after(depth, next.depth)
            let bend: F4 = 4 * depth - high.depth - low.depth - left - right
            let farthest: F4 = vmax(vmax(high.depth, low.depth), vmax(left, right))
            let near: F4 = 0.6 * vmax(minGap, 1 - vmax(depth, farthest))
            let depthStrength: F4 = x.depth * x.depth + y.depth * y.depth
            let facingStrength: F4 = x.facing * x.facing + y.facing * y.facing
            let detailStrength: F4 = x.detail * x.detail + y.detail * y.detail
            let outlined = (vabs(bend) .> near) .& (depthStrength .> 0)
            let creased = (facingStrength .> creaseThreshold) .& (depth .< 1)
            let detailed = detailStrength .> detailThreshold
            (last, column, high, before, centre, low) = (column, nextColumn, nextHigh, centre, next, nextLow)
            guard any(outlined .| creased .| detailed) else { continue }
            let start = rowStart + pack * 4
            let laneCount = pack < fullPacks ? 4 : lastLane + 1
            for lane in 0..<laneCount {
                if outlined[lane] {
                    edges[start + lane] = 5 + direction(x.depth[lane], y.depth[lane])
                } else if creased[lane] {
                    edges[start + lane] = 1 + direction(x.facing[lane], y.facing[lane])
                } else if detailed[lane] {
                    let style = (info32[start + lane] >> 8) & 255
                    if style != waterRaw, style != grassRaw {
                        edges[start + lane] = 1 + direction(x.detail[lane], y.detail[lane])
                    }
                }
            }
        }
    }

    @available(macOS 26.0, *)
    private mutating func findSpan(into edges: inout [UInt8]) {
        let f = frame, w = width, h = height, p = packs, lane = lastLane
        var blurs = scratch.blurs; scratch.blurs = []
        var signs = scratch.signs; scratch.signs = []
        var across = scratch.across; scratch.across = []
        defer {
            scratch.blurs = blurs
            scratch.signs = signs
            scratch.across = across
        }
        let pix32 = Span<UInt32>(viewing: f.pixels.span.bytes)
        let info32 = Span<UInt32>(viewing: f.info.span.bytes)
        let depths = f.depth.span
        var blursSpan = blurs.mutableSpan
        var signsSpan = signs.mutableSpan
        var acrossSpan = across.mutableSpan
        var edgesSpan = edges.mutableSpan
        if w & 3 == 0 {
            var eBytes = edgesSpan.mutableBytes
            var eWords = MutableSpan<UInt32>(mutating: &eBytes)
            for row in 0..<min(2, h) {
                Self.blurRowAligned(row, width: w, packs: p, pix32: pix32, blurs: &blursSpan)
            }
            for row in 0..<h {
                if row + 2 < h {
                    Self.blurRowAligned(row + 2, width: w, packs: p, pix32: pix32, blurs: &blursSpan)
                }
                Self.loadRowAligned(row, width: w, height: h, packs: p, blurs: blursSpan, info32: info32, depths: depths, signs: &signsSpan, across: &acrossSpan)
                if row > 0 {
                    Self.traceRowAligned(row - 1, width: w, height: h, packs: p, signs: signsSpan, across: acrossSpan, info32: info32, eWords: &eWords)
                }
            }
            Self.traceRowAligned(h - 1, width: w, height: h, packs: p, signs: signsSpan, across: acrossSpan, info32: info32, eWords: &eWords)
            return
        }
        for i in 0..<edgesSpan.count { edgesSpan[i] = 0 }
        for row in 0..<min(2, h) {
            Self.blurRowSpan(row, width: w, packs: p, pix32: pix32, blurs: &blursSpan)
        }
        for row in 0..<h {
            if row + 2 < h {
                Self.blurRowSpan(row + 2, width: w, packs: p, pix32: pix32, blurs: &blursSpan)
            }
            Self.loadRowSpan(row, width: w, height: h, packs: p, lastLane: lane, blurs: blursSpan, info32: info32, depths: depths, signs: &signsSpan, across: &acrossSpan)
            if row > 0 {
                Self.traceRowSpan(row - 1, width: w, height: h, packs: p, lastLane: lane, signs: signsSpan, across: acrossSpan, info32: info32, edges: &edgesSpan)
            }
        }
        Self.traceRowSpan(h - 1, width: w, height: h, packs: p, lastLane: lane, signs: signsSpan, across: acrossSpan, info32: info32, edges: &edgesSpan)
    }
    #endif

    @inline(__always)
    private static func lumaPackFull(_ pixels: [UInt8], at p: Int, lr: [Float], lg: [Float], lb: [Float]) -> F4 {
        F4(
            lr[Int(pixels[p])] + lg[Int(pixels[p + 1])] + lb[Int(pixels[p + 2])],
            lr[Int(pixels[p + 4])] + lg[Int(pixels[p + 5])] + lb[Int(pixels[p + 6])],
            lr[Int(pixels[p + 8])] + lg[Int(pixels[p + 9])] + lb[Int(pixels[p + 10])],
            lr[Int(pixels[p + 12])] + lg[Int(pixels[p + 13])] + lb[Int(pixels[p + 14])]
        )
    }

    @inline(__always)
    private static func lumaPackTail(_ pixels: [UInt8], at p: Int, last: Int, lr: [Float], lg: [Float], lb: [Float]) -> F4 {
        let b = min(p + 4, last), c = min(p + 8, last), d = min(p + 12, last)
        return F4(
            lr[Int(pixels[p])] + lg[Int(pixels[p + 1])] + lb[Int(pixels[p + 2])],
            lr[Int(pixels[b])] + lg[Int(pixels[b + 1])] + lb[Int(pixels[b + 2])],
            lr[Int(pixels[c])] + lg[Int(pixels[c + 1])] + lb[Int(pixels[c + 2])],
            lr[Int(pixels[d])] + lg[Int(pixels[d + 1])] + lb[Int(pixels[d + 2])]
        )
    }

    private mutating func blur(_ row: Int, lr: [Float], lg: [Float], lb: [Float]) {
        let pixels = frame.pixels, start = row * width, out = (row % 5) * packs
        let lastByte = (start + width - 1) * 4, fullPacks = packs - 1, firstP = start * 4
        var middle = fullPacks > 0 ? Self.lumaPackFull(pixels, at: firstP, lr: lr, lg: lg, lb: lb) : Self.lumaPackTail(pixels, at: firstP, last: lastByte, lr: lr, lg: lg, lb: lb)
        var last = F4(repeating: middle.x)
        var p = firstP + 16
        for pack in 0..<fullPacks {
            let next = pack + 1 < fullPacks ? Self.lumaPackFull(pixels, at: p, lr: lr, lg: lg, lb: lb) : Self.lumaPackTail(pixels, at: p, last: lastByte, lr: lr, lg: lg, lb: lb)
            let a = F4(last.z, last.w, middle.x, middle.y), b = Self.before(last, middle)
            let d = Self.after(middle, next), e = F4(middle.z, middle.w, next.x, next.y)
            scratch.blurs[out + pack] = Blur(narrow: (b + 2 * middle + d) * 0.25, wide: (a + 4 * b + 6 * middle + 4 * d + e) * 0.0625)
            (last, middle) = (middle, next)
            p += 16
        }
        let next = F4(repeating: middle.w)
        let a = F4(last.z, last.w, middle.x, middle.y), b = Self.before(last, middle)
        let d = Self.after(middle, next), e = F4(middle.z, middle.w, next.x, next.y)
        scratch.blurs[out + fullPacks] = Blur(narrow: (b + 2 * middle + d) * 0.25, wide: (a + 4 * b + 6 * middle + 4 * d + e) * 0.0625)
    }

    @inline(__always)
    private func makeSign(pack: Int, a: Int, b: Int, c: Int, d: Int, e: Int, source: Int, full: Bool, lastIdx: Int, unit: [Float]) -> Signs {
        let above = scratch.blurs[b + pack], middle = scratch.blurs[c + pack], below = scratch.blurs[d + pack]
        let fine: F4 = (above.narrow + 2 * middle.narrow + below.narrow) * 0.25
        let side: F4 = scratch.blurs[a + pack].wide + 4 * above.wide + 4 * below.wide + scratch.blurs[e + pack].wide
        let soft: F4 = (side + 6 * middle.wide) * 0.0625
        let p = source + pack * 4, infos = frame.info, depths = frame.depth
        let depth: F4
        let facing: F4
        if full {
            facing = F4(unit[Int(infos[p].w)], unit[Int(infos[p + 1].w)], unit[Int(infos[p + 2].w)], unit[Int(infos[p + 3].w)])
            depth = F4(depths[p], depths[p + 1], depths[p + 2], depths[p + 3])
        } else {
            let q = min(p + 1, lastIdx), r = min(p + 2, lastIdx), s = min(p + 3, lastIdx)
            facing = F4(unit[Int(infos[p].w)], unit[Int(infos[q].w)], unit[Int(infos[r].w)], unit[Int(infos[s].w)])
            depth = F4(depths[p], depths[q], depths[r], depths[s])
        }
        return Signs(depth: depth, facing: facing, detail: F4.zero.replacing(with: 1, where: fine - soft .> 0.004))
    }

    private mutating func load(_ row: Int, unit: [Float]) {
        let source = row * width, slot = row % 3, out = slot * (packs + 2), acrossBase = slot * packs
        let lastIdx = source + width - 1, fullPacks = packs - 1
        func line(_ y: Int) -> Int { (min(height - 1, max(0, y)) % 5) * packs }
        let a = line(row - 2), b = line(row - 1), c = line(row), d = line(row + 1), e = line(row + 2)
        var middle = makeSign(pack: 0, a: a, b: b, c: c, d: d, e: e, source: source, full: fullPacks > 0, lastIdx: lastIdx, unit: unit)
        if fullPacks == 0 { middle.extend(from: lastLane) }
        var last = Signs(depth: F4(repeating: middle.depth.x), facing: F4(repeating: middle.facing.x), detail: F4(repeating: middle.detail.x))
        scratch.signs[out] = last
        scratch.signs[out + 1] = middle
        for pack in 0..<fullPacks {
            var next = makeSign(pack: pack + 1, a: a, b: b, c: c, d: d, e: e, source: source, full: pack + 1 < fullPacks, lastIdx: lastIdx, unit: unit)
            if pack + 1 == fullPacks { next.extend(from: lastLane) }
            scratch.signs[out + pack + 2] = next
            scratch.across[acrossBase + pack] = .weighted(last.before(middle), middle, middle.after(next))
            (last, middle) = (middle, next)
        }
        let end = Signs(depth: F4(repeating: middle.depth.w), facing: F4(repeating: middle.facing.w), detail: F4(repeating: middle.detail.w))
        scratch.signs[out + packs + 1] = end
        scratch.across[acrossBase + fullPacks] = .weighted(last.before(middle), middle, middle.after(end))
    }

    private func trace(_ row: Int, _ edges: inout [UInt8]) {
        let above = max(row - 1, 0) % 3, below = min(row + 1, height - 1) % 3, stride = packs + 2
        let top = above * stride, middle = (row % 3) * stride, bottom = below * stride
        let aboveAcross = above * packs, belowAcross = below * packs
        let rowStart = row * width, fullPacks = packs - 1, infos = frame.info
        var last = Signs.weighted(scratch.signs[top], scratch.signs[middle], scratch.signs[bottom])
        var high = scratch.signs[top + 1], centre = scratch.signs[middle + 1], low = scratch.signs[bottom + 1], before = scratch.signs[middle]
        var column = Signs.weighted(high, centre, low)
        let creaseThreshold = F4(repeating: 0.55 * 0.55), detailThreshold = F4(repeating: 2.25), minGap = F4(repeating: 1e-6)
        let waterRaw = AsciiNodeStyle.water.rawValue, grassRaw = AsciiNodeStyle.grass.rawValue
        for pack in 0..<packs {
            let nextHigh = scratch.signs[top + pack + 2], next = scratch.signs[middle + pack + 2], nextLow = scratch.signs[bottom + pack + 2]
            let nextColumn = Signs.weighted(nextHigh, next, nextLow)
            let x = column.after(nextColumn) - last.before(column)
            let y = scratch.across[belowAcross + pack] - scratch.across[aboveAcross + pack]
            let depth = centre.depth, left = Self.before(before.depth, depth), right = Self.after(depth, next.depth)
            let bend: F4 = 4 * depth - high.depth - low.depth - left - right
            let farthest: F4 = Self.vmax(Self.vmax(high.depth, low.depth), Self.vmax(left, right))
            let near: F4 = 0.6 * Self.vmax(minGap, 1 - Self.vmax(depth, farthest))
            let depthStrength: F4 = x.depth * x.depth + y.depth * y.depth
            let facingStrength: F4 = x.facing * x.facing + y.facing * y.facing
            let detailStrength: F4 = x.detail * x.detail + y.detail * y.detail
            let outlined = (Self.vabs(bend) .> near) .& (depthStrength .> 0)
            let creased = (facingStrength .> creaseThreshold) .& (depth .< 1)
            let detailed = detailStrength .> detailThreshold
            (last, column, high, before, centre, low) = (column, nextColumn, nextHigh, centre, next, nextLow)
            guard any(outlined .| creased .| detailed) else { continue }
            let start = rowStart + pack * 4
            let laneCount = pack < fullPacks ? 4 : lastLane + 1
            if !any(outlined .| creased) && laneCount == 4 {
                let s0 = infos[start].y, s1 = infos[start + 1].y, s2 = infos[start + 2].y, s3 = infos[start + 3].y
                let st = SIMD4<UInt32>(UInt32(s0), UInt32(s1), UInt32(s2), UInt32(s3))
                let active = detailed .& (st .!= UInt32(waterRaw)) .& (st .!= UInt32(grassRaw))
                if any(active) {
                    let w0 = Self.detailEdges4(x.detail, y.detail, active: active)
                    edges[start] = UInt8(truncatingIfNeeded: w0)
                    edges[start + 1] = UInt8(truncatingIfNeeded: w0 >> 8)
                    edges[start + 2] = UInt8(truncatingIfNeeded: w0 >> 16)
                    edges[start + 3] = UInt8(truncatingIfNeeded: w0 >> 24)
                }
                continue
            }
            for lane in 0..<laneCount {
                if outlined[lane] {
                    edges[start + lane] = 5 + Self.direction(x.depth[lane], y.depth[lane])
                } else if creased[lane] {
                    edges[start + lane] = 1 + Self.direction(x.facing[lane], y.facing[lane])
                } else if detailed[lane] {
                    let style = infos[start + lane].y
                    if style != waterRaw, style != grassRaw {
                        edges[start + lane] = 1 + Self.direction(x.detail[lane], y.detail[lane])
                    }
                }
            }
        }
    }

    mutating func find(into edges: inout [UInt8]) {
        if edges.count != frame.info.count {
            edges = Array(repeating: 0, count: frame.info.count)
        }
        #if compiler(>=6.4) && _endian(little)
        if #available(macOS 26.0, *) {
            findSpan(into: &edges)
            return
        }
        #endif
        for i in edges.indices { edges[i] = 0 }
        let lr = AsciiColor.lumaR, lg = AsciiColor.lumaG, lb = AsciiColor.lumaB, unit = AsciiColor.byteUnit
        for row in 0..<min(2, height) { blur(row, lr: lr, lg: lg, lb: lb) }
        for row in 0..<height {
            if row + 2 < height { blur(row + 2, lr: lr, lg: lg, lb: lb) }
            load(row, unit: unit)
            if row > 0 { trace(row - 1, &edges) }
        }
        trace(height - 1, &edges)
    }
}
