import SwiftUI

// Sports without a scoreboard: the season of ice skating and snow sports, with reminders. Then the parts of the year
// that get a place of their own: Christmas Day, the playoffs, big events and fight nights.

extension SportsSkatingDiscipline {
    var color: Color { SportsRGB(hex: colorHex)?.color ?? .white }
}

extension SportsRoutes {
    static func calendar(_ sport: SportsCalendarSport) -> Route { Route(id: "sports-calendar:\(sport.rawValue)") { SportsCalendarView(sport: sport) } }
    static func podiums(_ event: SportsSkatingEvent) -> Route { Route(id: "sports-podiums:\(event.id)") { SportsPodiumsView(event: event) } }
    static var playoffs: Route { Route(id: "sports-playoffs") { SportsPlayoffsView() } }
    static var events: Route { Route(id: "sports-events") { SportsEventsView() } }
    static func fightCard(_ game: SportsGame) -> Route { Route(id: "sports-fights:\(game.context?.id ?? game.uid)") { SportsFightCardView(game: game) } }
    /// A fight opens its whole night, any other game its match page.
    static func open(_ game: SportsGame) -> Route { SportsFightCards.isBout(game) ? fightCard(game) : match(game) }
}

private struct SportsHeading: View {
    let title: String
    var note: String? = nil
    @Environment(\.theme) private var theme
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.harborRowTitle).foregroundStyle(theme.ink)
            if let note { Text(note).font(.harborCaption).foregroundStyle(theme.inkMuted) }
        }
        .padding(.horizontal, Metrics.gutter)
    }
}

// MARK: - Season calendar

struct SportsCalendarView: View {
    let sport: SportsCalendarSport
    @State private var discipline: SportsSkatingDiscipline?
    @State private var juniors = false
    @State private var results = SportsSkatingResults.shared
    @Environment(\.theme) private var theme

    var body: some View {
        let now = Date()
        let all = SportsSkating.events(sport, discipline, juniors: juniors && SportsSkating.hasJuniors(sport))
        let live = all.filter { $0.state(at: now) == .live }
        let coming = all.filter { $0.state(at: now) == .upcoming }
        let over = Array(all.filter { $0.state(at: now) == .over }.reversed())
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 34) {
                RoomTitle(title: sport.title, subtitle: "\(sport.blurb) Press an event to be reminded on the morning it starts.")
                ScrollView(.horizontal) {
                    HStack(spacing: 14) {
                        Chip(title: "All", selected: discipline == nil) { discipline = nil }
                        ForEach(sport.disciplines) { d in Chip(title: d.shortName, symbol: Studio.on ? nil : d.symbol, selected: discipline == d) { discipline = d } }
                        if SportsSkating.hasJuniors(sport) { Chip(title: "Juniors", symbol: juniors ? "checkmark" : "plus", selected: juniors) { juniors.toggle() } }
                    }
                    .padding(.horizontal, Metrics.gutter).padding(.vertical, 14)
                }
                .scrollClipDisabled().focusSection()
                if !live.isEmpty { section("On now", live) }
                if coming.isEmpty { StatusView(symbol: sport.symbol, title: "Season over", message: "\(sport.nextSeason) It will show up here after an update.") }
                ForEach(months(coming), id: \.title) { section($0.title, $0.events) }
                if !over.isEmpty { section("Earlier this season", over) }
                Text(sport.source).font(.harborTiny).foregroundStyle(Studio.on ? AnyShapeStyle(theme.inkMuted) : AnyShapeStyle(.secondary)).padding(.horizontal, Metrics.gutter)
            }
            .padding(.top, 50).padding(.bottom, 100)
        }
        .task { if sport == .ice { await results.load() } }
    }

    private func section(_ title: String, _ events: [SportsSkatingEvent]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            SportsHeading(title: title)
            SportsRowGroup(lazy: true) {
                ForEach(events) { SportsCalendarRow(event: $0, podiums: SportsSettings.shared.hidesScores ? [] : results.podiums(for: $0)) }
            }
            .padding(.horizontal, Metrics.gutter).focusSection()
        }
    }

    private func months(_ events: [SportsSkatingEvent]) -> [(title: String, events: [SportsSkatingEvent])] {
        var out: [(title: String, events: [SportsSkatingEvent])] = []
        for event in events {
            let title = event.startDate().formatted(.dateTime.month(.wide).year())
            if out.last?.title == title { out[out.count - 1].events.append(event) } else { out.append((title, [event])) }
        }
        return out
    }
}

