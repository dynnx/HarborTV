import Foundation

/// Catch-up (time-shifted replay of a past programme) detection and address building.
enum IPTVCatchup {
    enum Method: String, Sendable { case `default`, append, shift, flussonic, xtream }

    /// "http://host/[live/]user/pass/123.ts": an Xtream live address, which implies the panel's timeshift endpoint.
    private static let xtreamLive = IPTVRegex(#"^(https?://[^/]+)/(?:live/)?([^/]+)/([^/]+)/(\d+)\.(\w+)(?:\?|$)"#, caseInsensitive: true)
    private static let flussonicFile = IPTVRegex(#"^(.*)/([^/]+)\.(m3u8|ts|mpd)$"#, caseInsensitive: true)

    static func method(for channel: IPTVChannel) -> Method? {
        let raw = (channel.attrs["catchup"] ?? channel.attrs["catchup-type"] ?? "").lowercased().trimmingCharacters(in: .whitespaces)
        switch raw {
        case "flussonic", "fs": return .flussonic
        case "xc", "xtream": return .xtream
        case "append": return .append
        case "shift", "timeshift": return .shift
        default: break
        }
        if raw == "default" || channel.catchupSource != nil { return .default }
        if xtreamLive.matches(channel.url) { return .xtream }
        // `timeshift` / `tvg-rec` declare an archive depth without naming a method; players treat that as shift.
        if archiveDays(channel) != nil { return .shift }
        return nil
    }

    static func isAvailable(for channel: IPTVChannel) -> Bool { method(for: channel) != nil }

    /// Days of archive the playlist declares (`catchup-days`, `timeshift`, `tvg-rec`), when it says.
    static func archiveDays(_ channel: IPTVChannel) -> Double? {
        for key in ["catchup-days", "timeshift", "tvg-rec"] {
            if let value = channel.attrs[key].flatMap({ Double($0) }), value > 0 { return value }
        }
        return nil
    }

    /// Whether a programme that started at `start` is still inside the channel's archive.
    /// Channels that do not declare a depth are assumed to keep everything the guide still lists.
    static func covers(_ channel: IPTVChannel, start: Date, now: Date = Date()) -> Bool {
        guard isAvailable(for: channel), start < now else { return false }
        guard let days = archiveDays(channel) else { return true }
        return now.timeIntervalSince(start) <= days * 86_400
    }

    /// The replay address for the window `start`…`end`, or nil when the channel has no catch-up.
    static func url(for channel: IPTVChannel, start: Date, end: Date, now: Date = Date()) -> String? {
        guard let method = method(for: channel) else { return nil }
        let startSec = Int(start.timeIntervalSince1970.rounded(.down))
        let endSec = Int(end.timeIntervalSince1970.rounded(.down))
        let nowSec = Int(now.timeIntervalSince1970.rounded(.down))
        let duration = max(60, endSec - startSec)

        switch method {
        case .flussonic:
            return flussonicURL(channel.url, start: startSec, duration: duration)
        case .xtream:
            guard let parts = xtreamLive.groups(channel.url), let host = parts[1], let user = parts[2], let pass = parts[3], let id = parts[4] else { return nil }
            let minutes = Int((Double(duration) / 60).rounded(.up))
            return "\(host)/timeshift/\(user)/\(pass)/\(minutes)/\(stamp(Date(timeIntervalSince1970: TimeInterval(startSec))))/\(id).ts"
        case .default, .append, .shift:
            let separator = channel.url.contains("?") ? "&" : "?"
            if let source = channel.catchupSource {
                let lower = source.lowercased()
                if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
                    return fill(source, start: startSec, end: endSec, now: nowSec, duration: duration)
                }
                var suffix = source
                if let first = suffix.first, first == "?" || first == "&" { suffix.removeFirst() }
                return channel.url + separator + fill(suffix, start: startSec, end: endSec, now: nowSec, duration: duration)
            }
            return "\(channel.url)\(separator)utc=\(startSec)&lutc=\(nowSec)"
        }
    }

    static func url(for channel: IPTVChannel, programme: IPTVProgramme, now: Date = Date()) -> String? {
        url(for: channel, start: programme.start, end: programme.end, now: now)
    }

    // MARK: Templates

    /// "2026-01-31:20-15" in UTC, the timestamp Xtream's timeshift endpoint expects.
    static func stamp(_ date: Date) -> String { strftime("Y-m-d:H-M", date) }

    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    /// The provider template dialect: bare Y m d H M S letters stand for UTC date parts, everything else is literal.
    private static func strftime(_ format: String, _ date: Date) -> String {
        let c = utc.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        func pad(_ value: Int?) -> String { String(format: "%02d", value ?? 0) }
        var out = ""
        for character in format {
            switch character {
            case "Y": out += String(c.year ?? 0)
            case "m": out += pad(c.month)
            case "d": out += pad(c.day)
            case "H": out += pad(c.hour)
            case "M": out += pad(c.minute)
            case "S": out += pad(c.second)
            default: out.append(character)
            }
        }
        return out
    }

    private static let dollarFormat = IPTVRegex(#"\$\{(start|utc):([^}]+)\}"#, caseInsensitive: true)
    private static let braceFormat = IPTVRegex(#"\{(?:utc|start):([^}]+)\}"#, caseInsensitive: true)
    private static let dollarToken = IPTVRegex(#"\$\{(\w[\w-]*)\}"#)
    private static let braceToken = IPTVRegex(#"\{(\w[\w-]*)\}"#)

    private static func fill(_ template: String, start: Int, end: Int, now: Int, duration: Int) -> String {
        let startDate = Date(timeIntervalSince1970: TimeInterval(start))
        let values: [String: String] = [
            "start": String(start), "utc": String(start), "timestamp": String(start),
            "end": String(end), "utcend": String(end),
            "now": String(now), "lutc": String(now), "timenow": String(now),
            "duration": String(duration), "dur": String(duration),
            "offset": String(max(0, now - start)),
            "duration-minutes": String(Int((Double(duration) / 60).rounded(.up))),
        ]
        var out = dollarFormat.replacing(template) { strftime($0[2] ?? "", startDate) }
        out = braceFormat.replacing(out) { strftime($0[1] ?? "", startDate) }
        out = dollarToken.replacing(out) { values[($0[1] ?? "").lowercased()] ?? ($0[0] ?? "") }
        out = braceToken.replacing(out) { values[($0[1] ?? "").lowercased()] ?? ($0[0] ?? "") }
        return out
    }

    private static func flussonicURL(_ base: String, start: Int, duration: Int) -> String {
        let question = base.firstIndex(of: "?")
        let path = question.map { String(base[..<$0]) } ?? base
        let query = question.map { String(base[$0...]) } ?? ""
        if let parts = flussonicFile.groups(path), let dir = parts[1], let file = parts[2], let ext = parts[3] {
            let stem = file == "mpegts" || file == "mono" ? "index" : file
            return "\(dir)/\(stem)-\(start)-\(duration).\(ext)\(query)"
        }
        var trimmed = path
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        return "\(trimmed)/archive-\(start)-\(duration).ts\(query)"
    }
}
