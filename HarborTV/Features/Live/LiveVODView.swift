import SwiftUI
import Observation

/// Filtering and paging for a playlist's on-demand library. Xtream libraries run to tens of thousands of titles,
/// so categories and matches are computed off the main actor and the grid shows one page at a time.
@MainActor
@Observable
final class LiveVODModel {
    enum Kind: String { case movies, series }
    static let pageSize = 180

    private(set) var playlistID: String?
    var kind: Kind = .movies { didSet { if kind != oldValue { category = nil; refresh() } } }
    var category: String? { didSet { if category != oldValue { refresh() } } }
    var query = "" { didSet { if query != oldValue { refresh(debounce: true) } } }

    private(set) var movieCategories: [String] = []
    private(set) var seriesCategories: [String] = []
    private(set) var movies: [IPTVVodMovie] = []
    private(set) var series: [IPTVVodSeries] = []
    private(set) var shown = 0
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var indexedSignature = ""

    var total: Int { kind == .movies ? movies.count : series.count }
    var categories: [String] { kind == .movies ? movieCategories : seriesCategories }

    func showMore() {
        if shown < total { shown = min(total, shown + Self.pageSize) }
    }

    func select(_ playlist: IPTVPlaylist) async {
        if playlistID != playlist.id {
            playlistID = playlist.id
            category = nil
            movies = []; series = []; shown = 0
            movieCategories = []; seriesCategories = []
            indexedSignature = ""
        }
        libraryChanged()
        await IPTVVodStore.shared.load(playlist)
        libraryChanged()
    }

    /// Call when the store's library for the playlist appears or is replaced.
    func libraryChanged() {
        guard let playlistID, let library = IPTVVodStore.shared.library(for: playlistID) else { return }
        let signature = "\(playlistID)|\(library.movies.count)|\(library.series.count)|\(library.fetchedAt?.timeIntervalSince1970 ?? 0)"
        guard signature != indexedSignature else { return }
        indexedSignature = signature
        if library.movies.isEmpty, !library.series.isEmpty { kind = .series }
        if library.series.isEmpty, !library.movies.isEmpty { kind = .movies }
        Task { [weak self] in
            let (movieNames, seriesNames) = await Task.detached(priority: .userInitiated) {
                (library.movieCategories, library.seriesCategories)
            }.value
            guard let self, self.indexedSignature == signature else { return }
            self.movieCategories = movieNames
            self.seriesCategories = seriesNames
        }
        refresh()
    }

    func refresh(debounce: Bool = false) {
        task?.cancel()
        guard let playlistID, let library = IPTVVodStore.shared.library(for: playlistID) else {
            movies = []; series = []; shown = 0
            return
        }
        let kind = kind, category = category
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        task = Task { [weak self] in
            if debounce { try? await Task.sleep(for: .milliseconds(220)) }
            guard !Task.isCancelled else { return }
            let (foundMovies, foundSeries) = await Task.detached(priority: .userInitiated) { () -> ([IPTVVodMovie], [IPTVVodSeries]) in
                if kind == .movies {
                    var pool = library.movies(inCategory: category)
                    if !needle.isEmpty { pool = pool.filter { IPTVText.matches($0.title, needle: needle) } }
                    return (pool, [])
                }
                var pool = library.series(inCategory: category)
                if !needle.isEmpty { pool = pool.filter { IPTVText.matches($0.title, needle: needle) } }
                return ([], pool)
            }.value
            guard let self, !Task.isCancelled else { return }
            self.movies = foundMovies
            self.series = foundSeries
            self.shown = min(self.total, Self.pageSize)
        }
    }
}

/// On-demand titles from the viewer's playlists: Xtream movies and series, or the films and episodes an M3U carries.
struct LiveVODView: View {
    /// Open on a specific playlist; nil picks the first one with on-demand titles.
    var playlistID: String? = nil

    @State private var store = IPTVStore.shared
    @State private var vod = IPTVVodStore.shared
    @State private var model = LiveVODModel()
    @Environment(\.theme) private var theme
    @Environment(\.navigate) private var navigate

