import SwiftUI

// The personal rows of the Sports home: your teams, games you can watch, highlights, channels and news.

extension SportsClip {
    /// Plays in Harbor's own player, streamed from ESPN.
    @MainActor func play() {
        var request = PlaybackRequest(kind: .trailer, url: file ?? url, title: headline)
        request.subtitle = [leagueDef?.name, "Highlights from ESPN"].compactMap { $0 }.joined(separator: " · ")
        PlayerPresenter.shared.play(request)
        SportsFavoritesStore.shared.noteOpened(leagueKey: leagueDef?.key)
    }
}

/// Highlights that play right here.
struct SportsClipRail: View {
    let title: String
    var subtitle: String? = nil
    let clips: [SportsClip]
    @Environment(\.theme) private var theme

    private static let size = CGSize(width: 440, height: 248)

    var body: some View {
        if !clips.isEmpty {
            CardRow(title: title, subtitle: subtitle, items: clips, id: \.id, spacing: SportsLook.gap(34)) { clip in
                VStack(alignment: .leading, spacing: Studio.on ? 22 : 16) {
                    Button { clip.play() } label: {
                        RemoteImage(url: clip.imageURL, maxPixel: 880, contentMode: .fill) { theme.raised }
                            .frame(width: Self.size.width, height: Self.size.height)
                            .overlay { if !Studio.on { LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .center, endPoint: .bottom) } }
                            .overlay(alignment: .bottomLeading) {
                                if Studio.on {
                                    StudioBadge(text: clip.length, symbol: "play.fill").padding(12)
                                } else {
                                    HStack(spacing: 10) {
                                        Image(systemName: "play.fill").font(.system(size: 22, weight: .bold))
                                        Text(clip.length).font(.harborTiny).monospacedDigit()
                                    }
                                    .foregroundStyle(.white).padding(16)
                                }
                            }
                            .overlay(alignment: .topTrailing) {
                                if let league = clip.leagueDef {
                                    SportsLogo(url: league.logoURL, name: league.name, size: 34).padding(8)
                                        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 10, style: .continuous)).padding(12)
                                }
                            }
                    }
                    .buttonStyle(CardButtonStyle())
                    .accessibilityLabel("Play \(clip.headline)")
                    Text(clip.headline).font(Studio.on ? .studio(Studio.labelSize, .medium) : .harborCaption).foregroundStyle(Studio.on ? theme.ink : theme.inkMuted).lineLimit(2, reservesSpace: true)
                        .frame(width: Self.size.width, alignment: .leading)
                }
            }
        }
    }
}

/// A followed team at a glance: where it stands, how it has been doing, and its game now or next.
struct SportsTeamTile: View {
    let team: SportsTeam
    let card: SportsTeamCard?
    /// The scoreboard's copy of a game in progress, which has the score the schedule leaves out.
    let live: SportsGame?
    let action: () -> Void
    @Environment(\.theme) private var theme

