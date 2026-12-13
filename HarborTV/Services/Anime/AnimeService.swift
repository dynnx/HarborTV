import Foundation

/// The anime detail page's data: one Kitsu entry hydrated from Kitsu, the anime-kitsu addon, AniZip, MAL, AniList and TMDB.
enum AnimeService {
    enum Failure: LocalizedError {
        case notAnime
        case unavailable

        var errorDescription: String? {
            switch self {
            case .notAnime: return "This title has no anime entry."
            case .unavailable: return "Anime details are unavailable right now."
            }
        }
    }

    private static let cache = AnimeMemoryCache<AnimeDetail>(limit: 16)
    private static let inflight = AnimeInflight<AnimeDetail>()
    private static let sideSubtypes: Set<String> = ["ova", "ona", "special", "music"]
    private static let statusLabels = ["current": "Currently Airing", "finished": "Finished Airing", "tba": "TBA",
                                       "unreleased": "Unreleased", "upcoming": "Upcoming"]
    private static let formatLabels = ["tv": "TV", "movie": "Movie", "ova": "OVA", "ona": "ONA", "special": "Special", "music": "Music"]
    private static let studioRank = ["studio": 0, "production": 1, "licensor": 2]

    // MARK: Entry resolution

    /// The Kitsu entry a title stands for. The anime-kitsu addon is asked first with the original id (it lists a new
    /// sequel before the id graphs link it); ARM, Kitsu's own mappings and AniZip follow.
    static func kitsuID(for item: MediaItem) async -> Int? {
        if let id = item.kitsuID { return id }
        if item.isAnimeID {
            if let direct = await AnimeKitsuAddon.meta(item.id)?.kitsuID { return direct }
            if let mapped = await AnimeIDMapper.shared.kitsuID(for: item.id) { return mapped }
        }
        if let mal = item.malID, let mapped = await AnimeIDMapper.shared.kitsuID(for: "mal:\(mal)") { return mapped }
        if let imdb = item.imdbID, let mapped = await AnimeIDMapper.shared.kitsuID(imdb: imdb) { return mapped }
        if item.type != .movie, let tmdb = item.tmdbID, let mapped = await AnimeIDMapper.shared.kitsuID(tmdbShow: tmdb) { return mapped }
        return nil
    }

    /// The Kitsu entry for a title only Kitsu catalogues (a brand-new cour): the search hit whose normalised title is identical.
    static func kitsuID(title: String) async -> Int? {
        let wanted = AnimeText.normalized(title)
        guard !wanted.isEmpty else { return nil }
        return await KitsuClient.searchHits(title).filter { AnimeText.normalized($0.title) == wanted }
            .max { ($0.subtype == "TV" ? 1 : 0) < ($1.subtype == "TV" ? 1 : 0) }?.id
    }

    /// The id to query stream addons with for an episode of any anime title: "kitsu:<entry>:<episode>".
    /// Addons index anime by Kitsu, so a mal: or anilist: row is mapped first. Nil when no Kitsu entry is known.
    static func streamID(for item: MediaItem, episode: Int) async -> String? {
        var entry = await kitsuID(for: item)
        if entry == nil { entry = await kitsuID(title: item.title) }
        return entry.map { "kitsu:\($0):\(episode)" }
    }

    /// The id to query stream addons with for an anime film: "kitsu:<entry>".
    static func movieStreamID(for item: MediaItem) async -> String? {
        await kitsuID(for: item).map { "kitsu:\($0)" }
    }

    // MARK: Detail

    /// Full detail for an anime title (any of kitsu:, mal:, anilist:, anidb: ids, or a tt/tmdb item AniZip maps).
    /// Cached five minutes. Throws `.notAnime` when no Kitsu entry exists and `.unavailable` when Kitsu cannot be reached.
    static func detail(for item: MediaItem) async throws -> AnimeDetail {
        let language = AppSettings.shared[.metadataLanguage]
        let key = "\(item.id)|\(language)|\(AnimePolicy.tmdbKey.isEmpty ? 0 : 1)"
        if let hit = cache.get(key) { return hit }
        return try await inflight.value(key) {
            let detail = try await load(item, language: language)
            cache.set(key, detail, ttl: 5 * 60)
            return detail
        }
    }

