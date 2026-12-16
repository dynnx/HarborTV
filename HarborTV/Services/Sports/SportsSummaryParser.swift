import Foundation

/// Parses ESPN's per-event summary feed (header, rosters, box score, key events).
enum SportsSummaryParser {
    private static let dash = "—"

    // MARK: Team summary

    static func teamSummary(_ data: SportsJSON, league def: SportsLeague, eventID: String) -> SportsMatchDetail? {
        let header = data["header"]["competitions"][0]
        let teams = header["competitors"].array
        guard let homeHeader = teams.first(where: { $0["homeAway"].string == "home" }) ?? teams.first,
              let awayHeader = teams.first(where: { $0["homeAway"].string == "away" }) ?? (teams.count > 1 ? teams[1] : nil)
        else { return nil }

        let type = header["status"]["type"]
        let state: SportsGameState = type["state"].string == "in" ? .live : (type["state"].string == "post" ? .post : .pre)
        var game = SportsGame(
            id: eventID, league: def.tag, state: state,
            detail: type["shortDetail"].string?.nilIfEmpty ?? type["detail"].string ?? "",
            home: headerSide(homeHeader, group: def.group), away: headerSide(awayHeader, group: def.group),
            start: SportsDates.parse(header["date"].text))
        if SportsLeagueCatalog.fieldGroups.contains(def.group), teams.count > 2 {
            game.field = teams.map { SportsESPNParser.side($0, group: def.group) }
        }
        // Radio affiliates are listed alongside TV; only what can be watched is kept.
        game.broadcasts = header["broadcasts"].array
            .filter { $0["type"]["shortName"].string != "Radio" }
            .compactMap { $0["media"]["shortName"].string }
        let venue = data["gameInfo"]["venue"]["fullName"].text
        if !venue.isEmpty { game.context = SportsEventContext(id: eventID, venue: venue) }

        let homeID = homeHeader["team"]["id"].text, awayID = awayHeader["team"]["id"].text
        let rosters = data["rosters"].array
        let homeRosterData = rosters.first { $0["homeAway"].string == "home" || (!homeID.isEmpty && $0["team"]["id"].text == homeID) }
        let awayRosterData = rosters.first { $0["homeAway"].string == "away" || (!awayID.isEmpty && $0["team"]["id"].text == awayID) }
        let boxTeams = data["boxscore"]["teams"].array
        let homeBox = boxTeams.first { $0["team"]["id"].text == homeID }
        let awayBox = boxTeams.first { $0["team"]["id"].text == awayID }

        func rosterFor(_ roster: SportsJSON?, teamID: String) -> [SportsMatchPlayer] {
            var order: [String] = []
            var byID: [String: SportsMatchPlayer] = [:]
            for player in parseRoster(roster?["roster"].array ?? []) {
                if byID[player.id] == nil { order.append(player.id) }
                byID[player.id] = player
            }
            // Some feeds provide the participating athletes only in the box score.
            let playerBox = data["boxscore"]["players"].array.first { $0["team"]["id"].text == teamID }
            let extra = parseRoster(playerBox?["statistics"].array.flatMap { $0["athletes"].array } ?? [])
            for player in extra where !player.id.isEmpty {
                if var existing = byID[player.id] {
                    guard def.group == "basketball" || def.group == "hockey" else { continue }
                    existing.starter = player.starter
                    existing.active = player.active ?? existing.active
                    if !player.position.isEmpty { existing.position = player.position }
                    if !player.image.isEmpty { existing.image = player.image }
                    byID[player.id] = existing
                } else {
                    order.append(player.id)
                    byID[player.id] = player
                }
            }
            return order.compactMap { byID[$0] }
        }

        var detail = SportsMatchDetail(game: game)
        detail.homeFormation = homeRosterData?["formation"].textOrNil
        detail.awayFormation = awayRosterData?["formation"].textOrNil
        detail.homeRoster = rosterFor(homeRosterData, teamID: homeID)
        detail.awayRoster = rosterFor(awayRosterData, teamID: awayID)
        detail.stats = teamStatRows(home: homeBox, away: awayBox)
        detail.playerStats = playerStatTables(data["boxscore"])
        if def.group == "cricket" {
            detail.playerStats = SportsCricket.tables(data, home: (homeID, detail.homeRoster), away: (awayID, detail.awayRoster))
            detail.partnerships = SportsCricket.partnerships(data, tables: detail.playerStats)
        }
        if def.group == "football" {
            detail.football = footballSituation(data)
            detail.events = footballEvents(data)
        } else {
            detail.events = keyEvents(data["keyEvents"].array)
        }
        detail.extras = SportsExtrasParser.extras(data, league: def, teams: .init(
            homeID: homeID, awayID: awayID, homeName: game.home.name, awayName: game.away.name))
        return detail
    }

