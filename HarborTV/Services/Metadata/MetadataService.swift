import Foundation

/// The one entry point for title metadata. With a TMDB key details come from TMDB and are completed by Cinemeta's
/// episode list; without one Cinemeta alone answers. Ratings, awards and extra artwork are layered on from whatever
/// keys the user has.
enum MetadataService {
    /// Whether the rich (TMDB) path is available.
    static var hasTMDB: Bool { TMDBClient.shared.hasKey }

    // MARK: Detail

    static func detail(for seed: MediaItem) async throws -> TitleDetail {
        var item = seed
        let parsed = TMDBClient.parseID(item.id)
        if item.tmdbID == nil, let parsed { item.tmdbID = parsed.id }
        if item.imdbID == nil, item.id.hasPrefix("tt") { item.imdbID = item.id.split(separator: ":").first.map(String.init) }
        var kind = parsed?.kind ?? TMDBKind(item.type)
        let cinemetaType: MediaType = item.type == .movie ? .movie : .series

        // Cinemeta is asked up front when the IMDb id is already known: shows need its episode ids either way.
        let earlyIMDb = item.imdbID
        async let earlyCinemeta: CinemetaMeta? = earlyIMDb == nil ? nil : cinemeta(cinemetaType, imdbID: earlyIMDb!)

        var detail: TitleDetail?
        var tmdbFailure: Error?
        if TMDBClient.shared.hasKey {
            var tmdbID = item.tmdbID
            if tmdbID == nil, let imdb = item.imdbID, let found = await TMDBIDResolver.shared.tmdbID(imdbID: imdb, type: item.type) {
                tmdbID = found.id
                kind = found.kind
            }
            if let tmdbID {
                do {
                    detail = try await TMDBDetailBuilder.build(kind: kind, id: tmdbID, seed: item)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    // An invalid key or a TMDB outage must not blank the page while Cinemeta can still answer.
                    tmdbFailure = error
                }
            }
        }

        var cinemetaMeta = await earlyCinemeta
        if cinemetaMeta == nil, earlyIMDb == nil, let imdb = detail?.item.imdbID, detail?.isEpisodic == true {
            cinemetaMeta = await cinemeta(.series, imdbID: imdb)
        }

        var result: TitleDetail
        if var tmdbDetail = detail {
            if let cinemetaMeta { merge(cinemetaMeta, into: &tmdbDetail) }
            result = tmdbDetail
        } else if let cinemetaMeta {
            result = await cinemetaDetail(cinemetaMeta, seed: item)
        } else if item.imdbID != nil || item.tmdbID != nil {
            if item.tmdbID != nil, item.imdbID == nil, !TMDBClient.shared.hasKey { throw MetadataError.missingTMDBKey }
            throw tmdbFailure ?? MetadataError.notFound
        } else {
            // Kitsu, MAL and addon-native ids are described by their own addons; hand back what the card knows.
            result = TitleDetail(item: item, source: .item)
        }
        try Task.checkCancellation()
        await addExtras(to: &result)
        return result
    }

    private static func cinemeta(_ type: MediaType, imdbID: String) async -> CinemetaMeta? {
        try? await CinemetaClient.meta(type, imdbID: imdbID)
    }

    // MARK: Cinemeta

    /// Stable negative ids for Cinemeta's name-only credits (upstream's `synthId`), so they never collide with TMDB person ids.
    static func syntheticPersonID(_ name: String) -> Int {
        var h: Int32 = 5381
        for unit in name.utf16 { h = ((h &<< 5) &+ h) ^ Int32(unit) }
        let magnitude = abs(Int(h))
        return -(magnitude == 0 ? 1 : magnitude)
    }

    private static func nameCredits(_ names: [String], role: String? = nil) -> [Credit] {
        names.map { Credit(id: syntheticPersonID($0), name: $0, role: role, photo: nil) }
    }