    /// Only the episode list with stream ids, from the addon's video list: enough to start playback before the page has loaded.
    static func quickEpisodes(for item: MediaItem) async -> [Episode] {
        guard let kitsuID = await kitsuID(for: item), let addon = await AnimeKitsuAddon.meta("kitsu:\(kitsuID)") else { return [] }
        return AnimeEpisodeBuilder.finish(AnimeEpisodeBuilder.build(addon: addon, kitsu: []), kitsuID: kitsuID).episodes
    }

    private static func load(_ item: MediaItem, language: String) async throws -> AnimeDetail {
        guard let requested = await kitsuID(for: item) else { throw Failure.notAnime }
        var kitsuID = requested
        guard var anime = await KitsuClient.anime(kitsuID) else { throw Failure.unavailable }
        // A one-off OVA or special opens the TV series it belongs to.
        if (anime.episodeCount ?? 0) <= 1, sideSubtypes.contains((anime.subtype ?? "").lowercased()),
           let main = await KitsuClient.mainTVSeries(kitsuID), main != kitsuID, let mainAnime = await KitsuClient.anime(main) {
            kitsuID = main
            anime = mainAnime
        }
        let entry = kitsuID
        let root = anime
        let isMovie = root.isMovie

        async let addonTask = AnimeKitsuAddon.meta("kitsu:\(entry)")
        async let rawEpisodesTask = isMovie ? [] : KitsuClient.episodes(entry, limit: 100)
        async let streamersTask = KitsuClient.streamingLinks(entry)
        async let idsTask = AnimeIDMapper.shared.ids(kitsu: entry)
        async let aniZipTask = AnimeIDMapper.shared.mapping(kitsu: entry, required: [\.tmdb, \.mal])
        async let charactersTask = KitsuClient.characters(entry, limit: 30)
        async let relatedTask = KitsuClient.related(entry)
        async let studiosTask = KitsuClient.studios(entry)

        let (addon, rawEpisodes, aniZip, baseIDs, related) = await (addonTask, rawEpisodesTask, aniZipTask, idsTask, relatedTask)
        var ids = baseIDs
        if ids.imdb == nil { ids.imdb = addon?.imdbID }

        // Optional chrome runs beside the episode work and may time out without failing the page.
        let anilistID = ids.anilist
        let known = ids
        async let franchiseTask = optional(seconds: 12) { await AnimeFranchise.build(root: root, related: related, anilistID: anilistID) }
        async let recommendationTask = optional(seconds: 10) { await recommendations(root, anilistID: anilistID) }
        async let anilistDetailsTask: AnimeAniListDetails? = optional(seconds: 8) { anilistID == nil ? nil : await AnimeAniList.details(anilistID!) } ?? nil
        async let malTask: JikanScore? = known.mal == nil ? nil : JikanClient.score(known.mal!)
        async let artTask = optional(seconds: 10) { await art(root, ids: known, addon: addon, isMovie: isMovie) }

        // Episodes
        var drafts = AnimeEpisodeBuilder.build(addon: addon, kitsu: rawEpisodes)
        AnimeEpisodeBuilder.merge(&drafts, aniZip: aniZip, language: language)
        let seriesIMDb = ids.imdb ?? drafts.first { $0.imdbID != nil }?.imdbID
        AnimeEpisodeBuilder.addIMDbStills(&drafts, seriesIMDb: seriesIMDb)
        if AnimeEpisodeBuilder.hasUnnamed(drafts), let mal = ids.mal {
            AnimeEpisodeBuilder.applyMALTitles(&drafts, titles: await JikanClient.episodeTitles(mal), language: language)
        }
        let anilistDetails = await anilistDetailsTask
        // AniList's schedule is the authority for the next episode of a show that is airing.
        if let next = anilistDetails?.nextEpisode, let at = anilistDetails?.nextAiring, Set(drafts.map(\.seasonNumber)).count <= 1,
           let index = drafts.firstIndex(where: { $0.number == next && $0.seasonNumber > 0 && $0.imdbSeason != 0 }) {
            drafts[index].airdate = ISO8601DateFormatter().string(from: at)
        }
        let built = AnimeEpisodeBuilder.finish(drafts, kitsuID: entry)

        // People and companies
        var characters = await charactersTask.map { c in
            AnimeCharacter(id: c.id, name: c.name, image: c.image, role: c.role == "main" ? "Main" : "Supporting",
                           voiceActor: c.voiceActor, voiceActorImage: c.voiceActorImage)
        }
        if characters.isEmpty, let anilistID { characters = await AnimeAniList.characters(anilistID) }
        var studios: [String] = []
        for studio in await studiosTask.sorted(by: { (studioRank[$0.role] ?? 9) < (studioRank[$1.role] ?? 9) }) where !studios.contains(studio.name) {
            studios.append(studio.name)
        }
        if studios.isEmpty { studios = anilistDetails?.studios ?? [] }

        var streaming: [AnimeStreamingService] = []
        for link in await streamersTask where !streaming.contains(where: { $0.name == link.service }) {
            streaming.append(AnimeStreamingService(name: link.service, url: link.url, subtitles: link.subtitles, dubs: link.dubs))
        }

        let franchise = await franchiseTask ?? []
        let pool = await recommendationTask ?? []
        let excluded = Set([item.id, "kitsu:\(entry)"] + related.map { "kitsu:\($0.anime.id)" } + franchise.map(\.item.id))
        var names = Set<String>()
        let rails = pool.filter { !excluded.contains($0.id) && names.insert($0.title.trimmingCharacters(in: .whitespaces).lowercased()).inserted }

        let resolvedArt = await artTask
        let mal = await malTask
        if ids.tmdb == nil { ids.tmdb = resolvedArt?.tmdbID }
        var backdrops: [URL] = []
        for url in [resolvedArt?.backdrop, root.cover] + (resolvedArt?.gallery ?? []).map(Optional.some) {
            if let url, !backdrops.contains(url) { backdrops.append(url) }
        }

        let awards = AnimeAwards.wins(title: root.title, year: root.year)
        var hydrated = root.mediaItem
        hydrated.poster = root.poster ?? addon?.poster ?? item.poster
        hydrated.backdrop = resolvedArt?.backdrop ?? root.cover ?? addon?.background ?? item.backdrop
        hydrated.logo = resolvedArt?.logo ?? item.logo
        hydrated.rating = mal?.score ?? root.rating ?? item.rating
        hydrated.malID = ids.mal
        hydrated.imdbID = ids.imdb
        hydrated.tmdbID = ids.tmdb
        hydrated.releaseInfo = addon?.releaseInfo

        return AnimeDetail(
            item: hydrated, kitsuID: entry, requestedKitsuID: requested, ids: ids,
            titles: AnimeTitles(display: root.title, english: anilistDetails?.englishTitle ?? root.englishTitle,
                                romaji: anilistDetails?.romajiTitle ?? root.romajiTitle,
                                native: anilistDetails?.nativeTitle ?? root.nativeTitle, alternatives: root.altTitles),
            synopsis: root.synopsis, format: root.subtype.map { formatLabels[$0.lowercased()] ?? $0 }, isMovie: isMovie,
            status: root.status.map { statusLabels[$0] ?? $0 } ?? "", season: seasonLabel(root.startDate), year: root.year,
            startDate: AnimeText.date(root.startDate), endDate: AnimeText.date(root.endDate),
            episodeCount: root.episodeCount ?? (built.episodes.isEmpty ? nil : built.episodes.count), episodeLength: root.episodeLength,
            studios: studios, genres: root.genres, kitsuRating: root.rating, kitsuPopularityRank: root.popularityRank, mal: mal,
            ageRating: root.ageRating, ageRatingGuide: root.ageRatingGuide, source: anilistDetails?.source,
            trailerYouTubeID: root.trailerYouTubeID, episodes: built.episodes, episodeInfo: built.info,
            nextAiringEpisode: anilistDetails?.nextEpisode, nextAiring: anilistDetails?.nextAiring,
            characters: characters,
            related: related.map { AnimeRelatedEntry(role: $0.role, item: $0.anime.mediaItem) },
            franchise: franchise, recommendations: Array(rails.prefix(14)), similar: Array(rails.dropFirst(14).prefix(14)),
            streaming: streaming, awards: awards, backdrops: backdrops)
    }

