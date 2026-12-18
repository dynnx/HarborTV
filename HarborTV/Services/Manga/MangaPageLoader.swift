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

    private func key(_ ref: MangaPageRef, _ maxWidth: CGFloat, _ crop: Bool) -> String {
        "\(ref.url.absoluteString)#\(Int(maxWidth))\(crop ? "c" : "")" + (ref.paint.map { "p\($0.hashValue)" } ?? "")
    }

    func cached(_ ref: MangaPageRef, maxWidth: CGFloat = pageWidth, crop: Bool = false) -> UIImage? {
        memory.object(forKey: key(ref, maxWidth, crop) as NSString)
    }

    /// `crop` cuts the blank border off a page.
    func load(_ ref: MangaPageRef, maxWidth: CGFloat = pageWidth, crop: Bool = false) async -> UIImage? {
        let k = key(ref, maxWidth, crop)
        if let hit = memory.object(forKey: k as NSString) { return hit }
        let (task, isNew): (Task<UIImage?, Never>, Bool) = lock.withLock {
            if let running = inFlight[k] { return (running, false) }
            let task = Task<UIImage?, Never>.detached(priority: .userInitiated) { [session, memory] in
                var request = URLRequest(url: ref.url)
                for (name, value) in ref.headers { request.setValue(value, forHTTPHeaderField: name) }
                let began = Date()
                var bytes = 0, cached = false, result: UIImage?
                defer {
                    if !Task.isCancelled, ref.url.scheme != OwnServerImage.scheme {
                        MangaDexProvider.reportImage(ref.url, ok: result != nil, bytes: bytes, ms: Int(Date().timeIntervalSince(began) * 1000), cached: cached)
                    }
                }
                // Extensions fetch pages lazily, so a first request can fail while the server is still downloading.
                for attempt in 0..<2 {
                    if attempt > 0 { try? await Task.sleep(for: .milliseconds(900)) }
                    guard !Task.isCancelled else { continue }
                    if ref.url.scheme == OwnServerImage.scheme {
                        guard let data = await OwnServerImage.data(ref.url), let whole = Self.decode(data, maxWidth: maxWidth) else { continue }
                        let image = crop ? Self.cropped(whole) : whole
                        memory.setObject(image, forKey: k as NSString, cost: Int(image.size.width * image.size.height * 4))
                        return image
                    }
                    guard let (data, response) = try? await session.data(for: request) else { continue }
                    bytes = data.count
                    if let http = response as? HTTPURLResponse {
                        cached = http.value(forHTTPHeaderField: "X-Cache")?.hasPrefix("HIT") ?? false
                        guard (200..<300).contains(http.statusCode) else { continue }
                    }
                    var picture: Data? = data
                    if let paint = ref.paint { picture = try? await ForeignAddons.finished(data, paint) }
                    guard let picture, let whole = Self.decode(picture, maxWidth: maxWidth) else { continue }
                    let image = crop ? Self.cropped(whole) : whole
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
    func prefetch(_ refs: [MangaPageRef], maxWidth: CGFloat = pageWidth, crop: Bool = false) {
        for ref in refs where cached(ref, maxWidth: maxWidth, crop: crop) == nil {
            Task.detached(priority: .utility) { _ = await self.load(ref, maxWidth: maxWidth, crop: crop) }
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

extension MangaPageLoader {
    /// The page without its blank border: rows and columns from each edge that are all the corner's colour, up to a fifth.
    static func cropped(_ image: UIImage) -> UIImage {
        guard let cg = image.cgImage, cg.width > 100, cg.height > 100 else { return image }
        let w = 160, h = min(1200, max(1, cg.height * w / cg.width))
        var pixels = [UInt8](repeating: 0, count: w * h)
        let drawn = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        // Only paper-white and black borders: anything else is art.
        let blank = Int(pixels[0])
        guard drawn, blank > 225 || blank < 30 else { return image }
        func isBlank(_ i: Int) -> Bool { abs(Int(pixels[i]) - blank) < 22 }
        func row(_ y: Int) -> Bool { (0..<w).allSatisfy { isBlank(y * w + $0) } }
        func column(_ x: Int) -> Bool { (0..<h).allSatisfy { isBlank($0 * w + x) } }
        var top = 0, bottom = 0, left = 0, right = 0
        while top < h / 5, row(top) { top += 1 }
        while bottom < h / 5, row(h - 1 - bottom) { bottom += 1 }
        while left < w / 5, column(left) { left += 1 }
        while right < w / 5, column(w - 1 - right) { right += 1 }
        guard top + bottom + left + right > 4 else { return image }
        let sx = CGFloat(cg.width) / CGFloat(w), sy = CGFloat(cg.height) / CGFloat(h)
        // A hair of the border stays, so nothing touches the edge.
        func keep(_ n: Int) -> CGFloat { CGFloat(max(0, n - 1)) }
        let rect = CGRect(x: keep(left) * sx, y: keep(top) * sy, width: CGFloat(cg.width) - (keep(left) + keep(right)) * sx,
                          height: CGFloat(cg.height) - (keep(top) + keep(bottom)) * sy).integral
        return cg.cropping(to: rect).map { UIImage(cgImage: $0) } ?? image
    }
}

/// An image fetched through `MangaPageLoader`.
struct MangaRemoteImage<Placeholder: View>: View {
    let ref: MangaPageRef?
    var maxWidth: CGFloat = MangaPageLoader.pageWidth
    var contentMode: ContentMode = .fit
    var crop = false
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
        .task(id: "\(ref?.url.absoluteString ?? "")\(crop)") {
            guard let ref else { image = nil; return }
            if let hit = MangaPageLoader.shared.cached(ref, maxWidth: maxWidth, crop: crop) {
                image = hit
                onLoad?(hit.size)
                return
            }
            image = nil
            failed = false
            let loaded = await MangaPageLoader.shared.load(ref, maxWidth: maxWidth, crop: crop)
            guard !Task.isCancelled else { return }
            image = loaded
            failed = loaded == nil
            if let loaded { onLoad?(loaded.size) }
        }
    }
}
