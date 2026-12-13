import Foundation

/// A season/episode range read from a release or file name ("S01E05-E06").
struct StreamEpisodeSpan: Hashable, Sendable {
    var season: Int
    var episode: Int
    var episodeEnd: Int

    func contains(season: Int, episode: Int) -> Bool {
        self.season == season && episode >= self.episode && episode <= episodeEnd
    }

    private struct RangePattern {
        let rx: StreamRx
        let endGroup: Int
        let secondSeasonGroup: Int?
    }

    private static let ranges: [RangePattern] = [
        // S01E01-S02E02, S01E01 - S01E02
        RangePattern(rx: .i(#"(?:^|[^a-z0-9])s(\d{1,3})[ ._-]*e(\d{1,4})\s*-\s*s(\d{1,3})[ ._-]*e(\d{1,4})(?!\d)"#), endGroup: 4, secondSeasonGroup: 3),
        // S01E05E06, S01E05-E06, S01E05 - E06
        RangePattern(rx: .i(#"(?:^|[^a-z0-9])s(\d{1,3})[ ._-]*e(\d{1,4})[ ._-]*e(\d{1,4})(?!\d)"#), endGroup: 3, secondSeasonGroup: nil),
        // S01E05-06: tight hyphen only, and the end must not run into a quality token such as 1080p.
        RangePattern(rx: .i(#"(?:^|[^a-z0-9])s(\d{1,3})[ ._-]*e(\d{1,4})-(\d{1,4})(?!\d|[a-z])"#), endGroup: 3, secondSeasonGroup: nil),
        // 1x05-06
        RangePattern(rx: .i(#"(?:^|[^a-z0-9])(\d{1,3})x(\d{1,4})-(\d{1,4})(?!\d|[a-z])"#), endGroup: 3, secondSeasonGroup: nil),
    ]

    private static let singles: [StreamRx] = [
        .i(#"(?:^|[^a-z0-9])s(\d{1,3})[ ._-]*e(\d{1,4})(?!\d)"#),
        .i(#"(?:^|[^a-z0-9])(\d{1,3})x(\d{1,4})(?!\d)"#),
        .i(#"(?:^|[^a-z0-9])season[ ._-]*(\d{1,3})[ ._-]*(?:episode|ep)[ ._-]*(\d{1,4})(?!\d)"#),
    ]

    private static func findRange(_ text: String) -> (span: StreamEpisodeSpan, valid: Bool)? {
        for pattern in ranges {
            guard let m = pattern.rx.first(text),
                  let season = m[1].flatMap({ Int($0) }), let episode = m[2].flatMap({ Int($0) }),
                  let end = m[pattern.endGroup].flatMap({ Int($0) }) else { continue }
            let crossSeason = pattern.secondSeasonGroup.flatMap { m[$0] }.flatMap { Int($0) }.map { $0 != season } ?? false
            let valid = !crossSeason && season > 0 && episode > 0 && end > episode
            return (StreamEpisodeSpan(season: season, episode: episode, episodeEnd: end), valid)
        }
        return nil
    }

    /// The episode or same-season episode range a name states, or nil when it states none or an impossible one.
    static func parse(_ text: String) -> StreamEpisodeSpan? {
        if let range = findRange(text) { return range.valid ? range.span : nil }
        for rx in singles {
            guard let m = rx.first(text), let season = m[1].flatMap({ Int($0) }), let episode = m[2].flatMap({ Int($0) }) else { continue }
            if season > 0 && episode > 0 { return StreamEpisodeSpan(season: season, episode: episode, episodeEnd: episode) }
        }
        return nil
    }

    /// True only when the text has a range that was rejected: cross-season, reversed or equal endpoints.
    static func hasRejectedRange(_ text: String) -> Bool {
        if let range = findRange(text) { return !range.valid }
        return false
    }
}

/// What a torrent-title parser reads from a release name. Mirrors the subset of parse-torrent-title that
/// upstream consumes, as reimplemented in harbor-core.
struct StreamTitleFacts: Sendable {
    var title = ""
    var year: Int?
    var resolution: String?
    var codec: String?
    var season: Int?
    var episode: Int?
    var group: String?
    var channels: Double?
    var bitDepth: Int?
    var repack = false
    var proper = false
    var hardcoded = false
    var extended = false
    var unrated = false
    var theatrical = false
    var uncut = false
    var remastered = false
    var criterion = false
    var openMatte = false
}

enum StreamTitleParser {
    private static let year = StreamRx(#"[^a-zA-Z0-9][\(\[]?((?:19[0-9]|20[012])[0-9])[\)\]]?"#)
    private static let resNum = StreamRx.i(#"([0-9]{3,4}[pi])"#)
    private static let res4k = StreamRx.i(#"\b(4k)"#)
    private static let res1080 = StreamRx.i(#"FHD|\b1080\b"#)
    private static let resUHD = StreamRx.i(#"UHD"#)
    private static let extended = StreamRx.i(#"EXTENDED(?:[\s.]CUT)?"#)
    private static let theatrical = StreamRx(#"Theatrical(?:[. ]Cut)?"#)
    private static let uncut = StreamRx.i(#".+\bUNCUT\b"#)
    private static let openMatte = StreamRx.i(#"OPEN[. ]MATTE"#)
    private static let hardcoded = StreamRx(#"HC|HARDCODED"#)
    private static let proper = StreamRx.i(#"\b(?:REAL.)?PROPER\b"#)
    private static let repack = StreamRx.i(#"REPACK|RERIP"#)
    private static let remastered = StreamRx.i(#"\bRemaster(?:ed)?\b"#)
    private static let unrated = StreamRx.i(#"\bunrated|uncensored\b"#)
    private static let criterion = StreamRx(#"\bCriterion\b"#)
    private static let codec265 = StreamRx.i(#"h[-. ]?265|hevc"#)
    private static let codec264 = StreamRx.i(#"h[-. ]?264|avc"#)
    private static let codecOther = StreamRx.i(#"dvix|mpeg2|divx|xvid|x[-. ]?26[45]"#)
    private static let channelsDot = StreamRx(#"\d+[.\s](?:1|0)\b"#)
    private static let channels2 = StreamRx(#"2(?:ch)"#)
    private static let channels6 = StreamRx(#"6(?:ch)"#)
    private static let channels8 = StreamRx(#"8(?:ch)"#)
    private static let bitDepth = StreamRx.i(#"\b(8|10|12|16|24)[-\s.]?bits?\b"#)
    private static let videoExtensions: Set<String> = ["mkv", "mp4", "avi", "m4v", "webm", "ts", "mov", "wmv"]
    private static let group = StreamRx.i(#"-[ \(\[]*(?:\w+[ \]\)]+)?(\w+(?:\.\w+)?)[\)\]]?(?:\.(?:mkv|mp4))?$"#)
    private static let seasonXAll = StreamRx.i(#"([0-9]{1,2})xall"#)
    private static let seasonSE = StreamRx.i(#"S([0-9]{1,2}) ?E[0-9]{1,2}"#)
    private static let seasonX = StreamRx(#"([0-9]{1,2})x[0-9]{1,2}"#)
    private static let seasonWord = StreamRx.i(#"(?:Saison|Season|Temporada|Stagione|Staffel)[. _-]?([0-9]{1,2})"#)
    private static let seasonS = StreamRx.i(#"\bS([0-9]{1,2})([0-9])?"#)
    private static let episodeSE = StreamRx.i(#"S[0-9]{1,2} ?E([0-9]{1,5})"#)
    private static let episodeX = StreamRx(#"[0-9]{1,2}x([0-9]{1,5})"#)
    private static let episodeEp = StreamRx.i(#"[e\x{00E9}]p(?:isode)?[. _-]?([0-9]{1,5})"#)

    // Tokens the scene-title emulation does not know but that end a title in real listings:
    // localized season words, a bare "S01", "1x02", "Complete", "Cap.102" and any opening bracket.
    private static let titleStop = StreamRx.i(#"\b(?:season|saison|temporada|stagione|staffel|сезон)[ ._-]*\d{1,2}\b|\b\d{1,2}[ªºa]?[ ._-]*(?:temporada|stagione|saison|season)\b|\bS\d{1,2}(?:[ ._-]?E\d|\b)|\b\d{1,2}x\d{2,3}\b|\b(?:complete|completa|integrale)\b|\bCap\.?\s?\d{3,4}\b|[\[\(\{]"#)
    private static let fileExtension = StreamRx.i(#"\.(?:mkv|mp4|avi|m4v|webm|ts|mov|wmv)$"#)
    private static let notGroups: Set<String> = ["dl", "hd", "ma", "es", "rip", "ac3", "dts", "hdr", "x264", "x265", "h264", "h265",
                                                 "hevc", "aac", "subs", "audio", "1080p", "720p", "2160p", "480p"]
    private static let leadingBrackets = StreamRx(#"^(?:\s*[\[\{\(][^\]\}\)]*[\]\}\)]\s*)+"#)
    private static let sitePrefix = StreamRx.i(#"^\s*www\.[a-z0-9-]+\.[a-z]{2,4}\b\s*[-–]*\s*"#)

    /// Parses a release name. A name with folders ("Show S01/Show.S01E02.mkv") takes its tokens from the whole
    /// path and its title from the file name, or from the folder when the file name carries none.
    static func parse(_ name: String) -> StreamTitleFacts {
        var r = scan(name).facts
        // Only a name that ends in a video file is a path; elsewhere a slash is punctuation ("ITA/ENG").
        let isPath = fileExtension.test(name.trimmingCharacters(in: .whitespaces))
        let components = isPath ? name.replacingOccurrences(of: "\\", with: "/").split(separator: "/").map(String.init) : [name]
        let candidates = [components.last, components.count > 1 ? components.first : nil].compactMap { $0 }.map(isolatedTitle)
        // A title that ends at a recognised token is trusted over one that is just the whole file name
        // ("Show.Saison.1.1080p/02 - La Route royale.mkv").
        let pick = candidates.first { $0.bounded && $0.title.count >= 2 }
            ?? (candidates.contains { $0.bounded } ? nil : candidates.first { $0.title.count >= 2 })
        r.title = pick?.title ?? ""
        return r
    }

    private static func isolatedTitle(_ component: String) -> (title: String, bounded: Bool) {
        var s = leadingBrackets.replacing(component)
        s = sitePrefix.replacing(s)
        s = fileExtension.replacing(s)
        let length = (s as NSString).length
        var end = scan(s).endOfTitle
        if let stop = titleStop.first(s), stop.location < end { end = stop.location }
        var title = end == 0 ? "" : clean(s.streamPrefix(utf16: end))
        while let last = title.last, "-–:,. ".contains(last) { title.removeLast() }
        return (title, end < length)
    }

    private static func scan(_ name: String) -> (facts: StreamTitleFacts, endOfTitle: Int) {
        var r = StreamTitleFacts()
        let length = (name as NSString).length
        // The title is whatever precedes the earliest recognised token.
        var endOfTitle = length
        func note(_ index: Int?) {
            if let index, index > 0, index < endOfTitle { endOfTitle = index }
        }
        // A season or episode token at the very start means the name has no title at all.
        func noteFromStart(_ index: Int?) {
            if let index, index < endOfTitle { endOfTitle = index }
        }

        if let m = year.first(name), let y = m[1].flatMap({ Int($0) }) {
            r.year = y
            note(m.location)
        }

        if let m = resNum.first(name) {
            r.resolution = m[1]?.lowercased(); note(m.location)
        } else if let m = res4k.first(name) {
            r.resolution = m[1]?.lowercased(); note(m.location)
        } else if let m = res1080.first(name) {
            r.resolution = "1080p"; note(m.location)
        } else if let m = resUHD.first(name) {
            r.resolution = "4k"; note(m.location)
        }

        if let m = extended.first(name) { r.extended = true; note(m.location) }
        if let m = theatrical.first(name) { r.theatrical = true; note(m.location) }
        if let m = uncut.first(name) { r.uncut = true; note(m.location) }
        if let m = openMatte.first(name) { r.openMatte = true; note(m.location) }
        if let m = hardcoded.first(name) { r.hardcoded = true; note(m.location) }
        if let m = proper.first(name) { r.proper = true; note(m.location) }
        if let m = repack.first(name) { r.repack = true; note(m.location) }
        if let m = remastered.first(name) { r.remastered = true; note(m.location) }
        if let m = unrated.first(name) { r.unrated = true; note(m.location) }
        if let m = criterion.first(name) { r.criterion = true; note(m.location) }

        if let m = codec265.first(name) {
            r.codec = "h265"; note(m.location)
        } else if let m = codec264.first(name) {
            r.codec = "h264"; note(m.location)
        } else if let m = codecOther.first(name) {
            r.codec = m.text.lowercased().filter { $0 != " " && $0 != "." && $0 != "-" }
            note(m.location)
        }

        if let m = channelsDot.first(name) {
            r.channels = Double(m.text.replacingOccurrences(of: " ", with: "."))
            note(m.location)
        }
        if r.channels == nil {
            if let m = channels2.first(name) { r.channels = 2; note(m.location) }
            else if let m = channels6.first(name) { r.channels = 5.1; note(m.location) }
            else if let m = channels8.first(name) { r.channels = 7.1; note(m.location) }
        }

        if let m = bitDepth.first(name) {
            r.bitDepth = m[1].flatMap { Int($0) }
            note(m.location)
        }

        if let m = group.first(name), var candidate = m[1] {
            // "GROUP.mkv": the optional dotted suffix swallows a file extension.
            if let dot = candidate.lastIndex(of: "."), videoExtensions.contains(candidate[candidate.index(after: dot)...].lowercased()) {
                candidate = String(candidate[..<dot])
            }
            let lower = candidate.lowercased()
            if !candidate.isEmpty && !candidate.contains(".") && !videoExtensions.contains(lower) && !notGroups.contains(lower)
                && !candidate.allSatisfy(\.isNumber) {
                r.group = candidate
                note(m.location)
            }
        }

        if let m = seasonXAll.first(name), let s = m[1].flatMap({ Int($0) }) { r.season = s; noteFromStart(m.location) }
        if r.season == nil, let m = seasonSE.first(name), let s = m[1].flatMap({ Int($0) }) { r.season = s; noteFromStart(m.location) }
        if r.season == nil, let m = seasonX.first(name), let s = m[1].flatMap({ Int($0) }) { r.season = s; noteFromStart(m.location) }
        if r.season == nil, let m = seasonWord.first(name), let s = m[1].flatMap({ Int($0) }) { r.season = s; noteFromStart(m.location) }
        if r.season == nil, let m = seasonS.first(name), m[2] == nil, let s = m[1].flatMap({ Int($0) }) { r.season = s; noteFromStart(m.location) }

        if let m = episodeSE.first(name), let e = m[1].flatMap({ Int($0) }) { r.episode = e; noteFromStart(m.location) }
        if r.episode == nil, let m = episodeX.first(name), let e = m[1].flatMap({ Int($0) }) { r.episode = e; noteFromStart(m.location) }
        if r.episode == nil, let m = episodeEp.first(name), let e = m[1].flatMap({ Int($0) }) { r.episode = e; noteFromStart(m.location) }

        r.title = endOfTitle == 0 ? "" : clean(name.streamPrefix(utf16: endOfTitle))
        return (r, endOfTitle)
    }

    private static func clean(_ raw: String) -> String {
        var s = raw
        while s.hasPrefix(".") { s.removeFirst() }
        while s.hasSuffix(".") { s.removeLast() }
        if !s.contains(" ") && s.contains(".") { s = s.replacingOccurrences(of: ".", with: " ") }
        s = s.replacingOccurrences(of: "_", with: " ")
        while let last = s.last, last == "(" || last == "_" { s.removeLast() }
        if s.hasSuffix("- ") { s.removeLast(2) }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
