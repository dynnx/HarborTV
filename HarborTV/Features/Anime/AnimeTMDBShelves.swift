import SwiftUI

/// The anime shelves that come from TMDB (Crunchyroll, Netflix, from manga, long runners), under the MAL and AniList rails.
struct AnimeTMDBShelves: View {
    var body: some View {
        ForEach(HomeRowCatalog.animeSpecs()) { AnimeTMDBShelf(spec: $0) }
    }
}

private struct AnimeTMDBShelf: View {
    let spec: HomeRowSpec
    @State private var items: [MediaItem]?

    var body: some View {
        Group {
            if let items {
                if !items.isEmpty {
                    HomeRail(section: HomeRailSection(id: spec.id, title: spec.title, ranked: false, seeAll: spec.seeAll), items: items)
                }
            } else {
                RowSkeleton(title: spec.title, style: .poster)
            }
        }
        .task { if items?.isEmpty ?? true { items = (try? await spec.load()) ?? [] } }
    }
}
