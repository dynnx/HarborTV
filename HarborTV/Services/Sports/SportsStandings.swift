import Foundation

/// Parses ESPN's standings feed into ordered tables. Columns are whatever the feed publishes for the sport.
enum SportsStandingsParser {
    private static let columnOrder = [
        "rank", "playoffSeed", "gamesPlayed", "matchesPlayed", "wins", "gamesWon", "matchesWon", "ties", "gamesDrawn",
        "tiegames", "matchesDraw", "matchesTied", "losses", "gamesLost", "matchesLost", "otLosses", "overtimeLosses",
        "OTLosses", "noresult", "pointsFor", "pointsAgainst", "pointDifferential", "pointsDifference", "differential",
        "points", "matchPoints", "championshipPts", "ppg", "winPercent", "gamesBehind", "streak", "overall", "Total",
    ]

    /// The handful of columns that fit beside a team on a TV row, best first, per what the table offers.
    static func compactColumns(_ table: SportsStandingsTable, limit: Int = 8) -> [SportsStandingsColumn] {
        let preferred: [[String]] = [
            ["gamesPlayed", "matchesPlayed"], ["wins", "gamesWon", "matchesWon"],
            ["ties", "gamesDrawn", "tiegames", "matchesDraw", "matchesTied"], ["losses", "gamesLost", "matchesLost"],
            ["otLosses", "overtimeLosses", "OTLosses"], ["pointDifferential", "pointsDifference", "differential"],
            ["points", "matchPoints", "championshipPts"], ["winPercent"], ["gamesBehind"], ["streak"],
        ]
        var out: [SportsStandingsColumn] = []
        for names in preferred {
            if let column = table.columns.first(where: { names.contains($0.name) }) { out.append(column) }
            if out.count == limit { break }
        }
        return out.isEmpty ? Array(table.columns.prefix(limit)) : out
    }

    private static func cell(_ raw: SportsJSON) -> SportsStandingsCell? {
        let name = raw["name"].text
        guard !name.isEmpty else { return nil }
        let value = raw["value"].number
        let display = raw["displayValue"].text
        if display.isEmpty, value == nil { return nil }
        return SportsStandingsCell(
            name: name,
            label: raw["displayName"].textOrNil ?? raw["shortDisplayName"].textOrNil ?? name,
            abbr: raw["abbreviation"].textOrNil ?? raw["shortDisplayName"].textOrNil ?? name,
            value: value,
            display: display.isEmpty ? (value.map(SportsJSON.format) ?? "") : display)
    }

    private static func pickNumber(_ cells: [SportsStandingsCell], _ names: [String]) -> Double? {
        for name in names {
            guard let cell = cells.first(where: { $0.name == name }) else { continue }
            if let value = cell.value { return value }
            if let parsed = Double(cell.display.replacingOccurrences(of: "+", with: "").replacingOccurrences(of: ",", with: "")) { return parsed }
        }
        return nil
    }

    private static func row(_ entry: SportsJSON, index: Int) -> SportsStandingsRow? {
        let team = entry["team"], athlete = entry["athlete"]
        let isAthlete = team["displayName"].text.isEmpty && team["name"].text.isEmpty && !athlete["displayName"].text.isEmpty
        let subject = isAthlete ? athlete : team
        let name = subject["displayName"].textOrNil ?? subject["name"].text
        guard !name.isEmpty else { return nil }
        let cells = entry["stats"].array.compactMap(cell)
        let seeded = pickNumber(cells, ["rank", "playoffSeed"])
        let logo = isAthlete
            ? (subject["headshot"]["href"].textOrNil ?? subject["flag"]["href"].text)
            : (team["logo"].textOrNil ?? subject["logos"][0]["href"].text)
        return SportsStandingsRow(
            teamID: subject["id"].text, name: name,
            shortName: subject["shortDisplayName"].textOrNil ?? subject["shortName"].textOrNil ?? name,
            abbr: subject["abbreviation"].text, logo: logo,
            rank: seeded.flatMap { $0 > 0 ? Int($0) : nil } ?? index + 1,
            note: entry["note"]["description"].text, cells: cells)
    }

    private static func group(id: String, name: String, standings: SportsJSON, index: Int, fallback: String) -> SportsStandingsGroup? {
        let rows = standings["entries"].array.enumerated().compactMap { row($0.element, index: $0.offset) }
            .enumerated().sorted { a, b in a.element.rank == b.element.rank ? a.offset < b.offset : a.element.rank < b.element.rank }
            .map(\.element)
        guard !rows.isEmpty else { return nil }
        return SportsStandingsGroup(id: id.isEmpty ? String(index) : id, name: name.isEmpty ? fallback : name, rows: rows)
    }

