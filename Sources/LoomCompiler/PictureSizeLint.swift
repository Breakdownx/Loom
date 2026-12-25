import LoomCore

private enum PictureSizeCheck {
    static let iconModifierKeys: Set<PropKey> = [
        .symbol, .foreground, .tint, .greyTint, .font, .fontSize, .fontWeight,
        .checkmark, .flipsForRightToLeft, .hoverTint, .pressTint, .disabledTint,
        .hoverImage, .pressImage
    ]

    static let hostPictureNouns: Set<String> = [
        "photo", "avatar", "thumbnail", "thumb", "cover", "poster",
        "picture", "wallpaper", "banner", "artwork", "snapshot", "screenshot"
    ]

    static let pictureExtensions = [
        ".png", ".jpg", ".jpeg", ".webp", ".gif", ".heic", ".avif", ".bmp"
    ]

    static let pictureNameSuffixes = [
        "photo", "avatar", "thumbnail", "thumb", "cover", "poster",
        "picture", "wallpaper", "banner", "artwork", "snapshot", "screenshot", "url"
    ]

    static let iconNameWords = [
        "icon", "badge", "glyph", "symbol", "chevron", "arrow",
        "mark", "check", "lock", "camera", "placeholder"
    ]

    static let placeholderKinds: Set<NodeKind> = [
        .rect, .circle, .spinner, .radialProgress, .infiniteProgress, .media
    ]

    static let hostContentModes: Set<String> = [
        "fill", "fit", "aspect", "aspectFill", "stretch", "center"
    ]

    static func isBundledIconName(_ name: String) -> Bool {
        name.isEmpty || name.hasPrefix("theme:") || name.hasPrefix("icon.") || name.hasPrefix("symbol:")
    }

    static func isHostPictureLiteral(_ name: String) -> Bool {
        if isBundledIconName(name) { return false }
        let lower = name.lowercased()
        if hostPictureNouns.contains(lower) { return true }
        if lower.contains(":") || lower.contains("/") { return true }
        return pictureExtensions.contains { lower.hasSuffix($0) }
    }

    static func isHostPictureSegment(_ text: String) -> Bool {
        let lower = text.lowercased()
        if lower.hasPrefix("theme:") || lower.hasPrefix("icon.") || lower.hasPrefix("symbol:") { return false }
        if lower.contains(":") || lower.contains("/") { return true }
        return pictureExtensions.contains { lower.hasSuffix($0) }
    }

    static func isPictureIdentifier(_ name: String) -> Bool {
        let lower = name.lowercased()
        if iconNameWords.contains(where: { lower.contains($0) }) { return false }
        if hostPictureNouns.contains(lower) { return true }
        return pictureNameSuffixes.contains { lower.hasSuffix($0) }
    }

    static func message(hasWidth: Bool, hasHeight: Bool) -> String {
        if hasWidth {
            return "a picture without a height or a placeholder: its height starts at zero and shifts the layout when it arrives. Give it .frame(width: …, height: …), .aspect(…), or .fillHeight() inside a sized container"
        }
        if hasHeight {
            return "a picture without a width or a placeholder: its width starts at zero and shifts the layout when it arrives. Give it .frame(width: …, height: …), .aspect(…), or .fillWidth() inside a sized container"
        }
        return "a picture without a size or a placeholder: it starts at zero and flashes or shifts the layout when it arrives. Give it .frame(width: …, height: …), .fillWidth().aspect(…), or a sized ZStack placeholder behind it"
    }
}

extension Codegen {
    mutating func warnAboutUnsizedPictures(_ root: Int32) {
        var found: [(node: Int32, message: String)] = []
        var pictureSlots: Set<Int32>?
        var pending: [(index: Int32, parentKind: NodeKind?, parentFixedBox: Bool, zstackBacked: Bool)] = [(root, nil, false, false)]
        while let current = pending.popLast() {
            let node = nodes[Int(current.index)]
            if isInvisiblePictureNode(node) { continue }
            if node.kind == .image {
                if !current.zstackBacked && !current.parentFixedBox {
                    let dims = pictureDimensions(of: node, parentKind: current.parentKind)
                    let sized = (dims.width && dims.height) || (dims.aspect && (dims.width || dims.height))
                    if !sized && isProvablyHostPicture(node, pictureSlots: &pictureSlots) {
                        found.append((current.index, PictureSizeCheck.message(hasWidth: dims.width, hasHeight: dims.height)))
                    }
                }
                continue
            }
            guard !node.children.isEmpty else { continue }
            if node.kind.isTransparent {
                for child in node.children.reversed() {
                    pending.append((child, current.parentKind, current.parentFixedBox, current.zstackBacked))
                }
                continue
            }
            let dims = pictureDimensions(of: node, parentKind: current.parentKind)
            let nodeFixed = (dims.width && dims.height) || (dims.aspect && (dims.width || dims.height))
            if node.kind == .zstack {
                let backed = nodeFixed || zstackHasSizedPlaceholder(node.children.array)
                for child in node.children.reversed() {
                    pending.append((child, .zstack, nodeFixed, backed))
                }
            } else {
                let singleFixed = nodeFixed && node.children.count == 1
                for child in node.children.reversed() {
                    pending.append((child, node.kind, singleFixed, false))
                }
            }
        }
        reportUnsizedPictures(found)
    }

