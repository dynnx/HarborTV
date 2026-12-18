import SwiftUI

// The match centre's pictures: ground, shots, drives, pressure, win chance, form. The drawings themselves are in
// SportsDrawings.swift, shared with Harbor for iPhone; this file lays them out for a television and its remote.

extension HarborTheme {
    func sportsStyle(_ game: SportsGame, scale: CGFloat = 1.9) -> SportsDrawStyle {
        SportsDrawStyle(ink: ink, muted: inkMuted, panel: surface, tint: SportsTint(game), scale: scale)
    }
}

/// A row that reports when the remote lands on it, so the picture beside it can point at the same play.
struct SportsPickRow<Content: View>: View {
    var onFocus: () -> Void
    @ViewBuilder var content: () -> Content
    @Environment(\.theme) private var theme
    @FocusState private var focused: Bool

    var body: some View {
        if Studio.on {
            content()
                .padding(.horizontal, 20).padding(.vertical, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.surface, in: RoundedRectangle(cornerRadius: Studio.cardRadius, style: .continuous))
                .focusable(true)
                .focused($focused)
                .onChange(of: focused) { _, now in if now { onFocus() } }
                .studioFocus(focused, scale: 1)
                .zIndex(focused ? 1 : 0)
        } else {
            classic
        }
    }

    private var classic: some View {
        content()
            .padding(.horizontal, 18).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(focused ? theme.raised : theme.surface.opacity(0.55), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(focused ? theme.ink.opacity(0.8) : .clear, lineWidth: 3))
            .focusable(true)
            .focused($focused)
            .onChange(of: focused) { _, now in if now { onFocus() } }
    }
}

/// Lets the remote rest on a picture: down then moves on to the next section instead of through the whole list beside it.
private struct SportsPictureFocus: ViewModifier {
    var onFocus: () -> Void
    @Environment(\.theme) private var theme
    @FocusState private var focused: Bool
    func body(content: Content) -> some View {
        content
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(focused ? theme.ink.opacity(Studio.on ? 1 : 0.8) : .clear, lineWidth: 4).padding(Studio.on ? -9 : -8))
            .focusable(true)
            .focused($focused)
            .onChange(of: focused) { _, now in if now { onFocus() } }
    }
}

extension View {
    func sportsPictureFocus(_ onFocus: @escaping () -> Void) -> some View { modifier(SportsPictureFocus(onFocus: onFocus)).focusSection() }
}

struct SportsPanelTitle: View {
    let title: String
    var note: String? = nil
    @Environment(\.theme) private var theme
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.harborRowTitle).foregroundStyle(theme.ink)
            if let note { Text(note).font(.harborTiny).foregroundStyle(theme.sportsQuiet).fixedSize(horizontal: false, vertical: true) }
        }
    }
}

struct SportsOverviewSection: View {
    let detail: SportsMatchDetail
    let game: SportsGame
    var form: (home: [SportsFormGame], away: [SportsFormGame]) = ([], [])
    @Environment(\.theme) private var theme

    /// Whether this page has anything the feed published to show.
    static func hasContent(_ d: SportsMatchDetail, _ form: (home: [SportsFormGame], away: [SportsFormGame])) -> Bool {
        let x = d.extras
        return !x.shots.isEmpty || !x.hits.isEmpty || !x.drives.isEmpty || x.winChance.count > 10 || !x.comparisons.isEmpty || !x.homeForm.isEmpty
            || !x.awayForm.isEmpty || !form.home.isEmpty || !form.away.isEmpty || !x.homeInjuries.isEmpty || !x.awayInjuries.isEmpty || x.diamond != nil
    }

    private var x: SportsMatchExtras { detail.extras }

