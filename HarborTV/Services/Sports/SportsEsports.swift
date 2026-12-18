import Foundation

/// The esports titles with a schedule feed reachable over plain HTTP.
enum SportsEsportsTitle: String, CaseIterable, Identifiable, Codable, Sendable {
    case valorant, lol, cs2, dota2, rocketleague, r6, overwatch, cod

    /// Shown until the person chooses; the others are added by hand.
    static let standard: [SportsEsportsTitle] = [.valorant, .lol, .cs2, .dota2]

    var id: String { rawValue }
    var name: String {
        switch self {
        case .lol: return "League of Legends"
        case .valorant: return "VALORANT"
        case .cs2: return "Counter-Strike 2"
        case .dota2: return "Dota 2"
        case .rocketleague: return "Rocket League"
        case .r6: return "Rainbow Six Siege"
        case .overwatch: return "Overwatch"
        case .cod: return "Call of Duty"
        }
    }
    var sourceName: String {
        switch self {
        case .lol: return "LoL Esports"
        case .valorant: return "VALORANT Esports"
        case .cs2: return "Bo3.gg"
        case .dota2: return "OpenDota"
        case .rocketleague: return "BLAST"
        case .r6, .overwatch, .cod: return "Liquipedia (CC BY-SA 3.0)"
        }
    }
    var sourceURL: String {
        switch self {
        case .lol: return "https://lolesports.com/en-US/schedule"
        case .valorant: return "https://valorantesports.com/en-US/schedule"
        case .cs2: return "https://bo3.gg/matches/current"
        case .dota2: return "https://www.opendota.com/matches"
        case .rocketleague: return "https://rocketleague.blast.tv"
        case .r6, .overwatch, .cod: return "https://liquipedia.net/\(wiki ?? "")/Liquipedia:Matches"
        }
    }
    /// The game's wiki on Liquipedia, for the titles whose matches are read there.
    var wiki: String? {
        switch self {
        case .cs2: return "counterstrike"
        case .r6: return "rainbowsix"
        case .overwatch: return "overwatch"
        case .cod: return "callofduty"
        default: return nil
        }
    }
}

struct SportsEsportsTeam: Codable, Hashable, Sendable {
    var id: String
    var name: String
    var code: String = ""
    var logo: String?
    /// Series score; nil until the provider publishes one.
    var score: Int?
    var winner: Bool?
    var logoURL: URL? { logo.flatMap { URL(string: $0) } }
}

struct SportsEsportsStream: Codable, Hashable, Sendable {
    enum Platform: String, Codable, Sendable { case twitch, youtube, kick }
    var title: String
    var url: String
    var platform: Platform
}

struct SportsEsportsMatch: Codable, Hashable, Identifiable, Sendable {
    enum State: String, Codable, Sendable { case live, upcoming, recent }
    var matchID: String
    var title: SportsEsportsTitle
    var state: State
    var start: Date
    /// Last time the provider reported live data, when it says.
    var updated: Date?
    var eventID: String
    var eventName: String
    var eventLogo: String?
    var stage: String = ""
    var teams: [SportsEsportsTeam]
    var bestOf: Int?
    var streams: [SportsEsportsStream] = []
    var sourceURL: String
    /// Riot's short name for the league ("vct_emea"), and where it is played.
    var leagueSlug: String = ""
    var region: String = ""

    var id: String { "\(title.rawValue):\(matchID)" }
}

struct SportsEsportsFeed: Sendable {
    var title: SportsEsportsTitle
    var matches: [SportsEsportsMatch]
    /// Some of the title's feeds did not answer; what arrived is shown.
    var partial: Bool
    var fetchedAt: Date
}

/// Esports schedules from the publishers' and community sites upstream reads: Riot's esports gateway (LoL, VALORANT),
/// OpenDota (Dota 2 live and recent) and Bo3.gg (CS2).
enum SportsEsportsClient {
    /// The constant Riot's own web client ships (upstream: RIOT_ESPORTS_API_KEY). A 403 means it rotated.
    static let riotKey = "0TvQnueqKa5mxJntVWt0w4LpLfEkrV1Ta8rQBb9Z"
    static let riotBase = "https://esports-api.lolesports.com/persisted"

