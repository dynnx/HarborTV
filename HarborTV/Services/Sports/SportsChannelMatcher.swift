import Foundation

/// A Live TV channel offered for matching. The Live TV layer builds these from its playlists.
struct SportsChannelCandidate: Identifiable, Sendable {
    /// One programme from the channel's TV guide.
    struct Programme: Sendable {
        var title: String
        var start: Date
        var end: Date
    }
    var id: String
    var name: String
    var group: String = ""
    var logo: URL?
    /// ISO country code (or a bloc such as "ARABIC") when the playlist says where the channel is from.
    var regionCode: String?
    var regionName: String = ""
    var programmes: [Programme] = []
    /// Stream address and request headers, used when the Live TV layer does not take over playback itself.
    var streamURL: URL?
    var headers: [String: String] = [:]
}

struct SportsChannelMatch: Identifiable, Sendable {
    enum Tier: String, Sendable { case exact, likely, possible }
    enum ReasonKind: String, Sendable { case attached, team, league, listing, network, region, event }
    struct Reason: Hashable, Sendable {
        var kind: ReasonKind
        var label: String
    }
    var channel: SportsChannelCandidate
    /// Channel name without country prefix and quality tags.
    var label: String
    var score: Int
    var confidence: Double
    var tier: Tier
    var reasons: [Reason]
    var id: String { channel.id }

    /// "TV guide matchup · ESPN · US"
    var explanation: String {
        var seen = Set<String>()
        return reasons.map(\.label).filter { !$0.isEmpty && seen.insert($0).inserted }.prefix(3).joined(separator: " · ")
    }
}

/// Channels prepared once for matching (only sports-looking channels are kept).
struct SportsChannelIndex: Sendable {
    struct Prepared: Sendable {
        var channel: SportsChannelCandidate
        var label: String
        var norm: String
        var pad: String
        var brand: String
        var tokens: Set<String>
        var groupPad: String
        var region: String?
        var regionLabel: String
        var networks: [String]
        var number: Int?
    }
    var channels: [Prepared] = []
    var scanned = 0
}

/// Finds the Live TV channels most likely to carry a game: team names, league names, known sports networks,
/// the feed's broadcast listings, TV guide titles and region all add evidence (port of upstream's iptv-match.ts).
enum SportsChannelMatcher {
    private static let wTeamBoth = 60, wTeamOne = 26, wTeamWeak = 16
    private static let wLeague = 34, wLeagueGroup = 12
    private static let wNetLeague = 30, wNetGroup = 14, wNetAny = 6, wNetRegion = 6
    private static let wListingExact = 34, wListingNumber = 26, wListingBrand = 14, pListingNumber = 16
    private static let wRegion = 5
    private static let saturation = 92.0
    private static let floor = 20
    private static let labelMax = 24

    private static let sporty = SportsPattern(
        "sport|deporte|calcio|futbol|football|soccer|tennis|golf|racing|fight|boxing|cricket|rugby|hockey|basket|baseball|bein|espn|dazn|\\bnba\\b|\\bnfl\\b|\\bmlb\\b|\\bnhl\\b|\\bufc\\b|\\bppv\\b|\\bevent|رياض|دوري|مباراه|كوره|كاس|بي ان")
    private static let junk = SportsPattern("\\b24 ?7\\b|\\bs\\d{1,3} ?e\\d{1,3}\\b|\\bradio\\b|\\bvod\\b|\\bseries\\b|\\bmovies?\\b")
    private static let quality = SportsPattern(
        "\\b(?:fhd|uhd|hevc|h ?26[45]|10 ?bit|1080[pi]?|720[pi]?|576[pi]?|480[pi]?|4k|hd|sd|raw|alt|alternate|backup|vip|multi|feed|source|mono|stereo|dual)\\b")
    private static let rawQuality = SportsPattern(
        "\\b(?:FHD|UHD|HEVC|H\\.?26[45]|1080[pi]?|720[pi]?|576[pi]?|480[pi]?|4K|HD|SD|RAW|VIP|MULTI|BACKUP)\\b", caseInsensitive: true)
    private static let flagPrefix = SportsPattern("^(?:[\u{1F1E6}-\u{1F1FF}]{2}\\s*)+")
    private static let bracketPrefix = SportsPattern("^\\s*[\\[({]\\s*(\\p{L}{2,9})\\s*[\\])}]\\s*")
    private static let separatorPrefix = SportsPattern("^\\s*(\\p{L}{2,9})\\s*[:|>\\-\u{2022}\u{25b6}\u{00bb}\u{2013}\u{2014}]+\\s*")
    private static let labelSeparators = SportsPattern("[|_\u{2013}\u{2014}]+")
    private static let nonAlnum = SportsPattern("[^\\p{L}\\p{N}]+")
    private static let deglue = SportsPattern("\\b(\\p{L}{3,})(\\d{1,2})\\b")
    private static let spaces = SportsPattern("\\s+")
    private static let digits = SportsPattern("\\d+")
    private static let versus = SportsPattern("\\b(?:vs?\\.?|versus)\\s", caseInsensitive: true)
    private static let gluedNumber = SportsPattern("^\\p{L}{2,}(\\d{1,2})$")

