import Foundation

struct SportsFightSection: Identifiable, Sendable {
    struct Bout: Identifiable, Sendable { var game: SportsGame; var order: Int; var weight: String; var id: String { game.uid } }
    /// "Main card", "Prelims", "Early prelims"; "Fight card" when the feed doesn't split it.
    var name: String
    var bouts: [Bout]
    var start: Date? { bouts.compactMap(\.game.start).min() }
    var id: String { name }
}

/// A night of fights: the feed lists each bout as a game of its own.
enum SportsFightCards {
    static func isBout(_ game: SportsGame) -> Bool { game.group == "combat" && game.id.contains("|") && !(game.context?.id ?? "").isEmpty }
    private static func key(_ game: SportsGame) -> String { isBout(game) ? "\(game.league)#\(game.context!.id)" : game.uid }

    /// Games in their order, with the bouts of one night together.
    static func grouped(_ games: [SportsGame]) -> [[SportsGame]] {
        var order: [String] = [], byKey: [String: [SportsGame]] = [:]
        for game in games {
            let key = key(game)
            if byKey[key] == nil { order.append(key) }
            byKey[key, default: []].append(game)
        }
        return order.map { byKey[$0]! }
    }

    /// The fight the night is named after ("UFC 335: Oliveira vs. Lopes"), else the last to start.
    static func main(_ bouts: [SportsGame]) -> SportsGame {
        let name = (bouts.first?.context?.name ?? "").lowercased()
        func surname(_ side: SportsSide) -> String { side.name.split(separator: " ").last.map { $0.lowercased() } ?? "" }
        let named = bouts.first { b in [b.home, b.away].allSatisfy { !surname($0).isEmpty && name.contains(surname($0)) } }
        return named ?? bouts.max { $0.startMs < $1.startMs } ?? bouts[0]
    }

    /// One entry a night, for rankings and counts.
    static func collapsed(_ games: [SportsGame]) -> [SportsGame] { grouped(games).map { $0.count > 1 ? main($0) : $0[0] } }

    static func sections(_ bouts: [SportsGame], meta: SportsJSON) -> [SportsFightSection] {
        let info = Dictionary(meta["items"].array.map { ($0["id"].text, $0) }, uniquingKeysWith: { a, _ in a })
        var found: [String: [SportsFightSection.Bout]] = [:]
        for (index, game) in bouts.enumerated() {
            let raw = game.id.split(separator: "|").last.flatMap { info[String($0)] } ?? .null
            let name = raw["cardSegment"]["name"].text.lowercased(), about = raw["cardSegment"]["description"].text.lowercased()
            let section = name == "prelims2" || about.contains("early") ? "Early prelims" : name == "prelims" || about.contains("prelim") ? "Prelims"
                : name == "main" || about.contains("main") ? "Main card" : "Fight card"
            let weight = raw["type"]["text"].textOrNil ?? game.context?.draw ?? ""
            found[section, default: []].append(.init(game: game, order: raw["matchNumber"].looseInt.flatMap { $0 > 0 ? $0 : nil } ?? 100 + bouts.count - index, weight: weight))
        }
        return ["Main card", "Fight card", "Prelims", "Early prelims"].compactMap { name in
            found[name].map { SportsFightSection(name: name, bouts: $0.sorted { $0.order < $1.order }) }
        }
    }
}

extension SportsESPNClient {
    /// Every bout on the same night, split into the parts of the card.
    func fightCard(for game: SportsGame) async throws -> [SportsFightSection] {
        guard let league = game.leagueDef, let event = game.context?.id, SportsFightCards.isBout(game) else { return [] }
        let day = game.start ?? Date()
        var bouts = ((try? await scoreboard(league, dates: SportsDates.stamp(day))) ?? []).filter { $0.context?.id == event }
        if bouts.count < 2 { bouts = try await scoreboard(league, dates: String(SportsDates.stamp(day).prefix(4))).filter { $0.context?.id == event } }
        let slug = league.path.split(separator: "/").last.map(String.init) ?? ""
        let url = "https://sports.core.api.espn.com/v2/sports/mma/leagues/\(slug)/events/\(event)/competitions?limit=40"
        let meta = (try? await HTTP.data(url, ttl: 3600, timeout: 8)).flatMap { try? SportsJSON(data: $0) } ?? .null
        return SportsFightCards.sections(bouts, meta: meta)
    }
}
