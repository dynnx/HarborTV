import Foundation

// Everything past the box score: plays with places, shots, drives, win chance, injuries, form and past meetings.
// Places are stored once, the way they are drawn: the whole field lies on its side, the home team attacks to the right,
// x runs 0 (home goal) to 1 (away goal) and y runs 0 (top) to 1 (bottom).

enum SportsTeamSide: String, Hashable, Codable, Sendable {
    case home, away
    var other: SportsTeamSide { self == .home ? .away : .home }
}

struct SportsPoint: Hashable, Sendable {
    var x: Double
    var y: Double
    /// The same place seen from the other end.
    var turned: SportsPoint { SportsPoint(x: 1 - x, y: 1 - y) }
}

/// One published play, in any sport.
struct SportsPlay: Hashable, Identifiable, Sendable {
    enum Kind: String, Sendable {
        case goal, onTarget, offTarget, blocked, woodwork
        case made, missed, freeThrow
        case hit, out
        case corner, foul, offside, yellowCard, redCard, substitution, penalty, turnover, rebound, faceoff
        case period, other

        /// A try at scoring, whatever came of it.
        var isShot: Bool {
            switch self {
            case .goal, .onTarget, .offTarget, .blocked, .woodwork, .made, .missed: return true
            default: return false
            }
        }
        var isScore: Bool { self == .goal || self == .made }
    }

    var id: String
    var kind: Kind
    /// "67'", "Q2 4:12", "Top 5th".
    var time: String
    var period: Int
    /// Minutes since the start, for sports with a running clock. Used to lay plays along a time line.
    var minute: Double?
    var side: SportsTeamSide?
    /// The feed's name for the play: "Shot On Target", "Rush".
    var title: String
    var text: String
    var homeScore: Int?
    var awayScore: Int?
    var isScoring = false
    /// Points a basketball try was worth.
    var points: Int?
    var people: [String] = []
    /// Where it happened, and where the ball ended up.
    var place: SportsPoint?
    var end: SportsPoint?
    /// Feet from home plate (baseball) or from the basket.
    var distance: Double?

    var person: String? { people.first }
}

/// One possession in American football. Yard positions run 0 (home goal line) to 100 (away goal line).
struct SportsDrive: Hashable, Identifiable, Sendable {
    var id: String
    var side: SportsTeamSide?
    var period: Int
    var clock: String
    /// "Touchdown", "Punt"; empty while the drive is going.
    var result: String
    /// "13 plays, 42 yards, 4:27"
    var summary: String
    var startYard: Double?
    var endYard: Double?
    var startText: String
    var endText: String
    var isScore: Bool
    var isCurrent = false
    var plays: [SportsPlay]
}

/// Balls, strikes, outs and who is on base.
struct SportsDiamond: Hashable, Sendable {
    var balls: Int
    var strikes: Int
    var outs: Int
    var first: Bool
    var second: Bool
    var third: Bool
    var batter: String?
    var pitcher: String?
}

struct SportsWinPoint: Hashable, Sendable {
    var home: Double
    var playID: String
}

struct SportsInjury: Hashable, Identifiable, Sendable {
    var id: String
    var name: String
    var position: String
    /// "Out", "Questionable", "Day-To-Day".
    var status: String
    var detail: String
    var returnDate: Date?
    var image: String
}

/// One recent result, from one team's point of view.
struct SportsFormGame: Hashable, Identifiable, Sendable {
    enum Result: String, Sendable { case win = "W", draw = "D", loss = "L" }
    var id: String
    var result: Result
    var score: String
    var opponent: String
    var opponentLogo: String
    var atHome: Bool
    var date: Date?
    var competition: String
}

struct SportsSeries: Hashable, Sendable {
    var title: String
    var summary: String
    var games: [SportsGame]
}

struct SportsLeader: Hashable, Identifiable, Sendable {
    var category: String
    var value: String
    var name: String
    var detail: String
    var athleteID: String
    var image: String
    var id: String { "\(category)|\(athleteID)" }
}

struct SportsArticle: Hashable, Identifiable, Sendable {
    var id: String
    var headline: String
    var summary: String
    var image: String
    var url: URL?
    var published: Date?
    var isVideo = false
}

struct SportsOdds: Hashable, Sendable {
    var provider: String
    var line: String
    var total: String
    var homeMoney: String
    var drawMoney: String
    var awayMoney: String
}

