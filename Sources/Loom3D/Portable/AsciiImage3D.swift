import Foundation
import LoomSIMD

struct AsciiImage3D {
    let frame: AsciiInput3D
    let atlas: AsciiMasks3D
    let coarse: [AsciiCell3D]
    let fine: AsciiMasks3D?
    let detail: [AsciiCell3D]

    private struct Tile {
        let ink: F4
        let paper: F4
        let inkWord: UInt32
        let paperWord: UInt32
        let vig: Float
        let mask: Int
        let detail: Int
        let isPlain: Bool
    }

    private struct Place {
        let first: Int
        let second: Int
        let share: Float
        let edge: Float

        init(_ pixel: Int, cell: Int, count: Int, size: Int) {
            let at = Float(pixel) + 0.5, part = max(0, at / Float(cell) - 0.5), offset = at / Float(size) * 2 - 1
            first = Int(part)
            second = min(first + 1, count - 1)
            share = part - Float(first)
            edge = offset * offset
        }
    }

    private struct BlendedLine {
        var r4: [F4]
        var g4: [F4]
        var b4: [F4]

        init(quads: Int) {
            r4 = [F4](repeating: .zero, count: quads)
            g4 = [F4](repeating: .zero, count: quads)
            b4 = [F4](repeating: .zero, count: quads)
        }
    }

    @inline(__always)
    private func quantize(_ color: F3) -> F3 {
        guard frame.config.levels >= 2 else { return color }
        let steps = Float(frame.config.levels - 1)
        return F3((color.x * steps).rounded() / steps, (color.y * steps).rounded() / steps, (color.z * steps).rounded() / steps)
    }

    @inline(__always)
    private func quantize4(_ color: F4, steps: Float) -> F4 {
        F4((color.x * steps).rounded() / steps, (color.y * steps).rounded() / steps, (color.z * steps).rounded() / steps, 0)
    }

    @inline(__always)
    private static func clampUnit(_ v: F4) -> F4 {
        var out = F4.zero.replacing(with: v, where: v .> 0)
        out.replace(with: 1, where: out .> 1)
        return out
    }

    @inline(__always)
    private static func packWord(_ color: F4) -> UInt32 {
        let whole = clampUnit(color) * 255 + 0x1p23
        return (whole.x.bitPattern & 255) | ((whole.y.bitPattern & 255) << 8) | ((whole.z.bitPattern & 255) << 16) | 0xFF00_0000
    }

    @inline(__always)
    private static func pack4WordsUnit(_ r: F4, _ g: F4, _ b: F4) -> SIMD4<UInt32> {
        let scale = F4(repeating: 255), bias = F4(repeating: 0x1p23)
        let rc = r * scale + bias, gc = g * scale + bias, bc = b * scale + bias
        let rb = SIMD4<UInt32>(rc.x.bitPattern, rc.y.bitPattern, rc.z.bitPattern, rc.w.bitPattern) & 255
        let gb = SIMD4<UInt32>(gc.x.bitPattern, gc.y.bitPattern, gc.z.bitPattern, gc.w.bitPattern) & 255
        let bb = SIMD4<UInt32>(bc.x.bitPattern, bc.y.bitPattern, bc.z.bitPattern, bc.w.bitPattern) & 255
        return rb | (gb &<< 8) | (bb &<< 16) | 0xFF00_0000
    }

    @inline(__always)
    private static func pack4WordsClamped(_ r: F4, _ g: F4, _ b: F4) -> SIMD4<UInt32> {
        pack4WordsUnit(clampUnit(r), clampUnit(g), clampUnit(b))
    }

    private func plain(_ uv: SIMD2<Float>) -> F3 {
        let x = min(frame.width - 1, Int(uv.x * Float(frame.width)))
        let y = min(frame.height - 1, Int(uv.y * Float(frame.height)))
        let index = Int(frame.info[y * frame.width + x].z)
        return frame.sample(uv) * frame.sets[index].x
    }

    private func subcell(_ atlas: AsciiMasks3D, _ start: Int, x: Int, y: Int, col: Int, row: Int) -> F3 {
        let level = frame.fineLevel
        let w = max(1, frame.cellWidth / level), h = max(1, frame.cellHeight / level)
        let sx = min(x / w, (col + 1) * level - 1), sy = min(y / h, (row + 1) * level - 1)
        let cell = detail[start + (sy - row * level) * level + sx - col * level]
        let alpha = atlas.coverage(cell.glyph, min(x - sx * w, w - 1), min(y - sy * h, h - 1))
        return quantize(cell.paper) * (1 - alpha) + quantize(cell.ink) * alpha
    }