    private static func seasons(from meta: CinemetaMeta) -> [TitleDetail.Season] {
        meta.seasons.map {
            TitleDetail.Season(number: $0.number, name: $0.name ?? ($0.number == 0 ? "Specials" : "Season \($0.number)"),
                               overview: $0.overview, poster: $0.poster, episodeCount: $0.episodeCount ?? 0, airDate: $0.airDate)
        }.sorted { ($0.number == 0 ? Int.max : $0.number) < ($1.number == 0 ? Int.max : $1.number) }
    }

    private static func airing(from episodes: [Episode]) -> (next: TitleDetail.AiringEpisode?, last: TitleDetail.AiringEpisode?) {
        let dated = episodes.filter { $0.season > 0 && $0.released != nil }.sorted { $0.released! < $1.released! }
        let now = Date()
        func airing(_ e: Episode?) -> TitleDetail.AiringEpisode? {
            e.map { TitleDetail.AiringEpisode(season: $0.season, number: $0.number, name: $0.title, airDate: $0.released) }
        }
        return (airing(dated.first { $0.released! > now }), airing(dated.last { $0.released! <= now }))
    }

    private static func cinemetaDetail(_ meta: CinemetaMeta, seed: MediaItem) async -> TitleDetail {
        var item = meta.item
        item.type = seed.type == .anime ? .anime : meta.item.type
        item.poster = item.poster ?? seed.poster
        item.backdrop = item.backdrop ?? seed.backdrop
        item.logo = item.logo ?? seed.logo
        item.overview = item.overview ?? seed.overview
        item.tmdbID = item.tmdbID ?? seed.tmdbID
        item.sourceAddon = seed.sourceAddon
        var detail = TitleDetail(item: item, source: .cinemeta)
        detail.tvdbID = meta.tvdbID
        detail.countries = meta.countries
        detail.cast = nameCredits(meta.cast)
        detail.directors = nameCredits(meta.directors, role: "Director")
        detail.writers = nameCredits(meta.writers, role: "Writer")
        detail.trailers = meta.trailers.map { TitleDetail.Trailer(key: $0.youtubeID, name: $0.title, type: "Trailer") }
        detail.seasons = seasons(from: meta)
        detail.episodes = meta.episodes
        detail.numberOfEpisodes = meta.episodes.filter { $0.season > 0 }.count
        (detail.nextEpisode, detail.lastEpisode) = airing(from: meta.episodes)
        detail.ratings.imdb = meta.imdbRating
        // Without TMDB there are no recommendations; upstream shows the top titles of the primary genre instead.
        if let genre = item.genres.first, let related = try? await CinemetaClient.top(item.type == .movie ? .movie : .series, genre: genre) {
            detail.similar = Array(related.filter { $0.id != item.id }.prefix(30))
        }
        return detail
    }

    /// Adds what only Cinemeta has to a TMDB detail: stream-addressable episodes, the IMDb rating, a logo fallback.
    private static func merge(_ meta: CinemetaMeta, into detail: inout TitleDetail) {
        if detail.isEpisodic {
            detail.episodes = meta.episodes
            if detail.seasons.isEmpty { detail.seasons = seasons(from: meta) }
            if detail.numberOfEpisodes == 0 { detail.numberOfEpisodes = meta.episodes.filter { $0.season > 0 }.count }
            let (next, last) = airing(from: meta.episodes)
            if detail.nextEpisode == nil { detail.nextEpisode = next }
            if detail.lastEpisode == nil { detail.lastEpisode = last }
        }
        if detail.item.logo == nil { detail.item.logo = meta.item.logo }
        if detail.item.backdrop == nil { detail.item.backdrop = meta.item.backdrop }
        if detail.item.poster == nil { detail.item.poster = meta.item.poster }
        if detail.item.runtimeMinutes == nil { detail.item.runtimeMinutes = meta.item.runtimeMinutes }
        if detail.tvdbID == nil { detail.tvdbID = meta.tvdbID }
        if detail.trailers.isEmpty {
            detail.trailers = meta.trailers.map { TitleDetail.Trailer(key: $0.youtubeID, name: $0.title, type: "Trailer") }
        }
        detail.ratings.imdb = meta.imdbRating
    }

