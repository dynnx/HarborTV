import SwiftUI

/// The match centre: scoreboard header, where to watch, and the feed's stats, lineups, events and table.
/// Refreshes every 30 seconds while the game is live and the screen is showing.
struct SportsMatchDetailView: View {
    let game: SportsGame

    enum Tab: String, CaseIterable, Identifiable {
        case overview = "Overview", plays = "Plays", facts = "Facts", meetings = "Meetings", timeline = "Timeline", leaderboard = "Leaderboard", stats = "Stats", lineups = "Lineups", players = "Players"
        case table = "Table", watch = "Watch"
        var id: String { rawValue }
    }

    @State private var detail: Loadable<SportsMatchDetail?> = .idle
    @State private var standings: SportsStandingsTable?
    @State private var form: (home: [SportsFormGame], away: [SportsFormGame]) = ([], [])
    @State private var sources: [SportsWatchSource]?
    @State private var hasChannels = false
    @State private var playError: String?
    @State private var startingSource: String?
    @State private var tab = SportsDebugRoutes.tab.flatMap(Tab.init)
    @State private var favorites = SportsFavoritesStore.shared

    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    /// The freshest picture of the game: the summary's score and status over the scoreboard's context.
    private var shown: SportsGame {
        (detail.value ?? nil)?.merged(over: game) ?? game
    }

    private var info: SportsMatchDetail? { detail.value ?? nil }

    private var tabs: [Tab] {
        var out: [Tab] = []
        let g = shown
        // Everything else gives the score away.
        guard SportsSettings.shared.shows(g) else {
            out.append(.facts)
            if let sources, sources.count > 1 { out.append(.watch) }
            return out
        }
        if let info, SportsOverviewSection.hasContent(info, form) { out.append(.overview) }
        if let info, !info.events.isEmpty || info.football != nil { out.append(.timeline) }
        if let info, !info.extras.allPlays.isEmpty { out.append(.plays) }
        if g.isFieldEvent, !g.field.isEmpty { out.append(.leaderboard) }
        if let info, !info.stats.isEmpty || info.homeProfile != nil || info.awayProfile != nil { out.append(.stats) }
        if let info, !info.homeRoster.isEmpty || !info.awayRoster.isEmpty { out.append(.lineups) }
        if let info, !info.playerStats.isEmpty { out.append(.players) }
        if SportsESPNClient.hasMeetings(g) { out.append(.meetings) }
        if SportsFactsSection.rows(g, info?.extras).count > 1 { out.append(.facts) }
        if standings != nil { out.append(.table) }
        if let sources, sources.count > 1 { out.append(.watch) }
        return out
    }

    private var currentTab: Tab? {
        if let tab, tabs.contains(tab) { return tab }
        return tabs.first
    }

