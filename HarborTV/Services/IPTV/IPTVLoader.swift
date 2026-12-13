import Foundation

/// Downloads one playlist and turns it into channels. Stateless; runs entirely off the main actor.
enum IPTVLoader {
    struct Output: Sendable {
        /// Live channels in playlist order, separators removed.
        var live: [IPTVChannel]
        /// Entries addressed or declared as movies / series (M3U playlists that mix VOD in).
        var vod: [IPTVChannel]
        /// Guide address found in the #EXTM3U header, when the playlist had none configured.
        var discoveredEPG: String?
        /// The address that actually served the playlist, when a middleware probe had to find it.
        var resolvedURL: String?
        var account: XtreamAccount?
    }

    /// Whole-download limit, as upstream.
    static let timeout: TimeInterval = 5 * 60
    private static let middlewareCandidates = ["/iptv/m3u", "/m3u", "/playlist.m3u", "/get.php?type=m3u_plus"]
    private static let middlewarePath = IPTVRegex(#"/(iptv|m3u|playlist|xmltv|threadfin|xteve)\b"#, caseInsensitive: true)
    private static let rawM3U = IPTVRegex(#"\.m3u8?(\?|$)"#, caseInsensitive: true)

    /// `container` is the preferred Xtream live container ("ts" / "m3u8"). `progress` receives the running channel count.
    static func load(_ playlist: IPTVPlaylist, container: String, progress: @escaping @Sendable (Int) -> Void) async throws -> Output {
        if playlist.kind == .epg { return Output(live: [], vod: []) }

        // An M3U address that is really an Xtream get.php link is loaded through the API, like upstream: it is
        // faster, carries categories and archive flags, and survives panels that throttle get.php.
        if let credentials = playlist.xtreamCredentials {
            let client = XtreamClient(credentials, userAgent: playlist.userAgent)
            let account = try await client.account()
            let channels = try await client.liveChannels(playlistID: playlist.id, container: container, account: account)
            if channels.isEmpty {
                throw IPTVError("Logged in to the Xtream server, but it returned no live channels. The account may have no active package.")
            }
            progress(channels.count)
            return Output(live: channels.filter { !IPTVClassifier.isDivider($0.name) }, vod: [], account: account)
        }
        if playlist.kind == .xtream {
            throw IPTVError("Xtream credentials are incomplete. Check the server URL, username, and password.")
        }

        let address = playlist.url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else { throw IPTVError("Playlist source has no URL.") }
        guard address.lowercased().hasPrefix("http://") || address.lowercased().hasPrefix("https://"), let url = URL(string: address) else {
            throw IPTVError("That does not look like a playlist URL. Use an http(s) M3U link or Xtream server.")
        }

        var served = address
        var fetched = try await fetchM3U(url, playlist: playlist, progress: progress)
        if fetched.channels == nil, isMiddleware(url) {
            // Threadfin / xTeVe style servers answer their root with a web page; the playlist sits on a well-known path.
            for path in middlewareCandidates {
                try Task.checkCancellation()
                guard let origin = origin(of: url), origin + path != address, let candidate = URL(string: origin + path) else { continue }
                if let recovered = try? await fetchM3U(candidate, playlist: playlist, progress: progress), recovered.channels != nil {
                    fetched = recovered
                    served = origin + path
                    break
                }
            }
        }
        guard let channels = fetched.channels else {
            let preview = fetched.preview.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            throw IPTVError("Server response was not an M3U playlist. Got: \(preview.isEmpty ? "(empty)" : String(preview.prefix(120)))")
        }
        guard !channels.isEmpty else { throw IPTVError("Playlist parsed but contained no channels.") }

        var live: [IPTVChannel] = [], vod: [IPTVChannel] = []
        live.reserveCapacity(channels.count)
        for channel in channels {
            if IPTVClassifier.isLive(channel) { live.append(channel) } else { vod.append(channel) }
        }
        let discovered = playlist.epgURL?.nilIfEmpty == nil ? M3UParser.epgURLs(inHeader: fetched.header, baseURL: served).first : nil
        return Output(live: live, vod: vod, discoveredEPG: discovered, resolvedURL: served == address ? nil : served)
    }

    private struct Fetched {
        /// Nil when the body was not an M3U playlist.
        var channels: [IPTVChannel]?
        var header: String?
        var preview = ""
    }

    private static func fetchM3U(_ url: URL, playlist: IPTVPlaylist, progress: @escaping @Sendable (Int) -> Void) async throws -> Fetched {
        var parser = M3UParser(playlistID: playlist.id)
        var channels: [IPTVChannel] = []
        var preview = ""
        var received = 0
        var lastReport = Date.distantPast
        for try await chunk in IPTVNet.chunks(url, userAgent: playlist.userAgent, accept: IPTVNet.playlistAccept, totalTimeout: timeout) {
            if received == 0 { preview = String(decoding: chunk.prefix(240), as: UTF8.self) }
            received += chunk.count
            parser.consume(chunk)
            if parser.hasContent, !parser.looksLikeM3U { return Fetched(channels: nil, preview: preview) }
            channels.append(contentsOf: parser.drain())
            try Task.checkCancellation()
            if Date().timeIntervalSince(lastReport) >= 0.5 {
                lastReport = Date()
                progress(channels.count)
            }
        }
        guard received > 0 else { throw IPTVError("Playlist server returned an empty body") }
        parser.finish()
        guard parser.looksLikeM3U else { return Fetched(channels: nil, preview: preview) }
        channels.append(contentsOf: parser.drain())
        progress(channels.count)
        return Fetched(channels: channels, header: parser.header, preview: preview)
    }

    private static func origin(of url: URL) -> String? {
        guard let scheme = url.scheme, let host = url.host else { return nil }
        return url.port.map { "\(scheme)://\(host):\($0)" } ?? "\(scheme)://\(host)"
    }

    private static func isMiddleware(_ url: URL) -> Bool {
        let path = url.path
        if rawM3U.matches(path) { return false }
        if middlewarePath.matches(path) { return true }
        return (path.isEmpty || path == "/") && (url.query ?? "").isEmpty
    }
}