    private func isInvisiblePictureNode(_ node: Node) -> Bool {
        for prop in node.props {
            switch (prop.key, prop.value) {
            case let (.hidden, .constant(value)) where value.isTruthy: return true
            case let (.opacity, .constant(value)) where value.asFiniteDouble == 0: return true
            default: break
            }
        }
        return false
    }

    private func pictureDimensions(of node: Node, parentKind: NodeKind?) -> (width: Bool, height: Bool, aspect: Bool) {
        var width = false, height = false, aspect = false
        for prop in node.props {
            switch prop.key {
            case .width:
                if isPositiveOrDynamicDimension(prop.value) { width = true }
            case .height:
                if isPositiveOrDynamicDimension(prop.value) { height = true }
            case .maxWidth:
                if case let .constant(value) = prop.value, value == .string("infinity") { width = true }
            case .maxHeight:
                if case let .constant(value) = prop.value, value == .string("infinity") { height = true }
            case .aspect:
                if isPositiveOrDynamicDimension(prop.value) { aspect = true }
            case .grow:
                let grows: Bool
                if case let .constant(value) = prop.value {
                    grows = value.asFiniteDouble.map { $0 > 0 } ?? value.isTruthy
                } else {
                    grows = true
                }
                if grows {
                    if parentKind == .hstack { width = true }
                    else if parentKind == .vstack { height = true }
                }
            default:
                break
            }
        }
        return (width, height, aspect)
    }

    private func isPositiveOrDynamicDimension(_ value: PropValue) -> Bool {
        switch value {
        case let .constant(v):
            if v == .null { return false }
            if let number = v.asFiniteDouble { return number > 0 }
            if case let .string(text) = v { return !text.isEmpty }
            return false
        case .expr:
            return true
        default:
            return false
        }
    }

    private func zstackHasSizedPlaceholder(_ children: [Int32]) -> Bool {
        var stack = children
        while let index = stack.popLast() {
            let child = nodes[Int(index)]
            if isInvisiblePictureNode(child) { continue }
            if child.kind.isTransparent {
                stack.append(contentsOf: child.children)
                continue
            }
            if PictureSizeCheck.placeholderKinds.contains(child.kind) || child.kind == .image {
                let dims = pictureDimensions(of: child, parentKind: .zstack)
                if (dims.width && dims.height) || (dims.aspect && (dims.width || dims.height)) {
                    return true
                }
            }
        }
        return false
    }

    private func isProvablyHostPicture(_ node: Node, pictureSlots: inout Set<Int32>?) -> Bool {
        var sourceProp: Prop?
        var hasHostContentMode = false
        var hasHostedCrossfade = false
        for prop in node.props {
            if prop.key == .holdsFirst { return false }
            if PictureSizeCheck.iconModifierKeys.contains(prop.key) { return false }
            switch prop.key {
            case .image:
                sourceProp = prop
            case .contentMode:
                if case let .constant(.string(mode)) = prop.value {
                    if mode.hasPrefix("slice") { return false }
                    if PictureSizeCheck.hostContentModes.contains(mode) {
                        hasHostContentMode = true
                    }
                }
            case .crossfade:
                if isHostedCrossfade(prop.value) { hasHostedCrossfade = true }
            default:
                break
            }
        }
        guard let sourceProp else { return false }
        if case let .constant(value) = sourceProp.value {
            guard case let .string(name) = value, !PictureSizeCheck.isBundledIconName(name) else { return false }
            if hasHostedCrossfade || hasHostContentMode { return true }
            return PictureSizeCheck.isHostPictureLiteral(name)
        }
        if hasHostedCrossfade || hasHostContentMode { return true }
        guard case let .expr(exprIndex) = sourceProp.value else { return false }
        return exprRefersToHostPicture(exprs[Int(exprIndex)].code, pictureSlots: &pictureSlots)
    }

