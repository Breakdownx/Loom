#if LOOM_PORTABLE
import Foundation
import LoomCore
import LoomGeometry
@testable import LoomNavigation
import XCTest

final class PortableStageTests: XCTestCase {
    private final class Screen {
        let page: LoomPage<LoomHostView>

        init(size: CGSize) {
            let view = LoomHostView(frame: CGRect(origin: .zero, size: size)), backdrop = LoomHostView(frame: view.frame)
            view.addSubview(backdrop)
            page = LoomPage(view: view, backdrop: backdrop, opaque: true)
        }
    }

    private static var clock = max(LoomHostClock.now, LoomHostMotion.latest)
    private var time: Double {
        get { Self.clock }
        set { Self.clock = newValue }
    }
    private let size = CGSize(width: 800, height: 600)
    private lazy var geometry = LoomStageGeometry(width: size.width)
    private lazy var root = Screen(size: size)
    private lazy var navigation = LoomNavigationController(root: root)
    private var events: [String] = []

    override func setUp() {
        super.setUp()
        Self.clock = max(Self.clock, LoomHostMotion.latest)
        LoomHostMotion.now = { Self.clock }
        navigation.stage.frame = CGRect(origin: .zero, size: size)
        navigation.stage.attach(root.page.view)
    }

    override func tearDown() {
        wait(60)
        LoomHostMotion.now = { LoomHostClock.now }
        LoomInterfaceDirection.isRightToLeft = false
        super.tearDown()
    }

    private func wait(_ seconds: Double) {
        time += seconds
        LoomHostMotion.advance(to: time)
    }

    private func show(_ screen: Screen, over outgoing: Screen, push: Bool, name: String) {
        navigation.display(screen, page: screen.page, replacing: outgoing.page, push: push, geometry: geometry, duration: 0.5, interactiveX: navigation.interactiveX,
                           updateHeaders: {}, departed: { [unowned self] in events.append("departed \(name)"); outgoing.page.view.removeFromSuperview() },
                           arrived: { [unowned self] in events.append("arrived \(name)") }, cleanup: {})
    }

    func testAnImmediateFadeStopsAtTheTargetEvenIfItWasAlreadyHeadingThere() {
        let requests: [(TimeInterval, Bool)] = [(0, true), (-1, true), (.nan, true), (.infinity, true), (1, false)]
        for (duration, animated) in requests {
            let view = LoomHostView()
            LoomNavigationStage.fade(view, to: 0, duration: 1, curve: .linear)
            XCTAssertTrue(view.isFading)
            XCTAssertEqual(view.alphaValue, 0)
            XCTAssertEqual(view.shownOpacity, 1)

            LoomNavigationStage.fade(view, to: 0, duration: duration, animated: animated)
            XCTAssertFalse(view.isFading, "duration \(duration), animated \(animated)")
            XCTAssertEqual(view.shownOpacity, 0)
            wait(0.25)
            XCTAssertEqual(view.shownOpacity, 0)
        }
    }

    func testAnImmediateFadeChangesTheOpacityAtRest() {
        let view = LoomHostView()
        LoomNavigationStage.fade(view, to: 0.5, duration: 0)
        XCTAssertFalse(view.isFading)
        XCTAssertEqual(view.shownOpacity, 0.5)
    }

    func testAnAnimatedRequestKeepsAFadeAlreadyShowingItsTarget() {
        let view = LoomHostView()
        let timing = LoomStageTiming(controlPoints: 0.25, 2, 0.75, 2)
        LoomNavigationStage.fade(view, to: 0, duration: 1, timing: timing)
        wait(0.5)
        XCTAssertEqual(view.shownOpacity, 0)
        XCTAssertTrue(view.isFading)
        LoomNavigationStage.fade(view, to: 0, duration: 1)
        XCTAssertTrue(view.isFading)
        wait(0.5)
        XCTAssertFalse(view.isFading)
    }

    func testAPushSlidesBothPagesAndReleasesTheOutgoingOne() {
        let next = Screen(size: size)
        navigation.push(next)
        show(next, over: root, push: true, name: "next")
        XCTAssertTrue(navigation.displayed === next)
        XCTAssertTrue(navigation.locked)
        XCTAssertEqual(next.page.view.frame.minX, 0)
        XCTAssertEqual(next.page.view.shownFrame.minX, 800)
        XCTAssertEqual(root.page.view.shownFrame.minX, 0)
        wait(0.1)
        XCTAssertLessThan(next.page.view.shownFrame.minX, 800)
        XCTAssertGreaterThan(next.page.view.shownFrame.minX, 0)
        XCTAssertLessThan(root.page.view.shownFrame.minX, 0)
        XCTAssertTrue(events.isEmpty)
        wait(1)
        XCTAssertEqual(next.page.view.shownFrame.minX, 0)
        XCTAssertEqual(events.sorted(), ["arrived next", "departed next"])
        XCTAssertFalse(navigation.locked)
        XCTAssertNil(root.page.view.superview)
        XCTAssertFalse(LoomHostMotion.isRunning)
    }

