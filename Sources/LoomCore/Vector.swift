import LoomGeometry

public struct VectorLimits: Hashable {
    public var maxNodes: Int
    public var maxPoints: Int
    public var maxStops: Int
    public var maxDepth: Int
    public var maxGradients: Int
    public var maxClips: Int
    public var maxDash: Int
    public var maxSourceBytes: Int
    public var maxUseDepth: Int

    public init(maxNodes: Int, maxPoints: Int, maxStops: Int, maxDepth: Int, maxGradients: Int, maxClips: Int, maxDash: Int, maxSourceBytes: Int, maxUseDepth: Int) {
        self.maxNodes = maxNodes
        self.maxPoints = maxPoints
        self.maxStops = maxStops
        self.maxDepth = maxDepth
        self.maxGradients = maxGradients
        self.maxClips = maxClips
        self.maxDash = maxDash
        self.maxSourceBytes = maxSourceBytes
        self.maxUseDepth = maxUseDepth
    }

    public static let app = VectorLimits(maxNodes: 50_000, maxPoints: 1_000_000, maxStops: 256, maxDepth: 48, maxGradients: 4_096, maxClips: 4_096, maxDash: 32, maxSourceBytes: 8 << 20, maxUseDepth: 8)
    public static let untrusted = VectorLimits(maxNodes: 2_000, maxPoints: 40_000, maxStops: 32, maxDepth: 24, maxGradients: 256, maxClips: 128, maxDash: 16, maxSourceBytes: 256 << 10, maxUseDepth: 4)
    public static let skinIcon = VectorLimits(maxNodes: 256, maxPoints: 8_192, maxStops: 16, maxDepth: 12, maxGradients: 16, maxClips: 16, maxDash: 8, maxSourceBytes: 32 << 10, maxUseDepth: 2)

    public static func of(_ trust: LoomTrust) -> VectorLimits { trust == .untrusted ? .untrusted : .app }
}

public enum VectorVerb: UInt8 {
    case move, line, quad, cubic, close

    public var pointCount: Int {
        switch self {
        case .move, .line: return 1
        case .quad: return 2
        case .cubic: return 3
        case .close: return 0
        }
    }
}

public enum VectorPaint: Hashable {
    case none
    case color(UInt32)
    case current
    case gradient(Int32)

    public var isNone: Bool { if case .none = self { return true } else { return false } }
}

public struct VectorNode: Hashable {
    public var group = false
    public var end: Int32 = 0
    public var transform: Int32 = -1
    public var opacity: Float = 1
    public var clip: Int32 = -1
    public var verbStart: Int32 = 0
    public var verbCount: Int32 = 0
    public var pointStart: Int32 = 0
    public var fill: VectorPaint = .color(0x0000_00ff)
    public var fillOpacity: Float = 1
    public var evenOdd = false
    public var stroke: VectorPaint = .none
    public var strokeOpacity: Float = 1
    public var strokeWidth: Float = 1
    public var cap: UInt8 = 0
    public var join: UInt8 = 0
    public var miter: Float = 4
    public var dashStart: Int32 = 0
    public var dashCount: Int32 = 0
    public var dashOffset: Float = 0

    public init() {}
}

public struct VectorGradient: Hashable {
    public var radial = false
    public var userSpace = false
    public var spread: UInt8 = 0
    public var transform: Int32 = -1
    public var coords: [Float] = []
    public var offsets: [Float] = []
    public var colors: [UInt32] = []

    public init() {}
}

public struct VectorClip: Hashable {
    public var userSpace = true
    public var transform: Int32 = -1
    public var start: Int32 = 0
    public var end: Int32 = 0

    public init() {}
}

public struct VectorContent: Hashable {
    public var width: Float = 0
    public var height: Float = 0
    public var viewBox: [Float] = [0, 0, 0, 0]
    public var align: UInt8 = 5
    public var slice = false
    public var nodes: [VectorNode] = []
    public var clipNodes: [VectorNode] = []
    public var verbs: [UInt8] = []
    public var points: [Float] = []
    public var transforms: [Float] = []
    public var dashes: [Float] = []
    public var gradients: [VectorGradient] = []
    public var clips: [VectorClip] = []