    private static func headerSide(_ c: SportsJSON, group: String) -> SportsSide {
        var side = SportsSide()
        side.id = c["team"]["id"].text
        side.name = c["team"]["displayName"].string ?? ""
        side.abbr = c["team"]["abbreviation"].string ?? ""
        side.logo = c["team"]["logos"][0]["href"].string ?? ""
        side.color = c["team"]["color"].text
        side.altColor = c["team"]["alternateColor"].text
        side.score = SportsESPNParser.publishedScore(c["score"])
        side.winner = c["winner"].isTrue
        side.periods = SportsESPNParser.periods(c)
        if group == "tennis" {
            side.currentPoint = SportsESPNParser.publishedScore(c["currentScore"]).nilIfEmpty
            side.serving = c["possession"].bool
        }
        let overall = c["record"].array.first { $0["type"].string == "total" }
        side.record = overall?["summary"].textOrNil ?? overall?["displayValue"].textOrNil
        return side
    }

    private static func parseRoster(_ entries: [SportsJSON]) -> [SportsMatchPlayer] {
        entries.filter(\.isObject).map { p in
            let stats = p["stats"].array
            func stat(_ name: String) -> Int {
                Int(stats.first { $0["name"].string == name }?["value"].looseNumber ?? 0)
            }
            let athlete = p["athlete"]
            return SportsMatchPlayer(
                id: athlete["id"].text,
                name: athlete["displayName"].string ?? "",
                jersey: p["jersey"].textOrNil ?? athlete["jersey"].text,
                position: p["position"]["abbreviation"].textOrNil ?? athlete["position"]["abbreviation"].textOrNil
                    ?? athlete["position"]["name"].text,
                starter: p["starter"].isTrue,
                active: p["active"].bool,
                substitutedIn: p["subbedIn"].isTrue,
                substitutedOut: p["subbedOut"].isTrue,
                formationPlace: p["formationPlace"].looseInt.flatMap { $0 > 0 ? $0 : nil },
                goals: stat("totalGoals"), yellowCards: stat("yellowCards"), redCards: stat("redCards"),
                image: athlete["headshot"]["href"].string ?? "",
                batOrder: p["batOrder"].looseInt.flatMap { (1...9).contains($0) ? $0 : nil })
        }
    }

    private static func keyEvents(_ events: [SportsJSON]) -> [SportsMatchEvent] {
        events.enumerated().map { index, e in
            let label = (e["type"]["text"].string ?? "").lowercased()
            let kind: SportsMatchEvent.Kind =
                label.contains("goal") ? .goal
                : label.contains("yellow") ? .yellowCard
                : label.contains("red") ? .redCard
                : label.contains("substitution") ? .substitution : .other
            return SportsMatchEvent(
                id: e["id"].textOrNil ?? "event-\(index)",
                time: e["clock"]["displayValue"].string ?? "",
                kind: kind,
                text: e["shortText"].string?.nilIfEmpty ?? e["text"].string ?? "",
                teamID: e["team"]["id"].textOrNil,
                participant: e["participants"][0]["athlete"]["displayName"].string)
        }
    }

    // MARK: Box score

