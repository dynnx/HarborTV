import Foundation
import Observation

// The personal half of the Sports home: what the viewer follows and opens decides what leads, whose highlights show,
// and which news is listed. Everything is worked out on the device from the public feeds.

// MARK: - Clips

/// A highlight or interview ESPN publishes for playing, streamed from ESPN.
struct SportsClip: Hashable, Identifiable, Sendable {
    var id: String
    var headline: String
    var seconds: Int
    var image: String
    /// Adapts to the connection.
    var url: URL
    /// One full-quality file: starts faster and looks sharper, but uses more data.
    var file: URL?
    var published: Date?
    /// League tag, and the game it belongs to when the feed says.
    var league: String
    var gameUID: String?

    var imageURL: URL? { image.isEmpty ? nil : URL(string: image) }
    var leagueDef: SportsLeague? { SportsLeagueCatalog.league(tag: league) }
    /// "Iraola: Difficult to accept…": someone talking, not play.
    var isTalk: Bool {
        guard let colon = headline.range(of: ": ") else { return false }
        return !headline.lowercased().contains("highlights") && headline[..<colon.lowerBound].split(separator: " ").count <= 3
    }
    /// "1:24"
    var length: String { seconds > 0 ? "\(seconds / 60):\(String(format: "%02d", seconds % 60))" : "" }
}

enum SportsClipParser {
    #if os(tvOS)
    private static let device = "settop"
    #else
    private static let device = "handset"
    #endif

    /// ESPN says where, when and on what each clip may play. One that isn't cleared for this viewer is left out.
    private static func allowed(_ v: SportsJSON, now: Date, region: String?) -> Bool {
        if v["premium"].isTrue { return false }
        let time = v["timeRestrictions"]
        if let from = SportsDates.parse(time["embargoDate"].text), from > now { return false }
        if let until = SportsDates.parse(time["expirationDate"].text), until < now { return false }
        func passes(_ rule: SportsJSON, _ list: String, _ value: String?) -> Bool {
            let values = rule[list].array.map { $0.text.lowercased() }
            guard !values.isEmpty, let value = value?.lowercased() else { return true }
            return rule["type"].text == "blacklist" ? !values.contains(value) : values.contains(value)
        }
        return passes(v["geoRestrictions"], "countries", region) && passes(v["deviceRestrictions"], "devices", device)
    }

    static func clip(_ v: SportsJSON, league: String, gameUID: String? = nil, now: Date = Date(),
                     region: String? = Locale.current.region?.identifier) -> SportsClip? {
        let source = v["links"]["source"]
        let link = source["HLS"]["HD"]["href"].textOrNil ?? source["HLS"]["href"].textOrNil ?? source["href"].text
        let id = v["id"].text, headline = v["headline"].text
        guard !id.isEmpty, !headline.isEmpty, link.hasPrefix("https://"), let url = URL(string: link), allowed(v, now: now, region: region) else { return nil }
        return SportsClip(id: id, headline: headline, seconds: v["duration"].looseInt ?? 0, image: v["thumbnail"].text, url: url,
                          file: source["href"].textOrNil.flatMap { $0.hasPrefix("https://") ? URL(string: $0) : nil },
                          published: SportsDates.parse(v["originalPublishDate"].textOrNil ?? v["lastModified"].text), league: league, gameUID: gameUID)
    }

    static func clips(_ rows: [SportsJSON], league: String, gameUID: String? = nil) -> [SportsClip] {
        rows.prefix(30).compactMap { clip($0, league: league, gameUID: gameUID) }
    }
}

extension SportsESPNClient {
    /// The video behind a "Media" news item.
    func clip(id: String, league: SportsLeague) async -> SportsClip? {
        guard !id.isEmpty, id.allSatisfy(\.isNumber),
              let data = try? await json("https://content.core.api.espn.com/v1/video/clips/\(id)", timeout: 8) else { return nil }
        return SportsClipParser.clip(data["videos"][0].exists ? data["videos"][0] : data, league: league.tag)
    }

    /// Every clip of one game.
    func clips(for game: SportsGame) async -> [SportsClip] {
        guard let league = game.leagueDef, !league.isScheduleOnly, league.group != "combat", league.group != "tennis",
              let data = try? await json("\(Self.siteBase)/\(league.path)/summary?event=\(game.id)") else { return game.clips }
        let found = SportsClipParser.clips(data["videos"].array, league: league.tag, gameUID: game.uid)
        return found.isEmpty ? game.clips : found
    }

