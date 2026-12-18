import SwiftUI

/// A browse filter: every title of a year, a decade, a studio, a network, a country, a language or a keyword.
enum BrowseFilter: Hashable {
    case year(Int, TMDBKind)
    case decade(Int, TMDBKind)
    case company(id: Int, name: String, TMDBKind)
    case network(id: Int, name: String)
    case country(iso: String, name: String, TMDBKind)
    case language(iso: String, name: String)
    case keyword(id: Int, name: String, TMDBKind)

    var routeID: String {
        switch self {
        case .year(let year, let kind): return "filter:year:\(kind.rawValue):\(year)"
        case .decade(let start, let kind): return "filter:decade:\(kind.rawValue):\(start)"
        case .company(let id, _, let kind): return "filter:studio:\(kind.rawValue):\(id)"
        case .network(let id, _): return "filter:network:\(id)"
        case .country(let iso, _, let kind): return "filter:country:\(kind.rawValue):\(iso)"
        case .language(let iso, _): return "filter:language:\(iso)"
        case .keyword(let id, _, let kind): return "filter:keyword:\(kind.rawValue):\(id)"
        }
    }

    var title: String {
        switch self {
        case .year(let year, _): return String(year)
        case .decade(let start, _): return "The \(start)s"
        case .company(_, let name, _), .network(_, let name), .country(_, let name, _), .language(_, let name), .keyword(_, let name, _): return name
        }
    }

    var eyebrow: String {
        switch self {
        case .year: return "Year"
        case .decade: return "Decade"
        case .company: return "Studio"
        case .network: return "Network"
        case .country: return "Country"
        case .language: return "Language"
        case .keyword: return "Keyword"
        }
    }

    /// Movie or show, for filters that apply to either; nil when the page mixes both (language) or has one (network).
    var kind: TMDBKind? {
        switch self {
        case .year(_, let kind), .decade(_, let kind), .company(_, _, let kind), .country(_, _, let kind), .keyword(_, _, let kind): return kind
        case .network, .language: return nil
        }
    }

    func with(_ kind: TMDBKind) -> BrowseFilter {
        switch self {
        case .year(let year, _): return .year(year, kind)
        case .decade(let start, _): return .decade(start, kind)
        case .company(let id, let name, _): return .company(id: id, name: name, kind)
        case .country(let iso, let name, _): return .country(iso: iso, name: name, kind)
        case .keyword(let id, let name, _): return .keyword(id: id, name: name, kind)
        case .network, .language: return self
        }
    }
}

/// The rails of each filter page, with upstream's thresholds (views/filter/rails-config and language-rails).
enum BrowseFilterRails {
    private static func rail(_ id: String, _ title: String, _ kicker: String, _ kind: TMDBKind, _ parameters: [String: String]) -> BrowseRailSpec {
        .discover(id, title, subtitle: kicker, kind: kind, parameters)
    }

    private static func dateField(_ kind: TMDBKind) -> String { kind == .movie ? "primary_release_date" : "first_air_date" }

