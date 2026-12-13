import Foundation

/// Orders groups (and the channels in them) so the viewer's country and languages come first.
enum IPTVGroupRelevance {
    private static let regionTokens: [String: [String]] = [
        "US": ["US", "USA", "UNITED STATES", "AMERICA", "AMERICAN"],
        "CA": ["CA", "CAN", "CANADA", "CANADIAN"],
        "GB": ["UK", "GB", "BRITAIN", "BRITISH", "ENGLAND", "ENGLISH"],
        "AU": ["AU", "AUS", "AUSTRALIA", "AUSTRALIAN"],
        "NZ": ["NZ", "NEW ZEALAND"],
        "IE": ["IE", "IRELAND", "IRISH"],
        "IN": ["IN", "INDIA", "INDIAN"],
        "FR": ["FR", "FRANCE", "FRENCH"],
        "DE": ["DE", "GERMANY", "DEUTSCH", "GERMAN"],
        "IT": ["IT", "ITALY", "ITALIAN"],
        "ES": ["ES", "SPAIN", "SPANISH"],
        "PT": ["PT", "PORTUGAL", "PORTUGUESE"],
        "BR": ["BR", "BRAZIL", "BRASIL"],
        "MX": ["MX", "MEXICO", "MEXICAN"],
        "NL": ["NL", "NETHERLANDS", "DUTCH"],
        "SE": ["SE", "SWEDEN", "SWEDISH"],
        "NO": ["NO", "NORWAY", "NORWEGIAN"],
        "DK": ["DK", "DENMARK", "DANISH"],
        "FI": ["FI", "FINLAND", "FINNISH"],
        "PL": ["PL", "POLAND", "POLISH"],
        "RU": ["RU", "RUSSIA", "RUSSIAN"],
        "TR": ["TR", "TURKEY", "TURKISH"],
        "JP": ["JP", "JAPAN", "JAPANESE"],
        "KR": ["KR", "KOREA", "KOREAN"],
        "CN": ["CN", "CHINA", "CHINESE"],
    ]

    private static let languageTokens: [String: [String]] = [
        "english": ["EN", "ENG", "ENGLISH", "US", "UK", "CA", "AU"],
        "spanish": ["ES", "ESP", "SPANISH", "ESPANOL", "LATINO"],
        "french": ["FR", "FRA", "FRENCH", "FRANCAIS"],
        "german": ["DE", "GER", "GERMAN", "DEUTSCH"],
        "italian": ["IT", "ITA", "ITALIAN", "ITALIANO"],
        "portuguese": ["PT", "POR", "PORTUGUESE", "BR", "BRAZIL"],
        "dutch": ["NL", "DUTCH", "NEDERLANDS"],
        "russian": ["RU", "RUS", "RUSSIAN"],
        "arabic": ["AR", "ARA", "ARABIC", "ARAB"],
        "turkish": ["TR", "TUR", "TURKISH"],
        "hindi": ["HI", "HIN", "HINDI", "INDIAN"],
        "japanese": ["JA", "JPN", "JAPANESE"],
        "korean": ["KO", "KOR", "KOREAN"],
        "chinese": ["ZH", "CHI", "CHINESE", "MANDARIN"],
        "polish": ["PL", "POL", "POLISH"],
        "swedish": ["SV", "SWE", "SWEDISH"],
        "norwegian": ["NO", "NOR", "NORWEGIAN"],
        "danish": ["DA", "DAN", "DANISH"],
        "finnish": ["FI", "FIN", "FINNISH"],
    ]

    /// Harbor for tvOS stores languages as ISO 639-1 codes; upstream's table is keyed by English names.
    private static let languageNames: [String: String] = [
        "en": "english", "es": "spanish", "fr": "french", "de": "german", "it": "italian", "pt": "portuguese",
        "nl": "dutch", "ru": "russian", "ar": "arabic", "tr": "turkish", "hi": "hindi", "ja": "japanese",
        "ko": "korean", "zh": "chinese", "pl": "polish", "sv": "swedish", "no": "norwegian", "nb": "norwegian",
        "da": "danish", "fi": "finnish",
    ]

