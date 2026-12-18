import SwiftUI

/// Text helpers shared by the Sports screens.
enum SportsFormat {
    /// "7:30 PM" today, "Sat, Dec 13 · 7:30 PM" otherwise.
    static func start(_ date: Date, now: Date = Date()) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        if Calendar.current.isDate(date, inSameDayAs: now) { return time }
        if Calendar.current.isDateInTomorrow(date) { return "Tomorrow · \(time)" }
        return "\(date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())) · \(time)"
    }

    static func day(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return "Today" }
        if Calendar.current.isDateInTomorrow(date) { return "Tomorrow" }
        if Calendar.current.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
    }

    /// The status line for a game: the feed's clock while live, the local start time before, the feed's result after.
    static func status(_ game: SportsGame) -> String {
        switch game.state {
        case .live: return game.detail.isEmpty ? "Live" : game.detail
        case .pre:
            if let date = game.start, !game.timeSet { return "\(day(date)) · time TBD" }
            return game.start.map { start($0) } ?? (game.detail.isEmpty ? "Scheduled" : game.detail)
        case .post: return game.detail.isEmpty ? "Final" : game.detail
        }
    }

    /// Round, draw and venue already on the scoreboard, without the feed's filler values.
    static func stage(_ game: SportsGame) -> String? {
        let filler: Set<String> = ["standard", "std", "regular season", "0"]
        var parts: [String] = []
        for raw in [game.context?.round ?? "", game.context?.draw ?? ""] {
            let value = raw.trimmingCharacters(in: .whitespaces)
            if value.isEmpty || filler.contains(value.lowercased()) || (value.count <= 2 && Int(value) != nil) || parts.contains(value) { continue }
            parts.append(value)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func broadcasts(_ game: SportsGame, limit: Int = 3) -> String? {
        var seen = Set<String>()
        let names = game.broadcasts.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && seen.insert($0).inserted }
        return names.isEmpty ? nil : names.prefix(limit).joined(separator: " · ")
    }

    static func monogram(_ name: String) -> String {
        let words = name.split(separator: " ").filter { $0.first?.isLetter == true || $0.first?.isNumber == true }
        if words.count >= 2 { return String(words.prefix(2).compactMap(\.first)).uppercased() }
        return String(name.prefix(2)).uppercased()
    }
}

/// What differs between Harbor classic and Studio in the Sports screens.
extension Font.Weight {
    static var sportsBold: Font.Weight { Studio.on ? .semibold : .bold }
    static var sportsHeavy: Font.Weight { Studio.on ? .semibold : .heavy }
}

extension HarborTheme {
    /// Chosen or highlighted text and icons.
    var sportsMark: Color { Studio.on ? ink : accent }
    /// The quietest text.
    var sportsQuiet: Color { Studio.on ? inkMuted : inkSubtle }
    /// A small name beside the main text, such as the game or app.
    var sportsTag: Color { Studio.on ? inkMuted : accent }
}

/// The background of a sports card: flat in Studio, a soft fade or a team's colour in the classic look.
struct SportsCardFill: View {
    var tint: Color? = nil
    @Environment(\.theme) private var theme

    var body: some View {
        if Studio.on {
            theme.surface
        } else {
            LinearGradient(colors: [tint ?? theme.elevated, theme.surface], startPoint: .top, endPoint: .bottom)
        }
    }
}

enum SportsLook {
    /// The space between cards in a row: the shared one in Studio, the given one in the classic look.
    static func gap(_ classic: CGFloat) -> CGFloat { Studio.on ? Studio.cardGap : classic }
    /// Between stacked blocks that each take focus, so the ring has room in Studio.
    static func rowGap(_ classic: CGFloat) -> CGFloat { Studio.on ? 14 : classic }
}

/// W, L or D as a calm square, for the Studio look.
struct SportsResultMark: View {
    let letter: String
    /// nil for a draw.
    let won: Bool?
    var size: CGFloat = 28
    @Environment(\.theme) private var theme

