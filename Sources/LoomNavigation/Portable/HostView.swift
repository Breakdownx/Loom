#if LOOM_PORTABLE
import Foundation
import LoomCore
import LoomCoreAnimation
import LoomGeometry

package protocol LoomMoving: AnyObject {
    var hasMotion: Bool { get }
    var movesIn: LoomHostWindow? { get }
}

package protocol LoomHostMotionPlayer: AnyObject {
    var movesIn: LoomHostWindow? { get }
    var isWaiting: Bool { get }
    func advance(to time: TimeInterval) -> Bool
}

package extension LoomHostMotionPlayer {
    var isWaiting: Bool { false }
}

public enum LoomHostMotion {
    package static let timeline = LoomAnimationTimeline()
    public static var now: () -> TimeInterval = { LoomHostClock.now }
    public static var onNeedsFrame: (() -> Void)?
    public static var onNeedsWindowFrame: ((LoomHostWindow) -> Void)?
    public static var later: (TimeInterval, @escaping () -> Void) -> Void = { DispatchQueue.main.asyncAfter(deadline: .now() + $0, execute: $1) }
    public static var isRunning: Bool { timeline.hasAnimations || players.contains { !$0.isWaiting } }
    private static var players: [LoomHostMotionPlayer] = []
    private static var moving: [ObjectIdentifier: () -> LoomMoving?] = [:]

    package static func play(_ player: LoomHostMotionPlayer) {
        if !players.contains(where: { $0 === player }) { players.append(player) }
        if !player.isWaiting { requestFrame(in: player.movesIn) }
    }

    package static func stop(_ player: LoomHostMotionPlayer) { players.removeAll { $0 === player } }

    package private(set) static var latest = 0.0

    public static func advance(to time: TimeInterval) {
        latest = max(latest, time)
        timeline.advance(to: time)
        for player in players where !player.advance(to: time) { stop(player) }
    }

    package static func follow(_ view: LoomMoving) { moving[ObjectIdentifier(view)] = { [weak view] in view } }

    public static func isRunning(in window: LoomHostWindow) -> Bool {
        moving = moving.filter { $0.value()?.hasMotion == true }
        guard isRunning else { return false }
        let windows = players.filter { !$0.isWaiting }.map(\.movesIn) + moving.values.map { $0()?.movesIn }
        return windows.isEmpty || windows.contains { $0 == nil || $0 === window }
    }

    public static func requestFrame() { onNeedsFrame?() }

    public static func requestFrame(in window: @autoclosure () -> LoomHostWindow?) {
        guard let onNeedsWindowFrame, let window = window() else { return requestFrame() }
        onNeedsWindowFrame(window)
    }
}

package struct LoomHostViewPose {
    package let opacity: Double?
    package let offset: CGPoint
    package let scale: CGSize
    package let size: CGSize?
    package let content: CGRect?

    package init(opacity: Double?, offset: CGPoint, scale: CGSize, size: CGSize? = nil, content: CGRect? = nil) {
        (self.opacity, self.offset, self.scale, self.size, self.content) = (opacity, offset, scale, size, content)
    }
}

public protocol LoomTrackedEvent: LoomInputEvent {
    func reached(_ view: LoomHostView)
}

open class LoomHostView: NSObject, LoomFocusHost, LoomMoving {
    public enum Order { case above, below }