    private static func cell(_ v: SportsJSON) -> String { String(v.text.prefix(300)) }
    private static func statValue(_ v: SportsJSON) -> String {
        cell(v["displayValue"]).nilIfEmpty ?? cell(v["value"]).nilIfEmpty ?? dash
    }

    /// Joins both teams by category/name; one-sided data and numeric zero stay intact.
    static func teamStatRows(home: SportsJSON?, away: SportsJSON?) -> [SportsStatRow] {
        func flatten(_ box: SportsJSON?) -> (order: [String], rows: [String: (label: String, value: String)]) {
            var order: [String] = []
            var rows: [String: (label: String, value: String)] = [:]
            func visit(_ items: SportsJSON, prefix: String, depth: Int) {
                if depth > 4 || rows.count >= 200 { return }
                for stat in items.array.prefix(200) {
                    let name = cell(stat["name"]).nilIfEmpty ?? cell(stat["label"]).nilIfEmpty ?? cell(stat["displayName"])
                    if name.isEmpty { continue }
                    let key = "\(prefix)/\(name)"
                    if stat["stats"].isArray {
                        visit(stat["stats"], prefix: key, depth: depth + 1)
                    } else {
                        if rows[key] == nil { order.append(key) }
                        rows[key] = (cell(stat["label"]).nilIfEmpty ?? cell(stat["displayName"]).nilIfEmpty ?? name, statValue(stat))
                    }
                }
            }
            if let box { visit(box["statistics"], prefix: "", depth: 0) }
            return (order, rows)
        }
        let h = flatten(home), a = flatten(away)
        var seen = Set<String>()
        let keys = (h.order + a.order).filter { seen.insert($0).inserted }.prefix(200)
        return keys.compactMap { key in
            guard let label = (h.rows[key] ?? a.rows[key])?.label else { return nil }
            return SportsStatRow(label: label, home: h.rows[key]?.value ?? dash, away: a.rows[key]?.value ?? dash)
        }
    }

    /// ESPN's column/athlete box-score format, shared by team sports.
    static func playerStatTables(_ boxscore: SportsJSON) -> [SportsPlayerStatTable] {
        var tables: [SportsPlayerStatTable] = []
        for team in boxscore["players"].array.prefix(4) {
            let teamID = cell(team["team"]["id"])
            if teamID.isEmpty { continue }
            for category in team["statistics"].array.prefix(30) {
                let labels = category["labels"].array.prefix(40).map(cell)
                if labels.isEmpty || labels.contains(where: \.isEmpty) { continue }
                let descriptions = category["descriptions"].array.prefix(40).map(cell)
                var seen = Set<String>()
                let lines: [SportsPlayerStatTable.Line] = category["athletes"].array.prefix(200).compactMap { entry in
                    let athlete = entry["athlete"]
                    let id = cell(athlete["id"])
                    let name = cell(athlete["displayName"]).nilIfEmpty ?? cell(athlete["fullName"])
                    guard !id.isEmpty, !name.isEmpty, !seen.contains(id), entry["stats"].isArray, !entry["didNotPlay"].isTrue else { return nil }
                    seen.insert(id)
                    let stats = entry["stats"].array.prefix(40).map(cell)
                    let position = entry["position"].exists ? entry["position"] : athlete["position"]
                    let portrait = cell(athlete["headshot"]["href"])
                    let player = SportsMatchPlayer(
                        id: id, name: name,
                        jersey: cell(entry["jersey"]).nilIfEmpty ?? cell(athlete["jersey"]),
                        position: cell(position["abbreviation"]).nilIfEmpty ?? cell(position["displayName"]).nilIfEmpty ?? cell(position["name"]),
                        starter: entry["starter"].isTrue, active: entry["active"].bool,
                        image: portrait.lowercased().hasPrefix("https://") ? portrait : "")
                    let values = labels.indices.map { i in i < stats.count && !stats[i].isEmpty ? stats[i] : dash }
                    return SportsPlayerStatTable.Line(player: player, values: values)
                }
                if lines.isEmpty { continue }
                tables.append(SportsPlayerStatTable(
                    teamID: teamID,
                    name: cell(category["text"]).nilIfEmpty ?? cell(category["displayName"]).nilIfEmpty ?? cell(category["name"]),
                    labels: Array(labels),
                    descriptions: labels.indices.map { i in i < descriptions.count && !descriptions[i].isEmpty ? descriptions[i] : labels[i] },
                    rows: lines))
            }
        }
        return tables
    }

