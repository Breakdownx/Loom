import Foundation
import LoomCore
import LoomCoreAnimation
import LoomCoreAnimationCA

extension CASpringAnimation {
    static func navigation(keyPath: String, duration: TimeInterval) -> CASpringAnimation {
        let plan = NavigationLayout.spring(duration: duration)
        let spring = CASpringAnimation(keyPath: keyPath)
        spring.mass = plan.mass
        spring.stiffness = plan.stiffness
        spring.damping = plan.damping
        spring.initialVelocity = 0
        spring.duration = plan.duration
        spring.speed = plan.speed
        spring.timingFunction = CAMediaTimingFunction(name: .init(rawValue: plan.curve))
        return spring
    }
}

extension LoomModalTransition {
    public struct Settings {
        let reduceMotion: () -> Bool
        let durationScale: () -> Double
        let snapshot: (LoomHost) -> CGImage?
        let configureMask: (CAShapeLayer) -> Void
        let prepareViews: ([LoomHost], () -> Void) -> () -> Void
        let makeDelegate: (@escaping (Bool) -> Void) -> CAAnimationDelegate

        public init(reduceMotion: @escaping () -> Bool, durationScale: @escaping () -> Double,
                    snapshot: @escaping (LoomHost) -> CGImage?, configureMask: @escaping (CAShapeLayer) -> Void,
                    prepareViews: @escaping ([LoomHost], () -> Void) -> () -> Void,
                    makeDelegate: @escaping (@escaping (Bool) -> Void) -> CAAnimationDelegate) {
            self.reduceMotion = reduceMotion
            self.durationScale = durationScale
            self.snapshot = snapshot
            self.configureMask = configureMask
            self.prepareViews = prepareViews
            self.makeDelegate = makeDelegate
        }
    }

    @discardableResult
    public static func open(host: LoomHost, realView: LoomHost?, liveContent: LoomHost?, restoreLiveContent: ((LoomHost) -> Void)? = nil, controlImage: CGImage?, modalImage: CGImage?, backgroundColor: CGColor?, borderWidth: CGFloat = 0, borderColor: CGColor? = nil, cornerRadius: CGFloat, controlCornerRadius: CGFloat, controlCorners: CACornerMask = LoomModalTransition.allCorners, from controlRect: CGRect, to modalRect: CGRect, settings: Settings, completion: @escaping () -> Void) -> LoomModalTransition? {
        run(host: host, realView: realView, liveContent: liveContent, restoreLiveContent: restoreLiveContent, controlImage: controlImage, modalImage: modalImage, backgroundColor: backgroundColor, borderWidth: borderWidth, borderColor: borderColor, cornerRadius: cornerRadius, controlCornerRadius: controlCornerRadius, controlCorners: controlCorners, control: controlRect, modal: modalRect, opening: true, settings: settings, completion: completion)
    }

    @discardableResult
    public static func close(host: LoomHost, realView: LoomHost?, liveContent: LoomHost?, restoreLiveContent: ((LoomHost) -> Void)? = nil, controlImage: CGImage?, modalImage: CGImage?, backgroundColor: CGColor?, borderWidth: CGFloat = 0, borderColor: CGColor? = nil, cornerRadius: CGFloat, controlCornerRadius: CGFloat, controlCorners: CACornerMask = LoomModalTransition.allCorners, to controlRect: CGRect, from modalRect: CGRect, liveControl: (layer: CALayer, host: LoomHost)? = nil, startingFrame: CGRect? = nil, settings: Settings, completion: @escaping () -> Void) -> LoomModalTransition? {
        run(host: host, realView: realView, liveContent: liveContent, restoreLiveContent: restoreLiveContent, controlImage: controlImage, modalImage: modalImage, backgroundColor: backgroundColor, borderWidth: borderWidth, borderColor: borderColor, cornerRadius: cornerRadius, controlCornerRadius: controlCornerRadius, controlCorners: controlCorners, control: controlRect, modal: modalRect, opening: false, liveControl: liveControl, startingFrame: startingFrame, settings: settings, completion: completion)
    }

