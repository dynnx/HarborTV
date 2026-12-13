import Foundation

/// One recording. `connectorID` says who listed it ("catalog", "soundcloud", "subsonic", "jellyfin");
/// catalog tracks carry no audio and are matched to a playable source when played.
struct MusicTrack: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var title: String
    var artist: String
    var album: String?
    var artwork: String = ""
    var durationSeconds: Int = 0
    var connectorID: String
    var sourceID: String?
    var explicit: Bool?
    var version: String?

    var artworkURL: URL? { MusicText.url(artwork) }
    var durationLabel: String { MusicText.duration(durationSeconds) }
    /// Identity of the upload at its source, used to dedupe candidates.
    var sourceKey: String { "\(connectorID):\(sourceID ?? id)" }
    /// "title|lead artist", normalised: the same song from two sources shares it.
    var songKey: String {
        let lead = MusicText.creditParts(artist).first ?? artist
        let title = MusicText.normalized(self.title)
        let name = MusicText.normalized(lead)
        return "\(title.isEmpty ? self.title.lowercased() : title)|\(name.isEmpty ? lead.lowercased() : name)"
    }
}

struct MusicAlbum: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var connectorID: String
    var title: String
    var artist: String
    var artwork: String = ""
    var year: Int?
    var trackCount: Int?
    var explicit: Bool?

    var artworkURL: URL? { MusicText.url(artwork) }
}

struct MusicArtist: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var connectorID: String
    var name: String
    var artwork: String?
    var subtitle: String?

    var artworkURL: URL? { artwork.flatMap(MusicText.url) }
}

/// A playlist published by a source (Deezer, SoundCloud, a music server). User-made playlists are `MusicUserPlaylist`.
struct MusicPlaylist: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var connectorID: String
    var name: String
    var artwork: [String] = []
    var trackCount: Int?
    var subtitle: String?

    var artworkURL: URL? { artwork.first.flatMap(MusicText.url) }
}

/// A playlist the viewer built on this Apple TV.
struct MusicUserPlaylist: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var name: String
    var createdAt: Date
    var updatedAt: Date
    var tracks: [MusicTrack] = []
}

enum MusicShelfItem: Hashable, Identifiable, Sendable {
    case track(MusicTrack)
    case album(MusicAlbum)
    case artist(MusicArtist)
    case playlist(MusicPlaylist)

    var id: String {
        switch self {
        case .track(let t): return "t:\(t.connectorID):\(t.id)"
        case .album(let a): return "a:\(a.connectorID):\(a.id)"
        case .artist(let a): return "r:\(a.connectorID):\(a.id)"
        case .playlist(let p): return "p:\(p.connectorID):\(p.id)"
        }
    }
}

/// A titled rail on the Music home or an artist page.
struct MusicShelf: Hashable, Identifiable, Sendable {
    enum Layout: Sendable { case covers, circles, tracks }
    var id: String
    var title: String
    var subtitle: String?
    var layout: Layout
    /// Connector id that produced the row.
    var source: String
    var items: [MusicShelfItem]

    var tracks: [MusicTrack] { items.compactMap { if case .track(let t) = $0 { return t } else { return nil } } }
}

struct MusicSearchResults: Sendable {
    var tracks: [MusicTrack] = []
    var albums: [MusicAlbum] = []
    var artists: [MusicArtist] = []
    var playlists: [MusicPlaylist] = []

    var isEmpty: Bool { tracks.isEmpty && albums.isEmpty && artists.isEmpty && playlists.isEmpty }
}

/// A resolved, playable audio address.
struct MusicStream: Sendable {
    var url: URL
    var mimeType: String
    var headers: [String: String] = [:]
    /// The upload that supplies the audio (differs from the requested track when a catalog entry was matched).
    var track: MusicTrack
}

struct MusicLyricLine: Hashable, Sendable {
    /// Seconds from the start; 0 for unsynced text.
    var at: Double
    var text: String
}

struct MusicLyrics: Sendable {
    var lines: [MusicLyricLine]
    var synced: Bool

    /// Index of the line being sung at `seconds`, or nil before the first line or for unsynced lyrics.
    func index(at seconds: Double) -> Int? {
        guard synced, !lines.isEmpty else { return nil }
        var low = 0, high = lines.count - 1, found: Int?
        while low <= high {
            let mid = (low + high) / 2
            if lines[mid].at <= seconds { found = mid; low = mid + 1 } else { high = mid - 1 }
        }
        return found
    }
}

enum MusicFailure: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let m) = self { return m } else { return nil } }
}

/// Text helpers shared by the music sources (the counterparts of search-normalize / matching `normalized`).
enum MusicText {
    static func url(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        return URL(string: trimmed)
    }

    static func duration(_ seconds: Int) -> String {
        guard seconds > 0 else { return "" }
        if seconds >= 3600 { return String(format: "%d:%02d:%02d", seconds / 3600, (seconds % 3600) / 60, seconds % 60) }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    private static let noise: Set<String> = ["official", "video", "audio", "lyrics", "remastered", "remaster"]

    /// Lowercased alphanumeric tokens with upload chrome ("official", "audio" …) removed.
    static func normalized(_ input: String) -> String {
        let mapped = String(input.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " })
        return mapped.lowercased().split(separator: " ").map(String.init).filter { !noise.contains($0) }.joined(separator: " ")
    }

    /// The individual artists of a credit such as "A, B & C feat. D".
    static func creditParts(_ credit: String) -> [String] {
        var parts = [credit]
        for separator in [",", " & ", " feat. ", " ft. ", " featuring ", " x ", ";"] {
            parts = parts.flatMap { $0.components(separatedBy: separator) }
        }
        return parts.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    static func year(_ value: String?) -> Int? {
        guard let head = value?.trimmingCharacters(in: .whitespaces).prefix(4), head.count == 4, let year = Int(head),
              (1000...3000).contains(year) else { return nil }
        return year
    }

    static func query(_ pairs: [(String, String)]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return pairs.map { "\($0.0)=\($0.1.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0.1)" }.joined(separator: "&")
    }
}

/// Runs `work` but gives up after `seconds` (provider budgets from the desktop connectors).
func musicWithTimeout<T: Sendable>(_ seconds: Double, _ what: String, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await work() }
        group.addTask {
            try await Task.sleep(for: .seconds(seconds))
            throw MusicFailure.message("\(what) timed out")
        }
        defer { group.cancelAll() }
        guard let first = try await group.next() else { throw MusicFailure.message("\(what) timed out") }
        return first
    }
}

/// Spaces calls to a rate-limited API (MusicBrainz and ListenBrainz ask for one request a second).
actor MusicPacer {
    private let interval: Double
    private var next = Date.distantPast
    init(interval: Double) { self.interval = interval }

    func wait() async {
        let now = Date()
        let slot = max(now, next)
        next = slot.addingTimeInterval(interval)
        let delay = slot.timeIntervalSince(now)
        if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
    }
}
