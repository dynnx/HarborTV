import Foundation

/// Decides what a playlist row is: a decorative separator, a live channel, a movie or a series episode.
enum IPTVClassifier {
    enum Kind: Sendable { case live, movie, series }

    // MARK: Separators

    /// A row with no letter or digit at all ("═══════", "★ ★ ★").
    static func isDecorativeRow(_ name: String) -> Bool {
        for scalar in name.unicodeScalars where isLetterOrNumber(scalar) { return false }
        return true
    }

    private static let dividerPatterns: [IPTVRegex] = [
        IPTVRegex(#"^[#=\-~*_+]{3,}\s*\S.*?\S\s*[#=\-~*_+]{3,}$"#),
        IPTVRegex(#"^[<>]{2,}.+?[<>]{2,}$"#),
        IPTVRegex(#"^[▶◀▸◂►◄]+.+?[▶◀▸◂►◄]+$"#),
        IPTVRegex(#"^[─━═]{3,}.+?[─━═]{3,}$"#),
        IPTVRegex(#"^\.{3,}.+?\.{3,}$"#),
        IPTVRegex(#"^[#=\-~*_+.]{4,}$"#),
    ]
    private static let dividerLeads = Set("#=-~*_+<>▶◀▸◂►◄─━═.".unicodeScalars)

    /// Section headers providers smuggle in as channels: "##### SPORTS #####", ">> UK <<", or mostly-symbol names.
    static func isDivider(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let lead = trimmed.unicodeScalars.first else { return true }
        // Every pattern starts with one of a few symbols, so ordinary names skip the regex pass entirely.
        if dividerLeads.contains(lead) {
            for pattern in dividerPatterns where pattern.matches(trimmed) { return true }
        }
        let length = trimmed.utf16.count
        guard length >= 5 else { return false }
        var symbols = 0
        for scalar in trimmed.unicodeScalars where !isLetterOrNumber(scalar) && !isMark(scalar) && !scalar.properties.isWhitespace {
            symbols += 1
        }
        return Double(symbols) / Double(length) > 0.55
    }

    private static func isLetterOrNumber(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.isASCII {
            let v = scalar.value
            return (v >= 48 && v <= 57) || (v >= 65 && v <= 90) || (v >= 97 && v <= 122)
        }
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .decimalNumber, .letterNumber, .otherNumber: return true
        default: return false
        }
    }

    private static func isMark(_ scalar: Unicode.Scalar) -> Bool {
        guard !scalar.isASCII else { return false }
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark: return true
        default: return false
        }
    }

    // MARK: Live vs VOD

    private static let seriesPath = IPTVRegex(#"/series/"#, caseInsensitive: true)
    private static let moviePath = IPTVRegex(#"/movie/"#, caseInsensitive: true)
    private static let livePath = IPTVRegex(#"/live/"#, caseInsensitive: true)
    private static let vodExtension = IPTVRegex(#"\.(mkv|mp4|avi|m4v|mov|flv|wmv|mpg|mpeg|webm)(\?|$)"#, caseInsensitive: true)
    private static let liveExtension = IPTVRegex(#"\.(ts|m3u8)(\?|$)"#, caseInsensitive: true)
    private static let movieGroup = IPTVRegex(#"\b(vod|movie|movies|film|films|cinema|pel[ií]culas?|filme)\b"#, caseInsensitive: true)
    private static let seriesGroup = IPTVRegex(#"\b(serie|series|s[ée]ries|tv ?show|tv ?shows|staffel|temporada)\b"#, caseInsensitive: true)

    private static func declaredType(_ channel: IPTVChannel) -> String {
        (channel.attrs["tvg-type"] ?? channel.attrs["type"] ?? "").lowercased()
    }

    /// The Live TV filter: everything except entries declared or addressed as movie/series.
    static func isLive(_ channel: IPTVChannel) -> Bool {
        let declared = declaredType(channel)
        if declared == "movie" || declared == "series" { return false }
        return !hasVodPath(channel.url)
    }

    private static let movieSegment = Array("/movie/".utf8)
    private static let seriesSegment = Array("/series/".utf8)

    /// `/(movie|series)/` anywhere in the address, ASCII case-insensitive. Runs once per playlist entry, so it
    /// works on the UTF-8 bytes instead of going through the regex engine.
    private static func hasVodPath(_ url: String) -> Bool {
        var copy = url
        return copy.withUTF8 { bytes in
            let count = bytes.count
            var index = 0
            while index + movieSegment.count <= count {
                if bytes[index] == UInt8(ascii: "/") {
                    if matches(bytes, index, movieSegment) || matches(bytes, index, seriesSegment) { return true }
                }
                index += 1
            }
            return false
        }
    }

    private static func matches(_ bytes: UnsafeBufferPointer<UInt8>, _ start: Int, _ segment: [UInt8]) -> Bool {
        guard start + segment.count <= bytes.count else { return false }
        for offset in 0..<segment.count where (bytes[start + offset] | 0x20) != segment[offset] && bytes[start + offset] != segment[offset] { return false }
        return true
    }

    /// The finer classification the VOD library uses to pull movies and episodes out of an M3U playlist.
    static func classify(_ channel: IPTVChannel) -> Kind {
        let declared = declaredType(channel)
        if declared == "movie" { return .movie }
        if declared == "series" { return .series }
        let url = channel.url, group = channel.group ?? ""
        if seriesPath.matches(url) { return .series }
        if moviePath.matches(url) { return .movie }
        if livePath.matches(url) { return .live }

        let vodFile = vodExtension.matches(url)
        let liveFile = liveExtension.matches(url)
        let seriesNamedGroup = seriesGroup.matches(group)
        let movieFile = vodFile && !liveFile && !seriesNamedGroup
        if !movieFile, IPTVTitle.seasonEpisode(channel.name) != nil { return .series }
        if seriesNamedGroup && !liveFile { return .series }
        if movieGroup.matches(group) && !liveFile { return .movie }
        if vodFile && !liveFile { return .movie }
        return .live
    }
}

/// Cleans provider-decorated VOD names ("EN - The Matrix (1999) 1080p") into titles.
enum IPTVTitle {
    private static let year = IPTVRegex(#"\b(19\d{2}|20\d{2})\b"#)
    private static let seasonEpisodeTag = IPTVRegex(#"\bS(\d{1,2})\s*[._\-\s]?\s*E(\d{1,3})\b"#, caseInsensitive: true)
    private static let crossTag = IPTVRegex(#"\b(\d{1,2})x(\d{1,3})\b"#)
    private static let noise = IPTVRegex(#"\b(2160p|1080p|720p|480p|4k|uhd|fhd|hd|sd|hevc|x265|x264|h\.?264|h\.?265|web-?dl|web-?rip|bluray|blu-?ray|bdrip|hdrip|dvdrip|hdtv|multi|dual|multi-?sub|subbed|dubbed|imax|remux|10bit|aac|ac3|eac3|dts|ddp?5\.?1|hdr10?|dolby|atmos|vision)\b"#, caseInsensitive: true)
    private static let bracket = IPTVRegex(#"[\[(][^\])]*[\])]"#)
    private static let prefix = IPTVRegex(#"^\s*(?:[A-Z]{2,4}|[\x{1F1E6}-\x{1F1FF}]{2})\s*[|\-:]\s*"#)
    private static let spacedTag = IPTVRegex(#"^(.{1,14}?)\s+[|\-:]\s+(.+)$"#)
    /// A provider tag block is short and has no lowercase and no non-Latin letters: "AR", "AR-MA", "4K-OSN+".
    private static let tagOnly = IPTVRegex(#"^[^a-z\x{C0}-\x{FFFF}]{1,14}$"#)
    private static let episodeWord = IPTVRegex(#"\s*[-|:]?\s*\b(?:episode|ep|part|pt)\b\s*\.?\s*\d{1,3}\s*$"#, caseInsensitive: true)
    private static let lastDelimiter = IPTVRegex(#"^(.*\S)\s+[-|:]\s+\S.*$"#)
    private static let dotsUnderscores = IPTVRegex(#"[._]+"#)
    private static let spaces = IPTVRegex(#"\s{2,}"#)
    private static let trailingDelims = IPTVRegex(#"[\-|:]+\s*$"#)
    private static let leadingDelims = IPTVRegex(#"^[\-|:]+\s*"#)

    static func seasonEpisode(_ name: String) -> (season: Int, episode: Int)? {
        guard let groups = seasonEpisodeTag.groups(name) ?? crossTag.groups(name),
              let season = groups[1].flatMap({ Int($0) }), let episode = groups[2].flatMap({ Int($0) }) else { return nil }
        return (season, episode)
    }

    static func year(in name: String) -> Int? {
        year.groups(name)?[1].flatMap { Int($0) }
    }

    /// Providers stack region tags ("AR-MA - Title", "AR - EN - Title"); peel up to four of them.
    private static func stripLeadingTags(_ input: String) -> String {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        for _ in 0..<4 {
            let next = prefix.replacingFirst(s, with: "")
            if next != s { s = next; continue }
            guard let groups = spacedTag.groups(s), let head = groups[1], let tail = groups[2],
                  tagOnly.matches(head.trimmingCharacters(in: .whitespaces)) else { break }
            s = tail.trimmingCharacters(in: .whitespaces)
        }
        return s
    }

    static func clean(_ name: String) -> String {
        var s = stripLeadingTags(name)
        s = bracket.replacing(s, with: " ")
        s = crossTag.replacingFirst(seasonEpisodeTag.replacingFirst(s, with: " "), with: " ")
        s = year.replacingFirst(s, with: " ")
        s = noise.replacing(s, with: " ")
        s = dotsUnderscores.replacing(s, with: " ")
        s = spaces.replacing(s, with: " ").trimmingCharacters(in: .whitespaces)
        s = trailingDelims.replacingFirst(s, with: "").trimmingCharacters(in: .whitespaces)
        s = leadingDelims.replacingFirst(s, with: "").trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? name.trimmingCharacters(in: .whitespaces) : s
    }

    /// The show an episode row belongs to: the part before "S01E02", before "Episode 3", or left of the last delimiter.
    static func showTitle(fromEpisode name: String) -> String {
        if let range = seasonEpisodeTag.firstRange(name) ?? crossTag.firstRange(name) {
            return clean(String(name[..<range.lowerBound]))
        }
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        let stripped = episodeWord.replacingFirst(name, with: "").trimmingCharacters(in: .whitespaces)
        if !stripped.isEmpty, stripped != trimmed { return clean(stripped) }
        if let groups = lastDelimiter.groups(stripLeadingTags(name)), let left = groups[1]?.trimmingCharacters(in: .whitespaces),
           !left.isEmpty, !tagOnly.matches(left) {
            return clean(left)
        }
        return clean(name)
    }

    /// Lowercase slug used to group episodes of one show.
    static func slug(_ value: String) -> String {
        var out = ""
        var pendingDash = false
        for scalar in value.lowercased().unicodeScalars {
            if (scalar.value >= 48 && scalar.value <= 57) || (scalar.value >= 97 && scalar.value <= 122) {
                if pendingDash, !out.isEmpty { out.append("-") }
                pendingDash = false
                out.unicodeScalars.append(scalar)
            } else {
                pendingDash = true
            }
        }
        return out
    }
}
