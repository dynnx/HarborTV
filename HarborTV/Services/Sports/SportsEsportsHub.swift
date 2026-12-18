import Foundation
import Observation

// Esports beyond the day's matches: teams to follow, official rankings, season schedules, event tables and brackets,
// rosters, map videos, League game stats, and the official Twitch channels. Shared by both Harbor apps.

// MARK: - Models

/// A team in one game. The feeds number teams differently, so the name is what identifies it.
struct SportsEsportsClub: Codable, Hashable, Identifiable, Sendable {
    var title: SportsEsportsTitle
    /// The provider's own id when it is known; needed for the roster.
    var teamID: String = ""
    var name: String
    var code: String = ""
    var logo: String?
    var region: String = ""

    var key: String { Self.key(name) }
    var id: String { "\(title.rawValue):\(key)" }
    var logoURL: URL? { logo.flatMap { URL(string: $0) } }

    /// "Team Vitality", "Vitality" and "VITALITY" are one team.
    static func key(_ name: String) -> String {
        var words = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX")).lowercased()
            .split { !($0.isLetter || $0.isNumber) }.map(String.init)
        if words.count > 1, words.first == "team" { words.removeFirst() }
        if words.count > 1, let last = words.last, ["esports", "esport", "gaming"].contains(last) { words.removeLast() }
        return words.joined()
    }
}

extension SportsEsportsTeam {
    var isDecided: Bool { !name.isEmpty && name.uppercased() != "TBD" && code.uppercased() != "TBD" }
    func club(_ title: SportsEsportsTitle, region: String = "") -> SportsEsportsClub {
        // Schedule entries carry the team code where an id would be.
        SportsEsportsClub(title: title, teamID: SportsEsportsClient.isDigits(id) && title != .cs2 ? id : "", name: name, code: code, logo: logo, region: region)
    }
}

extension SportsEsportsMatch {
    /// Both sides known, or at least one of them.
    var isDecided: Bool { teams.contains(where: \.isDecided) }
    func involves(_ club: SportsEsportsClub) -> Bool { title == club.title && teams.contains { SportsEsportsClub.key($0.name) == club.key } }
    func side(of club: SportsEsportsClub) -> (mine: SportsEsportsTeam, other: SportsEsportsTeam)? {
        guard teams.count == 2, title == club.title else { return nil }
        if SportsEsportsClub.key(teams[0].name) == club.key { return (teams[0], teams[1]) }
        if SportsEsportsClub.key(teams[1].name) == club.key { return (teams[1], teams[0]) }
        return nil
    }
}

struct SportsEsportsRanking: Codable, Sendable {
    struct Point: Codable, Hashable, Sendable { var date: Date; var points: Int; var rank: Int }
    struct Finish: Codable, Hashable, Identifiable, Sendable {
        var id: String
        var event: String
        var place: Int
        var teams: Int
        var wins: Int
        var losses: Int
        var ended: Date?
    }
    struct Row: Codable, Hashable, Identifiable, Sendable {
        var rank: Int
        var club: SportsEsportsClub
        var points: Int
        /// Places gained since the previous ranking; nil when there is nothing to compare with.
        var change: Int?
        var wins: Int?
        var losses: Int?
        var roster: [String] = []
        var history: [Point] = []
        var finishes: [Finish] = []
        var id: String { club.id }
    }
    var title: SportsEsportsTitle
    /// "Riot's Global Power Rankings": whose ranking this is, always shown with it.
    var source: String
    var updated: Date?
    var rows: [Row]

    var regions: [String] {
        var seen = Set<String>()
        return rows.map(\.club.region).filter { !$0.isEmpty && seen.insert($0).inserted }
    }
    func row(for club: SportsEsportsClub) -> Row? { rows.first { $0.club.key == club.key } }
}

struct SportsEsportsTournament: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var title: SportsEsportsTitle
    var name: String
    var league: String
    var start: Date
    var end: Date
    var isOn: Bool { start <= Date() && Date() < end.addingTimeInterval(86400) }
    var isOver: Bool { end.addingTimeInterval(86400) < Date() }
}

/// One table or bracket of an event.
struct SportsEsportsTable: Hashable, Identifiable, Sendable {
    struct Row: Hashable, Sendable { var place: Int; var club: SportsEsportsClub; var wins: Int; var losses: Int }
    struct Cell: Hashable, Sendable { var name: String; var matches: [SportsEsportsMatch] }
    var id: String
    var stage: String
    var name: String
    var rows: [Row] = []
    var columns: [[Cell]] = []
    var label: String { name.isEmpty || name == stage ? stage : "\(stage) · \(name)" }
}

struct SportsEsportsGame: Hashable, Identifiable, Sendable {
    struct Video: Hashable, Sendable { var youtubeID: String; var start: Int; var language: String }
    var id: String
    var number: Int
    var state: String
    var blueTeamID: String = ""
    var videos: [Video]
    /// English first, then whatever was filmed.
    var video: Video? { videos.first { $0.language.hasPrefix("en") } ?? videos.first }
}

struct SportsEsportsDetails: Sendable {
    var teams: [SportsEsportsTeam]
    var tournamentID: String
    var games: [SportsEsportsGame]
}

struct SportsEsportsPlayer: Hashable, Identifiable, Sendable {
    var id: String
    var name: String
    var realName: String = ""
    var role: String = ""
    var image: String?
    var imageURL: URL? { image.flatMap { URL(string: $0) } }
}

/// One League of Legends game as Riot's stats feed has it.
struct SportsLoLGame: Sendable {
    struct Player: Hashable, Identifiable, Sendable {
        var id: Int
        var name: String
        var champion: String
        var role: String
        var level = 0, kills = 0, deaths = 0, assists = 0, creeps = 0, gold = 0
    }
    struct Side: Sendable {
        var teamID: String
        var kills = 0, gold = 0, towers = 0, barons = 0, inhibitors = 0
        var dragons: [String] = []
        var players: [Player] = []
    }
    var state: String
    var blue: Side
    var red: Side
    var patch: String
    func icon(_ champion: String) -> URL? { URL(string: "https://ddragon.leagueoflegends.com/cdn/\(patch)/img/champion/\(champion).png") }
}