private struct SportsCalendarRow: View {
    let event: SportsSkatingEvent
    let podiums: [SportsSkatingPodium]
    @State private var alerts = SportsAlerts.shared
    @Environment(\.navigate) private var navigate

    var body: some View {
        let state = event.state(), on = alerts.isSet(event.id)
        let gold = podiums.first?.places.first.map { Studio.on ? "Gold: \($0.name)" : "🥇 \($0.name)" }
        Button {
            if !podiums.isEmpty { navigate(SportsRoutes.podiums(event)) } else if state == .upcoming { alerts.toggle(event) }
        } label: {
            ListRowLabel(symbol: event.discipline.symbol, title: "\(event.major && !Studio.on ? "🏆 " : "")\(event.name)",
                         detail: [event.dates, "\(event.flag) \(event.city)", event.discipline.name, event.junior ? "Juniors" : nil, event.major && Studio.on ? "Major event" : nil, event.detail].compactMap { $0 }.joined(separator: " · "),
                         value: gold ?? (state == .live ? "On now" : state == .over ? nil : on ? "Reminder on" : nil), showsChevron: !podiums.isEmpty)
        }
        .buttonStyle(ListRowButtonStyle())
        .accessibilityHint(state == .upcoming ? (on ? "Removes the reminder" : "Sets a reminder") : "")
    }
}

/// The medals of a finished event.
struct SportsPodiumsView: View {
    let event: SportsSkatingEvent
    @State private var results = SportsSkatingResults.shared
    @Environment(\.theme) private var theme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                RoomTitle(title: event.name, subtitle: "\(event.flag) \(event.city) · \(event.dates)")
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 30), GridItem(.flexible())], spacing: 30) {
                    ForEach(results.podiums(for: event), id: \.category) { podium in
                        SportsFocusBlock {
                            VStack(alignment: .leading, spacing: 14) {
                                Text(podium.category).font(.harborRowTitle).foregroundStyle(theme.ink)
                                ForEach(Array(zip(["🥇", "🥈", "🥉"], podium.places)), id: \.0) { medal, place in
                                    HStack(spacing: 16) {
                                        if Studio.on { Text(medal == "🥇" ? "1" : medal == "🥈" ? "2" : "3").monospacedDigit().foregroundStyle(theme.inkMuted) } else { Text(medal) }
                                        Text(place.name).foregroundStyle(theme.ink).lineLimit(1)
                                        Spacer()
                                        Text(place.nation).foregroundStyle(theme.inkMuted)
                                    }
                                    .font(.harborLabel)
                                }
                            }
                            .padding(.vertical, 10)
                        }
                    }
                }
                .padding(.horizontal, Metrics.gutter).focusSection()
                Text("Results from Wikipedia (CC BY-SA)").font(.harborTiny).foregroundStyle(theme.sportsQuiet).padding(.horizontal, Metrics.gutter)
            }
            .padding(.top, 50).padding(.bottom, 100)
        }
    }
}

/// On the Sports page: what's on now or next, and the way to the calendar.
struct SportsCalendarRail: View {
    let sport: SportsCalendarSport
    @Environment(\.navigate) private var navigate

    var body: some View {
        let now = Date(), spot = SportsSkating.spotlight(sport, at: now)
        VStack(alignment: .leading, spacing: 14) {
            SportsHeading(title: sport.title, note: spot.isEmpty ? "The season is over. \(sport.nextSeason)" : spot[0].state(at: now) == .live ? "On now" : countdown(spot[0], now))
            SportsRowGroup {
                ForEach(spot) { event in
                    Button { navigate(SportsRoutes.calendar(sport)) } label: {
                        ListRowLabel(symbol: event.discipline.symbol, title: event.fullName, detail: "\(event.flag) \(event.city) · \(event.dates)", value: "Calendar", showsChevron: true)
                    }
                    .buttonStyle(ListRowButtonStyle())
                }
                if spot.isEmpty {
                    Button { navigate(SportsRoutes.calendar(sport)) } label: { ListRowLabel(symbol: sport.symbol, title: "See the whole season", showsChevron: true) }.buttonStyle(ListRowButtonStyle())
                }
            }
            .padding(.horizontal, Metrics.gutter).focusSection()
        }
    }

    private func countdown(_ event: SportsSkatingEvent, _ now: Date) -> String {
        let days = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: now), to: event.startDate()).day ?? 0
        return days <= 1 ? "Starts tomorrow" : "Next up, in \(days) days"
    }
}

