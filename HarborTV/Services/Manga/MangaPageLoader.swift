import SwiftUI
import UIKit
import ImageIO

/// Loads manga pages and covers. Unlike the shared `ImageLoader` it sends per-image headers (a Suwayomi server behind
/// Basic auth protects its page and thumbnail routes) and it bounds decoded size by width and pixel count instead of
/// the longest side, so a 800×12000 webtoon strip keeps its width.
final class MangaPageLoader: @unchecked Sendable {
    static let shared = MangaPageLoader()

    /// Width, in pixels, a reader page is decoded to at most (the long strip is 1100 pt wide on a 2x screen).
    static let pageWidth: CGFloat = 2200
    static let coverWidth: CGFloat = 520
    private static let pixelBudget: CGFloat = 24_000_000

    private let memory = NSCache<NSString, UIImage>()
    private let session: URLSession
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    private let lock = NSLock()

    private init() {
        memory.totalCostLimit = 200 * 1024 * 1024
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(memoryCapacity: 8 * 1024 * 1024, diskCapacity: 500 * 1024 * 1024, diskPath: "harbor-manga-pages")
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.httpMaximumConnectionsPerHost = 6
        config.timeoutIntervalForRequest = 30
        config.httpAdditionalHeaders = ["User-Agent": HTTP.userAgent]
        session = URLSession(configuration: config)
    }

    private func key(_ url: URL, _ maxWidth: CGFloat) -> String { "\(url.absoluteString)#\(Int(maxWidth))" }

    func cached(_ ref: MangaPageRef, maxWidth: CGFloat = pageWidth) -> UIImage? {
        memory.object(forKey: key(ref.url, maxWidth) as NSString)
    }

    func load(_ ref: MangaPageRef, maxWidth: CGFloat = pageWidth) async -> UIImage? {
        let k = key(ref.url, maxWidth)
        if let hit = memory.object(forKey: k as NSString) { return hit }
        let (task, isNew): (Task<UIImage?, Never>, Bool) = lock.withLock {
            if let running = inFlight[k] { return (running, false) }
            let task = Task<UIImage?, Never>.detached(priority: .userInitiated) { [session, memory] in
                var request = URLRequest(url: ref.url)
                for (name, value) in ref.headers { request.setValue(value, forHTTPHeaderField: name) }
                let began = Date()
                var bytes = 0, cached = false, result: UIImage?
                defer {
                    if !Task.isCancelled {
                        MangaDexProvider.reportImage(ref.url, ok: result != nil, bytes: bytes, ms: Int(Date().timeIntervalSince(began) * 1000), cached: cached)
                    }
                }
                // Extensions fetch pages lazily, so a first request can fail while the server is still downloading.
                for attempt in 0..<2 {
                    if attempt > 0 { try? await Task.sleep(for: .milliseconds(900)) }
                    guard !Task.isCancelled, let (data, response) = try? await session.data(for: request) else { continue }
                    bytes = data.count
                    if let http = response as? HTTPURLResponse {
                        cached = http.value(forHTTPHeaderField: "X-Cache")?.hasPrefix("HIT") ?? false
                        guard (200..<300).contains(http.statusCode) else { continue }
                    }
                    guard let image = Self.decode(data, maxWidth: maxWidth) else { continue }
                    memory.setObject(image, forKey: k as NSString, cost: Int(image.size.width * image.size.height * 4))
                    result = image
                    return image
                }
                return nil
            }
            inFlight[k] = task
            return (task, true)
        }
        let image = await task.value
        if isNew { lock.withLock { inFlight[k] = nil } }
        return image
    }

    /// Warm the cache for pages the reader is about to show.
    func prefetch(_ refs: [MangaPageRef], maxWidth: CGFloat = pageWidth) {
        for ref in refs where cached(ref, maxWidth: maxWidth) == nil {
            Task.detached(priority: .utility) { _ = await self.load(ref, maxWidth: maxWidth) }
        }
    }

    func cover(for url: URL?) -> MangaPageRef? {
        guard let url else { return nil }
        if let server = MangaCatalog.servers.first(where: { URL(string: $0.baseURL)?.host == url.host && url.absoluteString.hasPrefix($0.baseURL) }) {
            return MangaPageRef(url: url, headers: server.authHeader.map { ["Authorization": $0] } ?? [:])
        }
        guard let host = url.host, let own = AppSettings.shared[.mangaCoverHeaders][host] else { return MangaPageRef(url: url) }
        return MangaPageRef(url: url, headers: Self.browserHeaders.merging(own) { $1 })
    }

    /// What extension sites expect of a reader.
    static let browserHeaders = ["User-Agent": MangaScript.userAgent]

    /// Remembers the headers (usually a Referer) an extension's covers are served with.
    func keepCoverHeaders(_ headers: [String: String], for url: URL) {
        guard let host = url.host else { return }
        Task { @MainActor in
            guard AppSettings.shared[.mangaCoverHeaders][host] != headers else { return }
            AppSettings.shared[.mangaCoverHeaders][host] = headers
        }
    }

    private static func decode(_ data: Data, maxWidth: CGFloat) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        guard let width = (properties?[kCGImagePropertyPixelWidth] as? NSNumber).map({ CGFloat(truncating: $0) }),
              let height = (properties?[kCGImagePropertyPixelHeight] as? NSNumber).map({ CGFloat(truncating: $0) }), width > 0, height > 0 else {
            return UIImage(data: data)
        }
        var scale = min(1, maxWidth / width)
        let pixels = width * height * scale * scale
        if pixels > pixelBudget { scale *= (pixelBudget / pixels).squareRoot() }
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(64, (max(width, height) * scale).rounded(.up)),
        ] as CFDictionary
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return UIImage(data: data) }
        return UIImage(cgImage: cg)
    }
}

/// An image fetched through `MangaPageLoader`.
struct MangaRemoteImage<Placeholder: View>: View {
    let ref: MangaPageRef?
    var maxWidth: CGFloat = MangaPageLoader.pageWidth
    var contentMode: ContentMode = .fit
    /// Reports the decoded size once, so the reader can lay pages out by their real aspect.
    var onLoad: ((CGSize) -> Void)? = nil
    @ViewBuilder var placeholder: (_ failed: Bool) -> Placeholder

    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            if let image {
                if contentMode == .fill {
                    Color.clear.overlay(Image(uiImage: image).resizable().aspectRatio(contentMode: .fill)).clipped()
                } else {
                    Image(uiImage: image).resizable().aspectRatio(contentMode: .fit)
                }
            } else {
                placeholder(failed)
            }
        }
        .task(id: ref) {
            guard let ref else { image = nil; return }
            if let hit = MangaPageLoader.shared.cached(ref, maxWidth: maxWidth) {
                image = hit
                onLoad?(hit.size)
                return
            }
            image = nil
            failed = false
            let loaded = await MangaPageLoader.shared.load(ref, maxWidth: maxWidth)
            guard !Task.isCancelled else { return }
            image = loaded
            failed = loaded == nil
            if let loaded { onLoad?(loaded.size) }
        }
    }
}
