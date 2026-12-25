import Foundation
import LoomCore
import LoomCoreAnimation
import LoomGeometry
#if !LOOM_PORTABLE
import AppKit
import LoomCoreAnimationCA
#endif

#if LOOM_PORTABLE
public typealias LoomStageView = LoomHostView
#endif

package extension LoomHost {
    #if LOOM_PORTABLE
    var stageOpacity: Float {
        get { hostView.map { Float($0.alphaValue) } ?? 1 }
        set { hostView?.alphaValue = CGFloat(newValue) }
    }
    var isPlaced: Bool { hostView?.superview != nil }
    func moveOnStage(to origin: CGPoint) { frame.origin = origin }
    #else
    var stageOpacity: Float {
        get { hostLayer?.opacity ?? 1 }
        set { hostLayer?.opacity = newValue }
    }
    func moveOnStage(to origin: CGPoint) { appKitView?.setFrameOrigin(origin) }
    #endif
}

private extension LoomHost {
    #if LOOM_PORTABLE
    var stageView: LoomHostView? { hostView }
    #else
    var stageView: NSView? { appKitView }
    #endif
}

public final class LoomNavigationStage: LoomStageView {
    public var swipeBackUsesDistanceThreshold = false

    #if LOOM_PORTABLE
    private static var leaving: [ObjectIdentifier: Int] = [:]
    private static var departures = 0
    #else
    private static let positionKey = "position"
    private static let opacityKey = "opacity"

    private final class AnimationCompletion: NSObject, CAAnimationDelegate {
        var completion: ((Bool) -> Void)?
        init(_ completion: @escaping (Bool) -> Void) { self.completion = completion }
        func animationDidStop(_ anim: CAAnimation, finished flag: Bool) { completion?(flag) }
    }
    #endif

    func attach(_ host: LoomHost) {
        if let view = host.stageView { addSubview(view) }
    }

    func insert(_ host: LoomHost, above: Bool, relativeTo other: LoomHost?) {
        guard let view = host.stageView else { return }
        addSubview(view, positioned: above ? .above : .below, relativeTo: other?.stageView)
    }

    public func prepareTransition(to incoming: LoomHost, from outgoing: LoomHost, isPush: Bool, updateHeaders: () -> Void) -> () -> Void {
        guard incoming.stageView != nil else { return {} }
        let relative = outgoing.stageView?.superview === self ? outgoing : nil
        #if LOOM_PORTABLE
        insert(incoming, above: isPush, relativeTo: relative)
        updateHeaders()
        return {}
        #else
        let layer = incoming.hostLayer
        let detached = layer?.superlayer == nil, opacity = layer?.opacity ?? 1
        if detached { layer?.opacity = 0 }
        insert(incoming, above: isPush, relativeTo: relative)
        updateHeaders()
        if detached { CATransaction.flush() }
        return { if detached { layer?.opacity = opacity } }
        #endif
    }

    func keepHeader(_ header: LoomHost) -> () -> Void {
        guard let view = header.stageView else { return {} }
        #if LOOM_PORTABLE
        let returns = Self.leaving.removeValue(forKey: ObjectIdentifier(view)) != nil
        if view.superview !== self { addSubview(view) }
        return { if returns { view.stopSliding() } }
        #else
        let dismissal = view.layer?.animation(forKey: Self.positionKey)?.delegate as? AnimationCompletion
        dismissal?.completion = nil
        if view.superview !== self { addSubview(view) }
        return {
            guard let dismissal, view.layer?.animation(forKey: Self.positionKey)?.delegate === dismissal else { return }
            view.layer?.removeAnimation(forKey: Self.positionKey)
        }
        #endif
    }

    func underlay(in page: LoomHost) -> LoomHostLayer? {
        #if LOOM_PORTABLE
        return nil
        #else
        guard let host = page.hostLayer else { return nil }
        let underlay = CALayer()
        underlay.frame = CGRect(x: frame.minX, y: -page.frame.minY, width: frame.width, height: frame.height)
        host.insertSublayer(underlay, at: 0)
        return underlay
        #endif
    }

