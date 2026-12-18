import Foundation

/// Stream extensions from other apps, asked beside the add-ons.
enum ForeignStreams {
    struct Job: Sendable {
        var addon: ForeignAddon
        var ref: StreamAddonRef
    }

    /// The extensions worth asking about this title.
    static func jobs(_ context: StreamRequestContext, after count: Int) -> [Job] {
        let series = context.episode != nil || context.item.type.isEpisodic
        return ForeignAddons.usable(.streams).filter { a in
            if a.entry.animeOnly || a.entry.format.hasPrefix("seanime-") { return mayBeAnime(context) }
            return a.entry.types.isEmpty || a.entry.types.contains(series ? "series" : "movie")
        }.enumerated().map { i, a in
            Job(addon: a, ref: StreamAddonRef(id: "foreign." + a.id, name: a.entry.name, transportUrl: "harbor-extension://" + a.id, logo: a.entry.icon, priority: count + i))
        }
    }

    /// `request` is shared by every extension asked about the title.
    static func ask(_ job: Job, _ request: Task<ForeignRequest, Never>, context: StreamRequestContext, limit: TimeInterval) async -> (offers: [StreamOffer], failure: StreamAddonFailure?) {
        let start = Date()
        let about = await request.value
        guard !Task.isCancelled, about.suits(job.addon.entry) else { return ([], nil) }
        do {
            let rows = try await ForeignAddons.plugin(job.addon).streams(about, limit: max(5, limit - Date().timeIntervalSince(start)), web: ForeignAddons.web)
            ForeignAddons.record(job.addon.id, nil)
            return (rows.map { offer($0, about, season: context.episode?.season, episode: context.episode?.number) }, nil)
        } catch {
            if Task.isCancelled { return ([], nil) }
            ForeignAddons.record(job.addon.id, error)
            let e = error as? ForeignError
            return ([], e?.timedOut == true ? .timeout : e?.isOffline == true ? .unreachable : .http)
        }
    }

    /// The row as an add-on would have sent it.
    static func offer(_ s: ForeignStream, _ about: ForeignRequest, season: Int?, episode: Int?) -> StreamOffer {
        // The list compares with the numbers the title page uses, which for an anime count from the entry's start.
        var named = about
        named.season = season
        named.episode = episode
        let name = s.isBatch ? s.filename : s.fileName(for: named)
        let facts = [s.quality, s.language, s.provider, s.isBatch ? "Batch" : nil, s.seeders.map { "👤 \($0)" },
                     s.bytes.map { String(format: "💾 %.2f GB", Double($0) / 1_073_741_824) }].compactMap { $0 }
        // A pack's size says nothing about the one file that plays.
        return StreamOffer(
            url: s.url, infoHash: s.infoHash, fileIdx: s.fileIndex, name: s.name.nilIfEmpty, title: s.title,
            description: [s.description, facts.isEmpty ? nil : facts.joined(separator: " ")].compactMap { $0 }.joined(separator: "\n").nilIfEmpty,
            sources: s.trackers.isEmpty ? nil : s.trackers,
            behaviorHints: .init(bingeGroup: s.bingeGroup, filename: name, videoSize: s.isBatch ? nil : s.bytes,
                                 proxyHeaders: s.headers.isEmpty ? nil : .init(request: s.headers)),
            subtitles: s.subtitles.isEmpty ? nil : s.subtitles.map { SubtitleOffer(id: $0.id ?? $0.url, url: $0.url, lang: $0.language) })
    }

    // MARK: What the title is

    private static func mayBeAnime(_ c: StreamRequestContext) -> Bool {
        let genres = c.item.genres.map { $0.lowercased() }
        return c.isAnime || c.item.isAnimeID || c.item.type == .anime || genres.isEmpty || genres.contains { $0.contains("anim") }
    }

    static func request(_ c: StreamRequestContext) async -> ForeignRequest {
        let item = c.item, series = c.episode != nil || item.type.isEpisodic
        var r = ForeignRequest(isSeries: series, ids: c.streamIDs, title: item.title, year: item.year ?? item.releaseInfo.flatMap { Int($0.prefix(4)) },
                               season: c.episode?.season, episode: c.episode?.number)
        r.imdbId = item.imdbID ?? c.streamIDs.first { $0.hasPrefix("tt") }.map { String($0.prefix { $0 != ":" }) }
        r.tmdbId = item.tmdbID
        if mayBeAnime(c) {
            let known = r
            if let found = await IntegrationHTTP.withTimeout(8, fallback: nil, { await anime(c, known) }) { r = found }
        }
        if r.tmdbId == nil, let imdb = r.imdbId, TMDBClient.shared.hasKey {
            r.tmdbId = await IntegrationHTTP.withTimeout(5, fallback: nil) { (try? await TMDBClient.shared.find(imdbID: imdb, type: series ? .series : .movie))?.tmdbID }
        }
        return r
    }