    private func fillTiles(_ row: Int, _ next: inout Int, isQuantized: Bool, crisp: Bool, hasVignette: Bool, vignette: Float, invW2: Float, halfCw: Float, middleY2: Float, into out: inout [Tile]) -> Bool {
        out.removeAll(keepingCapacity: true)
        let block = frame.fineLevel * frame.fineLevel, slot = atlas.slot, last = (frame.cellHeight - 1) * slot.x + frame.cellWidth
        let slotArea = slot.x * slot.y, maskCount = atlas.alpha.count, hasFine = fine != nil
        let startIdx = row * frame.cols
        let steps = Float(frame.config.levels - 1), cw = frame.cellWidth
        var simple = true
        for col in 0..<frame.cols {
            let cell = coarse[startIdx + col]
            let mask = cell.glyph * slotArea, isDivided = cell.modeCode == 1, isPlain = cell.modeCode == 2
            let det = isDivided && hasFine && next + block <= detail.count ? next : -1
            if isDivided { next += block }
            if isPlain || det >= 0 { simple = false }
            let inkF = isQuantized ? quantize4(cell.inkF4, steps: steps) : cell.inkF4
            let paperF = isQuantized ? quantize4(cell.paperF4, steps: steps) : cell.paperF4
            let vig: Float
            let inkW: UInt32
            let paperW: UInt32
            if crisp && hasVignette {
                let middleX = (Float(col * cw) + halfCw) * invW2 - 1
                vig = 1 - vignette * (middleX * middleX + middleY2)
                inkW = Self.packWord(inkF * vig)
                paperW = Self.packWord(paperF * vig)
            } else {
                vig = 1
                inkW = isQuantized ? Self.packWord(inkF) : cell.inkWord
                paperW = isQuantized ? Self.packWord(paperF) : cell.paperWord
            }
            out.append(Tile(ink: inkF, paper: paperF, inkWord: inkW, paperWord: paperW, vig: vig, mask: mask + last <= maskCount ? mask : -1, detail: det, isPlain: isPlain))
        }
        return simple
    }

    private func blendRow(_ row: Int, _ width: Int, _ columns: [Place], papers: inout [F4], into line: inout BlendedLine) {
        papers.removeAll(keepingCapacity: true)
        let startIdx = row * frame.cols, endIdx = startIdx + frame.cols
        for idx in startIdx..<endIdx { papers.append(coarse[idx].paperF4) }
        let quads = line.r4.count
        for q in 0..<quads {
            let x0 = q * 4
            var rv = F4.zero, gv = F4.zero, bv = F4.zero
            let lim = min(4, width - x0)
            for lane in 0..<lim {
                let column = columns[x0 + lane]
                let p1 = papers[column.first], p2 = papers[column.second]
                let s1 = 1 - column.share, s2 = column.share
                rv[lane] = p1.x * s1 + p2.x * s2
                gv[lane] = p1.y * s1 + p2.y * s2
                bv[lane] = p1.z * s1 + p2.z * s2
            }
            line.r4[q] = rv
            line.g4[q] = gv
            line.b4[q] = bv
        }
    }

