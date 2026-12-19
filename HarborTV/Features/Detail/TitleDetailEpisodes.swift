import SwiftUI

/// Season chips, the episode rail of the chosen season and the focused episode's synopsis.
struct TitleDetailEpisodesSection: View {
    let model: TitleDetailModel
    let onPlay: (Episode) -> Void
    let present: (DetailSheet) -> Void

    @Environment(\.theme) private var theme
    @State private var focusedID: String?

    private var subtitle: String? {
        guard let number = model.selectedSeason else { return nil }
        let count = model.episodes.count
        var parts: [String] = []
        if model.seasons.count <= 1 { parts.append(number == 0 ? "Specials" : "Season \(number)") }
        if count > 0 { parts.append("\(count) episode\(count == 1 ? "" : "s")") }
        if let next = model.detail?.nextEpisode, let date = next.airDate, date > Date() {
            parts.append("S\(next.season) · E\(next.number) airs \(DetailFormat.upcoming(date))")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var body: some View {
        if Studio.on { studio } else { classic }
    }

    /// The tab above already says "Episodes", so seasons come first and the facts stay quiet.
    private var studio: some View {
        let episodes = model.episodes
        return VStack(alignment: .leading, spacing: Studio.headerGap) {
            if model.seasons.count > 1 { seasonChips }
            if let subtitle {
                Text(subtitle).font(.studio(Studio.metaSize)).foregroundStyle(theme.inkMuted).lineLimit(1)
                    .padding(.horizontal, Metrics.gutter)
            }
            if !episodes.isEmpty {
                rail(episodes)
                synopsis(episodes)
            } else if model.isLoadingEpisodes {
                HStack(alignment: .top, spacing: Metrics.cardSpacing) {
                    ForEach(0..<5, id: \.self) { _ in
                        VStack(alignment: .leading, spacing: 20) {
                            StudioSkeleton().frame(width: Metrics.landscapeSize.width, height: Metrics.landscapeSize.height)
                            StudioSkeleton(radius: 6).frame(width: 260, height: 20)
                        }
                    }
                }
                .padding(.horizontal, Metrics.gutter)
                .frame(maxWidth: .infinity, alignment: .leading)
                .clipped()
            } else {
                StudioEmpty(symbol: "play.tv", title: "No episodes are listed for this season yet.")
            }
        }
    }

    @ViewBuilder
    private var classic: some View {
        let episodes = model.episodes
        VStack(alignment: .leading, spacing: 18) {
            RowHeader(title: "Episodes", subtitle: subtitle)
            if model.seasons.count > 1 { seasonChips }
            if episodes.isEmpty {
                if model.isLoadingEpisodes {
                    HStack(spacing: Metrics.cardSpacing) {
                        ForEach(0..<5, id: \.self) { _ in
                            RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous).fill(theme.surface)
                                .frame(width: Metrics.landscapeSize.width, height: Metrics.landscapeSize.height)
                        }
                    }
                    .padding(.horizontal, Metrics.gutter)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .clipped()
                } else {
                    Text("No episodes are listed for this season yet.")
                        .font(.harborBody).foregroundStyle(theme.inkMuted)
                        .padding(.horizontal, Metrics.gutter).padding(.vertical, 30)
                }
            } else {
                rail(episodes)
                synopsis(episodes)
            }
        }
    }

    private var seasonChips: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 14) {
                    ForEach(model.seasons) { season in
                        Chip(title: season.name.nilIfEmpty ?? (season.isSpecials ? "Specials" : "Season \(season.number)"),
                             selected: season.number == model.selectedSeason) {
                            Task { await model.selectSeason(season.number) }
                        }
                        .id(season.number)
                    }
                }
                .padding(.horizontal, Metrics.gutter)
                .padding(.vertical, 16)
            }
            .scrollClipDisabled()
            .padding(.vertical, -16)
            .onAppear { if let selected = model.selectedSeason { proxy.scrollTo(selected, anchor: .center) } }
        }
        .focusSection()
    }

    private func rail(_ episodes: [Episode]) -> some View {
        let target = model.playTarget.episode
        return ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: Metrics.cardSpacing) {
                    ForEach(episodes) { episode in
                        TitleDetailEpisodeCard(
                            model: model, episode: episode, isTarget: episode.id == target?.id,
                            onSelect: { if episode.isReleased { onPlay(episode) } else { present(.episode(episode)) } },
                            onFocus: { focusedID = episode.id },
                            onDetails: { present(.episode(episode)) })
                        .id(episode.id)
                    }
                }
                .padding(.horizontal, Metrics.gutter)
                .padding(.vertical, 34)
            }
            .scrollClipDisabled()
            .padding(.vertical, -34)
            // Park the rail on the episode Play aims at whenever a season's list arrives.
            .task(id: "\(model.selectedSeason ?? -1):\(episodes.count)") {
                if let target, episodes.contains(where: { $0.id == target.id }) {
                    proxy.scrollTo(target.id, anchor: UnitPoint(x: 0.05, y: 0.5))
                }
            }
        }
        .focusSection()
    }

    /// The focused episode's text; the episode Play aims at stands in until a card takes focus.
    private func synopsis(_ episodes: [Episode]) -> some View {
        let shown = episodes.first { $0.id == focusedID } ?? episodes.first { $0.id == model.playTarget.episode?.id } ?? episodes.first
        return VStack(alignment: .leading, spacing: 8) {
            if let shown {
                Text("\(shown.code) · \(shown.title)").font(Studio.on ? .studio(Studio.bodySize, .semibold) : .harborLabel).foregroundStyle(theme.ink).lineLimit(1)
                Text(shown.overview?.nilIfEmpty ?? (shown.isReleased ? "No synopsis for this episode." : "This episode has not aired yet."))
                    .font(Studio.on ? .studio(Studio.labelSize) : .harborCaption).foregroundStyle(theme.inkMuted).lineLimit(3).lineSpacing(3)
            }
        }
        .frame(maxWidth: 1200, minHeight: Studio.on ? 142 : 124, alignment: .topLeading)
        .padding(.horizontal, Metrics.gutter)
        .animation(.easeOut(duration: 0.15), value: shown?.id)
    }
}

