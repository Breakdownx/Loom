#if LOOM_PORTABLE
import Foundation
import LoomCoreAnimation

public struct LoomStageCurve: RawRepresentable, Hashable, LoomTransitionCurve {
    public static let linear = LoomStageCurve(rawValue: "linear")
    public static let easeIn = LoomStageCurve(rawValue: "easeIn")
    public static let easeOut = LoomStageCurve(rawValue: "easeOut")
    public static let easeInEaseOut = LoomStageCurve(rawValue: "easeInEaseOut")
    public static let spring = LoomStageCurve(rawValue: "spring")

    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    package var kind: LoomAnimationTiming.Kind {
        switch self {
        case .spring: return .spring(mass: 3, stiffness: 1000, damping: 500, springDuration: 0.5)
        case .easeInEaseOut: return .timing("easeInOut")
        default: return .timing(rawValue)
        }
    }
}

public struct LoomStageTiming: Hashable {
    let kind: LoomAnimationTiming.Kind

    public init(name: LoomStageCurve) {
        kind = name.kind
    }

    public init(controlPoints x1: Float, _ y1: Float, _ x2: Float, _ y2: Float) {
        kind = .bezier(Double(x1), Double(y1), Double(x2), Double(y2))
    }

    static func navigation(duration: TimeInterval) -> LoomAnimationTiming.Kind {
        NavigationLayout.timing(duration: duration).kind
    }
}

public typealias ContainedViewLayoutTransition = LoomLayoutTransition<LoomStageCurve>

public extension ContainedViewLayoutTransition {
    var curve: LoomAnimationTiming? { isAnimated ? LoomAnimationTiming(kind: timingFunction.kind, duration: duration, delay: 0) : nil }
}

typealias LoomStageTransaction = LoomLayerTransactions<LoomImmediateTransaction>
#else
import Foundation
import LoomCoreAnimation
import LoomCoreAnimationCA

public typealias LoomStageView = LoomCoreAnimationCA.LoomStageView
public typealias LoomStageCurve = CAMediaTimingFunctionName
public typealias LoomStageTiming = CAMediaTimingFunction
typealias LoomStageTransaction = LoomLayerTransactions<CATransaction>

extension CAMediaTimingFunctionName {
    var kind: LoomAnimationTiming.Kind {
        self == .spring ? .spring(mass: 3, stiffness: 1000, damping: 500, springDuration: 0.5) : .timing(rawValue)
    }
}

extension CAMediaTimingFunction {
    var kind: LoomAnimationTiming.Kind {
        var first: [Float] = [0, 0], second: [Float] = [0, 0]
        getControlPoint(at: 1, values: &first)
        getControlPoint(at: 2, values: &second)
        return .bezier(Double(first[0]), Double(first[1]), Double(second[0]), Double(second[1]))
    }

    static func navigation(duration: TimeInterval) -> LoomAnimationTiming.Kind {
        NavigationLayout.timing(duration: duration).kind
    }
}
#endif
