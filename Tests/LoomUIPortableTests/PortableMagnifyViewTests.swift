#if LOOM_PORTABLE
import Foundation
import LoomCompiler
import LoomCore
@testable import LoomNavigation
@testable import LoomUI
import XCTest

final class PortableMagnifyViewTests: XCTestCase {
    private var now = 0.0
    private let window = LoomViewWindow(size: CGSize(width: 200, height: 200))
    private let content = LoomHostView(frame: .zero)
    private lazy var zoom = LoomMagnifyView(content, contentSize: CGSize(width: 100, height: 100))

    override func setUp() {
        super.setUp()
        now = max(LoomHostClock.now, LoomHostMotion.latest)
        LoomHostMotion.now = { [unowned self] in self.now }
        window.root.addSubview(zoom)
        zoom.frame = CGRect(x: 0, y: 0, width: 200, height: 200)
    }

    override func tearDown() {
        window.root.subviews.forEach { $0.removeFromSuperview() }
        now += 30
        LoomHostMotion.advance(to: now)
        LoomHostMotion.now = { LoomHostClock.now }
        super.tearDown()
    }

    @discardableResult
    private func send(_ kind: LoomEventKind, at point: CGPoint, change: (InputEventStub) -> Void = { _ in }) -> Bool {
        let event = InputEventStub()
        event.eventKind = kind
        event.eventWindow = window
        event.locationInWindow = point
        change(event)
        return window.send(event)
    }

    private func pass(_ seconds: Double) {
        now += seconds
        LoomHostMotion.advance(to: now)
    }

    func testTheContentSitsInTheMiddleAndZoomsAroundIt() {
        var reports: [CGFloat] = [], laid = 0
        zoom.onMagnify = { reports.append($0) }
        XCTAssertEqual(content.frame, CGRect(x: 50, y: 50, width: 100, height: 100))
        XCTAssertEqual(zoom.magnify, 1)
        zoom.zoomIn()
        XCTAssertGreaterThan(zoom.magnify, 1)
        XCTAssertEqual(content.frame.width, 100)
        pass(1)
        XCTAssertEqual(content.frame.midX, 100, accuracy: 1)
        XCTAssertGreaterThan(content.frame.width, 100)
        XCTAssertEqual(zoom.contentFrame.width, 100, accuracy: 1)
        for _ in 0 ..< 100 { zoom.zoomIn() }
        XCTAssertEqual(zoom.magnify, zoom.maxMagnify)
        XCTAssertEqual(zoom.contentFrame.width, 100, accuracy: 1)
        pass(1)
        XCTAssertEqual(content.frame.width, 100 * zoom.maxMagnify, accuracy: 1)
        zoom.resetMagnify()
        XCTAssertEqual(zoom.magnify, 1)
        XCTAssertEqual(content.frame, CGRect(x: 50, y: 50, width: 100, height: 100))
        zoom.onLayout = { laid += 1 }
        zoom.frame = CGRect(x: 0, y: 0, width: 300, height: 100)
        XCTAssertEqual(laid, 1)
        XCTAssertEqual(content.frame.midX, 150, accuracy: 1)
    }

    func testAPressOnATextInTheZoomedContentGoesToItAndADragBesideItPans() throws {
        let view = LoomView(document: try LoomCompiler.compile("Rect().fillWidth().fillHeight()"), frame: CGRect(x: 80, y: 90, width: 60, height: 30), trust: .app)
        content.addSubview(view)
        let editor = LoomTypesetEditor()
        editor.caretBlinkInterval = 0
        editor.attach(to: view)
        defer { editor.detach() }
        editor.insert("one two", replacing: NSRange(location: NSNotFound, length: 0))
        zoom.maxMagnify = 8
        XCTAssertTrue(send(.magnify, at: CGPoint(x: 100, y: 100)) { $0.magnification = 2 })
        pass(1)
        XCTAssertEqual(content.frame, CGRect(x: -50, y: -50, width: 300, height: 300))
        func text(_ kind: LoomEventKind, at index: Int) -> Bool {
            let caret = editor.caretRect(at: index)
            return send(kind, at: view.convert(CGPoint(x: caret.minX, y: caret.midY), to: nil)) { $0.clickCount = 1 }
        }
        XCTAssertTrue(text(.primaryDown, at: 4))
        XCTAssertTrue(window.isPressingText)
        XCTAssertTrue(text(.primaryDragged, at: 7))
        XCTAssertTrue(text(.primaryUp, at: 7))
        XCTAssertEqual(editor.selection, NSRange(location: 4, length: 3))
        XCTAssertFalse(window.isPressingText)
        XCTAssertEqual(content.frame.origin, CGPoint(x: -50, y: -50))
        XCTAssertTrue(send(.primaryDown, at: CGPoint(x: 100, y: 180)) { $0.clickCount = 1 })
        XCTAssertFalse(window.isPressingText)
        XCTAssertTrue(send(.primaryDragged, at: CGPoint(x: 130, y: 180)))
        XCTAssertTrue(send(.primaryUp, at: CGPoint(x: 130, y: 180)))
        XCTAssertEqual(content.frame.origin, CGPoint(x: -20, y: -50))
        XCTAssertEqual(editor.selection, NSRange(location: 4, length: 3))
    }

