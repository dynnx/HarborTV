import Foundation

/// One place music comes from. Every call is plain HTTPS; sources that cannot do something throw `unsupported`.
protocol MusicSource: Sendable {
    var id: String { get }
    var name: String { get }
    /// False until the viewer has connected it (anonymous sources are always configured).
    var isConfigured: Bool { get }
    /// Whether `resolve` can produce audio. The open catalog only lists.
    var isPlayable: Bool { get }

    func home() async throws -> [MusicShelf]
    func search(_ query: String, limit: Int) async throws -> MusicSearchResults
    /// Plain track search, used to find an upload of a catalog track.
    func searchTracks(_ query: String, limit: Int) async throws -> [MusicTrack]
    func albumTracks(_ album: MusicAlbum) async throws -> [MusicTrack]
    func artistTop(_ artist: MusicArtist) async throws -> [MusicTrack]
    func artistShelves(_ artist: MusicArtist) async throws -> [MusicShelf]
    func playlistTracks(_ playlist: MusicPlaylist) async throws -> [MusicTrack]
    func resolve(_ track: MusicTrack) async throws -> MusicStream
}

extension MusicSource {
    func unsupported(_ request: String) -> MusicFailure { .message("\(name) does not support \(request)") }
    func searchTracks(_ query: String, limit: Int) async throws -> [MusicTrack] { try await search(query, limit: limit).tracks }
    func artistShelves(_ artist: MusicArtist) async throws -> [MusicShelf] { [] }
    func playlistTracks(_ playlist: MusicPlaylist) async throws -> [MusicTrack] { throw unsupported("playlists") }
}

/// The registry of sources and the fan-out over them (the tvOS counterpart of the desktop ConnectorRegistry).
enum MusicSources {
    static let catalog = MusicCatalogSource()
    static let soundCloud = MusicSoundCloudSource()
    static let subsonic = MusicSubsonicSource()
    static let jellyfin = MusicJellyfinSource()

    static let all: [any MusicSource] = [soundCloud, catalog, subsonic, jellyfin]

    /// Mirrors MUSIC_SOURCE_ORDER on desktop, minus the sources that cannot run on tvOS.
    private static let order = ["catalog", "soundcloud", "jellyfin", "subsonic"]

    static func source(_ id: String) -> (any MusicSource)? { all.first { $0.id == id } }
    static func name(_ id: String) -> String { source(id)?.name ?? id }

    static var configured: [any MusicSource] {
        all.filter { $0.isConfigured && ($0.id != "soundcloud" || AppSettings.shared[.musicSoundCloudEnabled]) }
    }
    static var playable: [any MusicSource] { configured.filter(\.isPlayable) }

    private static func rank(_ id: String) -> Int {
        if id == AppSettings.shared[.musicPreferredSource] { return -1 }
        return order.firstIndex(of: id) ?? order.count
    }

    // MARK: Home

    /// Home shelves from every configured source, each under its own deadline. Servers the viewer connected come first.
    static func home() async -> (shelves: [MusicShelf], errors: [String]) {
        let sources = configured
        let results = await withTaskGroup(of: (String, Result<[MusicShelf], Error>).self) { group -> [String: Result<[MusicShelf], Error>] in
            for source in sources {
                group.addTask {
                    do { return (source.id, .success(try await musicWithTimeout(15, source.name) { try await source.home() })) }
                    catch { return (source.id, .failure(error)) }
                }
            }
            var gathered: [String: Result<[MusicShelf], Error>] = [:]
            for await (id, result) in group { gathered[id] = result }
            return gathered
        }
        var shelves: [MusicShelf] = []
        var errors: [String] = []
        for id in ["jellyfin", "subsonic", "catalog", "soundcloud"] {
            switch results[id] {
            case .success(let rows): shelves.append(contentsOf: rows)
            case .failure(let error): errors.append("\(name(id)): \(error.localizedDescription)")
            case nil: break
            }
        }
        return (shelves, errors)
    }

    // MARK: Search