    private static let neutralBump: Set<String> = ["ENTERTAINMENT", "NEWS", "SPORTS", "MOVIES", "KIDS", "DOCUMENTARY"]

    /// Language names for `score`, from ISO codes or names in preference order.
    static func languageKeys(_ languages: [String]) -> [String] {
        languages.map { languageNames[$0.lowercased()] ?? $0.lowercased() }
    }

    private static func tokenize(_ group: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        for scalar in group.uppercased().unicodeScalars {
            if scalar.properties.isWhitespace || "|/_-:".unicodeScalars.contains(scalar) {
                if !current.isEmpty { tokens.append(current); current = "" }
            } else if scalar.value >= 65 && scalar.value <= 90 {
                current.unicodeScalars.append(scalar)
            }
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }

    /// 100 when the group leads with the viewer's country, 80 when it mentions it, 60…/45… for preferred
    /// languages (5 less per rank), 5 for generic genre groups, 0 otherwise.
    static func score(group: String, region: String, languages: [String]) -> Int {
        let tokens = tokenize(group)
        guard let head = tokens.first else { return 0 }
        let region = region.uppercased()
        let regional = regionTokens[region == "UK" ? "GB" : region] ?? []
        if regional.contains(head) { return 100 }
        if regional.contains(where: tokens.contains) { return 80 }
        for (rank, language) in languages.enumerated() {
            guard let names = languageTokens[language] else { continue }
            if names.contains(head) { return 60 - rank * 5 }
            if names.contains(where: tokens.contains) { return 45 - rank * 5 }
        }
        return neutralBump.contains(head) ? 5 : 0
    }

    static func sortGroups(_ groups: [String], region: String, languages: [String]) -> [String] {
        let scored = groups.map { ($0, score(group: $0, region: region, languages: languages)) }
        return scored.sorted { a, b in
            a.1 != b.1 ? a.1 > b.1 : a.0.localizedCompare(b.0) == .orderedAscending
        }.map(\.0)
    }

    /// Stable: channels keep playlist order inside a group. Channels without a group go last.
    /// Each distinct group is scored and ranked once, so the cost is one integer sort over the channels.
    static func sortChannels(_ channels: [IPTVChannel], region: String, languages: [String]) -> [IPTVChannel] {
        var names = Set<String>()
        for channel in channels { if let group = channel.group { names.insert(group) } }
        let ordered = names.map { ($0, score(group: $0, region: region, languages: languages)) }.sorted { a, b in
            a.1 != b.1 ? a.1 > b.1 : a.0.localizedCompare(b.0) == .orderedAscending
        }
        var rank: [String: Int] = [:]
        rank.reserveCapacity(ordered.count)
        for (index, entry) in ordered.enumerated() { rank[entry.0] = index }
        let last = ordered.count
        var keyed = channels.enumerated().map { (rank: $0.element.group.flatMap { rank[$0] } ?? last, offset: $0.offset) }
        keyed.sort { $0.rank != $1.rank ? $0.rank < $1.rank : $0.offset < $1.offset }
        return keyed.map { channels[$0.offset] }
    }
}

/// Country a group belongs to, read from its leading tag ("US | Sports", "🇬🇧 News", "DE: Kino").
struct IPTVCountry: Hashable, Identifiable, Sendable {
    /// ISO 3166-1 alpha-2, or a regional bucket: LATINO, EXYU, ARABIC, NORDIC, AFRICA.
    var code: String
    var name: String
    /// Short label for a chip ("UK", "LAT").
    var short: String
    var count: Int = 0
    var id: String { code }

    /// Flag image for real countries (flagcdn, as upstream uses); nil for regional buckets.
    var flagURL: URL? {
        code.count == 2 ? URL(string: "https://flagcdn.com/w40/\(code.lowercased()).png") : nil
    }

    init(code: String, count: Int = 0) {
        self.code = code
        name = IPTVCountryTable.names[code] ?? code
        short = IPTVCountryTable.shorts[code] ?? code
        self.count = count
    }

