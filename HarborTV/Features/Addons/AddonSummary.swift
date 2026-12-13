import Foundation

/// What the Addons room shows for one addon, whether it comes from the community directory, from the installed
/// list or from a manifest fetched by URL.
struct AddonSummary: Identifiable, Hashable {
    var manifestURL: String
    var manifestID: String
    var name: String
    var description: String?
    var logo: URL?
    var background: URL?
    var version: String?
    var types: [String]
    var resources: [String]
    var idPrefixes: [String] = []
    var catalogs: [AddonCatalog] = []
    /// Community stars on stremio-addons.net; nil when the directory does not list the addon.
    var stars: Int?
    var recentStars: Int?
    var categories: [AddonIndexEntry.Category] = []
    var isAdult: Bool
    var isConfigurable: Bool
    var requiresConfiguration: Bool
    var configureURL: String
    var isOfficial = false
    var isProtected = false
    var isP2P = false
    var sitePage: String?

    var id: String { manifestURL }

    init(entry: AddonIndexEntry) {
        manifestURL = (try? StremioAddonURL.manifestURL(from: entry.manifestURL)) ?? entry.manifestURL
        manifestID = entry.manifestID
        name = entry.name
        description = entry.description
        logo = entry.logo
        background = entry.background
        version = entry.version
        types = entry.types
        resources = entry.resources
        stars = entry.stars
        recentStars = entry.recentStars
        categories = entry.categories
        isAdult = entry.isAdult
        isConfigurable = entry.isConfigurable || entry.requiresConfiguration
        requiresConfiguration = entry.requiresConfiguration
        configureURL = entry.configureURL ?? StremioAddonURL.configureURL(manifestURL)
        sitePage = entry.stars == nil ? nil : entry.sitePage
    }

    init(manifestURL: String, manifest: AddonManifest, flags: InstalledAddon.Flags? = nil) {
        self.manifestURL = manifestURL
        manifestID = manifest.id
        name = manifest.name
        description = manifest.description?.nilIfEmpty
        logo = Self.resolve(manifest.logo, against: manifestURL)
        background = Self.resolve(manifest.background, against: manifestURL)
        version = manifest.version
        types = manifest.types ?? []
        resources = (manifest.resources ?? []).map(\.name)
        idPrefixes = manifest.idPrefixes ?? []
        catalogs = manifest.catalogs ?? []
        isAdult = AddonCatalogIndex.isAdult(name: manifest.name, types: manifest.types ?? [], categories: [],
                                            flagged: manifest.behaviorHints?.adult == true)
        requiresConfiguration = manifest.behaviorHints?.configurationRequired == true
        isConfigurable = manifest.behaviorHints?.configurable == true || requiresConfiguration
        configureURL = StremioAddonURL.configureURL(manifestURL)
        isOfficial = flags?.official == true
        isProtected = flags?.protected == true
        isP2P = manifest.behaviorHints?.p2p == true
    }

    init(addon: InstalledAddon) {
        self.init(manifestURL: addon.transportUrl, manifest: addon.manifest, flags: addon.flags)
    }

    /// Adds what only the directory knows (stars, categories, artwork) to a manifest-based summary.
    func enriched(with listed: AddonSummary?) -> AddonSummary {
        guard let listed else { return self }
        var copy = self
        copy.stars = listed.stars
        copy.recentStars = listed.recentStars
        copy.categories = listed.categories
        copy.sitePage = listed.sitePage
        copy.logo = logo ?? listed.logo
        copy.background = background ?? listed.background
        copy.description = description ?? listed.description
        copy.isAdult = isAdult || listed.isAdult
        return copy
    }

    /// A manifest's logo may be relative to the addon's own host; inline data images are not loaded.
    static func resolve(_ raw: String?, against manifestURL: String) -> URL? {
        guard let text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        let lower = text.lowercased()
        if lower.hasPrefix("data:") || lower.hasPrefix("blob:") { return nil }
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") { return URL(string: text) }
        guard let base = URL(string: manifestURL) else { return nil }
        return URL(string: text, relativeTo: base)?.absoluteURL
    }

