import Foundation
import Observation

// MARK: - Models

struct IPTVVodMovie: Codable, Hashable, Identifiable, Sendable {
    /// "vod:<channel id>" (the id upstream gives playlist movies).
    var id: String
    var playlistID: String
    var title: String
    var year: Int?
    var poster: String?
    var category: String?
    var url: String
    /// 0…10
    var rating: Double?
    var added: Date?
    /// Xtream stream id, for `get_vod_info`.
    var xtreamID: String?

    var posterURL: URL? { poster.flatMap { URL(string: $0) } }
    var mediaItem: MediaItem {
        MediaItem(id: id, type: .movie, title: title, poster: posterURL, year: year, rating: rating)
    }
}

struct IPTVVodEpisode: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var season: Int
    var episode: Int
    var title: String
    var url: String
    var image: String?
    var durationSeconds: Int?
    var plot: String?

    var imageURL: URL? { image.flatMap { URL(string: $0) } }
    var asEpisode: Episode {
        Episode(id: id, title: title, season: season, number: episode, overview: plot, thumbnail: imageURL,
                released: nil, runtimeMinutes: durationSeconds.map { max(1, $0 / 60) }, rating: nil)
    }
}

struct IPTVVodSeries: Codable, Hashable, Identifiable, Sendable {
    /// "vod:series:<playlistID>:<xtream series id | title slug>".
    var id: String
    var playlistID: String
    var title: String
    var poster: String?
    var backdrop: String?
    var category: String?
    var plot: String?
    /// 0…10
    var rating: Double?
    var year: Int?
    var genre: String?
    var cast: String?
    /// Xtream series id; its episodes are fetched on demand with `IPTVVodStore.episodes(for:)`.
    var xtreamID: String?
    /// Episodes found in an M3U playlist. Empty for Xtream series until loaded.
    var episodes: [IPTVVodEpisode] = []
    var seasons: [Int] = []

    var posterURL: URL? { poster.flatMap { URL(string: $0) } }
    var mediaItem: MediaItem {
        MediaItem(id: id, type: .series, title: title, poster: posterURL, backdrop: backdrop.flatMap { URL(string: $0) },
                  overview: plot, year: year, rating: rating, genres: genre.map { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } } ?? [])
    }
}

/// Detail of one Xtream movie (`get_vod_info`).
struct IPTVVodMovieDetail: Hashable, Sendable {
    var plot: String?
    var genre: String?
    var cast: String?
    var director: String?
    var rating: Double?
    var releaseDate: String?
    var durationSeconds: Int?
    var backdrop: String?
    var youtubeTrailer: String?
    var tmdbID: Int?
}

struct IPTVVodLibrary: Codable, Sendable {
    var movies: [IPTVVodMovie] = []
    var series: [IPTVVodSeries] = []
    var fetchedAt: Date?
    var signature = ""

    var isEmpty: Bool { movies.isEmpty && series.isEmpty }
    var movieCategories: [String] { Self.categories(movies.map(\.category)) }
    var seriesCategories: [String] { Self.categories(series.map(\.category)) }

    func movies(inCategory category: String?) -> [IPTVVodMovie] {
        guard let category else { return movies }
        return movies.filter { $0.category == category }
    }

    func series(inCategory category: String?) -> [IPTVVodSeries] {
        guard let category else { return series }
        return series.filter { $0.category == category }
    }

    private static func categories(_ values: [String?]) -> [String] {
        Set(values.compactMap { $0?.nilIfEmpty }).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }
}

// MARK: - Building

