import Foundation

/// Reads the parts of ESPN's summary feed that upstream leaves out. Anything missing or malformed is left empty.
enum SportsExtrasParser {
    struct Teams {
        var homeID: String
        var awayID: String
        var homeName: String
        var awayName: String

        func side(id: String) -> SportsTeamSide? {
            guard !id.isEmpty else { return nil }
            return id == homeID ? .home : (id == awayID ? .away : nil)
        }
        func side(name: String) -> SportsTeamSide? {
            guard !name.isEmpty else { return nil }
            return name == homeName ? .home : (name == awayName ? .away : nil)
        }
    }

    static func extras(_ data: SportsJSON, league: SportsLeague, teams: Teams) -> SportsMatchExtras {
        var out = SportsMatchExtras()
        switch league.group {
        case "soccer": out.plays = soccer(data, teams)
        case "football":
            out.drives = drives(data, teams)
            out.plays = out.drives.flatMap(\.plays)
        case "basketball": out.plays = basketball(data["plays"].array, teams)
        case "hockey": out.plays = hockey(data["plays"].array, teams)
        case "baseball", "softball":
            out.plays = baseball(data["plays"].array, teams)
            out.diamond = diamond(data)
        default: out.plays = plain(data["plays"].array, teams, group: league.group)
        }
        out.winChance = data["winprobability"].array.compactMap { row in
            guard let home = row["homeWinPercentage"].number, (0...1).contains(home) else { return nil }
            return SportsWinPoint(home: home, playID: row["playId"].text)
        }
        for entry in data["injuries"].array {
            let list = entry["injuries"].array.prefix(60).compactMap(injury)
            switch teams.side(id: entry["team"]["id"].text) {
            case .home: out.homeInjuries = list
            case .away: out.awayInjuries = list
            case nil: break
            }
        }
        for entry in data["lastFiveGames"].array {
            let id = entry["team"]["id"].text
            let games = entry["events"].array.compactMap { formGame($0, teamID: id) }.sorted { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }
            switch teams.side(id: id) {
            case .home: out.homeForm = games
            case .away: out.awayForm = games
            case nil: break
            }
        }
        for entry in data["leaders"].array {
            let list = entry["leaders"].array.compactMap(leader)
            switch teams.side(id: entry["team"]["id"].text) {
            case .home: out.homeLeaders = list
            case .away: out.awayLeaders = list
            case nil: break
            }
        }
        out.series = series(data["seasonseries"].array, league: league)
        out.clips = SportsClipParser.clips(data["videos"].array, league: league.tag)
        out.news = articles(data["article"].isObject ? [data["article"]] : []) + articles(data["news"]["articles"].array)
        var seen = Set<String>()
        out.news = out.news.filter { seen.insert($0.id).inserted }
        out.odds = odds(data["pickcenter"][0])

        let info = data["gameInfo"]
        if let attendance = info["attendance"].looseInt, attendance > 0 { out.attendance = attendance }
        out.city = [info["venue"]["address"]["city"].textOrNil, info["venue"]["address"]["state"].textOrNil].compactMap { $0 }.joined(separator: ", ").nilIfEmpty
        out.referee = info["officials"][0]["displayName"].textOrNil ?? info["officials"][0]["fullName"].textOrNil
        if let temperature = info["weather"]["temperature"].looseNumber {
            let condition = info["weather"]["conditionId"].text
            let words = Double(condition) == nil ? condition : info["weather"]["displayValue"].text
            out.weather = ["\(Int(temperature))°F", words.nilIfEmpty].compactMap { $0 }.joined(separator: " · ")
        }
        out.comparisons = comparisons(data, group: league.group, teams: teams)
        return out
    }

    // MARK: Soccer

    private static func clockMinute(_ display: String, value: Double?) -> Double? {
        // "45'+2'" counts as 47 for the order but stays inside the half for the time line.
        let digits = display.split(whereSeparator: { !$0.isNumber }).compactMap { Double($0) }
        if let first = digits.first { return first }
        return value.map { $0 / 60 }
    }

