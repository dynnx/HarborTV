import Foundation

// Winter sports have no scores feed Harbor may use (the ISU's and FIS's sites forbid automated collection), so their
// seasons are written in here from the published 2026/27 calendars: the ISU's event calendars (isu-skating.com,
// 27 April 2026), the FIS World Cup calendars (fis-ski.com) and the IBU's (biathlonworld.com), read in December 2026.
// Next season's calendars replace these lists; nothing here is guessed.

/// A sport followed by its calendar rather than by scores.
enum SportsCalendarSport: String, CaseIterable, Identifiable, Hashable, Sendable {
    case ice = "skating", snow
    var id: String { rawValue }
    /// Its key among the sports picked in "What do you watch?".
    var groupKey: String { rawValue }
    var title: String { self == .ice ? "Ice skating" : "Snow sports" }
    var symbol: String { self == .ice ? "figure.ice.skating" : "figure.skiing.downhill" }
    var blurb: String {
        self == .ice ? "Figure skating, speed skating and short track." : "Alpine skiing, snowboard and biathlon World Cups and World Championships."
    }
    var source: String {
        self == .ice ? "Dates from the ISU's 2026/27 event calendars."
                     : "Dates from the FIS and IBU 2026/27 calendars; races called off for weather are left out, and more can be."
    }
    var nextSeason: String {
        self == .ice ? "The ISU publishes next season's calendar in the spring." : "The FIS and IBU publish next season's calendars in the spring."
    }
    var disciplines: [SportsSkatingDiscipline] { SportsSkatingDiscipline.allCases.filter { $0.sport == self } }
}

enum SportsSkatingDiscipline: String, CaseIterable, Identifiable, Hashable, Sendable {
    case figure, speed, shortTrack, alpine, snowboard, biathlon
    var id: String { rawValue }
    var sport: SportsCalendarSport { [.figure, .speed, .shortTrack].contains(self) ? .ice : .snow }
    var name: String {
        switch self {
        case .figure: "Figure skating"
        case .speed: "Speed skating"
        case .shortTrack: "Short track"
        case .alpine: "Alpine skiing"
        case .snowboard: "Snowboard"
        case .biathlon: "Biathlon"
        }
    }
    var shortName: String {
        switch self {
        case .figure: "Figure"
        case .speed: "Speed"
        case .shortTrack: "Short track"
        case .alpine: "Alpine"
        case .snowboard: "Snowboard"
        case .biathlon: "Biathlon"
        }
    }
    var symbol: String {
        switch self {
        case .figure: "figure.ice.skating"
        case .speed: "stopwatch.fill"
        case .shortTrack: "arrow.triangle.2.circlepath"
        case .alpine: "figure.skiing.downhill"
        case .snowboard: "figure.snowboarding"
        case .biathlon: "figure.skiing.crosscountry"
        }
    }
    /// Ice pink, glacier blue, rink cyan; snow white, sunset orange, spruce lilac.
    var colorHex: String {
        switch self {
        case .figure: "f2a7d0"
        case .speed: "6fb6ff"
        case .shortTrack: "5fe0d6"
        case .alpine: "e8eef7"
        case .snowboard: "ffb36b"
        case .biathlon: "b9a7ff"
        }
    }
}

struct SportsSkatingEvent: Identifiable, Hashable, Sendable {
    var discipline: SportsSkatingDiscipline
    /// "Grand Prix", "World Cup", "Championships".
    var series: String
    var name: String
    var city: String
    /// ISO 3166 alpha-2, for the flag.
    var country: String
    var start: DateComponents
    var end: DateComponents
    var junior = false
    /// Championships and finals.
    var major = false
    /// The races, for snow sports: "Downhill, super-G".
    var detail: String? = nil

    /// "Alpine skiing: Men's World Cup"; figure skating names stand on their own.
    var fullName: String { discipline == .figure ? name : "\(discipline.name): \(name)" }

    var id: String { "skating.\(discipline.rawValue).\(junior ? "j" : "s").\(start.year ?? 0)-\(start.month ?? 0)-\(start.day ?? 0).\(city)" }

    var flag: String {
        country.uppercased().unicodeScalars.compactMap { UnicodeScalar(127397 + $0.value) }.map(String.init).joined()
    }

