import SwiftUI

/// Editorial lists and festival prizes upstream ships as snapshots (critics' polls, registries, top festival awards).
struct BrowseCuratedList: Identifiable, Hashable {
    enum Ordering: Hashable { case ranked, spine, unordered, awarded }

    struct Item: Codable, Hashable {
        var rank: Int?
        var imdb: String
        var tmdb: Int?
        var title: String
        var year: Int?
        var awardYear: Int?
        var type: String?
    }

    let id: String
    let title: String
    let curator: String
    let blurb: String
    let ordering: Ordering
    let type: MediaType
    var badge: String? = nil
    var count = 0
    var head: [Item] = []

    func mediaItem(_ item: Item) -> MediaItem {
        let type: MediaType = item.type.map { $0 == "series" ? .series : .movie } ?? self.type
        return MediaItem(id: item.imdb, type: type, title: item.title, poster: MetadataSupport.metahubPoster(item.imdb),
                         backdrop: MetadataSupport.metahubBackground(item.imdb), year: item.year, releaseInfo: item.year.map(String.init),
                         imdbID: item.imdb, tmdbID: item.tmdb)
    }

    /// The corner badge of a card: its rank, or the year it was honoured.
    func cardBadge(_ item: Item) -> String? {
        switch ordering {
        case .ranked, .spine: return item.rank.map(String.init)
        case .awarded: return item.awardYear.map(String.init)
        case .unordered: return nil
        }
    }
}

enum BrowseCuratedLists {
    private static func seed(_ id: String, _ title: String, _ curator: String, _ ordering: BrowseCuratedList.Ordering, type: MediaType = .movie,
                             badge: String? = nil, _ blurb: String) -> BrowseCuratedList {
        BrowseCuratedList(id: id, title: title, curator: curator, blurb: blurb, ordering: ordering, type: type, badge: badge)
    }

    static let seeds: [BrowseCuratedList] = [
        seed("nyt-tv-100", "The 100 Best TV Shows of the 21st Century", "The New York Times", .ranked, type: .series,
             "The paper's critics ranked the century's television, from Breaking Bad down to Scandal, and argued for every placement."),
        seed("sight-and-sound-2022", "The Greatest Films of All Time", "Sight and Sound", .ranked,
             "1,639 critics, programmers and academics voted in the British Film Institute's decennial poll. Jeanne Dielman took first place and the argument has not stopped since."),
        seed("criterion-collection", "The Criterion Collection", "Criterion", .spine,
             "Everything Criterion has released, in spine order, which is the order the collection grew rather than any ranking of it."),
        seed("afi-100-1998", "100 Years, 100 Movies", "American Film Institute", .ranked,
             "The AFI's first century list, chosen by 1,500 filmmakers, critics and historians. Citizen Kane leads it and Casablanca is second."),
        seed("national-film-registry", "The National Film Registry", "Library of Congress", .unordered,
             "Every December the Library of Congress selects twenty-five films as culturally, historically or aesthetically significant, and preserves them."),
        seed("national-film-registry-latest", "New to the National Film Registry", "Library of Congress", .unordered,
             "The films the Library of Congress added in its most recent December selection."),
        seed("nbr-top-ten", "Top Ten Films", "National Board of Review", .awarded,
             "A group of New York critics and academics has named ten films a year since 1930, which makes this the oldest unbroken top ten in American criticism."),
        seed("locarno-golden-leopard", "Golden Leopard", "Locarno Film Festival", .awarded, badge: "Golden Leopard",
             "Locarno's top prize, awarded since 1946 by the jury of its international competition."),
        seed("golden-horse-best-feature", "Best Feature Film", "Golden Horse Awards", .awarded, badge: "Golden Horse Best Film",
             "Taipei has honoured the year's best Chinese-language feature since 1962, and the winners come from Taiwan, Hong Kong and the mainland alike."),
        seed("sundance-documentary-jury", "Documentary Grand Jury Prize", "Sundance Film Festival", .awarded, badge: "Sundance Documentary Prize",
             "The documentary jury prize at Sundance, awarded every January since 1985."),
        seed("annecy-cristal-feature", "Cristal for a Feature Film", "Annecy International Animation Film Festival", .awarded, badge: "Annecy Cristal",
             "Annecy is where animation is judged by animators, and the Cristal is what it gives a feature. Awarded since 1985."),
        seed("karlovy-vary-crystal-globe", "Crystal Globe", "Karlovy Vary International Film Festival", .awarded, badge: "Crystal Globe",
             "The oldest top prize in central Europe. Karlovy Vary has run since 1946, and for decades it alternated years with Moscow, which is why the winners skip."),
        seed("san-sebastian-golden-shell", "Golden Shell", "San Sebastián International Film Festival", .awarded, badge: "Golden Shell",
             "Best film at San Sebastián since 1957, with a gap in the early eighties when the festival lost its competition."),
        seed("cannes-camera-dor", "Caméra d'Or", "Cannes Film Festival", .awarded, badge: "Caméra d'Or",
             "Cannes gives this to a first feature, whichever section it played in, so it is the one prize at the festival a director can only win once."),
        seed("tiff-peoples-choice", "People's Choice Award", "Toronto International Film Festival", .awarded, badge: "Toronto People's Choice",
             "Toronto runs no competition jury. Its top award is counted from ballots handed in by festival audiences."),
    ]

