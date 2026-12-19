import SwiftUI

/// The episode list of a series: range chips for long shows, then one row per episode of the current range.
struct AnimeDetailEpisodes: View {
    let model: AnimeDetailModel
    let detail: AnimeDetail
    let item: MediaItem

    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Studio.on ? 26 : 22) {
            // Studio shows this list under a tab of the same name.
            if Studio.on {
                Text(subtitle).font(.studio(Studio.labelSize)).foregroundStyle(theme.inkMuted).padding(.horizontal, Metrics.gutter)
            } else {
                RowHeader(title: "Episodes", subtitle: subtitle)
            }
            if model.pageCount > 1 { rangeChips }
            LazyVStack(spacing: Studio.on ? 6 : 14) {
                ForEach(model.visibleEpisodes) { episode in
                    AnimeEpisodeRow(episode: episode, info: detail.episodeInfo[episode.id], item: item, fallbackArt: detail.item.backdrop,
                                    onSelect: { navigate(.streams(item, episode: episode, episodes: detail.episodes)) },
                                    onMarkThrough: { markThrough(episode) })
                }
            }
            // Flat rows whose pictures, not their focus fill, line up with the page.
            .environment(\.studioGrouped, true)
            .padding(.horizontal, Studio.on ? Metrics.gutter - 24 : Metrics.gutter)
            .focusSection()
        }
    }

    private var subtitle: String {
        let count = detail.episodes.count
        var parts = [Studio.on ? (count == 1 ? "1 episode" : "\(count) episodes") : "\(count)"]
        if let next = detail.nextAiringEpisode, let date = detail.nextAiring, date > Date() {
            parts.append("Episode \(next) airs \(date.formatted(date: .abbreviated, time: .omitted))")
        }
        return parts.joined(separator: Studio.on ? ", " : " · ")
    }

    private var rangeChips: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 14) {
                ForEach(0..<model.pageCount, id: \.self) { page in
                    let range = model.range(ofPage: page)
                    let first = detail.episodes[range.lowerBound].number
                    let last = detail.episodes[range.upperBound - 1].number
                    Chip(title: first == last ? "\(first)" : "\(first)–\(last)", selected: page == model.episodePage) {
                        model.episodePage = page
                    }
                }
            }
            .padding(.horizontal, Metrics.gutter)
            .padding(.vertical, 14)
        }
        .scrollClipDisabled()
        .padding(.vertical, -14)
        .focusSection()
    }

    /// "Mark watched up to here": every released episode before and including this one.
    private func markThrough(_ episode: Episode) {
        guard let index = detail.episodes.firstIndex(where: { $0.id == episode.id }) else { return }
        let library = LibraryStore.shared
        for earlier in detail.episodes[...index] where earlier.season >= 1 && earlier.isReleased && !library.isWatched(item: item, episode: earlier) {
            library.markWatched(item: item, episode: earlier, watched: true)
        }
    }
}

/// One episode: still with progress and watched tick, number and title, air date, synopsis. Unaired episodes are dimmed.
struct AnimeEpisodeRow: View {
    let episode: Episode
    let info: AnimeEpisodeInfo?
    let item: MediaItem
    let fallbackArt: URL?
    let onSelect: () -> Void
    let onMarkThrough: () -> Void

    var body: some View {
        let library = LibraryStore.shared
        let watched = library.isWatched(item: item, episode: episode)
        let saved = library.progress(for: item, episodeID: episode.id)
        let fraction = saved.flatMap { $0.duration > 0 ? $0.position / $0.duration : nil }
        Button(action: onSelect) {
            AnimeEpisodeRowLabel(episode: episode, info: info, fallbackArt: fallbackArt, watched: watched,
                                 progress: watched ? nil : fraction,
                                 minutesLeft: watched ? nil : saved.flatMap { $0.duration > $0.position && $0.position >= 60 ? Int(($0.duration - $0.position) / 60) : nil })
        }
        .buttonStyle(ListRowButtonStyle())
        .disabled(!episode.isReleased)
        .contextMenu {
            Button { library.markWatched(item: item, episode: episode, watched: !watched) } label: {
                Label(watched ? "Mark unwatched" : "Mark watched", systemImage: watched ? "eye.slash" : "checkmark.circle")
            }
            if !watched {
                Button(action: onMarkThrough) { Label("Mark watched up to here", systemImage: "checklist.checked") }
            }
            let record = AnimeLibraryBridge.item(item)
            let inLibrary = library.isInLibrary(record)
            Button { library.toggle(record) } label: {
                Label(inLibrary ? "Remove from library" : "Add to library", systemImage: inLibrary ? "bookmark.slash" : "bookmark")
            }
        }
    }
}