enum IPTVVodBuilder {
    /// Movies and series found among an M3U playlist's non-live entries: movies deduplicated by title and year,
    /// episodes grouped into shows by the title in front of "S01E02".
    static func library(fromEntries entries: [IPTVChannel], playlistID: String) -> IPTVVodLibrary {
        var movies: [IPTVVodMovie] = []
        var movieKeys = Set<String>()
        var series: [String: IPTVVodSeries] = [:]
        var seriesOrder: [String] = []
        for entry in entries {
            switch IPTVClassifier.classify(entry) {
            case .live: continue
            case .movie:
                let title = IPTVTitle.clean(entry.name), year = IPTVTitle.year(in: entry.name)
                guard movieKeys.insert("\(IPTVTitle.slug(title))|\(year.map(String.init) ?? "")").inserted else { continue }
                movies.append(IPTVVodMovie(id: "vod:\(entry.id)", playlistID: playlistID, title: title, year: year, poster: entry.logo,
                                           category: entry.group, url: entry.url, rating: nil, added: nil, xtreamID: nil))
            case .series:
                let show = IPTVTitle.showTitle(fromEpisode: entry.name)
                let key = IPTVTitle.slug(show)
                if series[key] == nil {
                    series[key] = IPTVVodSeries(id: "vod:series:\(playlistID):\(key)", playlistID: playlistID, title: show,
                                                poster: entry.logo, category: entry.group)
                    seriesOrder.append(key)
                }
                if series[key]?.poster == nil { series[key]?.poster = entry.logo }
                let numbers = IPTVTitle.seasonEpisode(entry.name)
                series[key]?.episodes.append(IPTVVodEpisode(
                    id: "vod:\(entry.id)", season: numbers?.season ?? 1, episode: numbers?.episode ?? 0, title: IPTVTitle.clean(entry.name),
                    url: entry.url, image: entry.logo, durationSeconds: entry.duration, plot: nil))
            }
        }
        var shows = seriesOrder.compactMap { series[$0] }
        for index in shows.indices {
            shows[index].episodes = ordered(shows[index].episodes)
            shows[index].seasons = Array(Set(shows[index].episodes.map(\.season))).sorted()
        }
        return IPTVVodLibrary(movies: sortedByTitle(movies, \.title), series: sortedByTitle(shows, \.title), fetchedAt: Date())
    }

    /// Episodes without a number get one from their address order; then season, episode.
    static func ordered(_ episodes: [IPTVVodEpisode]) -> [IPTVVodEpisode] {
        var episodes = episodes
        let unnumbered = episodes.indices.filter { episodes[$0].episode == 0 }.sorted { episodes[$0].url < episodes[$1].url }
        for (offset, index) in unnumbered.enumerated() { episodes[index].episode = offset + 1 }
        return episodes.sorted { $0.season != $1.season ? $0.season < $1.season : $0.episode < $1.episode }
    }

    static func sortedByTitle<T>(_ items: [T], _ title: KeyPath<T, String>) -> [T] {
        items.sorted { $0[keyPath: title].localizedCompare($1[keyPath: title]) == .orderedAscending }
    }

    // MARK: Xtream rows

    private static func rating(_ row: [String: Any]) -> Double? {
        if let value = Xtream.double(row["rating"]), value > 0 { return min(10, value) }
        if let five = Xtream.double(row["rating_5based"]), five > 0 { return min(10, five * 2) }
        return nil
    }