    var body: some View {
        Text(letter).font(.system(size: size * 0.6, weight: .semibold))
            .foregroundStyle(won.map { $0 ? Color(red: 0.36, green: 0.78, blue: 0.52) : theme.danger } ?? theme.inkMuted)
            .frame(width: size, height: size)
            .background(theme.raised, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

/// List rows: one flat card in Studio, separate rows in the classic look.
struct SportsRowGroup<Rows: View>: View {
    /// Only shown in Studio.
    var title: String? = nil
    var footer: String? = nil
    /// Between the rows of the classic look.
    var spacing: CGFloat = 12
    var lazy = false
    @ViewBuilder var rows: () -> Rows

    var body: some View {
        if Studio.on {
            StudioGroup(title, footer: footer, rows: rows)
        } else if lazy {
            LazyVStack(spacing: spacing) { rows() }
        } else {
            VStack(spacing: spacing) { rows() }
        }
    }
}

/// The red "Live" pill of the Studio look.
struct SportsLivePill: View {
    var text = "Live"
    var large = false
    @Environment(\.theme) private var theme

    var body: some View {
        Text(text).font(.studio(large ? Studio.labelSize : Studio.metaSize, .semibold)).foregroundStyle(.white).lineLimit(1)
            .padding(.horizontal, large ? 16 : 12).padding(.vertical, large ? 7 : 4)
            .background(theme.danger, in: Capsule(style: .continuous))
    }
}

/// A team, athlete or league mark with a monogram when the feed has no image.
struct SportsLogo: View {
    let url: URL?
    let name: String
    var size: CGFloat = 56
    /// Athletes are shown as round portraits; crests are fitted untouched.
    var portrait = false
    @Environment(\.theme) private var theme

    var body: some View {
        Group {
            if portrait {
                RemoteImage(url: url, maxPixel: size * 2, contentMode: .fill) { fallback }
                    .clipShape(Circle())
            } else {
                if let dark = url?.onDark {
                    RemoteImage(url: dark, maxPixel: size * 2, contentMode: .fit) { RemoteImage(url: url, maxPixel: size * 2, contentMode: .fit) { fallback } }
                } else {
                    RemoteImage(url: url, maxPixel: size * 2, contentMode: .fit) { fallback }
                }
            }
        }
        .frame(width: size, height: size)
    }

    private var fallback: some View {
        ZStack {
            Circle().fill(theme.raised)
            Text(SportsFormat.monogram(name))
                .font(.system(size: max(18, size * 0.34), weight: .sportsBold))
                .foregroundStyle(theme.inkMuted)
        }
    }
}

/// "LIVE · 67'" in red, a start time, or the final status.
struct SportsStatusPill: View {
    let game: SportsGame
    var large = false
    @Environment(\.theme) private var theme

    var body: some View {
        if Studio.on { studio } else { classic }
    }

    @ViewBuilder private var studio: some View {
        let text = SportsFormat.status(game)
        if game.isLive {
            SportsLivePill(text: game.detail.isEmpty ? "Live" : text, large: large)
        } else {
            Text(text).font(.studio(large ? Studio.labelSize : Studio.metaSize, .medium)).foregroundStyle(theme.inkMuted).lineLimit(1)
        }
    }

    private var classic: some View {
        let text = SportsFormat.status(game)
        return HStack(spacing: 8) {
            if game.isLive {
                Circle().fill(.white).frame(width: 8, height: 8)
                Text("LIVE").fontWeight(.heavy)
                if !game.detail.isEmpty { Text(text).lineLimit(1) }
            } else {
                Text(text).lineLimit(1)
            }
        }
        .font(large ? .harborCaption : .harborTiny)
        .foregroundStyle(game.isLive ? .white : theme.inkMuted)
        .padding(.horizontal, large ? 16 : 12)
        .padding(.vertical, large ? 8 : 5)
        .background(game.isLive ? theme.danger : theme.raised.opacity(0.9), in: Capsule(style: .continuous))
    }
}

/// One scoreboard card: league, status, both sides with their published scores, and a context line.
struct SportsGameCard: View {
    let game: SportsGame
    var followed = false
    var onFocus: ((SportsGame) -> Void)? = nil
    let action: () -> Void

    static let size = CGSize(width: 470, height: 264)

    @Environment(\.theme) private var theme
    @FocusState private var focused: Bool

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                header
                Spacer(minLength: 8)
                if game.isFieldEvent { fieldBody } else { sidesBody }
                Spacer(minLength: 8)
                footer
            }
            .padding(22)
            .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
            .background(SportsCardFill())
            .overlay(alignment: .top) {
                if game.isLive, !Studio.on { Rectangle().fill(theme.danger).frame(height: 4) }
            }
        }
        .buttonStyle(CardButtonStyle(focusScale: 1.06))
        .focused($focused)
        .onChange(of: focused) { _, now in if now { onFocus?(game) } }
        .accessibilityLabel(accessibilityText)
    }

