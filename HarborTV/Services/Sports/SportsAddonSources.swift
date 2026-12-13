import Foundation

/// Sports and live-TV catalogs of installed Stremio addons, searched for a game (port of upstream's addon-sources).
/// A listing counts only when its title names the fixture, or a channel the feed lists as the broadcaster.
enum SportsAddonSources {
    struct Listing: Sendable {
        enum Match: Sendable { case event, channel }
        var addon: InstalledAddon
        var item: MediaItem
        var typeString: String
        var match: Match
        var key: String { "\(addon.transportUrl)|\(typeString)|\(item.id)" }
    }

    private struct Request: Sendable {
        var addon: InstalledAddon
        var catalog: AddonCatalog
        var extras: [String: String]
    }

    private static let sportsWords = SportsPattern(
        "sport|iptv|live\\s*tv|football|soccer|basketball|baseball|cricket|hockey|rugby|tennis|boxing|combat|ufc|mma|wrestling|motorsport|racing|esports",
        caseInsensitive: true)
    private static let liveTypes = SportsPattern("^(tv|channel|sports?|events?|live)$", caseInsensitive: true)
    private static let allOption = SportsPattern("^(all|sports?)$", caseInsensitive: true)
    private static let sportPatterns: [(String, SportsPattern)] = [
        ("football", SportsPattern("american.?football|\\bnfl\\b", caseInsensitive: true)),
        ("soccer", SportsPattern("football|soccer", caseInsensitive: true)),
        ("basketball", SportsPattern("basketball|\\bnba\\b", caseInsensitive: true)),
        ("baseball", SportsPattern("baseball|\\bmlb\\b", caseInsensitive: true)),
        ("hockey", SportsPattern("hockey", caseInsensitive: true)),
        ("combat", SportsPattern("fight|boxing|ufc|mma|combat", caseInsensitive: true)),
        ("motorsport", SportsPattern("motor.?sport|racing|formula", caseInsensitive: true)),
        ("tennis", SportsPattern("tennis", caseInsensitive: true)),
        ("rugby", SportsPattern("rugby", caseInsensitive: true)),
        ("golf", SportsPattern("golf", caseInsensitive: true)),
        ("cricket", SportsPattern("cricket", caseInsensitive: true)),
        ("aussie", SportsPattern("\\bafl\\b|australian", caseInsensitive: true)),
        ("esports", SportsPattern("esport", caseInsensitive: true)),
        ("darts", SportsPattern("darts", caseInsensitive: true)),
        ("snooker", SportsPattern("snooker|billiard", caseInsensitive: true)),
    ]

    private static func catalogSport(_ name: String) -> String? {
        sportPatterns.first { $0.1.test(name) }?.0
    }

    static func catalogs(of addon: InstalledAddon) -> [AddonCatalog] {
        let hints = addon.manifest.behaviorHints
        if hints?.adult == true || hints?.configurationRequired == true { return [] }
        let sportsAddon = sportsWords.test("\(addon.manifest.id) \(addon.manifest.name)")
        return (addon.manifest.catalogs ?? []).filter { c in
            !c.id.isEmpty && !c.type.isEmpty && c.type != "addon_catalog"
                && (liveTypes.test(c.type) || sportsAddon || sportsWords.test("\(c.id) \(c.name ?? "")"))
        }
    }

    private static func requests(_ addons: [InstalledAddon], game: SportsGame) -> [Request] {
        let group = game.group.isEmpty ? nil : game.group
        let lists = addons.map { addon in
            (addon, catalogs(of: addon).filter { c in
                guard let group, let sport = catalogSport(c.name ?? "") else { return true }
                return sport == group
            })
        }
        var out: [Request] = []
        let passes = lists.map { $0.1.count }.max() ?? 0
        // Round-robin keeps a many-catalog addon from hiding another installed source.
        for pass in 0..<passes where out.count < 32 {
            for (addon, catalogs) in lists where pass < catalogs.count {
                let catalog = catalogs[pass]
                var extras: [String: String] = [:]
                var usable = true
                for extra in catalog.extra ?? [] where extra.isRequired == true && extra.name != "search" {
                    let options = extra.options ?? []
                    let option = group.flatMap { g in options.first { catalogSport($0) == g } }
                        ?? options.first { allOption.test($0) } ?? options.first
                    guard let option else { usable = false; break }
                    extras[extra.name] = option
                }
                if !usable { continue }
                if catalog.supportsSearch {
                    var queries: [String] = []
                    for name in [game.home.name, game.away.name] where !name.isEmpty && !queries.contains(name) { queries.append(name) }
                    if queries.isEmpty, let name = game.context?.name, !name.isEmpty { queries.append(name) }
                    for query in queries.prefix(2) where out.count < 32 {
                        out.append(Request(addon: addon, catalog: catalog, extras: extras.merging(["search": query]) { _, new in new }))
                    }
                } else if out.count < 32 {
                    out.append(Request(addon: addon, catalog: catalog, extras: extras))
                }
            }
        }
        return out
    }