    private let columns = [GridItem(.adaptive(minimum: Metrics.posterSize.width, maximum: Metrics.posterSize.width),
                                    spacing: Metrics.cardSpacing, alignment: .top)]

    private var sources: [IPTVPlaylist] {
        store.sources.filter { $0.enabled && ($0.xtreamCredentials != nil || !store.vodEntries(of: $0.id).isEmpty) }
    }

    private var current: IPTVPlaylist? {
        sources.first { $0.id == model.playlistID } ?? sources.first { $0.id == playlistID } ?? sources.first
    }

    /// Changes when the library for the current playlist is loaded or replaced.
    private var librarySignature: String {
        guard let id = model.playlistID, let library = vod.library(for: id) else { return "" }
        return "\(id)|\(library.movies.count)|\(library.series.count)"
    }

    var body: some View {
        @Bindable var model = model
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Studio.on ? 34 : 28) {
                HStack(alignment: .center, spacing: 30) {
                    VStack(alignment: .leading, spacing: Studio.on ? 8 : 6) {
                        Text("On demand").font(.harborTitle).foregroundStyle(theme.ink)
                        Text(subtitle).font(.harborLabel).foregroundStyle(theme.inkMuted).lineLimit(1)
                    }
                    Spacer(minLength: 20)
                    TextField("Search titles", text: $model.query)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .frame(width: 520)
                }
                .padding(.horizontal, Metrics.gutter)
                .focusSection()

                filters
                content
            }
            .padding(.top, 50)
            .padding(.bottom, 100)
        }
        .task(id: current?.id) {
            store.start()
            if let current { await model.select(current) }
        }
        .onChange(of: librarySignature) { _, _ in model.libraryChanged() }
    }

    private var subtitle: String {
        guard let current else { return "No playlist with on-demand titles" }
        let library = vod.library(for: current.id)
        var parts = [current.name]
        if let library {
            if !library.movies.isEmpty { parts.append(LiveFormat.count(library.movies.count, "movie")) }
            if !library.series.isEmpty { parts.append("\(library.series.count.formatted()) series") }
        }
        return parts.joined(separator: "  ·  ")
    }

    private var filters: some View {
        VStack(alignment: .leading, spacing: 4) {
            ScrollView(.horizontal) {
                HStack(spacing: 14) {
                    if Studio.on {
                        StudioSegments(options: [(.movies, "Movies"), (.series, "Series")], selection: Binding(get: { model.kind }, set: { model.kind = $0 }))
                    } else {
                        Chip(title: "Movies", symbol: "film", selected: model.kind == .movies) { model.kind = .movies }
                        Chip(title: "Series", symbol: "tv", selected: model.kind == .series) { model.kind = .series }
                    }
                    if sources.count > 1 {
                        Rectangle().fill(theme.edge).frame(width: 2, height: 30).padding(.horizontal, 6)
                        ForEach(sources) { playlist in
                            Chip(title: playlist.name, selected: playlist.id == current?.id) {
                                Task { await model.select(playlist) }
                            }
                        }
                    }
                }
                .padding(.horizontal, Metrics.gutter)
                .padding(.vertical, 14)
            }
            .scrollClipDisabled()
            .focusSection()
            if !model.categories.isEmpty {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 14) {
                        Chip(title: "All", selected: model.category == nil) { model.category = nil }
                        ForEach(model.categories, id: \.self) { name in
                            Chip(title: name, selected: model.category == name) { model.category = name }
                        }
                    }
                    .padding(.horizontal, Metrics.gutter)
                    .padding(.vertical, 14)
                }
                .scrollClipDisabled()
                .focusSection()
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if let current {
            let state = vod.state(of: current.id)
            let library = vod.library(for: current.id)
            if library == nil, state.isLoading || state == .idle {
                if Studio.on {
                    VStack(alignment: .leading, spacing: 30) {
                        Text("Loading the on-demand library").font(.studio(Studio.labelSize)).foregroundStyle(theme.inkMuted)
                            .padding(.horizontal, Metrics.gutter)
                        StudioRowSkeleton(showsTitles: true)
                    }
                } else {
                    LoadingView(caption: "Loading the on-demand library").frame(height: 420)
                }
            } else if library == nil, let failure = state.error {
                StatusView(symbol: "film.stack", title: "The library could not be loaded", message: failure, actionTitle: "Try again") {
                    Task { await vod.load(current, force: true); model.libraryChanged() }
                }
            } else if library?.isEmpty ?? true {
                StatusView(symbol: "film.stack", title: "No on-demand titles",
                           message: "This playlist carries live channels only. Xtream accounts and playlists that list films or episodes show up here.")
            } else if model.total == 0 {
                StatusView(symbol: "magnifyingglass", title: "Nothing matches",
                           message: model.query.isEmpty ? "This category is empty." : "No \(model.kind == .movies ? "movie" : "series") matches “\(model.query)”.")
            } else {
                grid
            }
        } else {
            StatusView(symbol: "film.stack", title: "No on-demand titles",
                       message: "Add an Xtream Codes account, or an M3U playlist that lists films or episodes, in Sources.",
                       actionTitle: "Open Sources") { navigate(.liveSources) }
        }
    }

    private var grid: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 48) {
            if model.kind == .movies {
                ForEach(Array(model.movies.prefix(model.shown).enumerated()), id: \.element.id) { index, movie in
                    PosterCard(item: movie.mediaItem, showsTitle: true) {
                        navigate(Route(id: "live-vod-movie:\(movie.id)") { LiveVODMovieView(movie: movie) })
                    }
                    .onAppear { if index >= model.shown - 14 { model.showMore() } }
                }
            } else {
                ForEach(Array(model.series.prefix(model.shown).enumerated()), id: \.element.id) { index, series in
                    PosterCard(item: series.mediaItem, showsTitle: true) {
                        navigate(Route(id: "live-vod-series:\(series.id)") { LiveVODSeriesView(series: series) })
                    }
                    .onAppear { if index >= model.shown - 14 { model.showMore() } }
                }
            }
        }
        .padding(.horizontal, Metrics.gutter)
        .focusSection()
    }
}