    public init() {}

    public var pointCount: Int { points.count / 2 }

    public func transform(_ index: Int32) -> CGAffineTransform {
        let i = Int(index) * 6
        guard index >= 0, i + 6 <= transforms.count else { return .identity }
        let t = transforms
        return CGAffineTransform(a: CGFloat(t[i]), b: CGFloat(t[i + 1]), c: CGFloat(t[i + 2]), d: CGFloat(t[i + 3]), tx: CGFloat(t[i + 4]), ty: CGFloat(t[i + 5]))
    }

    public func validate(_ limits: VectorLimits) -> String? {
        guard viewBox.count == 4, viewBox.allSatisfy({ $0.isFinite && abs($0) < 1e7 }), viewBox[2] > 0, viewBox[3] > 0 else { return "bad viewBox" }
        guard width.isFinite, height.isFinite, width >= 0, height >= 0, width <= 100_000, height <= 100_000 else { return "bad size" }
        guard align <= 9 else { return "bad alignment" }
        guard nodes.count + clipNodes.count <= limits.maxNodes else { return "too many elements" }
        guard points.count / 2 <= limits.maxPoints, points.count % 2 == 0, verbs.count <= limits.maxPoints * 2 else { return "too many path points" }
        guard gradients.count <= limits.maxGradients, clips.count <= limits.maxClips else { return "too many paint servers" }
        guard transforms.count % 6 == 0, transforms.count / 6 <= limits.maxNodes + limits.maxGradients + limits.maxClips else { return "bad transforms" }
        for f in points where !(f.isFinite && abs(f) < 1e7) { return "bad coordinate" }
        for f in transforms where !(f.isFinite && abs(f) < 1e7) { return "bad transform" }
        for f in dashes where !(f.isFinite && f >= 0 && f < 1e7) { return "bad dash" }
        for v in verbs where v > VectorVerb.close.rawValue { return "bad path verb" }
        for g in gradients {
            guard g.coords.count == (g.radial ? 6 : 4), g.coords.allSatisfy({ $0.isFinite && abs($0) < 1e7 }) else { return "bad gradient" }
            guard g.offsets.count == g.colors.count, g.offsets.count >= 2, g.offsets.count <= limits.maxStops else { return "bad gradient stops" }
            var last: Float = 0
            for o in g.offsets {
                guard o.isFinite, o >= last, o <= 1 else { return "bad gradient offset" }
                last = o
            }
            guard g.spread <= 2, g.transform < Int32(transforms.count / 6) else { return "bad gradient" }
        }
        for c in clips {
            guard c.start >= 0, c.start <= c.end, Int(c.end) <= clipNodes.count, c.transform < Int32(transforms.count / 6) else { return "bad clip" }
        }
        var verbBudget = limits.maxPoints * 2
        if let e = check(clipNodes, nested: false, limits: limits, verbBudget: &verbBudget) { return e }
        return check(nodes, nested: true, limits: limits, verbBudget: &verbBudget)
    }

