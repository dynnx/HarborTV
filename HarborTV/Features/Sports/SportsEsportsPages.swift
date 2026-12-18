import Charts
import SwiftUI

// MARK: - Match

/// One series: where to watch it, the games played with their videos, and how both teams have been doing.
struct SportsEsportsMatchView: View {
    let match: SportsEsportsMatch

    @State private var board = SportsBoardStore.shared
    @State private var store = SportsEsportsStore.shared
    @State private var details: SportsEsportsDetails?
    @State private var stats: [String: SportsLoLGame] = [:]
    @State private var chosen: String?
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    /// The store's copy keeps refreshing; the pushed value is the fallback once it drops off the feed.
    private var shown: SportsEsportsMatch {
        board.esports[match.title]?.matches.first { $0.id == match.id } ?? store.seasons[match.title]?.first { $0.id == match.id } ?? match
    }

    var body: some View {
        let m = shown
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 44) {
                header(m)
                watch(m)
                if let details, !details.games.isEmpty, m.state != .upcoming { games(m, details.games) }
                if !stats.isEmpty { lolStats(m) }
                teams(m)
                meetings(m)
                Text("From \(m.title.sourceName).").font(.harborTiny).foregroundStyle(theme.sportsQuiet).padding(.horizontal, Metrics.gutter)
            }
            .padding(.bottom, 100)
        }
        .ignoresSafeArea(edges: .top)
        .task { await load() }
        .task {
            while !Task.isCancelled, shown.state != .recent {
                try? await Task.sleep(for: SportsBoardStore.esportsInterval)
                await board.refreshEsports()
                await refreshDetails()
            }
        }
    }

    private func load() async {
        async let ranking: Void = store.loadRanking(match.title)
        async let channels: Void = store.refreshChannels()
        await refreshDetails()
        _ = await (ranking, channels)
        await store.loadSeason(match.title)
    }

    private func refreshDetails() async {
        if let fresh = await SportsEsportsClient.details(shown) { details = fresh }
        guard match.title == .lol else { return }
        for game in details?.games ?? [] where game.state == "completed" || game.state == "inProgress" {
            if stats[game.id]?.state == "finished" { continue }
            if let one = await SportsEsportsClient.lolGame(game) { stats[game.id] = one }
        }
    }

    // MARK: Parts

    private func header(_ m: SportsEsportsMatch) -> some View {
        ZStack(alignment: .bottom) {
            SportsEsportsArt(title: m.title)
                .frame(maxWidth: .infinity).frame(height: 620).clipped().opacity(0.5)
            LinearGradient(colors: [theme.canvas.opacity(0.3), theme.canvas], startPoint: .top, endPoint: .bottom)
            VStack(spacing: 24) {
                HStack(spacing: 14) {
                    Text(m.title.name).font(.harborLabel).foregroundStyle(m.title.mark(theme))
                    if !m.eventName.isEmpty { Text(m.eventName).font(.harborLabel).foregroundStyle(theme.ink).lineLimit(1) }
                    SportsEsportsStatus(match: m, large: true)
                }
                HStack(alignment: .center, spacing: 40) {
                    if let first = m.teams.first { side(first, m) }
                    Group {
                        if m.state != .upcoming, m.teams.count > 1, let a = m.teams[0].score, let b = m.teams[1].score {
                            Text("\(a) : \(b)").font(.system(size: Studio.on ? 96 : 112, weight: .sportsHeavy)).monospacedDigit().foregroundStyle(theme.ink)
                        } else { Text("vs").font(Studio.on ? .studio(Studio.titleSize, .medium) : .harborHero).foregroundStyle(theme.sportsQuiet) }
                    }
                    .frame(minWidth: 360)
                    if m.teams.count > 1 { side(m.teams[1], m) }
                }
                Text(info(m)).font(.harborCaption).foregroundStyle(theme.inkMuted)
            }
            .padding(.bottom, 10)
        }
        .frame(height: 620).padding(.horizontal, -Metrics.roomInset)
    }

    private func side(_ team: SportsEsportsTeam, _ m: SportsEsportsMatch) -> some View {
        let club = store.filled(team.club(m.title)), row = store.rankings[m.title]?.row(for: club)
        return VStack(spacing: 12) {
            SportsLogo(url: club.logoURL, name: team.name, size: 160)
            Text(team.name).font(.harborRowTitle).foregroundStyle(theme.ink).lineLimit(2).multilineTextAlignment(.center)
            if team.winner == true, m.state == .recent { Label("Winner", systemImage: "checkmark.circle.fill").font(.harborCaption).foregroundStyle(theme.sportsMark) }
            else if let row { Text("#\(row.rank) in the world").font(.harborCaption).foregroundStyle(theme.inkMuted) }
        }
        .frame(width: 460)
    }

    private func info(_ m: SportsEsportsMatch) -> String {
        var parts: [String] = m.start > Date(timeIntervalSince1970: 0) ? [m.start.formatted(date: .abbreviated, time: .shortened)] : []
        if !m.stage.isEmpty { parts.append(m.stage) }
        if let bestOf = m.bestOf { parts.append("Best of \(bestOf)") }
        if m.title == .dota2, m.state != .upcoming { parts.append("Score is kills") }
        return parts.joined(separator: "  ·  ")
    }

    @ViewBuilder
    private func watch(_ m: SportsEsportsMatch) -> some View {
        let channel = SportsTwitch.channel(for: m), onAir = channel.map { store.liveChannels?.contains($0.login) == true } ?? false
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 18) {
                if m.state != .recent {
                    if m.streams.isEmpty, let channel {
                        Button { SportsHandoff.twitch(channel) { navigate($0) } } label: { Label(onAir ? "Watch live on Twitch" : "\(channel.name) on Twitch", systemImage: "play.fill") }
                            .buttonStyle(HarborButtonStyle(.primary))
                    }
                    ForEach(m.streams.prefix(3), id: \.url) { stream in
                        Button { SportsHandoff.stream(stream) { navigate($0) } } label: {
                            Label("\(stream.platform == .twitch ? "Twitch" : stream.platform == .kick ? "Kick" : "YouTube")\(stream.title.isEmpty ? "" : " · \(stream.title)")", systemImage: "play.fill")
                        }
                        .buttonStyle(HarborButtonStyle(stream == m.streams.first ? .primary : .secondary))
                    }
                }
                if m.state == .recent, let first = details?.games.first(where: { $0.video != nil }), let video = first.video {
                    Button { SportsHandoff.youtube(id: video.youtubeID, start: video.start, title: "\(m.teams.map(\.name).joined(separator: " vs "))") { navigate($0) } } label: {
                        Label("Watch replay", systemImage: "play.fill")
                    }
                    .buttonStyle(HarborButtonStyle(.primary))
                }
                ForEach(m.teams.filter(\.isDecided), id: \.name) { team in
                    let club = store.filled(team.club(m.title)), on = store.follows(club)
                    Button { store.toggle(club) } label: { Label(on ? "Following \(team.name)" : "Follow \(team.name)", systemImage: on ? "star.fill" : "star") }
                        .buttonStyle(HarborButtonStyle(.secondary))
                }
            }
            if m.state != .recent { Text(watchNote(m, channel: channel, onAir: onAir)).font(.harborCaption).foregroundStyle(theme.inkMuted) }
        }
        .padding(.horizontal, Metrics.gutter).focusSection()
    }

    private func watchNote(_ m: SportsEsportsMatch, channel: SportsTwitchChannel?, onAir: Bool) -> String {
        if !m.streams.isEmpty { return "The publisher's streams for this match. They open in their own app." }
        guard let channel else { return "The organiser hasn't listed an official stream for this match." }
        if onAir { return "\(channel.name) is on air now. Opens in the Twitch app." }
        return m.state == .live ? "\(channel.name) isn't on air right now, so this one may be on another channel." : "The official channel for this event. It goes live around match time."
    }

    private func games(_ m: SportsEsportsMatch, _ games: [SportsEsportsGame]) -> some View {
        CardRow(title: "\(m.title.gameWord)s", subtitle: games.contains { $0.video != nil } ? "Opens the video at the start of each one" : nil, items: games, id: \.id, spacing: SportsLook.gap(26)) { game in
            Button {
                if let video = game.video { SportsHandoff.youtube(id: video.youtubeID, start: video.start, title: "\(m.teams.map(\.name).joined(separator: " vs ")), \(m.title.gameWord) \(game.number)") { navigate($0) } }
            } label: {
                ZStack(alignment: .bottomLeading) {
                    RemoteImage(url: game.video.flatMap { URL(string: "https://i.ytimg.com/vi/\($0.youtubeID)/hqdefault.jpg") }, maxPixel: 700, contentMode: .fill) { theme.raised }
                        .frame(width: 340, height: 192).clipped()
                    if Studio.on {
                        HStack(spacing: 10) {
                            StudioBadge(text: "\(m.title.gameWord) \(game.number)", symbol: game.video != nil ? "play.fill" : nil)
                            Spacer(minLength: 0)
                            if game.state == "inProgress" { SportsLivePill() } else if game.video == nil { StudioBadge(text: game.state == "completed" ? "No video yet" : "Not played yet") }
                        }
                        .padding(12)
                    } else {
                        LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .center, endPoint: .bottom)
                        HStack(spacing: 10) {
                            if game.video != nil { Image(systemName: "play.fill") }
                            Text("\(m.title.gameWord) \(game.number)")
                            Spacer()
                            if game.state == "inProgress" { Text("LIVE").foregroundStyle(theme.danger) } else if game.video == nil { Text(game.state == "completed" ? "No video yet" : "Not played yet").font(.harborTiny).foregroundStyle(.white.opacity(0.7)) }
                        }
                        .font(.harborLabel).foregroundStyle(.white).padding(16)
                    }
                }
                .frame(width: 340, height: 192)
            }
            .buttonStyle(CardButtonStyle())
        }
    }

    // MARK: League game stats

    private func lolStats(_ m: SportsEsportsMatch) -> some View {
        let list = (details?.games ?? []).filter { stats[$0.id] != nil }
        let game = list.first { $0.id == chosen } ?? list.last
        return VStack(alignment: .leading, spacing: 20) {
            RowHeader(title: "Game stats", subtitle: "From Riot, about a minute behind")
            HStack(spacing: 14) { ForEach(list) { g in Chip(title: "Game \(g.number)", selected: g.id == game?.id) { chosen = g.id } } }
                .padding(.horizontal, Metrics.gutter).focusSection()
            if let game, let data = stats[game.id] {
                HStack(alignment: .top, spacing: 30) {
                    SportsLoLSide(game: data, side: data.blue, name: name(data.blue, m), other: data.red.gold)
                    SportsLoLSide(game: data, side: data.red, name: name(data.red, m), other: data.blue.gold)
                }
                .padding(.horizontal, Metrics.gutter)
            }
        }
    }

    private func name(_ side: SportsLoLGame.Side, _ m: SportsEsportsMatch) -> String { details?.teams.first { $0.id == side.teamID }?.name ?? m.teams.first?.name ?? "" }

    // MARK: Teams

    @ViewBuilder
    private func teams(_ m: SportsEsportsMatch) -> some View {
        let clubs = m.teams.filter(\.isDecided).map { store.filled($0.club(m.title)) }
        if !clubs.isEmpty {
            CardRow(title: "The teams", items: clubs, id: \.id, spacing: SportsLook.gap(34)) { SportsEsportsTeamTile(club: $0) }
        }
    }

    @ViewBuilder
    private func meetings(_ m: SportsEsportsMatch) -> some View {
        let clubs = m.teams.filter(\.isDecided).map { $0.club(m.title) }
        if clubs.count == 2 {
            let past = store.recent(m.title).filter { $0.id != m.id && $0.involves(clubs[0]) && $0.involves(clubs[1]) }
            if !past.isEmpty { SportsEsportsRail(name: "Past meetings", subtitle: "This season", matches: past) }
        }
    }
}

