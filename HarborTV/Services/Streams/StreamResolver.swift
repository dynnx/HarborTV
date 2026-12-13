import Foundation

enum StreamResolveError: LocalizedError, Sendable {
    /// Nothing on Apple TV can open this stream (bare torrent without debrid or server, YouTube id, web page).
    case unsupported(reason: String)
    /// The addon returned its "configure me" placeholder.
    case addonNotConfigured
    /// No configured debrid service holds the torrent yet.
    case notCached(services: [DebridService])
    case debrid(service: DebridService, failure: DebridFailure)
    /// The link answered with a stub far smaller than the stream promised.
    case invalidLink
    /// The torrent does not clearly contain the requested episode.
    case episodeNotFound
    case streamingServer(reason: String)

    var errorDescription: String? {
        switch self {
        case .unsupported(let reason): return reason
        case .addonNotConfigured: return "This addon needs to be configured before it can play"
        case .notCached(let services):
            return "Not cached on \(services.map(\.name).joined(separator: " or ")) yet. Pick a cached stream."
        case .debrid(let service, let failure): return "\(service.name): \(failure.errorDescription ?? failure.code)"
        case .invalidLink: return "The source returned a placeholder instead of the video"
        case .episodeNotFound: return "This torrent does not clearly contain the episode"
        case .streamingServer(let reason): return reason
        }
    }
}

struct ResolvedStream: Sendable {
    enum Route: Hashable, Sendable {
        case direct
        case debrid(DebridService)
        case streamingServer
    }
    var request: PlaybackRequest
    var route: Route
    /// Name of the file being played, when known (for subtitle matching and the info panel).
    var filename: String?
    var filesize: Int64?
}