    static let size = CGSize(width: 520, height: 300)

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 20) {
                    SportsLogo(url: team.logoURL, name: team.name, size: 92)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(team.name).font(.harborLabel).fontWeight(.sportsBold).foregroundStyle(theme.ink).lineLimit(2).minimumScaleFactor(0.8)
                        if let line = [card?.record.nilIfEmpty, card?.standing.nilIfEmpty].compactMap({ $0 }).first {
                            Text(card?.standing.nilIfEmpty ?? line).font(.harborTiny).foregroundStyle(theme.inkMuted).lineLimit(1)
                        }
                        if let form = card?.form, !form.isEmpty {
                            HStack(spacing: 7) {
                                ForEach(form) { game in
                                    if Studio.on {
                                        SportsResultMark(letter: game.result.rawValue, won: game.result == .win ? true : game.result == .loss ? false : nil)
                                    } else {
                                        Text(game.result.rawValue).font(.system(size: 17, weight: .heavy)).foregroundStyle(.white).frame(width: 28, height: 28)
                                            .background(game.result == .win ? Color(red: 0.16, green: 0.55, blue: 0.33) : game.result == .loss ? Color(red: 0.72, green: 0.22, blue: 0.22) : Color(white: 0.38),
                                                        in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                    }
                                }
                            }
                        }
                    }
                }
                Spacer(minLength: 10)
                Rectangle().fill(Studio.on ? theme.edgeSoft : .white.opacity(0.14)).frame(height: 1)
                Spacer(minLength: 10)
                footer
            }
            .padding(24)
            .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
            .background {
                ZStack {
                    theme.surface
                    if !Studio.on { LinearGradient(colors: [tint.opacity(0.75), tint.opacity(0.18)], startPoint: .topLeading, endPoint: .bottomTrailing) }
                }
            }
            .overlay(alignment: .top) { if live != nil, !Studio.on { Rectangle().fill(theme.danger).frame(height: 5) } }
        }
        .buttonStyle(CardButtonStyle(focusScale: 1.06))
    }

    private var tint: Color {
        [card?.color, card?.altColor].compactMap { $0.flatMap(SportsRGB.init(hex:)) }.first { $0.luminance > 0.02 }?.backdrop.color ?? theme.raised
    }

    @ViewBuilder
    private var footer: some View {
        if let live {
            let other = live.opponent(of: team), mine = other.id == live.away.id ? live.home : live.away
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 14) {
                    Text(SportsSettings.shared.shows(live) ? "\(mine.score)–\(other.score)" : "Live").font(.system(size: 38, weight: .sportsHeavy)).monospacedDigit().foregroundStyle(theme.ink)
                    SportsLogo(url: other.logoURL, name: other.name, size: 34)
                    Text(other.shortName).font(.harborCaption).foregroundStyle(theme.ink).lineLimit(1)
                    Spacer(minLength: 8)
                    SportsStatusPill(game: live).fixedSize()
                }
                if SportsSettings.shared.shows(live), let moment = live.moment { Text(moment).font(.harborTiny).foregroundStyle(theme.inkMuted).lineLimit(1) }
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                if let game = card?.next() {
                    row(symbol: "calendar", logo: game.opponent(of: team), text: "\(game.home.id == team.id ? "vs" : "at") \(game.opponent(of: team).shortName)", detail: SportsFormat.status(game))
                }
                if let game = card?.last, let r = game.result(for: team) {
                    row(symbol: "flag.checkered", logo: r.opponent, text: "\(SportsSettings.shared.shows(game) ? "\(r.letter) \(r.score)" : "Played") \(game.home.id == team.id ? "vs" : "at") \(r.opponent.shortName)", detail: game.start.map { SportsFormat.day($0) } ?? "")
                }
                if let card, card.next() == nil, card.last == nil {
                    Text("No games published").font(.harborTiny).foregroundStyle(theme.inkMuted)
                }
            }
        }
    }

    private func row(symbol: String, logo: SportsSide, text: String, detail: String) -> some View {
        HStack(spacing: 12) {
            SportsLogo(url: logo.logoURL, name: logo.name, size: 32)
            Text(text).font(.harborCaption).foregroundStyle(theme.ink).lineLimit(1)
            Spacer(minLength: 8)
            Text(detail).font(.harborTiny).foregroundStyle(theme.inkMuted).lineLimit(1)
        }
    }
}

struct SportsTeamsRail: View {
    @State private var favorites = SportsFavoritesStore.shared
    @State private var board = SportsBoardStore.shared
    @State private var home = SportsHomeStore.shared
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    @State private var esports = SportsEsportsStore.shared

    private struct Slot: Identifiable { var team: SportsTeam?; var club: SportsEsportsClub?; var id: String { team?.uid ?? club?.id ?? "add" } }