/// An official broadcast channel on Twitch.
struct SportsTwitchChannel: Hashable, Identifiable, Sendable {
    var login: String
    var name: String
    var titles: [SportsEsportsTitle]
    var id: String { login }
    var url: URL { URL(string: "https://www.twitch.tv/\(login)")! }
    var appURL: URL { URL(string: "twitch://stream/\(login)")! }
    /// The still Twitch publishes for a live channel. It changes every few minutes, and there is none while off air.
    func preview(_ width: Int = 640, _ height: Int = 360) -> URL {
        URL(string: "https://static-cdn.jtvnw.net/previews-ttv/live_user_\(login)-\(width)x\(height).jpg?t=\(Int(Date().timeIntervalSince1970 / 300))")!
    }
}

extension SportsEsportsTitle {
    var shortName: String {
        switch self {
        case .lol: "LoL"
        case .valorant: "VALORANT"
        case .cs2: "CS2"
        case .dota2: "Dota 2"
        case .rocketleague: "Rocket League"
        case .r6: "R6"
        case .overwatch: "Overwatch"
        case .cod: "Call of Duty"
        }
    }
    var art: URL? {
        switch self {
        case .lol: URL(string: "https://ddragon.leagueoflegends.com/cdn/img/champion/splash/Ahri_0.jpg")
        case .valorant: URL(string: "https://cmsassets.rgpub.io/sanity/images/dsfx7636/news_live/7b60e8bb6c1828831931dad87633604c2264fa26-3440x1020.jpg?auto=format&fit=max&w=1920")
        case .cs2: URL(string: "https://shared.akamai.steamstatic.com/store_item_assets/steam/apps/730/library_hero.jpg")
        case .dota2: URL(string: "https://shared.akamai.steamstatic.com/store_item_assets/steam/apps/570/library_hero.jpg")
        case .rocketleague: URL(string: "https://shared.akamai.steamstatic.com/store_item_assets/steam/apps/252950/library_hero.jpg")
        case .r6: URL(string: "https://shared.akamai.steamstatic.com/store_item_assets/steam/apps/359550/library_hero.jpg")
        case .overwatch: URL(string: "https://shared.akamai.steamstatic.com/store_item_assets/steam/apps/2357570/library_hero.jpg")
        case .cod: URL(string: "https://shared.akamai.steamstatic.com/store_item_assets/steam/apps/1938090/library_hero.jpg")
        }
    }
    var accentHex: String {
        switch self {
        case .lol: "c8aa6e"
        case .valorant: "ff4655"
        case .cs2: "e5ae4b"
        case .dota2: "cb5a46"
        case .rocketleague: "55a9e8"
        case .r6: "71bfce"
        case .overwatch: "f99d2a"
        case .cod: "91b274"
        }
    }
    /// What one game of a series is called.
    var gameWord: String { [.valorant, .cs2, .r6, .overwatch, .cod].contains(self) ? "Map" : "Game" }
    /// Riot's games have season schedules, event tables, rosters and videos; the others have matches and a ranking.
    var isRiot: Bool { self == .lol || self == .valorant }
    /// A site Harbor can read publishes a world ranking for it.
    var hasRanking: Bool { SportsEsportsTitle.standard.contains(self) }

    /// The top leagues, international events first.
    var topLeagues: [String] {
        switch self {
        case .valorant: ["107254585505459304", "109940824119741550", "109974795266458277", "106109559530232966", "109974804058058602", "111691194187846945"]
        case .lol: ["98767975604431411", "98767991325878492", "113464388705111224", "98767991310872058", "98767991314006698", "98767991302996019", "98767991299243165", "98767991332355509", "113476371197627891"]
        default: []
        }
    }
}

// MARK: - Official channels

enum SportsTwitch {
    static let channels: [SportsTwitchChannel] = [
        .init(login: "valorant", name: "VALORANT", titles: [.valorant]),
        .init(login: "valorant_americas", name: "VCT Americas", titles: [.valorant]),
        .init(login: "valorant_emea", name: "VCT EMEA", titles: [.valorant]),
        .init(login: "valorant_pacific", name: "VCT Pacific", titles: [.valorant]),
        .init(login: "valorant_br", name: "VALORANT Brazil", titles: [.valorant]),
        .init(login: "valorant_la", name: "VALORANT Latin America", titles: [.valorant]),
        .init(login: "valorant_jpn", name: "VALORANT Japan", titles: [.valorant]),
        .init(login: "valorant_es", name: "VALORANT Spain", titles: [.valorant]),
        .init(login: "riotgames", name: "Riot Games", titles: [.lol]),
        .init(login: "lck", name: "LCK", titles: [.lol]),
        .init(login: "lec", name: "LEC", titles: [.lol]),
        .init(login: "lcs", name: "LCS", titles: [.lol]),
        .init(login: "eslcs", name: "ESL Counter-Strike", titles: [.cs2]),
        .init(login: "blastpremier", name: "BLAST Premier", titles: [.cs2]),
        .init(login: "pgl", name: "PGL", titles: [.cs2]),
        .init(login: "starladder_cs_en", name: "StarLadder", titles: [.cs2]),
        .init(login: "cct_cs", name: "CCT", titles: [.cs2]),
        .init(login: "esl_dota2", name: "ESL Dota 2", titles: [.dota2]),
        .init(login: "pgl_dota2", name: "PGL Dota 2", titles: [.dota2]),
        .init(login: "dota2ti", name: "The International", titles: [.dota2]),
        .init(login: "rocketleague", name: "Rocket League", titles: [.rocketleague]),
        .init(login: "rainbow6", name: "Rainbow Six Esports", titles: [.r6]),
        .init(login: "ow_esports", name: "Overwatch Esports", titles: [.overwatch]),
        .init(login: "callofduty", name: "Call of Duty", titles: [.cod]),
    ]

    private static func channel(_ login: String) -> SportsTwitchChannel? { channels.first { $0.login == login } }

