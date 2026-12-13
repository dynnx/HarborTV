import Foundation
import Observation

/// What a profile follows in the Sports room.
struct SportsFavorites: Codable, Hashable, Sendable {
    /// True once the viewer has edited the league list; an intentionally empty list must not restore the starter set.
    var personalized = false
    /// Followed league keys, in the viewer's order.
    var leagues: [String] = []
    var teams: [SportsTeam] = []
}

extension SettingKey where Value == SportsFavorites {
    /// Followed leagues and teams (per profile).
    static let sportsFavorites = SettingKey("sports.favorites", default: SportsFavorites())
}

extension SettingKey where Value == [String] {
    /// Esports titles shown in the Sports room (`SportsEsportsTitle` raw values).
    static let sportsEsportsTitles = SettingKey("sports.esportsTitles", default: SportsEsportsTitle.allCases.map(\.rawValue))
}

/// Followed leagues and teams for the active profile.
@MainActor
@Observable
final class SportsFavoritesStore {
    static let shared = SportsFavoritesStore()

    private(set) var favorites: SportsFavorites

    private init() {
        favorites = AppSettings.shared[.sportsFavorites]
        NotificationCenter.default.addObserver(forName: .harborProfileChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.favorites = AppSettings.shared[.sportsFavorites] }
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
    var teams: [SportsTeam] { favorites.teams }

    func follows(league key: String) -> Bool { leagueKeys.contains(key) }
    func follows(teamID: String, leagueKey: String) -> Bool {
        favorites.teams.contains { $0.id == teamID && $0.leagueKey == leagueKey }
    }

    func toggle(league key: String) {
        var keys = leagueKeys
        if let index = keys.firstIndex(of: key) { keys.remove(at: index) } else { keys.append(key) }
        favorites.leagues = keys
        favorites.personalized = true
        save()
    }

    func toggle(team: SportsTeam) {
        if let index = favorites.teams.firstIndex(where: { $0.uid == team.uid }) {
            favorites.teams.remove(at: index)
        } else {
            favorites.teams.append(team)
            // Following a team implies seeing its league.
            if !follows(league: team.leagueKey) {
                favorites.leagues = leagueKeys + [team.leagueKey]
                favorites.personalized = true
            }
        }
        save()
    }

    func resetLeagues() {
        favorites.leagues = []
        favorites.personalized = false
        save()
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
