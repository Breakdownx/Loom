import XCTest
@testable import LoomUI

final class ImageLoadTests: XCTestCase {
    @MainActor func testReentrantLoadCancelsObsoleteRequestAndIgnoresLateDelivery() throws {
        let load = LoomImageLoad()
        let image = try XCTUnwrap(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)?.makeImage())
        var cancellations = 0
        load.load { old in
            load.load { current in
                current(image, false)
                return LoomImageRequest { cancellations += 1 }
            }
            old(nil, false)
            return LoomImageRequest { cancellations += 1 }
        }
        XCTAssertTrue(load.image === image)
        XCTAssertEqual(cancellations, 1)
        load.clear()
        XCTAssertNil(load.image)
        XCTAssertEqual(cancellations, 2)
    }

    @MainActor func testProtectedRequestCannotReappearAfterReuse() {
        guard #available(macOS 10.15, *) else { return }
        let load = LoomImageLoad()
        load.preventsCapture = true
        XCTAssertNotNil(load.layer.mask)
        load.preventsCapture = false
        LoomCaptureMask.drainForTesting()
        XCTAssertNil(load.layer.mask)
    }

    @MainActor func testShownImageAndRasterSpaceAreExposedOnlyDuringLoadAndDirectSetEndsFade() throws {
        let load = LoomImageLoad()
        let first = try XCTUnwrap(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)?.makeImage())
        let second = try XCTUnwrap(CGContext(data: nil, width: 3, height: 3, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)?.makeImage())
        let third = try XCTUnwrap(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)?.makeImage())
        XCTAssertNil(LoomImageLoad.shownImage)
        XCTAssertNil(LoomImageLoad.rasterSpace)
        load.image = first
        var widths: [Int] = []
        load.didDisplay = { widths.append($0.width) }
        var deliver: ((CGImage?, Bool) -> Void)?
        var offered: CGImage?, space: CGColorSpace?
        load.load { update in
            deliver = update
            space = LoomImageLoad.rasterSpace
            offered = LoomImageLoad.shownImage
            update(first, false)
            return LoomImageRequest {}
        }
        XCTAssertTrue(offered === first)
        XCTAssertNotNil(space)
        XCTAssertNil(LoomImageLoad.shownImage)
        XCTAssertNil(LoomImageLoad.rasterSpace)
        XCTAssertEqual(widths, [2])
        deliver?(second, true)
        XCTAssertTrue(load.image === second)
        XCTAssertEqual(widths, [2, 3])
        XCTAssertNotNil(load.layer.animation(forKey: "contents"))
        load.image = third
        XCTAssertNil(load.layer.animation(forKey: "contents"))
        XCTAssertEqual(widths, [2, 3, 4])
    }
}
