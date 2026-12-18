import SwiftUI

/// The Anime room: an award-winner-first hero, Continue Watching, Top Picks with its genre filter, a Top 10,
/// the award tiles, then every MAL and AniList rail, loaded as it scrolls into view.
struct AnimeRoomView: View {
    @State private var model = AnimeRoomModel.shared
    @State private var opening: String?
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    init() {}

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                if model.isUnreachable {
                    StatusView(symbol: "wifi.exclamationmark", title: "Couldn't load anime",
                               message: "Harbor couldn't reach MyAnimeList or AniList. Check the connection and try again.",
                               actionTitle: "Try again") { model.reload() }
                        .padding(.top, 200)
                } else {
                    AnimeRoomHero(model: model)
                    continueWatching
                    AniListAnimeShelves()
                    topPicks
                    AnimeRoomRailSlot(rail: AnimeRoomModel.rankedRail, model: model)
                    AnimeAwardTiles()
                    ForEach(model.visibleRails) { rail in
                        AnimeRoomRailSlot(rail: rail, model: model)
                    }
                    AnimeTMDBShelves()
                }
            }
            .padding(.bottom, 80)
        }
        .ignoresSafeArea(edges: .top)
        .onAppear { model.start() }
        .task { await AniListLibrary.shared.refreshIfStale() }
    }

    // MARK: Continue Watching

    @ViewBuilder
    private var continueWatching: some View {
        let items = WatchingItem.current(AnimeLibraryBridge.continueWatching)
        if !items.isEmpty {
            CardRow(title: "Continue watching", items: items.prefix(20), id: \.id) { item in
                switch item {
                case .library(let entry): AnimeContinueCard(entry: entry, isOpening: opening == entry.id) { resume(entry) }
                case .listed(let entry): AniListContinueCard(entry: entry)
                }
            }
        }
    }

    /// Goes straight to the stream picker for the episode in progress; the detail page is the fallback.
    private func resume(_ entry: ContinueWatchingEntry) {
        guard opening == nil else { return }
        opening = entry.id
        Task {
            let target = await AnimeLibraryBridge.resolve(entry.item, preferredEpisodeID: entry.episodeID)
            opening = nil
            if let target {
                navigate(.streams(target.item, episode: target.episode, episodes: target.episodes))
            } else {
                navigate(.detail(entry.item))
            }
        }
    }

    // MARK: Top Picks

    @ViewBuilder
    private var topPicks: some View {
        if !model.topPicks.isEmpty || model.topPicksLoading {
            VStack(alignment: .leading, spacing: Studio.on ? Studio.headerGap : 20) {
                RowHeader(title: "Top picks for you", subtitle: model.topPicksLoading && !model.topPicks.isEmpty ? "Updating…" : nil)
                genreFilter
                if model.topPicks.isEmpty, Studio.on {
                    HStack(spacing: Metrics.cardSpacing) {
                        ForEach(0..<9, id: \.self) { _ in StudioSkeleton().frame(width: Metrics.posterSize.width, height: Metrics.posterSize.height) }
                    }
                    .padding(.horizontal, Metrics.gutter)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .clipped()
                } else if model.topPicks.isEmpty {
                    RowSkeleton(title: nil).padding(.top, -48)
                } else {
                    AnimeTitleRail(title: nil, items: model.topPicks, badge: model.badge(for:))
                }
            }
        }
    }

    /// "Tune picks": favourite genres steer what Top Picks is built from.
    private var genreFilter: some View {
        let favorites = Set(model.favoriteGenres)
        return ScrollView(.horizontal) {
            HStack(spacing: 14) {
                Label("Tune picks", systemImage: "slider.horizontal.3")
                    .font(.harborCaption)
                    .foregroundStyle(Studio.on ? theme.inkMuted : theme.inkSubtle)
                    .padding(.trailing, 6)
                ForEach(AnimeGenre.options) { genre in
                    Chip(title: genre.label, symbol: favorites.contains(genre.id) ? "checkmark" : nil, selected: favorites.contains(genre.id)) {
                        model.toggleGenre(genre.id)
                    }
                }
            }
            .padding(.horizontal, Metrics.gutter)
            .padding(.vertical, 14)
        }
        .scrollClipDisabled()
        .padding(.vertical, -14)
        .focusSection()
    }
}

/// One rail's place in the room: a skeleton until its first page arrives, which is requested when the slot appears.
struct AnimeRoomRailSlot: View {
    let rail: AnimeRail
    let model: AnimeRoomModel

    var body: some View {
        let state = model.rails[rail.id]
        let items = model.display[rail.id] ?? []
        Group {
            if !items.isEmpty {
                let ranked = rail.ranked && items.count >= AnimeRail.rankCap
                AnimeTitleRail(title: rail.displayTitle(count: items.count), items: items, ranked: ranked,
                               badge: model.badge(for:), seeAll: model.gridSpec(rail),
                               isLoadingMore: state?.isLoading == true,
                               onReachEnd: ranked ? nil : { model.loadMore(rail) })
            } else if state == nil || state?.isLoading == true {
                RowSkeleton(title: rail.title)
            }
        }
        .onAppear { model.request(rail) }
    }
}

/// The Awards entry: one tile per award, opening the list of its winners by year.
struct AnimeAwardTiles: View {
    @Environment(\.navigate) private var navigate

    private struct Tile: Identifiable {
        var source: AnimeAwardSource
        var span: String
        var id: String { source.rawValue }
    }

    private static let tiles: [Tile] = AnimeAwardSource.allCases.sorted { $0.prestige > $1.prestige }.map { source in
        let years = AnimeAwards.categories(source).years
        let span = years.count > 1 ? "\(years[years.count - 1]) – \(years[0])" : (years.first.map(String.init) ?? "")
        return Tile(source: source, span: span)
    }

    var body: some View {
        CardRow(title: "Anime awards", subtitle: "Winners by year", items: Self.tiles, id: \.id) { tile in
            TileCard(title: tile.source.name, subtitle: tile.span, symbol: "trophy.fill") {
                navigate(Route(id: "anime-awards:\(tile.source.rawValue)") { AnimeAwardsScreen(source: tile.source) })
            }
        }
    }
}