    var body: some View {
        let style = theme.sportsStyle(game)
        VStack(alignment: .leading, spacing: 44) {
            if game.group == "football", !x.drives.isEmpty { SportsFieldPanel(detail: detail, game: game) }
            let places = game.group == "baseball" || game.group == "softball" ? x.hits : x.shots
            if let kind = SportsGroundKind(group: game.group), kind != .gridiron, places.count > 1 { SportsShotsPanel(game: game, kind: kind, shots: places) }
            if x.winChance.count > 10 { SportsWinPanel(game: game, extras: x) }
            HStack(alignment: .top, spacing: 36) {
                if !x.comparisons.isEmpty {
                    SportsFocusBlock {
                        VStack(alignment: .leading, spacing: 20) {
                            SportsPanelTitle(title: "Head to head")
                            teamKey(style)
                            ForEach(x.comparisons.prefix(8)) { SportsCompareBar(row: $0, style: theme.sportsStyle(game, scale: 1.55)) }
                        }
                        .padding(.vertical, 10)
                    }
                }
                VStack(spacing: 36) {
                    let bars = game.group == "soccer" ? SportsPressureBar.bars(x.plays) : []
                    if bars.count > 1 {
                        SportsFocusBlock {
                            VStack(alignment: .leading, spacing: 16) {
                                SportsPanelTitle(title: "Pressure", note: "\(game.home.shortName) above the line, \(game.away.shortName) below. Worked out from shots, corners and goals.")
                                SportsPressureChart(bars: bars, goals: x.plays.filter { $0.kind == .goal }, style: style)
                            }
                            .padding(.vertical, 10)
                        }
                    }
                    if let diamond = x.diamond {
                        SportsFocusBlock {
                            HStack(spacing: 40) {
                                SportsDiamondView(diamond: diamond, style: style)
                                VStack(alignment: .leading, spacing: 8) {
                                    if let b = diamond.batter { Text("Batting: \(b)") }
                                    if let p = diamond.pitcher { Text("Pitching: \(p)") }
                                }
                                .font(.harborLabel).foregroundStyle(theme.ink)
                            }
                            .padding(.vertical, 10)
                        }
                    }
                    formPanel
                    injuries(game.home, x.homeInjuries)
                    injuries(game.away, x.awayInjuries)
                }
            }
            if !x.homeLeaders.isEmpty || !x.awayLeaders.isEmpty { SportsLeadersPanel(game: game, extras: x) }
        }
        .padding(.horizontal, Metrics.gutter)
    }

    private func teamKey(_ style: SportsDrawStyle) -> some View {
        HStack {
            Label { Text(game.home.shortName) } icon: { Circle().fill(style.color(.home)).frame(width: 14, height: 14) }
            Spacer()
            Label { Text(game.away.shortName) } icon: { Circle().fill(style.color(.away)).frame(width: 14, height: 14) }
        }
        .font(.harborLabel).foregroundStyle(theme.ink)
    }

    @ViewBuilder
    private var formPanel: some View {
        let home = x.homeForm.isEmpty ? form.home : x.homeForm, away = x.awayForm.isEmpty ? form.away : x.awayForm
        if !home.isEmpty || !away.isEmpty {
            SportsFocusBlock {
                VStack(alignment: .leading, spacing: 18) {
                    SportsPanelTitle(title: "Form", note: "Last five before this game, newest on the right.")
                    ForEach(Array([(game.home, home), (game.away, away)].enumerated()), id: \.offset) { _, row in
                        if !row.1.isEmpty {
                            HStack(spacing: 16) {
                                SportsLogo(url: row.0.logoURL, name: row.0.name, size: 44)
                                Text(row.0.name).font(.harborLabel).foregroundStyle(theme.ink).lineLimit(1)
                                Spacer()
                                SportsFormStrip(games: row.1, size: 42)
                            }
                        }
                    }
                }
                .padding(.vertical, 10)
            }
        }
    }

