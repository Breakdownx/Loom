#if LOOM_PORTABLE
import Foundation
import LoomCompiler
import LoomCore
@testable import LoomNavigation
@testable import LoomUI
import XCTest

final class PortableHostedLayerTests: XCTestCase {
    private final class Sticker: LoomHostedArtwork {
        var spaces: [LoomColorSpace] = []
        var events: [String] = []
        override func hostChanged() { events.append(attachedHost == nil ? "detach" : "attach") }
        override func playbackChanged() { events.append(isPlayable ? "play" : "pause") }
        override func arrange(_ element: Element, size: CGSize, scale: CGFloat, theme: LoomTheme) { spaces.append(colorSpace) }
    }

    private final class Picture: LoomHostedArtwork {
        var scales: [CGFloat] = []
        override func arrange(_ element: Element, size: CGSize, scale: CGFloat, theme: LoomTheme) { scales.append(scale) }
    }

    private final class Probe: LoomHostView {
        var sizes: [CGSize] = []
        var scales: [CGFloat] = []
        override func setFrameSize(_ size: CGSize) {
            super.setFrameSize(size)
            sizes.append(size)
        }
        override func viewDidChangeBackingProperties() { scales.append(window?.backingScaleFactor ?? 0) }
    }

    private var now = 0.0
    private let window = LoomViewWindow(size: CGSize(width: 200, height: 200))
    private let red = LoomColor(red: 1, green: 0, blue: 0, alpha: 1)
    private let blue = LoomColor(red: 0, green: 0, blue: 1, alpha: 1)

    override func setUp() {
        super.setUp()
        now = max(LoomHostClock.now, LoomHostMotion.latest)
        LoomHostMotion.now = { [unowned self] in self.now }
    }

    override func tearDown() {
        window.root.subviews.forEach { $0.removeFromSuperview() }
        now += 30
        LoomHostMotion.advance(to: now)
        LoomHostMotion.now = { LoomHostClock.now }
        super.tearDown()
    }

    private func pass(_ seconds: Double) {
        now += seconds
        LoomHostMotion.advance(to: now)
    }

    private func placed(_ layer: SimpleLayer) throws -> SimpleLayer {
        let view = LoomHostView(frame: CGRect(x: 0, y: 0, width: 200, height: 200))
        window.root.addSubview(view)
        try XCTUnwrap(view.layer).addSublayer(layer)
        return layer
    }

    private func box(_ side: CGFloat = 20, at origin: CGPoint = CGPoint(x: 10, y: 10)) -> SimpleLayer {
        SimpleLayer(frame: CGRect(origin: origin, size: CGSize(width: side, height: side)))
    }

    private func drawn(_ layer: SimpleLayer) throws -> (grid: LoomPixelGrid, frame: CGRect) {
        let flat = try XCTUnwrap(layer.flattened(scale: 1, visible: CGRect(x: -500, y: -500, width: 1000, height: 1000)))
        return (try XCTUnwrap(LoomPixelGrid(flat.image)), flat.frame)
    }

    private func pixel(_ layer: SimpleLayer, _ x: Int, _ y: Int) throws -> [Int] {
        let drawn = try drawn(layer), column = x - Int(drawn.frame.minX), row = y - Int(drawn.frame.minY)
        guard column >= 0, row >= 0, column < drawn.grid.width, row < drawn.grid.height else { return [0, 0, 0, 0] }
        let color = drawn.grid.bytes(column, row)
        return [Int(color.z), Int(color.y), Int(color.x), Int(color.w)]
    }

    private func solid(_ color: [UInt8], side: Int = 4) throws -> LoomPixelImage {
        let bytes = (0 ..< side * side).flatMap { _ in [color[2], color[1], color[0], color[3]] }
        return try XCTUnwrap(LoomBitmap.image(bytes, width: side, height: side, bytesPerRow: side * 4, space: LoomRasterSpace.sRGB))
    }

    func testAHostedArtworkKeepsTheColorSpaceOfItsLastUpdate() throws {
        #if canImport(CoreGraphics)
        let wide = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        #else
        let wide = try XCTUnwrap(LoomColorSpace(name: "kCGColorSpaceDisplayP3"))
        #endif
        let view = LoomView(document: try LoomCompiler.compile("Rect()"), context: LoomUIContext(theme: .light, localize: { $0 }), frame: CGRect(x: 0, y: 0, width: 30, height: 20), trust: .app)
        let sticker = Sticker(), host = LoomHostView(frame: .zero)
        XCTAssertIdentical(sticker.colorSpace, LoomRasterSpace.sRGB)
        sticker.update(view.runtime.root, size: CGSize(width: 8, height: 8), scale: 2, space: wide, theme: .light)
        XCTAssertEqual(sticker.colorSpace, wide)
        XCTAssertEqual(sticker.spaces, [wide])
        XCTAssertNil(sticker.host)
        sticker.attached(to: host)
        XCTAssertIdentical(sticker.host, host)
        sticker.setPlayable(true)
        sticker.setPlayable(false)
        sticker.attached(to: nil)
        XCTAssertEqual(sticker.events, ["attach", "play", "pause", "detach"])
        XCTAssertIdentical(sticker.layer.appKitLayer, sticker.layer)
        XCTAssertNil(view.runtime.root.appKitLayer)
        XCTAssertFalse(view.runtime.root.isMounted)
    }

    func testKeyframesMoveAndFadeALayerAndEndOnce() throws {
        let layer = try placed(box())
        var ended = 0
        XCTAssertTrue(LoomHostedKeyframes.run(["x": [10, 0], "opacity": [0, 1], "duration": 1], on: layer, key: "in") { ended += 1 })
        XCTAssertEqual(layer.animationKeys(), ["in.x", "in.opacity"])
        XCTAssertEqual(layer.shownFrame.minX, 20, accuracy: 0.01)
        XCTAssertEqual(layer.shownOpacity, 0, accuracy: 0.01)
        pass(0.5)
        XCTAssertEqual(layer.shownFrame.minX, 15, accuracy: 0.01)
        XCTAssertEqual(layer.shownOpacity, 0.5, accuracy: 0.01)
        XCTAssertEqual(layer.frame.minX, 10)
        XCTAssertEqual(layer.opacity, 1)
        XCTAssertEqual(ended, 0)
        pass(0.6)
        XCTAssertEqual(layer.shownFrame.minX, 10)
        XCTAssertEqual(layer.shownOpacity, 1)
        XCTAssertNil(layer.animationKeys())
        pass(0.5)
        XCTAssertEqual(ended, 1)
    }

    func testAbsoluteKeyframesPlaceAndSizeALayer() throws {
        let layer = try placed(box())
        XCTAssertTrue(LoomHostedKeyframes.run(["absolute": true, "x": [20, 60], "y": [20, 20], "width": [20, 40], "height": [20, 60], "duration": 1], on: layer, key: "grow"))
        pass(0.5)
        XCTAssertEqual(layer.shownFrame, CGRect(x: 25, y: 0, width: 30, height: 40))
        XCTAssertEqual(layer.frame, CGRect(x: 10, y: 10, width: 20, height: 20))
        XCTAssertEqual(layer.animationKeys(), ["grow.position", "grow.bounds"])
    }