    public static func dismissHeader(_ view: LoomHost, height: CGFloat, animated: Bool) {
        let motion = headerMotion
        guard animated, motion.duration > 0, let travel = LoomHeaderRows.dismissal(top: view.frame.minY, height: height) else {
            #if LOOM_PORTABLE
            if let header = view.hostView, leaving.removeValue(forKey: ObjectIdentifier(header)) != nil { header.stopSliding() }
            #else
            if let layer = view.hostLayer, let dismissal = layer.animation(forKey: positionKey)?.delegate as? AnimationCompletion {
                dismissal.completion = nil
                layer.removeAnimation(forKey: positionKey)
            }
            #endif
            view.removeFromSuperview()
            return
        }
        #if LOOM_PORTABLE
        guard let header = view.hostView else {
            view.removeFromSuperview()
            return
        }
        header.frame.origin.y -= travel
        departures += 1
        let turn = departures, id = ObjectIdentifier(header)
        leaving[id] = turn
        header.slide(from: CGPoint(x: 0, y: travel), LoomAnimationTiming(kind: motion.timing.kind, duration: motion.duration, delay: 0)) { [weak header] _ in
            guard leaving[id] == turn else { return }
            leaving[id] = nil
            header?.removeFromSuperview()
        }
        #else
        guard let layer = view.hostLayer else {
            view.removeFromSuperview()
            return
        }
        let from = layer.position, animation = CABasicAnimation(keyPath: "position")
        animation.fromValue = NSValue(point: from)
        animation.toValue = NSValue(point: CGPoint(x: from.x, y: from.y - travel))
        animation.duration = motion.duration
        animation.timingFunction = motion.timing
        animation.fillMode = .forwards
        animation.isRemovedOnCompletion = false
        animation.delegate = AnimationCompletion { [weak view] _ in view?.removeFromSuperview() }
        layer.add(animation, forKey: positionKey)
        #endif
    }

    public func setPageFrame(_ frame: CGRect, for page: LoomHost, animated: Bool) {
        guard let view = page.stageView else { return }
        #if LOOM_PORTABLE
        let hasLayer = true
        #else
        let layer = view.layer, hasLayer = layer != nil
        #endif
        switch LoomPageFrameChange.step(from: view.frame, to: frame, animated: animated, hasLayer: hasLayer) {
        case .keep: return
        case .place:
            #if LOOM_PORTABLE
            view.place(in: frame, nil)
            #else
            layer?.removeAnimation(forKey: "loom.header.position")
            layer?.removeAnimation(forKey: "loom.header.bounds")
            view.frame = frame
            #endif
        case .animate:
            #if LOOM_PORTABLE
            let motion = Self.headerMotion
            view.place(in: frame, LoomAnimationTiming(kind: motion.timing.kind, duration: motion.duration, delay: 0))
            #else
            guard let layer else { return }
            let presentation = layer.presentation() ?? layer, y = presentation.position.y, bounds = presentation.bounds
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            view.frame = frame
            let change = LoomPageFrameChange(shownY: y, shownBounds: bounds, placedY: layer.position.y, placedBounds: layer.bounds)
            if let y = change.slidesFrom { Self.animate(layer, key: "loom.header.position", keyPath: "position.y", from: y, to: layer.position.y, duration: Self.headerMotion.duration, curve: nil, timing: Self.headerMotion.timing) }
            if let bounds = change.growsFrom { Self.animate(layer, key: "loom.header.bounds", keyPath: "bounds", from: NSValue(rect: bounds), to: NSValue(rect: layer.bounds), duration: Self.headerMotion.duration, curve: nil, timing: Self.headerMotion.timing) }
            CATransaction.commit()
            #endif
        }
    }