    /// Adds which anime entry this is. Nil when that isn't certain: a wrong entry would play another season.
    private static func anime(_ c: StreamRequestContext, _ known: ForeignRequest) async -> ForeignRequest? {
        var r = known
        var entry: Int?, number = c.episode?.number ?? 1, record: AniZipEpisode?, mapping: AniZipMapping?
        let anime = c.isAnime || c.item.isAnimeID || c.item.kitsuID != nil
        if anime {
            let parts = c.streamIDs.first { $0.hasPrefix("kitsu:") }?.split(separator: ":") ?? []
            entry = (parts.count > 1 ? Int(parts[1]) : nil) ?? c.item.kitsuID
            if let absolute = c.streamIDs.lazy.compactMap(StreamRequestContext.animeAbsoluteEpisode).first { number = absolute }
            if entry == nil { entry = await AnimeIDMapper.shared.kitsuID(for: c.item.id) }
            guard let entry else { return nil }
            mapping = await AnimeIDMapper.shared.mapping(kitsu: entry)
            record = mapping?.episode(number)
        } else {
            mapping = if let imdb = r.imdbId { await AniZipClient.shared.byIMDb(imdb) } else if r.isSeries, let tmdb = r.tmdbId { await AniZipClient.shared.byTMDBShow(tmdb) } else { nil }
            entry = mapping?.mappings?.kitsu
            if let e = c.episode {
                // The record is one season's entry; only an episode it names itself is certain.
                guard let hit = mapping?.episodes?.first(where: { Int($0.key) != nil && $0.value.seasonNumber == e.season && $0.value.episodeNumber == e.number }) else { return nil }
                number = Int(hit.key) ?? e.number
                record = hit.value
            }
        }
        guard let entry else { return nil }
        let ids = mapping?.mappings, about = await KitsuClient.anime(entry)
        if !r.isSeries, !anime, about?.isMovie != true { return nil }
        let titles = mapping?.titles ?? [:]
        var a = ForeignRequest.Anime()
        a.kitsuId = entry
        a.anilistId = ids?.anilist ?? 0
        if a.anilistId == 0 { a.anilistId = await AnimeIDMapper.shared.anilist(kitsu: entry) ?? 0 }
        a.malId = ids?.mal ?? c.item.malID ?? 0
        a.anidbId = ids?.anidb ?? 0
        a.english = titles["en"] ?? about?.englishTitle ?? about?.title ?? ""
        a.romaji = titles["x-jat"] ?? about?.romajiTitle ?? about?.altTitles.first ?? ""
        a.native = titles["ja"] ?? about?.nativeTitle ?? ""
        guard !a.english.isEmpty || !a.romaji.isEmpty else { return nil }
        var seen: Set<String> = [a.english, a.romaji, a.native, ""]
        a.synonyms = (about.map { [$0.title] + $0.altTitles } ?? []).filter { seen.insert($0).inserted }
        if let about {
            a.format = ["tv": "TV", "movie": "MOVIE", "ova": "OVA", "ona": "ONA", "special": "SPECIAL", "music": "MUSIC"][about.subtype?.lowercased() ?? ""] ?? ""
            a.status = about.status == "current" ? "RELEASING" : about.status == "finished" ? "FINISHED" : "NOT_YET_RELEASED"
            a.episodeCount = about.episodeCount ?? 0
            a.startDate = about.startDate
            a.isAdult = about.ageRating == "R18"
        }
        a.episode = number
        a.absoluteOffset = record?.absoluteEpisodeNumber.map { max(0, $0 - number) } ?? 0
        a.anidbEpisodeId = record?.anidbEid ?? 0
        r.anime = a
        r.absoluteEpisode = record?.absoluteEpisodeNumber ?? (anime ? number : nil)
        // Scrapers look a show up by its whole, not by one season's entry.
        r.imdbId = r.imdbId ?? ids?.imdb
        r.tmdbId = r.tmdbId ?? ids?.tmdb
        if anime, r.isSeries, let season = record?.seasonNumber, let inSeason = record?.episodeNumber { r.season = season; r.episode = inSeason }
        return r
    }
}
