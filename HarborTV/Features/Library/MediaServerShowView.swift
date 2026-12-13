import SwiftUI

/// A show as a media server holds it: seasons as chips, episodes as rows, each played straight from the server.
struct MediaServerShowView: View {
    let show: MediaServerEntry
    let connection: MediaServerConnection

    @State private var episodes: [MediaServerEntry] = []
    @State private var state: Loadable<Bool> = .idle
    @State private var season: Int?
    @State private var busyID: String?
    @State private var failure: String?
    @State private var presenter = PlayerPresenter.shared
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme
    @FocusState private var playFocused: Bool

    /// Regular seasons in order, specials (season 0) last.
    private var seasons: [Int] {
        let all = Set(episodes.map { $0.season ?? 1 })
        return all.filter { $0 > 0 }.sorted() + (all.contains(0) ? [0] : [])
    }
    private var visible: [MediaServerEntry] {
        guard let season else { return [] }
        return episodes.filter { ($0.season ?? 1) == season }.sorted { ($0.episode ?? 0) < ($1.episode ?? 0) }
    }
    private var item: MediaItem { show.mediaItem }
    /// The episode a "Play" press should start: the one in progress, else the first unplayed regular episode.
    private var nextUp: MediaServerEntry? {
        let ordered = episodes.filter { ($0.season ?? 1) > 0 }.sorted { ($0.season ?? 1, $0.episode ?? 0) < ($1.season ?? 1, $1.episode ?? 0) }
        if let resuming = ordered.filter({ $0.progress?.played == false && ($0.progress?.position ?? 0) > 0 })
            .max(by: { ($0.progress?.updatedAt ?? .distantPast) < ($1.progress?.updatedAt ?? .distantPast) }) { return resuming }
        return ordered.first { $0.progress?.played != true } ?? ordered.first
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 34) {
                header
                content
            }
            .padding(.bottom, 80)
        }
        .ignoresSafeArea(edges: .top)
        .task { if episodes.isEmpty { await load() } }
        .onChange(of: presenter.current == nil) { _, closed in
            // Back from the player: the server has new positions and ticks.
            if closed { Task { await load() } }
        }
        .alert("Couldn't play", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") { failure = nil }
        } message: {
            Text(failure ?? "")
        }
    }

    private var header: some View {
        ZStack(alignment: .bottomLeading) {
            HeroBackdrop(url: show.backdrop ?? show.poster, height: 560)
            VStack(alignment: .leading, spacing: 22) {
                HeroInfo(item: item, eyebrow: "\(connection.provider.displayName) · \(connection.name)", overviewLines: 3)
                HStack(spacing: 20) {
                    if let next = nextUp {
                        Button { play(next) } label: {
                            Label(playTitle(next), systemImage: "play.fill")
                        }
                        .buttonStyle(HarborButtonStyle(.primary))
                        .focused($playFocused)
                        .disabled(busyID != nil)
                    }
                    if show.hasCatalogID {
                        Button { navigate(.detail(item)) } label: { Label("Full details", systemImage: "info.circle") }
                            .buttonStyle(HarborButtonStyle(.secondary))
                    }
                }
            }
            .padding(.horizontal, Metrics.gutter)
            .padding(.bottom, 30)
        }
        .focusSection()
        .defaultFocus($playFocused, true)
    }

    @ViewBuilder
    private var content: some View {
        switch state {
        case .idle, .loading:
            if episodes.isEmpty { LoadingView(caption: "Loading episodes").frame(height: 300) } else { loaded }
        case .failed(let message):
            if episodes.isEmpty {
                StatusView(symbol: "exclamationmark.triangle", title: "Couldn't load episodes", message: message, actionTitle: "Try again") {
                    Task { await load() }
                }
            } else {
                loaded
            }
        case .loaded:
            if episodes.isEmpty {
                StatusView(symbol: "tray", title: "No episodes", message: "\(connection.name) lists no episodes for this show.")
            } else {
                loaded
            }
        }
    }

    @ViewBuilder
    private var loaded: some View {
        if seasons.count > 1 {
            ScrollView(.horizontal) {
                HStack(spacing: 16) {
                    ForEach(seasons, id: \.self) { number in
                        Chip(title: number == 0 ? "Specials" : "Season \(number)", selected: number == season) { season = number }
                    }
                }
                .padding(.horizontal, Metrics.gutter)
                .padding(.vertical, 12)
            }
            .scrollClipDisabled()
            .focusSection()
        }
        LazyVStack(alignment: .leading, spacing: 14) {
            ForEach(visible) { episode in
                MediaServerEpisodeRow(episode: episode, busy: busyID == episode.id,
                                      play: { play(episode) },
                                      playFromStart: { play(episode, fromStart: true) },
                                      setWatched: { setWatched(episode, $0) })
            }
        }
        .padding(.horizontal, Metrics.gutter)
        .focusSection()
    }

    private func playTitle(_ episode: MediaServerEntry) -> String {
        let code = LibraryRoomEntry.episodeCode(season: episode.season, episode: episode.episode)
        let resuming = episode.progress?.played == false && (episode.progress?.position ?? 0) > 0
        return [resuming ? "Resume" : "Play", code].compactMap { $0 }.joined(separator: " ")
    }

    private func load() async {
        if episodes.isEmpty { state = .loading }
        do {
            let rows = try await MediaServerStore.shared.episodes(of: show, on: connection)
            episodes = rows
            state = .loaded(true)
            if season == nil || !seasons.contains(season ?? -1) { season = nextUp?.season ?? seasons.first }
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    private func play(_ episode: MediaServerEntry, fromStart: Bool = false) {
        guard busyID == nil else { return }
        busyID = episode.id
        // The whole show in play order, so the player can offer the next episode.
        let order = episodes.sorted { ($0.season ?? 1, $0.episode ?? 0) < ($1.season ?? 1, $1.episode ?? 0) }.compactMap { $0.episodeValue(show: item) }
        Task {
            do {
                try await MediaServerPlayer.play(episode, on: connection, episodes: order, fromStart: fromStart)
            } catch {
                failure = error.localizedDescription
            }
            busyID = nil
        }
    }

    private func setWatched(_ episode: MediaServerEntry, _ watched: Bool) {
        guard let index = episodes.firstIndex(where: { $0.id == episode.id }) else { return }
        let before = episodes[index].progress
        episodes[index].progress = MediaServerProgress(position: 0, duration: before?.duration, played: watched, updatedAt: Date())
        Task {
            do {
                try await MediaServerStore.shared.setWatched(episode, watched: watched, on: connection)
            } catch {
                if let current = episodes.firstIndex(where: { $0.id == episode.id }) { episodes[current].progress = before }
                failure = error.localizedDescription
            }
        }
    }
}

/// One episode of a server show: still, number and title, synopsis, progress.
struct MediaServerEpisodeRow: View {
    let episode: MediaServerEntry
    var busy = false
    let play: () -> Void
    let playFromStart: () -> Void
    let setWatched: (Bool) -> Void

    private var played: Bool { episode.progress?.played ?? false }
    private var fraction: Double? {
        guard !played, let value = episode.progress?.fraction, value > 0.01 else { return nil }
        return value
    }

    var body: some View {
        Button(action: play) { MediaServerEpisodeLabel(episode: episode, busy: busy, played: played, fraction: fraction) }
            .buttonStyle(ListRowButtonStyle())
            .contextMenu {
                Button(action: play) { Label(fraction == nil ? "Play" : "Resume", systemImage: "play.fill") }
                if fraction != nil {
                    Button(action: playFromStart) { Label("Play from the beginning", systemImage: "arrow.counterclockwise") }
                }
                if played {
                    Button { setWatched(false) } label: { Label("Mark unwatched", systemImage: "circle") }
                } else {
                    Button { setWatched(true) } label: { Label("Mark watched", systemImage: "checkmark.circle") }
                }
            }
    }
}

private struct MediaServerEpisodeLabel: View {
    let episode: MediaServerEntry
    let busy: Bool
    let played: Bool
    let fraction: Double?
    @Environment(\.rowIsFocused) private var focused
    @Environment(\.theme) private var theme

    private var facts: String {
        var parts: [String] = []
        if let seconds = episode.runtimeSeconds, seconds > 0 { parts.append(FactsLine.runtime(Int((seconds / 60).rounded()))) }
        if let version = episode.versions.first { parts.append(version.qualityLabel) }
        if let fraction, let duration = episode.progress?.duration, duration > 0 {
            parts.append("\(max(1, Int((duration * (1 - fraction)) / 60))) min left")
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(alignment: .center, spacing: 28) {
            ZStack(alignment: .bottom) {
                RemoteImage(url: episode.thumbnail ?? episode.backdrop ?? episode.poster, maxPixel: 560) { ArtPlaceholder(symbol: "tv") }
                CardMarks(progress: fraction, watched: played, badge: nil, rating: nil)
                if busy { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity).background(.black.opacity(0.45)) }
            }
            .frame(width: 280, height: 158)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 8) {
                Text([episode.episode.map { "\($0)." }, episode.title.nilIfEmpty].compactMap { $0 }.joined(separator: " "))
                    .font(.harborLabel).fontWeight(.semibold).lineLimit(1)
                if !facts.isEmpty {
                    Text(facts).font(.harborTiny).foregroundStyle(focused ? theme.canvas.opacity(0.7) : theme.inkSubtle).lineLimit(1)
                }
                if let overview = episode.overview?.nilIfEmpty {
                    Text(overview).font(.harborCaption).foregroundStyle(focused ? theme.canvas.opacity(0.75) : theme.inkMuted).lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
    }
}
