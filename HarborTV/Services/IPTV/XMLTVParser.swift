import Foundation

struct IPTVEPGChannelMeta: Hashable, Sendable {
    var displayName: String?
    var icon: String?
}

/// Streaming XMLTV reader.
///
/// Guides run to hundreds of megabytes, almost all of it programmes the viewer will never see (other
/// channels, last week, next week). The reader therefore scans the byte stream for complete `<channel>` and
/// `<programme>` elements, decides from the opening tag alone whether a programme is wanted (time window and
/// channel), and only hands the survivors to Foundation's event-based `XMLParser`. Memory stays bounded by
/// one element, a malformed element costs only itself, and nothing touches the main actor.
final class XMLTVParser {
    struct Filter: Sendable {
        /// Programmes that end before this or start after `windowEnd` are dropped.
        var windowStart: Date
        var windowEnd: Date
        /// tvg-ids of the playlist's channels; nil keeps every channel.
        var tvgIDs: Set<String>?
        /// `IPTVEPGIndex.nameKey` of the playlist's channel names, for guides matched by display name.
        var nameKeys: Set<String> = []
        /// Stop collecting past this many programmes; a guard against unbounded guides.
        var maxProgrammes = 600_000

        /// The window Harbor keeps: a day back (more when channels declare a deeper archive, up to a week) and two days ahead.
        static func window(around now: Date = Date(), archiveDays: Double = 0) -> (Date, Date) {
            let past = max(24 * 3600, min(archiveDays, 7) * 86_400)
            return (now.addingTimeInterval(-past), now.addingTimeInterval(48 * 3600))
        }
    }

    struct Output: Sendable {
        /// Programmes per XMLTV channel id, in file order (not yet sorted).
        var programmes: [String: [IPTVProgramme]]
        var channels: [String: IPTVEPGChannelMeta]
        var programmeCount: Int
        /// Every channel the guide lists, also the ones no playlist channel matched, for matching one by hand.
        var directory: [IPTVGuideChannel] = []
    }

    private let filter: Filter
    private var buffer: [UInt8] = []
    private var programmes: [String: [IPTVProgramme]] = [:]
    private var channels: [String: IPTVEPGChannelMeta] = [:]
    private var wanted: [String: Bool] = [:]
    private var kept = 0
    private let now = Date()
    /// What is on now on the channels that are not kept, to tell them apart in the match list.
    private var samples: [String: String] = [:]
    private var prolog: Data?
    private var sawProlog = false
    private let element = ElementReader()

    init(filter: Filter) { self.filter = filter }

    // MARK: Feeding

    func consume(_ chunk: UnsafeBufferPointer<UInt8>) {
        buffer.append(contentsOf: chunk)
        if !sawProlog, buffer.count >= 200 { readProlog() }
        scan(final: false)
    }

    func consume(_ data: Data) {
        data.withUnsafeBytes { consume($0.bindMemory(to: UInt8.self)) }
    }

    func finish() -> Output {
        if !sawProlog { readProlog() }
        scan(final: true)
        buffer.removeAll()
        // Channels may be declared after their programmes; settle the name-matched ones now that every name is known.
        if filter.tvgIDs != nil {
            programmes = programmes.filter { isWanted($0.key) }
        }
        let meta = channels.filter { programmes[$0.key] != nil }
        return Output(programmes: programmes, channels: meta, programmeCount: programmes.values.reduce(0) { $0 + $1.count },
                      directory: directory())
    }

    private func directory() -> [IPTVGuideChannel] {
        Set(channels.keys).union(samples.keys).union(programmes.keys).map { id in
            IPTVGuideChannel(id: id, name: channels[id]?.displayName, sample: samples[id] ?? programmes[id]?.first { $0.isLive(at: now) }?.title)
        }
        .sorted { ($0.name ?? $0.id).localizedCaseInsensitiveCompare($1.name ?? $1.id) == .orderedAscending }
    }

    /// Parse a guide that is already in memory (gzip detected automatically).
    static func parse(_ data: Data, filter: Filter) throws -> Output {
        let parser = XMLTVParser(filter: filter)
        if IPTVGunzip.isGzip(data) {
            try IPTVGunzip().inflate(data) { parser.consume($0) }
        } else {
            parser.consume(data)
        }
        return parser.finish()
    }

