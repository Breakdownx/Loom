#if LOOM_PORTABLE
@testable import LoomDesktop
import CLoomHost
import LoomAudio
import LoomCompiler
import LoomCore
import LoomNavigation
@testable import LoomTools
@_spi(LoomTools) @testable import LoomUI
#if LOOM_PLATFORM_SERVICES
import PlatformServices
#endif
import XCTest

final class DesktopStageTests: XCTestCase {
    private final class Page: LoomScreenHost {
        let document: LoomView
        var events: [String] = []

        init(_ name: String, _ document: Document, _ context: LoomUIContext, state: [String: Value] = [:]) {
            self.document = LoomView(document: document, context: context, initialState: state, trust: .app, rendersInitially: false)
            super.init()
            barTitle = name
            didSetReady = true
        }

        override func defaultInitializer() -> LoomPlatformView {
            document.frame = _frameRect
            return document
        }

        override var enableBack: Bool { true }
        override func viewDidAppear(_ animated: Bool) { super.viewDidAppear(animated); events.append("shown") }
        override func viewDidDisappear(_ animated: Bool) { super.viewDidDisappear(animated); events.append("hidden") }
    }

    private final class Pane: LoomHostView, PlacedPane {
        var places: [String] = []
        func place(_ frame: CGRect, clip: CGRect, in window: UInt32) { places.append([frame, clip].map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))x\(Int($0.height))" }.joined(separator: " in ")) }
        func unplace() { places.append("gone") }
        var steps: [Int32] = []
        func takeFocus(step: Int32) {
            window?.makeFirstResponder(self)
            steps.append(step)
        }
    }

    private final class Click: LoomInputEvent {
        let eventKind: LoomEventKind, locationInWindow: CGPoint
        let eventWindow: LoomHostWindow? = nil
        let eventPhase: LoomEventPhase = [], eventMomentum: LoomEventPhase = [], eventModifiers: LoomModifierFlags = []
        let rawScrollDelta = (x: 0.0, y: 0.0, count: 0)
        let timestamp = LoomHostMotion.now()
        let eventNumber = 0, clickCount = 1
        let deltaX: CGFloat = 0, deltaY: CGFloat = 0, scrollingDeltaX: CGFloat = 0, scrollingDeltaY: CGFloat = 0, magnification: CGFloat = 0
        let hasPreciseScrollingDeltas = false, isDirectionInvertedFromDevice = false, isARepeat = false
        let rotation: Float = 0, keyCode: UInt16 = 0
        let characters: String? = nil, charactersIgnoringModifiers: String? = nil

        init(_ kind: LoomEventKind, at point: CGPoint) { (eventKind, locationInWindow) = (kind, point) }
    }

    private final class Slot: LoomNativeControl {
        let view = LoomHostView(frame: .zero)
        var mountHost: LoomHost { view }
        func update(_ element: Element, theme: LoomTheme, animated: Bool) {}
        func frame(for slot: CGRect) -> CGRect { slot }
    }

    private func slotted(_ source: String) throws -> (stage: DesktopStage, view: LoomView, slot: Slot) {
        let drew = Desktop.drawsFrames, window = LoomViewWindow(size: CGSize(width: 100, height: 100)), slot = Slot()
        addTeardownBlock { Desktop.drawsFrames = drew }
        prepareDesktopText()
        Desktop.drawsFrames = true
        let view = LoomView(document: try LoomCompiler.compile(source), context: context(.standard), frame: window.root.bounds, media: { _, _ in slot }, trust: .app)
        window.root.addSubview(view)
        return (try DesktopStage(window, title: "Slot"), view, slot)
    }

    private func drawFrames(of stage: DesktopStage) {
        for _ in 0 ..< 3 {
            stage.arrange(in: CGSize(width: 100, height: 100), scale: 1, time: 0)
            stage.screen.frame(CGSize(width: 100, height: 100), scale: 1, time: 0)
        }
    }

    func testAMeasuredFrameReachesTheDocumentAndItsSlotBeforeTheFirstFrame() throws {
        let (stage, view, slot) = try slotted("""
        state size = nil
        state log = []
        VStack(alignment: .leading, spacing: 0) {
            Rect().frame(width: 40, height: 30).geometry($size).onAppear { log = log + ["in"] }
            Rect().frame(width: 10, height: size?.width ?? 5)
            Media("slot").frame(width: 20, height: 10).id("slot")
        }
        """)
        XCTAssertEqual(view.runtime.value(of: "log"), .list([.string("in")]))
        XCTAssertEqual(slot.view.frame, CGRect(x: 0, y: 80, width: 20, height: 10))
        drawFrames(of: stage)
        XCTAssertEqual(view.runtime.value(of: "log"), .list([.string("in")]))
        XCTAssertEqual(slot.view.frame, view.rect(of: try XCTUnwrap(view.element(id: "slot"))))
        XCTAssertEqual(slot.view.frame.minY, 80)
    }

    func testASlotFollowsAScrollAndWhatTheDocumentDerivesFromIt() throws {
        let (stage, view, slot) = try slotted("""
        state y = 0
        VStack(alignment: .leading, spacing: 0) {
            Rect().frame(width: 10, height: y > 0 ? 20 : 10)
            ScrollView(offset: $y) {
                Media("slot").frame(width: 20, height: 10).id("slot")
                Rect().frame(width: 10, height: 400)
            }.grow().id("list")
        }
        """)
        drawFrames(of: stage)
        XCTAssertEqual(slot.view.frame.minY, 10)
        stage.screen.scroll(CGPoint(x: 50, y: 60), dx: 0, dy: -30, precise: true)
        drawFrames(of: stage)
        XCTAssertEqual(try XCTUnwrap(view.element(id: "list")).scrollOffset.y, 30)
        XCTAssertEqual(slot.view.frame.minY, -10)
        XCTAssertEqual(slot.view.frame, view.rect(of: try XCTUnwrap(view.element(id: "slot"))))
        XCTAssertEqual(slot.view.viewport, CGRect(x: 0, y: 20, width: 100, height: 80))
        XCTAssertFalse(view.slotsLag)
    }

    func testASlotShowsAndTakesClicksOnlyInsideItsList() throws {
        let (stage, view, slot) = try slotted("""
        VStack(alignment: .leading, spacing: 0) {
            Rect().frame(width: 10, height: 20)
            ScrollView {
                Media("slot").frame(width: 20, height: 40)
                Rect().frame(width: 10, height: 400)
            }.grow()
        }
        """)
        slot.view.backgroundColor = LoomColor(red: 1, green: 0, blue: 0, alpha: 1)
        drawFrames(of: stage)
        XCTAssertTrue(view.hitTest(CGPoint(x: 5, y: 30)) === slot.view)
        stage.screen.scroll(CGPoint(x: 50, y: 60), dx: 0, dy: -30, precise: true)
        drawFrames(of: stage)
        XCTAssertEqual(slot.view.frame, CGRect(x: 0, y: -10, width: 20, height: 40))
        XCTAssertFalse(view.hitTest(CGPoint(x: 5, y: 10)) === slot.view)
        XCTAssertTrue(view.hitTest(CGPoint(x: 5, y: 25)) === slot.view)
        let shown = (stage.screen.runtime.value(of: "views")?.asList ?? []).compactMap(\.fields).filter { $0["fill"]?.asString?.isEmpty == false }
        XCTAssertEqual(shown.last?["y"], .double(20))
        XCTAssertEqual(shown.last?["clipHeight"], .double(10))
        stage.screen.scroll(CGPoint(x: 50, y: 60), dx: 0, dy: -60, precise: true)
        drawFrames(of: stage)
        XCTAssertFalse((stage.screen.runtime.value(of: "views")?.asList ?? []).compactMap(\.fields).contains { $0["fill"] == shown.last?["fill"] })
    }

    func testEveryRowScrolledIntoALongListHasItsSlotInPlace() throws {
        let window = LoomViewWindow(size: CGSize(width: 100, height: 100)), drew = Desktop.drawsFrames
        addTeardownBlock { Desktop.drawsFrames = drew }
        prepareDesktopText()
        Desktop.drawsFrames = true
        let source = "ScrollView { List { for i in range(200) key i { Media(\"row\").frame(width: 20, height: 20).id(\"r\\(i)\") } } }"
        let view = LoomView(document: try LoomCompiler.compile(source), context: context(.standard), frame: window.root.bounds, media: { _, _ in Slot() }, trust: .app)
        window.root.addSubview(view)
        let stage = try DesktopStage(window, title: "List")
        drawFrames(of: stage)
        XCTAssertNil(view.element(id: "r40"))
        stage.screen.scroll(CGPoint(x: 50, y: 60), dx: 0, dy: -800, precise: true)
        drawFrames(of: stage)
        for row in 40 ..< 45 {
            let element = try XCTUnwrap(view.element(id: "r\(row)")), slot = try XCTUnwrap(view.nativeView(for: element))
            XCTAssertEqual(slot.frame, CGRect(x: 0, y: CGFloat(row - 40) * 20, width: 100, height: 20))
            XCTAssertTrue(slot.superview === view)
        }
        XCTAssertFalse(view.slotsLag)
    }

    func testAPaneGetsTheKeysAndAPressBesideItEndsThat() throws {
        let window = LoomViewWindow(size: CGSize(width: 200, height: 100)), pane = Pane(frame: CGRect(x: 10, y: 10, width: 50, height: 50))
        let stage = try DesktopStage(window, title: "Panes")
        XCTAssertFalse(stage.takesKey("tab", modifiers: 0))
        window.root.addSubview(pane)
        stage.arrange(in: CGSize(width: 200, height: 100), scale: 1, time: 0)
        XCTAssertFalse(stage.takesKey("tab", modifiers: 2))
        XCTAssertTrue(stage.takesKey("tab", modifiers: 0))
        XCTAssertTrue(window.focusTarget === pane)
        _ = stage.takesMouse(0, CGPoint(x: 150, y: 50), button: 0)
        XCTAssertTrue(window.focusTarget === pane)
        _ = stage.takesMouse(1, CGPoint(x: 150, y: 50), button: 0)
        XCTAssertNil(window.focusTarget)
        stage.follow(active: true)
        XCTAssertTrue(stage.takesKey("tab", modifiers: 1))
        stage.follow(active: true)
        stage.follow(active: false)
        stage.follow(active: true)
        XCTAssertEqual(pane.steps, [1, -1, 0])
        pane.isHidden = true
        window.makeFirstResponder(nil)
        stage.arrange(in: CGSize(width: 200, height: 100), scale: 1, time: 0)
        XCTAssertFalse(stage.takesKey("tab", modifiers: 0))
    }

    func testAnUntrustedViewStopsAtTheElementLimitOfItsContext() throws {
        var limited = context(.standard)
        limited.maximumElements = 64
        let document = try LoomCompiler.compile("VStack { for i in range(500) key i { Rect() } }")
        let runtime = LoomView(document: document, context: limited, frame: CGRect(x: 0, y: 0, width: 100, height: 100), trust: .untrusted).runtime
        XCTAssertNotNil(runtime.exceeded)
        XCTAssertLessThanOrEqual(runtime.liveElements, 64)
    }

    func testAPaneFollowsItsPlaceInPixelsUntilItLeaves() throws {
        let window = LoomViewWindow(size: CGSize(width: 200, height: 100)), box = LoomHostView(frame: CGRect(x: 10, y: 20, width: 100, height: 50))
        let pane = Pane(frame: CGRect(x: 0, y: -10, width: 100, height: 80))
        window.root.addSubview(box)
        box.addSubview(pane)
        var stage: DesktopStage? = try DesktopStage(window, title: "Panes")
        func arrange() { stage?.arrange(in: CGSize(width: 200, height: 100), scale: 2, time: 0) }
        arrange()
        XCTAssertEqual(pane.places, ["20,20 200x160 in 20,40 200x100"])
        box.isHidden = true
        arrange()
        arrange()
        XCTAssertEqual(pane.places.count, 2)
        XCTAssertEqual(pane.places.last, "gone")
        box.isHidden = false
        arrange()
        stage = nil
        XCTAssertEqual(pane.places.suffix(2), ["20,20 200x160 in 20,40 200x100", "gone"])
    }

    func testShownOpacityCarriesAnInterruptedFadeIntoItsReplacement() throws {
        let source = """
            state captured = -1.0
            ZStack {
                if captured < 0 {
                    Rect().frame(width: 20, height: 20)
                        .keyframes(opacity: [0, 1], duration: 0.2, curve: "easeOut", since: 1).id("item")
                } else {
                    Rect().frame(width: 20, height: 20).opacity(0)
                        .keyframes(opacity: [captured, 0], duration: 0.2, curve: "easeOut", since: 1.1).id("item")
                }
            }.opacity(0.5)
            """
        let view = LoomView(document: try LoomCompiler.compile(source), frame: CGRect(x: 0, y: 0, width: 40, height: 40))
        let screen = try XCTUnwrap(view.surface as? Screen)
        screen.clock.uptime = { 1 }
        func draw(_ time: Double) { screen.frame(view.frame.size, scale: 1, time: time) }
        draw(0)
        let item = try XCTUnwrap(view.element(id: "item"))
        XCTAssertEqual(view.shownOpacity(of: item), 0)
        draw(0.1)
        let captured = try XCTUnwrap(view.shownOpacity(of: item))
        XCTAssertEqual(captured, LoomTimingCurve(.named("easeOut")).value(at: 0.5), accuracy: 0.001)
        XCTAssertEqual(view.shownOpacity(of: item), captured)
        view.runtime.set("captured", .double(captured))
        draw(0.1)
        let copy = try XCTUnwrap(view.element(id: "item"))
        XCTAssertEqual(view.shownOpacity(of: item), 1)
        XCTAssertEqual(try XCTUnwrap(view.shownOpacity(of: copy)), captured, accuracy: 0.001)
        draw(0.2)
        XCTAssertEqual(try XCTUnwrap(view.shownOpacity(of: copy)), captured * (1 - captured), accuracy: 0.001)
        draw(0.4)
        XCTAssertEqual(view.shownOpacity(of: copy), 0)
    }

    func testShownOpacityDropsThePreviousSampleWithReducedMotion() throws {
        let previous = LoomStandardLibrary.reduceMotionOverride
        defer { LoomStandardLibrary.reduceMotionOverride = previous }
        LoomStandardLibrary.reduceMotionOverride = false
        let source = """
            Rect().frame(width: 20, height: 20).opacity(0.75).keyframes(opacity: [0, 1], duration: 1, curve: "linear").id("item")
            """
        let view = LoomView(document: try LoomCompiler.compile(source), frame: CGRect(x: 0, y: 0, width: 40, height: 40))
        let screen = try XCTUnwrap(view.surface as? Screen)
        screen.frame(view.frame.size, scale: 1, time: 0)
        screen.frame(view.frame.size, scale: 1, time: 0.25)
        let item = try XCTUnwrap(view.element(id: "item"))
        XCTAssertEqual(try XCTUnwrap(view.shownOpacity(of: item)), 0.25, accuracy: 0.001)
        LoomStandardLibrary.reduceMotionOverride = true
        screen.frame(view.frame.size, scale: 1, time: 0.5)
        XCTAssertEqual(view.shownOpacity(of: item), 0.75)
    }

    func testALabelBecomesAPicture() throws {
        prepareDesktopText()
        let label = LoomCoreTextBackend.Label("Hi", font: LoomFont.systemFont(ofSize: 20), color: LoomColor(red: 1, green: 0, blue: 0, alpha: 1))
        let picture = try XCTUnwrap(label.picture(size: CGSize(width: 40, height: 30), at: CGPoint(x: 1, y: 1), scale: 2))
        XCTAssertEqual([picture.width, picture.height], [80, 60])
        let red = stride(from: 0, to: picture.pixels.count, by: 4).filter { picture.pixels[$0 + 3] > 200 }
        XCTAssertGreaterThan(red.count, 60)
        XCTAssertTrue(red.allSatisfy { picture.pixels[$0 + 2] > 200 && picture.pixels[$0] < 40 })
    }

    func testAViewDrawsTheSecretTextOfItsHostAndKeepsItForItsNextDocument() throws {
        let window = LoomViewWindow(size: CGSize(width: 200, height: 40)), source = "HStack { Text(\"\").secretText(\"phrase.0\").id(\"word\") }"
        let view = LoomView(document: try LoomCompiler.compile(source), context: context(.standard), frame: window.root.bounds, trust: .app)
        window.root.addSubview(view)
        let stage = try DesktopStage(window, title: "Secret")
        func width() throws -> CGFloat {
            view.updateIfPending()
            stage.screen.frame(window.root.frame.size, scale: 1, time: 0)
            return try XCTUnwrap(view.element(id: "word")).frame.width
        }
        let empty = try width()
        view.setSecretText("abandon", for: "phrase.0")
        let shown = try width()
        XCTAssertGreaterThan(shown, empty)
        XCTAssertEqual(try XCTUnwrap(view.element(id: "word")).style.text, "")
        view.update(context: view.context, document: try LoomCompiler.compile(source.replacingOccurrences(of: "HStack", with: "VStack")))
        XCTAssertEqual(try width(), shown)
        view.setSecretText(nil, for: "phrase.0")
        XCTAssertEqual(try width(), empty)
    }

    func testALabelPictureIsPlacedFromTheBottomLeft() throws {
        prepareDesktopText()
        let label = LoomCoreTextBackend.Label("Hi", font: LoomFont.systemFont(ofSize: 20), color: .black), side = 60
        let picture = try XCTUnwrap(label.picture(size: CGSize(width: side, height: side), at: CGPoint(x: 6, y: 4), scale: 1))
        let inked = (0 ..< side * side).filter { picture.pixels[$0 * 4 + 3] > 128 }
        let rows = inked.map { $0 / side }, columns = inked.map { $0 % side }
        XCTAssertGreaterThanOrEqual(CGFloat(try XCTUnwrap(rows.min())), 56 - ceil(label.size.height))
        XCTAssertLessThan(try XCTUnwrap(rows.max()), 56)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(columns.min()), 6)
        XCTAssertLessThan(CGFloat(try XCTUnwrap(columns.max())), 6 + ceil(label.size.width))
    }

    func testAViewLetsGoOfASecretBeforeTheNextFrameAlsoAfterItsDocumentChanged() throws {
        for changes in [false, true] {
            let window = LoomViewWindow(size: CGSize(width: 200, height: 40)), source = "HStack { Text(\"\").secretText(\"phrase.0\").id(\"word\") }"
            let view = LoomView(document: try LoomCompiler.compile(source), context: context(.standard), frame: window.root.bounds, trust: .app)
            window.root.addSubview(view)
            let stage = try DesktopStage(window, title: "Secret"), type = try XCTUnwrap(view.surface as? Screen).type
            view.setSecretText("abandon", for: "phrase.0")
            type.recorded = []
            view.updateIfPending()
            stage.screen.frame(window.root.frame.size, scale: 1, time: 0)
            let drawn = type.recorded?.map(\.id) ?? []
            type.recorded = nil
            XCTAssertTrue(drawn.contains { loom_text_ascent($0) > 0 })
            if changes { view.update(context: view.context, document: try LoomCompiler.compile(source.replacingOccurrences(of: "HStack", with: "VStack"))) }
            view.setSecretText(nil, for: "phrase.0")
            XCTAssertEqual(drawn.filter { loom_text_ascent($0) > 0 }.count, 0, "changes: \(changes)")
        }
    }

    func testAnElementHasItsOwnPicture() throws {
        let window = LoomViewWindow(size: CGSize(width: 60, height: 40)), source = "HStack(spacing: 0) { Rect().fill(\"#0000ff\").frame(width: 20, height: 40) VStack(spacing: 0) { Rect().fill(\"#ff0000\").frame(width: 10, height: 5) Rect().fill(\"#00ff00\").frame(width: 10, height: 5) }.id(\"part\") }"
        let view = LoomView(document: try LoomCompiler.compile(source), context: context(.standard), frame: window.root.bounds, trust: .app)
        window.root.addSubview(view)
        let stage = try DesktopStage(window, title: "Picture")
        stage.screen.frame(window.root.frame.size, scale: 1, time: 0)
        let part = try XCTUnwrap(view.element(id: "part")), picture = try XCTUnwrap(LoomElementBacking(part, in: view).picture(scale: 2))
        XCTAssertEqual([picture.width, picture.height], [20, 20])
        func pixel(_ image: LoomPixelImage, _ x: Int, _ y: Int) -> [UInt8] { Array(image.pixels[y * image.bytesPerRow + x * 4 ..< y * image.bytesPerRow + x * 4 + 4]) }
        XCTAssertEqual([pixel(picture, 10, 4), pixel(picture, 10, 15)], [[0, 0, 255, 255], [0, 255, 0, 255]])
        let backing = LoomElementBacking(part, in: view, withHosted: true), displayed = try XCTUnwrap(backing.displayed(in: view.rect(of: part)))
        XCTAssertEqual(displayed.frame, view.rect(of: part))
        XCTAssertEqual([displayed.image.width, displayed.image.height], [10, 10])
        backing.hide(for: 0.01)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        stage.screen.frame(window.root.frame.size, scale: 1, time: 0)
        XCTAssertEqual(pixel(try XCTUnwrap(view.snapshotImage(scale: 1)), Int(view.rect(of: part).midX), Int(view.rect(of: part).minY) + 2), [0, 0, 255, 255])
        let whole = try XCTUnwrap(view.snapshotImage(scale: 1))
        XCTAssertEqual([whole.width, whole.height], [60, 40])
        let first = view.rect(of: try XCTUnwrap(view.runtime.root.children.first))
        XCTAssertEqual([pixel(whole, Int(first.midX), 20), pixel(whole, 1, 20)], [[255, 0, 0, 255], [0, 0, 0, 0]])
    }

    func testAnEditorHasAPictureOfItsTextWithoutCaretAndSelection() throws {
        let window = LoomViewWindow(size: CGSize(width: 200, height: 100))
        let view = LoomView(document: try LoomCompiler.compile("Rect().fill(\"#00ff00\").fillWidth().fillHeight()"), context: context(.standard), frame: CGRect(x: 20, y: 10, width: 160, height: 60), trust: .app)
        window.root.addSubview(view)
        let stage = try DesktopStage(window, title: "Editor picture"), editor = LoomTypesetEditor(attributes: [.font: LoomFont.systemFont(ofSize: 20), .foregroundColor: LoomColor.loomSRGB(red: 1, green: 0, blue: 0, alpha: 1)])
        editor.textInset = CGSize(width: 40, height: 10)
        editor.attach(to: view)
        stage.screen.frame(window.root.frame.size, scale: 1, time: 0)
        XCTAssertNil(editor.picture(in: view.bounds, scale: 2))
        editor.insert("Hill", replacing: NSRange(location: NSNotFound, length: 0))
        window.makeFirstResponder(view)
        let picture = try XCTUnwrap(editor.picture(in: view.bounds, scale: 2))
        XCTAssertEqual([picture.width, picture.height], [320, 120])
        func inked(_ image: LoomPixelImage) -> [CGPoint] {
            var points: [CGPoint] = []
            for y in 0 ..< image.height {
                for x in 0 ..< image.width where image.pixels[y * image.bytesPerRow + x * 4 + 3] > 0 { points.append(CGPoint(x: x, y: y)) }
            }
            return points
        }
        let ink = inked(picture), text = CGRect(x: 80, y: 20, width: editor.contentSize.width * 2 - 160, height: editor.contentSize.height * 2 - 40)
        XCTAssertGreaterThan(ink.count, 60)
        XCTAssertTrue(ink.allSatisfy { text.insetBy(dx: -4, dy: -6).contains($0) })
        XCTAssertTrue(ink.allSatisfy { picture.pixels[Int($0.y) * picture.bytesPerRow + Int($0.x) * 4 + 1] == 0 })
        editor.select(NSRange(location: 0, length: 4))
        XCTAssertEqual(try XCTUnwrap(editor.picture(in: view.bounds, scale: 2)).pixels, picture.pixels)
        let part = inked(try XCTUnwrap(editor.picture(in: CGRect(x: 30, y: 5, width: 100, height: 40), scale: 2)))
        XCTAssertEqual(part, ink.map { CGPoint(x: $0.x - 60, y: $0.y - 10) })
        XCTAssertNil(editor.picture(in: .zero, scale: 2))
    }

    func testAStageInsideADocumentFillsItsPlaceAndTakesItsClicks() throws {
        let window = LoomViewWindow(size: CGSize(width: 10, height: 10))
        let view = LoomView(document: try LoomCompiler.compile("Rect().fill(.accent).fillWidth().fillHeight().onTap { emit(\"tapped\") }"), context: context(.standard), frame: window.root.bounds, trust: .app)
        view.autoresizingMask = [.width, .height]
        window.root.addSubview(view)
        var tapped: [String] = []
        view.onEmit = { name, _ in tapped.append(name) }
        let stage = try DesktopStage(window, title: "Inside"), inner = stage.embed()
        let outer = try Screen(document: LoomCompiler.compile("HStack(spacing: 0) { Rect().frame(width: 100, height: 200) Media(\"inside\").frame(width: 300, height: 200) }"), title: "Outside", size: CGSize(width: 400, height: 200), state: [:])
        outer.embedded = { $0 == "inside" ? inner : nil }
        for _ in 0 ..< 3 { outer.frame(CGSize(width: 400, height: 200), scale: 1, time: 0) }
        XCTAssertEqual(window.root.frame.size, CGSize(width: 300, height: 200))
        XCTAssertEqual(view.frame.size, CGSize(width: 300, height: 200))
        for point in [CGPoint(x: 50, y: 100), CGPoint(x: 250, y: 100)] {
            outer.move(point, held: false)
            outer.down(point, button: 0, clicks: 1, modifiers: 0)
            outer.up(point, button: 0, clicks: 1, modifiers: 0)
        }
        XCTAssertEqual(tapped, ["tapped"])
        XCTAssertNil(Desktop.stage)
    }

    func testAFixtureOfAViewUsesTheMenuTheFocusTheKeysAndTheRowsOfItsScreen() throws {
        let drew = Desktop.drawsFrames, reduced = LoomStandardLibrary.reduceMotionOverride
        defer { (Desktop.drawsFrames, LoomStandardLibrary.reduceMotionOverride) = (drew, reduced) }
        (Desktop.drawsFrames, LoomStandardLibrary.reduceMotionOverride) = (true, true)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("steps.test.loom"), registry = LoomLibraries.standard
        let document = try LoomCompiler.compile(#"""
        state picked = 0
        state opened = false
        state rows = [1, 2, 3]
        state code = ""
        state typed = 0
        VStack(spacing: 4) {
            Segments(titles: ["One", "Two"], binding: $picked).id("tabs")
            Segments(titles: ["One", "Two"], binding: $picked).disabled().id("off")
            Text(env.reduceMotion ? "still" : "moving").id("motion")
            Text("menu").frame(width: 80, height: 20).onMenu { opened = true }.id("other")
            Button("Send") { emit("send") }.id("send")
            TextField("Code", text: $code).id("code")
            TextField("Password").secretField("password").onChange { typed = newValue.length }.id("password")
            List { for r in rows key r { Text("Row").frame(height: 30).fillWidth().id("row-\(r)") }.onMove { emit("moved", from, to) } }
            ScrollView {
                List(spacing: 0) { for i in range(60) key i { if i % 10 == 0 { Text("Header").frame(height: 30).fillWidth().sticky().id("header-\(i)") } else { Text("Row").frame(height: 30).fillWidth() } } }
            }.id("list").grow()
        }
        """#, libraries: registry)
        try """
        test "steps" {
            select("tabs", 1); expect(picked == 1)
            menu("other", x: 2, y: 4); expect(opened)
            focus("send"); key("return"); expectEvent("send", count: 1)
            type("code", "12"); expect(code == "12")
            type("password", "abc"); expect(typed == 3)
            move("row-3", to: 0); expectEvent("moved", args: [2, 0])
            expect(element("row-3").frame.y < element("row-1").frame.y)
        }
        test "pinned" { scroll(700, id: "list"); expect(element("header-20").visible && element("header-20").frame.y == element("list").frame.y) }
        test "motion" { expect(element("motion").text == "moving") }
        test "segments off" { select("off", 0) }
        test "no menu" { menu("send") }
        test "no key" { key("wobble") }
        test "no row" { move("send", to: 0) }
        """.write(to: file, atomically: true, encoding: .utf8)
        let report = try LoomDeveloperTools().test(fixture: file, document: document, registry: registry)
        let errors = Dictionary(uniqueKeysWithValues: report.tests.map { ($0.name, $0.error ?? "") })
        XCTAssertEqual([errors["steps"], errors["pinned"], errors["motion"]], ["", "", ""])
        XCTAssertEqual(LoomStandardLibrary.reduceMotionOverride, true)
        XCTAssertEqual(errors["segments off"], "cannot select in #off: it is disabled or busy")
        XCTAssertEqual(errors["no menu"], "cannot open the menu of #send: neither it nor a view around it has .onMenu { … }")
        XCTAssertEqual(errors["no key"], "unsupported key wobble")
        XCTAssertEqual(errors["no row"], "cannot move #send: neither it nor a row around it is in a loop with .onMove { … }")

        let view = LoomView(document: document, context: context(.standard), frame: CGRect(x: 0, y: 0, width: 400, height: 600), trust: .app)
        view.updateNow()
        let first = try XCTUnwrap(view.element(id: "row-1")), last = try XCTUnwrap(view.element(id: "row-3")), top = first.frame.minY
        var placeInTheEvent: CGFloat?
        view.onEmit = { name, _ in if name == "moved" { placeInTheEvent = last.frame.minY } }
        XCTAssertNil(try XCTUnwrap(view.surface.controls).move(last, to: 0))
        XCTAssertEqual(placeInTheEvent, top)
    }

    private final class Sheet: LoomHostView, PaintedPane {
        var picture: UInt32?
        let cursor: UInt32 = 2
        var text: PaneText?
        var edits: [PaneEdit] = []
        var log: [String] = []
        func edit(_ change: PaneEdit) { edits.append(change) }
        func place(_: CGRect, clip _: CGRect, in _: UInt32) {}
        func unplace() {}
        func takeFocus(step: Int32) { log.append("take \(step)") }
        func focusChanged(_ focused: Bool) { log.append(focused ? "focus" : "blur") }
        func mouse(_ kind: UInt32, at p: CGPoint, button: UInt32, clicks: UInt32, modifiers: UInt32) { log.append("mouse \(kind) \(Int(p.x)),\(Int(p.y))") }
        func scroll(at p: CGPoint, dx: Double, dy: Double, modifiers: UInt32) { log.append("scroll \(Int(p.x)),\(Int(p.y)) \(Int(dy))") }
    }

    func testAPaintedPaneTakesThePointerTheWheelAndTheFocus() throws {
        let window = LoomViewWindow(size: CGSize(width: 200, height: 100)), sheet = Sheet(frame: CGRect(x: 10, y: 20, width: 100, height: 50))
        let cover = LoomHostView(frame: CGRect(x: 60, y: 20, width: 50, height: 50))
        window.root.addSubview(sheet)
        window.root.addSubview(cover)
        let stage = try DesktopStage(window, title: "Sheet")
        stage.show()
        sheet.picture = loom_image_create()
        defer { sheet.picture.map(loom_image_close) }
        stage.arrange(in: CGSize(width: 200, height: 100), scale: 1, time: 0)
        for kind: UInt32 in 0...2 { mouse(kind, 15, 30, 0, 1, 0) }
        scroll(15, 30, 0, -40, false)
        XCTAssertEqual(sheet.log, ["mouse 0 5,10", "focus", "mouse 1 5,10", "mouse 2 5,10", "scroll 5,10 -40"])
        XCTAssertTrue(window.focusTarget === sheet)
        sheet.log = []
        mouse(1, 15, 30, 0, 1, 0)
        mouse(0, 80, 30, 1, 0, 0)
        mouse(2, 80, 30, 0, 1, 0)
        XCTAssertEqual(sheet.log, ["mouse 1 5,10", "mouse 0 70,10", "mouse 2 70,10"])
        sheet.log = []
        mouse(1, 80, 30, 0, 1, 0)
        scroll(80, 30, 0, -40, false)
        XCTAssertEqual(sheet.log, ["mouse 3 70,10", "blur"])
        XCTAssertNil(window.focusTarget)
    }

    func testTheWindowHearsAPressOnAPaneFirstAndCanKeepIt() throws {
        let window = LoomViewWindow(size: CGSize(width: 200, height: 100)), sheet = Sheet(frame: CGRect(x: 10, y: 20, width: 100, height: 50))
        window.root.addSubview(sheet)
        let stage = try DesktopStage(window, title: "Presses")
        stage.show()
        sheet.picture = loom_image_create()
        defer { sheet.picture.map(loom_image_close) }
        stage.arrange(in: CGSize(width: 200, height: 100), scale: 1, time: 0)
        var heard: [String] = [], keeps = false
        for kind in [LoomEventKind.primaryDown, .secondaryDown] {
            window.router.setPointer(kind, with: self, priority: .supreme) {
                heard.append("\(kind) \(Int($0.locationInWindow.x)),\(Int($0.locationInWindow.y))")
                return keeps ? .invoked : .rejected
            }
        }
        for button: UInt32 in 0...2 {
            mouse(1, 15, 30, button, 1, 0)
            mouse(2, 15, 30, button, 1, 0)
        }
        XCTAssertEqual(heard, ["primaryDown 15,30", "secondaryDown 15,30"])
        XCTAssertEqual(sheet.log.filter { $0 == "mouse 1 5,10" }.count, 3)
        (heard, sheet.log, keeps) = ([], [], true)
        mouse(1, 15, 30, 0, 1, 0)
        XCTAssertEqual(heard, ["primaryDown 15,30"])
        XCTAssertEqual(sheet.log, [])
        window.router.removeAll(of: self)
    }

    func testAPaneTakesComposedTextAtItsCaret() throws {
        let window = LoomViewWindow(size: CGSize(width: 200, height: 100)), sheet = Sheet(frame: CGRect(x: 10, y: 20, width: 100, height: 50))
        window.root.addSubview(sheet)
        let stage = try DesktopStage(window, title: "Typing")
        stage.show()
        sheet.picture = loom_image_create()
        defer { sheet.picture.map(loom_image_close) }
        func show(_ composed: String, isSecret: Bool = false) {
            sheet.text = PaneText(caret: CGRect(x: 5, y: 10, width: 1, height: 16), fontSize: 14, ink: Ink(0, 0, 0, 1), paper: Ink(1, 1, 1, 1), isSecret: isSecret, composed: composed)
            stage.arrange(in: CGSize(width: 200, height: 100), scale: 1, time: 0)
            stage.screen.frame(CGSize(width: 200, height: 100), scale: 1, time: 0)
        }
        func texts() -> [String] { (stage.screen.runtime.value(of: "views")?.asList ?? []).compactMap { $0.fields?["text"]?.asString }.filter { !$0.isEmpty } }
        show("")
        XCTAssertFalse(stage.publishText(on: stage.screen))
        window.makeFirstResponder(sheet)
        XCTAssertTrue(stage.publishText(on: stage.screen))
        let session = Screen.nextSession() - 1
        XCTAssertEqual(stage.caret(session), CGRect(x: 15, y: 30, width: 1, height: 16))
        XCTAssertNil(stage.caret(session + 1))
        XCTAssertFalse(stage.takesText(0, session: session + 1, text: "a"))
        XCTAssertTrue(stage.takesText(1, session: session, text: "に"))
        show("に")
        XCTAssertEqual(texts(), ["に"])
        for (kind, text) in [(0, "日本"), (2, ""), (0, ""), (4, "copied")] as [(UInt32, String)] { XCTAssertTrue(stage.takesText(kind, session: session, text: text)) }
        XCTAssertEqual(sheet.edits, [.compose("に"), .insert("日本"), .insert("に"), .compose(""), .paste("copied")])
        show("p", isSecret: true)
        XCTAssertEqual(texts(), [])
        window.makeFirstResponder(nil)
        XCTAssertFalse(stage.publishText(on: stage.screen))
        XCTAssertNil(stage.caret(session))
    }

    func testAListCoversItsFieldWithTheCheckedRow() throws {
        let stage = try DesktopStage(LoomViewWindow(size: CGSize(width: 300, height: 200)), title: "List")
        stage.show()
        stage.arrange(in: CGSize(width: 300, height: 200), scale: 1, time: 0)
        let area = CGRect(x: 40, y: 90, width: 180, height: 20)
        let rows = ["One", "Two", "Three"].enumerated().map { Value.record(["id": .int($0), "title": .string($1), "checked": .bool($0 == 1)]) }
        var picked: [Value?] = []
        XCTAssertTrue(stage.screen.showMenu(rows, covering: area) { picked.append($0) })
        let level = try XCTUnwrap(stage.screen.hostMenu?.levels.first)
        XCTAssertEqual(level.frame(of: 1).midY, area.midY)
        XCTAssertEqual(level.selected, 1)
        XCTAssertEqual(level.frame.minX, area.minX)
        XCTAssertEqual(level.frame.width, area.width)
        stage.screen.hostMenu?.finish(nil)
        XCTAssertEqual(picked, [nil])
    }

    private static let bar = """
    state bar = nil
    state center = 0
    state trailing = 0
    state trailingWidth = 0
    state blurEnabled = false
    state barLeading = 0
    HStack { Rect().fill(.accent).frame(width: 40, height: 40).onTap { emit("navigationBack") }.id("back") Text(bar == nil ? "" : bar.title).id("title") }.frame(height: 50)
    """
    private static let list = """
    import pages
    state picked = ""
    VStack(spacing: 0, alignment: .leading) {
        Rect().fill(.background).frame(width: 200, height: 60)
        for name in ["first", "second"] key name {
            Rect().fill(.accent).frame(width: 300, height: 44).onTap { pages.open(name) }.id(name)
        }
    }
    """
    private static let detail = "VStack { Rect().fill(\"#ff0000\").fillWidth().fillHeight().id(\"body\") }"

    private var window: LoomViewWindow!
    private var navigation: LoomNavigationHost!
    private var stage: DesktopStage!
    private var size = CGSize(width: 400, height: 600)

    override func setUp() {
        super.setUp()
        DesktopStage.install()
    }

    override func tearDown() {
        (Desktop.layers, Desktop.screen, Desktop.back, Desktop.stage) = ([], nil, nil, nil)
        LoomView.makeSurface = nil
        LoomHostMotion.now = { LoomHostClock.now }
        LoomHostMotion.onNeedsFrame = nil
        NavigationBarStyle.skinned = nil
        (window, navigation, stage) = (nil, nil, nil)
        super.tearDown()
    }

    private func start(_ root: Page) throws {
        let bar = try LoomCompiler.compile(Self.bar)
        NavigationBarStyle.skinned = { _, _ in bar }
        window = LoomViewWindow(size: size)
        navigation = LoomNavigationHost(root, window)
        navigation._frameRect = window.root.bounds
        navigation.view.autoresizingMask = [.width, .height]
        window.root.addSubview(navigation.view)
        navigation.viewDidAppear(false)
        stage = try DesktopStage(window, title: "Stage")
        stage.show()
        settle()
    }

    private func draw(after seconds: Double = 0) {
        Desktop.ahead += seconds
        frame(Float(size.width), Float(size.height), 1, LoomHostClock.now)
    }

    private func settle() {
        for _ in 0..<4 {
            _ = RunLoop.main.run(mode: .default, before: .distantPast)
            draw(after: 0.5)
        }
    }

    private func click(_ id: String, in view: LoomView) throws {
        let rect = view.rect(of: try XCTUnwrap(view.element(id: id), id))
        let p = view.convert(CGPoint(x: rect.midX, y: rect.midY), to: nil)
        for kind: UInt32 in 0...2 { mouse(kind, Float(p.x), Float(p.y), 0, 1, 0) }
        draw()
    }

    func testAPageAboveTakesAPressOnlyWhereItsOwnHitRuleSaysSo() throws {
        let full = "Rect().onTap { emit(\"tapped\") }.fillWidth().fillHeight().id(\"full\")"
        var heard: [String] = []
        func page(_ name: String, _ source: String) throws -> LoomView {
            let view = LoomView(document: try LoomCompiler.compile(source), context: LoomUIContext(theme: .light, localize: { $0 }), frame: CGRect(origin: .zero, size: size), trust: .app)
            view.onEmit = { _, _ in heard.append(name) }
            return view
        }
        let root = LoomHostView(frame: CGRect(origin: .zero, size: size)), rows = try page("rows", full), bar = try page("bar", "Rect().fillWidth().fillHeight().id(\"glass\")")
        root.addSubview(rows)
        root.addSubview(bar)
        try show(root)
        func answers(_ rule: () -> Void) throws -> [String] {
            heard = []
            rule()
            settle()
            try click("full", in: rows)
            return heard
        }
        XCTAssertEqual(try answers {}, [])
        XCTAssertEqual(try answers { bar.allowsHitTest = { $0.y < 10 } }, ["rows"])
        XCTAssertEqual(try answers { bar.allowsHitTest = { $0.y > 10 } }, [])
        XCTAssertEqual(try answers { (bar.allowsHitTest, bar.hitTestRegions) = (nil, []) }, ["rows"])
        XCTAssertEqual(try answers { (bar.hitTestRegions, bar.hostHitTest) = (nil, { _, _ in nil }) }, ["rows"])
        XCTAssertEqual(try answers { bar.hostHitTest = { $1() } }, [])
    }

    private func context(_ libraries: LoomLibraries) -> LoomUIContext {
        var context = LoomUIContext(theme: .light, localize: { $0 })
        context.libraries = libraries
        return context
    }

    private func startList() throws -> Page {
        let libraries = LoomLibraries.standard.merged(with: LoomLibraries())
        libraries.declare(LoomLibrary(name: "pages", summary: "Pages", functions: [LoomFunction("pages.open", ["name"], kind: .action, access: .app, summary: "Opens a page")]))
        let context = context(libraries)
        libraries.implementAction("pages.open") { [weak self] arguments, _ in
            guard let self, let page = try? LoomCompiler.compile(Self.detail) else { return }
            self.navigation.push(Page(arguments.first?.asString ?? "", page, context))
        }
        let root = Page("Chats", try LoomCompiler.compile(Self.list, libraries: libraries), context)
        try start(root)
        return root
    }

    func testAnElementOfAHostedViewIsTappedByItsName() throws {
        let root = try startList()
        let holder = try XCTUnwrap(Desktop.holder(of: "second"))
        XCTAssertTrue(holder === root.document.surface as? Screen)
        let p = try holder.tapPoint("second")
        for kind: UInt32 in 0...2 { mouse(kind, Float(p.x), Float(p.y), 0, 1, 0) }
        settle()
        XCTAssertEqual(navigation.controller.barTitle, "second")
        XCTAssertTrue(Desktop.holder(of: "nothing.has.this.name") === stage.screen)
    }

    func testTheSavedTreeHasTheElementsOfTheHostedViews() throws {
        let root = try startList()
        XCTAssertTrue(stage.embeddedScreens.contains { $0 === root.document.surface as? Screen })
        XCTAssertFalse(String(decoding: try stage.screen.elementTree(), as: UTF8.self).contains("\"second\""))
        XCTAssertTrue(String(decoding: try stage.screen.elementTree(with: stage.embeddedScreens), as: UTF8.self).contains("\"second\""))
    }

    private final class Card: LoomDocumentModalContent {
        let document: LoomView
        let chrome: Document
        var view: LoomPlatformView { document }
        var modalFrame = CGRect(x: 0, y: 0, width: 200, height: 120)
        var modalSize = CGSize(width: 200, height: 120)
        let modalTraits = LoomDocumentModal.Traits(), modalCornerRadius: CGFloat = 10, modalBackgroundColor: LoomColor? = nil

        init(_ document: LoomView, _ chrome: Document) {
            (self.document, self.chrome) = (document, chrome)
            document.frame = modalFrame
        }
        func modalChrome(bounds: CGSize) -> LoomDocumentModal.Chrome {
            .init(document: chrome, state: ["requested": LoomDocumentModal.requested(modalSize), "bw": .double(bounds.width), "bh": .double(bounds.height)], context: document.context)
        }
        func modalAttach(_ modal: LoomDocumentModal?, window: LoomHostWindow) {}
        func modalLoad() {}
        func modalWhenReady(_ ready: @escaping () -> Void) -> () -> Void { ready(); return {} }
        func modalWillAppear() {}
        func modalDidAppear(_ animated: Bool) {}
        func modalWillDisappear() {}
        func modalDidDisappear() {}
        func modalMeasure(_ size: CGSize) {}
        func modalLayout(_ frame: CGRect, duration: Double?, curve: String) { document.frame = frame }
        func modalDidResize(_ size: CGSize, animated: Bool) {}
        func modalPerform(_ action: String, _ arguments: [Value], in modal: LoomDocumentModal) -> LoomDocumentModal.KeyResult? {
            guard action == "askEscape" else { return nil }
            modal.dismiss()
            return .invoked
        }
        func modalFirstResponder() -> LoomFocusTarget? { document }
    }

    private static let chrome = """
    state requested = nil
    state bw = 0
    state bh = 0
    state moves = nil
    on present(steps, layer) { moves = ["done": "chrome", "chrome": ["duration": 0.2, "opacity": [0, 1]]] }
    on dismiss(kind, layer) { moves = ["done": "chrome", "chrome": ["duration": 0.2, "opacity": [1, 0]]] }
    ZStack {
        Rect().fill("#00000050").fillWidth().fillHeight().onTap { emit("background", x, y) }.id("dim")
        ZStack(alignment: .topLeading) {
            Spacer().frame(width: requested[0], height: requested[1]).id("modal.page")
            Media("modal:content").frame(width: requested[0], height: requested[1]).id("modal.content")
        }.id("modal.container")
    }.frame(width: bw, height: bh)
    """

    func testAModalCoversThePageTakesClicksAndClosesWithEscape() throws {
        let root = try startList()
        var picked = 0
        let button = LoomView(document: try LoomCompiler.compile("ZStack { Rect().frame(width: 100, height: 40).onTap { emit(\"ok\") }.id(\"ok\") }.fillWidth().fillHeight()"), context: root.document.context, trust: .app, rendersInitially: false)
        button.onEmit = { name, _ in if name == "ok" { picked += 1 } }
        let modal = LoomDocumentModal(content: Card(button, try LoomCompiler.compile(Self.chrome)), window: window)
        modal.show()
        settle()
        XCTAssertTrue(stage.screen.nestedScreens.contains { $0 === button.surface })
        try click("ok", in: button)
        XCTAssertEqual(picked, 1)
        try click("second", in: root.document)
        XCTAssertTrue(navigation.controller === root, "the page under the modal gets no clicks")
        XCTAssertTrue(stage.takesKey("escape", modifiers: 0))
        settle()
        XCTAssertFalse(stage.screen.nestedScreens.contains { $0 === button.surface })
        XCTAssertTrue(modal.isClosing)
        XCTAssertNil(button.window)
    }

    func testAMenuIsDrawnOverThePageAndPicksWithTheMouse() throws {
        let root = try startList()
        let rows = try LoomCompiler.compile("""
        state items = []
        state selected = -1
        state hovered = -1
        state scrolls = false
        VStack(spacing: 0) { for item, i in items { Rect().frame(width: 160, height: 28).onTap { emit("menuPick", i) }.id("menu.\\(i)") } }.frame(width: 160)
        """)
        let context = root.document.context
        var picked: [[Int]] = [], content: LoomView?, menu: LoomMenuPresenter?, now = LoomHostMotion.now()
        root.document.onHostSecondaryPointer = { event, _ in
            menu = LoomMenuPresenter(entries: ["Reply", "Copy"].map { LoomMenuEntry(title: $0) }, style: .init(backdrop: .veil, dark: false, fill: .white)) { items in
                let view = LoomView(document: rows, context: context, initialState: ["items": items], trust: .app, rendersInitially: false)
                content = view
                return view
            }
            menu?.onPick = { picked.append($0) }
            menu?.show(event: event, from: root.document)
            return true
        }
        LoomHostMotion.now = { now }
        for (seconds, scale) in [(0.04, 0.58), (1, 1)] {
            mouse(1, 60, 200, 1, 1, 0)
            now += seconds
            settle()
            let view = try XCTUnwrap(content)
            XCTAssertTrue(stage.screen.nestedScreens.contains { $0 === view.surface })
            XCTAssertEqual((stage.screen.runtime.value(of: "views")?.asList ?? []).compactMap { $0.fields?["scaleX"]?.asDouble }.min() ?? 0, scale, accuracy: 0.01)
            let row = view.convert(view.rect(of: try XCTUnwrap(view.element(id: "menu.1"))), to: nil)
            for (kind, button) in [(1, 0), (0, 1)] as [(UInt32, UInt32)] { mouse(kind, Float(row.midX), Float(row.midY), button, 1, 0) }
            XCTAssertNil((view.surface as? Screen)?.painter.leftPress, "a press that stays on its row")
            try click("menu.1", in: view)
            XCTAssertEqual(picked, [[1]], "a row takes a click where it rests, also while the menu grows")
            now += 1
            settle()
            XCTAssertFalse(stage.screen.nestedScreens.contains { $0 === view.surface })
            picked = []
        }
    }

    func testEveryKeyReachesTheHandlersOfTheWindowWithItsModifiers() throws {
        _ = try startList()
        var seen: [String] = []
        let owner = NSObject()
        for (name, code) in [("w", UInt16(13)), ("tab", 48), ("escape", 53)] {
            LoomView.windowBridge.setKeyHandler(window, owner, code, .supreme, nil) { event in seen.append("\(name) \(event.eventModifiers.rawValue >> 17) \(event.characters ?? "-")"); return .invoked }
        }
        XCTAssertTrue(stage.takesKey("w", modifiers: 2))
        XCTAssertTrue(stage.takesKey("tab", modifiers: 1))
        XCTAssertTrue(stage.takesKey("escape", modifiers: 0))
        XCTAssertFalse(stage.takesKey("q", modifiers: 2))
        XCTAssertTrue(stage.takesKey("w", modifiers: 2 | 16))
        XCTAssertTrue(stage.takesKey("tab", modifiers: 2 | 16))
        XCTAssertEqual(seen, ["w 2 w", "tab 1 -", "escape 0 -", "w 8 w", "tab 2 -"], "Ctrl is Command off the Mac, except in Ctrl+Tab")
    }

    func testAClickOpensAPageThatSlidesInAndTheBarGoesBack() throws {
        let root = try startList()
        XCTAssertTrue(root.document.surface is Screen)
        try click("second", in: root.document)
        let next = try XCTUnwrap(navigation.controller as? Page)
        XCTAssertEqual(next.barTitle, "second")
        draw(after: 0.05)
        let x = try XCTUnwrap(next.page?.view.shownFrame.minX)
        XCTAssertGreaterThan(x, 0)
        XCTAssertLessThan(x, 400)
        XCTAssertTrue(stage.screen.nestedScreens.contains { $0 === next.document.surface })
        XCTAssertTrue(stage.screen.nestedScreens.contains { $0 === root.document.surface })
        settle()
        XCTAssertFalse(stage.screen.nestedScreens.contains { $0 === root.document.surface })
        XCTAssertEqual(root.events, ["shown", "hidden"])
        try click("back", in: try XCTUnwrap(next.navigationBarSurface))
        settle()
        XCTAssertTrue(navigation.controller === root)
        XCTAssertFalse(stage.screen.nestedScreens.contains { $0 === next.document.surface })
        XCTAssertEqual(next.events, ["shown", "hidden"])
    }

    func testTheCodeEditorTypesCompletesAndSearchesInItsWindow() throws {
        let page = Page("Code", try LoomCompiler.compile("Rect()"), context(.standard))
        try start(page)
        let editor = LoomCodeEditorView(frame: CGRect(origin: .zero, size: size))
        window.root.addSubview(editor)
        editor.setText("Text(\"a\")\n", language: .loom)
        var saves = 0
        editor.onSave = { saves += 1 }
        settle()
        func press(_ name: String, _ modifiers: UInt32 = 0) throws { key(0, UInt32(try XCTUnwrap(Screen.keys.firstIndex(of: name), name)), modifiers) }
        let screen = try XCTUnwrap(editor.view.surface as? Screen)
        var session: UInt32 = 0
        screen.onFieldSync = { field, _ in session = field?.session ?? 0 }
        func type(_ text: String) { for character in text { screen.edit(0, session: session, range: nil, text: String(character), selected: nil) } }
        for kind: UInt32 in 0...2 { mouse(kind, 200, 300, 0, 1, 0) }
        draw()
        XCTAssertTrue(screen.editing)
        type("VStac")
        XCTAssertEqual(editor.text, "Text(\"a\")\nVStac")
        try press("tab")
        XCTAssertTrue(editor.text.hasPrefix("Text(\"a\")\nVStack"), editor.text)
        try press("home", 18)
        try press("down")
        type("// ")
        XCTAssertTrue(editor.text.hasPrefix("Text(\"a\")\n// VStack"), editor.text)
        try press("z", 18)
        XCTAssertFalse(editor.text.contains("//"), editor.text)
        try press("s", 18)
        XCTAssertEqual(saves, 1)
        try press("f", 18)
        settle()
        type("text")
        XCTAssertEqual(editor.view.runtime.value(of: "found"), "1 of 1")
        try press("escape")
        settle()
        type("Rect")
        XCTAssertTrue(editor.text.hasPrefix("Rect(\"a\")"), editor.text)
    }

    func testEscapeAndASwipeGoBackAndAShortSwipeDoesNot() throws {
        let root = try startList()
        try click("first", in: root.document)
        settle()
        key(0, UInt32(try XCTUnwrap(Screen.keys.firstIndex(of: "escape"))), 0)
        settle()
        XCTAssertTrue(navigation.controller === root)

        try click("first", in: root.document)
        settle()
        let page = navigation.controller
        for dx in [5, 20, 20] as [Float] { scroll(200, 300, dx, 0, true); draw(after: 0.05) }
        draw(after: 0.3)
        _ = stage.endScroll(.ended)
        settle()
        XCTAssertTrue(navigation.controller === page)
        for dx in [5, 120, 120] as [Float] { scroll(200, 300, dx, 0, true); draw(after: 0.05) }
        _ = stage.endScroll(.ended)
        settle()
        XCTAssertTrue(navigation.controller === root)
    }

    func testAPressScalesTheWholeHostUntilItsActionRan() throws {
        _ = try startList()
        let source = "ZStack { Rect().fill(.accent).fillWidth().fillHeight() Media(\"slot\").frame(width: 20, height: 10) }.fillWidth().fillHeight().pressScale(0.5).onTap { emit(\"open\") }.id(\"avatar\")"
        let rest = CGRect(x: 100, y: 200, width: 40, height: 40), slot = Slot()
        let view = LoomView(document: try LoomCompiler.compile(source), context: context(.standard), frame: rest, media: { _, _ in slot }, trust: .app)
        slot.view.backgroundColor = LoomColor(red: 0, green: 0, blue: 0, alpha: 1)
        window.root.addSubview(view)
        settle()
        var scales: [CGFloat] = []
        view.onEmit = { [unowned view] _, _ in scales.append(view.pressScale) }
        let screen = try XCTUnwrap(view.surface as? Screen), corner = CGPoint(x: 102, y: 202)
        func press(_ kind: UInt32) { mouse(kind, Float(corner.x), Float(corner.y), 0, 1, 0) }
        func slotWidth() -> Value? { shown("fill").last { $0["fill"] == .string("#000000ff") }?["width"] }

        press(0)
        press(1)
        draw(after: 0.4)
        XCTAssertEqual(view.pressScale, 1, "a view scales its own element unless it is told otherwise")
        XCTAssertFalse(screen.painter.presses.isEmpty)
        press(2)
        settle()
        XCTAssertTrue(screen.painter.presses.isEmpty)

        view.scalesHostLayerOnPress = true
        press(1)
        draw(after: 0.05)
        XCTAssertGreaterThan(view.pressScale, 0.5)
        XCTAssertLessThan(view.pressScale, 1)
        draw(after: 0.4)
        XCTAssertEqual(view.shownFrame, CGRect(x: 110, y: 210, width: 20, height: 20))
        XCTAssertEqual(slotWidth(), .double(10), "what the view hosts shrinks with it")
        XCTAssertTrue(screen.painter.presses.isEmpty)
        press(2)
        settle()
        XCTAssertEqual(scales, [1, 0.5], "a click at the edge counts, and the view is still small when its action runs")
        XCTAssertEqual(view.shownFrame, rest)
        XCTAssertEqual(slotWidth(), .double(20))

        press(1)
        draw(after: 0.4)
        mouse(0, 10, 10, 1, 1, 0)
        draw(after: 0.4)
        XCTAssertEqual(view.shownFrame, rest, "the pointer left")
        mouse(2, 10, 10, 0, 1, 0)

        let allowed = LoomView.allowsPressScaling
        defer { LoomView.allowsPressScaling = allowed }
        LoomView.allowsPressScaling = false
        for host in [true, false] {
            view.scalesHostLayerOnPress = host
            press(1)
            draw(after: 0.4)
            XCTAssertEqual(view.pressScale, 1)
            XCTAssertTrue(screen.painter.presses.isEmpty)
            press(2)
        }
        XCTAssertEqual(scales, [1, 0.5, 1, 1])
    }

    func testASwipeLeavesThePageUnderAMenuOrAQuestionAlone() throws {
        let root = try startList()
        try click("first", in: root.document)
        settle()
        let page = try XCTUnwrap(navigation.controller as? Page), screen = try XCTUnwrap(page.document.surface as? Screen)
        func swipe() {
            for dx in [5, 120, 120] as [Float] { scroll(200, 300, dx, 0, true); draw(after: 0.05) }
            _ = stage.endScroll(.ended)
            settle()
        }
        XCTAssertTrue(screen.showMenu([.record(["title": .string("Copy")])]) { _ in })
        swipe()
        XCTAssertTrue(navigation.controller === page, "a menu of the document")
        stage.screen.hostMenu?.finish(nil)
        XCTAssertTrue(screen.confirm([.string("Delete?"), .string("It can't be undone.")]) { _ in })
        swipe()
        XCTAssertTrue(navigation.controller === page, "a question")
        stage.screen.confirmation?.finish(nil)
        swipe()
        XCTAssertTrue(navigation.controller === root)
    }

    private func shown(_ key: String) -> [LoomRecord] {
        guard case let .list(items)? = stage.screen.runtime.value(of: "views") else { return [] }
        return items.compactMap { item in
            guard case let .record(record) = item, record[key] != .string("") else { return nil }
            return record
        }
    }

    private func show(_ view: LoomHostView) throws {
        window = LoomViewWindow(size: size)
        window.root.addSubview(view)
        stage = try DesktopStage(window, title: "Loom")
        stage.show()
        settle()
    }

    private final class Zoom: LoomHostView {
        var takes = true, forwards = false, heard: [String] = []
        override func magnify(with event: LoomInputEvent) {
            heard.append(DesktopStageTests.text(event))
            if forwards { nextResponder?.magnify(with: event) } else if !takes { super.magnify(with: event) }
        }
    }

    private static func text(_ event: LoomInputEvent) -> String {
        "\(event.eventPhase.rawValue) \(event.magnification) at \(Int(event.locationInWindow.x)),\(Int(event.locationInWindow.y))"
    }

    private func pinch(from start: CGPoint, to end: CGPoint, _ last: Screen.Pinch = .ended) {
        stage.screen.pinch(start, by: 0, .began)
        stage.screen.pinch(end, by: 0.5, .changed)
        stage.screen.pinch(end, by: 0, last)
    }

    private func pinched() throws -> (outer: LoomView, inner: LoomView) {
        func view(_ name: String, _ frame: CGRect) throws -> LoomView {
            let source = #"VStack(spacing: 0) { Rect().frame(width: 200, height: 100).onMagnify { emit("\#(name)", magnification, ended, x, y, cancelled) }; Rect().frame(width: 200, height: 100) }"#
            return LoomView(document: try LoomCompiler.compile(source), context: context(.standard), frame: frame, trust: .app)
        }
        let outer = try view("outer", CGRect(x: 0, y: 0, width: 200, height: 200)), inner = try view("inner", CGRect(x: 0, y: 50, width: 200, height: 200))
        try show(outer)
        outer.addSubview(inner)
        draw()
        return (outer, inner)
    }

    func testAPinchReachesTheElementThenTheHostAndThenTheViewAround() throws {
        let (outer, inner) = try pinched()
        var heard: [String] = [], takes = true
        for view in [outer, inner] { view.onEmit = { name, arguments in heard.append(([name] + arguments.map(\.text)).joined(separator: " ")) } }
        inner.onHostMagnify = { heard.append("inner host " + Self.text($0)); return takes }
        outer.onHostMagnify = { heard.append("outer host " + Self.text($0)); return true }
        pinch(from: CGPoint(x: 20, y: 60), to: CGPoint(x: 30, y: 180))
        XCTAssertEqual(heard, ["inner 0 false 20 10 false", "inner 0.5 false 30 130 false", "inner 0 true 30 130 false"])
        heard = []
        pinch(from: CGPoint(x: 20, y: 160), to: CGPoint(x: 30, y: 60), .cancelled)
        XCTAssertEqual(heard, ["inner host 1 0.0 at 20,160", "inner host 4 0.5 at 30,60", "inner host 16 0.0 at 30,60"])
        (heard, takes) = ([], false)
        pinch(from: CGPoint(x: 20, y: 160), to: CGPoint(x: 30, y: 170))
        XCTAssertEqual(heard, ["1 0.0 at 20,160", "4 0.5 at 30,170", "8 0.0 at 30,170"].flatMap { ["inner host " + $0, "outer host " + $0] })
        heard = []
        inner.frame.origin.y = -60
        draw()
        pinch(from: CGPoint(x: 20, y: 70), to: CGPoint(x: 20, y: 80))
        XCTAssertEqual(heard, ["inner host 1 0.0 at 20,70", "outer 0 false 20 70 false", "inner host 4 0.5 at 20,80", "outer 0.5 false 20 80 false", "inner host 8 0.0 at 20,80", "outer 0 true 20 80 false"])
        stage.screen.pinch(CGPoint(x: 20, y: 70), by: 0.5, .changed)
        XCTAssertEqual(heard.count, 6)
    }

    func testAPinchOfARemovedViewIsCancelledOnceForItAndTheViewAround() throws {
        for (chosen, between) in [(false, false), (true, false), (false, true)] { try cancelByRemoving(chosen: chosen, between: between) }
    }

    private func cancelByRemoving(chosen: Bool, between: Bool) throws {
        let (outer, inner) = try pinched(), holder = LoomHostView(frame: outer.bounds)
        if between {
            inner.removeFromSuperview()
            outer.addSubview(holder)
            holder.addSubview(inner)
            draw()
        }
        if chosen { inner.nextResponder = outer }
        var heard: [String] = []
        inner.onHostMagnify = { heard.append("inner " + Self.text($0)); return false }
        outer.onHostMagnify = { heard.append("outer " + Self.text($0)); return true }
        stage.screen.pinch(CGPoint(x: 20, y: 160), by: 0, .began)
        XCTAssertEqual(heard.map { $0.prefix(7) }, ["inner 1", "outer 1"])
        heard = []
        (between ? holder : inner).removeFromSuperview()
        draw()
        XCTAssertEqual(heard.map { $0.prefix(8) }, ["inner 16", "outer 16"], "chosen \(chosen), between \(between)")
        stage.screen.pinch(CGPoint(x: 20, y: 160), by: 0.5, .changed)
        XCTAssertEqual(heard.count, 2)
    }

    func testARemovedViewThatTookThePinchIsTheOnlyOneToHearItsEnd() throws {
        let (outer, inner) = try pinched()
        var heard: [String] = []
        inner.onHostMagnify = { heard.append("inner " + Self.text($0)); return true }
        outer.onHostMagnify = { heard.append("outer " + Self.text($0)); return true }
        stage.screen.pinch(CGPoint(x: 20, y: 160), by: 0, .began)
        stage.screen.pinch(CGPoint(x: 20, y: 160), by: 0.5, .changed)
        XCTAssertEqual(heard.map { $0.prefix(7) }, ["inner 1", "inner 4"])
        heard = []
        inner.removeFromSuperview()
        draw()
        XCTAssertEqual(heard.map { $0.prefix(8) }, ["inner 16"])
    }

    func testARemovedHostViewThatTookThePinchKeepsItToItself() throws {
        let (outer, inner) = try pinched(), zoom = Zoom(frame: CGRect(x: 0, y: 100, width: 200, height: 100))
        inner.addSubview(zoom)
        draw()
        var heard: [String] = []
        for view in [outer, inner] { view.onHostMagnify = { heard.append(Self.text($0)); return true } }
        for last in [Screen.Pinch.ended, .cancelled] {
            inner.addSubview(zoom)
            draw()
            stage.screen.pinch(CGPoint(x: 20, y: 160), by: 0, .began)
            zoom.removeFromSuperview()
            stage.screen.pinch(CGPoint(x: 20, y: 170), by: 0.5, .changed)
            stage.screen.pinch(CGPoint(x: 20, y: 170), by: 0, last)
        }
        XCTAssertEqual(zoom.heard, ["1 0.0 at 20,160", "4 0.5 at 20,170", "8 0.0 at 20,170", "1 0.0 at 20,160", "4 0.5 at 20,170", "16 0.0 at 20,170"])
        XCTAssertEqual(heard, [])
    }

    func testAHostViewAroundThatTookThePinchHearsItsEndWhenTheViewInsideIsRemoved() throws {
        let (outer, inner) = try pinched(), zoom = Zoom(frame: outer.bounds)
        inner.removeFromSuperview()
        outer.addSubview(zoom)
        zoom.addSubview(inner)
        draw()
        var heard: [String] = []
        outer.onHostMagnify = { heard.append(Self.text($0)); return true }
        stage.screen.pinch(CGPoint(x: 20, y: 160), by: 0, .began)
        inner.removeFromSuperview()
        draw()
        XCTAssertEqual(zoom.heard.map { $0.prefix(2) }, ["1 ", "16"])
        XCTAssertEqual(heard, [])
    }

    func testAPinchAHostViewForwardsByItselfStillEndsForTheViewAround() throws {
        let (_, inner) = try pinched(), zoom = Zoom(frame: CGRect(x: 0, y: 100, width: 200, height: 100))
        inner.addSubview(zoom)
        draw()
        zoom.forwards = true
        var heard: [String] = []
        inner.onHostMagnify = { heard.append(Self.text($0)); return true }
        stage.screen.pinch(CGPoint(x: 20, y: 160), by: 0, .began)
        zoom.removeFromSuperview()
        stage.screen.pinch(CGPoint(x: 20, y: 170), by: 0, .ended)
        XCTAssertEqual(heard, ["1 0.0 at 20,160", "8 0.0 at 20,170"])
    }

    func testAPinchStartsAtTheHostViewUnderIt() throws {
        let (_, inner) = try pinched(), zoom = Zoom(frame: CGRect(x: 0, y: 100, width: 200, height: 100))
        inner.addSubview(zoom)
        draw()
        var heard: [String] = []
        inner.onHostMagnify = { heard.append(Self.text($0)); return true }
        let phases = ["1 0.0 at 20,160", "4 0.5 at 20,170", "8 0.0 at 20,170"]
        pinch(from: CGPoint(x: 20, y: 160), to: CGPoint(x: 20, y: 170))
        XCTAssertEqual(zoom.heard, phases)
        XCTAssertEqual(heard, [])
        zoom.takes = false
        pinch(from: CGPoint(x: 20, y: 160), to: CGPoint(x: 20, y: 170))
        XCTAssertEqual(zoom.heard, phases + phases)
        XCTAssertEqual(heard, phases)
        (zoom.heard, heard) = ([], [])
        stage.screen.pinch(CGPoint(x: 20, y: 160), by: 0, .began)
        zoom.removeFromSuperview()
        stage.screen.pinch(CGPoint(x: 20, y: 170), by: 0.5, .changed)
        stage.screen.pinch(CGPoint(x: 20, y: 170), by: 0, .ended)
        XCTAssertEqual(zoom.heard, phases)
        XCTAssertEqual(heard, phases)
    }

    func testAHostedViewKnowsWhichOfItsElementsAreShown() throws {
        let document = try LoomCompiler.compile(#"""
        state isHidden = false
        VStack(spacing: 0) {
            VStack { Text("note").id("note") }.frame(height: 20).hidden(isHidden)
            ScrollView { List(spacing: 0) { for i in range(0, 1000) key i { Rect().fillWidth().frame(height: 50).id("row" + str(i)) } } }.id("feed").fillWidth().fillHeight()
        }
        """#)
        let view = LoomView(document: document, context: context(.standard), frame: CGRect(origin: .zero, size: size), trust: .app)
        try show(view)
        let feed = try XCTUnwrap(view.scrollElement(id: "feed")), note = try XCTUnwrap(view.element(id: "note")), first = try XCTUnwrap(view.element(id: "row0"))
        XCTAssertTrue(view.isRendered(note) && view.isRendered(first))
        view.runtime.set("isHidden", .bool(true))
        view.scroll(feed, toOffset: 20000, animated: false)
        draw(after: 0.01)
        XCTAssertFalse(view.isRendered(note))
        XCTAssertNil(view.element(id: "row0"))
        XCTAssertTrue(view.isRendered(try XCTUnwrap(view.element(id: "row400"))))
    }

    func testAHostedViewHearsWhenTheUserScrollsAndGlides() throws {
        let document = try LoomCompiler.compile(#"Scroll { VStack { for i in range(40) key i { Rect().fillWidth().frame(height: 50) } } }.id("feed").fillWidth().fillHeight()"#)
        let view = LoomView(document: document, context: context(.standard), frame: CGRect(origin: .zero, size: size), trust: .app)
        try show(view)
        let feed = try XCTUnwrap(view.scrollElement(id: "feed"))
        var heard: [String] = []
        view.addLiveScrollObserver { heard.append($1 ? "started" : "ended \($0 === feed)") }
        view.onGlidePath = { _ in heard.append("glides") }
        for _ in 0..<3 { scroll(200, 300, 0, -20, true); draw(after: 0.01) }
        XCTAssertGreaterThan(feed.scrollOffset.y, 0)
        XCTAssertEqual(heard, ["started"])
        XCTAssertTrue(view.isScrollTouched(feed))
        XCTAssertFalse(view.isGliding(feed))
        XCTAssertNil(view.animatedScrollOffset(of: feed))
        _ = stage.endScroll(.ended)
        _ = stage.screen.lift()
        XCTAssertFalse(view.isScrollTouched(feed))
        for _ in 0..<3 {
            XCTAssertTrue(stage.screen.glide(CGPoint(x: 200, y: 300), dx: 0, dy: -20))
            draw(after: 0.01)
        }
        XCTAssertTrue(view.isGliding(feed))
        XCTAssertEqual(view.animatedScrollOffset(of: feed), feed.scrollOffset.y)
        XCTAssertFalse(view.isScrollTouched(feed))
        let offset = feed.scrollOffset.y
        view.scrollByUser(feed, by: 30)
        XCTAssertEqual(feed.scrollOffset.y, offset + 30, accuracy: 0.5)
        XCTAssertFalse(view.isGliding(feed))
        XCTAssertEqual(heard, ["started", "glides", "ended true"])
    }

    func testAWheelTellsTheDocumentButNotTheHostThatItScrolls() throws {
        let document = try LoomCompiler.compile(#"""
        state phases = []
        on liveScroll(phase) { phases = phases + [phase] }
        Scroll { VStack { for i in range(40) key i { Rect().fillWidth().frame(height: 50) } } }.id("feed").fillWidth().fillHeight()
        """#)
        let view = LoomView(document: document, context: context(.standard), frame: CGRect(origin: .zero, size: size), trust: .app)
        try show(view)
        let feed = try XCTUnwrap(view.scrollElement(id: "feed"))
        var heard: [Bool] = []
        view.addLiveScrollObserver { heard.append($1) }
        func phases() -> [String] { view.runtime.value(of: "phases")?.asList?.compactMap(\.asString) ?? [] }
        for _ in 0..<2 { scroll(200, 300, 0, -40, false); draw(after: 0.01) }
        XCTAssertEqual(feed.scrollOffset.y, 80, accuracy: 0.5)
        XCTAssertEqual(phases(), ["began", "changed", "changed"])
        XCTAssertEqual(heard, [])
        XCTAssertFalse(view.isScrollTouched(feed))
        scroll(200, 300, 0, -20, true)
        XCTAssertEqual(phases(), ["began", "changed", "changed", "ended", "began", "changed"])
        XCTAssertEqual(heard, [true])
        XCTAssertTrue(view.isScrollTouched(feed))
        XCTAssertNil(view.animatedScrollOffset(of: feed))
        scroll(200, 300, 0, -40, false)
        XCTAssertEqual(heard, [true, false])
        XCTAssertFalse(view.isScrollTouched(feed))
    }

    private func startSpokenViews(_ names: [String]) throws -> [LoomView] {
        let views = try names.enumerated().map { index, name in
            LoomView(document: try LoomCompiler.compile("Rect().fillWidth().fillHeight().onTap { emit(\"tap\") }.accessibilityLabel(\"\(name)\").accessibility(role: \"button\")"),
                     context: context(.standard), frame: CGRect(x: 0, y: index * 40, width: 100, height: 30), trust: .app)
        }
        let root = LoomHostView(frame: CGRect(x: 0, y: 0, width: 200, height: 200))
        views.forEach(root.addSubview)
        try show(root)
        return views
    }

    private func spoken() -> [String] { stage.screen.accessNodes().filter { !$0.label.isEmpty }.map(\.label) }

    func testAViewInASlotFollowsTheAccessibilityRoleOfItsElement() throws {
        func read(_ role: String, onSlot: Bool, holds content: (LoomView) -> LoomHostView = { $0 }) throws -> [[String]] {
            let inner = LoomView(document: try LoomCompiler.compile("Text(\"amber leaf\")"), context: context(.standard), frame: CGRect(x: 0, y: 0, width: 80, height: 40), trust: .app)
            let slot = "Media(\"slot\").frame(width: 80, height: 40)", role = ".accessibility(role: \"\(role)\")", held = content(inner)
            let source = "VStack { VStack { \(onSlot ? slot + role : slot) }\(onSlot ? "" : role); Text(\"own\") }"
            try show(LoomView(document: try LoomCompiler.compile(source), context: context(.standard), frame: CGRect(x: 0, y: 0, width: 80, height: 80), media: { _, _ in LoomViewSlot(held) }, trust: .app))
            return [false, true].map { readsSensitive in stage.screen.accessNodes(readsSensitive: readsSensitive).map(\.label).filter { !$0.isEmpty } }
        }
        func boxed(_ view: LoomView) -> LoomHostView {
            let box = LoomHostView(frame: view.frame)
            box.addSubview(view)
            return box
        }
        for onSlot in [true, false] {
            XCTAssertEqual(try read("groupWithChildren", onSlot: onSlot), [["own", "amber leaf"], ["own", "amber leaf"]])
            XCTAssertEqual(try read("sensitive", onSlot: onSlot), [["own"], ["own", "amber leaf"]])
            XCTAssertEqual(try read("sensitive", onSlot: onSlot, holds: boxed), [["own"], ["own", "amber leaf"]])
            XCTAssertEqual(try read("none", onSlot: onSlot), [["own"], ["own"]])
        }
    }

    private func read(sensitive: Bool = false) -> [String] { stage.screen.accessNodes(readsSensitive: sensitive).map(\.label).filter { !$0.isEmpty } }

    private func document(_ source: String, _ slots: [String: LoomHostView] = [:], height: CGFloat = 40) throws -> LoomView {
        LoomView(document: try LoomCompiler.compile(source), context: context(.standard), frame: CGRect(x: 0, y: 0, width: 80, height: height),
                 media: { element, _ in slots[element.style.image].map { LoomViewSlot($0) } }, trust: .app)
    }

    func testNestedSlotsFollowTheRolesOfEveryElementAroundThem() throws {
        for (role, whileReading) in [("sensitive", ["top", "middle", "deep"]), ("none", ["top"])] {
            let deep = LoomHostView(frame: CGRect(x: 0, y: 0, width: 80, height: 20))
            deep.addSubview(try document("Text(\"deep\")"))
            let middle = try document("VStack { Text(\"middle\"); Media(\"deep\").frame(width: 80, height: 20) }", ["deep": deep])
            let top = try document("VStack { Text(\"top\"); VStack { Media(\"middle\").frame(width: 80, height: 40) }.accessibility(role: \"\(role)\") }", ["middle": middle], height: 100)
            try show(top)
            XCTAssertEqual(read(), ["top"])
            XCTAssertEqual(read(sensitive: true), whileReading)
        }
        let deep = try document("Text(\"deep\")")
        let middle = try document("VStack { Text(\"middle\"); Media(\"deep\").frame(width: 80, height: 20).accessibility(role: \"sensitive\") }", ["deep": deep])
        try show(try document("Media(\"middle\").frame(width: 80, height: 40)", ["middle": middle], height: 100))
        XCTAssertEqual(read(), ["middle"])
    }

    func testTheDocumentOfALayerFollowsTheRoleOfItsElement() throws {
        for (role, quiet, reading) in [("group", ["amber leaf"], ["amber leaf"]), ("sensitive", [], ["amber leaf"]), ("none", [], [])] {
            let host = LoomLayerHost(document: try LoomCompiler.compile("Text(\"amber leaf\")"), size: CGSize(width: 60, height: 40), trust: .app)
            let view = LoomView(document: try LoomCompiler.compile("VStack { Media(\"layer\").frame(width: 60, height: 40) }.accessibility(role: \"\(role == "group" ? "groupWithChildren" : role)\")"),
                                context: context(.standard), frame: CGRect(x: 0, y: 0, width: 80, height: 80), layers: { _ in Video(host.layer) }, trust: .app)
            try show(view)
            XCTAssertEqual(read(), quiet, role)
            XCTAssertEqual(read(sensitive: true), reading, role)
        }
    }

    private func layerHost(_ source: String) throws -> LoomLayerHost { LoomLayerHost(document: try LoomCompiler.compile(source), size: CGSize(width: 60, height: 20), trust: .app) }

    private func layerView(_ host: LoomLayerHost) -> LoomLayerView {
        let layer = LoomDocumentLayer()
        layer.anchorPoint = .zero
        layer.frame = CGRect(x: 0, y: 0, width: 60, height: 20)
        layer.host = host
        return LoomLayerView(layer)
    }

    func testAReleasedViewKeepsTheRoleOfItsSlotUntilItLeaves() throws {
        for (role, reading) in [("sensitive", ["own", "amber leaf"]), ("none", ["own"])] {
            let inner = try document("Text(\"amber leaf\")"), root = LoomHostView(frame: CGRect(x: 0, y: 0, width: 100, height: 200))
            let outer = try document("state wide = false\nVStack { VStack { Media(\"slot\").frame(width: 80, height: 40).id(\"slot\") }.accessibility(role: \"\(role)\"); Text(\"own\").padding(wide ? 4 : 0) }", ["slot": inner], height: 100)
            root.addSubview(outer)
            try show(root)
            XCTAssertIdentical(outer.releaseNative(for: try XCTUnwrap(outer.element(id: "slot"))), inner)
            XCTAssertIdentical(inner.superview, outer)
            XCTAssertEqual(read(), ["own"], role)
            outer.runtime.set("wide", .bool(true))
            settle()
            XCTAssertEqual(read(), ["own"], role)
            XCTAssertEqual(Set(read(sensitive: true)), Set(reading), role)
            root.addSubview(inner)
            settle()
            XCTAssertEqual(Set(read()), ["own", "amber leaf"], role)
        }
    }

    func testADocumentInALayerInsideAnotherOneFollowsTheRolesAroundBoth() throws {
        for (role, quiet, reading) in [("groupWithChildren", ["middle", "deep"], ["middle", "deep"]), ("sensitive", [], ["middle", "deep"]), ("none", [], [])] as [(String, Set<String>, Set<String>)] {
            let deep = LoomHostView(frame: CGRect(x: 0, y: 0, width: 60, height: 20)), middle = try layerHost("Text(\"middle\")")
            let held = layerView(try layerHost("Text(\"deep\")"))
            deep.layer?.addSublayer(held.hosted)
            middle.view.addSubview(deep)
            try show(try document("VStack { Media(\"slot\").frame(width: 80, height: 40).accessibility(role: \"\(role)\") }", ["slot": layerView(middle)]))
            XCTAssertEqual(Set(read()), quiet, role)
            XCTAssertEqual(Set(read(sensitive: true)), reading, role)
        }
    }

    func testAViewAddedToASensitiveDocumentIsOnlyReadToAScreenReader() throws {
        for (role, quiet) in [("sensitive", []), ("groupWithChildren", ["added", "page"])] as [(String, Set<String>)] {
            let page = try document("VStack { Text(\"page\") }.accessibility(role: \"\(role)\")")
            page.addSubview(try document("Text(\"added\")"))
            try show(page)
            XCTAssertEqual(Set(read()), quiet, role)
            XCTAssertEqual(Set(read(sensitive: true)), ["added", "page"], role)
        }
    }

    func testNothingInsideAViewHiddenFromAccessibilityIsRead() throws {
        for isLayer in [false, true] {
            let page = try document("Text(\"page\")"), inner = try document("Text(\"inner\")")
            page.addSubview(isLayer ? layerView(try layerHost("Text(\"inner\")")) : inner)
            try show(page)
            XCTAssertEqual(Set(read()), ["page", "inner"])
            page.hideFromAccessibility()
            settle()
            XCTAssertEqual(read(), [])
            XCTAssertEqual(read(sensitive: true), [])
        }
        let shown = try document("Text(\"page\")"), kept = try document("Text(\"kept\")")
        shown.addSubview(layerView(try layerHost("Text(\"inner\")")))
        shown.addSubview(kept)
        try show(shown)
        shown.hostAccessibilityChildren = { _ in [kept] }
        XCTAssertEqual(read(), ["kept"])
        shown.isAccessibilityHidden = true
        settle()
        XCTAssertEqual(read(), ["kept"])
        let page = try document("Text(\"page\")"), inner = try document("Text(\"inner\")"), root = LoomHostView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        root.addSubview(page)
        page.addSubview(inner)
        page.hideFromAccessibility()
        inner.hostAccessibilityParent = { _ in root }
        try show(root)
        XCTAssertEqual(read(), ["inner"])
    }

    func testTheEndOfWorkInASensitiveSlotIsOnlyToldToAScreenReader() throws {
        func words(_ role: String, readsSensitive: Bool) throws -> [String] {
            let inner = try document("state busy = true\nVStack { Text(\"amber leaf\") }.busy(busy)")
            try show(try document("VStack { Media(\"slot\").frame(width: 80, height: 40) }.accessibility(role: \"\(role)\")", ["slot": inner]))
            return (0..<4).flatMap { step -> [String] in
                if step == 2 { inner.runtime.set("busy", .bool(false)); settle() }
                return stage.screen.busyNodes(at: 100 + Double(step), frame: UInt32(step + 1), readsSensitive: readsSensitive).nodes.map(\.label)
            }
        }
        for (role, readsSensitive, isTold) in [("groupWithChildren", false, true), ("sensitive", true, true), ("sensitive", false, false), ("none", true, false)] {
            XCTAssertEqual(try words(role, readsSensitive: readsSensitive).contains("Done"), isTold, role)
        }
    }

    func testAViewThatMovesOutOfASensitiveSlotIsReadAgain() throws {
        let inner = try document("Text(\"amber leaf\")"), root = LoomHostView(frame: CGRect(x: 0, y: 0, width: 100, height: 200))
        let outer = try document("VStack { Media(\"slot\").frame(width: 80, height: 40).accessibility(role: \"sensitive\") }", ["slot": inner])
        root.addSubview(outer)
        try show(root)
        XCTAssertEqual(read(), [])
        inner.removeFromSuperview()
        root.addSubview(inner)
        settle()
        XCTAssertEqual(read(), ["amber leaf"])
        inner.removeFromSuperview()
        outer.media = { _, _ in LoomViewSlot(inner) }
        settle()
        XCTAssertEqual(read(), [])
    }

    func testMembersUnderACoverAreSilentUntilItGoes() throws {
        let views = try Dictionary(uniqueKeysWithValues: ["history", "composer", "cover"].map { ($0, try document("Text(\"\($0)\")") as LoomHostView) })
        let page = try document("""
        state covered = false
        ZStack(alignment: .topLeading) {
            for id in ["history", "composer"] key id { Media(id).frame(width: 80, height: 40).accessibility(role: covered ? "none" : "").id(id) }
            if covered { Media("cover").frame(width: 80, height: 40).id("cover") }
        }
        """, views, height: 100)
        try show(page)
        for (covered, heard) in [(false, ["history", "composer"]), (true, ["cover"]), (false, ["history", "composer"])] {
            page.runtime.set("covered", .bool(covered))
            settle()
            XCTAssertEqual(read(), heard)
            XCTAssertEqual(read(sensitive: true), heard)
        }
    }

    func testADocumentIsReadWithTheAccessibilityParentOfItsHost() throws {
        let views = try startSpokenViews(["page", "footer", "block", "rows"])
        XCTAssertEqual(spoken(), ["page", "footer", "block", "rows"])
        views[2].hostAccessibilityParent = { _ in views[0] }
        views[3].hostAccessibilityParent = { [weak page = views[0]] fallback in page ?? fallback() }
        XCTAssertEqual(spoken(), ["page", "block", "rows", "footer"])
        views[2].hostAccessibilityParent = { fallback in fallback() }
        XCTAssertEqual(spoken(), ["page", "rows", "footer", "block"])
        views[2].hostAccessibilityParent = { _ in nil }
        XCTAssertEqual(spoken(), ["page", "rows", "footer"])
    }

    func testADocumentWithoutAnAccessibilityHitHasNoPlaceUnderThePointer() throws {
        let views = try startSpokenViews(["page", "cover"])
        func frames() -> [CGRect] { stage.screen.accessNodes().filter { !$0.label.isEmpty }.map(\.frame) }
        let placed = [CGRect(x: 0, y: 0, width: 100, height: 30), CGRect(x: 0, y: 40, width: 100, height: 30)]
        XCTAssertEqual(frames(), placed)
        var asked: [CGPoint] = []
        views[1].hostAccessibilityHitTest = { point, fallback in asked.append(point); return fallback() }
        XCTAssertEqual(frames(), placed)
        XCTAssertEqual(asked, [window.convertPoint(toScreen: CGPoint(x: 50, y: 55))])
        views[1].hostAccessibilityHitTest = { _, _ in nil }
        XCTAssertEqual(frames(), [placed[0], .zero])
        XCTAssertEqual(spoken(), ["page", "cover"])
    }

    private final class SpokenRow {
        var read = LoomHostAccessibility()
        init(_ label: String, frame: CGRect? = nil, children: [Any] = []) { (read.role, read.label, read.screenFrame, read.children) = ("group", label, frame, children) }
    }

    private func readSpokenRows() {
        let before = LoomView.readHostAccessibility
        addTeardownBlock { LoomView.readHostAccessibility = before }
        LoomView.readHostAccessibility = { ($0 as? SpokenRow)?.read }
    }

    private func perform(_ action: Access.Action, on label: String, value: Double = 0) throws {
        let screen = stage.screen, nodes = screen.accessNodes(), node = try XCTUnwrap(nodes.first { $0.label == label })
        screen.described = Dictionary(nodes.map { (Screen.Described(id: $0.id, part: $0.part), $0) }, uniquingKeysWith: { first, _ in first })
        XCTAssertEqual(screen.described.count, nodes.count)
        screen.perform(node.id, part: node.part, action: action.rawValue, value: value, text: "")
    }

    func testAHostedListGivesItsRowsToTheScreenReaderInPlaceOfItsDocument() throws {
        readSpokenRows()
        let views = try startSpokenViews(["page", "history", "footer"]), extra = LoomHostView(frame: CGRect(x: 0, y: 0, width: 50, height: 10))
        let drawn = LoomView(document: try LoomCompiler.compile("Text(\"drawn\")"), context: context(.standard), frame: CGRect(x: 0, y: 0, width: 50, height: 10), trust: .app)
        let button = LoomView(document: try LoomCompiler.compile("Text(\"button\")"), context: context(.standard), frame: CGRect(x: 0, y: 0, width: 50, height: 10), trust: .app)
        views[1].addSubview(drawn)
        views[1].addSubview(extra)
        extra.addSubview(button)
        settle()
        XCTAssertEqual(spoken(), ["page", "history", "drawn", "button", "footer"])
        window.origin = CGPoint(x: 1000, y: 500)
        var heard: [String] = []
        let link = SpokenRow("link"), first = SpokenRow("Ann, hello", frame: CGRect(x: 1000, y: 545, width: 100, height: 10), children: [link]), second = SpokenRow("Bob, hi", frame: CGRect(x: 1000, y: 700, width: 100, height: 10))
        first.read.value = "10:15"
        first.read.isSelected = true
        first.read.press = { heard.append("press"); return true }
        first.read.showMenu = { heard.append("menu"); return true }
        first.read.adjust = { heard.append($0 ? "up" : "down"); return true }
        first.read.actions = [("Reply", { heard.append("reply"); return true }), ("Forward", { heard.append("forward"); return true })]
        second.read.isEnabled = false
        second.read.press = { heard.append("wrong"); return true }
        second.read.reveal = { heard.append("reveal"); return true }
        var isEnabled = true
        views[1].hostedAccessibilityList = LoomHostedAccessibilityList(isEnabled: { isEnabled }, rows: { [first, second] }, supplementaryViews: { [extra] })
        XCTAssertEqual(spoken(), ["page", "Ann, hello", "link", "Bob, hi", "button", "footer"])
        let nodes = stage.screen.accessNodes(), row = try XCTUnwrap(nodes.first { $0.label == "Ann, hello" }), far = try XCTUnwrap(nodes.first { $0.label == "Bob, hi" })
        XCTAssertEqual(row.frame, CGRect(x: 0, y: 45, width: 100, height: 10))
        XCTAssertEqual([row.value] + row.names, ["10:15", "Reply", "Forward"])
        XCTAssertEqual(row.selected, true)
        XCTAssertEqual(row.allowed, [.press, .menu, .adjust])
        XCTAssertEqual(far.frame, .zero)
        XCTAssertFalse(far.enabled)
        XCTAssertEqual(far.allowed, .reveal)
        for action in [Access.Action.press, .menu, .increment, .decrement] { try perform(action, on: "Ann, hello") }
        try perform(.named, on: "Ann, hello", value: 1)
        try perform(.named, on: "Ann, hello", value: 2)
        try perform(.press, on: "Bob, hi")
        try perform(.reveal, on: "Bob, hi")
        XCTAssertEqual(heard, ["press", "menu", "up", "down", "forward", "reveal"])
        isEnabled = false
        XCTAssertEqual(spoken(), ["page", "history", "drawn", "button", "footer"])
    }

    func testAHostedViewSpeaksForItselfAndChoosesWhatIsReadInside() throws {
        readSpokenRows()
        let views = try startSpokenViews(["page", "preview", "footer"])
        let inner = LoomView(document: try LoomCompiler.compile("Text(\"inner\")"), context: context(.standard), frame: CGRect(x: 0, y: 0, width: 50, height: 10), trust: .app)
        views[1].addSubview(inner)
        settle()
        var isElement = true, heard: [String] = []
        views[1].hostAccessibilityIsElement = { isElement }
        views[1].setAccessibilityLabel("Ann, hello")
        views[1].setAccessibilityHelp("Message")
        views[1].accessibility.role = "button"
        views[1].accessibility.press = { heard.append("press"); return true }
        views[1].accessibility.showMenu = { heard.append("menu"); return true }
        XCTAssertEqual(spoken(), ["page", "Ann, hello", "preview", "inner", "footer"])
        let node = try XCTUnwrap(stage.screen.accessNodes().first { $0.label == "Ann, hello" })
        XCTAssertEqual(node.role, .button)
        XCTAssertEqual(node.help, "Message")
        XCTAssertEqual(node.frame, CGRect(x: 0, y: 40, width: 100, height: 30))
        try perform(.press, on: "Ann, hello")
        try perform(.menu, on: "Ann, hello")
        XCTAssertEqual(heard, ["press", "menu"])
        views[1].hostAccessibilityChildren = { _ in [] }
        XCTAssertEqual(spoken(), ["page", "Ann, hello", "footer"])
        views[1].hostAccessibilityChildren = { [link = SpokenRow("link")] defaults in [link] + (defaults() ?? []) + [inner] }
        XCTAssertEqual(spoken(), ["page", "Ann, hello", "link", "preview", "inner", "footer"])
        isElement = false
        views[1].hostAccessibilityChildren = { _ in nil }
        XCTAssertEqual(spoken(), ["page", "footer"])
        views[1].hostAccessibilityChildren = nil
        views[1].hideFromAccessibility()
        settle()
        XCTAssertEqual(spoken(), ["page", "footer"])
    }

    func testThePageIsReadAfterItsNavigationBar() throws {
        let page = Page("Night", try LoomCompiler.compile("VStack { Text(\"Hello\") }"), context(.standard))
        try start(page)
        let content = try XCTUnwrap(page.document.superview), bar = try XCTUnwrap(page.navigationBarSurface)
        let drawn = content.subviews.map(ObjectIdentifier.init)
        XCTAssertGreaterThan(try XCTUnwrap(drawn.firstIndex(of: ObjectIdentifier(bar))), try XCTUnwrap(drawn.firstIndex(of: ObjectIdentifier(page.document))))
        let read = spoken()
        XCTAssertLessThan(try XCTUnwrap(read.firstIndex(of: "Night"), "\(read)"), try XCTUnwrap(read.firstIndex(of: "Hello"), "\(read)"))
    }

    func testAHostedRowKeepsItsPlaceForTheScreenReader() throws {
        readSpokenRows()
        let view = try XCTUnwrap(startSpokenViews(["page"]).first), first = SpokenRow("Ann"), second = SpokenRow("Bob")
        var rows = [first, second]
        view.hostedAccessibilityList = LoomHostedAccessibilityList(rows: { rows })
        func ids() -> [String: UInt64] { Dictionary(uniqueKeysWithValues: stage.screen.accessNodes().map { ($0.label, $0.id) }) }
        let start = ids()
        XCTAssertEqual(Set(start.values).count, 2)
        first.read.label = "Ann, edited"
        rows = [SpokenRow("new"), first, second]
        let moved = ids()
        XCTAssertEqual([moved["Ann, edited"], moved["Bob"]], [start["Ann"], start["Bob"]])
        XCTAssertFalse(start.values.contains(try XCTUnwrap(moved["new"])))
        rows = [SpokenRow("Photo"), SpokenRow("Photo"), SpokenRow("Photo")]
        let made = stage.screen.accessNodes().map(\.id)
        XCTAssertEqual(Set(made).count, 3)
        rows = [rows[1], rows[2], SpokenRow("Photo")]
        let next = stage.screen.accessNodes().map(\.id)
        XCTAssertEqual(Array(next.prefix(2)), Array(made.suffix(2)))
        XCTAssertFalse(made.contains(next[2]))
        var seen = Set(made)
        view.hostedAccessibilityList = LoomHostedAccessibilityList(rows: { [SpokenRow("Photo")] })
        for _ in 0..<2000 { XCTAssertTrue(seen.insert(try XCTUnwrap(stage.screen.accessNodes().first?.id)).inserted) }
    }

    func testAnActionOnAHostedRowThatIsGoneDoesNothingAndTheRowIsLetGo() throws {
        readSpokenRows()
        let view = try XCTUnwrap(startSpokenViews(["page"]).first)
        var heard: [String] = [], row: SpokenRow? = SpokenRow("Ann"), rows = [row].compactMap { $0 }
        weak var held = row
        row?.read.press = { heard.append("press"); return true }
        view.hostedAccessibilityList = LoomHostedAccessibilityList(rows: { rows })
        try perform(.press, on: "Ann")
        let node = try XCTUnwrap(stage.screen.accessNodes().first)
        rows = []
        stage.screen.perform(node.id, part: node.part, action: Access.Action.press.rawValue, value: 0, text: "")
        XCTAssertEqual(heard, ["press"])
        row = nil
        XCTAssertNotNil(held)
        stage.screen.described = [:]
        withExtendedLifetime(node) {}
        weak var gone: LoomView?
        func addAndRemove() throws {
            let other = LoomView(document: try LoomCompiler.compile("Text(\"other\")"), context: context(.standard), frame: CGRect(x: 0, y: 0, width: 50, height: 10), trust: .app)
            gone = other
            view.addSubview(other)
            let strong = SpokenRow("strong")
            strong.read.press = { [other] in other.isHidden }
            other.hostAccessibilityChildren = { [weak strong] _ in strong.map { [$0] } }
            settle()
            _ = stage.screen.accessNodes()
            other.removeFromSuperview()
            settle()
        }
        try addAndRemove()
        XCTAssertNil(gone)
    }

    func testAnActionRunsOnlyOnTheRowTheReaderWasShown() throws {
        readSpokenRows()
        let view = try XCTUnwrap(startSpokenViews(["page"]).first)
        var heard: [String] = []
        func row(_ name: String) -> SpokenRow {
            let row = SpokenRow("Photo")
            (row.read.press, row.read.actions) = ({ heard.append(name); return true }, [("Reply", { heard.append("reply " + name); return true })])
            return row
        }
        let one = row("1"), two = row("2"), three = row("3")
        var rows = [one, two]
        view.hostedAccessibilityList = LoomHostedAccessibilityList(rows: { rows })
        func show() -> [Access.Node] {
            let nodes = stage.screen.accessNodes()
            stage.screen.described = Dictionary(uniqueKeysWithValues: nodes.map { (Screen.Described(id: $0.id, part: $0.part), $0) })
            return nodes
        }
        func act(on node: Access.Node) {
            for action in [Access.Action.press, .named] { stage.screen.perform(node.id, part: node.part, action: action.rawValue, value: 0, text: "") }
        }
        let shown = show()
        rows = [two, three]
        act(on: shown[0])
        XCTAssertEqual(heard, [])
        act(on: shown[1])
        XCTAssertEqual(heard, ["2", "reply 2"])
        heard = []
        let next = show()
        act(on: shown[0])
        XCTAssertEqual(heard, [])
        act(on: next[1])
        XCTAssertEqual(heard, ["3", "reply 3"])
        heard = []
        rows = [row("4")]
        for node in next { act(on: node) }
        view.hostedAccessibilityList = LoomHostedAccessibilityList(rows: { [row("new")] })
        for node in show() { act(on: node) }
        XCTAssertEqual(heard, [])
    }

    func testAPressOnAViewThatIsGoneNeverRunsANewOne() throws {
        let root = LoomHostView(frame: CGRect(x: 0, y: 0, width: 200, height: 200))
        try show(root)
        let screen = stage.screen
        var heard: [Int] = [], seen: [UInt64] = []
        for index in 0..<40 {
            var view: LoomView? = try document("Rect()")
            view?.hostAccessibilityIsElement = { true }
            view?.accessibility.press = { heard.append(index); return true }
            view?.setAccessibilityLabel("Photo")
            try root.addSubview(XCTUnwrap(view))
            settle()
            let node = try XCTUnwrap(screen.accessNodes().first)
            XCTAssertEqual(screen.accessNodes().map(\.id), [node.id])
            screen.described = [Screen.Described(id: node.id, part: node.part): node]
            for id in seen { screen.perform(id, part: node.part, action: Access.Action.press.rawValue, value: 0, text: "") }
            XCTAssertEqual(heard, [])
            screen.perform(node.id, part: node.part, action: Access.Action.press.rawValue, value: 0, text: "")
            XCTAssertEqual(heard, [index])
            seen.append(node.id)
            heard = []
            screen.described = [:]
            view?.removeFromSuperview()
            view = nil
            settle()
        }
        XCTAssertEqual(Set(seen).count, 40)
    }

    func testANamedActionOnlyRunsWhileTheRowOffersTheSameOnes() throws {
        readSpokenRows()
        let view = try XCTUnwrap(startSpokenViews(["page"]).first), row = SpokenRow("Ann")
        var heard: [String] = []
        func offer(_ names: [String]) { row.read.actions = names.map { name in (name, { heard.append(name); return true }) } }
        view.hostedAccessibilityList = LoomHostedAccessibilityList(rows: { [row] })
        offer(["Reply", "Delete"])
        let node = try XCTUnwrap(stage.screen.accessNodes().first)
        stage.screen.described = [Screen.Described(id: node.id, part: node.part): node]
        func act() { stage.screen.perform(node.id, part: node.part, action: Access.Action.named.rawValue, value: 0, text: "") }
        act()
        XCTAssertEqual(heard, ["Reply"])
        offer(["Delete"])
        act()
        XCTAssertEqual(heard, ["Reply"])
    }

    func testACoveredRowHasNoPlace() throws {
        readSpokenRows()
        let view = try document("Rect()"), row = SpokenRow("under", frame: CGRect(x: 0, y: 0, width: 50, height: 20))
        view.hostedAccessibilityList = LoomHostedAccessibilityList(rows: { [row] })
        try show(view)
        XCTAssertEqual(stage.screen.accessNodes().map(\.frame.isEmpty), [false])
        view.hostAccessibilityHitTest = { _, _ in nil }
        XCTAssertEqual(stage.screen.accessNodes().map(\.frame.isEmpty), [true])
    }

    func testNothingInsideAnOuterSecureViewIsRead() throws {
        let outer = try document("Text(\"4321\")"), box = LoomHostView(frame: CGRect(x: 0, y: 0, width: 80, height: 40))
        outer.addSubview(box)
        box.addSubview(try document("Text(\"inner\")"))
        box.addSubview(layerView(try layerHost("Text(\"layer\")")))
        try show(outer)
        XCTAssertEqual(Set(read()), ["4321", "inner", "layer"])
        outer.accessibility.isSecure = true
        for readsSensitive in [false, true] { XCTAssertEqual(read(sensitive: readsSensitive), []) }
    }

    func testAPressArrivesAfterAFrameThatDescribesNothing() throws {
        readSpokenRows()
        let views = try startSpokenViews(["button", "history"]), row = SpokenRow("Ann")
        var heard: [String] = []
        views[0].onEmit = { name, _ in heard.append(name) }
        row.read.press = { heard.append("press"); return true }
        views[1].hostedAccessibilityList = LoomHostedAccessibilityList(rows: { [row] })
        let nodes = stage.screen.accessNodes()
        stage.screen.described = Dictionary(uniqueKeysWithValues: nodes.map { (Screen.Described(id: $0.id, part: $0.part), $0) })
        XCTAssertFalse(loom_access_active())
        for time in [0, 1] as [Double] {
            XCTAssertNil(stage.screen.describe(at: time))
            for node in nodes { stage.screen.perform(node.id, part: node.part, action: Access.Action.press.rawValue, value: 0, text: "") }
        }
        XCTAssertEqual(nodes.map(\.label), ["button", "Ann"])
        XCTAssertEqual(heard, ["tap", "press", "tap", "press"])
    }

    func testASensitiveRowOrViewIsOnlyReadToAScreenReaderAndASilentOneNever() throws {
        readSpokenRows()
        let view = try XCTUnwrap(startSpokenViews(["page"]).first), button = try document("Text(\"button\")")
        view.addSubview(button)
        settle()
        let word = SpokenRow("amber leaf", children: [SpokenRow("inner"), button]), other = SpokenRow("other")
        word.read.value = "river"
        view.hostedAccessibilityList = LoomHostedAccessibilityList(rows: { [word, other] })
        for (role, quiet, reading) in [("group", ["amber leaf", "inner", "button", "other"], ["amber leaf", "inner", "button", "other"]), ("sensitive", ["other"], ["amber leaf, river", "inner", "button", "other"]), ("none", ["other"], ["other"])] {
            word.read.role = role
            XCTAssertEqual(read(), quiet)
            XCTAssertEqual(read(sensitive: true), reading)
        }
        view.hostedAccessibilityList = nil
        view.hostAccessibilityIsElement = { true }
        view.setAccessibilityLabel("seed")
        for (role, quiet, reading) in [("group", ["seed", "page", "button"], ["seed", "page", "button"]), ("sensitive", [], ["seed", "page", "button"]), ("none", [], [])] {
            view.accessibility.role = role
            XCTAssertEqual(read(), quiet)
            XCTAssertEqual(read(sensitive: true), reading)
        }
        view.hostAccessibilityIsElement = nil
        view.accessibility.role = "sensitive"
        XCTAssertEqual(read(), [])
        view.hostAccessibilityChildren = { _ in [other] }
        XCTAssertEqual(read(), [])
    }

    func testNothingInsideASecureRowOrViewIsRead() throws {
        readSpokenRows()
        let view = try XCTUnwrap(startSpokenViews(["page"]).first), button = try document("Text(\"4321\")")
        view.addSubview(button)
        settle()
        let row = SpokenRow("Passcode", children: [SpokenRow("4321", children: [SpokenRow("4321")]), button])
        (row.read.isSecure, row.read.value, row.read.help) = (true, "4321", "Four digits")
        view.hostedAccessibilityList = LoomHostedAccessibilityList(rows: { [row] })
        for readsSensitive in [false, true] {
            XCTAssertEqual(stage.screen.accessNodes(readsSensitive: readsSensitive).map { [$0.label, $0.value, $0.help] }, [["Passcode", "", "Four digits"]])
        }
        view.hostedAccessibilityList = nil
        (view.accessibility.isSecure, view.accessibility.label, view.accessibility.value) = (true, "Passcode", "4321")
        for isElement in [true, false] {
            view.hostAccessibilityIsElement = { isElement }
            for readsSensitive in [false, true] {
                XCTAssertEqual(stage.screen.accessNodes(readsSensitive: readsSensitive).map { [$0.label, $0.value] }, isElement ? [["Passcode", ""]] : [])
            }
        }
        view.hostAccessibilityIsElement = nil
        XCTAssertEqual(read(sensitive: true), [])
        view.usesAppKitAccessibility = true
        settle()
        XCTAssertEqual(read(sensitive: true), [])
    }

    func testRowsInASensitiveSlotAreSilentUntilTheyMoveOut() throws {
        readSpokenRows()
        let row = SpokenRow("amber leaf"), inner = try document("Text(\"drawn\")"), root = LoomHostView(frame: CGRect(x: 0, y: 0, width: 100, height: 200))
        let other = try document("Text(\"other\")")
        inner.hostedAccessibilityList = LoomHostedAccessibilityList(rows: { [row] })
        for (role, reading) in [("sensitive", ["amber leaf"]), ("none", [])] {
            let outer = try document("VStack { VStack { Media(\"slot\").frame(width: 80, height: 40) }.accessibility(role: \"\(role)\") }", ["slot": inner])
            outer.hostAccessibilityChildren = { $0() }
            for view in root.subviews { view.removeFromSuperview() }
            root.addSubview(outer)
            root.addSubview(other)
            other.hostedAccessibilityList = nil
            try show(root)
            XCTAssertEqual(read(), ["other"])
            XCTAssertEqual(read(sensitive: true), reading + ["other"])
            other.hostedAccessibilityList = LoomHostedAccessibilityList(rows: { [row] })
            XCTAssertEqual(read(), ["amber leaf"])
        }
    }

    func testAHostThatFiltersWhatItsDocumentSaysIsReadOnce() throws {
        let view = try XCTUnwrap(startSpokenViews(["page"]).first), other = try document("Text(\"beside\")")
        view.addSubview(other)
        settle()
        view.hostAccessibilityChildren = { [weak view] defaults in (defaults() ?? []) + (defaults() ?? []) + (view?.subviews ?? []) }
        XCTAssertEqual(read(), ["page", "beside"])
        view.hostAccessibilityChildren = { [weak view] defaults in (view?.subviews ?? []) + (defaults() ?? []) }
        XCTAssertEqual(read(), ["beside", "page"])
        view.hostAccessibilityChildren = nil
        view.usesAppKitAccessibility = true
        view.hostAccessibilityIsElement = { true }
        view.setAccessibilityLabel("itself")
        settle()
        XCTAssertEqual(read(), ["itself", "beside"])
        view.setAccessibilityValue(NSAttributedString(string: "hello"))
        XCTAssertEqual(stage.screen.accessNodes().first?.value, "hello")
    }

    func testTheRowsOfAHostedListStaySilentInASecretField() throws {
        readSpokenRows()
        let view = try XCTUnwrap(startSpokenViews(["page"]).first), row = SpokenRow("Ann, hello")
        view.hostedAccessibilityList = LoomHostedAccessibilityList(rows: { [row] })
        XCTAssertEqual(spoken(), ["Ann, hello"])
        row.read.isSecure = true
        row.read.value = "1234"
        XCTAssertEqual(stage.screen.accessNodes().map { [$0.label, $0.value] }, [["Ann, hello", ""]])
        XCTAssertEqual(stage.screen.accessNodes().first?.role, .secret)
        view.setAccessibilitySubrole(.secureTextField)
        settle()
        XCTAssertEqual(spoken(), [])
        let inner = LoomView(document: try LoomCompiler.compile("Rect()"), context: context(.standard), frame: CGRect(x: 0, y: 0, width: 50, height: 10), trust: .app)
        view.addSubview(inner)
        for part in [view, inner] {
            part.hostAccessibilityIsElement = { true }
            part.setAccessibilityLabel(part === view ? "Password" : "label 1234")
            part.setAccessibilityValue("value 1234")
            part.setAccessibilityHelp("Your password")
        }
        view.hostedAccessibilityList = nil
        settle()
        XCTAssertEqual(stage.screen.accessNodes().map { [$0.label, $0.value, $0.help] }.filter { $0 != ["", "", ""] }, [["Password", "", "Your password"], ["page", "", ""]])
    }

    func testReadingAHundredRowsIsShort() throws {
        guard ProcessInfo.processInfo.environment["LOOM_BENCH"] != nil else { throw XCTSkip("only with LOOM_BENCH") }
        readSpokenRows()
        let view = try XCTUnwrap(startSpokenViews(["page"]).first)
        for count in [50, 100, 200, 400] {
            let root = LoomHostView(frame: CGRect(x: 0, y: 0, width: 200, height: 4000))
            for index in 0..<count {
                let row = try document("Text(\"\(index)\")", height: 10)
                row.frame.origin.y = CGFloat(index * 10)
                (row.hostAccessibilityIsElement, row.hostAccessibilityChildren) = ({ true }, { _ in [] })
                root.addSubview(row)
            }
            size = CGSize(width: 200, height: 4000)
            try show(root)
            let start = LoomHostMotion.now()
            for _ in 0..<20 { _ = stage.screen.accessNodes() }
            print("BENCH", count, "views", (LoomHostMotion.now() - start) * 50, "ms a tree")
        }
        try show(view)
        for count in [0, 100, 300] {
            let rows = (0..<count).map { SpokenRow("Ann, message \($0)") }
            view.hostedAccessibilityList = LoomHostedAccessibilityList(rows: { rows })
            let start = LoomHostMotion.now()
            for _ in 0..<100 { _ = stage.screen.accessNodes() }
            print("BENCH", count, "rows", (LoomHostMotion.now() - start) * 10, "ms a tree")
        }
    }

    #if LOOM_PLATFORM_SERVICES
    private final class PlatformRow: PlatformAccessibilityNode {
        var heard: [PlatformAccessibilityCommand] = []
        var role: PlatformAccessibilityRole { .group }
        var label: String? { "Ann, hello" }
        var value: Any? { "10:15" }
        var parent: Any? { nil }
        var screenFrame: CGRect { CGRect(x: 0, y: 5, width: 100, height: 20) }
        var commands: [PlatformAccessibilityCommand] { [.press, .showMenu, .reveal] }
        func perform(_ command: PlatformAccessibilityCommand) -> Bool { heard.append(command); return true }
    }

    func testAMessagePreviewIsReadOnce() throws {
        let before = LoomView.readHostAccessibility
        addTeardownBlock { LoomView.readHostAccessibility = before }
        Desktop.readPlatformRows()
        let nested = try document("Text(\"photo\")")
        let view = try document("VStack { Text(\"hello\"); Text(\"10:15\"); Button { Text(\"Open\") }.onTap { emit(\"open\") }; Text(spans: [[\"text\": \"see \"], [\"text\": \"site\", \"link\": \"https://example.com\"], [\"text\": \" and \"], [\"text\": \"more\", \"link\": \"https://example.org\"]]) }", height: 160)
        view.addSubview(nested)
        try show(view)
        XCTAssertEqual(read(), ["hello", "10:15", "Open", "see site and more", "site", "more", "photo"])
        let spoken = "Ann, hello, photo, see site and more"
        view.hostAccessibilityIsElement = { true }
        view.setAccessibilityLabel(spoken)
        view.hostAccessibilityChildren = { defaults in
            let accessibility = Platform.current.accessibility
            return defaults()?.filter { child in
                guard accessibility.role(of: child) == .staticText, let text = accessibility.spokenText(of: child), !text.isEmpty, spoken.contains(text) else { return true }
                return accessibility.children(of: child).contains { accessibility.role(of: $0) == .link }
            }
        }
        XCTAssertEqual(read(), [spoken, "10:15", "Open", "see site and more", "site", "more"])
    }

    func testARowOfThePlatformServicesIsReadAsItIs() throws {
        let before = LoomView.readHostAccessibility
        addTeardownBlock { LoomView.readHostAccessibility = before }
        Desktop.readPlatformRows()
        let view = try XCTUnwrap(startSpokenViews(["page"]).first), row = PlatformRow()
        view.hostedAccessibilityList = LoomHostedAccessibilityList(rows: { [row] })
        let node = try XCTUnwrap(stage.screen.accessNodes().first { $0.label == "Ann, hello" })
        XCTAssertEqual(node.value, "10:15")
        XCTAssertEqual(node.frame, CGRect(x: 0, y: 5, width: 100, height: 20))
        XCTAssertEqual(node.allowed, [.press, .menu, .reveal])
        for action in [Access.Action.press, .menu, .reveal, .increment] { try perform(action, on: "Ann, hello") }
        XCTAssertEqual(row.heard, [.press, .showMenu, .reveal])
    }
    #endif

    func testALayerDrawsItsPictureInsideItsClip() throws {
        let parent = SimpleLayer(frame: CGRect(x: 0, y: 0, width: 40, height: 40)), child = SimpleLayer(frame: CGRect(x: 30, y: 10, width: 20, height: 20))
        parent.masksToBounds = true
        parent.addSublayer(child)
        child.contents = LoomPixelImage.made(width: 2, height: 2, bytesPerRow: 8, pixels: [UInt8](repeating: 128, count: 16))
        child.opacity = 0.5
        let view = LoomLayerView(parent)
        view.frame = CGRect(x: 100, y: 200, width: 40, height: 40)
        try show(view)
        let drawn = shown("picture")
        XCTAssertEqual(drawn.count, 1)
        XCTAssertEqual(drawn.first?["x"], .double(130))
        XCTAssertEqual(drawn.first?["y"], .double(210))
        XCTAssertEqual(drawn.first?["clipWidth"], .double(10))
        XCTAssertEqual(drawn.first?["pictureWidth"], .double(20))
        XCTAssertEqual(drawn.first?["opacity"], .double(0.5))
        child.isHidden = true
        draw()
        XCTAssertTrue(shown("picture").isEmpty)
    }

    func testAPictureMaskIsDrawnInTheFillOfItsLayer() throws {
        let layer = SimpleLayer(frame: CGRect(x: 0, y: 0, width: 40, height: 40)), mask = SimpleLayer(frame: CGRect(x: 10, y: 10, width: 20, height: 20))
        layer.backgroundColor = LoomColor(red: 1, green: 0, blue: 0, alpha: 1)
        layer.mask = mask
        mask.contents = LoomPixelImage.made(width: 2, height: 2, bytesPerRow: 8, pixels: [UInt8](repeating: 255, count: 16))
        try show(LoomLayerView(layer))
        let drawn = try XCTUnwrap(shown("picture").first)
        XCTAssertEqual(drawn["fill"], .string(""))
        XCTAssertNotEqual(drawn["tint"], .null)
        XCTAssertEqual(drawn["pictureX"], .double(10))
        XCTAssertEqual(drawn["pictureWidth"], .double(20))
    }

    func testADocumentWithARaisedContentLayerIsDrawnOverItsSubviews() throws {
        let view = LoomView(document: try LoomCompiler.compile("Rect()"), context: context(.standard), frame: CGRect(x: 0, y: 0, width: 80, height: 80), trust: .app), layer = SimpleLayer(frame: CGRect(x: 0, y: 0, width: 40, height: 40))
        layer.contents = LoomPixelImage.made(width: 2, height: 2, bytesPerRow: 8, pixels: [UInt8](repeating: 128, count: 16))
        view.addSubview(LoomLayerView(layer))
        try show(view)
        func order() -> [Bool] { shown("id").filter { $0["hosts"] == .bool(true) || $0["picture"] != .string("") }.map { $0["hosts"] == .bool(true) } }
        XCTAssertEqual(order(), [true, false])
        view.contentLayer.zPosition = 1
        draw()
        XCTAssertEqual(order(), [false, true])
    }

    func testAPartRaisedOverAHostedViewTakesThePressBeforeIt() throws {
        let source = "ZStack(alignment: .topLeading) { Media(\"slot\").frame(width: 80, height: 80); Rect().frame(width: 10, height: 80).offset(x: 40).dragThreshold(0).onDrag { emit(\"drag\", dx) }.aboveNatives() }.fillWidth().fillHeight()"
        let content = LoomView(document: try LoomCompiler.compile("Rect().fill(\"#0000ff\").fillWidth().fillHeight().onTap { emit(\"content\") }"), context: context(.standard), trust: .app)
        let view = LoomView(document: try LoomCompiler.compile(source), context: context(.standard), frame: CGRect(x: 0, y: 0, width: 80, height: 80), trust: .app)
        var heard: [String] = []
        content.onEmit = { name, _ in heard.append(name) }
        view.onEmit = { name, _ in heard.append(name) }
        view.media = { _, _ in LoomViewSlot(content) }
        try show(view)
        settle()
        for x in [Float(20), 45, 60] {
            mouse(0, x, 40, 0, 0, 0)
            mouse(1, x, 40, 0, 1, 0)
            mouse(0, x + 1, 40, 1, 0, 0)
            mouse(2, x + 1, 40, 0, 1, 0)
        }
        XCTAssertEqual(heard.filter { $0 == "content" }.count, 2)
        XCTAssertTrue(heard.contains("drag"))
        XCTAssertEqual([heard.first, heard.last], ["content", "content"])
    }

    private func showDrops(_ source: String, over hosted: String, _ inner: String = "Rect()") throws -> (view: LoomView, drag: (CGFloat, CGFloat) -> [String], drop: (CGFloat, CGFloat) -> [String], leave: () -> [String]) {
        var heard: [String] = []
        func load(_ name: String, _ source: String, _ media: LoomView?) throws -> LoomView {
            let view = LoomView(document: try LoomCompiler.compile(source), context: context(.standard), frame: CGRect(x: 0, y: 0, width: 80, height: 80), trust: .app)
            view.onEmit = { heard.append(([name, $0] + $1.map(\.text)).joined(separator: " ")) }
            view.media = { _, _ in media.map { LoomViewSlot($0) } }
            return view
        }
        let view = try load("page", source, try load("hosted", hosted, try load("inner", inner, nil)))
        try show(view)
        settle()
        let screen = stage.screen
        func hear(_ body: () -> Void) -> [String] {
            heard = []
            body()
            settle()
            return heard
        }
        func at(_ x: CGFloat, _ y: CGFloat, _ body: (CGPoint) -> Void) -> [String] {
            hear {
                if screen.files.isEmpty { screen.files = ["/tmp/a", "/tmp/b"] }
                body(CGPoint(x: x, y: y))
            }
        }
        return (view, { at($0, $1) { screen.dragFiles(to: $0) } }, { at($0, $1) { screen.dropFiles(at: $0) } }, { hear { screen.dragFiles(to: nil) } })
    }

    private static let dropTarget = ".fillWidth().fillHeight().onDropHover { emit(\"over\", hovering) }.onDrop { emit(\"drop\", files) }"

    func testARaisedDropTargetTakesFilesBeforeAHostedView() throws {
        let page = """
        state cards = false
        ZStack {
            Media("list").fillWidth().fillHeight()
            ZStack { if cards { Rect().frame(width: 40, height: 20).onDropHover { emit("card", hovering) }.onDrop { emit("drop", files) } } }
                .fillWidth().fillHeight().hitThrough().aboveNatives().onDropHover { emit("zone", hovering, count(files)); cards = hovering }
        }.fillWidth().fillHeight()
        """
        for hosted in ["Rect().fillWidth().fillHeight().onTap { emit(\"tap\") }", "Rect()" + Self.dropTarget, "Media(\"inner\").fillWidth().fillHeight()"] {
            let drops = try showDrops(page, over: hosted, "Rect().aboveNatives()" + Self.dropTarget)
            XCTAssertEqual(drops.drag(10, 10), ["page zone true 2"])
            XCTAssertEqual(drops.drag(40, 40), ["page card true"])
            XCTAssertEqual(drops.drag(10, 10), ["page card false"])
            XCTAssertEqual(drops.leave(), ["page zone false 2"])
            XCTAssertEqual(drops.drag(40, 40), ["page zone true 2"])
            XCTAssertEqual(drops.drop(40, 40), ["page card true", "page drop [/tmp/a, /tmp/b]", "page card false", "page zone false 2"])
            XCTAssertEqual(drops.leave(), [])
            if hosted.contains("onTap") {
                mouse(1, 40, 40, 0, 1, 0)
                mouse(2, 40, 40, 0, 1, 0)
                XCTAssertEqual(drops.leave(), [])
            }
        }
    }

    func testARaisedDropTargetCoversOnlyItsFrameAndOnlyWhileItTakesFiles() throws {
        let page = """
        state shown = true
        state off = false
        state kinds = "files"
        ZStack(alignment: .topLeading) {
            Media("field").fillWidth().fillHeight()
            if shown { Rect().frame(width: 80, height: 40).aboveNatives().dropKinds(kinds).disabled(off).onDropHover { emit("over", hovering) }.onDrop { emit("drop", files) } }
        }.fillWidth().fillHeight()
        """
        for hosted in ["Rect()" + Self.dropTarget, "Media(\"inner\").fillWidth().fillHeight()"] {
            let drops = try showDrops(page, over: hosted, "Rect()" + Self.dropTarget), field = hosted.hasPrefix("Media") ? "inner" : "hosted"
            XCTAssertEqual(drops.drag(40, 20), ["page over true"])
            XCTAssertEqual(drops.drag(40, 60), ["page over false", "\(field) over true"])
            XCTAssertEqual(drops.drag(40, 20), ["\(field) over false", "page over true"])
            XCTAssertEqual(drops.drop(40, 60), ["page over false", "\(field) over true", "\(field) drop [/tmp/a, /tmp/b]", "\(field) over false"])
            for (slot, value) in [("off", Value.bool(true)), ("kinds", .string("image,text")), ("shown", .bool(false))] {
                XCTAssertEqual(drops.drag(40, 20), ["page over true"], slot)
                let before = drops.view.runtime.value(of: slot)!
                drops.view.runtime.set(slot, value)
                settle()
                XCTAssertEqual(drops.drag(40, 20).filter { $0.hasPrefix(field) }, ["\(field) over true"], slot)
                XCTAssertEqual(drops.drop(40, 20), ["\(field) drop [/tmp/a, /tmp/b]", "\(field) over false"], slot)
                drops.view.runtime.set(slot, before)
                settle()
            }
        }
    }

    func testOnlyRaisedDropTargetsThatAreShownShieldAHostedView() throws {
        func page(_ parts: String) -> String { "ZStack(alignment: .topLeading) { Media(\"field\").fillWidth().fillHeight(); \(parts) }.fillWidth().fillHeight()" }
        func target(_ width: Int, _ height: Int, _ rest: String = "") -> String { "Rect().frame(width: \(width), height: \(height)).onDropHover { emit(\"over\", hovering) }.aboveNatives()\(rest)" }
        func takes(_ parts: String, _ x: CGFloat, _ y: CGFloat, _ prepare: (LoomView) -> Void = { _ in }) throws -> [String] {
            let drops = try showDrops(page(parts), over: "Rect()" + Self.dropTarget)
            prepare(drops.view)
            defer { _ = drops.leave() }
            return drops.drag(x, y)
        }
        XCTAssertEqual(try takes("ZStack { \(target(40, 40)) }.aboveNatives()", 20, 20), ["page over true"])
        XCTAssertEqual(try takes("ViewThatFits { ZStack(alignment: .topLeading) { \(target(40, 40)) }.frame(width: 120, height: 40); Rect().frame(width: 20, height: 20) }", 5, 5), ["hosted over true"])
        XCTAssertEqual(try takes("ViewThatFits { \(target(60, 40)); Rect().frame(width: 20, height: 20) }", 40, 20), ["page over true"])
        XCTAssertEqual(try takes(target(40, 40, ".hidden()"), 20, 20), ["hosted over true"])
        XCTAssertEqual(try takes("ZStack { \(target(40, 40)) }.hidden()", 20, 20), ["hosted over true"])
        let corners = target(10, 10) + "; " + target(10, 10, ".margin(leading: 50, top: 50)")
        XCTAssertEqual(try takes(corners, 55, 55), ["page over true"])
        XCTAssertEqual(try takes(corners, 30, 30), [])
        XCTAssertEqual(try takes(corners, 70, 70), ["hosted over true"])
        XCTAssertEqual(try takes(target(40, 10, ".rotation(90)"), 20, 20), ["page over true"])
        XCTAssertEqual(try takes(target(40, 10, ".rotation(90)"), 5, 5), ["hosted over true"])
        for list in ["ScrollView { List { \(target(80, 40)) } }", "ScrollView { \(target(80, 40)) }"] {
            XCTAssertEqual(try takes(list + ".fillWidth().fillHeight()", 20, 20), ["hosted over true"])
            XCTAssertEqual(try takes(list + ".fillWidth().fillHeight()", 20, 20) { ($0.aboveNativesInScrolls, $0.liftsContentOverMedia, $0.mediaFollowsScroll) = (true, true, true) }, ["page over true"])
        }
    }

    func testARaisedDropTargetTakesFilesBeforeAFieldUnderIt() throws {
        let field = "SearchField(\"Find\").fillWidth().onDrop { emit(\"field\") }", raised = "Rect()" + Self.dropTarget + ".aboveNatives()"
        for under in [field, "Media(\"list\").fillWidth().fillHeight()"] {
            let drops = try showDrops("ZStack { \(under); \(raised) }.fillWidth().fillHeight()", over: "ZStack { \(field) }.fillWidth().fillHeight()")
            XCTAssertEqual(drops.drop(40, 40), ["page over true", "page drop [/tmp/a, /tmp/b]", "page over false"])
        }
        let bare = try showDrops("ZStack { Media(\"list\").fillWidth().fillHeight() }.fillWidth().fillHeight()", over: "ZStack { \(field) }.fillWidth().fillHeight()")
        XCTAssertEqual(bare.drop(40, 40), ["hosted field"])
    }

    func testADropTargetThatIsNotRaisedGetsWhatTheHostedViewDoesNotTake() throws {
        let page = "ZStack { Media(\"canvas\").fillWidth().fillHeight() }" + Self.dropTarget
        let plain = try showDrops(page, over: "Rect().fillWidth().fillHeight().onTap { emit(\"tap\") }")
        XCTAssertEqual(plain.drop(40, 40), ["page over true", "page drop [/tmp/a, /tmp/b]", "page over false"])
        let taking = try showDrops(page, over: "Rect()" + Self.dropTarget)
        XCTAssertEqual(taking.drop(40, 40), ["hosted over true", "hosted drop [/tmp/a, /tmp/b]", "hosted over false"])
        let refusing = try showDrops(page, over: "ZStack(alignment: .topLeading) { Rect().frame(width: 20, height: 20).onDrop { emit(\"drop\") } }.fillWidth().fillHeight()")
        XCTAssertEqual(refusing.drop(60, 60), [])
        stage.screen.files = ["/tmp/a"]
        XCTAssertFalse(stage.screen.dropFiles(at: CGPoint(x: 60, y: 60)))
        XCTAssertTrue(stage.screen.files.isEmpty)
    }

    func testAViewThatDeclinesThePointerStillTakesFilesAsOnTheMac() throws {
        var heard: [String] = []
        let holder = LoomHostView(frame: CGRect(origin: .zero, size: size))
        for name in ["below", "cover"] {
            let view = LoomView(document: try LoomCompiler.compile("Rect()" + Self.dropTarget), context: context(.standard), frame: holder.bounds, trust: .app)
            view.onEmit = { event, _ in heard.append("\(name) \(event)") }
            if name == "cover" { view.hostHitTest = { _, _ in nil } }
            holder.addSubview(view)
        }
        try show(holder)
        let screen = stage.screen
        screen.files = ["/tmp/a"]
        XCTAssertTrue(screen.dropFiles(at: CGPoint(x: 40, y: 40)))
        settle()
        XCTAssertEqual(heard, ["cover over", "cover drop", "cover over"])
    }

    func testADropHandsOverTheBoardThatHoldsItsFilesUntilTheDragIsOver() throws {
        let board = Screen.dragBoard
        defer { Screen.dragBoard = board }
        var written: [[String]] = []
        Screen.dragBoard = ("drag", { written.append($0) })
        let page = "ZStack { Media(\"list\").fillWidth().fillHeight(); ZStack {}.fillWidth().fillHeight().aboveNatives().onDrop { emit(\"drop\", pasteboard) } }.fillWidth().fillHeight()"
        let drops = try showDrops(page, over: "Rect()" + Self.dropTarget)
        _ = drops.drag(10, 10)
        _ = drops.drag(20, 10)
        XCTAssertEqual(written, [["/tmp/a", "/tmp/b"]])
        _ = drops.leave()
        XCTAssertEqual(written, [["/tmp/a", "/tmp/b"], []])
        XCTAssertEqual(drops.drop(10, 10), ["page drop drag"])
        XCTAssertEqual(written, [["/tmp/a", "/tmp/b"], [], ["/tmp/a", "/tmp/b"], []])
        _ = drops.drag(10, 10)
        let other = try Screen(document: LoomCompiler.compile("Rect()"), title: "", size: size, state: [:])
        other.files = ["/tmp/c"]
        other.dragFiles(to: CGPoint(x: 10, y: 10))
        _ = drops.leave()
        XCTAssertEqual(written.last, ["/tmp/c"])
        let window = HostWindow(id: 77)
        window.screen = other
        window.ended()
        XCTAssertEqual(written.last, [])
    }

    #if LOOM_PLATFORM_SERVICES
    func testTheDragBoardOfThePlatformHoldsTheFiles() {
        let board = Desktop.dragBoard(named: "drop.test"), files = ["/tmp/a b", "/tmp/c\nd.png"]
        #if os(macOS)
        Platform.current.pasteboard(named: board.name).writeFileURLs(files.map { URL(fileURLWithPath: $0) })
        board.write([])
        XCTAssertEqual(Platform.current.pasteboard(named: board.name).filePaths, files)
        #else
        board.write(files)
        XCTAssertEqual(Platform.current.pasteboard(named: board.name).filePaths, files)
        XCTAssertEqual(Platform.current.pasteboard(named: board.name).string(forType: .fileURL), "file:///tmp/a%20b")
        board.write([])
        XCTAssertNil(Platform.current.pasteboard(named: board.name).filePaths)
        #endif
    }
    #endif

    func testRaisedPartsAreDrawnOverAHostedViewThatHasTheCornersOfItsPlace() throws {
        let drew = Desktop.drawsFrames
        defer { Desktop.drawsFrames = drew }
        Desktop.drawsFrames = true
        let source = """
        state title = true
        state corner = 20
        ZStack(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                if title { ZStack(alignment: .topLeading) { Rect().fill("#ff0000").frame(width: 80, height: 20).aboveNatives().zIndex(1) }.id("title") }
                Media("slot").id("slot").frame(width: 80, height: 80)
                Rect().fill("#00ff00").frame(width: 80, height: 10).margin(top: 70)
            }.frame(width: 80, height: 80).cornerRadius(corner, curve: "continuous").clip()
        }.fillWidth().fillHeight()
        """
        let content = LoomView(document: try LoomCompiler.compile("Rect().fill(\"#0000ff\").fillWidth().fillHeight()"), context: context(.standard), trust: .app)
        let view = LoomView(document: try LoomCompiler.compile(source), context: context(.standard), frame: CGRect(x: 0, y: 0, width: 80, height: 80), trust: .app)
        view.media = { _, _ in LoomViewSlot(content) }
        try show(view)
        XCTAssertEqual([content.cornerRadius, content.masksToBounds ? 1 : 0], [20, 1])
        let screen = stage.screen
        func colors() throws -> [[UInt8]] {
            draw()
            let root = try XCTUnwrap(screen.runtime.root)
            let image = try XCTUnwrap(screen.picture(of: root, scale: 1))
            return [(1, 1), (40, 10), (40, 40), (40, 75), (1, 78)].map { x, y in Array(image.pixels[(y * image.bytesPerRow + x * 4)...].prefix(4)) }
        }
        let paper: [UInt8] = [255, 255, 255, 255], red: [UInt8] = [0, 0, 255, 255], blue: [UInt8] = [255, 0, 0, 255]
        XCTAssertEqual(try colors(), [paper, red, blue, blue, paper])
        XCTAssertEqual(try colors(), [paper, red, blue, blue, paper])
        view.runtime.set("title", .bool(false))
        settle()
        XCTAssertEqual(try colors(), [paper, blue, blue, blue, paper])
        view.runtime.set("corner", .double(0))
        settle()
        XCTAssertEqual(content.cornerRadius, 0)
        XCTAssertEqual(try colors(), [blue, blue, blue, blue, blue])
    }

    func testADocumentIsDrawnOverAViewSunkUnderItAndItsLoweredPartsStayBelow() throws {
        let drew = Desktop.drawsFrames
        defer { Desktop.drawsFrames = drew }
        Desktop.drawsFrames = true
        let source = """
        ZStack(alignment: .topLeading) {
            ZStack { Rect().fill("#ffff00").frame(width: 80, height: 80) }.belowNatives()
            ZStack(alignment: .topLeading) {
                Rect().fill("#ff0000").frame(width: 80, height: 20).onTap { emit("header") }
                Media("sunk").frame(width: 60, height: 80)
                Media("field").frame(width: 80, height: 20).margin(top: 60)
                Rect().fill("#00ffff").frame(width: 20, height: 10).margin(top: 70).aboveNatives()
            }.frame(width: 80, height: 80).clip()
        }.fillWidth().fillHeight()
        """
        func page(_ ink: String, _ name: String) throws -> LoomView {
            LoomView(document: try LoomCompiler.compile("Rect().fill(\"\(ink)\").fillWidth().fillHeight().onTap { emit(\"\(name)\") }"), context: context(.standard), trust: .app)
        }
        let sunk = try page("#0000ff", "history"), field = try page("#00ff00", "field")
        let view = LoomView(document: try LoomCompiler.compile(source), context: context(.standard), frame: CGRect(x: 0, y: 0, width: 80, height: 80), trust: .app)
        var heard: [String] = []
        for each in [sunk, field, view] { each.onEmit = { name, _ in heard.append(name) } }
        view.media = { slot, _ in LoomViewSlot(slot.style.image == "sunk" ? sunk : field) }
        try show(view)
        func colors() throws -> [[UInt8]] {
            draw()
            let screen = stage.screen, root = try XCTUnwrap(screen.runtime.root)
            let image = try XCTUnwrap(screen.picture(of: root, scale: 1))
            return [(10, 10), (10, 40), (70, 40), (70, 65), (10, 75)].map { x, y in Array(image.pixels[(y * image.bytesPerRow + x * 4)...].prefix(3)) }
        }
        let red: [UInt8] = [0, 0, 255], blue: [UInt8] = [255, 0, 0], yellow: [UInt8] = [0, 255, 255], green: [UInt8] = [0, 255, 0], cyan: [UInt8] = [255, 255, 0]
        XCTAssertEqual(try colors(), [blue, blue, yellow, green, cyan])
        sunk.layer?.zPosition = -1
        for _ in 0 ..< 2 { XCTAssertEqual(try colors(), [red, blue, yellow, green, cyan]) }
        for y in [Float(10), 40, 65] {
            mouse(0, 40, y, 0, 0, 0)
            mouse(1, 40, y, 0, 1, 0)
            mouse(2, 40, y, 0, 1, 0)
        }
        XCTAssertEqual(heard, ["header", "history", "field"])
    }

    private final class Wash: LoomHostedArtwork {
        init() {
            super.init()
            (nativeContent as? SimpleLayer)?.backgroundColor = LoomColor(red: 0, green: 0, blue: 1, alpha: 1)
        }
    }

    private enum Hosting: CaseIterable { case view, layer }

    private func isBlue<Part: BinaryInteger>(_ color: some Collection<Part>) -> Bool {
        let parts = Array(color)
        return parts[0] > 220 && parts[1] < 80 && parts[2] < 60 && parts.dropFirst(3).allSatisfy { $0 == 255 }
    }

    private func blue(_ source: String, _ hosting: Hosting, at points: [(Int, Int)], after change: (LoomView) -> Void = { _ in }) throws -> [Bool] {
        let drew = Desktop.drawsFrames
        defer { Desktop.drawsFrames = drew }
        Desktop.drawsFrames = true
        let view = LoomView(document: try LoomCompiler.compile(source), context: context(.standard), frame: CGRect(x: 0, y: 0, width: 200, height: 200), trust: .app)
        let content = LoomView(document: try LoomCompiler.compile("Rect().fill(\"#0000ff\").fillWidth().fillHeight()"), context: context(.standard), trust: .app), wash = Wash()
        switch hosting {
        case .view: view.media = { _, _ in LoomViewSlot(content) }
        case .layer: view.hostedLayers = { $0.kind == .media ? wash : nil }
        }
        try show(view)
        change(view)
        settle()
        let root = try XCTUnwrap(stage.screen.runtime.root), image = try XCTUnwrap(stage.screen.picture(of: root, scale: 1))
        window.root.subviews.forEach { $0.removeFromSuperview() }
        return points.map { x, y in isBlue(image.pixels[(y * image.bytesPerRow + x * 4)...].prefix(4)) }
    }

    func testARoundedCardCutsTheCornersOfAHostedViewThatCoversOnlyItsTop() throws {
        let source = """
        ZStack(alignment: .topLeading) {
            VStack(spacing: 0, alignment: .leading) { Media("slot").id("slot").frame(width: 80, height: 50); Rect().fill("#00ff00").frame(width: 80, height: 30) }.frame(width: 80, height: 80).cornerRadius(20).clip()
        }.fillWidth().fillHeight()
        """
        for hosting in Hosting.allCases {
            XCTAssertEqual(try blue(source, hosting, at: [(1, 1), (78, 1), (40, 1), (1, 25), (1, 48), (78, 48), (40, 55)]), [false, false, true, true, true, true, false], "\(hosting)")
        }
    }

    func testEachCornerOfACardCutsAHostedViewByItsOwnRadius() throws {
        let source = """
        ZStack(alignment: .topLeading) {
            ZStack { Media("slot").id("slot").frame(width: 80, height: 80) }.frame(width: 80, height: 80).cornerRadius(topLeading: 30, topTrailing: 0, bottomLeading: 0, bottomTrailing: 12).clip()
        }.fillWidth().fillHeight()
        """
        for hosting in Hosting.allCases {
            XCTAssertEqual(try blue(source, hosting, at: [(5, 5), (12, 12), (78, 1), (1, 78), (78, 78), (74, 74)]), [false, true, true, true, false, true], "\(hosting)")
        }
    }

    func testAHostedViewIsCutByTwoRoundedCardsAtOnce() throws {
        let source = """
        ZStack(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                ZStack(alignment: .topLeading) { Media("slot").id("slot").frame(width: 100, height: 100) }.frame(width: 100, height: 60).cornerRadius(topLeading: 0, topTrailing: 0, bottomLeading: 20, bottomTrailing: 20).clip()
            }.frame(width: 80, height: 80).cornerRadius(20).clip()
        }.fillWidth().fillHeight()
        """
        for hosting in Hosting.allCases {
            XCTAssertEqual(try blue(source, hosting, at: [(1, 1), (78, 1), (1, 58), (78, 58), (40, 30), (40, 70)]), [false, false, false, true, true, false], "\(hosting)")
        }
    }

    func testARoundedListCutsAHostedViewAsItScrollsUnderTheEdge() throws {
        let source = """
        ZStack(alignment: .topLeading) {
            ScrollView(axis: .vertical) {
                VStack(spacing: 0, alignment: .leading) { Rect().fill("#00ff00").frame(width: 80, height: 30); Media("slot").id("slot").frame(width: 80, height: 50); Rect().fill("#00ff00").frame(width: 80, height: 100) }
            }.id("list").frame(width: 80, height: 80).cornerRadius(20).clip()
        }.fillWidth().fillHeight()
        """
        let points = [(1, 1), (1, 31), (1, 78), (40, 78), (40, 1), (40, 45)]
        for hosting in Hosting.allCases {
            XCTAssertEqual(try blue(source, hosting, at: points), [false, true, false, true, false, true], "\(hosting)")
            XCTAssertEqual(try blue(source, hosting, at: points) { _ = $0.scroll(id: "list", toOffset: 40, animated: false) }, [false, true, false, false, true, false], "\(hosting)")
        }
    }

    func testAHostedViewKeepsItsOwnCornersWhilePartOfItIsScrolledAway() throws {
        let source = """
        ZStack(alignment: .topLeading) {
            ScrollView(axis: .vertical) {
                VStack(spacing: 0, alignment: .leading) { Media("slot").id("slot").frame(width: 80, height: 60).cornerRadius(20).clip(); Rect().fill("#00ff00").frame(width: 80, height: 100) }
            }.id("list").frame(width: 80, height: 80)
        }.fillWidth().fillHeight()
        """
        for hosting in Hosting.allCases {
            XCTAssertEqual(try blue(source, hosting, at: [(1, 1), (1, 30), (1, 58), (78, 58)]), [false, true, false, false], "\(hosting)")
            XCTAssertEqual(try blue(source, hosting, at: [(1, 1), (78, 1), (1, 38), (78, 38), (40, 38)]) { _ = $0.scroll(id: "list", toOffset: 20, animated: false) }, [true, true, false, false, true], "\(hosting)")
        }
    }

    func testARoundedHostViewCutsAViewThatFillsOnlyItsTop() throws {
        let drew = Desktop.drawsFrames
        defer { Desktop.drawsFrames = drew }
        Desktop.drawsFrames = true
        let card = LoomHostView(frame: CGRect(x: 0, y: 0, width: 80, height: 80)), top = LoomHostView(frame: CGRect(x: 0, y: 0, width: 80, height: 40))
        (card.cornerRadius, top.backgroundColor) = (20, LoomColor(red: 0, green: 0, blue: 1, alpha: 1))
        card.addSubview(top)
        try show(card)
        func colors() throws -> [Bool] {
            settle()
            let root = try XCTUnwrap(stage.screen.runtime.root), image = try XCTUnwrap(stage.screen.picture(of: root, scale: 1))
            return [(1, 1), (78, 1), (1, 38), (40, 1), (40, 50)].map { x, y in isBlue(image.pixels[(y * image.bytesPerRow + x * 4)...].prefix(4)) }
        }
        XCTAssertEqual(try colors(), [false, false, true, true, false])
        card.maskedCorners = [.layerMaxXMinYCorner]
        XCTAssertEqual(try colors(), [true, false, true, true, false])
        (card.masksToBounds, card.maskedCorners) = (false, .all)
        XCTAssertEqual(try colors(), [true, true, true, true, false])
    }

    func testAViewRoundsOnlyTheCornersItsMaskNames() throws {
        let drew = Desktop.drawsFrames
        defer { Desktop.drawsFrames = drew }
        Desktop.drawsFrames = true
        let view = LoomView(document: try LoomCompiler.compile("Rect().fill(\"#0000ff\").fillWidth().fillHeight()"), context: context(.standard), frame: CGRect(x: 0, y: 0, width: 80, height: 80), trust: .app)
        view.cornerRadius = 20
        view.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        try show(view)
        let placed = try XCTUnwrap(shown("id").first { $0["hosts"] == .bool(true) })
        XCTAssertEqual([placed["radiusTL"], placed["radiusTR"], placed["radiusBR"], placed["radiusBL"]], [.double(20), .double(20), .double(0), .double(0)])
        func colors() throws -> [[UInt8]] {
            draw()
            let root = try XCTUnwrap(stage.screen.runtime.root)
            let image = try XCTUnwrap(stage.screen.picture(of: root, scale: 1))
            return [(1, 1), (78, 1), (1, 78), (78, 78), (40, 40)].map { x, y in Array(image.pixels[(y * image.bytesPerRow + x * 4)...].prefix(4)) }
        }
        let clear: [UInt8] = [0, 0, 0, 0], blue: [UInt8] = [255, 0, 0, 255]
        XCTAssertEqual(try colors(), [clear, clear, blue, blue, blue])
        view.maskedCorners = .all
        settle()
        XCTAssertEqual(try colors(), [clear, clear, clear, clear, blue])
        view.maskedCorners = []
        settle()
        XCTAssertEqual(try colors(), [blue, blue, blue, blue, blue])
    }

    func testALayerRoundsOnlyTheCornersItsMaskNames() throws {
        let layer = SimpleLayer(frame: CGRect(x: 0, y: 0, width: 40, height: 40))
        layer.backgroundColor = LoomColor(red: 1, green: 0, blue: 0, alpha: 1)
        layer.cornerRadius = 10
        layer.maskedCorners = [.layerMinXMaxYCorner]
        layer.contents = LoomPixelImage.made(width: 2, height: 2, bytesPerRow: 8, pixels: [UInt8](repeating: 128, count: 16))
        try show(LoomLayerView(layer))
        let drawn = try XCTUnwrap(shown("picture").first)
        XCTAssertEqual([drawn["radiusTL"], drawn["radiusTR"], drawn["radiusBR"], drawn["radiusBL"]], [.double(0), .double(0), .double(0), .double(10)])
    }

    func testTheRoleOfAViewReachesTheTreeOfTheScreenReader() throws {
        let view = LoomView(document: try LoomCompiler.compile("Rect().fillWidth().fillHeight()"), context: context(.standard), frame: CGRect(x: 0, y: 0, width: 80, height: 60), trust: .app)
        try show(view)
        func groups() -> [Access.Node] { stage.screen.accessNodes().filter { $0.role == .group } }
        XCTAssertTrue(groups().isEmpty)
        view.setAccessibilityRole(.group)
        settle()
        let node = try XCTUnwrap(groups().first)
        XCTAssertEqual(groups().count, 1)
        XCTAssertEqual(node.frame.size, CGSize(width: 80, height: 60))
        XCTAssertEqual(node.label, "")
        view.setAccessibilityLabel("Photo")
        settle()
        XCTAssertEqual(groups().map(\.label), ["Photo"])
        view.setAccessibilityRole(.image)
        settle()
        XCTAssertTrue(groups().isEmpty)
        XCTAssertEqual(stage.screen.accessNodes().filter { $0.role == .image }.count, 1)
        view.setAccessibilityRole(nil)
        settle()
        XCTAssertTrue(stage.screen.accessNodes().isEmpty)
    }

    func testTheSnapshotOfAnElementIsWhatTheScreenDraws() throws {
        let view = LoomView(document: try LoomCompiler.compile("VStack(alignment: .leading, spacing: 0) { Rect().fill(\"#ff0000\").frame(width: 30, height: 10).id(\"head\"); Rect().fill(\"#0000ff\").frame(width: 30, height: 20).id(\"body\") }"),
                            context: context(.standard), frame: CGRect(x: 0, y: 0, width: 80, height: 60), trust: .app)
        try show(view)
        let proxy = try XCTUnwrap(view.interactionView(id: "body") as? LoomInteractionView)
        let image = try XCTUnwrap(proxy.elementSnapshot)
        XCTAssertEqual([image.width, image.height], [30, 20])
        XCTAssertEqual(Array(image.pixels[(10 * image.bytesPerRow + 15 * 4)...].prefix(4)), [255, 0, 0, 255])
        let head = try XCTUnwrap((view.interactionView(id: "head") as? LoomInteractionView)?.elementSnapshot)
        XCTAssertEqual(Array(head.pixels[0..<4]), [0, 0, 255, 255])
    }

    private func presented(_ extra: String = "", around: String = "", states: String = "", inside: String = "") throws -> (view: LoomView, content: LoomView, element: Element) {
        let source = """
        state left = 10
        state protects = false
        state log = 0
        \(states)
        ZStack(alignment: .topLeading) {
            Rect().fill("#ffff00").frame(width: 200, height: 200)
            ZStack(alignment: .topLeading) {
                Media("slot").frame(width: 20, height: 40).margin(leading: 20)
                Rect().fill("#ff0000").frame(width: 40, height: 10).aboveNatives().onTap { log += 1 }
                \(inside)
            }.frame(width: 40, height: 40).background("#00ff00").preventsCapture(protects)\(extra).margin(leading: left, top: 10).id("part")
        }.frame(width: 200, height: 200, alignment: .topLeading)\(around)
        """
        let drew = Desktop.drawsFrames
        addTeardownBlock { Desktop.drawsFrames = drew }
        Desktop.drawsFrames = true
        let content = LoomView(document: try LoomCompiler.compile("Rect().fill(\"#0000ff\").fillWidth().fillHeight()"), context: context(.standard), trust: .app)
        let view = LoomView(document: try LoomCompiler.compile(source), context: context(.standard), frame: CGRect(x: 0, y: 0, width: 200, height: 200), trust: .app)
        view.media = { element, _ in element.style.image == "slot" ? LoomViewSlot(content) : nil }
        let page = LoomHostView(frame: CGRect(x: 0, y: 0, width: 200, height: 300))
        page.backgroundColor = .white
        page.addSubview(view)
        try show(page)
        settle()
        return (view, content, try XCTUnwrap(view.element(id: "part")))
    }

    private func colors(_ points: [(x: Int, y: Int)]) throws -> [String] {
        draw()
        let screen = stage.screen, image = try XCTUnwrap(screen.picture(of: XCTUnwrap(screen.runtime.root), scale: 1))
        let names: [[UInt8]: String] = [[0, 255, 255, 255]: "yellow", [0, 255, 0, 255]: "green", [0, 0, 255, 255]: "red", [255, 0, 0, 255]: "blue", [255, 255, 255, 255]: "paper"]
        return points.map { x, y in
            let pixel = Array(image.pixels[(y * image.bytesPerRow + x * 4)...].prefix(4))
            return names[pixel] ?? "\(pixel)"
        }
    }

    func testAPresentedElementIsDrawnOnceInItsHostWithItsHostedViewUnderItsForeground() throws {
        let (view, content, part) = try presented(), page = try XCTUnwrap(view.superview)
        let here = [(x: 15, y: 40), (x: 15, y: 15), (x: 40, y: 40), (x: 40, y: 15)], there = here.map { (x: $0.x + 90, y: $0.y + 200) }
        XCTAssertEqual(try colors(here + there), ["green", "red", "blue", "red", "paper", "paper", "paper", "paper"])
        let host = LoomPresentationHost(frame: CGRect(x: 100, y: 210, width: 40, height: 40))
        page.addSubview(host)
        view.setPresentationHosts([(part, host)])
        XCTAssertTrue(content.superview?.superview === host || content.superview === host)
        XCTAssertEqual(try colors(here + there), ["yellow", "yellow", "yellow", "yellow", "green", "red", "blue", "red"])
        host.frame.origin.x = 60
        XCTAssertEqual(try colors([(x: 65, y: 240), (x: 120, y: 240)]), ["green", "paper"])
        host.isHidden = true
        XCTAssertEqual(try colors(here), ["yellow", "yellow", "yellow", "yellow"])
        host.isHidden = false
        view.setPresentationHosts([])
        XCTAssertEqual(try colors(here + there), ["green", "red", "blue", "red", "paper", "paper", "paper", "paper"])
    }

    func testAnElementOverOrBesideASunkViewIsStillDrawnOnlyInItsHost() throws {
        for extra in ["", ".aboveNatives()"] {
            let (view, _, part) = try presented(extra), page = try XCTUnwrap(view.superview), sunk = LoomHostView(frame: CGRect(x: 150, y: 150, width: 10, height: 10)), host = LoomPresentationHost(frame: CGRect(x: 100, y: 210, width: 40, height: 40))
            sunk.wantsLayer = true
            sunk.layer?.zPosition = -1
            view.addSubview(sunk)
            page.addSubview(host)
            view.setPresentationHosts([(part, host)])
            settle()
            XCTAssertEqual(try colors([(x: 15, y: 40), (x: 15, y: 15), (x: 105, y: 240), (x: 105, y: 215)]), ["yellow", "yellow", "green", "red"], extra)
        }
    }

    func testAHostOverTheOldPlaceShowsTheSamePicture() throws {
        for extra in ["", ".cornerRadius(8).clip()", ".shadow(4)", ".rotation(20)", ".opacity(0.5)"] {
            let (view, _, part) = try presented(extra), screen = stage.screen, root = try XCTUnwrap(screen.runtime.root)
            draw()
            let before = try XCTUnwrap(screen.picture(of: root, scale: 1)).pixels
            let host = LoomPresentationHost(frame: view.layoutFrame(of: part))
            view.addSubview(host)
            view.setPresentationHosts([(part, host)])
            draw()
            XCTAssertTrue(try XCTUnwrap(screen.picture(of: root, scale: 1)).pixels == before, extra)
        }
    }

    func testAHostBelowItsViewAndAHostWhoseViewIsHiddenAreDrawnToo() throws {
        let (view, _, part) = try presented(), page = try XCTUnwrap(view.superview), host = LoomPresentationHost(frame: CGRect(x: 100, y: 210, width: 40, height: 40))
        page.addSubview(host, positioned: .below, relativeTo: view)
        view.setPresentationHosts([(part, host)])
        let points = [(x: 105, y: 240), (x: 105, y: 215), (x: 130, y: 240)]
        XCTAssertEqual(try colors(points), ["green", "red", "blue"])
        view.isHidden = true
        XCTAssertEqual(try colors(points), ["green", "red", "blue"])
    }

    private func presentedCounter(_ text: String, _ order: LoomHostView.Order) throws -> (view: LoomView, screen: Screen, word: Element) {
        let drew = Desktop.drawsFrames
        addTeardownBlock { Desktop.drawsFrames = drew }
        prepareDesktopText()
        Desktop.drawsFrames = true
        let view = LoomView(document: try LoomCompiler.compile("""
        state open = "a1234"
        ZStack(alignment: .topLeading) {
            ZStack(alignment: .topLeading) { \(text).counter().id("word") }.frame(width: 100, height: 40).background("#00ff00").id("part")
        }.frame(width: 200, height: 200, alignment: .topLeading)
        """), context: context(.standard), frame: CGRect(x: 0, y: 0, width: 200, height: 200), trust: .app)
        let page = LoomHostView(frame: CGRect(x: 0, y: 0, width: 200, height: 300)), host = LoomPresentationHost(frame: CGRect(x: 50, y: 210, width: 100, height: 40))
        page.addSubview(view)
        page.addSubview(host, positioned: order, relativeTo: view)
        try show(page)
        view.setPresentationHosts([(try XCTUnwrap(view.element(id: "part")), host)])
        settle()
        return (view, try XCTUnwrap(view.surface as? Screen), try XCTUnwrap(view.element(id: "word")))
    }

    private func texts(of view: LoomView, showing secret: String?, _ draw: () -> Void) throws -> [UInt32] {
        let screen = try XCTUnwrap(view.surface as? Screen)
        screen.type.recorded = []
        defer { screen.type.recorded = nil }
        view.setSecretText(secret, for: "code")
        draw()
        return screen.type.recorded?.map(\.id) ?? []
    }

    private func kept(_ texts: [UInt32]) -> Int { texts.filter { loom_text_ascent($0) > 0 }.count }

    private func isRolling(_ word: Element, on screen: Screen) -> Bool { screen.painter.look(word).changes?.roll?.isRunning(at: screen.painter.time) == true }

    func testASecretInAPresentedElementRollsBeforeItIsForgotten() throws {
        for order in [LoomHostView.Order.above, .below] {
            let (view, screen, word) = try presentedCounter("Text(\"\").secretText(\"code\")", order)
            let old = try texts(of: view, showing: "a1234", settle)
            XCTAssertGreaterThan(kept(old), 0, "\(order)")
            let new = try texts(of: view, showing: "a1734") { draw(after: 0.02) }
            XCTAssertGreaterThan(kept(new), 0, "\(order)")
            for _ in 0..<3 {
                XCTAssertTrue(isRolling(word, on: screen), "\(order)")
                draw(after: 0.02)
            }
            settle()
            XCTAssertFalse(isRolling(word, on: screen), "\(order)")
            XCTAssertEqual(kept(old), 0, "\(order)")
            XCTAssertGreaterThan(kept(new), 0, "\(order)")
            _ = try texts(of: view, showing: nil, settle)
            settle()
            XCTAssertEqual(kept(new), 0, "\(order)")
        }
    }

    func testASecretInAPresentedElementIsForgottenWhileItsViewIsHidden() throws {
        for order in [LoomHostView.Order.above, .below] {
            let (view, screen, word) = try presentedCounter("Text(\"\").secretText(\"code\")", order)
            let old = try texts(of: view, showing: "a1234", settle), next = try texts(of: view, showing: "a1734") { draw(after: 0.02) }
            XCTAssertTrue(isRolling(word, on: screen), "\(order)")
            view.isHidden = true
            draw(after: 0.02)
            XCTAssertTrue(isRolling(word, on: screen), "\(order)")
            settle()
            XCTAssertFalse(isRolling(word, on: screen), "\(order)")
            XCTAssertEqual(kept(old), 0, "\(order)")
            let last = try texts(of: view, showing: "a1834", settle)
            XCTAssertEqual(kept(next), 0, "\(order)")
            XCTAssertGreaterThan(kept(last), 0, "\(order)")
            _ = try texts(of: view, showing: nil, settle)
            settle()
            XCTAssertEqual(kept(last), 0, "\(order)")
        }
    }

    func testARollInAPresentedElementGoesOnWhileItsViewIsHidden() throws {
        for order in [LoomHostView.Order.above, .below] {
            let (view, screen, word) = try presentedCounter("Text(open)", order)
            view.runtime.set("open", .string("a1734"))
            draw(after: 0.02)
            XCTAssertTrue(isRolling(word, on: screen), "\(order)")
            view.isHidden = true
            draw(after: 0.02)
            XCTAssertTrue(isRolling(word, on: screen), "\(order)")
            settle()
            XCTAssertFalse(isRolling(word, on: screen), "\(order)")
        }
    }

    func testAnAnimationRunsInAHostThatIsDrawnBeforeItsDocumentOrWithoutIt() throws {
        let (view, _, part) = try presented(".opacity(log > 0 ? 0.2 : 1)"), page = try XCTUnwrap(view.superview), host = LoomPresentationHost(frame: CGRect(x: 100, y: 210, width: 40, height: 40))
        page.addSubview(host, positioned: .below, relativeTo: view)
        view.setPresentationHosts([(part, host)])
        let painter = try XCTUnwrap(view.surface as? Screen).painter
        var asked: [Double] = []
        painter.asksFrame = { asked.append($0) }
        for (hides, value, from, to) in [(false, 1, 1.0, 0.2), (true, 0, 0.2, 1.0)] {
            view.isHidden = hides
            settle()
            view.runtime.set("log", .int(value))
            view.runtime.animateNextFlush(1, curve: LoomCurve(kind: .timing("linear"), duration: 1, delay: 0))
            view.updateNow()
            draw()
            XCTAssertEqual(try XCTUnwrap(view.shownOpacity(of: part)), from, accuracy: 0.1, "\(hides)")
            asked = []
            draw(after: 0.5)
            XCTAssertEqual(try XCTUnwrap(view.shownOpacity(of: part)), 0.6, accuracy: 0.15, "\(hides)")
            XCTAssertEqual(asked.min(), 1.0 / 60, "\(hides)")
            settle()
            asked = []
            draw()
            XCTAssertEqual(try XCTUnwrap(view.shownOpacity(of: part)), to, accuracy: 0.001, "\(hides)")
            XCTAssertEqual(asked, [], "\(hides)")
        }
    }

    private func forEachPlace(of part: Element, in view: LoomView, _ body: (String) throws -> Void) throws {
        let page = try XCTUnwrap(view.superview)
        for (place, order, hides) in [("above", LoomHostView.Order.above, false), ("below", .below, false), ("hidden", .above, true)] {
            let host = LoomPresentationHost(frame: CGRect(x: 100, y: 210, width: 40, height: 40))
            page.addSubview(host, positioned: order, relativeTo: view)
            view.setPresentationHosts([(part, host)])
            view.isHidden = hides
            settle()
            try body(place)
        }
    }

    func testATimerInAHostTellsItsDocumentWhatHappened() throws {
        let timer = "FireTimer(deadline: deadline, timeout: 20).onChange { emit(\"timer\", newValue) }.frame(width: 10, height: 10)"
        let (view, _, part) = try presented(states: "state deadline = 9999999999", inside: timer), painter = try XCTUnwrap(view.surface as? Screen).painter
        var wall = 1000.0, events: [String] = []
        painter.wall = { wall }
        view.onEmit = { events += $1.map(\.text) }
        try forEachPlace(of: part, in: view) { place in
            wall += 1000
            events = []
            view.runtime.set("deadline", .double(wall + 15))
            view.updateNow()
            draw()
            XCTAssertEqual(events, [], place)
            wall += 5.5
            draw()
            XCTAssertEqual(events, ["half"], place)
            wall += 10
            draw()
            draw()
            XCTAssertEqual(events, ["half", "timeout"], place)
        }
    }

    func testMediaInAHostTellsItsDocumentWhatItPlays() throws {
        let id = UUID().uuidString
        defer { LoomMediaData.remove(id: id) }
        LoomMediaData.register(Data(#"""
        {"v":"5.7.4","fr":24,"ip":0,"op":4,"w":8,"h":8,"layers":[
            {"ty":1,"ind":1,"sw":8,"sh":8,"sc":"#FF0000","ip":0,"op":4,"st":0,"sr":1,
             "ks":{"o":{"a":1,"k":[{"t":0,"s":[100],"o":{"x":[0.5],"y":[0.5]},"i":{"x":[0.5],"y":[0.5]}},{"t":4,"s":[0]}]},"r":{"k":0},"p":{"k":[0,0,0]},"a":{"k":[0,0,0]},"s":{"k":[100,100,100]}}}
        ]}
        """#.utf8), id: id)
        let media = "if shows { Media(\"\(LoomMediaData.source(id: id)):once\").frame(width: 10, height: 10).onChange { emit(\"media\", newValue.event) } }"
        let (view, _, part) = try presented(states: "state shows = false", inside: media)
        var events: [String] = []
        let picture = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        let (ahead, capturing) = (Desktop.ahead, GlassHost.capturing)
        defer {
            try? FileManager.default.removeItem(at: picture)
            (Desktop.ahead, GlassHost.capturing) = (ahead, capturing)
        }
        try XCTUnwrap(view.surface as? Screen).painter.glass.keyWindow = { true }
        view.onEmit = { events += $1.map(\.text) }
        try forEachPlace(of: part, in: view) { place in
            events = []
            view.runtime.set("shows", .bool(true))
            view.updateNow()
            Desktop.ahead += LoomHostClock.now
            XCTAssertTrue(try Desktop.run(stage.screen, Options(["media.loom", "--scale", "1", "--wait", "0.3", "--wait", "0.3", "--shot", picture.path])), place)
            XCTAssertEqual(events, ["load", "end"], place)
            view.runtime.set("shows", .bool(false))
            view.updateNow()
            settle()
        }
    }

    func testParticlesGoOnInAHostAndOverHostedViews() throws {
        for look in ["", ".aboveNatives()"] {
            let (view, _, part) = try presented(inside: "Rect().frame(width: 10, height: 10)\(look).particles(style: \"spoiler\")"), painter = try XCTUnwrap(view.surface as? Screen).painter
            func goesOn(_ place: String) throws {
                draw()
                let overlay = try XCTUnwrap(painter.particleOverlays.values.first, look + place)
                for _ in 0..<3 {
                    draw(after: 0.1)
                    XCTAssertTrue(painter.particleOverlays.values.first === overlay, look + place)
                }
            }
            try goesOn("document")
            try forEachPlace(of: part, in: view, goesOn)
        }
    }

    func testACheckmarkMovesInAHostWhoseDocumentIsHidden() throws {
        let (view, _, part) = try presented(states: "state checked = false", inside: "Image(\"box\").checkmark(\"tick\").selected(checked).frame(width: 10, height: 10)")
        let painter = try XCTUnwrap(view.surface as? Screen).painter
        var asked: [Double] = [], checked = false
        painter.asksFrame = { asked.append($0) }
        try forEachPlace(of: part, in: view) { place in
            checked.toggle()
            view.runtime.set("checked", .bool(checked))
            view.updateNow()
            draw()
            asked = []
            draw(after: 0.04)
            XCTAssertEqual(asked.min(), 1.0 / 60, place)
            settle()
            asked = []
            draw()
            XCTAssertEqual(asked, [], place)
        }
    }

    func testASceneGoesOnInAHostAndOverHostedViews() throws {
        for look in ["", ".aboveNatives()"] {
            let (view, _, part) = try presented(inside: """
            Scene3D(camera: .ortho(size: 12, position: [0, 10, 0]), shadows: false, fields: [.wind(vector: [2, 0, 1])], gust: 1, cloudShadows: true) {
                Mesh(.plane).size([16, 1, 16])
            }.frame(width: 10, height: 10)\(look)
            """)
            let scenes = try XCTUnwrap((view.surface as? Screen)?.scenes)
            func goesOn(_ place: String) {
                XCTAssertTrue(scenes.isRunning, look + place)
                XCTAssertEqual(scenes.images, 1, look + place)
            }
            goesOn("document")
            try forEachPlace(of: part, in: view, goesOn)
        }
    }

    func testAStripInAHostSlidesToItsRevealedChild() throws {
        let strip = """
        ScrollView(.horizontal, reveal: "tab-\\(tab)", justify: .center) {
            HStack(spacing: 0) { for i in range(20) key i { Rect().frame(width: 20, height: 10).id("tab-\\(i)") } }
        }.id("strip").frame(width: 40, height: 10)
        """
        let (view, _, part) = try presented(states: "state tab = 0", inside: strip), element = try XCTUnwrap(view.element(id: "strip"))
        var tab = 0
        try forEachPlace(of: part, in: view) { place in
            tab = 6 - tab
            view.runtime.set("tab", .int(tab))
            view.updateNow()
            draw()
            draw(after: 0.1)
            XCTAssertGreaterThan(element.scrollOffset.x, 1, place)
            XCTAssertLessThan(element.scrollOffset.x, 109, place)
            draw(after: 1)
            XCTAssertEqual(element.scrollOffset.x, tab == 0 ? 0 : 110, accuracy: 0.001, place)
        }
    }

    func testAProtectedPresentedElementKeepsTheWindowOutOfCaptures() throws {
        let (view, _, part) = try presented(), page = try XCTUnwrap(view.superview)
        for order in [LoomHostView.Order.above, .below] {
            let host = LoomPresentationHost(frame: CGRect(x: 100, y: 210, width: 40, height: 40))
            page.addSubview(host, positioned: order, relativeTo: view)
            view.setPresentationHosts([(part, host)])
            draw()
            XCTAssertFalse(stage.screen.showsGuarded)
            view.runtime.set("protects", .bool(true))
            settle()
            XCTAssertTrue(stage.screen.showsGuarded, "\(order)")
            host.isHidden = true
            draw()
            XCTAssertFalse(stage.screen.showsGuarded)
            view.runtime.set("protects", .bool(false))
            settle()
        }
    }

    func testAPressOverThePresentedForegroundReachesTheDocumentThroughACover() throws {
        let (view, _, part) = try presented(), page = try XCTUnwrap(view.superview), cover = LoomView(document: try LoomCompiler.compile("Rect().fill(\"#ffffff\").fillWidth().fillHeight().onTap { emit(\"cover\") }"), context: context(.standard), frame: page.bounds, trust: .app)
        var covered = 0
        cover.onEmit = { _, _ in covered += 1 }
        page.addSubview(cover)
        func press(_ x: Float, _ y: Float) {
            for kind: UInt32 in 0 ... 2 { mouse(kind, x, y, 0, 1, 0) }
            settle()
        }
        settle()
        press(20, 14)
        XCTAssertEqual([covered, view.runtime.value(of: "log")?.asDouble.map { Int($0) }], [1, 0])
        let host = LoomPresentationHost(frame: view.layoutFrame(of: part))
        page.addSubview(host)
        view.setPresentationHosts([(part, host)])
        settle()
        press(20, 14)
        XCTAssertEqual([covered, view.runtime.value(of: "log")?.asDouble.map { Int($0) }], [1, 1])
        press(14, 40)
        XCTAssertEqual([covered, view.runtime.value(of: "log")?.asDouble.map { Int($0) }], [2, 1])
    }

    func testAHostThatFollowsAnAnimatedFlushMovesItsElementOnce() throws {
        let (view, _, part) = try presented(), host = LoomPresentationHost(frame: view.layoutFrame(of: part))
        view.addSubview(host)
        host.followsElementFrame = true
        view.setPresentationHosts([(part, host)])
        settle()
        view.runtime.set("left", .double(110))
        view.runtime.animateNextFlush(1, curve: LoomCurve(kind: .timing("linear"), duration: 1, delay: 0))
        view.updateNow()
        draw()
        let start = LoomHostMotion.now()
        draw(after: 0.5)
        let shown = host.shownFrame.minX, passed = LoomHostMotion.now() - start
        XCTAssertEqual(Double(shown), 10 + 100 * passed, accuracy: 15)
        XCTAssertEqual(try colors([(x: Int(shown) + 5, y: 40), (x: Int(shown) - 5, y: 40)]), ["green", "yellow"])
    }

    func testAFilmOfAPresentedElementIsDrawnOnceInItsHost() throws {
        let source = """
        ZStack(alignment: .topLeading) {
            Rect().fill("#ffff00").frame(width: 200, height: 200)
            Media("film").frame(width: 40, height: 40).margin(leading: 10, top: 10).id("part")
        }.frame(width: 200, height: 200, alignment: .topLeading)
        """
        let film = SimpleLayer(), page = LoomHostView(frame: CGRect(x: 0, y: 0, width: 200, height: 300))
        film.backgroundColor = LoomColor.loomSRGB(red: 0, green: 0, blue: 1, alpha: 0.5)
        page.backgroundColor = .white
        let view = LoomView(document: try LoomCompiler.compile(source), context: context(.standard), frame: CGRect(x: 0, y: 0, width: 200, height: 200), layers: { $0.kind == .media ? Video(film) : nil }, trust: .app)
        page.addSubview(view)
        try show(page)
        settle()
        XCTAssertFalse(try ["yellow", "paper"].contains(colors([(x: 30, y: 30)])[0]))
        let host = LoomPresentationHost(frame: CGRect(x: 100, y: 210, width: 40, height: 40))
        page.addSubview(host)
        view.setPresentationHosts([(try XCTUnwrap(view.element(id: "part")), host)])
        settle()
        draw()
        let image = try XCTUnwrap(stage.screen.picture(of: XCTUnwrap(stage.screen.runtime.root), scale: 1))
        for x in [102, 120, 138] {
            for (level, wanted) in zip(image.pixels[(230 * image.bytesPerRow + x * 4)...].prefix(3), [255, 128, 128]) { XCTAssertEqual(Int(level), wanted, accuracy: 2, "\(x)") }
        }
        XCTAssertEqual(try colors([(x: 30, y: 30), (x: 98, y: 230), (x: 142, y: 230)]), ["yellow", "paper", "paper"])
    }

    func testAPictureOfThePresentedElementStillShowsIt() throws {
        let (view, _, part) = try presented(), page = try XCTUnwrap(view.superview), host = LoomPresentationHost(frame: CGRect(x: 100, y: 210, width: 40, height: 40))
        page.addSubview(host)
        view.setPresentationHosts([(part, host)])
        draw()
        let image = try XCTUnwrap(view.snapshot(id: "part"))
        XCTAssertEqual(Array(image.pixels[(30 * image.bytesPerRow + 5 * 4)...].prefix(4)), [0, 255, 0, 255])
    }

    func testAKeyItsDocumentPassesOnIsNotTaken() throws {
        let view = LoomView(document: try LoomCompiler.compile("on key(name) { if name == \"escape\" { emit(\"pass\") } }\nRect()"), context: context(.standard), frame: CGRect(x: 0, y: 0, width: 80, height: 80), trust: .app)
        view.onEmit = { [weak view] name, _ in if name == "pass" { view?.passEvent() } }
        let screen = try XCTUnwrap(view.surface as? Screen)
        XCTAssertFalse(screen.offers("key", [.string("escape")]))
        XCTAssertTrue(screen.offers("key", [.string("enter")]))
    }

    func testALetterTypedWithoutAFieldIsAKeyOfTheWindow() throws {
        try show(LoomView(document: try LoomCompiler.compile("Rect()"), context: context(.standard), frame: CGRect(x: 0, y: 0, width: 80, height: 80), trust: .app))
        var heard: [String] = []
        let monitor = LoomPortableInput.shared.monitor([.keyDown]) { event in
            heard.append("\(event.keyCode) \(event.characters ?? "") \(event.eventModifiers.contains(.shift)) \(event.isARepeat)")
            return event.characters != "h"
        }
        XCTAssertTrue(stage.takesText(0, session: 0, text: "g"))
        XCTAssertTrue(stage.takesText(9, session: 0, text: "G"))
        XCTAssertFalse(stage.takesText(0, session: 0, text: "h"))
        XCTAssertFalse(stage.takesText(0, session: 0, text: "🙂"))
        XCTAssertFalse(stage.takesText(1, session: 0, text: "g"))
        XCTAssertEqual(heard, ["5 g false false", "5 G true true", "4 h false false"])
        monitor.cancel()
    }

    func testAHostGivesItsViewTooltipsWhileItKeepsThem() throws {
        let view = LoomView(document: try LoomCompiler.compile("Rect()"), context: context(.standard), frame: CGRect(x: 0, y: 0, width: 80, height: 80), trust: .app)
        try show(view)
        let surface = try XCTUnwrap(view.surface as? Screen)
        var tooltip: AnyObject? = view.hostTooltips([CGRect(x: 10, y: 10, width: 20, height: 20)]) { "Yesterday" }
        XCTAssertTrue(surface.hostTooltip(CGPoint(x: 15, y: 15)) === tooltip)
        XCTAssertNil(surface.hostTooltip(CGPoint(x: 45, y: 15)))
        surface.tooltips.aim(at: tooltip, CGPoint(x: 15, y: 15))
        XCTAssertNil(surface.tooltip)
        surface.clock.advance(to: surface.clock.now + Tooltips.delay + 0.1)
        XCTAssertEqual(surface.tooltip?.text, "Yesterday")
        tooltip = nil
        XCTAssertNil(surface.tooltip)
        XCTAssertNil(surface.hostTooltip(CGPoint(x: 15, y: 15)))
    }

    func testATurnedLayerIsDrawnTurnedAroundItsCenter() throws {
        let layer = SimpleLayer(frame: CGRect(x: 50, y: 60, width: 20, height: 10))
        layer.backgroundColor = .white
        layer.setAffineTransform(LoomTransform(rotationAngle: .pi / 2))
        let parent = SimpleLayer(frame: CGRect(x: 0, y: 0, width: 200, height: 200))
        parent.addSublayer(layer)
        try show(LoomLayerView(parent))
        let piece = try XCTUnwrap(shown("fill").last)
        XCTAssertEqual(piece["x"], .double(50))
        XCTAssertEqual(piece["y"], .double(60))
        XCTAssertEqual(piece["width"], .double(20))
        XCTAssertEqual(try XCTUnwrap(piece["turn"]?.asDouble), 90, accuracy: 0.001)
    }

    private func picture(_ level: UInt8) -> LoomPixelImage? { LoomPixelImage.made(width: 2, height: 2, bytesPerRow: 8, pixels: (0..<4).flatMap { _ in [0, 0, level, 255] }) }

    func testThePictureOfAViewIsDrawnUnderItsSubviews() throws {
        let page = LoomHostView(frame: CGRect(x: 20, y: 30, width: 40, height: 20)), below = LoomHostView(frame: CGRect(x: 0, y: 0, width: 10, height: 10)), image = picture(200)
        below.backgroundColor = .white
        page.addSubview(below)
        try show(page)
        XCTAssertTrue(shown("picture").isEmpty)
        page.layer?.contents = image
        draw()
        let drawn = try XCTUnwrap(shown("picture").first), views = shown("id")
        XCTAssertEqual([drawn["x"], drawn["y"], drawn["pictureWidth"], drawn["pictureHeight"]], [.double(20), .double(30), .double(40), .double(20)])
        XCTAssertEqual(views.last?["fill"], .string("#ffffffff"))
        XCTAssertEqual(shown("picture").count, 1)
    }

    func testANewPictureFadesInOverTheOneBefore() throws {
        let page = LoomHostView(frame: CGRect(x: 0, y: 0, width: 40, height: 40)), images = [picture(200), picture(100), picture(50)]
        page.layer?.contents = images[0]
        try show(page)
        XCTAssertTrue(shown("leaving").isEmpty)
        page.layer?.contents = images[1]
        page.layer?.animateContents()
        draw(after: 0.1)
        let fading = try XCTUnwrap(shown("leaving").first)
        XCTAssertNotEqual(fading["leaving"], fading["picture"])
        XCTAssertEqual(try XCTUnwrap(fading["arrival"]?.asDouble), 0.5, accuracy: 0.1)
        draw(after: 0.2)
        XCTAssertTrue(shown("leaving").isEmpty)
        XCTAssertEqual(shown("picture").first?["arrival"], .double(1))
        page.layer?.animateContents()
        draw(after: 0.1)
        XCTAssertTrue(shown("leaving").isEmpty)
        page.layer?.contents = images[2]
        draw(after: 0.05)
        XCTAssertTrue(shown("leaving").isEmpty)
    }

    func testAPictureThatArrivesDuringAFadeStartsItAgain() throws {
        let page = LoomHostView(frame: CGRect(x: 0, y: 0, width: 40, height: 40)), images = [picture(200), picture(100), picture(50)]
        func arrival() throws -> Double { try XCTUnwrap(shown("leaving").first?["arrival"]?.asDouble) }
        page.layer?.contents = images[0]
        try show(page)
        page.layer?.contents = images[1]
        page.layer?.animateContents()
        draw(after: 0.15)
        XCTAssertEqual(try arrival(), 0.75, accuracy: 0.1)
        page.layer?.contents = images[2]
        page.layer?.animateContents()
        draw(after: 0.05)
        XCTAssertEqual(try arrival(), 0.25, accuracy: 0.1)
        draw(after: 0.1)
        XCTAssertEqual(try arrival(), 0.75, accuracy: 0.1)
        draw(after: 0.1)
        XCTAssertTrue(shown("leaving").isEmpty)
        XCTAssertEqual(shown("picture").first?["arrival"], .double(1))
    }

    func testATurnedViewIsDrawnTurnedWithEverythingInIt() throws {
        let page = LoomHostView(frame: CGRect(x: 0, y: 0, width: 100, height: 45)), video = LoomHostView(frame: CGRect(x: 10, y: 20, width: 40, height: 20)), corner = LoomHostView(frame: CGRect(x: 0, y: 0, width: 10, height: 4))
        (video.backgroundColor, corner.backgroundColor) = (.black, .white)
        video.addSubview(corner)
        page.addSubview(video)
        video.frameCenterRotation = 90
        try show(page)
        let pieces = shown("fill")
        XCTAssertEqual(pieces.count, 2)
        let whole = try XCTUnwrap(pieces.first), part = try XCTUnwrap(pieces.last)
        XCTAssertEqual([whole["turn"], part["turn"]], [.double(90), .double(90)])
        XCTAssertEqual([whole["x"], whole["y"], whole["clipWidth"], whole["clipHeight"]], [.double(12.5), .double(17.5), .double(35), .double(20)])
        XCTAssertEqual([part["x"], part["y"], part["clipWidth"], part["clipHeight"]], [.double(33), .double(13), .double(10), .double(4)])
        video.frameCenterRotation = 0
        draw()
        XCTAssertEqual(shown("fill").map { $0["turn"] }, [.double(0), .double(0)])
    }

    private static var paint: () -> Void = {}

    private func colors(_ points: [(Int, Int)], _ steps: [(LoomHostView) -> Void]) throws -> [[Int]] {
        size = CGSize(width: 100, height: 100)
        let page = LoomHostView(frame: CGRect(x: 0, y: 0, width: 100, height: 100)), video = LoomHostView(frame: CGRect(x: 20, y: 30, width: 60, height: 40))
        page.backgroundColor = .white
        page.addSubview(video)
        try show(page)
        var left = steps[...]
        Self.paint = {
            while let step = left.popFirst() {
                step(video)
                self.draw()
            }
            self.draw()
        }
        defer { Self.paint = {} }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertTrue(loom_host_capture(file.path, 100, 100, 1, { _, _, _, _ in DesktopStageTests.paint() }, { _, _, _, _, _, _ in }, { _, _, _, _, _ in }, { _, _, _ in }, { _ in false }))
        let picture = try XCTUnwrap(TestPNG.decode(Data(contentsOf: file)))
        return points.map { let color = picture.rgb($0, $1); return [color.r, color.g, color.b] }
    }

    private func halves(_ left: [UInt8], _ right: [UInt8]) -> LoomPixelImage? { LoomPixelImage.made(width: 2, height: 1, bytesPerRow: 8, pixels: left + right) }

    func testATurnedPictureAndAFadeReachTheScreen() throws {
        let red: [UInt8] = [0, 0, 255, 255], green: [UInt8] = [0, 255, 0, 255]
        func turned(_ degrees: CGFloat) -> (LoomHostView) -> Void {
            {
                $0.layer?.contents = self.halves(red, green)
                $0.frameCenterRotation = degrees
            }
        }
        func fade(_ seconds: Double) -> (LoomHostView) -> Void {
            {
                $0.layer?.contents = self.halves(green, green)
                $0.layer?.animateContents()
                self.draw()
                Desktop.ahead += seconds
            }
        }
        XCTAssertEqual(try colors([(23, 50), (77, 50), (50, 23)], [turned(0)]), [[255, 0, 0], [0, 255, 0], [255, 255, 255]])
        XCTAssertEqual(try colors([(50, 23), (50, 77), (23, 50)], [turned(90)]), [[255, 0, 0], [0, 255, 0], [255, 255, 255]])
        XCTAssertEqual(try colors([(50, 23), (50, 77)], [turned(-90)]), [[0, 255, 0], [255, 0, 0]])
        let half = try XCTUnwrap(colors([(50, 23)], [turned(90), fade(0.1)]).first)
        XCTAssertEqual(half[0], 128, accuracy: 40)
        XCTAssertEqual(half[1], 128, accuracy: 40)
        XCTAssertEqual(try colors([(50, 23)], [turned(90), fade(0.3)]), [[0, 255, 0]])
        let changed = try XCTUnwrap(colors([(50, 23)], [turned(90), fade(0.1), { $0.layer?.contents = self.halves(green, green) }]).first)
        XCTAssertEqual(changed[0], 128, accuracy: 40)
    }

    func testATurnedViewInAMirroredContainerIsItsMirrorImage() throws {
        let grid = stride(from: 1, to: 100, by: 2).flatMap { y in stride(from: 1, to: 100, by: 2).map { x in (x, y) } }
        for degrees in [CGFloat(30), -30, 90, 120] {
            func shown(_ side: CGPoint, _ points: [(Int, Int)]) throws -> [[Int]] {
                try colors(points, [{
                    let container = LoomNativeContainerView(frame: $0.bounds), turned = LoomHostView(frame: CGRect(x: 8, y: 10, width: 36, height: 18)), half = LoomHostView(frame: CGRect(x: 0, y: 0, width: 18, height: 18))
                    (turned.backgroundColor, half.backgroundColor) = (LoomColor(red: 0, green: 1, blue: 0, alpha: 1), LoomColor(red: 1, green: 0, blue: 0, alpha: 1))
                    turned.addSubview(half)
                    turned.frameCenterRotation = degrees
                    container.addSubview(turned)
                    container.mirror = side
                    $0.addSubview(container)
                }])
            }
            for side in [CGPoint(x: -1, y: 1), CGPoint(x: 1, y: -1), CGPoint(x: -1, y: -1)] {
                let plain = try shown(CGPoint(x: 1, y: 1), grid.map { (side.x < 0 ? 99 - $0 : $0, side.y < 0 ? 99 - $1 : $1) }), mirrored = try shown(side, grid)
                XCTAssertGreaterThan(plain.filter { $0 != [255, 255, 255] }.count, 100)
                let wrong = zip(plain, mirrored).filter { zip($0, $1).contains { abs($0 - $1) > 128 } }.count
                XCTAssertLessThanOrEqual(wrong, 4, "turned by \(degrees), mirrored by \(side)")
            }
        }
    }

    func testATurnedMirroredContainerUndoesTheSameTurnOfItsView() throws {
        for degrees in [CGFloat(0), 30, -50, 90] {
            let shown = try colors([(40, 50), (60, 50), (50, 35), (50, 65), (40, 44), (60, 56)], [{
                let container = LoomNativeContainerView(frame: $0.bounds), turned = LoomHostView(frame: CGRect(x: 15, y: 12, width: 30, height: 16)), half = LoomHostView(frame: CGRect(x: 0, y: 0, width: 15, height: 16))
                (turned.backgroundColor, half.backgroundColor) = (LoomColor.loomSRGB(red: 0, green: 1, blue: 0, alpha: 1), LoomColor.loomSRGB(red: 1, green: 0, blue: 0, alpha: 1))
                turned.addSubview(half)
                container.addSubview(turned)
                (turned.frameCenterRotation, container.frameCenterRotation) = (degrees, degrees)
                container.mirror = CGPoint(x: -1, y: 1)
                $0.addSubview(container)
            }])
            XCTAssertEqual(shown, [[0, 255, 0], [255, 0, 0], [255, 255, 255], [255, 255, 255], [0, 255, 0], [255, 0, 0]], "\(degrees)")
        }
    }

    func testANamedCornerTurnsWithItsView() throws {
        let corners = [(31, 21), (68, 21), (68, 78), (31, 78)], names: [LoomPlatformCorners] = [.layerMinXMaxYCorner, .layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMaxXMaxYCorner]
        for (index, name) in names.enumerated() {
            let shown = try colors(corners + [(50, 50)], [{
                $0.backgroundColor = .black
                ($0.cornerRadius, $0.maskedCorners) = (16, name)
                $0.frameCenterRotation = 90
            }])
            XCTAssertEqual(shown.map { $0 == [255, 255, 255] }, (0 ... corners.count).map { $0 == index })
        }
    }

    func testTheCornersOfATurnedViewAndOfTheCardAroundItStayWhereTheyAreSeen() throws {
        let blue = LoomColor(red: 0, green: 0, blue: 1, alpha: 1)
        let own = try colors([(88, 11), (88, 88), (55, 50), (20, 50)], [{
            $0.frame = CGRect(x: 10, y: 10, width: 80, height: 80)
            let top = LoomHostView(frame: CGRect(x: 0, y: 0, width: 80, height: 40))
            top.backgroundColor = blue
            $0.addSubview(top)
            ($0.cornerRadius, $0.maskedCorners, $0.frameCenterRotation) = (20, .layerMaxXMinYCorner, 90)
        }])
        XCTAssertEqual(own.map { isBlue($0.reversed()) }, [true, false, true, false])
        let around = try colors([(88, 11), (88, 88), (55, 50), (55, 12), (20, 50)], [{
            $0.frame = CGRect(x: 10, y: 10, width: 80, height: 80)
            let turned = LoomHostView(frame: CGRect(x: 20, y: 20, width: 80, height: 40))
            (turned.backgroundColor, turned.frameCenterRotation) = (blue, 90)
            $0.addSubview(turned)
            $0.cornerRadius = 20
        }])
        XCTAssertEqual(around.map { isBlue($0.reversed()) }, [false, false, true, true, false])
    }

    func testAChildTakesTheNamedCornersOfTheViewItFills() throws {
        let shown = try colors([(31, 21), (68, 21), (68, 78), (31, 78)], [{
            let child = LoomHostView(frame: $0.bounds)
            child.backgroundColor = .black
            $0.addSubview(child)
            ($0.cornerRadius, $0.maskedCorners) = (16, .layerMinXMinYCorner)
            $0.frameCenterRotation = 90
        }])
        XCTAssertEqual(shown.map { $0 == [255, 255, 255] }, [false, true, false, false])
    }

    func testAChildAtOneEdgeTakesTheCornersItCovers() throws {
        let corners = [(21, 31), (78, 31), (21, 68), (78, 68)]
        for (child, inside) in [(CGRect(x: 0, y: 0, width: 60, height: 20), (50, 31)), (CGRect(x: 0, y: 20, width: 60, height: 20), (50, 68)), (CGRect(x: -5, y: -10, width: 70, height: 60), (50, 31))] {
            let shown = try colors(corners + [inside], [{
                let part = LoomHostView(frame: child)
                part.backgroundColor = .black
                $0.addSubview(part)
                ($0.cornerRadius, $0.masksToBounds) = (16, true)
            }])
            XCTAssertEqual(shown.map { $0 == [255, 255, 255] }, [true, true, true, true, false], "\(child)")
        }
    }

    func testAChildKeepsItsCornersWhenTheViewAroundItDoesNotClip() throws {
        let shown = try colors([(21, 31), (78, 31), (21, 68), (78, 68)], [{
            let part = LoomHostView(frame: CGRect(x: 0, y: 0, width: 60, height: 20))
            part.backgroundColor = .black
            $0.addSubview(part)
            ($0.cornerRadius, $0.masksToBounds) = (16, false)
        }])
        XCTAssertEqual(shown.filter { $0 == [0, 0, 0] }.count, 2, "\(shown)")
    }

    func testATurnedChildLeavesTheNamedCornersOfItsParentWhereTheyAre() throws {
        for degrees in [CGFloat(90), 180, -90] {
            let shown = try colors([(31, 31), (68, 31), (68, 68), (31, 68)], [{
                $0.frame = CGRect(x: 30, y: 30, width: 40, height: 40)
                let child = LoomHostView(frame: $0.bounds)
                child.backgroundColor = .black
                child.frameCenterRotation = degrees
                $0.addSubview(child)
                ($0.cornerRadius, $0.maskedCorners) = (16, .layerMinXMinYCorner)
            }])
            XCTAssertEqual(shown.map { $0 == [255, 255, 255] }, [true, false, false, false])
        }
    }

    func testATurnedViewIsCutToItsListOnTheScreen() throws {
        let shown = try colors([(50, 25), (50, 38), (50, 42), (50, 75)], [{
            $0.backgroundColor = .black
            $0.frameCenterRotation = 90
            $0.viewport = CGRect(x: 0, y: 0, width: 100, height: 40)
        }])
        XCTAssertEqual(shown, [[0, 0, 0], [0, 0, 0], [255, 255, 255], [255, 255, 255]])
    }

    func testAFadeThatStartsAgainLeavesFromTheNewestPicture() throws {
        func fade(to color: [UInt8], _ seconds: Double) -> (LoomHostView) -> Void {
            {
                $0.layer?.contents = self.halves(color, color)
                $0.layer?.animateContents()
                self.draw()
                Desktop.ahead += seconds
            }
        }
        let color = try XCTUnwrap(colors([(50, 50)], [{ $0.layer?.contents = self.halves([0, 0, 255, 255], [0, 0, 255, 255]) }, fade(to: [0, 255, 0, 255], 0.15), fade(to: [255, 0, 0, 255], 0.1)]).first)
        XCTAssertEqual(color[0], 0)
        XCTAssertEqual(color[1], 128, accuracy: 40)
        XCTAssertEqual(color[2], 128, accuracy: 40)
    }

    func testThePictureBeforeKeepsItsTintWhileItLeaves() throws {
        let white: [UInt8] = [255, 255, 255, 255]
        let color = try XCTUnwrap(colors([(50, 50)], [
            {
                $0.layer?.contents = self.halves(white, white)
                $0.layer?.contentsTint = LoomColor.loomSRGB(red: 1, green: 0, blue: 0, alpha: 1)
            },
            {
                $0.layer?.contents = self.halves(white, white)
                $0.layer?.animateContents()
                self.draw()
                Desktop.ahead += 0.05
            },
        ]).first)
        XCTAssertEqual(color, [255, 0, 0])
    }

    func testALayerFadesAndARaisedDocumentKeepsItsPicture() throws {
        let layer = SimpleLayer(frame: CGRect(x: 0, y: 0, width: 40, height: 40)), images = [picture(200), picture(100)]
        layer.contents = images[0]
        try show(LoomLayerView(layer))
        layer.contents = images[1]
        layer.animateContents()
        draw(after: 0.1)
        XCTAssertEqual(try XCTUnwrap(shown("leaving").first?["arrival"]?.asDouble), 0.5, accuracy: 0.1)
        let view = LoomView(document: try LoomCompiler.compile("Rect()"), context: context(.standard), frame: CGRect(x: 0, y: 0, width: 80, height: 80), trust: .app)
        view.contentLayer.zPosition = 1
        view.layer?.contents = images[0]
        try show(view)
        XCTAssertEqual(shown("id").filter { $0["hosts"] == .bool(true) || $0["picture"] != .string("") }.map { $0["hosts"] == .bool(true) }, [false, true])
    }

    func testTurnsOfNestedViewsAddUpOnTheScreen() throws {
        let page = LoomHostView(frame: CGRect(x: 0, y: 0, width: 100, height: 100)), video = LoomHostView(frame: CGRect(x: 10, y: 20, width: 40, height: 20)), corner = LoomHostView(frame: CGRect(x: 0, y: 0, width: 10, height: 4))
        (video.backgroundColor, corner.backgroundColor) = (.black, .white)
        video.addSubview(corner)
        page.addSubview(video)
        (video.frameCenterRotation, corner.frameCenterRotation) = (90, 30)
        try show(page)
        XCTAssertEqual(shown("fill").map { $0["turn"] }, [.double(90), .double(120)])
    }

    func testAPictureAndATurnFollowTheScaleAndTheMirrorAroundThem() throws {
        let video = LoomHostView(frame: CGRect(x: 10, y: 20, width: 40, height: 20)), layer = LoomDocumentLayer()
        let host = LoomLayerHost(document: try LoomCompiler.compile("Rect()"), size: CGSize(width: 60, height: 60), trust: .app)
        let image = picture(200)
        video.layer?.contents = image
        video.frameCenterRotation = 90
        host.view.addSubview(video)
        layer.anchorPoint = .zero
        layer.frame = CGRect(x: 0, y: 0, width: 60, height: 60)
        layer.host = host
        layer.setAffineTransform(LoomTransform(a: 2, b: 0, c: 0, d: 2, tx: 0, ty: 0))
        let page = LoomLayerView(layer)
        page.masksToBounds = false
        try show(page)
        let scaled = try XCTUnwrap(shown("picture").first)
        XCTAssertEqual([scaled["pictureWidth"], scaled["pictureHeight"], scaled["x"], scaled["y"], scaled["turn"]], [.double(80), .double(40), .double(20), .double(40), .double(90)])
        let slot = LoomHostView(frame: .zero), turned = LoomHostView(frame: CGRect(x: 0, y: 0, width: 20, height: 10))
        turned.backgroundColor = .black
        turned.frameCenterRotation = 30
        slot.addSubview(turned)
        let view = LoomView(document: try LoomCompiler.compile("Media(\"slot\").frame(width: 80, height: 80).scaleX(-1)"), context: context(.standard), frame: CGRect(x: 0, y: 0, width: 80, height: 80),
                            media: { _, _ in LoomNativeContainer.wrapping(LoomViewSlot(slot)) }, trust: .app)
        try show(view)
        let mirrored = try XCTUnwrap(shown("fill").first { $0["width"] == .double(20) })
        XCTAssertEqual([mirrored["turn"], mirrored["mirrorX"], mirrored["x"]], [.double(30), .double(-1), .double(60)])
    }

    func testAProtectedVideoOfADocumentIsNotInItsSnapshot() throws {
        for (protection, isProtected) in [("", false), (".preventsCapture()", true)] {
            let page = LoomHostView(frame: CGRect(x: 0, y: 0, width: 80, height: 60)), slot = LoomHostView(frame: .zero), video = LoomEffects.videoLayer()
            page.backgroundColor = .white
            slot.backgroundColor = LoomColor(red: 0, green: 0, blue: 1, alpha: 1)
            video.contents = LoomPixelImage.made(width: 2, height: 2, bytesPerRow: 8, pixels: (0..<4).flatMap { _ in [0, 255, 0, 255] as [UInt8] })
            let source = "HStack(spacing: 0) { Rect().fill(\"#ff0000\").frame(width: 20, height: 60) Media(\"view\").frame(width: 30, height: 60)\(protection) Media(\"layer\").frame(width: 30, height: 60)\(protection) }"
            let view = LoomView(document: try LoomCompiler.compile(source), context: context(.standard), frame: page.bounds, media: { element, _ in element.style.image == "view" ? LoomViewSlot(slot) : nil },
                                layers: { $0.style.image == "layer" ? Video(video) : nil }, trust: .app, rendersInitially: false)
            view.hostedLayerFilter = { $0.style.image == "layer" }
            view.backgroundToken = "clear"
            page.addSubview(view)
            try show(page)
            let anchor = try XCTUnwrap(InteractionContentAnchor(region: { .init(view: page, rect: page.bounds) }).resolve()), image = try XCTUnwrap(anchor.transitionImage()?.cgImage)
            let shown = [10, 35, 65].map { x in Array(image.pixels[30 * image.bytesPerRow + x * 4 ..< 30 * image.bytesPerRow + x * 4 + 4]) }
            let white: [UInt8] = [255, 255, 255, 255]
            XCTAssertEqual(shown, isProtected ? [white, white, white] : [[0, 0, 255, 255], [255, 0, 0, 255], [0, 255, 0, 255]])
        }
    }

    private final class Video: LoomHostedLayer {
        let mountLayer: LoomHostLayer
        init(_ layer: SimpleLayer) { mountLayer = layer }
        func mount(in host: LoomHost?) {}
        func update(_ element: Element, size: CGSize, scale: CGFloat, space: LoomColorSpace, theme: LoomTheme) {}
    }

    func testAnOverlayCountsTheDrawnFramesOfItsShader() throws {
        XCTAssertTrue(LoomShaders.isAvailable)
        let document = try LoomCompiler.compile("""
        state on = true
        Rect().fill(.accent).frame(width: 40, height: 40).layerEffect(on ? "scatter" : null, [4], [0.5], [1, 0], [40], null, [0.2, 0.3], animated: true, clock: ["since": 1000000000000.0]).id("effect")
        """)
        let host = LoomLayerHost(document: document, size: CGSize(width: 40, height: 40), trust: .app), page = LoomHostView(frame: CGRect(x: 30, y: 20, width: 100, height: 100)), below = LoomHostView(frame: page.bounds)
        below.backgroundColor = .white
        page.addSubview(below)
        try XCTUnwrap(page.layer).addSublayer(host.layer)
        XCTAssertEqual(host.shownShaderFrames(id: "effect"), 0)
        try show(page)
        guard case let .list(views)? = stage.screen.runtime.value(of: "views"), let top = views.last?.fields else { return XCTFail() }
        XCTAssertEqual(top["hosts"], .bool(true))
        XCTAssertEqual(top["x"], .double(30))
        XCTAssertEqual(top["y"], .double(20))
        let before = host.shownShaderFrames(id: "effect")
        XCTAssertGreaterThan(before, 0)
        draw()
        XCTAssertEqual(host.shownShaderFrames(id: "effect"), before + 1)
        XCTAssertEqual(host.shownShaderFrames(id: "missing"), 0)
        host.layer.removeFromSuperlayer()
        draw()
        XCTAssertFalse(stage.screen.nestedScreens.contains { $0 === host.view.surface })
    }

    private final class Sticker: LoomOverlayEffect, LoomNativeContentProvider {
        let nativeContent: LoomHostLayer = SimpleLayer()
        init() { layer.contents = LoomPixelImage.made(width: 2, height: 2, bytesPerRow: 8, pixels: [UInt8](repeating: 255, count: 16)) }
        func play(finished: @escaping () -> Void) {}
    }

    func testAnEffectOfTheHostIsDrawnOverItsDocument() throws {
        let source = """
        import effects
        on go() { effects.play("burst", "row", ["size": 20]) }
        ZStack(alignment: .topLeading) { Rect().frame(width: 40, height: 40).offset(x: 10, y: 30).onTap { effects.play("burst", "row", ["size": 20]) }.id("row") }.frame(width: 100, height: 100, alignment: .topLeading)
        """
        let view = LoomView(document: try LoomCompiler.compile(source), context: LoomUIContext(theme: .light, localize: { $0 }), frame: CGRect(x: 100, y: 200, width: 100, height: 100), trust: .app)
        try show(view)
        view.overlayEffects = { _, _ in Sticker() }
        try click("row", in: view)
        let drawn = shown("picture")
        XCTAssertEqual(drawn.count, 1)
        XCTAssertEqual(drawn.first?["x"], .double(120))
        XCTAssertEqual(drawn.first?["y"], .double(240))
        XCTAssertEqual((view.surface as? Screen)?.overlayEffects.count, 0)
        view.contentLayer.zPosition = 1
        draw()
        XCTAssertEqual(shown("id").last?["picture"], drawn.first?["picture"])
        view.overlayEffects = nil
        (view.surface as? Screen)?.painter.art = { _, _, _ in true }
        XCTAssertTrue(view.handle("go"))
        draw()
        XCTAssertEqual((view.surface as? Screen)?.overlayEffects.count, 1)
    }

    private final class Pictures: LoomImageSource {
        var asked: [String] = []
        var deliver: ((LoomPixelImage?, Bool) -> Void)?
        func handles(_ name: String) -> Bool { name.hasPrefix("peer:") }
        func loadImage(_ name: String, size: CGSize, scale: CGFloat, update: @escaping (LoomPixelImage?, Bool) -> Void) -> LoomImageRequest? {
            asked.append("\(name) \(Int(size.width))")
            deliver = update
            return LoomImageRequest {}
        }
    }

    func testAHostedDocumentGetsPicturesFromItsHostOnce() throws {
        let pictures = Pictures()
        let view = LoomView(document: try LoomCompiler.compile("Rect().frame(width: 40, height: 40)"), context: LoomUIContext(theme: .light, localize: { $0 }), frame: CGRect(x: 0, y: 0, width: 40, height: 40), images: pictures, trust: .app)
        try show(view)
        let surface = try XCTUnwrap(view.surface as? Screen), size = CGSize(width: 20, height: 20)
        XCTAssertNil(surface.images.host?("other", size))
        XCTAssertNil(surface.images.host?("peer:1", size))
        XCTAssertNil(surface.images.host?("peer:1", size))
        XCTAssertEqual(pictures.asked, ["peer:1 20"])
        pictures.deliver?(LoomPixelImage.made(width: 1, height: 1, bytesPerRow: 4, pixels: [1, 2, 3, 255]), false)
        XCTAssertNotNil(surface.images.host?("peer:1", size))
        for _ in 0..<121 { stage.arrange(in: self.size, scale: 1, time: 0) }
        XCTAssertNil(surface.images.host?("peer:1", size))
        XCTAssertEqual(pictures.asked.count, 2)
    }

    func testAnEditorOfAViewTakesKeysTextCompositionsAndPresses() throws {
        prepareDesktopText()
        let view = LoomView(document: try LoomCompiler.compile("state name = \"\"\nTextField(text: $name).fillWidth().frame(height: 40).id(\"field\")"), frame: CGRect(x: 20, y: 60, width: 200, height: 100), trust: .app)
        let plain = LoomView(document: try LoomCompiler.compile("Rect().fillWidth().fillHeight()"), frame: CGRect(x: 20, y: 200, width: 200, height: 100), trust: .app)
        try show(view)
        window.root.addSubview(plain)
        let editor = LoomTypesetEditor(), copy = Screen.copy
        var copied = ""
        Screen.copy = { copied = $0; return true }
        defer { Screen.copy = copy }
        editor.attach(to: plain)
        settle()
        XCTAssertFalse(stage.isTyping)
        XCTAssertTrue(view.focusField(id: "field"))
        settle()
        XCTAssertTrue(stage.screen.editing)
        for kind: UInt32 in 1...2 { mouse(kind, 60, 220, 0, 1, 0) }
        settle()
        XCTAssertFalse(stage.screen.editing)
        XCTAssertTrue(stage.isTyping)
        let session = Screen.nextSession() - 1
        XCTAssertFalse(stage.takesText(0, session: session + 1, range: nil, text: "x", selected: nil))
        XCTAssertTrue(stage.takesText(0, session: session, range: nil, text: "one two", selected: nil))
        XCTAssertTrue(stage.takesText(1, session: session, range: nil, text: "ni", selected: 2..<2))
        draw()
        XCTAssertEqual(editor.markedRange, NSRange(location: 7, length: 2))
        XCTAssertEqual(stage.caret(session, 9..<9), plain.convert(editor.caretRect(at: 9), to: nil))
        XCTAssertTrue(stage.takesText(0, session: session, range: nil, text: "", selected: nil))
        XCTAssertEqual(editor.string, "one two")
        func press(_ name: String, _ modifiers: UInt32 = 0) throws { key(0, UInt32(try XCTUnwrap(Screen.keys.firstIndex(of: name))), modifiers) }
        try press("backspace")
        try press("enter")
        XCTAssertEqual(editor.string, "one tw\n")
        try press("a", 2 | 16)
        try press("c", 2 | 16)
        XCTAssertEqual(copied, "one tw\n")
        XCTAssertTrue(stage.takesText(4, session: session, range: nil, text: "one two", selected: nil))
        func point(_ index: Int) -> CGPoint {
            let caret = plain.convert(editor.caretRect(at: index), to: nil)
            return CGPoint(x: caret.minX, y: caret.midY)
        }
        mouse(1, Float(point(4).x), Float(point(4).y), 0, 1, 0)
        mouse(0, Float(point(7).x), Float(point(7).y), 1, 1, 0)
        mouse(4, 0, 0, 0, 0, 0)
        XCTAssertEqual(editor.selection, NSRange(location: 4, length: 3))
        XCTAssertFalse(window.isPressingText)
        XCTAssertEqual(stage.index(session, point(3)), 3)
        XCTAssertTrue(stage.publishText(on: stage.screen))
        window.makeFirstResponder(nil)
        settle()
        XCTAssertFalse(stage.isTyping)
        XCTAssertFalse(stage.publishText(on: stage.screen))
        XCTAssertNil(stage.caret(session))
    }

    private func typedEditor() throws -> (editor: LoomTypesetEditor, session: UInt32) {
        prepareDesktopText()
        let view = LoomView(document: try LoomCompiler.compile("Rect().fillWidth().fillHeight()"), frame: CGRect(x: 20, y: 200, width: 200, height: 100), trust: .app)
        try show(view)
        let editor = LoomTypesetEditor()
        editor.attach(to: view)
        window.makeFirstResponder(view)
        settle()
        return (editor, Screen.nextSession() - 1)
    }

    func testACompositionThatTheProgramEndsStartsANewInputSession() throws {
        let typed = try typedEditor(), editor = typed.editor
        var session = typed.session
        defer { editor.detach() }
        for (kind, text) in [(UInt32(1), "ni"), (1, "nih"), (0, "one "), (1, "hao"), (1, ""), (1, "ma")] {
            XCTAssertTrue(stage.takesText(kind, session: session, range: nil, text: text, selected: nil), text)
            settle()
        }
        XCTAssertEqual(editor.string, "one ma")
        editor.setAttributedText(NSAttributedString(string: "draft", attributes: editor.typingAttributes))
        settle()
        XCTAssertFalse(stage.takesText(1, session: session, range: nil, text: "mao", selected: nil))
        XCTAssertEqual(editor.string, "draft")
        session = Screen.nextSession() - 1
        XCTAssertTrue(stage.publishText(on: stage.screen))
        XCTAssertTrue(stage.takesText(0, session: session, range: nil, text: " two", selected: nil))
        settle()
        XCTAssertTrue(stage.takesText(0, session: session, range: nil, text: "!", selected: nil))
        XCTAssertEqual(editor.string, "draft two!")
    }

    func testWhatTheInputMethodTypesIsPublishedBeforeTheNextFrame() throws {
        let (editor, session) = try typedEditor()
        defer { editor.detach() }
        var published: [String] = []
        stage.onFieldSync = { published.append("\($0.string) \($0.markedRange.length)") }
        XCTAssertTrue(stage.takesText(1, session: session, range: nil, text: "ni hao", selected: nil))
        XCTAssertTrue(stage.takesText(0, session: session, range: nil, text: "你好", selected: nil))
        XCTAssertEqual(published, ["ni hao 6", "你好 0"])
        XCTAssertEqual(editor.string, "你好")
    }

    func testAnEditorAndSelectedTextShareThePressesAndTheKeys() throws {
        prepareDesktopText()
        let words = LoomView(document: try LoomCompiler.compile("VStack(spacing: 0) { Text(\"plain words\").id(\"words\").selectable() }"), frame: CGRect(x: 20, y: 60, width: 200, height: 100), trust: .app)
        let plain = LoomView(document: try LoomCompiler.compile("Rect().fillWidth().fillHeight()"), frame: CGRect(x: 20, y: 200, width: 200, height: 100), trust: .app)
        try show(words)
        window.root.addSubview(plain)
        let editor = LoomTypesetEditor(), copy = Screen.copy
        var copied: [String] = []
        Screen.copy = { copied.append($0); return true }
        defer { Screen.copy = copy }
        editor.attach(to: plain)
        editor.setAttributedText(NSAttributedString(string: "one two", attributes: editor.typingAttributes))
        settle()
        func press(_ name: String, _ modifiers: UInt32 = 0) throws { key(0, UInt32(try XCTUnwrap(Screen.keys.firstIndex(of: name))), modifiers) }
        for kind: UInt32 in 1...2 { mouse(kind, 60, 220, 0, 1, 0) }
        settle()
        XCTAssertTrue(stage.isTyping)
        editor.select(NSRange(location: 0, length: 3))
        let place = words.convert(words.rect(of: try XCTUnwrap(words.element(id: "words"))), to: nil)
        mouse(1, Float(place.minX + 1), Float(place.midY), 0, 1, 0)
        XCTAssertTrue(stage.isTyping)
        mouse(0, Float(place.maxX - 1), 220, 1, 1, 0)
        XCTAssertEqual(words.selectedText, "plain words")
        XCTAssertFalse(stage.isTyping)
        mouse(2, Float(place.maxX - 1), 220, 0, 1, 0)
        mouse(0, Float(place.minX + 1), 220, 0, 1, 0)
        XCTAssertEqual(words.selectedText, "plain words")
        XCTAssertEqual(editor.selection, NSRange(location: 0, length: 3))
        try press("c", 2 | 16)
        XCTAssertEqual(copied, ["plain words"])

        window.makeFirstResponder(plain)
        settle()
        try press("c", 2 | 16)
        XCTAssertEqual(copied, ["plain words", "one"])
        words.setTextSelection(words.element(id: "words"), NSRange(location: 0, length: 5))
        mouse(1, Float(place.midX), Float(place.midY), 1, 1, 0)
        XCTAssertTrue(stage.screen.showsMenu)
        try press("right")
        XCTAssertEqual(editor.selection, NSRange(location: 0, length: 3))
        try press("escape")
        XCTAssertFalse(stage.screen.showsMenu)
        try press("right")
        XCTAssertEqual(editor.selection, NSRange(location: 3, length: 0))
    }

    func testAHostedTextKeepsTheLayoutOfItsHost() throws {
        let registry = LoomHostText(limit: 1, keepsTextForRegistration: true), font = LoomFont.systemFont(ofSize: 10)
        let shaper = LoomTextShapers.current
        LoomTextShapers.current = LoomEstimatedTextShaper()
        defer { LoomTextShapers.current = shaper }
        var revealed = 0
        let label = LoomCoreTextBackend.Label("open the secret", font: font, color: .black), line = try XCTUnwrap(label.layout(width: 1000))
        let layout = try XCTUnwrap(label.hostLayout(lines: line.lines, origins: line.origins, size: CGSize(width: 90, height: 33), lineHeight: line.lineHeight, paletteIdentity: 0,
                                                    fills: [(CGRect(x: 0, y: 0, width: 5, height: 5), .black)], spoilers: [(NSRange(location: 9, length: 6), CGRect(x: 50, y: 0, width: 40, height: 33))],
                                                    onSpoilerReveal: { revealed += 1 }))
            .withLinks([(NSRange(location: 0, length: 4), "loom:open")], paletteIdentity: 0).withFixedColors()
        func spans() -> Value { LoomHostText.spans(id: "label", generation: registry.register("label", layout), text: "open the secret") }
        let source = "state text = nil\nVStack { Text(spans: text).id(\"label\") }"
        let view = LoomView(document: try LoomCompiler.compile(source), context: LoomUIContext(theme: .light, localize: { $0 }), initialState: ["text": spans()],
                            frame: CGRect(x: 0, y: 0, width: 200, height: 100), trust: .app, hostTextRegistry: registry)
        try show(view)
        let element = try XCTUnwrap(view.element(id: "label")), screen = try XCTUnwrap(view.surface as? Screen)
        XCTAssertEqual(element.frame.size, CGSize(width: 90, height: 33))
        let text = try XCTUnwrap(screen.type.hosted(element))
        XCTAssertEqual(text.steps.map { step -> String in
            if case let .letters(piece) = step { return piece.span.text }
            return "fill"
        }, ["open the ", "fill"])
        XCTAssertEqual(screen.type.links(element).map(\.target), ["loom:open"])
        XCTAssertEqual(screen.type.marks(element, at: CGPoint(x: 3, y: 6), slop: 2).compactMap(\.link), ["loom:open"])
        XCTAssertEqual(screen.type.marks(element, at: CGPoint(x: 60, y: 6)).map(\.spoiler), [true])
        text.reveal?()
        XCTAssertEqual(revealed, 1)
        registry.removeAll()
        XCTAssertNil(screen.type.hosted(element))
        let stranger = LoomView(document: try LoomCompiler.compile(source), context: LoomUIContext(theme: .light, localize: { $0 }), initialState: ["text": spans()],
                                frame: CGRect(x: 0, y: 0, width: 200, height: 100), hostTextRegistry: registry)
        XCTAssertNil(stranger.hostText(spans()))
    }

    func testAHostSelectsTextAndDecidesWhatIsCopied() throws {
        prepareDesktopText()
        let registry = LoomHostText(limit: 2, keepsTextForRegistration: true), font = LoomFont.systemFont(ofSize: 20)
        let label = LoomCoreTextBackend.Label("caf\u{e9} \u{1F600} open it", font: font, color: .black)
        let layout = try XCTUnwrap(label.layout(width: 1000)).withLinks([(NSRange(location: 8, length: 4), "loom:open")], paletteIdentity: 0).withFixedColors()
        let spans = LoomHostText.spans(id: "label", generation: registry.register("label", layout), text: label.string)
        let source = "state text = nil\nVStack(spacing: 0) { Text(spans: text).id(\"hosted\").selectable() Text(\"plain words\").id(\"plain\").selectable() Text(\"fixed\").id(\"fixed\") }"
        let view = LoomView(document: try LoomCompiler.compile(source), context: LoomUIContext(theme: .light, localize: { $0 }), initialState: ["text": spans],
                            frame: CGRect(x: 0, y: 0, width: 200, height: 100), trust: .app, hostTextRegistry: registry)
        try show(view)
        let hosted = try XCTUnwrap(view.element(id: "hosted")), plain = try XCTUnwrap(view.element(id: "plain")), screen = try XCTUnwrap(view.surface as? Screen)
        view.setTextSelection(hosted, NSRange(location: 5, length: 2))
        XCTAssertEqual(view.selectedTextRange, NSRange(location: 5, length: 2))
        XCTAssertEqual(view.selectedText, "\u{1F600}")
        XCTAssertTrue(view.hasTextSelection(in: hosted))
        view.setTextSelection(hosted, NSRange(location: 5, length: 40))
        XCTAssertEqual(view.selectedText, "\u{1F600}")
        view.setTextSelection(plain, NSRange(location: 6, length: 5))
        XCTAssertEqual(view.selectedText, "words")
        XCTAssertFalse(view.hasTextSelection(in: hosted))
        view.clearTextSelection(in: hosted)
        XCTAssertEqual(view.selectedText, "words")
        view.clearTextSelection()
        XCTAssertNil(view.selectedTextRange)

        let place = view.rect(of: hosted), link = try XCTUnwrap(screen.type.links(hosted).first).frame
        let middle = CGPoint(x: place.minX + link.midX, y: place.minY + link.midY)
        XCTAssertNil(view.nativeParagraphLink(at: middle))
        view.nativeParagraphText = label
        XCTAssertEqual(view.nativeParagraphLink(at: middle)?.target, "loom:open")
        XCTAssertEqual(try XCTUnwrap(view.nativeParagraphLink(at: middle)).frame.midX, middle.x, accuracy: 0.5)
        XCTAssertEqual(view.nativeParagraphWordRange(at: middle), NSRange(location: 8, length: 4))
        screen.down(CGPoint(x: place.maxX - 3, y: place.midY), button: 0, clicks: 2, modifiers: 0)
        screen.up(CGPoint(x: place.maxX - 3, y: place.midY), button: 0, clicks: 2, modifiers: 0)
        XCTAssertEqual(view.selectedText, "it")

        var copied: [String] = []
        view.copyText = {
            copied.append($0)
            return true
        }
        screen.key("c", modifiers: 4)
        XCTAssertEqual(copied, ["it"])
        var permits = true
        view.permitsTextSelection = { permits }
        permits = false
        XCTAssertNil(view.selectedText)
        view.setTextSelection(plain, NSRange(location: 0, length: 5))
        permits = true
        XCTAssertEqual(view.selectedText, "it")
        view.permitsTextSelection = { false }
        view.permitsTextSelection = nil
        XCTAssertNil(view.selectedText)
    }

    private func withNewDocument(_ set: (LoomView) -> Void) throws -> (view: LoomView, label: Element) {
        let source = "Text(\"words\").selectable().id(\"label\")"
        let view = LoomView(document: try LoomCompiler.compile(source), context: context(.standard), frame: CGRect(origin: .zero, size: size), trust: .app)
        try show(view)
        set(view)
        view.update(context: context(.standard), document: try LoomCompiler.compile("state next = 1\n" + source))
        settle()
        return (view, try XCTUnwrap(view.element(id: "label")))
    }

    func testAHostStillForbidsSelectingTextAfterItsDocumentChanges() throws {
        let (view, label) = try withNewDocument { $0.permitsTextSelection = { false } }
        view.setTextSelection(label, NSRange(location: 0, length: 5))
        view.permitsTextSelection = nil
        XCTAssertNil(view.selectedText)
        view.setTextSelection(label, NSRange(location: 0, length: 5))
        XCTAssertEqual(view.selectedText, "words")
    }

    func testAHostStillColorsTheSelectionAfterItsDocumentChanges() throws {
        GlassHost.capturing = true
        defer { GlassHost.capturing = false }
        var asked: [String] = []
        let (view, label) = try withNewDocument {
            $0.textSelectionColor = { element in
                asked.append(element.style.id)
                return nil
            }
        }
        XCTAssertEqual(asked, [])
        view.setTextSelection(label, NSRange(location: 0, length: 5))
        _ = view.snapshotImage(scale: 1)
        XCTAssertEqual(Set(asked), ["label"])
    }

    func testAHostStillChoosesThePointerAfterItsDocumentChanges() throws {
        var asked: [CGPoint] = []
        let view = try withNewDocument {
            $0.setPointerCursor { point in
                asked.append(point)
                return "pointingHand"
            }
        }.view
        asked = []
        let point = view.convert(CGPoint(x: 300, y: 500), to: nil)
        mouse(0, Float(point.x), Float(point.y), 0, 1, 0)
        draw(after: 0.5)
        XCTAssertEqual(Set(asked.map(\.x)), [300])
    }

    func testRowsTheHostChangesMoveToTheirPlaces() throws {
        let source = "state rows = [1, 2, 3]\nVStack(spacing: 0) { for row in rows key row { Rect().fill(\"#ff0000\").frame(width: 40, height: 20).id(\"row-\\(row)\") } }"
        let view = LoomView(document: try LoomCompiler.compile(source), context: context(.standard), frame: CGRect(x: 0, y: 0, width: 40, height: 60), trust: .app)
        try show(view)
        let screen = try XCTUnwrap(view.surface as? Screen), policy = LoomRowMotionPolicy(document: try LoomCompiler.compile("""
        meta duration = 0.4
        meta curve = "linear"
        state entryDirectives = map(range(128), n => (floor(n / 4) % 2 == 1 ? 1 : 0) + (floor(n / 32) % 2 == 1 ? 4 : 0))
        Spacer()
        """))
        XCTAssertEqual(policy.duration, 0.4)
        let start = screen.clock.now + 1
        for clock in [screen.clock, stage.screen.clock] { clock.uptime = { 0 } }
        stage.screen.frame(size, scale: 1, time: start)
        let motion = LoomRowMotion(policy: policy)
        func rows() -> [AnyHashable: Element] { Dictionary(uniqueKeysWithValues: (1...4).compactMap { row in view.element(id: "row-\(row)").map { (AnyHashable(row), $0) } }) }
        motion.begin(view: view, removing: [2], rows: rows)
        XCTAssertTrue(motion.isActive)
        view.runtime.set("rows", .list([.int(4), .int(1), .int(3)]))
        view.updateNow()
        motion.end(LoomRowMotionPlan(slides: true, fadeIn: [4], fadeOut: [2]), view: view, rows: rows)
        XCTAssertFalse(motion.isActive)
        func top(_ row: Int) throws -> CGFloat { screen.shownFrame(of: try XCTUnwrap(view.element(id: "row-\(row)"))).frame.minY }
        func arrange(_ time: Double) { stage.screen.frame(size, scale: 1, time: start + time) }
        arrange(0)
        XCTAssertEqual([try top(1), try top(3), try top(4)], [0, 40, 0])
        XCTAssertFalse(screen.painter.rowMoves.isEmpty)
        arrange(0.2)
        XCTAssertEqual(try top(1), 10, accuracy: 0.5)
        XCTAssertEqual(screen.painter.rowMoves.pose(of: try XCTUnwrap(view.element(id: "row-4")), at: screen.clock.now)?.opacity ?? 0, 0.6, accuracy: 0.3)
        motion.begin(view: view, rows: rows)
        view.runtime.set("rows", .list([.int(1), .int(3)]))
        view.updateNow()
        motion.end(LoomRowMotionPlan(slides: true), view: view, rows: rows)
        XCTAssertEqual(try top(1), 10, accuracy: 0.5)
        arrange(0.7)
        arrange(0.8)
        XCTAssertEqual([try top(1), try top(3)], [10, 30])
        XCTAssertTrue(screen.painter.rowMoves.isEmpty)
    }

    func testAPictureOfTheHostFliesToItsPlace() throws {
        let source = "state shown = false\nVStack(spacing: 0) { if shown { Rect().frame(width: 40, height: 40).flightTarget(\"photo\", hold: 0.2).id(\"photo\") } }"
        let view = LoomView(document: try LoomCompiler.compile(source), context: context(.standard), frame: CGRect(x: 0, y: 0, width: 100, height: 100), trust: .app)
        try show(view)
        let window = try XCTUnwrap(view.window), layer = SimpleLayer()
        let image = try XCTUnwrap(LoomBitmap.image([UInt8](repeating: 255, count: 16), width: 2, height: 2, bytesPerRow: 8, space: LoomRasterSpace.sRGB))
        XCTAssertFalse(LoomFlights.launch(LoomFlightLaunch(id: "photo", frame: .zero), in: window))
        XCTAssertTrue(LoomFlights.launch(LoomFlightLaunch(id: "photo", frame: CGRect(x: 50, y: 50, width: 20, height: 20), snapshot: image, conceals: layer), in: window))
        XCTAssertTrue(LoomFlights.isPending("photo", in: window))
        XCTAssertTrue(layer.isHidden)
        LoomFlights.cancel("photo", in: window, animated: false)
        XCTAssertFalse(LoomFlights.isActive("photo", in: window))
        XCTAssertFalse(layer.isHidden)
    }

    func testAProtectedHostKeepsTheWindowOutOfCaptures() throws {
        let holder = LoomHostView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        let view = LoomView(document: try LoomCompiler.compile("VStack { Rect().fillWidth().fillHeight().id(\"photo\").flightSource(\"photo\") }"), context: context(.standard), frame: holder.bounds, trust: .app)
        holder.addSubview(view)
        try show(holder)
        let screen = try XCTUnwrap(view.surface as? Screen), photo = try XCTUnwrap(view.element(id: "photo"))
        XCTAssertFalse(stage.screen.showsGuarded)
        XCTAssertNotNil(FlightPicture.taken(of: photo, in: screen))
        holder.preventsCapture = true
        stage.arrange(in: size, scale: 1, time: 0)
        stage.screen.frame(size, scale: 1, time: 0)
        XCTAssertTrue(stage.screen.showsGuarded)
        XCTAssertNil(FlightPicture.taken(of: photo, in: screen))
        holder.isHidden = true
        stage.arrange(in: size, scale: 1, time: 0)
        stage.screen.frame(size, scale: 1, time: 0)
        XCTAssertFalse(stage.screen.showsGuarded)
    }

    func testTheHostHearsActionsInsideItsText() throws {
        prepareDesktopText()
        let registry = LoomHostText(limit: 1, keepsTextForRegistration: true), label = LoomCoreTextBackend.Label("at 1:30 stop", font: LoomFont.systemFont(ofSize: 20), color: .black)
        let layout = try XCTUnwrap(label.layout(width: 1000)).withActions([LoomHostTextAction(range: NSRange(location: 3, length: 4), id: "time", payload: .int(90))]).withFixedColors()
        let spans = LoomHostText.spans(id: "label", generation: registry.register("label", layout), text: label.string)
        let source = "state text = nil\nVStack(spacing: 0) { Text(spans: text).id(\"text\").onTextAction { emit(\"text\", phase, id, payload) } }"
        let view = LoomView(document: try LoomCompiler.compile(source), context: context(.standard), initialState: ["text": spans], frame: CGRect(x: 0, y: 0, width: 200, height: 60), trust: .app, hostTextRegistry: registry)
        try show(view)
        var heard: [String] = []
        view.onEmit = { _, arguments in heard.append(arguments.map { $0.asString ?? String($0.asInt ?? 0) }.joined(separator: " ")) }
        let place = view.rect(of: try XCTUnwrap(view.element(id: "text"))), screen = try XCTUnwrap(view.surface as? Screen)
        let time = CGPoint(x: place.midX, y: place.midY), far = CGPoint(x: place.minX + 2, y: place.midY)
        XCTAssertEqual(view.textAction(at: time)?.id, "time")
        XCTAssertEqual(view.textAction(at: time)?.cursor, "pointingHand")
        XCTAssertNil(view.textAction(at: far))
        screen.move(time, held: false)
        screen.down(time, button: 0, clicks: 1, modifiers: 0)
        screen.up(time, button: 0, clicks: 1, modifiers: 0)
        screen.down(time, button: 1, clicks: 1, modifiers: 0)
        screen.up(time, button: 1, clicks: 1, modifiers: 0)
        screen.move(far, held: false)
        XCTAssertEqual(heard, ["enter time 90", "tap time 90", "menu time 90", "exit time 90"])
        XCTAssertEqual(view.snapshotPicture(in: CGRect(x: 0, y: 0, width: 20, height: 10))?.width, 20)
        XCTAssertEqual(view.renderedImage(ofElement: "text", scale: 2)?.frame, place)
    }

    func testAnImageOfATextHasThePixelsOfTheScreen() throws {
        prepareDesktopText()
        let scale: CGFloat = 2, size = CGSize(width: 240, height: 60), registry = LoomHostText(limit: 1, keepsTextForRegistration: true)
        let font = LoomFont.systemFont(ofSize: 17), slanted = font.italicized(), source = "state text = nil\nVStack(alignment: .leading) { Text(spans: text).id(\"label\") Spacer() }.frame(width: 240, height: 60)"
        for (string, font) in [("Slanted fjord", slanted), ("Joy \u{1F600}\u{1F44D}\u{1F3FD}", font), ("\u{0645}\u{0631}\u{062D}\u{0628}\u{0627} abc", font)] {
            let label = LoomCoreTextBackend.Label(string, font: font, color: .black), layout = try XCTUnwrap(label.layout(width: 1000))
            let view = LoomView(document: try LoomCompiler.compile(source), context: LoomUIContext(theme: .light, localize: { $0 }),
                                initialState: ["text": LoomHostText.spans(id: "label", generation: registry.register("label", layout.withFixedColors()), text: string)],
                                frame: CGRect(origin: .zero, size: size), trust: .app, hostTextRegistry: registry)
            try show(view)
            let origin = view.rect(of: try XCTUnwrap(view.element(id: "label"))).origin
            let shown = try XCTUnwrap(view.snapshotImage(scale: scale)?.pixels)
            let made = try XCTUnwrap(LoomRaster.text(size: size, scale: scale) { label.draw(at: origin) }?.pixels)
            let raised = try XCTUnwrap(LoomRaster.text(size: size, scale: scale, flipped: false) {
                label.draw(at: CGPoint(x: origin.x, y: size.height - origin.y - label.size.height))
            }?.pixels)
            XCTAssertTrue(stride(from: 3, to: shown.count, by: 4).contains { shown[$0] > 128 }, string)
            XCTAssertTrue(made == shown, string)
            XCTAssertTrue(raised == shown, string)
            let isColored = stride(from: 0, to: shown.count, by: 4).contains { shown[$0] != shown[$0 + 2] }
            XCTAssertTrue(!isColored || string.hasPrefix("Joy"), string)
            XCTAssertEqual(hasColorGlyphs(LoomCoreTextBackend.line(string, font: font)), isColored, string)
        }
    }

    func testATurnedViewIsDrawnMirrored() throws {
        prepareDesktopText()
        let view = LoomView(document: try LoomCompiler.compile("HStack(spacing: 0) { Rect().fill(\"#ff0000\").frame(width: 20, height: 40) Spacer() }.fillWidth()"),
                            context: context(.standard), frame: CGRect(x: 0, y: 0, width: 100, height: 40), trust: .app)
        try show(view)
        func isRed(_ x: Int) throws -> Bool {
            let image = try XCTUnwrap(view.snapshotImage(scale: 1)), at = 20 * image.bytesPerRow + x * 4
            return image.pixels[at + 2] > 200 && image.pixels[at + 1] < 60 && image.pixels[at + 3] > 200
        }
        XCTAssertEqual([try isRed(5), try isRed(95)], [true, false])
        view.userInterfaceLayoutDirection = .rightToLeft
        XCTAssertEqual([try isRed(5), try isRed(95)], [false, true])
        XCTAssertEqual((view.surface as? Screen)?.rightToLeft, true)
        view.userInterfaceLayoutDirection = .leftToRight
        XCTAssertEqual([try isRed(5), try isRed(95)], [true, false])
    }

    func testAnOpenPageIsDrawnAndClickedMirroredWhenTheInterfaceTurns() throws {
        defer { LoomView.setInterfaceRightToLeft(false) }
        prepareDesktopText()
        let view = LoomView(document: try LoomCompiler.compile("""
        state clicks = 0
        VStack(spacing: 0) {
            HStack(spacing: 0) { Rect().fill("#ff0000").frame(width: 20, height: 20).onTap { clicks = clicks + 1 } Spacer() }.fillWidth()
            ScrollView(.horizontal) {
                HStack(spacing: 0) { Rect().fill("#ff0000").frame(width: 20, height: 20) Rect().fill("#0000ff").frame(width: 200, height: 20) }
            }.frame(width: 100, height: 20).id("strip")
        }
        """), context: context(.standard), frame: CGRect(x: 0, y: 0, width: 100, height: 40), trust: .app)
        try show(view)
        func reds() throws -> [Bool] {
            let image = try XCTUnwrap(view.snapshotImage(scale: 1))
            return [(5, 10), (95, 10), (5, 30), (95, 30)].map { x, y in
                let at = y * image.bytesPerRow + x * 4
                return image.pixels[at + 2] > 200 && image.pixels[at] < 60 && image.pixels[at + 3] > 200
            }
        }
        XCTAssertEqual(try reds(), [true, false, true, false])
        try XCTUnwrap(view.element(id: "strip")).scrollOffset.x = 50
        view.updateNow()
        XCTAssertEqual(try reds(), [true, false, false, false])
        for (turn, rightToLeft) in [true, false, true].enumerated() {
            LoomView.setInterfaceRightToLeft(rightToLeft)
            XCTAssertEqual((view.surface as? Screen)?.rightToLeft, rightToLeft)
            XCTAssertEqual(try reds(), [!rightToLeft, rightToLeft, !rightToLeft, rightToLeft])
            view.click(at: CGPoint(x: rightToLeft ? 5 : 95, y: 10))
            XCTAssertEqual(view.runtime.value(of: "clicks"), .int(turn))
            view.click(at: CGPoint(x: rightToLeft ? 95 : 5, y: 10))
            XCTAssertEqual(view.runtime.value(of: "clicks"), .int(turn + 1))
        }
    }

    func testNothingOfASecretDocumentIsReadOut() throws {
        let source = """
        state word = "maple"
        VStack(spacing: 0) {
            Text("quiet harbor")
            Text(spans: [["text": "silver path", "link": "loom:open"]])
            Slider(7, min: 0, max: 9).accessibilityLabel("Volume")
            Segments(titles: ["oak", "elm"], selected: 0).frame(width: 200, height: 30)
            TextField(text: $word, placeholder: "Password").frame(width: 100, height: 20)
        }
        """
        let context = LoomUIContext(theme: .light, localize: { $0 })
        let view = LoomView(document: try LoomCompiler.compile(source), context: context, frame: CGRect(x: 0, y: 0, width: 300, height: 300), trust: .app)
        let inner = LoomView(document: try LoomCompiler.compile("VStack { Text(\"river stone\") Button { Text(\"amber leaf\") }.onTap { emit(\"copy\") } }"), context: context,
                             frame: CGRect(x: 0, y: 200, width: 200, height: 80), trust: .app)
        view.addSubview(inner)
        let field = LoomHostView(frame: view.frame)
        field.addSubview(view)
        try show(field)
        func read() -> [String] {
            let text = stage.screen.accessNodes(readsSensitive: true).map { "\($0.label) \($0.value) \($0.help) \($0.link ?? "") \(String(describing: $0.text)) \($0.range?.value ?? 0)" }.joined(separator: "\n")
            return ["quiet", "silver", "loom:open", "7.0", "oak", "elm", "maple", "river", "amber"].filter(text.contains)
        }
        let open = read()
        XCTAssertTrue(Set(open).isSuperset(of: ["quiet", "silver", "loom:open", "7.0", "oak", "maple", "river", "amber"]), "\(open)")
        field.setAccessibilitySubrole(.secureTextField)
        settle()
        XCTAssertEqual(read(), [])
        XCTAssertTrue(stage.screen.accessNodes(readsSensitive: true).contains { $0.role == .secret && $0.label == "Password" })
        field.setAccessibilitySubrole(nil)
        settle()
        XCTAssertEqual(read(), open)
    }

    func testAHostScrollsItsDocumentAndHearsAboutIt() throws {
        let source = "VStack(spacing: 0) { Scroll { Rect().frame(width: 40, height: 400) }.frame(width: 40, height: 40).id(\"list\") }"
        let view = LoomView(document: try LoomCompiler.compile(source), context: LoomUIContext(theme: .light, localize: { $0 }), frame: CGRect(x: 0, y: 0, width: 40, height: 40), trust: .app)
        try show(view)
        var offsets: [CGFloat] = [], ended: [Bool] = []
        let id = view.addScrollObserver { offsets.append($0.scrollOffset.y) }, scroll = try XCTUnwrap(view.firstScroll())
        func arrange() { stage.arrange(in: size, scale: 1, time: 0) }
        arrange()
        XCTAssertTrue(view.scroll(id: "list", toOffset: 50, animated: false) { ended.append($0) })
        arrange()
        XCTAssertEqual(offsets, [50])
        let now = LoomHostMotion.now
        var time = now()
        LoomHostMotion.now = { time }
        defer { LoomHostMotion.now = now }
        view.scroll(scroll, toOffset: 1000, animated: true, duration: 1, timing: .named("linear")) { ended.append($0) }
        time += 0.5
        arrange()
        XCTAssertEqual(scroll.scrollOffset.y, 205, accuracy: 0.01)
        scroll.scrollOffset.y = 100
        arrange()
        XCTAssertEqual(ended, [true, false])
        view.scroll(scroll, toOffset: 1000, animated: true, duration: 1) { ended.append($0) }
        time += 2
        arrange()
        XCTAssertEqual(scroll.scrollOffset.y, 360)
        XCTAssertEqual(ended, [true, false, true])
        view.removeScrollObserver(id)
        let heard = offsets.count
        view.scroll(scroll, by: -10)
        arrange()
        XCTAssertEqual(offsets.count, heard)
    }

    func testAPartFilledByTheHostHasNoGreyStandInBehindIt() throws {
        let source = "VStack(spacing: 0) { Media(\"card\").frame(width: 80, height: 40); Media(\"none\").frame(width: 80, height: 40) }"
        let view = LoomView(document: try LoomCompiler.compile(source), context: context(.standard), frame: CGRect(x: 0, y: 0, width: 80, height: 80), trust: .app)
        view.media = { element, _ in element.style.image == "card" ? LoomHostedControl(LoomHostView()) : nil }
        try show(view)
        func ink() throws -> [UInt8] {
            let image = try XCTUnwrap(view.snapshotImage(scale: 1))
            return [20, 60].map { image.pixels[$0 * image.bytesPerRow + 40 * 4 + 3] }
        }
        XCTAssertEqual(try ink(), [0, 0])
        try XCTUnwrap(view.surface as? Screen).images.host = nil
        let alone = try ink()
        XCTAssertEqual(alone[0], 0)
        XCTAssertGreaterThan(alone[1], 0)
        XCTAssertEqual(view.runtime.root.children.first.map(view.hostsContent), true)
        XCTAssertEqual(view.runtime.root.children.last.map(view.hostsContent), false)
    }

    func testAHostHidesAnElementAndSizesItsMedia() throws {
        let source = "VStack(spacing: 0) { Media(\"card\").id(\"card\") }"
        let view = LoomView(document: try LoomCompiler.compile(source), context: LoomUIContext(theme: .light, localize: { $0 }), frame: CGRect(x: 0, y: 0, width: 200, height: 100), trust: .app)
        view.mediaMeasure = { _, width in CGSize(width: width / 2, height: 30) }
        try show(view)
        XCTAssertEqual(view.element(id: "card")?.frame.size, CGSize(width: 100, height: 30))
        XCTAssertEqual(view.visibleRect, CGRect(x: 0, y: 0, width: 200, height: 100))
        view.setInteractionHidden(true, id: "card")
        stage.arrange(in: size, scale: 1, time: 0)
        view.setInteractionHidden(false, id: "card")
        stage.arrange(in: size, scale: 1, time: 0)
    }

    func testAChildDocumentIsDrawnInItsElementAndTakesItsPresses() throws {
        let source = """
        VStack(spacing: 0, alignment: .leading) {
            Rect().frame(width: 200, height: 30)
            Media("card", state: ["step": 2]).fillWidth().onTap { emit("card") }.id("card")
        }
        """
        let card = """
        state step = 0
        state taps = 0
        Rect().fill(.accent).fillWidth().frame(height: 40).onTap { taps += step }
        """
        let view = LoomView(document: try LoomCompiler.compile(source), context: context(.standard), frame: CGRect(x: 10, y: 0, width: 200, height: 100), trust: .app)
        view.childDocuments["card"] = LoomChildDocument(document: try LoomCompiler.compile(card), trust: .app)
        var events: [String] = []
        view.onEmit = { name, _ in events.append(name) }
        try show(view)
        let child = try XCTUnwrap(view.childView(id: "card")), place = view.rect(of: try XCTUnwrap(view.element(id: "card"))).offsetBy(dx: 10, dy: 0)
        XCTAssertEqual(place.size, CGSize(width: 200, height: 40))
        func documents() -> [[Value?]] { shown("id").filter { $0["hosts"] == .bool(true) }.map { record in ["x", "y", "width", "height"].map { record[$0] } } }
        XCTAssertEqual(documents().count, 2)
        XCTAssertEqual(documents().last, [place.minX, place.minY, place.width, place.height].map { .double(Double($0)) })
        XCTAssertNotNil(child.surface as? Screen)
        try click("card", in: view)
        XCTAssertEqual(child.runtime.value(of: "taps"), .int(2))
        XCTAssertEqual(events, [])
        view.childDocuments = [:]
        settle()
        XCTAssertEqual(documents().count, 1)
    }

    func testAFocusedFieldIsKnownToTheWindow() throws {
        let source = "state name = \"\"\nVStack { TextField(text: $name).frame(width: 40, height: 20).id(\"name\") }"
        let view = LoomView(document: try LoomCompiler.compile(source), context: LoomUIContext(theme: .light, localize: { $0 }), frame: CGRect(x: 0, y: 0, width: 40, height: 20), trust: .app)
        try show(view)
        XCTAssertTrue(view.hasTextInput)
        XCTAssertFalse(view.hasEnteredText)
        XCTAssertNil(view.focusedFieldId)
        let field = try XCTUnwrap(view.element(id: "name")), screen = try XCTUnwrap(view.surface as? Screen)
        XCTAssertTrue(screen.focus(field, selectAll: false))
        XCTAssertEqual(view.focusedFieldId, "name")
        XCTAssertTrue(view.window?.makeFirstResponder(nil) == true)
        XCTAssertNil(view.focusedFieldId)
        XCTAssertTrue(view.focusField(id: "name"))
        XCTAssertEqual(view.focusedFieldId, "name")
    }

    func testAnActionKnowsTheElementThatWasClicked() throws {
        prepareDesktopText()
        let source = """
        state side = 0
        VStack(spacing: 0) {
            Rect().frame(width: 200, height: 40).onTap { emit("open") }.id("row")
            Rect().frame(width: 200, height: 40).onTap { emit("press") }.tapOnPress().id("selector")
            Segments(titles: ["One", "Two"], binding: $side).frame(width: 200, height: 30).onTap { emit("side") }.id("tabs")
        }
        """
        let view = LoomView(document: try LoomCompiler.compile(source), context: LoomUIContext(theme: .light, localize: { $0 }), frame: CGRect(x: 0, y: 0, width: 200, height: 120), trust: .app)
        var clicked: [String] = []
        view.onEmit = { [weak view] name, _ in clicked.append(name + ":" + (view?.activeElement?.style.id ?? "")) }
        try show(view)
        XCTAssertNil(view.activeElement)
        try click("row", in: view)
        XCTAssertEqual(clicked, ["open:row"])
        XCTAssertTrue(view.activeElement === view.element(id: "row"))
        try click("selector", in: view)
        XCTAssertEqual(clicked, ["open:row", "press:selector"])
        let tabs = view.rect(of: try XCTUnwrap(view.element(id: "tabs"))), other = view.convert(CGPoint(x: tabs.minX + tabs.width * 0.75, y: tabs.midY), to: nil)
        press(other)
        XCTAssertEqual(clicked, ["open:row", "press:selector", "side:tabs"])
    }

    func testLaterClicksOfASequenceDoNotActivateATableRow() throws {
        for (meta, modifier, count) in [("true", "", 1), ("true", ".tapOnPress()", 1), ("false", "", 2)] {
            let source = "meta tableRowPointerActivation = \(meta)\nVStack(spacing: 0) { Rect().frame(width: 200, height: 40).onTap { emit(\"open\") }.onDoubleTap { emit(\"double\") }\(modifier) }"
            let view = LoomView(document: try LoomCompiler.compile(source), context: LoomUIContext(theme: .light, localize: { $0 }), frame: CGRect(x: 0, y: 0, width: 200, height: 40), trust: .app)
            var events: [String] = []
            view.onEmit = { name, _ in events.append(name) }
            try show(view)
            let row = CGPoint(x: 100, y: 20)
            press(row)
            press(row, clicks: 2)
            XCTAssertEqual(events.filter { $0 == "open" }.count, count, meta + modifier)
            XCTAssertEqual(events.filter { $0 == "double" }.count, 1, meta + modifier)
            press(row)
            XCTAssertEqual(events.filter { $0 == "open" }.count, count + 1, meta + modifier)
        }
    }

    func testAHostRevealsARowOnceItIsThereAndShakesAField() throws {
        let source = "state shown = false\nScrollView { VStack(spacing: 0) { Rect().frame(width: 40, height: 400) if shown { Rect().frame(width: 40, height: 40).id(\"late\") } Rect().frame(width: 40, height: 10).id(\"field\") } }.frame(width: 40, height: 100)"
        let view = LoomView(document: try LoomCompiler.compile(source), context: LoomUIContext(theme: .light, localize: { $0 }), frame: CGRect(x: 0, y: 0, width: 40, height: 100), trust: .app)
        try show(view)
        let scroll = try XCTUnwrap(view.firstScroll())
        func settle() {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            draw()
        }
        view.revealWhenReady(id: "late")
        settle()
        XCTAssertEqual(scroll.scrollOffset.y, 0)
        view.runtime.set("shown", .bool(true))
        view.updateNow()
        settle()
        settle()
        XCTAssertGreaterThan(scroll.scrollOffset.y, 300)
        view.shake(id: "field", silent: true)
        settle()
        XCTAssertFalse(try XCTUnwrap(view.surface as? Screen).painter.shakes.isEmpty)
    }

    func testAShakenViewSwingsOnTheStageAndBeepsOnce() throws {
        let view = LoomView(document: try LoomCompiler.compile("Rect().fill(.accent)"), context: context(.standard), frame: CGRect(x: 50, y: 50, width: 100, height: 40)), beep = Screen.beep
        defer { Screen.beep = beep }
        var beeps = 0
        Screen.beep = { beeps += 1 }
        try show(view)
        view.shake()
        view.shake(beep: false)
        XCTAssertEqual(beeps, 1)
        draw(after: 0.05)
        let x = try XCTUnwrap(shown("hosts").first { $0["hosts"] == .bool(true) }?["x"]?.asDouble)
        XCTAssertNotEqual(x, 50)
        XCTAssertEqual(x, 50, accuracy: 3.01)
        settle()
        XCTAssertEqual(shown("hosts").first { $0["hosts"] == .bool(true) }?["x"]?.asDouble, 50)
    }

    func testADeliveredClickReachesTheButtonUnderIt() throws {
        let view = LoomView(document: try LoomCompiler.compile("VStack(spacing: 0) { Rect().frame(width: 100, height: 20) Button(\"Go\") { emit(\"go\") }.frame(width: 100, height: 20) }"), context: context(.standard), frame: CGRect(x: 50, y: 50, width: 100, height: 40))
        var emitted: [String] = []
        view.onEmit = { name, _ in emitted.append(name) }
        try show(view)
        func click(_ y: CGFloat) {
            for kind in [LoomEventKind.primaryDown, .primaryUp] { view.deliver(Click(kind, at: CGPoint(x: 100, y: y))) }
        }
        click(60)
        XCTAssertEqual(emitted, [])
        click(80)
        XCTAssertEqual(emitted, ["go"])
    }

    func testDeliveredModifiersAreThoseTheSystemReports() {
        let all: [LoomModifierFlags] = [.shift, .control, .option, .command]
        for chosen in 0 ..< 16 {
            let flags = LoomModifierFlags(all.enumerated().filter { chosen & 1 << $0.offset != 0 }.map(\.element))
            XCTAssertEqual(Screen.flags(Screen.mask(flags)), flags, "\(chosen)")
        }
        #if os(macOS)
        let shortcut: UInt32 = 8 | 16
        #else
        let shortcut: UInt32 = 2 | 16
        #endif
        for mask in [shortcut, shortcut | 1, shortcut | 4, 2, 5, 0] { XCTAssertEqual(Screen.mask(Screen.flags(mask)), mask) }
    }

    func testTheWindowOnlySaysWhatTheSystemKnows() throws {
        try show(LoomHostView(frame: CGRect(x: 0, y: 0, width: 10, height: 10)))
        XCTAssertNil(window.isOccluded)
        XCTAssertNil(window.visibleScreenFrame)
        for area in [CGRect(x: 0, y: 0, width: 10, height: 10), nil] {
            #if os(Windows)
            XCTAssertTrue(window.setCaptureExclusion(area))
            #else
            XCTAssertEqual(window.setCaptureExclusion(area), area == nil)
            #endif
            stage.arrange(in: size, scale: 1, time: 0)
            XCTAssertEqual(stage.screen.showsGuarded, area != nil)
        }
        let retitle = Desktop.retitle
        defer { Desktop.retitle = retitle }
        var titles: [String] = []
        Desktop.retitle = { titles.append($0) }
        XCTAssertEqual(window.title, "Loom")
        window.title = "Chat"
        XCTAssertEqual(titles, ["Chat"])
        XCTAssertEqual(stage.screen.title, "Chat")
    }

    func testADocumentKeepsItsExactSizeAtEveryScale() throws {
        let own = CGSize(width: 40, height: 33.3), host = LoomLayerHost(document: try LoomCompiler.compile("Rect().fill(.accent)"), size: own, trust: .app), page = LoomHostView(frame: CGRect(origin: .zero, size: size))
        let box = SimpleLayer(frame: CGRect(x: 100, y: 100, width: 100, height: 100))
        box.addSublayer(host.layer)
        try XCTUnwrap(page.layer).addSublayer(box)
        try show(page)
        for step in 1...102 {
            let scale = CGFloat(step) / 103
            box.setAffineTransform(LoomTransform(scaleX: scale, y: scale))
            draw()
            XCTAssertEqual(try XCTUnwrap(shown("hosts").first { $0["hosts"] == .bool(true) }?["scaleX"]?.asDouble), Double(scale), accuracy: 1e-6)
            XCTAssertEqual((host.view.surface as? Screen)?.size, own, "\(scale)")
        }
    }

    func testALayerThatLeavesShrinksWithTheDocumentItHolds() throws {
        let host = LoomLayerHost(document: try LoomCompiler.compile("Rect().fill(.accent)"), size: CGSize(width: 40, height: 40), trust: .app), page = LoomHostView(frame: CGRect(origin: .zero, size: size))
        let box = SimpleLayer(frame: CGRect(x: 100, y: 100, width: 100, height: 100))
        host.layer.frame.origin = CGPoint(x: 20, y: 20)
        box.addSublayer(host.layer)
        try XCTUnwrap(page.layer).addSublayer(box)
        try show(page)
        var ends = 0
        let frames = LoomKeyframes(values: ["scale": [1, 0.01], "opacity": [1, 0]], duration: 0.4, repeatCount: 1, autoreverse: false, delay: 0, timing: .named("linear"))
        box.applyKeyframes(frames, LoomKeyframeMirrorOptions(maximumDuration: 1, maximumRepeats: 1, holdsLastFrame: true)) { [weak box] in
            box?.removeFromSuperlayer()
            ends += 1
        }
        draw(after: 0.2)
        let record = try XCTUnwrap(shown("hosts").first { $0["hosts"] == .bool(true) }), scale = try XCTUnwrap(record["scaleX"]?.asDouble)
        XCTAssertLessThan(scale, 0.6)
        XCTAssertGreaterThan(scale, 0.02)
        XCTAssertEqual(try XCTUnwrap(record["width"]?.asDouble), 40 * scale, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(record["x"]?.asDouble), 150 - 30 * scale, accuracy: 1e-6)
        XCTAssertLessThan(try XCTUnwrap(record["opacity"]?.asDouble), 0.7)
        XCTAssertEqual((host.view.surface as? Screen)?.size, CGSize(width: 40, height: 40))
        settle()
        XCTAssertEqual(ends, 1)
        XCTAssertNil(box.superlayer)
        XCTAssertTrue(shown("hosts").allSatisfy { $0["hosts"] == .bool(false) })
    }

    func testAHostLaysOutItsSubviewsBeforeTheyAreDrawn() throws {
        final class Box: LoomHostView {
            var inset: CGFloat = 10
            override func layout() { subviews.first?.frame = bounds.insetBy(dx: inset, dy: inset) }
        }
        let box = Box(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        box.addSubview(LoomView(document: try LoomCompiler.compile("Rect().fill(.accent)"), context: context(.standard), frame: .zero))
        try show(box)
        XCTAssertEqual(shown("hosts").first { $0["hosts"] == .bool(true) }?["width"]?.asDouble, 80)
        box.inset = 20
        draw()
        XCTAssertEqual(shown("hosts").first { $0["hosts"] == .bool(true) }?["width"]?.asDouble, 80)
        box.needsLayout = true
        draw()
        XCTAssertEqual(shown("hosts").first { $0["hosts"] == .bool(true) }?["width"]?.asDouble, 60)
    }

    func testAViewThatLeavesSpeakingToItsSubviewsIsSilentAndTheyAreNot() throws {
        let outer = LoomView(document: try LoomCompiler.compile("Text(\"Outer\")"), context: context(.standard), frame: CGRect(x: 0, y: 0, width: 200, height: 100))
        let inner = LoomView(document: try LoomCompiler.compile("Text(\"Inner\")"), context: context(.standard), frame: CGRect(x: 0, y: 50, width: 200, height: 40))
        outer.addSubview(inner)
        try show(outer)
        XCTAssertEqual(stage.screen.accessNodes().map(\.label), ["Outer", "Inner"])
        outer.usesAppKitAccessibility = true
        draw()
        XCTAssertEqual(stage.screen.accessNodes().map(\.label), ["Inner"])
    }

    func testAMinimalRevealMeetsItsEdgeInAWindowAndTheWheelEndsTheWait() throws {
        let source = "state count = 400\nScrollView { List(spacing: 0) { for i in range(count) key i { Rect().fill(\"#3366cc\").frame(height: 50).fillWidth().id(\"r\" + str(i)) } } }.fillWidth().fillHeight()"
        let view = LoomView(document: try LoomCompiler.compile(source), context: context(.standard), frame: CGRect(origin: .zero, size: size), trust: .app)
        try show(view)
        let list = try XCTUnwrap(view.firstScroll())
        var ended = 0
        func reveal(_ id: String, _ edge: String, _ previous: String? = nil) {
            view.revealMinimalWhenReady(id: id, edge: edge, previous: previous) { ended += 1 }
            rest()
        }
        func rest() {
            for _ in 0..<3 {
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                draw(after: 0.5)
            }
        }
        func wheel() {
            scroll(200, 300, 0, -30, true)
            draw(after: 0.01)
            _ = stage.endScroll(.ended)
        }
        wheel()
        rest()
        XCTAssertGreaterThan(list.scrollOffset.y, 0)
        for (index, (id, edge, previous, offset)) in ([("r250", "top", nil, 12500), ("r100", "bottom", nil, 4450), ("r200", "top", "r199", 9950), ("r205", "bottom", nil, 9950), ("r0", "bottom", nil, 0)] as [(String, String, String?, CGFloat)]).enumerated() {
            reveal(id, edge, previous)
            XCTAssertEqual(ended, index + 1, id)
            XCTAssertEqual(list.scrollOffset.y, offset, id)
            XCTAssertNotNil(view.element(id: id))
        }
        reveal("r500", "bottom")
        view.updateNow()
        rest()
        XCTAssertEqual(ended, 5)
        view.runtime.set("count", .int(600))
        rest()
        XCTAssertEqual(ended, 6)
        XCTAssertEqual(list.scrollOffset.y, 24450)
        reveal("r900", "bottom")
        XCTAssertEqual(ended, 6)
        wheel()
        XCTAssertEqual(ended, 7)
    }

    func testAHostedDocumentKeepsTheLimitsOfItsHost() throws {
        let view = LoomView(document: try LoomCompiler.compile("Rect().frame(width: 40, height: 40)"), context: LoomUIContext(theme: .light, localize: { $0 }), frame: CGRect(x: 0, y: 0, width: 40, height: 40))
        XCTAssertNil((view.surface as? Screen)?.effectBudget)
        view.effectBudget = .plugin
        XCTAssertEqual((view.surface as? Screen)?.effectBudget, .plugin)
    }

    private func word(_ word: String, of element: Element, in view: LoomView) throws -> CGPoint {
        let screen = try XCTUnwrap(view.surface as? Screen), text = screen.type.selectable(element), range = try XCTUnwrap(text.text.bytes((text.text as NSString).range(of: word)))
        let rect = try XCTUnwrap(text.selectionRects(range).first), origin = view.rect(of: element).origin
        return view.convert(CGPoint(x: origin.x + rect.midX, y: origin.y + rect.midY), to: nil)
    }

    private func press(_ p: CGPoint, clicks: UInt32 = 1, button: UInt32 = 0) {
        for kind: UInt32 in 1...2 { mouse(kind, Float(p.x), Float(p.y), button, clicks, 0) }
        draw()
    }

    private func pressCopyKeys() throws { key(0, UInt32(try XCTUnwrap(Screen.keys.firstIndex(of: "c"))), 18) }

    private func viewOfSelectableText(_ context: LoomUIContext) throws -> (view: LoomView, body: Element) {
        prepareDesktopText()
        let view = LoomView(document: try LoomCompiler.compile("""
        VStack(alignment: .leading, spacing: 10) {
            Text("Read **the** [guide](https://example.com/guide) today", markdown: true).selectable().font(size: 14).id("body")
            Rect().frame(width: 100, height: 20).onTap { emit("tapped") }.id("button")
        }
        """), context: context, frame: CGRect(x: 20, y: 30, width: 360, height: 200), trust: .app)
        try show(view)
        return (view, try XCTUnwrap(view.element(id: "body")))
    }

    func testCopyingFromTheWindowGoesThroughTheCopiersOfTheView() throws {
        let (view, body) = try viewOfSelectableText(LoomUIContext(theme: .light, localize: { $0 })), screen = try XCTUnwrap(view.surface as? Screen), copy = Screen.copy
        var visible: [String] = [], rich: [NSAttributedString] = [], plain: [String] = []
        Screen.copy = {
            visible.append($0)
            return true
        }
        defer { Screen.copy = copy }
        let today = try word("today", of: body, in: view)
        press(today, clicks: 2)
        XCTAssertEqual(view.selectedText, "today")
        try pressCopyKeys()
        XCTAssertEqual(visible, ["today"])
        view.copyText = {
            plain.append($0)
            return true
        }
        try pressCopyKeys()
        XCTAssertEqual(plain, ["today"])
        view.copyAttributedText = {
            rich.append($0)
            return true
        }
        try pressCopyKeys()
        XCTAssertEqual(rich.map(\.string), ["today"])
        XCTAssertEqual(LoomFont.attribute(rich.first?.attribute(.font, at: 0, effectiveRange: nil))?.pointSize, 14)
        press(today, button: 1)
        XCTAssertNotNil(screen.openMenu)
        screen.choose(.copy)
        XCTAssertEqual(rich.map(\.string), ["today", "today"])
        XCTAssertEqual([visible, plain], [["today"], ["today"]])
        view.setTextSelection(body, NSRange(location: 5, length: 9))
        let mixed = try XCTUnwrap(view.selectedAttributedText)
        XCTAssertEqual(mixed.string, "the guide")
        XCTAssertEqual([0, 4].map { LoomFont.attribute(mixed.attribute(.font, at: $0, effectiveRange: nil))?.isBold }, [true, false])
        XCTAssertEqual([0, 4].map { mixed.attribute(.link, at: $0, effectiveRange: nil) != nil }, [false, true])
    }

    func testASecondaryPressOpensTheTextMenuOfTheApp() throws {
        var context = LoomUIContext(theme: .light, localize: { $0 }), menus: [LoomTextMenu] = []
        context.textMenu = { menus.append($1) }
        let (view, body) = try viewOfSelectableText(context), screen = try XCTUnwrap(view.surface as? Screen), today = try word("today", of: body, in: view)
        press(try word("guide", of: body, in: view), button: 1)
        XCTAssertEqual(menus.map(\.text), ["guide"])
        XCTAssertEqual(menus.first?.link, "https://example.com/guide")
        XCTAssertEqual((menus.first?.linkValue as? LoomMarkdownLink)?.target, "https://example.com/guide")
        XCTAssertEqual(menus.first?.event.eventKind, .secondaryDown)
        XCTAssertEqual(view.selectedText, "guide")
        press(today, button: 1)
        XCTAssertEqual(menus.map(\.text), ["guide", "guide"])
        XCTAssertNil(menus.last?.link)
        view.clearTextSelection()
        press(today, button: 1)
        XCTAssertEqual(menus.count, 2)
        press(today, clicks: 2)
        view.originalTextForCopy = { _ in NSAttributedString(string: "Read the guide today", attributes: [.underlineStyle: 1]) }
        view.selectionOnlyTextMenu = { $0 === body }
        press(today, button: 1)
        XCTAssertEqual(menus.last?.selectionRange, NSRange(location: 15, length: 5))
        XCTAssertEqual(menus.last?.selectionOnly, true)
        XCTAssertEqual(menus.last?.attributedText?.attribute(.underlineStyle, at: 0, effectiveRange: nil) as? Int, 1)
        XCTAssertNil(screen.openMenu)
        view.textMenu = nil
        press(today, button: 1)
        XCTAssertNotNil(screen.openMenu)
        XCTAssertEqual(menus.count, 3)
    }

    func testAPressHasItsEventUntilTheDocumentHasAnswered() throws {
        let view = LoomView(document: try LoomCompiler.compile("Rect().frame(width: 100, height: 40).onTap { emit(\"tap\") }.onMenu { emit(\"menu\") }.id(\"button\")"),
                            context: context(.standard), frame: CGRect(origin: .zero, size: size), trust: .app)
        var kinds: [[LoomEventKind?]] = []
        view.onEmit = { [unowned view] _, _ in kinds.append([view.activationEvent?.eventKind, view.menuEvent?.eventKind]) }
        try show(view)
        let frame = view.renderedFrame(try XCTUnwrap(view.element(id: "button"))), point = view.convert(CGPoint(x: frame.midX, y: frame.midY), to: nil)
        press(point)
        press(point, button: 1)
        XCTAssertEqual(kinds, [[.primaryUp, nil], [.secondaryDown, .secondaryDown]])
        XCTAssertNil(view.activationEvent)
        XCTAssertNil(view.menuEvent)
    }

    func testATextPressTakesTheFocusAndLosingItClearsTheSelection() throws {
        let (view, body) = try viewOfSelectableText(LoomUIContext(theme: .light, localize: { $0 })), today = try word("today", of: body, in: view)
        var focus: [Bool] = [], events: [String] = []
        view.onKeyboardFocus = { focus.append($0) }
        view.onEmit = { name, _ in events.append(name) }
        press(today, clicks: 2)
        XCTAssertTrue(view.window?.focusTarget === view)
        XCTAssertEqual(view.selectedText, "today")
        view.preservesTextSelectionOnPress = { $0 === body && $1.style.id == "button" }
        try click("button", in: view)
        XCTAssertEqual(view.selectedText, "today")
        view.preservesTextSelectionOnPress = nil
        try click("button", in: view)
        XCTAssertNil(view.selectedText)
        XCTAssertEqual(events, ["tapped", "tapped"])
        press(today, clicks: 2)
        XCTAssertEqual(view.selectedText, "today")
        view.window?.makeFirstResponder(nil)
        XCTAssertNil(view.selectedText)
        XCTAssertEqual(focus, [true, false])
    }

    func testTheFocusFollowsTheTextThatIsSelectedAndTheEditorThatIsPressed() throws {
        let (view, body) = try viewOfSelectableText(LoomUIContext(theme: .light, localize: { $0 })), today = try word("today", of: body, in: view)
        let plain = LoomView(document: try LoomCompiler.compile("Rect().fillWidth().fillHeight()"), frame: CGRect(x: 20, y: 300, width: 200, height: 100), trust: .app)
        let editor = LoomTypesetEditor(), copy = Screen.copy
        var copied: [String] = []
        Screen.copy = {
            copied.append($0)
            return true
        }
        defer { Screen.copy = copy }
        window.root.addSubview(plain)
        editor.attach(to: plain)
        editor.setAttributedText(NSAttributedString(string: "one two", attributes: editor.typingAttributes))
        settle()
        press(CGPoint(x: 60, y: 320))
        XCTAssertTrue(window.focusTarget === plain)
        press(today)
        XCTAssertTrue(window.focusTarget === plain)
        press(today, clicks: 2)
        XCTAssertTrue(window.focusTarget === view)
        try pressCopyKeys()
        press(CGPoint(x: 60, y: 320))
        XCTAssertTrue(window.focusTarget === plain)
        XCTAssertNil(view.selectedText)
        editor.select(NSRange(location: 0, length: 3))
        try pressCopyKeys()
        XCTAssertEqual(copied, ["today", "one"])

        editor.detach()
        editor.attach(to: view)
        window.makeFirstResponder(view)
        view.setTextSelection(body, NSRange(location: 0, length: 4))
        try pressCopyKeys()
        editor.select(NSRange(location: 0, length: 0))
        try pressCopyKeys()
        XCTAssertEqual(copied, ["today", "one", "one", "Read"])
    }

    func testTheCopyKeysReachTheSelectionAHostKeeps() throws {
        let (view, _) = try viewOfSelectableText(LoomUIContext(theme: .light, localize: { $0 }))
        var held = true, copies = 0
        view.hostedTextSelection = LoomHostedTextSelection(hasSelection: { held }, copy: { copies += 1 }, clear: { held = false })
        try pressCopyKeys()
        XCTAssertEqual(copies, 0)
        view.window?.makeFirstResponder(view)
        try pressCopyKeys()
        XCTAssertEqual(copies, 1)
        view.window?.makeFirstResponder(nil)
        XCTAssertFalse(held)
    }

    func testAHostFollowsTheCardUnderThePointer() throws {
        let source = "ZStack { Rect().fill(\"#ff0000\").frame(width: 200, height: 100).pointerTransform(reference: \"card\", pitch: 6, yaw: 6, perspective: 800).id(\"face\") }.frame(width: 200, height: 100).id(\"card\")"
        let view = LoomView(document: try LoomCompiler.compile(source), context: context(.standard), frame: CGRect(x: 100, y: 100, width: 200, height: 100), trust: .app)
        XCTAssertNil(view.pointerState(of: "face"))
        try show(view)
        var states: [LoomPointerState] = []
        let stop = view.observePointer { view.pointerState(of: "face").map { states.append($0) } }
        XCTAssertEqual(view.pointerState(of: "face"), LoomPointerState())
        XCTAssertNil(view.pointerState(of: "card"))
        mouse(0, 250, 125, 0, 0, 0)
        for _ in 0..<300 { draw(after: 1.0 / 60) }
        XCTAssertGreaterThan(states.count, 10)
        XCTAssertEqual(states.map(\.x), states.map(\.x).sorted())
        let state = try XCTUnwrap(view.pointerState(of: "face"))
        XCTAssertEqual(state, states.last)
        XCTAssertEqual([state.x, state.y, state.hover, state.roll], [0.5, -0.5, 1, 0])
        XCTAssertEqual(state.pitch, 3 * .pi / 180, accuracy: 1e-12)
        XCTAssertEqual(state.yaw, 3 * .pi / 180, accuracy: 1e-12)
        let heard = states.count
        draw(after: 1.0 / 60)
        XCTAssertEqual(states.count, heard)
        view.setPointerRoll(0.2, reference: "card")
        XCTAssertEqual(states.count, heard + 1)
        XCTAssertEqual(states.last?.roll, 0.2)
        XCTAssertEqual(try XCTUnwrap(states.last).yaw, 3 * .pi / 180 + 0.2, accuracy: 1e-12)
        stop()
        view.setPointerRoll(0, reference: "card")
        XCTAssertEqual(states.count, heard + 1)
    }

    func testAnObservedCardAtRestAsksForNoFrames() throws {
        let source = "ZStack { Rect().fill(\"#ff0000\").frame(width: 200, height: 100).pointerTransform(reference: \"card\", pitch: 6, yaw: 6, perspective: 800).id(\"face\") }.frame(width: 200, height: 100).id(\"card\")"
        let view = LoomView(document: try LoomCompiler.compile(source), context: context(.standard), frame: CGRect(x: 100, y: 100, width: 200, height: 100), trust: .app)
        try show(view)
        let card = try XCTUnwrap(view.surface as? Screen), screens = [stage.screen, card]
        var heard = 0
        let stop = view.observePointer { heard += 1 }
        defer { stop() }
        func rests(line: UInt = #line) {
            for screen in screens {
                XCTAssertNil(screen.painter.wake, line: line)
                XCTAssertNil(screen.painter.paced, line: line)
                XCTAssertNil(screen.clock.next, line: line)
                XCTAssertFalse(screen.awaitsFrame, line: line)
            }
            XCTAssertFalse(LoomHostMotion.isRunning, line: line)
        }
        draw(after: 1)
        rests()
        mouse(0, 250, 125, 0, 0, 0)
        draw(after: 1.0 / 60)
        XCTAssertNotNil(card.painter.wake)
        for _ in 0..<300 { draw(after: 1.0 / 60) }
        rests()
        let last = heard
        XCTAssertGreaterThan(last, 10)
        mouse(0, 250, 125, 0, 0, 0)
        rests()
        for _ in 0..<5 { draw(after: 1) }
        rests()
        view.setPointerRoll(0, reference: "card")
        rests()
        XCTAssertEqual(heard, last)
        view.setPointerRoll(0.2, reference: "card")
        XCTAssertTrue(card.awaitsFrame)
        draw(after: 1.0 / 60)
        rests()
        view.setPointerRoll(0.2, reference: "card")
        rests()
        XCTAssertEqual(heard, last + 1)
    }

    func testAHostedDocumentLeavesThePointerToItsHost() throws {
        let view = LoomView(document: try LoomCompiler.compile("Rect().frame(width: 40, height: 40)"), context: LoomUIContext(theme: .light, localize: { $0 }), frame: CGRect(x: 100, y: 100, width: 40, height: 40), trust: .app)
        var points: [CGPoint] = [], wheels = 0
        view.onHostPrimaryPointer = { event, point in
            points.append(point)
            return event.eventKind == .primaryDown
        }
        view.onHostScrollWheel = { _ in
            wheels += 1
            return true
        }
        try show(view)
        XCTAssertTrue(stage.takesMouse(1, CGPoint(x: 110, y: 120), button: 0))
        XCTAssertFalse(stage.takesMouse(2, CGPoint(x: 110, y: 120), button: 0))
        XCTAssertFalse(stage.takesMouse(1, CGPoint(x: 10, y: 10), button: 0))
        XCTAssertEqual(points, [CGPoint(x: 10, y: 20), CGPoint(x: 10, y: 20)])
        XCTAssertTrue(stage.takesScroll(CGPoint(x: 110, y: 120), dx: 0, dy: 5))
        XCTAssertEqual(wheels, 1)
    }

    func testAViewThatDeclinesThePointerLeavesWheelAndPressToTheViewBelow() throws {
        func hosted(_ source: String) throws -> LoomView {
            LoomView(document: try LoomCompiler.compile(source), context: context(.standard), frame: CGRect(origin: .zero, size: size), trust: .app)
        }
        let list = try hosted(#"Scroll { VStack { for i in range(40) key i { Rect().fillWidth().frame(height: 50).onTap { emit("tap", i) } } } }.id("feed").fillWidth().fillHeight()"#)
        let cover = try hosted("Rect().frame(width: 40, height: 40)"), holder = LoomHostView(frame: CGRect(origin: .zero, size: size))
        var taps = 0, declines = true
        list.onEmit = { _, _ in taps += 1 }
        cover.hostHitTest = { _, fallback in declines ? nil : fallback() }
        [list, cover].forEach(holder.addSubview)
        try show(holder)
        let feed = try XCTUnwrap(list.scrollElement(id: "feed")), p = CGPoint(x: 200, y: 300)
        func use() {
            stage.screen.scroll(p, dx: 0, dy: -30, precise: true)
            stage.screen.down(p, button: 0, clicks: 1, modifiers: 0)
            stage.screen.up(p, button: 0, clicks: 1, modifiers: 0)
        }
        use()
        XCTAssertEqual([feed.scrollOffset.y, CGFloat(taps)], [30, 1])
        declines = false
        use()
        XCTAssertEqual([feed.scrollOffset.y, CGFloat(taps)], [30, 1])
    }

    func testOnlyTheBackgroundOfAWindowMovesIt() throws {
        let source = #"VStack(spacing: 0) { Rect().frame(width: 400, height: 50); Text("Tap").frame(width: 400, height: 50).onTap { emit("tap") }; Scroll { Rect().frame(width: 100, height: 900) }.frame(width: 400, height: 100) }.frame(width: 400, height: 600)"#
        try show(LoomView(document: try LoomCompiler.compile(source), context: context(.standard), frame: CGRect(origin: .zero, size: size), trust: .app))
        XCTAssertEqual([225, 275, 350].map { stage.screen.isBackground(at: CGPoint(x: 200, y: $0)) }, [true, false, false])
    }

    func testAHostHearsThePointerOverItsDocumentAndTheDragsOfItsPress() throws {
        let view = LoomView(document: try LoomCompiler.compile("Rect().frame(width: 40, height: 40)"), context: context(.standard), frame: CGRect(x: 100, y: 100, width: 40, height: 40), trust: .app)
        var heard: [String] = []
        view.onHostPointerMove = { heard.append($0.map { "\(Int($0.x)),\(Int($0.y))" } ?? "gone") }
        view.onHostPrimaryPointer = { event, point in
            heard.append("\(event.eventKind) \(Int(point.x))")
            return event.eventKind != .primaryDown
        }
        Screen.isWindowActive = { true }
        defer { Screen.isWindowActive = loom_host_active }
        try show(view)
        func after(_ kind: UInt32, _ x: CGFloat, held: UInt32 = 0, taken: Bool = false, line: UInt = #line) -> [String] {
            heard = []
            XCTAssertEqual(stage.takesMouse(kind, CGPoint(x: x, y: 120), button: held), taken, line: line)
            return heard
        }
        XCTAssertEqual(after(0, 110), ["10,20"])
        XCTAssertEqual(after(0, 90), ["gone"])
        XCTAssertEqual(after(0, 110), ["10,20"])
        XCTAssertEqual(after(3, 110), ["gone"])
        XCTAssertFalse(window.root.bounds.contains(window.mouseLocationOutsideOfEventStream))
        XCTAssertEqual(after(1, 110), ["primaryDown 10"])
        XCTAssertEqual(after(0, 90, held: 1, taken: true), ["primaryDragged -10"])
        XCTAssertEqual(after(2, 90, taken: true), ["primaryUp -10"])
        view.tracksPointerDuringDrag = true
        XCTAssertEqual(after(1, 90), [])
        XCTAssertEqual(after(0, 110, held: 1), ["10,20"])
        XCTAssertEqual(after(0, 120, held: 1), [])
        XCTAssertEqual(after(0, 90, held: 2), ["gone"])
    }

    func testAWindowHearsWhichButtonAMoveHoldsAndThatThePointerLeft() throws {
        try show(LoomView(document: try LoomCompiler.compile("Rect()"), context: context(.standard), frame: CGRect(x: 0, y: 0, width: 40, height: 40), trust: .app))
        let kinds: [LoomEventKind] = [.moved, .primaryDragged, .secondaryDragged, .otherDragged, .primaryDown, .primaryUp, .secondaryDown, .secondaryUp, .exited, .exited]
        let inside = CGPoint(x: 10, y: 10), outside = CGPoint(x: -5, y: 10)
        let events: [(kind: UInt32, button: UInt32)] = [(0, 0), (0, 1), (0, 2), (0, 3), (1, 0), (2, 0), (1, 1), (2, 1), (3, 0), (3, 0)]
        var heard: [LoomEventKind] = [], places: [CGPoint] = []
        let monitor = LoomPortableInput.shared.monitor(Set(kinds)) { event in
            heard.append(event.eventKind)
            places.append(event.locationInWindow)
            return true
        }
        defer { monitor.cancel() }
        let taken = events.enumerated().map { index, event in stage.takesMouse(event.kind, index < 9 ? inside : outside, button: event.button) }
        XCTAssertEqual(heard, kinds)
        XCTAssertEqual(places, Array(repeating: inside, count: 8) + [CGPoint(x: -1, y: -1), outside])
        XCTAssertEqual(taken, kinds.map { $0 != .exited })
    }

    func testAWindowHearsWhenAModifierGoesDownAndUp() throws {
        try show(LoomView(document: try LoomCompiler.compile("Rect()"), context: context(.standard), frame: CGRect(x: 0, y: 0, width: 40, height: 40), trust: .app))
        var heard: [LoomModifierFlags] = [], handled: [LoomModifierFlags] = []
        let monitor = LoomPortableInput.shared.monitor([.modifiersChanged]) { event in
            heard.append(event.eventModifiers)
            return false
        }
        defer { monitor.cancel() }
        window.router.setPointer(.modifiersChanged, with: self, priority: .low) { event in
            handled.append(event.eventModifiers)
            return .invoked
        }
        XCTAssertFalse(stage.takesMouse(3, CGPoint(x: 30, y: 10), button: 0))
        let pointer = LoomPortableInput.shared.pointer
        for mask: UInt32 in [18, 19, 18, 0, 4, 0] { key(1, 0, mask) }
        XCTAssertEqual(heard, [.control, [.control, .shift], .control, [], .option, []])
        XCTAssertEqual(handled, heard)
        XCTAssertEqual(LoomPortableInput.shared.pointer, pointer)
        XCTAssertEqual(LoomPortableInput.shared.modifiers, [])
    }

    func testAHostHearsThePointerOverAPaneInsideItsView() throws {
        let window = LoomViewWindow(size: CGSize(width: 200, height: 100)), sheet = Sheet(frame: CGRect(x: 10, y: 20, width: 50, height: 50))
        let views = try (0..<2).map { _ in LoomView(document: try LoomCompiler.compile("Rect()"), context: context(.standard), frame: window.root.bounds, trust: .app) }
        var heard: [String] = []
        for (index, view) in views.enumerated() {
            view.onHostPointerMove = { heard.append("\(index) " + ($0.map { "\(Int($0.x))" } ?? "gone")) }
            window.root.addSubview(view)
        }
        views[1].addSubview(sheet)
        Screen.isWindowActive = { true }
        defer { Screen.isWindowActive = loom_host_active }
        let stage = try DesktopStage(window, title: "Pane")
        stage.show()
        stage.arrange(in: CGSize(width: 200, height: 100), scale: 1, time: 0)
        for x: Float in [100, 20, 30] { mouse(0, x, 30, 0, 0, 0) }
        XCTAssertEqual(sheet.log, ["mouse 0 10,10", "mouse 0 20,10"])
        XCTAssertEqual(heard, ["1 100", "1 20", "1 30"])
    }

    func testAHostGetsThePictureOfAnElementOverTheGroundOfItsView() throws {
        let source = """
        state low = 5
        VStack(spacing: 0, alignment: .leading) {
            Rect().fill("#0000ff").frame(width: 30, height: 8)
            VStack(spacing: 0, alignment: .leading) { Rect().fill("#ff0000").frame(width: 10, height: low) Spacer() }.frame(width: 10, height: 20).id("part")
        }
        """
        let view = LoomView(document: try LoomCompiler.compile(source), context: context(.standard), frame: CGRect(x: 10, y: 10, width: 30, height: 28), trust: .app)
        try show(view)
        func pixel(_ image: LoomPixelImage, _ y: Int) -> [UInt8] { Array(image.pixels[y * image.bytesPerRow + 12 ..< y * image.bytesPerRow + 16]) }
        view.backgroundToken = "accent"
        let ground = view.shownColor, part = try XCTUnwrap(view.renderedImage(ofElement: "part", scale: 2))
        XCTAssertEqual(part.frame, view.rect(of: try XCTUnwrap(view.element(id: "part"))))
        XCTAssertEqual([part.image.width, part.image.height], [20, 40])
        XCTAssertEqual(pixel(part.image, 4), [0, 0, 255, 255])
        for row in [20, 36] { XCTAssertEqual(pixel(part.image, row), bytes(of: ground)) }
        let preview = LoomView(document: view.runtime.document, theme: view.theme, environment: view.runtime.environment, initialState: ["low": .int(15)], frame: view.bounds, trust: .app, startsSources: false, rendersInitially: false)
        preview.backgroundToken = "clear"
        let other = try XCTUnwrap(preview.renderedImage(ofElement: "part", scale: 2)?.image)
        XCTAssertEqual([4, 20, 34].map { pixel(other, $0) }, [[0, 0, 255, 255], [0, 0, 255, 255], [0, 0, 0, 0]])
        view.runtime.set("low", .int(15))
        let whole = try XCTUnwrap(view.renderedImage(of: view.bounds, scale: 1))
        XCTAssertEqual([4, 20].map { pixel(whole, $0) }, [[255, 0, 0, 255], [0, 0, 255, 255]])
    }

    func testAPictureForTheHostLeavesOutWhatIsHiddenAndKeepsProtectedContentIn() throws {
        let source = """
        state hides = false
        state protects = false
        Rect().fill("#0000ff").fillWidth().fillHeight().hidden(hides).preventsCapture(protects)
        """
        let view = LoomView(document: try LoomCompiler.compile(source), context: context(.standard), frame: CGRect(x: 0, y: 0, width: 8, height: 6), trust: .app)
        try show(view)
        view.backgroundToken = "accent"
        let ground = view.shownColor
        func first() -> [UInt8]? { view.renderedImage(of: view.bounds, scale: 1).map { Array($0.pixels.prefix(4)) } }
        XCTAssertEqual(first(), [255, 0, 0, 255])
        view.runtime.set("hides", .bool(true))
        XCTAssertEqual(first(), bytes(of: ground))
        view.runtime.set("hides", .bool(false))
        view.runtime.set("protects", .bool(true))
        XCTAssertNil(first())
        view.runtime.set("protects", .bool(false))
        XCTAssertEqual(first(), [255, 0, 0, 255])
        let drew = Desktop.drawsFrames
        defer { Desktop.drawsFrames = drew }
        Desktop.drawsFrames = false
        XCTAssertNil(first())
    }

    func testTheCommandKeysOfASearchFieldReachItsApp() throws {
        let image = try XCTUnwrap(LoomBitmap.image([UInt8](repeating: 255, count: 16), width: 2, height: 2, bytesPerRow: 8, space: LoomRasterSpace.sRGB))
        let field = LoomSearchField(frame: CGRect(x: 0, y: 0, width: 200, height: 30),
                                    style: .init(background: .clear, searchImage: image, clearImage: image, placeholder: "Search", textColor: .black, placeholderColor: .black))
        let chrome = "state chrome = null\non searchChrome(value, animated) { chrome = value }\non searchResize(animated) { }\non searchPointerDown(x, y) { }\non searchPointerUp(x, y) { }\nMedia(\"search.editor\").fillWidth().fillHeight().id(\"editor\")"
        let presentation = field.makeLoomPresentation(document: try LoomCompiler.compile(chrome))
        presentation.frame = CGRect(x: 0, y: 0, width: 200, height: 30)
        try show(presentation)
        func press(_ name: String, _ modifiers: UInt32 = 0) throws {
            key(0, UInt32(try XCTUnwrap(Screen.keys.firstIndex(of: name))), modifiers)
            settle()
        }
        var asked: [LoomFieldCommand] = [], takesThem = true
        field.onEditCommand = { asked.append($0); return takesThem }
        field.focus()
        settle()
        field.setString("ab")
        settle()
        try press("end")
        for name in ["backspace", "enter", "escape"] { try press(name) }
        XCTAssertEqual(asked, [.deleteBackward, .submit, .cancel])
        XCTAssertEqual([field.query, field.state == .focus ? "focus" : "none"], ["ab", "focus"])
        takesThem = false
        try press("backspace")
        XCTAssertEqual(field.query, "a")
        try press("backspace", 4)
        try press("backspace", 8 | 16)
        XCTAssertEqual(asked, [.deleteBackward, .submit, .cancel, .deleteBackward])
        let editor = try XCTUnwrap((field.textInput as? LoomViewInput)?.view?.surface as? Screen)
        XCTAssertTrue(editor.imeSetComposingText("ni", cursor: 1, session: try XCTUnwrap(editor.painter.field?.editor.sessionID)))
        settle()
        try press("escape")
        XCTAssertEqual(asked.count, 4)
        XCTAssertEqual(field.state, .focus)
        field.setString("ab")
        settle()
        try press("escape")
        XCTAssertEqual(asked.last, .cancel)
        XCTAssertEqual(field.query, "")
        XCTAssertEqual(field.state, .none)
        XCTAssertFalse(field.isResponder)
    }

    func testAHostFindsATokenWhereAClickTakesIt() throws {
        let people = (1...30).map { "[\"id\": \($0), \"title\": \"P\($0)\"]" }.joined(separator: ", ")
        let source = "state query = \"\"\nVStack(spacing: 0, alignment: .leading) { Rect().frame(width: 40, height: 30) TokenField(\"To\", text: $query, tokens: [\(people)]).padding(6).frame(width: 180).id(\"people\") }"
        let view = LoomView(document: try LoomCompiler.compile(source), context: context(.standard), frame: CGRect(x: 0, y: 0, width: 200, height: 160), trust: .app)
        try show(view)
        let field = try XCTUnwrap(view.element(id: "people")), screen = try XCTUnwrap(view.surface as? Screen)
        func selected() -> [String] { screen.accessNodes().filter { $0.role == .button && $0.selected == true }.map(\.label) }
        for (id, wheel) in [(2, 0.0), (30, -400)] {
            _ = screen.scroll(CGPoint(x: 60, y: 60), dx: 0, dy: wheel, precise: true)
            settle()
            let rect = try XCTUnwrap(view.tokenRect(field, token: Int64(id)))
            screen.down(CGPoint(x: rect.minX + 4, y: rect.midY), button: 0, clicks: 1, modifiers: 0)
            screen.up(CGPoint(x: rect.minX + 4, y: rect.midY), button: 0, clicks: 1, modifiers: 0)
            XCTAssertEqual(selected(), ["P\(id)"])
        }
        screen.key("backspace", modifiers: 0)
        XCTAssertNil(view.tokenRect(field, token: 30))
        XCTAssertNil(view.tokenRect(field, token: 31))
        XCTAssertNil(view.tokenRect(try XCTUnwrap(view.runtime.root.children.first), token: 2))
    }

    func testASourceActionAndReplyBelongToTheirOwnView() throws {
        let libraries = LoomLibraries([LoomLibrary(name: "draft", summary: "", functions: [
            LoomFunction("title", [], kind: .source, access: .app, summary: ""),
            LoomFunction("save", [], kind: .action, access: .app, summary: ""),
            LoomFunction("status", [], kind: .async, access: .app, summary: "")
        ])])
        var calls: [LoomCall] = []
        libraries.implementSource("draft.title") { _, call, update in
            calls.append(call)
            if let view = call.origin as? LoomView { update(view.runtime.value(of: "name") ?? .null) }
            return {}
        }
        libraries.implementAction("draft.save") { _, call in
            calls.append(call)
            guard let view = call.origin as? LoomView, view.element(id: "save") != nil else { return }
            view.publish("status", .string("Saving"))
        }
        libraries.implementAsync("draft.status") { _, call in
            calls.append(call)
            call.reply(.string((call.origin as? LoomView)?.runtime.value(of: "status") == .string("Saving") ? "Saved" : "Save"))
        }
        let document = try LoomCompiler.compile("""
        import draft
        state name = ""
        state title = "Waiting" from draft.title()
        state status = "Save"
        Text(title + " " + status).frame(width: 200, height: 60).onTap {
            draft.save()
            status = await draft.status()
            emit("done")
        }.id("save")
        """, libraries: libraries)
        let context = context(libraries)
        let first = LoomView(document: document, context: context, initialState: ["name": .string("First")],
                             frame: CGRect(x: 0, y: 0, width: 200, height: 60), trust: .app)
        let second = LoomView(document: document, context: context, initialState: ["name": .string("Second")],
                              frame: CGRect(x: 0, y: 60, width: 200, height: 60), trust: .app, startsSources: false)
        try show(first)
        window.root.addSubview(second)
        settle()
        XCTAssertEqual(calls.count, 1)
        XCTAssertTrue(calls.first?.origin === first)
        XCTAssertEqual(second.element(id: "save")?.style.text, "Waiting Save")
        var events: [String] = []
        second.onEmit = { name, _ in events.append(name) }
        second.startSources()
        settle()
        XCTAssertEqual(second.element(id: "save")?.style.text, "Second Save")
        try click("save", in: second)
        settle()
        XCTAssertEqual(calls.count, 4)
        XCTAssertTrue(calls.dropFirst().allSatisfy { $0.origin === second })
        XCTAssertEqual(events, ["done"])
        XCTAssertEqual(first.element(id: "save")?.style.text, "First Save")
        XCTAssertEqual(second.element(id: "save")?.style.text, "Second Saved")
    }

    func testReplacingADocumentWhilePausedDoesNotStartOrRetainItsView() throws {
        let libraries = LoomLibraries([LoomLibrary(name: "draft", summary: "", functions: [
            LoomFunction("title", [], kind: .source, access: .app, summary: "")
        ])])
        var calls: [LoomCall] = [], stops = 0
        libraries.implementSource("draft.title") { _, call, _ in
            calls.append(call)
            return { stops += 1 }
        }
        let context = context(libraries)
        let source = "import draft\nstate title = \"\" from draft.title()\nText(title)"
        let document = try LoomCompiler.compile(source, libraries: libraries)
        let next = try LoomCompiler.compile(source + ".id(\"next\")", libraries: libraries)
        _ = LoomView(document: document, context: context, trust: .app, startsSources: false, rendersInitially: false)
        XCTAssertTrue(calls.isEmpty)
        weak var released: LoomView?
        do {
            let view = LoomView(document: document, context: context, trust: .app, rendersInitially: false)
            released = view
            XCTAssertEqual(calls.count, 1)
            XCTAssertTrue(calls.first?.origin === view)
            view.setPlaybackActive(false)
            XCTAssertEqual(stops, 1)
            view.update(context: context, document: next)
            XCTAssertEqual(calls.count, 1)
            view.setPlaybackActive(true)
            XCTAssertEqual(calls.count, 2)
            XCTAssertTrue(calls.last?.origin === view)
        }
        XCTAssertNil(released)
        XCTAssertEqual(stops, 2)
        XCTAssertNil(calls.last?.origin)
    }

    func testCancellingAScrollCanCallTheReplacementDocument() throws {
        let libraries = LoomLibraries([LoomLibrary(name: "draft", summary: "", functions: [
            LoomFunction("save", [], kind: .action, access: .app, summary: "")
        ])])
        weak var origin: AnyObject?
        libraries.implementAction("draft.save") { _, call in origin = call.origin }
        let context = context(libraries)
        let list = try LoomCompiler.compile("Scroll { Rect().frame(width: 40, height: 400) }.frame(width: 40, height: 40)")
        let next = try LoomCompiler.compile("""
        import draft
        on go() { draft.save() emit("saved") }
        Text("Draft")
        """, libraries: libraries)
        let view = LoomView(document: list, context: context, frame: CGRect(x: 0, y: 0, width: 40, height: 40), trust: .app)
        try show(view)
        var events: [String] = []
        view.onEmit = { name, _ in events.append(name) }
        view.scroll(try XCTUnwrap(view.firstScroll()), toOffset: 100, animated: true) { [weak view] finished in
            XCTAssertFalse(finished)
            XCTAssertTrue(view?.handle("go") == true)
        }
        view.update(context: context, document: next)
        XCTAssertIdentical(origin, view)
        XCTAssertEqual(events, ["saved"])
    }

    func testAHostedDocumentKeepsItsFrameClockThemeAndMenu() throws {
        let libraries = LoomLibraries.standard.merged(with: LoomLibraries())
        libraries.declare(LoomLibrary(name: "ui", summary: "", functions: [
            LoomFunction("menu", ["event", "items"], kind: .action, access: .user, summary: "")
        ]))
        Screen.implementMenu(in: libraries)
        let document = try LoomCompiler.compile("""
        import ui
        import time
        import theme
        state ms = 0 from time.frame()
        state scale = 0 from theme.scale()
        Rect().frame(width: 100, height: 40).onTap {
            ui.menu("picked", [["id": "edit", "title": "Edit"]])
        }.id("menu")
        """, libraries: libraries)
        let view = LoomView(document: document, context: context(libraries), frame: CGRect(x: 0, y: 0, width: 100, height: 40), trust: .app)
        try show(view)
        XCTAssertGreaterThan(try XCTUnwrap(view.runtime.value(of: "ms")?.asDouble), 0)
        XCTAssertEqual(view.runtime.value(of: "scale")?.asDouble, 1)
        try click("menu", in: view)
        XCTAssertEqual(stage.screen.hostMenu?.levels.first?.entries.first?.title, "Edit")
    }

    func testTheRendererDrivesHostedPhysicsAndVolume() throws {
        LoomAudio.install()
        let document = try LoomCompiler.compile("""
        import p2d
        import audio
        state position = [0, 0] from p2d.position("ball", 0)
        on go() { p2d.velocity("ball", 100, 0) audio.volume("master", 0.25) }
        Physics(gravity: [0, 0]) {
            Circle().frame(width: 40, height: 40).offset(x: 20, y: 20).body(.dynamic).id("ball")
        }.frame(width: 320, height: 400)
        """)
        let view = LoomView(document: document, context: context(.standard), frame: CGRect(x: 0, y: 0, width: 320, height: 400), trust: .app)
        try show(view)
        let screen = try XCTUnwrap(view.surface as? Screen)
        func x() -> Double? { view.runtime.value(of: "position")?.asList?.first?.asDouble }
        XCTAssertEqual(x(), 40)
        XCTAssertTrue(view.handle("go"))
        for _ in 0..<8 { draw(after: 1.0 / 60) }
        XCTAssertGreaterThan(try XCTUnwrap(x()), 40)
        XCTAssertEqual(screen.sound?.session.settings.master, 0.25)
        XCTAssertEqual(screen.sound?.session.activeVoices, 0)
    }

    func testAHostDecidesWhetherItsDocumentTakesKeys() throws {
        let source = "state keys = 0\non key(name) { keys = keys + 1 }\nRect().frame(width: 40, height: 40)"
        let view = LoomView(document: try LoomCompiler.compile(source), context: LoomUIContext(theme: .light, localize: { $0 }), frame: CGRect(x: 0, y: 0, width: 40, height: 40), trust: .app)
        try show(view)
        let surface = try XCTUnwrap(view.surface as? Screen)
        XCTAssertTrue(surface.takes("enter", modifiers: 0))
        view.routesKeys = false
        draw()
        XCTAssertFalse(surface.takes("enter", modifiers: 0))
        XCTAssertEqual(view.runtime.value(of: "keys"), .int(1))
        view.inputCaptureHint = "Press Esc"
        view.showInputCaptureHint()
        XCTAssertEqual(surface.inputCaptureHint, "Press Esc")
        XCTAssertNotNil(surface.captureHintStart)
        view.textFieldInset = 0
        XCTAssertEqual(surface.type.textFieldInset, 0)
        XCTAssertEqual(surface.dragThreshold, 3)
        view.dragThreshold = 0
        XCTAssertEqual(surface.dragThreshold, 0)
    }

    private func iconView(_ theme: LoomTheme, _ body: String) throws -> (view: LoomView, screen: Screen) {
        Desktop.drawsFrames = true
        var context = LoomUIContext(theme: theme, localize: { $0 })
        context.libraries = .standard
        let view = LoomView(document: try LoomCompiler.compile(body), context: context, frame: CGRect(x: 0, y: 0, width: 200, height: 40))
        return (view, try XCTUnwrap(view.surface as? Screen))
    }

    func testAnIconOfTheThemeIsDrawnFromItsPixelsAndFollowsTheTheme() throws {
        func theme(_ level: UInt8) -> LoomTheme {
            var theme = LoomTheme.light
            theme.imageScale = 2
            theme.images = { name in
                name == "icon.test" ? LoomPixelImage.made(width: 4, height: 6, bytesPerRow: 20, pixels: (0..<6).flatMap { _ in [UInt8](repeating: level, count: 16) + [1, 2, 3, 4] }) : nil
            }
            return theme
        }
        func pixels(_ screen: Screen) throws -> [UInt8] {
            guard case let .bitmap(id, scale)? = screen.images.art("icon.test") else { throw Failure("the icon has no picture") }
            XCTAssertEqual(scale, 2)
            var bytes = [UInt8](repeating: 0, count: 4 * 6 * 4)
            XCTAssertTrue(loom_image_copy(id, &bytes, bytes.count))
            return bytes
        }
        let (view, screen) = try iconView(theme(255), "HStack { Image(\"icon.test\").id(\"icon\") }")
        XCTAssertEqual(screen.images.size("icon.test"), CGSize(width: 2, height: 3))
        XCTAssertEqual(view.rect(of: try XCTUnwrap(view.element(id: "icon"))).size, CGSize(width: 2, height: 3))
        XCTAssertEqual(try pixels(screen), [UInt8](repeating: 255, count: 96))
        XCTAssertFalse(screen.images.takesInk("icon.test"))
        XCTAssertNil(screen.images.art("icon.other"))
        view.theme = theme(128)
        XCTAssertEqual(try pixels(screen), [UInt8](repeating: 128, count: 96))
    }

    func testAThemeImageGoesBeforeTheIconSetAndTheIconSetTakesInk() throws {
        let vector = try LoomSVG.compile("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"24\" height=\"24\" viewBox=\"0 0 24 24\"><path d=\"M2 2h20v20H2z\"/></svg>").vector
        let icons = LoomIconSet(table: try LoomVectorTable(bytes: LoomVectorTable.encode([("both", vector), ("packed", vector)])))
        var theme = LoomTheme.light
        theme.icons = icons
        theme.images = { $0 == "both" ? LoomPixelImage.made(width: 1, height: 1, bytesPerRow: 4, pixels: [0, 0, 255, 255]) : nil }
        let images = try iconView(theme, "HStack { Image(\"packed\") }").screen.images
        guard case .bitmap? = images.art("both"), case .vector? = images.art("packed") else { return XCTFail("the order is wrong") }
        XCTAssertFalse(images.takesInk("both"))
        XCTAssertTrue(images.takesInk("packed"))
        XCTAssertEqual(images.size("packed"), CGSize(width: 24, height: 24))
    }

    func testAPictureOfAnIconFitsItsViewBox() throws {
        func pixels(_ attributes: String, _ side: Int) throws -> [UInt8]? {
            let vector = try LoomSVG.compile("<svg xmlns=\"http://www.w3.org/2000/svg\" \(attributes)><path d=\"M\(side) 0h\(side)v\(side)h-\(side)z\"/></svg>").vector
            return vector.pixels(width: 8, height: 4, current: Ink(0, 0, 0))
        }
        let plain = try XCTUnwrap(try pixels("width=\"4\" height=\"2\" viewBox=\"0 0 4 2\"", 2))
        XCTAssertEqual(plain.filter { $0 == 255 }.count, 16)
        XCTAssertEqual(try pixels("width=\"4\" height=\"2\" viewBox=\"0 0 40 20\"", 20), plain)
        XCTAssertEqual(try pixels("width=\"4\" height=\"2\" viewBox=\"0 0 2 1\"", 1), plain)
    }

    func testAnIconTheAppTintsItselfIsRasterizedForTheTheme() throws {
        let vector = try LoomSVG.compile("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"4\" height=\"2\" viewBox=\"0 0 4 2\"><path d=\"M0 0h2v2H0z\" fill=\"#ffffff\"/></svg>").vector
        var theme = LoomTheme.light
        theme.imageScale = 2
        theme.images = { name in LoomImage(vector: vector)?.precomposed(LoomTheme.rgb(name == "red" ? 0xff0000 : 0x0000ff), scale: 2) }
        let images = try iconView(theme, "HStack { Image(\"red\") Image(\"blue\") }").screen.images
        for (name, ink) in [("red", [0, 0, 255, 255]), ("blue", [255, 0, 0, 255])] as [(String, [UInt8])] {
            guard case let .bitmap(id, _)? = images.art(name) else { return XCTFail(name) }
            XCTAssertEqual(images.size(name), CGSize(width: 4, height: 2))
            var bytes = [UInt8](repeating: 9, count: 8 * 4 * 4)
            XCTAssertTrue(loom_image_copy(id, &bytes, bytes.count))
            let row = (0..<4).flatMap { _ in ink } + [UInt8](repeating: 0, count: 16)
            XCTAssertEqual(bytes, (0..<4).flatMap { _ in row }, name)
        }
    }

    func testASearchFieldGivesItsIconsTheSizeOfTheThemesPictures() throws {
        func place(_ theme: LoomTheme) throws -> (icon: CGRect, clear: CGRect) {
            let (view, screen) = try iconView(theme, "state query = \"a\"\nSearchField(\"Find\", text: $query).frame(width: 200, height: 30).id(\"search\")")
            let e = try XCTUnwrap(view.element(id: "search")), search = try XCTUnwrap(FieldLayout(e, screen.type, field: nil, texts: screen.painter.texts).search)
            return (try XCTUnwrap(search.icon), try XCTUnwrap(search.clear(scale: 2)))
        }
        let glyphs = try place(.light)
        var theme = LoomTheme.light
        theme.imageScale = 2
        theme.images = { name in
            let side = name == "icon.searchField" ? 24 : name == "icon.searchClear" ? 20 : 0
            return side == 0 ? nil : LoomPixelImage.made(width: side, height: side, bytesPerRow: side * 4, pixels: [UInt8](repeating: 255, count: side * side * 4))
        }
        let pictures = try place(theme)
        XCTAssertEqual(glyphs.icon.size, CGSize(width: 20, height: 20))
        XCTAssertEqual(glyphs.clear.size, CGSize(width: 16, height: 16))
        XCTAssertEqual(pictures.icon.size, CGSize(width: 12, height: 12))
        XCTAssertEqual(pictures.clear.size, CGSize(width: 10, height: 10))
        XCTAssertEqual(pictures.icon.midY, glyphs.icon.midY)
    }

    func testAPageKeepsItsOwnNightThemeInTheWindow() throws {
        var night = context(.standard)
        night.theme = .dark
        let page = Page("Night", try LoomCompiler.compile("VStack { Text(\"Hello\") }"), night)
        try start(page)
        let screen = try XCTUnwrap(page.document.surface as? Screen)
        XCTAssertTrue(screen.painter.palette.isDark)
        XCTAssertEqual(screen.painter.palette.ink(ColorRef(string: "background"), "text"), Ink(LoomColor.loomSRGB(red: 0x1c / 255, green: 0x1c / 255, blue: 0x1e / 255, alpha: 1)))
    }

    func testSnapshotDrawsTheDocumentBetweenFramesAtTheRequestedScale() throws {
        let drew = Desktop.drawsFrames
        defer { Desktop.drawsFrames = drew }
        Desktop.drawsFrames = true
        let body = """
        ZStack(alignment: .topLeading) {
            ZStack { Rect().fill("#ff000080").frame(width: 20, height: 16) }
                .frame(width: 8, height: 6).clip().offset(x: 4, y: 2)
        }.fillWidth().fillHeight()
        """
        let view = LoomView(document: try LoomCompiler.compile(body), context: context(.standard), frame: CGRect(x: 17, y: 12, width: 41, height: 21))
        let screen = try XCTUnwrap(view.surface as? Screen)
        let turn = screen.painter.turn
        let image = try XCTUnwrap(view.snapshotImage(scale: 1.5))
        XCTAssertEqual([image.width, image.height, image.bytesPerRow, image.pixels.count], [62, 32, 248, 7936])
        func pixel(_ x: Int, _ y: Int) -> [UInt8] {
            let start = y * image.bytesPerRow + x * 4
            return Array(image.pixels[start..<(start + 4)])
        }
        XCTAssertEqual(pixel(10, 6), [0, 0, 128, 128])
        XCTAssertEqual(pixel(3, 6), [0, 0, 0, 0])
        XCTAssertEqual(pixel(20, 6), [0, 0, 0, 0])
        XCTAssertEqual(pixel(10, 14), [0, 0, 0, 0])
        XCTAssertEqual(view.snapshotImage(scale: 1.5)?.pixels, image.pixels)
        XCTAssertEqual(screen.painter.turn, turn)
    }

    func testSnapshotRespectsCaptureProtectionAndBitmapLimits() throws {
        let drew = Desktop.drawsFrames
        defer { Desktop.drawsFrames = drew }
        Desktop.drawsFrames = true
        let frame = CGRect(x: 0, y: 0, width: 256, height: 1)
        let view = LoomView(document: try LoomCompiler.compile("ZStack { Rect().fill(.red).frame(width: 12, height: 1).preventsCapture() }"), context: context(.standard), frame: frame)
        XCTAssertNil(view.snapshotImage(scale: 1))
        let rect = try XCTUnwrap(view.runtime.root.children.first)
        XCTAssertNil(LoomElementBacking(rect, in: view).picture(scale: 2))
        let empty = LoomView(document: try LoomCompiler.compile("Rect().hidden()"), context: context(.standard), frame: frame)
        for scale: CGFloat in [0, -1, .nan, .infinity] { XCTAssertNil(empty.snapshotImage(scale: scale)) }
        let image = try XCTUnwrap(empty.snapshotImage(scale: 100))
        XCTAssertEqual(image.width, LoomRuntimeLimits.bitmapSide)
        XCTAssertEqual(image.height, LoomRuntimeLimits.bitmapSide / 256)
        XCTAssertTrue(image.pixels.allSatisfy { $0 == 0 })
    }

    func testSnapshotRespectsBothSidesOfAnEmbeddedDocument() throws {
        let drew = Desktop.drawsFrames
        defer { Desktop.drawsFrames = drew }
        Desktop.drawsFrames = true
        let frame = CGRect(x: 0, y: 0, width: 32, height: 16)
        func document(_ body: String) throws -> LoomView {
            LoomView(document: try LoomCompiler.compile("state hidden = false\n" + body), context: context(.standard), frame: frame, trust: .app)
        }
        let host = try document("Media(\"child\").fillWidth().fillHeight().preventsCapture(hidden)")
        let child = try document("Rect().fill(\"#0000ff\").fillWidth().fillHeight().preventsCapture(hidden)")
        let parent = try XCTUnwrap(host.surface as? Screen), nested = try XCTUnwrap(child.surface as? Screen)
        parent.embedded = { $0 == "child" ? nested : nil }
        func draw() { parent.frame(frame.size, scale: 2, time: 0) }
        draw()
        let first = try XCTUnwrap(host.snapshotImage(scale: 1))
        XCTAssertEqual(Array(first.pixels.prefix(4)), [255, 0, 0, 255])
        child.runtime.set("hidden", .bool(true))
        draw()
        XCTAssertNil(host.snapshotImage(scale: 1))
        child.runtime.set("hidden", .bool(false))
        host.runtime.set("hidden", .bool(true))
        draw()
        XCTAssertNil(child.snapshotImage(scale: 1))
        host.runtime.set("hidden", .bool(false))
        draw()
        XCTAssertEqual(host.snapshotImage(scale: 1)?.pixels, first.pixels)
    }

    func testNothingIsDrawnUnderAMountedControl() throws {
        let drew = Desktop.drawsFrames
        defer { Desktop.drawsFrames = drew }
        Desktop.drawsFrames = true
        func ink(_ control: LoomHostView?) throws -> [UInt8] {
            let view = LoomView(document: try LoomCompiler.compile("Media(\"field\").fillWidth().fillHeight()"), frame: CGRect(x: 0, y: 0, width: 32, height: 16), media: { _, _ in control.map { LoomViewSlot($0) } }, trust: .app)
            view.backgroundToken = "clear"
            view.updateNow()
            (view.surface as? Screen)?.images.host = nil
            (view.surface as? Screen)?.frame(view.frame.size, scale: 1, time: 0)
            return try XCTUnwrap(view.snapshotImage(scale: 1)).pixels
        }
        XCTAssertTrue(try ink(nil).contains { $0 > 0 })
        XCTAssertFalse(try ink(LoomHostView()).contains { $0 > 0 })
    }

    func testSnapshotUpdatesTextWithoutAdvancingTheScreen() throws {
        let drew = Desktop.drawsFrames
        defer { Desktop.drawsFrames = drew }
        Desktop.drawsFrames = false
        let body = try LoomCompiler.compile("state title = \"Loom\"\nText(title)")
        let view = LoomView(document: body, context: context(.standard), frame: CGRect(x: 0, y: 0, width: 90, height: 32))
        XCTAssertNil(view.snapshotImage(scale: 2))
        prepareDesktopText()
        Desktop.drawsFrames = true
        let text = try XCTUnwrap(view.snapshotImage(scale: 2))
        XCTAssertTrue(text.pixels.contains { $0 != 0 })
        view.runtime.set("title", .string(""))
        let cleared = try XCTUnwrap(view.snapshotImage(scale: 2))
        XCTAssertTrue(cleared.pixels.allSatisfy { $0 == 0 })
        view.frame = .zero
        XCTAssertNil(view.snapshotImage(scale: 1))
    }

    func testAViewWaitsForTheRendererBeforeItMeasuresText() throws {
        let drew = Desktop.drawsFrames
        defer { Desktop.drawsFrames = drew }
        Desktop.drawsFrames = false
        let view = LoomView(document: try LoomCompiler.compile("Text(\"Hello\").id(\"text\")"), context: context(.standard), frame: CGRect(x: 0, y: 0, width: 200, height: 40))
        XCTAssertTrue(view.hasPendingUpdate)
        view.updateNow()
        XCTAssertEqual(view.rect(of: try XCTUnwrap(view.element(id: "text"))), .zero)
        Desktop.drawsFrames = true
        view.updateIfPending()
        XCTAssertFalse(view.hasPendingUpdate)
        XCTAssertGreaterThan(view.rect(of: try XCTUnwrap(view.element(id: "text"))).height, 0)
    }

    func testTheViewIsInspectedWhereItsScreenDrawsIt() throws {
        let drew = Desktop.drawsFrames
        defer { Desktop.drawsFrames = drew }
        Desktop.drawsFrames = true
        let source = """
        state name = ""
        VStack(alignment: .leading, spacing: 0) {
            Rect().frame(width: 40, height: 20).offset(x: 15, y: 30).id("moved").onTap { }
            Spacer()
            ScrollView {
                List(spacing: 0) { for i in range(9) key i { if i == 0 { Rect().frame(height: 10).fillWidth().sticky().id("header") } else { Rect().frame(height: 10).fillWidth() } } }
            }.frame(width: 60, height: 20).id("list")
            TextField("Name", text: $name).frame(width: 80, height: 20).id("name")
        }
        """
        let view = LoomView(document: try LoomCompiler.compile(source), context: context(.standard), frame: CGRect(x: 0, y: 0, width: 200, height: 100), trust: .app)
        view.updateNow()
        view.scroll(try XCTUnwrap(view.element(id: "list")), by: 30)
        try XCTUnwrap(view.surface as? Screen).painter.pressed = view.element(id: "moved")
        let row = try XCTUnwrap(view.agentTree(limit: 10, details: true, element: "moved").first)
        XCTAssertEqual(row["pressed"] as? Bool, true)
        XCTAssertEqual(row["frame"] as? [Int], [15, 30, 40, 20])
        XCTAssertEqual(row["visible"] as? Bool, true)
        XCTAssertNil(row["clippedBy"])
        XCTAssertEqual(view.agentTree(limit: 10, details: true, element: "header").first?["frame"] as? [Int], [0, 60, 60, 10])
        let moved = try XCTUnwrap(view.element(id: "moved"))
        XCTAssertTrue(view.automationVisible(moved))
        let field = try XCTUnwrap(view.element(id: "name"))
        XCTAssertNil(view.agentTree(limit: 10, details: true, element: "name").first?["tappable"])
        XCTAssertEqual(view.automationTapProblem(field)?.hasPrefix("it does not respond to taps"), true)
        XCTAssertEqual(view.layoutFindings().filter { $0["rule"] as? String == "target" }.count, 1)
        view.frame.size.height = 25
        view.updateNow()
        XCTAssertFalse(view.automationVisible(moved))
        XCTAssertEqual(view.automationTapProblem(moved)?.hasPrefix("it is outside the 200×25 viewport (x 15, y 30, 40×20)"), true)
    }

    private func press(_ kind: UInt32, _ point: CGPoint) { mouse(kind, Float(point.x), Float(point.y), kind == 0 ? 1 : 0, 1, 0) }

    func testAHostKeepsTheFocusOfAFieldAfterItsDocumentChanges() throws {
        let source = "state name = \"\"\nVStack(alignment: .leading, spacing: 0) { TextField(\"Name\", text: $name).frame(width: 200, height: 30).id(\"name\") Rect().fill(.accent).frame(width: 200, height: 40).onTap {}.id(\"spot\") }"
        let view = LoomView(document: try LoomCompiler.compile(source), context: context(.standard), frame: CGRect(origin: .zero, size: size), trust: .app)
        try show(view)
        func keeps() throws -> Bool {
            try click("name", in: view)
            XCTAssertEqual(view.focusedFieldId, "name")
            try click("spot", in: view)
            return view.focusedFieldId == "name"
        }
        XCTAssertFalse(try keeps())
        view.preservesPointerFocus = { [weak view] point in view?.deepestElement(at: point, where: { $0.style.id == "spot" }) != nil }
        XCTAssertTrue(try keeps())
        view.update(context: context(.standard), document: try LoomCompiler.compile("state next = 1\n" + source))
        settle()
        XCTAssertTrue(try keeps())
    }

    func testATapMarkedForTheWindowIgnoresWhatCoversItAtTheRelease() throws {
        let source = """
        state taps = 0
        state plainTaps = 0
        state holds = 0
        state plainHolds = 0
        VStack(alignment: .leading, spacing: 0) {
            Rect().fill(.accent).frame(width: 80, height: 30).onTap { taps = taps + 1 }.onLongPress { holds = holds + 1 }.windowPointerPress().id("judged")
            Rect().fill(.accent).frame(width: 80, height: 30).onTap { plainTaps = plainTaps + 1 }.onLongPress { plainHolds = plainHolds + 1 }.id("plain")
        }
        """
        let view = LoomView(document: try LoomCompiler.compile(source), context: context(.standard), frame: CGRect(x: 15, y: 20, width: 200, height: 100), trust: .app)
        try show(view)
        func press(_ id: String, covered: Bool, holds: Bool) throws {
            let rect = view.rect(of: try XCTUnwrap(view.element(id: id))), point = view.convert(CGPoint(x: rect.midX, y: rect.midY), to: nil)
            self.press(1, point)
            let cover = LoomHostView(frame: CGRect(x: point.x - 6, y: point.y - 6, width: 12, height: 12))
            if covered { window.root.addSubview(cover) }
            if holds { draw(after: 0.5) }
            self.press(2, point)
            cover.removeFromSuperview()
            settle()
        }
        for (covered, holds) in [(false, false), (true, false), (false, true), (true, true)] {
            for id in ["judged", "plain"] { try press(id, covered: covered, holds: holds) }
        }
        XCTAssertEqual(["taps", "plainTaps", "holds", "plainHolds"].map(view.runtime.value(of:)), [1, 2, 1, 2].map { .int($0) })
    }

    func testAReleaseOverTheControlInFrontIsNoTapOfTheRowWhenTheHostAsks() throws {
        let source = """
        state rows = 0
        state buttons = 0
        VStack {
            ZStack(alignment: .trailing) {
                Rect().fill(.accent).frame(width: 30, height: 40).onTap { buttons = buttons + 1 }.id("button")
            }.frame(width: 120, height: 40).onTap { rows = rows + 1 }.id("row")
        }
        """
        let view = LoomView(document: try LoomCompiler.compile(source), context: context(.standard), frame: CGRect(origin: .zero, size: size), trust: .app)
        try show(view)
        let row = try XCTUnwrap(view.element(id: "row")), corner = view.rect(of: row).origin, painter = try XCTUnwrap(view.surface as? Screen).painter
        func taps(from start: CGFloat, to end: CGFloat) -> [Value?] {
            press(1, CGPoint(x: corner.x + start, y: corner.y + 20))
            press(0, CGPoint(x: corner.x + end, y: corner.y + 20))
            let left = painter.leftPress === row
            press(2, CGPoint(x: corner.x + end, y: corner.y + 20))
            draw()
            return [view.runtime.value(of: "rows"), view.runtime.value(of: "buttons"), .bool(left)]
        }
        XCTAssertEqual(taps(from: 89, to: 91), [.int(1), .int(0), .bool(false)])
        view.requiresTopmostPressTarget = { $0 === row }
        XCTAssertEqual(taps(from: 89, to: 91), [.int(1), .int(0), .bool(true)])
        XCTAssertEqual(taps(from: 88, to: 89), [.int(2), .int(0), .bool(false)])
        XCTAssertEqual(taps(from: 91, to: 89), [.int(2), .int(0), .bool(false)])
        XCTAssertEqual(taps(from: 91, to: 92), [.int(2), .int(1), .bool(false)])
    }

    private func pulsing(_ source: String) throws -> (view: LoomView, painter: Painter) {
        let view = LoomView(document: try LoomCompiler.compile(source), context: context(.standard), frame: CGRect(x: 0, y: 0, width: 40, height: 40), trust: .app)
        try show(view)
        let screen = try XCTUnwrap(view.surface as? Screen), since = LoomHostClock.now - 0.25
        view.pulseFocus(id: "row", since: since)
        let pulse = try XCTUnwrap(screen.painter.pulses[try XCTUnwrap(view.element(id: "row"))])
        XCTAssertEqual(screen.clock.now - pulse.start, LoomHostClock.now - since, accuracy: 0.2)
        return (view, screen.painter)
    }

    func testAFocusPulseIsDrawnLikeTheSpringOfTheMacAndEnds() throws {
        let (view, painter) = try pulsing("Rect().fill(\"#000000\").frame(width: 40, height: 40).opacity(0).id(\"row\")")
        let row = try XCTUnwrap(view.element(id: "row")), start = try XCTUnwrap(painter.pulses[row]).start
        func alpha(at passed: Double) throws -> Double {
            painter.time = start + passed
            return Double(try XCTUnwrap(view.snapshotImage(scale: 1)).pixels[20 * 40 * 4 + 20 * 4 + 3]) / 255
        }
        for (passed, share) in [(-1, 0), (0, 0), (0.05, 0.23223), (0.1, 0.54478), (0.25, 0.94203), (0.5, 1), (0.75, 0.94203), (0.9, 0.54478), (0.95, 0.23223), (1, 0)] {
            XCTAssertEqual(try alpha(at: passed), 0.5 * share, accuracy: 0.005, "\(passed)")
        }
        draw()
        XCTAssertEqual(try XCTUnwrap(painter.wake), 1.0 / 60, accuracy: 0.0001)
        draw(after: 1)
        XCTAssertTrue(painter.pulses.isEmpty)
        XCTAssertNil(painter.wake)
        XCTAssertEqual(try alpha(at: 5), 0)
    }

    func testAFocusPulseThatIsStartedAgainGoesOnFromWhatIsShown() throws {
        let (view, painter) = try pulsing("Rect().frame(width: 40, height: 40).id(\"row\")")
        let row = try XCTUnwrap(view.element(id: "row"))
        XCTAssertEqual(painter.pulses[row]?.from, 1)
        view.pulseFocus(id: "row", since: LoomHostClock.now)
        XCTAssertEqual(try XCTUnwrap(painter.pulses[row]).from, 0.53, accuracy: 0.03)
    }

    func testAFocusPulseOfARemovedRowOrViewAsksForNoFrames() throws {
        let source = "state shown = true\nVStack { if shown { Rect().fill(.accent).frame(width: 40, height: 40).opacity(0).id(\"row\") } }"
        let (view, painter) = try pulsing(source)
        view.runtime.set("shown", .bool(false))
        view.updateNow()
        draw()
        XCTAssertNil(painter.wake)
        draw(after: 1)
        XCTAssertTrue(painter.pulses.isEmpty)

        let removed = try pulsing(source).view
        draw()
        removed.removeFromSuperview()
        draw()
        XCTAssertNil(stage.screen.painter.wake)
        XCTAssertTrue(stage.embeddedScreens.isEmpty)
    }

    func testTheRowTheHostKeepsForScreenReadersIsShownBeforeItIsPressed() throws {
        let source = """
        ScrollView {
            List(spacing: 0) {
                for i in range(60) key i {
                    if i == 0 { Rect().frame(width: 100, height: 30).id("review").accessibility("Review", role: "button").onTap { emit("review") }.onMenu { emit("menu") } }
                    else { Rect().frame(width: 100, height: 30).id("row-" + i).accessibility("Row " + i, role: "button").onTap { emit("row") } }
                }
            }
        }.frame(width: 100, height: 100).id("scroll")
        """
        var virtual = context(.standard)
        virtual.virtualizesLists = true
        let view = LoomView(document: try LoomCompiler.compile(source), context: virtual, frame: CGRect(x: 0, y: 0, width: 100, height: 100), trust: .app)
        try show(view)
        let scroll = try XCTUnwrap(view.element(id: "scroll")), model = NSObject()
        var events: [String] = [], policy: (id: String, includes: Bool, model: AnyObject?) = ("review", true, model)
        view.onEmit = { name, _ in events.append("\(name) \(Int(scroll.scrollOffset.y))") }
        func node(_ label: String) -> Access.Node? { stage.screen.accessNodes().first { $0.label == label } }
        func scrollDown() {
            view.scroll(scroll, toOffset: 1_000, animated: false)
            settle()
        }
        scrollDown()
        XCTAssertNil(view.element(id: "review"))
        XCTAssertNil(node("Review"))
        view.usesAccessibilityRowProxy = { $0.style.id == "review" }
        view.accessibilityRowProxyPolicy = { policy }
        settle()
        XCTAssertNil(view.element(id: "row-1"))
        var row = try XCTUnwrap(node("Review"))
        XCTAssertEqual(row.frame, .zero)
        for action in [Access.Action.press, .menu] {
            row.screen?.perform(row, action, value: 0, text: "")
            scrollDown()
        }
        XCTAssertEqual(events, ["review 0", "menu 0"])

        policy.includes = false
        XCTAssertNil(node("Review"))
        settle()
        XCTAssertNil(view.element(id: "review"))
        (policy.includes, policy.model) = (true, nil)
        settle()
        XCTAssertNil(view.element(id: "review"))
        policy.model = model
        settle()
        row = try XCTUnwrap(node("Review"))
        view.usesAccessibilityRowProxy = nil
        row.screen?.perform(row, .press, value: 0, text: "")
        XCTAssertEqual(events, ["review 0", "menu 0", "review 1000"])
    }

    func testAResizedWindowLaysOutThePage() throws {
        let root = try startList()
        size = CGSize(width: 700, height: 500)
        settle()
        XCTAssertEqual(root.document.frame.width, 700)
        XCTAssertEqual((root.document.surface as? Screen)?.viewport.width, 700)
    }

    func testAttributedTextHitsOnlyOverLinksAndPassesPlainClicksThrough() throws {
        typealias Label = LoomCoreTextBackend.Label
        prepareDesktopText()
        size = CGSize(width: 300, height: 80)

        let host = LoomHostView(frame: CGRect(origin: .zero, size: size))
        var underClicks = 0
        let below = LoomView(document: try LoomCompiler.compile("Rect().onTap { emit(\"below\") }.fillWidth().fillHeight()"), context: LoomUIContext(theme: .light, localize: { $0 }), frame: host.bounds, trust: .app)
        below.onEmit = { _, _ in underClicks += 1 }
        host.addSubview(below)

        let font = LoomFont.systemFont(ofSize: 13), black = LoomColor(red: 0, green: 0, blue: 0, alpha: 1)
        let text = LoomAttributedText(frame: .zero, alignment: .natural, usesNativeFontSmoothing: true)
        host.addSubview(text)
        let label = Label.markdown("Plain words then [a link](payload)", font: font, boldFont: font, color: black, linkColor: black)
        text.update(label, width: 280, lineLimit: 1)
        text.setFrameOrigin(CGPoint(x: 10, y: 20))
        try show(host)
        settle()

        let loom = try XCTUnwrap(text.subviews.first as? LoomView)
        let plainWidth = try XCTUnwrap(Label.markdown("Plain words then ", font: font, boldFont: font, color: black, linkColor: black).layout(width: 280, lineLimit: 1, alignment: .natural)).size.width
        let linkPoint = CGPoint(x: text.frame.minX + plainWidth + 10, y: text.frame.midY)
        let plainPoint = CGPoint(x: text.frame.minX + 8, y: text.frame.midY)
        func press(_ point: CGPoint) {
            for kind: UInt32 in 0 ... 2 { mouse(kind, Float(point.x), Float(point.y), 0, 1, 0) }
            draw()
        }

        XCTAssertTrue(host.hitTest(linkPoint) === below)
        XCTAssertNil(text.hitTest(linkPoint))
        press(linkPoint)
        XCTAssertEqual(underClicks, 1)

        var opened: [String] = []
        text.onLink = { opened.append("\($0)") }
        XCTAssertTrue(host.hitTest(linkPoint) === loom)
        XCTAssertTrue(host.hitTest(plainPoint) === below)

        press(linkPoint)
        XCTAssertEqual(opened, ["payload"])
        XCTAssertEqual(underClicks, 1)

        press(plainPoint)
        XCTAssertEqual(opened, ["payload"])
        XCTAssertEqual(underClicks, 2)

        text.isHidden = true
        XCTAssertNil(text.hitTest(linkPoint))
        text.isHidden = false

        text.update(Label.markdown("No links", font: font, boldFont: font, color: black, linkColor: black), width: 280, lineLimit: 1)
        settle()
        XCTAssertNil(text.hitTest(linkPoint))
        XCTAssertTrue(host.hitTest(linkPoint) === below)
    }

    func testTheSettingsScreenOfTelegramOpensThePeerPage() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../..").standardizedFileURL
        let prelude = folder.appendingPathComponent("assets/prelude/prelude.loom")
        guard FileManager.default.fileExists(atPath: prelude.path) else { throw XCTSkip("assets come from a Telegram checkout") }
        size = CGSize(width: 420, height: 1200)
        let shared = try Prelude.cached(prelude)
        func document(_ name: String) throws -> Document { try Screen.compile(folder.appendingPathComponent("fixtures/\(name).loom"), prelude: shared) }
        func values(_ name: String, _ scenario: String?) throws -> [String: Value] { try Scenario(folder.appendingPathComponent("fixtures/\(name).mock.json"), name: scenario).state }
        let context = context(shared.libraries), profile = try document("peer.info.page"), person = try values("peer.info.page", "user")
        var opened: [String] = []
        shared.libraries.implementAction("settingsRoot.openScreen") { [weak self] arguments, _ in
            opened.append(arguments.first?.asString ?? "")
            self?.navigation.push(Page("Info", profile, context, state: person))
        }
        let settings = Page("Settings", try document("settings.root"), context, state: try values("settings.root", nil))
        try start(settings)
        XCTAssertGreaterThan(settings.document.runtime.root.children.count, 0)
        try click("general", in: settings.document)
        XCTAssertEqual(opened, ["settings.general"])
        let info = try XCTUnwrap(navigation.controller as? Page)
        settle()
        XCTAssertTrue(stage.screen.nestedScreens.contains { $0 === info.document.surface })
        Desktop.back.map { _ = $0() }
        settle()
        XCTAssertTrue(navigation.controller === settings)
        XCTAssertEqual(info.events, ["shown", "hidden"])
    }
}
#endif
