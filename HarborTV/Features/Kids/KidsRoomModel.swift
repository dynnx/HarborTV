import Foundation
import Observation

/// State of the Kids room: hero cards and rails, all filtered through `ParentalGate`'s kid rules.
@MainActor
@Observable
final class KidsRoomModel {
    struct Rail: Identifiable {
        let id: String
        let title: String
        var items: [MediaItem]
        var page = 1
        var hasMore = false
        var spec: KidsRailSpec?
    }

    enum Phase: Equatable { case loading, ready, failed(String) }

    private(set) var phase: Phase = .loading
    private(set) var hero: [MediaItem] = []
    private(set) var rails: [Rail] = []
    private(set) var usesTMDB = MetadataService.hasTMDB
    private(set) var ageBand = ParentalGate.ageBand

    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var loadingRails = Set<String>()
    @ObservationIgnored private var loadedKey = ""

    /// Rails as drawn: nothing repeated from the hero or an earlier rail, and no rail left with a handful of cards.
    var visibleRails: [Rail] {
        var seen = Set(hero.map(\.id))
        return rails.compactMap { rail in
            var copy = rail
            copy.items = rail.items.filter { seen.insert($0.id).inserted }
            return copy.items.count >= KidsCatalog.minimumRailItems ? copy : nil
        }
    }

    private var sourceKey: String {
        "\(AppSettings.shared.activeProfileID)|\(MetadataService.hasTMDB)|\(ParentalGate.maxMovieCertification)|\(ParentalGate.kidsGenreOnlyTV)"
    }

    /// Loads the room, or reloads it when the profile, the TMDB key or the certificate cap changed.
    func loadIfNeeded() async {
        if loadedKey == sourceKey, phase == .ready { return }
        await load()
    }

    func setAgeBand(_ age: Int) {
        guard age != ageBand else { return }
        ParentalGate.ageBand = age
        ageBand = ParentalGate.ageBand
        Task { await loadIfNeeded() }
    }

    func load() async {
        generation += 1
        let token = generation
        let key = sourceKey
        usesTMDB = MetadataService.hasTMDB
        ageBand = ParentalGate.ageBand
        if rails.isEmpty { phase = .loading }
        loadingRails.removeAll()

        if usesTMDB {
            let watched = Set(LibraryStore.shared.history.map(\.item.id))
            async let heroPool = KidsCatalog.hero(watchedIDs: watched)
            let pages = await withTaskGroup(of: (Int, [MediaItem]?).self) { group -> [Int: [MediaItem]] in
                for (index, spec) in KidsCatalog.rails.enumerated() {
                    group.addTask { (index, try? await KidsCatalog.page(spec, page: 1)) }
                }
                var out: [Int: [MediaItem]] = [:]
                for await (index, items) in group { if let items { out[index] = items } }
                return out
            }
            let featured = Array(await heroPool.prefix(KidsCatalog.heroCount))
            guard token == generation else { return }
            let built = KidsCatalog.rails.enumerated().compactMap { index, spec -> Rail? in
                guard let items = pages[index], !items.isEmpty else { return nil }
                return Rail(id: spec.id, title: spec.title, items: items, hasMore: items.count >= KidsCatalog.fullPage, spec: spec)
            }
            hero = featured
            rails = built
            if built.isEmpty, pages.isEmpty {
                phase = .failed("TMDB did not answer. Check the connection and the TMDB key in Settings.")
            } else {
                phase = .ready
                loadedKey = key
            }
            await resolveHeroLogos(token: token)
        } else {
            async let animation = KidsCatalog.cinemetaRail(genre: "Animation")
            async let family = KidsCatalog.cinemetaRail(genre: "Family")
            let (animated, families) = await (animation, family)
            guard token == generation else { return }
            hero = Array(animated.filter { $0.backdrop != nil }.prefix(KidsCatalog.heroCount))
            rails = [
                Rail(id: "cinemeta-animation", title: "Animated movies", items: animated),
                Rail(id: "cinemeta-family", title: "Family movies", items: families),
            ].filter { !$0.items.isEmpty }
            if rails.isEmpty {
                phase = .failed("The catalog did not answer. Check the connection and try again.")
            } else {
                phase = .ready
                loadedKey = key
            }
        }
    }

    /// Appends the next page of a rail when its last cards scroll into view.
    func loadMore(_ railID: String) {
        guard !loadingRails.contains(railID), let rail = rails.first(where: { $0.id == railID }), let spec = rail.spec,
              rail.hasMore, rail.items.count < KidsCatalog.maxPerRail else { return }
        loadingRails.insert(railID)
        let token = generation
        let next = rail.page + 1
        Task {
            let more = (try? await KidsCatalog.page(spec, page: next)) ?? []
            guard token == generation else { return }
            loadingRails.remove(railID)
            guard let index = rails.firstIndex(where: { $0.id == railID }) else { return }
            let known = Set(rails[index].items.map(\.id))
            let combined = rails[index].items + more.filter { !known.contains($0.id) }
            let capped = combined.count >= KidsCatalog.maxPerRail
            rails[index].items = capped ? Array(combined.prefix(KidsCatalog.maxPerRail)) : combined
            rails[index].page = next
            rails[index].hasMore = !capped && !more.isEmpty
        }
    }

    private func resolveHeroLogos(token: Int) async {
        let targets = hero.filter { $0.logo == nil && $0.tmdbID != nil }
        let logos = await withTaskGroup(of: (String, URL?).self) { group -> [String: URL] in
            for item in targets {
                guard let id = item.tmdbID else { continue }
                group.addTask { (item.id, await ArtworkService.tmdbLogo(kind: TMDBKind(item.type), id: id)) }
            }
            var out: [String: URL] = [:]
            for await (id, url) in group { if let url { out[id] = url } }
            return out
        }
        guard token == generation, !logos.isEmpty else { return }
        hero = hero.map { item in
            var copy = item
            if copy.logo == nil { copy.logo = logos[item.id] }
            return copy
        }
    }
}