    /// One lane per source with a 9 s deadline; a slow or failing source cannot empty the result set.
    static func search(_ query: String, limit: Int = 24) async throws -> MusicSearchResults {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return MusicSearchResults() }
        let pool = max(limit, 40)
        let sources = configured.sorted { rank($0.id) < rank($1.id) }
        let lanes = await withTaskGroup(of: (Int, Result<MusicSearchResults, Error>).self) { group -> [(Int, Result<MusicSearchResults, Error>)] in
            for (index, source) in sources.enumerated() {
                group.addTask {
                    do { return (index, .success(try await musicWithTimeout(9, source.name) { try await source.search(trimmed, limit: pool) })) }
                    catch { return (index, .failure(error)) }
                }
            }
            var gathered: [(Int, Result<MusicSearchResults, Error>)] = []
            for await lane in group { gathered.append(lane) }
            return gathered.sorted { $0.0 < $1.0 }
        }
        let live = lanes.compactMap { lane in (try? lane.1.get()).map { (sources[lane.0].id, $0) } }
        if live.isEmpty {
            let reasons = lanes.compactMap { lane -> String? in
                if case .failure(let error) = lane.1 { return "\(sources[lane.0].name): \(error.localizedDescription)" }
                return nil
            }
            throw MusicFailure.message(reasons.isEmpty ? "Music sources are offline" : reasons.joined(separator: "; "))
        }
        // Songs lead with the preferred playable source; artists, albums and playlists lead with the catalog, whose
        // entries are the real acts rather than uploader accounts.
        let listed = live.sorted { (order.firstIndex(of: $0.0) ?? order.count) < (order.firstIndex(of: $1.0) ?? order.count) }.map(\.1)
        return MusicSearchResults(
            tracks: merge(live.map(\.1.tracks), limit: limit) { $0.songKey },
            albums: merge(listed.map(\.albums), limit: limit) { "\(MusicText.normalized($0.title))|\(MusicText.normalized($0.artist))" },
            artists: merge(listed.map(\.artists), limit: limit) { "\($0.connectorID):\($0.id)" },
            playlists: merge(listed.map(\.playlists), limit: limit) { "\(MusicText.normalized($0.name))|\($0.connectorID)" })
    }

    /// Lanes arrive in source-priority order: the first lane to supply an identity keeps its copy, ranked by the best
    /// position any source gave it.
    private static func merge<T>(_ lanes: [[T]], limit: Int, key: (T) -> String) -> [T] {
        var merged: [String: (item: T, lane: Int, rank: Int)] = [:]
        for (laneIndex, lane) in lanes.enumerated() {
            for (position, item) in lane.enumerated() {
                let k = key(item)
                if k.isEmpty { continue }
                if let existing = merged[k] { merged[k] = (existing.item, existing.lane, min(existing.rank, position)) }
                else { merged[k] = (item, laneIndex, position) }
            }
        }
        return merged.values.sorted { ($0.rank, $0.lane) < ($1.rank, $1.lane) }.prefix(limit).map(\.item)
    }

    // MARK: Collections

    private static func owner(_ connectorID: String) throws -> any MusicSource {
        guard let source = source(connectorID) else { throw MusicFailure.message("This music source is not available on Apple TV") }
        return source
    }

    static func albumTracks(_ album: MusicAlbum) async throws -> [MusicTrack] { try await owner(album.connectorID).albumTracks(album) }
    static func artistTop(_ artist: MusicArtist) async throws -> [MusicTrack] { try await owner(artist.connectorID).artistTop(artist) }
    static func artistShelves(_ artist: MusicArtist) async throws -> [MusicShelf] { try await owner(artist.connectorID).artistShelves(artist) }
    static func playlistTracks(_ playlist: MusicPlaylist) async throws -> [MusicTrack] {
        try await musicWithTimeout(25, name(playlist.connectorID)) { try await owner(playlist.connectorID).playlistTracks(playlist) }
    }

    // MARK: Playback

    /// Turn a track into audio. A track listed by a playable source resolves there; a catalog track is matched to an
    /// upload on the preferred source first, then on the others (desktop `candidates_for` then `candidates`).
    static func resolve(_ track: MusicTrack) async throws -> MusicStream {
        if let own = source(track.connectorID), own.isPlayable {
            guard own.isConfigured else { throw MusicFailure.message("Connect \(own.name) to play this track") }
            return try await own.resolve(track)
        }
        let candidates = playable.sorted { rank($0.id) < rank($1.id) }
        guard !candidates.isEmpty else { throw MusicFailure.message("No playable music source is connected") }
        var lastError: Error?
        for source in candidates {
            do {
                let matches = try await musicWithTimeout(18, "\(source.name) lookup") { try await MusicMatching.discover(track, in: source) }
                for match in matches {
                    do { return try await source.resolve(match) } catch { lastError = error }
                }
            } catch { lastError = error }
        }
        if let lastError, candidates.count == 1 { throw lastError }
        throw MusicFailure.message("No source has \u{201C}\(track.title)\u{201D} by \(track.artist)")
    }
}
