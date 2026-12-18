import SwiftUI

// Esports in the Sports room: the hub under the Esports chip, its cards, and how Twitch and YouTube are opened.

extension SportsEsportsTitle {
    var accent: Color { SportsRGB(hex: accentHex)?.color ?? .accentColor }
    /// The game's name and numbers: its own colour in the classic look, quiet in Studio.
    func mark(_ theme: HarborTheme) -> Color { Studio.on ? theme.inkMuted : accent }
}

/// Twitch and YouTube only play in their own apps on Apple TV, so Harbor opens them there at the right place.
/// Without the app, a code to scan takes over.
enum SportsHandoff {
    @MainActor static func twitch(_ channel: SportsTwitchChannel, navigate: @escaping (Route) -> Void) {
        open(channel.appURL, title: channel.name, app: "Twitch", web: channel.url.absoluteString, navigate: navigate)
    }
    @MainActor static func youtube(id: String, start: Int, title: String, navigate: @escaping (Route) -> Void) {
        let query = "v=\(id)" + (start > 0 ? "&t=\(start)s" : "")
        guard let url = URL(string: "youtube://www.youtube.com/watch?\(query)") else { return }
        open(url, title: title, app: "YouTube", web: "https://www.youtube.com/watch?\(query)", navigate: navigate)
    }
    @MainActor static func stream(_ stream: SportsEsportsStream, navigate: @escaping (Route) -> Void) {
        let last = stream.url.components(separatedBy: CharacterSet(charactersIn: "/=")).last ?? ""
        if stream.platform == .kick {
            navigate(SportsRoutes.scan(title: stream.title.isEmpty ? last : stream.title, app: "Kick", url: stream.url))
        } else if stream.platform == .youtube { youtube(id: last, start: 0, title: stream.title, navigate: navigate) } else {
            twitch(SportsTwitchChannel(login: last, name: stream.title.isEmpty ? last : stream.title, titles: []), navigate: navigate)
        }
    }
    @MainActor private static func open(_ url: URL, title: String, app: String, web: String, navigate: @escaping (Route) -> Void) {
        UIApplication.shared.open(url) { opened in
            if !opened { Task { @MainActor in navigate(SportsRoutes.scan(title: title, app: app, url: web)) } }
        }
    }
}

struct SportsScanView: View {
    let title: String
    let app: String
    let url: String
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 80) {
            QRCodeView(string: url, size: 360)
            VStack(alignment: .leading, spacing: 20) {
                Text(app).font(.harborTiny).textCase(Studio.on ? nil : .uppercase).tracking(Studio.on ? 0 : 2.5).foregroundStyle(theme.sportsTag)
                Text(title).font(.harborTitle).foregroundStyle(theme.ink).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                Text("\(app) didn't open. If it isn't on this Apple TV yet, get it from the App Store and this opens with one press. Or scan the code to watch on your phone.")
                    .font(.harborBody).foregroundStyle(theme.inkMuted)
            }
            .frame(maxWidth: 760, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).padding(Metrics.gutter).focusable()
    }
}

// MARK: - Hub

/// Everything under the Esports chip.
struct SportsEsportsHub: View {
    let board: SportsBoardStore
    @Binding var title: SportsEsportsTitle?
    @State private var store = SportsEsportsStore.shared
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    private var titles: [SportsEsportsTitle] { title.map { [$0] } ?? board.esportsTitles }

