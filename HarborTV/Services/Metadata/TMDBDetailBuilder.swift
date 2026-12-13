import Foundation

/// Turns one TMDB detail response (plus the few follow-up requests upstream makes) into a `TitleDetail`.
enum TMDBDetailBuilder {
    private static let writerJobs: Set<String> = ["Writer", "Screenplay", "Story", "Teleplay", "Author", "Novel", "Original Story", "Original Series Creator"]
    private static let creditLimit = 80
    /// Season trailers are fetched for the most recent seasons only; a 30-season show would otherwise cost 30 requests.
    private static let seasonTrailerLimit = 8

    static func build(kind: TMDBKind, id: Int, seed: MediaItem) async throws -> TitleDetail {
        let client = TMDBClient.shared
        let language = client.language.isEmpty ? "en" : client.language
        let languageBase = TMDBClient.languageBase(language)
        let raw = try await client.details(kind: kind, id: id, language: language)
        let originalLanguage = raw.originalLanguage ?? ""

        // Follow-ups run together: English names for untranslated people, the collection, season trailers, a logo in
        // the original language when the preferred languages have none.
        async let englishNamesTask = englishPersonNames(kind: kind, id: id, needed: !languageBase.isEmpty && languageBase != "en")
        async let collectionTask: TMDBCollection? = raw.belongsToCollection?.id == nil ? nil : try? await client.collection(id: raw.belongsToCollection!.id!)
        async let seasonVideosTask = seasonVideos(kind: kind, id: id, seasons: raw.seasons ?? [], language: language)
        async let relatedNamesTask = englishRelatedNames(kind: kind, id: id, raw: raw, language: language)

        var logo = ArtworkService.pickLogo(raw.images?.logos, originalLanguage: originalLanguage)
        var posters = raw.images?.posters
        if logo == nil, !originalLanguage.isEmpty,
           !ArtworkService.imageLanguageParameter(originalLanguage: nil).split(separator: ",").contains(Substring(originalLanguage)),
           let assets = try? await client.images(kind: kind, id: id, originalLanguage: originalLanguage) {
            logo = ArtworkService.pickLogo(assets.logos, originalLanguage: originalLanguage)
            posters = assets.posters ?? posters
        }

        let englishNames = await englishNamesTask
        let seasonVideos = await seasonVideosTask
        let relatedNames = await relatedNamesTask
        let collection = await collectionTask

        // People: TMDB hands back the original-script name when it has no translation; English is the readable fallback.
        func displayName(id: Int, name: String?, original: String?) -> String {
            let localized = name ?? ""
            if let original, !original.isEmpty, localized == original, let english = englishNames[id] { return english }
            return localized
        }
        let aggregate = raw.aggregateCredits
        let castSource = (aggregate?.cast?.isEmpty == false ? aggregate?.cast : raw.credits?.cast) ?? []
        let crewSource = (aggregate?.crew?.isEmpty == false ? aggregate?.crew : raw.credits?.crew) ?? []
        let cast: [Credit] = castSource.prefix(creditLimit).map { c in
            let character = c.character?.nilIfEmpty ?? (c.roles ?? []).compactMap { $0.character?.nilIfEmpty }.joined(separator: ", ").nilIfEmpty
            return Credit(id: c.id, name: displayName(id: c.id, name: c.name, original: c.originalName), role: character, photo: TMDBClient.profile(c.profilePath))
        }
        func crewCredit(_ c: TMDBRawCrewMember, role: String? = nil) -> Credit {
            Credit(id: c.id, name: displayName(id: c.id, name: c.name, original: c.originalName),
                   role: role ?? c.allJobs.first, photo: TMDBClient.profile(c.profilePath))
        }
        func crew(where test: (String) -> Bool, role: String) -> [Credit] {
            crewSource.filter { $0.allJobs.contains(where: test) }.map { crewCredit($0, role: role) }.metadataUniqued { $0.name }
        }
        let directors = crew(where: { $0 == "Director" }, role: "Director")
        let writers = crew(where: { writerJobs.contains($0) }, role: "Writer")
        let creators = (raw.createdBy ?? []).compactMap { c -> Credit? in
            guard let personID = c.id else { return nil }
            return Credit(id: personID, name: displayName(id: personID, name: c.name, original: c.originalName), role: "Creator", photo: TMDBClient.profile(c.profilePath))
        }
        // Heads of department first, so a short crew row shows the names people look for.
        let keyJobs = ["Director", "Screenplay", "Writer", "Story", "Executive Producer", "Producer", "Original Music Composer",
                       "Director of Photography", "Editor", "Production Design", "Costume Design"]
        func jobRank(_ c: TMDBRawCrewMember) -> Int { c.allJobs.compactMap { keyJobs.firstIndex(of: $0) }.min() ?? keyJobs.count }
        let crewList = crewSource.enumerated()
            .sorted { a, b in
                let ra = jobRank(a.element), rb = jobRank(b.element)
                return ra == rb ? a.offset < b.offset : ra < rb
            }
            .map { crewCredit($0.element, role: $0.element.allJobs.first { keyJobs.contains($0) }) }
            .metadataUniqued { "\($0.id)|\($0.role ?? "")" }
            .prefix(creditLimit)

        // Videos
        let showVideos = raw.videos?.results ?? []
        let seasonByKey = Dictionary(seasonVideos.flatMap { group in group.videos.compactMap { v in v.key.map { ($0, group.season) } } },
                                     uniquingKeysWith: { a, _ in a })
        let allSeasonVideos = seasonVideos.flatMap(\.videos)
        let chosen = kind == .tv
            ? sortTrailers(mergeGroups([pickTrailers(showVideos), pickTrailers(allSeasonVideos)]))
            : sortTrailers(pickTrailers(showVideos))
        let trailers: [TitleDetail.Trailer] = chosen.compactMap { video in
            guard let key = video.key else { return nil }
            let name = video.name?.trimmingCharacters(in: .whitespaces).nilIfEmpty ?? video.type?.nilIfEmpty ?? "Trailer"
            return TitleDetail.Trailer(key: key, name: seasonByKey[key].map { "Season \($0) - \(name)" } ?? name,
                                       type: video.type?.nilIfEmpty ?? "Trailer", publishedAt: MetadataDates.parse(video.publishedAt))
        }
        let trailerKeys = Set(trailers.map(\.key))
        let extras: [TitleDetail.Trailer] = (showVideos + (kind == .tv ? allSeasonVideos : []))
            .filter { $0.site == "YouTube" && $0.key != nil && !trailerKeys.contains($0.key!) }
            .metadataUniqued { $0.key! }
            .prefix(12)
            .map { TitleDetail.Trailer(key: $0.key!, name: $0.name?.trimmingCharacters(in: .whitespaces).nilIfEmpty ?? $0.type ?? "Video",
                                       type: $0.type?.nilIfEmpty ?? "Video", publishedAt: MetadataDates.parse($0.publishedAt)) }

        // Artwork: prefer a backdrop with no baked-in title, since the logo is drawn over it.
        let textless = ArtworkService.urls(ArtworkService.textlessBackdrops(raw.images?.backdrops), size: TMDBClient.ImageSize.original, limit: 24)
        let defaultBackdrop = TMDBClient.backdrop(raw.backdropPath, size: TMDBClient.ImageSize.original)
        let backdrop = defaultBackdrop.flatMap { textless.contains($0) ? $0 : nil } ?? textless.first ?? defaultBackdrop
        var gallery = TitleDetail.Gallery()
        gallery.backdrops = ArtworkService.urls(raw.images?.backdrops, size: TMDBClient.ImageSize.backdrop, limit: 24)
        gallery.posters = ArtworkService.urls(raw.images?.posters, size: TMDBClient.ImageSize.poster, limit: 24)
        gallery.logos = ArtworkService.urls(raw.images?.logos, size: TMDBClient.ImageSize.logo, limit: 12).filter { $0 != logo }
        let usesPosterService = !AppSettings.shared[.metadataPosterBaseURL].trimmingCharacters(in: .whitespaces).isEmpty
        let poster = (usesPosterService ? nil : ArtworkService.pickPoster(posters, originalLanguage: originalLanguage))
            ?? TMDBClient.poster(raw.posterPath) ?? seed.poster

        // Text
        let translateTitles = client.translateTitles
        let anime = TMDBClient.isAnime(genreIDs: (raw.genres ?? []).compactMap(\.id), originalLanguage: raw.originalLanguage, originCountry: raw.originCountry)
        let requestedTitle = raw.displayTitle
        let originalTitle = raw.originalDisplayTitle.nilIfEmpty ?? requestedTitle
        let english = raw.translations?.english
        let englishTitle = (english?.title?.nilIfEmpty ?? english?.name)?.trimmingCharacters(in: .whitespaces).nilIfEmpty
        let needsEnglish = TMDBClient.shouldUseEnglishTitle(localized: requestedTitle, original: raw.originalDisplayTitle,
                                                            originalLanguage: raw.originalLanguage, targetLanguage: language,
                                                            translateTitles: translateTitles)
        let title: String
        if needsEnglish || (anime && !translateTitles) { title = englishTitle ?? requestedTitle }
        else { title = translateTitles ? requestedTitle : originalTitle }
        var overview = raw.overview ?? ""
        var tagline = raw.tagline ?? ""
        if !AppSettings.shared[.metadataTranslateDescriptions] {
            if let text = english?.overview?.nilIfEmpty { overview = text }
            if let text = english?.tagline?.nilIfEmpty { tagline = text }
        } else if overview.isEmpty, let text = english?.overview?.nilIfEmpty {
            overview = text
        }

        // Seasons: regular ones in order, specials last.
        let seasons: [TitleDetail.Season] = (raw.seasons ?? [])
            .filter { ($0.seasonNumber ?? -1) >= 0 && ($0.episodeCount ?? 0) > 0 }
            .map { s in
                let number = s.seasonNumber ?? 0
                return TitleDetail.Season(number: number, name: s.name?.nilIfEmpty ?? (number == 0 ? "Specials" : "Season \(number)"),
                                          overview: s.overview?.nilIfEmpty, poster: TMDBClient.poster(s.posterPath),
                                          episodeCount: s.episodeCount ?? 0, airDate: MetadataDates.day(s.airDate))
            }
            .sorted { ($0.number == 0 ? Int.max : $0.number) < ($1.number == 0 ? Int.max : $1.number) }

        // Dates
        let firstYear = MetadataDates.year(raw.date)
        var releaseInfo = firstYear.map(String.init)
        if kind == .tv, let firstYear {
            let ended = ["ended", "canceled", "cancelled"].contains((raw.status ?? "").lowercased())
            if ended {
                if let lastYear = MetadataDates.year(raw.lastAirDate), lastYear != firstYear { releaseInfo = "\(firstYear)–\(lastYear)" }
            } else if raw.status?.isEmpty == false {
                releaseInfo = "\(firstYear)–"
            }
        }

        let imdbID = (raw.externalIds?.imdbId ?? raw.imdbId).flatMap { $0.hasPrefix("tt") ? $0 : nil } ?? seed.imdbID
        if let imdbID { TMDBIDResolver.shared.remember(kind: kind, tmdbID: raw.id, imdbID: imdbID) }

        var item = MediaItem(
            id: imdbID ?? "tmdb:\(raw.id)", type: seed.type == .anime ? .anime : kind.mediaType, title: title,
            poster: poster, backdrop: backdrop ?? seed.backdrop, logo: logo ?? seed.logo,
            overview: overview.nilIfEmpty ?? seed.overview, year: firstYear ?? seed.year, releaseInfo: releaseInfo ?? seed.releaseInfo,
            releaseDate: MetadataDates.day(raw.date) ?? seed.releaseDate, rating: MetadataSupport.validRating(raw.voteAverage),
            genres: (raw.genres ?? []).compactMap { $0.name?.nilIfEmpty },
            runtimeMinutes: kind == .movie ? raw.runtime.flatMap { $0 > 0 ? $0 : nil } : raw.episodeRunTime?.first { $0 > 0 },
            certification: certification(raw, kind: kind, region: client.region),
            imdbID: imdbID, tmdbID: raw.id, kitsuID: seed.kitsuID, malID: seed.malID, sourceAddon: seed.sourceAddon, rank: seed.rank)
        if item.genres.isEmpty { item.genres = seed.genres }

        var detail = TitleDetail(item: item, source: .tmdb)
        detail.tmdbKind = kind
        detail.tvdbID = raw.externalIds?.tvdbId.flatMap { $0 > 0 ? $0 : nil }
        detail.originalTitle = raw.originalDisplayTitle.nilIfEmpty.flatMap { $0 == title ? nil : $0 }
        detail.tagline = tagline.nilIfEmpty
        detail.status = raw.status?.nilIfEmpty
        detail.originalLanguage = originalLanguage.nilIfEmpty
        detail.spokenLanguages = (raw.spokenLanguages ?? []).compactMap { ($0.englishName ?? $0.name)?.nilIfEmpty }
        detail.countries = (raw.productionCountries ?? []).compactMap { $0.name?.nilIfEmpty }
        detail.homepage = raw.homepage.flatMap { URL(string: $0) }
        detail.budget = raw.budget.flatMap { $0 > 0 ? $0 : nil }
        detail.revenue = raw.revenue.flatMap { $0 > 0 ? $0 : nil }
        detail.releases = kind == .movie ? releases(raw.releaseDates, region: client.region) : []
        detail.seasons = seasons
        detail.numberOfEpisodes = raw.numberOfEpisodes ?? 0
        detail.nextEpisode = airing(raw.nextEpisodeToAir)
        detail.lastEpisode = airing(raw.lastEpisodeToAir)
        detail.cast = cast
        detail.crew = Array(crewList)
        detail.directors = directors
        detail.creators = creators
        detail.writers = writers
        detail.trailers = trailers
        detail.extraVideos = Array(extras)
        detail.gallery = gallery
        detail.recommendations = (raw.recommendations?.results ?? []).map { client.mediaItem($0, kind: kind, englishTitle: relatedNames[$0.id], language: language) }
        detail.similar = (raw.similar?.results ?? []).map { client.mediaItem($0, kind: kind, englishTitle: relatedNames[$0.id], language: language) }
        detail.collection = collection ?? raw.belongsToCollection.flatMap { c in
            c.id.map { TMDBCollection(id: $0, name: c.name ?? "", overview: "", poster: TMDBClient.poster(c.posterPath),
                                      backdrop: TMDBClient.backdrop(c.backdropPath), parts: []) }
        }
        detail.studios = (raw.productionCompanies ?? []).compactMap(TMDBClient.company)
        detail.networks = (raw.networks ?? []).compactMap(TMDBClient.company)
        detail.keywords = (raw.keywords?.all ?? []).compactMap { k in k.id.flatMap { id in k.name.map { TMDBGenre(id: id, name: $0) } } }
        detail.watchProviders = TMDBClient.watchProviders(from: raw.watchProviders, region: client.region)
        detail.ratings.tmdb = MetadataSupport.validRating(raw.voteAverage)
        detail.ratings.tmdbVotes = raw.voteCount
        return detail
    }

