import Foundation

/// An immutable, trimmed guide for one playlist: programmes per XMLTV channel id, sorted and de-overlapped,
/// plus the indexes used to match playlist channels to guide channels.
final class IPTVEPGIndex: Sendable {
    let byChannel: [String: [IPTVProgramme]]
    let channelMeta: [String: IPTVEPGChannelMeta]
    /// `nameKey` of a guide channel's display name or id → guide channel id.
    let nameIndex: [String: String]
    let fetchedAt: Date
    /// The guide addresses this index was built from, joined with "|".
    let signature: String
    let programmeCount: Int

    var isEmpty: Bool { byChannel.isEmpty }

    /// From parser output: sorts each channel and collapses overlapping entries.
    convenience init(programmes: [String: [IPTVProgramme]], channelMeta: [String: IPTVEPGChannelMeta], fetchedAt: Date, signature: String) {
        self.init(sanitized: programmes.mapValues(Self.sanitize), channelMeta: channelMeta, fetchedAt: fetchedAt, signature: signature)
    }

    init(sanitized: [String: [IPTVProgramme]], channelMeta: [String: IPTVEPGChannelMeta], fetchedAt: Date, signature: String) {
        byChannel = sanitized.filter { !$0.value.isEmpty }
        self.channelMeta = channelMeta
        self.fetchedAt = fetchedAt
        self.signature = signature
        programmeCount = byChannel.values.reduce(0) { $0 + $1.count }
        // Display names first, then raw ids; sorted so a name shared by two guide channels resolves the same way every run.
        var names: [String: String] = [:]
        let ids = byChannel.keys.sorted()
        for id in ids {
            guard let name = channelMeta[id]?.displayName else { continue }
            let key = Self.nameKey(name)
            if !key.isEmpty, names[key] == nil { names[key] = id }
        }
        for id in ids {
            let key = Self.nameKey(id)
            if !key.isEmpty, names[key] == nil { names[key] = id }
        }
        nameIndex = names
    }

    // MARK: Matching

    /// Comparison key for names: ASCII letters and digits lowercased, or the folded Arabic spelling without spaces.
    static func nameKey(_ value: String) -> String {
        if IPTVText.hasArabic(value) { return IPTVText.normalizeArabic(value).replacingOccurrences(of: " ", with: "") }
        return IPTVText.alnum(value)
    }

    private static let noiseWords: Set<String> = [
        "hd", "fhd", "uhd", "4k", "sd", "raw", "alt", "backup", "channel", "channels", "network", "tv", "the", "and",
        "of", "for", "us", "usa", "uk", "ca", "mx", "br", "am", "fm",
    ]

    private static func tokenize(_ name: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        func flush() {
            guard !current.isEmpty else { return }
            if (current.count >= 2 || current.allSatisfy(\.isNumber)) && !noiseWords.contains(current) { tokens.append(current) }
            current = ""
        }
        for scalar in name.lowercased().unicodeScalars {
            if (scalar.value >= 97 && scalar.value <= 122) || (scalar.value >= 48 && scalar.value <= 57) { current.unicodeScalars.append(scalar) }
            else { flush() }
        }
        flush()
        return tokens
    }

    private static let idSeparators = IPTVRegex(#"[._\-:]+"#)
    private static let camelBoundary = IPTVRegex(#"([a-z])([A-Z])"#)
    private static let acronymBoundary = IPTVRegex(#"([A-Z]+)([A-Z][a-z])"#)

    /// "BBCOne.uk" → "BBC One uk".
    private static func splitTvgID(_ id: String) -> String {
        var s = idSeparators.replacing(id, with: " ")
        s = camelBoundary.replacing(s, with: "$1 $2")
        return acronymBoundary.replacing(s, with: "$1 $2")
    }

    /// The guide channel id whose programmes belong to `channel`, by upstream's rules:
    /// an exact tvg-id match wins; when several playlist channels share that tvg-id (providers reuse one id for
    /// regional variants), it only counts if every word of the id also appears in the channel name; channels
    /// without a usable tvg-id fall back to a display-name match.
    func key(for channel: IPTVChannel, tvgCounts: [String: Int]) -> String? {
        guard let tvgID = channel.tvgID, byChannel[tvgID] != nil else { return nameFallback(channel) }
        if (tvgCounts[tvgID] ?? 0) <= 1 { return tvgID }
        let idTokens = Self.tokenize(Self.splitTvgID(tvgID))
        guard !idTokens.isEmpty else { return nil }
        let nameTokens = Set(Self.tokenize(channel.name))
        let nameAlnum = IPTVText.alnum(channel.name)
        for token in idTokens {
            if nameTokens.contains(token) { continue }
            if token.count >= 4, nameAlnum.contains(token) { continue }
            return nil
        }
        return tvgID
    }

    private func nameFallback(_ channel: IPTVChannel) -> String? {
        let key = Self.nameKey(channel.name)
        if key.count >= 3, let id = nameIndex[key], byChannel[id] != nil { return id }
        // Xtream short-EPG entries for channels without a tvg-id are stored under the channel id.
        return byChannel[channel.id] != nil ? channel.id : nil
    }

    // MARK: Programmes

    /// Merged guides list the same programme twice or with slightly different times; overlapping entries would
    /// stack in the grid, so each run of overlaps collapses to its longest member.
    static func sanitize(_ programmes: [IPTVProgramme]) -> [IPTVProgramme] {
        let sorted = programmes.filter { $0.end > $0.start }.sorted { $0.start != $1.start ? $0.start < $1.start : $0.end > $1.end }
        var out: [IPTVProgramme] = []
        out.reserveCapacity(sorted.count)
        for programme in sorted {
            guard let last = out.last, programme.start < last.end else { out.append(programme); continue }
            if programme.duration > last.duration { out[out.count - 1] = programme }
        }
        return out
    }

    /// Binary search for what is on at `date` and what follows.
    static func find(in programmes: [IPTVProgramme], at date: Date) -> (current: IPTVProgramme?, next: IPTVProgramme?) {
        var low = 0, high = programmes.count - 1
        while low <= high {
            let mid = (low + high) >> 1
            let programme = programmes[mid]
            if date < programme.start { high = mid - 1 }
            else if date >= programme.end { low = mid + 1 }
            else { return (programme, mid + 1 < programmes.count ? programmes[mid + 1] : nil) }
        }
        return (nil, low < programmes.count ? programmes[low] : nil)
    }

    /// Programmes overlapping `from`…`to`.
    static func slice(_ programmes: [IPTVProgramme], from: Date, to: Date) -> ArraySlice<IPTVProgramme> {
        var low = 0, high = programmes.count
        while low < high {
            let mid = (low + high) >> 1
            if programmes[mid].end <= from { low = mid + 1 } else { high = mid }
        }
        var end = low
        while end < programmes.count, programmes[end].start < to { end += 1 }
        return programmes[low..<end]
    }

    /// A copy with other programmes merged in (used to add Xtream short-EPG rows).
    func merging(_ extra: [String: [IPTVProgramme]], fetchedAt: Date) -> IPTVEPGIndex {
        var merged = byChannel
        for (key, list) in extra where merged[key] == nil { merged[key] = Self.sanitize(list) }
        return IPTVEPGIndex(sanitized: merged, channelMeta: channelMeta, fetchedAt: fetchedAt, signature: signature)
    }
}