    @ViewBuilder
    private func injuries(_ side: SportsSide, _ rows: [SportsInjury]) -> some View {
        if !rows.isEmpty {
            SportsFocusBlock {
                VStack(alignment: .leading, spacing: 12) {
                    SportsPanelTitle(title: "\(side.shortName) injuries")
                    ForEach(rows.prefix(6)) { row in
                        HStack(spacing: 12) {
                            Text(row.name).foregroundStyle(theme.ink)
                            Text(row.position).foregroundStyle(theme.sportsQuiet)
                            Spacer()
                            Text(row.status).foregroundStyle(theme.sportsTag)
                        }
                        .font(.harborCaption).lineLimit(1)
                    }
                    if rows.count > 6 { Text("and \(rows.count - 6) more").font(.harborTiny).foregroundStyle(theme.sportsQuiet) }
                }
                .padding(.vertical, 10)
            }
        }
    }
}

/// The ground on the left, every shot on the right. Moving down the list lights up each one on the ground.
struct SportsShotsPanel: View {
    let game: SportsGame
    let kind: SportsGroundKind
    let shots: [SportsPlay]
    @State private var picked: String?
    @State private var side: SportsTeamSide?
    @Environment(\.theme) private var theme

    var body: some View {
        let style = theme.sportsStyle(game)
        let shown = shots.filter { side == nil || $0.side == side }
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .bottom) {
                SportsPanelTitle(title: kind == .ballpark ? "Balls in play" : "Shot map", note: note)
                Spacer()
                HStack(spacing: 14) {
                    Chip(title: "Both", selected: side == nil) { side = nil; picked = nil }
                    Chip(title: game.home.shortName, selected: side == .home) { side = .home; picked = nil }
                    Chip(title: game.away.shortName, selected: side == .away) { side = .away; picked = nil }
                }
                .focusSection()
            }
            HStack(alignment: .top, spacing: 30) {
                VStack(spacing: 12) {
                    SportsShotMap(kind: kind, shots: shown, style: style, selected: picked)
                    if kind != .ballpark {
                        HStack { Label("\(game.away.shortName) attack", systemImage: "arrow.left"); Spacer(); Text("\(game.home.shortName) attack"); Image(systemName: "arrow.right") }
                            .font(.harborTiny).foregroundStyle(theme.sportsQuiet)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: kind == .ballpark ? 840 : 1060)
                .sportsPictureFocus { picked = nil }
                ScrollView {
                    LazyVStack(spacing: Studio.on ? 14 : 10) {
                        ForEach(shown.reversed()) { shot in
                            SportsPickRow { picked = shot.id } content: {
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack(spacing: 10) {
                                        Circle().fill(style.color(shot.side)).frame(width: 13, height: 13)
                                        Text(shot.time).monospacedDigit()
                                        Text(shot.title).lineLimit(1)
                                        Spacer(minLength: 4)
                                        if let d = shot.distance { Text("\(Int(d.rounded())) ft") }
                                    }
                                    .font(.harborTiny).foregroundStyle(shot.kind.isScore || shot.kind == .hit ? theme.sportsMark : theme.inkMuted)
                                    Text(shot.text).font(.harborCaption).foregroundStyle(theme.ink).lineLimit(picked == shot.id ? 5 : 2)
                                }
                            }
                        }
                    }
                    .padding(Studio.on ? 14 : 6)
                }
                .frame(height: kind == .ballpark ? 640 : kind == .rink ? 500 : kind == .court ? 590 : 700)
                .focusSection()
            }
        }
    }

    private var note: String {
        switch kind {
        case .ballpark: return "Filled: hit. Ring: out. Move down the list to light up each one."
        case .court: return "Filled: scored. Ring: missed. Move down the list to light up each shot."
        default: return "White edge: goal. Shaded: on target. Ring: off target or blocked. Move down the list to light up each shot."
        }
    }
}

/// The live field with the ball and first-down line, then every drive.
struct SportsFieldPanel: View {
    let detail: SportsMatchDetail
    let game: SportsGame
    @State private var picked: String?
    @Environment(\.theme) private var theme