    /// Days are the host city's; the device calendar is close enough for "on now".
    func startDate(_ calendar: Calendar = .current) -> Date { calendar.date(from: start) ?? .distantFuture }
    func endDate(_ calendar: Calendar = .current) -> Date {
        let last = calendar.date(from: end) ?? .distantFuture
        return calendar.date(byAdding: .day, value: 1, to: last) ?? last
    }

    enum State: Sendable { case upcoming, live, over }
    func state(at now: Date = Date()) -> State {
        if now < startDate() { return .upcoming }
        return now < endDate() ? .live : .over
    }

    /// "Jan 25 – 31" or "Oct 30 – Nov 1".
    var dates: String {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("MMM d")
        let a = startDate(), b = Calendar.current.date(from: end) ?? a
        if start == end { return f.string(from: a) }
        let sameMonth = start.month == end.month
        let day = DateFormatter(); day.setLocalizedDateFormatFromTemplate("d")
        return "\(f.string(from: a)) – \(sameMonth ? day.string(from: b) : f.string(from: b))"
    }
}

enum SportsSkating {
    static let groupKey = SportsCalendarSport.ice.groupKey

    private static func d(_ s: String) -> DateComponents {
        let p = s.split(separator: "-").compactMap { Int($0) }
        return DateComponents(year: p[0], month: p[1], day: p[2])
    }

    private static func e(_ discipline: SportsSkatingDiscipline, _ series: String, _ name: String, _ city: String, _ country: String,
                          _ start: String, _ end: String, junior: Bool = false, major: Bool = false) -> SportsSkatingEvent {
        SportsSkatingEvent(discipline: discipline, series: series, name: name, city: city, country: country, start: d(start), end: d(end), junior: junior, major: major)
    }

