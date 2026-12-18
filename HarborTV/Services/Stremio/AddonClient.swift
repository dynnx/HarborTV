import Foundation

/// Stateless requests against one addon, following the Stremio addon protocol:
/// `{base}/{resource}/{type}/{id}[/{extra}].json`.
enum AddonClient {
    static let catalogTimeout: TimeInterval = 8
    static let metaTimeout: TimeInterval = 8
    /// Page size assumed until an addon's first page says otherwise.
    static let defaultPageSize = 20

    private static func headers() -> [String: String] {
        var out = ["Accept": "application/json"]
        if let language = StremioAddonURL.acceptLanguage() { out["Accept-Language"] = language }
        return out
    }

    private static func json(_ url: String, ttl: TimeInterval, timeout: TimeInterval, headers extra: [String: String]? = nil) async throws -> JSONValue {
        let data = try await HTTP.data(url, headers: extra ?? headers(), ttl: ttl, timeout: timeout)
        return try HTTP.decode(JSONValue.self, data, url)
    }

    private static func decodeEach<T: Decodable>(_ type: T.Type, _ values: [JSONValue]) -> [T] {
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        return values.compactMap { value in
            guard let data = try? encoder.encode(value) else { return nil }
            return try? decoder.decode(type, from: data)
        }
    }

    // MARK: Catalog

    static func catalogURL(addon: InstalledAddon, type: String, id: String, extra: [String: String] = [:]) -> String {
        StremioAddonURL.resource(addon.transportUrl, "catalog/\(StremioAddonURL.encodeID(type))/\(StremioAddonURL.encodeID(id))\(StremioAddonURL.extraSegment(extra)).json")
    }

    /// One page of a catalog. `extra` carries protocol extras by name: "genre", "search", "skip" (an item offset) and any addon-specific ones.
    static func catalog(addon: InstalledAddon, type: String, id: String, extra: [String: String] = [:]) async throws -> [MediaItem] {
        let url = catalogURL(addon: addon, type: type, id: id, extra: extra)
        let ttl: TimeInterval = extra["search"] == nil ? 600 : 120
        let response = try await json(url, ttl: ttl, timeout: catalogTimeout)
        let base = addon.baseURL
        let items = (response["metas"]?.array ?? []).filter { !AddonErrorCard.isMeta($0) }
            .compactMap { StremioMetaMapping.item($0, fallbackType: type, sourceAddon: base) }
        return StremioMetaMapping.collapseEpisodeEntries(items)
    }

    /// A catalog as a browsable row: its required extras are filled with their first option.
    static func catalog(addon: InstalledAddon, catalog entry: AddonCatalog, genre: String? = nil, skip: Int = 0) async throws -> [MediaItem] {
        var extra = StremioAddonMatch.requiredExtras(entry) ?? [:]
        if let genre = genre?.nilIfEmpty { extra["genre"] = genre }
        if skip > 0 { extra["skip"] = String(skip) }
        return try await catalog(addon: addon, type: entry.type, id: entry.id, extra: extra)
    }

    // MARK: Meta

    static func meta(addon: InstalledAddon, type: String, id: String) async throws -> AddonMeta {
        let url = StremioAddonURL.resource(addon.transportUrl, "meta/\(StremioAddonURL.encodeID(type))/\(StremioAddonURL.encodeID(id)).json")
        let response = try await json(url, ttl: 1800, timeout: metaTimeout)
        guard let raw = response["meta"], raw.object != nil, !AddonErrorCard.isMeta(raw),
              let meta = StremioMetaMapping.meta(raw, fallbackType: type, sourceAddon: addon.baseURL) else {
            throw HTTP.Failure.decoding("\(addon.manifest.name) has no meta for \(id)")
        }
        return meta
    }

