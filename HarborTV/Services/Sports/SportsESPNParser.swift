import Foundation

/// Turns ESPN scoreboard events into `SportsGame`s. Only published values are kept; nothing is inferred.
enum SportsESPNParser {
    // MARK: Scores

    /// A score as published: a string, a number, or an object with displayValue/value.
    static func publishedScore(_ value: SportsJSON) -> String {
        if let s = value.string { return s }
        if let n = value.number { return SportsJSON.format(n) }
        if value.isObject {
            let display = value["displayValue"]
            return publishedScore(display.exists ? display : value["value"])
        }
        return ""
    }

    static func periods(_ competitor: SportsJSON) -> [SportsPeriodScore] {
        competitor["linescores"].array.prefix(30).enumerated().compactMap { index, line in
            guard line.isObject else { return nil }
            let display = line["displayValue"]
            var value = publishedScore(display.exists ? display : line["value"])
            // Cricket writes an innings as "205/8 (20 ov)", and lists the other side's innings with no score.
            if value.isEmpty { value = line["score"].text }
            guard !value.isEmpty else { return nil }
            let period = line["period"].looseNumber.flatMap { $0 > 0 ? Int($0) : nil } ?? index + 1
            return SportsPeriodScore(period: period, value: value, winner: line["winner"].bool,
                                     tiebreak: publishedScore(line["tiebreak"]).nilIfEmpty,
                                     hits: line["hits"].looseInt, errors: line["errors"].looseInt)
        }
    }

    /// An athlete headshot ESPN actually hosts (other hosts publish placeholders).
    static func portrait(_ value: SportsJSON) -> String {
        let text = value.text
        guard let url = URL(string: text), url.scheme == "https", url.host == "a.espncdn.com", url.port == nil else { return "" }
        let path = url.path.lowercased()
        guard path.hasPrefix("/i/headshots/"), path.contains("/players/"),
              path.hasSuffix(".png") || path.hasSuffix(".jpg") || path.hasSuffix(".jpeg") || path.hasSuffix(".webp") else { return "" }
        return text
    }

    private static func ordinal(_ value: Int) -> String {
        let teen = value % 100
        if (11...13).contains(teen) { return "\(value)th" }
        switch value % 10 {
        case 1: return "\(value)st"
        case 2: return "\(value)nd"
        case 3: return "\(value)rd"
        default: return "\(value)th"
        }
    }

    // MARK: Sides

    static func side(_ c: SportsJSON, group: String) -> SportsSide {
        let team = c["team"], athlete = c["athlete"], roster = c["roster"]
        var side = SportsSide()

        var score = publishedScore(c["score"])
        if score.isEmpty, group == "tennis" {
            let sets = c["linescores"].array
            score = sets.isEmpty ? "" : String(sets.filter { $0["winner"].isTrue }.count)
        }
        if score.isEmpty, SportsLeagueCatalog.fieldGroups.contains(group), let order = c["order"].int {
            score = ordinal(order)
        }
        side.score = score
        side.winner = c["winner"].isTrue
        side.periods = periods(c)
        if group == "tennis" {
            side.currentPoint = publishedScore(c["currentScore"]).nilIfEmpty
            side.serving = c["possession"].bool
        }

        // The provider's overall record, not a home/away split.
        let overall = c["records"].array.prefix(12).first { $0["type"].string == "total" || $0["name"].string == "overall" }
        side.record = overall.map { String($0["summary"].text.prefix(40)) }?.nilIfEmpty
        // ESPN uses 99 as its unranked sentinel; curated polls hold the top 25.
        if let rank = c["curatedRank"]["current"].looseInt, rank > 0, rank <= 25 { side.rank = rank }

        if c["type"].string == "athlete" {
            let headshotRaw = athlete["headshot"].isObject ? athlete["headshot"]["href"] : athlete["headshot"]
            var logo = portrait(headshotRaw)
            if logo.isEmpty, athlete["flag"].isObject { logo = athlete["flag"]["href"].string ?? "" }
            if portrait(SportsJSON(logo)).isEmpty, group == "combat", !c["id"].text.isEmpty {
                logo = "https://a.espncdn.com/i/headshots/mma/players/full/\(c["id"].text).png"
            }
            side.id = athlete["id"].string ?? c["id"].text
            side.name = athlete["displayName"].string ?? athlete["fullName"].string ?? ""
            side.abbr = athlete["shortName"].string ?? ""
            side.logo = logo
            side.isAthlete = true
            return side
        }

        // A doubles pair arrives with no team object, carrying a roster instead.
        let pairName = roster["displayName"].string?.trimmingCharacters(in: .whitespaces) ?? ""
        if !pairName.isEmpty {
            let members: [SportsSideMember] = roster["athletes"].array.compactMap { entry in
                let person = entry["athlete"].exists ? entry["athlete"] : entry
                let name = (person["displayName"].string ?? person["fullName"].string ?? "").trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty else { return nil }
                return SportsSideMember(id: person["id"].text, name: name, flag: person["flag"]["href"].string ?? "")
            }
            side.id = c["id"].text
            side.name = pairName
            side.abbr = roster["shortDisplayName"].string ?? ""
            side.logo = members.first?.flag ?? ""
            side.members = members
            side.isAthlete = true
            return side
        }

        side.id = team["id"].text
        side.name = team["displayName"].string ?? team["name"].string ?? ""
        side.abbr = team["abbreviation"].string ?? ""
        side.logo = team["logo"].string ?? ""
        side.color = team["color"].text
        side.altColor = team["alternateColor"].text
        return side
    }