    public struct AutoresizingMask: OptionSet, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let width = AutoresizingMask(rawValue: 1)
        public static let height = AutoresizingMask(rawValue: 2)
        public static let minXMargin = AutoresizingMask(rawValue: 4)
        public static let maxXMargin = AutoresizingMask(rawValue: 8)
        public static let minYMargin = AutoresizingMask(rawValue: 16)
        public static let maxYMargin = AutoresizingMask(rawValue: 32)
    }

    public struct Identifier: RawRepresentable, Hashable, Sendable {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }
        public init(_ rawValue: String) { self.init(rawValue: rawValue) }
    }

    public private(set) weak var superview: LoomHostView?
    public private(set) var subviews: [LoomHostView] = []
    public private(set) weak var window: LoomViewWindow?
    public static let frameDidChangeNotification = Notification.Name("LoomHostViewFrameDidChange")
    public static let didMoveToWindowNotification = Notification.Name("LoomHostViewDidMoveToWindow")
    public static let boundsDidChangeNotification = Notification.Name("NSViewBoundsDidChangeNotification")
    public var isEventLess = false
    public var hostIdentifier: String?
    public var identifier: Identifier? {
        get { hostIdentifier.map(Identifier.init(rawValue:)) }
        set { hostIdentifier = newValue?.rawValue }
    }
    public var autoresizesSubviews = false
    public var autoresizingMask: AutoresizingMask = []
    public var userInteractionEnabled = true
    public var masksToBounds = true { didSet { LoomHostMotion.requestFrame(in: window) } }
    public var cornerRadius: CGFloat = 0 { didSet { LoomHostMotion.requestFrame(in: window) } }
    public var viewport: CGRect? { didSet { if viewport != oldValue { LoomHostMotion.requestFrame(in: window) } } }
    public var roundedClips: [LoomRoundedClip] = [] { didSet { if roundedClips != oldValue { LoomHostMotion.requestFrame(in: window) } } }
    public var maskedCorners = CACornerMask.all { didSet { LoomHostMotion.requestFrame(in: window) } }
    open var backgroundColor: LoomColor = .clear { didSet { LoomHostMotion.requestFrame(in: window) } }
    private let motion = LoomHostMotion.timeline.makeLayer()
    package var hasMotion: Bool { isSliding || isGrowing || isFading }
    package var movesIn: LoomHostWindow? { window }
    private var growth: LoomAnimationLayer?
    private var slide = 0
    private var growing = 0
    private var fade = 0
    private var slideEnd = (at: 0.0, isAwaited: false)
    private var growEnd = 0.0
    private var fadeEnd = (at: 0.0, isAwaited: false)
    public private(set) var isSliding = false { didSet { clipLag = nil } }
    package private(set) var isGrowing = false { didSet { clipLag = nil } }
    public private(set) var isFading = false
    package var clipLag: (viewport: LoomClipLag?, rounded: [LoomClipLag], travel: [CGFloat])?

    required public init(frame: CGRect) {
        self.frame = Self.sanitized(frame)
        super.init()
    }

    public override convenience init() { self.init(frame: .zero) }

    deinit {
        LoomHostMotion.timeline.remove(motion)
        growth.map(LoomHostMotion.timeline.remove)
        for view in subviews { view.superview = nil }
    }

    public var frame: CGRect {
        didSet {
            let fitted = Self.sanitized(frame)
            if fitted != frame { frame = fitted }
            guard frame != oldValue else { return }
            LoomHostMotion.requestFrame(in: window)
            guard frame.size != oldValue.size else { return NotificationCenter.default.post(name: Self.frameDidChangeNotification, object: self) }
            frameSizeDidChange(from: oldValue.size)
            if !isSettingSize { announceSize() }
        }
    }

    private var isSettingSize = false

    private func announceSize() {
        isSettingSize = true
        setFrameSize(frame.size)
        isSettingSize = false
    }

    public var bounds: CGRect { CGRect(origin: .zero, size: frame.size) }

    open var isHidden = false {
        didSet {
            guard isHidden != oldValue else { return }
            LoomHostMotion.requestFrame(in: window)
            if superview?.isHiddenOrHasHiddenAncestor != true { report(isHidden) }
        }
    }

    private func report(_ hidden: Bool) {
        if hidden { viewDidHide() } else { viewDidUnhide() }
        for view in subviews where !view.isHidden { view.report(hidden) }
    }

    open func viewDidHide() {}
    open func viewDidUnhide() {}

    open var alphaValue: CGFloat = 1 {
        didSet {
            stopFading()
            LoomHostMotion.requestFrame(in: window)
        }
    }

    public var preventsCapture = false { didSet { if preventsCapture != oldValue { LoomHostMotion.requestFrame(in: window) } } }
    open var shownColor: LoomColor { backgroundColor }
    open var mouseDownCanMoveWindow: Bool { false }
    open var isOpaque: Bool { false }
    public var frameCenterRotation: CGFloat = 0 {
        didSet {
            guard frameCenterRotation != oldValue else { return }
            LoomHostMotion.requestFrame(in: window)
            NotificationCenter.default.post(name: Self.frameDidChangeNotification, object: self)
        }
    }
    public var centerTurn: LoomViewTurn? { frameCenterRotation == 0 ? nil : LoomViewTurn(frameCenterRotation) }
    public var childHosts: [LoomHost] { subviews }
    public var frameWindow: LoomHostWindow? { window }
    public weak var chosenResponder: LoomHostView?
    open var nextResponder: LoomHostView? { get { chosenResponder ?? superview } set { chosenResponder = newValue === superview ? nil : newValue } }

    public var isHiddenOrHasHiddenAncestor: Bool {
        sequence(first: self) { $0.superview }.contains { $0.isHidden }
    }

    package func isInside(_ host: LoomHost) -> Bool {
        sequence(first: self) { $0.superview }.contains { $0 === host }
    }

    public func isDescendant(of view: LoomHostView) -> Bool { isInside(view) }

    package var backing: AnyObject?
    package var contextProvider: (() -> AnyObject?)?
    package var windowChanged: (() -> Void)?
    package var sizeChanged: ((CGSize) -> Void)?
    package var pose: (() -> LoomHostViewPose?)?

    public var shownScale: CGSize { pose?()?.scale ?? CGSize(width: 1, height: 1) }

    package var playedFrame: CGRect {
        let moved = frame.offsetBy(dx: CGFloat(motion.presentation.positionX), dy: CGFloat(motion.presentation.positionY))
        guard isGrowing, let change = growth?.presentation else { return moved }
        return CGRect(x: moved.minX, y: moved.minY, width: max(0, moved.width + CGFloat(change.positionX)), height: max(0, moved.height + CGFloat(change.positionY)))
    }

    public var shownFrame: CGRect {
        let resting = playedFrame
        guard let pose = pose?() else { return resting }
        let offset = pose.offset, scale = pose.scale, whole = pose.size ?? resting.size
        guard offset != .zero || scale != CGSize(width: 1, height: 1) || whole != resting.size else { return resting }
        let size = CGSize(width: whole.width * scale.width, height: whole.height * scale.height)
        return CGRect(x: resting.midX - size.width / 2 + offset.x, y: resting.midY - size.height / 2 + offset.y, width: size.width, height: size.height)
    }

    public var shownContent: CGRect? { pose?()?.content }

    public var shownOpacity: Double { pose?()?.opacity ?? (isFading ? motion.presentation.opacity : Double(alphaValue)) }

    open func frameSizeDidChange(from previous: CGSize) {
        sizeChanged?(previous)
        if autoresizesSubviews {
            for view in subviews { view.resize(by: CGSize(width: frame.width - previous.width, height: frame.height - previous.height)) }
        }
        NotificationCenter.default.post(name: Self.frameDidChangeNotification, object: self)
    }

    private func resize(by change: CGSize) {
        func share(_ change: CGFloat, _ before: AutoresizingMask, _ size: AutoresizingMask, _ after: AutoresizingMask) -> (origin: CGFloat, size: CGFloat) {
            let flexible = [before, size, after].filter(autoresizingMask.contains).count
            guard flexible > 0 else { return (0, 0) }
            let part = change / CGFloat(flexible)
            return (autoresizingMask.contains(before) ? part : 0, autoresizingMask.contains(size) ? part : 0)
        }
        let across = share(change.width, .minXMargin, .width, .maxXMargin), down = share(change.height, .minYMargin, .height, .maxYMargin)
        frame = CGRect(x: frame.minX + across.origin, y: frame.minY + down.origin, width: frame.width + across.size, height: frame.height + down.size)
    }

    open func layout() {}
    open func scrollWheel(with event: LoomInputEvent) { superview?.scrollWheel(with: event) }
    open func mouseDragged(with event: LoomInputEvent) { nextResponder?.mouseDragged(with: event) }
    open func mouseUp(with event: LoomInputEvent) { nextResponder?.mouseUp(with: event) }
    private var isPassingPinch = false

    open func magnify(with event: LoomInputEvent) {
        guard !isPassingPinch, let next = nextResponder else { return }
        isPassingPinch = true
        defer { isPassingPinch = false }
        (event as? LoomTrackedEvent)?.reached(next)
        next.magnify(with: event)
    }

    open func rotate(with event: LoomInputEvent) {
        guard !isPassingPinch, let next = nextResponder else { return }
        isPassingPinch = true
        defer { isPassingPinch = false }
        (event as? LoomTrackedEvent)?.reached(next)
        next.rotate(with: event)
    }

    open var needsLayout = false { didSet { if needsLayout, !oldValue { LoomHostMotion.requestFrame(in: window) } } }
    private var laidOutSize: CGSize?

    public func layoutIfNeeded() {
        guard needsLayout || laidOutSize != frame.size else { return }
        laidOutSize = frame.size
        layout()
        needsLayout = false
    }

    open func layoutSubtreeIfNeeded() {
        layoutIfNeeded()
        for view in subviews { view.layoutSubtreeIfNeeded() }
    }

    public private(set) var isPassingRightClick = false

    open func rightMouseDown(with event: LoomInputEvent) {
        guard !isPassingRightClick else { return }
        isPassingRightClick = true
        defer { isPassingRightClick = false }
        nextResponder?.rightMouseDown(with: event)
    }

    public var responderChain: [LoomHostView] {
        var chain = [self]
        while let next = chain.last?.nextResponder, !chain.contains(where: { $0 === next }) { chain.append(next) }
        return chain
    }

    private var subrole: LoomAccessibilitySubrole?
    open func accessibilitySubrole() -> LoomAccessibilitySubrole? { subrole }

    open func setAccessibilitySubrole(_ subrole: LoomAccessibilitySubrole?) {
        guard self.subrole != subrole else { return }
        self.subrole = subrole
        LoomHostMotion.requestFrame(in: window)
    }

    private var role: LoomAccessibilityRole?
    open func accessibilityRole() -> LoomAccessibilityRole? { role }

    open func setAccessibilityRole(_ role: LoomAccessibilityRole?) {
        guard self.role != role else { return }
        self.role = role
        LoomHostMotion.requestFrame(in: window)
    }

    private var label: String?
    open func accessibilityLabel() -> String? { label }

    open func setAccessibilityLabel(_ label: String?) {
        guard self.label != label else { return }
        self.label = label
        LoomHostMotion.requestFrame()
    }

    public var isInSecureTextField: Bool { sequence(first: self, next: \.superview).contains { $0.accessibilitySubrole() == .secureTextField } }

    open func deliver(_ event: LoomInputEvent) {
        switch event.eventKind {
        case .secondaryDown: rightMouseDown(with: event)
        case .scroll: scrollWheel(with: event)
        case .magnify: magnify(with: event)
        case .rotate: rotate(with: event)
        default: nextResponder?.deliver(event)
        }
    }

    open var isFlipped: Bool { true }
    public func setFrameOrigin(_ origin: CGPoint) { frame.origin = origin }
    open func setFrameSize(_ size: CGSize) {
        let outer = isSettingSize
        isSettingSize = true
        frame.size = size
        isSettingSize = outer
    }
    open func viewWillMove(toWindow window: LoomViewWindow?) {}
    open func viewDidMoveToWindow() {}
    open func liveResizeChanged(_ resizing: Bool) { for view in subviews { view.liveResizeChanged(resizing) } }
    open func viewDidChangeBackingProperties() {}

    func backingChanged() {
        viewDidChangeBackingProperties()
        for view in subviews { view.backingChanged() }
    }

    open func hitTest(_ point: CGPoint) -> LoomHostView? {
        hitTest(point, accepting: { _, _ in true })
    }

    package final func hitTest(_ point: CGPoint, accepting: (LoomHostView, LoomHostView) -> Bool) -> LoomHostView? {
        guard !isHidden, alphaValue > 0, userInteractionEnabled, viewport?.contains(point) != false else { return nil }
        let local = straightened(point)
        let inside = bounds.contains(local)
        guard inside || !masksToBounds else { return nil }
        for view in subviews.reversed() {
            if let hit = view.hitTest(local), accepting(view, hit) { return hit }
        }
        return inside && !isEventLess ? self : nil
    }

    open func accessibilityParent() -> Any? { superview }

    #if os(macOS)
    open override func accessibilityHitTest(_ point: CGPoint) -> Any? { accessibilityHit(point) }
    #else
    open func accessibilityHitTest(_ point: CGPoint) -> Any? { accessibilityHit(point) }
    #endif

    private func accessibilityHit(_ point: CGPoint) -> Any? {
        guard let window else { return self }
        let local = convert(window.convertPoint(fromScreen: point), from: nil)
        return subviews.reversed().lazy.filter { !$0.isHidden && !$0.isEventLess && $0.bounds.contains($0.straightened(local)) }.compactMap { $0.accessibilityHitTest(point) }.first ?? self
    }

    public func addSubview(_ view: LoomHostView) { addSubview(view, positioned: .above, relativeTo: nil) }

    public func addSubview(_ view: LoomHostView, positioned order: Order, relativeTo other: LoomHostView?) {
        guard view !== self, !isInside(view) else { return }
        if view.superview !== self {
            view.removeFromSuperview()
        } else {
            subviews.removeAll { $0 === view }
        }
        let edge = order == .above ? subviews.count : 0
        let index = other.flatMap { other in subviews.firstIndex { $0 === other } }.map { order == .above ? $0 + 1 : $0 } ?? edge
        subviews.insert(view, at: index)
        LoomHostMotion.requestFrame(in: window)
        guard view.superview !== self else { return }
        view.superview = self
        view.move(to: window)
        if !view.isHidden, isHiddenOrHasHiddenAncestor { view.report(true) }
    }

    public func replaceSubview(_ old: LoomHostView, with new: LoomHostView) {
        guard old !== new, old.superview === self, !isInside(new) else { return }
        addSubview(new, positioned: .above, relativeTo: old)
        old.removeFromSuperview()
    }

    package func takeSubview(_ view: LoomHostView) {
        guard view !== self, !isInside(view) else { return }
        guard let old = view.superview, old !== self, old.window === window else { return addSubview(view) }
        let wasHidden = view.isHiddenOrHasHiddenAncestor
        old.subviews.removeAll { $0 === view }
        subviews.append(view)
        view.superview = self
        view.viewport = nil
        if view.isHiddenOrHasHiddenAncestor != wasHidden { view.report(!wasHidden) }
        LoomHostMotion.requestFrame()
    }

    public func removeFromSuperview() {
        guard let superview else { return }
        let left = window, appears = !isHidden && superview.isHiddenOrHasHiddenAncestor
        superview.subviews.removeAll { $0 === self }
        self.superview = nil
        (viewport, roundedClips) = (nil, [])
        move(to: nil)
        if appears { report(false) }
        stopSliding()
        stopGrowing()
        stopFading()
        LoomHostMotion.requestFrame(in: left)
    }

    public func convert(_ point: CGPoint, from view: LoomHostView?) -> CGPoint {
        let own = windowPlace, other = view?.windowPlace ?? (.zero, false)
        guard !own.isTurned, !other.isTurned else { return fromWindow(view?.toWindow(point) ?? point) }
        return CGPoint(x: point.x + other.origin.x - own.origin.x, y: point.y + other.origin.y - own.origin.y)
    }

    public func convert(_ point: CGPoint, to view: LoomHostView?) -> CGPoint {
        let own = windowPlace, other = view?.windowPlace ?? (.zero, false)
        guard !own.isTurned, !other.isTurned else { return view?.fromWindow(toWindow(point)) ?? toWindow(point) }
        return CGPoint(x: point.x + own.origin.x - other.origin.x, y: point.y + own.origin.y - other.origin.y)
    }

    public func convert(_ rect: CGRect, from view: LoomHostView?) -> CGRect {
        guard !windowPlace.isTurned, view?.windowPlace.isTurned != true else { return rect.box { convert($0, from: view) } }
        return CGRect(origin: convert(rect.origin, from: view), size: rect.size)
    }

    public func convert(_ rect: CGRect, to view: LoomHostView?) -> CGRect {
        guard !windowPlace.isTurned, view?.windowPlace.isTurned != true else { return rect.box { convert($0, to: view) } }
        return CGRect(origin: convert(rect.origin, to: view), size: rect.size)
    }

    private var windowPlace: (origin: CGPoint, isTurned: Bool) {
        sequence(first: self) { $0.superview }.reduce((.zero, false)) { (CGPoint(x: $0.origin.x + $1.frame.minX, y: $0.origin.y + $1.frame.minY), $0.isTurned || $1.frameCenterRotation != 0) }
    }

    private func toWindow(_ point: CGPoint) -> CGPoint { sequence(first: self) { $0.superview }.reduce(point) { $1.placed($0) } }

    private func fromWindow(_ point: CGPoint) -> CGPoint { sequence(first: self) { $0.superview }.reversed().reduce(point) { $1.straightened($0) } }

    package func placed(_ point: CGPoint) -> CGPoint {
        let straight = CGPoint(x: point.x + frame.minX, y: point.y + frame.minY)
        return centerTurn?.apply(straight, around: CGPoint(x: frame.midX, y: frame.midY)) ?? straight
    }

    package func placed(_ rect: CGRect) -> CGRect { centerTurn == nil ? rect.offsetBy(dx: frame.minX, dy: frame.minY) : rect.box(placed) }

    package func straightened(_ point: CGPoint) -> CGPoint {
        let straight = centerTurn?.undo(point, around: CGPoint(x: frame.midX, y: frame.midY)) ?? point
        return CGPoint(x: straight.x - frame.minX, y: straight.y - frame.minY)
    }

    func move(to next: LoomViewWindow?) {
        guard window !== next else { return }
        viewWillMove(toWindow: next)
        if next == nil { window?.forget(self) }
        window = next
        viewDidMoveToWindow()
        if next != nil { viewDidChangeBackingProperties() }
        windowChanged?()
        NotificationCenter.default.post(name: Self.didMoveToWindowNotification, object: self)
        for view in subviews { view.move(to: next) }
    }

    package func place(in next: CGRect, _ timing: LoomAnimationTiming?) {
        let shown = playedFrame
        stopSliding()
        stopGrowing()
        frame = next
        guard let timing, timing.duration > 0 else { return }
        if shown.origin != frame.origin { slide(from: CGPoint(x: shown.minX - frame.minX, y: shown.minY - frame.minY), timing, completion: nil) }
        if shown.size != frame.size { grow(from: CGSize(width: shown.width - frame.width, height: shown.height - frame.height), timing) }
    }

    public func slide(from offset: CGPoint, _ timing: LoomAnimationTiming, completion: ((Bool) -> Void)?) {
        slide += 1
        let turn = slide
        slideEnd = (LoomHostMotion.now() + timing.delay + timing.duration, completion != nil)
        travel(motion, from: offset, timing, started: { isSliding = true }) { [weak self] finished in
            if let self, self.slide == turn { self.isSliding = false }
            completion?(finished)
        }
    }

    package func grow(from change: CGSize, _ timing: LoomAnimationTiming) {
        growing += 1
        let turn = growing, layer = growth ?? LoomHostMotion.timeline.makeLayer()
        growth = layer
        growEnd = LoomHostMotion.now() + timing.delay + timing.duration
        travel(layer, from: CGPoint(x: change.width, y: change.height), timing, started: { isGrowing = true }) { [weak self] _ in
            if let self, self.growing == turn { self.isGrowing = false }
        }
    }

    private func travel(_ layer: LoomAnimationLayer, from offset: CGPoint, _ timing: LoomAnimationTiming, started: () -> Void, completion: @escaping (Bool) -> Void) {
        let now = LoomHostMotion.now()
        LoomHostMotion.timeline.commit(at: now) {
            $0.set(layer, .positionX, to: Double(offset.x))
            $0.set(layer, .positionY, to: Double(offset.y))
        }
        started()
        LoomHostMotion.follow(self)
        let along: LoomAnimationProperty = offset.x != 0 ? .positionX : .positionY
        LoomHostMotion.timeline.commit(at: now) {
            $0.set(layer, along == .positionX ? .positionY : .positionX, to: 0, timing: timing)
            $0.set(layer, along, to: 0, timing: timing, completion: completion)
        }
        LoomHostMotion.requestFrame(in: window)
    }

    private func rest(_ layer: LoomAnimationLayer) {
        LoomHostMotion.timeline.commit(at: LoomHostMotion.now()) {
            $0.set(layer, .positionX, to: 0)
            $0.set(layer, .positionY, to: 0)
        }
    }

    public func stopSliding() {
        guard isSliding else { return }
        slide += 1
        isSliding = false
        rest(motion)
    }

    package func stopGrowing() {
        guard isGrowing else { return }
        growing += 1
        isGrowing = false
        growth.map(rest)
    }

    package var slid: CGPoint? { isSliding ? CGPoint(x: motion.presentation.positionX, y: motion.presentation.positionY) : nil }

    package var travel: [CGFloat]? {
        guard isSliding || isGrowing else { return nil }
        return [motion, growth].flatMap { [CGFloat($0?.presentation.positionX ?? 0), CGFloat($0?.presentation.positionY ?? 0)] }
    }

    package func showFade(from start: Double, to target: Double, _ timing: LoomAnimationTiming, completion: ((Bool) -> Void)?) {
        stopFading()
        runFade(from: start, to: target, timing, completion: completion)
    }

    public func fade(from start: Double, to target: Double, _ timing: LoomAnimationTiming, completion: ((Bool) -> Void)?) {
        alphaValue = CGFloat(target)
        runFade(from: start, to: target, timing, completion: completion)
    }

    private func runFade(from start: Double, to target: Double, _ timing: LoomAnimationTiming, completion: ((Bool) -> Void)?) {
        fade += 1
        let turn = fade, now = LoomHostMotion.now()
        LoomHostMotion.timeline.commit(at: now) { $0.set(motion, .opacity, to: start) }
        isFading = true
        LoomHostMotion.follow(self)
        fadeEnd = (now + timing.delay + timing.duration, completion != nil)
        LoomHostMotion.timeline.commit(at: now) {
            $0.set(motion, .opacity, to: target, timing: timing) { [weak self] finished in
                if let self, self.fade == turn { self.isFading = false }
                completion?(finished)
            }
        }
        LoomHostMotion.requestFrame(in: window)
    }

    package func stopFading() {
        guard isFading else { return }
        fade += 1
        isFading = false
        LoomHostMotion.timeline.commit(at: LoomHostMotion.now()) { $0.set(motion, .opacity, to: Double(alphaValue)) }
    }

    package var transitionEnd: Double? { [isSliding ? slideEnd.at : nil, isGrowing ? growEnd : nil, isFading ? fadeEnd.at : nil].compactMap { $0 }.max() }

    package func dropUnattendedMotion() {
        if !slideEnd.isAwaited { stopSliding() }
        stopGrowing()
        if !fadeEnd.isAwaited { stopFading() }
    }

    private static func sanitized(_ frame: CGRect) -> CGRect {
        func finite(_ value: CGFloat) -> CGFloat { value.isFinite ? value : 0 }
        return CGRect(x: finite(frame.origin.x), y: finite(frame.origin.y), width: max(0, finite(frame.size.width)), height: max(0, finite(frame.size.height)))
    }
}