/// One episode in the rail: still, "E4 · title", air date and runtime, watched tick, progress bar.
/// Long press for details and watched actions.
struct TitleDetailEpisodeCard: View {
    let model: TitleDetailModel
    let episode: Episode
    let isTarget: Bool
    let onSelect: () -> Void
    let onFocus: () -> Void
    let onDetails: () -> Void

    @Environment(\.theme) private var theme
    @FocusState private var focused: Bool

    private var size: CGSize { Metrics.landscapeSize }

    private var facts: String {
        var parts: [String] = []
        if let released = episode.released {
            parts.append(episode.isReleased ? DetailFormat.date(released) : "Airs \(DetailFormat.upcoming(released))")
        } else if !episode.isReleased {
            parts.append("Not aired yet")
        }
        if let minutes = episode.runtimeMinutes, minutes > 0 { parts.append("\(minutes) min") }
        if let rating = model.rating(for: episode), rating > 0 { parts.append("★ " + String(format: "%.1f", rating)) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        let store = LibraryStore.shared
        let watched = store.isWatched(item: model.item, episode: episode)
        let saved = watched ? nil : store.progress(for: model.item, episodeID: episode.id)
        let fraction = saved.flatMap { $0.duration > 0 ? $0.position / $0.duration : nil }
        let aired = episode.isReleased
        let timeLeft = saved.flatMap { $0.position > 0 ? DetailFormat.remaining(position: $0.position, duration: $0.duration) : nil }

        VStack(alignment: .leading, spacing: Studio.on ? 20 : 14) {
            Button(action: onSelect) {
                ZStack(alignment: .bottom) {
                    if Studio.on {
                        StudioArt(title: episode.title, image: episode.thumbnail, fallback: model.item.backdrop, episode: episode, size: size)
                    } else {
                        RemoteImage(url: episode.thumbnail, maxPixel: size.width * 2) {
                            RemoteImage(url: model.item.backdrop, maxPixel: size.width * 2) { ArtPlaceholder(symbol: "play.tv") }
                        }
                        .still(of: episode)
                    }
                    if !aired { theme.canvas.opacity(0.6) }
                    CardMarks(progress: fraction, watched: watched, badge: isTarget && aired && !watched ? "Up next" : nil, rating: nil,
                              timeLeft: timeLeft)
                }
                .frame(width: size.width, height: size.height)
            }
            .buttonStyle(CardButtonStyle())
            .focused($focused)
            .contextMenu {
                Button(action: onDetails) { Label("Episode details", systemImage: "info.circle") }
                if aired {
                    Button { model.setWatched(!watched, episode: episode) } label: {
                        Label(watched ? "Mark unwatched" : "Mark watched", systemImage: watched ? "circle" : "checkmark.circle")
                    }
                    if episode.number > 1 || episode.season > 1 {
                        Button { model.markPreviousWatched(before: episode) } label: {
                            Label("Mark all previous watched", systemImage: "checkmark.circle.badge.plus")
                        }
                    }
                }
            }
            Group {
                if Studio.on {
                    StudioCardText(title: episode.title, tag: "E\(episode.number)", detail: facts, width: size.width)
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("E\(episode.number) · \(episode.title)")
                            .font(.harborCaption).foregroundStyle(focused ? theme.ink : theme.inkMuted).lineLimit(1)
                        if !facts.isEmpty {
                            Text(facts).font(.harborTiny).foregroundStyle(theme.inkSubtle).lineLimit(1)
                        }
                    }
                    .frame(width: size.width, alignment: .leading)
                }
            }
            .opacity(aired ? 1 : (Studio.on ? 0.75 : 0.6))
        }
        .onChange(of: focused) { _, now in if now { onFocus() } }
    }
}

