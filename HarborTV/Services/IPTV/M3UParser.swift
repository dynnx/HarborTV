import Foundation

/// Incremental M3U / M3U8 playlist parser.
///
/// Feed it the download in chunks with `consume`, collect what is ready with `drain`, and call `finish`
/// at the end. It works on raw bytes and only builds strings for the fields it keeps, so a 100k-entry
/// playlist parses in well under a second and never needs the whole text in memory as a `String`.
/// It is a value type with no shared state: run it on any task off the main actor.
struct M3UParser {
    /// Attributes kept on `IPTVChannel.attrs`. Everything else (tvg-id, tvg-logo, group-title … which are
    /// lifted into fields, and provider noise) is dropped to keep channels small.
    static let keptAttributes: Set<String> = [
        "tvg-chno", "channel-number", "chno", "tvg-type", "type", "tvg-shift", "tvg-country", "tvg-language",
        "catchup", "catchup-type", "catchup-days", "timeshift", "tvg-rec",
        "vlcopt-user-agent", "http-user-agent", "vlcopt-referrer", "http-referrer", "vlcopt-cookie",
        "kodiprop-license-type", "kodiprop-license-key",
    ]

    let playlistID: String
    /// Drop separator rows ("##### SPORTS #####") the way upstream does before a playlist is shown.
    var dropsDividers = true
    /// The "#EXTM3U …" line, once seen. Carries `url-tvg` / `x-tvg-url`.
    private(set) var header: String?
    /// Entries emitted so far, including drained ones.
    private(set) var count = 0

    private var ready: [IPTVChannel] = []
    private var carry: [UInt8] = []
    private var pending: Pending?
    private var stickyGroup: String?
    private var autoIndex = 0
    private var groupPool: [String: String] = [:]
    private var sawContent = false

    private struct Pending {
        var duration: Double?
        var title: String
        var attrs: [String: String] = [:]
    }

    init(playlistID: String) { self.playlistID = playlistID }

    /// True once the first non-empty line was seen and it was an #EXTM3U header.
    var looksLikeM3U: Bool { header != nil }
    /// True once any non-empty line has been read.
    var hasContent: Bool { sawContent }

    // MARK: Feeding