    static func feed(_ title: SportsEsportsTitle) async throws -> SportsEsportsFeed {
        switch title {
        case .lol, .valorant:
            let op = title == .valorant ? "val/getSchedule?hl=en-US&sport=val" : "gw/getSchedule?hl=en-US"
            let data = try SportsJSON(data: try await HTTP.data("\(riotBase)/\(op)", headers: ["x-api-key": riotKey], ttl: 300, timeout: 12))
            return SportsEsportsFeed(title: title, matches: try riotSchedule(data, title: title), partial: false, fetchedAt: Date())
        case .dota2:
            async let live = try? SportsJSON(data: HTTP.data("https://api.opendota.com/api/live", ttl: 60, timeout: 12))
            async let recent = try? SportsJSON(data: HTTP.data("https://api.opendota.com/api/proMatches", ttl: 300, timeout: 12))
            let parts = [await live.flatMap { openDota($0, live: true) }, await recent.flatMap { openDota($0, live: false) }]
            let ok = parts.compactMap { $0 }
            guard !ok.isEmpty else { throw HTTP.Failure.decoding("OpenDota") }
            return SportsEsportsFeed(title: title, matches: current(ok.flatMap { $0 }), partial: ok.count != parts.count, fetchedAt: Date())
        case .r6, .overwatch, .cod:
            return SportsEsportsFeed(title: title, matches: current(try await SportsLiquipedia.shared.matches(title)), partial: false, fetchedAt: Date())
        case .rocketleague:
            let page = try await HTTP.data("https://rocketleague.blast.tv/", ttl: 120, timeout: 15)
            guard let matches = rocketLeague(page: page) else { throw HTTP.Failure.decoding("BLAST") }
            return SportsEsportsFeed(title: title, matches: current(matches), partial: false, fetchedAt: Date())
        case .cs2:
            let base = "https://api.bo3.gg/api/v2/matches/"
            let query = "?filter%5Bdiscipline_id%5D%5Beq%5D=1"
            let day: (Int) -> String = { offset in
                let f = DateFormatter()
                f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC"); f.dateFormat = "yyyy-MM-dd"
                return f.string(from: Date().addingTimeInterval(Double(offset) * 86400))
            }
            var urls: [(String, TimeInterval)] = [("\(base)live\(query)", 60)]
            urls += [0, 1].map { ("\(base)upcoming\(query)&date=\(day($0))&utc_offset=0", 300) }
            urls += [0, -1].map { ("\(base)finished\(query)&date=\(day($0))&utc_offset=0", 300) }
            let results: [[SportsEsportsMatch]?] = await withTaskGroup(of: [SportsEsportsMatch]?.self) { group in
                for (url, ttl) in urls {
                    group.addTask {
                        guard let data = try? SportsJSON(data: await HTTP.data(url, ttl: ttl, timeout: 12)) else { return nil }
                        return bo3(data)
                    }
                }
                var all: [[SportsEsportsMatch]?] = []
                for await r in group { all.append(r) }
                return all
            }
            let ok = results.compactMap { $0 }
            // Bo3.gg is asked first because it has team logos; the wiki steps in when it refuses.
            guard !ok.isEmpty else { return SportsEsportsFeed(title: title, matches: current(try await SportsLiquipedia.shared.matches(title)), partial: true, fetchedAt: Date()) }
            return SportsEsportsFeed(title: title, matches: current(ok.flatMap { $0 }), partial: ok.count != results.count, fetchedAt: Date())
        }
    }

    // MARK: Filtering