/// One side of a League game: totals, then each player's champion and score line.
struct SportsLoLSide: View {
    let game: SportsLoLGame
    let side: SportsLoLGame.Side
    let name: String
    let other: Int
    @Environment(\.theme) private var theme

    var body: some View {
        SportsFocusBlock {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .firstTextBaseline) {
                    Text(name).font(.harborRowTitle).foregroundStyle(theme.ink).lineLimit(1)
                    Spacer()
                    Text("\(side.kills)").font(.system(size: 44, weight: .sportsHeavy)).monospacedDigit().foregroundStyle(theme.ink)
                    Text("kills").font(.harborTiny).foregroundStyle(theme.inkMuted)
                }
                HStack(spacing: 30) {
                    fact("Gold", "\(String(format: "%.1f", Double(side.gold) / 1000))k", better: side.gold > other)
                    fact("Towers", "\(side.towers)"); fact("Dragons", "\(side.dragons.count)"); fact("Barons", "\(side.barons)")
                }
                ForEach(side.players) { p in
                    HStack(spacing: 14) {
                        RemoteImage(url: game.icon(p.champion), maxPixel: 96, contentMode: .fill) { theme.raised }.frame(width: 46, height: 46).clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .accessibilityLabel(p.champion)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(p.name).font(.harborCaption).foregroundStyle(theme.ink).lineLimit(1)
                            Text("\(p.champion.replacingOccurrences(of: "(?<=[a-z])(?=[A-Z])", with: " ", options: .regularExpression)) · level \(p.level)").font(.system(size: Studio.on ? Studio.microSize : 16)).foregroundStyle(theme.sportsQuiet).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Text("\(p.kills)/\(p.deaths)/\(p.assists)").font(.harborLabel).monospacedDigit().foregroundStyle(theme.ink)
                        Text("\(p.creeps) CS").font(.harborTiny).monospacedDigit().foregroundStyle(theme.inkMuted).frame(width: 86, alignment: .trailing)
                    }
                }
            }
        }
    }

    private func fact(_ label: String, _ value: String, better: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.harborLabel).fontWeight(Studio.on ? (better ? .semibold : .regular) : .bold).monospacedDigit().foregroundStyle(better && !Studio.on ? theme.accent : theme.ink)
            Text(label).font(.system(size: Studio.on ? Studio.microSize : 16)).foregroundStyle(theme.sportsQuiet)
        }
    }
}

