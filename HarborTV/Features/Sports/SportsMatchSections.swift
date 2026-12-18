import SwiftUI

/// Key events (goals, cards, scoring plays) in the order the feed lists them, newest last.
struct SportsTimelineSection: View {
    let detail: SportsMatchDetail
    let game: SportsGame
    @Environment(\.theme) private var theme

    var body: some View {
        LazyVStack(alignment: .leading, spacing: SportsLook.rowGap(10)) {
            if let s = detail.football {
                SportsFocusBlock {
                    HStack(spacing: 16) {
                        Image(systemName: "football.fill").foregroundStyle(theme.sportsMark)
                        Text(situationText(s)).font(.harborLabel).foregroundStyle(theme.ink)
                    }
                }
            }
            ForEach(detail.events.reversed()) { event in
                SportsFocusBlock {
                    HStack(alignment: .firstTextBaseline, spacing: 18) {
                        Text(event.time.isEmpty ? " " : event.time).font(.harborCaption).monospacedDigit().foregroundStyle(theme.sportsQuiet)
                            .frame(width: 130, alignment: .leading)
                        Image(systemName: symbol(event.kind)).foregroundStyle(color(event.kind)).frame(width: 32)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(event.text.isEmpty ? (event.participant ?? "") : event.text).font(.harborLabel).foregroundStyle(theme.ink).lineLimit(3)
                            if let team = teamName(event.teamID) {
                                Text(team).font(.harborTiny).foregroundStyle(theme.sportsQuiet)
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, Metrics.gutter)
        .focusSection()
    }

    private func teamName(_ id: String?) -> String? {
        guard let id, !id.isEmpty else { return nil }
        if id == game.home.id { return game.home.name }
        if id == game.away.id { return game.away.name }
        return nil
    }

    private func situationText(_ s: SportsFootballSituation) -> String {
        let ordinal = ["1st", "2nd", "3rd", "4th"][s.down - 1]
        var parts = [s.distance.map { "\(ordinal) & \($0)" } ?? "\(ordinal) down"]
        if let line = s.yardLineText { parts.append("at \(line)") }
        if let team = teamName(s.possessionTeamID) { parts.append("\(team) ball") }
        if let clock = s.clock { parts.append(clock) }
        return parts.joined(separator: " · ")
    }

    private func symbol(_ kind: SportsMatchEvent.Kind) -> String {
        switch kind {
        case .goal: return "soccerball"
        case .yellowCard, .redCard: return "rectangle.portrait.fill"
        case .substitution: return "arrow.left.arrow.right"
        case .other: return "circle.fill"
        }
    }

    private func color(_ kind: SportsMatchEvent.Kind) -> Color {
        switch kind {
        case .yellowCard: return Color(red: 0.96, green: 0.80, blue: 0.20)
        case .redCard: return theme.danger
        case .goal: return theme.sportsMark
        default: return theme.sportsQuiet
        }
    }
}

/// Everyone in a race or tournament, in published order.
struct SportsLeaderboardSection: View {
    let game: SportsGame
    @Environment(\.theme) private var theme

    var body: some View {
        LazyVStack(spacing: SportsLook.rowGap(8)) {
            ForEach(Array(game.field.enumerated()), id: \.offset) { index, side in
                SportsFocusBlock {
                    HStack(spacing: 18) {
                        Text("\(index + 1)").font(.harborLabel).monospacedDigit().foregroundStyle(theme.sportsQuiet).frame(width: 56, alignment: .leading)
                        SportsLogo(url: side.logoURL, name: side.name, size: 44, portrait: true)
                        Text(side.name).font(.harborLabel).foregroundStyle(theme.ink).lineLimit(1)
                        Spacer()
                        if game.state != .pre, !side.score.isEmpty {
                            Text(side.score).font(.harborLabel).monospacedDigit().foregroundStyle(side.winner ? theme.sportsMark : theme.inkMuted)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, Metrics.gutter)
        .focusSection()
    }
}

/// Team stats side by side, plus fighter measurements for combat sports.
struct SportsStatsSection: View {
    let detail: SportsMatchDetail
    let game: SportsGame
    @Environment(\.theme) private var theme

    private var rows: [SportsStatRow] {
        var out: [SportsStatRow] = []
        if detail.homeProfile != nil || detail.awayProfile != nil {
            let h = detail.homeProfile, a = detail.awayProfile
            let pairs: [(String, KeyPath<SportsFighterProfile, String>)] = [
                ("Age", \.age), ("Height", \.height), ("Weight", \.weight), ("Reach", \.reach), ("Stance", \.stance),
            ]
            for (label, path) in pairs {
                let hv = h?[keyPath: path] ?? "-", av = a?[keyPath: path] ?? "-"
                if hv != "-" || av != "-" { out.append(SportsStatRow(label: label, home: hv, away: av)) }
            }
        }
        return out + detail.stats
    }

    var body: some View {
        LazyVStack(spacing: SportsLook.rowGap(8)) {
            HStack {
                Text(game.home.shortName).frame(width: 300, alignment: .leading)
                Spacer()
                Text(game.away.shortName).frame(width: 300, alignment: .trailing)
            }
            .font(.harborCaption).foregroundStyle(theme.sportsQuiet)
            .padding(.horizontal, 22)
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                SportsFocusBlock {
                    HStack {
                        Text(row.home).font(.harborLabel).monospacedDigit().foregroundStyle(theme.ink).frame(width: 300, alignment: .leading)
                        Spacer()
                        Text(row.label).font(.harborCaption).foregroundStyle(theme.inkMuted).lineLimit(1)
                        Spacer()
                        Text(row.away).font(.harborLabel).monospacedDigit().foregroundStyle(theme.ink).frame(width: 300, alignment: .trailing)
                    }
                }
            }
        }
        .frame(maxWidth: 1300)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, Metrics.gutter)
        .focusSection()
    }
}

/// Both squads: starters first, then the bench, with the feed's goal and card counts.
struct SportsLineupsSection: View {
    let detail: SportsMatchDetail
    let game: SportsGame
    @Environment(\.theme) private var theme

    var body: some View {
        let home = SportsFormation.spots(detail.homeRoster, formation: detail.homeFormation)
        let away = SportsFormation.spots(detail.awayRoster, formation: detail.awayFormation)
        if !home.isEmpty || !away.isEmpty {
            SportsFocusBlock {
                VStack(spacing: 14) {
                    SportsFormationPitch(home: home, away: away, style: theme.sportsStyle(game, scale: 1.85), upright: false).frame(width: 1240)
                    Text("Starting positions from the published line-up, not live tracking.").font(.harborTiny).foregroundStyle(theme.sportsQuiet)
                }
                .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, Metrics.gutter)
        }
        HStack(alignment: .top, spacing: 40) {
            column(game.home, roster: detail.homeRoster, formation: detail.homeFormation)
            column(game.away, roster: detail.awayRoster, formation: detail.awayFormation)
        }
        .padding(.horizontal, Metrics.gutter)
    }

    private func ordered(_ roster: [SportsMatchPlayer]) -> (starters: [SportsMatchPlayer], bench: [SportsMatchPlayer]) {
        let starters = roster.filter(\.starter).sorted { ($0.formationPlace ?? 99) < ($1.formationPlace ?? 99) }
        return (starters, roster.filter { !$0.starter })
    }

    private func column(_ side: SportsSide, roster: [SportsMatchPlayer], formation: String?) -> some View {
        let groups = ordered(roster)
        return LazyVStack(alignment: .leading, spacing: SportsLook.rowGap(8)) {
            HStack(spacing: 14) {
                SportsLogo(url: side.logoURL, name: side.name, size: 44)
                Text(side.name).font(.harborRowTitle).foregroundStyle(theme.ink).lineLimit(1)
                if let formation { Text(formation).font(.harborCaption).foregroundStyle(theme.sportsQuiet) }
            }
            .padding(.bottom, 8)
            if roster.isEmpty {
                Text("No lineup published").font(.harborLabel).foregroundStyle(theme.sportsQuiet)
            }
            if !groups.starters.isEmpty {
                Text(Studio.on ? "Starters" : "STARTERS").font(.harborTiny).tracking(Studio.on ? 0 : 1.5).foregroundStyle(theme.sportsQuiet)
                ForEach(groups.starters) { playerRow($0) }
            }
            if !groups.bench.isEmpty {
                Text(groups.starters.isEmpty ? (Studio.on ? "Squad" : "SQUAD") : (Studio.on ? "Bench" : "BENCH")).font(.harborTiny).tracking(Studio.on ? 0 : 1.5).foregroundStyle(theme.sportsQuiet).padding(.top, 12)
                ForEach(groups.bench) { playerRow($0) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .focusSection()
    }

    private func playerRow(_ player: SportsMatchPlayer) -> some View {
        SportsFocusBlock {
            HStack(spacing: 14) {
                Text(player.jersey.isEmpty ? "–" : player.jersey).font(.harborCaption).monospacedDigit().foregroundStyle(theme.sportsQuiet)
                    .frame(width: 44, alignment: .leading)
                Text(player.name).font(.harborLabel).foregroundStyle(theme.ink).lineLimit(1)
                if !player.position.isEmpty { Text(player.position).font(.harborTiny).foregroundStyle(theme.sportsQuiet) }
                Spacer(minLength: 8)
                if player.goals > 0 {
                    Label("\(player.goals)", systemImage: "soccerball").font(.harborTiny).foregroundStyle(theme.sportsMark)
                }
                if player.yellowCards > 0 {
                    Image(systemName: "rectangle.portrait.fill").foregroundStyle(Color(red: 0.96, green: 0.80, blue: 0.20))
                }
                if player.redCards > 0 {
                    Image(systemName: "rectangle.portrait.fill").foregroundStyle(theme.danger)
                }
                if player.substitutedIn { Image(systemName: "arrow.up").foregroundStyle(theme.inkMuted) }
                if player.substitutedOut { Image(systemName: "arrow.down").foregroundStyle(theme.inkMuted) }
            }
        }
    }
}

/// The box score: one table per team and category, exactly as published.
struct SportsPlayerTablesSection: View {
    let detail: SportsMatchDetail
    let game: SportsGame
    @State private var teamID: String?
    @Environment(\.theme) private var theme

    private static let maxColumns = 11

    private var teamIDs: [String] {
        var seen = Set<String>()
        return detail.playerStats.map(\.teamID).filter { seen.insert($0).inserted }
    }

    private func name(_ id: String) -> String {
        id == game.home.id ? game.home.name : (id == game.away.id ? game.away.name : "Team")
    }

    var body: some View {
        let selected = teamID.flatMap { teamIDs.contains($0) ? $0 : nil } ?? teamIDs.first ?? ""
        LazyVStack(alignment: .leading, spacing: 26) {
            if teamIDs.count > 1 {
                HStack(spacing: 14) {
                    ForEach(teamIDs, id: \.self) { id in Chip(title: name(id), selected: id == selected) { teamID = id } }
                }
                .focusSection()
            }
            let pairs = detail.partnerships.filter { $0.teamID == selected }
            if !pairs.isEmpty {
                VStack(alignment: .leading, spacing: SportsLook.rowGap(8)) {
                    Text("Partnerships").font(.harborLabel).fontWeight(.sportsBold).foregroundStyle(theme.ink).padding(.horizontal, 22)
                    ForEach(pairs) { p in
                        SportsFocusBlock {
                            HStack(spacing: 18) {
                                Text(p.wicket).foregroundStyle(theme.sportsQuiet).frame(width: 70, alignment: .leading)
                                Text("\(p.first), \(p.second)").foregroundStyle(theme.ink).lineLimit(1)
                                Spacer()
                                Text("\(p.runs) in \(p.overs) ov").monospacedDigit().foregroundStyle(theme.inkMuted)
                            }
                            .font(.harborCaption)
                        }
                    }
                }
            }
            ForEach(detail.playerStats.filter { $0.teamID == selected }) { table in
                let columns = Array(table.labels.prefix(Self.maxColumns))
                VStack(alignment: .leading, spacing: SportsLook.rowGap(8)) {
                    HStack(spacing: 0) {
                        Text(table.name.isEmpty ? "Players" : table.name.capitalized).font(.harborLabel).fontWeight(.sportsBold).foregroundStyle(theme.ink)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        ForEach(Array(columns.enumerated()), id: \.offset) { _, label in
                            Text(label).font(.harborTiny).foregroundStyle(theme.sportsQuiet).frame(width: 96)
                        }
                    }
                    .padding(.horizontal, 22)
                    ForEach(table.rows) { line in
                        SportsFocusBlock {
                            HStack(spacing: 0) {
                                HStack(spacing: 10) {
                                    Text(line.player.name).font(.harborCaption).foregroundStyle(theme.ink).lineLimit(1)
                                    if !line.player.position.isEmpty {
                                        Text(line.player.position).font(.harborTiny).foregroundStyle(theme.sportsQuiet)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                ForEach(Array(line.values.prefix(Self.maxColumns).enumerated()), id: \.offset) { _, value in
                                    Text(value).font(.harborCaption).monospacedDigit().foregroundStyle(theme.inkMuted).lineLimit(1)
                                        .minimumScaleFactor(0.8).frame(width: 96)
                                }
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, Metrics.gutter)
        .focusSection()
    }
}