    var body: some View {
        let live = store.live(title), upcoming = store.upcoming(title), recent = store.recent(title)
        let failed = titles.filter { board.esportsFailed.contains($0) }
        Group {
            chips
            SportsEsportsTeamsRail(title: title)
            if !live.isEmpty { SportsEsportsRail(name: "Live now", subtitle: "\(live.count) in progress", matches: live) }
            SportsTwitchRail(titles: titles)
            let big = upcoming.filter(store.isBig), other = upcoming.filter { !store.isBig($0) }
            if !big.isEmpty { SportsEsportsRail(name: "Big matches coming up", matches: Array(big.prefix(30))) }
            if !other.isEmpty { SportsEsportsRail(name: big.isEmpty ? "Coming up" : "Also coming up", matches: Array(other.prefix(30))) }
            ForEach(titles) { SportsEsportsRankRail(title: $0) }
            ForEach(titles.filter(\.isRiot)) { SportsEsportsEventRail(title: $0) }
            if !recent.isEmpty {
                let best = recent.prefix(60).filter(store.isBig)
                SportsEsportsRail(name: "Results", matches: Array((best + recent.prefix(60).filter { !store.isBig($0) }).prefix(40)))
            }
        }
        if !board.esportsLoaded {
            RowSkeleton(title: "Esports", style: .landscape)
        } else if failed.count == titles.count, live.isEmpty, upcoming.isEmpty, recent.isEmpty {
            StatusView(symbol: "wifi.exclamationmark", title: "Couldn't load esports", message: "The schedule feeds did not answer.", actionTitle: "Try again") { Task { await board.refreshEsports() } }
        }
        Text(footer(failed)).font(.harborTiny).foregroundStyle(theme.inkMuted).padding(.horizontal, Metrics.gutter)
    }

    private func footer(_ failed: [SportsEsportsTitle]) -> String {
        let sources = "Schedules from \(titles.map(\.sourceName).formatted(.list(type: .and)))."
        return failed.isEmpty ? sources : sources + " No answer right now from \(failed.map(\.sourceName).formatted(.list(type: .and)))."
    }

    private var chips: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 14) {
                if board.esportsTitles.count > 1 {
                    Chip(title: "All games", selected: title == nil) { title = nil }
                    ForEach(board.esportsTitles) { t in Chip(title: t.name, selected: title == t) { title = t } }
                }
                Button { navigate(SportsRoutes.esportsSchedule(title ?? board.esportsTitles.first)) } label: { Label("Full schedule", systemImage: "calendar") }
                    .buttonStyle(HarborButtonStyle(.ghost, compact: true)).padding(.leading, 12)
                Button { navigate(SportsRoutes.esportsRanking(title ?? board.esportsTitles.first ?? .valorant)) } label: { Label("Rankings", systemImage: "list.number") }.buttonStyle(HarborButtonStyle(.ghost, compact: true))
                Button { navigate(SportsRoutes.esportsPicker(title ?? board.esportsTitles.first)) } label: { Label("Add teams", systemImage: "star") }.buttonStyle(HarborButtonStyle(.ghost, compact: true))
            }
            .padding(.horizontal, Metrics.gutter).padding(.vertical, 14)
        }
        .scrollClipDisabled().focusSection()
    }
}

/// The picture behind the Esports hub: the chosen game's own art.
struct SportsEsportsBanner: View {
    let title: SportsEsportsTitle?
    @State private var board = SportsBoardStore.shared
    @State private var store = SportsEsportsStore.shared
    @Environment(\.theme) private var theme

    var body: some View {
        let game = title ?? store.teams.first?.title ?? (board.esportsTitles.contains(.valorant) ? .valorant : board.esportsTitles.first ?? .valorant)
        ZStack(alignment: .bottomLeading) {
            SportsEsportsArt(title: game)
                .frame(maxWidth: .infinity).frame(height: 460).clipped()
            LinearGradient(colors: [theme.canvas.opacity(0.35), theme.canvas.opacity(0.2), theme.canvas], startPoint: .top, endPoint: .bottom)
            LinearGradient(colors: [theme.canvas.opacity(0.85), .clear], startPoint: .leading, endPoint: .center)
            VStack(alignment: .leading, spacing: 8) {
                Text(title?.name ?? "Esports").font(.harborHero).foregroundStyle(theme.ink)
                Text(line).font(.harborBody).foregroundStyle(Studio.on ? theme.inkMuted : theme.ink.opacity(0.85)).lineLimit(2).frame(maxWidth: 1100, alignment: .leading)
            }
            .padding(.horizontal, Metrics.gutter + Metrics.roomInset).padding(.bottom, 24)
        }
        .frame(height: 460).padding(.horizontal, -Metrics.roomInset)
    }

