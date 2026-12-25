import Foundation
import LoomCore
import LoomCoreAnimation
import LoomGeometry

public final class LoomNavigationStage: LoomStageView {
    public var swipeBackUsesDistanceThreshold = false
    private static var leaving: [ObjectIdentifier: Int] = [:]
    private static var departures = 0

    func attach(_ host: LoomHost) {
        if let view = host.stageView { addSubview(view) }
    }

    func insert(_ host: LoomHost, above: Bool, relativeTo other: LoomHost?) {
        guard let view = host.stageView else { return }
        addSubview(view, positioned: above ? .above : .below, relativeTo: other?.stageView)
    }

    public func prepareTransition(to incoming: LoomHost, from outgoing: LoomHost, isPush: Bool, updateHeaders: () -> Void) -> () -> Void {
        guard let view = incoming.stageView else { return {} }
        let relative = outgoing.stageView?.superview === self ? outgoing : nil
        return view.prepareStageReveal {
            insert(incoming, above: isPush, relativeTo: relative)
            updateHeaders()
        }
    }

    func keepHeader(_ header: LoomHost) -> () -> Void {
        guard let view = header.stageView else { return {} }
        let returns = Self.leaving.removeValue(forKey: ObjectIdentifier(view)) != nil
        if view.superview !== self { addSubview(view) }
        return { if returns { view.stopSliding() } }
    }

    func underlay(in page: LoomHost) -> LoomHostLayer? {
        page.stageView?.makeStageUnderlay(in: frame)
    }

    public static func dismissHeader(_ view: LoomHost, height: CGFloat, animated: Bool) {
        let motion = headerMotion
        guard animated, motion.duration > 0, let header = view.stageView, header.hasStageLayer,
              let travel = LoomHeaderRows.dismissal(top: view.frame.minY, height: height) else {
            if let header = view.stageView, leaving.removeValue(forKey: ObjectIdentifier(header)) != nil {
                header.stopSliding()
            }
            view.removeFromSuperview()
            return
        }
        view.moveOnStage(to: CGPoint(x: header.frame.minX, y: header.frame.minY - travel))
        departures += 1
        let turn = departures, id = ObjectIdentifier(header)
        leaving[id] = turn
        header.slide(from: CGPoint(x: 0, y: travel), LoomAnimationTiming(kind: motion.timing.kind, duration: motion.duration, delay: 0)) { [weak header] _ in
            guard leaving[id] == turn else { return }
            leaving[id] = nil
            header?.removeFromSuperview()
        }
    }

    public func setPageFrame(_ frame: CGRect, for page: LoomHost, animated: Bool) {
        guard let view = page.stageView else { return }
        switch LoomPageFrameChange.step(from: view.frame, to: frame, animated: animated, hasLayer: view.hasStageLayer) {
        case .keep:
            return
        case .place:
            view.place(in: frame, nil)
        case .animate:
            let motion = Self.headerMotion
            view.place(in: frame, LoomAnimationTiming(kind: motion.timing.kind, duration: motion.duration, delay: 0))
        }
    }

    public static func move(_ host: LoomHost, to x: CGFloat, duration: TimeInterval, animated: Bool = true, curve: LoomStageCurve? = nil, timing: LoomStageTiming? = nil, completion: ((Bool) -> Void)? = nil) {
        guard x.isFinite, let view = host.stageView else {
            completion?(false)
            return
        }
        let target = CGPoint(x: x, y: view.frame.minY)
        guard view.hasStageLayer else {
            host.moveOnStage(to: target)
            completion?(true)
            return
        }
        let change = LoomStageChange(from: Double(view.frame.minX), to: Double(x), running: view.isSliding, shown: Double(view.shownFrame.minX), duration: duration, animated: animated)
        if case .stop = change { view.stopSliding() }
        host.moveOnStage(to: target)
        guard case let .run(plan) = change else {
            completion?(true)
            return
        }
        view.slide(from: CGPoint(x: CGFloat(plan.from - plan.to), y: 0), animation(plan.duration, curve, timing), completion: completion)
    }

    public static func fade(_ host: LoomHost, to value: Float, duration: TimeInterval, animated: Bool = true, curve: LoomStageCurve? = nil, timing: LoomStageTiming? = nil) {
        guard value.isFinite, let view = host.stageView, view.hasStageLayer else { return }
        let target = min(1, max(0, value))
        switch LoomStageChange(from: Double(host.stageOpacity), to: Double(target), running: view.isFading, shown: view.shownOpacity, duration: duration, animated: animated) {
        case let .run(plan):
            view.fade(from: plan.from, to: plan.to, animation(plan.duration, curve, timing), completion: nil)
        case .stop:
            view.stopFading()
            host.stageOpacity = target
        case .keep:
            if !animated || host.stageOpacity != target {
                host.stageOpacity = target
            }
        }
    }

    private static func animation(_ duration: TimeInterval, _ curve: LoomStageCurve?, _ timing: LoomStageTiming?) -> LoomAnimationTiming {
        LoomAnimationTiming(kind: timing?.kind ?? curve?.kind ?? LoomStageTiming.navigation(duration: duration), duration: duration, delay: 0)
    }
}
