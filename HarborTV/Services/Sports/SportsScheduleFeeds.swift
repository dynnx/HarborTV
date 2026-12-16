import Foundation

extension SportsLeague {
    /// Leagues ESPN doesn't carry. Their feed is a schedule with final scores: no live score, table or line-ups.
    var isScheduleOnly: Bool { !path.contains("/") }
}

/// Schedules for the leagues outside ESPN: TheSportsDB's public feed, and the calendars Matchroom, Queensberry and ONE publish.
actor SportsScheduleFeeds {
    static let shared = SportsScheduleFeeds()

    private struct Window: Codable { var events: [SportsDBEvent]; var at: Date }
    private var windows: [String: Window] = [:]
    private var tasks: [String: Task<[SportsDBEvent], Error>] = [:]
    private var pages: [String: (at: Date, games: [SportsGame])] = [:]

    enum Failure: Error { case stillLoading, unreadable }

    /// Games for "YYYYMMDD", "YYYYMM" or "YYYY", in the viewer's calendar.
    func games(_ league: SportsLeague, dates: String) async throws -> [SportsGame] {
        let all: [SportsGame]
        switch league.path {
        case "official-boxing": all = try await boxing()
        case "official-one": all = try await one()
        default:
            let events = try await window(league)
            all = events.compactMap { $0.game(league) }
            if dates.count == 8, !all.contains(where: { Self.matches($0, dates) }), Self.isOutside(dates, all) {
                return try await day(dates, league).compactMap { $0.game(league) }.filter { Self.matches($0, dates) }
            }
        }
        return all.filter { Self.matches($0, dates) }
    }

    private static func matches(_ game: SportsGame, _ dates: String) -> Bool {
        game.start.map { SportsDates.stamp($0).hasPrefix(dates) } ?? false
    }
    private static func isOutside(_ day: String, _ games: [SportsGame]) -> Bool {
        let days = games.compactMap { $0.start.map { SportsDates.stamp($0) } }
        guard let first = days.min(), let last = days.max() else { return true }
        return day < first || day > last
    }

    // MARK: TheSportsDB

    private static let db = "https://www.thesportsdb.com/api/v1/json/123"
    /// The public key answers a short burst and then about one question every three seconds.
    private var tokens = 8.0
    private var refilled = Date()
    private var blockedUntil = Date.distantPast

    private func ask(_ query: String) async throws -> SportsJSON {
        while true {
            let now = Date()
            tokens = min(8, tokens + now.timeIntervalSince(refilled) / 3)
            refilled = now
            if now >= blockedUntil, tokens >= 1 { tokens -= 1; break }
            try await Task.sleep(for: .seconds(max(1, min(20, blockedUntil.timeIntervalSince(now)))))
        }
        do { return try SportsJSON(data: await HTTP.data("\(Self.db)/\(query)", ttl: 600, timeout: 12)) }
        catch let error as HTTP.Failure where error.statusCode == 429 {
            blockedUntil = Date().addingTimeInterval(60)
            tokens = 0
            throw error
        }
    }

    /// A club's entry, for its page.
    func club(named name: String) async throws -> SportsJSON {
        let query = name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? name
        return try await ask("searchteams.php?t=\(query)")
    }
    func venue(id: String) async throws -> SportsJSON { try await ask("lookupvenue.php?id=\(id)") }

    private func events(_ query: String) async throws -> [SportsDBEvent] {
        try await ask(query)["events"].array.prefix(200).compactMap(SportsDBEvent.init)
    }

    /// One day, when it lies outside what is already loaded. The feed lists at most three games; their rounds fill in the rest.
    private func day(_ stamp: String, _ league: SportsLeague) async throws -> [SportsDBEvent] {
        let iso = "\(stamp.prefix(4))-\(stamp.dropFirst(4).prefix(2))-\(stamp.suffix(2))"
        var found = try await events("eventsday.php?d=\(iso)&l=\(league.path)").filter { $0.league == league.path }
        if found.count >= 3, let first = found.first, first.round > 0 {
            found += (try? await events("eventsround.php?id=\(league.path)&r=\(first.round)&s=\(first.season)")) ?? []
        }
        return Self.unique(found)
    }

    /// The rounds around now: about a week either side. Kept for half an hour, and on disk for the next launch.
    private func window(_ league: SportsLeague) async throws -> [SportsDBEvent] {
        let file = "sports-schedule-\(league.path)"
        if windows[league.path] == nil { windows[league.path] = DiskCache.data.load(Window.self, file, maxAge: 12 * 3600) }
        if let hit = windows[league.path], Date().timeIntervalSince(hit.at) < 1800 { return hit.events }
        let task = tasks[league.path] ?? Task {
            defer { tasks[league.path] = nil }
            var found: [SportsDBEvent] = []
            if let next = try await events("eventsnextleague.php?id=\(league.path)").first(where: { $0.league == league.path }) {
                found = [next]
                if next.round > 0 {
                    for round in [next.round, next.round - 1, next.round + 1] where round > 0 {
                        found += try await events("eventsround.php?id=\(league.path)&r=\(round)&s=\(next.season)")
                    }
                }
            } else {
                found = try await events("eventspastleague.php?id=\(league.path)")
            }
            let window = Window(events: Self.unique(found.filter { $0.league == league.path }), at: Date())
            windows[league.path] = window
            DiskCache.data.save(file, window)
            return window.events
        }
        tasks[league.path] = task
        if let old = windows[league.path] { return old.events }
        // The scores of every other league must not wait for this one.
        return try await withThrowingTaskGroup(of: [SportsDBEvent].self) { group in
            group.addTask { try await task.value }
            group.addTask { try await Task.sleep(for: .seconds(6)); throw Failure.stillLoading }
            defer { group.cancelAll() }
            return try await group.next() ?? []
        }
    }

    /// True while a league is still being read, so the page knows to look again soon.
    var isBusy: Bool { !tasks.isEmpty }

    private static func unique(_ events: [SportsDBEvent]) -> [SportsDBEvent] {
        var seen = Set<String>()
        return events.filter { seen.insert($0.id).inserted }
    }

    // MARK: Boxing and ONE

    private func page(_ url: String) async throws -> String {
        let data = try await HTTP.data(url, timeout: 10)
        guard data.count < 2_000_000 else { throw Failure.unreadable }
        return String(decoding: data, as: UTF8.self)
    }

    private func one() async throws -> [SportsGame] {
        if let hit = pages["one"], Date().timeIntervalSince(hit.at) < 1800 { return hit.games }
        let games = SportsFightCalendars.one(try await page("https://www.onefc.com/events/"))
        guard !games.isEmpty else { throw Failure.unreadable }
        pages["one"] = (Date(), games)
        return games
    }

    private func boxing() async throws -> [SportsGame] {
        if let hit = pages["boxing"], Date().timeIntervalSince(hit.at) < 1800 { return hit.games }
        async let queensberry = try? page("https://queensberry.co.uk/pages/events")
        async let matchroom = try? page("https://www.matchroomboxing.com/events/")
        var games: [SportsGame] = []
        // Matchroom's list names the day without the year; each fight's own page has the date, portraits and records.
        let cards = SportsFightCalendars.matchroomCards(await matchroom ?? "")
        await withTaskGroup(of: SportsGame?.self) { group in
            for card in cards.prefix(12) {
                group.addTask { (try? await self.page(card.url)).flatMap { SportsFightCalendars.matchroomEvent($0, card: card) } }
            }
            for await game in group { if let game { games.append(game) } }
        }
        games += SportsFightCalendars.queensberry(await queensberry ?? "")
        guard !games.isEmpty else { throw Failure.unreadable }
        games.sort { $0.startMs < $1.startMs }
        pages["boxing"] = (Date(), games)
        return games
    }
}

