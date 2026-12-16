import Foundation

/// A competition Harbor can show a scoreboard for. `key` is the stable id saved in favorites, `tag` the short code
/// stamped on games, `path` the ESPN "sport/league" path.
struct SportsLeague: Hashable, Identifiable, Sendable {
    let key: String
    let tag: String
    let name: String
    let path: String
    let group: String
    let logo: String

    var id: String { key }
    var logoURL: URL? { logo.isEmpty ? nil : URL(string: logo) }
    var sport: SportsLeagueGroup? { SportsLeagueCatalog.group(group) }
}

/// A sport ("soccer", "basketball" …) that groups leagues.
struct SportsLeagueGroup: Hashable, Identifiable, Sendable {
    let key: String
    let name: String
    var id: String { key }

    /// SF Symbol standing in for upstream's emoji icons.
    var symbol: String {
        switch key {
        case "soccer": return "soccerball"
        case "basketball", "netball": return "basketball.fill"
        case "football": return "football.fill"
        case "baseball", "softball": return "baseball.fill"
        case "hockey", "fieldhockey": return "hockey.puck.fill"
        case "combat": return "figure.boxing"
        case "motorsport": return "flag.checkered"
        case "tennis", "badminton", "tabletennis": return "tennisball.fill"
        case "golf": return "figure.golf"
        case "rugby", "aussie": return "figure.rugby"
        case "cricket": return "cricket.ball.fill"
        case "volleyball": return "volleyball.fill"
        case "lacrosse": return "figure.lacrosse"
        case "handball": return "figure.handball"
        case "cycling": return "bicycle"
        case "athletics": return "figure.run"
        case "winter": return "snowflake"
        case "esports": return "gamecontroller.fill"
        default: return "sportscourt.fill"
        }
    }
}

enum SportsGameState: String, Codable, Hashable, Sendable {
    case pre
    case live = "in"
    case post

    var sortRank: Int { self == .live ? 0 : (self == .pre ? 1 : 2) }
}

/// One published period, set, inning or quarter score.
struct SportsPeriodScore: Hashable, Sendable {
    var period: Int
    var value: String
    var winner: Bool?
    var tiebreak: String?
    /// Baseball publishes hits and errors beside each inning's runs.
    var hits: Int?
    var errors: Int?
}

struct SportsSideMember: Hashable, Sendable {
    var id: String
    var name: String
    var flag: String
}

/// One competitor: a team, an athlete, or a doubles pair.
struct SportsSide: Hashable, Sendable {
    var id: String = ""
    var name: String = ""
    var abbr: String = ""
    var logo: String = ""
    /// Exactly what the feed published; empty before the start.
    var score: String = ""
    var winner: Bool = false
    var periods: [SportsPeriodScore] = []
    /// Tennis point score inside the current game.
    var currentPoint: String?
    var serving: Bool?
    /// Published overall record ("12-4").
    var record: String?
    /// Published top-25 poll ranking.
    var rank: Int?
    var isAthlete: Bool = false
    var members: [SportsSideMember] = []
    /// Published team colours, "e20520" style; empty when the feed has none.
    var color: String = ""
    var altColor: String = ""

    var logoURL: URL? { logo.isEmpty ? nil : URL(string: logo) }
    var shortName: String { abbr.isEmpty ? name : abbr }
}

struct SportsEventContext: Hashable, Sendable {
    var id: String = ""
    var name: String = ""
    var round: String = ""
    var draw: String = ""
    var venue: String = ""
    var major: Bool = false
    var court: String?
    var bestOf: Int?
}

/// A game, match, fight or race as it appears on a scoreboard.
struct SportsGame: Hashable, Identifiable, Sendable {
    var id: String
    /// League tag (`SportsLeague.tag`).
    var league: String
    var state: SportsGameState
    /// The feed's status line: "FT", "Q3 4:12", "7:30 PM".
    var detail: String
    var home: SportsSide
    var away: SportsSide
    /// Everyone in a race, heat or leaderboard, in published order.
    var field: [SportsSide] = []
    /// Nil when the feed has no start time.
    var start: Date?
    var context: SportsEventContext?
    var broadcasts: [String] = []
    /// What is happening right now: "2nd & 5 at SF 33", "1 out · runner on 2nd".
    var moment: String?
    /// False while the day is known but the hour is not; `start` is then midday on that day.
    var timeSet = true
    /// Highlights the scoreboard lists for this game.
    var clips: [SportsClip] = []

    var leagueDef: SportsLeague? { SportsLeagueCatalog.league(tag: league) }
    var group: String { leagueDef?.group ?? "" }
    var isLive: Bool { state == .live }
    var isFieldEvent: Bool { SportsLeagueCatalog.fieldGroups.contains(group) }
    var startMs: Double { (start?.timeIntervalSince1970 ?? 0) * 1000 }
    /// Stable across leagues: ESPN event ids repeat between sports.
    var uid: String { "\(league):\(id)" }