    func testAPopBeforeThePushEndsStartsWhereThePageIsShown() {
        let next = Screen(size: size)
        navigation.push(next)
        show(next, over: root, push: true, name: "next")
        wait(0.1)
        let shown = next.page.view.shownFrame.minX
        navigation.pop()
        show(root, over: next, push: false, name: "root")
        XCTAssertEqual(next.page.view.shownFrame.minX, shown, accuracy: 0.001)
        XCTAssertGreaterThan(shown, 1)
        XCTAssertEqual(next.page.view.frame.minX, 800)
        wait(1)
        XCTAssertTrue(navigation.displayed === root)
        XCTAssertNil(next.page.view.superview)
        XCTAssertTrue(root.page.view.superview === navigation.stage)
        XCTAssertFalse(navigation.locked)
    }

    func testASwipeBackFollowsThePointerAndReturns() {
        let next = Screen(size: size)
        navigation.push(next)
        show(next, over: root, push: true, name: "next")
        wait(1)
        navigation.beginSwipe(active: next.page, previous: root.page, distanceThreshold: true)
        XCTAssertTrue(navigation.stage.subviews.first === root.page.view)
        XCTAssertEqual(navigation.trackSwipe(200, geometry: geometry), 200)
        XCTAssertEqual(next.page.view.frame.minX, 200)
        XCTAssertLessThan(root.page.view.frame.minX, 0)
        navigation.cancelSwipe(geometry: geometry, duration: 0.5, curve: nil, animated: true)
        XCTAssertEqual(next.page.view.shownFrame.minX, 200)
        wait(1)
        XCTAssertEqual(next.page.view.shownFrame.minX, 0)
        XCTAssertNil(root.page.view.superview)
        XCTAssertFalse(navigation.locked)
    }

    func testAHeaderLeavesUpwardsUnlessItReturns() {
        let header = LoomHostView(frame: CGRect(x: 0, y: 0, width: 800, height: 40))
        let place: (LoomHostView, CGRect) -> Void = { $0.frame = $1 }
        navigation.stage.layoutHeaders([.init(view: header, height: 40, realHeight: 40)], x: 0, width: 800, place: place)
        LoomNavigationStage.dismissHeader(header, height: 40, animated: true)
        wait(0.05)
        XCTAssertLessThan(header.shownFrame.minY, 0)
        navigation.stage.layoutHeaders([.init(view: header, height: 40, realHeight: 40)], x: 0, width: 800, place: place)
        wait(1)
        XCTAssertTrue(header.superview === navigation.stage)
        XCTAssertEqual(header.shownFrame.minY, 0)
        LoomNavigationStage.dismissHeader(header, height: 40, animated: true)
        wait(1)
        XCTAssertNil(header.superview)
    }

    func testAnImmediateHeaderDismissalCancelsAnInFlightDeparture() {
        let header = LoomHostView(frame: CGRect(x: 0, y: 0, width: 800, height: 40))
        let place: (LoomHostView, CGRect) -> Void = { $0.frame = $1 }
        navigation.stage.layoutHeaders([.init(view: header, height: 40, realHeight: 40)], x: 0, width: 800, place: place)
        LoomNavigationStage.dismissHeader(header, height: 40, animated: true)
        wait(0.05)
        XCTAssertTrue(header.isSliding)
        LoomNavigationStage.dismissHeader(header, height: 40, animated: false)
        XCTAssertNil(header.superview)
        XCTAssertFalse(header.isSliding)
        header.frame = CGRect(x: 0, y: 0, width: 800, height: 40)
        navigation.stage.attach(header)
        wait(1)
        XCTAssertTrue(header.superview === navigation.stage)
    }

    func testMoveWithNonFiniteTargetCallsCompletionWithFalse() {
        let page = LoomHostView(frame: CGRect(x: 24, y: 12, width: 800, height: 600))
        navigation.stage.attach(page)
        var results: [Bool] = []
        LoomNavigationStage.move(page, to: .nan, duration: 0.5) { results.append($0) }
        XCTAssertEqual(results, [false])
        XCTAssertEqual(page.frame.origin, CGPoint(x: 24, y: 12))
    }

