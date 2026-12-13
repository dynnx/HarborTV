import SwiftUI

/// Esports rails inside the Sports room: live series, what is coming, and recent results per the publishers' feeds.
struct SportsEsportsSection: View {
    let board: SportsBoardStore
    /// True when Esports is the selected sport, so empty and error states are shown in full.
    var standalone = false

    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    var body: some View {
        let matches = board.esportsMatches
        let live = matches.filter { $0.state == .live }
        let upcoming = matches.filter { $0.state == .upcoming }
        let recent = matches.filter { $0.state == .recent }
        let failed = board.esportsTitles.filter { board.esportsFailed.contains($0) }

        if !board.esportsLoaded {
            if standalone { RowSkeleton(title: "Esports", style: .landscape) }
        } else if matches.isEmpty {
            if standalone {
                if failed.count == board.esportsTitles.count {
                    StatusView(symbol: "wifi.exclamationmark", title: "Couldn't load esports",
                               message: "The schedule feeds did not answer.", actionTitle: "Try again") {
                        Task { await board.refreshEsports() }
                    }
                } else {
                    StatusView(symbol: "gamecontroller", title: "No series right now",
                               message: "Nothing live, coming up or just finished in your esports titles.")
                }
            }
        } else {
            if !live.isEmpty { rail("Esports live", live) }
            if !upcoming.isEmpty { rail("Esports upcoming", Array(upcoming.prefix(40))) }
            if !recent.isEmpty { rail("Esports results", Array(recent.prefix(40))) }
            if !failed.isEmpty {
                Label("No answer from \(failed.map(\.sourceName).joined(separator: ", "))", systemImage: "exclamationmark.triangle")
                    .font(.harborTiny).foregroundStyle(theme.inkMuted)
                    .padding(.horizontal, Metrics.gutter)
            }
        }
    }

    private func rail(_ title: String, _ matches: [SportsEsportsMatch]) -> some View {
        CardRow(title: title, items: matches, id: \.id, spacing: 30) { match in
            SportsEsportsCard(match: match) { navigate(SportsRoutes.esports(match)) }
        }
    }
}

/// "LIVE", a start time, or "Final" for an esports series.
private struct SportsEsportsStatus: View {
    let match: SportsEsportsMatch
    var large = false
    @Environment(\.theme) private var theme

    var body: some View {
        let live = match.state == .live
        Text(live ? "LIVE" : (match.state == .upcoming ? SportsFormat.start(match.start) : "Final"))
            .font(large ? .harborCaption : .harborTiny).fontWeight(live ? .heavy : .regular)
            .foregroundStyle(live ? .white : theme.inkMuted)
            .padding(.horizontal, large ? 16 : 12).padding(.vertical, large ? 8 : 5)
            .background(live ? theme.danger : theme.raised.opacity(0.9), in: Capsule(style: .continuous))
    }
}

struct SportsEsportsCard: View {
    let match: SportsEsportsMatch
    let action: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    Text(match.title.name).font(.harborTiny).foregroundStyle(theme.inkMuted).lineLimit(1)
                    Spacer(minLength: 8)
                    SportsEsportsStatus(match: match)
                }
                Spacer(minLength: 8)
                VStack(spacing: 14) {
                    ForEach(Array(match.teams.prefix(2).enumerated()), id: \.offset) { _, team in
                        HStack(spacing: 14) {
                            SportsLogo(url: team.logoURL, name: team.name, size: 48)
                            Text(team.name).font(.harborLabel).fontWeight(team.winner == true ? .bold : .medium)
                                .foregroundStyle(team.winner == false ? theme.inkMuted : theme.ink).lineLimit(1).minimumScaleFactor(0.75)
                            Spacer(minLength: 8)
                            if match.state != .upcoming, let score = team.score {
                                Text("\(score)").font(.system(size: 34, weight: .bold)).monospacedDigit()
                                    .foregroundStyle(team.winner == false ? theme.inkMuted : theme.ink)
                            }
                        }
                    }
                }
                Spacer(minLength: 8)
                Text(footer).font(.harborTiny).foregroundStyle(theme.inkSubtle).lineLimit(1)
            }
            .padding(22)
            .frame(width: SportsGameCard.size.width, height: SportsGameCard.size.height, alignment: .topLeading)
            .background(LinearGradient(colors: [theme.elevated, theme.surface], startPoint: .top, endPoint: .bottom))
            .overlay(alignment: .top) {
                if match.state == .live { Rectangle().fill(theme.danger).frame(height: 4) }
            }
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