    // MARK: Parts

    /// "Spring 2024" from a start date; anime seasons begin in January, April, July and October.
    static func seasonLabel(_ startDate: String?) -> String? {
        guard let startDate, startDate.count >= 7, let year = Int(startDate.prefix(4)),
              let month = Int(startDate.dropFirst(5).prefix(2)), (1...12).contains(month) else { return nil }
        return "\(["Winter", "Spring", "Summer", "Fall"][(month - 1) / 3]) \(year)"
    }

    /// AniList's recommendations first, then Kitsu titles that share the first genre.
    private static func recommendations(_ anime: KitsuAnime, anilistID: Int?) async -> [MediaItem] {
        var slugs = anime.genreSlugs
        if slugs.isEmpty {
            slugs = anime.genres.map {
                $0.lowercased().replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
            }.filter { !$0.isEmpty }
        }
        let genreSlugs = slugs
        async let recommended: [MediaItem] = anilistID == nil ? [] : AnimeAniList.recommendations(anilistID!)
        async let similar = KitsuClient.similarByGenres(genreSlugs, excluding: anime.id, limit: 34)
        return await recommended + similar.map(\.mediaItem)
    }

    private struct ResolvedArt {
        var backdrop: URL?
        var logo: URL?
        var tmdbID: Int?
        var gallery: [URL] = []
    }