/// Next and other episodes for playlist series, for the app's player wiring.
///
/// Playlist episodes are not found by stream addons, so the code that fills `PlayerHooks.nextEpisode` and
/// `PlayerHooks.requestForEpisode` should ask here first: both return nil for requests that are not playlist series.
@MainActor
enum LiveVODPlayback {
    private static var shows: [String: (series: IPTVVodSeries, episodes: [IPTVVodEpisode])] = [:]

    static func play(_ episode: IPTVVodEpisode, in series: IPTVVodSeries, episodes: [IPTVVodEpisode]) -> Bool {
        guard let request = IPTVPlayback.request(for: episode, in: series, episodes: episodes) else { return false }
        shows[series.id] = (series, episodes)
        PlayerPresenter.shared.play(request)
        return true
    }

    /// True for a request created from a playlist series.
    static func handles(_ request: PlaybackRequest) -> Bool {
        guard let id = request.item?.id else { return false }
        return shows[id] != nil
    }

    static func nextEpisode(after request: PlaybackRequest) -> PlaybackRequest? {
        guard let id = request.item?.id, let show = shows[id], let current = request.episode?.id,
              let index = show.episodes.firstIndex(where: { $0.id == current }), index + 1 < show.episodes.count else { return nil }
        return IPTVPlayback.request(for: show.episodes[index + 1], in: show.series, episodes: show.episodes)
    }

    static func request(for episode: Episode, of request: PlaybackRequest) -> PlaybackRequest? {
        guard let id = request.item?.id, let show = shows[id] else { return nil }
        return IPTVPlayback.request(forEpisodeID: episode.id, in: show.series, episodes: show.episodes)
    }
}