    var body: some View {
        let style = theme.sportsStyle(game)
        let drives = detail.extras.drives
        let current = drives.first(where: \.isCurrent)
        let chosen = drives.first { $0.id == picked }
        let live = game.isLive && chosen == nil || chosen?.isCurrent == true
        let shown = chosen ?? current ?? drives.last
        VStack(alignment: .leading, spacing: 18) {
            SportsPanelTitle(title: live ? "On the field" : "Drives",
                             note: live ? detail.football?.text : "\(game.home.shortName) moves right, \(game.away.shortName) moves left. Move down the list to see each drive.")
            HStack(alignment: .top, spacing: 30) {
                VStack(alignment: .leading, spacing: 16) {
                    SportsGridironView(game: game, situation: live ? detail.football : nil, drive: shown, style: style)
                    if let shown {
                        Text([shown.side == .home ? game.home.name : game.away.name, shown.result, shown.summary].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.harborLabel).foregroundStyle(theme.ink)
                        if let last = shown.plays.last { Text(last.text).font(.harborCaption).foregroundStyle(theme.inkMuted).lineLimit(2) }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 1060)
                .sportsPictureFocus { picked = nil }
                ScrollView {
                    LazyVStack(spacing: Studio.on ? 14 : 10) {
                        ForEach(drives.reversed()) { drive in
                            SportsPickRow { picked = drive.id } content: {
                                VStack(spacing: 8) {
                                    HStack(spacing: 10) {
                                        Circle().fill(style.color(drive.side)).frame(width: 13, height: 13)
                                        Text(drive.side == .home ? game.home.shortName : game.away.shortName).foregroundStyle(theme.ink)
                                        Text(drive.isCurrent && drive.result.isEmpty ? "Now" : drive.result).foregroundStyle(drive.isScore ? theme.sportsMark : theme.inkMuted).lineLimit(1)
                                        Spacer(minLength: 4)
                                        Text(SportsLeagueCatalog.periodLabel("football", max(1, drive.period))).foregroundStyle(theme.sportsQuiet)
                                    }
                                    .font(.harborCaption)
                                    SportsDriveBar(drive: drive, style: theme.sportsStyle(game, scale: 1.5))
                                }
                            }
                        }
                    }
                    .padding(Studio.on ? 14 : 6)
                }
                .frame(height: 580)
                .focusSection()
            }
        }
    }
}

/// The win-chance line and the plays that moved it most.
struct SportsWinPanel: View {
    let game: SportsGame
    let extras: SportsMatchExtras
    @State private var marker: Int?
    @Environment(\.theme) private var theme