    // MARK: Text

    static func hasArabic(_ s: String) -> Bool {
        s.unicodeScalars.contains { (0x0600...0x06FF).contains($0.value) || (0x0750...0x077F).contains($0.value) }
    }

    static func normalizeArabic(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in s.precomposedStringWithCompatibilityMapping.unicodeScalars {
            switch scalar.value {
            case 0x200B...0x200F, 0x202A...0x202E, 0x2066...0x2069, 0xFEFF, 0x0640: continue   // invisible marks, tatweel
            case 0x064B...0x065F, 0x0670: continue                                               // harakat
            case 0x0623, 0x0625, 0x0622, 0x0671: out.append("ا")
            case 0x0629: out.append("ه")
            case 0x0649: out.append("ي")
            case 0x0624: out.append("و")
            case 0x0626: out.append("ي")
            case 0x0660...0x0669: out.append(Unicode.Scalar(UInt8(48 + scalar.value - 0x0660)))
            case 0x06F0...0x06F9: out.append(Unicode.Scalar(UInt8(48 + scalar.value - 0x06F0)))
            default: out.append(scalar)
            }
        }
        return spaces.replacing(String(out), with: " ").lowercased().trimmingCharacters(in: .whitespaces)
    }

    /// The country a short playlist prefix names ("UK", "🇫🇷", "USA"), as an ISO code.
    static func regionCode(forPrefix raw: String) -> String? {
        let scalars = Array(raw.unicodeScalars.filter { (0x1F1E6...0x1F1FF).contains($0.value) }.prefix(2))
        if scalars.count == 2 {
            return String(String.UnicodeScalarView(scalars.compactMap { Unicode.Scalar($0.value - 0x1F1E6 + 65) }))
        }
        let token = raw.trimmingCharacters(in: .whitespaces).uppercased()
        if let alias = ["UK": "GB", "USA": "US", "ENG": "GB", "GER": "DE", "ESP": "ES", "FRA": "FR", "ITA": "IT", "POR": "PT",
                        "NED": "NL", "KSA": "SA", "UAE": "AE", "BRA": "BR", "MEX": "MX", "ARG": "AR", "TUR": "TR", "CAN": "CA",
                        "AUS": "AU", "IND": "IN"][token] { return alias }
        // "AR" on a playlist means Arabic far more often than Argentina.
        if token == "AR" || token == "ARA" || token == "ARAB" || token == "ARABIC" { return "ARABIC" }
        if token.count == 2, Locale.Region.isoRegions.contains(where: { $0.identifier == token }) { return token }
        return nil
    }

    private static func stripPrefix(_ name: String) -> (region: String?, rest: String) {
        var rest = name.trimmingCharacters(in: .whitespaces)
        var region: String?
        if let flags = flagPrefix.groups(name)?[0] {
            rest = String(name.dropFirst(flags.count)).trimmingCharacters(in: .whitespaces)
            region = regionCode(forPrefix: flags)
        }
        for _ in 0..<2 {
            guard let m = bracketPrefix.groups(rest) ?? separatorPrefix.groups(rest), let whole = m[0], m.count > 1, let word = m[1] else { break }
            let country = regionCode(forPrefix: word)
            if country == nil, !SportsNetworks.neutralPrefixes.contains(word.lowercased()) { break }
            let next = String(rest.dropFirst(whole.count)).trimmingCharacters(in: .whitespaces)
            if next.isEmpty { break }
            if let country { region = region ?? country }
            rest = next
        }
        return (region, rest)
    }