    /// The ids one title can be asked by: "tmdb:123" is also tried as "tmdb:movie:123" / "tmdb:tv:123".
    static func metaCandidateIDs(type: String, id: String) -> [String] {
        var out = [id]
        if id.range(of: #"^tmdb:\d+$"#, options: .regularExpression) != nil {
            out.append(id.replacingOccurrences(of: "tmdb:", with: type == "series" ? "tmdb:tv:" : "tmdb:movie:"))
        } else if id.range(of: #"^tmdb:(movie|tv):\d+$"#, options: .regularExpression) != nil {
            out.append(id.replacingOccurrences(of: #"^tmdb:(movie|tv):"#, with: "tmdb:", options: .regularExpression))
        }
        return out
    }

    /// The first installed addon that returns a meta for this title, in addon order.
    /// With `requireEpisodes`, an answer without videos is kept only as a last resort.
    static func meta(type: String, id: String, requireEpisodes: Bool = false) async -> AddonMeta? {
        let candidates = metaCandidateIDs(type: type, id: id)
        let addons = await AddonStore.shared.enabledAddons
        var fallback: AddonMeta?
        for addon in addons {
            for candidate in candidates where StremioAddonMatch.accepts(addon, resource: "meta", type: type, id: candidate) {
                guard let found = try? await meta(addon: addon, type: type, id: candidate) else { continue }
                if !requireEpisodes || !found.episodes.isEmpty { return found }
                if fallback == nil { fallback = found }
                break
            }
        }
        return fallback
    }

    // MARK: Streams

    private static let slowAddonPatterns = ["mediafusion", "comet", "torrentio", "knightcrawler", "aiostreams", "jackettio", "torbox"]

    /// Scrapers and aggregators legitimately take longer than a plain addon.
    static func streamTimeout(for addon: InstalledAddon) -> TimeInterval {
        let haystack = "\(addon.manifest.name) \(addon.manifest.id) \(addon.transportUrl)".lowercased()
        if haystack.contains("aiostreams") { return 60 }
        return slowAddonPatterns.contains { haystack.contains($0) } ? 22 : 8
    }

    static func streams(addon: InstalledAddon, type: String, id: String) async throws -> [StreamOffer] {
        let url = StremioAddonURL.resource(addon.transportUrl, "stream/\(StremioAddonURL.encodeID(type))/\(StremioAddonURL.encodeID(id)).json")
        // Some stream addons refuse clients that do not look like a browser.
        let headers = [
            "Accept": "application/json, text/plain, */*",
            "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36",
        ]
        let response = try await json(url, ttl: 0, timeout: streamTimeout(for: addon), headers: headers)
        return decodeEach(StreamOffer.self, (response["streams"]?.array ?? []).filter { !AddonErrorCard.isStream($0) }).map { offer in
            var copy = offer
            copy.infoHash = offer.infoHash?.lowercased()
            return copy
        }
    }

    // MARK: Subtitles

    /// `extra` takes the stream hints the protocol defines: "videoHash", "videoSize" and "filename".
    /// An addon that answers nothing for the hinted request is asked again without hints.
    static func subtitles(addon: InstalledAddon, type: String, id: String, extra: [String: String] = [:]) async throws -> [SubtitleOffer] {
        var parts: [String] = []
        if let hash = extra["videoHash"]?.nilIfEmpty { parts.append("videoHash=\(StremioAddonURL.encodeComponent(hash))") }
        if let size = extra["videoSize"]?.nilIfEmpty { parts.append("videoSize=\(StremioAddonURL.encodeComponent(size))") }
        if let filename = extra["filename"]?.nilIfEmpty { parts.append("filename=\(StremioAddonURL.encodeComponent(filename))") }
        let path = "subtitles/\(StremioAddonURL.encodeID(type))/\(StremioAddonURL.encodeID(id))"
        func fetch(_ segment: String, timeout: TimeInterval) async throws -> [SubtitleOffer] {
            let url = StremioAddonURL.resource(addon.transportUrl, "\(path)\(segment).json")
            let response = try await json(url, ttl: 900, timeout: timeout, headers: ["Accept": "application/json"])
            return decodeEach(SubtitleOffer.self, response["subtitles"]?.array ?? [])
        }
        guard !parts.isEmpty else { return try await fetch("", timeout: 12) }
        if let hinted = try? await fetch("/" + parts.joined(separator: "&"), timeout: 4), !hinted.isEmpty { return hinted }
        return try await fetch("", timeout: 8)
    }

    // MARK: Search

    static let searchCatalogLimit = 24
    static let searchResultsPerCatalog = 20
    /// AIOMetadata merges several upstream searches into one answer, so its groups are allowed to be larger.
    static let searchResultsAggregated = 100

    /// Searches every installed catalog that supports it and returns the non-empty results per catalog.
    /// Catalogs are taken round-robin, one per addon per pass, so the budget is not spent on the first addons alone.
    static func search(query: String) async -> [AddonSearchGroup] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }
        let showAdult = AppSettings.shared[.showAdult]
        let perAddon: [(addon: InstalledAddon, catalogs: [AddonCatalog])] = await AddonStore.shared.enabledAddons
            .filter { showAdult || $0.manifest.behaviorHints?.adult != true }
            .map { addon in (addon, (addon.manifest.catalogs ?? []).filter(StremioAddonMatch.isSearchable)) }
        let deepest = perAddon.map(\.catalogs.count).max() ?? 0
        var targets: [(addon: InstalledAddon, catalog: AddonCatalog)] = []
        pass: for index in 0..<deepest {
            for entry in perAddon where entry.catalogs.indices.contains(index) {
                targets.append((entry.addon, entry.catalogs[index]))
                if targets.count >= searchCatalogLimit { break pass }
            }
        }
        guard !targets.isEmpty else { return [] }

        let results = await withTaskGroup(of: (Int, [MediaItem]).self) { group -> [Int: [MediaItem]] in
            for (index, target) in targets.enumerated() {
                group.addTask {
                    // A catalog that needs other extras besides the query gets their first option.
                    var extra = requiredExtrasIgnoringSearch(target.catalog)
                    extra["search"] = text
                    let items = (try? await catalog(addon: target.addon, type: target.catalog.type, id: target.catalog.id, extra: extra)) ?? []
                    return (index, items)
                }
            }
            var out: [Int: [MediaItem]] = [:]
            for await (index, items) in group { out[index] = items }
            return out
        }
        return targets.enumerated().compactMap { index, target in
            let aggregated = target.addon.manifest.id.range(of: #"^(com\.aio\.metadata|aio-metadata)$"#, options: [.regularExpression, .caseInsensitive]) != nil
            let items = Array((results[index] ?? []).prefix(aggregated ? searchResultsAggregated : searchResultsPerCatalog))
            return items.isEmpty ? nil : AddonSearchGroup(addon: target.addon, catalog: target.catalog, items: items)
        }
    }

    private static func requiredExtrasIgnoringSearch(_ catalog: AddonCatalog) -> [String: String] {
        var out: [String: String] = [:]
        for extra in catalog.extra ?? [] where extra.isRequired == true && extra.name != "search" {
            if let option = extra.options?.first { out[extra.name] = option }
        }
        return out
    }

    /// All groups flattened into one list without duplicate ids, in group order.
    static func mergedSearchResults(_ groups: [AddonSearchGroup]) -> [MediaItem] {
        var seen = Set<String>()
        return groups.flatMap(\.items).filter { seen.insert($0.id).inserted }
    }
}
