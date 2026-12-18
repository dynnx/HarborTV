import Foundation

/// The chips across the top of the My Library room.
enum LibraryRoomSection: Hashable, Identifiable {
    case continueWatching, saved, history, watched
    /// The viewer's own named lists (`CustomListsStore`), one rail each.
    case lists
    /// The viewer's AniList anime and manga lists.
    case aniList
    case myAnimeList, letterboxd
    case traktWatchlist, traktHistory, traktRecommended
    /// The person's own Trakt lists and the ones they like, one rail each.
    case traktLists
    case simklWatchlist, simklWatching
    /// One connected media server, by connection id.
    case server(String)

    var id: String {
        switch self {
        case .continueWatching: return "continue"
        case .saved: return "saved"
        case .lists: return "lists"
        case .aniList: return "anilist"
        case .myAnimeList: return "myanimelist"
        case .letterboxd: return "letterboxd"
        case .history: return "history"
        case .watched: return "watched"
        case .traktWatchlist: return "trakt-watchlist"
        case .traktHistory: return "trakt-history"
        case .traktRecommended: return "trakt-recommended"
        case .traktLists: return "trakt-lists"
        case .simklWatchlist: return "simkl-watchlist"
        case .simklWatching: return "simkl-watching"
        case .server(let id): return "server:\(id)"
        }
    }

    var symbol: String {
        switch self {
        case .continueWatching: return "play.circle"
        case .saved: return "bookmark"
        case .lists, .traktLists: return "list.star"
        case .aniList, .myAnimeList: return "checklist"
        case .letterboxd: return "film.stack"
        case .history: return "clock.arrow.circlepath"
        case .watched: return "checkmark.circle"
        case .traktWatchlist, .simklWatchlist: return "list.bullet"
        case .traktHistory: return "clock"
        case .traktRecommended: return "sparkles"
        case .simklWatching: return "eye"
        case .server: return "server.rack"
        }
    }

    /// Sections whose cards are 16:9 with a line of text under them.
    var isLandscape: Bool { self == .continueWatching }
    /// Sections shown as one rail per day.
    var isGroupedByDay: Bool { self == .history || self == .traktHistory }
    var supportsFilter: Bool {
        switch self {
        case .server, .aniList, .myAnimeList, .letterboxd, .traktLists: return false
        default: return true
        }
    }
    /// Sorting only applies to plain lists; the others have an order of their own (recency).
    var supportsSort: Bool {
        switch self {
        case .saved, .watched, .traktWatchlist, .simklWatchlist, .simklWatching: return true
        default: return false
        }
    }
    var isServer: Bool { if case .server = self { return true } else { return false } }
}

/// Upstream's type filter (All / Movies / Series / Anime).
enum LibraryRoomFilter: String, CaseIterable, Identifiable {
    case all, movies, series, anime

    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: return "All"
        case .movies: return "Movies"
        case .series: return "Series"
        case .anime: return "Anime"
        }
    }

    func accepts(_ item: MediaItem) -> Bool {
        let anime = item.type == .anime || item.isAnimeID
        switch self {
        case .all: return true
        case .movies: return item.type == .movie && !anime
        case .series: return item.type != .movie && !anime
        case .anime: return anime
        }
    }
}

enum LibraryRoomSort: String, CaseIterable, Identifiable {
    case added, title, year, watched

    var id: String { rawValue }
    var title: String {
        switch self {
        case .added: return "Recently added"
        case .title: return "Title"
        case .year: return "Release year"
        case .watched: return "Recently watched"
        }
    }
}

/// One card of the room, whatever list it came from.
struct LibraryRoomEntry: Identifiable, Hashable {
    enum Origin: Hashable {
        case continueWatching, saved, history, watched
        case traktWatchlist, traktHistory, traktRecommended
        case simklWatchlist, simklWatching
        /// A custom list, by list id.
        case customList(String)
        /// A list kept elsewhere that Harbor only reads.
        case outside
    }

    var id: String
    var item: MediaItem
    var origin: Origin
    /// "S2 · E4 — 23 min left"
    var subtitle: String?
    /// 0…1
    var progress: Double?
    var isWatched = false
    var added: Date?
    var watchedAt: Date?
    var season: Int?
    var episode: Int?

    static func episodeCode(season: Int?, episode: Int?) -> String? {
        guard let season, let episode, episode > 0 else { return nil }
        return "S\(season) · E\(episode)"
    }
}

/// What a media server shows on its section of the room.
struct LibraryServerShelf: Hashable {
    var libraries: [MediaServerLibrary]
    var recent: [MediaServerEntry]
    var resume: [MediaServerEntry]
}

extension SettingKey where Value == String {
    /// `LibraryRoomFilter` raw value last chosen in My Library.
    static let libraryRoomFilter = SettingKey("library.room.filter", default: LibraryRoomFilter.all.rawValue)
    /// `LibraryRoomSort` raw value last chosen in My Library.
    static let libraryRoomSort = SettingKey("library.room.sort", default: LibraryRoomSort.added.rawValue)
}

enum LibraryRoomDates {
    /// "Today", "Yesterday", "Monday, 8 December" (with the year once it differs from this one).
    static func dayLabel(_ day: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        if calendar.isDate(day, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(day, inSameDayAs: yesterday) { return "Yesterday" }
        let sameYear = calendar.component(.year, from: day) == calendar.component(.year, from: now)
        return day.formatted(sameYear ? .dateTime.weekday(.wide).day().month(.wide) : .dateTime.weekday(.wide).day().month(.wide).year())
    }

    /// Entries bucketed by the local day they were watched, newest day first; undated entries come last under "Earlier".
    static func groupByDay(_ entries: [LibraryRoomEntry]) -> [(label: String, entries: [LibraryRoomEntry])] {
        let calendar = Calendar.current
        var order: [Date] = []
        var buckets: [Date: [LibraryRoomEntry]] = [:]
        var undated: [LibraryRoomEntry] = []
        for entry in entries {
            guard let at = entry.watchedAt else { undated.append(entry); continue }
            let day = calendar.startOfDay(for: at)
            if buckets[day] == nil { order.append(day) }
            buckets[day, default: []].append(entry)
        }
        var out = order.sorted(by: >).map { (label: dayLabel($0), entries: buckets[$0] ?? []) }
        if !undated.isEmpty { out.append((label: "Earlier", entries: undated)) }
        return out
    }
}
