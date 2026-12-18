import SwiftUI

/// One standings group as a table. Rows open the team's schedule.
struct SportsStandingsGroupView: View {
    let table: SportsStandingsTable
    let group: SportsStandingsGroup
    var highlight: Set<String> = []
    var showsTitle = true

    @State private var favorites = SportsFavoritesStore.shared
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    private var leagueKey: String { SportsLeagueCatalog.league(tag: table.leagueTag)?.key ?? "" }

    var body: some View {
        let columns = SportsStandingsParser.compactColumns(table)
        LazyVStack(alignment: .leading, spacing: Studio.on ? 14 : 8) {
            HStack(spacing: 0) {
                Text(showsTitle ? group.name : "").font(.harborLabel).fontWeight(.sportsBold).foregroundStyle(theme.ink).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ForEach(columns) { column in
                    Text(column.abbr).font(.harborTiny).foregroundStyle(theme.sportsQuiet).frame(width: 100)
                }
            }
            .padding(.horizontal, Studio.on ? 32 : 28)
            SportsRowGroup(spacing: 8, lazy: true) {
                ForEach(group.rows) { row in
                    let followed = favorites.follows(teamID: row.teamID, leagueKey: leagueKey)
                    Button {
                        guard let league = SportsLeagueCatalog.league(tag: table.leagueTag), !row.teamID.isEmpty else { return }
                        navigate(SportsRoutes.team(SportsTeam(id: row.teamID, leagueKey: league.key, group: league.group,
                                                              name: row.name, abbr: row.abbr, logo: row.logo)))
                    } label: {
                        SportsStandingsRowLabel(row: row, columns: columns, followed: followed)
                    }
                    .buttonStyle(ListRowButtonStyle(selected: highlight.contains(row.teamID)))
                }
            }
        }
        .focusSection()
    }
}

private struct SportsStandingsRowLabel: View {
    let row: SportsStandingsRow
    let columns: [SportsStandingsColumn]
    let followed: Bool
    @Environment(\.rowIsFocused) private var focused
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 16) {
                Text("\(row.rank)").font(.harborLabel).monospacedDigit().frame(width: 50, alignment: .leading)
                SportsLogo(url: row.logoURL, name: row.name, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(row.name).font(.harborLabel).lineLimit(1)
                        if followed { Image(systemName: "star.fill").font(.system(size: 18)) }
                    }
                    if !row.note.isEmpty {
                        Text(row.note).font(.harborTiny).lineLimit(1)
                            .foregroundStyle(focused ? theme.canvas.opacity(0.7) : theme.sportsQuiet)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            ForEach(columns) { column in
                Text(row.display(column.name).isEmpty ? "–" : row.display(column.name))
                    .font(.harborCaption).monospacedDigit().lineLimit(1).frame(width: 100)
            }
        }
    }
}

/// The part of the table around a game's two teams (their groups), for the match centre.
struct SportsStandingsContext: View {
    let table: SportsStandingsTable
    let teamIDs: [String]
    @Environment(\.theme) private var theme

    var body: some View {
        var seen = Set<String>()
        let groups = teamIDs.compactMap { table.row(teamID: $0)?.group }.filter { seen.insert($0.id).inserted }
        let shown = groups.isEmpty ? Array(table.groups.prefix(1)) : groups
        LazyVStack(alignment: .leading, spacing: 30) {
            if !table.season.isEmpty {
                Text("\(table.leagueName) · \(table.season)").font(.harborCaption).foregroundStyle(theme.sportsQuiet)
            }
            ForEach(shown) { group in
                SportsStandingsGroupView(table: table, group: group, highlight: Set(teamIDs))
            }
        }
        .padding(.horizontal, Metrics.gutter)
    }
}

/// A league's full standings, with a switcher across followed leagues.
struct SportsStandingsView: View {
    @State private var leagueTag: String
    let highlightTeamIDs: [String]

    @State private var state: Loadable<SportsStandingsTable?> = .idle
    @State private var racing: SportsRacingSeason?
    @State private var favorites = SportsFavoritesStore.shared
    @Environment(\.theme) private var theme

    init(leagueTag: String, highlightTeamIDs: [String] = []) {
        _leagueTag = State(initialValue: leagueTag)
        self.highlightTeamIDs = highlightTeamIDs
    }