    /// The next thing worth knowing, in a sentence.
    private var line: String {
        let live = store.live(title)
        if let mine = live.first(where: store.follows) { return "\(mine.teams.map(\.name).joined(separator: " vs ")) is live now." }
        if let club = store.teams.first(where: { title == nil || $0.title == title }), let next = store.next(for: club), let side = next.side(of: club) {
            return "\(club.name) play \(side.other.isDecided ? side.other.name : "next"): \(SportsFormat.start(next.start)), \(next.eventName)."
        }
        if !live.isEmpty { return "\(live.count) \(live.count == 1 ? "series" : "series") live now." }
        if let next = store.upcoming(title).first { return "Next: \(next.teams.map(\.name).joined(separator: " vs ")), \(SportsFormat.start(next.start))." }
        return "Schedules, rankings, teams and official streams."
    }
}

/// A game's art, filling the width with the top of the picture kept: that is where the faces are.
struct SportsEsportsArt: View {
    let title: SportsEsportsTitle
    @Environment(\.theme) private var theme
    var body: some View {
        Color.clear.overlay(alignment: title == .lol ? .top : .center) {
            RemoteImage(url: title.art, maxPixel: 1920, contentMode: .fill) { theme.raised }
                .aspectRatio(title == .lol ? 1215.0 / 717 : title == .valorant ? 1440.0 / 427 : 1920.0 / 620, contentMode: .fill)
        }
    }
}

/// On the mixed Sports home: only what matters from esports. The hub has the rest.
struct SportsEsportsSection: View {
    let board: SportsBoardStore
    @State private var store = SportsEsportsStore.shared

    var body: some View {
        let mine = store.upcoming(nil).filter(store.follows)
        let live = store.live(nil).filter { !SportsFavoritesStore.shared.showsOnlyMine || store.follows($0) }
        let onlyMine = SportsFavoritesStore.shared.showsOnlyMine
        let soon = mine.isEmpty && !onlyMine ? store.upcoming(nil) : mine
        if !live.isEmpty { SportsEsportsRail(name: "Esports live", matches: live) }
        if !soon.isEmpty { SportsEsportsRail(name: mine.isEmpty ? "Esports coming up" : "Your esports teams play next", matches: Array(soon.prefix(20))) }
    }
}

// MARK: - Rails

struct SportsEsportsRail: View {
    let name: String
    var subtitle: String? = nil
    let matches: [SportsEsportsMatch]
    @Environment(\.navigate) private var navigate

    var body: some View {
        CardRow(title: name, subtitle: subtitle, items: matches, id: \.id, spacing: SportsLook.gap(30)) { match in
            SportsEsportsCard(match: match) { navigate(SportsRoutes.esports(match)) }
        }
    }
}

/// Followed esports teams, or the best ranked ones to pick from.
struct SportsEsportsTeamsRail: View {
    let title: SportsEsportsTitle?
    /// Keeps the offers on screen while several teams are being picked.
    var isPicking = false
    @State private var store = SportsEsportsStore.shared
    @State private var board = SportsBoardStore.shared
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    private struct Slot: Identifiable { var club: SportsEsportsClub?; var id: String { club?.id ?? "add" } }

    var body: some View {
        let mine = store.teams.filter { title == nil || $0.title == title }
        if mine.isEmpty || isPicking {
            let offers = store.suggestions(title.map { [$0] } ?? board.esportsTitles)
            if !offers.isEmpty {
                CardRow(title: isPicking ? "Esports teams" : "Follow your teams", subtitle: "Press a team to follow it", items: Array(offers.prefix(30)), id: \.id, spacing: SportsLook.gap(28)) { SportsEsportsFollowTile(club: $0) }
            }
        } else {
            CardRow(title: "Your esports teams", items: mine.map { Slot(club: $0) } + [Slot(club: nil)], id: \.id, spacing: SportsLook.gap(34)) { slot in
                if let club = slot.club { SportsEsportsTeamTile(club: club) } else {
                    Button { navigate(SportsRoutes.esportsPicker(title ?? board.esportsTitles.first)) } label: {
                        VStack(spacing: 16) {
                            Image(systemName: "plus").font(.system(size: Studio.on ? 40 : 54, weight: Studio.on ? .medium : .semibold))
                            Text("Add teams").font(.harborLabel)
                        }
                        .foregroundStyle(theme.inkMuted).frame(width: 260, height: SportsTeamTile.size.height).background(theme.surface)
                    }
                    .buttonStyle(CardButtonStyle(focusScale: 1.06))
                }
            }
        }
    }
}

