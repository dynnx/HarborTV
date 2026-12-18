import Foundation
import JavaScriptCore
import CoreGraphics
import ImageIO

/// Aidoku's manga sources: small programs in WebAssembly, opened and turned into scripts by aidoku-host.js. What an add-on
/// keeps as its code is the opened source, as JSON.
final class ForeignAidoku: @unchecked Sendable {
    /// A call starts the program again for every page it wants.
    static let patience: TimeInterval = 90

    private let tool: ForeignTool
    private let source: @Sendable () -> String?

    init(source: @escaping @Sendable () -> String?) {
        self.source = source
        tool = ForeignTool("HarborAidokuHost", source: source)
    }

    /// Not every system lets an app run WebAssembly.
    static let canRun = JSContext()?.evaluateScript("typeof WebAssembly === 'object' && typeof WebAssembly.Instance === 'function'")?.toBool() == true
    static var refusal: String {
        #if os(tvOS)
        "Aidoku sources need a newer Apple TV system."
        #elseif os(iOS)
        "Aidoku sources need a newer iPhone system."
        #else
        "Aidoku sources need a newer system."
        #endif
    }

    func listing(_ text: String, at url: String) async throws -> String? {
        guard text.contains(".aix"), source() != nil else { return nil }
        return try await tool.call("parseListing", [text, url])
    }

    /// A link to one source instead of a list.
    func entry(at address: String, web: ForeignWeb) async throws -> ForeignEntry? {
        guard URL(string: address)?.pathExtension.lowercased() == "aix", source() != nil else { return nil }
        let info = try await open(address, web: web)["info"]
        guard let id = info?["id"]?.text, let name = info?["name"]?.text else { throw ForeignError(message: "The source doesn't say what it is.") }
        return ForeignEntry(format: "aidoku", id: id, name: name, version: info?["version"]?.text ?? "0", codeUrl: address, codeLanguage: "javascript",
                            lang: info?["languages"]?.array.compactMap(\.text) ?? [], types: [], animeOnly: false, nsfw: (info?["contentRating"]?.number ?? 0) >= 2, fields: [])
    }

    func open(_ address: String, web: ForeignWeb) async throws -> ForeignJSON {
        guard Self.canRun else { throw ForeignError(message: Self.refusal) }
        let answer = try await web.send(.init(url: address, headers: ["Cache-Control": "no-cache"], timeout: 45))
        guard answer.isOK else { throw ForeignError(message: "That link answered with an error (\(answer.status)).") }
        let opened = ForeignJSON.parse(Data(try await tool.call("open", [answer.body.base64EncodedString()]).utf8))
        if let problem = opened?["problem"]?.text { throw ForeignError(message: problem) }
        guard let source = opened?["source"], source != .null else { throw ForeignError(message: "The source can't be read.") }
        return source
    }

    func fields(_ source: String) async throws -> [ForeignField] {
        (ForeignJSON.parse(Data(try await tool.call("fields", [source]).utf8))?.array ?? []).prefix(80).compactMap(ForeignField.init)
    }

    func compose(_ addon: ForeignAddon, source: String, secrets: [String: String]) async throws -> String {
        guard Self.canRun else { throw ForeignError(message: Self.refusal) }
        let known = Set(addon.fields.map(\.key))
        let chosen = addon.values.merging(secrets.mapValues(ForeignJSON.string)) { $1 }.filter { known.contains($0.key) }
        return try await tool.call("compose", [source, ForeignJSON.object(["id": .string(addon.entry.id), "name": .string(addon.entry.name), "settings": .object(chosen)]).json])
    }
}

extension ForeignPlugin {
    /// The picture of a page as it should be shown. `data` is what the page's address answered.
    func finished(_ data: Data, of page: ForeignPage) async throws -> Data {
        guard let context = page.process else { return data }
        let plan = try await ask("pageImage", limit: ForeignAidoku.patience) { _ in
            [.string(page.url), .object(page.headers.mapValues(ForeignJSON.string)), context, .string(data.base64EncodedString())]
        }
        return plan == .null ? data : try ForeignPainter.paint(data, plan)
    }
}

