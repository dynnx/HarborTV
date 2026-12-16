import Foundation
import Observation

// Figure skating medalists, read from Wikipedia's "2026–27 figure skating season" page (CC BY-SA), whose editors fill
// them in from the ISU's result sheets within hours. Speed skating and short track have no such list, so they show
// dates only.

struct SportsSkatingPodium: Hashable, Sendable {
    struct Place: Hashable, Sendable {
        var name: String
        /// IOC code as Wikipedia writes it ("USA", "JPN"; "AIN" for neutral athletes).
        var nation: String
    }
    /// "Men", "Women", "Pairs", "Ice dance".
    var category: String
    var places: [Place]
}

@MainActor
@Observable
final class SportsSkatingResults {
    static let shared = SportsSkatingResults()

    /// Podiums by `SportsSkatingEvent.id`.
    private(set) var podiums: [String: [SportsSkatingPodium]] = [:]
    private(set) var loadedAt: Date?
    private(set) var failed = false

    static let page = "2026–27_figure_skating_season"
    static var pageURL: URL { URL(string: "https://en.wikipedia.org/wiki/\(page.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? page)")! }

    func load(force: Bool = false) async {
        if !force, let loadedAt, Date().timeIntervalSince(loadedAt) < 1800 { return }
        let query = Self.page.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? Self.page
        guard let url = URL(string: "https://en.wikipedia.org/w/api.php?action=parse&page=\(query)&prop=wikitext&format=json&formatversion=2") else { return }
        var request = URLRequest(url: url, timeoutInterval: 15)
        // Wikipedia asks API clients to say who they are.
        request.setValue("Harbor-iOS/1.1 (https://github.com/dynnx/Harbor-iOS)", forHTTPHeaderField: "User-Agent")
        do {
            let (data, _) = try await URLSession.shared.data(for: request)
            let text = try SportsJSON(data: data)["parse"]["wikitext"].text
            podiums = Self.parse(text)
            loadedAt = Date()
            failed = false
        } catch {
            failed = true
        }
    }

    func podiums(for event: SportsSkatingEvent) -> [SportsSkatingPodium] { podiums[event.id] ?? [] }

    // MARK: Parsing

    nonisolated private static let categories = [("=== Men", "Men"), ("=== Women", "Women"), ("=== Pairs", "Pairs"), ("=== Ice dance", "Ice dance")]

    nonisolated static func parse(_ text: String) -> [String: [SportsSkatingPodium]] {
        guard let start = text.range(of: "== International medalists") else { return [:] }
        let end = text.range(of: "\n== ", range: start.upperBound..<text.endIndex)?.lowerBound ?? text.endIndex
        let section = String(text[start.upperBound..<end])
        var out: [String: [SportsSkatingPodium]] = [:]
        let figure = SportsSkating.events.filter { $0.discipline == .figure }

        // Split into the four categories, in the order they appear.
        var marks: [(String.Index, String)] = []
        for (heading, name) in categories {
            if let r = section.range(of: heading) { marks.append((r.lowerBound, name)) }
        }
        marks.sort { $0.0 < $1.0 }
        for (i, mark) in marks.enumerated() {
            let stop = i + 1 < marks.count ? marks[i + 1].0 : section.endIndex
            let block = section[mark.0..<stop]
            for row in block.components(separatedBy: "\n|-") {
                guard let label = linkLabel(row), let event = match(label, in: figure) else { continue }
                let places = skaters(row)
                guard places.count >= 3 else { continue }
                out[event.id, default: []].append(SportsSkatingPodium(category: mark.1, places: Array(places.prefix(3))))
            }
        }
        return out
    }

    /// The competition's name: the label of the row's first link.
    nonisolated private static func linkLabel(_ row: String) -> String? {
        guard let open = row.range(of: "[["), let close = row.range(of: "]]", range: open.upperBound..<row.endIndex) else { return nil }
        let inner = row[open.upperBound..<close.lowerBound]
        return String(inner.split(separator: "|").last ?? inner)
    }

    /// Each medal cell is `{{FS skater|USA|Ilia Malinin}}` (a couple: `{{FS skater|GEO|One|Two}}`) or
    /// `{{#invoke:flag|icon|JPN}} [[Mao Shimada]]`.
    nonisolated private static func skaters(_ row: String) -> [SportsSkatingPodium.Place] {
        var out: [SportsSkatingPodium.Place] = []
        for line in row.components(separatedBy: "\n") {
            let cell = line.trimmingCharacters(in: .whitespaces)
            guard cell.hasPrefix("|"), !cell.hasPrefix("|-"), !cell.hasPrefix("|}"), !cell.hasPrefix("|+") else { continue }
            if let r = cell.range(of: "{{FS skater|"), let close = cell.range(of: "}}", range: r.upperBound..<cell.endIndex) {
                let parts = cell[r.upperBound..<close.lowerBound].split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
                if parts.count >= 2 { out.append(.init(name: parts.dropFirst().joined(separator: " & "), nation: parts[0])) }
            } else if let r = cell.range(of: "{{#invoke:flag|icon|"), let close = cell.range(of: "}}", range: r.upperBound..<cell.endIndex) {
                let nation = String(cell[r.upperBound..<close.lowerBound]).trimmingCharacters(in: .whitespaces)
                var names: [String] = []
                var rest = cell[close.upperBound...]
                while let open = rest.range(of: "[["), let end = rest.range(of: "]]", range: open.upperBound..<rest.endIndex) {
                    let inner = rest[open.upperBound..<end.lowerBound]
                    names.append(String(inner.split(separator: "|").last ?? inner))
                    rest = rest[end.upperBound...]
                }
                if !names.isEmpty { out.append(.init(name: names.joined(separator: " & "), nation: nation)) }
            }
        }
        return out
    }

    /// Wikipedia's "Skate Canada International" is our "Skate Canada"; "JGP China" is the junior event held in China.
    nonisolated private static func match(_ label: String, in events: [SportsSkatingEvent]) -> SportsSkatingEvent? {
        func words(_ s: String) -> Set<String> {
            Set(s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty && $0 != "isu" && $0 != "figure" && $0 != "skating" })
        }
        if label.hasPrefix("JGP ") {
            let place = label.dropFirst(4).lowercased()
            return events.first { e in
                guard e.junior, e.series == "Junior Grand Prix", e.name == "Junior Grand Prix" else { return false }
                let country = Locale(identifier: "en_US").localizedString(forRegionCode: e.country)?.lowercased() ?? ""
                return country.hasPrefix(place) || place.hasPrefix(country) || (place == "turkey" && e.country == "TR")
            }
        }
        if label.contains("Junior Grand Prix Final") || label == "JGP Final" { return events.first { $0.name == "Junior Grand Prix Final" } }
        let want = words(label)
        return events.first { e in
            guard e.name != "Junior Grand Prix" else { return false }
            let have = words(e.name)
            return (have.isSubset(of: want) || want.isSubset(of: have)) && (e.junior == want.contains("junior"))
        }
    }
}
