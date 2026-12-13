import Foundation

enum MediaServerProvider: String, Codable, Hashable, CaseIterable {
    case plex, jellyfin, emby

    var displayName: String {
        switch self {
        case .plex: return "Plex"
        case .jellyfin: return "Jellyfin"
        case .emby: return "Emby"
        }
    }
    var defaultPort: Int { self == .plex ? 32400 : 8096 }
}

/// Streaming quality presets (upstream MEDIA_SERVER_QUALITIES). `original` direct-plays the file.
enum MediaServerQuality: String, Codable, Hashable, CaseIterable {
    case original
    case uhd40 = "4k-40"
    case fhd20 = "1080p-20"
    case fhd12 = "1080p-12"
    case hd4 = "720p-4"
    case sd2 = "480p-2"
    case low = "360p-0.7"

    var label: String {
        switch self {
        case .original: return "Original"
        case .uhd40: return "4K · 40 Mbps"
        case .fhd20: return "1080p · 20 Mbps"
        case .fhd12: return "1080p · 12 Mbps"
        case .hd4: return "720p · 4 Mbps"
        case .sd2: return "480p · 2 Mbps"
        case .low: return "360p · 0.7 Mbps"
        }
    }
    var maxWidth: Int? { [.uhd40: 3840, .fhd20: 1920, .fhd12: 1920, .hd4: 1280, .sd2: 854, .low: 640][self] }
    var maxHeight: Int? { [.uhd40: 2160, .fhd20: 1080, .fhd12: 1080, .hd4: 720, .sd2: 480, .low: 360][self] }
    var maxBitrateKbps: Int? { [.uhd40: 40_000, .fhd20: 20_000, .fhd12: 12_000, .hd4: 4_000, .sd2: 2_000, .low: 700][self] }

    func fits(_ version: MediaServerVersion) -> Bool {
        if self == .original { return true }
        return (version.height == nil || version.height! <= (maxHeight ?? .max))
            && (version.bitrateKbps == nil || version.bitrateKbps! <= (maxBitrateKbps ?? .max))
    }
}

/// One configured server for the active profile. Small enough to live in settings (token included).
struct MediaServerConnection: Codable, Hashable, Identifiable {
    var id: String
    var provider: MediaServerProvider
    var name: String
    /// Scheme, host, port and optional reverse-proxy prefix, without a trailing slash.
    var origin: String
    var userID: String
    var userName: String?
    var token: String
    var enabled: Bool = true
    /// Play the original file when it fits `preferredQuality`.
    var directPlay: Bool = true
    /// Ask the server for an HLS transcode when the file does not fit.
    var transcodeFallback: Bool = true
    var preferredQuality: MediaServerQuality = .original
    /// Report position and watched state back to the server.
    var writeProgress: Bool = true
    /// Include this server's resume list in Continue Watching.
    var includeContinueWatching: Bool = true
    /// Library ids to browse; nil means all.
    var enabledLibraryIDs: [String]?
    var createdAt: Date = Date()
}

struct MediaServerLibrary: Codable, Hashable, Identifiable {
    enum Kind: String, Codable { case movie, series, mixed }
    var id: String
    var connectionID: String
    var name: String
    var kind: Kind
}

struct MediaServerSubtitle: Codable, Hashable {
    var id: String
    var language: String?
    var title: String?
    /// Path on the server (or an absolute URL) of the sidecar file.
    var url: String?
    var index: Int?
    var codec: String?
}

/// One playable file of a title on a server.
struct MediaServerVersion: Codable, Hashable, Identifiable {
    /// Plex: the part key ("/library/parts/1/…/file.mkv"). Jellyfin/Emby: the media source id.
    var id: String
    var name: String?
    var filename: String?
    var container: String?
    var videoCodec: String?
    var audioCodec: String?
    /// "2160p", "1080p", …
    var resolution: String?
    var width: Int?
    var height: Int?
    var hdr: String?
    var dolbyVision: String?
    var atmos: Bool = false
    var channels: Int?
    var bitrateKbps: Int?
    var sizeBytes: Int64?
    var edition: String?
    var runtimeSeconds: Double?
    /// False when the server says the file cannot be served as is.
    var directPlayable: Bool = true
    var subtitles: [MediaServerSubtitle] = []