// MARK: - Team

struct SportsEsportsTeamView: View {
    let club: SportsEsportsClub
    @State private var store = SportsEsportsStore.shared
    @State private var players: [SportsEsportsPlayer] = []
    @State private var dota: [SportsEsportsMatch] = []
    @State private var loaded = false
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    var body: some View {
        let team = store.filled(club), row = store.rankings[club.title]?.row(for: club)
        let coming = store.matches(club.title).filter { $0.involves(club) && $0.state != .recent }.sorted { $0.start < $1.start }
        let results = club.title == .dota2 ? dota : store.results(for: club)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 44) {
                header(team, row, results)
                if !coming.isEmpty { SportsEsportsRail(name: "Next matches", matches: coming) }
                if !players.isEmpty { roster } else if let names = row?.roster, !names.isEmpty { nameRail(names) }
                if !results.isEmpty { SportsEsportsRail(name: "Results", subtitle: club.title == .dota2 ? "Scores are kills" : "This season", matches: Array(results.prefix(40))) }
                if let row, row.history.count > 2 { trend(row) }
                if let row, !row.finishes.isEmpty { finishes(row) }
                if loaded, coming.isEmpty, results.isEmpty {
                    Text("No matches published for \(team.name) right now.").font(.harborBody).foregroundStyle(theme.inkMuted).padding(.horizontal, Metrics.gutter)
                }
            }
            .padding(.bottom, 100)
        }
        .ignoresSafeArea(edges: .top)
        .task {
            await store.loadRanking(club.title)
            async let people = SportsEsportsClient.roster(await withID())
            async let games = SportsEsportsClient.dotaResults(store.filled(club))
            players = await people; dota = await games
            await store.loadSeason(club.title)
            if players.isEmpty { players = await SportsEsportsClient.roster(await withID()) }
            loaded = true
        }
    }

    /// Schedules leave out team ids; a match page has them.
    private func withID() async -> SportsEsportsClub {
        var team = store.filled(club)
        if team.teamID.isEmpty, club.title.isRiot, let match = store.matches(club.title).first(where: { $0.involves(club) }), let details = await SportsEsportsClient.details(match) {
            team.teamID = details.teams.first { SportsEsportsClub.key($0.name) == club.key }?.id ?? ""
        }
        return team
    }

    private func header(_ team: SportsEsportsClub, _ row: SportsEsportsRanking.Row?, _ results: [SportsEsportsMatch]) -> some View {
        let on = store.follows(club)
        return ZStack(alignment: .bottomLeading) {
            if Studio.on {
                Color.clear
            } else {
                LinearGradient(colors: [(SportsRGB(hex: club.title.accentHex)?.backdrop.color ?? theme.raised).opacity(0.75), theme.canvas.opacity(0)], startPoint: .topLeading, endPoint: .bottomTrailing)
                LinearGradient(colors: [.clear, theme.canvas], startPoint: .center, endPoint: .bottom)
            }
            HStack(alignment: .center, spacing: 50) {
                SportsLogo(url: team.logoURL, name: team.name, size: 230)
                VStack(alignment: .leading, spacing: 16) {
                    Text([club.title.name, team.region].filter { !$0.isEmpty }.joined(separator: " · ")).font(.harborLabel).foregroundStyle(club.title.mark(theme))
                    Text(team.name).font(.harborHero).foregroundStyle(theme.ink).lineLimit(1).minimumScaleFactor(0.5)
                    if let row {
                        HStack(spacing: 44) {
                            LabeledFact(label: "World rank", value: "#\(row.rank)")
                            LabeledFact(label: "Points", value: "\(row.points)")
                            if let w = row.wins, let l = row.losses { LabeledFact(label: club.title == .dota2 ? "All time" : "Season", value: "\(w) won, \(l) lost") }
                        }
                    }
                    HStack(spacing: 22) {
                        Button { store.toggle(team) } label: { Label(on ? "Following" : "Follow", systemImage: on ? "star.fill" : "star") }.buttonStyle(HarborButtonStyle(on ? .secondary : .primary))
                        Button { navigate(SportsRoutes.esportsRanking(club.title)) } label: { Label("Rankings", systemImage: "list.number") }.buttonStyle(HarborButtonStyle(.secondary))
                        SportsEsportsForm(club: club, results: Array(results.prefix(5)))
                    }
                }
            }
            .padding(.horizontal, Metrics.gutter + Metrics.roomInset).padding(.bottom, 20)
        }
        .frame(height: 520).padding(.horizontal, -Metrics.roomInset).focusSection()
    }

    private var roster: some View {
        CardRow(title: "Roster", items: players, id: \.id, spacing: SportsLook.gap(28)) { player in
            SportsFocusBlock {
                VStack(spacing: 10) {
                    RemoteImage(url: player.imageURL, maxPixel: 360, contentMode: .fit) { Image(systemName: "person.fill").font(.system(size: Studio.on ? 54 : 70)).foregroundStyle(theme.inkSubtle) }
                        .frame(width: 190, height: 170)
                    Text(player.name).font(.harborLabel).fontWeight(.sportsBold).foregroundStyle(theme.ink).lineLimit(1).minimumScaleFactor(0.7)
                    Text([player.realName, player.role.capitalized].first { !$0.isEmpty } ?? " ").font(.harborTiny).foregroundStyle(theme.inkMuted).lineLimit(1)
                }
                .frame(width: 190)
            }
            .frame(width: 234)
        }
    }

    private func nameRail(_ names: [String]) -> some View {
        CardRow(title: "Roster", items: names, id: \.self, spacing: SportsLook.gap(24)) { name in
            SportsFocusBlock { Text(name).font(.harborLabel).fontWeight(.sportsBold).foregroundStyle(theme.ink).frame(width: 190, height: 60) }.frame(width: 234)
        }
    }

    private func trend(_ row: SportsEsportsRanking.Row) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            RowHeader(title: "Ranking points", subtitle: store.rankings[club.title]?.source)
            SportsFocusBlock {
                Chart(row.history, id: \.date) { point in
                    LineMark(x: .value("Date", point.date), y: .value("Points", point.points)).interpolationMethod(.monotone).lineStyle(StrokeStyle(lineWidth: 5, lineCap: .round))
                }
                .foregroundStyle(Studio.on ? theme.ink : club.title.accent)
                .chartYScale(domain: .automatic(includesZero: false))
                .chartXAxis { AxisMarks(values: .stride(by: .month)) { AxisValueLabel(format: .dateTime.month(.abbreviated)).font(.harborTiny) } }
                .chartYAxis { AxisMarks(values: .automatic(desiredCount: 3)) { AxisGridLine(); AxisValueLabel().font(.harborTiny) } }
                .frame(height: 260).padding(.vertical, 12)
            }
            .padding(.horizontal, Metrics.gutter)
        }
    }

    private func finishes(_ row: SportsEsportsRanking.Row) -> some View {
        CardRow(title: "Events this year", items: row.finishes, id: \.id, spacing: SportsLook.gap(26)) { finish in
            SportsFocusBlock {
                VStack(alignment: .leading, spacing: 8) {
                    Text(Self.ordinal(finish.place)).font(.system(size: Studio.on ? Studio.titleSize : 46, weight: .sportsHeavy)).foregroundStyle(finish.place == 1 ? theme.sportsMark : theme.ink)
                    Text(finish.event).font(.harborCaption).foregroundStyle(theme.ink).lineLimit(2, reservesSpace: true)
                    Text("of \(finish.teams) · \(finish.wins) won, \(finish.losses) lost").font(.harborTiny).foregroundStyle(theme.inkMuted)
                }
                .frame(width: 290, alignment: .leading)
            }
            .frame(width: 334)
        }
    }

    static func ordinal(_ n: Int) -> String {
        let f = NumberFormatter(); f.numberStyle = .ordinal
        return f.string(from: n as NSNumber) ?? "\(n)"
    }
}