public enum LoomAccessibilitySubrole { case secureTextField }

public protocol LoomWindowSystem: AnyObject {
    func isOccluded(_ window: LoomViewWindow) -> Bool?
    func visibleScreenFrame(of window: LoomViewWindow) -> CGRect?
    func setCaptureExclusion(_ rect: CGRect?, of window: LoomViewWindow) -> Bool
    func isFullScreen(_ window: LoomViewWindow) -> Bool?
    func titleChanged(of window: LoomViewWindow)
    func hasSheetOrMenu(_ window: LoomViewWindow) -> Bool
    func perform(in window: LoomViewWindow, _ work: () -> Void)
    func isOpen(_ window: LoomViewWindow) -> Bool
}

public extension LoomWindowSystem {
    func perform(in window: LoomViewWindow, _ work: () -> Void) { work() }
    func isOpen(_ window: LoomViewWindow) -> Bool { true }
}

open class LoomViewWindow: NSObject, LoomHostWindow {
    private static var numbers = 0
    public static let didBecomeKeyNotification = Notification.Name("LoomViewWindowDidBecomeKey")
    public static let didResignKeyNotification = Notification.Name("LoomViewWindowDidResignKey")
    public static let didChangeFocusNotification = Notification.Name("LoomViewWindowDidChangeFocus")
    public static let didChangeFrameScreenNotification = Notification.Name("LoomViewWindowDidChangeFrameScreen")
    public static let didChangeOcclusionStateNotification = Notification.Name("LoomViewWindowDidChangeOcclusionState")
    public static let didMiniaturizeNotification = Notification.Name("LoomViewWindowDidMiniaturize")
    public static let didDeminiaturizeNotification = Notification.Name("LoomViewWindowDidDeminiaturize")
    public let root: LoomHostView
    public let router = LoomWindowRouter(endsSwipeWithOwner: true)
    public var blocksSwipe: ((LoomViewWindow) -> Bool)?
    public weak var system: LoomWindowSystem? {
        didSet { NotificationCenter.default.post(name: Self.didChangeOcclusionStateNotification, object: self) }
    }
    public weak var frameScreen: LoomFrameScreen? {
        didSet { if frameScreen !== oldValue { NotificationCenter.default.post(name: Self.didChangeFrameScreenNotification, object: self) } }
    }
    open var title = "" { didSet { if title != oldValue { system?.titleChanged(of: self) } } }
    public var isMovable = true
    public var contentView: LoomHostView? { root }
    public var firstResponder: LoomFocusTarget? { focusTarget }
    public weak var pointerHost: LoomViewWindow?
    private static weak var underPointer: LoomViewWindow?
    private var pointer = CGPoint(x: -1, y: -1)
    public var mouseLocationOutsideOfEventStream: CGPoint {
        get {
            guard let other = Self.underPointer, other !== self, pointerHost === other || other.pointerHost === self else { return pointer }
            return convertPoint(fromScreen: other.convertPoint(toScreen: other.pointer))
        }
        set { (pointer, Self.underPointer) = (newValue, self) }
    }
    package weak var dragTarget: LoomHostView?
    public let windowNumber: Int
    public var origin = CGPoint.zero
    public var backingScaleFactor: CGFloat = 1 { didSet { if backingScaleFactor != oldValue { root.backingChanged() } } }
    public var isVisible = true {
        didSet {
            guard isVisible != oldValue else { return }
            NotificationCenter.default.post(name: Self.didChangeOcclusionStateNotification, object: self)
        }
    }
    public var isMiniaturized = false {
        didSet {
            guard isMiniaturized != oldValue else { return }
            NotificationCenter.default.post(name: isMiniaturized ? Self.didMiniaturizeNotification : Self.didDeminiaturizeNotification, object: self)
        }
    }
    public var inLiveResize = false { didSet { if inLiveResize != oldValue { root.liveResizeChanged(inLiveResize) } } }
    public private(set) var focusTarget: LoomFocusTarget?
    public var onFocusChange: ((LoomFocusTarget?) -> Void)?
    public var isKeyWindow = true {
        didSet {
            guard isKeyWindow != oldValue else { return }
            NotificationCenter.default.post(name: isKeyWindow ? Self.didBecomeKeyNotification : Self.didResignKeyNotification, object: self)
         }
    }

