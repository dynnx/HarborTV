import Foundation

/// Failures that addons dress up as content. AIOStreams answers "[❌] Flix-Streams" with "404 - Not Found" under it, as a
/// title or as a stream, when an addon it wraps fails. Neither may stand in for the real thing.
enum AddonErrorCard {
    private static let marks = ["[❌]", "[⚠️]", "[⚠]", "[🚫]"]
    private static let httpError = StreamRx.i(#"^\s*(HTTP |Error:? )?[45]\d\d\s*[-:–]\s*\p{L}"#)

    private static func isMarked(_ name: String?) -> Bool {
        guard let start = name?.trimmingCharacters(in: .whitespaces) else { return false }
        return marks.contains { start.hasPrefix($0) }
    }

    static func isMeta(_ meta: JSONValue) -> Bool {
        if meta["id"]?.string?.lowercased().hasPrefix("aiostreamserror") == true { return true }
        if isMarked(meta["name"]?.string) { return true }
        // "404 - Not Found" as the description, and nothing else known about the title.
        guard meta["videos"]?.array?.isEmpty != false, meta["releaseInfo"]?.string == nil,
              let text = meta["description"]?.string, text.count < 200 else { return false }
        return httpError.test(text)
    }

    static func isStream(_ row: JSONValue) -> Bool {
        guard !playable(row) else { return false }
        return row["streamData"]?["type"]?.string == "error" || isMarked(row["name"]?.string)
    }

    /// A row worth picking, as opposed to an error or AIOStreams' scrape statistics.
    static func isSource(_ row: JSONValue) -> Bool {
        playable(row) || (!isStream(row) && row["streamData"]?["type"]?.string != "statistic")
    }

    private static func playable(_ row: JSONValue) -> Bool {
        ["url", "infoHash", "ytId", "nzbUrl"].contains { row[$0]?.string?.isEmpty == false }
    }
}
