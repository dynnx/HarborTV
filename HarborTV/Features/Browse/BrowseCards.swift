import SwiftUI

/// Library actions behind the long-press menu. TMDB rows may still carry a "tmdb:" id, so the item is resolved
/// to its IMDb id first: that is the id the Stremio library syncs.
@MainActor
enum BrowseLibraryActions {
    private static func knownIMDbID(_ item: MediaItem) -> String? {
        if let imdb = item.imdbID { return imdb }
        guard let tmdb = item.tmdbID else { return nil }
        return TMDBIDResolver.shared.cachedIMDbID(kind: TMDBKind(item.type), tmdbID: tmdb)
    }

    private static func canonical(_ item: MediaItem) -> MediaItem {
        guard item.imdbID == nil, let imdb = knownIMDbID(item) else { return item }
        var copy = item
        copy.id = imdb
        copy.imdbID = imdb
        return copy
    }

    static func isInLibrary(_ item: MediaItem) -> Bool { LibraryStore.shared.isInLibrary(canonical(item)) }
    static func isWatched(_ item: MediaItem) -> Bool { LibraryStore.shared.isWatched(item: canonical(item), episode: nil) }

    static func toggleLibrary(_ item: MediaItem) {
        Task {
            let resolved = await MetadataService.resolveIDs(item)
            _ = LibraryStore.shared.toggle(resolved)
        }
    }

    static func addToLibrary(_ item: MediaItem) {
        Task {
            let resolved = await MetadataService.resolveIDs(item)
            if !LibraryStore.shared.isInLibrary(resolved) { LibraryStore.shared.add(resolved) }
        }
    }

    static func toggleWatched(_ item: MediaItem) {
        Task {
            let resolved = await MetadataService.resolveIDs(item)
            let watched = LibraryStore.shared.isWatched(item: resolved, episode: nil)
            LibraryStore.shared.markWatched(item: resolved, episode: nil, watched: !watched)
        }
    }
}

/// The long-press menu of a title card.
struct BrowseTitleMenu: View {
    let item: MediaItem
    let openDetails: () -> Void

    var body: some View {
        let saved = BrowseLibraryActions.isInLibrary(item)
        let watched = BrowseLibraryActions.isWatched(item)
        Button { BrowseLibraryActions.toggleLibrary(item) } label: {
            Label(saved ? "Remove from library" : "Add to library", systemImage: saved ? "bookmark.slash" : "bookmark")
        }
        Button { BrowseLibraryActions.toggleWatched(item) } label: {
            Label(watched ? "Mark as unwatched" : "Mark as watched", systemImage: watched ? "eye.slash" : "checkmark.circle")
        }
        Button(action: openDetails) { Label("Details", systemImage: "info.circle") }
    }
}

/// A title card with the long-press menu. The kit's cards own their button, and on tvOS a context menu only
/// opens from the focusable view itself, so Browse draws its own cards from the kit's parts.
struct BrowseTitleCard: View {
    enum Shape: Equatable { case poster, landscape, ranked(Int) }

    let item: MediaItem
    var shape: Shape = .poster
    var size: CGSize? = nil
    var progress: Double? = nil
    var subtitle: String? = nil
    /// Studio only: "S2 E4" before the subtitle, and "23 min left" on the artwork.
    var tag: String? = nil
    var timeLeft: String? = nil
    var badge: String? = nil
    var showsTitle = false
    /// Nil reads the watched state from the library.
    var watched: Bool? = nil
    var onFocus: ((MediaItem) -> Void)? = nil
    var action: (() -> Void)? = nil

    @Environment(\.theme) private var theme
    @Environment(\.navigate) private var navigate
    @FocusState private var focused: Bool

    private var cardSize: CGSize { size ?? (shape == .landscape ? Metrics.landscapeSize : Metrics.posterSize) }
    private var isWatched: Bool { watched ?? BrowseLibraryActions.isWatched(item) }
    private func select() { if let action { action() } else { navigate(.detail(item)) } }

    var body: some View {
        Group {
            if Studio.on { studio } else { classic }
        }
        .onChange(of: focused) { _, now in if now { onFocus?(item) } }
    }

    @ViewBuilder
    private var studio: some View {
        if case .ranked(let rank) = shape {
            studioButton.modifier(StudioRank(rank: rank, size: cardSize))
        } else {
            VStack(alignment: .leading, spacing: 20) {
                studioButton
                if shape == .landscape || showsTitle {
                    StudioCardText(title: item.title, tag: tag, detail: subtitle, width: cardSize.width).accessibilityHidden(true)
                }
            }
        }
    }

    private var studioButton: some View {
        Button(action: select) {
            StudioArt(title: item.title, image: shape == .landscape ? ArtworkService.backdrop(for: item) : ArtworkService.poster(for: item),
                      fallback: item.poster, size: cardSize)
                .overlay { StudioCardMarks(progress: progress, timeLeft: timeLeft, badge: badge, watched: isWatched) }
        }
        .buttonStyle(StudioCardStyle())
        .focused($focused)
        .contextMenu { BrowseTitleMenu(item: item) { navigate(.detail(item)) } }
        .accessibilityLabel([item.title, tag, subtitle, timeLeft, badge].compactMap { $0 }.joined(separator: ", "))
    }