/// One esports series. Publisher streams are on Twitch and YouTube, which Apple TV cannot open in-app,
/// so the stream and the source page are offered as codes to scan.
struct SportsEsportsMatchView: View {
    let match: SportsEsportsMatch

    @State private var board = SportsBoardStore.shared
    @Environment(\.theme) private var theme

    /// The store's copy keeps refreshing; the pushed value is the fallback once it drops off the feed.
    private var shown: SportsEsportsMatch {
        board.esports[match.title]?.matches.first { $0.id == match.id } ?? match
    }

    var body: some View {
        let m = shown
        ScrollView {
            VStack(spacing: 40) {
                VStack(spacing: 22) {
                    HStack(spacing: 14) {
                        Text(m.title.name).font(.harborLabel).foregroundStyle(theme.inkMuted)
                        if !m.eventName.isEmpty { Text(m.eventName).font(.harborLabel).foregroundStyle(theme.inkSubtle).lineLimit(1) }
                        SportsEsportsStatus(match: m, large: true)
                    }
                    HStack(alignment: .center, spacing: 40) {
                        if let first = m.teams.first { side(first) }
                        scoreBlock(m)
                        if m.teams.count > 1 { side(m.teams[1]) }
                    }
                    Text(infoLine(m)).font(.harborCaption).foregroundStyle(theme.inkSubtle)
                }
                HStack(alignment: .top, spacing: 60) {
                    ForEach(Array(m.streams.prefix(2).enumerated()), id: \.offset) { _, stream in
                        code(title: stream.title.isEmpty ? "Official stream" : stream.title,
                             caption: stream.platform == .twitch ? "Watch on Twitch" : "Watch on YouTube", url: stream.url)
                    }
                    if !m.sourceURL.isEmpty {
                        code(title: m.title.sourceName, caption: "Match page", url: m.sourceURL)
                    }
                }
                Text("Scan with your phone to open. Scores from \(m.title.sourceName).")
                    .font(.harborCaption).foregroundStyle(theme.inkMuted)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, Metrics.gutter)
            .padding(.top, 60)
            .padding(.bottom, 100)
        }
        .task {
            while !Task.isCancelled, shown.state != .recent {
                try? await Task.sleep(for: SportsBoardStore.esportsInterval)
                await board.refreshEsports()
            }
        }
    }

    private func side(_ team: SportsEsportsTeam) -> some View {
        VStack(spacing: 12) {
            SportsLogo(url: team.logoURL, name: team.name, size: 170)
            Text(team.name).font(.harborRowTitle).foregroundStyle(theme.ink).lineLimit(2).multilineTextAlignment(.center)
            if team.winner == true {
                Label("Winner", systemImage: "checkmark.circle.fill").font(.harborCaption).foregroundStyle(theme.accent)
            }
        }
        .frame(width: 460)
    }

    @ViewBuilder
    private func scoreBlock(_ m: SportsEsportsMatch) -> some View {
        if m.state != .upcoming, m.teams.count > 1, let a = m.teams[0].score, let b = m.teams[1].score {
            Text("\(a) : \(b)").font(.system(size: 112, weight: .heavy)).monospacedDigit().foregroundStyle(theme.ink)
                .frame(minWidth: 360)
        } else {
            Text("vs").font(.harborHero).foregroundStyle(theme.inkSubtle).frame(minWidth: 360)
        }
    }

    private func infoLine(_ m: SportsEsportsMatch) -> String {
        var parts = [m.start.formatted(date: .abbreviated, time: .shortened)]
        if !m.stage.isEmpty { parts.append(m.stage) }
        if let bestOf = m.bestOf { parts.append("Best of \(bestOf)") }
        if m.title == .dota2, m.state != .upcoming { parts.append("Score is kills") }
        return parts.joined(separator: "  ·  ")
    }

    private func code(title: String, caption: String, url: String) -> some View {
        SportsFocusBlock {
            VStack(spacing: 14) {
                QRCodeView(string: url, size: 240)
                Text(title).font(.harborLabel).foregroundStyle(theme.ink).lineLimit(1)
                Text(caption).font(.harborTiny).foregroundStyle(theme.inkSubtle)
            }
            .frame(width: 300)
        }
        .frame(width: 344)
    }
}
