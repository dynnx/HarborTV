import Foundation

/// One addon of the community directory, as the Addons room lists it.
struct AddonIndexEntry: Identifiable, Hashable {
    struct Category: Codable, Hashable {
        var name: String
        var slug: String
    }

    /// stremio-addons.net uuid, or the manifest id for entries that only exist in Stremio's own lists.
    var id: String
    var slug: String
    var manifestURL: String
    var manifestID: String
    var name: String
    var description: String?
    var logo: URL?
    var background: URL?
    var version: String?
    var types: [String]
    /// Resource names the manifest declares ("stream", "catalog", "meta", "subtitles"…).
    var resources: [String]
    /// Community stars on stremio-addons.net; nil for entries from Stremio's own lists, which carry no rating.
    var stars: Int?
    /// Stars gained recently; only set by `trending()`.
    var recentStars: Int?
    var categories: [Category]
    var isAdult: Bool
    var isConfigurable: Bool
    /// The addon cannot be installed as listed: it has to be configured first, which needs a web browser.
    var requiresConfiguration: Bool
    var configureURL: String?
    var createdAt: Date?
    var updatedAt: Date?

    /// The addon's page on stremio-addons.net.
    var sitePage: String { "https://stremio-addons.net/addons/\(StremioAddonURL.encodeComponent(slug))" }
}

struct AddonIndexPage: Hashable {
    var entries: [AddonIndexEntry]
    var page: Int
    var total: Int
    var hasNextPage: Bool
}

/// The Addons room data source: the stremio-addons.net directory merged with Stremio's community and official lists.
enum AddonCatalogIndex {
    static let api = "https://stremio-addons.net/api/v0"
    static let stremioDirectories = [
        "https://v3-cinemeta.strem.io/addon_catalog/all/community.json",
        "https://v3-cinemeta.strem.io/addon_catalog/all/official.json",
    ]
    static let stremioFlatDirectory = "https://api.strem.io/addonsofficialcollection.json"
    static let cacheTTL: TimeInterval = 3600
    static let pageSize = 50

    enum Sort: String { case stars, createdAt }

    /// The six tiles of "Browse by category" (stremio-addons.net category slugs).
    static let featuredCategories: [(slug: String, title: String, blurb: String)] = [
        ("http+streams", "Streaming", "Where your video comes from"),
        ("metadata", "Catalogs", "Posters, ratings, lists"),
        ("subtitles", "Subtitles", "Captions in your language"),
        ("anime", "Anime", "Kitsu, MAL, season-aware"),
        ("torrents", "Torrents", "P2P sources, debrid-ready"),
        ("live+tv", "Live TV", "OTA channels + IPTV"),
    ]

    /// Used until `categories()` answers, and when it fails.
    static let defaultCategories: [AddonIndexEntry.Category] = [
        ("anime", "anime"), ("asian drama", "asian+drama"), ("bollywood", "bollywood"), ("debrid support", "debrid+support"),
        ("http streams", "http+streams"), ("live tv", "live+tv"), ("metadata", "metadata"), ("misc", "misc"),
        ("movies", "movies"), ("music", "music"), ("nsfw", "nsfw"), ("radios", "radios"), ("subtitles", "subtitles"),
        ("torrents", "torrents"), ("tv shows", "tv+shows"), ("usenet", "usenet"),
    ].map { AddonIndexEntry.Category(name: $0.0, slug: $0.1) }

    // MARK: Public queries

    /// Addons gaining stars fastest right now. Empty when the directory is unreachable.
    static func trending(showAdult: Bool? = nil) async -> [AddonIndexEntry] {
        let adult = showAdult ?? AppSettings.shared[.showAdult]
        guard let json = try? await HTTP.json(JSONValue.self, "\(api)/rising", ttl: cacheTTL, timeout: 15) else { return [] }
        return (json["addons"]?.array ?? []).compactMap { entry(fromDirectory: $0) }.filter { adult || !$0.isAdult }
    }

    /// The most starred addons.
    static func top(page: Int = 1, showAdult: Bool? = nil) async -> AddonIndexPage {
        await list(sort: .stars, page: page, showAdult: showAdult)
    }

    /// The most recently published addons.
    static func newest(page: Int = 1, showAdult: Bool? = nil) async -> AddonIndexPage {
        await list(sort: .createdAt, page: page, showAdult: showAdult)
    }

    /// Addons of one category (a slug from `categories()`), most starred first by default.
    static func browse(category: String, sort: Sort = .stars, page: Int = 1, showAdult: Bool? = nil) async -> AddonIndexPage {
        await list(sort: sort, category: category, page: page, showAdult: showAdult)
    }