/// One event as TheSportsDB lists it.
struct SportsDBEvent: Codable, Hashable, Sendable {
    var id: String, league: String, season: String, round: Int
    var name: String, home: SportsDBSide, away: SportsDBSide
    var start: Date, timeSet: Bool, status: String, venue: String, result: String

    struct SportsDBSide: Codable, Hashable, Sendable { var id = "", name = "", badge = "", score = "" }

    init?(_ e: SportsJSON) {
        id = e["idEvent"].text
        league = e["idLeague"].text
        season = e["strSeason"].text
        round = e["intRound"].looseInt ?? 0
        name = e["strEvent"].text
        home = .init(id: e["idHomeTeam"].text, name: e["strHomeTeam"].text, badge: e["strHomeTeamBadge"].text, score: e["intHomeScore"].text)
        away = .init(id: e["idAwayTeam"].text, name: e["strAwayTeam"].text, badge: e["strAwayTeamBadge"].text, score: e["intAwayScore"].text)
        status = e["strStatus"].text
        venue = e["strVenue"].text
        result = e["strResult"].text
        let day = e["dateEvent"].text, time = e["strTime"].text
        // Midnight stands for "time not published" in this feed.
        timeSet = !time.isEmpty && !time.hasPrefix("00:00:00")
        let when = timeSet ? SportsDates.parse("\(day)T\(time.prefix(8))Z") : nil
        if let when { start = when } else {
            let parts = day.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3, let noon = Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12)) else { return nil }
            start = noon
            timeSet = false
        }
        guard !id.isEmpty, !name.isEmpty || !home.name.isEmpty else { return nil }
    }

    private static let finished: Set<String> = ["FT", "AET", "PEN", "AOT", "AP", "AWD", "AW", "WO", "MATCH FINISHED", "FINISHED"]
    private static let void: [String: String] = ["PST": "Postponed", "POST": "Postponed", "POSTPONED": "Postponed", "CANC": "Cancelled", "CANCELLED": "Cancelled", "ABD": "Abandoned"]

    func game(_ def: SportsLeague) -> SportsGame? {
        let code = status.trimmingCharacters(in: .whitespaces).uppercased()
        let both = !home.score.isEmpty && !away.score.isEmpty
        let settled = both && Date().timeIntervalSince(start) > 3 * 3600
        // This is not a live score service, so a game in progress is never claimed.
        let over = Self.finished.contains(code) || Self.void[code] != nil || !result.isEmpty || settled
        func side(_ s: SportsDBSide, beats other: SportsDBSide) -> SportsSide {
            var out = SportsSide(id: s.id, name: s.name, logo: s.badge.lowercased().hasPrefix("https://") ? s.badge : "")
            if over {
                out.score = s.score
                if let a = Int(s.score), let b = Int(other.score) { out.winner = a > b }
            }
            return out
        }
        var h = side(home, beats: away)
        let a = side(away, beats: home)
        if h.name.isEmpty { h.name = name }
        let detail = over ? Self.void[code] ?? (["AOT": "Final, overtime", "AP": "Final, shootout", "AET": "After extra time", "PEN": "Final, penalties"][code] ?? "Final") : ""
        return SportsGame(id: id, league: def.tag, state: over ? .post : .pre, detail: detail, home: h, away: a, start: start,
                          context: SportsEventContext(id: id, name: name, round: (1...99).contains(round) && !away.name.isEmpty ? "Round \(round)" : "", venue: venue), timeSet: timeSet)
    }
}