    func testScaleRadiusAndColorFollowTheClock() throws {
        let layer = try placed(box())
        layer.backgroundColor = blue
        XCTAssertTrue(LoomHostedKeyframes.run(["scale": [0.5, 1.5], "cornerRadius": [0, 8], "params": ["color": [0, 1]], "duration": 1], on: layer, key: "pop",
                                              color: { LoomColor(red: CGFloat($0), green: 0, blue: 0, alpha: 1) }))
        XCTAssertEqual(layer.shownFrame, CGRect(x: 15, y: 15, width: 10, height: 10))
        pass(0.5)
        XCTAssertEqual(layer.shownFrame, CGRect(x: 10, y: 10, width: 20, height: 20))
        XCTAssertEqual(layer.shownCornerRadius, 4, accuracy: 0.01)
        XCTAssertEqual(LoomLayerRaster.channels(try XCTUnwrap(layer.shownBackground)).red, 0.5, accuracy: 0.01)
        XCTAssertEqual(layer.presentation()?.cornerRadius ?? 0, 4, accuracy: 0.01)
    }

    func testKeptKeyframesHoldBothEndsUntilTheyAreRemoved() throws {
        let layer = try placed(box())
        var ended = 0
        XCTAssertTrue(LoomHostedKeyframes.run(["opacity": [0.25, 0.75], "duration": 1, "delay": 0.5, "keep": true], on: layer, key: "kept") { ended += 1 })
        XCTAssertEqual(layer.shownOpacity, 0.25, accuracy: 0.01)
        pass(1)
        XCTAssertEqual(layer.shownOpacity, 0.5, accuracy: 0.01)
        pass(2)
        XCTAssertEqual(layer.shownOpacity, 0.75, accuracy: 0.01)
        XCTAssertEqual(ended, 1)
        pass(2)
        XCTAssertEqual(layer.animationKeys(), ["kept"])
        layer.stopLoomMotion()
        XCTAssertEqual(layer.shownOpacity, 0.75, accuracy: 0.01)
        layer.removeAnimation(forKey: "kept")
        XCTAssertEqual(layer.shownOpacity, 1)
        XCTAssertNil(layer.animationKeys())
        XCTAssertEqual(ended, 1)
    }

    func testALayerRemovedWhileItPlaysEndsItsRunOnce() throws {
        let layer = try placed(box())
        var ended = 0
        XCTAssertTrue(LoomHostedKeyframes.run(["opacity": [0, 1], "duration": 10], on: layer, key: "long") { ended += 1 })
        pass(1)
        XCTAssertEqual(ended, 0)
        layer.removeFromSuperlayer()
        pass(1)
        XCTAssertEqual(ended, 1)
        XCTAssertNil(layer.animationKeys())
        XCTAssertEqual(layer.shownOpacity, 1)
        pass(20)
        XCTAssertEqual(ended, 1)
    }

    func testAReplacedRunAndARemovedRunCompleteOnce() throws {
        let layer = try placed(box())
        var ends: [String] = []
        LoomHostedKeyframes.run(["opacity": [0, 1], "duration": 10], on: layer, key: "fade") { ends.append("first") }
        LoomHostedKeyframes.run(["opacity": [1, 0], "duration": 10], on: layer, key: "fade") { ends.append("second") }
        XCTAssertEqual(ends, ["first"])
        XCTAssertEqual(layer.shownOpacity, 1, accuracy: 0.01)
        layer.removeAllAnimations()
        XCTAssertEqual(ends, ["first", "second"])
        XCTAssertNil(layer.animationKeys())
        pass(20)
        XCTAssertEqual(ends, ["first", "second"])
    }

    func testARunStartedFromACompletionKeepsPlaying() throws {
        let layer = try placed(box())
        LoomHostedKeyframes.run(["opacity": [0, 1], "duration": 1], on: layer, key: "one") {
            LoomHostedKeyframes.run(["opacity": [1, 0], "duration": 1], on: layer, key: "two")
        }
        pass(1.1)
        XCTAssertEqual(layer.animationKeys(), ["two"])
        pass(0.5)
        XCTAssertEqual(layer.shownOpacity, 0.5, accuracy: 0.02)
    }

    func testEmptyAndHugeLayersAreSafe() throws {
        let empty = try placed(SimpleLayer(frame: .zero))
        XCTAssertFalse(LoomHostedKeyframes.run(["strokeEnd": [0, 1], "strokeMask": ["path": "M0 0 L1 1"], "duration": 1], on: empty, key: "draw"))
        XCTAssertNil(empty.mask)
        XCTAssertNil(empty.animationKeys())
        XCTAssertNil(empty.flattened(scale: 1, visible: CGRect(x: 0, y: 0, width: 100, height: 100)))
        let gradient = LoomEffects.gradientLayer(scale: 2)
        gradient.colors = [red, blue]
        XCTAssertNil(gradient.paintedPicture)
        gradient.frame = CGRect(x: 0, y: 0, width: 1_000_000, height: 1_000_000)
        XCTAssertNil(gradient.paintedPicture)
        XCTAssertNil(gradient.flattened(scale: 2, visible: CGRect(x: 0, y: 0, width: 1e7, height: 1e7)))
        let shape = LoomEffects.shapeLayer(scale: 2)
        XCTAssertNil(shape.paintedPicture)
        shape.path = LoomEffects.polygonPath([])
        XCTAssertNil(shape.paintedPicture)
        shape.path = LoomEffects.polygonPath([.zero, CGPoint(x: 1e9, y: 0), CGPoint(x: 0, y: 1e9)])
        XCTAssertNil(shape.paintedPicture)
        shape.path = LoomEffects.polygonPath([.zero, CGPoint(x: CGFloat.infinity, y: 0), CGPoint(x: 0, y: CGFloat.nan)])
        XCTAssertNil(shape.paintedPicture)
    }

    func testAStrokeShowsAsFarAsItsRunSays() throws {
        let layer = try placed(SimpleLayer(frame: CGRect(x: 0, y: 0, width: 100, height: 100)))
        layer.backgroundColor = red
        XCTAssertTrue(LoomHostedKeyframes.run(["strokeEnd": [0, 1], "strokeMask": ["path": "M0 50 L100 50", "lineWidth": 20], "duration": 1], on: layer, key: "draw"))
        XCTAssertEqual(layer.mask?.name, LoomHostedKeyframes.strokeMaskName)
        pass(0.5)
        XCTAssertEqual(try pixel(layer, 25, 50), [255, 0, 0, 255])
        XCTAssertEqual(try pixel(layer, 80, 50)[3], 0)
        XCTAssertEqual(try pixel(layer, 25, 20)[3], 0)
        pass(0.6)
        XCTAssertNil(layer.mask)
        XCTAssertEqual(try pixel(layer, 80, 50), [255, 0, 0, 255])
    }

    func testAFadeShowsTheOldPictureLeaving() throws {
        let layer = try placed(box())
        layer.backgroundColor = red
        LoomHostedKeyframes.transition(["transition": "fade", "duration": 1], on: layer, key: "swap")
        layer.backgroundColor = blue
        XCTAssertEqual(try pixel(layer, 20, 20), [255, 0, 0, 255])
        pass(0.5)
        let middle = try pixel(layer, 20, 20)
        XCTAssertEqual(Double(middle[0]), 128, accuracy: 2)
        XCTAssertEqual(Double(middle[2]), 128, accuracy: 2)
        XCTAssertEqual(middle[3], 255)
        pass(0.6)
        XCTAssertEqual(try pixel(layer, 20, 20), [0, 0, 255, 255])
        XCTAssertNil(layer.animationKeys())
    }

