import SwiftUI

/// A racing season under the standings: what is next, then every race with its winner. A finished race opens its result.
struct SportsRacingSeasonView: View {
    let leagueTag: String
    let season: SportsRacingSeason
    @Environment(\.theme) private var theme

    var body: some View {
        let now = Date().addingTimeInterval(-4 * 3600)
        let coming = season.races.filter { $0.winner.isEmpty && ($0.start ?? .distantPast) > now }
        let done = Array(season.races.filter { !$0.winner.isEmpty }.reversed())
        LazyVStack(alignment: .leading, spacing: 30) {
            if !coming.isEmpty { block("Coming up", coming) }
            if !done.isEmpty { block("\(String(season.year)) results", done) }
        }
        .padding(.horizontal, Metrics.gutter)
    }

    private func block(_ title: String, _ races: [SportsRace]) -> some View {
        Group {
            if Studio.on {
                StudioGroup(title) { ForEach(races) { race in SportsRaceRow(race: race, leagueTag: leagueTag, year: season.year) } }
            } else {
                LazyVStack(alignment: .leading, spacing: 8) {
                    Text(title).font(.harborLabel).fontWeight(.bold).foregroundStyle(theme.ink).padding(.horizontal, 28)
                    ForEach(races) { race in SportsRaceRow(race: race, leagueTag: leagueTag, year: season.year) }
                }
            }
        }
        .focusSection()
    }
}

private struct SportsRaceRow: View {
    let race: SportsRace
    let leagueTag: String
    let year: Int
    @Environment(\.navigate) private var navigate

    var body: some View {
        Button {
            if !race.winner.isEmpty { navigate(Route(id: "sports-race:\(leagueTag):\(race.id)") { SportsRaceResultView(race: race, leagueTag: leagueTag, year: year) }) }
        } label: { SportsRaceRowLabel(race: race) }
            .buttonStyle(ListRowButtonStyle(selected: false))
    }
}

private struct SportsRaceRowLabel: View {
    let race: SportsRace
    @Environment(\.rowIsFocused) private var focused
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 2) {
                Text(race.name).font(.harborLabel).lineLimit(1)
                Text(race.place).font(.harborTiny).lineLimit(1).foregroundStyle(focused ? theme.canvas.opacity(0.7) : theme.sportsQuiet)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !race.winner.isEmpty { Text(race.winner).font(.harborCaption).lineLimit(1) }
            if let start = race.start {
                Text(race.winner.isEmpty ? start.formatted(.dateTime.month().day().hour().minute()) : start.formatted(.dateTime.month().day()))
                    .font(.harborCaption).lineLimit(1).frame(minWidth: 140, alignment: .trailing)
            }
        }
    }
}

struct SportsRaceResultView: View {
    let race: SportsRace
    let leagueTag: String
    let year: Int
    @State private var table: SportsStandingsTable?
    @State private var loaded = false

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
                RoomTitle(title: race.name, subtitle: race.place)
                if let table {
                    ForEach(table.groups) { SportsStandingsGroupView(table: table, group: $0).padding(.horizontal, Metrics.gutter) }
                } else if loaded {
                    StatusView(symbol: "flag.checkered", title: "No result yet", message: "The full result isn't out, or it couldn't be loaded.")
                } else {
                    LoadingView(caption: "Loading the result").frame(height: 400)
                }
            }
            .padding(.top, 50)
            .padding(.bottom, 100)
        }
        .task {
            table = await SportsRacing.result(race, leagueTag: leagueTag, year: year)
            loaded = true
        }
    }
}