    private static func soccerKind(_ type: String) -> SportsPlay.Kind {
        let t = type.lowercased()
        if t.contains("own goal") { return .goal }
        if t.hasPrefix("goal kick") { return .other }
        if t.hasPrefix("goal") || t == "penalty - scored" { return .goal }
        if t.hasPrefix("penalty") { return t.contains("saved") ? .onTarget : .offTarget }
        if t.contains("on target") { return .onTarget }
        if t.contains("off target") { return .offTarget }
        if t.contains("blocked") { return .blocked }
        if t.contains("woodwork") { return .woodwork }
        if t.contains("corner") { return .corner }
        if t.contains("yellow card") && t.contains("red") || t.contains("red card") { return .redCard }
        if t.contains("yellow card") { return .yellowCard }
        if t.contains("substitution") { return .substitution }
        if t.contains("offside") { return .offside }
        if t.contains("foul") { return .foul }
        if t.contains("kickoff") || t.contains("half") || t.contains("regular time") || t.contains("end ") { return .period }
        return .other
    }

    /// The feed measures every play toward the goal its own team is attacking, right touchline at 0.
    private static func pitch(_ x: SportsJSON, _ y: SportsJSON, _ side: SportsTeamSide?) -> SportsPoint? {
        guard let side, let px = x.number, let py = y.number, (0...100).contains(px), (0...100).contains(py) else { return nil }
        let point = SportsPoint(x: px / 100, y: 1 - py / 100)
        return side == .home ? point : point.turned
    }

    private static func soccer(_ data: SportsJSON, _ teams: Teams) -> [SportsPlay] {
        var out: [SportsPlay] = []
        var seen = Set<String>()
        for (index, row) in data["commentary"].array.prefix(500).enumerated() {
            let play = row["play"]
            let text = row["text"].textOrNil ?? play["text"].text
            let time = row["time"]["displayValue"].textOrNil ?? play["clock"]["displayValue"].text
            let id = play["id"].textOrNil ?? "line-\(row["sequence"].textOrNil ?? String(index))"
            guard !text.isEmpty, seen.insert(id).inserted else { continue }
            let title = play["type"]["text"].text
            let side = teams.side(id: play["team"]["id"].text) ?? teams.side(name: play["team"]["displayName"].text)
            let kind = title.isEmpty ? .other : soccerKind(title)
            var item = SportsPlay(
                id: id, kind: kind, time: time, period: play["period"]["number"].looseInt ?? 1,
                minute: clockMinute(time, value: row["time"]["value"].number), side: side, title: title, text: text)
            item.isScoring = kind == .goal
            item.people = play["participants"].array.compactMap { $0["athlete"]["displayName"].textOrNil }
            item.place = pitch(play["fieldPositionX"], play["fieldPositionY"], side)
            item.end = pitch(play["fieldPosition2X"], play["fieldPosition2Y"], side)
            out.append(item)
        }
        if !out.isEmpty { return out }
        // Smaller leagues publish only the goals and cards.
        return data["keyEvents"].array.enumerated().map { index, e in
            let title = e["type"]["text"].text
            let side = teams.side(id: e["team"]["id"].text) ?? teams.side(name: e["team"]["displayName"].text)
            let kind = soccerKind(title)
            var item = SportsPlay(
                id: e["id"].textOrNil ?? "event-\(index)", kind: kind, time: e["clock"]["displayValue"].text,
                period: e["period"]["number"].looseInt ?? 1,
                minute: clockMinute(e["clock"]["displayValue"].text, value: e["clock"]["value"].number), side: side,
                title: title, text: e["text"].textOrNil ?? e["shortText"].textOrNil ?? title)
            item.isScoring = kind == .goal
            item.people = e["participants"].array.compactMap { $0["athlete"]["displayName"].textOrNil }
            item.place = pitch(e["fieldPositionX"], e["fieldPositionY"], side)
            item.end = pitch(e["fieldPosition2X"], e["fieldPosition2Y"], side)
            return item
        }
    }

    // MARK: American football

    private static func yard(_ v: SportsJSON) -> Double? {
        v.number.flatMap { (0...100).contains($0) ? $0 : nil }
    }

    private static func gridPoint(_ v: SportsJSON) -> SportsPoint? { yard(v).map { SportsPoint(x: $0 / 100, y: 0.5) } }

