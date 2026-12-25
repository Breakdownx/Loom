import Foundation
import LoomCore
import LoomLayoutPlans
import LoomNavigation

public enum LoomEasing {
    public static var easeOutCirc: LoomStageTiming { LoomDrawerCurvePlan.easeOutCirc.stageTiming }
    public static var easeInCirc: LoomStageTiming { LoomDrawerCurvePlan.easeInCirc.stageTiming }
}

public struct LoomDrawerMotion: Equatable {
    let plan: LoomDrawerMotionPlan

    public var duration: TimeInterval { plan.duration }
    public var enter: LoomStageTiming { plan.enter.stageTiming }
    public var exit: LoomStageTiming { plan.exit.stageTiming }

    public static func named(_ curve: String?, milliseconds: Double? = nil) -> LoomDrawerMotion {
        LoomDrawerMotion(plan: .named(curve, milliseconds: milliseconds))
    }

    public func move(_ host: LoomHost, to frame: CGRect) {
        host.moveDrawer(to: frame, duration: duration, timing: enter)
    }
}

extension LoomView {
    static var liveDrawers = LoomWeakSet<LoomDrawer>()
}

private final class LoomDrawerSlot: LoomHostFramedControl {
    let view: LoomPlatformView
    var mountHost: LoomHost { view }

    init(_ view: LoomPlatformView) {
        self.view = view
    }

    func update(_ element: Element, theme: LoomTheme, animated: Bool) {}
}

private final class LoomDrawerSource {
    weak var drawer: LoomDrawer?
    var presented: LoomDrawer?
}

public final class LoomDrawer: LoomDrawerHost {
    public let view: LoomView
    public private(set) var content: LoomView
    public let motion: LoomDrawerMotion
    public var maximumPanelWidth: CGFloat = 304 { didSet { view.needsLayout = true } }
    public var minimumGap: CGFloat = 36 { didSet { view.needsLayout = true } }
    public var scrimOpacity: CGFloat = 0.32
    public var rightToLeft: Bool = LoomView.interfaceRightToLeft
    public var onDismiss: (() -> Void)?
    public static var reducesMotion: () -> Bool = { LoomView.input.reducesMotion }
    public var isClosing: Bool { state.isClosing }
    var state = LoomDrawerState()
    private var keyMonitor: LoomEventMonitor?
    private let source = LoomDrawerSource()

    public init(content: LoomView, motion: LoomDrawerMotion = .named(nil)) {
        self.content = content
        self.motion = motion
        let source = self.source
        view = LoomView(document: LoomPlans.drawer, frame: .zero, media: { _, _ in source.drawer.map { LoomDrawerSlot($0.content) } }, trust: .app)
        source.drawer = self
        view.wantsLayer = true
        view.backgroundToken = "clear"
        view.autoresizingMask = [.width, .height]
        view.acceptsFocus = false
        view.onHostLayout = { [weak self] in self?.layout() }
        view.hostHitTest = { [weak self] _, fallback in self?.isClosing == true ? nil : fallback() }
        view.onHostPrimaryPointer = { [weak self] event, point in self?.pointer(event, at: point) ?? false }
        view.onWindowChange = { [weak self] change in
            guard case .attachment(nil) = change else { return }
            self?.watchKeys(false)
        }
        LoomView.liveDrawers.insert(self)
        render()
    }

    deinit {
        keyMonitor?.cancel()
    }

    public static func hosting(_ view: LoomPlatformView) -> LoomDrawer? {
        LoomView.liveDrawers.live.first { $0.view === view }
    }

    public var bounds: CGRect { view.bounds }

    var geometry: DrawerGeometry {
        DrawerGeometry(size: bounds.size, maximumPanelWidth: maximumPanelWidth, minimumGap: minimumGap, rightToLeft: rightToLeft)
    }

    public var panelWidth: CGFloat { geometry.panelWidth }
    public var panelFrame: CGRect { geometry.panelFrame }

    private func render() {
        view.runtime.set("view", .record(["panels": .list([.string(state.panel)])]))
        view.updateNow()
    }

    private func layout() {
        if content.frame != panelFrame { content.frame = panelFrame }
    }

    public func present(in parent: LoomPlatformView) {
        LoomView.liveDrawers.live.filter { $0 !== self && $0.view.superview === parent }.forEach { $0.removeImmediately() }
        source.presented = self
        open {
            view.frame = parent.bounds
            parent.addSubview(view)
            content.frame = panelFrame
            content.layoutSubtreeIfNeeded()
        }
    }

    public func replaceContent(_ next: LoomView) {
        guard next !== content else { return }
        let previous = content
        content = next
        next.frame = panelFrame
        state.replaceContent()
        render()
        Self.passPose(of: previous, to: next)
    }

    public func dismiss() { close() }

    public func removeImmediately() { discard() }

    private func pointer(_ event: LoomPlatformEvent, at point: CGPoint) -> Bool {
        let pointer: LoomDrawerPointer
        switch event.eventKind {
        case .primaryDown: pointer = .down
        case .primaryDragged: pointer = .dragged
        case .primaryUp: pointer = .up
        default: return false
        }
        guard passesPointer(pointer, at: point) else { return true }
        if pointer == .dragged { view.nextResponder?.mouseDragged(with: event) } else { view.nextResponder?.mouseUp(with: event) }
        return true
    }

    func consumesKey(_ event: LoomInputEvent) -> Bool {
        !passesKey(event.keyCode, hasCommand: event.eventModifiers.contains(.command), sameWindow: view.window != nil && event.eventWindow === view.window)
    }

    func watchKeys(_ watches: Bool) {
        guard watches != (keyMonitor != nil) else { return }
        keyMonitor?.cancel()
        keyMonitor = watches ? LoomView.input.monitor([.keyDown]) { [weak self] in self?.consumesKey($0) ?? false } : nil
    }

    func leave() {
        view.removeFromSuperview()
        let callback = onDismiss
        onDismiss = nil
        source.presented = nil
        callback?()
    }

    var motionDuration: Double { LoomDrawer.reducesMotion() ? 0 : motion.duration }

    static func passPose(of previous: LoomView, to next: LoomView) {
        previous.layer?.copyDrawerPose(to: next.layer)
    }

    func play(_ transition: LoomDrawerTransition, completion: (() -> Void)?) {
        content.wantsLayer = true
        guard let panel = content.layer, let scrim = view.layer else {
            completion?()
            return
        }
        let curves = motion.plan.curves(entering: transition.entering)
        let slideFrom = transition.entering ? transition.slide.start : panel.shownDrawerSlide ?? transition.slide.start
        let scrimFrom = transition.entering ? transition.scrim.start : scrim.shownDrawerScrim ?? transition.scrim.start
        let slideCurve = transition.duration > 0 ? LoomCurve.timed(curves.slide.timing, duration: transition.duration, delay: 0) : nil
        let scrimCurve = transition.duration > 0 ? LoomCurve.timed(curves.scrim.timing, duration: transition.duration, delay: 0) : nil
        LoomDrawerSurface.animate(animated: transition.duration > 0, completion: completion) { done in
            scrim.animateDrawerScrim(from: scrimFrom, to: transition.scrim.target, curve: scrimCurve, key: LoomDrawer.scrimKey)
            panel.animateDrawerSlide(from: slideFrom, to: transition.slide.target, curve: slideCurve, key: LoomDrawer.slideKey, completion: done)
        }
    }

    static let slideKey = "loom.drawer.slide"
    static let scrimKey = "loom.drawer.scrim"
}
