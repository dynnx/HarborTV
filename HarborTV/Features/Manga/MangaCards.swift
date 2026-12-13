import SwiftUI

extension Route {
    /// A manga title page.
    static func mangaTitle(_ manga: MangaSummary) -> Route { Route(id: "manga:\(manga.id)") { MangaTitleView(manga: manga) } }
}

/// A manga cover (2:3). Covers go through `MangaPageLoader` because a password-protected server guards its thumbnails.
struct MangaCoverArt: View {
    let manga: MangaSummary
    var maxWidth: CGFloat = MangaPageLoader.coverWidth

    var body: some View {
        MangaRemoteImage(ref: MangaPageLoader.shared.cover(for: manga.cover), maxWidth: maxWidth, contentMode: .fill) { _ in
            PosterFallback(item: manga.mediaItem)
        }
    }
}

struct MangaCoverCard: View {
    let manga: MangaSummary
    var size: CGSize = Metrics.posterSize
    var progress: Double? = nil
    var badge: String? = nil
    var caption: String? = nil
    var showsTitle = true
    var onFocus: ((MangaSummary) -> Void)? = nil
    let action: () -> Void

    @Environment(\.theme) private var theme
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button(action: action) {
                ZStack(alignment: .bottom) {
                    MangaCoverArt(manga: manga)
                    CardMarks(progress: progress, watched: false, badge: badge, rating: manga.rating)
                }
                .frame(width: size.width, height: size.height)
            }
            .buttonStyle(CardButtonStyle())
            .focused($focused)
            if showsTitle {
                VStack(alignment: .leading, spacing: 4) {
                    Text(manga.title).font(.harborCaption).foregroundStyle(focused ? theme.ink : theme.inkMuted).lineLimit(1)
                    if let caption { Text(caption).font(.harborTiny).foregroundStyle(theme.inkSubtle).lineLimit(1) }
                }
                .frame(width: size.width, alignment: .leading)
            }
        }
        .onChange(of: focused) { _, now in if now { onFocus?(manga) } }
    }
}

/// A titled rail of manga covers. Selecting one opens its title page.
struct MangaRail: View {
    let title: String
    var subtitle: String? = nil
    let items: [MangaSummary]
    var badge: ((MangaSummary) -> String?)? = nil
    var onFocus: ((MangaSummary) -> Void)? = nil
    /// Adds a "See all" card that opens a paged grid.
    var seeAll: MangaGridSpec? = nil

    @Environment(\.navigate) private var navigate

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            RowHeader(title: title, subtitle: subtitle)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: Metrics.cardSpacing) {
                    ForEach(items) { manga in
                        MangaCoverCard(manga: manga, badge: badge?(manga), caption: manga.sourceName, onFocus: onFocus) {
                            navigate(.mangaTitle(manga))
                        }
                    }
                    if let seeAll {
                        SeeAllCard { navigate(Route(id: "manga-grid:\(seeAll.id)") { MangaGridScreen(spec: seeAll) }) }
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
}

/// A pageable manga listing behind a "See all" card. Pages are 1-based.
struct MangaGridSpec: Identifiable {
    let id: String
    let title: String
    var subtitle: String? = nil
    let load: (_ page: Int) async throws -> MangaCatalog.Page
}

struct MangaGridScreen: View {
    let spec: MangaGridSpec
    @State private var items: [MangaSummary] = []
    @State private var page = 0
    @State private var loading = false
    @State private var finished = false
    @State private var failure: String?
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
                RoomTitle(title: spec.title, subtitle: spec.subtitle)
                if items.isEmpty, let failure {
                    StatusView(symbol: "exclamationmark.triangle", title: "Couldn't load", message: failure, actionTitle: "Try again") {
                        Task { await loadMore() }
                    }
                } else if items.isEmpty, finished {
                    StatusView(symbol: "tray", title: "Nothing here yet")
                } else if items.isEmpty {
                    RowSkeleton()
                } else {
                    MangaGrid(items: items, onReachEnd: { Task { await loadMore() } }) { navigate(.mangaTitle($0)) }
                    if loading { ProgressView().frame(maxWidth: .infinity).padding(40) }
                }
            }
            .padding(.top, 40)
            .padding(.bottom, 80)
        }
        .task { if items.isEmpty { await loadMore() } }
    }

    private func loadMore() async {
        guard !loading, !finished else { return }
        loading = true
        failure = nil
        defer { loading = false }
        do {
            let next = try await spec.load(page + 1)
            page += 1
            let known = Set(items.map(\.id))
            let fresh = next.items.filter { !known.contains($0.id) }
            if !next.hasNext || fresh.isEmpty { finished = true }
            items += fresh
        } catch is CancellationError {
        } catch {
            failure = error.localizedDescription
            if !items.isEmpty { finished = true }
        }
    }
}

/// A lazy grid of manga covers. Embed inside a vertical ScrollView.
struct MangaGrid: View {
    let items: [MangaSummary]
    var onReachEnd: (() -> Void)? = nil
    let onSelect: (MangaSummary) -> Void

    var body: some View {
        let size = Metrics.posterSize
        let columns = [GridItem(.adaptive(minimum: size.width, maximum: size.width), spacing: Metrics.cardSpacing, alignment: .top)]
        LazyVGrid(columns: columns, alignment: .leading, spacing: 48) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, manga in
                MangaCoverCard(manga: manga, caption: manga.sourceName) { onSelect(manga) }
                    .onAppear { if index >= items.count - 8 { onReachEnd?() } }
            }
        }
        .padding(.horizontal, Metrics.gutter)
        .focusSection()
    }
}
