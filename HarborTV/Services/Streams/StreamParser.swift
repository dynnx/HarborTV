import Foundation

/// Stage one of the stream pipeline: read quality, size, languages and cache state out of an addon's free text.
/// The tables and expressions are upstream's (`src/lib/streams/parser`), so both apps read a stream the same way.
enum StreamParser {
    private static let remux = StreamRx.i(#"\bRemux\b"#)
    private static let hardcoded = StreamRx.i(#"\b(HC|HARDCODED|HARDSUB)\b"#)
    private static let arabicTitle = StreamRx(#"[\p{Script=Arabic}][\p{Script=Arabic}\p{M}\s\x{200c}\x{200d}'-]*"#)
    private static let groupStrip = StreamRx(#"[^A-Z0-9]"#)

    /// - Parameters:
    ///   - addonName: the originating addon's manifest name; some cache markers only mean something per addon.
    ///   - anime: also run the anime file-name pass (fansub group, CRC, absolute episode, batch ranges).
    private static let looseResolution = StreamRx.i(#"\b(2160p?|1080p|720p|480p|4k|uhd)\b"#)

    static func parse(_ offer: StreamOffer, addonName: String, anime: Bool = false) -> ParsedStreamFacts {
        let filenameLine = StreamFilenameLine.extract(offer)
        let text = [filenameLine, offer.title, offer.description, offer.name]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        let named = filenameLine.isEmpty ? text : filenameLine
        let ptt = StreamTitleParser.parse(named)

        var facts = ParsedStreamFacts()
        facts.filenameLine = filenameLine
        // A file inside a pack ("Season 1/S01E02.mkv") often carries no resolution; the torrent's name does.
        facts.resolution = resolution(ptt.resolution ?? looseResolution.first(text)?[1])
        facts.hdr = hdr(text)
        facts.videoCodec = videoCodec(ptt.codec ?? "")
        facts.source = source(text)
        facts.audio = StreamParserAudio.parse(text, ptt)
        facts.languages = StreamParserLanguages.parse(text)
        facts.size = StreamParserMetadata.size(text, hint: offer.behaviorHints?.videoSize)
        facts.seeders = StreamParserMetadata.seeders(text)
        facts.cached = StreamCacheFlags.parse(text, bingeGroup: offer.behaviorHints?.bingeGroup, addonName: addonName, url: offer.url)
        facts.container = StreamParserMetadata.container(filenameHint: offer.behaviorHints?.filename, filenameLine: filenameLine, text: text)
        facts.releaseGroup = ptt.group
        facts.releaseGroupNormalized = ptt.group.map { groupStrip.replacing($0.uppercased()) }
        facts.remux = remux.test(text)
        facts.edition = StreamParserMetadata.edition(text, ptt)
        facts.year = ptt.year
        facts.yearRange = StreamParserMetadata.yearRange(text)
        let span = StreamEpisodeSpan.parse(named)
        facts.season = span?.season ?? ptt.season
        facts.episode = span?.episode ?? ptt.episode
        facts.episodeEnd = span?.episodeEnd ?? facts.episode
        facts.seasonPack = StreamParserMetadata.seasonPack(text, ptt, releaseName: filenameLine)
        facts.discIndex = StreamParserMetadata.disc(text)
        facts.repackIteration = StreamParserMetadata.repackIteration(text, ptt)
        facts.proper = ptt.proper
        facts.hardcoded = hardcoded.test(text) || ptt.hardcoded
        facts.animeHash = StreamParserMetadata.animeHash(text)
        facts.scamScore = StreamParserMetadata.scamScore(source: facts.source, resolution: facts.resolution, size: facts.size)

        // Torrent-title parsing can return "[" for bracket-prefixed Arabic releases, which would keep
        // the trust stage from ever comparing the real show title.
        let native = arabicTitle.first(filenameLine)?.text.trimmingCharacters(in: .whitespaces)
        if let native, !native.isEmpty, ptt.title.trimmingCharacters(in: .whitespaces).count < 3 {
            facts.parsedTitle = native
        } else {
            facts.parsedTitle = ptt.title
        }
        facts.episodeTitle = StreamParserMetadata.episodeTitle(filenameLine, season: ptt.season, episode: ptt.episode)

        if anime { StreamAnimeFilename.enhance(&facts, offer: offer) }
        return facts
    }

    static func resolution(_ raw: String?) -> StreamResolution {
        guard let lower = raw?.lowercased(), !lower.isEmpty else { return .sd }
        if lower.contains("2160") || lower == "4k" || lower == "uhd" { return .uhd }
        if lower.contains("1080") { return .p1080 }
        if lower.contains("720") { return .p720 }
        if lower.contains("480") { return .p480 }
        return .sd
    }

    static func videoCodec(_ raw: String) -> StreamVideoCodec {
        let lower = raw.lowercased()
        if lower.contains("265") || lower == "hevc" { return .hevc }
        if lower.contains("264") || lower == "avc" { return .avc }
        if lower.contains("av1") { return .av1 }
        if lower.contains("vp9") { return .vp9 }
        if lower.contains("mpeg") { return .mpeg2 }
        return .other
    }

    private static let hdrFormats: [(StreamRx, StreamHDR)] = [
        (.i(#"\bDV[+\-\s.]?HDR10\+?\b|\bDoVi[+\-\s.]?HDR10\+?\b|\bDolby[\.\s]?Vision[+\-\s.]?HDR10\+?\b"#), .dolbyVisionHDR10),
        (.i(#"\bDV\b|\bDoVi\b|\bDolby[\.\s]?Vision\b"#), .dolbyVision),
        (.i(#"\bHDR10\+\b"#), .hdr10Plus),
        (.i(#"\bHLG\b"#), .hlg),
        (.i(#"\bHDR10?\b|\bHDR\b"#), .hdr10),
    ]

    static func hdr(_ text: String) -> StreamHDR? {
        hdrFormats.first { $0.0.test(text) }?.1
    }

    private static let sources: [(StreamRx, StreamSourceKind)] = [
        (.i(#"\bHC[\s._\-]?(?:HDRip|HD[\s._\-]?Rip|CAM(?:Rip)?)\b"#), .cam),
        (.i(#"\b(?:HD|Clean|New|HQ|TS)[\s._\-]?CAM(?:Rip)?\b|\bCAM(?:Rip)?\b"#), .cam),
        (.i(#"\bHD[\s._\-]?TS\b|\bHDTS\b"#), .hdts),
        (.i(#"\bTELESYNC\b|\bTS[\s._\-]?Rip\b|\bPDVDRip\b|\bTS\b(?=[\s._\-]\d{3,4}[pi]\b)|(?<=\b(?:19|20)\d{2}[\s._\-])TS\b"#), .ts),
        (.i(#"\bTELECINE\b|\bHD[\s._\-]?TC\b|\bTC\b(?=[\s._\-]\d{3,4}[pi]\b)|(?<=\b(?:19|20)\d{2}[\s._\-])TC\b"#), .tc),
        (.i(#"\bSCREENER\b|\bDVDSCR\b|\bDVDScreener\b|\bBDSCR\b|\bWEB[\s._\-]?SCR\b|\bSCR\b"#), .scr),
        (.i(#"\bRemux\b"#), .remux),
        (.i(#"\bBluRay\b|\bBDRip\b|\bBRRip\b"#), .bluRay),
        (.i(#"\bWEB[\.\-]?DL\b"#), .webDL),
        (.i(#"\bWEBRip\b|\bWEB-Rip\b"#), .webRip),
        (.i(#"\bHDRip\b"#), .hdRip),
        (.i(#"\bDVDRip\b"#), .dvdRip),
        (.i(#"\bHDTV\b"#), .hdtv),
        (.i(#"\bWEB\b"#), .webDL),
    ]

    static func source(_ text: String) -> StreamSourceKind {
        sources.first { $0.0.test(text) }?.1 ?? .other
    }
}

enum StreamParserAudio {
    private static let codecs: [(StreamRx, StreamAudioCodec)] = [
        // First: "TrueHD Atmos" is Atmos, and TrueHD is only what carries it.
        (.i(#"\bAtmos\b"#), .atmos),
        (.i(#"\bTrueHD\b"#), .trueHD),
        (.i(#"\bDTS-HD\.?MA\b|\bDTS\.?HD\.?MA\b"#), .dtsHDMA),
        (.i(#"\bDTS\b"#), .dts),
        (.i(#"\bDDP?5?\.?1\+?\b|\bE-?AC3\b|\bDD\+\b"#), .ddPlus),
        (.i(#"\bAC3\b"#), .ac3),
        (.i(#"\bAAC\b"#), .aac),
        (.i(#"\bFLAC\b"#), .flac),
        (.i(#"\bOpus\b"#), .opus),
    ]
    private static let channels = StreamRx(#"\b(7\.1|5\.1|6\.1|2\.1|2\.0)\b"#)
    private static let bitDepth = StreamRx.i(#"\b(8|10|12)\s*bit\b"#)

    static func parse(_ text: String, _ ptt: StreamTitleFacts) -> StreamAudioInfo {
        var info = StreamAudioInfo()
        let named = codecs.filter { $0.0.test(text) }.map(\.1)
        info.codec = named.first ?? .other
        if info.codec == .atmos { info.carrier = named.first { $0 == .trueHD || $0 == .ddPlus } }
        if let label = channels.first(text)?[1] {
            info.channels = speakers(label)
        } else if let value = ptt.channels {
            let label = String(format: "%.1f", value)
            if ["7.1", "5.1", "6.1", "2.1", "2.0"].contains(label) {
                info.channels = speakers(label)
            } else {
                let count = Int(value)
                info.channels = (1...32).contains(count) ? count : 2
            }
        }
        info.bitDepth = bitDepth.first(text)?[1].flatMap { Int($0) } ?? ptt.bitDepth
        return info
    }

    private static func speakers(_ label: String) -> Int {
        switch label {
        case "7.1": return 8
        case "6.1": return 7
        case "5.1": return 6
        case "2.1": return 3
        default: return 2
        }
    }
}

/// Picks the line of an offer that is most likely the release or file name.
enum StreamFilenameLine {
    private static let glyphs = "👤👥💾📦⚡🌐📺🎬🔊📅⚙️🔗📂🧑‍💻🇬🇧🇺🇸🌍🕵️‍♂️🔑"
    private static let noise = StreamRx("^[\\s\(glyphs)]+|[\\s\(glyphs)]+$")
    private static let addonLead = StreamRx.i(#"^(?:torrentio|comet|mediafusion|aiostreams|knightcrawler|jackettio|torbox)\b"#)
    private static let qualityOnly = StreamRx.i(#"^(?:4k|1080p|720p|480p|sd|hd|hdr|dv|uhd)$"#)
    private static let glyphLead = StreamRx("^[\(glyphs)]")
    private static let labelLead = StreamRx.i(#"^(?:size|seeders?|peers?|languages?)\s*[:=]"#)
    private static let libraryLabel = StreamRx.i(#"^\[(?:RD|TB|AD|PM|DL)\+\]\s+\S+\s+library"#)
    private static let year = StreamRx(#"\b(?:19|20)\d{2}\b"#)
    private static let resNum = StreamRx.i(#"\b\d{3,4}p\b"#)
    private static let res4k = StreamRx.i(#"\b(?:4k|uhd|2160p)\b"#)
    private static let episode = StreamRx.i(#"\bS\d{1,2}E\d{1,3}\b"#)
    private static let source = StreamRx.i(#"\b(?:Blu[\.\-]?Ray|WEB[\.\-]?DL|WEBRip|HDRip|BDRip|HDTV|REMUX|Remux|HDCAM|TELESYNC|TELECINE|CAM|HDTS|DVDRip)\b"#)
    private static let codec = StreamRx.i(#"\b(?:x264|x265|HEVC|AVC|h264|h265|AV1|MPEG2|MPEG-2)\b"#)
    private static let container = StreamRx.i(#"\.(?:mkv|mp4|m4v|avi|ts)\b"#)

    static func lines(_ text: String) -> [String] {
        text.components(separatedBy: "\n").map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
    }

    static func extract(_ offer: StreamOffer) -> String {
        var best = ""
        var bestScore = -Double.infinity
        for raw in [offer.title, offer.behaviorHints?.filename, offer.description, offer.name] {
            guard let raw, !raw.isEmpty else { continue }
            for line in lines(raw) {
                let trimmed = noise.replacing(line).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                let value = score(trimmed)
                if value > bestScore { bestScore = value; best = trimmed }
            }
        }
        return best
    }

    private static func score(_ line: String) -> Double {
        if (line as NSString).length < 8 { return -100 }
        if addonLead.test(line) || qualityOnly.test(line) || glyphLead.test(line) { return -100 }
        if labelLead.test(line) || libraryLabel.test(line) { return -50 }

        let hasYear = year.test(line)
        let hasResolution = resNum.test(line) || res4k.test(line)
        let hasEpisode = episode.test(line)
        let hasSource = source.test(line)
        let hasCodec = codec.test(line)
        let hasContainer = container.test(line)
        let hasDots = line.filter { $0 == "." }.count >= 3
        if ![hasYear, hasResolution, hasEpisode, hasSource, hasCodec, hasContainer, hasDots].contains(true) { return -20 }

        var s = 0.0
        if (line as NSString).length >= 20 { s += 2 }
        if hasDots { s += 3 }
        if hasYear { s += 2 }
        if hasResolution { s += 2 }
        if hasEpisode { s += 3 }
        if hasSource { s += 3 }
        if hasCodec { s += 1 }
        if hasContainer { s += 2 }
        return s
    }
}

enum StreamParserMetadata {
    private static let containerRx = StreamRx.i(#"\.(mkv|mp4|m4v|avi|webm|mov|ts|wmv)\b"#)
    // Accepts thousands separators ("1,024 MB", European "1.234,56 GB", non-breaking spaces) and comma decimals ("2,91Gb").
    private static let sizePattern = #"((?<!\d)\d{1,3}(?:[\x{00a0}\x{202f}]\d{3})+(?:[.,]\d{1,2})?|(?<!\d)\d{1,3}(?:\.\d{3})+,\d{1,2}|(?<!\d)\d{1,3}(?:,\d{3})+(?:\.\d+)?|\d+(?:\.\d+|,\d{1,2})?)\s*(GB|MB|TB|GiB|MiB|TiB)\b"#
    private static let sizeRx = StreamRx.i(sizePattern)
    // The addon's own size field ("💾 1.07 GB") beats a rounded size inside the release name.
    private static let markedSizeRx = StreamRx.i("💾\\s*" + sizePattern)
    private static let seedersRx = StreamRx.i(#"(?:👥|👤|S:|seeds?:?|\bS\s*=\s*)\s*(\d+)"#)
    private static let animeHashRx = StreamRx.i(#"\[([0-9A-F]{8})\]"#)
    private static let repackRx = StreamRx.i(#"\bREPACK(\d+)?\b"#)
    private static let yearRangeRx = StreamRx(#"\b(19\d\d|20\d\d)[\-\.](19\d\d|20\d\d)\b"#)
    private static let discRx = StreamRx.i(#"\bDISC\s*(\d+)\b"#)
    private static let batchRx = StreamRx.i(#"\b(?:batch|season[\s\._]?pack)\b"#)
    // A bare season marks a pack, but anime names a single episode as "S3 - 01". A range after the
    // season ("S3 - 01 ~ 12") is still a pack.
    private static let seasonAloneRx = StreamRx.i(#"\b(complete|season[\s\.]?pack|s\d{1,2}\b(?!e)(?![\s._]+[-–][\s._]+\d{1,4}(?:v\d)?\b(?!\s*(?:[-~]|to)\s*\d)))\b"#)
    private static let episodeRangeRx = StreamRx(#"\b(\d{1,4})\s*[-~]\s*(\d{1,4})\b"#)
    private static let editionRx = StreamRx.i(#"\b(IMAX|EXTENDED|DIRECTORS?[.\s]?CUT|THEATRICAL|UNRATED|UNCUT|REMASTERED|RESTORATION|CRITERION|OPEN[.\s]?MATTE|HYBRID)\b"#)
    private static let qualityStopRx = StreamRx.i(#"\.(?:480p|576p|720p|1080p|1440p|2160p|4k|uhd|hdr|hdr10|dv|dovi|bluray|bdrip|brrip|web[\.\-]?dl|webrip|hdrip|hdtv|remux|cam|ts|hdts|tc|scr|x264|x265|hevc|avc|h\.?264|h\.?265|av1|aac|ac3|ddp?|eac3|dts|truehd|atmos|flac|opus|10bit|8bit|repack|proper|extended|directors?|imax|hybrid|hdr10\+|repack\d?|multi|dual|dubbed|sub|subbed|complete|amzn|nf|hulu|max|atvp|dsnp)"#)
    private static let leadSeparators = StreamRx(#"^[\.\-_\s]+"#)
    private static let separators = StreamRx(#"[\.\-_]+"#)
    private static let spaces = StreamRx(#"\s+"#)
    private static let badEpisodeTitle = StreamRx.i(#"^(?:e\d+|episode|hdtv|webrip)$"#)
    private static let editionSeparators = StreamRx(#"[\.\s]+"#)
    private static let commaThousands = StreamRx(#",\d{3}"#)

    static func episodeTitle(_ filename: String, season: Int?, episode: Int?) -> String? {
        guard let season, let episode else { return nil }
        let code = String(format: "S%02dE%02d", season, episode)
        guard let range = filename.uppercased().range(of: code) else { return nil }
        let offset = filename.uppercased().distance(from: filename.uppercased().startIndex, to: range.upperBound)
        guard offset <= filename.count else { return nil }
        var after = leadSeparators.replacing(String(filename.dropFirst(offset)))
        if let stop = qualityStopRx.first(after), stop.location > 0 { after = after.streamPrefix(utf16: stop.location) }
        let cleaned = spaces.replacing(separators.replacing(after, with: " "), with: " ").trimmingCharacters(in: .whitespaces)
        if cleaned.count < 2 || cleaned.count > 80 || badEpisodeTitle.test(cleaned) { return nil }
        return cleaned
    }

    static func container(filenameHint: String?, filenameLine: String, text: String) -> StreamContainer? {
        for candidate in [filenameHint, filenameLine, text] {
            guard let candidate, !candidate.isEmpty, let ext = containerRx.first(candidate)?[1] else { continue }
            return StreamContainer(rawValue: ext.lowercased())
        }
        return nil
    }

    private static func sizeNumber(_ text: String) -> Double? {
        let raw = text.filter { $0 != "\u{00a0}" && $0 != "\u{202f}" }
        if raw.count != text.count { return Double(raw.replacingOccurrences(of: ",", with: ".")) }
        if raw.contains("."), let comma = raw.firstIndex(of: ","), let dot = raw.firstIndex(of: "."), comma > dot {
            return Double(raw.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: "."))
        }
        if commaThousands.test(raw) { return Double(raw.replacingOccurrences(of: ",", with: "")) }
        return Double(raw.replacingOccurrences(of: ",", with: "."))
    }

    static func size(_ text: String, hint: Int64?) -> Int64? {
        if let hint, hint > 0 { return hint }
        guard let m = markedSizeRx.first(text) ?? sizeRx.first(text),
              let raw = m[1], let n = sizeNumber(raw), let unit = m[2]?.lowercased() else { return nil }
        let multiplier: Double
        if unit.hasPrefix("t") { multiplier = 1_099_511_627_776 }
        else if unit.hasPrefix("g") { multiplier = 1_073_741_824 }
        else if unit.hasPrefix("m") { multiplier = 1_048_576 }
        else { return nil }
        let bytes = (n * multiplier).rounded()
        return bytes < 9e18 ? Int64(bytes) : nil
    }

    static func seeders(_ text: String) -> Int? {
        seedersRx.first(text)?[1].flatMap { Int($0) }
    }

    static func edition(_ text: String, _ ptt: StreamTitleFacts) -> String? {
        if ptt.extended { return "EXTENDED" }
        if ptt.unrated { return "UNRATED" }
        if ptt.theatrical { return "THEATRICAL" }
        if ptt.uncut { return "UNCUT" }
        if ptt.remastered { return "REMASTERED" }
        if ptt.criterion { return "CRITERION" }
        if ptt.openMatte { return "OPEN MATTE" }
        guard let found = editionRx.first(text)?[1] else { return nil }
        return editionSeparators.replacing(found.uppercased(), with: " ")
    }

    static func yearRange(_ text: String) -> [Int]? {
        guard let m = yearRangeRx.first(text), let a = m[1].flatMap({ Int($0) }), let b = m[2].flatMap({ Int($0) }) else { return nil }
        return b - a > 0 && b - a < 30 ? [a, b] : nil
    }

    private static func hasBatchMarker(_ text: String) -> Bool {
        if batchRx.test(text) { return true }
        guard let m = episodeRangeRx.first(text), let lo = m[1].flatMap({ Int($0) }), let hi = m[2].flatMap({ Int($0) }) else { return false }
        return hi - lo >= 2 && hi <= 999
    }

    static func seasonPack(_ text: String, _ ptt: StreamTitleFacts, releaseName: String) -> Bool {
        if ptt.episode != nil { return false }
        if ptt.season != nil { return seasonAloneRx.test(text) }
        return hasBatchMarker(releaseName.isEmpty ? text : releaseName)
    }

    static func disc(_ text: String) -> Int? {
        discRx.first(text)?[1].flatMap { Int($0) }
    }

    static func repackIteration(_ text: String, _ ptt: StreamTitleFacts) -> Int {
        guard let m = repackRx.first(text) else { return ptt.repack ? 1 : 0 }
        return m[1].flatMap { Int($0) } ?? 1
    }

    static func animeHash(_ text: String) -> String? {
        animeHashRx.first(text)?[1]?.uppercased()
    }

    static func scamScore(source: StreamSourceKind, resolution: StreamResolution, size: Int64?) -> Int {
        var s = 0
        if let size {
            if resolution == .uhd && size < 5 * 1_073_741_824 { s += 3 }
            if resolution == .p1080 && size < 700 * 1_048_576 { s += 3 }
            if resolution == .p720 && size < 250 * 1_048_576 { s += 3 }
            if resolution == .sd && size < 250 * 1_048_576 { s += 3 }
        }
        if resolution == .sd && source == .other { s += 2 }
        return s
    }
}
