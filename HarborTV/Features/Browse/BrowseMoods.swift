import Foundation

/// TMDB genre ids by the names upstream uses for its feed.
enum BrowseGenres {
    static let movie: [(name: String, id: Int)] = [
        ("Action", 28), ("Adventure", 12), ("Animation", 16), ("Comedy", 35), ("Crime", 80), ("Documentary", 99),
        ("Drama", 18), ("Family", 10751), ("Fantasy", 14), ("History", 36), ("Horror", 27), ("Music", 10402),
        ("Mystery", 9648), ("Romance", 10749), ("Sci-Fi", 878), ("Thriller", 53), ("War", 10752), ("Western", 37),
    ]
    static let tv: [(name: String, id: Int)] = [
        ("Action & Adventure", 10759), ("Animation", 16), ("Comedy", 35), ("Crime", 80), ("Documentary", 99),
        ("Drama", 18), ("Mystery", 9648), ("Sci-Fi & Fantasy", 10765), ("War", 10768),
    ]
    /// The chips of the Shows room (the language-page list upstream uses for television).
    static let tvChips: [(name: String, id: Int)] = [
        ("Drama", 18), ("Comedy", 35), ("Crime", 80), ("Action & Adventure", 10759), ("Mystery", 9648),
        ("Sci-Fi & Fantasy", 10765), ("Animation", 16), ("Documentary", 99), ("Family", 10751), ("Reality", 10764),
    ]
    static let movieToTV: [Int: Int] = [
        28: 10759, 12: 10759, 878: 10765, 14: 10765, 10752: 10768, 16: 16, 35: 35, 80: 80, 99: 99, 18: 18,
        10751: 10751, 9648: 9648, 37: 37,
    ]
    static let tvToMovie: [Int: Int] = [
        10759: 28, 10765: 878, 10768: 10752, 16: 16, 35: 35, 80: 80, 99: 99, 18: 18, 10751: 10751, 9648: 9648, 37: 37,
    ]
    private static let aliases: [String: Int] = ["Science Fiction": 878, "Action & Adventure": 28, "Sci-Fi & Fantasy": 878]

    static func movieID(_ name: String) -> Int? { movie.first { $0.name == name }?.id ?? aliases[name] }
    static func movieName(_ id: Int) -> String? { movie.first { $0.id == id }?.name }
    static func tvName(_ id: Int) -> String? { TMDBGenreTable.tv[id] }

    /// The name Cinemeta files a TMDB genre under, for keyless genre pages.
    static func cinemetaName(_ id: Int, mediaType: String) -> String? {
        let name = (mediaType == "movie" ? TMDBGenreTable.movie[id] : TMDBGenreTable.tv[id]) ?? TMDBGenreTable.movie[id]
        switch name {
        case "Action & Adventure": return "Action"
        case "Sci-Fi & Fantasy": return "Sci-Fi"
        case "War & Politics": return "War"
        case "Kids": return "Family"
        case "Soap": return "Drama"
        case "Talk": return "Talk-Show"
        case "Reality": return "Reality-TV"
        case "TV Movie": return nil
        default: return name
        }
    }

    static let decades: [(label: String, from: String, to: String)] = [
        ("70s", "1970-01-01", "1979-12-31"), ("80s", "1980-01-01", "1989-12-31"), ("90s", "1990-01-01", "1999-12-31"),
        ("2000s", "2000-01-01", "2009-12-31"), ("2010s", "2010-01-01", "2019-12-31"),
    ]
    static let languages: [(code: String, label: String)] = [
        ("fr", "French Cinema"), ("ja", "Japanese Cinema"), ("ko", "Korean Cinema"), ("es", "Spanish-Language"),
        ("it", "Italian Cinema"), ("de", "German Cinema"), ("sv", "Swedish Cinema"), ("da", "Danish Cinema"),
        ("zh", "Chinese Cinema"), ("hi", "Indian Cinema"), ("pt", "Portuguese-Language"), ("ru", "Russian Cinema"),
    ]
    static let languageCountry: [String: String] = ["ja": "JP", "ko": "KR", "fr": "FR", "it": "IT", "de": "DE", "sv": "SE",
                                                    "da": "DK", "zh": "CN", "hi": "IN", "ru": "RU"]
    static let countryAdjective: [String: String] = [
        "fr": "French", "ja": "Japanese", "ko": "Korean", "es": "Spanish-Language", "it": "Italian", "de": "German",
        "sv": "Swedish", "da": "Danish", "zh": "Chinese", "hi": "Indian", "pt": "Portuguese-Language", "ru": "Russian",
    ]
}