    /// Lower-cased, accent-free channel name without country prefix or quality tags: "sky sports f1".
    static func normalize(_ name: String) -> String {
        let rest = stripPrefix(name).rest
        var s = hasArabic(rest) ? normalizeArabic(rest) : rest
        s = s.lowercased().decomposedStringWithCompatibilityMapping
        s = String(String.UnicodeScalarView(s.unicodeScalars.filter { !(0x0300...0x036F).contains($0.value) }))
        s = nonAlnum.replacing(s, with: " ")
        s = deglue.replacing(s, with: "$1 $2")
        s = quality.replacing(s, with: " ")
        return spaces.replacing(s, with: " ").trimmingCharacters(in: .whitespaces)
    }

    /// A short display name for a channel chip.
    static func chipLabel(_ name: String) -> String {
        let rest = stripPrefix(name).rest
        var cleaned = rawQuality.replacing(rest, with: " ")
        cleaned = labelSeparators.replacing(cleaned, with: " ")
        // A quality tag taken out of "(1080p)" leaves empty brackets behind.
        cleaned = cleaned.replacingOccurrences(of: "[(\\[]\\s*[)\\]]", with: " ", options: .regularExpression)
        cleaned = spaces.replacing(cleaned, with: " ").trimmingCharacters(in: .whitespaces)
        let out = cleaned.isEmpty ? name.trimmingCharacters(in: .whitespaces) : cleaned
        if out.count <= labelMax { return out }
        let cut = String(out.prefix(labelMax))
        if let space = cut.lastIndex(of: " "), cut.distance(from: cut.startIndex, to: space) >= 12 {
            return cut[..<space].trimmingCharacters(in: .whitespaces) + "…"
        }
        return cut.trimmingCharacters(in: .whitespaces) + "…"
    }

    private static func compact(_ norm: String) -> String { nonAlnum.replacing(norm, with: "") }

    private static func number(in norm: String) -> Int? {
        for part in norm.split(separator: " ").reversed() {
            if part.count <= 2, let n = Int(part), part.allSatisfy(\.isNumber) { return n }
            if let glued = gluedNumber.groups(String(part)), glued.count > 1, let n = glued[1].flatMap({ Int($0) }) { return n }
        }
        return nil
    }

    // MARK: Index

    static func index(_ channels: [SportsChannelCandidate]) -> SportsChannelIndex {
        var out: [SportsChannelIndex.Prepared] = []
        for channel in channels where !channel.name.isEmpty {
            let (prefixRegion, rest) = stripPrefix(channel.name)
            let norm = normalize(channel.name)
            if norm.count < 2 || junk.test(norm) { continue }
            let networks = SportsNetworks.all.filter { $0.pattern.test(norm) }.map(\.id)
            let groupNorm = hasArabic(channel.group) ? normalizeArabic(channel.group) : channel.group.lowercased()
            let groupPad = " \(groupNorm) "
            let isSporty = !networks.isEmpty || sporty.test(norm) || sporty.test(groupPad) || sporty.test(channel.name.lowercased())
            if !isSporty, !versus.test(channel.name) { continue }
            let squeezed = compact(norm)
            out.append(SportsChannelIndex.Prepared(
                channel: channel, label: chipLabel(rest.isEmpty ? channel.name : rest), norm: norm, pad: " \(norm) ",
                brand: digits.replacing(squeezed, with: ""),
                tokens: Set(norm.split(separator: " ").map(String.init)),
                groupPad: groupPad, region: channel.regionCode ?? prefixRegion,
                regionLabel: channel.regionName.isEmpty ? (channel.regionCode ?? prefixRegion ?? "") : channel.regionName,
                networks: networks, number: number(in: norm)))
        }
        return SportsChannelIndex(channels: out, scanned: channels.count)
    }

    // MARK: Game profile