    /// Logo: the addon's, then TVDB's clear logo, then TMDB's (a film may also use the curated one).
    /// Backdrop: curated (series only), TMDB, TVDB, Kitsu's cover; an AniList banner only when nothing else exists.
    private static func art(_ anime: KitsuAnime, ids: AnimeIDs, addon: AnimeKitsuAddonMeta?, isMovie: Bool) async -> ResolvedArt {
        async let tmdbTask = AnimeArtwork.tmdbArt(title: anime.title, year: anime.year, movie: isMovie, tmdbID: ids.tmdb)
        async let curatedTask = AnimeCuratedArtTable.shared.art("kitsu:\(anime.id)", isMovie: isMovie)
        var tvdb: (backgrounds: [URL], logos: [URL], posters: [URL]) = ([], [], [])
        if !isMovie, let tvdbID = ids.tvdb { tvdb = await AnimeArtwork.tvdbArt(series: tvdbID) }
        let (tmdb, curated) = await (tmdbTask, curatedTask)
        let logo = addon?.logo ?? tvdb.logos.first ?? tmdb?.logo ?? (isMovie ? curated?.logoURL : nil)
        var backdrop = AnimeArtwork.pickBackdrop(curated: isMovie ? nil : curated?.backdrop, tvdb: tvdb.backgrounds.first,
                                                 tmdb: tmdb?.backdrop ?? (isMovie ? curated?.backdrop : nil), kitsu: anime.cover)
        if backdrop == nil, let anilist = ids.anilist {
            backdrop = AnimeArtwork.pickBackdrop(banner: await AnimeAniList.art(anilist).banner)
        }
        return ResolvedArt(backdrop: backdrop, logo: logo, tmdbID: tmdb?.tmdbID, gallery: [tmdb?.backdrop].compactMap { $0 } + tvdb.backgrounds)
    }

    /// Runs optional work with a time budget; nil when it does not finish in time.
    private static func optional<T>(seconds: Double, _ work: @escaping () async -> T) async -> T? {
        await withTaskGroup(of: T?.self) { group in
            group.addTask { await work() }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }
}