    /// The official channel that carries this event, when it is known. Nothing is guessed for organisers without one.
    static func channel(for match: SportsEsportsMatch) -> SportsTwitchChannel? {
        let event = "\(match.leagueSlug) \(match.eventName)".lowercased()
        func has(_ words: String...) -> Bool { words.contains { event.contains($0) } }
        switch match.title {
        case .valorant:
            if has("china", "korea", "turk", "türk") { return nil }
            if has("vct_americas", "vct americas", "north america", "north_america") { return channel("valorant_americas") }
            if has("vct_emea", "vct emea") { return channel("valorant_emea") }
            if has("vct_pacific", "vct pacific") { return channel("valorant_pacific") }
            if has("brazil") { return channel("valorant_br") }
            if has("japan") { return channel("valorant_jpn") }
            if has("latin", "latam", "_lan", "_las") { return channel("valorant_la") }
            if has("spain") { return channel("valorant_es") }
            return ["champions", "masters"].contains(match.leagueSlug) || has("game_changers", "game changers") ? channel("valorant") : nil
        case .lol:
            switch match.leagueSlug {
            case "lck": return channel("lck")
            case "lec": return channel("lec")
            case "lcs": return channel("lcs")
            case "worlds", "msi", "first_stand": return channel("riotgames")
            default: return nil
            }
        case .cs2:
            if has("esl", "iem", "intel extreme") { return channel("eslcs") }
            if has("blast") { return channel("blastpremier") }
            if has("pgl") { return channel("pgl") }
            if has("starladder", "starseries") { return channel("starladder_cs_en") }
            if has("cct") { return channel("cct_cs") }
            return nil
        case .dota2:
            if has("dreamleague", "esl") { return channel("esl_dota2") }
            if has("pgl") { return channel("pgl_dota2") }
            if has("the international") { return channel("dota2ti") }
            return nil
        case .rocketleague: return has("rlcs") ? channel("rocketleague") : nil
        case .r6: return has("six invitational", "six major", "blast r6") ? channel("rainbow6") : nil
        case .overwatch: return has("owcs", "champions series") ? channel("ow_esports") : nil
        case .cod: return has("cdl", "call of duty league") ? channel("callofduty") : nil
        }
    }

    /// Asks for each channel's live still; an off-air channel answers with a "404" placeholder instead.
    static func live(_ channels: [SportsTwitchChannel]) async -> Set<String>? {
        await withTaskGroup(of: (String, Bool?).self) { group in
            for channel in channels {
                group.addTask {
                    var request = URLRequest(url: channel.preview(80, 45), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
                    request.httpMethod = "HEAD"
                    guard let (_, response) = try? await URLSession.shared.data(for: request), let http = response as? HTTPURLResponse else { return (channel.login, nil) }
                    return (channel.login, http.statusCode == 200 && !(http.url?.lastPathComponent.hasPrefix("404") ?? true))
                }
            }
            var live = Set<String>(), answered = false
            for await (login, on) in group { if let on { answered = true; if on { live.insert(login) } } }
            return answered ? live : nil
        }
    }
}

// MARK: - Client

extension SportsEsportsClient {
    private static let day: TimeInterval = 86400
    private static func riot(_ path: String, ttl: TimeInterval) async throws -> SportsJSON {
        try SportsJSON(data: await HTTP.data("\(riotBase)/\(path)", headers: ["x-api-key": riotKey], ttl: ttl, timeout: 15))["data"]
    }

    // MARK: Schedule

    /// A season of the top leagues: everything published ahead, and results back to `since`.
    /// Finished pages are kept on disk, so only the newest pages are asked for again.
    static func season(_ title: SportsEsportsTitle, since: Date) async -> [SportsEsportsMatch] {
        guard title.isRiot else { return [] }
        let base = (title == .valorant ? "val/getSchedule?hl=en-US&sport=val" : "gw/getSchedule?hl=en-US") + "&leagueId=" + title.topLeagues.joined(separator: ",")
        let file = "esports-season-\(title.rawValue)"
        let saved = DiskCache.data.load([SportsEsportsMatch].self, file, maxAge: 60 * day) ?? []
        let known = saved.filter { $0.state == .recent }.map(\.start).max() ?? .distantPast

        var all: [String: SportsEsportsMatch] = [:]
        for match in saved where match.state == .recent { all[match.id] = match }
        func page(_ token: String?) async -> (older: String, newer: String, matches: [SportsEsportsMatch])? {
            let extra = token.flatMap { $0.addingPercentEncoding(withAllowedCharacters: .alphanumerics) }.map { "&pageToken=\($0)" } ?? ""
            guard let data = try? SportsJSON(data: await HTTP.data("\(riotBase)/\(base)\(extra)", headers: ["x-api-key": riotKey], ttl: token == nil ? 120 : 1800, timeout: 15)),
                  let matches = try? riotEvents(data, title: title) else { return nil }
            let pages = data["data"]["schedule"]["pages"]
            return (pages["older"].text, pages["newer"].text, matches)
        }
        guard let first = await page(nil) else { return Array(all.values).sorted { $0.start < $1.start } }
        for match in first.matches { all[match.id] = match }
        var token = first.newer
        for _ in 0..<3 where !token.isEmpty {
            guard let next = await page(token), !next.matches.isEmpty else { break }
            for match in next.matches { all[match.id] = match }
            token = next.newer
        }
        token = first.older
        var oldest = first.matches.map(\.start).min() ?? Date(), complete = true
        // Stop once the pages reach what is already on disk.
        let reach = saved.isEmpty ? since : max(since, known.addingTimeInterval(-3 * day))
        for _ in 0..<16 where !token.isEmpty && oldest > reach {
            if Task.isCancelled { return Array(all.values).sorted { $0.start < $1.start } }
            guard let next = await page(token), !next.matches.isEmpty else { complete = false; break }
            for match in next.matches { all[match.id] = match }
            oldest = next.matches.map(\.start).min() ?? oldest
            token = next.older
        }
        let list = all.values.filter { $0.start >= since }.sorted { $0.start < $1.start }
        if complete { DiskCache.data.save(file, list.filter { $0.state == .recent }) }
        return list
    }

    // MARK: Rankings

    static func ranking(_ title: SportsEsportsTitle) async throws -> SportsEsportsRanking {
        let file = "esports-ranking-\(title.rawValue)-2"
        if let saved = DiskCache.data.load(SportsEsportsRanking.self, file, maxAge: 12 * 3600) { return saved }
        do {
            let fresh: SportsEsportsRanking
            switch title {
            case .valorant, .lol: fresh = try await riotRanking(title)
            case .cs2: fresh = try await valveRanking()
            case .dota2: fresh = try await dotaRanking()
            case .rocketleague, .r6, .overwatch, .cod: throw HTTP.Failure.decoding("No ranking")
            }
            DiskCache.data.save(file, fresh)
            return fresh
        } catch {
            // Rankings move slowly: an older copy is still right to show, with its date.
            if let saved = DiskCache.data.load(SportsEsportsRanking.self, file, maxAge: 60 * day) { return saved }
            throw error
        }
    }

    /// Riot's Global Power Rankings, published on the LoL Esports and VALORANT Esports sites.
    private static func riotRanking(_ title: SportsEsportsTitle) async throws -> SportsEsportsRanking {
        let host = title == .valorant ? "valorantesports.com" : "lolesports.com"
        let page = try await HTTP.data("https://\(host)/en-US/gpr", ttl: 0, timeout: 30)
        let rows = riotRanking(page: page, title: title)
        guard !rows.isEmpty else { throw HTTP.Failure.decoding("Riot's power rankings") }
        return SportsEsportsRanking(title: title, source: "Riot's Global Power Rankings", updated: rows.compactMap { $0.history.first?.date }.max(), rows: rows)
    }