    static func leagueKeywords(_ tag: String) -> [String] {
        var out: [String] = []
        func push(_ raw: String?) {
            guard let raw, !raw.isEmpty else { return }
            let s = normalize(raw)
            if (s.count >= 3 || s.contains(where: \.isNumber)), !out.contains(s) { out.append(s) }
        }
        if let def = SportsLeagueCatalog.league(tag: tag) {
            push(def.name)
            push(def.key)
        }
        push(tag)
        for alias in (SportsNetworks.leagueAliases[tag] ?? "").split(separator: "|") { push(String(alias)) }
        return out
    }

    private static func region(for league: SportsLeague?) -> String? {
        guard let league else { return nil }
        let parts = league.path.split(separator: "/")
        let segment = parts.count > 1 ? String(parts[1]) : ""
        let head = segment.split(separator: ".").first.map(String.init) ?? ""
        return SportsNetworks.pathRegion[head] ?? SportsNetworks.pathRegion[segment]
    }

    private static func regionStrength(_ a: String?, _ b: String?) -> Int {
        guard let a, let b else { return 0 }
        if a == b { return 2 }
        let ba = SportsNetworks.bloc[a] ?? a, bb = SportsNetworks.bloc[b] ?? b
        return ba == b || a == bb || ba == bb ? 1 : 0
    }

    private struct TeamProfile {
        var name: String
        var phrase: String
        var words: [String]
        var abbr: String?
    }

    private static func profile(_ side: SportsSide) -> TeamProfile {
        let phrase = normalize(side.name)
        let words = phrase.split(separator: " ").map(String.init).filter { $0.count >= 4 && !SportsNetworks.teamStopWords.contains($0) }
        return TeamProfile(name: side.name.isEmpty ? side.abbr : side.name, phrase: phrase, words: words,
                           abbr: side.abbr.count >= 3 ? side.abbr.lowercased() : nil)
    }

    private struct Listing {
        var name: String
        var norm: String
        var brand: String
        var number: Int?
    }

    // MARK: Scoring

    private static func scoreTeams(_ p: SportsChannelIndex.Prepared, _ teams: [TeamProfile], _ reasons: inout [SportsChannelMatch.Reason]) -> Int {
        var hits = 0, weak = 0
        for team in teams {
            if team.phrase.count >= 4, p.pad.contains(" \(team.phrase) ") {
                hits += 1
                reasons.append(.init(kind: .team, label: team.name))
                continue
            }
            let matched = team.words.filter { p.tokens.contains($0) }
            let strong = matched.count >= 2 || (matched.count == 1 && matched[0].count >= 5 && !SportsNetworks.commonTeamWords.contains(matched[0]))
            if strong {
                hits += 1
                reasons.append(.init(kind: .team, label: team.name))
            } else if let abbr = team.abbr, p.tokens.contains(abbr) {
                weak += 1
            }
        }
        return hits >= 2 ? wTeamBoth : (hits == 1 ? wTeamOne : (weak >= 2 ? wTeamWeak : 0))
    }

    private static func scoreNetworks(_ p: SportsChannelIndex.Prepared, tag: String, group: String, leagueRegion: String?,
                                      _ reasons: inout [SportsChannelMatch.Reason]) -> Int {
        var best = 0, bestBase = 0, bestLabel = ""
        for id in p.networks {
            guard let n = SportsNetworks.byID[id] else { continue }
            let base = n.leagues.contains(tag) ? wNetLeague : (!group.isEmpty && n.groups.contains(group) ? wNetGroup : wNetAny)
            let total = base + regionStrength(n.region, leagueRegion) * wNetRegion
            if total > best { best = total; bestBase = base; bestLabel = n.label }
        }
        if bestBase >= wNetGroup { reasons.append(.init(kind: .network, label: bestLabel)) }
        return best
    }

    private static func scoreListings(_ p: SportsChannelIndex.Prepared, _ listings: [Listing], _ reasons: inout [SportsChannelMatch.Reason]) -> Int {
        for listing in listings {
            if p.pad.contains(" \(listing.norm) ") {
                reasons.append(.init(kind: .listing, label: "Listed on \(listing.name)"))
                return wListingExact
            }
            let brandHit = listing.brand.count >= 4 && p.brand.count >= 4 && (listing.brand.hasPrefix(p.brand) || p.brand.hasPrefix(listing.brand))
            if !brandHit { continue }
            guard let a = listing.number, let b = p.number else { return wListingBrand }
            if a != b { return -pListingNumber }
            reasons.append(.init(kind: .listing, label: "Listed on \(listing.name)"))
            return wListingNumber
        }
        return 0
    }

