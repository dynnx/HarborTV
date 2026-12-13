import Foundation

// MARK: - Channel

/// One playlist entry. Kept compact because playlists routinely carry 100k+ of these:
/// `group` strings are shared between channels of the same group and `attrs` only holds
/// the attributes something downstream reads (see `M3UParser.keptAttributes`).
struct IPTVChannel: Hashable, Identifiable, Sendable {
    /// "<playlistID>::<tvg-id | name>::<index>" for M3U entries, "<playlistID>::xt::<stream_id>" for Xtream live streams.
    var id: String
    var tvgID: String?
    var name: String
    var logo: String?
    var group: String?
    var url: String
    /// A `catchup-source` template (URL or query suffix), when the playlist declared one.
    var catchupSource: String?
    /// Seconds from #EXTINF, when positive (VOD entries).
    var duration: Int?
    var attrs: [String: String] = [:]

    static let uncategorized = "Uncategorized"

    var playlistID: String { IPTVChannel.playlistID(of: id) }
    var groupName: String { group ?? IPTVChannel.uncategorized }
    var logoURL: URL? { logo.flatMap { URL(string: $0) } }
    /// The number the playlist assigned (`tvg-chno`), if any.
    var declaredNumber: String? { attrs["tvg-chno"] ?? attrs["channel-number"] ?? attrs["chno"] }
    /// Xtream stream id for channels that came from player_api.php.
    var xtreamStreamID: String? {
        guard let range = id.range(of: "::xt::", options: .backwards) else { return nil }
        let tail = id[range.upperBound...]
        return !tail.isEmpty && tail.allSatisfy(\.isNumber) ? String(tail) : nil
    }
    /// Request headers the playlist asked for (#EXTVLCOPT, pipe suffix).
    var headers: [String: String] {
        var out: [String: String] = [:]
        if let ua = attrs["vlcopt-user-agent"] ?? attrs["http-user-agent"] { out["User-Agent"] = ua }
        if let ref = attrs["vlcopt-referrer"] ?? attrs["http-referrer"] { out["Referer"] = ref }
        if let cookie = attrs["vlcopt-cookie"] { out["Cookie"] = cookie }
        return out
    }

    static func playlistID(of channelID: String) -> String {
        guard let range = channelID.range(of: "::") else { return channelID }
        return String(channelID[..<range.lowerBound])
    }
}

// MARK: - Playlist definition

/// A playlist as the user configured it. Small; the parsed channels live in `DiskCache.data`.
struct IPTVPlaylist: Codable, Hashable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable {
        case m3u, xtream
        /// A guide-only source: its XMLTV is offered to every other playlist.
        case epg
    }
    struct XtreamLogin: Codable, Hashable, Sendable {
        var server: String
        var username: String
        var password: String
    }

    var id: String
    var name: String
    var kind: Kind = .m3u
    /// M3U address; for Xtream the equivalent get.php address (kept for parity with upstream exports).
    var url: String = ""
    var epgURL: String?
    var xtream: XtreamLogin?
    /// User-Agent override for playlist and guide downloads, and the default for its streams.
    var userAgent: String?
    var enabled: Bool = true
    var lastRefresh: Date?
    /// Set once an M3U download has looked for a guide address in the #EXTM3U header.
    var epgHeaderChecked: Bool = false

    static func newID() -> String {
        "pl-\(Int(Date().timeIntervalSince1970 * 1000))-\(Int.random(in: 0..<1000))"
    }

    /// An M3U playlist.
    static func m3u(name: String, url: String, epgURL: String? = nil, userAgent: String? = nil) -> IPTVPlaylist {
        IPTVPlaylist(id: newID(), name: name, kind: .m3u, url: url.trimmingCharacters(in: .whitespacesAndNewlines),
                     epgURL: epgURL?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty, userAgent: userAgent?.nilIfEmpty)
    }

    /// An Xtream Codes account. The M3U and XMLTV addresses are derived the way upstream derives them.
    static func xtream(name: String, server: String, username: String, password: String, userAgent: String? = nil) -> IPTVPlaylist {
        var playlist = IPTVPlaylist(id: newID(), name: name, kind: .xtream, userAgent: userAgent?.nilIfEmpty)
        playlist.setXtream(server: server, username: username, password: password)
        return playlist
    }

    /// A guide-only XMLTV source.
    static func epgOnly(name: String, epgURL: String) -> IPTVPlaylist {
        IPTVPlaylist(id: newID(), name: name, kind: .epg, epgURL: epgURL.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    mutating func setXtream(server: String, username: String, password: String) {
        var base = server.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        let u = IPTVText.encodeURIComponent(username), p = IPTVText.encodeURIComponent(password)
        kind = .xtream
        url = "\(base)/get.php?username=\(u)&password=\(p)&type=m3u_plus&output=ts"
        epgURL = "\(base)/xmltv.php?username=\(u)&password=\(p)"
        xtream = XtreamLogin(server: base, username: username, password: password)
    }

    /// Changes when anything that affects the downloaded data changes; cached data with another signature is discarded.
    var signature: String {
        [kind.rawValue, url, epgURL ?? "", xtream?.server ?? "", xtream?.username ?? "", xtream?.password ?? "", userAgent ?? ""]
            .joined(separator: "\u{1}")
    }

    /// Xtream credentials from the structured login, or recognised in a get.php / player_api.php address.
    var xtreamCredentials: XtreamCredentials? {
        if let xtream, let creds = XtreamCredentials(server: xtream.server, username: xtream.username, password: xtream.password) {
            return creds
        }
        return XtreamCredentials(playlistURL: url)
    }

    /// The address with credentials masked, for display.
    var displayURL: String { IPTVText.redactURL(kind == .epg ? (epgURL ?? url) : (xtream?.server ?? url)) }
}

// MARK: - Guide

struct IPTVProgramme: Hashable, Identifiable, Sendable {
    /// XMLTV channel id the programme was listed under.
    var channelKey: String
    var title: String
    var summary: String?
    var category: String?
    var icon: String?
    var start: Date
    var end: Date

    var id: String { "\(channelKey)|\(Int(start.timeIntervalSince1970))" }
    var duration: TimeInterval { end.timeIntervalSince(start) }
    var iconURL: URL? { icon.flatMap { URL(string: $0) } }
    func isLive(at date: Date = Date()) -> Bool { start <= date && date < end }
    /// 0…1 at `date`, clamped.
    func progress(at date: Date = Date()) -> Double {
        guard end > start else { return 0 }
        return min(1, max(0, date.timeIntervalSince(start) / end.timeIntervalSince(start)))
    }
}

/// What is on a channel right now.
struct IPTVNowNext: Hashable, Sendable {
    var current: IPTVProgramme?
    var next: IPTVProgramme?
    var progress: Double?
    static let empty = IPTVNowNext(current: nil, next: nil, progress: nil)
}

// MARK: - Browsing

struct IPTVGroup: Hashable, Identifiable, Sendable {
    var name: String
    var count: Int
    /// First channel logo in the group, for a tile.
    var logo: String?
    var isPinned: Bool = false
    var id: String { name }
    /// The name without a leading country tag ("US | Sports" → "Sports").
    var displayName: String { IPTVCountry.stripPrefix(name) }
    var countryCode: String? { IPTVCountry.detect(group: name)?.code }
}

/// A saved favourite keeps enough of the channel to play it before its playlist has loaded.
struct IPTVFavorite: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var name: String
    var logo: String?
    var group: String?
    var url: String
    var tvgID: String?

    init(_ channel: IPTVChannel) {
        id = channel.id; name = channel.name; logo = channel.logo; group = channel.group
        url = channel.url; tvgID = channel.tvgID
    }
    var channel: IPTVChannel {
        IPTVChannel(id: id, tvgID: tvgID, name: name, logo: logo, group: group, url: url)
    }
}