    public static func move(_ host: LoomHost, to x: CGFloat, duration: TimeInterval, animated: Bool = true, curve: LoomStageCurve? = nil, timing: LoomStageTiming? = nil, completion: ((Bool) -> Void)? = nil) {
        guard x.isFinite, let view = host.stageView else {
            completion?(false)
            return
        }
        let target = CGPoint(x: x, y: view.frame.minY)
        #if !LOOM_PORTABLE
        guard let layer = view.layer else {
            host.moveOnStage(to: target)
            completion?(true)
            return
        }
        #endif
        #if LOOM_PORTABLE
        let change = LoomStageChange(from: Double(view.frame.minX), to: Double(x), running: view.isSliding, shown: Double(view.shownFrame.minX), duration: duration, animated: animated)
        if case .stop = change { view.stopSliding() }
        #else
        let change = LoomStageChange(from: Double(view.frame.minX), to: Double(x), running: layer.animation(forKey: positionKey) != nil, shown: layer.presentation().map { Double($0.frame.minX) }, duration: duration, animated: animated)
        if case .stop = change { layer.removeAnimation(forKey: positionKey) }
        #endif
        host.moveOnStage(to: target)
        guard case let .run(plan) = change else {
            completion?(true)
            return
        }
        let offset = CGPoint(x: CGFloat(plan.from - plan.to), y: 0)
        #if LOOM_PORTABLE
        view.slide(from: offset, animation(plan.duration, curve, timing), completion: completion)
        #else
        animate(layer, key: positionKey, from: NSValue(point: offset), to: NSValue(point: .zero), duration: plan.duration, curve: curve, timing: timing, additive: true, completion: completion)
        #endif
    }

    public static func fade(_ view: LoomHost, to value: Float, duration: TimeInterval, animated: Bool = true, curve: LoomStageCurve? = nil, timing: LoomStageTiming? = nil) {
        let target = min(1, max(0, value))
        #if LOOM_PORTABLE
        guard value.isFinite, let host = view.hostView else { return }
        switch LoomStageChange(from: Double(host.alphaValue), to: Double(target), running: host.isFading, shown: host.shownOpacity, duration: duration, animated: animated) {
        case let .run(plan): host.fade(from: plan.from, to: plan.to, animation(plan.duration, curve, timing), completion: nil)
        case .keep where animated && host.alphaValue == CGFloat(target): break
        case .stop, .keep: host.alphaValue = CGFloat(target)
        }
        #else
        guard value.isFinite, let layer = view.hostLayer else { return }
        switch LoomStageChange(from: Double(layer.opacity), to: Double(target), running: layer.animation(forKey: opacityKey) != nil, shown: layer.presentation().map { Double($0.opacity) }, duration: duration, animated: animated) {
        case let .run(plan): animate(layer, key: opacityKey, from: Float(plan.from), to: Float(plan.to), duration: plan.duration, curve: curve, timing: timing)
        case .stop: layer.removeAnimation(forKey: opacityKey)
        case .keep: break
        }
        layer.opacity = target
        #endif
    }

    #if LOOM_PORTABLE
    private static func animation(_ duration: TimeInterval, _ curve: LoomStageCurve?, _ timing: LoomStageTiming?) -> LoomAnimationTiming {
        LoomAnimationTiming(kind: timing?.kind ?? curve?.kind ?? LoomStageTiming.navigation(duration: duration), duration: duration, delay: 0)
    }
    #else
    private static func animate(_ layer: CALayer, key: String, keyPath: String? = nil, from: Any, to: Any, duration: CFTimeInterval, curve: CAMediaTimingFunctionName?, timing: CAMediaTimingFunction? = nil, additive: Bool = false, completion: ((Bool) -> Void)? = nil) {
        let animation: CABasicAnimation
        if let timing = timing ?? curve.map(CAMediaTimingFunction.init(name:)) {
            animation = CABasicAnimation(keyPath: keyPath ?? key)
            animation.duration = duration
            animation.timingFunction = timing
        } else {
            animation = CASpringAnimation.navigation(keyPath: keyPath ?? key, duration: duration)
        }
        animation.fromValue = from
        animation.toValue = to
        animation.fillMode = .forwards
        animation.delegate = completion.map(AnimationCompletion.init)
        animation.isAdditive = additive
        layer.add(animation, forKey: key)
    }
    #endif
}