    // MARK: Events

    private static let minorTennis = try! NSRegularExpression(pattern: "challenger|itf|futures|utr", options: .caseInsensitive)
    private static let womensDraw = try! NSRegularExpression(pattern: "^women['’]?s", options: .caseInsensitive)
    private static let mensDraw = try! NSRegularExpression(pattern: "^men['’]?s", options: .caseInsensitive)

    private static func test(_ regex: NSRegularExpression, _ s: String) -> Bool {
        regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    private static func typeAbbreviation(_ comp: SportsJSON) -> String {
        (comp["type"]["abbreviation"].string ?? "").uppercased()
    }

    static func games(from events: [SportsJSON], league def: SportsLeague) -> [SportsGame] {
        var out: [SportsGame] = []
        let group = def.group
        let isField = SportsLeagueCatalog.fieldGroups.contains(group)

        for ev in events where ev.isObject {
            if group == "tennis", test(minorTennis, ev["name"].text) { continue }

            var flat: [(comp: SportsJSON, draw: String)] = []
            for grouping in ev["groupings"].array {
                let draw = grouping["grouping"]["displayName"].string ?? ""
                // Major tournaments publish both tours in each scoreboard response.
                if group == "tennis",
                   (def.path == "tennis/atp" && test(womensDraw, draw)) || (def.path == "tennis/wta" && test(mensDraw, draw)) {
                    continue
                }
                for comp in grouping["competitions"].array { flat.append((comp, draw)) }
            }
            let grouped = !flat.isEmpty
            let all: [(comp: SportsJSON, draw: String)] = grouped ? flat : ev["competitions"].array.map { ($0, "") }
            if all.isEmpty { continue }

            var chosen: [(comp: SportsJSON, draw: String)] = (group == "combat" || group == "tennis") ? all : []
            if chosen.isEmpty, group != "tennis" {
                var pick = all.first { $0.comp["featured"].isTrue }
                if pick == nil, def.key == "F1" || def.key == "NASCAR" {
                    let race = all.first { let t = typeAbbreviation($0.comp); return t == "RACE" || t == "R" || t.contains("MAIN") }
                    let qual = all.first { let t = typeAbbreviation($0.comp); return t.contains("QUAL") || t == "Q" }
                    let sprint = all.first { let t = typeAbbreviation($0.comp); return t.contains("SPRINT") || t == "S" }
                    pick = race ?? qual ?? sprint ?? all.last
                } else {
                    pick = pick ?? all.first
                }
                if let pick { chosen.append(pick) }
            }

            for (comp, draw) in chosen {
                let cs = comp["competitors"].array
                if cs.count < 2, !isField { continue }

                let home: SportsJSON?, away: SportsJSON?
                if cs.contains(where: { $0["type"].string == "athlete" }) {
                    let sorted = cs.enumerated().sorted { a, b in
                        let x = a.element["order"].looseNumber ?? 99, y = b.element["order"].looseNumber ?? 99
                        return x == y ? a.offset < b.offset : x < y
                    }.map(\.element)
                    home = sorted.first
                    away = sorted.count > 1 ? sorted[1] : nil
                } else {
                    home = cs.first { $0["homeAway"].string == "home" } ?? cs.first
                    away = cs.first { $0["homeAway"].string == "away" } ?? (cs.count > 1 ? cs[1] : nil)
                }
                if home == nil || away == nil, !isField { continue }

                let type = comp["status"]["type"]
                let state: SportsGameState = type["state"].string == "in" ? .live : (type["state"].string == "post" ? .post : .pre)

                // Negative ids are ESPN's "to be decided" placeholders.
                if (home?["id"].text ?? "").hasPrefix("-"), (away?["id"].text ?? "").hasPrefix("-") { continue }

                let homeSide = home.map { side($0, group: group) } ?? SportsSide()
                let awaySide = away.map { side($0, group: group) } ?? SportsSide()
                if group == "tennis" {
                    let bad: (String) -> Bool = { name in
                        let t = name.trimmingCharacters(in: .whitespaces)
                        return t.isEmpty || t.lowercased() == "tbd"
                    }
                    if bad(homeSide.name) || bad(awaySide.name) { continue }
                }

                let eventID = ev["id"].text
                let id = (group == "combat" || group == "tennis") ? "\(eventID)|\(comp["id"].text)" : (eventID.isEmpty ? "\(def.key)-\(out.count)" : eventID)
                let round = comp["round"]["displayName"].string ?? ""
                let venue = comp["venue"]["fullName"].string?.nilIfEmpty ?? ev["venue"]["displayName"].string?.nilIfEmpty ?? ""
                let contextual = group == "tennis" || group == "combat" || isField

                var field: [SportsSide] = []
                if isField, cs.count > 2 {
                    field = cs.enumerated().sorted { a, b in
                        let x = a.element["order"].looseNumber ?? 999, y = b.element["order"].looseNumber ?? 999
                        return x == y ? a.offset < b.offset : x < y
                    }
                    .map { side($0.element, group: group) }
                    .filter { !$0.name.trimmingCharacters(in: .whitespaces).isEmpty }
                }

                var context: SportsEventContext?
                if contextual || !venue.isEmpty || !round.isEmpty {
                    context = SportsEventContext(
                        id: eventID,
                        name: contextual ? (ev["name"].string?.nilIfEmpty ?? ev["shortName"].string ?? "") : "",
                        round: round,
                        draw: grouped ? draw : (comp["type"]["text"].string ?? ""),
                        venue: venue,
                        major: ev["major"].isTrue)
                }

                let dateText = comp["date"].string?.nilIfEmpty ?? ev["date"].string ?? ""
                let start = SportsDates.start(dateText, timeValid: comp["timeValid"])
                out.append(SportsGame(
                    id: id, league: def.tag, state: state,
                    detail: type["shortDetail"].string ?? type["detail"].string ?? "",
                    home: homeSide, away: awaySide, field: field,
                    start: start.date,
                    context: context,
                    broadcasts: comp["broadcasts"].array.flatMap { $0["names"].array.compactMap(\.string) },
                    moment: state == .live ? moment(comp["situation"], group: group, home: homeSide, away: awaySide) : nil,
                    timeSet: start.set,
                    clips: SportsClipParser.clips(comp["highlights"].array, league: def.tag, gameUID: "\(def.tag):\(id)")))
            }
        }
        return out
    }

    private static func moment(_ s: SportsJSON, group: String, home: SportsSide, away: SportsSide) -> String? {
        guard s.isObject else { return nil }
        switch group {
        case "football":
            guard let down = s["shortDownDistanceText"].textOrNil ?? s["downDistanceText"].textOrNil else { return nil }
            let id = s["possession"].text
            let team = id == home.id ? home.shortName : (id == away.id ? away.shortName : nil)
            return [team, down, s["possessionText"].textOrNil].compactMap { $0 }.joined(separator: " · ")
        case "baseball", "softball":
            guard let outs = s["outs"].looseInt else { return nil }
            let bases = [("onFirst", "1st"), ("onSecond", "2nd"), ("onThird", "3rd")].filter { s[$0.0].isTrue || s[$0.0].isObject }.map(\.1)
            let on = bases.count == 3 ? "bases loaded" : (bases.isEmpty ? "bases empty" : "on \(bases.joined(separator: " and "))")
            return "\(outs) out\(outs == 1 ? "" : "s") · \(on)"
        case "basketball", "hockey":
            return s["lastPlay"]["text"].textOrNil
        default: return nil
        }
    }

    /// Live first, then upcoming soonest first, then results newest first.
    static func sorted(_ games: [SportsGame]) -> [SportsGame] {
        games.sorted { a, b in
            if a.state.sortRank != b.state.sortRank { return a.state.sortRank < b.state.sortRank }
            if a.startMs != b.startMs { return a.state == .post ? a.startMs > b.startMs : a.startMs < b.startMs }
            return a.uid < b.uid
        }
    }
}