    private static func run(host: LoomHost, realView: LoomHost?, liveContent: LoomHost?, restoreLiveContent: ((LoomHost) -> Void)?, controlImage: CGImage?, modalImage: CGImage?, backgroundColor: CGColor?, borderWidth: CGFloat, borderColor: CGColor?, cornerRadius: CGFloat, controlCornerRadius: CGFloat, controlCorners: CACornerMask, control: CGRect, modal: CGRect, opening: Bool, liveControl: (layer: CALayer, host: LoomHost)? = nil, startingFrame: CGRect? = nil, settings: Settings, completion: @escaping () -> Void) -> LoomModalTransition? {
        let content = liveContent.flatMap { ModalMorphRun.movesContent(of: $0.frame.size) ? $0 : nil }
        let image = content == nil ? modalImage ?? realView.flatMap(settings.snapshot) : nil
        guard ModalMorphRun.canStart(reducesMotion: settings.reduceMotion(), hasContent: content != nil || image != nil, control: control, modal: modal),
              let views = ModalMorphViews(host: host, modal: modal, realView: realView, content: content, restore: restoreLiveContent, landing: liveControl?.host) else {
            completion()
            return nil
        }
        let skin = Skin(contents: image, controlImage: controlImage, backgroundColor: backgroundColor, borderWidth: borderWidth, borderColor: borderColor, cornerRadius: cornerRadius, controlCornerRadius: controlCornerRadius, controlCorners: controlCorners)
        let transition = LoomModalTransition(views, skin: skin, control: control, opening: opening, landingLayer: liveControl?.layer, settings: settings, completion: completion)
        transition.start(to: modal, from: startingFrame)
        return transition
    }

    public static func displayedBounds(_ view: LoomHost) -> CGRect {
        let bounds = view.bounds
        guard let layer = view.hostLayer else {
            return bounds
        }
        let transform = (layer.presentation() ?? layer).transform
        guard CATransform3DIsAffine(transform) else {
            return bounds
        }
        return ModalMotion.displayedBounds(bounds, layerSize: layer.bounds.size, anchor: layer.anchorPoint, transform: CATransform3DGetAffineTransform(transform))
    }
}

final class ModalMorphViews {
    private struct Home {
        let parent: LoomHost?
        var frame: CGRect
        let unpin: () -> Void
    }

    let bubble: CALayer
    let shadow: CALayer
    let scale: CGFloat
    private let host: LoomHost
    private let bubbleView: LoomHost
    private let shadowView: LoomHost
    private weak var realView: LoomHost?
    private var content: LoomHost?
    private var restore: ((LoomHost) -> Void)?
    private let landing: LoomHost?
    private var home: Home?

    init?(host: LoomHost, modal: CGRect, realView: LoomHost?, content: LoomHost?, restore: ((LoomHost) -> Void)?, landing: LoomHost?) {
        guard let bubble = LoomLayerHost.make(frame: modal), let shadow = LoomLayerHost.make(frame: modal) else { return nil }
        (bubbleView, self.bubble) = bubble
        (shadowView, self.shadow) = shadow
        self.shadow.shadowColor = CGColor(gray: 0, alpha: 1)
        self.host = host
        self.realView = realView
        self.content = content
        self.restore = restore
        self.landing = landing
        scale = host.owningWindow?.backingScaleFactor ?? 2
    }

    var hostLayer: CALayer? { host.hostLayer }
    var contentLayer: CALayer? { content?.hostLayer }
    var contentSize: CGSize? { content?.frame.size }

    func attach(_ control: CALayer, prepare: (([LoomHost], () -> Void) -> () -> Void)?) -> () -> Void {
        let attach = {
            self.host.addHost(self.shadowView)
            self.host.addHost(self.bubbleView)
            self.bubble.addSublayer(control)
        }
        if let prepare { return prepare([shadowView, bubbleView], attach) }
        attach()
        return {}
    }

    func holdContent(_ size: CGSize) {
        guard let content else { return }
        home = Home(parent: content.parentHost, frame: content.frame, unpin: content.pinSize())
        content.frame = CGRect(origin: .zero, size: size)
        bubbleView.addHost(content)
    }

    func resize(to modal: CGRect, contentSize: CGSize) {
        bubbleView.frame = modal
        shadowView.frame = modal
        guard let content else { return }
        content.frame = CGRect(origin: .zero, size: contentSize)
        home?.frame.size = contentSize
        content.layoutNow()
    }

    func returnContent() {
        guard let content, let home else { return }
        home.unpin()
        content.frame = home.frame
        if let restore { restore(content) } else { home.parent?.addHost(content) }
        self.content = nil
        self.home = nil
        restore = nil
    }

    func landing(of control: CGRect) -> ModalMorphLanding? {
        landing.map { ModalMorphLanding(frame: $0.rect(control, from: host), viewport: $0.visibleBounds) }
    }

    func landingPoint(_ center: CGPoint) -> CGPoint { landing?.point(center, from: host) ?? center }

    func hideModal() { realView?.isHidden = true }

    func showModal() { realView?.isHidden = false }

    func remove() {
        bubbleView.removeFromSuperview()
        shadowView.removeFromSuperview()
    }
}
