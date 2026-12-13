import Foundation

struct XtreamCredentials: Hashable, Sendable {
    /// "scheme://host[:port]", no trailing slash.
    var base: String
    var username: String
    var password: String

    init(base: String, username: String, password: String) {
        self.base = base; self.username = username; self.password = password
    }

    /// From the three fields of the setup form. Nil unless the server is an http(s) address and both fields are filled.
    init?(server: String, username: String, password: String) {
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let pass = password.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !user.isEmpty, !pass.isEmpty, let base = Self.origin(of: server.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        self.init(base: base, username: user, password: pass)
    }

    /// From a "…/get.php?username=…&password=…" or "…/player_api.php?…" address.
    init?(playlistURL: String) {
        guard let components = URLComponents(string: playlistURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              let base = Self.origin(of: playlistURL.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        let path = components.path.lowercased()
        guard path.hasSuffix("get.php") || path.hasSuffix("player_api.php") else { return nil }
        let items = components.queryItems ?? []
        guard let user = items.first(where: { $0.name == "username" })?.value, !user.isEmpty,
              let pass = items.first(where: { $0.name == "password" })?.value, !pass.isEmpty else { return nil }
        self.init(base: base, username: user, password: pass)
    }

    private static func origin(of address: String) -> String? {
        guard let components = URLComponents(string: address), let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = components.host, !host.isEmpty else { return nil }
        return components.port.map { "\(scheme)://\(host):\($0)" } ?? "\(scheme)://\(host)"
    }
}

/// What the panel says about the account and how its streams must be addressed.
struct XtreamAccount: Hashable, Sendable {
    /// Lowercased container names the account may request ("ts", "m3u8"); empty when the panel does not say.
    var allowedFormats: [String]
    /// Origin streams are served from: the https origin when the panel declares one, else the API origin.
    var streamBase: String
    var status: String?
    var expires: Date?
    var isTrial: Bool
    var maxConnections: Int?
    var activeConnections: Int?
    var message: String?
    var timezone: String?

    func container(preferred: String) -> String {
        if allowedFormats.isEmpty || allowedFormats.contains(preferred) { return preferred }
        if allowedFormats.contains("ts") { return "ts" }
        if allowedFormats.contains("m3u8") { return "m3u8" }
        return preferred
    }
}

struct XtreamCategory: Hashable, Identifiable, Sendable {
    var id: String
    var name: String
}

/// Xtream Codes `player_api.php` client. Stateless and `Sendable`; every call runs off the main actor.
struct XtreamClient: Sendable {
    /// Panels gate the API on a known player; upstream uses this one.
    static let userAgent = "IPTVSmartersPro/3.1.5"

    let credentials: XtreamCredentials
    var userAgent: String?

    init(_ credentials: XtreamCredentials, userAgent: String? = nil) {
        self.credentials = credentials; self.userAgent = userAgent?.nilIfEmpty
    }

    // MARK: Addresses

    func apiURL(action: String? = nil, _ extra: [(String, String)] = []) -> String {
        var params = [("username", credentials.username), ("password", credentials.password)]
        if let action { params.append(("action", action)) }
        params += extra
        return "\(credentials.base)/player_api.php?" + params.map { "\($0.0)=\(Self.formEncode($0.1))" }.joined(separator: "&")
    }

    private var pathLogin: String {
        "\(IPTVText.encodeURIComponent(credentials.username))/\(IPTVText.encodeURIComponent(credentials.password))"
    }

    /// Live stream address; `container` is "ts" or "m3u8".
    func liveURL(streamID: String, container: String = "ts", streamBase: String? = nil) -> String {
        "\(streamBase ?? credentials.base)/live/\(pathLogin)/\(streamID).\(container)"
    }

    func movieURL(streamID: String, containerExtension: String?) -> String {
        Self.withExtension("\(credentials.base)/movie/\(pathLogin)/\(streamID)", containerExtension)
    }

    func episodeURL(episodeID: String, containerExtension: String?) -> String {
        Self.withExtension("\(credentials.base)/series/\(pathLogin)/\(episodeID)", containerExtension)
    }

    /// Catch-up ("timeshift") address for an archived live stream. `start` is formatted in UTC.
    func timeshiftURL(streamID: String, start: Date, durationMinutes: Int) -> String {
        "\(credentials.base)/timeshift/\(pathLogin)/\(durationMinutes)/\(IPTVCatchup.stamp(start))/\(streamID).ts"
    }

    var xmltvURL: String {
        "\(credentials.base)/xmltv.php?username=\(Self.formEncode(credentials.username))&password=\(Self.formEncode(credentials.password))"
    }

    /// The panel's alternative guide endpoint, tried when xmltv.php is empty.
    var epgFallbackURL: String {
        "\(credentials.base)/get.php?username=\(Self.formEncode(credentials.username))&password=\(Self.formEncode(credentials.password))&type=epg"
    }

    var m3uURL: String {
        "\(credentials.base)/get.php?username=\(IPTVText.encodeURIComponent(credentials.username))&password=\(IPTVText.encodeURIComponent(credentials.password))&type=m3u_plus&output=ts"
    }

    private static func withExtension(_ base: String, _ ext: String?) -> String {
        guard let ext = ext?.trimmingCharacters(in: .whitespaces), !ext.isEmpty else { return base }
        return "\(base).\(ext)"
    }

    /// application/x-www-form-urlencoded, as `URLSearchParams` writes it.
    private static let formAllowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789*-._")
    static func formEncode(_ value: String) -> String {
        (value.addingPercentEncoding(withAllowedCharacters: formAllowed.union(CharacterSet(charactersIn: " "))) ?? value)
            .replacingOccurrences(of: " ", with: "+")
    }

    // MARK: Transport

    /// GET an API address and parse the JSON. HTML or other non-JSON bodies are how panels signal a dead account.
    func fetch(_ address: String) async throws -> Any {
        guard let url = URL(string: address) else { throw IPTVError("Bad Xtream address.") }
        var body = Data()
        for try await chunk in IPTVNet.chunks(url, userAgent: userAgent ?? Self.userAgent, accept: "application/json, */*",
                                               totalTimeout: 300, maxBytes: 512 * 1024 * 1024, what: "Xtream response") {
            body.append(chunk)
        }
        try Task.checkCancellation()
        let head = String(decoding: body.prefix(64), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if head.hasPrefix("<!doctype") || head.hasPrefix("<html") || head.hasPrefix("<?xml") {
            throw IPTVError("Provider returned a webpage instead of data. The account may be expired, or this is not an Xtream server.")
        }
        guard let json = try? JSONSerialization.jsonObject(with: body, options: [.fragmentsAllowed]) else {
            throw IPTVError("Provider returned a non-JSON response. The account may be expired, or this is not an Xtream server.")
        }
        return json
    }

    private func rows(_ action: String, _ extra: [(String, String)] = []) async throws -> [[String: Any]] {
        (try await fetch(apiURL(action: action, extra)) as? [Any])?.compactMap { $0 as? [String: Any] } ?? []
    }

    // MARK: Account

    /// Log in. Throws a readable `IPTVError` for rejected, expired, banned or disabled accounts.
    func account() async throws -> XtreamAccount {
        let raw = try await fetch(apiURL()) as? [String: Any]
        guard let info = raw?["user_info"] as? [String: Any] else {
            throw IPTVError("Xtream login did not return account info. Check the server URL.")
        }
        if Xtream.int(info["auth"]) == 0 {
            throw IPTVError("Xtream rejected these credentials (auth failed). Check the server URL, username, and password.")
        }
        let status = Xtream.string(info["status"])
        switch status?.lowercased() {
        case "expired": throw IPTVError("This Xtream account is expired.")
        case "banned": throw IPTVError("This Xtream account is banned by the provider.")
        case "disabled": throw IPTVError("This Xtream account is disabled by the provider.")
        default: break
        }
        let server = raw?["server_info"] as? [String: Any]
        var streamBase = credentials.base
        if Xtream.string(server?["server_protocol"])?.lowercased() == "https", let host = URLComponents(string: credentials.base)?.host {
            let port = (Xtream.string(server?["https_port"]) ?? Xtream.string(server?["port"]) ?? "").trimmingCharacters(in: .whitespaces)
            streamBase = port.isEmpty || port == "0" ? "https://\(host)" : "https://\(host):\(port)"
        }
        return XtreamAccount(
            allowedFormats: (info["allowed_output_formats"] as? [Any])?.compactMap { Xtream.string($0)?.lowercased() } ?? [],
            streamBase: streamBase, status: status,
            expires: Xtream.double(info["exp_date"]).flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil },
            isTrial: Xtream.int(info["is_trial"]) == 1,
            maxConnections: Xtream.int(info["max_connections"]), activeConnections: Xtream.int(info["active_cons"]),
            message: Xtream.string(info["message"]), timezone: Xtream.string(server?["timezone"]))
    }

    // MARK: Live

    func liveCategories() async throws -> [XtreamCategory] { Self.categories(try await rows("get_live_categories")) }
    func vodCategories() async throws -> [XtreamCategory] { Self.categories(try await rows("get_vod_categories")) }
    func seriesCategories() async throws -> [XtreamCategory] { Self.categories(try await rows("get_series_categories")) }

    private static func categories(_ rows: [[String: Any]]) -> [XtreamCategory] {
        rows.compactMap { row in
            guard let id = Xtream.string(row["category_id"]), !id.isEmpty else { return nil }
            return XtreamCategory(id: id, name: Xtream.string(row["category_name"]) ?? "")
        }
    }

    /// Live channels with categories resolved to group names, mapped to the same model M3U playlists produce.
    /// Archived streams (`tv_archive`) are marked for Xtream catch-up.
    func liveChannels(playlistID: String, container: String = "ts", account: XtreamAccount? = nil) async throws -> [IPTVChannel] {
        async let categoryRows = liveCategories()
        async let streamRows = rows("get_live_streams")
        let (categories, streams) = try await (categoryRows, streamRows)
        var groups: [String: String] = [:]
        for category in categories { groups[category.id] = category.name }
        let resolved = account?.container(preferred: container) ?? container
        let streamBase = account?.streamBase ?? credentials.base

        var out: [IPTVChannel] = []
        out.reserveCapacity(streams.count)
        for (index, row) in streams.enumerated() {
            if index % 4096 == 0 { try Task.checkCancellation() }
            guard let streamID = Xtream.string(row["stream_id"]) else { continue }
            var attrs: [String: String] = [:]
            if (Xtream.double(row["tv_archive"]) ?? 0) > 0 {
                attrs["catchup"] = "xtream"
                if let days = Xtream.double(row["tv_archive_duration"]), days > 0 { attrs["catchup-days"] = Xtream.trimmedNumber(days) }
            }
            let name = Xtream.decodeBase64(Xtream.string(row["name"]))
            out.append(IPTVChannel(
                id: "\(playlistID)::xt::\(streamID)",
                tvgID: Xtream.string(row["epg_channel_id"])?.trimmingCharacters(in: .whitespaces).nilIfEmpty,
                name: name.isEmpty ? "Stream \(streamID)" : name,
                logo: Xtream.string(row["stream_icon"])?.trimmingCharacters(in: .whitespaces).nilIfEmpty,
                group: Xtream.string(row["category_id"]).flatMap { groups[$0] },
                url: liveURL(streamID: streamID, container: resolved, streamBase: streamBase),
                catchupSource: nil, duration: nil, attrs: attrs))
        }
        return out
    }

    /// The next few programmes of one stream (`get_short_epg`, 8 entries as upstream asks for). Empty on any failure.
    func shortEPG(streamID: String, channelKey: String, limit: Int = 8) async -> [IPTVProgramme] {
        guard let raw = try? await fetch(apiURL(action: "get_short_epg", [("stream_id", streamID), ("limit", String(limit))])) as? [String: Any],
              let listings = raw["epg_listings"] as? [Any] else { return [] }
        var out: [IPTVProgramme] = []
        for case let row as [String: Any] in listings {
            guard let start = Xtream.double(row["start_timestamp"]), let stop = Xtream.double(row["stop_timestamp"]), stop > start else { continue }
            let title = Xtream.decodeBase64(Xtream.string(row["title"]))
            out.append(IPTVProgramme(channelKey: channelKey, title: title.isEmpty ? "Untitled" : title,
                                     summary: Xtream.decodeBase64(Xtream.string(row["description"])).nilIfEmpty,
                                     category: nil, icon: nil,
                                     start: Date(timeIntervalSince1970: start), end: Date(timeIntervalSince1970: stop)))
        }
        return out.sorted { $0.start < $1.start }
    }

    // MARK: VOD

    /// Raw `get_vod_streams` rows (movies only) and `get_series` rows; `IPTVVodLibrary` maps them.
    func vodRows() async throws -> [[String: Any]] {
        try await rows("get_vod_streams").filter { row in
            guard Xtream.string(row["stream_id"]) != nil else { return false }
            let type = Xtream.string(row["stream_type"])?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
            return type.isEmpty || type == "movie" || type == "vod"
        }
    }

    func seriesRows() async throws -> [[String: Any]] {
        try await rows("get_series").filter { row in
            guard Xtream.string(row["series_id"]) != nil else { return false }
            let type = Xtream.string(row["stream_type"])?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
            return type.isEmpty || type == "series"
        }
    }

    /// `get_vod_info`: the detail record of one movie ({ info, movie_data }).
    func vodInfo(streamID: String) async throws -> [String: Any] {
        (try await fetch(apiURL(action: "get_vod_info", [("vod_id", streamID)])) as? [String: Any]) ?? [:]
    }

    /// `get_series_info`: { info, seasons, episodes } of one series.
    func seriesInfo(seriesID: String) async throws -> [String: Any] {
        (try await fetch(apiURL(action: "get_series_info", [("series_id", seriesID)])) as? [String: Any]) ?? [:]
    }
}

/// Loose-JSON helpers: panels disagree on whether a field is a number or a string.
enum Xtream {
    static func string(_ value: Any?) -> String? {
        switch value {
        case let s as String: return s
        case let n as NSNumber: return n.stringValue
        default: return nil
        }
    }

    static func double(_ value: Any?) -> Double? {
        switch value {
        case let n as NSNumber: return n.doubleValue
        case let s as String: return Double(s.trimmingCharacters(in: .whitespaces))
        default: return nil
        }
    }

    static func int(_ value: Any?) -> Int? { double(value).flatMap { $0.isFinite ? Int($0) : nil } }

    static func trimmedNumber(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(value)
    }

    /// First usable string of a field that may be a string or an array of strings (backdrop_path).
    static func firstString(_ value: Any?) -> String? {
        if let list = value as? [Any] { return list.lazy.compactMap { string($0)?.nilIfEmpty }.first }
        return string(value)?.trimmingCharacters(in: .whitespaces).nilIfEmpty
    }

    private static let base64Shape = IPTVRegex(#"^[A-Za-z0-9+/]+={0,2}$"#)

    /// Some panels base64-encode names and guide text. Decode only when the result is clean UTF-8 text.
    static func decodeBase64(_ value: String?) -> String {
        guard let value else { return "" }
        let raw = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, raw.utf8.count % 4 == 0, base64Shape.matches(raw), let data = Data(base64Encoded: raw),
              let decoded = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines), !decoded.isEmpty else { return raw }
        for scalar in decoded.unicodeScalars where scalar.value < 0x20 && scalar.value != 0x09 && scalar.value != 0x0A && scalar.value != 0x0D { return raw }
        return decoded
    }
}