    private static func specificity(_ match: SportsChannelMatch) -> Int {
        if match.reasons.contains(where: { $0.kind == .event && $0.label == "TV guide matchup" }) { return 3 }
        if match.reasons.contains(where: { $0.kind == .event && $0.label == "Event matchup" }) { return 2 }
        return match.reasons.contains { $0.kind == .event } ? 1 : 0
    }

    /// The best channels for `game`, most specific evidence first.
    static func matches(for game: SportsGame, in index: SportsChannelIndex, limit: Int = 8) -> [SportsChannelMatch] {
        let def = game.leagueDef
        let keywords = leagueKeywords(game.league)
        let leagueLabel = def?.name ?? game.league
        let leagueRegion = region(for: def)
        let group = def?.group ?? ""
        let teams = [profile(game.home), profile(game.away)]
        let listings: [Listing] = game.broadcasts.compactMap { raw in
            let norm = normalize(raw)
            guard norm.count >= 2 else { return nil }
            return Listing(name: raw.trimmingCharacters(in: .whitespaces), norm: norm, brand: digits.replacing(compact(norm), with: ""), number: number(in: norm))
        }
        let evidence = SportsEventEvidence(game: game)
        var out: [SportsChannelMatch] = []

        for p in index.channels {
            var guideTitle: String?
            if let start = game.start {
                guideTitle = p.channel.programmes.first { programme in
                    guard programme.start <= start + 30 * 60, programme.end > start else { return false }
                    let e = evidence.check(programme.title)
                    return !e.conflict && (e.both || e.numberMatch)
                }?.title
            }
            let event = evidence.check(guideTitle ?? p.channel.name)
            if event.conflict { continue }

            var reasons: [SportsChannelMatch.Reason] = []
            var score = scoreTeams(p, teams, &reasons) + event.score
            if event.both || event.numberMatch {
                reasons.append(.init(kind: .event, label: guideTitle != nil ? "TV guide matchup" : (event.both ? "Event matchup" : "Event number")))
            }
            for keyword in keywords {
                if p.pad.contains(" \(keyword) ") {
                    score += wLeague
                    reasons.append(.init(kind: .league, label: leagueLabel))
                    break
                }
                if p.groupPad.contains(" \(keyword) ") {
                    score += wLeagueGroup
                    reasons.append(.init(kind: .league, label: leagueLabel))
                    break
                }
            }
            score += scoreNetworks(p, tag: game.league, group: group, leagueRegion: leagueRegion, &reasons)
            score += scoreListings(p, listings, &reasons)
            let fit = regionStrength(p.region, leagueRegion)
            if fit > 0 {
                score += fit * wRegion
                if !p.regionLabel.isEmpty { reasons.append(.init(kind: .region, label: p.regionLabel)) }
            }
            if score < floor { continue }
            let confidence = max(0, min(1, Double(score) / saturation))
            let capped = min(confidence, 0.84)
            let tier: SportsChannelMatch.Tier = event.both || event.numberMatch ? .exact : (capped >= 0.5 ? .likely : .possible)
            out.append(SportsChannelMatch(channel: p.channel, label: p.label, score: score,
                                          confidence: (confidence * 100).rounded() / 100, tier: tier, reasons: reasons))
        }
        out.sort { a, b in
            let sa = specificity(a), sb = specificity(b)
            if sa != sb { return sa > sb }
            if a.score != b.score { return a.score > b.score }
            return a.label.localizedCompare(b.label) == .orderedAscending
        }
        return Array(out.prefix(limit))
    }
}

/// Matches a title (channel name, guide entry, addon listing) to a game's identity, independent of how popular the
/// network is. A lone city or surname never establishes a fixture; replays and other dates are conflicts.
struct SportsEventEvidence: Sendable {
    struct Result: Sendable {
        var both: Bool
        var numberMatch: Bool
        var conflict: Bool
        var score: Int
    }