    /// "4K DV · HEVC · Atmos"
    var qualityLabel: String {
        var parts: [String] = []
        if let resolution { parts.append(resolution == "2160p" ? "4K" : resolution) }
        if dolbyVision != nil { parts.append("DV") } else if let hdr { parts.append(hdr.uppercased().contains("HDR10+") ? "HDR10+" : "HDR") }
        if let videoCodec { parts.append(videoCodec.uppercased()) }
        if atmos { parts.append("Atmos") }
        else if let audioCodec { parts.append(channels.map { "\(audioCodec.uppercased()) \(MediaServerVersion.layout($0))" } ?? audioCodec.uppercased()) }
        return parts.isEmpty ? (name ?? "Original") : parts.joined(separator: " · ")
    }

    /// "MKV · 58.2 GB · Extended"
    var detailLabel: String {
        var parts: [String] = []
        if let container { parts.append(container.uppercased()) }
        if let sizeBytes, sizeBytes > 0 { parts.append(ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)) }
        if let edition = edition?.nilIfEmpty { parts.append(edition) }
        return parts.joined(separator: " · ")
    }

    private static func layout(_ channels: Int) -> String {
        switch channels {
        case 1: return "1.0"
        case 2: return "2.0"
        case 6: return "5.1"
        case 8: return "7.1"
        default: return "\(channels)ch"
        }
    }
}

struct MediaServerProgress: Codable, Hashable {
    /// Seconds.
    var position: Double
    var duration: Double?
    var played: Bool
    var updatedAt: Date?

    var fraction: Double? { duration.flatMap { $0 > 0 ? min(1, position / $0) : nil } }
}

/// A movie, show, season or episode as a server lists it.
struct MediaServerEntry: Codable, Hashable, Identifiable {
    enum Kind: String, Codable { case movie, series, season, episode }

    /// The server's own id (Plex ratingKey, Jellyfin/Emby item id).
    var serverID: String
    var connectionID: String
    var libraryID: String?
    /// The show for a season or episode.
    var parentID: String?
    var kind: Kind
    var title: String
    /// Show title for seasons and episodes.
    var seriesTitle: String?
    var year: Int?
    var overview: String?
    var imdbID: String?
    var tmdbID: Int?
    var tvdbID: Int?
    var season: Int?
    var episode: Int?
    var poster: URL?
    var backdrop: URL?
    var thumbnail: URL?
    var rating: Double?
    var runtimeSeconds: Double?
    var versions: [MediaServerVersion] = []
    var progress: MediaServerProgress?
    var addedAt: Date?

    var id: String { "\(connectionID):\(serverID)" }

    /// The id prefix of titles a server could not identify: "mediaserver:<connection>:<item>".
    static let idPrefix = "mediaserver:"

    /// The title as the rest of the app knows it: IMDb id first, then "tmdb:<id>", else a server-scoped id.
    /// Seasons and episodes map to their show's title text but keep their own ids only when the server gave show ids.
    var mediaItem: MediaItem {
        let type: MediaType = kind == .movie ? .movie : .series
        let imdb = imdbID.flatMap { IntegrationIdentity.isIMDb($0) ? $0 : nil }
        let id = imdb ?? tmdbID.map { "tmdb:\($0)" } ?? "\(Self.idPrefix)\(connectionID):\(kind == .movie || kind == .series ? serverID : (parentID ?? serverID))"
        return MediaItem(id: id, type: type, title: kind == .movie || kind == .series ? title : (seriesTitle ?? title),
                         poster: poster, backdrop: backdrop, overview: overview, year: year, releaseInfo: year.map(String.init),
                         rating: rating, runtimeMinutes: runtimeSeconds.map { Int(($0 / 60).rounded()) },
                         imdbID: imdb, tmdbID: tmdbID)
    }