/// Reads the public event pages of fight promoters. Only text and addresses are taken; nothing on the pages runs.
enum SportsFightCalendars {
    struct MatchroomCard: Sendable { var url: String; var title: String; var venue: String }

    static func matches(_ pattern: String, _ text: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { m in
            (0..<m.numberOfRanges).map { i in Range(m.range(at: i), in: text).map { String(text[$0]) } ?? "" }
        }
    }
    private static func first(_ pattern: String, _ text: String) -> String { matches(pattern, text).first?.last ?? "" }

    static func clean(_ html: String) -> String {
        var s = html.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        for (entity, mark) in ["&amp;": "&", "&#038;": "&", "&quot;": "\"", "&#039;": "'", "&#8217;": "’", "&rsquo;": "’", "&#8211;": "–", "&nbsp;": " ", "&lt;": "<", "&gt;": ">"] {
            s = s.replacingOccurrences(of: entity, with: mark)
        }
        return String(s.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(200))
    }

    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    /// "Saturday, 30 January 2027" at midday: promoters publish the day, not the hour.
    static func day(_ text: String) -> Date? {
        guard let m = matches("\\b(\\d{1,2})\\s+([a-z]{3})[a-z]*\\s+(20\\d{2})\\b", text).first, let day = Int(m[1]),
              let month = months.firstIndex(of: m[2].lowercased()), let year = Int(m[3]) else { return nil }
        return Calendar.current.date(from: DateComponents(year: year, month: month + 1, day: day, hour: 12))
    }

    private static func game(_ id: String, _ league: String, title: String, venue: String, promoter: String, start: Date, timeSet: Bool) -> SportsGame {
        // Promoters leave a night on the page after it is over, and never say who won.
        let over = start < Calendar.current.startOfDay(for: Date()).addingTimeInterval(-43200)
        return SportsGame(id: id, league: league, state: over ? .post : .pre, detail: over ? "Over" : "", home: SportsSide(), away: SportsSide(), start: start,
                   context: SportsEventContext(id: id, name: title, draw: promoter, venue: venue), timeSet: timeSet)
    }