/// A crest that follows or unfollows its team when pressed.
struct SportsEsportsFollowTile: View {
    let club: SportsEsportsClub
    var width: CGFloat = 220
    @State private var store = SportsEsportsStore.shared
    @Environment(\.theme) private var theme

    var body: some View {
        let on = store.follows(club)
        VStack(spacing: Studio.on ? 20 : 12) {
            Button { store.toggle(club) } label: {
                SportsLogo(url: club.logoURL, name: club.name, size: Studio.on ? 96 : 116).offset(y: Studio.on ? 14 : 0).frame(width: width, height: 180).background(on ? (Studio.on ? theme.raised : theme.accentSoft) : theme.surface)
                    .overlay(alignment: .topTrailing) {
                        Image(systemName: on ? "star.fill" : "star").font(.system(size: 24)).foregroundStyle(on ? theme.sportsMark : theme.inkSubtle).padding(12)
                    }
                    .overlay(alignment: .topLeading) {
                        Text(club.title.shortName).font(.system(size: Studio.on ? Studio.microSize : 15, weight: Studio.on ? .medium : .bold)).foregroundStyle(club.title.mark(theme)).padding(12)
                    }
            }
            .buttonStyle(CardButtonStyle())
            .accessibilityLabel("\(club.name), \(club.title.name), \(on ? "following" : "not following")")
            VStack(spacing: 2) {
                Text(club.name).font(.harborTiny).foregroundStyle(on ? theme.ink : theme.inkMuted)
                if !club.region.isEmpty { Text(club.region).font(.system(size: Studio.on ? Studio.microSize : 16)).foregroundStyle(theme.sportsQuiet) }
            }
            .lineLimit(1).frame(width: width)
        }
    }
}

/// A followed esports team: rank, form, and its match now or next.
struct SportsEsportsTeamTile: View {
    let club: SportsEsportsClub
    @State private var store = SportsEsportsStore.shared
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    var body: some View {
        let row = store.rankings[club.title]?.row(for: club), next = store.next(for: club), results = store.results(for: club)
        Button { navigate(SportsRoutes.esportsTeam(club)) } label: {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 20) {
                    SportsLogo(url: store.filled(club).logoURL, name: club.name, size: 92)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(club.name).font(.harborLabel).fontWeight(.sportsBold).foregroundStyle(theme.ink).lineLimit(2).minimumScaleFactor(0.8)
                        Text([club.title.shortName, row.map { "#\($0.rank) in the world" }].compactMap { $0 }.joined(separator: " · ")).font(.harborTiny).foregroundStyle(theme.inkMuted).lineLimit(1)
                        SportsEsportsForm(club: club, results: Array(results.prefix(5)))
                    }
                }
                Spacer(minLength: 10)
                Rectangle().fill(Studio.on ? theme.edgeSoft : .white.opacity(0.14)).frame(height: 1)
                Spacer(minLength: 10)
                VStack(alignment: .leading, spacing: 8) {
                    if let next, let side = next.side(of: club) {
                        line(side.other, next.state == .live ? "\(side.mine.score ?? 0)–\(side.other.score ?? 0) vs \(side.other.name)" : "vs \(side.other.name)", next.state == .live ? (Studio.on ? "Live" : "LIVE") : SportsFormat.start(next.start))
                    } else { Text("No match scheduled yet").font(.harborTiny).foregroundStyle(theme.inkMuted) }
                    if let last = results.first, let side = last.side(of: club) {
                        line(side.other, "\(side.mine.winner == true ? "W" : "L") \(side.mine.score ?? 0)–\(side.other.score ?? 0) vs \(side.other.name)", SportsFormat.day(last.start))
                    }
                }
            }
            .padding(24)
            .frame(width: SportsTeamTile.size.width, height: SportsTeamTile.size.height, alignment: .topLeading)
            .background {
                let tint = SportsRGB(hex: club.title.accentHex)?.backdrop.color ?? theme.raised
                ZStack {
                    theme.surface
                    if !Studio.on { LinearGradient(colors: [tint.opacity(0.7), tint.opacity(0.12)], startPoint: .topLeading, endPoint: .bottomTrailing) }
                }
            }
            .overlay(alignment: .top) { if next?.state == .live, !Studio.on { Rectangle().fill(theme.danger).frame(height: 5) } }
        }
        .buttonStyle(CardButtonStyle(focusScale: 1.06))
        .contextMenu { Button("Unfollow \(club.name)", role: .destructive) { store.toggle(club) } }
    }

    private func line(_ other: SportsEsportsTeam, _ text: String, _ detail: String) -> some View {
        HStack(spacing: 12) {
            SportsLogo(url: other.logoURL, name: other.name, size: 32)
            Text(text).font(.harborCaption).foregroundStyle(theme.ink).lineLimit(1)
            Spacer(minLength: 8)
            if Studio.on, detail == "Live" {
                SportsLivePill()
            } else {
                Text(detail).font(.harborTiny).foregroundStyle(detail == "LIVE" ? theme.danger : theme.inkMuted).lineLimit(1).fixedSize()
            }
        }
    }
}

