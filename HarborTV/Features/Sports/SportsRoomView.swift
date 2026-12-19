import SwiftUI

/// The Sports room: a hero for the top live or coming game, sport and league chips, and scoreboard rails that
/// refresh while the room is on screen. Everything shown is what the score feeds returned.
struct SportsRoomView: View {
    @State private var board = SportsBoardStore.shared
    @State private var favorites = SportsFavoritesStore.shared
    /// Selected sport group key, "esports", or nil for everything.
    @State private var chosenGroup: String?
    /// With only esports picked, the room is the esports hub.
    private var onlyEsports: Bool { favorites.leagues.isEmpty && !board.esportsTitles.isEmpty }
    private var group: String? {
        get { onlyEsports ? Self.esportsKey : chosenGroup }
        nonmutating set { chosenGroup = newValue }
    }
    /// Selected league key inside the group.
    @State private var leagueKey: String?
    @State private var home = SportsHomeStore.shared
    /// Stays up after the first pick until "Done", so several teams can be chosen.
    @State private var picking = SportsFavoritesStore.shared.teams.isEmpty

    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    init() {}

    /// The game chosen inside Esports, or nil for all of them.
    @State private var esportsTitle: SportsEsportsTitle?
    @State private var esports = SportsEsportsStore.shared

    private static let esportsKey = "esports"

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                if favorites.needsSetup {
                    SportsSetupView { picking = true }.padding(.top, 130 + StudioMenu.headroom / 2)
                } else {
                    top
                    filters
                    content
                }
            }
            .padding(.bottom, 100)
        }
        .ignoresSafeArea(edges: .top)
        .environment(\.steadyRows, true)
        .task(id: favorites.leagueKeys) { await board.autoRefresh() }
        .task { await board.autoRefreshEsports() }
        .task(id: "\(board.hasLoaded)|\(favorites.teams.count)|\(favorites.leagueKeys.count)|\(favorites.showsOnlyMine)") {
            guard board.hasLoaded else { return }
            while !Task.isCancelled {
                await home.refresh()
                try? await Task.sleep(for: .seconds(60))
            }
        }
        #if DEBUG
        .task { await openTestPage() }
        #endif
        .task(id: group == Self.esportsKey ? board.esportsTitles : []) {
            if group == Self.esportsKey { await esports.keepFresh(board.esportsTitles) }
        }
        .task(id: esports.teams.map(\.id)) {
            for title in Set(esports.teams.map(\.title)) { await esports.loadRanking(title); await esports.loadSeason(title) }
            if esports.teams.isEmpty { for title in board.esportsTitles { await esports.loadRanking(title) } }
        }
        .task(id: "\(board.hasLoaded)|\(board.live.map(\.uid).sorted().joined())") {
            guard board.hasLoaded else { return }
            await home.refreshChannels()
        }
    }

    #if DEBUG
    /// `HARBOR_SPORTS_PAGE=esports`, `ranking:lol`, `team:valorant:LOUD`, `match:valorant:last`, `event:valorant`, `schedule:valorant` or `picker` opens that page on launch.
    private func openTestPage() async {
        guard let page = ProcessInfo.processInfo.environment["HARBOR_SPORTS_PAGE"]?.split(separator: ":").map(String.init), let kind = page.first else { return }
        let title = page.count > 1 ? SportsEsportsTitle(rawValue: page[1]) ?? .valorant : .valorant
        if kind != "manage" { group = Self.esportsKey }
        if page.count > 1 { esportsTitle = title }
        switch kind {
        case "manage": navigate(SportsRoutes.manage)
        case "ranking": navigate(SportsRoutes.esportsRanking(title))
        case "schedule": navigate(SportsRoutes.esportsSchedule(title))
        case "picker": navigate(SportsRoutes.esportsPicker(title))
        case "team": await esports.loadRanking(title); navigate(SportsRoutes.esportsTeam(esports.filled(SportsEsportsClub(title: title, name: page.last ?? ""))))
        case "event": await esports.loadEvents(title); if let event = esports.events[title]?.first(where: \.isOver) { navigate(SportsRoutes.esportsEvent(event)) }
        case "match":
            await board.refreshEsports(); await esports.loadSeason(title)
            if let match = page.last == "next" ? esports.upcoming(title).first : esports.recent(title).first { navigate(SportsRoutes.esports(match)) }
        default: break
        }
    }
    #endif

    // MARK: Selection

    private var followedLeagues: [SportsLeague] { favorites.leagues }

    private var groups: [SportsLeagueGroup] {
        let used = Set(followedLeagues.map(\.group))
        return SportsLeagueCatalog.groups.filter { used.contains($0.key) }
    }

    private var leaguesInGroup: [SportsLeague] {
        guard let group, group != Self.esportsKey else { return [] }
        return followedLeagues.filter { $0.group == group }
    }

    private var selectedLeague: SportsLeague? {
        leagueKey.flatMap { key in leaguesInGroup.first { $0.key == key } }
    }

    private func visible(_ games: [SportsGame]) -> [SportsGame] {
        if group == Self.esportsKey { return [] }
        if let league = selectedLeague { return games.filter { $0.league == league.tag } }
        if let group { return games.filter { $0.group == group } }
        return games
    }

    /// Followed teams first, the feed's order otherwise.
    private func pinned(_ games: [SportsGame]) -> [SportsGame] {
        guard !favorites.teams.isEmpty else { return games }
        return games.filter(favorites.involvesFollowedTeam) + games.filter { !favorites.involvesFollowedTeam($0) }
    }

    private var showsEsports: Bool { (group == nil || group == Self.esportsKey) && !board.esportsTitles.isEmpty }

    // MARK: Top

    @ViewBuilder
    private var top: some View {
        let today = visible(board.today), coming = visible(board.upcoming)
        let hot = SportsHotEvents.rank(today + coming, follows: favorites.involvesFollowedTeam)
        if group == Self.esportsKey {
            SportsEsportsBanner(title: esportsTitle)
        } else if group == nil, let lead = SportsTaste.current.lead(today: today, upcoming: coming, yesterday: board.yesterday, onlyMine: favorites.showsOnlyMine) {
            SportsHeroView(event: lead, compact: true).overlay(alignment: .topLeading) { greeting }
        } else if group == nil, favorites.showsOnlyMine {
            RoomTitle(title: SportsBriefing.greeting(), subtitle: SportsBriefing.line(today: favorites.wanted(board.today), upcoming: board.upcoming, teams: favorites.teams, spoils: !SportsSettings.shared.hidesScores)).padding(.top, 110 + StudioMenu.headroom / 2)
        } else if let hero = hot.first {
            SportsHeroView(event: hero)
        } else if let latest = pinned(today.filter { $0.state == .post }).first ?? pinned(visible(board.yesterday)).first {
            SportsHeroView(event: SportsHotEvent(game: latest, reason: "Latest result", score: 0))
        } else {
            RoomTitle(title: "Sports", subtitle: subtitle)
                .padding(.top, 90 + StudioMenu.headroom)
        }
    }

    private var greeting: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(SportsBriefing.greeting()).font(.harborTitle).foregroundStyle(theme.ink)
            Text(SportsBriefing.line(today: favorites.wanted(board.today), upcoming: board.upcoming, teams: favorites.teams, spoils: !SportsSettings.shared.hidesScores))
                .font(.harborLabel).foregroundStyle(Studio.on ? theme.inkMuted : theme.ink.opacity(0.8)).lineLimit(2)
        }
        .padding(.horizontal, Metrics.gutter).padding(.top, 124 + StudioMenu.headroom / 2).frame(maxWidth: 1300, alignment: .leading)
    }

    private var subtitle: String {
        if board.isLoading && !board.hasLoaded { return "Loading scores…" }
        let live = board.liveCount
        return live > 0 ? "\(live) live now" : "Scores, fixtures and standings"
    }

    // MARK: Filters

    private var filters: some View {
        VStack(alignment: .leading, spacing: 18) {
            ScrollView(.horizontal) {
                HStack(spacing: 14) {
                    if !onlyEsports { Chip(title: "All", selected: group == nil) { select(group: nil) } }
                    if !board.esportsTitles.isEmpty {
                        Chip(title: "Esports", symbol: Studio.on ? nil : "gamecontroller.fill", selected: group == Self.esportsKey) { select(group: Self.esportsKey) }
                    }
                    ForEach(groups) { g in
                        Chip(title: g.name, symbol: Studio.on ? nil : g.symbol, selected: group == g.key) { select(group: g.key) }
                    }
                    ForEach(favorites.watchedCalendars, id: \.self) { sport in Chip(title: sport.title, symbol: Studio.on ? nil : sport.symbol, selected: false) { navigate(SportsRoutes.calendar(sport)) } }
                    if !onlyEsports { Button { navigate(SportsRoutes.schedule) } label: { Label("Schedule", systemImage: "calendar") }.buttonStyle(HarborButtonStyle(.ghost, compact: true)).padding(.leading, 12) }
                    Button { navigate(SportsRoutes.events) } label: { Label("Big events", systemImage: "star") }.buttonStyle(HarborButtonStyle(.ghost, compact: true)).padding(.leading, 12)
                    Button { navigate(SportsRoutes.manage) } label: { Label("Customize", systemImage: "slider.horizontal.3") }
                        .buttonStyle(HarborButtonStyle(.ghost, compact: true))
                        .padding(.leading, 12)
                    if group != Self.esportsKey, let tag = (selectedLeague ?? followedLeagues.first)?.tag {
                        Button { navigate(SportsRoutes.standings(leagueTag: tag)) } label: { Label("Standings", systemImage: "list.number") }
                            .buttonStyle(HarborButtonStyle(.ghost, compact: true))
                    }
                }
                .padding(.horizontal, Metrics.gutter)
                .padding(.vertical, 14)
            }
            .scrollClipDisabled()
            .focusSection()

            if leaguesInGroup.count > 1 {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 14) {
                        Chip(title: "All \(SportsLeagueCatalog.group(group ?? "")?.name.lowercased() ?? "leagues")", selected: leagueKey == nil) { leagueKey = nil }
                        ForEach(leaguesInGroup) { league in
                            Chip(title: league.name, selected: leagueKey == league.key) { leagueKey = league.key }
                        }
                    }
                    .padding(.horizontal, Metrics.gutter)
                    .padding(.vertical, 14)
                }
                .scrollClipDisabled()
                .focusSection()
            }
        }
    }

    private func select(group key: String?) {
        group = key
        leagueKey = nil
    }

    // MARK: Rails

    @ViewBuilder
    private var content: some View {
        if followedLeagues.isEmpty && !showsEsports && favorites.watchedCalendars.isEmpty {
            StatusView(symbol: "sportscourt", title: "No leagues followed",
                       message: "Choose the leagues and teams you care about to fill your scoreboard.",
                       actionTitle: "Choose leagues") { navigate(SportsRoutes.manage) }
        } else {
            if group == Self.esportsKey { SportsEsportsHub(board: board, title: $esportsTitle) }
            else if group == nil, board.hasLoaded, board.failure == nil || !board.today.isEmpty { personal }
            else {
                scoreboard
                if showsEsports, favorites.shows(.esports) { SportsEsportsSection(board: board) }
            }
        }
    }

    /// Your teams, what you can watch, then everything else in the order you care about it.
    @ViewBuilder
    private var personal: some View {
        let taste = SportsTaste.current
        let watching = favorites.shows(.watch) ? Set(home.watchable.map(\.id)) : []
        let live = taste.sorted(favorites.wanted(board.today).filter { $0.isLive && !watching.contains($0.uid) })
        let later = favorites.wanted(board.today.filter { $0.state == .pre } + (favorites.showsOnlyMine ? board.upcoming : Array(board.upcoming.prefix(150))))
        let mine = Array(later.filter(favorites.involvesFollowedTeam).prefix(8)), taken = Set(mine.map(\.uid))
        let soon = mine + later.filter { !taken.contains($0.uid) }
        let results = taste.sorted(favorites.wanted(board.today.filter { $0.state == .post } + board.yesterday))
        let watchable = favorites.showsOnlyMine ? home.watchable.filter { favorites.involvesFollowedTeam($0.game) } : home.watchable
        let starting = favorites.teams.isEmpty && esports.teams.isEmpty || picking

        if starting { SportsTeamStarter { picking = false } } else { SportsTeamsRail() }
        if starting, !board.esportsTitles.isEmpty { SportsEsportsTeamsRail(title: nil, isPicking: true) }
        if favorites.shows(.watch), !watchable.isEmpty { SportsWatchRail(items: watchable) }
        seasonal
        if favorites.shows(.esports), showsEsports { SportsEsportsSection(board: board) }
        if favorites.shows(.highlights), !SportsSettings.shared.hidesScores { SportsClipRail(title: favorites.teams.isEmpty ? "Highlights" : "Highlights for you", subtitle: "Plays right here", clips: home.clips) }
        if favorites.shows(.live), !live.isEmpty { SportsGameRail(title: watchable.isEmpty || !favorites.shows(.watch) ? "Live now" : "Also live", subtitle: "\(live.count) in progress", games: live) }
        if favorites.shows(.watch), home.hasChannels == false, !ParentalGate.isActive { SportsChannelsPrompt() }
        if favorites.shows(.channels) { SportsChannelRail(channels: home.channels) }
        if favorites.shows(.upcoming), !soon.isEmpty { SportsGameRail(title: "Coming up", games: Array(soon.prefix(40))) }
        if favorites.shows(.news), !SportsSettings.shared.hidesScores { SportsNewsRail(articles: home.articles, title: favorites.teams.isEmpty ? "News" : "News for you") }
        if favorites.shows(.results), !results.isEmpty { SportsGameRail(title: "Latest results", games: Array(results.prefix(40))) }
        statusLine
    }

    /// The parts of the year that get a place of their own.
    @ViewBuilder
    private var seasonal: some View {
        let groups = favorites.groups
        ForEach(SportsCalendarSport.allCases.filter(favorites.shouldOffer), id: \.self) { SportsCalendarOffer(sport: $0) }
        if SportsSpecials.showsChristmasGames(), groups.contains("basketball") || groups.contains("football") { SportsChristmasRail() }
        if SportsSpecials.showsPlayoffs(), groups.contains("football") { SportsPlayoffsLink() }
        if favorites.shows(.events) { SportsBigEventsRail() }
        ForEach(favorites.watchedCalendars, id: \.self) { SportsCalendarRail(sport: $0) }
    }

    @ViewBuilder
    private var scoreboard: some View {
        let today = visible(board.today)
        let yesterday = visible(board.yesterday)
        let upcoming = visible(board.upcoming)

        if !board.hasLoaded {
            RowSkeleton(title: "Live now", style: .landscape)
            RowSkeleton(title: "Today", style: .landscape)
        } else if let failure = board.failure, board.today.isEmpty {
            StatusView(symbol: "wifi.exclamationmark", title: "Couldn't load scores", message: failure, actionTitle: "Try again") {
                Task { await board.refresh(force: true) }
            }
        } else {
            let live = pinned(today.filter(\.isLive))
            let later = pinned(today.filter { $0.state == .pre })
            let finals = pinned(today.filter { $0.state == .post })
            let mine = favorites.teams.isEmpty ? [] : (today + upcoming + yesterday).filter(favorites.involvesFollowedTeam)

            if !mine.isEmpty {
                SportsGameRail(title: "Your teams", games: Array(mine.prefix(30)))
            }
            if !live.isEmpty {
                SportsGameRail(title: "Live now", subtitle: "\(live.count) in progress", games: live)
            }
            if !later.isEmpty {
                SportsGameRail(title: "Later today", games: later)
            }
            if !finals.isEmpty {
                SportsGameRail(title: "Final today", games: finals)
            }
            if !upcoming.isEmpty {
                SportsGameRail(title: "Upcoming", subtitle: "Next two weeks", games: Array(pinned(Array(upcoming.prefix(120))).prefix(60)))
            }
            if !yesterday.isEmpty {
                SportsGameRail(title: "Yesterday's results", games: pinned(yesterday))
            }
            if today.isEmpty && upcoming.isEmpty && yesterday.isEmpty {
                StatusView(symbol: "calendar.badge.clock", title: "Nothing scheduled",
                           message: emptyMessage, actionTitle: "Leagues and teams") { navigate(SportsRoutes.manage) }
            }
            statusLine
        }
    }

    private var emptyMessage: String {
        if let league = selectedLeague { return "\(league.name) has no games yesterday, today or in the next two weeks." }
        return "Your leagues have no games yesterday, today or in the next two weeks. Follow more leagues to see more."
    }

    /// When the board was last refreshed, and which feeds did not answer. Always shown so stale data is never silent.
    @ViewBuilder
    private var statusLine: some View {
        let missing = board.failedLeagues.compactMap { SportsLeagueCatalog.league(key: $0)?.name }
        HStack(spacing: 14) {
            if let updated = board.updatedAt {
                Label("Updated \(updated.formatted(date: .omitted, time: .shortened))", systemImage: "arrow.clockwise")
            }
            if board.failure != nil {
                Label("Scores could not be refreshed", systemImage: "exclamationmark.triangle")
            } else if !missing.isEmpty {
                Label("No answer from \(missing.prefix(3).joined(separator: ", "))\(missing.count > 3 ? " and \(missing.count - 3) more" : "")",
                      systemImage: "exclamationmark.triangle")
            }
            Spacer()
            Text("Scores from ESPN").foregroundStyle(theme.sportsQuiet)
        }
        .font(.harborTiny)
        .foregroundStyle(theme.inkMuted)
        .padding(.horizontal, Metrics.gutter)
    }
}

