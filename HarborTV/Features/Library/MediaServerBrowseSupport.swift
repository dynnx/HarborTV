import SwiftUI

/// Starts playback of something a media server lists, straight from that server.
enum MediaServerPlayer {
    /// Fills in the file list when a listing left it out, picks a version and opens the player.
    /// Position and watched state go back to the server through `IntegrationPlayback` once the player reports progress.
    @MainActor
    static func play(_ entry: MediaServerEntry, on connection: MediaServerConnection, version: MediaServerVersion? = nil,
                     episodes: [Episode] = [], fromStart: Bool = false) async throws {
        let full = try await detailed(entry, on: connection)
        guard let chosen = version ?? preferredVersion(full.versions, for: connection) else { throw MediaServerError.noVersion }
        let copy = MediaServerCopy(connection: connection, entry: full, version: chosen)
        let request = try await MediaServerStore.shared.playbackRequest(for: copy, episodes: episodes, startAt: fromStart ? 0 : nil)
        PlayerPresenter.shared.play(request)
    }

    /// The entry with its versions; provider ids stamped by a show listing are kept.
    static func detailed(_ entry: MediaServerEntry, on connection: MediaServerConnection) async throws -> MediaServerEntry {
        guard entry.versions.isEmpty, let detail = try await MediaServerStore.client(for: connection).detail(entry.serverID) else { return entry }
        var full = entry
        full.versions = detail.versions
        full.progress = entry.progress ?? detail.progress
        full.overview = entry.overview ?? detail.overview
        full.runtimeSeconds = entry.runtimeSeconds ?? detail.runtimeSeconds
        return full
    }

    /// Files that fit the connection's quality preference first, then the largest picture and bitrate.
    static func preferredVersion(_ versions: [MediaServerVersion], for connection: MediaServerConnection) -> MediaServerVersion? {
        versions.sorted { a, b in
            let af = connection.preferredQuality.fits(a), bf = connection.preferredQuality.fits(b)
            if af != bf { return af }
            if (a.height ?? 0) != (b.height ?? 0) { return (a.height ?? 0) > (b.height ?? 0) }
            return (a.bitrateKbps ?? 0) > (b.bitrateKbps ?? 0)
        }.first
    }
}

extension MediaServerEntry {
    /// True when the rest of the app can open this title by an IMDb or TMDB id.
    var hasCatalogID: Bool { IntegrationIdentity.isIMDb(imdbID) || tmdbID != nil }

    /// "S1 · E2 — Title" for an episode, the year for anything else.
    var browseSubtitle: String? {
        if kind == .episode {
            let code = LibraryRoomEntry.episodeCode(season: season, episode: episode)
            return [code, title.nilIfEmpty].compactMap { $0 }.joined(separator: " — ").nilIfEmpty
        }
        return year.map(String.init)
    }

    var browseTitle: String { kind == .episode || kind == .season ? (seriesTitle ?? title) : title }
}

extension Route {
    /// One library of a server: recently added and the paged grid.
    static func mediaServerLibrary(_ library: MediaServerLibrary, on connection: MediaServerConnection) -> Route {
        Route(id: "mediaserver-library:\(connection.id):\(library.id)") { MediaServerLibraryView(connection: connection, library: library) }
    }

    /// A show on a server: seasons and episodes, played from the server.
    static func mediaServerShow(_ show: MediaServerEntry, on connection: MediaServerConnection) -> Route {
        Route(id: "mediaserver-show:\(show.id)") { MediaServerShowView(show: show, connection: connection) }
    }

    /// The server's own page for a movie or an episode, with Play and the file versions.
    static func mediaServerItem(_ entry: MediaServerEntry, on connection: MediaServerConnection) -> Route {
        Route(id: "mediaserver-item:\(entry.id)") { MediaServerItemView(entry: entry, connection: connection) }
    }

    /// Where selecting a server listing goes: shows open their season list on the server; a movie the app knows by id
    /// opens the regular detail page, anything else the server's own page.
    static func mediaServerEntry(_ entry: MediaServerEntry, on connection: MediaServerConnection) -> Route {
        switch entry.kind {
        case .series, .season: return .mediaServerShow(entry, on: connection)
        case .movie: return entry.hasCatalogID ? .detail(entry.mediaItem) : .mediaServerItem(entry, on: connection)
        case .episode: return .mediaServerItem(entry, on: connection)
        }
    }
}

extension View {
    /// "Couldn't play" with the reason, until it is closed.
    func mediaServerProblem(_ text: Binding<String?>) -> some View { modifier(MediaServerProblem(text: text)) }
}

private struct MediaServerProblem: ViewModifier {
    @Binding var text: String?
    /// Keeps the words on screen while the dialog closes.
    @State private var shown = ""

    private var isUp: Binding<Bool> { Binding(get: { text != nil }, set: { if !$0 { text = nil } }) }

    func body(content: Content) -> some View {
        if Studio.on {
            content
                .onChange(of: text) { _, now in if let now { shown = now } }
                .fullScreenCover(isPresented: isUp) {
                    StudioDialog(title: "Couldn't play", message: text ?? shown, width: 700) {
                        Button("OK") { text = nil }.buttonStyle(.studio(.primary))
                    }
                    .presentationBackground(.clear)
                }
        } else {
            content.alert("Couldn't play", isPresented: isUp) {
                Button("OK") { text = nil }
            } message: {
                Text(text ?? "")
            }
        }
    }
}