    static func movies(_ rows: [[String: Any]], categories: [String: String], client: XtreamClient, playlistID: String) -> [IPTVVodMovie] {
        var seen = Set<String>()
        var out: [IPTVVodMovie] = []
        out.reserveCapacity(rows.count)
        for row in rows {
            guard let streamID = Xtream.string(row["stream_id"]) else { continue }
            let raw = Xtream.decodeBase64(Xtream.string(row["name"]))
            let name = raw.isEmpty ? "Movie \(streamID)" : raw
            let title = IPTVTitle.clean(name), year = IPTVTitle.year(in: name) ?? Xtream.int(row["year"])
            guard seen.insert("\(IPTVTitle.slug(title))|\(year.map(String.init) ?? "")").inserted else { continue }
            out.append(IPTVVodMovie(
                id: "vod:\(playlistID)::xtvod::\(streamID)", playlistID: playlistID, title: title, year: year,
                poster: Xtream.firstString(row["stream_icon"]), category: Xtream.string(row["category_id"]).flatMap { categories[$0] },
                url: client.movieURL(streamID: streamID, containerExtension: Xtream.string(row["container_extension"])),
                rating: rating(row), added: Xtream.double(row["added"]).flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil },
                xtreamID: streamID))
        }
        return sortedByTitle(out, \.title)
    }

    static func series(_ rows: [[String: Any]], categories: [String: String], playlistID: String) -> [IPTVVodSeries] {
        var seen = Set<String>()
        var out: [IPTVVodSeries] = []
        out.reserveCapacity(rows.count)
        for row in rows {
            guard let seriesID = Xtream.string(row["series_id"]), seen.insert(seriesID).inserted else { continue }
            let raw = Xtream.decodeBase64(Xtream.string(row["name"]))
            let name = raw.isEmpty ? "Series \(seriesID)" : raw
            let release = Xtream.string(row["releaseDate"]) ?? Xtream.string(row["release_date"]) ?? Xtream.string(row["year"])
            out.append(IPTVVodSeries(
                id: "vod:series:\(playlistID):\(seriesID)", playlistID: playlistID, title: IPTVTitle.showTitle(fromEpisode: name),
                poster: Xtream.firstString(row["cover"]), backdrop: Xtream.firstString(row["backdrop_path"]),
                category: Xtream.string(row["category_id"]).flatMap { categories[$0] },
                plot: Xtream.string(row["plot"])?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty, rating: rating(row),
                year: release.flatMap { IPTVTitle.year(in: $0) } ?? IPTVTitle.year(in: name),
                genre: Xtream.string(row["genre"])?.nilIfEmpty, cast: Xtream.string(row["cast"])?.nilIfEmpty, xtreamID: seriesID))
        }
        return sortedByTitle(out, \.title)
    }

    /// Episodes from a `get_series_info` answer. `episodes` is keyed by season on most panels and a nested array on some.
    static func episodes(_ info: [String: Any], series: IPTVVodSeries, client: XtreamClient) -> [IPTVVodEpisode] {
        var seasons: [(String, [Any])] = []
        if let keyed = info["episodes"] as? [String: Any] {
            seasons = keyed.compactMap { key, value in (value as? [Any]).map { (key, $0) } }
        } else if let nested = info["episodes"] as? [Any] {
            seasons = nested.enumerated().compactMap { index, value in (value as? [Any]).map { (String(index + 1), $0) } }
        }
        var out: [IPTVVodEpisode] = []
        for (seasonKey, list) in seasons {
            for case let row as [String: Any] in list {
                guard let episodeID = Xtream.string(row["id"]) else { continue }
                let detail = row["info"] as? [String: Any]
                let season = Xtream.int(row["season"]).flatMap { $0 > 0 ? $0 : nil } ?? Int(seasonKey).flatMap { $0 > 0 ? $0 : nil } ?? 1
                let number = Xtream.int(row["episode_num"]) ?? 0
                out.append(IPTVVodEpisode(
                    id: "\(series.playlistID)::xtep::\(episodeID)", season: season, episode: number,
                    title: Xtream.string(row["title"])?.trimmingCharacters(in: .whitespaces).nilIfEmpty ?? "\(series.title) S\(season)E\(number)",
                    url: client.episodeURL(episodeID: episodeID, containerExtension: Xtream.string(row["container_extension"])),
                    image: Xtream.firstString(detail?["movie_image"]) ?? series.poster,
                    durationSeconds: Xtream.int(detail?["duration_secs"]).flatMap { $0 > 0 ? $0 : nil },
                    plot: Xtream.string(detail?["plot"])?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty))
            }
        }
        return ordered(out)
    }

    static func movieDetail(_ raw: [String: Any]) -> IPTVVodMovieDetail {
        let info = raw["info"] as? [String: Any] ?? [:]
        func text(_ key: String) -> String? { Xtream.string(info[key])?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty }
        return IPTVVodMovieDetail(
            plot: text("plot") ?? text("description"), genre: text("genre"), cast: text("cast") ?? text("actors"), director: text("director"),
            rating: Xtream.double(info["rating"]).flatMap { $0 > 0 ? min(10, $0) : nil }, releaseDate: text("releasedate") ?? text("release_date"),
            durationSeconds: Xtream.int(info["duration_secs"]).flatMap { $0 > 0 ? $0 : nil },
            backdrop: Xtream.firstString(info["backdrop_path"]), youtubeTrailer: text("youtube_trailer"), tmdbID: Xtream.int(info["tmdb_id"]))
    }
}