    static func periodName(_ group: String, _ number: Int) -> String {
        guard number > 0 else { return "" }
        switch group {
        case "football", "basketball": return number <= 4 ? "Q\(number)" : (number == 5 ? "OT" : "\(number - 4)OT")
        case "hockey": return number <= 3 ? "P\(number)" : "OT"
        default: return SportsLeagueCatalog.periodLabel(group, number)
        }
    }

    private static func footballKind(_ play: SportsJSON, side: SportsTeamSide?) -> SportsPlay.Kind {
        if play["scoringPlay"].isTrue { return .goal }
        if play["isTurnover"].isTrue { return .turnover }
        let t = play["type"]["text"].text.lowercased()
        if t.contains("penalty") || play["isPenalty"].isTrue { return .foul }
        if t.contains("end of") || t.contains("end period") || t.contains("warning") || t.contains("timeout") { return .period }
        return .other
    }

    private static func drives(_ data: SportsJSON, _ teams: Teams) -> [SportsDrive] {
        let current = data["drives"]["current"]
        let currentID = current["id"].text
        var rows = data["drives"]["previous"].array
        if current.isObject {
            rows.removeAll { !currentID.isEmpty && $0["id"].text == currentID }
            rows.append(current)
        }
        var seen = Set<String>()
        return rows.enumerated().compactMap { index, d in
            let id = d["id"].textOrNil ?? "drive-\(index)"
            guard seen.insert(id).inserted else { return nil }
            let side = teams.side(id: d["team"]["id"].text) ?? teams.side(name: d["team"]["displayName"].text)
            let result = d["displayResult"].textOrNil ?? d["result"].text
            var playIDs = Set<String>()
            let plays: [SportsPlay] = d["plays"].array.enumerated().compactMap { i, p in
                let text = p["text"].textOrNil ?? p["shortText"].text
                let pid = p["id"].textOrNil ?? "\(id)-\(i)"
                guard !text.isEmpty, playIDs.insert(pid).inserted else { return nil }
                let period = p["period"]["number"].looseInt ?? 0
                let clock = p["clock"]["displayValue"].text
                let owner = teams.side(id: p["start"]["team"]["id"].text) ?? side
                var item = SportsPlay(
                    id: pid, kind: footballKind(p, side: owner),
                    time: [periodName("football", period).nilIfEmpty, clock.nilIfEmpty].compactMap { $0 }.joined(separator: " "),
                    period: period, side: owner, title: p["type"]["text"].text, text: text,
                    homeScore: p["homeScore"].looseInt, awayScore: p["awayScore"].looseInt)
                item.isScoring = p["scoringPlay"].isTrue
                item.people = [p["start"]["downDistanceText"].textOrNil].compactMap { $0 }
                item.place = gridPoint(p["start"]["yardLine"])
                item.end = gridPoint(p["end"]["yardLine"])
                return item
            }
            let last = d["plays"].array.last
            return SportsDrive(
                id: id, side: side, period: d["start"]["period"]["number"].looseInt ?? 0, clock: d["start"]["clock"]["displayValue"].text,
                result: result, summary: d["description"].text,
                startYard: yard(d["start"]["yardLine"]), endYard: yard(d["end"]["yardLine"]) ?? yard(last?["end"]["yardLine"] ?? .null),
                startText: d["start"]["text"].text, endText: d["end"]["text"].textOrNil ?? last?["end"]["possessionText"].text ?? "",
                isScore: d["isScore"].isTrue, isCurrent: !currentID.isEmpty && id == currentID && result.isEmpty, plays: plays)
        }
    }

    // MARK: Basketball

    /// The feed puts every try on one half court: the basket at (25, 0), feet across and feet out. Huge negatives mean "no place".
    private static func court(_ c: SportsJSON, _ side: SportsTeamSide?) -> SportsPoint? {
        guard let side, let x = c["x"].number, let y = c["y"].number, (0...50).contains(x), (-5.5...89).contains(y) else { return nil }
        let point = SportsPoint(x: 1 - (y + 5.25) / 94, y: x / 50)
        return side == .home ? point : point.turned
    }