    var body: some View {
        let style = theme.sportsStyle(game)
        let points = extras.winChance
        let i = min(points.count - 1, marker ?? points.count - 1)
        let home = Int((points[i].home * 100).rounded())
        let swings = extras.swings()
        VStack(alignment: .leading, spacing: 18) {
            SportsPanelTitle(title: "Win chance", note: swings.isEmpty ? nil : "The plays that changed it most are on the right.")
            HStack(alignment: .top, spacing: 30) {
                VStack(spacing: 14) {
                    HStack {
                        share(game.home, home, style.color(.home)); Spacer(); share(game.away, 100 - home, style.color(.away))
                    }
                    SportsWinChart(points: points, style: style, marker: marker).frame(height: 300)
                }
                .padding(26)
                .background(Studio.on ? theme.surface : theme.surface.opacity(0.55), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .frame(width: swings.isEmpty ? nil : 1060)
                .sportsPictureFocus { marker = nil }
                if !swings.isEmpty {
                    ScrollView {
                        LazyVStack(spacing: Studio.on ? 14 : 10) {
                            ForEach(swings.reversed()) { swing in
                                SportsPickRow { marker = swing.index } content: {
                                    VStack(alignment: .leading, spacing: 5) {
                                        HStack {
                                            Text(swing.play.time)
                                            Spacer()
                                            Text("\(swing.change > 0 ? game.home.shortName : game.away.shortName) +\(Int((abs(swing.change) * 100).rounded()))%").fontWeight(.sportsBold).foregroundStyle(theme.ink)
                                        }
                                        .font(.harborTiny).foregroundStyle(theme.inkMuted)
                                        Text(swing.play.text).font(.harborCaption).foregroundStyle(theme.ink).lineLimit(marker == swing.index ? 5 : 2)
                                    }
                                }
                            }
                        }
                        .padding(Studio.on ? 14 : 6)
                    }
                    .frame(height: 410)
                    .focusSection()
                }
            }
        }
    }

    private func share(_ side: SportsSide, _ value: Int, _ color: Color) -> some View {
        HStack(spacing: 12) {
            Circle().fill(color).frame(width: 16, height: 16)
            Text(side.name).font(.harborLabel).foregroundStyle(theme.inkMuted)
            Text("\(value)%").font(.harborRowTitle).monospacedDigit().foregroundStyle(theme.ink)
        }
    }
}

struct SportsLeadersPanel: View {
    let game: SportsGame
    let extras: SportsMatchExtras
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SportsPanelTitle(title: game.state == .pre ? "Ones to watch" : "Top performers")
            ScrollView(.horizontal) {
                HStack(spacing: SportsLook.gap(24)) {
                    ForEach(Array([(game.home, extras.homeLeaders), (game.away, extras.awayLeaders)].enumerated()), id: \.offset) { _, row in
                        ForEach(row.1.prefix(5)) { leader in
                            Button {
                                if let league = game.leagueDef, !leader.athleteID.isEmpty { navigate(SportsRoutes.player(id: leader.athleteID, name: leader.name, league: league)) }
                            } label: {
                                HStack(spacing: 18) {
                                    SportsLogo(url: URL(string: leader.image), name: leader.name, size: 84, portrait: true)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(leader.category).font(.harborTiny).foregroundStyle(theme.sportsQuiet)
                                        Text(leader.value).font(.harborRowTitle).foregroundStyle(theme.ink).lineLimit(1).minimumScaleFactor(0.6)
                                        Text("\(leader.name) · \(row.0.shortName)").font(.harborCaption).foregroundStyle(theme.inkMuted).lineLimit(1)
                                    }
                                }
                                .padding(22)
                                .frame(width: 460, alignment: .leading)
                                .background(theme.surface)
                            }
                            .buttonStyle(CardButtonStyle(focusScale: 1.04))
                        }
                    }
                }
                .padding(.vertical, 8)
            }
            .scrollClipDisabled()
            .focusSection()
        }
    }
}

/// Standing, records, ground and coach on a team's page.
struct SportsTeamFactsStrip: View {
    let profile: SportsTeamProfile
    @Environment(\.theme) private var theme

    var body: some View {
        let p = profile
        let facts = [p.standing.isEmpty ? nil : SportsStatPair(label: "Standing", value: p.standing)].compactMap { $0 } + p.records
            + [p.venue.isEmpty ? nil : SportsStatPair(label: "Home ground", value: p.venue), p.coach.isEmpty ? nil : SportsStatPair(label: "Coach", value: p.coach)].compactMap { $0 }
        if !facts.isEmpty {
            ScrollView(.horizontal) {
                HStack(spacing: 20) {
                    ForEach(facts) { f in
                        SportsFocusBlock {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(f.label).font(.harborTiny).foregroundStyle(theme.sportsQuiet)
                                Text(f.value).font(.harborRowTitle).foregroundStyle(theme.ink).lineLimit(1)
                            }
                        }
                        .fixedSize(horizontal: true, vertical: false)
                    }
                }
                .padding(.horizontal, Metrics.gutter).padding(.vertical, 8)
            }
            .scrollClipDisabled().focusSection()
        }
    }
}