// MARK: - Ranking

struct SportsEsportsRankingView: View {
    @State var title: SportsEsportsTitle
    @State private var region: String?
    @State private var store = SportsEsportsStore.shared
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    var body: some View {
        let ranking = store.rankings[title]
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 26) {
                RoomTitle(title: "\(title.name) rankings", subtitle: ranking.map { r in [r.source, r.updated.map { "updated \($0.formatted(date: .abbreviated, time: .omitted))" }].compactMap { $0 }.joined(separator: ", ") })
                SportsEsportsTitleChips(title: $title).onChange(of: title) { region = nil }
                if let regions = ranking?.regions, regions.count > 1 {
                    ScrollView(.horizontal) {
                        HStack(spacing: 14) {
                            Chip(title: "World", selected: region == nil) { region = nil }
                            ForEach(regions, id: \.self) { r in Chip(title: r, selected: region == r) { region = r } }
                        }
                        .padding(.horizontal, Metrics.gutter).padding(.vertical, 14)
                    }
                    .scrollClipDisabled().focusSection()
                }
                if let ranking {
                    LazyVStack(spacing: 10) {
                        ForEach(ranking.rows.filter { region == nil || $0.club.region == region }) { row in
                            Button { navigate(SportsRoutes.esportsTeam(store.filled(row.club))) } label: { SportsEsportsRankLabel(row: row) }.buttonStyle(ListRowButtonStyle(selected: store.follows(row.club)))
                        }
                    }
                    .padding(.horizontal, Metrics.gutter).focusSection()
                } else if store.rankingFailed.contains(title) {
                    StatusView(symbol: "wifi.exclamationmark", title: !title.hasRanking ? "No ranking for this game" : "Couldn't load the ranking", message: !title.hasRanking ? "Nobody publishes one Harbor can read yet." : "The site that publishes it did not answer.", actionTitle: "Try again") { Task { await store.loadRanking(title) } }
                } else { LoadingView(caption: "Loading rankings").frame(height: 400) }
            }
            .padding(.top, 50).padding(.bottom, 100)
        }
        .task(id: title) { await store.loadRanking(title) }
    }
}