    // MARK: Pieces

    private static func airing(_ episode: TMDBRawEpisode?) -> TitleDetail.AiringEpisode? {
        guard let episode, let season = episode.seasonNumber, let number = episode.episodeNumber else { return nil }
        return TitleDetail.AiringEpisode(season: season, number: number, name: episode.name?.nilIfEmpty, airDate: MetadataDates.day(episode.airDate))
    }

    /// The certification for the user's region, falling back to the US one.
    static func certification(_ raw: TMDBRawDetail, kind: TMDBKind, region: String) -> String? {
        let countries: [String] = region.uppercased() == "US" ? ["US"] : [region.uppercased(), "US"]
        for country in countries {
            if kind == .movie {
                let groups: [TMDBRawReleaseDates.Group] = raw.releaseDates?.results ?? []
                let releases: [TMDBRawReleaseDates.Release] = groups.first(where: { $0.iso31661 == country })?.releaseDates ?? []
                // Theatrical first: festival and TV releases often carry a different or empty rating.
                let theatrical: [TMDBRawReleaseDates.Release] = releases.filter { $0.type == 3 }
                let others: [TMDBRawReleaseDates.Release] = releases.filter { $0.type != 3 }
                for release in theatrical + others {
                    if let hit = release.certification?.trimmingCharacters(in: .whitespaces).nilIfEmpty { return hit }
                }
            } else if let hit = raw.contentRatings?.results?.first(where: { $0.iso31661 == country })?.rating?.nilIfEmpty {
                return hit
            }
        }
        return nil
    }

