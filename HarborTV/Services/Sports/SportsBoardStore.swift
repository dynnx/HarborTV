import Foundation
import Observation

/// The Sports room's scoreboard for the active profile's followed leagues: today (refreshed on upstream's live cadence),
/// yesterday's results and the coming fixtures. Holds only what the feeds returned.
@MainActor
@Observable
final class SportsBoardStore {
    static let shared = SportsBoardStore()

    /// Upstream refreshes the live board every 60 s, the upcoming board every 15 min and an open live match every 30 s.
    static let liveInterval: Duration = .seconds(60)
    static let idleInterval: Duration = .seconds(300)
    static let upcomingInterval: TimeInterval = 15 * 60
    static let matchInterval: Duration = .seconds(30)
    static let esportsInterval: Duration = .seconds(90)
    private static let upcomingDays = 14

    private(set) var today: [SportsGame] = []
    private(set) var yesterday: [SportsGame] = []
    private(set) var upcoming: [SportsGame] = []
    private(set) var isLoading = false
    /// True once today's board has answered at least once for the current league list.
    private(set) var hasLoaded = false
    /// Set when no league answered at all.
    private(set) var failure: String?
    /// Leagues whose feed did not answer on the last refresh.
    private(set) var failedLeagues: [String] = []
    private(set) var updatedAt: Date?

    private(set) var esports: [SportsEsportsTitle: SportsEsportsFeed] = [:]
    private(set) var esportsFailed: Set<SportsEsportsTitle> = []
    private(set) var esportsLoaded = false

    @ObservationIgnored private var loadedKeys: [String] = []
    @ObservationIgnored private var loadedDay = ""
    @ObservationIgnored private var sideLoadedAt: Date?
    @ObservationIgnored private var generation = 0