    // MARK: Extras

    /// Ratings, awards and Fanart art. Each has a deadline: a slow third party delays nothing but itself, and what
    /// arrives is cached so the next visit is complete.
    private static func addExtras(to detail: inout TitleDetail) async {
        let item = detail.item
        let known = detail.ratings
        let tmdbKind = detail.tmdbKind ?? TMDBKind(item.type)
        let tvdbID = detail.tvdbID
        let isSeries = item.type != .movie

        async let ratingsTask = MetadataSupport.withDeadline(6) {
            await MetadataRatingsService.ratings(imdbID: item.imdbID, type: isSeries ? .series : .movie, malID: item.malID, known: known)
        }
        async let awardsTask: [AwardEntry]? = item.imdbID == nil ? nil : MetadataSupport.withDeadline(6) {
            await AwardsService.awards(imdbID: item.imdbID!, isSeries: isSeries, title: item.title, year: item.year)
        }
        async let fanartTask = MetadataSupport.withDeadline(4) {
            await ArtworkService.fanart(kind: tmdbKind, tmdbID: item.tmdbID, tvdbID: tvdbID)
        }
        let (rated, awards, fanart) = await (ratingsTask, awardsTask, fanartTask)

        if let rated {
            detail.ratings = rated.ratings
            if detail.item.certification == nil { detail.item.certification = rated.omdb?.rated }
            if let omdbAwards = rated.omdb?.awards {
                detail.totalWins = omdbAwards.totalWins > 0 ? omdbAwards.totalWins : nil
                detail.totalNominations = omdbAwards.totalNominations > 0 ? omdbAwards.totalNominations : nil
                detail.awards = AwardsService.tally(omdbAwards)
            }
        }
        if let awards, !awards.isEmpty { detail.awards = AwardsService.tally(awards) }
        detail.heroAwards = AwardsService.heroTallies(detail.awards)
        if let primary = detail.ratings.primary { detail.item.rating = primary }

        if let fanart {
            if detail.item.logo == nil { detail.item.logo = fanart.logo }
            if detail.item.backdrop == nil { detail.item.backdrop = fanart.backdrop }
            if detail.item.poster == nil { detail.item.poster = fanart.poster }
            let known = Set(detail.gallery.backdrops)
            detail.gallery.backdrops += fanart.backdrops.filter { !known.contains($0) }.prefix(12)
            for index in detail.seasons.indices where detail.seasons[index].poster == nil {
                detail.seasons[index].poster = fanart.seasonPosters[detail.seasons[index].number]
            }
        }
    }

    /// All scores for a title, without the rest of the detail (for refreshing a page whose ratings missed the deadline).
    static func ratings(for item: MediaItem) async -> TitleRatings {
        await MetadataRatingsService.ratings(imdbID: item.imdbID, type: item.type == .movie ? .movie : .series,
                                             malID: item.malID).ratings
    }

    /// IMDb ratings of a show's episodes keyed "season:episode", from Harbor's keyless mirror.
    static func episodeRatings(for detail: TitleDetail) async -> [String: Double] {
        guard let imdb = detail.item.imdbID else { return [:] }
        return await MetadataRatingsService.harborEpisodeRatings(imdb)
    }

    // MARK: Episodes

    private static func isPlaceholderTitle(_ title: String, number: Int) -> Bool {
        let trimmed = title.trimmingCharacters(in: .whitespaces).lowercased()
        return trimmed.isEmpty || trimmed == "episode \(number)" || trimmed == "episode #\(number)" || trimmed == "tba"
    }