    /// Download and parse a guide, inflating gzip on the fly. Upstream's limits apply: 200 MB of transfer, 30 s stall.
    static func download(_ address: String, userAgent: String?, filter: Filter) async throws -> Output {
        guard let url = URL(string: address) else { throw IPTVError("Bad guide address.") }
        let parser = XMLTVParser(filter: filter)
        var gunzip: IPTVGunzip?
        var first = true
        for try await chunk in IPTVNet.chunks(url, userAgent: userAgent, accept: IPTVNet.xmltvAccept, totalTimeout: 1800,
                                               maxBytes: 200 * 1024 * 1024, what: "EPG") {
            if first {
                first = false
                if IPTVGunzip.isGzip(chunk) { gunzip = try IPTVGunzip() }
            }
            if let gunzip { try gunzip.inflate(chunk) { parser.consume($0) } } else { parser.consume(chunk) }
            try Task.checkCancellation()
        }
        return parser.finish()
    }

    // MARK: Scanning

    private static let channelOpen = Array("<channel".utf8)
    private static let channelClose = Array("</channel>".utf8)
    private static let programmeOpen = Array("<programme".utf8)
    private static let programmeClose = Array("</programme>".utf8)
    /// An element that never closes is dropped once it has swallowed this much.
    private static let maxElement = 1 << 20

    private func scan(final: Bool) {
        var consumed = 0
        buffer.withUnsafeBufferPointer { bytes in
            var cursor = 0
            let count = bytes.count
            while cursor < count {
                guard let open = Self.find(UInt8(ascii: "<"), in: bytes, from: cursor) else { consumed = count; return }
                // Which element starts here? Anything else (<tv>, <title> of a skipped block …) is stepped over.
                let isProgramme = Self.matches(bytes, at: open, Self.programmeOpen)
                let isChannel = !isProgramme && Self.matches(bytes, at: open, Self.channelOpen)
                guard isProgramme || isChannel else {
                    // Not enough bytes yet to tell "<programme" from a shorter tag.
                    if count - open < Self.programmeOpen.count + 1, !final { consumed = open; return }
                    cursor = open + 1
                    continue
                }
                guard let tagEnd = Self.find(UInt8(ascii: ">"), in: bytes, from: open) else { consumed = open; return }
                let closing = isProgramme ? Self.programmeClose : Self.channelClose
                let blockEnd: Int
                if bytes[tagEnd - 1] == UInt8(ascii: "/") {
                    blockEnd = tagEnd + 1
                } else if let close = Self.find(closing, in: bytes, from: tagEnd) {
                    blockEnd = close + closing.count
                } else {
                    if count - open > Self.maxElement { cursor = tagEnd + 1; continue }
                    consumed = open
                    return
                }
                let block = UnsafeBufferPointer(rebasing: bytes[open..<blockEnd])
                let tag = UnsafeBufferPointer(rebasing: bytes[open..<tagEnd])
                if isProgramme { handleProgramme(block, tag: tag) } else { handleChannel(block, tag: tag) }
                cursor = blockEnd
            }
            consumed = count
        }
        if consumed >= buffer.count { buffer.removeAll(keepingCapacity: true) }
        else if consumed > 0 { buffer.removeFirst(consumed) }
    }

    private func handleChannel(_ block: UnsafeBufferPointer<UInt8>, tag: UnsafeBufferPointer<UInt8>) {
        guard let id = Self.attribute("id", in: tag), !id.isEmpty else { return }
        guard let fields = element.read(block, prolog: prolog) else {
            if channels[id] == nil { channels[id] = IPTVEPGChannelMeta() }
            return
        }
        if channels[id] != nil, fields.displayName == nil, fields.icon == nil { return }
        channels[id] = IPTVEPGChannelMeta(displayName: fields.displayName, icon: fields.icon)
        wanted[id] = nil
    }