/// A card for something a server lists. Episodes play on select; movies and shows open their page.
struct MediaServerEntryCard: View {
    let entry: MediaServerEntry
    let connection: MediaServerConnection
    var landscape = false
    var showsTitle = true

    @State private var playedOverride: Bool?
    @State private var busy = false
    @State private var failure: String?
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme
    @FocusState private var focused: Bool

    private var size: CGSize { landscape ? LibraryCardSize.wide : Metrics.posterSize }
    private var played: Bool { playedOverride ?? entry.progress?.played ?? false }
    private var progress: Double? {
        guard !played, let fraction = entry.progress?.fraction, fraction > 0.01 else { return nil }
        return fraction
    }
    private var canPlay: Bool { entry.kind == .movie || entry.kind == .episode }

    /// "S2 E4" and the episode's title, or the year.
    private var words: (tag: String?, detail: String?) {
        guard entry.kind == .episode else { return (nil, entry.browseSubtitle) }
        return (LibraryRoomEntry.episodeCode(season: entry.season, episode: entry.episode)?.replacingOccurrences(of: " · ", with: " "), entry.title.nilIfEmpty)
    }
    private var timeLeft: String? {
        guard landscape, let progress, let duration = entry.progress?.duration, duration > 0 else { return nil }
        return "\(max(1, Int(duration * (1 - progress) / 60))) min left"
    }

    var body: some View {
        Group {
            if Studio.on { studio } else { classic }
        }
        .mediaServerProblem($failure)
    }

    private var studio: some View {
        VStack(alignment: .leading, spacing: 20) {
            Button(action: activate) {
                StudioArt(title: entry.browseTitle, image: landscape ? (entry.thumbnail ?? entry.backdrop) : entry.poster,
                          fallback: landscape ? entry.poster : (entry.thumbnail ?? entry.backdrop), size: size)
                    .overlay { StudioCardMarks(progress: progress, timeLeft: timeLeft, watched: played) }
                    .overlay { if busy { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity).background(.black.opacity(0.45)) } }
            }
            .buttonStyle(StudioCardStyle())
            .focused($focused)
            .contextMenu { menu }
            .accessibilityLabel([entry.browseTitle, words.tag, words.detail, timeLeft].compactMap { $0 }.joined(separator: ", "))
            if showsTitle {
                StudioCardText(title: entry.browseTitle, tag: words.tag, detail: words.detail, width: size.width).accessibilityHidden(true)
            }
        }
    }

    private var classic: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button(action: activate) {
                ZStack(alignment: .bottom) {
                    RemoteImage(url: landscape ? (entry.thumbnail ?? entry.backdrop ?? entry.poster) : (entry.poster ?? entry.thumbnail),
                                maxPixel: (landscape ? size.width : size.height) * 2) { PosterFallback(item: entry.mediaItem) }
                    if landscape { LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .center, endPoint: .bottom) }
                    CardMarks(progress: progress, watched: played, badge: nil, rating: nil)
                    if busy { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity).background(.black.opacity(0.45)) }
                }
                .frame(width: size.width, height: size.height)
            }
            .buttonStyle(CardButtonStyle())
            .focused($focused)
            .contextMenu { menu }
            if showsTitle {
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.browseTitle).font(.harborCaption).foregroundStyle(focused ? theme.ink : theme.inkMuted).lineLimit(1)
                    if let subtitle = entry.browseSubtitle {
                        Text(subtitle).font(.harborTiny).foregroundStyle(theme.inkSubtle).lineLimit(1)
                    }
                }
                .frame(width: size.width, alignment: .leading)
            }
        }
    }

    private func activate() {
        if entry.kind == .episode { play() } else { navigate(.mediaServerEntry(entry, on: connection)) }
    }

    private func play(fromStart: Bool = false) {
        guard !busy else { return }
        busy = true
        Task {
            do {
                try await MediaServerPlayer.play(entry, on: connection, fromStart: fromStart)
            } catch {
                failure = error.localizedDescription
            }
            busy = false
        }
    }

    private func setWatched(_ watched: Bool) {
        playedOverride = watched
        Task {
            do {
                try await MediaServerStore.shared.setWatched(entry, watched: watched, on: connection)
            } catch {
                playedOverride = nil
                failure = error.localizedDescription
            }
        }
    }

    @ViewBuilder
    private var menu: some View {
        if canPlay {
            Button { play() } label: { Label(progress == nil ? "Play" : "Resume", systemImage: "play.fill") }
            if progress != nil {
                Button { play(fromStart: true) } label: { Label("Play from the beginning", systemImage: "arrow.counterclockwise") }
            }
            Button { navigate(.mediaServerItem(entry, on: connection)) } label: { Label("Versions on \(connection.name)", systemImage: "server.rack") }
        }
        if entry.hasCatalogID {
            Button { navigate(.detail(entry.mediaItem)) } label: { Label("Details", systemImage: "info.circle") }
        }
        if entry.kind != .season {
            if played {
                Button { setWatched(false) } label: { Label("Mark unwatched", systemImage: "circle") }
            } else {
                Button { setWatched(true) } label: { Label("Mark watched", systemImage: "checkmark.circle") }
            }
        }
    }
}
