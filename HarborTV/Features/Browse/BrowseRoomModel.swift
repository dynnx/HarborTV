import SwiftUI
import Observation

/// State of the Movies or Shows room: the featured pool and the rails.
@MainActor
@Observable
final class BrowseRoomModel {
    enum Kind { case movies, shows }

    static let movies = BrowseRoomModel(.movies)
    static let shows = BrowseRoomModel(.shows)

    let kind: Kind
    let rails: BrowseRailsModel
    private(set) var hero: [MediaItem] = []
    private(set) var heroEyebrow = "Featured tonight"
    @ObservationIgnored private var loadedWithKey: Bool?
    @ObservationIgnored private var loadedDay = 0
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    private init(_ kind: Kind) {
        self.kind = kind
        rails = BrowseRailsModel(gridPrefix: kind == .movies ? "movies" : "shows")
        for name in [Notification.Name.harborSourcesChanged, .harborProfileChanged] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.invalidate() }
            })
        }
    }

    var mediaType: MediaType { kind == .movies ? .movie : .series }
    var hasKey: Bool { BrowseTMDB.hasKey }

    private func invalidate() { loadedWithKey = nil }

    /// Loads once, and again when the TMDB key appears or disappears, the profile changes or the day rolls over
    /// (the mood rails and featured picks are daily).
    func startIfNeeded() {
        let day = BrowseSeed.daily()
        guard loadedWithKey != hasKey || loadedDay != day else { return }
        loadedWithKey = hasKey
        loadedDay = day
        Task { await load() }
    }

    func reload() {
        loadedWithKey = nil
        startIfNeeded()
    }

    private func load() async {
        let seen = BrowseSeenSet.watched()
        switch kind {
        case .movies:
            heroEyebrow = "Featured tonight"
            async let slides = BrowseMovieSpecs.hero(seen: seen)
            async let started: Void = rails.start(BrowseMovieSpecs.rails())
            hero = await slides
            await started
        case .shows:
            heroEyebrow = BrowseShowSpecs.eyebrow()
            async let slides = BrowseShowSpecs.hero()
            async let started: Void = rails.start(BrowseShowSpecs.rails())
            hero = await slides
            await started
        }
    }

    // MARK: Derived rows

    private var rankingSource: String { hasKey ? "trending" : "cinemeta-top" }

    /// The first ten of the trending rail (or of Cinemeta's popularity catalog without a key).
    var topTen: [MediaItem] {
        guard let rail = rails.rail(rankingSource), rail.items.count >= 10 else { return [] }
        return rail.items.prefix(10).enumerated().map { index, item in
            var ranked = item
            ranked.rank = index + 1
            return ranked
        }
    }

    var topTenTitle: String {
        switch (kind, hasKey) {
        case (.movies, true): return "Top 10 Movies Today"
        case (.movies, false): return "Top 10 Movies"
        case (.shows, true): return "Top 10 Shows Today"
        case (.shows, false): return "Top 10 Shows"
        }
    }

    /// With a key the trending rail becomes the Top 10; Cinemeta's rail stays and continues from number eleven.
    var hiddenRails: Set<String> { hasKey && !topTen.isEmpty ? ["trending"] : [] }

    var takenIDs: Set<String> { Set(hero.map(\.id)).union(topTen.map(\.id)) }

    /// In-progress titles of this room's type, most recent first.
    var continueWatching: [ContinueWatchingEntry] {
        LibraryStore.shared.continueWatching
            .filter { $0.item.type == mediaType && !$0.item.isAnimeID }
            .prefix(16)
            .map { $0 }
    }
}

extension ContinueWatchingEntry {
    /// "S2 E4"
    var browseTag: String? {
        guard let season, let episode else { return nil }
        return "S\(season) E\(episode)"
    }

    /// "23 min left"
    var browseTimeLeft: String? {
        guard !isUpNext, duration > 0 else { return nil }
        let minutes = Int((remaining / 60).rounded())
        return minutes > 0 ? "\(minutes) min left" : nil
    }

    /// "S2 · E4 · 23 min left"
    var browseSubtitle: String? {
        var parts: [String] = []
        if let season, let episode { parts.append("S\(season) · E\(episode)") }
        if isUpNext {
            parts.append("Up next")
        } else if duration > 0 {
            let minutes = Int((remaining / 60).rounded())
            if minutes > 0 { parts.append("\(minutes) min left") }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

extension BrowsePlayAction {
    /// Resumes a Continue Watching entry: straight to the stream picker for the movie or the episode in progress.
    static func resume(_ entry: ContinueWatchingEntry, navigate: NavigateAction) {
        guard entry.item.type.isEpisodic else {
            navigate(.streams(entry.item))
            return
        }
        Task {
            let resolved = await MetadataService.resolveIDs(entry.item)
            guard let imdb = resolved.imdbID, let episodes = try? await CinemetaClient.episodes(imdbID: imdb), !episodes.isEmpty else {
                navigate(.detail(entry.item))
                return
            }
            LibraryStore.shared.registerEpisodes(for: resolved, episodes: episodes)
            let match = episodes.first { $0.id == entry.episodeID }
                ?? episodes.first { $0.season == entry.season && $0.number == entry.episode }
            if let match {
                navigate(.streams(resolved, episode: match, episodes: episodes))
            } else {
                navigate(.detail(entry.item))
            }
        }
    }
}