    private func handleProgramme(_ block: UnsafeBufferPointer<UInt8>, tag: UnsafeBufferPointer<UInt8>) {
        guard kept < filter.maxProgrammes,
              let startText = Self.attribute("start", in: tag), let stopText = Self.attribute("stop", in: tag),
              let start = Self.time(startText), let end = Self.time(stopText), end > start,
              end > filter.windowStart, start < filter.windowEnd,
              let channel = Self.attribute("channel", in: tag), !channel.isEmpty else { return }
        // A guide that has declared no channels yet may declare them after its programmes: keep those provisionally
        // and settle in `finish`. Once declarations exist, an id is judged on what is known about it.
        if filter.tvgIDs != nil, !channels.isEmpty, !isWanted(channel) {
            if samples[channel] == nil, start <= now, now < end { samples[channel] = element.read(block, prolog: prolog)?.title ?? "" }
            return
        }
        guard let fields = element.read(block, prolog: prolog) else { return }
        programmes[channel, default: []].append(IPTVProgramme(
            channelKey: channel, title: fields.title ?? "Untitled", summary: fields.summary, category: fields.category,
            icon: fields.icon, start: start, end: end))
        kept += 1
    }

    private func isWanted(_ channel: String) -> Bool {
        if let known = wanted[channel] { return known }
        guard let ids = filter.tvgIDs else { return true }
        var verdict = ids.contains(channel)
        if !verdict, let name = channels[channel]?.displayName { verdict = filter.nameKeys.contains(IPTVEPGIndex.nameKey(name)) }
        if !verdict { verdict = filter.nameKeys.contains(IPTVEPGIndex.nameKey(channel)) }
        wanted[channel] = verdict
        return verdict
    }