/// The mood rails of the Movies room: a seasonal row when one is in season, then moods that suit the time of
/// day, rotating daily.
enum BrowseMoods {
    struct Mood {
        let id: String
        let title: String
        let parameters: [String: String]
    }

    private static func g(_ names: String...) -> String {
        names.compactMap { BrowseGenres.movieID($0) }.map(String.init).joined(separator: ",")
    }

    private static func mood(_ id: String, _ name: String, genres: String? = nil, rating: String, votes: String, sort: String,
                             extra: [String: String] = [:]) -> Mood {
        var p = ["vote_average.gte": rating, "vote_count.gte": votes, "sort_by": sort == "rating" ? "vote_average.desc" : sort == "votes" ? "vote_count.desc" : "popularity.desc"]
        if let genres { p["with_genres"] = genres }
        for (k, v) in extra { p[k] = v }
        return Mood(id: id, title: name, parameters: p)
    }

    static let pool: [Mood] = [
        mood("comfort", "Comfort Watch", genres: g("Family", "Comedy", "Animation"), rating: "7.2", votes: "1200", sort: "popularity"),
        mood("mind-benders", "Mind Benders", genres: g("Sci-Fi", "Mystery", "Thriller"), rating: "7.4", votes: "1500", sort: "rating"),
        mood("after-dark", "After Dark", genres: g("Horror"), rating: "6.6", votes: "400", sort: "popularity"),
        mood("date-night", "Date Night", genres: g("Romance", "Comedy"), rating: "7.0", votes: "700", sort: "rating"),
        mood("adrenaline", "Adrenaline Rush", genres: g("Action", "Thriller"), rating: "6.9", votes: "1200", sort: "popularity"),
        mood("tearjerker", "Bring the Tissues", genres: g("Drama", "Romance"), rating: "7.6", votes: "1200", sort: "rating"),
        mood("feel-good", "Feel-Good Hits", genres: g("Comedy", "Family"), rating: "7.0", votes: "1000", sort: "popularity"),
        mood("laugh", "Laugh Out Loud", genres: g("Comedy"), rating: "6.8", votes: "1200", sort: "popularity"),
        mood("heist", "Heists & Cons", genres: g("Crime", "Thriller"), rating: "7.0", votes: "800", sort: "rating"),
        mood("space", "Into the Stars", genres: g("Sci-Fi"), rating: "7.0", votes: "1500", sort: "rating"),
        mood("fantasy", "Sword & Sorcery", genres: g("Fantasy", "Adventure"), rating: "7.0", votes: "1200", sort: "popularity"),
        mood("true-crime", "True Crime Files", genres: g("Crime", "Documentary"), rating: "7.2", votes: "150", sort: "rating"),
        mood("slow-burn", "Slow-Burn Dramas", genres: g("Drama"), rating: "7.7", votes: "1500", sort: "rating"),
        mood("neo-noir", "Neo-Noir", genres: g("Crime", "Mystery"), rating: "7.3", votes: "700", sort: "rating"),
        mood("coming-of-age", "Coming of Age", genres: g("Drama", "Comedy"), rating: "7.3", votes: "600", sort: "rating"),
        mood("epic-adventure", "Epic Adventures", genres: g("Adventure", "Action"), rating: "7.2", votes: "1500", sort: "popularity"),
        mood("war-stories", "War Stories", genres: g("War", "Drama"), rating: "7.4", votes: "800", sort: "rating"),
        mood("westerns", "Saddle Up", genres: g("Western"), rating: "7.0", votes: "300", sort: "rating"),
        mood("animation-night", "Animation Night", genres: g("Animation"), rating: "7.4", votes: "800", sort: "rating"),
        mood("musicals", "Turn It Up", genres: g("Music"), rating: "7.0", votes: "200", sort: "rating"),
        mood("history-buff", "History Buff", genres: g("History", "Drama"), rating: "7.4", votes: "600", sort: "rating"),
        mood("mystery-box", "Whodunit", genres: g("Mystery", "Thriller"), rating: "7.2", votes: "800", sort: "rating"),
        mood("visually-stunning", "Eye Candy", genres: g("Adventure", "Fantasy", "Sci-Fi"), rating: "7.3", votes: "2000", sort: "popularity"),
        mood("cult-classics", "Cult Classics", rating: "7.5", votes: "600", sort: "votes", extra: ["primary_release_date.lte": "2005-12-31"]),
    ]