    /// "Arsenal vs Chelsea", or the event name for races and tournaments.
    var title: String {
        if isFieldEvent, let name = context?.name, !name.isEmpty { return name }
        if away.name.isEmpty { return home.name.isEmpty ? (context?.name ?? league) : home.name }
        return "\(home.name) vs \(away.name)"
    }
}

// MARK: - Match detail

struct SportsMatchPlayer: Hashable, Identifiable, Sendable {
    var id: String
    var name: String
    var jersey: String = ""
    var position: String = ""
    var starter: Bool = false
    var active: Bool?
    var substitutedIn: Bool = false
    var substitutedOut: Bool = false
    var formationPlace: Int?
    var goals: Int = 0
    var yellowCards: Int = 0
    var redCards: Int = 0
    var image: String = ""
    /// Place in a baseball batting order, 1 to 9.
    var batOrder: Int?
}

struct SportsStatRow: Hashable, Identifiable, Sendable {
    var label: String
    var home: String
    var away: String
    var id: String { label }
}

struct SportsPlayerStatTable: Hashable, Identifiable, Sendable {
    struct Line: Hashable, Identifiable, Sendable {
        var player: SportsMatchPlayer
        var values: [String]
        var id: String { player.id }
    }
    var teamID: String
    var name: String
    var labels: [String]
    var descriptions: [String]
    var rows: [Line]
    /// "162 (3 wkts; 15.1 ovs)" under a cricket innings.
    var note: String = ""
    var id: String { "\(teamID)|\(name)" }
}

struct SportsMatchEvent: Hashable, Identifiable, Sendable {
    enum Kind: String, Sendable { case goal, yellowCard, redCard, substitution, other }
    var id: String
    var time: String
    var kind: Kind
    var text: String
    var teamID: String?
    var participant: String?
}

struct SportsFighterProfile: Hashable, Sendable {
    var age: String
    var height: String
    var weight: String
    var reach: String
    var stance: String
    var image: String
}

/// The reported end-of-play state of an American football game.
struct SportsFootballSituation: Hashable, Sendable {
    var down: Int
    var distance: Int?
    var possessionTeamID: String?
    var yardLineText: String?
    var clock: String?
    var period: Int?
    /// Ball on the field: 0 at the home goal line, 100 at the away one.
    var yard: Double?
    /// "2nd & 5 at SF 33"
    var text: String?
    var isRedZone = false
    var homeTimeouts: Int?
    var awayTimeouts: Int?
}

/// A game plus everything its summary feed published.
struct SportsMatchDetail: Sendable {
    var game: SportsGame
    var homeFormation: String?
    var awayFormation: String?
    var homeRoster: [SportsMatchPlayer] = []
    var awayRoster: [SportsMatchPlayer] = []
    var stats: [SportsStatRow] = []
    var playerStats: [SportsPlayerStatTable] = []
    var events: [SportsMatchEvent] = []
    var football: SportsFootballSituation?
    var homeProfile: SportsFighterProfile?
    var awayProfile: SportsFighterProfile?
    var partnerships: [SportsPartnership] = []
    /// Plays, shot places, drives, win chance, injuries and the rest.
    var extras = SportsMatchExtras()
}

// MARK: - Standings

struct SportsStandingsCell: Hashable, Sendable {
    var name: String
    var label: String
    var abbr: String
    var value: Double?
    var display: String
}

struct SportsStandingsColumn: Hashable, Identifiable, Sendable {
    var name: String
    var label: String
    var abbr: String
    var id: String { name }
}

struct SportsStandingsRow: Hashable, Identifiable, Sendable {
    var teamID: String
    var name: String
    var shortName: String
    var abbr: String
    var logo: String
    var rank: Int
    var note: String
    var cells: [SportsStandingsCell]
    var id: String { teamID.isEmpty ? name : teamID }
    var logoURL: URL? { logo.isEmpty ? nil : URL(string: logo) }

    func display(_ column: String) -> String { cells.first { $0.name == column }?.display ?? "" }
}

struct SportsStandingsGroup: Hashable, Identifiable, Sendable {
    var id: String
    var name: String
    var rows: [SportsStandingsRow]
}

struct SportsStandingsTable: Hashable, Sendable {
    var leagueTag: String
    var leagueName: String
    var sport: String
    var season: String
    var columns: [SportsStandingsColumn]
    var groups: [SportsStandingsGroup]

    func row(teamID: String) -> (group: SportsStandingsGroup, row: SportsStandingsRow)? {
        guard !teamID.isEmpty else { return nil }
        for group in groups {
            if let row = group.rows.first(where: { $0.teamID == teamID }) { return (group, row) }
        }
        return nil
    }
}

// MARK: - Teams

/// A team in a league's directory, and the shape saved for a followed team.
struct SportsTeam: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var leagueKey: String
    var group: String
    var name: String
    var abbr: String
    var logo: String

    var uid: String { "\(leagueKey):\(id)" }
    var logoURL: URL? { logo.isEmpty ? nil : URL(string: logo) }
}