    // MARK: American football

    private struct Play {
        var id: String
        var json: SportsJSON
    }

    private static func boundedInt(_ v: SportsJSON, _ range: ClosedRange<Int>) -> Int? {
        v.int.flatMap { range.contains($0) ? $0 : nil }
    }

    private static func clockSeconds(_ play: SportsJSON) -> Int? {
        let parts = (play["clock"]["displayValue"].string ?? "").split(separator: ":")
        guard parts.count == 2, parts[1].count == 2, let m = Int(parts[0]), let s = Int(parts[1]) else { return nil }
        return m * 60 + s
    }

    /// ESPN repeats the current drive in `previous`; keep corrected plays once, in game order.
    private static func orderedPlays(_ input: [SportsJSON]) -> [Play] {
        var order: [String] = []
        var unique: [String: SportsJSON] = [:]
        for play in input where play.isObject {
            let text = play["text"].string?.nilIfEmpty ?? play["shortText"].string?.nilIfEmpty
            guard let text else { continue }
            let key = play["id"].textOrNil ?? "\(play["period"]["number"].text)|\(play["clock"]["displayValue"].text)|\(text)"
            if unique[key] == nil { order.append(key) }
            unique[key] = play
        }
        let plays = order.enumerated().map { (offset: $0.offset, play: Play(id: $0.element, json: unique[$0.element]!)) }
        return plays.sorted { a, b in
            if let x = a.play.json["sequenceNumber"].looseNumber, let y = b.play.json["sequenceNumber"].looseNumber, x != y { return x < y }
            let px = boundedInt(a.play.json["period"]["number"], 1...20) ?? 0, py = boundedInt(b.play.json["period"]["number"], 1...20) ?? 0
            if px != py { return px < py }
            if let cx = clockSeconds(a.play.json), let cy = clockSeconds(b.play.json), cx != cy { return cx > cy }
            return a.offset < b.offset
        }.map(\.play)
    }

    static func footballEvents(_ data: SportsJSON) -> [SportsMatchEvent] {
        var plays = data["drives"]["previous"].array.flatMap { $0["plays"].array }
        plays.append(contentsOf: data["drives"]["current"]["plays"].array)
        let drivePlays = orderedPlays(plays)
        let ordered = drivePlays.isEmpty ? orderedPlays(data["scoringPlays"].array) : drivePlays
        return ordered.suffix(80).map { play in
            let p = play.json
            let period = boundedInt(p["period"]["number"], 1...20)
            let periodText = period.map { $0 <= 4 ? "Q\($0)" : "OT\($0 - 4)" } ?? ""
            let clock = p["clock"]["displayValue"].string?.nilIfEmpty
            return SportsMatchEvent(
                id: play.id,
                time: [periodText.nilIfEmpty, clock].compactMap { $0 }.joined(separator: " · "),
                kind: .other,
                text: p["text"].string?.nilIfEmpty ?? p["shortText"].string ?? "",
                teamID: p["team"]["id"].textOrNil
                    ?? p["teamParticipants"].array.first { $0["type"].string == "offense" }?["id"].textOrNil
                    ?? p["start"]["team"]["id"].textOrNil,
                participant: p["participants"][0]["athlete"]["displayName"].string?.nilIfEmpty)
        }
    }

