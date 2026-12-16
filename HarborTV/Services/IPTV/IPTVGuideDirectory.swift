import Foundation

extension SettingKey where Value == [String: String] {
    /// Guide channels picked by hand: playlist channel id → XMLTV channel id.
    static let iptvGuideMatches = SettingKey("iptv.guide.matches", default: [:])
}

/// One channel of a guide, whether or not a playlist channel uses it.
struct IPTVGuideChannel: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var name: String?
    /// What was on when the guide was loaded.
    var sample: String?

    var title: String { name?.nilIfEmpty ?? id }
}

/// The list of all channels in a playlist's guide, kept beside the guide itself, which only holds the listings of
/// channels that matched.
enum IPTVGuideDirectory {
    static func key(_ playlistID: String) -> String { "iptv-guide-names-\(playlistID)" }

    static func save(_ channels: [IPTVGuideChannel], playlistID: String) { DiskCache.data.save(key(playlistID), channels) }
    static func load(_ playlistID: String) -> [IPTVGuideChannel] { DiskCache.data.load([IPTVGuideChannel].self, key(playlistID)) ?? [] }
    static func remove(_ playlistID: String) { DiskCache.data.remove(key(playlistID)) }

    /// Channels with any word of `query` in their name, id or current programme; the ones with most words first.
    static func search(_ query: String, in channels: [IPTVGuideChannel], limit: Int = 120) -> [IPTVGuideChannel] {
        let words = query.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        guard !words.isEmpty else { return Array(channels.prefix(limit)) }
        let whole = IPTVEPGIndex.nameKey(query)
        var found: [(channel: IPTVGuideChannel, score: Int, order: Int)] = []
        for (order, channel) in channels.enumerated() {
            let name = "\(channel.name ?? "") \(channel.id)".lowercased()
            let sample = channel.sample?.lowercased() ?? ""
            var score = 0
            for word in words {
                if name.contains(word) { score += word.count > 2 ? 4 : 1 } else if word.count > 2, sample.contains(word) { score += 2 }
            }
            guard score > 0 else { continue }
            let key = IPTVEPGIndex.nameKey(channel.title)
            if key == whole { score += 100 } else if !whole.isEmpty, key.hasPrefix(whole) { score += 20 }
            found.append((channel, score, order))
        }
        found.sort { $0.score != $1.score ? $0.score > $1.score : $0.order < $1.order }
        return found.prefix(limit).map(\.channel)
    }
}
