import SwiftUI
import UIKit
import ImageIO

/// Loads, downsamples and caches artwork. Decoded images live in memory; the raw bytes are kept on disk by URLCache.
final class ImageLoader: @unchecked Sendable {
    static let shared = ImageLoader()

    private let memory = NSCache<NSString, UIImage>()
    private let session: URLSession
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    /// Addresses that answered "not found", and when. Left alone for ten minutes, then asked again.
    private var missing: [URL: Date] = [:]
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
            let task = Task<UIImage?, Never>.detached(priority: .userInitiated) { [self] in
                let data: Data
                if url.scheme == OwnServerImage.scheme {
                    guard let own = await OwnServerImage.data(url) else { return nil }
                    data = own
                } else {
                    guard let found = await fetch(url) else { return nil }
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

    /// The disk cache keeps failed replies too, so only a kept picture is believed. A busy server or a dropped connection gets a second try.
    private func fetch(_ url: URL) async -> Data? {
        let known = lock.withLock { missing[url].map { Date().timeIntervalSince($0) < 600 } ?? false }
        if known { return nil }
        var request = URLRequest(url: url)
        let kept = session.configuration.urlCache?.cachedResponse(for: request)?.response
        if let kept, !Self.isGood(kept) { request.cachePolicy = .reloadIgnoringLocalCacheData }
        for attempt in 0..<2 {
            if attempt > 0 {
                try? await Task.sleep(for: .seconds(1))
                request.cachePolicy = .reloadIgnoringLocalCacheData
            }
            do {
                let (data, reply) = try await session.data(for: request)
                if Self.isGood(reply) { return data }
                if let code = (reply as? HTTPURLResponse)?.statusCode, (400..<500).contains(code), code != 408, code != 429 {
                    lock.withLock { missing[url] = Date() }
                    return nil
                }
            } catch {
                if let code = (error as? URLError)?.code, [.timedOut, .notConnectedToInternet, .cancelled].contains(code) { return nil }
            }
        }
        return nil
    }

    private static func isGood(_ reply: URLResponse) -> Bool {
        (reply as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? true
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
    /// Looked up elsewhere when `url` is missing or can't be loaded.
    private var episode: Episode?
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
        .task(id: [url?.absoluteString, episode?.id]) {
            if let url, let hit = ImageLoader.shared.cached(url, maxPixel: maxPixel) { image = hit; return }
            image = nil
            var loaded: UIImage?
            if let url { loaded = await ImageLoader.shared.load(url, maxPixel: maxPixel) }
            if loaded == nil, !Task.isCancelled, let episode, let other = await EpisodeStills.shared.url(for: episode) {
                loaded = await ImageLoader.shared.load(other, maxPixel: maxPixel)
            }
            if !Task.isCancelled { image = loaded; failed = loaded == nil }
        }
    }
}

extension RemoteImage {
    /// The picture of `episode`: another source is asked for one when `url` has none.
    func still(of episode: Episode?) -> Self {
        var copy = self
        copy.episode = episode
        return copy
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