    static func rails(for filter: BrowseFilter) -> [BrowseRailSpec] {
        guard BrowseTMDB.hasKey else { return keylessRails(for: filter) }
        switch filter {
        case .year(let year, let kind):
            let base = [kind == .movie ? "primary_release_year" : "first_air_date_year": String(year)]
            return standard(base, kind, popular: "50", rated: "300", gems: ("60", "1500", "7"))
        case .decade(let start, let kind):
            // Upstream has no decade or keyword page of its own; these reuse the year page's shape with floors
            // scaled to the larger (decade) or smaller (keyword) pool.
            let base = ["\(dateField(kind)).gte": "\(start)-01-01", "\(dateField(kind)).lte": "\(start + 9)-12-31"]
            return standard(base, kind, popular: "200", rated: "800", gems: ("200", "3000", "7.2"))
        case .company(let id, _, let kind):
            let base = ["with_companies": String(id)]
            return [
                rail("trending", "Most popular", "Crowd favorites", kind, base.merging(["sort_by": "popularity.desc", "vote_count.gte": "100"]) { a, _ in a }),
                rail("top", "Highest rated", "The studio at its best", kind, base.merging(["sort_by": "vote_average.desc", "vote_count.gte": "500"]) { a, _ in a }),
                rail("recent", "Recent releases", "Fresh from the studio", kind,
                     base.merging(["\(dateField(kind)).gte": "2020-01-01", "sort_by": "popularity.desc", "vote_count.gte": "30"]) { a, _ in a }),
                rail("gems", "Hidden gems", "Loved, just not loud about it", kind,
                     base.merging(["sort_by": "vote_average.desc", "vote_count.gte": "80", "vote_count.lte": "1500", "vote_average.gte": "7"]) { a, _ in a }),
            ]
        case .country(let iso, _, let kind):
            return standard(["with_origin_country": iso], kind, popular: "100", rated: "500", gems: ("60", "1500", "7"))
        case .keyword(let id, _, let kind):
            return standard(["with_keywords": String(id)], kind, popular: "20", rated: "100", gems: ("20", "800", "7"))
        case .network(let id, _):
            let base = ["with_networks": String(id)]
            return [
                rail("trending", "Most popular", "What people are watching", .tv, base.merging(["sort_by": "popularity.desc", "vote_count.gte": "50"]) { a, _ in a }),
                rail("top", "Highest rated", "The network at its best", .tv, base.merging(["sort_by": "vote_average.desc", "vote_count.gte": "200"]) { a, _ in a }),
                rail("classics", "All-time classics", "Before 2013", .tv,
                     base.merging(["first_air_date.lte": "2012-12-31", "sort_by": "vote_average.desc", "vote_count.gte": "300"]) { a, _ in a }),
                rail("airing", "Currently airing", "Premiered in the last year", .tv,
                     base.merging(["first_air_date.gte": BrowseDates.iso(daysAgo: 365), "sort_by": "popularity.desc", "vote_count.gte": "10"]) { a, _ in a }),
            ]
        case .language(let iso, let name):
            return languageRails(iso, name)
        }
    }

    private static func standard(_ base: [String: String], _ kind: TMDBKind, popular: String, rated: String,
                                 gems: (min: String, max: String, rating: String)) -> [BrowseRailSpec] {
        [
            rail("trending", "Most popular", "What people watched most", kind, base.merging(["sort_by": "popularity.desc", "vote_count.gte": popular]) { a, _ in a }),
            rail("top", "Highest rated", "Critics + audiences", kind, base.merging(["sort_by": "vote_average.desc", "vote_count.gte": rated]) { a, _ in a }),
            rail("gems", "Hidden gems", "Loved, just not loud about it", kind,
                 base.merging(["sort_by": "vote_average.desc", "vote_count.gte": gems.min, "vote_count.lte": gems.max, "vote_average.gte": gems.rating]) { a, _ in a }),
        ]
    }

    private static func languageRails(_ iso: String, _ name: String) -> [BrowseRailSpec] {
        let recent = BrowseDates.iso(daysAgo: 730)
        func add(_ id: String, _ title: String, _ kicker: String, _ kind: TMDBKind, _ parameters: [String: String]) -> BrowseRailSpec {
            rail(id, title, kicker, kind, parameters.merging(["with_original_language": iso]) { a, _ in a })
        }
        var rails = [
            add("pop-movies", "Popular \(name) Movies", "Most watched right now", .movie, ["sort_by": "popularity.desc", "vote_count.gte": "40"]),
            add("pop-series", "Popular \(name) Series", "Trending shows", .tv, ["sort_by": "popularity.desc", "vote_count.gte": "25"]),
            add("top-movies", "Top Rated \(name) Movies", "Critic and audience favorites", .movie, ["sort_by": "vote_average.desc", "vote_count.gte": "120"]),
            add("top-series", "Top Rated \(name) Series", "Acclaimed shows", .tv, ["sort_by": "vote_average.desc", "vote_count.gte": "80"]),
            add("new-movies", "New \(name) Movies", "Fresh releases", .movie, ["primary_release_date.gte": recent, "sort_by": "popularity.desc", "vote_count.gte": "10"]),
            add("new-series", "New \(name) Series", "Just premiered", .tv, ["first_air_date.gte": recent, "sort_by": "popularity.desc", "vote_count.gte": "8"]),
        ]
        let movieGenres = [("Action", 28), ("Comedy", 35), ("Drama", 18), ("Thriller", 53), ("Romance", 10749), ("Horror", 27), ("Crime", 80),
                           ("Sci-Fi", 878), ("Adventure", 12), ("Mystery", 9648), ("Fantasy", 14), ("Animation", 16), ("Family", 10751),
                           ("Documentary", 99), ("History", 36), ("Music", 10402), ("War", 10752)]
        rails += movieGenres.map { add("mg-\($0.1)", "\(name) \($0.0)", "Movies", .movie, ["with_genres": String($0.1), "sort_by": "popularity.desc", "vote_count.gte": "20"]) }
        rails += BrowseGenres.tvChips.map { add("tg-\($0.id)", "\(name) \($0.name)", "Series", .tv, ["with_genres": String($0.id), "sort_by": "popularity.desc", "vote_count.gte": "12"]) }
        let decades = [("2020s", 2020), ("2010s", 2010), ("2000s", 2000), ("The 90s", 1990), ("The 80s", 1980)]
        rails += decades.map {
            add("dec-\($0.1)", "\(name) Movies: \($0.0)", "By the decade", .movie,
                ["primary_release_date.gte": "\($0.1)-01-01", "primary_release_date.lte": "\($0.1 + 9)-12-31", "sort_by": "vote_average.desc", "vote_count.gte": "20"])
        }
        rails.append(add("gems", "Hidden \(name) Gems", "Loved, lesser known", .movie,
                         ["sort_by": "vote_average.desc", "vote_count.gte": "30", "vote_count.lte": "1500", "vote_average.gte": "6.5"]))
        return rails
    }