    static let events: [SportsSkatingEvent] = [
        // Figure skating, seniors
        e(.figure, "Grand Prix", "Grand Prix de France", "Angers", "FR", "2026-10-23", "2026-10-25"),
        e(.figure, "Grand Prix", "Skate Canada", "Kelowna", "CA", "2026-10-30", "2026-11-01"),
        e(.figure, "Grand Prix", "Cup of China", "Shenzhen", "CN", "2026-11-06", "2026-11-08"),
        e(.figure, "Grand Prix", "Skate America", "Everett", "US", "2026-11-13", "2026-11-15"),
        e(.figure, "Grand Prix", "Finlandia Trophy", "Helsinki", "FI", "2026-11-20", "2026-11-22"),
        e(.figure, "Grand Prix", "NHK Trophy", "Tokyo", "JP", "2026-11-27", "2026-11-29"),
        e(.figure, "Grand Prix", "Grand Prix Final", "Chongqing", "CN", "2026-12-10", "2026-12-13", major: true),
        e(.figure, "Championships", "European Championships", "Lausanne", "CH", "2027-01-25", "2027-01-31", major: true),
        e(.figure, "Championships", "Four Continents Championships", "Astana", "KZ", "2027-02-09", "2027-02-14", major: true),
        e(.figure, "Championships", "World Championships", "Tampere", "FI", "2027-03-15", "2027-03-21", major: true),
        e(.figure, "Team event", "World Team Trophy", "Tokyo", "JP", "2027-04-08", "2027-04-11", major: true),
        // Figure skating, juniors
        e(.figure, "Junior Grand Prix", "Junior Grand Prix", "Xi'an", "CN", "2026-08-19", "2026-08-22", junior: true),
        e(.figure, "Junior Grand Prix", "Junior Grand Prix", "Riga", "LV", "2026-08-26", "2026-08-29", junior: true),
        e(.figure, "Junior Grand Prix", "Junior Grand Prix", "Bangkok", "TH", "2026-09-02", "2026-09-05", junior: true),
        e(.figure, "Junior Grand Prix", "Junior Grand Prix", "Ankara", "TR", "2026-09-16", "2026-09-19", junior: true),
        e(.figure, "Junior Grand Prix", "Junior Grand Prix", "Batumi", "GE", "2026-09-23", "2026-09-26", junior: true),
        e(.figure, "Junior Grand Prix", "Junior Grand Prix", "Ljubljana", "SI", "2026-09-30", "2026-10-03", junior: true),
        e(.figure, "Junior Grand Prix", "Junior Grand Prix", "Gdańsk", "PL", "2026-10-07", "2026-10-10", junior: true),
        e(.figure, "Junior Grand Prix", "Junior Grand Prix Final", "Chongqing", "CN", "2026-12-10", "2026-12-13", junior: true, major: true),
        e(.figure, "Championships", "Junior World Championships", "Sofia", "BG", "2027-02-22", "2027-02-28", junior: true, major: true),
        // Speed skating, seniors
        e(.speed, "World Cup", "World Cup", "Beijing", "CN", "2026-11-13", "2026-11-15"),
        e(.speed, "World Cup", "World Cup", "Obihiro", "JP", "2026-11-20", "2026-11-22"),
        e(.speed, "World Cup", "World Cup", "Heerenveen", "NL", "2026-12-04", "2026-12-06"),
        e(.speed, "World Cup", "World Cup", "Stavanger", "NO", "2026-12-11", "2026-12-13"),
        e(.speed, "Championships", "European Championships", "Heerenveen", "NL", "2027-01-08", "2027-01-10", major: true),
        e(.speed, "World Cup", "World Cup", "Salt Lake City", "US", "2027-01-29", "2027-01-31"),
        e(.speed, "World Cup", "World Cup", "Calgary", "CA", "2027-02-05", "2027-02-07"),
        e(.speed, "Championships", "World Championships", "Beijing", "CN", "2027-02-25", "2027-02-28", major: true),
        // Speed skating, juniors
        e(.speed, "Junior World Cup", "Junior World Cup", "Quebec City", "CA", "2026-11-28", "2026-11-29", junior: true),
        e(.speed, "Junior World Cup", "Junior World Cup", "Quebec City", "CA", "2026-12-05", "2026-12-06", junior: true),
        e(.speed, "Junior World Cup", "Junior World Cup", "Baselga di Piné", "IT", "2027-02-06", "2027-02-07", junior: true),
        e(.speed, "Championships", "Junior World Championships", "Baselga di Piné", "IT", "2027-02-12", "2027-02-14", junior: true, major: true),
        // Short track, seniors
        e(.shortTrack, "World Tour", "World Tour", "Vancouver", "CA", "2026-10-23", "2026-10-25"),
        e(.shortTrack, "World Tour", "World Tour", "Montreal", "CA", "2026-10-30", "2026-11-01"),
        e(.shortTrack, "World Tour", "World Tour", "Seoul", "KR", "2026-11-20", "2026-11-22"),
        e(.shortTrack, "World Tour", "World Tour", "Shanghai", "CN", "2026-11-27", "2026-11-29"),
        e(.shortTrack, "World Tour", "World Tour", "Beijing", "CN", "2026-12-04", "2026-12-06"),
        e(.shortTrack, "Championships", "European Championships", "Dresden", "DE", "2027-01-15", "2027-01-17", major: true),
        e(.shortTrack, "World Tour", "World Tour", "Gdańsk", "PL", "2027-02-05", "2027-02-07"),
        e(.shortTrack, "World Tour", "World Tour", "Tilburg", "NL", "2027-02-12", "2027-02-14"),
        e(.shortTrack, "Championships", "World Championships", "Seoul", "KR", "2027-03-12", "2027-03-14", major: true),
        // Short track, juniors
        e(.shortTrack, "Junior World Cup", "Junior World Cup", "Bormio", "IT", "2026-11-06", "2026-11-08", junior: true),
        e(.shortTrack, "Junior World Cup", "Junior World Cup", "Bormio", "IT", "2026-11-12", "2026-11-14", junior: true),
        e(.shortTrack, "Junior World Cup", "Junior World Cup", "Astana", "KZ", "2027-01-22", "2027-01-24", junior: true),
    ].sorted { $0.startDate() < $1.startDate() }