    /// The parts of a team's page its card on the home needs.
    func card(team: SportsTeam, league: SportsLeague) async -> SportsTeamCard? {
        async let games = try? schedule(teamID: team.id, league: league)
        async let page = league.isScheduleOnly ? nil : try? json("\(Self.siteBase)/\(league.path)/teams/\(team.id)")
        let list = await games, data = await page
        guard list != nil || data != nil else { return nil }
        let profile = data.map { SportsProfileParser.team($0, fallback: team) }
        var card = SportsTeamCard(team: team, color: profile?.color ?? "", altColor: profile?.altColor ?? "",
                                  standing: profile?.standing ?? "", record: profile?.records.first?.value ?? "")
        card.games = list ?? []
        return card
    }
}

// MARK: - Your teams

struct SportsTeamCard: Hashable, Identifiable, Sendable {
    var team: SportsTeam
    var color: String
    var altColor: String
    var standing: String
    var record: String
    var games: [SportsGame] = []
    var id: String { team.uid }

    var form: [SportsFormGame] { SportsExtrasParser.form(games, teamID: team.id) }
    /// The game on now or coming next.
    func next(now: Date = Date()) -> SportsGame? {
        games.first(where: \.isLive) ?? games.filter { $0.state == .pre && ($0.start ?? .distantPast) > now.addingTimeInterval(-4 * 3600) }.min { $0.startMs < $1.startMs }
    }
    var last: SportsGame? { games.filter { $0.state == .post && !$0.home.score.isEmpty }.max { $0.startMs < $1.startMs } }
}

extension SportsGame {
    /// "W 4–1 vs Bournemouth", seen from one team's side. Nil unless the game is over.
    func result(for team: SportsTeam) -> (letter: String, verb: String, score: String, opponent: SportsSide)? {
        guard state == .post, !home.score.isEmpty else { return nil }
        let atHome = home.id == team.id || (away.id != team.id && home.name == team.name)
        let mine = atHome ? home : away, theirs = atHome ? away : home
        let a = Double(mine.score) ?? 0, b = Double(theirs.score) ?? 0
        var letter = "D", verb = "drew with"
        if mine.winner || (!theirs.winner && a > b) { letter = "W"; verb = "beat" } else if theirs.winner || a < b { letter = "L"; verb = "lost to" }
        return (letter, verb, "\(mine.score)–\(theirs.score)", theirs)
    }

    func opponent(of team: SportsTeam) -> SportsSide { home.id == team.id || home.name == team.name ? away : home }
}

// MARK: - What leads

/// Orders games for one viewer: teams they follow, then leagues they open most, otherwise the feed's own order.
struct SportsTaste: Sendable {
    var teams: [SportsTeam]
    /// League key to times opened.
    var opened: [String: Int]

    @MainActor static var current: SportsTaste {
        SportsTaste(teams: SportsFavoritesStore.shared.teams, opened: SportsFavoritesStore.shared.opened)
    }

    func follows(_ game: SportsGame) -> SportsTeam? {
        guard !teams.isEmpty, let key = game.leagueDef?.key else { return nil }
        return teams.first { $0.leagueKey == key && ($0.id == game.home.id || $0.id == game.away.id || $0.name == game.home.name || $0.name == game.away.name) }
    }

    func weight(league tag: String) -> Int {
        guard let key = SportsLeagueCatalog.league(tag: tag)?.key else { return 0 }
        return min(opened[key] ?? 0, 30) + (teams.contains { $0.leagueKey == key } ? 12 : 0)
    }

    func sorted(_ games: [SportsGame]) -> [SportsGame] {
        let rows: [(offset: Int, weight: Int, game: SportsGame)] = games.enumerated().map { offset, game in
            let mine = follows(game) == nil ? 0 : 1000
            return (offset, mine + weight(league: game.league), game)
        }
        return rows.sorted { $0.weight == $1.weight ? $0.offset < $1.offset : $0.weight > $1.weight }.map(\.game)
    }