    /// Cinemeta can list a year (and so a decade); studios, networks, countries, languages and keywords need TMDB.
    static func keylessRails(for filter: BrowseFilter) -> [BrowseRailSpec] {
        func yearRail(_ year: Int, _ kind: TMDBKind, title: String) -> BrowseRailSpec {
            BrowseRailSpec(id: "cinemeta-year-\(year)", title: title) { page in
                try await CinemetaClient.year(kind.mediaType, year, skip: (page - 1) * CinemetaClient.pageSize).filter { $0.poster != nil }
            }
        }
        switch filter {
        case .year(let year, let kind): return [yearRail(year, kind, title: "Most popular")]
        case .decade(let start, let kind): return (0..<10).reversed().map { yearRail(start + $0, kind, title: String(start + $0)) }
        default: return []
        }
    }

    static func supportsKeyless(_ filter: BrowseFilter) -> Bool {
        switch filter {
        case .year, .decade: return true
        default: return false
        }
    }
}

/// A filter page: the focused title above, a movie/show switch where it applies, then the filter's rails.
struct BrowseFilterPageView: View {
    @State private var filter: BrowseFilter
    @State private var model = BrowseRailsModel(gridPrefix: "filter")
    @State private var focused = FocusedTitle()
    @Environment(\.theme) private var theme

    init(filter: BrowseFilter) { _filter = State(initialValue: filter) }

    var body: some View {
        Group {
            if !BrowseTMDB.hasKey, !BrowseFilterRails.supportsKeyless(filter) {
                BrowseKeyRequiredView(title: filter.title,
                                      message: "Browsing by \(filter.eyebrow.lowercased()) uses TMDB. Add a free TMDB key in Settings to open this page.")
            } else {
                VStack(spacing: 0) {
                    BrowsePageHeader(focused: focused, fallback: model.rails.first?.items.first, eyebrow: filter.eyebrow, title: filter.title)
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                            if let kind = filter.kind {
                                BrowseChipBar(options: [(TMDBKind.movie, "Movies"), (TMDBKind.tv, "Shows")], selection: kind, segmented: true) { filter = filter.with($0) }
                            }
                            if !BrowseTMDB.hasKey { BrowseKeyNotice() }
                            BrowseRailsList(model: model, onFocus: { focused.set($0) })
                            if model.isEmpty, model.didLoadAnything {
                                StatusView(symbol: "tray", title: "Nothing here yet", message: "No titles match \(filter.title).")
                            }
                        }
                        .padding(.top, 16)
                        .padding(.bottom, 80)
                    }
                }
                .ignoresSafeArea(edges: .top)
            }
        }
        .task(id: filter) {
            focused.setImmediately(nil)
            await model.start(BrowseFilterRails.rails(for: filter))
        }
    }
}

