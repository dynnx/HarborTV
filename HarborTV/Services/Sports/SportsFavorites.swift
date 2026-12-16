import Foundation
import Observation

/// What a profile follows in the Sports room.
struct SportsFavorites: Codable, Hashable, Sendable {
    /// True once the viewer has edited the league list; an intentionally empty list must not restore the starter set.
    var personalized = false
    /// Followed league keys, in the viewer's order.
    var leagues: [String] = []
    var teams: [SportsTeam] = []
    /// True once the viewer has said which sports they watch. Optional, like the two below, so older saves still load.
    var chosen: Bool?
    /// Rows switched off on the Sports page (`SportsPageRow` raw values); nil until changed.
    var hiddenRows: [String]?
    var onlyMyTeams: Bool?
    /// Sports with a season calendar but no scoreboard (ice skating, snow). Nil until asked.
    var calendarSports: [String]?
    /// Calendar sports already offered and answered, so each is offered once.
    var calendarAsked: [String]?
}

/// The parts of the Sports page that can be switched off. Your teams always show.
enum SportsPageRow: String, CaseIterable, Identifiable, Sendable {
    #if os(tvOS)
    case watch, esports, events, highlights, live, upcoming, results, channels, news
    #else
    case watch, esports, events, highlights, scores, news
    #endif

    var id: String { rawValue }
    var name: String {
        switch self {
        case .watch: "Watch now"
        case .esports: "Esports"
        case .events: "Big events"
        case .highlights: "Highlights"
        case .news: "News"
        #if os(tvOS)
        case .live: "Live games"
        case .upcoming: "Coming up"
        case .results: "Latest results"
        case .channels: "Your sports channels"
        #else
        case .scores: "Scores by day"
        #endif
        }
    }
    static let hiddenAtFirst = [SportsPageRow.news.rawValue]
}

extension SettingKey where Value == SportsFavorites {
    /// Followed leagues and teams (per profile).
    static let sportsFavorites = SettingKey("sports.favorites", default: SportsFavorites())
}

extension SettingKey where Value == [String: Int] {
    /// Times each league was opened (per profile).
    static let sportsOpened = SettingKey("sports.opened", default: [:])
}

extension SettingKey where Value == [String] {
    /// Esports titles shown in the Sports room (`SportsEsportsTitle` raw values).
    static let sportsEsportsTitles = SettingKey("sports.esportsTitles", default: SportsEsportsTitle.standard.map(\.rawValue))
}

/// Followed leagues and teams for the active profile.
@MainActor
@Observable
final class SportsFavoritesStore {
    static let shared = SportsFavoritesStore()

    private(set) var favorites: SportsFavorites