    func testAPinchGrowsTheContentAndADragMovesIt() {
        var released = 0
        zoom.onRelease = { _ in released += 1 }
        zoom.maxMagnify = 8
        XCTAssertTrue(send(.magnify, at: CGPoint(x: 100, y: 100)) { $0.magnification = 3 })
        XCTAssertGreaterThan(content.frame.width, 200)
        let before = content.frame.origin
        XCTAssertTrue(send(.primaryDown, at: CGPoint(x: 100, y: 100)))
        XCTAssertTrue(send(.primaryDragged, at: CGPoint(x: 120, y: 90)))
        XCTAssertTrue(send(.primaryUp, at: CGPoint(x: 120, y: 90)))
        XCTAssertEqual(content.frame.minX, before.x + 20, accuracy: 1)
        XCTAssertEqual(content.frame.minY, before.y - 10, accuracy: 1)
        XCTAssertEqual(released, 1)
    }

    func testADragThatLeavesTheViewStillEndsWithItsRelease() {
        var released = 0
        zoom.onRelease = { _ in released += 1 }
        zoom.frame = CGRect(x: 0, y: 0, width: 100, height: 100)
        let inside = window.root.convert(CGPoint(x: 50, y: 50), to: nil), outside = window.root.convert(CGPoint(x: 150, y: 150), to: nil)
        XCTAssertTrue(send(.primaryDown, at: inside))
        XCTAssertTrue(send(.primaryDragged, at: outside))
        XCTAssertTrue(send(.primaryUp, at: outside))
        XCTAssertEqual(released, 1)
        XCTAssertFalse(send(.primaryDragged, at: outside))
    }

    func testAScrollPansAZoomedPictureAndCommandScrollZooms() {
        XCTAssertTrue(send(.scroll, at: CGPoint(x: 100, y: 100)) { $0.eventModifiers = .command; $0.scrollingDeltaY = 40 })
        XCTAssertNotEqual(zoom.magnify, 1)
        zoom.resetMagnify()
        zoom.maxMagnify = 8
        for _ in 0 ..< 3 { zoom.add(magnify: 1, for: CGPoint(x: 100, y: 100)) }
        let before = content.frame.origin
        XCTAssertTrue(send(.scroll, at: CGPoint(x: 100, y: 100)) { $0.scrollingDeltaX = 15 })
        XCTAssertEqual(content.frame.minX, before.x + 15, accuracy: 1)
        XCTAssertEqual(content.frame.minY, before.y, accuracy: 0.01)
    }

    func testASmartZoomGlidesToItsPlaceAndBack() {
        XCTAssertTrue(send(.smartMagnify, at: CGPoint(x: 100, y: 100)))
        let target = zoom.magnify
        XCTAssertNotEqual(target, 1)
        XCTAssertEqual(content.frame.width, 100)
        pass(0.125)
        XCTAssertGreaterThan(content.frame.width, 100)
        let half = content.frame.width
        pass(1)
        XCTAssertGreaterThan(content.frame.width, half)
        XCTAssertEqual(zoom.contentFrame.width, 100, accuracy: 1)
    }

    func testASwappedViewTakesThePlaceAtRest() {
        zoom.zoomIn()
        let other = LoomHostView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        zoom.swapView(other)
        XCTAssertNil(content.superview)
        XCTAssertIdentical(zoom.contentView, other)
        XCTAssertEqual(zoom.magnify, 1)
        XCTAssertEqual(other.frame.midX, 100, accuracy: 1)
    }

    func testRemovingFromWindowStopsAnActiveGlide() {
        zoom.zoomIn()
        XCTAssertTrue(LoomHostMotion.isRunning(in: window))
        let before = content.frame
        zoom.removeFromSuperview()
        XCTAssertFalse(LoomHostMotion.isRunning(in: window))
        pass(1)
        XCTAssertEqual(content.frame, before)
    }

    func testReleaseWithoutHandlerForwardsMouseUpToNextResponder() {
        final class ReleaseCatcher: LoomHostView {
            var releases = 0
            override func mouseUp(with event: LoomInputEvent) {
                releases += 1
            }
        }
        let parent = ReleaseCatcher(frame: CGRect(x: 0, y: 0, width: 200, height: 200))
        zoom.removeFromSuperview()
        window.root.addSubview(parent)
        parent.addSubview(zoom)
        zoom.frame = CGRect(x: 0, y: 0, width: 200, height: 200)
        zoom.onRelease = nil
        XCTAssertTrue(send(.primaryDown, at: CGPoint(x: 100, y: 100)))
        XCTAssertTrue(send(.primaryUp, at: CGPoint(x: 100, y: 100)))
        XCTAssertEqual(parent.releases, 1)
        zoom.onRelease = { _ in }
        XCTAssertTrue(send(.primaryDown, at: CGPoint(x: 100, y: 100)))
        XCTAssertTrue(send(.primaryUp, at: CGPoint(x: 100, y: 100)))
        XCTAssertEqual(parent.releases, 1)
    }

    func testMouseInContentAndContentSizeRefocus() {
        window.mouseLocationOutsideOfEventStream = CGPoint(x: 100, y: 100)
        XCTAssertTrue(zoom.mouseInContent)
        window.mouseLocationOutsideOfEventStream = CGPoint(x: 10, y: 10)
        XCTAssertFalse(zoom.mouseInContent)
        zoom.zoomIn()
        zoom.contentSize = CGSize(width: 60, height: 40)
        XCTAssertFalse(LoomHostMotion.isRunning(in: window))
        XCTAssertEqual(content.frame.midX, 100, accuracy: 1)
        XCTAssertEqual(content.frame.midY, 100, accuracy: 1)
        zoom.removeFromSuperview()
        XCTAssertFalse(zoom.mouseInContent)
    }
}
#endif