    func compose(width: Int, height: Int, pixels: inout [UInt8]) {
        let count = width * height * 4
        if pixels.count != count { pixels = [UInt8](repeating: 255, count: count) }
        let cw = frame.cellWidth, ch = frame.cellHeight
        let crisp = frame.config.crisp, isQuantized = frame.config.levels >= 2
        let quantSteps = Float(frame.config.levels - 1)
        let grid = SIMD2(Float(frame.cols * cw), Float(frame.rows * ch))
        let vignette = frame.config.vignette * 0.225
        let hasVignette = vignette > 0
        let inUnitRange = !hasVignette || vignette <= 0.5
        let columns = (0..<width).map { Place($0, cell: cw, count: frame.cols, size: width) }
        let quads = (width + 3) / 4
        var colEdges4: [F4] = []
        if hasVignette && !crisp {
            colEdges4 = [F4](repeating: .zero, count: quads)
            for q in 0..<quads {
                let x0 = q * 4, lim = min(4, width - x0)
                var ev = F4.zero
                for lane in 0..<lim { ev[lane] = columns[x0 + lane].edge }
                colEdges4[q] = ev
            }
        }
        let masks = atlas.alpha, stride = atlas.slot.x, unit = AsciiColor.byteUnit
        let maxY = min(height, frame.rows * ch)
        var tiles: [Tile] = []
        tiles.reserveCapacity(frame.cols)
        var papers: [F4] = []
        papers.reserveCapacity(frame.cols)
        var next = 0
        var upper = BlendedLine(quads: crisp ? 0 : quads)
        var lower = BlendedLine(quads: crisp ? 0 : quads)
        var upperRow = -1, lowerRow = -1
        #if compiler(>=6.4) && _endian(little)
        if #available(macOS 26.0, *) {
            composeAligned(width: width, height: height, maxY: maxY, quads: quads, cw: cw, ch: ch, crisp: crisp, isQuantized: isQuantized, quantSteps: quantSteps, grid: grid, vignette: vignette, hasVignette: hasVignette, inUnitRange: inUnitRange, columns: columns, colEdges4: colEdges4, masks: masks, stride: stride, unit: unit, tiles: &tiles, papers: &papers, next: &next, upper: &upper, lower: &lower, upperRow: &upperRow, lowerRow: &lowerRow, pixels: &pixels)
            return
        }
        #endif
        composeBytes(width: width, height: height, maxY: maxY, quads: quads, cw: cw, ch: ch, crisp: crisp, isQuantized: isQuantized, quantSteps: quantSteps, grid: grid, vignette: vignette, hasVignette: hasVignette, inUnitRange: inUnitRange, columns: columns, colEdges4: colEdges4, masks: masks, stride: stride, unit: unit, tiles: &tiles, papers: &papers, next: &next, upper: &upper, lower: &lower, upperRow: &upperRow, lowerRow: &lowerRow, pixels: &pixels)
    }

    #if compiler(>=6.4) && _endian(little)
    @available(macOS 26.0, *)
    @inline(__always)
    private static func fillRowBlended(
        quads: Int, invShare4: F4, lineShare4: F4,
        uR: Span<F4>, uG: Span<F4>, uB: Span<F4>,
        lR: Span<F4>, lG: Span<F4>, lB: Span<F4>,
        rowR: inout MutableSpan<F4>, rowG: inout MutableSpan<F4>, rowB: inout MutableSpan<F4>
    ) {
        for q in 0..<quads {
            rowR[q] = uR[q] * invShare4 + lR[q] * lineShare4
            rowG[q] = uG[q] * invShare4 + lG[q] * lineShare4
            rowB[q] = uB[q] * invShare4 + lB[q] * lineShare4
        }
    }

    @available(macOS 26.0, *)
    @inline(__always)
    private static func finalizeRow(
        quads: Int, hasVignette: Bool, needsClamp: Bool,
        vig4Scale: F4, lineEdge4: F4, edge4: Span<F4>,
        rowR: inout MutableSpan<F4>, rowG: inout MutableSpan<F4>, rowB: inout MutableSpan<F4>
    ) {
        let one4 = F4(repeating: 1), scale = F4(repeating: 255), bias = F4(repeating: 0x1p23)
        if hasVignette {
            if needsClamp {
                for q in 0..<quads {
                    let v4 = one4 - vig4Scale * (edge4[q] + lineEdge4)
                    rowR[q] = clampUnit(rowR[q] * v4) * scale + bias
                    rowG[q] = clampUnit(rowG[q] * v4) * scale + bias
                    rowB[q] = clampUnit(rowB[q] * v4) * scale + bias
                }
            } else {
                for q in 0..<quads {
                    let v4 = one4 - vig4Scale * (edge4[q] + lineEdge4)
                    rowR[q] = (rowR[q] * v4) * scale + bias
                    rowG[q] = (rowG[q] * v4) * scale + bias
                    rowB[q] = (rowB[q] * v4) * scale + bias
                }
            }
        } else if needsClamp {
            for q in 0..<quads {
                rowR[q] = clampUnit(rowR[q]) * scale + bias
                rowG[q] = clampUnit(rowG[q]) * scale + bias
                rowB[q] = clampUnit(rowB[q]) * scale + bias
            }
        } else {
            for q in 0..<quads {
                rowR[q] = rowR[q] * scale + bias
                rowG[q] = rowG[q] * scale + bias
                rowB[q] = rowB[q] * scale + bias
            }
        }
    }

    @available(macOS 26.0, *)
    @inline(__always)
    private static func packRowAligned(
        rowStart: Int, width: Int,
        rowR: [F4], rowG: [F4], rowB: [F4],
        words: inout MutableSpan<UInt32>
    ) {
        let rBits = Span<SIMD4<UInt32>>(viewing: rowR.span.bytes)
        let gBits = Span<SIMD4<UInt32>>(viewing: rowG.span.bytes)
        let bBits = Span<SIMD4<UInt32>>(viewing: rowB.span.bytes)
        let fullQuads = width >> 2
        if width & 3 == 0 {
            var wBytes = words.mutableBytes
            var words4 = MutableSpan<SIMD4<UInt32>>(mutating: &wBytes)
            let rowQ = rowStart >> 2
            for q in 0..<fullQuads {
                words4[rowQ + q] = (rBits[q] & 255) | ((gBits[q] & 255) &<< 8) | ((bBits[q] & 255) &<< 16) | 0xFF00_0000
            }
        } else {
            for q in 0..<fullQuads {
                let packed = (rBits[q] & 255) | ((gBits[q] & 255) &<< 8) | ((bBits[q] & 255) &<< 16) | 0xFF00_0000
                let dst = rowStart + q * 4
                words[dst] = packed[0]; words[dst + 1] = packed[1]; words[dst + 2] = packed[2]; words[dst + 3] = packed[3]
            }
            let tailStart = fullQuads * 4
            if tailStart < width {
                let packed = (rBits[fullQuads] & 255) | ((gBits[fullQuads] & 255) &<< 8) | ((bBits[fullQuads] & 255) &<< 16) | 0xFF00_0000
                for lane in 0..<(width - tailStart) {
                    words[rowStart + tailStart + lane] = packed[lane]
                }
            }
        }
    }

    @available(macOS 26.0, *)
    @inline(__always)
    private static func composeSoftFusedRow(
        cols: Int, cwQuads: Int, widthQuads: Int, inside: Int, stride: Int,
        hasVignette: Bool, inUnitRange: Bool,
        invShare4: F4, lineShare4: F4, vig4Scale: F4, lineEdge4: F4,
        tiles: Span<Tile>, maskWords: Span<UInt32>,
        uR: Span<F4>, uG: Span<F4>, uB: Span<F4>,
        lR: Span<F4>, lG: Span<F4>, lB: Span<F4>, edge4: Span<F4>,
        rowR: inout MutableSpan<F4>, rowG: inout MutableSpan<F4>, rowB: inout MutableSpan<F4>
    ) {
        let one4 = F4(repeating: 1), scale = F4(repeating: 255), bias = F4(repeating: 0x1p23)
        let strideQ = stride >> 2
        for col in 0..<cols {
            let q0 = col * cwQuads, qEnd = min(q0 + cwQuads, widthQuads)
            let tile = tiles[col]
            let hasMask = tile.mask >= 0
            let maskQ = hasMask ? (tile.mask >> 2) + inside * strideQ - q0 : 0
            let inkR = F4(repeating: tile.ink.x), inkG = F4(repeating: tile.ink.y), inkB = F4(repeating: tile.ink.z)
            for q in q0..<qEnd {
                var r: F4, g: F4, b: F4
                let cm = hasMask ? maskWords[maskQ + q] : 0
                if cm == 0 {
                    r = uR[q] * invShare4 + lR[q] * lineShare4
                    g = uG[q] * invShare4 + lG[q] * lineShare4
                    b = uB[q] * invShare4 + lB[q] * lineShare4
                } else if cm == 0xFFFF_FFFF {
                    r = inkR; g = inkG; b = inkB
                } else {
                    let a4 = F4(SIMD4<UInt32>(cm & 255, (cm >> 8) & 255, (cm >> 16) & 255, cm >> 24)) / 255
                    let ia4 = one4 - a4
                    r = (uR[q] * invShare4 + lR[q] * lineShare4) * ia4 + inkR * a4
                    g = (uG[q] * invShare4 + lG[q] * lineShare4) * ia4 + inkG * a4
                    b = (uB[q] * invShare4 + lB[q] * lineShare4) * ia4 + inkB * a4
                }
                if hasVignette {
                    let v4 = one4 - vig4Scale * (edge4[q] + lineEdge4)
                    r *= v4; g *= v4; b *= v4
                }
                if inUnitRange {
                    rowR[q] = r * scale + bias
                    rowG[q] = g * scale + bias
                    rowB[q] = b * scale + bias
                } else {
                    rowR[q] = clampUnit(r) * scale + bias
                    rowG[q] = clampUnit(g) * scale + bias
                    rowB[q] = clampUnit(b) * scale + bias
                }
            }
        }
    }

    @available(macOS 26.0, *)
    @inline(__always)
    private static func composeCrispFusedRow(
        rowQ: Int, cols: Int, cwQuads: Int, widthQuads: Int, inside: Int, stride: Int,
        hasVignette: Bool, inUnitRange: Bool,
        tiles: Span<Tile>, maskWords: Span<UInt32>,
        words: inout MutableSpan<UInt32>
    ) {
        var wBytes = words.mutableBytes
        var words4 = MutableSpan<SIMD4<UInt32>>(mutating: &wBytes)
        let one4 = F4(repeating: 1), strideQ = stride >> 2
        for col in 0..<cols {
            let q0 = col * cwQuads, qEnd = min(q0 + cwQuads, widthQuads)
            let tile = tiles[col]
            let paperV = SIMD4<UInt32>(repeating: tile.paperWord)
            if tile.mask < 0 {
                for q in q0..<qEnd { words4[rowQ + q] = paperV }
                continue
            }
            let inkV = SIMD4<UInt32>(repeating: tile.inkWord)
            let maskQ = (tile.mask >> 2) + inside * strideQ - q0
            let paperR = F4(repeating: tile.paper.x), paperG = F4(repeating: tile.paper.y), paperB = F4(repeating: tile.paper.z)
            let inkR = F4(repeating: tile.ink.x), inkG = F4(repeating: tile.ink.y), inkB = F4(repeating: tile.ink.z)
            let vig4 = F4(repeating: tile.vig)
            for q in q0..<qEnd {
                let cm = maskWords[maskQ + q]
                if cm == 0 {
                    words4[rowQ + q] = paperV
                } else if cm == 0xFFFF_FFFF {
                    words4[rowQ + q] = inkV
                } else {
                    let a4 = F4(SIMD4<UInt32>(cm & 255, (cm >> 8) & 255, (cm >> 16) & 255, cm >> 24)) / 255
                    let ia4 = one4 - a4
                    var r = paperR * ia4 + inkR * a4
                    var g = paperG * ia4 + inkG * a4
                    var b = paperB * ia4 + inkB * a4
                    if hasVignette { r *= vig4; g *= vig4; b *= vig4 }
                    words4[rowQ + q] = inUnitRange ? pack4WordsUnit(r, g, b) : pack4WordsClamped(r, g, b)
                }
            }
        }
    }

    @available(macOS 26.0, *)
    private func composeAligned(
        width: Int, height: Int, maxY: Int, quads: Int, cw: Int, ch: Int, crisp: Bool, isQuantized: Bool, quantSteps: Float,
        grid: SIMD2<Float>, vignette: Float, hasVignette: Bool, inUnitRange: Bool, columns: [Place], colEdges4: [F4],
        masks: [UInt8], stride: Int, unit: [Float], tiles: inout [Tile], papers: inout [F4], next: inout Int,
        upper: inout BlendedLine, lower: inout BlendedLine, upperRow: inout Int, lowerRow: inout Int, pixels: inout [UInt8]
    ) {
        var pSpan = pixels.mutableSpan
        var pBytes = pSpan.mutableBytes
        var words = MutableSpan<UInt32>(mutating: &pBytes)
        let maskSpan = masks.span, unitSpan = unit.span, edge4Span = colEdges4.span
        let canFuse = cw & 3 == 0 && stride & 3 == 0 && width & 3 == 0 && masks.count & 3 == 0
        let invH2 = 2 / Float(height), invW2 = 2 / Float(width)
        let halfCh = Float(ch) * 0.5, halfCw = Float(cw) * 0.5
        let vig4Scale = F4(repeating: vignette)
        var rowR = crisp || isQuantized ? [] : [F4](repeating: .zero, count: quads)
        var rowG = crisp || isQuantized ? [] : [F4](repeating: .zero, count: quads)
        var rowB = crisp || isQuantized ? [] : [F4](repeating: .zero, count: quads)
        var rowSimple = true
        for y in 0..<maxY {
            let row = y / ch, inside = y - row * ch, line = Place(y, cell: ch, count: frame.rows, size: height)
            let middleY = (Float(row * ch) + halfCh) * invH2 - 1, middleY2 = middleY * middleY
            if inside == 0 { rowSimple = fillTiles(row, &next, isQuantized: isQuantized, crisp: crisp, hasVignette: hasVignette, vignette: vignette, invW2: invW2, halfCw: halfCw, middleY2: middleY2, into: &tiles) }
            if !crisp, line.first != upperRow {
                if line.first == lowerRow {
                    swap(&upper, &lower)
                    upperRow = line.first
                    if line.second == upperRow { lower = upper; lowerRow = line.second } else { blendRow(line.second, width, columns, papers: &papers, into: &lower); lowerRow = line.second }
                } else {
                    blendRow(line.first, width, columns, papers: &papers, into: &upper)
                    upperRow = line.first
                    if line.second == line.first { lower = upper; lowerRow = line.second } else { blendRow(line.second, width, columns, papers: &papers, into: &lower); lowerRow = line.second }
                }
            }
            let rowStart = y * width
            let lineShare = line.share, invShare = 1 - lineShare, lineEdge = line.edge
            let invShare4 = F4(repeating: invShare), lineShare4 = F4(repeating: lineShare), lineEdge4 = F4(repeating: lineEdge)
            if canFuse && rowSimple {
                let maskWords = Span<UInt32>(viewing: masks.span.bytes)
                let tileSpan = tiles.span
                if crisp {
                    Self.composeCrispFusedRow(rowQ: rowStart >> 2, cols: frame.cols, cwQuads: cw >> 2, widthQuads: quads, inside: inside, stride: stride, hasVignette: hasVignette, inUnitRange: inUnitRange, tiles: tileSpan, maskWords: maskWords, words: &words)
                    continue
                } else if !isQuantized {
                    var rSpan = rowR.mutableSpan, gSpan = rowG.mutableSpan, bSpan = rowB.mutableSpan
                    Self.composeSoftFusedRow(cols: frame.cols, cwQuads: cw >> 2, widthQuads: quads, inside: inside, stride: stride, hasVignette: hasVignette, inUnitRange: inUnitRange, invShare4: invShare4, lineShare4: lineShare4, vig4Scale: vig4Scale, lineEdge4: lineEdge4, tiles: tileSpan, maskWords: maskWords, uR: upper.r4.span, uG: upper.g4.span, uB: upper.b4.span, lR: lower.r4.span, lG: lower.g4.span, lB: lower.b4.span, edge4: edge4Span, rowR: &rSpan, rowG: &gSpan, rowB: &bSpan)
                    Self.packRowAligned(rowStart: rowStart, width: width, rowR: rowR, rowG: rowG, rowB: rowB, words: &words)
                    continue
                }
            }
            if !crisp && !isQuantized {
                var rSpan = rowR.mutableSpan, gSpan = rowG.mutableSpan, bSpan = rowB.mutableSpan
                Self.fillRowBlended(quads: quads, invShare4: invShare4, lineShare4: lineShare4, uR: upper.r4.span, uG: upper.g4.span, uB: upper.b4.span, lR: lower.r4.span, lG: lower.g4.span, lB: lower.b4.span, rowR: &rSpan, rowG: &gSpan, rowB: &bSpan)
                var rowNeedsClamp = !inUnitRange
                do {
                    var rBytes = rSpan.mutableBytes, gBytes = gSpan.mutableBytes, bBytes = bSpan.mutableBytes
                    var rFloat = MutableSpan<Float>(mutating: &rBytes)
                    var gFloat = MutableSpan<Float>(mutating: &gBytes)
                    var bFloat = MutableSpan<Float>(mutating: &bBytes)
                    for col in 0..<frame.cols {
                        let x0 = col * cw, xEnd = min(x0 + cw, max(x0, width))
                        let tile = tiles[col]
                        if tile.isPlain {
                            rowNeedsClamp = true
                            for x in x0..<xEnd {
                                let c = plain(SIMD2(Float(x) + 0.5, Float(y) + 0.5) / grid)
                                rFloat[x] = c.x; gFloat[x] = c.y; bFloat[x] = c.z
                            }
                            continue
                        }
                        if tile.detail >= 0, let fine {
                            for x in x0..<xEnd {
                                let c = subcell(fine, tile.detail, x: x, y: y, col: col, row: row)
                                rFloat[x] = c.x; gFloat[x] = c.y; bFloat[x] = c.z
                            }
                            continue
                        }
                        guard tile.mask >= 0 else { continue }
                        let masked = tile.mask + inside * stride - x0
                        let inkX = tile.ink.x, inkY = tile.ink.y, inkZ = tile.ink.z
                        for x in x0..<xEnd {
                            let cover = maskSpan[masked + x]
                            if cover == 0 { continue }
                            if cover == 255 {
                                rFloat[x] = inkX; gFloat[x] = inkY; bFloat[x] = inkZ
                            } else {
                                let a = unitSpan[Int(cover)], ia = 1 - a
                                rFloat[x] = rFloat[x] * ia + inkX * a
                                gFloat[x] = gFloat[x] * ia + inkY * a
                                bFloat[x] = bFloat[x] * ia + inkZ * a
                            }
                        }
                    }
                }
                Self.finalizeRow(quads: quads, hasVignette: hasVignette, needsClamp: rowNeedsClamp, vig4Scale: vig4Scale, lineEdge4: lineEdge4, edge4: edge4Span, rowR: &rSpan, rowG: &gSpan, rowB: &bSpan)
                Self.packRowAligned(rowStart: rowStart, width: width, rowR: rowR, rowG: rowG, rowB: rowB, words: &words)
                continue
            }
            let uR = upper.r4.span, uG = upper.g4.span, uB = upper.b4.span
            let lR = lower.r4.span, lG = lower.g4.span, lB = lower.b4.span
            for col in 0..<frame.cols {
                let x0 = col * cw, xEnd = min(x0 + cw, max(x0, width))
                let tile = tiles[col]
                if tile.isPlain {
                    let middleX = (Float(x0) + halfCw) * invW2 - 1, crispVig = 1 - vignette * (middleX * middleX + middleY2)
                    for x in x0..<xEnd {
                        var color = F4(plain(SIMD2(Float(x) + 0.5, Float(y) + 0.5) / grid), 0)
                        if hasVignette { color *= crisp ? crispVig : (1 - vignette * (edge4Span[x >> 2][x & 3] + lineEdge)) }
                        words[rowStart + x] = Self.packWord(color)
                    }
                    continue
                }
                if tile.detail >= 0, let fine {
                    let middleX = (Float(x0) + halfCw) * invW2 - 1, crispVig = 1 - vignette * (middleX * middleX + middleY2)
                    for x in x0..<xEnd {
                        var color = F4(subcell(fine, tile.detail, x: x, y: y, col: col, row: row), 0)
                        if hasVignette { color *= crisp ? crispVig : (1 - vignette * (edge4Span[x >> 2][x & 3] + lineEdge)) }
                        words[rowStart + x] = Self.packWord(color)
                    }
                    continue
                }
                let hasMask = tile.mask >= 0, masked = tile.mask + inside * stride - x0
                if crisp {
                    let vig = tile.vig, paperW = tile.paperWord, inkW = tile.inkWord
                    if !hasMask {
                        for x in x0..<xEnd { words[rowStart + x] = paperW }
                        continue
                    }
                    for x in x0..<xEnd {
                        let cover = maskSpan[masked + x]
                        if cover == 0 {
                            words[rowStart + x] = paperW
                        } else if cover == 255 {
                            words[rowStart + x] = inkW
                        } else {
                            let alpha = unitSpan[Int(cover)]
                            var color = tile.paper * (1 - alpha) + tile.ink * alpha
                            if hasVignette { color *= vig }
                            words[rowStart + x] = Self.packWord(color)
                        }
                    }
                } else {
                    for x in x0..<xEnd {
                        let cover = hasMask ? maskSpan[masked + x] : 0
                        var color: F4
                        if cover == 255 {
                            color = tile.ink
                        } else {
                            let q = x >> 2, lane = x & 3
                            color = quantize4(F4(uR[q][lane] * invShare + lR[q][lane] * lineShare, uG[q][lane] * invShare + lG[q][lane] * lineShare, uB[q][lane] * invShare + lB[q][lane] * lineShare, 0), steps: quantSteps)
                            if cover > 0 {
                                let alpha = unitSpan[Int(cover)]
                                color = color * (1 - alpha) + tile.ink * alpha
                            }
                        }
                        if hasVignette { color *= 1 - vignette * (edge4Span[x >> 2][x & 3] + lineEdge) }
                        words[rowStart + x] = Self.packWord(color)
                    }
                }
            }
        }
    }
    #endif

    @inline(__always)
    private static func putWord(_ word: UInt32, into pixels: inout [UInt8], offset: Int) {
        pixels[offset] = UInt8(truncatingIfNeeded: word)
        pixels[offset + 1] = UInt8(truncatingIfNeeded: word >> 8)
        pixels[offset + 2] = UInt8(truncatingIfNeeded: word >> 16)
    }

    private func composeBytes(
        width: Int, height: Int, maxY: Int, quads: Int, cw: Int, ch: Int, crisp: Bool, isQuantized: Bool, quantSteps: Float,
        grid: SIMD2<Float>, vignette: Float, hasVignette: Bool, inUnitRange: Bool, columns: [Place], colEdges4: [F4],
        masks: [UInt8], stride: Int, unit: [Float], tiles: inout [Tile], papers: inout [F4], next: inout Int,
        upper: inout BlendedLine, lower: inout BlendedLine, upperRow: inout Int, lowerRow: inout Int, pixels: inout [UInt8]
    ) {
        let invH2 = 2 / Float(height), invW2 = 2 / Float(width)
        let halfCh = Float(ch) * 0.5, halfCw = Float(cw) * 0.5
        let vig4Scale = F4(repeating: vignette), one4 = F4(repeating: 1)
        let cwAligned = cw & 3 == 0
        for y in 0..<maxY {
            let row = y / ch, inside = y - row * ch, line = Place(y, cell: ch, count: frame.rows, size: height)
            let middleY = (Float(row * ch) + halfCh) * invH2 - 1, middleY2 = middleY * middleY
            if inside == 0 { _ = fillTiles(row, &next, isQuantized: isQuantized, crisp: crisp, hasVignette: hasVignette, vignette: vignette, invW2: invW2, halfCw: halfCw, middleY2: middleY2, into: &tiles) }
            if !crisp, line.first != upperRow {
                if line.first == lowerRow {
                    swap(&upper, &lower)
                    upperRow = line.first
                    if line.second == upperRow { lower = upper; lowerRow = line.second } else { blendRow(line.second, width, columns, papers: &papers, into: &lower); lowerRow = line.second }
                } else {
                    blendRow(line.first, width, columns, papers: &papers, into: &upper)
                    upperRow = line.first
                    if line.second == line.first { lower = upper; lowerRow = line.second } else { blendRow(line.second, width, columns, papers: &papers, into: &lower); lowerRow = line.second }
                }
            }
            let rowStart = y * width
            let lineShare = line.share, invShare = 1 - lineShare, lineEdge = line.edge
            let invShare4 = F4(repeating: invShare), lineShare4 = F4(repeating: lineShare), lineEdge4 = F4(repeating: lineEdge)
            for col in 0..<frame.cols {
                let x0 = col * cw, xEnd = min(x0 + cw, max(x0, width)), tile = tiles[col]
                if tile.isPlain {
                    let middleX = (Float(x0) + halfCw) * invW2 - 1, crispVig = 1 - vignette * (middleX * middleX + middleY2)
                    for x in x0..<xEnd {
                        var color = F4(plain(SIMD2(Float(x) + 0.5, Float(y) + 0.5) / grid), 0)
                        if hasVignette { color *= crisp ? crispVig : (1 - vignette * (colEdges4[x >> 2][x & 3] + lineEdge)) }
                        Self.putWord(Self.packWord(color), into: &pixels, offset: (rowStart + x) * 4)
                    }
                    continue
                }
                if tile.detail >= 0, let fine {
                    let middleX = (Float(x0) + halfCw) * invW2 - 1, crispVig = 1 - vignette * (middleX * middleX + middleY2)
                    for x in x0..<xEnd {
                        var color = F4(subcell(fine, tile.detail, x: x, y: y, col: col, row: row), 0)
                        if hasVignette { color *= crisp ? crispVig : (1 - vignette * (colEdges4[x >> 2][x & 3] + lineEdge)) }
                        Self.putWord(Self.packWord(color), into: &pixels, offset: (rowStart + x) * 4)
                    }
                    continue
                }
                let hasMask = tile.mask >= 0, masked = tile.mask + inside * stride - x0
                if crisp {
                    let vig = tile.vig, paperW = tile.paperWord, inkW = tile.inkWord
                    if !hasMask {
                        for x in x0..<xEnd { Self.putWord(paperW, into: &pixels, offset: (rowStart + x) * 4) }
                        continue
                    }
                    let paperR = F4(repeating: tile.paper.x), paperG = F4(repeating: tile.paper.y), paperB = F4(repeating: tile.paper.z)
                    let inkR = F4(repeating: tile.ink.x), inkG = F4(repeating: tile.ink.y), inkB = F4(repeating: tile.ink.z)
                    let vig4 = F4(repeating: vig)
                    var x = x0
                    while x + 4 <= xEnd {
                        let c0 = masks[masked + x], c1 = masks[masked + x + 1], c2 = masks[masked + x + 2], c3 = masks[masked + x + 3]
                        let o = (rowStart + x) * 4
                        if (c0 | c1 | c2 | c3) == 0 {
                            Self.putWord(paperW, into: &pixels, offset: o)
                            Self.putWord(paperW, into: &pixels, offset: o + 4)
                            Self.putWord(paperW, into: &pixels, offset: o + 8)
                            Self.putWord(paperW, into: &pixels, offset: o + 12)
                        } else if (c0 & c1 & c2 & c3) == 255 {
                            Self.putWord(inkW, into: &pixels, offset: o)
                            Self.putWord(inkW, into: &pixels, offset: o + 4)
                            Self.putWord(inkW, into: &pixels, offset: o + 8)
                            Self.putWord(inkW, into: &pixels, offset: o + 12)
                        } else {
                            let a4 = F4(unit[Int(c0)], unit[Int(c1)], unit[Int(c2)], unit[Int(c3)])
                            let ia4 = one4 - a4
                            var r = paperR * ia4 + inkR * a4
                            var g = paperG * ia4 + inkG * a4
                            var b = paperB * ia4 + inkB * a4
                            if hasVignette { r *= vig4; g *= vig4; b *= vig4 }
                            let packed = inUnitRange ? Self.pack4WordsUnit(r, g, b) : Self.pack4WordsClamped(r, g, b)
                            Self.putWord(packed[0], into: &pixels, offset: o)
                            Self.putWord(packed[1], into: &pixels, offset: o + 4)
                            Self.putWord(packed[2], into: &pixels, offset: o + 8)
                            Self.putWord(packed[3], into: &pixels, offset: o + 12)
                        }
                        x += 4
                    }
                    while x < xEnd {
                        let cover = masks[masked + x]
                        let word: UInt32
                        if cover == 0 {
                            word = paperW
                        } else if cover == 255 {
                            word = inkW
                        } else {
                            let alpha = unit[Int(cover)]
                            var color = tile.paper * (1 - alpha) + tile.ink * alpha
                            if hasVignette { color *= vig }
                            word = Self.packWord(color)
                        }
                        Self.putWord(word, into: &pixels, offset: (rowStart + x) * 4)
                        x += 1
                    }
                } else if !isQuantized {
                    let inkR4 = F4(repeating: tile.ink.x), inkG4 = F4(repeating: tile.ink.y), inkB4 = F4(repeating: tile.ink.z)
                    var x = x0
                    if cwAligned {
                        while x + 4 <= xEnd {
                            let q = x >> 2
                            var r = upper.r4[q] * invShare4 + lower.r4[q] * lineShare4
                            var g = upper.g4[q] * invShare4 + lower.g4[q] * lineShare4
                            var b = upper.b4[q] * invShare4 + lower.b4[q] * lineShare4
                            if hasMask {
                                let c0 = masks[masked + x], c1 = masks[masked + x + 1], c2 = masks[masked + x + 2], c3 = masks[masked + x + 3]
                                if (c0 | c1 | c2 | c3) != 0 {
                                    let a4 = F4(unit[Int(c0)], unit[Int(c1)], unit[Int(c2)], unit[Int(c3)])
                                    let ia4 = one4 - a4
                                    r = r * ia4 + inkR4 * a4
                                    g = g * ia4 + inkG4 * a4
                                    b = b * ia4 + inkB4 * a4
                                }
                            }
                            if hasVignette {
                                let v4 = one4 - vig4Scale * (colEdges4[q] + lineEdge4)
                                r *= v4; g *= v4; b *= v4
                            }
                            let packed = inUnitRange ? Self.pack4WordsUnit(r, g, b) : Self.pack4WordsClamped(r, g, b)
                            Self.putWord(packed[0], into: &pixels, offset: (rowStart + x) * 4)
                            Self.putWord(packed[1], into: &pixels, offset: (rowStart + x + 1) * 4)
                            Self.putWord(packed[2], into: &pixels, offset: (rowStart + x + 2) * 4)
                            Self.putWord(packed[3], into: &pixels, offset: (rowStart + x + 3) * 4)
                            x += 4
                        }
                    }
                    while x < xEnd {
                        let cover = hasMask ? masks[masked + x] : 0
                        var color: F4
                        if cover == 255 {
                            color = tile.ink
                        } else {
                            let q = x >> 2, lane = x & 3
                            color = F4(upper.r4[q][lane] * invShare + lower.r4[q][lane] * lineShare, upper.g4[q][lane] * invShare + lower.g4[q][lane] * lineShare, upper.b4[q][lane] * invShare + lower.b4[q][lane] * lineShare, 0)
                            if cover > 0 {
                                let alpha = unit[Int(cover)]
                                color = color * (1 - alpha) + tile.ink * alpha
                            }
                        }
                        if hasVignette { color *= 1 - vignette * (colEdges4[x >> 2][x & 3] + lineEdge) }
                        Self.putWord(Self.packWord(color), into: &pixels, offset: (rowStart + x) * 4)
                        x += 1
                    }
                } else {
                    for x in x0..<xEnd {
                        let cover = hasMask ? masks[masked + x] : 0
                        var color: F4
                        if cover == 255 {
                            color = tile.ink
                        } else {
                            let q = x >> 2, lane = x & 3
                            color = quantize4(F4(upper.r4[q][lane] * invShare + lower.r4[q][lane] * lineShare, upper.g4[q][lane] * invShare + lower.g4[q][lane] * lineShare, upper.b4[q][lane] * invShare + lower.b4[q][lane] * lineShare, 0), steps: quantSteps)
                            if cover > 0 {
                                let alpha = unit[Int(cover)]
                                color = color * (1 - alpha) + tile.ink * alpha
                            }
                        }
                        if hasVignette { color *= 1 - vignette * (colEdges4[x >> 2][x & 3] + lineEdge) }
                        Self.putWord(Self.packWord(color), into: &pixels, offset: (rowStart + x) * 4)
                    }
                }
            }
        }
    }
}