struct SportsEsportsTitleChips: View {
    @Binding var title: SportsEsportsTitle
    var every = false
    /// The games the viewer picked, plus the one open now. The team picker offers every game.
    private var titles: [SportsEsportsTitle] {
        let picked = SportsBoardStore.shared.esportsTitles
        return SportsEsportsTitle.allCases.filter { every || picked.isEmpty || picked.contains($0) || $0 == title }
    }
    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 14) { ForEach(titles) { t in Chip(title: t.name, selected: title == t) { title = t } } }
                .padding(.horizontal, Metrics.gutter).padding(.vertical, 14)
        }
        .scrollClipDisabled().focusSection()
    }
}

private struct SportsEsportsRankLabel: View {
    let row: SportsEsportsRanking.Row
    @State private var store = SportsEsportsStore.shared
    @Environment(\.rowIsFocused) private var focused
    @Environment(\.theme) private var theme

    var body: some View {
        let quiet = focused ? theme.canvas.opacity(0.7) : theme.inkMuted
        HStack(spacing: 24) {
            Text("\(row.rank)").font(.system(size: Studio.on ? 30 : 34, weight: .sportsHeavy)).monospacedDigit().frame(width: 70, alignment: .trailing)
            ZStack(alignment: .leading) { Color.clear; SportsRankChange(change: row.change) }.font(.harborTiny).frame(width: 64, height: 30)
            SportsLogo(url: store.filled(row.club).logoURL, name: row.club.name, size: 54)
                .padding(5).background(focused ? Color.black.opacity(0.82) : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(row.club.name).font(.harborLabel).fontWeight(.semibold).lineLimit(1)
                let detail = row.club.region.isEmpty ? row.roster.joined(separator: ", ") : row.club.region
                if !detail.isEmpty { Text(detail).font(.harborTiny).foregroundStyle(quiet).lineLimit(1) }
            }
            Spacer(minLength: 20)
            if store.follows(row.club) { Image(systemName: "star.fill") }
            if let w = row.wins, let l = row.losses { Text("\(w)–\(l)").font(.harborCaption).monospacedDigit().foregroundStyle(quiet).frame(width: 150, alignment: .trailing) }
            Text("\(row.points)").font(.harborLabel).fontWeight(.sportsBold).monospacedDigit().frame(width: 100, alignment: .trailing)
        }
    }
}

