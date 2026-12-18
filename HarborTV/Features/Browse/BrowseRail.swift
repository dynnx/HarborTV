import SwiftUI
import Observation

/// One rail of a browse room: an id, a title and a paged loader (pages are 1-based).
struct BrowseRailSpec: Identifiable {
    let id: String
    var title: String
    var subtitle: String? = nil
    var style: MediaRowStyle = .poster
    /// False for rails whose source has a single page.
    var paginates = true
    let load: (_ page: Int) async throws -> [MediaItem]

    init(id: String, title: String, subtitle: String? = nil, style: MediaRowStyle = .poster, paginates: Bool = true,
         load: @escaping (_ page: Int) async throws -> [MediaItem]) {
        self.id = id; self.title = title; self.subtitle = subtitle; self.style = style; self.paginates = paginates; self.load = load
    }

    /// The "See all" grid: the same loader without the rail's cap.
    func gridSpec(prefix: String) -> GridSpec {
        GridSpec(id: "\(prefix):\(id)", title: title, subtitle: subtitle, load: load)
    }

    static func discover(_ id: String, _ title: String, subtitle: String? = nil, kind: TMDBKind, _ parameters: [String: String]) -> BrowseRailSpec {
        BrowseRailSpec(id: id, title: title, subtitle: subtitle) { page in try await BrowseTMDB.discover(kind, parameters, page: page) }
    }

    /// A keyless Cinemeta catalog; pages advance by Cinemeta's own page size.
    static func cinemeta(_ id: String, _ title: String, subtitle: String? = nil, type: MediaType,
                         kind: CinemetaClient.CatalogKind = .top, genre: String? = nil) -> BrowseRailSpec {
        BrowseRailSpec(id: id, title: title, subtitle: subtitle) { page in
            try await CinemetaClient.catalog(type, kind, genre: genre, skip: (page - 1) * CinemetaClient.pageSize)
                .filter { $0.poster != nil }
        }
    }
}

/// Loads a room's rails lazily: a first batch up front, further batches as the viewer scrolls down,
/// and more pages of a rail as its end scrolls into view.
@MainActor
@Observable
final class BrowseRailsModel {
    struct Rail: Identifiable {
        let spec: BrowseRailSpec
        var items: [MediaItem]
        var page = 1
        var hasMore: Bool
        var id: String { spec.id }
    }

    /// Upstream caps a rail at 30 cards; the rest lives behind "See all".
    static let maximumPerRail = 30
    static let batchSize = 6

    private(set) var rails: [Rail] = []
    private(set) var isLoadingBatch = false
    private(set) var didLoadAnything = false
    @ObservationIgnored private var specs: [BrowseRailSpec] = []
    @ObservationIgnored private var nextSpec = 0
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var paging = Set<String>()
    let gridPrefix: String

    init(gridPrefix: String) { self.gridPrefix = gridPrefix }

    var hasPendingSpecs: Bool { nextSpec < specs.count }
    var isEmpty: Bool { rails.isEmpty && !isLoadingBatch && !hasPendingSpecs }

    func rail(_ id: String) -> Rail? { rails.first { $0.id == id } }

    /// Replaces the rails and loads the first batch.
    func start(_ specs: [BrowseRailSpec]) async {
        generation += 1
        self.specs = specs
        nextSpec = 0
        rails = []
        paging = []
        isLoadingBatch = false
        didLoadAnything = false
        await loadNextBatch()
    }

    func loadNextBatch() async {
        guard !isLoadingBatch, hasPendingSpecs else { return }
        let token = generation
        isLoadingBatch = true
        let batch = Array(specs[nextSpec..<min(specs.count, nextSpec + Self.batchSize)])
        nextSpec += batch.count
        await withTaskGroup(of: (BrowseRailSpec, [MediaItem]).self) { group in
            for spec in batch {
                group.addTask { (spec, BrowseTMDB.unique((try? await spec.load(1)) ?? []).filter { $0.poster != nil }) }
            }
            for await (spec, items) in group {
                guard token == generation, !items.isEmpty else { continue }
                insert(Rail(spec: spec, items: Array(items.prefix(Self.maximumPerRail)),
                            hasMore: spec.paginates && items.count >= 14 && items.count < Self.maximumPerRail))
            }
        }
        guard token == generation else { return }
        isLoadingBatch = false
        didLoadAnything = true
        // A batch of empty rails must not leave the page without a way to ask for the next one.
        if rails.count < 3, hasPendingSpecs { await loadNextBatch() }
    }

    private func insert(_ rail: Rail) {
        let order = Dictionary(uniqueKeysWithValues: specs.enumerated().map { ($1.id, $0) })
        let position = order[rail.id] ?? .max
        let index = rails.firstIndex { (order[$0.id] ?? .max) > position } ?? rails.count
        rails.insert(rail, at: index)
    }

