import SwiftUI

extension SportsPlay {
    /// The moments that decide a game; the rest is the running commentary.
    var isKey: Bool {
        if isScoring || kind == .goal || kind == .yellowCard || kind == .redCard || kind == .penalty { return true }
        return kind == .substitution && points == nil && minute != nil && place == nil && !title.isEmpty
    }
    var symbol: String {
        switch kind {
        case .goal: "soccerball"
        case .yellowCard, .redCard: "rectangle.portrait.fill"
        case .substitution: "arrow.left.arrow.right"
        case .onTarget, .offTarget, .woodwork, .missed: "scope"
        case .blocked: "hand.raised.fill"
        case .made, .freeThrow: "basketball.fill"
        case .hit, .out: "baseball.fill"
        case .corner: "flag.fill"
        case .foul, .penalty: "exclamationmark.triangle.fill"
        case .offside: "flag.slash.fill"
        case .turnover: "arrow.uturn.left"
        case .rebound: "arrow.down.to.line"
        case .faceoff: "circle.grid.cross"
        case .period: "clock"
        case .other: "circle.fill"
        }
    }
}

extension SportsMatchExtras {
    var allPlays: [SportsPlay] { plays.isEmpty ? drives.flatMap(\.plays) : plays }
}

/// Key moments, or every play the feed published.
struct SportsPlaysSection: View {
    let detail: SportsMatchDetail
    let game: SportsGame
    @State private var everything = false
    @Environment(\.theme) private var theme

    var body: some View {
        let style = theme.sportsStyle(game), source = detail.extras.allPlays
        // Basketball scores on most trips; only its big swings would be "key", so it starts on everything.
        let kept = everything || game.group == "basketball" ? source : source.filter(\.isKey)
        let rows = game.state == .post && !everything ? kept : kept.reversed()
        LazyVStack(alignment: .leading, spacing: SportsLook.rowGap(10)) {
            if game.group != "basketball" {
                if Studio.on {
                    StudioSegments(options: [(false, "Key moments"), (true, "Every play")], selection: $everything).padding(.bottom, 12)
                } else {
                    HStack(spacing: 14) {
                        Chip(title: "Key moments", selected: !everything) { everything = false }
                        Chip(title: "Every play", selected: everything) { everything = true }
                    }
                    .padding(.bottom, 12).focusSection()
                }
            }
            if rows.isEmpty { Text("No key moments yet.").font(.harborLabel).foregroundStyle(theme.inkMuted) }
            ForEach(rows) { p in
                SportsFocusBlock {
                    HStack(alignment: .firstTextBaseline, spacing: 18) {
                        Text(p.time).font(.harborCaption).monospacedDigit().foregroundStyle(theme.sportsQuiet).frame(width: 150, alignment: .leading)
                        Image(systemName: game.group == "hockey" && p.kind == .goal ? "hockey.puck.fill" : game.group == "football" && p.isScoring ? "football.fill" : p.symbol)
                            .font(.system(size: p.kind == .other ? 12 : 24))
                            .foregroundStyle(p.kind == .yellowCard ? Color.yellow : p.kind == .redCard ? Color.red : style.color(p.side)).frame(width: 36)
                        Text(p.text).font(.harborLabel).fontWeight(p.isScoring ? .semibold : .regular).foregroundStyle(p.isScoring ? theme.ink : theme.inkMuted).lineLimit(3)
                        Spacer(minLength: 8)
                        if p.isScoring, let h = p.homeScore, let a = p.awayScore { Text("\(h)–\(a)").font(.harborLabel).fontWeight(.sportsBold).monospacedDigit().foregroundStyle(theme.ink) }
                    }
                }
            }
        }
        .padding(.horizontal, Metrics.gutter).focusSection()
    }
}

