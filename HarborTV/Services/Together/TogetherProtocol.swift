import Foundation

// Same file as Harbor for iOS (Harbor/Core/Together/TogetherProtocol.swift); keep the two in step.
// Wire protocol of Harbor's watch-party relay, ported from the desktop app
// (src/lib/together/protocol.ts, timeline.ts, invite.ts and src-tauri/relay/worker.js).
// Messages are JSON objects tagged with `t`. They are read as dictionaries so that fields this
// client does not know (cursors, drawing, listen-together, future additions) never break decoding.

typealias TogetherJSON = [String: Any]

enum TogetherWire {
    /// `WT_PROTO`: sent with invites so guests know the host publishes a source descriptor.
    static let proto = 2
    static let roomAlphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
    static let roomLength = 6
    /// The only reactions the relay passes on.
    static let reactions = ["😂", "😮", "😍", "😢", "🔥", "👏", "💀", "👍"]
    static let requiredRelayVersion = 11
    /// Relay version that understands participant status and host grace periods.
    static let statusVersion = 12
    /// Relay version that relays reactions and each guest's distance from the host.
    static let socialVersion = 13
    static let publicRelay = "wss://pub.harborcommunity.site"
    /// Where the desktop app points its web invite links.
    static let webJoinBase = "https://harborcommunity.site"

    static func nowMs() -> Double { (Date().timeIntervalSince1970 * 1000).rounded() }

    static func generateRoomCode() -> String {
        var rng = SystemRandomNumberGenerator()
        return String((0..<roomLength).map { _ in roomAlphabet[Int.random(in: 0..<roomAlphabet.count, using: &rng)] })
    }

    static func normalizeRoomCode(_ input: String) -> String {
        String(input.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.prefix(roomLength))
    }

    /// The key a player and an invite share for "this title, this episode".
    static func playbackKey(_ mediaId: String, _ episode: TogetherEpisode?) -> String {
        "\(mediaId)|\(episode.map { String($0.season) } ?? "")|\(episode.map { String($0.episode) } ?? "")"
    }