    func testASequenceShowsItsFramesInTurn() throws {
        let layer = try placed(box())
        let frames = [try solid([255, 0, 0, 255]), try solid([0, 255, 0, 255]), try solid([0, 0, 255, 255])]
        func shown() -> Int? { layer.picture.flatMap { picture in frames.firstIndex { $0 === picture } } }
        LoomHostedKeyframes.sequence(["duration": 3, "repeat": true], frames: frames, on: layer, key: "film")
        XCTAssertEqual(shown(), 0)
        pass(1.5)
        XCTAssertEqual(shown(), 1)
        pass(1)
        XCTAssertEqual(shown(), 2)
        pass(1)
        XCTAssertEqual(shown(), 0)
        LoomHostedKeyframes.sequence(["duration": 3, "frame": 2], frames: frames, on: layer, key: "film")
        pass(1.5)
        XCTAssertEqual(shown(), 1)
        pass(2)
        XCTAssertEqual(shown(), 2)
        XCTAssertNil(layer.animationKeys())
        LoomHostedKeyframes.sequence([:], frames: [], on: layer, key: "film")
        XCTAssertNil(layer.picture)
    }

    func testABorderAndAnEnlargedPictureAreDrawnOnce() throws {
        let framed = box(), film = box()
        framed.borderWidth = 2
        framed.borderColor = red
        film.contents = try solid([255, 0, 0, 255])
        film.magnificationFilter = .nearest
        let border = try XCTUnwrap(framed.paintedBorder?.image), sharp = try XCTUnwrap(film.paintedPicture?.image)
        XCTAssertEqual(sharp.width, Int(20 * SimpleLayer.screenScale))
        XCTAssertTrue(framed.paintedBorder?.image === border)
        XCTAssertTrue(film.paintedPicture?.image === sharp)
        framed.borderColor = blue
        film.contents = try solid([0, 255, 0, 255])
        XCTAssertFalse(framed.paintedBorder?.image === border)
        XCTAssertFalse(film.paintedPicture?.image === sharp)
    }

    func testAMaskedLayerIsNotDrawnAgainWhenItScrollsOrSomethingElseMoves() throws {
        let layer = try placed(box()), child = box(at: .zero), mask = LoomEffects.shapeLayer(scale: 1), elsewhere = try placed(box())
        child.backgroundColor = red
        layer.addSublayer(child)
        mask.path = LoomEffects.ellipsesPath([layer.bounds])
        layer.mask = mask
        let area = CGRect(x: 0, y: 0, width: 100, height: 100)
        let first = try XCTUnwrap(layer.flattened(scale: 1, visible: area)?.image)
        XCTAssertTrue(layer.flattened(scale: 1, visible: area.offsetBy(dx: 0, dy: 15))?.image === first)
        XCTAssertNil(layer.flattened(scale: 1, visible: area.offsetBy(dx: 0, dy: 500)))
        elsewhere.animateAlpha(from: 0, to: 1, duration: 1)
        XCTAssertTrue(layer.flattened(scale: 1, visible: area)?.image === first)
        child.animateAlpha(from: 0, to: 1, duration: 1)
        pass(0.25)
        let early = try pixel(layer, 20, 20)[3]
        pass(0.5)
        XCTAssertGreaterThan(try pixel(layer, 20, 20)[3], early)
    }

    private func hosting(_ source: String, _ picture: Picture) throws -> LoomView {
        let view = LoomView(document: try LoomCompiler.compile(source), context: LoomUIContext(theme: .light, localize: { $0 }), frame: CGRect(x: 0, y: 0, width: 40, height: 40), trust: .app)
        view.hostedLayers = { $0.kind == .media ? picture : nil }
        window.root.addSubview(view)
        view.layoutSubtreeIfNeeded()
        return view
    }

    func testAHostedLayerTakesTheScaleOfItsWindow() throws {
        let picture = Picture()
        window.backingScaleFactor = 1
        let view = try hosting("Media(\"sticker\").frame(width: 30, height: 30)", picture)
        let layer = try XCTUnwrap(picture.nativeContent as? SimpleLayer)
        XCTAssertEqual(picture.scales, [1])
        XCTAssertEqual(layer.contentsScale, 1)
        window.backingScaleFactor = 3
        XCTAssertEqual(picture.scales, [1, 3])
        XCTAssertEqual(layer.contentsScale, 3)
        XCTAssertNotNil(view.window)
    }

    func testASnapshotDrawsTheHostedLayersOverTheDocument() throws {
        let picture = Picture()
        try XCTUnwrap(picture.nativeContent as? SimpleLayer).backgroundColor = red
        window.backingScaleFactor = 1
        let view = try hosting("VStack(spacing: 0) { Rect().frame(height: 10); Media(\"sticker\").frame(width: 20, height: 20) }", picture)
        let drawn = view.drawingHostedLayers(over: try solid([0, 0, 255, 255], side: 40), scale: 1)
        let grid = try XCTUnwrap(LoomPixelGrid(drawn))
        XCTAssertEqual([Int(grid.bytes(20, 20).z), Int(grid.bytes(20, 20).x)], [255, 0])
        XCTAssertEqual([Int(grid.bytes(4, 20).z), Int(grid.bytes(4, 20).x)], [0, 255])
        XCTAssertEqual([Int(grid.bytes(20, 4).z), Int(grid.bytes(20, 4).x)], [0, 255])
    }

    func testAHostedLayerKnowsTheRoundedCardsThatCutIt() throws {
        let picture = Picture()
        let view = try hosting("""
        state radius = 10
        ZStack(alignment: .topLeading) {
            VStack(spacing: 0) { Media("sticker").frame(width: 40, height: 20); Rect().frame(width: 40, height: 20) }.frame(width: 40, height: 40).cornerRadius(radius, curve: "continuous").clip()
        }.frame(width: 40, height: 40).cornerRadius(4)
        """, picture)
        let hosted = try XCTUnwrap(view.subviews.first)
        let card = CGRect(x: 0, y: 0, width: 40, height: 40)
        XCTAssertEqual(hosted.roundedClips, [LoomRoundedClip(card, corners: corners(10), isContinuous: true)])
        view.runtime.set("radius", .double(90))
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(hosted.roundedClips.map(\.corners), [corners(20)])
        view.runtime.set("radius", .double(0))
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(hosted.roundedClips, [])
        view.runtime.set("radius", .double(10))
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(hosted.roundedClips.count, 1)
        hosted.removeFromSuperview()
        XCTAssertEqual(hosted.roundedClips, [])
    }

    private func corners(_ radius: CGFloat) -> LoomCornerGeometry {
        LoomCornerGeometry(topLeading: radius, topTrailing: radius, bottomLeading: radius, bottomTrailing: radius)
    }

    func testARoundedClipCutsOnlyWhatReachesIntoItsCorners() {
        let clip = LoomRoundedClip(CGRect(x: 10, y: 10, width: 100, height: 100), corners: LoomCornerGeometry(topLeading: 20, topTrailing: 0, bottomLeading: 0, bottomTrailing: 10))
        XCTAssertTrue(clip.cuts(CGRect(x: 0, y: 0, width: 200, height: 200)))
        XCTAssertTrue(clip.cuts(CGRect(x: 10, y: 10, width: 5, height: 5)))
        XCTAssertFalse(clip.cuts(CGRect(x: 17, y: 17, width: 20, height: 20)))
        XCTAssertFalse(clip.cuts(CGRect(x: 60, y: 10, width: 50, height: 60)))
        XCTAssertFalse(clip.cuts(CGRect(x: 10, y: 60, width: 60, height: 50)))
        XCTAssertTrue(clip.cuts(CGRect(x: 60, y: 60, width: 80, height: 80)))
        XCTAssertFalse(clip.cuts(CGRect(x: 200, y: 200, width: 10, height: 10)))
        let smooth = LoomRoundedClip(clip.rect, corners: clip.corners, isContinuous: true)
        XCTAssertTrue(smooth.cuts(CGRect(x: 35, y: 10, width: 20, height: 20)))
        XCTAssertFalse(clip.cuts(CGRect(x: 35, y: 10, width: 20, height: 20)))
        let doubled = clip.placed(at: CGPoint(x: 5, y: 0), scale: CGSize(width: 2, height: 2))
        XCTAssertEqual(doubled.rect, CGRect(x: 25, y: 20, width: 200, height: 200))
        XCTAssertEqual([doubled.corners.topLeading, doubled.corners.bottomTrailing], [40, 20])
        XCTAssertNil(clip.radius(filling: clip.rect))
        XCTAssertEqual(LoomRoundedClip(clip.rect, corners: corners(8)).radius(filling: clip.rect.offsetBy(dx: 0.2, dy: 0)), 8)
        XCTAssertNil(LoomRoundedClip(clip.rect, corners: corners(8)).radius(filling: clip.rect.insetBy(dx: 0, dy: 3)))
    }

