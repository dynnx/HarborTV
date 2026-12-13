import Foundation

/// Decides whether an upload on a playable source is the recording a catalog track names
/// (port of the desktop `matching.rs` scoring; same thresholds).
enum MusicMatching {
    private static let uploadsPerSource = 3

    /// Search `source` with a short, deterministic sequence of queries and return the best matches, best first.
    static func discover(_ target: MusicTrack, in source: any MusicSource) async throws -> [MusicTrack] {
        for query in discoveryQueries(target) {
            let found = try await musicWithTimeout(5, "\(source.name) search") { try await source.searchTracks(query, limit: 16) }
            let scored = found.compactMap { candidate in score(target, candidate).map { ($0, candidate) } }
                .sorted { $0.0 > $1.0 }
            if !scored.isEmpty { return scored.prefix(uploadsPerSource).map(\.1) }
        }
        return []
    }

    static func discoveryQueries(_ track: MusicTrack) -> [String] {
        let artist = track.artist.trimmingCharacters(in: .whitespaces)
        let title = songIdentityTitle(track.title)
        let primary = (artist.components(separatedBy: ",").first ?? artist).trimmingCharacters(in: .whitespaces)
        var queries = ["\(artist) \(track.title.trimmingCharacters(in: .whitespaces))", "\(title) \(primary)"]
        if let album = track.album, MusicText.normalized(album) != MusicText.normalized(title) {
            queries.append("\(title) \(album.trimmingCharacters(in: .whitespaces))")
        }
        var seen = Set<String>()
        return queries.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty && $0.count <= 200 && seen.insert(MusicText.normalized($0)).inserted }
    }

    static func score(_ target: MusicTrack, _ candidate: MusicTrack) -> Int? {
        if backingVersion(target) != backingVersion(candidate) { return nil }
        // A close duration alone does not make a speed edit the requested recording.
        if tempoVersion(target) != tempoVersion(candidate) { return nil }
        if alternateEdition(target) != alternateEdition(candidate) || (dubiousCredit(candidate) && !dubiousCredit(target)) { return nil }
        let title = exactTitle(target, candidate) ? 100 : similarity(songIdentityTitle(target.title), songIdentityTitle(candidate.title))
        // An upload credits the artist in its title and carries the uploader as the artist.
        var artist = max(similarity(target.artist, candidate.artist), creditsArtist(target.artist, in: candidate.title) ? 70 : 0)
        if artist < 35, exactTitle(target, candidate), exactAlbum(target, candidate), tightDuration(target, candidate, 2),
           hasNativeScript(target.artist) != hasNativeScript(candidate.artist) || publisherCredit(target.artist) || publisherCredit(candidate.artist) {
            artist = 60
        }
        if title < 55 || artist < 35 { return nil }
        var duration = 0
        if target.durationSeconds > 0, candidate.durationSeconds > 0 {
            let difference = abs(target.durationSeconds - candidate.durationSeconds)
            let tolerance = max(12, max(target.durationSeconds, candidate.durationSeconds) / 10)
            if difference > tolerance { return nil }
            duration = 20 - (difference * 20 / max(tolerance, 1))
        }
        return title + artist + duration + lyricBias(target, candidate)
    }

    // MARK: Versions

    private static func label(_ track: MusicTrack) -> [String] {
        MusicText.normalized("\(track.title) \(track.version ?? "")").split(separator: " ").map(String.init)
    }

    private static func pairs(_ words: [String]) -> [(String, String)] { Array(zip(words, words.dropFirst())) }

    private static func tempoVersion(_ track: MusicTrack) -> String? {
        let words = label(track)
        let duo = pairs(words)
        if words.contains("nightcore") || duo.contains(where: { $0 == ("night", "core") }) { return "nightcore" }
        if words.contains("spedup") || words.contains("speedup") || duo.contains(where: { ($0.0 == "sped" || $0.0 == "speed") && $0.1 == "up" }) { return "sped-up" }
        if words.contains("slowed") || words.contains("sloweddown") { return "slowed" }
        return nil
    }

    private static func backingVersion(_ track: MusicTrack) -> String? {
        let words = label(track)
        let duo = pairs(words)
        if words.contains("karaoke") || duo.contains(where: { $0 == ("sing", "along") }) { return "karaoke" }
        let backing: [(String, String)] = [("backing", "track"), ("no", "vocals"), ("without", "vocals"), ("vocal", "removed")]
        if words.contains("instrumental") || duo.contains(where: { pair in backing.contains { $0 == pair } }) { return "instrumental" }
        return nil
    }

    private static func alternateEdition(_ track: MusicTrack) -> [String] {
        let words = label(track)
        return ["cover", "remix", "live", "acoustic", "tribute", "karaoke", "instrumental", "reaction", "tutorial"].filter(words.contains)
    }

    private static func dubiousCredit(_ candidate: MusicTrack) -> Bool {
        let credit = MusicText.normalized(candidate.artist).split(separator: " ").map(String.init)
        let title = MusicText.normalized(candidate.title)
        return ["karaoke", "tribute", "cover"].contains(where: credit.contains)
            || ["originally performed by", "originally perfomed by", "made popular by", "vocal melody version"].contains(where: title.contains)
    }

    private static func explicitness(_ track: MusicTrack) -> Bool? {
        let lowered = track.title.lowercased()
        if lowered.contains("(explicit") || lowered.contains("[explicit") || lowered.contains("explicit version") { return true }
        if ["(clean", "[clean", "clean version", "clean edit", "radio edit", "censored"].contains(where: lowered.contains) { return false }
        return track.explicit
    }

    private static func lyricBias(_ target: MusicTrack, _ candidate: MusicTrack) -> Int {
        switch (explicitness(target), explicitness(candidate)) {
        case (true?, true?), (false?, false?): return 25
        case (true?, false?): return -60
        case (false?, true?): return -45
        case (true?, nil): return -8
        default: return 0
        }
    }

    // MARK: Titles

    /// Only known promotional suffixes are removed, not labels identifying another mix.
    private static func discoveryTitle(_ title: String) -> String {
        let lower = title.lowercased()
        for marker in [" - as featured in ", " - as heard in ", " - featured in "] {
            if let range = lower.range(of: marker), range.lowerBound > lower.startIndex {
                let offset = lower.distance(from: lower.startIndex, to: range.lowerBound)
                return String(title.prefix(offset)).trimmingCharacters(in: .whitespaces)
            }
        }
        return title.trimmingCharacters(in: .whitespaces)
    }

    static func songIdentityTitle(_ raw: String) -> String {
        var title = discoveryTitle(raw)
        while true {
            let lower = title.lowercased()
            let starts = ["(as featured in ", "(as heard in ", "(featured in "].compactMap { lower.range(of: $0)?.lowerBound }
            guard let start = starts.min() else { break }
            let offset = lower.distance(from: lower.startIndex, to: start)
            let from = title.index(title.startIndex, offsetBy: offset)
            guard let end = title[from...].firstIndex(of: ")") else { break }
            title.removeSubrange(from...end)
        }
        return title.trimmingCharacters(in: .whitespaces)
    }

    private static func hasNativeScript(_ value: String) -> Bool {
        value.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x3040...0x30ff, 0x3400...0x9fff, 0xac00...0xd7af, 0x0600...0x06ff, 0x0900...0x097f: return true
            default: return false
            }
        }
    }

    private static func titleAliases(_ raw: String) -> [String] {
        let title = songIdentityTitle(raw)
        var aliases = [MusicText.normalized(title)]
        // Bilingual metadata supplies both forms explicitly.
        for separator in [" - ", " \u{2013} ", " \u{2014} "] {
            if let range = title.range(of: separator) {
                let a = String(title[..<range.lowerBound]), b = String(title[range.upperBound...])
                if hasNativeScript(a) != hasNativeScript(b) { aliases.append(MusicText.normalized(a)); aliases.append(MusicText.normalized(b)) }
            }
        }
        return aliases.filter { !$0.isEmpty }
    }

    private static func exactTitle(_ target: MusicTrack, _ candidate: MusicTrack) -> Bool {
        let right = titleAliases(candidate.title)
        return titleAliases(target.title).contains(where: right.contains)
    }

    private static func exactAlbum(_ target: MusicTrack, _ candidate: MusicTrack) -> Bool {
        guard let a = target.album, let b = candidate.album else { return false }
        let left = MusicText.normalized(a)
        return left.count >= 8 && left == MusicText.normalized(b)
            && !titleAliases(target.title).contains(left) && !titleAliases(candidate.title).contains(left)
    }

    private static func tightDuration(_ target: MusicTrack, _ candidate: MusicTrack, _ tolerance: Int) -> Bool {
        target.durationSeconds > 0 && candidate.durationSeconds > 0 && abs(target.durationSeconds - candidate.durationSeconds) <= tolerance
    }

    private static func publisherCredit(_ artist: String) -> Bool {
        let name = MusicText.normalized(artist)
        return name.hasSuffix(" sound team") || name.hasSuffix(" sound staff") || name == "square enix music" || name.hasSuffix(" sound studio")
    }

    private static func creditsArtist(_ artist: String, in title: String) -> Bool {
        let tokens = Set(MusicText.normalized(title).split(separator: " ").map(String.init))
        let names = MusicText.normalized(artist).split(separator: " ").map(String.init).filter { $0.count >= 2 }
        return !tokens.isEmpty && !names.isEmpty && names.allSatisfy(tokens.contains)
    }

    static func similarity(_ a: String, _ b: String) -> Int {
        let left = MusicText.normalized(a), right = MusicText.normalized(b)
        if left.isEmpty || right.isEmpty { return 0 }
        if left == right { return 100 }
        if left.contains(right) || right.contains(left) { return 82 }
        let l = Set(left.split(separator: " ")), r = Set(right.split(separator: " "))
        let union = l.union(r).count
        return union == 0 ? 0 : l.intersection(r).count * 100 / union
    }
}
