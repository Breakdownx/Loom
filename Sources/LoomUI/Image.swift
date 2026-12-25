import Foundation
import LoomCore

public extension LoomImage {
    init(_ image: CGImage) { self.init(image, size: image.systemSize) }

    init?(vector: LoomVector, scaling: LoomVectorTable.Scaling = .vector, raster: LoomIconRaster = .shared) {
        guard let image = LoomIconImage.make(vector, scaling: scaling, raster: raster) else { return nil }
        self.init(image)
    }

    func precomposed(_ color: CGColor? = nil, flipVertical: Bool = false, flipHorizontal: Bool = false, scale: CGFloat = System.backingScale, zoom: CGFloat = 1) -> CGImage {
        nsImage.precomposed(color, flipVertical: flipVertical, flipHorizontal: flipHorizontal, scale: scale, zoom: zoom)
    }
}

extension LoomCaptureMask {
    static func make(_ done: @escaping (LoomCaptureMask) -> Void) {
        make(deliver: LoomImagePipeline.onMain, done)
    }
}

extension ImageLayer: LoomImageLoadDisplay {
    var displayLayer: CALayer { self }
    var displayedImage: CGImage? {
        get { contents as! CGImage? }
        set { removeAnimation(forKey: "contents"); applyLoaded(newValue, animated: false) }
    }
    var offeredImage: CGImage? {
        guard offersShown, let contents else { return nil }
        let object = contents as AnyObject
        guard CFGetTypeID(object) == CGImage.typeID else { return nil }
        return (object as! CGImage)
    }
    var loadRasterSpace: CGColorSpace? { rasterSpace }

    func setPreventsCapture(_ preventsCapture: Bool) {
        guard preventsCapture, #available(macOS 10.15, *) else { mask = nil; return }
        let placeholder = LoomCaptureMask.Placeholder()
        mask = placeholder
        LoomCaptureMask.make { [weak self, weak placeholder] mask in
            guard let self, let placeholder, self.mask === placeholder else { return }
            mask.frame = self.bounds
            self.mask = mask
        }
    }

    func applyLoadedImage(_ image: CGImage?, animated: Bool) {
        let fades = image != nil && animated && contents != nil
        if !fades { removeAnimation(forKey: "contents") }
        applyLoaded(image, animated: fades)
    }
}

extension LoomImageLoad {
    static func makeDisplay() -> any LoomImageLoadDisplay {
        let layer = ImageLayer()
        layer.anchorPoint = .zero
        return layer
    }
}

public extension LoomImageOptions {
    func cornerPath(in rect: CGRect) -> CGPath { LoomCornerRadii(self).path(rect) }
}

public protocol LoomInlineMedia: LoomHostedContent {
    func setPlayable(_ playable: Bool)
}

extension LoomInlineMedia {
    var inlineLayer: CALayer? { layer }
    func enter(_ host: LoomHost?) { hosted(in: host?.appKitView) }
}

extension LoomCornerRadii {
    init(_ options: LoomImageOptions) {
        self.init()
        topLeading = options.topLeft
        topTrailing = options.topRight
        bottomLeading = options.bottomLeft
        bottomTrailing = options.bottomRight
    }
}