    var body: some View {
        let g = shown
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 34) {
                SportsScoreHeader(game: g)
                actions(g)
                if tabs.count > 1, Studio.on {
                    StudioTabs(options: tabs.map { ($0, $0.rawValue) }, selection: Binding(get: { currentTab ?? .overview }, set: { tab = $0 }))
                } else if tabs.count > 1 {
                    ScrollView(.horizontal) {
                        HStack(spacing: 14) {
                            ForEach(tabs) { t in Chip(title: t.rawValue, selected: currentTab == t) { tab = t } }
                        }
                        .padding(.horizontal, Metrics.gutter)
                        .padding(.vertical, 14)
                    }
                    .scrollClipDisabled()
                    .focusSection()
                }
                let clips = SportsSettings.shared.shows(g) ? info?.extras.clips ?? [] : []
                if g.state == .post { SportsClipRail(title: "Highlights", subtitle: "Plays right here", clips: clips) }
                tabContent(g)
                if g.state != .post { SportsClipRail(title: "Highlights", subtitle: "Plays right here", clips: clips) }
            }
            .padding(.top, 50)
            .padding(.bottom, 100)
        }
        .onAppear { favorites.noteOpened(leagueKey: game.leagueDef?.key) }
        .task(id: game.uid) { await run() }
        .task(id: game.uid) { await loadSources() }
        .task(id: game.league) { await loadStandings() }
        .task(id: info != nil) {
            guard let info, info.extras.homeForm.isEmpty, !SportsLeagueCatalog.calendarGroups.contains(game.group) else { return }
            form = await SportsESPNClient.shared.form(for: game)
        }
        .background(alignment: .top) { SportsColorWash(game: shown) }
    }

    // MARK: Loading

    private func run() async {
        if info == nil { detail = .loading }
        while !Task.isCancelled {
            do {
                let fresh = try await SportsESPNClient.shared.summary(for: game)
                if Task.isCancelled { return }
                // A refresh that finds nothing keeps the last good summary instead of blanking the page.
                if fresh != nil || info == nil { detail = .loaded(fresh) }
            } catch is CancellationError {
                return
            } catch {
                if info == nil { detail = .failed(error.localizedDescription) }
            }
            guard shown.isLive || (shown.state == .pre && (shown.start.map { $0.timeIntervalSinceNow < 15 * 60 } ?? false)) else { return }
            try? await Task.sleep(for: SportsBoardStore.matchInterval)
        }
    }

    private func loadSources() async {
        hasChannels = await SportsWatchFinder.shared.hasChannels()
        let found = await SportsWatchFinder.shared.sources(for: game)
        if !Task.isCancelled { sources = found }
    }

    private func loadStandings() async {
        guard let league = game.leagueDef, !SportsLeagueCatalog.fieldGroups.contains(league.group),
              league.group != "combat", league.group != "tennis" else { return }
        standings = try? await SportsESPNClient.shared.standings(leagueTag: game.league)
    }

    private func play(_ source: SportsWatchSource) {
        guard startingSource == nil else { return }
        startingSource = source.id
        playError = nil
        Task {
            do { try await source.play() } catch { playError = error.localizedDescription }
            startingSource = nil
        }
    }

    // MARK: Actions

    @ViewBuilder
    private func actions(_ g: SportsGame) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            ScrollView(.horizontal) {
                HStack(spacing: 18) {
                    if let sources {
                        ForEach(Array(sources.prefix(3).enumerated()), id: \.element.id) { index, source in
                            Button { play(source) } label: {
                                Label(startingSource == source.id ? "Starting…" : (index == 0 ? "Watch on \(source.title)" : source.title),
                                      systemImage: source.kind == .channel ? "tv" : "play.fill")
                            }
                            .buttonStyle(HarborButtonStyle(index == 0 ? .primary : .secondary))
                        }
                    }
                    if !SportsSettings.shared.shows(g) {
                        Button { SportsSettings.shared.revealed.insert(g.uid) } label: { Label("Show score", systemImage: "eye") }.buttonStyle(HarborButtonStyle(.secondary))
                    }
                    if g.state == .pre, g.start != nil {
                        let on = SportsAlerts.shared.isSet(g.uid)
                        Button { SportsAlerts.shared.toggle(g) } label: { Label(on ? "Reminder on" : "Remind me", systemImage: on ? "bell.fill" : "bell") }.buttonStyle(HarborButtonStyle(.secondary))
                    }
                    if SportsFightCards.isBout(g) {
                        Button { navigate(SportsRoutes.fightCard(g)) } label: { Label("Full card", systemImage: "list.bullet") }.buttonStyle(HarborButtonStyle(.secondary))
                    }
                    ForEach([g.home, g.away].compactMap { SportsFavoritesStore.team(from: $0, in: g) }, id: \.uid) { team in
                        let following = favorites.follows(teamID: team.id, leagueKey: team.leagueKey)
                        Button { favorites.toggle(team: team) } label: {
                            Label(following ? "Following \(team.abbr.isEmpty ? team.name : team.abbr)" : "Follow \(team.abbr.isEmpty ? team.name : team.abbr)",
                                  systemImage: following ? "star.fill" : "star")
                        }
                        .buttonStyle(HarborButtonStyle(.secondary))
                        .contextMenu {
                            Button("Team schedule") { navigate(SportsRoutes.team(team)) }
                        }
                    }
                    ForEach([g.home, g.away].compactMap { SportsFavoritesStore.team(from: $0, in: g) }, id: \.uid) { team in
                        Button { navigate(SportsRoutes.team(team)) } label: { Label("\(team.abbr.isEmpty ? team.name : team.abbr) team page", systemImage: "person.3") }
                            .buttonStyle(HarborButtonStyle(.secondary))
                    }
                    if standings != nil {
                        Button { navigate(SportsRoutes.standings(leagueTag: g.league, highlight: [g.home.id, g.away.id])) } label: {
                            Label("Full standings", systemImage: "list.number")
                        }
                        .buttonStyle(HarborButtonStyle(.secondary))
                    }
                }
                .padding(.horizontal, Metrics.gutter)
                .padding(.vertical, 14)
            }
            .scrollClipDisabled()
            .focusSection()

            watchNote(g)
                .font(.harborCaption)
                .foregroundStyle(theme.inkMuted)
                .padding(.horizontal, Metrics.gutter)
        }
    }

    @ViewBuilder
    private func watchNote(_ g: SportsGame) -> some View {
        let providers = SportsWatchFinder.providers(for: g)
        VStack(alignment: .leading, spacing: 8) {
            if let playError {
                Label(playError, systemImage: "exclamationmark.triangle").foregroundStyle(theme.danger)
            }
            if sources == nil {
                Label("Looking for a way to watch…", systemImage: "magnifyingglass")
            } else if let first = sources?.first {
                Label(first.detail, systemImage: first.isExact ? "checkmark.seal" : "questionmark.circle")
            } else if g.state == .post {
                Label("This game has finished. No replay source was found.", systemImage: "tv.slash")
            } else if hasChannels {
                Label("None of your Live TV channels or sports addons list this game.", systemImage: "tv.slash")
            } else {
                Label("Add a Live TV playlist or a sports addon to watch games here.", systemImage: "tv.slash")
            }
            if let listed = SportsFormat.broadcasts(g, limit: 5) {
                Text("Broadcast: \(listed)")
            }
            if !providers.isEmpty {
                Text("Streaming on \(providers.map(\.name).joined(separator: ", "))").foregroundStyle(theme.sportsQuiet)
            }
        }
    }

    // MARK: Tabs

    @ViewBuilder
    private func tabContent(_ g: SportsGame) -> some View {
        switch detail {
        case .idle, .loading:
            if tabs.isEmpty { LoadingView(caption: "Loading match details").frame(height: 260) } else { loadedTab(g) }
        case .failed(let message):
            if tabs.isEmpty {
                StatusView(symbol: "exclamationmark.triangle", title: "Couldn't load match details", message: message, actionTitle: "Try again") {
                    Task { await run() }
                }
            } else { loadedTab(g) }
        case .loaded:
            if tabs.isEmpty {
                StatusView(symbol: "chart.bar.doc.horizontal", title: "No details published",
                           message: g.state == .pre ? "Lineups and stats appear closer to the start." : "The feed has no stats for this game.")
            } else { loadedTab(g) }
        }
    }

    @ViewBuilder
    private func loadedTab(_ g: SportsGame) -> some View {
        switch currentTab {
        case .overview: if let info { SportsOverviewSection(detail: info, game: g, form: form) }
        case .plays:
            VStack(alignment: .leading, spacing: 24) {
                SportsLeagueFeedSection(game: g)
                if let info { SportsPlaysSection(detail: info, game: g) }
            }
        case .facts: SportsFactsSection(game: g, detail: info)
        case .meetings: SportsMeetingsSection(game: g)
        case .timeline: if let info { SportsTimelineSection(detail: info, game: g) }
        case .leaderboard: SportsLeaderboardSection(game: g)
        case .stats: if let info { SportsStatsSection(detail: info, game: g) }
        case .lineups: if let info { SportsLineupsSection(detail: info, game: g) }
        case .players: if let info { SportsPlayerTablesSection(detail: info, game: g) }
        case .table:
            if let standings {
                SportsStandingsContext(table: standings, teamIDs: [g.home.id, g.away.id])
            }
        case .watch:
            if let sources {
                SportsRowGroup {
                    ForEach(sources) { source in
                        Button { play(source) } label: {
                            ListRowLabel(symbol: source.kind == .channel ? "tv" : "play.rectangle", title: source.title, detail: source.detail,
                                         value: source.isExact ? "This game" : nil)
                        }
                        .buttonStyle(ListRowButtonStyle())
                    }
                }
                .padding(.horizontal, Metrics.gutter)
                .focusSection()
            }
        case nil: EmptyView()
        }
    }
}

