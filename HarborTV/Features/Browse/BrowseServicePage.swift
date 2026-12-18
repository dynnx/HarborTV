import SwiftUI
import Observation

/// A streaming service's catalog: its category rows, or a paged grid of its movies or shows.
struct ServicePageView: View {
    enum Mode: Hashable { case featured, movies, shows }

    let serviceID: String
    @State private var mode = Mode.featured
    @State private var rows: Loadable<[StreamingServiceRow]> = .idle
    @State private var list = BrowsePagedList()
    @State private var focused = FocusedTitle()
    @Environment(\.theme) private var theme

    init(serviceID: String) { self.serviceID = serviceID }

    private var service: StreamingService? { StreamingServiceCatalog.service(id: serviceID) }

    var body: some View {
        if let service {
            if BrowseTMDB.hasKey {
                content(service)
            } else {
                BrowseKeyRequiredView(title: service.name,
                                      message: "Streaming catalogs come from TMDB's watch-provider data. Add a free TMDB key in Settings to browse \(service.name).")
            }
        } else {
            StatusView(symbol: "questionmark.square.dashed", title: "Unknown service", message: "Harbor doesn't know a streaming service called \(serviceID).")
        }
    }

    private func content(_ service: StreamingService) -> some View {
        VStack(spacing: 0) {
            BrowsePageHeader(focused: focused, fallback: rows.value?.first?.items.first, eyebrow: "Streaming service", title: service.name,
                             subtitle: "What's streaming in \(Locale.current.localizedString(forRegionCode: TMDBClient.shared.region) ?? TMDBClient.shared.region)")
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                    BrowseChipBar(options: [(Mode.featured, "Featured"), (Mode.movies, "Movies"), (Mode.shows, "Shows")], selection: mode, segmented: true) { mode = $0 }
                    switch mode {
                    case .featured: featured(service)
                    case .movies, .shows: grid
                    }
                }
                .padding(.top, 8)
                .padding(.bottom, 80)
            }
        }
        .ignoresSafeArea(edges: .top)
        .task(id: mode) { await load(service) }
    }

    @ViewBuilder
    private func featured(_ service: StreamingService) -> some View {
        switch rows {
        case .idle, .loading:
            RowSkeleton()
            RowSkeleton()
        case .failed(let message):
            StatusView(symbol: "exclamationmark.triangle", title: "Couldn't load \(service.name)", message: message)
        case .loaded(let rows):
            if rows.isEmpty {
                StatusView(symbol: "tray", title: "Nothing found",
                           message: "TMDB lists no \(service.name) titles for your region. Change the region in Settings to see another country's catalog.")
            }
            ForEach(rows) { row in
                BrowseMediaRail(title: row.category.label, items: row.items,
                                seeAll: GridSpec(id: "service:\(service.id):\(row.category.id)", title: "\(service.name) · \(row.category.label)") { page in
                                    await StreamingServiceCatalog.page(service, category: row.category, page: page)
                                },
                                onFocus: { focused.set($0) })
            }
        }
    }

    @ViewBuilder
    private var grid: some View {
        if list.items.isEmpty {
            if list.isFinished {
                StatusView(symbol: "tray", title: "Nothing found", message: list.failure ?? "No titles are listed for your region.")
            } else {
                RowSkeleton()
            }
        } else {
            BrowseMediaGrid(items: list.items, onFocus: { focused.set($0) }, onReachEnd: { Task { await list.loadMore() } })
            if list.isLoading { ProgressView().frame(maxWidth: .infinity).padding(40) }
        }
    }

    private func load(_ service: StreamingService) async {
        focused.setImmediately(nil)
        switch mode {
        case .featured:
            guard rows.value == nil else { return }
            rows = .loading
            rows = .loaded(await StreamingServiceCatalog.rows(for: service).filter { !$0.items.isEmpty })
        case .movies, .shows:
            let id = mode == .movies ? "movies" : "tv"
            guard let category = StreamingServiceCatalog.categories.first(where: { $0.id == id }) else { return }
            list.limit = StreamingServiceCatalog.maximumPerBucket
            list.reset { page in await StreamingServiceCatalog.page(service, category: category, page: page) }
            await list.loadMore()
        }
    }
}