// MARK: - Schedule

struct SportsEsportsScheduleView: View {
    @State var title: SportsEsportsTitle
    @State private var results = false
    @State private var mine = false
    @State private var store = SportsEsportsStore.shared
    @State private var board = SportsBoardStore.shared
    @Environment(\.theme) private var theme

    var body: some View {
        let days = results ? [] : store.days(title, followedOnly: mine)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 34) {
                RoomTitle(title: "\(title.name) schedule", subtitle: title.isRiot ? "Every published match, in your time" : "Matches from \(title.sourceName)")
                SportsEsportsTitleChips(title: $title)
                HStack(spacing: 14) {
                    if Studio.on {
                        StudioSegments(options: [(false, "Coming up"), (true, "Results")], selection: $results)
                    } else {
                        Chip(title: "Coming up", selected: !results) { results = false }
                        Chip(title: "Results", selected: results) { results = true }
                    }
                    if store.teams.contains(where: { $0.title == title }) { Chip(title: "Only my teams", symbol: Studio.on ? nil : "star.fill", selected: mine) { mine.toggle() }.padding(.leading, 20) }
                }
                .padding(.horizontal, Metrics.gutter).focusSection()
                if results {
                    let past = Dictionary(grouping: store.recent(title).filter { !mine || store.follows($0) }) { Calendar.current.startOfDay(for: $0.start) }.sorted { $0.key > $1.key }
                    ForEach(past.prefix(40), id: \.key) { day, list in SportsEsportsRail(name: SportsFormat.day(day), matches: list) }
                    if past.isEmpty { empty("No results published") }
                } else {
                    ForEach(days) { day in
                        if day.matches.isEmpty {
                            SportsFocusBlock {
                                HStack(alignment: .firstTextBaseline, spacing: 24) {
                                    Text(SportsFormat.day(day.date)).font(.harborLabel).fontWeight(.sportsBold).foregroundStyle(theme.ink).frame(width: 190, alignment: .leading)
                                    Text(day.undecided.joined(separator: "\n")).font(.harborCaption).foregroundStyle(theme.inkMuted)
                                }
                            }
                            .padding(.horizontal, Metrics.gutter)
                        } else {
                            SportsEsportsRail(name: SportsFormat.day(day.date), subtitle: day.undecided.isEmpty ? nil : day.undecided.joined(separator: "; "), matches: day.matches)
                        }
                    }
                    if days.isEmpty { empty(mine ? "Nothing scheduled for your teams" : "Nothing scheduled") }
                }
            }
            .padding(.top, 50).padding(.bottom, 100)
        }
        .task(id: title) { if !board.esportsLoaded { await board.refreshEsports() }; await store.loadSeason(title) }
    }

    @ViewBuilder private func empty(_ text: String) -> some View {
        if title.isRiot, store.seasons[title] == nil { LoadingView(caption: "Loading the season").frame(height: 300) } else { StatusView(symbol: "calendar", title: text) }
    }
}