/// For anyone who picked their sports before this one was here: asks once, adds nothing on its own.
struct SportsCalendarOffer: View {
    let sport: SportsCalendarSport
    @State private var favorites = SportsFavoritesStore.shared
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 40) {
            Image(systemName: sport.symbol).font(.system(size: Studio.on ? 44 : 56)).foregroundStyle(theme.sportsMark)
            VStack(alignment: .leading, spacing: 8) {
                Text("New: \(sport.title.lowercased())").font(.harborRowTitle).foregroundStyle(theme.ink)
                Text("\(sport.blurb) Every event of the season, with reminders.").font(.harborLabel).foregroundStyle(theme.inkMuted)
            }
            Spacer(minLength: 0)
            Button("Add it") { favorites.setWatches(sport, true) }.buttonStyle(HarborButtonStyle(.primary, compact: true))
            Button("No thanks") { favorites.setWatches(sport, false) }.buttonStyle(HarborButtonStyle(.ghost, compact: true))
        }
        .padding(36)
        .background(Studio.on ? theme.surface : theme.surface.opacity(0.8), in: RoundedRectangle(cornerRadius: Studio.on ? Studio.groupRadius : 26, style: .continuous))
        .padding(.horizontal, Metrics.gutter).focusSection()
    }
}

// MARK: - Christmas Day and the playoffs

/// On the Sports page from 1 to 25 December, for anyone who watches basketball or football.
struct SportsChristmasRail: View {
    @State private var games: [SportsGame] = []

    var body: some View {
        // A stack, not a Group: a Group with nothing in it never appears, so its task would never run.
        VStack(spacing: 0) { if !games.isEmpty { SportsGameRail(title: Studio.on ? "Christmas Day games" : "🎄 Christmas Day games", subtitle: note, games: games) } }
            .frame(minHeight: 1)
            .task {
                while !Task.isCancelled {
                    let found = await SportsSpecials.christmasGames()
                    if !found.isEmpty { games = found }
                    try? await Task.sleep(for: .seconds(found.contains(where: \.isLive) ? 30 : 600))
                }
            }
    }

    private var note: String {
        let nba = games.filter { $0.league == "NBA" }.count, nfl = games.filter { $0.league == "NFL" }.count
        return [nba > 0 ? "\(nba) NBA" : nil, nfl > 0 ? "\(nfl) NFL" : nil].compactMap { $0 }.joined(separator: " and ") + " games on the 25th"
    }
}

/// The way into the playoff page, December to mid-February.
struct SportsPlayoffsLink: View {
    @Environment(\.navigate) private var navigate
    var body: some View {
        Button { navigate(SportsRoutes.playoffs) } label: {
            ListRowLabel(symbol: "trophy", title: "Playoff picture", detail: "The NFL race and the College Football Playoff bracket", showsChevron: true)
        }
        .buttonStyle(ListRowButtonStyle()).padding(.horizontal, Metrics.gutter).focusSection()
    }
}

