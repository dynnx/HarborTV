import Foundation

/// The result of loading several leagues at once: what arrived, and which leagues did not answer.
struct SportsBoardSlice: Sendable {
    var games: [SportsGame] = []
    var failedLeagues: [String] = []
    var fetchedAt = Date()
}

/// ESPN's public site API: scoreboards, event summaries, standings, team directories and team schedules.
/// Responses are cached in memory only (never served stale from disk), so a score on screen is one the feed just sent.
actor SportsESPNClient {
    static let shared = SportsESPNClient()

    static let siteBase = "https://site.api.espn.com/apis/site/v2/sports"
    static let standingsBase = "https://site.web.api.espn.com/apis/v2/sports"
    static let athletesBase = "https://sports.core.api.espn.com/v2/sports/mma/leagues/ufc/athletes"

    /// Upstream cadences (ms there, seconds here).
    static let liveTTL: TimeInterval = 10
    static let datedTTL: TimeInterval = 120
    static let calendarTTL: TimeInterval = 15 * 60
    static let standingsTTL: TimeInterval = 300
    static let scheduleTTL: TimeInterval = 180
    static let teamsTTL: TimeInterval = 24 * 3600
    private static let concurrency = 8
    private static let cacheCap = 700

    private struct Entry<Value> {
        var at: Date
        var value: Value
    }

    private var boards: [String: Entry<[SportsGame]>] = [:]
    private var boardOrder: [String] = []
    private var boardTasks: [String: Task<[SportsGame], Error>] = [:]
    private var standings: [String: Entry<SportsStandingsTable?>] = [:]
    private var teams: [String: Entry<[SportsTeam]>] = [:]
    private var schedules: [String: Entry<[SportsGame]>] = [:]

    // MARK: Transport

    func json(_ url: String, timeout: TimeInterval = 10) async throws -> SportsJSON {
        try SportsJSON(data: try await HTTP.data(url, timeout: timeout))
    }

    // MARK: Scoreboards

    /// One league's scoreboard. `dates` is "YYYYMMDD" for a day, "YYYYMM" for a month or "YYYY" for a season calendar.
    func scoreboard(_ league: SportsLeague, dates: String, force: Bool = false) async throws -> [SportsGame] {
        let key = "\(league.key)@\(dates)"
        let ttl = dates.count != 8 ? Self.calendarTTL : (dates == SportsDates.stamp(Date()) ? Self.liveTTL : Self.datedTTL)
        if !force, let hit = boards[key], Date().timeIntervalSince(hit.at) < ttl { return hit.value }
        if let running = boardTasks[key] { return try await running.value }

        let url = "\(Self.siteBase)/\(league.path)/scoreboard?dates=\(dates)&limit=\(dates.count == 4 ? 1000 : 200)"
        let task = Task<[SportsGame], Error> {
            if league.isScheduleOnly { return try await SportsScheduleFeeds.shared.games(league, dates: dates) }
            let data = try await self.json(url)
            guard data["events"].isArray else { throw HTTP.Failure.decoding("scoreboard \(league.key)") }
            return SportsESPNParser.games(from: data["events"].array, league: league)
        }
        boardTasks[key] = task
        defer { boardTasks[key] = nil }
        let games = try await task.value
        remember(key, games)
        return games
    }

    private func remember(_ key: String, _ games: [SportsGame]) {
        if boards[key] == nil { boardOrder.append(key) }
        boards[key] = Entry(at: Date(), value: games)
        while boardOrder.count > Self.cacheCap { boards[boardOrder.removeFirst()] = nil }
    }

    /// Several leagues for the same dates, at most eight requests in flight. A league that fails is reported, not guessed.
    func board(_ leagues: [SportsLeague], dates: String, force: Bool = false) async -> SportsBoardSlice {
        var slice = SportsBoardSlice()
        await withTaskGroup(of: (String, [SportsGame]?).self) { group in
            var pending = leagues.makeIterator()
            var running = 0
            func add(_ league: SportsLeague) {
                group.addTask { (league.key, try? await self.scoreboard(league, dates: dates, force: force)) }
            }
            while running < Self.concurrency, let league = pending.next() { add(league); running += 1 }
            for await (key, games) in group {
                if let games { slice.games.append(contentsOf: games) } else { slice.failedLeagues.append(key) }
                if let league = pending.next() { add(league) }
            }
        }
        slice.games = SportsESPNParser.sorted(slice.games)
        slice.fetchedAt = Date()
        return slice
    }

    // MARK: Match detail

    /// Everything the feed publishes about one game. Nil when the event has no summary.
    func summary(for game: SportsGame) async throws -> SportsMatchDetail? {
        guard let def = game.leagueDef, !def.isScheduleOnly else { return nil }
        if def.group == "combat" { return try await combatSummary(def, game: game) }
        if def.group == "tennis", game.id.contains("|") { return try await tennisSummary(def, game: game) }
        let data = try await json("\(Self.siteBase)/\(def.path)/summary?event=\(game.id)")
        return SportsSummaryParser.teamSummary(data, league: def, eventID: game.id)
    }

    private func combatSummary(_ def: SportsLeague, game: SportsGame) async throws -> SportsMatchDetail? {
        let year = Calendar.current.component(.year, from: game.start ?? Date())
        let data = try await json("\(Self.siteBase)/\(def.path)/scoreboard?dates=\(year)&limit=1000")
        guard let found = SportsSummaryParser.combatDetail(scoreboard: data, league: def, id: game.id) else { return nil }
        var detail = found.detail
        async let home = fighter(found.homeID)
        async let away = fighter(found.awayID)
        detail.homeProfile = await home
        detail.awayProfile = await away
        return detail
    }

    private func fighter(_ id: String) async -> SportsFighterProfile? {
        guard !id.isEmpty, let data = try? await json("\(Self.athletesBase)/\(id)", timeout: 8) else { return nil }
        return SportsSummaryParser.fighterProfile(data, id: id)
    }

    private func tennisSummary(_ def: SportsLeague, game: SportsGame) async throws -> SportsMatchDetail? {
        let anchor = game.start ?? Date()
        var lastError: Error?
        // A scoreboard lists the whole tournament; the feed refuses date ranges, so the month is the fallback.
        for query in [SportsDates.stamp(anchor), SportsDates.monthStamp(anchor)] {
            do {
                let data = try await json("\(Self.siteBase)/\(def.path)/scoreboard?dates=\(query)")
                if let detail = SportsSummaryParser.tennisDetail(scoreboard: data, league: def, id: game.id) { return detail }
            } catch {
                lastError = error
            }
        }
        if let lastError { throw lastError }
        return nil
    }

    // MARK: Standings

    func standings(leagueTag: String, season: Int? = nil) async throws -> SportsStandingsTable? {
        guard let def = SportsLeagueCatalog.league(tag: leagueTag), !def.isScheduleOnly else { return nil }
        let key = season.map { "\(leagueTag)@\($0)" } ?? leagueTag
        if let hit = standings[key], Date().timeIntervalSince(hit.at) < Self.standingsTTL { return hit.value }
        let query = season.map { "?season=\($0)" } ?? ""
        let data = try await json("\(Self.standingsBase)/\(def.path)/standings\(query)")
        let table = SportsStandingsParser.table(data, league: def)
        standings[key] = Entry(at: Date(), value: table)
        return table
    }

    // MARK: Teams

    /// A league's team directory, from /teams and, failing that, the current standings.
    func teams(in league: SportsLeague) async throws -> [SportsTeam] {
        if let hit = teams[league.key], Date().timeIntervalSince(hit.at) < Self.teamsTTL { return hit.value }
        if league.isScheduleOnly { return try await scheduleOnlyTeams(league) }
        let cacheFile = "sports-teams-\(league.key)"
        if let saved: [SportsTeam] = DiskCache.data.load([SportsTeam].self, cacheFile, maxAge: Self.teamsTTL), !saved.isEmpty {
            teams[league.key] = Entry(at: Date(), value: saved)
            return saved
        }
        // /teams defaults to 50 and truncates college leagues. Cricket does not expose /teams.
        let urls = league.group == "cricket"
            ? ["\(Self.standingsBase)/\(league.path)/standings", "\(Self.siteBase)/\(league.path)/scoreboard?limit=1000"]
            : ["\(Self.siteBase)/\(league.path)/teams?limit=1000", "\(Self.standingsBase)/\(league.path)/standings"]
        var lastError: Error?
        var answered = false
        for url in urls {
            do {
                let found = SportsTeamParser.teams(try await json(url), league: league)
                answered = true
                if !found.isEmpty {
                    teams[league.key] = Entry(at: Date(), value: found)
                    DiskCache.data.save(cacheFile, found)
                    return found
                }
            } catch {
                lastError = error
            }
        }
        if !answered, let lastError { throw lastError }
        return []
    }

    /// Everyone in the rounds that are loaded; these feeds have no directory of their own.
    private func scheduleOnlyTeams(_ league: SportsLeague) async throws -> [SportsTeam] {
        var seen = Set<String>()
        return try await SportsScheduleFeeds.shared.games(league, dates: "").flatMap { game in
            [game.home, game.away].compactMap { side in
                side.id.isEmpty || side.name.isEmpty || !seen.insert(side.id).inserted ? nil
                    : SportsTeam(id: side.id, leagueKey: league.key, group: league.group, name: side.name, abbr: side.abbr, logo: side.logo)
            }
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// A team's season: past results and coming fixtures.
    func schedule(teamID: String, league: SportsLeague) async throws -> [SportsGame] {
        if league.isScheduleOnly {
            return SportsESPNParser.sorted(try await SportsScheduleFeeds.shared.games(league, dates: "").filter { $0.home.id == teamID || $0.away.id == teamID })
        }
        let key = "\(league.key):\(teamID)"
        if let hit = schedules[key], Date().timeIntervalSince(hit.at) < Self.scheduleTTL { return hit.value }
        let url = "\(Self.siteBase)/\(league.path)/teams/\(teamID)/schedule"
        var games = SportsTeamParser.schedule(try await json(url), league: league)
        // Soccer lists only results there; the coming matches are a separate answer.
        if league.group == "soccer", let next = try? await json("\(url)?fixture=true") {
            let known = Set(games.map(\.id))
            games += SportsTeamParser.schedule(next, league: league).filter { !known.contains($0.id) }
        }
        if games.isEmpty {
            let year = Calendar.current.component(.year, from: Date())
            games = SportsTeamParser.schedule(try await json("\(url)?season=\(year)"), league: league)
        }
        games = SportsESPNParser.sorted(games)
        schedules[key] = Entry(at: Date(), value: games)
        return games
    }
}