/// How the two sides did against each other lately.
struct SportsMeetingsSection: View {
    let game: SportsGame
    @State private var meetings: SportsMeetings?
    @State private var failed = false
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 30) {
            if let m = meetings, !m.games.isEmpty {
                SportsFocusBlock {
                    VStack(spacing: 18) {
                        SportsPanelTitle(title: "Meetings", note: "The \(m.games.count == 1 ? "last meeting" : "last \(m.games.count) meetings"), from this season and the two before.")
                        HStack {
                            tally(m.homeWins, game.home.shortName, theme.sportsStyle(game).color(.home))
                            if m.draws > 0 { tally(m.draws, m.draws == 1 ? "Draw" : "Draws", theme.inkMuted) }
                            tally(m.awayWins, game.away.shortName, theme.sportsStyle(game).color(.away))
                        }
                        HStack { Text("\(m.homeScored)"); Spacer(); Text(SportsLeagueCatalog.scoreMetric(game.group)).foregroundStyle(theme.sportsQuiet); Spacer(); Text("\(m.awayScored)") }
                            .font(.harborLabel).monospacedDigit().foregroundStyle(theme.ink)
                    }
                    .padding(.vertical, 10)
                }
                .padding(.horizontal, Metrics.gutter)
                SportsGameRail(title: "Those games", games: Array(m.games.prefix(10)))
            } else if meetings != nil {
                StatusView(symbol: "person.2", title: "No recent meetings", message: "They haven't played each other this season or in the two before.")
            } else if failed {
                StatusView(symbol: "wifi.exclamationmark", title: "Couldn't load the meetings", message: "Check your connection and try again.", actionTitle: "Try again") { Task { await load() } }
            } else { LoadingView(caption: "Loading meetings").frame(height: 260) }
        }
        .task { if meetings == nil { await load() } }
    }

    private func load() async {
        failed = false
        do { meetings = try await SportsESPNClient.shared.meetings(for: game) } catch { if !Task.isCancelled { failed = true } }
    }

    private func tally(_ value: Int, _ name: String, _ color: Color) -> some View {
        VStack(spacing: 4) {
            Text("\(value)").font(.system(size: 64, weight: .sportsHeavy)).monospacedDigit().foregroundStyle(theme.ink)
            Label { Text(name) } icon: { Circle().fill(color).frame(width: 14, height: 14) }.font(.harborCaption).foregroundStyle(theme.inkMuted)
        }
        .frame(maxWidth: .infinity)
    }
}

/// Ground, crowd, referee, weather and channel; then odds, for who turned them on.
struct SportsFactsSection: View {
    let game: SportsGame
    let detail: SportsMatchDetail?
    @State private var markets: [SportsMarketOdds] = []
    @Environment(\.theme) private var theme