    /// Time never promotes a schedule entry to live; only an explicit provider state does. Stale rows are dropped.
    static func current(_ matches: [SportsEsportsMatch], now: Date = Date()) -> [SportsEsportsMatch] {
        let minute: TimeInterval = 60, day: TimeInterval = 86400
        let stateRank: [SportsEsportsMatch.State: Int] = [.upcoming: 0, .live: 1, .recent: 2]
        var unique: [String: SportsEsportsMatch] = [:]
        for match in matches {
            guard !match.matchID.isEmpty, match.teams.count == 2, !match.teams.contains(where: { $0.name.isEmpty }) else { continue }
            let delta = match.start.timeIntervalSince(now)
            switch match.state {
            case .upcoming: if delta < 0 || delta > 30 * day { continue }
            case .recent: if delta < (SportsEsportsTitle.standard.contains(match.title) ? -2 : -14) * day || delta > 0 { continue }  // Smaller scenes play less often.
            case .live:
                if delta < -12 * 60 * minute || delta > 5 * minute { continue }
                if let updated = match.updated {
                    let age = now.timeIntervalSince(updated)
                    if age > 5 * minute || age < -minute { continue }
                }
            }
            if let existing = unique[match.id], (stateRank[match.state] ?? 0) < (stateRank[existing.state] ?? 0) { continue }
            unique[match.id] = match
        }
        let order: [SportsEsportsMatch.State: Int] = [.live: 0, .upcoming: 1, .recent: 2]
        return unique.values.sorted { a, b in
            if a.state != b.state { return (order[a.state] ?? 0) < (order[b.state] ?? 0) }
            if a.start != b.start { return a.state == .recent ? a.start > b.start : a.start < b.start }
            return a.id < b.id
        }.prefix(240).map { $0 }
    }

    static func imageURL(_ value: SportsJSON) -> String? {
        guard var parts = URLComponents(string: value.text), let host = parts.host, parts.user == nil, parts.password == nil else { return nil }
        if parts.scheme == "http", host == "static.lolesports.com" || host == "static.valorantesports.com" { parts.scheme = "https" }
        return parts.scheme == "https" ? parts.string : nil
    }

    static func isDigits(_ s: String, max: Int = 25) -> Bool {
        !s.isEmpty && s.count <= max && s.allSatisfy { $0.isASCII && $0.isNumber }
    }

    // MARK: Riot

    private static let lolSlugs: Set<String> = Set(
        ("lck lec lpl lcs lcl ljl lla lco lcp vcs pcs tcl cblol worlds msi emea_masters nacl nlc prime_league superliga "
            + "ultraliga elite_series liga_portuguesa hitpoint_masters esports_balkan_league arabian_league greek_legends_league "
            + "rift_legends honor_division honor_league circuito_desafiante golden_league asian_games").split(separator: " ").map(String.init))
    private static let lolPrefixes = ["lck_", "lec_", "lpl_", "lcs_", "ljl_", "cblol_", "lla_", "emea_", "worlds_"]
    private static let valorantSlugs: Set<String> = ["champions", "masters", "last_chance_qualifier", "mena_resilience", "valorant_oceania_tour"]
    private static let valorantPrefixes = ["vct_", "vct-", "game_changers", "challengers_", "vrl_", "valorant"]

    /// Only a league slug proves which game answered: the gateway serves LoL data for a malformed VALORANT request.
    static func riotTitle(slug: String) -> SportsEsportsTitle? {
        let key = slug.trimmingCharacters(in: .whitespaces).lowercased()
        if key.isEmpty { return nil }
        if lolSlugs.contains(key) || lolPrefixes.contains(where: key.hasPrefix) { return .lol }
        if valorantSlugs.contains(key) || valorantPrefixes.contains(where: key.hasPrefix) { return .valorant }
        return nil
    }

    static func riotSchedule(_ payload: SportsJSON, title: SportsEsportsTitle) throws -> [SportsEsportsMatch] {
        current(try riotEvents(payload, title: title))
    }