    /// Computers and Google TV write "tmdb:movie:603" and only know a title by that; here it is "tmdb:603".
    /// Rooms use the computer's form.
    static func localId(_ id: String) -> String {
        id.replacingOccurrences(of: #"^tmdb:(?:movie|tv|series):(?=\d)"#, with: "tmdb:", options: .regularExpression)
    }

    static func roomId(_ id: String, series: Bool) -> String {
        id.replacingOccurrences(of: #"^tmdb:(?=\d+$)"#, with: series ? "tmdb:tv:" : "tmdb:movie:", options: .regularExpression)
    }

    static func double(_ value: Any?) -> Double? {
        guard let n = value as? NSNumber else { return nil }
        let d = n.doubleValue
        return d.isFinite ? d : nil
    }

    static func string(_ value: Any?) -> String? { value as? String }

    /// Whole numbers go out as integers, the way JavaScript prints them.
    static func number(_ value: Double) -> Any {
        value == value.rounded() && abs(value) < 9e15 ? Int(value) as Any : value as Any
    }
}

// MARK: - Models

struct TogetherParticipant: Identifiable, Equatable {
    var id: String
    var name: String
    var joinedAt: Double
    var ready: Bool
    var avatar: String?
    var color: String?
    /// Their connection dropped and the room is holding their place (relay v12+).
    var away: Bool

    init?(json: Any?) {
        guard let o = json as? TogetherJSON, let id = o["id"] as? String else { return nil }
        self.id = id
        name = (o["name"] as? String) ?? "Guest"
        joinedAt = TogetherWire.double(o["joinedAt"]) ?? 0
        ready = (o["ready"] as? Bool) ?? false
        avatar = o["avatar"] as? String
        color = o["color"] as? String
        away = (o["away"] as? Bool) ?? false
    }
}

struct TogetherEpisode: Equatable {
    var season: Int
    var episode: Int
    var name: String?
    /// Fields this client does not use (kitsu / imdb / tvdb mapping) are kept and sent back as-is.
    var extra: [String: String] = [:]
    var extraNumbers: [String: Double] = [:]

    init(season: Int, episode: Int, name: String? = nil) {
        self.season = season
        self.episode = episode
        self.name = name
    }

    init?(json: Any?) {
        guard let o = json as? TogetherJSON,
              let s = TogetherWire.double(o["season"]), let e = TogetherWire.double(o["episode"]) else { return nil }
        season = Int(s)
        episode = Int(e)
        name = o["name"] as? String
        for (key, value) in o where !["season", "episode", "name"].contains(key) {
            if let text = value as? String { extra[key] = text }
            else if let n = TogetherWire.double(value) { extraNumbers[key] = n }
        }
    }

    var json: TogetherJSON {
        var o: TogetherJSON = ["season": season, "episode": episode]
        if let name { o["name"] = name }
        for (k, v) in extra { o[k] = v }
        for (k, v) in extraNumbers { o[k] = TogetherWire.number(v) }
        return o
    }
}

/// A playback change someone made on purpose. `id` grows with each change from one host.
struct TogetherCause: Equatable {
    var by: String
    var action: String      // "play" | "pause" | "seek"
    var id: Double

    init(by: String, action: String, id: Double) {
        self.by = by
        self.action = action
        self.id = id
    }

    init?(json: Any?) {
        guard let o = json as? TogetherJSON, let by = o["by"] as? String, let action = o["action"] as? String,
              let id = TogetherWire.double(o["id"]) else { return nil }
        self.by = by
        self.action = action
        self.id = id
    }

    var json: TogetherJSON { ["by": by, "action": action, "id": TogetherWire.number(id)] }
}

/// `SyncState`: the shared timeline anchor the host publishes.
struct TogetherSyncState: Equatable {
    var mediaId: String?
    var mediaTitle: String?
    var episode: TogetherEpisode?
    var posterUrl: String?
    var positionSeconds: Double
    var playing: Bool
    var speed: Double?
    /// The host is waiting for data; the timeline is stopped. Absent on old hosts.
    var buffering: Bool?
    /// When the host read `positionSeconds` (relay ms on the wire, local ms in the app).
    var sampledAt: Double?
    /// Playback starts at this instant (relay ms on the wire, local ms in the app).
    var playAt: Double?
    var guestPick = false
    var waitOnDrop = false
    var hostOnly = false
    var hasSource = false
    var cause: TogetherCause?
    var updatedAt: Double
    var updatedBy: String
    var hostClientId: String?

    init(mediaId: String?, mediaTitle: String?, episode: TogetherEpisode?, posterUrl: String?,
         positionSeconds: Double, playing: Bool, updatedAt: Double, updatedBy: String) {
        self.mediaId = mediaId
        self.mediaTitle = mediaTitle
        self.episode = episode
        self.posterUrl = posterUrl
        self.positionSeconds = positionSeconds
        self.playing = playing
        self.updatedAt = updatedAt
        self.updatedBy = updatedBy
    }

    init?(json: Any?) {
        guard let o = json as? TogetherJSON,
              let position = TogetherWire.double(o["positionSeconds"]),
              let playing = o["playing"] as? Bool else { return nil }
        mediaId = (o["mediaId"] as? String).map(TogetherWire.localId)
        mediaTitle = o["mediaTitle"] as? String
        episode = TogetherEpisode(json: o["episode"])
        posterUrl = o["posterUrl"] as? String
        positionSeconds = position
        self.playing = playing
        speed = TogetherWire.double(o["speed"])
        buffering = o["buffering"] as? Bool
        sampledAt = TogetherWire.double(o["sampledAt"])
        playAt = TogetherWire.double(o["playAt"])
        guestPick = (o["guestPick"] as? Bool) == true
        waitOnDrop = (o["waitOnDrop"] as? Bool) == true
        hostOnly = (o["hostOnly"] as? Bool) == true
        hasSource = o["source"] is TogetherJSON
        cause = TogetherCause(json: o["cause"])
        updatedAt = TogetherWire.double(o["updatedAt"]) ?? 0
        updatedBy = (o["updatedBy"] as? String) ?? ""
        hostClientId = o["hostClientId"] as? String
    }

    var json: TogetherJSON {
        var o: TogetherJSON = [
            "mediaId": mediaId.map { TogetherWire.roomId($0, series: episode != nil) } ?? NSNull(),
            "mediaTitle": mediaTitle ?? NSNull(),
            "episode": episode?.json ?? NSNull(),
            "posterUrl": posterUrl ?? NSNull(),
            "positionSeconds": max(0, positionSeconds),
            "playing": playing,
            "updatedAt": TogetherWire.number(updatedAt),
            "updatedBy": updatedBy,
            "hostClientId": hostClientId ?? NSNull(),
        ]
        if let speed { o["speed"] = speed }
        if let buffering { o["buffering"] = buffering }
        if let sampledAt { o["sampledAt"] = TogetherWire.number(sampledAt) }
        if let playAt { o["playAt"] = TogetherWire.number(playAt) }
        if let cause { o["cause"] = cause.json }
        return o
    }
}

/// `RoomCommand`: what a guest asks the host to do.
enum TogetherCommand: Equatable {
    case play
    case pause
    case seek(position: Double, seq: Double?, at: Double?)

    init?(json: Any?) {
        guard let o = json as? TogetherJSON, let action = o["action"] as? String else { return nil }
        switch action {
        case "play": self = .play
        case "pause": self = .pause
        case "seek":
            guard let p = TogetherWire.double(o["positionSeconds"]) else { return nil }
            self = .seek(position: p, seq: TogetherWire.double(o["seq"]), at: TogetherWire.double(o["at"]))
        default: return nil
        }
    }

    var json: TogetherJSON {
        switch self {
        case .play: return ["action": "play"]
        case .pause: return ["action": "pause"]
        case .seek(let position, let seq, let at):
            var o: TogetherJSON = ["action": "seek", "positionSeconds": max(0, position)]
            if let seq { o["seq"] = TogetherWire.number(seq) }
            if let at { o["at"] = TogetherWire.number(at) }
            return o
        }
    }
}

/// `PlayInvite`: "I am starting this, come along".
struct TogetherPlayInvite: Equatable {
    var mediaId: String
    var mediaType: String       // "movie" | "series"
    var mediaTitle: String
    var releaseInfo: String?
    var posterUrl: String?
    var backgroundUrl: String?
    var logoUrl: String?
    var episode: TogetherEpisode?
    var proto: Int?
    var guestPick = false

    init(mediaId: String, mediaType: String, mediaTitle: String, posterUrl: String? = nil,
         backgroundUrl: String? = nil, episode: TogetherEpisode? = nil) {
        self.mediaId = mediaId
        self.mediaType = mediaType
        self.mediaTitle = mediaTitle
        self.posterUrl = posterUrl
        self.backgroundUrl = backgroundUrl
        self.episode = episode
    }

    init?(json: Any?) {
        guard let o = json as? TogetherJSON, let id = o["mediaId"] as? String, !id.isEmpty else { return nil }
        mediaId = TogetherWire.localId(id)
        episode = TogetherEpisode(json: o["episode"])
        mediaType = (o["mediaType"] as? String) ?? (episode == nil ? "movie" : "series")
        mediaTitle = (o["mediaTitle"] as? String) ?? "Watch Together"
        releaseInfo = o["releaseInfo"] as? String
        posterUrl = o["posterUrl"] as? String
        backgroundUrl = o["backgroundUrl"] as? String
        logoUrl = o["logoUrl"] as? String
        proto = TogetherWire.double(o["proto"]).map { Int($0) }
        guestPick = (o["guestPick"] as? Bool) == true
    }

    var json: TogetherJSON {
        var o: TogetherJSON = ["mediaId": TogetherWire.roomId(mediaId, series: mediaType == "series"), "mediaType": mediaType, "mediaTitle": String(mediaTitle.prefix(300))]
        if let releaseInfo { o["releaseInfo"] = releaseInfo }
        if let posterUrl, posterUrl.count <= 2000 { o["posterUrl"] = posterUrl }
        if let backgroundUrl, backgroundUrl.count <= 2000 { o["backgroundUrl"] = backgroundUrl }
        if let logoUrl, logoUrl.count <= 2000 { o["logoUrl"] = logoUrl }
        if let episode { o["episode"] = episode.json }
        if let proto { o["proto"] = proto }
        if guestPick { o["guestPick"] = true }
        return o
    }

    var key: String { TogetherWire.playbackKey(mediaId, episode) }
}

/// `SummonTarget`: "come look at this" (a title, an app section or an addon).
struct TogetherSummonTarget: Equatable {
    var mediaId: String?
    var mediaType: String?
    var mediaTitle: String?
    var posterUrl: String?
    var backgroundUrl: String?
    var releaseInfo: String?
    var view: String?           // "home" | "discover" | "anime" | "queue" | "addons"
    var addonId: String?
    var label: String?

    init(mediaId: String, mediaType: String, mediaTitle: String, posterUrl: String? = nil, backgroundUrl: String? = nil) {
        self.mediaId = mediaId
        self.mediaType = mediaType
        self.mediaTitle = mediaTitle
        self.posterUrl = posterUrl
        self.backgroundUrl = backgroundUrl
    }

    init?(json: Any?) {
        guard let o = json as? TogetherJSON else { return nil }
        mediaId = (o["mediaId"] as? String).map(TogetherWire.localId)
        mediaType = o["mediaType"] as? String
        mediaTitle = o["mediaTitle"] as? String
        posterUrl = o["posterUrl"] as? String
        backgroundUrl = o["backgroundUrl"] as? String
        releaseInfo = o["releaseInfo"] as? String
        view = o["view"] as? String
        addonId = o["addonId"] as? String
        label = o["label"] as? String
    }

    var json: TogetherJSON {
        var o: TogetherJSON = [:]
        if let mediaId { o["mediaId"] = TogetherWire.roomId(mediaId, series: mediaType == "series") }
        if let mediaType { o["mediaType"] = mediaType }
        if let mediaTitle { o["mediaTitle"] = mediaTitle }
        if let posterUrl { o["posterUrl"] = posterUrl }
        if let backgroundUrl { o["backgroundUrl"] = backgroundUrl }
        if let releaseInfo { o["releaseInfo"] = releaseInfo }
        if let view { o["view"] = view }
        if let addonId { o["addonId"] = addonId }
        if let label { o["label"] = label }
        return o
    }
}

// MARK: - Invite links

/// A relay + room pair, as carried by `harbor://together?harbor-relay=…&harbor-room=…` and by the
/// web invite link `https://harborcommunity.site/?harbor-relay=…&harbor-room=…`.
struct TogetherInviteLink: Equatable {
    var relayURL: String
    var room: String

    /// Reads a `harbor://together` deep link or a web invite link. Mirrors `parseInviteParams`.
    static func parse(_ text: String) -> TogetherInviteLink? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let comps = URLComponents(string: trimmed), let scheme = comps.scheme?.lowercased() else { return nil }
        if scheme == "harbor" {
            guard comps.host == "together", comps.path.isEmpty || comps.path == "/",
                  comps.user == nil, comps.password == nil, comps.port == nil, comps.fragment == nil else { return nil }
        } else if scheme != "https" && scheme != "http" {
            return nil
        }
        let items = comps.queryItems ?? []
        let relays = items.filter { $0.name == "harbor-relay" }
        let rooms = items.filter { $0.name == "harbor-room" }
        // Listen-together invites carry a session id and a different room format; not supported here.
        guard relays.count == 1, rooms.count == 1, !items.contains(where: { $0.name == "harbor-session" }) else { return nil }
        let relay = migratePublicRelay((relays[0].value ?? "").trimmingCharacters(in: .whitespaces))
        let room = (rooms[0].value ?? "").trimmingCharacters(in: .whitespaces).uppercased()
        guard room.count == TogetherWire.roomLength, room == TogetherWire.normalizeRoomCode(room),
              let relayComps = URLComponents(string: relay), let relayScheme = relayComps.scheme?.lowercased(),
              ["ws", "wss"].contains(relayScheme), !(relayComps.host ?? "").isEmpty,
              relayComps.user == nil, relayComps.password == nil, relayComps.fragment == nil else { return nil }
        return TogetherInviteLink(relayURL: relay, room: room)
    }

    static func migratePublicRelay(_ url: String) -> String {
        let bare = url.trimmingCharacters(in: .whitespaces).lowercased()
            .replacingOccurrences(of: #"^(wss?|https?)://"#, with: "", options: .regularExpression)
        return bare == "pub.harbor.site" || bare == "pub.harbor.site/" ? TogetherWire.publicRelay : url
    }

    private var query: String {
        var comps = URLComponents()
        comps.queryItems = [URLQueryItem(name: "harbor-relay", value: relayURL),
                            URLQueryItem(name: "harbor-room", value: room.uppercased())]
        // URLSearchParams escapes ":" and "/" in values; URLComponents leaves them, so do it by hand.
        return (comps.percentEncodedQuery ?? "")
            .replacingOccurrences(of: ":", with: "%3A").replacingOccurrences(of: "/", with: "%2F")
    }

    /// The link desktop Harbor shares (`buildInviteUrl`); it opens the web join page.
    var webURL: String { "\(TogetherWire.webJoinBase)/?\(query)" }
    /// Opens the app directly on a device that has Harbor installed.
    var deepLink: String { "harbor://together?\(query)" }
}

enum TogetherRelayURL {
    /// `wss://host[/path]` for whatever the user typed (https://, bare host, trailing slashes).
    static func socketBase(_ raw: String) -> String {
        var base = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        base = base.replacingOccurrences(of: #"^https://"#, with: "wss://", options: [.regularExpression, .caseInsensitive])
        base = base.replacingOccurrences(of: #"^http://"#, with: "ws://", options: [.regularExpression, .caseInsensitive])
        base = base.replacingOccurrences(of: #"/+$"#, with: "", options: .regularExpression)
        if base.range(of: #"^wss?://"#, options: [.regularExpression, .caseInsensitive]) == nil { base = "wss://" + base }
        return base
    }

    static func httpBase(_ raw: String) -> String {
        socketBase(raw)
            .replacingOccurrences(of: #"^wss://"#, with: "https://", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"^ws://"#, with: "http://", options: [.regularExpression, .caseInsensitive])
    }

    static func roomEndpoint(_ raw: String, room: String) -> URL? {
        guard var comps = URLComponents(string: socketBase(raw)), !(comps.host ?? "").isEmpty else { return nil }
        comps.path = comps.path.replacingOccurrences(of: #"/+$"#, with: "", options: .regularExpression) + "/r/" + room
        return comps.url
    }

    static func isPublic(_ raw: String) -> Bool {
        URLComponents(string: socketBase(raw))?.host?.lowercased() == "pub.harborcommunity.site"
    }

    static func host(_ raw: String) -> String { URLComponents(string: socketBase(raw))?.host ?? raw }
}

// MARK: - Shared timeline (timeline.ts)

/// "At local time `startedAt` the video was at `positionSeconds`, moving at `rate` while `playing`".
/// Every viewer derives the expected position from the same anchor. Times are local epoch ms.
struct TogetherAnchor: Equatable {
    var positionSeconds: Double
    var startedAt: Double
    var rate: Double
    var playing: Bool
    var buffering = false
}

enum TogetherTimeline {
    /// Never extrapolate further than this from one anchor.
    static let maxAgeS = 30.0
    /// Gap at which a viewer starts nudging its speed.
    static let nudgeStartS = 0.15
    /// Gap at which an active nudge stops; lower than the start to avoid flapping.
    static let nudgeStopS = 0.04
    /// Largest speed change used for nudging (5%).
    static let nudgeMaxFactor = 0.05
    /// Beyond this gap a viewer jumps instead of nudging.
    static let seekGapS = 3.0
    /// A host whose playing position stays this still for this long is stalled.
    static let stallMinMs = 900.0
    static let stallMaxMoveS = 0.25
    /// A host position this far from its published anchor counts as a seek.
    static let anchorJumpS = 0.5
    /// Seeks land a little late; aim this far ahead of the timeline.
    static let playLookaheadS = 0.4

    static func safeRate(_ rate: Double?) -> Double {
        guard let rate, rate.isFinite, rate > 0 else { return 1 }
        return rate
    }

    /// `playAt` delays the start, `sampledAt` beats the relay's receive time, and a buffering host is stopped.
    static func anchor(from state: TogetherSyncState, stalled: Bool = false) -> TogetherAnchor {
        let sampled = state.sampledAt ?? state.updatedAt
        return TogetherAnchor(positionSeconds: state.positionSeconds,
                              startedAt: max(sampled, state.playAt ?? 0),
                              rate: safeRate(state.speed),
                              playing: state.playing && state.buffering != true && !stalled)
    }

    /// Where the shared timeline says the video is at `now`.
    static func expectedPosition(_ anchor: TogetherAnchor, now: Double, duration: Double = 0) -> Double {
        let age = min(maxAgeS, max(0, (now - anchor.startedAt) / 1000))
        let pos = anchor.positionSeconds + (anchor.playing ? age * anchor.rate : 0)
        return duration > 0 ? min(pos, max(0, duration - 0.25)) : pos
    }

    /// Where to seek so playback lands on the timeline once the seek has taken effect.
    static func seekTarget(_ anchor: TogetherAnchor, now: Double, duration: Double) -> Double {
        let target = expectedPosition(anchor, now: now) + (anchor.playing ? playLookaheadS * anchor.rate : 0)
        return duration > 0 ? min(target, max(0, duration - 0.25)) : target
    }

    enum Correction: Equatable { case none, nudge(Double), seek }

    /// How a following viewer closes `gap` (expected minus actual; positive means it is behind).
    static func correction(gap: Double, nudging: Bool) -> Correction {
        let size = abs(gap)
        if size >= seekGapS { return .seek }
        if size < (nudging ? nudgeStopS : nudgeStartS) { return .none }
        // Close half the gap per second of playback, capped at 5% speed change.
        return .nudge(1 + max(-nudgeMaxFactor, min(nudgeMaxFactor, gap * 0.5)))
    }

    enum Change { case none, state, position }

    /// Compares the host's live playback with the anchor it last published.
    static func change(last: TogetherAnchor?, current: TogetherAnchor, now: Double) -> Change {
        guard let last else { return .state }
        if last.playing != current.playing || last.buffering != current.buffering { return .state }
        if abs(last.rate - current.rate) > 0.001 { return .state }
        return abs(current.positionSeconds - expectedPosition(last, now: now)) > anchorJumpS ? .position : .none
    }

    /// What a guest tells the room about its distance from the host: 0 when in sync, else half seconds.
    static func reportedOffset(_ offset: Double) -> Double {
        guard offset.isFinite, abs(offset) >= 1 else { return 0 }
        return (offset * 2).rounded() / 2
    }
}