    static func riotRanking(page: Data, title: SportsEsportsTitle) -> [SportsEsportsRanking.Row] {
        var seen = Set<String>(), rows: [SportsEsportsRanking.Row] = []
        for data in objects(in: page, startingWith: #"{"__typename":"TeamGPR""#) {
            guard let json = try? SportsJSON(data: data) else { continue }
            let team = json["team"], now = json["currentTeamGPR"], before = json["previousTeamGPR"]
            guard let rank = now["rank"].looseInt, let points = now["gprScore"].looseInt, !team["name"].text.isEmpty, seen.insert(team["id"].text).inserted else { continue }
            let record = json["teamMatchRecord"]
            let finishes: [SportsEsportsRanking.Finish] = json["tournaments"].array.compactMap { row in
                let event = row["tournament"], mine = event["standings"].array.first { $0["team"]["id"].text == team["id"].text }
                guard let place = mine?["placement"].looseInt, event["state"].text == "completed" else { return nil }
                return .init(id: event["id"].text, event: eventName(slug: event["slug"].text, league: event["league"]["name"].text), place: place, teams: event["teams"].array.count,
                             wins: row["tournamentRecord"]["wins"].looseInt ?? 0, losses: row["tournamentRecord"]["losses"].looseInt ?? 0, ended: SportsDates.parse(event["endTime"].text))
            }
            rows.append(.init(
                rank: rank,
                club: SportsEsportsClub(title: title, teamID: team["id"].text, name: team["name"].text, code: team["code"].text, logo: imageURL(team["image"]), region: team["homeLeague"]["name"].text),
                points: points, change: before["rank"].looseInt.map { $0 - rank },
                wins: record["wins"].looseInt, losses: record["losses"].looseInt,
                history: json["teamGPRHistory"].array.compactMap { p in
                    guard let date = SportsDates.parse(p["dateCalculated"].text), let points = p["gprScore"].looseInt else { return nil }
                    return .init(date: date, points: points, rank: p["rank"].looseInt ?? 0)
                },
                finishes: finishes.sorted { ($0.ended ?? .distantPast) > ($1.ended ?? .distantPast) }))
        }
        return rows.sorted { $0.rank < $1.rank }
    }

    /// The page ships its data as JSON inside a script; pick out each whole object that starts with `prefix`.
    private static func objects(in page: Data, startingWith prefix: String) -> [Data] {
        let needle = Data(prefix.utf8)
        var found: [Data] = [], from = page.startIndex
        while let start = page.range(of: needle, in: from..<page.endIndex)?.lowerBound {
            var depth = 0, quoted = false, escaped = false, end: Data.Index?
            page[start...].withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                for (offset, byte) in bytes.enumerated() {
                    if escaped { escaped = false; continue }
                    if byte == 0x5C { escaped = true; continue }
                    if byte == 0x22 { quoted.toggle(); continue }
                    if quoted { continue }
                    if byte == 0x7B { depth += 1 } else if byte == 0x7D { depth -= 1; if depth == 0 { end = start + offset + 1; return } }
                }
            }
            guard let end else { break }
            found.append(page.subdata(in: start..<end))
            from = end
        }
        return found
    }

    /// Valve's own regional standings for Counter-Strike, published on GitHub.
    private static func valveRanking() async throws -> SportsEsportsRanking {
        let repo = "ValveSoftware/counter-strike_regional_standings"
        let year = Calendar(identifier: .gregorian).component(.year, from: Date())
        var files: [String] = []
        for y in [year, year - 1] where files.count < 2 {
            let list = try? SportsJSON(data: await HTTP.data("https://api.github.com/repos/\(repo)/contents/live/\(y)", headers: ["Accept": "application/vnd.github+json"], ttl: 3600, timeout: 15))
            files = (list?.array ?? []).map { "\(y)/" + $0["name"].text }.filter { $0.contains("standings_global_") && $0.hasSuffix(".md") }.sorted() + files
        }
        guard let newest = files.last else { throw HTTP.Failure.decoding("Valve's standings") }
        func table(_ file: String) async throws -> [(Int, Int, String, [String])] {
            valveTable(String(decoding: try await HTTP.data("https://raw.githubusercontent.com/\(repo)/main/live/\(file)", ttl: 3600, timeout: 20), as: UTF8.self))
        }
        let now = try await table(newest)
        guard !now.isEmpty else { throw HTTP.Failure.decoding("Valve's standings") }
        var before: [String: Int] = [:]
        if files.count > 1, let rows = try? await table(files[files.count - 2]) { for row in rows where before[SportsEsportsClub.key(row.2)] == nil { before[SportsEsportsClub.key(row.2)] = row.0 } }
        let stamp = newest.components(separatedBy: "global_").last?.replacingOccurrences(of: ".md", with: "").replacingOccurrences(of: "_", with: "-") ?? ""
        var seen = Set<String>()
        let rows: [SportsEsportsRanking.Row] = now.prefix(150).compactMap { rank, points, name, roster in
            let club = SportsEsportsClub(title: .cs2, name: name)
            guard seen.insert(club.key).inserted else { return nil }
            return .init(rank: rank, club: club, points: points, change: before[club.key].map { $0 - rank }, roster: roster)
        }
        return SportsEsportsRanking(title: .cs2, source: "Valve's Regional Standings", updated: SportsDates.parse(stamp + "T12:00:00Z"), rows: rows)
    }

