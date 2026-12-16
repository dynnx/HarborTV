import Foundation

/// What a public prediction market makes of a game. Read only: names and percentages, no way to take part.
struct SportsMarketOdds: Hashable, Identifiable, Sendable {
    struct Outcome: Hashable, Sendable { var name: String; var chance: Double }
    var question: String
    var outcomes: [Outcome]
    var id: String { question }

    /// Soccer comes as three yes or no questions. Together they read as one: home, draw, away.
    static func joined(_ markets: [SportsMarketOdds], game: SportsGame) -> [SportsMarketOdds] {
        let parts = markets.compactMap { m -> (Int, Outcome)? in
            guard m.outcomes.map({ $0.name.lowercased() }) == ["yes", "no"] else { return nil }
            let q = " \(plain(m.question)) ", chance = m.outcomes[0].chance
            if q.contains(" draw ") { return (1, Outcome(name: "Draw", chance: chance)) }
            let home = q.contains(" \(plain(game.home.name)) "), away = q.contains(" \(plain(game.away.name)) ")
            guard home != away, q.contains(" win ") else { return nil }
            return home ? (0, Outcome(name: game.home.name, chance: chance)) : (2, Outcome(name: game.away.name, chance: chance))
        }
        guard parts.count == markets.count, Set(parts.map(\.0)).count == parts.count, parts.count > 1 else { return markets }
        return [SportsMarketOdds(question: game.title, outcomes: parts.sorted { $0.0 < $1.0 }.map(\.1))]
    }

    private static func plain(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US"))
            .split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }
    private static func list(_ v: SportsJSON) -> [String] {
        if v.isArray { return v.array.map(\.text) }
        return (v.string?.data(using: .utf8)).flatMap { try? SportsJSON(data: $0) }?.array.map(\.text) ?? []
    }

    /// Only "who wins" markets that name both sides and start when the game does.
    static func parse(_ data: SportsJSON, game: SportsGame) -> [SportsMarketOdds] {
        guard let start = game.start, !game.home.name.isEmpty, !game.away.name.isEmpty else { return [] }
        let home = plain(game.home.name), away = plain(game.away.name)
        var out: [SportsMarketOdds] = []
        for event in data["events"].array {
            for market in event["markets"].array {
                guard !market["closed"].isTrue, market["active"].bool != false, market["sportsMarketType"].text == "moneyline" else { continue }
                let title = " \(plain("\(event["title"].text) \(market["question"].text)")) "
                guard title.contains(" \(home) "), title.contains(" \(away) ") else { continue }
                let when = (market["gameStartTime"].textOrNil ?? event["startTime"].text).replacingOccurrences(of: " ", with: "T").replacingOccurrences(of: "+00$", with: "Z", options: .regularExpression)
                guard let date = SportsDates.parse(when), abs(date.timeIntervalSince(start)) <= 6 * 3600 else { continue }
                let names = list(market["outcomes"]), prices = list(market["outcomePrices"]).compactMap(Double.init)
                guard (2...3).contains(names.count), names.count == prices.count, prices.allSatisfy({ (0...1).contains($0) }), (0.85...1.15).contains(prices.reduce(0, +)) else { continue }
                out.append(SportsMarketOdds(question: market["question"].textOrNil ?? event["title"].text, outcomes: zip(names, prices).map { Outcome(name: $0, chance: $1) }))
                if out.count == 3 { return out }
            }
        }
        return out
    }

    static func load(_ game: SportsGame) async throws -> [SportsMarketOdds] {
        var parts = URLComponents(string: "https://gamma-api.polymarket.com/public-search")!
        parts.queryItems = [.init(name: "q", value: "\(game.home.name) \(game.away.name)"), .init(name: "limit_per_type", value: "5"), .init(name: "events_status", value: "active"),
                            .init(name: "search_tags", value: "false"), .init(name: "search_profiles", value: "false")]
        return joined(parse(try SportsJSON(data: try await HTTP.data(parts.url!.absoluteString, ttl: 60, timeout: 8)), game: game), game: game)
    }
}