    // MARK: Display

    /// First sentence of the description, or the resource list when there is none.
    var shortDescription: String {
        if let description, let first = description.split(whereSeparator: { $0 == "." || $0 == "\n" }).first {
            let line = first.trimmingCharacters(in: .whitespaces)
            if !line.isEmpty { return String(line.prefix(90)) }
        }
        return providesLabels.joined(separator: " · ")
    }

    /// "Catalogs", "Streams", "Subtitles", "Metadata" for the resources the manifest declares.
    var providesLabels: [String] {
        var out: [String] = []
        if resources.contains("catalog") || !catalogs.isEmpty { out.append("Catalogs") }
        if resources.contains("stream") { out.append("Streams") }
        if resources.contains("subtitles") { out.append("Subtitles") }
        if resources.contains("meta") { out.append("Metadata") }
        return out
    }

    var typeLabels: [String] { types.map(Self.humanize) }

    static func humanize(_ value: String) -> String {
        value.prefix(1).uppercased() + value.dropFirst()
    }

    var host: String { URL(string: manifestURL)?.host ?? manifestURL }

    /// The link other Stremio apps accept for this addon.
    var stremioLink: String {
        manifestURL.replacingOccurrences(of: #"^https?://"#, with: "stremio://", options: [.regularExpression, .caseInsensitive])
    }

    /// Two-letter stand-in for a missing logo.
    var monogram: String {
        let words = name.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        let letters = words.prefix(2).compactMap(\.first).map(String.init).joined()
        return letters.isEmpty ? "?" : letters.uppercased()
    }
}

/// Upstream's coarse addon categories, derived from the manifest alone.
enum AddonTaxonomy {
    private static let anime = #"\banime\b|\bkitsu\b|\bmal\b|\bjikan\b|\bmyanimelist\b|\banidb\b|\banilist\b|\bmanga\b"#
    private static let sports = #"\bsports?\b|\bnfl\b|\bnba\b|\bnhl\b|\bmlb\b|\bsoccer\b|\bfootball\b|\bf1\b|\bformula\s*1\b|\bcricket\b|\bbasketball\b|\bufc\b|\bmma\b|\bwwe\b|\bdazn\b|\besports?\b|\bsporttv\b|\bdaddylive\b"#
    private static let liveTV = #"\biptv\b|\blive\s*tv\b|\bchannel\b|\bm3u\b|\bplutotv\b|\bpluto\.tv\b|\busatv\b|\bota\b|\bbroadcast\b"#