    static func table(_ data: SportsJSON, league def: SportsLeague) -> SportsStandingsTable? {
        let leagueName = data["name"].textOrNil ?? data["abbreviation"].textOrNil ?? def.name
        let children = data["children"].array
        var firstStandings = children.first?["standings"] ?? .null
        var groups = children.enumerated().compactMap { index, child in
            group(id: child["id"].text, name: child["name"].textOrNil ?? child["abbreviation"].text,
                  standings: child["standings"], index: index, fallback: leagueName)
        }
        if groups.isEmpty {
            let flat = data["standings"]
            firstStandings = flat
            groups = [group(id: flat["id"].text, name: leagueName, standings: flat, index: 0, fallback: leagueName)].compactMap { $0 }
        }
        guard !groups.isEmpty else { return nil }

        var seen = Set<String>()
        var columns: [SportsStandingsColumn] = []
        for g in groups {
            for r in g.rows {
                for c in r.cells where seen.insert(c.name).inserted {
                    columns.append(SportsStandingsColumn(name: c.name, label: c.label, abbr: c.abbr))
                }
            }
        }
        func order(_ name: String) -> Int { columnOrder.firstIndex(of: name) ?? columnOrder.count }
        columns = columns.enumerated().sorted { a, b in
            order(a.element.name) == order(b.element.name) ? a.offset < b.offset : order(a.element.name) < order(b.element.name)
        }.map(\.element)

        let season = data["season"]
        return SportsStandingsTable(
            leagueTag: def.tag, leagueName: leagueName, sport: def.group,
            season: season["displayName"].textOrNil ?? firstStandings["seasonDisplayName"].textOrNil ?? season["year"].text,
            columns: columns, groups: groups)
    }
}

/// Team directories and team schedules.
enum SportsTeamParser {
    static func teams(_ data: SportsJSON, league: SportsLeague) -> [SportsTeam] {
        var found: [String: SportsTeam] = [:]
        func add(_ value: SportsJSON) {
            let team = value["team"].exists ? value["team"] : value
            let id = team["id"].text
            let name = team["displayName"].textOrNil ?? team["name"].text
            guard !id.isEmpty, !name.isEmpty, found[id] == nil, found.count < 2000 else { return }
            let logo = team["logo"].textOrNil ?? team["logos"][0]["href"].text
            found[id] = SportsTeam(id: id, leagueKey: league.key, group: league.group, name: name,
                                   abbr: team["abbreviation"].text,
                                   logo: logo.lowercased().hasPrefix("http") ? logo : "")
        }
        func visit(_ value: SportsJSON, depth: Int) {
            if depth > 8 { return }
            value["teams"].array.forEach(add)
            value["standings"]["entries"].array.forEach(add)
            for key in ["sports", "leagues", "children"] {
                for child in value[key].array { visit(child, depth: depth + 1) }
            }
        }
        visit(data, depth: 0)
        return found.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func schedule(_ data: SportsJSON, league: SportsLeague) -> [SportsGame] {
        data["events"].array.compactMap { ev in
            let comp = ev["competitions"][0]
            guard comp.exists else { return nil }
            let cs = comp["competitors"].array
            guard let home = cs.first(where: { $0["homeAway"].string == "home" }) ?? cs.first,
                  let away = cs.first(where: { $0["homeAway"].string == "away" }) ?? (cs.count > 1 ? cs[1] : nil) else { return nil }
            let id = ev["id"].textOrNil ?? comp["id"].text
            guard !id.isEmpty else { return nil }
            let type = comp["status"]["type"]
            func side(_ c: SportsJSON) -> SportsSide {
                let team = c["team"]
                var s = SportsSide()
                s.id = team["id"].text
                s.name = team["displayName"].textOrNil ?? team["shortDisplayName"].textOrNil ?? team["name"].text
                s.abbr = team["abbreviation"].text
                s.logo = team["logo"].string ?? team["logos"][0]["href"].string ?? ""
                s.score = SportsESPNParser.publishedScore(c["score"])
                s.winner = c["winner"].isTrue || c["score"]["winner"].isTrue
                return s
            }
            let state = type["state"].text
            let venue = comp["venue"]["fullName"].text
            let start = SportsDates.start(ev["date"].textOrNil ?? comp["date"].text, timeValid: comp["timeValid"])
            return SportsGame(
                id: id, league: league.tag, state: state == "in" ? .live : (state == "post" ? .post : .pre),
                detail: type["shortDetail"].textOrNil ?? type["detail"].textOrNil ?? type["description"].text,
                home: side(home), away: side(away),
                start: start.date,
                context: venue.isEmpty ? nil : SportsEventContext(id: id, name: "", round: "", draw: "", venue: venue, major: false),
                timeSet: start.set)
        }
    }
}