    /// "| 1 | 1959 | MOUZ | PR, Spinx, torzsi | [details](…) |"
    static func valveTable(_ text: String) -> [(Int, Int, String, [String])] {
        text.split(separator: "\n").compactMap { line in
            let cells = line.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard cells.count >= 5, let rank = Int(cells[1]), let points = Int(cells[2]), !cells[3].isEmpty else { return nil }
            return (rank, points, cells[3], cells[4].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
        }
    }

    /// Dota 2 has no official ranking; this is OpenDota's rating of teams that played in the last two months.
    private static func dotaRanking() async throws -> SportsEsportsRanking {
        let list = try SportsJSON(data: await HTTP.data("https://api.opendota.com/api/teams", ttl: 3600, timeout: 20))
        let active = list.array.filter { team in
            guard let last = team["last_match_time"].looseNumber, !team["name"].text.isEmpty else { return false }
            return Date().timeIntervalSince1970 - last < 60 * day && (team["wins"].looseInt ?? 0) + (team["losses"].looseInt ?? 0) >= 20
        }.sorted { ($0["rating"].looseNumber ?? 0) > ($1["rating"].looseNumber ?? 0) }
        guard !active.isEmpty else { throw HTTP.Failure.decoding("OpenDota") }
        var seen = Set<String>(), rows: [SportsEsportsRanking.Row] = []
        for team in active {
            let club = SportsEsportsClub(title: .dota2, teamID: team["team_id"].text, name: team["name"].text, code: team["tag"].text, logo: imageURL(team["logo_url"]))
            guard seen.insert(club.key).inserted else { continue }
            rows.append(.init(rank: rows.count + 1, club: club, points: Int(team["rating"].looseNumber ?? 0), wins: team["wins"].looseInt, losses: team["losses"].looseInt))
        }
        return SportsEsportsRanking(title: .dota2, source: "OpenDota team rating", updated: Date(), rows: rows)
    }

    // MARK: Events

    /// Events of the top leagues around now: the last ones played and the next ones.
    static func tournaments(_ title: SportsEsportsTitle) async -> [SportsEsportsTournament] {
        await withTaskGroup(of: [SportsEsportsTournament].self) { group in
            for league in title.topLeagues {
                group.addTask {
                    guard let data = try? await riot("gw/getTournamentsForLeague?hl=en-US&leagueId=\(league)", ttl: 6 * 3600) else { return [] }
                    return data["leagues"][0]["tournaments"].array.compactMap { row in
                        guard let start = SportsDates.parse(row["startDate"].text + "T00:00:00Z"), let end = SportsDates.parse(row["endDate"].text + "T23:59:59Z"),
                              end > Date().addingTimeInterval(-340 * day), start < Date().addingTimeInterval(120 * day) else { return nil }
                        let slug = row["slug"].text
                        return SportsEsportsTournament(id: row["id"].text, title: title, name: eventName(slug: slug, league: ""), league: league, start: start, end: end)
                    }
                }
            }
            var all: [SportsEsportsTournament] = []
            for await rows in group { all += rows }
            // On now, then the next to start, then the latest to finish.
            let on = all.filter(\.isOn).sorted { $0.end < $1.end }, next = all.filter { $0.start > Date() }.sorted { $0.start < $1.start }
            return on + next + all.filter { $0.isOver }.sorted { $0.end > $1.end }
        }
    }

    /// "vct_americas_stage_2_2026" → "VCT Americas Stage 2 2026".
    static func eventName(slug: String, league: String) -> String {
        guard !slug.isEmpty else { return league }
        let upper: Set<String> = ["vct", "emea", "lck", "lec", "lpl", "lcs", "lcp", "lta", "msi", "cblol", "cn", "na"]
        let words = slug.split(whereSeparator: { $0 == "_" || $0 == "-" }).map { upper.contains($0.lowercased()) ? $0.uppercased() : $0.prefix(1).uppercased() + $0.dropFirst() }
        return words.joined(separator: " ")
    }

    static func sections(_ event: SportsEsportsTournament) async throws -> [SportsEsportsTable] {
        let data = try await riot("gw/getStandingsV3?hl=en-US&tournamentId=\(event.id)", ttl: event.isOver ? 6 * 3600 : 300)
        var out: [SportsEsportsTable] = []
        for stage in data["standings"].array.flatMap({ $0["stages"].array }) {
            for section in stage["sections"].array {
                var item = SportsEsportsTable(id: "\(stage["id"].text)-\(section["id"].text)-\(out.count)", stage: stage["name"].text, name: section["name"].text)
                for rank in section["rankings"].array {
                    for team in rank["teams"].array where !team["name"].text.isEmpty {
                        item.rows.append(.init(place: rank["ordinal"].looseInt ?? item.rows.count + 1,
                                               club: SportsEsportsClub(title: event.title, teamID: team["id"].text, name: team["name"].text, code: team["code"].text, logo: imageURL(team["image"])),
                                               wins: team["record"]["wins"].looseInt ?? 0, losses: team["record"]["losses"].looseInt ?? 0))
                    }
                }
                for column in section["columns"].array {
                    item.columns.append(column["cells"].array.map { cell in
                        .init(name: cell["name"].text, matches: cell["matches"].array.compactMap { bracketMatch($0, event: event, stage: cell["name"].text) })
                    })
                }
                if !item.rows.isEmpty || item.columns.contains(where: { $0.contains { !$0.matches.isEmpty } }) { out.append(item) }
            }
        }
        // The deciding stage comes first.
        return out.reversed()
    }

    private static func bracketMatch(_ row: SportsJSON, event: SportsEsportsTournament, stage: String) -> SportsEsportsMatch? {
        guard isDigits(row["id"].text) else { return nil }
        let states: [String: SportsEsportsMatch.State] = ["inProgress": .live, "completed": .recent]
        let state = states[row["state"].text] ?? .upcoming
        var teams = row["teams"].array.prefix(2).map { team in
            SportsEsportsTeam(id: team["id"].text, name: team["name"].textOrNil ?? "TBD", code: team["code"].text, logo: imageURL(team["image"]),
                              score: state == .upcoming ? nil : team["result"]["gameWins"].looseInt, winner: state == .recent ? team["result"]["outcome"].string == "win" : nil)
        }
        while teams.count < 2 { teams.append(SportsEsportsTeam(id: "tbd\(teams.count)", name: "TBD")) }
        // Brackets carry no date of their own; the match page fills it in from the schedule.
        return SportsEsportsMatch(matchID: row["id"].text, title: event.title, state: state, start: .distantPast, eventID: event.id, eventName: event.name, stage: stage, teams: teams,
                                  sourceURL: "https://\(event.title == .valorant ? "valorantesports.com" : "lolesports.com")/en-US/tournament/\(event.id)")
    }

    // MARK: A match

    static func details(_ match: SportsEsportsMatch) async -> SportsEsportsDetails? {
        guard match.title.isRiot else { return nil }
        let op = match.title == .valorant ? "val/getEventDetails?hl=en-US&sport=val&id=" : "gw/getEventDetails?hl=en-US&id="
        guard let data = try? await riot(op + match.matchID, ttl: match.state == .recent ? 900 : 60) else { return nil }
        let event = data["event"], body = event["match"]
        guard event.exists else { return nil }
        let games: [SportsEsportsGame] = body["games"].array.compactMap { game in
            let state = game["state"].text
            guard state != "unneeded", let number = game["number"].looseInt else { return nil }
            let videos: [SportsEsportsGame.Video] = game["vods"].array.compactMap { vod in
                let id = vod["parameter"].text
                guard vod["provider"].text == "youtube", id.count == 11, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }) else { return nil }
                return .init(youtubeID: id, start: max(0, (vod["startMillis"].looseInt ?? 0) / 1000), language: vod["locale"].text)
            }
            return SportsEsportsGame(id: game["id"].text, number: number, state: state, blueTeamID: game["teams"].array.first { $0["side"].text == "blue" }?["id"].text ?? "", videos: videos)
        }
        return SportsEsportsDetails(
            teams: body["teams"].array.map { SportsEsportsTeam(id: $0["id"].text, name: $0["name"].text, code: $0["code"].text, logo: imageURL($0["image"]), score: $0["result"]["gameWins"].looseInt) },
            tournamentID: event["tournament"]["id"].text, games: games)
    }

    /// Gold, kills and champions for one League game, live or finished. Riot's feed is about a minute behind.
    static func lolGame(_ game: SportsEsportsGame) async -> SportsLoLGame? {
        let base = "https://feed.lolesports.com/livestats/v1/window/\(game.id)"
        guard isDigits(game.id), let first = try? SportsJSON(data: await HTTP.data(base, ttl: 600, timeout: 10)) else { return nil }
        var payload = first
        if let start = first["frames"][0]["rfc460Timestamp"].textOrNil.flatMap(SportsDates.parse) {
            // Asking past the end returns the last moment of the game. The feed wants times on a ten second mark.
            let seconds = (min(start.addingTimeInterval(95 * 60), Date().addingTimeInterval(-60)).timeIntervalSince1970 / 10).rounded(.down) * 10
            let stamp = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: seconds))
            if let later = try? SportsJSON(data: await HTTP.data("\(base)?startingTime=\(stamp)", ttl: game.state == "completed" ? 3600 : 15, timeout: 10)), !later["frames"].array.isEmpty { payload = later }
        }
        guard let frame = payload["frames"].array.last else { return nil }
        let meta = first["gameMetadata"], patch = meta["patchVersion"].text.split(separator: ".").prefix(2).joined(separator: ".") + ".1"
        func side(_ key: String) -> SportsLoLGame.Side {
            let now = frame["\(key)Team"], who = meta["\(key)TeamMetadata"]
            var out = SportsLoLGame.Side(teamID: who["esportsTeamId"].text, kills: now["totalKills"].looseInt ?? 0, gold: now["totalGold"].looseInt ?? 0, towers: now["towers"].looseInt ?? 0,
                                         barons: now["barons"].looseInt ?? 0, inhibitors: now["inhibitors"].looseInt ?? 0, dragons: now["dragons"].array.map(\.text))
            let stats = Dictionary(now["participants"].array.map { ($0["participantId"].looseInt ?? 0, $0) }, uniquingKeysWith: { a, _ in a })
            out.players = who["participantMetadata"].array.map { p in
                let id = p["participantId"].looseInt ?? 0, s = stats[id] ?? .null
                return .init(id: id, name: p["summonerName"].text, champion: p["championId"].text, role: p["role"].text, level: s["level"].looseInt ?? 0, kills: s["kills"].looseInt ?? 0,
                             deaths: s["deaths"].looseInt ?? 0, assists: s["assists"].looseInt ?? 0, creeps: s["creepScore"].looseInt ?? 0, gold: s["totalGold"].looseInt ?? 0)
            }
            return out
        }
        let blue = side("blue"), red = side("red")
        guard !blue.players.isEmpty, blue.gold + red.gold > 0 else { return nil }
        return SportsLoLGame(state: frame["gameState"].text, blue: blue, red: red, patch: patch)
    }

    // MARK: A team

    static func roster(_ club: SportsEsportsClub) async -> [SportsEsportsPlayer] {
        guard isDigits(club.teamID) else { return [] }
        switch club.title {
        case .lol, .valorant:
            guard let data = try? await riot("gw/getTeams?hl=en-US&id=\(club.teamID)", ttl: 6 * 3600) else { return [] }
            let order = ["top", "jungle", "mid", "bottom", "support"]
            return data["teams"][0]["players"].array.map { p in
                let role = p["role"].text
                return SportsEsportsPlayer(id: p["id"].text, name: p["summonerName"].text, realName: [p["firstName"].text, p["lastName"].text].filter { !$0.isEmpty }.joined(separator: " "),
                                           role: role == "none" ? "" : role, image: imageURL(p["image"]))
            }
            .filter { !$0.name.isEmpty }
            .enumerated().sorted { a, b in
                let x = order.firstIndex(of: a.element.role) ?? 9, y = order.firstIndex(of: b.element.role) ?? 9
                return x == y ? a.offset < b.offset : x < y
            }.map(\.element)
        case .dota2:
            guard let list = try? SportsJSON(data: await HTTP.data("https://api.opendota.com/api/teams/\(club.teamID)/players", ttl: 6 * 3600, timeout: 15)) else { return [] }
            return list.array.filter { $0["is_current_team_member"].isTrue }.map { .init(id: $0["account_id"].text, name: $0["name"].textOrNil ?? "Player \($0["account_id"].text)", realName: "\($0["games_played"].text) games") }
        case .cs2, .rocketleague, .r6, .overwatch, .cod: return []
        }
    }

    /// A Dota team's latest matches. Scores are kills.
    static func dotaResults(_ club: SportsEsportsClub) async -> [SportsEsportsMatch] {
        guard club.title == .dota2, isDigits(club.teamID),
              let list = try? SportsJSON(data: await HTTP.data("https://api.opendota.com/api/teams/\(club.teamID)/matches", ttl: 900, timeout: 15)) else { return [] }
        return list.array.prefix(30).compactMap { row in
            guard let start = row["start_time"].looseNumber else { return nil }
            let radiant = row["radiant"].isTrue, won = row["radiant_win"].bool.map { $0 == radiant }
            let mine = SportsEsportsTeam(id: club.teamID, name: club.name, code: club.code, logo: club.logo, score: row[radiant ? "radiant_score" : "dire_score"].looseInt, winner: won)
            let other = SportsEsportsTeam(id: row["opposing_team_id"].text, name: row["opposing_team_name"].textOrNil ?? "Unknown team", logo: imageURL(row["opposing_team_logo"]),
                                          score: row[radiant ? "dire_score" : "radiant_score"].looseInt, winner: won.map { !$0 })
            return SportsEsportsMatch(matchID: row["match_id"].text, title: .dota2, state: .recent, start: Date(timeIntervalSince1970: start), eventID: row["leagueid"].text,
                                      eventName: row["league_name"].text, teams: [mine, other], sourceURL: "https://www.opendota.com/matches/\(row["match_id"].text)")
        }
    }
}

