import Foundation

/// Why a stream is not in the list, in words a viewer understands.
struct StreamHiddenReason: Hashable, Sendable {
    /// "Wrong title"
    var title: String
    /// One sentence that says what Harbor saw.
    var detail: String
    /// Hidden because of a setting and not because it looks fake or belongs to another title.
    var isSetting = false

    /// Reason codes are upstream's (trust.rs) plus the ones the user's own settings add (StreamPipeline).
    init(code: String) {
        let parts = code.split(separator: ":", maxSplits: 1).map(String.init)
        let name = parts.first ?? code
        /// "3-vs-4" → ("3", "4")
        let pair = parts.count > 1 ? parts[1].components(separatedBy: "-vs-") : []
        func compared(_ what: String) -> String {
            pair.count == 2 ? "It is \(what) \(pair[0]), and you picked \(what) \(pair[1])." : "It belongs to another \(what)."
        }

        switch name {
        // The user's settings
        case "cam-hidden": self.init("Cinema recording", "It was filmed or copied in a cinema. You can show these in Settings, Streams.", true)
        case "over-size-limit": self.init("Too large", "The file is bigger than the largest size you allow.", true)
        case "over-quality-cap": self.init("Above your maximum quality", "Its resolution is higher than the one you chose.", true)
        case "under-quality-floor": self.init("Below your minimum quality", "Its resolution is lower than the one you chose.", true)
        case "other-language": self.init("Other language", "It only names languages you did not choose.", true)
        case "not-cached": self.init("Not ready to play", "No debrid service has it ready, and you only want streams that start at once.", true)
        case "season-pack-hidden": self.init("Season pack", "It is a whole season, and you chose to hide those.", true)
        case "kind-hidden": self.init("Other kind of stream", "You chose to list only torrents or only direct and debrid streams.", true)
        case "custom-filter": self.init("Does not match your filter", "The filter you turned on leaves it out.", true)
        // Wrong title
        case "title-mismatch", "anime-title-mismatch": self.init("Wrong title", "The file name belongs to something else.")
        case "filename-missing-sequel": self.init("Wrong part", "The file name does not say which part of the series of films it is.")
        case "cinema-year-mismatch": 
            self.init("Wrong year", pair.count == 2 ? "It is from \(pair[0]), and the film you picked is from \(pair[1])." : "It is from another year.")
        case "season-mismatch": self.init("Wrong season", compared("season"))
        case "episode-mismatch", "anime-episode-mismatch": self.init("Wrong episode", compared("episode"))
        case "series-result-for-movie": self.init("An episode", "It is from a series, and you picked a film.")
        case "trailer-or-extra": self.init("Trailer or extra", "It is a trailer, a preview or bonus material.")
        // Fakes
        case "known-fake-group": self.init("Known for fakes", "The name belongs to a group that puts out fake files.")
        case "suspicious-extension": self.init("Not a video", "The file is a program or an archive. Those are never a film.")
        case "size-stub": self.init("Too small", "A few megabytes cannot hold a video like this.")
        case "cinema-bare-untagged": self.init("Says nothing about itself", "The film is still in cinemas, and the file names no quality or source.")
        case "fresh-cinema-fake-bluray": self.init("Likely fake", "It claims to be a disc copy, but the film is still in cinemas.")
        case "fresh-cinema-fake-4k-web", "fresh-cinema-fake-web": self.init("Likely fake", "It claims to be a web release, but the film is still in cinemas.")
        case "fresh-cinema-fake-hdtv": self.init("Likely fake", "It claims to be recorded from TV, but the film is still in cinemas.")
        // Not a stream at all
        case "no-playable-source": self.init("Nothing to play", "The addon sent a line of text without a link.")
        case "addon-placeholder-banner", "addon-status-card": self.init("A note from the addon", "It is a message and not a video.")
        default:
            if name.hasPrefix("movie-stub-too-small") || name.hasPrefix("episode-stub-too-small") {
                self.init("Too small", "The file is far too small for the quality it claims.")
            } else if name.hasPrefix("new-release") {
                self.init("Likely fake", "A new film this small is almost always a fake file.")
            } else if name.hasPrefix("scam-score") {
                self.init("Likely fake", "Its size and quality do not fit together.")
            } else {
                self.init("Looks wrong", "It does not look like the title you picked.")
            }
        }
    }

