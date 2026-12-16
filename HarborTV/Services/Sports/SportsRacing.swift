import Foundation

/// One weekend of a racing season.
struct SportsRace: Hashable, Identifiable, Sendable {
    var id: String
    var round: Int?
    var name: String
    var place: String
    var start: Date?
    /// Empty until the race has been run.
    var winner: String
}

struct SportsRacingSeason: Hashable, Sendable {
    var year: Int
    var table: SportsStandingsTable?
    var races: [SportsRace]
}

/// Season pages for Formula 1 (the open Jolpica results) and NASCAR's three series (its own public feeds). The
/// regular scores feed only has the weekends themselves.
enum SportsRacing {
    private static let f1 = "https://api.jolpi.ca/ergast/f1"
    private static let nascar = "https://cf.nascar.com/cacher"
    private static let nascarSeries = ["NASCAR": 1, "NXS": 2, "NCTS": 3]

    static func has(_ leagueTag: String) -> Bool { leagueTag == "F1" || nascarSeries[leagueTag] != nil }

    /// This year's season, or last year's while the new one has nothing yet.
    static func season(_ leagueTag: String) async -> SportsRacingSeason? {
        let year = Calendar.current.component(.year, from: Date())
        for one in [year, year - 1] {
            let found: SportsRacingSeason? = if let series = nascarSeries[leagueTag] {
                await nascarSeason(leagueTag, series: series, year: one)
            } else { await f1Season(one) }
            if let found, found.table != nil || !found.races.isEmpty { return found }
        }
        return nil
    }

    /// A finished race, as a table with one row per driver.
    static func result(_ race: SportsRace, leagueTag: String, year: Int) async -> SportsStandingsTable? {
        if let series = nascarSeries[leagueTag] {
            guard let data = await json("\(nascar)/\(year)/\(series)/\(race.id)/weekend-feed.json") else { return nil }
            let rows = data["weekend_race"][0]["results"].array.filter { ($0["finishing_position"].looseInt ?? 0) > 0 }.map { one in
                row(name: one["driver_fullname"].text, note: join(number(one["car_number"].text), one["team_name"].text),
                    rank: one["finishing_position"].looseInt ?? 0,
                    [("grid", one["starting_position"]), ("laps", one["laps_completed"]), ("led", one["laps_led"]), ("racePoints", one["points_earned"])])
            }
            return table(leagueTag, year: year, columns: [("grid", "Start", "ST"), ("laps", "Laps", "LAPS"), ("led", "Laps led", "LED"), ("racePoints", "Points", "PTS")],
                         groups: [("Result", rows)])
        }
        guard let data = await json("\(f1)/\(year)/\(race.id)/results/?limit=100") else { return nil }
        let rows = data["MRData"]["RaceTable"]["Races"][0]["Results"].array.map { one in
            row(name: driver(one["Driver"]), note: join(one["Constructor"]["name"].text, one["status"].text),
                rank: one["position"].looseInt ?? 0, [("grid", one["grid"]), ("laps", one["laps"]), ("racePoints", one["points"])])
        }
        return table(leagueTag, year: year, columns: [("grid", "Grid", "GRID"), ("laps", "Laps", "LAPS"), ("racePoints", "Points", "PTS")], groups: [("Result", rows)])
    }

    // MARK: Formula 1

    private static func f1Season(_ year: Int) async -> SportsRacingSeason? {
        async let calendar = json("\(f1)/\(year)/?limit=100")
        async let wins = json("\(f1)/\(year)/results/1/?limit=100")
        async let drivers = json("\(f1)/\(year)/driverstandings/?limit=100")
        async let teams = json("\(f1)/\(year)/constructorstandings/?limit=100")
        var winners: [String: String] = [:]
        for race in (await wins)?["MRData"]["RaceTable"]["Races"].array ?? [] {
            winners[race["round"].text] = driver(race["Results"][0]["Driver"])
        }
        let races = ((await calendar)?["MRData"]["RaceTable"]["Races"].array ?? []).map { race in
            let place = race["Circuit"]["Location"], time = race["time"].text
            return SportsRace(id: race["round"].text, round: race["round"].looseInt, name: race["raceName"].text,
                              place: join(race["Circuit"]["circuitName"].text, place["country"].text),
                              start: SportsDates.parse("\(race["date"].text)T\(time.isEmpty ? "12:00:00Z" : time)"), winner: winners[race["round"].text] ?? "")
        }
        func rows(_ data: SportsJSON?, _ key: String, _ make: (SportsJSON) -> (name: String, note: String)) -> [SportsStandingsRow] {
            (data?["MRData"]["StandingsTable"]["StandingsLists"][0][key].array ?? []).enumerated().map { index, one in
                let who = make(one)
                return row(name: who.name, note: who.note, rank: one["position"].looseInt ?? index + 1, [("win", one["wins"]), ("racePoints", one["points"])])
            }
        }
        let people = rows(await drivers, "DriverStandings") { (driver($0["Driver"]), $0["Constructors"].array.last?["name"].text ?? "") }
        let makers = rows(await teams, "ConstructorStandings") { ($0["Constructor"]["name"].text, "") }
        return SportsRacingSeason(year: year, table: table("F1", year: year, columns: [("win", "Wins", "W"), ("racePoints", "Points", "PTS")],
                                                          groups: [("Drivers", people), ("Constructors", makers)]), races: races)
    }

