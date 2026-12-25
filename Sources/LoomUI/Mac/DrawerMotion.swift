import Foundation
import LoomCore
import LoomCoreAnimation
import LoomCoreAnimationCA
import LoomNavigation

extension LoomDrawerCurvePlan {
    var stageTiming: LoomStageTiming { timing.function }
}

extension LoomHost {
    func moveDrawer(to frame: CGRect, duration: TimeInterval, timing: LoomStageTiming) {
        move(to: frame, duration: duration, timing: timing)
    }
}

enum LoomDrawerSurface {
    static func animate(animated: Bool, completion: (() -> Void)?, _ body: ((() -> Void)?) -> Void) {
        LoomLayerTransaction.begin(animated: false)
        if let completion { LoomLayerTransaction.onCompletion(completion) }
        body(nil)
        LoomLayerTransaction.commit()
    }
}

extension CALayer {
    func copyDrawerPose(to next: CALayer?) { next?.transform = transform }

    var shownDrawerSlide: CGFloat? {
        ((presentation()?.value(forKeyPath: "transform.translation.x") ?? value(forKeyPath: "transform.translation.x")) as? NSNumber).map { CGFloat($0.doubleValue) }
    }

    var shownDrawerScrim: CGFloat? {
        (presentation()?.backgroundColor ?? backgroundColor)?.alpha
    }

    func animateDrawerSlide(from: CGFloat, to: CGFloat, curve: LoomCurve?, key: String, completion: (() -> Void)?) {
        setValue(to, forKeyPath: "transform.translation.x")
        if let curve { add(curve.animation(keyPath: "transform.translation.x", from: from, to: to), forKey: key) }
    }

    func animateDrawerScrim(from: CGFloat, to: CGFloat, curve: LoomCurve?, key: String) {
        let end = CGColor(gray: 0, alpha: to)
        backgroundColor = end
        if let curve { add(curve.animation(keyPath: "backgroundColor", from: CGColor(gray: 0, alpha: from), to: end), forKey: key) }
    }
}
