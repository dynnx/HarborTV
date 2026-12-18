import SwiftUI

/// A genre page: the top result as the hero, sort chips, and a paged grid.
/// `mediaType` is "movie" or "tv"; `genreID` is the TMDB genre id.
struct GenrePageView: View {
    enum Sort: String, CaseIterable, Hashable {
        case popular, topRated, newest

        var label: String {
            switch self {
            case .popular: return "Popular"
            case .topRated: return "Top rated"
            case .newest: return "Newest"
            }
        }
    }

    let mediaType: String
    let genreID: Int
    let name: String

    @State private var sort = Sort.popular
    @State private var kind: TMDBKind
    @State private var list = BrowsePagedList()
    @State private var focused = FocusedTitle()

    init(mediaType: String, genreID: Int, name: String) {
        self.mediaType = mediaType; self.genreID = genreID; self.name = name
        _kind = State(initialValue: mediaType == "movie" ? .movie : .tv)
    }

    /// The same genre on the other side (Action ↔ Action & Adventure), when TMDB has one.
    private var companionID: Int? { mediaType == "movie" ? BrowseGenres.movieToTV[genreID] : BrowseGenres.tvToMovie[genreID] }
    private var originalKind: TMDBKind { mediaType == "movie" ? .movie : .tv }
    private var activeGenreID: Int { kind == originalKind ? genreID : (companionID ?? genreID) }

    /// Without a key Cinemeta sorts a genre by popularity or IMDb rating only.
    private var sorts: [Sort] { BrowseTMDB.hasKey ? Sort.allCases : [.popular, .topRated] }

    var body: some View {
        VStack(spacing: 0) {
            BrowsePageHeader(focused: focused, fallback: list.items.first, eyebrow: kind == .movie ? "Movies" : "Shows", title: name)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 28) {
                    HStack(spacing: 0) {
                        BrowseChipBar(options: sorts.map { ($0, $0.label) }, selection: sort) { sort = $0 }
                        if companionID != nil {
                            BrowseChipBar(options: [(TMDBKind.movie, "Movies"), (TMDBKind.tv, "Shows")], selection: kind, segmented: true) { kind = $0 }
                        }
                        if !Studio.on { Spacer(minLength: 0) }
                    }
                    if !BrowseTMDB.hasKey { BrowseKeyNotice() }
                    if list.items.isEmpty {
                        if let failure = list.failure {
                            StatusView(symbol: "exclamationmark.triangle", title: "Couldn't load \(name)", message: failure, actionTitle: "Try again") { reload() }
                        } else if list.isFinished {
                            StatusView(symbol: "tray", title: "Nothing here yet", message: "No \(name.lowercased()) titles were found.")
                        } else {
                            RowSkeleton()
                        }
                    } else {
                        BrowseMediaGrid(items: list.items, onFocus: { focused.set($0) }, onReachEnd: { Task { await list.loadMore() } })
                        if list.isLoading { ProgressView().frame(maxWidth: .infinity).padding(40) }
                    }
                }
                .padding(.top, 8)
                .padding(.bottom, 80)
            }
        }
        .ignoresSafeArea(edges: .top)
        .task(id: "\(sort.rawValue)-\(kind.rawValue)") { reload() }
    }

    private func reload() {
        focused.setImmediately(nil)
        list.reset(Self.loader(kind: kind, genreID: activeGenreID, sort: sort))
        Task { await list.loadMore() }
    }

    static func loader(kind: TMDBKind, genreID: Int, sort: Sort) -> (Int) async throws -> [MediaItem] {
        guard BrowseTMDB.hasKey else {
            let type = kind.mediaType
            guard let genre = BrowseGenres.cinemetaName(genreID, mediaType: kind.rawValue) else { return { _ in [] } }
            return { page in
                try await CinemetaClient.catalog(type, sort == .topRated ? .imdbRating : .top, genre: genre, skip: (page - 1) * CinemetaClient.pageSize)
                    .filter { $0.poster != nil }
            }
        }
        // Documentaries draw far fewer votes, so upstream scales their floors down to a fifth.
        let documentary = genreID == 99
        func votes(_ count: Int) -> String { String(documentary ? max(10, Int((Double(count) * 0.2).rounded())) : count) }
        var parameters = ["with_genres": String(genreID)]
        switch sort {
        case .popular:
            parameters["sort_by"] = "popularity.desc"
            parameters["vote_count.gte"] = votes(50)
        case .topRated:
            parameters["sort_by"] = "vote_average.desc"
            parameters["vote_count.gte"] = votes(400)
        case .newest:
            let field = kind == .movie ? "primary_release_date" : "first_air_date"
            parameters["sort_by"] = "\(field).desc"
            parameters["\(field).lte"] = BrowseDates.iso(daysAgo: 0)
            parameters["vote_count.gte"] = votes(50)
        }
        return { page in try await BrowseTMDB.discover(kind, parameters, page: page) }
    }
}