struct SportsPlayoffsView: View {
    @State private var college = false
    @State private var race: [SportsPlayoffConference]?
    @State private var bracket: [SportsBracketRound]?
    @State private var failed = false
    @Environment(\.theme) private var theme
    @Environment(\.navigate) private var navigate

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
                RoomTitle(title: "Playoff picture", subtitle: college ? "Twelve teams. The first round is played at the higher seed's stadium, then the bowls take over."
                          : "Seeds 1 to 7 in each conference make the playoffs; only the 1 seed skips the first round.")
                if Studio.on {
                    StudioSegments(options: [(false, "NFL"), (true, "College")], selection: $college).padding(.horizontal, Metrics.gutter)
                } else {
                    HStack(spacing: 14) {
                        Chip(title: "NFL", selected: !college) { college = false }
                        Chip(title: "College", selected: college) { college = true }
                    }
                    .padding(.horizontal, Metrics.gutter).focusSection()
                }
                if college { bracketView } else { raceView }
            }
            .padding(.top, 50).padding(.bottom, 100)
        }
        .task { await load() }
    }

    private func load() async {
        async let r = try? SportsSpecials.nflRace()
        async let b = try? SportsSpecials.collegePlayoff()
        let (race, bracket) = await (r, b)
        self.race = race ?? self.race ?? []
        self.bracket = bracket ?? self.bracket ?? []
        failed = race == nil && bracket == nil
    }

    @ViewBuilder
    private var raceView: some View {
        if let race {
            if race.isEmpty { empty } else {
                HStack(alignment: .top, spacing: 40) {
                    ForEach(race) { conference in
                        LazyVStack(alignment: .leading, spacing: SportsLook.rowGap(10)) {
                            Text(conference.name).font(.harborRowTitle).foregroundStyle(theme.ink)
                            ForEach(conference.inToday) { row($0) }
                            if !conference.hunting.isEmpty {
                                Text(Studio.on ? "In the hunt" : "IN THE HUNT").font(.harborTiny).tracking(Studio.on ? 0 : 1.5).foregroundStyle(theme.sportsQuiet).padding(.top, 14)
                                ForEach(conference.hunting) { row($0) }
                            }
                        }
                        .focusSection()
                    }
                }
                .padding(.horizontal, Metrics.gutter)
            }
        } else { LoadingView(caption: "Loading the playoff picture").frame(height: 300) }
    }

    private func row(_ team: SportsPlayoffTeam) -> some View {
        let mine = SportsFavoritesStore.shared.follows(teamID: team.id, leagueKey: "NFL")
        return SportsFocusBlock {
            HStack(spacing: 18) {
                Text(team.seed <= 7 ? "\(team.seed)" : "–").font(.harborLabel).fontWeight(.sportsBold).foregroundStyle(team.seed == 1 ? theme.sportsMark : theme.inkMuted).frame(width: 34)
                SportsLogo(url: URL(string: team.logo), name: team.name, size: 48)
                Text(team.name).font(.harborLabel).fontWeight(mine ? .sportsBold : .medium).foregroundStyle(theme.ink).lineLimit(1)
                Spacer(minLength: 8)
                if let clinch = team.clinch { Text(clinch).font(.harborTiny).foregroundStyle(theme.sportsTag).lineLimit(1) }
                Text(team.record).font(.harborLabel).monospacedDigit().foregroundStyle(theme.inkMuted)
            }
        }
    }

    @ViewBuilder
    private var bracketView: some View {
        if let bracket {
            if bracket.isEmpty { empty } else {
                ForEach(bracket) { round in SportsGameRail(title: round.name, games: round.games) }
            }
        } else { LoadingView(caption: "Loading the bracket").frame(height: 300) }
    }

    private var empty: some View {
        StatusView(symbol: failed ? "wifi.exclamationmark" : "trophy", title: failed ? "No answer from the scores service" : "Nothing yet",
                   message: failed ? "Check your connection and try again." : "This fills in once the season reaches the playoffs.",
                   actionTitle: failed ? "Try again" : nil) { Task { await load() } }
    }
}

// MARK: - Big events and fight nights

@MainActor
enum SportsBigEvents {
    static func list() -> [SportsHotEvent] {
        let board = SportsBoardStore.shared, favorites = SportsFavoritesStore.shared
        return SportsHotEvents.rank(SportsFightCards.collapsed(favorites.wanted(board.today + board.upcoming)), follows: favorites.involvesFollowedTeam)
    }
    /// Only what stands out; the rest is on the page behind it.
    static func leading() -> [SportsHotEvent] { Array(list().filter { $0.reason != "In the spotlight" }.prefix(8)) }
}

private struct SportsBigEventCard: View {
    let event: SportsHotEvent
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    var body: some View {
        let game = event.game, tint = SportsTint(game)
        Button { navigate(SportsRoutes.open(game)) } label: {
            VStack(alignment: .leading, spacing: 12) {
                Text(event.reason).font(.harborTiny).fontWeight(Studio.on ? .medium : .bold).foregroundStyle(Studio.on ? theme.inkMuted : .white.opacity(0.85))
                Spacer(minLength: 0)
                if !game.isFieldEvent, !game.away.name.isEmpty {
                    HStack(spacing: 14) { ForEach([game.home, game.away], id: \.name) { SportsLogo(url: $0.logoURL, name: $0.name, size: 62, portrait: $0.isAthlete) } }
                }
                Text(SportsFightCards.isBout(game) ? game.context?.name ?? game.title : game.title).font(.harborLabel).fontWeight(.semibold).foregroundStyle(Studio.on ? theme.ink : .white).lineLimit(2)
                Text([game.leagueDef?.name, SportsFormat.status(game)].compactMap { $0 }.joined(separator: " · ")).font(.harborTiny).foregroundStyle(Studio.on ? theme.inkMuted : .white.opacity(0.75)).lineLimit(1)
            }
            .padding(24).frame(width: SportsGameCard.size.width, height: SportsGameCard.size.height, alignment: .leading)
            .background {
                if Studio.on {
                    theme.surface
                } else {
                    ZStack { Color(white: 0.09); LinearGradient(colors: [tint.home.color.opacity(0.5), tint.away.color.opacity(0.4)], startPoint: .topLeading, endPoint: .bottomTrailing) }
                }
            }
        }
        .buttonStyle(CardButtonStyle(focusScale: 1.06))
    }
}

