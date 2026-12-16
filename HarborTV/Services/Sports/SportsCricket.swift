import Foundation

/// One partnership in a cricket innings. The feed names the batters but gives no ids, so they stay plain text.
struct SportsPartnership: Hashable, Identifiable, Sendable {
    var innings: Int
    var teamID: String
    var wicket: String
    var runs: String
    var overs: String
    var first: String
    var second: String
    var id: String { "\(innings)|\(wicket)|\(first)|\(second)" }
}

enum SportsCricket {
    /// "205/8" from "205/8 (20 ov, target 224)".
    static func short(_ score: String) -> String {
        score.split(separator: "(").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? score
    }

    private static let batting = (keys: ["runs", "ballsFaced", "fours", "sixes", "dismissal"], labels: ["Runs", "Balls", "4s", "6s", "Out"])
    private static let bowling = (keys: ["overs", "maidens", "conceded", "wickets", "economyRate"], labels: ["Overs", "Mdns", "Runs", "Wkts", "Econ"])

    /// Batting and bowling cards, innings by innings. The match cards may hold only the latest innings; the line-ups keep
    /// the earlier ones. Nobody is listed who the feed doesn't say took part.
    static func tables(_ data: SportsJSON, home: (id: String, players: [SportsMatchPlayer]), away: (id: String, players: [SportsMatchPlayer])) -> [SportsPlayerStatTable] {
        struct Key: Hashable { var team: String; var innings: Int; var bats: Bool }
        var rows: [Key: [SportsPlayerStatTable.Line]] = [:]
        var notes: [Key: String] = [:]
        let players = Dictionary((home.players.map { ($0.id, (home.id, $0)) } + away.players.map { ($0.id, (away.id, $0)) }), uniquingKeysWith: { a, _ in a })
        for card in data["matchcards"].array.prefix(12) {
            let kind = card["headline"].text.lowercased()
            guard kind == "batting" || kind == "bowling", let innings = card["inningsNumber"].looseInt, (1...4).contains(innings) else { continue }
            let fields = kind == "batting" ? batting : bowling
            for entry in card["playerDetails"].array.prefix(30) {
                guard let (team, player) = players[entry["playerID"].text] else { continue }
                let key = Key(team: team, innings: innings, bats: kind == "batting")
                guard !rows[key, default: []].contains(where: { $0.id == player.id }) else { continue }
                rows[key, default: []].append(.init(player: player, values: fields.keys.map { entry[$0].textOrNil ?? "–" }))
                if kind == "batting" { notes[key] = [card["runs"].text, card["total"].text].filter { !$0.isEmpty }.joined(separator: " ") }
            }
        }
        for roster in data["rosters"].array.prefix(4) {
            var late: [Key: [(order: Double, line: SportsPlayerStatTable.Line)]] = [:]
            for entry in roster["roster"].array.prefix(40) {
                guard let (team, player) = players[entry["athlete"]["id"].text] else { continue }
                for line in entry["linescores"].array.prefix(4) {
                    var stats: [String: SportsJSON] = [:]
                    for category in line["statistics"]["categories"].array { for stat in category["stats"].array { stats[stat["name"].text] = stat } }
                    let innings = stats["inningsNumber"]?["value"].looseInt ?? line["period"].looseInt ?? 0
                    guard (1...4).contains(innings) else { continue }
                    for bats in [true, false] {
                        guard stats[bats ? "batted" : "inningsBowled"]?["value"].looseInt == 1 else { continue }
                        let key = Key(team: team, innings: innings, bats: bats)
                        guard !rows[key, default: []].contains(where: { $0.id == player.id }), !late[key, default: []].contains(where: { $0.line.id == player.id }) else { continue }
                        let values = (bats ? batting : bowling).keys.map { name -> String in
                            let stat = stats[name == "dismissal" ? "dismissalCard" : name]
                            return stat?["displayValue"].textOrNil ?? stat?["value"].textOrNil ?? "–"
                        }
                        late[key, default: []].append((stats[bats ? "battingPosition" : "bowlingPosition"]?["value"].looseNumber ?? 100, .init(player: player, values: values)))
                    }
                }
            }
            for (key, lines) in late { rows[key, default: []] += lines.sorted { $0.order < $1.order }.map(\.line) }
        }
        return rows.sorted { a, b in
            a.key.innings != b.key.innings ? a.key.innings < b.key.innings : a.key.bats && !b.key.bats
        }.map { key, lines in
            let fields = key.bats ? batting : bowling
            return SportsPlayerStatTable(teamID: key.team, name: "\(key.bats ? "Batting" : "Bowling"), innings \(key.innings)", labels: fields.labels, descriptions: fields.labels, rows: lines, note: notes[key] ?? "")
        }
    }

    static func partnerships(_ data: SportsJSON, tables: [SportsPlayerStatTable]) -> [SportsPartnership] {
        var seen = Set<String>()
        return data["matchcards"].array.prefix(12).flatMap { card -> [SportsPartnership] in
            guard card["headline"].text.lowercased() == "partnerships", let innings = card["inningsNumber"].looseInt,
                  let team = tables.first(where: { $0.name == "Batting, innings \(innings)" })?.teamID else { return [] }
            return card["playerDetails"].array.prefix(30).compactMap { e in
                let pair = SportsPartnership(innings: innings, teamID: team, wicket: e["partnershipWicketName"].text, runs: e["partnershipRuns"].textOrNil ?? "–",
                                             overs: e["partnershipOvers"].textOrNil ?? "–",
                                             first: "\(e["player1Name"].text) \(e["player1Runs"].text)", second: "\(e["player2Name"].text) \(e["player2Runs"].text)")
                return pair.wicket.isEmpty || e["player1Name"].text.isEmpty || !seen.insert(pair.id).inserted ? nil : pair
            }
        }
    }
}
