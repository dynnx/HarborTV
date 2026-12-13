import Foundation

/// Timestamps in the datastore are ISO 8601 with milliseconds; older records carry epoch milliseconds.
enum StremioDate {
    private static let fraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let plain = ISO8601DateFormatter()

    static func string(_ date: Date = Date()) -> String { fraction.string(from: date) }

    static func parse(_ text: String?) -> Date? {
        guard let text, !text.isEmpty else { return nil }
        if let ms = Double(text) { return ms > 0 ? Date(timeIntervalSince1970: ms / 1000) : nil }
        return fraction.date(from: text) ?? plain.date(from: text)
    }
}

/// `state` of a libraryItem. Times are milliseconds, as Stremio stores them.
struct StremioLibraryState: Codable, Hashable {
    var lastWatched: String?
    var timeWatched: Int64 = 0
    var timeOffset: Int64 = 0
    var overallTimeWatched: Int64 = 0
    var timesWatched: Int = 0
    var flaggedWatched: Int = 0
    var duration: Int64 = 0
    var videoID: String?
    /// The watched bitfield: "<anchor video id>:<anchor length>:<base64 zlib bits>".
    var watched: String?
    var lastVidReleased: String?
    var noNotif: Bool = false

    enum CodingKeys: String, CodingKey {
        case lastWatched, timeWatched, timeOffset, overallTimeWatched, timesWatched, flaggedWatched, duration
        case videoID = "video_id", watched, lastVidReleased, noNotif
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func number(_ key: CodingKeys) -> Double { (try? c.decode(Double.self, forKey: key)) ?? 0 }
        func text(_ key: CodingKeys) -> String? { (try? c.decode(String.self, forKey: key))?.nilIfEmpty }
        lastWatched = text(.lastWatched)
        timeWatched = Int64(max(0, number(.timeWatched)))
        timeOffset = Int64(max(0, number(.timeOffset)))
        overallTimeWatched = Int64(max(0, number(.overallTimeWatched)))
        timesWatched = Int(max(0, number(.timesWatched)))
        flaggedWatched = Int(max(0, number(.flaggedWatched)))
        duration = Int64(max(0, number(.duration)))
        videoID = text(.videoID)
        watched = text(.watched)
        lastVidReleased = text(.lastVidReleased)
        noNotif = (try? c.decode(Bool.self, forKey: .noNotif)) ?? false
    }

    /// Stremio's own clients write every field, nulls included; do the same so records stay interchangeable.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(lastWatched, forKey: .lastWatched)
        try c.encode(timeWatched, forKey: .timeWatched)
        try c.encode(timeOffset, forKey: .timeOffset)
        try c.encode(overallTimeWatched, forKey: .overallTimeWatched)
        try c.encode(timesWatched, forKey: .timesWatched)
        try c.encode(flaggedWatched, forKey: .flaggedWatched)
        try c.encode(duration, forKey: .duration)
        try c.encode(videoID, forKey: .videoID)
        try c.encode(watched, forKey: .watched)
        try c.encode(lastVidReleased, forKey: .lastVidReleased)
        try c.encode(noNotif, forKey: .noNotif)
    }

    var lastWatchedDate: Date? { StremioDate.parse(lastWatched) }
    /// 0…1, or nil without a known duration.
    var ratio: Double? { duration > 0 ? Double(timeOffset) / Double(duration) : nil }
}

/// One record of the `libraryItem` datastore collection.
/// `removed` false = bookmarked; `removed` + `temp` = not bookmarked but kept for its watch state; `removed` without `temp` = deleted.
struct StremioLibraryItem: Codable, Hashable, Identifiable {
    var id: String
    var type: String
    var name: String
    var poster: String?
    var posterShape: String = "poster"
    var background: String?
    var removed: Bool = false
    var temp: Bool = false
    var ctime: String?
    var mtime: String
    var state = StremioLibraryState()
    var behaviorHints: JSONValue?

    enum CodingKeys: String, CodingKey {
        case id = "_id", type, name, poster, posterShape, background, removed, temp
        case ctime = "_ctime", mtime = "_mtime", state, behaviorHints
    }