    /// A reported end-of-play state is a snapshot, never a projection of live movement.
    static func footballSituation(_ data: SportsJSON) -> SportsFootballSituation? {
        let header = data["header"]["competitions"][0]
        guard header["status"]["type"]["state"].string == "in" else { return nil }
        let direct = data["situation"].exists ? data["situation"] : header["situation"]
        let lastPlay = orderedPlays(data["drives"]["current"]["plays"].array).last?.json
        let value = direct.exists ? direct : (lastPlay?["end"] ?? .null)
        guard value.exists, let down = boundedInt(value["down"], 1...4) else { return nil }
        return SportsFootballSituation(
            down: down,
            distance: boundedInt(value["distance"], 0...100),
            possessionTeamID: value["possession"]["id"].textOrNil ?? value["possession"].textOrNil ?? value["team"]["id"].textOrNil,
            yardLineText: value["possessionText"].string?.nilIfEmpty,
            clock: (direct.exists ? header["status"]["displayClock"].string : lastPlay?["clock"]["displayValue"].string)?.nilIfEmpty,
            period: boundedInt(direct.exists ? header["status"]["period"] : (lastPlay?["period"]["number"] ?? .null), 1...20),
            yard: value["yardLine"].number.flatMap { (0...100).contains($0) ? $0 : nil },
            text: value["downDistanceText"].string?.nilIfEmpty,
            isRedZone: value["isRedZone"].isTrue || (value["yardsToEndzone"].number.map { $0 > 0 && $0 <= 20 } ?? false),
            homeTimeouts: boundedInt(value["homeTimeouts"], 0...3), awayTimeouts: boundedInt(value["awayTimeouts"], 0...3))
    }

    // MARK: Combat and tennis (built from the scoreboard: neither has a summary feed)

    static func combatDetail(scoreboard data: SportsJSON, league def: SportsLeague, id: String) -> (detail: SportsMatchDetail, homeID: String, awayID: String)? {
        let parts = id.split(separator: "|", maxSplits: 1).map(String.init)
        guard parts.count == 2,
              let event = data["events"].array.first(where: { $0["id"].text == parts[0] }),
              let comp = event["competitions"].array.first(where: { $0["id"].text == parts[1] }) else { return nil }
        let cs = comp["competitors"].array
        let ordered: [SportsJSON]
        if cs.contains(where: { $0["type"].string == "athlete" }) {
            ordered = cs.enumerated().sorted { a, b in
                let x = a.element["order"].looseNumber.flatMap { $0 == 0 ? nil : $0 } ?? 99
                let y = b.element["order"].looseNumber.flatMap { $0 == 0 ? nil : $0 } ?? 99
                return x == y ? a.offset < b.offset : x < y
            }.map(\.element)
        } else {
            ordered = cs
        }
        guard ordered.count >= 2 else { return nil }
        let homeRaw = ordered[0], awayRaw = ordered[1]
        func side(_ c: SportsJSON) -> SportsSide {
            var s = SportsSide()
            s.id = c["id"].text
            s.name = c["athlete"]["displayName"].string ?? ""
            s.abbr = c["athlete"]["shortName"].string ?? ""
            s.score = SportsESPNParser.publishedScore(c["score"])
            s.winner = c["winner"].isTrue
            s.logo = s.id.isEmpty ? "" : "https://a.espncdn.com/i/headshots/mma/players/full/\(s.id).png"
            s.isAthlete = true
            return s
        }
        let type = comp["status"]["type"]
        var game = SportsGame(
            id: id, league: def.tag,
            state: type["state"].string == "in" ? .live : (type["state"].string == "post" ? .post : .pre),
            detail: type["shortDetail"].string?.nilIfEmpty ?? type["detail"].string ?? "",
            home: side(homeRaw), away: side(awayRaw),
            start: SportsDates.parse(comp["date"].string?.nilIfEmpty ?? event["date"].text))
        game.context = SportsEventContext(
            id: parts[0], name: event["name"].string ?? "", round: "", draw: comp["type"]["text"].string ?? "",
            venue: comp["venue"]["fullName"].string ?? "", major: false)
        game.broadcasts = comp["broadcasts"].array.flatMap { $0["names"].array.compactMap(\.string) }

        var detail = SportsMatchDetail(game: game)
        // Only records both fighters publish under the same name are comparable.
        let awayRecords = awayRaw["records"].array
        detail.stats = homeRaw["records"].array.compactMap { record in
            let name = record["name"].text
            guard !name.isEmpty, let other = awayRecords.first(where: { $0["name"].text == name }) else { return nil }
            let mine = record["summary"].text, theirs = other["summary"].text
            guard !mine.isEmpty || !theirs.isEmpty else { return nil }
            return SportsStatRow(label: name == "overall" ? "Overall record" : name, home: mine.nilIfEmpty ?? dash, away: theirs.nilIfEmpty ?? dash)
        }
        return (detail, game.home.id, game.away.id)
    }