    func loadMore(_ id: String) {
        guard let index = rails.firstIndex(where: { $0.id == id }), rails[index].hasMore, !paging.contains(id) else { return }
        let rail = rails[index]
        let token = generation
        paging.insert(id)
        Task {
            let more = (try? await rail.spec.load(rail.page + 1)) ?? []
            paging.remove(id)
            guard token == generation, let index = rails.firstIndex(where: { $0.id == id }) else { return }
            let known = Set(rails[index].items.map(\.id))
            let combined = rails[index].items + more.filter { $0.poster != nil && !known.contains($0.id) }
            let capped = combined.count >= Self.maximumPerRail
            rails[index].items = Array(combined.prefix(Self.maximumPerRail))
            rails[index].page += 1
            rails[index].hasMore = !capped && !more.isEmpty
        }
    }

    /// The rails as shown: a title appears once per room (first rail wins) and thin rails are dropped.
    func displayRails(excluding taken: Set<String> = [], hiding hidden: Set<String> = []) -> [Rail] {
        var seen = taken
        return rails.compactMap { rail in
            guard !hidden.contains(rail.id) else { return nil }
            var copy = rail
            copy.items = rail.items.filter { seen.insert($0.id).inserted }
            return copy.items.count >= 4 ? copy : nil
        }
    }
}

/// Renders a model's rails, skeletons while batches load, and the sentinel that asks for the next batch.
struct BrowseRailsList: View {
    let model: BrowseRailsModel
    var excluding: Set<String> = []
    var hiding: Set<String> = []
    var onFocus: ((MediaItem) -> Void)? = nil

    var body: some View {
        let rails = model.displayRails(excluding: excluding, hiding: hiding)
        BrowseRailRows(model: model, rails: rails, onFocus: onFocus)
        BrowseRailsFooter(model: model, showsExtraSkeleton: rails.isEmpty)
    }
}

/// Some of a model's rails, for pages that put other sections between them.
struct BrowseRailRows: View {
    let model: BrowseRailsModel
    let rails: [BrowseRailsModel.Rail]
    var onFocus: ((MediaItem) -> Void)? = nil

    var body: some View {
        ForEach(rails) { rail in
            BrowseMediaRail(title: rail.spec.title, subtitle: rail.spec.subtitle, items: rail.items, style: rail.spec.style,
                            seeAll: rail.spec.gridSpec(prefix: model.gridPrefix), onFocus: onFocus,
                            onReachEnd: { model.loadMore(rail.id) })
        }
    }
}

struct BrowseRailsFooter: View {
    let model: BrowseRailsModel
    var showsExtraSkeleton = false

    var body: some View {
        if model.isLoadingBatch || !model.didLoadAnything {
            RowSkeleton()
            if showsExtraSkeleton { RowSkeleton() }
        } else if model.hasPendingSpecs {
            Color.clear.frame(height: 1).onAppear { Task { await model.loadNextBatch() } }
        }
    }
}

/// The featured banner at the top of a room: one title of a small pool with Play, Details and a way to see the next pick.
struct BrowseHeroBanner: View {
    let slides: [MediaItem]
    var eyebrow: String? = nil
    var height: CGFloat = Metrics.heroHeight
    var isLoading = false
    var onFocus: (() -> Void)? = nil
    let play: (MediaItem) -> Void

    @State private var index = 0
    @FocusState private var focus: Control?
    @Environment(\.theme) private var theme
    @Environment(\.navigate) private var navigate
    private enum Control: Hashable { case play, details, next }

    var body: some View {
        Group {
            if Studio.on { studio } else { classic }
        }
        .focusSection()
        .defaultFocus($focus, .play)
        .onChange(of: focus) { _, now in if now != nil { onFocus?() } }
        .onChange(of: slides.map(\.id)) { _, _ in index = 0 }
    }