/// The last results as W and L, newest first.
struct SportsEsportsForm: View {
    let club: SportsEsportsClub
    let results: [SportsEsportsMatch]
    var body: some View {
        HStack(spacing: 7) {
            ForEach(results) { match in
                let won = match.side(of: club)?.mine.winner == true
                if Studio.on {
                    SportsResultMark(letter: won ? "W" : "L", won: won)
                } else {
                    Text(won ? "W" : "L").font(.system(size: 17, weight: .heavy)).foregroundStyle(.white).frame(width: 28, height: 28)
                        .background(won ? Color(red: 0.16, green: 0.55, blue: 0.33) : Color(red: 0.72, green: 0.22, blue: 0.22), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
            }
        }
    }
}

/// Official channels on air, with Twitch's own still.
struct SportsTwitchRail: View {
    let titles: [SportsEsportsTitle]
    @State private var store = SportsEsportsStore.shared
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    var body: some View {
        let channels = SportsTwitch.channels.filter { store.liveChannels?.contains($0.login) == true && !Set($0.titles).isDisjoint(with: titles) }
        if !channels.isEmpty {
            CardRow(title: "On Twitch now", subtitle: "Official channels, sometimes with reruns. Opens the Twitch app", items: channels, id: \.id, spacing: SportsLook.gap(34)) { channel in
                VStack(alignment: .leading, spacing: Studio.on ? 22 : 14) {
                    Button { SportsHandoff.twitch(channel) { navigate($0) } } label: {
                        RemoteImage(url: channel.preview(), maxPixel: 880, contentMode: .fill) { theme.raised }
                            .frame(width: 440, height: 248)
                            .overlay(alignment: .topLeading) {
                                if Studio.on {
                                    SportsLivePill(text: "On air").padding(14)
                                } else {
                                    Text("ON AIR").font(.harborTiny).fontWeight(.heavy).foregroundStyle(.white).padding(.horizontal, 12).padding(.vertical, 5).background(theme.danger, in: Capsule()).padding(14)
                                }
                            }
                    }
                    .buttonStyle(CardButtonStyle()).accessibilityLabel("Watch \(channel.name) on Twitch")
                    .contextMenu { Button(SportsAlerts.shared.follows(channel) ? "Stop telling me when it goes live" : "Tell me when it goes live") { SportsAlerts.shared.toggle(channel) } }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(channel.name).font(.harborCaption).foregroundStyle(theme.ink)
                        Text(channel.titles.map(\.name).joined(separator: ", ")).font(.harborTiny).foregroundStyle(theme.sportsQuiet)
                    }
                }
            }
        }
    }
}

/// The top of one game's ranking.
struct SportsEsportsRankRail: View {
    let title: SportsEsportsTitle
    @State private var store = SportsEsportsStore.shared
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    private struct Slot: Identifiable { var row: SportsEsportsRanking.Row?; var id: String { row?.id ?? "all" } }

