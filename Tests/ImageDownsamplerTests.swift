import XCTest
import UIKit

final class ImageDownsamplerTests: XCTestCase {
    private func makeSolidPNGData(width: Int, height: Int) throws -> Data {
        let size = CGSize(width: width, height: height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor.systemTeal.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
        }
        return try XCTUnwrap(image.pngData())
    }

    func testLargeImageIsDownsampledToDefaultMaxPixelSize() throws {
        ImageDownsampler.clearCache()
        let raw = try makeSolidPNGData(width: 2400, height: 1200)
        let downsampled = try XCTUnwrap(ImageDownsampler.downsample(data: raw, cacheKey: "unit-large"))
        let pxWidth = downsampled.cgImage?.width ?? Int(downsampled.size.width * downsampled.scale)
        let pxHeight = downsampled.cgImage?.height ?? Int(downsampled.size.height * downsampled.scale)
        XCTAssertLessThanOrEqual(max(pxWidth, pxHeight), Int(ImageDownsampler.defaultMaxPixelSize))
        XCTAssertLessThanOrEqual(ImageDownsampler.estimatedByteCost(of: downsampled), ImageDownsampler.cacheCostLimitBytes)
    }

    func testCustomMaxPixelSizeAndCacheLifecycle() throws {
        ImageDownsampler.clearCache()
        let raw = try makeSolidPNGData(width: 1600, height: 800)
        let first = try XCTUnwrap(ImageDownsampler.downsample(data: raw, maxPixelSize: 320, cacheKey: "unit-320"))
        let pxMax = max(first.cgImage?.width ?? 0, first.cgImage?.height ?? 0)
        XCTAssertLessThanOrEqual(pxMax, 320)

        let second = try XCTUnwrap(ImageDownsampler.downsample(data: raw, maxPixelSize: 320, cacheKey: "unit-320"))
        XCTAssertTrue(first === second, "Same cacheKey + maxPixelSize should return cached UIImage")

        ImageDownsampler.clearCache()
        XCTAssertNil(ImageDownsampler.downsample(data: Data(), cacheKey: "empty"))
    }
}