    /// Followed leagues that keep a table, plus the one this screen was opened for.
    private var leagues: [SportsLeague] {
        var out = favorites.leagues.filter { SportsRacing.has($0.tag) || !SportsLeagueCatalog.fieldGroups.contains($0.group) && $0.group != "combat" && $0.group != "tennis" }
        if let current = SportsLeagueCatalog.league(tag: leagueTag), !out.contains(current) { out.insert(current, at: 0) }
        return out
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
                RoomTitle(title: "Standings", subtitle: subtitle)
                if leagues.count > 1 {
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 14) {
                            ForEach(leagues) { league in
                                Chip(title: league.name, selected: league.tag == leagueTag) { leagueTag = league.tag }
                            }
                        }
                        .padding(.horizontal, Metrics.gutter)
                        .padding(.vertical, 14)
                    }
                    .scrollClipDisabled()
                    .focusSection()
                }
                content
            }
            .padding(.top, 50)
            .padding(.bottom, 100)
        }
        .task(id: leagueTag) { await load() }
    }

    private var subtitle: String? {
        guard let table = state.value ?? nil else { return SportsLeagueCatalog.league(tag: leagueTag)?.name }
        return table.season.isEmpty ? table.leagueName : "\(table.leagueName) · \(table.season)"
    }

    @ViewBuilder
    private var content: some View {
        switch state {
        case .idle, .loading:
            LoadingView(caption: "Loading standings").frame(height: 400)
        case .failed(let message):
            StatusView(symbol: "exclamationmark.triangle", title: "Couldn't load standings", message: message, actionTitle: "Try again") {
                Task { await load() }
            }
        case .loaded(let table):
            if let table {
                ForEach(table.groups) { group in
                    SportsStandingsGroupView(table: table, group: group, highlight: Set(highlightTeamIDs), showsTitle: table.groups.count > 1)
                        .padding(.horizontal, Metrics.gutter)
                }
            } else if racing == nil {
                StatusView(symbol: "list.number", title: "No standings published",
                           message: "This competition has no table right now.")
            }
            if let racing { SportsRacingSeasonView(leagueTag: leagueTag, season: racing) }
        }
    }

    private func load() async {
        state = .loading
        racing = nil
        if SportsRacing.has(leagueTag), let season = await SportsRacing.season(leagueTag) {
            guard !Task.isCancelled else { return }
            racing = season
            if let table = season.table { state = .loaded(table); return }
        }
        do {
            let table = try await SportsESPNClient.shared.standings(leagueTag: leagueTag)
            if !Task.isCancelled { state = .loaded(table) }
        } catch is CancellationError {
        } catch {
            state = .failed(error.localizedDescription)
        }
    }
}

/// A team's season: next fixtures and past results, with a follow toggle.
struct SportsTeamView: View {
    let team: SportsTeam

    @State private var state: Loadable<[SportsGame]> = .idle
    @State private var profile: SportsTeamProfile?
    @State private var favorites = SportsFavoritesStore.shared
    @State private var board = SportsBoardStore.shared
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    var body: some View {
        let following = favorites.follows(teamID: team.id, leagueKey: team.leagueKey)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                HStack(spacing: 30) {
                    SportsLogo(url: team.logoURL, name: team.name, size: 150)
                    VStack(alignment: .leading, spacing: 14) {
                        Text(team.name).font(.harborTitle).foregroundStyle(theme.ink).lineLimit(1)
                        if let league = SportsLeagueCatalog.league(key: team.leagueKey) {
                            Text(league.name).font(.harborBody).foregroundStyle(theme.inkMuted)
                        }
                        HStack(spacing: 18) {
                            Button { favorites.toggle(team: team) } label: {
                                Label(following ? "Following" : "Follow", systemImage: following ? "star.fill" : "star")
                            }
                            .buttonStyle(HarborButtonStyle(following ? .secondary : .primary))
                            if let league = SportsLeagueCatalog.league(key: team.leagueKey) {
                                Button { navigate(SportsRoutes.standings(leagueTag: league.tag, highlight: [team.id])) } label: {
                                    Label("Standings", systemImage: "list.number")
                                }
                                .buttonStyle(HarborButtonStyle(.secondary))
                            }
                        }
                    }
                }
                .padding(.horizontal, Metrics.gutter)
                .focusSection()
                if let profile { SportsTeamFactsStrip(profile: profile) }

                switch state {
                case .idle, .loading:
                    RowSkeleton(title: "Fixtures", style: .landscape)
                case .failed(let message):
                    StatusView(symbol: "exclamationmark.triangle", title: "Couldn't load the schedule", message: message, actionTitle: "Try again") {
                        Task { await load() }
                    }
                case .loaded(let games):
                    // The schedule feed leaves out a live game's score; the scoreboard has it.
                    let live = games.filter(\.isLive).map { g in board.today.first { $0.uid == g.uid } ?? g }
                    let next = games.filter { $0.state == .pre }
                    let results = games.filter { $0.state == .post }
                    if !live.isEmpty { SportsGameRail(title: "Live now", games: live) }
                    if !next.isEmpty { SportsGameRail(title: "Fixtures", games: Array(next.prefix(40))) }
                    if !results.isEmpty { SportsGameRail(title: "Results", games: Array(results.prefix(40))) }
                    if games.isEmpty {
                        StatusView(symbol: "calendar", title: "No schedule published", message: "The feed has no games for \(team.name) this season.")
                    }
                }
                if let profile { SportsTeamSquad(profile: profile, league: SportsLeagueCatalog.league(key: team.leagueKey)) }
                SportsTeamMore(team: team)
            }
            .padding(.top, 60)
            .padding(.bottom, 100)
        }
        .background(alignment: .top) {
            if !Studio.on, let color = [profile?.color, profile?.altColor].compactMap({ $0.flatMap(SportsRGB.init(hex:)) }).first(where: { $0.luminance > 0.02 })?.readable.color {
                LinearGradient(colors: [color.opacity(0.5), color.opacity(0.06)], startPoint: .topLeading, endPoint: .trailing)
                    .mask(LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)).frame(height: 560).ignoresSafeArea().allowsHitTesting(false)
            }
        }
        .task(id: team.uid) { await load() }
        .task(id: team.uid) {
            if let league = SportsLeagueCatalog.league(key: team.leagueKey) { profile = try? await SportsESPNClient.shared.profile(team: team, league: league) }
        }
    }

    private func load() async {
        guard let league = SportsLeagueCatalog.league(key: team.leagueKey) else {
            state = .loaded([])
            return
        }
        if state.value == nil { state = .loading }
        do {
            let games = try await SportsESPNClient.shared.schedule(teamID: team.id, league: league)
            if !Task.isCancelled { state = .loaded(games) }
        } catch is CancellationError {
        } catch {
            state = .failed(error.localizedDescription)
        }
    }
}