    private static func basketball(_ rows: [SportsJSON], _ teams: Teams) -> [SportsPlay] {
        rows.prefix(1200).enumerated().compactMap { index, p in
            let text = p["text"].text
            guard !text.isEmpty else { return nil }
            let title = p["type"]["text"].text.replacingOccurrences(of: "\n", with: " ")
            let t = title.lowercased()
            let side = teams.side(id: p["team"]["id"].text)
            let worth = p["pointsAttempted"].looseInt ?? p["scoreValue"].looseInt
            let isFree = t.contains("free throw")
            let kind: SportsPlay.Kind
            if isFree { kind = .freeThrow }
            else if p["shootingPlay"].isTrue { kind = p["scoringPlay"].isTrue ? .made : .missed }
            else if t.contains("rebound") { kind = .rebound }
            else if t.contains("turnover") { kind = .turnover }
            else if t.contains("foul") { kind = .foul }
            else if t.contains("substitution") { kind = .substitution }
            else if t.contains("end ") || t.contains("timeout") { kind = .period }
            else { kind = .other }
            let period = p["period"]["number"].looseInt ?? 0
            var item = SportsPlay(
                id: p["id"].textOrNil ?? "play-\(index)", kind: kind,
                time: [periodName("basketball", period).nilIfEmpty, p["clock"]["displayValue"].textOrNil].compactMap { $0 }.joined(separator: " "),
                period: period, side: side, title: title, text: text,
                homeScore: p["homeScore"].looseInt, awayScore: p["awayScore"].looseInt, isScoring: p["scoringPlay"].isTrue, points: worth)
            if kind == .made || kind == .missed {
                item.place = court(p["coordinate"], side)
                if let x = p["coordinate"]["x"].number, let y = p["coordinate"]["y"].number, item.place != nil {
                    item.distance = ((x - 25) * (x - 25) + y * y).squareRoot()
                }
            }
            return item
        }
    }

    // MARK: Hockey

    private static func hockey(_ rows: [SportsJSON], _ teams: Teams) -> [SportsPlay] {
        func kind(_ type: SportsJSON, scoring: Bool) -> SportsPlay.Kind {
            let t = type["text"].text.lowercased()
            if scoring || t == "goal" { return .goal }
            if t == "shot" { return .onTarget }
            if t == "missed" { return .offTarget }
            if t == "blocked" { return .blocked }
            if t.contains("face off") || t.contains("faceoff") { return .faceoff }
            if t.contains("giveaway") || t.contains("takeaway") { return .turnover }
            if t.contains("period") || t.contains("end of") || t.contains("stoppage") { return .period }
            if t == "hit" { return .other }
            return .penalty
        }
        // Teams swap ends each period, so each team's shots say which way it was going.
        var lean: [String: Double] = [:]
        for p in rows {
            let k = kind(p["type"], scoring: p["scoringPlay"].isTrue)
            guard k == .goal || k == .onTarget || k == .offTarget, let x = p["coordinate"]["x"].number else { continue }
            lean["\(p["team"]["id"].text)|\(p["period"]["number"].text)", default: 0] += x
        }
        return rows.prefix(1200).enumerated().compactMap { index, p in
            let text = p["text"].text
            guard !text.isEmpty else { return nil }
            let side = teams.side(id: p["team"]["id"].text)
            let k = kind(p["type"], scoring: p["scoringPlay"].isTrue)
            let period = p["period"]["number"].looseInt ?? 0
            var item = SportsPlay(
                id: p["id"].textOrNil ?? "play-\(index)", kind: k,
                time: [periodName("hockey", period).nilIfEmpty, p["clock"]["displayValue"].textOrNil].compactMap { $0 }.joined(separator: " "),
                period: period, side: side, title: p["type"]["text"].text, text: text,
                homeScore: p["homeScore"].looseInt, awayScore: p["awayScore"].looseInt, isScoring: k == .goal)
            item.people = p["participants"].array.compactMap { $0["athlete"]["displayName"].textOrNil }
            if let side, k != .period, let x = p["coordinate"]["x"].number, let y = p["coordinate"]["y"].number, abs(x) <= 100, abs(y) <= 43 {
                // A blocked try is credited to the blocker, whose own end it happened in.
                let key = "\(p["team"]["id"].text)|\(p["period"]["number"].text)"
                let right = (lean[key] ?? 0) >= 0
                let toward = SportsPoint(x: ((right ? x : -x) + 100) / 200, y: ((right ? -y : y) + 42.5) / 85)
                item.place = side == .home ? toward : toward.turned
                // Shown with the team that shot.
                if k == .blocked { item.side = side.other }
            }
            return item
        }
    }