/// The whole squad, each player a way into their own page, then the team's headlines.
struct SportsTeamSquad: View {
    let profile: SportsTeamProfile
    let league: SportsLeague?
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 40) {
            ForEach(profile.squad) { group in
                VStack(alignment: .leading, spacing: 14) {
                    Text(group.name).font(.harborRowTitle).foregroundStyle(theme.ink).padding(.horizontal, Metrics.gutter)
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: SportsLook.gap(20)) {
                            ForEach(group.players) { player in
                                Button { if let league { navigate(SportsRoutes.player(id: player.id, name: player.name, league: league)) } } label: {
                                    VStack(spacing: 8) {
                                        SportsLogo(url: URL(string: player.image.isEmpty ? player.flag : player.image), name: player.name, size: 120, portrait: true)
                                        Text(player.name).font(.harborCaption).foregroundStyle(theme.ink).lineLimit(1).minimumScaleFactor(0.7)
                                        Text(player.stats.isEmpty ? ["#\(player.jersey)", player.position].filter { $0 != "#" && !$0.isEmpty }.joined(separator: " · ")
                                             : player.stats.prefix(2).map { "\($0.label) \($0.value)" }.joined(separator: " · "))
                                            .font(.harborTiny).foregroundStyle(theme.sportsQuiet).lineLimit(1)
                                        Text(player.injury.isEmpty ? " " : player.injury).font(.harborTiny).foregroundStyle(theme.danger)
                                    }
                                    .padding(16)
                                    .frame(width: 250)
                                    .background(theme.surface)
                                }
                                .buttonStyle(CardButtonStyle())
                            }
                        }
                        .padding(.horizontal, Metrics.gutter).padding(.vertical, 8)
                    }
                    .scrollClipDisabled().focusSection()
                }
            }
            SportsNewsRail(articles: profile.news)
        }
    }
}

/// Headlines to read at a glance. The stories themselves live on the web, which Apple TV cannot open.
struct SportsNewsRail: View {
    let articles: [SportsArticle]
    var title = "News"
    @Environment(\.theme) private var theme

    var body: some View {
        if !articles.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                Text(title).font(.harborRowTitle).foregroundStyle(theme.ink).padding(.horizontal, Metrics.gutter)
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: SportsLook.gap(24)) {
                        ForEach(articles.prefix(20)) { article in
                            SportsFocusBlock {
                                VStack(alignment: .leading, spacing: 10) {
                                    RemoteImage(url: URL(string: article.image), maxPixel: 800, contentMode: .fill) { theme.raised }
                                        .frame(width: 416, height: 234).clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    Text(article.headline).font(.harborLabel).foregroundStyle(theme.ink).lineLimit(2, reservesSpace: true)
                                    Text(article.summary).font(.harborTiny).foregroundStyle(theme.inkMuted).lineLimit(3, reservesSpace: true)
                                }
                            }
                            .frame(width: 460)
                        }
                    }
                    .padding(.horizontal, Metrics.gutter).padding(.vertical, 8)
                }
                .scrollClipDisabled().focusSection()
            }
        }
    }
}