    private static func snow(_ discipline: SportsSkatingDiscipline, _ start: String, _ end: String, _ city: String, _ country: String,
                             _ gender: String, _ races: String, worlds: Bool = false, finals: Bool = false) -> SportsSkatingEvent {
        let name = worlds ? "World Championships" : finals ? "World Cup Finals" : gender == "men" ? "Men's World Cup" : gender == "women" ? "Women's World Cup" : "World Cup"
        return SportsSkatingEvent(discipline: discipline, series: worlds ? "Championships" : "World Cup", name: name, city: city, country: country,
                                  start: d(start), end: d(end), major: worlds || finals, detail: races)
    }

    /// FIS and IBU World Cups, race days only. Every snowboard and biathlon stop has men's and women's races.
    static let snowEvents: [SportsSkatingEvent] = [
        snow(.alpine, "2026-10-24", "2026-10-24", "Sölden", "AT", "women", "Giant slalom"),
        snow(.alpine, "2026-10-25", "2026-10-25", "Sölden", "AT", "men", "Giant slalom"),
        snow(.alpine, "2026-11-14", "2026-11-14", "Levi", "FI", "women", "Slalom"),
        snow(.alpine, "2026-11-15", "2026-11-15", "Levi", "FI", "men", "Slalom"),
        snow(.alpine, "2026-11-21", "2026-11-21", "Gurgl", "AT", "women", "Slalom"),
        snow(.alpine, "2026-11-22", "2026-11-22", "Gurgl", "AT", "men", "Slalom"),
        snow(.alpine, "2026-11-28", "2026-11-29", "Killington", "US", "women", "Giant slalom, slalom"),
        snow(.alpine, "2026-11-29", "2026-11-29", "Copper Mountain", "US", "men", "Giant slalom"),
        snow(.alpine, "2026-12-04", "2026-12-06", "Beaver Creek", "US", "men", "Downhill, super-G, giant slalom"),
        snow(.alpine, "2026-12-11", "2026-12-13", "Beaver Creek", "US", "women", "Two downhills, super-G"),
        snow(.alpine, "2026-12-12", "2026-12-13", "Val d'Isère", "FR", "men", "Giant slalom, slalom"),
        snow(.alpine, "2026-12-17", "2026-12-19", "Val Gardena", "IT", "men", "Two downhills, super-G"),
        snow(.alpine, "2026-12-18", "2026-12-20", "St. Moritz", "CH", "women", "Two super-Gs, giant slalom"),
        snow(.alpine, "2026-12-20", "2026-12-21", "Alta Badia", "IT", "men", "Giant slalom, slalom"),
        snow(.alpine, "2026-12-22", "2026-12-22", "Courchevel", "FR", "women", "Slalom"),
        snow(.alpine, "2026-12-23", "2026-12-23", "Madonna di Campiglio", "IT", "men", "Slalom"),
        snow(.alpine, "2026-12-28", "2026-12-29", "Bormio", "IT", "men", "Downhill, super-G"),
        snow(.alpine, "2026-12-28", "2026-12-29", "Gosau", "AT", "women", "Giant slalom, slalom"),
        snow(.alpine, "2027-01-02", "2027-01-03", "Kranjska Gora", "SI", "men", "Giant slalom, slalom"),
        snow(.alpine, "2027-01-04", "2027-01-05", "Flachau", "AT", "women", "Giant slalom, slalom"),
        snow(.alpine, "2027-01-09", "2027-01-10", "Val di Fassa", "IT", "women", "Downhill, super-G"),
        snow(.alpine, "2027-01-09", "2027-01-10", "Adelboden", "CH", "men", "Giant slalom, slalom"),
        snow(.alpine, "2027-01-15", "2027-01-17", "Wengen", "CH", "men", "Super-G, downhill, slalom"),
        snow(.alpine, "2027-01-15", "2027-01-17", "Cortina d'Ampezzo", "IT", "women", "Two downhills, super-G"),
        snow(.alpine, "2027-01-19", "2027-01-19", "Kronplatz", "IT", "women", "Giant slalom"),
        snow(.alpine, "2027-01-22", "2027-01-24", "Kitzbühel", "AT", "men", "Super-G, downhill, slalom"),
        snow(.alpine, "2027-01-23", "2027-01-24", "Jasná", "SK", "women", "Giant slalom, slalom"),
        snow(.alpine, "2027-01-26", "2027-01-27", "Schladming", "AT", "men", "Giant slalom, slalom"),
        snow(.alpine, "2027-01-29", "2027-01-30", "Kranjska Gora", "SI", "women", "Giant slalom, slalom"),
        snow(.alpine, "2027-01-30", "2027-01-30", "Chamonix", "FR", "men", "Slalom"),
        snow(.alpine, "2027-02-01", "2027-02-14", "Crans-Montana", "CH", "both", "Every race, men and women", worlds: true),
        snow(.alpine, "2027-02-20", "2027-02-21", "Garmisch-Partenkirchen", "DE", "men", "Downhill, super-G"),
        snow(.alpine, "2027-02-20", "2027-02-21", "Lenzerheide", "CH", "women", "Two super-Gs"),
        snow(.alpine, "2027-02-27", "2027-02-28", "Garmisch-Partenkirchen", "DE", "women", "Two downhills"),
        snow(.alpine, "2027-02-27", "2027-02-28", "Saalbach", "AT", "men", "Downhill, super-G"),
        snow(.alpine, "2027-03-06", "2027-03-07", "Kvitfjell", "NO", "men", "Downhill, super-G"),
        snow(.alpine, "2027-03-06", "2027-03-07", "Soldeu", "AD", "women", "Giant slalom, slalom"),
        snow(.alpine, "2027-03-12", "2027-03-13", "Kvitfjell", "NO", "women", "Downhill, super-G"),
        snow(.alpine, "2027-03-13", "2027-03-14", "Åre", "SE", "men", "Giant slalom, slalom"),
        snow(.alpine, "2027-03-20", "2027-03-25", "Sun Valley", "US", "both", "Downhill, super-G, giant slalom, slalom", finals: true),

        snow(.snowboard, "2026-11-26", "2026-11-28", "Innsbruck", "AT", "both", "Big air"),
        snow(.snowboard, "2026-11-28", "2026-11-29", "Snow Ruyi", "CN", "both", "Parallel giant slalom, team event"),
        snow(.snowboard, "2026-12-03", "2026-12-05", "Beijing", "CN", "both", "Big air"),
        snow(.snowboard, "2026-12-05", "2026-12-06", "Mylin", "CN", "both", "Parallel giant slalom"),
        snow(.snowboard, "2026-12-09", "2026-12-11", "Secret Garden", "CN", "both", "Halfpipe"),
        snow(.snowboard, "2026-12-10", "2026-12-13", "Cervinia", "IT", "both", "Snowboard cross"),
        snow(.snowboard, "2026-12-10", "2026-12-13", "Breckenridge", "US", "both", "Slopestyle"),
        snow(.snowboard, "2026-12-12", "2026-12-12", "Cortina d'Ampezzo", "IT", "both", "Parallel giant slalom"),
        snow(.snowboard, "2026-12-17", "2026-12-17", "Carezza", "IT", "both", "Parallel giant slalom"),
        snow(.snowboard, "2026-12-17", "2026-12-19", "Copper Mountain", "US", "both", "Halfpipe"),
        snow(.snowboard, "2026-12-19", "2026-12-19", "Davos", "CH", "both", "Parallel slalom"),
        snow(.snowboard, "2027-01-07", "2027-01-09", "Kreischberg", "AT", "both", "Big air"),
        snow(.snowboard, "2027-01-09", "2027-01-09", "Scuol", "CH", "both", "Parallel giant slalom"),
        snow(.snowboard, "2027-01-13", "2027-01-16", "Laax", "CH", "both", "Slopestyle, halfpipe"),
        snow(.snowboard, "2027-01-15", "2027-01-17", "Secret Garden", "CN", "both", "Snowboard cross"),
        snow(.snowboard, "2027-01-16", "2027-01-17", "Bansko", "BG", "both", "Parallel giant slalom"),
        snow(.snowboard, "2027-01-20", "2027-01-21", "Tignes", "FR", "both", "Big air"),
        snow(.snowboard, "2027-01-23", "2027-01-23", "Rogla", "SI", "both", "Parallel giant slalom"),
        snow(.snowboard, "2027-01-26", "2027-01-27", "Bad Gastein", "AT", "both", "Parallel slalom, team event"),
        snow(.snowboard, "2027-01-30", "2027-01-30", "Ratschings", "IT", "both", "Parallel slalom"),
        snow(.snowboard, "2027-02-12", "2027-02-14", "Jahorina", "BA", "both", "Snowboard cross"),
        snow(.snowboard, "2027-02-17", "2027-02-18", "Calgary", "CA", "both", "Halfpipe"),
        snow(.snowboard, "2027-02-19", "2027-02-21", "Erzurum", "TR", "both", "Snowboard cross"),
        snow(.snowboard, "2027-02-25", "2027-02-28", "Aspen", "US", "both", "Slopestyle, halfpipe"),
        snow(.snowboard, "2027-02-27", "2027-02-28", "Krynica", "PL", "both", "Parallel giant slalom"),
        snow(.snowboard, "2027-03-06", "2027-03-21", "Montafon", "AT", "both", "Cross, parallel, big air, slopestyle; halfpipe in Kühtai", worlds: true),
        snow(.snowboard, "2027-03-20", "2027-03-21", "Winterberg", "DE", "both", "Parallel slalom, team event"),
        snow(.snowboard, "2027-03-26", "2027-03-28", "Mont-Sainte-Anne", "CA", "both", "Snowboard cross"),
        snow(.snowboard, "2027-04-01", "2027-04-04", "Silvaplana", "CH", "both", "Halfpipe, slopestyle"),

        snow(.biathlon, "2026-11-26", "2026-11-29", "Kontiolahti", "FI", "both", "Individual, mixed relays, sprint"),
        snow(.biathlon, "2026-12-04", "2026-12-06", "Hochfilzen", "AT", "both", "Sprint, pursuit, relay"),
        snow(.biathlon, "2026-12-10", "2026-12-13", "Le Grand-Bornand", "FR", "both", "Sprint, pursuit, mass start"),
        snow(.biathlon, "2027-01-02", "2027-01-03", "Pokljuka", "SI", "both", "Sprint, relay"),
        snow(.biathlon, "2027-01-06", "2027-01-10", "Ruhpolding", "DE", "both", "Relay, sprint, pursuit"),
        snow(.biathlon, "2027-01-14", "2027-01-17", "Antholz-Anterselva", "IT", "both", "Individual, mixed relays, mass start"),
        snow(.biathlon, "2027-01-21", "2027-01-24", "Nové Město na Moravě", "CZ", "both", "Sprint, relay, mass start"),
        snow(.biathlon, "2027-02-10", "2027-02-21", "Otepää", "EE", "both", "Every race, men and women", worlds: true),
        snow(.biathlon, "2027-03-04", "2027-03-07", "Oberhof", "DE", "both", "Sprint, pursuit, relay"),
        snow(.biathlon, "2027-03-11", "2027-03-14", "Östersund", "SE", "both", "Individual, mixed relays, mass start"),
        snow(.biathlon, "2027-03-18", "2027-03-21", "Oslo Holmenkollen", "NO", "both", "Sprint, pursuit, mass start"),
    ].sorted { $0.startDate() < $1.startDate() }

    static func events(_ sport: SportsCalendarSport) -> [SportsSkatingEvent] { sport == .ice ? events : snowEvents }

    static func events(_ sport: SportsCalendarSport, _ discipline: SportsSkatingDiscipline?, juniors: Bool) -> [SportsSkatingEvent] {
        events(sport).filter { (discipline == nil || $0.discipline == discipline) && (juniors || !$0.junior) }
    }

    static func hasJuniors(_ sport: SportsCalendarSport) -> Bool { events(sport).contains(where: \.junior) }

    /// What is on now, else what comes next, seniors first.
    static func spotlight(_ sport: SportsCalendarSport = .ice, at now: Date = Date()) -> [SportsSkatingEvent] {
        let seniors = events(sport).filter { !$0.junior }
        let live = seniors.filter { $0.state(at: now) == .live }
        if !live.isEmpty { return live }
        guard let next = seniors.first(where: { $0.state(at: now) == .upcoming }) else { return [] }
        // Events starting the same weekend share the card.
        return Array(seniors.filter { $0.startDate() == next.startDate() }.prefix(3))
    }
}
