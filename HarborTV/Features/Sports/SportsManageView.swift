import SwiftUI

/// Choose what fills the scoreboard: followed leagues by sport, followed teams, and esports titles.
struct SportsManageView: View {
    @State private var favorites = SportsFavoritesStore.shared
    @State private var settings = AppSettings.shared
    /// "page", "esports", or a sport.
    @State private var group = "page"

    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 34) {
                RoomTitle(title: "Customize Sports",
                          subtitle: "\(favorites.leagueKeys.count) \(favorites.leagueKeys.count == 1 ? "league" : "leagues") · \(followed) \(followed == 1 ? "team" : "teams") followed")

                if !favorites.teams.isEmpty {
                    CardRow(title: "Your teams", items: favorites.teams, id: \.uid, spacing: 30) { team in
                        VStack(spacing: 12) {
                            Button { navigate(SportsRoutes.team(team)) } label: {
                                SportsLogo(url: team.logoURL, name: team.name, size: 120).padding(24)
                                    .background(theme.surface)
                            }
                            .buttonStyle(CardButtonStyle())
                            .contextMenu {
                                Button("Unfollow", role: .destructive) { favorites.toggle(team: team) }
                            }
                            Text(team.name).font(.harborCaption).foregroundStyle(theme.inkMuted).lineLimit(1).frame(width: 190)
                        }
                    }
                }

                ScrollView(.horizontal) {
                    LazyHStack(spacing: 14) {
                        Chip(title: "This page", symbol: "rectangle.grid.1x2", selected: group == "page") { group = "page" }
                        ForEach(SportsLeagueCatalog.populatedGroups) { g in
                            let count = SportsLeagueCatalog.leagues(in: g.key).filter { favorites.follows(league: $0.key) }.count
                            Chip(title: count > 0 ? "\(g.name) · \(count)" : g.name, symbol: g.symbol, selected: group == g.key) { group = g.key }
                        }
                        Chip(title: "Esports", symbol: "gamecontroller.fill", selected: group == "esports") { group = "esports" }
                    }
                    .padding(.horizontal, Metrics.gutter)
                    .padding(.vertical, 14)
                }
                .scrollClipDisabled()
                .focusSection()

                if group == "page" { pageList } else if group == "esports" { esportsList } else { leagueList }

                if group != "page" { Button { favorites.resetLeagues() } label: { Label("Reset to Harbor's default leagues", systemImage: "arrow.counterclockwise") }
                    .buttonStyle(HarborButtonStyle(.ghost, compact: true))
                    .padding(.horizontal, Metrics.gutter)
                    .focusSection() }
            }
            .padding(.top, 50)
            .padding(.bottom, 100)
        }
    }

    private var followed: Int { favorites.teams.count + SportsEsportsStore.shared.teams.count }

    private var pageList: some View {
        let sports = SportsBoardStore.shared.esportsTitles.map(\.shortName) + SportsLeagueCatalog.populatedGroups.filter { favorites.groups.contains($0.key) }.map(\.name)
        return LazyVStack(spacing: 12) {
            Button { navigate(SportsRoutes.choose) } label: {
                ListRowLabel(symbol: "checklist", title: "Sports you watch", detail: sports.isEmpty ? "Nothing picked yet" : sports.joined(separator: ", "), showsChevron: true)
            }
            .buttonStyle(ListRowButtonStyle())
            ToggleRow(symbol: "star", title: "Only my teams", detail: "Leaves out every game without a team you follow", isOn: Binding(get: { favorites.onlyMyTeams }, set: { favorites.onlyMyTeams = $0 }))
            ForEach(SportsCalendarSport.allCases, id: \.self) { sport in
                ToggleRow(symbol: sport.symbol, title: sport.title, detail: "The season calendar, with reminders", isOn: Binding(get: { favorites.watches(sport) }, set: { favorites.setWatches(sport, $0) }))
            }
            let shown = SportsSettings.shared
            ToggleRow(symbol: "eye.slash", title: "Hide scores", detail: "Covers scores and results until you ask for them", isOn: Binding(get: { shown.hidesScores }, set: { shown.hidesScores = $0 }))
            if shown.oddsAllowed {
                ToggleRow(symbol: "percent", title: "Show betting odds", detail: "The lines ESPN lists with a game, under Facts", isOn: Binding(get: { shown.showsOdds }, set: { shown.showsOdds = $0 }))
                ToggleRow(symbol: "chart.pie", title: "Prediction market percentages", detail: "What people on Polymarket expect, under Facts", isOn: Binding(get: { shown.showsMarketOdds }, set: { shown.showsMarketOdds = $0 }))
            }
            ForEach(SportsPageRow.allCases) { row in
                ToggleRow(title: row.name, isOn: Binding(get: { favorites.shows(row) }, set: { favorites.set(row, shown: $0) }))
            }
        }
        .padding(.horizontal, Metrics.gutter)
        .focusSection()
    }

    private var leagueList: some View {
        LazyVStack(spacing: 12) {
            ForEach(SportsLeagueCatalog.leagues(in: group)) { league in
                let following = favorites.follows(league: league.key)
                let teams = favorites.teams.filter { $0.leagueKey == league.key }.count
                HStack(spacing: 14) {
                    Button { favorites.toggle(league: league.key) } label: {
                        SportsLeagueRowLabel(league: league, following: following)
                    }
                    .buttonStyle(ListRowButtonStyle())
                    if !SportsLeagueCatalog.fieldGroups.contains(league.group), league.group != "combat", league.group != "tennis" {
                        Button { navigate(SportsRoutes.teamPicker(league)) } label: {
                            Label(teams > 0 ? "Teams · \(teams)" : "Teams", systemImage: "person.3")
                        }
                        .buttonStyle(HarborButtonStyle(.secondary, compact: true))
                    }
                }
            }
        }
        .padding(.horizontal, Metrics.gutter)
        .focusSection()
    }

    private var esportsList: some View {
        LazyVStack(spacing: 12) {
            Button { navigate(SportsRoutes.esportsPicker(nil)) } label: {
                let count = SportsEsportsStore.shared.teams.count
                ListRowLabel(symbol: "star", title: "Esports teams", detail: "Follow teams in VALORANT, League, Counter-Strike and Dota", value: count > 0 ? "\(count) followed" : nil, showsChevron: true)
            }
            .buttonStyle(ListRowButtonStyle())
            ForEach(SportsEsportsTitle.allCases) { title in
                let on = settings[.sportsEsportsTitles].contains(title.rawValue)
                Button {
                    var titles = settings[.sportsEsportsTitles]
                    if on { titles.removeAll { $0 == title.rawValue } } else { titles.append(title.rawValue) }
                    settings[.sportsEsportsTitles] = titles
                } label: {
                    ListRowLabel(symbol: "gamecontroller", title: title.name, detail: "Schedule from \(title.sourceName)", checked: on)
                }
                .buttonStyle(ListRowButtonStyle())
            }
        }
        .padding(.horizontal, Metrics.gutter)
        .focusSection()
    }
}