    /// The earliest cinema and digital release, preferring the user's region.
    static func releases(_ raw: TMDBRawReleaseDates?, region: String) -> [TitleDetail.Release] {
        var out: [TitleDetail.Release] = []
        for kind in [TitleDetail.Release.Kind.cinema, .digital] {
            let candidates: [TitleDetail.Release] = (raw?.results ?? []).flatMap { group -> [TitleDetail.Release] in
                (group.releaseDates ?? []).compactMap { release in
                    let matches = kind == .digital ? release.type == 4 : (release.type == 2 || release.type == 3)
                    guard matches, let date = MetadataDates.day(release.releaseDate), let country = group.iso31661 else { return nil }
                    return TitleDetail.Release(kind: kind, date: date, country: country)
                }
            }
            let local = candidates.filter { $0.country == region.uppercased() }
            let pool = (local.isEmpty ? candidates : local).sorted { $0.date == $1.date ? $0.country < $1.country : $0.date < $1.date }
            if let first = pool.first { out.append(first) }
        }
        return out
    }

    private static func englishPersonNames(kind: TMDBKind, id: Int, needed: Bool) async -> [Int: String] {
        guard needed else { return [:] }
        let client = TMDBClient.shared
        async let flat = try? client.credits(kind: kind, id: id, language: "en-US")
        async let aggregate: TMDBRawCredits? = kind == .tv ? try? client.credits(kind: kind, id: id, aggregate: true, language: "en-US") : nil
        var names: [Int: String] = [:]
        for credits in await [flat, aggregate] {
            for person in credits?.cast ?? [] { if let name = person.name, !name.isEmpty, names[person.id] == nil { names[person.id] = name } }
            for person in credits?.crew ?? [] { if let name = person.name, !name.isEmpty, names[person.id] == nil { names[person.id] = name } }
        }
        return names
    }