    public init(size: CGSize) {
        Self.numbers += 1
        windowNumber = Self.numbers
        root = LoomHostView(frame: CGRect(origin: .zero, size: size))
        super.init()
        root.autoresizesSubviews = true
        root.move(to: self)
    }

    deinit { root.move(to: nil) }

    public var frame: CGRect {
        get { CGRect(origin: origin, size: root.frame.size) }
        set {
            origin = newValue.origin
            root.frame = CGRect(origin: .zero, size: newValue.size)
        }
    }

    package func pointerLeft(at point: CGPoint) { pointer = point }
    open func setFrameOrigin(_ origin: CGPoint) { self.origin = origin }
    public func convertPoint(toScreen point: CGPoint) -> CGPoint { CGPoint(x: point.x + origin.x, y: point.y + origin.y) }
    public func convertPoint(fromScreen point: CGPoint) -> CGPoint { CGPoint(x: point.x - origin.x, y: point.y - origin.y) }
    open func makeKeyAndOrderFront(_ sender: Any?) { (isVisible, isKeyWindow) = (true, true) }
    open func orderFrontRegardless() { isVisible = true }
    open var canBecomeKey: Bool { true }
    public var isOccluded: Bool? { isVisible ? system?.isOccluded(self) : true }
    open var isFullScreen: Bool? { system?.isFullScreen(self) }
    open var visibleScreenFrame: CGRect? { system?.visibleScreenFrame(of: self) }

