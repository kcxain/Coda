import CoreGraphics
import SwiftUI

/// Dominant-color extraction for artwork-driven backgrounds
/// (kaset's ColorExtractor approach: tiny bitmap, saturation-weighted averages).
struct ArtworkColors: Equatable {
    var primary: Color
    var secondary: Color

    static let fallback = ArtworkColors(
        primary: Color(red: 0.16, green: 0.16, blue: 0.20),
        secondary: Color(red: 0.09, green: 0.09, blue: 0.12)
    )
}

enum ArtworkPalette {
    private final class Box: NSObject {
        let colors: ArtworkColors
        init(_ colors: ArtworkColors) { self.colors = colors }
    }

    private nonisolated(unsafe) static let cache: NSCache<NSString, Box> = {
        let cache = NSCache<NSString, Box>()
        cache.countLimit = 256
        return cache
    }()

    nonisolated static func cached(for cacheKey: String) -> ArtworkColors? {
        cache.object(forKey: cacheKey as NSString)?.colors
    }

    @MainActor
    static func extract(from image: PlatformImage, cacheKey: String) -> ArtworkColors {
        if let cached = cached(for: cacheKey) { return cached }
        guard let cgImage = image.cgImageRef else { return .fallback }
        return extract(from: cgImage, cacheKey: cacheKey)
    }

    nonisolated static func extract(from cgImage: CGImage, cacheKey: String) -> ArtworkColors {
        if let cached = cached(for: cacheKey) { return cached }
        let colors = compute(from: cgImage)
        cache.setObject(Box(colors), forKey: cacheKey as NSString)
        return colors
    }

    private nonisolated static func compute(from cgImage: CGImage) -> ArtworkColors {
        let size = 10
        let bytesPerPixel = 4
        var rawData = [UInt8](repeating: 0, count: size * size * bytesPerPixel)
        guard let context = CGContext(
            data: &rawData,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerPixel * size,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else { return .fallback }

        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: size, height: size))

        // Dominant hue = saturation/mid-brightness-weighted circular mean.
        var sinSum: CGFloat = 0, cosSum: CGFloat = 0, weightSum: CGFloat = 0
        var satSum: CGFloat = 0, brightSum: CGFloat = 0
        for offset in stride(from: 0, to: rawData.count, by: bytesPerPixel) {
            let a = CGFloat(rawData[offset + 3]) / 255.0
            guard a > 0.1 else { continue }
            let r = CGFloat(rawData[offset]) / 255.0
            let g = CGFloat(rawData[offset + 1]) / 255.0
            let bVal = CGFloat(rawData[offset + 2]) / 255.0
            let maxC = max(r, max(g, bVal))
            let minC = min(r, min(g, bVal))
            let delta = maxC - minC

            var h: CGFloat = 0
            let s: CGFloat = maxC == 0 ? 0 : delta / maxC
            if delta > 0.00001 {
                if r == maxC { h = (g - bVal) / delta }
                else if g == maxC { h = 2 + (bVal - r) / delta }
                else { h = 4 + (r - g) / delta }
                h /= 6.0
                if h < 0 { h += 1.0 }
            }

            let weight = max(s * (1 - abs(maxC - 0.55)), 0.01)
            let angle = h * 2 * .pi
            sinSum += sin(angle) * weight
            cosSum += cos(angle) * weight
            satSum += s * weight
            brightSum += maxC * weight
            weightSum += weight
        }
        guard weightSum > 0 else { return .fallback }

        var hue = atan2(sinSum, cosSum) / (2 * .pi)
        if hue < 0 { hue += 1 }
        let saturation = min(satSum / weightSum * 1.15, 0.72)
        let brightness = brightSum / weightSum

        let primary = Color(hue: hue, saturation: saturation,
                            brightness: min(max(brightness, 0.32), 0.5))
        let secondary = Color(hue: (hue + 0.06).truncatingRemainder(dividingBy: 1),
                              saturation: min(saturation * 1.1, 0.8),
                              brightness: min(max(brightness * 0.5, 0.12), 0.26))
        return ArtworkColors(primary: primary, secondary: secondary)
    }
}