    /// The game at the top: a followed team playing now, then today, just finished, or coming soon; else the day's biggest.
    func lead(today: [SportsGame], upcoming: [SportsGame], yesterday: [SportsGame], onlyMine: Bool = false, now: Date = Date()) -> SportsHotEvent? {
        let mine = sorted(today).filter { follows($0) != nil }
        if let game = mine.first(where: \.isLive) { return SportsHotEvent(game: game, reason: "Your team is on", score: 0) }
        if let game = mine.filter({ $0.state == .pre }).min(by: { $0.startMs < $1.startMs }) { return SportsHotEvent(game: game, reason: "Your team plays today", score: 0) }
        if let game = mine.filter({ $0.state == .post }).max(by: { $0.startMs < $1.startMs }) { return SportsHotEvent(game: game, reason: "Your team today", score: 0) }
        if let game = upcoming.first(where: { follows($0) != nil && $0.startMs < now.addingTimeInterval(2 * 86400).timeIntervalSince1970 * 1000 }) {
            return SportsHotEvent(game: game, reason: "Up next for you", score: 0)
        }
        if let game = yesterday.first(where: { follows($0) != nil }) { return SportsHotEvent(game: game, reason: "Your team yesterday", score: 0) }
        if onlyMine { return nil }
        if let hot = SportsHotEvents.rank(today + upcoming).max(by: { $0.score + Double(weight(league: $0.game.league)) < $1.score + Double(weight(league: $1.game.league)) }) { return hot }
        return (sorted(today.filter { $0.state == .post }) + sorted(yesterday)).first.map { SportsHotEvent(game: $0, reason: "Latest result", score: 0) }
    }
}

/// A live game and the viewer's own channel that should be showing it.
struct SportsWatchable: Identifiable, Sendable {
    var game: SportsGame
    var match: SportsChannelMatch
    var id: String { game.uid }
    /// The guide or the channel's name says it is this game; otherwise it is the network that usually carries it.
    var isCertain: Bool { match.tier == .exact }
}

/// Loads the personal rows. Each fills in on its own, and an answer that doesn't come leaves its row out.
@MainActor
@Observable
final class SportsHomeStore {
    static let shared = SportsHomeStore()

    private(set) var cards: [String: SportsTeamCard] = [:]
    private(set) var clips: [SportsClip] = []
    private(set) var articles: [SportsArticle] = []
    private(set) var watchable: [SportsWatchable] = []
    private(set) var channels: [SportsChannelCandidate] = []
    /// Nil until looked up; false when the viewer has no Live TV channels at all.
    private(set) var hasChannels: Bool?

    @ObservationIgnored private var loadedFor: [String] = []
    @ObservationIgnored private var loadedAt: Date?
    private static let interval: TimeInterval = 10 * 60

    private init() {}

    /// Team cards, highlights and news. Asks again every ten minutes, or at once when the viewer follows someone new.
    func refresh(force: Bool = false) async {
        let store = SportsFavoritesStore.shared, board = SportsBoardStore.shared
        let onlyMine = store.showsOnlyMine
        let key = store.teams.map(\.uid) + store.leagueKeys + [onlyMine ? "mine" : "all"]
        guard force || key != loadedFor || loadedAt.map({ Date().timeIntervalSince($0) > Self.interval }) ?? true else { return }
        let taste = SportsTaste.current
        let teams = Array(store.teams.prefix(16))
        cards = cards.filter { entry in teams.contains { $0.uid == entry.key } }

        await withTaskGroup(of: (String, SportsTeamCard?).self) { group in
            for team in teams {
                guard let league = SportsLeagueCatalog.league(key: team.leagueKey) else { continue }
                group.addTask { (team.uid, await SportsESPNClient.shared.card(team: team, league: league)) }
            }
            for await (id, card) in group { if let card { cards[id] = card } }
        }
        guard !Task.isCancelled else { return }

        // Leagues in the viewer's order, the ones they open or follow a team in first.
        let leagues = store.leagues.enumerated().sorted { a, b in
            let x = taste.weight(league: a.element.tag), y = taste.weight(league: b.element.tag)
            return x == y ? a.offset < b.offset : x > y
        }.prefix(6).map(\.element)
        async let news = Self.news(teams: Array(teams.prefix(6)), leagues: onlyMine ? [] : Array(leagues))
        let recent = Date().addingTimeInterval(-3 * 86400)
        let lastGames = teams.compactMap { cards[$0.uid]?.last }.filter { ($0.start ?? .distantPast) > recent }
        async let mine = Self.clips(of: Array(lastGames.prefix(5)))

        let found = await news
        let board1 = taste.sorted((board.today + board.yesterday).filter { !$0.clips.isEmpty })
        let followed = board1.filter { taste.follows($0) != nil }, others = onlyMine ? [] : board1.filter { taste.follows($0) == nil }
        // One sport's full slate must not bury the rest, so leagues take turns.
        let rest = Self.takingTurns(others.flatMap(\.clips) + found.clips, by: \.league)
        let all = followed.flatMap(\.clips) + (await mine) + rest.filter { !$0.isTalk } + rest.filter(\.isTalk)
        guard !Task.isCancelled else { return }
        var seen = Set<String>(), titles = Set<String>()
        clips = Array(all.filter { seen.insert($0.id).inserted && titles.insert($0.headline).inserted }.prefix(30))
        articles = found.articles
        loadedFor = key
        loadedAt = Date()
    }

