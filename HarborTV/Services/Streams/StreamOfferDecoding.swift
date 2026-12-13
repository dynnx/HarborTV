import Foundation

extension StreamOffer {
    /// Builds an offer from loosely typed JSON. Addons disagree on types (a `fileIdx` as a string, a
    /// `videoSize` as a float, `fileName` for `filename`), and one odd stream must not sink the whole answer.
    init?(json: JSONValue) {
        guard let object = json.object else { return nil }
        func text(_ key: String) -> String? {
            if case .string(let s)? = object[key] { return s.isEmpty ? nil : s }
            return nil
        }
        func headers(_ value: JSONValue?) -> [String: String]? {
            guard let dict = value?.object else { return nil }
            let mapped = dict.compactMapValues { $0.string }
            return mapped.isEmpty ? nil : mapped
        }
        self.init()
        url = text("url")
        infoHash = text("infoHash")?.lowercased()
        fileIdx = object["fileIdx"]?.int
        ytId = text("ytId")
        externalUrl = text("externalUrl")
        name = text("name")
        title = text("title")
        description = text("description")
        sources = object["sources"]?.array?.compactMap { $0.string }
        subtitles = object["subtitles"]?.array?.compactMap { entry in
            guard let url = entry["url"]?.string, !url.isEmpty else { return nil }
            return SubtitleOffer(id: entry["id"]?.string, url: url, lang: entry["lang"]?.string, label: entry["label"]?.string)
        }
        if let hints = object["behaviorHints"]?.object {
            var parsed = Hints()
            parsed.notWebReady = hints["notWebReady"]?.bool
            parsed.bingeGroup = hints["bingeGroup"]?.string
            parsed.filename = (hints["filename"]?.string ?? hints["fileName"]?.string)?.nilIfEmpty
            if let size = hints["videoSize"]?.double, size.isFinite, size > 0, size < 9e18 { parsed.videoSize = Int64(size) }
            parsed.videoHash = hints["videoHash"]?.string
            if let proxy = hints["proxyHeaders"]?.object {
                parsed.proxyHeaders = Hints.ProxyHeaders(request: headers(proxy["request"]), response: headers(proxy["response"]))
            }
            parsed.headers = headers(hints["headers"])
            behaviorHints = parsed
        }
    }
}