    // MARK: Baseball

    private static func baseball(_ rows: [SportsJSON], _ teams: Teams) -> [SportsPlay] {
        // The pitch that was put in play carries the place; the "Play Result" row right after it carries the words.
        var places: [String: (x: Double, y: Double)] = [:]
        for p in rows {
            guard p["type"]["text"].text != "Play Result", !p["type"]["text"].text.lowercased().contains("foul"),
                  let x = p["hitCoordinate"]["x"].number, let y = p["hitCoordinate"]["y"].number else { continue }
            let at = p["atBatId"].text
            if !at.isEmpty { places[at] = (x, y) }
        }
        let hits: Set<String> = ["single", "double", "triple", "home-run", "home run"]
        return rows.prefix(2000).enumerated().compactMap { index, p in
            let type = p["type"]["text"].text
            let text = p["text"].text
            let isResult = type == "Play Result"
            guard !text.isEmpty, isResult || type == "Start Inning" || type == "End Inning" else { return nil }
            let inning = p["period"]["number"].looseInt ?? 0
            let half = p["period"]["type"].text
            let outcome = p["alternativeType"]["text"].text
            let t = outcome.lowercased()
            let batting: SportsTeamSide? = half.lowercased().hasPrefix("top") ? .away : (half.isEmpty ? nil : .home)
            var kind: SportsPlay.Kind = isResult ? .other : .period
            if isResult, hits.contains(t) || hits.contains(p["alternativeType"]["type"].text) { kind = .hit }
            else if isResult, t.contains("out") || t.contains("double play") || t.contains("choice") || t.contains("sacrifice") { kind = .out }
            var item = SportsPlay(
                id: p["id"].textOrNil ?? "play-\(index)", kind: kind, time: "\(half) \(inning)".trimmingCharacters(in: .whitespaces),
                period: inning, side: isResult ? batting : nil, title: outcome.nilIfEmpty ?? type, text: text,
                homeScore: p["homeScore"].looseInt, awayScore: p["awayScore"].looseInt, isScoring: p["scoringPlay"].isTrue)
            if kind == .hit || kind == .out, let spot = places[p["atBatId"].text] {
                item.place = SportsPoint(x: min(1, max(0, spot.x / 250)), y: min(1, max(0, spot.y / 250)))
                let dx = spot.x - 125.4, dy = 198.3 - spot.y
                item.distance = (dx * dx + dy * dy).squareRoot() * 2.5
            }
            return item
        }
    }

    private static func diamond(_ data: SportsJSON) -> SportsDiamond? {
        guard data["header"]["competitions"][0]["status"]["type"]["state"].string == "in" else { return nil }
        let direct = data["situation"]
        let last = data["plays"].array.last ?? .null
        let s = direct.exists ? direct : last
        guard s.exists else { return nil }
        let count = direct.exists ? direct : last["resultCount"]
        func person(_ v: SportsJSON) -> String? { v["athlete"]["displayName"].textOrNil ?? v["athlete"]["shortName"].textOrNil }
        return SportsDiamond(
            balls: min(4, max(0, count["balls"].looseInt ?? 0)), strikes: min(3, max(0, count["strikes"].looseInt ?? 0)),
            outs: min(3, max(0, s["outs"].looseInt ?? 0)),
            first: s["onFirst"].isObject || s["onFirst"].isTrue, second: s["onSecond"].isObject || s["onSecond"].isTrue,
            third: s["onThird"].isObject || s["onThird"].isTrue, batter: person(s["batter"]), pitcher: person(s["pitcher"]))
    }

    // MARK: Anything else