// MARK: - Store

#if os(tvOS)
extension SettingKey where Value == [SportsEsportsClub] {
    /// Followed esports teams (per profile).
    static let sportsEsportsTeams = SettingKey("sports.esportsTeams", default: [])
}
#endif

/// Followed esports teams, and what the esports pages have loaded.
@MainActor
@Observable
final class SportsEsportsStore {
    static let shared = SportsEsportsStore()

    private(set) var teams: [SportsEsportsClub] = []
    private(set) var rankings: [SportsEsportsTitle: SportsEsportsRanking] = [:]
    private(set) var rankingFailed: Set<SportsEsportsTitle> = []
    private(set) var seasons: [SportsEsportsTitle: [SportsEsportsMatch]] = [:]
    private(set) var events: [SportsEsportsTitle: [SportsEsportsTournament]] = [:]
    /// Logins of official channels on air now; nil until Twitch has answered.
    private(set) var liveChannels: Set<String>?

    @ObservationIgnored private var seasonAt: [SportsEsportsTitle: Date] = [:]
    @ObservationIgnored private var channelsAt: Date?
    @ObservationIgnored private var loading: [SportsEsportsTitle: Task<[SportsEsportsMatch], Never>] = [:]

    private init() {
        load()
        #if os(tvOS)
        NotificationCenter.default.addObserver(forName: .harborProfileChanged, object: nil, queue: .main) { [weak self] _ in Task { @MainActor in self?.load() } }
        #endif
    }

