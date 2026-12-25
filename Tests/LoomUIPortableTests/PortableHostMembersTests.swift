#if LOOM_PORTABLE
import Foundation
import LoomCompiler
import LoomCore
import LoomGeometry
@testable import LoomNavigation
@testable import LoomUI
import XCTest

final class PortableHostMembersTests: XCTestCase {
    private final class Artwork: LoomHostedArtwork {
        var played: [Bool] = []
        override func playbackChanged() { played.append(isPlayable) }
    }

    private let window = LoomViewWindow(size: CGSize(width: 200, height: 200))

    private func view(_ source: String, layers: LoomHostedLayerFactory? = nil) throws -> LoomView {
        let view = LoomView(document: try LoomCompiler.compile(source), context: LoomUIContext(theme: .light, localize: { $0 }), frame: CGRect(x: 0, y: 0, width: 100, height: 100), layers: layers, trust: .app)
        window.root.addSubview(view)
        return view
    }

    func testAReplacedViewGivesItsPlaceToTheNewOne() {
        final class Moved: LoomHostView {
            var windows: [Bool] = []
            override func viewDidMoveToWindow() { windows.append(window != nil) }
        }
        let below = LoomHostView(), old = Moved(), above = LoomHostView(), new = Moved(frame: CGRect(x: 1, y: 2, width: 3, height: 4)), stranger = LoomHostView()
        [below, old, above].forEach(window.root.addSubview)
        window.root.replaceSubview(old, with: new)
        XCTAssertTrue(window.root.subviews.elementsEqual([below, new, above], by: ===))
        XCTAssertNil(old.superview)
        XCTAssertEqual([old.windows, new.windows], [[true, false], [true]])
        XCTAssertEqual(new.frame, CGRect(x: 1, y: 2, width: 3, height: 4))
        window.root.replaceSubview(stranger, with: LoomHostView())
        window.root.replaceSubview(new, with: new)
        new.replaceSubview(above, with: LoomHostView())
        XCTAssertTrue(window.root.subviews.elementsEqual([below, new, above], by: ===))
        window.root.replaceSubview(below, with: above)
        XCTAssertTrue(window.root.subviews.elementsEqual([above, new], by: ===))
    }

    func testAViewKeepsItsLabelAndADocumentSpeaksIt() throws {
        let host = LoomHostView(), document = try view("Rect()")
        for view in [host, document] {
            XCTAssertNil(view.accessibilityLabel())
            view.setAccessibilityLabel("Photo")
            XCTAssertEqual(view.accessibilityLabel(), "Photo")
        }
        XCTAssertEqual(document.accessibility.label, "Photo")
        document.setAccessibilityLabel(nil)
        XCTAssertNil(document.accessibility.label)
    }

    func testAViewSaysWhetherItCoversWhatLiesBelow() {
        final class Solid: LoomHostView {
            override var isOpaque: Bool { true }
        }
        XCTAssertEqual([LoomHostView(), Solid()].map(\.isOpaque), [false, true])
    }

    func testTheIdentifierOfAViewIsItsHostIdentifier() {
        let view = LoomHostView()
        XCTAssertNil(view.identifier)
        view.identifier = .init("morph")
        XCTAssertEqual(view.hostIdentifier, "morph")
        view.hostIdentifier = "slot"
        XCTAssertEqual(view.identifier?.rawValue, "slot")
        view.identifier = nil
        XCTAssertNil(view.hostIdentifier)
    }

    func testAWindowMovesWithoutChangingItsSize() {
        window.setFrameOrigin(CGPoint(x: 30, y: 40))
        XCTAssertEqual(window.frame, CGRect(x: 30, y: 40, width: 200, height: 200))
        XCTAssertEqual(window.convertPoint(toScreen: CGPoint(x: 1, y: 1)), CGPoint(x: 31, y: 41))
    }

    func testAWindowKnowsWhetherATextHasTheFocus() throws {
        func answers() -> [Bool] { [window.hasTextResponder, window.hasEditableTextResponder] }
        let view = try view("state text = \"\"\nstate time = 0\nVStack { TextField(text: $text).id(\"field\") SearchField(text: $text).id(\"search\") TextField(text: $text).disabled(true).id(\"still\") TimePicker(value: $time).id(\"time\") }")
        view.updateNow()
        XCTAssertEqual(answers(), [false, false])
        window.makeFirstResponder(view)
        XCTAssertEqual(answers(), [false, false])
        for (id, expected) in [("field", [true, true]), ("search", [true, true]), ("still", [true, false]), ("time", [false, false])] {
            window.makeFirstResponder(view.focusTarget(of: try XCTUnwrap(view.element(id: id))))
            XCTAssertEqual(answers(), expected, id)
        }
        let editor = LoomTypesetEditor()
        editor.attach(to: view)
        window.makeFirstResponder(view)
        XCTAssertEqual(answers(), [true, true])
        editor.isEditable = false
        XCTAssertEqual(answers(), [false, false])
    }