    private static func hit(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func category(of addon: AddonSummary) -> String {
        if addon.isAdult { return "adult" }
        let text = [addon.name, addon.description ?? "", addon.manifestID, addon.manifestURL].joined(separator: " ").lowercased()
        let stream = addon.resources.contains("stream"), subtitles = addon.resources.contains("subtitles")
        let catalog = addon.resources.contains("catalog"), meta = addon.resources.contains("meta")
        let animeIDs = addon.idPrefixes.contains { $0.hasPrefix("kitsu") || $0.hasPrefix("mal") || $0.hasPrefix("anidb") }
        if animeIDs || hit(text, anime), stream || meta || catalog { return "anime" }
        if hit(text, liveTV) || addon.types.contains("tv") || addon.types.contains("channel") { return "live-tv" }
        if hit(text, sports) { return "sports" }
        if subtitles { return "subtitles" }
        if stream { return "streams" }
        if catalog || meta { return "metadata" }
        return "tools"
    }

    static func label(_ category: String) -> String {
        switch category {
        case "adult": return "Adult"
        case "anime": return "Anime"
        case "live-tv": return "Live TV"
        case "sports": return "Sports"
        case "subtitles": return "Subtitles"
        case "streams": return "Streams"
        case "metadata": return "Catalogs"
        default: return "Addon"
        }
    }
}

/// "More like this" and "Recommended for you" on an addon's page.
enum AddonRecommender {
    /// Variants of one addon ("Torrentio RD", "Torrentio | ElfHosted") collapse to the same key.
    static func normalizedName(_ name: String) -> String {
        var text = name.lowercased()
        text = text.replacingOccurrences(of: #"\[[^\]]*\]"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\|.*$"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(
            of: #"\b(rd|tb|ad|premiumize|debrid|elfhosted|community|official|free|paid|sponsored|by\s+\S+)\b"#,
            with: "", options: .regularExpression)
        return text.replacingOccurrences(of: #"[^a-z0-9]+"#, with: "", options: .regularExpression)
    }

    private static func deduplicated(_ addons: [AddonSummary]) -> [AddonSummary] {
        var seen = Set<String>(), out: [AddonSummary] = []
        for addon in addons {
            let name = normalizedName(addon.name)
            if seen.insert(name.isEmpty ? addon.manifestID : name).inserted { out.append(addon) }
        }
        return out
    }

    private static func overlap(_ a: [String], _ b: [String]) -> Double {
        Double(Set(a).intersection(b).count)
    }

    /// Upstream also weighs its hand-curated tags and rails; the directory's own categories stand in for those here.
    private static func similarity(_ target: AddonSummary, _ candidate: AddonSummary) -> Double {
        var score = 0.0
        if AddonTaxonomy.category(of: candidate) == AddonTaxonomy.category(of: target) { score += 50 }
        score += overlap(candidate.categories.map(\.slug), target.categories.map(\.slug)) * 8
        score += overlap(candidate.types, target.types) * 4
        score += overlap(candidate.resources, target.resources) * 3
        score += popularity(candidate)
        return score
    }

    /// 0…5, so stars only break ties between otherwise similar addons.
    private static func popularity(_ addon: AddonSummary) -> Double {
        min(5, log10(Double(max(1, addon.stars ?? 1))) * 1.6)
    }

    private static func eligible(_ target: AddonSummary, _ candidate: AddonSummary) -> Bool {
        guard candidate.manifestID != target.manifestID, candidate.isAdult == target.isAdult else { return false }
        let name = normalizedName(target.name)
        return name.isEmpty || normalizedName(candidate.name) != name
    }

    static func related(to target: AddonSummary, in pool: [AddonSummary], limit: Int = 8) -> [AddonSummary] {
        let category = AddonTaxonomy.category(of: target)
        let candidates = pool.filter { eligible(target, $0) }
        func ranked(_ list: [AddonSummary]) -> [AddonSummary] {
            list.map { ($0, similarity(target, $0)) }.sorted { $0.1 > $1.1 }.map(\.0)
        }
        let same = deduplicated(ranked(candidates.filter { AddonTaxonomy.category(of: $0) == category }))
        if same.count >= limit { return Array(same.prefix(limit)) }
        let other = ranked(candidates.filter { AddonTaxonomy.category(of: $0) != category })
        return Array(deduplicated(same + other).prefix(limit))
    }

    /// Not installed, not already in `excluding`, leaning towards the kinds of addon the viewer already uses.
    static func recommended(for target: AddonSummary, in pool: [AddonSummary], installed: [AddonSummary],
                            excluding: Set<String>, limit: Int = 8) -> [AddonSummary] {
        let installedIDs = Set(installed.map(\.manifestID))
        let taste = Set(installed.map(AddonTaxonomy.category))
        let targetCategory = AddonTaxonomy.category(of: target)
        let ranked = pool
            .filter { eligible(target, $0) && !installedIDs.contains($0.manifestID) && !excluding.contains($0.manifestID) }
            .map { addon -> (AddonSummary, Double) in
                let category = AddonTaxonomy.category(of: addon)
                var score = popularity(addon) * 4
                if taste.contains(category) { score += 30 }
                if category == targetCategory { score += 20 }
                return (addon, score)
            }
            .sorted { $0.1 > $1.1 }
            .map(\.0)
        return Array(deduplicated(ranked).prefix(limit))
    }
}