/// Puts a page back together that its site serves cut into pieces. The source says which rectangle goes where.
enum ForeignPainter {
    private static let side = 16_384, area = 64 * 1024 * 1024
    private static let problem = ForeignError(message: "This page can't be drawn.")

    static func paint(_ page: Data, _ plan: ForeignJSON) throws -> Data {
        let pictures = plan["pictures"]?.array ?? [], show = Int(exactly: plan["show"]?.number ?? -1) ?? -1
        guard pictures.indices.contains(show) else { throw problem }
        if let text = pictures[show]["data"]?.text { guard let data = Data(base64Encoded: text) else { throw problem }; return data }
        if pictures[show]["page"]?.isTrue == true { return page }
        var ready: [Int: CGImage] = [:]
        let image = try picture(show, pictures, page, 0, &ready), out = NSMutableData()
        guard let to = CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil) else { throw problem }
        CGImageDestinationAddImage(to, image, [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
        guard CGImageDestinationFinalize(to) else { throw problem }
        return out as Data
    }

    private static func picture(_ index: Int, _ pictures: [ForeignJSON], _ page: Data, _ depth: Int, _ ready: inout [Int: CGImage]) throws -> CGImage {
        if let known = ready[index] { return known }
        guard pictures.indices.contains(index), depth <= 8 else { throw problem }
        let item = pictures[index], made: CGImage
        if let steps = item["steps"]?.array {
            let width = item["width"]?.number ?? 0, height = item["height"]?.number ?? 0
            try check(width, height)
            let w = Int(width.rounded()), h = Int(height.rounded())
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let canvas = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                         bitmapInfo: (depth == 0 ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast).rawValue) else { throw problem }
            canvas.interpolationQuality = .high
            // Sources count from the top, Core Graphics from the bottom.
            canvas.translateBy(x: 0, y: CGFloat(h))
            canvas.scaleBy(x: 1, y: -1)
            for step in steps {
                let from = step["from"]?.array.compactMap(\.number) ?? [], to = step["to"]?.array.compactMap(\.number) ?? []
                guard let source = step["picture"]?.number.flatMap({ Int(exactly: $0) }), from.count == 4, to.count == 4, (from + to).allSatisfy(\.isFinite) else { throw problem }
                guard from[2] > 0, from[3] > 0 else { continue }
                let image = try picture(source, pictures, page, depth + 1, &ready)
                canvas.saveGState()
                if let turn = step["turn"]?.array.compactMap(\.number), turn.count == 5 {
                    canvas.rotate(by: turn[4])
                    canvas.scaleBy(x: turn[2], y: turn[3])
                    canvas.translateBy(x: turn[0], y: turn[1])
                }
                draw(image, CGRect(x: from[0], y: from[1], width: from[2], height: from[3]), CGRect(x: to[0], y: to[1], width: to[2], height: to[3]), canvas)
                canvas.restoreGState()
            }
            guard let image = canvas.makeImage() else { throw problem }
            made = image
        } else {
            guard let data = item["data"]?.text.map({ Data(base64Encoded: $0) }) ?? page, let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let size = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { throw problem }
            try check((size[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 0, (size[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 0)
            guard let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { throw problem }
            made = image
        }
        ready[index] = made
        return made
    }

    private static func check(_ width: Double, _ height: Double) throws {
        guard width >= 1, height >= 1, width <= Double(side), height <= Double(side), width * height <= Double(area) else { throw problem }
    }

    /// Like a canvas's `drawImage`: the part `from` of the picture, into `to`.
    private static func draw(_ image: CGImage, _ from: CGRect, _ to: CGRect, _ canvas: CGContext) {
        let whole = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        var part = image, place = to
        if from == from.integral, whole.contains(from), let cut = image.cropping(to: from) { part = cut } else {
            // Parts of a pixel, or past the edge: the whole picture, with only `to` left open.
            let x = to.width / from.width, y = to.height / from.height
            canvas.clip(to: to)
            place = CGRect(x: to.minX - from.minX * x, y: to.minY - from.minY * y, width: whole.width * x, height: whole.height * y)
        }
        canvas.translateBy(x: place.minX, y: place.maxY)
        canvas.scaleBy(x: 1, y: -1)
        canvas.draw(part, in: CGRect(origin: .zero, size: place.size))
    }
}