    private init(_ title: String, _ detail: String, _ isSetting: Bool = false) {
        self.title = title; self.detail = detail; self.isSetting = isSetting
    }
}

extension StreamRejection: Identifiable {
    var id: String { key }
    var hiddenReason: StreamHiddenReason { StreamHiddenReason(code: reason) }
    /// Programs, archives and bare messages stay closed whatever the viewer says.
    var canPlayAnyway: Bool {
        guard let stream, stream.playability.isPlayable else { return false }
        return !["suspicious-extension", "no-playable-source", "addon-placeholder-banner", "addon-status-card"]
            .contains { reason.hasPrefix($0) }
    }
    /// The release or file name, else whatever the addon wrote.
    var displayName: String {
        facts.filenameLine.nilIfEmpty
            ?? [offer.title, offer.name, offer.description].compactMap { $0?.nilIfEmpty }.first?.replacingOccurrences(of: "\n", with: " ")
            ?? "Unnamed stream"
    }
}

extension StreamCollection {
    var hiddenAsFake: [StreamRejection] { rejected.filter { !$0.hiddenReason.isSetting } }
    var cinemaRecordings: Int { rejected.filter { $0.reason == "cam-hidden" }.count }
    /// Cinema recordings and oversized files as well as whatever the other stream settings left out.
    var hiddenBySettings: [StreamRejection] { rejected.filter(\.hiddenReason.isSetting) + hidden }
}

/// Every name a film or series is released under. The strict filter only knows the name on the page, and would
/// hide "La casa de papel" for someone who opened "Money Heist".
enum StreamOtherNames {
    private struct Answer: Decodable {
        struct Name: Decodable { var title: String? }
        struct Names: Decodable {
            /// Films answer with `titles`, series with `results`.
            var titles: [Name]?
            var results: [Name]?
        }
        var title: String?
        var name: String?
        var originalTitle: String?
        var originalName: String?
        var alternativeTitles: Names?
    }

    static func names(for item: MediaItem) async -> [String] {
        await withTaskGroup(of: [String].self) { group in
            group.addTask { await fetch(item) }
            group.addTask { try? await Task.sleep(nanoseconds: 5_000_000_000); return [] }
            let first = await group.next() ?? []
            group.cancelAll()
            return first
        }
    }

    private static func fetch(_ item: MediaItem) async -> [String] {
        let client = TMDBClient.shared
        guard client.hasKey else { return [] }
        var id = item.tmdbID
        var isSeries = item.type.isEpisodic
        if id == nil, let imdb = item.imdbID, let found = await TMDBIDResolver.shared.tmdbID(imdbID: imdb, type: item.type) {
            id = found.id
            isSeries = found.kind == .tv
        }
        // One request: the English name, the original name and the other names.
        guard let id, let answer: Answer = try? await client.get(
            "\(isSeries ? "tv" : "movie")/\(id)", ["append_to_response": "alternative_titles", "language": "en-US"],
            ttl: TMDBClient.TTL.reference) else { return [] }
        let others = ((answer.alternativeTitles?.titles ?? []) + (answer.alternativeTitles?.results ?? [])).compactMap(\.title)
        // A one-word nickname would vouch for far too many releases.
        let names = [answer.title, answer.name, answer.originalTitle, answer.originalName].compactMap { $0 }
            + others.filter { StreamTrust.usableWords($0) >= 2 }
        var seen: Set<String> = [item.title.lowercased()]
        return StreamTrust.comparableTitles(names).filter { seen.insert($0.lowercased()).inserted }
    }
}
