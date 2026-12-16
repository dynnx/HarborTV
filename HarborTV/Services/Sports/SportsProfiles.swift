import Foundation

struct SportsSquadPlayer: Hashable, Identifiable, Sendable {
    var id: String
    var name: String
    var jersey: String
    var position: String
    /// "Goalkeeper", "Wide Receiver".
    var positionName: String
    var image: String
    var flag: String
    var age: Int?
    var height: String
    /// "Out", "Questionable"; empty when fit.
    var injury: String = ""
    /// The two or three numbers the feed lists for the season.
    var stats: [SportsStatPair] = []
}

struct SportsStatPair: Hashable, Identifiable, Sendable {
    var label: String
    var value: String
    var rank: String = ""
    var id: String { label }
}

struct SportsSquadGroup: Hashable, Identifiable, Sendable {
    var name: String
    var players: [SportsSquadPlayer]
    var id: String { name }
}

/// Everything on a team's page apart from its games.
struct SportsTeamProfile: Hashable, Sendable {
    var team: SportsTeam
    var color: String
    var altColor: String
    var standing: String
    var records: [SportsStatPair]
    var venue: String
    var venueCity: String
    var venueImage: String
    var coach: String = ""
    var squad: [SportsSquadGroup] = []
    var injuries: [SportsInjury] = []
    var news: [SportsArticle] = []
}

struct SportsPlayerGame: Hashable, Identifiable, Sendable {
    var id: String
    var date: Date?
    var opponent: String
    var opponentLogo: String
    var atHome: Bool
    var result: String
    var score: String
    var values: [String]
}

struct SportsPlayerProfile: Hashable, Identifiable, Sendable {
    struct Split: Hashable, Identifiable, Sendable {
        var name: String
        var values: [String]
        var id: String { name }
    }
    var id: String
    var name: String
    var jersey: String
    var position: String
    var image: String
    var flag: String
    var teamID: String
    var teamName: String
    var teamLogo: String
    var color: String
    /// Age, height, weight, birthplace, draft…
    var facts: [SportsStatPair]
    /// The season's headline numbers with league rank.
    var headline: [SportsStatPair]
    var headlineTitle: String
    var statLabels: [String] = []
    var splits: [Split] = []
    var gameLabels: [String] = []
    var games: [SportsPlayerGame] = []
    var news: [SportsArticle] = []
}

struct SportsPlayerHit: Hashable, Identifiable, Sendable {
    var id: String
    var name: String
    var detail: String
    var image: String
    var leagueKey: String
}

struct SportsSearchResults: Hashable, Sendable {
    var teams: [SportsTeam] = []
    var players: [SportsPlayerHit] = []
    var isEmpty: Bool { teams.isEmpty && players.isEmpty }
}

enum SportsProfileParser {
    private static func photo(_ v: SportsJSON) -> String { v["href"].textOrNil ?? v.text }

    static func team(_ data: SportsJSON, fallback: SportsTeam) -> SportsTeamProfile {
        let t = data["team"]
        let venue = t["franchise"]["venue"].exists ? t["franchise"]["venue"] : t["venue"]
        let names = ["total": "Overall", "home": "Home", "road": "Away", "away": "Away"]
        var seen = Set<String>()
        let records: [SportsStatPair] = t["record"]["items"].array.compactMap { item in
            let label = names[item["type"].text] ?? item["description"].text.replacingOccurrences(of: " Record", with: "")
            guard !label.isEmpty, !item["summary"].text.isEmpty, seen.insert(label).inserted else { return nil }
            return SportsStatPair(label: label, value: item["summary"].text)
        }
        var team = fallback
        if let name = t["displayName"].textOrNil { team.name = name }
        if team.logo.isEmpty { team.logo = t["logos"][0]["href"].text }
        if team.abbr.isEmpty { team.abbr = t["abbreviation"].text }
        return SportsTeamProfile(
            team: team, color: t["color"].text, altColor: t["alternateColor"].text, standing: t["standingSummary"].text, records: records,
            venue: venue["fullName"].text,
            venueCity: [venue["address"]["city"].textOrNil, venue["address"]["state"].textOrNil].compactMap { $0 }.joined(separator: ", "),
            venueImage: venue["images"][0]["href"].text)
    }

