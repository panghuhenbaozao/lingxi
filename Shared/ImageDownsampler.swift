import Foundation
import ImageIO
import UIKit

/// 基于 ImageIO 的按需缩略图降采样器与有界缓存（默认长边上限 1024px，8MB / 32 项上限）。
/// 防止全尺寸原图（~30MB RGBA）直接解码导致键盘扩展（Jetsam ~48–60MB）或 App 列表页内存飙升。
enum ImageDownsampler {
    static let defaultMaxPixelSize: CGFloat = 1024
    static let cacheCostLimitBytes = 8 * 1024 * 1024
    static let cacheCountLimit = 32

    private static let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.name = "com.lingxi.imageDownsampler"
        c.totalCostLimit = cacheCostLimitBytes
        c.countLimit = cacheCountLimit
        return c
    }()

    /// 将图片二进制数据直接通过 ImageIO 解码为长边不超过 `maxPixelSize` 的缩略图。
    static func downsample(
        data: Data,
        maxPixelSize: CGFloat = defaultMaxPixelSize,
        cacheKey: String? = nil
    ) -> UIImage? {
        guard !data.isEmpty, maxPixelSize >= 1 else { return nil }
        let normalizedKey = normalizedCacheKey(cacheKey, maxPixelSize: maxPixelSize)
        if let normalizedKey, let cached = cache.object(forKey: normalizedKey as NSString) {
            return cached
        }

        let image: UIImage? = autoreleasepool {
            let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
            guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
                return nil
            }
            return createThumbnail(from: source, maxPixelSize: maxPixelSize)
        }

        if let image, let normalizedKey {
            cache.setObject(image, forKey: normalizedKey as NSString, cost: estimatedByteCost(of: image))
        }
        return image
    }

    /// 从磁盘 URL 按目标像素上限降采样加载图片（默认开启内存缓存）。
    static func downsample(
        url: URL,
        maxPixelSize: CGFloat = defaultMaxPixelSize,
        useCache: Bool = true
    ) -> UIImage? {
        guard maxPixelSize >= 1 else { return nil }
        let key: String?
        if useCache {
            if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) {
                let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
                key = "\(url.path)|\(size)|\(mtime)"
            } else {
                key = url.path
            }
        } else {
            key = nil
        }
        let normalizedKey = normalizedCacheKey(key, maxPixelSize: maxPixelSize)
        if let normalizedKey, let cached = cache.object(forKey: normalizedKey as NSString) {
            return cached
        }

        let image: UIImage? = autoreleasepool {
            let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
            guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
                return nil
            }
            return createThumbnail(from: source, maxPixelSize: maxPixelSize)
        }

        if let image, let normalizedKey {
            cache.setObject(image, forKey: normalizedKey as NSString, cost: estimatedByteCost(of: image))
        }
        return image
    }

    /// 将已解码的 UIImage 按目标长边上限缩放（用于剪贴板等非文件来源，防止大图占用过高内存）。
    static func downsample(
        image: UIImage,
        maxPixelSize: CGFloat = defaultMaxPixelSize
    ) -> UIImage {
        let clampedMax = min(defaultMaxPixelSize, max(1.0, maxPixelSize))
        let pxW = image.size.width * image.scale
        let pxH = image.size.height * image.scale
        let longest = max(pxW, pxH)
        guard longest > clampedMax, longest > 0 else { return image }
        let ratio = clampedMax / longest
        let targetSize = CGSize(width: max(1, floor(pxW * ratio)), height: max(1, floor(pxH * ratio)))
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1.0
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
    }

    /// 在收到内存警告或扩展切后台时立即释放全部缓存位图。
    static func clearCache() {
        cache.removeAllObjects()
    }

    /// 估算解码后 RGBA 位图占用的内存字节数，供 `NSCache.totalCostLimit` 精准回收。
    static func estimatedByteCost(of image: UIImage) -> Int {
        if let cgImage = image.cgImage {
            return max(1, cgImage.bytesPerRow * cgImage.height)
        }
        let pxW = max(1, Int((image.size.width * image.scale).rounded()))
        let pxH = max(1, Int((image.size.height * image.scale).rounded()))
        return pxW * pxH * 4
    }

    private static func normalizedCacheKey(_ rawKey: String?, maxPixelSize: CGFloat) -> String? {
        guard let rawKey, !rawKey.isEmpty else { return nil }
        return "\(rawKey)#\(Int(maxPixelSize.rounded()))"
    }

    private static func createThumbnail(from source: CGImageSource, maxPixelSize: CGFloat) -> UIImage? {
        let clampedMax = min(defaultMaxPixelSize, max(1.0, maxPixelSize))
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: clampedMax,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }
}