    private init() {
        NotificationCenter.default.addObserver(forName: .harborProfileChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.reset() }
        }
    }

    private func reset() {
        generation += 1
        today = []; yesterday = []; upcoming = []
        hasLoaded = false; failure = nil; failedLeagues = []; updatedAt = nil
        loadedKeys = []; loadedDay = ""; sideLoadedAt = nil
    }

    /// A tennis or fight-card scoreboard lists the whole event whatever day is asked for; keep what belongs to `day`.
    /// Team sports are left as the feed groups them, and live games always stay.
    private static func games(_ games: [SportsGame], on day: Date) -> [SportsGame] {
        games.filter { game in
            guard game.group == "tennis" || game.group == "combat", !game.isLive, let start = game.start else { return true }
            return Calendar.current.isDate(start, inSameDayAs: day)
        }
    }

    // MARK: Derived

    var live: [SportsGame] { today.filter(\.isLive) }
    var liveCount: Int { today.reduce(0) { $0 + ($1.isLive ? 1 : 0) } }
    var all: [SportsGame] { today + upcoming + yesterday }

    func game(uid: String) -> SportsGame? { all.first { $0.uid == uid } }

    // MARK: Loading

    /// Loads today's board, then yesterday's results and the upcoming fixtures. Cheap to call again: each part
    /// refetches only when its cadence has elapsed, the league list changed, or `force` is set.
    func refresh(force: Bool = false) async {
        let leagues = SportsFavoritesStore.shared.leagues
        let keys = leagues.map(\.key)
        let day = SportsDates.stamp(Date())
        if keys != loadedKeys || day != loadedDay {
            if keys != loadedKeys { reset() }
            loadedKeys = keys
            loadedDay = day
            sideLoadedAt = nil
        }
        guard !leagues.isEmpty else {
            today = []; yesterday = []; upcoming = []
            hasLoaded = true; failure = nil; failedLeagues = []
            return
        }
        let token = generation
        isLoading = true
        defer { if token == generation { isLoading = false } }

        let slice = await SportsESPNClient.shared.board(leagues, dates: day, force: force)
        guard token == generation, !Task.isCancelled else { return }
        if slice.failedLeagues.count == leagues.count {
            // Nothing answered: keep what is on screen and say so, rather than blanking or guessing.
            failure = "The scores service did not answer."
        } else {
            failure = nil
            today = Self.games(slice.games, on: Date())
            updatedAt = slice.fetchedAt
        }
        failedLeagues = slice.failedLeagues
        hasLoaded = true

        if force || sideLoadedAt.map({ Date().timeIntervalSince($0) > Self.upcomingInterval }) ?? true {
            await loadSides(leagues, token: token, force: force)
        }
    }

    private func loadSides(_ leagues: [SportsLeague], token: Int, force: Bool) async {
        let calendar = Calendar.current
        let now = Date()
        let startOfToday = calendar.startOfDay(for: now)
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: startOfToday),
              let previous = calendar.date(byAdding: .day, value: -1, to: startOfToday),
              let horizon = calendar.date(byAdding: .day, value: Self.upcomingDays, to: tomorrow) else { return }

        let results = await SportsESPNClient.shared.board(leagues, dates: SportsDates.stamp(previous), force: force)
        guard token == generation, !Task.isCancelled else { return }
        if results.failedLeagues.count < leagues.count {
            let shown = Set(today.map(\.uid))
            yesterday = Self.games(results.games, on: previous).filter { $0.state == .post && !shown.contains($0.uid) }
        }

        // Sparse calendars (fight cards, race weekends, tournaments) are read a season at a time; everything else by month.
        let year = String(calendar.component(.year, from: now))
        let months = Array(Set([SportsDates.monthStamp(tomorrow), SportsDates.monthStamp(horizon)])).sorted()
        var found: [SportsGame] = []
        var answered = false
        let calendarLeagues = leagues.filter { SportsLeagueCatalog.calendarGroups.contains($0.group) }
        let monthlyLeagues = leagues.filter { !SportsLeagueCatalog.calendarGroups.contains($0.group) }
        var batches: [(leagues: [SportsLeague], dates: String)] = months.map { (monthlyLeagues, $0) }
        batches.append((calendarLeagues, year))
        for batch in batches where !batch.leagues.isEmpty {
            let slice = await SportsESPNClient.shared.board(batch.leagues, dates: batch.dates, force: force)
            guard token == generation, !Task.isCancelled else { return }
            if slice.failedLeagues.count < batch.leagues.count { answered = true }
            found.append(contentsOf: slice.games)
        }
        if answered {
            var seen = Set(today.map(\.uid))
            upcoming = SportsESPNParser.sorted(found.filter { game in
                guard game.state == .pre, let start = game.start, start >= tomorrow, start < horizon else { return false }
                return seen.insert(game.uid).inserted
            })
        }
        sideLoadedAt = Date()
    }

    /// Keeps the board fresh until the calling task is cancelled (the room runs this while it is on screen).
    func autoRefresh() async {
        while !Task.isCancelled {
            await refresh()
            // Upstream's 60 s cadence applies while something is live or about to start; an idle board waits longer.
            let soon = Date().addingTimeInterval(15 * 60)
            let active = today.contains { $0.isLive || ($0.state == .pre && ($0.start.map { $0 <= soon } ?? false)) }
            // Some schedules load slowly on the side; look again soon instead of leaving their leagues empty.
            let late = !failedLeagues.isEmpty ? await SportsScheduleFeeds.shared.isBusy : false
            if late { sideLoadedAt = nil }
            try? await Task.sleep(for: late ? .seconds(12) : active ? Self.liveInterval : Self.idleInterval)
        }
    }

    // MARK: Esports

    var esportsTitles: [SportsEsportsTitle] {
        let enabled = AppSettings.shared[.sportsEsportsTitles]
        return SportsEsportsTitle.allCases.filter { enabled.contains($0.rawValue) }
    }

    var esportsMatches: [SportsEsportsMatch] {
        SportsEsportsClient.current(esportsTitles.flatMap { esports[$0]?.matches ?? [] })
    }

    func refreshEsports() async {
        let titles = esportsTitles
        await withTaskGroup(of: (SportsEsportsTitle, SportsEsportsFeed?).self) { group in
            for title in titles { group.addTask { (title, try? await SportsEsportsClient.feed(title)) } }
            for await (title, feed) in group {
                if let feed {
                    esports[title] = feed
                    esportsFailed.remove(title)
                } else {
                    // A feed that stops answering cannot vouch for "live" any more.
                    if var previous = esports[title] {
                        previous.matches.removeAll { $0.state == .live }
                        esports[title] = previous
                    }
                    esportsFailed.insert(title)
                }
            }
        }
        esportsLoaded = true
    }

    func autoRefreshEsports() async {
        while !Task.isCancelled {
            await refreshEsports()
            try? await Task.sleep(for: Self.esportsInterval)
        }
    }
}