/// One side-by-side bar: a label, what each team published, and the numbers behind the bar.
struct SportsComparison: Hashable, Identifiable, Sendable {
    var key: String
    var label: String
    var home: String
    var away: String
    var homeValue: Double
    var awayValue: Double
    var id: String { key }
    /// Home's part of the bar, 0–1.
    var homeShare: Double {
        let total = homeValue + awayValue
        return total > 0 ? homeValue / total : 0.5
    }
}

struct SportsMatchExtras: Hashable, Sendable {
    var clips: [SportsClip] = []
    var plays: [SportsPlay] = []
    var drives: [SportsDrive] = []
    var winChance: [SportsWinPoint] = []
    var diamond: SportsDiamond?
    var homeInjuries: [SportsInjury] = []
    var awayInjuries: [SportsInjury] = []
    var homeForm: [SportsFormGame] = []
    var awayForm: [SportsFormGame] = []
    var series: SportsSeries?
    var homeLeaders: [SportsLeader] = []
    var awayLeaders: [SportsLeader] = []
    var news: [SportsArticle] = []
    var odds: SportsOdds?
    var weather: String?
    var attendance: Int?
    var city: String?
    var referee: String?
    var comparisons: [SportsComparison] = []

    var shots: [SportsPlay] { plays.filter { $0.kind.isShot && $0.place != nil } }
    var hits: [SportsPlay] { plays.filter { ($0.kind == .hit || $0.kind == .out) && $0.place != nil } }

    /// Share of the ball, 0–1, when the feed publishes it (a percentage in soccer, minutes in football).
    var possession: SportsComparison? { comparisons.first { $0.key == "possessionPct" || $0.key == "possessionTime" } }

    func play(id: String) -> SportsPlay? { plays.first { $0.id == id } }
}

/// Where a soccer starter stands, worked out from the published formation and positions.
struct SportsFormationSpot: Hashable, Identifiable, Sendable {
    var player: SportsMatchPlayer
    /// Own half only: x 0 (own goal) to 1 (halfway line); y 0 (the team's left) to 1 (its right).
    var x: Double
    var y: Double
    var id: String { player.id }
}

enum SportsFormation {
    /// How far up the pitch a position plays: keeper 0 … forward 5.
    private static func depth(_ position: String) -> Double {
        let p = position.uppercased()
        let base = p.split(separator: "-").first.map(String.init) ?? p
        switch base {
        case "G", "GK": return 0
        case "D", "CD", "CB", "LB", "RB", "LCB", "RCB", "SW", "LWB", "RWB", "WB", "DF": return 1
        case "DM", "CDM", "LDM", "RDM": return 2
        case "M", "CM", "LM", "RM", "LCM", "RCM", "MF": return 3
        case "AM", "CAM", "LAM", "RAM": return 4
        default: return 5
        }
    }

    /// Left of the team first: -1 … 1.
    private static func lateral(_ position: String) -> Double {
        let p = position.uppercased()
        if p.hasSuffix("-L") { return -0.5 }
        if p.hasSuffix("-R") { return 0.5 }
        switch p {
        case "LB", "LWB", "LM", "LW", "LF", "LAM": return -1
        case "LCB", "LCM", "LDM", "LCF": return -0.5
        case "RCB", "RCM", "RDM", "RCF": return 0.5
        case "RB", "RWB", "RM", "RW", "RF", "RAM": return 1
        default: return 0
        }
    }

    /// Empty unless the feed named a full eleven and a formation that adds up to ten outfield players.
    static func spots(_ roster: [SportsMatchPlayer], formation: String?) -> [SportsFormationSpot] {
        let starters = roster.filter(\.starter)
        let lines = (formation ?? "").split(separator: "-").compactMap { Int($0) }
        guard starters.count == 11, lines.reduce(0, +) == 10, !lines.contains(0) else { return [] }
        let ranked = starters.enumerated().sorted { a, b in
            let x = depth(a.element.position), y = depth(b.element.position)
            return x == y ? (a.element.formationPlace ?? 99) < (b.element.formationPlace ?? 99) : x < y
        }.map(\.element)
        guard let keeper = ranked.first, depth(keeper.position) == 0, depth(ranked[1].position) > 0 else { return [] }
        var out = [SportsFormationSpot(player: keeper, x: 0.07, y: 0.5)]
        var rest = ranked.dropFirst()
        for (index, count) in lines.enumerated() {
            let line = rest.prefix(count).enumerated().sorted { a, b in
                let x = lateral(a.element.position), y = lateral(b.element.position)
                return x == y ? a.offset < b.offset : x < y
            }.map(\.element)
            rest = rest.dropFirst(count)
            let x = 0.27 + 0.62 * Double(index) / Double(max(1, lines.count - 1))
            for (i, player) in line.enumerated() {
                out.append(SportsFormationSpot(player: player, x: x, y: (Double(i) + 0.5) / Double(count)))
            }
        }
        return out
    }
}

