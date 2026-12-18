import SwiftUI

extension SportsRoutes {
    static var schedule: Route { Route(id: "sports-schedule") { SportsScheduleView().environment(\.steadyRows, true) } }
}

/// Every game of a day in the followed leagues, a week back and two weeks ahead, with filters by sport and state.
struct SportsScheduleView: View {
    enum Show: String, CaseIterable, Identifiable { case all = "All", live = "Live", upcoming = "Upcoming", final = "Final"; var id: String { rawValue } }

    @State private var board = SportsBoardStore.shared
    @State private var favorites = SportsFavoritesStore.shared
    @State private var day = Calendar.current.startOfDay(for: Date())
    @State private var games: [SportsGame]?
    @State private var failed = false
    @State private var sport: String?
    @State private var show = Show.all

    private var isToday: Bool { Calendar.current.isDateInToday(day) }
    private var all: [SportsGame]? { (isToday && board.hasLoaded ? board.today : games).map(favorites.wanted) }
    private var days: [Date] {
        let today = Calendar.current.startOfDay(for: Date())
        return (-7...14).compactMap { Calendar.current.date(byAdding: .day, value: $0, to: today) }
    }

    private func passes(_ game: SportsGame) -> Bool {
        switch show { case .all: true; case .live: game.isLive; case .upcoming: game.state == .pre; case .final: game.state == .post }
    }

    var body: some View {
        let all = all ?? []
        let shown = all.filter { (sport == nil || $0.group == sport) && passes($0) }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
                RoomTitle(title: "Schedule", subtitle: day.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                dayStrip
                filters(all)
                if self.all == nil, !failed {
                    LoadingView(caption: "Loading games").frame(height: 400)
                } else if failed {
                    StatusView(symbol: "wifi.exclamationmark", title: "No answer from the scores service", message: "Check the connection and try again.", actionTitle: "Try again") { Task { await load() } }
                } else if shown.isEmpty {
                    StatusView(symbol: "calendar", title: "No games", message: emptyText)
                } else {
                    ForEach(sections(shown), id: \.league.key) { section in
                        SportsGameRail(title: section.league.name, subtitle: "\(section.games.count) \(section.games.count == 1 ? "game" : "games")", games: section.games)
                    }
                }
            }
            .padding(.top, 50).padding(.bottom, 100)
        }
        .task(id: "\(SportsDates.stamp(day))|\(favorites.leagueKeys.count)") { await load() }
    }

    private var dayStrip: some View {
        ScrollViewReader { strip in
            ScrollView(.horizontal) {
                HStack(spacing: 14) {
                    ForEach(days, id: \.self) { d in
                        Chip(title: Calendar.current.isDateInToday(d) ? "Today" : d.formatted(.dateTime.weekday(.abbreviated).day()), selected: d == day) { day = d }.id(d)
                    }
                }
                .padding(.horizontal, Metrics.gutter).padding(.vertical, 14)
            }
            .scrollClipDisabled().focusSection()
            .onAppear { strip.scrollTo(day, anchor: .center) }
        }
    }

    private func filters(_ all: [SportsGame]) -> some View {
        let playing = Set(all.map(\.group))
        let sports = SportsLeagueCatalog.groups.filter { playing.contains($0.key) || $0.key == sport }
        return ScrollView(.horizontal) {
            HStack(spacing: 14) {
                if Studio.on {
                    StudioSegments(options: Show.allCases.map { ($0, $0.rawValue) }, selection: $show)
                } else {
                    ForEach(Show.allCases) { s in Chip(title: s.rawValue, selected: show == s) { show = s } }
                }
                if sports.count > 1 {
                    Color.clear.frame(width: 20, height: 1)
                    ForEach(sports) { g in Chip(title: g.name, symbol: Studio.on ? nil : g.symbol, selected: sport == g.key) { sport = sport == g.key ? nil : g.key } }
                }
            }
            .padding(.horizontal, Metrics.gutter).padding(.vertical, 14)
        }
        .scrollClipDisabled().focusSection()
    }

    private var emptyText: String {
        if favorites.leagues.isEmpty { return "Choose some leagues to follow." }
        if show != .all || sport != nil { return "Nothing here with these filters. Try another day or show all." }
        return favorites.showsOnlyMine ? "None of your teams play on this day." : "Nothing in your leagues on this day."
    }

    private func sections(_ games: [SportsGame]) -> [(league: SportsLeague, games: [SportsGame])] {
        let byLeague = Dictionary(grouping: games, by: \.league)
        return favorites.leagues.compactMap { l in byLeague[l.tag].map { (l, $0) } }.enumerated().sorted { a, b in
            let x = a.element.1.contains(where: \.isLive), y = b.element.1.contains(where: \.isLive)
            return x == y ? a.offset < b.offset : x
        }.map(\.element)
    }

    private func load() async {
        failed = false
        if isToday { await board.refresh(force: false); failed = board.failure != nil && board.today.isEmpty; return }
        games = nil
        let leagues = favorites.leagues
        let slice = await SportsESPNClient.shared.board(leagues, dates: SportsDates.stamp(day), force: false)
        guard !Task.isCancelled else { return }
        if !leagues.isEmpty, slice.failedLeagues.count == leagues.count { failed = true; return }
        games = slice.games.filter { game in
            guard game.group == "tennis" || game.group == "combat", let start = game.start else { return true }
            return Calendar.current.isDate(start, inSameDayAs: day)
        }
    }
}
