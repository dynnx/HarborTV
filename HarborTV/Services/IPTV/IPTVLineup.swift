import Foundation

/// Everything the Live TV screens derive from the loaded playlists: the ordered channel list, groups with counts,
/// network rows, countries and home rails. Built off the main actor in one pass per change and published whole,
/// so views never sort or regex over 100k channels themselves.
struct IPTVLineup: Sendable {
    struct Input: Sendable {
        /// Live channels of each playlist in scope, in playlist order.
        var lists: [[IPTVChannel]]
        var region: String
        /// Language keys from `IPTVGroupRelevance.languageKeys`.
        var languages: [String]
        var hiddenGroups: Set<String>
        var pinnedGroups: [String]
        var selectedCountries: [String]
    }

    /// Live channels minus hidden groups, ordered by group relevance (viewer's country, then languages), playlist order within a group.
    var channels: [IPTVChannel] = []
    /// Visible groups: pinned first, then by relevance. "Uncategorized" closes the list when channels lack a group.
    var groups: [IPTVGroup] = []
    /// Hidden groups with their counts, for an "unhide" list.
    var hiddenGroups: [IPTVGroup] = []
    var topNetworks: [IPTVNetworkRow] = []
    /// Countries with at least four channels, largest first.
    var countries: [IPTVCountry] = []
    /// Theme rows (Sports, News …), per-country rows when countries are selected, then the largest groups.
    var categoryRails: [IPTVRail] = []

    private(set) var indexByID: [String: Int] = [:]
    private(set) var groupMembers: [String: [Int]] = [:]
    /// Best channel of each well-known network, in definition order: floated to the front of the guide.
    private(set) var promoted: [String] = []
    /// Ranking penalty (0 or negative) of the first `scanCap` channels, see `IPTVStore.liveNow`.
    private(set) var junkPenalty: [Int] = []
    private(set) var networkChannelIDs: Set<String> = []

    static let empty = IPTVLineup()
    /// Channels considered by the home ranking, as upstream.
    static let scanCap = 4000
    private static let railLength = 30
    private static let maxRails = 120
    private static let themeCap = 60
    private static let minCountryChannels = 4

    var isEmpty: Bool { channels.isEmpty }

    func index(of channelID: String) -> Int? { indexByID[channelID] }
    func channel(id: String) -> IPTVChannel? { indexByID[id].map { channels[$0] } }

    /// Channels of one group in lineup order. `nil` returns everything.
    func channels(inGroup group: String?) -> [IPTVChannel] {
        guard let group else { return channels }
        return (groupMembers[group] ?? []).map { channels[$0] }
    }

    func junkPenalty(at index: Int) -> Int { index < junkPenalty.count ? junkPenalty[index] : 0 }

    // MARK: Build