    static func matchroomCards(_ html: String) -> [MatchroomCard] {
        guard let start = html.range(of: "events-upcoming") else { return [] }
        return html[start.upperBound...].components(separatedBy: "class=\"fight-card\"").dropFirst().compactMap { card in
            let link = matches("href=\"(https://www\\.matchroomboxing\\.com/events/[a-z0-9-]+/)\"[^>]*title=\"([^\"]*)\"", card).first
            guard let link else { return nil }
            return MatchroomCard(url: link[1], title: clean(link[2]), venue: clean(first("class=\"location\"[^>]*>(.*?)</span>", card)))
        }
    }

    static func matchroomEvent(_ html: String, card: MatchroomCard) -> SportsGame? {
        guard let hero = html.range(of: "single-event-hero") else { return nil }
        let part = String(html[hero.upperBound...].prefix(20_000))
        guard let start = day(clean(first("class=\"date\"[^>]*>(.*?)</p>", part)).nilIfEmpty ?? "") ?? day(clean(String(part.prefix(6000)))) else { return nil }
        let blocks = part.components(separatedBy: "class=\"boxer-").dropFirst()
        func side(_ number: String) -> SportsSide {
            guard let block = blocks.first(where: { $0.hasPrefix(number) }) else { return SportsSide() }
            let name = clean(first("class=\"first-name\"[^>]*>(.*?)</", block) + " " + first("class=\"last-name\"[^>]*>(.*?)</", block))
            var s = SportsSide(isAthlete: true)
            s.name = ["tbc", "tba"].contains(where: name.lowercased().hasPrefix) ? "" : name
            s.logo = first("<img[^>]*class=\"main[^\"]*\"[^>]*src=\"(https://www\\.matchroomboxing\\.com/app/uploads/[^\"]+)\"", block).nilIfEmpty
                ?? first("<img[^>]*src=\"(https://www\\.matchroomboxing\\.com/app/uploads/[^\"]+)\"[^>]*class=\"main", block)
            let record = first("class=\"record\"[^>]*>(.*?)</div>", block)
            s.record = matches("<p[^>]*>(.*?)</p>", record).map { clean($0[1]) }.filter { !$0.isEmpty }.joined(separator: " · ").nilIfEmpty
            return s
        }
        let slug = card.url.split(separator: "/").last.map(String.init) ?? card.url
        var out = game("matchroom-\(slug)", "BOXING", title: card.title, venue: card.venue, promoter: "Matchroom Boxing", start: start, timeSet: false)
        let home = side("1"), away = side("2")
        if !home.name.isEmpty, !away.name.isEmpty { out.home = home; out.away = away; out.context?.name = "\(home.name) vs \(away.name)" }
        if html.contains("dazn.com") { out.broadcasts = ["DAZN"] }
        return out
    }

    static func queensberry(_ html: String) -> [SportsGame] {
        html.components(separatedBy: "class=\"upcoming-events-blocks\"").dropFirst().prefix(30).compactMap { card in
            let link = first("upcoming-first-btn[^>]*>\\s*<a[^>]*href=\"([^\"]+)\"", card)
            let title = clean(first("<h3[^>]*>(.*?)</h3>", card))
            guard let slug = link.split(separator: "/").last, link.contains("/pages/"), !title.isEmpty,
                  let start = day(clean(first("class=\"upcoming-first-icon-text[^>]*>(.*?)</div>", card))) else { return nil }
            return game("queensberry-\(slug)", "BOXING", title: title, venue: clean(first("class=\"upcoming-second-icon-text[^>]*>(.*?)</div>", card)),
                        promoter: "Queensberry", start: start, timeSet: false)
        }
    }

    static func one(_ html: String) -> [SportsGame] {
        let past = html.range(of: "past-events-section")?.lowerBound ?? html.endIndex
        var seen = Set<String>()
        func read(_ part: Substring, over: Bool) -> [SportsGame] {
            part.components(separatedBy: "simple-post-card is-event").dropFirst().prefix(60).compactMap { card in
                guard let link = matches("class=\"title\"[^>]*href=\"https://www\\.onefc\\.com/events/([a-z0-9-]+)/\"[^>]*>(.*?)</a>", card).first, seen.insert(link[1]).inserted,
                      let seconds = Double(first("data-timestamp=\"(\\d{10})\"", card)) else { return nil }
                var g = game(link[1], "ONE", title: clean(link[2]), venue: clean(first("class=\"location\"[^>]*>(.*?)</div>", card)), promoter: "", start: Date(timeIntervalSince1970: seconds), timeSet: true)
                if over { g.state = .post; g.detail = "Ended" }
                return g
            }
        }
        return (read(html[..<past], over: false) + read(html[past...], over: true)).sorted { $0.startMs < $1.startMs }
    }
}