    func testAScaleMovesAHostedLayerWithoutArrangingItAgain() throws {
        let picture = Picture()
        try XCTUnwrap(picture.nativeContent as? SimpleLayer).backgroundColor = red
        window.backingScaleFactor = 1
        let view = try hosting("state zoom = 1.0\nMedia(\"sticker\").frame(width: 40, height: 40).scale(zoom).anchor(.topLeading)", picture)
        let hosted = try XCTUnwrap(view.subviews.first as? LoomLayerView), arranged = picture.scales.count
        view.runtime.set("zoom", .double(0.5))
        view.updateNow()
        XCTAssertEqual(hosted.frame, CGRect(x: 0, y: 0, width: 20, height: 20))
        XCTAssertEqual(hosted.contentScale, CGSize(width: 0.5, height: 0.5))
        XCTAssertEqual(picture.nativeContent.bounds.size, CGSize(width: 40, height: 40))
        view.moveHostedLayers()
        XCTAssertLessThanOrEqual(picture.scales.count, arranged + 1)
        XCTAssertFalse(view.slotsLag)
        let grid = try XCTUnwrap(LoomPixelGrid(view.drawingHostedLayers(over: try solid([0, 0, 255, 255], side: 40), scale: 1)))
        XCTAssertEqual([grid.bytes(10, 10), grid.bytes(18, 18), grid.bytes(22, 10), grid.bytes(10, 22)].map { [Int($0.z), Int($0.x)] }, [[255, 0], [255, 0], [0, 255], [0, 255]])
        view.runtime.set("zoom", .double(0))
        view.updateNow()
        XCTAssertEqual(hosted.contentScale, .zero)
    }

    func testAPosedLayerKnowsItsFrameAndWhatShowsOfIt() {
        let still = LoomPosedLayer(size: CGSize(width: 40, height: 20), toView: CGAffineTransform(translationX: 10, y: 5))
        XCTAssertEqual(still.frame, CGRect(x: 10, y: 5, width: 40, height: 20))
        XCTAssertEqual(still.scale, CGSize(width: 1, height: 1))
        XCTAssertEqual(still.visible(in: CGRect(x: 0, y: 0, width: 100, height: 50)), CGRect(x: -10, y: -5, width: 100, height: 50))
        let halved = LoomPosedLayer(size: still.size, toView: CGAffineTransform(scaleX: 0.5, y: 0.25))
        XCTAssertEqual(halved.frame, CGRect(x: 0, y: 0, width: 20, height: 5))
        XCTAssertEqual(halved.visible(in: CGRect(x: 0, y: 0, width: 100, height: 50)), CGRect(x: 0, y: 0, width: 200, height: 200))
        XCTAssertTrue(LoomPosedLayer(size: still.size, toView: CGAffineTransform(scaleX: 0, y: 1)).visible(in: still.frame).isNull)
        XCTAssertEqual(LoomPosedLayer().scale, CGSize(width: 1, height: 1))
    }

    func testAShrunkPictureFollowsTheMinificationFilter() throws {
        let columns = (0 ..< 64).flatMap { index -> [UInt8] in index % 2 == 0 ? [0, 0, 0, 255] : [255, 255, 255, 255] }
        let picture = try XCTUnwrap(LoomBitmap.image(columns, width: 8, height: 8, bytesPerRow: 32, space: LoomRasterSpace.sRGB))
        let layer = try placed(box(4))
        layer.contents = picture
        layer.magnificationFilter = .nearest
        let blended = try pixel(layer, 10, 10)[0]
        XCTAssertTrue((127 ... 128).contains(blended), "\(blended)")
        layer.magnificationFilter = .linear
        layer.minificationFilter = .nearest
        XCTAssertEqual(try pixel(layer, 10, 10)[0], 255)
        XCTAssertEqual(SimpleLayer(layer: layer).minificationFilter, .nearest)
    }

    func testAHostViewSubclassHearsItsSizeAndBackingChanges() {
        let probe = Probe(frame: .zero)
        window.backingScaleFactor = 2
        window.root.addSubview(probe)
        probe.frame = CGRect(x: 0, y: 0, width: 10, height: 10)
        probe.setFrameSize(CGSize(width: 20, height: 10))
        probe.setFrameOrigin(CGPoint(x: 3, y: 0))
        window.backingScaleFactor = 1
        XCTAssertEqual(probe.sizes, [CGSize(width: 10, height: 10), CGSize(width: 20, height: 10)])
        XCTAssertEqual(probe.scales, [2, 1])
    }

    func testAFadeOfAVeryTallLayerStartsFromItsOldPicture() throws {
        let layer = try placed(SimpleLayer(frame: CGRect(x: 0, y: 0, width: 100, height: 5000)))
        layer.backgroundColor = red
        LoomHostedKeyframes.transition(["transition": "fade", "duration": 1], on: layer, key: "fade")
        let old = try XCTUnwrap(layer.runs?.pose.transition?.image)
        XCTAssertLessThanOrEqual(old.height, 8192)
    }

    func testAnEnlargedPictureGoesWithItsSource() throws {
        let layer = try placed(box())
        layer.magnificationFilter = .nearest
        weak var source: LoomPixelImage?
        try {
            let picture = try solid([255, 0, 0, 255])
            source = picture
            layer.contents = picture
            XCTAssertNotNil(layer.paintedPicture)
        }()
        layer.contents = nil
        XCTAssertNil(source)
    }

    func testAFinishedFadeKeepsNoRaster() throws {
        let layer = try placed(box())
        layer.backgroundColor = red
        LoomHostedKeyframes.transition(["transition": "fade", "duration": 1], on: layer, key: "fade")
        XCTAssertNotNil(layer.flattened(scale: 1, visible: CGRect(x: 0, y: 0, width: 100, height: 100)))
        XCTAssertNotNil(layer.flat)
        pass(2)
        XCTAssertNil(layer.flat)
    }

