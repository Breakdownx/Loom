#if LOOM_PORTABLE
import Foundation
import LoomCompiler
import LoomCore
@testable import LoomNavigation
@testable import LoomUI
import XCTest

final class PortableDrawerTests: XCTestCase {
    private let window = LoomViewWindow(size: CGSize(width: 800, height: 500))
    private var root: LoomHostView { window.root }
    private var time = 0.0
    private var savedReduce = LoomDrawer.reducesMotion

    override func setUp() {
        savedReduce = LoomDrawer.reducesMotion
        LoomDrawer.reducesMotion = { false }
        time = max(LoomHostClock.now, LoomHostMotion.latest)
        LoomHostMotion.now = { [unowned self] in time }
    }

    override func tearDown() {
        for view in root.subviews { view.removeFromSuperview() }
        LoomDrawer.reducesMotion = savedReduce
        LoomHostMotion.now = { LoomHostClock.now }
    }

    private func pass(_ seconds: Double) {
        time += seconds
        LoomHostMotion.advance(to: time)
    }

    private func page(_ text: String = "Menu") throws -> LoomView {
        let document = try LoomCompiler.compile("state count = 0\nVStack { Text(\"\(text)\") }.fillWidth().fillHeight().background(.card)")
        return LoomView(document: document, frame: .zero, trust: .user, rendersInitially: false)
    }

    private func drawer(_ content: LoomView, _ curve: String? = "desktop", _ milliseconds: Double? = 200, rightToLeft: Bool = false) -> LoomDrawer {
        let drawer = LoomDrawer(content: content, motion: .named(curve, milliseconds: milliseconds))
        drawer.rightToLeft = rightToLeft
        return drawer
    }

    private func press(_ x: CGFloat, on drawer: LoomDrawer) {
        let event = HostEvent(.primaryDown, in: window, at: CGPoint(x: x, y: 100))
        drawer.view.hitTest(event.locationInWindow)?.deliver(event)
    }

    private func key(_ code: UInt16, _ modifiers: LoomModifierFlags = [], in other: LoomViewWindow? = nil) -> Bool {
        LoomView.input.deliver(HostEvent(.keyDown, in: other ?? window, key: code, modifiers: modifiers)) { _ in false }
    }

    private func shade(_ drawer: LoomDrawer) -> CGFloat { drawer.view.shownColor.alpha }

    func testThePanelSlidesInOverADarkLayer() throws {
        let content = try page(), drawer = drawer(content)
        drawer.present(in: root)
        XCTAssertEqual(content.frame, CGRect(x: 0, y: 0, width: 304, height: 500))
        XCTAssertEqual(content.shownFrame.minX, -304)
        XCTAssertEqual(shade(drawer), 0)
        var places: [CGFloat] = [], shades: [CGFloat] = []
        for _ in 0 ..< 10 {
            pass(0.02)
            places.append(content.shownFrame.minX)
            shades.append(shade(drawer))
        }
        XCTAssertEqual(places, places.sorted())
        XCTAssertEqual(shades, shades.sorted())
        XCTAssertGreaterThan(places[4], -152)
        XCTAssertLessThan(places[4], 0)
        XCTAssertEqual(shades[4] / 0.32, (places[4] + 304) / 304, accuracy: 0.01)
        pass(0.01)
        XCTAssertEqual(content.shownFrame, content.frame)
        XCTAssertEqual(shade(drawer), 0.32, accuracy: 0.001)
        XCTAssertNil(content.layer?.animationKeys())
        XCTAssertNil(drawer.view.layer?.animationKeys())
    }

    func testDismissingTurnsBackFromWhereThePanelIs() throws {
        let content = try page(), drawer = drawer(content)
        var dismissed = 0
        drawer.onDismiss = { dismissed += 1 }
        drawer.present(in: root)
        pass(0.04)
        let midway = content.shownFrame.minX, dim = shade(drawer)
        XCTAssertTrue(midway > -304 && midway < 0)
        drawer.dismiss()
        XCTAssertTrue(drawer.isClosing)
        XCTAssertEqual(content.shownFrame.minX, midway, accuracy: 0.01)
        XCTAssertEqual(shade(drawer), dim, accuracy: 0.001)
        pass(0.1)
        XCTAssertLessThan(content.shownFrame.minX, midway)
        XCTAssertLessThan(shade(drawer), dim)
        XCTAssertNotNil(drawer.view.superview)
        XCTAssertEqual(dismissed, 0)
        pass(0.11)
        XCTAssertNil(drawer.view.superview)
        XCTAssertEqual(dismissed, 1)
    }

    func testADrawerOpenedAgainWhileItClosesStays() throws {
        let content = try page(), drawer = drawer(content)
        drawer.present(in: root)
        pass(0.21)
        drawer.dismiss()
        pass(0.05)
        drawer.present(in: root)
        XCTAssertFalse(drawer.isClosing)
        pass(0.21)
        XCTAssertTrue(drawer.view.superview === root)
        XCTAssertEqual(content.shownFrame.minX, 0)
        drawer.dismiss()
        pass(0.21)
        XCTAssertNil(drawer.view.superview)
    }

    func testRightToLeftComesFromTheOtherEdge() throws {
        let content = try page(), drawer = drawer(content, rightToLeft: true)
        drawer.present(in: root)
        XCTAssertEqual(content.frame.minX, 496)
        XCTAssertEqual(content.shownFrame.minX, 800)
        pass(0.21)
        XCTAssertEqual(content.shownFrame.minX, 496)
    }

