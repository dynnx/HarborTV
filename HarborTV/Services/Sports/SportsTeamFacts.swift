import Foundation

struct SportsTeamStatGroup: Hashable, Identifiable, Sendable {
    var name: String
    var rows: [SportsStatPair]
    var id: String { name }
}

/// The story behind a team, from TheSportsDB. Loaded only when its tab is opened.
struct SportsTeamFacts: Hashable, Sendable {
    struct Page: Hashable, Identifiable, Sendable { var name: String; var symbol: String; var url: URL; var id: String { name } }
    var facts: [SportsStatPair] = []
    var about = ""
    var links: [Page] = []
    var isEmpty: Bool { facts.isEmpty && about.isEmpty && links.isEmpty }

    private static let sports: [String: Set<String>] = [
        "football": ["americanfootball"], "hockey": ["icehockey"], "rugby": ["rugby", "rugbyleague", "rugbyunion"], "aussie": ["australianfootball", "australianrulesfootball"],
        "combat": ["fighting"], "tabletennis": ["tabletennis"]]
    private static func plain(_ s: String) -> String {
        String(s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US")).filter { $0.isLetter || $0.isNumber })
    }

    /// Names repeat across countries and sports, so the sport must agree too, and either the id or the league.
    static func match(_ data: SportsJSON, team: SportsTeam, league: SportsLeague) -> SportsJSON? {
        let hits = data["teams"].array.filter { t in
            guard (sports[league.group] ?? [league.group]).contains(plain(t["strSport"].text)) else { return false }
            let names = [t["strTeam"].text] + t["strTeamAlternate"].text.split(whereSeparator: { ",;|".contains($0) }).map(String.init)
            guard names.contains(where: { plain($0) == plain(team.name) }) else { return false }
            if league.isScheduleOnly { return t["idTeam"].text == team.id }
            if t["idESPN"].text == team.id { return true }
            let wanted = [plain(league.name), plain(league.tag)].filter { !$0.isEmpty }
            return (0..<7).contains { i in
                let name = plain(t["strLeague\(i == 0 ? "" : "\(i + 1)")"].text)
                return wanted.contains { name == $0 || ($0.count > 5 && name.hasSuffix($0)) }
            }
        }
        return hits.count == 1 ? hits[0] : nil
    }

    private static func link(_ raw: String, hosts: [String]? = nil) -> URL? {
        let text = raw.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, let url = URL(string: text.lowercased().hasPrefix("http") ? text.replacingOccurrences(of: "http://", with: "https://") : "https://\(text)"),
              let host = url.host?.lowercased(), host.contains("."), url.user == nil else { return nil }
        guard let hosts else { return url }
        return hosts.contains { host == $0 || host.hasSuffix(".\($0)") } ? url : nil
    }

    init() {}
    init(_ t: SportsJSON, venue: SportsJSON?) {
        func add(_ label: String, _ value: String) { if !value.isEmpty, value != "0" { facts.append(.init(label: label, value: value)) } }
        let year = t["intFormedYear"].looseInt ?? 0
        add("Founded", (1800...Calendar.current.component(.year, from: Date())).contains(year) ? "\(year)" : "")
        add("Country", t["strCountry"].text)
        add("Location", t["strLocation"].text)
        add("Ground", t["strStadium"].text)
        add("Capacity", (venue?["intCapacity"].looseInt ?? t["intStadiumCapacity"].looseInt).flatMap { $0 > 0 ? $0.formatted() : nil } ?? "")
        let other = t["strTeamAlternate"].text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && $0 != t["strTeam"].text }
        add("Also known as", other.prefix(3).joined(separator: ", "))
        add("Nicknames", t["strKeywords"].text.split(separator: ",").prefix(3).map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: ", "))
        add("Plays in", (0..<7).map { t["strLeague\($0 == 0 ? "" : "\($0 + 1)")"].text }.filter { !$0.isEmpty && !$0.hasPrefix("_") }.prefix(4).joined(separator: ", "))
        about = t["strDescriptionEN"].text.replacingOccurrences(of: "\r", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        links = [("Official website", "globe", Self.link(t["strWebsite"].text)), ("Instagram", "camera", Self.link(t["strInstagram"].text, hosts: ["instagram.com"])),
                 ("Facebook", "person.2", Self.link(t["strFacebook"].text, hosts: ["facebook.com"])), ("X", "bubble.left", Self.link(t["strTwitter"].text, hosts: ["twitter.com", "x.com"])),
                 ("YouTube", "play.rectangle", Self.link(t["strYoutube"].text, hosts: ["youtube.com"]))].compactMap { row in row.2.map { Page(name: row.0, symbol: row.1, url: $0) } }
    }

    static func load(_ team: SportsTeam, league: SportsLeague) async throws -> SportsTeamFacts {
        guard let hit = match(try await SportsScheduleFeeds.shared.club(named: team.name), team: team, league: league) else { return SportsTeamFacts() }
        var venue: SportsJSON?
        if let id = hit["idVenue"].textOrNil, id != "0" { venue = (try? await SportsScheduleFeeds.shared.venue(id: id))?["venues"][0] }
        return SportsTeamFacts(hit, venue: venue)
    }
}

extension SportsESPNClient {
    /// Season numbers for a whole team, in the feed's own groups. Empty where the league publishes none.
    func teamStats(teamID: String, league: SportsLeague) async throws -> [SportsTeamStatGroup] {
        guard !league.isScheduleOnly else { return [] }
        let data = try SportsJSON(data: try await HTTP.data("\(Self.siteBase)/\(league.path)/teams/\(teamID)/statistics", ttl: 900, timeout: 10))
        return Self.teamStats(data)
    }

    nonisolated static func teamStats(_ data: SportsJSON) -> [SportsTeamStatGroup] {
        let direct = data["results"]["stats"]["categories"]
        return (direct.exists ? direct : data["statistics"]["categories"]).array.prefix(20).compactMap { category in
            var seen = Set<String>()
            let rows = category["stats"].array.prefix(60).compactMap { stat -> SportsStatPair? in
                let label = stat["displayName"].textOrNil ?? stat["name"].text, value = stat["displayValue"].text
                guard !label.isEmpty, !value.isEmpty, value != "0", value != "0.0", value != "0.000", seen.insert(label).inserted else { return nil }
                return SportsStatPair(label: label, value: value, rank: stat["rankDisplayValue"].text)
            }
            return rows.isEmpty ? nil : SportsTeamStatGroup(name: category["displayName"].textOrNil ?? category["name"].text, rows: rows)
        }
    }
}