    private let sides: [[String]]
    private let titlePair: [String]
    private let eventNumber: String?
    private let eventDay: Date?

    private static let skipped: Set<String> = ["jr", "sr", "ii", "iii", "vs", "v", "fc", "cf", "sc", "the"]
    private static let common: Set<String> = ["united", "city", "club", "sporting", "athletic", "state", "university"]
    private static let nonAlnum = SportsPattern("[^\\p{L}\\p{N}]+")
    private static let versusSplit = SportsPattern("\\b(?:vs?\\.?|versus)\\s+", caseInsensitive: true)
    private static let ufcNumber = SportsPattern("\\bufc\\s*(\\d{3,4})\\b", caseInsensitive: true)
    private static let datePattern = SportsPattern("\\b(20\\d{2})[-/.](\\d{2})[-/.](\\d{2})\\b")
    private static let replay = SportsPattern("\\b(?:ended|replay|rerun|highlights|classic)\\b", caseInsensitive: true)

    static func normalize(_ value: String) -> String {
        let folded = value.lowercased().decomposedStringWithCompatibilityMapping
        let stripped = String(String.UnicodeScalarView(folded.unicodeScalars.filter { ![.nonspacingMark, .spacingMark, .enclosingMark].contains($0.properties.generalCategory) }))
        return nonAlnum.replacing(stripped, with: " ").trimmingCharacters(in: .whitespaces)
    }

    private static func words(_ value: String) -> [String] {
        normalize(value).split(separator: " ").map(String.init).filter { !skipped.contains($0) }
    }

    private static func hasPhrase(_ haystack: String, _ needle: String) -> Bool {
        needle.count >= 3 && " \(haystack) ".contains(" \(needle) ")
    }

    private static func utcDay(_ date: Date) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.startOfDay(for: date)
    }

    init(game: SportsGame) {
        let title = game.context?.name ?? ""
        let ns = title as NSString
        let separators = Self.versusSplit.regex.matches(in: title, range: NSRange(location: 0, length: ns.length))
        if separators.count == 1 {
            let left = ns.substring(to: separators[0].range.location)
            let right = ns.substring(from: separators[0].range.location + separators[0].range.length)
            let isNumber: (String) -> Bool = { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
            let a = Self.words(left.split(separator: ":").last.map(String.init) ?? "").filter { !isNumber($0) }.last
            let b = Self.words(right).filter { !isNumber($0) }.last
            titlePair = a != nil && b != nil ? [a!, b!] : []
        } else {
            titlePair = []
        }
        sides = [game.home, game.away].map { Self.words($0.name) }
        eventNumber = Self.ufcNumber.groups(title)?[1]
        eventDay = game.start.map(Self.utcDay)
    }

    func check(_ channelName: String) -> Result {
        let channel = Self.normalize(channelName)
        let hits: [Bool] = sides.indices.map { index in
            let tokens = sides[index]
            if Self.hasPhrase(channel, tokens.joined(separator: " ")) { return true }
            guard let last = tokens.last, !Self.common.contains(last), last != sides[1 - index].last else { return false }
            return Self.hasPhrase(channel, last)
        }
        let pairHit = titlePair.count == 2 && titlePair.allSatisfy { Self.hasPhrase(channel, $0) }
        let both = pairHit || hits.allSatisfy { $0 }
        let channelNumber = Self.ufcNumber.groups(channelName)?[1]
        let numberMatch = eventNumber != nil && eventNumber == channelNumber
        let numberConflict = eventNumber != nil && channelNumber != nil && eventNumber != channelNumber
        var dateConflict = false
        if let eventDay, let m = Self.datePattern.groups(channelName), m.count == 4,
           let y = m[1].flatMap({ Int($0) }), let mo = m[2].flatMap({ Int($0) }), let d = m[3].flatMap({ Int($0) }) {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "UTC")!
            if let day = calendar.date(from: DateComponents(year: y, month: mo, day: d)) {
                dateConflict = abs(day.timeIntervalSince(eventDay)) > 86400
            }
        }
        return Result(both: both, numberMatch: numberMatch,
                      conflict: numberConflict || dateConflict || Self.replay.test(channelName),
                      score: both ? 120 : (numberMatch ? 95 : 0))
    }
}
