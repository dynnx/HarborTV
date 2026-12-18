import SwiftUI
import UIKit
import ImageIO

/// Loads, downsamples and caches artwork. Decoded images live in memory; the raw bytes are kept on disk by URLCache.
final class ImageLoader: @unchecked Sendable {
    static let shared = ImageLoader()

    private let memory = NSCache<NSString, UIImage>()
    private let session: URLSession
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    private let lock = NSLock()

    private init() {
        memory.totalCostLimit = 220 * 1024 * 1024
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(memoryCapacity: 16 * 1024 * 1024, diskCapacity: 600 * 1024 * 1024, diskPath: "harbor-images")
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.httpMaximumConnectionsPerHost = 10
        config.timeoutIntervalForRequest = 20
        config.httpAdditionalHeaders = ["User-Agent": HTTP.userAgent]
        session = URLSession(configuration: config)
    }

    private func key(_ url: URL, _ maxPixel: CGFloat) -> String { "\(url.absoluteString)#\(Int(maxPixel))" }

    func cached(_ url: URL, maxPixel: CGFloat) -> UIImage? {
        memory.object(forKey: key(url, maxPixel) as NSString)
    }

    /// Fetch `url` and decode it no larger than `maxPixel` on its longest side.
    func load(_ url: URL, maxPixel: CGFloat) async -> UIImage? {
        let k = key(url, maxPixel)
        if let hit = memory.object(forKey: k as NSString) { return hit }
        let (task, isNew): (Task<UIImage?, Never>, Bool) = lock.withLock {
            if let running = inFlight[k] { return (running, false) }
            let task = Task<UIImage?, Never>.detached(priority: .userInitiated) { [session, memory] in
                let data: Data
                if url.scheme == OwnServerImage.scheme {
                    guard let own = await OwnServerImage.data(url) else { return nil }
                    data = own
                } else {
                    guard let (found, response) = try? await session.data(from: url) else { return nil }
                    if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return nil }
                    data = found
                }
                guard let image = ImageLoader.downsample(data, maxPixel: maxPixel) else { return nil }
                memory.setObject(image, forKey: k as NSString, cost: Int(image.size.width * image.size.height * image.scale * image.scale * 4))
                return image
            }
            inFlight[k] = task
            return (task, true)
        }
        let image = await task.value
        if isNew { lock.withLock { inFlight[k] = nil } }
        return image
    }

    /// Warm the cache for images about to scroll into view.
    func prefetch(_ urls: [URL], maxPixel: CGFloat) {
        for url in urls { Task.detached(priority: .utility) { _ = await self.load(url, maxPixel: maxPixel) } }
    }

    static func downsample(_ data: Data, maxPixel: CGFloat) -> UIImage? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options) else { return UIImage(data: data) }
        let thumb = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(64, maxPixel),
        ] as CFDictionary
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, thumb) else { return UIImage(data: data) }
        return UIImage(cgImage: cg)
    }
}

/// Artwork from a URL with a themed placeholder and a short fade-in.
///
///     RemoteImage(url: item.poster, maxPixel: 500)                    // fills its frame, cropped
///     RemoteImage(url: item.logo, maxPixel: 800, contentMode: .fit)   // logos
struct RemoteImage<Placeholder: View>: View {
    let url: URL?
    var maxPixel: CGFloat
    var contentMode: ContentMode
    @ViewBuilder var placeholder: () -> Placeholder

    @State private var image: UIImage?
    @State private var failed = false
    @Environment(\.theme) private var theme

    init(url: URL?, maxPixel: CGFloat = 600, contentMode: ContentMode = .fill, @ViewBuilder placeholder: @escaping () -> Placeholder) {
        self.url = url; self.maxPixel = maxPixel; self.contentMode = contentMode; self.placeholder = placeholder
        _image = State(initialValue: url.flatMap { ImageLoader.shared.cached($0, maxPixel: maxPixel) })
    }

    var body: some View {
        ZStack {
            if let image {
                if contentMode == .fill {
                    Color.clear.overlay(Image(uiImage: image).resizable().aspectRatio(contentMode: .fill)).clipped()
                } else {
                    Image(uiImage: image).resizable().aspectRatio(contentMode: .fit)
                }
            } else {
                placeholder()
            }
        }
        .animation(.easeOut(duration: 0.2), value: image != nil)
        .task(id: url) {
            guard let url else { image = nil; return }
            if let hit = ImageLoader.shared.cached(url, maxPixel: maxPixel) { image = hit; return }
            image = nil
            let loaded = await ImageLoader.shared.load(url, maxPixel: maxPixel)
            if !Task.isCancelled { image = loaded; failed = loaded == nil }
        }
    }
}

extension RemoteImage where Placeholder == ArtPlaceholder {
    init(url: URL?, maxPixel: CGFloat = 600, contentMode: ContentMode = .fill) {
        self.init(url: url, maxPixel: maxPixel, contentMode: contentMode) { ArtPlaceholder() }
    }
}

/// The quiet tile shown while artwork loads or when there is none.
struct ArtPlaceholder: View {
    var symbol: String? = nil
    @Environment(\.theme) private var theme
    var body: some View {
        ZStack {
            if Studio.on {
                theme.surface
            } else {
                LinearGradient(colors: [theme.elevated, theme.surface], startPoint: .top, endPoint: .bottom)
            }
            if let symbol {
                Image(systemName: symbol).font(.system(size: 44, weight: .light)).foregroundStyle(theme.inkSubtle)
            }
        }
    }
}