    private func check(_ list: [VectorNode], nested: Bool, limits: VectorLimits, verbBudget: inout Int) -> String? {
        var ends: [Int32] = []
        let transformCount = Int32(transforms.count / 6)
        for (i, n) in list.enumerated() {
            let index = Int32(i)
            while let last = ends.last, last <= index { ends.removeLast() }
            guard n.transform < transformCount, n.opacity.isFinite, n.opacity >= 0, n.opacity <= 1 else { return "bad node" }
            guard n.clip < Int32(clips.count), nested || n.clip < 0 else { return "bad clip reference" }
            if n.group {
                guard nested, n.end > index, n.end <= (ends.last ?? Int32(list.count)) else { return "bad group" }
                ends.append(n.end)
                guard ends.count <= limits.maxDepth else { return "drawing nested too deeply" }
                continue
            }
            guard n.end == index + 1 else { return "bad shape" }
            guard n.verbStart >= 0, n.verbCount >= 0, n.pointStart >= 0, Int(n.verbStart) + Int(n.verbCount) <= verbs.count else { return "bad path range" }
            verbBudget -= Int(n.verbCount)
            guard verbBudget >= 0 else { return "too many path references" }
            var need = 0
            let vStart = Int(n.verbStart)
            let vEnd = vStart + Int(n.verbCount)
            for k in vStart..<vEnd {
                let v = verbs[k]
                if k == vStart, v != VectorVerb.move.rawValue { return "path must start with a move" }
                switch v {
                case 0, 1: need += 1
                case 2: need += 2
                case 3: need += 3
                default: break
                }
            }
            guard Int(n.pointStart) + need * 2 <= points.count else { return "path past its points" }
            if case let .gradient(g) = n.fill, g < 0 || g >= Int32(gradients.count) { return "bad paint reference" }
            if case let .gradient(g) = n.stroke, g < 0 || g >= Int32(gradients.count) { return "bad paint reference" }
            guard n.fillOpacity.isFinite, n.strokeOpacity.isFinite, n.strokeWidth.isFinite, n.strokeWidth >= 0, n.strokeWidth < 1e6, n.miter.isFinite, n.miter >= 1, n.miter < 1e4, n.dashOffset.isFinite, abs(n.dashOffset) < 1e7 else { return "bad stroke" }
            guard n.cap <= 2, n.join <= 2 else { return "bad stroke style" }
            guard n.dashStart >= 0, n.dashCount >= 0, Int(n.dashCount) <= limits.maxDash, Int(n.dashStart) + Int(n.dashCount) <= dashes.count else { return "bad dash range" }
        }
        return nil
    }
}

private protocol VectorByteSink {
    mutating func u8(_ v: UInt8)
    mutating func uint(_ v: Int)
    mutating func float(_ f: Float)
    mutating func u32(_ v: UInt32)
    mutating func appendBytes(_ list: [UInt8])
}

extension Writer: VectorByteSink {
    @inline(__always)
    mutating func appendBytes(_ list: [UInt8]) {
        bytes += list
    }
}

private struct VectorDigestHasher: VectorByteSink {
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325

    @inline(__always)
    mutating func u8(_ v: UInt8) {
        hash = (hash ^ UInt64(v)) &* 0x0000_0100_0000_01b3
    }

    @inline(__always)
    mutating func uint(_ v: Int) {
        var x = UInt64(max(0, v))
        while x >= 0x80 {
            hash = (hash ^ UInt64((x & 0x7f) | 0x80)) &* 0x0000_0100_0000_01b3
            x >>= 7
        }
        hash = (hash ^ x) &* 0x0000_0100_0000_01b3
    }

    @inline(__always)
    mutating func float(_ f: Float) {
        let bits = f.bitPattern
        hash = (hash ^ UInt64(bits & 0xff)) &* 0x0000_0100_0000_01b3
        hash = (hash ^ UInt64((bits >> 8) & 0xff)) &* 0x0000_0100_0000_01b3
        hash = (hash ^ UInt64((bits >> 16) & 0xff)) &* 0x0000_0100_0000_01b3
        hash = (hash ^ UInt64(bits >> 24)) &* 0x0000_0100_0000_01b3
    }

    @inline(__always)
    mutating func u32(_ v: UInt32) {
        hash = (hash ^ UInt64(v >> 24)) &* 0x0000_0100_0000_01b3
        hash = (hash ^ UInt64((v >> 16) & 0xff)) &* 0x0000_0100_0000_01b3
        hash = (hash ^ UInt64((v >> 8) & 0xff)) &* 0x0000_0100_0000_01b3
        hash = (hash ^ UInt64(v & 0xff)) &* 0x0000_0100_0000_01b3
    }

    @inline(__always)
    mutating func appendBytes(_ list: [UInt8]) {
        for b in list {
            hash = (hash ^ UInt64(b)) &* 0x0000_0100_0000_01b3
        }
    }
}