/// Which way a soccer match is leaning, five minutes at a time. Built only from published shots, corners and goals.
struct SportsPressureBar: Hashable, Identifiable, Sendable {
    var minute: Int
    var home: Double
    var away: Double
    var id: Int { minute }

    static func bars(_ plays: [SportsPlay], step: Int = 5) -> [SportsPressureBar] {
        func weight(_ kind: SportsPlay.Kind) -> Double {
            switch kind {
            case .goal: return 4
            case .onTarget, .woodwork: return 3
            case .offTarget, .blocked: return 2
            case .corner: return 1
            default: return 0
            }
        }
        var home: [Int: Double] = [:], away: [Int: Double] = [:]
        var last = 0
        for play in plays {
            guard let minute = play.minute else { continue }
            let slot = Int(minute) / step
            last = max(last, slot)
            guard let side = play.side else { continue }
            let w = weight(play.kind)
            if w == 0 { continue }
            if side == .home { home[slot, default: 0] += w } else { away[slot, default: 0] += w }
        }
        guard !home.isEmpty || !away.isEmpty else { return [] }
        return (0...last).map { SportsPressureBar(minute: $0 * step, home: home[$0] ?? 0, away: away[$0] ?? 0) }
    }
}

extension SportsMatchDetail {
    /// The summary's score and status over what only the scoreboard knew (venue, broadcasters, colours, periods).
    func merged(over board: SportsGame) -> SportsGame {
        var fresh = game
        if fresh.context == nil || (fresh.context?.name.isEmpty == true && board.context != nil) {
            var context = board.context ?? SportsEventContext()
            if let venue = fresh.context?.venue, !venue.isEmpty { context.venue = venue }
            fresh.context = context
        }
        if fresh.start == nil { fresh.start = board.start }
        if fresh.broadcasts.isEmpty { fresh.broadcasts = board.broadcasts }
        if fresh.field.isEmpty { fresh.field = board.field }
        if fresh.moment == nil { fresh.moment = board.moment }
        func fill(_ side: inout SportsSide, _ old: SportsSide) {
            if side.periods.isEmpty { side.periods = old.periods }
            if side.record == nil { side.record = old.record }
            if side.rank == nil { side.rank = old.rank }
            if side.logo.isEmpty { side.logo = old.logo }
            if side.abbr.isEmpty { side.abbr = old.abbr }
            if side.color.isEmpty { side.color = old.color; side.altColor = old.altColor }
            side.isAthlete = old.isAthlete
        }
        fill(&fresh.home, board.home)
        fill(&fresh.away, board.away)
        return fresh
    }
}

/// A play that moved the win chance.
struct SportsSwing: Hashable, Identifiable, Sendable {
    /// Place in `winChance`.
    var index: Int
    /// Change in the home side's chance, -1 … 1.
    var change: Double
    var play: SportsPlay
    var id: String { play.id }
}

extension SportsMatchExtras {
    /// The plays that moved the win chance most, in the order they happened.
    func swings(limit: Int = 8) -> [SportsSwing] {
        guard winChance.count > 2 else { return [] }
        let byID = Dictionary((plays + drives.flatMap(\.plays)).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let all = winChance.indices.dropFirst().compactMap { i -> SportsSwing? in
            let change = winChance[i].home - winChance[i - 1].home
            guard abs(change) >= 0.03, let play = byID[winChance[i].playID], !play.text.isEmpty else { return nil }
            return SportsSwing(index: i, change: change, play: play)
        }
        return all.sorted { abs($0.change) > abs($1.change) }.prefix(limit).sorted { $0.index < $1.index }
    }
}