    public private(set) var captureExclusion: CGRect?

    @discardableResult
    public func setCaptureExclusion(_ rect: CGRect?) -> Bool {
        captureExclusion = rect
        return system?.setCaptureExclusion(rect, of: self) ?? (rect == nil)
    }

    @discardableResult
    open func makeFirstResponder(_ target: LoomFocusTarget?) -> Bool {
        guard focusTarget !== target else { return true }
        let left = focusTarget
        focusTarget = target
        (left as? LoomFocusObserver)?.focusChanged(false)
        if focusTarget === target { (target as? LoomFocusObserver)?.focusChanged(true) }
        onFocusChange?(target)
        NotificationCenter.default.post(name: Self.didChangeFocusNotification, object: self)
        return true
    }

    func forget(_ view: LoomHostView) {
        if focusTarget === view { makeFirstResponder(nil) }
    }
}

package extension LoomHostWindow {
    var focusedHost: LoomFocusHost? { focusTarget as? LoomFocusHost }

    func focus(_ host: LoomFocusHost) -> Bool { (self as? LoomViewWindow)?.makeFirstResponder(host) ?? false }
}

public extension LoomHost {
    var hostView: LoomHostView? { self as? LoomHostView }
}

public typealias LoomStageView = LoomHostView

package extension LoomHost {
    var stageOpacity: Float {
        get { hostView.map { Float($0.alphaValue) } ?? 1 }
        set { hostView?.alphaValue = CGFloat(newValue) }
    }

    var isPlaced: Bool { hostView?.superview != nil }

    func moveOnStage(to origin: CGPoint) { frame.origin = origin }
}

extension LoomHost {
    var stageView: LoomHostView? { hostView }
}

extension LoomHostView {
    var hasStageLayer: Bool { true }
    func prepareStageReveal(_ attach: () -> Void) -> () -> Void { attach(); return {} }
    func makeStageUnderlay(in _: CGRect) -> LoomHostLayer? { nil }
}
#endif