    static func build(_ input: Input) -> IPTVLineup {
        var lineup = IPTVLineup()

        // Merge playlists; the same stream listed by two playlists appears once.
        var merged: [IPTVChannel]
        if input.lists.count == 1 { merged = input.lists[0] } else {
            merged = []
            merged.reserveCapacity(input.lists.reduce(0) { $0 + $1.count })
            var seen = Set<String>()
            for list in input.lists { for channel in list where seen.insert(channel.url).inserted { merged.append(channel) } }
        }
        let sorted = IPTVGroupRelevance.sortChannels(merged, region: input.region, languages: input.languages)

        // Counts and visibility per group.
        var counts: [String: Int] = [:]
        var logos: [String: String] = [:]
        var named: [String] = []
        for channel in sorted {
            let name = channel.groupName
            if counts[name] == nil, channel.group != nil { named.append(name) }
            counts[name, default: 0] += 1
            if logos[name] == nil, let logo = channel.logo { logos[name] = logo }
        }
        let shown = input.hiddenGroups.isEmpty ? sorted : sorted.filter { !input.hiddenGroups.contains($0.groupName) }
        lineup.channels = shown
        lineup.indexByID.reserveCapacity(shown.count)
        for (index, channel) in shown.enumerated() {
            lineup.indexByID[channel.id] = index
            lineup.groupMembers[channel.groupName, default: []].append(index)
        }

        // `sorted` is already in relevance order, so first appearance gives the relevance order of groups.
        let pinRank = Dictionary(input.pinnedGroups.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        var ordered = named
        if counts[IPTVChannel.uncategorized] != nil, !named.contains(IPTVChannel.uncategorized) { ordered.append(IPTVChannel.uncategorized) }
        func group(_ name: String) -> IPTVGroup {
            IPTVGroup(name: name, count: counts[name] ?? 0, logo: logos[name], isPinned: pinRank[name] != nil)
        }
        let visible = ordered.filter { !input.hiddenGroups.contains($0) }
        let pinned = visible.filter { pinRank[$0] != nil }.sorted { (pinRank[$0] ?? 0) < (pinRank[$1] ?? 0) }
        lineup.groups = (pinned + visible.filter { pinRank[$0] == nil }).map(group)
        lineup.hiddenGroups = ordered.filter { input.hiddenGroups.contains($0) }.map(group)

        // Networks.
        lineup.topNetworks = IPTVTopNetworks.rows(shown, region: input.region)
        let promoted = IPTVTopNetworks.promoted(shown, region: input.region)
        lineup.promoted = promoted.map(\.id)
        lineup.networkChannelIDs = Set(lineup.promoted)
        lineup.junkPenalty = shown.prefix(scanCap).map { junkPenalty("\($0.name) \($0.group ?? "")") }

        // Countries and rails.
        let (byCountry, countries) = IPTVCountry.index(shown)
        lineup.countries = countries.filter { $0.count >= minCountryChannels }
        lineup.categoryRails = categoryRails(lineup, byCountry: byCountry, pinnedGroups: Set(input.pinnedGroups),
                                             selectedCountries: input.selectedCountries.filter { byCountry[$0] != nil })
        return lineup
    }

    // MARK: Rails

    private static let junkGroup = IPTVRegex(#"\b(xxx|adult|adults|porn|ppv|vip|sex|hardcore|nsfw)\b|18\s*\+|\+\s*18|^[\s#*\-=._|~>]+$"#, caseInsensitive: true)

    private static let themes: [(key: String, title: String, pattern: IPTVRegex)] = [
        ("sports", "Sports", IPTVRegex(#"\b(sports?|espn|bein|sky\s?sport|nfl|nba|mlb|nhl|ufc|wwe|boxing|football|soccer|dazn|fubo|golf|tennis|nascar|motogp|formula)\b"#, caseInsensitive: true)),
        ("news", "News", IPTVRegex(#"\b(news|cnn|bbc|msnbc|cnbc|bloomberg|newsmax|gb\s?news|al\s?jazeera|sky\s?news|fox\s?news)\b"#, caseInsensitive: true)),
        ("movies", "Movies", IPTVRegex(#"\b(movies?|cinema|film|films|hbo|cinemax|starz|showtime|tcm|mgm|paramount)\b"#, caseInsensitive: true)),
        ("kids", "Kids & Family", IPTVRegex(#"\b(kids?|cartoon|disney|nick|nickelodeon|junior|baby|boomerang|cbeebies|pbs\s?kids)\b"#, caseInsensitive: true)),
        ("entertainment", "Entertainment", IPTVRegex(#"\b(entertain\w*|comedy|drama|lifestyle|reality|bravo|tlc|usa\s?network|tnt|fx|amc)\b"#, caseInsensitive: true)),
        ("docs", "Documentary", IPTVRegex(#"\b(document\w*|discovery|history|nat\s?geo|national\s?geographic|science|animal|smithsonian)\b"#, caseInsensitive: true)),
        ("music", "Music", IPTVRegex(#"\b(music|mtv|vevo|vh1|kerrang|stingray|trace|hits)\b"#, caseInsensitive: true)),
    ]

    private static func rail(group: String, channels: [IPTVChannel], country: String? = nil) -> IPTVRail {
        IPTVRail(id: country.map { "co:\($0):\(group)" } ?? "cat:\(group)", title: IPTVCountry.stripPrefix(group), group: group,
                 countryCode: country ?? IPTVCountry.detect(group: group)?.code, channels: Array(channels.prefix(railLength)))
    }

    private static func categoryRails(_ lineup: IPTVLineup, byCountry: [String: [IPTVChannel]], pinnedGroups: Set<String>,
                                      selectedCountries: [String]) -> [IPTVRail] {
        var rails: [IPTVRail] = []
        if !selectedCountries.isEmpty {
            for code in selectedCountries.prefix(6) {
                var inCountry: [String: [IPTVChannel]] = [:]
                var order: [String] = []
                for channel in byCountry[code] ?? [] {
                    if inCountry[channel.groupName] == nil { order.append(channel.groupName) }
                    inCountry[channel.groupName, default: []].append(channel)
                }
                let ranked = order.enumerated().filter { !junkGroup.matches($0.element) }.sorted {
                    let a = inCountry[$0.element]?.count ?? 0, b = inCountry[$1.element]?.count ?? 0
                    return a != b ? a > b : $0.offset < $1.offset
                }
                for (_, name) in ranked {
                    if rails.count >= maxRails { return rails }
                    rails.append(rail(group: name, channels: inCountry[name] ?? [], country: code))
                }
            }
            return rails
        }

        // Themes: the first sixty channels whose group or name matches. A group's verdict is computed once, and a
        // full theme stops being tested, so this stays cheap on very large lineups.
        var members = Array(repeating: [IPTVChannel](), count: themes.count)
        var groupVerdicts: [String: [Bool]] = [:]
        var open = themes.count
        for channel in lineup.channels {
            if open == 0 { break }
            let name = channel.groupName
            let verdicts = groupVerdicts[name] ?? {
                let value = themes.map { $0.pattern.matches(name) }
                groupVerdicts[name] = value
                return value
            }()
            for index in themes.indices where members[index].count < themeCap {
                if verdicts[index] || themes[index].pattern.matches(channel.name) {
                    members[index].append(channel)
                    if members[index].count == themeCap { open -= 1 }
                }
            }
        }
        for (index, theme) in themes.enumerated() where members[index].count >= 3 {
            rails.append(IPTVRail(id: "theme:\(theme.key)", title: theme.title, group: nil, countryCode: nil,
                                  channels: Array(members[index].prefix(railLength))))
        }
        let topGroups = lineup.groups.enumerated().filter { $0.element.count >= 4 && !junkGroup.matches($0.element.name) }
            .sorted { $0.element.count != $1.element.count ? $0.element.count > $1.element.count : $0.offset < $1.offset }
        for (_, group) in topGroups where !pinnedGroups.contains(group.name) {
            if rails.count >= maxRails { break }
            rails.append(rail(group: group.name, channels: lineup.channels(inGroup: group.name)))
        }
        return rails
    }

    // MARK: Ranking penalties

    /// Tested against name and group together; penalties add up.
    private static let junk: [(IPTVRegex, Int)] = [
        (IPTVRegex(#"(^|[^a-z0-9])24\s*[/x]\s*7([^a-z0-9]|$)"#, caseInsensitive: true), -45),
        (IPTVRegex(#"[#*=~_]{2,}"#), -40),
        (IPTVRegex(#"\b(raw|backup|feed|mirror|secondary|dummy|test|tmp|temp)\b"#, caseInsensitive: true), -30),
        (IPTVRegex(#"\b\d{2,3}\s*fps\b"#, caseInsensitive: true), -30),
        (IPTVRegex(#"\b(ppv|vip)\b"#, caseInsensitive: true), -25),
        (IPTVRegex(#"\b(alt|altern\w*)\b"#, caseInsensitive: true), -20),
        (IPTVRegex(#"\bstream\s*\d{1,2}\b"#, caseInsensitive: true), -20),
        (IPTVRegex(#"\("#), -18),
        (IPTVRegex(#"\bsd\b"#, caseInsensitive: true), -12),
    ]

    private static func junkPenalty(_ haystack: String) -> Int {
        junk.reduce(0) { $0 + ($1.0.matches(haystack) ? $1.1 : 0) }
    }

    // MARK: Guide order

    /// The ten-foot guide order: favourites (in lineup order, so starring never reshuffles them), pinned channels in
    /// pin order, most-watched (three plays or more, most first), the region's major networks, then everything else.
    func guideOrder(favorites: Set<String>, pins: [String], playCounts: [String: Int], promoteNetworks: Bool = true) -> [IPTVChannel] {
        guard !channels.isEmpty else { return [] }
        var taken = Set<Int>()
        var order: [Int] = []
        order.reserveCapacity(channels.count)
        func push(_ index: Int) { if taken.insert(index).inserted { order.append(index) } }

        if !favorites.isEmpty {
            for (index, channel) in channels.enumerated() where favorites.contains(channel.id) { push(index) }
        }
        for id in pins { if let index = indexByID[id] { push(index) } }
        let watched = playCounts.compactMap { id, count -> (Int, Int)? in
            guard count >= IPTVStore.mostWatchedMinimum, let index = indexByID[id], !taken.contains(index) else { return nil }
            return (index, count)
        }.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }
        for (index, _) in watched { push(index) }
        if promoteNetworks { for id in promoted { if let index = indexByID[id] { push(index) } } }
        if order.isEmpty { return channels }
        for index in channels.indices where !taken.contains(index) { order.append(index) }
        return order.map { channels[$0] }
    }

    /// Case-insensitive search over name and group (Arabic spelling variants fold together), in lineup order.
    func search(_ query: String, group: String? = nil, limit: Int = 300) -> [IPTVChannel] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let pool = channels(inGroup: group)
        guard !needle.isEmpty else { return Array(pool.prefix(limit)) }
        var out: [IPTVChannel] = []
        for channel in pool where IPTVText.matches("\(channel.name) \(channel.group ?? "")", needle: needle) {
            out.append(channel)
            if out.count >= limit { break }
        }
        return out
    }
}
