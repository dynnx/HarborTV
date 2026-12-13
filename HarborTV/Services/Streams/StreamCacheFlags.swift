import Foundation

/// Reads "cached on your debrid service" markers the way upstream does: Torrentio's "[RD+]", Comet's
/// binge groups, MediaFusion and AIOStreams templates, StreamFusion's "⚡instant", and their "download" twins.
enum StreamCacheFlags {
    private static let order: [DebridService] = [.realDebrid, .torBox, .allDebrid, .premiumize, .debridLink]
    private static let cachedTag: [DebridService: StreamRx] = Dictionary(uniqueKeysWithValues: order.map {
        ($0, StreamRx.i("\\[\($0.rawValue.uppercased())[+⚡]\\]"))
    })
    private static let uncachedTag: [DebridService: StreamRx] = Dictionary(uniqueKeysWithValues: order.map {
        ($0, StreamRx.i("\\[\($0.rawValue.uppercased())(?:[\\s\\-]?download|⬇|⏳)\\]"))
    })
    private static let jackettioBareUncached = StreamRx.i(#"\[(RD|TB|AD|PM|DL|OC|ED|Putio)\]\s+(?:Jackettio|jackettio)\b"#)
    private static let streamFusionCached = StreamRx.im(#"^⚡instant"#)
    private static let streamFusionService = StreamRx.im(#"^⚡instant\s*\n([^\n]+)"#)
    private static let streamFusionUncachedService = StreamRx.im(#"^⬇download\s*\n([^\n]+)"#)
    private static let aioTorboxCached = StreamRx.i(#"\(Instant\b"#)
    private static let aioPrismCached = StreamRx.i(#"⚡\s*Ready\b"#)
    private static let aioPrismUncached = StreamRx.i(#"❌\s*Not\s+Ready\b"#)
    private static let aioGDriveCached = StreamRx(#"🎫"#)
    private static let aioGDriveUncached = StreamRx(#"🎟"#)
    private static let aioGenericCached = StreamRx.i(#"[🚀🌩📫]|\bcached\b"#)
    private static let aioGenericUncached = StreamRx.i(#"☁|\bUNCACHED\b"#)
    private static let mediaFusionService = "RD|TB|TRB|AD|PM|DL|OC|ED|ST|DBD|DB|PKP|PP|SDR|SAB|NZB|DAV|EN|NNTP|QB-WD|Putio|Offcloud|EasyDebrid"
    private static let mediaFusionCached = StreamRx.i("\\b(?:\(mediaFusionService))\\s*[+⚡✅]")
    private static let mediaFusionUncached = StreamRx.i("\\b(?:\(mediaFusionService))\\s*[⏳⬇🔻❌]")
    private static let serviceNames = #"(real[\s\-_]?debrid|realdebrid|rd|torbox|tb|all[\s\-_]?debrid|alldebrid|ad|premiumize|pm|debrid[\s\-_]?link|debridlink|dl)"#
    private static let serviceCached = StreamRx.i(#"(?:⚡|✅)\s*(?:cached(?:\s+on)?|instant(?:\s+on)?|ready(?:\s+on)?)?\s*"# + serviceNames)
    private static let serviceUncached = StreamRx.i(#"(?:⏳|⬇|🔻|❌)\s*(?:need[\s_-]?cache|need[\s_-]?to[\s_-]?cache|download(?:\s+via)?|not\s+ready|uncached(?:\s+on)?)?\s*"# + serviceNames)
    private static let cometBinge = StreamRx.i(#"^comet\|([a-z\-]+)\|"#)
    private static let elfHostedCache = StreamRx.i(#"\belf[\s\-_]?cache\b|cached\s+on\s+elfhosted"#)
    private static let elfHosted = StreamRx.i(#"elfhosted"#)
    private static let aioStreams = StreamRx.i(#"aiostreams"#)
    private static let httpURL = StreamRx.i(#"^https?://"#)
    private static let debridURL = StreamRx.i(#"(?:realdebrid|real-debrid|torbox|alldebrid|premiumize|debridlink|debrid-link|elfhosted)"#)
    private static let debridAwareAddon = StreamRx.i(#"(?:mediafusion|comet|torrentio|aiostreams|knightcrawler|jackettio|streamfusion|easynews)"#)
    // Zero-width characters and the emoji variation selector, which addons sprinkle between a glyph and its label.
    private static let invisibles = StreamRx(#"[\x{200B}-\x{200D}\x{2060}\x{FEFF}\x{FE0F}]"#)
    private static let separators = StreamRx(#"[\s\-]+"#)

    private static let cometServices: [String: DebridService] = [
        "realdebrid": .realDebrid, "real-debrid": .realDebrid, "rd": .realDebrid, "torbox": .torBox, "tb": .torBox,
        "alldebrid": .allDebrid, "ad": .allDebrid, "premiumize": .premiumize, "pm": .premiumize,
        "debridlink": .debridLink, "debrid-link": .debridLink, "dl": .debridLink,
    ]

    static func parse(_ rawText: String, bingeGroup: String?, addonName: String?, url: String?) -> [DebridService: Bool] {
        let text = invisibles.replacing(rawText)
        var out: [DebridService: Bool] = [:]
        var denied: Set<DebridService> = []
        func deny(_ service: DebridService?) {
            guard let service else { return }
            denied.insert(service)
            out[service] = false
        }
        func allow(_ service: DebridService?) {
            guard let service, !denied.contains(service) else { return }
            out[service] = true
        }
        func templateService() -> DebridService? {
            bingeGroup.flatMap(cometService) ?? mediaFusionAbbreviation(text) ?? addonService(addonName)
        }

        for service in order where uncachedTag[service]?.test(text) == true { deny(service) }
        if let m = jackettioBareUncached.first(text) { deny(service(named: m[1] ?? "")) }
        if let m = streamFusionUncachedService.first(text) { deny(service(named: (m[1] ?? "").trimmingCharacters(in: .whitespaces))) }
        if let m = serviceUncached.first(text) { deny(service(named: m[1] ?? "")) }
        let isAIO = addonName.map(aioStreams.test) ?? false
        if aioPrismUncached.test(text) || aioGDriveUncached.test(text) || mediaFusionUncached.test(text)
            || (isAIO && aioGenericUncached.test(text)) {
            deny(templateService())
        }

        for service in order where cachedTag[service]?.test(text) == true { allow(service) }
        if let m = streamFusionService.first(text) { allow(service(named: (m[1] ?? "").trimmingCharacters(in: .whitespaces))) }
        if let m = serviceCached.first(text) { allow(service(named: m[1] ?? "")) }

        if aioPrismCached.test(text) || aioTorboxCached.test(text) || aioGDriveCached.test(text)
            || streamFusionCached.test(text) || mediaFusionCached.test(text) || (isAIO && aioGenericCached.test(text)) {
            if let service = templateService(), out[service] != true { allow(service) }
        }

        // A ready http link from a debrid-configured addon is that service's cached file.
        if let url, let addonName, let service = addonService(addonName), !denied.contains(service), out[service] != true,
           httpURL.test(url), debridURL.test(url) || debridAwareAddon.test(addonName) {
            out[service] = true
        }

        let onElfHosted = (url.map(elfHosted.test) ?? false) || (addonName.map(elfHosted.test) ?? false)
        if onElfHosted && elfHostedCache.test(text) {
            let targets = bingeGroup.flatMap(cometService).map { [$0] } ?? order
            for service in targets { out[service] = true }
        }
        return out
    }

    private static let mfTorbox = StreamRx.i(#"\bTRB\b|\bTorBox\b|\bTB\b(?!\w)"#)
    private static let mfRealDebrid = StreamRx.i(#"\bReal[\s\-]?Debrid\b|\bRD\b(?!\w)"#)
    private static let mfAllDebrid = StreamRx.i(#"\bAllDebrid\b|\bAD\b(?!\w)"#)
    private static let mfPremiumize = StreamRx.i(#"\bPremiumize\b|\bPM\b(?!\w)"#)
    private static let mfDebridLink = StreamRx.i(#"\bDebrid[\s\-]?Link\b|\bDL\b(?!\w)"#)

    private static func mediaFusionAbbreviation(_ text: String) -> DebridService? {
        if mfTorbox.test(text) { return .torBox }
        if mfRealDebrid.test(text) { return .realDebrid }
        if mfAllDebrid.test(text) { return .allDebrid }
        if mfPremiumize.test(text) { return .premiumize }
        if mfDebridLink.test(text) { return .debridLink }
        return nil
    }

    private static let nameTorbox = StreamRx(#"torbox|trb"#)
    private static let nameRealDebrid = StreamRx(#"real[\s\-]?debrid|\brd\b"#)
    private static let nameAllDebrid = StreamRx(#"all[\s\-]?debrid|\bad\b"#)
    private static let namePremiumize = StreamRx(#"premiumize|\bpm\b"#)
    private static let nameDebridLink = StreamRx(#"debrid[\s\-]?link|\bdl\b"#)

    /// The debrid service an addon's display name says it is configured for ("Torrentio RD").
    static func addonService(_ name: String?) -> DebridService? {
        guard let lower = name?.lowercased(), !lower.isEmpty else { return nil }
        if nameTorbox.test(lower) { return .torBox }
        if nameRealDebrid.test(lower) { return .realDebrid }
        if nameAllDebrid.test(lower) { return .allDebrid }
        if namePremiumize.test(lower) { return .premiumize }
        if nameDebridLink.test(lower) { return .debridLink }
        return nil
    }

    private static func cometService(_ bingeGroup: String) -> DebridService? {
        cometBinge.first(bingeGroup)?[1].flatMap { cometServices[$0.lowercased()] }
    }

    private static func service(named raw: String) -> DebridService? {
        switch separators.replacing(raw.lowercased()) {
        case "realdebrid", "rd": return .realDebrid
        case "torbox", "tb": return .torBox
        case "alldebrid", "ad": return .allDebrid
        case "premiumize", "pm": return .premiumize
        case "debridlink", "dl": return .debridLink
        default: return nil
        }
    }
}

/// Loose markers shared by ranking, the transport-mode filter and the resolver.
enum StreamMarkers {
    private static let uncached = StreamRx.i(#"\b(?:rd|ad|pm|dl|tb|oc)\s*download\b|\buncached\b|[⬇⏳⌛⏬🔽☁]"#)
    private static let cached = StreamRx(#"[⚡✅]"#)
    private static let debridTag = StreamRx.i(#"\[(?:realdebrid|real-debrid|torbox|alldebrid|all-debrid|premiumize|debridlink|debrid-link|easydebrid|offcloud|rd|ad|pm|dl|tb|trb|oc|ed|putio)(?:\+|⚡|✅|⬇|⏳|\]|\s)"#)

    private static func haystack(_ offer: StreamOffer) -> String {
        "\(offer.name ?? "") \(offer.title ?? "") \(offer.description ?? "")"
    }

    static func hasUncachedMarker(_ offer: StreamOffer) -> Bool { uncached.test(haystack(offer)) }
    static func hasCachedMarker(_ offer: StreamOffer) -> Bool { cached.test(haystack(offer)) }

    /// Ready to play without waiting on a download.
    static func isCached(_ offer: StreamOffer, _ facts: ParsedStreamFacts, activeDebrids: [DebridService]) -> Bool {
        (offer.url != nil && !hasUncachedMarker(offer)) || activeDebrids.contains { facts.cached[$0] == true }
    }

    /// A bare torrent: an info hash with no sign that a debrid service is serving it.
    static func isP2P(_ offer: StreamOffer, _ facts: ParsedStreamFacts) -> Bool {
        guard offer.infoHash != nil else { return false }
        if facts.cached.values.contains(true) { return false }
        let text = haystack(offer)
        return !debridTag.test(text) && !cached.test(text)
    }
}