    /// Elements are parsed one at a time without the document prolog, so a declared non-UTF-8 encoding is re-attached.
    private func readProlog() {
        sawProlog = true
        let head = String(decoding: buffer.prefix(200), as: UTF8.self)
        guard head.hasPrefix("<?xml") || head.hasPrefix("\u{FEFF}<?xml"),
              let match = head.range(of: #"encoding\s*=\s*["']([^"']+)["']"#, options: .regularExpression) else { return }
        let declaration = head[match]
        guard let quote = declaration.firstIndex(where: { $0 == "\"" || $0 == "'" }) else { return }
        let encoding = declaration[declaration.index(after: quote)...].dropLast()
        let lower = encoding.lowercased()
        if lower != "utf-8" && lower != "utf8" {
            prolog = Data("<?xml version=\"1.0\" encoding=\"\(encoding)\"?>".utf8)
        }
    }

    // MARK: Bytes

    private static func find(_ byte: UInt8, in bytes: UnsafeBufferPointer<UInt8>, from: Int) -> Int? {
        guard from < bytes.count, let base = bytes.baseAddress,
              let hit = memchr(base + from, Int32(byte), bytes.count - from) else { return nil }
        return base.distance(to: hit.assumingMemoryBound(to: UInt8.self))
    }

    private static func find(_ needle: [UInt8], in bytes: UnsafeBufferPointer<UInt8>, from: Int) -> Int? {
        guard from < bytes.count, let base = bytes.baseAddress,
              let hit = needle.withUnsafeBufferPointer({ memmem(base + from, bytes.count - from, $0.baseAddress, $0.count) }) else { return nil }
        return base.distance(to: hit.assumingMemoryBound(to: UInt8.self))
    }

    /// True when `name` starts at `index` and is followed by whitespace, ">" or "/" (so "<channel" is not "<channels").
    private static func matches(_ bytes: UnsafeBufferPointer<UInt8>, at index: Int, _ name: [UInt8]) -> Bool {
        guard index + name.count < bytes.count else { return false }
        for offset in 0..<name.count where bytes[index + offset] != name[offset] { return false }
        let next = bytes[index + name.count]
        return next == 32 || next == 62 || next == 47 || (next >= 9 && next <= 13)
    }

    /// Value of `name="…"` (or single-quoted) in an opening tag, with the basic entities decoded.
    private static func attribute(_ name: String, in tag: UnsafeBufferPointer<UInt8>) -> String? {
        let needle = Array(name.utf8)
        var cursor = 0
        while let hit = find(needle, in: tag, from: cursor) {
            cursor = hit + needle.count
            guard hit > 0, tag[hit - 1] == 32 || (tag[hit - 1] >= 9 && tag[hit - 1] <= 13) else { continue }
            var index = cursor
            while index < tag.count, tag[index] == 32 { index += 1 }
            guard index < tag.count, tag[index] == UInt8(ascii: "=") else { continue }
            index += 1
            while index < tag.count, tag[index] == 32 { index += 1 }
            guard index < tag.count, tag[index] == UInt8(ascii: "\"") || tag[index] == UInt8(ascii: "'") else { continue }
            let quote = tag[index]
            guard let end = find(quote, in: tag, from: index + 1) else { return nil }
            let value = String(decoding: UnsafeBufferPointer(rebasing: tag[(index + 1)..<end]), as: UTF8.self)
            return value.contains("&") ? decodeEntities(value) : value
        }
        return nil
    }

    private static func decodeEntities(_ value: String) -> String {
        value.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    /// XMLTV time: "YYYYMMDDhhmm[ss] [+hhmm]". Without an offset the time is UTC.
    static func time(_ text: String) -> Date? {
        var digits: [Int] = []
        digits.reserveCapacity(14)
        var iterator = text.utf8.makeIterator()
        var pending: UInt8?
        while digits.count < 14, let byte = iterator.next() {
            if byte >= 48 && byte <= 57 { digits.append(Int(byte) - 48) } else { pending = byte; break }
        }
        guard digits.count >= 12 else { return nil }
        func number(_ from: Int, _ length: Int) -> Int { digits[from..<(from + length)].reduce(0) { $0 * 10 + $1 } }
        let year = number(0, 4), month = number(4, 2), day = number(6, 2)
        let hour = number(8, 2), minute = number(10, 2), second = digits.count >= 14 ? number(12, 2) : 0
        guard (1...12).contains(month), (1...31).contains(day) else { return nil }

        var offsetMinutes = 0
        var byte = pending ?? iterator.next()
        while let b = byte, b == 32 || b == 9 { byte = iterator.next() }
        if let sign = byte, sign == UInt8(ascii: "+") || sign == UInt8(ascii: "-") {
            var zone: [Int] = []
            while zone.count < 4, let b = iterator.next(), b >= 48, b <= 57 { zone.append(Int(b) - 48) }
            if zone.count == 4 {
                offsetMinutes = (zone[0] * 10 + zone[1]) * 60 + zone[2] * 10 + zone[3]
                if sign == UInt8(ascii: "-") { offsetMinutes = -offsetMinutes }
            }
        }
        // Days since 1970-01-01 in the proleptic Gregorian calendar (no Calendar: this runs per programme).
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yearOfEra = y - era * 400
        let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        let days = era * 146_097 + dayOfEra - 719_468
        let seconds = days * 86_400 + hour * 3600 + minute * 60 + second - offsetMinutes * 60
        return Date(timeIntervalSince1970: TimeInterval(seconds))
    }
}

/// Reads the handful of child values Harbor keeps from one `<channel>` or `<programme>` element.
private final class ElementReader: NSObject, XMLParserDelegate {
    struct Fields {
        var title: String?
        var summary: String?
        var category: String?
        var icon: String?
        var displayName: String?
    }

    /// Guide descriptions can run to pages; a TV detail panel shows a paragraph.
    private static let summaryLimit = 600

    private var fields = Fields()
    private var capturing: String?
    private var text = ""
    private var depth = 0

    func read(_ block: UnsafeBufferPointer<UInt8>, prolog: Data?) -> Fields? {
        fields = Fields(); capturing = nil; text = ""; depth = 0
        var data = prolog ?? Data()
        data.append(block)
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.shouldResolveExternalEntities = false
        // A parse error late in the element still leaves the fields read so far; only a hopeless element yields nothing.
        guard parser.parse() || fields.title != nil || fields.displayName != nil else { return nil }
        return fields
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        depth += 1
        guard depth == 2 else { return }
        switch name {
        case "title" where fields.title == nil, "desc" where fields.summary == nil,
             "category" where fields.category == nil, "display-name" where fields.displayName == nil:
            capturing = name
            text = ""
        case "icon" where fields.icon == nil:
            fields.icon = attributes["src"]?.nilIfEmpty
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if capturing != nil { text += string }
    }

    func parser(_ parser: XMLParser, foundCDATA block: Data) {
        if capturing != nil { text += String(decoding: block, as: UTF8.self) }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        defer { depth -= 1 }
        guard depth == 2, capturing == name else { return }
        capturing = nil
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        switch name {
        case "title": fields.title = value
        case "desc": fields.summary = value.count > Self.summaryLimit ? String(value.prefix(Self.summaryLimit)) + "…" : value
        case "category": fields.category = value
        case "display-name": fields.displayName = value
        default: break
        }
    }
}