    private static let seasonStats: [String: [(String, String)]] = [
        "soccer": [("appearances", "Games"), ("totalGoals", "Goals"), ("goalAssists", "Assists"), ("saves", "Saves")],
    ]

    static func squad(_ data: SportsJSON, group: String) -> (groups: [SportsSquadGroup], coach: String) {
        func player(_ a: SportsJSON) -> SportsSquadPlayer? {
            let name = a["displayName"].text
            guard !name.isEmpty else { return nil }
            let numbers = a["statistics"]["splits"]["categories"].array.flatMap { $0["stats"].array }
            let stats: [SportsStatPair] = (seasonStats[group] ?? []).compactMap { key, label in
                guard let value = numbers.first(where: { $0["name"].text == key })?["displayValue"].textOrNil else { return nil }
                return value == "0" && label != "Games" ? nil : SportsStatPair(label: label, value: value)
            }
            return SportsSquadPlayer(
                id: a["id"].text, name: name, jersey: a["jersey"].text, position: a["position"]["abbreviation"].text,
                positionName: a["position"]["displayName"].textOrNil ?? a["position"]["name"].text, image: photo(a["headshot"]),
                flag: photo(a["flag"]), age: a["age"].looseInt, height: a["displayHeight"].text,
                injury: a["injuries"][0]["status"].text, stats: stats)
        }
        let rows = data["athletes"].array
        // The feed's soccer coaches are years out of date (it still lists Wenger at Arsenal), so they are not shown.
        let coach = data["coach"][0]
        let coachName = [coach["firstName"].textOrNil, coach["lastName"].textOrNil].compactMap { $0 }.joined(separator: " ")
        // Football and baseball arrive already split ("offense", "Pitchers"); the rest are grouped by position here.
        if rows.contains(where: { $0["items"].isArray }) {
            let groups = rows.compactMap { row -> SportsSquadGroup? in
                let players = row["items"].array.compactMap(player)
                let raw = row["position"].text
                let known = ["specialTeam": "Special teams", "injuredReserveOrOut": "Injured reserve", "practiceSquad": "Practice squad"]
                let name = known[raw] ?? raw.prefix(1).uppercased() + raw.dropFirst()
                return players.isEmpty ? nil : SportsSquadGroup(name: name, players: players)
            }
            return (groups, group == "soccer" ? "" : coachName)
        }
        var order: [String] = []
        var byName: [String: [SportsSquadPlayer]] = [:]
        for p in rows.compactMap(player) {
            let name = p.positionName.isEmpty ? "Squad" : p.positionName + "s"
            if byName[name] == nil { order.append(name) }
            byName[name, default: []].append(p)
        }
        let rank = ["Goalkeepers", "Goaltenders", "Defenders", "Defenses", "Midfielders", "Forwards", "Attackers", "Guards", "Centers"]
        let sorted = order.enumerated().sorted { a, b in
            let x = rank.firstIndex(of: a.element) ?? 99, y = rank.firstIndex(of: b.element) ?? 99
            return x == y ? a.offset < b.offset : x < y
        }.map(\.element)
        return (sorted.map { name in
            SportsSquadGroup(name: name == "Defenses" ? "Defense" : name,
                             players: byName[name]!.sorted { (Int($0.jersey) ?? 999, $0.name) < (Int($1.jersey) ?? 999, $1.name) })
        }, group == "soccer" ? "" : coachName)
    }

    static func injuries(_ data: SportsJSON, team: SportsTeam) -> [SportsInjury] {
        let entry = data["injuries"].array.first { $0["id"].text == team.id || $0["displayName"].text == team.name }
        return entry?["injuries"].array.compactMap(SportsExtrasParser.injury) ?? []
    }