    var body: some View {
        if let ranking = store.rankings[title] {
            CardRow(title: "\(title.name) rankings", subtitle: ranking.source, items: ranking.rows.prefix(10).map { Slot(row: $0) } + [Slot(row: nil)], id: \.id, spacing: SportsLook.gap(28)) { slot in
                if let row = slot.row {
                    Button { navigate(SportsRoutes.esportsTeam(store.filled(row.club))) } label: {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(alignment: .top) {
                                Text("\(row.rank)").font(.system(size: Studio.on ? 48 : 60, weight: Studio.on ? .semibold : .black)).monospacedDigit().foregroundStyle(Studio.on ? theme.ink : title.accent)
                                Spacer()
                                SportsLogo(url: store.filled(row.club).logoURL, name: row.club.name, size: 84)
                            }
                            Spacer(minLength: 0)
                            Text(row.club.name).font(.harborLabel).fontWeight(.sportsBold).foregroundStyle(theme.ink).lineLimit(1).minimumScaleFactor(0.7)
                            HStack(spacing: 10) {
                                Text("\(row.points) pts").monospacedDigit()
                                SportsRankChange(change: row.change)
                                if store.follows(row.club) { Image(systemName: "star.fill").foregroundStyle(theme.sportsTag) }
                            }
                            .font(.harborTiny).foregroundStyle(theme.inkMuted)
                        }
                        .padding(22).frame(width: 290, height: 250).background(SportsCardFill())
                    }
                    .buttonStyle(CardButtonStyle(focusScale: 1.06))
                } else {
                    Button { navigate(SportsRoutes.esportsRanking(title)) } label: {
                        VStack(spacing: 14) { Image(systemName: "list.number").font(.system(size: 44)); Text("All \(ranking.rows.count)").font(.harborLabel) }
                            .foregroundStyle(theme.inkMuted).frame(width: 220, height: 250).background(theme.surface)
                    }
                    .buttonStyle(CardButtonStyle(focusScale: 1.06))
                }
            }
        }
    }
}

struct SportsRankChange: View {
    let change: Int?
    var body: some View {
        if let change, change != 0 {
            Label("\(abs(change))", systemImage: change > 0 ? "arrowtriangle.up.fill" : "arrowtriangle.down.fill").labelStyle(.titleAndIcon)
                .foregroundStyle(change > 0 ? Color(red: 0.35, green: 0.8, blue: 0.5) : Color(red: 0.95, green: 0.45, blue: 0.45))
                .accessibilityLabel(change > 0 ? "Up \(change)" : "Down \(-change)")
        }
    }
}

struct SportsEsportsEventRail: View {
    let title: SportsEsportsTitle
    @State private var store = SportsEsportsStore.shared
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    var body: some View {
        if let events = store.events[title], !events.isEmpty {
            CardRow(title: "\(title.name) events", subtitle: "Tables and brackets", items: events, id: \.id, spacing: SportsLook.gap(28)) { event in
                Button { navigate(SportsRoutes.esportsEvent(event)) } label: {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(Studio.on ? (event.isOn ? "On now" : event.isOver ? "Finished" : "Next") : event.isOn ? "ON NOW" : event.isOver ? "FINISHED" : "NEXT")
                            .font(.harborTiny).tracking(Studio.on ? 0 : 2).foregroundStyle(event.isOn ? theme.danger : event.isOver ? theme.sportsQuiet : title.mark(theme))
                        Text(event.name).font(.harborRowTitle).foregroundStyle(theme.ink).lineLimit(2).multilineTextAlignment(.leading).minimumScaleFactor(0.8)
                        Spacer(minLength: 0)
                        Text("\(event.start.formatted(.dateTime.month(.abbreviated).day())) to \(event.end.formatted(.dateTime.month(.abbreviated).day().year()))").font(.harborTiny).foregroundStyle(theme.inkMuted)
                    }
                    .padding(24).frame(width: 420, height: 200, alignment: .topLeading)
                    .background {
                        let tint = SportsRGB(hex: title.accentHex)?.backdrop.color ?? theme.raised
                        ZStack { theme.surface; if !Studio.on { LinearGradient(colors: [tint.opacity(event.isOver ? 0.2 : 0.65), .clear], startPoint: .topLeading, endPoint: .bottomTrailing) } }
                    }
                }
                .buttonStyle(CardButtonStyle(focusScale: 1.06))
            }
        }
    }
}

// MARK: - Cards

