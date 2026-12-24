import Foundation

enum SVGName: UInt64, CaseIterable {
    case id, style, href, xlinkHref, viewBox, preserveAspectRatio, x, y, width, height, transform, transformOrigin, transformBox, display, visibility, overflow, opacity
    case color, fill, fillOpacity, fillRule, clipRule, clipPath, clipPathUnits, filter, mask, paintOrder, fontSize
    case stroke, strokeOpacity, strokeWidth, strokeLinecap, strokeLinejoin, strokeMiterlimit, strokeDasharray, strokeDashoffset
    case marker, markerStart, markerMid, markerEnd, d, pathLength, points, r, rx, ry, cx, cy, x1, y1, x2, y2, fx, fy, fr
    case gradientUnits, gradientTransform, spreadMethod, offset, stopColor, stopOpacity, className

    static let known: [String: SVGName] = [
        "id": .id, "class": .className, "style": .style, "href": .href, "xlink:href": .xlinkHref, "viewBox": .viewBox, "preserveAspectRatio": .preserveAspectRatio,
        "x": .x, "y": .y, "width": .width, "height": .height, "transform": .transform, "transform-origin": .transformOrigin, "transform-box": .transformBox,
        "display": .display, "visibility": .visibility, "overflow": .overflow, "opacity": .opacity, "color": .color, "fill": .fill,
        "fill-opacity": .fillOpacity, "fill-rule": .fillRule, "clip-rule": .clipRule, "clip-path": .clipPath, "clipPathUnits": .clipPathUnits,
        "filter": .filter, "mask": .mask, "paint-order": .paintOrder, "font-size": .fontSize, "stroke": .stroke, "stroke-opacity": .strokeOpacity,
        "stroke-width": .strokeWidth, "stroke-linecap": .strokeLinecap, "stroke-linejoin": .strokeLinejoin, "stroke-miterlimit": .strokeMiterlimit,
        "stroke-dasharray": .strokeDasharray, "stroke-dashoffset": .strokeDashoffset, "marker": .marker, "marker-start": .markerStart,
        "marker-mid": .markerMid, "marker-end": .markerEnd, "d": .d, "pathLength": .pathLength, "points": .points, "r": .r, "rx": .rx, "ry": .ry,
        "cx": .cx, "cy": .cy, "x1": .x1, "y1": .y1, "x2": .x2, "y2": .y2, "fx": .fx, "fy": .fy, "fr": .fr, "gradientUnits": .gradientUnits,
        "gradientTransform": .gradientTransform, "spreadMethod": .spreadMethod, "offset": .offset, "stop-color": .stopColor, "stop-opacity": .stopOpacity,
    ]
}

struct SVGAttributes {
    private var present: UInt64 = 0
    private var values: [(name: SVGName, value: String)] = []
    var others: [String: String] = [:]

    var count: Int { values.count + others.count }
    var steps: Int { stepsWithExtra(0) }

    func stepsWithExtra(_ extraBytes: Int) -> Int {
        var bytes = extraBytes
        for item in values { bytes += 1 + item.value.utf8.count }
        if !others.isEmpty {
            for (k, v) in others { bytes += 1 + k.utf8.count + v.utf8.count }
        }
        return 1 + (bytes + (self[.style]?.utf8.count ?? 0)) >> 2
    }

    subscript(name: SVGName) -> String? {
        get { present >> name.rawValue & 1 == 0 ? nil : values.first { $0.name == name }?.value }
        set {
            let index = present >> name.rawValue & 1 == 0 ? nil : values.firstIndex { $0.name == name }
            if let newValue {
                if let index { values[index].value = newValue } else { values.append((name, newValue)) }
                present |= 1 << name.rawValue
            } else if let index {
                values.remove(at: index)
                present &= ~(1 << name.rawValue)
            }
        }
    }

    subscript(name: String) -> String? {
        get {
            guard let known = SVGName.known[name] else { return others[name] }
            return self[known]
        }
        set {
            if let known = SVGName.known[name] { self[known] = newValue } else { others[name] = newValue }
        }
    }
}

extension String {
    func trimmed(newlines: Bool = false) -> String {
        guard let first = utf8.first, let last = utf8.last else { return self }
        if first > 0x20, first < 0x80, last > 0x20, last < 0x80 { return self }
        func isSpace(_ byte: UInt8) -> Bool { byte == 0x20 || byte == 0x09 || newlines && byte >= 0x0a && byte <= 0x0d }
        var bytes = utf8[...]
        while let byte = bytes.first, isSpace(byte) { bytes.removeFirst() }
        while let byte = bytes.last, isSpace(byte) { bytes.removeLast() }
        guard let start = bytes.first, let end = bytes.last else { return "" }
        guard start < 0x80, end < 0x80 else { return trimmingCharacters(in: newlines ? .whitespacesAndNewlines : .whitespaces) }
        return String(Substring(bytes))
    }

    var plainNumber: Double? {
        var significand: UInt64 = 0, scale: UInt64 = 1, digits = 0, index = 0
        var isNegative = false, isFraction = false
        for byte in utf8 {
            switch byte {
            case UInt8(ascii: "0")...UInt8(ascii: "9"):
                significand = significand &* 10 &+ UInt64(byte - UInt8(ascii: "0"))
                if isFraction { scale = scale &* 10 }
                digits += 1
            case UInt8(ascii: ".") where !isFraction: isFraction = true
            case UInt8(ascii: "-") where index == 0: isNegative = true
            case UInt8(ascii: "+") where index == 0: break
            default: return nil
            }
            index += 1
        }
        guard digits > 0, digits <= 18, significand <= 1 << 53 else { return nil }
        let value = Double(significand) / Double(scale)
        return isNegative ? -value : value
    }
}