/// Everything about one episode, with Play, watched actions, a Trakt rating and copies on the viewer's servers.
struct TitleDetailEpisodeSheet: View {
    let model: TitleDetailModel
    let episode: Episode
    /// Leaves the sheet, then runs the action on the page (navigation and playback cannot start under a cover).
    let leave: (@escaping () -> Void) -> Void
    let onPlay: (Episode) -> Void
    let onPlayCopy: (MediaServerCopy, Episode) -> Void
    let onRate: (Episode) -> Void

    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var copies: [MediaServerCopy] = []
    @FocusState private var primaryFocused: Bool

    private var facts: [String] {
        var parts: [String] = []
        if let released = episode.released {
            parts.append(episode.isReleased ? DetailFormat.date(released) : "Airs \(DetailFormat.upcoming(released))")
        } else if !episode.isReleased {
            parts.append("Not aired yet")
        }
        if let minutes = episode.runtimeMinutes, minutes > 0 { parts.append(FactsLine.runtime(minutes)) }
        if let rating = model.rating(for: episode), rating > 0 { parts.append("★ " + String(format: "%.1f", rating)) }
        return parts
    }

    var body: some View {
        let store = LibraryStore.shared
        let item = model.item
        let watched = store.isWatched(item: item, episode: episode)
        let resume = store.resumePosition(for: item, episodeID: episode.id)
        let saved = resume == nil ? nil : store.progress(for: item, episodeID: episode.id)
        let aired = episode.isReleased

        DetailSheetPanel(width: 1560) {
            HStack(alignment: .top, spacing: 48) {
                VStack(alignment: .leading, spacing: 16) {
                    ZStack(alignment: .bottom) {
                        RemoteImage(url: episode.thumbnail, maxPixel: 1280) {
                            RemoteImage(url: item.backdrop, maxPixel: 1280) { ArtPlaceholder(symbol: "play.tv") }
                        }
                        .still(of: episode)
                        CardMarks(progress: saved.flatMap { $0.duration > 0 ? $0.position / $0.duration : nil }, watched: watched, badge: nil, rating: nil)
                    }
                    .frame(width: 640, height: 360)
                    .clipShape(RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous))
                    if let saved, let left = DetailFormat.remaining(position: saved.position, duration: saved.duration) {
                        Text("\(DetailFormat.clock(saved.position)) watched · \(left)").font(.harborCaption).foregroundStyle(theme.inkMuted)
                    }
                }
                VStack(alignment: .leading, spacing: 16) {
                    if Studio.on {
                        Text("\(item.title) · \(episode.code)").font(.studio(Studio.metaSize, .medium)).foregroundStyle(theme.inkMuted).lineLimit(1)
                    } else {
                        Text("\(item.title.uppercased()) · \(episode.code.uppercased())").font(.harborTiny).tracking(2).foregroundStyle(theme.accent).lineLimit(1)
                    }
                    Text(episode.title).font(.harborTitle).foregroundStyle(theme.ink).lineLimit(2).minimumScaleFactor(0.6)
                    if !facts.isEmpty {
                        Text(facts.joined(separator: "  ·  ")).font(.harborLabel).foregroundStyle(theme.inkMuted).lineLimit(1)
                    }
                    Text(episode.overview?.nilIfEmpty ?? (aired ? "No synopsis for this episode." : "This episode has not aired yet."))
                        .font(.harborBody).foregroundStyle(theme.inkMuted).lineLimit(7).lineSpacing(4)
                    actions(watched: watched, resume: resume, aired: aired)
                    if !copies.isEmpty { serverCopies }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .defaultFocus($primaryFocused, true)
        .task { if aired { copies = await model.copies(for: episode) } }
    }

    private func actions(watched: Bool, resume: Double?, aired: Bool) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 16) {
                if aired {
                    Button { leave { onPlay(episode) } } label: {
                        Label(resume.map { "Resume from \(DetailFormat.clock($0))" } ?? "Play", systemImage: "play.fill")
                    }
                    .buttonStyle(HarborButtonStyle(.primary))
                    .focused($primaryFocused)
                    Button { model.setWatched(!watched, episode: episode) } label: {
                        Label(watched ? "Watched" : "Mark watched", systemImage: watched ? "checkmark.circle.fill" : "checkmark.circle")
                    }
                    .buttonStyle(HarborButtonStyle(.secondary))
                } else {
                    Button("Close") { dismiss() }.buttonStyle(HarborButtonStyle(.primary)).focused($primaryFocused)
                }
            }
            HStack(spacing: 16) {
                if aired, model.hasEarlierUnwatched(than: episode) {
                    Button { model.markPreviousWatched(before: episode) } label: {
                        Label("Mark all previous watched", systemImage: "checkmark.circle.badge.plus")
                    }
                    .buttonStyle(HarborButtonStyle(.ghost))
                }
                if aired, TraktService.shared.isConnected, TraktTarget(item: model.item, episode: episode) != nil {
                    Button { leave { onRate(episode) } } label: { Label("Rate on Trakt", systemImage: "star") }
                        .buttonStyle(HarborButtonStyle(.ghost))
                }
                if aired { Button("Close") { dismiss() }.buttonStyle(HarborButtonStyle(.ghost)) }
            }
        }
        .padding(.top, 8)
        .focusSection()
    }

    private var serverCopies: some View {
        VStack(alignment: .leading, spacing: 10) {
            if Studio.on {
                Text("On your servers").font(.studio(Studio.labelSize, .semibold)).foregroundStyle(theme.ink)
            } else {
                Text("ON YOUR SERVERS").font(.harborTiny).tracking(1.5).foregroundStyle(theme.inkSubtle)
            }
            ForEach(copies.prefix(3)) { copy in
                Button { leave { onPlayCopy(copy, episode) } } label: {
                    ListRowLabel(symbol: "server.rack", title: copy.title, detail: copy.detail)
                }
                .buttonStyle(ListRowButtonStyle())
            }
        }
        .padding(.top, 6)
        .focusSection()
    }
}
