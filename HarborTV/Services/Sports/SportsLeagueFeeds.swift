import Foundation

// The leagues' own public stats feeds, for richer game pages than ESPN gives: MLB's pitch by pitch (statsapi.mlb.com)
// and the NHL's play by play with ice positions (api-web.nhle.com). Both are keyless and unofficial, so every step
// fails quietly: no answer, no match or a changed shape means no extra section and the ESPN page stays as it is.
// The same file is used by the iPhone and Apple TV apps. Data belongs to MLB Advanced Media and the NHL.

struct SportsPitch: Hashable, Identifiable, Sendable {
    var number: Int
    var type: String
    var speed: Double?
    var call: String
    var isStrike: Bool
    var isBall: Bool
    var inPlay: Bool
    /// Where it crossed the plate, in feet: x from the middle (catcher's view), z above the ground.
    var x: Double?
    var z: Double?
    var zoneTop: Double
    var zoneBottom: Double
    var balls: Int
    var strikes: Int
    var id: Int { number }
}

struct SportsAtBat: Hashable, Identifiable, Sendable {
    var index: Int
    var inning: Int
    var top: Bool
    var batter: String
    var pitcher: String
    var event: String
    var text: String
    var scoring: Bool
    var awayScore: Int
    var homeScore: Int
    var outs: Int
    var pitches: [SportsPitch]
    var id: Int { index }
    var inningLabel: String { "\(top ? "Top" : "Bottom") \(inning)" }
}

struct SportsHockeyEvent: Hashable, Identifiable, Sendable {
    enum Kind: String, Sendable { case goal, shot, miss, block, hit, penalty, giveaway, takeaway, faceoff, stoppage, period, other }
    var id: Int
    var period: Int
    var periodLabel: String
    var clock: String
    var kind: Kind
    var text: String
    var teamID: Int?
    /// Rink feet from centre ice: x along the rink (-100…100), y across (-42…42), as the feed gives them.
    var x: Double?
    var y: Double?
    var shotType: String?
}

struct SportsLeagueFeedDetail: Sendable {
    var atBats: [SportsAtBat] = []
    var hockey: [SportsHockeyEvent] = []
    var homeTeamID: Int?
    var awayTeamID: Int?
    var source = ""
    var isEmpty: Bool { atBats.isEmpty && hockey.isEmpty }
}

enum SportsLeagueFeeds {
    /// MLB and NHL games get extras; anything else is nil at once.
    static func offers(_ game: SportsGame) -> Bool { game.league == "MLB" || game.league == "NHL" }

    static func detail(for game: SportsGame) async -> SportsLeagueFeedDetail? {
        guard offers(game), game.state != .pre, let start = game.start else { return nil }
        if let hit = await SportsLeagueFeedCache.shared.get(game.uid, fresh: game.isLive ? 15 : 600) { return hit }
        let found: SportsLeagueFeedDetail? = game.league == "MLB" ? await mlb(game, start) : await nhl(game, start)
        if let found, !found.isEmpty { await SportsLeagueFeedCache.shared.put(game.uid, found) }
        return found
    }

    // MARK: Matching

    private static func key(_ s: String) -> String { String(s.lowercased().filter { $0.isLetter || $0.isNumber }) }

    /// Team names differ between feeds ("Yankees", "New York Yankees", "NYY"), so any two spellings that agree count.
    static func same(_ ours: SportsSide, _ theirs: [String]) -> Bool {
        let a = [ours.name, ours.abbr].map(key).filter { !$0.isEmpty }
        let b = theirs.map(key).filter { !$0.isEmpty }
        return a.contains { x in b.contains { y in x == y || (min(x.count, y.count) >= 4 && (x.contains(y) || y.contains(x))) } }
    }

    private static func json(_ url: String) async -> SportsJSON? {
        var url = url
        #if DEBUG
        // `-debugLeagueFeedBase http://127.0.0.1:9` sends every lookup there instead, to see what a broken feed does.
        if let base = UserDefaults.standard.string(forKey: "debugLeagueFeedBase"), let path = URLComponents(string: url)?.path { url = base + path }
        #endif
        guard let data = try? await HTTP.data(url, timeout: 12) else { return nil }
        return try? SportsJSON(data: data)
    }

    // MARK: MLB