    func testAPictureMaskCutsAGradientAndAShapeAndShowsNothingByItself() throws {
        let half = try XCTUnwrap(LoomBitmap.image((0 ..< 4).flatMap { _ in [UInt8](repeating: 255, count: 8) + [UInt8](repeating: 0, count: 8) }, width: 4, height: 4, bytesPerRow: 16, space: LoomRasterSpace.sRGB))
        let gradient = LoomEffects.gradientLayer(scale: 1), shape = LoomEffects.shapeLayer(scale: 1), bare = SimpleLayer()
        gradient.colors = [red, red]
        shape.fillColor = blue
        shape.path = LoomEffects.polygonPath([.zero, CGPoint(x: 20, y: 0), CGPoint(x: 20, y: 20), CGPoint(x: 0, y: 20)])
        for layer in [gradient, shape, bare] {
            layer.frame = CGRect(x: 0, y: 0, width: 20, height: 20)
            let mask = box(20, at: .zero)
            mask.contents = half
            layer.mask = mask
            XCTAssertTrue(layer.needsFlattening)
        }
        XCTAssertEqual(try pixel(gradient, 4, 10), [255, 0, 0, 255])
        XCTAssertEqual(try pixel(gradient, 16, 10)[3], 0)
        XCTAssertEqual(try pixel(shape, 4, 10), [0, 0, 255, 255])
        XCTAssertEqual(try pixel(shape, 16, 10)[3], 0)
        XCTAssertNil(bare.flattened(scale: 1, visible: CGRect(x: 0, y: 0, width: 20, height: 20)))
        bare.backgroundColor = red
        XCTAssertFalse(bare.needsFlattening)
    }

    func testABorderWithoutAColorIsBlackAsOnTheMac() throws {
        let layer = try placed(box())
        layer.borderWidth = 2
        let ring = try XCTUnwrap(layer.paintedBorder?.image), grid = try XCTUnwrap(LoomPixelGrid(ring))
        let edge = grid.bytes(0, ring.height / 2)
        XCTAssertEqual([Int(edge.x), Int(edge.y), Int(edge.z), Int(edge.w)], [0, 0, 0, 255])
    }

    func testARepeatingFilmOnAMaskSetAFrameLaterPlays() throws {
        let mask = box(), frames = [try solid([255, 0, 0, 255]), try solid([0, 255, 0, 255])]
        LoomHostedKeyframes.sequence(["duration": 2, "repeat": true], frames: frames, on: mask, key: "film")
        pass(0.1)
        let layer = try placed(box())
        layer.mask = mask
        pass(0.1)
        pass(1.2)
        XCTAssertTrue(mask.picture === frames[1])
    }

    func testAVeryTallGradientIsDrawnAtALowerResolution() throws {
        let gradient = LoomEffects.gradientLayer(scale: 2)
        gradient.frame = CGRect(x: 0, y: 0, width: 100, height: 5000)
        gradient.colors = [red, blue]
        let shown = try XCTUnwrap(gradient.paintedPicture)
        XCTAssertEqual(shown.frame, CGRect(x: 0, y: 0, width: 100, height: 5000))
        XCTAssertLessThanOrEqual(shown.image.height, 8192)
        XCTAssertGreaterThan(shown.image.height, 8000)
    }

    func testARepeatingFilmAsksForNoFramesWhileItsLayerIsOutOfTheWindow() throws {
        let layer = box(), frames = [try solid([255, 0, 0, 255]), try solid([0, 255, 0, 255])]
        LoomHostedKeyframes.sequence(["duration": 2, "repeat": true], frames: frames, on: layer, key: "film")
        let runs = try XCTUnwrap(layer.runs)
        XCTAssertFalse(runs.advance(to: now))
        _ = try placed(layer)
        XCTAssertTrue(runs.advance(to: now))
        pass(1.5)
        XCTAssertTrue(layer.picture === frames[1])
    }

    func testARasterisedLayerIsDrawnAgainOnlyWhenItChanges() throws {
        let gradient = LoomEffects.gradientLayer(scale: 1), shape = LoomEffects.shapeLayer(scale: 1)
        gradient.frame = CGRect(x: 0, y: 0, width: 16, height: 16)
        gradient.colors = [red, blue]
        shape.path = LoomEffects.polygonPath([.zero, CGPoint(x: 16, y: 0), CGPoint(x: 0, y: 16)])
        for layer in [gradient, shape] {
            let first = try XCTUnwrap(layer.paintedPicture?.image)
            XCTAssertTrue(layer.paintedPicture?.image === first)
            layer.frame = layer.frame.offsetBy(dx: 1, dy: 0)
            XCTAssertTrue(layer.paintedPicture?.image === first)
            layer.contentsScale = 2
            XCTAssertFalse(layer.paintedPicture?.image === first)
        }
        let masked = SimpleLayer(frame: CGRect(x: 0, y: 0, width: 16, height: 16))
        masked.backgroundColor = red
        masked.mask = shape
        let area = CGRect(x: 0, y: 0, width: 100, height: 100)
        let first = try XCTUnwrap(masked.flattened(scale: 1, visible: area)?.image)
        XCTAssertTrue(masked.flattened(scale: 1, visible: area)?.image === first)
        shape.path = LoomEffects.polygonPath([.zero, CGPoint(x: 8, y: 0), CGPoint(x: 0, y: 8)])
        XCTAssertFalse(masked.flattened(scale: 1, visible: area)?.image === first)
    }

    func testAClipRoundsALayerAndMorphsToNewCorners() throws {
        let layer = try placed(SimpleLayer(frame: CGRect(x: 0, y: 0, width: 40, height: 40))), size = CGSize(width: 40, height: 40)
        layer.backgroundColor = red
        LoomHostedKeyframes.clip(layer, size: size, style: ["corners": ["all": 20]])
        XCTAssertEqual(try pixel(layer, 2, 2)[3], 0)
        XCTAssertEqual(try pixel(layer, 20, 20), [255, 0, 0, 255])
        LoomHostedKeyframes.clip(layer, size: size, style: ["corners": ["all": 0], "animation": ["duration": 1, "curve": "linear"]])
        XCTAssertEqual(try pixel(layer, 2, 2)[3], 0)
        pass(0.5)
        XCTAssertEqual(try pixel(layer, 1, 1)[3], 0)
        XCTAssertEqual(try pixel(layer, 5, 5)[3], 255)
        pass(0.7)
        XCTAssertEqual(try pixel(layer, 0, 0)[3], 255)
    }