    /// Every match on a page of Riot's schedule, whenever it is played.
    static func riotEvents(_ payload: SportsJSON, title: SportsEsportsTitle) throws -> [SportsEsportsMatch] {
        let data = payload["data"]
        guard data["schedule"].exists else { throw HTTP.Failure.decoding("Riot esports schedule") }
        let events = data["schedule"]["events"].array
        var lol = 0, valorant = 0
        for event in events {
            switch riotTitle(slug: event["league"]["slug"].text) {
            case .lol: lol += 1
            case .valorant: valorant += 1
            default:
                // VALORANT's regional leagues use bare region slugs ("brazil", "pacific"); their season names the game.
                let season = event["tournament"]["season"]["name"].text.lowercased()
                if season.hasPrefix("valorant") || season.hasPrefix("vct") { valorant += 1 }
            }
        }
        let detected: SportsEsportsTitle? = lol > 0 && valorant == 0 ? .lol : (valorant > 0 && lol == 0 ? .valorant : nil)
        guard detected == title else { throw HTTP.Failure.decoding("Riot \(title.rawValue) schedule answered with other data") }

        let origin = title == .lol ? "https://lolesports.com" : "https://valorantesports.com"
        let states: [String: SportsEsportsMatch.State] = ["unstarted": .upcoming, "inProgress": .live, "completed": .recent]
        let matches: [SportsEsportsMatch] = events.compactMap { event in
            guard event["type"].text == "match" else { return nil }
            let match = event["match"]
            let id = match["id"].textOrNil ?? event["id"].text
            guard isDigits(id), let state = states[event["state"].text], let start = SportsDates.parse(event["startTime"].text) else { return nil }
            let teams: [SportsEsportsTeam] = match["teams"].array.prefix(2).map { team in
                let result = team["result"]
                let name = team["name"].text
                return SportsEsportsTeam(
                    id: team["id"].text.split(separator: ":").last.map(String.init) ?? team["code"].text.lowercased().nilIfEmpty ?? name,
                    name: name, code: team["code"].text, logo: imageURL(team["image"]),
                    score: state == .upcoming ? nil : result["gameWins"].looseInt,
                    winner: result["outcome"].string == "win")
            }
            guard teams.count == 2 else { return nil }
            let league = event["league"], tournament = event["tournament"]
            let slug = league["slug"].text
            let strategy = match["strategy"]
            var seen = Set<String>()
            let streams: [SportsEsportsStream] = event["streams"].array.compactMap { row in
                let provider = row["provider"].text.lowercased(), parameter = row["parameter"].text
                let media = row["mediaLocale"]
                let label = media["translatedName"].textOrNil ?? media["englishName"].textOrNil ?? row["locale"].textOrNil ?? provider
                let safe = parameter.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
                let url: String
                if provider == "twitch", safe, !parameter.contains("-"), (1...25).contains(parameter.count) {
                    url = "https://www.twitch.tv/\(parameter)"
                } else if provider == "youtube", safe, parameter.count == 11 {
                    url = "https://www.youtube.com/watch?v=\(parameter)"
                } else { return nil }
                guard seen.insert(url).inserted else { return nil }
                return SportsEsportsStream(title: label, url: url, platform: provider == "twitch" ? .twitch : .youtube)
            }
            let tournamentID = tournament["id"].text
            return SportsEsportsMatch(
                matchID: id, title: title, state: state, start: start, updated: nil,
                eventID: tournamentID.nilIfEmpty ?? league["id"].textOrNil ?? slug,
                eventName: league["name"].textOrNil ?? slug.replacingOccurrences(of: "_", with: " ").uppercased(),
                eventLogo: imageURL(league["image"]), stage: event["blockName"].text,
                teams: teams,
                bestOf: strategy["type"].string == "bestOf" ? strategy["count"].looseInt : nil,
                streams: streams,
                sourceURL: isDigits(tournamentID) ? "\(origin)/en-US/tournament/\(tournamentID)" : "\(origin)/en-US/schedule",
                leagueSlug: slug, region: league["region"].text)
        }
        return matches
    }

    // MARK: OpenDota

