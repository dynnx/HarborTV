import Foundation

/// Lookup over the built-in league list.
enum SportsLeagueCatalog {
    static let leagues: [SportsLeague] = (SportsLeagueCatalogData.leagues + "\n" + SportsLeagueCatalogMore.leagues)
        .split(separator: "\n")
        .compactMap { line in
            let parts = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 6 else { return nil }
            return SportsLeague(key: parts[0], tag: parts[1], name: parts[2], path: parts[3], group: parts[4], logo: parts[5])
        }

    static let groups: [SportsLeagueGroup] = SportsLeagueCatalogData.groups.map { SportsLeagueGroup(key: $0.0, name: $0.1) }

    private static let byKey: [String: SportsLeague] = Dictionary(leagues.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
    private static let byTag: [String: SportsLeague] = Dictionary(leagues.map { ($0.tag, $0) }, uniquingKeysWith: { a, _ in a })
    private static let groupsByKey: [String: SportsLeagueGroup] = Dictionary(groups.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })

    static func league(key: String) -> SportsLeague? { byKey[key] }
    static func league(tag: String) -> SportsLeague? { byTag[tag] }
    static func group(_ key: String) -> SportsLeagueGroup? { groupsByKey[key] }
    static func leagues(in group: String) -> [SportsLeague] { leagues.filter { $0.group == group } }

    /// Sports with at least one league, in upstream's order.
    static let populatedGroups: [SportsLeagueGroup] = {
        let used = Set(leagues.map(\.group))
        return groups.filter { used.contains($0.key) }
    }()

    /// Upstream's first-visit selection (HUB_DEFAULTS), limited to the leagues this port can fetch.
    static let defaultLeagueKeys = [
        "EPL", "UCL", "LALIGA", "SERIEA", "BUNDESLIGA", "LIGUE1", "BRASILEIRAO", "ROSHN", "NWSL", "NBA", "WNBA", "NFL",
        "NCAAF", "MLB", "NHL", "UFC", "F1", "NASCAR", "INDYCAR", "TENNIS", "TENNIS_WTA", "PGA", "LPGA", "URC", "IPL",
        "WPL", "AFL", "PLL",
    ].filter { byKey[$0] != nil }

    /// Races and leaderboards place a whole field; a pair of them is not the result.
    static let fieldGroups: Set<String> = ["motorsport", "golf", "cycling", "swimming", "athletics"]
    /// Sports whose events are sparse and span days, so "upcoming" reads the season calendar.
    static let calendarGroups: Set<String> = ["combat", "motorsport", "golf", "tennis"]
    static let setSports: Set<String> = ["tennis", "volleyball", "badminton", "tabletennis", "pickleball"]

    /// What the main score counts in a sport ("Goals", "Sets won").
    static func scoreMetric(_ group: String) -> String {
        switch group {
        case "tennis", "volleyball": return "Sets won"
        case "badminton", "tabletennis", "pickleball": return "Games won"
        case "snooker": return "Frames"
        case "cricket": return "Runs / wickets"
        case "baseball", "softball": return "Runs"
        case "soccer", "hockey", "fieldhockey", "handball", "lacrosse": return "Goals"
        case "basketball", "football", "rugby", "aussie", "netball": return "Points"
        case "motorsport": return "Position"
        default: return "Score"
        }
    }

    /// Column heading for period scores.
    static func periodLabel(_ group: String, _ period: Int) -> String {
        switch group {
        case "baseball", "softball", "cricket": return "\(period)"
        case "tennis", "volleyball", "badminton", "tabletennis": return "S\(period)"
        case "hockey": return period <= 3 ? "P\(period)" : "OT"
        case "soccer": return period <= 2 ? "H\(period)" : "ET"
        case "basketball", "football": return period <= 4 ? "Q\(period)" : "OT"
        default: return "\(period)"
        }
    }
}
