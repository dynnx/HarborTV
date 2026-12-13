import Foundation

/// The Anime room's hero carousel.
struct AnimeHeroSelection: Hashable {
    /// Slides in display order, each with a backdrop (and a logo when one exists).
    var slides: [MediaItem]
    /// Where a slide is trending, by item id: "MAL" or "AniList". Award winners carry their award instead.
    var trendingSource: [String: String]
    /// Award badges by item id.
    var awards: [String: AnimeAwardWin]

    /// The slide to open on: an award winner with a backdrop and a logo, else any award winner,
    /// else the first slide with both, else the first slide.
    var featured: MediaItem? {
        let winners = slides.filter { awards[$0.id] != nil && $0.backdrop != nil }
        return winners.first { $0.logo != nil } ?? winners.first
            ?? slides.first { $0.backdrop != nil && $0.logo != nil } ?? slides.first { $0.backdrop != nil }
    }
    /// `slides` with the featured one moved to the front.
    var ordered: [MediaItem] {
        guard let featured else { return slides }
        return [featured] + slides.filter { $0.id != featured.id }
    }

    static let empty = AnimeHeroSelection(slides: [], trendingSource: [:], awards: [:])
}

/// Picks the hero slides: Harbor's hosted, pre-arted list when it is reachable, otherwise a mix built from the room's
/// own rails (award winners first, then AniList trending, MAL top airing, airing now and popular) with art resolved per slide.
enum AnimeHero {
    private static let hostedURL = "https://harborcommunity.site/api/hero/anime.json"
    private static let ttl: TimeInterval = 3 * 3600

    struct HostedItem: Hashable {
        var item: MediaItem
        /// "Airing", "MyAnimeList", "AniList" or "Top"
        var source: String?
    }

    /// Harbor's hosted hero list (refreshed every three hours; a stale copy is served when it cannot be reached).
    static func hosted() async -> [HostedItem] {
        guard let json = try? await HTTP.json(JSONValue.self, hostedURL, ttl: ttl) else { return [] }
        return (json["items"]?.array ?? []).compactMap { r in
            guard let id = r["id"]?.string?.nilIfEmpty, let name = r["name"]?.string?.nilIfEmpty, let background = r["background"]?.url else { return nil }
            AnimeFormatRegistry.mark(id, isMovie: r["format"]?.string == "MOVIE")
            if let country = r["country"]?.string?.nilIfEmpty { AnimeOrigins.record(id, country) }
            let item = MediaItem(id: id, type: .anime, title: name, poster: r["poster"]?.url, backdrop: background, logo: r["logo"]?.url,
                                 overview: r["description"]?.string?.nilIfEmpty, year: AnimeText.year(r["year"]?.string),
                                 rating: r["rating"]?.double)
            return HostedItem(item: item, source: r["source"]?.string)
        }
    }

    static func sourceLabel(_ source: String?) -> String { source == "MyAnimeList" ? "MAL" : "AniList" }

    private static func clean(_ item: MediaItem) -> MediaItem {
        guard !item.isAnimeMovie else { return item }
        var item = item
        item.title = AnimeText.stripFranchiseSuffix(item.title)
        return item
    }

    private static func selection(_ slides: [MediaItem], _ trending: [String: String]) -> AnimeHeroSelection {
        var awards: [String: AnimeAwardWin] = [:]
        for slide in slides { if let win = AnimeAwards.topAward(for: slide) { awards[slide.id] = win } }
        return AnimeHeroSelection(slides: slides, trendingSource: trending.filter { awards[$0.key] == nil }, awards: awards)
    }

    /// The hero for the room.
    /// - Parameters:
    ///   - rails: items already loaded per rail id (see `AnimeRail.specs`); used when the hosted list is unavailable.
    ///   - anilistTrending: AniList's trending titles, when loaded.
    ///   - watchedIDs: ids to keep out of the hero when "hide watched" is on.
    ///   - seed: fixes the shuffle; pass the same seed to get the same hero.
    static func load(rails: [String: [MediaItem]] = [:], anilistTrending: [MediaItem] = [], watchedIDs: Set<String> = [],
                     seed: Int = Int.random(in: 0..<0x7fff_ffff)) async -> AnimeHeroSelection {
        let hostedItems = await hosted()
        if hostedItems.count >= 3 {
            let built = fromHosted(hostedItems, watchedIDs: watchedIDs, seed: seed)
            if built.slides.count >= 3 { return await upgradeFromCurated(built) }
        }
        let built = fromRails(rails, anilistTrending: Array(anilistTrending.prefix(30)), watchedIDs: watchedIDs, seed: seed)
        guard built.slides.count >= 3 else { return built.slides.isEmpty ? .empty : await resolveArt(built, watchedIDs: watchedIDs) }
        return await resolveArt(built, watchedIDs: watchedIDs)
    }

