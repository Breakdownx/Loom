#if LOOM_PORTABLE
import Foundation
import LoomCore
import LoomCoreAnimation
import LoomNavigation

extension LoomDrawerCurvePlan {
    var stageTiming: LoomStageTiming {
        switch self {
        case .linear: return LoomStageTiming(name: .linear)
        case .easeIn: return LoomStageTiming(name: .easeIn)
        case .easeOut: return LoomStageTiming(name: .easeOut)
        case .easeInOut: return LoomStageTiming(name: .easeInEaseOut)
        case let .cubic(x1, y1, x2, y2): return LoomStageTiming(controlPoints: x1, y1, x2, y2)
        }
    }
}

extension LoomHost {
    func moveDrawer(to frame: CGRect, duration: TimeInterval, timing: LoomStageTiming) {
        hostView?.place(in: frame, duration > 0 ? LoomAnimationTiming(kind: timing.kind, duration: duration, delay: 0) : nil)
    }
}

enum LoomDrawerSurface {
    static func animate(animated: Bool, completion: (() -> Void)?, _ body: ((() -> Void)?) -> Void) {
        body(animated ? completion : nil)
        if !animated { completion?() }
    }
}

extension SimpleLayer {
    func copyDrawerPose(to next: SimpleLayer?) { next?.setAffineTransform(affineTransform) }
    var shownDrawerSlide: CGFloat? { placedTransform.tx }
    var shownDrawerScrim: CGFloat? { shownBackground?.alpha }

    func animateDrawerSlide(from: CGFloat, to: CGFloat, curve: LoomCurve?, key: String, completion: (() -> Void)?) {
        setAffineTransform(LoomTransform(translationX: to, y: 0))
        if let curve { apply(curve, keyPath: "transform.translation.x", from: from, to: to, key: key) { _ in completion?() } }
    }

    func animateDrawerScrim(from: CGFloat, to: CGFloat, curve: LoomCurve?, key: String) {
        let end = LoomColor.loomSRGB(red: 0, green: 0, blue: 0, alpha: to)
        backgroundColor = end
        if let curve { apply(curve, keyPath: "backgroundColor", from: LoomColor.loomSRGB(red: 0, green: 0, blue: 0, alpha: from), to: end, key: key) }
    }
}
#endif