/// One player: who they are, their season, and their last games.
struct SportsPlayerView: View {
    let playerID: String
    let name: String
    let league: SportsLeague
    @State private var state: Loadable<SportsPlayerProfile> = .idle
    @Environment(\.theme) private var theme

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 44) {
                switch state {
                case .idle, .loading:
                    LoadingView(caption: "Loading \(name)").frame(height: 600)
                case .failed(let message):
                    StatusView(symbol: "exclamationmark.triangle", title: "Couldn't load \(name)", message: message, actionTitle: "Try again") { Task { await load() } }
                case .loaded(let p):
                    header(p)
                    if !p.headline.isEmpty { tiles(p.headlineTitle.isEmpty ? "This season" : p.headlineTitle, p.headline) }
                    table("Season", labels: p.statLabels, rows: p.splits.map { ($0.name, nil, $0.values) })
                    table("Recent games", labels: p.gameLabels, rows: p.games.map { g in
                        ("\(g.atHome ? "vs" : "at") \(g.opponent)", [g.date?.formatted(.dateTime.month(.abbreviated).day()) ?? "", g.result, g.score].filter { !$0.isEmpty }.joined(separator: " "), g.values)
                    })
                    SportsNewsRail(articles: p.news)
                }
            }
            .padding(.top, 60).padding(.bottom, 100)
        }
        .task(id: playerID) { await load() }
    }

    private func header(_ p: SportsPlayerProfile) -> some View {
        SportsFocusBlock {
            HStack(spacing: 40) {
                SportsLogo(url: URL(string: p.image.isEmpty ? p.flag : p.image), name: p.name, size: 220, portrait: true)
                VStack(alignment: .leading, spacing: 14) {
                    Text(p.name).font(.harborTitle).foregroundStyle(theme.ink)
                    HStack(spacing: 14) {
                        if !p.teamLogo.isEmpty { SportsLogo(url: URL(string: p.teamLogo), name: p.teamName, size: 44) }
                        Text([p.teamName, p.jersey.isEmpty ? "" : "#\(p.jersey)", p.position].filter { !$0.isEmpty }.joined(separator: " · ")).font(.harborBody).foregroundStyle(theme.inkMuted)
                    }
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 4), alignment: .leading, spacing: 14) {
                        ForEach(p.facts.prefix(8)) { f in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(f.label).font(.harborTiny).foregroundStyle(theme.sportsQuiet)
                                Text(f.value).font(.harborLabel).foregroundStyle(theme.ink).lineLimit(1).minimumScaleFactor(0.7)
                            }
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 16)
        }
        .padding(.horizontal, Metrics.gutter)
    }

    private func tiles(_ title: String, _ stats: [SportsStatPair]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.harborRowTitle).foregroundStyle(theme.ink)
            HStack(spacing: 24) {
                ForEach(stats.prefix(5)) { s in
                    SportsFocusBlock {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(s.label).font(.harborTiny).foregroundStyle(theme.sportsQuiet).lineLimit(1)
                            Text(s.value).font(.harborTitle).monospacedDigit().foregroundStyle(theme.ink).lineLimit(1).minimumScaleFactor(0.6)
                            Text(s.rank.isEmpty ? " " : "\(s.rank) in the league").font(.harborTiny).foregroundStyle(theme.sportsTag).lineLimit(1)
                        }
                    }
                }
            }
            .focusSection()
        }
        .padding(.horizontal, Metrics.gutter)
    }

    @ViewBuilder
    private func table(_ title: String, labels: [String], rows: [(String, String?, [String])]) -> some View {
        if !labels.isEmpty, !rows.isEmpty {
            let shown = Array(labels.prefix(12))
            VStack(alignment: .leading, spacing: Studio.on ? 14 : 8) {
                Text(title).font(.harborRowTitle).foregroundStyle(theme.ink)
                HStack(spacing: 0) {
                    Text("").frame(width: 440, alignment: .leading)
                    ForEach(Array(shown.enumerated()), id: \.offset) { _, label in Text(label).frame(maxWidth: .infinity, alignment: .trailing) }
                }
                .font(.harborTiny).foregroundStyle(theme.sportsQuiet).lineLimit(1).minimumScaleFactor(0.6).padding(.horizontal, 22)
                ForEach(Array(rows.prefix(12).enumerated()), id: \.offset) { _, row in
                    SportsFocusBlock {
                        HStack(spacing: 0) {
                            HStack(spacing: 14) {
                                Text(row.0).font(.harborLabel).foregroundStyle(theme.ink)
                                if let note = row.1 { Text(note).font(.harborTiny).foregroundStyle(theme.sportsQuiet) }
                            }
                            .lineLimit(1).frame(width: 440, alignment: .leading)
                            ForEach(shown.indices, id: \.self) { i in
                                Text(row.2.indices.contains(i) ? row.2[i] : "–").monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing)
                            }
                        }
                        .font(.harborCaption).foregroundStyle(theme.ink).lineLimit(1).minimumScaleFactor(0.6)
                    }
                }
            }
            .padding(.horizontal, Metrics.gutter)
            .focusSection()
        }
    }

    private func load() async {
        if state.value == nil { state = .loading }
        do {
            if let player = try await SportsESPNClient.shared.player(id: playerID, league: league) { state = .loaded(player) }
            else { state = .failed("Nothing is published for this player.") }
        } catch is CancellationError {
        } catch { state = .failed(error.localizedDescription) }
    }
}
