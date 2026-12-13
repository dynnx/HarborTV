import Foundation

/// A channel with what it is showing, for hero tiles and "on now" rows.
struct IPTVLiveItem: Identifiable, Sendable {
    var channel: IPTVChannel
    var now: IPTVNowNext
    var id: String { channel.id }
    /// Programme artwork when the guide has it, else the channel logo.
    var artwork: URL? { now.current?.iconURL ?? channel.logoURL }
}

extension IPTVStore {
    /// Tiles in the Live hero row, and the fewest it shows when nothing ranks well.
    nonisolated static let heroCells = 16
    nonisolated static let heroMinimumCells = 4
    private nonisolated static let admitMinimum = 8

    func item(for channel: IPTVChannel, at date: Date = Date()) -> IPTVLiveItem {
        IPTVLiveItem(channel: channel, now: IPTVEPGStore.shared.nowNext(for: channel, at: date))
    }

    /// The rows above the category rails: "Continue watching", "Your favorites", then one row per pinned group.
    var homeRails: [IPTVRail] {
        var rails: [IPTVRail] = []
        let recent = recentChannels(limit: 20)
        if !recent.isEmpty { rails.append(IPTVRail(id: "recent", title: "Continue watching", group: nil, countryCode: nil, channels: recent)) }
        let favorites = favoriteChannels
        if !favorites.isEmpty { rails.append(IPTVRail(id: "fav", title: "Your favorites", group: nil, countryCode: nil, channels: favorites)) }
        for group in pinnedGroups {
            let members = lineup.channels(inGroup: group)
            guard !members.isEmpty else { continue }
            rails.append(IPTVRail(id: "cat:\(group)", title: IPTVCountry.stripPrefix(group), group: group,
                                  countryCode: IPTVCountry.detect(group: group)?.code, channels: Array(members.prefix(30))))
        }
        return rails
    }

    /// Category rails without the groups already shown as pinned rows.
    var categoryRails: [IPTVRail] { lineup.categoryRails }

    /// Channels with a programme on air, led by the viewer's own (recent, favourites, most watched), then the first
    /// channels of the lineup that have guide data. Upstream's "On now" strip.
    func onNow(limit: Int = 16, at date: Date = Date()) -> [IPTVLiveItem] {
        var out: [IPTVLiveItem] = []
        var seen = Set<String>()
        func push(_ channel: IPTVChannel) {
            guard !seen.contains(channel.id) else { return }
            let entry = item(for: channel, at: date)
            guard entry.now.current != nil else { return }
            seen.insert(channel.id)
            out.append(entry)
        }
        for channel in recentChannels(limit: 20) + favoriteChannels + mostWatched(limit: 20) { push(channel) }
        for channel in lineup.channels.prefix(600) {
            if out.count >= limit { break }
            push(channel)
        }
        return out
    }

    /// The hero row of the ten-foot Live screen: favourites first, then the channels most worth showing right now.
    ///
    /// Upstream's ranking: a programme on air (+40) with artwork (+14), a major network (+12), a logo (+10), a channel
    /// number (+8), an unambiguous guide match (+6), a favourite (+20), up to +18 for plays, a nudge for programmes that
    /// just started and against ones about to end, minus penalties for backups, 24/7 loops, test feeds and the like.
    /// Favourites always make the row; others need a programme or a score of at least 8, and a lineup with neither
    /// still gets `heroMinimumCells` tiles.
    func liveNow(limit: Int = IPTVStore.heroCells, at date: Date = Date()) -> [IPTVLiveItem] {
        let epg = IPTVEPGStore.shared
        var pool = onNow(limit: 16, at: date)
        var seen = Set(pool.map(\.id))
        for channel in lineup.channels.prefix(IPTVLineup.scanCap) where seen.insert(channel.id).inserted {
            pool.append(item(for: channel, at: date))
        }
        guard !pool.isEmpty else { return [] }

        struct Scored { var item: IPTVLiveItem; var order: Int; var score: Int; var favorite: Bool }
        let playCounts = Dictionary(stats.map { ($0.id, $0.count) }, uniquingKeysWith: { a, _ in a })
        var scored: [Scored] = pool.enumerated().map { order, entry in
            let channel = entry.channel
            var score = 0
            if let current = entry.now.current {
                score += 40
                if current.icon != nil { score += 14 }
                let progress = entry.now.progress ?? 0
                if progress >= 0.9 { score -= 8 } else if progress <= 0.15 { score += 6 } else if progress <= 0.55 { score += 3 }
            }
            if lineup.networkChannelIDs.contains(channel.id) { score += 12 }
            if channel.logo != nil { score += 10 }
            if channel.declaredNumber != nil { score += 8 }
            if epg.tvgCount(for: channel) == 1 { score += 6 }
            let favorite = favoriteIDs.contains(channel.id)
            if favorite { score += 20 }
            score += min(18, 6 * (playCounts[channel.id] ?? 0))
            if let index = lineup.index(of: channel.id) { score += lineup.junkPenalty(at: index) }
            return Scored(item: entry, order: order, score: score, favorite: favorite)
        }
        scored.sort {
            if $0.favorite != $1.favorite { return $0.favorite }
            return $0.score != $1.score ? $0.score > $1.score : $0.order < $1.order
        }
        var picked = scored.filter { $0.favorite || $0.item.now.current != nil || $0.score >= Self.admitMinimum }.prefix(limit).map(\.item)
        if picked.count < Self.heroMinimumCells { picked = scored.prefix(min(Self.heroMinimumCells, scored.count)).map(\.item) }
        return picked
    }
}