/// Turns a ranked stream into something the player can open.
enum StreamResolver {
    private static let minimumVideoBytes: Int64 = 80 * 1_048_576
    private static let trackerURL = StreamRx(#"^(udp|https?|wss?)://"#)

    static func resolve(_ stream: RankedStream, item: MediaItem, episode: Episode?) async throws -> PlaybackRequest {
        try await resolveDetailed(stream, item: item, episode: episode).request
    }

    /// - Parameter episodes: the show's episodes in play order, carried into the request for next/previous.
    static func resolveDetailed(_ stream: RankedStream, item: MediaItem, episode: Episode?, episodes: [Episode] = [],
                                preferences: StreamPreferences = .current()) async throws -> ResolvedStream {
        let offer = stream.offer
        let hintedName = offer.behaviorHints?.filename?.nilIfEmpty

        func finish(_ url: URL, headers: [String: String], route: ResolvedStream.Route, filename: String?, filesize: Int64?) -> ResolvedStream {
            var request = PlaybackRequest(url: url, title: item.title)
            request.headers = headers
            request.subtitle = episode.map { "\($0.code) · \($0.title)" }
            request.item = item
            request.episode = episode
            request.episodes = episodes
            request.externalSubtitles = offer.subtitles ?? []
            request.sourceLabel = sourceLabel(stream, route: route)
            request.bingeGroup = offer.behaviorHints?.bingeGroup
            let name = filename?.nilIfEmpty ?? stream.filename
            StreamResolvedFiles.shared.remember(name, for: request.id)
            return ResolvedStream(request: request, route: route, filename: name, filesize: filesize)
        }

        if let raw = offer.url?.trimmingCharacters(in: .whitespaces), !raw.isEmpty {
            if raw == "#" { throw StreamResolveError.addonNotConfigured }
            let lower = raw.lowercased()
            if lower.hasPrefix("http://") || lower.hasPrefix("https://"), let url = URL(string: raw) ?? encodedURL(raw) {
                return finish(url, headers: offer.requestHeaders, route: .direct, filename: nil, filesize: offer.behaviorHints?.videoSize)
            }
            if offer.infoHash == nil { throw StreamResolveError.unsupported(reason: "This kind of link can't be opened on Apple TV") }
        }

        guard let hash = offer.infoHash?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !hash.isEmpty else {
            throw StreamResolveError.unsupported(reason: stream.playability.reason
                ?? StreamPipeline.playability(offer, seeders: stream.facts.seeders, preferences).reason ?? "No playable source")
        }

        let seriesRequest = episode != nil || item.type.isEpisodic
        let hint = episode.map { StreamEpisodeHint(season: $0.season, episode: $0.number) }
        let expectedSize = offer.behaviorHints?.videoSize ?? (seriesRequest ? nil : stream.facts.size)
        var lastError: StreamResolveError?
        var uncachedOn: [DebridService] = []

        // Services known to hold the torrent go first.
        let clients = preferences.debridClients
        let ordered = clients.filter { stream.facts.cached[$0.service] == true } + clients.filter { stream.facts.cached[$0.service] != true }
        for client in ordered {
            try Task.checkCancellation()
            do {
                let link = try await client.link(DebridFileRequest(hash: hash, fileIdx: offer.fileIdx, fileName: hintedName,
                                                                   hint: hint, seriesRequest: seriesRequest))
                guard isPlausible(link.filesize, expected: expectedSize) else {
                    lastError = .invalidLink
                    continue
                }
                return finish(link.url, headers: [:], route: .debrid(client.service), filename: link.filename, filesize: link.filesize)
            } catch let failure as DebridFailure {
                if failure.isNotCached { uncachedOn.append(client.service) }
                else if failure.code == StreamFilePickFailure.episodeUnconfirmed.rawValue { lastError = .episodeNotFound }
                else { lastError = .debrid(service: client.service, failure: failure) }
            }
        }

        if let base = preferences.remoteServerURL, !preferences.torrentsDisabled {
            do {
                let served = try await StreamingServer(base: base).stream(hash: hash, offer: offer, hint: hint, seriesRequest: seriesRequest)
                return finish(served.url, headers: [:], route: .streamingServer, filename: served.filename, filesize: served.filesize)
            } catch let error as StreamResolveError {
                if clients.isEmpty { throw error }
                lastError = lastError ?? error
            }
        }

        if let lastError { throw lastError }
        if !uncachedOn.isEmpty { throw StreamResolveError.notCached(services: uncachedOn) }
        throw StreamResolveError.unsupported(reason: StreamPipeline.playability(offer, seeders: stream.facts.seeders, preferences).reason
            ?? "Torrents need a debrid service or a streaming server on Apple TV")
    }

    /// The file name of a request this resolver produced (PlaybackRequest has no field for it).
    static func filename(for request: PlaybackRequest) -> String? {
        StreamResolvedFiles.shared.name(for: request.id)
    }

    /// Debrid services answer a dead or misfiled torrent with a small notice video; refuse those.
    static func isPlausible(_ filesize: Int64?, expected: Int64?) -> Bool {
        guard let filesize, filesize > 0 else { return true }
        if filesize < minimumVideoBytes && (expected == nil || (expected ?? 0) > minimumVideoBytes) { return false }
        if let expected, expected > 100 * 1_048_576, Double(filesize) < Double(expected) * 0.4 { return false }
        return true
    }

    private static func encodedURL(_ raw: String) -> URL? {
        raw.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed.union(.init(charactersIn: "%#"))).flatMap(URL.init(string:))
    }

    private static func sourceLabel(_ stream: RankedStream, route: ResolvedStream.Route) -> String {
        var parts = [stream.titleLine, stream.addon.name]
        if case .debrid(let service) = route { parts.append(service.name) }
        if route == .streamingServer { parts.append("Streaming server") }
        if let size = stream.facts.size { parts.append(StreamFormat.bytes(size)) }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    static func trackers(from sources: [String]?) -> [String] {
        (sources ?? []).compactMap { source in
            if source.hasPrefix("tracker:") { return String(source.dropFirst(8)) }
            if source.hasPrefix("dht:") { return nil }
            return trackerURL.test(source) ? source : nil
        }
    }
}

/// File names of recently resolved requests, kept in memory only.
final class StreamResolvedFiles: @unchecked Sendable {
    static let shared = StreamResolvedFiles()
    private let lock = NSLock()
    private var names: [UUID: String] = [:]
    private var order: [UUID] = []