    private var studio: some View {
        ZStack(alignment: .bottomLeading) {
            if !slides.isEmpty {
                let shown = min(index, slides.count - 1)
                let item = slides[shown]
                StudioHero(item: item, eyebrow: eyebrow, index: shown, count: slides.count, height: height) {
                    Button { play(item) } label: { Label("Play", systemImage: "play.fill") }
                        .buttonStyle(.studio(.primary, size: .large)).focused($focus, equals: .play)
                    Button { navigate(.detail(item)) } label: { Label("Details", systemImage: "info.circle") }
                        .buttonStyle(.studio(.secondary, size: .large)).focused($focus, equals: .details)
                        .contextMenu { BrowseTitleMenu(item: item) { navigate(.detail(item)) } }
                    if slides.count > 1 {
                        Button {
                            withAnimation(.studio(0.26)) { index = (shown + 1) % slides.count }
                        } label: { Label("Next pick", systemImage: "chevron.right") }
                            .buttonStyle(.studio(.quiet, size: .large)).focused($focus, equals: .next)
                    }
                }
            } else if isLoading {
                VStack(alignment: .leading, spacing: 22) {
                    StudioSkeleton(radius: 6).frame(width: 180, height: 20)
                    StudioSkeleton(radius: 12).frame(width: 620, height: 64)
                    StudioSkeleton(radius: 6).frame(width: 760, height: 22)
                    StudioSkeleton(radius: 100).frame(width: 200, height: 68).padding(.top, 10)
                }
                .padding(.horizontal, Metrics.gutter)
                .padding(.bottom, 24)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: height, alignment: .bottomLeading)
    }

    private var classic: some View {
        let item = slides.isEmpty ? nil : slides[min(index, slides.count - 1)]
        return ZStack(alignment: .bottomLeading) {
            HeroBackdrop(url: item?.backdrop ?? item?.poster, height: height)
            if let item {
                VStack(alignment: .leading, spacing: 28) {
                    HeroInfo(item: item, eyebrow: eyebrow, overviewLines: 2).id(item.id).transition(.opacity)
                    HStack(spacing: 20) {
                        Button { play(item) } label: { Label("Play", systemImage: "play.fill") }
                            .buttonStyle(HarborButtonStyle(.primary)).focused($focus, equals: .play)
                        Button { navigate(.detail(item)) } label: { Label("Details", systemImage: "info.circle") }
                            .buttonStyle(HarborButtonStyle(.secondary)).focused($focus, equals: .details)
                            .contextMenu { BrowseTitleMenu(item: item) { navigate(.detail(item)) } }
                        if slides.count > 1 {
                            Button {
                                withAnimation(.easeInOut(duration: 0.35)) { index = (index + 1) % slides.count }
                            } label: { Label("Next pick", systemImage: "chevron.right") }
                                .buttonStyle(HarborButtonStyle(.ghost)).focused($focus, equals: .next)
                            HStack(spacing: 8) {
                                ForEach(slides.indices, id: \.self) { dot in
                                    Circle().fill(dot == index ? theme.ink : theme.inkSubtle.opacity(0.5)).frame(width: 9, height: 9)
                                }
                            }
                            .padding(.leading, 8)
                        }
                    }
                }
                .padding(.horizontal, Metrics.gutter)
                .padding(.bottom, 44)
            }
        }
        .frame(height: height)
    }
}

/// Starts playback of a featured title: a movie goes to its stream picker, a show to the first episode
/// the viewer has not finished (falling back to the detail page when its episodes cannot be listed).
@MainActor
enum BrowsePlayAction {
    static func play(_ item: MediaItem, navigate: NavigateAction) {
        guard item.type.isEpisodic else {
            navigate(.streams(item))
            return
        }
        Task {
            let resolved = await MetadataService.resolveIDs(item)
            guard let imdb = resolved.imdbID, let episodes = try? await CinemetaClient.episodes(imdbID: imdb) else {
                navigate(.detail(item))
                return
            }
            let regular = episodes.filter { $0.season >= 1 && $0.isReleased }
            guard !regular.isEmpty else {
                navigate(.detail(item))
                return
            }
            LibraryStore.shared.registerEpisodes(for: resolved, episodes: episodes)
            let next = regular.first { !LibraryStore.shared.isWatched(item: resolved, episode: $0) } ?? regular[0]
            navigate(.streams(resolved, episode: next, episodes: episodes))
        }
    }
}

/// The pinned header of a browse room: the featured banner while focus is on it, the focused card's backdrop and
/// facts once the viewer moves down into the rails (which scroll underneath it).
struct BrowseRoomHeader: View {
    let focused: FocusedTitle
    let slides: [MediaItem]
    var eyebrow: String? = nil
    var isLoading = false
    @Binding var browsing: Bool
    @Environment(\.navigate) private var navigate

    static let bannerHeight: CGFloat = 600
    static let ambientHeight: CGFloat = 470

    var body: some View {
        let ambient = browsing && focused.item != nil
        let height = ambient ? Self.ambientHeight : Self.bannerHeight
        ZStack(alignment: .bottom) {
            if ambient {
                AmbientHeader(focused: focused, fallback: slides.first, height: height).transition(.opacity)
            }
            // The banner stays in the tree (transparent) so focus can travel back up to its buttons.
            BrowseHeroBanner(slides: slides, eyebrow: eyebrow, height: height, isLoading: isLoading, onFocus: {
                withAnimation(browseMotion(0.3)) { browsing = false }
            }) { BrowsePlayAction.play($0, navigate: navigate) }
            .opacity(ambient ? 0 : 1)
        }
        .frame(height: height)
        .browseHeaderClip()
    }
}

/// Genre chips that open genre pages.
struct BrowseGenreChips: View {
    let mediaType: String
    let genres: [(id: Int, name: String)]
    @Environment(\.navigate) private var navigate

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 16) {
                ForEach(genres, id: \.id) { genre in
                    Chip(title: genre.name) { navigate(.genre(mediaType: mediaType, id: genre.id, name: genre.name)) }
                }
            }
            .padding(.horizontal, Metrics.gutter)
            .padding(.vertical, 16)
        }
        .scrollClipDisabled()
        .focusSection()
    }
}