    private func isHostedCrossfade(_ value: PropValue) -> Bool {
        switch value {
        case let .constant(.record(fields)):
            return fields["hosted"] == .bool(true)
        case let .expr(index):
            let code = exprs[Int(index)].code
            guard case let .makeRecord(literal)? = code.last,
                  let hostedOffset = literal.keys.firstIndex(of: "hosted"),
                  let operands = stackValues(code.dropLast()),
                  operands.count == literal.keys.count else { return false }
            return operands[hostedOffset] == .bool(true)
        default:
            return false
        }
    }

    private func stackValues(_ code: ArraySlice<Instr>) -> [Value?]? {
        var stack: [Value?] = []
        var joins: Set<Int> = []
        for (index, instruction) in code.enumerated() {
            if joins.contains(index), !stack.isEmpty { stack[stack.count - 1] = nil }
            let taken: Int
            switch instruction {
            case let .push(value):
                stack.append(value)
                continue
            case .slot, .local, .localField, .localIndex: taken = 0
            case .field, .unary: taken = 1
            case .index, .binary: taken = 2
            case let .call(_, count), let .host(_, count), let .apply(_, count): taken = Int(count)
            case let .concat(count), let .makeList(count): taken = Int(count)
            case let .makeRecord(literal): taken = literal.keys.count
            case let .jump(target), let .shortCircuit(_, target):
                guard stack.popLast() != nil else { return nil }
                joins.insert(Int(target))
                continue
            case .jumpIfFalse:
                guard stack.popLast() != nil else { return nil }
                continue
            case .each, .frame, .store: return nil
            }
            guard stack.count >= taken else { return nil }
            stack.removeLast(taken)
            stack.append(nil)
        }
        if joins.contains(code.count), !stack.isEmpty { stack[stack.count - 1] = nil }
        return stack
    }

    private func exprRefersToHostPicture(_ code: [Instr], pictureSlots: inout Set<Int32>?) -> Bool {
        var hasConcat = false
        var sawBundledPrefix = false
        var sawHostSegment = false
        var sawHostLiteral = false
        var sawPictureIdentifier = false
        for instr in code {
            switch instr {
            case .concat, .binary(.add):
                hasConcat = true
            case let .push(.string(text)):
                if text.hasPrefix("theme:") || text.hasPrefix("icon.") || text.hasPrefix("symbol:") {
                    sawBundledPrefix = true
                } else {
                    if PictureSizeCheck.isHostPictureSegment(text) { sawHostSegment = true }
                    if PictureSizeCheck.isHostPictureLiteral(text) { sawHostLiteral = true }
                }
            case let .field(site):
                if PictureSizeCheck.isPictureIdentifier(site.name) { sawPictureIdentifier = true }
            case let .localField(_, site):
                if PictureSizeCheck.isPictureIdentifier(site.name) { sawPictureIdentifier = true }
            case let .slot(slotIndex):
                let resolvedSlots: Set<Int32>
                if let cached = pictureSlots {
                    resolvedSlots = cached
                } else {
                    var built: Set<Int32> = []
                    for (name, slot) in slots where PictureSizeCheck.isPictureIdentifier(name) {
                        built.insert(slot)
                    }
                    pictureSlots = built
                    resolvedSlots = built
                }
                if resolvedSlots.contains(slotIndex) {
                    sawPictureIdentifier = true
                }
            default:
                break
            }
        }
        if sawBundledPrefix && !sawHostSegment && !sawHostLiteral { return false }
        return (hasConcat && sawHostSegment) || sawHostLiteral || sawPictureIdentifier
    }

    private mutating func reportUnsizedPictures(_ found: [(node: Int32, message: String)]) {
        guard !found.isEmpty else { return }
        let sites = Dictionary(recorder.nodeSites.map { ($0.node, $0.site) }, uniquingKeysWith: { $1 })
        var warned: Set<String> = []
        for (index, message) in found {
            var site = sites[index]
            var call = recorder.nodeCalls[Int(index)]
            var component = ""
            while site.map({ $0.file == "prelude" || $0.file?.hasPrefix("prelude/") == true }) ?? true, call >= 0 {
                let symbol = recorder.symbols.calls[Int(call)]
                (site, call, component) = (symbol.site, symbol.parent, symbol.name + " has ")
            }
            guard let site, warned.insert("\(site.description) \(component)\(message)").inserted else { continue }
            var warning = error(component + message, Location(line: site.line, column: site.column))
            warning.file = site.file == sourceID ? nil : site.file
            warnings.append(warning)
        }
    }
}