/// The room's hero: one game, large, with its score as published and the quickest way to watch it.
struct SportsHeroView: View {
    let event: SportsHotEvent
    /// Leaves room above for the greeting.
    var compact = false

    @State private var channel: SportsChannelMatch?
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    private var game: SportsGame { event.game }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            backdrop
            VStack(alignment: .leading, spacing: compact ? 14 : 22) {
                HStack(spacing: 14) {
                    if let league = game.leagueDef {
                        SportsLogo(url: league.logoURL, name: league.name, size: 44)
                        if !Studio.on { Text(league.name.uppercased()).font(.harborTiny).tracking(2.5).foregroundStyle(theme.inkMuted) }
                    }
                    if Studio.on {
                        Text([game.leagueDef?.name, event.reason.nilIfEmpty].compactMap { $0 }.joined(separator: ", "))
                            .font(.studio(Studio.labelSize, .medium)).foregroundStyle(theme.inkMuted).lineLimit(1)
                    } else {
                        Text(event.reason.uppercased()).font(.harborTiny).tracking(2.5).foregroundStyle(theme.accent)
                    }
                    SportsStatusPill(game: game, large: true)
                }
                if game.isFieldEvent || game.away.name.isEmpty {
                    Text(game.title).font(.harborHero).foregroundStyle(theme.ink).lineLimit(2).minimumScaleFactor(0.5)
                } else {
                    HStack(alignment: .center, spacing: 36) {
                        heroSide(game.home)
                        if game.state == .pre || game.home.score.isEmpty || !SportsSettings.shared.shows(game) {
                            Text("vs").font(Studio.on ? .studio(Studio.sectionSize, .medium) : .harborTitle).foregroundStyle(theme.sportsQuiet)
                        } else {
                            Text("\(game.home.score) – \(game.away.score)")
                                .font(.system(size: compact ? 80 : 92, weight: .sportsHeavy)).monospacedDigit().foregroundStyle(theme.ink)
                                .lineLimit(1).minimumScaleFactor(0.5)
                        }
                        heroSide(game.away)
                    }
                }
                if let line = contextLine {
                    Text(line).font(.harborLabel).foregroundStyle(theme.inkMuted).lineLimit(1)
                }
                HStack(spacing: 18) {
                    if let channel {
                        Button { SportsWatchHooks.playChannel(channel.channel, game) } label: {
                            Label("Watch on \(channel.label)", systemImage: "play.fill")
                        }
                        .buttonStyle(HarborButtonStyle(.primary))
                    }
                    if game.state == .post, SportsSettings.shared.shows(game), let clip = game.clips.first {
                        Button { clip.play() } label: { Label("Watch highlights", systemImage: "play.fill") }.buttonStyle(HarborButtonStyle(.primary))
                    }
                    Button { navigate(SportsRoutes.match(game)) } label: { Label("Match centre", systemImage: "sportscourt") }
                        .buttonStyle(HarborButtonStyle(channel == nil && !(game.state == .post && !game.clips.isEmpty) ? .primary : .secondary))
                    if game.leagueDef != nil {
                        Button { navigate(SportsRoutes.standings(leagueTag: game.league, highlight: [game.home.id, game.away.id])) } label: {
                            Label("Standings", systemImage: "list.number")
                        }
                        .buttonStyle(HarborButtonStyle(.secondary))
                    }
                }
                .padding(.top, 6)
            }
            .padding(.horizontal, Metrics.gutter)
            .padding(.bottom, 30)
        }
        .frame(height: compact ? 690 : 640)
        .focusSection()
        .task(id: game.uid) {
            channel = nil
            // Only a channel that names this fixture, or the game is on now and a carrier is likely, earns the shortcut.
            guard game.state != .post else { return }
            let best = await SportsWatchFinder.shared.channelMatches(for: game, limit: 1).first
            if let best, best.tier == .exact || (game.isLive && best.tier == .likely) { channel = best }
        }
    }

    private func heroSide(_ side: SportsSide) -> some View {
        VStack(spacing: 12) {
            SportsLogo(url: side.logoURL, name: side.name, size: compact ? 108 : 150, portrait: side.isAthlete)
            Text(side.name).font(.harborRowTitle).foregroundStyle(theme.ink).lineLimit(1).minimumScaleFactor(0.6)
            if let record = side.record {
                Text(record).font(.harborCaption).foregroundStyle(theme.sportsQuiet)
            }
        }
        .frame(maxWidth: 420)
    }

    private var contextLine: String? {
        if game.isLive, let moment = game.moment { return moment }
        let parts = [SportsFormat.stage(game), game.context?.venue.nilIfEmpty, SportsFormat.broadcasts(game)].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: "  ·  ")
    }

    /// No artwork is published for games, so the hero is a soft wash of the theme with the league mark behind it.
    private var backdrop: some View {
        ZStack(alignment: .trailing) {
            if Studio.on {
                Color.clear
            } else if game.isFieldEvent || game.away.name.isEmpty {
                LinearGradient(colors: [theme.accentSoft, theme.canvas.opacity(0)], startPoint: .topTrailing, endPoint: .bottomLeading)
            } else {
                let tint = SportsTint(game)
                LinearGradient(colors: [tint.home.color.opacity(0.6), tint.home.color.opacity(0.1), tint.away.color.opacity(0.5)], startPoint: .leading, endPoint: .trailing)
            }
            if let logo = game.leagueDef?.logoURL {
                RemoteImage(url: logo, maxPixel: 900, contentMode: .fit) { Color.clear }
                    .frame(width: 520, height: 520)
                    .opacity(Studio.on ? 0.06 : 0.08)
                    .padding(.trailing, 60)
            }
            if !Studio.on { LinearGradient(colors: [.clear, theme.canvas], startPoint: .center, endPoint: .bottom) }
        }
        .frame(maxWidth: .infinity)
        .frame(height: compact ? 690 : 640)
        .clipped()
        .padding(.horizontal, -Metrics.roomInset)
    }
}
