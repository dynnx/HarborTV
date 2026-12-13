import Foundation

struct StreamScoreOptions: Sendable {
    var activeDebrids: [DebridService] = []
    /// Language names as the parser reports them ("English").
    var preferredLanguages: [String] = []
    var releaseDate: Date?
    var isSeries = false
    var runtimeMinutes: Int?
    /// Keep each addon's own order instead of sorting by score.
    var respectAddonOrder = false
    /// Normalised release group of the previous episode's stream, for continuity.
    var preferredReleaseGroup: String?
    var bandwidthMbps: Double?
    /// Manifest id of the addon whose catalog listed the title.
    var preferAddonID: String?
    var now = Date()
}

struct StreamCorpusStats: Sendable {
    var trustedTrackedCount = 0
    var theaterCaptureFraction = 0.0
    var webishFraction = 0.0
}

/// Stage three: a weighted score with the reasons recorded. A port of harbor-core's `scoring.rs`.
enum StreamScoring {
    private static let trackingMinSeeders = 30
    private static let shortFreshDays = 30.0
    private static let theaterWindowDays = 150.0
    private static let addonPriorityMax = 12.0
    private static let addonPriorityStep = 4.0
    private static let lossyTrustedGroups: Set<String> = ["YTS", "YIFY", "YTSAG", "YTS-AG"]
    private static let camMarker = StreamRx.i(#"\b(?:cam|hdcam|hd[\s._-]?cam|tsrip|telesync|hdts|hd[\s._-]?ts|telecine|hd[\s._-]?tc|hc[\s._-]?hdrip|hc[\s._-]?cam|new[\s._-]?cam|cleancam|hqcam)\b"#)
    private static let easynews = StreamRx.i(#"easynews"#)
    private static let trustedAddon = StreamRx.i(#"mediafusion|comet|easynews|torrentio"#)
    private static let strongAddon = StreamRx.i(#"mediafusion|comet"#)

    static let trustedGroups: Set<String> = [
        "FRDS", "FRAMESTOR", "FORM", "EVO", "RARBG", "ETHEL", "FLUX", "QXR", "MEGUSTA", "ION10", "PSA", "AMIABLE", "GALAXYRG",
        "WEBDV", "RZEROX", "SIC", "TGX", "NTB", "NTG", "TEPES", "GECKOS", "SUCCESSFULCRAB", "SUBSPLEASE", "ERAI", "ERAIRAWS",
        "JUDAS", "ASW", "EMBER", "ANE", "CLEO", "BEATRICERAWS", "AKIHITO", "VODES", "NANDESUKA", "SMOL", "TENRAISENSEI", "GST",
        "ANIMEKAIZOKU", "REINFORCE", "RAWS", "OZR", "PURGATORY", "SHK", "KOTUWA", "KIRION", "COMMIE", "DAMEDESUYO", "MTBB",
        "GJM", "SOFCJ",
    ]

    private static func isWebish(_ s: StreamSourceKind) -> Bool { s == .webDL || s == .webRip || s == .bluRay || s == .bdRip }
    private static func cachedOnActive(_ facts: ParsedStreamFacts, _ active: [DebridService]) -> Bool {
        active.contains { facts.cached[$0] == true }
    }
    private static func daysSince(_ date: Date?, _ now: Date) -> Double? {
        date.map { now.timeIntervalSince($0) / 86_400 }
    }

    static func corpusStats(_ candidates: [StreamCandidate], _ options: StreamScoreOptions) -> StreamCorpusStats {
        let tracked = candidates.filter {
            cachedOnActive($0.facts, options.activeDebrids) || $0.offer.url != nil || ($0.facts.seeders ?? 0) >= trackingMinSeeders
        }
        let total = Double(max(tracked.count, 1))
        return StreamCorpusStats(
            trustedTrackedCount: tracked.count,
            theaterCaptureFraction: Double(tracked.filter { $0.facts.source.isTheater }.count) / total,
            webishFraction: Double(tracked.filter { isWebish($0.facts.source) }.count) / total)
    }

    static func tier(_ s: ParsedStreamFacts) -> StreamTier {
        if s.source.isTheater || s.source == .scr { return .rough }
        switch s.resolution {
        case .uhd: return s.hdr?.isDolbyVision == true ? .uhdDV : s.hdr != nil ? .uhdHDR : .uhd
        case .p1080: return s.hdr != nil ? .p1080HDR : .p1080
        case .p720: return .p720
        default: return .sd
        }
    }

    static func score(_ c: StreamCandidate, _ o: StreamScoreOptions, _ corpus: StreamCorpusStats) -> (score: Double, reasons: [StreamScoreReason]) {
        let s = c.facts
        let offer = c.offer
        var reasons: [StreamScoreReason] = []
        var score = 0.0
        func add(_ signal: String, _ delta: Double) {
            score += delta
            reasons.append(StreamScoreReason(signal: signal, delta: delta))
        }

        let cached = cachedOnActive(s, o.activeDebrids)
        let isEasynews = easynews.test(c.addon.name) || easynews.test(s.parsedTitle)
        if cached || isEasynews { add(cached ? "cached" : "easynews-direct", 60) }
        else if offer.url != nil { add("direct url", 25) }

        switch s.resolution {
        case .uhd: add("4K", 25)
        case .p1080: add("1080p", 20)
        case .p720: add("720p", 8)
        case .p480: add("480p", 2)
        case .sd: break
        }
        if let hdr = s.hdr { add(hdr.rawValue, hdr.isDolbyVision ? 6 : 5) }
        if s.videoCodec == .hevc { add("HEVC", 1) }
        if s.videoCodec == .av1 { add("AV1", 1) }
        switch s.audio.codec {
        case .atmos: add("Atmos", 3)
        case .trueHD: add("TrueHD", 2)
        case .dtsHDMA: add("DTS-HD MA", 2)
        case .ddPlus: add("DD+", 1)
        default: break
        }
        if s.audio.channels >= 6 { add("\(s.audio.channels).0 channels", 2) }

        if !cached, let seeders = s.seeders {
            let delta = min(seeders / 10, 10)
            if delta > 0 { add("seeders=\(seeders)", Double(delta)) }
            else if offer.url == nil && offer.infoHash != nil && seeders == 0 { add("zero-seeders-stale-meta", -20) }
        }
        if offer.infoHash != nil && s.seeders == 0 && !cached { add("zero-seeders-soft", -8) }

        if let releaseDate = o.releaseDate, let streamYear = s.year {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
            let expectedYear = calendar.component(.year, from: releaseDate)
            let diff = abs(streamYear - expectedYear)
            if diff != 0 {
                let recent = abs(o.now.timeIntervalSince(releaseDate) / 86_400) < 365
                let suffix = recent ? "-recent" : ""
                if diff == 1 { add("year-off-by-1:\(streamYear)vs\(expectedYear)\(suffix)", recent ? -75 : -18) }
                else { add("year-mismatch:\(streamYear)vs\(expectedYear)\(suffix)", recent ? -150 : -70) }
            }
        }

        if let group = s.releaseGroupNormalized {
            if trustedGroups.contains(group) { add("group:\(group)", 2) }
            if group == o.preferredReleaseGroup { add("prev-episode-group:\(group)", 8) }
        }
        if s.remux { add("REMUX", 3) }
        switch s.source {
        case .cam: add("CAM penalty", -80)
        case .ts, .hdts: add("Telesync penalty", -60)
        case .tc: add("Telecine penalty", -50)
        case .scr: add("Screener penalty", -40)
        default: break
        }
        if s.proper || s.repackIteration > 0 {
            let base = s.repackIteration == 0 ? 1 : s.repackIteration
            add(s.proper ? "PROPER" : "REPACK\(s.repackIteration)", Double(min(2, base)))
        }

        if !o.preferredLanguages.isEmpty {
            if s.languages.isEmpty {
                add("language-unknown", -3)
            } else {
                let matched = s.languages.contains { language in
                    let l = language.lowercased()
                    return o.preferredLanguages.contains { l == $0.lowercased() || l.hasPrefix($0.lowercased()) }
                }
                if matched { add("preferred-language", 12) }
                else if s.languages.contains("Multi") { add("multi-language", 4) }
                else { add("language-mismatch", -14) }
            }
        }
        if s.scamScore > 0 { add("scam-penalty", -Double(s.scamScore)) }
        if offer.url != nil && !cached { add("prelinked-url", 4) }
        if let preferred = o.preferAddonID, c.addon.id == preferred { add("origin-addon", 250) }
        if strongAddon.test(c.addon.name) { add("strong-addon", 8) }
        else if trustedAddon.test(c.addon.name) { add("trusted-addon", 4) }
        let priorityBoost = max(addonPriorityMax - Double(c.addon.priority) * addonPriorityStep, 0)
        if priorityBoost > 0 { add("addon-priority-\(c.addon.priority)", priorityBoost) }

        let playability = playabilityPenalty(s)
        if playability < 0 { add("webview2-unfriendly", playability) }
        let bitrate = bitratePenalty(s, o, cached: cached)
        if bitrate.delta < 0 { add(bitrate.signal, bitrate.delta) }

        let expectedMinimum = o.runtimeMinutes.flatMap { expectedMinimumBytes(s.resolution, runtime: $0) }
        let hasValidSize = { () -> Bool in
            guard let size = s.size, let minimum = expectedMinimum else { return false }
            return Double(size) >= minimum
        }()
        let mislabel = sizeMislabelPenalty(s, expectedMinimum)
        if mislabel < 0 { add("size-mismatch", mislabel) }
        let desync = camInFilenamePenalty(s, offer)
        if desync < 0 { add("title-says-hires-filename-says-cam", desync) }
        let undersized = undersizedNewRelease(s, o)
        if undersized.delta < 0 { add(undersized.signal, undersized.delta) }
        let tiny = impossiblySmallMovie(s, o)
        if tiny.delta < 0 { add(tiny.signal, tiny.delta) }
        let recency = freshTheatrical(s, o, hasValidSize: hasValidSize, corpus: corpus)
        if recency.delta != 0 { add(recency.signal, recency.delta) }
        return (score, reasons)
    }

    // harbor-core applies this to every shell; the amounts are small enough to act only as a tie-breaker.
    private static func playabilityPenalty(_ s: ParsedStreamFacts) -> Double {
        var penalty = 0.0
        if s.audio.codec == .dts || s.audio.codec == .dtsHDMA { penalty -= 6 }
        if s.audio.codec == .trueHD { penalty -= 4 }
        if s.container == .mkv && (s.audio.codec == .dts || s.audio.codec == .trueHD) { penalty -= 3 }
        if s.container == .avi || s.container == .wmv { penalty -= 8 }
        if s.videoCodec == .av1 { penalty -= 2 }
        return penalty
    }

    private static func camInFilenamePenalty(_ s: ParsedStreamFacts, _ offer: StreamOffer) -> Double {
        if s.source.isTheater || !(s.resolution == .p1080 || s.resolution == .uhd) { return 0 }
        let haystack = [offer.name, offer.title, offer.behaviorHints?.filename, offer.description].compactMap { $0 }.joined(separator: " \n ")
        guard camMarker.test(haystack) else { return 0 }
        return s.resolution == .uhd ? -200 : -100
    }

    private static func expectedMinimumBytes(_ resolution: StreamResolution, runtime: Int) -> Double? {
        guard runtime > 0 else { return nil }
        let megabytesPerMinute: Double
        switch resolution {
        case .uhd: megabytesPerMinute = 60
        case .p1080: megabytesPerMinute = 18
        case .p720: megabytesPerMinute = 8
        case .p480: megabytesPerMinute = 3
        case .sd: megabytesPerMinute = 2
        }
        return megabytesPerMinute * Double(runtime) * 1_048_576
    }

    private static func sizeMislabelPenalty(_ s: ParsedStreamFacts, _ expectedMinimum: Double?) -> Double {
        guard let size = s.size, size > 0, let expected = expectedMinimum, !s.source.isTheater else { return 0 }
        if let group = s.releaseGroupNormalized, lossyTrustedGroups.contains(group.uppercased()) { return 0 }
        let ratio = Double(size) / expected
        if ratio >= 1 { return 0 }
        return ratio < 0.25 ? -120 : ratio < 0.5 ? -60 : ratio < 0.75 ? -20 : 0
    }

    private static func oneDecimal(_ value: Double) -> String { String(format: "%.1f", (value * 10).rounded() / 10) }

    private static func undersizedNewRelease(_ s: ParsedStreamFacts, _ o: StreamScoreOptions) -> StreamScoreReason {
        let none = StreamScoreReason(signal: "undersized-ok", delta: 0)
        guard !o.isSeries, let days = daysSince(o.releaseDate, o.now), let size = s.size, days < 90, !s.source.isTheater else { return none }
        let gigabytes = Double(size) / 1_073_741_824
        if s.resolution == .uhd && gigabytes < 6 { return StreamScoreReason(signal: "4k-undersized-\(oneDecimal(gigabytes))gb", delta: -250) }
        if s.resolution == .p1080 && gigabytes < 1.5 { return StreamScoreReason(signal: "1080p-undersized-\(oneDecimal(gigabytes))gb", delta: -200) }
        if s.resolution == .p720 && gigabytes < 0.6 { return StreamScoreReason(signal: "720p-undersized-\(oneDecimal(gigabytes))gb", delta: -80) }
        return none
    }

    private static func bitratePenalty(_ s: ParsedStreamFacts, _ o: StreamScoreOptions, cached: Bool) -> StreamScoreReason {
        let none = StreamScoreReason(signal: "bitrate-ok", delta: 0)
        guard let budget = o.bandwidthMbps, budget > 0 else { return none }
        if let size = s.size, let runtime = o.runtimeMinutes, size > 0, runtime > 0 {
            let required = Double(size) * 8 / (Double(runtime) * 60) / 1_000_000
            if required > budget * 1.1 {
                let severity: Double = required > budget * 1.5 ? -120 : -45
                return StreamScoreReason(signal: "bitrate-exceeds-budget:\(Int(required.rounded()))>\(Int(budget.rounded()))Mbps",
                                         delta: cached ? severity + 10 : severity)
            }
            if required > budget * 0.8 {
                return StreamScoreReason(signal: "bitrate-tight:\(Int(required.rounded()))/\(Int(budget.rounded()))Mbps", delta: -12)
            }
        }
        if s.resolution == .uhd && budget < 25 { return StreamScoreReason(signal: "low-bandwidth-4k", delta: cached ? -30 : -60) }
        if s.resolution == .p1080 && budget < 8 { return StreamScoreReason(signal: "low-bandwidth-1080p", delta: cached ? -20 : -45) }
        return none
    }

    private static func impossiblySmallMovie(_ s: ParsedStreamFacts, _ o: StreamScoreOptions) -> StreamScoreReason {
        let none = StreamScoreReason(signal: "tiny-ok", delta: 0)
        guard !o.isSeries, let size = s.size, let days = daysSince(o.releaseDate, o.now), days < 90, !s.source.isTheater else { return none }
        let megabytes = Double(size) / 1_048_576
        if megabytes < 250 { return StreamScoreReason(signal: "new-release-virus-\(Int(megabytes.rounded()))mb", delta: -250) }
        let floor = max(500, Double(o.runtimeMinutes ?? 0) * 5)
        if megabytes < floor { return StreamScoreReason(signal: "new-release-no-label-\(Int(megabytes.rounded()))mb", delta: -200) }
        return none
    }

    /// While a film is in cinemas a "BluRay" is almost always fake and a cinema recording is the honest offer.
    private static func freshTheatrical(_ s: ParsedStreamFacts, _ o: StreamScoreOptions, hasValidSize: Bool,
                                        corpus: StreamCorpusStats) -> StreamScoreReason {
        func reason(_ signal: String, _ delta: Double) -> StreamScoreReason { StreamScoreReason(signal: signal, delta: delta) }
        guard !o.isSeries, let days = daysSince(o.releaseDate, o.now), days < theaterWindowDays else { return reason("fresh-skip", 0) }
        let remuxOrBluRay = s.source == .bluRay || s.remux
        let claimsHighQuality = s.source == .webDL || s.source == .webRip || remuxOrBluRay
            || s.resolution == .p1080 || s.resolution == .uhd
        let theaterDominated = corpus.trustedTrackedCount >= 4 && corpus.theaterCaptureFraction >= 0.4
            && corpus.theaterCaptureFraction > corpus.webishFraction
        if !theaterDominated && days >= shortFreshDays { return reason("fresh-skip-mature", 0) }
        if s.source.isTheater {
            if theaterDominated {
                let offset: Double = s.source == .cam ? 95 : (s.source == .ts || s.source == .hdts) ? 75 : 65
                return reason("fresh-theater-cinema-window", offset)
            }
            return days < 14 ? reason("fresh-theater-mild-boost", 25) : reason("fresh-theater-neutral", 0)
        }
        if !claimsHighQuality { return reason("fresh-low-quality-noise", 0) }
        if theaterDominated {
            if remuxOrBluRay { return reason("fresh-fake-remux", -200) }
            if days < 0 { return reason("fresh-fake-prerelease", -160) }
            if days < 14 { return reason("fresh-fake-prebluray", -90) }
            return reason("fresh-fake-soft", -45)
        }
        if remuxOrBluRay && days < 14 { return reason("fresh-prebluray-suspect", -55) }
        if days < 0 && !hasValidSize { return reason("fresh-prerelease-soft", -35) }
        return reason("fresh-soft-flag", -10)
    }
}