    private init() {
        favorites = AppSettings.shared[.sportsFavorites]
        opened = AppSettings.shared[.sportsOpened]
        NotificationCenter.default.addObserver(forName: .harborProfileChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.favorites = AppSettings.shared[.sportsFavorites]
                self?.opened = AppSettings.shared[.sportsOpened]
            }
        }
    }

    private func save() { AppSettings.shared[.sportsFavorites] = favorites }

    /// The leagues on the board: the saved list, or upstream's starter set until the viewer edits it.
    var leagueKeys: [String] {
        let saved = favorites.leagues.isEmpty && !favorites.personalized ? SportsLeagueCatalog.defaultLeagueKeys : favorites.leagues
        var seen = Set<String>()
        return saved.filter { SportsLeagueCatalog.league(key: $0) != nil && seen.insert($0).inserted }
    }

    var leagues: [SportsLeague] { leagueKeys.compactMap(SportsLeagueCatalog.league(key:)) }
    /// Followed teams. One from a sport that is switched off waits here until the sport comes back.
    var teams: [SportsTeam] { let keys = Set(leagueKeys); return favorites.teams.filter { keys.contains($0.leagueKey) } }

    // MARK: What the page shows

    var needsSetup: Bool { favorites.chosen != true }
    /// Sports the viewer watches.
    var groups: Set<String> { Set(leagues.map(\.group)).union(watchedCalendars.map(\.groupKey)) }
    /// Calendar sports have no leagues, so they are kept on their own. Before any choice they show only with everything else.
    func watches(_ sport: SportsCalendarSport) -> Bool { favorites.calendarSports?.contains(sport.groupKey) ?? !favorites.personalized }
    var watchedCalendars: [SportsCalendarSport] { SportsCalendarSport.allCases.filter(watches) }
    var watchesSkating: Bool { watches(.ice) }

    /// Keeps these sports and drops the rest. A sport coming back brings its main leagues and any team followed in it.
    func choose(groups: Set<String>) {
        let current = leagueKeys
        var keys: [String] = []
        for group in SportsLeagueCatalog.populatedGroups.map(\.key) where groups.contains(group) {
            let all = SportsLeagueCatalog.leagues(in: group).map(\.key)
            let kept = current.filter(all.contains), main = (SportsLeagueCatalog.defaultLeagueKeys + SportsLeagueCatalogMore.starters).filter(all.contains)
            keys += kept.isEmpty ? (main.isEmpty ? all : main) : kept
            keys += favorites.teams.map(\.leagueKey).filter { all.contains($0) && !keys.contains($0) }
        }
        favorites.leagues = keys
        favorites.calendarSports = SportsCalendarSport.allCases.map(\.groupKey).filter(groups.contains)
        favorites.calendarAsked = SportsCalendarSport.allCases.map(\.groupKey)
        favorites.personalized = true
        favorites.chosen = true
        save()
    }
    /// Adds or drops one calendar sport and leaves every other choice alone.
    func setWatches(_ sport: SportsCalendarSport, _ on: Bool) {
        var list = Set(favorites.calendarSports ?? (favorites.personalized ? [] : SportsCalendarSport.allCases.map(\.groupKey)))
        if on { list.insert(sport.groupKey) } else { list.remove(sport.groupKey) }
        var asked = Set(favorites.calendarAsked ?? (favorites.calendarSports != nil ? [SportsSkating.groupKey] : []))
        asked.insert(sport.groupKey)
        favorites.calendarSports = list.sorted()
        favorites.calendarAsked = asked.sorted()
        save()
    }
    /// True for someone who picked their sports before this one was offered and hasn't answered about it yet.
    func shouldOffer(_ sport: SportsCalendarSport) -> Bool {
        guard favorites.personalized, !watches(sport) else { return false }
        if let asked = favorites.calendarAsked { return !asked.contains(sport.groupKey) }
        return sport == .ice ? favorites.calendarSports == nil : true
    }
    /// Skips the choice and keeps the starter leagues.
    func showEverything() { favorites.chosen = true; save() }

    func shows(_ row: SportsPageRow) -> Bool { !(favorites.hiddenRows ?? SportsPageRow.hiddenAtFirst).contains(row.rawValue) }
    func set(_ row: SportsPageRow, shown: Bool) {
        var hidden = favorites.hiddenRows ?? SportsPageRow.hiddenAtFirst
        hidden.removeAll { $0 == row.rawValue }
        if !shown { hidden.append(row.rawValue) }
        favorites.hiddenRows = hidden
        save()
    }
    /// Only games with a followed team on the page. Means nothing until a team is followed.
    var onlyMyTeams: Bool {
        get { favorites.onlyMyTeams == true }
        set { favorites.onlyMyTeams = newValue; save() }
    }
    var showsOnlyMine: Bool { onlyMyTeams && !(teams.isEmpty && SportsEsportsStore.shared.teams.isEmpty) }
    func wanted(_ games: [SportsGame]) -> [SportsGame] { showsOnlyMine ? games.filter(involvesFollowedTeam) : games }

    func follows(league key: String) -> Bool { leagueKeys.contains(key) }
    func follows(teamID: String, leagueKey: String) -> Bool {
        teams.contains { $0.id == teamID && $0.leagueKey == leagueKey }
    }

    func toggle(league key: String) {
        var keys = leagueKeys
        if let index = keys.firstIndex(of: key) { keys.remove(at: index) } else { keys.append(key) }
        favorites.leagues = keys
        favorites.personalized = true
        save()
    }

    func toggle(team: SportsTeam) {
        if follows(teamID: team.id, leagueKey: team.leagueKey) {
            favorites.teams.removeAll { $0.uid == team.uid }
        } else {
            favorites.teams.removeAll { $0.uid == team.uid }
            favorites.teams.append(team)
            // Following a team implies seeing its league.
            if !follows(league: team.leagueKey) {
                favorites.leagues = leagueKeys + [team.leagueKey]
                favorites.personalized = true
            }
        }
        save()
    }

    /// Changes that came from a linked iPhone.
    func adopt(_ change: (inout SportsFavorites) -> Void) {
        var next = favorites
        change(&next)
        guard next != favorites else { return }
        favorites = next
        save()
    }

    func resetLeagues() {
        favorites.leagues = []
        favorites.personalized = false
        save()
    }

    // MARK: What gets opened

    /// Times a game or page of each league was opened, by league key. Kept on this device; it only orders the home.
    private(set) var opened: [String: Int]

    func noteOpened(leagueKey: String?) {
        guard let leagueKey else { return }
        opened[leagueKey, default: 0] += 1
        // Old habits fade, so a new season's sport can take over.
        if opened[leagueKey]! > 40 { opened = opened.mapValues { $0 / 2 }.filter { $0.value > 0 } }
        AppSettings.shared[.sportsOpened] = opened
    }

    // MARK: Matching games to followed teams

    private static func same(_ side: SportsSide, _ team: SportsTeam) -> Bool {
        if !team.abbr.isEmpty, !side.abbr.isEmpty, side.abbr.uppercased() == team.abbr.uppercased() { return true }
        return !team.name.isEmpty && !side.name.isEmpty && side.name.lowercased() == team.name.lowercased()
    }

    /// The followed team playing in `game`, if any. Ids are compared within the league; names cover feeds that differ.
    func followedTeam(in game: SportsGame) -> SportsTeam? {
        guard !favorites.teams.isEmpty, let leagueKey = game.leagueDef?.key else { return nil }
        return favorites.teams.first { team in
            guard team.leagueKey == leagueKey else { return false }
            if !team.id.isEmpty, team.id == game.home.id || team.id == game.away.id { return true }
            return Self.same(game.home, team) || Self.same(game.away, team)
        }
    }

    func involvesFollowedTeam(_ game: SportsGame) -> Bool { followedTeam(in: game) != nil }

    /// A team as it would be saved from one side of a game.
    static func team(from side: SportsSide, in game: SportsGame) -> SportsTeam? {
        guard let league = game.leagueDef, !side.id.isEmpty, !side.name.isEmpty, !side.isAthlete else { return nil }
        return SportsTeam(id: side.id, leagueKey: league.key, group: league.group, name: side.name, abbr: side.abbr, logo: side.logo)
    }
}
