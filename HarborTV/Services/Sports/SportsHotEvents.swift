import Foundation

/// A game worth the hero, with the editorial reason it was picked.
struct SportsHotEvent: Identifiable, Sendable {
    var game: SportsGame
    var reason: String
    var score: Double
    var id: String { game.uid }
}

/// Ranks live and coming games from schedule metadata alone: stage, event type, followed teams, how soon.
/// No audience or popularity numbers are invented.
enum SportsHotEvents {
    private static let championship = try! NSRegularExpression(
        pattern: "\\b(?:grand final|finals|championship|world cup|super bowl)\\b|(?:^|\\s)final(?:\\s|$)", options: .caseInsensitive)
    private static let numberedUFC = try! NSRegularExpression(pattern: "^UFC\\s+\\d+\\b", options: .caseInsensitive)

    private static func test(_ regex: NSRegularExpression, _ s: String) -> Bool {
        regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    static func rank(_ games: [SportsGame], now: Date = Date(), follows: (SportsGame) -> Bool = { _ in false }) -> [SportsHotEvent] {
        let day: TimeInterval = 86400
        let candidates: [SportsHotEvent] = games.compactMap { game in
            guard let start = game.start, game.state != .post, start < now + 30 * day else { return nil }
            if game.state == .live { guard start > now - day else { return nil } } else { guard start >= now else { return nil } }

            let title = "\(game.context?.name ?? "") \(game.context?.round ?? "") \(game.detail)"
            var reason = "In the spotlight"
            var score = 10.0
            if game.context?.major == true || test(championship, title) {
                reason = "Championship stage"; score += 55
            } else if game.league == "UFC", test(numberedUFC, title.trimmingCharacters(in: .whitespaces)) {
                reason = "Numbered UFC event"; score += 48
            } else if game.league == "F1" {
                reason = "Grand Prix weekend"; score += 42
            } else if game.group == "combat" {
                reason = "Fight night"; score += 30
            } else if ["UCL", "NFL", "NBA"].contains(game.league) {
                score += 20
            }
            if follows(game) {
                score += 18
                if reason == "In the spotlight" { reason = "Your team" }
            }
            if game.state == .live {
                score += 28
                reason = "Live now"
            }
            let days = max(0, start.timeIntervalSince(now) / day)
            score += max(0, 14 - days)
            return SportsHotEvent(game: game, reason: reason, score: score)
        }
        .sorted { a, b in
            if a.score != b.score { return a.score > b.score }
            if a.game.startMs != b.game.startMs { return a.game.startMs < b.game.startMs }
            return a.game.id < b.game.id
        }
        // A full slate in one sport must not crowd every other sport out.
        var counts: [String: Int] = [:]
        return candidates.filter { item in
            let group = item.game.group.isEmpty ? "other" : item.game.group
            counts[group, default: 0] += 1
            return counts[group]! <= 6
        }.prefix(24).map { $0 }
    }
}
