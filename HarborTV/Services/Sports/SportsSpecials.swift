import Foundation

// Seasonal pages: Christmas Day's NBA and NFL games, the NFL playoff race and the College Football Playoff bracket.
// All from ESPN's public feeds, which the rest of Sports already reads.

/// One team in a conference's playoff race.
struct SportsPlayoffTeam: Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var abbr: String
    var logo: String
    var seed: Int
    var record: String
    /// The feed's own words for "x", "z", "e": "Clinched Division", "Eliminated from Playoff Contention".
    var clinch: String?
    var clinchCode: String?
    var eliminated: Bool { clinchCode == "e" }
}

struct SportsPlayoffConference: Identifiable, Hashable, Sendable {
    var id: String { abbr }
    var name: String
    var abbr: String
    var teams: [SportsPlayoffTeam]
    /// Seeds 1 to 7 are in today.
    var inToday: [SportsPlayoffTeam] { teams.filter { $0.seed <= 7 } }
    var hunting: [SportsPlayoffTeam] { teams.filter { $0.seed > 7 && !$0.eliminated } }
}

/// The bracket's rounds, in order, each with its games.
struct SportsBracketRound: Identifiable, Hashable, Sendable {
    var name: String
    var games: [SportsGame]
    var id: String { name }
}

enum SportsSpecials {
    // MARK: Christmas Day

    /// The 25th of December this year (or last year's, in early January).
    static func christmas(_ now: Date = Festive.today) -> Date {
        let cal = Calendar.current
        var year = cal.component(.year, from: now)
        if cal.component(.month, from: now) == 1 { year -= 1 }
        return cal.date(from: DateComponents(year: year, month: 12, day: 25)) ?? now
    }

    /// From 1 December until the end of Christmas Day.
    static func showsChristmasGames(_ now: Date = Festive.today) -> Bool {
        let parts = Calendar.current.dateComponents([.month, .day], from: now)
        return parts.month == 12 && (parts.day ?? 0) <= 25
    }

    /// NBA and NFL games on Christmas Day, in kick-off order.
    static func christmasGames(force: Bool = false) async -> [SportsGame] {
        let leagues = ["NBA", "NFL"].compactMap(SportsLeagueCatalog.league(key:))
        let slice = await SportsESPNClient.shared.board(leagues, dates: SportsDates.stamp(christmas()), force: force)
        return slice.games.sorted { ($0.start ?? .distantFuture) < ($1.start ?? .distantFuture) }
    }

    // MARK: NFL playoff race

    static func nflRace() async throws -> [SportsPlayoffConference] {
        let data = try await SportsESPNClient.shared.json("\(SportsESPNClient.standingsBase)/football/nfl/standings")
        return data["children"].array.compactMap { conference in
            let teams: [SportsPlayoffTeam] = conference["standings"]["entries"].array.compactMap { entry in
                let team = entry["team"]
                var stats: [String: SportsJSON] = [:]
                for stat in entry["stats"].array { stats[stat["name"].text] = stat }
                guard let seed = stats["playoffSeed"].flatMap({ Int($0["displayValue"].text) ?? $0["value"].looseInt }) else { return nil }
                let code = stats["clincher"]?["displayValue"].textOrNil
                return SportsPlayoffTeam(id: team["id"].text, name: team["displayName"].text, abbr: team["abbreviation"].text,
                                         logo: team["logos"].array.first?["href"].text ?? "", seed: seed,
                                         record: stats["overall"]?["displayValue"].text ?? "",
                                         clinch: code == nil ? nil : stats["clincher"]?["description"].textOrNil, clinchCode: code)
            }
            guard !teams.isEmpty else { return nil }
            return SportsPlayoffConference(name: conference["name"].text, abbr: conference["abbreviation"].text, teams: teams.sorted { $0.seed < $1.seed })
        }
    }

    // MARK: College Football Playoff

    private static let roundOrder = ["First Round", "Quarterfinal", "Semifinal", "National Championship"]

    /// The playoff's games grouped by round. Teams not yet known are "TBD" in the feed.
    static func collegePlayoff() async throws -> [SportsBracketRound] {
        guard let league = SportsLeagueCatalog.league(key: "NCAAF") else { return [] }
        let data = try await SportsESPNClient.shared.json("\(SportsESPNClient.siteBase)/football/college-football/scoreboard?seasontype=3&week=1&groups=80&limit=100")
        let notes: [String: String] = Dictionary(data["events"].array.map { event in
            (event["id"].text, event["competitions"].array.first?["notes"].array.first?["headline"].text ?? "")
        }, uniquingKeysWith: { a, _ in a })
        var rounds: [String: [SportsGame]] = [:]
        for game in SportsESPNParser.games(from: data["events"].array, league: league) {
            let note = notes[game.id] ?? ""
            guard note.contains("College Football Playoff"), let round = roundOrder.first(where: { note.contains($0) }) else { continue }
            var game = game
            if game.context == nil { game.context = SportsEventContext() }
            // "Quarterfinal at the Rose Bowl" keeps the bowl's name.
            if let at = note.range(of: " at the ") { game.context?.name = String(note[at.upperBound...]).replacingOccurrences(of: " Presented by .*$", with: "", options: .regularExpression) }
            rounds[round, default: []].append(game)
        }
        return roundOrder.compactMap { name in
            rounds[name].map { SportsBracketRound(name: name == "National Championship" ? "Championship" : name + (name.hasSuffix("Round") ? "" : "s"),
                                                  games: $0.sorted { ($0.start ?? .distantFuture) < ($1.start ?? .distantFuture) }) }
        }
    }

    /// December to the start of February, when both are worth a look.
    static func showsPlayoffs(_ now: Date = Date()) -> Bool {
        let month = Calendar.current.component(.month, from: now)
        return month == 12 || month == 1 || (month == 2 && Calendar.current.component(.day, from: now) <= 15)
    }
}