    private static func driver(_ one: SportsJSON) -> String { "\(one["givenName"].text) \(one["familyName"].text)".trimmingCharacters(in: .whitespaces) }

    // MARK: NASCAR

    private static func nascarSeason(_ tag: String, series: Int, year: Int) async -> SportsRacingSeason? {
        async let list = json("\(nascar)/\(year)/race_list_basic.json")
        async let points = json("\(nascar)/\(year)/\(series)/points-feed.json")
        let standings = (await points)?.array ?? []
        var names: [String: String] = [:]
        for one in standings { names[one["driver_id"].text] = one["driver_name"].text }
        let rows = standings.filter { !$0["driver_name"].text.isEmpty }.enumerated().map { index, one in
            row(name: one["driver_name"].text, note: join(number(one["car_no"].text), one["manufacturer"].text), rank: one["position"].looseInt ?? index + 1,
                [("start", one["starts"]), ("win", one["wins"]), ("top5", one["top_5"]), ("top10", one["top_10"]), ("racePoints", one["points"])])
        }
        let races = ((await list)?["series_\(series)"].array ?? []).map { race in
            // A winner outside the points table is still named in the race report: "Name has won the …".
            let report = race["race_comments"].text.components(separatedBy: " has won ")
            let winner = names[race["winner_driver_id"].text] ?? (report.count > 1 && report[0].count < 40 ? report[0] : "")
            let green = race["schedule"].array.first { $0["run_type"].looseInt == 3 }?["start_time_utc"].text ?? ""
            let day = race["race_date"].text.isEmpty ? race["date_scheduled"].text : race["race_date"].text
            return SportsRace(id: race["race_id"].text, round: nil, name: race["race_name"].text, place: race["track_name"].text,
                              start: green.isEmpty ? eastern(day) : SportsDates.parse(green.hasSuffix("Z") ? green : green + "Z"), winner: winner)
        }
        return SportsRacingSeason(year: year, table: table(tag, year: year,
            columns: [("start", "Starts", "ST"), ("win", "Wins", "W"), ("top5", "Top 5", "T5"), ("top10", "Top 10", "T10"), ("racePoints", "Points", "PTS")],
            groups: [("Drivers", rows)]), races: races.sorted { ($0.start ?? .distantFuture) < ($1.start ?? .distantFuture) })
    }

    /// NASCAR writes a bare date in Eastern time.
    private static func eastern(_ value: String) -> Date? {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(identifier: "America/New_York")
        format.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return format.date(from: value)
    }

    // MARK: Shared

    private static func json(_ url: String) async -> SportsJSON? { try? await SportsESPNClient.shared.json(url, timeout: 15) }
    private static func join(_ parts: String...) -> String { parts.filter { !$0.isEmpty }.joined(separator: " · ") }
    private static func number(_ car: String) -> String { car.isEmpty ? "" : "#\(car)" }

    private static func row(name: String, note: String, rank: Int, _ values: [(String, SportsJSON)]) -> SportsStandingsRow {
        // Drivers have no team page here, so there is no id to open.
        SportsStandingsRow(teamID: "", name: name, shortName: name, abbr: "", logo: "", rank: rank, note: note,
                           cells: values.map { SportsStandingsCell(name: $0.0, label: $0.0, abbr: $0.0, value: $0.1.looseNumber, display: $0.1.text) })
    }

    private static func table(_ tag: String, year: Int, columns: [(String, String, String)], groups: [(String, [SportsStandingsRow])]) -> SportsStandingsTable? {
        let filled = groups.filter { !$0.1.isEmpty }
        guard !filled.isEmpty else { return nil }
        return SportsStandingsTable(leagueTag: tag, leagueName: SportsLeagueCatalog.league(tag: tag)?.name ?? tag, sport: "racing", season: String(year),
                                    columns: columns.map { SportsStandingsColumn(name: $0.0, label: $0.1, abbr: $0.2) },
                                    groups: filled.map { SportsStandingsGroup(id: $0.0, name: $0.0, rows: $0.1) })
    }
}