    private var header: some View {
        HStack(spacing: 10) {
            if let league = game.leagueDef {
                SportsLogo(url: league.logoURL, name: league.name, size: 30)
                Text(league.name).font(.harborTiny).foregroundStyle(theme.inkMuted).lineLimit(1)
            } else {
                Text(game.league).font(.harborTiny).foregroundStyle(theme.inkMuted)
            }
            if followed {
                Image(systemName: "star.fill").font(.system(size: 18)).foregroundStyle(theme.sportsTag)
            }
            Spacer(minLength: 8)
            SportsStatusPill(game: game)
        }
    }

    private var sidesBody: some View {
        VStack(spacing: 14) {
            sideRow(game.home, other: game.away)
            if !game.away.name.isEmpty { sideRow(game.away, other: game.home) }
        }
    }

    private func sideRow(_ side: SportsSide, other: SportsSide) -> some View {
        let open = SportsSettings.shared.shows(game)
        let lost = open && game.state == .post && other.winner && !side.winner
        return HStack(spacing: 14) {
            SportsLogo(url: side.logoURL, name: side.name, size: 48, portrait: side.isAthlete)
            if let rank = side.rank {
                Text("\(rank)").font(.harborTiny).foregroundStyle(theme.sportsQuiet)
            }
            Text(side.name).font(.harborLabel).fontWeight(open && side.winner ? .sportsBold : .medium)
                .foregroundStyle(lost ? theme.inkMuted : theme.ink).lineLimit(1).minimumScaleFactor(0.75)
            if side.serving == true, game.isLive {
                Circle().fill(theme.sportsMark).frame(width: 9, height: 9)
            }
            Spacer(minLength: 8)
            if open, game.state != .pre, !side.score.isEmpty {
                Text(side.score).font(.system(size: 34, weight: .sportsBold)).monospacedDigit()
                    .foregroundStyle(lost ? theme.inkMuted : theme.ink)
            } else if game.state == .pre, let record = side.record {
                Text(record).font(.harborTiny).foregroundStyle(theme.sportsQuiet)
            }
        }
    }

    private var fieldBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(game.title).font(.harborLabel).fontWeight(.sportsBold).foregroundStyle(theme.ink).lineLimit(2)
            let leaders = game.field.isEmpty ? [game.home, game.away].filter { !$0.name.isEmpty } : Array(game.field.prefix(3))
            if game.state != .pre, SportsSettings.shared.shows(game) {
                ForEach(Array(leaders.prefix(3).enumerated()), id: \.offset) { _, side in
                    HStack(spacing: 10) {
                        Text(side.score.isEmpty ? "–" : side.score).font(.harborTiny).monospacedDigit().foregroundStyle(theme.sportsQuiet)
                            .frame(width: 58, alignment: .leading)
                        Text(side.name).font(.harborCaption).foregroundStyle(theme.inkMuted).lineLimit(1)
                    }
                }
            }
        }
    }

    private var footer: some View {
        let text = (SportsSettings.shared.shows(game) ? game.moment : nil) ?? SportsFormat.stage(game) ?? SportsFormat.broadcasts(game) ?? game.context?.venue.nilIfEmpty
        return Text(text ?? " ").font(.harborTiny).foregroundStyle(theme.sportsQuiet).lineLimit(1)
    }

    private var accessibilityText: String {
        var parts = [game.title, SportsFormat.status(game)]
        if SportsSettings.shared.shows(game), game.state != .pre, !game.home.score.isEmpty, !game.isFieldEvent {
            parts.append("\(game.home.name) \(game.home.score), \(game.away.name) \(game.away.score)")
        }
        return parts.joined(separator: ", ")
    }
}

/// A rail of game cards.
struct SportsGameRail: View {
    let title: String
    var subtitle: String? = nil
    let games: [SportsGame]
    var onFocus: ((SportsGame) -> Void)? = nil

    @Environment(\.navigate) private var navigate
    @State private var favorites = SportsFavoritesStore.shared

