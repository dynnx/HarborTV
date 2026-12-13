import SwiftUI
import Observation

/// Which feed the month grid shows: everything available merged, or one source.
enum CalendarRoomScope: Hashable, Identifiable {
    case all
    case source(CalendarSource)

    var id: String {
        switch self {
        case .all: return "all"
        case .source(let source): return source.rawValue
        }
    }
}

/// Upstream's media pills (All / Movies / TV / Anime).
enum CalendarRoomMedia: String, CaseIterable, Identifiable {
    case all, movies, shows, anime

    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: return "All"
        case .movies: return "Movies"
        case .shows: return "Shows"
        case .anime: return "Anime"
        }
    }

    func accepts(_ entry: CalendarEntry) -> Bool {
        switch self {
        case .all: return true
        case .movies: return entry.item.type == .movie && !entry.isAnime
        case .shows: return entry.item.type != .movie && !entry.isAnime
        case .anime: return entry.isAnime
        }
    }
}

/// One square of the month grid.
struct CalendarRoomCell: Identifiable, Hashable {
    /// "yyyy-MM-dd"
    var id: String
    var dayNumber: Int
    var inMonth: Bool
}

extension SettingKey where Value == Bool {
    /// First column of the calendar grid (upstream `weekStartsMonday`); defaults to the device's region.
    static let calendarWeekStartsMonday = SettingKey("calendar.weekStartsMonday", default: Calendar.current.firstWeekday == 2)
}

/// State of the Calendar room: the month on screen, the entries of every source for it, and the coming week.
@MainActor
@Observable
final class CalendarRoomModel {
    private(set) var year: Int
    /// 1…12
    private(set) var month: Int
    var scope: CalendarRoomScope = .all
    var media: CalendarRoomMedia = .all

    private(set) var bySource: [CalendarSource: [CalendarEntry]] = [:]
    private(set) var loading: Set<CalendarSource> = []
    private(set) var week: [CalendarEntry] = []
    private(set) var weekLoaded = false

    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var weekGeneration = 0
    @ObservationIgnored private var libraryReload: Task<Void, Never>?
    private let calendar = Calendar(identifier: .gregorian)