    func remember(_ name: String?, for id: UUID) {
        guard let name, !name.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        names[id] = name
        order.append(id)
        if order.count > 24 { names[order.removeFirst()] = nil }
    }

    func name(for id: UUID) -> String? {
        lock.lock(); defer { lock.unlock() }
        return names[id]
    }
}

/// A Stremio streaming server on the user's network (`server.js`, port 11470), which runs the torrent engine
/// Apple TV cannot.
struct StreamingServer: Sendable {
    let base: String

    struct Served: Sendable {
        var url: URL
        var filename: String?
        var filesize: Int64?
    }

    /// True when a streaming server answers at the address.
    func isReachable() async -> Bool {
        (try? await HTTP.data("\(base)/settings", timeout: 5)) != nil
    }

    func stream(hash: String, offer: StreamOffer, hint: StreamEpisodeHint?, seriesRequest: Bool) async throws -> Served {
        let trackers = StreamResolver.trackers(from: offer.sources)
        let guess: JSONValue = hint.map { .object(["season": .number(Double($0.season)), "episode": .number(Double($0.episode))]) } ?? .object([:])
        let body: JSONValue = .object([
            "torrent": .object(["infoHash": .string(hash)]),
            "peerSearch": .object(["sources": .array((["dht:\(hash)"] + trackers).map { .string($0) }),
                                   "min": .number(40), "max": .number(200)]),
            "guessFileIdx": guess,
        ])
        let created: JSONValue
        do {
            created = try await HTTP.sendJSON(JSONValue.self, "\(base)/\(hash)/create", json: body, timeout: 15)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw StreamResolveError.streamingServer(reason: "The streaming server did not answer. Check its address in settings.")
        }
        guard let raw = created["files"]?.array ?? created["torrent"]?["files"]?.array, !raw.isEmpty else {
            throw StreamResolveError.streamingServer(reason: "The streaming server could not load this torrent")
        }
        let files = raw.enumerated().map { position, f -> (idx: Int, entry: StreamFilePicker.Entry) in
            let path = (f["path"]?.string?.nilIfEmpty ?? f["name"]?.string ?? "").replacingOccurrences(of: "\\", with: "/")
            let size = Int64(f["length"]?.double ?? f["size"]?.double ?? 0)
            return (f["idx"]?.int ?? position, StreamFilePicker.Entry(id: nil, path: path, size: size))
        }

        let hintedName = offer.behaviorHints?.filename?.nilIfEmpty
        let chosen: Int
        switch StreamFilePicker.pick(files.map(\.entry), fileIdx: offer.fileIdx, hint: hint, fileName: hintedName,
                                     seriesRequest: seriesRequest, isVideo: StreamFilePicker.isServerVideo) {
        case .success(let index): chosen = index
        case .failure(.noVideoFile): throw StreamResolveError.streamingServer(reason: "This torrent has no video file")
        case .failure: throw StreamResolveError.episodeNotFound
        }
        let file = files[chosen]
        let name = file.entry.path.split(separator: "/").last.map(String.init)

        var query = trackers.map { ("tr", $0) }
        if let filename = hintedName ?? name { query.append(("f", filename)) }
        let suffix = query.isEmpty ? "" : "?" + DebridTransport.query(query)
        guard let url = URL(string: "\(base)/\(hash)/\(file.idx)\(suffix)") else {
            throw StreamResolveError.streamingServer(reason: "The streaming server address is not valid")
        }
        return Served(url: url, filename: name, filesize: file.entry.size > 0 ? file.entry.size : nil)
    }
}