// MARK: - Event

struct SportsEsportsEventView: View {
    let event: SportsEsportsTournament
    @State private var state: Loadable<[SportsEsportsTable]> = .idle
    @State private var chosen: String?
    @State private var store = SportsEsportsStore.shared
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
                RoomTitle(title: event.name, subtitle: "\(event.title.name) · \(event.start.formatted(date: .abbreviated, time: .omitted)) to \(event.end.formatted(date: .abbreviated, time: .omitted))")
                switch state {
                case .idle, .loading: LoadingView(caption: "Loading").frame(height: 400)
                case .failed(let message): StatusView(symbol: "wifi.exclamationmark", title: "Couldn't load this event", message: message, actionTitle: "Try again") { Task { await load() } }
                case .loaded(let sections):
                    if sections.isEmpty { StatusView(symbol: "calendar.badge.clock", title: "Not drawn yet", message: "Groups and brackets appear here once Riot publishes them.") }
                    if sections.count > 1 {
                        ScrollView(.horizontal) {
                            HStack(spacing: 14) { ForEach(sections) { s in Chip(title: s.label, selected: s.id == (chosen ?? sections[0].id)) { chosen = s.id } } }
                                .padding(.horizontal, Metrics.gutter).padding(.vertical, 14)
                        }
                        .scrollClipDisabled().focusSection()
                    }
                    if let section = sections.first(where: { $0.id == chosen }) ?? sections.first {
                        if !section.rows.isEmpty { table(section) }
                        if !section.columns.isEmpty { bracket(section) }
                    }
                }
            }
            .padding(.top, 50).padding(.bottom, 100)
        }
        .task { await load(); await store.loadSeason(event.title) }
    }

    private func load() async {
        state = .loading
        do { state = .loaded(try await SportsEsportsClient.sections(event)) } catch { if !Task.isCancelled { state = .failed("Riot's site did not answer.") } }
    }

    private func table(_ section: SportsEsportsTable) -> some View {
        SportsRowGroup(spacing: 10, lazy: true) {
            ForEach(Array(section.rows.enumerated()), id: \.offset) { _, row in
                Button { navigate(SportsRoutes.esportsTeam(store.filled(row.club))) } label: { SportsEsportsTableLabel(row: row) }.buttonStyle(ListRowButtonStyle(selected: store.follows(row.club)))
            }
        }
        .frame(maxWidth: 1200).padding(.horizontal, Metrics.gutter).focusSection()
    }

    private func bracket(_ section: SportsEsportsTable) -> some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 46) {
                ForEach(Array(section.columns.enumerated()), id: \.offset) { _, column in
                    VStack(alignment: .leading, spacing: 34) {
                        ForEach(Array(column.enumerated()), id: \.offset) { _, cell in
                            VStack(alignment: .leading, spacing: 18) {
                                Text(cell.name).font(.harborCaption).foregroundStyle(theme.inkMuted)
                                ForEach(cell.matches) { match in
                                    let full = dated(match)
                                    SportsEsportsCard(match: full, compact: true) { navigate(SportsRoutes.esports(full)) }
                                }
                            }
                        }
                    }
                    .focusSection()
                }
            }
            .padding(.horizontal, Metrics.gutter).padding(.vertical, 24)
        }
        .scrollClipDisabled()
    }

    /// Brackets leave out times; the season schedule has them.
    private func dated(_ match: SportsEsportsMatch) -> SportsEsportsMatch {
        var out = match
        out.stage = ""
        if let known = store.seasons[event.title]?.first(where: { $0.matchID == match.matchID }) { out.start = known.start; out.bestOf = known.bestOf; out.leagueSlug = known.leagueSlug }
        return out
    }
}

