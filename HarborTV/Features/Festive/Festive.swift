import SwiftUI

// Christmas and Halloween. From 1 December to 6 January snow falls, a sleigh flies past now and then and Home counts
// down to Christmas; in October Home opens the Spooktober page. Each part has its own switch under Appearance, and
// nothing of it shows over the player, Live TV or the manga reader.

extension SettingKey where Value == Bool {
    /// Christmas colours over the viewer's own theme. Off until chosen.
    static let festiveTheme = SettingKey("festive.theme", default: false)
    static let festiveSnow = SettingKey("festive.snow", default: true)
    static let festiveSleigh = SettingKey("festive.sleigh", default: true)
    /// The countdown and the Christmas films on Home.
    static let festiveHome = SettingKey("festive.home", default: true)
    static let spooktoberHome = SettingKey("festive.spooktober", default: true)
}

/// The seasons and whether each part shows today.
enum Festive {
    /// Today, or `HARBOR_DATE=2026-12-24` in debug builds.
    static var today: Date {
        #if DEBUG
        if let text = ProcessInfo.processInfo.environment["HARBOR_DATE"] {
            let format = DateFormatter()
            format.dateFormat = "yyyy-MM-dd"
            if let date = format.date(from: text) { return date }
        }
        #endif
        return Date()
    }

    private static var monthAndDay: (Int, Int) {
        let parts = Calendar(identifier: .gregorian).dateComponents([.month, .day], from: today)
        return (parts.month ?? 1, parts.day ?? 1)
    }

    /// 1 December to 6 January, so the snow outlasts New Year.
    static var isSeason: Bool {
        let (month, day) = monthAndDay
        return month == 12 || (month == 1 && day <= 6)
    }
    static var isSpooktober: Bool { monthAndDay.0 == 10 }

    static var themeOn: Bool { isSeason && AppSettings.shared[.festiveTheme] }
    static var snowOn: Bool { isSeason && AppSettings.shared[.festiveSnow] }
    static var sleighOn: Bool { isSeason && AppSettings.shared[.festiveSleigh] }
    /// Kid profiles get the family shelves of Christmas, and no Spooktober.
    static var homeOn: Bool { isSeason && AppSettings.shared[.festiveHome] }
    static var spooktoberOn: Bool { isSpooktober && !ParentalGate.isActive && AppSettings.shared[.spooktoberHome] }

    /// The countdown's two lines.
    static func greeting(_ today: Date = today) -> (title: String, line: String) {
        let calendar = Calendar(identifier: .gregorian)
        let parts = calendar.dateComponents([.year, .month, .day], from: today)
        let day = parts.day ?? 1
        if parts.month == 1 { return ("Happy New Year", "Christmas is packed away soon. The snow stays until the 6th.") }
        switch day {
        case 24: return ("Santa is on his way tonight", "Leave out the cookies. Something cosy is waiting inside.")
        case 25: return ("Merry Christmas", "Enjoy the day, and pick something good for tonight.")
        case 26...31: return ("Happy holidays", "The best time of year for a film under a blanket.")
        default:
            let left = 25 - day
            return ("\(left) \(left == 1 ? "day" : "days") until Christmas", "Open today's door and find a film for tonight.")
        }
    }
}

/// A season's hand-picked films and series, bundled with the app so they need no key and no addon.
struct SeasonCollection: Decodable {
    struct Row: Decodable, Identifiable {
        struct Entry: Decodable {
            var imdb: String
            var title: String
            var year: Int
            var type: String?

            var item: MediaItem {
                MediaItem(id: imdb, type: type == "series" ? .series : .movie, title: title,
                          poster: URL(string: "https://images.metahub.space/poster/medium/\(imdb)/img"),
                          backdrop: URL(string: "https://images.metahub.space/background/medium/\(imdb)/img"), year: year)
            }
        }
        var id: String
        var title: String
        var items: [Entry]
    }

    var rows: [Row]
    /// The row Home shows.
    var home: [String]
    /// One title per door, then one for each day after Christmas Eve.
    var advent: [String]?
    var afterChristmas: [String]?

    private static let everyone = load("christmas")
    private static let forKids = everyone.keeping(["family", "animated"])
    static var christmas: SeasonCollection { ParentalGate.isActive ? forKids : everyone }
    static let spooktober = load("spooktober")

    private static func load(_ name: String) -> SeasonCollection {
        guard let url = Bundle.main.url(forResource: name, withExtension: "json"), let data = try? Data(contentsOf: url),
              let found = try? JSONDecoder().decode(SeasonCollection.self, from: data) else { return SeasonCollection(rows: [], home: []) }
        return found
    }

    /// Only these shelves, with Home, the doors and the days after Christmas drawn from them too.
    private func keeping(_ ids: Set<String>) -> SeasonCollection {
        let rows = rows.filter { ids.contains($0.id) }
        let known = rows.flatMap(\.items).map(\.imdb)
        var doors = (advent ?? []).filter(known.contains)
        doors += known.filter { !doors.contains($0) }
        return SeasonCollection(rows: rows, home: home.filter(known.contains), advent: advent.map { Array(doors.prefix($0.count)) },
                                afterChristmas: afterChristmas.map { Array(known.suffix($0.count)) })
    }

    func items(_ ids: [String]) -> [MediaItem] {
        let byID = Dictionary(rows.flatMap(\.items).map { ($0.imdb, $0.item) }, uniquingKeysWith: { first, _ in first })
        return ids.compactMap { byID[$0] }
    }

    /// Doors open on a day: one more each December day, all of them from Christmas Eve on.
    static func doorsOpen(_ date: Date) -> Int {
        let parts = Calendar(identifier: .gregorian).dateComponents([.month, .day], from: date)
        return parts.month == 12 ? min(parts.day ?? 0, christmas.advent?.count ?? 0) : 0
    }

    /// Today's door while the calendar runs, then one title for each day after.
    static func pickOfTheDay(_ date: Date) -> MediaItem? {
        let day = Calendar(identifier: .gregorian).component(.day, from: date)
        let open = doorsOpen(date)
        if open > 0, day == open { return christmas.items([christmas.advent?[open - 1] ?? ""]).first }
        guard let after = christmas.afterChristmas, !after.isEmpty else { return nil }
        return christmas.items([after[max(0, day - 25) % after.count]]).first
    }
}
