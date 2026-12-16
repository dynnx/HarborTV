import Foundation

/// A named place in a line-up, with the player who fills it. Places are fractions of the drawing (0 to 1) as the sport is
/// usually laid out: they show who starts where, never live movement.
struct SportsLineupSpot: Hashable, Identifiable, Sendable {
    var label: String
    var x: Double
    var y: Double
    var player: SportsMatchPlayer?
    var id: String { "\(label)|\(x)|\(y)" }
}

enum SportsLineupSpots {
    /// Sports drawn team by team from the published starters. Places run from the team's own end (y 1) to the middle (y 0).
    static func spots(_ group: String, roster: [SportsMatchPlayer]) -> [SportsLineupSpot] {
        var left = roster.filter { $0.starter && !$0.id.isEmpty && !$0.name.isEmpty }
        func pick(_ positions: String...) -> SportsMatchPlayer? {
            for position in positions {
                if let i = left.firstIndex(where: { $0.position.uppercased() == position }) { return left.remove(at: i) }
            }
            return nil
        }
        /// `depth` and `across` run 0 to 100 over the team's own half.
        func spot(_ label: String, _ depth: Double, _ across: Double, _ player: SportsMatchPlayer?) -> SportsLineupSpot {
            SportsLineupSpot(label: label, x: across / 100, y: 1 - depth / 100, player: player)
        }
        var out: [SportsLineupSpot] = []
        switch group {
        case "hockey":
            out = [spot("G", 12, 50, pick("G", "GK")), spot("LD", 38, 27, pick("LD", "D")), spot("RD", 38, 73, pick("RD", "D")),
                   spot("C", 80, 50, pick("C")), spot("LW", 74, 16, pick("LW", "L", "F")), spot("RW", 74, 84, pick("RW", "R", "F"))]
        case "rugby":
            // The numbers are the positions. Some feeds never flag starters, so 1 to 15 is enough.
            let places: [(Double, Double)] = [(91, 30), (91, 50), (91, 70), (78, 40), (78, 60), (69, 22), (69, 78), (64, 50), (54, 37), (45, 55), (34, 10), (36, 33), (33, 72), (34, 92), (14, 50)]
            out = places.enumerated().map { i, p in spot("\(i + 1)", p.0, p.1, roster.first { $0.jersey == "\(i + 1)" && !$0.position.uppercased().hasPrefix("R") || $0.jersey == "\(i + 1)" && $0.starter }) }
        case "lacrosse":
            out = [spot("G", 12, 50, pick("G", "GK"))]
                + [20.0, 50, 80].map { spot("D", 38, $0, pick("D", "LSM")) } + [20.0, 50, 80].map { spot("M", 64, $0, pick("M", "MF", "SSDM")) } + [20.0, 50, 80].map { spot("A", 88, $0, pick("A", "ATT")) }
        case "basketball":
            left = Array(left.prefix(5))
            let places: [(String, [String], Double, Double)] = [("PG", ["PG", "G"], 76, 50), ("SG", ["SG", "G"], 58, 16), ("SF", ["SF", "F"], 58, 84), ("PF", ["PF", "F"], 32, 74), ("C", ["C"], 26, 34)]
            var found: [SportsMatchPlayer?] = places.map { place in
                for position in place.1 { if let i = left.firstIndex(where: { $0.position.uppercased() == position }) { return left.remove(at: i) } }
                return nil
            }
            // Teams start three guards or two centres; whoever is left takes an open place.
            for i in found.indices where found[i] == nil && !left.isEmpty { found[i] = left.removeFirst() }
            out = zip(places, found).map { spot($1?.position.nilIfEmpty ?? $0.0, $0.2, $0.3, $1) }
        default: return []
        }
        // A drawing with holes says less than the plain list does.
        return out.filter { $0.player != nil }.count * 10 >= out.count * 8 ? out : []
    }

    // MARK: Baseball

    private static let diamond: [(String, Double, Double)] = [("LF", 0.24, 0.42), ("CF", 0.50, 0.30), ("RF", 0.76, 0.42), ("SS", 0.385, 0.575), ("2B", 0.615, 0.575),
                                                              ("3B", 0.285, 0.69), ("1B", 0.715, 0.69), ("P", 0.50, 0.685), ("C", 0.50, 0.90)]