    private static func englishRelatedNames(kind: TMDBKind, id: Int, raw: TMDBRawDetail, language: String) async -> [Int: String] {
        let client = TMDBClient.shared
        let related = (raw.recommendations?.results ?? []) + (raw.similar?.results ?? [])
        guard client.translateTitles, related.contains(where: {
            TMDBClient.shouldUseEnglishTitle(localized: $0.displayTitle, original: $0.originalDisplayTitle,
                                             originalLanguage: $0.originalLanguage, targetLanguage: language, translateTitles: true)
        }), let english = try? await client.details(kind: kind, id: id, append: [.recommendations, .similar], language: "en-US") else { return [:] }
        var names: [Int: String] = [:]
        for row in (english.recommendations?.results ?? []) + (english.similar?.results ?? []) where !row.displayTitle.isEmpty {
            names[row.id] = row.displayTitle
        }
        return names
    }

    private static func seasonVideos(kind: TMDBKind, id: Int, seasons: [TMDBRawSeason], language: String) async -> [(season: Int, videos: [TMDBRawVideo])] {
        guard kind == .tv else { return [] }
        let numbers = Array(Set(seasons.filter { ($0.seasonNumber ?? 0) > 0 && ($0.episodeCount ?? 0) > 0 }.compactMap(\.seasonNumber)))
            .sorted(by: >).prefix(seasonTrailerLimit)
        guard !numbers.isEmpty else { return [] }
        return await withTaskGroup(of: (Int, [TMDBRawVideo]).self) { group in
            for number in numbers {
                group.addTask { (number, (try? await TMDBClient.shared.videos(kind: .tv, id: id, season: number, language: language)) ?? []) }
            }
            var out: [(season: Int, videos: [TMDBRawVideo])] = []
            for await (number, videos) in group { out.append((number, videos)) }
            return out.sorted { $0.season < $1.season }
        }
    }