    /// Hosted list: the three top airing titles lead, award winners are threaded in, the rest is shuffled. Eight slides.
    static func fromHosted(_ items: [HostedItem], watchedIDs: Set<String> = [], seed: Int) -> AnimeHeroSelection {
        var rng = AnimeRNG(seed: seed)
        let pool = items.filter { !AnimeCatalog.isFiltered($0.item, watchedIDs: watchedIDs) && $0.item.backdrop != nil }
        let winners = rng.shuffled(pool.filter { AnimeAwards.isWinner($0.item) })
        let airingRanked = pool.filter { $0.source == "Airing" && !AnimeAwards.isWinner($0.item) }
        let airing = rng.shuffled(airingRanked)
        let rest = rng.shuffled(pool.filter { $0.source != "Airing" && !AnimeAwards.isWinner($0.item) })
        var out: [MediaItem] = []
        var trending: [String: String] = [:]
        var seen = Set<String>()
        func take(_ list: [HostedItem], _ n: Int, labeled: Bool = false) {
            var taken = 0
            for entry in list {
                if taken >= n || out.count >= 8 { break }
                guard seen.insert(entry.item.id).inserted else { continue }
                if labeled, !AnimeAwards.isWinner(entry.item) { trending[entry.item.id] = sourceLabel(entry.source) }
                out.append(clean(entry.item))
                taken += 1
            }
        }
        take(airingRanked, 3, labeled: true)
        take(winners, 1)
        take(rest, 2, labeled: true)
        take(winners, 1)
        take(airing + rest, 8, labeled: true)
        let lead = Array(out.prefix(3))
        return selection(lead + rng.shuffled(Array(out.dropFirst(3))), trending)
    }

    /// From the room's rails: two award winners, then AniList trending, MAL top airing, airing now and popular, twelve at most, shuffled.
    static func fromRails(_ rails: [String: [MediaItem]], anilistTrending: [MediaItem], watchedIDs: Set<String> = [], seed: Int) -> AnimeHeroSelection {
        var rng = AnimeRNG(seed: seed)
        func usable(_ item: MediaItem) -> Bool { (item.backdrop ?? item.poster) != nil && !AnimeCatalog.isFiltered(item, watchedIDs: watchedIDs) }
        func rail(_ id: String) -> [MediaItem] { (rails[id] ?? []).filter(usable) }
        var all: [MediaItem] = []
        var allIDs = Set<String>()
        for spec in AnimeRail.specs {
            for item in rail(spec.id) where allIDs.insert(item.id).inserted { all.append(item) }
        }
        let anilist = anilistTrending.filter(usable)
        let winners = rng.shuffled((all + anilist).filter(AnimeAwards.isWinner))
        let trending = rng.shuffled(rail("top-airing"))
        let popular = rng.shuffled(rail("popular"))
        let airing = rng.shuffled(rail("airing"))
        let anilistTrend = rng.shuffled(anilist)
        var out: [MediaItem] = []
        var sources: [String: String] = [:]
        var seen = Set<String>()
        func take(_ list: [MediaItem], _ n: Int, _ source: String? = nil) {
            var taken = 0
            for item in list {
                if taken >= n || out.count >= 12 { break }
                guard seen.insert(item.id).inserted else { continue }
                if let source, !AnimeAwards.isWinner(item) { sources[item.id] = source }
                out.append(clean(item))
                taken += 1
            }
        }
        take(winners, 2)
        take(anilistTrend, 2, "AniList")
        take(trending, 2, "MAL")
        take(airing, 2, "MAL")
        take(popular, 1, "MAL")
        take(anilistTrend, 3, "AniList")
        take(trending, 3, "MAL")
        take(airing, 3, "MAL")
        take(rng.shuffled(all + anilistTrend), 12)
        return selection(rng.shuffled(out), sources)
    }

    /// Swaps in curated 16:9 backdrops and logos where Harbor's table has them (never an AniList banner).
    private static func upgradeFromCurated(_ built: AnimeHeroSelection) async -> AnimeHeroSelection {
        var slides = built.slides
        for index in slides.indices {
            guard let art = await AnimeCuratedArtTable.shared.art(slides[index].id, isMovie: slides[index].isAnimeMovie) else { continue }
            if let bg = art.backdrop, !bg.absoluteString.contains("anilist.co") { slides[index].backdrop = bg }
            if let logo = art.logoURL { slides[index].logo = logo }
        }
        var out = built
        out.slides = slides
        return out
    }

    /// Resolves real art for the first six slides of a rail-built hero, one franchise per slide.
    private static func resolveArt(_ built: AnimeHeroSelection, watchedIDs: Set<String>) async -> AnimeHeroSelection {
        await AnimeOrigins.enrich(built.slides)
        let picks = Array(built.slides.filter { !AnimeCatalog.isFiltered($0, watchedIDs: watchedIDs) }.prefix(6))
        let hydrated = await withTaskGroup(of: (Int, MediaItem).self) { group -> [MediaItem] in
            for (index, pick) in picks.enumerated() {
                group.addTask {
                    let art = await AnimeArtwork.heroArt(for: pick)
                    var slide = pick
                    slide.backdrop = art.backdrop ?? pick.backdrop ?? pick.poster
                    slide.logo = art.logo ?? pick.logo
                    return (index, slide)
                }
            }
            var rows = picks
            for await (index, slide) in group { rows[index] = slide }
            return rows
        }
        return selection(hydrated, built.trendingSource)
    }

    /// More slides to append after the hero's own: curated titles with real backdrops, skipping franchises already shown.
    static func extraSlides(after selection: AnimeHeroSelection, watchedIDs: Set<String> = [], limit: Int = 40) async -> [MediaItem] {
        var seenBackdrops = Set(selection.slides.compactMap(\.backdrop))
        var seenFranchises = Set(selection.slides.map { AnimeText.franchiseKey($0.title) })
        var out: [MediaItem] = []
        for item in await AnimeCuratedArtTable.shared.heroPool() {
            guard out.count < limit, let backdrop = item.backdrop, !seenBackdrops.contains(backdrop),
                  !AnimeCatalog.isFiltered(item, watchedIDs: watchedIDs) else { continue }
            let franchise = AnimeText.franchiseKey(item.title)
            if !franchise.isEmpty, !seenFranchises.insert(franchise).inserted { continue }
            seenBackdrops.insert(backdrop)
            out.append(item)
        }
        return out
    }
}