/// "LIVE", a start time, or "Final" for an esports series.
struct SportsEsportsStatus: View {
    let match: SportsEsportsMatch
    var large = false
    @Environment(\.theme) private var theme

    var body: some View {
        if Studio.on, match.state == .live {
            SportsLivePill(large: large)
        } else if Studio.on {
            Text(when).font(.studio(large ? Studio.labelSize : Studio.metaSize, .medium)).foregroundStyle(theme.inkMuted).lineLimit(1)
        } else {
            classic
        }
    }

    private var when: String {
        let known = match.start > Date(timeIntervalSince1970: 0)
        return match.state == .upcoming ? (known ? SportsFormat.start(match.start) : "Time not set") : known ? SportsFormat.day(match.start) : "Final"
    }

    private var classic: some View {
        let live = match.state == .live, known = match.start > Date(timeIntervalSince1970: 0)
        return Text(live ? "LIVE" : match.state == .upcoming ? (known ? SportsFormat.start(match.start) : "Time not set") : known ? SportsFormat.day(match.start) : "Final")
            .font(large ? .harborCaption : .harborTiny).fontWeight(live ? .heavy : .regular).lineLimit(1)
            .foregroundStyle(live ? .white : theme.inkMuted)
            .padding(.horizontal, large ? 16 : 12).padding(.vertical, large ? 8 : 5)
            .background(live ? theme.danger : theme.raised.opacity(0.9), in: Capsule(style: .continuous))
    }
}

struct SportsEsportsCard: View {
    let match: SportsEsportsMatch
    var compact = false
    let action: () -> Void
    @State private var store = SportsEsportsStore.shared
    @Environment(\.theme) private var theme

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    if compact { Text(match.stage).font(.harborTiny).foregroundStyle(theme.sportsQuiet).lineLimit(1) } else {
                        Text(match.title.shortName).font(.harborTiny).fontWeight(Studio.on ? .medium : .bold).foregroundStyle(match.title.mark(theme)).lineLimit(1)
                        if store.follows(match) { Image(systemName: "star.fill").font(.system(size: 18)).foregroundStyle(theme.sportsTag) }
                    }
                    Spacer(minLength: 8)
                    SportsEsportsStatus(match: match)
                }
                Spacer(minLength: 8)
                VStack(spacing: compact ? 8 : 14) {
                    ForEach(Array(match.teams.prefix(2).enumerated()), id: \.offset) { _, team in
                        let lost = match.state == .recent && team.winner == false
                        HStack(spacing: 14) {
                            SportsLogo(url: store.logo(team.club(match.title)).flatMap { URL(string: $0) }, name: team.name, size: compact ? 34 : 48)
                            Text(team.name).font(compact ? .harborCaption : .harborLabel).fontWeight(team.winner == true ? .sportsBold : .medium)
                                .foregroundStyle(lost ? theme.inkMuted : theme.ink).lineLimit(1).minimumScaleFactor(0.75)
                            Spacer(minLength: 8)
                            if match.state != .upcoming, let score = team.score {
                                Text("\(score)").font(.system(size: compact ? 26 : 34, weight: .sportsBold)).monospacedDigit().foregroundStyle(lost ? theme.inkMuted : theme.ink)
                            }
                        }
                    }
                }
                Spacer(minLength: 8)
                if !compact { Text(footer).font(.harborTiny).foregroundStyle(theme.sportsQuiet).lineLimit(1) }
            }
            .padding(compact ? 18 : 22)
            .frame(width: compact ? 400 : SportsGameCard.size.width, height: compact ? 170 : SportsGameCard.size.height, alignment: .topLeading)
            .background(SportsCardFill())
            .overlay(alignment: .top) { if match.state == .live, !Studio.on { Rectangle().fill(theme.danger).frame(height: 4) } }
        }
        .buttonStyle(CardButtonStyle(focusScale: 1.06))
    }

    private var footer: String {
        var parts = [match.eventName, match.stage].filter { !$0.isEmpty }
        if let bestOf = match.bestOf { parts.append("Best of \(bestOf)") }
        // OpenDota publishes the kill count of the game in play, not a series score.
        if match.title == .dota2, match.state != .upcoming { parts.append("Kills") }
        return parts.isEmpty ? " " : parts.joined(separator: " · ")
    }
}