    static func rows(_ game: SportsGame, _ x: SportsMatchExtras?) -> [(String, String)] {
        let pairs: [(String, String)] = [
            ("Starts", game.timeSet ? game.start?.formatted(date: .abbreviated, time: .shortened) ?? "" : SportsFormat.status(game)),
            ("Ground", [game.context?.venue, x?.city].compactMap { $0?.nilIfEmpty }.joined(separator: ", ")),
            ("Crowd", x?.attendance.map { $0.formatted() } ?? ""), ("Referee", x?.referee ?? ""), ("Weather", x?.weather ?? ""),
            ("TV", SportsFormat.broadcasts(game, limit: 6) ?? ""),
        ]
        return pairs.filter { !$0.1.isEmpty }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 30) {
            panel("Match facts", nil, Self.rows(game, detail?.extras))
            if let odds = detail?.extras.odds, SportsSettings.shared.oddsVisible {
                panel("Odds", odds.provider.isEmpty ? nil : "From \(odds.provider), before the game.",
                      [("Line", odds.line), ("Total", odds.total), (game.home.shortName, odds.homeMoney), ("Draw", odds.drawMoney), (game.away.shortName, odds.awayMoney)].filter { !$0.1.isEmpty })
            }
            ForEach(markets) { market in
                panel("Prediction market", "\(market.question) What people on Polymarket expect. Not a forecast by Harbor, and for information only.",
                      market.outcomes.map { ($0.name, "\(Int(($0.chance * 100).rounded()))%") })
            }
        }
        .padding(.horizontal, Metrics.gutter).focusSection()
        .task {
            guard SportsSettings.shared.marketOddsVisible, game.state != .post, !game.isFieldEvent else { return }
            while !Task.isCancelled {
                if let fresh = try? await SportsMarketOdds.load(game) { markets = fresh }
                guard game.isLive else { return }
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    @ViewBuilder
    private func panel(_ title: String, _ note: String?, _ rows: [(String, String)]) -> some View {
        if !rows.isEmpty {
            SportsFocusBlock {
                VStack(alignment: .leading, spacing: 14) {
                    SportsPanelTitle(title: title, note: note)
                    ForEach(rows, id: \.0) { row in
                        HStack(alignment: .top) { Text(row.0).foregroundStyle(theme.inkMuted); Spacer(minLength: 30); Text(row.1).foregroundStyle(theme.ink).multilineTextAlignment(.trailing) }.font(.harborLabel)
                    }
                }
                .padding(.vertical, 10)
            }
        }
    }
}

/// A team's season numbers, then where it comes from and its story.
struct SportsTeamMore: View {
    let team: SportsTeam
    @State private var groups: [SportsTeamStatGroup] = []
    @State private var open: String?
    @State private var facts: SportsTeamFacts?
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 30) {
            if let group = groups.first(where: { $0.id == open }) ?? groups.first {
                Text("This season in numbers").font(.harborRowTitle).foregroundStyle(theme.ink).padding(.horizontal, Metrics.gutter)
                ScrollView(.horizontal) {
                    HStack(spacing: 14) { ForEach(groups) { g in Chip(title: g.name, selected: g.id == group.id) { open = g.id } } }.padding(.horizontal, Metrics.gutter).padding(.vertical, 14)
                }
                .scrollClipDisabled().focusSection()
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: 2), spacing: SportsLook.rowGap(10)) {
                    ForEach(group.rows) { row in
                        SportsFocusBlock {
                            HStack {
                                Text(row.label).foregroundStyle(theme.inkMuted).lineLimit(1)
                                Spacer(minLength: 12)
                                if !row.rank.isEmpty { Text(row.rank).font(.harborTiny).foregroundStyle(theme.sportsTag) }
                                Text(row.value).fontWeight(.semibold).monospacedDigit().foregroundStyle(theme.ink)
                            }
                            .font(.harborCaption)
                        }
                    }
                }
                .padding(.horizontal, Metrics.gutter).focusSection()
            }
            if let facts, !facts.facts.isEmpty || !facts.about.isEmpty {
                Text("About \(team.name)").font(.harborRowTitle).foregroundStyle(theme.ink).padding(.horizontal, Metrics.gutter)
                VStack(spacing: 14) {
                    if !facts.facts.isEmpty {
                        SportsFocusBlock {
                            VStack(spacing: 12) {
                                ForEach(facts.facts) { row in HStack { Text(row.label).foregroundStyle(theme.inkMuted); Spacer(); Text(row.value).foregroundStyle(theme.ink) }.font(.harborLabel) }
                            }
                            .padding(.vertical, 8)
                        }
                    }
                    ForEach(Array(facts.about.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.enumerated()), id: \.offset) { _, text in
                        SportsFocusBlock { Text(text).font(.harborCaption).foregroundStyle(theme.inkMuted) }
                    }
                    if !facts.about.isEmpty { Text("From TheSportsDB, written by its readers.").font(.harborTiny).foregroundStyle(theme.sportsQuiet).frame(maxWidth: .infinity, alignment: .leading) }
                }
                .padding(.horizontal, Metrics.gutter).focusSection()
            }
        }
        .frame(minHeight: 1)
        .task(id: team.uid) {
            guard let league = SportsLeagueCatalog.league(key: team.leagueKey) else { return }
            groups = (try? await SportsESPNClient.shared.teamStats(teamID: team.id, league: league)) ?? []
            facts = try? await SportsTeamFacts.load(team, league: league)
        }
    }
}