    private var classic: some View {
        Group {
            if case .ranked(let rank) = shape {
                HStack(alignment: .bottom, spacing: -28) {
                    Text("\(rank)")
                        .font(.system(size: cardSize.height * 0.72, weight: .black, design: .rounded))
                        .foregroundStyle(LinearGradient(colors: [theme.inkSubtle.opacity(0.9), theme.raised.opacity(0.6)], startPoint: .top, endPoint: .bottom))
                        .minimumScaleFactor(0.5)
                        .lineLimit(1)
                        .frame(width: cardSize.width * (rank >= 10 ? 0.95 : 0.6), alignment: .trailing)
                        .offset(y: cardSize.height * 0.1)
                    button
                }
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    button
                    if shape == .landscape || showsTitle {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.title).font(.harborCaption).foregroundStyle(focused ? theme.ink : theme.inkMuted).lineLimit(1)
                            if let subtitle { Text(subtitle).font(.harborTiny).foregroundStyle(theme.inkSubtle).lineLimit(1) }
                        }
                        .frame(width: cardSize.width, alignment: .leading)
                    }
                }
            }
        }
    }

    private var button: some View {
        Button(action: select) {
            ZStack(alignment: .bottom) {
                if shape == .landscape {
                    RemoteImage(url: ArtworkService.backdrop(for: item) ?? item.poster, maxPixel: cardSize.width * 2) { PosterFallback(item: item) }
                    LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .center, endPoint: .bottom)
                    if let logo = item.logo {
                        HStack {
                            RemoteImage(url: logo, maxPixel: 500, contentMode: .fit) { Color.clear }
                                .frame(maxWidth: cardSize.width * 0.5, maxHeight: cardSize.height * 0.3, alignment: .bottomLeading)
                            Spacer()
                        }
                        .padding(16)
                        .padding(.bottom, progress == nil ? 0 : 8)
                    }
                } else {
                    RemoteImage(url: ArtworkService.poster(for: item), maxPixel: cardSize.height * 2) { PosterFallback(item: item) }
                }
                CardMarks(progress: progress, watched: isWatched, badge: badge, rating: nil)
            }
            .frame(width: cardSize.width, height: cardSize.height)
        }
        .buttonStyle(CardButtonStyle())
        .focused($focused)
        .contextMenu { BrowseTitleMenu(item: item) { navigate(.detail(item)) } }
    }
}

/// A titled rail of title cards with long-press menus, paging and an optional "See all" card.
struct BrowseMediaRail: View {
    let title: String
    var subtitle: String? = nil
    let items: [MediaItem]
    var style: MediaRowStyle = .poster
    var seeAll: GridSpec? = nil
    var badge: ((MediaItem) -> String?)? = nil
    var onFocus: ((MediaItem) -> Void)? = nil
    var onReachEnd: (() -> Void)? = nil

    @Environment(\.navigate) private var navigate

    var body: some View {
        VStack(alignment: .leading, spacing: Studio.on ? Studio.headerGap : 18) {
            RowHeader(title: title, subtitle: subtitle)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: style == .ranked ? 28 : Metrics.cardSpacing) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        BrowseTitleCard(item: item, shape: shape(index, item), badge: badge?(item), onFocus: onFocus)
                            .onAppear { if index >= items.count - 4 { onReachEnd?() } }
                    }
                    if let seeAll {
                        SeeAllCard(size: style == .landscape ? Metrics.landscapeSize : Metrics.posterSize) { navigate(.grid(seeAll)) }
                    }
                }
                .padding(.horizontal, Metrics.gutter)
                .padding(.vertical, 34)
            }
            .scrollClipDisabled()
            .padding(.vertical, -34)
        }
        .focusSection()
    }

    private func shape(_ index: Int, _ item: MediaItem) -> BrowseTitleCard.Shape {
        switch style {
        case .poster: return .poster
        case .landscape: return .landscape
        case .ranked: return .ranked(item.rank ?? index + 1)
        }
    }
}

/// A lazy poster grid of title cards with long-press menus. Embed inside a vertical ScrollView.
struct BrowseMediaGrid: View {
    let items: [MediaItem]
    var badge: ((MediaItem) -> String?)? = nil
    var watched: ((MediaItem) -> Bool)? = nil
    var onFocus: ((MediaItem) -> Void)? = nil
    var onReachEnd: (() -> Void)? = nil

    var body: some View {
        let size = Metrics.posterSize
        let columns = [GridItem(.adaptive(minimum: size.width, maximum: size.width), spacing: Metrics.cardSpacing, alignment: .top)]
        LazyVGrid(columns: columns, alignment: .leading, spacing: 48) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                BrowseTitleCard(item: item, badge: badge?(item), showsTitle: true, watched: watched?(item), onFocus: onFocus)
                    .onAppear { if index >= items.count - 8 { onReachEnd?() } }
            }
        }
        .padding(.horizontal, Metrics.gutter)
        .focusSection()
    }
}

/// Pages through a loader for a grid: 1-based pages, stops on an empty or all-duplicate page.
@MainActor
@Observable
final class BrowsePagedList {
    private(set) var items: [MediaItem] = []
    private(set) var isLoading = false
    private(set) var isFinished = false
    private(set) var failure: String?
    @ObservationIgnored private var page = 0
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var loader: ((Int) async throws -> [MediaItem])?
    @ObservationIgnored var limit = 600

    func reset(_ loader: @escaping (Int) async throws -> [MediaItem]) {
        generation += 1
        self.loader = loader
        items = []
        page = 0
        isLoading = false
        isFinished = false
        failure = nil
    }

    func loadMore() async {
        guard let loader, !isLoading, !isFinished else { return }
        let token = generation
        isLoading = true
        failure = nil
        do {
            let next = try await loader(page + 1)
            guard token == generation else { return }
            page += 1
            let known = Set(items.map(\.id))
            let fresh = BrowseTMDB.unique(next).filter { !known.contains($0.id) }
            items.append(contentsOf: fresh)
            if next.isEmpty || (fresh.isEmpty && page > 1) || items.count >= limit { isFinished = true }
        } catch is CancellationError {
            guard token == generation else { return }
        } catch {
            guard token == generation else { return }
            failure = error.localizedDescription
            isFinished = true
        }
        isLoading = false
    }
}