    /// Which live games the viewer's own channels should be showing, and the sports channels they have.
    func refreshChannels() async {
        let finder = SportsWatchFinder.shared
        hasChannels = await finder.hasChannels()
        guard hasChannels == true else { watchable = []; channels = []; return }
        let soon = Date().addingTimeInterval(30 * 60)
        let games = SportsTaste.current.sorted(SportsBoardStore.shared.today.filter { $0.isLive || ($0.state == .pre && $0.timeSet && ($0.start ?? .distantFuture) < soon) })
        var found: [SportsWatchable] = []
        for game in games.prefix(40) {
            guard !Task.isCancelled else { return }
            if let best = await finder.channelMatches(for: game, limit: 1).first, best.tier != .possible { found.append(SportsWatchable(game: game, match: best)) }
        }
        watchable = found.filter(\.isCertain) + found.filter { !$0.isCertain }
        channels = await finder.sportsChannels(limit: 40)
    }

    /// Teams on the scoreboard, leagues taking turns so every sport is near the front.
    static func suggestedTeams(_ board: SportsBoardStore) -> [SportsTeam] {
        var seen = Set<String>(), lists: [String: [SportsTeam]] = [:]
        for game in board.today + board.yesterday + board.upcoming.prefix(150) {
            for side in [game.home, game.away] {
                if let team = SportsFavoritesStore.team(from: side, in: game), !team.logo.isEmpty, seen.insert(team.uid).inserted { lists[team.leagueKey, default: []].append(team) }
            }
        }
        let order = SportsFavoritesStore.shared.leagueKeys
        return Array((0..<10).flatMap { i in order.compactMap { key in lists[key].flatMap { i < $0.count ? $0[i] : nil } } }.prefix(40))
    }

    private nonisolated static func takingTurns<T>(_ items: [T], by key: (T) -> String) -> [T] {
        var order: [String] = [], lists: [String: [T]] = [:]
        for item in items {
            if lists[key(item)] == nil { order.append(key(item)) }
            lists[key(item), default: []].append(item)
        }
        let longest = lists.values.map(\.count).max() ?? 0
        return (0..<longest).flatMap { i in order.compactMap { name in lists[name].flatMap { i < $0.count ? $0[i] : nil } } }
    }

    private nonisolated static func clips(of games: [SportsGame]) async -> [SportsClip] {
        await withTaskGroup(of: (Int, [SportsClip]).self) { group in
            for (i, game) in games.enumerated() { group.addTask { (i, await SportsESPNClient.shared.clips(for: game)) } }
            var out: [(Int, [SportsClip])] = []
            for await row in group { out.append(row) }
            return out.sorted { $0.0 < $1.0 }.flatMap { $0.1.prefix(6) }
        }
    }

    private static let betting = ["betting", "best bets", "odds", "picks to", "fantasy", "parlay"]