    // MARK: Trailer ranking

    /// YouTube trailers then teasers, official before unofficial, de-duplicated.
    static func pickTrailers(_ videos: [TMDBRawVideo]) -> [TMDBRawVideo] {
        let youtube = videos.filter { $0.site == "YouTube" && $0.key?.isEmpty == false }
        let ranked = youtube.filter { $0.type == "Trailer" && $0.official == true }
            + youtube.filter { $0.type == "Trailer" && $0.official != true }
            + youtube.filter { $0.type == "Teaser" && $0.official == true }
            + youtube.filter { $0.type == "Teaser" && $0.official != true }
        return ranked.metadataUniqued { $0.key ?? "" }
    }

    private static func trailerRank(_ video: TMDBRawVideo) -> Int {
        let official = video.official == true ? 0 : 1
        if video.type == "Trailer" { return official }
        if video.type == "Teaser" { return 2 + official }
        return 4
    }

    /// Trailers before teasers, newest first within each group.
    static func sortTrailers(_ videos: [TMDBRawVideo]) -> [TMDBRawVideo] {
        videos.enumerated().sorted { a, b in
            let ra = trailerRank(a.element), rb = trailerRank(b.element)
            if ra != rb { return ra < rb }
            let da = MetadataDates.parse(a.element.publishedAt) ?? .distantPast, db = MetadataDates.parse(b.element.publishedAt) ?? .distantPast
            return da == db ? a.offset < b.offset : da > db
        }.map(\.element)
    }

    private static func mergeGroups(_ groups: [[TMDBRawVideo]]) -> [TMDBRawVideo] {
        groups.flatMap { $0 }.metadataUniqued { $0.key ?? "" }
    }
}