// MARK: - Store

/// Movies and series a playlist offers: fetched through the Xtream API for Xtream accounts, or picked out of the
/// playlist's own entries for M3U playlists that mix VOD in. Cached on disk for six hours like channels.
@MainActor
@Observable
final class IPTVVodStore {
    static let shared = IPTVVodStore()

    private(set) var libraries: [String: IPTVVodLibrary] = [:]
    private(set) var states: [String: IPTVLoadState] = [:]

    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var episodeCache: [String: [IPTVVodEpisode]] = [:]
    @ObservationIgnored private var detailCache: [String: IPTVVodMovieDetail] = [:]

    private init() {}

    func library(for playlistID: String) -> IPTVVodLibrary? { libraries[playlistID] }
    func state(of playlistID: String) -> IPTVLoadState { states[playlistID] ?? .idle }

    /// Load the library of a playlist. A cached copy shows at once; it is refetched when older than six hours or when `force`.
    func load(_ playlist: IPTVPlaylist, force: Bool = false) async {
        let id = playlist.id
        if let running = tasks[id] {
            if !force { await running.value; return }
            running.cancel()
        }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.run(playlist, force: force)
        }
        tasks[id] = task
        await task.value
        if tasks[id] == task { tasks[id] = nil }
    }

    private func run(_ playlist: IPTVPlaylist, force: Bool) async {
        let id = playlist.id
        guard playlist.kind != .epg else { return }
        guard let credentials = playlist.kind == .xtream ? playlist.xtreamCredentials : nil else {
            // M3U: classify the playlist's own non-live entries.
            let entries = IPTVStore.shared.vodEntries(of: id)
            let library = await Task.detached(priority: .userInitiated) { IPTVVodBuilder.library(fromEntries: entries, playlistID: id) }.value
            guard !Task.isCancelled else { return }
            libraries[id] = library
            states[id] = .ready
            return
        }

        let signature = playlist.signature
        if let current = libraries[id], current.signature != signature { libraries[id] = nil }
        if libraries[id] == nil, !force {
            let restored = await Task.detached(priority: .userInitiated) { () -> IPTVVodLibrary? in
                guard let library = DiskCache.data.load(IPTVVodLibrary.self, IPTVDiskFormat.vodKey(id)), library.signature == signature else { return nil }
                return library
            }.value
            guard !Task.isCancelled else { return }
            if let restored { libraries[id] = restored; states[id] = .ready }
        }
        if !force, let fetched = libraries[id]?.fetchedAt, Date().timeIntervalSince(fetched) < IPTVStore.playlistLifetime { return }

        let hadLibrary = libraries[id] != nil
        if !hadLibrary { states[id] = .loading(channels: 0) }
        let client = XtreamClient(credentials, userAgent: playlist.userAgent)
        let result = await Task.detached(priority: .userInitiated) { () -> Result<IPTVVodLibrary, Error> in
            // Movies and series load side by side; one failing does not lose the other.
            async let movieTask: Result<[IPTVVodMovie], Error> = {
                do {
                    async let categories = client.vodCategories()
                    async let rows = client.vodRows()
                    let names = Dictionary(try await categories.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
                    return .success(IPTVVodBuilder.movies(try await rows, categories: names, client: client, playlistID: id))
                } catch { return .failure(error) }
            }()
            async let seriesTask: Result<[IPTVVodSeries], Error> = {
                do {
                    async let categories = client.seriesCategories()
                    async let rows = client.seriesRows()
                    let names = Dictionary(try await categories.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
                    return .success(IPTVVodBuilder.series(try await rows, categories: names, playlistID: id))
                } catch { return .failure(error) }
            }()
            let (movies, series) = await (movieTask, seriesTask)
            if case .failure(let movieError) = movies, case .failure = series { return .failure(movieError) }
            var library = IPTVVodLibrary(signature: signature)
            library.movies = (try? movies.get()) ?? []
            library.series = (try? series.get()) ?? []
            // Only a complete fetch is stamped (and so trusted for six hours); a partial one is retried next time.
            if case .success = movies, case .success = series {
                library.fetchedAt = Date()
                DiskCache.data.save(IPTVDiskFormat.vodKey(id), library)
            }
            return .success(library)
        }.value

        guard !Task.isCancelled else { return }
        switch result {
        case .success(var library):
            // Keep the cached half when only one half failed this time.
            if let previous = libraries[id] {
                if library.movies.isEmpty { library.movies = previous.movies }
                if library.series.isEmpty { library.series = previous.series }
            }
            libraries[id] = library
            states[id] = .ready
        case .failure(let error):
            if IPTVNet.isCancellation(error) { return }
            states[id] = hadLibrary ? .ready : .failed(IPTVNet.networkMessage(error))
        }
    }

    /// Episodes of a series, in play order. Xtream series fetch `get_series_info` once per session.
    func episodes(for series: IPTVVodSeries) async throws -> [IPTVVodEpisode] {
        if !series.episodes.isEmpty { return series.episodes }
        if let cached = episodeCache[series.id] { return cached }
        guard let seriesID = series.xtreamID, let playlist = IPTVStore.shared.playlist(id: series.playlistID),
              let credentials = playlist.xtreamCredentials else { return [] }
        let client = XtreamClient(credentials, userAgent: playlist.userAgent)
        let episodes = try await Task.detached(priority: .userInitiated) {
            IPTVVodBuilder.episodes(try await client.seriesInfo(seriesID: seriesID), series: series, client: client)
        }.value
        episodeCache[series.id] = episodes
        return episodes
    }

    /// Plot, cast, runtime and backdrop of an Xtream movie. Nil for movies that came from an M3U playlist.
    func detail(for movie: IPTVVodMovie) async throws -> IPTVVodMovieDetail? {
        if let cached = detailCache[movie.id] { return cached }
        guard let streamID = movie.xtreamID, let playlist = IPTVStore.shared.playlist(id: movie.playlistID),
              let credentials = playlist.xtreamCredentials else { return nil }
        let client = XtreamClient(credentials, userAgent: playlist.userAgent)
        let detail = try await Task.detached(priority: .userInitiated) {
            IPTVVodBuilder.movieDetail(try await client.vodInfo(streamID: streamID))
        }.value
        detailCache[movie.id] = detail
        return detail
    }

    /// Search movie and series titles of one playlist.
    func search(_ query: String, playlistID: String, limit: Int = 100) -> (movies: [IPTVVodMovie], series: [IPTVVodSeries]) {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty, let library = libraries[playlistID] else { return ([], []) }
        return (Array(library.movies.lazy.filter { IPTVText.matches($0.title, needle: needle) }.prefix(limit)),
                Array(library.series.lazy.filter { IPTVText.matches($0.title, needle: needle) }.prefix(limit)))
    }

    func clear(_ playlistID: String) {
        tasks[playlistID]?.cancel()
        tasks[playlistID] = nil
        libraries[playlistID] = nil
        states[playlistID] = nil
        let prefix = "vod:series:\(playlistID):"
        episodeCache = episodeCache.filter { !$0.key.hasPrefix(prefix) }
        detailCache = detailCache.filter { !$0.key.hasPrefix("vod:\(playlistID)::") }
        DiskCache.data.remove(IPTVDiskFormat.vodKey(playlistID))
    }
}
