import Foundation

/// Lyrics from LRCLIB (https://lrclib.net): time-synced LRC when it has it, plain text otherwise.
actor MusicLyricsClient {
    static let shared = MusicLyricsClient()

    private static let api = "https://lrclib.net/api"
    private static let client = "Harbor/1.0.4 (https://github.com/HarborCommunity/Harbor)"
    private static let cacheMax = 160

    private struct Row: Decodable {
        var trackName: String?
        var name: String?
        var artistName: String?
        var albumName: String?
        var duration: Double?
        var instrumental: Bool?
        var syncedLyrics: String?
        var plainLyrics: String?
    }

    private var cache: [String: MusicLyrics?] = [:]
    private var order: [String] = []
    private var rateLimitedUntil = Date.distantPast

    /// Lyrics for `track`, or nil when LRCLIB has none (or marks it instrumental).
    func lyrics(for track: MusicTrack) async -> MusicLyrics? {
        let key = "\(track.artist)|\(track.title)|\(track.durationSeconds)|\(track.album ?? "")".lowercased()
        if let hit = cache[key] { return hit }
        guard let found = try? await lookup(track) else { return nil }
        cache[key] = found
        order.append(key)
        if order.count > Self.cacheMax { cache.removeValue(forKey: order.removeFirst()) }
        return found
    }

    private func lookup(_ track: MusicTrack) async throws -> MusicLyrics? {
        let title = Self.lyricTitle(track.title, artist: track.artist)
        let artist = track.artist.trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty, !artist.isEmpty, artist.lowercased() != "unknown artist" else { return nil }
        let duration = Double(track.durationSeconds)
        let album = track.album ?? ""
        func query(_ t: String, _ a: String) -> String { MusicText.query([("artist_name", a), ("track_name", t)]) }
        let base = query(title, artist)
        let parts = MusicText.creditParts(artist).filter { $0.caseInsensitiveCompare(artist) != .orderedSame }

        var urls: [String] = []
        if !album.isEmpty, duration > 0 {
            urls.append("\(Self.api)/get?\(base)&\(MusicText.query([("album_name", album)]))&duration=\(Int(duration.rounded()))")
        }
        if duration > 0 { urls.append("\(Self.api)/get?\(base)&duration=\(Int(duration.rounded()))") }
        urls.append("\(Self.api)/get?\(base)")
        urls.append("\(Self.api)/search?\(base)")
        urls.append(contentsOf: parts.map { "\(Self.api)/search?\(query(title, $0))" })
        urls.append("\(Self.api)/search?\(MusicText.query([("q", "\(title) \(parts.first ?? artist)")]))")

        let artists = [artist] + parts
        var seen = Set<String>()
        for url in urls where seen.insert(url).inserted {
            let rows = try await fetch(url)
            if let found = Self.choose(rows, duration: duration, title: title, artists: artists, album: album) { return found }
            // An exact hit that is marked instrumental settles it: there are no words to show.
            if let first = rows.first, first.instrumental == true, duration > 0, let time = first.duration, abs(time - duration) <= 2,
               Self.compatible(first.trackName ?? first.name, [title]) { return nil }
        }
        return nil
    }

    private func fetch(_ url: String) async throws -> [Row] {
        if Date() < rateLimitedUntil { throw MusicFailure.message("Lyrics service is rate limited") }
        for attempt in 0..<2 {
            do {
                let data = try await HTTP.data(url, headers: ["Accept": "application/json", "Lrclib-Client": Self.client], ttl: 86_400, timeout: 8)
                if let many = try? JSONDecoder().decode([MusicLossy<Row>].self, from: data) { return many.compactMap(\.value) }
                if let one = try? JSONDecoder().decode(Row.self, from: data) { return [one] }
                return []
            } catch let failure as HTTP.Failure {
                guard let code = failure.statusCode else { throw failure }
                if code == 404 { return [] }
                if code == 429 { rateLimitedUntil = Date().addingTimeInterval(60) }
                // Throttling and permission failures must not become an immediate retry storm.
                if code < 500 || attempt == 1 { throw failure }
            } catch {
                if attempt == 1 || Task.isCancelled { throw error }
            }
            try await Task.sleep(for: .milliseconds(300))
        }
        return []
    }

    // MARK: Choosing

    private static func compatible(_ value: String?, _ wanted: [String]) -> Bool {
        let have = MusicText.normalized(value ?? "")
        guard !have.isEmpty else { return false }
        return wanted.contains { candidate in
            let want = MusicText.normalized(candidate)
            return !want.isEmpty && (have == want || have.contains(want) || want.contains(have))
        }
    }

    private static func choose(_ rows: [Row], duration: Double, title: String, artists: [String], album: String) -> MusicLyrics? {
        func gap(_ row: Row) -> Double {
            guard duration > 0, let time = row.duration, time > 0 else { return 0 }
            return abs(time - duration)
        }
        let wantedAlbum = MusicText.normalized(album)
        let ranked = rows
            .filter { compatible($0.trackName ?? $0.name, [title]) && compatible($0.artistName, artists) }
            .sorted { a, b in
                if gap(a) != gap(b) { return gap(a) < gap(b) }
                let left = MusicText.normalized(a.albumName ?? "") == wantedAlbum, right = MusicText.normalized(b.albumName ?? "") == wantedAlbum
                return left && !right
            }
        if ranked.first?.instrumental == true, gap(ranked[0]) <= 2 { return nil }
        var plain: MusicLyrics?
        for row in ranked {
            if row.instrumental == true { continue }
            if duration > 0, (row.duration ?? 0) > 0, gap(row) > max(6, duration * 0.04) { continue }
            let synced = parseLRC(row.syncedLyrics ?? "")
            if synced.contains(where: { !$0.text.isEmpty }) { return MusicLyrics(lines: synced, synced: true) }
            if plain == nil {
                let lines = plainLines(row.plainLyrics ?? "")
                if lines.contains(where: { !$0.text.isEmpty }) { plain = MusicLyrics(lines: lines, synced: false) }
            }
        }
        return plain
    }

    // MARK: Parsing

    private static let stamp = try! NSRegularExpression(pattern: #"^\s*\[(\d{1,4}):([0-5]?\d)(?:[.:](\d{1,3}))?\]"#)

    /// "[01:02.50] words" lines; a line with several stamps repeats at each.
    static func parseLRC(_ lrc: String) -> [MusicLyricLine] {
        var lines: [MusicLyricLine] = []
        for raw in lrc.components(separatedBy: .newlines) {
            var rest = raw
            var stamps: [Double] = []
            while let match = stamp.firstMatch(in: rest, range: NSRange(rest.startIndex..., in: rest)), let whole = Range(match.range, in: rest) {
                func group(_ index: Int) -> String? { Range(match.range(at: index), in: rest).map { String(rest[$0]) } }
                var seconds = (Double(group(1) ?? "") ?? 0) * 60 + (Double(group(2) ?? "") ?? 0)
                if let fraction = group(3) {
                    let digits = fraction.count == 1 ? fraction + "00" : (fraction.count == 2 ? fraction + "0" : fraction)
                    seconds += (Double(digits) ?? 0) / 1000
                }
                stamps.append(seconds)
                rest = String(rest[whole.upperBound...])
            }
            let body = rest.trimmingCharacters(in: .whitespaces)
            for at in stamps { lines.append(MusicLyricLine(at: at, text: body)) }
        }
        return lines.sorted { $0.at < $1.at }
    }

    private static func plainLines(_ value: String) -> [MusicLyricLine] {
        var lines: [MusicLyricLine] = []
        for raw in value.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines) {
            let text = raw.trimmingCharacters(in: .whitespaces)
            // Keep one blank line between verses, drop runs of them.
            if text.isEmpty, lines.last?.text.isEmpty ?? true { continue }
            lines.append(MusicLyricLine(at: 0, text: text))
        }
        return lines
    }

    /// Upload titles carry marketing chrome and often repeat the act, and LRCLIB rejects both:
    /// "LE SSERAFIM 'Smart' OFFICIAL MV" has to become "Smart" before it is asked for.
    static func lyricTitle(_ title: String, artist: String) -> String {
        var value = title.precomposedStringWithCompatibilityMapping.trimmingCharacters(in: .whitespaces)
        let lead = artist.precomposedStringWithCompatibilityMapping.trimmingCharacters(in: .whitespaces)
        if !lead.isEmpty, value.lowercased().hasPrefix(lead.lowercased()), value.count > lead.count {
            let next = value[value.index(value.startIndex, offsetBy: lead.count)]
            if " -\u{2013}\u{2014}:|([\"'\u{201C}\u{2018}".contains(next) { value = String(value.dropFirst(lead.count)) }
        }
        let steps: [(String, String)] = [
            (#"[\(\[]\s*(?:official[^\)\]]*|lyrics?[^\)\]]*|visuali[sz]er[^\)\]]*|audio|video|m\/v|mv)\s*[\)\]]"#, " "),
            (#"\b(?:official(?:\s+music)?(?:\s+(?:video|audio|mv|m\/v))?|lyrics?(?:\s+video)?|visuali[sz]er|m\/v|mv|color\s+coded)\b"#, " "),
            (#"[\(\[]\s*(?:slowed|reverb|sped\s*up|remix|live|acoustic|instrumental|karaoke|cover|performance)[^\)\]]*[\)\]]"#, " "),
            (#"[\(\[]\s*[^\)\]]*[\)\]]"#, " "),
            ("[\"'\u{201C}\u{201D}\u{2018}\u{2019}]", " "),
            (#"^[\s\-\x{2013}\x{2014}:|]+"#, ""),
            (#"\s+"#, " "),
        ]
        var cleaned = value
        for (pattern, replacement) in steps {
            cleaned = cleaned.replacingOccurrences(of: pattern, with: replacement, options: [.regularExpression, .caseInsensitive])
        }
        cleaned = cleaned.trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? title.trimmingCharacters(in: .whitespaces) : cleaned
    }
}