    private static func listings(_ items: [MediaItem], request: Request, game: SportsGame,
                                 evidence: SportsEventEvidence, networks: [String]) -> [Listing] {
        let codes = [game.home.abbr, game.away.abbr].map(SportsEventEvidence.normalize)
        let eventTitle = SportsEventEvidence.normalize(game.context?.name ?? "")
        return items.prefix(1500).compactMap { item in
            guard !item.id.isEmpty, !item.title.isEmpty else { return nil }
            let e = evidence.check(item.title)
            var datedConflict = false
            if let released = item.releaseDate, let start = game.start {
                datedConflict = abs(released.timeIntervalSince(start)) > 36 * 3600
            }
            let name = " \(SportsEventEvidence.normalize(item.title)) "
            let bothCodes = codes[0] != codes[1] && codes.allSatisfy { $0.count >= 3 && name.contains(" \($0) ") }
            let namedEvent = game.away.name.isEmpty && eventTitle.count >= 12 && eventTitle.split(separator: " ").count >= 3
                && name.contains(" \(eventTitle) ")
            let isEvent = !e.conflict && !datedConflict && (e.both || e.numberMatch || bothCodes || namedEvent)
            let isChannel = !e.conflict && networks.contains(SportsChannelMatcher.normalize(item.title))
            guard isEvent || isChannel else { return nil }
            return Listing(addon: request.addon, item: item, typeString: request.catalog.type, match: isEvent ? .event : .channel)
        }
    }

    /// Listings in installed addons that carry `game`, fixtures before broadcaster channels. Bounded to 24 seconds.
    static func listings(for game: SportsGame) async -> [Listing] {
        let addons = await MainActor.run { AddonStore.shared.enabledAddons }
        let reqs = requests(addons, game: game)
        guard !reqs.isEmpty else { return [] }
        let evidence = SportsEventEvidence(game: game)
        let networks = game.broadcasts.map(SportsChannelMatcher.normalize).filter { $0.count >= 3 }

        let search = Task { () -> [Listing] in
            await withTaskGroup(of: [Listing].self) { group in
                var pending = reqs.makeIterator()
                func add(_ request: Request) {
                    group.addTask {
                        var found: [Listing] = []
                        var skip = 0
                        // Up to three pages, stopping as soon as the fixture itself turns up.
                        for _ in 0..<(request.catalog.supportsSkip ? 3 : 1) {
                            if Task.isCancelled { break }
                            var extras = request.extras
                            if skip > 0 { extras["skip"] = String(skip) }
                            guard let items = try? await AddonClient.catalog(addon: request.addon, type: request.catalog.type,
                                                                              id: request.catalog.id, extra: extras), !items.isEmpty else { break }
                            let page = listings(items, request: request, game: game, evidence: evidence, networks: networks)
                            let known = Set(found.map(\.key))
                            found.append(contentsOf: page.filter { !known.contains($0.key) })
                            if page.contains(where: { $0.match == .event }) { break }
                            skip += items.count
                        }
                        return found
                    }
                }
                for _ in 0..<4 { if let r = pending.next() { add(r) } }
                var all: [Listing] = []
                for await rows in group {
                    all.append(contentsOf: rows)
                    if let r = pending.next() { add(r) }
                }
                return all
            }
        }
        let deadline = Task {
            try? await Task.sleep(for: .seconds(24))
            search.cancel()
        }
        let rows = await search.value
        deadline.cancel()

        var byKey: [String: Listing] = [:]
        var order: [String] = []
        for row in rows {
            if byKey[row.key] == nil { order.append(row.key); byKey[row.key] = row }
            else if row.match == .event { byKey[row.key] = row }
        }
        let merged = order.compactMap { byKey[$0] }
        return merged.filter { $0.match == .event } + merged.filter { $0.match == .channel }
    }

    /// The first stream of a listing that Apple TV can open directly (an http(s) URL; torrents and web pages are skipped).
    static func playbackRequest(for listing: Listing, game: SportsGame) async throws -> PlaybackRequest {
        let offers = try await AddonClient.streams(addon: listing.addon, type: listing.typeString, id: listing.item.id)
        for offer in offers {
            guard let raw = offer.url, let url = URL(string: raw), let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else { continue }
            var request = PlaybackRequest(url: url, title: listing.item.title)
            request.kind = .live
            request.headers = offer.requestHeaders
            request.subtitle = game.title
            request.sourceLabel = [listing.addon.manifest.name, offer.name].compactMap { $0 }.joined(separator: " · ")
            return request
        }
        throw SportsWatchError.nothingPlayable(listing.item.title)
    }

    static func sources(for game: SportsGame) async -> [SportsWatchSource] {
        await listings(for: game).prefix(12).map { listing in
            SportsWatchSource(
                id: "addon:\(listing.key)", title: listing.item.title,
                detail: listing.match == .event ? "\(listing.addon.manifest.name) · Event listing" : "\(listing.addon.manifest.name) · Broadcaster",
                kind: .addon, logo: listing.item.logo ?? listing.item.poster, isExact: listing.match == .event,
                play: {
                    let request = try await playbackRequest(for: listing, game: game)
                    PlayerPresenter.shared.play(request)
                })
        }
    }
}