    static func search(query: String, category: String? = nil, page: Int = 1, showAdult: Bool? = nil) async -> AddonIndexPage {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return AddonIndexPage(entries: [], page: 1, total: 0, hasNextPage: false) }
        return await list(sort: .stars, category: category, search: text, page: page, showAdult: showAdult)
    }

    static func categories() async -> [AddonIndexEntry.Category] {
        guard let json = try? await HTTP.json(JSONValue.self, "\(api)/categories", ttl: cacheTTL, timeout: 15) else { return defaultCategories }
        let found = (json["categories"]?.array ?? []).compactMap { value -> AddonIndexEntry.Category? in
            guard let name = value["name"]?.string, let slug = value["slug"]?.string else { return nil }
            return AddonIndexEntry.Category(name: name, slug: slug)
        }
        return found.isEmpty ? defaultCategories : found
    }

    /// The addon to feature at the top of the room: the leading trending one with artwork, else the top starred.
    static func spotlight(showAdult: Bool? = nil) async -> (entry: AddonIndexEntry, isTrending: Bool)? {
        let rising = await trending(showAdult: showAdult)
        if let pick = rising.first(where: { $0.background != nil }) ?? rising.first { return (pick, true) }
        let best = await list(sort: .stars, page: 1, limit: 14, showAdult: showAdult).entries
        return (best.first { $0.background != nil } ?? best.first).map { ($0, false) }
    }

    /// One addon by its stremio-addons.net uuid or slug.
    static func entry(idOrSlug: String) async -> AddonIndexEntry? {
        if let json = try? await HTTP.json(JSONValue.self, "\(api)/addons/\(StremioAddonURL.encodeComponent(idOrSlug))", ttl: cacheTTL, timeout: 15),
           let found = entry(fromDirectory: json) { return found }
        return await stremioLists().first { $0.slug == idOrSlug || $0.id == idOrSlug }
    }

    // MARK: Listing

    /// One page of the directory. Stremio's own lists are appended when they add something the page lacks
    /// (they have no categories, so only an unfiltered or "nsfw" listing takes them), and replace the directory when it is down.
    static func list(sort: Sort, category: String? = nil, search: String? = nil, page: Int = 1,
                     limit: Int = pageSize, showAdult: Bool? = nil) async -> AddonIndexPage {
        let adult = showAdult ?? AppSettings.shared[.showAdult]
        let excludeAdult = !adult && category != "nsfw"
        var query: [(String, String)] = [("page", String(max(1, page))), ("limit", String(limit))]
        if let search { query.append(("search", search)) }
        if excludeAdult { query.append(("nsfw", "exclude")) }
        query.append(("sort_by", sort.rawValue))
        query.append(("order", "desc"))
        if let category { query.append(("category", category)) }
        let url = "\(api)/addons?" + query.map { "\($0.0)=\(StremioAddonURL.encodeComponent($0.1))" }.joined(separator: "&")

        async let community = stremioLists()
        guard let json = try? await HTTP.json(JSONValue.self, url, ttl: cacheTTL, timeout: 15), let rows = json["addons"]?.array else {
            return fallbackPage(await community, sort: sort, category: category, search: search, page: page, limit: limit, excludeAdult: excludeAdult)
        }
        var entries = rows.compactMap { entry(fromDirectory: $0) }
        // The directory's nsfw filter misses addons that only reveal themselves by name or type.
        if excludeAdult { entries.removeAll(where: \.isAdult) }
        let listed = Set(entries.map(\.manifestID))
        let needle = search?.lowercased()
        let extras = (await community).filter { extra in
            guard !listed.contains(extra.manifestID) else { return false }
            if let needle, !matches(extra, needle) { return false }
            if excludeAdult, extra.isAdult { return false }
            if let category { return category == "nsfw" && extra.isAdult }
            return true
        }
        let pagination = json["pagination"]
        let hasNext = pagination?["hasNextPage"]?.bool ?? false
        // Extras go after the directory's last page only, so they are not repeated on every page.
        if !hasNext { entries.append(contentsOf: extras) }
        return AddonIndexPage(entries: entries, page: pagination?["page"]?.int ?? page,
                              total: (pagination?["total"]?.int ?? entries.count) + extras.count, hasNextPage: hasNext)
    }

    private static func matches(_ entry: AddonIndexEntry, _ needle: String) -> Bool {
        entry.name.lowercased().contains(needle) || (entry.description ?? "").lowercased().contains(needle) || entry.slug.lowercased().contains(needle)
    }

    private static func fallbackPage(_ all: [AddonIndexEntry], sort: Sort, category: String?, search: String?,
                                     page: Int, limit: Int, excludeAdult: Bool) -> AddonIndexPage {
        var filtered = all
        if let needle = search?.lowercased() { filtered = filtered.filter { matches($0, needle) } }
        if excludeAdult { filtered.removeAll(where: \.isAdult) }
        if category == "nsfw" { filtered = filtered.filter(\.isAdult) }
        let size = max(1, limit), current = max(1, page)
        let start = (current - 1) * size
        let slice = start < filtered.count ? Array(filtered[start..<min(filtered.count, start + size)]) : []
        return AddonIndexPage(entries: slice, page: current, total: filtered.count, hasNextPage: start + size < filtered.count)
    }

    // MARK: Stremio's own lists

    /// Stremio's community and official addon lists, deduplicated by manifest id.
    static func stremioLists() async -> [AddonIndexEntry] {
        let urls = stremioDirectories + [stremioFlatDirectory]
        let lists = await withTaskGroup(of: (Int, [JSONValue]).self) { group -> [[JSONValue]] in
            for (index, url) in urls.enumerated() {
                group.addTask {
                    guard let json = try? await HTTP.json(JSONValue.self, url, headers: ["Accept": "application/json"], ttl: cacheTTL, timeout: 15) else { return (index, []) }
                    return (index, json.array ?? json["addons"]?.array ?? [])
                }
            }
            var out = [[JSONValue]](repeating: [], count: urls.count)
            for await (index, list) in group { out[index] = list }
            return out
        }
        var seen = Set<String>(), out: [AddonIndexEntry] = []
        for addon in lists.flatMap({ $0 }) {
            guard let manifest = addon["manifest"], let url = addon["transportUrl"]?.string?.nilIfEmpty,
                  let id = manifest["id"]?.string?.nilIfEmpty, seen.insert(id).inserted,
                  let made = entry(id: id, slug: slugify(id), manifestURL: url, manifest: manifest, stars: nil, row: nil) else { continue }
            out.append(made)
        }
        return out
    }

    // MARK: Mapping

    private static func slugify(_ id: String) -> String {
        id.lowercased().replacingOccurrences(of: #"[^a-z0-9]+"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    private static func entry(fromDirectory row: JSONValue) -> AddonIndexEntry? {
        guard let manifest = row["manifest"], manifest.object != nil,
              let url = (row["manifestUrl"]?.string ?? row["url"]?.string)?.nilIfEmpty else { return nil }
        let manifestID = manifest["id"]?.string ?? url
        let id = row["uuid"]?.string?.nilIfEmpty ?? manifestID
        return entry(id: id, slug: row["slug"]?.string?.nilIfEmpty ?? slugify(manifestID), manifestURL: url,
                     manifest: manifest, stars: row["stars"]?.int ?? 0, row: row)
    }

    private static func entry(id: String, slug: String, manifestURL: String, manifest: JSONValue, stars: Int?, row: JSONValue?) -> AddonIndexEntry? {
        guard let manifestID = manifest["id"]?.string?.nilIfEmpty else { return nil }
        let name = manifest["name"]?.string?.nilIfEmpty ?? manifestID
        let categories = (row?["categories"]?.array ?? []).compactMap { value -> AddonIndexEntry.Category? in
            guard let name = value["name"]?.string, let slug = value["slug"]?.string else { return nil }
            return AddonIndexEntry.Category(name: name, slug: slug)
        }
        let types = (manifest["types"]?.array ?? []).compactMap(\.string)
        let resources = (manifest["resources"]?.array ?? []).compactMap { $0.string ?? $0["name"]?.string }
        let hints = manifest["behaviorHints"]
        return AddonIndexEntry(
            id: id, slug: slug, manifestURL: manifestURL, manifestID: manifestID, name: name,
            description: manifest["description"]?.string?.nilIfEmpty,
            logo: StremioMetaMapping.url(manifest["logo"]), background: StremioMetaMapping.url(manifest["background"]),
            version: manifest["version"]?.string, types: types, resources: resources,
            stars: stars, recentStars: row?["recentStars"]?.int, categories: categories,
            isAdult: isAdult(name: name, types: types, categories: categories,
                             flagged: hints?["adult"]?.bool == true || manifest["adult"]?.bool == true || row?["nsfw"]?.bool == true),
            isConfigurable: hints?["configurable"]?.bool == true,
            requiresConfiguration: hints?["configurationRequired"]?.bool == true,
            configureURL: row?["configureUrl"]?.string?.nilIfEmpty,
            createdAt: StremioMetaMapping.date(row?["createdAt"]), updatedAt: StremioMetaMapping.date(row?["updatedAt"]))
    }

    private static let adultPattern = #"porn|onlyfans|hentai|\bxxx\b|\bnsfw\b|\badult\b|camgirl|\bsex\b"#

    static func isAdult(name: String, types: [String], categories: [AddonIndexEntry.Category], flagged: Bool) -> Bool {
        func hit(_ text: String) -> Bool { text.range(of: adultPattern, options: [.regularExpression, .caseInsensitive]) != nil }
        if flagged { return true }
        if categories.contains(where: { hit($0.slug) || hit($0.name) }) { return true }
        if types.contains(where: hit) { return true }
        return hit(name)
    }
}