public final class LoomVector: Hashable {
    public let content: VectorContent
    public let digest: UInt64
    public var renderCache: AnyObject?

    public init(_ content: VectorContent) {
        self.content = content
        var hasher = VectorDigestHasher()
        LoomVector.encodeContent(content, &hasher)
        self.digest = hasher.hash
    }

    init(_ content: VectorContent, digest: UInt64) {
        self.content = content
        self.digest = digest
    }

    public var size: CGSize { CGSize(width: CGFloat(content.width), height: CGFloat(content.height)) }

    public static func == (a: LoomVector, b: LoomVector) -> Bool { a === b || (a.digest == b.digest && a.content == b.content) }
    public func hash(into h: inout Hasher) { h.combine(digest) }

    static func fnv(_ bytes: ArraySlice<UInt8>) -> UInt64 {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in bytes {
            h ^= UInt64(b)
            h = h &* 0x0000_0100_0000_01b3
        }
        return h
    }

    public func encoded() -> [UInt8] {
        var w = Writer()
        LoomVector.encode(content, &w)
        return w.bytes
    }

    public static func decode(_ bytes: [UInt8], limits: VectorLimits = .app) throws -> LoomVector {
        var dl = DecodeLimits()
        dl.vectors = limits
        var r = Reader(bytes, limits: dl)
        let v = try decode(&r)
        guard r.pos == bytes.count else { throw r.fail("trailing bytes") }
        return v
    }

    static func encode(_ c: VectorContent, _ w: inout Writer) {
        let estimate = 32 + c.verbs.count + (c.points.count + c.transforms.count + c.dashes.count) * 4 + (c.nodes.count + c.clipNodes.count) * 24
        if w.bytes.capacity < w.bytes.count + estimate {
            w.bytes.reserveCapacity(w.bytes.count + estimate)
        }
        encodeContent(c, &w)
    }

    @inline(__always)
    private static func encodeFloats<S: VectorByteSink>(_ list: [Float], _ w: inout S) {
        w.uint(list.count)
        for f in list { w.float(f) }
    }

    @inline(__always)
    private static func encodeNodes<S: VectorByteSink>(_ list: [VectorNode], _ w: inout S) {
        w.uint(list.count)
        for i in list.indices {
            encodeNode(list[i], index: i, &w)
        }
    }

    @inline(__always)
    private static func encodeContent<S: VectorByteSink>(_ c: VectorContent, _ w: inout S) {
        w.u8(0)
        w.float(c.width)
        w.float(c.height)
        for f in c.viewBox { w.float(f) }
        w.u8(c.align)
        w.u8(c.slice ? 1 : 0)
        w.uint(c.verbs.count)
        w.appendBytes(c.verbs)
        encodeFloats(c.points, &w)
        encodeFloats(c.transforms, &w)
        encodeFloats(c.dashes, &w)
        w.uint(c.gradients.count)
        for g in c.gradients {
            w.u8((g.radial ? 1 : 0) | (g.userSpace ? 2 : 0) | (g.spread << 2))
            w.uint(Int(g.transform) + 1)
            for f in g.coords { w.float(f) }
            let stopCount = min(g.offsets.count, g.colors.count)
            w.uint(g.offsets.count)
            for i in 0..<stopCount {
                w.float(g.offsets[i])
                w.u32(g.colors[i])
            }
        }
        w.uint(c.clips.count)
        for k in c.clips {
            w.u8(k.userSpace ? 1 : 0)
            w.uint(Int(k.transform) + 1)
            w.uint(Int(k.start))
            w.uint(Int(k.end))
        }
        encodeNodes(c.clipNodes, &w)
        encodeNodes(c.nodes, &w)
    }

