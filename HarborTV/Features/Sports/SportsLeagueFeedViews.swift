import SwiftUI

/// MLB pitch by pitch and NHL play by play from the leagues' own feeds (Services/Sports/SportsLeagueFeeds.swift).
/// Shows nothing when the feed has no answer, so the ESPN page below it stays as it was.
struct SportsLeagueFeedSection: View {
    let game: SportsGame
    @State private var feed: SportsLeagueFeedDetail?
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: SportsLook.rowGap(10)) {
            if let feed, !feed.isEmpty {
                Text(feed.atBats.isEmpty ? "Play by play · NHL feed" : "Pitch by pitch · MLB feed")
                    .font(.harborLabel).foregroundStyle(theme.inkMuted)
                ForEach(feed.atBats.reversed().prefix(15)) { bat in
                    SportsFocusBlock {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(bat.inningLabel).font(.harborCaption).foregroundStyle(theme.sportsQuiet)
                                Text("\(bat.batter) vs \(bat.pitcher)").font(.harborLabel).foregroundStyle(theme.ink).lineLimit(1)
                                Spacer()
                                if bat.scoring { Text("\(bat.awayScore)–\(bat.homeScore)").font(.harborLabel).foregroundStyle(theme.sportsMark) }
                            }
                            Text(bat.text.isEmpty ? bat.event : bat.text).font(.harborCaption).foregroundStyle(theme.inkMuted).lineLimit(2)
                            if !bat.pitches.isEmpty {
                                Text(bat.pitches.map { p in
                                    [p.speed.map { String(format: "%.0f", $0) }, p.type, p.call].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
                                }.joined(separator: "  ·  ")).font(.harborTiny).foregroundStyle(theme.sportsQuiet).lineLimit(2)
                            }
                        }
                    }
                }
                ForEach(feed.hockey.filter { [.goal, .penalty, .period].contains($0.kind) }.reversed().prefix(30)) { e in
                    SportsFocusBlock {
                        HStack(alignment: .firstTextBaseline, spacing: 18) {
                            Text("\(e.period > 3 ? e.periodLabel : "P\(e.period)") \(e.clock)").font(.harborCaption).monospacedDigit().foregroundStyle(theme.sportsQuiet).frame(width: 150, alignment: .leading)
                            Text(e.text).font(.harborLabel).foregroundStyle(e.kind == .goal ? theme.sportsMark : theme.ink).lineLimit(2)
                        }
                    }
                }
            }
        }
        .task(id: "\(game.uid)|\(game.state)") {
            guard SportsLeagueFeeds.offers(game) else { return }
            while !Task.isCancelled {
                if let fresh = await SportsLeagueFeeds.detail(for: game) { feed = fresh }
                guard game.isLive else { return }
                try? await Task.sleep(for: .seconds(20))
            }
        }
    }
}