/// The big scoreboard at the top of the match centre.
struct SportsScoreHeader: View {
    let game: SportsGame
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 22) {
            HStack(spacing: 14) {
                if let league = game.leagueDef {
                    SportsLogo(url: league.logoURL, name: league.name, size: 40)
                    Text(league.name).font(.harborLabel).foregroundStyle(theme.inkMuted)
                }
                if let stage = SportsFormat.stage(game) {
                    Text(stage).font(.harborLabel).foregroundStyle(theme.sportsQuiet).lineLimit(1)
                }
                SportsStatusPill(game: game, large: true)
            }
            if game.isFieldEvent || game.away.name.isEmpty {
                Text(game.title).font(.harborTitle).foregroundStyle(theme.ink).multilineTextAlignment(.center).lineLimit(2)
            } else {
                HStack(alignment: .center, spacing: 40) {
                    side(game.home, other: game.away)
                    scoreBlock
                    side(game.away, other: game.home)
                }
            }
            if showsPeriods { periodTable }
            if let line = infoLine {
                Text(line).font(.harborCaption).foregroundStyle(theme.sportsQuiet).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, Metrics.gutter)
    }

    private func side(_ side: SportsSide, other: SportsSide) -> some View {
        VStack(spacing: 12) {
            SportsLogo(url: side.logoURL, name: side.name, size: 170, portrait: side.isAthlete)
            Text(side.name).font(.harborRowTitle).foregroundStyle(theme.ink).lineLimit(2).multilineTextAlignment(.center).minimumScaleFactor(0.7)
            HStack(spacing: 10) {
                if let rank = side.rank { Text("#\(rank)") }
                if let record = side.record { Text(record) }
                if game.state == .post, side.winner, SportsSettings.shared.shows(game) { Label("Winner", systemImage: "checkmark.circle.fill").foregroundStyle(theme.sportsMark) }
            }
            .font(.harborCaption)
            .foregroundStyle(theme.sportsQuiet)
        }
        .frame(width: 460)
    }

    @ViewBuilder
    private var scoreBlock: some View {
        if game.state == .pre || !SportsSettings.shared.shows(game) || (game.home.score.isEmpty && game.away.score.isEmpty) {
            VStack(spacing: 8) {
                Text("vs").font(Studio.on ? .studio(Studio.titleSize, .medium) : .harborHero).foregroundStyle(theme.sportsQuiet)
                if let start = game.start { Text(SportsFormat.day(start)).font(.harborLabel).foregroundStyle(theme.inkMuted) }
            }
            .frame(minWidth: 360)
        } else {
            VStack(spacing: 6) {
                HStack(spacing: 28) {
                    Text(game.home.score.isEmpty ? "–" : game.home.score)
                    Text(":").foregroundStyle(theme.sportsQuiet)
                    Text(game.away.score.isEmpty ? "–" : game.away.score)
                }
                .font(.system(size: Studio.on ? 96 : 112, weight: .sportsHeavy)).monospacedDigit().foregroundStyle(theme.ink)
                .lineLimit(1).minimumScaleFactor(0.4)
                if let point = pointLine { Text(point).font(.harborLabel).foregroundStyle(theme.sportsMark) }
                Text(SportsLeagueCatalog.scoreMetric(game.group)).font(.harborTiny).tracking(Studio.on ? 0 : 1.5).foregroundStyle(theme.sportsQuiet)
            }
            .frame(minWidth: 360)
        }
    }

    /// Tennis game score, only when the feed publishes it.
    private var pointLine: String? {
        guard game.isLive, game.home.currentPoint != nil || game.away.currentPoint != nil else { return nil }
        return "\(game.home.currentPoint ?? "–") – \(game.away.currentPoint ?? "–")"
    }

    private var periodNumbers: [Int] {
        Array(Set(game.home.periods.map(\.period) + game.away.periods.map(\.period))).sorted()
    }

    /// Mirrors upstream's rule: a lone period equal to the total says nothing new.
    private var showsPeriods: Bool {
        guard SportsSettings.shared.shows(game), game.state != .pre, !game.isFieldEvent, !periodNumbers.isEmpty else { return false }
        let sides = [game.home, game.away]
        return !sides.allSatisfy { $0.periods.count == 1 && $0.periods[0].value == $0.score }
    }

    private var periodTable: some View {
        let numbers = Array(periodNumbers.prefix(14))
        return VStack(spacing: 8) {
            HStack(spacing: 0) {
                Text("").frame(width: 130, alignment: .leading)
                ForEach(numbers, id: \.self) { n in
                    Text(SportsLeagueCatalog.periodLabel(game.group, n)).frame(width: 64)
                }
            }
            .font(.harborTiny).foregroundStyle(theme.sportsQuiet)
            ForEach(Array([game.home, game.away].enumerated()), id: \.offset) { _, side in
                HStack(spacing: 0) {
                    Text(side.shortName).font(.harborCaption).foregroundStyle(theme.inkMuted).lineLimit(1).frame(width: 130, alignment: .leading)
                    ForEach(numbers, id: \.self) { n in
                        let period = side.periods.first { $0.period == n }
                        Text(period.map { $0.tiebreak.map { t in "\(period!.value) (\(t))" } ?? $0.value } ?? "–")
                            .font(.harborCaption).monospacedDigit()
                            .fontWeight(period?.winner == true ? .sportsBold : .regular)
                            .foregroundStyle(period?.winner == true ? theme.ink : theme.inkMuted)
                            .frame(width: 64)
                    }
                }
            }
        }
        .padding(.horizontal, 26).padding(.vertical, 16)
        .background(Studio.on ? theme.surface : theme.surface.opacity(0.7), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var infoLine: String? {
        var parts: [String] = []
        if let start = game.start, game.state != .live { parts.append(game.timeSet ? start.formatted(date: .abbreviated, time: .shortened) : SportsFormat.status(game)) }
        if let venue = game.context?.venue, !venue.isEmpty { parts.append(venue) }
        if let court = game.context?.court, !court.isEmpty { parts.append(court) }
        if let bestOf = game.context?.bestOf { parts.append("Best of \(bestOf)") }
        return parts.isEmpty ? nil : parts.joined(separator: "  ·  ")
    }
}

/// The two teams' colours, fading into the page behind the score.
struct SportsColorWash: View {
    let game: SportsGame
    var height: CGFloat = 560
    var body: some View {
        if !Studio.on, !game.isFieldEvent, !game.away.name.isEmpty {
            let tint = SportsTint(game)
            LinearGradient(colors: [tint.home.color.opacity(0.45), tint.home.color.opacity(0.05), tint.away.color.opacity(0.05), tint.away.color.opacity(0.45)], startPoint: .leading, endPoint: .trailing)
                .mask(LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom))
                .frame(height: height)
                .ignoresSafeArea()
                .allowsHitTesting(false)
        }
    }
}