    mutating func consume(_ data: Data) {
        data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            var lineStart = 0
            for index in 0..<bytes.count where bytes[index] == 10 || bytes[index] == 13 {
                if carry.isEmpty {
                    if index > lineStart { handle(bytes, lineStart..<index) }
                } else {
                    var line = carry
                    carry.removeAll(keepingCapacity: true)
                    line.append(contentsOf: bytes[lineStart..<index])
                    line.withUnsafeBufferPointer { handle($0, 0..<$0.count) }
                }
                lineStart = index + 1
            }
            if lineStart < bytes.count { carry.append(contentsOf: bytes[lineStart...]) }
        }
    }

    /// Flush the last line (a playlist need not end with a newline).
    mutating func finish() {
        guard !carry.isEmpty else { return }
        let line = carry
        carry.removeAll()
        line.withUnsafeBufferPointer { handle($0, 0..<$0.count) }
    }

    /// Take the channels parsed since the last call.
    mutating func drain() -> [IPTVChannel] {
        defer { ready.removeAll(keepingCapacity: true) }
        return ready
    }

    /// Parse a whole playlist that is already in memory.
    static func parse(_ data: Data, playlistID: String) -> (channels: [IPTVChannel], header: String?) {
        var parser = M3UParser(playlistID: playlistID)
        parser.consume(data)
        parser.finish()
        return (parser.drain(), parser.header)
    }

    // MARK: Lines

    private typealias Bytes = UnsafeBufferPointer<UInt8>
    private static let extm3u = Array("#EXTM3U".utf8)
    private static let extinf = Array("#EXTINF:".utf8)
    private static let extgrp = Array("#EXTGRP:".utf8)
    private static let extvlcopt = Array("#EXTVLCOPT:".utf8)
    private static let kodiprop = Array("#KODIPROP:".utf8)

    private mutating func handle(_ bytes: Bytes, _ full: Range<Int>) {
        var range = Self.trim(bytes, full)
        // UTF-8 byte order mark in front of #EXTM3U.
        if range.count >= 3, bytes[range.lowerBound] == 0xEF, bytes[range.lowerBound + 1] == 0xBB, bytes[range.lowerBound + 2] == 0xBF {
            range = Self.trim(bytes, (range.lowerBound + 3)..<range.upperBound)
        }
        guard !range.isEmpty else { return }
        let first = !sawContent
        sawContent = true

        if bytes[range.lowerBound] == UInt8(ascii: "#") {
            if Self.hasPrefix(bytes, range, Self.extm3u) {
                if first { header = Self.string(bytes, range) }
            } else if Self.hasPrefix(bytes, range, Self.extinf) {
                pending = Self.parseExtinf(bytes, (range.lowerBound + Self.extinf.count)..<range.upperBound)
            } else if Self.hasPrefix(bytes, range, Self.extgrp) {
                let group = Self.string(bytes, Self.trim(bytes, (range.lowerBound + Self.extgrp.count)..<range.upperBound))
                stickyGroup = group.isEmpty ? nil : group
                pending?.attrs["group-title"] = group
            } else if Self.hasPrefix(bytes, range, Self.extvlcopt) {
                if pending != nil, let (key, value) = Self.keyValue(bytes, (range.lowerBound + Self.extvlcopt.count)..<range.upperBound, unquote: true) {
                    if key == "http-user-agent" { pending?.attrs["vlcopt-user-agent"] = value }
                    else if key == "http-referrer" { pending?.attrs["vlcopt-referrer"] = value }
                }
            } else if Self.hasPrefix(bytes, range, Self.kodiprop) {
                if pending != nil, let (key, value) = Self.keyValue(bytes, (range.lowerBound + Self.kodiprop.count)..<range.upperBound, unquote: false) {
                    if key == "inputstream.adaptive.license_type" { pending?.attrs["kodiprop-license-type"] = value }
                    else if key == "inputstream.adaptive.license_key" { pending?.attrs["kodiprop-license-key"] = value }
                }
            }
            return
        }
        emit(bytes, range)
    }

    private mutating func emit(_ bytes: Bytes, _ range: Range<Int>) {
        let pipe = (range.lowerBound..<range.upperBound).first { bytes[$0] == UInt8(ascii: "|") }
        let url = Self.string(bytes, range.lowerBound..<(pipe ?? range.upperBound))
        var entry = pending ?? Pending(duration: nil, title: url)
        pending = nil
        if let pipe { Self.capturePipeOptions(Self.string(bytes, (pipe + 1)..<range.upperBound), into: &entry.attrs) }

        func attr(_ key: String) -> String? { entry.attrs[key].flatMap { $0.isEmpty ? nil : $0 } }
        let title = entry.title.isEmpty ? nil : entry.title
        let name = attr("tvg-name") ?? title ?? "Channel \(autoIndex)"
        guard !IPTVClassifier.isDecorativeRow(name) else { return }

        let tvgID = attr("tvg-id") ?? attr("tvg-chno")
        let id = "\(playlistID)::\(tvgID ?? attr("tvg-name") ?? title ?? "ch-\(autoIndex)")::\(autoIndex)"
        autoIndex += 1
        if dropsDividers, IPTVClassifier.isDivider(name) { return }

        var group = attr("group-title") ?? attr("group") ?? stickyGroup
        // "Auto;Outdoor;Sports" puts a channel in several groups; the first is the one it is filed under.
        if let g = group, let cut = g.firstIndex(of: ";") { group = String(g[..<cut]).trimmingCharacters(in: .whitespaces).nilIfEmpty }
        if let g = group {
            if let shared = groupPool[g] { group = shared } else { groupPool[g] = g }
        }
        var kept: [String: String] = [:]
        for (key, value) in entry.attrs where !value.isEmpty && Self.keptAttributes.contains(key) { kept[key] = value }

        ready.append(IPTVChannel(
            id: id, tvgID: tvgID, name: name, logo: attr("tvg-logo") ?? attr("logo"), group: group, url: url,
            catchupSource: attr("catchup-source") ?? Self.catchupTemplate(attr("catchup")),
            duration: entry.duration.map { Int($0) }, attrs: kept))
        count += 1
    }

    /// `catchup` usually names a type ("shift", "default"); only a URL or query template is a usable source.
    private static func catchupTemplate(_ value: String?) -> String? {
        guard let value, let first = value.first else { return nil }
        let lower = value.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || first == "?" || first == "&" || value.contains("{") { return value }
        return nil
    }

    // MARK: #EXTINF

    private static func parseExtinf(_ bytes: Bytes, _ range: Range<Int>) -> Pending {
        let comma = attrTitleSplit(bytes, range)
        let attrsRange = trim(bytes, range.lowerBound..<(comma ?? range.upperBound))
        let title = comma.map { string(bytes, trim(bytes, ($0 + 1)..<range.upperBound)) } ?? ""
        var entry = Pending(duration: nil, title: title)

        var cursor = attrsRange.lowerBound
        var tokenIndex = 0
        let end = attrsRange.upperBound
        while cursor < end {
            while cursor < end, isSpace(bytes[cursor]) { cursor += 1 }
            guard cursor < end else { break }
            let tokenStart = cursor
            while cursor < end, !isSpace(bytes[cursor]) { cursor += 1 }
            defer { tokenIndex += 1 }
            guard let eq = (tokenStart..<cursor).first(where: { bytes[$0] == UInt8(ascii: "=") }) else {
                if tokenIndex == 0, let seconds = leadingNumber(string(bytes, tokenStart..<cursor)), seconds > 0 { entry.duration = seconds }
                continue
            }
            let key = string(bytes, tokenStart..<eq).lowercased()
            var valueStart = eq + 1
            var valueEnd = cursor
            if valueStart < valueEnd, bytes[valueStart] == UInt8(ascii: "\"") {
                // A quoted value runs across whitespace until its closing quote.
                while !isClosedQuoted(bytes, valueStart..<valueEnd), cursor < end {
                    while cursor < end, isSpace(bytes[cursor]) { cursor += 1 }
                    while cursor < end, !isSpace(bytes[cursor]) { cursor += 1 }
                    valueEnd = cursor
                }
                valueStart += 1
                if valueEnd > valueStart, bytes[valueEnd - 1] == UInt8(ascii: "\"") { valueEnd -= 1 }
            }
            entry.attrs[key] = string(bytes, valueStart..<max(valueStart, valueEnd))
        }
        return entry
    }

    private static func isClosedQuoted(_ bytes: Bytes, _ range: Range<Int>) -> Bool {
        guard range.count >= 2, bytes[range.upperBound - 1] == UInt8(ascii: "\"") else { return false }
        var quotes = 0
        for index in range where bytes[index] == UInt8(ascii: "\"") { quotes += 1 }
        return quotes % 2 == 0
    }

    /// Index of the comma that separates attributes from the title. Commas inside quoted values do not count;
    /// when quotes are unbalanced the search restarts after the last closing quote.
    private static func attrTitleSplit(_ bytes: Bytes, _ range: Range<Int>) -> Int? {
        if let first = firstUnquotedComma(bytes, range) { return first }
        var inQuote = false
        var lastClose: Int?
        for index in range where bytes[index] == UInt8(ascii: "\"") {
            if inQuote { lastClose = index }
            inQuote.toggle()
        }
        guard let lastClose else { return nil }
        return firstUnquotedComma(bytes, (lastClose + 1)..<range.upperBound)
    }

    private static func firstUnquotedComma(_ bytes: Bytes, _ range: Range<Int>) -> Int? {
        var inQuote = false
        for index in range {
            let byte = bytes[index]
            if byte == UInt8(ascii: "\"") { inQuote.toggle() }
            else if byte == UInt8(ascii: ","), !inQuote { return index }
        }
        return nil
    }

    /// JavaScript `parseFloat`: the longest numeric prefix.
    private static func leadingNumber(_ token: String) -> Double? {
        var prefix = ""
        for (offset, character) in token.enumerated() {
            if character.isNumber || character == "." || (offset == 0 && (character == "-" || character == "+")) { prefix.append(character) }
            else { break }
        }
        return Double(prefix)
    }

    // MARK: Header options

    /// "key=value" with a lowercased key; nil when there is no "=" or the value is empty.
    private static func keyValue(_ bytes: Bytes, _ range: Range<Int>, unquote: Bool) -> (String, String)? {
        guard let eq = range.first(where: { bytes[$0] == UInt8(ascii: "=") }) else { return nil }
        let key = string(bytes, trim(bytes, range.lowerBound..<eq)).lowercased()
        var valueRange = trim(bytes, (eq + 1)..<range.upperBound)
        if unquote {
            if !valueRange.isEmpty, bytes[valueRange.lowerBound] == UInt8(ascii: "\"") { valueRange = (valueRange.lowerBound + 1)..<valueRange.upperBound }
            if !valueRange.isEmpty, bytes[valueRange.upperBound - 1] == UInt8(ascii: "\"") { valueRange = valueRange.lowerBound..<(valueRange.upperBound - 1) }
        }
        guard !valueRange.isEmpty else { return nil }
        return (key, string(bytes, valueRange))
    }

    /// "url|User-Agent=…&Referer=…": Kodi-style request headers appended to the address.
    private static func capturePipeOptions(_ rest: String, into attrs: inout [String: String]) {
        for pair in rest.split(separator: "&") {
            guard let eq = pair.firstIndex(of: "=") else { continue }
            let key = pair[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
            let raw = pair[pair.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            let value = raw.removingPercentEncoding ?? raw
            guard !value.isEmpty else { continue }
            func setIfMissing(_ name: String) { if (attrs[name] ?? "").isEmpty { attrs[name] = value } }
            switch key {
            case "user-agent": setIfMissing("vlcopt-user-agent")
            case "referer", "referrer": setIfMissing("vlcopt-referrer")
            case "cookie": setIfMissing("vlcopt-cookie")
            default: break
            }
        }
    }

    private static let headerEPG: [IPTVRegex] = ["url-tvg", "x-tvg-url", "tvg-url"].map {
        IPTVRegex("(?:^|\\s)\($0)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)')", caseInsensitive: true)
    }

    /// Guide addresses declared on the #EXTM3U line (`url-tvg`, `x-tvg-url`, `tvg-url`; comma-separated lists allowed),
    /// resolved against the playlist address and limited to http(s).
    static func epgURLs(inHeader header: String?, baseURL: String? = nil) -> [String] {
        guard let header, header.range(of: #"^#EXTM3U(?:\s|$)"#, options: [.regularExpression, .caseInsensitive]) != nil else { return [] }
        let base = baseURL.flatMap { URL(string: $0) }
        let ns = header as NSString
        var urls: [String] = []
        for pattern in headerEPG {
            for match in pattern.regex.matches(in: header, range: NSRange(location: 0, length: ns.length)) {
                let range = match.range(at: 1).location != NSNotFound ? match.range(at: 1) : match.range(at: 2)
                guard range.location != NSNotFound else { continue }
                for raw in ns.substring(with: range).split(separator: ",") {
                    let value = raw.trimmingCharacters(in: .whitespaces)
                    guard !value.isEmpty, let url = URL(string: value, relativeTo: base)?.absoluteURL,
                          let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { continue }
                    if !urls.contains(url.absoluteString) { urls.append(url.absoluteString) }
                }
            }
        }
        return urls
    }

    // MARK: Bytes

    private static func isSpace(_ byte: UInt8) -> Bool { byte == 32 || (byte >= 9 && byte <= 13) }

    private static func trim(_ bytes: Bytes, _ range: Range<Int>) -> Range<Int> {
        var lower = range.lowerBound, upper = range.upperBound
        while lower < upper, isSpace(bytes[lower]) { lower += 1 }
        while upper > lower, isSpace(bytes[upper - 1]) { upper -= 1 }
        return lower..<upper
    }

    private static func hasPrefix(_ bytes: Bytes, _ range: Range<Int>, _ prefix: [UInt8]) -> Bool {
        guard range.count >= prefix.count else { return false }
        for offset in 0..<prefix.count where bytes[range.lowerBound + offset] != prefix[offset] { return false }
        return true
    }

    private static func string(_ bytes: Bytes, _ range: Range<Int>) -> String {
        range.isEmpty ? "" : String(decoding: UnsafeBufferPointer(rebasing: bytes[range]), as: UTF8.self)
    }
}