    static func player(_ bio: SportsJSON, overview: SportsJSON, id: String) -> SportsPlayerProfile? {
        let a = bio["athlete"]
        let name = a["displayName"].text
        guard !name.isEmpty else { return nil }
        let facts: [(String, String)] = [
            ("Age", a["age"].text), ("Height", a["displayHeight"].text), ("Weight", a["displayWeight"].text),
            ("From", a["displayBirthPlace"].textOrNil ?? a["citizenship"].text), ("Experience", a["displayExperience"].text),
            ("Drafted", a["displayDraft"].text), ("College", a["college"]["name"].text),
        ]
        let summary = a["statsSummary"]
        var out = SportsPlayerProfile(
            id: id, name: name, jersey: a["jersey"].text, position: a["position"]["displayName"].text, image: photo(a["headshot"]),
            flag: photo(a["flag"]), teamID: a["team"]["id"].text, teamName: a["team"]["displayName"].text,
            teamLogo: a["team"]["logos"][0]["href"].text, color: a["team"]["color"].text,
            facts: facts.filter { !$0.1.isEmpty }.map { SportsStatPair(label: $0.0, value: $0.1) },
            headline: summary["statistics"].array.prefix(6).compactMap { s in
                guard let value = s["displayValue"].textOrNil else { return nil }
                return SportsStatPair(label: s["name"].text == "starts-subIns" ? "Starts (sub)" : (s["displayName"].textOrNil ?? s["abbreviation"].text),
                                      value: value, rank: s["rankDisplayValue"].text)
            },
            headlineTitle: summary["displayName"].text)
        let stats = overview["statistics"]
        out.statLabels = stats["labels"].array.map(\.text)
        out.splits = stats["splits"].array.compactMap { row in
            let values = row["stats"].array.map(\.text)
            guard !row["displayName"].text.isEmpty, values.count == out.statLabels.count else { return nil }
            return .init(name: row["displayName"].text, values: values)
        }
        let log = overview["gameLog"], table = log["statistics"][0]
        out.gameLabels = table["labels"].array.map(\.text)
        out.games = table["events"].array.prefix(10).compactMap { row in
            let e = log["events"][row["eventId"].text]
            let values = row["stats"].array.map(\.text)
            guard e.exists, values.count == out.gameLabels.count else { return nil }
            return SportsPlayerGame(
                id: row["eventId"].text, date: SportsDates.parse(e["gameDate"].text), opponent: e["opponent"]["abbreviation"].textOrNil ?? e["opponent"]["displayName"].text,
                opponentLogo: e["opponent"]["logo"].text, atHome: e["atVs"].text != "@", result: e["gameResult"].text, score: e["score"].text, values: values)
        }
        out.news = SportsExtrasParser.articles(overview["news"].array)
        return out
    }

    static func search(_ data: SportsJSON) -> SportsSearchResults {
        var out = SportsSearchResults()
        let byPath = Dictionary(SportsLeagueCatalog.leagues.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        for section in data["results"].array {
            let type = section["type"].text
            for row in section["contents"].array {
                // "s:600~t:359": the part after "~t:" or "~a:" is the id every other feed uses.
                let link = row["uid"].textOrNil ?? row["link"]["app"].text
                let sport = row["sport"].text == "mma" ? "mma" : row["sport"].text
                guard let league = byPath["\(sport)/\(row["defaultLeagueSlug"].text)"] else { continue }
                func id(_ mark: String) -> String {
                    guard let range = link.range(of: mark) else { return "" }
                    return String(link[range.upperBound...].prefix { $0.isNumber })
                }
                let image = row["image"]["default"].text
                if type == "team" {
                    let teamID = id("~t:")
                    guard !teamID.isEmpty else { continue }
                    out.teams.append(SportsTeam(id: teamID, leagueKey: league.key, group: league.group, name: row["displayName"].text, abbr: "", logo: image))
                } else if type == "player" {
                    let playerID = id("~a:")
                    guard !playerID.isEmpty else { continue }
                    out.players.append(SportsPlayerHit(
                        id: playerID, name: row["displayName"].text,
                        detail: [row["subtitle"].textOrNil, league.name].compactMap { $0 }.joined(separator: " · "), image: image, leagueKey: league.key))
                }
            }
        }
        return out
    }
}

extension SportsESPNClient {
    static let playersBase = "https://site.web.api.espn.com/apis/common/v3/sports"