    var body: some View {
        CardRow(title: "Your teams", items: favorites.teams.map { Slot(team: $0) } + esports.teams.map { Slot(club: $0) } + [Slot()], id: \.id, spacing: SportsLook.gap(34)) { slot in
            if let team = slot.team {
                SportsTeamTile(team: team, card: home.cards[team.uid], live: board.live.first { favorites.followedTeam(in: $0)?.uid == team.uid }) { navigate(SportsRoutes.team(team)) }
                    .contextMenu { Button("Unfollow \(team.name)", role: .destructive) { favorites.toggle(team: team) } }
            } else if let club = slot.club {
                SportsEsportsTeamTile(club: club)
            } else {
                Button { navigate(SportsRoutes.manage) } label: {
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

/// Shown until a team is followed: the teams playing around now, one press each.
struct SportsTeamStarter: View {
    @State private var favorites = SportsFavoritesStore.shared
    @State private var board = SportsBoardStore.shared
    /// Kept while picking, so tiles stay put.
    @State private var offered: [SportsTeam] = []
    var onDone: () -> Void
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(alignment: .center, spacing: 30) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Make this page yours").font(.harborRowTitle).foregroundStyle(theme.ink)
                    Text(favorites.teams.isEmpty && SportsEsportsStore.shared.teams.isEmpty ? "Pick the teams you care about. Their games and highlights come first."
                         : "Following \((favorites.teams.map(\.name) + SportsEsportsStore.shared.teams.map(\.name)).formatted(.list(type: .and))).")
                        .font(.harborLabel).foregroundStyle(theme.inkMuted).lineLimit(1)
                }
                Spacer()
                if !favorites.teams.isEmpty || !SportsEsportsStore.shared.teams.isEmpty { Button("Done", action: onDone).buttonStyle(HarborButtonStyle(.primary, compact: true)) }
                Button("All leagues and teams") { navigate(SportsRoutes.manage) }.buttonStyle(HarborButtonStyle(.secondary, compact: true))
            }
            .padding(.horizontal, Metrics.gutter).focusSection()
            CardRow(title: nil, items: offered, id: \.uid, spacing: SportsLook.gap(28)) { team in
                let on = favorites.follows(teamID: team.id, leagueKey: team.leagueKey)
                VStack(spacing: Studio.on ? 20 : 12) {
                    Button { favorites.toggle(team: team) } label: {
                        SportsLogo(url: team.logoURL, name: team.name, size: 120).frame(width: 220, height: 180).background(on ? (Studio.on ? theme.raised : theme.accentSoft) : theme.surface)
                            .overlay(alignment: .topTrailing) {
                                Image(systemName: on ? "star.fill" : "star").font(.system(size: 24)).foregroundStyle(on ? theme.sportsMark : theme.inkSubtle).padding(12)
                            }
                    }
                    .buttonStyle(CardButtonStyle())
                    .accessibilityLabel("\(team.name), \(on ? "following" : "not following")")
                    Text(team.name).font(.harborTiny).foregroundStyle(on ? theme.ink : theme.inkMuted).lineLimit(1).frame(width: 220)
                }
            }
        }
        .onChange(of: board.all.count, initial: true) { if offered.count < 20 { offered = SportsHomeStore.suggestedTeams(board) } }
    }
}

/// Live games the viewer's own channels should be showing. Pressing one starts it.
struct SportsWatchRail: View {
    let items: [SportsWatchable]
    @State private var favorites = SportsFavoritesStore.shared
    @Environment(\.theme) private var theme
    @Environment(\.navigate) private var navigate

    var body: some View {
        CardRow(title: "Watch now", subtitle: "On your Live TV channels", items: items, id: \.id, spacing: SportsLook.gap(30)) { item in
            VStack(alignment: .leading, spacing: Studio.on ? 22 : 14) {
                SportsGameCard(game: item.game, followed: favorites.involvesFollowedTeam(item.game)) {
                    favorites.noteOpened(leagueKey: item.game.leagueDef?.key)
                    SportsWatchHooks.playChannel(item.match.channel, item.game)
                }
                .contextMenu { Button("Match centre") { navigate(SportsRoutes.match(item.game)) } }
                Label(item.isCertain ? "Watch on \(item.match.label)" : "Probably on \(item.match.label)", systemImage: "play.fill")
                    .font(.harborTiny).foregroundStyle(item.isCertain ? theme.ink : theme.inkMuted).lineLimit(1).frame(width: SportsGameCard.size.width, alignment: .leading)
            }
        }
    }
}

/// Says plainly what live games need. Harbor has no channels of its own.
struct SportsChannelsPrompt: View {
    @Environment(\.theme) private var theme
    @Environment(\.navigate) private var navigate

    var body: some View {
        HStack(spacing: 40) {
            Image(systemName: "tv.badge.wifi").font(.system(size: Studio.on ? 44 : 60)).foregroundStyle(theme.sportsMark)
            VStack(alignment: .leading, spacing: 8) {
                Text("Watch live games here").font(.harborRowTitle).foregroundStyle(theme.ink)
                Text("Add your TV provider's playlist, or pick a free channel list, and games on your channels get a Watch button. Free lists rarely carry the big leagues.")
                    .font(.harborLabel).foregroundStyle(theme.inkMuted)
            }
            Spacer(minLength: 0)
            Button("Add channels") { navigate(.liveSources) }.buttonStyle(HarborButtonStyle(.primary, compact: true))
        }
        .padding(36)
        .background(Studio.on ? theme.surface : theme.surface.opacity(0.8), in: RoundedRectangle(cornerRadius: Studio.on ? Studio.groupRadius : 26, style: .continuous))
        .padding(.horizontal, Metrics.gutter)
        .focusSection()
    }
}

/// The viewer's own sports channels, with what is on.
struct SportsChannelRail: View {
    let channels: [SportsChannelCandidate]

    var body: some View {
        let list = channels.compactMap { IPTVStore.shared.channel(id: $0.id) }
        if !list.isEmpty {
            CardRow(title: "Sports channels", subtitle: "From your Live TV", items: list, id: \.id) { LiveChannelCard(channel: $0, scope: .list(id: "sports-home", channels: list)) }
        }
    }
}