    func testAnAnimatedPageHeightChangeStartsAtShownHeightAndEases() {
        let previous = LoomNavigationStage.headerMotion
        defer { LoomNavigationStage.headerMotion = previous }
        LoomNavigationStage.headerMotion = LoomSectionMotion(duration: 1, timing: LoomStageTiming(name: .linear))
        let page = LoomHostView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        navigation.stage.attach(page)
        let target = CGRect(x: 0, y: 48, width: 800, height: 570)
        navigation.stage.setPageFrame(target, for: page, animated: true)
        XCTAssertEqual(page.frame, target)
        XCTAssertEqual(page.bounds, CGRect(origin: .zero, size: target.size))
        XCTAssertEqual(page.shownFrame.height, 600, accuracy: 0.01)
        XCTAssertEqual(page.shownFrame.minY, 0, accuracy: 0.01)
        wait(0.5)
        XCTAssertGreaterThan(page.shownFrame.height, 570)
        XCTAssertLessThan(page.shownFrame.height, 600)
        XCTAssertEqual(page.shownFrame.height, 585, accuracy: 0.01)
        XCTAssertEqual(page.shownFrame.minY, 24, accuracy: 0.01)
        wait(0.5)
        XCTAssertEqual(page.shownFrame, target)
        XCTAssertFalse(page.isSliding)
    }

    func testASecondPageHeightChangeStartsFromTheShownHeight() {
        let previous = LoomNavigationStage.headerMotion
        defer { LoomNavigationStage.headerMotion = previous }
        LoomNavigationStage.headerMotion = LoomSectionMotion(duration: 1, timing: LoomStageTiming(name: .linear))
        let page = LoomHostView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        navigation.stage.attach(page)
        let first = CGRect(x: 0, y: 0, width: 800, height: 560), second = CGRect(x: 0, y: 0, width: 800, height: 520)
        navigation.stage.setPageFrame(first, for: page, animated: true)
        XCTAssertEqual(page.shownFrame.height, 600, accuracy: 0.01)
        wait(0.5)
        XCTAssertEqual(page.shownFrame.height, 580, accuracy: 0.01)
        navigation.stage.setPageFrame(second, for: page, animated: true)
        XCTAssertEqual(page.frame, second)
        XCTAssertEqual(page.shownFrame.height, 580, accuracy: 0.01)
        wait(0.5)
        XCTAssertEqual(page.shownFrame.height, 550, accuracy: 0.01)
        wait(0.5)
        XCTAssertEqual(page.shownFrame, second)
    }

    func testAnImmediatePageHeightChangeSkipsAnimation() {
        let previous = LoomNavigationStage.headerMotion
        defer { LoomNavigationStage.headerMotion = previous }
        LoomNavigationStage.headerMotion = LoomSectionMotion(duration: 1, timing: LoomStageTiming(name: .linear))
        let page = LoomHostView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        navigation.stage.attach(page)
        navigation.stage.setPageFrame(CGRect(x: 0, y: 0, width: 800, height: 540), for: page, animated: true)
        wait(0.25)
        let target = CGRect(x: 0, y: 48, width: 800, height: 570)
        navigation.stage.setPageFrame(target, for: page, animated: false)
        XCTAssertEqual(page.frame, target)
        XCTAssertEqual(page.shownFrame, target)
        XCTAssertFalse(page.isSliding)
        wait(1)
        XCTAssertEqual(page.shownFrame, target)
    }

    func testPagesMirrorInARightToLeftInterface() {
        LoomInterfaceDirection.isRightToLeft = true
        let page = LoomHostView(frame: CGRect(x: 0, y: 0, width: 300, height: 600))
        navigation.stage.attach(page)
        navigation.stage.place(page, at: 0)
        XCTAssertEqual(page.frame.minX, 500)
        XCTAssertEqual(navigation.stage.logicalX(of: page), 0)
    }

    func testAViewTreeFindsTheFrontmostViewAndKeepsItsWindow() {
        let window = LoomViewWindow(size: size)
        let back = LoomHostView(frame: CGRect(x: 10, y: 10, width: 200, height: 200)), front = LoomHostView(frame: CGRect(x: 50, y: 50, width: 100, height: 100))
        let inner = LoomHostView(frame: CGRect(x: 80, y: 0, width: 100, height: 20))
        front.addSubview(inner)
        window.root.addSubview(front)
        window.root.addSubview(back, positioned: .below, relativeTo: front)
        XCTAssertTrue(window.root.hitTest(CGPoint(x: 60, y: 100)) === front)
        XCTAssertTrue(window.root.hitTest(CGPoint(x: 135, y: 55)) === inner)
        XCTAssertTrue(window.root.hitTest(CGPoint(x: 155, y: 55)) === back)
        XCTAssertTrue(inner.window === window)
        XCTAssertEqual(inner.convert(CGPoint.zero, to: nil), CGPoint(x: 130, y: 50))
        window.makeFirstResponder(inner)
        front.isHidden = true
        XCTAssertTrue(window.root.hitTest(CGPoint(x: 60, y: 100)) === back)
        front.removeFromSuperview()
        XCTAssertNil(inner.window)
        XCTAssertNil(window.focusTarget)
    }
}
#endif