private struct AnimeEpisodeRowLabel: View {
    let episode: Episode
    let info: AnimeEpisodeInfo?
    let fallbackArt: URL?
    let watched: Bool
    let progress: Double?
    let minutesLeft: Int?

    @Environment(\.rowIsFocused) private var focused
    @Environment(\.theme) private var theme

    private var facts: String {
        var parts: [String] = []
        if let date = episode.released {
            let text = date.formatted(date: .abbreviated, time: .omitted)
            parts.append(episode.isReleased ? text : "Airs \(text)")
        } else if !episode.isReleased {
            parts.append("Not aired yet")
        }
        if let minutes = episode.runtimeMinutes, minutes > 0 { parts.append("\(minutes) min") }
        if let minutesLeft, minutesLeft > 0, !Studio.on { parts.append("\(minutesLeft) min left") }
        if info?.isFiller == true { parts.append("Filler") }
        return parts.joined(separator: Studio.on ? ", " : " · ")
    }

    var body: some View {
        if Studio.on { studio } else { classic }
    }

    private var still: some View {
        RemoteImage(url: episode.thumbnail ?? info?.thumbnailFallback, maxPixel: 640) {
            RemoteImage(url: episode.thumbnail == nil ? fallbackArt : (info?.thumbnailFallback ?? fallbackArt), maxPixel: 640) {
                ArtPlaceholder(symbol: "play.rectangle")
            }
        }
        .still(of: episode)
    }

    private var studio: some View {
        let secondary = focused ? theme.canvas.opacity(0.7) : theme.inkMuted
        return HStack(alignment: .center, spacing: 30) {
            theme.elevated
                .overlay { still }
                .overlay { StudioCardMarks(progress: progress, timeLeft: minutesLeft.flatMap { $0 > 0 ? "\($0) min left" : nil }, watched: watched) }
                .frame(width: 300, height: 169)
                .clipShape(RoundedRectangle(cornerRadius: Studio.cardRadius, style: .continuous))
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Text(episode.season == 0 ? "Special \(episode.number)" : "E\(episode.number)").foregroundStyle(secondary)
                    Text(episode.title.nilIfEmpty ?? "Episode \(episode.number)")
                }
                .font(.studio(Studio.bodySize, .medium)).lineLimit(1)
                if !facts.isEmpty { Text(facts).font(.studio(Studio.metaSize)).foregroundStyle(secondary).lineLimit(1) }
                if let overview = episode.overview?.nilIfEmpty {
                    Text(overview).font(.studio(Studio.metaSize)).foregroundStyle(secondary).lineLimit(2).lineSpacing(3)
                }
            }
            .frame(maxWidth: 1150, alignment: .leading)
            Spacer(minLength: 0)
        }
    }

    private var classic: some View {
        let secondary = focused ? theme.canvas.opacity(0.72) : theme.inkMuted
        return HStack(alignment: .center, spacing: 28) {
            ZStack(alignment: .bottom) {
                still
                CardMarks(progress: progress, watched: watched, badge: nil, rating: nil)
            }
            .frame(width: 300, height: 169)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Text(episode.season == 0 ? "Special \(episode.number)" : "E\(episode.number)")
                        .font(.harborLabel).fontWeight(.bold)
                        .foregroundStyle(focused ? theme.canvas : theme.accent)
                    Text(episode.title.nilIfEmpty ?? "Episode \(episode.number)")
                        .font(.harborLabel).fontWeight(.semibold).lineLimit(1)
                }
                if !facts.isEmpty {
                    Text(facts).font(.harborCaption).foregroundStyle(secondary).lineLimit(1)
                }
                if let overview = episode.overview?.nilIfEmpty {
                    Text(overview).font(.harborCaption).fontWeight(.regular).foregroundStyle(secondary).lineLimit(2).lineSpacing(3)
                }
            }
            Spacer(minLength: 0)
            if watched {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 30)).foregroundStyle(focused ? theme.canvas : theme.accent)
            }
        }
        .padding(.vertical, 2)
    }
}