    static func fighterProfile(_ d: SportsJSON, id: String) -> SportsFighterProfile {
        SportsFighterProfile(
            age: d["age"].textOrNil ?? "-",
            height: d["displayHeight"].textOrNil ?? "-",
            weight: d["displayWeight"].textOrNil ?? "-",
            reach: d["displayReach"].textOrNil ?? "-",
            stance: d["stance"]["text"].textOrNil ?? "-",
            image: d["images"][0]["href"].string?.nilIfEmpty ?? "https://a.espncdn.com/i/headshots/mma/players/full/\(id).png")
    }

    static func tennisDetail(scoreboard data: SportsJSON, league def: SportsLeague, id: String) -> SportsMatchDetail? {
        let parts = id.split(separator: "|", maxSplits: 1).map(String.init)
        guard parts.count == 2, let event = data["events"].array.first(where: { $0["id"].text == parts[0] }) else { return nil }
        var found: (comp: SportsJSON, draw: String)?
        for grouping in event["groupings"].array {
            if let comp = grouping["competitions"].array.first(where: { $0["id"].text == parts[1] }) {
                found = (comp, grouping["grouping"]["displayName"].string ?? "")
                break
            }
        }
        guard let (comp, drawName) = found else { return nil }
        let sorted = comp["competitors"].array.enumerated().sorted { a, b in
            let x = a.element["order"].looseNumber.flatMap { $0 == 0 ? nil : $0 } ?? 99
            let y = b.element["order"].looseNumber.flatMap { $0 == 0 ? nil : $0 } ?? 99
            return x == y ? a.offset < b.offset : x < y
        }.map(\.element)
        guard sorted.count >= 2 else { return nil }
        let type = comp["status"]["type"]
        let round = comp["round"]["displayName"].string?.nilIfEmpty ?? comp["type"]["text"].string ?? ""
        let tour = event["shortName"].string?.nilIfEmpty ?? event["name"].string ?? ""
        let status = type["shortDetail"].string?.nilIfEmpty ?? type["detail"].string ?? ""
        var game = SportsGame(
            id: id, league: def.tag,
            state: type["state"].string == "in" ? .live : (type["state"].string == "post" ? .post : .pre),
            detail: [tour, round, status].filter { !$0.isEmpty }.joined(separator: " · "),
            home: SportsESPNParser.side(sorted[0], group: "tennis"), away: SportsESPNParser.side(sorted[1], group: "tennis"),
            start: SportsDates.parse(comp["date"].string?.nilIfEmpty ?? event["date"].text))
        game.context = SportsEventContext(
            id: parts[0], name: tour, round: round,
            draw: drawName.nilIfEmpty ?? comp["type"]["text"].string ?? "",
            venue: event["venue"]["displayName"].string ?? "", major: event["major"].isTrue,
            court: comp["court"].string ?? comp["court"]["displayName"].string,
            bestOf: comp["format"]["regulation"]["periods"].looseInt.flatMap { $0 > 0 ? $0 : nil })
        game.broadcasts = comp["broadcasts"].array.flatMap { $0["names"].array.compactMap(\.string) }
        // Set scores are already on each side's `periods`; the header draws them.
        return SportsMatchDetail(game: game)
    }
}