    /// A team's page. The main record must answer; squad, injuries and news are added when they do.
    func profile(team: SportsTeam, league: SportsLeague) async throws -> SportsTeamProfile {
        if league.isScheduleOnly {
            return SportsTeamProfile(team: team, color: "", altColor: "", standing: "", records: [], venue: "", venueCity: "", venueImage: "")
        }
        let base = "\(Self.siteBase)/\(league.path)"
        async let squadData = try? json("\(base)/teams/\(team.id)/roster")
        async let newsData = try? json("\(base)/news?team=\(team.id)&limit=12")
        async let injuryData = try? json("\(base)/injuries")
        async let games = try? schedule(teamID: team.id, league: league)
        var profile = SportsProfileParser.team(try await json("\(base)/teams/\(team.id)"), fallback: team)
        if let data = await squadData {
            let parsed = SportsProfileParser.squad(data, group: league.group)
            profile.squad = parsed.groups
            profile.coach = parsed.coach
        }
        if let data = await newsData { profile.news = SportsExtrasParser.articles(data["articles"].array) }
        if let data = await injuryData { profile.injuries = SportsProfileParser.injuries(data, team: team) }
        // The feed's own "home ground" can be years old; where the team actually plays its home games is not.
        let grounds = (await games ?? []).filter { $0.home.id == team.id }.compactMap { $0.context?.venue.nilIfEmpty }
        if let ground = Dictionary(grouping: grounds, by: { $0 }).max(by: { $0.value.count < $1.value.count })?.key, ground != profile.venue {
            profile.venue = ground
            profile.venueCity = ""
            profile.venueImage = ""
        }
        return profile
    }

    func player(id: String, league: SportsLeague) async throws -> SportsPlayerProfile? {
        let base = "\(Self.playersBase)/\(league.path)/athletes/\(id)"
        async let overview = try? json("\(base)/overview")
        let bio = try await json(base)
        return SportsProfileParser.player(bio, overview: await overview ?? .null, id: id)
    }

    func search(_ text: String) async throws -> SportsSearchResults {
        var parts = URLComponents(string: "https://site.web.api.espn.com/apis/search/v2")!
        parts.queryItems = [URLQueryItem(name: "query", value: text), URLQueryItem(name: "limit", value: "20")]
        return SportsProfileParser.search(try await json(parts.url!.absoluteString))
    }

    /// A league's headlines.
    func news(league: SportsLeague, teamID: String? = nil) async throws -> [SportsArticle] {
        guard !league.isScheduleOnly else { return [] }
        let team = teamID.map { "&team=\($0)" } ?? ""
        return SportsExtrasParser.articles(try await json("\(Self.siteBase)/\(league.path)/news?limit=25\(team)")["articles"].array)
    }

    /// The match page's form rows for sports whose summary has none, read from each team's schedule.
    func form(for game: SportsGame) async -> (home: [SportsFormGame], away: [SportsFormGame]) {
        guard let league = game.leagueDef, !game.home.isAthlete, !game.home.id.isEmpty, !game.away.id.isEmpty else { return ([], []) }
        async let home = try? schedule(teamID: game.home.id, league: league)
        async let away = try? schedule(teamID: game.away.id, league: league)
        let before: (SportsGame) -> Bool = { $0.id != game.id && ($0.start ?? .distantPast) < (game.start ?? .distantFuture) }
        let h = (await home ?? []).filter(before), a = (await away ?? []).filter(before)
        return (SportsExtrasParser.form(h, teamID: game.home.id), SportsExtrasParser.form(a, teamID: game.away.id))
    }
}