    func testAViewHearsWhenItsWindowIsBeingResized() throws {
        let view = try view("Rect()")
        var heard: [LoomLiveResizeEvent] = []
        view.onLiveResize = { heard.append($0) }
        window.inLiveResize = true
        window.inLiveResize = true
        window.inLiveResize = false
        XCTAssertEqual(heard, [.began, .ended])
    }

    func testScrollersKeepTheInsetsOfTheHostUnlessTheDocumentHasItsOwn() throws {
        let view = try view("VStack { ScrollView { Rect().frame(width: 10, height: 500) }.frame(height: 40).id(\"plain\") ScrollView { Rect().frame(width: 10, height: 500) }.scrollerInsets(top: 3, bottom: 4).frame(height: 40).id(\"own\") }")
        view.scrollerInsets = NSEdgeInsets(top: 7, left: 0, bottom: 9, right: 0)
        view.updateNow()
        let plain = try XCTUnwrap(view.element(id: "plain")), own = try XCTUnwrap(view.element(id: "own"))
        XCTAssertEqual([plain.shownScrollerInsets.top, plain.shownScrollerInsets.bottom], [7, 9])
        XCTAssertEqual([own.shownScrollerInsets.top, own.shownScrollerInsets.bottom], [3, 4])
        view.scrollerInsets = NSEdgeInsets()
        XCTAssertEqual([plain.shownScrollerInsets.top, plain.shownScrollerInsets.bottom], [0, 0])
    }

    func testHostedMediaRestsInAWindowThatIsNotKey() throws {
        let inside = Artwork(), outside = Artwork()
        let view = try view("VStack { VStack { Media(\"inside\").frame(width: 10, height: 10) }.id(\"calm\") Media(\"outside\").frame(width: 10, height: 10) }") { $0.style.image == "inside" ? inside : outside }
        view.updateNow()
        XCTAssertEqual([inside.isPlayable, outside.isPlayable], [true, true])
        view.pausesWhenInactive = true
        view.inactivePauseRootId = "calm"
        window.isKeyWindow = false
        XCTAssertEqual([inside.isPlayable, outside.isPlayable], [false, true])
        view.inactivePauseRootId = nil
        XCTAssertEqual([inside.isPlayable, outside.isPlayable], [false, false])
        window.isKeyWindow = true
        XCTAssertEqual([inside.isPlayable, outside.isPlayable], [true, true])
    }