private struct SportsLeagueRowLabel: View {
    let league: SportsLeague
    let following: Bool
    @Environment(\.rowIsFocused) private var focused

    var body: some View {
        HStack(spacing: 20) {
            SportsLogo(url: league.logoURL, name: league.name, size: 44)
            Text(league.name).font(.harborLabel).lineLimit(1)
            Spacer(minLength: 12)
            Image(systemName: following ? "checkmark.circle.fill" : "circle").font(.system(size: 28))
                .opacity(following ? 1 : 0.45)
        }
    }
}

/// Follow teams from one league.
struct SportsTeamPickerView: View {
    let league: SportsLeague

    @State private var state: Loadable<[SportsTeam]> = .idle
    @State private var favorites = SportsFavoritesStore.shared
    @Environment(\.theme) private var theme

    private let columns = Array(repeating: GridItem(.fixed(250), spacing: 30), count: 6)

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 34) {
                RoomTitle(title: league.name, subtitle: "Choose teams to follow")
                switch state {
                case .idle, .loading:
                    LoadingView(caption: "Loading teams").frame(height: 400)
                case .failed(let message):
                    StatusView(symbol: "exclamationmark.triangle", title: "Couldn't load teams", message: message, actionTitle: "Try again") {
                        Task { await load() }
                    }
                case .loaded(let teams):
                    if teams.isEmpty {
                        StatusView(symbol: "person.3", title: "No teams published", message: "The feed lists no teams for \(league.name).")
                    } else {
                        LazyVGrid(columns: columns, alignment: .leading, spacing: 36) {
                            ForEach(teams, id: \.uid) { team in
                                let following = favorites.follows(teamID: team.id, leagueKey: team.leagueKey)
                                VStack(spacing: 12) {
                                    Button { favorites.toggle(team: team) } label: {
                                        SportsLogo(url: team.logoURL, name: team.name, size: 130)
                                            .frame(width: 250, height: 190)
                                            .background(theme.surface)
                                            .overlay(alignment: .topTrailing) {
                                                if following {
                                                    Image(systemName: "star.fill").font(.system(size: 26)).foregroundStyle(theme.accent).padding(14)
                                                }
                                            }
                                    }
                                    .buttonStyle(CardButtonStyle())
                                    .accessibilityLabel("\(team.name), \(following ? "following" : "not following")")
                                    Text(team.name).font(.harborCaption).foregroundStyle(following ? theme.ink : theme.inkMuted)
                                        .lineLimit(1).frame(width: 250)
                                }
                            }
                        }
                        .padding(.horizontal, Metrics.gutter)
                        .focusSection()
                    }
                }
            }
            .padding(.top, 50)
            .padding(.bottom, 100)
        }
        .task { await load() }
    }

    private func load() async {
        if state.value == nil { state = .loading }
        do {
            let teams = try await SportsESPNClient.shared.teams(in: league)
            if !Task.isCancelled { state = .loaded(teams.sorted { $0.name.localizedCompare($1.name) == .orderedAscending }) }
        } catch is CancellationError {
        } catch {
            state = .failed(error.localizedDescription)
        }
    }
}