    private static let separators = Set("|/:►▶▷»>[]{}()".unicodeScalars)
    private static let restLead = Set(" \t|/:►▶▷»>-–—".unicodeScalars)

    private static func lookup(_ raw: String) -> String? {
        var key = String.UnicodeScalarView()
        for scalar in raw.uppercased().unicodeScalars where (scalar.value >= 65 && scalar.value <= 90) || (scalar.value >= 48 && scalar.value <= 57) {
            key.append(scalar)
        }
        return key.isEmpty ? nil : IPTVCountryTable.aliases[String(key)]
    }

    private static func flagCode(_ value: String) -> String? {
        var letters = ""
        for scalar in value.unicodeScalars.prefix(4) where scalar.value >= 0x1F1E6 && scalar.value <= 0x1F1FF {
            letters.unicodeScalars.append(Unicode.Scalar(65 + scalar.value - 0x1F1E6)!)
        }
        return letters.count >= 2 ? IPTVCountryTable.aliases[String(letters.prefix(2))] : nil
    }

    static func detect(group: String?) -> IPTVCountry? {
        guard let group, !group.isEmpty else { return nil }
        if let code = flagCode(group) { return IPTVCountry(code: code) }
        var candidates: [String] = []
        let segments = group.unicodeScalars.split(whereSeparator: separators.contains)
            .map { String(String.UnicodeScalarView($0)).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if let first = segments.first {
            candidates.append(first)
            if let word = first.split(whereSeparator: \.isWhitespace).first { candidates.append(String(word)) }
        }
        if let word = group.split(whereSeparator: \.isWhitespace).first { candidates.append(String(word)) }
        for candidate in candidates {
            if let code = lookup(candidate) { return IPTVCountry(code: code) }
        }
        return nil
    }

    static func detect(_ channel: IPTVChannel) -> IPTVCountry? {
        if let found = detect(group: channel.group) { return found }
        if let declared = channel.attrs["tvg-country"],
           let first = declared.split(whereSeparator: { $0 == ";" || $0 == "," || $0.isWhitespace }).first,
           let code = lookup(String(first)) {
            return IPTVCountry(code: code)
        }
        return nil
    }

    /// "US | Sports" → "Sports". Groups without a recognised country tag come back trimmed.
    static func stripPrefix(_ group: String) -> String {
        let trimmed = group.trimmingCharacters(in: .whitespaces)
        let scalars = group.unicodeScalars
        if let index = scalars.firstIndex(where: separators.contains) {
            let head = String(scalars[..<index])
            if lookup(head) != nil || flagCode(head) != nil {
                let rest = scalars[scalars.index(after: index)...].drop(while: restLead.contains)
                let text = String(String.UnicodeScalarView(rest)).trimmingCharacters(in: .whitespaces)
                return text.isEmpty ? trimmed : text
            }
        }
        if let space = trimmed.firstIndex(where: \.isWhitespace), lookup(String(trimmed[..<space])) != nil {
            let rest = trimmed[space...].trimmingCharacters(in: .whitespaces)
            if !rest.isEmpty { return rest }
        }
        return trimmed
    }

    /// Channels bucketed by country, and the countries by channel count (largest first).
    static func index(_ channels: [IPTVChannel]) -> (byCountry: [String: [IPTVChannel]], countries: [IPTVCountry]) {
        var groupCache: [String: String?] = [:]
        var byCountry: [String: [IPTVChannel]] = [:]
        for channel in channels {
            let key = channel.group ?? ""
            var code: String?
            if let cached = groupCache[key] { code = cached } else {
                code = detect(group: channel.group)?.code
                groupCache[key] = code
            }
            if code == nil, channel.attrs["tvg-country"] != nil { code = detect(channel)?.code }
            guard let code else { continue }
            byCountry[code, default: []].append(channel)
        }
        let countries = byCountry.map { IPTVCountry(code: $0.key, count: $0.value.count) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.code < $1.code }
        return (byCountry, countries)
    }
}
