import SwiftUI

enum BrowseBrandKind: String, Hashable {
    case studio, network

    var title: String { self == .studio ? "Studios" : "Networks" }
}

/// A studio or network from upstream's ranked brand index.
struct BrowseBrand: Identifiable, Hashable {
    let kind: BrowseBrandKind
    let id: Int
    let name: String
    let logo: URL?
    let country: String?
    let titleCount: Int
    /// "1975 to 2026"
    let span: String
    let rating: Double?
    let art: [URL]

    var route: Route {
        kind == .studio ? BrowseRoutes.company(id: id, name: name, mediaType: "movie") : BrowseRoutes.network(id: id, name: name)
    }
}

enum BrowseBrands {
    private struct Index: Decodable {
        struct Brand: Decodable {
            var i: Int
            var n: String
            var l: String?
            var c: String?
            var k: Int
            var y: String
            var r: Double?
            var a: [String]
        }
        var studio: [Brand]
        var network: [Brand]
    }

    /// The sixty most-watched studios or networks, most popular first.
    static func ranking(_ kind: BrowseBrandKind) async throws -> [BrowseBrand] {
        let index: Index = try await BrowseRemoteData.fetch("lib/providers/tmdb/brand-index-top.json")
        return (kind == .studio ? index.studio : index.network).map { raw in
            BrowseBrand(kind: kind, id: raw.i, name: raw.n, logo: raw.l.flatMap { TMDBClient.image($0, size: "w300") }, country: raw.c,
                        titleCount: raw.k, span: raw.y, rating: raw.r, art: raw.a.compactMap { TMDBClient.image($0, size: "w342") })
        }
    }
}

/// A studio or network: its logo over a still from its catalog.
struct BrowseBrandTile: View {
    let brand: BrowseBrand
    var size = CGSize(width: 400, height: 225)
    @Environment(\.theme) private var theme
    @Environment(\.navigate) private var navigate
    @FocusState private var isFocused: Bool

    var body: some View {
        if Studio.on { studio } else { classic }
    }

    private var studio: some View {
        VStack(alignment: .leading, spacing: 20) {
            Button { navigate(brand.route) } label: {
                theme.elevated
                    .overlay {
                        HStack(spacing: 0) {
                            ForEach(brand.art.prefix(3), id: \.self) { url in
                                RemoteImage(url: url, maxPixel: 342) { Color.clear }.frame(width: size.width / 3, height: size.height).clipped()
                            }
                        }
                        .opacity(0.3)
                    }
                    .overlay {
                        if let logo = brand.logo {
                            RemoteImage(url: logo, maxPixel: 300, contentMode: .fit) {
                                Text(brand.name).font(.studio(Studio.labelSize, .semibold)).foregroundStyle(.black).multilineTextAlignment(.center)
                            }
                            .padding(18)
                            .frame(width: size.width * 0.56, height: size.height * 0.44)
                            .background(.white.opacity(0.94), in: RoundedRectangle(cornerRadius: Studio.cardRadius, style: .continuous))
                        } else {
                            Text(brand.name).font(.studio(30, .semibold)).foregroundStyle(theme.ink).multilineTextAlignment(.center).padding(20)
                        }
                    }
                    .frame(width: size.width, height: size.height)
            }
            .buttonStyle(StudioCardStyle())
            .accessibilityLabel(brand.name)
            StudioCardText(title: brand.name, detail: "\(brand.titleCount) titles · \(brand.span)", width: size.width).accessibilityHidden(true)
        }
    }

    private var classic: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button { navigate(brand.route) } label: {
                ZStack {
                    theme.raised
                    HStack(spacing: 0) {
                        ForEach(brand.art.prefix(3), id: \.self) { url in
                            RemoteImage(url: url, maxPixel: 342) { Color.clear }.frame(width: size.width / 3, height: size.height)
                        }
                    }
                    .opacity(0.3)
                    if let logo = brand.logo {
                        RemoteImage(url: logo, maxPixel: 300, contentMode: .fit) {
                            Text(brand.name).font(.harborLabel).fontWeight(.bold).foregroundStyle(theme.ink)
                        }
                        .padding(18)
                        .frame(width: size.width * 0.62, height: size.height * 0.5)
                        .background(.white.opacity(0.92), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    } else {
                        Text(brand.name).font(.harborRowTitle).foregroundStyle(theme.ink).multilineTextAlignment(.center).padding(20)
                    }
                }
                .frame(width: size.width, height: size.height)
            }
            .buttonStyle(CardButtonStyle())
            .focused($isFocused)
            VStack(alignment: .leading, spacing: 2) {
                Text(brand.name).font(.harborCaption).foregroundStyle(isFocused ? theme.ink : theme.inkMuted).lineLimit(1)
                Text("\(brand.titleCount) titles · \(brand.span)").font(.harborTiny).foregroundStyle(theme.inkSubtle).lineLimit(1)
            }
            .frame(width: size.width, alignment: .leading)
        }
    }
}

/// All ranked studios or networks, sortable.
struct BrowseBrandsView: View {
    enum Sort: Hashable { case popular, titles, rated, alphabetical }

    let kind: BrowseBrandKind
    @State private var brands: Loadable<[BrowseBrand]> = .idle
    @State private var sort = Sort.popular

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                RoomTitle(title: kind == .studio ? "All studios" : "All networks",
                          subtitle: "The studios and networks behind what you watch, ranked by what people are watching now.")
                if !BrowseTMDB.hasKey {
                    BrowseKeyNotice(title: "A TMDB key opens these pages", message: "Each \(kind.rawValue) page lists its catalog from TMDB.")
                }
                BrowseChipBar(options: [(Sort.popular, "Most popular"), (Sort.titles, "Most titles"), (Sort.rated, "Highest rated"), (Sort.alphabetical, "A to Z")],
                              selection: sort) { sort = $0 }
                switch brands {
                case .idle, .loading:
                    if Studio.on { BrowseTileSkeletons(showsTitles: true) } else { RowSkeleton(style: .landscape) }
                case .failed(let message):
                    StatusView(symbol: "exclamationmark.triangle", title: "Couldn't load the list", message: message, actionTitle: "Try again") {
                        Task { await load() }
                    }
                case .loaded(let brands):
                    let columns = [GridItem(.adaptive(minimum: 400, maximum: 400), spacing: Metrics.cardSpacing, alignment: .top)]
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 44) {
                        ForEach(sorted(brands)) { BrowseBrandTile(brand: $0) }
                    }
                    .padding(.horizontal, Metrics.gutter)
                    .focusSection()
                }
            }
            .padding(.top, 60)
            .padding(.bottom, 80)
        }
        .task { if brands.value == nil { await load() } }
    }

    private func sorted(_ brands: [BrowseBrand]) -> [BrowseBrand] {
        switch sort {
        case .popular: return brands
        case .titles: return brands.sorted { $0.titleCount > $1.titleCount }
        case .rated: return brands.sorted { ($0.rating ?? 0) > ($1.rating ?? 0) }
        case .alphabetical: return brands.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
    }

    private func load() async {
        brands = .loading
        do { brands = .loaded(try await BrowseBrands.ranking(kind)) } catch { brands = .failed(error.localizedDescription) }
    }
}