    init() {
        let now = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: Date())
        year = now.year ?? 2026
        month = now.month ?? 1
    }

    // MARK: Sources

    var hasTMDB: Bool { MetadataService.hasTMDB }
    var hasTrakt: Bool { TraktService.shared.isConnected }
    var hasSimkl: Bool { SimklService.shared.isConnected }

    /// Sources that can return something right now.
    var activeSources: [CalendarSource] {
        var out: [CalendarSource] = []
        if hasTMDB { out.append(.releases) }
        out.append(.library)
        if hasTrakt { out.append(.trakt) }
        out.append(.anticipated)
        if hasSimkl { out.append(.simkl) }
        return out
    }

    /// Sources offered as chips. Releases is always offered so the room can say what a TMDB key adds.
    var chipSources: [CalendarSource] {
        var out: [CalendarSource] = [.releases, .library]
        if hasTrakt { out.append(.trakt) }
        out.append(.anticipated)
        if hasSimkl { out.append(.simkl) }
        return out
    }

    func title(for source: CalendarSource) -> String {
        switch source {
        case .releases: return "Releases"
        case .library: return "My Library"
        case .trakt: return "My Trakt"
        case .anticipated: return "Anticipated"
        case .simkl: return "My Simkl"
        }
    }

    /// The titles the Library source follows: every record that was not removed (bookmarks and titles in progress), as upstream.
    private func libraryTitles() -> [MediaItem] {
        LibraryStore.shared.items
            .filter { !$0.removed && $0.type != "other" && !$0.id.hasPrefix("iptv:") }
            .map(\.mediaItem)
            // The store lists most recently changed first; a stable order keeps CalendarService's cache key steady during playback.
            .sorted { $0.id < $1.id }
    }

    // MARK: Month

    var monthTitle: String {
        let date = calendar.date(from: DateComponents(year: year, month: month, day: 1)) ?? Date()
        return date.formatted(.dateTime.month(.wide).year())
    }

    var todayISO: String { IntegrationDates.dayString(Date()) }

    var isCurrentMonth: Bool {
        let now = calendar.dateComponents([.year, .month], from: Date())
        return now.year == year && now.month == month
    }

    /// How many months the grid is ahead of (or behind) today.
    var monthsFromToday: Int {
        let now = calendar.dateComponents([.year, .month], from: Date())
        return (year - (now.year ?? year)) * 12 + (month - (now.month ?? month))
    }

    var weekdayNames: [String] {
        let names = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
        return AppSettings.shared[.calendarWeekStartsMonday] ? Array(names[1...]) + [names[0]] : names
    }

    /// Whole weeks covering the month, like upstream's 42-cell grid minus weeks that hold no day of the month.
    var cells: [CalendarRoomCell] {
        guard let first = calendar.date(from: DateComponents(year: year, month: month, day: 1)) else { return [] }
        let weekStart = AppSettings.shared[.calendarWeekStartsMonday] ? 2 : 1
        let lead = (calendar.component(.weekday, from: first) - weekStart + 7) % 7
        var out: [CalendarRoomCell] = []
        for index in 0..<42 {
            guard let date = calendar.date(byAdding: .day, value: index - lead, to: first) else { continue }
            let parts = calendar.dateComponents([.year, .month, .day], from: date)
            out.append(CalendarRoomCell(id: String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0),
                                        dayNumber: parts.day ?? 0, inMonth: parts.month == month && parts.year == year))
        }
        while out.count > 7, !out.suffix(7).contains(where: \.inMonth) { out.removeLast(7) }
        return out
    }

    func step(_ delta: Int) {
        var m = month + delta, y = year
        while m < 1 { m += 12; y -= 1 }
        while m > 12 { m -= 12; y += 1 }
        month = m; year = y
        load()
    }

    func goToToday() {
        let now = calendar.dateComponents([.year, .month], from: Date())
        guard now.year != year || now.month != month else { return }
        year = now.year ?? year; month = now.month ?? month
        load()
    }

    // MARK: Entries

    /// Entries of a scope for the month on screen, before the media filter.
    private func entries(in scope: CalendarRoomScope) -> [CalendarEntry] {
        switch scope {
        case .source(let source):
            return bySource[source] ?? []
        case .all:
            var seen = Set<String>()
            var out: [CalendarEntry] = []
            for source in activeSources {
                for entry in bySource[source] ?? [] where seen.insert(entry.id).inserted { out.append(entry) }
            }
            return out.sorted { $0.day != $1.day ? $0.day < $1.day : ($0.airsAt ?? $0.date) < ($1.airsAt ?? $1.date) }
        }
    }

    var visible: [CalendarEntry] { entries(in: scope).filter(media.accepts) }
    var visibleByDay: [String: [CalendarEntry]] { CalendarService.byDay(visible) }

    func count(in scope: CalendarRoomScope) -> Int { entries(in: scope).filter(media.accepts).count }
    func count(of media: CalendarRoomMedia) -> Int { entries(in: scope).filter(media.accepts).count }

    func isLoading(_ scope: CalendarRoomScope) -> Bool {
        switch scope {
        case .all: return !loading.isEmpty
        case .source(let source): return loading.contains(source)
        }
    }

    /// The next seven days, today first, with the media filter applied.
    var visibleWeek: [CalendarEntry] { week.filter(media.accepts) }

    // MARK: Loading

    /// Fetches every available source for the month on screen; each fills in as it arrives.
    func load(keepingEntries: Bool = false) {
        generation += 1
        let token = generation
        let sources = activeSources
        let library = libraryTitles()
        let year = year, month = month
        if !keepingEntries { bySource = [:] }
        loading = Set(sources)
        for source in sources {
            Task { [weak self] in
                let found = await CalendarService.entries(year: year, month: month, source: source, library: library)
                guard let self, self.generation == token else { return }
                self.bySource[source] = found
                self.loading.remove(source)
            }
        }
        if !weekLoaded { loadWeek() }
    }

    func loadWeek() {
        weekGeneration += 1
        let token = weekGeneration
        let sources = activeSources
        let library = libraryTitles()
        let today = calendar.startOfDay(for: Date())
        guard let last = calendar.date(byAdding: .day, value: 6, to: today) else { return }
        let from = IntegrationDates.dayString(today), to = IntegrationDates.dayString(last)
        var months = [calendar.dateComponents([.year, .month], from: today)]
        let end = calendar.dateComponents([.year, .month], from: last)
        if end != months[0] { months.append(end) }
        Task { [weak self] in
            var found: [CalendarEntry] = []
            for parts in months {
                guard let y = parts.year, let m = parts.month else { continue }
                found += await CalendarService.entries(year: y, month: m, sources: sources, library: library)
            }
            guard let self, self.weekGeneration == token else { return }
            self.week = found.filter { $0.day >= from && $0.day <= to }
            self.weekLoaded = true
        }
    }

    /// Library changes arrive in bursts while something plays; wait for them to settle, then refetch the library feed.
    func libraryChanged() {
        libraryReload?.cancel()
        libraryReload = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self else { return }
            self.load(keepingEntries: true)
            self.loadWeek()
        }
    }

    /// Accounts, keys or the profile changed: forget cached months and start over.
    func sourcesChanged() {
        if case .source(let source) = scope, !chipSources.contains(source) { scope = .all }
        Task { [weak self] in
            await CalendarService.clearCache()
            guard let self else { return }
            self.load()
            self.loadWeek()
        }
    }
}
