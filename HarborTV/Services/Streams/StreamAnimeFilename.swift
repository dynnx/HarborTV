import Foundation

/// The anime pass: fansub releases put the group first, number episodes absolutely ("- 07") and append a CRC,
/// none of which a scene-title parser reads. Runs only for anime requests and overrides what it finds.
enum StreamAnimeFilename {
    struct Fields {
        var title: String?
        var episode: Int?
        var episodeTitle: String?
        var season: Int?
        var year: Int?
        var releaseGroup: String?
        var resolution: StreamResolution?
        var checksum: String?
        var isBatch = false
    }

    private static let videoLine = StreamRx.i(#"\.(mkv|mp4|m4v|avi|webm|mov|ts|wmv)\b"#)
    private static let extensionTail = StreamRx.i(#"\.(mkv|mp4|m4v|avi|webm|mov|ts|wmv)$"#)
    private static let groupHead = StreamRx(#"^\[([^\]]+)\]\s*"#)
    private static let resolution = StreamRx.i(#"\b(2160p|1080p|720p|480p|4k|uhd)\b"#)
    private static let hash = StreamRx(#"\[([0-9A-Fa-f]{8})\]"#)
    private static let seasonEpisode = StreamRx(#"\b[Ss](\d{1,2})[\s._-]?[Ee](\d{1,4})\b"#)
    private static let seasonOnly = StreamRx.i(#"\b(?:Season|S)[\s._-]?(\d{1,2})\b"#)
    private static let year = StreamRx(#"(?:^|[^\d])((?:19|20)\d{2})(?:[^\d]|$)"#)
    private static let groupTail = StreamRx.i(#"-([A-Za-z0-9_]+)(?:\.[a-z0-9]{2,4})?$"#)
    private static let looseEpisode = StreamRx.i(#"(?:^|[\s._-])(?:Ep?(?:isode)?[\s._-]?)?(\d{1,4})(?:v\d)?(?=\s*(?:\[|\(|$|[\s._-]))"#)
    private static let batch = StreamRx.i(#"\b(?:BATCH|COMPLETE|SEASON\s*PACK)\b"#)
    private static let range = StreamRx(#"\b(\d{1,4})\s*[-~]\s*(\d{1,4})\b"#)
    private static let brackets = StreamRx(#"\[[^\]]*\]"#)
    private static let parens = StreamRx(#"\([^)]*\)"#)
    private static let spaces = StreamRx(#"\s+"#)
    private static let bracketEpisode = StreamRx.i(#"\[(\d{1,3})(?:v\d)?\]"#)
    private static let dashEpisode = StreamRx(#"\s-\s(\d{1,4})(?:v\d)?(?:\s|$)"#)
    private static let dotsAndUnderscores = StreamRx(#"[._]+"#)
    private static let digitsOnly = StreamRx(#"^\d+$"#)
    private static let groupStrip = StreamRx(#"[^A-Z0-9]"#)

    static func enhance(_ facts: inout ParsedStreamFacts, offer: StreamOffer) {
        let filename = primaryFilename(offer)
        guard !filename.isEmpty else { return }
        let r = parse(filename)
        if let title = r.title { facts.parsedTitle = title }
        if let episode = r.episode { facts.episode = episode }
        if let episodeTitle = r.episodeTitle { facts.episodeTitle = episodeTitle }
        if let season = r.season { facts.season = season }
        if let year = r.year { facts.year = year }
        if let group = r.releaseGroup, !group.isEmpty {
            facts.releaseGroup = group
            facts.releaseGroupNormalized = groupStrip.replacing(group.uppercased())
        }
        if let resolution = r.resolution { facts.resolution = resolution }
        if let checksum = r.checksum { facts.animeHash = checksum }
        if r.isBatch { facts.seasonPack = true }
    }

    private static func primaryFilename(_ offer: StreamOffer) -> String {
        if let hint = offer.behaviorHints?.filename { return hint }
        for block in [offer.title, offer.description, offer.name] {
            guard let block, !block.isEmpty else { continue }
            for line in StreamFilenameLine.lines(block) {
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if videoLine.test(trimmed) { return trimmed }
            }
        }
        return offer.title ?? offer.name ?? ""
    }

    static func parse(_ raw: String) -> Fields {
        var out = Fields()
        var working = extensionTail.replacing(raw)
        if let head = groupHead.first(working) {
            out.releaseGroup = head[1]?.trimmingCharacters(in: .whitespaces)
            working = String((working as NSString).substring(from: head.end))
        }
        if let m = hash.first(working) {
            out.checksum = m[1]?.uppercased()
            if let range = working.range(of: m.text) { working.replaceSubrange(range, with: " ") }
        }
        if let m = resolution.first(working) { out.resolution = StreamParser.resolution(m[1]) }
        if let y = year.first(working)?[1].flatMap({ Int($0) }), (1900...2100).contains(y) { out.year = y }
        if let m = seasonEpisode.first(working) {
            out.season = m[1].flatMap { Int($0) }
            out.episode = m[2].flatMap { Int($0) }
        } else if let m = seasonOnly.first(working) {
            out.season = m[1].flatMap { Int($0) }
        }
        let stripped = spaces.replacing(parens.replacing(brackets.replacing(working, with: " "), with: " "), with: " ")
            .trimmingCharacters(in: .whitespaces)
        if out.episode == nil { out.episode = bracketEpisode.first(working)?[1].flatMap { Int($0) } }
        if out.episode == nil {
            if let m = dashEpisode.first(stripped) { out.episode = m[1].flatMap { Int($0) } }
            else if let m = looseEpisode.first(stripped) { out.episode = m[1].flatMap { Int($0) } }
        }
        if out.releaseGroup == nil, let tail = groupTail.first(working)?[1], !digitsOnly.test(tail) {
            out.releaseGroup = tail
        }
        if batch.test(working) {
            out.isBatch = true
        } else if let m = range.first(stripped), let lo = m[1].flatMap({ Int($0) }), let hi = m[2].flatMap({ Int($0) }),
                  hi - lo >= 2, hi <= 999 {
            out.isBatch = true
        }
        out.title = title(stripped, out)
        out.episodeTitle = episodeTitle(stripped, out)
        return out
    }

    private static func title(_ stripped: String, _ fields: Fields) -> String? {
        var s = stripped
        if let episode = fields.episode,
           let m = StreamRx("\\s-\\s0*\(episode)(?:v\\d)?(?:\\s|$)").first(s), m.location > 0 {
            s = s.streamPrefix(utf16: m.location)
        }
        if let m = seasonEpisode.first(s), let range = s.range(of: m.text) { s.replaceSubrange(range, with: " ") }
        if let m = seasonOnly.first(s), let range = s.range(of: m.text) { s.replaceSubrange(range, with: " ") }
        if let m = resolution.first(s), let range = s.range(of: m.text) { s.replaceSubrange(range, with: " ") }
        s = extensionTail.replacing(s)
        s = spaces.replacing(dotsAndUnderscores.replacing(s, with: " "), with: " ").trimmingCharacters(in: .whitespaces)
        return s.count < 2 ? nil : s
    }

    private static func episodeTitle(_ stripped: String, _ fields: Fields) -> String? {
        guard let episode = fields.episode,
              let m = StreamRx("\\s-\\s0*\(episode)(?:v\\d)?\\s+-\\s+(.+)").first(stripped), let rest = m[1] else { return nil }
        let title = (rest.components(separatedBy: " [").first ?? rest).trimmingCharacters(in: .whitespaces)
        return title.count < 2 ? nil : title
    }
}
