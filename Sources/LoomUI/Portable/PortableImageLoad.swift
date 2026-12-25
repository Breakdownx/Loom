import LoomCore

protocol LoomImageLoadDisplay: AnyObject {
    var displayLayer: LoomPlatformLayer { get }
    var displayedImage: LoomPixelImage? { get set }
    var offeredImage: LoomPixelImage? { get }
    var loadRasterSpace: LoomColorSpace? { get }
    func setPreventsCapture(_ preventsCapture: Bool)
    func applyLoadedImage(_ image: LoomPixelImage?, animated: Bool)
}

public final class LoomImageLoad {
    private let display: any LoomImageLoadDisplay
    private let request = LoomImageRequestSlot<LoomPixelImage?>()
    public var layer: LoomPlatformLayer { display.displayLayer }
    public var didDisplay: ((LoomPixelImage) -> Void)? { didSet { noteDisplay() } }
    public var image: LoomPixelImage? {
        get { display.displayedImage }
        set { display.displayedImage = newValue; noteDisplay() }
    }
    public var preventsCapture = false {
        didSet {
            guard oldValue != preventsCapture else { return }
            clear()
            display.setPreventsCapture(preventsCapture)
        }
    }

    public init() { display = Self.makeDisplay() }
    public func noteDisplay() { if let image { didDisplay?(image) } }
    public func cancel() { request.cancel() }
    public func clear() { cancel(); image = nil }

    public func load(_ start: (@escaping (LoomPixelImage?, Bool) -> Void) -> LoomImageRequest?) {
        request.load({ [weak self] update in
            guard let self else { return nil }
            return Self.withLoading(display) { start(update) }
        }) { [weak self] image, animated in
            guard let self, !Self.isOffered(image, by: display) else { return }
            display.applyLoadedImage(image, animated: animated)
            noteDisplay()
        }
    }

    static weak var loading: (any LoomImageLoadDisplay)?
    static var offered: LoomPixelImage?

    static func withLoading<Result>(_ target: any LoomImageLoadDisplay, _ body: () -> Result) -> Result {
        let outer = (loading, offered)
        (loading, offered) = (target, nil)
        defer { (loading, offered) = outer }
        return body()
    }

    static func isOffered(_ image: LoomPixelImage?, by target: any LoomImageLoadDisplay) -> Bool {
        guard loading === target, let image, image === offered else { return false }
        return true
    }

    public static var rasterSpace: LoomColorSpace? { loading?.loadRasterSpace }

    public static var shownImage: LoomPixelImage? {
        guard let image = loading?.offeredImage else { return nil }
        offered = image
        return image
    }
}

#if LOOM_PORTABLE
private final class PortableImageLoadDisplay: LoomImageLoadDisplay {
    let displayLayer = SimpleLayer()
    private var arrivals = LoomSourceImageState<LoomPixelImage>()

    init() { displayLayer.anchorPoint = .zero }

    var displayedImage: LoomPixelImage? {
        get { displayLayer.picture }
        set { displayLayer.removeAnimation(forKey: "contents"); displayLayer.contents = newValue }
    }

    var offeredImage: LoomPixelImage? { displayLayer.picture }
    var loadRasterSpace: LoomColorSpace? { LoomRasterSpace.sRGB }
    func setPreventsCapture(_ preventsCapture: Bool) { displayLayer.isHeldFromCapture = preventsCapture }

    func applyLoadedImage(_ image: LoomPixelImage?, animated: Bool) {
        switch arrivals.arrive(image, animated: animated && displayLayer.contents != nil, holdsFirst: false) {
        case .held: return
        case .cleared: displayLayer.removeAnimation(forKey: "contents")
        case let .shown(fade):
            if let fade {
                LoomHostedKeyframes.transition(["transition": "fade", "duration": .double(fade)], on: displayLayer, key: "contents")
            } else {
                displayLayer.removeAnimation(forKey: "contents")
            }
        }
        displayLayer.contents = image
    }
}

extension LoomImageLoad {
    static func makeDisplay() -> any LoomImageLoadDisplay { PortableImageLoadDisplay() }
}
#endif