    static func openDota(_ raw: SportsJSON, live: Bool) -> [SportsEsportsMatch]? {
        guard raw.isArray else { return nil }
        return raw.array.compactMap { row in
            let id = row["match_id"].text
            let leagueID = row[live ? "league_id" : "leagueid"].text
            guard isDigits(id), let leagueNumber = Double(leagueID), leagueNumber != 0 else { return nil }
            let teams: [SportsEsportsTeam] = [true, false].map { radiant in
                let side = radiant ? "radiant" : "dire"
                return SportsEsportsTeam(
                    id: row[live ? "team_id_\(side)" : "\(side)_team_id"].text,
                    name: row[live ? "team_name_\(side)" : "\(side)_name"].text,
                    score: row["\(side)_score"].looseInt,
                    winner: live ? nil : row["radiant_win"].bool.map { $0 == radiant })
            }
            let updated = live ? row["last_update_time"].looseNumber.flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil } : nil
            if live, updated == nil { return nil }
            guard let started = row[live ? "activate_time" : "start_time"].looseNumber, started > 0 else { return nil }
            return SportsEsportsMatch(
                matchID: id, title: .dota2, state: live ? .live : .recent,
                start: Date(timeIntervalSince1970: started), updated: updated,
                eventID: leagueID, eventName: row["league_name"].textOrNil ?? "Dota 2 · professional match",
                teams: teams, sourceURL: "https://www.opendota.com/matches/\(id)")
        }
    }

    // MARK: Liquipedia

    /// The match cards of a Liquipedia wiki's matches page. Text only: their pictures are not ours to show.
    static func liquipedia(html raw: String, title: SportsEsportsTitle, now: Date = Date()) -> [SportsEsportsMatch] {
        func plain(_ s: String) -> String {
            var s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            for (code, sign) in [("&#39;", "'"), ("&quot;", "\""), ("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " "), ("&#160;", " "), ("&amp;", "&")] { s = s.replacingOccurrences(of: code, with: sign) }
            return s.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func between(_ s: String, _ open: String, _ close: String) -> String? {
            guard let a = s.range(of: open), let b = s.range(of: close, range: a.upperBound..<s.endIndex) else { return nil }
            return String(s[a.upperBound..<b.lowerBound])
        }
        let html = raw.replacingOccurrences(of: "&#95;", with: "_").replacingOccurrences(of: "match-ticker-card__opponent-score", with: "harbor-score")
        return html.components(separatedBy: "<div class=\"match-ticker-card\" data-match-timestamp=\"").dropFirst().compactMap { card -> SportsEsportsMatch? in
            guard let stamp = card.split(separator: "\"").first.flatMap({ Double($0) }), stamp > 0 else { return nil }
            let sides = card.components(separatedBy: "<div class=\"match-ticker-card__opponent").dropFirst().filter { $0.hasPrefix("\"") || $0.hasPrefix(" ") }
            guard sides.count == 2, let event = between(card, "match-ticker-card-tournament-name\">", "</span>") else { return nil }
            let start = Date(timeIntervalSince1970: stamp)
            let over = card.contains("data-finished=\"finished\"")
            let state: SportsEsportsMatch.State = over ? .recent : start <= now ? .live : .upcoming
            let teams = sides.map { side -> SportsEsportsTeam in
                let name = plain(between(side, "class=\"team-name\">", "</div>") ?? "")
                return SportsEsportsTeam(id: name, name: name, code: plain(between(side, "class=\"team-shortname\">", "</div>") ?? ""),
                                         score: state == .upcoming ? nil : between(side, "harbor-score\">", "</div>").flatMap { Int(plain($0)) },
                                         winner: over ? side.hasPrefix(" winner") : nil)
            }
            let header = plain(between(card, "</span></span><div>", "</div>") ?? "").components(separatedBy: " - ")
            let best = header.last.flatMap { $0.hasPrefix("Bo") ? Int($0.dropFirst(2)) : nil }
            let path = between(event, "href=\"", "\"") ?? ""
            return SportsEsportsMatch(
                matchID: "\(Int(stamp))-\(teams[0].name)-\(teams[1].name)", title: title, state: state, start: start,
                eventID: path.components(separatedBy: "#")[0], eventName: plain(event), stage: header.dropLast(best == nil ? 0 : 1).joined(separator: " · "),
                teams: teams, bestOf: best, sourceURL: path.hasPrefix("/") ? "https://liquipedia.net\(path)" : title.sourceURL)
        }
    }

    // MARK: Rocket League

    /// The RLCS site carries its schedule inside the page as one numbered table: every value is a place in that table,
    /// and "_12" as a key means the name is at place 12.
    static func rocketLeague(page: Data) -> [SportsEsportsMatch]? {
        let html = String(decoding: page, as: UTF8.self)
        guard let pattern = try? NSRegularExpression(pattern: #"streamController\.enqueue\(("(?:\\.|[^"\\])*")\)"#) else { return nil }
        var events: [SportsJSON] = []
        for hit in pattern.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            guard let range = Range(hit.range(at: 1), in: html),
                  let text = try? JSONSerialization.jsonObject(with: Data(html[range].utf8), options: .fragmentsAllowed) as? String,
                  let table = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [Any], table.count <= 30_000 else { continue }
            func name(_ key: String) -> String? {
                guard key.hasPrefix("_"), let place = Int(key.dropFirst()), table.indices.contains(place) else { return nil }
                return table[place] as? String
            }
            var reads = 0
            func value(_ place: Any, _ depth: Int = 0) -> Any? {
                reads += 1
                guard depth <= 12, reads <= 30_000, let place = place as? Int, table.indices.contains(place) else { return nil }
                if let list = table[place] as? [Any] { return list.compactMap { value($0, depth + 1) } }
                if let object = table[place] as? [String: Any] {
                    var out: [String: Any] = [:]
                    for (key, child) in object { if let key = name(key) { out[key] = value(child, depth + 1) } }
                    return out
                }
                return table[place]
            }
            for (place, entry) in table.enumerated() {
                if let object = entry as? [String: Any], object.keys.contains(where: { name($0) == "matches" }) { events.append(SportsJSON(value(place))) }
            }
        }
        guard !events.isEmpty else { return nil }
        func isPlain(_ s: String) -> Bool { !s.isEmpty && s.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "-") } }
        return events.flatMap { event -> [SportsEsportsMatch] in
            let eventID = event["id"].text, eventName = event["name"].text
            guard isPlain(eventID), !eventName.isEmpty else { return [] }
            return event["matches"].array.compactMap { row -> SportsEsportsMatch? in
                let id = row["id"].text, began = row["startedAt"].textOrNil, over = row["hasFinished"].isTrue
                guard isPlain(id), let start = SportsDates.parse(began ?? row["scheduledAt"].text) else { return nil }
                let scores = ["A", "B"].map { over || began != nil ? row["team\($0)Score"].looseInt : nil }
                let teams: [SportsEsportsTeam] = ["A", "B"].enumerated().map { side, letter in
                    let team = row["team\(letter)"], teamID = team["id"].text
                    var won: Bool?
                    if over, let a = scores[0], let b = scores[1], a != b { won = (a > b) == (side == 0) }
                    return SportsEsportsTeam(id: teamID, name: team["name"].text, code: team["shortName"].text.count <= 5 ? team["shortName"].text.uppercased() : "",
                                             logo: isPlain(teamID) ? "https://assets.blast.tv/images/teams/\(teamID)?width=128&format=png" : nil, score: scores[side], winner: won)
                }
                guard teams.allSatisfy({ !$0.name.isEmpty }) else { return nil }
                var streams: [SportsEsportsStream] = []
                if let link = row["metadata"]["externalStreamUrl"].textOrNil, let url = URL(string: link), url.scheme == "https", let host = url.host()?.replacingOccurrences(of: "www.", with: "") {
                    if host == "twitch.tv" { streams = [.init(title: "Official broadcast", url: link, platform: .twitch)] }
                    if host == "youtube.com" || host == "youtu.be" { streams = [.init(title: "Official broadcast", url: link, platform: .youtube)] }
                    if host == "kick.com", let c = url.pathComponents.filter({ $0 != "/" }).first, url.pathComponents.count == 2, SportsKick.isChannel(c) { streams = [.init(title: "Official broadcast", url: link, platform: .kick)] }
                }
                let type = row["type"].text
                return SportsEsportsMatch(
                    matchID: id, title: .rocketleague, state: over ? .recent : began != nil ? .live : .upcoming, start: start,
                    eventID: eventID, eventName: eventName, eventLogo: "https://assets.blast.tv/images/tournament/\(eventID)?width=128&format=png",
                    stage: [row["stageName"].text, row["name"].text].filter { !$0.isEmpty }.joined(separator: " · "),
                    teams: teams, bestOf: type.hasPrefix("BO") ? Int(type.dropFirst(2)) : nil, streams: streams, sourceURL: "https://rocketleague.blast.tv")
            }
        }
    }

    // MARK: Bo3.gg

    /// The public Bo3.gg website feed. Odds, affiliate links and predictions are deliberately not read.
    static func bo3(_ payload: SportsJSON) -> [SportsEsportsMatch]? {
        guard payload["data"].exists, payload["included"].exists else { return nil }
        let teamsByID = payload["included"]["teams"], tournaments = payload["included"]["tournaments"]
        let rows = payload["data"].isArray ? payload["data"].array : payload["data"]["tiers"].values.flatMap { $0["matches"].array }
        let states: [String: SportsEsportsMatch.State] = ["current": .live, "upcoming": .upcoming, "finished": .recent]
        return rows.compactMap { row in
            let id = row["id"].text, slug = row["slug"].text
            guard let state = states[row["status"].text], row["discipline_id"].looseInt == 1, isDigits(id), !slug.isEmpty,
                  slug.allSatisfy({ $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "-") }),
                  let start = SportsDates.parse(row["start_date"].text) else { return nil }
            let teams: [SportsEsportsTeam] = [1, 2].map { side in
                let teamID = row["team\(side)_id"].text
                let team = teamsByID[teamID]
                let image = team["image_versions"]["50x50"].exists ? team["image_versions"]["50x50"] : team["image_url"]
                return SportsEsportsTeam(
                    id: teamID, name: team["name"].text, logo: imageURL(image),
                    score: state == .upcoming ? nil : row["team\(side)_score"].looseInt,
                    winner: row["winner_team_id"].text.isEmpty ? nil : row["winner_team_id"].text == teamID)
            }
            let tournament = tournaments[row["tournament"].text]
            return SportsEsportsMatch(
                matchID: id, title: .cs2, state: state, start: start, updated: nil,
                eventID: tournament["id"].text, eventName: tournament["name"].text, eventLogo: imageURL(tournament["image_url"]),
                teams: teams, bestOf: row["bo_type"].looseInt, sourceURL: "https://bo3.gg/matches/\(slug)")
        }
    }
}