    private func load() {
        #if os(tvOS)
        teams = AppSettings.shared[.sportsEsportsTeams]
        #else
        teams = UserDefaults.standard.data(forKey: "sports.esportsTeams").flatMap { try? JSONDecoder().decode([SportsEsportsClub].self, from: $0) } ?? []
        #endif
    }
    private func save() {
        #if os(tvOS)
        AppSettings.shared[.sportsEsportsTeams] = teams
        #else
        UserDefaults.standard.set(try? JSONEncoder().encode(teams), forKey: "sports.esportsTeams")
        #endif
    }

    func follows(_ club: SportsEsportsClub) -> Bool { teams.contains { $0.id == club.id } }
    func follows(_ match: SportsEsportsMatch) -> Bool { teams.contains { match.involves($0) } }
    func toggle(_ club: SportsEsportsClub) {
        if let index = teams.firstIndex(where: { $0.id == club.id }) { teams.remove(at: index); save(); return }
        teams.append(filled(club))
        save()
        // Following a team means wanting its game on the page.
        #if os(tvOS)
        if !AppSettings.shared[.sportsEsportsTitles].contains(club.title.rawValue) { AppSettings.shared[.sportsEsportsTitles].append(club.title.rawValue) }
        #else
        if !SportsSettings.shared.esportsTitles.contains(club.title.rawValue) { SportsSettings.shared.esportsTitles.append(club.title.rawValue) }
        #endif
    }

    /// The games shown on the esports pages.
    func setTitles(_ titles: [SportsEsportsTitle]) {
        #if os(tvOS)
        AppSettings.shared[.sportsEsportsTitles] = titles.map(\.rawValue)
        #else
        SportsSettings.shared.esportsTitles = titles.map(\.rawValue)
        #endif
    }

    /// The same team with the id, crest and region the ranking knows.
    func filled(_ club: SportsEsportsClub) -> SportsEsportsClub {
        var out = club
        if let known = rankings[club.title]?.row(for: club)?.club {
            if out.teamID.isEmpty { out.teamID = known.teamID }
            if out.region.isEmpty { out.region = known.region }
            if out.code.isEmpty { out.code = known.code }
            if out.logo == nil { out.logo = known.logo }
        }
        if out.logo == nil { out.logo = logo(club) }
        return out
    }

    /// Valve's ranking has no crests; the day's matches do.
    func logo(_ club: SportsEsportsClub) -> String? {
        if let logo = club.logo { return logo }
        if let saved = logos[club.id] { return saved }
        // The same organisation usually wears the same crest in its other games.
        for title in SportsEsportsTitle.allCases where title != club.title {
            if let logo = rankings[title]?.row(for: club)?.club.logo { return logo }
        }
        return nil
    }
    @ObservationIgnored private lazy var logos: [String: String] = DiskCache.data.load([String: String].self, "esports-crests") ?? [:]
    func learnLogos() {
        let before = logos.count
        for match in SportsBoardStore.shared.esports[.cs2]?.matches ?? [] {
            for team in match.teams { if let logo = team.logo { logos["cs2:\(SportsEsportsClub.key(team.name))"] = logo } }
        }
        if logos.count != before { DiskCache.data.save("esports-crests", logos) }
    }

    // MARK: Loading

    func loadRanking(_ title: SportsEsportsTitle) async {
        if let have = rankings[title], have.updated.map({ Date().timeIntervalSince($0) < 12 * 3600 }) ?? false { return }
        do {
            rankings[title] = try await SportsEsportsClient.ranking(title)
            rankingFailed.remove(title)
        } catch { if rankings[title] == nil { rankingFailed.insert(title) } }
    }

    func loadEvents(_ title: SportsEsportsTitle) async {
        guard title.isRiot, events[title]?.isEmpty ?? true else { return }
        events[title] = await SportsEsportsClient.tournaments(title)
    }

    /// The top leagues' season. Asked for again every five minutes while a page needs it.
    func loadSeason(_ title: SportsEsportsTitle) async {
        guard title.isRiot else { return }
        if let at = seasonAt[title], Date().timeIntervalSince(at) < 300 { return }
        let task = loading[title] ?? Task { await SportsEsportsClient.season(title, since: Date().addingTimeInterval(-330 * 86400)) }
        loading[title] = task
        let list = await task.value
        loading[title] = nil
        if !list.isEmpty { seasons[title] = list; seasonAt[title] = Date() }
    }

    /// Everything the esports page shows for these games. Runs until cancelled, keeping the live channels fresh.
    func keepFresh(_ titles: [SportsEsportsTitle]) async {
        learnLogos()
        await withTaskGroup(of: Void.self) { group in
            for title in titles {
                group.addTask { await self.loadRanking(title) }
                group.addTask { await self.loadEvents(title) }
            }
            group.addTask { await self.refreshChannels() }
        }
        while !Task.isCancelled {
            learnLogos()
            for title in titles where title.isRiot { await loadSeason(title) }
            try? await Task.sleep(for: .seconds(150))
            await refreshChannels()
        }
    }

