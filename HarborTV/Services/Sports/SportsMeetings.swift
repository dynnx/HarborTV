import Foundation

/// How two teams have done against each other this season and the two before.
struct SportsMeetings: Hashable, Sendable {
    var games: [SportsGame] = []
    var homeWins = 0
    var awayWins = 0
    var draws = 0
    var homeScored = 0
    var awayScored = 0

    /// Counted from the side of `game.home` and `game.away`, wherever each meeting was played.
    init(_ schedule: [SportsGame], for game: SportsGame) {
        let pair: Set<String> = [game.home.id, game.away.id]
        var seen = Set<String>()
        games = schedule.filter { $0.state == .post && $0.id != game.id && Set([$0.home.id, $0.away.id]) == pair && Int($0.home.score) != nil && Int($0.away.score) != nil && seen.insert($0.id).inserted }
            .sorted { $0.startMs > $1.startMs }
        for g in games {
            let same = g.home.id == game.home.id
            let mine = same ? g.home : g.away, theirs = same ? g.away : g.home
            let a = Int(mine.score) ?? 0, b = Int(theirs.score) ?? 0
            homeScored += a; awayScored += b
            // A shootout or tie-break winner is flagged even when the score is level.
            if mine.winner != theirs.winner { if mine.winner { homeWins += 1 } else { awayWins += 1 } }
            else if a == b { draws += 1 } else if a > b { homeWins += 1 } else { awayWins += 1 }
        }
    }
}

extension SportsESPNClient {
    nonisolated static func hasMeetings(_ game: SportsGame) -> Bool {
        guard let league = game.leagueDef, !league.isScheduleOnly, !SportsLeagueCatalog.fieldGroups.contains(league.group),
              !["combat", "tennis", "cricket", "rugby"].contains(league.group) else { return false }
        return !game.home.isAthlete && !game.home.id.isEmpty && !game.away.id.isEmpty && Int(game.home.id) ?? 1 > 0
    }

    func meetings(for game: SportsGame) async throws -> SportsMeetings {
        guard let league = game.leagueDef else { return SportsMeetings([], for: game) }
        let url = "\(Self.siteBase)/\(league.path)/teams/\(game.home.id)/schedule"
        @Sendable func read(_ query: String) async throws -> SportsJSON { try SportsJSON(data: try await HTTP.data(url + query, ttl: 900, timeout: 12)) }
        let current = try await read("")
        let year = current["requestedSeason"]["year"].looseInt ?? current["season"]["year"].looseInt ?? Calendar.current.component(.year, from: Date())
        async let last = try? read("?season=\(year - 1)")
        async let before = try? read("?season=\(year - 2)")
        let all = [current, await last, await before].compactMap { $0 }.flatMap { SportsTeamParser.schedule($0, league: league) }
        return SportsMeetings(all, for: game)
    }
}