/// The pinned header of a drill-down page: the focused title's backdrop and facts, or the page's own title
/// until something is focused.
struct BrowsePageHeader: View {
    let focused: FocusedTitle
    var fallback: MediaItem? = nil
    let eyebrow: String
    let title: String
    var subtitle: String? = nil
    var height: CGFloat = 430
    @Environment(\.theme) private var theme

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if focused.item != nil {
                AmbientHeader(focused: focused, eyebrow: "\(eyebrow) · \(title)", height: height)
            } else {
                HeroBackdrop(url: fallback?.backdrop, height: height)
                VStack(alignment: .leading, spacing: Studio.on ? 14 : 10) {
                    if Studio.on {
                        Text(eyebrow).font(.studio(Studio.metaSize, .medium)).foregroundStyle(theme.ink.opacity(0.88))
                    } else {
                        Text(eyebrow.uppercased()).font(.harborTiny).tracking(2.5).foregroundStyle(theme.accent)
                    }
                    Text(title).font(.harborHero).foregroundStyle(theme.ink).lineLimit(2).minimumScaleFactor(0.5)
                    if let subtitle { Text(subtitle).font(.harborBody).foregroundStyle(theme.inkMuted).lineLimit(3).frame(maxWidth: 1100, alignment: .leading) }
                }
                .padding(.horizontal, Metrics.gutter)
                .padding(.bottom, 36)
            }
        }
        .frame(height: height)
        .browseHeaderClip()
    }
}

/// A row of mutually exclusive chips.
struct BrowseChipBar<Option: Hashable>: View {
    let options: [(Option, String)]
    let selection: Option
    /// Studio draws a switch between a few kinds (Movies, Shows) as one segmented pill.
    var segmented = false
    let select: (Option) -> Void

    var body: some View {
        if Studio.on, segmented {
            StudioSegments(options: options, selection: Binding(get: { selection }, set: { select($0) }))
                .padding(.horizontal, Metrics.gutter)
                .padding(.vertical, 16)
        } else {
            chips
        }
    }

    private var chips: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 16) {
                ForEach(options, id: \.0) { option, label in
                    Chip(title: label, selected: option == selection) { select(option) }
                }
            }
            .padding(.horizontal, Metrics.gutter)
            .padding(.vertical, 16)
        }
        .scrollClipDisabled()
        .focusSection()
    }
}

/// Routes into Browse's pages for other features (the detail page links studios, networks, years and keywords here).
enum BrowseRoutes {
    private static func kind(_ mediaType: String) -> TMDBKind { mediaType == "movie" ? .movie : .tv }

    static func filter(_ filter: BrowseFilter) -> Route { Route(id: filter.routeID) { BrowseFilterPageView(filter: filter) } }

    static func year(_ year: Int, mediaType: String = "movie") -> Route { filter(.year(year, kind(mediaType))) }
    /// `start` is the decade's first year (1990).
    static func decade(_ start: Int, mediaType: String = "movie") -> Route { filter(.decade(start / 10 * 10, kind(mediaType))) }
    static func company(id: Int, name: String, mediaType: String = "movie") -> Route { filter(.company(id: id, name: name, kind(mediaType))) }
    static func network(id: Int, name: String) -> Route { filter(.network(id: id, name: name)) }
    /// `iso` is an ISO 3166-1 country code ("KR").
    static func country(iso: String, name: String, mediaType: String = "movie") -> Route { filter(.country(iso: iso.uppercased(), name: name, kind(mediaType))) }
    /// `iso` is an ISO 639-1 language code ("ko").
    static func language(iso: String, name: String) -> Route { filter(.language(iso: iso.lowercased(), name: name)) }
    static func keyword(id: Int, name: String, mediaType: String = "movie") -> Route { filter(.keyword(id: id, name: name, kind(mediaType))) }

    static func genre(id: Int, name: String, mediaType: String = "movie") -> Route { .genre(mediaType: mediaType, id: id, name: name) }
    static func discoveryQueue() -> Route { Route(id: "browse:queue") { DiscoveryQueueView() } }
    /// The Surprise Me reveal: one random well-rated pick, full screen.
    static func surpriseMe() -> Route { Route(id: "browse:surprise") { BrowseSurpriseView() } }
    static func award(_ type: AwardType) -> Route { Route(id: "browse:award:\(type.rawValue)") { BrowseAwardPageView(type: type) } }
    static func awardsHub() -> Route { Route(id: "browse:awards") { BrowseAwardsHubView() } }
    static func curatedList(_ id: String) -> Route { Route(id: "browse:list:\(id)") { BrowseCuratedListView(listID: id) } }
    static func brands(_ kind: BrowseBrandKind) -> Route { Route(id: "browse:brands:\(kind.rawValue)") { BrowseBrandsView(kind: kind) } }
    static func franchises() -> Route { Route(id: "browse:franchises") { BrowseFranchisesView() } }
}
