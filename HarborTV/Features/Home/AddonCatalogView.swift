import SwiftUI

/// One addon catalog as a full-screen grid: pages with the protocol's `skip` extra and filters by genre when the
/// catalog declares genres. Reusable from any room: `AddonCatalogView(addon:catalog:)`.
struct AddonCatalogView: View {
    let addon: InstalledAddon
    let catalog: AddonCatalog
    private let heading: String

    @State private var items: [MediaItem] = []
    @State private var genre: String?
    /// Items the addon has answered so far, duplicates included: the next page's `skip`.
    @State private var offset = 0
    @State private var loading = false
    @State private var finished = false
    @State private var failure: String?
    /// Bumped when the genre changes so a slow answer for the previous genre is dropped.
    @State private var generation = 0
    @Environment(\.theme) private var theme

    init(addon: InstalledAddon, catalog: AddonCatalog, title: String? = nil) {
        self.addon = addon
        self.catalog = catalog
        heading = title ?? catalog.name?.nilIfEmpty ?? catalog.id
        // A catalog that requires a genre has no "All": start on its first option, as the row does.
        _genre = State(initialValue: Self.genreIsRequired(catalog) ? catalog.genres.first : nil)
    }

    private static func genreIsRequired(_ catalog: AddonCatalog) -> Bool {
        catalog.extraRequired?.contains("genre") == true || catalog.extra?.contains { $0.name == "genre" && $0.isRequired == true } == true
    }

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: Metrics.posterSize.width, maximum: Metrics.posterSize.width), spacing: Metrics.cardSpacing, alignment: .top)]
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
                let source = "\(addon.manifest.name) · \(HomeRowCatalog.typeLabel(catalog.type))"
                if Studio.on {
                    StudioPageHeader(title: heading, subtitle: source)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(heading).font(.harborTitle).foregroundStyle(theme.ink)
                        Text(source).font(.harborBody).foregroundStyle(theme.inkMuted)
                    }
                    .padding(.horizontal, Metrics.gutter)
                }

                if !catalog.genres.isEmpty { genreChips }

                if items.isEmpty, let failure {
                    StatusView(symbol: "exclamationmark.triangle", title: "Couldn't load this catalog", message: failure,
                               actionTitle: "Try again") { Task { await loadMore() } }
                } else if items.isEmpty, finished {
                    StatusView(symbol: "tray", title: "Nothing here", message: genre.map { "This catalog has no titles in \($0)." })
                } else if items.isEmpty, Studio.on {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 48) {
                        ForEach(0..<14, id: \.self) { _ in
                            VStack(alignment: .leading, spacing: 20) {
                                StudioSkeleton().frame(width: Metrics.posterSize.width, height: Metrics.posterSize.height)
                                StudioSkeleton(radius: 6).frame(width: Metrics.posterSize.width * 0.6, height: 20)
                            }
                        }
                    }
                    .padding(.horizontal, Metrics.gutter)
                } else if items.isEmpty {
                    LoadingView().frame(height: 400)
                } else {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 48) {
                        ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                            HomeTitleCard(item: item, showsTitle: true)
                                .onAppear { if index >= items.count - 8 { Task { await loadMore() } } }
                        }
                    }
                    .padding(.horizontal, Metrics.gutter)
                    .focusSection()
                    if loading { ProgressView().frame(maxWidth: .infinity).padding(40) }
                }
            }
            .padding(.top, 40)
            .padding(.bottom, 80)
        }
        .task(id: genre) { await reload() }
    }

    private var genreChips: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 14) {
                if !Self.genreIsRequired(catalog) {
                    Chip(title: "All", selected: genre == nil) { genre = nil }
                }
                ForEach(catalog.genres, id: \.self) { name in
                    Chip(title: name, selected: genre == name) { genre = name }
                }
            }
            .padding(.horizontal, Metrics.gutter)
            .padding(.vertical, 12)
        }
        .scrollClipDisabled()
        .focusSection()
    }

    private func reload() async {
        generation += 1
        items = []
        offset = 0
        finished = false
        failure = nil
        loading = false
        await loadMore()
    }

    private func loadMore() async {
        guard !loading, !finished else { return }
        loading = true
        failure = nil
        let token = generation
        do {
            let page = try await AddonClient.catalog(addon: addon, catalog: catalog, genre: genre, skip: offset)
            guard token == generation else { return }
            let known = Set(items.map(\.id))
            let fresh = page.filter { !known.contains($0.id) }
            offset += page.count
            items.append(contentsOf: fresh)
            // Addons without `skip` answer the same first page forever; stop after one.
            if page.isEmpty || fresh.isEmpty || !catalog.supportsSkip { finished = true }
        } catch is CancellationError {
        } catch {
            guard token == generation else { return }
            failure = error.localizedDescription
            if !items.isEmpty { finished = true }
        }
        if token == generation { loading = false }
    }
}