    init(id: String, type: String, name: String, poster: String? = nil, background: String? = nil,
         removed: Bool = false, temp: Bool = false, now: String = StremioDate.string()) {
        self.id = id; self.type = type; self.name = name; self.poster = poster; self.background = background
        self.removed = removed; self.temp = temp; ctime = now; mtime = now
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func stamp(_ key: CodingKeys) -> String? {
            if let text = try? c.decode(String.self, forKey: key) { return text.nilIfEmpty }
            if let ms = try? c.decode(Double.self, forKey: key) { return StremioDate.string(Date(timeIntervalSince1970: ms / 1000)) }
            return nil
        }
        id = try c.decode(String.self, forKey: .id)
        type = (try? c.decode(String.self, forKey: .type)) ?? "movie"
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        poster = (try? c.decode(String.self, forKey: .poster))?.nilIfEmpty
        let shape = try? c.decode(String.self, forKey: .posterShape)
        posterShape = shape == "square" || shape == "landscape" ? shape! : "poster"
        background = (try? c.decode(String.self, forKey: .background))?.nilIfEmpty
        removed = (try? c.decode(Bool.self, forKey: .removed)) ?? false
        temp = (try? c.decode(Bool.self, forKey: .temp)) ?? false
        ctime = stamp(.ctime)
        mtime = stamp(.mtime) ?? ctime ?? StremioDate.string(Date(timeIntervalSince1970: 0))
        state = (try? c.decode(StremioLibraryState.self, forKey: .state)) ?? StremioLibraryState()
        behaviorHints = try? c.decodeIfPresent(JSONValue.self, forKey: .behaviorHints)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(type, forKey: .type)
        try c.encode(name, forKey: .name)
        try c.encode(poster, forKey: .poster)
        try c.encode(posterShape, forKey: .posterShape)
        try c.encodeIfPresent(background, forKey: .background)
        try c.encode(removed, forKey: .removed)
        try c.encode(temp, forKey: .temp)
        try c.encode(ctime, forKey: .ctime)
        try c.encode(mtime, forKey: .mtime)
        try c.encode(state, forKey: .state)
        let hints = behaviorHints?.object ?? [:]
        try c.encode(JSONValue.object([
            "defaultVideoId": hints["defaultVideoId"] ?? .null,
            "featuredVideoId": hints["featuredVideoId"] ?? .null,
            "hasScheduledVideos": hints["hasScheduledVideos"] ?? .bool(false),
        ].merging(hints) { fixed, _ in fixed }), forKey: .behaviorHints)
    }

    var modified: Date? { StremioDate.parse(mtime) }
    var created: Date? { StremioDate.parse(ctime) }
    var isBookmarked: Bool { !removed && !temp }
    var isDeleted: Bool { removed && !temp }
    var isSeries: Bool { type == "series" }
    var isAnimeID: Bool { StremioLibraryIDs.isAnime(id) }

    /// Stremio's rule for a watched movie.
    var isWatchedTitle: Bool { state.flaggedWatched > 0 || state.timesWatched > 0 }

    /// Season and episode of the saved video: "tt…:S:E", or an entry-relative anime id "kitsu:1:5" (season 1).
    var episodeCoordinates: (season: Int, episode: Int)? {
        guard let video = state.videoID else { return nil }
        if video.range(of: #"^(kitsu|mal|anilist|anidb):\d+:\d+$"#, options: .regularExpression) != nil {
            guard let number = video.split(separator: ":").last.flatMap({ Int($0) }), number > 0 else { return nil }
            return (1, number)
        }
        let parts = video.split(separator: ":")
        guard parts.count >= 3, let season = Int(parts[parts.count - 2]), let episode = Int(parts[parts.count - 1]),
              season >= 0, episode >= 0 else { return nil }
        return (season, episode)
    }

    var mediaItem: MediaItem {
        var mediaType = MediaType(stremio: type)
        if isAnimeID, mediaType == .series { mediaType = .anime }
        return MediaItem(id: id, type: mediaType, title: name,
                         poster: poster.flatMap { URL(string: $0) }, backdrop: background.flatMap { URL(string: $0) })
    }
}

/// Which ids may live in the Stremio cloud library and how a title maps to its record.
enum StremioLibraryIDs {
    static func isAnime(_ id: String) -> Bool {
        id.hasPrefix("kitsu:") || id.hasPrefix("mal:") || id.hasPrefix("anilist:") || id.hasPrefix("anidb:")
    }

    /// Upstream never writes anime-scheme or addon-private ids to the account; those records stay on the device.
    static func isCloudEligible(_ id: String) -> Bool {
        id.range(of: #"^tt\d"#, options: .regularExpression) != nil || id.hasPrefix("tmdb:")
    }

    /// The record id for a title: its IMDb id when there is one, except anime ids, which keep their own scheme.
    static func recordID(for item: MediaItem) -> String {
        if item.id.hasPrefix("tt") || isAnime(item.id) { return item.id }
        if let imdb = item.imdbID, imdb.hasPrefix("tt") { return imdb }
        return item.id
    }

    /// The `video_id` an episode is saved under. The episode's own id is used when it belongs to the record's id scheme.
    static func videoID(recordID: String, episode: Episode?) -> String {
        guard let episode else { return recordID }
        if episode.id.split(separator: ":").first == recordID.split(separator: ":").first { return episode.id }
        return "\(recordID):\(episode.season):\(episode.number)"
    }

    static func libraryType(for type: MediaType) -> String {
        type.isEpisodic || type == .tv || type == .channel ? "series" : "movie"
    }
}