struct SportsBigEventsRail: View {
    var events: [SportsHotEvent]? = nil
    var title = "Big events"
    @State private var board = SportsBoardStore.shared

    var body: some View {
        let events = events ?? SportsBigEvents.leading()
        if !events.isEmpty { CardRow(title: title, subtitle: nil, items: events, id: \.id, spacing: SportsLook.gap(30)) { SportsBigEventCard(event: $0) } }
    }
}

struct SportsEventsView: View {
    @State private var board = SportsBoardStore.shared
    @Environment(\.navigate) private var navigate

    var body: some View {
        let games = SportsFavoritesStore.shared.wanted(board.today + board.upcoming)
        let nights = SportsFightCards.grouped(games.filter { $0.group == "combat" })
        let events = SportsBigEvents.list().filter { $0.game.group != "combat" }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 34) {
                RoomTitle(title: "Big events", subtitle: "Finals, championships and fight nights in your leagues.")
                if events.isEmpty, nights.isEmpty { StatusView(symbol: "star", title: "Nothing big coming up", message: "Finals, championships and fight nights in your leagues show up here.") }
                if !nights.isEmpty {
                    SportsHeading(title: "Fight nights")
                    SportsRowGroup(lazy: true) {
                        ForEach(nights, id: \.first?.uid) { night in
                            let main = SportsFightCards.main(night)
                            Button { navigate(SportsRoutes.open(main)) } label: {
                                ListRowLabel(symbol: "figure.boxing", title: main.context?.name ?? main.title, detail: [main.leagueDef?.name, main.title].compactMap { $0 }.joined(separator: " · "),
                                             value: SportsFormat.status(main), showsChevron: true)
                            }
                            .buttonStyle(ListRowButtonStyle())
                        }
                    }
                    .padding(.horizontal, Metrics.gutter).focusSection()
                }
                ForEach(Dictionary(grouping: events, by: \.reason).sorted { $0.value[0].score > $1.value[0].score }, id: \.key) { SportsBigEventsRail(events: $0.value, title: $0.key) }
            }
            .padding(.top, 50).padding(.bottom, 100)
        }
    }
}

/// A whole night of fights, main card first. Each fight opens its own page.
struct SportsFightCardView: View {
    let game: SportsGame
    @State private var sections: [SportsFightSection]?
    @State private var failed = false
    @Environment(\.navigate) private var navigate

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 34) {
                RoomTitle(title: game.context?.name ?? game.title, subtitle: [game.leagueDef?.name, game.start.map { SportsFormat.start($0) }, game.context?.venue].compactMap { $0?.nilIfEmpty }.joined(separator: " · "))
                if let sections, !sections.isEmpty {
                    ForEach(sections) { section in
                        SportsHeading(title: section.name, note: section.start.map { SportsFormat.start($0) })
                        SportsRowGroup(lazy: true) {
                            ForEach(section.bouts) { bout in
                                Button { navigate(SportsRoutes.match(bout.game)) } label: {
                                    ListRowLabel(symbol: "figure.boxing", title: bout.game.title, detail: [bout.weight, result(bout.game)].filter { !$0.isEmpty }.joined(separator: " · "),
                                                 value: bout.game.isLive ? "Live" : nil, showsChevron: true)
                                }
                                .buttonStyle(ListRowButtonStyle())
                            }
                        }
                        .padding(.horizontal, Metrics.gutter).focusSection()
                    }
                } else if failed || sections != nil {
                    StatusView(symbol: "figure.boxing", title: "No card published", message: "The feed has no list of fights for this night.", actionTitle: "Open this fight") { navigate(SportsRoutes.match(game)) }
                } else { LoadingView(caption: "Loading the card").frame(height: 300) }
            }
            .padding(.top, 50).padding(.bottom, 100)
        }
        .task {
            while !Task.isCancelled {
                do { sections = try await SportsESPNClient.shared.fightCard(for: game) } catch { if !Task.isCancelled { failed = sections == nil } }
                guard sections?.contains(where: { $0.bouts.contains(where: \.game.isLive) }) == true else { return }
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    private func result(_ game: SportsGame) -> String {
        guard game.state == .post else { return "" }
        guard SportsSettings.shared.shows(game) else { return "Finished" }
        let winner = [game.home, game.away].first(where: \.winner)
        return [winner.map { "\($0.name) won" }, game.detail.nilIfEmpty].compactMap { $0 }.joined(separator: ", ")
    }
}