    private static func containsJapanese(_ text: String?) -> Bool {
        guard let text else { return false }
        return text.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) || (0x3400...0x4DBF).contains($0.value) || (0x4E00...0x9FFF).contains($0.value) }
    }

    /// One season's episodes, complete: Cinemeta's ids (what stream addons expect) carrying TMDB's text, stills,
    /// runtimes and scores when there is a key. Works with either source alone.
    static func episodes(for detail: TitleDetail, season: Int) async -> [Episode] {
        var base = detail.episodes(inSeason: season)
        if base.isEmpty, detail.episodes.isEmpty, let imdb = detail.item.imdbID {
            base = ((try? await CinemetaClient.episodes(imdbID: imdb)) ?? []).filter { $0.season == season }
        }
        let client = TMDBClient.shared
        guard client.hasKey, let showID = detail.item.tmdbID, detail.tmdbKind != .movie, detail.item.type != .movie,
              var raw = try? await client.season(showID: showID, number: season) else { return base }

        // TMDB falls back to the original Japanese text when a translation is missing; English reads better than that.
        let languageBase = client.languageBase
        if !languageBase.isEmpty, languageBase != "en", languageBase != "ja",
           (raw.episodes ?? []).contains(where: { containsJapanese($0.name) || containsJapanese($0.overview) }),
           let english = try? await client.season(showID: showID, number: season, language: "en-US"), english.episodes != nil {
            raw = english
        }

        let prefix = detail.item.imdbID ?? "tmdb:\(showID)"
        let fromTMDB: [Episode] = (raw.episodes ?? []).compactMap { e in
            guard let number = e.episodeNumber else { return nil }
            return Episode(id: "\(prefix):\(season):\(number)", title: e.name?.nilIfEmpty ?? "Episode \(number)",
                           season: e.seasonNumber ?? season, number: number, overview: e.overview?.nilIfEmpty,
                           thumbnail: TMDBClient.still(e.stillPath, size: TMDBClient.ImageSize.stillLarge),
                           released: MetadataDates.day(e.airDate), runtimeMinutes: e.runtime.flatMap { $0 > 0 ? $0 : nil },
                           rating: MetadataSupport.validRating(e.voteAverage))
        }
        guard !base.isEmpty else { return fromTMDB }

        let tmdbByNumber = Dictionary(fromTMDB.map { ($0.number, $0) }, uniquingKeysWith: { a, _ in a })
        var merged = base.map { episode -> Episode in
            guard let rich = tmdbByNumber[episode.number] else { return episode }
            var out = episode
            if !isPlaceholderTitle(rich.title, number: rich.number) { out.title = rich.title }
            out.overview = rich.overview ?? episode.overview
            out.thumbnail = rich.thumbnail ?? episode.thumbnail
            out.released = episode.released ?? rich.released
            out.runtimeMinutes = rich.runtimeMinutes ?? episode.runtimeMinutes
            out.rating = rich.rating ?? episode.rating
            return out
        }
        // Episodes TMDB already lists but Cinemeta has not picked up yet.
        let knownNumbers = Set(base.map(\.number))
        merged += fromTMDB.filter { !knownNumbers.contains($0.number) }
        return merged.sorted { $0.number < $1.number }
    }

    /// The whole show in play order (specials last), each season enriched as in `episodes(for:season:)`.
    static func allEpisodes(for detail: TitleDetail) async -> [Episode] {
        let numbers = detail.seasons.map(\.number)
        guard !numbers.isEmpty else { return detail.episodes }
        return await withTaskGroup(of: (Int, [Episode]).self) { group in
            for number in numbers { group.addTask { (number, await episodes(for: detail, season: number)) } }
            var bySeason: [Int: [Episode]] = [:]
            for await (number, list) in group { bySeason[number] = list }
            return numbers.flatMap { bySeason[$0] ?? [] }
        }
    }

    // MARK: Ids

    /// Fills in the missing one of the IMDb / TMDB ids and promotes the id to the IMDb id, as stream addons need.
    static func resolveIDs(_ item: MediaItem) async -> MediaItem {
        guard TMDBClient.shared.hasKey else {
            var item = item
            if item.tmdbID == nil, let imdb = item.imdbID, let hit = TMDBIDResolver.shared.cachedTMDBID(imdbID: imdb) { item.tmdbID = hit.id }
            return item
        }
        return await TMDBIDResolver.shared.resolved(item)
    }
}