/// Reads the matches pages of Liquipedia's wikis. Their rules: one page every 30 seconds, and keep what you got.
actor SportsLiquipedia {
    static let shared = SportsLiquipedia()
    private struct Saved: Codable { var at: Date; var html: String }
    private var nextAt = Date.distantPast
    private var running: [SportsEsportsTitle: Task<String, Error>] = [:]

    func matches(_ title: SportsEsportsTitle) async throws -> [SportsEsportsMatch] {
        guard let wiki = title.wiki else { return [] }
        let file = "esports-liquipedia-\(wiki)"
        let saved = DiskCache.data.load(Saved.self, file, maxAge: 86400)
        if let saved, Date().timeIntervalSince(saved.at) < 15 * 60 { return SportsEsportsClient.liquipedia(html: saved.html, title: title) }
        let job = running[title] ?? Task {
            let turn = max(Date(), nextAt)
            nextAt = turn.addingTimeInterval(31)
            let wait = turn.timeIntervalSinceNow
            if wait > 0 { try await Task.sleep(for: .seconds(wait)) }
            do {
                let data = try SportsJSON(data: await HTTP.data("https://liquipedia.net/\(wiki)/api.php?action=parse&page=Liquipedia:Matches&prop=text&format=json&formatversion=2",
                                                                headers: ["User-Agent": "HarborEsports/1.0 (personal media app)"], ttl: 60, timeout: 20))
                guard let html = data["parse"]["text"].textOrNil, html.contains("match-ticker") else { throw HTTP.Failure.decoding("Liquipedia") }
                DiskCache.data.save(file, Saved(at: Date(), html: html))
                return html
            } catch {
                // A refusal means slow down, so nothing is asked again for a while.
                nextAt = max(nextAt, Date().addingTimeInterval(120))
                throw error
            }
        }
        running[title] = job
        defer { running[title] = nil }
        do { return SportsEsportsClient.liquipedia(html: try await job.value, title: title) } catch {
            if let saved { return SportsEsportsClient.liquipedia(html: saved.html, title: title).filter { $0.state != .live } }
            throw error
        }
    }
}
