import SwiftUI

/// The rails for one query: top results, movies, shows, anime, people, one rail per addon catalog, channels.
struct SearchResultsView: View {
    let model: SearchRoomModel
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    var body: some View {
        statusLine
        if model.tmdbUnavailable, model.hasResults {
            Text("TMDB did not answer, so these results come from Cinemeta and may be incomplete.")
                .font(.harborCaption).foregroundStyle(theme.inkMuted)
                .padding(.horizontal, Metrics.gutter)
        }
        if model.hasResults {
            rails.opacity(model.isStale ? 0.55 : 1)
        } else if model.isSearching || model.isStale {
            RowSkeleton(title: "Movies")
            RowSkeleton(title: "Shows")
        } else {
            empty
        }
        if ParentalGate.allows(room: .manga), !model.kidMode { MangaResultsRail(query: model.shownQuery) }
    }

    private var statusLine: some View {
        HStack(spacing: 14) {
            if model.isSearching {
                ProgressView()
                Text("Searching").font(.harborTiny).tracking(2.5).textCase(.uppercase).foregroundStyle(theme.inkSubtle)
            } else if model.hasResults {
                // Never a running total: a count that grows while addons are still answering reads as a glitch.
                let count = model.resultCount
                Text("\(count) \(count == 1 ? "result" : "results") for \u{201C}\(model.shownQuery)\u{201D}")
                    .font(.harborTiny).tracking(2.5).textCase(.uppercase).foregroundStyle(theme.inkSubtle)
            }
        }
        .frame(height: 30)
        .padding(.horizontal, Metrics.gutter)
    }

    @ViewBuilder
    private var rails: some View {
        if !model.top.isEmpty {
            MediaRow(title: "Top results", items: model.top, style: .landscape, onSelect: open)
        }
        if model.peopleFirst { peopleRail }
        if !model.movies.isEmpty { MediaRow(title: "Movies", items: model.movies, onSelect: open) }
        if !model.shows.isEmpty { MediaRow(title: "Shows", items: model.shows, onSelect: open) }
        if !model.anime.isEmpty { MediaRow(title: "Anime", items: model.anime, onSelect: open) }
        if !model.peopleFirst { peopleRail }
        ForEach(model.addonRails) { rail in
            MediaRow(title: rail.title, subtitle: "\(rail.items.count)", items: rail.items, onSelect: open)
        }
        if !model.channels.isEmpty {
            CardRow(title: "Channels", items: model.channels, id: \.id, spacing: 28) { channel in
                SearchChannelCard(channel: channel) {
                    model.commit()
                    IPTVPlayback.play(channel)
                }
            }
        }
        if model.pending.contains(.addons) { RowSkeleton(title: "Addons") }
    }

    @ViewBuilder
    private var peopleRail: some View {
        if !model.people.isEmpty {
            CardRow(title: "People", items: model.people, id: \.id) { credit in
                PersonCard(credit: credit) {
                    model.commit()
                    navigate(.person(credit.id, name: credit.name))
                }
            }
        }
    }

    private func open(_ item: MediaItem) {
        model.commit()
        navigate(.detail(item))
    }

    @ViewBuilder
    private var empty: some View {
        let query = model.shownQuery
        if model.kidMode {
            StatusView(symbol: "magnifyingglass", title: "Nothing found for \u{201C}\(query)\u{201D}",
                       message: "Search here only shows family movies and shows. Try another title.")
        } else if model.tmdbUnavailable {
            StatusView(symbol: "wifi.exclamationmark", title: "Nothing found for \u{201C}\(query)\u{201D}",
                       message: "TMDB is not answering right now, and Cinemeta and your addons had nothing either.",
                       actionTitle: "Try again") { model.retry() }
        } else if !model.hasTMDB {
            StatusView(symbol: "magnifyingglass", title: "Nothing found for \u{201C}\(query)\u{201D}",
                       message: "Cinemeta and your addons had no match. A free TMDB key in Settings adds people and many more titles.",
                       actionTitle: "Open Settings") { navigate(.settings()) }
        } else {
            StatusView(symbol: "magnifyingglass", title: "Nothing found for \u{201C}\(query)\u{201D}",
                       message: "Check the spelling, or try a shorter title.")
        }
    }
}

/// A Live TV channel hit: logo, name, group and playlist. Selecting it tunes straight in.
private struct SearchChannelCard: View {
    let channel: IPTVChannel
    let action: () -> Void
    @Environment(\.theme) private var theme

    private var detail: String {
        [channel.group, IPTVStore.shared.playlist(for: channel)?.name].compactMap { $0?.nilIfEmpty }.joined(separator: " · ")
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 20) {
                RemoteImage(url: channel.logoURL, maxPixel: 200, contentMode: .fit) {
                    Image(systemName: "tv").font(.system(size: 30, weight: .medium)).foregroundStyle(theme.inkSubtle)
                }
                .frame(width: 84, height: 84)
                .background(theme.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 4) {
                    Text(channel.name).font(.harborLabel).foregroundStyle(theme.ink).lineLimit(1)
                    if !detail.isEmpty {
                        Text(detail).font(.harborTiny).foregroundStyle(theme.inkSubtle).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(18)
            .frame(width: 440, height: 120)
            .background(theme.surface)
        }
        .buttonStyle(CardButtonStyle())
        .accessibilityLabel(channel.name)
    }
}