    func refreshChannels(force: Bool = false) async {
        guard force || channelsAt.map({ Date().timeIntervalSince($0) > 120 }) ?? true else { return }
        channelsAt = Date()
        if let live = await SportsTwitch.live(SportsTwitch.channels) { liveChannels = live }
    }

    // MARK: Derived

    /// Matches for one game, or all shown games: the day's feeds plus the top leagues' season, each once.
    func matches(_ title: SportsEsportsTitle?) -> [SportsEsportsMatch] {
        let board = SportsBoardStore.shared
        let titles = title.map { [$0] } ?? board.esportsTitles
        var seen = Set<String>(), out: [SportsEsportsMatch] = []
        for match in SportsEsportsClient.current(titles.flatMap { board.esports[$0]?.matches ?? [] }) + titles.flatMap({ seasons[$0] ?? [] }) where seen.insert(match.id).inserted {
            // The season's copy is only as fresh as its last load, so it cannot vouch for "live".
            if match.state == .upcoming, match.start < Date().addingTimeInterval(-60) { continue }
            out.append(match)
        }
        return out
    }
    func live(_ title: SportsEsportsTitle?) -> [SportsEsportsMatch] { sorted(SportsBoardStore.shared.esportsMatches.filter { $0.state == .live && (title == nil || $0.title == title) }) }
    func upcoming(_ title: SportsEsportsTitle?) -> [SportsEsportsMatch] { matches(title).filter { $0.state == .upcoming && $0.isDecided }.sorted { $0.start < $1.start } }
    func recent(_ title: SportsEsportsTitle?) -> [SportsEsportsMatch] { matches(title).filter { $0.state == .recent }.sorted { $0.start > $1.start } }

    /// A match worth opening with: a followed team, or one from the top of its game's ranking.
    func isBig(_ match: SportsEsportsMatch) -> Bool {
        follows(match) || match.teams.contains { team in rankings[match.title]?.row(for: team.club(match.title)).map { $0.rank <= 30 } ?? false }
    }

    /// Followed teams first, then the order given.
    func sorted(_ list: [SportsEsportsMatch]) -> [SportsEsportsMatch] { list.filter(follows) + list.filter { !follows($0) } }

    func next(for club: SportsEsportsClub) -> SportsEsportsMatch? {
        let mine = matches(club.title).filter { $0.involves(club) }
        return mine.first { $0.state == .live } ?? mine.filter { $0.state == .upcoming }.min { $0.start < $1.start }
    }
    func results(for club: SportsEsportsClub) -> [SportsEsportsMatch] { matches(club.title).filter { $0.state == .recent && $0.involves(club) }.sorted { $0.start > $1.start } }

    /// Well-known teams for the games without a ranking Harbor can read. Between seasons their schedules are empty too.
    private static let known: [SportsEsportsTitle: [String]] = [
        .rocketleague: ["Karmine Corp", "Team Vitality", "Team Falcons", "NRG", "Dignitas", "FURIA", "Spacestation Gaming", "Gen.G", "Shopify Rebellion", "Twisted Minds", "Ninjas in Pyjamas", "FaZe Clan", "Team Heretics", "Manchester City Esports", "MIBR", "PWR", "Wolves Esports", "All Gamers Global"],
        .r6: ["FaZe Clan", "Team Secret", "G2 Esports", "Team Falcons", "FURIA", "Ninjas in Pyjamas", "Spacestation Gaming", "Shopify Rebellion", "DarkZero", "M80", "Wildcard", "Virtus.pro"],
        .overwatch: ["T1", "ZETA DIVISION", "Crazy Raccoon", "Dallas Fuel", "Team Falcons", "Team Liquid", "Spacestation Gaming", "Twisted Minds", "Virtus.pro", "Team Peps", "Disguised", "Weibo Gaming", "JD Gaming", "All Gamers", "Milk Tea"],
        .cod: ["OpTic Texas", "Los Angeles Thieves", "FaZe Vegas", "Toronto KOI", "Boston Breach", "Carolina Royal Ravens", "Cloud9 New York", "G2 Minnesota", "Miami Heretics", "Paris Gentle Mates", "Riyadh Falcons", "Vancouver Surge"],
    ]
    private func known(_ title: SportsEsportsTitle) -> [SportsEsportsClub] { (Self.known[title] ?? []).map { filled(SportsEsportsClub(title: title, name: $0)) } }

    /// Teams to offer: the best ranked of each shown game, or its well-known ones, taking turns.
    func suggestions(_ titles: [SportsEsportsTitle]) -> [SportsEsportsClub] {
        let lists = titles.map { title in (rankings[title]?.rows.prefix(12).map { filled($0.club) }) ?? Array(known(title).prefix(12)) }
        return (0..<12).flatMap { i in lists.compactMap { i < $0.count ? $0[i] : nil } }
    }

    /// Every team that can be followed in a game: the ranking first, then teams on the schedule it leaves out, then well-known ones.
    func clubs(_ title: SportsEsportsTitle) -> [SportsEsportsClub] {
        var seen = Set<String>()
        let ranked = (rankings[title]?.rows ?? []).map { filled($0.club) }
        let playing = matches(title).flatMap { match in match.teams.filter(\.isDecided).map { $0.club(title, region: title.isRiot ? match.eventName : "") } }
        return (ranked + playing.sorted { $0.name.localizedCompare($1.name) == .orderedAscending } + known(title)).filter { seen.insert($0.id).inserted }
    }

    /// One day of the schedule. Matches whose teams aren't known yet are counted by event instead of listed.
    struct Day: Identifiable { var date: Date; var matches: [SportsEsportsMatch]; var undecided: [String]; var id: Date { date } }
    func days(_ title: SportsEsportsTitle, followedOnly: Bool = false) -> [Day] {
        let all = matches(title).filter { $0.state != .recent && (!followedOnly || follows($0)) }
        return Dictionary(grouping: all) { Calendar.current.startOfDay(for: $0.start) }.sorted { $0.key < $1.key }.map { date, list in
            let open = Dictionary(grouping: list.filter { !$0.isDecided }) { [$0.eventName, $0.stage].filter { !$0.isEmpty }.joined(separator: " · ") }
            return Day(date: date, matches: list.filter(\.isDecided).sorted { $0.start < $1.start },
                       undecided: open.map { "\($0.key): \($0.value.count) \($0.value.count == 1 ? "match" : "matches"), teams not set yet" }.sorted())
        }
    }
}