    private struct Index: Decodable {
        struct Entry: Decodable {
            var id: String
            var count: Int
            var head: [BrowseCuratedList.Item]
        }
        var lists: [Entry]
    }

    private struct Snapshot: Decodable {
        var items: [BrowseCuratedList.Item]
    }

    /// The lists with their sizes and first entries; a seed whose snapshot is missing is left out.
    static func lists() async throws -> [BrowseCuratedList] {
        let index: Index = try await BrowseRemoteData.fetch("data/curated/index.json")
        return seeds.compactMap { seed in
            guard let entry = index.lists.first(where: { $0.id == seed.id }), !entry.head.isEmpty else { return nil }
            var list = seed
            list.count = entry.count
            list.head = entry.head
            return list
        }
    }

    static func list(_ id: String) async throws -> BrowseCuratedList? { try await lists().first { $0.id == id } }

    /// Every entry of a list; the index already holds short lists in full.
    static func items(_ list: BrowseCuratedList) async throws -> [BrowseCuratedList.Item] {
        if list.head.count >= list.count { return list.head }
        let snapshot: Snapshot = try await BrowseRemoteData.fetch("data/curated/\(list.id).json")
        return snapshot.items
    }
}

/// One curated list: who compiled it and why, then every entry with its rank or award year.
struct BrowseCuratedListView: View {
    let listID: String
    @State private var list: BrowseCuratedList?
    @State private var items: [MediaItem] = []
    @State private var badges: [String: String] = [:]
    @State private var failure: String?
    @State private var focused = FocusedTitle()

    var body: some View {
        Group {
            if let list {
                VStack(spacing: 0) {
                    BrowsePageHeader(focused: focused, fallback: items.first, eyebrow: list.curator, title: list.title, subtitle: list.blurb)
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 28) {
                            RowHeader(title: "\(list.count) \(list.type == .series ? "shows" : "films")", subtitle: subtitle(list))
                            if items.isEmpty {
                                RowSkeleton()
                            } else {
                                BrowseMediaGrid(items: items, badge: { badges[$0.id] }, onFocus: { focused.set($0) })
                            }
                        }
                        .padding(.top, 24)
                        .padding(.bottom, 80)
                    }
                }
                .ignoresSafeArea(edges: .top)
            } else if let failure {
                StatusView(symbol: "exclamationmark.triangle", title: "Couldn't load this list", message: failure, actionTitle: "Try again") {
                    Task { await load() }
                }
            } else {
                if Studio.on { BrowsePageSkeleton() } else { LoadingView() }
            }
        }
        .task { if list == nil { await load() } }
    }

    private func subtitle(_ list: BrowseCuratedList) -> String? {
        switch list.ordering {
        case .ranked: return "Ranked"
        case .spine: return "In spine order"
        case .awarded: return "Newest first"
        case .unordered: return nil
        }
    }

    private func load() async {
        failure = nil
        do {
            guard let found = try await BrowseCuratedLists.list(listID) else {
                failure = "This list is no longer available."
                return
            }
            list = found
            show(found, found.head)
            show(found, try await BrowseCuratedLists.items(found))
        } catch {
            if items.isEmpty { failure = error.localizedDescription }
        }
    }

    private func show(_ list: BrowseCuratedList, _ entries: [BrowseCuratedList.Item]) {
        var seen = Set<String>()
        let unique = entries.filter { seen.insert($0.imdb).inserted }
        items = unique.map(list.mediaItem)
        badges = Dictionary(uniqueKeysWithValues: unique.compactMap { entry in list.cardBadge(entry).map { (entry.imdb, $0) } })
    }
}