    /// The episode value for an episode entry, with a stream id built on the show's id.
    func episodeValue(show: MediaItem) -> Episode? {
        guard kind == .episode, let season, let episode else { return nil }
        return Episode(id: "\(show.id):\(season):\(episode)", title: title, season: season, number: episode, overview: overview,
                       thumbnail: thumbnail ?? poster, released: nil, runtimeMinutes: runtimeSeconds.map { Int(($0 / 60).rounded()) }, rating: rating)
    }
}

/// One page of a library listing.
struct MediaServerPage: Hashable {
    var entries: [MediaServerEntry]
    var total: Int
}

/// A file on a server that can play a given title or episode.
struct MediaServerCopy: Hashable, Identifiable {
    var connection: MediaServerConnection
    var entry: MediaServerEntry
    var version: MediaServerVersion

    var id: String { "\(entry.id):\(version.id)" }
    /// Whether the preferred quality plays this file untouched.
    var willDirectPlay: Bool { version.directPlayable && connection.directPlay && connection.preferredQuality.fits(version) }
    /// "4K DV · HEVC · Atmos"
    var title: String { version.qualityLabel }
    /// "Plex · Living Room · MKV · 58.2 GB"
    var detail: String {
        [connection.provider.displayName, connection.name, version.detailLabel.nilIfEmpty, willDirectPlay ? nil : "Transcode"]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

/// How a version will be played.
struct MediaServerPlayback: Hashable {
    var url: URL
    var headers: [String: String]
    var direct: Bool
    var versionID: String
    var subtitles: [SubtitleOffer]
    var quality: MediaServerQuality
    /// Transcode session to stop when playback ends.
    var sessionID: String?
}

enum MediaServerError: LocalizedError {
    case invalidAddress
    case unreachable(String)
    case status(Int)
    case unauthorized
    case noVersion
    case transcodingDisabled
    case linkExpired
    case missingConnection

    var errorDescription: String? {
        switch self {
        case .invalidAddress: return "That server address is not valid."
        case .unreachable(let host): return "Could not reach \(host)."
        case .status(let code): return "The media server answered \(code)."
        case .unauthorized: return "The server rejected the sign in."
        case .noVersion: return "No playable media version."
        case .transcodingDisabled: return "Transcoding is disabled for this server. Choose Original quality."
        case .linkExpired: return "The Plex code expired. Try again."
        case .missingConnection: return "That media server is no longer connected."
        }
    }
}

/// What every server client can do. Clients are value-like: they hold one connection and no other state.
protocol MediaServerClient: Sendable {
    var connection: MediaServerConnection { get }
    func libraries() async throws -> [MediaServerLibrary]
    func recentlyAdded(library: MediaServerLibrary?, limit: Int) async throws -> [MediaServerEntry]
    func continueWatching(limit: Int) async throws -> [MediaServerEntry]
    /// Movies or shows of a library, sorted by title.
    func items(in library: MediaServerLibrary, kind: MediaServerEntry.Kind, start: Int, limit: Int) async throws -> MediaServerPage
    func seasons(ofShow showID: String) async throws -> [MediaServerEntry]
    /// Episodes of a show; `season` nil returns every episode.
    func episodes(ofShow showID: String, season: Int?) async throws -> [MediaServerEntry]
    func search(_ query: String, limit: Int) async throws -> [MediaServerEntry]
    /// One entry with its versions and sidecar subtitles filled in.
    func detail(_ serverID: String) async throws -> MediaServerEntry?
    /// Movies or shows whose provider ids (or, failing that, title and year) match.
    func find(imdb: String?, tmdb: Int?, title: String, year: Int?, kind: MediaServerEntry.Kind) async throws -> [MediaServerEntry]
    func playback(entry: MediaServerEntry, versionID: String?, quality: MediaServerQuality, startAt: Double?) async throws -> MediaServerPlayback
    func reportProgress(entry: MediaServerEntry, position: Double, duration: Double?, paused: Bool, sessionID: String?) async throws
    func reportStopped(entry: MediaServerEntry, position: Double, duration: Double?, sessionID: String?) async throws
    func setWatched(entry: MediaServerEntry, watched: Bool) async throws
}

enum MediaServerTransport {
    /// Upstream `normalizeServerOrigin`: adds http:// when missing, drops credentials, query, fragment and trailing slashes.
    static func normalizeOrigin(_ value: String) throws -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasScheme = trimmed.range(of: #"^[a-zA-Z][a-zA-Z\d+.-]*://"#, options: .regularExpression) != nil
        guard !trimmed.isEmpty, var parts = URLComponents(string: hasScheme ? trimmed : "http://\(trimmed)"),
              let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = parts.host, !host.isEmpty else { throw MediaServerError.invalidAddress }
        parts.user = nil; parts.password = nil; parts.query = nil; parts.fragment = nil
        var path = parts.path
        while path.hasSuffix("/") { path.removeLast() }
        parts.path = path
        guard let out = parts.string else { throw MediaServerError.invalidAddress }
        return out
    }

    /// Addresses to try for what the user typed: both schemes, with the provider's default port when none was given.
    static func candidateOrigins(_ value: String, provider: MediaServerProvider) -> [String] {
        var trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard !trimmed.isEmpty else { return [] }
        let hasScheme = trimmed.range(of: #"^[a-zA-Z][a-zA-Z\d+.-]*://"#, options: .regularExpression) != nil
        guard let parsed = URLComponents(string: hasScheme ? trimmed : "http://\(trimmed)"), let first = parsed.scheme?.lowercased() else { return [] }
        let schemes = hasScheme ? [first, first == "http" ? "https" : "http"] : ["http", "https"]
        var out: [String] = []
        for scheme in schemes {
            var direct = parsed
            direct.scheme = scheme
            if let plain = direct.string.flatMap({ try? normalizeOrigin($0) }) { out.append(plain) }
            if parsed.port == nil {
                direct.port = provider.defaultPort
                if let withPort = direct.string.flatMap({ try? normalizeOrigin($0) }) { out.append(withPort) }
            }
        }
        var seen = Set<String>()
        return out.filter { seen.insert($0).inserted }
    }

    /// Resolves a server path against the connection origin, keeping a reverse-proxy prefix.
    static func url(_ origin: String, _ path: String) -> String {
        if path.hasPrefix("http://") || path.hasPrefix("https://") { return path }
        var relative = path
        while relative.hasPrefix("/") { relative.removeFirst() }
        return "\(origin)/\(relative)"
    }

    static func request(_ origin: String, _ path: String, method: String = "GET", headers: [String: String] = [:],
                        body: [String: Any]? = nil, timeout: TimeInterval = 20) async throws -> JSONValue {
        let answer: IntegrationResponse
        do {
            answer = try await IntegrationHTTP.request(url(origin, path), method: method, headers: headers, body: body, timeout: timeout)
        } catch {
            throw MediaServerError.unreachable(URL(string: origin)?.host ?? origin)
        }
        if answer.status == 401 || answer.status == 403 { throw MediaServerError.unauthorized }
        guard answer.isOK else { throw MediaServerError.status(answer.status) }
        return answer.json
    }

    /// Season and episode numbers named in a file name ("S01E05", "1x05"), used when the server has no index numbers.
    static func episodeHint(_ name: String) -> (season: Int, episode: Int)? {
        for pattern in [#"(?i)(?:^|[^a-z0-9])s(\d{1,3})[ ._-]*e(\d{1,4})"#, #"(?i)(?:^|[^a-z0-9])(\d{1,3})x(\d{1,4})(?!\d)"#] {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)),
                  let s = Range(match.range(at: 1), in: name), let e = Range(match.range(at: 2), in: name),
                  let season = Int(name[s]), let episode = Int(name[e]) else { continue }
            return (season, episode)
        }
        return nil
    }
}