    @inline(__always)
    private static func encodeNode<S: VectorByteSink>(_ n: VectorNode, index: Int, _ w: inout S) {
        w.u8((n.group ? 1 : 0) | (n.evenOdd ? 2 : 0))
        w.uint(Int(n.transform) + 1)
        w.float(n.opacity)
        w.uint(Int(n.clip) + 1)
        if n.group {
            w.uint(Int(n.end) - index)
            return
        }
        w.uint(Int(n.verbStart))
        w.uint(Int(n.verbCount))
        w.uint(Int(n.pointStart))
        encodePaint(n.fill, &w)
        w.float(n.fillOpacity)
        encodePaint(n.stroke, &w)
        guard !n.stroke.isNone else { return }
        w.float(n.strokeOpacity)
        w.float(n.strokeWidth)
        w.u8(n.cap | (n.join << 4))
        w.float(n.miter)
        w.uint(Int(n.dashStart))
        w.uint(Int(n.dashCount))
        w.float(n.dashOffset)
    }

    @inline(__always)
    private static func encodePaint<S: VectorByteSink>(_ p: VectorPaint, _ w: inout S) {
        switch p {
        case .none: w.u8(0)
        case let .color(c): w.u8(1); w.u32(c)
        case .current: w.u8(2)
        case let .gradient(g): w.u8(3); w.uint(Int(g))
        }
    }

    static func decode(_ r: inout Reader) throws -> LoomVector {
        let start = r.pos
        let limits = r.limits.vectors
        guard try r.u8() == 0 else { throw r.fail("unknown vector format") }
        var c = VectorContent()
        c.width = try r.float()
        c.height = try r.float()
        c.viewBox = [try r.float(), try r.float(), try r.float(), try r.float()]
        c.align = try r.u8()
        c.slice = try r.u8() != 0
        let verbCount = try r.uint(max: limits.maxPoints * 2)
        guard verbCount <= r.bytes.count - r.pos else { throw r.fail("verbs past end") }
        c.verbs = Array(r.bytes[r.pos..<r.pos + verbCount])
        r.pos += verbCount
        c.points = try r.floats(max: limits.maxPoints * 2)
        c.transforms = try r.floats(max: (limits.maxNodes + limits.maxGradients + limits.maxClips) * 6)
        c.dashes = try r.floats(max: limits.maxNodes * limits.maxDash)
        let gradientCount = try r.uint(max: limits.maxGradients)
        for _ in 0..<gradientCount {
            var g = VectorGradient()
            let flags = try r.u8()
            g.radial = flags & 1 != 0
            g.userSpace = flags & 2 != 0
            g.spread = flags >> 2
            g.transform = Int32(try r.uint(max: Int(Int32.max))) - 1
            for _ in 0..<(g.radial ? 6 : 4) { g.coords.append(try r.float()) }
            let stops = try r.uint(max: limits.maxStops)
            for _ in 0..<stops {
                g.offsets.append(try r.float())
                g.colors.append(try r.u32())
            }
            c.gradients.append(g)
        }
        let clipCount = try r.uint(max: limits.maxClips)
        for _ in 0..<clipCount {
            var k = VectorClip()
            k.userSpace = try r.u8() != 0
            k.transform = Int32(try r.uint(max: Int(Int32.max))) - 1
            k.start = Int32(try r.uint(max: limits.maxNodes))
            k.end = Int32(try r.uint(max: limits.maxNodes))
            c.clips.append(k)
        }
        c.clipNodes = try decodeNodes(&r, limits: limits)
        c.nodes = try decodeNodes(&r, limits: limits)
        if let problem = c.validate(limits) { throw r.fail("vector: \(problem)") }
        return LoomVector(c, digest: fnv(r.bytes[start..<r.pos]))
    }