    /// Whoever is in the field now, or the nine who started when the feed doesn't say.
    static func defense(_ roster: [SportsMatchPlayer]) -> [SportsLineupSpot] {
        let current = roster.filter { $0.active == true }
        let pool = current.count >= 8 ? current : roster.filter(\.starter)
        let spots = diamond.map { label, x, y in
            SportsLineupSpot(label: label, x: x, y: y, player: pool.first { $0.position.uppercased() == label || (label == "P" && ["SP", "RP"].contains($0.position.uppercased())) })
        }
        return spots.filter { $0.player != nil }.count >= 7 ? spots : []
    }

    /// The order they bat in, the player now in each place.
    static func batting(_ roster: [SportsMatchPlayer]) -> [SportsMatchPlayer] {
        (1...9).compactMap { place in
            let all = roster.filter { $0.batOrder == place }
            return all.first { $0.active == true } ?? all.first(where: \.starter) ?? all.first
        }
    }

    // MARK: American football

    /// Offence faces up the field, defence down it.
    private static let offense: [String: (Double, Double)] = [
        "lt": (0.26, 0.40), "lg": (0.38, 0.40), "c": (0.50, 0.40), "rg": (0.62, 0.40), "rt": (0.74, 0.40), "te": (0.87, 0.42), "qb": (0.50, 0.60),
        "rb": (0.50, 0.82), "fb": (0.34, 0.74), "wr1": (0.09, 0.34), "wr2": (0.91, 0.24), "wr3": (0.13, 0.56)]
    private static let defense: [String: (Double, Double)] = [
        "lde": (0.22, 0.74), "ldt": (0.41, 0.74), "nt": (0.50, 0.74), "dt": (0.41, 0.74), "rdt": (0.59, 0.74), "rde": (0.78, 0.74), "de": (0.22, 0.74),
        "wlb": (0.22, 0.52), "lilb": (0.40, 0.52), "mlb": (0.50, 0.50), "lb": (0.50, 0.50), "rilb": (0.60, 0.52), "slb": (0.78, 0.52),
        "lcb": (0.08, 0.60), "rcb": (0.92, 0.60), "nb": (0.12, 0.36), "ss": (0.34, 0.24), "fs": (0.66, 0.24)]

    static func depthChart(_ data: SportsJSON, sport: String) -> (offense: [SportsLineupSpot], defense: [SportsLineupSpot], season: Int?) {
        let charts = data["depthchart"].array.map { $0["positions"] }
        func unit(_ chart: SportsJSON?, _ places: [String: (Double, Double)]) -> [SportsLineupSpot] {
            guard let chart else { return [] }
            var keys = chart.keys.filter { places[$0] != nil }
            for spare in ["fb", "nb"] where keys.count > 11 { keys.removeAll { $0 == spare } }
            return keys.prefix(11).sorted().map { key in
                let row = chart[key], athlete = row["athletes"][0], place = places[key]!
                let label = row["position"]["abbreviation"].textOrNil ?? key.uppercased()
                let id = athlete["id"].text
                return SportsLineupSpot(label: label, x: place.0, y: place.1, player: id.isEmpty ? nil : SportsMatchPlayer(
                    id: id, name: athlete["displayName"].text, jersey: athlete["jersey"].text, position: label, image: "https://a.espncdn.com/i/headshots/\(sport)/players/full/\(id).png"))
            }
        }
        return (unit(charts.first { $0["qb"].exists }, offense), unit(charts.first { $0["lcb"].exists || $0["rcb"].exists }, defense), data["season"]["year"].looseInt)
    }
}

extension SportsESPNClient {
    /// The team's current depth chart, kept for an hour.
    func depthChart(teamID: String, league: SportsLeague) async throws -> (offense: [SportsLineupSpot], defense: [SportsLineupSpot], season: Int?) {
        let url = "\(Self.siteBase)/\(league.path)/teams/\(teamID)/depthcharts"
        let data = try SportsJSON(data: try await HTTP.data(url, ttl: 3600, timeout: 10))
        return SportsLineupSpots.depthChart(data, sport: league.path.hasSuffix("/nfl") ? "nfl" : "college-football")
    }
}