    private static func plain(_ rows: [SportsJSON], _ teams: Teams, group: String) -> [SportsPlay] {
        rows.prefix(1200).enumerated().compactMap { index, p in
            let text = p["text"].text
            guard !text.isEmpty else { return nil }
            let period = p["period"]["number"].looseInt ?? 0
            let scoring = p["scoringPlay"].isTrue
            return SportsPlay(
                id: p["id"].textOrNil ?? "play-\(index)", kind: scoring ? .goal : .other,
                time: [period > 0 ? periodName(group, period) : nil, p["clock"]["displayValue"].textOrNil].compactMap { $0 }.joined(separator: " "),
                period: period, side: teams.side(id: p["team"]["id"].text), title: p["type"]["text"].text, text: text,
                homeScore: p["homeScore"].looseInt, awayScore: p["awayScore"].looseInt, isScoring: scoring)
        }
    }

    // MARK: Around the match

    static func injury(_ row: SportsJSON) -> SportsInjury? {
        let athlete = row["athlete"]
        let name = athlete["displayName"].text
        guard !name.isEmpty else { return nil }
        let details = row["details"]
        let side = details["side"].text
        let parts = [side == "Not Specified" ? nil : side.nilIfEmpty, details["type"].textOrNil,
                     details["detail"].text == "Not Specified" ? nil : details["detail"].textOrNil].compactMap { $0 }
        let headshot = athlete["headshot"]["href"].textOrNil ?? athlete["headshot"].text
        return SportsInjury(
            id: athlete["id"].textOrNil ?? row["id"].textOrNil ?? name, name: name, position: athlete["position"]["abbreviation"].text,
            status: row["status"].textOrNil ?? details["fantasyStatus"]["displayDescription"].text,
            detail: parts.isEmpty ? row["shortComment"].text : parts.joined(separator: " "),
            returnDate: details["returnDate"].textOrNil.flatMap(day), image: headshot)
    }