    private static func mlb(_ game: SportsGame, _ start: Date) async -> SportsLeagueFeedDetail? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York") ?? .current
        let c = calendar.dateComponents([.year, .month, .day], from: start)
        let day = String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
        guard let schedule = await json("https://statsapi.mlb.com/api/v1/schedule?sportId=1&date=\(day)&hydrate=team") else { return nil }
        let iso = ISO8601DateFormatter()
        var best: (pk: Int, gap: Double)?
        for date in schedule["dates"].array {
            for g in date["games"].array {
                let home = g["teams"]["home"]["team"], away = g["teams"]["away"]["team"]
                guard same(game.home, [home["name"].text, home["teamName"].text, home["abbreviation"].text]),
                      same(game.away, [away["name"].text, away["teamName"].text, away["abbreviation"].text]),
                      let pk = g["gamePk"].int else { continue }
                // A doubleheader has two games between the same teams: the one starting nearest wins.
                let gap = iso.date(from: g["gameDate"].text).map { abs($0.timeIntervalSince(start)) } ?? 0
                if best == nil || gap < best!.gap { best = (pk, gap) }
            }
        }
        guard let pk = best?.pk, let feed = await json("https://statsapi.mlb.com/api/v1.1/game/\(pk)/feed/live") else { return nil }
        var out = SportsLeagueFeedDetail(source: "MLB Stats API")
        out.atBats = parseMLB(feed)
        return out
    }

    static func parseMLB(_ feed: SportsJSON) -> [SportsAtBat] {
        feed["liveData"]["plays"]["allPlays"].array.compactMap { play in
            guard let index = play["about"]["atBatIndex"].int else { return nil }
            var pitches: [SportsPitch] = []
            for event in play["playEvents"].array where event["isPitch"].isTrue {
                let data = event["pitchData"], details = event["details"]
                pitches.append(SportsPitch(
                    number: event["pitchNumber"].int ?? pitches.count + 1,
                    type: details["type"]["description"].text,
                    speed: data["startSpeed"].number,
                    call: details["call"]["description"].text,
                    isStrike: details["isStrike"].isTrue, isBall: details["isBall"].isTrue, inPlay: details["isInPlay"].isTrue,
                    x: data["coordinates"]["pX"].number, z: data["coordinates"]["pZ"].number,
                    zoneTop: data["strikeZoneTop"].number ?? 3.4, zoneBottom: data["strikeZoneBottom"].number ?? 1.6,
                    balls: event["count"]["balls"].int ?? 0, strikes: event["count"]["strikes"].int ?? 0))
            }
            let event = play["result"]["event"].text
            guard !event.isEmpty || !pitches.isEmpty else { return nil }
            return SportsAtBat(
                index: index, inning: play["about"]["inning"].int ?? 0, top: play["about"]["isTopInning"].isTrue,
                batter: play["matchup"]["batter"]["fullName"].text, pitcher: play["matchup"]["pitcher"]["fullName"].text,
                event: event, text: play["result"]["description"].text, scoring: play["about"]["isScoringPlay"].isTrue,
                awayScore: play["result"]["awayScore"].int ?? 0, homeScore: play["result"]["homeScore"].int ?? 0,
                outs: play["count"]["outs"].int ?? 0, pitches: pitches)
        }
    }

    // MARK: NHL

    private static func nhl(_ game: SportsGame, _ start: Date) async -> SportsLeagueFeedDetail? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York") ?? .current
        let c = calendar.dateComponents([.year, .month, .day], from: start)
        let day = String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
        guard let schedule = await json("https://api-web.nhle.com/v1/schedule/\(day)") else { return nil }
        let iso = ISO8601DateFormatter()
        var best: (id: Int, gap: Double)?
        for week in schedule["gameWeek"].array {
            for g in week["games"].array {
                let home = g["homeTeam"], away = g["awayTeam"]
                guard same(game.home, [home["abbrev"].text, home["commonName"]["default"].text, home["placeName"]["default"].text + home["commonName"]["default"].text]),
                      same(game.away, [away["abbrev"].text, away["commonName"]["default"].text, away["placeName"]["default"].text + away["commonName"]["default"].text]),
                      let id = g["id"].int else { continue }
                let gap = iso.date(from: g["startTimeUTC"].text).map { abs($0.timeIntervalSince(start)) } ?? 0
                if gap < 6 * 3600, best == nil || gap < best!.gap { best = (id, gap) }
            }
        }
        guard let id = best?.id, let feed = await json("https://api-web.nhle.com/v1/gamecenter/\(id)/play-by-play") else { return nil }
        var out = SportsLeagueFeedDetail(source: "NHL API")
        out.homeTeamID = feed["homeTeam"]["id"].int
        out.awayTeamID = feed["awayTeam"]["id"].int
        out.hockey = parseNHL(feed)
        return out
    }

    static func parseNHL(_ feed: SportsJSON) -> [SportsHockeyEvent] {
        var names: [Int: String] = [:]
        for spot in feed["rosterSpots"].array {
            if let id = spot["playerId"].int { names[id] = "\(spot["firstName"]["default"].text) \(spot["lastName"]["default"].text)" }
        }
        func who(_ d: SportsJSON, _ key: String) -> String { d[key].int.flatMap { names[$0] } ?? "" }
        func words(_ s: String) -> String { s.replacingOccurrences(of: "-", with: " ") }
        return feed["plays"].array.compactMap { play in
            guard let id = play["eventId"].int else { return nil }
            let d = play["details"], key = play["typeDescKey"].text
            let number = play["periodDescriptor"]["number"].int ?? 1
            let type = play["periodDescriptor"]["periodType"].text
            let label = type == "OT" ? "OT" : type == "SO" ? "Shootout" : "Period \(number)"
            var kind = SportsHockeyEvent.Kind.other
            var text = ""
            switch key {
            case "goal":
                kind = .goal
                let assists = [who(d, "assist1PlayerId"), who(d, "assist2PlayerId")].filter { !$0.isEmpty }
                text = "Goal, \(who(d, "scoringPlayerId"))" + (d["shotType"].text.isEmpty ? "" : " (\(d["shotType"].text))")
                    + (assists.isEmpty ? ", unassisted" : ", assisted by \(assists.joined(separator: " and "))")
            case "shot-on-goal":
                kind = .shot; text = "Shot on goal, \(who(d, "shootingPlayerId"))" + (d["shotType"].text.isEmpty ? "" : " (\(d["shotType"].text))")
            case "missed-shot":
                kind = .miss; text = "Missed shot, \(who(d, "shootingPlayerId"))" + (d["reason"].text.isEmpty ? "" : ": \(words(d["reason"].text))")
            case "blocked-shot":
                kind = .block; text = "Shot blocked by \(who(d, "blockingPlayerId")), \(who(d, "shootingPlayerId")) shooting"
            case "hit":
                kind = .hit; text = "\(who(d, "hittingPlayerId")) hits \(who(d, "hitteePlayerId"))"
            case "penalty":
                kind = .penalty
                text = "Penalty, \(who(d, "committedByPlayerId").isEmpty ? "bench" : who(d, "committedByPlayerId")): \(words(d["descKey"].text)), \(d["duration"].int ?? 2) min"
            case "giveaway": kind = .giveaway; text = "Giveaway, \(who(d, "playerId"))"
            case "takeaway": kind = .takeaway; text = "Takeaway, \(who(d, "playerId"))"
            case "faceoff": kind = .faceoff; text = "Faceoff won by \(who(d, "winningPlayerId"))"
            case "stoppage": kind = .stoppage; text = "Stoppage" + (d["reason"].text.isEmpty ? "" : ": \(words(d["reason"].text))")
            case "period-start": kind = .period; text = "\(label) starts"
            case "period-end": kind = .period; text = "\(label) ends"
            case "game-end": kind = .period; text = "Game ends"
            default: return nil
            }
            return SportsHockeyEvent(id: id, period: number, periodLabel: label, clock: play["timeInPeriod"].text, kind: kind, text: text,
                                     teamID: d["eventOwnerTeamId"].int, x: d["xCoord"].number, y: d["yCoord"].number,
                                     shotType: d["shotType"].string)
        }
    }
}

actor SportsLeagueFeedCache {
    static let shared = SportsLeagueFeedCache()
    private var items: [String: (Date, SportsLeagueFeedDetail)] = [:]
    func get(_ key: String, fresh: TimeInterval) -> SportsLeagueFeedDetail? {
        guard let (at, value) = items[key], Date().timeIntervalSince(at) < fresh else { return nil }
        return value
    }
    func put(_ key: String, _ value: SportsLeagueFeedDetail) {
        if items.count > 40 { items.removeAll() }
        items[key] = (Date(), value)
    }
}