    private nonisolated static func news(teams: [SportsTeam], leagues: [SportsLeague]) async -> (articles: [SportsArticle], clips: [SportsClip]) {
        typealias Batch = (rank: Int, league: SportsLeague, rows: [SportsArticle])
        let batches = await withTaskGroup(of: Batch?.self) { group in
            for (i, team) in teams.enumerated() {
                guard let league = SportsLeagueCatalog.league(key: team.leagueKey) else { continue }
                group.addTask { (try? await SportsESPNClient.shared.news(league: league, teamID: team.id)).map { (i, league, $0) } }
            }
            for (i, league) in leagues.enumerated() {
                group.addTask { (try? await SportsESPNClient.shared.news(league: league)).map { (100 + i, league, $0) } }
            }
            var out: [Batch] = []
            for await batch in group { if let batch { out.append(batch) } }
            return out.sorted { $0.rank < $1.rank }
        }
        let week = Date().addingTimeInterval(-7 * 86400)
        var seen = Set<String>()
        var stories: [(league: String, article: SportsArticle)] = [], media: [(SportsLeague, SportsArticle)] = []
        for batch in batches {
            for a in batch.rows where (a.published ?? .distantPast) > week && seen.insert(a.id).inserted {
                let words = a.headline.lowercased()
                if betting.contains(where: words.contains) { continue }
                if a.isVideo { media.append((batch.league, a)) } else { stories.append((batch.rank < 100 ? "team\(batch.rank)" : batch.league.tag, a)) }
            }
        }
        let videos = takingTurns(media, by: { $0.0.tag }).prefix(14)
        let clips = await withTaskGroup(of: (Int, SportsClip?).self) { group in
            for (i, item) in videos.enumerated() { group.addTask { (i, await SportsESPNClient.shared.clip(id: item.1.id, league: item.0)) } }
            var out: [(Int, SportsClip)] = []
            for await (i, clip) in group { if let clip { out.append((i, clip)) } }
            return out.sorted { $0.0 < $1.0 }.map(\.1)
        }
        return (Array(takingTurns(stories, by: \.league).map(\.article).prefix(24)), clips)
    }
}

/// The sentence under "Sports": what happened to the viewer's teams and what is next.
enum SportsBriefing {
    static func greeting(_ now: Date = Date()) -> String {
        switch Calendar.current.component(.hour, from: now) {
        case 5..<12: return "Good morning"
        case 12..<18: return "Good afternoon"
        default: return "Good evening"
        }
    }

    /// `spoils` is false when the viewer hides scores.
    static func line(today: [SportsGame], upcoming: [SportsGame], teams: [SportsTeam], spoils: Bool = true, now: Date = Date()) -> String {
        let live = today.filter(\.isLive).count
        let count = live == 0 ? nil : (live == 1 ? "1 game is live" : "\(live) games are live")
        guard !teams.isEmpty else { return count.map { $0 + " right now." } ?? "Pick your teams and this page becomes yours." }
        let taste = SportsTaste(teams: teams, opened: [:])
        var parts: [String] = []
        for game in today where parts.count < 2 {
            guard let team = taste.follows(game) else { continue }
            let other = game.opponent(of: team).name
            switch game.state {
            case .live: parts.append("\(team.name) are playing \(other) right now")
            case .pre: if game.timeSet, let start = game.start { parts.append("\(team.name) play \(other) at \(start.formatted(date: .omitted, time: .shortened))") }
            case .post: if spoils, let r = game.result(for: team) { parts.append("\(team.name) \(r.verb) \(r.opponent.name) \(r.score)") }
            }
        }
        if parts.isEmpty, let game = upcoming.first(where: { taste.follows($0) != nil }), let team = taste.follows(game), let start = game.start {
            let day = Calendar.current.isDateInTomorrow(start) ? "tomorrow" : "on \(start.formatted(.dateTime.weekday(.wide)))"
            if start < now.addingTimeInterval(6 * 86400) { parts.append("\(team.name) play \(game.opponent(of: team).name) \(day)") }
        }
        if parts.count < 2, let count { parts.append(count) }
        return parts.isEmpty ? "None of your teams play today." : parts.joined(separator: ". ") + "."
    }
}

extension URL {
    /// ESPN keeps a second set of crests drawn for dark pages, so navy and black marks stay visible.
    var onDark: URL? {
        guard host()?.hasSuffix("espncdn.com") == true, path().contains("/i/teamlogos/") || path().contains("/i/leaguelogos/soccer/"), path().contains("/500/") else { return nil }
        return URL(string: absoluteString.replacingOccurrences(of: "/500/", with: "/500-dark/"))
    }
}
