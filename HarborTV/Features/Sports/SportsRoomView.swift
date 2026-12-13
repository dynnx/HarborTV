import SwiftUI

/// The Sports room: a hero for the top live or coming game, sport and league chips, and scoreboard rails that
/// refresh while the room is on screen. Everything shown is what the score feeds returned.
struct SportsRoomView: View {
    @State private var board = SportsBoardStore.shared
    @State private var favorites = SportsFavoritesStore.shared
    /// Selected sport group key, "esports", or nil for everything.
    @State private var group: String?
    /// Selected league key inside the group.
    @State private var leagueKey: String?

    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    init() {}

    private static let esportsKey = "esports"

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                top
                filters
                content
            }
            .padding(.bottom, 100)
        }
        .ignoresSafeArea(edges: .top)
        .task(id: favorites.leagueKeys) { await board.autoRefresh() }
        .task { await board.autoRefreshEsports() }
    }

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
        if let hero = hot.first {
            SportsHeroView(event: hero)
        } else if let latest = pinned(today.filter { $0.state == .post }).first ?? pinned(visible(board.yesterday)).first {
            SportsHeroView(event: SportsHotEvent(game: latest, reason: "Latest result", score: 0))
        } else {
            RoomTitle(title: "Sports", subtitle: subtitle)
                .padding(.top, 90)
        }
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
                    Chip(title: "All sports", selected: group == nil) { select(group: nil) }
                    ForEach(groups) { g in
                        Chip(title: g.name, symbol: g.symbol, selected: group == g.key) { select(group: g.key) }
                    }
                    if !board.esportsTitles.isEmpty {
                        Chip(title: "Esports", symbol: "gamecontroller.fill", selected: group == Self.esportsKey) { select(group: Self.esportsKey) }
                    }
                    Button { navigate(SportsRoutes.manage) } label: { Label("Leagues and teams", systemImage: "star") }
                        .buttonStyle(HarborButtonStyle(.ghost, compact: true))
                        .padding(.leading, 12)
                    if let tag = (selectedLeague ?? followedLeagues.first)?.tag {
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
        if followedLeagues.isEmpty && !showsEsports {
            StatusView(symbol: "sportscourt", title: "No leagues followed",
                       message: "Choose the leagues and teams you care about to fill your scoreboard.",
                       actionTitle: "Choose leagues") { navigate(SportsRoutes.manage) }
        } else {
            if group != Self.esportsKey { scoreboard }
            if showsEsports { SportsEsportsSection(board: board, standalone: group == Self.esportsKey) }
        }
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
            Text("Scores from ESPN").foregroundStyle(theme.inkSubtle)
        }
        .font(.harborTiny)
        .foregroundStyle(theme.inkMuted)
        .padding(.horizontal, Metrics.gutter)
    }
}

/// The room's hero: one game, large, with its score as published and the quickest way to watch it.
struct SportsHeroView: View {
    let event: SportsHotEvent

    @State private var channel: SportsChannelMatch?
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    private var game: SportsGame { event.game }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            backdrop
            VStack(alignment: .leading, spacing: 22) {
                HStack(spacing: 14) {
                    if let league = game.leagueDef {
                        SportsLogo(url: league.logoURL, name: league.name, size: 44)
                        Text(league.name.uppercased()).font(.harborTiny).tracking(2.5).foregroundStyle(theme.inkMuted)
                    }
                    Text(event.reason.uppercased()).font(.harborTiny).tracking(2.5).foregroundStyle(theme.accent)
                    SportsStatusPill(game: game, large: true)
                }
                if game.isFieldEvent || game.away.name.isEmpty {
                    Text(game.title).font(.harborHero).foregroundStyle(theme.ink).lineLimit(2).minimumScaleFactor(0.5)
                } else {
                    HStack(alignment: .center, spacing: 36) {
                        heroSide(game.home)
                        if game.state == .pre || game.home.score.isEmpty {
                            Text("vs").font(.harborTitle).foregroundStyle(theme.inkSubtle)
                        } else {
                            Text("\(game.home.score) – \(game.away.score)")
                                .font(.system(size: 92, weight: .heavy)).monospacedDigit().foregroundStyle(theme.ink)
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
                    Button { navigate(SportsRoutes.match(game)) } label: { Label("Match centre", systemImage: "sportscourt") }
                        .buttonStyle(HarborButtonStyle(channel == nil ? .primary : .secondary))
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
        .frame(height: 640)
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
            SportsLogo(url: side.logoURL, name: side.name, size: 150, portrait: side.isAthlete)
            Text(side.name).font(.harborRowTitle).foregroundStyle(theme.ink).lineLimit(1).minimumScaleFactor(0.6)
            if let record = side.record {
                Text(record).font(.harborCaption).foregroundStyle(theme.inkSubtle)
            }
        }
        .frame(maxWidth: 420)
    }

    private var contextLine: String? {
        let parts = [SportsFormat.stage(game), game.context?.venue.nilIfEmpty, SportsFormat.broadcasts(game)].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: "  ·  ")
    }

    /// No artwork is published for games, so the hero is a soft wash of the theme with the league mark behind it.
    private var backdrop: some View {
        ZStack(alignment: .trailing) {
            LinearGradient(colors: [theme.accentSoft, theme.canvas.opacity(0)], startPoint: .topTrailing, endPoint: .bottomLeading)
            if let logo = game.leagueDef?.logoURL {
                RemoteImage(url: logo, maxPixel: 900, contentMode: .fit) { Color.clear }
                    .frame(width: 520, height: 520)
                    .opacity(0.08)
                    .padding(.trailing, 60)
            }
            LinearGradient(colors: [.clear, theme.canvas], startPoint: .center, endPoint: .bottom)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 640)
        .padding(.horizontal, -Metrics.roomInset)
        .clipped()
    }
}