    private static func day(_ text: String) -> Date? {
        if let date = SportsDates.parse(text) { return date }
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    private static func formGame(_ e: SportsJSON, teamID: String) -> SportsFormGame? {
        guard let result = SportsFormGame.Result(rawValue: String(e["gameResult"].text.prefix(1)).uppercased().replacingOccurrences(of: "T", with: "D")) else { return nil }
        let atHome = e["homeTeamId"].text == teamID
        let home = e["homeTeamScore"].text, away = e["awayTeamScore"].text
        return SportsFormGame(
            id: e["id"].text, result: result, score: home.isEmpty ? e["score"].text : (atHome ? "\(home)–\(away)" : "\(away)–\(home)"),
            opponent: e["opponent"]["displayName"].text, opponentLogo: e["opponentLogo"].textOrNil ?? e["opponent"]["logo"].text,
            atHome: atHome, date: SportsDates.parse(e["gameDate"].text), competition: e["leagueName"].text)
    }

    /// The last finished games of a team schedule, oldest first.
    static func form(_ games: [SportsGame], teamID: String, limit: Int = 5) -> [SportsFormGame] {
        let done = games.filter { $0.state == .post && ($0.home.id == teamID || $0.away.id == teamID) && !$0.home.score.isEmpty }
            .sorted { $0.startMs < $1.startMs }.suffix(limit)
        return done.map { game in
            let atHome = game.home.id == teamID
            let mine = atHome ? game.home : game.away, theirs = atHome ? game.away : game.home
            let a = Double(mine.score), b = Double(theirs.score)
            let result: SportsFormGame.Result = mine.winner ? .win : (theirs.winner ? .loss : (a == b ? .draw : ((a ?? 0) > (b ?? 0) ? .win : .loss)))
            return SportsFormGame(id: game.id, result: result, score: "\(mine.score)–\(theirs.score)", opponent: theirs.name,
                                  opponentLogo: theirs.logo, atHome: atHome, date: game.start, competition: game.leagueDef?.name ?? "")
        }
    }

    private static func leader(_ row: SportsJSON) -> SportsLeader? {
        let top = row["leaders"][0]
        let athlete = top["athlete"]
        let name = athlete["displayName"].text
        guard !name.isEmpty else { return nil }
        let value = top["mainStat"]["value"].textOrNil ?? top["displayValue"].text
        let detail = top["summary"].textOrNil ?? top["displayValue"].text
        return SportsLeader(
            category: row["displayName"].textOrNil ?? row["name"].text, value: value, name: name, detail: detail == value ? "" : detail,
            athleteID: athlete["id"].text, image: athlete["headshot"]["href"].textOrNil ?? athlete["headshot"].text)
    }

    private static func series(_ rows: [SportsJSON], league: SportsLeague) -> SportsSeries? {
        // A playoff series says more than the regular season's.
        guard let row = rows.first(where: { $0["type"].text == "playoff" }) ?? rows.first else { return nil }
        let games: [SportsGame] = row["events"].array.prefix(12).compactMap { e in
            func side(_ place: String) -> SportsSide? {
                guard let c = e["competitors"].array.first(where: { $0["homeAway"].text == place }) else { return nil }
                var s = SportsSide()
                s.id = c["team"]["id"].text
                s.name = c["team"]["displayName"].text
                s.abbr = c["team"]["abbreviation"].text
                s.logo = c["team"]["logo"].textOrNil ?? c["team"]["logos"][0]["href"].text
                s.score = SportsESPNParser.publishedScore(c["score"])
                s.winner = c["winner"].isTrue
                return s
            }
            guard let home = side("home"), let away = side("away") else { return nil }
            let state = e["statusType"]["state"].text
            return SportsGame(
                id: e["id"].text, league: league.tag, state: state == "in" ? .live : (state == "pre" ? .pre : .post),
                detail: e["statusType"]["shortDetail"].text, home: home, away: away, start: SportsDates.parse(e["date"].text))
        }
        guard !games.isEmpty || !row["summary"].text.isEmpty else { return nil }
        return SportsSeries(title: row["title"].text, summary: row["summary"].text, games: games.sorted { $0.startMs > $1.startMs })
    }

    static func articles(_ rows: [SportsJSON]) -> [SportsArticle] {
        rows.prefix(30).compactMap { a in
            let headline = a["headline"].text
            guard !headline.isEmpty else { return nil }
            let link = (a["links"]["web"]["href"].textOrNil ?? a["link"]["web"].textOrNil ?? a["links"]["mobile"]["href"].text)
                .replacingOccurrences(of: "http://", with: "https://")
            let images = a["images"].array
            let image = images.first { ($0["width"].number ?? 0) > ($0["height"].number ?? 0) } ?? images.first
            return SportsArticle(
                id: a["id"].textOrNil ?? headline, headline: headline, summary: a["description"].text, image: image?["url"].text ?? "",
                url: link.isEmpty ? nil : URL(string: link), published: SportsDates.parse(a["published"].text), isVideo: a["type"].text == "Media")
        }
    }

    private static func odds(_ row: SportsJSON) -> SportsOdds? {
        func money(_ v: SportsJSON) -> String { v["moneyLine"].number.map { $0 > 0 ? "+\(Int($0))" : "\(Int($0))" } ?? "" }
        let line = row["details"].text
        let total = row["overUnder"].number.map(SportsJSON.format) ?? ""
        guard !line.isEmpty || !total.isEmpty else { return nil }
        return SportsOdds(provider: row["provider"]["name"].text, line: line, total: total, homeMoney: money(row["homeTeamOdds"]),
                          drawMoney: money(row["drawOdds"]), awayMoney: money(row["awayTeamOdds"]))
    }

    // MARK: Side-by-side bars

    private static let wanted: [String: [(String, String)]] = [
        "soccer": [("possessionPct", "Possession"), ("totalShots", "Shots"), ("shotsOnTarget", "Shots on target"), ("blockedShots", "Blocked shots"),
                   ("wonCorners", "Corners"), ("passPct", "Pass accuracy"), ("totalPasses", "Passes"), ("accurateCrosses", "Good crosses"),
                   ("effectiveTackles", "Tackles won"), ("interceptions", "Interceptions"), ("totalClearance", "Clearances"), ("saves", "Saves"),
                   ("foulsCommitted", "Fouls"), ("offsides", "Offsides"), ("yellowCards", "Yellow cards"), ("redCards", "Red cards")],
        "football": [("totalYards", "Total yards"), ("netPassingYards", "Passing yards"), ("rushingYards", "Rushing yards"), ("yardsPerPlay", "Yards per play"),
                     ("firstDowns", "First downs"), ("possessionTime", "Time with the ball"), ("thirdDownEff", "Third downs"), ("redZoneAttempts", "Red zone"),
                     ("turnovers", "Turnovers"), ("sacksYardsLost", "Times sacked"), ("totalPenaltiesYards", "Penalties")],
        "basketball": [("fieldGoalPct", "Field goal %"), ("threePointFieldGoalPct", "Three-point %"), ("freeThrowPct", "Free throw %"),
                       ("totalRebounds", "Rebounds"), ("offensiveRebounds", "Offensive rebounds"), ("assists", "Assists"), ("steals", "Steals"),
                       ("blocks", "Blocks"), ("totalTurnovers", "Turnovers"), ("pointsInPaint", "Points in the paint"), ("fastBreakPoints", "Fast break points"),
                       ("largestLead", "Biggest lead"), ("fouls", "Fouls")],
        "baseball": [("batting/hits", "Hits"), ("batting/homeRuns", "Home runs"), ("batting/extraBaseHits", "Extra-base hits"), ("batting/totalBases", "Total bases"),
                     ("batting/walks", "Walks"), ("batting/stolenBases", "Stolen bases"), ("batting/runnersLeftOnBase", "Left on base"), ("pitching/strikeouts", "Strikeouts thrown"),
                     ("pitching/pitches", "Pitches thrown"), ("fielding/errors", "Errors")],
        "hockey": [("shotsTotal", "Shots"), ("faceoffPercent", "Faceoffs won %"), ("hits", "Hits"), ("blockedShots", "Blocked shots"),
                   ("powerPlayGoals", "Power-play goals"), ("takeaways", "Takeaways"), ("giveaways", "Giveaways"), ("penaltyMinutes", "Penalty minutes")],
    ]

    /// "12:05" as seconds, "4-9" as its first number, "53.9" as it is.
    static func amount(_ text: String) -> Double? {
        let clean = text.replacingOccurrences(of: ",", with: "").replacingOccurrences(of: "%", with: "").trimmingCharacters(in: .whitespaces)
        if let n = Double(clean) { return n }
        if clean.contains(":") {
            let parts = clean.split(separator: ":").compactMap { Double($0) }
            return parts.count == 2 ? parts[0] * 60 + parts[1] : nil
        }
        let parts = clean.split(whereSeparator: { $0 == "-" || $0 == "/" }).compactMap { Double($0) }
        return parts.first
    }

    private static func comparisons(_ data: SportsJSON, group: String, teams: Teams) -> [SportsComparison] {
        let boxes = data["boxscore"]["teams"].array
        func values(_ id: String) -> [String: String] {
            guard let box = boxes.first(where: { $0["team"]["id"].text == id }) else { return [:] }
            var out: [String: String] = [:]
            for category in box["statistics"].array where category["stats"].isArray {
                for s in category["stats"].array { out["\(category["name"].text)/\(s["name"].text)"] = s["displayValue"].textOrNil ?? s["value"].text }
            }
            for s in box["statistics"].array where !s["name"].text.isEmpty && !s["stats"].isArray {
                out[s["name"].text] = s["displayValue"].textOrNil ?? s["value"].text
            }
            // The feed rounds passing to one digit (0.9); the counts give the real number.
            if let good = out["accuratePasses"].flatMap(Double.init), let all = out["totalPasses"].flatMap(Double.init), all > 0 {
                out["passPct"] = "\(Int((good / all * 100).rounded()))%"
            }
            if let p = out["possessionPct"], !p.hasSuffix("%") { out["possessionPct"] = p + "%" }
            return out
        }
        let home = values(teams.homeID), away = values(teams.awayID)
        return (wanted[group] ?? []).compactMap { key, label in
            guard let h = home[key], let a = away[key], let hv = amount(h), let av = amount(a), hv + av > 0 || key == "redCards" else { return nil }
            if key == "redCards", hv + av == 0 { return nil }
            return SportsComparison(key: key, label: label, home: h, away: a, homeValue: hv, awayValue: av)
        }
    }
}
