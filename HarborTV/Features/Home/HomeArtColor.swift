import SwiftUI
import UIKit
import CoreImage
import CoreImage.CIFilterBuiltins

/// The average color of a piece of artwork, for the hero's halo. Sampled once per URL from a small decode of the image.
final class HomeArtColor: @unchecked Sendable {
    static let shared = HomeArtColor()

    private let context = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])
    private let lock = NSLock()
    private var cache: [URL: Color] = [:]

    func cached(_ url: URL) -> Color? { lock.withLock { cache[url] } }

    func color(for url: URL) async -> Color? {
        if let hit = cached(url) { return hit }
        // A thumbnail is plenty for an average and keeps the full-size backdrop decode out of this path.
        guard let image = await ImageLoader.shared.load(url, maxPixel: 160), let cg = image.cgImage else { return nil }
        let color = await Task.detached(priority: .utility) { [context] in Self.average(cg, context: context) }.value
        if let color { lock.withLock { cache[url] = color } }
        return color
    }

    private static func average(_ image: CGImage, context: CIContext) -> Color? {
        let input = CIImage(cgImage: image)
        let filter = CIFilter.areaAverage()
        filter.inputImage = input
        filter.extent = input.extent
        guard let output = filter.outputImage else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        context.render(output, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                       format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        return halo(red: Double(pixel[0]) / 255, green: Double(pixel[1]) / 255, blue: Double(pixel[2]) / 255)
    }

    /// An average of a film still is usually a muddy grey-brown. Keep its hue, lift the saturation and pin the
    /// brightness so the halo reads as colored light on the dark canvas instead of a grey smear.
    private static func halo(red: Double, green: Double, blue: Double) -> Color {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(red: red, green: green, blue: blue, alpha: 1).getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        let saturation = s < 0.08 ? s : min(0.85, s * 1.6 + 0.12)
        return Color(hue: Double(h), saturation: Double(saturation), brightness: min(0.72, max(0.42, Double(b) * 1.25)))
    }
}