/// Play history for one channel: drives "Continue watching", most-watched ordering and ranking.
struct IPTVChannelStat: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var name: String
    var logo: String?
    var group: String?
    var url: String
    var count: Int
    var lastAt: Date

    var channel: IPTVChannel { IPTVChannel(id: id, tvgID: nil, name: name, logo: logo, group: group, url: url) }
}

/// A horizontal row of channels on the Live home screen.
struct IPTVRail: Identifiable, Sendable {
    /// "recent", "fav", "theme:<key>", "cat:<group>" or "co:<country>:<group>".
    var id: String
    var title: String
    var group: String?
    var countryCode: String?
    var channels: [IPTVChannel]
}

// MARK: - Load state

enum IPTVLoadState: Equatable, Sendable {
    case idle
    /// `channels` is how many entries have been parsed so far.
    case loading(channels: Int)
    case ready
    case failed(String)

    var isLoading: Bool { if case .loading = self { return true } else { return false } }
    var error: String? { if case .failed(let message) = self { return message } else { return nil } }
}

struct IPTVError: LocalizedError, Sendable {
    var message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

// MARK: - Settings

extension SettingKey where Value == [IPTVPlaylist] {
    static let iptvPlaylists = SettingKey("iptv.playlists", default: [])
}
extension SettingKey where Value == [IPTVFavorite] {
    /// Ordered: oldest first.
    static let iptvFavorites = SettingKey("iptv.favorites", default: [])
}
extension SettingKey where Value == [IPTVChannelStat] {
    static let iptvChannelStats = SettingKey("iptv.stats", default: [])
}
extension SettingKey where Value == [String] {
    /// Channel ids pinned to the front of the channel order.
    static let iptvPinnedChannels = SettingKey("iptv.pins", default: [])
    static let iptvPinnedGroups = SettingKey("iptv.groups.pinned", default: [])
    static let iptvHiddenGroups = SettingKey("iptv.groups.hidden", default: [])
    /// Country codes picked in the Live home country bar (see `IPTVCountry`).
    static let iptvCountries = SettingKey("iptv.countries", default: [])
}
extension SettingKey where Value == String {
    /// Playlist shown in Live TV; empty merges every enabled playlist.
    static let iptvActivePlaylist = SettingKey("iptv.active", default: "")
    /// "ts" or "m3u8": container requested for Xtream live streams.
    static let iptvLiveContainer = SettingKey("iptv.liveContainer", default: "ts")
}
extension SettingKey where Value == Double {
    /// Hours added to every guide time, for providers whose XMLTV is off by a timezone.
    static let iptvEPGOffsetHours = SettingKey("iptv.epgOffsetHours", default: 0)
}