    var body: some View {
        CardRow(title: title, subtitle: subtitle, items: games, id: \.uid, spacing: SportsLook.gap(30)) { game in
            SportsGameCard(game: game, followed: favorites.involvesFollowedTeam(game), onFocus: onFocus) {
                navigate(SportsRoutes.match(game))
            }
            .contextMenu {
                if game.state == .pre, game.start != nil { Button(SportsAlerts.shared.isSet(game.uid) ? "Remove the reminder" : "Remind me") { SportsAlerts.shared.toggle(game) } }
                if !SportsSettings.shared.shows(game) { Button("Show score") { SportsSettings.shared.revealed.insert(game.uid) } }
                if let group = SportsLeagueCatalog.group(game.group) {
                    Button("Stop showing \(group.name.lowercased())", role: .destructive) { favorites.choose(groups: favorites.groups.subtracting([group.key])) }
                }
            }
        }
    }
}

/// A block of read-only content that can take focus, so long pages scroll with the remote.
struct SportsFocusBlock<Content: View>: View {
    @ViewBuilder var content: () -> Content
    @Environment(\.theme) private var theme
    @FocusState private var focused: Bool

    var body: some View {
        if Studio.on {
            padded
                .background(theme.surface, in: RoundedRectangle(cornerRadius: Studio.cardRadius, style: .continuous))
                .focusable(true)
                .focused($focused)
                .studioFocus(focused, scale: 1)
                .zIndex(focused ? 1 : 0)
        } else {
            classic
        }
    }

    private var padded: some View {
        content()
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var classic: some View {
        padded
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(focused ? theme.raised : theme.surface.opacity(0.55))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(focused ? theme.ink.opacity(0.8) : .clear, lineWidth: 3)
            )
            .focusable(true)
            .focused($focused)
            .animation(AppSettings.shared[.reduceMotion] ? nil : .easeOut(duration: 0.15), value: focused)
    }
}

/// The Sports room's pushed screens.
enum SportsRoutes {
    static func match(_ game: SportsGame) -> Route { Route(id: "sports-match:\(game.uid)") { SportsMatchDetailView(game: game).environment(\.steadyRows, true) } }
    static func standings(leagueTag: String, highlight: [String] = []) -> Route {
        Route(id: "sports-standings:\(leagueTag)") { SportsStandingsView(leagueTag: leagueTag, highlightTeamIDs: highlight) }
    }
    static func team(_ team: SportsTeam) -> Route { Route(id: "sports-team:\(team.uid)") { SportsTeamView(team: team).environment(\.steadyRows, true) } }
    static func player(id: String, name: String, league: SportsLeague) -> Route {
        Route(id: "sports-player:\(league.key):\(id)") { SportsPlayerView(playerID: id, name: name, league: league) }
    }
    static var manage: Route { Route(id: "sports-manage") { SportsManageView().environment(\.steadyRows, true) } }
    static var choose: Route { Route(id: "sports-choose") { ScrollView { SportsSetupView().padding(.top, 50).padding(.bottom, 100) } } }
    static func teamPicker(_ league: SportsLeague) -> Route { Route(id: "sports-teams:\(league.key)") { SportsTeamPickerView(league: league) } }
    static func esports(_ match: SportsEsportsMatch) -> Route { Route(id: "sports-esports:\(match.id)") { SportsEsportsMatchView(match: match).environment(\.steadyRows, true) } }
    static func esportsTeam(_ club: SportsEsportsClub) -> Route { Route(id: "sports-esports-team:\(club.id)") { SportsEsportsTeamView(club: club).environment(\.steadyRows, true) } }
    static func esportsRanking(_ title: SportsEsportsTitle) -> Route { Route(id: "sports-esports-ranking") { SportsEsportsRankingView(title: title) } }
    static func esportsSchedule(_ title: SportsEsportsTitle?) -> Route { Route(id: "sports-esports-schedule") { SportsEsportsScheduleView(title: title ?? .valorant).environment(\.steadyRows, true) } }
    static func esportsEvent(_ event: SportsEsportsTournament) -> Route { Route(id: "sports-esports-event:\(event.id)") { SportsEsportsEventView(event: event) } }
    static func esportsPicker(_ title: SportsEsportsTitle?) -> Route { Route(id: "sports-esports-picker") { SportsEsportsPickerView(title: title ?? .valorant) } }
    static func scan(title: String, app: String, url: String) -> Route { Route(id: "sports-scan:\(url)") { SportsScanView(title: title, app: app, url: url) } }
}