    func testWithoutMotionItOpensAndClosesAtOnce() throws {
        LoomDrawer.reducesMotion = { true }
        let content = try page(), drawer = drawer(content)
        drawer.scrimOpacity = 0.4
        drawer.present(in: root)
        XCTAssertEqual(content.shownFrame, CGRect(x: 0, y: 0, width: 304, height: 500))
        XCTAssertEqual(shade(drawer), 0.4, accuracy: 0.001)
        XCTAssertNil(content.layer?.animationKeys())
        drawer.dismiss()
        XCTAssertNil(drawer.view.superview)
    }

    func testReducedMotionOfTheSystemIsFollowed() throws {
        LoomDrawer.reducesMotion = savedReduce
        LoomView.input.reducesMotion = true
        defer { LoomView.input.reducesMotion = false }
        let drawer = drawer(try page())
        drawer.present(in: root)
        XCTAssertNil(drawer.content.layer?.animationKeys())
        drawer.removeImmediately()
    }

    func testEscapeClosesOtherKeysStayAndCommandsPass() throws {
        let drawer = drawer(try page())
        drawer.present(in: root)
        XCTAssertTrue(key(0))
        XCTAssertFalse(key(12, .command))
        XCTAssertFalse(key(0, in: LoomViewWindow(size: CGSize(width: 10, height: 10))))
        XCTAssertFalse(drawer.isClosing)
        XCTAssertTrue(key(53))
        XCTAssertTrue(drawer.isClosing)
        XCTAssertFalse(key(0))
    }

    func testAPressOutsideThePanelClosesAndOneInsideDoesNot() throws {
        let content = try page(), drawer = drawer(content)
        drawer.present(in: root)
        pass(0.21)
        press(100, on: drawer)
        XCTAssertFalse(drawer.isClosing)
        XCTAssertTrue(drawer.view.hitTest(CGPoint(x: 100, y: 100))?.isDescendant(of: content) == true)
        XCTAssertTrue(drawer.view.hitTest(CGPoint(x: 600, y: 100)) === drawer.view)
        press(600, on: drawer)
        XCTAssertTrue(drawer.isClosing)
        XCTAssertNil(drawer.view.hitTest(CGPoint(x: 600, y: 100)))
        XCTAssertNil(drawer.view.hitTest(CGPoint(x: 100, y: 100)))
    }

    func testTheWindowsNewSizeAndAnotherPageKeepTheDrawer() throws {
        LoomDrawer.reducesMotion = { true }
        let content = try page(), drawer = drawer(content, rightToLeft: true)
        drawer.present(in: root)
        content.runtime.set("count", .int(3))
        window.frame.size = CGSize(width: 300, height: 400)
        drawer.view.layoutSubtreeIfNeeded()
        XCTAssertEqual(content.frame, CGRect(x: 36, y: 0, width: 264, height: 400))
        XCTAssertEqual(content.runtime.value(of: "count"), .int(3))
        let next = try page("Other")
        drawer.replaceContent(next)
        XCTAssertNil(content.superview)
        XCTAssertTrue(next.isDescendant(of: drawer.view))
        XCTAssertEqual(next.frame, CGRect(x: 36, y: 0, width: 264, height: 400))
    }

    func testAnotherPageInAClosedPanelStaysOutside() throws {
        let drawer = drawer(try page()), next = try page("Other")
        drawer.present(in: root)
        pass(0.21)
        drawer.dismiss()
        drawer.replaceContent(next)
        XCTAssertEqual(next.shownFrame.minX, -304)
    }

    func testAnOpenDrawerLivesUntilAnotherOneTakesItsPlace() throws {
        LoomDrawer.reducesMotion = { true }
        weak var first: LoomDrawer?
        var dismissed = 0
        try { () throws -> Void in
            let drawer = drawer(try page())
            drawer.onDismiss = { dismissed += 1 }
            drawer.present(in: root)
            first = drawer
        }()
        let shown = try XCTUnwrap(first?.view)
        XCTAssertTrue(LoomDrawer.hosting(shown) === first)
        XCTAssertEqual(shown.frame, root.bounds)
        let second = drawer(try page("Second"))
        second.present(in: root)
        XCTAssertNil(shown.superview)
        XCTAssertEqual(dismissed, 1)
        XCTAssertNil(first)
        XCTAssertTrue(second.view.superview === root)
        second.removeImmediately()
    }

    func testAClosingWindowStopsWatchingKeys() throws {
        let drawer = drawer(try page())
        drawer.present(in: root)
        XCTAssertTrue(key(0))
        drawer.view.removeFromSuperview()
        XCTAssertFalse(key(0))
    }

    func testDrawerMotionMoveUsesTheEnterCurveInsteadOfEaseOut() {
        let desktop = LoomHostView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        let easeOut = LoomHostView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        root.addSubview(desktop)
        root.addSubview(easeOut)
        let target = CGRect(x: 200, y: 0, width: 100, height: 100)
        LoomDrawerMotion.named("desktop", milliseconds: 200).move(desktop, to: target)
        LoomDrawerMotion.named("easeOut", milliseconds: 200).move(easeOut, to: target)
        pass(0.04)
        XCTAssertGreaterThan(desktop.shownFrame.minX, easeOut.shownFrame.minX + 20)
        pass(0.17)
        XCTAssertEqual(desktop.shownFrame, target)
        XCTAssertEqual(easeOut.shownFrame, target)
    }

    func testDrawerMotionMoveWithZeroDurationPlacesImmediately() {
        let host = LoomHostView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        root.addSubview(host)
        let target = CGRect(x: 180, y: 20, width: 100, height: 100)
        LoomDrawerMotion.named("desktop", milliseconds: 0).move(host, to: target)
        XCTAssertEqual(host.frame, target)
        XCTAssertEqual(host.shownFrame, target)
        XCTAssertNil(host.layer?.animationKeys())
    }
}
#endif