    func testOnlyTheMaskedCornersOfAFlattenedLayerAreRound() throws {
        let layer = SimpleLayer(frame: CGRect(x: 0, y: 0, width: 40, height: 40)), gradient = LoomEffects.gradientLayer(scale: 1)
        layer.backgroundColor = red
        gradient.frame = layer.frame
        gradient.colors = [red, red]
        for layer in [layer, gradient] {
            layer.cornerRadius = 16
            layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMaxYCorner]
            XCTAssertEqual(try [(1, 1), (38, 1), (1, 38), (38, 38), (20, 20)].map { try pixel(layer, $0.0, $0.1)[3] }, [0, 255, 255, 0, 255])
        }
        layer.borderWidth = 4
        layer.borderColor = blue
        XCTAssertEqual(try pixel(layer, 38, 1), [0, 0, 255, 255])
        let ring = try XCTUnwrap(LoomPixelGrid(try XCTUnwrap(layer.paintedBorder?.image))), last = ring.width - 1
        XCTAssertEqual([ring.bytes(0, 0).w, ring.bytes(last, 0).w, ring.bytes(0, last).w, ring.bytes(last, last).w, ring.bytes(last / 6, last / 6).w, ring.bytes(last / 2, last / 2).w], [0, 255, 255, 0, 255, 0])
    }

    func testAGradientRunsBetweenItsPoints() throws {
        let gradient = LoomEffects.gradientLayer(scale: 1)
        gradient.frame = CGRect(x: 0, y: 0, width: 100, height: 100)
        gradient.colors = [red, blue]
        gradient.startPoint = CGPoint(x: 0, y: 0.5)
        gradient.endPoint = CGPoint(x: 1, y: 0.5)
        XCTAssertEqual(try pixel(gradient, 0, 10)[0], 254, accuracy: 2)
        XCTAssertEqual(try pixel(gradient, 99, 90)[2], 254, accuracy: 2)
        XCTAssertEqual(try pixel(gradient, 50, 50)[0], 127, accuracy: 3)
        gradient.locations = [0.5, 1]
        XCTAssertEqual(try pixel(gradient, 40, 50), [255, 0, 0, 255])
        gradient.locations = nil
        gradient.type = .radial
        gradient.startPoint = CGPoint(x: 0.5, y: 0.5)
        gradient.endPoint = CGPoint(x: 1, y: 1)
        XCTAssertEqual(try pixel(gradient, 50, 50)[0], 252, accuracy: 4)
        XCTAssertEqual(try pixel(gradient, 99, 50)[2], 252, accuracy: 4)
        XCTAssertEqual(try pixel(gradient, 50, 0)[2], 252, accuracy: 4)
        gradient.type = .conic
        gradient.endPoint = CGPoint(x: 1, y: 0.5)
        XCTAssertEqual(try pixel(gradient, 90, 51)[0], 250, accuracy: 5)
        XCTAssertEqual(try pixel(gradient, 9, 50)[0], 127, accuracy: 6)
        XCTAssertEqual(try pixel(gradient, 90, 48)[2], 250, accuracy: 5)
        gradient.cornerRadius = 50
        XCTAssertEqual(try pixel(gradient, 2, 2)[3], 0)
    }

    func testGradientKeyframesLeaveTheirEndAndPlayTheRest() throws {
        let gradient = LoomEffects.gradientLayer(scale: 1)
        gradient.frame = CGRect(x: 0, y: 0, width: 100, height: 10)
        gradient.colors = [red, blue]
        _ = try placed(gradient)
        XCTAssertTrue(LoomHostedKeyframes.run(["params": ["endX": [0, 1], "endY": [1, 1]], "gradientStops": [[0, 0.5], [0.5, 1]], "duration": 1], on: gradient, key: "sweep"))
        XCTAssertEqual(gradient.endPoint, CGPoint(x: 1, y: 1))
        XCTAssertEqual(gradient.locations?.map(\.doubleValue), [0.5, 1])
        pass(0.5)
        XCTAssertEqual(gradient.look.end, CGPoint(x: 0.5, y: 1))
        XCTAssertEqual(gradient.look.locations, [0.25, 0.75])
    }

    func testShapesFillByTheirRuleAndStrokeTheirTrimmedPath() throws {
        let shape = LoomEffects.shapeLayer(scale: 1)
        shape.frame = CGRect(x: 0, y: 0, width: 60, height: 60)
        shape.fillColor = red
        shape.path = LoomEffects.ellipsesPath([CGRect(x: 0, y: 0, width: 60, height: 60), CGRect(x: 15, y: 15, width: 30, height: 30)])
        XCTAssertEqual(try pixel(shape, 30, 30), [255, 0, 0, 255])
        XCTAssertEqual(try pixel(shape, 2, 2)[3], 0)
        XCTAssertEqual(LoomPathFillRule.nonZero, .winding)
        shape.fillRule = .evenOdd
        XCTAssertEqual(try pixel(shape, 30, 30)[3], 0)
        XCTAssertEqual(try pixel(shape, 30, 7), [255, 0, 0, 255])
        shape.fillColor = nil
        shape.strokeColor = blue
        shape.lineWidth = 6
        shape.path = LoomEffects.polygonPath([CGPoint(x: 10, y: 10), CGPoint(x: 50, y: 10), CGPoint(x: 50, y: 50), CGPoint(x: 10, y: 50)])
        XCTAssertEqual(try pixel(shape, 30, 10), [0, 0, 255, 255])
        XCTAssertEqual(try pixel(shape, 7, 7), [0, 0, 255, 255])
        XCTAssertEqual(try pixel(shape, 30, 30)[3], 0)
        shape.lineJoin = .round
        XCTAssertEqual(try pixel(shape, 7, 7)[3], 0)
        shape.strokeEnd = 0.25
        XCTAssertEqual(try pixel(shape, 30, 10)[3], 255)
        XCTAssertEqual(try pixel(shape, 50, 30)[3], 0)
        shape.strokeStart = 0.25
        shape.strokeEnd = 0.5
        XCTAssertEqual(try pixel(shape, 30, 10)[3], 0)
        XCTAssertEqual(try pixel(shape, 50, 30)[3], 255)
        shape.strokeStart = 0.5
        XCTAssertNil(shape.flattened(scale: 1, visible: .zero))
        XCTAssertNotNil(LoomEffects.vectorPath("M0 0 L10 0 Q10 10 0 10 Z"))
        XCTAssertNil(LoomEffects.vectorPath("nothing"))
    }

    func testAMaskAndABorderShapeALayer() throws {
        let layer = SimpleLayer(frame: CGRect(x: 0, y: 0, width: 40, height: 40)), mask = LoomEffects.shapeLayer(scale: 1), child = SimpleLayer(frame: CGRect(x: 0, y: 0, width: 40, height: 40))
        child.backgroundColor = red
        layer.addSublayer(child)
        mask.frame = layer.bounds
        mask.path = LoomEffects.ellipsesPath([layer.bounds])
        layer.mask = mask
        XCTAssertTrue(layer.needsFlattening)
        XCTAssertEqual(try pixel(layer, 20, 20), [255, 0, 0, 255])
        XCTAssertEqual(try pixel(layer, 2, 2)[3], 0)
        layer.mask = nil
        XCTAssertFalse(layer.needsFlattening)
        layer.borderWidth = 4
        layer.borderColor = blue
        XCTAssertEqual(try pixel(layer, 1, 20), [0, 0, 255, 255])
        XCTAssertEqual(try pixel(layer, 20, 20), [255, 0, 0, 255])
        let border = try XCTUnwrap(layer.paintedBorder)
        XCTAssertEqual(border.frame, layer.bounds)
        layer.masksToBounds = true
        layer.cornerRadius = 20
        XCTAssertEqual(try pixel(layer, 2, 2)[3], 0)
        layer.opacity = 0.5
        XCTAssertEqual(Double(try pixel(layer, 20, 20)[3]), 128, accuracy: 2)
    }

    func testAChildThatStartsBetweenTwoPixelsStaysInsideThePicture() throws {
        for step in 1 ..< 100 {
            let layer = SimpleLayer(frame: CGRect(x: -20, y: -20, width: 40, height: 40)), child = SimpleLayer(frame: CGRect(x: CGFloat(step) / 100, y: CGFloat(step) / 100, width: 80, height: 80))
            layer.masksToBounds = true
            child.backgroundColor = red
            layer.addSublayer(child)
            let flat = try XCTUnwrap(layer.flattened(scale: 1.5, visible: CGRect(x: -200, y: -200, width: 400, height: 400)))
            let grid = try XCTUnwrap(LoomPixelGrid(flat.image))
            XCTAssertEqual(grid.bytes(30, 30), SIMD4(0, 0, 255, 255))
        }
    }

    func testPicturesAreBlendedToTheNearestLevel() throws {
        let area = CGRect(x: 0, y: 0, width: 256, height: 4)
        func levels(_ value: (Int) -> [Int]) throws -> LoomLayerCanvas {
            let bytes = (0 ..< 1024).flatMap { value($0 % 256).map { UInt8($0) } }
            let image = try XCTUnwrap(LoomBitmap.image(bytes, width: 256, height: 4, bytesPerRow: 1024, space: LoomRasterSpace.sRGB))
            var canvas = try XCTUnwrap(LoomLayerCanvas(covering: area))
            LoomLayerRaster.draw(image, in: area, into: &canvas, .identity, nearest: true, tint: nil, clip: nil)
            XCTAssertEqual(try XCTUnwrap(LoomPixelGrid(try XCTUnwrap(canvas.image()))).pixels, bytes)
            return canvas
        }
        let below = try levels { [255 - $0, $0 / 2, 0, 255] }, above = try levels { [$0, $0 / 3, 0, $0] }
        for opacity in [Float(1), 0.5, 0.2] {
            var canvas = below
            canvas.composite(above, opacity: opacity)
            for index in canvas.pixels.indices {
                let under = below.pixels[index], over = above.pixels[index], rest = 1 - Float(over.w) / 255 * opacity
                for lane in 0 ..< 4 {
                    let expected = Float(over[lane]) * opacity + Float(under[lane]) * rest
                    XCTAssertEqual(Float(canvas.pixels[index][lane]), expected, accuracy: 0.501)
                }
            }
        }
        var masked = above, empty = above.empty()
        masked.multiply { column, _ in Float(column) / 255 }
        XCTAssertEqual(masked.pixels[255], above.pixels[255])
        XCTAssertEqual(masked.pixels[128].w, 64)
        XCTAssertEqual(masked.pixels[0], .zero)
        empty.composite(above, opacity: 1)
        XCTAssertEqual(empty.pixels, above.pixels)
    }

    func testALayerWhoseGeometryIsFlippedLaysItsSublayersFromTheBottom() throws {
        let layer = SimpleLayer(frame: CGRect(x: 0, y: 0, width: 20, height: 20)), child = SimpleLayer(frame: CGRect(x: 0, y: 0, width: 20, height: 4)), inner = SimpleLayer(frame: CGRect(x: 0, y: 0, width: 4, height: 1))
        child.backgroundColor = red
        layer.addSublayer(child)
        child.addSublayer(inner)
        layer.backgroundColor = blue
        XCTAssertEqual(try pixel(layer, 10, 1), [255, 0, 0, 255])
        XCTAssertTrue(child.contentsAreFlipped())
        layer.isGeometryFlipped = true
        XCTAssertEqual(try pixel(layer, 10, 1), [0, 0, 255, 255])
        XCTAssertEqual(try pixel(layer, 10, 18), [255, 0, 0, 255])
        XCTAssertEqual(child.shownFrame.minY, 16)
        XCTAssertEqual(child.frame.minY, 0)
        XCTAssertFalse(child.contentsAreFlipped())
        XCTAssertEqual(inner.shownFrame.minY, 3)
        XCTAssertEqual(child.convert(CGPoint(x: 1, y: 0), to: layer), CGPoint(x: 1, y: 0))
        XCTAssertEqual(child.convert(CGPoint(x: 1, y: 0), to: nil), CGPoint(x: 1, y: 20))
        XCTAssertEqual(child.convert(CGPoint(x: 1, y: 20), from: nil), CGPoint(x: 1, y: 0))
        child.isGeometryFlipped = true
        XCTAssertTrue(child.contentsAreFlipped())
        XCTAssertEqual(inner.shownFrame.minY, 0)
    }

    func testSublayersFollowTheSizeOfTheirLayerByTheirMask() {
        let layer = SimpleLayer(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        let filling = SimpleLayer(frame: CGRect(x: 10, y: 10, width: 80, height: 80)), cornered = SimpleLayer(frame: CGRect(x: 90, y: 90, width: 10, height: 10)), still = SimpleLayer(frame: CGRect(x: 1, y: 2, width: 3, height: 4))
        filling.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        cornered.autoresizingMask = [.layerMinXMargin, .layerMinYMargin]
        [filling, cornered, still].forEach(layer.addSublayer)
        layer.bounds.size = CGSize(width: 150, height: 60)
        XCTAssertEqual(filling.frame, CGRect(x: 10, y: 10, width: 130, height: 40))
        XCTAssertEqual(cornered.frame, CGRect(x: 140, y: 50, width: 10, height: 10))
        XCTAssertEqual(still.frame, CGRect(x: 1, y: 2, width: 3, height: 4))
        XCTAssertEqual(SimpleLayer(layer: filling).autoresizingMask, filling.autoresizingMask)
    }

    func testLayersInTheLayerOfAViewFollowTheSizeOfTheView() throws {
        let view = LoomHostView(frame: CGRect(x: 5, y: 5, width: 100, height: 100)), own = try XCTUnwrap(view.layer)
        let filling = SimpleLayer(frame: view.bounds), cornered = SimpleLayer(frame: CGRect(x: 90, y: 90, width: 10, height: 10)), still = SimpleLayer(frame: CGRect(x: 1, y: 2, width: 3, height: 4))
        filling.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        cornered.autoresizingMask = [.layerMinXMargin, .layerMinYMargin]
        [filling, cornered, still].forEach(own.addSublayer)
        let changes: [(CGSize) -> Void] = [{ view.frame = CGRect(origin: .zero, size: $0) }, view.setFrameSize, { own.bounds.size = $0 }]
        for (change, size) in zip(changes, [CGSize(width: 150, height: 60), CGSize(width: 40, height: 30), CGSize(width: 200, height: 90)]) {
            change(size)
            XCTAssertEqual(filling.frame, view.bounds)
            XCTAssertEqual(cornered.frame, CGRect(x: size.width - 10, y: size.height - 10, width: 10, height: 10))
            XCTAssertEqual(still.frame, CGRect(x: 1, y: 2, width: 3, height: 4))
        }
    }

    func testASublayerGoesUnderOrOverItsSibling() {
        let layer = SimpleLayer(), first = SimpleLayer(), second = SimpleLayer(), third = SimpleLayer()
        layer.addSublayer(first)
        layer.insertSublayer(second, below: first)
        layer.insertSublayer(third, above: second)
        XCTAssertTrue(zip(layer.sublayers ?? [], [second, third, first]).allSatisfy { $0 === $1 })
        layer.insertSublayer(first, below: second)
        XCTAssertTrue(layer.sublayers?.first === first)
        XCTAssertEqual(layer.sublayers?.count, 3)
    }

    func testAHostLaysOutTheDocumentsInsideIt() throws {
        let view = LoomView(document: try LoomCompiler.compile("state side = 10\nHStack { Rect().frame(width: side, height: side).id(\"box\") }"), context: LoomUIContext(theme: .light, localize: { $0 }), frame: CGRect(x: 0, y: 0, width: 80, height: 80), trust: .app)
        let holder = LoomHostView(frame: CGRect(x: 0, y: 0, width: 80, height: 80))
        holder.addSubview(view)
        view.runtime.set("side", .double(40))
        holder.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.renderedFrame(try XCTUnwrap(view.element(id: "box"))).width, 40)
    }

    func testADataSetPackedWithTheProgramIsReadByItsName() throws {
        let catalog = FileManager.default.temporaryDirectory.appendingPathComponent("assets-\(UUID().uuidString)", isDirectory: true)
        let set = catalog.appendingPathComponent("Plane.dataset", isDirectory: true), bad = catalog.appendingPathComponent("Away.dataset", isDirectory: true)
        try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: bad, withIntermediateDirectories: true)
        let old = LoomAssets.catalog
        defer {
            LoomAssets.catalog = old
            try? FileManager.default.removeItem(at: catalog)
        }
        try Data("{\"data\":[{\"filename\":\"plane.tgs\",\"idiom\":\"universal\"}],\"info\":{\"version\":1}}".utf8).write(to: set.appendingPathComponent("Contents.json"))
        try Data("flight".utf8).write(to: set.appendingPathComponent("plane.tgs"))
        try Data("{\"data\":[{\"filename\":\"../Plane.dataset/plane.tgs\"}]}".utf8).write(to: bad.appendingPathComponent("Contents.json"))
        LoomAssets.catalog = catalog
        XCTAssertEqual(LoomAssets.data("Plane"), Data("flight".utf8))
        for name in ["Missing", "Away", "", ".", "..", "../\(catalog.lastPathComponent)/Plane", "Plane.dataset/plane", "a\\b", "C:Plane", "Plane\0"] {
            XCTAssertNil(LoomAssets.data(name), name)
        }
    }

    func testAnImageLoadFadesOverTheOldPictureInAFifthOfASecond() throws {
        let load = LoomImageLoad(), old = try solid([255, 0, 0, 255]), new = try solid([0, 0, 255, 255])
        load.layer.frame = CGRect(x: 0, y: 0, width: 20, height: 20)
        _ = try placed(load.layer)
        load.image = old
        var deliver: ((LoomPixelImage?, Bool) -> Void)?
        load.load { deliver = $0; return nil }
        deliver?(new, true)
        XCTAssertEqual(load.layer.animationKeys(), ["contents"])
        XCTAssertEqual(try pixel(load.layer, 10, 10), [255, 0, 0, 255])
        pass(0.1)
        let middle = try pixel(load.layer, 10, 10)
        XCTAssertEqual(Double(middle[0]), 128, accuracy: 2)
        XCTAssertEqual(Double(middle[2]), 128, accuracy: 2)
        XCTAssertEqual(middle[3], 255)
        pass(0.1)
        XCTAssertEqual(try pixel(load.layer, 10, 10), [0, 0, 255, 255])
    }

    func testAnImageLoadShowsItsFirstPictureWithoutAFade() throws {
        let load = LoomImageLoad(), picture = try solid([255, 0, 0, 255])
        load.layer.frame = CGRect(x: 0, y: 0, width: 20, height: 20)
        _ = try placed(load.layer)
        var deliver: ((LoomPixelImage?, Bool) -> Void)?
        load.load { deliver = $0; return nil }
        deliver?(picture, true)
        XCTAssertNil(load.layer.animationKeys())
        XCTAssertNil(load.layer.runs?.pose.transition)
        XCTAssertEqual(try pixel(load.layer, 10, 10), [255, 0, 0, 255])
    }

    func testAnImageLoadDoesNotFadeWhenTheArrivalIsNotAnimated() throws {
        let load = LoomImageLoad(), old = try solid([255, 0, 0, 255]), new = try solid([0, 0, 255, 255])
        load.layer.frame = CGRect(x: 0, y: 0, width: 20, height: 20)
        _ = try placed(load.layer)
        load.image = old
        var deliver: ((LoomPixelImage?, Bool) -> Void)?
        load.load { deliver = $0; return nil }
        deliver?(new, false)
        XCTAssertNil(load.layer.animationKeys())
        XCTAssertNil(load.layer.runs?.pose.transition)
        XCTAssertEqual(try pixel(load.layer, 10, 10), [0, 0, 255, 255])
    }

    func testSettingAnImageDirectlyEndsAFade() throws {
        let load = LoomImageLoad(), old = try solid([255, 0, 0, 255]), middle = try solid([0, 0, 255, 255]), last = try solid([0, 255, 0, 255])
        load.layer.frame = CGRect(x: 0, y: 0, width: 20, height: 20)
        _ = try placed(load.layer)
        load.image = old
        var deliver: ((LoomPixelImage?, Bool) -> Void)?
        load.load { deliver = $0; return nil }
        deliver?(middle, true)
        XCTAssertEqual(load.layer.animationKeys(), ["contents"])
        pass(0.1)
        load.image = last
        XCTAssertNil(load.layer.animationKeys())
        XCTAssertNil(load.layer.runs?.pose.transition)
        XCTAssertEqual(try pixel(load.layer, 10, 10), [0, 255, 0, 255])
    }

    func testClearingAnImageEndsAFade() throws {
        let load = LoomImageLoad(), old = try solid([255, 0, 0, 255]), new = try solid([0, 0, 255, 255])
        load.layer.frame = CGRect(x: 0, y: 0, width: 20, height: 20)
        _ = try placed(load.layer)
        load.image = old
        var deliver: ((LoomPixelImage?, Bool) -> Void)?
        load.load { deliver = $0; return nil }
        deliver?(new, true)
        XCTAssertEqual(load.layer.animationKeys(), ["contents"])
        load.clear()
        XCTAssertNil(load.image)
        XCTAssertNil(load.layer.contents)
        XCTAssertNil(load.layer.animationKeys())
        XCTAssertNil(load.layer.runs?.pose.transition)
    }

    func testAnImageLoadReportsEachDeliveryOnce() throws {
        let load = LoomImageLoad(), first = try solid([255, 0, 0, 255], side: 4), second = try solid([0, 0, 255, 255], side: 5)
        var shown: [Int] = []
        load.didDisplay = { shown.append($0.width) }
        var deliver: ((LoomPixelImage?, Bool) -> Void)?
        load.load { deliver = $0; return nil }
        deliver?(first, true)
        deliver?(second, false)
        deliver?(nil, true)
        XCTAssertEqual(shown, [4, 5])
    }

    func testAnImageLoadReportsItsShownPictureAndSpaceOnlyWhileStarting() throws {
        let load = LoomImageLoad(), old = try solid([255, 0, 0, 255], side: 4), new = try solid([0, 0, 255, 255], side: 5)
        load.layer.frame = CGRect(x: 0, y: 0, width: 20, height: 20)
        _ = try placed(load.layer)
        XCTAssertNil(LoomImageLoad.shownImage)
        XCTAssertNil(LoomImageLoad.rasterSpace)
        load.image = old
        var shown: [Int] = []
        load.didDisplay = { shown.append($0.width) }
        var deliver: ((LoomPixelImage?, Bool) -> Void)?
        var offered: LoomPixelImage?, space: LoomColorSpace?
        load.load { update in
            deliver = update
            space = LoomImageLoad.rasterSpace
            offered = LoomImageLoad.shownImage
            update(old, false)
            return LoomImageRequest {}
        }
        XCTAssertTrue(offered === old)
        XCTAssertEqual(space, LoomRasterSpace.sRGB)
        XCTAssertNil(LoomImageLoad.shownImage)
        XCTAssertNil(LoomImageLoad.rasterSpace)
        XCTAssertEqual(shown, [4])
        XCTAssertNil(load.layer.animationKeys())
        deliver?(new, true)
        XCTAssertTrue(load.image === new)
        XCTAssertEqual(shown, [4, 5])
        XCTAssertEqual(load.layer.animationKeys(), ["contents"])
    }

    func testReentrantImageLoadCancelsObsoleteRequestAndPreventsCaptureClears() throws {
        let load = LoomImageLoad(), picture = try solid([255, 0, 0, 255], side: 3)
        var cancellations = 0
        load.load { old in
            load.load { current in
                current(picture, false)
                return LoomImageRequest { cancellations += 1 }
            }
            old(nil, false)
            return LoomImageRequest { cancellations += 1 }
        }
        XCTAssertTrue(load.image === picture)
        XCTAssertEqual(cancellations, 1)
        load.preventsCapture = true
        XCTAssertTrue(load.layer.isHeldFromCapture)
        XCTAssertNil(load.image)
        XCTAssertEqual(cancellations, 2)
        load.preventsCapture = false
        XCTAssertFalse(load.layer.isHeldFromCapture)
    }
}
#endif
