import Foundation
import Observation

enum MediaServerPlexLinkState: Equatable {
    case idle
    /// Show the code and "plex.tv/link".
    case waiting(PlexLinkCode)
    /// The account is linked; let the user pick a server and call `addPlexServer`.
    case choosing([PlexServerCandidate])
    case expired
    case failed(String)
}

/// The active profile's home media servers: connections, browsing, finding copies of a title, playback and progress.
@MainActor
@Observable
final class MediaServerStore {
    static let shared = MediaServerStore()

    private(set) var connections: [MediaServerConnection] = []
    private(set) var plexLink: MediaServerPlexLinkState = .idle

    var enabledConnections: [MediaServerConnection] { connections.filter { $0.enabled } }
    var hasServers: Bool { !enabledConnections.isEmpty }

    private struct ActivePlayback {
        var connectionID: String
        var entry: MediaServerEntry
        var sessionID: String?
        var lastReport = Date.distantPast
        var markedWatched = false
    }

    @ObservationIgnored private var linkTask: Task<Void, Never>?
    @ObservationIgnored private var active: [String: ActivePlayback] = [:]
    @ObservationIgnored private var observer: NSObjectProtocol?

    /// Seconds between progress reports to a server.
    static let reportInterval: TimeInterval = 10

    private init() {
        connections = AppSettings.shared[.mediaServerConnections]
        observer = NotificationCenter.default.addObserver(forName: .harborProfileChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.cancelPlexLink()
                self?.active = [:]
                self?.connections = AppSettings.shared[.mediaServerConnections]
            }
        }
    }

    // MARK: Connections

    private func persist() {
        AppSettings.shared[.mediaServerConnections] = connections
        NotificationCenter.default.post(name: .harborMediaServersChanged, object: nil)
        NotificationCenter.default.post(name: .harborSourcesChanged, object: nil)
    }

    func connection(id: String) -> MediaServerConnection? { connections.first { $0.id == id } }

    nonisolated static func client(for connection: MediaServerConnection) -> MediaServerClient {
        switch connection.provider {
        case .plex: return PlexClient(connection: connection)
        case .jellyfin: return JellyfinClient(connection: connection)
        case .emby: return EmbyClient(connection: connection)
        }
    }

    /// Saves changed options (name, quality, toggles) of an existing connection.
    func update(_ connection: MediaServerConnection) {
        guard let index = connections.firstIndex(where: { $0.id == connection.id }) else { return }
        connections[index] = connection
        persist()
    }

    func remove(id: String) {
        connections.removeAll { $0.id == id }
        if AppSettings.shared[.preferredMediaServerID] == id { AppSettings.shared[.preferredMediaServerID] = "" }
        persist()
    }

    private func add(_ connection: MediaServerConnection) {
        // Signing in again to the same server and user replaces the old entry instead of duplicating it.
        connections.removeAll { $0.provider == connection.provider && $0.origin == connection.origin && $0.userID == connection.userID }
        connections.append(connection)
        persist()
    }

    /// Adds a Jellyfin or Emby server with a username and password. `address` may omit the scheme and port:
    /// http and https are tried, with port 8096 when none is given.
    @discardableResult
    func addServer(provider: MediaServerProvider, address: String, username: String, password: String, name: String? = nil) async throws -> MediaServerConnection {
        let origins = MediaServerTransport.candidateOrigins(address, provider: provider)
        guard provider != .plex, !origins.isEmpty else { throw MediaServerError.invalidAddress }
        var lastError: Error = MediaServerError.invalidAddress
        for origin in origins {
            do {
                let result = provider == .emby
                    ? try await EmbyClient.authenticate(origin: origin, username: username, password: password)
                    : try await JellyfinClient.authenticate(origin: origin, username: username, password: password)
                let connection = MediaServerConnection(id: UUID().uuidString.lowercased(), provider: provider,
                                                       name: name?.nilIfEmpty ?? result.serverName ?? provider.displayName,
                                                       origin: origin, userID: result.userID, userName: result.userName, token: result.token)
                add(connection)
                return connection
            } catch MediaServerError.unauthorized {
                // The server answered and refused the credentials; other addresses will not help.
                throw MediaServerError.unauthorized
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    // MARK: Plex link

    /// Starts linking a Plex account. Show `code` and "plex.tv/link"; the store polls every 1.5 s until the code is
    /// entered (state `.choosing` with the account's servers) or it expires.
    @discardableResult
    func beginPlexLink() async throws -> PlexLinkCode {
        cancelPlexLink()
        let code: PlexLinkCode
        do { code = try await PlexAuth.requestCode() }
        catch {
            plexLink = .failed(error.localizedDescription)
            throw error
        }
        plexLink = .waiting(code)
        linkTask = Task { [weak self] in
            while !Task.isCancelled, Date() < code.expiresAt {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                if Task.isCancelled { return }
                guard let token = (try? await PlexAuth.poll(code)) ?? nil else { continue }
                do {
                    let servers = try await PlexAuth.servers(accountToken: token)
                    if Task.isCancelled { return }
                    self?.plexLink = servers.isEmpty ? .failed("No Plex servers are shared with this account.") : .choosing(servers)
                } catch {
                    self?.plexLink = .failed(error.localizedDescription)
                }
                self?.linkTask = nil
                return
            }
            if !Task.isCancelled {
                self?.plexLink = .expired
                self?.linkTask = nil
            }
        }
        return code
    }

    func cancelPlexLink() {
        linkTask?.cancel()
        linkTask = nil
        plexLink = .idle
    }

    /// Connects one of the linked account's servers, using its first address that answers.
    @discardableResult
    func addPlexServer(_ candidate: PlexServerCandidate) async throws -> MediaServerConnection {
        guard let reachable = await PlexAuth.reachableOrigin(candidate) else {
            throw MediaServerError.unreachable(candidate.name)
        }
        let connection = MediaServerConnection(id: UUID().uuidString.lowercased(), provider: .plex, name: candidate.name.nilIfEmpty ?? reachable.name,
                                               origin: reachable.origin, userID: candidate.id, userName: nil, token: candidate.token)
        add(connection)
        if case .choosing(let all) = plexLink, all.count <= 1 { plexLink = .idle }
        return connection
    }

    // MARK: Browsing

    nonisolated func libraries(of connection: MediaServerConnection) async throws -> [MediaServerLibrary] {
        let all = try await Self.client(for: connection).libraries()
        guard let enabled = connection.enabledLibraryIDs else { return all }
        return all.filter { enabled.contains($0.id) }
    }

    nonisolated func recentlyAdded(on connection: MediaServerConnection, library: MediaServerLibrary? = nil, limit: Int = 30) async throws -> [MediaServerEntry] {
        try await Self.client(for: connection).recentlyAdded(library: library, limit: limit)
    }

    /// Resume lists of every enabled server that opted in, most recently played first.
    func continueWatching(limit: Int = 30) async -> [MediaServerEntry] {
        let servers = enabledConnections.filter { $0.includeContinueWatching }
        let lists = await IntegrationHTTP.mapLimit(servers, limit: 4) { connection in
            (try? await Self.client(for: connection).continueWatching(limit: limit)) ?? []
        }
        return Array(lists.flatMap { $0 }.sorted { ($0.progress?.updatedAt ?? .distantPast) > ($1.progress?.updatedAt ?? .distantPast) }.prefix(limit))
    }

    /// One page of a library's movies or shows (`kind` defaults to the library's own kind).
    nonisolated func items(on connection: MediaServerConnection, library: MediaServerLibrary, kind: MediaServerEntry.Kind? = nil,
                           start: Int = 0, limit: Int = 60) async throws -> MediaServerPage {
        try await Self.client(for: connection).items(in: library, kind: kind ?? (library.kind == .series ? .series : .movie), start: start, limit: limit)
    }

    nonisolated func seasons(of show: MediaServerEntry, on connection: MediaServerConnection) async throws -> [MediaServerEntry] {
        try await Self.client(for: connection).seasons(ofShow: show.kind == .series ? show.serverID : (show.parentID ?? show.serverID))
    }

    /// Episodes of a show, stamped with the show's provider ids so they merge with the rest of the app.
    nonisolated func episodes(of show: MediaServerEntry, season: Int? = nil, on connection: MediaServerConnection) async throws -> [MediaServerEntry] {
        let showID = show.kind == .series ? show.serverID : (show.parentID ?? show.serverID)
        return try await Self.client(for: connection).episodes(ofShow: showID, season: season).map { episode in
            var out = episode
            out.imdbID = show.imdbID; out.tmdbID = show.tmdbID; out.tvdbID = show.tvdbID
            out.seriesTitle = out.seriesTitle ?? (show.kind == .series ? show.title : show.seriesTitle)
            return out
        }
    }

    /// Searches every enabled server.
    func search(_ query: String, limit: Int = 30) async -> [MediaServerEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let lists = await IntegrationHTTP.mapLimit(enabledConnections, limit: 4) { connection in
            (try? await Self.client(for: connection).search(trimmed, limit: limit)) ?? []
        }
        return lists.flatMap { $0 }
    }

    // MARK: Copies of a title

    /// The files on the user's servers that can play `item` (or one `episode` of it), preferred server first, then best quality.
    func versions(for item: MediaItem, episode: Episode? = nil) async -> [MediaServerCopy] {
        let servers = enabledConnections
        guard !servers.isEmpty else { return [] }
        let preferred = AppSettings.shared[.preferredMediaServerID]
        let lists = await IntegrationHTTP.mapLimit(servers, limit: 4) { connection in
            await Self.copies(of: item, episode: episode, on: connection)
        }
        return lists.flatMap { $0 }.sorted { a, b in
            let ap = a.connection.id == preferred, bp = b.connection.id == preferred
            if ap != bp { return ap }
            if (a.version.height ?? 0) != (b.version.height ?? 0) { return (a.version.height ?? 0) > (b.version.height ?? 0) }
            return (a.version.bitrateKbps ?? 0) > (b.version.bitrateKbps ?? 0)
        }
    }

    nonisolated private static func copies(of item: MediaItem, episode: Episode?, on connection: MediaServerConnection) async -> [MediaServerCopy] {
        let client = client(for: connection)
        let identity = IntegrationIdentity(item: item)
        var targets: [MediaServerEntry] = []
        // A title that came from this server is addressed by its own id.
        let scoped = "\(MediaServerEntry.idPrefix)\(connection.id):"
        if item.id.hasPrefix(scoped) {
            if let found = try? await client.detail(String(item.id.dropFirst(scoped.count))) { targets = [found] }
        } else if item.id.hasPrefix(MediaServerEntry.idPrefix) {
            return []
        } else {
            targets = (try? await client.find(imdb: identity.imdb, tmdb: identity.tmdb, title: item.title, year: item.year,
                                              kind: item.type.isEpisodic ? .series : .movie)) ?? []
        }
        var playable: [MediaServerEntry] = []
        for target in targets {
            if target.kind == .movie {
                playable.append(target)
            } else if target.kind == .series, let episode {
                let matches = ((try? await client.episodes(ofShow: target.serverID, season: episode.season)) ?? [])
                    .filter { $0.season == episode.season && $0.episode == episode.number }
                playable += matches.map { match in
                    var out = match
                    out.imdbID = target.imdbID; out.tmdbID = target.tmdbID; out.tvdbID = target.tvdbID
                    out.seriesTitle = out.seriesTitle ?? target.title
                    return out
                }
            }
        }
        var copies: [MediaServerCopy] = []
        for var entry in playable {
            // Listings can omit the file details; ask for the item itself when they do.
            if entry.versions.isEmpty, let full = try? await client.detail(entry.serverID) {
                entry.versions = full.versions
                entry.progress = entry.progress ?? full.progress
            }
            copies += entry.versions.map { MediaServerCopy(connection: connection, entry: entry, version: $0) }
        }
        return copies
    }

    // MARK: Playback

    /// Builds the player request for a copy: direct play when the file fits `quality` (the connection's preference by
    /// default), otherwise an HLS transcode. Resumes from the server's saved position unless `startAt` is given.
    func playbackRequest(for copy: MediaServerCopy, item: MediaItem? = nil, episode: Episode? = nil, episodes: [Episode] = [],
                         quality: MediaServerQuality? = nil, startAt: Double? = nil) async throws -> PlaybackRequest {
        guard let connection = connection(id: copy.connection.id) else { throw MediaServerError.missingConnection }
        let progress = copy.entry.progress
        let resume = startAt ?? ((progress?.played == false && (progress?.position ?? 0) > 0) ? progress?.position : nil)
        // A transcode is always requested from the beginning and the player seeks to the resume point, so the
        // positions the player reports stay absolute for progress sync and skip segments.
        let playback = try await Self.client(for: connection).playback(entry: copy.entry, versionID: copy.version.id,
                                                                      quality: quality ?? connection.preferredQuality, startAt: nil)
        let show = item ?? copy.entry.mediaItem
        let playedEpisode = episode ?? copy.entry.episodeValue(show: show)
        var request = PlaybackRequest(url: playback.url, title: show.title)
        request.headers = playback.headers
        request.subtitle = playedEpisode.map { "\($0.code) · \($0.title)" }
        request.item = show
        request.episode = playedEpisode
        request.episodes = episodes
        request.startAt = resume
        request.externalSubtitles = playback.subtitles
        request.sourceLabel = [copy.version.qualityLabel, connection.provider.displayName, connection.name,
                               playback.direct ? copy.version.detailLabel.nilIfEmpty : "Transcode \(playback.quality.label)"]
            .compactMap { $0 }.joined(separator: " · ")
        active[playback.url.absoluteString] = ActivePlayback(connectionID: connection.id, entry: copy.entry, sessionID: playback.sessionID)
        return request
    }

    /// Other copies of what is playing, as choices for the player's stream switcher.
    func streamChoices(for request: PlaybackRequest) async -> [StreamChoice] {
        guard let item = request.item else { return [] }
        let current = active[request.url.absoluteString]
        return await versions(for: item, episode: request.episode).map { copy in
            StreamChoice(id: "mediaserver:\(copy.id)", title: copy.title, detail: copy.detail,
                         isCurrent: copy.entry.id == current?.entry.id && request.sourceLabel?.hasPrefix(copy.version.qualityLabel) == true) {
                try await MediaServerStore.shared.playbackRequest(for: copy, item: item, episode: request.episode, episodes: request.episodes)
            }
        }
    }

    /// True when the request plays from one of the user's servers.
    func isServerPlayback(_ request: PlaybackRequest) -> Bool { active[request.url.absoluteString] != nil }

    // MARK: Progress

    /// Player hook: reports the position at most every 10 s and marks the item watched once the threshold is passed.
    func playbackProgress(_ request: PlaybackRequest, position: Double, duration: Double, finished: Bool) {
        let key = request.url.absoluteString
        guard var state = active[key], let connection = connection(id: state.connectionID), connection.writeProgress else { return }
        let client = Self.client(for: connection)
        let entry = state.entry
        if finished, !state.markedWatched {
            state.markedWatched = true
            active[key] = state
            Task.detached { try? await client.setWatched(entry: entry, watched: true) }
            return
        }
        guard !state.markedWatched, Date().timeIntervalSince(state.lastReport) >= Self.reportInterval else { return }
        state.lastReport = Date()
        active[key] = state
        let session = state.sessionID
        Task.detached {
            try? await client.reportProgress(entry: entry, position: position, duration: duration > 0 ? duration : nil, paused: false, sessionID: session)
        }
    }

    /// Player hook: saves the final position and ends a transcode session.
    func playbackStopped(_ request: PlaybackRequest, position: Double, duration: Double) {
        guard let state = active.removeValue(forKey: request.url.absoluteString), let connection = connection(id: state.connectionID) else { return }
        let client = Self.client(for: connection)
        let threshold = Double(AppSettings.shared[.trackerWatchedPercent]) / 100
        let watched = duration > 0 && position / duration >= threshold
        Task.detached {
            // Without progress writes nothing is sent: a "stopped" report always carries a position the server would save.
            guard connection.writeProgress else { return }
            try? await client.reportStopped(entry: state.entry, position: position, duration: duration > 0 ? duration : nil, sessionID: state.sessionID)
            if watched, !state.markedWatched { try? await client.setWatched(entry: state.entry, watched: true) }
        }
    }

    /// Marks an entry watched or unwatched on its server.
    nonisolated func setWatched(_ entry: MediaServerEntry, watched: Bool, on connection: MediaServerConnection) async throws {
        try await Self.client(for: connection).setWatched(entry: entry, watched: watched)
    }

    /// Marks every server copy of a title or episode watched or unwatched (for "Mark as watched" elsewhere in the app).
    func setWatched(_ item: MediaItem, episode: Episode? = nil, watched: Bool) async {
        var seen = Set<String>()
        for copy in await versions(for: item, episode: episode) where copy.connection.writeProgress && seen.insert(copy.entry.id).inserted {
            try? await Self.client(for: copy.connection).setWatched(entry: copy.entry, watched: watched)
        }
    }
}