private struct SportsEsportsTableLabel: View {
    let row: SportsEsportsTable.Row
    @Environment(\.rowIsFocused) private var focused
    var body: some View {
        HStack(spacing: 24) {
            Text("\(row.place)").font(.system(size: Studio.on ? 28 : 30, weight: .sportsHeavy)).monospacedDigit().frame(width: 50, alignment: .trailing)
            SportsLogo(url: row.club.logoURL, name: row.club.name, size: 50).padding(5).background(focused ? Color.black.opacity(0.82) : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            Text(row.club.name).font(.harborLabel).fontWeight(.semibold).lineLimit(1)
            Spacer()
            Text("\(row.wins) won, \(row.losses) lost").font(.harborCaption).monospacedDigit()
        }
    }
}

// MARK: - Add teams

struct SportsEsportsPickerView: View {
    @State var title: SportsEsportsTitle
    @State private var region: String?
    @State private var store = SportsEsportsStore.shared
    @Environment(\.theme) private var theme

    private var columns: [GridItem] { Array(repeating: GridItem(.fixed(250), spacing: 30), count: StudioMenu.columns) }

    var body: some View {
        let clubs = store.clubs(title)
        let regions = store.rankings[title]?.regions ?? []
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                RoomTitle(title: "Add esports teams", subtitle: store.teams.isEmpty ? "Press a team to follow it" : "\(store.teams.count) followed: \(store.teams.map(\.name).joined(separator: ", "))")
                SportsEsportsTitleChips(title: $title, every: true).onChange(of: title) { region = nil }
                if regions.count > 1 {
                    ScrollView(.horizontal) {
                        HStack(spacing: 14) {
                            Chip(title: "All regions", selected: region == nil) { region = nil }
                            ForEach(regions, id: \.self) { r in Chip(title: r, selected: region == r) { region = r } }
                        }
                        .padding(.horizontal, Metrics.gutter).padding(.vertical, 14)
                    }
                    .scrollClipDisabled().focusSection()
                }
                if clubs.isEmpty { LoadingView(caption: "Loading teams").frame(height: 400) }
                LazyVGrid(columns: columns, alignment: .leading, spacing: 36) {
                    ForEach(clubs.filter { region == nil || $0.region == region }) { SportsEsportsFollowTile(club: $0, width: 250) }
                }
                .padding(.horizontal, Metrics.gutter).focusSection()
            }
            .padding(.top, 50).padding(.bottom, 100)
        }
        .task(id: title) { store.learnLogos(); await store.loadRanking(title) }
    }
}