    private enum Bucket: Int {
        case morning, afternoon, evening, late

        init(hour: Int) { self = hour < 11 ? .morning : hour < 17 ? .afternoon : hour < 22 ? .evening : .late }

        var label: String {
            switch self {
            case .morning: return "This Morning"
            case .afternoon: return "This Afternoon"
            case .evening: return "Tonight"
            case .late: return "Late Night"
            }
        }

        var preferred: [String] {
            switch self {
            case .morning: return ["feel-good", "comfort", "laugh", "animation-night", "coming-of-age"]
            case .afternoon: return ["epic-adventure", "fantasy", "space", "westerns", "history-buff"]
            case .evening: return ["date-night", "neo-noir", "heist", "slow-burn", "mystery-box", "visually-stunning"]
            case .late: return ["after-dark", "mind-benders", "true-crime", "adrenaline", "war-stories"]
            }
        }
    }

    /// `month` is 1-based here (upstream's table is 0-based).
    private static func seasonal(month: Int, day: Int, year: Int) -> (mood: Mood, related: String)? {
        switch (month, day) {
        case (12, 27...), (1, ...4):
            return (mood("new-year", "New Year, New Stories", genres: g("Comedy", "Adventure"), rating: "7.0", votes: "1500", sort: "popularity"), "feel-good")
        case (2, ...15):
            return (mood("valentine", "Be My Valentine", genres: g("Romance"), rating: "7.0", votes: "800", sort: "rating"), "date-night")
        case (10, _):
            return (mood("spooky", "Spooky Season", genres: g("Horror"), rating: "6.4", votes: "300", sort: "popularity"), "after-dark")
        case (12, ...26):
            return (mood("holiday", "Holiday Warmth", genres: g("Family", "Comedy"), rating: "6.8", votes: "600", sort: "popularity"), "comfort")
        case (6...8, _):
            return (mood("summer", "Summer Blockbusters", genres: g("Action", "Adventure", "Sci-Fi"), rating: "6.8", votes: "3000", sort: "popularity"), "epic-adventure")
        case (1, 5...), (2, 16...), (3, ...20):
            return (mood("awards", "Awards Contenders", rating: "7.3", votes: "800", sort: "rating",
                         extra: ["primary_release_date.gte": "\(year - 2)-01-01"]), "slow-burn")
        case (9, _), (11, _):
            return (mood("autumn", "Cozy Autumn Nights", genres: g("Drama", "Mystery"), rating: "7.4", votes: "800", sort: "rating"), "slow-burn")
        case (4, _), (5, _), (3, 21...):
            return (mood("spring", "Spring Awakening", genres: g("Comedy", "Adventure", "Family"), rating: "7.0", votes: "800", sort: "popularity"), "feel-good")
        default:
            return nil
        }
    }

    static func pick(now: Date = Date(), count: Int = 6) -> [Mood] {
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour], from: now)
        let bucket = Bucket(hour: parts.hour ?? 20)
        let seed = BrowseSeed.daily(now)
        var out: [Mood] = []
        var used = Set<String>()
        if let season = seasonal(month: parts.month ?? 1, day: parts.day ?? 1, year: parts.year ?? 2026) {
            out.append(Mood(id: "mood-\(season.mood.id)", title: season.mood.title, parameters: season.mood.parameters))
            used.insert(season.mood.id)
            used.insert(season.related)
        }
        let order = BrowseSeed.rotated(bucket.preferred, by: seed) + BrowseSeed.rotated(pool.map(\.id), by: seed + bucket.rawValue * 31)
        for id in order {
            if out.count >= count { break }
            guard used.insert(id).inserted, let mood = pool.first(where: { $0.id == id }) else { continue }
            out.append(Mood(id: "mood-\(id)", title: "\(bucket.label) · \(mood.title)", parameters: mood.parameters))
        }
        return Array(out.prefix(count))
    }
}