    static func decodeNodes(_ r: inout Reader, limits: VectorLimits) throws -> [VectorNode] {
        let count = try r.uint(max: limits.maxNodes)
        var out: [VectorNode] = []
        out.reserveCapacity(min(count, r.bytes.count - r.pos))
        for i in 0..<count {
            var n = VectorNode()
            let flags = try r.u8()
            guard flags & ~3 == 0 else { throw r.fail("bad vector node") }
            n.group = flags & 1 != 0
            n.evenOdd = flags & 2 != 0
            n.transform = Int32(try r.uint(max: Int(Int32.max))) - 1
            n.opacity = try r.float()
            n.clip = Int32(try r.uint(max: Int(Int32.max))) - 1
            if n.group {
                n.end = Int32(i + (try r.uint(max: limits.maxNodes)))
                out.append(n)
                continue
            }
            n.end = Int32(i + 1)
            n.verbStart = Int32(try r.uint(max: Int(Int32.max)))
            n.verbCount = Int32(try r.uint(max: Int(Int32.max)))
            n.pointStart = Int32(try r.uint(max: Int(Int32.max)))
            n.fill = try decodePaint(&r)
            n.fillOpacity = try r.float()
            n.stroke = try decodePaint(&r)
            if !n.stroke.isNone {
                n.strokeOpacity = try r.float()
                n.strokeWidth = try r.float()
                let style = try r.u8()
                n.cap = style & 0xf
                n.join = style >> 4
                n.miter = try r.float()
                n.dashStart = Int32(try r.uint(max: Int(Int32.max)))
                n.dashCount = Int32(try r.uint(max: Int(Int32.max)))
                n.dashOffset = try r.float()
            }
            out.append(n)
        }
        return out
    }

    static func decodePaint(_ r: inout Reader) throws -> VectorPaint {
        switch try r.u8() {
        case 0: return .none
        case 1: return .color(try r.u32())
        case 2: return .current
        case 3: return .gradient(Int32(try r.uint(max: Int(Int32.max))))
        default: throw r.fail("bad paint")
        }
    }
}

extension Writer {
    mutating func float(_ f: Float) {
        let bits = f.bitPattern
        bytes.append(UInt8(truncatingIfNeeded: bits))
        bytes.append(UInt8(truncatingIfNeeded: bits >> 8))
        bytes.append(UInt8(truncatingIfNeeded: bits >> 16))
        bytes.append(UInt8(truncatingIfNeeded: bits >> 24))
    }

    mutating func u32(_ v: UInt32) {
        bytes.append(UInt8(truncatingIfNeeded: v >> 24))
        bytes.append(UInt8(truncatingIfNeeded: v >> 16))
        bytes.append(UInt8(truncatingIfNeeded: v >> 8))
        bytes.append(UInt8(truncatingIfNeeded: v))
    }
}

extension Reader {
    mutating func u32() throws -> UInt32 {
        guard pos + 4 <= bytes.count else { throw fail("unexpected end") }
        defer { pos += 4 }
        return UInt32(bytes[pos]) << 24 | UInt32(bytes[pos + 1]) << 16 | UInt32(bytes[pos + 2]) << 8 | UInt32(bytes[pos + 3])
    }

    mutating func float() throws -> Float {
        guard pos + 4 <= bytes.count else { throw fail("unexpected end") }
        defer { pos += 4 }
        return Float(bitPattern: UInt32(bytes[pos]) | UInt32(bytes[pos + 1]) << 8 | UInt32(bytes[pos + 2]) << 16 | UInt32(bytes[pos + 3]) << 24)
    }

    mutating func floats(max: Int) throws -> [Float] {
        let n = try uint(max: max)
        guard n <= (bytes.count - pos) / 4 else { throw fail("floats past end") }
        if n >= 64, #available(macOS 10.14.4, *) {
            let end = pos + n * 4
            let out = Self.decodeFloats(bytes[pos..<end], count: n)
            pos = end
            return out
        }
        var out = [Float](repeating: 0, count: n)
        for i in 0..<n { out[i] = try float() }
        return out
    }

    @available(macOS 10.14.4, *)
    @inline(never)
    private static func decodeFloats(_ bytes: ArraySlice<UInt8>, count: Int) -> [Float] {
        let input = bytes.span
        var result = [Float](repeating: 0, count: count)
        var offset = 0
        for i in 0..<count {
            let bits = UInt32(input[offset]) | UInt32(input[offset + 1]) << 8 |
                UInt32(input[offset + 2]) << 16 | UInt32(input[offset + 3]) << 24
            result[i] = Float(bitPattern: bits)
            offset += 4
        }
        return result
    }
}