    func testShownOpacityWithoutADesktopSurfaceUsesTheElementsOwnStyle() throws {
        let view = try view(#"ZStack { Rect().opacity(0.75).id("item") }.opacity(0.5)"#)
        let item = try XCTUnwrap(view.element(id: "item"))
        XCTAssertEqual(view.shownOpacity(of: item), 0.75)
    }

    func testATransformedLayerIsShownMovedAndScaled() {
        let layer = SimpleLayer(frame: CGRect(x: 10, y: 20, width: 40, height: 60))
        layer.setAffineTransform(LoomTransform(a: 0.5, b: 0, c: 0, d: 0.5, tx: 4, ty: 6))
        XCTAssertEqual(layer.shownFrame, CGRect(x: 24, y: 41, width: 20, height: 30))
        XCTAssertEqual(layer.shownScale, CGSize(width: 0.5, height: 0.5))
        XCTAssertEqual(layer.presentation()?.frame, layer.shownFrame)
        layer.setAffineTransform(.identity)
        XCTAssertEqual(layer.shownFrame, layer.frame)
    }

    func testAMovedViewFollowsTheMiddleOfItsTransform() throws {
        let host = LoomHostView(frame: CGRect(x: 10, y: 10, width: 100, height: 40))
        let shrunk = LoomTransform(a: 0.5, b: 0, c: 0, d: 0.5, tx: 25, ty: 10 + 8)
        host.layer?.setAffineTransform(shrunk)
        XCTAssertEqual(host.shownFrame, CGRect(x: 10, y: 18, width: 100, height: 40))
        XCTAssertEqual(host.shownOpacity, 1)
        host.layer?.setAffineTransform(.identity)
        XCTAssertEqual(host.shownFrame, host.frame)
    }

    func testARaisedLayerOrViewIsPaintedLast() {
        let root = SimpleLayer(), layers = (0 ..< 3).map { _ in SimpleLayer() }
        layers.forEach(root.addSublayer)
        layers[0].zPosition = 2
        XCTAssertEqual(root.paintedSublayers.map(ObjectIdentifier.init), [layers[1], layers[2], layers[0]].map(ObjectIdentifier.init))
        let host = LoomHostView(frame: .zero), views = (0 ..< 3).map { _ in LoomHostView(frame: .zero) }
        views.forEach(host.addSubview)
        views[1].layer?.zPosition = 1
        XCTAssertEqual(host.paintedSubviews.map(ObjectIdentifier.init), [views[0], views[2], views[1]].map(ObjectIdentifier.init))
    }

    func testAnImageLoadShowsTheLastRequestOnly() throws {
        let load = LoomImageLoad(), pictures = try (1 ... 2).map { try XCTUnwrap(LoomBitmap.image([UInt8](repeating: 255, count: $0 * 4), width: $0, height: 1, bytesPerRow: $0 * 4, space: LoomRasterSpace.sRGB)) }
        var updates: [(LoomPixelImage?, Bool) -> Void] = [], shown: [Int] = []
        load.didDisplay = { shown.append($0.width) }
        load.load { updates.append($0); return nil }
        load.load { updates.append($0); return nil }
        updates[0](pictures[0], false)
        updates[1](pictures[1], true)
        XCTAssertEqual(shown, [2])
        XCTAssertTrue(load.layer.picture === pictures[1])
        load.clear()
        XCTAssertNil(load.image)
    }

    func testAnEventGoesOnToTheResponderTheHostChose() throws {
        let lower = try view("Rect()"), upper = try view("Rect()")
        var heard: [String] = []
        lower.onHostScrollWheel = { _ in heard.append("lower"); return true }
        upper.onHostScrollWheel = { _ in heard.append("upper"); return false }
        let wheel = HostEvent(.scroll, in: window, at: CGPoint(x: 5, y: 5))
        XCTAssertFalse(window.send(wheel))
        XCTAssertTrue(upper.nextResponder === window.root)
        upper.nextResponder = lower
        XCTAssertTrue(window.send(wheel))
        XCTAssertEqual(heard, ["upper", "upper", "lower"])
        upper.nextResponder = upper.superview
        XCTAssertNil(upper.chosenResponder)
    }

    func testAPinchGoesOnToTheViewsAroundUntilAHostTakesIt() throws {
        let outer = try view("Rect()"), beside = try view("Rect()"), between = LoomHostView(frame: outer.bounds), inner = try view("Rect()")
        outer.addSubview(between)
        between.addSubview(inner)
        var heard: [String] = [], takes = false
        func hear(_ name: String, _ event: LoomInputEvent) { heard.append("\(name) \(event.eventPhase.rawValue) \(event.magnification)") }
        inner.onHostMagnify = { hear("inner", $0); return takes }
        outer.onHostMagnify = { hear("outer", $0); return true }
        beside.onHostMagnify = { hear("beside", $0); return true }
        func pinch() {
            for (phase, magnification) in [(.began, 0), (.changed, 0.5), (.ended, 0), (.cancelled, 0)] as [(LoomEventPhase, CGFloat)] {
                inner.magnify(with: HostEvent(.magnify, in: window, at: CGPoint(x: 5, y: 5), phase: phase, magnification: magnification))
            }
        }
        let phases = ["1 0.0", "4 0.5", "8 0.0", "16 0.0"]
        pinch()
        XCTAssertEqual(heard, phases.flatMap { ["inner \($0)", "outer \($0)"] })
        (heard, takes) = ([], true)
        pinch()
        XCTAssertEqual(heard, phases.map { "inner \($0)" })
        (heard, takes) = ([], false)
        inner.nextResponder = beside
        pinch()
        XCTAssertEqual(heard, phases.flatMap { ["inner \($0)", "beside \($0)"] })
    }

    func testAnAnimatedRemovalFadesFirst() {
        let root = SimpleLayer(), layer = SimpleLayer()
        root.addSublayer(layer)
        performSublayerRemoval(layer, animated: true, duration: 0.2)
        XCTAssertTrue(layer.superlayer === root)
        performSublayerRemoval(layer, animated: false)
        XCTAssertNil(layer.superlayer)
    }

    func testAPictureMaskColoursTheFillOfItsLayer() throws {
        let picture = try XCTUnwrap(LoomBitmap.image([UInt8](repeating: 255, count: 16), width: 2, height: 2, bytesPerRow: 8, space: LoomRasterSpace.sRGB))
        let layer = SimpleLayer(frame: CGRect(x: 0, y: 0, width: 20, height: 10)), mask = SimpleLayer(frame: CGRect(x: 5, y: 1, width: 8, height: 8)), red = LoomColor(red: 1, green: 0, blue: 0, alpha: 1)
        layer.backgroundColor = red
        layer.mask = mask
        XCTAssertNil(layer.paintedPicture)
        XCTAssertEqual(layer.paintedFill, red)
        mask.contents = picture
        let painted = try XCTUnwrap(layer.paintedPicture)
        XCTAssertTrue(painted.image === picture)
        XCTAssertEqual(painted.frame, CGRect(x: 5, y: 1, width: 8, height: 8))
        XCTAssertEqual(painted.tint, red)
        XCTAssertNil(layer.paintedFill)
        layer.mask = nil
        XCTAssertNil(layer.paintedPicture)
        XCTAssertEqual(layer.paintedFill, red)
    }

    func testAReleasedSlotStaysWithItsNewOwner() throws {
        let slot = LoomHostView(frame: .zero), view = try view("Media(\"slot\").id(\"slot\").frame(width: 10, height: 10)")
        view.media = { _, _ in LoomViewSlot(slot) }
        view.updateNow()
        let element = try XCTUnwrap(view.element(id: "slot"))
        XCTAssertTrue(slot.superview === view)
        XCTAssertTrue(view.releaseNative(for: element) === slot)
        XCTAssertTrue(slot.superview === view)
        slot.removeFromSuperview()
        view.updateNow()
        XCTAssertNil(slot.superview)
        XCTAssertNil(view.nativeView(for: element))
        XCTAssertNil(view.releaseNative(for: element))
    }

    func testAttributedTextTellsWhichLinkWasClicked() throws {
        typealias Label = LoomCoreTextBackend.Label
        let font = LoomFont.systemFont(ofSize: 13), black = LoomColor(red: 0, green: 0, blue: 0, alpha: 1)
        let text = LoomAttributedText(frame: .zero, alignment: .center, usesNativeFontSmoothing: true), label = Label.markdown("Get [Premium](premium) now", font: font, boldFont: font, color: black, linkColor: black)
        var clicked: [String] = []
        text.onLink = { clicked.append("\($0)") }
        window.root.addSubview(text)
        text.update(label, width: 180, lineLimit: 2)
        XCTAssertEqual(text.displayedText, "Get Premium now")
        XCTAssertGreaterThan(text.frame.width, 20)
        XCTAssertGreaterThan(text.frame.height, 5)
        let loom = try XCTUnwrap(text.subviews.first as? LoomView)
        loom.onEmit?(LoomAttributedTextDocument.linkEvent, [.string("0")])
        loom.onEmit?(LoomAttributedTextDocument.linkEvent, [.string("7")])
        XCTAssertEqual(clicked.count, 1)
        let wide = text.frame.height
        text.resize(40)
        XCTAssertGreaterThan(text.frame.height, wide)
    }

    func testAttributedTextSyncsSmoothingFilterRoleAndBounds() throws {
        typealias Label = LoomCoreTextBackend.Label
        let font = LoomFont.systemFont(ofSize: 13), black = LoomColor(red: 0, green: 0, blue: 0, alpha: 1)
        let linked = Label.markdown("Get [Premium](premium) now", font: font, boldFont: font, color: black, linkColor: black)
        let plain = Label.markdown("Plain text only", font: font, boldFont: font, color: black, linkColor: black)
        let text = LoomAttributedText(frame: .zero, alignment: .natural, usesNativeFontSmoothing: true)
        let flat = LoomAttributedText(frame: .zero, alignment: .natural, usesNativeFontSmoothing: false)
        let loom = try XCTUnwrap(text.subviews.first as? LoomView)
        let flatLoom = try XCTUnwrap(flat.subviews.first as? LoomView)
        XCTAssertFalse(text.masksToBounds)

        window.backingScaleFactor = 1
        window.root.addSubview(text)
        window.root.addSubview(flat)
        XCTAssertEqual(loom.runtime.value(of: LoomAttributedTextDocument.Slot.smooth), .bool(true))
        XCTAssertEqual(flatLoom.runtime.value(of: LoomAttributedTextDocument.Slot.smooth), .bool(false))

        text.update(linked, width: 180, lineLimit: 2, alignment: .trailing)
        XCTAssertEqual(loom.runtime.value(of: LoomAttributedTextDocument.Slot.role), .string("none"))
        XCTAssertEqual(loom.runtime.root.style.accessibilityRole, "none")
        XCTAssertNil(text.hitTest(CGPoint(x: 10, y: 10)))

        text.onLink = { _ in }
        XCTAssertEqual(loom.runtime.value(of: LoomAttributedTextDocument.Slot.role), .string(""))
        XCTAssertEqual(loom.runtime.root.style.accessibilityRole, "")
        text.isHidden = true
        XCTAssertNil(text.hitTest(CGPoint(x: 10, y: 10)))
        text.isHidden = false

        window.backingScaleFactor = 2
        XCTAssertEqual(loom.runtime.value(of: LoomAttributedTextDocument.Slot.smooth), .bool(false))
        XCTAssertFalse(loom.runtime.root.style.smoothFonts)
        window.backingScaleFactor = 1
        XCTAssertEqual(loom.runtime.value(of: LoomAttributedTextDocument.Slot.smooth), .bool(true))
        XCTAssertTrue(loom.runtime.root.style.smoothFonts)

        var filterCalls = 0
        let first = LoomHostTextContentFilter(id: "tint") { _, _, _, _ in filterCalls += 1 }
        let duplicate = LoomHostTextContentFilter(id: "tint") { _, _, _, _ in filterCalls += 10 }
        let second = LoomHostTextContentFilter(id: "other") { _, _, _, _ in filterCalls += 100 }
        text.setContentFilter(first)
        XCTAssertEqual(loom.theme.hostTextContentFilter?.id, AnyHashable("tint"))
        text.setContentFilter(duplicate)
        var bytes: [UInt8] = [0, 0, 0, 0]
        loom.theme.hostTextContentFilter?.applyBGRA(&bytes, 1, 1, 4)
        XCTAssertEqual(filterCalls, 1)
        text.setContentFilter(second)
        XCTAssertEqual(loom.theme.hostTextContentFilter?.id, AnyHashable("other"))
        text.setContentFilter(nil)
        XCTAssertNil(loom.theme.hostTextContentFilter)

        text.update(plain, width: 180, lineLimit: 1)
        XCTAssertEqual(loom.runtime.value(of: LoomAttributedTextDocument.Slot.role), .string("none"))
        XCTAssertNil(text.hitTest(CGPoint(x: 10, y: 10)))

        text.update(Label.markdown("", font: font, boldFont: font, color: black, linkColor: black), width: 180, lineLimit: 1)
        XCTAssertEqual(loom.runtime.value(of: LoomAttributedTextDocument.Slot.content), .list([]))
        XCTAssertEqual(text.frame.size, .zero)
        XCTAssertEqual(loom.frame, .zero)
    }

    func testAnArtworkKnowsWhetherThePointerIsOverIt() throws {
        let artwork = Artwork(), view = try view("Media(\"art\").frame(width: 30, height: 30)", layers: { _ in nil })
        view.hostedLayers = { _ in artwork }
        view.updateNow()
        artwork.layer.frame = CGRect(x: 0, y: 0, width: 30, height: 30)
        let holder = try XCTUnwrap(sequence(first: artwork.layer, next: \.superlayer).compactMap(\.hostView).first), corner = holder.convert(CGPoint(x: 5, y: 5), to: nil)
        window.mouseLocationOutsideOfEventStream = corner
        XCTAssertTrue(artwork.containsPointer(exposed: false))
        window.mouseLocationOutsideOfEventStream = CGPoint(x: corner.x + 40, y: corner.y)
        XCTAssertFalse(artwork.containsPointer(exposed: false))
        window.mouseLocationOutsideOfEventStream = corner
        let cover = LoomHostView(frame: CGRect(x: 0, y: 0, width: 200, height: 200))
        window.root.addSubview(cover)
        XCTAssertTrue(artwork.containsPointer(exposed: false))
        XCTAssertFalse(artwork.containsPointer())
    }

    func testAPressFromOutsideReachesTheSurfaceOnlyForViewsThatScale() throws {
        let view = try view("VStack { Rect().frame(width: 10, height: 10).pressScale(0.9).id(\"scales\") Rect().frame(width: 10, height: 10).id(\"plain\") }")
        view.updateNow()
        XCTAssertTrue(view.pressScale(try XCTUnwrap(view.element(id: "scales")), on: true))
        XCTAssertFalse(view.pressScale(try XCTUnwrap(view.element(id: "plain")), on: true))
    }
}
#endif
